--!strict
--[[
	TeamPanel.luau — Time 4+1, coleção e Team-Ups (Agente 5).

	Esquerda: 4 slots de heróis + 1 de pet, Poder do time e Team-Ups ativos (calculados com as mesmas
	fórmulas do servidor, só para exibir). Direita: coleção com filtros. Tocar numa unidade abre os
	detalhes com Equipar, Travar e Vender (a venda pede confirmação mostrando o ouro).
]]

local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local Toasts = require("../Toasts")
local UnitBrowser = require("../UnitBrowser")
local UnitInfo = require("../UnitInfo")
local TeamMath = require("../TeamMath")
local Lookup = require("../Lookup")
local Format = require("../Format")
local Theme = require("../Theme")

local New = PixelComponents.New
local Color = Theme.Color
local SLOT_W, SLOT_H = 112, 152
local PET_SLOT = GameConstants.Team.HeroSlots + 1

local base: PanelBase.Handle? = nil

local function copyTeam(): ({ string }, string)
	local team = StateController.GetProfile().Team
	local heroes: { string } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		heroes[slot] = team.HeroUids[slot] or ""
	end
	return heroes, team.PetUid
end

local function applyTeam(heroes: { string }, petUid: string, button: PixelComponents.ButtonHandle?)
	Requests.Run(button, function()
		return NetworkClient.SetTeam(heroes, petUid)
	end, nil, nil)
end

local function sellGold(entry: UnitBrowser.Entry): number
	local table_: { [string]: number } = GameConstants.Rarity.SellGold :: any
	return table_[entry.Rarity] or 0
end

local function openDetails(entry: UnitBrowser.Entry, targetSlot: () -> number?, clearTarget: () -> ())
	local profile = StateController.GetProfile()
	local title = Lookup.NameOf(entry.DefId)
	local handle = PixelComponents.Modal({ Title = title, Width = 640 })
	if handle == nil then
		return
	end
	if entry.Kind == "Hero" then
		local instance = profile.Inventory.Heroes[entry.Uid]
		if instance ~= nil then
			UnitInfo.Render(handle.Body, UnitInfo.Hero(instance))
		end
	else
		local instance = profile.Inventory.Pets[entry.Uid]
		if instance ~= nil then
			UnitInfo.Render(handle.Body, UnitInfo.Pet(instance))
		end
	end

	local heroes, petUid = copyTeam()
	local equippedSlot = 0
	if entry.Kind == "Hero" then
		for slot, uid in heroes do
			if uid == entry.Uid then
				equippedSlot = slot
			end
		end
	elseif petUid == entry.Uid then
		equippedSlot = PET_SLOT
	end

	local equipButton: PixelComponents.ButtonHandle? = nil
	equipButton = handle:AddButton(if equippedSlot > 0 then "Tirar do time" else "Equipar", "Primary", function()
		local newHeroes, newPet = copyTeam()
		if equippedSlot > 0 then
			if entry.Kind == "Hero" then
				newHeroes[equippedSlot] = ""
			else
				newPet = ""
			end
		elseif entry.Kind == "Pet" then
			newPet = entry.Uid
		else
			local slot = targetSlot()
			if slot == nil or slot > GameConstants.Team.HeroSlots then
				slot = nil
				for index = 1, GameConstants.Team.HeroSlots do
					if newHeroes[index] == "" then
						slot = index
						break
					end
				end
			end
			if slot == nil then
				Toasts.Show("Warning", "Time cheio: toque num slot do time para escolher quem substituir.")
				return
			end
			newHeroes[slot] = entry.Uid
		end
		clearTarget()
		applyTeam(newHeroes, newPet, equipButton)
		handle:Close()
	end)

	local lockButton: PixelComponents.ButtonHandle? = nil
	lockButton = handle:AddButton(if entry.Locked then "Destravar" else "Travar", "Secondary", function()
		Requests.Run(lockButton, function()
			return NetworkClient.LockUnit(entry.Uid, not entry.Locked)
		end, function()
			handle:Close()
		end, nil)
	end)

	local canSell = not entry.Locked and equippedSlot == 0 and not entry.Awakened
	local gold = sellGold(entry)
	handle:AddButton(`Vender (+{Format.Number(gold)})`, "Danger", function()
		if not canSell then
			Toasts.Show("Warning", "Destrave e tire do time antes de vender. Despertados não podem ser vendidos.")
			return
		end
		PixelComponents.Confirm({
			Title = "Vender unidade?",
			Body = `{title} será vendido por {Format.Number(gold)} de ouro. Isso não pode ser desfeito.`,
			ConfirmText = "Vender",
			Danger = true,
			OnConfirm = function()
				Requests.Run(nil, function()
					return NetworkClient.SellUnits({ entry.Uid })
				end, function()
					handle:Close()
				end, nil)
			end,
		})
	end)
	PixelComponents.FocusFooter(handle)
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "Team",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)

	local left: Frame = New("Frame", {
		Name = "Left",
		BackgroundTransparency = 1,
		Size = UDim2.new(0, 372, 1, 0),
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, left)
	local slotsHolder: Frame = New("Frame", {
		Name = "Slots",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, SLOT_H * 2 + 8),
		LayoutOrder = 1,
	}, left)
	New("UIGridLayout", {
		CellSize = UDim2.fromOffset(SLOT_W, SLOT_H),
		CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, slotsHolder)

	local slotHolders: { Frame } = {}
	for slot = 1, PET_SLOT do
		local holder: Frame = New("Frame", {
			Name = "Slot" .. slot,
			BackgroundTransparency = 1,
			LayoutOrder = slot,
		}, slotsHolder)
		table.insert(slotHolders, holder)
	end
	local power = PixelComponents.Label(left, "", "Number", {
		LayoutOrder = 2,
		Size = UDim2.new(1, 0, 0, 30),
		TextSize = Theme.TextSize.Body,
		Color = Color.BrassHi,
	})
	local teamUpsTitle = PixelComponents.Label(left, "Team-Ups ativos", "Title", {
		LayoutOrder = 3,
		Size = UDim2.new(1, 0, 0, 26),
		TextSize = Theme.TextSize.Small,
	})
	teamUpsTitle.Name = "TeamUpsTitle"
	local teamUps = PixelComponents.ScrollArea(left, {
		Name = "TeamUps",
		LayoutOrder = 4,
		Size = UDim2.fromScale(1, 0),
		Gap = 4,
	})
	PixelComponents.New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, teamUps.Scroll)

	local right: Frame = New("Frame", {
		Name = "Right",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(384, 0),
		Size = UDim2.new(1, -384, 1, 0),
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, right)
	local targetSlot: number? = nil
	local browser: UnitBrowser.Handle? = nil
	local tabs = PixelComponents.Tabs(right, {
		Tabs = { { Id = "Hero", Text = "Heróis" }, { Id = "Pet", Text = "Pets" } },
		Initial = "Hero",
		Size = UDim2.new(1, 0, 0, 48),
		LayoutOrder = 1,
		OnSelect = function(id: string)
			local current = browser
			if current ~= nil then
				current:SetKind(if id == "Pet" then "Pet" else "Hero")
			end
		end,
	})
	tabs.Root.Name = "KindTabs"

	local function openFor(entry: UnitBrowser.Entry)
		openDetails(entry, function()
			return targetSlot
		end, function()
			targetSlot = nil
		end)
	end

	local redraw: () -> () = function() end
	browser = UnitBrowser.new(right, trove, {
		Kind = "Hero",
		Flex = true,
		LayoutOrder = 2,
		PageSize = 15,
		SelectedUid = function()
			return nil
		end,
		OnSelect = openFor,
	})

	local function entryFor(uid: string, kind: UnitBrowser.Kind): UnitBrowser.Entry?
		for _, entry in UnitBrowser.Collect(StateController.GetProfile(), kind) do
			if entry.Uid == uid then
				return entry
			end
		end
		return nil
	end

	local slotCleanup: { [number]: () -> () } = {}
	redraw = function()
		local profile = StateController.GetProfile()
		for slot = 1, PET_SLOT do
			local holder = slotHolders[slot]
			local old = slotCleanup[slot]
			if old ~= nil then
				old()
			end
			holder:ClearAllChildren()
			local isPet = slot == PET_SLOT
			local uid = if isPet then profile.Team.PetUid else (profile.Team.HeroUids[slot] or "")
			local kind: UnitBrowser.Kind = if isPet then "Pet" else "Hero"
			local entry = if uid ~= "" then entryFor(uid, kind) else nil
			if entry ~= nil then
				local card = PixelComponents.UnitCard(holder, {
					DefId = entry.DefId,
					Kind = entry.Kind,
					Rarity = entry.Rarity,
					Element = entry.Element,
					Role = if entry.Role ~= "" then entry.Role else nil,
					Level = entry.Level,
					Locked = entry.Locked,
					Awakened = entry.Awakened,
					Shiny = entry.Shiny,
					Selected = targetSlot == slot,
					Size = UDim2.fromScale(1, 1),
					OnClick = function()
						if isPet or targetSlot == slot then
							openFor(entry)
						else
							targetSlot = slot
							Toasts.Show(
								"Info",
								"Slot escolhido: toque numa unidade para substituir, ou toque de novo para ver detalhes.",
								3
							)
							redraw()
						end
					end,
				})
				slotCleanup[slot] = function()
					card:Destroy()
				end
			else
				local empty = PixelComponents.PixelButton(holder, {
					Text = if isPet then "Pet\nvazio" else `Slot {slot}\nvazio`,
					Variant = if targetSlot == slot then "Primary" else "Ghost",
					Size = UDim2.fromScale(1, 1),
					OnClick = function()
						targetSlot = if isPet then nil else slot
						if not isPet then
							Toasts.Show("Info", "Toque num herói da coleção para colocá-lo neste slot.", 3)
						end
						redraw()
					end,
				})
				slotCleanup[slot] = function()
					empty:Destroy()
				end
			end
		end

		local summary = TeamMath.Summarize(profile)
		power.Text = `Poder do time: {Format.Number(summary.Power)}`
		for _, child in teamUps.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		if #summary.TeamUps == 0 then
			PixelComponents.Label(
				teamUps.Scroll,
				"Nenhum Team-Up ativo. Combine heróis do mesmo elemento ou duplas especiais.",
				"Muted",
				{ Wrap = true, TextSize = Theme.TextSize.Small }
			)
		end
		for index, def in summary.TeamUps do
			PixelComponents.Label(teamUps.Scroll, `{def.Name}: {def.Description}`, "Body", {
				Wrap = true,
				LayoutOrder = index,
				TextSize = Theme.TextSize.Small,
				Color = Color.TealHi,
			})
		end
		local current = browser
		if current ~= nil then
			current:Refresh()
		end
	end

	base = PanelBase.new(trove, {
		Sections = { "Inventory", "Team", "Index", "Account" },
		Redraw = redraw,
	})
	trove:Add(function()
		for _, cleanup in slotCleanup do
			cleanup()
		end
	end)
end

local panel: ClientTypes.PanelModule = {
	Id = "Team",
	Title = "Time",
	Mount = mount,
	OnOpen = function()
		local handle = base
		if handle ~= nil then
			handle.Open()
		end
	end,
	OnClose = function()
		local handle = base
		if handle ~= nil then
			handle.Close()
		end
	end,
}

return panel
