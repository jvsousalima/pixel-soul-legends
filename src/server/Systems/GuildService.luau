--!strict
--[[
	GuildService.luau — Guildas: criação, membros, papéis, missões semanais, Guild Boss diário e Loja (Agente 2, Wave 3).

	Persistência (DataStore "Guilds_v1", GameConstants.Guild.StoreName)
	- Chaves: "g:<GuildId>" (registro: membros, papéis, missões da semana, HP do chefe do dia), "n:<nome>" e "t:<tag>"
	  (reserva de unicidade, case-insensitive) e "dir" (diretório para busca). TODA mutação usa UpdateAsync lendo o
	  registro atual do store (cross-server); o cache local (GuildCatalog.ViewCacheSeconds) serve só para exibição.
	- Backend injetável. Padrão: DataStore real; se a API estiver indisponível (Studio sem API Services) cai num
	  FALLBACK EM MEMÓRIA deste servidor com o mesmo contrato. Escritas usam pcall + retry.
	- Semana = floor(os.time()/WeekSeconds) e dia = floor(os.time()/86400): missões e HP do chefe viram por relógio
	  global, nunca por memória do servidor (reiniciar/VIP Server não reseta nada).

	Anti-abuso (tudo no PERFIL, nunca só na guilda)
	- Guild.LeftAt (cooldown de reentrada), Guild.BossDayKey/BossEntriesUsed (entradas do Guild Boss por dia: sair e
	  entrar em outra guilda NÃO dá segunda entrada), Guild.MissionClaims (1 resgate por missão e semana),
	  Guild.WeeklyContribution (teto semanal de ouro doado por jogador).
	- Papéis verificados no servidor em cada ação; ação negada chama AntiAbuseService.RecordInvalidState.

	Economia
	- Criar guilda: sink de GameConstants.Guild.CreateCostGold (tudo-ou-nada: reservas/registro no store primeiro,
	  TrySpend dentro do lock; qualquer falha desfaz o store). Doar ouro: sink que vira pontos (1 a cada
	  ContributionGoldPerPoint). Loja troca pontos por BoundGems, Crest Soulbound e título único.

	Texto
	- Nome/tag: formato + lista de bloqueio (GuildCatalog) + TextService:FilterStringAsync (o texto filtrado precisa ser
	  idêntico ao original). Em Studio vale só formato + lista; em produção, falha do filtro = NotReady (nunca aceita
	  texto sem filtrar).

	Eventos
	- GuildUpdate (GuildView?; nil = saiu/foi expulso) a todos os membros online DESTE servidor após cada mudança e a
	  cada GuildCatalog.RefreshSeconds (releitura cross-server). GuildInviteReceived (GuildSummary) ao convidado.
	- O badge JoinGuild é avaliado pela varredura periódica do BadgeAwardService (Profile.Guild.GuildId ~= "").
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local GuildCatalog = require("@game/ReplicatedStorage/Shared/Constants/GuildCatalog")
local RaidCatalog = require("@game/ReplicatedStorage/Shared/Constants/RaidCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local PlayerLockService = require("../Core/PlayerLockService") :: ServiceTypes.PlayerLockServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi
local EventSender = require("./EventSender")
local CombatEngine = require("./CombatEngine")
local TeamService = require("./TeamService")

-- Dependência explícita permitida (mesmo domínio de itens): concessão de Crest dentro do lock do jogador.
type ProgressionApi = {
	GrantCrest: (
		player: Player,
		crestId: string,
		source: Types.AcquisitionSource,
		options: { ForceSoulbound: boolean?, PaidOrigin: boolean?, Rng: Random? }?
	) -> (string?, Types.ErrorCode?),
}
local ProgressionService = require("./ProgressionService") :: ProgressionApi

local G = GameConstants.Guild
local BOSS = GuildCatalog.Boss
local LOCK_RETRY_ATTEMPTS = 12
local LOCK_RETRY_SECONDS = 0.25
local MAX_BATTLE_TICKS = math.ceil(G.BossTimeLimitSeconds / GameConstants.Combat.TickSeconds)
		* GameConstants.Combat.MaxStepsPerTick
	+ 200
local DIRECTORY_KEY = "dir"
local STORE_RETRIES = 3
local PROBE_ATTEMPTS = 3
local CLAIM_GRACE_SECONDS = 120 -- reserva de nome/tag só pode ser tomada depois disto
local MAX_OPS = 200
local VIEW_CACHE_LIMIT = 64

-- =====================================================================
-- Tipos
-- =====================================================================

type Failure = { Code: Types.ErrorCode, Message: string }

type MemberRecord = {
	UserId: number,
	Name: string,
	Role: Types.GuildRole,
	JoinedAt: number,
	WeeklyContribution: number, -- ouro doado na semana
	WeekWins: number, -- vitórias contadas na missão da semana
}

type GuildRecord = {
	Id: string,
	Name: string,
	Tag: string,
	Open: boolean,
	CreatedAt: number,
	Disbanded: boolean,
	Members: { [string]: MemberRecord },
	WeekId: number,
	Progress: { [string]: number }, -- MissionId -> progresso agregado da semana
	BossDayKey: number,
	BossHp: number,
	BossDamage: { [string]: number }, -- UserId -> dano creditado hoje
	BossDefeated: boolean,
	-- Operações já aplicadas (idempotência de UpdateAsync repetido após timeout): opId -> resultado.
	Ops: { [string]: { At: number, Value: number } },
}

type DirectoryEntry = { Id: string, Name: string, Tag: string, Count: number, Open: boolean }

-- Contrato do armazenamento. Update aplica `transform` atomicamente (nil = cancela) e devolve se o store respondeu.
export type Backend = {
	Name: string,
	Update: (key: string, transform: (old: any) -> any) -> boolean,
	Get: (key: string) -> (boolean, any),
	Remove: (key: string) -> boolean,
}

-- (ok, texto filtrado). ok = false: o filtro falhou (produção recusa).
export type TextFilter = (text: string, player: Player) -> (boolean, string?)

type Invite = { Summary: Types.GuildSummary, ExpiresAt: number }

type WinBuffer = { Player: Player, GuildId: string, Count: number, OpId: string? }

type BossRun = {
	Player: Player,
	UserId: number,
	BattleId: string,
	GuildId: string,
	DayKey: number,
	Pending: number, -- dano dos aliados ainda não creditado
	Credited: number, -- dano creditado (teto por entrada)
	Settled: boolean, -- pontos/estatísticas aplicados ao perfil
	Finished: boolean,
	Summary: CombatEngine.BattleSummary?,
}

type Ctx = { Rec: GuildRecord, Me: MemberRecord, Profile: Types.ProfileData }

-- =====================================================================
-- Estado do módulo
-- =====================================================================

local trove = Trove.new()
local backend: Backend? = nil
local textFilter: TextFilter? = nil
local viewCache: { [string]: { Record: GuildRecord, At: number } } = {}
local invites: { [Player]: { [string]: Invite } } = {}
local winBuffers: { [Player]: WinBuffer } = {}
local winRetries: { WinBuffer } = {} -- envios que o store não confirmou (mesmo OpId no retry)
local opCounter = 0
local bossRuns: { [Player]: BossRun } = {}
local bossByBattle: { [string]: BossRun } = {}
local idRandom = Random.new()
local started = false

local GuildService = {}

-- =====================================================================
-- Utilidades
-- =====================================================================

local function fail(code: Types.ErrorCode, message: string): Failure
	return { Code = code, Message = message }
end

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

local function isBusy<T>(response: Types.Response<T>): boolean
	return not response.Ok and response.Error == "Busy"
end

local function runLockedWithRetry<T>(player: Player, fn: () -> Types.Response<T>): Types.Response<T>
	local response = PlayerLockService.RunLocked(player, fn)
	local attempts = 1
	while isBusy(response) and attempts < LOCK_RETRY_ATTEMPTS and player.Parent ~= nil do
		task.wait(LOCK_RETRY_SECONDS)
		response = PlayerLockService.RunLocked(player, fn)
		attempts += 1
	end
	return response
end

local function rankOf(role: Types.GuildRole): number
	if role == "Leader" then
		return 1
	elseif role == "Officer" then
		return 2
	end
	return 3
end

local function memberCount(rec: GuildRecord): number
	local count = 0
	for _ in rec.Members do
		count += 1
	end
	return count
end

local function officerCount(rec: GuildRecord): number
	local count = 0
	for _, member in rec.Members do
		if member.Role == "Officer" then
			count += 1
		end
	end
	return count
end

local function guildKey(guildId: string): string
	return "g:" .. guildId
end

local function summaryOf(rec: GuildRecord): Types.GuildSummary
	return {
		GuildId = rec.Id,
		Name = rec.Name,
		Tag = rec.Tag,
		MemberCount = memberCount(rec),
		MaxMembers = G.MaxMembers,
		Open = rec.Open,
	}
end

-- Vira semana/dia do registro (por relógio global). Mutável: chamar só em cópias ou dentro do transform.
local function rollRecord(rec: GuildRecord, now: number)
	local weekId = GuildCatalog.WeekId(now)
	if rec.WeekId ~= weekId then
		rec.WeekId = weekId
		rec.Progress = {}
		for _, member in rec.Members do
			member.WeeklyContribution = 0
			member.WeekWins = 0
		end
	end
	local dayKey = GuildCatalog.DayKey(now)
	if rec.BossDayKey ~= dayKey then
		rec.BossDayKey = dayKey
		rec.BossHp = G.BossMaxHp
		rec.BossDamage = {}
		rec.BossDefeated = false
	end
end

-- =====================================================================
-- Backends (DataStore real com retry e fallback em memória)
-- =====================================================================

local function createMemoryBackend(): Backend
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

local function createDataStoreBackend(): Backend?
	local dataStore: any = nil
	-- Sonda: em Studio sem API Services falha na 1ª tentativa; em produção tenta de novo antes de desistir.
	local attempts = if RunService:IsStudio() then 1 else PROBE_ATTEMPTS
	for index = 1, attempts do
		local ok = pcall(function()
			local store = game:GetService("DataStoreService"):GetDataStore(G.StoreName) :: any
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

-- Backend "indisponível": toda operação devolve falha e os handlers respondem NotReady (nunca grava em memória).
local unavailableBackend: Backend = {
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
}

-- Fallback em memória SOMENTE em Studio. Em produção, sonda falha = NotReady (e tenta de novo na próxima operação).
local function getBackend(): Backend
	if backend ~= nil then
		return backend
	end
	local created = createDataStoreBackend()
	if backend ~= nil then
		return backend
	end
	if created ~= nil then
		backend = created
		return created
	end
	if RunService:IsStudio() then
		warn("[GuildService] DataStore indisponível no Studio: usando fallback em memória (guildas locais).")
		local memory = createMemoryBackend()
		backend = memory
		return memory
	end
	warn("[GuildService] DataStore indisponível em produção: guildas respondem NotReady até a API voltar.")
	return unavailableBackend
end

-- =====================================================================
-- Acesso ao registro
-- =====================================================================

local function cacheRecord(rec: GuildRecord)
	local count = 0
	for _ in viewCache do
		count += 1
	end
	if count >= VIEW_CACHE_LIMIT then
		viewCache = {}
	end
	viewCache[rec.Id] = { Record = deepCopy(rec), At = os.clock() }
end

-- (alcançou o store, registro). Registro nil = inexistente/dissolvida. A cópia devolvida já está virada para hoje.
local function readGuild(guildId: string, allowCache: boolean): (boolean, GuildRecord?)
	if allowCache then
		local cached = viewCache[guildId]
		if cached ~= nil and os.clock() - cached.At < GuildCatalog.ViewCacheSeconds then
			local copy = deepCopy(cached.Record) :: GuildRecord
			rollRecord(copy, os.time())
			return true, copy
		end
	end
	local reached, value = getBackend().Get(guildKey(guildId))
	if not reached then
		return false, nil
	end
	if type(value) ~= "table" or (value :: GuildRecord).Disbanded == true then
		viewCache[guildId] = nil
		return true, nil
	end
	local rec = value :: GuildRecord
	cacheRecord(rec)
	rollRecord(rec, os.time())
	return true, rec
end

-- Aplica `fn` ao registro ATUAL do store (UpdateAsync). fn não pode dar yield; devolve Failure? (nil = aplica).
-- Retorna (alcançou o store, falha, registro novo).
local function pruneOps(rec: GuildRecord, now: number)
	local count = 0
	for _ in rec.Ops do
		count += 1
	end
	if count <= MAX_OPS then
		return
	end
	for id, op in rec.Ops do
		if op.At < now - 2 * 86400 then
			rec.Ops[id] = nil
			count -= 1
		end
	end
	while count > MAX_OPS do
		local oldestId: string? = nil
		local oldestAt = math.huge
		for id, op in rec.Ops do
			if op.At < oldestAt then
				oldestAt = op.At
				oldestId = id
			end
		end
		if oldestId == nil then
			break
		end
		rec.Ops[oldestId] = nil
		count -= 1
	end
end

-- Aplica `fn` ao registro ATUAL do store (UpdateAsync). fn não pode dar yield; devolve Failure? (nil = aplica).
-- opId: se já consta em rec.Ops (UpdateAsync repetido após timeout que na verdade gravou), NADA é reaplicado e o
-- valor guardado volta como 4º retorno; opValue (avaliado depois de fn) é o que fica guardado.
-- Retorna (alcançou o store, falha, registro novo, valor de uma operação repetida).
local function mutateGuild(
	guildId: string,
	fn: (rec: GuildRecord, now: number) -> Failure?,
	opId: string?,
	opValue: (() -> number)?
): (boolean, Failure?, GuildRecord?, number?)
	local state: { Failure: Failure?, Result: GuildRecord?, Prior: number? } =
		{ Failure = nil, Result = nil, Prior = nil }
	local reached = getBackend().Update(guildKey(guildId), function(old: any): any
		state.Failure = nil
		state.Result = nil
		state.Prior = nil
		if type(old) ~= "table" or (old :: GuildRecord).Disbanded == true then
			state.Failure = fail("NotFound", "guilda inexistente")
			return nil
		end
		local rec = old :: GuildRecord
		local now = os.time()
		rollRecord(rec, now)
		if rec.Ops == nil then
			rec.Ops = {}
		end
		if opId ~= nil then
			local prior = rec.Ops[opId]
			if prior ~= nil then
				state.Prior = prior.Value
				state.Result = rec
				return rec
			end
		end
		local failure = fn(rec, now)
		if failure ~= nil then
			state.Failure = failure
			return nil
		end
		if opId ~= nil then
			rec.Ops[opId] = { At = now, Value = if opValue ~= nil then opValue() else 0 }
			pruneOps(rec, now)
		end
		state.Result = rec
		return rec
	end)
	if not reached then
		return false, fail("NotReady", "armazenamento de guildas indisponível"), nil, nil
	end
	local result = state.Result
	if result ~= nil then
		cacheRecord(result)
	end
	return true, state.Failure, result, state.Prior
end

local function updateDirectory(rec: GuildRecord)
	getBackend().Update(DIRECTORY_KEY, function(old: any): any
		local dir: { Guilds: { [string]: DirectoryEntry } }
		if type(old) == "table" and type((old :: any).Guilds) == "table" then
			dir = old :: any
		else
			dir = { Guilds = {} }
		end
		if rec.Disbanded then
			dir.Guilds[rec.Id] = nil
		else
			dir.Guilds[rec.Id] = {
				Id = rec.Id,
				Name = rec.Name,
				Tag = rec.Tag,
				Count = memberCount(rec),
				Open = rec.Open,
			}
		end
		return dir
	end)
end

-- Remove uma reserva de nome/tag SOMENTE se ainda pertence a `guildId` (nunca apaga a de outra guilda).
local function releaseKey(key: string, guildId: string)
	local b = getBackend()
	local ok, value = b.Get(key)
	if ok and type(value) == "table" and (value :: any).GuildId == guildId then
		b.Remove(key)
	end
end

-- Remove do store o registro, as reservas de nome/tag e a entrada no diretório.
local function purgeGuild(rec: GuildRecord)
	local b = getBackend()
	releaseKey("n:" .. GuildCatalog.NameKey(rec.Name), rec.Id)
	releaseKey("t:" .. GuildCatalog.TagKey(rec.Tag), rec.Id)
	b.Remove(guildKey(rec.Id))
	viewCache[rec.Id] = nil
	rec.Disbanded = true
	updateDirectory(rec)
end

-- Reserva uma chave de unicidade. Reservas órfãs (guilda que nunca foi criada) são reaproveitadas.
-- Retorna (alcançou o store, reservou).
local function claimKey(key: string, guildId: string): (boolean, boolean)
	local b = getBackend()
	local takeoverOf: string? = nil
	for _ = 1, 2 do
		local state: { Claimed: boolean, Blocker: string?, BlockerAt: number } =
			{ Claimed = false, Blocker = nil, BlockerAt = 0 }
		local reached = b.Update(key, function(old: any): any
			state.Claimed = false
			state.Blocker = nil
			if type(old) == "table" and type((old :: any).GuildId) == "string" then
				local owner = (old :: any).GuildId :: string
				local claimedAt = if type((old :: any).ClaimedAt) == "number"
					then (old :: any).ClaimedAt :: number
					else 0
				state.BlockerAt = claimedAt
				-- Takeover só de reserva velha (a guilda dona nunca foi criada): evita a corrida entre servidores.
				local stale = os.time() - claimedAt >= CLAIM_GRACE_SECONDS
				if owner ~= guildId and not (owner == takeoverOf and stale) then
					state.Blocker = owner
					return nil
				end
			end
			state.Claimed = true
			return { GuildId = guildId, ClaimedAt = os.time() }
		end)
		if not reached then
			return false, false
		end
		if state.Claimed then
			return true, true
		end
		local blocker = state.Blocker
		if blocker == nil then
			return true, false
		end
		local okGet, owner = b.Get(guildKey(blocker))
		if not okGet then
			return false, false
		end
		if type(owner) == "table" and (owner :: GuildRecord).Disbanded ~= true then
			return true, false
		end
		if os.time() - state.BlockerAt < CLAIM_GRACE_SECONDS then
			return true, false -- o criador ainda pode estar gravando o registro
		end
		takeoverOf = blocker
	end
	return true, false
end

local function newGuildId(): string
	return string.format("G%d%05d", os.time(), idRandom:NextInteger(0, 99999))
end

-- =====================================================================
-- Texto
-- =====================================================================

local function defaultTextFilter(text: string, player: Player): (boolean, string?)
	if RunService:IsStudio() then
		return true, text
	end
	local ok, result = pcall(function(): string
		local filtered = game:GetService("TextService")
			:FilterStringAsync(text, player.UserId, Enum.TextFilterContext.PublicChat)
		return filtered:GetNonChatStringForBroadcastAsync()
	end)
	if ok and type(result) == "string" then
		return true, result
	end
	return false, nil
end

-- nil = aprovado. O texto filtrado precisa ser idêntico ao original (qualquer alteração = reprovado).
local function filterFailure(text: string, player: Player, what: string): Failure?
	local filter: TextFilter = textFilter or defaultTextFilter
	local ok, filtered = filter(text, player)
	if not ok or filtered == nil then
		return fail("NotReady", "filtro de texto indisponível, tente novamente em instantes")
	end
	if filtered ~= text then
		return fail("InvalidPayload", `{what} não permitido`)
	end
	return nil
end

-- =====================================================================
-- Perfil: vínculo com a guilda
-- =====================================================================

local function setMembership(profile: Types.ProfileData, guildId: string, now: number)
	profile.Guild.GuildId = guildId
	profile.Guild.JoinedAt = now
end

local function clearMembership(profile: Types.ProfileData, now: number)
	profile.Guild.GuildId = ""
	profile.Guild.JoinedAt = 0
	profile.Guild.LeftAt = now
end

local function rollProfileWeek(profile: Types.ProfileData, now: number)
	local weekId = GuildCatalog.WeekId(now)
	if profile.Guild.ContributionWeekId ~= weekId then
		profile.Guild.ContributionWeekId = weekId
		profile.Guild.WeeklyContribution = 0
	end
end

local function rollProfileBossDay(profile: Types.ProfileData, now: number)
	local dayKey = GuildCatalog.DayKey(now)
	if profile.Guild.BossDayKey ~= dayKey then
		profile.Guild.BossDayKey = dayKey
		profile.Guild.BossEntriesUsed = 0
	end
end

-- =====================================================================
-- Visões
-- =====================================================================

local function buildView(rec: GuildRecord, player: Player, profile: Types.ProfileData): Types.GuildView
	local uidKey = tostring(player.UserId)
	local mine = rec.Members[uidKey]
	local members: { Types.GuildMemberView } = {}
	for _, member in rec.Members do
		table.insert(members, {
			UserId = member.UserId,
			Name = member.Name,
			Role = member.Role,
			WeeklyContribution = member.WeeklyContribution,
			JoinedAt = member.JoinedAt,
			Online = Players:GetPlayerByUserId(member.UserId) ~= nil,
		})
	end
	table.sort(members, function(a: Types.GuildMemberView, b: Types.GuildMemberView): boolean
		if rankOf(a.Role) ~= rankOf(b.Role) then
			return rankOf(a.Role) < rankOf(b.Role)
		end
		if a.JoinedAt ~= b.JoinedAt then
			return a.JoinedAt < b.JoinedAt
		end
		return a.UserId < b.UserId
	end)

	local missions: { Types.GuildMissionView } = {}
	for _, mission in GuildCatalog.Missions do
		table.insert(missions, {
			Id = mission.Id,
			Name = mission.Name,
			Description = mission.Description,
			Target = mission.Target,
			Progress = math.min(mission.Target, math.floor(rec.Progress[mission.Id] or 0)),
			Claimed = profile.Guild.MissionClaims[mission.Id] == rec.WeekId,
			Reward = mission.Reward,
		})
	end

	local entriesLeft = G.BossEntriesPerDay
	if profile.Guild.BossDayKey == rec.BossDayKey then
		entriesLeft = math.max(0, G.BossEntriesPerDay - profile.Guild.BossEntriesUsed)
	end
	if rec.BossHp <= 0 then
		entriesLeft = 0
	end

	local shop: { Types.GuildShopItemView } = {}
	for _, item in GuildCatalog.ShopItems do
		local owned = item.CosmeticTitleId ~= nil and profile.Titles.Owned[item.CosmeticTitleId] == true
		table.insert(shop, {
			Id = item.Id,
			Name = item.Name,
			Description = item.Description,
			Cost = item.Cost,
			Reward = item.Reward,
			CrestId = item.CrestId,
			CosmeticTitleId = item.CosmeticTitleId,
			Owned = owned,
		})
	end

	return {
		GuildId = rec.Id,
		Name = rec.Name,
		Tag = rec.Tag,
		Open = rec.Open,
		CreatedAt = rec.CreatedAt,
		MemberCount = #members,
		MaxMembers = G.MaxMembers,
		MyRole = if mine ~= nil then mine.Role else "Member",
		Members = members,
		MyPoints = profile.Guild.Points,
		WeekId = rec.WeekId,
		Missions = missions,
		Boss = {
			Name = BOSS.Name,
			MaxHp = G.BossMaxHp,
			Hp = math.max(0, math.floor(rec.BossHp)),
			MyDamage = math.floor(rec.BossDamage[uidKey] or 0),
			EntriesLeft = entriesLeft,
			DayKey = rec.BossDayKey,
		},
		Shop = shop,
	}
end

local function sendUpdate(player: Player, view: Types.GuildView?)
	EventSender.Send(player, "GuildUpdate", view)
end

local function pruneInvites(player: Player): { [string]: Invite }
	local list = invites[player]
	if list == nil then
		return {}
	end
	local now = os.time()
	for guildId, invite in list do
		if invite.ExpiresAt <= now then
			list[guildId] = nil
		end
	end
	if next(list) == nil then
		invites[player] = nil
		return {}
	end
	return list
end

-- O jogador não consta mais na guilda (expulso em outro servidor, guilda dissolvida): limpa o vínculo no perfil.
local function reconcileRemoved(player: Player, guildId: string, retry: boolean)
	local function run(): Types.Response<boolean>
		local profile = DataService.GetProfile(player)
		if profile == nil or profile.Guild.GuildId ~= guildId then
			return NetworkSchema.Ok(false)
		end
		clearMembership(profile, os.time())
		return NetworkSchema.Ok(true)
	end
	local response = if retry then runLockedWithRetry(player, run) else PlayerLockService.RunLocked(player, run)
	if response.Ok and response.Data then
		sendUpdate(player, nil)
		NetworkService.Notify(player, "Info", "GuildRemoved", "Você não faz mais parte da guilda.")
	end
end

-- Envia a visão atualizada a cada membro online deste servidor.
local function broadcast(rec: GuildRecord)
	for _, player in Players:GetPlayers() do
		local profile = DataService.GetProfile(player)
		if profile ~= nil and profile.Guild.GuildId == rec.Id then
			if rec.Members[tostring(player.UserId)] ~= nil then
				sendUpdate(player, buildView(rec, player, profile))
			else
				task.spawn(reconcileRemoved, player, rec.Id, false)
			end
		end
	end
end

local function respond<T>(failure: Failure): Types.Response<T>
	return NetworkSchema.Fail(failure.Code, failure.Message)
end

local function denied<T>(player: Player, reason: string, message: string): Types.Response<T>
	AntiAbuseService.RecordInvalidState(player, reason)
	return NetworkSchema.Fail("RequirementNotMet", message)
end

-- Perfil + registro ATUAL do store + membro. Em falha a Response já está pronta.
local function loadContext(player: Player): (Failure?, Ctx?)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return fail("NotReady", "perfil não carregado"), nil
	end
	local guildId = profile.Guild.GuildId
	if guildId == "" then
		AntiAbuseService.RecordInvalidState(player, "Guild:NoGuild")
		return fail("InvalidState", "você não está em uma guilda"), nil
	end
	local reached, rec = readGuild(guildId, false)
	local current = DataService.GetProfile(player)
	if current == nil then
		return fail("NotReady", "perfil não carregado"), nil
	end
	if current.Guild.GuildId ~= guildId then
		return fail("InvalidState", "o estado da guilda mudou"), nil
	end
	if not reached then
		return fail("NotReady", "guildas indisponíveis no momento"), nil
	end
	local me = if rec ~= nil then rec.Members[tostring(player.UserId)] else nil
	if rec == nil or me == nil then
		clearMembership(current, os.time())
		sendUpdate(player, nil)
		return fail("InvalidState", "você não faz mais parte dessa guilda"), nil
	end
	return nil, { Rec = rec, Me = me, Profile = current }
end

-- =====================================================================
-- Busca
-- =====================================================================

local function searchDirectory(query: string): (boolean, { Types.GuildSummary })
	local reached, dir = getBackend().Get(DIRECTORY_KEY)
	local results: { Types.GuildSummary } = {}
	if not reached then
		return false, results
	end
	local entries: { DirectoryEntry } = {}
	if type(dir) == "table" and type((dir :: any).Guilds) == "table" then
		for _, entry in (dir :: any).Guilds :: { [string]: DirectoryEntry } do
			table.insert(entries, entry)
		end
	end
	local cleaned = string.gsub(string.lower(query), "[^%w ]", "")
	local key = GuildCatalog.NameKey(cleaned)
	local filtered: { DirectoryEntry } = {}
	for _, entry in entries do
		if key == "" then
			if entry.Open and entry.Count < G.MaxMembers then
				table.insert(filtered, entry)
			end
		else
			local nameKey = GuildCatalog.NameKey(entry.Name)
			local tagKey = GuildCatalog.TagKey(entry.Tag)
			if string.sub(nameKey, 1, #key) == key or string.sub(tagKey, 1, #key) == key then
				table.insert(filtered, entry)
			end
		end
	end
	table.sort(filtered, function(a: DirectoryEntry, b: DirectoryEntry): boolean
		if a.Count ~= b.Count then
			return a.Count > b.Count
		end
		return a.Name < b.Name
	end)
	for index = 1, math.min(#filtered, G.MaxSearchResults) do
		local entry = filtered[index]
		table.insert(results, {
			GuildId = entry.Id,
			Name = entry.Name,
			Tag = entry.Tag,
			MemberCount = entry.Count,
			MaxMembers = G.MaxMembers,
			Open = entry.Open,
		})
	end
	return true, results
end

-- =====================================================================
-- Handlers: leitura
-- =====================================================================

local function handleGetGuild(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.GuildOverview>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local guildId = profile.Guild.GuildId
	local view: Types.GuildView? = nil
	if guildId ~= "" then
		local reached, rec = readGuild(guildId, true)
		local current = DataService.GetProfile(player)
		if current == nil then
			return NetworkSchema.Fail("NotReady", "perfil não carregado")
		end
		if reached and rec ~= nil and rec.Members[tostring(player.UserId)] ~= nil then
			view = buildView(rec, player, current)
		elseif reached then
			task.spawn(reconcileRemoved, player, guildId, true)
		end
		profile = current
	end
	local suggestions: { Types.GuildSummary } = {}
	if view == nil and guildId == "" then
		local _, found = searchDirectory("")
		suggestions = found
	end
	local pending: { Types.GuildSummary } = {}
	for _, invite in pruneInvites(player) do
		table.insert(pending, invite.Summary)
	end
	table.sort(pending, function(a: Types.GuildSummary, b: Types.GuildSummary): boolean
		return a.GuildId < b.GuildId
	end)
	return NetworkSchema.Ok({
		MyGuild = view,
		CreateCostGold = G.CreateCostGold,
		Search = suggestions,
		PendingInvites = pending,
	})
end

local function handleSearch(
	_player: Player,
	request: NetworkSchema.SearchGuildsRequest
): Types.Response<NetworkSchema.GuildSearchResult>
	local reached, results = searchDirectory(request.Query)
	if not reached then
		return NetworkSchema.Fail("NotReady", "busca indisponível no momento")
	end
	return NetworkSchema.Ok({ Guilds = results })
end

-- =====================================================================
-- Handlers: criar, entrar, sair
-- =====================================================================

local function handleCreate(player: Player, request: NetworkSchema.CreateGuildRequest): Types.Response<Types.GuildView>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if profile.Account.Level < GuildCatalog.MinAccountLevel then
		return NetworkSchema.Fail("RequirementNotMet", `guildas exigem conta nível {GuildCatalog.MinAccountLevel}`)
	end
	if profile.Guild.GuildId ~= "" then
		AntiAbuseService.RecordInvalidState(player, "CreateGuild:AlreadyInGuild")
		return NetworkSchema.Fail("InvalidState", "você já está em uma guilda")
	end
	local costs: { Types.CurrencyCost } = { { Currency = "Gold", Amount = G.CreateCostGold } }
	if not EconomyService.CanAfford(player, costs) then
		return NetworkSchema.Fail("InsufficientFunds", `criar uma guilda custa {G.CreateCostGold} de ouro`)
	end
	local name, nameReason = GuildCatalog.ValidateName(request.Name)
	if name == nil then
		return NetworkSchema.Fail("InvalidPayload", nameReason or "nome inválido")
	end
	local tag, tagReason = GuildCatalog.ValidateTag(request.Tag)
	if tag == nil then
		return NetworkSchema.Fail("InvalidPayload", tagReason or "tag inválida")
	end
	local nameFailure = filterFailure(name, player, "nome")
	if nameFailure ~= nil then
		return respond(nameFailure)
	end
	local tagFailure = filterFailure(tag, player, "tag")
	if tagFailure ~= nil then
		return respond(tagFailure)
	end

	-- Reserva nome e tag, depois cria o registro. Qualquer falha libera tudo (o ouro ainda não foi cobrado).
	local guildId = newGuildId()
	local nameKey = "n:" .. GuildCatalog.NameKey(name)
	local tagKey = "t:" .. GuildCatalog.TagKey(tag)
	local b = getBackend()
	local reachedName, claimedName = claimKey(nameKey, guildId)
	if not reachedName then
		return NetworkSchema.Fail("NotReady", "armazenamento de guildas indisponível")
	end
	if not claimedName then
		return NetworkSchema.Fail("Duplicate", "já existe uma guilda com esse nome")
	end
	local reachedTag, claimedTag = claimKey(tagKey, guildId)
	if not reachedTag or not claimedTag then
		releaseKey(nameKey, guildId)
		if not reachedTag then
			return NetworkSchema.Fail("NotReady", "armazenamento de guildas indisponível")
		end
		return NetworkSchema.Fail("Duplicate", "já existe uma guilda com essa tag")
	end

	local now = os.time()
	local record: GuildRecord = {
		Id = guildId,
		Name = name,
		Tag = tag,
		Open = false,
		CreatedAt = now,
		Disbanded = false,
		Members = {
			[tostring(player.UserId)] = {
				UserId = player.UserId,
				Name = player.Name,
				Role = "Leader",
				JoinedAt = now,
				WeeklyContribution = 0,
				WeekWins = 0,
			},
		},
		WeekId = GuildCatalog.WeekId(now),
		Progress = {},
		BossDayKey = GuildCatalog.DayKey(now),
		BossHp = G.BossMaxHp,
		BossDamage = {},
		BossDefeated = false,
		Ops = {},
	}
	local state: { Created: boolean } = { Created = false }
	local reachedRecord = b.Update(guildKey(guildId), function(old: any): any
		state.Created = false
		if old ~= nil then
			return nil
		end
		state.Created = true
		return deepCopy(record)
	end)
	if not reachedRecord or not state.Created then
		releaseKey(nameKey, guildId)
		releaseKey(tagKey, guildId)
		return NetworkSchema.Fail("NotReady", "não foi possível criar a guilda")
	end

	-- O lock do jogador segurou o saldo durante os yields; revalida o perfil e cobra (tudo-ou-nada).
	local current = DataService.GetProfile(player)
	if current == nil or current.Guild.GuildId ~= "" then
		purgeGuild(record)
		return NetworkSchema.Fail("NotReady", "perfil indisponível")
	end
	if not EconomyService.TrySpend(player, costs, `GuildCreate:{guildId}`) then
		purgeGuild(record)
		return NetworkSchema.Fail("InsufficientFunds", `criar uma guilda custa {G.CreateCostGold} de ouro`)
	end
	setMembership(current, guildId, now)
	rollProfileWeek(current, now)
	cacheRecord(record)
	updateDirectory(record)
	AntiAbuseService.RecordVerifiedAction(player, "CreateGuild")
	local view = buildView(record, player, current)
	sendUpdate(player, view)
	return NetworkSchema.Ok(view)
end

local function performJoin(player: Player, guildId: string, requireOpen: boolean): Types.Response<Types.GuildView>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if profile.Account.Level < GuildCatalog.MinAccountLevel then
		return NetworkSchema.Fail("RequirementNotMet", `guildas exigem conta nível {GuildCatalog.MinAccountLevel}`)
	end
	if profile.Guild.GuildId ~= "" then
		AntiAbuseService.RecordInvalidState(player, "JoinGuild:AlreadyInGuild")
		return NetworkSchema.Fail("InvalidState", "você já está em uma guilda")
	end
	local now = os.time()
	local waitLeft = profile.Guild.LeftAt + G.RejoinCooldownSeconds - now
	if profile.Guild.LeftAt > 0 and waitLeft > 0 then
		return NetworkSchema.Fail("Cooldown", `aguarde {math.ceil(waitLeft / 60)} min para entrar em outra guilda`)
	end
	local uidKey = tostring(player.UserId)
	local reached, failure, rec = mutateGuild(guildId, function(record: GuildRecord, at: number): Failure?
		if record.Members[uidKey] ~= nil then
			return nil -- já consta (queda no meio de uma entrada anterior): vincula de novo, idempotente
		end
		if requireOpen and not record.Open then
			return fail("RequirementNotMet", "esta guilda só aceita convidados")
		end
		if memberCount(record) >= G.MaxMembers then
			return fail("RequirementNotMet", "a guilda está cheia")
		end
		record.Members[uidKey] = {
			UserId = player.UserId,
			Name = player.Name,
			Role = "Member",
			JoinedAt = at,
			WeeklyContribution = 0,
			WeekWins = 0,
		}
		return nil
	end)
	if not reached or failure ~= nil or rec == nil then
		return respond(failure or fail("NotReady", "guildas indisponíveis no momento"))
	end
	local current = DataService.GetProfile(player)
	if current == nil or current.Guild.GuildId ~= "" then
		-- O jogador saiu (ou mudou) durante o yield: desfaz a entrada no registro.
		mutateGuild(guildId, function(record: GuildRecord, _at: number): Failure?
			record.Members[uidKey] = nil
			return nil
		end)
		return NetworkSchema.Fail("NotReady", "perfil indisponível")
	end
	setMembership(current, guildId, now)
	rollProfileWeek(current, now)
	invites[player] = nil
	updateDirectory(rec)
	AntiAbuseService.RecordVerifiedAction(player, "JoinGuild")
	broadcast(rec)
	return NetworkSchema.Ok(buildView(rec, player, current))
end

local function handleJoin(player: Player, request: NetworkSchema.GuildIdRequest): Types.Response<Types.GuildView>
	return performJoin(player, request.GuildId, true)
end

local function handleLeave(
	player: Player,
	_request: NetworkSchema.EmptyRequest
): Types.Response<NetworkSchema.EmptyResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local guildId = profile.Guild.GuildId
	if guildId == "" then
		AntiAbuseService.RecordInvalidState(player, "LeaveGuild:NoGuild")
		return NetworkSchema.Fail("InvalidState", "você não está em uma guilda")
	end
	local uidKey = tostring(player.UserId)
	local reached, failure, rec = mutateGuild(guildId, function(record: GuildRecord, _at: number): Failure?
		local me = record.Members[uidKey]
		if me == nil then
			return nil -- já não consta: só limpa o perfil
		end
		record.Members[uidKey] = nil
		if next(record.Members) == nil then
			record.Disbanded = true
			return nil
		end
		if me.Role == "Leader" then
			-- Sucessão: oficial mais antigo; senão o membro mais antigo.
			local best: MemberRecord? = nil
			for _, candidate in record.Members do
				if
					best == nil
					or rankOf(candidate.Role) < rankOf(best.Role)
					or (
						rankOf(candidate.Role) == rankOf(best.Role)
						and (
							candidate.JoinedAt < best.JoinedAt
							or (candidate.JoinedAt == best.JoinedAt and candidate.UserId < best.UserId)
						)
					)
				then
					best = candidate
				end
			end
			if best ~= nil then
				best.Role = "Leader"
			end
		end
		return nil
	end)
	if not reached then
		return respond(failure or fail("NotReady", "guildas indisponíveis no momento"))
	end
	if failure ~= nil and failure.Code ~= "NotFound" then
		return respond(failure)
	end
	local current = DataService.GetProfile(player)
	if current ~= nil and current.Guild.GuildId == guildId then
		clearMembership(current, os.time())
	end
	winBuffers[player] = nil
	sendUpdate(player, nil)
	if rec ~= nil then
		if rec.Disbanded then
			purgeGuild(rec)
		else
			updateDirectory(rec)
			broadcast(rec)
		end
	end
	AntiAbuseService.RecordVerifiedAction(player, "LeaveGuild")
	return NetworkSchema.Ok({})
end

-- =====================================================================
-- Handlers: convites
-- =====================================================================

local function handleInvite(
	player: Player,
	request: NetworkSchema.InviteToGuildRequest
): Types.Response<NetworkSchema.EmptyResult>
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	if ctx.Me.Role == "Member" then
		return denied(player, "InviteGuild:Role", "apenas o líder e os oficiais podem convidar")
	end
	if request.UserId == player.UserId then
		AntiAbuseService.RecordInvalidState(player, "InviteGuild:Self")
		return NetworkSchema.Fail("InvalidState", "você não pode convidar a si mesmo")
	end
	local target = Players:GetPlayerByUserId(request.UserId)
	local targetProfile = if target ~= nil then DataService.GetProfile(target) else nil
	if target == nil or targetProfile == nil then
		return NetworkSchema.Fail("NotFound", "jogador não está neste servidor")
	end
	if targetProfile.Guild.GuildId ~= "" then
		return NetworkSchema.Fail("InvalidState", "o jogador já está em uma guilda")
	end
	if memberCount(ctx.Rec) >= G.MaxMembers then
		return NetworkSchema.Fail("InvalidState", "a guilda está cheia")
	end
	local pending = pruneInvites(target)
	local count = 0
	for _ in pending do
		count += 1
	end
	if pending[ctx.Rec.Id] == nil and count >= G.MaxPendingInvites then
		return NetworkSchema.Fail("RequirementNotMet", "o jogador tem convites demais pendentes")
	end
	local summary = summaryOf(ctx.Rec)
	local list = invites[target]
	if list == nil then
		list = {}
		invites[target] = list
	end
	list[ctx.Rec.Id] = { Summary = summary, ExpiresAt = os.time() + G.InviteExpirySeconds }
	EventSender.Send(target, "GuildInviteReceived", summary)
	AntiAbuseService.RecordVerifiedAction(player, "InviteToGuild")
	return NetworkSchema.Ok({})
end

local function handleRespondInvite(
	player: Player,
	request: NetworkSchema.RespondGuildInviteRequest
): Types.Response<Types.GuildView?>
	local pending = pruneInvites(player)
	local invite = pending[request.GuildId]
	if invite == nil then
		return NetworkSchema.Fail("Expired", "convite inexistente ou expirado")
	end
	pending[request.GuildId] = nil
	if not request.Accept then
		return NetworkSchema.Ok(nil :: Types.GuildView?)
	end
	local response = performJoin(player, request.GuildId, false)
	if not response.Ok then
		return NetworkSchema.Fail(response.Error, response.Message)
	end
	return NetworkSchema.Ok(response.Data :: Types.GuildView?)
end

-- =====================================================================
-- Handlers: papéis
-- =====================================================================

local function handleSetRole(
	player: Player,
	request: NetworkSchema.SetGuildRoleRequest
): Types.Response<Types.GuildView>
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	if ctx.Me.Role ~= "Leader" then
		return denied(player, "SetGuildRole:Role", "apenas o líder altera cargos")
	end
	local targetKey = tostring(request.UserId)
	local newRole = request.Role
	local reached, mutateFailure, rec = mutateGuild(ctx.Rec.Id, function(record: GuildRecord, _at: number): Failure?
		local actor = record.Members[tostring(player.UserId)]
		if actor == nil or actor.Role ~= "Leader" then
			return fail("RequirementNotMet", "apenas o líder altera cargos")
		end
		local target = record.Members[targetKey]
		if target == nil then
			return fail("NotFound", "membro não encontrado")
		end
		if target.Role == "Leader" then
			return fail("InvalidState", "o cargo do líder não pode ser alterado")
		end
		if newRole == "Officer" and target.Role ~= "Officer" and officerCount(record) >= G.MaxOfficers then
			return fail("RequirementNotMet", `a guilda já tem {G.MaxOfficers} oficiais`)
		end
		target.Role = if newRole == "Officer" then "Officer" else "Member"
		return nil
	end)
	if not reached or mutateFailure ~= nil or rec == nil then
		if mutateFailure ~= nil and mutateFailure.Code == "RequirementNotMet" then
			AntiAbuseService.RecordInvalidState(player, "SetGuildRole:Rejected")
		end
		return respond(mutateFailure or fail("NotReady", "guildas indisponíveis no momento"))
	end
	broadcast(rec)
	AntiAbuseService.RecordVerifiedAction(player, "SetGuildRole")
	return NetworkSchema.Ok(buildView(rec, player, ctx.Profile))
end

local function handleKick(player: Player, request: NetworkSchema.KickRaidMemberRequest): Types.Response<Types.GuildView>
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	if ctx.Me.Role == "Member" then
		return denied(player, "KickGuildMember:Role", "apenas o líder e os oficiais expulsam membros")
	end
	if request.UserId == player.UserId then
		AntiAbuseService.RecordInvalidState(player, "KickGuildMember:Self")
		return NetworkSchema.Fail("InvalidState", "você não pode expulsar a si mesmo")
	end
	local targetKey = tostring(request.UserId)
	local actorKey = tostring(player.UserId)
	local reached, mutateFailure, rec = mutateGuild(ctx.Rec.Id, function(record: GuildRecord, _at: number): Failure?
		local actor = record.Members[actorKey]
		if actor == nil or actor.Role == "Member" then
			return fail("RequirementNotMet", "sem permissão para expulsar")
		end
		local target = record.Members[targetKey]
		if target == nil then
			return fail("NotFound", "membro não encontrado")
		end
		if target.Role == "Leader" then
			return fail("RequirementNotMet", "o líder não pode ser expulso")
		end
		if actor.Role == "Officer" and target.Role ~= "Member" then
			return fail("RequirementNotMet", "oficiais só expulsam membros comuns")
		end
		record.Members[targetKey] = nil
		return nil
	end)
	if not reached or mutateFailure ~= nil or rec == nil then
		if mutateFailure ~= nil and mutateFailure.Code == "RequirementNotMet" then
			AntiAbuseService.RecordInvalidState(player, "KickGuildMember:Rejected")
		end
		return respond(mutateFailure or fail("NotReady", "guildas indisponíveis no momento"))
	end
	local target = Players:GetPlayerByUserId(request.UserId)
	if target ~= nil then
		winBuffers[target] = nil
		task.spawn(reconcileRemoved, target, rec.Id, true) -- fora do lock do kicker
	end
	updateDirectory(rec)
	broadcast(rec)
	AntiAbuseService.RecordVerifiedAction(player, "KickGuildMember")
	return NetworkSchema.Ok(buildView(rec, player, ctx.Profile))
end

local function handleSetOpen(
	player: Player,
	request: NetworkSchema.SetGuildOpenRequest
): Types.Response<Types.GuildView>
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	if ctx.Me.Role ~= "Leader" then
		return denied(player, "SetGuildOpen:Role", "apenas o líder define se a guilda é aberta")
	end
	local actorKey = tostring(player.UserId)
	local reached, mutateFailure, rec = mutateGuild(ctx.Rec.Id, function(record: GuildRecord, _at: number): Failure?
		local actor = record.Members[actorKey]
		if actor == nil or actor.Role ~= "Leader" then
			return fail("RequirementNotMet", "apenas o líder define se a guilda é aberta")
		end
		record.Open = request.Open
		return nil
	end)
	if not reached or mutateFailure ~= nil or rec == nil then
		return respond(mutateFailure or fail("NotReady", "guildas indisponíveis no momento"))
	end
	updateDirectory(rec)
	broadcast(rec)
	return NetworkSchema.Ok(buildView(rec, player, ctx.Profile))
end

-- =====================================================================
-- Handlers: contribuição, missões, loja
-- =====================================================================

local function handleContribute(
	player: Player,
	request: NetworkSchema.ContributeGuildRequest
): Types.Response<Types.GuildView>
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	local profile = ctx.Profile
	local now = os.time()
	rollProfileWeek(profile, now)
	local room = GuildCatalog.WeeklyGoldCapPerMember - profile.Guild.WeeklyContribution
	local points = GuildCatalog.PointsForGold(math.min(request.Gold, room))
	if points <= 0 then
		return NetworkSchema.Fail("Cooldown", "limite semanal de doação atingido")
	end
	local spend = points * G.ContributionGoldPerPoint
	local costs: { Types.CurrencyCost } = { { Currency = "Gold", Amount = spend } }
	if not EconomyService.CanAfford(player, costs) then
		return NetworkSchema.Fail("InsufficientFunds", "ouro insuficiente")
	end
	-- Cobra ANTES de creditar (tudo-ou-nada); se o store falhar, devolve o ouro.
	if not EconomyService.TrySpend(player, costs, `GuildContribute:{ctx.Rec.Id}`) then
		return NetworkSchema.Fail("InsufficientFunds", "ouro insuficiente")
	end
	local memberKey = tostring(player.UserId)
	local reached, mutateFailure, rec = mutateGuild(ctx.Rec.Id, function(record: GuildRecord, _at: number): Failure?
		local member = record.Members[memberKey]
		if member == nil then
			return fail("InvalidState", "você não faz mais parte dessa guilda")
		end
		member.WeeklyContribution += spend
		record.Progress.donate_gold = (record.Progress.donate_gold or 0) + spend
		return nil
	end, `c:{player.UserId}:{request.TxId}`)
	local current = DataService.GetProfile(player)
	if not reached or mutateFailure ~= nil or rec == nil then
		if current ~= nil then
			EconomyService.Grant(player, { Gold = spend }, {
				Source = "Quest",
				Reason = `GuildContributeRefund:{ctx.Rec.Id}`,
				ApplyBoosts = false,
				ShowPopup = false,
			})
		end
		return respond(mutateFailure or fail("NotReady", "guildas indisponíveis no momento"))
	end
	if current ~= nil then
		current.Guild.WeeklyContribution += spend
		current.Guild.Points += points
	end
	broadcast(rec)
	AntiAbuseService.RecordVerifiedAction(player, "ContributeGuild")
	local latest = current or profile
	return NetworkSchema.Ok(buildView(rec, player, latest))
end

local function handleClaimMission(
	player: Player,
	request: NetworkSchema.ClaimGuildMissionRequest
): Types.Response<Types.RewardBundle>
	local mission = GuildCatalog.MissionById[request.MissionId]
	if mission == nil then
		return NetworkSchema.Fail("NotFound", "missão inexistente")
	end
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	local profile = ctx.Profile
	local weekId = ctx.Rec.WeekId
	if profile.Guild.MissionClaims[mission.Id] == weekId then
		return NetworkSchema.Fail("AlreadyClaimed", "missão já resgatada nesta semana")
	end
	if (ctx.Rec.Progress[mission.Id] or 0) < mission.Target then
		return NetworkSchema.Fail("RequirementNotMet", "a guilda ainda não concluiu esta missão")
	end
	-- Anti free-rider/alt: só quem contribuiu na semana (ouro, vitórias ou dano no chefe) ou já era membro antes dela.
	local me = ctx.Me
	local contributed = me.WeeklyContribution > 0
		or me.WeekWins > 0
		or (ctx.Rec.BossDamage[tostring(player.UserId)] or 0) > 0
		or me.JoinedAt < weekId * G.WeekSeconds
	if not contributed then
		return NetworkSchema.Fail("RequirementNotMet", "contribua com a guilda nesta semana para resgatar")
	end
	-- Marca ANTES de conceder: nenhuma segunda chamada paga de novo.
	profile.Guild.MissionClaims[mission.Id] = weekId
	profile.Guild.Points += mission.Points
	local result = EconomyService.Grant(player, mission.Reward, {
		Source = "Quest",
		Reason = `GuildMission:{mission.Id}:{weekId}`,
		ApplyBoosts = false,
		ShowPopup = true,
	})
	AntiAbuseService.RecordVerifiedAction(player, "ClaimGuildMission")
	sendUpdate(player, buildView(ctx.Rec, player, profile))
	return NetworkSchema.Ok(result.Granted)
end

local function handleBuy(
	player: Player,
	request: NetworkSchema.BuyGuildShopItemRequest
): Types.Response<Types.GuildView>
	local item = GuildCatalog.ShopById[request.ItemId]
	if item == nil then
		return NetworkSchema.Fail("NotFound", "item inexistente")
	end
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	local profile = ctx.Profile
	if profile.Guild.Points < item.Cost then
		return NetworkSchema.Fail("InsufficientFunds", "pontos de contribuição insuficientes")
	end
	local titleId = item.CosmeticTitleId
	if titleId ~= nil and profile.Titles.Owned[titleId] == true then
		return NetworkSchema.Fail("AlreadyClaimed", "você já possui este título")
	end
	-- Teto semanal por item (BoundGems): MissionClaims["shop:<id>"] = weekId * 100 + compras na semana.
	local limitKey = "shop:" .. item.Id
	local boughtThisWeek = 0
	if item.WeeklyLimit ~= nil then
		local stored = profile.Guild.MissionClaims[limitKey] or 0
		if math.floor(stored / 100) == ctx.Rec.WeekId then
			boughtThisWeek = stored % 100
		end
		if boughtThisWeek >= item.WeeklyLimit then
			return NetworkSchema.Fail("Cooldown", "limite semanal de compras deste item atingido")
		end
	end
	-- Tudo-ou-nada: o passo que pode falhar (Crest / inventário cheio) vem primeiro; só então cobra e concede o resto.
	if item.CrestId ~= nil then
		local uid, errorCode = ProgressionService.GrantCrest(player, item.CrestId, "Quest", { ForceSoulbound = true })
		if uid == nil then
			local code: Types.ErrorCode = "Internal"
			if errorCode ~= nil then
				code = errorCode :: Types.ErrorCode
			end
			return NetworkSchema.Fail(code, "não foi possível entregar o item")
		end
	end
	profile.Guild.Points -= item.Cost
	if item.WeeklyLimit ~= nil then
		profile.Guild.MissionClaims[limitKey] = ctx.Rec.WeekId * 100 + boughtThisWeek + 1
	end
	if item.Reward ~= nil then
		EconomyService.Grant(player, item.Reward, {
			Source = "Quest",
			Reason = `GuildShop:{item.Id}`,
			ApplyBoosts = false,
			ShowPopup = true,
		})
	end
	if titleId ~= nil then
		EconomyService.Grant(player, { TitleId = titleId }, {
			Source = "Quest",
			Reason = `GuildShop:{item.Id}`,
			ApplyBoosts = false,
			ShowPopup = false,
		})
	end
	AntiAbuseService.RecordVerifiedAction(player, "BuyGuildShopItem")
	local view = buildView(ctx.Rec, player, profile)
	sendUpdate(player, view)
	return NetworkSchema.Ok(view)
end

-- =====================================================================
-- Vitórias (missão semanal): buffer local, envio em lote
-- =====================================================================

local function sendWins(entry: WinBuffer): boolean
	opCounter += 1
	local opId = entry.OpId or `w:{entry.Player.UserId}:{game.JobId}:{os.time()}:{opCounter}`
	entry.OpId = opId
	local memberKey = tostring(entry.Player.UserId)
	local count = entry.Count
	local reached = mutateGuild(entry.GuildId, function(record: GuildRecord, _at: number): Failure?
		local member = record.Members[memberKey]
		if member == nil then
			return fail("InvalidState", "não é membro")
		end
		local added = math.min(count, math.max(0, GuildCatalog.MaxWinsPerMemberPerWeek - member.WeekWins))
		member.WeekWins += added
		record.Progress.win_battles = (record.Progress.win_battles or 0) + added
		return nil
	end, opId)
	return reached
end

local function flushWins(player: Player)
	local buffer = winBuffers[player]
	winBuffers[player] = nil
	if buffer == nil or buffer.Count <= 0 then
		return
	end
	if not sendWins(buffer) then
		-- Store indisponível: guarda para reenviar com o MESMO opId (nada se perde nem conta em dobro).
		table.insert(winRetries, buffer)
	end
end

local function flushAllWins()
	local retries = winRetries
	winRetries = {}
	for _, entry in retries do
		if not sendWins(entry) then
			table.insert(winRetries, entry)
		end
	end
	local list: { Player } = {}
	for player in winBuffers do
		table.insert(list, player)
	end
	for _, player in list do
		flushWins(player)
	end
end

local function onBattleEnded(player: Player, result: ServiceTypes.BattleResult)
	if not result.Victory or (result.Mode ~= "Story" and result.Mode ~= "Infinite") then
		return
	end
	local profile = DataService.GetProfile(player)
	if profile == nil or profile.Guild.GuildId == "" then
		return
	end
	local guildId = profile.Guild.GuildId
	local buffer = winBuffers[player]
	if buffer ~= nil and buffer.GuildId ~= guildId then
		task.spawn(flushWins, player) -- limpa o buffer antigo antes do primeiro yield
		buffer = winBuffers[player]
	end
	if buffer == nil then
		winBuffers[player] = { Player = player, GuildId = guildId, Count = 1, OpId = nil }
	else
		buffer.Count += 1
	end
end

-- =====================================================================
-- Guild Boss
-- =====================================================================

-- Pontos e estatísticas no perfil (idempotente via Settled). Sem yield.
local function settleRun(run: BossRun)
	if run.Settled then
		return
	end
	run.Settled = true
	local amount = math.floor(math.clamp(run.Pending, 0, BOSS.MaxCreditPerEntry))
	if run.Pending ~= run.Pending then
		amount = 0
	end
	run.Credited = amount
	run.Pending = 0
	local profile = DataService.GetProfile(run.Player)
	if profile == nil then
		return
	end
	local summary = run.Summary
	if summary ~= nil then
		profile.Stats.UltimatesUsed += summary.UltimatesUsed
		profile.Stats.InterruptsLanded += summary.InterruptsLanded
		DataService.PushSection(run.Player, "Stats")
	end
end

local function flushBossDamage(run: BossRun)
	local credited = run.Credited
	if credited <= 0 then
		return
	end
	local memberKey = tostring(run.UserId)
	local state: { Killed: boolean, Applied: number } = { Killed = false, Applied = 0 }
	local reached, failure, rec, prior = mutateGuild(
		run.GuildId,
		function(record: GuildRecord, _at: number): Failure?
			state.Killed = false
			state.Applied = 0
			if record.Members[memberKey] == nil then
				return fail("InvalidState", "não é membro")
			end
			if record.BossDayKey ~= run.DayKey then
				return fail("Expired", "o Guild Boss do dia já virou")
			end
			local before = record.BossHp
			local maxForMember = BOSS.MaxCreditPerEntry * G.BossEntriesPerDay
			local already = record.BossDamage[memberKey] or 0
			local applied = math.max(0, math.min(credited, before, maxForMember - already))
			record.BossHp = before - applied
			record.BossDamage[memberKey] = already + applied
			local progress = (record.Progress.boss_damage or 0) + applied
			if before > 0 and record.BossHp <= 0 then
				state.Killed = true
				record.BossDefeated = true
				progress += math.floor(G.BossMaxHp * BOSS.DefeatMissionBonusFraction)
			end
			record.Progress.boss_damage = progress
			state.Applied = applied
			return nil
		end,
		`b:{run.BattleId}`,
		function(): number
			return state.Applied
		end
	)
	if not reached then
		warn(`[GuildService] dano do Guild Boss não pôde ser gravado: {failure and failure.Message or "store"}`)
		return
	end
	if rec == nil then
		return
	end
	local applied = if prior ~= nil then prior else state.Applied
	-- Pontos sobre o dano REALMENTE aplicado (0 se o chefe já morreu ou o dia virou).
	local scorer = DataService.GetProfile(run.Player)
	if scorer ~= nil and applied > 0 then
		scorer.Guild.Points += GuildCatalog.BossPoints(applied)
	end
	if state.Killed and run.Player.Parent ~= nil then
		runLockedWithRetry(run.Player, function(): Types.Response<boolean>
			local profile = DataService.GetProfile(run.Player)
			if profile ~= nil then
				EconomyService.Grant(run.Player, BOSS.DefeatBonusReward, {
					Source = "Quest",
					Reason = `GuildBossKill:{run.GuildId}:{run.DayKey}`,
					ApplyBoosts = false,
					ShowPopup = true,
				})
				profile.Guild.Points += BOSS.DefeatBonusPoints
				NetworkService.Notify(run.Player, "Success", "GuildBossDefeated", "Você derrotou o Guild Boss!")
			end
			return NetworkSchema.Ok(true)
		end)
	end
	broadcast(rec)
end

local function finishRun(run: BossRun, summary: CombatEngine.BattleSummary?)
	if run.Finished then
		return
	end
	run.Finished = true
	if summary ~= nil then
		run.Summary = summary
	end
	bossRuns[run.Player] = nil
	bossByBattle[run.BattleId] = nil
	local player = run.Player
	if not run.Settled then
		if player.Parent ~= nil and DataService.GetProfile(player) ~= nil then
			runLockedWithRetry(player, function(): Types.Response<boolean>
				settleRun(run)
				return NetworkSchema.Ok(true)
			end)
		end
		settleRun(run)
	end
	if summary ~= nil then
		CombatEngine.FinalizeBattle(run.BattleId, {}, 0)
	end
	flushBossDamage(run)
	if player.Parent ~= nil then
		local result: ServiceTypes.BattleResult = {
			StageId = `guild_boss:{run.BattleId}`,
			Mode = "GuildBoss",
			Victory = summary ~= nil and summary.Victory == true,
			Stars = 0,
			FirstClear = false,
			UltimatesUsed = if summary ~= nil then summary.UltimatesUsed else 0,
			InterruptsLanded = if summary ~= nil then summary.InterruptsLanded else 0,
			DurationTicks = if summary ~= nil then summary.DurationTicks else 0,
		}
		GameEvents.BattleEnded:Fire(player, result)
	end
end

local function handleAttackBoss(
	player: Player,
	_request: NetworkSchema.TxOnlyRequest
): Types.Response<Types.BattleStartPacket>
	local failure, ctx = loadContext(player)
	if failure ~= nil or ctx == nil then
		return respond(failure or fail("Internal", "contexto indisponível"))
	end
	local rec = ctx.Rec
	local profile = ctx.Profile
	local now = os.time()
	if rec.BossHp <= 0 then
		return NetworkSchema.Fail("InvalidState", "o Guild Boss já foi derrotado hoje")
	end
	if bossRuns[player] ~= nil or CombatEngine.GetBattleId(player) ~= nil then
		AntiAbuseService.RecordInvalidState(player, "AttackGuildBoss:Busy")
		return NetworkSchema.Fail("Busy", "já existe uma batalha em andamento")
	end
	rollProfileBossDay(profile, now)
	if profile.Guild.BossEntriesUsed >= G.BossEntriesPerDay then
		return NetworkSchema.Fail("Cooldown", "você já usou suas entradas de hoje no Guild Boss")
	end
	local team = TeamService.BuildCombatants(player)
	if team == nil then
		return NetworkSchema.Fail("RequirementNotMet", "monte um time com pelo menos um herói")
	end
	local boss = RaidCatalog.BuildBossSetup(BOSS.RaidTemplateId, BOSS.Difficulty, 1, nil)
	boss.Stats.MaxHp = G.BossMaxHp
	local speed = math.clamp(math.floor(profile.Settings.BattleSpeed), 1, MonetizationService.GetMaxBattleSpeed(player))
	local run: BossRun = {
		Player = player,
		UserId = player.UserId,
		BattleId = "",
		GuildId = rec.Id,
		DayKey = rec.BossDayKey,
		Pending = 0,
		Credited = 0,
		Settled = false,
		Finished = false,
		Summary = nil,
	}
	local params: CombatEngine.BattleParams = {
		StageId = `guild_boss:{rec.Id}:{rec.BossDayKey}`,
		ArenaThemeId = BOSS.ArenaThemeId,
		Allies = team.Allies,
		Waves = { { boss } },
		Speed = speed,
		AutoBattle = profile.Settings.AutoBattle,
		IsEndless = false,
		DummyResetTicks = 0,
		Seed = nil,
		External = {
			OnFinished = function(summary: CombatEngine.BattleSummary)
				task.spawn(finishRun, run, summary)
			end,
			OnAllyDamage = function(_battleId: string, damage: number)
				if damage == damage and damage > 0 and damage < math.huge then
					run.Pending += damage
				end
			end,
		},
		MaxTicks = MAX_BATTLE_TICKS,
		BossTuning = RaidCatalog.Phase1Tuning(BOSS.RaidTemplateId),
	}
	local battleId: string?, errorCode: Types.ErrorCode? = CombatEngine.CreateBattle(player, params)
	if battleId == nil then
		return NetworkSchema.Fail(errorCode or "Internal", "não foi possível iniciar a batalha")
	end
	local packet = CombatEngine.GetStartPacket(battleId)
	if packet == nil then
		CombatEngine.Stop(battleId, "Error")
		return NetworkSchema.Fail("Internal", "batalha sem pacote inicial")
	end
	-- A entrada é consumida AGORA (no perfil): desconectar, perder ou trocar de guilda não devolve a entrada.
	profile.Guild.BossEntriesUsed += 1
	run.BattleId = battleId
	bossRuns[player] = run
	bossByBattle[battleId] = run
	-- O chefe local já nasce com o dano que os outros membros causaram hoje.
	local dealt = G.BossMaxHp - rec.BossHp
	if dealt > 0 then
		CombatEngine.ApplyExternalBossDamage(battleId, dealt)
	end
	AntiAbuseService.RecordVerifiedAction(player, "AttackGuildBoss")
	return NetworkSchema.Ok(packet)
end

local function onBattleStopped(_player: Player, battleId: string, _reason: string)
	local run = bossByBattle[battleId]
	if run == nil then
		return
	end
	task.spawn(finishRun, run, nil)
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

local function hasGuild(player: Player): string?
	local profile = DataService.GetProfile(player)
	if profile ~= nil and profile.Guild.GuildId ~= "" then
		return profile.Guild.GuildId
	end
	return nil
end

-- Releitura cross-server: membros expulsos/guilda dissolvida em outro servidor, HP do chefe, missões.
local function refreshOnce()
	local groups: { [string]: { Player } } = {}
	for _, player in Players:GetPlayers() do
		local guildId = hasGuild(player)
		if guildId ~= nil then
			local list = groups[guildId]
			if list == nil then
				list = {}
				groups[guildId] = list
			end
			table.insert(list, player)
		end
	end
	for guildId, list in groups do
		local reached, rec = readGuild(guildId, false)
		if reached then
			if rec ~= nil then
				broadcast(rec)
			else
				for _, player in list do
					task.spawn(reconcileRemoved, player, guildId, false)
				end
			end
		end
	end
end

local function onProfileLoaded(player: Player, profile: Types.ProfileData)
	local guildId = profile.Guild.GuildId
	if guildId == "" then
		return
	end
	task.spawn(function()
		local reached, rec = readGuild(guildId, false)
		if reached and (rec == nil or rec.Members[tostring(player.UserId)] == nil) then
			reconcileRemoved(player, guildId, true)
		end
	end)
end

local function settleLeaving(player: Player)
	local run = bossRuns[player]
	if run ~= nil then
		settleRun(run)
	end
end

function GuildService.Init() end

function GuildService.Start()
	if started then
		return
	end
	started = true
	CombatEngine.Start()
	task.spawn(getBackend)

	NetworkService.HandleRequest(NetworkSchema.Requests.GetGuild, { UsePlayerLock = false }, handleGetGuild)
	NetworkService.HandleRequest(NetworkSchema.Requests.SearchGuilds, { UsePlayerLock = false }, handleSearch)
	NetworkService.HandleRequest(NetworkSchema.Requests.CreateGuild, { UsePlayerLock = true }, handleCreate)
	NetworkService.HandleRequest(NetworkSchema.Requests.JoinGuild, { UsePlayerLock = true }, handleJoin)
	NetworkService.HandleRequest(NetworkSchema.Requests.InviteToGuild, { UsePlayerLock = true }, handleInvite)
	NetworkService.HandleRequest(
		NetworkSchema.Requests.RespondGuildInvite,
		{ UsePlayerLock = true },
		handleRespondInvite
	)
	NetworkService.HandleRequest(NetworkSchema.Requests.LeaveGuild, { UsePlayerLock = true }, handleLeave)
	NetworkService.HandleRequest(NetworkSchema.Requests.SetGuildRole, { UsePlayerLock = true }, handleSetRole)
	NetworkService.HandleRequest(NetworkSchema.Requests.KickGuildMember, { UsePlayerLock = true }, handleKick)
	NetworkService.HandleRequest(NetworkSchema.Requests.SetGuildOpen, { UsePlayerLock = true }, handleSetOpen)
	NetworkService.HandleRequest(NetworkSchema.Requests.ContributeGuild, { UsePlayerLock = true }, handleContribute)
	NetworkService.HandleRequest(NetworkSchema.Requests.ClaimGuildMission, { UsePlayerLock = true }, handleClaimMission)
	NetworkService.HandleRequest(NetworkSchema.Requests.AttackGuildBoss, { UsePlayerLock = true }, handleAttackBoss)
	NetworkService.HandleRequest(NetworkSchema.Requests.BuyGuildShopItem, { UsePlayerLock = true }, handleBuy)

	trove:Add(GameEvents.ProfileLoaded:Connect(onProfileLoaded))
	trove:Add(GameEvents.BattleEnded:Connect(onBattleEnded))
	-- Rede de segurança independente da ordem dos PlayerRemoving: o perfil ainda existe quando é liberado.
	trove:Add(GameEvents.ProfileReleasing:Connect(function(player: Player, _profile: Types.ProfileData)
		settleLeaving(player)
	end))
	trove:Add(CombatEngine.BattleStopped:Connect(onBattleStopped))
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		settleLeaving(player)
		invites[player] = nil
		if winBuffers[player] ~= nil then
			task.spawn(flushWins, player)
		end
	end)

	-- Envio em lote das vitórias e releitura cross-server (loops persistentes, limpos pelo Trove).
	trove:Add(task.spawn(function()
		while true do
			task.wait(GuildCatalog.WinFlushSeconds)
			local ok, err = pcall(function(): string?
				flushAllWins()
				return nil
			end)
			if not ok then
				warn(`[GuildService] erro ao enviar vitórias: {tostring(err)}`)
			end
		end
	end))
	trove:Add(task.spawn(function()
		while true do
			task.wait(GuildCatalog.RefreshSeconds)
			local ok, err = pcall(function(): string?
				refreshOnce()
				return nil
			end)
			if not ok then
				warn(`[GuildService] erro na releitura de guildas: {tostring(err)}`)
			end
		end
	end))
	game:BindToClose(function()
		flushAllWins()
		local runs: { BossRun } = {}
		for _, run in bossRuns do
			table.insert(runs, run)
		end
		for _, run in runs do
			if not run.Finished then
				run.Finished = true
				bossRuns[run.Player] = nil
				bossByBattle[run.BattleId] = nil
				settleRun(run)
				flushBossDamage(run)
			end
		end
	end)
end

-- Libera conexões, loops e estado (encerramento/testes).
function GuildService.Destroy()
	trove:Clean()
	started = false
	invites = {}
	winBuffers = {}
	winRetries = {}
	bossRuns = {}
	bossByBattle = {}
	viewCache = {}
end

-- Troca o armazenamento (nil = resolve de novo: DataStore real ou fallback em memória). Teste/operação.
function GuildService.SetBackend(newBackend: Backend?)
	backend = newBackend
	viewCache = {}
end

function GuildService.GetBackendName(): string
	return getBackend().Name
end

-- Troca o filtro de texto (nil = TextService real). Teste/operação.
function GuildService.SetTextFilter(filter: TextFilter?)
	textFilter = filter
end

-- Envia agora as vitórias acumuladas ao store (teste/encerramento).
function GuildService.FlushWins()
	flushAllWins()
end

-- Registro atual do store (para testes/monitoramento); nil se inexistente.
function GuildService.ReadGuild(guildId: string): any
	local _, rec = readGuild(guildId, false)
	return rec
end

local service: ServiceTypes.Service = GuildService
assert(service ~= nil, "GuildService não cumpre Service")

return GuildService
