--!strict
--[[
	ItemPicker.luau — Seletores modais de Gear/Crest (Agente 5).

	- PickItemForHero: o jogador tocou num slot do herói; lista os itens compatíveis (Gear do slot ou Crests) e
	  equipa o escolhido. Se o slot está ocupado, oferece REMOVER.
	- PickHeroForItem: o jogador tocou EQUIPAR num item; lista os heróis (time primeiro) e equipa no escolhido.

	Cada toque só chama EquipGear/EquipCrest/Unequip*; o servidor valida e devolve o estado por ProfilePatch.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local GearData = require("./GearData")
local GearLogic = require("./GearLogic")
local Format = require("./Format")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local TextSize = Theme.TextSize

local ROW_HEIGHT = 64
local MAX_HERO_ROWS = 40
local NAME_CHARS = 24

local ItemPicker = {}

local function rowHeight(): number
	return math.max(ROW_HEIGHT, Viewport.MinTouch())
end

local function addRow(
	modal: PixelComponents.ModalHandle,
	text: string,
	variant: PixelComponents.ButtonVariant,
	iconKey: string?,
	order: number,
	onClick: (button: PixelComponents.ButtonHandle) -> ()
)
	local button: PixelComponents.ButtonHandle
	button = PixelComponents.PixelButton(modal.Body, {
		Text = text,
		Variant = variant,
		IconKey = iconKey,
		Size = UDim2.new(1, 0, 0, rowHeight()),
		LayoutOrder = order,
		TextSize = TextSize.Small,
		OnClick = function()
			onClick(button)
		end,
	})
	button.Button.ZIndex = 13
end

local function equipResultOk(modal: PixelComponents.ModalHandle): () -> ()
	return function()
		modal:Close()
	end
end

-- Escolhe um item para o slot `slot` ("Weapon".."Relic" ou "Crest") do herói.
function ItemPicker.PickItemForHero(heroUid: string, slot: string)
	local profile = StateController.GetProfile()
	local hero = profile.Inventory.Heroes[heroUid]
	if hero == nil then
		return
	end
	local kind: GearLogic.ItemKind = if slot == "Crest" then "Crest" else "Gear"
	local currentUid: string? = if kind == "Crest" then hero.CrestUid else (hero.GearUids :: any)[slot]
	local items = GearLogic.PickerItems(GearData.Collect(profile), kind, slot, heroUid)
	local modal = PixelComponents.Modal({ Title = GearLogic.SlotLabel(slot), Width = 560 })
	if modal == nil then
		return
	end
	local order = 0
	if currentUid ~= nil and currentUid ~= "" then
		local currentItem = GearData.Find(profile, currentUid)
		if currentItem ~= nil then
			order += 1
			addRow(
				modal,
				`REMOVER {Format.Truncate(currentItem.Name, NAME_CHARS)}`,
				"Danger",
				currentItem.IconKey,
				order,
				function(button)
					Requests.Run(button, function(): Types.Response<any>
						if kind == "Crest" then
							return NetworkClient.UnequipCrest(currentUid)
						end
						return NetworkClient.UnequipGear(currentUid)
					end, equipResultOk(modal), nil)
				end
			)
		end
	end
	if #items == 0 then
		local empty = PixelComponents.Label(modal.Body, "Nenhum item compatível no inventário.", "Muted", {
			Wrap = true,
			TextSize = TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
			LayoutOrder = order + 1,
		})
		empty.ZIndex = 13
	end
	for _, item in items do
		order += 1
		local owner = GearData.HeroName(profile, item.EquippedTo)
		local subtitle = if owner ~= nil then `em {Format.Truncate(owner, 14)}` else "livre"
		local levelText = if item.Kind == "Gear" then `+{item.Level}` else `Rolls {item.Level}`
		addRow(
			modal,
			`{Format.Truncate(item.Name, NAME_CHARS)}\n{levelText} | {subtitle}`,
			if owner ~= nil then "Ghost" else "Secondary",
			item.IconKey,
			order,
			function(button)
				Requests.Run(button, function(): Types.Response<any>
					if item.Kind == "Crest" then
						return NetworkClient.EquipCrest(item.Uid, heroUid)
					end
					return NetworkClient.EquipGear(item.Uid, heroUid)
				end, equipResultOk(modal), nil)
			end
		)
	end
	modal:AddButton("Fechar", "Ghost", function()
		modal:Close()
	end)
end

-- Escolhe o herói que vai usar o item.
function ItemPicker.PickHeroForItem(item: GearLogic.Item)
	local profile = StateController.GetProfile()
	local inTeam: { [string]: boolean } = {}
	for _, uid in profile.Team.HeroUids do
		if uid ~= "" then
			inTeam[uid] = true
		end
	end
	local choices: { GearLogic.HeroChoice } = {}
	for uid, hero in profile.Inventory.Heroes do
		local def = HeroCatalog.ById[hero.HeroId]
		if def == nil then
			continue
		end
		local currentUid: string? = if item.Kind == "Crest" then hero.CrestUid else (hero.GearUids :: any)[item.Slot]
		local current: string? = nil
		if currentUid ~= nil and currentUid ~= "" then
			local currentItem = GearData.Find(profile, currentUid)
			current = if currentItem ~= nil then currentItem.Name else nil
		end
		table.insert(choices, {
			Uid = uid,
			Name = def.Name,
			Level = hero.Level,
			InTeam = inTeam[uid] == true,
			Current = current,
		})
	end
	local ordered = GearLogic.SortHeroChoices(choices, MAX_HERO_ROWS)
	local modal = PixelComponents.Modal({ Title = `Equipar: {Format.Truncate(item.Name, 20)}`, Width = 560 })
	if modal == nil then
		return
	end
	if #ordered == 0 then
		local empty = PixelComponents.Label(modal.Body, "Você ainda não tem heróis.", "Muted", {
			Wrap = true,
			TextSize = TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
		})
		empty.ZIndex = 13
	end
	for index, choice in ordered do
		local detail = if choice.Current ~= nil then `troca {Format.Truncate(choice.Current, 16)}` else "slot livre"
		local prefix = if choice.InTeam then "[TIME] " else ""
		addRow(
			modal,
			`{prefix}{Format.Truncate(choice.Name, 18)} Lv.{choice.Level}\n{detail}`,
			if choice.InTeam then "Secondary" else "Ghost",
			nil,
			index,
			function(button)
				Requests.Run(button, function(): Types.Response<any>
					if item.Kind == "Crest" then
						return NetworkClient.EquipCrest(item.Uid, choice.Uid)
					end
					return NetworkClient.EquipGear(item.Uid, choice.Uid)
				end, equipResultOk(modal), nil)
			end
		)
	end
	modal:AddButton("Fechar", "Ghost", function()
		modal:Close()
	end)
end

return ItemPicker
