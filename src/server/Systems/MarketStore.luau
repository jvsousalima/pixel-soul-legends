--!strict
--[[
	MarketStore.luau — Backends de armazenamento do TradeService/AuctionHouseService (Agente 2, Wave 4B).

	- Durable: DataStore com UpdateAsync (escrow durável, auditoria). Fallback em memória SOMENTE no Studio;
	  em produção sem API, o backend "Unavailable" recusa tudo (os serviços respondem NotReady, nunca aceitam).
	- Index: MemoryStoreService (SortedMap por preço/data/vencimento + HashMap por id). Mesmo fallback só-Studio.
	  O índice é apenas uma dica de busca: a fonte de verdade é o registro durável de escrow.
]]

local RunService = game:GetService("RunService")

local MarketStore = {}

export type Durable = {
	Name: string,
	Update: (key: string, transform: (old: any) -> any) -> boolean,
	Get: (key: string) -> (boolean, any),
	Remove: (key: string) -> boolean,
}

export type RangeItem = { Id: string, Value: any, SortKey: number }

export type MapName = "Price" | "Time" | "Due"

export type Index = {
	Name: string,
	Put: (map: MapName, id: string, value: any, sortKey: number, ttlSeconds: number) -> boolean,
	Remove: (map: MapName, id: string) -> boolean,
	-- Itens ordenados por (SortKey, Id), a partir de `after` (exclusivo). (alcançou, itens)
	Range: (map: MapName, descending: boolean, count: number, after: RangeItem?) -> (boolean, { RangeItem }),
	PutHash: (id: string, value: any, ttlSeconds: number) -> boolean,
	GetHash: (id: string) -> (boolean, any),
	RemoveHash: (id: string) -> boolean,
}

local STORE_RETRIES = 3
local PROBE_ATTEMPTS = 3
local MAX_RANGE = 200

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy: { [any]: any } = {}
	for key, entry in value :: { [any]: any } do
		copy[key] = deepCopy(entry)
	end
	return copy
end
MarketStore.DeepCopy = deepCopy

local function attempt(fn: () -> any): (boolean, any)
	for index = 1, STORE_RETRIES do
		local ok, result = pcall(fn)
		if ok then
			return true, result
		end
		if index < STORE_RETRIES then
			task.wait(0.5 * index)
		end
	end
	return false, nil
end

-- ---------------------------------------------------------------------
-- Durable
-- ---------------------------------------------------------------------

function MarketStore.NewMemoryDurable(): Durable
	local data: { [string]: any } = {}
	return {
		Name = "Memory",
		Update = function(key: string, transform: (old: any) -> any): boolean
			local ok, result = pcall(transform, deepCopy(data[key]))
			if not ok then
				return false
			end
			if result ~= nil then
				data[key] = deepCopy(result)
			end
			return true
		end,
		Get = function(key: string): (boolean, any)
			return true, deepCopy(data[key])
		end,
		Remove = function(key: string): boolean
			data[key] = nil
			return true
		end,
	}
end

MarketStore.UnavailableDurable = {
	Name = "Unavailable",
	Update = function(_key: string, _transform: (old: any) -> any): boolean
		return false
	end,
	Get = function(_key: string): (boolean, any)
		return false, nil
	end,
	Remove = function(_key: string): boolean
		return false
	end,
} :: Durable

local function createDataStoreDurable(storeName: string): Durable?
	local dataStore: any = nil
	local attempts = if RunService:IsStudio() then 1 else PROBE_ATTEMPTS
	for index = 1, attempts do
		local ok = pcall(function()
			local store = game:GetService("DataStoreService"):GetDataStore(storeName) :: any
			store:GetAsync("__probe")
			dataStore = store
		end)
		if ok and dataStore ~= nil then
			break
		end
		if index < attempts then
			task.wait(1 * index)
		end
	end
	if dataStore == nil then
		return nil
	end
	return {
		Name = "DataStore",
		Update = function(key: string, transform: (old: any) -> any): boolean
			local ok = attempt(function(): any
				return dataStore:UpdateAsync(key, transform)
			end)
			return ok
		end,
		Get = function(key: string): (boolean, any)
			return attempt(function(): any
				return dataStore:GetAsync(key)
			end)
		end,
		Remove = function(key: string): boolean
			local ok = attempt(function(): any
				return dataStore:RemoveAsync(key)
			end)
			return ok
		end,
	}
end

-- DataStore real; senão memória (SÓ Studio); senão Unavailable.
function MarketStore.ResolveDurable(storeName: string, label: string): Durable
	local created = createDataStoreDurable(storeName)
	if created ~= nil then
		return created
	end
	if RunService:IsStudio() then
		warn(`[{label}] DataStore indisponível no Studio: usando fallback em memória.`)
		return MarketStore.NewMemoryDurable()
	end
	warn(`[{label}] DataStore indisponível em produção: respondendo NotReady até a API voltar.`)
	return MarketStore.UnavailableDurable
end

-- ---------------------------------------------------------------------
-- Index
-- ---------------------------------------------------------------------

function MarketStore.NewMemoryIndex(): Index
	local maps: { [string]: { [string]: { Value: any, SortKey: number, Expires: number } } } = {
		Price = {},
		Time = {},
		Due = {},
	}
	local hash: { [string]: { Value: any, Expires: number } } = {}
	return {
		Name = "Memory",
		Put = function(map: MapName, id: string, value: any, sortKey: number, ttlSeconds: number): boolean
			maps[map][id] = { Value = deepCopy(value), SortKey = sortKey, Expires = os.time() + ttlSeconds }
			return true
		end,
		Remove = function(map: MapName, id: string): boolean
			maps[map][id] = nil
			return true
		end,
		Range = function(map: MapName, descending: boolean, count: number, after: RangeItem?): (boolean, { RangeItem })
			local list: { RangeItem } = {}
			local now = os.time()
			for id, entry in maps[map] do
				if entry.Expires > now then
					table.insert(list, { Id = id, Value = deepCopy(entry.Value), SortKey = entry.SortKey })
				end
			end
			table.sort(list, function(a: RangeItem, b: RangeItem): boolean
				if a.SortKey ~= b.SortKey then
					if descending then
						return a.SortKey > b.SortKey
					end
					return a.SortKey < b.SortKey
				end
				if descending then
					return a.Id > b.Id
				end
				return a.Id < b.Id
			end)
			local result: { RangeItem } = {}
			local started = after == nil
			for _, item in list do
				if not started then
					if item.Id == (after :: RangeItem).Id and item.SortKey == (after :: RangeItem).SortKey then
						started = true
					end
				else
					table.insert(result, item)
					if #result >= math.min(count, MAX_RANGE) then
						break
					end
				end
			end
			return true, result
		end,
		PutHash = function(id: string, value: any, ttlSeconds: number): boolean
			hash[id] = { Value = deepCopy(value), Expires = os.time() + ttlSeconds }
			return true
		end,
		GetHash = function(id: string): (boolean, any)
			local entry = hash[id]
			if entry == nil or entry.Expires <= os.time() then
				return true, nil
			end
			return true, deepCopy(entry.Value)
		end,
		RemoveHash = function(id: string): boolean
			hash[id] = nil
			return true
		end,
	}
end

MarketStore.UnavailableIndex = {
	Name = "Unavailable",
	Put = function(_map: MapName, _id: string, _value: any, _sortKey: number, _ttl: number): boolean
		return false
	end,
	Remove = function(_map: MapName, _id: string): boolean
		return false
	end,
	Range = function(_map: MapName, _descending: boolean, _count: number, _after: RangeItem?): (boolean, { RangeItem })
		return false, {}
	end,
	PutHash = function(_id: string, _value: any, _ttl: number): boolean
		return false
	end,
	GetHash = function(_id: string): (boolean, any)
		return false, nil
	end,
	RemoveHash = function(_id: string): boolean
		return false
	end,
} :: Index

local function createMemoryStoreIndex(prefix: string): Index?
	local sorted: { [string]: any } = {}
	local hashMap: any = nil
	local attempts = if RunService:IsStudio() then 1 else PROBE_ATTEMPTS
	local ready = false
	for index = 1, attempts do
		local ok = pcall(function()
			local service = game:GetService("MemoryStoreService") :: any
			sorted.Price = service:GetSortedMap(prefix .. "_Price")
			sorted.Time = service:GetSortedMap(prefix .. "_Time")
			sorted.Due = service:GetSortedMap(prefix .. "_Due")
			hashMap = service:GetHashMap(prefix .. "_ById")
			hashMap:GetAsync("__probe")
		end)
		if ok and hashMap ~= nil then
			ready = true
			break
		end
		if index < attempts then
			task.wait(1 * index)
		end
	end
	if not ready then
		return nil
	end
	return {
		Name = "MemoryStore",
		Put = function(map: MapName, id: string, value: any, sortKey: number, ttlSeconds: number): boolean
			local ok = attempt(function(): any
				return sorted[map]:SetAsync(id, value, ttlSeconds, sortKey)
			end)
			return ok
		end,
		Remove = function(map: MapName, id: string): boolean
			local ok = attempt(function(): any
				return sorted[map]:RemoveAsync(id)
			end)
			return ok
		end,
		Range = function(map: MapName, descending: boolean, count: number, after: RangeItem?): (boolean, { RangeItem })
			local ok, rows = attempt(function(): any
				local direction = if descending then Enum.SortDirection.Descending else Enum.SortDirection.Ascending
				local bound: any = nil
				if after ~= nil then
					bound = { key = after.Id, sortKey = after.SortKey }
				end
				if descending then
					return sorted[map]:GetRangeAsync(direction, math.min(count, MAX_RANGE), nil, bound)
				end
				return sorted[map]:GetRangeAsync(direction, math.min(count, MAX_RANGE), bound, nil)
			end)
			if not ok then
				return false, {}
			end
			local result: { RangeItem } = {}
			for _, row in rows :: { any } do
				table.insert(result, { Id = row.key, Value = row.value, SortKey = row.sortKey })
			end
			return true, result
		end,
		PutHash = function(id: string, value: any, ttlSeconds: number): boolean
			local ok = attempt(function(): any
				return hashMap:SetAsync(id, value, ttlSeconds)
			end)
			return ok
		end,
		GetHash = function(id: string): (boolean, any)
			return attempt(function(): any
				return hashMap:GetAsync(id)
			end)
		end,
		RemoveHash = function(id: string): boolean
			local ok = attempt(function(): any
				return hashMap:RemoveAsync(id)
			end)
			return ok
		end,
	}
end

function MarketStore.ResolveIndex(prefix: string, label: string): Index
	local created = createMemoryStoreIndex(prefix)
	if created ~= nil then
		return created
	end
	if RunService:IsStudio() then
		warn(`[{label}] MemoryStore indisponível no Studio: usando índice em memória.`)
		return MarketStore.NewMemoryIndex()
	end
	warn(`[{label}] MemoryStore indisponível em produção: respondendo NotReady até a API voltar.`)
	return MarketStore.UnavailableIndex
end

return MarketStore
