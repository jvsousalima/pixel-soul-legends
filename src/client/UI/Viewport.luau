--!strict
--[[
	Viewport.luau — Escala única, safe area e modo de entrada da UI (Agente 5).

	- UIScale único calculado do viewport ÚTIL (ScreenGui com ScreenInsets = CoreUISafeInsets, ou seja,
	  abaixo da topbar da Roblox e fora do notch). Base 1280x720, mín. 0.6, máx. 2 (LayoutMath).
	- Todas as ScreenGuis da UI criam seu Root por BindRoot e compartilham a mesma escala.
	- Adaptação por UserInputService.PreferredInput (nunca por TouchEnabled).
	- Alvos de toque: TrackTouchHeight mantém MinSize.Y >= 44 px efetivos quando a escala muda.
]]

local UserInputService = game:GetService("UserInputService")

local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local LayoutMath = require("./LayoutMath")

type RootRecord = {
	Root: Frame,
	UiScale: UIScale,
}

local roots: { RootRecord } = {}
local inputBound = false

local scale = 1
local pixelWidth = LayoutMath.BaseWidth
local pixelHeight = LayoutMath.BaseHeight
local compact = false
local notifyQueued = false

local changed: Signal.Signal<> = Signal.new()
local inputChanged: Signal.Signal<> = Signal.new()

-- Chaves fracas: o objeto some do registro quando a instância é coletada.
local touchHeights: { [UISizeConstraint]: number } = setmetatable({}, { __mode = "k" }) :: any
local inputVisible: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" }) :: any

local Viewport = {}

Viewport.Changed = changed
Viewport.InputChanged = inputChanged

local function applyTouchHeights()
	local minTouch = LayoutMath.MinTouchDesign(scale)
	for constraint, baseHeight in touchHeights do
		if constraint.Parent ~= nil then
			constraint.MinSize = Vector2.new(constraint.MinSize.X, math.max(baseHeight, minTouch))
		end
	end
end

local function applyInputVisibility()
	local visible = UserInputService.PreferredInput ~= Enum.PreferredInput.Touch
	for object in inputVisible do
		if object.Parent ~= nil then
			object.Visible = visible
		end
	end
end

local function applyRoots()
	for _, record in roots do
		record.UiScale.Scale = scale
		record.Root.Size = UDim2.fromScale(1 / scale, 1 / scale)
	end
end

-- Todas as ScreenGuis usam os mesmos insets, então qualquer uma serve de medida. Cada uma avisa por conta
-- própria porque a primeira (tela de carregamento) é destruída e não pode ser a única referência.
local function recompute(gui: ScreenGui)
	local size = gui.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 or (size.X == pixelWidth and size.Y == pixelHeight) then
		return
	end
	pixelWidth = size.X
	pixelHeight = size.Y
	scale = LayoutMath.ComputeScale(size.X, size.Y)
	compact = LayoutMath.IsCompact(size.X, size.Y)
	applyRoots()
	applyTouchHeights()
	-- Agrupa mudanças do mesmo frame (rotação, redimensionamento contínuo) em uma notificação.
	if not notifyQueued then
		notifyQueued = true
		task.defer(function()
			notifyQueued = false
			changed:Fire()
		end)
	end
end

-- Cria o Root escalado dentro de uma ScreenGui.
-- A conexão de medida pertence ao módulo (vive tanto quanto a UI), por isso não usa Trove.
-- measure = false: a ScreenGui não define a escala (a HUD tem insets diferentes das demais).
function Viewport.BindRoot(gui: ScreenGui, name: string, measure: boolean?): Frame
	local root = Instance.new("Frame")
	root.Name = name
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.Position = UDim2.fromScale(0, 0)
	root.Size = UDim2.fromScale(1, 1)
	local uiScale = Instance.new("UIScale")
	uiScale.Scale = scale
	uiScale.Parent = root
	root.Parent = gui
	table.insert(roots, { Root = root, UiScale = uiScale })

	if measure ~= false then
		gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			recompute(gui)
		end)
	end
	if not inputBound then
		inputBound = true
		UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
			applyInputVisibility()
			inputChanged:Fire()
		end)
	end
	if measure ~= false then
		recompute(gui)
	end
	applyRoots()
	return root
end

function Viewport.Scale(): number
	return scale
end

-- Tamanho do viewport útil em pixels.
function Viewport.PixelSize(): Vector2
	return Vector2.new(pixelWidth, pixelHeight)
end

-- Tamanho do viewport útil em unidades de design (o que o layout enxerga).
function Viewport.DesignSize(): Vector2
	local width, height = LayoutMath.DesignSize(pixelWidth, pixelHeight, scale)
	return Vector2.new(width, height)
end

function Viewport.IsCompact(): boolean
	return compact
end

function Viewport.PreferredInput(): Enum.PreferredInput
	return UserInputService.PreferredInput
end

function Viewport.IsTouch(): boolean
	return UserInputService.PreferredInput == Enum.PreferredInput.Touch
end

function Viewport.IsGamepad(): boolean
	local preferred = UserInputService.PreferredInput
	return preferred == Enum.PreferredInput.Gamepad or preferred == Enum.PreferredInput.MicroGamepad
end

-- Menor lado de um alvo de toque em unidades de design (44 px efetivos).
function Viewport.MinTouch(): number
	return LayoutMath.MinTouchDesign(scale)
end

function Viewport.PanelSize(): Vector2
	local design = Viewport.DesignSize()
	local width, height = LayoutMath.PanelSize(design.X, design.Y, compact)
	return Vector2.new(width, height)
end

-- Mantém constraint.MinSize.Y = max(baseHeight, 44 px efetivos) mesmo quando a escala muda.
function Viewport.TrackTouchHeight(constraint: UISizeConstraint, baseHeight: number)
	touchHeights[constraint] = baseHeight
	constraint.MinSize = Vector2.new(constraint.MinSize.X, math.max(baseHeight, LayoutMath.MinTouchDesign(scale)))
end

-- Dicas de tecla (InputActionLabel) só aparecem com teclado/gamepad.
function Viewport.TrackKeyHint(object: GuiObject)
	inputVisible[object] = true
	object.Visible = UserInputService.PreferredInput ~= Enum.PreferredInput.Touch
end

return Viewport
