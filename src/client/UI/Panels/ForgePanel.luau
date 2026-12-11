--!strict
--[[
	ForgePanel.luau — BAG: coleção, evolução e itens (Agente 5).

	Topo: abas TUDO / HERÓIS / PETS / MOEDAS & ITENS / GEAR & CRESTS com contadores. Duas colunas (~60% / ~40%):
	  Esquerda: busca por nome + pills de filtro/ordenação + grade de tiles quadrados (UnitBrowser), ou os
	            tiles de moedas/itens, ou o estado "Em breve" do Gear.
	  Direita:  inspetor visual (UnitInspector) com atributos, evolução em barras de progresso e botões grandes:
	            UPAR (+1), UPAR (+MAX), DESPERTAR, EQUIPAR/REMOVER, TRAVAR e VENDER.

	Custos e requisitos vêm dos mesmos catálogos/CombatMath de antes (só para exibir); toda ação chama os
	requests que já existem e o servidor valida. Saldo, nível e time mudam pelo ProfilePatch.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local UnitBrowser = require("../UnitBrowser")
local UnitGrid = require("../UnitGrid")
local UnitTile = require("../UnitTile")
local UnitInspector = require("../UnitInspector")
local UnitActions = require("../UnitActions")
local BagLogic = require("../BagLogic")
local Format = require("../Format")
local PanelHints = require("../PanelHints")
local Theme = require("../Theme")
local Viewport = require("../Viewport")

type TabId = BagLogic.TabId

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local TAB_ORDER: { TabId } = BagLogic.TabOrder :: any
local TAB_HEIGHT = 46
local TAB_GAP = 6
local COLUMN_GAP = 12
local LEFT_FRACTION = 0.6
local LEFT_FRACTION_COMPACT = 0.5
local ACTION_HEIGHT = 64
local ACTION_HEIGHT_COMPACT = 52
local ROW_HEIGHT = 56
local ROW_HEIGHT_COMPACT = 52

-- Largura relativa de cada aba (os textos têm tamanhos diferentes).
local TAB_WEIGHTS: { [string]: number } = { All = 0.17, Hero = 0.2, Pet = 0.17, Items = 0.25, Gear = 0.21 }
local TAB_WEIGHTS_COMPACT: { [string]: number } = { All = 0.2, Hero = 0.26, Pet = 0.2, Items = 0.2, Gear = 0.14 }

local ITEM_ACCENTS: { [string]: Color3 } = {
	Gold = Color3.fromHex("#F0CE7C"),
	BoundGems = Color3.fromHex("#5DE0D0"),
	PremiumGems = Color3.fromHex("#FF8A5C"),
	Titles = Color3.fromHex("#C8963E"),
}

local base: PanelBase.Handle? = nil
local openHook: (() -> ())? = nil

local function gold(): number
	return StateController.GetProfile().Currencies.Gold
end

local function wallet(): { [string]: number }
	return StateController.GetProfile().Currencies :: any
end

local function titlesOwned(): number
	local count = 0
	for _, owned in StateController.GetProfile().Titles.Owned do
		if owned then
			count += 1
		end
	end
	return count
end

local function itemAmount(id: string): number
	if id == "Titles" then
		return titlesOwned()
	end
	return wallet()[id] or 0
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local tab: TabId = "All"
	local selectedUid: string? = nil
	local selectedItem = "Gold"
	local browser: UnitBrowser.Handle? = nil
	local itemGrid: UnitGrid.GridHandle? = nil
	local redraw: () -> () = function() end

	local root: Frame = New("Frame", {
		Name = "Bag",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, root)

	-- Abas: ativa dourada (texto escuro), inativas índigo escuro.
	local tabRow: Frame = New("Frame", {
		Name = "Tabs",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, math.max(TAB_HEIGHT, Viewport.MinTouch())),
		LayoutOrder = 1,
		ZIndex = 20,
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, TAB_GAP),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, tabRow)
	local tabButtons: { [string]: PixelComponents.ButtonHandle } = {}
	local selectTab: (id: TabId) -> ()
	for index, rawId in TAB_ORDER do
		local id: TabId = rawId :: any
		local weight = (if Viewport.IsCompact() then TAB_WEIGHTS_COMPACT else TAB_WEIGHTS)[id] or 0.2
		tabButtons[id] = PixelComponents.PixelButton(tabRow, {
			Text = BagLogic.TabLabel(id, { All = 0, Hero = 0, Pet = 0 }, Viewport.IsCompact()),
			Variant = if id == tab then "Primary" else "Ghost",
			Name = "Tab_" .. id,
			Size = UDim2.new(weight, -TAB_GAP * (#TAB_ORDER - 1) / #TAB_ORDER, 1, 0),
			LayoutOrder = index,
			TextSize = TextSize.Small,
			MinHeight = TAB_HEIGHT,
			Silent = true,
			OnClick = function()
				selectTab(id)
			end,
		})
		tabButtons[id].Label.TextWrapped = false
	end

	local columns: Frame = New("Frame", {
		Name = "Columns",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		LayoutOrder = 2,
		ClipsDescendants = true,
	}, root)
	New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, columns)
	local left: Frame = New("Frame", {
		Name = "Left",
		BackgroundTransparency = 1,
		Size = UDim2.new(LEFT_FRACTION, -COLUMN_GAP / 2, 1, 0),
	}, columns)
	local right: Frame = New("Frame", {
		Name = "Right",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(1 - LEFT_FRACTION, -COLUMN_GAP / 2, 1, 0),
	}, columns)

	local function applyColumns()
		local fraction = if Viewport.IsCompact() then LEFT_FRACTION_COMPACT else LEFT_FRACTION
		left.Size = UDim2.new(fraction, -COLUMN_GAP / 2, 1, 0)
		right.Size = UDim2.new(1 - fraction, -COLUMN_GAP / 2, 1, 0)
	end
	applyColumns()

	local currentInspector = UnitInspector.new(right, trove)

	-- Esquerda (unidades): busca + pills + grade.
	local unitHost: Frame = New("Frame", {
		Name = "Units",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, left)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, unitHost)
	local currentBrowser = UnitBrowser.new(unitHost, trove, {
		Kind = "All",
		Flex = true,
		SelectedUid = function()
			return selectedUid
		end,
		OnSelect = function(entry: UnitBrowser.Entry)
			selectedUid = entry.Uid
			local handle = browser
			if handle ~= nil then
				handle:SetSelected(entry.Uid)
			end
			redraw()
		end,
	})
	browser = currentBrowser

	-- Esquerda (moedas e itens).
	local itemHost: Frame = New("Frame", {
		Name = "Items",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, left)
	local itemTiles: { [string]: UnitTile.TileHandle } = {}
	itemGrid = UnitGrid.new(itemHost, {
		MinCell = 130,
		MaxColumns = 4,
		Rows = 3,
		Render = function(item: any, holder: Frame, tileTrove: Trove.Trove)
			local info = item :: BagLogic.ItemInfo
			local tile = UnitTile.new(holder, {
				Kind = "Item",
				IconKey = info.IconKey,
				Rarity = "Common",
				RarityRank = 1,
				Accent = ITEM_ACCENTS[info.Id],
				Caption = Format.Number(itemAmount(info.Id)),
				Selected = selectedItem == info.Id,
				Name = "Item_" .. info.Id,
				OnClick = function()
					selectedItem = info.Id
					for id, handle in itemTiles do
						handle:SetSelected(id == info.Id)
					end
					redraw()
				end,
			})
			itemTiles[info.Id] = tile
			tileTrove:Add(function()
				itemTiles[info.Id] = nil
				tile:Destroy()
			end)
		end,
	})

	-- Esquerda (Gear e Crests: Etapa 2).
	local gearHost: Frame = New("Frame", {
		Name = "Gear",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, left)
	PixelComponents.EmptyState(gearHost, BagLogic.GearSoonText, "Forge").Position = UDim2.fromScale(0, 0.25)

	-- ------------------------------------------------------------------
	-- Rodapé do inspetor
	-- ------------------------------------------------------------------

	local function footerRow(height: number, order: number): Frame
		local row: Frame = New("Frame", {
			Name = "Row" .. order,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, math.max(height, Viewport.MinTouch())),
			LayoutOrder = order,
		}, currentInspector.Footer)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		}, row)
		return row
	end

	local function halfWidth(): UDim2
		return UDim2.new(0.5, -3, 1, 0)
	end

	local function thirdWidth(): UDim2
		return UDim2.new(1 / 3, -4, 1, 0)
	end

	-- Texto do botão de upar: completo no PC, curto no celular ("+1 (40)") para o custo nunca ser cortado.
	local function upgradeText(levels: string, cost: number): string
		if Viewport.IsCompact() then
			return `{levels} ({Format.Number(cost)})`
		end
		return `UPAR ({levels})\n{Format.Number(cost)} ouro`
	end

	-- UPAR (+1) e UPAR (+MAX) lado a lado, com o custo em ouro no botão.
	local function addUpgradeRow(
		uid: string,
		level: number,
		maxLevel: number,
		costOf: (levels: number) -> number,
		send: (uid: string, levels: number) -> Types.Response<any>
	)
		local plan =
			BagLogic.UpgradePlan(level, maxLevel, gold(), costOf, GameConstants.Progression.MaxLevelsPerRequest)
		local row = footerRow(if Viewport.IsCompact() then ACTION_HEIGHT_COMPACT else ACTION_HEIGHT, 1)
		if plan.Room <= 0 then
			local maxed = PixelComponents.PixelButton(row, {
				Text = "NÍVEL MÁXIMO",
				Variant = "Ghost",
				Size = UDim2.fromScale(1, 1),
				TextSize = TextSize.Small,
			})
			maxed:SetEnabled(false)
			return
		end
		local one: PixelComponents.ButtonHandle
		one = PixelComponents.PixelButton(row, {
			Text = upgradeText("+1", plan.OneCost),
			Variant = "Secondary",
			Size = halfWidth(),
			LayoutOrder = 1,
			TextSize = TextSize.Small,
			OnClick = function()
				Requests.Run(one, function()
					return send(uid, 1)
				end, nil, nil)
			end,
		})
		one:SetEnabled(plan.CanOne)
		local many: PixelComponents.ButtonHandle
		many = PixelComponents.PixelButton(row, {
			Text = upgradeText(if plan.CanMax then `+{plan.MaxLevels}` else "+MAX", plan.MaxCost),
			Variant = "Primary",
			Size = halfWidth(),
			LayoutOrder = 2,
			TextSize = TextSize.Small,
			OnClick = function()
				Requests.Run(many, function()
					return send(uid, plan.MaxLevels)
				end, nil, nil)
			end,
		})
		many:SetEnabled(plan.CanMax)
	end

	-- EQUIPAR/REMOVER, TRAVAR/DESTRAVAR e VENDER (confirmação só na venda).
	local function addManageRow(entry: UnitBrowser.Entry, order: number)
		local row = footerRow((if Viewport.IsCompact() then ROW_HEIGHT_COMPACT else ROW_HEIGHT) - 4, order)
		local equipped = UnitActions.IsEquipped(entry)
		local equip: PixelComponents.ButtonHandle
		equip = PixelComponents.PixelButton(row, {
			Text = if equipped then "REMOVER" else "EQUIPAR",
			Variant = if equipped then "Ghost" else "Secondary",
			Size = thirdWidth(),
			LayoutOrder = 1,
			TextSize = TextSize.Small,
			OnClick = function()
				UnitActions.ToggleEquip(entry, nil, equip)
			end,
		})
		local lock: PixelComponents.ButtonHandle
		lock = PixelComponents.PixelButton(row, {
			Text = if entry.Locked then "DESTRAVAR" else "TRAVAR",
			Variant = "Ghost",
			Size = thirdWidth(),
			LayoutOrder = 2,
			TextSize = TextSize.Small,
			OnClick = function()
				UnitActions.ToggleLock(entry, lock)
			end,
		})
		PixelComponents.PixelButton(row, {
			Text = `VENDER\n+{Format.Number(UnitActions.SellGold(entry))}`,
			Variant = "Danger",
			Size = thirdWidth(),
			LayoutOrder = 3,
			TextSize = TextSize.Small,
			OnClick = function()
				UnitActions.Sell(entry, nil)
			end,
		})
	end

	-- ------------------------------------------------------------------
	-- Evolução / Awakening (barras de progresso no inspetor + botão no rodapé)
	-- ------------------------------------------------------------------

	local function costNames(currency: string): string
		return Theme.CurrencyName[currency] or currency
	end

	local function addAwakening(instance: Types.HeroInstance, entry: UnitBrowser.Entry)
		local def = HeroCatalog.ById[instance.HeroId]
		local extra = currentInspector.Extra
		PixelComponents.Label(extra, "EVOLUÇÃO", "Title", {
			Size = UDim2.new(1, 0, 0, 28),
			TextSize = TextSize.Small,
			Color = Color.BrassHi,
			LayoutOrder = 1,
		})
		local awakening = if def ~= nil and def.AwakeningId ~= nil then AwakeningCatalog.ById[def.AwakeningId] else nil
		if def == nil or awakening == nil then
			PixelComponents.Label(extra, "Este herói não possui Awakening.", "Muted", {
				Size = UDim2.new(1, 0, 0, 28),
				TextSize = TextSize.Small,
				LayoutOrder = 2,
			})
			return
		end
		if instance.Awakened then
			PixelComponents.Label(extra, `Despertado: {awakening.Name}`, "Body", {
				Size = UDim2.new(1, 0, 0, 30),
				TextSize = TextSize.Small,
				Color = Color.BrassHi,
				LayoutOrder = 2,
			})
			return
		end
		local progress = BagLogic.AwakeningProgress(
			instance.Level,
			awakening.RequiredLevel,
			instance.Duplicates,
			awakening.RequiredDuplicates,
			awakening.Costs :: any,
			wallet(),
			costNames
		)
		for index, item in progress.Items do
			UnitInspector.ProgressRow(
				extra,
				item.Label,
				item.Ratio,
				`{Format.Number(item.Current)}/{Format.Number(item.Required)}`,
				index + 1
			)
		end

		-- Fusão: só cópias soltas do mesmo herói (sem trava, fora do time, sem progresso).
		local profile = StateController.GetProfile()
		local inTeam: { [string]: boolean } = {}
		for _, uid in profile.Team.HeroUids do
			inTeam[uid] = true
		end
		local materials: { string } = {}
		for uid, other in profile.Inventory.Heroes do
			if
				uid ~= instance.Uid
				and other.HeroId == instance.HeroId
				and not other.Locked
				and not other.Awakened
				and other.Duplicates == 0
				and not inTeam[uid]
			then
				table.insert(materials, uid)
			end
		end
		table.sort(materials)
		local needed = awakening.RequiredDuplicates - instance.Duplicates
		local usable = math.min(#materials, math.max(0, needed), GameConstants.Progression.MaxMergeMaterials)
		local mergeHolder: Frame = New("Frame", {
			Name = "MergeRow",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 52),
			LayoutOrder = 20,
		}, extra)
		local merge: PixelComponents.ButtonHandle
		merge = PixelComponents.PixelButton(mergeHolder, {
			Text = if usable > 0 then `FUNDIR {usable} CÓPIA(S) LIVRE(S)` else "SEM CÓPIAS LIVRES PARA FUNDIR",
			Variant = "Secondary",
			Size = UDim2.fromScale(1, 1),
			TextSize = TextSize.Small,
			OnClick = function()
				local picked: { string } = {}
				for index = 1, usable do
					table.insert(picked, materials[index])
				end
				PixelComponents.Confirm({
					Title = "Fundir cópias?",
					Body = `{usable} cópia(s) de {def.Name} serão consumidas para o Awakening. Isso não pode ser desfeito.`,
					ConfirmText = "Fundir",
					Danger = true,
					OnConfirm = function()
						Requests.Run(merge, function()
							return NetworkClient.MergeDuplicates(instance.Uid, picked)
						end, nil, nil)
					end,
				})
			end,
		})
		merge:SetEnabled(usable > 0)

		-- DESPERTAR dourado se elegível; senão barra com o progresso geral. Fica na área rolável (Extra)
		-- logo abaixo das barras de evolução, para o rodapé fixo (UPAR/EQUIPAR) ocupar pouco no celular.
		local row: Frame = New("Frame", {
			Name = "AwakenRow",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, ROW_HEIGHT),
			LayoutOrder = 30,
		}, extra)
		if progress.Eligible then
			local awaken: PixelComponents.ButtonHandle
			awaken = PixelComponents.PixelButton(row, {
				Text = "DESPERTAR",
				Variant = "Primary",
				Size = UDim2.fromScale(1, 1),
				TextSize = TextSize.Body,
				OnClick = function()
					Requests.Run(awaken, function()
						return NetworkClient.AwakenHero(entry.Uid)
					end, nil, nil)
				end,
			})
		else
			local percent = math.floor(progress.Overall * 100)
			local barHolder: Frame = New("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
			}, row)
			local bar = PixelComponents.AnimatedBar(barHolder, {
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.fromScale(0, 0.5),
				Size = UDim2.new(1, 0, 0, 38),
				Color = Color.Brass,
				ShowText = true,
				TextSize = TextSize.Small,
			})
			bar:SetValue(progress.Overall, true)
			bar:SetText(`DESPERTAR {percent}% - falta {table.concat(progress.Missing, ", ")}`)
		end
	end

	-- ------------------------------------------------------------------
	-- Redesenho
	-- ------------------------------------------------------------------

	local function entryFor(uid: string?): UnitBrowser.Entry?
		if uid == nil then
			return nil
		end
		local handle = browser
		if handle == nil then
			return nil
		end
		for _, entry in handle.All() do
			if entry.Uid == uid then
				return entry
			end
		end
		return nil
	end

	local function drawUnit()
		local profile = StateController.GetProfile()
		local handle = browser
		if handle == nil then
			return
		end
		local entry = entryFor(selectedUid)
		if not BagLogic.SelectionFitsTab(entry, tab) then
			entry = nil
		end
		selectedUid =
			BagLogic.ReconcileSelection(if entry ~= nil then selectedUid else nil, handle.Visible(), handle.All())
		entry = entryFor(selectedUid)
		handle:SetSelected(selectedUid)
		currentInspector:ClearFooter()
		if entry == nil then
			currentInspector:ShowEmpty("Escolha uma unidade da coleção para ver os detalhes e melhorar.")
			return
		end
		if entry.Kind == "Hero" then
			local instance = profile.Inventory.Heroes[entry.Uid]
			local model = if instance ~= nil then UnitInspector.HeroModel(instance) else nil
			if instance == nil or model == nil then
				currentInspector:ShowEmpty("Unidade não encontrada.")
				return
			end
			currentInspector:Show(model)
			addUpgradeRow(
				instance.Uid,
				instance.Level,
				CombatMath.MaxHeroLevel(instance.Awakened),
				function(levels: number): number
					return CombatMath.HeroLevelGoldCostRange(instance.Level, levels)
				end,
				function(uid: string, levels: number): Types.Response<any>
					return NetworkClient.LevelUpHero(uid, levels)
				end
			)
			addAwakening(instance, entry)
			addManageRow(entry, 3)
		else
			local instance = profile.Inventory.Pets[entry.Uid]
			local model = if instance ~= nil then UnitInspector.PetModel(instance) else nil
			if instance == nil or model == nil then
				currentInspector:ShowEmpty("Unidade não encontrada.")
				return
			end
			currentInspector:Show(model)
			addUpgradeRow(
				instance.Uid,
				instance.Level,
				GameConstants.Progression.MaxPetLevel,
				function(levels: number): number
					return CombatMath.PetLevelGoldCostRange(instance.Level, levels)
				end,
				function(uid: string, levels: number): Types.Response<any>
					return NetworkClient.LevelUpPet(uid, levels)
				end
			)
			addManageRow(entry, 2)
		end
	end

	local function drawItem()
		currentInspector:ClearFooter()
		for _, info in BagLogic.Items do
			if info.Id == selectedItem then
				currentInspector:ShowItem(info, Format.Number(itemAmount(info.Id)))
				return
			end
		end
		currentInspector:ShowEmpty("Escolha uma moeda ou item para ver os detalhes.")
	end

	local function updateTabLabels()
		local handle = browser
		local counts: BagLogic.Counts = { All = 0, Hero = 0, Pet = 0 }
		if handle ~= nil then
			counts = BagLogic.Counts(UnitBrowser.CollectAll(StateController.GetProfile()))
		end
		for _, rawId in TAB_ORDER do
			local id: TabId = rawId :: any
			local button = tabButtons[id]
			button:SetText(BagLogic.TabLabel(id, counts, Viewport.IsCompact()))
			button:SetVariant(if id == tab then "Primary" else "Ghost")
		end
	end

	trove:Add(Viewport.Changed:Connect(function()
		applyColumns()
		tabRow.Size = UDim2.new(1, 0, 0, math.max(TAB_HEIGHT, Viewport.MinTouch()))
		updateTabLabels()
		for _, rawId in TAB_ORDER do
			local weights = if Viewport.IsCompact() then TAB_WEIGHTS_COMPACT else TAB_WEIGHTS
			tabButtons[rawId].Button.Size =
				UDim2.new(weights[rawId] or 0.2, -TAB_GAP * (#TAB_ORDER - 1) / #TAB_ORDER, 1, 0)
		end
	end))

	local function showHosts()
		unitHost.Visible = BagLogic.TabListsUnits(tab)
		itemHost.Visible = tab == "Items"
		gearHost.Visible = tab == "Gear"
	end

	redraw = function()
		updateTabLabels()
		showHosts()
		if BagLogic.TabListsUnits(tab) then
			local handle = browser
			if handle ~= nil then
				handle:Refresh()
			end
			drawUnit()
		elseif tab == "Items" then
			local grid = itemGrid
			if grid ~= nil then
				grid:SetItems(BagLogic.Items, true)
			end
			drawItem()
		else
			currentInspector:ClearFooter()
			currentInspector:ShowEmpty("Equipamentos e Crests chegam na Etapa 2.")
		end
	end

	selectTab = function(id: TabId)
		if tab == id then
			return
		end
		tab = id
		local handle = browser
		if handle ~= nil and BagLogic.TabListsUnits(id) then
			handle:SetKind(if id == "Hero" then "Hero" elseif id == "Pet" then "Pet" else "All")
		end
		redraw()
	end

	openHook = function()
		local requested = PanelHints.ConsumeForgeUid()
		if requested == nil then
			return
		end
		selectedUid = requested
		local isPet = StateController.GetProfile().Inventory.Pets[requested] ~= nil
		tab = if isPet then "Pet" else "Hero"
		local handle = browser
		if handle ~= nil then
			handle:SetKind(tab :: "Hero" | "Pet")
		end
	end
	trove:Add(function()
		openHook = nil
		local grid = itemGrid
		itemGrid = nil
		if grid ~= nil then
			grid:Destroy()
		end
	end)
	base = PanelBase.new(trove, {
		Sections = { "Inventory", "Currencies", "Team", "Titles" },
		Redraw = redraw,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "Forge",
	Title = "BAG",
	Mount = mount,
	OnOpen = function()
		local handle = base
		local hook = openHook
		if hook ~= nil then
			hook()
		end
		if handle ~= nil then
			handle.Invalidate()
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
