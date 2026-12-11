--!strict
--[[
	MarketItems.luau — Regras comuns de item negociável para TradeService e AuctionHouseService (Agente 2, Wave 4B).

	Sem estado. Resolve instâncias do perfil, decide se um item pode sair do jogador (Soulbound, PaidOrigin restrito,
	ResaleLock, equipado, Locked, time ativo, em batalha), monta TradeItemView, calcula valor-base aproximado e
	capacidade de inventário do receptor.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local DataService = require("../Core/DataService")
local ServiceTypes = require("../ServiceTypes")
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi
local ComplianceService = require("../Core/ComplianceService") :: ServiceTypes.ComplianceServiceApi
local CombatEngine = require("./CombatEngine")

local MarketItems = {}

export type AnyItem = Types.HeroInstance | Types.PetInstance | Types.GearInstance | Types.CrestInstance

local KINDS: { [string]: boolean } = { Hero = true, Pet = true, Gear = true, Crest = true }

function MarketItems.IsKind(kind: unknown): boolean
	return type(kind) == "string" and KINDS[kind :: string] == true
end

local function bagOf(profile: Types.ProfileData, kind: Types.TradeItemKind): { [string]: any }
	if kind == "Hero" then
		return profile.Inventory.Heroes :: any
	elseif kind == "Pet" then
		return profile.Inventory.Pets :: any
	elseif kind == "Gear" then
		return profile.Inventory.Gear :: any
	end
	return profile.Inventory.Crests :: any
end

function MarketItems.Find(profile: Types.ProfileData, ref: Types.ItemRef): any?
	return bagOf(profile, ref.Kind)[ref.Uid]
end

function MarketItems.Count(profile: Types.ProfileData, kind: Types.TradeItemKind): number
	local count = 0
	for _ in bagOf(profile, kind) do
		count += 1
	end
	return count
end

function MarketItems.Capacity(player: Player, kind: Types.TradeItemKind): number
	if kind == "Hero" then
		return MonetizationService.GetHeroCapacity(player)
	elseif kind == "Pet" then
		return MonetizationService.GetPetCapacity(player)
	end
	local base = if kind == "Gear"
		then GameConstants.Inventory.BaseGearCapacity
		else GameConstants.Inventory.BaseCrestCapacity
	if MonetizationService.OwnsGamepass(player, "BiggerBag") then
		return base + GameConstants.Inventory.BiggerBagBonus
	end
	return base
end

-- DefId, nome e raridade; nil se o catálogo não conhece a definição.
export type Described = { DefId: string, Name: string, Rarity: Types.Rarity }

function MarketItems.Describe(kind: Types.TradeItemKind, item: any): Described?
	if kind == "Hero" then
		local def = HeroCatalog.ById[item.HeroId]
		if def ~= nil then
			return { DefId = item.HeroId, Name = def.Name, Rarity = def.Rarity }
		end
	elseif kind == "Pet" then
		local def = PetCatalog.ById[item.PetId]
		if def ~= nil then
			return { DefId = item.PetId, Name = def.Name, Rarity = def.Rarity }
		end
	elseif kind == "Gear" then
		local def = GearCatalog.ById[item.GearId]
		if def ~= nil then
			return { DefId = item.GearId, Name = def.Name, Rarity = def.Rarity }
		end
	else
		local def = CrestCatalog.ById[item.CrestId]
		if def ~= nil then
			return { DefId = item.CrestId, Name = def.Name, Rarity = def.Rarity }
		end
	end
	return nil
end

-- Motivo curto de bloqueio ("" = negociável agora). `requireLock` é dispensável: o chamador já está no lock.
function MarketItems.BlockReason(
	player: Player,
	profile: Types.ProfileData,
	kind: Types.TradeItemKind,
	item: any
): string
	if MarketItems.Describe(kind, item) == nil then
		return "item desconhecido"
	end
	if item.IsSoulbound == true then
		return "vinculado (Soulbound)"
	end
	if item.IsPaidOrigin == true and not ComplianceService.CanTradePaidItems(player) then
		return "origem paga restrita na sua região"
	end
	if (item.ResaleLockUntil or 0) > os.time() then
		return "bloqueado para revenda"
	end
	if item.Locked == true then
		return "item travado"
	end
	local team = profile.Team
	if kind == "Hero" then
		if table.find(team.HeroUids, item.Uid) ~= nil then
			return "herói no time ativo"
		end
		if item.CrestUid ~= nil and item.CrestUid ~= "" then
			return "desequipe o Crest primeiro"
		end
		for _, gearUid in item.GearUids do
			if gearUid ~= "" then
				return "desequipe o Gear primeiro"
			end
		end
	elseif kind == "Pet" then
		if team.PetUid == item.Uid then
			return "pet no time ativo"
		end
	else
		if item.EquippedTo ~= nil then
			return "item equipado"
		end
	end
	if CombatEngine.GetBattleId(player) ~= nil then
		return "em batalha"
	end
	return ""
end

function MarketItems.View(
	player: Player?,
	profile: Types.ProfileData?,
	kind: Types.TradeItemKind,
	item: any
): Types.TradeItemView
	local described = MarketItems.Describe(kind, item)
	local defId = if described ~= nil then described.DefId else ""
	local name = if described ~= nil then described.Name else "?"
	local rarity: Types.Rarity = if described ~= nil then described.Rarity else "Common"
	local reason = ""
	if player ~= nil and profile ~= nil then
		reason = MarketItems.BlockReason(player, profile, kind, item)
	end
	local level = 0
	if kind == "Hero" or kind == "Pet" then
		level = item.Level
	elseif kind == "Gear" then
		level = item.ReforgeLevel
	end
	return {
		Kind = kind,
		Uid = item.Uid,
		DefId = defId,
		Name = name,
		Rarity = rarity,
		Level = level,
		Awakened = kind == "Hero" and item.Awakened == true,
		IsShiny = kind == "Pet" and item.IsShiny == true,
		IsSoulbound = item.IsSoulbound == true,
		IsPaidOrigin = item.IsPaidOrigin == true,
		ResaleLockUntil = item.ResaleLockUntil or 0,
		Tradable = reason == "",
		BlockedReason = reason,
	}
end

-- Valor aproximado (tabela base por raridade) usado só para o alerta de disparidade.
function MarketItems.BaseValue(kind: Types.TradeItemKind, item: any): number
	local described = MarketItems.Describe(kind, item)
	if described == nil then
		return 0
	end
	return GameConstants.Auction.BasePriceByRarity[described.Rarity] or 0
end

-- Impressão digital do que o outro lado vê/valoriza (anti bait-and-switch entre ofertar e executar).
function MarketItems.Fingerprint(kind: Types.TradeItemKind, item: any): string
	local parts: { string } = {
		kind,
		tostring(item.HeroId or item.PetId or item.GearId or item.CrestId),
		tostring(item.Level),
		tostring(item.Xp),
		tostring(item.Awakened),
		tostring(item.Duplicates),
		tostring(item.IsShiny),
		tostring(item.ReforgeLevel),
		tostring(item.RerollCount),
		tostring(item.Locked),
		tostring(item.IsSoulbound),
		tostring(item.ResaleLockUntil),
	}
	for _, roll in item.Rolls or {} do
		table.insert(parts, tostring(roll.Stat or roll.PassiveId) .. ":" .. tostring(roll.Percent))
	end
	for _, slot in item.LockedSlots or {} do
		table.insert(parts, "L" .. tostring(slot))
	end
	return table.concat(parts, "|")
end

function MarketItems.DeepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy: { [any]: any } = {}
	for key, entry in value :: { [any]: any } do
		copy[key] = MarketItems.DeepCopy(entry)
	end
	return copy
end

local function prefixOf(kind: Types.TradeItemKind): ServiceTypes.UidPrefix
	if kind == "Hero" then
		return "h"
	elseif kind == "Pet" then
		return "p"
	elseif kind == "Gear" then
		return "g"
	end
	return "c"
end

-- Insere uma instância (cópia) no perfil com Uid novo (Uids são por perfil e podem colidir). Não empurra delta.
function MarketItems.Insert(
	profile: Types.ProfileData,
	kind: Types.TradeItemKind,
	item: any,
	delta: Types.InventoryDelta
): any
	local copy = MarketItems.DeepCopy(item)
	copy.Uid = DataService.NewUid(profile, prefixOf(kind))
	copy.Locked = false
	if kind == "Gear" or kind == "Crest" then
		copy.EquippedTo = nil
	end
	bagOf(profile, kind)[copy.Uid] = copy
	if kind == "Hero" then
		table.insert(delta.HeroesUpsert, copy)
	elseif kind == "Pet" then
		table.insert(delta.PetsUpsert, copy)
	elseif kind == "Gear" then
		table.insert(delta.GearUpsert, copy)
	else
		table.insert(delta.CrestsUpsert, copy)
	end
	return copy
end

function MarketItems.Remove(
	profile: Types.ProfileData,
	kind: Types.TradeItemKind,
	uid: string,
	delta: Types.InventoryDelta
)
	bagOf(profile, kind)[uid] = nil
	if kind == "Hero" then
		table.insert(delta.HeroesRemoved, uid)
	elseif kind == "Pet" then
		table.insert(delta.PetsRemoved, uid)
	elseif kind == "Gear" then
		table.insert(delta.GearRemoved, uid)
	else
		table.insert(delta.CrestsRemoved, uid)
	end
end

-- Monta MailAttachments com uma única instância.
function MarketItems.Attachment(kind: Types.TradeItemKind, item: any): Types.MailAttachments
	if kind == "Hero" then
		return { Heroes = { item } }
	elseif kind == "Pet" then
		return { Pets = { item } }
	elseif kind == "Gear" then
		return { Gear = { item } }
	end
	return { Crests = { item } }
end

return MarketItems
