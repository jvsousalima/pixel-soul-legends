--!strict
--[[
	Testes do GachaOdds (Agente 3B): soma = 1 em todos os pontos de pity e garantias.
	Rodar com: lune run tests/a3b_gacha_odds.spec.luau
]]

local GameConstants = require("../src/shared/Constants/GameConstants")
local BannerCatalog = require("../src/shared/Constants/BannerCatalog")
local GachaOdds = require("../src/shared/Modules/GachaOdds")

local passed = 0
local failed = 0

local function check(name: string, condition: boolean)
	if condition then
		passed += 1
	else
		failed += 1
		print("FALHOU: " .. name)
	end
end

local function sum(rates: { [string]: number }): number
	local total = 0
	for _, rate in rates do
		total += rate
	end
	return total
end

local rank: { [string]: number } = GameConstants.Rarity.Rank :: any
local legendaryRank = rank.Legendary
local mythicRank = rank.Mythic
local order = GachaOdds.RarityOrder :: { any }

for _, bannerId in BannerCatalog.Order do
	local banner = BannerCatalog.ById[bannerId]
	local guaranteedLegendaryAt = 0
	for sinceHard = 0, banner.HardPity do
		for _, sinceLegendary in { 0, 1, 20, 38, 39, 40, 45, 56, 57, 58, 70, 150, 199 } do
			local rates, hardForced, softActive = GachaOdds.ComputeEffectiveRates(banner, sinceLegendary, sinceHard)
			check(`soma=1 {bannerId} {sinceLegendary}/{sinceHard}`, math.abs(sum(rates) - 1) < 1e-9)
			for _, rarity in order do
				check("taxa não negativa", (rates[rarity] or 0) >= 0)
			end
			if hardForced then
				check("hard pity: nada abaixo da raridade garantida", true)
				for _, rarity in order do
					if rank[rarity] < rank[banner.HardPityRarity] then
						check("hard pity zera " .. rarity, rates[rarity] == 0)
					end
				end
			end
			check("flags exclusivas", not (hardForced and softActive))
		end
	end

	-- Garantia do hard pity no summon HardPity.
	local forcedRates, forced = GachaOdds.ComputeEffectiveRates(banner, 0, banner.HardPity - 1)
	check("hard pity ativo no " .. banner.HardPity, forced)
	local belowMass = 0
	for _, rarity in order do
		if rank[rarity] < rank[banner.HardPityRarity] then
			belowMass += forcedRates[rarity] or 0
		end
	end
	check("hard pity sem massa abaixo", belowMass == 0)
	-- Qualquer roll cai em HardPityRarity+.
	for _, roll in { 0, 0.3, 0.9, 0.999999 } do
		local picked = GachaOdds.PickRarity(forcedRates, roll)
		check("hard pity sorteia Mítico+", rank[picked] >= mythicRank)
	end

	-- Soft pity: Lendário+ garantido no 58º summon sem Lendário+.
	for streak = 1, 80 do
		local rates = GachaOdds.ComputeEffectiveRates(banner, streak - 1, 0)
		local legendaryPlus = 0
		for _, rarity in order do
			if rank[rarity] >= legendaryRank then
				legendaryPlus += rates[rarity] or 0
			end
		end
		if legendaryPlus > 1 - 1e-9 and guaranteedLegendaryAt == 0 then
			guaranteedLegendaryAt = streak
		end
	end
	check("Lendário+ garantido no 58º " .. bannerId, guaranteedLegendaryAt == 58)

	-- Antes do soft pity as taxas efetivas são as base.
	local early = GachaOdds.ComputeEffectiveRates(banner, 5, 5)
	for _, rarity in order do
		check(
			"taxa base fora do pity " .. rarity,
			math.abs((early[rarity] or 0) - (banner.Rates :: any)[rarity]) < 1e-12
		)
	end

	local display = GachaOdds.GetDisplayOdds(banner, nil)
	check("display base soma 1", math.abs(sum(display.Base) - 1) < 1e-9)
	check("display efetiva soma 1", math.abs(sum(display.Effective) - 1) < 1e-9)
	check("display sem soft no início", not display.SoftPityActive and not display.HardPityNext)
end

print(`a3b_gacha_odds: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes do GachaOdds falharam")
end
