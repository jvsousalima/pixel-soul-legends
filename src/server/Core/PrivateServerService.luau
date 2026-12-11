--!strict
--[[
	PrivateServerService.luau — Regras de VIP Server / servidor reservado.

	- Detecta game.PrivateServerId ~= "" e game.PrivateServerOwnerId (0 em servidores reservados sem dono).
	- Apenas o dono liga/desliga o Training Dummy; todos recebem SessionUpdate ao mudar.
	- Anti-reset: este serviço NÃO guarda timers nem recompensas na memória do servidor. O único estado
	  local é o toggle do dummy (cosmético; sem recompensas no modo treino). Cooldowns de Raid/Boss/Duelo
	  vivem em profile.Cooldowns / os.time() (responsabilidade dos Systems).
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local ServiceTypes = require("../ServiceTypes")
local AntiAbuseService = require("./AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local DataService = require("./DataService")
local NetworkService = require("./NetworkService")

local isPrivate = false
local ownerUserId = 0
local trainingDummyEnabled = false

local function getView(player: Player): Types.PrivateServerView
	return {
		IsPrivateServer = isPrivate,
		IsOwner = isPrivate and ownerUserId ~= 0 and player.UserId == ownerUserId,
		OwnerUserId = ownerUserId,
		TrainingDummyEnabled = isPrivate and trainingDummyEnabled,
	}
end

local function isTrainingDummyEnabled(): boolean
	return isPrivate and trainingDummyEnabled
end

local function broadcast()
	for _, player in Players:GetPlayers() do
		DataService.PushSession(player)
	end
end

local function init()
	isPrivate = game.PrivateServerId ~= ""
	ownerUserId = if isPrivate then game.PrivateServerOwnerId else 0
end

local function start()
	DataService.SetSessionProviders({ GetPrivateServerView = getView })
	-- Dono saiu: o modo treino desliga (todos recebem SessionUpdate).
	Players.PlayerRemoving:Connect(function(leaving: Player)
		if isPrivate and ownerUserId ~= 0 and leaving.UserId == ownerUserId and trainingDummyEnabled then
			trainingDummyEnabled = false
			task.defer(broadcast)
		end
	end)
	NetworkService.HandleRequest(
		NetworkSchema.Requests.SetTrainingDummy,
		{ UsePlayerLock = false },
		function(
			player: Player,
			request: NetworkSchema.SetTrainingDummyRequest
		): Types.Response<Types.PrivateServerView>
			if not isPrivate then
				AntiAbuseService.RecordInvalidState(player, "SetTrainingDummy:NotPrivate")
				return NetworkSchema.Fail("RequirementNotMet", "disponível apenas em servidor privado")
			end
			local view = getView(player)
			if not view.IsOwner then
				AntiAbuseService.RecordInvalidState(player, "SetTrainingDummy:NotOwner")
				return NetworkSchema.Fail("RequirementNotMet", "apenas o dono do servidor pode alterar")
			end
			if trainingDummyEnabled ~= request.Enabled then
				trainingDummyEnabled = request.Enabled
				broadcast()
			end
			return NetworkSchema.Ok(getView(player))
		end
	)
end

local PrivateServerService = {
	Init = init,
	Start = start,
	IsPrivateServer = function(): boolean
		return isPrivate
	end,
	GetView = getView,
	IsTrainingDummyEnabled = isTrainingDummyEnabled,
}

local api: ServiceTypes.PrivateServerServiceApi = PrivateServerService
return api
