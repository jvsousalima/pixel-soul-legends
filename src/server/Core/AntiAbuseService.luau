--!strict
--[[
	AntiAbuseService.luau — Account Trust Score, tempo ativo verificado, telemetria passiva (shadow flagging).

	Princípios:
	- Nunca pune por um único sinal: o throttling silencioso exige RiskScore alto E pelo menos
	  ServerConstants.AntiAbuse.MinDistinctSignalsToThrottle sinais distintos ainda ativos.
	- ActivePlaySeconds só é creditado por ações verificadas pelo servidor (delta desde a ação verificada
	  anterior, limitado por ActivityIdleTimeoutSeconds) e, com peso baixo, por ActivityPing com entrada real.
	- Limiares de detecção ficam em ServerConstants (nunca no shared). Os extras abaixo são locais ao servidor.
	- Persistido em profile.Trust (TrustScore, RiskScore, Flags, ThrottledUntil). Flags: "categoria@unix".

	Funções extras: GetRiskScore, IsUnderReview.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local GameEvents = require("../GameEvents")
local ServerConstants = require("../ServerConstants")
local ServiceTypes = require("../ServiceTypes")
local DataService = require("./DataService")
local NetworkService = require("./NetworkService")
local TrustCredit = require("./TrustCredit")

type PlayerState = {
	Credit: TrustCredit.State, -- janela manual, teto de crédito automático e referência de intervalos
	LastPingAt: number?,
	Intervals: { number }, -- janela deslizante de intervalos entre ações verificadas
	Signals: { [string]: number }, -- categoria -> unix do último sinal (janela ativa)
	CategoryRisk: { [string]: number }, -- categoria -> risco acumulado na sessão (com teto)
	LastInvalidAt: number,
	ZeroInputSince: number?, -- os.clock do início de uma sequência de pings sem entrada
	TradeUnlocked: boolean,
}

local TRUST = ServerConstants.Trust
local ABUSE = ServerConstants.AntiAbuse

-- Extras locais (só servidor). [BASE: calibrar no playtest] valores conservadores de detecção.
local MACRO_MIN_MEAN_INTERVAL_SECONDS = 0.25 -- rajadas quase simultâneas não são assinatura de macro
local SIGNAL_WINDOW_SECONDS = 6 * 3600 -- sinais mais antigos não contam como "distintos ativos"
local MIN_INVALID_SPACING_SECONDS = 0.25 -- evita inflar o risco com várias tentativas no mesmo instante
local NO_INPUT_SESSION_SECONDS = 4 * 3600 -- pings sem entrada contínuos por este tempo = sinal
local MAX_SIGNAL_KEY_LENGTH = 32
-- [BASE: calibrar no playtest] Anti falso positivo: teto de risco por categoria e contribuição mínima para contar como distinta.
local MAX_RISK_PER_CATEGORY = 30
local MIN_CATEGORY_CONTRIBUTION = 10
-- Rate limit sozinho (cliente com lag/UI nervosa) nunca conta como sinal distinto para o throttling.
local NON_DISTINCT_CATEGORIES: { [string]: boolean } = { ["Invalid:RateLimited"] = true }

-- Só ações de gameplay iniciadas pelo cliente creditam tempo ativo e alimentam a telemetria de macro.
local ACTIVE_PLAY_ACTIONS: { [string]: boolean } = {
	Summon = true,
	StartBattle = true,
	UseUltimate = true,
	ClaimQuest = true,
	ClaimDailyLogin = true,
	ClaimIndexMilestone = true,
	ClaimOfflineRewards = true,
	LevelUpHero = true,
	LevelUpPet = true,
	MergeDuplicates = true,
	AwakenHero = true,
	SetTeam = true,
	SellUnits = true,
	RedeemCode = true,
	BuyShopItem = true,
}

-- Pesos do TrustScore (somam 100).
local TRUST_AGE_DAYS_FULL = 30
local TRUST_PLAY_SECONDS_FULL = 10 * 3600
local TRUST_LEVEL_FULL = 50
local TRUST_WEIGHT_EACH = 25

local trove = Trove.new()
local states: { [Player]: PlayerState } = {}
local running = false

-- =====================================================================
-- Utilidades
-- =====================================================================

-- Executa fn protegido; retorna a mensagem de erro (ou nil em sucesso).
local function protect(fn: () -> ()): string?
	local message: string? = nil
	local ok = xpcall(fn, function(err: unknown): unknown
		message = tostring(err)
		return err
	end)
	if ok then
		return nil
	end
	return message
end

local function logEvent(player: Player, event: string, details: { [string]: any }?)
	local payload: { [string]: any } = { Event = event, UserId = player.UserId, At = os.time() }
	if details ~= nil then
		for key, value in details do
			payload[key] = value
		end
	end
	local ok, encoded = pcall(HttpService.JSONEncode, HttpService, payload)
	print("[AntiAbuse] " .. (if ok then encoded else event))
end

local function profileOf(player: Player): Types.ProfileData?
	return DataService.GetProfile(player)
end

-- Categoria curta e estável (sem dados do cliente): "RateLimited", "Invalid:NotInBattle" etc.
local function normalizeCategory(reason: string): string
	local head = string.match(reason, "^([%w_:]+)") or "Unknown"
	return string.sub(head, 1, MAX_SIGNAL_KEY_LENGTH)
end

local function addFlag(profile: Types.ProfileData, category: string, now: number)
	local flags = profile.Trust.Flags
	table.insert(flags, `{category}@{now}`)
	while #flags > ABUSE.MaxStoredFlags do
		table.remove(flags, 1)
	end
end

local function activeSignalCount(state: PlayerState, now: number): number
	local count = 0
	for category, at in state.Signals do
		if now - at > SIGNAL_WINDOW_SECONDS then
			state.Signals[category] = nil
			state.CategoryRisk[category] = nil
		elseif
			NON_DISTINCT_CATEGORIES[category] ~= true
			and (state.CategoryRisk[category] or 0) >= MIN_CATEGORY_CONTRIBUTION
		then
			count += 1
		end
	end
	return count
end

local function decayRisk(profile: Types.ProfileData, now: number)
	local trust = profile.Trust
	if trust.LastEvaluatedAt > 0 and now > trust.LastEvaluatedAt then
		local hours = (now - trust.LastEvaluatedAt) / 3600
		trust.RiskScore = math.max(0, trust.RiskScore - hours * ABUSE.RiskDecayPerHour)
	end
	trust.LastEvaluatedAt = now
end

local function computeTrustScore(player: Player, profile: Types.ProfileData): number
	local age = math.clamp(player.AccountAge / TRUST_AGE_DAYS_FULL, 0, 1)
	local play = math.clamp(profile.Account.ActivePlaySeconds / TRUST_PLAY_SECONDS_FULL, 0, 1)
	local level = math.clamp(profile.Account.Level / TRUST_LEVEL_FULL, 0, 1)
	local chapter = math.clamp(profile.Account.HighestChapterCleared / GameConstants.Progression.StoryChapters, 0, 1)
	local score = (age + play + level + chapter) * TRUST_WEIGHT_EACH
	return math.clamp(math.floor(score), 0, 100)
end

local function computeTradeUnlocked(player: Player, profile: Types.ProfileData): boolean
	local trust = GameConstants.Trust
	local account = profile.Account
	local standard = account.Level >= trust.MinAccountLevel
		and account.HighestChapterCleared >= trust.MinChapterCleared
		and account.ActivePlaySeconds >= trust.MinActivePlaySeconds
		and player.AccountAge >= trust.MinAccountAgeDays
	if standard then
		return true
	end
	return account.Level >= trust.AltMinAccountLevel
		and account.HighestChapterCleared >= trust.AltMinChapterCleared
		and account.ActivePlaySeconds >= trust.AltMinActivePlaySeconds
end

local function stdDev(values: { number }): (number, number)
	local count = #values
	if count == 0 then
		return 0, 0
	end
	local sum = 0
	for _, value in values do
		sum += value
	end
	local mean = sum / count
	local variance = 0
	for _, value in values do
		variance += (value - mean) ^ 2
	end
	return mean, math.sqrt(variance / count)
end

-- =====================================================================
-- Sinais e throttling
-- =====================================================================

local function evaluate(player: Player, profile: Types.ProfileData, state: PlayerState)
	local now = os.time()
	decayRisk(profile, now)
	local trust = profile.Trust
	trust.TrustScore = computeTrustScore(player, profile)

	local distinct = activeSignalCount(state, now)
	if
		trust.RiskScore >= ABUSE.ThrottleRiskScore
		and distinct >= ABUSE.MinDistinctSignalsToThrottle
		and trust.ThrottledUntil <= now
	then
		trust.ThrottledUntil = now + ABUSE.ThrottleSeconds
		logEvent(player, "ThrottleStarted", { Risk = trust.RiskScore, DistinctSignals = distinct })
	end

	local unlocked = computeTradeUnlocked(player, profile)
	if unlocked ~= state.TradeUnlocked then
		state.TradeUnlocked = unlocked
		DataService.PushSection(player, "TradeUnlocked")
	end
end

local function registerSignal(player: Player, category: string, weight: number)
	local profile = profileOf(player)
	local state = states[player]
	if profile == nil or state == nil then
		return
	end
	local now = os.time()
	decayRisk(profile, now)
	local contributed = state.CategoryRisk[category] or 0
	local added = math.max(0, math.min(weight, MAX_RISK_PER_CATEGORY - contributed))
	state.CategoryRisk[category] = contributed + added
	profile.Trust.RiskScore = math.clamp(profile.Trust.RiskScore + added, 0, 100)
	if state.Signals[category] == nil then
		-- Só o primeiro sinal de cada categoria na janela vira flag persistida (evita encher o perfil).
		addFlag(profile, category, now)
		logEvent(player, "Signal", { Category = category, Risk = profile.Trust.RiskScore })
	end
	state.Signals[category] = now
	evaluate(player, profile, state)
end

local function analyzeIntervals(player: Player, state: PlayerState)
	if #state.Intervals < ABUSE.MacroMinSamples then
		return
	end
	local mean, deviation = stdDev(state.Intervals)
	state.Intervals = {}
	if mean >= MACRO_MIN_MEAN_INTERVAL_SECONDS and deviation < ABUSE.MacroStdDevSeconds then
		registerSignal(player, "MacroTiming", ABUSE.MacroSignalWeight)
	end
end

local function creditPlayTime(profile: Types.ProfileData, seconds: number)
	if seconds > 0 then
		profile.Account.ActivePlaySeconds += seconds
	end
end

-- Opções de RecordVerifiedAction. Auto = true marca ação originada no servidor/automática (ex.: Auto-Continue,
-- ultimate automática). O servidor decide a classe: este flag só PODE REDUZIR crédito, nunca aumentá-lo.
export type VerifiedActionOptions = { Auto: boolean? }

local function creditConfig(): TrustCredit.Config
	return {
		WindowSeconds = GameConstants.Trust.AutoActionWindowSeconds,
		CapPerHourSeconds = GameConstants.Trust.AutoCreditCapPerHourSeconds,
		IdleTimeoutSeconds = TRUST.ActivityIdleTimeoutSeconds,
	}
end

local TRUST_CREDIT_CONFIG = creditConfig()

-- StartBattle nunca abre a janela manual: o servidor não prova que foi um clique humano (o cliente envia
-- StartBattle sozinho no auto-start do login e em loops). Credita só como "Auto" (janela aberta + teto/hora).
local function classify(action: string, options: VerifiedActionOptions?): TrustCredit.Kind
	if action == "StartBattle" or (options ~= nil and options.Auto == true) then
		return "Auto"
	end
	if action == "UseUltimate" then
		return "Ultimate"
	end
	return "Manual"
end

-- Assinatura: RecordVerifiedAction(player, action, options?). Compatível com os chamadores de 2 argumentos.
local function recordVerifiedAction(player: Player, action: string, options: VerifiedActionOptions?)
	if ACTIVE_PLAY_ACTIONS[action] ~= true then
		return
	end
	local profile = profileOf(player)
	local state = states[player]
	if profile == nil or state == nil then
		return
	end
	local result = TrustCredit.record(state.Credit, TRUST_CREDIT_CONFIG, os.clock(), classify(action, options))
	local interval = result.MacroInterval
	if interval ~= nil then
		table.insert(state.Intervals, interval)
		if #state.Intervals > ABUSE.MacroMinSamples then
			table.remove(state.Intervals, 1)
		end
		analyzeIntervals(player, state)
	end
	creditPlayTime(profile, result.Credit)
end

local function recordInvalidState(player: Player, reason: string)
	local state = states[player]
	if state == nil then
		return
	end
	local now = os.clock()
	if now - state.LastInvalidAt < MIN_INVALID_SPACING_SECONDS then
		return
	end
	state.LastInvalidAt = now
	registerSignal(player, "Invalid:" .. normalizeCategory(reason), ABUSE.InvalidStateWeight)
end

local function handleActivityPing(player: Player, payload: NetworkSchema.ActivityPingEvent)
	local profile = profileOf(player)
	local state = states[player]
	if profile == nil or state == nil then
		return
	end
	local now = os.clock()
	local last = state.LastPingAt
	state.LastPingAt = now

	-- O ping nunca credita sozinho: exige ação MANUAL real em <= ActivityIdleTimeoutSeconds e passa pelo teto horário.
	local lastVerified = state.Credit.LastVerifiedAt
	local recentlyActive = lastVerified ~= nil and now - lastVerified <= TRUST.ActivityIdleTimeoutSeconds
	if payload.InputCount > 0 then
		state.ZeroInputSince = nil
		if last ~= nil then
			local delta = math.min(now - last, TRUST.ActivityIdleTimeoutSeconds)
			creditPlayTime(
				profile,
				TrustCredit.recordPing(state.Credit, TRUST_CREDIT_CONFIG, now, delta * TRUST.ActivityPingWeight)
			)
		end
		return
	end

	-- Sem entrada: não credita tempo. Sequências muito longas sem nenhuma entrada, enquanto o
	-- servidor continua vendo ações verificadas, sugerem ciclo automatizado.
	local since = state.ZeroInputSince
	if since == nil then
		state.ZeroInputSince = now
	elseif now - since >= NO_INPUT_SESSION_SECONDS then
		state.ZeroInputSince = now
		if recentlyActive then
			registerSignal(player, "NoInputCycle", ABUSE.MacroSignalWeight)
		end
	end
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

local function restoreSignals(profile: Types.ProfileData, state: PlayerState)
	local now = os.time()
	for _, flag in profile.Trust.Flags do
		local category, stamp = string.match(flag, "^(.-)@(%d+)$")
		local at = tonumber(stamp)
		if category ~= nil and at ~= nil and now - at <= SIGNAL_WINDOW_SECONDS then
			state.Signals[category] = at
			state.CategoryRisk[category] = MIN_CATEGORY_CONTRIBUTION
		end
	end
end

local function onProfileLoaded(player: Player, profile: Types.ProfileData)
	local state: PlayerState = {
		Credit = TrustCredit.newState(),
		LastPingAt = nil,
		Intervals = {},
		Signals = {},
		CategoryRisk = {},
		LastInvalidAt = 0,
		ZeroInputSince = nil,
		TradeUnlocked = false,
	}
	states[player] = state
	restoreSignals(profile, state)
	state.TradeUnlocked = computeTradeUnlocked(player, profile)
	decayRisk(profile, os.time())
	profile.Trust.TrustScore = computeTrustScore(player, profile)
end

local function onProfileReleasing(player: Player, profile: Types.ProfileData)
	profile.Trust.TrustScore = computeTrustScore(player, profile)
	profile.Trust.LastEvaluatedAt = os.time()
	states[player] = nil
end

local function evaluationLoop()
	while running do
		task.wait(TRUST.EvaluateIntervalSeconds)
		for player, state in table.clone(states) do
			local profile = profileOf(player)
			if profile ~= nil and states[player] == state then
				local failure = protect(function()
					evaluate(player, profile, state)
				end)
				if failure ~= nil then
					warn("[AntiAbuseService] erro na avaliação: " .. failure)
				end
			end
		end
	end
end

local function isThrottled(player: Player): boolean
	local profile = profileOf(player)
	if profile == nil then
		return false
	end
	return profile.Trust.ThrottledUntil > os.time()
end

local function isTradeUnlocked(player: Player): boolean
	local profile = profileOf(player)
	if profile == nil then
		return false
	end
	return computeTradeUnlocked(player, profile)
end

local function getTrustScore(player: Player): number
	local profile = profileOf(player)
	if profile == nil then
		return 0
	end
	local score = computeTrustScore(player, profile)
	profile.Trust.TrustScore = score
	return score
end

local function getRiskScore(player: Player): number
	local profile = profileOf(player)
	if profile == nil then
		return 0
	end
	return profile.Trust.RiskScore
end

local function start()
	NetworkService.SetActivityHooks({
		RecordVerifiedAction = recordVerifiedAction,
		RecordInvalidState = recordInvalidState,
	})
	NetworkService.HandleClientEvent(NetworkSchema.ClientEvents.ActivityPing, handleActivityPing)
	DataService.SetSessionProviders({ IsTradeUnlocked = isTradeUnlocked })

	trove:Add(GameEvents.ProfileLoaded:Connect(onProfileLoaded))
	trove:Add(GameEvents.ProfileReleasing:Connect(onProfileReleasing))
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		states[player] = nil
	end)
	for _, player in Players:GetPlayers() do
		local profile = profileOf(player)
		if profile ~= nil then
			onProfileLoaded(player, profile)
		end
	end

	running = true
	trove:Add(task.spawn(evaluationLoop))
	trove:Add(function()
		running = false
	end)
end

local AntiAbuseService = {
	Init = function() end,
	Start = start,
	RecordVerifiedAction = recordVerifiedAction,
	RecordInvalidState = recordInvalidState,
	IsThrottled = isThrottled,
	IsTradeUnlocked = isTradeUnlocked,
	GetTrustScore = getTrustScore,
	-- Extras (Agente 2: revisão de trade/auction a partir de ReviewRiskScore).
	GetRiskScore = getRiskScore,
	IsUnderReview = function(player: Player): boolean
		return getRiskScore(player) >= ABUSE.ReviewRiskScore
	end,
}

local _conformance: ServiceTypes.AntiAbuseServiceApi = AntiAbuseService
return AntiAbuseService
