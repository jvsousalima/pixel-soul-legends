--!strict
--[[
	BannerCatalog.luau — Banners de Summon (Agente 3B).

	- Módulo puro e congelado (Types.Catalog<BannerDef>).
	- Ids FIXOS: "standard" (heróis) e "pet_standard" (pets).
	- Probabilidades = GameConstants.Gacha.StandardRates / PetRates EXATAMENTE (aprovadas no Gate 1);
	  pity, custos e moedas vêm de GameConstants.Gacha.
	- O Pool é montado aqui a partir de HeroCatalog (somente IsSummonable) e PetCatalog, por raridade,
	  na ordem de Order dos catálogos (determinístico).
	- Uma raridade com taxa > 0 e Pool vazio é tratada pelo GachaService (cai para a raridade
	  inferior mais próxima com unidades); isso nunca muda as taxas exibidas.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local HeroCatalog = require("./HeroCatalog")
local PetCatalog = require("./PetCatalog")

type Rarity = Types.Rarity
type BannerDef = Types.BannerDef

-- O analisador (luau-lsp 1.70) não resolve índices em mapas com chave de união de literais
-- ({ [Rarity]: T }); por isso os mapas internos usam chave string e o resultado é convertido
-- para o tipo do contrato na saída.
type StringMap<T> = { [string]: T }

local rarityOrder: { Rarity } = GameConstants.Rarity.Order :: any

local function copyRates(source: StringMap<number>): { [Rarity]: number }
	local copy: StringMap<number> = {}
	for _, rarity in rarityOrder do
		copy[rarity] = source[rarity] or 0
	end
	return table.freeze(copy) :: any
end

local function emptyPool(): StringMap<{ string }>
	local pool: StringMap<{ string }> = {}
	for _, rarity in rarityOrder do
		pool[rarity] = {}
	end
	return pool
end

local function freezePool(pool: StringMap<{ string }>): { [Rarity]: { string } }
	for _, ids in pool do
		table.freeze(ids)
	end
	return table.freeze(pool) :: any
end

local function buildHeroPool(): { [Rarity]: { string } }
	local pool = emptyPool()
	for _, heroId in HeroCatalog.Order do
		local hero = HeroCatalog.ById[heroId]
		if hero ~= nil and hero.IsSummonable then
			table.insert(pool[hero.Rarity], hero.Id)
		end
	end
	return freezePool(pool)
end

local function buildPetPool(): { [Rarity]: { string } }
	local pool = emptyPool()
	for _, petId in PetCatalog.Order do
		local pet = PetCatalog.ById[petId]
		if pet ~= nil then
			table.insert(pool[pet.Rarity], pet.Id)
		end
	end
	return freezePool(pool)
end

local gacha = GameConstants.Gacha

local function allowedCurrencies(): { Types.SummonCurrency }
	local list: { Types.SummonCurrency } = {}
	for _, currency in gacha.AllowedCurrencies do
		table.insert(list, currency)
	end
	return table.freeze(list)
end

local standard: BannerDef = {
	Id = "standard",
	Name = "Invocação Padrão",
	Kind = "Standard",
	AllowedCurrencies = allowedCurrencies(),
	CostSingle = gacha.CostSingle,
	CostMulti = gacha.CostMulti,
	Rates = copyRates(gacha.StandardRates :: any),
	Pool = buildHeroPool(),
	SoftPityStart = gacha.SoftPityStart,
	SoftPityRateStep = gacha.SoftPityRateStep,
	HardPity = gacha.HardPity,
	HardPityRarity = gacha.HardPityRarity,
	ShinyChance = 0,
	StartsAt = 0,
	EndsAt = 0,
}

local petStandard: BannerDef = {
	Id = "pet_standard",
	Name = "Ovos de Pets",
	Kind = "Pet",
	AllowedCurrencies = allowedCurrencies(),
	CostSingle = gacha.CostSingle,
	CostMulti = gacha.CostMulti,
	Rates = copyRates(gacha.PetRates :: any),
	Pool = buildPetPool(),
	SoftPityStart = gacha.SoftPityStart,
	SoftPityRateStep = gacha.SoftPityRateStep,
	HardPity = gacha.HardPity,
	HardPityRarity = gacha.HardPityRarity,
	ShinyChance = gacha.ShinyChance,
	StartsAt = 0,
	EndsAt = 0,
}

local definitions: { BannerDef } = { standard, petStandard }

local byId: { [string]: BannerDef } = {}
local order: { string } = {}

for _, definition in definitions do
	assert(byId[definition.Id] == nil, "BannerCatalog: id duplicado " .. definition.Id)
	table.freeze(definition)
	byId[definition.Id] = definition
	table.insert(order, definition.Id)
end

local catalog: Types.Catalog<BannerDef> = {
	ById = table.freeze(byId),
	Order = table.freeze(order),
}

return table.freeze(catalog)
