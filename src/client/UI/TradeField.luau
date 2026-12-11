--!strict
--[[
	TradeField.luau — Campo de texto numérico da Troca e do Leilão (Agente 5, Wave 4).

	Moldura "Inset" com TextBox; o jogador digita só números (a validação real é TradeLogic/AuctionLogic e o
	servidor). Foco no campo bloqueia os atalhos de teclado do jogo (o próprio InputActions respeita o TextBox
	focado, veja InputGate.TextFocused).
]]

local PixelComponents = require("./PixelComponents")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New

local TradeField = {}

function TradeField.Build(parent: Instance, order: number, placeholder: string, maxChars: number): TextBox
	local holder: Frame = New("Frame", {
		Name = "FieldHolder",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		LayoutOrder = order,
	}, parent)
	local frame = PixelComponents.PixelFrame(holder, {
		Style = "Inset",
		Size = UDim2.fromScale(1, 1),
	})
	local box: TextBox = New("TextBox", {
		Name = "Field",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		PlaceholderText = placeholder,
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = Theme.TextSize.Body,
		MaxVisibleGraphemes = maxChars,
		SelectionImageObject = Theme.SelectionImage(),
	}, frame.Content)
	Theme.Tagged(box, Theme.Tag.Input)
	return box
end

return TradeField
