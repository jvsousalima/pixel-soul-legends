--!nocheck
--[[
	fake_world.luau — Mundo Roblox falso para rodar os serviços REAIS do servidor no Lune (Agente 1, Fase 4).

	Este arquivo é um TEMPLATE: tests/support/a1_world_loader.luau copia src/server e src/shared para
	build/a1_world/<n>/ (com os requires "@game/..." reescritos), copia este arquivo como <n>/world.luau e cada
	módulo copiado recebe um prefixo que troca `game`, `task`, `os`, `Instance`, `Enum` e `Random` por versões
	deste mundo. Nada do jogo é alterado: só as cópias em build/ (ignorado pelo git).

	Tempo VIRTUAL: `task.wait`/`os.clock`/`os.time` andam só com World.Step(dt). Isso torna os testes
	determinísticos e permite simular "o servidor reiniciou" (nova instância + mesmo Datastore).
]]

local World: any = {}

World.Now = 10000 -- relógio virtual (os.clock real nunca começa perto de 0; evita falso positivo de espaçamento)
World.EpochBase = 1800000000 -- os.time() = EpochBase + floor(Now)
World.Datastore = {} -- chave -> { Data, Locked }: sobrevive a "reinícios"
World.Sent = {} -- ServerEvents enviados: { Player, Name, Payload }
World.Kicks = {}
World.Warnings = {}
World.Errors = {} -- erros não tratados em threads criadas por task.spawn
World.Friends = {} -- "a-b" -> true
World.Config = {
	PolicyRestricted = false,
}
World.CloseCallbacks = {}
World.Signals = {} -- sinais "de serviço" (para o teste de vazamento)

local realOs = os

-- =====================================================================
-- Agendador (task)
-- =====================================================================

local queue: { any } = {}
local sequence = 0

local function enqueue(time: number, thread: thread, args: { any })
	sequence += 1
	table.insert(queue, { Time = time, Seq = sequence, Thread = thread, Args = args })
	table.sort(queue, function(a, b)
		if a.Time ~= b.Time then
			return a.Time < b.Time
		end
		return a.Seq < b.Seq
	end)
end

local function resumeThread(thread: thread, ...: any)
	local ok, err = coroutine.resume(thread, ...)
	if not ok then
		local message = tostring(err) .. "\n" .. debug.traceback(thread)
		table.insert(World.Errors, message)
		print("[fake task] erro em thread: " .. message)
	end
end

local task = {}

function task.spawn(target: any, ...: any): thread
	local thread: thread
	if type(target) == "thread" then
		thread = target
	else
		thread = coroutine.create(target)
	end
	resumeThread(thread, ...)
	return thread
end

function task.defer(target: any, ...: any): thread
	local thread: thread
	if type(target) == "thread" then
		thread = target
	else
		thread = coroutine.create(target)
	end
	enqueue(World.Now, thread, { ... })
	return thread
end

function task.delay(seconds: number, target: any, ...: any): thread
	local thread: thread
	if type(target) == "thread" then
		thread = target
	else
		thread = coroutine.create(target)
	end
	enqueue(World.Now + (seconds or 0), thread, { ... })
	return thread
end

function task.wait(seconds: number?): number
	local duration = seconds or 0.03
	enqueue(World.Now + duration, coroutine.running(), {})
	coroutine.yield()
	return duration
end

function task.cancel(thread: thread)
	for index = #queue, 1, -1 do
		if queue[index].Thread == thread then
			table.remove(queue, index)
		end
	end
	if coroutine.status(thread) == "suspended" then
		pcall(coroutine.close, thread)
	end
end

World.task = task

function World.Step(dt: number)
	local target = World.Now + dt
	local guard = 0
	while true do
		local item = queue[1]
		if item == nil or item.Time > target then
			break
		end
		table.remove(queue, 1)
		if item.Time > World.Now then
			World.Now = item.Time
		end
		guard += 1
		if guard > 200000 then
			error("fake world: loop de agendador sem fim")
		end
		if coroutine.status(item.Thread) == "suspended" then
			resumeThread(item.Thread, table.unpack(item.Args))
		end
	end
	World.Now = target
end

function World.PendingTasks(): number
	return #queue
end

function World.warn(...: any)
	local parts = {}
	for _, v in { ... } do
		table.insert(parts, tostring(v))
	end
	table.insert(World.Warnings, table.concat(parts, " "))
end

World.os = setmetatable({
	clock = function(): number
		return World.Now
	end,
	time = function(t: any?): number
		if t ~= nil then
			return realOs.time(t)
		end
		return World.EpochBase + math.floor(World.Now - 10000)
	end,
}, { __index = realOs })

-- =====================================================================
-- Sinais e Instâncias
-- =====================================================================

local function newSignal(track: boolean): any
	local handlers: { any } = {}
	local signal: any = {}
	function signal.Connect(_self: any, handler: any): any
		local connection: any = { Connected = true }
		function connection.Disconnect(_c: any)
			if connection.Connected then
				connection.Connected = false
				local index = table.find(handlers, connection)
				if index ~= nil then
					table.remove(handlers, index)
				end
			end
		end
		connection.Handler = handler
		table.insert(handlers, connection)
		return connection
	end
	function signal.Once(self: any, handler: any): any
		local connection: any
		connection = signal.Connect(self, function(...)
			connection:Disconnect()
			handler(...)
		end)
		return connection
	end
	function signal.Fire(_self: any, ...: any)
		for _, connection in table.clone(handlers) do
			if connection.Connected then
				task.spawn(connection.Handler, ...)
			end
		end
	end
	function signal.Count(_self: any): number
		return #handlers
	end
	if track then
		table.insert(World.Signals, signal)
	end
	return signal
end

World.newSignal = newSignal

function World.ConnectedHandlers(): number
	local total = 0
	for _, signal in World.Signals do
		total += signal:Count()
	end
	return total
end

local Instance: any = {}

local function newInstance(className: string): (any, any)
	local data: any = { ClassName = className, Name = className, Children = {} }
	local methods: any = {}
	local self: any = {}

	function methods.Destroy(_s: any)
		local parent = data.Parent
		if parent ~= nil then
			local siblings = parent.Children
			local index = table.find(siblings, self)
			if index ~= nil then
				table.remove(siblings, index)
			end
		end
		data.Parent = nil
	end
	function methods.FindFirstChild(_s: any, name: string): any
		for _, child in data.Children do
			if child.Name == name then
				return child
			end
		end
		return nil
	end
	function methods.GetChildren(_s: any): { any }
		return table.clone(data.Children)
	end
	if className == "RemoteEvent" then
		data.OnServerEvent = newSignal(false)
		function methods.FireClient(_s: any, player: any, payload: any)
			table.insert(World.Sent, { Player = player, Name = data.Name, Payload = payload })
		end
	end

	setmetatable(self, {
		__index = function(_t: any, key: any): any
			local value = data[key]
			if value ~= nil then
				return value
			end
			return methods[key]
		end,
		__newindex = function(_t: any, key: any, value: any)
			if key == "Parent" then
				local old = data.Parent
				if old ~= nil then
					local index = table.find(old.Children, self)
					if index ~= nil then
						table.remove(old.Children, index)
					end
				end
				data.Parent = value
				if value ~= nil then
					table.insert(value.Children, self)
				end
				return
			end
			data[key] = value
		end,
	})
	return self, data
end

function Instance.new(className: string): any
	local instance = newInstance(className)
	return instance
end

World.Instance = Instance

-- =====================================================================
-- Serviços falsos
-- =====================================================================

local services: any = {}

local ReplicatedStorage = newInstance("ReplicatedStorage")
services.ReplicatedStorage = ReplicatedStorage

local Players, playersData = newInstance("Players")
local playerList: { any } = {}
playersData.PlayerAdded = newSignal(true)
playersData.PlayerRemoving = newSignal(true)
playersData.GetPlayers = function(_s: any): { any }
	return table.clone(playerList)
end
playersData.GetPlayerByUserId = function(_s: any, userId: number): any
	for _, player in playerList do
		if player.UserId == userId then
			return player
		end
	end
	return nil
end
services.Players = Players
World.Players = Players

services.RunService = {
	IsStudio = function(_s: any): boolean
		return false
	end,
	IsServer = function(_s: any): boolean
		return true
	end,
}

local function jsonEncode(value: any): string
	local kind = type(value)
	if kind == "table" then
		local keys: { string } = {}
		local isArray = true
		local count = 0
		for key in value do
			count += 1
			if type(key) ~= "number" then
				isArray = false
			end
			table.insert(keys, tostring(key))
		end
		local parts: { string } = {}
		if isArray and count == #value then
			for _, entry in value do
				table.insert(parts, jsonEncode(entry))
			end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		table.sort(keys)
		for _, key in keys do
			local entry = value[key]
			if entry == nil then
				entry = value[tonumber(key) :: any]
			end
			table.insert(parts, string.format("%q:%s", key, jsonEncode(entry)))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	elseif kind == "string" then
		return string.format("%q", value)
	end
	return tostring(value)
end

services.HttpService = {
	JSONEncode = function(_s: any, value: any): string
		return jsonEncode(value)
	end,
}

services.PolicyService = {
	GetPolicyInfoForPlayerAsync = function(_s: any, _player: any): any
		return {
			ArePaidRandomItemsRestricted = World.Config.PolicyRestricted,
			IsPaidItemTradingAllowed = not World.Config.PolicyRestricted,
			AllowedExternalLinkReferences = {},
		}
	end,
}

World.OwnedPasses = {} -- GamepassId -> true
services.MarketplaceService = {
	PromptGamePassPurchaseFinished = newSignal(true),
	ProcessReceipt = nil,
	UserOwnsGamePassAsync = function(_s: any, _userId: number, passId: number): boolean
		return World.OwnedPasses[passId] == true
	end,
}

local Enum: any = setmetatable({}, {
	__index = function(_t: any, group: string): any
		return setmetatable({}, {
			__index = function(_g: any, name: string): any
				return group .. "." .. name
			end,
		})
	end,
})
World.Enum = Enum

-- =====================================================================
-- game
-- =====================================================================

local game: any = {
	PrivateServerId = "",
	PrivateServerOwnerId = 0,
	JobId = "fake-job",
}
World.Game = game

function game.GetService(_self: any, name: string): any
	local service = services[name]
	if service == nil then
		service = newInstance(name)
		services[name] = service
	end
	return service
end

function game.BindToClose(_self: any, callback: any)
	table.insert(World.CloseCallbacks, callback)
end

World.game = game

-- =====================================================================
-- Random
-- =====================================================================

World.Random = {
	new = function(seed: number?): any
		local state = math.floor(seed or 12345) % 2147483647
		if state <= 0 then
			state += 2147483646
		end
		local function nextNumber(): number
			state = (state * 48271) % 2147483647
			return state / 2147483647
		end
		return {
			NextNumber = function(_s: any, a: number?, b: number?): number
				if a ~= nil and b ~= nil then
					return a + nextNumber() * (b - a)
				end
				return nextNumber()
			end,
			NextInteger = function(_s: any, a: number, b: number): number
				return a + math.floor(nextNumber() * (b - a + 1))
			end,
		}
	end,
}

-- =====================================================================
-- ProfileStore falso (sessão com lock, Save, EndSession)
-- =====================================================================

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for key, entry in value do
		copy[key] = deepCopy(entry)
	end
	return copy
end

local function reconcile(target: any, template: any)
	for key, value in template do
		if target[key] == nil then
			target[key] = deepCopy(value)
		elseif type(target[key]) == "table" and type(value) == "table" then
			reconcile(target[key], value)
		end
	end
end

World.ProfileStore = {
	OnError = newSignal(false),
	New = function(_name: string, template: any): any
		local store: any = {}
		function store.StartSessionAsync(_self: any, key: string, _params: any): any
			local record = World.Datastore[key]
			if record ~= nil and record.Locked then
				return nil
			end
			local data = if record ~= nil then deepCopy(record.Data) else deepCopy(template)
			World.Datastore[key] = { Data = deepCopy(data), Locked = true }
			local profile: any = {
				Data = data,
				LastSavedData = deepCopy(data),
				Key = key,
				Active = true,
				OnSessionEnd = newSignal(false),
			}
			local function persist(self: any)
				World.Datastore[key] = { Data = deepCopy(self.Data), Locked = self.Active }
				self.LastSavedData = deepCopy(self.Data)
			end
			function profile.IsActive(self: any): boolean
				return self.Active
			end
			function profile.Reconcile(self: any)
				reconcile(self.Data, template)
			end
			function profile.AddUserId(_self: any, _userId: number) end
			function profile.Save(self: any)
				if self.Active then
					persist(self)
				end
			end
			function profile.EndSession(self: any)
				if self.Active then
					self.Active = false
					persist(self)
					World.Datastore[key].Locked = false
					self.OnSessionEnd:Fire()
				end
			end
			return profile
		end
		store.Mock = store
		return store
	end,
}

-- =====================================================================
-- Jogadores e controle do teste
-- =====================================================================

local function friendKey(a: number, b: number): string
	return math.min(a, b) .. "-" .. math.max(a, b)
end

function World.SetFriends(userIdA: number, userIdB: number, value: boolean?)
	World.Friends[friendKey(userIdA, userIdB)] = if value == false then nil else true
end

function World.AddPlayer(spec: { UserId: number, Name: string?, AccountAge: number? }): any
	local player: any = {
		UserId = spec.UserId,
		Name = spec.Name or ("Player" .. spec.UserId),
		AccountAge = spec.AccountAge or 100,
		Parent = Players,
	}
	function player.IsFriendsWithAsync(_self: any, userId: number): boolean
		return World.Friends[friendKey(spec.UserId, userId)] == true
	end
	function player.Kick(self: any, message: string?)
		table.insert(World.Kicks, { Player = self, Message = message })
	end
	table.insert(playerList, player)
	playersData.PlayerAdded:Fire(player)
	return player
end

function World.RemovePlayer(player: any)
	playersData.PlayerRemoving:Fire(player)
	local index = table.find(playerList, player)
	if index ~= nil then
		table.remove(playerList, index)
	end
	player.Parent = nil
end

local function findRemote(name: string): any
	local folder = ReplicatedStorage:FindFirstChild("PSLRemotes")
	assert(folder ~= nil, "pasta de Remotes inexistente (NetworkService.Init não rodou)")
	local remote = folder:FindFirstChild(name)
	assert(remote ~= nil, "Remote inexistente: " .. name)
	return remote
end

-- Chama um Request como o cliente faria e devolve a resposta (avança o relógio virtual se o handler esperar).
function World.Invoke(player: any, name: string, payload: any): any
	local remote = findRemote(name)
	local finished = false
	local response: any = nil
	task.spawn(function()
		response = remote.OnServerInvoke(player, payload)
		finished = true
	end)
	local guard = 0
	while not finished and guard < 4000 do
		World.Step(0.05)
		guard += 1
	end
	assert(finished, "Request não terminou: " .. name)
	return response
end

-- Dispara um ClientEvent como o cliente faria.
function World.Fire(player: any, name: string, payload: any)
	findRemote(name).OnServerEvent:Fire(player, payload)
end

function World.SentTo(player: any, eventName: string): { any }
	local list = {}
	for _, entry in World.Sent do
		if entry.Player == player and entry.Name == eventName then
			table.insert(list, entry.Payload)
		end
	end
	return list
end

-- Simula o encerramento do servidor (BindToClose) e devolve quando as callbacks terminarem.
function World.Close()
	local pending = #World.CloseCallbacks
	local done = 0
	for _, callback in World.CloseCallbacks do
		task.spawn(function()
			callback()
			done += 1
		end)
	end
	local guard = 0
	while done < pending and guard < 2000 do
		World.Step(0.1)
		guard += 1
	end
end

return World
