--!strict
--[[
	UnitBrowser.luau — Coleção de heróis/pets: busca, filtros e grade de tiles (Agente 5).

	Barra de busca por nome ("Buscar...") + pills compactos (Raridade, Elemento, Papel, ordenação) + grade
	de tiles quadrados (UnitTile). Usado pelos painéis de Time (HEROES) e BAG, para a interface ser a mesma.
	A lógica de busca/filtro/ordenação vive em BagLogic (pura e testada). Os pills ciclam entre as opções:
	funcionam por toque e gamepad, sem menus suspensos nem hover. O TextBox de busca não dispara atalhos
	porque o HUD só aceita ações de teclado quando nenhum TextBox está focado (InputGate).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local BagLogic = require("./BagLogic")
local UnitGrid = require("./UnitGrid")
local UnitTile = require("./UnitTile")
local Lookup = require("./Lookup")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

export type Kind = BagLogic.Kind
export type BrowseKind = "All" | "Hero" | "Pet"
export type Entry = BagLogic.Entry

export type Options = {
	Kind: BrowseKind,
	-- Cada entrada vira um UnitTile; o painel decide o clique.
	OnSelect: (entry: Entry) -> (),
	SelectedUid: () -> string?,
	-- Filtro extra opcional (ex.: esconder o que já está no time).
	Accept: ((entry: Entry) -> boolean)?,
	Size: UDim2?,
	Position: UDim2?,
	-- true: o pai tem UIListLayout e o navegador ocupa o espaço restante (UIFlexItem).
	Flex: boolean?,
	LayoutOrder: number?,
	MinCell: number?,
	EmptyText: string?,
}

export type Handle = {
	Root: Frame,
	-- Reconstrói a lista com o perfil atual (preserva página e rolagem).
	Refresh: (self: Handle) -> (),
	SetKind: (self: Handle, kind: BrowseKind) -> (),
	-- Só atualiza o destaque dos tiles vivos (sem reconstruir a grade).
	SetSelected: (self: Handle, uid: string?) -> (),
	Visible: () -> { Entry },
	-- Todas as unidades do tipo atual, sem filtro (para contadores e seleção).
	All: () -> { Entry },
}

local New = PixelComponents.New

local SEARCH_DEBOUNCE_SECONDS = 0.15
local SEARCH_WIDTH = 130
local PILL_HEIGHT = 44

local ELEMENTS: { string } = { "Fire", "Water", "Nature", "Light", "Dark" }
local ROLES: { string } = { "Tank", "DPS", "Support" }

local UnitBrowser = {}

local function equippedSet(profile: Types.ClientProfileView): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for _, uid in profile.Team.HeroUids do
		if uid ~= "" then
			set[uid] = true
		end
	end
	if profile.Team.PetUid ~= "" then
		set[profile.Team.PetUid] = true
	end
	return set
end

-- Todas as unidades do tipo, já com cópias (mesmo DefId) e flags do time.
function UnitBrowser.Collect(profile: Types.ClientProfileView, kind: Kind): { Entry }
	local equipped = equippedSet(profile)
	local entries: { Entry } = {}
	local copies: { [string]: number } = {}
	if kind == "Hero" then
		for _, instance in profile.Inventory.Heroes do
			copies[instance.HeroId] = (copies[instance.HeroId] or 0) + 1
		end
		for uid, instance in profile.Inventory.Heroes do
			local def = HeroCatalog.ById[instance.HeroId]
			if def ~= nil then
				table.insert(entries, {
					Uid = uid,
					Kind = "Hero",
					DefId = def.Id,
					Rarity = def.Rarity :: string,
					RarityRank = Lookup.RarityRank(def.Rarity :: string),
					Element = def.Element :: string,
					Role = def.Role :: string,
					Name = def.Name,
					Level = instance.Level,
					Copies = copies[def.Id] - 1,
					Locked = instance.Locked,
					Awakened = instance.Awakened,
					Shiny = false,
					Equipped = equipped[uid] == true,
				})
			end
		end
	else
		for _, instance in profile.Inventory.Pets do
			copies[instance.PetId] = (copies[instance.PetId] or 0) + 1
		end
		for uid, instance in profile.Inventory.Pets do
			local def = PetCatalog.ById[instance.PetId]
			if def ~= nil then
				table.insert(entries, {
					Uid = uid,
					Kind = "Pet",
					DefId = def.Id,
					Rarity = def.Rarity :: string,
					RarityRank = Lookup.RarityRank(def.Rarity :: string),
					Element = def.Element :: string,
					Role = "",
					Name = def.Name,
					Level = instance.Level,
					Copies = copies[def.Id] - 1,
					Locked = instance.Locked,
					Awakened = false,
					Shiny = instance.IsShiny,
					Equipped = equipped[uid] == true,
				})
			end
		end
	end
	return entries
end

-- Heróis e pets juntos (aba TUDO e contadores).
function UnitBrowser.CollectAll(profile: Types.ClientProfileView): { Entry }
	local entries = UnitBrowser.Collect(profile, "Hero")
	for _, entry in UnitBrowser.Collect(profile, "Pet") do
		table.insert(entries, entry)
	end
	return entries
end

function UnitBrowser.CollectFor(profile: Types.ClientProfileView, kind: BrowseKind): { Entry }
	if kind == "All" then
		return UnitBrowser.CollectAll(profile)
	end
	return UnitBrowser.Collect(profile, kind)
end

function UnitBrowser.new(parent: Instance, trove: Trove.Trove, options: Options): Handle
	local kind: BrowseKind = options.Kind
	local query = ""
	local elementFilter: string? = nil
	local roleFilter: string? = nil
	local rarityFilter: string? = nil
	local sortId = "Rarity"
	local visible: { Entry } = {}
	local everything: { Entry } = {}
	local tiles: { [string]: UnitTile.TileHandle } = {}
	local lastSignature = ""
	local searchThread: thread? = nil
	local rarities: { string } = GameConstants.Rarity.Order :: any
	local selectedUidFn = options.SelectedUid

	local root: Frame = New("Frame", {
		Name = "UnitBrowser",
		BackgroundTransparency = 1,
		Size = options.Size or UDim2.fromScale(1, 1),
		Position = options.Position or UDim2.fromOffset(0, 0),
		LayoutOrder = options.LayoutOrder or 0,
	}, parent)
	if options.Flex == true then
		New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, root)
	end
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, root)

	-- Linha única; se faltar largura (celular) rola na horizontal em vez de quebrar em duas linhas.
	local bar: ScrollingFrame = New("ScrollingFrame", {
		Name = "Toolbar",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, PILL_HEIGHT + 10),
		CanvasSize = UDim2.fromScale(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.X,
		ScrollingDirection = Enum.ScrollingDirection.X,
		ScrollBarThickness = 4,
		LayoutOrder = 1,
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, bar)

	-- Busca por nome.
	local searchFrame = PixelComponents.PixelFrame(bar, {
		Style = "Inset",
		Name = "Search",
		Size = UDim2.fromOffset(SEARCH_WIDTH, PILL_HEIGHT),
		LayoutOrder = 1,
	})
	local searchBox: TextBox = New("TextBox", {
		Name = "SearchInput",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, -16, 1, 0),
		Position = UDim2.fromOffset(8, 0),
		PlaceholderText = "Buscar...",
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = Theme.TextSize.Small,
		TextTruncate = Enum.TextTruncate.AtEnd,
		SelectionImageObject = Theme.SelectionImage(),
	}, searchFrame.Content)
	Theme.Tagged(searchBox, Theme.Tag.Input)

	local pager: UnitGrid.GridHandle? = nil
	local rebuild: (keepPage: boolean, onlyIfChanged: boolean?) -> ()

	local function pill(text: string, width: number, order: number, onClick: () -> ()): PixelComponents.ButtonHandle
		local handle = PixelComponents.PixelButton(bar, {
			Text = text,
			Variant = "Ghost",
			Size = UDim2.fromOffset(width, PILL_HEIGHT),
			LayoutOrder = order,
			TextSize = Theme.TextSize.Small,
			OnClick = onClick,
		})
		handle.Label.TextWrapped = false
		return handle
	end

	local rarityButton: PixelComponents.ButtonHandle
	local elementButton: PixelComponents.ButtonHandle
	local roleButton: PixelComponents.ButtonHandle
	local sortButton: PixelComponents.ButtonHandle

	local function updateLabels()
		local compact = Viewport.IsCompact()
		-- Alvo de toque mínimo cresce em unidades de design quando a escala cai (celular).
		local pillHeight = math.max(PILL_HEIGHT, Viewport.MinTouch())
		bar.Size = UDim2.new(1, 0, 0, pillHeight + 10)
		rarityButton:SetText(if rarityFilter ~= nil then Lookup.RarityName(rarityFilter) else "Raridade")
		rarityButton:SetVariant(if rarityFilter ~= nil then "Primary" else "Ghost")
		elementButton:SetText(if elementFilter ~= nil then Lookup.ElementName(elementFilter) else "Elemento")
		elementButton:SetVariant(if elementFilter ~= nil then "Primary" else "Ghost")
		roleButton:SetText(if roleFilter ~= nil then Lookup.RoleName(roleFilter) else "Papel")
		roleButton:SetVariant(if roleFilter ~= nil then "Primary" else "Ghost")
		sortButton:SetText(BagLogic.SortShortLabel(sortId))
		sortButton:SetVariant("Secondary")
		roleButton.Button.Visible = kind ~= "Pet"
		-- Larguras fixas que cabem o texto numa linha (o texto do botão não quebra).
		rarityButton.Button.Size = UDim2.fromOffset(if compact then 100 else 104, pillHeight)
		elementButton.Button.Size = UDim2.fromOffset(if compact then 108 else 112, pillHeight)
		roleButton.Button.Size = UDim2.fromOffset(if compact then 76 else 80, pillHeight)
		sortButton.Button.Size = UDim2.fromOffset(if compact then 92 else 96, pillHeight)
		searchFrame.Root.Size = UDim2.fromOffset(if compact then 120 else SEARCH_WIDTH, pillHeight)
	end

	rarityButton = pill("Raridade", 124, 2, function()
		rarityFilter = BagLogic.Cycle(rarities, rarityFilter)
		updateLabels()
		rebuild(false)
	end)
	elementButton = pill("Elemento", 124, 3, function()
		elementFilter = BagLogic.Cycle(ELEMENTS, elementFilter)
		updateLabels()
		rebuild(false)
	end)
	roleButton = pill("Papel", 104, 4, function()
		roleFilter = BagLogic.Cycle(ROLES, roleFilter)
		updateLabels()
		rebuild(false)
	end)
	sortButton = pill("", 220, 5, function()
		sortId = BagLogic.NextSort(sortId)
		updateLabels()
		rebuild(false)
	end)
	updateLabels()
	trove:Add(Viewport.Changed:Connect(updateLabels))

	trove:Connect(searchBox:GetPropertyChangedSignal("Text"), function()
		if searchThread ~= nil then
			task.cancel(searchThread)
			searchThread = nil
		end
		searchThread = task.delay(SEARCH_DEBOUNCE_SECONDS, function()
			searchThread = nil
			query = searchBox.Text
			rebuild(false)
		end)
	end)

	local function applySelection()
		local uid = selectedUidFn()
		for tileUid, tile in tiles do
			tile:SetSelected(tileUid == uid)
		end
	end

	rebuild = function(keepPage: boolean, onlyIfChanged: boolean?)
		local view = StateController.GetProfile()
		everything = UnitBrowser.CollectFor(view, kind)
		local signature = `{kind}#{BagLogic.Signature(everything)}`
		if onlyIfChanged == true and signature == lastSignature then
			return
		end
		lastSignature = signature
		local state: BagLogic.FilterState = {
			Query = query,
			Element = elementFilter,
			Role = if kind == "Pet" then nil else roleFilter,
			Rarity = rarityFilter,
			Kind = if kind == "All" then nil else kind,
		}
		local result = BagLogic.Filter(everything, state, options.Accept)
		BagLogic.Sort(result, sortId)
		visible = result
		local current = pager
		if current ~= nil then
			current:SetItems(result, keepPage)
		end
	end

	pager = UnitGrid.new(root, {
		MinCell = options.MinCell,
		EmptyText = options.EmptyText or "Nada por aqui. Ajuste a busca ou faça Invocações para conseguir unidades.",
		Size = UDim2.fromScale(1, 0),
		LayoutOrder = 2,
		Render = function(item: any, holder: Frame, tileTrove: Trove.Trove)
			local entry = item :: Entry
			local tile = UnitTile.new(holder, {
				Kind = entry.Kind,
				DefId = entry.DefId,
				Rarity = entry.Rarity,
				RarityRank = entry.RarityRank,
				Level = entry.Level,
				Copies = entry.Copies,
				Locked = entry.Locked,
				Equipped = entry.Equipped,
				Awakened = entry.Awakened,
				Shiny = entry.Shiny,
				Selected = selectedUidFn() == entry.Uid,
				Name = "Tile_" .. entry.Uid,
				OnClick = function()
					options.OnSelect(entry)
				end,
			})
			tiles[entry.Uid] = tile
			tileTrove:Add(function()
				tiles[entry.Uid] = nil
				tile:Destroy()
			end)
		end,
	})
	local gridHandle = pager
	if gridHandle ~= nil then
		New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, gridHandle.Root)
	end
	trove:Add(function()
		if searchThread ~= nil then
			task.cancel(searchThread)
			searchThread = nil
		end
		local current = pager
		pager = nil
		if current ~= nil then
			current:Destroy()
		end
	end)

	updateLabels()
	rebuild(false)

	return {
		Root = root,
		Refresh = function(_self: Handle)
			rebuild(true, true)
		end,
		SetKind = function(_self: Handle, newKind: BrowseKind)
			if kind == newKind then
				return
			end
			kind = newKind
			roleFilter = nil
			updateLabels()
			rebuild(false)
		end,
		SetSelected = function(_self: Handle, _uid: string?)
			applySelection()
		end,
		Visible = function()
			return visible
		end,
		All = function()
			return everything
		end,
	}
end

return UnitBrowser
