--!strict
--[[
	PvPService.luau — Duelos PvP 4v4 assíncronos (Agente 3, Wave 2B).

	- O desafiante luta no CombatEngine REAL contra um SNAPSHOT do time do oponente (stats finais com Gear/Crest/
	  Team-Ups/Duo, tirados de TeamService.BuildCombatants no instante do desafio) controlado pela IA do engine (lado
	  inimigo sempre em Auto). O oponente real NÃO é afetado (sem consentimento, sem perda, sem batalha dele).
	- Oponente simulado (UserId 0) sempre disponível: clone do time do desafiante com SIM_POWER_RATIO dos
	  atributos. Não paga MarketShards (só ouro): a moeda de mercado só vem de adversário real.
	- Tempo limite (GameConstants.PvP.TimeLimitSeconds) por MaxTicks: Timeout = derrota do desafiante.

	Anti win-trading (tudo em Profile.Modes, nunca na memória do servidor):
	- PvPLastOpponent["<UserId>"] = unix da última VITÓRIA RECOMPENSADA contra esse oponente: dentro de
	  OpponentCooldownSeconds a vitória NÃO paga e NÃO conta em Stats.PvPWins (que só conta vitória recompensada contra
	  jogador real; o simulado nunca conta). PvPLastOpponent["L<UserId>"]: mesmo
	  cooldown para o consolo de derrota (LossGold) — derrotas propositais não rendem em loop.
	- Limite diário: PvPRewardedToday de DailyRewardedWins recompensas (vitórias + consolos de derrota combinados) por
	  PvPDayKey (floor(os.time()/86400)).
	- Desafiar a si mesmo, oponente inexistente ou já estar em batalha: RecordInvalidState (sinal de risco, nunca pune
	  sozinho). Retreat = desistência: sem recompensa e sem consolo.
	- Resultado por ServerEvent PvPResult; a resposta do ChallengePvP já traz o BattleStartPacket.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local ModeCatalog = require("@game/ReplicatedStorage/Shared/Constants/ModeCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local PlayerLockService = require("../Core/PlayerLockService") :: ServiceTypes.PlayerLockServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi
local EventSender = require("./EventSender")
local CombatEngine = require("./CombatEngine")
local TeamService = require("./TeamService")

type CombatantSetup = CombatMath.CombatantSetup
type RewardBundle = Types.RewardBundle

type Run = {
	Player: Player,
	BattleId: string,
	OpponentUserId: number, -- 0 = simulado
	OpponentName: string,
	Settled: boolean,
}

local PVP = GameConstants.PvP
local LOCK_RETRY_ATTEMPTS = 12
local LOCK_RETRY_SECONDS = 0.25
local MAX_BATTLE_TICKS = math.ceil(PVP.TimeLimitSeconds / GameConstants.Combat.TickSeconds)
		* GameConstants.Combat.MaxStepsPerTick
	+ 200
local ARENA_THEME_ID = "arena_golden_observatory"
local SECONDS_PER_DAY = 86400

-- [BASE: calibrar no playtest] O simulado luta com 90% dos atributos do desafiante (vantagem leve a quem joga bem).
local SIM_POWER_RATIO = 0.9
local SIM_NAME = "Sombra de Treino"

local runs: { [Player]: Run } = {}
local runByBattle: { [string]: Run } = {}

local PvPService = {}

-- =====================================================================
-- Funções puras (testáveis)
-- =====================================================================

function PvPService.DayKey(now: number): number
	return math.floor(now / SECONDS_PER_DAY)
end

-- true se a chave de cooldown ainda não liberou em `now`.
function PvPService.OnCooldown(lastByKey: { [string]: number }, key: string, now: number): boolean
	local last = lastByKey[key]
	return last ~= nil and now - last < PVP.OpponentCooldownSeconds
end

-- Quantas vitórias recompensadas restam no dia (considerando a virada de PvPDayKey).
function PvPService.RewardedLeft(modes: Types.ModesData, now: number): number
	if modes.PvPDayKey ~= PvPService.DayKey(now) then
		return PVP.DailyRewardedWins
	end
	return math.max(0, PVP.DailyRewardedWins - modes.PvPRewardedToday)
end

-- Cópia do time com os atributos principais multiplicados por `ratio` (oponente simulado).
function PvPService.ScaleTeam(heroes: { CombatantSetup }, ratio: number): { CombatantSetup }
	local scaled: { CombatantSetup } = {}
	for _, setup in heroes do
		local copy: CombatantSetup = table.clone(setup)
		local stats = table.clone(setup.Stats)
		stats.Attack *= ratio
		stats.Defense *= ratio
		stats.MaxHp = math.max(1, math.floor(stats.MaxHp * ratio))
		copy.Stats = stats
		table.insert(scaled, copy)
	end
	return scaled
end

-- Só heróis (o engine não aceita Pet no time inimigo), em ordem de slot, no máximo TeamSize.
function PvPService.HeroSnapshot(allies: { CombatantSetup }): { CombatantSetup }
	local heroes: { CombatantSetup } = {}
	for _, setup in allies do
		if setup.Kind == "Hero" then
			table.insert(heroes, table.clone(setup))
		end
	end
	table.sort(heroes, function(a: CombatantSetup, b: CombatantSetup): boolean
		return a.Slot < b.Slot
	end)
	while #heroes > PVP.TeamSize do
		table.remove(heroes)
	end
	return heroes
end

-- =====================================================================
-- Utilidades
-- =====================================================================

local function isBusy<T>(response: Types.Response<T>): boolean
	return not response.Ok and response.Error == "Busy"
end

local function runLockedWithRetry<T>(player: Player, fn: () -> Types.Response<T>): Types.Response<T>
	local response = PlayerLockService.RunLocked(player, fn)
	local attempts = 1
	while isBusy(response) and attempts < LOCK_RETRY_ATTEMPTS and player.Parent ~= nil do
		task.wait(LOCK_RETRY_SECONDS)
		response = PlayerLockService.RunLocked(player, fn)
		attempts += 1
	end
	return response
end

local function unlockFailure(profile: Types.ProfileData): string?
	local mode = ModeCatalog.ById["pvp_duel"]
	if mode == nil then
		return "modo indisponível"
	end
	if
		profile.Account.Level < mode.UnlockAccountLevel
		or profile.Account.HighestChapterCleared < mode.UnlockChapter
	then
		return `requer nível {mode.UnlockAccountLevel} e capítulo {mode.UnlockChapter} concluído`
	end
	return nil
end

local function findPlayer(userId: number): Player?
	for _, other in Players:GetPlayers() do
		if other.UserId == userId then
			return other
		end
	end
	return nil
end

-- =====================================================================
-- Liquidação
-- =====================================================================

local function settleInside(
	player: Player,
	run: Run,
	summary: CombatEngine.BattleSummary?,
	forfeited: boolean
): (RewardBundle?, boolean, boolean, number)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return nil, false, false, 0
	end
	local now = os.time()
	local modes = profile.Modes
	local dayKey = PvPService.DayKey(now)
	if modes.PvPDayKey ~= dayKey then
		modes.PvPDayKey = dayKey
		modes.PvPRewardedToday = 0
	end
	-- Poda entradas já liberadas (o mapa não cresce sem limite).
	for key, last in modes.PvPLastOpponent do
		if now - last >= PVP.OpponentCooldownSeconds then
			modes.PvPLastOpponent[key] = nil
		end
	end

	local victory = summary ~= nil and summary.Victory and not forfeited
	local simulated = run.OpponentUserId == 0
	local key = tostring(run.OpponentUserId)
	local lossKey = "L" .. key
	local bundle: RewardBundle? = nil
	local rewarded = false

	-- Teto diário ÚNICO para recompensas de vitória e de consolo de derrota (PvPRewardedToday).
	local underDailyCap = modes.PvPRewardedToday < PVP.DailyRewardedWins
	if victory then
		if not PvPService.OnCooldown(modes.PvPLastOpponent, key, now) and underDailyCap then
			rewarded = true
			modes.PvPRewardedToday += 1
			modes.PvPLastOpponent[key] = now
			bundle = { Gold = PVP.WinGold, MarketShards = if simulated then 0 else PVP.WinMarketShards }
			-- Stats.PvPWins (badge) só conta vitória RECOMPENSADA contra jogador real: o simulado nunca conta.
			if not simulated then
				profile.Stats.PvPWins += 1
			end
		end
	elseif not forfeited and underDailyCap and not PvPService.OnCooldown(modes.PvPLastOpponent, lossKey, now) then
		rewarded = true
		modes.PvPRewardedToday += 1
		modes.PvPLastOpponent[lossKey] = now
		bundle = { Gold = PVP.LossGold }
	end

	local granted: RewardBundle? = nil
	if bundle ~= nil then
		granted = EconomyService.Grant(player, bundle, {
			Source = "PvP",
			Reason = `PvP:{if victory then "Win" else "Loss"}:{run.OpponentUserId}`,
			ApplyBoosts = false,
			ShowPopup = true,
		}).Granted
	end
	if summary ~= nil then
		profile.Stats.UltimatesUsed += summary.UltimatesUsed
		profile.Stats.InterruptsLanded += summary.InterruptsLanded
	end
	DataService.PushSection(player, "Stats")
	local result: ServiceTypes.BattleResult = {
		StageId = `pvp:{run.OpponentUserId}`,
		Mode = "PvP",
		Victory = victory,
		Stars = 0,
		FirstClear = false,
		UltimatesUsed = if summary ~= nil then summary.UltimatesUsed else 0,
		InterruptsLanded = if summary ~= nil then summary.InterruptsLanded else 0,
		DurationTicks = if summary ~= nil then summary.DurationTicks else 0,
	}
	GameEvents.BattleEnded:Fire(player, result)
	return granted, rewarded, victory, profile.Stats.PvPWins
end

local function settle(run: Run, summary: CombatEngine.BattleSummary?, forfeited: boolean)
	if run.Settled then
		return
	end
	run.Settled = true
	local player = run.Player
	local reward: RewardBundle? = nil
	local rewarded = false
	local victory = false
	local totalWins = 0
	if player.Parent ~= nil and DataService.GetProfile(player) ~= nil then
		local response = runLockedWithRetry(player, function()
			local granted, wasRewarded, won, wins = settleInside(player, run, summary, forfeited)
			reward = granted
			rewarded = wasRewarded
			victory = won
			totalWins = wins
			return NetworkSchema.Ok(true)
		end)
		if not response.Ok then
			warn(`[PvPService] não foi possível liquidar {player.UserId}: {response.Message}`)
		end
	end
	if runs[player] == run then
		runs[player] = nil
	end
	runByBattle[run.BattleId] = nil
	if summary ~= nil then
		CombatEngine.FinalizeBattle(run.BattleId, reward or {}, summary.Stars)
	end
	local view: Types.PvPResultView = {
		Victory = victory,
		OpponentName = run.OpponentName,
		Rewarded = rewarded,
		Reward = reward,
		TotalWins = totalWins,
	}
	EventSender.Send(player, "PvPResult", view)
end

-- =====================================================================
-- Handlers de rede
-- =====================================================================

local function cooldownOf(profile: Types.ProfileData, userId: number, now: number): boolean
	return PvPService.OnCooldown(profile.Modes.PvPLastOpponent, tostring(userId), now)
end

local function handleOverview(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.PvPOverview>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local now = os.time()
	local myPower = TeamService.GetTeamPower(player)
	local list: { Types.PvPOpponentView } = {}
	for _, other in Players:GetPlayers() do
		if other ~= player and DataService.GetProfile(other) ~= nil and TeamService.HasValidTeam(other) then
			table.insert(list, {
				UserId = other.UserId,
				Name = other.Name,
				TeamPower = TeamService.GetTeamPower(other),
				Simulated = false,
				OnCooldown = cooldownOf(profile, other.UserId, now),
			})
		end
	end
	table.sort(list, function(a: Types.PvPOpponentView, b: Types.PvPOpponentView): boolean
		local distanceA = math.abs(a.TeamPower - myPower)
		local distanceB = math.abs(b.TeamPower - myPower)
		if distanceA ~= distanceB then
			return distanceA < distanceB
		end
		return a.UserId < b.UserId
	end)
	while #list > PVP.MaxOpponentsListed - 1 do
		table.remove(list)
	end
	table.insert(list, {
		UserId = 0,
		Name = SIM_NAME,
		TeamPower = math.floor(myPower * SIM_POWER_RATIO),
		Simulated = true,
		OnCooldown = cooldownOf(profile, 0, now),
	})
	local wins = if profile.Modes.PvPDayKey == PvPService.DayKey(now) then profile.Modes.PvPRewardedToday else 0
	return NetworkSchema.Ok({
		Opponents = list,
		WinsToday = wins,
		DailyRewardedLimit = PVP.DailyRewardedWins,
		TotalWins = profile.Stats.PvPWins,
	})
end

local function handleChallenge(
	player: Player,
	request: NetworkSchema.ChallengePvPRequest
): Types.Response<Types.BattleStartPacket>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local lockedReason = unlockFailure(profile)
	if lockedReason ~= nil then
		return NetworkSchema.Fail("RequirementNotMet", lockedReason)
	end
	if request.OpponentUserId == player.UserId then
		AntiAbuseService.RecordInvalidState(player, "ChallengePvP:Self")
		return NetworkSchema.Fail("InvalidState", "você não pode desafiar a si mesmo")
	end
	if runs[player] ~= nil or CombatEngine.GetBattleId(player) ~= nil then
		AntiAbuseService.RecordInvalidState(player, "ChallengePvP:Busy")
		return NetworkSchema.Fail("Busy", "já existe uma batalha em andamento")
	end
	local team = TeamService.BuildCombatants(player)
	if team == nil then
		return NetworkSchema.Fail("RequirementNotMet", "monte um time com pelo menos um herói")
	end

	local enemies: { CombatantSetup }
	local opponentName: string
	if request.OpponentUserId == 0 then
		opponentName = SIM_NAME
		enemies = PvPService.ScaleTeam(PvPService.HeroSnapshot(team.Allies), SIM_POWER_RATIO)
	else
		local opponent = findPlayer(request.OpponentUserId)
		if opponent == nil then
			AntiAbuseService.RecordInvalidState(player, "ChallengePvP:UnknownOpponent")
			return NetworkSchema.Fail("NotFound", "oponente não encontrado neste servidor")
		end
		local opponentTeam = TeamService.BuildCombatants(opponent)
		if opponentTeam == nil then
			return NetworkSchema.Fail("NotFound", "o oponente não tem um time montado")
		end
		opponentName = opponent.Name
		enemies = PvPService.HeroSnapshot(opponentTeam.Allies)
	end
	if #enemies < 1 then
		return NetworkSchema.Fail("NotFound", "oponente sem heróis")
	end

	local speed = math.clamp(math.floor(profile.Settings.BattleSpeed), 1, MonetizationService.GetMaxBattleSpeed(player))
	local run: Run = {
		Player = player,
		BattleId = "",
		OpponentUserId = request.OpponentUserId,
		OpponentName = opponentName,
		Settled = false,
	}
	local params: CombatEngine.BattleParams = {
		StageId = `pvp:{request.OpponentUserId}`,
		ArenaThemeId = ARENA_THEME_ID,
		Allies = team.Allies,
		Waves = { enemies },
		Speed = speed,
		AutoBattle = profile.Settings.AutoBattle,
		IsEndless = false,
		DummyResetTicks = 0,
		Seed = nil,
		External = {
			OnFinished = function(summary: CombatEngine.BattleSummary)
				task.spawn(settle, run, summary, false)
			end,
		},
		MaxTicks = MAX_BATTLE_TICKS,
	}
	local battleId: string?, errorCode: Types.ErrorCode? = CombatEngine.CreateBattle(player, params)
	if battleId == nil then
		return NetworkSchema.Fail(errorCode or "Internal", "não foi possível iniciar a batalha")
	end
	local packet = CombatEngine.GetStartPacket(battleId)
	if packet == nil then
		CombatEngine.Stop(battleId, "Error")
		return NetworkSchema.Fail("Internal", "batalha sem pacote inicial")
	end
	run.BattleId = battleId
	runs[player] = run
	runByBattle[battleId] = run
	AntiAbuseService.RecordVerifiedAction(player, "ChallengePvP")
	return NetworkSchema.Ok(packet)
end

-- Batalha encerrada de fora (Retreat/saída/erro): desistência, sem recompensa.
local function onBattleStopped(_player: Player, battleId: string, _reason: string)
	local run = runByBattle[battleId]
	if run == nil then
		return
	end
	task.spawn(settle, run, nil, true)
end

function PvPService.Init() end

function PvPService.Start()
	CombatEngine.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.GetPvPOverview, { UsePlayerLock = false }, handleOverview)
	NetworkService.HandleRequest(NetworkSchema.Requests.ChallengePvP, { UsePlayerLock = true }, handleChallenge)
	CombatEngine.BattleStopped:Connect(onBattleStopped)
	Players.PlayerRemoving:Connect(function(player: Player)
		runs[player] = nil
	end)
end

local service: ServiceTypes.Service = PvPService
assert(service ~= nil, "PvPService não cumpre Service")

return PvPService
