--!strict
--[[
	Theme.luau — Tokens "Anime Shonen" (JRPG retrô, dourado + índigo) e StyleSheet da UI (Agente 5).

	Molduras duplas douradas com contorno de tinta sobre fundos índigo profundos; marfim, verdete (teal) e brasa.
	Proibido roxo-neon, gradiente suave, cantos redondos e vidro.

	O StyleSheet cuida da tipografia por tag (fonte e cor) e das rolagens/campos de texto; o resto
	(cores de botão, moldura, raridade) é explícito nos componentes. Propriedades definidas na
	instância vencem o estilo, por isso os componentes NUNCA definem fonte nem cor de texto padrão.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Theme = {}

local function hex(value: string): Color3
	return Color3.fromHex(value)
end

Theme.Color = {
	Ink = hex("#14121D"),
	Deep = hex("#100E2A"),
	Night = hex("#181436"),
	Surface = hex("#231F4D"),
	SurfaceHi = hex("#322C68"),
	Brass = hex("#C8963E"),
	BrassHi = hex("#F0CE7C"),
	BrassDark = hex("#7A5524"),
	Ivory = hex("#F4E9D0"),
	Muted = hex("#A9B2CC"),
	Teal = hex("#17B3A3"),
	TealHi = hex("#5DE0D0"),
	TealDark = hex("#0C6B62"),
	Ember = hex("#E0562F"),
	EmberHi = hex("#FF8A5C"),
	EmberDark = hex("#8F2E14"),
	Scrim = hex("#0A0818"),
}

Theme.CurrencyColor = {
	Gold = hex("#F0CE7C"),
	BoundGems = hex("#5DE0D0"),
	PremiumGems = hex("#FF8A5C"),
	MarketShards = hex("#8FC4F2"),
} :: { [string]: Color3 }

Theme.CurrencyName = {
	Gold = "Ouro",
	BoundGems = "Gemas Vinculadas",
	PremiumGems = "Gemas Premium",
	MarketShards = "Fragmentos",
} :: { [string]: string }

-- Tamanhos de texto em unidades de design. Nunca abaixo de 20: com o UIScale mínimo (0.6) isso dá 12 px.
Theme.TextSize = {
	Small = 20,
	Body = 22,
	Large = 26,
	Heading = 30,
	Display = 46,
}

Theme.Metric = {
	Outline = 2,
	Frame = 4,
	Gap = 8,
	Pad = 12,
	Corner = 4, -- degrau do canto recortado
	HeaderHeight = 56,
}

Theme.Font = {
	Pixel = Font.new("rbxasset://fonts/families/PressStart2P.json", Enum.FontWeight.Regular, Enum.FontStyle.Normal),
	Body = Font.new("rbxasset://fonts/families/Ubuntu.json", Enum.FontWeight.Medium, Enum.FontStyle.Normal),
	BodyBold = Font.new("rbxasset://fonts/families/Ubuntu.json", Enum.FontWeight.Bold, Enum.FontStyle.Normal),
}

Theme.Tag = {
	Title = "PslTitle", -- fonte pixel, marfim
	Body = "PslBody", -- corpo legível, marfim
	Muted = "PslMuted", -- corpo legível, secundário
	Number = "PslNumber", -- fonte pixel, marfim
	Ink = "PslInk", -- corpo em negrito, tinta (sobre dourado)
	Scroll = "PslScroll",
	Input = "PslInput",
}

local styleSheet: StyleSheet? = nil
local selectionImage: Frame? = nil

local function addRule(parent: Instance, selector: string, properties: { [string]: any }): StyleRule
	local rule = Instance.new("StyleRule")
	rule.Selector = selector
	rule:SetProperties(properties)
	rule.Parent = parent
	return rule
end

local function buildStyleSheet(): StyleSheet
	local sheet = Instance.new("StyleSheet")
	sheet.Name = "PSL_StyleSheet"
	local colors = Theme.Color
	local fonts = Theme.Font

	addRule(sheet, "TextLabel", { BorderSizePixel = 0 })
	addRule(sheet, "TextButton", { BorderSizePixel = 0 })
	addRule(sheet, "Frame", { BorderSizePixel = 0 })
	addRule(sheet, "." .. Theme.Tag.Title, { FontFace = fonts.Pixel, TextColor3 = colors.Ivory })
	addRule(sheet, "." .. Theme.Tag.Number, { FontFace = fonts.Pixel, TextColor3 = colors.Ivory })
	addRule(sheet, "." .. Theme.Tag.Body, { FontFace = fonts.Body, TextColor3 = colors.Ivory })
	addRule(sheet, "." .. Theme.Tag.Muted, { FontFace = fonts.Body, TextColor3 = colors.Muted })
	addRule(sheet, "." .. Theme.Tag.Ink, { FontFace = fonts.BodyBold, TextColor3 = colors.Ink })
	addRule(sheet, "." .. Theme.Tag.Scroll, {
		ScrollBarImageColor3 = colors.BrassHi,
		ScrollBarImageTransparency = 0,
		ScrollBarThickness = 10,
		BorderSizePixel = 0,
	})
	addRule(sheet, "." .. Theme.Tag.Input, {
		FontFace = fonts.Body,
		TextColor3 = colors.Ivory,
		PlaceholderColor3 = colors.Muted,
		BackgroundColor3 = colors.Deep,
		BorderSizePixel = 0,
	})
	return sheet
end

-- Um único StyleSheet por tree (docs): compartilhado por todas as ScreenGuis da UI.
function Theme.GetStyleSheet(): StyleSheet
	local existing = styleSheet
	if existing ~= nil then
		return existing
	end
	local sheet = buildStyleSheet()
	sheet.Parent = ReplicatedStorage
	styleSheet = sheet
	return sheet
end

-- Liga o StyleSheet a uma ScreenGui. Falha de estilo nunca derruba a UI (cai nas fontes padrão).
function Theme.Link(gui: ScreenGui)
	local ok, err = pcall(function()
		local link = Instance.new("StyleLink")
		link.Name = "PSL_StyleLink"
		link.StyleSheet = Theme.GetStyleSheet()
		link.Parent = gui
	end)
	if not ok then
		warn(`[Theme] StyleLink falhou: {err}`)
	end
end

function Theme.Tagged<T>(instance: T & Instance, tag: string): T & Instance
	CollectionService:AddTag(instance, tag)
	return instance
end

-- Contorno de seleção do gamepad: um quadro dourado claro, sem preenchimento.
function Theme.SelectionImage(): GuiObject
	local existing = selectionImage
	if existing ~= nil then
		return existing
	end
	local frame = Instance.new("Frame")
	frame.Name = "PSL_Selection"
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.fromScale(1, 1)
	local stroke = Instance.new("UIStroke")
	stroke.Color = Theme.Color.BrassHi
	stroke.Thickness = 4
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = frame
	selectionImage = frame
	return frame
end

return Theme
