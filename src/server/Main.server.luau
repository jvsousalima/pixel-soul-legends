--!strict
--[[
	Main.server.luau — Bootstrap do servidor (Orquestrador).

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

type NamedService = {
	Name: string,
	Service: ServiceTypes.Service,
}

-- Ordem de Start.
local services: { NamedService } = {
	-- Core
	{ Name = "PlayerLockService", Service = require("./Core/PlayerLockService") },
	{ Name = "NetworkService", Service = require("./Core/NetworkService") },
	{ Name = "ComplianceService", Service = require("./Core/ComplianceService") },
	{ Name = "AntiAbuseService", Service = require("./Core/AntiAbuseService") },
	{ Name = "EconomyService", Service = require("./Core/EconomyService") },
	{ Name = "MonetizationService", Service = require("./Core/MonetizationService") },
	{ Name = "PrivateServerService", Service = require("./Core/PrivateServerService") },
	-- Systems
	{ Name = "IndexService", Service = require("./Systems/IndexService") },
	{ Name = "TeamService", Service = require("./Systems/TeamService") },
	{ Name = "ProgressionService", Service = require("./Systems/ProgressionService") },
	{ Name = "GachaService", Service = require("./Systems/GachaService") },
	{ Name = "QuestService", Service = require("./Systems/QuestService") },
	{ Name = "BadgeAwardService", Service = require("./Systems/BadgeAwardService") },
	{ Name = "CodeService", Service = require("./Systems/CodeService") },
	{ Name = "CombatEngine", Service = require("./Systems/CombatEngine") },
	{ Name = "ModeManagerService", Service = require("./Systems/ModeManagerService") },
	-- World (constrói lobby e arenas no Init, antes de qualquer perfil carregar)
	{ Name = "ArenaBuilderService", Service = require("./World/ArenaBuilderService") },
	-- Sempre por último (ver cabeçalho).
	{ Name = "DataService", Service = require("./Core/DataService") },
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
for _, entry in services do
	runStage("Init", entry.Name, entry.Service.Init)
end
for _, entry in services do
	runStage("Start", entry.Name, entry.Service.Start)
end
print(string.format("[Main] %d serviços iniciados em %.0f ms", #services, (os.clock() - startedAt) * 1000))
