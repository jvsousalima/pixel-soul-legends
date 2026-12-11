--!strict
--[[
	EventSender.luau — Envio genérico de ServerEvents para Systems da Etapa 2 (Agente 3, Wave 2A).

	O NetworkService (Core) só expõe wrappers dos eventos antigos. Os eventos da Wave 2 (RaidRoomUpdate,
	RaidProgress, RaidSummary, PvPResult, WorldBossUpdate) são disparados por aqui, direto no RemoteEvent já criado
	pelo NetworkService. O payload é o contrato de NetworkSchema.ServerEvents (nil = "fechado/saiu").
	Sem estado: nada a limpar.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")

local EventSender = {}

-- Dispara o ServerEvent `eventName` ao jogador. Retorna false se o jogador saiu ou o Remote não existe.
function EventSender.Send(player: Player, eventName: string, payload: unknown): boolean
	if player.Parent ~= Players then
		return false
	end
	local folder = ReplicatedStorage:FindFirstChild(NetworkSchema.RemoteFolderName)
	if folder == nil then
		return false
	end
	local remote = folder:FindFirstChild(eventName)
	if remote == nil then
		warn(`[EventSender] ServerEvent desconhecido: {eventName}`)
		return false
	end
	(remote :: RemoteEvent):FireClient(player, payload)
	return true
end

return EventSender
