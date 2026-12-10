--!strict
--[[
	HeroCatalog.luau — 22 heróis 100% originais (tema Anime Shonen: clãs, dojos, espíritos e técnicas) — Agente 3A.

	Distribuição: 7 raridades, 5 elementos (4 heróis em Fogo/Água/Natureza e 5 em Luz/Trevas, uma facção cada) e 3 papéis.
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

-- Variante de uma habilidade com cura (num alvo hostil, a cura recai sobre o próprio usuário).
local function withHeal(skill: SkillDef, heal: number): SkillDef
	local copy = table.clone(skill)
	copy.HealMultiplier = heal
	return copy
end

local heroes: { HeroDef } = {
	-- ===== Clã da Brasa (Fogo) =====
	hero(
		"cinder_apprentice",
		"Blaze Snap",
		"Estalo Flamejante",
		"Jovem discípulo do Clã da Brasa que estala os dedos para acender faíscas e jura superar o mestre.",
		"Fire",
		"Common",
		"DPS",
		nil,
		B("cinder_apprentice_basic", "Ember Jab", "Golpe rápido que pode incendiar o alvo.", "FrontEnemy", 1.0, {
			E("Burn", 0.25, 15, 0.15),
		}),
		U(
			"cinder_apprentice_ult",
			"Flare Burst",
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
		"Magma Bulwark",
		"Muralha de Magma",
		"Guerreiro de armadura em brasa que protege o Clã da Brasa com punhos de magma.",
		"Fire",
		"Rare",
		"Tank",
		nil,
		B("forge_warden_basic", "Lava Slam", "Socos de lava que podem queimar o alvo.", "FrontEnemy", 1.0, {
			E("Burn", 0.2, 15, 0.12),
		}),
		U(
			"forge_warden_ult",
			"Magma Guard",
			"Barreira de magma endurecido para toda a equipe.",
			"AllAllies",
			0,
			0,
			{ E("DefenseUp", 1, 40, 0.25), E("Shield", 1, 40, 1.0) },
			false
		),
		P(
			"forge_warden_passive",
			"Scorched Hide",
			"Pele calcinada pelo treino: +15% de defesa.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.15) }
		)
	),
	hero(
		"solar_smith",
		"Sunfire Striker",
		"Golpe do Sol Nascente",
		"Lutador que canaliza o sol nascente nos punhos e golpeia como um cometa em chamas.",
		"Fire",
		"Legendary",
		"DPS",
		"solar_smith_awakened",
		B("solar_smith_basic", "Sun Fang Slash", "Garra solar que pode incendiar.", "FrontEnemy", 1.15, {
			E("Burn", 0.3, 15, 0.18),
		}),
		U(
			"solar_smith_ult",
			"Supernova Fist",
			"Soco que detona uma supernova, ferindo e queimando todos.",
			"AllEnemies",
			1.8,
			0,
			{ E("Burn", 1, 25, 0.25) },
			true
		),
		P(
			"solar_smith_passive",
			"Burning Resolve",
			"Determinação em chamas: +10% de ataque.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"phoenix_horologist",
		"Ashen Phoenix",
		"Fênix das Cinzas",
		"Mestre marcial que renasce das cinzas: cada golpe incendeia o ar e devolve vigor a quem o serve.",
		"Fire",
		"Mythic",
		"DPS",
		"phoenix_horologist_awakened",
		B("phoenix_horologist_basic", "Cinder Claw", "Garra de brasa que pode incendiar.", "FrontEnemy", 1.2, {
			E("Burn", 0.35, 15, 0.2),
		}),
		U(
			"phoenix_horologist_ult",
			"Rebirth Flame",
			"Chama da fênix que fere todos os inimigos e cura o próprio lutador.",
			"AllEnemies",
			2.2,
			0.6,
			{ E("Burn", 1, 25, 0.3) },
			true
		),
		P(
			"phoenix_horologist_passive",
			"Phoenix Heart",
			"Coração de fênix: +15% de ataque.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.15) }
		)
	),

	-- ===== Dojo da Maré Azul (Água) =====
	hero(
		"brine_guardian",
		"Torrent Guard",
		"Escudo da Torrente",
		"Guardião do Dojo da Maré Azul que segura a torrente com um escudo de coral.",
		"Water",
		"Common",
		"Tank",
		nil,
		B("brine_guardian_basic", "Wave Bash", "Pancada de escudo encharcado.", "FrontEnemy", 1.0, nil),
		U(
			"brine_guardian_ult",
			"Tidal Wall",
			"Muralha de água salgada protege toda a equipe.",
			"AllAllies",
			0,
			0,
			{ E("Shield", 1, 40, 1.5), E("DefenseUp", 1, 40, 0.2) },
			false
		),
		P(
			"brine_guardian_passive",
			"Tide Skin",
			"Pele curtida pelas marés: +10% de defesa.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"chrono_weaver",
		"Mist Sage",
		"Sábio da Névoa",
		"Sábio encapuzado de manto azul-marinho e dourado que tece a névoa com uma lâmina de prata.",
		"Water",
		"Rare",
		"Support",
		"chrono_weaver_awakened",
		B("chrono_weaver_basic", "Mist Thrust", "Estocada que enfraquece o ataque do alvo.", "FrontEnemy", 0.9, {
			E("AttackDown", 0.3, 20, 0.15),
		}),
		U(
			"chrono_weaver_ult",
			"Moonlit Seal",
			"Selo lunar que atordoa e enfraquece todos os inimigos.",
			"AllEnemies",
			0.8,
			0,
			{ E("Stun", 1, 10, 0), E("AttackDown", 1, 30, 0.2) },
			true
		),
		P(
			"chrono_weaver_passive",
			"Calm Insight",
			"Mente serena: +5% de velocidade para a equipe.",
			"AllAllies",
			{ E("SpeedUp", 1, PERMANENT, 0.05) }
		)
	),
	hero(
		"tide_alchemist",
		"Dew Priestess",
		"Sacerdotisa do Orvalho",
		"Sacerdotisa que reúne o orvalho das ondas em preces curativas para os companheiros.",
		"Water",
		"Epic",
		"Support",
		nil,
		B("tide_alchemist_basic", "Dewdrop Splash", "Respingo de orvalho cortante.", "FrontEnemy", 0.9, nil),
		U(
			"tide_alchemist_ult",
			"Healing Tide",
			"Onda sagrada que cura e regenera toda a equipe.",
			"AllAllies",
			0,
			1.2,
			{ E("Regen", 1, 40, 0.25) },
			false
		),
		P(
			"tide_alchemist_passive",
			"Clear Spring",
			"Nascente pura: regenera a sacerdotisa.",
			"Self",
			{ E("Regen", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"abyssal_distiller",
		"Maelstrom Monk",
		"Monge do Redemoinho",
		"Monge que domina redemoinhos do fundo do mar e os arremessa contra o inimigo.",
		"Water",
		"Legendary",
		"DPS",
		nil,
		B("abyssal_distiller_basic", "Whirl Palm", "Palmada pesada de água abissal.", "FrontEnemy", 1.15, nil),
		U(
			"abyssal_distiller_ult",
			"Maelstrom Fist",
			"Redemoinho que fere e pode congelar todos os inimigos.",
			"AllEnemies",
			1.6,
			0,
			{ E("Freeze", 0.5, 8, 0) },
			true
		),
		nil
	),

	-- ===== Irmandade da Floresta (Natureza) =====
	hero(
		"gear_sprout",
		"Sprout Scout",
		"Broto Explorador",
		"Jovem batedor da Irmandade da Floresta, curioso e cheio de energia.",
		"Nature",
		"Common",
		"Support",
		nil,
		B("gear_sprout_basic", "Sprout Pat", "Tapinha de folhas.", "FrontEnemy", 0.8, nil),
		U(
			"gear_sprout_ult",
			"Bloom Mend",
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
		"Rune Shaman",
		"Xamã das Runas",
		"Jovem xamã de cabelo cobre e colar de runas, sempre com um amuleto esmeralda na mão.",
		"Nature",
		"Epic",
		"Support",
		"rune_tinkerer_awakened",
		B("rune_tinkerer_basic", "Rune Tap", "Cajado de runas.", "FrontEnemy", 0.9, nil),
		U(
			"rune_tinkerer_ult",
			"Rune Overdrive",
			"Amuleto esmeralda desperta a equipe: ataque maior e regeneração.",
			"AllAllies",
			0,
			0.8,
			{ E("AttackUp", 1, 50, 0.3), E("Regen", 1, 50, 0.3) },
			false
		),
		P(
			"rune_tinkerer_passive",
			"Shaman's Tuning",
			"Canto ritual: +8% de velocidade e +5% de ataque para a equipe.",
			"AllAllies",
			{ E("SpeedUp", 1, PERMANENT, 0.08), E("AttackUp", 1, PERMANENT, 0.05) }
		)
	),
	hero(
		"thorn_automaton",
		"Bramble Guardian",
		"Guardião dos Espinhos",
		"Guardião de casca viva que faz brotar espinhos a cada golpe sofrido.",
		"Nature",
		"Epic",
		"Tank",
		"thorn_automaton_awakened",
		B("thorn_automaton_basic", "Thorn Slam", "Pancada espinhosa que pode envenenar.", "FrontEnemy", 1.0, {
			E("Poison", 0.25, 20, 0.04),
		}),
		U(
			"thorn_automaton_ult",
			"Bramble Storm",
			"Tempestade de espinhos que expõe a defesa de todos os inimigos.",
			"AllEnemies",
			0.9,
			0,
			{ E("DefenseDown", 1, 30, 0.2) },
			true
		),
		P(
			"thorn_automaton_passive",
			"Bark Skin",
			"Casca reforçada: +20% de defesa.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.2) }
		)
	),
	hero(
		"verdant_clockmaker",
		"World Tree Oracle",
		"Oráculo da Árvore-Mundo",
		"Oráculo que ouve a Árvore-Mundo e faz a floresta inteira pulsar de vida.",
		"Nature",
		"Mythic",
		"Support",
		nil,
		B("verdant_clockmaker_basic", "Vine Lash", "Videira chicoteante que pode envenenar.", "FrontEnemy", 1.0, {
			E("Poison", 0.3, 20, 0.04),
		}),
		U(
			"verdant_clockmaker_ult",
			"Everbloom Rite",
			"Rito de flores: cura, escudo, regeneração e ataque para toda a equipe.",
			"AllAllies",
			0,
			2.0,
			{ E("Regen", 1, 50, 0.35), E("AttackUp", 1, 50, 0.25), E("Shield", 1, 50, 1.0) },
			false
		),
		P(
			"verdant_clockmaker_passive",
			"Evergreen Chant",
			"Canto perene: regenera toda a equipe.",
			"AllAllies",
			{ E("Regen", 1, PERMANENT, 0.1) }
		)
	),

	-- ===== Ordem do Alvorecer (Luz) =====
	hero(
		"lumen_cadet",
		"Volt Ronin",
		"Andarilho do Relâmpago",
		"Ronin errante que corta a escuridão com uma lâmina carregada de relâmpago.",
		"Light",
		"Rare",
		"DPS",
		nil,
		B("lumen_cadet_basic", "Thunder Slash", "Corte relampejante.", "FrontEnemy", 1.0, nil),
		U("lumen_cadet_ult", "Storm Volley", "Salva de raios sobre todos os inimigos.", "AllEnemies", 1.2, 0, nil, true),
		nil
	),
	hero(
		"aurum_sentinel",
		"Aura Paladin",
		"Paladino da Aura",
		"Paladino da Ordem do Alvorecer, envolto numa aura dourada que nunca se apaga.",
		"Light",
		"Epic",
		"Tank",
		nil,
		B("aurum_sentinel_basic", "Radiant Strike", "Golpe de lança dourada.", "FrontEnemy", 1.0, nil),
		U(
			"aurum_sentinel_ult",
			"Aura Bastion",
			"Bastião de luz: escudo e cura para toda a equipe.",
			"AllAllies",
			0,
			0.5,
			{ E("Shield", 1, 40, 2.0) },
			false
		),
		P(
			"aurum_sentinel_passive",
			"Guardian Aura",
			"Aura protetora: +8% de defesa para a equipe.",
			"AllAllies",
			{ E("DefenseUp", 1, PERMANENT, 0.08) }
		)
	),
	hero(
		"star_cartographer",
		"Comet Mystic",
		"Mística do Cometa",
		"Mística que lê o rastro dos cometas e guia os aliados pelo caminho das estrelas.",
		"Light",
		"Legendary",
		"Support",
		"star_cartographer_awakened",
		B("star_cartographer_basic", "Star Mark", "Marca o alvo e reduz sua defesa.", "FrontEnemy", 0.9, {
			E("DefenseDown", 0.3, 20, 0.15),
		}),
		U(
			"star_cartographer_ult",
			"Comet Guide",
			"Cometa guia: cura e fortalece o ataque de toda a equipe.",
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
		"Radiant Sovereign",
		"Soberano Radiante",
		"Soberano celestial de armadura marfim e obsidiana, coroado por um halo dourado estilhaçado.",
		"Light",
		"Divine",
		"DPS",
		"astral_arbiter_awakened",
		B("astral_arbiter_basic", "Radiant Arc", "Arco de lança estelar.", "FrontEnemy", 1.3, nil),
		U(
			"astral_arbiter_ult",
			"Heaven's Verdict",
			"Chuva de estrelas que fere e expõe todos os inimigos.",
			"AllEnemies",
			3.2,
			0,
			{ E("DefenseDown", 1, 40, 0.3) },
			true
		),
		P(
			"astral_arbiter_passive",
			"Radiant Crown",
			"Brilho soberano: +10% de ataque para a equipe.",
			"AllAllies",
			{ E("AttackUp", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"saint_envoy",
		"Saint Envoy",
		"Enviado Sagrado",
		"Peregrino de túnica branca e dourada que viaja pelas linhas do amanhecer e entrega bênçãos num feixe de luz.",
		"Light",
		"Secret",
		"Support",
		"saint_envoy_awakened",
		withHeal(
			B(
				"saint_envoy_basic",
				"Golden Beam",
				"Feixe dourado que fere levemente o alvo e restaura um pouco do vigor do Enviado.",
				"FrontEnemy",
				0.9,
				nil
			),
			0.2
		),
		U(
			"saint_envoy_ult",
			"Blessed Express",
			"O Expresso Bendito cruza o campo: cura forte, escudo, defesa e regeneração para toda a equipe.",
			"AllAllies",
			0,
			2.2,
			{ E("Shield", 1, 50, 1.2), E("DefenseUp", 1, 50, 0.25), E("Regen", 1, 50, 0.3) },
			false
		),
		P(
			"saint_envoy_passive",
			"Pilgrim's Blessing",
			"Bênção do peregrino: regenera toda a equipe.",
			"AllAllies",
			{ E("Regen", 1, PERMANENT, 0.06) }
		)
	),

	-- ===== Seita do Eclipse (Trevas) =====
	hero(
		"dusk_pendulum",
		"Shadow Fang",
		"Presa da Sombra",
		"Assassino da Seita do Eclipse que ataca em arcos rápidos como uma presa na escuridão.",
		"Dark",
		"Rare",
		"DPS",
		nil,
		B("dusk_pendulum_basic", "Fang Cut", "Corte de presa.", "FrontEnemy", 1.05, nil),
		U("dusk_pendulum_ult", "Fatal Fang", "Golpe fatal no inimigo mais ferido.", "LowestHpEnemy", 3.0, 0, nil, true),
		nil
	),
	hero(
		"eclipse_gearwright",
		"Eclipse Duelist",
		"Duelista do Eclipse",
		"Duelista que manipula correntes de sombra que giram contra a luz.",
		"Dark",
		"Epic",
		"DPS",
		nil,
		B("eclipse_gearwright_basic", "Shadow Lash", "Chicote de sombra que reduz o ataque.", "FrontEnemy", 1.1, {
			E("AttackDown", 0.25, 20, 0.15),
		}),
		U(
			"eclipse_gearwright_ult",
			"Eclipse Barrage",
			"Rajada de sombras que expõe a defesa de todos.",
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
		"Night Bastion",
		"Bastião da Noite",
		"Guardião da noite eterna, silencia quem ousa desafiar sua vontade.",
		"Dark",
		"Legendary",
		"Tank",
		"umbral_regulator_awakened",
		B("umbral_regulator_basic", "Dark Strike", "Golpe sombrio.", "FrontEnemy", 1.0, nil),
		U(
			"umbral_regulator_ult",
			"Night Decree",
			"Decreto da noite: silencia e enfraquece todos os inimigos.",
			"AllEnemies",
			1.0,
			0,
			{ E("Silence", 1, 20, 0), E("AttackDown", 1, 30, 0.2) },
			true
		),
		P(
			"umbral_regulator_passive",
			"Steady Guard",
			"Guarda firme: +20% de defesa e regeneração.",
			"Self",
			{ E("DefenseUp", 1, PERMANENT, 0.2), E("Regen", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"void_chronarch",
		"Abyss Blade",
		"Lâmina do Abismo",
		"Espadachim do abismo cuja lâmina carmesim paralisa tudo que toca.",
		"Dark",
		"Secret",
		"DPS",
		nil,
		B("void_chronarch_basic", "Void Slash", "Corte vindo do vazio.", "FrontEnemy", 1.25, nil),
		U(
			"void_chronarch_ult",
			"Crimson Eclipse",
			"Eclipse carmesim: dano massivo e chance alta de atordoar todos.",
			"AllEnemies",
			2.6,
			0,
			{ E("Stun", 0.7, 12, 0) },
			true
		),
		P(
			"void_chronarch_passive",
			"Abyssal Thirst",
			"Sede do abismo: +20% de ataque e +10% de velocidade.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.2), E("SpeedUp", 1, PERMANENT, 0.1) }
		)
	),
	hero(
		"shade_tamer",
		"Shade Tamer",
		"Domador das Sombras",
		"Domador solitário da Seita do Eclipse que invoca a Besta de Oito Lâminas: um espírito de sombra que ataca no lugar dele.",
		"Dark",
		"Secret",
		"DPS",
		"shade_tamer_awakened",
		B("shade_tamer_basic", "Beast Rend", "A besta de sombra rasga o alvo e abre a sua defesa.", "FrontEnemy", 1.3, {
			E("DefenseDown", 0.3, 20, 0.1),
		}),
		U(
			"shade_tamer_ult",
			"Adaptive Eight-Edge",
			"A besta se adapta e golpeia todos com oito lâminas; a equipe ganha ataque e defesa.",
			"AllEnemies",
			2.8,
			0,
			{ E("AttackUp", 1, 40, 0.25), E("DefenseUp", 1, 40, 0.2) },
			true
		),
		P(
			"shade_tamer_passive",
			"Beast Pact",
			"Pacto com a besta: +15% de ataque e +10% de defesa.",
			"Self",
			{ E("AttackUp", 1, PERMANENT, 0.15), E("DefenseUp", 1, PERMANENT, 0.1) }
		)
	),
}

return CombatMath.BuildCatalog(heroes, function(def: HeroDef): string
	return def.Id
end)
