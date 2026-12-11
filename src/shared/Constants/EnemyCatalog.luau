--!strict
--[[
	EnemyCatalog.luau — Inimigos da campanha (Agente 3A).
	Tema visual: Anime Shonen (clãs, dojos, espíritos e técnicas); ids e mecânica inalterados.

	- minion_<elemento> (DPS) e brute_<elemento> (Tank): 5 elementos x 2 = 10 inimigos comuns.
	- 10 chefes (um por capítulo), todos com Ultimate e TelegraphSkill (janela de Interrupt).
	- training_dummy: boneco do VIP Server (MaxHp = GameConstants.PrivateServer.TrainingDummyMaxHp, sem dano).
	BaseStats são do nível 1; CombatMath.EnemyStatsAt escala pelo EnemyLevel do estágio.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")

type EnemyDef = Types.EnemyDef
type Element = Types.Element
type Role = Types.Role
type SkillDef = Types.SkillDef
type StatBlock = Types.StatBlock
type StatusApplication = Types.StatusApplication

local E = CombatMath.Effect
local B = CombatMath.BasicSkill
local U = CombatMath.UltimateSkill
local T = CombatMath.TelegraphSkill

local MINION_STATS: StatBlock =
	{ Attack = 16, Defense = 6, MaxHp = 70, Speed = 95, CritChance = 0.05, CritDamage = 0.5 }
local BRUTE_STATS: StatBlock =
	{ Attack = 11, Defense = 14, MaxHp = 130, Speed = 85, CritChance = 0.05, CritDamage = 0.5 }
local BOSS_STATS: StatBlock =
	{ Attack = 20, Defense = 14, MaxHp = 1300, Speed = 90, CritChance = 0.08, CritDamage = 0.5 }

local function copy(stats: StatBlock): StatBlock
	return CombatMath.CopyStats(stats)
end

-- Efeito de elemento aplicado pelos ataques básicos dos inimigos de cada elemento.
local ELEMENT_BASIC_EFFECT: { [Element]: StatusApplication } = {
	Fire = E("Burn", 0.15, 15, 0.1),
	Water = E("AttackDown", 0.15, 20, 0.1),
	Nature = E("Poison", 0.15, 20, 0.03),
	Light = E("DefenseDown", 0.15, 20, 0.1),
	Dark = E("AttackDown", 0.15, 20, 0.1),
}

local ELEMENT_SLUG: { [Element]: string } = {
	Fire = "fire",
	Water = "water",
	Nature = "nature",
	Light = "light",
	Dark = "dark",
}

local MINION_NAMES: { [Element]: string } = {
	Fire = "Ember Imp",
	Water = "Mist Spirit",
	Nature = "Thorn Sprite",
	Light = "Spark Wisp",
	Dark = "Night Wraith",
}

local BRUTE_NAMES: { [Element]: string } = {
	Fire = "Blaze Ogre",
	Water = "Tide Brute",
	Nature = "Moss Golem",
	Light = "Sun Statue",
	Dark = "Eclipse Fiend",
}

local enemies: { EnemyDef } = {}

for _, element: Element in GameConstants.Element.Order do
	local slug = ELEMENT_SLUG[element]
	local effect = ELEMENT_BASIC_EFFECT[element]
	local minionId = "minion_" .. slug
	local bruteId = "brute_" .. slug
	table.insert(enemies, {
		Id = minionId,
		Name = MINION_NAMES[element],
		Element = element,
		Role = "DPS",
		IsBoss = false,
		BaseStats = copy(MINION_STATS),
		Basic = B(minionId .. "_basic", "Claw", "Ataque básico do inimigo.", "FrontEnemy", 1.0, { effect }),
		Ultimate = nil,
		TelegraphSkill = nil,
		SpriteKey = minionId,
	})
	table.insert(enemies, {
		Id = bruteId,
		Name = BRUTE_NAMES[element],
		Element = element,
		Role = "Tank",
		IsBoss = false,
		BaseStats = copy(BRUTE_STATS),
		Basic = B(bruteId .. "_basic", "Slam", "Pancada pesada.", "FrontEnemy", 1.0, { effect }),
		Ultimate = nil,
		TelegraphSkill = nil,
		SpriteKey = bruteId,
	})
end

type BossSeed = {
	Id: string,
	Name: string,
	Element: Element,
	UltimateName: string,
	TelegraphName: string,
	TelegraphDescription: string,
}

local bossSeeds: { BossSeed } = {
	{
		Id = "boss_slag_colossus",
		Name = "Crimson Shogun",
		Element = "Fire",
		UltimateName = "Crimson Flame Rain",
		TelegraphName = "Shogun's Final Cut",
		TelegraphDescription = "O shogun ergue a lâmina carmesim para o corte final: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_brineglass_leviathan",
		Name = "Azure Sea Dragon",
		Element = "Water",
		UltimateName = "Crystal Wave",
		TelegraphName = "Crushing Deep",
		TelegraphDescription = "O dragão do mar azul ergue uma onda de cristal: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_rootwork_behemoth",
		Name = "Elder Treant",
		Element = "Nature",
		UltimateName = "Thorn Barrage",
		TelegraphName = "Rooted Smash",
		TelegraphDescription = "As raízes do ancião se enrolam para esmagar: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_gilded_orrery_titan",
		Name = "Golden Colossus",
		Element = "Light",
		UltimateName = "Halo Sweep",
		TelegraphName = "Sunbreak Judgement",
		TelegraphDescription = "O colosso dourado concentra a luz do sol para o julgamento: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_hourless_warden",
		Name = "Eclipse Warlord",
		Element = "Dark",
		UltimateName = "Dead Moon",
		TelegraphName = "Eclipse Execution",
		TelegraphDescription = "O senhor da guerra do eclipse prepara a execução: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_magma_pendulum",
		Name = "Volcano Tyrant",
		Element = "Fire",
		UltimateName = "Lava Smash",
		TelegraphName = "Eruption Arc",
		TelegraphDescription = "O tirano do vulcão recua para um arco de erupção devastador: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_drowned_astrolabe",
		Name = "Sunken Admiral",
		Element = "Water",
		UltimateName = "Whirlpool Slash",
		TelegraphName = "Deep Sea Verdict",
		TelegraphDescription = "O almirante naufragado gira rumo ao veredito das profundezas: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_verdigris_wyrm",
		Name = "Jade Wyrm",
		Element = "Nature",
		UltimateName = "Venom Spores",
		TelegraphName = "Coil Crush",
		TelegraphDescription = "A serpente de jade se enrola para esmagar: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_meridian_seraph",
		Name = "Radiant Seraph",
		Element = "Light",
		UltimateName = "Zenith Lance",
		TelegraphName = "Heaven's Gate",
		TelegraphDescription = "O serafim radiante ergue a lança do zênite: interrompa com uma Ultimate!",
	},
	{
		Id = "boss_eternal_escapement",
		Name = "Eternal Night Emperor",
		Element = "Dark",
		UltimateName = "Silent Moon",
		TelegraphName = "Endless Dusk",
		TelegraphDescription = "O imperador da noite eterna contém o último crepúsculo: interrompa com uma Ultimate!",
	},
}

for _, seed in bossSeeds do
	local effect = ELEMENT_BASIC_EFFECT[seed.Element]
	table.insert(enemies, {
		Id = seed.Id,
		Name = seed.Name,
		Element = seed.Element,
		Role = "Tank",
		IsBoss = true,
		BaseStats = copy(BOSS_STATS),
		Basic = B(seed.Id .. "_basic", "Crushing Blow", "Golpe pesado do chefe.", "FrontEnemy", 1.0, { effect }),
		Ultimate = U(
			seed.Id .. "_ult",
			seed.UltimateName,
			"Ataque em área do chefe.",
			"AllEnemies",
			1.1,
			0,
			{ effect },
			false
		),
		TelegraphSkill = T(
			seed.Id .. "_telegraph",
			seed.TelegraphName,
			seed.TelegraphDescription,
			"AllEnemies",
			2.5,
			60,
			nil
		),
		SpriteKey = seed.Id,
	})
end

-- Boneco de treino (VIP Server): não causa dano e nunca morre na prática.
table.insert(enemies, {
	Id = "training_dummy",
	Name = "Training Dummy",
	Element = "Light",
	Role = "Tank",
	IsBoss = false,
	BaseStats = {
		Attack = 0,
		Defense = 0,
		MaxHp = GameConstants.PrivateServer.TrainingDummyMaxHp,
		Speed = 100,
		CritChance = 0,
		CritDamage = 0,
	},
	Basic = B("training_dummy_basic", "Idle", "O boneco não ataca.", "FrontEnemy", 0, nil),
	Ultimate = nil,
	TelegraphSkill = nil,
	SpriteKey = "training_dummy",
})

return CombatMath.BuildCatalog(enemies, function(def: EnemyDef): string
	return def.Id
end)
