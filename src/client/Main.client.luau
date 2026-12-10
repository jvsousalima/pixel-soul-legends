--!strict
--[[
	Main.client.luau — Bootstrap do cliente (Orquestrador).

	1. Init() de todos os módulos: sem yield e sem chamar outros módulos. O StateController já conecta
	   nos Signals do NetworkClient aqui, antes de os RemoteEvents ligarem.
	2. Start() do NetworkClient e do StateController, em ordem (o primeiro espera os Remotes).
	3. Start() dos demais, cada um na própria thread: a falha de um (ex.: áudio) é reportada e não derruba
	   o resto do cliente.
]]

local ClientTypes = require("./ClientTypes")

type NamedController = {
	Name: string,
	Controller: ClientTypes.Controller,
}

local NetworkClient = require("./Controllers/NetworkClient")
local StateController = require("./Controllers/StateController")
local CameraController = require("./Controllers/CameraController")
local AudioController = require("./Controllers/AudioController")
local BattleStageController = require("./Controllers/BattleStageController")
local UIRoot = require("./UI/UIRoot")

local core: { NamedController } = {
	{ Name = "NetworkClient", Controller = NetworkClient :: ClientTypes.Controller },
	{ Name = "StateController", Controller = StateController :: ClientTypes.Controller },
}

local presentation: { NamedController } = {
	{ Name = "CameraController", Controller = CameraController :: ClientTypes.Controller },
	{ Name = "AudioController", Controller = AudioController :: ClientTypes.Controller },
	{ Name = "BattleStageController", Controller = BattleStageController :: ClientTypes.Controller },
	{ Name = "UIRoot", Controller = UIRoot },
}

local function run(stage: string, name: string, fn: () -> ())
	xpcall(fn, function(err: unknown): unknown
		warn(`[Main] {stage} de {name} falhou:\n{debug.traceback(tostring(err), 2)}`)
		return err
	end)
end

for _, list in { core, presentation } do
	for _, entry in list do
		run("Init", entry.Name, entry.Controller.Init)
	end
end
for _, entry in core do
	run("Start", entry.Name, entry.Controller.Start)
end
for _, entry in presentation do
	task.spawn(run, "Start", entry.Name, entry.Controller.Start)
end
