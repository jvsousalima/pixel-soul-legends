--!strict
--[[
	UnitTile.luau — Tile quadrado limpo de unidade ou item (Agente 5).

	Fundo índigo escuro, borda na cor da raridade (selecionado = dourado), sprite grande centralizado e só
	o essencial em selos discretos: Lv.X (canto superior esquerdo), xN cópias (superior direito), check
	verde se está no time, cadeado se travado e estrelas pequenas de raridade na base. Sem nome no tile:
	o nome vive no inspetor. Também serve para moedas/itens (ícone no lugar do sprite).

	O tile preenche o espaço do pai (a grade define o tamanho quadrado). Nada de lógica de jogo.
]]

local SpriteRenderer = require("../Controllers/SpriteRenderer")
local PixelComponents = require("./PixelComponents")
local Format = require("./Format")
local Lookup = require("./Lookup")
local Theme = require("./Theme")

export type TileKind = "Hero" | "Pet" | "Item"

export type TileOptions = {
	Kind: TileKind,
	DefId: string?, -- Hero/Pet
	IconKey: string?, -- Item
	Rarity: string,
	RarityRank: number,
	Accent: Color3?, -- sobrescreve a cor da borda (itens)
	Level: number?,
	LevelText: string?, -- sobrescreve o selo "Lv.X" (ex.: "+3" no Reforge)
	Copies: number?, -- cópias EXTRAS da mesma unidade; o selo mostra o total (xN)
	Locked: boolean?,
	Equipped: boolean?,
	Selected: boolean?,
	Awakened: boolean?,
	Shiny: boolean?,
	Caption: string?, -- Item: quantidade
	Size: UDim2?,
	LayoutOrder: number?,
	Name: string?,
	OnClick: (() -> ())?,
}

export type TileHandle = {
	Button: TextButton,
	SetSelected: (self: TileHandle, selected: boolean) -> (),
	Destroy: (self: TileHandle) -> (),
}

local New = PixelComponents.New
local Color = Theme.Color

local EQUIPPED_GREEN = Color3.fromHex("#4CD964")
local MAX_STARS = 5

local UnitTile = {}

local function badge(parent: Instance, name: string, text: string, color: Color3?): Frame
	local holder: Frame = New("Frame", {
		Name = name,
		BackgroundColor3 = Color.Ink,
		BackgroundTransparency = 0.2,
		Size = UDim2.fromOffset(52, 24),
		ZIndex = 4,
	}, parent)
	local label = PixelComponents.Label(holder, text, "Number", {
		Size = UDim2.fromScale(1, 1),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = color,
	})
	label.ZIndex = 5
	PixelComponents.FitText(label, Theme.TextSize.Small, 12)
	return holder
end

function UnitTile.new(parent: Instance?, options: TileOptions): TileHandle
	local rarityColor = options.Accent or Lookup.RarityColor(options.Rarity)
	local button: TextButton = New("TextButton", {
		Name = options.Name or "UnitTile",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = options.Size or UDim2.fromScale(1, 1),
		LayoutOrder = options.LayoutOrder or 0,
		SelectionImageObject = Theme.SelectionImage(),
	})
	local frame = PixelComponents.PixelFrame(button, {
		Style = "Card",
		Name = "Frame",
		Accent = if options.Selected == true then Color.BrassHi else rarityColor,
		Fill = Color.Deep,
		PadX = 0,
	})
	local content = frame.Content
	local art: Frame = New("Frame", {
		Name = "Art",
		BackgroundColor3 = Color.Night:Lerp(Lookup.RarityBackground(options.Rarity), 0.3),
		Size = UDim2.fromScale(1, 1),
		ClipsDescendants = true,
	}, content)

	if options.Kind == "Item" then
		local iconHolder: Frame = New("Frame", {
			Name = "Icon",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.42),
			Size = UDim2.fromScale(0.56, 0.56),
		}, art)
		New("UIAspectRatioConstraint", { AspectRatio = 1 }, iconHolder)
		SpriteRenderer.CreateIcon(iconHolder, options.IconKey or "Question")
	else
		local sprite: Frame = New("Frame", {
			Name = "Sprite",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(3, 3),
			Size = UDim2.new(1, -6, 1, -6),
		}, art)
		SpriteRenderer.CreatePortrait(sprite, options.DefId or "", {
			Awakened = options.Awakened,
			Shiny = options.Shiny,
		})
	end

	local level = options.Level
	local levelText = options.LevelText
	if levelText == nil and level ~= nil then
		levelText = `Lv.{level}`
	end
	if levelText ~= nil then
		local pill = badge(art, "Level", levelText, Color.BrassHi)
		pill.Position = UDim2.fromOffset(3, 3)
	end
	local copies = options.Copies or 0
	if copies >= 1 then
		local pill = badge(art, "Copies", `x{copies + 1}`, Color.Ivory)
		pill.AnchorPoint = Vector2.new(1, 0)
		pill.Position = UDim2.new(1, -3, 0, 3)
		pill.Size = UDim2.fromOffset(44, 24)
	end
	if options.Equipped == true then
		local check: Frame = New("Frame", {
			Name = "Equipped",
			BackgroundColor3 = EQUIPPED_GREEN,
			AnchorPoint = Vector2.new(0, 1),
			Position = UDim2.new(0, 3, 1, -3),
			Size = UDim2.fromOffset(22, 22),
			ZIndex = 4,
		}, art)
		local iconHolder: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(2, 2),
			Size = UDim2.new(1, -4, 1, -4),
			ZIndex = 5,
		}, check)
		SpriteRenderer.CreateIcon(iconHolder, "Check")
	end
	if options.Locked == true then
		local lock: Frame = New("Frame", {
			Name = "Lock",
			BackgroundColor3 = Color.Ink,
			BackgroundTransparency = 0.2,
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, -3, 1, -3),
			Size = UDim2.fromOffset(22, 22),
			ZIndex = 4,
		}, art)
		local iconHolder: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(2, 2),
			Size = UDim2.new(1, -4, 1, -4),
			ZIndex = 5,
		}, lock)
		SpriteRenderer.CreateIcon(iconHolder, "Lock")
	end
	if options.Kind ~= "Item" then
		local stars: Frame = New("Frame", {
			Name = "Stars",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -4),
			Size = UDim2.fromOffset(0, 12),
			AutomaticSize = Enum.AutomaticSize.X,
			ZIndex = 4,
		}, art)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 0),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, stars)
		for index = 1, math.clamp(options.RarityRank, 1, MAX_STARS) do
			local star: Frame = New("Frame", {
				Name = "Star" .. index,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(12, 12),
				LayoutOrder = index,
				ZIndex = 4,
			}, stars)
			SpriteRenderer.CreateIcon(star, "Star")
		end
	end
	local caption = options.Caption
	if caption ~= nil and caption ~= "" then
		local holder: Frame = New("Frame", {
			Name = "Caption",
			BackgroundColor3 = Color.Ink,
			BackgroundTransparency = 0.2,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -4),
			Size = UDim2.new(0.86, 0, 0, 26),
			ZIndex = 4,
		}, art)
		local label = PixelComponents.Label(holder, Format.DisplayText(caption), "Number", {
			Size = UDim2.fromScale(1, 1),
			TextSize = Theme.TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
			Color = Color.Ivory,
		})
		label.ZIndex = 5
		PixelComponents.FitText(label, Theme.TextSize.Small, 12)
	end

	-- Moldura dourada grossa quando selecionado (por cima de tudo).
	local selectedRing: Frame = New("Frame", {
		Name = "Selected",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = options.Selected == true,
		ZIndex = 9,
	}, button)
	New("UIStroke", {
		Color = Color.BrassHi,
		Thickness = 3,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, selectedRing)

	local onClick = options.OnClick
	button.Activated:Connect(function()
		PixelComponents.PlaySfx("UiClick")
		if onClick ~= nil then
			onClick()
		end
	end)
	button.Parent = parent

	return {
		Button = button,
		SetSelected = function(_self: TileHandle, selected: boolean)
			selectedRing.Visible = selected
			frame:SetAccent(if selected then Color.BrassHi else rarityColor)
		end,
		Destroy = function(_self: TileHandle)
			button:Destroy()
		end,
	}
end

return UnitTile
