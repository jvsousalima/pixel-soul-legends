--!strict
--[[
	TeamService.luau — Time 4+1, Team-Ups, Power Rating e montagem dos combatentes (Agente 3A).

	- SetTeam (UsePlayerLock = true): valida Uids no inventário do próprio jogador, grava profile.Team,
	  empurra a seção "Team", dispara GameEvents.TeamChanged e recalcula a taxa offline.
	- BuildCombatants: stats finais (CombatMath + Team-Ups + Pet + bônus do Index) para o ModeManager.
	- Onboarding: no primeiro login concede GameConstants.Onboarding.StarterHeroIds (Soulbound) e já os equipa.
	- Gear/Crest ([ETAPA 2]): BaseModifiers x Reforge + rolls dos 4 Gears e as passivas do Crest equipados somam
	  (aditivo) aos modificadores do herói; as passivas de Gear viajam em CombatantSetup.GearEffects.
	- Taxa offline [BASE: calibrar no playtest]: recompensa repetível do último estágio vencido (mín. 1_1) x
	  OfflineEfficiency x clamp(Power/RecommendedPower, 0.25, 1) / ASSUMED_BATTLE_SECONDS.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local TeamUpCatalog = require("@game/ReplicatedStorage/Shared/Constants/TeamUpCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local StageCatalog = require("@game/ReplicatedStorage/Shared/Constants/StageCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi

-- Dependência explícita permitida (Agente 3B).
type IndexApi = {
	GetBonuses: (profile: Types.ProfileData) -> ({ Types.StatModifier }, number),
}
local IndexService = require("./IndexService") :: IndexApi

type CombatantSetup = CombatMath.CombatantSetup

export type BuiltTeam = {
	-- Heróis (Slot 1..4) e pet (Slot 5, se houver), prontos para CombatEngine.CreateBattle.
	Allies: { CombatantSetup },
	HeroCount: number,
	TeamUps: { Types.TeamUpDef },
	Power: number,
	-- Bônus de ouro do Index (fração) para o ModeManager aplicar na recompensa.
	GoldBonus: number,
}

-- [BASE: calibrar no playtest] Parâmetros da taxa offline.
local OFFLINE_EFFICIENCY = 0.5
-- [Fase 4] XP offline a 10% do ativo (ouro segue em OFFLINE_EFFICIENCY).
local OFFLINE_XP_EFFICIENCY = 0.10
local ASSUMED_BATTLE_SECONDS = 45
local MIN_POWER_RATIO = 0.25

local TeamService = {}

local function clamp(value: number, min: number, max: number): number
	if value < min then
		return min
	end
	if value > max then
		return max
	end
	return value
end

-- Gears (um por slot, validados contra dono e slot) e rolls do Crest equipados num herói.
local function equipmentOf(
	profile: Types.ProfileData,
	hero: Types.HeroInstance
): ({ CombatMath.EquippedGear }, { Types.CrestRoll }?)
	local gears: { CombatMath.EquippedGear } = {}
	for _, slot: Types.GearSlot in GearCatalog.Slots do
		local uid = hero.GearUids[slot]
		local instance = if uid ~= nil then profile.Inventory.Gear[uid] else nil
		local def = if instance ~= nil then GearCatalog.ById[instance.GearId] else nil
		if instance ~= nil and def ~= nil and def.Slot == slot and instance.EquippedTo == hero.Uid then
			table.insert(gears, { Def = def, ReforgeLevel = instance.ReforgeLevel, Rolls = instance.Rolls })
		end
	end
	local crestRolls: { Types.CrestRoll }? = nil
	local crestUid = hero.CrestUid
	if crestUid ~= nil then
		local crest = profile.Inventory.Crests[crestUid]
		if crest ~= nil and CrestCatalog.ById[crest.CrestId] ~= nil and crest.EquippedTo == hero.Uid then
			crestRolls = crest.Rolls
		end
	end
	return gears, crestRolls
end

-- Monta o time de um perfil. nil se não houver nenhum herói válido.
local function buildTeam(profile: Types.ProfileData): BuiltTeam?
	type Entry = {
		Slot: number,
		Instance: Types.HeroInstance,
		Def: Types.HeroDef,
		Awakening: Types.AwakeningDef?,
	}
	local entries: { Entry } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		local uid = profile.Team.HeroUids[slot]
		if uid ~= nil and uid ~= "" then
			local instance = profile.Inventory.Heroes[uid]
			local def = if instance ~= nil then HeroCatalog.ById[instance.HeroId] else nil
			if instance ~= nil and def ~= nil then
				local awakening: Types.AwakeningDef? = nil
				if instance.Awakened and def.AwakeningId ~= nil then
					awakening = AwakeningCatalog.ById[def.AwakeningId]
				end
				table.insert(entries, { Slot = slot, Instance = instance, Def = def, Awakening = awakening })
			end
		end
	end
	if #entries == 0 then
		return nil
	end

	-- Team-Ups.
	local refs: { CombatMath.TeamUpHeroRef } = {}
	for _, entry in entries do
		table.insert(refs, { HeroId = entry.Def.Id, Element = entry.Def.Element })
	end
	local teamUps = CombatMath.ActiveTeamUps(refs, TeamUpCatalog)
	local modifiers = CombatMath.TeamUpModifiers(teamUps)

	-- Pet.
	local petInstance: Types.PetInstance? = nil
	local petDef: Types.PetDef? = nil
	local petUid = profile.Team.PetUid
	if petUid ~= "" then
		petInstance = profile.Inventory.Pets[petUid]
		if petInstance ~= nil then
			petDef = PetCatalog.ById[petInstance.PetId]
		end
	end
	if petInstance ~= nil and petDef ~= nil then
		for _, modifier in CombatMath.PetModifiers(petDef, petInstance.IsShiny) do
			table.insert(modifiers, modifier)
		end
	end

	-- Index (bônus permanentes de conta).
	local indexModifiers, goldBonus = IndexService.GetBonuses(profile)
	for _, modifier in indexModifiers do
		table.insert(modifiers, modifier)
	end

	local allies: { CombatantSetup } = {}
	local heroStats: { Types.StatBlock } = {}
	for _, entry in entries do
		local base = CombatMath.HeroStatsAt(entry.Def, entry.Instance.Level, entry.Instance.Duplicates, entry.Awakening)
		local gears, crestRolls = equipmentOf(profile, entry.Instance)
		local heroModifiers = modifiers
		local gearEffects: { CombatMath.GearEffectResolved }? = nil
		if #gears > 0 or crestRolls ~= nil then
			heroModifiers = table.clone(modifiers)
			for _, modifier in CombatMath.EquipmentModifiers(gears, crestRolls, CrestCatalog.PassiveStat) do
				table.insert(heroModifiers, modifier)
			end
			local effects = CombatMath.EquipmentEffects(gears)
			if #effects > 0 then
				gearEffects = effects
			end
		end
		local final = CombatMath.ApplyModifiers(base, heroModifiers)
		table.insert(heroStats, final)
		local ultimate = entry.Def.Ultimate
		if entry.Awakening ~= nil and entry.Awakening.Ultimate ~= nil then
			ultimate = entry.Awakening.Ultimate
		end
		table.insert(allies, {
			Slot = entry.Slot,
			Kind = "Hero",
			DefId = entry.Def.Id,
			Element = entry.Def.Element,
			Rarity = entry.Def.Rarity,
			Role = entry.Def.Role,
			IsBoss = false,
			IsAwakened = entry.Awakening ~= nil,
			IsShiny = false,
			Level = entry.Instance.Level,
			Stats = final,
			Basic = entry.Def.Basic,
			Ultimate = ultimate,
			Passive = entry.Def.Passive,
			Telegraph = nil,
			GearEffects = gearEffects,
		})
	end

	local petStats: Types.StatBlock? = nil
	if petInstance ~= nil and petDef ~= nil then
		local stats = CombatMath.ApplyModifiers(
			CombatMath.PetStatsAt(petDef, petInstance.Level, petInstance.IsShiny),
			indexModifiers
		)
		petStats = stats
		table.insert(allies, {
			Slot = GameConstants.Team.PetSlotIndex,
			Kind = "Pet",
			DefId = petDef.Id,
			Element = petDef.Element,
			Rarity = petDef.Rarity,
			Role = "Support",
			IsBoss = false,
			IsAwakened = false,
			IsShiny = petInstance.IsShiny,
			Level = petInstance.Level,
			Stats = stats,
			Basic = petDef.Skill,
			Ultimate = nil,
			Passive = nil,
			Telegraph = nil,
		})
	end

	return {
		Allies = allies,
		HeroCount = #entries,
		TeamUps = teamUps,
		Power = CombatMath.TeamPower(heroStats, petStats),
		GoldBonus = goldBonus,
	}
end

-- Taxa offline (ouro/s, XP/s) a partir do Power do time e do último estágio vencido.
local function computeOfflineRates(profile: Types.ProfileData): (number, number)
	local team = buildTeam(profile)
	if team == nil then
		return 0, 0
	end
	local index = math.max(1, profile.Account.HighestStageCleared)
	local chapter, stage = CombatMath.StageFromIndex(index)
	local stageDef = StageCatalog.ById[string.format("story_%d_%d", chapter, stage)]
	if stageDef == nil then
		return 0, 0
	end
	local ratio = clamp(team.Power / math.max(1, stageDef.RecommendedPower), MIN_POWER_RATIO, 1)
	local factor = OFFLINE_EFFICIENCY * ratio / ASSUMED_BATTLE_SECONDS
	local gold = (stageDef.RepeatReward.Gold or 0) * (1 + team.GoldBonus)
	local xp = stageDef.RepeatReward.AccountXp or 0
	return gold * factor, xp * factor * (OFFLINE_XP_EFFICIENCY / OFFLINE_EFFICIENCY)
end

local function refreshOfflineRate(player: Player, profile: Types.ProfileData)
	local goldPerSecond, xpPerSecond = computeOfflineRates(profile)
	EconomyService.SetOfflineRate(player, goldPerSecond, xpPerSecond)
end

-- Time inicial, uma única vez por conta. NextUid nunca volta a 1 depois que a primeira unidade/item é
-- criado, então vender os heróis ou reentrar não repete a concessão. Sem yield (ProfileLoaded dispara
-- antes de qualquer request do jogador ser aceita), logo é atômico mesmo fora do mutex.
local function grantStarterTeam(player: Player, profile: Types.ProfileData)
	if profile.Inventory.NextUid ~= 1 then
		return
	end
	local result = EconomyService.Grant(player, { HeroIds = GameConstants.Onboarding.StarterHeroIds }, {
		Source = "StarterPack",
		Reason = "Equipe inicial",
		ForceSoulbound = true,
		ShowPopup = true,
	})
	local slot = 0
	for _, uid in result.HeroUids do
		slot += 1
		profile.Team.HeroUids[slot] = uid
	end
	DataService.PushSection(player, "Team")
	GameEvents.TeamChanged:Fire(player)
	refreshOfflineRate(player, profile)
end

local function handleSetTeam(player: Player, request: NetworkSchema.SetTeamRequest): Types.Response<Types.TeamData>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	for _, uid in request.HeroUids do
		if uid ~= "" then
			local instance = profile.Inventory.Heroes[uid]
			if instance == nil or HeroCatalog.ById[instance.HeroId] == nil then
				AntiAbuseService.RecordInvalidState(player, "SetTeam:UnknownHero")
				return NetworkSchema.Fail("NotFound", "herói não encontrado no inventário")
			end
		end
	end
	if request.PetUid ~= "" then
		local pet = profile.Inventory.Pets[request.PetUid]
		if pet == nil or PetCatalog.ById[pet.PetId] == nil then
			AntiAbuseService.RecordInvalidState(player, "SetTeam:UnknownPet")
			return NetworkSchema.Fail("NotFound", "pet não encontrado no inventário")
		end
	end

	local heroUids: { string } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		heroUids[slot] = request.HeroUids[slot] or ""
	end
	-- Só uma troca real conta como ação manual para o Trust (reenviar o mesmo time não abre a janela).
	local changed = profile.Team.PetUid ~= request.PetUid
	for slot = 1, GameConstants.Team.HeroSlots do
		if profile.Team.HeroUids[slot] ~= heroUids[slot] then
			changed = true
		end
	end
	profile.Team.HeroUids = heroUids
	profile.Team.PetUid = request.PetUid

	if changed then
		AntiAbuseService.RecordVerifiedAction(player, "SetTeam")
	end
	DataService.PushSection(player, "Team")
	GameEvents.TeamChanged:Fire(player)
	refreshOfflineRate(player, profile)

	local reply: Types.TeamData = { HeroUids = table.clone(heroUids), PetUid = request.PetUid }
	return NetworkSchema.Ok(reply)
end

-- =====================================================================
-- API pública
-- =====================================================================

function TeamService.GetTeamPower(player: Player): number
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return 0
	end
	local team = buildTeam(profile)
	return if team ~= nil then team.Power else 0
end

function TeamService.HasValidTeam(player: Player): boolean
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return false
	end
	return buildTeam(profile) ~= nil
end

-- Time montado para o combate; nil se o jogador não tem nenhum herói válido equipado.
function TeamService.BuildCombatants(player: Player): BuiltTeam?
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return nil
	end
	return buildTeam(profile)
end

function TeamService.Init() end

function TeamService.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.SetTeam, { UsePlayerLock = true }, handleSetTeam)

	GameEvents.ProfileLoaded:Connect(grantStarterTeam)
	GameEvents.ProfileReleasing:Connect(function(player: Player, profile: Types.ProfileData)
		refreshOfflineRate(player, profile)
	end)
	local function refreshFor(player: Player)
		local profile = DataService.GetProfile(player)
		if profile ~= nil then
			refreshOfflineRate(player, profile)
		end
	end
	GameEvents.HeroLeveled:Connect(refreshFor)
	GameEvents.HeroAwakened:Connect(refreshFor)
	GameEvents.BattleEnded:Connect(refreshFor)
end

local api: ServiceTypes.TeamServiceApi = TeamService
assert(api ~= nil, "TeamService não cumpre TeamServiceApi")

return TeamService
