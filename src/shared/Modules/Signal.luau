--!strict
--[[
	Signal.luau — Sinal tipado interno (Fase 1, Orquestrador: base de GameEvents e dos controllers).

	- Handlers rodam em task.spawn: erro num handler não impede os outros.
	- Fire itera sobre uma cópia, então conectar/desconectar durante o Fire é seguro.
	- Destroy desconecta tudo e torna Fire/Connect no-ops (útil com Trove).
]]

export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
}

export type Signal<T...> = {
	Connect: (self: Signal<T...>, handler: (T...) -> ()) -> Connection,
	Once: (self: Signal<T...>, handler: (T...) -> ()) -> Connection,
	Wait: (self: Signal<T...>) -> T...,
	Fire: (self: Signal<T...>, T...) -> (),
	DisconnectAll: (self: Signal<T...>) -> (),
	Destroy: (self: Signal<T...>) -> (),
}

type AnyHandler = (...any) -> ()

type ConnectionRecord = {
	Connected: boolean,
	Handler: AnyHandler,
	Disconnect: (self: any) -> (),
}

local Signal = {}

function Signal.new<T...>(): Signal<T...>
	local records: { ConnectionRecord } = {}
	local destroyed = false

	local function disconnectRecord(record: ConnectionRecord)
		if not record.Connected then
			return
		end
		record.Connected = false
		local index = table.find(records, record)
		if index ~= nil then
			table.remove(records, index)
		end
	end

	local function connect(handler: AnyHandler): ConnectionRecord
		local record: ConnectionRecord
		record = {
			Connected = not destroyed,
			Handler = handler,
			Disconnect = function(_self: any)
				disconnectRecord(record)
			end,
		}
		if not destroyed then
			table.insert(records, record)
		end
		return record
	end

	local self = {}

	function self.Connect(_self: any, handler: AnyHandler): ConnectionRecord
		return connect(handler)
	end

	function self.Once(_self: any, handler: AnyHandler): ConnectionRecord
		local record: ConnectionRecord
		record = connect(function(...: any)
			disconnectRecord(record)
			handler(...)
		end)
		return record
	end

	function self.Wait(_self: any): ...any
		local thread = coroutine.running()
		local record: ConnectionRecord
		record = connect(function(...: any)
			disconnectRecord(record)
			task.spawn(thread, ...)
		end)
		return coroutine.yield()
	end

	function self.Fire(_self: any, ...: any)
		if destroyed then
			return
		end
		local snapshot = table.clone(records)
		for _, record in snapshot do
			if record.Connected then
				task.spawn(record.Handler, ...)
			end
		end
	end

	function self.DisconnectAll(_self: any)
		for _, record in table.clone(records) do
			disconnectRecord(record)
		end
	end

	function self.Destroy(_self: any)
		self.DisconnectAll(self)
		destroyed = true
	end

	return (self :: any) :: Signal<T...>
end

return table.freeze(Signal)
