--!strict
--[[
	PixelCore.luau — Núcleo dos componentes pixel-art: texto, moldura, botão, barra, tooltip (Agente 5).
	Os demais (cards, abas, sliders...) ficam em PixelWidgets; PixelComponents reúne os dois.

	Molduras feitas de Frames sólidos (2px/4px) com cantos recortados em degrau: cada camada é a união
	de dois retângulos (um sem as pontas na horizontal, outro sem as pontas na vertical). Luz no
	topo-esquerdo. Sem UICorner, sem gradiente. Botão pressionado desce 2px e troca o bisel.

	Regras que todos os componentes seguem:
	- Alvo de toque >= 44 px efetivos (Viewport.TrackTouchHeight) e nada depende de hover.
	- Fonte e cor de texto vêm do StyleSheet por tag; só dados dinâmicos definem cor explícita.
	- Conexões ficam presas às próprias instâncias (somem ao destruir) ou no Trove de quem chama.
]]

local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../ClientTypes")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local AudioController = require("../Controllers/AudioController")
local Theme = require("./Theme")
local Format = require("./Format")
local Viewport = require("./Viewport")
local ModalHost = require("./ModalHost")

local Color = Theme.Color

local PixelComponents = {}

-- =====================================================================
-- Utilidades
-- =====================================================================

-- Cria uma instância já com propriedades; o Parent entra por último (menos recálculos de layout).
function PixelComponents.New(className: string, properties: { [string]: any }, parent: Instance?): any
	local instance = Instance.new(className)
	for key, value in properties do
		(instance :: any)[key] = value
	end
	if parent ~= nil then
		instance.Parent = parent
	end
	return instance
end

local New = PixelComponents.New

function PixelComponents.PlaySfx(key: ClientTypes.SfxKey)
	AudioController.PlaySfx(key)
end

function PixelComponents.Tag(instance: Instance, tag: string)
	CollectionService:AddTag(instance, tag)
end

-- Tween simples com limpeza no Trove (quando houver). Cancela o anterior da mesma instância/propriedade
-- por conta de quem chama.
function PixelComponents.Tween(
	instance: Instance,
	duration: number,
	goal: { [string]: any },
	style: Enum.EasingStyle?,
	direction: Enum.EasingDirection?
): Tween
	local tween = TweenService:Create(
		instance,
		TweenInfo.new(duration, style or Enum.EasingStyle.Quad, direction or Enum.EasingDirection.Out),
		goal
	)
	tween:Play()
	return tween
end

-- =====================================================================
-- Texto
-- =====================================================================

export type LabelKind = "Title" | "Body" | "Muted" | "Number" | "Ink"

export type LabelOptions = {
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	TextSize: number?,
	AlignX: Enum.TextXAlignment?,
	AlignY: Enum.TextYAlignment?,
	Wrap: boolean?,
	Color: Color3?,
	LayoutOrder: number?,
	Name: string?,
	Truncate: boolean?,
	RichText: boolean?,
}

local TAG_BY_KIND: { [string]: string } = {
	Title = Theme.Tag.Title,
	Body = Theme.Tag.Body,
	Muted = Theme.Tag.Muted,
	Number = Theme.Tag.Number,
	Ink = Theme.Tag.Ink,
}

function PixelComponents.Label(parent: Instance?, text: string, kind: LabelKind, options: LabelOptions?): TextLabel
	local opts: LabelOptions = options or {}
	local textSize = opts.TextSize or Theme.TextSize.Body
	local wrap = opts.Wrap == true
	local label: TextLabel = New("TextLabel", {
		Name = opts.Name or "Label",
		BackgroundTransparency = 1,
		Text = text,
		TextSize = textSize,
		TextWrapped = wrap,
		RichText = opts.RichText == true,
		TextXAlignment = opts.AlignX or Enum.TextXAlignment.Left,
		TextYAlignment = opts.AlignY or Enum.TextYAlignment.Center,
		TextTruncate = if opts.Truncate == true then Enum.TextTruncate.AtEnd else Enum.TextTruncate.None,
		LayoutOrder = opts.LayoutOrder or 0,
		AnchorPoint = opts.AnchorPoint or Vector2.zero,
		Position = opts.Position or UDim2.fromOffset(0, 0),
		Size = opts.Size or UDim2.new(1, 0, 0, textSize + 8),
		AutomaticSize = if wrap and opts.Size == nil then Enum.AutomaticSize.Y else Enum.AutomaticSize.None,
	})
	if wrap and opts.Size == nil then
		label.Size = UDim2.fromScale(1, 0)
	end
	if opts.Color ~= nil then
		label.TextColor3 = opts.Color
	end
	CollectionService:AddTag(label, TAG_BY_KIND[kind] or Theme.Tag.Body)
	if kind == "Title" or kind == "Number" then
		local function applyFont()
			if Format.NeedsFallbackFont(label.Text) then
				label.FontFace = Theme.Font.BodyBold
			else
				label.FontFace = Theme.Font.Pixel
			end
		end
		applyFont()
		label:GetPropertyChangedSignal("Text"):Connect(applyFont)
		-- Sombra dura de tinta (contorno de 2 px) para ler sobre o palco.
		New("UIStroke", {
			Color = Color.Ink,
			Thickness = 2,
			ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
		}, label)
	end
	label.Parent = parent
	return label
end

-- Faz o texto caber: encolhe (TextScaled) entre min e max e quebra em 2 linhas se precisar.
-- O piso é absoluto (px na tela) e a UI compacta roda com UIScale ~0.6: um piso alto (12-14) é maior que a
-- própria caixa e corta o texto, então o piso real é no máximo FIT_TEXT_FLOOR.
local FIT_TEXT_FLOOR = 8

function PixelComponents.FitText(label: TextLabel, maxSize: number, minSize: number)
	minSize = math.min(minSize, FIT_TEXT_FLOOR)
	label.TextScaled = true
	label.TextWrapped = true
	label.TextTruncate = Enum.TextTruncate.None
	local existing = label:FindFirstChildOfClass("UITextSizeConstraint")
	if existing ~= nil then
		existing.MaxTextSize = maxSize
		existing.MinTextSize = minSize
	else
		New("UITextSizeConstraint", { MaxTextSize = maxSize, MinTextSize = minSize }, label)
	end
end

-- =====================================================================
-- Moldura pixel
-- =====================================================================

export type FrameStyle = "Panel" | "Card" | "Inset"

export type FrameOptions = {
	Style: FrameStyle?,
	Accent: Color3?,
	Fill: Color3?,
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	LayoutOrder: number?,
	Name: string?,
	-- Margem interna horizontal do Content (padrão: 6 nos Card, 0 nos demais).
	PadX: number?,
}

export type FrameHandle = {
	Root: Frame,
	Content: Frame,
	SetAccent: (self: FrameHandle, color: Color3) -> (),
	SetFill: (self: FrameHandle, color: Color3) -> (),
}

-- União de dois retângulos = retângulo com os quatro cantos recortados em degrau (notch).
local function addLayer(parent: Instance, inset: number, notchBase: number, color: Color3, name: string): { Frame }
	local notch = math.max(2, notchBase - inset)
	local horizontal: Frame = New("Frame", {
		Name = name,
		BackgroundColor3 = color,
		Position = UDim2.fromOffset(inset + notch, inset),
		Size = UDim2.new(1, -2 * (inset + notch), 1, -2 * inset),
	}, parent)
	local vertical: Frame = New("Frame", {
		Name = name,
		BackgroundColor3 = color,
		Position = UDim2.fromOffset(inset, inset + notch),
		Size = UDim2.new(1, -2 * inset, 1, -2 * (inset + notch)),
	}, parent)
	return { horizontal, vertical }
end

PixelComponents.AddLayer = addLayer

local function recolor(frames: { Frame }, color: Color3)
	for _, frame in frames do
		frame.BackgroundColor3 = color
	end
end

local function addStrip(parent: Instance, position: UDim2, size: UDim2, color: Color3)
	New("Frame", { Name = "Bevel", BackgroundColor3 = color, Position = position, Size = size }, parent)
end

function PixelComponents.PixelFrame(parent: Instance?, options: FrameOptions?): FrameHandle
	local opts: FrameOptions = options or {}
	local style: FrameStyle = opts.Style or "Card"
	local root: Frame = New("Frame", {
		Name = opts.Name or "PixelFrame",
		BackgroundTransparency = 1,
		Size = opts.Size or UDim2.fromScale(1, 1),
		Position = opts.Position or UDim2.fromOffset(0, 0),
		AnchorPoint = opts.AnchorPoint or Vector2.zero,
		LayoutOrder = opts.LayoutOrder or 0,
	})

	local accentFrames: { Frame } = {}
	local fillFrames: { Frame } = {}
	local contentInset: number

	if style == "Panel" then
		addLayer(root, 0, 6, Color.Ink, "Outline")
		accentFrames = addLayer(root, 2, 6, opts.Accent or Color.Brass, "Brass")
		addLayer(root, 6, 6, Color.Ink, "InnerOutline")
		fillFrames = addLayer(root, 8, 6, opts.Fill or Color.Night, "Fill")
		-- Luz no topo-esquerdo, sombra embaixo-direita (sobre o dourado).
		addStrip(root, UDim2.fromOffset(8, 2), UDim2.new(1, -16, 0, 2), Color.BrassHi)
		addStrip(root, UDim2.fromOffset(2, 8), UDim2.new(0, 2, 1, -16), Color.BrassHi)
		addStrip(root, UDim2.new(0, 8, 1, -4), UDim2.new(1, -16, 0, 2), Color.BrassDark)
		addStrip(root, UDim2.new(1, -4, 0, 8), UDim2.new(0, 2, 1, -16), Color.BrassDark)
		contentInset = 8
	elseif style == "Card" then
		addLayer(root, 0, 4, Color.Ink, "Outline")
		accentFrames = addLayer(root, 2, 4, opts.Accent or Color.SurfaceHi, "Accent")
		fillFrames = addLayer(root, 4, 4, opts.Fill or Color.Surface, "Fill")
		contentInset = 4
	else
		addLayer(root, 0, 4, Color.Ink, "Outline")
		accentFrames = addLayer(root, 2, 4, opts.Fill or Color.Deep, "Fill")
		fillFrames = accentFrames
		contentInset = 2
	end

	local content: Frame = New("Frame", {
		Name = "Content",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(contentInset, contentInset),
		Size = UDim2.new(1, -2 * contentInset, 1, -2 * contentInset),
	}, root)
	local padX = opts.PadX or (if style == "Card" then 6 else 0)
	if padX > 0 then
		New("UIPadding", {
			PaddingLeft = UDim.new(0, padX),
			PaddingRight = UDim.new(0, padX),
		}, content)
	end
	root.Parent = parent

	local handle: FrameHandle = {
		Root = root,
		Content = content,
		SetAccent = function(_self: FrameHandle, color: Color3)
			recolor(accentFrames, color)
		end,
		SetFill = function(_self: FrameHandle, color: Color3)
			recolor(fillFrames, color)
		end,
	}
	return handle
end

-- =====================================================================
-- Botão
-- =====================================================================

export type ButtonVariant = "Primary" | "Secondary" | "Danger" | "Ghost"

export type ButtonOptions = {
	Text: string,
	Variant: ButtonVariant?,
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	MinHeight: number?, -- unidades de design; o piso de 44 px efetivos é automático
	TextSize: number?,
	IconKey: string?,
	LayoutOrder: number?,
	Name: string?,
	Silent: boolean?, -- sem som de clique
	OnClick: (() -> ())?,
}

export type ButtonHandle = {
	Button: TextButton,
	Label: TextLabel,
	Face: Frame,
	SetText: (self: ButtonHandle, text: string) -> (),
	SetEnabled: (self: ButtonHandle, enabled: boolean) -> (),
	SetVariant: (self: ButtonHandle, variant: ButtonVariant) -> (),
	SetBusy: (self: ButtonHandle, busy: boolean) -> (),
	IsEnabled: (self: ButtonHandle) -> boolean,
	Destroy: (self: ButtonHandle) -> (),
}

type Palette = { Face: Color3, Hi: Color3, Shadow: Color3, Text: Color3 }

local PALETTES: { [string]: Palette } = {
	Primary = { Face = Color.Brass, Hi = Color.BrassHi, Shadow = Color.BrassDark, Text = Color.Ink },
	Secondary = { Face = Color.Teal, Hi = Color.TealHi, Shadow = Color.TealDark, Text = Color.Ink },
	Danger = {
		Face = Color3.fromHex("#C92A2A"),
		Hi = Color3.fromHex("#F0645A"),
		Shadow = Color3.fromHex("#7A1414"),
		Text = Color.Ivory,
	},
	Ghost = {
		Face = Color.SurfaceHi,
		Hi = Color.Surface:Lerp(Color.Muted, 0.35),
		Shadow = Color.Deep,
		Text = Color.Ivory,
	},
}
local DISABLED_FACE = Color3.fromHex("#3A4160")
local DISABLED_TEXT = Color3.fromHex("#8089A8")

function PixelComponents.PixelButton(parent: Instance?, options: ButtonOptions): ButtonHandle
	local textSize = options.TextSize or Theme.TextSize.Body
	local variant: ButtonVariant = options.Variant or "Primary"
	local enabled = true
	local busy = false
	local pressed = false
	local hovered = false
	local idleText = options.Text

	local button: TextButton = New("TextButton", {
		Name = options.Name or "Button",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = options.Size or UDim2.fromOffset(220, 52),
		Position = options.Position or UDim2.fromOffset(0, 0),
		AnchorPoint = options.AnchorPoint or Vector2.zero,
		LayoutOrder = options.LayoutOrder or 0,
		SelectionImageObject = Theme.SelectionImage(),
	})
	local constraint: UISizeConstraint = New("UISizeConstraint", {}, button)
	Viewport.TrackTouchHeight(constraint, options.MinHeight or 48)

	addLayer(button, 0, 4, Color.Ink, "Outline")
	local under = addLayer(button, 2, 4, PALETTES[variant].Shadow, "Under")
	local faceGroup: Frame = New("Frame", {
		Name = "Face",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(1, -4, 1, -6),
	}, button)
	local faceFrames = addLayer(faceGroup, 0, 2, PALETTES[variant].Face, "FaceFill")
	local highlight: Frame = New("Frame", {
		Name = "Highlight",
		BackgroundColor3 = PALETTES[variant].Hi,
		Position = UDim2.fromOffset(4, 0),
		Size = UDim2.new(1, -8, 0, 2),
	}, faceGroup)

	local label = PixelComponents.Label(faceGroup, options.Text, "Ink", {
		Name = "Text",
		Size = UDim2.fromScale(1, 1),
		TextSize = textSize,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
		Wrap = true,
		Color = PALETTES[variant].Text,
	})
	label.Position = UDim2.fromOffset(0, 0)
	-- Texto longo encolhe (até o mínimo de leitura, 20) e quebra em 2 linhas em vez de virar "Texto…".
	label.TextScaled = true
	New("UITextSizeConstraint", { MaxTextSize = textSize, MinTextSize = math.min(textSize, 16) }, label)

	if options.IconKey ~= nil then
		local iconHolder: Frame = New("Frame", {
			Name = "Icon",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 10, 0.5, 0),
			Size = UDim2.fromOffset(28, 28),
		}, faceGroup)
		SpriteRenderer.CreateIcon(iconHolder, options.IconKey)
		label.Size = UDim2.new(1, -46, 1, 0)
		label.Position = UDim2.fromOffset(42, 0)
		label.TextXAlignment = Enum.TextXAlignment.Left
	end

	local function paint()
		local palette = PALETTES[variant]
		local face = palette.Face
		local textColor = palette.Text
		local shadow = palette.Shadow
		if not enabled or busy then
			face = DISABLED_FACE
			textColor = DISABLED_TEXT
			shadow = Color.Deep
		elseif pressed then
			face = palette.Face:Lerp(palette.Shadow, 0.35)
		elseif hovered then
			face = palette.Face:Lerp(palette.Hi, 0.25)
		end
		recolor(faceFrames, face)
		recolor(under, shadow)
		label.TextColor3 = textColor
		highlight.BackgroundColor3 = if enabled and not busy then palette.Hi else DISABLED_FACE:Lerp(Color.Muted, 0.2)
		highlight.Visible = not pressed
		faceGroup.Position = if pressed and enabled and not busy then UDim2.fromOffset(2, 4) else UDim2.fromOffset(2, 2)
	end
	paint()

	button.InputBegan:Connect(function(input: InputObject)
		if
			input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		then
			pressed = true
			paint()
		end
	end)
	button.InputEnded:Connect(function(input: InputObject)
		if
			input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		then
			pressed = false
			paint()
		end
	end)
	button.MouseEnter:Connect(function()
		hovered = UserInputService.PreferredInput == Enum.PreferredInput.KeyboardAndMouse
		paint()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		pressed = false
		paint()
	end)

	button.Activated:Connect(function()
		if not enabled or busy then
			return
		end
		if options.Silent ~= true then
			AudioController.PlaySfx("UiClick")
		end
		local callback = options.OnClick
		if callback ~= nil then
			callback()
		end
	end)

	local handle: ButtonHandle
	handle = {
		Button = button,
		Label = label,
		Face = faceGroup,
		SetText = function(_self: ButtonHandle, text: string)
			idleText = text
			if not busy then
				label.Text = text
			end
		end,
		SetEnabled = function(_self: ButtonHandle, value: boolean)
			enabled = value
			paint()
		end,
		SetVariant = function(_self: ButtonHandle, value: ButtonVariant)
			variant = value
			paint()
		end,
		SetBusy = function(_self: ButtonHandle, value: boolean)
			busy = value
			label.Text = if value then "..." else idleText
			paint()
		end,
		IsEnabled = function(_self: ButtonHandle)
			return enabled and not busy
		end,
		Destroy = function(_self: ButtonHandle)
			button:Destroy()
		end,
	}
	button.Parent = parent
	return handle
end

-- =====================================================================
-- Barra animada
-- =====================================================================

export type BarOptions = {
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	Color: Color3?,
	TextSize: number?,
	ShowText: boolean?,
	LayoutOrder: number?,
	Name: string?,
}

export type BarHandle = {
	Root: Frame,
	SetValue: (self: BarHandle, fraction: number, instant: boolean?) -> (),
	SetText: (self: BarHandle, text: string) -> (),
	SetColor: (self: BarHandle, color: Color3) -> (),
}

function PixelComponents.AnimatedBar(parent: Instance?, options: BarOptions?): BarHandle
	local opts: BarOptions = options or {}
	local baseColor = opts.Color or Color.Teal
	local root: Frame = New("Frame", {
		Name = opts.Name or "Bar",
		BackgroundColor3 = Color.Ink,
		Size = opts.Size or UDim2.new(1, 0, 0, 22),
		Position = opts.Position or UDim2.fromOffset(0, 0),
		AnchorPoint = opts.AnchorPoint or Vector2.zero,
		LayoutOrder = opts.LayoutOrder or 0,
	})
	local back: Frame = New("Frame", {
		Name = "Back",
		BackgroundColor3 = Color.Deep,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(1, -4, 1, -4),
		ClipsDescendants = true,
	}, root)
	local fill: Frame = New("Frame", {
		Name = "Fill",
		BackgroundColor3 = baseColor,
		Size = UDim2.fromScale(0, 1),
	}, back)
	local shine: Frame = New("Frame", {
		Name = "Shine",
		BackgroundColor3 = baseColor:Lerp(Color.Ivory, 0.45),
		Size = UDim2.new(1, 0, 0, 2),
	}, fill)
	local text: TextLabel? = nil
	if opts.ShowText == true then
		text = PixelComponents.Label(root, "", "Number", {
			Name = "Text",
			Size = UDim2.fromScale(1, 1),
			TextSize = opts.TextSize or Theme.TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
		})
		local shadowStroke: UIStroke = New("UIStroke", { Color = Color.Ink, Thickness = 2 }, text)
		shadowStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	end
	root.Parent = parent

	local currentTween: Tween? = nil
	local handle: BarHandle = {
		Root = root,
		SetValue = function(_self: BarHandle, fraction: number, instant: boolean?)
			local clamped = if fraction ~= fraction then 0 else math.clamp(fraction, 0, 1)
			if currentTween ~= nil then
				currentTween:Cancel()
				currentTween = nil
			end
			if instant == true or not root:IsDescendantOf(game) then
				fill.Size = UDim2.fromScale(clamped, 1)
			else
				currentTween = PixelComponents.Tween(fill, 0.25, { Size = UDim2.fromScale(clamped, 1) })
			end
		end,
		SetText = function(_self: BarHandle, value: string)
			if text ~= nil then
				text.Text = value
			end
		end,
		SetColor = function(_self: BarHandle, color: Color3)
			fill.BackgroundColor3 = color
			shine.BackgroundColor3 = color:Lerp(Color.Ivory, 0.45)
		end,
	}
	return handle
end

-- =====================================================================
-- Pílula de pendência (BadgePill)
-- =====================================================================

export type PillHandle = {
	Root: Frame,
	SetCount: (self: PillHandle, count: number) -> (),
}

-- count > 0 mostra o número (9+), count < 0 mostra "!", 0 esconde.
function PixelComponents.BadgePill(parent: Instance?, options: { Position: UDim2?, AnchorPoint: Vector2? }?): PillHandle
	local opts: { Position: UDim2?, AnchorPoint: Vector2? } = options or {}
	local root: Frame = New("Frame", {
		Name = "BadgePill",
		BackgroundColor3 = Color.Ink,
		AnchorPoint = opts.AnchorPoint or Vector2.new(1, 0),
		Position = opts.Position or UDim2.new(1, 4, 0, -4),
		Size = UDim2.fromOffset(30, 30),
		Visible = false,
		ZIndex = 5,
	})
	New("Frame", {
		Name = "Fill",
		BackgroundColor3 = Color.Ember,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(1, -4, 1, -4),
		ZIndex = 5,
	}, root)
	local label = PixelComponents.Label(root, "", "Number", {
		Size = UDim2.fromScale(1, 1),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
	})
	label.ZIndex = 6
	root.Parent = parent
	return {
		Root = root,
		SetCount = function(_self: PillHandle, count: number)
			root.Visible = count ~= 0
			if count < 0 then
				label.Text = "!"
			elseif count > 9 then
				label.Text = "9+"
			else
				label.Text = tostring(count)
			end
		end,
	}
end

-- =====================================================================
-- Tooltip (hover no PC; toque longo ou botão "i" no celular)
-- =====================================================================

local tooltipFrame: Frame? = nil
local tooltipLabel: TextLabel? = nil
local tooltipOutside: RBXScriptConnection? = nil

function PixelComponents.HideTooltip()
	local frame = tooltipFrame
	if frame ~= nil then
		frame.Visible = false
	end
	local outside = tooltipOutside
	if outside ~= nil then
		outside:Disconnect()
		tooltipOutside = nil
	end
end

function PixelComponents.ShowTooltip(text: string, anchor: GuiObject)
	local host = ModalHost.Get()
	if host == nil then
		return
	end
	if tooltipFrame == nil or tooltipFrame.Parent ~= host then
		local handle = PixelComponents.PixelFrame(host, { Style = "Card", Name = "Tooltip", Accent = Color.Brass })
		handle.Root.AutomaticSize = Enum.AutomaticSize.XY
		handle.Root.Size = UDim2.fromOffset(0, 0)
		handle.Root.ZIndex = 50
		handle.Content.AutomaticSize = Enum.AutomaticSize.XY
		handle.Content.Size = UDim2.fromOffset(0, 0)
		handle.Content.Position = UDim2.fromOffset(0, 0)
		-- Moldura sem Padding nativo: o label empurra o tamanho e o Root acompanha com margem fixa.
		New("UIPadding", {
			PaddingLeft = UDim.new(0, 12),
			PaddingRight = UDim.new(0, 12),
			PaddingTop = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
		}, handle.Content)
		New("UISizeConstraint", { MaxSize = Vector2.new(420, 400) }, handle.Root)
		local body = PixelComponents.Label(handle.Content, "", "Body", { Wrap = true, TextSize = Theme.TextSize.Small })
		body.AutomaticSize = Enum.AutomaticSize.XY
		body.Size = UDim2.fromOffset(0, 0)
		tooltipFrame = handle.Root
		tooltipLabel = body
	end
	local frame = tooltipFrame :: Frame
	local label = tooltipLabel :: TextLabel
	label.Text = text
	frame.Visible = true
	-- Posição depois do layout: abaixo do alvo, ou acima se não couber; sempre dentro do host.
	task.defer(function()
		if not frame.Visible then
			return
		end
		local hostSize = host.AbsoluteSize
		local scale = Viewport.Scale()
		local anchorPos = (anchor.AbsolutePosition - host.AbsolutePosition) / scale
		local anchorSize = anchor.AbsoluteSize / scale
		local size = frame.AbsoluteSize / scale
		local designWidth = hostSize.X / scale
		local designHeight = hostSize.Y / scale
		local x = math.clamp(anchorPos.X + anchorSize.X / 2 - size.X / 2, 8, math.max(8, designWidth - size.X - 8))
		local y = anchorPos.Y + anchorSize.Y + 8
		if y + size.Y > designHeight - 8 then
			y = math.max(8, anchorPos.Y - size.Y - 8)
		end
		frame.Position = UDim2.fromOffset(x, y)
	end)
	local outside = tooltipOutside
	if outside ~= nil then
		outside:Disconnect()
	end
	-- Toque/clique em qualquer lugar fecha (o primeiro evento depois de abrir é ignorado pelo defer).
	task.defer(function()
		if frame.Visible then
			local previous = tooltipOutside
			if previous ~= nil then
				previous:Disconnect()
			end
			tooltipOutside = UserInputService.InputBegan:Connect(function(input: InputObject)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					PixelComponents.HideTooltip()
				end
			end)
		end
	end)
end

-- Hover no PC (atraso curto) e toque longo (0,45 s) no celular.
function PixelComponents.AttachTooltip(object: GuiObject, textSource: string | (() -> string), trove: Trove.Trove?)
	local function resolve(): string
		if type(textSource) == "function" then
			return (textSource :: () -> string)()
		end
		return textSource :: string
	end
	local pending: thread? = nil
	local function cancel()
		if pending ~= nil then
			task.cancel(pending)
			pending = nil
		end
	end
	local function schedule(delay: number)
		cancel()
		pending = task.delay(delay, function()
			pending = nil
			local text = resolve()
			-- Texto vazio = sem dica agora (ex.: card sem dupla possível).
			if text ~= "" then
				PixelComponents.ShowTooltip(text, object)
			end
		end)
	end
	local connections: { RBXScriptConnection } = {
		object.MouseEnter:Connect(function()
			if UserInputService.PreferredInput == Enum.PreferredInput.KeyboardAndMouse then
				schedule(0.35)
			end
		end),
		object.MouseLeave:Connect(function()
			cancel()
			if UserInputService.PreferredInput == Enum.PreferredInput.KeyboardAndMouse then
				PixelComponents.HideTooltip()
			end
		end),
		object.InputBegan:Connect(function(input: InputObject)
			if input.UserInputType == Enum.UserInputType.Touch then
				schedule(0.45)
			end
		end),
		object.InputEnded:Connect(function(input: InputObject)
			if input.UserInputType == Enum.UserInputType.Touch then
				cancel()
			end
		end),
	}
	if trove ~= nil then
		trove:Add(function()
			cancel()
			for _, connection in connections do
				connection:Disconnect()
			end
		end)
	end
end

-- Botão "i" de 44 px: toque para ver a explicação (substitui o hover no celular).
function PixelComponents.InfoButton(
	parent: Instance?,
	textSource: string | (() -> string),
	options: { Position: UDim2?, LayoutOrder: number?, AnchorPoint: Vector2? }?
): TextButton
	local opts: { Position: UDim2?, LayoutOrder: number?, AnchorPoint: Vector2? } = options or {}
	local button: TextButton = New("TextButton", {
		Name = "Info",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromOffset(44, 44),
		Position = opts.Position or UDim2.fromOffset(0, 0),
		AnchorPoint = opts.AnchorPoint or Vector2.zero,
		LayoutOrder = opts.LayoutOrder or 0,
		SelectionImageObject = Theme.SelectionImage(),
	})
	local constraint: UISizeConstraint = New("UISizeConstraint", {}, button)
	Viewport.TrackTouchHeight(constraint, 44)
	addLayer(button, 6, 4, Color.Ink, "Outline")
	addLayer(button, 8, 4, Color.SurfaceHi, "Fill")
	local mark = PixelComponents.Label(button, "i", "Title", {
		Size = UDim2.fromScale(1, 1),
		TextSize = Theme.TextSize.Body,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.BrassHi,
	})
	mark.ZIndex = 2
	button.Activated:Connect(function()
		AudioController.PlaySfx("UiClick")
		local text = if type(textSource) == "function" then (textSource :: () -> string)() else textSource :: string
		PixelComponents.ShowTooltip(text, button)
	end)
	button.Parent = parent
	return button
end

return PixelComponents
