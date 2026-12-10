--!strict
--[[
	Requests.luau — Executa chamadas de rede da UI com botão travado e erro humano (Agente 5).

	A resposta serve só de feedback: o saldo/estado novo chega por ProfilePatch no StateController.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local PixelComponents = require("./PixelComponents")
local Toasts = require("./Toasts")

local Requests = {}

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
	task.spawn(function()
		if button ~= nil then
			button:SetBusy(true)
		end
		local ok, response = pcall(call)
		if button ~= nil then
			button:SetBusy(false)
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
