--!strict
--[[
	AwakeningCatalog.luau — 8 Awakenings (Id = "<heroId>_awakened") — Agente 3A.

	[BASE: calibrar no playtest] Requisitos e custos por raridade (sinks de Gold/BoundGems):
	Rare 30/3 cópias, Epic 40/4, Legendary 50/5, Mythic 60/6, Divine 70/6.
]]

local Types = require("../Types")
local CombatMath = require("../Modules/CombatMath")

type AwakeningDef = Types.AwakeningDef
type SkillDef = Types.SkillDef
type CurrencyCost = Types.CurrencyCost

local E = CombatMath.Effect
local U = CombatMath.UltimateSkill

local function awakening(
	heroId: string,
	name: string,
	description: string,
	requiredLevel: number,
	requiredDuplicates: number,
	gold: number,
	boundGems: number,
	statMultiplier: number,
	ultimate: SkillDef
): AwakeningDef
	local costs: { CurrencyCost } = { { Currency = "Gold", Amount = gold } }
	if boundGems > 0 then
		table.insert(costs, { Currency = "BoundGems", Amount = boundGems })
	end
	return {
		Id = heroId .. "_awakened",
		HeroId = heroId,
		Name = name,
		Description = description,
		RequiredLevel = requiredLevel,
		RequiredDuplicates = requiredDuplicates,
		Costs = costs,
		StatMultiplier = statMultiplier,
		Ultimate = ultimate,
		SpriteKey = heroId .. "_awakened",
	}
end

local awakenings: { AwakeningDef } = {
	awakening(
		"chrono_weaver",
		"Chrono Weaver, Hora Suspensa",
		"O tecelão fecha o relógio: a runa atordoa por mais tempo e enfraquece muito mais.",
		30,
		3,
		20000,
		0,
		1.35,
		U(
			"chrono_weaver_awakened_ult",
			"Suspended Hour",
			"Runa de hora suspensa: atordoa e enfraquece severamente todos os inimigos.",
			"AllEnemies",
			1.2,
			0,
			{ E("Stun", 1, 14, 0), E("AttackDown", 1, 40, 0.3), E("DefenseDown", 1, 40, 0.15) },
			true
		)
	),
	awakening(
		"rune_tinkerer",
		"Rune Tinkerer, Grande Alambique",
		"A forma despertada transforma o frasco esmeralda num alambique que sustenta a equipe inteira.",
		40,
		4,
		50000,
		200,
		1.45,
		U(
			"rune_tinkerer_awakened_ult",
			"Grand Alembic Overdrive",
			"Alambique de runas: ataque muito maior, regeneração, escudo e cura para toda a equipe.",
			"AllAllies",
			0,
			1.2,
			{ E("AttackUp", 1, 60, 0.45), E("Regen", 1, 60, 0.5), E("Shield", 1, 60, 1.0) },
			false
		)
	),
	awakening(
		"thorn_automaton",
		"Thorn Automaton, Roseira de Ferro",
		"A roseira de ferro floresce em escudos de espinhos e quebra a defesa inimiga.",
		40,
		4,
		50000,
		200,
		1.45,
		U(
			"thorn_automaton_awakened_ult",
			"Ironbloom Gearstorm",
			"Tempestade de espinhos de ferro: fere, envenena e expõe a defesa de todos os inimigos.",
			"AllEnemies",
			1.4,
			0,
			{ E("DefenseDown", 1, 40, 0.3), E("Poison", 1, 30, 0.05) },
			true
		)
	),
	awakening(
		"solar_smith",
		"Solar Smith, Forjado em Sol",
		"O ferreiro funde-se ao sol cativo: cada golpe queima como uma supernova.",
		50,
		5,
		150000,
		500,
		1.6,
		U(
			"solar_smith_awakened_ult",
			"Sunforged Supernova",
			"Supernova ampliada que carboniza todos os inimigos.",
			"AllEnemies",
			2.8,
			0,
			{ E("Burn", 1, 30, 0.35) },
			true
		)
	),
	awakening(
		"star_cartographer",
		"Star Cartographer, Atlas Celeste",
		"O atlas celeste revela o céu inteiro: cura e ataque ainda maiores para a equipe.",
		50,
		5,
		150000,
		500,
		1.6,
		U(
			"star_cartographer_awakened_ult",
			"Celestial Atlas",
			"Atlas do céu: cura forte, ataque e defesa maiores para toda a equipe.",
			"AllAllies",
			0,
			2.4,
			{ E("AttackUp", 1, 60, 0.4), E("DefenseUp", 1, 60, 0.2) },
			false
		)
	),
	awakening(
		"umbral_regulator",
		"Umbral Regulator, Hora Zero",
		"A hora zero chega: o édito silencia por mais tempo e ainda atordoa os inimigos.",
		50,
		5,
		150000,
		500,
		1.6,
		U(
			"umbral_regulator_awakened_ult",
			"Zero Hour Edict",
			"Édito da hora zero: silencia, atordoa e enfraquece todos os inimigos.",
			"AllEnemies",
			1.6,
			0,
			{ E("Silence", 1, 30, 0), E("Stun", 0.5, 10, 0), E("AttackDown", 1, 40, 0.3) },
			true
		)
	),
	awakening(
		"phoenix_horologist",
		"Phoenix Horologist, Alvorada Eterna",
		"A fênix renasce a cada badalada: dano devastador e cura maior ao relojoeiro.",
		60,
		6,
		400000,
		1000,
		1.75,
		U(
			"phoenix_horologist_awakened_ult",
			"Eternal Dawn Chime",
			"Badalada da alvorada eterna: queimadura intensa em todos e grande cura própria.",
			"AllEnemies",
			3.4,
			1.2,
			{ E("Burn", 1, 30, 0.45) },
			true
		)
	),
	awakening(
		"astral_arbiter",
		"Astral Arbiter, Soberano Estelar",
		"A auréola se recompõe: o soberano julga o céu e a terra com estrelas incandescentes.",
		70,
		6,
		1000000,
		2000,
		1.8,
		U(
			"astral_arbiter_awakened_ult",
			"Sovereign Judgement",
			"Julgamento soberano: chuva de estrelas devastadora que expõe a defesa de todos.",
			"AllEnemies",
			5.0,
			0,
			{ E("DefenseDown", 1, 50, 0.4) },
			true
		)
	),
}

return CombatMath.BuildCatalog(awakenings, function(def: AwakeningDef): string
	return def.Id
end)
