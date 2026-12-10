--!strict
--[[
	InputActions.luau — Todo o Input Action System da UI (Agente 5).

	Contextos (criados pelo cliente em ReplicatedStorage/PSL_Inputs, um InputAction por INTENÇÃO e um
	InputBinding por dispositivo):
	  Lobby  (1000) atalhos dos painéis e "Jogar". Ligado fora de batalha.
	  Battle (1100) Ultimate1..4, Auto, Velocidade, Sair. Ligado em batalha. Cada ação TAMBÉM tem um
	         InputBinding.UIButton apontando para o botão do HUD (por isso o HUD não usa Activated nesses botões).
	  Menu   (1200, Sink) Voltar (B / Backspace). Ligado enquanto houver painel/modal aberto.
	  Block  (1300, Sink) captura WASD/setas/Espaço/analógico: o personagem fica parado em batalha e com
	         painéis abertos. É um contexto à parte porque Sink não pode ser alternado em tempo real.

	Teclas: T Time, G Invocar, F Forja, M Modos, Q Missões, B Conquistas, H Loja, C Códigos, O Config.,
	V Servidor privado, P Jogar. Em batalha: 1/2/3/4 Ultimates, R Auto, E Velocidade, X Sair.
	Gamepad: Y Jogar, X Menu; em batalha X/Y/R1/L1 Ultimates, R2 Auto, L2 Velocidade, B Sair; B volta.
]]

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type ActionName =
	"Play"
	| "OpenTeam"
	| "OpenSummon"
	| "OpenForge"
	| "OpenModes"
	| "OpenQuests"
	| "OpenBadges"
	| "OpenShop"
	| "OpenCodes"
	| "OpenSettings"
	| "OpenPrivate"
	| "ToggleMenu"
	| "Ultimate1"
	| "Ultimate2"
	| "Ultimate3"
	| "Ultimate4"
	| "ToggleAuto"
	| "CycleSpeed"
	| "LeaveBattle"
	| "Back"
	| "BlockMove"
	| "BlockJump"

type ActionSpec = {
	Name: ActionName,
	Keys: { Enum.KeyCode },
	Pads: { Enum.KeyCode },
}

type ContextKind = "Lobby" | "Battle" | "Menu" | "Block"

local K = Enum.KeyCode

local LOBBY_ACTIONS: { ActionSpec } = {
	{ Name = "Play", Keys = { K.P }, Pads = { K.ButtonStart } },
	{ Name = "OpenTeam", Keys = { K.T }, Pads = {} },
	{ Name = "OpenSummon", Keys = { K.G }, Pads = {} },
	{ Name = "OpenForge", Keys = { K.F }, Pads = {} },
	{ Name = "OpenModes", Keys = { K.M }, Pads = {} },
	{ Name = "OpenQuests", Keys = { K.Q }, Pads = {} },
	{ Name = "OpenBadges", Keys = { K.B }, Pads = {} },
	{ Name = "OpenShop", Keys = { K.H }, Pads = {} },
	{ Name = "OpenCodes", Keys = { K.C }, Pads = {} },
	{ Name = "OpenSettings", Keys = { K.O }, Pads = {} },
	{ Name = "OpenPrivate", Keys = { K.V }, Pads = {} },
	{ Name = "ToggleMenu", Keys = {}, Pads = { K.ButtonSelect } },
}

local BATTLE_ACTIONS: { ActionSpec } = {
	{ Name = "Ultimate1", Keys = { K.One }, Pads = { K.ButtonX } },
	{ Name = "Ultimate2", Keys = { K.Two }, Pads = { K.ButtonY } },
	{ Name = "Ultimate3", Keys = { K.Three }, Pads = { K.ButtonR1 } },
	{ Name = "Ultimate4", Keys = { K.Four }, Pads = { K.ButtonL1 } },
	{ Name = "ToggleAuto", Keys = { K.R }, Pads = { K.ButtonR2 } },
	{ Name = "CycleSpeed", Keys = { K.E }, Pads = { K.ButtonL2 } },
	{ Name = "LeaveBattle", Keys = { K.X }, Pads = { K.ButtonB } },
}

local MENU_ACTIONS: { ActionSpec } = {
	{ Name = "Back", Keys = { K.Backspace }, Pads = { K.ButtonB } },
}

local contexts: { [string]: InputContext? } = {}
local actions: { [string]: InputAction? } = {}
local uiBindings: { [string]: InputBinding? } = {}

local menuDepth = 0
local battleActive = false
local backHandlers: { { Run: () -> () } } = {}
local originalTouchControls = true
local didSetup = false

local InputActions = {}

local function refresh()
	local lobby = contexts.Lobby
	local battle = contexts.Battle
	local menu = contexts.Menu
	local block = contexts.Block
	if lobby == nil or battle == nil or menu == nil or block == nil then
		return
	end
	-- O palco roda sempre atrás da UI: atalhos dos painéis valem em batalha também.
	lobby.Enabled = true
	battle.Enabled = battleActive
	menu.Enabled = menuDepth > 0
	block.Enabled = battleActive or menuDepth > 0
	-- Sem personagem para controlar: esconde os controles de toque padrão em batalha e com painéis abertos.
	GuiService.TouchControlsEnabled = if battleActive or menuDepth > 0 then false else originalTouchControls
end

local function makeContext(kind: ContextKind, priority: number, sink: boolean, parent: Instance): InputContext
	local context = Instance.new("InputContext")
	context.Name = "PSL_" .. kind
	context.Priority = priority
	context.Sink = sink
	context.Enabled = kind == "Lobby"
	context.Parent = parent
	contexts[kind] = context
	return context
end

local function makeAction(spec: ActionSpec, context: InputContext)
	local action = Instance.new("InputAction")
	action.Name = spec.Name
	action.Type = Enum.InputActionType.Bool
	action.Parent = context
	for _, key in spec.Keys do
		local binding = Instance.new("InputBinding")
		binding.Name = "Keyboard_" .. key.Name
		binding.KeyCode = key
		binding.Parent = action
	end
	for _, pad in spec.Pads do
		local binding = Instance.new("InputBinding")
		binding.Name = "Gamepad_" .. pad.Name
		binding.KeyCode = pad
		binding.Parent = action
	end
	actions[spec.Name] = action
end

local function buildBlockContext(parent: Instance)
	local context = makeContext("Block", 1300, true, parent)

	local move = Instance.new("InputAction")
	move.Name = "BlockMove"
	move.Type = Enum.InputActionType.Direction2D
	move.Parent = context
	local wasd = Instance.new("InputBinding")
	wasd.Name = "WASD"
	wasd.Up = K.W
	wasd.Down = K.S
	wasd.Left = K.A
	wasd.Right = K.D
	wasd.Parent = move
	local arrows = Instance.new("InputBinding")
	arrows.Name = "Arrows"
	arrows.Up = K.Up
	arrows.Down = K.Down
	arrows.Left = K.Left
	arrows.Right = K.Right
	arrows.Parent = move
	local stick = Instance.new("InputBinding")
	stick.Name = "Thumbstick"
	stick.KeyCode = K.Thumbstick1
	stick.Parent = move
	actions.BlockMove = move

	local jump = Instance.new("InputAction")
	jump.Name = "BlockJump"
	jump.Type = Enum.InputActionType.Bool
	jump.Parent = context
	local space = Instance.new("InputBinding")
	space.Name = "Space"
	space.KeyCode = K.Space
	space.Parent = jump
	actions.BlockJump = jump
end

-- Cria a árvore de contextos. Idempotente.
function InputActions.Setup()
	if didSetup then
		return
	end
	didSetup = true
	originalTouchControls = GuiService.TouchControlsEnabled

	local old = ReplicatedStorage:FindFirstChild("PSL_Inputs")
	if old ~= nil then
		old:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = "PSL_Inputs"

	local lobby = makeContext("Lobby", 1000, false, folder)
	for _, spec in LOBBY_ACTIONS do
		makeAction(spec, lobby)
	end
	local battle = makeContext("Battle", 1100, false, folder)
	for _, spec in BATTLE_ACTIONS do
		makeAction(spec, battle)
	end
	local menu = makeContext("Menu", 1200, true, folder)
	for _, spec in MENU_ACTIONS do
		makeAction(spec, menu)
	end
	buildBlockContext(folder)
	folder.Parent = ReplicatedStorage

	InputActions.Get("Back").Pressed:Connect(function()
		local top = backHandlers[#backHandlers]
		if top ~= nil then
			top.Run()
		end
	end)
	refresh()
end

function InputActions.Get(name: ActionName): InputAction
	local action = actions[name]
	assert(action ~= nil, "InputActions.Setup não foi chamado ou ação inexistente: " .. name)
	return action
end

function InputActions.Connect(name: ActionName, handler: () -> ()): RBXScriptConnection
	return InputActions.Get(name).Pressed:Connect(handler)
end

-- Liga um GuiButton a uma ação (InputBinding.UIButton). Um botão por ação; religar substitui.
function InputActions.BindButton(name: ActionName, button: GuiButton)
	local action = InputActions.Get(name)
	local existing = uiBindings[name]
	if existing ~= nil then
		existing:Destroy()
	end
	local binding = Instance.new("InputBinding")
	binding.Name = "UIButton"
	binding.UIButton = button
	binding.Parent = action
	uiBindings[name] = binding
end

function InputActions.UnbindButton(name: ActionName)
	local existing = uiBindings[name]
	if existing ~= nil then
		existing:Destroy()
		uiBindings[name] = nil
	end
end

-- Painel ou modal aberto: liga Menu + Block e esconde os controles de toque. Devolve a função de saída
-- (idempotente), que deve ser chamada ao fechar.
function InputActions.PushMenu(): () -> ()
	menuDepth += 1
	refresh()
	local released = false
	return function()
		if released then
			return
		end
		released = true
		menuDepth = math.max(0, menuDepth - 1)
		refresh()
	end
end

-- Registra o tratador do botão Voltar (B/Backspace). O último registrado responde primeiro.
function InputActions.PushBack(handler: () -> ()): () -> ()
	local entry = { Run = handler }
	table.insert(backHandlers, entry)
	return function()
		local index = table.find(backHandlers, entry)
		if index ~= nil then
			table.remove(backHandlers, index)
		end
	end
end

function InputActions.SetBattleActive(active: boolean)
	battleActive = active
	refresh()
end

function InputActions.IsBattleActive(): boolean
	return battleActive
end

function InputActions.MenuDepth(): number
	return menuDepth
end

return InputActions
