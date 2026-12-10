--!strict
--[[
	BadgeAwardService.luau — Concessão segura de Badges, títulos e fila para o BadgeService (Agente 3B).

	Fluxo:
	1. Eventos do jogo (GameEvents) e uma varredura periódica avaliam as regras de cada badge sobre o
	   ProfileData (Stats/Account/Index/Team/Guild/Quests). Regras são puras e idempotentes.
	2. Concessão INTERNA e idempotente: profile.Badges.Awarded[Key] (cache; nunca concede duas vezes) +
	   Pending[Key] + título em Titles.Owned + recompensa via EconomyService.Grant (Source "Badge").
	   Todo o caminho é sem yield, então roda de forma atômica mesmo quando o evento nasce fora do
	   mutex do jogador (ProfileLoaded, varredura periódica).
	3. Fila assíncrona para o BadgeService REAL: UserHasBadgeAsync/AwardBadge em pcall, com retry e
	   backoff exponencial (GameConstants.Badges), um item por QueueIntervalSeconds para respeitar rate
	   limits. Pending só é limpo quando a Roblox confirma; no próximo login os Pending são reprocessados.
	4. BadgeId = 0 (ainda sem badge no Creator Hub): aviso limpo UMA vez por chave e a concessão
	   interna vale normalmente; o Pending é mantido para a concessão real quando o id for preenchido.

	Badges de Raid/World Boss/PvP/Guilda/Infinite só disparam na Etapa 2, mas as regras já leem os
	campos de ProfileData.Stats/Guild (a varredura periódica cobre as que não têm GameEvent).
]]

local BadgeService = game:GetService("BadgeService")
local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local BadgeCatalog = require("@game/ReplicatedStorage/Shared/Constants/BadgeCatalog")
local TitleCatalog = require("@game/ReplicatedStorage/Shared/Constants/TitleCatalog")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local IndexService = require("./IndexService")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi

type Rule = (profile: Types.ProfileData) -> boolean

type QueueItem = {
	Player: Player,
	Profile: Types.ProfileData,
	Key: string,
	Attempts: number,
	NextAt: number, -- os.clock()
}

local RANK: { [string]: number } = GameConstants.Rarity.Rank :: any
local BADGES = GameConstants.Badges
local SWEEP_SECONDS = 60

local BadgeAwardService = {}

-- ---------------------------------------------------------------------
-- Regras
-- ---------------------------------------------------------------------

-- Alguma unidade já descoberta (Index) com raridade >= minRank.
local function hasDiscoveredRarity(profile: Types.ProfileData, minRank: number): boolean
	for heroId, seen in profile.Index.Heroes do
		if seen then
			local definition = HeroCatalog.ById[heroId]
			if definition ~= nil and RANK[definition.Rarity] >= minRank then
				return true
			end
		end
	end
	for petId, seen in profile.Index.Pets do
		if seen then
			local definition = PetCatalog.ById[petId]
			if definition ~= nil and RANK[definition.Rarity] >= minRank then
				return true
			end
		end
	end
	return false
end

local function hasFullTeam(profile: Types.ProfileData): boolean
	local slots = GameConstants.Team.HeroSlots
	for slot = 1, slots do
		local uid = profile.Team.HeroUids[slot]
		if uid == nil or uid == "" or profile.Inventory.Heroes[uid] == nil then
			return false
		end
	end
	local petUid = profile.Team.PetUid
	return petUid ~= "" and profile.Inventory.Pets[petUid] ~= nil
end

local RULES: { [string]: Rule } = {
	-- Onboarding
	FirstSummon = function(profile)
		return profile.Gacha.TotalSummons >= 1
	end,
	FirstVictory = function(profile)
		return profile.Stats.BattlesWon >= 1
	end,
	FullTeam = hasFullTeam,
	FirstPetHatched = function(profile)
		return profile.Stats.PetsHatched >= 1
	end,
	-- Progressão
	Chapter1 = function(profile)
		return profile.Account.HighestChapterCleared >= 1
	end,
	Chapter5 = function(profile)
		return profile.Account.HighestChapterCleared >= 5
	end,
	Chapter10 = function(profile)
		return profile.Account.HighestChapterCleared >= 10
	end,
	Level25 = function(profile)
		return profile.Account.Level >= 25
	end,
	Level50 = function(profile)
		return profile.Account.Level >= 50
	end,
	FirstAwakening = function(profile)
		return profile.Stats.HeroesAwakened >= 1
	end,
	-- Maestria / Endgame (Etapa 2)
	FirstRaid = function(profile)
		return profile.Stats.RaidsCleared >= 1
	end,
	AbyssRaid = function(profile)
		return profile.Stats.AbyssRaidsCleared >= 1
	end,
	InfiniteWave50 = function(profile)
		return profile.Stats.InfiniteBestWave >= 50
	end,
	WorldBossParticipant = function(profile)
		return profile.Stats.WorldBossParticipations >= 1
	end,
	PvPWins10 = function(profile)
		return profile.Stats.PvPWins >= 10
	end,
	-- Coleção / Sorte
	MythicUnit = function(profile)
		return hasDiscoveredRarity(profile, RANK.Mythic)
	end,
	SecretOrDivineUnit = function(profile)
		return hasDiscoveredRarity(profile, RANK.Secret)
	end,
	ShinyPet = function(profile)
		return profile.Stats.ShinyPetsHatched >= 1 or next(profile.Index.ShinyPets) ~= nil
	end,
	IndexHalf = function(profile)
		return IndexService.GetCompletionPercent(profile) >= 0.5
	end,
	-- Social / Retenção
	JoinGuild = function(profile)
		return profile.Guild.GuildId ~= ""
	end,
	Login7Days = function(profile)
		return profile.Quests.Login.BestStreak >= 7
	end,
}

-- ---------------------------------------------------------------------
-- Fila do BadgeService
-- ---------------------------------------------------------------------

local queue: { QueueItem } = {}
-- Thread do consumidor, estacionada enquanto a fila está vazia (sem polling); enqueue a acorda.
local parkedWorker: thread? = nil
local queued: { [Player]: { [string]: boolean } } = {}
local warnedMissingId: { [string]: boolean } = {}

local function enqueue(player: Player, profile: Types.ProfileData, key: string)
	local definition = BadgeCatalog.ById[key]
	if definition == nil then
		return
	end
	if definition.BadgeId <= 0 then
		-- Sem badge no Creator Hub: concessão interna vale; Pending é mantido para o futuro.
		if not warnedMissingId[key] then
			warnedMissingId[key] = true
			warn(`[BadgeAwardService] {key}: BadgeId = 0 (badge ainda não criada); concedida apenas internamente.`)
		end
		return
	end
	local playerQueued = queued[player]
	if playerQueued == nil then
		playerQueued = {}
		queued[player] = playerQueued
	end
	if playerQueued[key] == true then
		return
	end
	playerQueued[key] = true
	table.insert(queue, { Player = player, Profile = profile, Key = key, Attempts = 0, NextAt = 0 })
	local worker = parkedWorker
	if worker ~= nil then
		parkedWorker = nil
		task.spawn(worker)
	end
end

local function dropQueueItem(item: QueueItem)
	local index = table.find(queue, item)
	if index ~= nil then
		table.remove(queue, index)
	end
	local playerQueued = queued[item.Player]
	if playerQueued ~= nil then
		playerQueued[item.Key] = nil
	end
end

local function scheduleRetry(item: QueueItem)
	item.Attempts += 1
	if item.Attempts > BADGES.MaxRetries then
		-- Mantém Pending no perfil: será reprocessado no próximo login.
		warn(`[BadgeAwardService] {item.Key}: desistindo após {BADGES.MaxRetries} tentativas (Pending mantido).`)
		dropQueueItem(item)
		return
	end
	item.NextAt = os.clock() + BADGES.RetryBaseSeconds * 2 ^ (item.Attempts - 1)
end

local function processItem(item: QueueItem)
	local player = item.Player
	if player.Parent == nil or DataService.GetProfile(player) ~= item.Profile then
		dropQueueItem(item)
		return
	end
	local definition = BadgeCatalog.ById[item.Key]
	if definition == nil or definition.BadgeId <= 0 then
		dropQueueItem(item)
		return
	end

	local userId = player.UserId
	local badgeId = definition.BadgeId

	local okHas, hasBadge = pcall(function(): boolean
		return BadgeService:UserHasBadgeAsync(userId, badgeId)
	end)
	local confirmed = false
	if okHas then
		if hasBadge then
			confirmed = true
		else
			local okAward, awarded = pcall(function(): boolean
				return BadgeService:AwardBadge(userId, badgeId)
			end)
			confirmed = okAward and awarded
		end
	end

	-- O perfil pode ter sido liberado durante o yield.
	if DataService.GetProfile(player) ~= item.Profile then
		dropQueueItem(item)
		return
	end
	if confirmed then
		item.Profile.Badges.Pending[item.Key] = nil
		dropQueueItem(item)
		DataService.PushSection(player, "Badges")
	else
		scheduleRetry(item)
	end
end

local function nextReadyItem(): QueueItem?
	local now = os.clock()
	for _, item in queue do
		if item.NextAt <= now then
			return item
		end
	end
	return nil
end

-- ---------------------------------------------------------------------
-- Concessão
-- ---------------------------------------------------------------------

local function copyAwardedTitles(profile: Types.ProfileData): Types.TitleData
	local owned = table.clone(profile.Titles.Owned)
	return { Owned = owned, Equipped = profile.Titles.Equipped }
end

-- Sem yield. Marca como concedida ANTES de pagar (nunca duplica).
local function award(player: Player, profile: Types.ProfileData, key: string)
	local definition = BadgeCatalog.ById[key]
	if definition == nil or profile.Badges.Awarded[key] ~= nil then
		return
	end

	profile.Badges.Awarded[key] = os.time()
	profile.Badges.Pending[key] = true

	local titleId = definition.TitleId or ""
	if titleId ~= "" then
		if TitleCatalog.ById[titleId] ~= nil then
			profile.Titles.Owned[titleId] = true
		else
			titleId = ""
			warn(`[BadgeAwardService] {key}: título inexistente no TitleCatalog.`)
		end
	end

	EconomyService.Grant(player, definition.Reward, {
		Source = "Badge",
		Reason = "badge:" .. key,
		ShowPopup = true,
	})

	DataService.PushSection(player, "Badges")
	if titleId ~= "" then
		DataService.PushSection(player, "Titles")
	end
	GameEvents.BadgeAwarded:Fire(player, key)
	NetworkService.SendBadgeAwarded(player, { BadgeKey = key, TitleId = titleId })
	enqueue(player, profile, key)
end

local evaluating: { [Player]: boolean } = {}
local reevaluate: { [Player]: boolean } = {}

-- Avalia todas as regras ainda não concedidas. Reentrante (um Grant pode disparar outros eventos).
local function evaluate(player: Player)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return
	end
	if evaluating[player] then
		reevaluate[player] = true
		return
	end
	evaluating[player] = true
	local ok, err = pcall(function()
		repeat
			reevaluate[player] = nil
			for _, key in BadgeCatalog.Order do
				if profile.Badges.Awarded[key] == nil then
					local rule = RULES[key]
					if rule ~= nil and rule(profile) then
						award(player, profile, key)
					end
				end
			end
		until reevaluate[player] ~= true
	end)
	evaluating[player] = nil
	reevaluate[player] = nil
	if not ok then
		warn(`[BadgeAwardService] erro ao avaliar badges de {player.UserId}: {err}`)
	end
end

-- ---------------------------------------------------------------------
-- EquipTitle
-- ---------------------------------------------------------------------

local function handleEquipTitle(
	player: Player,
	request: NetworkSchema.EquipTitleRequest
): Types.Response<Types.TitleData>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	if request.TitleId ~= "" then
		if TitleCatalog.ById[request.TitleId] == nil then
			return NetworkSchema.Fail("NotFound", "Título não encontrado.")
		end
		if profile.Titles.Owned[request.TitleId] ~= true then
			return NetworkSchema.Fail("RequirementNotMet", "Você ainda não possui este título.")
		end
	end
	profile.Titles.Equipped = request.TitleId
	DataService.PushSection(player, "Titles")
	return NetworkSchema.Ok(copyAwardedTitles(profile))
end

-- ---------------------------------------------------------------------
-- Ciclo de vida
-- ---------------------------------------------------------------------

function BadgeAwardService.Init() end

function BadgeAwardService.Start()
	for _, key in BadgeCatalog.Order do
		if RULES[key] == nil then
			warn(`[BadgeAwardService] badge {key} sem regra de concessão.`)
		end
	end

	NetworkService.HandleRequest(NetworkSchema.Requests.EquipTitle, { UsePlayerLock = true }, handleEquipTitle)

	GameEvents.ProfileLoaded:Connect(function(player: Player, profile: Types.ProfileData)
		-- Reprocessa o que ficou pendente no BadgeService e checa regras retroativamente.
		for key, pending in profile.Badges.Pending do
			if pending and profile.Badges.Awarded[key] ~= nil then
				enqueue(player, profile, key)
			end
		end
		evaluate(player)
	end)
	GameEvents.ProfileReleasing:Connect(function(player: Player, _profile: Types.ProfileData)
		evaluating[player] = nil
		reevaluate[player] = nil
		queued[player] = nil
		for index = #queue, 1, -1 do
			if queue[index].Player == player then
				table.remove(queue, index)
			end
		end
	end)

	GameEvents.UnitAcquired:Connect(function(player: Player, _event: ServiceTypes.UnitAcquiredEvent)
		evaluate(player)
	end)
	GameEvents.SummonCompleted:Connect(function(player: Player, _event: GameEvents.SummonCompletedEvent)
		evaluate(player)
	end)
	GameEvents.BattleEnded:Connect(function(player: Player, _result: ServiceTypes.BattleResult)
		evaluate(player)
	end)
	GameEvents.TeamChanged:Connect(function(player: Player)
		evaluate(player)
	end)
	GameEvents.AccountLevelChanged:Connect(function(player: Player, _oldLevel: number, _newLevel: number)
		evaluate(player)
	end)
	GameEvents.HeroAwakened:Connect(function(player: Player, _event: GameEvents.HeroAwakenedEvent)
		evaluate(player)
	end)
	GameEvents.LoginClaimed:Connect(function(player: Player, _consecutiveDays: number)
		evaluate(player)
	end)

	-- Consumidor da fila (1 chamada ao BadgeService por intervalo). Com a fila vazia a thread dorme
	-- até o próximo enqueue; com itens em backoff dorme até o mais próximo ficar pronto.
	task.spawn(function()
		while true do
			if #queue == 0 then
				parkedWorker = coroutine.running()
				coroutine.yield()
			else
				local item = nextReadyItem()
				if item ~= nil then
					local ok, err = pcall(function()
						processItem(item)
					end)
					if not ok then
						warn(`[BadgeAwardService] erro na fila de badges: {err}`)
						scheduleRetry(item)
					end
					task.wait(BADGES.QueueIntervalSeconds)
				else
					local earliest = math.huge
					for _, entry in queue do
						earliest = math.min(earliest, entry.NextAt)
					end
					task.wait(math.max(BADGES.QueueIntervalSeconds, earliest - os.clock()))
				end
			end
		end
	end)

	-- Varredura periódica: cobre badges sem GameEvent dedicado (Guilda, World Boss, Etapa 2).
	task.spawn(function()
		while true do
			task.wait(SWEEP_SECONDS)
			for _, player in Players:GetPlayers() do
				evaluate(player)
			end
		end
	end)
end

local _conformance: ServiceTypes.Service = BadgeAwardService
return BadgeAwardService
