--!strict
--[[
	AuctionMineTab.luau — Aba MEUS ANÚNCIOS (Agente 5, Wave 4).

	Vagas usadas/máximas e os anúncios ativos do jogador, cada um com CANCELAR (confirmação): o item volta
	pelo CORREIO e a taxa de listagem não é reembolsada. Vendas concluídas chegam como Fragmentos no perfil.
]]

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

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local AuctionMineTab = {}

function AuctionMineTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "AuctionMine",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "AuctionMineScroll", Gap = 8 })
	local container: Frame = New("Frame", {
		Name = "Dynamic",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, list.Scroll)
	New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8) }, container)

	local shown = false
	local function render()
		if not shown then
			return
		end
		ModesWidgets.Clear(container)
		if not AuctionGate.Render(container, 0) then
			return
		end
		local overview = AuctionStore.Get()
		if overview == nil then
			return
		end
		local header = ModesWidgets.AutoCard(container, 1, Color.Brass)
		ModesWidgets.Text(
			header,
			AuctionLogic.SlotsText(overview.SlotsUsed, overview.SlotsMax),
			"Number",
			1,
			Color.BrassHi,
			TextSize.Body
		)
		ModesWidgets.Text(
			header,
			AuctionLogic.TaxSummary(overview.SaleTax, overview.ListingFee),
			"Muted",
			2,
			nil,
			TextSize.Small
		)
		if #overview.MyListings == 0 then
			ModesWidgets.StateBox(container, 2, "Você não tem anúncios ativos. Use a aba VENDER.", nil, nil)
			return
		end
		local now = StateController.ServerNow()
		for index, listing in overview.MyListings do
			AuctionListingCard.Build(container, listing, {
				Order = 10 + index,
				Now = now,
				Button = { Text = "CANCELAR ANÚNCIO", Enabled = true, Variant = "Danger", Reason = "" },
				OnAction = function(button: PixelComponents.ButtonHandle)
					PixelComponents.Confirm({
						Title = "Cancelar anúncio?",
						Body = AuctionLogic.CancelConfirmText(listing.Item.Name),
						ConfirmText = "CANCELAR ANÚNCIO",
						Danger = true,
						OnConfirm = function()
							Requests.Run(button, function()
								return NetworkClient.CancelAuctionListing(listing.ListingId)
							end, function()
								Toasts.Show("Success", `{listing.Item.Name} voltou para o correio.`)
								AuctionStore.Load()
							end, function()
								AuctionStore.Load()
							end)
						end,
					})
				end,
			})
		end
	end

	trove:Add(AuctionStore.Changed:Connect(render))
	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			render()
			AuctionStore.Load()
		end,
		Hide = function()
			shown = false
			root.Visible = false
		end,
	}
end

return AuctionMineTab
