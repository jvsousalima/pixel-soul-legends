--!strict
--[[
	UnitBrowser.luau — Coleção de heróis/pets com filtros e ordenação (Agente 5).

	Filtros por elemento, papel (só heróis) e raridade, ordenação, paginação (no máximo ~30 cards vivos).
	Usado pelos painéis de Time e Forja. Os filtros são botões que ciclam entre as opções: funcionam por
	toque e gamepad, sem menus suspensos nem hover.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Lookup = require("./Lookup")
local Viewport = require("./Viewport")

export type Kind = "Hero" | "Pet"

export type Entry = {
	Uid: string,
	Kind: Kind,
	DefId: string,
	Rarity: string,
	Element: string,
	Role: string,
	Name: string,
	Level: number,
	Copies: number,
	Locked: boolean,
	Awakened: boolean,
	Shiny: boolean,
	Equipped: boolean,
}

export type Options = {
	Kind: Kind,
	-- Cada entrada vira um UnitCard; o painel decide o clique.
	OnSelect: (entry: Entry) -> (),
	SelectedUid: () -> string?,
	-- Filtro extra opcional (ex.: esconder o que já está no time).
	Accept: ((entry: Entry) -> boolean)?,
	Size: UDim2?,
	Position: UDim2?,
	-- true: o pai tem UIListLayout e o navegador ocupa o espaço restante (UIFlexItem).
	Flex: boolean?,
	LayoutOrder: number?,
	PageSize: number?,
	EmptyText: string?,
}

export type Handle = {
	Root: Frame,
	Refresh: (self: Handle) -> (),
	SetKind: (self: Handle, kind: Kind) -> (),
	Visible: () -> { Entry },
}

local New = PixelComponents.New
local FILTER_HEIGHT = 52

local SORTS: { { Id: string, Text: string } } = {
	{ Id = "Rarity", Text = "Raridade" },
	{ Id = "Level", Text = "Nível" },
	{ Id = "Name", Text = "Nome" },
}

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

local function sortEntries(entries: { Entry }, sortId: string)
	table.sort(entries, function(a: Entry, b: Entry): boolean
		if sortId == "Level" and a.Level ~= b.Level then
			return a.Level > b.Level
		end
		if sortId == "Name" and a.Name ~= b.Name then
			return a.Name < b.Name
		end
		local rankA = Lookup.RarityRank(a.Rarity)
		local rankB = Lookup.RarityRank(b.Rarity)
		if rankA ~= rankB then
			return rankA > rankB
		end
		if a.Level ~= b.Level then
			return a.Level > b.Level
		end
		if a.Name ~= b.Name then
			return a.Name < b.Name
		end
		return a.Uid < b.Uid
	end)
end

function UnitBrowser.new(parent: Instance, trove: Trove.Trove, options: Options): Handle
	local kind: Kind = options.Kind
	local elementFilter = 0 -- 0 = todos; senão índice em ELEMENTS
	local roleFilter = 0
	local rarityFilter = 0
	local sortIndex = 1
	local visible: { Entry } = {}
	local elements: { string } = { "Fire", "Water", "Nature", "Light", "Dark" }
	local roles: { string } = { "Tank", "DPS", "Support" }
	local rarities: { string } = GameConstants.Rarity.Order :: any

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

	local bar: Frame = New("Frame", {
		Name = "Filters",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, FILTER_HEIGHT),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Wraps = true,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, bar)

	local pager: PixelComponents.PagerHandle? = nil
	local handle: Handle
	local selectedUidFn = options.SelectedUid

	local function rebuild(keepPage: boolean)
		local view = StateController.GetProfile()
		local all = UnitBrowser.Collect(view, kind)
		local result: { Entry } = {}
		for _, entry in all do
			local pass = true
			if elementFilter > 0 and entry.Element ~= elements[elementFilter] then
				pass = false
			end
			if roleFilter > 0 and kind == "Hero" and entry.Role ~= roles[roleFilter] then
				pass = false
			end
			if rarityFilter > 0 and entry.Rarity ~= rarities[rarityFilter] then
				pass = false
			end
			local accept = options.Accept
			if pass and accept ~= nil and not accept(entry) then
				pass = false
			end
			if pass then
				table.insert(result, entry)
			end
		end
		sortEntries(result, SORTS[sortIndex].Id)
		visible = result
		local current = pager
		if current ~= nil then
			current:SetItems(result, keepPage)
		end
	end

	local elementButton: PixelComponents.ButtonHandle
	local roleButton: PixelComponents.ButtonHandle
	local rarityButton: PixelComponents.ButtonHandle
	local sortButton: PixelComponents.ButtonHandle

	local function updateLabels()
		-- Compacto: chips curtos numa fila só, para a grade de unidades ficar com a maior parte da altura.
		local compact = Viewport.IsCompact()
		elementButton:SetText(
			if elementFilter ~= 0
				then Lookup.ElementName(elements[elementFilter])
				elseif compact then "Elemento"
				else "Elemento: todos"
		)
		roleButton:SetText(
			if roleFilter ~= 0 then Lookup.RoleName(roles[roleFilter]) elseif compact then "Papel" else "Papel: todos"
		)
		rarityButton:SetText(
			if rarityFilter ~= 0
				then Lookup.RarityName(rarities[rarityFilter])
				elseif compact then "Raridade"
				else "Raridade: todas"
		)
		-- O prefixo evita confundir o chip de ordem com o filtro de raridade (ambos podem dizer "Raridade").
		sortButton:SetText(if compact then "Ord: " .. SORTS[sortIndex].Text else "Ordem: " .. SORTS[sortIndex].Text)
		roleButton.Button.Visible = kind == "Hero"
		local chipWidth = if compact then 128 else nil
		elementButton.Button.Size = UDim2.fromOffset(chipWidth or 200, 48)
		roleButton.Button.Size = UDim2.fromOffset(chipWidth or 170, 48)
		rarityButton.Button.Size = UDim2.fromOffset(chipWidth or 210, 48)
		sortButton.Button.Size = UDim2.fromOffset(chipWidth or 220, 48)
	end

	elementButton = PixelComponents.PixelButton(bar, {
		Text = "",
		Variant = "Ghost",
		Size = UDim2.fromOffset(200, 48),
		LayoutOrder = 1,
		OnClick = function()
			elementFilter = (elementFilter + 1) % (#elements + 1)
			updateLabels()
			rebuild(false)
		end,
	})
	roleButton = PixelComponents.PixelButton(bar, {
		Text = "",
		Variant = "Ghost",
		Size = UDim2.fromOffset(170, 48),
		LayoutOrder = 2,
		OnClick = function()
			roleFilter = (roleFilter + 1) % (#roles + 1)
			updateLabels()
			rebuild(false)
		end,
	})
	rarityButton = PixelComponents.PixelButton(bar, {
		Text = "",
		Variant = "Ghost",
		Size = UDim2.fromOffset(210, 48),
		LayoutOrder = 3,
		OnClick = function()
			rarityFilter = (rarityFilter + 1) % (#rarities + 1)
			updateLabels()
			rebuild(false)
		end,
	})
	sortButton = PixelComponents.PixelButton(bar, {
		Text = "",
		Variant = "Ghost",
		Size = UDim2.fromOffset(220, 48),
		LayoutOrder = 4,
		OnClick = function()
			sortIndex = sortIndex % #SORTS + 1
			updateLabels()
			rebuild(false)
		end,
	})

	updateLabels()
	trove:Add(Viewport.Changed:Connect(updateLabels))

	local cell = PixelComponents.UnitCardSize
	pager = PixelComponents.GridPager(root, {
		CellSize = cell,
		Gap = 8,
		PageSize = options.PageSize or 24,
		EmptyText = options.EmptyText or "Nada por aqui ainda. Faça Summons para conseguir unidades.",
		Size = UDim2.fromScale(1, 0),
		LayoutOrder = 2,
		Render = function(item: any, holder: Frame, cardTrove: Trove.Trove)
			local entry = item :: Entry
			local card = PixelComponents.UnitCard(holder, {
				DefId = entry.DefId,
				Kind = entry.Kind,
				Rarity = entry.Rarity,
				Element = entry.Element,
				Role = if entry.Role ~= "" then entry.Role else nil,
				Level = entry.Level,
				Count = if entry.Copies > 0 then entry.Copies else nil,
				Locked = entry.Locked,
				Equipped = entry.Equipped,
				Awakened = entry.Awakened,
				Shiny = entry.Shiny,
				Selected = selectedUidFn() == entry.Uid,
				OnClick = function()
					options.OnSelect(entry)
				end,
			})
			cardTrove:Add(function()
				card:Destroy()
			end)
		end,
	})
	local pagerRoot = pager
	if pagerRoot ~= nil then
		New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, pagerRoot.Root)
	end
	trove:Add(function()
		local current = pager
		if current ~= nil then
			current:Destroy()
		end
	end)

	updateLabels()
	rebuild(false)

	handle = {
		Root = root,
		Refresh = function()
			rebuild(true)
		end,
		SetKind = function(_self: Handle, newKind: Kind)
			if kind == newKind then
				return
			end
			kind = newKind
			roleFilter = 0
			updateLabels()
			rebuild(false)
		end,
		Visible = function()
			return visible
		end,
	}
	return handle
end

return UnitBrowser
