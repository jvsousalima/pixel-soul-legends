--!strict
--[[
	Testes do CombatMath (Agente 3A). Rodar: lune run tests/a3a_combatmath.spec.luau
]]

local GameConstants = require("../src/shared/Constants/GameConstants")
local CombatMath = require("../src/shared/Modules/CombatMath")
local Types = require("../src/shared/Types")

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

-- Lune não tem `Random`: LCG mínimo com a mesma interface usada pelo CombatMath (NextNumber).
local function newRandom(seed: number): any
	local state = seed % 2147483647
	if state <= 0 then
		state += 2147483646
	end
	return {
		NextNumber = function(_self: any): number
			state = (state * 48271) % 2147483647
			return state / 2147483647
		end,
	}
end

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-6
end

-- Elemental
local adv = GameConstants.Element.AdvantageMultiplier
local dis = GameConstants.Element.DisadvantageMultiplier
check("Fire > Nature", near(CombatMath.ElementMultiplier("Fire", "Nature"), adv))
check("Water > Fire", near(CombatMath.ElementMultiplier("Water", "Fire"), adv))
check("Nature > Water", near(CombatMath.ElementMultiplier("Nature", "Water"), adv))
check("Nature < Fire", near(CombatMath.ElementMultiplier("Nature", "Fire"), dis))
check("Fire < Water", near(CombatMath.ElementMultiplier("Fire", "Water"), dis))
check("Water < Nature", near(CombatMath.ElementMultiplier("Water", "Nature"), dis))
check("Light > Dark", near(CombatMath.ElementMultiplier("Light", "Dark"), adv))
check("Dark > Light", near(CombatMath.ElementMultiplier("Dark", "Light"), adv))
check("mesmo elemento neutro", near(CombatMath.ElementMultiplier("Fire", "Fire"), 1))
check("Fire x Light neutro", near(CombatMath.ElementMultiplier("Fire", "Light"), 1))
check("Light x Water neutro", near(CombatMath.ElementMultiplier("Light", "Water"), 1))

-- Mitigação
local scaling = GameConstants.Combat.DefenseScaling
check("mitigação defesa 0", near(CombatMath.Mitigate(100, 0), 100))
check("mitigação defesa = scaling", near(CombatMath.Mitigate(100, scaling), 50))
check("mitigação defesa negativa = 0", near(CombatMath.Mitigate(100, -50), 100))

-- Dano
check("dano mínimo", CombatMath.ComputeDamage(1, 0.01, 10000, 1, false, 0.5, 1) == GameConstants.Combat.MinDamage)
check("dano sem crit", CombatMath.ComputeDamage(100, 1, 0, 1, false, 0.5, 1) == 100)
check("dano com crit", CombatMath.ComputeDamage(100, 1, 0, 1, true, 0.5, 1) == 150)
check("dano elemental", CombatMath.ComputeDamage(100, 1, 0, adv, false, 0.5, 1) == 125)
check("dano com bônus", CombatMath.ComputeDamage(100, 1, 0, 1, false, 0.5, 1.35) == 135)
check("dano inteiro", CombatMath.ComputeDamage(33, 1.3, 17, 1, false, 0.5, 1) % 1 == 0)

-- Crítico (determinismo e teto)
check("crit cap", near(CombatMath.ClampCritChance(5), GameConstants.Combat.CritChanceCap))
check("crit piso", near(CombatMath.ClampCritChance(-1), 0))
local rngA = newRandom(42)
local rngB = newRandom(42)
local sameSequence = true
for _ = 1, 50 do
	if CombatMath.RollCrit(rngA, 0.5) ~= CombatMath.RollCrit(rngB, 0.5) then
		sameSequence = false
	end
end
check("crit determinístico por seed", sameSequence)
local rngC = newRandom(7)
local critCount = 0
for _ = 1, 4000 do
	if CombatMath.RollCrit(rngC, 0.25) then
		critCount += 1
	end
end
check("crit ~25%", critCount > 800 and critCount < 1200)
check("crit 0 nunca", not CombatMath.RollCrit(newRandom(1), 0))

-- Modificadores
local base: Types.StatBlock =
	{ Attack = 100, Defense = 50, MaxHp = 200, Speed = 100, CritChance = 0.1, CritDamage = 0.5 }
local modded = CombatMath.ApplyModifiers(base, {
	{ Stat = "Attack", Percent = 0.1 },
	{ Stat = "Attack", Percent = 0.1 },
	{ Stat = "CritChance", Percent = 0.05 },
	{ Stat = "CritDamage", Percent = 0.2 },
})
check("modificador multiplicativo soma", near(modded.Attack, 120))
check("modificador crit absoluto", near(modded.CritChance, 0.15))
check("modificador crit damage", near(modded.CritDamage, 0.7))
check("original intacto", base.Attack == 100)
check(
	"crit cap em modificadores",
	near(CombatMath.ApplyModifiers(base, { { Stat = "CritChance", Percent = 5 } }).CritChance, 0.75)
)

-- Poder
local p1 = CombatMath.PowerOfStats(base)
local stronger = CombatMath.CopyStats(base)
stronger.Attack = 200
check("poder cresce com ataque", CombatMath.PowerOfStats(stronger) > p1)
check("poder inteiro", p1 % 1 == 0)
check("TeamPower soma", CombatMath.TeamPower({ base, base }, nil) == p1 * 2)
check("TeamPower com pet", CombatMath.TeamPower({ base }, base) == p1 * 2)
check("poder de referência cresce", CombatMath.ReferenceTeamPower(10) > CombatMath.ReferenceTeamPower(1))
check("poder de referência monotônico", CombatMath.ReferenceTeamPower(80) > CombatMath.ReferenceTeamPower(79))

-- Curvas de level-up
check("xp nível 1", CombatMath.AccountXpToNext(1) == 100)
check("xp cresce", CombatMath.AccountXpToNext(50) > CombatMath.AccountXpToNext(49))
check("ouro herói nível 1", CombatMath.HeroLevelGoldCost(1) == 40)
check("ouro herói cresce", CombatMath.HeroLevelGoldCost(30) > CombatMath.HeroLevelGoldCost(29))
check(
	"ouro intervalo = soma",
	CombatMath.HeroLevelGoldCostRange(5, 3)
		== CombatMath.HeroLevelGoldCost(5) + CombatMath.HeroLevelGoldCost(6) + CombatMath.HeroLevelGoldCost(7)
)
check("ouro intervalo 0 níveis", CombatMath.HeroLevelGoldCostRange(5, 0) == 0)
check("ouro pet nível 1", CombatMath.PetLevelGoldCost(1) == 60)
check("nível máximo awakened", CombatMath.MaxHeroLevel(true) == GameConstants.Progression.MaxHeroLevelAwakened)
check("nível máximo normal", CombatMath.MaxHeroLevel(false) == GameConstants.Progression.MaxHeroLevel)

-- Índice de estágio
check("índice 1_1", CombatMath.GlobalStageIndex(1, 1) == 1)
check("índice 2_1", CombatMath.GlobalStageIndex(2, 1) == 11)
check("índice 10_10", CombatMath.GlobalStageIndex(10, 10) == 100)
local chapter, stage = CombatMath.StageFromIndex(11)
check("StageFromIndex 11", chapter == 2 and stage == 1)
chapter, stage = CombatMath.StageFromIndex(100)
check("StageFromIndex 100", chapter == 10 and stage == 10)
chapter, stage = CombatMath.StageFromIndex(10)
check("StageFromIndex 10", chapter == 1 and stage == 10)

-- Stats de herói
local roleBase, roleGrowth = CombatMath.BuildRoleStats("DPS", "Epic")
check("rarity multiplica base", roleBase.Attack > 22)
check("growth positivo", roleGrowth.Attack > 0 and roleGrowth.MaxHp > 0)
local fakeHero: Types.HeroDef = {
	Id = "x",
	Name = "x",
	Title = "x",
	Description = "x",
	Element = "Fire",
	Rarity = "Common",
	Role = "DPS",
	Faction = "x",
	BaseStats = { Attack = 20, Defense = 10, MaxHp = 100, Speed = 100, CritChance = 0.1, CritDamage = 0.5 },
	GrowthPerLevel = { Attack = 2, Defense = 1, MaxHp = 10, Speed = 0, CritChance = 0, CritDamage = 0 },
	Basic = CombatMath.BasicSkill("a", "a", "a", "FrontEnemy", 1, nil),
	Ultimate = CombatMath.UltimateSkill("b", "b", "b", "AllEnemies", 1, 0, nil, true),
	Passive = nil,
	AwakeningId = nil,
	IsSummonable = true,
	SpriteKey = "x",
}
local lvl1 = CombatMath.HeroStatsAt(fakeHero, 1, 0, nil)
check("nível 1 = base", near(lvl1.Attack, 20) and near(lvl1.MaxHp, 100))
local lvl11 = CombatMath.HeroStatsAt(fakeHero, 11, 0, nil)
check("nível 11 cresce 10x", near(lvl11.Attack, 40) and near(lvl11.MaxHp, 200))
local dupes = CombatMath.HeroStatsAt(fakeHero, 1, 5, nil)
check("duplicatas +2% por cópia", near(dupes.Attack, 20 * 1.1))
local capped = CombatMath.HeroStatsAt(fakeHero, 1, 1000, nil)
check("duplicatas com teto", near(capped.Attack, 20 * (1 + 0.02 * CombatMath.Tuning.MaxDuplicateCopies)))
local awakening: Types.AwakeningDef = {
	Id = "x_awakened",
	HeroId = "x",
	Name = "x",
	Description = "x",
	RequiredLevel = 1,
	RequiredDuplicates = 1,
	Costs = {},
	StatMultiplier = 1.5,
	Ultimate = nil,
	SpriteKey = "x",
}
check("awakening multiplica", near(CombatMath.HeroStatsAt(fakeHero, 1, 0, awakening).Attack, 30))
check("velocidade não escala com awakening", near(CombatMath.HeroStatsAt(fakeHero, 1, 0, awakening).Speed, 100))
check(
	"nível clampado",
	CombatMath.HeroStatsAt(fakeHero, 9999, 0, nil).Attack
		== CombatMath.HeroStatsAt(fakeHero, GameConstants.Progression.MaxHeroLevelAwakened, 0, nil).Attack
)

-- Pet
local fakePet: Types.PetDef = {
	Id = "p",
	Name = "p",
	Description = "p",
	Element = "Fire",
	Rarity = "Rare",
	TeamModifiers = { { Stat = "Attack", Percent = 0.1 } },
	Skill = CombatMath.PeriodicSkill("s", "s", "s", "FrontEnemy", 1, 0, 30, nil),
	ShinyMultiplier = 1.5,
	SpriteKey = "p",
}
check(
	"pet shiny mais forte",
	CombatMath.PetStatsAt(fakePet, 1, true).Attack > CombatMath.PetStatsAt(fakePet, 1, false).Attack
)
check(
	"pet nível cresce",
	CombatMath.PetStatsAt(fakePet, 10, false).Attack > CombatMath.PetStatsAt(fakePet, 1, false).Attack
)
check("pet shiny modificadores", near(CombatMath.PetModifiers(fakePet, true)[1].Percent, 0.15))
check("pet normal modificadores", near(CombatMath.PetModifiers(fakePet, false)[1].Percent, 0.1))

-- Team-Ups com catálogo sintético
local teamUps = CombatMath.BuildCatalog({
	{
		Id = "t1",
		Name = "t1",
		Description = "t1",
		RequiredHeroIds = {},
		RequiredElement = "Fire" :: Types.Element?,
		RequiredElementCount = 2,
		Modifiers = { { Stat = "Attack" :: Types.StatId, Percent = 0.1 } },
	},
	{
		Id = "t2",
		Name = "t2",
		Description = "t2",
		RequiredHeroIds = { "a", "b" },
		RequiredElement = nil :: Types.Element?,
		RequiredElementCount = 0,
		Modifiers = { { Stat = "Speed" :: Types.StatId, Percent = 0.1 } },
	},
	{
		Id = "t3",
		Name = "t3",
		Description = "t3",
		RequiredHeroIds = {},
		RequiredElement = nil :: Types.Element?,
		RequiredElementCount = 0,
		Modifiers = {},
	},
}, function(def: Types.TeamUpDef): string
	return def.Id
end)
local active = CombatMath.ActiveTeamUps({
	{ HeroId = "a", Element = "Fire" },
	{ HeroId = "b", Element = "Fire" },
	{ HeroId = "c", Element = "Water" },
}, teamUps)
check("2 team-ups ativos", #active == 2)
check("team-up sem regra nunca ativa", #CombatMath.ActiveTeamUps({ { HeroId = "z", Element = "Fire" } }, teamUps) == 0)
check("modificadores coletados", #CombatMath.TeamUpModifiers(active) == 2)
check("catálogo congelado", table.isfrozen(teamUps) and table.isfrozen(teamUps.ById))
check("beneficial", CombatMath.IsBeneficial("Shield") and not CombatMath.IsBeneficial("Burn"))

-- Enemy stats
local enemyDef: Types.EnemyDef = {
	Id = "e",
	Name = "e",
	Element = "Fire",
	Role = "DPS",
	IsBoss = false,
	BaseStats = { Attack = 10, Defense = 10, MaxHp = 100, Speed = 100, CritChance = 0.05, CritDamage = 0.5 },
	Basic = CombatMath.BasicSkill("e", "e", "e", "FrontEnemy", 1, nil),
	Ultimate = nil,
	TelegraphSkill = nil,
	SpriteKey = "e",
}
check("inimigo nível 1 = base", near(CombatMath.EnemyStatsAt(enemyDef, 1).MaxHp, 100))
check("inimigo cresce", CombatMath.EnemyStatsAt(enemyDef, 11).MaxHp > 200)

print(string.format("a3a_combatmath: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("testes do CombatMath falharam")
end
