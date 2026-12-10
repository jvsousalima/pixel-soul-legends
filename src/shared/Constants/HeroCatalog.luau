--!strict
--[[
	HeroCatalog.luau — 20 heróis 100% originais (tema Arcanepunk Celestial) — Agente 3A.

	Distribuição: 7 raridades, 5 elementos (4 por elemento, uma facção cada) e 3 papéis.
	Atributos base/crescimento vêm de CombatMath.BuildRoleStats (papel x raridade).
	Passivas são aplicadas como status permanente no início da batalha.
	SpriteKey = Id (AssetRegistry).
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")

type Element = Types.Element
type Rarity = Types.Rarity
type Role = Types.Role
type SkillDef = Types.SkillDef
type HeroDef = Types.HeroDef

local E = CombatMath.Effect
local PERMANENT = GameConstants.Combat.MaxTicksPerBattle

local function hero(
	id: string,
	name: string,
	title: string,
	description: string,
	element: Element,
	rarity: Rarity,
	role: Role,
	awakeningId: string?,
	basic: SkillDef,
	ultimate: SkillDef,
	passive: SkillDef?
): HeroDef
	local base, growth = CombatMath.BuildRoleStats(role, rarity)
	return {
		Id = id,
		Name = name,
		Title = title,
		Description = description,
		Element = element,
		Rarity = rarity,
		Role = role,
		Faction = GameConstants.Element.Faction[element],
		BaseStats = base,
		GrowthPerLevel = growth,
		Basic = basic,
		Ultimate = ultimate,
		Passive = passive,
		AwakeningId = awakeningId,
		IsSummonable = true,
		SpriteKey = id,
	}
end

local B = CombatMath.BasicSkill
local U = CombatMath.UltimateSkill
local P = CombatMath.PassiveSkill

local heroes: { HeroDef } = {
	-- ===== Forja Solar (Fogo) =====
	hero(
		"cinder_apprentice",
		"Cinder Apprentice",
		"Aprendiz da Forja",
		"Jovem aprendiz que sopra brasas em engrenagens para fazer fagulhas dançarem.",
		"Fire",
		"Common",
		"DPS",
		nil,
		B("cinder_apprentice_basic", "Spark Jab", "Golpe rápido que pode incendiar o alvo.", "FrontEnemy", 1.0, {
			E("Burn", 0.25, 15, 0.15),
		}),
		U(
			"cinder_apprentice_ult",
			"Cinder Burst",
			"Explosão de brasas que queima todos os inimigos.",
			"AllEnemies",
			1.1,
			0,
			{ E("Burn", 1, 20, 0.2) },
			true
		),
		nil
	),
	hero(
		"forge_warden",
		"Forge Warden",
		"Guardião da Bigorna",
		"Sentinela de armadura aquecida que protege a Forja Solar com martelos de vapor.",
		"Fire",
		"Rare",
		"Tank",
		nil,
		B("forge_warden_basic", "Anvil Swing", "Marteladas que podem queimar o alvo.", "FrontEnemy", 1.0, {
			E("Burn", 0.2, 15, 0.12),
		}),
		U(
			"forge_warden_ult",
			"Molten Aegis",
			"Escudo de metal fundido para toda a equipe.",
			"AllAllies",
			0,
			0,
			{ E("DefenseUp", 1, 40, 0.25), E("Shield", 1, 40, 1.0) },
			false
		),
		P(
			"forge_warden_passive",
			"Heat Plating",
			"Placas aquecidas: +15% de defesa.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.15) }
		)
	),
	hero(
		"solar_smith",
		"Solar Smith",
		"Ferreiro do Sol Cativo",
		"Forja lâminas com luz estelar capturada e as arremessa como cometas.",
		"Fire",
		"Legendary",
		"DPS",
		"solar_smith_awakened",
		B("solar_smith_basic", "Sunhammer", "Martelada solar que pode incendiar.", "FrontEnemy", 1.15, {
			E("Burn", 0.3, 15, 0.18),
		}),
		U(
			"solar_smith_ult",
			"Supernova Forge",
			"Detona uma supernova na Forja, ferindo e queimando todos.",
			"AllEnemies",
			1.8,
			0,
			{ E("Burn", 1, 25, 0.25) },
			true
		),
		P(
			"solar_smith_passive",
			"Stellar Temper",
			"Aço temperado em estrelas: +10% de ataque.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"phoenix_horologist",
		"Phoenix Horologist",
		"Relojoeiro da Fênix",
		"Cada badalada de seu relógio incendeia o ar e devolve vida a quem o serve.",
		"Fire",
		"Mythic",
		"DPS",
		"phoenix_horologist_awakened",
		B("phoenix_horologist_basic", "Ember Tick", "Pulso de brasa que pode incendiar.", "FrontEnemy", 1.2, {
			E("Burn", 0.35, 15, 0.2),
		}),
		U(
			"phoenix_horologist_ult",
			"Rebirth Chime",
			"Badalada flamejante que fere todos os inimigos e cura o relojoeiro.",
			"AllEnemies",
			2.2,
			0.6,
			{ E("Burn", 1, 25, 0.3) },
			true
		),
		P(
			"phoenix_horologist_passive",
			"Cinder Mainspring",
			"Mola de cinzas: +15% de ataque.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.15) }
		)
	),

	-- ===== Maré Alquímica (Água) =====
	hero(
		"brine_guardian",
		"Brine Guardian",
		"Escudeiro da Salmoura",
		"Guarda dos canais que usa um escudo de coral e cobre de cobre para segurar a maré.",
		"Water",
		"Common",
		"Tank",
		nil,
		B("brine_guardian_basic", "Tidal Bash", "Pancada de escudo encharcado.", "FrontEnemy", 1.0, nil),
		U(
			"brine_guardian_ult",
			"Brine Bulwark",
			"Muralha de água salgada protege toda a equipe.",
			"AllAllies",
			0,
			0,
			{ E("Shield", 1, 40, 1.5), E("DefenseUp", 1, 40, 0.2) },
			false
		),
		P(
			"brine_guardian_passive",
			"Salt Skin",
			"Pele curtida pelo sal: +10% de defesa.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"chrono_weaver",
		"Chrono Weaver",
		"Tecelão do Tempo",
		"Duelista encapuzado de manto azul-marinho e dourado que costura segundos com um florete de prata.",
		"Water",
		"Rare",
		"Support",
		"chrono_weaver_awakened",
		B("chrono_weaver_basic", "Temporal Thrust", "Estocada que enfraquece o ataque do alvo.", "FrontEnemy", 0.9, {
			E("AttackDown", 0.3, 20, 0.15),
		}),
		U(
			"chrono_weaver_ult",
			"Hourglass Rune",
			"Runa hexagonal que atordoa e enfraquece todos os inimigos.",
			"AllEnemies",
			0.8,
			0,
			{ E("Stun", 1, 10, 0), E("AttackDown", 1, 30, 0.2) },
			true
		),
		P(
			"chrono_weaver_passive",
			"Clockwork Insight",
			"Compasso afinado: +5% de velocidade para a equipe.",
			"AllAllies",
			{ E("SpeedUp", 1, PERMANENT, 0.05) }
		)
	),
	hero(
		"tide_alchemist",
		"Tide Alchemist",
		"Alquimista das Marés",
		"Destila ondas em frascos curativos e os distribui entre os companheiros.",
		"Water",
		"Epic",
		"Support",
		nil,
		B("tide_alchemist_basic", "Tonic Splash", "Respingo de tônico corrosivo.", "FrontEnemy", 0.9, nil),
		U(
			"tide_alchemist_ult",
			"Elixir Tide",
			"Onda de elixir cura e regenera toda a equipe.",
			"AllAllies",
			0,
			1.2,
			{ E("Regen", 1, 40, 0.25) },
			false
		),
		P(
			"tide_alchemist_passive",
			"Purifying Mist",
			"Névoa purificadora: regenera o alquimista.",
			"Self",
			{ E("Regen", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"abyssal_distiller",
		"Abyssal Distiller",
		"Destilador do Abismo",
		"Engarrafa redemoinhos do fundo do mar e os arremessa contra o inimigo.",
		"Water",
		"Legendary",
		"DPS",
		nil,
		B("abyssal_distiller_basic", "Deep Draught", "Frasco pesado de água abissal.", "FrontEnemy", 1.15, nil),
		U(
			"abyssal_distiller_ult",
			"Maelstrom Vial",
			"Redemoinho que fere e pode congelar todos os inimigos.",
			"AllEnemies",
			1.6,
			0,
			{ E("Freeze", 0.5, 8, 0) },
			true
		),
		nil
	),

	-- ===== Jardim de Engrenagens (Natureza) =====
	hero(
		"gear_sprout",
		"Gear Sprout",
		"Broto de Engrenagem",
		"Muda curiosa que cresceu em torno de uma engrenagem esquecida.",
		"Nature",
		"Common",
		"Support",
		nil,
		B("gear_sprout_basic", "Sprocket Pat", "Tapinha de engrenagem.", "FrontEnemy", 0.8, nil),
		U(
			"gear_sprout_ult",
			"Sprout Mend",
			"Cura o aliado mais ferido e o regenera.",
			"LowestHpAlly",
			0,
			2.0,
			{ E("Regen", 1, 30, 0.2) },
			false
		),
		nil
	),
	hero(
		"rune_tinkerer",
		"Rune Tinkerer",
		"Engenheiro de Runas",
		"Inventor alquimista de óculos de latão e cabelo cobre, sempre com um frasco de runas na mão.",
		"Nature",
		"Epic",
		"Support",
		"rune_tinkerer_awakened",
		B("rune_tinkerer_basic", "Wrench Tap", "Chave inglesa de latão.", "FrontEnemy", 0.9, nil),
		U(
			"rune_tinkerer_ult",
			"Rune Flask Overdrive",
			"Frasco esmeralda sobrecarrega a equipe: ataque maior e regeneração.",
			"AllAllies",
			0,
			0.8,
			{ E("AttackUp", 1, 50, 0.3), E("Regen", 1, 50, 0.3) },
			false
		),
		P(
			"rune_tinkerer_passive",
			"Tinker's Tuning",
			"Ajuste fino: +8% de velocidade e +5% de ataque para a equipe.",
			"AllAllies",
			{ E("SpeedUp", 1, PERMANENT, 0.08), E("AttackUp", 1, PERMANENT, 0.05) }
		)
	),
	hero(
		"thorn_automaton",
		"Thorn Automaton",
		"Autômato de Espinhos",
		"Construto de casca e latão que floresce espinhos a cada golpe sofrido.",
		"Nature",
		"Epic",
		"Tank",
		"thorn_automaton_awakened",
		B("thorn_automaton_basic", "Thorn Slam", "Pancada espinhosa que pode envenenar.", "FrontEnemy", 1.0, {
			E("Poison", 0.25, 20, 0.04),
		}),
		U(
			"thorn_automaton_ult",
			"Bramble Gearstorm",
			"Tempestade de espinhos que expõe a defesa de todos os inimigos.",
			"AllEnemies",
			0.9,
			0,
			{ E("DefenseDown", 1, 30, 0.2) },
			true
		),
		P(
			"thorn_automaton_passive",
			"Bark Plating",
			"Casca reforçada: +20% de defesa.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.2) }
		)
	),
	hero(
		"verdant_clockmaker",
		"Verdant Clockmaker",
		"Relojoeiro Verdejante",
		"Mestre cujos relógios florescem e fazem o jardim inteiro pulsar de vida.",
		"Nature",
		"Mythic",
		"Support",
		nil,
		B("verdant_clockmaker_basic", "Vine Gear Tap", "Videira dentada que pode envenenar.", "FrontEnemy", 1.0, {
			E("Poison", 0.3, 20, 0.04),
		}),
		U(
			"verdant_clockmaker_ult",
			"Everbloom Mechanism",
			"Mecanismo de flores: cura, escudo, regeneração e ataque para toda a equipe.",
			"AllAllies",
			0,
			2.0,
			{ E("Regen", 1, 50, 0.35), E("AttackUp", 1, 50, 0.25), E("Shield", 1, 50, 1.0) },
			false
		),
		P(
			"verdant_clockmaker_passive",
			"Evergreen Cadence",
			"Cadência perene: regenera toda a equipe.",
			"AllAllies",
			{ E("Regen", 1, PERMANENT, 0.1) }
		)
	),

	-- ===== Observatório Áureo (Luz) =====
	hero(
		"lumen_cadet",
		"Lumen Cadet",
		"Cadete da Lanterna",
		"Cadete do observatório que corta a escuridão com uma lanterna-espada.",
		"Light",
		"Rare",
		"DPS",
		nil,
		B("lumen_cadet_basic", "Lantern Slash", "Corte luminoso.", "FrontEnemy", 1.0, nil),
		U("lumen_cadet_ult", "Dawn Volley", "Salva de luz sobre todos os inimigos.", "AllEnemies", 1.2, 0, nil, true),
		nil
	),
	hero(
		"aurum_sentinel",
		"Aurum Sentinel",
		"Sentinela Áurea",
		"Armadura dourada vazia, animada pela luz das constelações.",
		"Light",
		"Epic",
		"Tank",
		nil,
		B("aurum_sentinel_basic", "Gilded Strike", "Golpe de lança dourada.", "FrontEnemy", 1.0, nil),
		U(
			"aurum_sentinel_ult",
			"Sunlit Bastion",
			"Bastião de luz: escudo e cura para toda a equipe.",
			"AllAllies",
			0,
			0.5,
			{ E("Shield", 1, 40, 2.0) },
			false
		),
		P(
			"aurum_sentinel_passive",
			"Halo Ward",
			"Auréola protetora: +8% de defesa para a equipe.",
			"AllAllies",
			{ E("DefenseUp", 1, PERMANENT, 0.08) }
		)
	),
	hero(
		"star_cartographer",
		"Star Cartographer",
		"Cartógrafa Estelar",
		"Mapeia o céu em pergaminhos vivos e guia aliados pelas rotas das estrelas.",
		"Light",
		"Legendary",
		"Support",
		"star_cartographer_awakened",
		B("star_cartographer_basic", "Starchart Ping", "Marca o alvo e reduz sua defesa.", "FrontEnemy", 0.9, {
			E("DefenseDown", 0.3, 20, 0.15),
		}),
		U(
			"star_cartographer_ult",
			"Constellation Map",
			"Constelação guia: cura e fortalece o ataque de toda a equipe.",
			"AllAllies",
			0,
			1.5,
			{ E("AttackUp", 1, 50, 0.25) },
			false
		),
		P(
			"star_cartographer_passive",
			"Guiding Light",
			"Luz-guia: +6% de ataque para a equipe.",
			"AllAllies",
			{ E("AttackUp", 1, PERMANENT, 0.06) }
		)
	),
	hero(
		"astral_arbiter",
		"Astral Arbiter",
		"Árbitro Astral",
		"Soberano celestial de armadura marfim e obsidiana, com uma auréola dourada estilhaçada.",
		"Light",
		"Divine",
		"DPS",
		"astral_arbiter_awakened",
		B("astral_arbiter_basic", "Halberd Arc", "Arco de alabarda estelar.", "FrontEnemy", 1.3, nil),
		U(
			"astral_arbiter_ult",
			"Judgement of Stars",
			"Chuva de estrelas que fere e expõe todos os inimigos.",
			"AllEnemies",
			3.2,
			0,
			{ E("DefenseDown", 1, 40, 0.3) },
			true
		),
		P(
			"astral_arbiter_passive",
			"Sovereign Radiance",
			"Brilho soberano: +10% de ataque para a equipe.",
			"AllAllies",
			{ E("AttackUp", 1, PERMANENT, 0.1) }
		)
	),

	-- ===== Relojoaria do Eclipse (Trevas) =====
	hero(
		"dusk_pendulum",
		"Dusk Pendulum",
		"Pêndulo do Crepúsculo",
		"Assassino que balança uma lâmina em arco como o pêndulo de um relógio quebrado.",
		"Dark",
		"Rare",
		"DPS",
		nil,
		B("dusk_pendulum_basic", "Pendulum Cut", "Corte pendular.", "FrontEnemy", 1.05, nil),
		U("dusk_pendulum_ult", "Late Hour", "Golpe fatal no inimigo mais ferido.", "LowestHpEnemy", 3.0, 0, nil, true),
		nil
	),
	hero(
		"eclipse_gearwright",
		"Eclipse Gearwright",
		"Artífice do Eclipse",
		"Monta engrenagens de sombra que giram contra a luz.",
		"Dark",
		"Epic",
		"DPS",
		nil,
		B("eclipse_gearwright_basic", "Cog Lash", "Chicote de engrenagens que reduz o ataque.", "FrontEnemy", 1.1, {
			E("AttackDown", 0.25, 20, 0.15),
		}),
		U(
			"eclipse_gearwright_ult",
			"Eclipse Gear Cascade",
			"Cascata de engrenagens sombrias que expõe a defesa de todos.",
			"AllEnemies",
			1.3,
			0,
			{ E("DefenseDown", 1, 30, 0.15) },
			true
		),
		nil
	),
	hero(
		"umbral_regulator",
		"Umbral Regulator",
		"Regulador Umbral",
		"Guardião da hora exata, silencia quem ousa desafiar seu compasso.",
		"Dark",
		"Legendary",
		"Tank",
		"umbral_regulator_awakened",
		B("umbral_regulator_basic", "Regulator Strike", "Golpe metronômico.", "FrontEnemy", 1.0, nil),
		U(
			"umbral_regulator_ult",
			"Eclipse Edict",
			"Édito do eclipse: silencia e enfraquece todos os inimigos.",
			"AllEnemies",
			1.0,
			0,
			{ E("Silence", 1, 20, 0), E("AttackDown", 1, 30, 0.2) },
			true
		),
		P(
			"umbral_regulator_passive",
			"Steady Beat",
			"Compasso firme: +20% de defesa e regeneração.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.2), E("Regen", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"void_chronarch",
		"Void Chronarch",
		"Cronarca do Vazio",
		"Regente de um segundo que nunca existiu: tudo que toca fica imóvel.",
		"Dark",
		"Secret",
		"DPS",
		nil,
		B("void_chronarch_basic", "Null Second", "Corte entre dois instantes.", "FrontEnemy", 1.25, nil),
		U(
			"void_chronarch_ult",
			"Stopped Time",
			"Congela o tempo: dano massivo e chance alta de atordoar todos.",
			"AllEnemies",
			2.6,
			0,
			{ E("Stun", 0.7, 12, 0) },
			true
		),
		P(
			"void_chronarch_passive",
			"Borrowed Moment",
			"Instante emprestado: +20% de ataque e +10% de velocidade.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.2), E("SpeedUp", 1, PERMANENT, 0.1) }
		)
	),
}

return CombatMath.BuildCatalog(heroes, function(def: HeroDef): string
	return def.Id
end)
