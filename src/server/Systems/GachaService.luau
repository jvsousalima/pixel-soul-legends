--!strict
--[[
	GachaService.luau — Summons com pity, odds transparentes e compliance (Agente 3B).

	Segurança / anti-dupe:
	- Toda a lógica roda dentro do mutex do jogador (HandleRequest com UsePlayerLock = true).
	- O RNG é do servidor (Random.new()); o cliente só escolhe banner, quantidade e moeda.
	- Ordem: valida -> PolicyService -> planeja os sorteios numa CÓPIA do pity -> checa capacidade ->
	  debita (TrySpend, tudo-ou-nada) -> aplica pity, unidades e Stats -> dispara GameEvents.
	  Falhar antes do débito não altera nada (o plano é descartado).

	Pity (por banner, em profile.Gacha.Pity[bannerId]):
	- Soft pity: a partir do summon SoftPityStart sem Lendário+, cada summon soma SoftPityRateStep à
	  chance de Lendário (as raridades menores são reescaladas); com os valores do Gate 1 Lendário+ fica garantido no 58º.
	- Hard pity: o summon número HardPity sem HardPityRarity+ é forçado a HardPityRarity ou superior.

	Compliance (CLAUDE.md §1.5): ComplianceService.CanUseCurrencyForGacha bloqueia PremiumGems quando
	ArePaidRandomItemsRestricted. GetDisplayOdds expõe taxa base e efetiva para a UI/auditoria.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GachaOdds = require("@game/ReplicatedStorage/Shared/Modules/GachaOdds")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local BannerCatalog = require("@game/ReplicatedStorage/Shared/Constants/BannerCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local ComplianceService = require("../Core/ComplianceService") :: ServiceTypes.ComplianceServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi

type Rarity = Types.Rarity
type BannerDef = Types.BannerDef
-- O analisador (luau-lsp 1.70) não resolve índices em mapas com chave de união de literais
-- ({ [Rarity]: T }); por isso os mapas internos usam chave string (Rarity é subtipo de string).
type RateMap = GachaOdds.RateMap
type BannerPity = Types.BannerPity

export type DisplayOdds = GachaOdds.DisplayOdds

type PlannedDrop = {
	Kind: "Hero" | "Pet",
	DefId: string,
	Rarity: Rarity,
	IsShiny: boolean,
	WasPity: boolean,
	IsNew: boolean,
	AutoSell: boolean,
}

local RARITY_ORDER: { Rarity } = GameConstants.Rarity.Order :: any
local RANK: RateMap = GameConstants.Rarity.Rank :: any
local SELL_GOLD: RateMap = GameConstants.Rarity.SellGold :: any
local AUTO_SELL_ALLOWED: { [string]: boolean } = GameConstants.Rarity.AutoSellAllowed :: any
local LEGENDARY_RANK = RANK.Legendary

local rng = Random.new()

local GachaService = {}

-- ---------------------------------------------------------------------
-- Taxas e pity (funções puras sobre banner + contadores)
-- ---------------------------------------------------------------------

local zeroPity = GachaOdds.ZeroPity

local function clonePity(pity: BannerPity): BannerPity
	return {
		SinceLegendaryOrBetter = pity.SinceLegendaryOrBetter,
		SinceHardPity = pity.SinceHardPity,
		TotalSummons = pity.TotalSummons,
	}
end

local function cloneCurrencies(source: Types.Currencies): Types.Currencies
	return {
		Gold = source.Gold,
		BoundGems = source.BoundGems,
		PremiumGems = source.PremiumGems,
		MarketShards = source.MarketShards,
	}
end

local function pickRarity(rates: RateMap): string
	return GachaOdds.PickRarity(rates, rng:NextNumber())
end

-- Raridade sorteada sem unidades no Pool: usa a raridade inferior mais próxima com unidades
-- (depois as superiores). Retorna nil só se o banner inteiro não tiver unidades.
local function resolvePool(banner: BannerDef, rarity: string): (string?, { string }?)
	local startRank = RANK[rarity]
	local pools: { [string]: { string } } = banner.Pool :: any
	for rank = startRank, 1, -1 do
		local candidate = RARITY_ORDER[rank]
		local pool = pools[candidate]
		if pool ~= nil and #pool > 0 then
			return candidate, pool
		end
	end
	for rank = startRank + 1, #RARITY_ORDER do
		local candidate = RARITY_ORDER[rank]
		local pool = pools[candidate]
		if pool ~= nil and #pool > 0 then
			return candidate, pool
		end
	end
	return nil, nil
end

-- Taxas exibidas na UI (Fase 3) e usadas em auditoria: mesmo módulo que sorteia (GachaOdds).
function GachaService.GetDisplayOdds(bannerId: string, profile: Types.ProfileData?): DisplayOdds?
	local banner = BannerCatalog.ById[bannerId]
	if banner == nil then
		return nil
	end
	local pity: BannerPity? = nil
	if profile ~= nil then
		pity = profile.Gacha.Pity[bannerId]
	end
	return GachaOdds.GetDisplayOdds(banner, pity)
end

-- ---------------------------------------------------------------------
-- Planejamento e confirmação
-- ---------------------------------------------------------------------

local function countKeys(map: { [string]: unknown }): number
	local count = 0
	for _ in map do
		count += 1
	end
	return count
end

local function isUnitSeen(profile: Types.ProfileData, kind: "Hero" | "Pet", defId: string, isShiny: boolean): boolean
	if kind == "Hero" then
		return profile.Index.Heroes[defId] == true
	end
	if isShiny then
		return profile.Index.ShinyPets[defId] == true
	end
	return profile.Index.Pets[defId] == true
end

-- Sorteia `count` unidades sem alterar o perfil. `pity` é uma cópia mutada localmente.
local function planSummons(
	profile: Types.ProfileData,
	banner: BannerDef,
	count: number,
	pity: BannerPity
): { PlannedDrop }?
	local kind: "Hero" | "Pet" = if banner.Kind == "Pet" then "Pet" else "Hero"
	local hardRank = RANK[banner.HardPityRarity]
	local planned: { PlannedDrop } = {}
	-- Descobertas feitas dentro deste mesmo lote (a 2ª cópia já não é "nova").
	local seenInBatch: { [string]: boolean } = {}

	for _ = 1, count do
		local rates, hardForced, softActive =
			GachaOdds.ComputeEffectiveRates(banner, pity.SinceLegendaryOrBetter, pity.SinceHardPity)
		local rolledRarity = pickRarity(rates)
		local rarity, pool = resolvePool(banner, rolledRarity)
		if rarity == nil or pool == nil then
			return nil
		end
		local defId = pool[rng:NextInteger(1, #pool)]
		local isShiny = false
		if kind == "Pet" and banner.ShinyChance > 0 then
			isShiny = rng:NextNumber() < banner.ShinyChance
		end

		local batchKey = `{kind}:{defId}:{if isShiny then "S" else "N"}`
		local isNew = not isUnitSeen(profile, kind, defId, isShiny) and seenInBatch[batchKey] ~= true
		seenInBatch[batchKey] = true

		-- Auto-sell: raridade marcada pelo jogador E permitida pelo contrato; nunca vende o que o
		-- Index ainda não conhece.
		local autoSellEnabled = profile.Gacha.AutoSellRarities[rarity] == true and AUTO_SELL_ALLOWED[rarity] == true
		-- [BASE: calibrar no playtest] Cópias de heróis com Awakening são material de Merge/Awakening: nunca auto-vendidas.
		if kind == "Hero" then
			local heroDef = HeroCatalog.ById[defId]
			if heroDef ~= nil and heroDef.AwakeningId ~= nil then
				autoSellEnabled = false
			end
		end

		local rank = RANK[rarity]
		table.insert(planned, {
			Kind = kind,
			DefId = defId,
			Rarity = rarity :: Rarity,
			IsShiny = isShiny,
			WasPity = hardForced or (softActive and rank >= LEGENDARY_RANK),
			IsNew = isNew,
			AutoSell = autoSellEnabled and not isNew,
		})

		-- Atualiza o pity local com a raridade REAL obtida.
		pity.TotalSummons += 1
		if rank >= LEGENDARY_RANK then
			pity.SinceLegendaryOrBetter = 0
		else
			pity.SinceLegendaryOrBetter += 1
		end
		if rank >= hardRank then
			pity.SinceHardPity = 0
		else
			pity.SinceHardPity += 1
		end
	end
	return planned
end

local function handleSummon(player: Player, request: NetworkSchema.SummonRequest): Types.Response<Types.SummonResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end

	local banner = BannerCatalog.ById[request.BannerId]
	if banner == nil then
		return NetworkSchema.Fail("NotFound", "Banner não encontrado.")
	end
	local now = os.time()
	if banner.StartsAt > 0 and now < banner.StartsAt then
		return NetworkSchema.Fail("InvalidState", "Este banner ainda não está disponível.")
	end
	if banner.EndsAt > 0 and now > banner.EndsAt then
		return NetworkSchema.Fail("Expired", "Este banner já terminou.")
	end

	if request.Count ~= 1 and request.Count ~= GameConstants.Gacha.MultiCount then
		return NetworkSchema.Fail("InvalidPayload", "Quantidade de summon inválida.")
	end
	if request.Count > GameConstants.Gacha.MaxSummonsPerRequest then
		return NetworkSchema.Fail("InvalidPayload", "Quantidade de summon inválida.")
	end
	if table.find(banner.AllowedCurrencies, request.Currency) == nil then
		return NetworkSchema.Fail("InvalidPayload", "Moeda não aceita neste banner.")
	end
	-- Compliance: Paid Random Items. Também cobre Policy ainda não resolvida (tratada como restrita).
	if not ComplianceService.CanUseCurrencyForGacha(player, request.Currency) then
		return NetworkSchema.Fail("PolicyRestricted", "Esta moeda não pode ser usada em Summons na sua região.")
	end

	-- 1) Planejamento (sem tocar no perfil).
	local pityWorking: BannerPity = zeroPity()
	local storedPity = profile.Gacha.Pity[banner.Id]
	if storedPity ~= nil then
		pityWorking = clonePity(storedPity)
	end
	local planned = planSummons(profile, banner, request.Count, pityWorking)
	if planned == nil then
		return NetworkSchema.Fail("InvalidState", "Este banner não tem unidades disponíveis.")
	end

	-- 2) Capacidade: só conta o que NÃO será auto-vendido.
	local keptHeroes = 0
	local keptPets = 0
	for _, drop in planned do
		if not drop.AutoSell then
			if drop.Kind == "Hero" then
				keptHeroes += 1
			else
				keptPets += 1
			end
		end
	end
	if
		keptHeroes > 0
		and countKeys(profile.Inventory.Heroes) + keptHeroes > MonetizationService.GetHeroCapacity(player)
	then
		return NetworkSchema.Fail("InventoryFull", "Sua mochila de heróis está cheia.")
	end
	if keptPets > 0 and countKeys(profile.Inventory.Pets) + keptPets > MonetizationService.GetPetCapacity(player) then
		return NetworkSchema.Fail("InventoryFull", "Seu armazenamento de pets está cheio.")
	end

	-- 3) Débito (tudo-ou-nada).
	local cost = if request.Count == 1 then banner.CostSingle else banner.CostMulti
	local paidWithPremium = request.Currency == "PremiumGems"
	if
		not EconomyService.TrySpend(player, { { Currency = request.Currency, Amount = cost } }, "summon:" .. banner.Id)
	then
		return NetworkSchema.Fail("InsufficientFunds", "Saldo insuficiente.")
	end

	-- 4) Confirmação: pity, unidades, auto-sell e Stats (tudo sem yield, dentro do lock).
	local pity = profile.Gacha.Pity[banner.Id]
	if pity == nil then
		pity = zeroPity()
		profile.Gacha.Pity[banner.Id] = pity
	end
	pity.SinceLegendaryOrBetter = pityWorking.SinceLegendaryOrBetter
	pity.SinceHardPity = pityWorking.SinceHardPity
	pity.TotalSummons = pityWorking.TotalSummons
	profile.Gacha.TotalSummons += request.Count

	local drops: { Types.SummonDrop } = {}
	local autoSellGold = 0
	local petsHatched = 0
	local shinyHatched = 0

	for _, drop in planned do
		local uid = ""
		local goldFromSale = 0
		if drop.AutoSell then
			goldFromSale = SELL_GOLD[drop.Rarity] or 0
			autoSellGold += goldFromSale
		else
			uid = EconomyService.CreateUnit(player, drop.Kind, drop.DefId, {
				Source = if paidWithPremium then "PaidGacha" else "Gacha",
				IsShiny = drop.IsShiny,
				PaidOrigin = paidWithPremium,
			})
		end
		if drop.Kind == "Pet" then
			petsHatched += 1
			if drop.IsShiny then
				shinyHatched += 1
			end
		end
		table.insert(drops, {
			Kind = drop.Kind,
			DefId = drop.DefId,
			Rarity = drop.Rarity,
			Uid = uid,
			IsNew = drop.IsNew,
			IsShiny = drop.IsShiny,
			AutoSold = drop.AutoSell,
			GoldFromAutoSell = goldFromSale,
			WasPity = drop.WasPity,
		})
	end

	if autoSellGold > 0 then
		EconomyService.Grant(player, { Gold = autoSellGold }, {
			Source = "Gacha",
			Reason = "autosell:" .. banner.Id,
		})
	end

	profile.Stats.PetsHatched += petsHatched
	profile.Stats.ShinyPetsHatched += shinyHatched

	DataService.PushSection(player, "Gacha")
	DataService.PushSection(player, "Stats")
	DataService.PushSection(player, "Currencies")

	GameEvents.SummonCompleted:Fire(player, {
		BannerId = banner.Id,
		Count = request.Count,
		Kind = banner.Kind,
		PaidWithPremium = paidWithPremium,
	})

	return NetworkSchema.Ok({
		Drops = drops,
		Pity = clonePity(pity),
		Currencies = cloneCurrencies(profile.Currencies),
	})
end

local function handleSetAutoSell(
	player: Player,
	request: NetworkSchema.SetAutoSellRequest
): Types.Response<Types.GachaData>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	if request.Enabled and AUTO_SELL_ALLOWED[request.Rarity] ~= true then
		return NetworkSchema.Fail("RequirementNotMet", "Esta raridade não pode ser vendida automaticamente.")
	end
	profile.Gacha.AutoSellRarities[request.Rarity] = request.Enabled
	DataService.PushSection(player, "Gacha")

	local pity: { [string]: BannerPity } = {}
	for bannerId, value in profile.Gacha.Pity do
		pity[bannerId] = clonePity(value)
	end
	local autoSell = table.clone(profile.Gacha.AutoSellRarities)
	return NetworkSchema.Ok({
		Pity = pity,
		TotalSummons = profile.Gacha.TotalSummons,
		AutoSellRarities = autoSell,
	})
end

function GachaService.Init() end

function GachaService.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.Summon, { UsePlayerLock = true }, handleSummon)
	NetworkService.HandleRequest(NetworkSchema.Requests.SetAutoSell, { UsePlayerLock = true }, handleSetAutoSell)
end

-- Prova de conformidade com Service; devolve a tabela completa para expor GetDisplayOdds.
local _conformance: ServiceTypes.Service = GachaService
return GachaService
