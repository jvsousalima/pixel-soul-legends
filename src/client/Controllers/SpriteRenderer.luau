--!strict
--[[
	SpriteRenderer.luau — Sprites, retratos e ícones para a arena E para a UI (Agente 4).

	- Com id real no AssetRegistry: ImageLabel Pixelated (e animação de sprite sheet horizontal). Alias do pivot:
	  tinta (TintHex), escala nos pés (Scale), espelho (Faces vs. lado pedido) e aura dourada de awakening.
	- Sem id: fallback procedural do PixelGridFactory desenhado com Frames (retângulos mesclados).
	  A árvore de Frames de cada desenho é montada UMA vez (cache) e clonada a cada uso.
	- Nunca lança erro: defId desconhecido vira "?".
]]

local RunService = game:GetService("RunService")

local ClientTypes = require("../ClientTypes")
local AssetRegistry = require("@game/ReplicatedStorage/Shared/Modules/AssetRegistry")
local PixelGridFactory = require("@game/ReplicatedStorage/Shared/Modules/PixelGridFactory")
local EnemyCatalog = require("@game/ReplicatedStorage/Shared/Constants/EnemyCatalog")

type PixelGrid = PixelGridFactory.PixelGrid

type Template = {
	Root: Frame,
	Colors: { Color3 }, -- cor original de cada filho, na ordem de GetChildren()
}

local SILHOUETTE_COLOR = Color3.fromHex("#0B0A12")
local OVERLAP_PIXELS = 1

local colorCache: { [string]: Color3 } = {}
local templates: { [string]: Template } = {}

local function toColor(hex: string): Color3
	local cached: Color3? = colorCache[hex]
	if cached == nil then
		local created = Color3.fromHex(hex)
		colorCache[hex] = created
		return created
	end
	return cached
end

local function newRoot(): Frame
	local root = Instance.new("Frame")
	root.Name = "Sprite"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1
	ratio.Parent = root
	return root
end

local function buildTemplate(grid: PixelGrid): Template
	local root = newRoot()
	local colors: { Color3 } = {}
	local w, h = grid.Width, grid.Height
	local function filled(x: number, y: number): boolean
		return x < w and y < h and grid.Cells[y * w + x + 1] ~= ""
	end
	for _, rect in PixelGridFactory.Merge(grid) do
		local overlapX, overlapY = 0, 0
		for dy = 0, rect.H - 1 do
			if filled(rect.X + rect.W, rect.Y + dy) then
				overlapX = OVERLAP_PIXELS
				break
			end
		end
		for dx = 0, rect.W - 1 do
			if filled(rect.X + dx, rect.Y + rect.H) then
				overlapY = OVERLAP_PIXELS
				break
			end
		end
		local part = Instance.new("Frame")
		part.BorderSizePixel = 0
		part.Position = UDim2.fromScale(rect.X / w, rect.Y / h)
		part.Size = UDim2.new(rect.W / w, overlapX, rect.H / h, overlapY)
		local color = toColor(rect.Color)
		part.BackgroundColor3 = color
		part.Parent = root
		table.insert(colors, color)
	end
	return { Root = root, Colors = colors }
end

local function templateFor(key: string, makeGrid: () -> PixelGrid): Template
	local template = templates[key]
	if template == nil then
		template = buildTemplate(makeGrid())
		templates[key] = template
	end
	return template
end

-- =====================================================================
-- Sprite sheets animados (uma única conexão, só enquanto houver sprite animado)
-- =====================================================================

type Animated = {
	Label: ImageLabel,
	Spec: AssetRegistry.ImageSpec,
	StartedAt: number,
	LastFrame: number,
}

local animated: { [ImageLabel]: Animated } = {}
local animatedCount = 0
local animationConnection: RBXScriptConnection? = nil

local function stepAnimations()
	local now = os.clock()
	for _, item in animated do
		local frame = math.floor((now - item.StartedAt) * item.Spec.FPS) % item.Spec.FrameCount
		if frame ~= item.LastFrame then
			item.LastFrame = frame
			item.Label.ImageRectOffset = Vector2.new(frame * item.Spec.FrameWidth, 0)
		end
	end
end

local function unregisterAnimated(label: ImageLabel)
	if animated[label] ~= nil then
		animated[label] = nil
		animatedCount -= 1
		if animatedCount <= 0 and animationConnection ~= nil then
			animationConnection:Disconnect()
			animationConnection = nil
		end
	end
end

local function registerAnimated(label: ImageLabel, spec: AssetRegistry.ImageSpec)
	animated[label] = { Label = label, Spec = spec, StartedAt = os.clock(), LastFrame = -1 }
	animatedCount += 1
	if animationConnection == nil then
		animationConnection = RunService.Heartbeat:Connect(stepAnimations)
	end
	label.Destroying:Once(function()
		unregisterAnimated(label)
	end)
end

-- =====================================================================
-- Handles
-- =====================================================================

local function makeGridHandle(parent: Instance, template: Template, silhouette: boolean): ClientTypes.SpriteHandle
	local root = template.Root:Clone()
	local parts = root:GetChildren()
	local frames: { Frame } = {}
	for _, child in parts do
		if child:IsA("Frame") then
			table.insert(frames, child)
		end
	end
	local colors = template.Colors
	local lastStrength = 0
	local lastColor = Color3.new(1, 1, 1)
	local lastTransparency = 0
	local destroyed = false

	-- Dissolução pixelada (sem transparência parcial, que revelaria as emendas): escurece até a silhueta e os
	-- blocos somem em ordem determinística.
	local ranks: { number } = {}
	for index = 1, #frames do
		ranks[index] = (index * 0.6180339887) % 1
	end

	local function refresh()
		local darken = math.clamp(lastTransparency / 0.5, 0, 1) * 0.9
		local cut = math.clamp((lastTransparency - 0.4) / 0.6, 0, 1)
		for index, part in frames do
			local color = if silhouette then SILHOUETTE_COLOR else colors[index]
			if lastStrength > 0 then
				color = color:Lerp(lastColor, lastStrength)
			end
			if darken > 0 then
				color = color:Lerp(SILHOUETTE_COLOR, darken)
			end
			part.BackgroundColor3 = color
			part.Visible = cut <= 0 or ranks[index] >= cut
		end
	end

	local handle: ClientTypes.SpriteHandle = {
		Root = root,
		SetFlash = function(_self, color: Color3, strength: number)
			if destroyed or silhouette then
				return
			end
			strength = math.clamp(strength, 0, 1)
			if strength == lastStrength and (strength == 0 or color == lastColor) then
				return
			end
			lastStrength, lastColor = strength, color
			refresh()
		end,
		SetTransparency = function(_self, transparency: number)
			if destroyed then
				return
			end
			transparency = math.clamp(transparency, 0, 1)
			if transparency == lastTransparency then
				return
			end
			lastTransparency = transparency
			refresh()
		end,
		Destroy = function(_self)
			if not destroyed then
				destroyed = true
				root:Destroy()
			end
		end,
	}
	if silhouette then
		for _, part in frames do
			part.BackgroundColor3 = SILHOUETTE_COLOR
		end
	end
	root.Parent = parent
	return handle
end

local AURA_COLOR = Color3.fromHex("#F2C14A")

-- Posiciona uma ImageLabel dentro do quadrado 1:1: escala `scale` ancorada nos pés (centro/baixo), espelhada
-- com tamanho X negativo (Pixelated continua valendo).
local function placeImage(label: ImageLabel, scale: number, mirror: boolean, lift: number)
	label.AnchorPoint = Vector2.zero
	if mirror then
		label.Position = UDim2.fromScale(0.5 + scale * 0.5, 1 + lift - scale)
		label.Size = UDim2.fromScale(-scale, scale)
	else
		label.Position = UDim2.fromScale(0.5 - scale * 0.5, 1 + lift - scale)
		label.Size = UDim2.fromScale(scale, scale)
	end
end

local function makeImageHandle(
	parent: Instance,
	spec: AssetRegistry.ImageSpec,
	silhouette: boolean,
	mirror: boolean
): ClientTypes.SpriteHandle
	local root = newRoot()
	local scale = spec.Scale or 1
	local baseTint = if spec.TintHex ~= nil then toColor(spec.TintHex) else Color3.new(1, 1, 1)

	local function configure(label: ImageLabel)
		label.BackgroundTransparency = 1
		label.BorderSizePixel = 0
		label.Image = spec.Image
		label.ScaleType = Enum.ScaleType.Stretch
		label.ResampleMode = Enum.ResamplerMode.Pixelated
		if spec.FrameCount > 1 and spec.FrameWidth > 0 and spec.FrameHeight > 0 then
			label.ImageRectSize = Vector2.new(spec.FrameWidth, spec.FrameHeight)
			label.ImageRectOffset = Vector2.zero
		elseif spec.FrameWidth > 0 and spec.FrameHeight > 0 then
			label.ImageRectSize = Vector2.new(spec.FrameWidth, spec.FrameHeight)
			label.ImageRectOffset = Vector2.new(spec.RectX or 0, spec.RectY or 0)
		end
	end

	local halo: ImageLabel? = nil
	if spec.Aura == true and not silhouette then
		local glow = Instance.new("ImageLabel")
		glow.Name = "Aura"
		configure(glow)
		glow.ImageColor3 = AURA_COLOR
		glow.ImageTransparency = 0.45
		placeImage(glow, scale * 1.1, mirror, 0.02)
		glow.Parent = root
		halo = glow
	end

	local label = Instance.new("ImageLabel")
	label.Name = "Image"
	configure(label)
	label.ImageColor3 = if silhouette then SILHOUETTE_COLOR else baseTint
	placeImage(label, scale, mirror, 0)
	if spec.FrameCount > 1 and spec.FrameWidth > 0 and spec.FrameHeight > 0 then
		registerAnimated(label, spec)
	end
	label.Parent = root

	local destroyed = false
	local handle: ClientTypes.SpriteHandle = {
		Root = root,
		-- Flash vermelho/tinteado: a cor se mistura à tinta base (sem silhueta branca).
		SetFlash = function(_self, color: Color3, strength: number)
			if destroyed or silhouette then
				return
			end
			strength = math.clamp(strength, 0, 1)
			label.ImageColor3 = baseTint:Lerp(color, strength * 0.85)
		end,
		SetTransparency = function(_self, transparency: number)
			if not destroyed then
				label.ImageTransparency = transparency
				if halo ~= nil then
					halo.ImageTransparency = 0.45 + (1 - 0.45) * math.clamp(transparency, 0, 1)
				end
			end
		end,
		Destroy = function(_self)
			if not destroyed then
				destroyed = true
				unregisterAnimated(label)
				root:Destroy()
			end
		end,
	}
	root.Parent = parent
	return handle
end

-- =====================================================================
-- API
-- =====================================================================

local function unitKey(prefix: string, defId: string, options: ClientTypes.SpriteOptions?): string
	local awakened = options ~= nil and options.Awakened == true
	local shiny = options ~= nil and options.Shiny == true
	local facing = if options ~= nil and options.Facing ~= nil then options.Facing else "Auto"
	local silhouette = options ~= nil and options.Silhouette == true
	return `{prefix}|{defId}|{if awakened then 1 else 0}{if shiny then 1 else 0}{if silhouette then 1 else 0}|{facing}`
end

local function toFactoryOptions(options: ClientTypes.SpriteOptions?): PixelGridFactory.UnitOptions
	return {
		Awakened = options ~= nil and options.Awakened == true,
		Shiny = options ~= nil and options.Shiny == true,
		Facing = if options ~= nil then options.Facing else nil,
		Silhouette = options ~= nil and options.Silhouette == true,
	}
end

local function createUnit(
	parent: Instance,
	defId: string,
	options: ClientTypes.SpriteOptions?,
	portrait: boolean
): ClientTypes.SpriteHandle
	local silhouette = options ~= nil and options.Silhouette == true
	local awakened = options ~= nil and options.Awakened == true
	local spriteKey = AssetRegistry.SpriteKeyFor(defId, awakened)
	local spec = if portrait then AssetRegistry.GetPortrait(spriteKey) else AssetRegistry.GetSprite(spriteKey)
	if spec == nil and portrait then
		-- Sem retrato real, o sprite real (se existir) serve de busto.
		spec = AssetRegistry.GetSprite(spriteKey)
	end
	if spec ~= nil then
		local requested: string = if options ~= nil and options.Facing ~= nil
			then options.Facing
			elseif EnemyCatalog.ById[defId] ~= nil then "Left"
			else "Right"
		local native: string = spec.Faces or "Right"
		return makeImageHandle(parent, spec, silhouette, requested ~= native)
	end
	local key = unitKey(if portrait then "portrait" else "sprite", defId, options)
	local template = templateFor(key, function()
		local factoryOptions = toFactoryOptions(options)
		return if portrait
			then PixelGridFactory.BuildPortrait(defId, factoryOptions)
			else PixelGridFactory.BuildUnit(defId, factoryOptions)
	end)
	return makeGridHandle(parent, template, silhouette)
end

local SpriteRenderer: ClientTypes.SpriteRendererApi = {
	CreateSprite = function(parent, defId, options)
		return createUnit(parent, defId, options, false)
	end,
	CreatePortrait = function(parent, defId, options)
		return createUnit(parent, defId, options, true)
	end,
	CreateIcon = function(parent, iconKey)
		local spec = AssetRegistry.GetIcon(iconKey)
		if spec ~= nil then
			return makeImageHandle(parent, spec, false, false)
		end
		local key = if PixelGridFactory.HasIcon(iconKey) then iconKey else "Question"
		local template = templateFor("icon|" .. key, function()
			return PixelGridFactory.BuildIcon(key)
		end)
		return makeGridHandle(parent, template, false)
	end,
}

return SpriteRenderer
