--!strict
--[[
	TeamUpCatalog.luau — Sinergias do time de 4 — Agente 3A.

	- Team-Up por elemento: RequiredElement + RequiredElementCount (heróis do elemento no time).
	- Team-Up por herói: RequiredHeroIds (todos presentes), sem elemento.
	Todos os ativos somam seus modificadores (aditivos entre si, ver CombatMath.ApplyModifiers).
]]

local Types = require("../Types")
local CombatMath = require("../Modules/CombatMath")

type TeamUpDef = Types.TeamUpDef
type Element = Types.Element
type StatModifier = Types.StatModifier

local function elementTeamUp(
	id: string,
	name: string,
	description: string,
	element: Element,
	modifiers: { StatModifier }
): TeamUpDef
	return {
		Id = id,
		Name = name,
		Description = description,
		RequiredHeroIds = {},
		RequiredElement = element,
		RequiredElementCount = 3,
		Modifiers = modifiers,
	}
end

local function heroTeamUp(
	id: string,
	name: string,
	description: string,
	heroIds: { string },
	modifiers: { StatModifier }
): TeamUpDef
	return {
		Id = id,
		Name = name,
		Description = description,
		RequiredHeroIds = heroIds,
		RequiredElement = nil,
		RequiredElementCount = 0,
		Modifiers = modifiers,
	}
end

local teamUps: { TeamUpDef } = {
	elementTeamUp(
		"teamup_solar_forge",
		"Fornalha Coletiva",
		"3 heróis da Forja Solar: +12% de ataque.",
		"Fire",
		{ { Stat = "Attack", Percent = 0.12 } }
	),
	elementTeamUp(
		"teamup_alchemic_tide",
		"Maré Cheia",
		"3 heróis da Maré Alquímica: +15% de vida.",
		"Water",
		{ { Stat = "MaxHp", Percent = 0.15 } }
	),
	elementTeamUp(
		"teamup_gear_garden",
		"Jardim Blindado",
		"3 heróis do Jardim de Engrenagens: +15% de defesa.",
		"Nature",
		{ { Stat = "Defense", Percent = 0.15 } }
	),
	elementTeamUp(
		"teamup_golden_observatory",
		"Alinhamento Áureo",
		"3 heróis do Observatório Áureo: +8% de chance crítica.",
		"Light",
		{ { Stat = "CritChance", Percent = 0.08 } }
	),
	elementTeamUp(
		"teamup_eclipse_clockwork",
		"Hora do Eclipse",
		"3 heróis da Relojoaria do Eclipse: +20% de dano crítico.",
		"Dark",
		{ { Stat = "CritDamage", Percent = 0.2 } }
	),
	heroTeamUp(
		"teamup_clockwork_duet",
		"Dueto de Engrenagens",
		"Rune Tinkerer + Chrono Weaver: +10% de velocidade e +8% de ataque.",
		{ "rune_tinkerer", "chrono_weaver" },
		{ { Stat = "Speed", Percent = 0.1 }, { Stat = "Attack", Percent = 0.08 } }
	),
	heroTeamUp(
		"teamup_dawn_and_dusk",
		"Aurora e Crepúsculo",
		"Astral Arbiter + Void Chronarch: +20% de ataque.",
		{ "astral_arbiter", "void_chronarch" },
		{ { Stat = "Attack", Percent = 0.2 } }
	),
	heroTeamUp(
		"teamup_unbreakable_hearth",
		"Lareira Inquebrável",
		"Forge Warden + Aurum Sentinel: +20% de defesa e +10% de vida.",
		{ "forge_warden", "aurum_sentinel" },
		{ { Stat = "Defense", Percent = 0.2 }, { Stat = "MaxHp", Percent = 0.1 } }
	),
	heroTeamUp(
		"teamup_alchemists_circle",
		"Círculo dos Alquimistas",
		"Tide Alchemist + Rune Tinkerer + Gear Sprout: +12% de vida e +6% de velocidade.",
		{ "tide_alchemist", "rune_tinkerer", "gear_sprout" },
		{ { Stat = "MaxHp", Percent = 0.12 }, { Stat = "Speed", Percent = 0.06 } }
	),
}

return CombatMath.BuildCatalog(teamUps, function(def: TeamUpDef): string
	return def.Id
end)
