--!strict
--[[
	Main.server.luau — Bootstrap do servidor (Orquestrador).

	0. require() de cada serviço dentro de runStage (falha de módulo = bootstrap abortado, nunca servidor meio ligado).
	1. Init() de todos os serviços: sem yield e sem chamar outros serviços (o NetworkService cria os Remotes).
	2. Start() na ordem abaixo: cada serviço registra handlers, provedores e listeners de GameEvents.
	   O DataService é SEMPRE o último. Ele começa a carregar perfis no Start, e ProfileLoaded só pode
	   disparar quando todos os listeners já existem (inclusive para quem entrou antes do bootstrap).
	3. Se qualquer etapa falhar, o bootstrap aborta: sem DataService nenhum perfil é carregado, então um
	   servidor iniciado pela metade nunca grava dados. Fora do Studio, os jogadores são desconectados.

	O BindToClose (liberação das sessões do ProfileStore) é registrado pelo próprio DataService.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local ServiceTypes = require("./ServiceTypes")

type ServiceEntry = {
	Name: string,
	-- O require roda dentro de runStage: um erro no topo de um módulo aborta o bootstrap como qualquer outra falha.
	Load: () -> ServiceTypes.Service,
}

type NamedService = {
	Name: string,
	Service: ServiceTypes.Service,
}

-- Ordem de Start.
local serviceEntries: { ServiceEntry } = {
	-- Core
	{
		Name = "PlayerLockService",
		Load = function(): ServiceTypes.Service
			return require("./Core/PlayerLockService")
		end,
	},
	{
		Name = "NetworkService",
		Load = function(): ServiceTypes.Service
			return require("./Core/NetworkService")
		end,
	},
	{
		Name = "ComplianceService",
		Load = function(): ServiceTypes.Service
			return require("./Core/ComplianceService")
		end,
	},
	{
		Name = "AntiAbuseService",
		Load = function(): ServiceTypes.Service
			return require("./Core/AntiAbuseService")
		end,
	},
	{
		Name = "EconomyService",
		Load = function(): ServiceTypes.Service
			return require("./Core/EconomyService")
		end,
	},
	{
		Name = "MonetizationService",
		Load = function(): ServiceTypes.Service
			return require("./Core/MonetizationService")
		end,
	},
	{
		Name = "PrivateServerService",
		Load = function(): ServiceTypes.Service
			return require("./Core/PrivateServerService")
		end,
	},
	-- Systems
	{
		Name = "IndexService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/IndexService")
		end,
	},
	{
		Name = "TeamService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/TeamService")
		end,
	},
	{
		Name = "ProgressionService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/ProgressionService")
		end,
	},
	{
		Name = "GachaService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/GachaService")
		end,
	},
	{
		Name = "QuestService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/QuestService")
		end,
	},
	{
		Name = "BadgeAwardService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/BadgeAwardService")
		end,
	},
	{
		Name = "CodeService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/CodeService")
		end,
	},
	{
		Name = "CombatEngine",
		Load = function(): ServiceTypes.Service
			return require("./Systems/CombatEngine")
		end,
	},
	{
		Name = "ModeManagerService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/ModeManagerService")
		end,
	},
	{
		Name = "RaidService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/RaidService")
		end,
	},
	{
		Name = "WorldBossService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/WorldBossService")
		end,
	},
	{
		Name = "PvPService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/PvPService")
		end,
	},
	{
		Name = "GuildService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/GuildService")
		end,
	},
	{
		Name = "TradeService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/TradeService")
		end,
	},
	{
		Name = "AuctionHouseService",
		Load = function(): ServiceTypes.Service
			return require("./Systems/AuctionHouseService")
		end,
	},
	-- World (constrói lobby e arenas no Init, antes de qualquer perfil carregar)
	{
		Name = "ArenaBuilderService",
		Load = function(): ServiceTypes.Service
			return require("./World/ArenaBuilderService")
		end,
	},
	-- Sempre por último (ver cabeçalho).
	{
		Name = "DataService",
		Load = function(): ServiceTypes.Service
			return require("./Core/DataService")
		end,
	},
}

local BOOT_FAILURE_MESSAGE = "O servidor não iniciou corretamente. Entre novamente em instantes."

local function abortBoot(stage: string, name: string, reason: string)
	if not RunService:IsStudio() then
		Players.PlayerAdded:Connect(function(player: Player)
			player:Kick(BOOT_FAILURE_MESSAGE)
		end)
		for _, player in Players:GetPlayers() do
			player:Kick(BOOT_FAILURE_MESSAGE)
		end
	end
	error(`[Main] {stage} de {name} falhou; bootstrap abortado:\n{reason}`, 0)
end

local function runStage(stage: string, name: string, fn: () -> ())
	local failure: string? = nil
	local ok = xpcall(fn, function(err: unknown): unknown
		failure = debug.traceback(tostring(err), 2)
		return err
	end)
	if not ok then
		abortBoot(stage, name, failure or "erro desconhecido")
	end
end

local startedAt = os.clock()
local services: { NamedService } = {}
for _, entry in serviceEntries do
	runStage("Require", entry.Name, function()
		table.insert(services, { Name = entry.Name, Service = entry.Load() })
	end)
end
for _, entry in services do
	runStage("Init", entry.Name, entry.Service.Init)
end
for _, entry in services do
	runStage("Start", entry.Name, entry.Service.Start)
end
print(string.format("[Main] %d serviços iniciados em %.0f ms", #services, (os.clock() - startedAt) * 1000))
