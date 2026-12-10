--!strict
--[[
	EconomyService.luau — Moedas (Gold / BoundGems / PremiumGems / MarketShards), concessões, unidades,
	Friend Bonus, diminishing returns e recompensas offline.

	Regras:
	- Toda mutação roda DENTRO do mutex do jogador (HandleRequest com UsePlayerLock = true ou RunLocked).
	- TrySpend é tudo-ou-nada e só aceita inteiros finitos >= 0.
	- PremiumGems só entram por CreditPremiumGems (origens: Purchase, VipDaily, VipBonus).
	- Boosts (Friend Bonus, 2x Drops) só são aplicados em Grant com ApplyBoosts = true.
	  ApplyStageModifiers NÃO aplica boosts (somente diminishing returns + throttling), para não contar em dobro.
	- Entitlements (VIP / 2x Drops) são injetados pelo MonetizationService via SetEntitlementProvider.

	Funções extras: GetFriendsInServer, SetEntitlementProvider, ComputeOfflineWindow.
	Limitação: Grant ignora RewardBundle.GearIds (Gear/Crests são [ETAPA 2], sem catálogo/rolagem no Core);
	o aviso é registrado no log.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local HeroCatalog: Types.Catalog<Types.HeroDef> = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog: Types.Catalog<Types.PetDef> = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GameEvents = require("../GameEvents")
local ServerConstants = require("../ServerConstants")
local ServiceTypes = require("../ServiceTypes")
local AntiAbuseService = require("./AntiAbuseService")
local DataService = require("./DataService")
local NetworkService = require("./NetworkService")

export type EntitlementProvider = {
	OwnsGamepass: (player: Player, key: Types.GamepassKey) -> boolean,
	IsVip: (player: Player) -> boolean,
}

export type OfflineWindow = {
	SecondsAway: number,
	CapSeconds: number,
}

local ECONOMY = GameConstants.Economy
local CURRENCY = GameConstants.Currency
local PROGRESSION = GameConstants.Progression
local PREMIUM_GEMS_ID: Types.CurrencyId = "PremiumGems"

-- [BASE: calibrar no playtest] Multiplicador de MarketShards sob throttling silencioso (reduz drops negociáveis).
local THROTTLED_MARKET_SHARDS_MULTIPLIER = 0.25

-- Origens de BoundGems que geram o bônus VIP (+25% como PremiumGems).
local VIP_BONUS_SOURCES: { [string]: boolean } = {
	Story = true,
	Quest = true,
	Login = true,
	Badge = true,
	Index = true,
	Raid = true,
	WorldBoss = true,
}

-- Origens que nascem Soulbound (promoções e pacotes iniciais).
local SOULBOUND_SOURCES: { [string]: boolean } = {
	Code = true,
	StarterPack = true,
}

local PREMIUM_ORIGINS: { [string]: boolean } = {
	Purchase = true,
	VipDaily = true,
	VipBonus = true,
}

local FRIEND_LOOKUP_ATTEMPTS = 3

local trove = Trove.new()

local entitlements: EntitlementProvider = {
	OwnsGamepass = function(_player: Player, _key: Types.GamepassKey): boolean
		return false
	end,
	IsVip = function(_player: Player): boolean
		return false
	end,
}

-- Amigos no mesmo servidor: Player -> conjunto de amigos presentes.
local friends: { [Player]: { [Player]: boolean } } = {}
local friendCounts: { [Player]: number } = {}

-- =====================================================================
-- Utilidades
-- =====================================================================

local function isValidAmount(amount: unknown): boolean
	if type(amount) ~= "number" then
		return false
	end
	local n = amount :: number
	return n == n and n >= 0 and n ~= math.huge and n % 1 == 0
end

local function profileOf(player: Player): Types.ProfileData?
	return DataService.GetProfile(player)
end

local function logAudit(player: Player, event: string, detail: string)
	print(`[Economy] {event} UserId={player.UserId} {detail}`)
end

local function getBalance(player: Player, currency: Types.CurrencyId): number
	local profile = profileOf(player)
	if profile == nil then
		return 0
	end
	return profile.Currencies[currency]
end

-- Agrega custos por moeda (somando repetições). Retorna nil se algum custo for inválido.
local function aggregateCosts(costs: { Types.CurrencyCost }): { Types.CurrencyCost }?
	local merged: { Types.CurrencyCost } = {}
	local byCurrency: { [string]: Types.CurrencyCost } = {}
	for _, cost in costs do
		if CURRENCY.Rules[cost.Currency] == nil or not isValidAmount(cost.Amount) then
			return nil
		end
		local existing = byCurrency[cost.Currency]
		if existing ~= nil then
			existing.Amount += cost.Amount
		else
			local entry: Types.CurrencyCost = { Currency = cost.Currency, Amount = cost.Amount }
			byCurrency[cost.Currency] = entry
			table.insert(merged, entry)
		end
	end
	return merged
end

local function canAfford(player: Player, costs: { Types.CurrencyCost }): boolean
	local profile = profileOf(player)
	if profile == nil then
		return false
	end
	local totals = aggregateCosts(costs)
	if totals == nil then
		return false
	end
	for _, cost in totals do
		if profile.Currencies[cost.Currency] < cost.Amount then
			return false
		end
	end
	return true
end

local function trySpend(player: Player, costs: { Types.CurrencyCost }, reason: string): boolean
	local profile = profileOf(player)
	if profile == nil then
		return false
	end
	local totals = aggregateCosts(costs)
	if totals == nil then
		warn(`[EconomyService] TrySpend com custo inválido ({reason})`)
		return false
	end
	for _, cost in totals do
		if profile.Currencies[cost.Currency] < cost.Amount then
			return false
		end
	end
	-- Sem yield entre a checagem e a dedução: tudo-ou-nada.
	local goldSpent = 0
	local spentList: { Types.CurrencyCost } = {}
	for _, cost in totals do
		if cost.Amount > 0 then
			profile.Currencies[cost.Currency] -= cost.Amount
			table.insert(spentList, cost)
			if cost.Currency == "Gold" then
				goldSpent += cost.Amount
			end
		end
	end
	if goldSpent > 0 then
		profile.Stats.GoldSpent += goldSpent
	end
	DataService.PushSection(player, "Currencies")
	if goldSpent > 0 then
		DataService.PushSection(player, "Stats")
	end
	for _, spent in spentList do
		GameEvents.CurrencySpent:Fire(player, spent.Currency, spent.Amount)
	end
	return true
end

-- Estorno de um débito (respeita MaxBalance, desfaz GoldSpent e deixa auditoria). Dentro do lock.
local function refund(player: Player, cost: Types.CurrencyCost, reason: string): boolean
	local profile = profileOf(player)
	if profile == nil or not isValidAmount(cost.Amount) or CURRENCY.Rules[cost.Currency] == nil then
		return false
	end
	local before = profile.Currencies[cost.Currency]
	local after = math.min(CURRENCY.Rules[cost.Currency].MaxBalance, before + cost.Amount)
	profile.Currencies[cost.Currency] = after
	if cost.Currency == "Gold" then
		profile.Stats.GoldSpent = math.max(0, profile.Stats.GoldSpent - cost.Amount)
	end
	DataService.PushSection(player, "Currencies")
	logAudit(
		player,
		"Refund",
		`currency={cost.Currency} reason={reason} requested={cost.Amount} applied={after - before}`
	)
	return true
end

-- =====================================================================
-- Unidades
-- =====================================================================

local function createUnit(
	player: Player,
	kind: ServiceTypes.UnitKind,
	defId: string,
	options: ServiceTypes.UnitOptions
): string
	local profile = profileOf(player)
	if profile == nil then
		error("EconomyService.CreateUnit: perfil não carregado", 2)
	end

	local rarity: Types.Rarity
	if kind == "Hero" then
		local def = HeroCatalog.ById[defId]
		if def == nil then
			error(`EconomyService.CreateUnit: HeroId desconhecido '{defId}'`, 2)
		end
		rarity = def.Rarity
	else
		local def = PetCatalog.ById[defId]
		if def == nil then
			error(`EconomyService.CreateUnit: PetId desconhecido '{defId}'`, 2)
		end
		rarity = def.Rarity
	end

	local source: Types.AcquisitionSource = options.Source
	local soulbound = options.ForceSoulbound == true
		or SOULBOUND_SOURCES[source] == true
		or AntiAbuseService.GetTrustScore(player) < ServerConstants.Trust.SoulboundBelowTrustScore
	local paidOrigin = options.PaidOrigin == true
	local now = os.time()
	local isShiny = kind == "Pet" and options.IsShiny == true
	local delta = DataService.NewInventoryDelta()
	local uid: string
	local indexIsNew = false

	if kind == "Hero" then
		uid = DataService.NewUid(profile, "h")
		local hero: Types.HeroInstance = {
			Uid = uid,
			HeroId = defId,
			Level = 1,
			Xp = 0,
			Awakened = false,
			Duplicates = 0,
			GearUids = {},
			CrestUid = nil,
			Locked = false,
			IsSoulbound = soulbound,
			IsPaidOrigin = paidOrigin,
			Source = source,
			AcquiredAt = now,
			ResaleLockUntil = 0,
		}
		profile.Inventory.Heroes[uid] = hero
		indexIsNew = not profile.Index.Heroes[defId]
		profile.Index.Heroes[defId] = true
		table.insert(delta.HeroesUpsert, hero)
	else
		uid = DataService.NewUid(profile, "p")
		local pet: Types.PetInstance = {
			Uid = uid,
			PetId = defId,
			Level = 1,
			IsShiny = isShiny,
			Locked = false,
			IsSoulbound = soulbound,
			IsPaidOrigin = paidOrigin,
			Source = source,
			AcquiredAt = now,
			ResaleLockUntil = 0,
		}
		profile.Inventory.Pets[uid] = pet
		indexIsNew = not profile.Index.Pets[defId]
		profile.Index.Pets[defId] = true
		if isShiny then
			indexIsNew = indexIsNew or not profile.Index.ShinyPets[defId]
			profile.Index.ShinyPets[defId] = true
		end
		table.insert(delta.PetsUpsert, pet)
	end

	DataService.PushInventoryDelta(player, delta)
	if indexIsNew then
		DataService.PushSection(player, "Index")
	end
	GameEvents.UnitAcquired:Fire(player, {
		Kind = kind,
		DefId = defId,
		Uid = uid,
		Rarity = rarity,
		IsShiny = isShiny,
		Source = source,
	})
	return uid
end

local function removeUnits(player: Player, uids: { string }): boolean
	local profile = profileOf(player)
	if profile == nil then
		return false
	end
	local seen: { [string]: boolean } = {}
	local team = profile.Team
	for _, uid in uids do
		if type(uid) ~= "string" or seen[uid] then
			return false
		end
		seen[uid] = true
		local hero = profile.Inventory.Heroes[uid]
		local pet = profile.Inventory.Pets[uid]
		if hero == nil and pet == nil then
			return false
		end
		local locked = if hero ~= nil then hero.Locked else (pet :: Types.PetInstance).Locked
		if locked or team.PetUid == uid or table.find(team.HeroUids, uid) ~= nil then
			return false
		end
	end
	local delta = DataService.NewInventoryDelta()
	for _, uid in uids do
		if profile.Inventory.Heroes[uid] ~= nil then
			profile.Inventory.Heroes[uid] = nil
			table.insert(delta.HeroesRemoved, uid)
		else
			profile.Inventory.Pets[uid] = nil
			table.insert(delta.PetsRemoved, uid)
		end
	end
	DataService.PushInventoryDelta(player, delta)
	return true
end

-- =====================================================================
-- PremiumGems
-- =====================================================================

local function creditPremiumGems(
	player: Player,
	amount: number,
	origin: Types.PremiumGemsOrigin,
	referenceId: string
): boolean
	if PREMIUM_ORIGINS[origin] ~= true then
		warn(`[EconomyService] CreditPremiumGems com origem inválida '{tostring(origin)}'`)
		return false
	end
	if not isValidAmount(amount) or amount <= 0 then
		warn(`[EconomyService] CreditPremiumGems com quantidade inválida ({origin}/{referenceId})`)
		return false
	end
	local profile = profileOf(player)
	if profile == nil then
		return false
	end
	local maxBalance = CURRENCY.Rules[PREMIUM_GEMS_ID].MaxBalance
	local before = profile.Currencies.PremiumGems
	local after = math.min(maxBalance, before + amount)
	profile.Currencies.PremiumGems = after
	DataService.PushSection(player, "Currencies")
	logAudit(
		player,
		"CreditPremiumGems",
		`origin={origin} ref={referenceId} requested={amount} applied={after - before} balance={after}`
	)
	return true
end

-- =====================================================================
-- Friend Bonus
-- =====================================================================

local function getFriendsInServer(player: Player): number
	return friendCounts[player] or 0
end

local function getFriendBonus(player: Player): number
	return math.min(ECONOMY.FriendBonusMax, getFriendsInServer(player) * ECONOMY.FriendBonusPerFriend)
end

local function refreshFriendCount(player: Player)
	local set = friends[player]
	local count = 0
	if set ~= nil then
		for _ in set do
			count += 1
		end
	end
	local previous = friendCounts[player] or 0
	if previous ~= count then
		friendCounts[player] = count
		GameEvents.FriendsChanged:Fire(player, count)
		DataService.PushSession(player)
	end
end

local function linkFriends(a: Player, b: Player)
	local setA = friends[a]
	local setB = friends[b]
	if setA == nil or setB == nil then
		return
	end
	setA[b] = true
	setB[a] = true
	refreshFriendCount(a)
	refreshFriendCount(b)
end

local function checkFriendship(newPlayer: Player, other: Player)
	local ok, result = false, false
	for attempt = 1, FRIEND_LOOKUP_ATTEMPTS do
		ok, result = pcall(function()
			return newPlayer:IsFriendsWithAsync(other.UserId)
		end)
		if ok or newPlayer.Parent ~= Players or other.Parent ~= Players then
			break
		end
		task.wait(attempt)
	end
	if ok and result == true and newPlayer.Parent == Players and other.Parent == Players then
		linkFriends(newPlayer, other)
	end
end

local function onPlayerAdded(player: Player)
	friends[player] = {}
	friendCounts[player] = 0
	for _, other in Players:GetPlayers() do
		if other ~= player then
			task.spawn(checkFriendship, player, other)
		end
	end
end

local function onPlayerRemoving(player: Player)
	local set = friends[player]
	friends[player] = nil
	friendCounts[player] = nil
	if set ~= nil then
		for other in set do
			local otherSet = friends[other]
			if otherSet ~= nil then
				otherSet[player] = nil
				refreshFriendCount(other)
			end
		end
	end
end

-- =====================================================================
-- Conta (XP / nível) e boosts
-- =====================================================================

local function xpForLevel(level: number): number
	return math.floor(PROGRESSION.AccountXpBase * level ^ PROGRESSION.AccountXpExponent)
end

local function addAccountXp(player: Player, profile: Types.ProfileData, xp: number)
	local account = profile.Account
	local oldLevel = account.Level
	if oldLevel >= PROGRESSION.MaxAccountLevel then
		return
	end
	account.Xp += xp
	while account.Level < PROGRESSION.MaxAccountLevel do
		local needed = xpForLevel(account.Level)
		if account.Xp < needed then
			break
		end
		account.Xp -= needed
		account.Level += 1
	end
	if account.Level >= PROGRESSION.MaxAccountLevel then
		account.Xp = 0
	end
	DataService.PushSection(player, "Account")
	if account.Level ~= oldLevel then
		GameEvents.AccountLevelChanged:Fire(player, oldLevel, account.Level)
	end
end

local function boostMultiplier(player: Player): number
	local multiplier = 1 + getFriendBonus(player)
	if entitlements.OwnsGamepass(player, "DoubleDrops") then
		multiplier *= ECONOMY.DoubleDropsMultiplier
	end
	return multiplier
end

local function addCurrency(profile: Types.ProfileData, currency: Types.CurrencyId, amount: number): number
	local before = profile.Currencies[currency]
	local after = math.min(CURRENCY.Rules[currency].MaxBalance, before + amount)
	profile.Currencies[currency] = after
	return after - before
end

local function sanitizeAmount(value: number?): number
	if value == nil or value ~= value or value <= 0 or value == math.huge then
		return 0
	end
	return math.floor(value)
end

-- =====================================================================
-- Grant
-- =====================================================================

local function grant(
	player: Player,
	bundle: Types.RewardBundle,
	options: ServiceTypes.GrantOptions
): ServiceTypes.GrantResult
	local result: ServiceTypes.GrantResult = { Granted = {}, HeroUids = {}, PetUids = {} }
	local profile = profileOf(player)
	if profile == nil then
		warn(`[EconomyService] Grant sem perfil carregado ({options.Reason})`)
		return result
	end

	local multiplier = if options.ApplyBoosts == true then boostMultiplier(player) else 1
	local gold = math.floor(sanitizeAmount(bundle.Gold) * multiplier)
	local boundGems = sanitizeAmount(bundle.BoundGems)
	local marketShards = math.floor(sanitizeAmount(bundle.MarketShards) * multiplier)
	local accountXp = math.floor(sanitizeAmount(bundle.AccountXp) * multiplier)

	local granted: Types.RewardBundle = {}
	local currenciesChanged = false

	if gold > 0 then
		granted.Gold = addCurrency(profile, "Gold", gold)
		currenciesChanged = true
	end
	if boundGems > 0 then
		granted.BoundGems = addCurrency(profile, "BoundGems", boundGems)
		currenciesChanged = true
	end
	if marketShards > 0 then
		granted.MarketShards = addCurrency(profile, "MarketShards", marketShards)
		currenciesChanged = true
	end
	if currenciesChanged then
		DataService.PushSection(player, "Currencies")
	end

	-- Bônus VIP: +25% das BoundGems ganhas, creditado como PremiumGems (decisão aprovada).
	local vipBonus = 0
	if (granted.BoundGems or 0) > 0 and VIP_BONUS_SOURCES[options.Source] == true and entitlements.IsVip(player) then
		local bonus = math.floor((granted.BoundGems :: number) * ECONOMY.VipGemBonusPercent)
		if bonus > 0 and creditPremiumGems(player, bonus, "VipBonus", options.Reason) then
			vipBonus = bonus
		end
	end

	if accountXp > 0 then
		granted.AccountXp = accountXp
		addAccountXp(player, profile, accountXp)
	end

	local titleId = bundle.TitleId
	if titleId ~= nil and titleId ~= "" then
		profile.Titles.Owned[titleId] = true
		granted.TitleId = titleId
		DataService.PushSection(player, "Titles")
	end

	local forceSoulbound = options.ForceSoulbound == true or bundle.Soulbound == true
	if forceSoulbound then
		granted.Soulbound = true
	end

	local function createAll(kind: ServiceTypes.UnitKind, ids: { string }?, uids: { string }, list: { string })
		if ids == nil then
			return
		end
		for _, defId in ids do
			local ok, uidOrError = pcall(createUnit, player, kind, defId, {
				Source = options.Source,
				ForceSoulbound = forceSoulbound,
				PaidOrigin = options.PaidOrigin,
			})
			if ok then
				table.insert(uids, uidOrError :: string)
				table.insert(list, defId)
			else
				warn(`[EconomyService] Grant: falha ao criar {kind} '{defId}': {tostring(uidOrError)}`)
			end
		end
	end

	local heroIds: { string } = {}
	local petIds: { string } = {}
	createAll("Hero", bundle.HeroIds, result.HeroUids, heroIds)
	createAll("Pet", bundle.PetIds, result.PetUids, petIds)
	if #heroIds > 0 then
		granted.HeroIds = heroIds
	end
	if #petIds > 0 then
		granted.PetIds = petIds
	end

	if bundle.GearIds ~= nil and #bundle.GearIds > 0 then
		warn(`[EconomyService] Grant ignorou GearIds ({options.Reason}): Gear é [ETAPA 2]`)
	end

	result.Granted = granted
	if options.ShowPopup == true then
		NetworkService.SendRewardPopup(player, {
			Source = options.Source,
			Title = options.Reason,
			Reward = granted,
			PremiumGems = vipBonus,
		})
	end
	return result
end

-- =====================================================================
-- Estágios: diminishing returns + throttling silencioso
-- =====================================================================

-- Chamar UMA vez por vitória (incrementa a janela de farm). Não aplica boosts: o Grant com
-- ApplyBoosts = true cuida deles.
local function applyStageModifiers(
	player: Player,
	stage: Types.StageDef,
	bundle: Types.RewardBundle
): Types.RewardBundle
	local result = table.clone(bundle)
	local profile = profileOf(player)
	if profile == nil then
		return result
	end

	local rules = ECONOMY.DiminishingReturns
	local multiplier = 1
	if stage.EnemyLevel < profile.Account.Level - rules.LevelGap then
		local now = os.time()
		local window = profile.AntiFarm.Stages[stage.Id]
		if window == nil or now - window.WindowStartedAt >= rules.WindowSeconds then
			window = { Clears = 0, WindowStartedAt = now }
			profile.AntiFarm.Stages[stage.Id] = window
		end
		local over = window.Clears - rules.FreeClearsPerWindow
		if over > 0 then
			multiplier = math.max(rules.MinMultiplier, 1 - over * rules.DecayPerClear)
		end
		window.Clears += 1
	end

	if multiplier < 1 then
		if rules.AppliesToGold and result.Gold ~= nil then
			result.Gold = math.floor(result.Gold * multiplier)
		end
		if rules.AppliesToMarketShards and result.MarketShards ~= nil then
			result.MarketShards = math.floor(result.MarketShards * multiplier)
		end
	end

	if result.MarketShards ~= nil and AntiAbuseService.IsThrottled(player) then
		result.MarketShards = math.floor(result.MarketShards * THROTTLED_MARKET_SHARDS_MULTIPLIER)
	end
	return result
end

-- =====================================================================
-- Offline
-- =====================================================================

-- Janela = [max(LastLogoutAt, LastCollectedAt), LastLoginAt da sessão atual]. Resgatar grava
-- LastCollectedAt >= LastLoginAt, então só existe UM resgate por sessão (sem duplicar online).
local function computeOfflineWindow(player: Player, profile: Types.ProfileData): OfflineWindow?
	local account = profile.Account
	if account.LastLogoutAt <= 0 then
		return nil
	end
	local startAt = math.max(account.LastLogoutAt, profile.Offline.LastCollectedAt)
	local raw = account.LastLoginAt - startAt
	if raw <= 0 then
		return nil
	end
	local cap = ECONOMY.OfflineCapSeconds
	if entitlements.IsVip(player) then
		cap += ECONOMY.VipOfflineBonusSeconds
	end
	cap = math.min(cap, ECONOMY.MaxOfflineCapSeconds)
	local seconds = math.min(raw, cap)
	if seconds < ECONOMY.OfflineMinSeconds then
		return nil
	end
	return { SecondsAway = seconds, CapSeconds = cap }
end

local function offlineBaseReward(profile: Types.ProfileData, seconds: number): Types.RewardBundle
	local reward: Types.RewardBundle = {}
	local gold = math.floor(sanitizeAmount(profile.Offline.GoldPerSecond * seconds))
	local xp = math.floor(sanitizeAmount(profile.Offline.XpPerSecond * seconds))
	if gold > 0 then
		reward.Gold = gold
	end
	if xp > 0 then
		reward.AccountXp = xp
	end
	return reward
end

local function previewOffline(player: Player): Types.OfflinePreview?
	local profile = profileOf(player)
	if profile == nil then
		return nil
	end
	local window = computeOfflineWindow(player, profile)
	if window == nil then
		return nil
	end
	local base = offlineBaseReward(profile, window.SecondsAway)
	if base.Gold == nil and base.AccountXp == nil then
		return nil
	end
	local multiplier = boostMultiplier(player)
	local reward: Types.RewardBundle = {}
	if base.Gold ~= nil then
		reward.Gold = math.floor(base.Gold * multiplier)
	end
	if base.AccountXp ~= nil then
		reward.AccountXp = math.floor(base.AccountXp * multiplier)
	end
	return { SecondsAway = window.SecondsAway, CapSeconds = window.CapSeconds, Reward = reward }
end

local function setOfflineRate(player: Player, goldPerSecond: number, xpPerSecond: number)
	local profile = profileOf(player)
	if profile == nil then
		return
	end
	local function clean(value: number): number
		if value ~= value or value < 0 or value == math.huge then
			return 0
		end
		return value
	end
	profile.Offline.GoldPerSecond = clean(goldPerSecond)
	profile.Offline.XpPerSecond = clean(xpPerSecond)
end

local function registerHandlers()
	NetworkService.HandleRequest(
		NetworkSchema.Requests.ClaimOfflineRewards,
		{ UsePlayerLock = true },
		function(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.RewardBundle>
			local profile = profileOf(player)
			if profile == nil then
				return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
			end
			local window = computeOfflineWindow(player, profile)
			if window == nil then
				return NetworkSchema.Fail("RequirementNotMet", "nenhuma recompensa offline disponível")
			end
			local base = offlineBaseReward(profile, window.SecondsAway)
			if base.Gold == nil and base.AccountXp == nil then
				return NetworkSchema.Fail("RequirementNotMet", "nenhuma recompensa offline disponível")
			end
			-- Marca como coletado ANTES de conceder (sem yield entre os dois): idempotente por estado.
			profile.Offline.LastCollectedAt = os.time()
			local granted = grant(player, base, {
				Source = "Login",
				Reason = "Recompensa offline",
				ApplyBoosts = true,
				ShowPopup = false,
			})
			GameEvents.OfflineCollected:Fire(player, window.SecondsAway)
			return NetworkSchema.Ok(granted.Granted)
		end
	)
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

local function start()
	DataService.SetSessionProviders({
		GetFriendBonus = getFriendBonus,
		GetFriendsInServer = getFriendsInServer,
		PreviewOffline = previewOffline,
	})
	registerHandlers()

	trove:Connect(Players.PlayerAdded, onPlayerAdded)
	trove:Connect(Players.PlayerRemoving, onPlayerRemoving)
	for _, player in Players:GetPlayers() do
		onPlayerAdded(player)
	end
end

local EconomyService = {
	Init = function() end,
	Start = start,
	GetBalance = getBalance,
	CanAfford = canAfford,
	TrySpend = trySpend,
	Grant = grant,
	CreateUnit = createUnit,
	RemoveUnits = removeUnits,
	CreditPremiumGems = creditPremiumGems,
	Refund = refund,
	GetFriendBonus = getFriendBonus,
	ApplyStageModifiers = applyStageModifiers,
	PreviewOffline = previewOffline,
	SetOfflineRate = setOfflineRate,
	-- Extras
	GetFriendsInServer = getFriendsInServer,
	SetEntitlementProvider = function(provider: EntitlementProvider)
		entitlements = provider
	end,
}

local _conformance: ServiceTypes.EconomyServiceApi = EconomyService
return EconomyService
