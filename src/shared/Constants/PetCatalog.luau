--!strict
--[[
	PetCatalog.luau — 8 pets originais (7 raridades, 5 elementos) — Agente 3A.

	TeamModifiers: passiva aplicada ao time inteiro (a versão Shiny multiplica por ShinyMultiplier).
	Skill: habilidade periódica (CooldownTicks em passos de simulação; 5 passos = 1 s em 1x).
]]

local Types = require("../Types")
local CombatMath = require("../Modules/CombatMath")

type PetDef = Types.PetDef
type Element = Types.Element
type Rarity = Types.Rarity
type StatModifier = Types.StatModifier
type SkillDef = Types.SkillDef

local E = CombatMath.Effect
local S = CombatMath.PeriodicSkill

local function pet(
	id: string,
	name: string,
	description: string,
	element: Element,
	rarity: Rarity,
	modifiers: { StatModifier },
	skill: SkillDef
): PetDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Element = element,
		Rarity = rarity,
		TeamModifiers = modifiers,
		Skill = skill,
		ShinyMultiplier = 1.5,
		SpriteKey = id,
	}
end

local pets: { PetDef } = {
	pet(
		"ember_wisp",
		"Ember Wisp",
		"Fagulha curiosa que escapou da Forja Solar.",
		"Fire",
		"Common",
		{ { Stat = "Attack", Percent = 0.03 } },
		S("ember_wisp_skill", "Spark Dart", "Lança uma fagulha no inimigo da frente.", "FrontEnemy", 0.8, 0, 30, nil)
	),
	pet(
		"cog_beetle",
		"Cog Beetle",
		"Besouro de casco de engrenagem que protege a equipe.",
		"Nature",
		"Rare",
		{ { Stat = "Defense", Percent = 0.05 } },
		S(
			"cog_beetle_skill",
			"Plate Pulse",
			"Pulso que cria um escudo para toda a equipe.",
			"AllAllies",
			0,
			0,
			60,
			{ E("Shield", 1, 30, 0.8) }
		)
	),
	pet(
		"lumen_moth",
		"Lumen Moth",
		"Mariposa de asas de lente que mira o inimigo mais frágil.",
		"Light",
		"Rare",
		{ { Stat = "CritChance", Percent = 0.03 } },
		S("lumen_moth_skill", "Prism Dart", "Dardo de luz no inimigo com menos vida.", "LowestHpEnemy", 0.9, 0, 35, nil)
	),
	pet(
		"umbra_gearcat",
		"Umbra Gearcat",
		"Gato de sombra e engrenagens que salta sobre a presa mais ferida.",
		"Dark",
		"Epic",
		{ { Stat = "Attack", Percent = 0.06 }, { Stat = "CritDamage", Percent = 0.1 } },
		S(
			"umbra_gearcat_skill",
			"Shadow Pounce",
			"Salto sombrio no inimigo com menos vida.",
			"LowestHpEnemy",
			1.6,
			0,
			50,
			nil
		)
	),
	pet(
		"brass_phoenixling",
		"Brass Phoenixling",
		"Filhote de fênix de latão que canta chamas.",
		"Fire",
		"Legendary",
		{ { Stat = "Attack", Percent = 0.08 }, { Stat = "Speed", Percent = 0.04 } },
		S(
			"brass_phoenixling_skill",
			"Flare Chirp",
			"Canto flamejante que queima todos os inimigos.",
			"AllEnemies",
			1.0,
			0,
			70,
			{ E("Burn", 1, 20, 0.15) }
		)
	),
	pet(
		"mist_kelpie",
		"Mist Kelpie",
		"Cavalo-d'água de névoa que cura a equipe com a maré.",
		"Water",
		"Mythic",
		{ { Stat = "MaxHp", Percent = 0.1 }, { Stat = "Defense", Percent = 0.08 } },
		S(
			"mist_kelpie_skill",
			"Tidal Mend",
			"Cura toda a equipe e a regenera.",
			"AllAllies",
			0,
			1.0,
			70,
			{ E("Regen", 1, 30, 0.2) }
		)
	),
	pet(
		"chrono_koi",
		"Chrono Koi",
		"Carpa de escamas de relógio que nada pelas horas.",
		"Water",
		"Secret",
		{ { Stat = "Speed", Percent = 0.08 }, { Stat = "MaxHp", Percent = 0.08 } },
		S(
			"chrono_koi_skill",
			"Slow Current",
			"Corrente temporal que atordoa e fere todos os inimigos.",
			"AllEnemies",
			1.0,
			0,
			80,
			{ E("Stun", 0.6, 8, 0) }
		)
	),
	pet(
		"orrery_fox",
		"Orrery Fox",
		"Raposa celeste cujos anéis giram como um planetário.",
		"Light",
		"Divine",
		{
			{ Stat = "Attack", Percent = 0.1 },
			{ Stat = "Speed", Percent = 0.06 },
			{ Stat = "CritChance", Percent = 0.05 },
		},
		S(
			"orrery_fox_skill",
			"Ring Eclipse",
			"Anéis celestes ferem e expõem a defesa de todos os inimigos.",
			"AllEnemies",
			1.4,
			0,
			60,
			{ E("DefenseDown", 1, 30, 0.2) }
		)
	),
}

return CombatMath.BuildCatalog(pets, function(def: PetDef): string
	return def.Id
end)
