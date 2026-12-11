--!strict
--[[
	AuctionStore.luau — Estado compartilhado das abas da Casa de Leilões (Agente 5, Wave 4).

	Guarda o AuctionOverview (Trust Gate, vagas, anúncios próprios, imposto) e avisa as abas quando muda.
	O servidor é a verdade: só Load/Apply escrevem aqui, e nunca por conta própria do cliente.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local NetworkClient = require("../Controllers/NetworkClient")
local AuctionLogic = require("./AuctionLogic")

local AuctionStore = {}

local overview: Types.AuctionOverview? = nil
local status = "Idle" -- "Idle" | "Loading" | "Ready" | "Unavailable"
local unavailableText = ""

AuctionStore.Changed = Signal.new() :: Signal.Signal<>

function AuctionStore.Get(): Types.AuctionOverview?
	return overview
end

function AuctionStore.Status(): string
	return status
end

function AuctionStore.UnavailableText(): string
	return unavailableText
end

function AuctionStore.IsUnlocked(): boolean
	local current = overview
	return current ~= nil and current.Unlocked
end

function AuctionStore.Apply(view: Types.AuctionOverview)
	overview = view
	status = "Ready"
	AuctionStore.Changed:Fire()
end

-- Busca o overview. Falha mantém o último estado bom (se houver) e só vira "Unavailable" sem ele.
function AuctionStore.Load()
	if status == "Loading" then
		return
	end
	if overview == nil then
		status = "Loading"
		AuctionStore.Changed:Fire()
	end
	task.spawn(function()
		local response = NetworkClient.GetAuctionOverview()
		if response.Ok then
			AuctionStore.Apply(response.Data)
		else
			if overview == nil then
				status = "Unavailable"
				unavailableText = AuctionLogic.UnavailableText(response.Error, response.Message)
			else
				status = "Ready"
			end
			AuctionStore.Changed:Fire()
		end
	end)
end

function AuctionStore.Retry()
	if status == "Unavailable" then
		status = "Idle"
	end
	AuctionStore.Load()
end

return AuctionStore
