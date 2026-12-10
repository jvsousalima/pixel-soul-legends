--!strict
--[[
	TeamPanel.luau — Time 4+1, coleção e ficha (Agente 5).

	Esquerda: 4 slots + pet no topo, Poder do time (mesmas fórmulas do servidor, só para exibir), filtros e
	coleção. Direita: preview grande, ficha com abas BASE FORM / AWAKENED (passiva, skill, Team-Up) e ações
	(Equipar, Level Up / Awaken abre a Forja na unidade, Mais = travar/vender com confirmação).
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
local PanelHints = require("../PanelHints")
local PanelManager = require("../PanelManager")
local SpriteRenderer = require("../../Controllers/SpriteRenderer")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")

local New = PixelComponents.New
local Color = Theme.Color
local SLOT_ROW_H = 132
local PREVIEW_H = 190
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

local function toggleEquip(
	entry: UnitBrowser.Entry,
	targetSlot: () -> number?,
	clearTarget: () -> (),
	button: PixelComponents.ButtonHandle?
): boolean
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
	if equippedSlot > 0 then
		if entry.Kind == "Hero" then
			heroes[equippedSlot] = ""
		else
			petUid = ""
		end
	elseif entry.Kind == "Pet" then
		petUid = entry.Uid
	else
		local slot = targetSlot()
		if slot == nil or slot > GameConstants.Team.HeroSlots then
			slot = nil
			for index = 1, GameConstants.Team.HeroSlots do
				if heroes[index] == "" then
					slot = index
					break
				end
			end
		end
		if slot == nil then
			Toasts.Show("Warning", "Time cheio: toque num slot do time para escolher quem substituir.")
			return false
		end
		heroes[slot] = entry.Uid
	end
	clearTarget()
	applyTeam(heroes, petUid, button)
	return true
end

local function isEquipped(entry: UnitBrowser.Entry): boolean
	local heroes, petUid = copyTeam()
	if entry.Kind == "Pet" then
		return petUid == entry.Uid
	end
	return table.find(heroes, entry.Uid) ~= nil
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "Team",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)

	-- Esquerda: 4 slots + pet no topo, filtros e coleção.
	local left: Frame = New("Frame", {
		Name = "Left",
		BackgroundTransparency = 1,
		Size = UDim2.new(0.56, -6, 1, 0),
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
	local form = "Base"
	local redraw: () -> () = function() end
	local drawSheet: () -> () = function() end

	local tabs = PixelComponents.Tabs(left, {
		Tabs = { { Id = "Hero", Text = "Heróis" }, { Id = "Pet", Text = "Pets" } },
		Initial = "Hero",
		Size = UDim2.new(1, 0, 0, 48),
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
		form = "Base"
		drawSheet()
		local current = browser
		if current ~= nil then
			current:Refresh()
		end
	end

	browser = UnitBrowser.new(left, trove, {
		Kind = "Hero",
		Flex = true,
		LayoutOrder = 4,
		PageSize = 12,
		SelectedUid = function()
			local entry = selected
			return if entry ~= nil then entry.Uid else nil
		end,
		OnSelect = selectEntry,
	})

	-- Direita: preview grande, ficha com abas BASE FORM / AWAKENED e ações.
	local right: Frame = New("Frame", {
		Name = "Right",
		BackgroundTransparency = 1,
		Position = UDim2.new(0.56, 6, 0, 0),
		Size = UDim2.new(0.44, -6, 1, 0),
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, right)
	local previewFrame = PixelComponents.PixelFrame(right, {
		Style = "Card",
		Name = "Preview",
		Accent = Color.Brass,
		Fill = Color.Deep,
		Size = UDim2.new(1, 0, 0, PREVIEW_H),
		LayoutOrder = 1,
	})
	local previewSprite: ClientTypes.SpriteHandle? = nil
	local previewName = PixelComponents.Label(previewFrame.Content, "", "Title", {
		Size = UDim2.new(1, 0, 0, 28),
		TextSize = Theme.TextSize.Body,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
	})
	previewName.ZIndex = 3
	local previewStage: Frame = New("Frame", {
		Name = "Stage",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, 28),
		Size = UDim2.new(1, 0, 1, -28),
	}, previewFrame.Content)
	local formTabs = PixelComponents.Tabs(right, {
		Tabs = { { Id = "Base", Text = "BASE FORM" }, { Id = "Awakened", Text = "AWAKENED" } },
		Initial = "Base",
		Size = UDim2.new(1, 0, 0, 44),
		LayoutOrder = 2,
		OnSelect = function(id: string)
			form = id
			drawSheet()
		end,
	})
	formTabs.Root.Name = "FormTabs"
	local sheet = PixelComponents.ScrollArea(right, {
		Name = "Sheet",
		LayoutOrder = 3,
		Size = UDim2.fromScale(1, 0),
		Gap = 4,
	})
	PixelComponents.New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, sheet.Scroll)
	local actions: Frame = New("Frame", {
		Name = "Actions",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 56),
		LayoutOrder = 4,
	}, right)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, actions)
	local equipButton: PixelComponents.ButtonHandle? = nil
	equipButton = PixelComponents.PixelButton(actions, {
		Text = "Equipar",
		Variant = "Primary",
		Size = UDim2.new(0.3, -4, 1, 0),
		LayoutOrder = 1,
		OnClick = function()
			local entry = selected
			if entry == nil then
				return
			end
			toggleEquip(entry, function()
				return targetSlot
			end, function()
				targetSlot = nil
			end, equipButton)
		end,
	})
	PixelComponents.PixelButton(actions, {
		Text = "Level Up / Awaken",
		Variant = "Secondary",
		Size = UDim2.new(0.42, -4, 1, 0),
		LayoutOrder = 2,
		OnClick = function()
			local entry = selected
			if entry == nil then
				return
			end
			PanelHints.RequestForgeUid(entry.Uid)
			PanelManager.Open("Forge", { Replace = true })
		end,
	})
	PixelComponents.PixelButton(actions, {
		Text = "Mais",
		Variant = "Ghost",
		Size = UDim2.new(0.28, -4, 1, 0),
		LayoutOrder = 3,
		OnClick = function()
			local entry = selected
			if entry ~= nil then
				openDetails(entry, function()
					return targetSlot
				end, function()
					targetSlot = nil
				end)
			end
		end,
	})

	local function entryFor(uid: string, kind: UnitBrowser.Kind): UnitBrowser.Entry?
		for _, entry in UnitBrowser.Collect(StateController.GetProfile(), kind) do
			if entry.Uid == uid then
				return entry
			end
		end
		return nil
	end

	drawSheet = function()
		local profile = StateController.GetProfile()
		for _, child in sheet.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		local old = previewSprite
		if old ~= nil then
			old:Destroy()
			previewSprite = nil
		end
		local entry = selected
		if entry ~= nil and entryFor(entry.Uid, entry.Kind) == nil then
			entry = nil
			selected = nil
		end
		formTabs.Root.Visible = entry ~= nil and entry.Kind == "Hero"
		local equip = equipButton
		if entry == nil then
			previewName.Text = ""
			PixelComponents.Label(
				sheet.Scroll,
				"Toque num herói da coleção para ver a ficha e montar o time.",
				"Muted",
				{ Wrap = true, TextSize = Theme.TextSize.Small }
			)
			if equip ~= nil then
				equip:SetEnabled(false)
			end
			return
		end
		if equip ~= nil then
			equip:SetEnabled(true)
			equip:SetText(if isEquipped(entry) then "Tirar" else "Equipar")
		end
		previewName.Text = Lookup.NameOf(entry.DefId)
		previewStage.BackgroundColor3 = Lookup.RarityBackground(entry.Rarity)
		previewStage.BackgroundTransparency = 0.35
		local awakenedView = entry.Kind == "Hero" and form == "Awakened"
		previewSprite = SpriteRenderer.CreateSprite(previewStage, entry.DefId, {
			Awakened = entry.Awakened or awakenedView,
			Shiny = entry.Shiny,
		})
		if entry.Kind == "Hero" then
			local instance = profile.Inventory.Heroes[entry.Uid]
			if instance ~= nil then
				local def = HeroCatalog.ById[instance.HeroId]
				if awakenedView and def ~= nil and def.AwakeningId == nil then
					PixelComponents.Label(
						sheet.Scroll,
						"Este herói não tem forma despertada.",
						"Muted",
						{ Wrap = true, TextSize = Theme.TextSize.Small }
					)
				else
					UnitInfo.Render(sheet.Scroll, UnitInfo.Hero(instance, awakenedView))
				end
			end
		else
			local instance = profile.Inventory.Pets[entry.Uid]
			if instance ~= nil then
				UnitInfo.Render(sheet.Scroll, UnitInfo.Pet(instance))
			end
		end
		local summary = TeamMath.Summarize(profile)
		for index, def in summary.TeamUps do
			PixelComponents.Label(sheet.Scroll, `Team-Up: {def.Name} - {def.Description}`, "Body", {
				Wrap = true,
				LayoutOrder = 100 + index,
				TextSize = Theme.TextSize.Small,
				Color = Color.TealHi,
			})
		end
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
						targetSlot = if isPet then nil else slot
						selectEntry(entry)
						redraw()
					end,
				})
				slotCleanup[slot] = function()
					card:Destroy()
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

		local summary = TeamMath.Summarize(profile)
		power.Text = `Poder do time: {Format.Number(summary.Power)}`
		if selected == nil then
			local first = profile.Team.HeroUids[1]
			if first ~= nil and first ~= "" then
				selected = entryFor(first, "Hero")
			end
		end
		drawSheet()
		local current = browser
		if current ~= nil then
			current:Refresh()
		end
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
