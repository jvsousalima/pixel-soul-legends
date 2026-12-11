--!strict
--[[
	TradeInventoryGrid.luau — Grade filtrável dos itens do jogador (Agente 5, Wave 4).

	Usada pela Troca ("SEUS ITENS") e pela aba VENDER do Leilão. Filtro por tipo (abas), itens negociáveis
	primeiro, bloqueados apagados com o motivo e paginação "VER MAIS" (cada tile carrega sprite: no máximo
	PageSize vivos por vez). O dono decide o que o toque faz (OnTap) e quais itens aparecem marcados.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local PixelComponents = require("./PixelComponents")
local ModesWidgets = require("./ModesWidgets")
local TradeItemRow = require("./TradeItemRow")
local TradeLogic = require("./TradeLogic")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local PAGE_SIZE = 24

export type Config = {
	Name: string,
	Title: string,
	Order: number,
	GetItems: () -> { TradeLogic.Item },
	IsMarked: (item: TradeLogic.Item) -> boolean,
	MarkedBadge: string?,
	OnTap: (item: TradeLogic.Item) -> (),
	EmptyText: string,
}

export type Handle = {
	Root: Frame,
	Refresh: () -> (),
}

local TradeInventoryGrid = {}

function TradeInventoryGrid.Build(parent: Instance, trove: Trove.Trove, config: Config): Handle
	local card = ModesWidgets.AutoCard(parent, config.Order, Color.Teal)
	card.Name = config.Name
	ModesWidgets.Text(card, config.Title, "Title", 1, Color.TealHi, TextSize.Body)
	local kind = ""
	local limit = PAGE_SIZE
	local refresh: () -> ()

	local tabSpecs: { PixelComponents.TabSpec } = {}
	for _, filter in TradeLogic.KindFilters do
		table.insert(tabSpecs, { Id = if filter.Id == "" then "All" else filter.Id, Text = filter.Text })
	end
	local tabs = PixelComponents.Tabs(card, {
		Tabs = tabSpecs,
		Initial = "All",
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		LayoutOrder = 2,
		OnSelect = function(id: string)
			kind = if id == "All" then "" else id
			limit = PAGE_SIZE
			refresh()
		end,
	})
	local countLabel = ModesWidgets.Text(card, "", "Muted", 3, nil, TextSize.Small)
	local grid: Frame = New("Frame", {
		Name = "Grid",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 4,
	}, card)
	local cellHeight = TradeItemRow.Height()
	New("UIGridLayout", {
		CellSize = if Viewport.IsCompact() then UDim2.new(1, 0, 0, cellHeight) else UDim2.new(0.5, -4, 0, cellHeight),
		CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)
	local moreHolder: Frame = New("Frame", {
		Name = "MoreHolder",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 5,
	}, card)
	local more = PixelComponents.PixelButton(moreHolder, {
		Text = "VER MAIS",
		Variant = "Ghost",
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			limit += PAGE_SIZE
			refresh()
		end,
	})
	PixelComponents.FitText(more.Label, TextSize.Body, 10)

	refresh = function()
		ModesWidgets.Clear(grid)
		local filtered = TradeLogic.FilterItems(config.GetItems(), { Kind = kind, Rarity = "", TradableOnly = false })
		local shown = math.min(#filtered, limit)
		countLabel.Text = if #filtered == 0
			then config.EmptyText
			else `{TradeLogic.CountTradable(filtered)} negociáveis de {#filtered}. Itens apagados estão bloqueados.`
		for index = 1, shown do
			local item = filtered[index]
			local marked = config.IsMarked(item)
			TradeItemRow.Build(grid, item, {
				Order = index,
				Selected = marked,
				Badge = if marked then config.MarkedBadge else nil,
				OnClick = function()
					config.OnTap(item)
				end,
			})
		end
		moreHolder.Visible = #filtered > shown
	end
	trove:Add(function()
		tabs.Root:Destroy()
	end)
	return { Root = card, Refresh = refresh }
end

return TradeInventoryGrid
