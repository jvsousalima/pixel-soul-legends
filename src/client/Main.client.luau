--!strict
--[[
	Main.client.luau — Bootstrap do cliente (Orquestrador).

	0. require() de cada módulo protegido: um erro no topo de um módulo (ex.: áudio) é reportado e o módulo é
	   pulado, sem derrubar o resto do cliente. Só o núcleo (NetworkClient + StateController) é indispensável.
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

type ControllerEntry = {
	Name: string,
	Load: () -> ClientTypes.Controller,
}

local coreEntries: { ControllerEntry } = {
	{
		Name = "NetworkClient",
		Load = function(): ClientTypes.Controller
			return require("./Controllers/NetworkClient") :: ClientTypes.Controller
		end,
	},
	{
		Name = "StateController",
		Load = function(): ClientTypes.Controller
			return require("./Controllers/StateController") :: ClientTypes.Controller
		end,
	},
}

local presentationEntries: { ControllerEntry } = {
	{
		Name = "CameraController",
		Load = function(): ClientTypes.Controller
			return require("./Controllers/CameraController") :: ClientTypes.Controller
		end,
	},
	{
		Name = "AudioController",
		Load = function(): ClientTypes.Controller
			return require("./Controllers/AudioController") :: ClientTypes.Controller
		end,
	},
	{
		Name = "BattleStageController",
		Load = function(): ClientTypes.Controller
			return require("./Controllers/BattleStageController") :: ClientTypes.Controller
		end,
	},
	{
		Name = "UIRoot",
		Load = function(): ClientTypes.Controller
			return require("./UI/UIRoot")
		end,
	},
}

local function run(stage: string, name: string, fn: () -> ())
	xpcall(fn, function(err: unknown): unknown
		warn(`[Main] {stage} de {name} falhou:\n{debug.traceback(tostring(err), 2)}`)
		return err
	end)
end

local function loadAll(entries: { ControllerEntry }): { NamedController }
	local loaded: { NamedController } = {}
	for _, entry in entries do
		run("Require", entry.Name, function()
			table.insert(loaded, { Name = entry.Name, Controller = entry.Load() })
		end)
	end
	return loaded
end

local core = loadAll(coreEntries)
local presentation = loadAll(presentationEntries)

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
