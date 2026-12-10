--!strict
--[[
	NetworkService.luau — Remotes, Token Bucket, validação de schema, dedupe de TxId e despacho de handlers.

	Pipeline de um Request:
		Token Bucket (jogador + remote) -> RequiresProfile (NotReady) -> spec.Validate (InvalidPayload)
		-> dedupe de TxId -> PlayerLock (se options.UsePlayerLock) -> pcall(handler)

	Dependências de camada (para evitar require circular):
	- NetworkService só requer PlayerLockService. O DataService injeta SetProfileProbe e o AntiAbuseService
	  injeta SetActivityHooks em seus Start().
	- Os Remotes são criados no Init, então HandleRequest pode ser chamado por qualquer Start() em qualquer ordem.

	Dedupe (ver cabeçalho do NetworkSchema): chave = Name .. ":" .. TxId, com hash do payload validado.
	Só respostas Ok ficam em cache; falhas removem a entrada para que a retentativa reavalie o estado atual.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local PlayerLockService = require("./PlayerLockService")
local ServiceTypes = require("../ServiceTypes")

export type ActivityHooks = {
	RecordVerifiedAction: (player: Player, action: string) -> (),
	RecordInvalidState: (player: Player, reason: string) -> (),
}

type Bucket = {
	Tokens: number,
	UpdatedAt: number,
}

type TxEntry = {
	Hash: string,
	Response: Types.Response<unknown>?,
}

type PlayerState = {
	Buckets: { [string]: Bucket },
	Tx: { [string]: TxEntry },
	TxOrder: { string },
}

type RegisteredRequest = {
	Spec: NetworkSchema.AnySpec,
	Options: ServiceTypes.HandleOptions,
	Handler: (player: Player, request: any) -> Types.Response<unknown>,
}

type ClientEventHandler = (player: Player, payload: any) -> ()

type ClientEventRegistration = {
	Spec: NetworkSchema.AnySpec,
	Handlers: { ClientEventHandler },
}

local NET = GameConstants.Network

local trove = Trove.new()

local requestRemotes: { [string]: RemoteFunction? } = {}
local clientRemotes: { [string]: RemoteEvent? } = {}
local serverRemotes: { [string]: RemoteEvent? } = {}

local requests: { [string]: RegisteredRequest } = {}
local clientEvents: { [string]: ClientEventRegistration } = {}
local playerStates: { [Player]: PlayerState } = {}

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

local profileProbe: (player: Player) -> boolean = function(_player: Player): boolean
	return false
end

local activityHooks: ActivityHooks? = nil

-- =====================================================================
-- Estado por jogador
-- =====================================================================

local function getState(player: Player): PlayerState?
	if player.Parent ~= Players then
		return nil
	end
	local state = playerStates[player]
	if state == nil then
		state = { Buckets = {}, Tx = {}, TxOrder = {} }
		playerStates[player] = state
	end
	return state
end

local function consumeToken(state: PlayerState, spec: NetworkSchema.AnySpec): boolean
	local now = os.clock()
	local bucket = state.Buckets[spec.Name]
	if bucket == nil then
		bucket = { Tokens = spec.RateLimit.Capacity, UpdatedAt = now }
		state.Buckets[spec.Name] = bucket
	end
	local elapsed = math.max(0, now - bucket.UpdatedAt)
	bucket.Tokens = math.min(spec.RateLimit.Capacity, bucket.Tokens + elapsed * spec.RateLimit.RefillPerSecond)
	bucket.UpdatedAt = now
	if bucket.Tokens < 1 then
		return false
	end
	bucket.Tokens -= 1
	return true
end

local function recordInvalid(player: Player, reason: string)
	local hooks = activityHooks
	if hooks ~= nil then
		local failure = protect(function()
			hooks.RecordInvalidState(player, reason)
		end)
		if failure ~= nil then
			warn("[NetworkService] RecordInvalidState falhou: " .. failure)
		end
	end
end

local function recordVerified(player: Player, action: string)
	local hooks = activityHooks
	if hooks ~= nil then
		local failure = protect(function()
			hooks.RecordVerifiedAction(player, action)
		end)
		if failure ~= nil then
			warn("[NetworkService] RecordVerifiedAction falhou: " .. failure)
		end
	end
end

-- =====================================================================
-- Dedupe de TxId
-- =====================================================================

local function extractTxId(validated: unknown): string?
	if type(validated) ~= "table" then
		return nil
	end
	local txId = (validated :: { [string]: unknown }).TxId
	if type(txId) == "string" then
		return txId
	end
	return nil
end

local function forgetTx(state: PlayerState, key: string)
	state.Tx[key] = nil
	local index = table.find(state.TxOrder, key)
	if index ~= nil then
		table.remove(state.TxOrder, index)
	end
end

local function rememberTx(state: PlayerState, key: string, entry: TxEntry)
	state.Tx[key] = entry
	table.insert(state.TxOrder, key)
	while #state.TxOrder > NET.RecentTxIdsPerPlayer do
		local oldest = table.remove(state.TxOrder, 1) :: string
		state.Tx[oldest] = nil
	end
end

-- =====================================================================
-- Pipeline de Requests
-- =====================================================================

local function runHandler(registered: RegisteredRequest, player: Player, validated: unknown): Types.Response<unknown>
	local ok, result = xpcall(registered.Handler, function(err: unknown)
		return debug.traceback(tostring(err), 2)
	end, player, validated)
	if not ok then
		warn(`[NetworkService] erro no handler {registered.Spec.Name} (UserId {player.UserId}): {tostring(result)}`)
		return NetworkSchema.Fail("Internal", "erro interno")
	end
	return result :: Types.Response<unknown>
end

local function processRequest(player: Player, payload: unknown, name: string): Types.Response<unknown>
	local registered = requests[name]
	if registered == nil then
		return NetworkSchema.Fail("NotReady", "serviço indisponível")
	end
	local spec = registered.Spec

	local state = getState(player)
	if state == nil then
		return NetworkSchema.Fail("NotReady", "jogador indisponível")
	end

	if not consumeToken(state, spec) then
		recordInvalid(player, "RateLimited")
		return NetworkSchema.Fail("RateLimited", "muitas requisições")
	end

	if spec.RequiresProfile and not profileProbe(player) then
		return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
	end

	local okValidate, validated, reason = pcall(spec.Validate, payload)
	if not okValidate or validated == nil then
		recordInvalid(player, "InvalidPayload")
		local message = if okValidate and type(reason) == "string" then reason else "payload inválido"
		return NetworkSchema.Fail("InvalidPayload", message)
	end

	local txKey: string? = nil
	local txId = extractTxId(validated)
	if txId ~= nil then
		local key = name .. ":" .. txId
		local okHash, hash = pcall(HttpService.JSONEncode, HttpService, validated)
		if not okHash then
			recordInvalid(player, "InvalidPayload")
			return NetworkSchema.Fail("InvalidPayload", "payload inválido")
		end
		local entry = state.Tx[key]
		if entry ~= nil then
			if entry.Hash ~= hash then
				recordInvalid(player, "DuplicateTxId")
				return NetworkSchema.Fail("Duplicate", "TxId já usado com outro payload")
			end
			local cached = entry.Response
			if cached ~= nil then
				return cached
			end
			return NetworkSchema.Fail("Busy", "requisição em andamento")
		end
		rememberTx(state, key, { Hash = hash, Response = nil })
		txKey = key
	end

	local response: Types.Response<unknown>
	if registered.Options.UsePlayerLock then
		response = PlayerLockService.RunLocked(player, function()
			return runHandler(registered, player, validated)
		end)
	else
		response = runHandler(registered, player, validated)
	end

	if txKey ~= nil then
		local entry = state.Tx[txKey]
		if entry ~= nil then
			if response.Ok then
				entry.Response = response
			else
				forgetTx(state, txKey)
			end
		end
	end

	if response.Ok then
		recordVerified(player, name)
	end
	return response
end

local function invokeRequest(player: Player, payload: unknown, name: string): Types.Response<unknown>
	local ok, result = pcall(processRequest, player, payload, name)
	if not ok then
		warn(`[NetworkService] falha no pipeline de {name}: {tostring(result)}`)
		return NetworkSchema.Fail("Internal", "erro interno")
	end
	return result
end

-- =====================================================================
-- ClientEvents
-- =====================================================================

local function processClientEvent(player: Player, payload: unknown, name: string)
	local registration = clientEvents[name]
	if registration == nil then
		return
	end
	local spec = registration.Spec
	local state = getState(player)
	if state == nil then
		return
	end
	if not consumeToken(state, spec) then
		recordInvalid(player, "RateLimited")
		return
	end
	if spec.RequiresProfile and not profileProbe(player) then
		return
	end
	local okValidate, validated, _reason = pcall(spec.Validate, payload)
	if not okValidate or validated == nil then
		recordInvalid(player, "InvalidPayload")
		return
	end
	for _, handler in table.clone(registration.Handlers) do
		local failure = protect(function()
			handler(player, validated)
		end)
		if failure ~= nil then
			warn(`[NetworkService] erro no ClientEvent {name}: {failure}`)
		end
	end
end

-- =====================================================================
-- API pública
-- =====================================================================

local function handleRequest<Req, Res>(
	spec: NetworkSchema.RequestSpec<Req>,
	options: ServiceTypes.HandleOptions,
	handler: ServiceTypes.RequestHandler<Req, Res>
)
	if requestRemotes[spec.Name] == nil then
		error(`NetworkService.HandleRequest: Request desconhecido '{spec.Name}'`, 2)
	end
	if requests[spec.Name] ~= nil then
		warn(`[NetworkService] handler de {spec.Name} registrado mais de uma vez; o último prevalece`)
	end
	requests[spec.Name] = {
		Spec = (spec :: any) :: NetworkSchema.AnySpec,
		Options = options,
		Handler = (handler :: any) :: (player: Player, request: any) -> Types.Response<unknown>,
	}
end

local function handleClientEvent<T>(spec: NetworkSchema.ClientEventSpec<T>, handler: (player: Player, payload: T) -> ())
	if clientRemotes[spec.Name] == nil then
		error(`NetworkService.HandleClientEvent: ClientEvent desconhecido '{spec.Name}'`, 2)
	end
	local registration = clientEvents[spec.Name]
	if registration == nil then
		registration = {
			Spec = (spec :: any) :: NetworkSchema.AnySpec,
			Handlers = {},
		}
		clientEvents[spec.Name] = registration
	end
	table.insert((registration :: ClientEventRegistration).Handlers, (handler :: any) :: ClientEventHandler)
end

local function fireClient(player: Player, eventName: string, payload: unknown)
	local remote = serverRemotes[eventName]
	if remote == nil then
		warn(`[NetworkService] ServerEvent desconhecido: {eventName}`)
		return
	end
	if player.Parent ~= Players then
		return
	end
	remote:FireClient(player, payload)
end

local function createFolder(): Folder
	local existing = ReplicatedStorage:FindFirstChild(NET.RemoteFolderName)
	if existing ~= nil then
		existing:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = NET.RemoteFolderName
	return folder
end

local function init()
	local folder = createFolder()

	for _, spec in NetworkSchema.ListSpecs() do
		if spec.Kind == "Request" then
			local remote = Instance.new("RemoteFunction")
			remote.Name = spec.Name
			local name = spec.Name
			remote.OnServerInvoke = function(player: Player, payload: unknown): Types.Response<unknown>
				return invokeRequest(player, payload, name)
			end
			remote.Parent = folder
			requestRemotes[name] = remote
		else
			local remote = Instance.new("RemoteEvent")
			remote.Name = spec.Name
			remote.Parent = folder
			clientRemotes[spec.Name] = remote
		end
	end

	for _, spec in NetworkSchema.ServerEvents :: { [string]: NetworkSchema.ServerEventSpec } do
		local remote = Instance.new("RemoteEvent")
		remote.Name = spec.Name
		remote.Parent = folder
		serverRemotes[spec.Name] = remote
	end

	folder.Parent = ReplicatedStorage
	trove:Add(folder)
end

local function start()
	for name, remote in clientRemotes do
		if remote ~= nil then
			local eventName = name
			trove:Connect(remote.OnServerEvent, function(player: Player, payload: unknown)
				processClientEvent(player, payload, eventName)
			end)
		end
	end
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		playerStates[player] = nil
	end)
end

local NetworkService = {
	Init = init,
	Start = start,
	HandleRequest = handleRequest,
	HandleClientEvent = handleClientEvent,
	SendProfileReady = function(player: Player)
		fireClient(player, "ProfileReady", { ServerTime = os.time() })
	end,
	SendProfilePatch = function(player: Player, patch: Types.ProfilePatch)
		fireClient(player, "ProfilePatch", patch)
	end,
	SendSessionUpdate = function(player: Player, view: Types.SessionView)
		fireClient(player, "SessionUpdate", view)
	end,
	SendBattleStart = function(player: Player, packet: Types.BattleStartPacket)
		fireClient(player, "BattleStart", packet)
	end,
	SendCombatTick = function(player: Player, packet: Types.CombatTickPacket)
		fireClient(player, "CombatTick", packet)
	end,
	Notify = function(player: Player, level: Types.NotifyLevel, key: string, text: string)
		local notification: Types.Notification = { Level = level, Key = key, Text = text }
		fireClient(player, "Notify", notification)
	end,
	SendRewardPopup = function(player: Player, popup: Types.RewardPopup)
		fireClient(player, "RewardPopup", popup)
	end,
	SendBadgeAwarded = function(player: Player, payload: NetworkSchema.BadgeAwardedPayload)
		fireClient(player, "BadgeAwarded", payload)
	end,
	-- Injeção (camada): o DataService informa se o perfil do jogador está carregado.
	SetProfileProbe = function(probe: (player: Player) -> boolean)
		profileProbe = probe
	end,
	-- Injeção (camada): o AntiAbuseService recebe sinais de ação verificada / estado inválido.
	SetActivityHooks = function(hooks: ActivityHooks)
		activityHooks = hooks
	end,
}

local _conformance: ServiceTypes.NetworkServiceApi = NetworkService
return NetworkService
