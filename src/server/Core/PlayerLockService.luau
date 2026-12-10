--!strict
--[[
	PlayerLockService.luau — Mutex por jogador (anti-dupe em ações assíncronas).

	- RunLocked: ocupado => Fail("Busy"); erro dentro de fn => Fail("Internal"); o lock é SEMPRE liberado.
	- RunLockedPair: trava min(UserId) -> max(UserId). Como o Luau é cooperativo e a checagem + tomada dos
	  dois locks acontece sem yield, não existe deadlock; a ordem fixa documenta e protege o contrato.
	- Estado limpo no PlayerRemoving.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ServiceTypes = require("../ServiceTypes")

local trove = Trove.new()

-- Player -> token do detentor atual. O token impede que um release atrasado libere um lock novo.
local locks: { [Player]: number } = {}
local nextToken = 0

local function isLocked(player: Player): boolean
	return locks[player] ~= nil
end

local function release(player: Player, token: number)
	if locks[player] == token then
		locks[player] = nil
	end
end

local function runProtected<T>(label: string, fn: () -> Types.Response<T>): Types.Response<T>
	local ok, result = xpcall(fn, function(err: unknown)
		return debug.traceback(tostring(err), 2)
	end)
	if not ok then
		warn(`[PlayerLockService] erro em {label}: {tostring(result)}`)
		return NetworkSchema.Fail("Internal", "erro interno")
	end
	return result :: Types.Response<T>
end

local function runLocked<T>(player: Player, fn: () -> Types.Response<T>): Types.Response<T>
	if locks[player] ~= nil then
		return NetworkSchema.Fail("Busy", "outra ação está em andamento")
	end
	nextToken += 1
	local token = nextToken
	locks[player] = token
	local result = runProtected(`RunLocked({player.UserId})`, fn)
	release(player, token)
	return result
end

local function runLockedPair<T>(a: Player, b: Player, fn: () -> Types.Response<T>): Types.Response<T>
	if a == b then
		return NetworkSchema.Fail("InvalidState", "jogadores idênticos")
	end
	local first = a
	local second = b
	if a.UserId > b.UserId then
		first = b
		second = a
	end
	-- Checagem e tomada dos dois locks sem yield: atômico no modelo cooperativo.
	if locks[first] ~= nil or locks[second] ~= nil then
		return NetworkSchema.Fail("Busy", "outra ação está em andamento")
	end
	nextToken += 1
	local tokenFirst = nextToken
	nextToken += 1
	local tokenSecond = nextToken
	locks[first] = tokenFirst
	locks[second] = tokenSecond
	local result = runProtected(`RunLockedPair({first.UserId},{second.UserId})`, fn)
	release(second, tokenSecond)
	release(first, tokenFirst)
	return result
end

local PlayerLockService = {
	Init = function() end,
	Start = function()
		trove:Connect(Players.PlayerRemoving, function(player: Player)
			locks[player] = nil
		end)
	end,
	RunLocked = runLocked,
	RunLockedPair = runLockedPair,
	IsLocked = isLocked,
}

local api: ServiceTypes.PlayerLockServiceApi = PlayerLockService
return api
