--!strict
--[[
	WorldBossService.luau — World Boss GLOBAL sincronizado entre servidores (Agente 3, Wave 2B).

	Ciclo (tudo derivado de os.time(), NUNCA da memória do servidor)
	- CycleId = floor(os.time() / CycleSeconds); o chefe fica ativo nos primeiros ActiveSeconds de cada ciclo
	  (WorldBossCatalog.WindowAt). VIP Servers e reinícios enxergam o MESMO ciclo e nunca reiniciam o chefe.
	- O dano do jogador no ciclo vive em Profile.Modes (WorldBossCycleId/WorldBossDamage). Ao creditar dano de um ciclo
	  novo o dano antigo é zerado (e a recompensa pendente do ciclo anterior é paga automaticamente antes).

	HP global
	- Backend injetável. Padrão: MemoryStoreService (HashMap GameConstants.WorldBoss.MemoryStoreMap, UpdateAsync atômico,
	  chave por CycleId com expiração). Se a API não existir/falhar (Studio sem acesso), FALLBACK LOCAL LIMPO: o total
	  fica em memória deste servidor e o WorldBossView sai com Synced = false. Dano que não pôde ser enviado
	  (Unsent) é reenviado no próximo sync: nunca se perde nem duplica.
	- Um sync a cada SyncSeconds por servidor (uma única escrita agregada), não por jogador.

	Combate
	- Cada jogador luta com o PRÓPRIO time (CombatEngine, External.OnAllyDamage) contra um chefe local com o HP máximo
	  global. A cada sync: (1) credita o dano acumulado de cada jogador limitado a MaxDamagePerSync (TETO anti-exploit;
	  o excedente é descartado), (2) soma ao total global, (3) aplica ao chefe local o dano dos OUTROS
	  (CombatEngine.ApplyExternalBossDamage), (4) Fase 2 uma vez aos 50% de HP global, (5) publica WorldBossUpdate.
	- Fim de uma participação: chefe derrotado (Victory), janela encerrada, time derrotado, tempo individual
	  (BattleSeconds), Retreat ou saída. O dano já creditado nunca é perdido.

	Recompensa
	- ClaimWorldBossReward: UMA vez por ciclo (Modes.WorldBossClaimedCycle), só depois de a janela do ciclo acabar
	  OU o chefe cair. Tier pelo dano creditado. Sem função de Mailbox no EconomyService: entra direto no perfil
	  (EconomyService.Grant sem boosts). Idempotência: TxId (NetworkService) + WorldBossClaimedCycle.
	- Stats.WorldBossParticipations (+1 por ciclo com dano creditado) => badge WorldBossParticipant.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local ModeCatalog = require("@game/ReplicatedStorage/Shared/Constants/ModeCatalog")
local RaidCatalog = require("@game/ReplicatedStorage/Shared/Constants/RaidCatalog")
local WorldBossCatalog = require("@game/ReplicatedStorage/Shared/Constants/WorldBossCatalog")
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

local WB = GameConstants.WorldBoss
local LOCK_RETRY_ATTEMPTS = 12
local LOCK_RETRY_SECONDS = 0.25
local MEMORY_EXPIRATION_SECONDS = 2 * WB.CycleSeconds
local MAX_BATTLE_TICKS = math.ceil(WorldBossCatalog.BattleSeconds / GameConstants.Combat.TickSeconds)
		* GameConstants.Combat.MaxStepsPerTick
	+ 200
local ARENA_THEME_ID = "arena_eclipse_clockwork"
local PHASE2_HP_FRACTION = GameConstants.Raid.Phase2HpFraction

-- Backend do HP global. Add soma ao total do ciclo e devolve o novo total; Get lê. nil = falhou (usa o fallback local).
export type Backend = {
	Name: string,
	Add: (cycleId: number, amount: number) -> number?,
	Get: (cycleId: number) -> number?,
}

type CycleTotal = {
	Confirmed: number, -- maior total global confirmado pelo backend
	Unsent: number, -- dano creditado neste servidor e ainda não confirmado
	Synced: boolean, -- última operação no backend deu certo
	ReadClock: number, -- os.clock da última confirmação
}

type Participation = {
	Player: Player,
	UserId: number,
	BattleId: string,
	CycleId: number,
	Pending: number, -- dano dos aliados ainda não creditado
	OwnCredited: number, -- dano creditado desta participação
	AppliedExternal: number, -- dano de outros já aplicado ao chefe local
	Phase2Sent: boolean,
	Finished: boolean,
	StartClock: number, -- os.clock do início (tempo individual real)
}

type Tuning = {
	MaxDamagePerSync: number,
	BossMaxHp: number,
}

local participations: { [Player]: Participation } = {}
local byBattle: { [string]: Participation } = {}
local totals: { [number]: CycleTotal } = {}
local defeatedCycles: { [number]: boolean } = {}
local phase2Cycles: { [number]: boolean } = {}
local backend: Backend? = nil
local tuning: Tuning = { MaxDamagePerSync = WB.MaxDamagePerSync, BossMaxHp = WB.BossMaxHp }
local syncing = false
local loopRunning = false
local started = false

local WorldBossService = {}

-- =====================================================================
-- Backend
-- =====================================================================

local function createMemoryStoreBackend(): Backend?
	local ok, map = pcall(function(): any
		return game:GetService("MemoryStoreService"):GetHashMap(WB.MemoryStoreMap)
	end)
	if not ok or map == nil then
		return nil
	end
	local hashMap = map :: any
	return {
		Name = "MemoryStore",
		Add = function(cycleId: number, amount: number): number?
			local success, result = pcall(function(): any
				return hashMap:UpdateAsync(`dmg_{cycleId}`, function(old: any): any
					local current = if type(old) == "number" then old else 0
					return current + amount
				end, MEMORY_EXPIRATION_SECONDS)
			end)
			if success and type(result) == "number" then
				return result
			end
			return nil
		end,
		Get = function(cycleId: number): number?
			local success, result = pcall(function(): any
				return hashMap:GetAsync(`dmg_{cycleId}`)
			end)
			if success then
				return if type(result) == "number" then result else 0
			end
			return nil
		end,
	}
end

-- =====================================================================
-- Total global por ciclo
-- =====================================================================

local function totalOf(cycleId: number): CycleTotal
	local entry = totals[cycleId]
	if entry == nil then
		entry = { Confirmed = 0, Unsent = 0, Synced = false, ReadClock = -math.huge }
		totals[cycleId] = entry
		-- Ciclos antigos não são mais consultados: mantém só os 3 mais recentes.
		local ids: { number } = {}
		for id in totals do
			table.insert(ids, id)
		end
		table.sort(ids)
		while #ids > 3 do
			local oldest = table.remove(ids, 1) :: number
			totals[oldest] = nil
			defeatedCycles[oldest] = nil
			phase2Cycles[oldest] = nil
		end
	end
	return entry :: CycleTotal
end

local function globalDamage(cycleId: number): number
	local entry = totalOf(cycleId)
	return entry.Confirmed + entry.Unsent
end

local function bossHpOf(cycleId: number): number
	return math.max(0, tuning.BossMaxHp - globalDamage(cycleId))
end

local function isDefeated(cycleId: number): boolean
	if defeatedCycles[cycleId] == true then
		return true
	end
	if globalDamage(cycleId) >= tuning.BossMaxHp then
		defeatedCycles[cycleId] = true
		return true
	end
	return false
end

-- Envia o dano pendente ao backend (ou só lê, se não há nada a enviar). Yield. Sem backend/erro: fallback local.
local function syncCycle(cycleId: number)
	if syncing then
		return
	end
	syncing = true
	local entry = totalOf(cycleId)
	local current = backend
	local result: number? = nil
	if current ~= nil then
		local amount = entry.Unsent
		-- pcall: um backend que lança erro nunca deixa `syncing` preso nem perde o dano pendente.
		if amount > 0 then
			entry.Unsent -= amount
			local ok, value = pcall(function(): number?
				return current.Add(cycleId, amount)
			end)
			result = if ok then value else nil
			if result == nil then
				entry.Unsent += amount
			end
		else
			local ok, value = pcall(function(): number?
				return current.Get(cycleId)
			end)
			result = if ok then value else nil
		end
	end
	syncing = false
	if result ~= nil then
		entry.Confirmed = math.max(entry.Confirmed, result)
		entry.Synced = true
		entry.ReadClock = os.clock()
	else
		entry.Synced = false
	end
end

local function isStale(cycleId: number): boolean
	return os.clock() - totalOf(cycleId).ReadClock >= WB.SyncSeconds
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
	local mode = ModeCatalog.ById["world_boss"]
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

-- Paga a recompensa do ciclo `cycleId` (se há tier e ainda não foi resgatada). Chamar DENTRO do lock.
local function grantCycleReward(player: Player, profile: Types.ProfileData, cycleId: number): Types.RewardBundle?
	local modes = profile.Modes
	if modes.WorldBossCycleId ~= cycleId or modes.WorldBossClaimedCycle >= cycleId then
		return nil
	end
	local bundle = WorldBossCatalog.RewardFor(modes.WorldBossDamage)
	if bundle == nil then
		return nil
	end
	-- Marca ANTES de conceder: nenhuma segunda chamada paga de novo.
	modes.WorldBossClaimedCycle = cycleId
	local result = EconomyService.Grant(player, bundle, {
		Source = "WorldBoss",
		Reason = `WorldBoss:{cycleId}:{WorldBossCatalog.TierName(modes.WorldBossDamage)}`,
		ApplyBoosts = false,
		ShowPopup = true,
	})
	return result.Granted
end

-- Ciclo anterior não resgatado: paga automaticamente antes de começar/zerar um novo ciclo. DENTRO do lock.
local function settleStaleCycle(player: Player, profile: Types.ProfileData, currentCycle: number)
	local previous = profile.Modes.WorldBossCycleId
	if previous ~= 0 and previous < currentCycle and profile.Modes.WorldBossClaimedCycle < previous then
		local granted = grantCycleReward(player, profile, previous)
		if granted ~= nil then
			NetworkService.Notify(
				player,
				"Success",
				"WorldBossAutoClaim",
				"Recompensa do World Boss anterior entregue automaticamente."
			)
		end
	end
end

-- =====================================================================
-- Visão (WorldBossView)
-- =====================================================================

local function buildView(player: Player): Types.WorldBossView
	local now = os.time()
	local window = WorldBossCatalog.WindowAt(now)
	local cycleId = window.CycleId
	local defeated = isDefeated(cycleId)
	local entry = totalOf(cycleId)
	local myDamage = 0
	local tier = ""
	local canClaim = false
	local profile = DataService.GetProfile(player)
	if profile ~= nil then
		local modes = profile.Modes
		local owned = modes.WorldBossCycleId
		if owned ~= 0 and owned <= cycleId then
			local hasTier = WorldBossCatalog.TierFor(modes.WorldBossDamage) ~= nil
			local unclaimed = modes.WorldBossClaimedCycle < owned
			local over = owned < cycleId or WorldBossCatalog.IsFinished(owned, now) or isDefeated(owned)
			if owned == cycleId or (unclaimed and hasTier) then
				myDamage = modes.WorldBossDamage
				tier = WorldBossCatalog.TierName(myDamage)
				canClaim = unclaimed and hasTier and over
			end
		end
	end
	return {
		Active = window.Active and not defeated,
		CycleId = cycleId,
		EndsAt = window.EndsAt,
		NextStartsAt = window.NextStartsAt,
		BossName = WorldBossCatalog.BossName,
		BossHp = if window.Active then math.floor(bossHpOf(cycleId)) else 0,
		BossMaxHp = tuning.BossMaxHp,
		MyDamage = math.floor(myDamage),
		Tier = tier,
		CanClaim = canClaim,
		Synced = backend ~= nil and entry.Synced,
	}
end

-- =====================================================================
-- Crédito de dano e fim de participação
-- =====================================================================

-- Credita `amount` (já limitado) ao perfil. DENTRO do lock. Retorna se creditou.
local function creditInside(player: Player, participation: Participation, amount: number): boolean
	local profile = DataService.GetProfile(player)
	if profile == nil or amount <= 0 then
		return false
	end
	local modes = profile.Modes
	local cycleId = participation.CycleId
	if modes.WorldBossCycleId > cycleId then
		return false
	end
	if modes.WorldBossCycleId ~= cycleId then
		settleStaleCycle(player, profile, cycleId)
		modes.WorldBossCycleId = cycleId
		modes.WorldBossDamage = 0
		profile.Stats.WorldBossParticipations += 1
		DataService.PushSection(player, "Stats")
	end
	modes.WorldBossDamage += amount
	participation.OwnCredited += amount
	totalOf(cycleId).Unsent += amount
	return true
end

-- Credita o dano pendente (com o teto por sync). Uma tentativa; ocupado = mantém para o próximo sync.
local function creditPending(participation: Participation, retry: boolean)
	local player = participation.Player
	local pending = participation.Pending
	if pending <= 0 then
		return
	end
	local amount = WorldBossCatalog.ClampCredit(pending, tuning.MaxDamagePerSync)
	participation.Pending = 0
	if amount <= 0 then
		return
	end
	local function run(): Types.Response<boolean>
		return NetworkSchema.Ok(creditInside(player, participation, amount))
	end
	local response = if retry then runLockedWithRetry(player, run) else PlayerLockService.RunLocked(player, run)
	if not response.Ok then
		-- Lock ocupado/erro: devolve para o próximo sync (nada se perde; o teto continua valendo).
		participation.Pending += amount
	end
end

local function dropParticipation(participation: Participation)
	participations[participation.Player] = nil
	byBattle[participation.BattleId] = nil
end

local function finishParticipation(participation: Participation, summary: CombatEngine.BattleSummary?)
	if participation.Finished then
		return
	end
	participation.Finished = true
	local player = participation.Player
	local defeated = isDefeated(participation.CycleId)
	creditPending(participation, true)
	if player.Parent ~= nil and DataService.GetProfile(player) ~= nil then
		PlayerLockService.RunLocked(player, function()
			local result: ServiceTypes.BattleResult = {
				StageId = `world_boss:{participation.CycleId}`,
				Mode = "WorldBoss",
				Victory = defeated and participation.OwnCredited > 0,
				Stars = 0,
				FirstClear = false,
				UltimatesUsed = if summary ~= nil then summary.UltimatesUsed else 0,
				InterruptsLanded = if summary ~= nil then summary.InterruptsLanded else 0,
				DurationTicks = if summary ~= nil then summary.DurationTicks else 0,
			}
			local profile = DataService.GetProfile(player)
			if profile ~= nil and summary ~= nil then
				profile.Stats.UltimatesUsed += summary.UltimatesUsed
				profile.Stats.InterruptsLanded += summary.InterruptsLanded
				DataService.PushSection(player, "Stats")
			end
			GameEvents.BattleEnded:Fire(player, result)
			return NetworkSchema.Ok(true)
		end)
	end
	dropParticipation(participation)
	if summary ~= nil then
		CombatEngine.FinalizeBattle(participation.BattleId, {}, 0)
	end
	if player.Parent ~= nil then
		EventSender.Send(player, "WorldBossUpdate", buildView(player))
	end
end

-- =====================================================================
-- Loop de sincronização
-- =====================================================================

local function concludeAll(reason: string, victory: boolean, onlyCycle: number?)
	local list: { Participation } = {}
	for _, participation in participations do
		if onlyCycle == nil or participation.CycleId == onlyCycle then
			table.insert(list, participation)
		end
	end
	for _, participation in list do
		if not participation.Finished then
			CombatEngine.Conclude(participation.BattleId, victory, reason)
		end
	end
end

local function syncStep()
	local now = os.time()
	local window = WorldBossCatalog.WindowAt(now)
	local snapshot: { Participation } = {}
	local cycles: { [number]: boolean } = {}
	for _, participation in participations do
		table.insert(snapshot, participation)
		cycles[participation.CycleId] = true
	end
	-- 1) Credita o dano (com o teto) de cada jogador.
	for _, participation in snapshot do
		if not participation.Finished then
			creditPending(participation, false)
		end
	end
	-- 2) Soma ao total global (backend ou fallback local).
	for cycleId in cycles do
		syncCycle(cycleId)
	end
	-- 3) Dano de outros jogadores no chefe local, Fase 2 e fim do chefe.
	for _, participation in snapshot do
		if participation.Finished then
			continue
		end
		local cycleId = participation.CycleId
		local total = globalDamage(cycleId)
		local target = math.max(0, total - participation.OwnCredited)
		local delta = target - participation.AppliedExternal
		if delta > 0 then
			CombatEngine.ApplyExternalBossDamage(participation.BattleId, delta)
			participation.AppliedExternal = target
		end
		if
			not participation.Phase2Sent
			and total >= tuning.BossMaxHp * (1 - PHASE2_HP_FRACTION)
			and not isDefeated(cycleId)
		then
			participation.Phase2Sent = true
			phase2Cycles[cycleId] = true
			local attack, speed, extra = RaidCatalog.Phase2Tuning(WorldBossCatalog.RaidTemplateId)
			CombatEngine.SetBossPhase(
				participation.BattleId,
				{ AttackBonus = attack, SpeedBonus = speed, BossTuning = extra }
			)
		end
	end
	-- 4) Chefe derrotado ou janela encerrada: encerra os combates.
	for cycleId in cycles do
		if isDefeated(cycleId) then
			concludeAll("WorldBossDefeated", true, cycleId)
		elseif not window.Active or window.CycleId ~= cycleId then
			concludeAll("CycleEnded", false, cycleId)
		end
	end
	-- 4b) Tempo individual (relógio real, vale em 1x/2x/3x): Timeout encerra só a participação.
	for _, participation in snapshot do
		if not participation.Finished and os.clock() - participation.StartClock >= WorldBossCatalog.BattleSeconds then
			CombatEngine.Conclude(participation.BattleId, false, "Timeout")
		end
	end
	-- 5) Publica o estado.
	for _, participation in snapshot do
		if not participation.Finished then
			EventSender.Send(participation.Player, "WorldBossUpdate", buildView(participation.Player))
		end
	end
end

local function loop()
	while next(participations) ~= nil do
		task.wait(WB.SyncSeconds)
		local ok, err = pcall(function(): string?
			syncStep()
			return nil
		end)
		if not ok then
			warn(`[WorldBossService] erro no sync: {tostring(err)}`)
		end
	end
	loopRunning = false
end

local function ensureLoop()
	if not loopRunning then
		loopRunning = true
		task.spawn(loop)
	end
end

-- =====================================================================
-- Handlers de rede
-- =====================================================================

local function handleState(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.WorldBossView>
	if DataService.GetProfile(player) == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local cycleId = WorldBossCatalog.CycleId(os.time())
	if participations[player] == nil and isStale(cycleId) then
		syncCycle(cycleId)
	end
	return NetworkSchema.Ok(buildView(player))
end

local function handleJoin(
	player: Player,
	_request: NetworkSchema.TxOnlyRequest
): Types.Response<Types.BattleStartPacket>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local lockedReason = unlockFailure(profile)
	if lockedReason ~= nil then
		return NetworkSchema.Fail("RequirementNotMet", lockedReason)
	end
	local window = WorldBossCatalog.WindowAt(os.time())
	if not window.Active then
		return NetworkSchema.Fail("InvalidState", "o World Boss não está ativo")
	end
	if participations[player] ~= nil or CombatEngine.GetBattleId(player) ~= nil then
		AntiAbuseService.RecordInvalidState(player, "JoinWorldBoss:Busy")
		return NetworkSchema.Fail("Busy", "já existe uma batalha em andamento")
	end
	local cycleId = window.CycleId
	if isStale(cycleId) then
		syncCycle(cycleId)
		-- Reconfere depois do yield (outro handler pode ter iniciado a batalha).
		if participations[player] ~= nil or CombatEngine.GetBattleId(player) ~= nil then
			return NetworkSchema.Fail("Busy", "já existe uma batalha em andamento")
		end
	end
	if isDefeated(cycleId) then
		return NetworkSchema.Fail("InvalidState", "o World Boss já foi derrotado neste ciclo")
	end
	local team = TeamService.BuildCombatants(player)
	if team == nil then
		return NetworkSchema.Fail("RequirementNotMet", "monte um time com pelo menos um herói")
	end
	local current = DataService.GetProfile(player)
	if current == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	settleStaleCycle(player, current, cycleId)

	local participation: Participation = {
		Player = player,
		UserId = player.UserId,
		BattleId = "",
		CycleId = cycleId,
		Pending = 0,
		OwnCredited = 0,
		AppliedExternal = 0,
		Phase2Sent = false,
		Finished = false,
		StartClock = os.clock(),
	}
	local speed = math.clamp(math.floor(current.Settings.BattleSpeed), 1, MonetizationService.GetMaxBattleSpeed(player))
	local params: CombatEngine.BattleParams = {
		StageId = `world_boss:{cycleId}`,
		ArenaThemeId = ARENA_THEME_ID,
		Allies = team.Allies,
		Waves = { { WorldBossCatalog.BuildBossSetup(tuning.BossMaxHp) } },
		Speed = speed,
		AutoBattle = current.Settings.AutoBattle,
		IsEndless = false,
		DummyResetTicks = 0,
		Seed = nil,
		External = {
			OnFinished = function(summary: CombatEngine.BattleSummary)
				task.spawn(finishParticipation, participation, summary)
			end,
			OnAllyDamage = function(_battleId: string, damage: number)
				if damage == damage and damage > 0 and damage < math.huge then
					participation.Pending += damage
				end
			end,
		},
		MaxTicks = MAX_BATTLE_TICKS,
		BossTuning = RaidCatalog.Phase1Tuning(WorldBossCatalog.RaidTemplateId),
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
	participation.BattleId = battleId
	participations[player] = participation
	byBattle[battleId] = participation
	-- Chefe local já nasce com o dano global acumulado por todos (menos o do próprio jogador: ainda zero).
	local existing = globalDamage(cycleId)
	if existing > 0 then
		CombatEngine.ApplyExternalBossDamage(battleId, existing)
		participation.AppliedExternal = existing
	end
	AntiAbuseService.RecordVerifiedAction(player, "JoinWorldBoss")
	ensureLoop()
	return NetworkSchema.Ok(packet)
end

local function handleClaim(player: Player, _request: NetworkSchema.TxOnlyRequest): Types.Response<Types.RewardBundle>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local modes = profile.Modes
	local owned = modes.WorldBossCycleId
	if owned == 0 or modes.WorldBossClaimedCycle >= owned then
		return NetworkSchema.Fail("AlreadyClaimed", "nenhuma recompensa a resgatar")
	end
	local now = os.time()
	if not (owned < WorldBossCatalog.CycleId(now) or WorldBossCatalog.IsFinished(owned, now) or isDefeated(owned)) then
		return NetworkSchema.Fail("InvalidState", "o ciclo ainda está em andamento")
	end
	local live = DataService.GetProfile(player)
	if live == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local granted = grantCycleReward(player, live, owned)
	if granted == nil then
		return NetworkSchema.Fail("RequirementNotMet", "dano insuficiente para um tier")
	end
	EventSender.Send(player, "WorldBossUpdate", buildView(player))
	return NetworkSchema.Ok(granted)
end

local function onBattleStopped(_player: Player, battleId: string, _reason: string)
	local participation = byBattle[battleId]
	if participation == nil then
		return
	end
	task.spawn(finishParticipation, participation, nil)
end

-- =====================================================================
-- Ciclo de vida e ganchos de teste/operação
-- =====================================================================

function WorldBossService.Init() end

function WorldBossService.Start()
	if started then
		return
	end
	started = true
	CombatEngine.Start()
	if backend == nil then
		backend = createMemoryStoreBackend()
	end
	NetworkService.HandleRequest(NetworkSchema.Requests.GetWorldBossState, { UsePlayerLock = false }, handleState)
	NetworkService.HandleRequest(NetworkSchema.Requests.JoinWorldBoss, { UsePlayerLock = true }, handleJoin)
	NetworkService.HandleRequest(NetworkSchema.Requests.ClaimWorldBossReward, { UsePlayerLock = true }, handleClaim)
	CombatEngine.BattleStopped:Connect(onBattleStopped)
	-- Rede de segurança independente da ordem dos PlayerRemoving: o perfil ainda existe quando é liberado.
	GameEvents.ProfileReleasing:Connect(function(player: Player, _profile: Types.ProfileData)
		local leaving = participations[player]
		if leaving ~= nil and leaving.Pending > 0 then
			local amount = WorldBossCatalog.ClampCredit(leaving.Pending, tuning.MaxDamagePerSync)
			leaving.Pending = 0
			if amount > 0 then
				creditInside(player, leaving, amount)
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		-- O perfil ainda está carregado aqui (o DataService libera depois): credita o dano pendente (com o teto) agora,
		-- sem yield, para a saída nunca descartar dano.
		local leaving = participations[player]
		participations[player] = nil
		if leaving ~= nil and leaving.Pending > 0 then
			local amount = WorldBossCatalog.ClampCredit(leaving.Pending, tuning.MaxDamagePerSync)
			leaving.Pending = 0
			if amount > 0 then
				creditInside(player, leaving, amount)
			end
		end
	end)
end

-- Troca o backend do HP global (nil = fallback local). Teste/operação; chamar antes de Start ou entre ciclos.
function WorldBossService.SetBackend(newBackend: Backend?)
	backend = newBackend
end

-- Ajuste de balanceamento/teste. Campos nil mantêm o valor atual.
function WorldBossService.SetTuning(maxDamagePerSync: number?, bossMaxHp: number?)
	if maxDamagePerSync ~= nil and maxDamagePerSync == maxDamagePerSync and maxDamagePerSync > 0 then
		tuning.MaxDamagePerSync = maxDamagePerSync
	end
	if bossMaxHp ~= nil and bossMaxHp == bossMaxHp and bossMaxHp > 0 then
		tuning.BossMaxHp = math.floor(bossMaxHp)
	end
end

-- Total global conhecido deste servidor para o ciclo (monitoramento/testes).
function WorldBossService.GetGlobalDamage(cycleId: number): number
	return globalDamage(cycleId)
end

function WorldBossService.GetParticipantCount(): number
	local count = 0
	for _ in participations do
		count += 1
	end
	return count
end

-- Estado completo para o jogador (usado também pelos testes).
function WorldBossService.BuildView(player: Player): Types.WorldBossView
	return buildView(player)
end

local service: ServiceTypes.Service = WorldBossService
assert(service ~= nil, "WorldBossService não cumpre Service")

return WorldBossService
