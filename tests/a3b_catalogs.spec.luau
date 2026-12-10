--!strict
--[[
	Testes do Agente 3B: integridade dos catálogos de Gacha, Badges, Títulos, Quests e Index.
	Rodar com: lune run tests/a3b_catalogs.spec.luau
]]

local GameConstants = require("../src/shared/Constants/GameConstants")
local BannerCatalog = require("../src/shared/Constants/BannerCatalog")
local BadgeCatalog = require("../src/shared/Constants/BadgeCatalog")
local TitleCatalog = require("../src/shared/Constants/TitleCatalog")
local QuestCatalog = require("../src/shared/Constants/QuestCatalog")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local PetCatalog = require("../src/shared/Constants/PetCatalog")
local AwakeningCatalog = require("../src/shared/Constants/AwakeningCatalog")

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

local function sumRates(rates: { [any]: number }): number
	local total = 0
	for _, rate in rates do
		total += rate
	end
	return total
end

-- ---------------------------------------------------------------------
-- Banners
-- ---------------------------------------------------------------------

check("2 banners", #BannerCatalog.Order == 2)
local standard = BannerCatalog.ById["standard"]
local petBanner = BannerCatalog.ById["pet_standard"]
check("banner standard existe", standard ~= nil)
check("banner pet_standard existe", petBanner ~= nil)

for _, bannerId in BannerCatalog.Order do
	local banner = BannerCatalog.ById[bannerId]
	check("id coerente " .. bannerId, banner.Id == bannerId)
	check("odds somam 1 " .. bannerId, math.abs(sumRates(banner.Rates) - 1) < 1e-9)
	check("custo único " .. bannerId, banner.CostSingle == GameConstants.Gacha.CostSingle)
	check("custo 10x " .. bannerId, banner.CostMulti == GameConstants.Gacha.CostMulti)
	check("pity soft " .. bannerId, banner.SoftPityStart == GameConstants.Gacha.SoftPityStart)
	check("pity step " .. bannerId, banner.SoftPityRateStep == GameConstants.Gacha.SoftPityRateStep)
	check("pity hard " .. bannerId, banner.HardPity == GameConstants.Gacha.HardPity)
	check("pity hard raridade " .. bannerId, banner.HardPityRarity == GameConstants.Gacha.HardPityRarity)
	check("moedas " .. bannerId, #banner.AllowedCurrencies == #GameConstants.Gacha.AllowedCurrencies)
	check("banner congelado " .. bannerId, table.isfrozen(banner))
	check("rates congeladas " .. bannerId, table.isfrozen(banner.Rates))
	check("pool congelado " .. bannerId, table.isfrozen(banner.Pool))

	local poolTotal = 0
	for _, rarity in GameConstants.Rarity.Order :: { any } do
		local ids = banner.Pool[rarity]
		check("pool tem lista " .. bannerId .. " " .. rarity, ids ~= nil and table.isfrozen(ids))
		for _, defId in ids do
			poolTotal += 1
			local def = if banner.Kind == "Pet" then PetCatalog.ById[defId] else HeroCatalog.ById[defId]
			check("pool id existe " .. defId, def ~= nil)
			if def ~= nil then
				check("pool raridade coerente " .. defId, def.Rarity == rarity)
			end
		end
		if banner.Rates[rarity] > 0 and #ids == 0 then
			-- Não falha: o GachaService faz fallback para a raridade inferior mais próxima.
			print(`AVISO: banner {bannerId} sem unidades em {rarity} (fallback ativo)`)
		end
	end
	check("pool não vazio " .. bannerId, poolTotal > 0)
end

for _, rarity in GameConstants.Rarity.Order :: { any } do
	check("standard rate exata " .. rarity, standard.Rates[rarity] == GameConstants.Gacha.StandardRates[rarity])
	check("pet rate exata " .. rarity, petBanner.Rates[rarity] == GameConstants.Gacha.PetRates[rarity])
end
check("standard sem shiny", standard.ShinyChance == 0)
check("pet com shiny", petBanner.ShinyChance == GameConstants.Gacha.ShinyChance)
check("kind standard", standard.Kind == "Standard")
check("kind pet", petBanner.Kind == "Pet")
do
	-- Fase 3.5: o pool Secret do banner padrão inclui os dois novos heróis (taxas continuam as aprovadas).
	local secretPool = standard.Pool.Secret
	check("pool Secret tem void_chronarch", table.find(secretPool, "void_chronarch") ~= nil)
	check("pool Secret tem saint_envoy", table.find(secretPool, "saint_envoy") ~= nil)
	check("pool Secret tem shade_tamer", table.find(secretPool, "shade_tamer") ~= nil)
	check("pool Secret tem 3 heróis", #secretPool == 3)
end
check(
	"pool de heróis só IsSummonable",
	(function(): boolean
		for _, ids in standard.Pool do
			for _, heroId in ids do
				if not HeroCatalog.ById[heroId].IsSummonable then
					return false
				end
			end
		end
		return true
	end)()
)

-- ---------------------------------------------------------------------
-- Titles
-- ---------------------------------------------------------------------

check("catálogo de títulos congelado", table.isfrozen(TitleCatalog) and table.isfrozen(TitleCatalog.ById))
check("ordem de títulos congelada", table.isfrozen(TitleCatalog.Order))
check("títulos da loja existem 1", TitleCatalog.ById["title_brass_baron"] ~= nil)
check("títulos da loja existem 2", TitleCatalog.ById["title_star_cartographer"] ~= nil)
check("títulos da loja existem 3", TitleCatalog.ById["title_eclipse_regent"] ~= nil)
do
	local seenIds: { [string]: boolean } = {}
	for _, titleId in TitleCatalog.Order do
		check("título único " .. titleId, seenIds[titleId] == nil)
		seenIds[titleId] = true
		local def = TitleCatalog.ById[titleId]
		check("título id coerente " .. titleId, def.Id == titleId)
		check("título cor hex " .. titleId, string.match(def.ColorHex, "^#%x%x%x%x%x%x$") ~= nil)
		check("título congelado " .. titleId, table.isfrozen(def))
	end
end

-- ---------------------------------------------------------------------
-- Badges
-- ---------------------------------------------------------------------

check("21 badges", #BadgeCatalog.Order == 21)
check("catálogo de badges congelado", table.isfrozen(BadgeCatalog) and table.isfrozen(BadgeCatalog.ById))
check("ordem de badges congelada", table.isfrozen(BadgeCatalog.Order))

local expectedKeys = {
	"FirstSummon",
	"FirstVictory",
	"FullTeam",
	"FirstPetHatched",
	"Chapter1",
	"Chapter5",
	"Chapter10",
	"Level25",
	"Level50",
	"FirstAwakening",
	"FirstRaid",
	"AbyssRaid",
	"InfiniteWave50",
	"WorldBossParticipant",
	"PvPWins10",
	"MythicUnit",
	"SecretOrDivineUnit",
	"ShinyPet",
	"IndexHalf",
	"JoinGuild",
	"Login7Days",
}
for _, key in expectedKeys do
	check("badge existe " .. key, BadgeCatalog.ById[key] ~= nil)
end

do
	local seenKeys: { [string]: boolean } = {}
	local pillars: { [string]: number } = {}
	for _, key in BadgeCatalog.Order do
		check("badge chave única " .. key, seenKeys[key] == nil)
		seenKeys[key] = true
		local def = BadgeCatalog.ById[key]
		check("badge key coerente " .. key, def.Key == key)
		check("badge BadgeId 0 " .. key, def.BadgeId == 0)
		check("badge congelada " .. key, table.isfrozen(def) and table.isfrozen(def.Reward))
		pillars[def.Pillar] = (pillars[def.Pillar] or 0) + 1
		local titleId = def.TitleId
		if titleId ~= nil then
			check("TitleId existe " .. key .. " -> " .. titleId, TitleCatalog.ById[titleId] ~= nil)
		end
		local reward = def.Reward :: any
		check("badge sem PremiumGems " .. key, reward.PremiumGems == nil)
		check("badge tem recompensa " .. key, reward.Gold ~= nil or reward.BoundGems ~= nil)
	end
	check("pilar Onboarding = 4", pillars.Onboarding == 4)
	check("pilar Progression = 6", pillars.Progression == 6)
	check("pilar Mastery = 5", pillars.Mastery == 5)
	check("pilar Collection = 4", pillars.Collection == 4)
	check("pilar Social = 2", pillars.Social == 2)
end
check(
	"FirstVictory dá FirstVictoryBoundGems",
	BadgeCatalog.ById["FirstVictory"].Reward.BoundGems == GameConstants.Currency.FirstVictoryBoundGems
)
check(
	"onboarding: 300 + 150 = primeiro 10x",
	GameConstants.Currency.StartingBoundGems + GameConstants.Currency.FirstVictoryBoundGems
		>= GameConstants.Gacha.CostMulti
)

-- ---------------------------------------------------------------------
-- Quests / Login / Index
-- ---------------------------------------------------------------------

check("catálogo de quests congelado", table.isfrozen(QuestCatalog) and table.isfrozen(QuestCatalog.Quests))
check("ordem de quests congelada", table.isfrozen(QuestCatalog.Quests.Order))
do
	local dailyPool = 0
	local weeklyPool = 0
	local dailyObjectives: { [string]: boolean } = {}
	local weeklyObjectives: { [string]: boolean } = {}
	local seenQuests: { [string]: boolean } = {}
	for _, questId in QuestCatalog.Quests.Order do
		check("quest única " .. questId, seenQuests[questId] == nil)
		seenQuests[questId] = true
		local def = QuestCatalog.Quests.ById[questId]
		check("quest id coerente " .. questId, def.Id == questId)
		check("quest alvo positivo " .. questId, def.Target > 0 and def.Target % 1 == 0)
		check("quest sem PremiumGems " .. questId, (def.Reward :: any).PremiumGems == nil)
		check("quest congelada " .. questId, table.isfrozen(def) and table.isfrozen(def.Reward))
		if def.Period == "Daily" then
			dailyPool += 1
			check("objetivo diário único " .. questId, dailyObjectives[def.Objective] == nil)
			dailyObjectives[def.Objective] = true
		else
			weeklyPool += 1
			check("objetivo semanal único " .. questId, weeklyObjectives[def.Objective] == nil)
			weeklyObjectives[def.Objective] = true
		end
	end
	check("pool diário comporta DailyCount", dailyPool >= GameConstants.Quests.DailyCount)
	check("pool semanal comporta WeeklyCount", weeklyPool >= GameConstants.Quests.WeeklyCount)
end

check("7 dias de login", #QuestCatalog.LoginRewards == 7 and GameConstants.Quests.LoginCycleDays == 7)
check("login congelado", table.isfrozen(QuestCatalog.LoginRewards))
for index, def in QuestCatalog.LoginRewards do
	check("login dia sequencial " .. index, def.Day == index)
	check("login congelado " .. index, table.isfrozen(def) and table.isfrozen(def.Reward))
	check("login sem PremiumGems " .. index, (def.Reward :: any).PremiumGems == nil)
	check("login tem recompensa " .. index, def.Reward.Gold ~= nil or def.Reward.BoundGems ~= nil)
end

check(
	"índice congelado",
	table.isfrozen(QuestCatalog.IndexMilestones) and table.isfrozen(QuestCatalog.IndexMilestones.ById)
)
do
	local previousEntries = 0
	local goldTotal = 0
	local statTotals: { [string]: number } = {}
	local totalPossible = #HeroCatalog.Order + #AwakeningCatalog.Order + 2 * #PetCatalog.Order
	for _, milestoneId in QuestCatalog.IndexMilestones.Order do
		local def = QuestCatalog.IndexMilestones.ById[milestoneId]
		check("marco id coerente " .. milestoneId, def.Id == milestoneId)
		check("marcos crescentes " .. milestoneId, def.RequiredEntries > previousEntries)
		previousEntries = def.RequiredEntries
		check("marco congelado " .. milestoneId, table.isfrozen(def) and table.isfrozen(def.Modifiers))
		check("marco com recompensa " .. milestoneId, def.Reward.BoundGems ~= nil or def.Reward.Gold ~= nil)
		goldTotal += def.GoldBonusPercent
		for _, modifier in def.Modifiers do
			statTotals[modifier.Stat] = (statTotals[modifier.Stat] or 0) + modifier.Percent
		end
	end
	local cap = GameConstants.Index.MaxGlobalBonusPercent
	check("ouro do Index dentro do teto", goldTotal <= cap + 1e-9)
	for stat, total in statTotals do
		check("atributo do Index dentro do teto " .. stat, total <= cap + 1e-9)
	end
	check("último marco alcançável", previousEntries <= totalPossible)
end

print(`a3b_catalogs: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes do Agente 3B falharam")
end
