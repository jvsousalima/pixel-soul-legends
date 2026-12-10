--!strict
--[[
	QuestCatalog.luau — Missões Diárias/Semanais, Daily Login (7 dias) e Marcos do Index (Agente 3B).

	- Módulo puro e congelado.
	- Quests: pool de ONDE o QuestService sorteia (determinístico por período) as GameConstants.Quests.DailyCount
	  diárias e WeeklyCount semanais. Cada objetivo aparece no máximo uma vez por período, e os objetivos
	  premiam jogo ativo variado (vitórias, summons, ultimates, interrupts, level-up, gasto de ouro...).
	  Só há objetivos disponíveis no MVP (Raids/Infinite entram na Etapa 2).
	- Valores de recompensa marcados [BASE: calibrar no playtest]. Nenhuma recompensa usa PremiumGems.
	- IndexMilestones: bônus permanentes de conta. A soma de cada atributo e do bônus de ouro fica em
	  GameConstants.Index.MaxGlobalBonusPercent (10%); o IndexService ainda aplica o teto na leitura.
]]

local Types = require("../Types")

type QuestDef = Types.QuestDef
type LoginRewardDef = Types.LoginRewardDef
type IndexMilestoneDef = Types.IndexMilestoneDef

export type QuestCatalogModule = {
	Quests: Types.Catalog<QuestDef>,
	LoginRewards: { LoginRewardDef },
	IndexMilestones: Types.Catalog<IndexMilestoneDef>,
}

-- [BASE: calibrar no playtest] Valores de todas as recompensas deste arquivo.
local questDefinitions: { QuestDef } = {
	-- Diárias
	{
		Id = "daily_win_10",
		Period = "Daily",
		Name = "Vitórias do Dia",
		Description = "Vença 10 batalhas.",
		Objective = "WinBattles",
		Target = 10,
		Reward = { Gold = 1500, BoundGems = 20, AccountXp = 100 },
	},
	{
		Id = "daily_story_3",
		Period = "Daily",
		Name = "Avanço na Campanha",
		Description = "Conclua 3 estágios da campanha.",
		Objective = "ClearStoryStages",
		Target = 3,
		Reward = { Gold = 1500, BoundGems = 20, AccountXp = 100 },
	},
	{
		Id = "daily_summon_5",
		Period = "Daily",
		Name = "Chamado das Almas",
		Description = "Faça 5 Summons.",
		Objective = "SummonTimes",
		Target = 5,
		Reward = { Gold = 1000, BoundGems = 30, AccountXp = 80 },
	},
	{
		Id = "daily_levelup_5",
		Period = "Daily",
		Name = "Treino Intensivo",
		Description = "Suba 5 níveis de heróis.",
		Objective = "LevelUpHeroes",
		Target = 5,
		Reward = { Gold = 1200, BoundGems = 20, AccountXp = 80 },
	},
	{
		Id = "daily_ult_20",
		Period = "Daily",
		Name = "Golpes Finais",
		Description = "Use 20 Ultimates.",
		Objective = "UseUltimates",
		Target = 20,
		Reward = { Gold = 1200, BoundGems = 20, AccountXp = 100 },
	},
	{
		Id = "daily_interrupt_3",
		Period = "Daily",
		Name = "Quebra de Escudo",
		Description = "Interrompa 3 ataques carregados de chefes.",
		Objective = "InterruptBoss",
		Target = 3,
		Reward = { Gold = 2000, BoundGems = 40, AccountXp = 150 },
	},
	{
		Id = "daily_spend_gold_5000",
		Period = "Daily",
		Name = "Investimento",
		Description = "Gaste 5.000 de ouro.",
		Objective = "SpendGold",
		Target = 5000,
		Reward = { Gold = 1000, BoundGems = 20, AccountXp = 80 },
	},
	{
		Id = "daily_offline_1",
		Period = "Daily",
		Name = "Ganhos da Ausência",
		Description = "Colete suas recompensas offline.",
		Objective = "CollectOffline",
		Target = 1,
		Reward = { Gold = 800, BoundGems = 15, AccountXp = 50 },
	},
	{
		Id = "daily_hatch_2",
		Period = "Daily",
		Name = "Ninho Quente",
		Description = "Choque 2 pets.",
		Objective = "HatchPets",
		Target = 2,
		Reward = { Gold = 1000, BoundGems = 30, AccountXp = 80 },
	},
	-- Semanais
	{
		Id = "weekly_win_100",
		Period = "Weekly",
		Name = "Veterano da Semana",
		Description = "Vença 100 batalhas.",
		Objective = "WinBattles",
		Target = 100,
		Reward = { Gold = 10000, BoundGems = 150, AccountXp = 600 },
	},
	{
		Id = "weekly_story_20",
		Period = "Weekly",
		Name = "Marcha da Campanha",
		Description = "Conclua 20 estágios da campanha.",
		Objective = "ClearStoryStages",
		Target = 20,
		Reward = { Gold = 10000, BoundGems = 150, AccountXp = 600 },
	},
	{
		Id = "weekly_summon_30",
		Period = "Weekly",
		Name = "Maré de Almas",
		Description = "Faça 30 Summons.",
		Objective = "SummonTimes",
		Target = 30,
		Reward = { Gold = 8000, BoundGems = 150, AccountXp = 500 },
	},
	{
		Id = "weekly_levelup_50",
		Period = "Weekly",
		Name = "Academia de Heróis",
		Description = "Suba 50 níveis de heróis.",
		Objective = "LevelUpHeroes",
		Target = 50,
		Reward = { Gold = 8000, BoundGems = 120, AccountXp = 500 },
	},
	{
		Id = "weekly_ult_200",
		Period = "Weekly",
		Name = "Tempestade de Ultimates",
		Description = "Use 200 Ultimates.",
		Objective = "UseUltimates",
		Target = 200,
		Reward = { Gold = 9000, BoundGems = 120, AccountXp = 600 },
	},
	{
		Id = "weekly_interrupt_20",
		Period = "Weekly",
		Name = "Mestre da Interrupção",
		Description = "Interrompa 20 ataques carregados de chefes.",
		Objective = "InterruptBoss",
		Target = 20,
		Reward = { Gold = 12000, BoundGems = 200, AccountXp = 800 },
	},
	{
		Id = "weekly_spend_gold_60000",
		Period = "Weekly",
		Name = "Grande Investidor",
		Description = "Gaste 60.000 de ouro.",
		Objective = "SpendGold",
		Target = 60000,
		Reward = { Gold = 6000, BoundGems = 120, AccountXp = 500 },
	},
	{
		Id = "weekly_hatch_10",
		Period = "Weekly",
		Name = "Criadouro",
		Description = "Choque 10 pets.",
		Objective = "HatchPets",
		Target = 10,
		Reward = { Gold = 8000, BoundGems = 150, AccountXp = 500 },
	},
	{
		Id = "weekly_friends_30",
		Period = "Weekly",
		Name = "Aventura em Grupo",
		Description = "Vença 30 batalhas com amigos no servidor.",
		Objective = "PlayWithFriends",
		Target = 30,
		Reward = { Gold = 8000, BoundGems = 150, AccountXp = 500 },
	},
}

-- Daily Login de 7 dias rotativos. [BASE: calibrar no playtest] Dia 7 é o maior prêmio da rotação.
local loginDefinitions: { LoginRewardDef } = {
	{ Day = 1, Reward = { Gold = 1000, BoundGems = 30 } },
	{ Day = 2, Reward = { Gold = 1500, BoundGems = 30 } },
	{ Day = 3, Reward = { Gold = 2000, BoundGems = 50 } },
	{ Day = 4, Reward = { Gold = 2500, BoundGems = 50 } },
	{ Day = 5, Reward = { Gold = 3000, BoundGems = 80 } },
	{ Day = 6, Reward = { Gold = 4000, BoundGems = 80 } },
	{ Day = 7, Reward = { Gold = 6000, BoundGems = 150 } },
}

-- Marcos do Index (entradas = heróis + awakenings + pets + shinies descobertos).
-- 8 marcos x 1,25% = 10% de ouro no total; atributos alternam Attack / MaxHp / Defense.
local MILESTONE_PERCENT = 0.0125
local indexDefinitions: { IndexMilestoneDef } = {
	{
		Id = "index_5",
		Name = "Explorador I",
		RequiredEntries = 5,
		Modifiers = { { Stat = "Attack", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 50 },
	},
	{
		Id = "index_10",
		Name = "Explorador II",
		RequiredEntries = 10,
		Modifiers = { { Stat = "MaxHp", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 60, Gold = 5000 },
	},
	{
		Id = "index_15",
		Name = "Colecionador I",
		RequiredEntries = 15,
		Modifiers = { { Stat = "Defense", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 80, Gold = 8000 },
	},
	{
		Id = "index_20",
		Name = "Colecionador II",
		RequiredEntries = 20,
		Modifiers = { { Stat = "Attack", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 100, Gold = 12000 },
	},
	{
		Id = "index_25",
		Name = "Arquivista I",
		RequiredEntries = 25,
		Modifiers = { { Stat = "MaxHp", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 120, Gold = 16000 },
	},
	{
		Id = "index_30",
		Name = "Arquivista II",
		RequiredEntries = 30,
		Modifiers = { { Stat = "Defense", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 150, Gold = 20000 },
	},
	{
		Id = "index_35",
		Name = "Bestiário Estelar I",
		RequiredEntries = 35,
		Modifiers = { { Stat = "Attack", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 200, Gold = 30000 },
	},
	{
		Id = "index_40",
		Name = "Bestiário Estelar II",
		RequiredEntries = 40,
		Modifiers = { { Stat = "MaxHp", Percent = MILESTONE_PERCENT } },
		GoldBonusPercent = MILESTONE_PERCENT,
		Reward = { BoundGems = 300, Gold = 50000 },
	},
}

local function freezeBundle(bundle: Types.RewardBundle)
	table.freeze(bundle)
end

local questsById: { [string]: QuestDef } = {}
local questOrder: { string } = {}
for _, definition in questDefinitions do
	assert(questsById[definition.Id] == nil, "QuestCatalog: id duplicado " .. definition.Id)
	freezeBundle(definition.Reward)
	table.freeze(definition)
	questsById[definition.Id] = definition
	table.insert(questOrder, definition.Id)
end

for _, definition in loginDefinitions do
	freezeBundle(definition.Reward)
	table.freeze(definition)
end

local milestonesById: { [string]: IndexMilestoneDef } = {}
local milestoneOrder: { string } = {}
for _, definition in indexDefinitions do
	assert(milestonesById[definition.Id] == nil, "QuestCatalog: marco duplicado " .. definition.Id)
	for _, modifier in definition.Modifiers do
		table.freeze(modifier)
	end
	table.freeze(definition.Modifiers)
	freezeBundle(definition.Reward)
	table.freeze(definition)
	milestonesById[definition.Id] = definition
	table.insert(milestoneOrder, definition.Id)
end

local module: QuestCatalogModule = {
	Quests = table.freeze({
		ById = table.freeze(questsById),
		Order = table.freeze(questOrder),
	}),
	LoginRewards = table.freeze(loginDefinitions),
	IndexMilestones = table.freeze({
		ById = table.freeze(milestonesById),
		Order = table.freeze(milestoneOrder),
	}),
}

return table.freeze(module)
