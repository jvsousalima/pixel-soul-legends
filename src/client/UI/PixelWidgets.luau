--!strict
--[[
	PixelWidgets.luau — Componentes compostos da UI pixel-art (Agente 5): CurrencyPill, UnitCard, Tabs,
	Toggle, Slider, EmptyState, ScrollArea, KeyHint e GridPager. Usa o PixelCore.
]]

local UserInputService = game:GetService("UserInputService")

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local AudioController = require("../Controllers/AudioController")
local Core = require("./PixelCore")
local Theme = require("./Theme")
local Viewport = require("./Viewport")
local Format = require("./Format")
local Lookup = require("./Lookup")
local InputActions = require("./InputActions")
local LayoutMath = require("./LayoutMath")

local Color = Theme.Color
local New = Core.New

local PixelWidgets = {}

-- =====================================================================
-- Rolagem
-- =====================================================================

export type ScrollOptions = {
	Size: UDim2?,
	Position: UDim2?,
	Gap: number?,
	Padding: number?,
	Name: string?,
	LayoutOrder: number?,
	Horizontal: boolean?,
}

export type ScrollHandle = {
	Scroll: ScrollingFrame,
	List: UIListLayout,
}

-- Lista vertical rolável (ou horizontal) que nunca corta conteúdo: o canvas cresce sozinho.
function PixelWidgets.ScrollArea(parent: Instance?, options: ScrollOptions?): ScrollHandle
	local opts: ScrollOptions = options or {}
	local horizontal = opts.Horizontal == true
	local scroll: ScrollingFrame = New("ScrollingFrame", {
		Name = opts.Name or "Scroll",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = opts.Size or UDim2.fromScale(1, 1),
		Position = opts.Position or UDim2.fromOffset(0, 0),
		LayoutOrder = opts.LayoutOrder or 0,
		CanvasSize = UDim2.fromOffset(0, 0),
		AutomaticCanvasSize = if horizontal then Enum.AutomaticSize.X else Enum.AutomaticSize.Y,
		ScrollingDirection = if horizontal then Enum.ScrollingDirection.X else Enum.ScrollingDirection.Y,
		ScrollBarThickness = 10,
		ScrollBarImageColor3 = Color.BrassHi,
		ElasticBehavior = Enum.ElasticBehavior.WhenScrollable,
		VerticalScrollBarInset = Enum.ScrollBarInset.None,
	})
	Core.Tag(scroll, Theme.Tag.Scroll)
	local list: UIListLayout = New("UIListLayout", {
		Padding = UDim.new(0, opts.Gap or Theme.Metric.Gap),
		SortOrder = Enum.SortOrder.LayoutOrder,
		FillDirection = if horizontal then Enum.FillDirection.Horizontal else Enum.FillDirection.Vertical,
	}, scroll)
	local pad = opts.Padding or 0
	New("UIPadding", {
		PaddingLeft = UDim.new(0, pad),
		PaddingTop = UDim.new(0, pad),
		PaddingBottom = UDim.new(0, pad),
		PaddingRight = UDim.new(0, if horizontal then pad else pad + 12),
	}, scroll)
	scroll.Parent = parent
	return { Scroll = scroll, List = list }
end

-- =====================================================================
-- Pílula de moeda
-- =====================================================================

export type CurrencyPillHandle = {
	Root: Frame,
	SetValue: (self: CurrencyPillHandle, value: number, animate: boolean?) -> (),
}

local CURRENCY_TIPS: { [string]: string } = {
	Gold = "Ouro: moeda de progresso (subir de nível, despertar).",
	BoundGems = "Gemas Vinculadas: ganhas jogando (códigos, missões, offline). Servem para Summons e não podem ser negociadas.",
	PremiumGems = "Gemas Premium: compradas com Robux. Não podem ser negociadas e não pagam Summons onde itens aleatórios pagos são restritos.",
	MarketShards = "Fragmentos de Mercado: moeda de conteúdo avançado (Etapa 2).",
}

function PixelWidgets.CurrencyPill(
	parent: Instance?,
	currencyId: string,
	options: { Size: UDim2?, LayoutOrder: number? }?
): CurrencyPillHandle
	local opts: { Size: UDim2?, LayoutOrder: number? } = options or {}
	local accent = Theme.CurrencyColor[currencyId] or Color.Muted
	local frame = Core.PixelFrame(parent, {
		Style = "Card",
		Accent = accent:Lerp(Color.Ink, 0.45),
		Fill = Color.Deep,
		Name = "Pill_" .. currencyId,
		Size = opts.Size or UDim2.fromOffset(176, 48),
		LayoutOrder = opts.LayoutOrder,
	})
	local iconHolder: Frame = New("Frame", {
		Name = "Icon",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 4, 0.5, 0),
		Size = UDim2.fromOffset(36, 36),
	}, frame.Content)
	SpriteRenderer.CreateIcon(iconHolder, currencyId)
	if currencyId == "BoundGems" then
		-- Cadeado: gema vinculada (não negociável) fica inconfundível ao lado da Premium.
		local lockHolder: Frame = New("Frame", {
			Name = "Lock",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, 4, 1, 4),
			Size = UDim2.fromOffset(18, 18),
			ZIndex = 3,
		}, iconHolder)
		SpriteRenderer.CreateIcon(lockHolder, "Lock")
	end
	local value = Core.Label(frame.Content, "0", "Number", {
		Name = "Value",
		Position = UDim2.fromOffset(46, 0),
		Size = UDim2.new(1, -50, 1, 0),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Right,
		Color = accent,
	})
	local scale: UIScale = New("UIScale", { Scale = 1 }, value)
	frame.Root.Active = true
	Core.AttachTooltip(frame.Root, CURRENCY_TIPS[currencyId] or currencyId, nil)

	local current: number? = nil
	local handle: CurrencyPillHandle = {
		Root = frame.Root,
		SetValue = function(_self: CurrencyPillHandle, newValue: number, animate: boolean?)
			local previous = current
			current = newValue
			value.Text = Format.Number(newValue)
			if animate == true and previous ~= nil and previous ~= newValue then
				scale.Scale = 1.25
				Core.Tween(scale, 0.3, { Scale = 1 }, Enum.EasingStyle.Back)
			end
		end,
	}
	return handle
end

-- =====================================================================
-- Card de unidade
-- =====================================================================

export type UnitCardOptions = {
	DefId: string,
	Kind: "Hero" | "Pet",
	Rarity: string,
	Element: string,
	Role: string?,
	Level: number?,
	Count: number?, -- cópias extras (x3)
	Locked: boolean?,
	Equipped: boolean?,
	Selected: boolean?,
	Awakened: boolean?,
	Shiny: boolean?,
	Silhouette: boolean?,
	Dim: boolean?,
	Size: UDim2?,
	LayoutOrder: number?,
	OnClick: (() -> ())?,
}

export type UnitCardHandle = {
	Button: TextButton,
	SetSelected: (self: UnitCardHandle, selected: boolean) -> (),
	Destroy: (self: UnitCardHandle) -> (),
}

PixelWidgets.UnitCardSize = Vector2.new(112, 152)

function PixelWidgets.UnitCard(parent: Instance?, options: UnitCardOptions): UnitCardHandle
	local rarityColor = Lookup.RarityColor(options.Rarity)
	local silhouette = options.Silhouette == true
	local button: TextButton = New("TextButton", {
		Name = "UnitCard",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = options.Size or UDim2.fromOffset(PixelWidgets.UnitCardSize.X, PixelWidgets.UnitCardSize.Y),
		LayoutOrder = options.LayoutOrder or 0,
		SelectionImageObject = Theme.SelectionImage(),
	})
	-- O card é desenhado em 112x152 e escalado para qualquer tamanho (revelação do Summon, grades).
	local holder: Frame = New("Frame", {
		Name = "Scaler",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(PixelWidgets.UnitCardSize.X, PixelWidgets.UnitCardSize.Y),
	}, button)
	local cardScale: UIScale = New("UIScale", { Scale = 1 }, holder)
	local function fitScale()
		local absolute = button.AbsoluteSize
		local rootScale = math.max(Viewport.Scale(), 0.01)
		local fit = math.min(
			absolute.X / rootScale / PixelWidgets.UnitCardSize.X,
			absolute.Y / rootScale / PixelWidgets.UnitCardSize.Y
		)
		if fit > 0.05 then
			cardScale.Scale = fit
		end
	end
	button:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitScale)
	local frame = Core.PixelFrame(holder, {
		Style = "Card",
		Accent = if silhouette then Color.SurfaceHi else rarityColor,
		Name = "Frame",
		PadX = 0,
	})
	local content = frame.Content

	local name = if silhouette then "???" else Lookup.NameOf(options.DefId)
	Core.Label(content, name, "Body", {
		Name = "Name",
		Size = UDim2.new(1, 0, 0, 44),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Wrap = true,
		Truncate = true,
		Color = if silhouette then Color.Muted else nil,
	})

	local portraitBox: Frame = New("Frame", {
		Name = "Portrait",
		BackgroundColor3 = if silhouette then Color.Deep else Lookup.RarityBackground(options.Rarity),
		Position = UDim2.fromOffset(0, 46),
		Size = UDim2.new(1, 0, 0, 70),
		ClipsDescendants = true,
	}, content)
	local portraitInner: Frame = New("Frame", {
		Name = "Sprite",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(4, 4),
		Size = UDim2.new(1, -8, 1, -8),
	}, portraitBox)
	SpriteRenderer.CreatePortrait(portraitInner, options.DefId, {
		Awakened = options.Awakened,
		Shiny = options.Shiny,
		Silhouette = silhouette,
	})

	if not silhouette then
		local elementHolder: Frame = New("Frame", {
			Name = "Element",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(3, 3),
			Size = UDim2.fromOffset(24, 24),
			ZIndex = 3,
		}, portraitBox)
		SpriteRenderer.CreateIcon(elementHolder, options.Element)
		if options.Role ~= nil then
			local roleHolder: Frame = New("Frame", {
				Name = "Role",
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.new(1, -3, 0, 3),
				Size = UDim2.fromOffset(24, 24),
				ZIndex = 3,
			}, portraitBox)
			SpriteRenderer.CreateIcon(roleHolder, options.Role)
		end
		if options.Equipped == true then
			local tag: Frame = New("Frame", {
				Name = "EquippedTag",
				BackgroundColor3 = Color.Teal,
				AnchorPoint = Vector2.new(0, 1),
				Position = UDim2.fromScale(0, 1),
				Size = UDim2.new(1, 0, 0, 22),
				ZIndex = 4,
			}, portraitBox)
			Core.Label(tag, "EM USO", "Ink", {
				Size = UDim2.fromScale(1, 1),
				TextSize = Theme.TextSize.Small,
				AlignX = Enum.TextXAlignment.Center,
			}).ZIndex =
				5
		end
		if options.Shiny == true then
			Core.Label(portraitBox, "SHINY", "Title", {
				Position = UDim2.new(0, 3, 1, -28),
				Size = UDim2.fromOffset(60, 24),
				TextSize = Theme.TextSize.Small,
				Color = Color.BrassHi,
			}).ZIndex =
				4
		end

		local bottom: Frame = New("Frame", {
			Name = "Bottom",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(0, 118),
			Size = UDim2.new(1, 0, 0, 24),
		}, content)
		if options.Level ~= nil then
			Core.Label(bottom, `Nv {options.Level}`, "Number", {
				Position = UDim2.fromOffset(4, 0),
				Size = UDim2.fromScale(0.62, 1),
				TextSize = Theme.TextSize.Small,
				Color = Color.BrassHi,
			})
		end
		if (options.Count or 0) > 1 then
			Core.Label(bottom, `x{options.Count}`, "Number", {
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.fromScale(1, 0),
				Size = UDim2.fromScale(0.38, 1),
				TextSize = Theme.TextSize.Small,
				AlignX = Enum.TextXAlignment.Right,
			})
		end
		if options.Locked == true then
			local lockHolder: Frame = New("Frame", {
				Name = "Lock",
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.fromScale(1, 0.5),
				Size = UDim2.fromOffset(22, 22),
			}, bottom)
			SpriteRenderer.CreateIcon(lockHolder, "Lock")
		end
	end

	if options.Dim == true then
		New("Frame", {
			Name = "Dim",
			BackgroundColor3 = Color.Ink,
			BackgroundTransparency = 0.45,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 8,
		}, content)
	end

	local selectedStroke: Frame = New("Frame", {
		Name = "Selected",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = options.Selected == true,
		ZIndex = 9,
	}, button)
	New("UIStroke", {
		Color = Color.BrassHi,
		Thickness = 4,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, selectedStroke)

	local onClick = options.OnClick
	button.Activated:Connect(function()
		AudioController.PlaySfx("UiClick")
		if onClick ~= nil then
			onClick()
		end
	end)
	button.Parent = parent
	fitScale()
	return {
		Button = button,
		SetSelected = function(_self: UnitCardHandle, selected: boolean)
			selectedStroke.Visible = selected
		end,
		Destroy = function(_self: UnitCardHandle)
			button:Destroy()
		end,
	}
end

-- =====================================================================
-- Abas
-- =====================================================================

export type TabSpec = {
	Id: string,
	Text: string,
}

export type TabsOptions = {
	Tabs: { TabSpec },
	Initial: string?,
	OnSelect: (id: string) -> (),
	Size: UDim2?,
	Position: UDim2?,
	LayoutOrder: number?,
}

export type TabsHandle = {
	Root: Frame,
	Select: (self: TabsHandle, id: string, silent: boolean?) -> (),
	Current: (self: TabsHandle) -> string,
	SetBadge: (self: TabsHandle, id: string, count: number) -> (),
}

function PixelWidgets.Tabs(parent: Instance?, options: TabsOptions): TabsHandle
	local count = math.max(1, #options.Tabs)
	local gap = Theme.Metric.Gap
	local root: Frame = New("Frame", {
		Name = "Tabs",
		BackgroundTransparency = 1,
		Size = options.Size or UDim2.new(1, 0, 0, 52),
		Position = options.Position or UDim2.fromOffset(0, 0),
		LayoutOrder = options.LayoutOrder or 0,
	})
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, gap),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, root)
	local buttons: { [string]: Core.ButtonHandle } = {}
	local pills: { [string]: Core.PillHandle } = {}
	local current = options.Initial or (options.Tabs[1] and options.Tabs[1].Id) or ""

	local function paint()
		for id, handle in buttons do
			handle:SetVariant(if id == current then "Primary" else "Ghost")
		end
	end

	local handle: TabsHandle
	for index, tab in options.Tabs do
		local button = Core.PixelButton(root, {
			Text = tab.Text,
			Variant = "Ghost",
			Name = "Tab_" .. tab.Id,
			Size = UDim2.new(1 / count, -gap * (count - 1) / count, 1, 0),
			LayoutOrder = index,
			MinHeight = 48,
			Silent = true,
			OnClick = function()
				if tab.Id ~= current then
					AudioController.PlaySfx("UiClick")
					current = tab.Id
					paint()
					options.OnSelect(tab.Id)
				end
			end,
		})
		buttons[tab.Id] = button
		pills[tab.Id] = Core.BadgePill(button.Button)
	end
	paint()

	handle = {
		Root = root,
		Select = function(_self: TabsHandle, id: string, silent: boolean?)
			if buttons[id] == nil or current == id then
				return
			end
			current = id
			paint()
			if silent ~= true then
				options.OnSelect(id)
			end
		end,
		Current = function(_self: TabsHandle)
			return current
		end,
		SetBadge = function(_self: TabsHandle, id: string, badgeCount: number)
			local pill = pills[id]
			if pill ~= nil then
				pill:SetCount(badgeCount)
			end
		end,
	}
	root.Parent = parent
	return handle
end

-- =====================================================================
-- Toggle
-- =====================================================================

export type ToggleOptions = {
	Text: string,
	Description: string?,
	Value: boolean,
	OnChanged: (value: boolean) -> (),
	LayoutOrder: number?,
	Size: UDim2?,
}

export type ToggleHandle = {
	Root: TextButton,
	Set: (self: ToggleHandle, value: boolean) -> (),
	SetEnabled: (self: ToggleHandle, enabled: boolean) -> (),
	SetDescription: (self: ToggleHandle, text: string) -> (),
}

function PixelWidgets.Toggle(parent: Instance?, options: ToggleOptions): ToggleHandle
	local value = options.Value
	local enabled = true
	local row: TextButton = New("TextButton", {
		Name = "Toggle",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = options.Size or UDim2.new(1, 0, 0, 64),
		LayoutOrder = options.LayoutOrder or 0,
		SelectionImageObject = Theme.SelectionImage(),
	})
	local constraint: UISizeConstraint = New("UISizeConstraint", {}, row)
	Viewport.TrackTouchHeight(constraint, 56)
	local label = Core.Label(row, options.Text, "Body", {
		Position = UDim2.fromOffset(0, 4),
		Size = UDim2.new(1, -100, 0, 28),
		TextSize = Theme.TextSize.Body,
		Truncate = true,
	})
	local description = Core.Label(row, options.Description or "", "Muted", {
		Position = UDim2.fromOffset(0, 32),
		Size = UDim2.new(1, -100, 0, 26),
		TextSize = Theme.TextSize.Small,
		Truncate = true,
	})
	description.Visible = options.Description ~= nil
	local track: Frame = New("Frame", {
		Name = "Track",
		BackgroundColor3 = Color.Ink,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.fromScale(1, 0.5),
		Size = UDim2.fromOffset(84, 40),
	}, row)
	local trackFill: Frame = New("Frame", {
		Name = "Fill",
		BackgroundColor3 = Color.Deep,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(1, -4, 1, -4),
	}, track)
	local knob: Frame = New("Frame", {
		Name = "Knob",
		BackgroundColor3 = Color.Ivory,
		Position = UDim2.fromOffset(4, 4),
		Size = UDim2.fromOffset(32, 28),
	}, trackFill)

	local function paint()
		trackFill.BackgroundColor3 = if value then Color.Teal else Color.Deep
		knob.Position = if value then UDim2.new(1, -36, 0, 4) else UDim2.fromOffset(4, 4)
		knob.BackgroundColor3 = if enabled then Color.Ivory else Color.Muted
		label.TextTransparency = if enabled then 0 else 0.4
	end
	paint()

	row.Activated:Connect(function()
		if not enabled then
			return
		end
		AudioController.PlaySfx("UiClick")
		value = not value
		paint()
		options.OnChanged(value)
	end)
	row.Parent = parent
	return {
		Root = row,
		Set = function(_self: ToggleHandle, newValue: boolean)
			value = newValue
			paint()
		end,
		SetEnabled = function(_self: ToggleHandle, newEnabled: boolean)
			enabled = newEnabled
			paint()
		end,
		SetDescription = function(_self: ToggleHandle, text: string)
			description.Text = text
			description.Visible = text ~= ""
		end,
	}
end

-- =====================================================================
-- Slider
-- =====================================================================

export type SliderOptions = {
	Text: string,
	Min: number,
	Max: number,
	Value: number,
	Step: number?,
	Display: ((value: number) -> string)?,
	OnChanged: ((value: number) -> ())?, -- ao arrastar (prévia)
	OnCommit: ((value: number) -> ())?, -- ao soltar (persistir)
	LayoutOrder: number?,
}

export type SliderHandle = {
	Root: Frame,
	Set: (self: SliderHandle, value: number) -> (),
}

function PixelWidgets.Slider(parent: Instance?, options: SliderOptions): SliderHandle
	local range = math.max(options.Max - options.Min, 1e-6)
	local value = math.clamp(options.Value, options.Min, options.Max)
	local display = options.Display
		or function(number: number): string
			return Format.Percent((number - options.Min) / range, 0)
		end
	local root: Frame = New("Frame", {
		Name = "Slider",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 84),
		LayoutOrder = options.LayoutOrder or 0,
	})
	Core.Label(root, options.Text, "Body", {
		Size = UDim2.new(0.6, 0, 0, 28),
		TextSize = Theme.TextSize.Body,
	})
	local valueLabel = Core.Label(root, display(value), "Number", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0.4, 0, 0, 28),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Right,
		Color = Color.BrassHi,
	})
	local hit: TextButton = New("TextButton", {
		Name = "Hit",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Position = UDim2.fromOffset(0, 32),
		Size = UDim2.new(1, 0, 0, 48),
		SelectionImageObject = Theme.SelectionImage(),
	}, root)
	local constraint: UISizeConstraint = New("UISizeConstraint", {}, hit)
	Viewport.TrackTouchHeight(constraint, 48)
	local bar: Frame = New("Frame", {
		Name = "Bar",
		BackgroundColor3 = Color.Ink,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.new(1, 0, 0, 16),
	}, hit)
	local barFill: Frame = New("Frame", {
		Name = "Fill",
		BackgroundColor3 = Color.Teal,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(0, 0, 1, -4),
	}, bar)
	local knob: Frame = New("Frame", {
		Name = "Knob",
		BackgroundColor3 = Color.BrassHi,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(20, 36),
		ZIndex = 3,
	}, hit)
	New("UIStroke", { Color = Color.Ink, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, knob)

	local function fractionOf(v: number): number
		return (v - options.Min) / range
	end
	local function paint()
		local fraction = fractionOf(value)
		barFill.Size = UDim2.new(fraction, 0, 1, -4)
		knob.Position = UDim2.fromScale(fraction, 0.5)
		valueLabel.Text = display(value)
	end
	paint()

	local function valueFromX(x: number): number
		local width = math.max(hit.AbsoluteSize.X, 1)
		local fraction = math.clamp((x - hit.AbsolutePosition.X) / width, 0, 1)
		local raw = options.Min + fraction * range
		local step = options.Step
		if step ~= nil and step > 0 then
			raw = options.Min + math.floor((raw - options.Min) / step + 0.5) * step
		end
		return math.clamp(raw, options.Min, options.Max)
	end

	local dragging: InputObject? = nil
	local moveConnection: RBXScriptConnection? = nil
	local endConnection: RBXScriptConnection? = nil

	local function stopDragging()
		if moveConnection ~= nil then
			moveConnection:Disconnect()
			moveConnection = nil
		end
		if endConnection ~= nil then
			endConnection:Disconnect()
			endConnection = nil
		end
		if dragging ~= nil then
			dragging = nil
			local commit = options.OnCommit
			if commit ~= nil then
				commit(value)
			end
		end
	end

	local function update(x: number)
		local newValue = valueFromX(x)
		if newValue ~= value then
			value = newValue
			paint()
			local changed = options.OnChanged
			if changed ~= nil then
				changed(value)
			end
		end
	end

	hit.InputBegan:Connect(function(input: InputObject)
		if
			input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch
		then
			return
		end
		stopDragging()
		dragging = input
		update(input.Position.X)
		moveConnection = UserInputService.InputChanged:Connect(function(changed: InputObject)
			if
				changed == dragging
				or (
					changed.UserInputType == Enum.UserInputType.MouseMovement
					and dragging ~= nil
					and dragging.UserInputType == Enum.UserInputType.MouseButton1
				)
			then
				update(changed.Position.X)
			end
		end)
		endConnection = UserInputService.InputEnded:Connect(function(ended: InputObject)
			if ended == dragging then
				stopDragging()
			end
		end)
	end)
	-- Sem arrastar ativo ao destruir: solta as conexões globais.
	root.Destroying:Connect(function()
		dragging = nil
		stopDragging()
	end)

	root.Parent = parent
	return {
		Root = root,
		Set = function(_self: SliderHandle, newValue: number)
			if dragging == nil then
				value = math.clamp(newValue, options.Min, options.Max)
				paint()
			end
		end,
	}
end

-- =====================================================================
-- Estado vazio e dica de tecla
-- =====================================================================

function PixelWidgets.EmptyState(parent: Instance?, text: string, iconKey: string?): Frame
	local root: Frame = New("Frame", {
		Name = "EmptyState",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 150),
	})
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, root)
	local holder: Frame = New("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(56, 56),
		LayoutOrder = 1,
	}, root)
	SpriteRenderer.CreateIcon(holder, iconKey or "Question")
	Core.Label(root, text, "Muted", {
		Size = UDim2.fromScale(0.9, 0),
		Wrap = true,
		AlignX = Enum.TextXAlignment.Center,
		LayoutOrder = 2,
		TextSize = Theme.TextSize.Body,
	})
	root.Parent = parent
	return root
end

-- Dica de tecla/botão do gamepad ligada a uma InputAction; some quando a entrada preferida é toque.
function PixelWidgets.KeyHint(
	parent: Instance?,
	actionName: InputActions.ActionName,
	options: { Position: UDim2?, AnchorPoint: Vector2?, Size: UDim2? }?
): InputActionLabel
	local opts: { Position: UDim2?, AnchorPoint: Vector2?, Size: UDim2? } = options or {}
	local hint: InputActionLabel = New("InputActionLabel", {
		Name = "KeyHint",
		BackgroundColor3 = Color.Ink,
		BackgroundTransparency = 0.15,
		AnchorPoint = opts.AnchorPoint or Vector2.zero,
		Position = opts.Position or UDim2.fromOffset(0, 0),
		Size = opts.Size or UDim2.fromOffset(32, 32),
		FontFace = Theme.Font.BodyBold,
		TextColor3 = Color.BrassHi,
		TextSize = Theme.TextSize.Small,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextYAlignment = Enum.TextYAlignment.Center,
		ZIndex = 6,
	})
	hint.InputAction = InputActions.Get(actionName)
	Viewport.TrackKeyHint(hint)
	hint.Parent = parent
	return hint
end

-- =====================================================================
-- Grade paginada
-- =====================================================================

export type PagerOptions = {
	CellSize: Vector2,
	Gap: number?,
	PageSize: number,
	Render: (item: any, cell: Frame, trove: Trove.Trove) -> (),
	EmptyText: string?,
	Size: UDim2?,
	Position: UDim2?,
	LayoutOrder: number?,
}

export type PagerHandle = {
	Root: Frame,
	SetItems: (self: PagerHandle, items: { any }, keepPage: boolean?) -> (),
	Refresh: (self: PagerHandle) -> (),
	SetPage: (self: PagerHandle, page: number) -> (),
	Page: (self: PagerHandle) -> number,
	Destroy: (self: PagerHandle) -> (),
}

-- No máximo PageSize cards vivos por vez (cada retrato custa dezenas de Frames).
function PixelWidgets.GridPager(parent: Instance?, options: PagerOptions): PagerHandle
	local gap = options.Gap or 8
	local items: { any } = {}
	local page = 1
	local pageTrove = Trove.new()
	local barHeight = math.max(56, Viewport.MinTouch() + 8)

	local root: Frame = New("Frame", {
		Name = "GridPager",
		BackgroundTransparency = 1,
		Size = options.Size or UDim2.fromScale(1, 1),
		Position = options.Position or UDim2.fromOffset(0, 0),
		LayoutOrder = options.LayoutOrder or 0,
	})
	local scrollHandle = PixelWidgets.ScrollArea(root, {
		Name = "Grid",
		Size = UDim2.new(1, 0, 1, -barHeight),
	})
	scrollHandle.List:Destroy()
	local scroll = scrollHandle.Scroll
	New("UIGridLayout", {
		CellSize = UDim2.fromOffset(options.CellSize.X, options.CellSize.Y),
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
	PixelWidgets.EmptyState(emptyHolder, options.EmptyText or "Nada por aqui ainda.", "Question").Position =
		UDim2.fromScale(0, 0.2)

	local bar: Frame = New("Frame", {
		Name = "Bar",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, barHeight - 4),
	}, root)
	local pageLabel = Core.Label(bar, "1/1", "Number", {
		Size = UDim2.fromScale(1, 1),
		TextSize = Theme.TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
	})
	local rebuild: () -> ()
	local previous = Core.PixelButton(bar, {
		Text = "<",
		Variant = "Ghost",
		Size = UDim2.fromOffset(88, 48),
		OnClick = function()
			page -= 1
			rebuild()
		end,
	})
	local nextButton = Core.PixelButton(bar, {
		Text = ">",
		Variant = "Ghost",
		Size = UDim2.fromOffset(88, 48),
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		OnClick = function()
			page += 1
			rebuild()
		end,
	})

	rebuild = function()
		local pages = LayoutMath.PageCount(#items, options.PageSize)
		page = math.clamp(page, 1, pages)
		pageTrove:Clean()
		for _, child in scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		local first = (page - 1) * options.PageSize + 1
		local last = math.min(#items, first + options.PageSize - 1)
		for index = first, last do
			local cell: Frame = New("Frame", {
				Name = "Cell",
				BackgroundTransparency = 1,
				LayoutOrder = index,
			}, scroll)
			options.Render(items[index], cell, pageTrove)
		end
		scroll.CanvasPosition = Vector2.zero
		local empty = #items == 0
		emptyHolder.Visible = empty
		scroll.Visible = not empty
		bar.Visible = pages > 1
		scroll.Size = if pages > 1 then UDim2.new(1, 0, 1, -barHeight) else UDim2.fromScale(1, 1)
		pageLabel.Text = `{page}/{pages}`
		previous:SetEnabled(page > 1)
		nextButton:SetEnabled(page < pages)
	end
	rebuild()
	root.Parent = parent

	return {
		Root = root,
		SetItems = function(_self: PagerHandle, newItems: { any }, keepPage: boolean?)
			items = newItems
			if keepPage ~= true then
				page = 1
			end
			rebuild()
		end,
		Refresh = function(_self: PagerHandle)
			rebuild()
		end,
		SetPage = function(_self: PagerHandle, newPage: number)
			page = newPage
			rebuild()
		end,
		Page = function(_self: PagerHandle)
			return page
		end,
		Destroy = function(_self: PagerHandle)
			pageTrove:Destroy()
			root:Destroy()
		end,
	}
end

return PixelWidgets
