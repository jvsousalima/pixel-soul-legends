--!strict
--[[
	Requests.luau — Executa chamadas de rede da UI com botão travado e erro humano (Agente 5).

	A resposta serve só de feedback: o saldo/estado novo chega por ProfilePatch no StateController.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local PixelComponents = require("./PixelComponents")
local Toasts = require("./Toasts")
local StateController = require("../Controllers/StateController")
local NetworkClient = require("../Controllers/NetworkClient")

local Requests = {}

-- Chamadas sem botão (velocidade, Auto, configurações...) não têm trava visual: a trava é por ponto de
-- chamada (arquivo:linha da função), então spam de toques não dispara vários envios em voo.
local inFlight: { [string]: boolean } = {}

-- Troca de batalha: o HUD já auto-inicia uma, então o servidor responderia Busy. Se há batalha ativa,
-- sai dela (LeaveBattle + RetreatBattle síncrono) e só então inicia a nova.
function Requests.StartStage(stageId: string): Types.Response<Types.BattleStartPacket>
	local view = StateController.GetBattle()
	if view ~= nil then
		StateController.LeaveBattle()
		pcall(function(): boolean
			NetworkClient.RetreatBattle(view.BattleId)
			return true
		end)
	end
	return StateController.StartBattle(stageId)
end

-- Roda `call` numa thread; trava o botão (se houver) até terminar. Falhas viram toast.
-- onOk recebe o Data; onFail (opcional) recebe a Failure depois do toast.
function Requests.Run<T>(
	button: PixelComponents.ButtonHandle?,
	call: () -> Types.Response<T>,
	onOk: ((data: T) -> ())?,
	onFail: ((failure: Types.Failure) -> ())?
)
	if button ~= nil and not button:IsEnabled() then
		return
	end
	local key: string? = nil
	if button == nil then
		local source, line = debug.info(call, "sl")
		local newKey = `{source}:{line}`
		if inFlight[newKey] then
			return
		end
		inFlight[newKey] = true
		key = newKey
	end
	task.spawn(function()
		if button ~= nil then
			button:SetBusy(true)
		end
		local ok, response = pcall(call)
		if button ~= nil then
			button:SetBusy(false)
		end
		local flightKey = key
		if flightKey ~= nil then
			inFlight[flightKey] = nil
		end
		if not ok then
			Toasts.Show("Error", Toasts.ErrorText("Internal", ""))
			return
		end
		local result = response :: Types.Response<T>
		if result.Ok then
			if onOk ~= nil then
				onOk(result.Data)
			end
		else
			Toasts.Failure(result)
			if onFail ~= nil then
				onFail(result)
			end
		end
	end)
end

return Requests
