--!strict
--[[
	GearData.luau — Ponte entre o perfil/catálogos e a UI de Gear e Crests (Agente 5).

	Único módulo da UI de equipamentos que lê GearCatalog/CrestCatalog: transforma instâncias do inventário em
	GearLogic.Item (para grades e seletores) e monta os modelos do inspetor (stats atual -> próximo, passiva,
	custos). Só apresentação: o servidor decide Reforge, Reroll e equipar; aqui só se mostra o que ele vai cobrar
	(as mesmas funções puras dos catálogos).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PixelGridFactory = require("@game/ReplicatedStorage/Shared/Modules/PixelGridFactory")
local GearLogic = require("./GearLogic")
local Lookup = require("./Lookup")
local Theme = require("./Theme")

export type SlotView = {
	Slot: string,
	Uid: string?,
	Name: string,
	Rarity: string,
	RarityRank: number,
	IconKey: string,
	Level: number,
}

export type Detail = {
	Item: GearLogic.Item,
	Description: string,
	Rows: { GearLogic.StatRow }, -- Gear: atributos atual -> próximo
	PassiveText: string?, -- Gear: passiva de combate
	PassiveNextText: string?,
	HeroName: string?, -- herói que está usando
	Slots: number, -- Crest: quantidade de linhas
}

local SELL_GOLD_GEAR: { [string]: number } = GameConstants.GearSystem.SellGoldByRarity :: any
local SELL_GOLD_CREST: { [string]: number } = GameConstants.CrestSystem.SellGoldByRarity :: any

-- Ícone provisório por slot enquanto não há arte própria (SpriteKey vazio no catálogo).
local SLOT_ICON: { [string]: string } = {
	Weapon = "Sword",
	Armor = "Shield",
	Accessory = "Star",
	Relic = "Crown",
	Crest = "Forge",
}

local GearData = {}

local function iconKeyFor(spriteKey: string, slot: string): string
	if spriteKey ~= "" and PixelGridFactory.HasIcon(spriteKey) then
		return spriteKey
	end
	return SLOT_ICON[slot] or "Question"
end

-- Ícone de um Gear/Crest só pelo id do catálogo (itens que chegam do servidor sem instância local).
function GearData.IconFor(kind: string, defId: string): string
	if kind == "Gear" then
		local def = GearCatalog.Get(defId)
		return if def ~= nil then iconKeyFor(def.SpriteKey, def.Slot :: string) else "Question"
	end
	local def = CrestCatalog.Get(defId)
	return if def ~= nil then iconKeyFor(def.SpriteKey, "Crest") else "Question"
end

function GearData.GearItem(instance: Types.GearInstance): GearLogic.Item?
	local def = GearCatalog.Get(instance.GearId)
	if def == nil then
		return nil
	end
	return {
		Uid = instance.Uid,
		Kind = "Gear",
		DefId = def.Id,
		Name = def.Name,
		Rarity = def.Rarity :: string,
		RarityRank = Lookup.RarityRank(def.Rarity :: string),
		Slot = def.Slot :: string,
		Level = instance.ReforgeLevel,
		MaxLevel = def.MaxReforge,
		Locked = instance.Locked,
		EquippedTo = instance.EquippedTo,
		Soulbound = instance.IsSoulbound,
		IconKey = iconKeyFor(def.SpriteKey, def.Slot :: string),
	}
end

function GearData.CrestItem(instance: Types.CrestInstance): GearLogic.Item?
	local def = CrestCatalog.Get(instance.CrestId)
	if def == nil then
		return nil
	end
	return {
		Uid = instance.Uid,
		Kind = "Crest",
		DefId = def.Id,
		Name = def.Name,
		Rarity = def.Rarity :: string,
		RarityRank = Lookup.RarityRank(def.Rarity :: string),
		Slot = "Crest",
		Level = instance.RerollCount,
		MaxLevel = 0,
		Locked = instance.Locked,
		EquippedTo = instance.EquippedTo,
		Soulbound = instance.IsSoulbound,
		IconKey = iconKeyFor(def.SpriteKey, "Crest"),
	}
end

-- Todo Gear e Crest do inventário (sem filtro nem ordem).
function GearData.Collect(profile: Types.ClientProfileView): { GearLogic.Item }
	local items: { GearLogic.Item } = {}
	for _, instance in profile.Inventory.Gear do
		local item = GearData.GearItem(instance)
		if item ~= nil then
			table.insert(items, item)
		end
	end
	for _, instance in profile.Inventory.Crests do
		local item = GearData.CrestItem(instance)
		if item ~= nil then
			table.insert(items, item)
		end
	end
	return items
end

function GearData.Find(profile: Types.ClientProfileView, uid: string): GearLogic.Item?
	local gear = profile.Inventory.Gear[uid]
	if gear ~= nil then
		return GearData.GearItem(gear)
	end
	local crest = profile.Inventory.Crests[uid]
	if crest ~= nil then
		return GearData.CrestItem(crest)
	end
	return nil
end

function GearData.HeroName(profile: Types.ClientProfileView, heroUid: string?): string?
	if heroUid == nil then
		return nil
	end
	local hero = profile.Inventory.Heroes[heroUid]
	if hero == nil then
		return nil
	end
	local def = HeroCatalog.ById[hero.HeroId]
	return if def ~= nil then def.Name else nil
end

function GearData.SellGold(item: GearLogic.Item): number
	local source = if item.Kind == "Gear" then SELL_GOLD_GEAR else SELL_GOLD_CREST
	return source[item.Rarity] or 0
end

function GearData.CurrencyName(currency: string): string
	return Theme.CurrencyName[currency] or currency
end

-- ---------------------------------------------------------------------
-- Detalhes
-- ---------------------------------------------------------------------

local function toModifiers(mods: { Types.StatModifier }): { GearLogic.Modifier }
	local result: { GearLogic.Modifier } = {}
	for _, mod in mods do
		table.insert(result, { Stat = mod.Stat :: string, Percent = mod.Percent })
	end
	return result
end

-- Custo do próximo Reforge (nil no nível máximo).
function GearData.ReforgeCosts(instance: Types.GearInstance): { GearLogic.Cost }?
	local def = GearCatalog.Get(instance.GearId)
	if def == nil then
		return nil
	end
	local costs = GearCatalog.ReforgeCost(instance.ReforgeLevel, def.MaxReforge)
	if costs == nil then
		return nil
	end
	local result: { GearLogic.Cost } = {}
	for _, cost in costs do
		table.insert(result, { Currency = cost.Currency :: string, Amount = cost.Amount })
	end
	return result
end

function GearData.GearDetail(profile: Types.ClientProfileView, instance: Types.GearInstance): Detail?
	local def = GearCatalog.Get(instance.GearId)
	local item = GearData.GearItem(instance)
	if def == nil or item == nil then
		return nil
	end
	local current = toModifiers(GearCatalog.EffectiveModifiers(def, instance.ReforgeLevel, instance.Rolls))
	local nextMods: { GearLogic.Modifier }? = nil
	if instance.ReforgeLevel < def.MaxReforge then
		nextMods = toModifiers(GearCatalog.EffectiveModifiers(def, instance.ReforgeLevel + 1, instance.Rolls))
	end
	local passive: string? = nil
	local passiveNext: string? = nil
	local effect = GearCatalog.EffectiveEffect(def, instance.ReforgeLevel)
	if effect ~= nil then
		passive = GearLogic.EffectText(effect.Kind :: string, effect.Value)
		if instance.ReforgeLevel < def.MaxReforge then
			local nextEffect = GearCatalog.EffectiveEffect(def, instance.ReforgeLevel + 1)
			if nextEffect ~= nil then
				passiveNext = GearLogic.EffectText(nextEffect.Kind :: string, nextEffect.Value)
			end
		end
	end
	return {
		Item = item,
		Description = def.Description,
		Rows = GearLogic.StatRows(current, nextMods),
		PassiveText = passive,
		PassiveNextText = passiveNext,
		HeroName = GearData.HeroName(profile, instance.EquippedTo),
		Slots = 0,
	}
end

function GearData.CrestDetail(profile: Types.ClientProfileView, instance: Types.CrestInstance): Detail?
	local def = CrestCatalog.Get(instance.CrestId)
	local item = GearData.CrestItem(instance)
	if def == nil or item == nil then
		return nil
	end
	return {
		Item = item,
		Description = `Passivas roladas: {def.Slots}. Trave as linhas que quer manter antes de rolar.`,
		Rows = {},
		PassiveText = nil,
		PassiveNextText = nil,
		HeroName = GearData.HeroName(profile, instance.EquippedTo),
		Slots = def.Slots,
	}
end

function GearData.PassiveName(passiveId: string): string
	local def = CrestCatalog.Passives.ById[passiveId]
	return if def ~= nil then def.Name else passiveId
end

-- Custo do Reroll com `lockCount` travas (mesma função pura do servidor).
function GearData.RerollCosts(instance: Types.CrestInstance, lockCount: number): { GearLogic.Cost }
	local def = CrestCatalog.Get(instance.CrestId)
	if def == nil then
		return {}
	end
	local cost = CrestCatalog.RerollCost(def, lockCount, instance.RerollCount)
	return { { Currency = cost.Currency :: string, Amount = cost.Amount } }
end

-- ---------------------------------------------------------------------
-- Slots do herói
-- ---------------------------------------------------------------------

function GearData.HeroSlotViews(profile: Types.ClientProfileView, hero: Types.HeroInstance): { SlotView }
	local views: { SlotView } = {}
	for _, slot in GearLogic.HeroSlots(hero.GearUids :: any, hero.CrestUid) do
		local item: GearLogic.Item? = nil
		if slot.Uid ~= nil then
			item = GearData.Find(profile, slot.Uid)
		end
		if item ~= nil then
			table.insert(views, {
				Slot = slot.Slot,
				Uid = item.Uid,
				Name = item.Name,
				Rarity = item.Rarity,
				RarityRank = item.RarityRank,
				IconKey = item.IconKey,
				Level = item.Level,
			})
		else
			table.insert(views, {
				Slot = slot.Slot,
				Uid = nil,
				Name = "",
				Rarity = "Common",
				RarityRank = 0,
				IconKey = SLOT_ICON[slot.Slot] or "Question",
				Level = 0,
			})
		end
	end
	return views
end

return GearData
