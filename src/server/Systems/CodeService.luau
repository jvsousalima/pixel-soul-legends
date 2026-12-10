--!strict
--[[
	CodeService.luau — Resgate de códigos promocionais (Agente 2).

	Server-authoritative: o cliente só envia o texto; requisitos, validade, uso único e
	recompensa são decididos aqui, dentro do mutex do jogador.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local CodeCatalog = require("../Catalogs/CodeCatalog")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi

-- Anti brute-force: N falhas "NotFound" numa janela => bloqueio PERSISTIDO em profile.Cooldowns
-- (sobrevive a rejoin e server-hop). O contador de falhas fica só em memória.
local BRUTE_FORCE_FAILURES = 5 -- [BASE: calibrar no playtest]
local BRUTE_FORCE_WINDOW_SECONDS = 600 -- [BASE: calibrar no playtest]
local FAILURE_PRUNE_INTERVAL_SECONDS = 300
local BLOCK_COOLDOWN_KEY = "code_block"

type FailureState = {
	Count: number,
	WindowStart: number,
}

local failures: { [number]: FailureState } = {}

local CodeService = {}

-- Segundos restantes de bloqueio (0 = livre). Poda a entrada de falhas expirada.
local function blockedSeconds(player: Player, profile: Types.ProfileData, now: number): number
	local state = failures[player.UserId]
	if state ~= nil and now - state.WindowStart >= BRUTE_FORCE_WINDOW_SECONDS then
		failures[player.UserId] = nil
	end
	local blockedUntil = profile.Cooldowns[BLOCK_COOLDOWN_KEY]
	if blockedUntil ~= nil and now < blockedUntil then
		return blockedUntil - now
	end
	return 0
end

local function registerNotFound(player: Player, profile: Types.ProfileData, now: number): boolean
	local state = failures[player.UserId]
	if state == nil or now - state.WindowStart >= BRUTE_FORCE_WINDOW_SECONDS then
		state = { Count = 0, WindowStart = now }
		failures[player.UserId] = state
	end
	state.Count += 1
	if state.Count >= BRUTE_FORCE_FAILURES then
		profile.Cooldowns[BLOCK_COOLDOWN_KEY] = now + BRUTE_FORCE_WINDOW_SECONDS
		failures[player.UserId] = nil
		DataService.PushSection(player, "Cooldowns")
		AntiAbuseService.RecordInvalidState(player, "code_bruteforce")
		return true
	end
	return false
end

-- Remove as janelas de falha expiradas (inclusive de quem já saiu), para a tabela não crescer em
-- servidores longos.
local function pruneExpiredFailures(now: number)
	for userId, state in failures do
		if now - state.WindowStart >= BRUTE_FORCE_WINDOW_SECONDS then
			failures[userId] = nil
		end
	end
end

local function handleRedeem(
	player: Player,
	request: NetworkSchema.RedeemCodeRequest
): Types.Response<Types.RewardBundle>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end

	local now = os.time()
	local blockedFor = blockedSeconds(player, profile, now)
	if blockedFor > 0 then
		return NetworkSchema.Fail("Cooldown", `Muitas tentativas inválidas. Tente em {blockedFor} s.`)
	end

	local code = request.Code
	if #code == 0 or #code > GameConstants.Codes.MaxCodeLength then
		return NetworkSchema.Fail("InvalidPayload", "Código inválido.")
	end

	local def = CodeCatalog.ById[code]
	if def == nil then
		if registerNotFound(player, profile, now) then
			return NetworkSchema.Fail("Cooldown", "Muitas tentativas inválidas. Aguarde alguns minutos.")
		end
		return NetworkSchema.Fail("NotFound", "Código não encontrado.")
	end

	if def.ExpiresAt > 0 and now > def.ExpiresAt then
		return NetworkSchema.Fail("Expired", "Este código expirou.")
	end

	if profile.Codes.Redeemed[code] ~= nil then
		return NetworkSchema.Fail("AlreadyClaimed", "Você já resgatou este código.")
	end

	local account = profile.Account
	if account.Level < def.RequiredLevel or account.HighestChapterCleared < def.RequiredChapter then
		return NetworkSchema.Fail(
			"RequirementNotMet",
			`Requer Nível {def.RequiredLevel} + Capítulo {def.RequiredChapter} concluído.`
		)
	end

	if AntiAbuseService.IsThrottled(player) then
		-- Throttling silencioso não pune códigos de onboarding; só registra.
		warn(`[CodeService] resgate de {code} por jogador em throttling (UserId {player.UserId})`)
	end

	-- Marca como resgatado ANTES do Grant, dentro do lock (anti-dupe).
	profile.Codes.Redeemed[code] = now

	local granted = EconomyService.Grant(player, def.Reward, {
		Source = "Code",
		Reason = "code:" .. code,
		ForceSoulbound = true,
		ShowPopup = true,
	})

	DataService.PushSection(player, "Codes")
	GameEvents.CodeRedeemed:Fire(player, code)

	return NetworkSchema.Ok(granted.Granted)
end

function CodeService.Init() end

function CodeService.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.RedeemCode, { UsePlayerLock = true }, handleRedeem)
	-- Quem sai mantém o contador até a janela expirar (reentrar não zera as tentativas).
	task.spawn(function()
		while true do
			task.wait(FAILURE_PRUNE_INTERVAL_SECONDS)
			pruneExpiredFailures(os.time())
		end
	end)
end

local service: ServiceTypes.Service = CodeService
return service
