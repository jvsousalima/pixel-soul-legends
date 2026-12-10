--!strict
--[[
	CameraController.luau — Tremor do palco 2D (Agente 4).

	Pivot 2D: a câmera 3D do Roblox NÃO é mais movida (o jogador vê o palco em tela cheia). O módulo continua
	existindo para o Main.client não mudar e mantém `Shake(intensity)`: o BattleStageController lê o deslocamento
	pelo `GetShakeOffset` (fora do contrato ClientTypes) e aplica ao palco.

	- Trauma por tremor (teto + decaimento por tempo), respeitando GuiService.ReducedMotionEnabled.
	- Sem conexões nem laços: o decaimento é calculado de forma preguiçosa com os.clock().
]]

local GuiService = game:GetService("GuiService")

local ClientTypes = require("../ClientTypes")

local TRAUMA_CAP = 0.85
local TRAUMA_DECAY_PER_SECOND = 1.6
local SHAKE_MAX_FRACTION = 0.03 -- do lado menor da tela, com trauma máximo
local SHAKE_MAX_ROLL_DEGREES = 0.8

local trauma = 0
local lastTime = os.clock()

local function decay(now: number)
	local elapsed = math.max(0, now - lastTime)
	lastTime = now
	if trauma > 0 then
		trauma = math.max(0, trauma - TRAUMA_DECAY_PER_SECOND * elapsed)
	end
end

local CameraController = {}

function CameraController.Init() end

function CameraController.Start() end

function CameraController.Shake(intensity: number)
	if intensity ~= intensity then
		return
	end
	decay(os.clock())
	local amount = math.clamp(intensity, 0, 1)
	trauma = math.min(TRAUMA_CAP, trauma + amount * 0.6)
end

-- Deslocamento do palco neste instante: (x, y) em frações do lado menor da tela e rotação em graus.
function CameraController.GetShakeOffset(): (number, number, number)
	local now = os.clock()
	decay(now)
	local scale = if GuiService.ReducedMotionEnabled then 0.25 else 1
	local power = trauma * trauma * scale
	if power <= 0.0001 then
		return 0, 0, 0
	end
	return math.noise(now * 22, 1.5) * SHAKE_MAX_FRACTION * power,
		math.noise(now * 22, 7.5) * SHAKE_MAX_FRACTION * power,
		math.noise(now * 18, 3.5) * SHAKE_MAX_ROLL_DEGREES * power
end

local conformance: ClientTypes.CameraControllerApi = CameraController
local _ = conformance

return CameraController
