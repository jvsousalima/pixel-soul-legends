--!strict
--[[
	UnitInfo.luau — Texto descritivo de heróis e pets (Agente 5).

	Só leitura: monta as linhas de atributos e habilidades usadas nos modais de detalhe (Time e Forja).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local PixelComponents = require("./PixelComponents")
local Format = require("./Format")
local Lookup = require("./Lookup")
local TeamMath = require("./TeamMath")
local Theme = require("./Theme")

export type Line = {
	Text: string,
	Kind: PixelComponents.LabelKind,
	Color: Color3?,
}

local UnitInfo = {}

local function statLine(stats: Types.StatBlock): string
	return `ATQ {Format.Number(stats.Attack)}  DEF {Format.Number(stats.Defense)}  VIDA {Format.Number(stats.MaxHp)}`
		.. `  VEL {Format.Number(stats.Speed)}  CRIT {Format.Percent(stats.CritChance, 0)}`
end

local function skillLine(label: string, skill: Types.SkillDef): Line
	local suffix = if skill.CanInterrupt then " (interrompe chefes)" else ""
	return { Text = `{label}: {skill.Name}{suffix}. {skill.Description}`, Kind = "Muted" }
end

-- showAwakened: pré-visualiza a forma despertada (ou a base) independente do estado atual do herói.
function UnitInfo.Hero(instance: Types.HeroInstance, showAwakened: boolean?): { Line }
	if showAwakened ~= nil and showAwakened ~= instance.Awakened then
		local copy: Types.HeroInstance = table.clone(instance)
		copy.Awakened = showAwakened
		return UnitInfo.Hero(copy, nil)
	end
	local def = HeroCatalog.ById[instance.HeroId]
	if def == nil then
		return {}
	end
	local lines: { Line } = {}
	table.insert(lines, {
		Text = `{Lookup.RarityName(def.Rarity)} - {Lookup.ElementName(def.Element)} - {Lookup.RoleName(def.Role)}`,
		Kind = "Body",
		Color = Lookup.RarityColor(def.Rarity),
	})
	table.insert(lines, {
		Text = `Nível {instance.Level}/{CombatMath.MaxHeroLevel(instance.Awakened)}` .. (if instance.Awakened
			then " - Despertado"
			else "") .. (if instance.Duplicates > 0 then ` - Duplicatas {instance.Duplicates}` else ""),
		Kind = "Number",
	})
	local stats = TeamMath.HeroStats(instance)
	if stats ~= nil then
		table.insert(lines, { Text = statLine(stats), Kind = "Body" })
	end
	table.insert(lines, { Text = def.Description, Kind = "Muted" })
	table.insert(lines, skillLine("Básico", def.Basic))
	local ultimate = TeamMath.AwakeningOf(def, instance.Awakened)
	table.insert(
		lines,
		skillLine("Ultimate", if ultimate ~= nil and ultimate.Ultimate ~= nil then ultimate.Ultimate else def.Ultimate)
	)
	if def.Passive ~= nil then
		table.insert(lines, skillLine("Passiva", def.Passive))
	end
	if instance.IsSoulbound then
		table.insert(lines, { Text = "Vinculado: não pode ser negociado.", Kind = "Muted", Color = Theme.Color.Brass })
	end
	return lines
end

function UnitInfo.Pet(instance: Types.PetInstance): { Line }
	local def = PetCatalog.ById[instance.PetId]
	if def == nil then
		return {}
	end
	local lines: { Line } = {}
	table.insert(lines, {
		Text = `{Lookup.RarityName(def.Rarity)} - {Lookup.ElementName(def.Element)}{if instance.IsShiny
			then " - Shiny"
			else ""}`,
		Kind = "Body",
		Color = Lookup.RarityColor(def.Rarity),
	})
	table.insert(lines, { Text = `Nível {instance.Level}`, Kind = "Number" })
	table.insert(
		lines,
		{ Text = statLine(CombatMath.PetStatsAt(def, instance.Level, instance.IsShiny)), Kind = "Body" }
	)
	table.insert(lines, { Text = def.Description, Kind = "Muted" })
	table.insert(lines, skillLine("Habilidade", def.Skill))
	return lines
end

-- Só descrição e habilidades (o inspetor mostra raridade, nível e atributos em componentes próprios).
function UnitInfo.HeroSkills(instance: Types.HeroInstance, showAwakened: boolean): { Line }
	local def = HeroCatalog.ById[instance.HeroId]
	if def == nil then
		return {}
	end
	local lines: { Line } = {}
	table.insert(lines, { Text = def.Description, Kind = "Muted" })
	table.insert(lines, skillLine("Básico", def.Basic))
	local awakening = TeamMath.AwakeningOf(def, showAwakened)
	table.insert(
		lines,
		skillLine(
			"Ultimate",
			if awakening ~= nil and awakening.Ultimate ~= nil then awakening.Ultimate else def.Ultimate
		)
	)
	if def.Passive ~= nil then
		table.insert(lines, skillLine("Passiva", def.Passive))
	end
	return lines
end

function UnitInfo.PetSkills(instance: Types.PetInstance): { Line }
	local def = PetCatalog.ById[instance.PetId]
	if def == nil then
		return {}
	end
	return {
		{ Text = def.Description, Kind = "Muted" },
		skillLine("Habilidade", def.Skill),
	}
end

-- Cria os rótulos de `lines` dentro de `parent` (que deve ter um UIListLayout).
function UnitInfo.Render(parent: Instance, lines: { Line }, firstOrder: number?)
	local order = firstOrder or 1
	for _, line in lines do
		PixelComponents.Label(parent, line.Text, line.Kind, {
			Wrap = true,
			Color = line.Color,
			LayoutOrder = order,
			TextSize = Theme.TextSize.Small,
		})
		order += 1
	end
end

return UnitInfo
