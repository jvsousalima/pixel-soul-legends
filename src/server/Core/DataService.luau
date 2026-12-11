--!strict
--[[
	DataService.luau — Persistência com Session Locking (ProfileStore oficial), migração, Mailbox e
	sincronização do perfil com o cliente.

	Camada: DataService é a base dos demais serviços Core (só requer NetworkService). Dados que vêm de
	serviços "acima" (Policy, VIP, Friend Bonus, Offline, Trust, Private Server) entram por
	SetSessionProviders, chamado no Start() de cada um deles.

	Funções extras (além de ServiceTypes.DataServiceApi):
	- PushSession(player): reenvia o SessionView (ServerEvent SessionUpdate).
	- SetSessionProviders(partial): injeção de provedores de sessão.
	- PrunePurchaseIds(profile): poda ProcessedPurchaseIds (idade + teto, mais antigos primeiro).
	- WaitUntilPurchaseSaved(player, purchaseId, timeoutSeconds): espera o PurchaseId constar no
	  LastSavedData (usado pelo ProcessReceipt antes de devolver PurchaseGranted).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ProfileStoreRaw = require("@game/ServerScriptService/ServerPackages/ProfileStore")
local GameEvents = require("../GameEvents")
local ServiceTypes = require("../ServiceTypes")
local NetworkService = require("./NetworkService")
local PlayerLockService = require("./PlayerLockService")

type ProfileData = Types.ProfileData

-- Recorte estrutural da API do ProfileStore (o módulo é re-exportado por um link do Wally e perde os tipos).
type SignalHandle = { Disconnect: (self: any) -> () }
type Profile = {
	Data: ProfileData,
	LastSavedData: ProfileData,
	IsActive: (self: Profile) -> boolean,
	Reconcile: (self: Profile) -> (),
	EndSession: (self: Profile) -> (),
	AddUserId: (self: Profile, userId: number) -> (),
	Save: (self: Profile) -> (),
	OnSessionEnd: { Connect: (self: any, listener: () -> ()) -> SignalHandle },
}
type ProfileStore = {
	StartSessionAsync: (self: ProfileStore, key: string, params: any) -> Profile?,
	Mock: ProfileStore,
}
type ProfileStoreModule = {
	New: (storeName: string, template: any) -> ProfileStore,
	OnError: {
		Connect: (self: any, listener: (message: string, storeName: string, profileKey: string) -> ()) -> SignalHandle,
	},
}

local ProfileStoreModule = (ProfileStoreRaw :: any) :: ProfileStoreModule

export type SessionProviders = {
	GetPolicy: ((player: Player) -> Types.PolicyView)?,
	GetPrivateServerView: ((player: Player) -> Types.PrivateServerView)?,
	GetFriendBonus: ((player: Player) -> number)?,
	GetFriendsInServer: ((player: Player) -> number)?,
	IsVip: ((player: Player) -> boolean)?,
	IsTradeUnlocked: ((player: Player) -> boolean)?,
	PreviewOffline: ((player: Player) -> Types.OfflinePreview?)?,
	GetMaxBattleSpeed: ((player: Player) -> number)?,
	OwnsGamepass: ((player: Player, key: Types.GamepassKey) -> boolean)?,
}

type LoadedProfile = {
	Profile: Profile,
	Data: ProfileData,
}

local PERSISTENCE = GameConstants.Persistence
local SHUTDOWN_WAIT_SECONDS = 25
local LOCK_WAIT_SECONDS = 5
-- Janelas de farm mais antigas que isto não têm mais efeito e são podadas no login.
local ANTI_FARM_PRUNE_SECONDS = 86400

local trove = Trove.new()

local profileStore: ProfileStore? = nil
local loaded: { [Player]: LoadedProfile } = {}
local loading: { [Player]: boolean } = {}
local releasing: { [Player]: boolean } = {}
local waiters: { [Player]: { () -> () } } = {}
local providers: SessionProviders = {}

-- Migrations[versão anterior] converte os dados para (versão anterior + 1). Puras e idempotentes.
-- Hoje só existe a v1, então a tabela está vazia.
local Migrations: { [number]: (data: ProfileData) -> () } = {}

-- =====================================================================
-- Acesso ao perfil
-- =====================================================================

local function getProfile(player: Player): ProfileData?
	local entry = loaded[player]
	if entry == nil then
		return nil
	end
	return entry.Data
end

local function waitForProfile(player: Player, timeoutSeconds: number): ProfileData?
	local existing = getProfile(player)
	if existing ~= nil then
		return existing
	end
	if player.Parent ~= Players then
		return nil
	end
	local thread = coroutine.running()
	local finished = false
	local list = waiters[player]
	if list == nil then
		list = {}
		waiters[player] = list
	end
	local function resume()
		if finished then
			return
		end
		finished = true
		task.spawn(thread)
	end
	table.insert(list, resume)
	local timer = task.delay(timeoutSeconds, resume)
	coroutine.yield()
	pcall(task.cancel, timer)
	local currentList = waiters[player]
	if currentList ~= nil then
		local index = table.find(currentList, resume)
		if index ~= nil then
			table.remove(currentList, index)
		end
	end
	return getProfile(player)
end

local function wakeWaiters(player: Player)
	local list = waiters[player]
	waiters[player] = nil
	if list ~= nil then
		for _, resume in list do
			resume()
		end
	end
end

-- =====================================================================
-- Sessão e recortes do cliente
-- =====================================================================

local RESTRICTED_POLICY: Types.PolicyView = table.freeze({
	ArePaidRandomItemsRestricted = true,
	IsPaidItemTradingAllowed = false,
	AllowedExternalLinkReferences = table.freeze({}) :: { string },
	Resolved = false,
})

local DEFAULT_PRIVATE_VIEW: Types.PrivateServerView = table.freeze({
	IsPrivateServer = false,
	IsOwner = false,
	OwnerUserId = 0,
	TrainingDummyEnabled = false,
})

local function buildSessionView(player: Player): Types.SessionView
	local getPolicy = providers.GetPolicy
	local getPrivate = providers.GetPrivateServerView
	local getFriendBonus = providers.GetFriendBonus
	local getFriends = providers.GetFriendsInServer
	local isVip = providers.IsVip
	return {
		ServerTime = os.time(),
		FriendBonusPercent = if getFriendBonus ~= nil then getFriendBonus(player) else 0,
		FriendsInServer = if getFriends ~= nil then getFriends(player) else 0,
		IsVip = if isVip ~= nil then isVip(player) else false,
		Policy = if getPolicy ~= nil then getPolicy(player) else RESTRICTED_POLICY,
		PrivateServer = if getPrivate ~= nil then getPrivate(player) else DEFAULT_PRIVATE_VIEW,
	}
end

local function pushSession(player: Player)
	if getProfile(player) == nil then
		return
	end
	NetworkService.SendSessionUpdate(player, buildSessionView(player))
end

local function buildMonetizationView(data: ProfileData): Types.ClientMonetizationView
	return {
		OwnedGamepasses = table.clone(data.Monetization.OwnedGamepasses),
		ShopPurchases = table.clone(data.Monetization.ShopPurchases),
		VipLastDailyClaimDay = data.Monetization.VipLastDailyClaimDay,
	}
end

local function isTradeUnlocked(player: Player): boolean
	local provider = providers.IsTradeUnlocked
	if provider == nil then
		return false
	end
	return provider(player)
end

local function newInventoryDelta(): Types.InventoryDelta
	return {
		HeroesUpsert = {},
		HeroesRemoved = {},
		PetsUpsert = {},
		PetsRemoved = {},
		GearUpsert = {},
		GearRemoved = {},
		CrestsUpsert = {},
		CrestsRemoved = {},
	}
end

local function isDeltaEmpty(delta: Types.InventoryDelta): boolean
	return #delta.HeroesUpsert == 0
		and #delta.HeroesRemoved == 0
		and #delta.PetsUpsert == 0
		and #delta.PetsRemoved == 0
		and #delta.GearUpsert == 0
		and #delta.GearRemoved == 0
		and #delta.CrestsUpsert == 0
		and #delta.CrestsRemoved == 0
end

local function pushInventoryDelta(player: Player, delta: Types.InventoryDelta)
	if getProfile(player) == nil or isDeltaEmpty(delta) then
		return
	end
	NetworkService.SendProfilePatch(player, { Section = "Inventory", Value = delta })
end

-- Snapshot completo do inventário como delta de upserts (não comunica remoções: use PushInventoryDelta
-- nas mutações; esta forma existe para ressincronizar o cliente).
local function buildFullInventoryDelta(data: ProfileData): Types.InventoryDelta
	local delta = newInventoryDelta()
	for _, hero in data.Inventory.Heroes do
		table.insert(delta.HeroesUpsert, hero)
	end
	for _, pet in data.Inventory.Pets do
		table.insert(delta.PetsUpsert, pet)
	end
	for _, gear in data.Inventory.Gear do
		table.insert(delta.GearUpsert, gear)
	end
	for _, crest in data.Inventory.Crests do
		table.insert(delta.CrestsUpsert, crest)
	end
	return delta
end

local function pushSection(player: Player, section: Types.ProfileSection)
	local data = getProfile(player)
	if data == nil then
		return
	end
	local patch: Types.ProfilePatch
	if section == "Currencies" then
		patch = { Section = "Currencies", Value = data.Currencies }
	elseif section == "Account" then
		patch = { Section = "Account", Value = data.Account }
	elseif section == "Inventory" then
		patch = { Section = "Inventory", Value = buildFullInventoryDelta(data) }
	elseif section == "Team" then
		patch = { Section = "Team", Value = data.Team }
	elseif section == "Gacha" then
		patch = { Section = "Gacha", Value = data.Gacha }
	elseif section == "Badges" then
		patch = { Section = "Badges", Value = data.Badges }
	elseif section == "Titles" then
		patch = { Section = "Titles", Value = data.Titles }
	elseif section == "Quests" then
		patch = { Section = "Quests", Value = data.Quests }
	elseif section == "Index" then
		patch = { Section = "Index", Value = data.Index }
	elseif section == "Settings" then
		patch = { Section = "Settings", Value = data.Settings }
	elseif section == "Stats" then
		patch = { Section = "Stats", Value = data.Stats }
	elseif section == "Cooldowns" then
		patch = { Section = "Cooldowns", Value = data.Cooldowns }
	elseif section == "Codes" then
		patch = { Section = "Codes", Value = data.Codes }
	elseif section == "Monetization" then
		patch = { Section = "Monetization", Value = buildMonetizationView(data) }
	elseif section == "Mailbox" then
		patch = { Section = "Mailbox", Value = data.Mailbox }
	elseif section == "TradeUnlocked" then
		patch = { Section = "TradeUnlocked", Value = isTradeUnlocked(player) }
	else
		warn(`[DataService] PushSection: seção desconhecida '{tostring(section)}'`)
		return
	end
	NetworkService.SendProfilePatch(player, patch)
end

-- Trust/AntiFarm/Offline e PurchaseIds nunca entram aqui.
local function buildInitialState(player: Player): Types.InitialState?
	local data = getProfile(player)
	if data == nil then
		return nil
	end
	local previewOffline = providers.PreviewOffline
	local profileView: Types.ClientProfileView = {
		Currencies = data.Currencies,
		Account = data.Account,
		Inventory = data.Inventory,
		Team = data.Team,
		Gacha = data.Gacha,
		Badges = data.Badges,
		Titles = data.Titles,
		Quests = data.Quests,
		Index = data.Index,
		Settings = data.Settings,
		Stats = data.Stats,
		Cooldowns = data.Cooldowns,
		Codes = data.Codes,
		Monetization = buildMonetizationView(data),
		Mailbox = data.Mailbox,
		TradeUnlocked = isTradeUnlocked(player),
	}
	return {
		Profile = profileView,
		Session = buildSessionView(player),
		Offline = if previewOffline ~= nil then previewOffline(player) else nil,
	}
end

local function newUid(profile: ProfileData, prefix: ServiceTypes.UidPrefix): string
	local number = profile.Inventory.NextUid
	profile.Inventory.NextUid = number + 1
	return prefix .. string.format("%d", number)
end

-- =====================================================================
-- Poda de dados persistidos
-- =====================================================================

local function prunePurchaseIds(profile: ProfileData)
	local ids = profile.Monetization.ProcessedPurchaseIds
	local cutoff = os.time() - PERSISTENCE.PurchaseIdRetentionSeconds
	local entries: { { Id: string, At: number } } = {}
	for id, at in ids do
		if at < cutoff then
			ids[id] = nil
		else
			table.insert(entries, { Id = id, At = at })
		end
	end
	local excess = #entries - PERSISTENCE.MaxProcessedPurchaseIds
	if excess > 0 then
		table.sort(entries, function(a, b)
			return a.At < b.At
		end)
		for index = 1, excess do
			ids[entries[index].Id] = nil
		end
	end
end

-- Poda no login: remove itens já resgatados e expirados SEM anexos. Itens com anexos (devoluções da Auction House,
-- trades) nunca são apagados por vencimento (um item do jogador não pode sumir) e continuam resgatáveis. A poda
-- nunca mexe em itens não vencidos, então uma caixa lotada jamais perde nada por aqui.
local function pruneMailbox(profile: ProfileData)
	local now = os.time()
	local items = profile.Mailbox.Items
	for index = #items, 1, -1 do
		local item = items[index]
		local expired = item.ExpiresAt > 0 and item.ExpiresAt <= now
		if item.Claimed or (expired and item.Attachments == nil) then
			table.remove(items, index)
		end
	end
	-- Ids de entrega aplicados (idempotência cross-server) guardados por ~45 dias.
	local applied = profile.Mailbox.AppliedIds
	if applied ~= nil then
		local cutoff = now - 45 * 86400
		for id, at in applied do
			if at < cutoff then
				applied[id] = nil
			end
		end
	end
end

local function pruneAntiFarm(profile: ProfileData)
	local cutoff = os.time() - ANTI_FARM_PRUNE_SECONDS
	for stageId, window in profile.AntiFarm.Stages do
		if window.WindowStartedAt < cutoff then
			profile.AntiFarm.Stages[stageId] = nil
		end
	end
end

-- Retorna false se a versão do perfil não pode ser tratada com segurança.
local function migrate(data: ProfileData): boolean
	local current = GameConstants.Game.SchemaVersion
	if type(data.SchemaVersion) ~= "number" or data.SchemaVersion > current then
		return false
	end
	while data.SchemaVersion < current do
		local step = Migrations[data.SchemaVersion]
		if step == nil then
			return false
		end
		step(data)
		data.SchemaVersion += 1
	end
	return true
end

-- =====================================================================
-- Carregamento / liberação
-- =====================================================================

local function kickSafely(player: Player, message: string)
	if player.Parent == Players then
		player:Kick(message)
	end
end

local function releasePlayer(player: Player)
	local entry = loaded[player]
	if entry == nil then
		return
	end
	if releasing[player] == true then
		return
	end
	releasing[player] = true
	-- Espera ações em andamento (mutex) terminarem antes de fechar o perfil; o jogador já saiu, então
	-- nenhuma ação nova chega. Timeout curto para nunca travar o encerramento.
	local deadline = os.clock() + LOCK_WAIT_SECONDS
	while PlayerLockService.IsLocked(player) and os.clock() < deadline do
		task.wait(0.1)
	end
	entry.Data.Account.LastLogoutAt = os.time()
	-- Listeners (ex.: TeamService.SetOfflineRate) rodam síncronos até o primeiro yield.
	GameEvents.ProfileReleasing:Fire(player, entry.Data)
	loaded[player] = nil
	local active = entry.Profile:IsActive()
	if active then
		entry.Profile:EndSession()
	end
	releasing[player] = nil
	wakeWaiters(player)
end

-- Bookkeeping do login (migração, Reconcile, podas). Retorna false se o perfil não pode ser usado.
local function prepareProfile(player: Player, profile: Profile, data: ProfileData): boolean
	local now = os.time()
	profile:AddUserId(player.UserId)
	if not migrate(data) then
		warn(`[DataService] SchemaVersion incompatível para UserId {player.UserId}; liberando o perfil`)
		return false
	end
	profile:Reconcile()

	data.UserId = player.UserId
	if data.Account.CreatedAt == 0 then
		data.Account.CreatedAt = now
	end
	data.Account.LastLoginAt = now
	data.Account.LoginSessions += 1
	pruneMailbox(data)
	prunePurchaseIds(data)
	pruneAntiFarm(data)
	return true
end

local function failLoad(player: Player, profile: Profile)
	profile:EndSession()
	wakeWaiters(player)
	kickSafely(player, PERSISTENCE.KickMessageLoadFailed)
end

local function onProfileLoaded(player: Player, profile: Profile)
	local data = profile.Data
	local prepared = false
	local failure: string? = nil
	local ok = xpcall(function()
		prepared = prepareProfile(player, profile, data)
	end, function(err: unknown): unknown
		failure = tostring(err)
		return err
	end)
	if not ok or not prepared then
		if failure ~= nil then
			warn(`[DataService] erro ao preparar o perfil de UserId {player.UserId}: {failure}`)
		end
		failLoad(player, profile)
		return
	end

	local entry: LoadedProfile = { Profile = profile, Data = data }
	loaded[player] = entry

	profile.OnSessionEnd:Connect(function()
		-- Sessão encerrada por outro servidor (ou shutdown): o jogador não pode continuar com dados soltos.
		if loaded[player] == entry and releasing[player] ~= true then
			loaded[player] = nil
			wakeWaiters(player)
			kickSafely(player, PERSISTENCE.KickMessageSessionLocked)
		end
	end)

	GameEvents.ProfileLoaded:Fire(player, data)
	wakeWaiters(player)
	NetworkService.SendProfileReady(player)
end

local function loadPlayer(player: Player)
	if loading[player] == true or loaded[player] ~= nil then
		return
	end
	local store = profileStore
	if store == nil then
		return
	end
	loading[player] = true
	local key = PERSISTENCE.ProfileKeyPrefix .. string.format("%d", player.UserId)
	local params: any = {
		Cancel = function(): boolean
			return player.Parent ~= Players
		end,
	}
	local profile = store:StartSessionAsync(key, params)
	loading[player] = nil

	if profile == nil then
		wakeWaiters(player)
		kickSafely(player, PERSISTENCE.KickMessageLoadFailed)
		return
	end
	if player.Parent ~= Players then
		-- Saiu durante o carregamento: encerra a sessão imediatamente (libera o lock para outros servidores).
		profile:EndSession()
		wakeWaiters(player)
		return
	end
	onProfileLoaded(player, profile)
end

-- =====================================================================
-- Compra: espera de gravação
-- =====================================================================

local function waitUntilPurchaseSaved(player: Player, purchaseId: string, timeoutSeconds: number): boolean
	local entry = loaded[player]
	if entry == nil then
		return false
	end
	local profile = entry.Profile
	local deadline = os.clock() + timeoutSeconds

	local function isSaved(): boolean
		local saved = profile.LastSavedData.Monetization.ProcessedPurchaseIds
		return saved[purchaseId] ~= nil
	end

	while profile:IsActive() and os.clock() < deadline do
		if isSaved() then
			return true
		end
		profile:Save()
		-- Dá tempo ao UpdateAsync assíncrono do ProfileStore; reavalia a cada 0.25s.
		local attemptDeadline = os.clock() + 10
		while profile:IsActive() and os.clock() < attemptDeadline and os.clock() < deadline do
			task.wait(0.25)
			if isSaved() then
				return true
			end
		end
	end
	return isSaved()
end

-- =====================================================================
-- Handlers de rede
-- =====================================================================

local function registerHandlers()
	NetworkService.HandleRequest(
		NetworkSchema.Requests.GetInitialState,
		{ UsePlayerLock = false },
		function(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.InitialState>
			local data = waitForProfile(player, GameConstants.Network.ProfileWaitTimeoutSeconds)
			if data == nil then
				return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
			end
			local state = buildInitialState(player)
			if state == nil then
				return NetworkSchema.Fail("NotReady", "perfil indisponível")
			end
			return NetworkSchema.Ok(state)
		end
	)

	NetworkService.HandleRequest(
		NetworkSchema.Requests.UpdateSettings,
		{ UsePlayerLock = false },
		function(player: Player, request: NetworkSchema.UpdateSettingsRequest): Types.Response<Types.SettingsData>
			local data = getProfile(player)
			if data == nil then
				return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
			end
			local settings = data.Settings

			-- Valida tudo antes de alterar qualquer campo (aplicação atômica).
			if request.BattleSpeed ~= nil then
				local getMax = providers.GetMaxBattleSpeed
				local maxSpeed = if getMax ~= nil then getMax(player) else GameConstants.Speed.FreeMaxSpeed
				if request.BattleSpeed > maxSpeed then
					return NetworkSchema.Fail("RequirementNotMet", "velocidade não liberada")
				end
			end
			if request.SkipSummonAnimation == true then
				local owns = providers.OwnsGamepass
				if owns == nil or not owns(player, "SkipSummonAnimation") then
					return NetworkSchema.Fail("RequirementNotMet", "gamepass necessário")
				end
			end

			if request.BattleSpeed ~= nil then
				settings.BattleSpeed = request.BattleSpeed
			end
			if request.AutoBattle ~= nil then
				settings.AutoBattle = request.AutoBattle
			end
			if request.AutoContinue ~= nil then
				settings.AutoContinue = request.AutoContinue
			end
			if request.SkipSummonAnimation ~= nil then
				settings.SkipSummonAnimation = request.SkipSummonAnimation
			end
			if request.MusicVolume ~= nil then
				settings.MusicVolume = request.MusicVolume
			end
			if request.SfxVolume ~= nil then
				settings.SfxVolume = request.SfxVolume
			end
			pushSection(player, "Settings")
			return NetworkSchema.Ok(table.clone(settings))
		end
	)
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

local function init() end

local function start()
	local store = ProfileStoreModule.New(PERSISTENCE.ProfileStoreName, GameConstants.NewProfileTemplate())
	if PERSISTENCE.ForceMockInStudio and RunService:IsStudio() then
		profileStore = store.Mock
	else
		profileStore = store
	end

	ProfileStoreModule.OnError:Connect(function(message: string, storeName: string, profileKey: string)
		warn(`[DataService] erro do ProfileStore (Store:{storeName};Key:{profileKey}): {message}`)
	end)

	NetworkService.SetProfileProbe(function(player: Player): boolean
		return getProfile(player) ~= nil
	end)
	registerHandlers()

	trove:Connect(Players.PlayerAdded, function(player: Player)
		loadPlayer(player)
	end)
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		releasePlayer(player)
		wakeWaiters(player)
		loading[player] = nil
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(loadPlayer, player)
	end

	game:BindToClose(function()
		local handles: { Profile } = {}
		for player, entry in table.clone(loaded) do
			table.insert(handles, entry.Profile)
			task.spawn(releasePlayer, player)
		end
		local deadline = os.clock() + SHUTDOWN_WAIT_SECONDS
		local function anyActive(): boolean
			for _, handle in handles do
				if handle:IsActive() then
					return true
				end
			end
			return false
		end
		while anyActive() and os.clock() < deadline do
			task.wait(0.1)
		end
	end)
end

local DataService = {
	Init = init,
	Start = start,
	GetProfile = getProfile,
	WaitForProfile = waitForProfile,
	PushSection = pushSection,
	NewInventoryDelta = newInventoryDelta,
	PushInventoryDelta = pushInventoryDelta,
	NewUid = newUid,
	BuildInitialState = buildInitialState,
	-- Extras
	PushSession = pushSession,
	SetSessionProviders = function(partial: SessionProviders)
		providers.GetPolicy = partial.GetPolicy or providers.GetPolicy
		providers.GetPrivateServerView = partial.GetPrivateServerView or providers.GetPrivateServerView
		providers.GetFriendBonus = partial.GetFriendBonus or providers.GetFriendBonus
		providers.GetFriendsInServer = partial.GetFriendsInServer or providers.GetFriendsInServer
		providers.IsVip = partial.IsVip or providers.IsVip
		providers.IsTradeUnlocked = partial.IsTradeUnlocked or providers.IsTradeUnlocked
		providers.PreviewOffline = partial.PreviewOffline or providers.PreviewOffline
		providers.GetMaxBattleSpeed = partial.GetMaxBattleSpeed or providers.GetMaxBattleSpeed
		providers.OwnsGamepass = partial.OwnsGamepass or providers.OwnsGamepass
	end,
	PrunePurchaseIds = prunePurchaseIds,
	WaitUntilPurchaseSaved = waitUntilPurchaseSaved,
}

local _conformance: ServiceTypes.DataServiceApi = DataService
return DataService
