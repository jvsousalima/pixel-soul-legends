--!strict
--[[
	BattleStageController.luau — Palco 2D em tela cheia, sempre vivo (Agente 4, pivot Anime Shonen).

	Substitui a arena 3D: o jogador vê um ScreenGui "PSL_Stage" (DisplayOrder 1) com o fundo de pixel art, brasas,
	unidades 2D (aliados à esquerda olhando para a direita, inimigos/chefe à direita olhando para a esquerda),
	barras, números de dano, cut-in de Ultimate, "BREAK!" do Interrupt e telegraph do chefe.

	- Só apresenta: lê o BattleView e os CombatEvents do StateController (que já os aplicou) e desenha.
	- Sem batalha: formação ociosa do time à esquerda (e boneco de treino à direita com o VIP Server).
	- O palco nunca captura input (nenhum botão, Active = false) e nunca é escondido por painéis.
	- Layout em frações da ALTURA (WorldLayout.Stage*): topo do HUD até 15%, rodapé até 28%, pés entre 58% e 72%.
	- Eventos de um pacote são espalhados em ~150 ms (FIFO). A 3x ou com fila grande descartam-se efeitos e
	  cut-ins, nunca morte, onda, interrupção, telegraph e fim.
	- Hit flash vermelho (sem silhueta branca). Hitstop só visual (relógio de animação parado).
	- Uma única função presa ao RenderStep (nenhuma conexão de laço extra); Trove para tudo que conecta.
	- Fase 3.5: ataque básico por estilo (Melee/Ranged/Heavy/Support), Ultimates por estilo e cut-in duplo da
	  Ultimate Combinada. A coreografia é só visual (StageFx + StageFxPlan): HP/UI seguem os eventos, nunca esperam.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local ClientTypes = require("../ClientTypes")
local StateController = require("./StateController")
local SpriteRenderer = require("./SpriteRenderer")
local CameraController = require("./CameraController")
local AudioController = require("./AudioController")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local WorldLayout = require("@game/ReplicatedStorage/Shared/Modules/WorldLayout")
local AssetRegistry = require("@game/ReplicatedStorage/Shared/Modules/AssetRegistry")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local EnemyCatalog = require("@game/ReplicatedStorage/Shared/Constants/EnemyCatalog")
local Types = require("@game/ReplicatedStorage/Shared/Types")
local StageFx = require("./StageFx")
local StageFxPlan = require("./StageFxPlan")
local CombatStyleCatalog = require("@game/ReplicatedStorage/Shared/Constants/CombatStyleCatalog")
local DuoCatalog = require("@game/ReplicatedStorage/Shared/Constants/DuoCatalog")

type Snapshot = Types.CombatantSnapshot
type SpriteHandle = ClientTypes.SpriteHandle
type BattleView = ClientTypes.BattleView
type Pose = WorldLayout.StagePose

-- =====================================================================
-- Constantes
-- =====================================================================

local BIND_NAME = "PSLBattleStage"
local PET_SLOT = GameConstants.Team.PetSlotIndex
local FIRST_ENEMY_SLOT = GameConstants.Team.FirstEnemySlot
local MAX_NUMBERS = 30
local MAX_SLASHES = 8
local MAX_BURSTS = 10
local EMBER_COUNT = 30
local SPREAD_STEP = 0.025
local SPREAD_MAX = 0.15
local BATCH_GAP = 0.05
local BACKLOG_LIMIT = 40
local HITSTOP_CRIT = 0.06
local HITSTOP_INTERRUPT = 0.2
local MAX_STATUS_ICONS = 4
local BACKDROP_ASPECT = 16 / 9
local BACKDROP_BOTTOM_MARGIN = 0.03 -- fração da altura além da borda inferior (tremor)
local PARALLAX_FRACTION = 0.012

local COLOR_WHITE = Color3.new(1, 1, 1)
local COLOR_INK = Color3.fromHex("#14121D")
local COLOR_NIGHT = Color3.fromHex("#1B2038")
local COLOR_GOLD = Color3.fromHex("#F2C14A")
local COLOR_IVORY = Color3.fromHex("#F3E9D2")
local COLOR_RED = Color3.fromHex("#FF3B30")
local COLOR_HP_ALLY = Color3.fromHex("#4DD6A0")
local COLOR_HP_ENEMY = Color3.fromHex("#E0463C")
local COLOR_HP_LOW = Color3.fromHex("#FFC857")
local COLOR_ENERGY = Color3.fromHex("#3FA7FF")
local COLOR_TEAL = Color3.fromHex("#7DE8DC")
local COLOR_EMBER = Color3.fromHex("#FF8A3D")
local COLOR_DAMAGE_ALLY = Color3.fromHex("#FFB4A6")
local COLOR_HEAL = Color3.fromHex("#6FE08A")
local COLOR_DIM = Color3.fromHex("#9AA3B2")
local COLOR_ADVANTAGE = Color3.fromHex("#FFC857")

local EFFECT_COLORS: { [string]: Color3 } = {
	Fire = Color3.fromHex("#FF8A3D"),
	Water = Color3.fromHex("#5CC0FF"),
	Nature = Color3.fromHex("#7DE05B"),
	Light = Color3.fromHex("#FFE98A"),
	Dark = Color3.fromHex("#9AA6F0"),
}

local STATUS_COLORS: { [string]: Color3 } = {
	Burn = Color3.fromHex("#FF8A3D"),
	Poison = Color3.fromHex("#7DE05B"),
	Regen = COLOR_HEAL,
}

-- Efeitos que travam o alvo aparecem primeiro nos ícones.
local STATUS_PRIORITY: { string } = {
	"Stun",
	"Freeze",
	"Silence",
	"Burn",
	"Poison",
	"DefenseDown",
	"AttackDown",
	"Shield",
	"Regen",
	"AttackUp",
	"DefenseUp",
	"SpeedUp",
}

-- =====================================================================
-- Tipos
-- =====================================================================

type Anim = { T0: number, Dir: number, Power: number, Style: string?, Dur: number? }

type Unit = {
	Slot: number,
	DefId: string,
	Source: Snapshot,
	Element: string,
	IsAlly: boolean,
	IsBoss: boolean,
	IsPet: boolean,
	Idle: boolean, -- formação ociosa/boneco: sem barras
	Pose: Pose,
	Root: Frame,
	Shadow: Frame,
	Sprite: SpriteHandle,
	Bars: Frame,
	HpBack: Frame,
	HpFill: Frame,
	EnergyBack: Frame,
	EnergyFill: Frame,
	IconRow: Frame,
	NameLabel: TextLabel,
	TimerBack: Frame,
	TimerFill: Frame,
	ExclaimHolder: Frame,
	Exclaim: SpriteHandle?,
	Icons: { [string]: SpriteHandle },
	IconOrder: { string },
	Phase: number,
	DisplayHp: number,
	DisplayEnergy: number,
	Dead: boolean,
	DeadAt: number,
	Attack: Anim?,
	Hit: Anim?,
	Ult: Anim?,
	Enter: Anim?,
	Stagger: Anim?,
	FlashT0: number,
	FlashDuration: number,
	FlashPeak: number,
	NumCount: number,
	AttackStyle: StageFxPlan.AttackStyle,
	Ghosts: StageFx.GhostSet?,
	Cheer: number?,
	ChargeT0: number?,
	ChargeDuration: number,
	LastTransparency: number,
	FlashApplied: number, -- último strength enviado ao sprite (SetFlash só na transição)
}

type Pending = { Due: number, At: number, View: BattleView, Event: Types.CombatEvent }

type NumberItem = {
	Label: TextLabel,
	T0: number,
	Duration: number,
	X: number,
	Y: number,
	Rise: number,
	Drift: number,
	BaseScale: number,
	Pop: boolean,
}

type SlashItem = {
	Label: ImageLabel,
	T0: number,
	Duration: number,
	X: number,
	Y: number,
	Size: number,
	Rotation: number,
	Mirror: boolean,
	Tint: Color3,
}

type BurstItem = {
	Frame: Frame,
	Stroke: UIStroke,
	T0: number,
	Duration: number,
	X: number,
	Y: number,
	Size: number,
}

type Ember = {
	Alpha: number,
	Frame: Frame,
	X: number,
	Y: number,
	Speed: number,
	Sway: number,
	Phase: number,
	Size: number,
}

type CutIn = {
	T0: number,
	Duration: number,
	Duo: boolean,
	Band: Frame,
	Strip: Frame,
	Portrait: SpriteHandle,
	PortraitHolder: Frame,
	Title: TextLabel,
	Sub: TextLabel,
	Lines: { Frame },
	-- Só na combinada (cut-in duplo): segunda faixa, segundo retrato e segundo nome.
	Strip2: Frame?,
	Portrait2: SpriteHandle?,
	PortraitHolder2: Frame?,
	Sub2: TextLabel?,
	Lines2: { Frame },
	Layout: StageFxPlan.DuoLayout?,
	LayoutW: number,
	LayoutH: number,
}

-- =====================================================================
-- Estado do módulo
-- =====================================================================

local rng = Random.new()
local stageTrove = Trove.new()
local started = false
local mode: "Idle" | "Battle" = "Idle"
local currentView: BattleView? = nil
local idleDirty = false

local gui: ScreenGui? = nil
local world: Frame? = nil
local backdropHolder: Frame? = nil
local backdropImage: ImageLabel? = nil
local shadowLayer: Frame? = nil
local unitLayer: Frame? = nil
local barLayer: Frame? = nil
local numberLayer: Frame? = nil
local overlay: Frame? = nil
local flashFrame: Frame? = nil
local bannerLabel: TextLabel? = nil
local breakLabel: TextLabel? = nil
local telegraphAura: Frame? = nil
local rageAura: Frame? = nil -- Fase 2 da Raid: aura intensa sob o chefe
local rageActive = false

local units: { [number]: Unit } = {}
local queue: { Pending } = {}
local queueHead = 1
local batchStart = 0
local batchCount = 0
local lastDue = 0

local animClock = 0
local hitstopUntil = 0
local screenW, screenH = 1920.0, 1080.0

local numbersPool: { TextLabel } = {}
local activeNumbers: { NumberItem } = {}
local slashPool: { ImageLabel } = {}
local activeSlashes: { SlashItem } = {}
local burstPool: { Frame } = {}
local activeBursts: { BurstItem } = {}
local embers: { Ember } = {}
local cutIn: CutIn? = nil
local bannerT0 = -10.0
local bannerDuration = 1.4
local breakT0 = -10.0
local flashT0 = -10.0
local stageClock = 0.0

local skillNames: { [string]: string } = {}
local skillDefs: { [string]: Types.SkillDef } = {}
local skillNamesBuilt = false

-- =====================================================================
-- Utilidades
-- =====================================================================

-- Cache do último valor escrito: só toca na propriedade quando muda (menos trabalho de UI por quadro).
type Written = { PX: number, PY: number, SW: number, SH: number, Rot: number, Txt: number, Fill: number }
local written: { [Instance]: Written } = setmetatable({}, { __mode = "k" }) :: any
local UNSET = 1e9

local function writtenOf(obj: Instance): Written
	local record = written[obj]
	if record == nil then
		record = { PX = UNSET, PY = UNSET, SW = UNSET, SH = UNSET, Rot = UNSET, Txt = UNSET, Fill = UNSET }
		written[obj] = record
	end
	return record
end

local function setPos(obj: GuiObject, x: number, y: number)
	local record = writtenOf(obj)
	if math.abs(record.PX - x) > 0.2 or math.abs(record.PY - y) > 0.2 then
		record.PX, record.PY = x, y
		obj.Position = UDim2.fromOffset(x, y)
	end
end

local function setSz(obj: GuiObject, w: number, h: number)
	local record = writtenOf(obj)
	if math.abs(record.SW - w) > 0.2 or math.abs(record.SH - h) > 0.2 then
		record.SW, record.SH = w, h
		obj.Size = UDim2.fromOffset(w, h)
	end
end

local function setRot(obj: GuiObject, rotation: number)
	local record = writtenOf(obj)
	if math.abs(record.Rot - rotation) > 0.05 then
		record.Rot = rotation
		obj.Rotation = rotation
	end
end

local function setTextSize(label: TextLabel, size: number)
	local record = writtenOf(label)
	if math.abs(record.Txt - size) > 0.4 then
		record.Txt = size
		label.TextSize = size
	end
end

-- Barra preenchida: Size = (fração, 1) em escala.
local function setFill(frame: Frame, fraction: number)
	local record = writtenOf(frame)
	if math.abs(record.Fill - fraction) > 0.003 then
		record.Fill = fraction
		frame.Size = UDim2.fromScale(fraction, 1)
	end
end

local function setVisible(obj: GuiObject, visible: boolean)
	if obj.Visible ~= visible then
		obj.Visible = visible
	end
end

local function easeOutCubic(t: number): number
	local inverse = 1 - t
	return 1 - inverse * inverse * inverse
end

local function easeInCubic(t: number): number
	return t * t * t
end

local function battleSpeed(): number
	if not StateController.IsReady() then
		return 1
	end
	return StateController.GetProfile().Settings.BattleSpeed
end

local function effectColor(element: string): Color3
	return EFFECT_COLORS[element] or COLOR_WHITE
end

-- 12345 -> "12.345" (separador de milhar do pt-BR).
local function formatDamage(amount: number): string
	local digits = tostring(math.max(0, math.floor(amount + 0.5)))
	local out = ""
	while #digits > 3 do
		out = "." .. string.sub(digits, -3) .. out
		digits = string.sub(digits, 1, -4)
	end
	return digits .. out
end

local function newFrame(parent: Instance, name: string, color: Color3, transparency: number): Frame
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.BackgroundColor3 = color
	frame.BackgroundTransparency = transparency
	frame.BorderSizePixel = 0
	frame.Active = false
	frame.Parent = parent
	return frame
end

local function newText(parent: Instance, name: string, font: Enum.Font, color: Color3): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.Font = font
	label.TextColor3 = color
	label.TextStrokeColor3 = COLOR_INK
	label.TextStrokeTransparency = 0
	label.Text = ""
	label.Active = false
	label.Parent = parent
	return label
end

local function buildSkillTables()
	if skillNamesBuilt then
		return
	end
	skillNamesBuilt = true
	local function register(skill: Types.SkillDef)
		skillNames[skill.Id] = skill.Name
		skillDefs[skill.Id] = skill
	end
	for _, id in HeroCatalog.Order do
		register(HeroCatalog.ById[id].Ultimate)
	end
	for _, id in AwakeningCatalog.Order do
		local ultimate = AwakeningCatalog.ById[id].Ultimate
		if ultimate ~= nil then
			register(ultimate)
		end
	end
	for _, id in EnemyCatalog.Order do
		local def = EnemyCatalog.ById[id]
		if def.Ultimate ~= nil then
			register(def.Ultimate)
		end
		if def.TelegraphSkill ~= nil then
			register(def.TelegraphSkill)
		end
	end
end

local function skillNameOf(skillId: string): string
	buildSkillTables()
	return skillNames[skillId] or "ULTIMATE"
end

-- Estilo da Ultimate: catálogo (por SkillId/alvo da skill); desconhecido cai no padrão do StageFxPlan.
local function ultimateStyleOf(skillId: string, isBoss: boolean): string
	buildSkillTables()
	local ok, style = pcall(CombatStyleCatalog.GetUltimateStyle, skillId, skillDefs[skillId])
	return StageFxPlan.ResolveUltimateStyle(if ok then style else nil, isBoss)
end

local function attackStyleOf(snapshot: Snapshot, isAlly: boolean, isPet: boolean): StageFxPlan.AttackStyle
	local ok, style: string? = pcall(function(): string
		if isPet then
			return CombatStyleCatalog.GetPetAttackStyle(snapshot.DefId)
		elseif isAlly then
			return CombatStyleCatalog.GetAttackStyle(snapshot.DefId)
		end
		return CombatStyleCatalog.GetEnemyAttackStyle(snapshot.DefId)
	end)
	return StageFxPlan.ResolveAttackStyle(if ok then style else nil, isPet, snapshot.IsBoss)
end

local function nameOf(defId: string): string
	local hero = HeroCatalog.ById[defId]
	if hero ~= nil then
		return hero.Name
	end
	local enemy = EnemyCatalog.ById[defId]
	if enemy ~= nil then
		return enemy.Name
	end
	local pet = PetCatalog.ById[defId]
	if pet ~= nil then
		return pet.Name
	end
	return defId
end

local function skipEffects(): boolean
	return battleSpeed() >= 3 or (#queue - queueHead) > BACKLOG_LIMIT
end

-- =====================================================================
-- Construção do palco
-- =====================================================================

local function buildBackdrop(parent: Frame)
	local holder = Instance.new("Frame")
	holder.Name = "Backdrop"
	holder.BackgroundColor3 = COLOR_NIGHT
	holder.BorderSizePixel = 0
	holder.Active = false
	holder.Parent = parent
	backdropHolder = holder
	local spec = AssetRegistry.GetBackdrop("lantern_fortress")
	if spec ~= nil and spec.Image ~= "" then
		local image = Instance.new("ImageLabel")
		image.Name = "Image"
		image.BackgroundTransparency = 1
		image.Size = UDim2.fromScale(1, 1)
		image.Image = spec.Image
		image.ScaleType = Enum.ScaleType.Crop
		image.ResampleMode = Enum.ResamplerMode.Pixelated
		image.Active = false
		image.Parent = holder
		backdropImage = image
	else
		-- Sem arte: noite indigo + piso de madeira a partir de ~65% da altura.
		local sky = holder
		local gradient = Instance.new("UIGradient")
		gradient.Color = ColorSequence.new(Color3.fromHex("#0F1430"), Color3.fromHex("#3A1F2A"))
		gradient.Rotation = 90
		gradient.Parent = sky
		local floor = newFrame(holder, "Floor", Color3.fromHex("#5A3520"), 0)
		floor.Position = UDim2.fromScale(0, 0.65)
		floor.Size = UDim2.fromScale(1, 0.35)
	end
end

local function buildPools(parent: Frame, fx: Frame)
	for index = 1, MAX_SLASHES do
		local label = Instance.new("ImageLabel")
		label.Name = `Slash{index}`
		label.BackgroundTransparency = 1
		label.AnchorPoint = Vector2.new(0.5, 0.5)
		label.ResampleMode = Enum.ResamplerMode.Pixelated
		label.Visible = false
		label.Active = false
		local spec = AssetRegistry.GetVfx("anime_slash")
		label.Image = if spec ~= nil then spec.Image else ""
		label.Parent = fx
		slashPool[index] = label
	end
	for index = 1, MAX_BURSTS do
		local frame = newFrame(fx, `Burst{index}`, COLOR_WHITE, 1)
		frame.AnchorPoint = Vector2.new(0.5, 0.5)
		frame.Visible = false
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = frame
		local stroke = Instance.new("UIStroke")
		stroke.Thickness = 4
		stroke.Color = COLOR_WHITE
		stroke.Parent = frame
		burstPool[index] = frame
	end
	for index = 1, EMBER_COUNT do
		local ember = newFrame(parent, `Ember{index}`, if index % 3 == 0 then COLOR_GOLD else COLOR_EMBER, 0.2)
		table.insert(embers, {
			Alpha = -1,
			Frame = ember,
			X = rng:NextNumber(),
			Y = rng:NextNumber(),
			Speed = 0.03 + rng:NextNumber() * 0.05,
			Sway = 0.01 + rng:NextNumber() * 0.02,
			Phase = rng:NextNumber() * 6.28,
			Size = 2 + rng:NextInteger(0, 2),
		})
	end
end

local function buildStage()
	local player = Players.LocalPlayer
	local screen = Instance.new("ScreenGui")
	screen.Name = "PSL_Stage"
	screen.DisplayOrder = 1
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.ScreenInsets = Enum.ScreenInsets.None
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = player:WaitForChild("PlayerGui")
	stageTrove:Add(screen)
	gui = screen

	local root = Instance.new("Frame")
	root.Name = "World"
	root.BackgroundTransparency = 1
	root.Size = UDim2.fromScale(1, 1)
	root.Active = false
	root.Parent = screen
	world = root

	buildBackdrop(root)

	-- Escurecimento do topo (HUD) e do rodapé (cards): leitura sem esconder o palco.
	local shade = newFrame(root, "Shade", COLOR_INK, 0)
	shade.Size = UDim2.fromScale(1, 1)
	local shadeGradient = Instance.new("UIGradient")
	shadeGradient.Rotation = 90
	shadeGradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(0.16, 1),
		NumberSequenceKeypoint.new(0.68, 1),
		NumberSequenceKeypoint.new(1, 0.45),
	})
	shadeGradient.Parent = shade
	shade.ZIndex = 2

	local emberLayer = newFrame(root, "Embers", COLOR_WHITE, 1)
	emberLayer.Size = UDim2.fromScale(1, 1)
	emberLayer.ZIndex = 3
	-- Atrás das unidades: escurecimento das Ultimates e linhas de velocidade.
	local fxBack = newFrame(root, "FxBack", COLOR_WHITE, 1)
	fxBack.Size = UDim2.fromScale(1, 1)
	fxBack.ZIndex = 3

	local shadows = newFrame(root, "Shadows", COLOR_WHITE, 1)
	local unitsFrame = newFrame(root, "Units", COLOR_WHITE, 1)
	local barsFrame = newFrame(root, "Bars", COLOR_WHITE, 1)
	local fxFrame = newFrame(root, "Fx", COLOR_WHITE, 1)
	local numbersFrame = newFrame(root, "Numbers", COLOR_WHITE, 1)
	for index, layer in { shadows, unitsFrame, barsFrame, fxFrame, numbersFrame } do
		layer.Size = UDim2.fromScale(1, 1)
		layer.ZIndex = 3 + index
	end
	shadowLayer, unitLayer, barLayer, numberLayer = shadows, unitsFrame, barsFrame, numbersFrame

	local aura = newFrame(root, "TelegraphAura", COLOR_RED, 1)
	aura.AnchorPoint = Vector2.new(0.5, 0.5)
	aura.ZIndex = 4
	local auraCorner = Instance.new("UICorner")
	auraCorner.CornerRadius = UDim.new(1, 0)
	auraCorner.Parent = aura
	telegraphAura = aura

	local rage = newFrame(root, "RageAura", COLOR_RED, 1)
	rage.AnchorPoint = Vector2.new(0.5, 0.5)
	rage.ZIndex = 4
	local rageCorner = Instance.new("UICorner")
	rageCorner.CornerRadius = UDim.new(1, 0)
	rageCorner.Parent = rage
	rageAura = rage

	buildPools(emberLayer, fxFrame)
	StageFx.Init({ Front = fxFrame, Back = fxBack })
	stageTrove:Add(StageFx.Destroy)

	-- Camada de avisos (não treme com o palco): onda, BREAK!, cut-in e flash.
	local top = newFrame(screen, "Overlay", COLOR_WHITE, 1)
	top.Size = UDim2.fromScale(1, 1)
	overlay = top
	local flash = newFrame(top, "Flash", COLOR_WHITE, 1)
	flash.Size = UDim2.fromScale(1, 1)
	flash.ZIndex = 1
	flashFrame = flash
	local banner = newText(top, "WaveBanner", Enum.Font.GothamBlack, COLOR_GOLD)
	banner.AnchorPoint = Vector2.new(0.5, 0.5)
	banner.Visible = false
	banner.ZIndex = 6
	bannerLabel = banner
	local breakText = newText(top, "Break", Enum.Font.GothamBlack, COLOR_GOLD)
	breakText.AnchorPoint = Vector2.new(0.5, 0.5)
	breakText.Text = "BREAK!"
	breakText.Visible = false
	breakText.ZIndex = 8
	breakLabel = breakText
end

-- =====================================================================
-- Unidades
-- =====================================================================

local function buildShadow(pose: Pose): Frame
	local container = Instance.new("Frame")
	container.Name = "Shadow"
	container.BackgroundTransparency = 1
	container.AnchorPoint = Vector2.new(0.5, 0.5)
	container.Active = false
	-- Elipse pixelada em 3 faixas.
	local widths = { 0.62, 1, 0.62 }
	for index, width in widths do
		local row = newFrame(container, `Row{index}`, COLOR_INK, 0.45)
		row.AnchorPoint = Vector2.new(0.5, 0.5)
		row.Size = UDim2.fromScale(width, 0.34)
		row.Position = UDim2.fromScale(0.5, 0.17 + (index - 1) * 0.33)
	end
	container.ZIndex = math.floor(pose.Foot * 1000)
	container.Parent = shadowLayer
	return container
end

local function buildBars(
	snapshot: Snapshot,
	isAlly: boolean
): (Frame, Frame, Frame, Frame, Frame, Frame, TextLabel, Frame, Frame, Frame)
	local bars = Instance.new("Frame")
	bars.Name = `Bars{snapshot.Slot}`
	bars.BackgroundTransparency = 1
	setSz(bars, 0, 0)
	bars.Active = false
	bars.Parent = barLayer

	local hpBack = newFrame(bars, "HpBack", COLOR_INK, 0)
	local stroke = Instance.new("UIStroke")
	stroke.Color = COLOR_INK
	stroke.Thickness = 2
	stroke.Parent = hpBack
	local hpFill = newFrame(hpBack, "HpFill", if isAlly then COLOR_HP_ALLY else COLOR_HP_ENEMY, 0)
	hpFill.Size = UDim2.fromScale(1, 1)

	local energyBack = newFrame(bars, "EnergyBack", COLOR_INK, 0)
	local energyStroke = Instance.new("UIStroke")
	energyStroke.Color = COLOR_INK
	energyStroke.Thickness = 2
	energyStroke.Parent = energyBack
	local energyFill = newFrame(energyBack, "EnergyFill", COLOR_ENERGY, 0)
	energyFill.Size = UDim2.fromScale(0, 1)

	local iconRow = Instance.new("Frame")
	iconRow.Name = "IconRow"
	iconRow.BackgroundTransparency = 1
	iconRow.Active = false
	iconRow.Parent = bars

	local nameLabel = newText(bars, "Name", Enum.Font.GothamBlack, COLOR_WHITE)
	nameLabel.TextScaled = false
	nameLabel.Visible = false

	local timerBack = newFrame(bars, "TimerBack", COLOR_INK, 0)
	timerBack.Visible = false
	local timerStroke = Instance.new("UIStroke")
	timerStroke.Color = COLOR_GOLD
	timerStroke.Thickness = 2
	timerStroke.Parent = timerBack
	local timerFill = newFrame(timerBack, "TimerFill", COLOR_GOLD, 0)
	timerFill.Size = UDim2.fromScale(1, 1)

	local exclaimHolder = Instance.new("Frame")
	exclaimHolder.Name = "ExclaimHolder"
	exclaimHolder.BackgroundTransparency = 1
	exclaimHolder.Visible = false
	exclaimHolder.Active = false
	exclaimHolder.Parent = bars

	return bars, hpBack, hpFill, energyBack, energyFill, iconRow, nameLabel, timerBack, timerFill, exclaimHolder
end

local function releaseUnit(slot: number)
	local unit = units[slot]
	if unit == nil then
		return
	end
	units[slot] = nil
	unit.Sprite:Destroy()
	if unit.Ghosts ~= nil then
		StageFx.DestroyGhostSet(unit.Ghosts)
		unit.Ghosts = nil
	end
	if unit.Exclaim ~= nil then
		unit.Exclaim:Destroy()
	end
	for _, icon in unit.Icons do
		icon:Destroy()
	end
	unit.Root:Destroy()
	unit.Shadow:Destroy()
	unit.Bars:Destroy()
end

local function createUnit(snapshot: Snapshot, pose: Pose, enterDelay: number?, idle: boolean): Unit
	releaseUnit(snapshot.Slot)
	local isAlly = snapshot.Slot < FIRST_ENEMY_SLOT
	local isPet = snapshot.Slot == PET_SLOT

	local root = Instance.new("Frame")
	root.Name = `Unit{snapshot.Slot}`
	root.BackgroundTransparency = 1
	root.AnchorPoint = Vector2.new(0.5, 1)
	root.Active = false
	root.ZIndex = math.floor(pose.Foot * 1000)
	root.Parent = unitLayer

	local sprite = SpriteRenderer.CreateSprite(root, snapshot.DefId, {
		Awakened = snapshot.IsAwakened,
		Shiny = snapshot.IsShiny,
		Facing = if isAlly then "Right" else "Left",
	})
	local bars, hpBack, hpFill, energyBack, energyFill, iconRow, nameLabel, timerBack, timerFill, exclaimHolder =
		buildBars(snapshot, isAlly)
	bars.ZIndex = math.floor(pose.Foot * 1000) + 600
	if snapshot.IsBoss and not idle then
		local definition = EnemyCatalog.ById[snapshot.DefId]
		nameLabel.Text = if definition ~= nil then definition.Name else "Chefe"
		nameLabel.Visible = true
	end
	hpBack.Visible = not idle
	energyBack.Visible = not idle and isAlly and not isPet

	local unit: Unit = {
		Slot = snapshot.Slot,
		DefId = snapshot.DefId,
		Source = snapshot,
		Element = snapshot.Element,
		IsAlly = isAlly,
		IsBoss = snapshot.IsBoss,
		IsPet = isPet,
		Idle = idle,
		Pose = pose,
		Root = root,
		Shadow = buildShadow(pose),
		Sprite = sprite,
		Bars = bars,
		HpBack = hpBack,
		HpFill = hpFill,
		EnergyBack = energyBack,
		EnergyFill = energyFill,
		IconRow = iconRow,
		NameLabel = nameLabel,
		TimerBack = timerBack,
		TimerFill = timerFill,
		ExclaimHolder = exclaimHolder,
		Exclaim = nil,
		Icons = {},
		IconOrder = {},
		Phase = snapshot.Slot * 0.93,
		DisplayHp = snapshot.Hp,
		DisplayEnergy = snapshot.Energy,
		Dead = snapshot.Hp <= 0 and not idle,
		DeadAt = 0,
		Attack = nil,
		Hit = nil,
		Ult = nil,
		Enter = nil,
		Stagger = nil,
		FlashT0 = -10,
		FlashDuration = 0.2,
		FlashPeak = 0.7,
		NumCount = 0,
		AttackStyle = attackStyleOf(snapshot, isAlly, isPet),
		Ghosts = nil,
		Cheer = nil,
		ChargeT0 = nil,
		ChargeDuration = 1,
		LastTransparency = 0,
		FlashApplied = 0,
	}
	if enterDelay ~= nil then
		unit.Enter = { T0 = animClock + enterDelay, Dir = if isAlly then -1 else 1, Power = 1 }
		sprite:SetTransparency(1)
		unit.LastTransparency = 1
	end
	units[snapshot.Slot] = unit
	return unit
end

local function snapshotsInOrder(view: BattleView, enemies: boolean): { Snapshot }
	local list: { Snapshot } = {}
	for slot, combatant in view.Combatants do
		if (slot >= FIRST_ENEMY_SLOT) == enemies then
			table.insert(list, combatant.Snapshot)
		end
	end
	table.sort(list, function(a, b)
		return a.Slot < b.Slot
	end)
	return list
end

local function placeEnemies(snapshots: { Snapshot }, animated: boolean)
	local flags: { boolean } = {}
	for index, snapshot in snapshots do
		flags[index] = snapshot.IsBoss
	end
	local poses = WorldLayout.StageEnemyPoses(flags)
	for index, snapshot in snapshots do
		createUnit(snapshot, poses[index], if animated then 0.12 + (index - 1) * 0.09 else nil, false)
	end
end

local function placeAllies(snapshots: { Snapshot }, animated: boolean)
	for index, snapshot in snapshots do
		createUnit(
			snapshot,
			WorldLayout.StageAllyPose(snapshot.Slot),
			if animated then 0.05 + (index - 1) * 0.07 else nil,
			false
		)
	end
end

-- =====================================================================
-- Ícones de status
-- =====================================================================

local function refreshStatuses(unit: Unit, combatant: ClientTypes.CombatantState?)
	local wanted: { string } = {}
	if combatant ~= nil and combatant.Alive then
		for _, effect in STATUS_PRIORITY do
			if combatant.Statuses[effect] == true and #wanted < MAX_STATUS_ICONS then
				table.insert(wanted, effect)
			end
		end
	end
	local changed = #wanted ~= #unit.IconOrder
	if not changed then
		for index, effect in wanted do
			if unit.IconOrder[index] ~= effect then
				changed = true
				break
			end
		end
	end
	if not changed then
		return
	end
	local keep: { [string]: boolean } = {}
	for _, effect in wanted do
		keep[effect] = true
	end
	for effect, icon in unit.Icons do
		if not keep[effect] then
			icon:Destroy()
			unit.Icons[effect] = nil
		end
	end
	for _, effect in wanted do
		if unit.Icons[effect] == nil then
			unit.Icons[effect] = SpriteRenderer.CreateIcon(unit.IconRow, effect)
		end
	end
	unit.IconOrder = wanted
end

-- =====================================================================
-- Efeitos 2D (golpe, explosão, números)
-- =====================================================================

-- Lado do quadrado do sprite em pixels (proporcional à altura; encolhe em telas mais quadradas que 16:9).
local function unitSize(unit: Unit): number
	return unit.Pose.Size * screenH * WorldLayout.StageAspectScale(screenW / screenH)
end

local function unitCenter(unit: Unit): (number, number)
	local size = unitSize(unit)
	return unit.Pose.X * screenW, unit.Pose.Foot * screenH - size * 0.42
end

-- Tinta do corte: a arte é azul-ciano; elementos diferentes de Água recebem a cor do elemento clareada
-- (a multiplicação escurece os azuis profundos, por isso o branco misturado).
local function slashTint(element: string): Color3
	if not StageFxPlan.VfxNeedsTint("anime_slash", element) then
		return COLOR_WHITE
	end
	return effectColor(element):Lerp(COLOR_WHITE, 0.4)
end

local function spawnSlash(x: number, y: number, size: number, mirror: boolean, tint: Color3?)
	local spec = AssetRegistry.GetVfx("anime_slash")
	if spec == nil or spec.Image == "" then
		return
	end
	for _, label in slashPool do
		if not label.Visible then
			label.Visible = true
			label.ImageTransparency = 0
			label.ImageColor3 = tint or COLOR_WHITE
			table.insert(activeSlashes, {
				Label = label,
				T0 = os.clock(),
				Duration = 0.3,
				X = x,
				Y = y,
				Size = size,
				Rotation = (rng:NextNumber() - 0.5) * 30,
				Mirror = mirror,
				Tint = tint or COLOR_WHITE,
			})
			return
		end
	end
end

local function spawnBurst(x: number, y: number, color: Color3, size: number, duration: number)
	for _, frame in burstPool do
		if not frame.Visible then
			frame.Visible = true
			frame.BackgroundTransparency = 1
			local stroke = frame:FindFirstChildOfClass("UIStroke")
			if stroke == nil then
				return
			end
			stroke.Color = color
			table.insert(activeBursts, {
				Frame = frame,
				Stroke = stroke,
				T0 = os.clock(),
				Duration = duration,
				X = x,
				Y = y,
				Size = size,
			})
			return
		end
	end
end

local function acquireNumberLabel(): TextLabel?
	for _, label in numbersPool do
		if not label.Visible then
			return label
		end
	end
	if #numbersPool >= MAX_NUMBERS or numberLayer == nil then
		return nil
	end
	local label = newText(numberLayer, "Number", Enum.Font.GothamBlack, COLOR_WHITE)
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Visible = false
	table.insert(numbersPool, label)
	return label
end

local function spawnNumber(
	text: string,
	x: number,
	y: number,
	color: Color3,
	scale: number,
	pop: boolean,
	duration: number
)
	local label = acquireNumberLabel()
	if label == nil then
		return
	end
	label.Text = text
	label.TextColor3 = color
	label.TextTransparency = 0
	label.TextStrokeTransparency = 0
	label.Visible = true
	table.insert(activeNumbers, {
		Label = label,
		T0 = os.clock(),
		Duration = duration,
		X = x,
		Y = y,
		Rise = if pop then 0 else 1,
		Drift = (rng:NextNumber() - 0.5) * 0.5,
		BaseScale = scale,
		Pop = pop,
	})
end

-- Leque por alvo: 3 faixas (esquerda/centro/direita, alturas diferentes); no chefe, ao lado do corpo.
local function numberAnchor(unit: Unit): (number, number)
	unit.NumCount += 1
	local lane = unit.NumCount % 3
	local size = unitSize(unit)
	local cx = unit.Pose.X * screenW
	local top = unit.Pose.Foot * screenH - size * 0.94
	if unit.IsBoss then
		local side = if unit.NumCount % 2 == 0 then 1 else -1
		return cx + side * (size * 0.5 + lane * size * 0.08), top + size * (0.30 + lane * 0.12)
	end
	return cx + (lane - 1) * size * 0.28, top + size * (0.12 + lane * 0.05)
end

local function updateEffects(now: number)
	for index = #activeSlashes, 1, -1 do
		local item = activeSlashes[index]
		local p = (now - item.T0) / item.Duration
		if p >= 1 then
			item.Label.Visible = false
			table.remove(activeSlashes, index)
		else
			local size = item.Size * (0.55 + 0.6 * easeOutCubic(math.min(1, p * 1.5)))
			setPos(item.Label, item.X, item.Y)
			setSz(item.Label, if item.Mirror then -size else size, size)
			setRot(item.Label, item.Rotation)
			item.Label.ImageTransparency = if p > 0.55 then (p - 0.55) / 0.45 else 0
		end
	end
	for index = #activeBursts, 1, -1 do
		local item = activeBursts[index]
		local p = (now - item.T0) / item.Duration
		if p >= 1 then
			item.Frame.Visible = false
			table.remove(activeBursts, index)
		else
			local size = item.Size * (0.2 + 0.8 * easeOutCubic(p))
			setPos(item.Frame, item.X, item.Y)
			setSz(item.Frame, size, size)
			item.Stroke.Transparency = p
			item.Stroke.Thickness = math.max(2, 0.012 * screenH * (1 - p))
		end
	end
	for index = #activeNumbers, 1, -1 do
		local item = activeNumbers[index]
		local p = (now - item.T0) / item.Duration
		if p >= 1 then
			item.Label.Visible = false
			table.remove(activeNumbers, index)
		else
			local rise = item.Rise * easeOutCubic(math.min(1, p * 1.4)) * screenH * 0.09
			local scale = item.BaseScale
			if item.Pop then
				scale *= 1 + 0.35 * math.max(0, 1 - p * 6)
			else
				scale *= 1 + 0.4 * math.max(0, 1 - p * 8)
			end
			local size = math.max(14, screenH * 0.034 * scale)
			setTextSize(item.Label, size)
			setSz(item.Label, size * 9, size * 1.6)
			setPos(item.Label, item.X + item.Drift * screenH * 0.05 * p, item.Y - rise)
			local fade = if p > 0.65 then (p - 0.65) / 0.35 else 0
			item.Label.TextTransparency = fade
			item.Label.TextStrokeTransparency = fade
		end
	end
end

-- =====================================================================
-- Cut-in de Ultimate, BREAK!, banner e flash
-- =====================================================================

local function destroyCutIn()
	local active = cutIn
	if active == nil then
		return
	end
	cutIn = nil
	active.Portrait:Destroy()
	if active.Portrait2 ~= nil then
		active.Portrait2:Destroy()
	end
	active.Band:Destroy()
end

local function startCutIn(unit: Unit, skillId: string, seconds: number)
	local layer = overlay
	if layer == nil then
		return
	end
	-- A combinada tem prioridade: enquanto o cut-in duplo está na tela, a Ultimate solo só toca o VFX.
	local current = cutIn
	if current ~= nil and current.Duo then
		return
	end
	destroyCutIn()
	local band = Instance.new("Frame")
	band.Name = "CutIn"
	band.BackgroundTransparency = 1
	band.Size = UDim2.fromScale(1, 1)
	band.ZIndex = 5
	band.Active = false
	band.ClipsDescendants = false
	band.Parent = layer

	local strip = newFrame(band, "Strip", COLOR_INK, 0.12)
	strip.AnchorPoint = Vector2.new(0, 0.5)
	local topLine = newFrame(strip, "TopLine", COLOR_GOLD, 0)
	topLine.Size = UDim2.fromScale(1, 0.05)
	local bottomLine = newFrame(strip, "BottomLine", COLOR_GOLD, 0)
	bottomLine.AnchorPoint = Vector2.new(0, 1)
	bottomLine.Position = UDim2.fromScale(0, 1)
	bottomLine.Size = UDim2.fromScale(1, 0.05)

	local lines: { Frame } = {}
	for index = 1, 6 do
		local line = newFrame(strip, `Speed{index}`, COLOR_WHITE, 0.7)
		line.AnchorPoint = Vector2.new(0, 0.5)
		line.Size = UDim2.fromScale(0.25, 0.012)
		line.Position = UDim2.fromScale(0, 0.12 + index * 0.13)
		lines[index] = line
	end

	local holder = Instance.new("Frame")
	holder.Name = "PortraitHolder"
	holder.BackgroundTransparency = 1
	holder.AnchorPoint = Vector2.new(0.5, 1)
	holder.Active = false
	holder.ZIndex = 3
	holder.Parent = band
	local portrait = SpriteRenderer.CreatePortrait(holder, unit.DefId, { Awakened = unit.Source.IsAwakened })

	local title = newText(band, "SkillName", Enum.Font.GothamBlack, COLOR_GOLD)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.AnchorPoint = Vector2.new(0, 0.5)
	title.Text = string.upper(skillNameOf(skillId))
	title.ZIndex = 4
	local sub = newText(band, "HeroName", Enum.Font.GothamBold, COLOR_IVORY)
	sub.TextXAlignment = Enum.TextXAlignment.Left
	sub.AnchorPoint = Vector2.new(0, 0.5)
	sub.Text = nameOf(unit.DefId)
	sub.ZIndex = 4

	cutIn = {
		T0 = os.clock(),
		Duration = seconds,
		Duo = false,
		Band = band,
		Strip = strip,
		Portrait = portrait,
		PortraitHolder = holder,
		Title = title,
		Sub = sub,
		Lines = lines,
		Strip2 = nil,
		Portrait2 = nil,
		PortraitHolder2 = nil,
		Sub2 = nil,
		Lines2 = {},
		Layout = nil,
		LayoutW = 0,
		LayoutH = 0,
	}
	-- Guarda a faixa na posição inicial (fora da tela) até o primeiro quadro.
	strip.Size = UDim2.fromScale(1, 0)
end

-- Cut-in duplo da Ultimate Combinada (split-screen): faixa A entra pela esquerda com o retrato de quem aciona,
-- faixa B pela direita com o do parceiro; o nome da técnica fica no centro. Um único cut-in por evento.
local function startDuoCutIn(source: Unit, partner: Unit?, techniqueName: string, profile: StageFxPlan.Profile)
	local layer = overlay
	if layer == nil then
		return
	end
	destroyCutIn()
	local other = partner or source
	local colorA = effectColor(source.Element)
	local colorB = effectColor(other.Element)
	local band = Instance.new("Frame")
	band.Name = "DuoCutIn"
	band.BackgroundTransparency = 1
	band.Size = UDim2.fromScale(1, 1)
	band.ZIndex = 5
	band.Active = false
	band.Parent = layer

	local function buildStrip(name: string, color: Color3): (Frame, { Frame })
		local strip = newFrame(band, name, COLOR_INK, 0.3)
		strip.ZIndex = 5
		local topLine = newFrame(strip, "TopLine", color, 0)
		topLine.Size = UDim2.fromScale(1, 0.05)
		local bottomLine = newFrame(strip, "BottomLine", color, 0)
		bottomLine.AnchorPoint = Vector2.new(0, 1)
		bottomLine.Position = UDim2.fromScale(0, 1)
		bottomLine.Size = UDim2.fromScale(1, 0.05)
		local streaks: { Frame } = {}
		if profile.Tier == "Full" then
			for index = 1, 4 do
				local line = newFrame(strip, `Speed{index}`, color:Lerp(COLOR_WHITE, 0.4), 0.65)
				line.AnchorPoint = Vector2.new(0, 0.5)
				line.Size = UDim2.fromScale(0.22, 0.014)
				line.Position = UDim2.fromScale(0, 0.15 + index * 0.17)
				streaks[index] = line
			end
		end
		return strip, streaks
	end
	local stripA, linesA = buildStrip("StripA", colorA)
	local stripB, linesB = buildStrip("StripB", colorB)
	stripA.AnchorPoint = Vector2.new(0, 0)
	stripB.AnchorPoint = Vector2.new(0, 0)

	local function buildPortrait(unit: Unit): (Frame, SpriteHandle)
		local holder = Instance.new("Frame")
		holder.Name = "PortraitHolder"
		holder.BackgroundTransparency = 1
		holder.AnchorPoint = Vector2.new(0.5, 1)
		holder.Active = false
		holder.ZIndex = 7
		holder.Parent = band
		return holder, SpriteRenderer.CreatePortrait(holder, unit.DefId, { Awakened = unit.Source.IsAwakened })
	end
	local holderA, portraitA = buildPortrait(source)
	local holderB, portraitB = buildPortrait(other)

	local title = newText(band, "TechniqueName", Enum.Font.GothamBlack, COLOR_GOLD)
	title.AnchorPoint = Vector2.new(0.5, 0.5)
	title.TextScaled = true
	title.Text = string.upper(techniqueName)
	title.ZIndex = 8
	local subA = newText(band, "HeroNameA", Enum.Font.GothamBold, COLOR_IVORY)
	subA.TextXAlignment = Enum.TextXAlignment.Left
	subA.AnchorPoint = Vector2.new(0, 0.5)
	subA.Text = nameOf(source.DefId)
	subA.ZIndex = 8
	local subB = newText(band, "HeroNameB", Enum.Font.GothamBold, COLOR_IVORY)
	subB.TextXAlignment = Enum.TextXAlignment.Right
	subB.AnchorPoint = Vector2.new(1, 0.5)
	subB.Text = nameOf(other.DefId)
	subB.ZIndex = 8

	cutIn = {
		T0 = os.clock(),
		Duration = profile.DuoCutInSeconds,
		Duo = true,
		Band = band,
		Strip = stripA,
		Portrait = portraitA,
		PortraitHolder = holderA,
		Title = title,
		Sub = subA,
		Lines = linesA,
		Strip2 = stripB,
		Portrait2 = portraitB,
		PortraitHolder2 = holderB,
		Sub2 = subB,
		Lines2 = linesB,
		Layout = nil,
		LayoutW = 0,
		LayoutH = 0,
	}
	stripA.Size = UDim2.fromScale(1, 0)
	stripB.Size = UDim2.fromScale(1, 0)
end

local function updateDuoCutIn(active: CutIn, p: number)
	local stripB = active.Strip2
	local holderB = active.PortraitHolder2
	local subB = active.Sub2
	if stripB == nil or holderB == nil or subB == nil then
		destroyCutIn()
		return
	end
	local layout = active.Layout
	if layout == nil or active.LayoutW ~= screenW or active.LayoutH ~= screenH then
		layout = StageFxPlan.DuoLayout(
			screenW,
			screenH,
			WorldLayout.Stage.LeftBar,
			WorldLayout.Stage.TopHud,
			WorldLayout.Stage.BottomHud
		)
		active.Layout = layout
		active.LayoutW, active.LayoutH = screenW, screenH
	end
	local placed = layout :: StageFxPlan.DuoLayout
	local inP = easeOutCubic(math.min(1, p / 0.16))
	local portraitIn = easeOutCubic(math.min(1, p / 0.22))
	local outP = if p > 0.8 then easeInCubic((p - 0.8) / 0.2) else 0
	local fade = 0.3 + outP * 0.7

	setSz(active.Strip, screenW, placed.BandHeight)
	setPos(active.Strip, -(1 - inP) * screenW - outP * screenW * 0.5, placed.BandAY)
	active.Strip.BackgroundTransparency = fade
	setSz(stripB, screenW, placed.BandHeight)
	setPos(stripB, (1 - inP) * screenW + outP * screenW * 0.5, placed.BandBY)
	stripB.BackgroundTransparency = fade

	setSz(active.PortraitHolder, placed.PortraitSize, placed.PortraitSize)
	setPos(
		active.PortraitHolder,
		placed.PortraitAX - (1 - portraitIn) * screenW * 0.7 - outP * screenW * 0.5,
		placed.PortraitABottom
	)
	setSz(holderB, placed.PortraitSize, placed.PortraitSize)
	setPos(holderB, placed.PortraitBX + (1 - portraitIn) * screenW * 0.7 + outP * screenW * 0.5, placed.PortraitBBottom)

	local nameIn = (1 - easeOutCubic(math.min(1, math.max(0, p - 0.06) / 0.2))) * screenW * 0.5
	setTextSize(active.Sub, placed.NameSize)
	setSz(active.Sub, placed.NameWidth, placed.NameSize * 1.5)
	setPos(active.Sub, placed.NameAX - nameIn - outP * screenW * 0.5, placed.NameAY)
	setTextSize(subB, placed.NameSize)
	setSz(subB, placed.NameWidth, placed.NameSize * 1.5)
	setPos(subB, placed.NameBX + nameIn + outP * screenW * 0.5, placed.NameBY)

	-- Nome da técnica: estoura grande e assenta (largura fixa, TextScaled).
	local pop = 1 + 0.6 * math.max(0, 1 - p * 7)
	local titleHeight = placed.TitleSize * 1.35 * pop
	setSz(active.Title, placed.TitleWidth * pop, titleHeight)
	setPos(active.Title, placed.TitleX, placed.TitleY)
	local titleFade = math.max(if p < 0.08 then 1 - p / 0.08 else 0, outP)
	active.Title.TextTransparency = titleFade
	active.Title.TextStrokeTransparency = titleFade
	for _, text in { active.Sub, subB } do
		text.TextTransparency = outP
		text.TextStrokeTransparency = outP
	end
	for index, line in active.Lines do
		line.Position = UDim2.fromScale(((p * 3 + index * 0.37) % 1) * 1.3 - 0.25, 0.15 + index * 0.17)
	end
	for index, line in active.Lines2 do
		line.Position = UDim2.fromScale(1.05 - ((p * 3 + index * 0.41) % 1) * 1.3, 0.15 + index * 0.17)
	end
end

local function updateCutIn(now: number)
	local active = cutIn
	if active == nil then
		return
	end
	local p = (now - active.T0) / active.Duration
	if p >= 1 then
		destroyCutIn()
		return
	end
	if active.Duo then
		updateDuoCutIn(active, p)
		return
	end
	local strip = active.Strip
	local inP = easeOutCubic(math.min(1, p / 0.18))
	local outP = if p > 0.82 then easeInCubic((p - 0.82) / 0.18) else 0
	local bandHeight = screenH * 0.26 * inP * (1 - outP * 0.5)
	setPos(strip, 0, screenH * 0.40)
	setSz(strip, screenW, bandHeight)
	strip.BackgroundTransparency = 0.12 + outP * 0.88

	local portraitSize = screenH * 0.46
	setSz(active.PortraitHolder, portraitSize, portraitSize)
	-- Retrato nunca invade a barra de botões da esquerda (x >= 12% da largura).
	local finalX = math.max(screenW * 0.20, screenW * WorldLayout.Stage.LeftBar + portraitSize * 0.5 + 4)
	local slideIn = (1 - easeOutCubic(math.min(1, p / 0.22))) * screenW * 0.9
	local slideOut = outP * screenW * 0.7
	setPos(active.PortraitHolder, finalX + slideIn + slideOut, screenH * 0.40 + screenH * 0.19)
	local titleIn = (1 - easeOutCubic(math.min(1, math.max(0, p - 0.05) / 0.22))) * screenW * 0.7
	local titleX = math.max(screenW * 0.36, finalX + portraitSize * 0.5 + screenW * 0.015)
	setTextSize(active.Title, math.max(18, screenH * 0.085))
	setSz(active.Title, screenW - titleX - screenW * 0.02, screenH * 0.11)
	setPos(active.Title, titleX + titleIn + slideOut, screenH * 0.425)
	setTextSize(active.Sub, math.max(12, screenH * 0.04))
	setSz(active.Sub, screenW * 0.5, screenH * 0.06)
	setPos(active.Sub, titleX + titleIn + slideOut, screenH * 0.365)
	active.Title.TextTransparency = outP
	active.Title.TextStrokeTransparency = outP
	active.Sub.TextTransparency = outP
	active.Sub.TextStrokeTransparency = outP
	for index, line in active.Lines do
		local travel = ((p * 3 + index * 0.37) % 1)
		line.Position = UDim2.fromScale(travel * 1.3 - 0.25, 0.12 + index * 0.13)
	end
end

local function showBanner(text: string, color: Color3, duration: number)
	local label = bannerLabel
	if label == nil then
		return
	end
	label.Text = text
	label.TextColor3 = color
	label.Visible = true
	bannerT0 = os.clock()
	bannerDuration = duration
end

local function updateBanner(now: number)
	local label = bannerLabel
	if label == nil or not label.Visible then
		return
	end
	local p = (now - bannerT0) / bannerDuration
	if p >= 1 then
		label.Visible = false
		return
	end
	local slide = if p < 0.15 then 1 - easeOutCubic(p / 0.15) else 0
	local fade = if p > 0.8 then (p - 0.8) / 0.2 else 0
	setTextSize(label, math.max(20, screenH * 0.075))
	setSz(label, screenW * 0.8, screenH * 0.1)
	setPos(label, screenW * 0.5 - slide * screenW * 0.4, screenH * 0.235)
	label.TextTransparency = fade
	label.TextStrokeTransparency = fade
end

local function triggerBreak()
	breakT0 = os.clock()
	flashT0 = breakT0
	if breakLabel ~= nil then
		breakLabel.Visible = true
	end
end

local function updateBreak(now: number)
	local label = breakLabel
	if label ~= nil and label.Visible then
		local p = (now - breakT0) / 1.0
		if p >= 1 then
			label.Visible = false
		else
			local pop = if p < 0.15 then 2.2 - 1.2 * easeOutCubic(p / 0.15) else 1
			local fade = if p > 0.7 then (p - 0.7) / 0.3 else 0
			local size = math.max(30, screenH * 0.2 * pop)
			setTextSize(label, size)
			setSz(label, screenW, size * 1.2)
			setRot(label, -6)
			setPos(label, screenW * 0.5 + math.sin(p * 60) * (1 - p) * screenH * 0.01, screenH * 0.42)
			label.TextTransparency = fade
			label.TextStrokeTransparency = fade
		end
	end
	local flash = flashFrame
	if flash ~= nil then
		local p = (now - flashT0) / 0.18
		flash.BackgroundTransparency = if p < 0 or p >= 1 then 1 else 0.6 + 0.4 * p
		flash.BackgroundColor3 = COLOR_GOLD
	end
end

-- =====================================================================
-- Atualização por quadro
-- =====================================================================

local function flashStrength(unit: Unit): number
	local p = (animClock - unit.FlashT0) / unit.FlashDuration
	if p < 0 or p >= 1 then
		return 0
	end
	return (1 - p) * unit.FlashPeak
end

-- SetFlash só na transição (degraus de 0,02): o handle de Pixel Grid percorre todos os Frames a cada chamada.
local function applyFlash(unit: Unit, strength: number)
	local quantized = math.floor(math.clamp(strength, 0, 1) * 50 + 0.5) / 50
	if quantized ~= unit.FlashApplied then
		unit.FlashApplied = quantized
		unit.Sprite:SetFlash(COLOR_RED, quantized)
	end
end

local function setUnitTransparency(unit: Unit, transparency: number)
	if
		math.abs(transparency - unit.LastTransparency) > 0.004
		or (transparency == 0) ~= (unit.LastTransparency == 0)
	then
		unit.LastTransparency = transparency
		unit.Sprite:SetTransparency(transparency)
	end
end

local function layoutBars(unit: Unit, cx: number, top: number, size: number)
	local bossScale = if unit.IsBoss then 1 else 0
	local barWidth = size * (0.40 + 0.22 * bossScale)
	local hpHeight = math.max(5, screenH * (0.014 + 0.006 * bossScale))
	local energyHeight = math.max(3, screenH * 0.008)
	local bottom = top + size * 0.10
	local hasEnergy = unit.EnergyBack.Visible
	local cursor = bottom
	if hasEnergy then
		setPos(unit.EnergyBack, cx - barWidth * 0.5, cursor - energyHeight)
		setSz(unit.EnergyBack, barWidth, energyHeight)
		cursor -= energyHeight + 1
	end
	setPos(unit.HpBack, cx - barWidth * 0.5, cursor - hpHeight)
	setSz(unit.HpBack, barWidth, hpHeight)
	cursor -= hpHeight + 3

	local iconPx = math.max(10, screenH * 0.035)
	local count = #unit.IconOrder
	if count > 0 then
		local total = count * (iconPx + 2)
		setPos(unit.IconRow, cx - total * 0.5, cursor - iconPx)
		setSz(unit.IconRow, total, iconPx)
		for index, effect in unit.IconOrder do
			local icon = unit.Icons[effect]
			if icon ~= nil then
				setSz(icon.Root, iconPx, iconPx)
				setPos(icon.Root, (index - 1) * (iconPx + 2), 0)
			end
		end
		cursor -= iconPx + 3
	end
	if unit.IsBoss then
		setTextSize(unit.NameLabel, math.max(12, screenH * 0.03))
		setSz(unit.NameLabel, size * 0.9, screenH * 0.04)
		setPos(unit.NameLabel, cx - size * 0.45, cursor - screenH * 0.04)
	end
end

local function updateUnit(unit: Unit, now: number, real: number, dt: number)
	local pose = unit.Pose
	local size = unitSize(unit)
	local cx = pose.X * screenW
	local footY = pose.Foot * screenH
	local dx, dy, rotation, scale = 0.0, 0.0, 0.0, 1.0
	local transparency = 0.0
	local alive = not unit.Dead
	local sign = if unit.IsAlly then 1 else -1 -- direção para o inimigo

	-- Fase 2 da Raid: aura vermelha/dourada pulsando sob o chefe vivo, mais intensa que o telegraph.
	if unit.IsBoss then
		local rage = rageAura
		if rage ~= nil then
			if rageActive and alive then
				local width = size * (1.0 + 0.08 * math.sin(real * 6))
				setSz(rage, width, width * 0.3)
				setPos(rage, cx, footY - size * 0.02)
				rage.BackgroundTransparency = 0.5 + 0.12 * math.sin(real * 8)
				rage.BackgroundColor3 = COLOR_RED:Lerp(COLOR_EMBER, 0.5 + 0.5 * math.sin(real * 5))
			else
				rage.BackgroundTransparency = 1
			end
		end
	end

	if alive then
		if unit.IsPet then
			dy -= (0.12 + math.sin(now * 2.2 + unit.Phase) * 0.1) * size
		elseif unit.IsAlly then
			dy -= math.abs(math.sin(now * 2.6 + unit.Phase)) * 0.03 * size
		else
			scale += math.sin(now * 2.0 + unit.Phase) * 0.012
		end
	end

	local enter = unit.Enter
	if enter ~= nil then
		local p = (now - enter.T0) / 0.5
		if p < 0 then
			transparency = 1
			dx += enter.Dir * screenW * 0.12
		elseif p >= 1 then
			unit.Enter = nil
		else
			dx += enter.Dir * screenW * 0.12 * (1 - easeOutCubic(p))
			transparency = math.max(transparency, 1 - easeOutCubic(math.min(1, p * 1.6)))
		end
	end

	local attack = unit.Attack
	if attack ~= nil then
		local p = (now - attack.T0) / (attack.Dur or 0.36)
		local style = attack.Style
		if p >= 1 then
			unit.Attack = nil
		elseif p > 0 then
			if style == "Melee" or style == "Dash" then
				local curve = if style == "Dash" then StageFxPlan.DashCurve(p) else StageFxPlan.MeleeCurve(p)
				dx += attack.Dir * attack.Power * screenW * curve
				scale += 0.08 * curve
			elseif style == "Ranged" then
				local back, lean, squash = StageFxPlan.RangedPose(p)
				dx += -sign * back * 0.05 * size
				rotation += sign * lean
				scale += squash
			elseif style == "Heavy" then
				local height, forward, land = StageFxPlan.HeavyPose(p)
				dx += attack.Dir * attack.Power * screenW * forward
				dy -= (if unit.IsBoss then 0.14 else 0.28) * size * height
				scale += land
			elseif style == "Support" then
				local float = StageFxPlan.SupportPose(p)
				dy -= 0.1 * size * float
				scale += 0.05 * float
			else
				local curve = if p < 0.3 then (p / 0.3) ^ 2 else 1 - (p - 0.3) / 0.7
				dx += attack.Dir * attack.Power * screenW * curve
				scale += 0.06 * curve
			end
		end
	end

	local hit = unit.Hit
	if hit ~= nil then
		local p = (now - hit.T0) / 0.3
		if p >= 1 then
			unit.Hit = nil
		elseif p > 0 then
			local back = (1 - p) * (1 - p)
			dx += -sign * hit.Power * size * back
			dy -= hit.Power * 0.12 * size * back
		end
	end

	local ult = unit.Ult
	if ult ~= nil then
		local p = (now - ult.T0) / 0.6
		if p >= 1 then
			unit.Ult = nil
		elseif p > 0 then
			local curve = math.sin(p * math.pi)
			dy -= 0.22 * size * curve
			scale += 0.1 * curve
		end
	end

	local stagger = unit.Stagger
	if stagger ~= nil then
		local p = (now - stagger.T0) / 1.0
		if p >= 1 then
			unit.Stagger = nil
		elseif p > 0 then
			local damp = 1 - p
			dx += -sign * 0.12 * size * damp
			rotation += math.sin(p * 18) * 6 * damp
		end
	end

	local cheer = unit.Cheer
	if cheer ~= nil and alive then
		dy -= math.abs(math.sin((now - cheer) * 7 + unit.Phase)) * 0.14 * size
	end

	local charging = unit.ChargeT0
	local flashOverride = false
	if charging ~= nil then
		local progress = math.clamp((real - charging) / unit.ChargeDuration, 0, 1)
		scale += 0.03 + 0.03 * math.sin(real * 16)
		dx += math.noise(real * 30, unit.Slot) * 0.02 * size * (0.4 + progress)
		setFill(unit.TimerFill, 1 - progress)
		unit.TimerFill.BackgroundColor3 = COLOR_GOLD:Lerp(COLOR_RED, progress)
		applyFlash(unit, 0.12 + 0.2 * (0.5 + 0.5 * math.sin(real * 18)) * (0.4 + progress))
		flashOverride = true
		local exclaim = unit.Exclaim
		if exclaim ~= nil then
			local pulse = 0.9 + 0.1 * math.sin(real * 14)
			local box = screenH * 0.15
			setSz(unit.ExclaimHolder, box * pulse, box * pulse)
			setPos(
				unit.ExclaimHolder,
				cx - 0.36 * size - box * pulse * 0.5,
				footY - size * 0.94 + size * 0.30 - box * 0.5
			)
			exclaim.Root.Size = UDim2.fromScale(1, 1)
		end
		local timerWidth = size * 0.5
		local timerHeight = math.max(8, screenH * 0.03)
		setSz(unit.TimerBack, timerWidth, timerHeight)
		setPos(unit.TimerBack, cx - 0.36 * size - timerWidth * 0.5, footY - size * 0.94 + size * 0.30 + screenH * 0.085)
		local aura = telegraphAura
		if aura ~= nil then
			local width = size * (0.7 + 0.5 * easeOutCubic(progress))
			setSz(aura, width, width * 0.28)
			setPos(aura, cx, footY - size * 0.02)
			aura.BackgroundTransparency = 0.72 - 0.3 * progress + 0.08 * math.sin(real * 20)
			aura.BackgroundColor3 = COLOR_RED:Lerp(COLOR_GOLD, 0.3 * math.sin(real * 9) ^ 2)
		end
	end

	if unit.Dead then
		local p = math.clamp((now - unit.DeadAt) / 0.7, 0, 1)
		local eased = easeOutCubic(p)
		rotation += (if unit.IsAlly then -78 else 78) * eased * (if unit.IsAlly then 1 else 0.4)
		dy += 0.08 * size * eased
		if unit.IsAlly then
			transparency = math.max(transparency, 0.45 * eased)
		else
			transparency = math.max(transparency, math.clamp((p - 0.2) / 0.8, 0, 1))
		end
	end

	local drawSize = size * scale
	setSz(unit.Root, drawSize, drawSize)
	setPos(unit.Root, cx + dx, footY + WorldLayout.Stage.FootMargin * size + dy)
	setRot(unit.Root, rotation)
	setUnitTransparency(unit, transparency)

	-- Sombra pixelada no chão (acompanha só o deslocamento horizontal).
	local shadowWidth = size * (if unit.IsPet then 0.4 else 0.62)
	setSz(unit.Shadow, shadowWidth, shadowWidth * 0.26)
	setPos(unit.Shadow, cx + dx * 0.6, footY - size * 0.005)
	setVisible(unit.Shadow, transparency < 0.95)

	if not flashOverride then
		applyFlash(unit, flashStrength(unit))
	end

	-- Barras: HP e energia lidos do estado real, suavizados.
	local barsVisible = not unit.Idle and not unit.Dead and transparency < 0.6
	setVisible(unit.HpBack, barsVisible)
	setVisible(unit.NameLabel, unit.IsBoss and barsVisible)
	local view = currentView
	if view ~= nil and not unit.Idle then
		local combatant = view.Combatants[unit.Slot]
		if combatant ~= nil and combatant.Snapshot == unit.Source then
			local maxHp = math.max(1, combatant.Snapshot.MaxHp)
			unit.DisplayHp += (combatant.Hp - unit.DisplayHp) * (1 - math.exp(-14 * dt))
			local pct = math.clamp(unit.DisplayHp / maxHp, 0, 1)
			setFill(unit.HpFill, pct)
			if unit.IsAlly then
				unit.HpFill.BackgroundColor3 = if pct < 0.3 then COLOR_HP_LOW else COLOR_HP_ALLY
			end
			if unit.EnergyBack.Visible then
				local maxEnergy = math.max(1, combatant.Snapshot.MaxEnergy)
				unit.DisplayEnergy += (combatant.Energy - unit.DisplayEnergy) * (1 - math.exp(-14 * dt))
				unit.EnergyFill.Size = UDim2.fromScale(math.clamp(unit.DisplayEnergy / maxEnergy, 0, 1), 1)
			end
		end
	end
	setVisible(unit.EnergyBack, not unit.Idle and unit.IsAlly and not unit.IsPet and barsVisible)
	setVisible(unit.IconRow, barsVisible)
	local top = footY + WorldLayout.Stage.FootMargin * size - size
	layoutBars(unit, cx, top, size)
end

local function updateBackdrop(stageNow: number)
	local holder = backdropHolder
	if holder == nil then
		return
	end
	local imageHeight = screenH * WorldLayout.Stage.BackdropHeight
	local imageWidth = math.max(imageHeight * BACKDROP_ASPECT, screenW * 1.06)
	imageHeight = imageWidth / BACKDROP_ASPECT
	local parallax = math.sin(stageNow * 0.12) * PARALLAX_FRACTION * screenW
	setSz(holder, imageWidth, imageHeight)
	setPos(holder, (screenW - imageWidth) * 0.5 + parallax, screenH * (1 + BACKDROP_BOTTOM_MARGIN) - imageHeight)
	if backdropImage == nil then
		-- Fallback sem arte: cobre a tela (o piso começa a ~65% da altura).
		setSz(holder, screenW * 1.06, screenH * 1.06)
		setPos(holder, -screenW * 0.03 + parallax, -screenH * 0.03)
	end
end

local function updateEmbers(dt: number, stageNow: number)
	for _, ember in embers do
		ember.Y -= ember.Speed * dt
		if ember.Y < -0.05 then
			ember.Y = 1.05
			ember.X = rng:NextNumber()
		end
		local px = ember.Size * math.max(1, screenH / 540)
		local x = ember.X * screenW + math.sin(stageNow * 0.8 + ember.Phase) * ember.Sway * screenW
		setPos(ember.Frame, math.floor(x), math.floor(ember.Y * screenH))
		setSz(ember.Frame, px, px)
		local alpha = math.floor((0.25 + 0.5 * (0.5 + 0.5 * math.sin(stageNow * 3 + ember.Phase))) * 20 + 0.5) / 20
		if alpha ~= ember.Alpha then
			ember.Alpha = alpha
			ember.Frame.BackgroundTransparency = alpha
		end
	end
end

-- =====================================================================
-- Eventos
-- =====================================================================

local function startFlash(unit: Unit, duration: number, peak: number)
	unit.FlashT0 = animClock
	unit.FlashDuration = duration
	unit.FlashPeak = peak
end

local function stopCharging(unit: Unit)
	unit.ChargeT0 = nil
	unit.TimerBack.Visible = false
	unit.ExclaimHolder.Visible = false
	if unit.Exclaim ~= nil then
		unit.Exclaim:Destroy()
		unit.Exclaim = nil
	end
	if telegraphAura ~= nil then
		telegraphAura.BackgroundTransparency = 1
	end
	unit.Sprite:SetFlash(COLOR_RED, 0)
	unit.FlashApplied = 0
end

-- =====================================================================
-- Coreografias (Fase 3.5): ataque por estilo, Ultimates e combinada. Só visual: HP/UI seguem os eventos.
-- =====================================================================

type Palette = { Color: Color3, Element: string, Vfx: string }

local MAX_GHOSTS = 3

-- Duração de efeito encurtada pela velocidade da batalha.
local function ft(seconds: number): number
	return StageFxPlan.FxTime(seconds, battleSpeed())
end

local function groundOf(unit: Unit): (number, number)
	return unit.Pose.X * screenW, unit.Pose.Foot * screenH
end

-- Frente do corpo do atacante (de onde saem projéteis e pulsos).
local function muzzleOf(unit: Unit): (number, number)
	local cx, cy = unitCenter(unit)
	local size = unitSize(unit)
	return cx + (if unit.IsAlly then 1 else -1) * size * 0.3, cy - size * 0.05
end

local function makePalette(element: string, color: Color3?): Palette
	return { Color = color or effectColor(element), Element = element, Vfx = StageFxPlan.ElementVfxKey(element) }
end

-- Tinta clara do elemento quando a arte do VFX não nasce naquela cor.
local function vfxTint(vfxKey: string, entry: Palette): Color3?
	if StageFxPlan.VfxNeedsTint(vfxKey, entry.Element) then
		return entry.Color:Lerp(COLOR_WHITE, 0.4)
	end
	return nil
end

local function ensureGhosts(unit: Unit): StageFx.GhostSet?
	local existing = unit.Ghosts
	if existing ~= nil then
		return existing
	end
	local parent = unitLayer
	if parent == nil then
		return nil
	end
	local set = StageFx.NewGhostSet(parent, unit.DefId, {
		Awakened = unit.Source.IsAwakened,
		Shiny = unit.Source.IsShiny,
		Facing = if unit.IsAlly then "Right" else "Left",
	}, effectColor(unit.Element), MAX_GHOSTS)
	unit.Ghosts = set
	return set
end

-- Rastros do avanço: cópias coloridas deixadas ao longo da ida (`powerFraction` = deslocamento final em fração da largura).
local function playAfterimages(unit: Unit, powerFraction: number, count: number)
	local set = ensureGhosts(unit)
	if set == nil then
		return
	end
	local size = unitSize(unit)
	local baseX = unit.Pose.X * screenW
	local bottom = unit.Pose.Foot * screenH + WorldLayout.Stage.FootMargin * size
	local zIndex = unit.Root.ZIndex - 1
	for _, step in StageFxPlan.AfterimageSchedule(count, ft(StageFxPlan.MeleeSeconds)) do
		local x = baseX + powerFraction * screenW * step.Fraction
		StageFx.Schedule(step.Delay, function()
			StageFx.PlayGhost(set, x, bottom, size, zIndex, ft(0.22))
		end)
	end
end

local function targetUnits(slots: { number }, limit: number): { Unit }
	local list: { Unit } = {}
	for _, slot in slots do
		local unit = units[slot]
		if unit ~= nil then
			table.insert(list, unit)
			if #list >= limit then
				break
			end
		end
	end
	return list
end

-- Reação do alvo ao golpe: knockback, flash, som e marca de impacto (corte tingido ou estouro de cor).
local function playImpact(target: Unit, isCrit: boolean, element: string, kind: string, fast: boolean)
	target.Hit = { T0 = animClock, Dir = 1, Power = if isCrit then 0.2 else 0.1 }
	-- Flash vermelho curto com intervalo mínimo por alvo (hits em sequência não ficam chapados).
	if isCrit then
		startFlash(target, 0.1, 1.0)
	elseif animClock - target.FlashT0 > 0.2 then
		startFlash(target, 0.08, 0.7)
	end
	AudioController.PlaySfx(if isCrit then "Crit" else "Hit")
	if (not fast or isCrit) and StageFx.CanSpend(1, isCrit) then
		StageFx.Spend(1)
		local cx, cy = unitCenter(target)
		if kind == "Slash" then
			-- Arco azul: nativo para golpes dos aliados (alvo à direita), espelhado nos golpes dos inimigos.
			spawnSlash(
				cx,
				cy,
				screenH * (if target.IsBoss then 0.5 else 0.38) * (if isCrit then 1.2 else 1),
				target.IsAlly,
				slashTint(element)
			)
		else
			spawnBurst(cx, cy, effectColor(element), screenH * (if isCrit then 0.3 else 0.22), 0.32)
		end
	end
	if isCrit and not fast then
		hitstopUntil = math.max(hitstopUntil, os.clock() + HITSTOP_CRIT)
		CameraController.Shake(0.22)
	end
end

-- Executa a reação já ou depois de `delay` (só se o alvo ainda é a mesma unidade em cena).
local function impactAfter(delay: number, target: Unit, isCrit: boolean, element: string, kind: string, fast: boolean)
	if delay <= 0.01 then
		playImpact(target, isCrit, element, kind, fast)
		return
	end
	StageFx.Schedule(delay, function()
		if units[target.Slot] == target then
			playImpact(target, isCrit, element, kind, fast)
		end
	end)
end

local function handleAttack(source: Unit?, target: Unit?, damage: number, isCrit: boolean, effectiveness: number)
	local fast = skipEffects()
	if target == nil then
		return
	end
	-- Números e dano em tela: imediatos (a informação nunca espera a coreografia).
	local x, y = numberAnchor(target)
	local color = if target.IsAlly then COLOR_DAMAGE_ALLY else COLOR_WHITE
	local scale = 1.0
	local text = formatDamage(damage)
	if isCrit then
		color = COLOR_GOLD
		scale = 1.55
	elseif effectiveness > 1.01 then
		color = COLOR_ADVANTAGE
		scale = 1.15
	elseif effectiveness < 0.99 then
		color = COLOR_DIM
		scale = 0.85
	end
	if effectiveness > 1.01 then
		text ..= " ▲"
	end
	spawnNumber(text, x, y, color, scale, false, if isCrit then 1.0 else 0.8)

	local element = if source ~= nil then source.Element else target.Element
	if source == nil or source.Dead then
		impactAfter(0, target, isCrit, element, "Slash", fast)
		return
	end

	local backlog = (#queue - queueHead) > BACKLOG_LIMIT
	local speed = battleSpeed()
	local profile = StageFx.GetProfile(speed)
	local vfx = profile.Tier ~= "Minimal" and not backlog
	local distance = target.Pose.X - source.Pose.X -- fração da largura, com sinal
	local style = source.AttackStyle
	local tx, ty = unitCenter(target)

	if style == "Melee" then
		local power = distance * 0.55
		source.Attack = { T0 = animClock, Dir = 1, Power = power, Style = "Melee", Dur = ft(StageFxPlan.MeleeSeconds) }
		if vfx then
			playAfterimages(source, power, profile.Afterimages)
		end
		impactAfter(
			if vfx then ft(StageFxPlan.MeleeSeconds * StageFxPlan.MeleeImpactFraction) else 0,
			target,
			isCrit,
			element,
			"Slash",
			fast
		)
	elseif style == "Ranged" then
		local duration = ft(StageFxPlan.RangedSeconds)
		source.Attack = { T0 = animClock, Dir = 1, Power = 0, Style = "Ranged", Dur = duration }
		if not vfx then
			impactAfter(duration * StageFxPlan.RangedFireFraction, target, isCrit, element, "Burst", fast)
		else
			local mx, my = muzzleOf(source)
			local shotColor = effectColor(element)
			StageFx.Schedule(duration * StageFxPlan.RangedFireFraction, function()
				local function arrive()
					if units[target.Slot] == target then
						playImpact(target, isCrit, element, "Burst", false)
					end
				end
				if StageFxPlan.UsesBeam(element) then
					StageFx.LightningBeam(mx, my, tx, ty, ft(0.26), isCrit)
					arrive()
				elseif
					not StageFx.Projectile(
						mx,
						my,
						tx,
						ty,
						shotColor,
						StageFxPlan.TravelSeconds(math.abs(tx - mx), screenW, speed),
						arrive
					)
				then
					arrive()
				end
			end)
		end
	elseif style == "Heavy" then
		local duration = ft(StageFxPlan.HeavySeconds)
		local power = distance * 0.3
		source.Attack = { T0 = animClock, Dir = 1, Power = power, Style = "Heavy", Dur = duration }
		if backlog then
			impactAfter(0, target, isCrit, element, "Slash", fast)
		else
			local landX = source.Pose.X * screenW + power * screenW
			local landY = source.Pose.Foot * screenH
			local width = unitSize(source) * (if source.IsBoss then 1.5 else 1.1)
			local isBoss = source.IsBoss
			StageFx.Schedule(duration * StageFxPlan.HeavyLandFraction, function()
				if vfx then
					StageFx.Shockwave(landX, landY, width, effectColor(element), ft(0.4))
				end
				CameraController.Shake(if isBoss then 0.3 else 0.18)
				if units[target.Slot] == target then
					playImpact(target, isCrit, element, "Slash", fast)
				end
			end)
		end
	else
		source.Attack = { T0 = animClock, Dir = 1, Power = 0, Style = "Support", Dur = ft(StageFxPlan.SupportSeconds) }
		if vfx and profile.SecondaryVfx then
			local mx, my = muzzleOf(source)
			StageFx.PulseBeam(mx, my, tx, ty, effectColor(element), ft(0.2))
		end
		impactAfter(if vfx then ft(0.08) else 0, target, isCrit, element, "Burst", fast)
	end
end

local function handleHeal(source: Unit?, target: Unit?, amount: number)
	if target == nil then
		return
	end
	local x, y = numberAnchor(target)
	spawnNumber("+" .. formatDamage(amount), x, y, COLOR_HEAL, 1.0, false, 0.9)
	AudioController.PlaySfx("Heal")
	if source ~= nil and not source.Dead then
		source.Attack = { T0 = animClock, Dir = 1, Power = 0, Style = "Support", Dur = ft(StageFxPlan.SupportSeconds) }
	end
	if skipEffects() then
		return
	end
	local profile = StageFx.GetProfile(battleSpeed())
	local cx, cy = unitCenter(target)
	local footX, footY = groundOf(target)
	local size = unitSize(target)
	spawnBurst(cx, cy, COLOR_HEAL, screenH * 0.22, 0.4)
	StageFx.LightPillar(footX, footY, size * 0.34, size * 0.95, COLOR_HEAL, ft(0.7))
	if profile.SecondaryVfx then
		StageFx.Sparks(footX, footY - size * 0.15, COLOR_HEAL, 3, size * 0.7, rng)
		if source ~= nil and source ~= target then
			local mx, my = muzzleOf(source)
			StageFx.PulseBeam(mx, my, cx, cy, COLOR_HEAL, ft(0.22))
		end
	end
end

-- Coreografia de uma Ultimate (solo ou combinada). `palette` tem 1 entrada (solo) ou 2 (duo: cores alternadas).
local function ultimateFx(
	style: string,
	source: Unit,
	targets: { Unit },
	palette: { Palette },
	profile: StageFxPlan.Profile,
	duo: boolean
)
	local plan = StageFxPlan.UltimatePlan(style)
	local first = palette[1]
	local second = palette[2] or first
	local function pick(index: number): Palette
		return if index % 2 == 1 then first else second
	end

	if profile.Dim then
		StageFx.Dim(ft(0.9), 0.5)
	end
	if profile.Speedlines > 0 then
		StageFx.Speedlines(first.Color, profile.Speedlines, ft(0.5), rng)
	end

	-- Centro do grupo de alvos (ou do conjurador, sem alvos).
	local anchors: { Unit } = if #targets > 0 then targets else { source }
	local sumX, sumBody, sumFoot, minX, maxX = 0.0, 0.0, 0.0, math.huge, -math.huge
	for _, unit in anchors do
		local cx, cy = unitCenter(unit)
		sumX += cx
		sumBody += cy
		sumFoot += unit.Pose.Foot * screenH
		minX = math.min(minX, cx)
		maxX = math.max(maxX, cx)
	end
	local count = #anchors
	local gx, gBody, gFoot = sumX / count, sumBody / count, sumFoot / count
	local limit = math.min(#targets, profile.MaxTargetsWithVfx)

	-- Cortes (MultiSlash e braços do X).
	if plan.Slashes > 0 then
		local perTarget = math.min(plan.Slashes, profile.SlashesPerTarget)
		for index = 1, limit do
			local unit = targets[index]
			local ux, uy = unitCenter(unit)
			for k = 1, perTarget do
				local entry = pick(index + k)
				local odd = k % 2 == 1
				local angle = if odd then -38 else 38
				StageFx.Schedule(ft(0.04 + 0.07 * (k - 1) + 0.03 * (index - 1)), function()
					StageFx.Image({
						Key = "anime_slash",
						X = ux,
						Y = uy,
						Anchor = Vector2.new(0.5, 0.5),
						Size0 = screenH * 0.3,
						Size1 = screenH * 0.6,
						Rotation0 = angle,
						Rotation1 = angle,
						Mirror = unit.IsAlly == odd,
						Tint = vfxTint("anime_slash", entry),
						Seconds = ft(0.34),
						MotionSeconds = ft(0.14),
						FadeStart = 0.5,
					})
				end)
			end
			-- Duo: o segundo efeito do parceiro entra como acento sobre o alvo.
			if duo and second.Vfx ~= "anime_slash" then
				local size = screenH * 0.55
				StageFx.Schedule(ft(0.12 + 0.03 * (index - 1)), function()
					local ax, ay, grounded = StageFxPlan.VfxAnchor(second.Vfx)
					StageFx.Image({
						Key = second.Vfx,
						X = ux,
						Y = if grounded then unit.Pose.Foot * screenH else uy,
						Anchor = Vector2.new(ax, ay),
						Size0 = size * 0.8,
						Size1 = size,
						Rotation0 = 0,
						Rotation1 = 0,
						Mirror = false,
						Tint = vfxTint(second.Vfx, second),
						Seconds = ft(0.5),
						MotionSeconds = ft(0.2),
					})
				end)
			end
		end
	end

	-- Colunas: chuva (caem de cima) ou pilares (sobem dos pés).
	if plan.Column ~= "None" then
		local columnLimit = if style == "Strike" then 1 else limit
		local columns: { { X: number, Foot: number, Body: number } } = {}
		for index = 1, math.max(1, columnLimit) do
			local unit = targets[index]
			if unit ~= nil then
				local ux, uy = unitCenter(unit)
				table.insert(columns, { X = ux, Foot = unit.Pose.Foot * screenH, Body = uy })
			elseif index == 1 then
				table.insert(columns, { X = gx, Foot = gFoot, Body = gBody })
			end
		end
		if style == "ElementRain" then
			for _ = 1, profile.RainExtraColumns do
				table.insert(columns, {
					X = gx + (rng:NextNumber() - 0.5) * screenW * 0.3,
					Foot = screenH * (WorldLayout.Stage.FootMin + rng:NextNumber() * 0.12),
					Body = gBody,
				})
			end
		end
		local fall = plan.Column == "Fall"
		for index, column in columns do
			local entry = pick(index)
			local size = screenH * (if style == "Strike" then 0.8 else 0.6)
			local ax, ay, grounded = StageFxPlan.VfxAnchor(entry.Vfx)
			local baseY = if grounded then column.Foot else column.Body
			local rise = ft(0.16)
			StageFx.Schedule(ft(0.05 + 0.06 * (index - 1)), function()
				StageFx.Image({
					Key = entry.Vfx,
					X = column.X,
					Y = if fall then baseY - screenH * 0.55 else baseY,
					ToY = baseY,
					Anchor = Vector2.new(ax, ay),
					Size0 = if fall then size else size * 0.3,
					Size1 = size,
					Rotation0 = 0,
					Rotation1 = 0,
					Mirror = false,
					Tint = vfxTint(entry.Vfx, entry),
					Seconds = ft(0.65),
					MotionSeconds = rise,
					FadeStart = 0.55,
					Easing = if fall then Enum.EasingDirection.In else Enum.EasingDirection.Out,
				})
				if plan.Shockwave and profile.SecondaryVfx then
					StageFx.Schedule(if fall then rise else ft(0.05), function()
						StageFx.Shockwave(column.X, column.Foot, size * 0.8, entry.Color, ft(0.45))
						if fall then
							spawnBurst(column.X, column.Body, entry.Color, screenH * 0.3, 0.4)
						end
					end)
				end
			end)
		end
	end

	-- Domo: casco translúcido sobre o grupo + pilares de luz em cada aliado.
	if plan.Dome then
		local width = math.max(screenW * 0.22, maxX - minX + screenW * 0.2)
		StageFx.Dome(gx, gBody, width, screenH * 0.46, first.Color, second.Color, ft(0.9))
		for index = 1, limit do
			local unit = targets[index]
			local footX, footY = groundOf(unit)
			local size = unitSize(unit)
			StageFx.Schedule(ft(0.08 * index), function()
				StageFx.LightPillar(
					footX,
					footY,
					size * 0.34,
					size * 0.95,
					COLOR_HEAL:Lerp(pick(index).Color, 0.3),
					ft(0.8)
				)
				if profile.SecondaryVfx then
					StageFx.Sparks(footX, footY - size * 0.15, COLOR_HEAL, 3, size * 0.7, rng)
				end
			end)
		end
	end

	-- XBurst: esfera escura com X no centro + dois cortes gigantes cruzados + onda de choque.
	if plan.CenterBurst then
		local size = screenH * 0.9
		StageFx.Image({
			Key = "eclipse_burst",
			X = gx,
			Y = gBody,
			Anchor = Vector2.new(0.5, 0.5),
			Size0 = size * 0.2,
			Size1 = size,
			Rotation0 = 0,
			Rotation1 = 20,
			Mirror = false,
			Tint = vfxTint("eclipse_burst", first),
			Seconds = ft(0.6),
			MotionSeconds = ft(0.3),
			FadeStart = 0.5,
		})
	end
	if plan.Cross then
		for index = 1, 2 do
			local entry = pick(index)
			StageFx.Schedule(ft(0.1 + 0.05 * (index - 1)), function()
				StageFx.Image({
					Key = "anime_slash",
					X = gx,
					Y = gBody,
					Anchor = Vector2.new(0.5, 0.5),
					Size0 = screenH * 0.5,
					Size1 = screenH * 1.0,
					Rotation0 = if index == 1 then -45 else 45,
					Rotation1 = if index == 1 then -45 else 45,
					Mirror = index == 2,
					Tint = vfxTint("anime_slash", entry),
					Seconds = ft(0.4),
					MotionSeconds = ft(0.16),
					FadeStart = 0.5,
				})
			end)
		end
	end
	if plan.CenterBurst and profile.SecondaryVfx then
		StageFx.Schedule(ft(0.12), function()
			StageFx.Shockwave(gx, gFoot, screenH * 1.1, second.Color, ft(0.5))
		end)
	end

	-- Hitstop e tremor no clímax da coreografia.
	StageFx.Schedule(ft(0.12), function()
		if plan.Hitstop > 0 and profile.Tier ~= "Minimal" then
			hitstopUntil = math.max(hitstopUntil, os.clock() + plan.Hitstop)
		end
		CameraController.Shake(plan.Shake)
	end)
end

local function handleUltimate(source: Unit?, skillId: string, targets: { number })
	if source == nil then
		return
	end
	local wasCharging = source.ChargeT0 ~= nil
	local color = effectColor(source.Element)
	if wasCharging then
		stopCharging(source)
		color = COLOR_RED
	end
	local backlog = (#queue - queueHead) > BACKLOG_LIMIT
	local profile = StageFx.GetProfile(battleSpeed())
	local style = ultimateStyleOf(skillId, source.IsBoss)
	local plan = StageFxPlan.UltimatePlan(style)
	local victims = targetUnits(targets, if backlog and not wasCharging then 1 else profile.MaxTargetsWithVfx)

	if plan.Dash and #victims > 0 and not backlog then
		local sumX = 0.0
		for _, unit in victims do
			sumX += unit.Pose.X
		end
		local power = (sumX / #victims - source.Pose.X) * 0.6
		source.Attack = { T0 = animClock, Dir = 1, Power = power, Style = "Dash", Dur = ft(0.6) }
	else
		source.Ult = { T0 = animClock, Dir = 1, Power = 0 }
	end
	startFlash(source, 0.4, 0.5)
	AudioController.PlaySfx("Ultimate")

	-- Impacto essencial em cada alvo (sempre, mesmo a 3x).
	for _, target in victims do
		local cx, cy = unitCenter(target)
		spawnBurst(cx, cy, color, screenH * (if wasCharging then 0.5 else 0.38), 0.5)
	end
	if #victims == 0 then
		local cx, cy = unitCenter(source)
		spawnBurst(cx, cy, color, screenH * 0.36, 0.5)
	end
	-- Cut-in cinematográfico só para Ultimates dos heróis (não bloqueia nada; curto a 3x, descartado com fila grande).
	if source.IsAlly and not source.IsPet and not backlog then
		startCutIn(source, skillId, profile.CutInSeconds)
	end
	if not backlog or wasCharging then
		local palette = { makePalette(source.Element, if wasCharging then color else nil) }
		ultimateFx(style, source, victims, palette, profile, false)
	end
	if wasCharging then
		CameraController.Shake(0.9)
		hitstopUntil = math.max(hitstopUntil, os.clock() + 0.08)
	end
end

-- Ultimate Combinada: UM evento para os dois parceiros (o servidor não emite `Ultimate` para eles).
local function handleDuoUltimate(source: Unit?, partner: Unit?, duoId: string, targets: { number })
	if source == nil then
		return
	end
	local def = DuoCatalog.Get(duoId)
	local backlog = (#queue - queueHead) > BACKLOG_LIMIT
	local profile = StageFx.GetProfile(battleSpeed())
	local style = StageFxPlan.ResolveUltimateStyle(if def ~= nil then def.Style else nil, true)
	local plan = StageFxPlan.UltimatePlan(style)
	local victims = targetUnits(targets, profile.MaxTargetsWithVfx)
	local heroes: { Unit } = { source }
	if partner ~= nil and partner ~= source then
		table.insert(heroes, partner)
	end

	local groupUnits: { Unit } = if #victims > 0 then victims else heroes
	local groupX = 0.0
	for _, unit in groupUnits do
		groupX += unit.Pose.X
	end
	groupX /= math.max(1, #groupUnits)
	for _, hero in heroes do
		if not hero.Dead then
			if plan.Dash and #victims > 0 and not backlog then
				hero.Attack = {
					T0 = animClock,
					Dir = 1,
					Power = (groupX - hero.Pose.X) * 0.55,
					Style = "Dash",
					Dur = ft(StageFxPlan.DashSeconds),
				}
			else
				hero.Ult = { T0 = animClock, Dir = 1, Power = 0 }
			end
			startFlash(hero, 0.5, 0.55)
		end
	end
	AudioController.PlaySfx("Ultimate")

	local cutInShown = false
	if not backlog then
		local title = if def ~= nil then def.Name else "ULTIMATE COMBINADA"
		startDuoCutIn(source, partner, title, profile)
		cutInShown = true
	end
	local keyA, keyB = StageFxPlan.DuoVfxKeys(
		if def ~= nil then def.VfxKeys else {},
		source.Element,
		if partner ~= nil then partner.Element else source.Element
	)
	local colorA = effectColor(source.Element)
	local colorB = if partner ~= nil then effectColor(partner.Element) else colorA
	local palette: { Palette } = {
		{ Color = colorA, Element = source.Element, Vfx = keyA },
		{ Color = colorB, Element = if partner ~= nil then partner.Element else source.Element, Vfx = keyB },
	}
	local delay = if cutInShown then profile.DuoEffectDelay else 0
	StageFx.Schedule(delay, function()
		for index, target in victims do
			local cx, cy = unitCenter(target)
			spawnBurst(cx, cy, if index % 2 == 1 then colorA else colorB, screenH * 0.42, 0.55)
		end
		if not backlog then
			ultimateFx(style, source, victims, palette, profile, true)
		end
		hitstopUntil = math.max(hitstopUntil, os.clock() + (if profile.Tier == "Minimal" then 0.06 else 0.1))
		CameraController.Shake(0.7)
	end)
end

local function handleTelegraph(source: Unit?, startedAt: number, windowTicks: number, view: BattleView)
	if source == nil then
		return
	end
	if source.ChargeT0 ~= nil then
		stopCharging(source)
	end
	source.ChargeT0 = startedAt
	source.ChargeDuration = math.max(0.2, windowTicks * view.TickSeconds)
	source.TimerBack.Visible = true
	source.TimerFill.Size = UDim2.fromScale(1, 1)
	source.ExclaimHolder.Visible = true
	source.Exclaim = SpriteRenderer.CreateIcon(source.ExclaimHolder, "Exclaim")
	AudioController.PlaySfx("Telegraph")
	CameraController.Shake(0.15)
end

local function handleInterrupted(source: Unit?)
	if source == nil then
		return
	end
	stopCharging(source)
	source.Stagger = { T0 = animClock, Dir = 1, Power = 1 }
	startFlash(source, 0.3, 0.6)
	hitstopUntil = math.max(hitstopUntil, os.clock() + HITSTOP_INTERRUPT)
	local cx, cy = unitCenter(source)
	spawnBurst(cx, cy, COLOR_TEAL, screenH * 0.6, 0.55)
	spawnBurst(cx, cy, COLOR_GOLD, screenH * 0.4, 0.4)
	triggerBreak()
	AudioController.PlaySfx("Interrupt")
	CameraController.Shake(0.5)
end

local function handleDeath(unit: Unit?)
	if unit == nil or unit.Dead then
		return
	end
	unit.Dead = true
	unit.DeadAt = animClock
	unit.Attack = nil
	unit.Ult = nil
	unit.Cheer = nil
	if unit.ChargeT0 ~= nil then
		stopCharging(unit)
	end
	refreshStatuses(unit, nil)
	startFlash(unit, 0.08, 0.7)
	AudioController.PlaySfx("Death")
	if unit.IsBoss then
		CameraController.Shake(0.7)
		local cx, cy = unitCenter(unit)
		spawnBurst(cx, cy, COLOR_GOLD, screenH * 0.7, 0.7)
	elseif unit.IsAlly then
		CameraController.Shake(0.15)
	end
end

local function handleBattleEnd(victory: boolean)
	for _, unit in units do
		if unit.ChargeT0 ~= nil then
			stopCharging(unit)
		end
		if victory and unit.IsAlly and not unit.Dead then
			unit.Cheer = animClock
		end
	end
	AudioController.PlaySfx(if victory then "Victory" else "Defeat")
	-- O resultado (vitória/derrota) é mostrado pelo card do HUD; o palco só comemora e toca o som.
end

local function processEvent(pending: Pending)
	local view = pending.View
	if view ~= currentView then
		return
	end
	local event = pending.Event
	if event.Kind == "WaveStart" then
		for slot in units do
			if slot >= FIRST_ENEMY_SLOT then
				releaseUnit(slot)
			end
		end
		local list: { Snapshot } = {}
		local hasBoss = false
		for _, snapshot in event.Enemies do
			table.insert(list, snapshot)
			hasBoss = hasBoss or snapshot.IsBoss
		end
		table.sort(list, function(a, b)
			return a.Slot < b.Slot
		end)
		placeEnemies(list, true)
		showBanner(
			if hasBoss then "CHEFE!" else string.format("ONDA %d/%d", event.Wave, event.TotalWaves),
			if hasBoss then COLOR_HP_ENEMY else COLOR_GOLD,
			1.4
		)
	elseif event.Kind == "Attack" then
		handleAttack(units[event.Source], units[event.Target], event.Damage, event.IsCrit, event.Effectiveness)
	elseif event.Kind == "Heal" then
		handleHeal(units[event.Source], units[event.Target], event.Amount)
	elseif event.Kind == "Ultimate" then
		handleUltimate(units[event.Source], event.SkillId, event.Targets)
	elseif event.Kind == "DuoUltimate" then
		handleDuoUltimate(units[event.Source], units[event.Partner], event.DuoId, event.Targets)
	elseif event.Kind == "StatusApplied" or event.Kind == "StatusExpired" then
		local unit = units[event.Target]
		if unit ~= nil then
			refreshStatuses(unit, view.Combatants[event.Target])
		end
	elseif event.Kind == "StatusTick" then
		local unit = units[event.Target]
		if unit ~= nil and not skipEffects() then
			local color = STATUS_COLORS[event.Effect] or COLOR_DIM
			local prefix = if event.Effect == "Regen" then "+" else ""
			local x, y = numberAnchor(unit)
			spawnNumber(prefix .. formatDamage(event.Amount), x, y, color, 0.75, false, 0.7)
		end
	elseif event.Kind == "Telegraph" then
		handleTelegraph(units[event.Source], pending.At, event.WindowTicks, view)
	elseif event.Kind == "Interrupted" then
		handleInterrupted(units[event.Source])
	elseif event.Kind == "Death" then
		handleDeath(units[event.Slot])
	elseif event.Kind == "BattleEnd" then
		handleBattleEnd(event.Victory)
	end
end

local function enqueue(view: BattleView, event: Types.CombatEvent)
	local now = os.clock()
	if now - batchStart > BATCH_GAP then
		batchStart = now
		batchCount = 0
	end
	local due = math.max(now + math.min(batchCount * SPREAD_STEP, SPREAD_MAX), lastDue)
	batchCount += 1
	lastDue = due
	table.insert(queue, { Due = due, At = now, View = view, Event = event })
end

-- =====================================================================
-- Laço de renderização (uma única função, sempre ligada: o palco é sempre vivo)
-- =====================================================================

local function onRenderStep(dt: number)
	local screen = gui
	if screen == nil then
		return
	end
	local size = screen.AbsoluteSize
	if size.X > 0 and size.Y > 0 then
		screenW, screenH = size.X, size.Y
		StageFx.SetScreen(screenW, screenH)
	end
	stageClock += dt
	local real = os.clock()
	if real >= hitstopUntil then
		animClock += dt
	end
	while queueHead <= #queue and queue[queueHead].Due <= real do
		local pending = queue[queueHead]
		queueHead += 1
		processEvent(pending)
	end
	if queueHead > #queue then
		table.clear(queue)
		queueHead = 1
	end

	-- Tremor do palco (o CameraController só guarda o trauma).
	local shakeX, shakeY = CameraController.GetShakeOffset()
	local minSide = math.min(screenW, screenH)
	local stageWorld = world
	if stageWorld ~= nil then
		setPos(stageWorld, shakeX * minSide, shakeY * minSide)
	end

	updateBackdrop(stageClock)
	updateEmbers(dt, stageClock)
	for _, unit in units do
		updateUnit(unit, animClock, real, dt)
	end
	local aura = telegraphAura
	if aura ~= nil then
		local anyCharging = false
		for _, unit in units do
			if unit.ChargeT0 ~= nil then
				anyCharging = true
			end
		end
		if not anyCharging then
			aura.BackgroundTransparency = 1
		end
	end
	updateEffects(real)
	updateCutIn(real)
	updateBanner(real)
	updateBreak(real)
end

-- =====================================================================
-- Formação ociosa (sem batalha) e boneco de treino
-- =====================================================================

local function idleSnapshot(slot: number, defId: string, element: string, awakened: boolean, shiny: boolean): Snapshot
	return {
		Slot = slot,
		DefId = defId,
		Element = element :: Types.Element,
		Rarity = "Common",
		Role = "DPS",
		IsBoss = false,
		IsAwakened = awakened,
		IsShiny = shiny,
		Level = 1,
		Hp = 1,
		MaxHp = 1,
		Energy = 0,
		MaxEnergy = 1,
	}
end

local function clearUnits()
	StageFx.Reset()
	local rage = rageAura
	if rage ~= nil then
		rage.BackgroundTransparency = 1
	end
	for slot in units do
		releaseUnit(slot)
	end
	table.clear(queue)
	queueHead = 1
	table.clear(activeNumbers)
	for _, label in numbersPool do
		label.Visible = false
	end
	table.clear(activeSlashes)
	for _, label in slashPool do
		label.Visible = false
	end
	table.clear(activeBursts)
	for _, frame in burstPool do
		frame.Visible = false
	end
	destroyCutIn()
	if telegraphAura ~= nil then
		telegraphAura.BackgroundTransparency = 1
	end
	hitstopUntil = 0
	lastDue = 0
	batchCount = 0
end

local function buildIdle()
	idleDirty = false
	if mode ~= "Idle" or not StateController.IsReady() then
		return
	end
	clearUnits()
	local profile = StateController.GetProfile()
	local team = profile.Team
	for index = 1, GameConstants.Team.HeroSlots do
		local uid = team.HeroUids[index]
		local hero = if uid ~= nil and uid ~= "" then profile.Inventory.Heroes[uid] else nil
		if hero ~= nil then
			local def = HeroCatalog.ById[hero.HeroId]
			if def ~= nil then
				createUnit(
					idleSnapshot(index, hero.HeroId, def.Element, hero.Awakened, false),
					WorldLayout.StageAllyPose(index),
					nil,
					true
				)
			end
		end
	end
	local pet = if team.PetUid ~= "" then profile.Inventory.Pets[team.PetUid] else nil
	if pet ~= nil then
		local def = PetCatalog.ById[pet.PetId]
		if def ~= nil then
			createUnit(
				idleSnapshot(PET_SLOT, pet.PetId, def.Element, false, pet.IsShiny),
				WorldLayout.StageAllyPose(PET_SLOT),
				nil,
				true
			)
		end
	end
	if StateController.GetSession().PrivateServer.TrainingDummyEnabled then
		local dummy = idleSnapshot(FIRST_ENEMY_SLOT, "training_dummy", "Dark", false, false)
		createUnit(dummy, WorldLayout.StageDummyPose(), nil, true)
	end
end

local function scheduleIdle()
	if idleDirty then
		return
	end
	idleDirty = true
	task.defer(buildIdle)
end

-- =====================================================================
-- Ciclo da batalha
-- =====================================================================

local function onBattleStarted(view: BattleView)
	mode = "Battle"
	rageActive = false
	clearUnits()
	currentView = view
	animClock = 0
	placeAllies(snapshotsInOrder(view, false), true)
	placeEnemies(snapshotsInOrder(view, true), true)
	for slot, unit in units do
		refreshStatuses(unit, view.Combatants[slot])
	end
	if view.Wave <= 1 then
		showBanner(string.format("ONDA 1/%d", view.TotalWaves), COLOR_GOLD, 1.4)
	end
end

local function onCombatEvent(view: BattleView, event: Types.CombatEvent)
	if mode ~= "Battle" or view ~= currentView then
		return
	end
	enqueue(view, event)
end

local function onRaidProgress(progress: Types.RaidProgressView?)
	if progress == nil then
		rageActive = false
		return
	end
	if progress.Phase >= 2 then
		if not rageActive then
			rageActive = true
			if mode == "Battle" then
				showBanner("FASE 2: FÚRIA DO CHEFE!", COLOR_RED, 2.6)
				CameraController.Shake(0.45)
			end
		end
	else
		rageActive = false
	end
end

local function onBattleClosed()
	rageActive = false
	mode = "Idle"
	currentView = nil
	clearUnits()
	scheduleIdle()
end

local BattleStageController: ClientTypes.Controller = {
	Init = function() end,

	Start = function()
		if started then
			return
		end
		started = true
		buildStage()
		stageTrove:Add(StateController.BattleStarted:Connect(onBattleStarted))
		stageTrove:Add(StateController.CombatEvent:Connect(onCombatEvent))
		stageTrove:Add(StateController.BattleClosed:Connect(onBattleClosed))
		stageTrove:Add(StateController.RaidProgressChanged:Connect(onRaidProgress))
		stageTrove:Add(StateController.SessionChanged:Connect(function()
			if mode == "Idle" then
				scheduleIdle()
			end
		end))
		stageTrove:Add(StateController.SectionChanged:Connect(function(section)
			if mode == "Idle" and (section == "Team" or section == "Inventory") then
				scheduleIdle()
			end
		end))
		RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Last.Value, onRenderStep)
		stageTrove:Add(function()
			RunService:UnbindFromRenderStep(BIND_NAME)
		end)
		StateController.WaitUntilReady()
		local view = StateController.GetBattle()
		if view ~= nil then
			onBattleStarted(view)
		else
			scheduleIdle()
		end
	end,
}

return BattleStageController
