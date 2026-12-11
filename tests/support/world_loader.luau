--!nocheck
--[[
	world_loader.luau — Monta uma instância ISOLADA do servidor real no Lune (Agente 1, Fase 4).

	Copia src/server e src/shared para build/a1_world/<n>/, reescreve os requires "@game/..." para caminhos
	relativos, troca o ProfileStore por tests/support/fake_world.luau e injeta no topo de cada módulo os
	globais do Roblox falsos (game, task, os, Instance, Enum, Random, warn). O código do jogo NÃO é alterado.
	Cada chamada gera um "servidor" novo (módulos, estado em memória e relógio próprios); o Datastore falso pode
	ser reaproveitado para simular reinício de servidor.
]]

local fs = require("@lune/fs")

local Loader = {}

local OUT_ROOT = "build/a1_world"
local instanceCounter = 0

local function ensureDir(path: string)
	if not fs.isDir(path) then
		fs.writeDir(path)
	end
end

local function rewrite(source: string, relToRoot: string, worldPath: string): string
	local shared = relToRoot .. "shared/"
	source = string.gsub(source, "@game/ReplicatedStorage/Shared/", function()
		return shared
	end)
	source =
		string.gsub(source, 'require%("@game/ServerScriptService/ServerPackages/ProfileStore"%)', "__W.ProfileStore")
	local header = string.format(
		'local __W = require("%s")\nlocal game, task, os, Instance, Enum, Random, warn = __W.game, __W.task, __W.os, '
			.. "__W.Instance, __W.Enum, __W.Random, __W.warn\n",
		worldPath
	)
	-- A primeira linha é sempre "--!strict": o cabeçalho entra logo depois.
	local firstNewline = string.find(source, "\n", 1, true)
	assert(firstNewline ~= nil, "arquivo vazio")
	return string.sub(source, 1, firstNewline) .. header .. string.sub(source, firstNewline + 1)
end

local function copyTree(srcDir: string, dstDir: string, relToRoot: string)
	ensureDir(dstDir)
	for _, name in fs.readDir(srcDir) do
		local src = srcDir .. "/" .. name
		local dst = dstDir .. "/" .. name
		if fs.isDir(src) then
			copyTree(src, dst, relToRoot .. "../")
		elseif string.sub(name, -5) == ".luau" then
			fs.writeFile(dst, rewrite(fs.readFile(src), relToRoot, relToRoot .. "world"))
		end
	end
end

export type Server = {
	World: any,
	Require: (path: string) -> any,
	Services: { [string]: any },
}

-- Ordem de Main.server.luau (DataService por último).
local SERVICE_ORDER = {
	{ "PlayerLockService", "Core" },
	{ "NetworkService", "Core" },
	{ "ComplianceService", "Core" },
	{ "AntiAbuseService", "Core" },
	{ "EconomyService", "Core" },
	{ "MonetizationService", "Core" },
	{ "PrivateServerService", "Core" },
	{ "IndexService", "Systems" },
	{ "TeamService", "Systems" },
	{ "CombatEngine", "Systems" },
	{ "ModeManagerService", "Systems" },
	{ "DataService", "Core" },
}

-- options.Datastore: tabela de Datastore de um servidor anterior (simula reinício).
-- options.PrivateServer: { Id: string, OwnerId: number } para simular VIP Server.
function Loader.boot(
	options: { Datastore: any?, PrivateServer: { Id: string, OwnerId: number }?, EpochBase: number? }?
): Server
	instanceCounter += 1
	local root = string.format("%s/%d", OUT_ROOT, instanceCounter)
	ensureDir("build")
	ensureDir(OUT_ROOT)
	ensureDir(root)
	copyTree("src/shared", root .. "/shared", "../")
	copyTree("src/server", root .. "/server", "../")
	-- world.luau fica na raiz da cópia; os arquivos de src/server/* usam "../world" (relToRoot "../").
	local worldSource = fs.readFile("tests/support/fake_world.luau")
	fs.writeFile(root .. "/world.luau", worldSource)

	local world = (require :: any)("../../build/a1_world/" .. instanceCounter .. "/world")
	if options ~= nil then
		if options.Datastore ~= nil then
			world.Datastore = options.Datastore
		end
		if options.EpochBase ~= nil then
			world.EpochBase = options.EpochBase
		end
		if options.PrivateServer ~= nil then
			world.Game.PrivateServerId = options.PrivateServer.Id
			world.Game.PrivateServerOwnerId = options.PrivateServer.OwnerId
		end
	end

	local base = "../../build/a1_world/" .. instanceCounter .. "/server/"
	local server: any = { World = world, Services = {} }
	function server.Require(path: string): any
		return (require :: any)(base .. path)
	end
	for _, entry in SERVICE_ORDER do
		server.Services[entry[1]] = server.Require(entry[2] .. "/" .. entry[1])
	end
	for _, entry in SERVICE_ORDER do
		server.Services[entry[1]].Init()
	end
	for _, entry in SERVICE_ORDER do
		server.Services[entry[1]].Start()
	end
	return server :: Server
end

return Loader
