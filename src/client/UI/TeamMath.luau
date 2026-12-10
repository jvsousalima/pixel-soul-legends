--!strict
--[[
	TeamMath.luau — Poder e Team-Ups do time, só para EXIBIÇÃO (Agente 5).

	Espelha o que o TeamService do servidor calcula (mesmas fórmulas do CombatMath), usando o perfil que o
	StateController já tem. O servidor continua sendo a única fonte de verdade em combate: este número é a
	prévia do painel de Time/Forja/Modos.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local TeamUpCatalog = require("@game/ReplicatedStorage/Shared/Constants/TeamUpCatalog")
local QuestCatalog = require("@game/ReplicatedStorage/Shared/Constants/QuestCatalog")

local TeamMath = {}

function TeamMath.AwakeningOf(def: Types.HeroDef, awakened: boolean): Types.AwakeningDef?
	if awakened and def.AwakeningId ~= nil then
		return AwakeningCatalog.ById[def.AwakeningId]
	end
	return nil
end

-- Atributos de um herói do jogador (sem bônus de time).
function TeamMath.HeroStats(instance: Types.HeroInstance): Types.StatBlock?
	local def = HeroCatalog.ById[instance.HeroId]
	if def == nil then
		return nil
	end
	return CombatMath.HeroStatsAt(
		def,
		instance.Level,
		instance.Duplicates,
		TeamMath.AwakeningOf(def, instance.Awakened)
	)
end

function TeamMath.HeroPower(instance: Types.HeroInstance): number
	local stats = TeamMath.HeroStats(instance)
	return if stats ~= nil then CombatMath.PowerOfStats(stats) else 0
end

function TeamMath.PetPower(instance: Types.PetInstance): number
	local def = PetCatalog.ById[instance.PetId]
	if def == nil then
		return 0
	end
	return CombatMath.PowerOfStats(CombatMath.PetStatsAt(def, instance.Level, instance.IsShiny))
end

-- Bônus permanentes dos marcos de Index já resgatados (cada atributo limitado a MaxGlobalBonusPercent).
function TeamMath.IndexModifiers(index: Types.IndexData): ({ Types.StatModifier }, number)
	local totals: { [string]: number } = {}
	local order: { string } = {}
	local gold = 0
	for _, id in QuestCatalog.IndexMilestones.Order do
		if index.ClaimedMilestones[id] == true then
			local def = QuestCatalog.IndexMilestones.ById[id]
			for _, modifier in def.Modifiers do
				if totals[modifier.Stat] == nil then
					totals[modifier.Stat] = 0
					table.insert(order, modifier.Stat)
				end
				totals[modifier.Stat] += modifier.Percent
			end
			gold += def.GoldBonusPercent
		end
	end
	local cap = GameConstants.Index.MaxGlobalBonusPercent
	local result: { Types.StatModifier } = {}
	for _, stat in order do
		local percent = math.min(totals[stat], cap)
		if percent > 0 then
			table.insert(result, { Stat = stat :: Types.StatId, Percent = percent })
		end
	end
	return result, math.min(gold, cap)
end

export type TeamSummary = {
	Power: number,
	HeroCount: number,
	TeamUps: { Types.TeamUpDef },
}

function TeamMath.Summarize(profile: Types.ClientProfileView): TeamSummary
	local refs: { CombatMath.TeamUpHeroRef } = {}
	local heroes: { { Instance: Types.HeroInstance, Def: Types.HeroDef } } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		local uid = profile.Team.HeroUids[slot]
		if uid ~= nil and uid ~= "" then
			local instance = profile.Inventory.Heroes[uid]
			local def = if instance ~= nil then HeroCatalog.ById[instance.HeroId] else nil
			if instance ~= nil and def ~= nil then
				table.insert(heroes, { Instance = instance, Def = def })
				table.insert(refs, { HeroId = def.Id, Element = def.Element })
			end
		end
	end
	if #heroes == 0 then
		return { Power = 0, HeroCount = 0, TeamUps = {} }
	end

	local teamUps = CombatMath.ActiveTeamUps(refs, TeamUpCatalog)
	local modifiers = CombatMath.TeamUpModifiers(teamUps)
	local petInstance = if profile.Team.PetUid ~= "" then profile.Inventory.Pets[profile.Team.PetUid] else nil
	local petDef = if petInstance ~= nil then PetCatalog.ById[petInstance.PetId] else nil
	if petInstance ~= nil and petDef ~= nil then
		for _, modifier in CombatMath.PetModifiers(petDef, petInstance.IsShiny) do
			table.insert(modifiers, modifier)
		end
	end
	local indexModifiers = TeamMath.IndexModifiers(profile.Index)
	for _, modifier in indexModifiers do
		table.insert(modifiers, modifier)
	end

	local stats: { Types.StatBlock } = {}
	for _, entry in heroes do
		local awakening = TeamMath.AwakeningOf(entry.Def, entry.Instance.Awakened)
		local base = CombatMath.HeroStatsAt(entry.Def, entry.Instance.Level, entry.Instance.Duplicates, awakening)
		table.insert(stats, CombatMath.ApplyModifiers(base, modifiers))
	end
	local petStats: Types.StatBlock? = nil
	if petInstance ~= nil and petDef ~= nil then
		petStats = CombatMath.ApplyModifiers(
			CombatMath.PetStatsAt(petDef, petInstance.Level, petInstance.IsShiny),
			indexModifiers
		)
	end
	return {
		Power = CombatMath.TeamPower(stats, petStats),
		HeroCount = #heroes,
		TeamUps = teamUps,
	}
end

return TeamMath
