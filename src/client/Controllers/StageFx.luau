--!strict
--[[
	StageFx.luau — Primitivas de VFX do palco 2D, com pool e orçamento (Agente 4, Fase 3.5).

	Só desenha efeitos curtos; as decisões (qual estilo, quantos) vêm do StageFxPlan e do BattleStageController.
	- Nenhum laço por quadro: tudo é TweenService + task.delay (Schedule). Um efeito = um item de pool.
	- Orçamento de VFX por segundo (GameConstants.Duo.MaxVfxPerSecond): efeitos secundários são descartados quando
	  estoura; essenciais passam sempre.
	- Reset() cancela todos os tweens/threads e devolve os itens ao pool (fim de batalha, nova onda, troca de modo).
	- Tudo que o módulo cria fica sob um Trove; Destroy() limpa.
	- Coordenadas em pixels no espaço do palco (mesmo espaço do BattleStageController).
]]

local GuiService = game:GetService("GuiService")
local TweenService = game:GetService("TweenService")

local ClientTypes = require("../ClientTypes")
local StageFxPlan = require("./StageFxPlan")
local SpriteRenderer = require("./SpriteRenderer")
local AssetRegistry = require("@game/ReplicatedStorage/Shared/Modules/AssetRegistry")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")

type Profile = StageFxPlan.Profile

export type Layers = {
	Front: Frame, -- acima das unidades (cortes, colunas, anéis, projéteis)
	Back: Frame, -- atrás das unidades (escurecimento e linhas de velocidade)
}

-- Execução de um efeito: N tweens em paralelo; ao fim (ou ao abortar) o item volta ao pool.
type Run = {
	Id: number, -- carimbo do último launch: Completed de um launch antigo é ignorado
	Busy: boolean,
	Live: number,
	Tweens: { Tween },
	Finish: ((completed: boolean) -> ())?,
}

type ImageItem = { Run: Run, Label: ImageLabel }
type RingItem = { Run: Run, Root: Frame, Stroke: UIStroke }
type ShotItem = { Run: Run, Root: Frame, Core: Frame, Trail: { Frame }, Outline: UIStroke }
type LineItem = { Run: Run, Root: Frame }
type PillarItem = { Run: Run, Root: Frame, Core: Frame }

export type Ghost = { Run: Run, Holder: CanvasGroup, Sprite: ClientTypes.SpriteHandle }
export type GhostSet = { Ghosts: { Ghost } }

export type ImageParams = {
	Key: string, -- chave de AssetRegistry.Vfx
	X: number,
	Y: number,
	Anchor: Vector2,
	Size0: number,
	Size1: number,
	ToX: number?,
	ToY: number?,
	Rotation0: number,
	Rotation1: number,
	Mirror: boolean,
	Tint: Color3?,
	Seconds: number, -- duração total (movimento + sumiço)
	MotionSeconds: number?, -- movimento mais curto que o total (queda, estouro)
	FadeStart: number?, -- fração do total em que começa a sumir (padrão 0,55)
	Easing: Enum.EasingDirection?, -- padrão Out
	Style: Enum.EasingStyle?, -- padrão Quad
	ZIndex: number?,
	Back: boolean?, -- camada de trás
	Cost: number?,
	Essential: boolean?,
}

export type RingParams = {
	X: number,
	Y: number,
	Width0: number,
	Width1: number,
	Squash: number, -- altura/largura (0,28 = onda no chão; 1 = círculo)
	Color: Color3,
	Fill: Color3?, -- com valor, o anel é um disco translúcido (domo)
	FillTransparency: number?,
	Thickness: number,
	Seconds: number,
	Cost: number?,
	Essential: boolean?,
}

local WHITE = Color3.new(1, 1, 1)
local INK = Color3.fromHex("#14121D")
local FX_ZINDEX = 10

local IMAGE_MAX = 18
local RING_MAX = 10
local SHOT_MAX = 6
local LINE_MAX = 26
local PILLAR_MAX = 8

local trove = Trove.new()
local layers: Layers? = nil
local screenW, screenH = 1920.0, 1080.0
local budget = StageFxPlan.NewBudget(GameConstants.Duo.MaxVfxPerSecond)
local epoch = 0

local activeRuns: { [Run]: boolean } = {}
local threads: { [thread]: boolean } = {}

local imagePool: { ImageItem } = {}
local ringPool: { RingItem } = {}
local shotPool: { ShotItem } = {}
local linePool: { LineItem } = {}
local pillarPool: { PillarItem } = {}

local dimFrame: Frame? = nil
local dimRun: Run = { Id = 0, Busy = false, Live = 0, Tweens = {}, Finish = nil }
local launchCounter = 0

local StageFx = {}

-- =====================================================================
-- Execução de tweens
-- =====================================================================

local function newRun(): Run
	return { Id = 0, Busy = false, Live = 0, Tweens = {}, Finish = nil }
end

local function finishRun(run: Run, completed: boolean)
	run.Busy = false
	activeRuns[run] = nil
	table.clear(run.Tweens)
	local finish = run.Finish
	run.Finish = nil
	if finish ~= nil then
		finish(completed)
	end
end

local function abortRun(run: Run)
	if not run.Busy then
		return
	end
	run.Busy = false
	local tweens = table.clone(run.Tweens)
	for _, tween in tweens do
		tween:Cancel()
	end
	finishRun(run, false)
end

type TweenSpec = { Target: Instance, Info: TweenInfo, Goals: { [string]: any } }

local function launch(run: Run, specs: { TweenSpec }, finish: (completed: boolean) -> ())
	launchCounter += 1
	local launchId = launchCounter
	run.Id = launchId
	run.Busy = true
	run.Live = #specs
	run.Finish = finish
	activeRuns[run] = true
	for _, spec in specs do
		local tween = TweenService:Create(spec.Target, spec.Info, spec.Goals)
		table.insert(run.Tweens, tween)
		tween.Completed:Once(function(state: Enum.PlaybackState)
			if StageFxPlan.AcceptCompletion(run.Busy, run.Id, launchId, state == Enum.PlaybackState.Completed) then
				run.Live -= 1
				if run.Live <= 0 then
					finishRun(run, true)
				end
			end
		end)
		tween:Play()
	end
end

local function acquire<T>(pool: { T }, max: number, make: () -> T, runOf: (T) -> Run): T?
	for _, item in pool do
		if not runOf(item).Busy then
			return item
		end
	end
	if #pool >= max then
		return nil
	end
	local item = make()
	table.insert(pool, item)
	return item
end

local function frontLayer(): Frame?
	local current = layers
	return if current ~= nil then current.Front else nil
end

local function backLayer(): Frame?
	local current = layers
	return if current ~= nil then current.Back else nil
end

local function newFrame(parent: Instance, name: string): Frame
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.BorderSizePixel = 0
	frame.BackgroundTransparency = 1
	frame.Active = false
	frame.Visible = false
	frame.Parent = parent
	return frame
end

-- =====================================================================
-- API geral
-- =====================================================================

function StageFx.Init(newLayers: Layers)
	layers = newLayers
	local dim = Instance.new("Frame")
	dim.Name = "StageDim"
	dim.BackgroundColor3 = INK
	dim.BackgroundTransparency = 1
	dim.BorderSizePixel = 0
	dim.Active = false
	dim.AnchorPoint = Vector2.new(0.5, 0.5)
	dim.Position = UDim2.fromScale(0.5, 0.5)
	dim.Size = UDim2.fromScale(1.2, 1.2) -- sobra para o tremor do palco
	dim.ZIndex = 1
	dim.Visible = false
	dim.Parent = newLayers.Back
	trove:Add(dim)
	dimFrame = dim
end

function StageFx.SetScreen(width: number, height: number)
	screenW, screenH = width, height
end

-- Perfil atual: velocidade da batalha, tela pequena e "reduzir movimento" do sistema.
function StageFx.GetProfile(speed: number): Profile
	local tier = StageFxPlan.TierFor(
		speed,
		GameConstants.Duo.DisableSecondaryVfxAtSpeed,
		GuiService.ReducedMotionEnabled,
		screenH
	)
	return StageFxPlan.Profile(tier)
end

-- O orçamento de VFX do segundo atual só é descontado (Spend) quando o efeito vai mesmo ser desenhado;
-- CanSpend apenas consulta (e conta o descarte). Essenciais passam sempre.
function StageFx.CanSpend(cost: number, essential: boolean?): boolean
	return StageFxPlan.CanConsume(budget, os.clock(), cost, essential == true)
end

function StageFx.Spend(cost: number)
	StageFxPlan.Consume(budget, os.clock(), cost)
end

function StageFx.DroppedCount(): number
	return budget.Dropped
end

-- Executa `callback` daqui a `delaySeconds`; descartado por Reset().
function StageFx.Schedule(delaySeconds: number, callback: () -> ())
	local myEpoch = epoch
	local handle: thread? = nil
	handle = task.delay(math.max(0, delaySeconds), function()
		local current = handle
		if current ~= nil then
			threads[current] = nil
		end
		if myEpoch == epoch then
			callback()
		end
	end)
	threads[handle :: thread] = true
end

-- Cancela tudo (fim de batalha, nova onda, mudança de modo): nada fica pendurado.
function StageFx.Reset()
	epoch += 1
	local pending: { thread } = {}
	for handle in threads do
		table.insert(pending, handle)
	end
	table.clear(threads)
	for _, handle in pending do
		pcall(task.cancel, handle)
	end
	local runs: { Run } = {}
	for run in activeRuns do
		table.insert(runs, run)
	end
	for _, run in runs do
		abortRun(run)
	end
	local dim = dimFrame
	if dim ~= nil then
		dim.BackgroundTransparency = 1
		dim.Visible = false
	end
end

function StageFx.Destroy()
	StageFx.Reset()
	table.clear(imagePool)
	table.clear(ringPool)
	table.clear(shotPool)
	table.clear(linePool)
	table.clear(pillarPool)
	dimFrame = nil
	layers = nil
	trove:Destroy()
	trove = Trove.new()
end

-- =====================================================================
-- Imagem de VFX (cortes, colunas, raios, explosões)
-- =====================================================================

local function makeImage(): ImageItem
	local label = Instance.new("ImageLabel")
	label.Name = "FxImage"
	label.BackgroundTransparency = 1
	label.ResampleMode = Enum.ResamplerMode.Pixelated
	label.ScaleType = Enum.ScaleType.Stretch
	label.Active = false
	label.Visible = false
	label.Parent = frontLayer()
	trove:Add(label)
	return { Run = newRun(), Label = label }
end

function StageFx.Image(params: ImageParams): boolean
	if not StageFx.CanSpend(params.Cost or 1, params.Essential) then
		return false
	end
	local spec = AssetRegistry.GetVfx(params.Key)
	local parent = if params.Back == true then backLayer() else frontLayer()
	if spec == nil or spec.Image == "" or parent == nil then
		return false
	end
	local item = acquire(imagePool, IMAGE_MAX, makeImage, function(entry: ImageItem): Run
		return entry.Run
	end)
	if item == nil then
		return false
	end
	local label = item.Label
	local sign = if params.Mirror then -1 else 1
	label.Parent = parent
	label.Image = spec.Image
	label.ImageColor3 = params.Tint or WHITE
	label.ImageTransparency = 0
	label.ZIndex = params.ZIndex or FX_ZINDEX
	label.AnchorPoint = params.Anchor
	label.Position = UDim2.fromOffset(params.X, params.Y)
	label.Size = UDim2.fromOffset(sign * params.Size0, params.Size0)
	label.Rotation = params.Rotation0
	label.Visible = true

	StageFx.Spend(params.Cost or 1)
	local motion = params.MotionSeconds or params.Seconds
	local fadeStart = params.Seconds * (params.FadeStart or 0.55)
	local motionGoals: { [string]: any } = {
		Position = UDim2.fromOffset(params.ToX or params.X, params.ToY or params.Y),
		Size = UDim2.fromOffset(sign * params.Size1, params.Size1),
		Rotation = params.Rotation1,
	}
	launch(item.Run, {
		{
			Target = label,
			Info = TweenInfo.new(
				motion,
				params.Style or Enum.EasingStyle.Quad,
				params.Easing or Enum.EasingDirection.Out
			),
			Goals = motionGoals,
		},
		{
			Target = label,
			Info = TweenInfo.new(
				math.max(0.02, params.Seconds - fadeStart),
				Enum.EasingStyle.Linear,
				Enum.EasingDirection.Out,
				0,
				false,
				fadeStart
			),
			Goals = { ImageTransparency = 1 },
		},
	}, function()
		label.Visible = false
	end)
	return true
end

-- Feixe de relâmpago: a arte lightning_strike esticada de (x0,y0) até o alvo (explosão no alvo).
function StageFx.LightningBeam(x0: number, y0: number, x1: number, y1: number, seconds: number, essential: boolean?)
	local placement = StageFxPlan.BeamPlacement(x0, y0, x1, y1)
	return StageFx.Image({
		Key = "lightning_strike",
		X = placement.X,
		Y = placement.Y,
		Anchor = Vector2.new(0.5, 0.5),
		Size0 = placement.Size * 0.9,
		Size1 = placement.Size,
		Rotation0 = placement.Rotation,
		Rotation1 = placement.Rotation,
		Mirror = false,
		Seconds = seconds,
		MotionSeconds = seconds * 0.5,
		FadeStart = 0.4,
		Essential = essential,
	})
end

-- =====================================================================
-- Anéis, ondas de choque e domos
-- =====================================================================

local function makeRing(): RingItem
	local root = newFrame(frontLayer() :: Frame, "FxRing")
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = root
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 4
	stroke.Parent = root
	trove:Add(root)
	return { Run = newRun(), Root = root, Stroke = stroke }
end

function StageFx.Ring(params: RingParams): boolean
	if not StageFx.CanSpend(params.Cost or 1, params.Essential) or frontLayer() == nil then
		return false
	end
	local item = acquire(ringPool, RING_MAX, makeRing, function(entry: RingItem): Run
		return entry.Run
	end)
	if item == nil then
		return false
	end
	local root = item.Root
	root.Parent = frontLayer()
	root.ZIndex = FX_ZINDEX
	root.Position = UDim2.fromOffset(params.X, params.Y)
	root.Size = UDim2.fromOffset(params.Width0, params.Width0 * params.Squash)
	if params.Fill ~= nil then
		root.BackgroundColor3 = params.Fill
		root.BackgroundTransparency = params.FillTransparency or 0.8
	else
		root.BackgroundTransparency = 1
	end
	item.Stroke.Color = params.Color
	item.Stroke.Thickness = params.Thickness
	item.Stroke.Transparency = 0.05
	root.Visible = true
	StageFx.Spend(params.Cost or 1)
	local grow: { [string]: any } = { Size = UDim2.fromOffset(params.Width1, params.Width1 * params.Squash) }
	if params.Fill ~= nil then
		grow.BackgroundTransparency = 1
	end
	launch(item.Run, {
		{
			Target = root,
			Info = TweenInfo.new(params.Seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			Goals = grow,
		},
		{
			Target = item.Stroke,
			Info = TweenInfo.new(
				params.Seconds,
				Enum.EasingStyle.Quad,
				Enum.EasingDirection.In,
				0,
				false,
				params.Seconds * 0.15
			),
			Goals = { Transparency = 1 },
		},
	}, function()
		root.Visible = false
	end)
	return true
end

-- Onda de choque achatada no chão (pouso do golpe pesado, impacto de Pillars/Strike).
function StageFx.Shockwave(x: number, footY: number, width: number, color: Color3, seconds: number, essential: boolean?)
	return StageFx.Ring({
		X = x,
		Y = footY,
		Width0 = width * 0.15,
		Width1 = width,
		Squash = 0.28,
		Color = color,
		Thickness = math.max(3, screenH * 0.008),
		Seconds = seconds,
		Essential = essential,
	})
end

-- Domo/escudo: disco translúcido que se expande sobre a equipe.
function StageFx.Dome(
	x: number,
	y: number,
	width: number,
	height: number,
	fill: Color3,
	edge: Color3,
	seconds: number
): boolean
	return StageFx.Ring({
		X = x,
		Y = y,
		Width0 = width * 0.35,
		Width1 = width,
		Squash = height / math.max(1, width),
		Color = edge,
		Fill = fill,
		FillTransparency = 0.72,
		Thickness = math.max(3, screenH * 0.009),
		Seconds = seconds,
	})
end

-- =====================================================================
-- Projétil pixelado
-- =====================================================================

local function makeShot(): ShotItem
	local root = newFrame(frontLayer() :: Frame, "FxShot")
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	local trail: { Frame } = {}
	for index = 1, 3 do
		local part = newFrame(root, `Trail{index}`)
		part.AnchorPoint = Vector2.new(0.5, 0.5)
		part.Rotation = 45
		trail[index] = part
	end
	local body = newFrame(root, "Body")
	body.AnchorPoint = Vector2.new(0.5, 0.5)
	body.Position = UDim2.fromScale(0.5, 0.5)
	body.Size = UDim2.fromScale(1, 1)
	body.Rotation = 45
	body.BackgroundTransparency = 0
	body.Visible = true
	local outline = Instance.new("UIStroke")
	outline.Color = INK
	outline.Thickness = 2
	outline.Parent = body
	local core = newFrame(body, "Core")
	core.AnchorPoint = Vector2.new(0.5, 0.5)
	core.Position = UDim2.fromScale(0.5, 0.5)
	core.Size = UDim2.fromScale(0.5, 0.5)
	core.BackgroundTransparency = 0
	core.Visible = true
	trove:Add(root)
	return { Run = newRun(), Root = root, Core = core, Trail = trail, Outline = outline }
end

-- Projétil quadrado/losango na cor do elemento; `onArrive` roda na chegada (não roda se for abortado).
function StageFx.Projectile(
	x0: number,
	y0: number,
	x1: number,
	y1: number,
	color: Color3,
	seconds: number,
	onArrive: (() -> ())?
): boolean
	if not StageFx.CanSpend(1) or frontLayer() == nil then
		return false
	end
	local item = acquire(shotPool, SHOT_MAX, makeShot, function(entry: ShotItem): Run
		return entry.Run
	end)
	if item == nil then
		return false
	end
	local box = math.max(10, screenH * 0.032)
	local root = item.Root
	root.Parent = frontLayer()
	root.ZIndex = FX_ZINDEX
	root.Size = UDim2.fromOffset(box, box)
	root.Position = UDim2.fromOffset(x0, y0)
	local body = root:FindFirstChild("Body") :: Frame
	body.BackgroundColor3 = color
	item.Core.BackgroundColor3 = color:Lerp(WHITE, 0.7)
	local dx, dy = x1 - x0, y1 - y0
	local length = math.max(1, math.sqrt(dx * dx + dy * dy))
	local ux, uy = dx / length, dy / length
	for index, part in item.Trail do
		local size = box * (0.8 - 0.2 * index)
		part.Size = UDim2.fromOffset(size, size)
		part.Position = UDim2.new(0.5, -ux * box * 0.85 * index, 0.5, -uy * box * 0.85 * index)
		part.BackgroundColor3 = color
		part.BackgroundTransparency = 0.25 + 0.2 * index
		part.Visible = true
	end
	root.Visible = true
	StageFx.Spend(1)
	launch(item.Run, {
		{
			Target = root,
			Info = TweenInfo.new(seconds, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
			Goals = { Position = UDim2.fromOffset(x1, y1) },
		},
	}, function(completed: boolean)
		root.Visible = false
		if completed and onArrive ~= nil then
			onArrive()
		end
	end)
	return true
end

-- =====================================================================
-- Linhas (velocidade, pulso de suporte, faíscas)
-- =====================================================================

local function makeLine(): LineItem
	local root = newFrame(frontLayer() :: Frame, "FxLine")
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	trove:Add(root)
	return { Run = newRun(), Root = root }
end

local function acquireLine(): LineItem?
	return acquire(linePool, LINE_MAX, makeLine, function(entry: LineItem): Run
		return entry.Run
	end)
end

-- Linhas de velocidade horizontais atrás das unidades. Um único gasto de orçamento para o grupo.
function StageFx.Speedlines(color: Color3, count: number, seconds: number, random: Random): boolean
	local parent = backLayer()
	if count <= 0 or parent == nil or not StageFx.CanSpend(2) then
		return false
	end
	local spent = false
	for _ = 1, count do
		local item = acquireLine()
		if item == nil then
			break
		end
		if not spent then
			spent = true
			StageFx.Spend(2)
		end
		local length = screenW * (0.22 + random:NextNumber() * 0.28)
		local y = screenH * (0.2 + random:NextNumber() * 0.5)
		local thickness = math.max(2, screenH * (0.003 + random:NextNumber() * 0.005))
		local root = item.Root
		root.Parent = parent
		root.ZIndex = 2
		root.BackgroundColor3 = color:Lerp(WHITE, 0.35)
		root.BackgroundTransparency = 0.35
		root.Size = UDim2.fromOffset(length, thickness)
		root.Position = UDim2.fromOffset(screenW + length, y)
		root.Visible = true
		local duration = seconds * (0.7 + random:NextNumber() * 0.5)
		launch(item.Run, {
			{
				Target = root,
				Info = TweenInfo.new(
					duration,
					Enum.EasingStyle.Linear,
					Enum.EasingDirection.Out,
					0,
					false,
					random:NextNumber() * seconds * 0.35
				),
				Goals = { Position = UDim2.fromOffset(-length, y), BackgroundTransparency = 0.9 },
			},
		}, function()
			root.Visible = false
		end)
	end
	return spent
end

-- Pulso de suporte: linha luminosa de (x0,y0) a (x1,y1) que afina até sumir.
function StageFx.PulseBeam(x0: number, y0: number, x1: number, y1: number, color: Color3, seconds: number): boolean
	local parent = frontLayer()
	if parent == nil or not StageFx.CanSpend(1) then
		return false
	end
	local item = acquireLine()
	if item == nil then
		return false
	end
	StageFx.Spend(1)
	local dx, dy = x1 - x0, y1 - y0
	local length = math.max(4, math.sqrt(dx * dx + dy * dy))
	local thickness = math.max(5, screenH * 0.022)
	local root = item.Root
	root.Parent = parent
	root.ZIndex = FX_ZINDEX
	root.BackgroundColor3 = color:Lerp(WHITE, 0.4)
	root.BackgroundTransparency = 0.1
	root.Position = UDim2.fromOffset((x0 + x1) * 0.5, (y0 + y1) * 0.5)
	root.Rotation = math.deg(math.atan2(dy, dx))
	root.Size = UDim2.fromOffset(length, thickness)
	root.Visible = true
	launch(item.Run, {
		{
			Target = root,
			Info = TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			Goals = {
				Size = UDim2.fromOffset(length, 1),
				BackgroundTransparency = 1,
			},
		},
	}, function()
		root.Visible = false
		root.Rotation = 0
	end)
	return true
end

-- Faíscas quadradas que sobem e somem (acompanham os pilares de luz).
function StageFx.Sparks(x: number, y: number, color: Color3, count: number, rise: number, random: Random)
	local parent = frontLayer()
	if parent == nil or count <= 0 or not StageFx.CanSpend(1) then
		return
	end
	local spent = false
	for _ = 1, count do
		local item = acquireLine()
		if item == nil then
			return
		end
		if not spent then
			spent = true
			StageFx.Spend(1)
		end
		local size = math.max(3, screenH * 0.009)
		local root = item.Root
		local startX = x + (random:NextNumber() - 0.5) * screenH * 0.1
		root.Parent = parent
		root.ZIndex = FX_ZINDEX + 1
		root.BackgroundColor3 = color:Lerp(WHITE, 0.55)
		root.BackgroundTransparency = 0.05
		root.Size = UDim2.fromOffset(size, size)
		root.Position = UDim2.fromOffset(startX, y)
		root.Visible = true
		local duration = 0.35 + random:NextNumber() * 0.25
		launch(item.Run, {
			{
				Target = root,
				Info = TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				Goals = {
					Position = UDim2.fromOffset(startX, y - rise * (0.6 + random:NextNumber() * 0.4)),
					BackgroundTransparency = 1,
				},
			},
		}, function()
			root.Visible = false
		end)
	end
end

-- =====================================================================
-- Pilar de luz (cura/suporte)
-- =====================================================================

local function makePillar(): PillarItem
	local root = newFrame(frontLayer() :: Frame, "FxPillar")
	root.AnchorPoint = Vector2.new(0.5, 1)
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 90
	gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.45, 0.5),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	gradient.Parent = root
	local core = newFrame(root, "Core")
	core.AnchorPoint = Vector2.new(0.5, 1)
	core.Position = UDim2.fromScale(0.5, 1)
	core.Size = UDim2.fromScale(0.3, 1)
	core.BackgroundColor3 = WHITE
	core.Visible = true
	trove:Add(root)
	return { Run = newRun(), Root = root, Core = core }
end

-- Pilar de luz que sobe dos pés (x, footY) até `height`.
function StageFx.LightPillar(x: number, footY: number, width: number, height: number, color: Color3, seconds: number)
	local parent = frontLayer()
	if parent == nil or not StageFx.CanSpend(1) then
		return false
	end
	local item = acquire(pillarPool, PILLAR_MAX, makePillar, function(entry: PillarItem): Run
		return entry.Run
	end)
	if item == nil then
		return false
	end
	StageFx.Spend(1)
	local root = item.Root
	root.Parent = parent
	root.ZIndex = FX_ZINDEX
	root.BackgroundColor3 = color
	root.BackgroundTransparency = 0.2
	root.Position = UDim2.fromOffset(x, footY)
	root.Size = UDim2.fromOffset(width * 0.4, 0)
	item.Core.BackgroundTransparency = 0.3
	root.Visible = true
	launch(item.Run, {
		{
			Target = root,
			Info = TweenInfo.new(seconds * 0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			Goals = { Size = UDim2.fromOffset(width, height) },
		},
		{
			Target = root,
			Info = TweenInfo.new(
				seconds * 0.5,
				Enum.EasingStyle.Linear,
				Enum.EasingDirection.Out,
				0,
				false,
				seconds * 0.5
			),
			Goals = { BackgroundTransparency = 1 },
		},
		{
			Target = item.Core,
			Info = TweenInfo.new(
				seconds * 0.5,
				Enum.EasingStyle.Linear,
				Enum.EasingDirection.Out,
				0,
				false,
				seconds * 0.4
			),
			Goals = { BackgroundTransparency = 1 },
		},
	}, function()
		root.Visible = false
	end)
	return true
end

-- =====================================================================
-- Escurecimento do palco
-- =====================================================================

-- Escurece o fundo (as unidades ficam acesas): entra rápido, segura e volta.
function StageFx.Dim(seconds: number, peakTransparency: number)
	local dim = dimFrame
	if dim == nil then
		return
	end
	abortRun(dimRun)
	dim.BackgroundTransparency = 1
	dim.Visible = true
	launch(dimRun, {
		{
			Target = dim,
			Info = TweenInfo.new(seconds * 0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			Goals = { BackgroundTransparency = peakTransparency },
		},
		{
			Target = dim,
			Info = TweenInfo.new(
				seconds * 0.5,
				Enum.EasingStyle.Quad,
				Enum.EasingDirection.In,
				0,
				false,
				seconds * 0.5
			),
			Goals = { BackgroundTransparency = 1 },
		},
	}, function()
		dim.Visible = false
	end)
end

-- =====================================================================
-- Rastros (afterimages) do avanço corpo a corpo
-- =====================================================================

-- Cria `count` cópias do sprite (CanvasGroup para esmaecer de uma vez) coloridas na cor do elemento.
function StageFx.NewGhostSet(
	parent: Instance,
	defId: string,
	options: ClientTypes.SpriteOptions,
	color: Color3,
	count: number
): GhostSet
	local ghosts: { Ghost } = {}
	for index = 1, count do
		local holder = Instance.new("CanvasGroup")
		holder.Name = `Ghost{index}`
		holder.BackgroundTransparency = 1
		holder.BorderSizePixel = 0
		holder.AnchorPoint = Vector2.new(0.5, 1)
		holder.GroupTransparency = 1
		holder.Active = false
		holder.Visible = false
		holder.Parent = parent
		local sprite = SpriteRenderer.CreateSprite(holder, defId, options)
		sprite:SetFlash(color, 1)
		table.insert(ghosts, { Run = newRun(), Holder = holder, Sprite = sprite })
	end
	return { Ghosts = ghosts }
end

-- Mostra um rastro em (x, bottomY) com o lado de `size` px; some em `seconds`. Falso se todos estão ocupados.
function StageFx.PlayGhost(set: GhostSet, x: number, bottomY: number, size: number, zIndex: number, seconds: number)
	if not StageFx.CanSpend(1) then
		return false
	end
	for _, ghost in set.Ghosts do
		if not ghost.Run.Busy then
			StageFx.Spend(1)
			local holder = ghost.Holder
			holder.ZIndex = zIndex
			holder.Position = UDim2.fromOffset(x, bottomY)
			holder.Size = UDim2.fromOffset(size, size)
			holder.GroupTransparency = 0.45
			holder.Visible = true
			launch(ghost.Run, {
				{
					Target = holder,
					Info = TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
					Goals = { GroupTransparency = 1 },
				},
			}, function()
				holder.Visible = false
			end)
			return true
		end
	end
	return false
end

function StageFx.DestroyGhostSet(set: GhostSet)
	for _, ghost in set.Ghosts do
		abortRun(ghost.Run)
		ghost.Sprite:Destroy()
		ghost.Holder:Destroy()
	end
	table.clear(set.Ghosts)
end

return StageFx
