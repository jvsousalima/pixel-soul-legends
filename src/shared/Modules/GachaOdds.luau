--!strict
--[[
	GachaOdds.luau — Taxas do Gacha: única fonte para o sorteio (servidor) e para a UI (Agente 3B).

	Módulo puro (sem APIs Roblox, roda no Lune). O GachaService sorteia com ComputeEffectiveRates e a UI
	exibe GetDisplayOdds, então o que o jogador vê é exatamente o que o servidor sorteia (compliance).

	Pity:
	- Soft pity: a partir do summon SoftPityStart sem Lendário+, cada summon soma SoftPityRateStep à chance
	  de Lendário (menores reescaladas; Mítico+ intacto). Com os valores do Gate 1, Lendário+ fica
	  garantido no 58º summon sem Lendário+.
	- Hard pity: o summon número HardPity sem HardPityRarity+ sorteia só HardPityRarity ou superior.
]]

local Types = require("../Types")
local GameConstants = require("../Constants/GameConstants")

type Rarity = Types.Rarity
type BannerDef = Types.BannerDef
type BannerPity = Types.BannerPity

-- O luau-lsp 1.70 não indexa { [Rarity]: T }; mapas internos usam chave string.
export type RateMap = { [string]: number }

export type DisplayOdds = {
	BannerId: string,
	Order: { Rarity },
	Base: RateMap, -- taxa base (somam 1)
	Effective: RateMap, -- taxa do PRÓXIMO summon com soft/hard pity (somam 1)
	SoftPityActive: boolean,
	HardPityNext: boolean,
	SummonsUntilSoftPity: number, -- 0 se já ativo
	SummonsUntilHardPity: number,
	Pity: BannerPity,
}

local RARITY_ORDER: { Rarity } = GameConstants.Rarity.Order :: any
local RANK: RateMap = GameConstants.Rarity.Rank :: any
local LEGENDARY_RANK = RANK.Legendary

local GachaOdds = {}

GachaOdds.RarityOrder = RARITY_ORDER

function GachaOdds.ZeroPity(): BannerPity
	return { SinceLegendaryOrBetter = 0, SinceHardPity = 0, TotalSummons = 0 }
end

-- Retorna (taxas do próximo summon, hardPityForçado, softPityAtivo).
function GachaOdds.ComputeEffectiveRates(
	banner: BannerDef,
	sinceLegendary: number,
	sinceHard: number
): (RateMap, boolean, boolean)
	local bannerRates: RateMap = banner.Rates :: any
	local rates: RateMap = {}

	if banner.HardPity > 0 and sinceHard + 1 >= banner.HardPity then
		local hardRank = RANK[banner.HardPityRarity]
		local mass = 0
		for _, rarity in RARITY_ORDER do
			if RANK[rarity] >= hardRank then
				mass += bannerRates[rarity] or 0
			end
		end
		for _, rarity in RARITY_ORDER do
			if RANK[rarity] >= hardRank and mass > 0 then
				rates[rarity] = (bannerRates[rarity] or 0) / mass
			else
				rates[rarity] = 0
			end
		end
		if mass <= 0 then
			rates[banner.HardPityRarity] = 1
		end
		return rates, true, false
	end

	local streak = sinceLegendary + 1
	local softActive = banner.SoftPityStart > 0 and streak >= banner.SoftPityStart
	if not softActive then
		for _, rarity in RARITY_ORDER do
			rates[rarity] = bannerRates[rarity] or 0
		end
		return rates, false, false
	end

	local bonus = (streak - banner.SoftPityStart + 1) * banner.SoftPityRateStep
	local lowerBase = 0
	local mythicPlus = 0
	for _, rarity in RARITY_ORDER do
		local rank = RANK[rarity]
		if rank < LEGENDARY_RANK then
			lowerBase += bannerRates[rarity] or 0
		elseif rank > LEGENDARY_RANK then
			mythicPlus += bannerRates[rarity] or 0
		end
	end
	local legendaryBase = bannerRates.Legendary or 0
	local legendary = math.min(legendaryBase + bonus, math.max(1 - mythicPlus, legendaryBase))
	local lowerScale = 0
	if lowerBase > 0 then
		lowerScale = math.max(0, 1 - legendary - mythicPlus) / lowerBase
	end
	for _, rarity in RARITY_ORDER do
		local rank = RANK[rarity]
		if rank < LEGENDARY_RANK then
			rates[rarity] = (bannerRates[rarity] or 0) * lowerScale
		elseif rank == LEGENDARY_RANK then
			rates[rarity] = legendary
		else
			rates[rarity] = bannerRates[rarity] or 0
		end
	end
	return rates, false, true
end

-- roll em [0, 1). Retorna a raridade sorteada.
function GachaOdds.PickRarity(rates: RateMap, roll: number): string
	local accumulated = 0
	local lastPositive: string = RARITY_ORDER[1]
	for _, rarity in RARITY_ORDER do
		local weight = rates[rarity] or 0
		if weight > 0 then
			lastPositive = rarity
			accumulated += weight
			if roll < accumulated then
				return rarity
			end
		end
	end
	return lastPositive
end

function GachaOdds.GetDisplayOdds(banner: BannerDef, pity: BannerPity?): DisplayOdds
	local current: BannerPity = GachaOdds.ZeroPity()
	if pity ~= nil then
		current = {
			SinceLegendaryOrBetter = pity.SinceLegendaryOrBetter,
			SinceHardPity = pity.SinceHardPity,
			TotalSummons = pity.TotalSummons,
		}
	end
	local effective, hardForced, softActive =
		GachaOdds.ComputeEffectiveRates(banner, current.SinceLegendaryOrBetter, current.SinceHardPity)
	local bannerRates: RateMap = banner.Rates :: any
	local base: RateMap = {}
	for _, rarity in RARITY_ORDER do
		base[rarity] = bannerRates[rarity] or 0
	end
	local untilSoft = 0
	if banner.SoftPityStart > 0 and not softActive then
		untilSoft = math.max(0, banner.SoftPityStart - (current.SinceLegendaryOrBetter + 1))
	end
	local untilHard = 0
	if banner.HardPity > 0 then
		untilHard = math.max(1, banner.HardPity - current.SinceHardPity)
	end
	return {
		BannerId = banner.Id,
		Order = RARITY_ORDER,
		Base = base,
		Effective = effective,
		SoftPityActive = softActive,
		HardPityNext = hardForced,
		SummonsUntilSoftPity = untilSoft,
		SummonsUntilHardPity = untilHard,
		Pity = current,
	}
end

return table.freeze(GachaOdds)
