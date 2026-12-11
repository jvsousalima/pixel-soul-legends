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
local RunService = game:GetService("RunService")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local HeroCatalog: Types.Catalog<Types.HeroDef> = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog: Types.Catalog<Types.PetDef> = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local GameEvents = require("../GameEvents")
local ServerConstants = require("../ServerConstants")
local ServiceTypes = require("../ServiceTypes")
local AntiAbuseService = require("./AntiAbuseService")
local DataService = require("./DataService")
local NetworkService = require("./NetworkService")
local PlayerLockService = require("./PlayerLockService")

export type EntitlementProvider = {
	OwnsGamepass: (player: Player, key: Types.GamepassKey) -> boolean,
	IsVip: (player: Player) -> boolean,
}

export type MailDraft = ServiceTypes.MailDraft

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

-- =====================================================================
-- Mailbox (Wave 4A): entrega, caixa de entrada cross-server e resgate idempotente
-- =====================================================================
--[[
	Entrega (DeliverMail):
	- Destinatário carregado NESTE servidor e caixa com espaço: grava em Profile.Mailbox.Items dentro do lock.
	- Caso contrário (offline, outro servidor, lock ocupado, caixa lotada): grava na caixa de entrada pendente
	  (DataStore "MailInbox_v1", chave "u<UserId>") com deliveryId. Entrega repetida do mesmo deliveryId nunca duplica.
	- A caixa pendente é drenada no login e a cada MAIL_DRAIN_INTERVAL s, nunca além de GameConstants.Mailbox.MaxItems:
	  uma caixa lotada NUNCA apaga itens, as entregas novas esperam na caixa pendente.
	- Item vindo da caixa pendente tem Id "d<deliveryId>"; ele só é confirmado (removido da pendente) MAIL_ACK_DELAY s
	  depois de aplicado ao perfil (ou no logout), dando tempo do autosave do perfil. Enquanto isso o Id impede reaplicar.
]]

local MAIL = GameConstants.Mailbox
local MAIL_STORE_NAME = "MailInbox_v1"
local MAIL_PENDING_CAP = 200
local MAIL_DONE_CAP = 300
local MAIL_DONE_RETENTION_SECONDS = 14 * 86400
local MAIL_DRAIN_INTERVAL = 60
local MAIL_ACK_DELAY = 45
local MAIL_MAX_ATTACHMENTS = 24
local MAIL_MAX_REWARD_UNITS = 20
local MAIL_SUBJECT_MAX = 60
local MAIL_BODY_MAX = 400
local MAIL_MAX_EXPIRY_SECONDS = 365 * 86400

export type MailInboxBackend = {
	Name: string,
	Update: (key: string, transform: (old: any) -> any) -> boolean,
	Get: (key: string) -> (boolean, any),
}

type PendingMail = {
	DeliveryId: string,
	Subject: string,
	Body: string,
	Reward: Types.RewardBundle,
	Attachments: Types.MailAttachments?,
	SentAt: number,
	ExpiresAt: number,
}

local mailBackend: MailInboxBackend? = nil
local mailCounter = 0
local mailRandom = Random.new()
local mailDraining: { [Player]: boolean } = setmetatable({}, { __mode = "k" }) :: any
-- Player -> deliveryId -> instante em que foi aplicado ao perfil (ainda não confirmado na caixa pendente).
local mailApplied: { [Player]: { [string]: number } } = setmetatable({}, { __mode = "k" }) :: any

local function mailDeepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy: { [any]: any } = {}
	for key, entry in value :: { [any]: any } do
		copy[key] = mailDeepCopy(entry)
	end
	return copy
end

local function inboxKey(userId: number): string
	return `u{string.format("%d", userId)}`
end

local function createMemoryMailBackend(): MailInboxBackend
	local data: { [string]: any } = {}
	return {
		Name = "Memory",
		Update = function(key: string, transform: (old: any) -> any): boolean
			local ok, result = pcall(transform, mailDeepCopy(data[key]))
			if not ok then
				return false
			end
			if result ~= nil then
				data[key] = mailDeepCopy(result)
			end
			return true
		end,
		Get = function(key: string): (boolean, any)
			return true, mailDeepCopy(data[key])
		end,
	}
end

local function createDataStoreMailBackend(): MailInboxBackend?
	local dataStore: any = nil
	local attempts = if RunService:IsStudio() then 1 else 3
	for index = 1, attempts do
		local ok = pcall(function()
			local store = game:GetService("DataStoreService"):GetDataStore(MAIL_STORE_NAME) :: any
			store:GetAsync("__probe")
			dataStore = store
		end)
		if ok and dataStore ~= nil then
			break
		end
		if index < attempts then
			task.wait(index)
		end
	end
	if dataStore == nil then
		return nil
	end
	local function attempt(fn: () -> any): (boolean, any)
		for index = 1, 3 do
			local ok, result = pcall(fn)
			if ok then
				return true, result
			end
			if index < 3 then
				task.wait(0.5 * index)
			end
		end
		return false, nil
	end
	return {
		Name = "DataStore",
		Update = function(key: string, transform: (old: any) -> any): boolean
			local ok = attempt(function(): any
				return dataStore:UpdateAsync(key, transform)
			end)
			return ok
		end,
		Get = function(key: string): (boolean, any)
			return attempt(function(): any
				return dataStore:GetAsync(key)
			end)
		end,
	}
end

local unavailableMailBackend: MailInboxBackend = {
	Name = "Unavailable",
	Update = function(_key: string, _transform: (old: any) -> any): boolean
		return false
	end,
	Get = function(_key: string): (boolean, any)
		return false, nil
	end,
}

-- DataStore real; sem API só em Studio cai em memória. Em produção indisponível = falha tratada (nunca grava local).
local function getMailBackend(): MailInboxBackend
	if mailBackend ~= nil then
		return mailBackend
	end
	local created = createDataStoreMailBackend()
	if mailBackend ~= nil then
		return mailBackend
	end
	if created ~= nil then
		mailBackend = created
		return created
	end
	if RunService:IsStudio() then
		warn("[EconomyService] MailInbox: DataStore indisponível no Studio; usando fallback em memória.")
		local memory = createMemoryMailBackend()
		mailBackend = memory
		return memory
	end
	warn("[EconomyService] MailInbox: DataStore indisponível; entregas offline falham até a API voltar.")
	return unavailableMailBackend
end

local function newDeliveryId(userId: number): string
	local ok, guid = pcall(function(): string
		return (game:GetService("HttpService") :: any):GenerateGUID(false)
	end)
	if ok and type(guid) == "string" and #guid > 0 and #guid <= 40 then
		return guid
	end
	mailCounter += 1
	return string.format("%x-%x-%x-%x", os.time(), userId % 65536, mailCounter, mailRandom:NextInteger(0, 0xFFFFFF))
end

local function cleanText(value: unknown, maxLength: number): string?
	if type(value) ~= "string" then
		return nil
	end
	local text = value :: string
	if #text > maxLength then
		text = string.sub(text, 1, maxLength)
	end
	return text
end

local function cleanIdList(value: unknown, byId: { [string]: unknown }): { string }?
	if type(value) ~= "table" then
		return nil
	end
	local list: { string } = {}
	for _, entry in value :: { unknown } do
		if type(entry) ~= "string" or byId[entry] == nil then
			return nil
		end
		table.insert(list, entry)
	end
	if #list > MAIL_MAX_REWARD_UNITS then
		return nil
	end
	return list
end

-- Cópia validada do bundle (só campos conhecidos, quantias inteiras finitas). GearIds não é suportado.
local function maxBalanceOf(currency: Types.CurrencyId): number
	return CURRENCY.Rules[currency].MaxBalance
end

local function sanitizeMailReward(reward: unknown): Types.RewardBundle?
	if type(reward) ~= "table" then
		return nil
	end
	local source = reward :: { [string]: unknown }
	local clean: Types.RewardBundle = {}
	local function amount(key: string): number?
		local value = source[key]
		if value == nil then
			return 0
		end
		if not isValidAmount(value) then
			return nil
		end
		return value :: number
	end
	local gold, boundGems, marketShards, accountXp =
		amount("Gold"), amount("BoundGems"), amount("MarketShards"), amount("AccountXp")
	if gold == nil or boundGems == nil or marketShards == nil or accountXp == nil then
		return nil
	end
	if gold > 0 then
		clean.Gold = math.min(gold, maxBalanceOf("Gold"))
	end
	if boundGems > 0 then
		clean.BoundGems = math.min(boundGems, maxBalanceOf("BoundGems"))
	end
	if marketShards > 0 then
		clean.MarketShards = math.min(marketShards, maxBalanceOf("MarketShards"))
	end
	if accountXp > 0 then
		clean.AccountXp = accountXp
	end
	if source.GearIds ~= nil and #(source.GearIds :: { unknown }) > 0 then
		return nil
	end
	if source.HeroIds ~= nil then
		local ids = cleanIdList(source.HeroIds, HeroCatalog.ById :: any)
		if ids == nil then
			return nil
		end
		if #ids > 0 then
			clean.HeroIds = ids
		end
	end
	if source.PetIds ~= nil then
		local ids = cleanIdList(source.PetIds, PetCatalog.ById :: any)
		if ids == nil then
			return nil
		end
		if #ids > 0 then
			clean.PetIds = ids
		end
	end
	if source.TitleId ~= nil then
		if type(source.TitleId) ~= "string" or #(source.TitleId :: string) > GameConstants.Network.MaxIdLength then
			return nil
		end
		clean.TitleId = source.TitleId :: string
	end
	if source.Soulbound == true then
		clean.Soulbound = true
	end
	return clean
end

local function validAttachmentList(list: unknown, idField: string, byId: { [string]: unknown }): { any }?
	if list == nil then
		return {}
	end
	if type(list) ~= "table" then
		return nil
	end
	local copies: { any } = {}
	for _, entry in list :: { unknown } do
		if type(entry) ~= "table" then
			return nil
		end
		local instance = entry :: { [string]: unknown }
		local uid = instance.Uid
		local defId = instance[idField]
		if
			type(uid) ~= "string"
			or #(uid :: string) == 0
			or #(uid :: string) > GameConstants.Network.MaxIdLength
			or type(defId) ~= "string"
			or byId[defId :: string] == nil
			or type(instance.IsSoulbound) ~= "boolean"
			or type(instance.IsPaidOrigin) ~= "boolean"
			or type(instance.ResaleLockUntil) ~= "number"
		then
			return nil
		end
		table.insert(copies, mailDeepCopy(instance))
	end
	return copies
end

-- Clona e valida anexos. Retorna (copia|nil, valido). Tabela sem nenhum item vira nil.
local function sanitizeAttachments(attachments: Types.MailAttachments?): (Types.MailAttachments?, boolean)
	if attachments == nil then
		return nil, true
	end
	if type(attachments) ~= "table" then
		return nil, false
	end
	local heroes = validAttachmentList(attachments.Heroes, "HeroId", HeroCatalog.ById :: any)
	local pets = validAttachmentList(attachments.Pets, "PetId", PetCatalog.ById :: any)
	local gear = validAttachmentList(attachments.Gear, "GearId", GearCatalog.ById :: any)
	local crests = validAttachmentList(attachments.Crests, "CrestId", CrestCatalog.ById :: any)
	if heroes == nil or pets == nil or gear == nil or crests == nil then
		return nil, false
	end
	local total = #heroes + #pets + #gear + #crests
	if total > MAIL_MAX_ATTACHMENTS then
		return nil, false
	end
	if total == 0 then
		return nil, true
	end
	local clean: Types.MailAttachments = {}
	if #heroes > 0 then
		clean.Heroes = heroes
	end
	if #pets > 0 then
		clean.Pets = pets
	end
	if #gear > 0 then
		clean.Gear = gear
	end
	if #crests > 0 then
		clean.Crests = crests
	end
	return clean, true
end

local function buildPendingMail(draft: ServiceTypes.MailDraft, deliveryId: string): PendingMail?
	if type(draft) ~= "table" then
		return nil
	end
	local subject = cleanText(draft.Subject, MAIL_SUBJECT_MAX)
	local body = cleanText(draft.Body, MAIL_BODY_MAX)
	local reward = sanitizeMailReward(draft.Reward)
	if subject == nil or body == nil or reward == nil then
		return nil
	end
	local attachments, attachmentsOk = sanitizeAttachments(draft.Attachments)
	if not attachmentsOk then
		return nil
	end
	local lifetime = MAIL.DefaultExpirySeconds
	local requested = draft.ExpiresInSeconds
	if requested ~= nil then
		if type(requested) ~= "number" or requested ~= requested or requested <= 0 or requested == math.huge then
			return nil
		end
		lifetime = math.min(math.floor(requested), MAIL_MAX_EXPIRY_SECONDS)
	end
	local now = os.time()
	return {
		DeliveryId = deliveryId,
		Subject = subject,
		Body = body,
		Reward = reward,
		Attachments = attachments,
		SentAt = now,
		ExpiresAt = now + math.max(1, lifetime),
	}
end

local function appliedIdsOf(profile: Types.ProfileData): { [string]: number }
	local ids = profile.Mailbox.AppliedIds
	if ids == nil then
		ids = {}
		profile.Mailbox.AppliedIds = ids
	end
	return ids :: { [string]: number }
end

local function appendMailItem(profile: Types.ProfileData, id: string, mail: PendingMail)
	table.insert(profile.Mailbox.Items, {
		Id = id,
		Subject = mail.Subject,
		Body = mail.Body,
		Reward = mailDeepCopy(mail.Reward),
		Attachments = mailDeepCopy(mail.Attachments),
		SentAt = mail.SentAt,
		ExpiresAt = mail.ExpiresAt,
		Claimed = false,
	})
end

-- Grava na caixa pendente. Idempotente por deliveryId. Retorna (true, nil) ou (false, "Unavailable" | "InboxFull").
local function enqueueMail(userId: number, mail: PendingMail): (boolean, string?)
	local outcome = ""
	local reached = getMailBackend().Update(inboxKey(userId), function(old: any): any
		outcome = ""
		local inbox: { Pending: { PendingMail }, Done: { [string]: number } } = if type(old) == "table"
			then old
			else { Pending = {}, Done = {} }
		if type(inbox.Pending) ~= "table" then
			inbox.Pending = {}
		end
		if type(inbox.Done) ~= "table" then
			inbox.Done = {}
		end
		if inbox.Done[mail.DeliveryId] ~= nil then
			outcome = "Duplicate"
			return nil
		end
		for _, entry in inbox.Pending do
			if entry.DeliveryId == mail.DeliveryId then
				outcome = "Duplicate"
				return nil
			end
		end
		if #inbox.Pending >= MAIL_PENDING_CAP then
			outcome = "InboxFull"
			return nil
		end
		table.insert(inbox.Pending, mailDeepCopy(mail))
		outcome = "Added"
		return inbox
	end)
	if not reached then
		return false, "Unavailable"
	end
	if outcome == "InboxFull" then
		return false, "InboxFull"
	end
	return true, nil
end

-- Remove da caixa pendente (e registra em Done) as entregas já aplicadas e seguras.
local function ackMail(userId: number, deliveryIds: { string }): boolean
	if #deliveryIds == 0 then
		return true
	end
	local now = os.time()
	return getMailBackend().Update(inboxKey(userId), function(old: any): any
		if type(old) ~= "table" then
			return nil
		end
		local inbox = old :: { [string]: any }
		local pending: { PendingMail } = if type(inbox.Pending) == "table" then inbox.Pending else {}
		local done: { [string]: number } = if type(inbox.Done) == "table" then inbox.Done else {}
		local ackSet: { [string]: boolean } = {}
		for _, id in deliveryIds do
			ackSet[id] = true
			done[id] = now
		end
		local kept: { PendingMail } = {}
		for _, entry in pending do
			if not ackSet[entry.DeliveryId] then
				table.insert(kept, entry)
			end
		end
		local cutoff = now - MAIL_DONE_RETENTION_SECONDS
		local count = 0
		for id, at in done do
			if at < cutoff then
				done[id] = nil
			else
				count += 1
			end
		end
		if count > MAIL_DONE_CAP then
			local ordered: { { Id: string, At: number } } = {}
			for id, at in done do
				table.insert(ordered, { Id = id, At = at })
			end
			table.sort(ordered, function(a, b)
				return a.At < b.At
			end)
			for index = 1, count - MAIL_DONE_CAP do
				done[ordered[index].Id] = nil
			end
		end
		inbox.Pending = kept
		inbox.Done = done
		return inbox
	end)
end

local function ackAppliedMail(player: Player, userId: number, force: boolean): boolean
	local applied = mailApplied[player]
	if applied == nil then
		return true
	end
	local now = os.time()
	local ready: { string } = {}
	for id, at in applied do
		if force or now - at >= MAIL_ACK_DELAY then
			table.insert(ready, id)
		end
	end
	if #ready == 0 then
		return true
	end
	if ackMail(userId, ready) then
		for _, id in ready do
			applied[id] = nil
		end
		return true
	end
	return false
end

-- Aplica ao perfil as entregas pendentes (até o espaço livre) e confirma as antigas. Pode yieldar (DataStore).
local function drainMail(player: Player)
	if mailDraining[player] == true then
		return
	end
	mailDraining[player] = true
	local userId = player.UserId
	local reached, inbox = getMailBackend().Get(inboxKey(userId))
	if reached and type(inbox) == "table" and type(inbox.Pending) == "table" and #inbox.Pending > 0 then
		local pending = inbox.Pending :: { PendingMail }
		PlayerLockService.RunLocked(player, function(): Types.Response<boolean>
			local profile = profileOf(player)
			if profile == nil then
				return NetworkSchema.Ok(false)
			end
			local applied = mailApplied[player]
			if applied == nil then
				applied = {}
				mailApplied[player] = applied
			end
			local items = profile.Mailbox.Items
			local persisted = appliedIdsOf(profile)
			local changed = false
			for _, mail in pending do
				if applied[mail.DeliveryId] == nil then
					if persisted[mail.DeliveryId] ~= nil then
						-- Já entregue em sessão anterior (e talvez resgatado): só confirma na caixa pendente.
						applied[mail.DeliveryId] = os.time()
					else
						local id = "d" .. mail.DeliveryId
						local present = false
						for _, item in items do
							if item.Id == id then
								present = true
								break
							end
						end
						if present then
							persisted[mail.DeliveryId] = os.time()
							applied[mail.DeliveryId] = os.time()
						elseif #items < MAIL.MaxItems then
							appendMailItem(profile, id, mail)
							persisted[mail.DeliveryId] = os.time()
							applied[mail.DeliveryId] = os.time()
							changed = true
						end
					end
				end
			end
			if changed then
				DataService.PushSection(player, "Mailbox")
			end
			return NetworkSchema.Ok(changed)
		end)
	end
	if player.Parent == Players then
		ackAppliedMail(player, userId, false)
	end
	mailDraining[player] = nil
end

local function validUserId(userId: unknown): boolean
	return type(userId) == "number" and userId == userId and userId > 0 and (userId :: number) % 1 == 0
end

-- Entrega direta (sem deliveryId do chamador): grava no perfil online com espaço, no lock. Retorna true se gravou.
local function deliverDirect(player: Player, mail: PendingMail): (boolean, boolean)
	local profile = profileOf(player)
	if profile == nil then
		return false, false
	end
	local delivered = false
	local full = false
	PlayerLockService.RunLocked(player, function(): Types.Response<boolean>
		if #profile.Mailbox.Items >= MAIL.MaxItems then
			full = true
			return NetworkSchema.Ok(false)
		end
		local number = profile.Mailbox.NextMailId
		profile.Mailbox.NextMailId = number + 1
		appendMailItem(profile, "m" .. string.format("%d", number), mail)
		delivered = true
		DataService.PushSection(player, "Mailbox")
		return NetworkSchema.Ok(true)
	end)
	return delivered, full
end

-- Entrega com deliveryId do chamador: SEMPRE passa pela caixa pendente (fonte única de dedupe) e depois drena o
-- jogador se ele estiver online aqui. Idempotente: repetir o mesmo deliveryId nunca cria outro correio.
local function deliverMailWithId(userId: number, draft: ServiceTypes.MailDraft, deliveryId: string): (boolean, string?)
	if not validUserId(userId) or type(deliveryId) ~= "string" or #deliveryId == 0 or #deliveryId > 40 then
		return false, "InvalidDraft"
	end
	local mail = buildPendingMail(draft, deliveryId)
	if mail == nil then
		return false, "InvalidDraft"
	end
	local player = Players:GetPlayerByUserId(userId)
	local profile = if player ~= nil then profileOf(player) else nil
	if profile ~= nil and profile.Mailbox.AppliedIds ~= nil and profile.Mailbox.AppliedIds[deliveryId] ~= nil then
		return true, nil
	end
	local ok, reason = enqueueMail(userId, mail)
	if not ok then
		return false, reason
	end
	if player == nil or profile == nil then
		return true, "Queued"
	end
	drainMail(player)
	local applied = mailApplied[player]
	if (applied ~= nil and applied[deliveryId] ~= nil) or appliedIdsOf(profile)[deliveryId] ~= nil then
		return true, nil
	end
	return true, if #profile.Mailbox.Items >= MAIL.MaxItems then "MailboxFull" else "Queued"
end

-- Sem deliveryId: id novo a cada chamada. Online com espaço grava direto (sem yield); senão usa a caixa pendente.
local function deliverMail(userId: number, draft: ServiceTypes.MailDraft): (boolean, string?)
	if not validUserId(userId) then
		return false, "InvalidDraft"
	end
	local deliveryId = newDeliveryId(userId)
	local mail = buildPendingMail(draft, deliveryId)
	if mail == nil then
		return false, "InvalidDraft"
	end
	local player = Players:GetPlayerByUserId(userId)
	local full = false
	if player ~= nil then
		local delivered, wasFull = deliverDirect(player, mail)
		if delivered then
			return true, nil
		end
		full = wasFull
	end
	local ok, reason = enqueueMail(userId, mail)
	if not ok then
		return false, reason
	end
	if player ~= nil and not full then
		task.spawn(drainMail, player)
	end
	return true, if full then "MailboxFull" else "Queued"
end

-- ---------------------------------------------------------------------
-- Resgate
-- ---------------------------------------------------------------------

local function countEntries(map: { [string]: unknown }): number
	local count = 0
	for _ in map do
		count += 1
	end
	return count
end

local function listSize(list: { unknown }?): number
	if list == nil then
		return 0
	end
	return #list
end

local function claimCapacity(player: Player, base: number, gamepass: Types.GamepassKey, bonus: number): number
	if entitlements.OwnsGamepass(player, gamepass) then
		return base + bonus
	end
	return base
end

local function isMailExpired(item: Types.MailItem): boolean
	return item.ExpiresAt > 0 and item.ExpiresAt <= os.time()
end

-- Aplica UM correio por inteiro (tudo-ou-nada). Dentro do lock, sem yield. Retorna (true) ou (false, "InventoryFull").
local function applyMailItem(player: Player, profile: Types.ProfileData, item: Types.MailItem): (boolean, string?)
	local inventory = GameConstants.Inventory
	local attachments = item.Attachments
	local reward = item.Reward
	local heroNeed = listSize(reward.HeroIds) + (if attachments ~= nil then listSize(attachments.Heroes) else 0)
	local petNeed = listSize(reward.PetIds) + (if attachments ~= nil then listSize(attachments.Pets) else 0)
	local gearNeed = if attachments ~= nil then listSize(attachments.Gear) else 0
	local crestNeed = if attachments ~= nil then listSize(attachments.Crests) else 0
	if
		(
			heroNeed > 0
			and countEntries(profile.Inventory.Heroes :: any) + heroNeed
				> claimCapacity(player, inventory.BaseHeroCapacity, "BiggerBag", inventory.BiggerBagBonus)
		)
		or (petNeed > 0 and countEntries(profile.Inventory.Pets :: any) + petNeed > claimCapacity(
			player,
			inventory.BasePetCapacity,
			"MorePetStorage",
			inventory.MorePetStorageBonus
		))
		or (gearNeed > 0 and countEntries(profile.Inventory.Gear :: any) + gearNeed > claimCapacity(
			player,
			inventory.BaseGearCapacity,
			"BiggerBag",
			inventory.BiggerBagBonus
		))
		or (
			crestNeed > 0
			and countEntries(profile.Inventory.Crests :: any) + crestNeed
				> claimCapacity(player, inventory.BaseCrestCapacity, "BiggerBag", inventory.BiggerBagBonus)
		)
	then
		return false, "InventoryFull"
	end

	-- Moedas além de MaxBalance nunca são engolidas: o correio fica na caixa até haver espaço.
	local capped: { Types.CurrencyId } = { "Gold", "BoundGems", "MarketShards" }
	for _, currency in capped do
		local amount = (reward :: any)[currency]
		if type(amount) == "number" and amount > 0 then
			if profile.Currencies[currency] + amount > maxBalanceOf(currency :: Types.CurrencyId) then
				return false, "CurrencyFull"
			end
		end
	end

	-- Daqui em diante nada falha: a capacidade de tudo já foi garantida.
	if attachments ~= nil then
		local delta = DataService.NewInventoryDelta()
		local indexChanged = false
		local heroesList: { Types.HeroInstance } = attachments.Heroes or {}
		for _, source in heroesList do
			local hero: Types.HeroInstance = mailDeepCopy(source)
			hero.Uid = DataService.NewUid(profile, "h")
			hero.GearUids = {}
			hero.CrestUid = nil
			hero.Locked = false
			profile.Inventory.Heroes[hero.Uid] = hero
			indexChanged = indexChanged or not profile.Index.Heroes[hero.HeroId]
			profile.Index.Heroes[hero.HeroId] = true
			table.insert(delta.HeroesUpsert, hero)
		end
		local petsList: { Types.PetInstance } = attachments.Pets or {}
		for _, source in petsList do
			local pet: Types.PetInstance = mailDeepCopy(source)
			pet.Uid = DataService.NewUid(profile, "p")
			pet.Locked = false
			profile.Inventory.Pets[pet.Uid] = pet
			indexChanged = indexChanged or not profile.Index.Pets[pet.PetId]
			profile.Index.Pets[pet.PetId] = true
			if pet.IsShiny then
				indexChanged = indexChanged or not profile.Index.ShinyPets[pet.PetId]
				profile.Index.ShinyPets[pet.PetId] = true
			end
			table.insert(delta.PetsUpsert, pet)
		end
		local gearList: { Types.GearInstance } = attachments.Gear or {}
		for _, source in gearList do
			local gear: Types.GearInstance = mailDeepCopy(source)
			gear.Uid = DataService.NewUid(profile, "g")
			gear.EquippedTo = nil
			gear.Locked = false
			profile.Inventory.Gear[gear.Uid] = gear
			table.insert(delta.GearUpsert, gear)
		end
		local crestsList: { Types.CrestInstance } = attachments.Crests or {}
		for _, source in crestsList do
			local crest: Types.CrestInstance = mailDeepCopy(source)
			crest.Uid = DataService.NewUid(profile, "c")
			crest.EquippedTo = nil
			crest.Locked = false
			profile.Inventory.Crests[crest.Uid] = crest
			table.insert(delta.CrestsUpsert, crest)
		end
		DataService.PushInventoryDelta(player, delta)
		if indexChanged then
			DataService.PushSection(player, "Index")
		end
	end

	grant(player, reward, {
		Source = "Mail",
		Reason = "Correio: " .. item.Subject,
		ShowPopup = false,
	})

	-- Só depois de tudo aplicado.
	item.Claimed = true
	local items = profile.Mailbox.Items
	local position = table.find(items, item)
	if position ~= nil then
		table.remove(items, position)
	end
	return true, nil
end

local function mailClaimResult(
	profile: Types.ProfileData,
	claimed: { string },
	failed: { string }
): Types.MailClaimResult
	return { ClaimedIds = claimed, FailedIds = failed, Currencies = table.clone(profile.Currencies) }
end

local function handleClaimMail(
	player: Player,
	request: NetworkSchema.ClaimMailRequest
): Types.Response<Types.MailClaimResult>
	local profile = profileOf(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
	end
	local target: Types.MailItem? = nil
	for _, item in profile.Mailbox.Items do
		if item.Id == request.MailId then
			target = item
			break
		end
	end
	if target == nil then
		return NetworkSchema.Fail("NotFound", "correio não encontrado")
	end
	if target.Claimed then
		return NetworkSchema.Fail("AlreadyClaimed", "correio já resgatado")
	end
	if isMailExpired(target) and target.Attachments == nil then
		return NetworkSchema.Fail("Expired", "correio expirado")
	end
	local ok = applyMailItem(player, profile, target)
	if ok then
		DataService.PushSection(player, "Mailbox")
		return NetworkSchema.Ok(mailClaimResult(profile, { request.MailId }, {}))
	end
	return NetworkSchema.Ok(mailClaimResult(profile, {}, { request.MailId }))
end

local function handleClaimAllMail(
	player: Player,
	_request: NetworkSchema.TxOnlyRequest
): Types.Response<Types.MailClaimResult>
	local profile = profileOf(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
	end
	local snapshot = table.clone(profile.Mailbox.Items)
	local claimed: { string } = {}
	local failed: { string } = {}
	for _, item in snapshot do
		if not item.Claimed and not (isMailExpired(item) and item.Attachments == nil) then
			local ok = applyMailItem(player, profile, item)
			if ok then
				table.insert(claimed, item.Id)
			else
				table.insert(failed, item.Id)
			end
		end
	end
	if #claimed > 0 then
		DataService.PushSection(player, "Mailbox")
	end
	return NetworkSchema.Ok(mailClaimResult(profile, claimed, failed))
end

local function registerMailHandlers()
	NetworkService.HandleRequest(NetworkSchema.Requests.ClaimMail, { UsePlayerLock = true }, handleClaimMail)
	NetworkService.HandleRequest(NetworkSchema.Requests.ClaimAllMail, { UsePlayerLock = true }, handleClaimAllMail)
end

local function startMail()
	registerMailHandlers()
	trove:Add(GameEvents.ProfileLoaded:Connect(function(player: Player, _data: Types.ProfileData)
		task.spawn(drainMail, player)
	end))
	trove:Add(GameEvents.ProfileReleasing:Connect(function(player: Player, _data: Types.ProfileData)
		local userId = player.UserId
		task.spawn(function()
			-- Se a confirmação falhar, mantém mailApplied (nunca reaplica nesta sessão) e o AppliedIds do perfil cobre o resto.
			if ackAppliedMail(player, userId, true) then
				mailApplied[player] = nil
			end
			mailDraining[player] = nil
		end)
	end))
	local running = true
	trove:Add(function()
		running = false
	end)
	task.spawn(function()
		while running do
			task.wait(MAIL_DRAIN_INTERVAL)
			for _, player in Players:GetPlayers() do
				if profileOf(player) ~= nil then
					task.spawn(drainMail, player)
				end
			end
		end
	end)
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
	startMail()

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
	DeliverMail = deliverMail,
	DeliverMailWithId = deliverMailWithId,
	SetMailInboxBackend = function(backend: MailInboxBackend?)
		mailBackend = backend
	end,
	-- Extras
	GetFriendsInServer = getFriendsInServer,
	SetEntitlementProvider = function(provider: EntitlementProvider)
		entitlements = provider
	end,
}

local _conformance: ServiceTypes.EconomyServiceApi = EconomyService
return EconomyService
