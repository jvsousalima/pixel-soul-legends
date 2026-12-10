--!strict
--[[
	AwakeningCatalog.luau — 10 Awakenings (Id = "<heroId>_awakened") — Agente 3A.
	Tema visual: Anime Shonen (clãs, dojos, espíritos e técnicas); ids e mecânica inalterados.

	[BASE: calibrar no playtest] Requisitos e custos por raridade (sinks de Gold/BoundGems):
	Rare 30/3 cópias, Epic 40/4, Legendary 50/5, Mythic 60/6, Secret 65/6, Divine 70/6.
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
		"Mist Sage, Lua Cheia",
		"O sábio ergue a lua cheia: o selo atordoa por mais tempo e enfraquece muito mais.",
		30,
		3,
		20000,
		0,
		1.35,
		U(
			"chrono_weaver_awakened_ult",
			"Full Moon Seal",
			"Selo da lua cheia: atordoa e enfraquece severamente todos os inimigos.",
			"AllEnemies",
			1.2,
			0,
			{ E("Stun", 1, 14, 0), E("AttackDown", 1, 40, 0.3), E("DefenseDown", 1, 40, 0.15) },
			true
		)
	),
	awakening(
		"rune_tinkerer",
		"Rune Shaman, Ancestral",
		"A forma ancestral desperta o espírito dos antepassados no amuleto, sustentando a equipe inteira.",
		40,
		4,
		50000,
		200,
		1.45,
		U(
			"rune_tinkerer_awakened_ult",
			"Ancestral Rune Overdrive",
			"Runas ancestrais: ataque muito maior, regeneração, escudo e cura para toda a equipe.",
			"AllAllies",
			0,
			1.2,
			{ E("AttackUp", 1, 60, 0.45), E("Regen", 1, 60, 0.5), E("Shield", 1, 60, 1.0) },
			false
		)
	),
	awakening(
		"thorn_automaton",
		"Bramble Guardian, Rei dos Espinhos",
		"O rei dos espinhos floresce em armaduras de espinhos e quebra a defesa inimiga.",
		40,
		4,
		50000,
		200,
		1.45,
		U(
			"thorn_automaton_awakened_ult",
			"Thornking Storm",
			"Tempestade do rei dos espinhos: fere, envenena e expõe a defesa de todos os inimigos.",
			"AllEnemies",
			1.4,
			0,
			{ E("DefenseDown", 1, 40, 0.3), E("Poison", 1, 30, 0.05) },
			true
		)
	),
	awakening(
		"solar_smith",
		"Sunfire Striker, Sol Pleno",
		"O lutador se funde ao sol pleno: cada golpe queima como uma supernova.",
		50,
		5,
		150000,
		500,
		1.6,
		U(
			"solar_smith_awakened_ult",
			"Sunborn Supernova",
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
		"Comet Mystic, Chuva de Estrelas",
		"A chuva de estrelas ilumina o campo: cura e ataque ainda maiores para a equipe.",
		50,
		5,
		150000,
		500,
		1.6,
		U(
			"star_cartographer_awakened_ult",
			"Starfall Guidance",
			"Guia das estrelas cadentes: cura forte, ataque e defesa maiores para toda a equipe.",
			"AllAllies",
			0,
			2.4,
			{ E("AttackUp", 1, 60, 0.4), E("DefenseUp", 1, 60, 0.2) },
			false
		)
	),
	awakening(
		"umbral_regulator",
		"Night Bastion, Meia-Noite Eterna",
		"A meia-noite eterna chega: o decreto silencia por mais tempo e ainda atordoa os inimigos.",
		50,
		5,
		150000,
		500,
		1.6,
		U(
			"umbral_regulator_awakened_ult",
			"Midnight Decree",
			"Decreto da meia-noite: silencia, atordoa e enfraquece todos os inimigos.",
			"AllEnemies",
			1.6,
			0,
			{ E("Silence", 1, 30, 0), E("Stun", 0.5, 10, 0), E("AttackDown", 1, 40, 0.3) },
			true
		)
	),
	awakening(
		"phoenix_horologist",
		"Ashen Phoenix, Renascimento Dourado",
		"A fênix renasce em ouro: dano devastador e cura maior ao lutador.",
		60,
		6,
		400000,
		1000,
		1.75,
		U(
			"phoenix_horologist_awakened_ult",
			"Golden Rebirth",
			"Renascimento dourado: queimadura intensa em todos e grande cura própria.",
			"AllEnemies",
			3.4,
			1.2,
			{ E("Burn", 1, 30, 0.45) },
			true
		)
	),
	awakening(
		"astral_arbiter",
		"Radiant Sovereign, Coroa de Luz",
		"A coroa de luz se recompõe: o soberano julga o céu e a terra com estrelas incandescentes.",
		70,
		6,
		1000000,
		2000,
		1.8,
		U(
			"astral_arbiter_awakened_ult",
			"Crown Judgement",
			"Julgamento da coroa: chuva de estrelas devastadora que expõe a defesa de todos.",
			"AllEnemies",
			5.0,
			0,
			{ E("DefenseDown", 1, 50, 0.4) },
			true
		)
	),
	awakening(
		"saint_envoy",
		"Saint Envoy, Expresso Celestial",
		"O Expresso Bendito ganha trilhos de luz: cura, escudo e proteção ainda maiores para toda a equipe.",
		65,
		6,
		700000,
		1500,
		1.7,
		U(
			"saint_envoy_awakened_ult",
			"Celestial Express",
			"O Expresso Celestial varre o campo: cura imensa, escudo, ataque, defesa e regeneração para toda a equipe.",
			"AllAllies",
			0,
			3.0,
			{
				E("Shield", 1, 60, 1.6),
				E("AttackUp", 1, 60, 0.3),
				E("DefenseUp", 1, 60, 0.3),
				E("Regen", 1, 60, 0.45),
			},
			false
		)
	),
	awakening(
		"shade_tamer",
		"Shade Tamer, Besta Suprema",
		"A besta de sombra atinge a forma suprema e responde a cada golpe sofrido com mais oito lâminas.",
		65,
		6,
		700000,
		1500,
		1.7,
		U(
			"shade_tamer_awakened_ult",
			"Eight-Edge Convergence",
			"As oito lâminas convergem: dano devastador em todos os inimigos e grande reforço de ataque e defesa à equipe.",
			"AllEnemies",
			4.2,
			0,
			{ E("AttackUp", 1, 50, 0.4), E("DefenseUp", 1, 50, 0.3), E("DefenseDown", 1, 40, 0.2) },
			true
		)
	),
}

return CombatMath.BuildCatalog(awakenings, function(def: AwakeningDef): string
	return def.Id
end)
