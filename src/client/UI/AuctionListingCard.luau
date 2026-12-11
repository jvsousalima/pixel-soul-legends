--!strict
--[[
	AuctionListingCard.luau — Cartão de anúncio do Mercado e de MEUS ANÚNCIOS (Agente 5, Wave 4).

	Linha do item + preço em Fragmentos, vendedor, tempo restante e faixa de preço; um botão de ação
	(COMPRAR ou CANCELAR ANÚNCIO). Toda confirmação e pedido ficam com quem monta o cartão (OnAction).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local PixelComponents = require("./PixelComponents")
local TradeItemRow = require("./TradeItemRow")
local TradeData = require("./TradeData")
local AuctionLogic = require("./AuctionLogic")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local Color = Theme.Color
local TextSize = Theme.TextSize

export type Options = {
	Order: number,
	Now: number,
	Button: AuctionLogic.ButtonState,
	OnAction: (button: PixelComponents.ButtonHandle) -> (),
}

local AuctionListingCard = {}

function AuctionListingCard.Build(parent: Instance, listing: Types.AuctionListingView, options: Options): Frame
	local card = ModesWidgets.AutoCard(parent, options.Order, if listing.IsMine then Color.Brass else Color.Teal)
	local item = TradeData.FromView(listing.Item)
	local row = TradeItemRow.Build(card, item, { Order = 1 })
	row.Size = UDim2.new(1, 0, 0, TradeItemRow.Height())
	ModesWidgets.Text(
		card,
		AuctionLogic.PriceText(listing.Price),
		"Number",
		2,
		Theme.CurrencyColor.MarketShards,
		TextSize.Body
	)
	ModesWidgets.Text(
		card,
		`Vendedor: {listing.SellerName}  |  {AuctionLogic.TimeLeftText(listing.ExpiresAt, options.Now)}`,
		"Muted",
		3,
		nil,
		TextSize.Small
	)
	local status = AuctionLogic.PriceStatus(listing.Price, listing.Band)
	local bandColor = if status == "Ok" or status == "Unknown" then Color.Muted else Color.EmberHi
	ModesWidgets.Text(card, AuctionLogic.BandText(listing.Band), "Muted", 4, bandColor, TextSize.Small)
	local button: PixelComponents.ButtonHandle
	button = PixelComponents.PixelButton(card, {
		Text = options.Button.Text,
		Variant = options.Button.Variant :: any,
		LayoutOrder = 5,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			if button:IsEnabled() then
				options.OnAction(button)
			end
		end,
	})
	PixelComponents.FitText(button.Label, TextSize.Body, 10)
	button:SetEnabled(options.Button.Enabled)
	return card
end

return AuctionListingCard
