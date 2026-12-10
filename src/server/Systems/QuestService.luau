--!strict
--[[
	QuestService.luau — Missões diárias/semanais e Daily Login de 7 dias (Agente 3B).

	- Períodos pelo relógio GLOBAL (os.time()), nunca pela memória do servidor: reiniciar um servidor
	  (inclusive VIP Server) não reinicia missões nem o login diário.
	    dia UTC    = os.time() // Quests.DaySeconds
	    semana UTC = (os.time() + Quests.WeekOffsetSeconds) // Quests.WeekSeconds
	- As missões do período são sorteadas de forma DETERMINÍSTICA (Random semeado pelo id do período),
	  então qualquer servidor gera o mesmo conjunto. Ao mudar o período, o progresso reinicia.
	- Progresso por GameEvents (os serviços donos já atualizaram Stats antes de disparar).
	- ClaimQuest / ClaimDailyLogin: marcam como resgatado ANTES de conceder, dentro do mutex.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local QuestCatalog = require("@game/ReplicatedStorage/Shared/Constants/QuestCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi

local QUESTS = GameConstants.Quests
local ROLLOVER_CHECK_SECONDS = 60

local QuestService = {}

-- ---------------------------------------------------------------------
-- Períodos e geração
-- ---------------------------------------------------------------------

local function currentDayId(now: number): number
	return now // QUESTS.DaySeconds
end

local function currentWeekId(now: number): number
	return (now + QUESTS.WeekOffsetSeconds) // QUESTS.WeekSeconds
end

-- Sorteio determinístico: Fisher-Yates com Random semeado pelo período.
local function pickQuestIds(period: Types.QuestPeriod, periodId: number, count: number): { string }
	local pool: { string } = {}
	for _, questId in QuestCatalog.Quests.Order do
		local definition = QuestCatalog.Quests.ById[questId]
		if definition ~= nil and definition.Period == period then
			table.insert(pool, questId)
		end
	end

	local salt = if period == "Daily" then 7919 else 104729
	local random = Random.new((periodId * 2654435761 + salt) % 2147483647)
	for index = #pool, 2, -1 do
		local swapIndex = random:NextInteger(1, index)
		pool[index], pool[swapIndex] = pool[swapIndex], pool[index]
	end

	local picked: { string } = {}
	for index = 1, math.min(count, #pool) do
		table.insert(picked, pool[index])
	end
	return picked
end

local function freshProgress(questIds: { string }): { [string]: Types.QuestProgress }
	local progress: { [string]: Types.QuestProgress } = {}
	for _, questId in questIds do
		progress[questId] = { Progress = 0, Claimed = false }
	end
	return progress
end

-- Garante que as missões do perfil correspondem ao período atual. Retorna true se mudou algo.
-- Sem yield: seguro de chamar de qualquer evento.
local function ensurePeriods(profile: Types.ProfileData, now: number): boolean
	local quests = profile.Quests
	local changed = false

	local dayId = currentDayId(now)
	if quests.DailyPeriodId ~= dayId then
		quests.DailyPeriodId = dayId
		quests.Daily = freshProgress(pickQuestIds("Daily", dayId, QUESTS.DailyCount))
		changed = true
	end

	local weekId = currentWeekId(now)
	if quests.WeeklyPeriodId ~= weekId then
		quests.WeeklyPeriodId = weekId
		quests.Weekly = freshProgress(pickQuestIds("Weekly", weekId, QUESTS.WeeklyCount))
		changed = true
	end
	return changed
end

local function findProgress(profile: Types.ProfileData, questId: string): Types.QuestProgress?
	local daily = profile.Quests.Daily[questId]
	if daily ~= nil then
		return daily
	end
	return profile.Quests.Weekly[questId]
end

-- ---------------------------------------------------------------------
-- Progresso por eventos
-- ---------------------------------------------------------------------

local function applyProgress(
	profile: Types.ProfileData,
	objective: Types.QuestObjective,
	amount: number,
	absolute: boolean
): boolean
	if amount <= 0 then
		return false
	end
	local changed = false
	for _, group in { profile.Quests.Daily, profile.Quests.Weekly } do
		for questId, progress in group do
			local definition = QuestCatalog.Quests.ById[questId]
			if definition ~= nil and definition.Objective == objective and not progress.Claimed then
				local value = if absolute then math.max(progress.Progress, amount) else progress.Progress + amount
				value = math.min(value, definition.Target)
				if value ~= progress.Progress then
					progress.Progress = value
					changed = true
				end
			end
		end
	end
	return changed
end

-- Aplica um lote de (objetivo, quantidade) e empurra "Quests" uma única vez.
local function track(
	player: Player,
	entries: { { Objective: Types.QuestObjective, Amount: number, Absolute: boolean? } }
)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return
	end
	local changed = ensurePeriods(profile, os.time())
	for _, entry in entries do
		if applyProgress(profile, entry.Objective, entry.Amount, entry.Absolute == true) then
			changed = true
		end
	end
	if changed then
		DataService.PushSection(player, "Quests")
	end
end

local function onBattleEnded(player: Player, result: ServiceTypes.BattleResult)
	local entries: { { Objective: Types.QuestObjective, Amount: number, Absolute: boolean? } } = {
		{ Objective = "UseUltimates", Amount = result.UltimatesUsed },
		{ Objective = "InterruptBoss", Amount = result.InterruptsLanded },
	}
	if result.Victory then
		table.insert(entries, { Objective = "WinBattles", Amount = 1 })
		if result.Mode == "Story" then
			table.insert(entries, { Objective = "ClearStoryStages", Amount = 1 })
		elseif result.Mode == "Raid" then
			table.insert(entries, { Objective = "ClearRaids", Amount = 1 })
		end
		if EconomyService.GetFriendBonus(player) > 0 then
			table.insert(entries, { Objective = "PlayWithFriends", Amount = 1 })
		end
		local profile = DataService.GetProfile(player)
		if profile ~= nil and result.Mode == "Infinite" then
			table.insert(entries, {
				Objective = "ReachInfiniteWave",
				Amount = profile.Stats.InfiniteBestWave,
				Absolute = true,
			})
		end
	end
	track(player, entries)
end

local function onSummonCompleted(player: Player, summon: GameEvents.SummonCompletedEvent)
	local entries: { { Objective: Types.QuestObjective, Amount: number, Absolute: boolean? } } = {
		{ Objective = "SummonTimes", Amount = summon.Count },
	}
	if summon.Kind == "Pet" then
		table.insert(entries, { Objective = "HatchPets", Amount = summon.Count })
	end
	track(player, entries)
end

-- ---------------------------------------------------------------------
-- Handlers
-- ---------------------------------------------------------------------

local function handleClaimQuest(
	player: Player,
	request: NetworkSchema.ClaimQuestRequest
): Types.Response<Types.RewardBundle>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	if ensurePeriods(profile, os.time()) then
		DataService.PushSection(player, "Quests")
	end

	local definition = QuestCatalog.Quests.ById[request.QuestId]
	local progress = findProgress(profile, request.QuestId)
	if definition == nil or progress == nil then
		return NetworkSchema.Fail("NotFound", "Missão não está ativa.")
	end
	if progress.Claimed then
		return NetworkSchema.Fail("AlreadyClaimed", "Missão já resgatada.")
	end
	if progress.Progress < definition.Target then
		return NetworkSchema.Fail("RequirementNotMet", "A missão ainda não foi concluída.")
	end

	progress.Claimed = true
	local result = EconomyService.Grant(player, definition.Reward, {
		Source = "Quest",
		Reason = "quest:" .. definition.Id,
		ShowPopup = true,
	})
	DataService.PushSection(player, "Quests")
	GameEvents.QuestClaimed:Fire(player, definition.Id)
	return NetworkSchema.Ok(result.Granted)
end

local function handleClaimDailyLogin(
	player: Player,
	_request: NetworkSchema.EmptyRequest
): Types.Response<Types.RewardBundle>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end

	local today = currentDayId(os.time())
	local login = profile.Quests.Login
	-- >= cobre também relógio retrocedido: nunca permite dois resgates no mesmo dia UTC.
	if login.LastClaimDay >= today then
		return NetworkSchema.Fail("AlreadyClaimed", "O login diário de hoje já foi resgatado.")
	end

	local cycleDay = math.clamp(login.CycleDay, 1, QUESTS.LoginCycleDays)
	local rewardDef = QuestCatalog.LoginRewards[cycleDay]
	if rewardDef == nil then
		return NetworkSchema.Fail("Internal", "Recompensa de login ausente.")
	end

	-- Pulou um dia => a sequência reinicia (o ciclo de 7 dias continua girando).
	if login.LastClaimDay ~= today - 1 then
		login.ConsecutiveDays = 0
	end
	login.ConsecutiveDays += 1
	login.BestStreak = math.max(login.BestStreak, login.ConsecutiveDays)
	login.LastClaimDay = today
	login.CycleDay = cycleDay % QUESTS.LoginCycleDays + 1

	local result = EconomyService.Grant(player, rewardDef.Reward, {
		Source = "Login",
		Reason = "daily_login:day" .. cycleDay,
		ShowPopup = true,
	})
	DataService.PushSection(player, "Quests")
	GameEvents.LoginClaimed:Fire(player, login.ConsecutiveDays)
	return NetworkSchema.Ok(result.Granted)
end

-- ---------------------------------------------------------------------
-- Ciclo de vida
-- ---------------------------------------------------------------------

function QuestService.Init() end

function QuestService.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.ClaimQuest, { UsePlayerLock = true }, handleClaimQuest)
	NetworkService.HandleRequest(
		NetworkSchema.Requests.ClaimDailyLogin,
		{ UsePlayerLock = true },
		handleClaimDailyLogin
	)

	GameEvents.ProfileLoaded:Connect(function(player: Player, profile: Types.ProfileData)
		if ensurePeriods(profile, os.time()) then
			DataService.PushSection(player, "Quests")
		end
	end)
	GameEvents.BattleEnded:Connect(onBattleEnded)
	GameEvents.SummonCompleted:Connect(onSummonCompleted)
	GameEvents.HeroLeveled:Connect(function(player: Player, event: GameEvents.HeroLeveledEvent)
		track(player, { { Objective = "LevelUpHeroes", Amount = event.Levels } })
	end)
	GameEvents.CurrencySpent:Connect(function(player: Player, currency: Types.CurrencyId, amount: number)
		if currency == "Gold" then
			track(player, { { Objective = "SpendGold", Amount = amount } })
		end
	end)
	GameEvents.OfflineCollected:Connect(function(player: Player, _seconds: number)
		track(player, { { Objective = "CollectOffline", Amount = 1 } })
	end)

	-- Virada de período com o jogador online: regenera e avisa o cliente.
	task.spawn(function()
		while true do
			task.wait(ROLLOVER_CHECK_SECONDS)
			local now = os.time()
			for _, player in Players:GetPlayers() do
				local profile = DataService.GetProfile(player)
				if profile ~= nil and ensurePeriods(profile, now) then
					DataService.PushSection(player, "Quests")
				end
			end
		end
	end)
end

local _conformance: ServiceTypes.Service = QuestService
return QuestService
