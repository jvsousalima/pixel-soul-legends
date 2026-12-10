--!strict
--[[
	BattleStageController.luau — A batalha na arena 2.5D: sprites, animação procedural e "juice" (Agente 4).

	Só apresenta: lê o BattleView e os CombatEvents do StateController (que já aplicou o evento ao estado) e
	desenha. Nenhuma regra de jogo mora aqui.

	- Sprites em BillboardGui (tamanho em studs) sobre os slots; barra de HP, ícones de status (máx. 4), sombra no chão.
	  Os "cascos" (Part + BillboardGui) são reaproveitados entre ondas e batalhas; o sprite é recriado por unidade.
	- Animação procedural (bounce, avanço, hit flash, knockback, hitstop, ultimate, morte, entrada, vitória).
	- Números de dano em pool (teto 30) numa ScreenGui, projetados do mundo para a tela.
	- TELEGRAPH do chefe: carga (pulso/tremor), aura no chão crescendo, "!" enorme e barra encolhendo pela duração real;
	  Interrompido = congelamento, estilhaços e "INTERROMPIDO!"; sem interromper = impacto forte + shake.
	- Os eventos de um pacote são espalhados em ~150 ms; a barra de HP sempre lê o estado real (nunca fica atrás).
	  A 3x (ou com fila grande) descartam-se efeitos; nunca eventos de morte, onda ou fim.
	- Tudo num Trove por batalha; UMA função presa ao RenderStep enquanto houver batalha, nenhuma no lobby.
	- Boneco de treino do VIP Server: modelo local no lobby, visível só com Session.PrivateServer.TrainingDummyEnabled.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local ClientTypes = require("../ClientTypes")
local StateController = require("./StateController")
local SpriteRenderer = require("./SpriteRenderer")
local CameraController = require("./CameraController")
local AudioController = require("./AudioController")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local WorldLayout = require("@game/ReplicatedStorage/Shared/Modules/WorldLayout")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local EnemyCatalog = require("@game/ReplicatedStorage/Shared/Constants/EnemyCatalog")
local Types = require("@game/ReplicatedStorage/Shared/Types")

type Snapshot = Types.CombatantSnapshot
type SpriteHandle = ClientTypes.SpriteHandle
type BattleView = ClientTypes.BattleView

-- =====================================================================
-- Constantes
-- =====================================================================

local BIND_NAME = "PSLBattleStage"
local PET_SLOT = GameConstants.Team.PetSlotIndex
local FIRST_ENEMY_SLOT = GameConstants.Team.FirstEnemySlot
local MAX_NUMBERS = 30
local MAX_FX_PARTS = 28
local SPREAD_STEP = 0.025
local SPREAD_MAX = 0.15
local BATCH_GAP = 0.05
local BACKLOG_LIMIT = 40
local HITSTOP_CRIT = 0.06
local HITSTOP_INTERRUPT = 0.22
local MAX_STATUS_ICONS = 4

local COLOR_WHITE = Color3.new(1, 1, 1)
local COLOR_INK = Color3.fromHex("#14121D")
local COLOR_DAMAGE_ALLY = Color3.fromHex("#FFB4A6")
local COLOR_CRIT = Color3.fromHex("#FFD34A")
local COLOR_HEAL = Color3.fromHex("#6FE08A")
local COLOR_DIM = Color3.fromHex("#9AA3B2")
local COLOR_ADVANTAGE = Color3.fromHex("#FFC857")
local COLOR_TEAL_LIGHT = Color3.fromHex("#7DE8DC")
local COLOR_GOLD = Color3.fromHex("#F2A51A")
local COLOR_EMBER = Color3.fromHex("#E0463C")
local COLOR_HP_ALLY = Color3.fromHex("#4DD6A0")
local COLOR_HP_ENEMY = Color3.fromHex("#E0463C")
local COLOR_HP_BACK = Color3.fromHex("#14121D")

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

-- Prioridade dos ícones: efeitos que travam o alvo primeiro.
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

type Anim = { T0: number, Dir: number, Power: number }

type Shell = {
	Anchor: Part,
	Shadow: Part,
	Gui: BillboardGui,
	Holder: Frame,
	HpBack: Frame,
	HpFill: Frame,
	IconRow: Frame,
	NameLabel: TextLabel,
	TimerBack: Frame,
	TimerFill: Frame,
	ExclaimHolder: Frame,
}

type Charging = { T0: number, Duration: number }

type Unit = {
	Slot: number,
	DefId: string,
	Source: Snapshot,
	Element: string,
	IsAlly: boolean,
	IsBoss: boolean,
	IsPet: boolean,
	Width: number,
	GuiWidth: number,
	GuiHeight: number,
	Home: Vector3,
	Shell: Shell,
	Sprite: SpriteHandle,
	Exclaim: SpriteHandle?,
	Icons: { [string]: SpriteHandle },
	IconOrder: { string },
	Phase: number,
	DisplayHp: number,
	Dead: boolean,
	DeadAt: number,
	Attack: Anim?,
	Hit: Anim?,
	Ult: Anim?,
	Enter: Anim?,
	Stagger: Anim?,
	FlashColor: Color3,
	FlashT0: number,
	FlashDuration: number,
	FlashPeak: number,
	NumCount: number,
	Cheer: number?,
	Charging: Charging?,
}

type Pending = { Due: number, At: number, View: BattleView, Event: Types.CombatEvent }

type Effect = {
	Part: Part,
	Kind: string,
	T0: number,
	Duration: number,
	From: Vector3,
	To: Vector3,
	Size: number,
	Velocity: Vector3,
}

type NumberLabel = {
	Label: TextLabel,
	T0: number,
	Duration: number,
	World: Vector3,
	Rise: number,
	Drift: number,
	BaseScale: number,
	Pop: boolean,
}

-- =====================================================================
-- Estado do módulo
-- =====================================================================

local rng = Random.new()
local battleTrove = Trove.new()
local lobbyTrove = Trove.new()
local active = false
local currentView: BattleView? = nil
local origin = Vector3.zero
local localFolder: Folder? = nil
local fxGui: ScreenGui? = nil

local units: { [number]: Unit } = {}
local shells: { [number]: Shell } = {}
local queue: { Pending } = {}
local queueHead = 1
local batchStart = 0
local batchCount = 0
local lastDue = 0

local animClock = 0
local hitstopUntil = 0
local effects: { Effect } = {}
local fxParts: { Part } = {}
local fxCursor = 1
local numbersPool: { TextLabel } = {}
local activeNumbers: { NumberLabel } = {}
local auraPart: Part? = nil
local dummyHolder: Instance? = nil

local function effectColor(element: string): Color3
	return EFFECT_COLORS[element] or COLOR_WHITE
end

local function battleSpeed(): number
	if not StateController.IsReady() then
		return 1
	end
	return StateController.GetProfile().Settings.BattleSpeed
end

local function easeOutCubic(t: number): number
	local inverse = 1 - t
	return 1 - inverse * inverse * inverse
end

-- =====================================================================
-- Mundo local (Parts e GUI só deste cliente)
-- =====================================================================

local function ensureFolder(): Folder
	if localFolder ~= nil and localFolder.Parent ~= nil then
		return localFolder
	end
	local old = Workspace:FindFirstChild(WorldLayout.LocalFolderName)
	if old ~= nil then
		old:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = WorldLayout.LocalFolderName
	folder.Parent = Workspace
	localFolder = folder
	return folder
end

local function ensureFxGui(): ScreenGui
	if fxGui ~= nil and fxGui.Parent ~= nil then
		return fxGui
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "PSLBattleFx"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 3
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	fxGui = gui
	return gui
end

local function makeLocalPart(name: string, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.CastShadow = false
	part.Size = Vector3.new(0.4, 0.4, 0.4)
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

local function makeFrame(parent: Instance, name: string, color: Color3): Frame
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.BackgroundColor3 = color
	frame.BorderSizePixel = 0
	frame.Parent = parent
	return frame
end

local function getShell(slot: number): Shell
	local existing = shells[slot]
	if existing ~= nil and existing.Anchor.Parent ~= nil then
		return existing
	end
	local folder = ensureFolder()
	local anchor = makeLocalPart(`Anchor{slot}`, folder)
	anchor.Transparency = 1

	local shadow = makeLocalPart(`Shadow{slot}`, folder)
	shadow.Shape = Enum.PartType.Cylinder
	shadow.Color = COLOR_INK
	shadow.Material = Enum.Material.SmoothPlastic
	shadow.Transparency = 0.55

	local gui = Instance.new("BillboardGui")
	gui.Name = "Gui"
	gui.Adornee = anchor
	gui.LightInfluence = 0
	gui.AlwaysOnTop = false
	gui.MaxDistance = 300
	gui.ResetOnSpawn = false
	gui.Active = false
	gui.ClipsDescendants = false
	gui.Size = UDim2.fromScale(4, 5)
	gui.Parent = anchor

	local holder = Instance.new("Frame")
	holder.Name = "Holder"
	holder.BackgroundTransparency = 1
	holder.AnchorPoint = Vector2.new(0.5, 1)
	holder.Parent = gui

	local hpBack = makeFrame(gui, "HpBack", COLOR_HP_BACK)
	hpBack.AnchorPoint = Vector2.new(0.5, 1)
	local hpFill = makeFrame(hpBack, "HpFill", COLOR_HP_ALLY)
	hpFill.Size = UDim2.fromScale(1, 1)
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0.025, 0)
	pad.PaddingRight = UDim.new(0.025, 0)
	pad.PaddingTop = UDim.new(0.2, 0)
	pad.PaddingBottom = UDim.new(0.2, 0)
	pad.Parent = hpBack

	local iconRow = Instance.new("Frame")
	iconRow.Name = "IconRow"
	iconRow.BackgroundTransparency = 1
	iconRow.AnchorPoint = Vector2.new(0.5, 1)
	iconRow.Parent = gui

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "Name"
	nameLabel.BackgroundTransparency = 1
	nameLabel.AnchorPoint = Vector2.new(0.5, 1)
	nameLabel.Font = Enum.Font.GothamBlack
	nameLabel.TextScaled = true
	nameLabel.TextColor3 = COLOR_WHITE
	nameLabel.TextStrokeColor3 = COLOR_INK
	nameLabel.TextStrokeTransparency = 0
	nameLabel.Visible = false
	nameLabel.Parent = gui

	local timerBack = makeFrame(gui, "TimerBack", COLOR_HP_BACK)
	timerBack.AnchorPoint = Vector2.new(0.5, 1)
	timerBack.Visible = false
	timerBack.ZIndex = 5
	local timerStroke = Instance.new("UIStroke")
	timerStroke.Color = COLOR_GOLD
	timerStroke.Thickness = 2
	timerStroke.Parent = timerBack
	local timerFill = makeFrame(timerBack, "TimerFill", COLOR_GOLD)
	timerFill.ZIndex = 6
	timerFill.Size = UDim2.fromScale(1, 1)
	local timerPad = Instance.new("UIPadding")
	timerPad.PaddingLeft = UDim.new(0.02, 0)
	timerPad.PaddingRight = UDim.new(0.02, 0)
	timerPad.PaddingTop = UDim.new(0.2, 0)
	timerPad.PaddingBottom = UDim.new(0.2, 0)
	timerPad.Parent = timerBack

	local exclaimHolder = Instance.new("Frame")
	exclaimHolder.Name = "ExclaimHolder"
	exclaimHolder.BackgroundTransparency = 1
	exclaimHolder.AnchorPoint = Vector2.new(0.5, 1)
	exclaimHolder.Visible = false
	exclaimHolder.ZIndex = 4
	exclaimHolder.Parent = gui

	local shell: Shell = {
		Anchor = anchor,
		Shadow = shadow,
		Gui = gui,
		Holder = holder,
		HpBack = hpBack,
		HpFill = hpFill,
		IconRow = iconRow,
		NameLabel = nameLabel,
		TimerBack = timerBack,
		TimerFill = timerFill,
		ExclaimHolder = exclaimHolder,
	}
	shells[slot] = shell
	return shell
end

-- =====================================================================
-- Efeitos (pool de Parts: raios, explosões, estilhaços)
-- =====================================================================

local function acquireFxPart(): Part
	local folder = ensureFolder()
	if #fxParts < MAX_FX_PARTS then
		local part = makeLocalPart("Fx", folder)
		part.Material = Enum.Material.Neon
		part.Transparency = 1
		table.insert(fxParts, part)
		return part
	end
	local part = fxParts[fxCursor]
	fxCursor = fxCursor % #fxParts + 1
	-- Reaproveita a mais antiga: remove o efeito que ainda a usava.
	for index = #effects, 1, -1 do
		if effects[index].Part == part then
			table.remove(effects, index)
		end
	end
	return part
end

local function addEffect(kind: string, from: Vector3, to: Vector3, color: Color3, duration: number, size: number)
	local part = acquireFxPart()
	part.Color = color
	part.Shape = if kind == "Burst" then Enum.PartType.Ball else Enum.PartType.Block
	part.Transparency = 0.2
	table.insert(effects, {
		Part = part,
		Kind = kind,
		T0 = animClock,
		Duration = duration,
		From = from,
		To = to,
		Size = size,
		Velocity = Vector3.zero,
	})
end

local function addShard(from: Vector3, velocity: Vector3, color: Color3)
	local part = acquireFxPart()
	part.Color = color
	part.Shape = Enum.PartType.Block
	part.Size = Vector3.new(0.35, 0.35, 0.35)
	part.Transparency = 0.1
	table.insert(effects, {
		Part = part,
		Kind = "Shard",
		T0 = animClock,
		Duration = 0.7,
		From = from,
		To = from,
		Size = 0.35,
		Velocity = velocity,
	})
end

local function updateEffects()
	for index = #effects, 1, -1 do
		local effect = effects[index]
		local p = (animClock - effect.T0) / effect.Duration
		if p >= 1 then
			effect.Part.Transparency = 1
			table.remove(effects, index)
		elseif effect.Kind == "Beam" then
			local length = (effect.To - effect.From).Magnitude
			local mid = (effect.From + effect.To) * 0.5
			local width = effect.Size * (1 - p * 0.6)
			effect.Part.Size = Vector3.new(width, width, math.max(0.1, length))
			effect.Part.CFrame = CFrame.lookAt(mid, effect.To)
			effect.Part.Transparency = 0.15 + p * 0.85
		elseif effect.Kind == "Burst" then
			local size = effect.Size * (0.25 + easeOutCubic(p) * 0.75)
			effect.Part.Size = Vector3.new(size, size, size)
			effect.Part.CFrame = CFrame.new(effect.From)
			effect.Part.Transparency = 0.1 + p * 0.9
		elseif effect.Kind == "Shard" then
			local t = p * effect.Duration
			local position = effect.From + effect.Velocity * t + Vector3.new(0, -9 * t * t, 0)
			effect.Part.CFrame = CFrame.new(position) * CFrame.Angles(t * 9, t * 7, 0)
			effect.Part.Transparency = 0.1 + p * p * 0.9
		end
	end
end

-- =====================================================================
-- Números flutuantes (ScreenGui, pool de 30)
-- =====================================================================

local function acquireNumberLabel(): TextLabel?
	local gui = ensureFxGui()
	for _, label in numbersPool do
		if not label.Visible then
			return label
		end
	end
	if #numbersPool >= MAX_NUMBERS then
		return nil
	end
	local label = Instance.new("TextLabel")
	label.Name = "Number"
	label.BackgroundTransparency = 1
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Size = UDim2.fromOffset(240, 60)
	label.Font = Enum.Font.GothamBlack
	label.TextStrokeColor3 = COLOR_INK
	label.TextStrokeTransparency = 0
	label.Visible = false
	label.Parent = gui
	table.insert(numbersPool, label)
	return label
end

-- Ponto de nascimento em leque: faixa própria por alvo (alterna esquerda/centro/direita e alturas), e ao lado
-- do corpo no chefe, longe do nome e da barra.
local function numberAnchor(unit: Unit): Vector3
	unit.NumCount += 1
	local lane = unit.NumCount % 3
	local width = unit.Width
	if unit.IsBoss then
		local side = if unit.NumCount % 2 == 0 then 1 else -1
		return unit.Home + Vector3.new(side * (width * 0.5 + 0.8 + lane * 0.6), width * 0.45 + lane * 0.5, 0.5)
	end
	local spread = math.max(0.9, width * 0.3)
	return unit.Home + Vector3.new((lane - 1) * spread, width * 0.8 + lane * 0.3, 0.5)
end

local function spawnNumber(text: string, world: Vector3, color: Color3, scale: number, pop: boolean, duration: number)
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
		World = world,
		Rise = if pop then 0 else 1,
		Drift = (rng:NextNumber() - 0.5) * 0.5,
		BaseScale = scale,
		Pop = pop,
	})
end

local function updateNumbers()
	local camera = Workspace.CurrentCamera
	if camera == nil then
		return
	end
	local now = os.clock()
	local viewportY = camera.ViewportSize.Y
	for index = #activeNumbers, 1, -1 do
		local item = activeNumbers[index]
		local p = (now - item.T0) / item.Duration
		if p >= 1 then
			item.Label.Visible = false
			table.remove(activeNumbers, index)
		else
			local screen, onScreen = camera:WorldToViewportPoint(item.World)
			if onScreen and screen.Z > 0 then
				local rise = item.Rise * easeOutCubic(math.min(1, p * 1.4)) * viewportY * 0.09
				local scale = item.BaseScale
				if item.Pop then
					scale *= 1 + 0.35 * math.max(0, 1 - p * 6)
				else
					scale *= 1 + 0.4 * math.max(0, 1 - p * 8)
				end
				local size = math.max(14, viewportY * 0.034 * scale)
				item.Label.TextSize = size
				item.Label.Size = UDim2.fromOffset(size * 9, size * 1.6)
				item.Label.Position = UDim2.fromOffset(screen.X + item.Drift * viewportY * 0.05 * p, screen.Y - rise)
				local fade = if p > 0.65 then (p - 0.65) / 0.35 else 0
				item.Label.TextTransparency = fade
				item.Label.TextStrokeTransparency = fade
			else
				item.Label.Visible = false
				table.remove(activeNumbers, index)
			end
		end
	end
end

-- =====================================================================
-- Unidades
-- =====================================================================

local function unitWidthOf(snapshot: Snapshot): number
	if snapshot.Slot == PET_SLOT then
		return WorldLayout.PetWidth
	elseif snapshot.Slot < FIRST_ENEMY_SLOT then
		return WorldLayout.HeroWidth
	end
	return WorldLayout.EnemyWidth(snapshot.IsBoss, snapshot.Role)
end

local function chestPosition(unit: Unit): Vector3
	return unit.Home + Vector3.new(0, unit.Width * 0.5, 0)
end

local function placeFrame(frame: GuiObject, w: number, h: number, yBottom: number, gw: number, gh: number)
	frame.AnchorPoint = Vector2.new(0.5, 1)
	frame.Size = UDim2.fromScale(w / gw, h / gh)
	frame.Position = UDim2.fromScale(0.5, 1 - yBottom / gh)
end

local function layoutIcons(unit: Unit)
	local count = #unit.IconOrder
	local size = 0.8
	local gap = 0.08
	local rowWidth = math.max(0.1, count * size + math.max(0, count - 1) * gap)
	local row = unit.Shell.IconRow
	row.Size = UDim2.fromScale(rowWidth / unit.GuiWidth, size / unit.GuiHeight)
	for index, effect in unit.IconOrder do
		local icon = unit.Icons[effect]
		if icon ~= nil then
			local root = icon.Root
			root.AnchorPoint = Vector2.new(0, 0.5)
			root.Size = UDim2.fromScale(size / rowWidth, 1)
			root.Position = UDim2.fromScale((index - 1) * (size + gap) / rowWidth, 0.5)
		end
	end
end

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
			unit.Icons[effect] = SpriteRenderer.CreateIcon(unit.Shell.IconRow, effect)
		end
	end
	unit.IconOrder = wanted
	layoutIcons(unit)
end

local function releaseUnit(slot: number)
	local unit = units[slot]
	if unit == nil then
		return
	end
	units[slot] = nil
	unit.Sprite:Destroy()
	if unit.Exclaim ~= nil then
		unit.Exclaim:Destroy()
	end
	for _, icon in unit.Icons do
		icon:Destroy()
	end
	unit.Shell.Gui.Enabled = false
	unit.Shell.Shadow.Transparency = 1
end

local function createUnit(snapshot: Snapshot, home: Vector3, enterDelay: number?): Unit
	releaseUnit(snapshot.Slot)
	local shell = getShell(snapshot.Slot)
	local isAlly = snapshot.Slot < FIRST_ENEMY_SLOT
	local isPet = snapshot.Slot == PET_SLOT
	local width = unitWidthOf(snapshot)

	-- Alturas em studs (do chão para cima): sprite, HP, ícones, chefe: timer, nome e "!".
	local guiWidth = width + 1.6
	local hpHeight = 0.24
	local spriteTop = width
	local iconBottom = spriteTop + 0.12 + hpHeight + 0.1
	local guiHeight = iconBottom + 0.8 + 0.2
	if snapshot.IsBoss then
		iconBottom = spriteTop + 0.5
		guiHeight = spriteTop + 6.4
	end

	shell.Anchor.Position = home
	shell.Gui.Size = UDim2.fromScale(guiWidth, guiHeight)
	-- Sobe um pouco e avança em direção à câmera (+z): os pés ficam sempre à frente da sombra e do chão.
	shell.Gui.StudsOffset = Vector3.zero
	shell.Gui.StudsOffsetWorldSpace = Vector3.new(0, guiHeight * 0.5 + 0.14, 0.3 + width * 0.12)
	shell.Gui.Enabled = true
	shell.Holder.Size = UDim2.fromScale(width / guiWidth, width / guiHeight)
	shell.Holder.Position = UDim2.fromScale(0.5, 1)
	shell.Holder.Rotation = 0

	shell.HpBack.Visible = true
	placeFrame(
		shell.HpBack,
		width * (if snapshot.IsBoss then 0.9 else 0.78),
		if snapshot.IsBoss then 0.17 else hpHeight,
		spriteTop + 0.12,
		guiWidth,
		guiHeight
	)
	shell.HpFill.BackgroundColor3 = if isAlly then COLOR_HP_ALLY else COLOR_HP_ENEMY
	shell.HpFill.Size = UDim2.fromScale(1, 1)
	placeFrame(shell.IconRow, 1, 0.8, iconBottom, guiWidth, guiHeight)

	shell.NameLabel.Visible = snapshot.IsBoss
	shell.TimerBack.Visible = false
	shell.ExclaimHolder.Visible = false
	if snapshot.IsBoss then
		local definition = EnemyCatalog.ById[snapshot.DefId]
		shell.NameLabel.Text = if definition ~= nil then definition.Name else "Chefe"
		placeFrame(shell.NameLabel, width * 0.95, 0.85, spriteTop + 1.45, guiWidth, guiHeight)
		placeFrame(shell.TimerBack, 6.4, 0.62, spriteTop + 2.5, guiWidth, guiHeight)
		placeFrame(shell.ExclaimHolder, 3.1, 3.1, spriteTop + 3.25, guiWidth, guiHeight)
	end

	local shadowDiameter = width * (if isPet then 0.55 else 0.85)
	shell.Shadow.Size = Vector3.new(0.05, shadowDiameter, shadowDiameter)
	shell.Shadow.CFrame = CFrame.new(Vector3.new(home.X, origin.Y + 0.04, home.Z - width * 0.12))
		* CFrame.Angles(0, 0, math.pi / 2)
	shell.Shadow.Transparency = 0.55

	local sprite = SpriteRenderer.CreateSprite(shell.Holder, snapshot.DefId, {
		Awakened = snapshot.IsAwakened,
		Shiny = snapshot.IsShiny,
	})
	local unit: Unit = {
		Slot = snapshot.Slot,
		DefId = snapshot.DefId,
		Source = snapshot,
		Element = snapshot.Element,
		IsAlly = isAlly,
		IsBoss = snapshot.IsBoss,
		IsPet = isPet,
		Width = width,
		GuiWidth = guiWidth,
		GuiHeight = guiHeight,
		Home = home,
		Shell = shell,
		Sprite = sprite,
		Exclaim = nil,
		Icons = {},
		IconOrder = {},
		Phase = snapshot.Slot * 0.93,
		DisplayHp = snapshot.Hp,
		Dead = snapshot.Hp <= 0,
		DeadAt = 0,
		Attack = nil,
		Hit = nil,
		Ult = nil,
		Enter = nil,
		Stagger = nil,
		FlashColor = COLOR_WHITE,
		FlashT0 = -10,
		FlashDuration = 0.2,
		FlashPeak = 0.7,
		NumCount = 0,
		Cheer = nil,
		Charging = nil,
	}
	if enterDelay ~= nil then
		unit.Enter = { T0 = animClock + enterDelay, Dir = if isAlly then -1 else 1, Power = 1 }
		sprite:SetTransparency(1)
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
	local widths: { number } = {}
	for index, snapshot in snapshots do
		widths[index] = unitWidthOf(snapshot)
	end
	local positions = WorldLayout.EnemyPositions(widths)
	for index, snapshot in snapshots do
		local local3 = positions[index]
		local home = origin + Vector3.new(local3.X, local3.Y, local3.Z)
		createUnit(snapshot, home, if animated then 0.12 + (index - 1) * 0.09 else nil)
	end
end

local function placeAllies(snapshots: { Snapshot }, animated: boolean)
	for index, snapshot in snapshots do
		local local3 = WorldLayout.AllyPosition(snapshot.Slot)
		local home = origin + Vector3.new(local3.X, local3.Y, local3.Z)
		createUnit(snapshot, home, if animated then 0.05 + (index - 1) * 0.07 else nil)
	end
end

-- =====================================================================
-- Aura do telegraph
-- =====================================================================

local function getAura(): Part
	if auraPart ~= nil and auraPart.Parent ~= nil then
		return auraPart
	end
	local aura = makeLocalPart("TelegraphAura", ensureFolder())
	aura.Shape = Enum.PartType.Cylinder
	aura.Material = Enum.Material.Neon
	aura.Color = COLOR_EMBER
	aura.Transparency = 1
	auraPart = aura
	return aura
end

local function stopCharging(unit: Unit)
	unit.Charging = nil
	unit.Shell.TimerBack.Visible = false
	unit.Shell.ExclaimHolder.Visible = false
	if unit.Exclaim ~= nil then
		unit.Exclaim:Destroy()
		unit.Exclaim = nil
	end
	if auraPart ~= nil then
		auraPart.Transparency = 1
	end
	unit.Sprite:SetFlash(COLOR_WHITE, 0)
end

local function startCharging(unit: Unit, startedAt: number, duration: number)
	if unit.Charging ~= nil then
		stopCharging(unit)
	end
	unit.Charging = { T0 = startedAt, Duration = math.max(0.2, duration) }
	unit.Shell.TimerBack.Visible = true
	unit.Shell.TimerFill.Size = UDim2.fromScale(1, 1)
	unit.Shell.ExclaimHolder.Visible = true
	unit.Exclaim = SpriteRenderer.CreateIcon(unit.Shell.ExclaimHolder, "Exclaim")
	getAura()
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

local function updateUnit(unit: Unit, now: number, real: number, dt: number)
	local shell = unit.Shell
	local dx, dy, rotation, scale = 0.0, 0.0, 0.0, 1.0
	local transparency = 0.0
	local alive = not unit.Dead

	if alive then
		if unit.IsPet then
			dy += 0.22 + math.sin(now * 2.2 + unit.Phase) * 0.22
		else
			dy += math.abs(math.sin(now * 2.6 + unit.Phase)) * 0.1
		end
	end

	local enter = unit.Enter
	if enter ~= nil then
		local p = (now - enter.T0) / 0.55
		if p < 0 then
			transparency = 1
			dx += enter.Dir * 14
		elseif p >= 1 then
			unit.Enter = nil
		else
			dx += enter.Dir * 14 * (1 - easeOutCubic(p))
		end
	end

	local attack = unit.Attack
	if attack ~= nil then
		local p = (now - attack.T0) / 0.34
		if p >= 1 then
			unit.Attack = nil
		elseif p > 0 then
			local curve = if p < 0.35 then (p / 0.35) ^ 2 else 1 - (p - 0.35) / 0.65
			dx += attack.Dir * attack.Power * curve
			scale += 0.05 * curve
		end
	end

	local hit = unit.Hit
	if hit ~= nil then
		local p = (now - hit.T0) / 0.3
		if p >= 1 then
			unit.Hit = nil
		elseif p > 0 then
			local back = (1 - p) * (1 - p)
			dx += -hit.Dir * hit.Power * back
			dy += hit.Power * 0.25 * back
		end
	end

	local ult = unit.Ult
	if ult ~= nil then
		local p = (now - ult.T0) / 0.55
		if p >= 1 then
			unit.Ult = nil
		elseif p > 0 then
			local curve = math.sin(p * math.pi)
			dy += 0.7 * curve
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
			dx += -stagger.Dir * 0.9 * damp
			rotation += math.sin(p * 18) * 7 * damp
		end
	end

	local cheer = unit.Cheer
	if cheer ~= nil and alive then
		dy += math.abs(math.sin((now - cheer) * 7 + unit.Phase)) * 0.7
	end

	local charging = unit.Charging
	if charging ~= nil then
		local progress = math.clamp((real - charging.T0) / charging.Duration, 0, 1)
		scale += 0.04 + 0.05 * math.sin(real * 16)
		dx += math.noise(real * 30, unit.Slot) * 0.16 * (0.4 + progress)
		shell.TimerFill.Size = UDim2.fromScale(1 - progress, 1)
		shell.TimerFill.BackgroundColor3 = COLOR_GOLD:Lerp(COLOR_EMBER, progress)
		unit.Sprite:SetFlash(COLOR_EMBER, 0.12 + 0.2 * (0.5 + 0.5 * math.sin(real * 18)) * (0.4 + progress))
		local exclaim = unit.Exclaim
		if exclaim ~= nil then
			local pulse = 0.9 + 0.1 * math.sin(real * 14)
			exclaim.Root.AnchorPoint = Vector2.new(0.5, 0.5)
			exclaim.Root.Position = UDim2.fromScale(0.5, 0.5)
			exclaim.Root.Size = UDim2.fromScale(pulse, pulse)
		end
		local aura = getAura()
		local radius = (1.2 + (unit.Width * 0.95 - 1.2) * easeOutCubic(progress))
		aura.Size = Vector3.new(0.06, radius * 2, radius * 2)
		aura.CFrame = CFrame.new(unit.Home.X, origin.Y + 0.06, unit.Home.Z) * CFrame.Angles(0, 0, math.pi / 2)
		aura.Transparency = 0.7 - 0.35 * progress + 0.08 * math.sin(real * 20)
		aura.Color = COLOR_EMBER:Lerp(COLOR_GOLD, 0.3 * math.sin(real * 9) ^ 2)
	end

	if unit.Dead then
		local p = math.clamp((now - unit.DeadAt) / 0.7, 0, 1)
		local eased = easeOutCubic(p)
		rotation += (if unit.IsAlly then -82 else 82) * eased
		dy -= 0.2 * eased
		if unit.IsAlly then
			transparency = math.max(transparency, 0.45 * eased)
		else
			transparency = math.max(transparency, math.clamp((p - 0.25) / 0.75, 0, 1))
			if p >= 1 then
				shell.Shadow.Transparency = 1
			else
				shell.Shadow.Transparency = 0.55 + 0.45 * p
			end
		end
	end

	local guiW, guiH = unit.GuiWidth, unit.GuiHeight
	shell.Holder.Position = UDim2.fromScale(0.5 + dx / guiW, 1 - dy / guiH)
	shell.Holder.Rotation = rotation
	shell.Holder.Size = UDim2.fromScale(unit.Width * scale / guiW, unit.Width * scale / guiH)
	unit.Sprite:SetTransparency(transparency)

	if charging == nil then
		local strength = flashStrength(unit)
		unit.Sprite:SetFlash(unit.FlashColor, strength)
	end

	-- HP: lê sempre o estado real e suaviza o desenho.
	local view = currentView
	if view ~= nil then
		local combatant = view.Combatants[unit.Slot]
		if combatant ~= nil and combatant.Snapshot == unit.Source then
			local maxHp = math.max(1, combatant.Snapshot.MaxHp)
			unit.DisplayHp += (combatant.Hp - unit.DisplayHp) * (1 - math.exp(-14 * dt))
			local pct = math.clamp(unit.DisplayHp / maxHp, 0, 1)
			shell.HpFill.Size = UDim2.fromScale(pct, 1)
			if unit.IsAlly then
				shell.HpFill.BackgroundColor3 = if pct < 0.3 then COLOR_ADVANTAGE else COLOR_HP_ALLY
			else
				shell.HpFill.BackgroundColor3 = COLOR_HP_ENEMY
			end
			shell.HpBack.Visible = not unit.Dead
		end
	end
end

-- =====================================================================
-- Tratamento dos eventos
-- =====================================================================

local function skipEffects(): boolean
	return battleSpeed() >= 3 or (#queue - queueHead) > BACKLOG_LIMIT
end

local function startFlash(unit: Unit, color: Color3, duration: number, peak: number?)
	unit.FlashColor = color
	unit.FlashT0 = animClock
	unit.FlashDuration = duration
	unit.FlashPeak = peak or 0.6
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

local function handleAttack(unitSource: Unit?, target: Unit?, damage: number, isCrit: boolean, effectiveness: number)
	local fast = skipEffects()
	if unitSource ~= nil and not unitSource.Dead then
		local reach = if unitSource.IsBoss then 2.4 else 1.6
		unitSource.Attack = { T0 = animClock, Dir = if unitSource.IsAlly then 1 else -1, Power = reach }
	end
	if target == nil then
		return
	end
	local direction = if target.IsAlly then 1 else -1
	target.Hit = { T0 = animClock, Dir = direction, Power = if isCrit then 0.9 else 0.45 }
	-- Flash curto e com intervalo mínimo por alvo (hits em sequência não deixam o sprite chapado de branco).
	if isCrit then
		startFlash(target, COLOR_WHITE, 0.1, 1.0)
	elseif animClock - target.FlashT0 > 0.2 then
		startFlash(target, COLOR_WHITE, 0.08, 0.7)
	end

	local color = if target.IsAlly then COLOR_DAMAGE_ALLY else COLOR_WHITE
	local scale = 1.0
	local text = formatDamage(damage)
	if isCrit then
		color = COLOR_CRIT
		scale = 1.55
	elseif effectiveness > 1.01 then
		color = COLOR_ADVANTAGE
		scale = 1.15
		text ..= " ▲"
	elseif effectiveness < 0.99 then
		color = COLOR_DIM
		scale = 0.85
	end
	if isCrit and effectiveness > 1.01 then
		text ..= " ▲"
	end
	spawnNumber(text, numberAnchor(target), color, scale, false, if isCrit then 1.0 else 0.8)

	AudioController.PlaySfx(if isCrit then "Crit" else "Hit")
	if isCrit and not fast then
		hitstopUntil = math.max(hitstopUntil, os.clock() + HITSTOP_CRIT)
		CameraController.Shake(0.22)
		addEffect("Burst", chestPosition(target), chestPosition(target), COLOR_WHITE, 0.2, 2.2)
	end
end

local function handleHeal(target: Unit?, amount: number)
	if target == nil then
		return
	end
	startFlash(target, COLOR_HEAL, 0.25, 0.5)
	spawnNumber("+" .. formatDamage(amount), numberAnchor(target), COLOR_HEAL, 1.0, false, 0.9)
	AudioController.PlaySfx("Heal")
	if not skipEffects() then
		addEffect("Burst", chestPosition(target), chestPosition(target), COLOR_HEAL, 0.4, 2.4)
	end
end

local function handleUltimate(source: Unit?, targets: { number })
	if source == nil then
		return
	end
	local wasCharging = source.Charging ~= nil
	local color = effectColor(source.Element)
	if wasCharging then
		stopCharging(source)
		color = COLOR_EMBER
	end
	source.Ult = { T0 = animClock, Dir = 1, Power = 0 }
	startFlash(source, color, 0.5, 0.5)
	AudioController.PlaySfx("Ultimate")
	local fast = skipEffects() and not wasCharging
	if not fast then
		for _, slot in targets do
			local target = units[slot]
			if target ~= nil then
				if target ~= source then
					addEffect("Beam", chestPosition(source), chestPosition(target), color, 0.3, 0.6)
				end
				addEffect(
					"Burst",
					chestPosition(target),
					chestPosition(target),
					color,
					0.5,
					if wasCharging then 4.2 else 3.4
				)
				if wasCharging then
					startFlash(target, COLOR_WHITE, 0.08, 0.7)
				end
			end
		end
		if #targets == 0 then
			addEffect("Burst", chestPosition(source), chestPosition(source), color, 0.5, 3.4)
		end
	end
	if wasCharging then
		CameraController.Shake(0.9)
		hitstopUntil = math.max(hitstopUntil, os.clock() + 0.08)
	else
		CameraController.Shake(0.3)
	end
end

local function handleTelegraph(source: Unit?, startedAt: number, windowTicks: number, view: BattleView)
	if source == nil then
		return
	end
	startCharging(source, startedAt, windowTicks * view.TickSeconds)
	AudioController.PlaySfx("Telegraph")
	CameraController.Shake(0.15)
end

local function handleInterrupted(source: Unit?)
	if source == nil then
		return
	end
	stopCharging(source)
	source.Stagger = { T0 = animClock, Dir = if source.IsAlly then 1 else -1, Power = 1 }
	startFlash(source, COLOR_TEAL_LIGHT, 0.3, 0.6)
	hitstopUntil = math.max(hitstopUntil, os.clock() + HITSTOP_INTERRUPT)
	local center = chestPosition(source)
	for index = 1, 10 do
		local angle = index / 10 * math.pi * 2
		local velocity = Vector3.new(math.cos(angle) * 6, 3 + (index % 3), math.sin(angle) * 2.5)
		addShard(center, velocity, if index % 2 == 0 then COLOR_TEAL_LIGHT else COLOR_GOLD)
	end
	addEffect("Burst", center, center, COLOR_TEAL_LIGHT, 0.45, 5.5)
	spawnNumber("INTERROMPIDO!", chestPosition(source) + Vector3.new(0, 0.6, 0.5), COLOR_TEAL_LIGHT, 1.9, true, 1.4)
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
	if unit.Charging ~= nil then
		stopCharging(unit)
	end
	refreshStatuses(unit, nil)
	startFlash(unit, COLOR_WHITE, 0.08, 0.7)
	AudioController.PlaySfx("Death")
	if unit.IsBoss then
		CameraController.Shake(0.7)
		addEffect("Burst", chestPosition(unit), chestPosition(unit), COLOR_GOLD, 0.7, 7)
	elseif unit.IsAlly then
		CameraController.Shake(0.15)
	end
end

local function handleBattleEnd(victory: boolean)
	for slot, unit in units do
		if unit.Charging ~= nil then
			stopCharging(unit)
		end
		if victory and unit.IsAlly and not unit.Dead and slot < FIRST_ENEMY_SLOT then
			unit.Cheer = animClock
		end
	end
	AudioController.PlaySfx(if victory then "Victory" else "Defeat")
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
		for _, snapshot in event.Enemies do
			table.insert(list, snapshot)
		end
		table.sort(list, function(a, b)
			return a.Slot < b.Slot
		end)
		placeEnemies(list, true)
	elseif event.Kind == "Attack" then
		handleAttack(units[event.Source], units[event.Target], event.Damage, event.IsCrit, event.Effectiveness)
	elseif event.Kind == "Heal" then
		handleHeal(units[event.Target], event.Amount)
	elseif event.Kind == "Ultimate" then
		handleUltimate(units[event.Source], event.Targets)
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
			spawnNumber(prefix .. formatDamage(event.Amount), numberAnchor(unit), color, 0.75, false, 0.7)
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
-- Laço de renderização (uma única função, só com batalha)
-- =====================================================================

local function onRenderStep(dt: number)
	if not active then
		return
	end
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
	for _, unit in units do
		updateUnit(unit, animClock, real, dt)
	end
	updateEffects()
	updateNumbers()
end

-- =====================================================================
-- Ciclo da batalha
-- =====================================================================

local function clearBattleVisuals()
	for slot in units do
		releaseUnit(slot)
	end
	table.clear(queue)
	queueHead = 1
	table.clear(effects)
	for _, part in fxParts do
		part.Transparency = 1
	end
	for _, item in activeNumbers do
		item.Label.Visible = false
	end
	table.clear(activeNumbers)
	if auraPart ~= nil then
		auraPart.Transparency = 1
	end
	hitstopUntil = 0
	lastDue = 0
	batchCount = 0
end

local function teardown()
	active = false
	currentView = nil
	clearBattleVisuals()
	battleTrove:Clean()
	if localFolder ~= nil then
		localFolder:Destroy()
	end
	if fxGui ~= nil then
		fxGui:Destroy()
	end
	shells = {}
	fxParts = {}
	fxCursor = 1
	auraPart = nil
	numbersPool = {}
	fxGui = nil
	localFolder = nil
end

local function onBattleStarted(view: BattleView)
	clearBattleVisuals()
	currentView = view
	ensureFxGui()
	local arena = WorldLayout.ArenaOrigin(view.ArenaThemeId)
	origin = Vector3.new(arena.X, arena.Y, arena.Z)
	animClock = 0
	placeAllies(snapshotsInOrder(view, false), true)
	placeEnemies(snapshotsInOrder(view, true), true)
	for slot, unit in units do
		refreshStatuses(unit, view.Combatants[slot])
	end
	if not active then
		active = true
		RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value + 2, onRenderStep)
		battleTrove:Add(function()
			RunService:UnbindFromRenderStep(BIND_NAME)
		end)
	end
end

local function onCombatEvent(view: BattleView, event: Types.CombatEvent)
	if not active or view ~= currentView then
		return
	end
	enqueue(view, event)
end

-- =====================================================================
-- Boneco de treino (VIP Server) — só no lobby, só neste cliente
-- =====================================================================

local function clearDummy()
	lobbyTrove:Clean()
	dummyHolder = nil
end

local function buildDummy()
	if dummyHolder ~= nil then
		return
	end
	local folder = Instance.new("Folder")
	folder.Name = "PSLLocalLobby"
	folder.Parent = Workspace
	lobbyTrove:Add(folder)
	dummyHolder = folder
	local position = WorldLayout.Lobby.TrainingDummyPosition
	local anchor = makeLocalPart("TrainingDummyAnchor", folder)
	anchor.Transparency = 1
	anchor.Position = Vector3.new(position.X, position.Y, position.Z)
	local gui = Instance.new("BillboardGui")
	gui.Name = "Gui"
	gui.Adornee = anchor
	gui.LightInfluence = 0
	gui.AlwaysOnTop = false
	gui.MaxDistance = 160
	gui.Active = false
	gui.Size = UDim2.fromScale(4, 5.2)
	gui.StudsOffset = Vector3.new(0, 2.6, 0)
	gui.Parent = anchor
	local holder = Instance.new("Frame")
	holder.Name = "Holder"
	holder.BackgroundTransparency = 1
	holder.AnchorPoint = Vector2.new(0.5, 1)
	holder.Position = UDim2.fromScale(0.5, 0.86)
	holder.Size = UDim2.fromScale(3.6 / 4, 3.6 / 5.2)
	holder.Parent = gui
	SpriteRenderer.CreateSprite(holder, "training_dummy", { Facing = "Left" })
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.AnchorPoint = Vector2.new(0.5, 1)
	label.Position = UDim2.fromScale(0.5, 1)
	label.Size = UDim2.fromScale(1, 0.14)
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.Text = "Boneco de Treino"
	label.TextColor3 = COLOR_WHITE
	label.TextStrokeColor3 = COLOR_INK
	label.TextStrokeTransparency = 0
	label.Parent = gui
	local shadow = makeLocalPart("TrainingDummyShadow", folder)
	shadow.Shape = Enum.PartType.Cylinder
	shadow.Color = COLOR_INK
	shadow.Transparency = 0.6
	shadow.Size = Vector3.new(0.05, 3, 3)
	shadow.CFrame = CFrame.new(position.X, position.Y + 0.05, position.Z) * CFrame.Angles(0, 0, math.pi / 2)
end

local function refreshDummy()
	if not StateController.IsReady() then
		return
	end
	if StateController.GetSession().PrivateServer.TrainingDummyEnabled then
		buildDummy()
	else
		clearDummy()
	end
end

local BattleStageController: ClientTypes.Controller = {
	Init = function() end,

	Start = function()
		StateController.BattleStarted:Connect(onBattleStarted)
		StateController.CombatEvent:Connect(onCombatEvent)
		StateController.BattleClosed:Connect(teardown)
		StateController.SessionChanged:Connect(refreshDummy)
		StateController.WaitUntilReady()
		refreshDummy()
		local view = StateController.GetBattle()
		if view ~= nil then
			onBattleStarted(view)
		end
	end,
}

return BattleStageController
