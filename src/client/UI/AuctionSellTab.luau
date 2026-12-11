--!strict
--[[
	AuctionSellTab.luau — Aba VENDER da Casa de Leilões (Agente 5, Wave 4).

	Escolher item (grade com bloqueios), digitar o preço e ver a prévia transparente: faixa permitida,
	taxa de listagem (não reembolsável), imposto de venda (queimado) e o líquido. A prévia vem do servidor
	(PreviewAuctionListing) com debounce; LISTAR só habilita dentro da faixa e com a prévia permitida.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local Format = require("./Format")
local AuctionLogic = require("./AuctionLogic")
local AuctionStore = require("./AuctionStore")
local AuctionGate = require("./AuctionGate")
local TradeLogic = require("./TradeLogic")
local TradeData = require("./TradeData")
local TradeField = require("./TradeField")
local TradeItemRow = require("./TradeItemRow")
local TradeInventoryGrid = require("./TradeInventoryGrid")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local DEBOUNCE_SECONDS = 0.4

local AuctionSellTab = {}

function AuctionSellTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "AuctionSell",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "AuctionSellScroll", Gap = 8 })
	local gateHolder: Frame = New("Frame", {
		Name = "Gate",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
	}, list.Scroll)
	New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8) }, gateHolder)

	local shown = false
	local items: { TradeLogic.Item } = {}
	local selectedUid = ""
	local preview: Types.AuctionPreview? = nil
	local previewPending = false
	local previewError = ""
	local previewToken = 0
	local grid: TradeInventoryGrid.Handle
	local update: () -> ()

	local form = ModesWidgets.AutoCard(list.Scroll, 2, Color.Brass)
	ModesWidgets.Text(form, "ITEM À VENDA", "Title", 1, Color.BrassHi, TextSize.Body)
	local selectedHolder: Frame = New("Frame", {
		Name = "Selected",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
	}, form)
	New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6) }, selectedHolder)
	local priceBox = TradeField.Build(form, 3, "Preço em Fragmentos", 12)
	local bandLabel = ModesWidgets.Text(form, "", "Muted", 4, nil, TextSize.Small)
	local statusLabel = ModesWidgets.Text(form, "", "Body", 5, Color.EmberHi, TextSize.Small)
	local previewLabel = ModesWidgets.Text(form, "", "Body", 6, Color.Ivory, TextSize.Small)
	local taxLabel = ModesWidgets.Text(form, "", "Muted", 7, nil, TextSize.Small)
	local slotsLabel = ModesWidgets.Text(form, "", "Muted", 8, nil, TextSize.Small)
	local listButton: PixelComponents.ButtonHandle
	local minPrice = GameConstants.Auction.MinPrice
	local maxPrice = GameConstants.Auction.MaxPrice

	local function selectedItem(): TradeLogic.Item?
		local index = TradeLogic.IndexOfUid(items, selectedUid)
		return if index ~= nil then items[index] else nil
	end

	local function parsedPrice(): AuctionLogic.PriceResult
		return AuctionLogic.ParsePrice(priceBox.Text, minPrice, maxPrice)
	end

	local function requestPreview()
		previewToken += 1
		local token = previewToken
		local item = selectedItem()
		if item == nil or not item.Tradable or not AuctionStore.IsUnlocked() then
			preview = nil
			previewPending = false
			previewError = ""
			return
		end
		local parsed = parsedPrice()
		if priceBox.Text ~= "" and not parsed.Ok then
			preview = nil
			previewPending = false
			return
		end
		-- Sem preço digitado, consulta o preço base só para mostrar a faixa permitida.
		local base: { [string]: number } = GameConstants.Auction.BasePriceByRarity :: any
		local price = if parsed.Ok then parsed.Value else (base[item.Rarity] or minPrice)
		previewPending = true
		previewError = ""
		task.delay(DEBOUNCE_SECONDS, function()
			if token ~= previewToken then
				return
			end
			local response = NetworkClient.PreviewAuctionListing({ Kind = item.Kind :: any, Uid = item.Uid }, price)
			if token ~= previewToken then
				return
			end
			previewPending = false
			if response.Ok then
				preview = response.Data
				previewError = ""
			else
				preview = nil
				previewError = AuctionLogic.UnavailableText(response.Error, response.Message)
			end
			if shown then
				update()
			end
		end)
	end

	local function renderSelected()
		ModesWidgets.Clear(selectedHolder)
		local item = selectedItem()
		if item == nil then
			ModesWidgets.Text(
				selectedHolder,
				"Toque num item da lista abaixo para escolher.",
				"Muted",
				1,
				nil,
				TextSize.Small
			)
			return
		end
		TradeItemRow.Build(selectedHolder, item, { Order = 1 })
	end

	update = function()
		if not shown then
			return
		end
		ModesWidgets.Clear(gateHolder)
		local open = AuctionGate.Render(gateHolder, 1)
		form.Visible = open
		grid.Root.Visible = open
		if not open then
			return
		end
		local overview = AuctionStore.Get()
		local item = selectedItem()
		if selectedUid ~= "" and item == nil then
			selectedUid = ""
		end
		renderSelected()
		local parsed = parsedPrice()
		local band: AuctionLogic.Band? = if preview ~= nil then preview.Band else nil
		local status = if band ~= nil and parsed.Ok
			then AuctionLogic.PriceStatus(parsed.Value, band)
			else (if parsed.Ok then "Unknown" else "Empty")
		bandLabel.Text = if band ~= nil
			then AuctionLogic.BandText(band)
			else (if previewPending then "Consultando faixa de preço..." else "")
		local statusText = if band ~= nil then AuctionLogic.PriceStatusText(status, band) else ""
		if parsed.Message ~= "" then
			statusText = parsed.Message
		elseif previewError ~= "" then
			statusText = previewError
		elseif preview ~= nil and parsed.Ok and not preview.Allowed and preview.Reason ~= "" then
			statusText = preview.Reason
		end
		statusLabel.Text = statusText
		local shards = StateController.GetProfile().Currencies.MarketShards
		local lines = ""
		if preview ~= nil and parsed.Ok and overview ~= nil then
			lines = table.concat(AuctionLogic.PreviewLines(preview, overview.SaleTax, overview.ListingFee), "\n")
		end
		previewLabel.Text = lines
		taxLabel.Text = if overview ~= nil then AuctionLogic.TaxSummary(overview.SaleTax, overview.ListingFee) else ""
		slotsLabel.Text = if overview ~= nil then AuctionLogic.SlotsText(overview.SlotsUsed, overview.SlotsMax) else ""
		local state = AuctionLogic.ListButton({
			Unlocked = true,
			HasItem = item ~= nil,
			ItemTradable = item ~= nil and item.Tradable,
			ItemReason = if item ~= nil then TradeLogic.DisplayReason(item) else "",
			PriceOk = parsed.Ok,
			PriceStatus = status,
			PreviewPending = previewPending,
			PreviewAllowed = preview ~= nil and preview.Allowed,
			PreviewReason = if preview ~= nil then preview.Reason else "",
			HavePreview = preview ~= nil,
			SlotsUsed = if overview ~= nil then overview.SlotsUsed else 0,
			SlotsMax = if overview ~= nil then overview.SlotsMax else 0,
			CanAffordFee = preview == nil or shards >= preview.ListingFeeAmount,
		})
		listButton:SetText(state.Text)
		listButton:SetVariant(state.Variant :: any)
		listButton:SetEnabled(state.Enabled)
		if state.Reason ~= "" and statusLabel.Text == "" then
			statusLabel.Text = state.Reason
		end
	end

	listButton = PixelComponents.PixelButton(form, {
		Text = "LISTAR",
		Variant = "Ghost",
		LayoutOrder = 9,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			if not listButton:IsEnabled() then
				return
			end
			local item = selectedItem()
			local parsed = parsedPrice()
			local current = preview
			if item == nil or not parsed.Ok or current == nil then
				return
			end
			PixelComponents.Confirm({
				Title = "Listar item?",
				Body = `{item.Name} por {AuctionLogic.PriceText(parsed.Value)}. Taxa de listagem agora: {Format.Number(
					current.ListingFeeAmount
				)} (não reembolsável). Se vender você recebe {Format.Number(current.NetProceeds)}.`,
				ConfirmText = "LISTAR",
				OnConfirm = function()
					Requests.Run(listButton, function()
						return NetworkClient.CreateAuctionListing(
							{ Kind = item.Kind :: any, Uid = item.Uid },
							parsed.Value
						)
					end, function(view: Types.AuctionListingView)
						Toasts.Show("Success", `{view.Item.Name} listado por {AuctionLogic.PriceText(view.Price)}.`)
						selectedUid = ""
						priceBox.Text = ""
						preview = nil
						AuctionStore.Load()
						update()
						grid.Refresh()
					end, function()
						AuctionStore.Load()
						requestPreview()
					end)
				end,
			})
		end,
	})
	PixelComponents.FitText(listButton.Label, TextSize.Body, 10)

	local function refreshItems()
		local context = TradeData.Context(StateController.ServerNow(), StateController.GetSession())
		items = TradeData.Collect(StateController.GetProfile(), context)
	end

	grid = TradeInventoryGrid.Build(list.Scroll, trove, {
		Name = "SellInventory",
		Title = "SEUS ITENS",
		Order = 3,
		GetItems = function()
			return items
		end,
		IsMarked = function(item: TradeLogic.Item): boolean
			return item.Uid == selectedUid
		end,
		MarkedBadge = "ESCOLHIDO",
		OnTap = function(item: TradeLogic.Item)
			if not item.Tradable then
				Toasts.Show("Warning", TradeLogic.DisplayReason(item))
				return
			end
			selectedUid = item.Uid
			preview = nil
			requestPreview()
			update()
			grid.Refresh()
		end,
		EmptyText = "Você não tem itens.",
	})

	trove:Add(priceBox:GetPropertyChangedSignal("Text"):Connect(function()
		if not shown then
			return
		end
		local parsed = parsedPrice()
		if parsed.Ok or priceBox.Text == "" then
			requestPreview()
		else
			previewToken += 1
			preview = nil
			previewPending = false
		end
		update()
	end))
	trove:Add(AuctionStore.Changed:Connect(function()
		if shown then
			update()
		end
	end))
	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if shown and (section == "Inventory" or section == "Team" or section == "Currencies") then
			refreshItems()
			update()
			grid.Refresh()
		end
	end))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			refreshItems()
			update()
			grid.Refresh()
		end,
		Hide = function()
			shown = false
			root.Visible = false
			previewToken += 1
		end,
	}
end

return AuctionSellTab
