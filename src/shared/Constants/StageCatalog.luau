--!strict
--[[
	StageCatalog.luau — Campanha "story_<capitulo>_<estagio>" (gerada em código) + "training_dummy" — Agente 3A.
	Tema visual: Anime Shonen (clãs, dojos, espíritos e técnicas); ids e mecânica inalterados.

	[BASE: calibrar no playtest] Curvas (n = índice global do estágio, 1..100):
	- EnemyLevel = 1 + floor((n - 1) * 0.8)  (estágio 100 = nível 80)
	- RecommendedPower = poder do time de referência (4 Raros) no EnemyLevel; chefes x1.25
	- Ouro repetível = floor(25 + 3.2 * n^1.35); XP de conta repetível = 12 * n
	- Primeira vez: x5 ouro, x4 XP e BoundGems (20; chefe 100)
	- Estágio 10 de cada capítulo é chefe (TelegraphSkill => janela de Interrupt).
	Cada capítulo tem um elemento (e um ArenaThemeId do Agente 4) e um chefe próprio.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")

type StageDef = Types.StageDef
type WaveDef = Types.WaveDef
type RewardBundle = Types.RewardBundle
type Element = Types.Element

type ChapterSeed = {
	Name: string,
	Element: Element,
	BossId: string,
}

-- 10 capítulos, ciclando pelos 5 elementos.
local chapterSeeds: { ChapterSeed } = {
	{ Name = "Lantern Fortress", Element = "Fire", BossId = "boss_slag_colossus" },
	{ Name = "Azure Harbor", Element = "Water", BossId = "boss_brineglass_leviathan" },
	{ Name = "Whispering Bamboo Grove", Element = "Nature", BossId = "boss_rootwork_behemoth" },
	{ Name = "Dawn Temple Summit", Element = "Light", BossId = "boss_gilded_orrery_titan" },
	{ Name = "Eclipse Shrine", Element = "Dark", BossId = "boss_hourless_warden" },
	{ Name = "Magma Dojo", Element = "Fire", BossId = "boss_magma_pendulum" },
	{ Name = "Sunken Temple", Element = "Water", BossId = "boss_drowned_astrolabe" },
	{ Name = "Jade Pagoda", Element = "Nature", BossId = "boss_verdigris_wyrm" },
	{ Name = "Celestial Gate", Element = "Light", BossId = "boss_meridian_seraph" },
	{ Name = "Midnight Citadel", Element = "Dark", BossId = "boss_eternal_escapement" },
}

local ARENA_THEME: { [Element]: string } = {
	Fire = "arena_solar_forge",
	Water = "arena_alchemic_tide",
	Nature = "arena_gear_garden",
	Light = "arena_golden_observatory",
	Dark = "arena_eclipse_clockwork",
}

local ELEMENT_SLUG: { [Element]: string } = {
	Fire = "fire",
	Water = "water",
	Nature = "nature",
	Light = "light",
	Dark = "dark",
}

local function repeat_(ids: { string }, id: string, count: number)
	for _ = 1, count do
		table.insert(ids, id)
	end
end

local function buildWaves(element: Element, stage: number, bossId: string?): { WaveDef }
	local minion = "minion_" .. ELEMENT_SLUG[element]
	local brute = "brute_" .. ELEMENT_SLUG[element]
	local wave1: { string } = {}
	local wave2: { string } = {}
	local wave3: { string } = {}
	if bossId ~= nil then
		repeat_(wave1, minion, 3)
		repeat_(wave2, brute, 2)
		repeat_(wave2, minion, 2)
		table.insert(wave3, bossId)
		repeat_(wave3, minion, 2)
		return {
			{ EnemyIds = wave1, LevelOffset = 0 },
			{ EnemyIds = wave2, LevelOffset = 0 },
			{ EnemyIds = wave3, LevelOffset = 2 },
		}
	end
	repeat_(wave1, minion, if stage >= 5 then 3 else 2)
	table.insert(wave2, brute)
	repeat_(wave2, minion, 1 + (if stage >= 3 then 1 else 0) + (if stage >= 7 then 1 else 0))
	repeat_(wave3, brute, if stage >= 6 then 2 else 1)
	repeat_(wave3, minion, if stage >= 8 then 2 else 1)
	return {
		{ EnemyIds = wave1, LevelOffset = 0 },
		{ EnemyIds = wave2, LevelOffset = 0 },
		{ EnemyIds = wave3, LevelOffset = 1 },
	}
end

local function roundTo10(value: number): number
	return math.floor(value / 10 + 0.5) * 10
end

local stages: { StageDef } = {}
local perChapter = GameConstants.Progression.StagesPerChapter

for chapter = 1, GameConstants.Progression.StoryChapters do
	local seed = chapterSeeds[chapter]
	for stage = 1, perChapter do
		local n = CombatMath.GlobalStageIndex(chapter, stage)
		local isBoss = stage == perChapter
		local enemyLevel = 1 + math.floor((n - 1) * 0.8)
		local power = CombatMath.ReferenceTeamPower(enemyLevel)
		if isBoss then
			power = math.floor(power * 1.25)
		end
		local repeatGold = math.floor(25 + 3.2 * n ^ 1.35)
		local repeatXp = 12 * n
		if isBoss then
			repeatGold = math.floor(repeatGold * 1.5)
			repeatXp = math.floor(repeatXp * 1.5)
		end
		local firstReward: RewardBundle = {
			Gold = repeatGold * 5,
			AccountXp = repeatXp * 4,
			BoundGems = if isBoss then 100 else 20,
		}
		local repeatReward: RewardBundle = {
			Gold = repeatGold,
			AccountXp = repeatXp,
		}
		table.insert(stages, {
			Id = string.format("story_%d_%d", chapter, stage),
			Mode = "Story",
			Chapter = chapter,
			Stage = stage,
			Name = if isBoss then seed.Name .. " - Chefe" else string.format("%s %d", seed.Name, stage),
			RecommendedPower = roundTo10(power),
			EnemyLevel = enemyLevel,
			Waves = buildWaves(seed.Element, stage, if isBoss then seed.BossId else nil),
			FirstClearReward = firstReward,
			RepeatReward = repeatReward,
			ArenaThemeId = ARENA_THEME[seed.Element],
		})
	end
end

-- Boneco de treino do VIP Server: sem recompensa.
table.insert(stages, {
	Id = "training_dummy",
	Mode = "Story",
	Chapter = 0,
	Stage = 0,
	Name = "Training Dummy",
	RecommendedPower = 0,
	EnemyLevel = 1,
	Waves = { { EnemyIds = { "training_dummy" }, LevelOffset = 0 } },
	FirstClearReward = {},
	RepeatReward = {},
	ArenaThemeId = "arena_golden_observatory",
})

return CombatMath.BuildCatalog(stages, function(def: StageDef): string
	return def.Id
end)
