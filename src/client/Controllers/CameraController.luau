--!strict
--[[
	CameraController.luau — Câmera tática 2.5D do diorama e iluminação local por arena (Agente 4).

	- Lobby: câmera padrão do personagem (não mexemos).
	- Batalha: Scriptable na arena do tema, perspectiva com FOV baixo e inclinação de diorama.
	  O enquadramento depende da proporção da tela (4:3 a 21:9): todos os slots visíveis, com folga para o HUD
	  (~14% no topo e ~24% embaixo são da UI). Recalcula ao mudar ViewportSize e ao entrar um chefe (suave).
	- NÃO usa a câmera ortográfica (beta). Shake por trauma (teto + decaimento), respeitando ReducedMotion.
	- Iluminação (Lighting/Atmosphere/ColorCorrection) é trocada só neste cliente e restaurada ao sair.
	- Uma única função presa ao RenderStep, só enquanto houver batalha.
]]

local GuiService = game:GetService("GuiService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local ClientTypes = require("../ClientTypes")
local StateController = require("./StateController")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local WorldLayout = require("@game/ReplicatedStorage/Shared/Modules/WorldLayout")
local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")

local BIND_NAME = "PSLBattleCamera"
local FIELD_OF_VIEW = 36
local PITCH_RADIANS = math.rad(11)
local HUD_TOP_FRACTION = 0.14
local HUD_BOTTOM_FRACTION = 0.24
local TOPBAR_PIXELS = 58
local FRAMING_SLACK = 1.05
local EXTENT_SMOOTHING = 5 -- 1/s
local TRAUMA_CAP = 0.85
local TRAUMA_DECAY_PER_SECOND = 1.6
local SHAKE_MAX_OFFSET = 0.5
local SHAKE_MAX_ROLL_DEGREES = 1.4
local DRIFT_AMPLITUDE = 0.18
local LIGHT_TWEEN = TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)

type Saved = {
	CameraType: Enum.CameraType,
	FieldOfView: number,
	Lighting: { [string]: any },
	AtmosphereCreated: boolean,
	CorrectionCreated: boolean,
}

local battleTrove = Trove.new()
local lightingTrove = Trove.new()
local active = false
local saved: Saved? = nil
local themeId = WorldLayout.DefaultThemeId
local origin = Vector3.zero

local targetMinX, targetMaxX = 0, 0
local currentMinX, currentMaxX = 0, 0
local hasBoss = false
local trauma = 0
local startedAt = 0
local lastViewport = Vector2.new(1920, 1080)

local function hexColor(hex: string): Color3
	return Color3.fromHex(hex)
end

-- =====================================================================
-- Enquadramento
-- =====================================================================

local function enemyWidthsOf(snapshots: { Types.CombatantSnapshot }): { number }
	local widths: { number } = {}
	local first = GameConstants.Team.FirstEnemySlot
	for _, snapshot in snapshots do
		if snapshot.Slot >= first then
			widths[snapshot.Slot - first + 1] = WorldLayout.EnemyWidth(snapshot.IsBoss, snapshot.Role)
		end
	end
	-- Slots vazios no meio não existem na prática; garante um array contínuo.
	local compact: { number } = {}
	for index = 1, WorldLayout.MaxEnemies do
		local width = widths[index]
		if width == nil then
			break
		end
		compact[index] = width
	end
	return compact
end

local function setBounds(widths: { number }, snapNow: boolean)
	hasBoss = false
	for _, width in widths do
		if width >= WorldLayout.BossWidth then
			hasBoss = true
		end
	end
	targetMinX, targetMaxX = WorldLayout.StageBounds(widths)
	if snapNow then
		currentMinX, currentMaxX = targetMinX, targetMaxX
	end
end

local function reducedMotion(): boolean
	return GuiService.ReducedMotionEnabled
end

local function computeCamera(now: number): CFrame
	local aspect = math.max(0.5, lastViewport.X / math.max(1, lastViewport.Y))
	local tanV = math.tan(math.rad(FIELD_OF_VIEW) * 0.5)
	local tanH = tanV * aspect
	local halfWidth = (currentMaxX - currentMinX) * 0.5
	-- Com chefe cabem também nome, barra do telegraph e o "!" (billboard do chefe: ~6,4 studs acima do sprite).
	local spanY = if hasBoss then WorldLayout.BossWidth + 6.6 else WorldLayout.HeroWidth + 1.8
	-- Topbar de 58 px (+ folga) em telas baixas, ex.: 667x375.
	local topFraction = math.max(HUD_TOP_FRACTION, (TOPBAR_PIXELS + 8) / math.max(1, lastViewport.Y))
	local usable = 1 - topFraction - HUD_BOTTOM_FRACTION
	local distance = math.max(halfWidth / tanH, spanY / (usable * 2 * tanV)) * FRAMING_SLACK

	local focus = origin + Vector3.new((currentMinX + currentMaxX) * 0.5, spanY * 0.5 - 0.2, 0)
	-- Centro da faixa livre (entre HUD de cima e de baixo) fica um pouco acima do centro da tela.
	local centerFraction = topFraction + usable * 0.5
	local target = focus - Vector3.new(0, (0.5 - centerFraction) * 2 * tanV * distance, 0)
	local position = target + Vector3.new(0, math.sin(PITCH_RADIANS), math.cos(PITCH_RADIANS)) * distance

	local motionScale = if reducedMotion() then 0 else 1
	local drift = Vector3.new(
		math.sin((now - startedAt) * 0.35) * DRIFT_AMPLITUDE,
		math.sin((now - startedAt) * 0.5 + 1.3) * DRIFT_AMPLITUDE * 0.6,
		0
	) * motionScale
	local shakeScale = if reducedMotion() then 0.25 else 1
	local power = trauma * trauma * shakeScale
	local shake = Vector3.zero
	local roll = 0
	if power > 0.0001 then
		shake = Vector3.new(
			math.noise(now * 22, 1.5) * SHAKE_MAX_OFFSET * power,
			math.noise(now * 22, 7.5) * SHAKE_MAX_OFFSET * power,
			0
		)
		roll = math.rad(math.noise(now * 18, 3.5) * SHAKE_MAX_ROLL_DEGREES * power)
	end
	return CFrame.lookAt(position + drift + shake, target + drift * 0.5) * CFrame.Angles(0, 0, roll)
end

local function onRenderStep(dt: number)
	local camera = Workspace.CurrentCamera
	if camera == nil or not active then
		return
	end
	-- Respawn do personagem pode devolver a câmera ao modo Custom: retomamos.
	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	local viewport = camera.ViewportSize
	lastViewport = viewport
	local alpha = 1 - math.exp(-EXTENT_SMOOTHING * dt)
	if math.abs(currentMinX - targetMinX) > 0.01 or math.abs(currentMaxX - targetMaxX) > 0.01 then
		currentMinX += (targetMinX - currentMinX) * alpha
		currentMaxX += (targetMaxX - currentMaxX) * alpha
	end
	if trauma > 0 then
		trauma = math.max(0, trauma - TRAUMA_DECAY_PER_SECOND * dt)
	end
	camera.CFrame = computeCamera(os.clock())
end

-- =====================================================================
-- Iluminação local
-- =====================================================================

local LIGHTING_KEYS = {
	"ClockTime",
	"Brightness",
	"Ambient",
	"OutdoorAmbient",
	"ExposureCompensation",
	"ColorShift_Top",
}

local function captureLighting(): { [string]: any }
	local values: { [string]: any } = {}
	for _, key in LIGHTING_KEYS do
		values[key] = (Lighting :: any)[key]
	end
	return values
end

local function getAtmosphere(): (Atmosphere, boolean)
	local existing = Lighting:FindFirstChildOfClass("Atmosphere")
	if existing ~= nil then
		return existing, false
	end
	local created = Instance.new("Atmosphere")
	created.Name = "PSL_LocalAtmosphere"
	created.Parent = Lighting
	return created, true
end

local function getCorrection(): (ColorCorrectionEffect, boolean)
	local existing = Lighting:FindFirstChildOfClass("ColorCorrectionEffect")
	if existing ~= nil then
		return existing, false
	end
	local created = Instance.new("ColorCorrectionEffect")
	created.Name = "PSL_LocalColorCorrection"
	created.Parent = Lighting
	return created, true
end

local function tweenTo(instance: Instance, goal: { [string]: any })
	local tween = TweenService:Create(instance, LIGHT_TWEEN, goal)
	lightingTrove:Add(tween)
	tween:Play()
end

local function applyTheme(theme: WorldLayout.Theme)
	lightingTrove:Clean()
	local atmosphere = getAtmosphere()
	local correction = getCorrection()
	local flat = reducedMotion()
	Lighting.ClockTime = theme.ClockTime
	tweenTo(Lighting, {
		Brightness = theme.Brightness,
		Ambient = hexColor(theme.AmbientHex),
		OutdoorAmbient = hexColor(theme.OutdoorAmbientHex),
		ExposureCompensation = theme.ExposureCompensation,
		ColorShift_Top = hexColor(theme.TintHex),
	})
	tweenTo(atmosphere, {
		Color = hexColor(theme.AtmosphereColorHex),
		Decay = hexColor(theme.AtmosphereDecayHex),
		Density = theme.AtmosphereDensity,
		Haze = theme.AtmosphereHaze,
	})
	tweenTo(correction, {
		TintColor = hexColor(theme.TintHex),
		Saturation = theme.Saturation,
		Contrast = theme.Contrast * (if flat then 0.5 else 1),
	})
end

local function snapshotEffects(): ({ [string]: any }, { [string]: any })
	local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
	local correction = Lighting:FindFirstChildOfClass("ColorCorrectionEffect")
	local atmosphereValues: { [string]: any } = {}
	if atmosphere ~= nil then
		atmosphereValues = {
			Color = atmosphere.Color,
			Decay = atmosphere.Decay,
			Density = atmosphere.Density,
			Haze = atmosphere.Haze,
		}
	end
	local correctionValues: { [string]: any } = {}
	if correction ~= nil then
		correctionValues =
			{ TintColor = correction.TintColor, Saturation = correction.Saturation, Contrast = correction.Contrast }
	end
	return atmosphereValues, correctionValues
end

local savedAtmosphere: { [string]: any } = {}
local savedCorrection: { [string]: any } = {}

local function restoreLighting()
	lightingTrove:Clean()
	local state = saved
	if state == nil then
		return
	end
	local lightingGoal: { [string]: any } = {}
	for key, value in state.Lighting do
		if key ~= "ClockTime" then
			lightingGoal[key] = value
		end
	end
	Lighting.ClockTime = state.Lighting.ClockTime
	tweenTo(Lighting, lightingGoal)
	local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
	if atmosphere ~= nil then
		if state.AtmosphereCreated then
			atmosphere:Destroy()
		else
			tweenTo(atmosphere, savedAtmosphere)
		end
	end
	local correction = Lighting:FindFirstChildOfClass("ColorCorrectionEffect")
	if correction ~= nil then
		if state.CorrectionCreated then
			correction:Destroy()
		else
			tweenTo(correction, savedCorrection)
		end
	end
end

-- =====================================================================
-- Entrada e saída da batalha
-- =====================================================================

local function requestStreaming(position: Vector3)
	task.spawn(function()
		local player = Players.LocalPlayer
		pcall(function()
			player:RequestStreamAroundAsync(position, 3)
		end)
	end)
end

-- Placas de fundo da arena ativa: o servidor as deixa invisíveis; só este cliente mostra a cópia local.
local shownBackdrops: { BasePart } = {}

local function hideBackdrops()
	for _, part in shownBackdrops do
		if part.Parent ~= nil then
			part.Transparency = 1
		end
	end
	table.clear(shownBackdrops)
end

local function showBackdrops(forTheme: string)
	hideBackdrops()
	task.spawn(function()
		local root = Workspace:WaitForChild(WorldLayout.RootName, 10)
		local arenas = if root ~= nil then root:WaitForChild(WorldLayout.ArenasName, 10) else nil
		local arena = if arenas ~= nil then arenas:WaitForChild(forTheme, 10) else nil
		if arena == nil or not active or themeId ~= forTheme then
			return
		end
		for _, item in arena:GetDescendants() do
			if item:IsA("BasePart") and item:GetAttribute("Backdrop") == true then
				local original = item:GetAttribute("BackdropTransparency")
				item.Transparency = if typeof(original) == "number" then original else 0
				table.insert(shownBackdrops, item)
			end
		end
	end)
end

local function enterBattle(view: ClientTypes.BattleView)
	local camera = Workspace.CurrentCamera
	if camera == nil then
		return
	end
	themeId = if WorldLayout.Themes[view.ArenaThemeId] ~= nil then view.ArenaThemeId else WorldLayout.DefaultThemeId
	local arenaOrigin = WorldLayout.ArenaOrigin(themeId)
	origin = Vector3.new(arenaOrigin.X, arenaOrigin.Y, arenaOrigin.Z)

	local snapshots: { Types.CombatantSnapshot } = {}
	for _, combatant in view.Combatants do
		table.insert(snapshots, combatant.Snapshot)
	end
	setBounds(enemyWidthsOf(snapshots), true)

	if not active then
		local atmosphereValues, correctionValues = snapshotEffects()
		savedAtmosphere, savedCorrection = atmosphereValues, correctionValues
		saved = {
			CameraType = camera.CameraType,
			FieldOfView = camera.FieldOfView,
			Lighting = captureLighting(),
			AtmosphereCreated = Lighting:FindFirstChildOfClass("Atmosphere") == nil,
			CorrectionCreated = Lighting:FindFirstChildOfClass("ColorCorrectionEffect") == nil,
		}
		active = true
		startedAt = os.clock()
		trauma = 0
		camera.FieldOfViewMode = Enum.FieldOfViewMode.Vertical
		camera.CameraType = Enum.CameraType.Scriptable
		camera.FieldOfView = FIELD_OF_VIEW
		lastViewport = camera.ViewportSize
		RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value + 1, onRenderStep)
		battleTrove:Add(function()
			RunService:UnbindFromRenderStep(BIND_NAME)
		end)
		camera.CFrame = computeCamera(os.clock())
	end
	applyTheme(WorldLayout.GetTheme(themeId))
	showBackdrops(themeId)
	requestStreaming(origin + Vector3.new(0, 3, 0))
end

local function leaveBattle()
	if not active then
		return
	end
	active = false
	hideBackdrops()
	battleTrove:Clean()
	local camera = Workspace.CurrentCamera
	local state = saved
	if camera ~= nil then
		camera.CameraType = Enum.CameraType.Custom
		camera.FieldOfView = if state ~= nil then state.FieldOfView else 70
	end
	restoreLighting()
	saved = nil
end

local CameraController: ClientTypes.CameraControllerApi = {
	Init = function() end,

	Start = function()
		StateController.BattleStarted:Connect(enterBattle)
		StateController.BattleClosed:Connect(leaveBattle)
		StateController.CombatEvent:Connect(function(_view, event)
			if event.Kind == "WaveStart" and active then
				setBounds(enemyWidthsOf(event.Enemies), false)
			end
		end)
		-- Início tardio (ex.: o módulo subiu depois da batalha começar).
		local view = StateController.GetBattle()
		if view ~= nil then
			enterBattle(view)
		end
	end,

	Shake = function(intensity: number)
		if intensity ~= intensity then
			return
		end
		local amount = math.clamp(intensity, 0, 1)
		trauma = math.min(TRAUMA_CAP, trauma + amount * 0.6)
	end,
}

return CameraController
