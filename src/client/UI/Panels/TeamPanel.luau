--!strict
--[[
	TeamPanel.luau — Time 4+1 e coleção (Agente 5).

	Esquerda: 4 slots + pet (tiles quadrados), Poder do time (fórmulas do servidor, só para exibir), abas
	Heróis/Pets e a coleção com busca e filtros (UnitBrowser). Direita: o mesmo inspetor visual da BAG
	(UnitInspector) com BASE/AWAKENED, atributos, habilidades e Team-Ups; rodapé com EQUIPAR/REMOVER, UPAR
	(abre a BAG na unidade), TRAVAR e VENDER (confirmação só na venda), via UnitActions.
]]

local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Toasts = require("../Toasts")
local UnitBrowser = require("../UnitBrowser")
local UnitInspector = require("../UnitInspector")
local UnitActions = require("../UnitActions")
local UnitTile = require("../UnitTile")
local TeamMath = require("../TeamMath")
local Format = require("../Format")
local Theme = require("../Theme")
local Viewport = require("../Viewport")
local PanelHints = require("../PanelHints")
local PanelManager = require("../PanelManager")

local New = PixelComponents.New
local Color = Theme.Color
local SLOT_ROW_H = 112
local SLOT_ROW_H_COMPACT = 72
local LEFT_FRACTION = 0.56
local LEFT_FRACTION_COMPACT = 0.5
local PET_SLOT = GameConstants.Team.HeroSlots + 1

local base: PanelBase.Handle? = nil

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "Team",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)

	-- Esquerda: 4 slots + pet no topo, abas e coleção.
	local left: Frame = New("Frame", {
		Name = "Left",
		BackgroundTransparency = 1,
		Size = UDim2.new(LEFT_FRACTION, -6, 1, 0),
		ClipsDescendants = true,
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, left)
	local slotsHolder: Frame = New("Frame", {
		Name = "Slots",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, SLOT_ROW_H),
		LayoutOrder = 1,
	}, left)
	New("UIGridLayout", {
		CellSize = UDim2.new(0.2, -6, 1, 0),
		CellPadding = UDim2.fromOffset(6, 0),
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
		Size = UDim2.new(1, 0, 0, 26),
		TextSize = Theme.TextSize.Small,
		Color = Color.BrassHi,
	})

	local targetSlot: number? = nil
	local browser: UnitBrowser.Handle? = nil
	local selected: UnitBrowser.Entry? = nil
	local redraw: () -> () = function() end
	local drawDetail: () -> () = function() end

	local tabs = PixelComponents.Tabs(left, {
		Tabs = { { Id = "Hero", Text = "Heróis" }, { Id = "Pet", Text = "Pets" } },
		Initial = "Hero",
		Size = UDim2.new(1, 0, 0, 44),
		LayoutOrder = 3,
		OnSelect = function(id: string)
			local current = browser
			if current ~= nil then
				current:SetKind(if id == "Pet" then "Pet" else "Hero")
			end
		end,
	})
	tabs.Root.Name = "KindTabs"

	local function selectEntry(entry: UnitBrowser.Entry?)
		selected = entry
		local current = browser
		if current ~= nil then
			current:SetSelected(if entry ~= nil then entry.Uid else nil)
		end
		drawDetail()
	end

	browser = UnitBrowser.new(left, trove, {
		Kind = "Hero",
		Flex = true,
		LayoutOrder = 4,
		SelectedUid = function()
			local entry = selected
			return if entry ~= nil then entry.Uid else nil
		end,
		OnSelect = selectEntry,
	})

	-- Direita: inspetor visual (mesmo da BAG).
	local right: Frame = New("Frame", {
		Name = "Right",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(1 - LEFT_FRACTION, -6, 1, 0),
	}, root)
	local inspector = UnitInspector.new(right, trove)

	local function applyLayout()
		local compact = Viewport.IsCompact()
		local fraction = if compact then LEFT_FRACTION_COMPACT else LEFT_FRACTION
		left.Size = UDim2.new(fraction, -6, 1, 0)
		right.Size = UDim2.new(1 - fraction, -6, 1, 0)
		slotsHolder.Size = UDim2.new(1, 0, 0, if compact then SLOT_ROW_H_COMPACT else SLOT_ROW_H)
		tabs.Root.Size = UDim2.new(1, 0, 0, math.max(if compact then 36 else 44, Viewport.MinTouch()))
	end
	applyLayout()
	trove:Add(Viewport.Changed:Connect(applyLayout))

	local function entryFor(uid: string, kind: UnitBrowser.Kind): UnitBrowser.Entry?
		for _, entry in UnitBrowser.Collect(StateController.GetProfile(), kind) do
			if entry.Uid == uid then
				return entry
			end
		end
		return nil
	end

	local function clearTarget()
		targetSlot = nil
	end

	drawDetail = function()
		local profile = StateController.GetProfile()
		local entry = selected
		if entry ~= nil then
			-- Estado fresco do servidor (nível, trava, time); some se a unidade foi vendida.
			entry = entryFor(entry.Uid, entry.Kind)
			selected = entry
		end
		inspector:ClearFooter()
		if entry == nil then
			inspector:ShowEmpty("Toque num herói da coleção para ver a ficha e montar o time.")
			return
		end
		local model: UnitInspector.Model? = nil
		if entry.Kind == "Hero" then
			local instance = profile.Inventory.Heroes[entry.Uid]
			model = if instance ~= nil then UnitInspector.HeroModel(instance) else nil
		else
			local instance = profile.Inventory.Pets[entry.Uid]
			model = if instance ~= nil then UnitInspector.PetModel(instance) else nil
		end
		if model == nil then
			inspector:ShowEmpty("Unidade não encontrada.")
			return
		end
		inspector:Show(model)
		for index, def in TeamMath.Summarize(profile).TeamUps do
			PixelComponents.Label(inspector.Extra, `Team-Up: {def.Name} - {def.Description}`, "Body", {
				Wrap = true,
				LayoutOrder = index,
				TextSize = Theme.TextSize.Small,
				Color = Color.TealHi,
			})
		end

		local rowHeight = if Viewport.IsCompact() then 48 else 56
		local top = UnitInspector.FooterRow(inspector, rowHeight, 1)
		local equipped = UnitActions.IsEquipped(entry)
		local equip: PixelComponents.ButtonHandle
		equip = PixelComponents.PixelButton(top, {
			Text = if equipped then "REMOVER" else "EQUIPAR",
			Variant = if equipped then "Ghost" else "Primary",
			Size = UDim2.new(0.5, -3, 1, 0),
			LayoutOrder = 1,
			TextSize = Theme.TextSize.Small,
			OnClick = function()
				local current = entry :: UnitBrowser.Entry
				if UnitActions.ToggleEquip(current, targetSlot, equip) then
					clearTarget()
				end
			end,
		})
		PixelComponents.PixelButton(top, {
			Text = if Viewport.IsCompact() then "UPAR" else "UPAR / DESPERTAR",
			Variant = "Secondary",
			Size = UDim2.new(0.5, -3, 1, 0),
			LayoutOrder = 2,
			TextSize = Theme.TextSize.Small,
			OnClick = function()
				local current = entry :: UnitBrowser.Entry
				PanelHints.RequestForgeUid(current.Uid)
				PanelManager.Open("Forge", { Replace = true })
			end,
		})
		local bottom = UnitInspector.FooterRow(inspector, rowHeight, 2)
		local lock: PixelComponents.ButtonHandle
		lock = PixelComponents.PixelButton(bottom, {
			Text = if entry.Locked then "DESTRAVAR" else "TRAVAR",
			Variant = "Ghost",
			Size = UDim2.new(0.5, -3, 1, 0),
			LayoutOrder = 1,
			TextSize = Theme.TextSize.Small,
			OnClick = function()
				UnitActions.ToggleLock(entry :: UnitBrowser.Entry, lock)
			end,
		})
		PixelComponents.PixelButton(bottom, {
			Text = `VENDER +{Format.Number(UnitActions.SellGold(entry))}`,
			Variant = "Danger",
			Size = UDim2.new(0.5, -3, 1, 0),
			LayoutOrder = 2,
			TextSize = Theme.TextSize.Small,
			OnClick = function()
				UnitActions.Sell(entry :: UnitBrowser.Entry, nil)
			end,
		})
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
				local tile = UnitTile.new(holder, {
					Kind = entry.Kind,
					DefId = entry.DefId,
					Rarity = entry.Rarity,
					RarityRank = entry.RarityRank,
					Level = entry.Level,
					Locked = entry.Locked,
					Awakened = entry.Awakened,
					Shiny = entry.Shiny,
					Selected = targetSlot == slot,
					Name = "SlotTile" .. slot,
					OnClick = function()
						targetSlot = if isPet then nil else slot
						selectEntry(entry)
						redraw()
					end,
				})
				slotCleanup[slot] = function()
					tile:Destroy()
				end
			else
				local empty = PixelComponents.PixelButton(holder, {
					Text = if isPet then "Pet" else `Slot {slot}`,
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

		power.Text = `Poder do time: {Format.Number(TeamMath.Summarize(profile).Power)}`
		if selected == nil then
			local first = profile.Team.HeroUids[1]
			if first ~= nil and first ~= "" then
				selected = entryFor(first, "Hero")
			end
		end
		local current = browser
		if current ~= nil then
			current:Refresh()
			current:SetSelected(if selected ~= nil then selected.Uid else nil)
		end
		drawDetail()
	end

	PanelHints.SetTeamListener(function(kind: PanelHints.TeamKind)
		tabs:Select(kind, true)
		local current = browser
		if current ~= nil then
			current:SetKind(if kind == "Pet" then "Pet" else "Hero")
		end
	end)
	local requested = PanelHints.ConsumeTeamKind()
	if requested ~= nil then
		tabs:Select(requested, true)
		local current = browser
		if current ~= nil then
			current:SetKind(if requested == "Pet" then "Pet" else "Hero")
		end
	end
	trove:Add(function()
		PanelHints.SetTeamListener(nil)
		for _, cleanup in slotCleanup do
			cleanup()
		end
	end)

	base = PanelBase.new(trove, {
		Sections = { "Inventory", "Team", "Index", "Account" },
		Redraw = redraw,
	})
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
