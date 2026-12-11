--!strict
--[[
	AuctionMarketTab.luau — Aba MERCADO da Casa de Leilões (Agente 5, Wave 4).

	Filtros por Tipo/Raridade/Ordem (botões que ciclam), paginação e cartões com COMPRAR (com confirmação).
	Cada busca é um pedido ao servidor (limite de buscas por minuto); mudar filtro volta à página 1.
	Resultado velho nunca sobrescreve um filtro mais novo.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local AuctionLogic = require("./AuctionLogic")
local AuctionStore = require("./AuctionStore")
local AuctionGate = require("./AuctionGate")
local AuctionListingCard = require("./AuctionListingCard")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local AuctionMarketTab = {}

function AuctionMarketTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "AuctionMarket",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "AuctionMarketScroll", Gap = 8 })
	local gateHolder: Frame = New("Frame", {
		Name = "Gate",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
	}, list.Scroll)
	New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8) }, gateHolder)

	local filterCard = ModesWidgets.AutoCard(list.Scroll, 2, Color.Teal)
	local filter = AuctionLogic.DefaultFilter()
	local shown = false
	local page: Types.AuctionPage? = nil
	local loadedKey = ""
	local pendingKey = ""
	local searching = false
	local failedText = ""
	local search: () -> ()
	local render: () -> ()

	local compact = Viewport.IsCompact()
	local filterRow: Frame
	if compact then
		filterRow = New("Frame", {
			Name = "Filters",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 1,
		}, filterCard)
		New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6) }, filterRow)
	else
		filterRow = ModesWidgets.Row(filterCard, 1, ModesWidgets.ButtonHeight())
	end
	local function filterButton(order: number, text: string, onClick: () -> ()): PixelComponents.ButtonHandle
		local size = if compact
			then UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight())
			else UDim2.new(1 / 3, -6, 0, ModesWidgets.ButtonHeight())
		local button = PixelComponents.PixelButton(filterRow, {
			Text = text,
			Variant = "Ghost",
			LayoutOrder = order,
			Size = size,
			OnClick = onClick,
		})
		PixelComponents.FitText(button.Label, TextSize.Small, 10)
		return button
	end
	local kindButton: PixelComponents.ButtonHandle
	local rarityButton: PixelComponents.ButtonHandle
	local sortButton: PixelComponents.ButtonHandle
	local function paintFilters()
		kindButton:SetText(AuctionLogic.KindText(filter.Kind))
		rarityButton:SetText(AuctionLogic.RarityText(filter.Rarity))
		sortButton:SetText(AuctionLogic.SortText(filter.Sort))
	end
	local function changeFilter(field: string, value: string)
		filter = AuctionLogic.WithFilter(filter, field, value)
		paintFilters()
		search()
	end
	kindButton = filterButton(1, "", function()
		changeFilter("Kind", AuctionLogic.NextOption(AuctionLogic.KindOptions, filter.Kind))
	end)
	rarityButton = filterButton(2, "", function()
		changeFilter("Rarity", AuctionLogic.NextOption(AuctionLogic.RarityOptions, filter.Rarity))
	end)
	sortButton = filterButton(3, "", function()
		changeFilter("Sort", AuctionLogic.NextOption(AuctionLogic.SortOptions, filter.Sort))
	end)
	paintFilters()

	local navRow = ModesWidgets.Row(filterCard, 2, ModesWidgets.ButtonHeight())
	local prevButton = ModesWidgets.SplitButton(navRow, 3, 1, "ANTERIOR", "Ghost", function()
		if filter.Page > 1 then
			filter.Page -= 1
			search()
		end
	end)
	local pageLabel = PixelComponents.Label(navRow, "Página 1", "Number", {
		LayoutOrder = 2,
		Size = UDim2.new(1 / 3, -6, 1, 0),
		AlignX = Enum.TextXAlignment.Center,
		TextSize = TextSize.Small,
	})
	local nextButton = ModesWidgets.SplitButton(navRow, 3, 3, "PRÓXIMA", "Ghost", function()
		filter.Page += 1
		search()
	end)
	PixelComponents.FitText(prevButton.Label, TextSize.Small, 10)
	PixelComponents.FitText(nextButton.Label, TextSize.Small, 10)
	local refreshButton = PixelComponents.PixelButton(filterCard, {
		Text = "ATUALIZAR",
		Variant = "Secondary",
		LayoutOrder = 3,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			loadedKey = ""
			search()
		end,
	})
	PixelComponents.FitText(refreshButton.Label, TextSize.Body, 10)

	local results: Frame = New("Frame", {
		Name = "Results",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 3,
	}, list.Scroll)
	New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8) }, results)

	local function paintNav()
		local data = page
		local state =
			AuctionLogic.PageState(filter.Page, data ~= nil and data.HasMore, GameConstants.Auction.MaxPages, searching)
		pageLabel.Text = state.Text
		prevButton:SetEnabled(state.CanPrev)
		nextButton:SetEnabled(state.CanNext)
	end

	render = function()
		if not shown then
			return
		end
		ModesWidgets.Clear(gateHolder)
		ModesWidgets.Clear(results)
		local open = AuctionGate.Render(gateHolder, 1)
		filterCard.Visible = open
		if not open then
			return
		end
		paintNav()
		if failedText ~= "" then
			ModesWidgets.StateBox(results, 1, failedText, "TENTAR DE NOVO", function()
				loadedKey = ""
				search()
			end)
			return
		end
		local data = page
		if data == nil then
			ModesWidgets.StateBox(results, 1, "Buscando anúncios...", nil, nil)
			return
		end
		local summary = ModesWidgets.AutoCard(results, 0, Color.Muted)
		ModesWidgets.Text(summary, AuctionLogic.ResultsText(#data.Listings, data.Page), "Muted", 1, nil, TextSize.Small)
		local now = StateController.ServerNow()
		local shards = StateController.GetProfile().Currencies.MarketShards
		local resaleHours = GameConstants.Auction.ResaleCooldownSeconds // 3600
		for index, listing in data.Listings do
			local expired = listing.ExpiresAt <= now
			local state = AuctionLogic.BuyButton(listing.IsMine, listing.Price, shards, true, expired)
			AuctionListingCard.Build(results, listing, {
				Order = index,
				Now = now,
				Button = state,
				OnAction = function(button: PixelComponents.ButtonHandle)
					PixelComponents.Confirm({
						Title = "Comprar item?",
						Body = AuctionLogic.BuyConfirmText(listing.Item.Name, listing.Price, resaleHours),
						ConfirmText = "COMPRAR",
						OnConfirm = function()
							Requests.Run(button, function()
								return NetworkClient.BuyAuctionListing(listing.ListingId)
							end, function(result: Types.AuctionBuyResult)
								Toasts.Show(
									"Success",
									`{result.Item.Name} comprado por {AuctionLogic.PriceText(result.PricePaid)}.`
								)
								loadedKey = ""
								search()
							end, function()
								-- Anúncio vendido/expirado ou saldo mudou: atualiza a página.
								loadedKey = ""
								search()
							end)
						end,
					})
				end,
			})
		end
	end

	search = function()
		if not shown or not AuctionStore.IsUnlocked() then
			return
		end
		local key = AuctionLogic.FilterKey(filter)
		pendingKey = key
		if searching then
			return
		end
		searching = true
		failedText = ""
		paintNav()
		task.spawn(function()
			local requested = filter
			local response =
				NetworkClient.SearchAuction(requested.Kind, requested.Rarity, requested.Sort, requested.Page)
			searching = false
			if response.Ok then
				page = response.Data
				loadedKey = AuctionLogic.FilterKey(requested)
			else
				failedText = AuctionLogic.UnavailableText(response.Error, response.Message)
			end
			if shown then
				if response.Ok and pendingKey ~= loadedKey then
					-- O filtro mudou durante a busca: busca de novo com o mais novo.
					render()
					search()
					return
				end
				render()
			end
		end)
	end

	trove:Add(AuctionStore.Changed:Connect(function()
		if not shown then
			return
		end
		render()
		if AuctionStore.IsUnlocked() and loadedKey ~= AuctionLogic.FilterKey(filter) and not searching then
			search()
		end
	end))
	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if shown and section == "Currencies" then
			render()
		end
	end))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			render()
			if AuctionStore.IsUnlocked() then
				if loadedKey ~= AuctionLogic.FilterKey(filter) then
					search()
				end
			end
		end,
		Hide = function()
			shown = false
			root.Visible = false
		end,
	}
end

return AuctionMarketTab
