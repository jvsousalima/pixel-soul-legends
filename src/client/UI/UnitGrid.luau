--!strict
--[[
	UnitGrid.luau — Grade paginada de tiles quadrados, responsiva (Agente 5).

	O lado do tile e o número de colunas saem da largura real do painel (BagLogic.GridMetrics): no PC cabem
	mais colunas, no celular menos e maiores. No máximo `colunas * linhas` tiles vivos por página (cada
	sprite custa dezenas de Frames). Refresh preserva a rolagem para a seleção não pular a grade.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local PixelComponents = require("./PixelComponents")
local BagLogic = require("./BagLogic")
local LayoutMath = require("./LayoutMath")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

export type GridOptions = {
	-- Desenha um item dentro do `holder` (quadrado). Tudo que criar entra no `trove` da página.
	Render: (item: any, holder: Frame, trove: Trove.Trove) -> (),
	MinCell: number?,
	Gap: number?,
	MaxColumns: number?,
	Rows: number?,
	EmptyText: string?,
	Size: UDim2?,
	Position: UDim2?,
	LayoutOrder: number?,
}

export type GridHandle = {
	Root: Frame,
	SetItems: (self: GridHandle, items: { any }, keepPage: boolean?) -> (),
	-- Redesenha a página atual preservando a rolagem.
	Refresh: (self: GridHandle) -> (),
	Page: (self: GridHandle) -> number,
	Destroy: (self: GridHandle) -> (),
}

local New = PixelComponents.New

local DEFAULT_MIN_CELL = 92
local DEFAULT_GAP = 8
local DEFAULT_MAX_COLUMNS = 6
local DEFAULT_ROWS = 4
local FALLBACK_WIDTH = 560
local SCROLLBAR_ROOM = 14

local UnitGrid = {}

function UnitGrid.new(parent: Instance?, options: GridOptions): GridHandle
	local minCell = options.MinCell or DEFAULT_MIN_CELL
	local gap = options.Gap or DEFAULT_GAP
	local maxColumns = options.MaxColumns or DEFAULT_MAX_COLUMNS
	local rows = options.Rows or DEFAULT_ROWS
	local items: { any } = {}
	local page = 1
	local columns = 0
	local pageTrove = Trove.new()
	local barHeight = math.max(56, Viewport.MinTouch() + 8)
	local destroyed = false

	local root: Frame = New("Frame", {
		Name = "UnitGrid",
		BackgroundTransparency = 1,
		Size = options.Size or UDim2.fromScale(1, 1),
		Position = options.Position or UDim2.fromOffset(0, 0),
		LayoutOrder = options.LayoutOrder or 0,
	})
	local scrollHandle = PixelComponents.ScrollArea(root, {
		Name = "Grid",
		Size = UDim2.new(1, 0, 1, -barHeight),
	})
	scrollHandle.List:Destroy()
	local scroll = scrollHandle.Scroll
	local layout: UIGridLayout = New("UIGridLayout", {
		CellSize = UDim2.fromOffset(minCell, minCell),
		CellPadding = UDim2.fromOffset(gap, gap),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Left,
	}, scroll)

	local emptyHolder: Frame = New("Frame", {
		Name = "Empty",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, -barHeight),
		Visible = false,
	}, root)
	PixelComponents.EmptyState(emptyHolder, options.EmptyText or "Nada por aqui ainda.", "Question").Position =
		UDim2.fromScale(0, 0.2)

	local bar: Frame = New("Frame", {
		Name = "Bar",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, barHeight - 4),
	}, root)
	local pageLabel = PixelComponents.Label(bar, "1/1", "Number", {
		Size = UDim2.fromScale(1, 1),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
	})
	local rebuild: (keepScroll: boolean) -> ()
	local previous = PixelComponents.PixelButton(bar, {
		Text = "<",
		Variant = "Ghost",
		Size = UDim2.fromOffset(88, 48),
		OnClick = function()
			page -= 1
			rebuild(false)
		end,
	})
	local nextButton = PixelComponents.PixelButton(bar, {
		Text = ">",
		Variant = "Ghost",
		Size = UDim2.fromOffset(88, 48),
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		OnClick = function()
			page += 1
			rebuild(false)
		end,
	})

	local function measure(): (number, number)
		local pixels = scroll.AbsoluteSize.X
		local width = if pixels > 0 then pixels / math.max(Viewport.Scale(), 0.01) - SCROLLBAR_ROOM else FALLBACK_WIDTH
		return BagLogic.GridMetrics(width, minCell, gap, maxColumns)
	end

	rebuild = function(keepScroll: boolean)
		if destroyed then
			return
		end
		local newColumns, cell = measure()
		columns = newColumns
		layout.CellSize = UDim2.fromOffset(cell, cell)
		local pageSize = BagLogic.PageSize(columns, rows)
		local pages = LayoutMath.PageCount(#items, pageSize)
		page = math.clamp(page, 1, pages)
		local savedScroll = scroll.CanvasPosition
		pageTrove:Clean()
		for _, child in scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		local first = (page - 1) * pageSize + 1
		local last = math.min(#items, first + pageSize - 1)
		for index = first, last do
			local holder: Frame = New("Frame", {
				Name = "Cell",
				BackgroundTransparency = 1,
				LayoutOrder = index,
			}, scroll)
			options.Render(items[index], holder, pageTrove)
		end
		local empty = #items == 0
		emptyHolder.Visible = empty
		scroll.Visible = not empty
		bar.Visible = pages > 1
		scroll.Size = if pages > 1 then UDim2.new(1, 0, 1, -barHeight) else UDim2.fromScale(1, 1)
		pageLabel.Text = `{page}/{pages}`
		previous:SetEnabled(page > 1)
		nextButton:SetEnabled(page < pages)
		if keepScroll then
			task.defer(function()
				if not destroyed then
					scroll.CanvasPosition = savedScroll
				end
			end)
		else
			scroll.CanvasPosition = Vector2.zero
		end
	end

	-- Largura mudou (painel abriu, janela redimensionada): só redesenha se o número de colunas mudou.
	local resizeQueued = false
	scroll:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if resizeQueued or destroyed then
			return
		end
		resizeQueued = true
		task.defer(function()
			resizeQueued = false
			if destroyed then
				return
			end
			local newColumns = measure()
			if newColumns ~= columns then
				rebuild(true)
			end
		end)
	end)

	rebuild(false)
	root.Parent = parent

	return {
		Root = root,
		SetItems = function(_self: GridHandle, newItems: { any }, keepPage: boolean?)
			items = newItems
			if keepPage ~= true then
				page = 1
			end
			rebuild(keepPage == true)
		end,
		Refresh = function(_self: GridHandle)
			rebuild(true)
		end,
		Page = function(_self: GridHandle)
			return page
		end,
		Destroy = function(_self: GridHandle)
			destroyed = true
			pageTrove:Destroy()
			root:Destroy()
		end,
	}
end

return UnitGrid
