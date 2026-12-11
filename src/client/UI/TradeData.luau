--!strict
--[[
	TradeData.luau — Ponte entre perfil/catálogos/servidor e a UI de Troca e Leilão (Agente 5, Wave 4).

	Único módulo da Wave 4 que lê catálogos: transforma instâncias do inventário (e TradeItemView do servidor)
	em TradeLogic.Item, mede os anexos do Correio e monta os limites do Trust Gate. Só apresentação: o servidor
	decide o que é negociável; aqui só se antecipa o motivo para o jogador entender o bloqueio.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GearData = require("./GearData")
local Lookup = require("./Lookup")
local TradeLogic = require("./TradeLogic")
local AuctionLogic = require("./AuctionLogic")

local TradeData = {}

local function blank(kind: string, uid: string, defId: string): TradeLogic.Item
	return {
		Kind = kind,
		Uid = uid,
		DefId = defId,
		Name = defId,
		Rarity = "Common",
		RarityRank = 1,
		Level = 0,
		Awakened = false,
		IsShiny = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		ResaleLockUntil = 0,
		Locked = false,
		Equipped = false,
		InTeam = false,
		Tradable = true,
		BlockedReason = "",
		IconKey = "",
	}
end

function TradeData.Context(now: number, session: Types.SessionView): TradeLogic.Context
	return { Now = now, PaidTradingAllowed = session.Policy.IsPaidItemTradingAllowed }
end

function TradeData.HeroItem(instance: Types.HeroInstance, team: Types.TeamData): TradeLogic.Item?
	local def = HeroCatalog.ById[instance.HeroId]
	if def == nil then
		return nil
	end
	local item = blank("Hero", instance.Uid, instance.HeroId)
	item.Name = def.Name
	item.Rarity = def.Rarity :: string
	item.RarityRank = Lookup.RarityRank(item.Rarity)
	item.Level = instance.Level
	item.Awakened = instance.Awakened
	item.IsSoulbound = instance.IsSoulbound
	item.IsPaidOrigin = instance.IsPaidOrigin
	item.ResaleLockUntil = instance.ResaleLockUntil
	item.Locked = instance.Locked
	item.InTeam = table.find(team.HeroUids, instance.Uid) ~= nil
	return item
end

function TradeData.PetItem(instance: Types.PetInstance, team: Types.TeamData): TradeLogic.Item?
	local def = PetCatalog.ById[instance.PetId]
	if def == nil then
		return nil
	end
	local item = blank("Pet", instance.Uid, instance.PetId)
	item.Name = def.Name
	item.Rarity = def.Rarity :: string
	item.RarityRank = Lookup.RarityRank(item.Rarity)
	item.Level = instance.Level
	item.IsShiny = instance.IsShiny
	item.IsSoulbound = instance.IsSoulbound
	item.IsPaidOrigin = instance.IsPaidOrigin
	item.ResaleLockUntil = instance.ResaleLockUntil
	item.Locked = instance.Locked
	item.InTeam = team.PetUid == instance.Uid
	return item
end

function TradeData.GearItem(instance: Types.GearInstance): TradeLogic.Item?
	local gear = GearData.GearItem(instance)
	if gear == nil then
		return nil
	end
	local item = blank("Gear", instance.Uid, gear.DefId)
	item.Name = gear.Name
	item.Rarity = gear.Rarity
	item.RarityRank = gear.RarityRank
	item.Level = gear.Level
	item.IsSoulbound = instance.IsSoulbound
	item.IsPaidOrigin = instance.IsPaidOrigin
	item.ResaleLockUntil = instance.ResaleLockUntil
	item.Locked = instance.Locked
	item.Equipped = instance.EquippedTo ~= nil and instance.EquippedTo ~= ""
	item.IconKey = gear.IconKey
	return item
end

function TradeData.CrestItem(instance: Types.CrestInstance): TradeLogic.Item?
	local crest = GearData.CrestItem(instance)
	if crest == nil then
		return nil
	end
	local item = blank("Crest", instance.Uid, crest.DefId)
	item.Name = crest.Name
	item.Rarity = crest.Rarity
	item.RarityRank = crest.RarityRank
	item.IsSoulbound = instance.IsSoulbound
	item.IsPaidOrigin = instance.IsPaidOrigin
	item.ResaleLockUntil = instance.ResaleLockUntil
	item.Locked = instance.Locked
	item.Equipped = instance.EquippedTo ~= nil and instance.EquippedTo ~= ""
	item.IconKey = crest.IconKey
	return item
end

-- Todos os itens do inventário (heróis, pets, gear, crests) já avaliados (Tradable/BlockedReason).
function TradeData.Collect(profile: Types.ClientProfileView, context: TradeLogic.Context): { TradeLogic.Item }
	local items: { TradeLogic.Item } = {}
	local function push(item: TradeLogic.Item?)
		if item ~= nil then
			table.insert(items, TradeLogic.Evaluate(item, context))
		end
	end
	for _, instance in profile.Inventory.Heroes do
		push(TradeData.HeroItem(instance, profile.Team))
	end
	for _, instance in profile.Inventory.Pets do
		push(TradeData.PetItem(instance, profile.Team))
	end
	for _, instance in profile.Inventory.Gear do
		push(TradeData.GearItem(instance))
	end
	for _, instance in profile.Inventory.Crests do
		push(TradeData.CrestItem(instance))
	end
	return items
end

function TradeData.FromView(view: Types.TradeItemView): TradeLogic.Item
	local item = blank(view.Kind, view.Uid, view.DefId)
	item.Name = view.Name
	item.Rarity = view.Rarity :: string
	item.RarityRank = Lookup.RarityRank(item.Rarity)
	item.Level = view.Level
	item.Awakened = view.Awakened
	item.IsShiny = view.IsShiny
	item.IsSoulbound = view.IsSoulbound
	item.IsPaidOrigin = view.IsPaidOrigin
	item.ResaleLockUntil = view.ResaleLockUntil
	item.Tradable = view.Tradable
	item.BlockedReason = view.BlockedReason
	if view.Kind == "Gear" or view.Kind == "Crest" then
		local icon = GearData.IconFor(view.Kind, view.DefId)
		item.IconKey = icon
	end
	return item
end

function TradeData.FromViews(views: { Types.TradeItemView }): { TradeLogic.Item }
	local items: { TradeLogic.Item } = {}
	for _, view in views do
		table.insert(items, TradeData.FromView(view))
	end
	return items
end

function TradeData.TrustLimits(): TradeLogic.TrustLimits
	local trust = GameConstants.Trust
	return {
		MinLevel = trust.MinAccountLevel,
		MinChapter = trust.MinChapterCleared,
		MinPlayHours = trust.MinActivePlaySeconds // 3600,
		MinAgeDays = trust.MinAccountAgeDays,
		AltMinLevel = trust.AltMinAccountLevel,
		AltMinChapter = trust.AltMinChapterCleared,
		AltMinPlayHours = trust.AltMinActivePlaySeconds // 3600,
	}
end

function TradeData.AttachmentCounts(attachments: Types.MailAttachments?): AuctionLogic.MailAttachmentCounts
	local counts: AuctionLogic.MailAttachmentCounts = { Heroes = 0, Pets = 0, Gear = 0, Crests = 0 }
	if attachments == nil then
		return counts
	end
	counts.Heroes = if attachments.Heroes ~= nil then #attachments.Heroes else 0
	counts.Pets = if attachments.Pets ~= nil then #attachments.Pets else 0
	counts.Gear = if attachments.Gear ~= nil then #attachments.Gear else 0
	counts.Crests = if attachments.Crests ~= nil then #attachments.Crests else 0
	return counts
end

-- Itens anexados a uma correspondência, prontos para exibir (todos negociáveis: já são do jogador).
function TradeData.MailItems(attachments: Types.MailAttachments?): { TradeLogic.Item }
	local items: { TradeLogic.Item } = {}
	if attachments == nil then
		return items
	end
	local noTeam: Types.TeamData = { HeroUids = {}, PetUid = "" }
	local function push(item: TradeLogic.Item?)
		if item ~= nil then
			table.insert(items, item)
		end
	end
	local heroes = attachments.Heroes
	if heroes ~= nil then
		for _, instance in heroes do
			push(TradeData.HeroItem(instance, noTeam))
		end
	end
	local pets = attachments.Pets
	if pets ~= nil then
		for _, instance in pets do
			push(TradeData.PetItem(instance, noTeam))
		end
	end
	local gear = attachments.Gear
	if gear ~= nil then
		for _, instance in gear do
			push(TradeData.GearItem(instance))
		end
	end
	local crests = attachments.Crests
	if crests ~= nil then
		for _, instance in crests do
			push(TradeData.CrestItem(instance))
		end
	end
	return items
end

function TradeData.MailInputs(mailbox: Types.MailboxData): { AuctionLogic.MailInput }
	local inputs: { AuctionLogic.MailInput } = {}
	for _, mail in mailbox.Items do
		table.insert(inputs, { Id = mail.Id, Claimed = mail.Claimed, SentAt = mail.SentAt, ExpiresAt = mail.ExpiresAt })
	end
	return inputs
end

return TradeData
