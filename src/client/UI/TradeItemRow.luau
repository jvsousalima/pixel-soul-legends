--!strict
--[[
	TradeItemRow.luau — Linha de item da Troca, do Leilão e do Correio (Agente 5, Wave 4).

	Tile (UnitTile) à esquerda + nome, tipo/nível e motivo de bloqueio à direita. Itens bloqueados ficam
	apagados com cadeado e o motivo em vermelho; tocar neles ainda chama OnClick (a tela mostra o aviso).
	Altura >= alvo de toque mínimo. Nenhuma regra aqui: Tradable/BlockedReason vêm prontos.
]]

local PixelComponents = require("./PixelComponents")
local UnitTile = require("./UnitTile")
local Lookup = require("./Lookup")
local TradeLogic = require("./TradeLogic")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

export type Options = {
	Order: number,
	Selected: boolean?,
	Size: UDim2?,
	OnClick: (() -> ())?,
	ExtraLines: { string }?,
	Badge: string?, -- ex.: "NA OFERTA"
}

local TradeItemRow = {}

function TradeItemRow.Height(): number
	return math.max(76, Viewport.MinTouch() + 8)
end

function TradeItemRow.Build(parent: Instance, item: TradeLogic.Item, options: Options): Frame
	local height = TradeItemRow.Height()
	local blocked = not item.Tradable
	local card = PixelComponents.PixelFrame(parent, {
		Style = "Card",
		Name = "ItemRow",
		Accent = if options.Selected == true then Color.BrassHi else Lookup.RarityColor(item.Rarity),
		Fill = if blocked then Color.Deep else Color.Surface,
		Size = options.Size or UDim2.new(1, 0, 0, height),
		LayoutOrder = options.Order,
	})
	local root = card.Root
	local content = card.Content
	local tileSize = height - 16
	local tileHolder: Frame = New("Frame", {
		Name = "TileHolder",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(tileSize, tileSize),
		Position = UDim2.fromOffset(2, 0),
		AnchorPoint = Vector2.new(0, 0.5),
	}, content)
	tileHolder.Position = UDim2.new(0, 2, 0.5, 0)
	local onClick = options.OnClick
	local kind: UnitTile.TileKind = if item.Kind == "Hero" then "Hero" elseif item.Kind == "Pet" then "Pet" else "Item"
	UnitTile.new(tileHolder, {
		Kind = kind,
		DefId = item.DefId,
		IconKey = if item.IconKey ~= "" then item.IconKey else "Question",
		Rarity = item.Rarity,
		RarityRank = item.RarityRank,
		Level = if item.Kind == "Crest" then nil else item.Level,
		Locked = blocked,
		Awakened = item.Awakened,
		Shiny = item.IsShiny,
		Selected = options.Selected == true,
		OnClick = onClick,
	})
	if blocked then
		-- Véu escuro por cima do tile (o cadeado do tile continua visível).
		New("Frame", {
			Name = "Veil",
			BackgroundColor3 = Color.Ink,
			BackgroundTransparency = 0.55,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 8,
			Active = false,
		}, tileHolder)
	end

	local textButton: TextButton = New("TextButton", {
		Name = "TextArea",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Position = UDim2.fromOffset(tileSize + 10, 0),
		Size = UDim2.new(1, -(tileSize + 12), 1, 0),
		SelectionImageObject = Theme.SelectionImage(),
	}, content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 2),
	}, textButton)
	local function line(order: number, text: string, kindLabel: PixelComponents.LabelKind, color: Color3?)
		local label = PixelComponents.Label(textButton, text, kindLabel, {
			LayoutOrder = order,
			Size = UDim2.new(1, 0, 0, TextSize.Small + 4),
			TextSize = TextSize.Small,
			Color = color,
		})
		PixelComponents.FitText(label, TextSize.Small, 10)
	end
	line(1, item.Name, "Title", if blocked then Color.Muted else Lookup.RarityColor(item.Rarity))
	local detail = `{TradeLogic.KindName(item.Kind)} - {Lookup.RarityName(item.Rarity)}`
	if item.Kind ~= "Crest" and item.Level > 0 then
		detail ..= if item.Kind == "Gear" then ` +{item.Level}` else ` Lv.{item.Level}`
	end
	line(2, detail, "Muted", nil)
	local order = 3
	if blocked then
		line(order, TradeLogic.DisplayReason(item), "Body", Color.EmberHi)
		order += 1
	end
	if options.Badge ~= nil then
		line(order, options.Badge, "Number", Color.TealHi)
		order += 1
	end
	local extras = options.ExtraLines
	if extras ~= nil then
		for _, extra in extras do
			line(order, extra, "Body", Color.Ivory)
			order += 1
		end
	end
	if onClick ~= nil then
		textButton.Activated:Connect(function()
			PixelComponents.PlaySfx("UiClick")
			onClick()
		end)
	end
	return root
end

return TradeItemRow
