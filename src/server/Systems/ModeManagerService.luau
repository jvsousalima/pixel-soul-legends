--!strict
--[[
	ModeManagerService.luau — Orquestra batalhas da campanha (Agente 3A).

	- StartBattle / RetreatBattle (Requests, UsePlayerLock = true) e UseUltimate (ClientEvent).
	- Ao fim da batalha (CombatEngine.BattleFinished) liquida a recompensa DENTRO do mutex do jogador
	  (PlayerLockService.RunLocked, com retentativa se o lock estiver ocupado), atualiza Account/Stats
	  ANTES de disparar GameEvents.BattleEnded e então finaliza o engine (evento BattleEnd com o prêmio).
	- Auto-Continue no SERVIDOR conforme Settings.AutoContinue ("Repeat", "Next", "Off"). Derrota nunca continua.
	- Nada depende de memória do servidor para cooldowns/timers de recompensa (anti-reset de VIP Server):
	  progresso em profile.Account, cooldowns de modo em profile.Cooldowns (os.time()).
	- Etapa 1 (MVP): só ModeDef.IsAvailableInMvp (Story). Raids/World Boss/PvP vivem em RaidService/WorldBossService/
	  PvPService (Wave 2).

	MODO INFINITO (Wave 2B)
	- StartInfinite(FromCheckpoint, TxId) / GetInfiniteOverview. Uma batalha do CombatEngine com ondas SEM FIM
	  (External.NextWave pede a próxima onda a InfiniteCatalog.BuildWave; escalonamento contínuo por onda absoluta, chefe
	  a cada BossEvery, cura parcial entre ondas). Sem entradas diárias: o anti-farm é por mecânica (ondas repetidas
	  abaixo do recorde pagam só ReplayGoldFactor do ouro e NÃO repagam Shards/Crest do checkpoint).
	- Progresso em Profile.Modes (InfiniteCheckpointWave/InfiniteBestWave) e Stats.InfiniteBestWave: nada depende da
	  memória do servidor (VIP Server nunca reseta). "Banco" (bankInfinite) roda DENTRO do lock do jogador a cada
	  checkpoint e no fim da corrida (derrota, Timeout, Retreat ou saída) e paga só o que ainda não foi pago
	  (PaidThrough): idempotente, sem pagar duas vezes.
	- Fim: derrota/Timeout/Retreat pagam o acumulado; BattleEnded(Mode "Infinite") alimenta Quests/Badges
	  (InfiniteWave50 pela regra existente do BadgeAwardService sobre Stats.InfiniteBestWave).
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local EnemyCatalog = require("@game/ReplicatedStorage/Shared/Constants/EnemyCatalog")
local ModeCatalog = require("@game/ReplicatedStorage/Shared/Constants/ModeCatalog")
local StageCatalog = require("@game/ReplicatedStorage/Shared/Constants/StageCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local InfiniteCatalog = require("@game/ReplicatedStorage/Shared/Constants/InfiniteCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local PlayerLockService = require("../Core/PlayerLockService") :: ServiceTypes.PlayerLockServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local PrivateServerService = require("../Core/PrivateServerService") :: ServiceTypes.PrivateServerServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi
local ActivityOrigin = require("./ActivityOrigin")
local CombatEngine = require("./CombatEngine")
local TeamService = require("./TeamService")

-- Dependência explícita permitida (mesmo Agente 3): concessão de Crest dentro do lock do jogador.
type ProgressionApi = {
	GrantCrest: (
		player: Player,
		crestId: string,
		source: Types.AcquisitionSource,
		options: { ForceSoulbound: boolean?, PaidOrigin: boolean?, Rng: Random? }?
	) -> (string?, Types.ErrorCode?),
}
local ProgressionService = require("./ProgressionService") :: ProgressionApi

type CombatantSetup = CombatMath.CombatantSetup
type RewardBundle = Types.RewardBundle

type Context = {
	BattleId: string,
	Stage: Types.StageDef,
	IsTraining: boolean,
	GoldBonus: number, -- bônus de ouro do Index (fração)
}

local TRAINING_STAGE_ID = "training_dummy"
local INFINITE = GameConstants.Infinite
local CREST_SELL_GOLD: { [string]: number } = GameConstants.CrestSystem.SellGoldByRarity :: any
local LOCK_RETRY_ATTEMPTS = 12
local LOCK_RETRY_SECONDS = 0.25

local contexts: { [Player]: Context } = {}

-- Corrida do Modo Infinito em andamento (ou ainda sendo liquidada) por jogador.
type InfiniteRun = {
	BattleId: string,
	StartWave: number, -- primeira onda absoluta da corrida
	Cleared: number, -- última onda absoluta concluída (StartWave - 1 no início)
	PaidThrough: number, -- ondas até aqui já pagas/salvas
	Settled: boolean,
}
local infiniteRuns: { [Player]: InfiniteRun } = {}
local crestRandom = Random.new()
-- Geração do Auto-Continue por jogador: invalida continuações agendadas quando algo muda.
local continueGeneration: { [Player]: number } = {}
-- Último BattleId encerrado por jogador: um Retreat atrasado (tela de resultado/Auto-Continue) com esse id
-- responde Ok sem sinal de risco. Vale só por RECENT_BATTLE_SECONDS.
local lastEndedBattle: { [Player]: { BattleId: string, At: number } } = {}
local RECENT_BATTLE_SECONDS = 10

-- Origem (manual x Auto) das ações reportadas ao AntiAbuseService. O AntiAbuseService aceita o 3º argumento
-- `{ Auto = true }` (janela de ação manual + teto por hora); chamado com 2 argumentos ele é manual.
local recordVerified = AntiAbuseService.RecordVerifiedAction
local activity = ActivityOrigin.new(recordVerified)

local ModeManagerService = {}

-- Ponto único de StartBattle do cliente (Story e Infinito) no tracker de origem.
local function reportClientStart(player: Player)
	activity.ReportStartBattle(player)
end

-- =====================================================================
-- Utilidades
-- =====================================================================

local function modeOfKind(kind: Types.ModeKind): Types.ModeDef?
	for _, id in ModeCatalog.Order do
		local def = ModeCatalog.ById[id]
		if def.Kind == kind then
			return def
		end
	end
	return nil
end

local function stageIdFor(chapter: number, stage: number): string
	return string.format("story_%d_%d", chapter, stage)
end

local function isBusy<T>(response: Types.Response<T>): boolean
	return not response.Ok and response.Error == "Busy"
end

-- RunLocked com retentativa: a batalha termina fora de um Request, então o lock pode estar ocupado.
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

local function buildEnemy(enemyId: string, level: number): CombatantSetup?
	local def = EnemyCatalog.ById[enemyId]
	if def == nil then
		return nil
	end
	return {
		Slot = 0, -- o engine atribui o slot da onda
		Kind = "Enemy",
		DefId = def.Id,
		Element = def.Element,
		Rarity = if def.IsBoss then "Legendary" else "Common",
		Role = def.Role,
		IsBoss = def.IsBoss,
		IsAwakened = false,
		IsShiny = false,
		Level = level,
		Stats = CombatMath.EnemyStatsAt(def, level),
		Basic = def.Basic,
		Ultimate = def.Ultimate,
		Passive = nil,
		Telegraph = def.TelegraphSkill,
	}
end

local function buildWaves(stage: Types.StageDef): { { CombatantSetup } }?
	local waves: { { CombatantSetup } } = {}
	for _, wave in stage.Waves do
		local setups: { CombatantSetup } = {}
		for _, enemyId in wave.EnemyIds do
			local setup = buildEnemy(enemyId, math.max(1, stage.EnemyLevel + wave.LevelOffset))
			if setup == nil then
				return nil
			end
			table.insert(setups, setup)
		end
		table.insert(waves, setups)
	end
	return waves
end

-- Multiplica as moedas/XP de um bundle (itens não mudam).
local function scaleBundle(bundle: RewardBundle, goldMultiplier: number, lootMultiplier: number): RewardBundle
	local result: RewardBundle = table.clone(bundle)
	local function scale(value: number?, multiplier: number): number?
		if value == nil then
			return nil
		end
		return math.floor(value * multiplier)
	end
	result.Gold = scale(bundle.Gold, goldMultiplier * lootMultiplier)
	result.BoundGems = scale(bundle.BoundGems, lootMultiplier)
	result.MarketShards = scale(bundle.MarketShards, lootMultiplier)
	result.AccountXp = scale(bundle.AccountXp, lootMultiplier)
	return result
end

-- =====================================================================
-- Início de batalha
-- =====================================================================

-- Valida e cria a batalha. Chamar DENTRO do lock do jogador (handler ou RunLocked).
local function startBattleInternal(player: Player, stageId: string): Types.Response<Types.BattleStartPacket>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if contexts[player] ~= nil and CombatEngine.GetBattleId(player) == nil then
		contexts[player] = nil -- contexto obsoleto (batalha já removida do engine)
	end
	if contexts[player] ~= nil or CombatEngine.GetBattleId(player) ~= nil then
		return NetworkSchema.Fail("Busy", "já existe uma batalha em andamento")
	end

	local stage = StageCatalog.ById[stageId]
	if stage == nil then
		AntiAbuseService.RecordInvalidState(player, "StartBattle:UnknownStage")
		return NetworkSchema.Fail("NotFound", "estágio inexistente")
	end
	local isTraining = stageId == TRAINING_STAGE_ID
	local mode = modeOfKind(stage.Mode)
	if mode == nil or not mode.IsAvailableInMvp then
		return NetworkSchema.Fail("RequirementNotMet", "modo indisponível nesta versão")
	end

	if isTraining then
		if not PrivateServerService.IsPrivateServer() or not PrivateServerService.IsTrainingDummyEnabled() then
			AntiAbuseService.RecordInvalidState(player, "StartBattle:TrainingDisabled")
			return NetworkSchema.Fail("InvalidState", "o boneco de treino não está ativo")
		end
	else
		if
			profile.Account.Level < mode.UnlockAccountLevel
			or profile.Account.HighestChapterCleared < mode.UnlockChapter
		then
			return NetworkSchema.Fail("RequirementNotMet", "requisitos do modo não atendidos")
		end
		local index = CombatMath.GlobalStageIndex(stage.Chapter, stage.Stage)
		if index > profile.Account.HighestStageCleared + 1 then
			AntiAbuseService.RecordInvalidState(player, "StartBattle:LockedStage")
			return NetworkSchema.Fail("Locked", "vença o estágio anterior primeiro")
		end
		if mode.CooldownSeconds > 0 and os.time() < (profile.Cooldowns[mode.Id] or 0) then
			return NetworkSchema.Fail("Cooldown", "modo em recarga")
		end
	end

	local team = TeamService.BuildCombatants(player)
	if team == nil then
		return NetworkSchema.Fail("RequirementNotMet", "monte um time com pelo menos um herói")
	end
	local waves = buildWaves(stage)
	if waves == nil then
		return NetworkSchema.Fail("Internal", "estágio com inimigo inválido")
	end

	local speed = math.clamp(math.floor(profile.Settings.BattleSpeed), 1, MonetizationService.GetMaxBattleSpeed(player))
	local params: CombatEngine.BattleParams = {
		StageId = stage.Id,
		ArenaThemeId = stage.ArenaThemeId,
		Allies = team.Allies,
		Waves = waves,
		Speed = speed,
		AutoBattle = profile.Settings.AutoBattle,
		IsEndless = isTraining,
		DummyResetTicks = if isTraining
			then math.ceil(GameConstants.PrivateServer.TrainingDummyResetSeconds / GameConstants.Combat.TickSeconds)
			else 0,
		Seed = nil,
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

	contexts[player] = {
		BattleId = battleId,
		Stage = stage,
		IsTraining = isTraining,
		GoldBonus = team.GoldBonus,
	}
	if player.Parent ~= nil then
		continueGeneration[player] = (continueGeneration[player] or 0) + 1
	end
	if not isTraining then
		profile.Account.LastStageId = stage.Id
	end
	return NetworkSchema.Ok(packet)
end

-- =====================================================================
-- Fim de batalha
-- =====================================================================

-- Liquida uma batalha dentro do lock. Atualiza Account/Stats ANTES de disparar BattleEnded.
local function settleBattle(player: Player, context: Context, summary: CombatEngine.BattleSummary): RewardBundle
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return {}
	end
	local stage = context.Stage
	local granted: RewardBundle = {}
	local firstClear = false

	profile.Stats.UltimatesUsed += summary.UltimatesUsed
	profile.Stats.InterruptsLanded += summary.InterruptsLanded

	if summary.Victory then
		profile.Stats.BattlesWon += 1
		-- [BASE: calibrar no playtest] Conta toda vitória da campanha (inclusive repetições) para as missões "ClearStoryStages".
		profile.Stats.StoryStagesCleared += 1

		local index = CombatMath.GlobalStageIndex(stage.Chapter, stage.Stage)
		firstClear = index > profile.Account.HighestStageCleared
		local base: RewardBundle
		if firstClear then
			base = stage.FirstClearReward
		else
			base = EconomyService.ApplyStageModifiers(player, stage, stage.RepeatReward)
		end
		local lootMultiplier = 1
		if summary.InterruptsLanded > 0 then
			lootMultiplier += GameConstants.Combat.InterruptLootBonus
		end
		local bundle = scaleBundle(base, 1 + context.GoldBonus, lootMultiplier)
		local grantResult = EconomyService.Grant(player, bundle, {
			Source = "Story",
			Reason = "StageClear:" .. stage.Id,
			ApplyBoosts = true,
			ShowPopup = true,
		})
		granted = grantResult.Granted

		if firstClear then
			profile.Account.HighestStageCleared = index
		end
		if stage.Stage == GameConstants.Progression.StagesPerChapter then
			profile.Account.HighestChapterCleared = math.max(profile.Account.HighestChapterCleared, stage.Chapter)
		end
	end
	profile.Account.LastStageId = stage.Id

	DataService.PushSection(player, "Account")
	DataService.PushSection(player, "Stats")

	local result: ServiceTypes.BattleResult = {
		StageId = stage.Id,
		Mode = stage.Mode,
		Victory = summary.Victory,
		Stars = summary.Stars,
		FirstClear = firstClear,
		UltimatesUsed = summary.UltimatesUsed,
		InterruptsLanded = summary.InterruptsLanded,
		DurationTicks = summary.DurationTicks,
	}
	GameEvents.BattleEnded:Fire(player, result)
	return granted
end

local function startAutoContinue(player: Player, finishedStageId: string, generation: number)
	task.wait(GameConstants.Combat.ResultScreenSeconds)
	if player.Parent == nil or continueGeneration[player] ~= generation or contexts[player] ~= nil then
		return
	end
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return
	end
	local mode = profile.Settings.AutoContinue
	if mode == "Off" then
		return
	end
	local targetId = finishedStageId
	if mode == "Next" then
		local finished = StageCatalog.ById[finishedStageId]
		if finished ~= nil then
			local nextIndex = CombatMath.GlobalStageIndex(finished.Chapter, finished.Stage) + 1
			local chapter, stage = CombatMath.StageFromIndex(nextIndex)
			local nextId = stageIdFor(chapter, stage)
			if StageCatalog.ById[nextId] ~= nil and nextIndex <= profile.Account.HighestStageCleared + 1 then
				targetId = nextId
			end
		end
	end
	local response = runLockedWithRetry(player, function()
		if continueGeneration[player] ~= generation then
			return NetworkSchema.Fail("InvalidState", "continuação cancelada")
		end
		return startBattleInternal(player, targetId)
	end)
	if response.Ok then
		NetworkService.SendBattleStart(player, response.Data)
		-- Iniciada pelo servidor: origem Auto (só credita com ação manual recente; não abre a janela).
		if targetId ~= TRAINING_STAGE_ID then
			activity.ReportAutoContinue(player)
		end
	end
end

local function onBattleFinished(summary: CombatEngine.BattleSummary)
	local player = summary.Player
	local context = contexts[player]
	if context == nil or context.BattleId ~= summary.BattleId then
		CombatEngine.FinalizeBattle(summary.BattleId, {}, nil)
		return
	end

	-- Geração no instante do fim da batalha: um Retreat (ou nova batalha) durante a espera pelo lock a incrementa, e
	-- então o Auto-Continue desta vitória não pode ser ressuscitado depois.
	local generationAtFinish = continueGeneration[player] or 0
	local reward: RewardBundle = {}
	if not context.IsTraining then
		local response = runLockedWithRetry(player, function()
			return NetworkSchema.Ok(settleBattle(player, context, summary))
		end)
		if response.Ok then
			reward = response.Data
		else
			warn(
				string.format(
					"[ModeManager] não foi possível liquidar a batalha %s: %s",
					summary.BattleId,
					response.Message
				)
			)
		end
	end

	CombatEngine.FinalizeBattle(summary.BattleId, reward, summary.Stars)
	if player.Parent ~= nil then
		lastEndedBattle[player] = { BattleId = summary.BattleId, At = os.clock() }
	end
	if contexts[player] == context then
		contexts[player] = nil
	end

	if
		summary.Victory
		and not context.IsTraining
		and player.Parent ~= nil
		and (continueGeneration[player] or 0) == generationAtFinish
	then
		local generation = generationAtFinish + 1
		continueGeneration[player] = generation
		task.spawn(startAutoContinue, player, context.Stage.Id, generation)
	end
end

-- =====================================================================
-- Handlers de rede
-- =====================================================================

local function handleStartBattle(
	player: Player,
	request: NetworkSchema.StartBattleRequest
): Types.Response<Types.BattleStartPacket>
	local response = startBattleInternal(player, request.StageId)
	-- training_dummy nunca conta para o Trust gate. StartBattle é sempre origem Auto (ver ActivityOrigin).
	if response.Ok and request.StageId ~= TRAINING_STAGE_ID then
		reportClientStart(player)
	end
	return response
end

local function handleRetreat(
	player: Player,
	request: NetworkSchema.BattleRefRequest
): Types.Response<NetworkSchema.EmptyResult>
	local context = contexts[player]
	-- [Wave 2] Batalha de dono externo (Raid/World Boss/PvP): só encerra a do próprio jogador; quem liquida é o dono
	-- (ele recebe o CombatEngine.BattleStopped e preserva o que já foi causado).
	if
		context == nil
		and CombatEngine.GetBattleId(player) == request.BattleId
		and CombatEngine.IsExternal(request.BattleId)
	then
		CombatEngine.Stop(request.BattleId, "Retreat")
		return NetworkSchema.Ok({})
	end
	if player.Parent ~= nil then
		-- Cancela qualquer Auto-Continue pendente (inclusive durante a tela de resultado).
		continueGeneration[player] = (continueGeneration[player] or 0) + 1
	end
	local recent = lastEndedBattle[player]
	if
		recent ~= nil
		and recent.BattleId == request.BattleId
		and os.clock() - recent.At <= RECENT_BATTLE_SECONDS
		and (context == nil or context.BattleId ~= request.BattleId)
	then
		-- Retreat atrasado da batalha que acabou de terminar: não é sinal de risco. A intenção é parar de jogar,
		-- então a batalha que o Auto-Continue já tenha iniciado também é encerrada.
		if context ~= nil and CombatEngine.Stop(context.BattleId, "Retreat") then
			lastEndedBattle[player] = { BattleId = context.BattleId, At = os.clock() }
			contexts[player] = nil
		end
		return NetworkSchema.Ok({})
	end
	if context == nil then
		return NetworkSchema.Ok({})
	end
	if context.BattleId ~= request.BattleId then
		AntiAbuseService.RecordInvalidState(player, "Retreat:WrongBattle")
		return NetworkSchema.Fail("InvalidState", "batalha inexistente")
	end
	if CombatEngine.Stop(request.BattleId, "Retreat") then
		contexts[player] = nil
		lastEndedBattle[player] = { BattleId = request.BattleId, At = os.clock() }
	end
	return NetworkSchema.Ok({})
end

local function handleUseUltimate(player: Player, payload: NetworkSchema.UseUltimateEvent)
	local context = contexts[player]
	local external = context == nil
		and CombatEngine.GetBattleId(player) == payload.BattleId
		and CombatEngine.IsExternal(payload.BattleId)
	if not external and (context == nil or context.BattleId ~= payload.BattleId) then
		AntiAbuseService.RecordInvalidState(player, "UseUltimate:NoBattle")
		return
	end
	local result = CombatEngine.RequestUltimate(payload.BattleId, payload.Slot)
	if result == "Queued" then
		activity.ReportUltimate(player)
	elseif result == "NoEnergy" or result == "InvalidSlot" then
		AntiAbuseService.RecordInvalidState(player, "UseUltimate:" .. result)
	end
end

-- =====================================================================
-- Modo Infinito
-- =====================================================================

local function infiniteUnlockFailure(profile: Types.ProfileData): string?
	local mode = modeOfKind("Infinite")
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

local function pickCrestId(rarity: string): string?
	local candidates: { string } = {}
	for _, id in CrestCatalog.Order do
		if CrestCatalog.ById[id].Rarity == rarity then
			table.insert(candidates, id)
		end
	end
	if #candidates == 0 then
		return nil
	end
	return candidates[crestRandom:NextInteger(1, #candidates)]
end

-- Paga e salva o progresso ainda não liquidado da corrida (ondas em (PaidThrough, Cleared]). Chamar DENTRO do lock.
-- Retorna o que foi concedido (nil se nada novo). Idempotente: PaidThrough impede pagar a mesma onda duas vezes.
local function bankInfinite(player: Player, run: InfiniteRun): RewardBundle?
	local profile = DataService.GetProfile(player)
	if profile == nil or run.Cleared <= run.PaidThrough then
		return nil
	end
	local modes = profile.Modes
	local cleared = run.Cleared
	local bestBefore = modes.InfiniteBestWave
	local freshGold, replayGold = InfiniteCatalog.GoldSplit(run.PaidThrough, cleared, bestBefore)
	-- Teto diário do ouro de ondas repetidas (persistido em Profile.Cooldowns; vale em VIP Server e após reinício).
	local dayKey = math.floor(os.time() / 86400)
	if profile.Cooldowns[InfiniteCatalog.ReplayDayKey] ~= dayKey then
		profile.Cooldowns[InfiniteCatalog.ReplayDayKey] = dayKey
		profile.Cooldowns[InfiniteCatalog.ReplayGoldKey] = 0
	end
	local replayUsed = profile.Cooldowns[InfiniteCatalog.ReplayGoldKey] or 0
	local replayPaid = math.clamp(InfiniteCatalog.ReplayDailyGoldCap - replayUsed, 0, replayGold)
	profile.Cooldowns[InfiniteCatalog.ReplayGoldKey] = replayUsed + replayPaid
	DataService.PushSection(player, "Cooldowns")
	local gold = freshGold + replayPaid
	local shards = 0
	local crestsGranted = 0
	for _, checkpoint in InfiniteCatalog.NewCheckpoints(run.PaidThrough, cleared, bestBefore) do
		shards += InfiniteCatalog.CheckpointShards(checkpoint)
		if crestRandom:NextNumber() < INFINITE.CrestChancePerCheckpoint then
			local rarity = InfiniteCatalog.CheckpointCrestRarity(checkpoint)
			local crestId = pickCrestId(rarity)
			if crestId ~= nil then
				local uid = ProgressionService.GrantCrest(player, crestId, "Infinite", nil)
				if uid ~= nil then
					crestsGranted += 1
				else
					gold += CREST_SELL_GOLD[rarity] or 0
					NetworkService.Notify(
						player,
						"Warning",
						"InfiniteDropFull",
						"Inventário de Brasões cheio: o drop do checkpoint virou ouro."
					)
				end
			end
		end
	end

	run.PaidThrough = cleared
	modes.InfiniteBestWave = math.max(bestBefore, cleared)
	profile.Stats.InfiniteBestWave = math.max(profile.Stats.InfiniteBestWave, cleared)
	modes.InfiniteCheckpointWave = math.max(modes.InfiniteCheckpointWave, InfiniteCatalog.CheckpointFor(cleared))

	local grantResult = EconomyService.Grant(player, { Gold = gold, MarketShards = shards }, {
		Source = "Infinite",
		Reason = `Infinite:{run.StartWave}-{cleared}`,
		ApplyBoosts = false,
		ShowPopup = true,
	})
	DataService.PushSection(player, "Stats")
	local granted: RewardBundle = table.clone(grantResult.Granted)
	if crestsGranted > 0 then
		NetworkService.Notify(player, "Success", "InfiniteCrest", "Um Brasão caiu no checkpoint!")
	end
	return granted
end

-- Liquidação final de uma corrida (derrota, Timeout, Retreat ou saída). DENTRO do lock.
local function settleInfiniteInside(
	player: Player,
	run: InfiniteRun,
	summary: CombatEngine.BattleSummary?
): RewardBundle
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return {}
	end
	local granted = bankInfinite(player, run) or {}
	if summary ~= nil then
		profile.Stats.UltimatesUsed += summary.UltimatesUsed
		profile.Stats.InterruptsLanded += summary.InterruptsLanded
	end
	DataService.PushSection(player, "Stats")
	local wavesThisRun = math.max(0, run.Cleared - run.StartWave + 1)
	local result: ServiceTypes.BattleResult = {
		StageId = InfiniteCatalog.StageId,
		Mode = "Infinite",
		Victory = wavesThisRun > 0,
		Stars = 0,
		FirstClear = false,
		UltimatesUsed = if summary ~= nil then summary.UltimatesUsed else 0,
		InterruptsLanded = if summary ~= nil then summary.InterruptsLanded else 0,
		DurationTicks = if summary ~= nil then summary.DurationTicks else 0,
	}
	GameEvents.BattleEnded:Fire(player, result)
	return granted
end

local function settleInfinite(player: Player, run: InfiniteRun, summary: CombatEngine.BattleSummary?): RewardBundle
	if run.Settled then
		return {}
	end
	run.Settled = true
	local reward: RewardBundle = {}
	local function settleFn(): Types.Response<RewardBundle>
		return NetworkSchema.Ok(settleInfiniteInside(player, run, summary))
	end
	-- Jogador saindo: sem espera (o perfil é liberado logo depois). Lock ocupado => liquida direto (sem yield).
	local response = if player.Parent == nil
		then PlayerLockService.RunLocked(player, settleFn)
		else runLockedWithRetry(player, settleFn)
	if not response.Ok and player.Parent == nil and DataService.GetProfile(player) ~= nil then
		response = settleFn()
	end
	if response.Ok then
		reward = response.Data
	else
		warn(`[ModeManager] não foi possível liquidar o Infinito de {player.UserId}: {response.Message}`)
	end
	if infiniteRuns[player] == run then
		infiniteRuns[player] = nil
	end
	return reward
end

local function bankInfiniteCheckpoint(player: Player, run: InfiniteRun)
	local response = runLockedWithRetry(player, function()
		if run.Settled then
			return NetworkSchema.Ok(true)
		end
		local granted = bankInfinite(player, run)
		if granted ~= nil then
			NetworkService.Notify(
				player,
				"Success",
				"InfiniteCheckpoint",
				`Checkpoint da onda {run.PaidThrough} salvo!`
			)
		end
		return NetworkSchema.Ok(true)
	end)
	if not response.Ok then
		warn(`[ModeManager] checkpoint do Infinito de {player.UserId} adiado: {response.Message}`)
	end
end

local function handleStartInfinite(
	player: Player,
	request: NetworkSchema.StartInfiniteRequest
): Types.Response<Types.BattleStartPacket>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local lockedReason = infiniteUnlockFailure(profile)
	if lockedReason ~= nil then
		return NetworkSchema.Fail("RequirementNotMet", lockedReason)
	end
	if contexts[player] ~= nil and CombatEngine.GetBattleId(player) == nil then
		contexts[player] = nil
	end
	if infiniteRuns[player] ~= nil and CombatEngine.GetBattleId(player) == nil and infiniteRuns[player].Settled then
		infiniteRuns[player] = nil
	end
	if contexts[player] ~= nil or infiniteRuns[player] ~= nil or CombatEngine.GetBattleId(player) ~= nil then
		AntiAbuseService.RecordInvalidState(player, "StartInfinite:Busy")
		return NetworkSchema.Fail("Busy", "já existe uma batalha em andamento")
	end
	local team = TeamService.BuildCombatants(player)
	if team == nil then
		return NetworkSchema.Fail("RequirementNotMet", "monte um time com pelo menos um herói")
	end

	local startWave = InfiniteCatalog.StartWave(request.FromCheckpoint, profile.Modes.InfiniteCheckpointWave)
	local run: InfiniteRun = {
		BattleId = "",
		StartWave = startWave,
		Cleared = startWave - 1,
		PaidThrough = startWave - 1,
		Settled = false,
	}
	local speed = math.clamp(math.floor(profile.Settings.BattleSpeed), 1, MonetizationService.GetMaxBattleSpeed(player))
	local params: CombatEngine.BattleParams = {
		StageId = InfiniteCatalog.StageId,
		ArenaThemeId = InfiniteCatalog.ArenaThemeId,
		Allies = team.Allies,
		Waves = { InfiniteCatalog.BuildWave(startWave) },
		Speed = speed,
		AutoBattle = profile.Settings.AutoBattle,
		IsEndless = false,
		DummyResetTicks = 0,
		Seed = nil,
		External = {
			OnFinished = function(summary: CombatEngine.BattleSummary)
				task.spawn(function()
					local reward = settleInfinite(player, run, summary)
					CombatEngine.FinalizeBattle(summary.BattleId, reward, 0)
				end)
			end,
			NextWave = function(_battleId: string, clearedWave: number): { CombatantSetup }?
				local absolute = run.StartWave + clearedWave - 1
				run.Cleared = math.max(run.Cleared, absolute)
				if InfiniteCatalog.IsCheckpoint(absolute) then
					task.spawn(bankInfiniteCheckpoint, player, run)
				end
				return InfiniteCatalog.BuildWave(absolute + 1)
			end,
		},
		MaxTicks = InfiniteCatalog.MaxTicks,
		WaveRecoverFraction = InfiniteCatalog.WaveRecoverFraction,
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
	infiniteRuns[player] = run
	if player.Parent ~= nil then
		continueGeneration[player] = (continueGeneration[player] or 0) + 1
	end
	reportClientStart(player)
	return NetworkSchema.Ok(packet)
end

local function handleInfiniteOverview(
	player: Player,
	_request: NetworkSchema.EmptyRequest
): Types.Response<Types.InfiniteOverview>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	return NetworkSchema.Ok({
		BestWave = profile.Modes.InfiniteBestWave,
		CheckpointWave = profile.Modes.InfiniteCheckpointWave,
		CheckpointEvery = INFINITE.CheckpointEvery,
	})
end

-- Batalha encerrada de fora (Retreat/saída/erro): paga o acumulado. A batalha já saiu do engine.
local function onInfiniteStopped(player: Player, battleId: string, _reason: string)
	local run = infiniteRuns[player]
	if run == nil or run.BattleId ~= battleId then
		return
	end
	task.spawn(settleInfinite, player, run, nil)
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

function ModeManagerService.Init() end

-- Saída do jogador: liquida as ondas não pagas ANTES de limpar a corrida (Settled impede pagar duas vezes).
local function settleLeavingInfinite(player: Player)
	local leavingRun = infiniteRuns[player]
	if leavingRun ~= nil and not leavingRun.Settled then
		settleInfinite(player, leavingRun, nil)
	end
end

function ModeManagerService.Start()
	CombatEngine.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.StartBattle, { UsePlayerLock = true }, handleStartBattle)
	NetworkService.HandleRequest(NetworkSchema.Requests.RetreatBattle, { UsePlayerLock = true }, handleRetreat)
	NetworkService.HandleClientEvent(NetworkSchema.ClientEvents.UseUltimate, handleUseUltimate)
	NetworkService.HandleRequest(NetworkSchema.Requests.StartInfinite, { UsePlayerLock = true }, handleStartInfinite)
	NetworkService.HandleRequest(
		NetworkSchema.Requests.GetInfiniteOverview,
		{ UsePlayerLock = false },
		handleInfiniteOverview
	)

	CombatEngine.BattleFinished:Connect(onBattleFinished)
	CombatEngine.BattleStopped:Connect(onInfiniteStopped)
	-- Rede de segurança independente da ordem dos PlayerRemoving: o perfil ainda existe quando é liberado.
	GameEvents.ProfileReleasing:Connect(function(player: Player, _profile: Types.ProfileData)
		settleLeavingInfinite(player)
	end)
	CombatEngine.BattleStopped:Connect(function(player: Player, battleId: string, _reason: string)
		local context = contexts[player]
		if context ~= nil and context.BattleId == battleId then
			contexts[player] = nil
		end
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		continueGeneration[player] = nil
		lastEndedBattle[player] = nil
		contexts[player] = nil
		settleLeavingInfinite(player)
		infiniteRuns[player] = nil
	end)
end

local service: ServiceTypes.Service = ModeManagerService
assert(service ~= nil, "ModeManagerService não cumpre Service")

return ModeManagerService
