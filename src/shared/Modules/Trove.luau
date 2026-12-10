--!strict
--[[
	Trove.luau — Limpeza determinística de conexões, instâncias, threads e callbacks.

	Uso:
		local trove = Trove.new()
		trove:Connect(Players.PlayerAdded, function(player) ... end)
		trove:Add(task.delay(5, fn))        -- threads são canceladas na limpeza
		trove:Add(Instance.new("Part"))     -- instâncias recebem :Destroy()
		trove:Add(function() ... end)       -- funções são chamadas
		trove:Clean()                       -- limpa tudo (o Trove pode ser reutilizado)

	- Limpeza em ordem inversa (LIFO): o último item adicionado é limpo primeiro.
	- Erros em um item não impedem a limpeza dos demais (são reportados com warn).
	- Tipos aceitos: Instance, RBXScriptConnection, Signal.Connection, thread, função e
	  qualquer tabela com :Destroy(), :Disconnect() ou :Clean().
]]

local Signal = require("./Signal")

export type Cleanable =
	Instance
	| RBXScriptConnection
	| Signal.Connection
	| thread
	| () -> ()
	| { Destroy: (self: any) -> () }
	| { Disconnect: (self: any) -> () }
	| { Clean: (self: any) -> () }

export type Trove = {
	-- Registra um item e o devolve (permite `local part = trove:Add(Instance.new("Part"))`).
	Add: <T>(self: Trove, object: T & Cleanable) -> T & Cleanable,
	-- Conecta um RBXScriptSignal e registra a conexão.
	Connect: (self: Trove, signal: RBXScriptSignal, handler: (...any) -> ()) -> RBXScriptConnection,
	-- Remove (sem limpar) um item registrado. Retorna true se ele existia.
	Remove: (self: Trove, object: Cleanable) -> boolean,
	-- Cria um Trove filho, limpo junto com este.
	Extend: (self: Trove) -> Trove,
	-- Limpa tudo, mantendo o Trove utilizável.
	Clean: (self: Trove) -> (),
	-- Limpa tudo e impede novos itens (itens adicionados depois são limpos imediatamente).
	Destroy: (self: Trove) -> (),
	Count: (self: Trove) -> number,
}

-- Executa fn protegido; retorna a mensagem de erro (ou nil em sucesso).
local function protect(fn: () -> ()): string?
	local message: string? = nil
	local ok = xpcall(fn, function(err: unknown): unknown
		message = tostring(err)
		return err
	end)
	if ok then
		return nil
	end
	return message
end

local function cleanItem(item: unknown)
	local kind = typeof(item)
	if kind == "function" then
		(item :: () -> ())()
	elseif kind == "RBXScriptConnection" then
		(item :: RBXScriptConnection):Disconnect()
	elseif kind == "Instance" then
		(item :: Instance):Destroy()
	elseif kind == "thread" then
		local thread = item :: thread
		if coroutine.status(thread) ~= "running" then
			pcall(task.cancel, thread)
		end
	elseif kind == "table" then
		local object = item :: { [string]: unknown }
		if type(object.Destroy) == "function" then
			(object.Destroy :: (any) -> ())(object)
		elseif type(object.Disconnect) == "function" then
			(object.Disconnect :: (any) -> ())(object)
		elseif type(object.Clean) == "function" then
			(object.Clean :: (any) -> ())(object)
		end
	end
end

local function isCleanable(item: unknown): boolean
	local kind = typeof(item)
	if kind == "function" or kind == "RBXScriptConnection" or kind == "Instance" or kind == "thread" then
		return true
	end
	if kind == "table" then
		local object = item :: { [string]: unknown }
		return type(object.Destroy) == "function"
			or type(object.Disconnect) == "function"
			or type(object.Clean) == "function"
	end
	return false
end

local TroveModule = {}

function TroveModule.new(): Trove
	local items: { unknown } = {}
	local destroyed = false

	local self = {}

	local function clean()
		-- Itens adicionados durante a limpeza também são limpos (loop até esvaziar).
		while #items > 0 do
			local item = table.remove(items) :: unknown
			local failure = protect(function()
				cleanItem(item)
			end)
			if failure ~= nil then
				warn("[Trove] erro ao limpar item: " .. failure)
			end
		end
	end

	function self.Add(_self: any, object: unknown): unknown
		if not isCleanable(object) then
			error("Trove:Add recebeu um tipo não suportado: " .. typeof(object), 2)
		end
		if destroyed then
			pcall(cleanItem, object)
			return object
		end
		table.insert(items, object)
		return object
	end

	function self.Connect(_self: any, signal: RBXScriptSignal, handler: (...any) -> ()): RBXScriptConnection
		local connection = signal:Connect(handler)
		if destroyed then
			connection:Disconnect()
		else
			table.insert(items, connection)
		end
		return connection
	end

	function self.Remove(_self: any, object: unknown): boolean
		local index = table.find(items, object)
		if index == nil then
			return false
		end
		table.remove(items, index)
		return true
	end

	function self.Extend(_self: any): Trove
		local child = TroveModule.new()
		table.insert(items, child)
		return child
	end

	function self.Clean(_self: any)
		clean()
	end

	function self.Destroy(_self: any)
		destroyed = true
		clean()
	end

	function self.Count(_self: any): number
		return #items
	end

	return (self :: any) :: Trove
end

return table.freeze(TroveModule)
