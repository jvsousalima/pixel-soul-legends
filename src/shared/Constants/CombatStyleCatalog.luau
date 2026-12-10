--!strict
--[[
	CombatStyleCatalog.luau — Estilos de animação de ataque e de Ultimate (Agente 3, Fase 3.5).

	Apenas APRESENTAÇÃO: o servidor não depende de nada daqui. O palco do cliente consulta para escolher a
	coreografia (avanço corpo a corpo, projétil, golpe pesado, conjuração de suporte, chuva/pilares/etc.).

	Padrões:
	- Ataque básico por papel: Tank -> Heavy, Support -> Support, DPS -> Melee; exceções declaradas por Id
	  (RANGED_HEROES / HEAVY_HEROES).
	- Ultimate por SkillId (mapa de exceções) e, sem exceção, derivada do alvo da skill:
	  AllEnemies -> ElementRain, aliados (AllAllies/LowestHpAlly/Self) -> Dome, inimigo único -> MultiSlash.
	- Pets: Ranged (flutuam e disparam). Inimigos: Melee; chefes e brutamontes: Heavy.
]]

local Types = require("../Types")
local HeroCatalog = require("./HeroCatalog")

type AttackStyle = Types.AttackStyle
type UltimateStyle = Types.UltimateStyle
type SkillDef = Types.SkillDef
type Role = Types.Role

local ROLE_STYLE: { [string]: AttackStyle } = {
	Tank = "Heavy",
	Support = "Support",
	DPS = "Melee",
}

-- Exceções por herói (Id do HeroCatalog; a forma despertada usa o mesmo estilo do herói base).
local ATTACK_OVERRIDES: { [string]: AttackStyle } = {
	lumen_cadet = "Ranged", -- Volt Ronin: arcos de relâmpago à distância
	rune_tinkerer = "Ranged", -- Rune Shaman: dispara runas do amuleto
	saint_envoy = "Ranged", -- Saint Envoy: feixe dourado
	shade_tamer = "Heavy", -- Shade Tamer: a besta invocada desce o golpe pesado
}

-- Exceções por SkillId de Ultimate (inclui as Ultimates de Awakening).
local ULTIMATE_OVERRIDES: { [string]: UltimateStyle } = {
	cinder_apprentice_ult = "Pillars",
	solar_smith_ult = "Pillars",
	solar_smith_awakened_ult = "Pillars",
	phoenix_horologist_ult = "Pillars",
	phoenix_horologist_awakened_ult = "Pillars",
	thorn_automaton_ult = "Pillars",
	thorn_automaton_awakened_ult = "Pillars",
	umbral_regulator_ult = "Strike",
	umbral_regulator_awakened_ult = "Strike",
	void_chronarch_ult = "XBurst",
	shade_tamer_ult = "MultiSlash",
	shade_tamer_awakened_ult = "MultiSlash",
}

local ENEMY_HEAVY_PREFIXES: { string } = { "boss_", "brute_" }

local CombatStyleCatalog = {}

local function baseHeroId(heroId: string): string
	local suffix = "_awakened"
	if #heroId > #suffix and string.sub(heroId, -#suffix) == suffix then
		return string.sub(heroId, 1, #heroId - #suffix)
	end
	return heroId
end

-- Estilo do ataque básico de um herói. Id desconhecido cai em Melee.
function CombatStyleCatalog.GetAttackStyle(heroId: string): AttackStyle
	local baseId = baseHeroId(heroId)
	local override: AttackStyle? = ATTACK_OVERRIDES[baseId]
	if override ~= nil then
		return override
	end
	local def = HeroCatalog.ById[baseId]
	if def == nil then
		return "Melee"
	end
	local roleStyle: AttackStyle? = ROLE_STYLE[def.Role]
	return if roleStyle ~= nil then roleStyle else "Melee"
end

-- Coreografia da Ultimate. `def` é opcional: sem ela e sem exceção, o padrão é MultiSlash.
function CombatStyleCatalog.GetUltimateStyle(skillId: string, def: SkillDef?): UltimateStyle
	local override: UltimateStyle? = ULTIMATE_OVERRIDES[skillId]
	if override ~= nil then
		return override
	end
	if def == nil then
		return "MultiSlash"
	end
	local target = def.Target
	if target == "AllEnemies" then
		return "ElementRain"
	elseif target == "AllAllies" or target == "LowestHpAlly" or target == "Self" then
		return "Dome"
	end
	return "MultiSlash"
end

-- Pets flutuam e atacam à distância.
function CombatStyleCatalog.GetPetAttackStyle(_petId: string): AttackStyle
	return "Ranged"
end

-- Inimigos: Melee, exceto chefes e brutamontes (Heavy).
function CombatStyleCatalog.GetEnemyAttackStyle(enemyId: string): AttackStyle
	for _, prefix in ENEMY_HEAVY_PREFIXES do
		if string.sub(enemyId, 1, #prefix) == prefix then
			return "Heavy"
		end
	end
	return "Melee"
end

return table.freeze(CombatStyleCatalog)
