--!strict
--[[
	StateController.luau — Store reativa do cliente (Fase 3, Orquestrador).

	- Única fonte do perfil, sessão e batalha no cliente. Só reflete o servidor: nenhuma regra de jogo.
	- Patches que chegam antes do InitialState ficam na fila e são aplicados em ordem. Toda mutação do
	  servidor empurra a seção, então a fila termina exatamente no estado mais recente.
	- Pacotes de combate que chegam antes da resposta do StartBattle também esperam na fila.
	- O HP aqui é derivado dos eventos (Attack/StatusTick/Heal), só para exibição.
]]

local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local ClientTypes = require("../ClientTypes")
local DuoCatalog = require("@game/ReplicatedStorage/Shared/Constants/DuoCatalog")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local NetworkClient = require("./NetworkClient")
local UltimateGate = require("./UltimateGate")
local BattleAdmission = require("./BattleAdmission")

type BattleView = ClientTypes.BattleView
type CombatantState = ClientTypes.CombatantState

local TRAINING_STAGE_ID = "training_dummy"
local INITIAL_STATE_RETRY_SECONDS = 5
local MAX_PENDING_TICKS = 64
local ULTIMATE_DEBOUNCE_SECONDS = 0.5
local ACTIVITY_PING_SECONDS = 30
local MAX_PING_INPUTS = 500

local profile: Types.ClientProfileView? = nil
local session: Types.SessionView? = nil
local offline: Types.OfflinePreview? = nil
local pendingPatches: { Types.ProfilePatch } = {}

local battle: BattleView? = nil
local pendingTicks: { Types.CombatTickPacket } = {}
-- true depois de LeaveBattle: um Auto-Continue que o servidor já tinha iniciado é recusado.
local stayInLobby = false
local ultimateSentAt: { [number]: number } = {}

local ready: Signal.Signal<> = Signal.new()
local sectionChanged: Signal.Signal<Types.ProfileSection> = Signal.new()
local sessionChanged: Signal.Signal<Types.SessionView> = Signal.new()
local offlineChanged: Signal.Signal<> = Signal.new()
local battleStarted: Signal.Signal<BattleView> = Signal.new()
local combatEvent: Signal.Signal<BattleView, Types.CombatEvent> = Signal.new()
local battleEnded: Signal.Signal<BattleView, ClientTypes.BattleResultView> = Signal.new()
local battleClosed: Signal.Signal<> = Signal.new()
local notified: Signal.Signal<Types.Notification> = Signal.new()
local rewardReceived: Signal.Signal<Types.RewardPopup> = Signal.new()
local badgeAwarded: Signal.Signal<NetworkSchema.BadgeAwardedPayload> = Signal.new()
local raidRoomChanged: Signal.Signal<Types.RaidRoomView?> = Signal.new()
local raidProgressChanged: Signal.Signal<Types.RaidProgressView?> = Signal.new()
local raidSummaryReceived: Signal.Signal<Types.RaidSummaryView> = Signal.new()
local worldBossChanged: Signal.Signal<Types.WorldBossView> = Signal.new()
local pvpResultReceived: Signal.Signal<Types.PvPResultView> = Signal.new()
local guildChanged: Signal.Signal<Types.GuildView?> = Signal.new()
local guildInvitesChanged: Signal.Signal<{ Types.GuildSummary }> = Signal.new()
local guildInviteArrived: Signal.Signal<Types.GuildSummary> = Signal.new()
local tradeChanged: Signal.Signal<Types.TradeView?> = Signal.new()
local tradeRequestChanged: Signal.Signal<ClientTypes.PendingTradeRequest?> = Signal.new()

-- [WAVE 2] Estado recebido por evento (a UI de modos também consulta o servidor por Request).
local raidRoom: Types.RaidRoomView? = nil
local raidProgress: Types.RaidProgressView? = nil
-- RaidProgress que chegou antes de a batalha existir (o líder recebe o primeiro antes da resposta do StartRaid).
local pendingProgress: Types.RaidProgressView? = nil
local pendingProgressAt = 0
-- Janela em que um BattleStart por evento de um modo pedido pelo jogador é aceito mesmo após sair de outra batalha.
local expectModeUntil = 0
local PENDING_PROGRESS_SECONDS = 15
local EXPECT_MODE_SECONDS = 10

local function admitsModeBattle(): boolean
	local room = raidRoom
	return BattleAdmission.Accept({
		StayInLobby = stayInLobby,
		InRaidRoom = room ~= nil and room.State ~= "Finished",
		ExpectingModeBattle = os.clock() < expectModeUntil,
	})
end
local worldBoss: Types.WorldBossView? = nil

-- [WAVE 3] Guilda e convites pendentes (evento GuildUpdate/GuildInviteReceived ou resposta de Request).
local myGuild: Types.GuildView? = nil
local guildInvites: { Types.GuildSummary } = {}

local function applyMyGuild(view: Types.GuildView?)
	myGuild = view
	guildChanged:Fire(view)
	if view ~= nil and #guildInvites > 0 then
		-- Entrou numa guilda: os convites pendentes não valem mais.
		guildInvites = {}
		guildInvitesChanged:Fire(guildInvites)
	end
end

local function setGuildInvites(invites: { Types.GuildSummary })
	guildInvites = invites
	guildInvitesChanged:Fire(guildInvites)
end

local function removeGuildInvite(guildId: string)
	local kept: { Types.GuildSummary } = {}
	for _, invite in guildInvites do
		if invite.GuildId ~= guildId then
			table.insert(kept, invite)
		end
	end
	if #kept ~= #guildInvites then
		setGuildInvites(kept)
	end
end

local function onGuildInvite(summary: Types.GuildSummary)
	local kept: { Types.GuildSummary } = { summary }
	for _, invite in guildInvites do
		if invite.GuildId ~= summary.GuildId and #kept < GameConstants.Guild.MaxPendingInvites then
			table.insert(kept, invite)
		end
	end
	setGuildInvites(kept)
	guildInviteArrived:Fire(summary)
end

-- [WAVE 4] Troca atual e convite pendente (evento TradeUpdate/TradeRequestReceived ou resposta de Request).
local currentTrade: Types.TradeView? = nil
local tradeRequest: ClientTypes.PendingTradeRequest? = nil
local tradeRequestToken = 0

local function applyTrade(view: Types.TradeView?)
	currentTrade = view
	tradeChanged:Fire(view)
	local request = tradeRequest
	if view ~= nil and request ~= nil and request.Notice.TradeId == view.TradeId then
		-- O convite virou troca (aceito) ou foi encerrado: não fica pendente.
		tradeRequest = nil
		tradeRequestChanged:Fire(nil)
	end
end

local function clearTradeRequest()
	if tradeRequest ~= nil then
		tradeRequestToken += 1
		tradeRequest = nil
		tradeRequestChanged:Fire(nil)
	end
end

local function onTradeRequest(notice: Types.TradeRequestNotice)
	tradeRequestToken += 1
	local token = tradeRequestToken
	local now = Workspace:GetServerTimeNow()
	local request: ClientTypes.PendingTradeRequest = {
		Notice = notice,
		ReceivedAt = now,
		ExpiresAt = now + GameConstants.Trade.RequestExpirySeconds,
	}
	tradeRequest = request
	tradeRequestChanged:Fire(request)
	task.delay(GameConstants.Trade.RequestExpirySeconds, function()
		if tradeRequestToken == token and tradeRequest == request then
			tradeRequest = nil
			tradeRequestChanged:Fire(nil)
		end
	end)
end

-- =====================================================================
-- Perfil
-- =====================================================================

local function upsert(target: { [string]: any }, entries: { any }, removed: { string })
	for _, entry in entries do
		target[entry.Uid] = entry
	end
	for _, uid in removed do
		target[uid] = nil
	end
end

local function applyPatch(target: Types.ClientProfileView, patch: Types.ProfilePatch)
	if patch.Section == "Inventory" then
		local delta = patch.Value :: Types.InventoryDelta
		local inventory = target.Inventory
		upsert(inventory.Heroes :: any, delta.HeroesUpsert :: any, delta.HeroesRemoved)
		upsert(inventory.Pets :: any, delta.PetsUpsert :: any, delta.PetsRemoved)
		upsert(inventory.Gear :: any, delta.GearUpsert :: any, delta.GearRemoved)
		upsert(inventory.Crests :: any, delta.CrestsUpsert :: any, delta.CrestsRemoved)
	else
		-- As demais seções chegam inteiras, com o mesmo nome do campo em ClientProfileView.
		(target :: any)[patch.Section] = patch.Value
	end
	sectionChanged:Fire(patch.Section :: Types.ProfileSection)
end

local function onProfilePatch(patch: Types.ProfilePatch)
	local current = profile
	if current == nil then
		table.insert(pendingPatches, patch)
		return
	end
	applyPatch(current, patch)
end

local function getProfile(): Types.ClientProfileView
	local current = profile
	assert(current ~= nil, "StateController.GetProfile antes de Ready")
	return current
end

local function getSession(): Types.SessionView
	local current = session
	assert(current ~= nil, "StateController.GetSession antes de Ready")
	return current
end

local function loadInitialState()
	while profile == nil do
		local response = NetworkClient.GetInitialState()
		if response.Ok then
			local data = response.Data
			-- Um SessionUpdate recebido durante a espera é mais novo que o do InitialState.
			session = session or data.Session
			offline = data.Offline
			profile = data.Profile
			local queued = pendingPatches
			pendingPatches = {}
			for _, patch in queued do
				applyPatch(data.Profile, patch)
			end
			ready:Fire()
		else
			task.wait(INITIAL_STATE_RETRY_SECONDS)
		end
	end
end

-- =====================================================================
-- Batalha
-- =====================================================================

local function addCombatant(view: BattleView, snapshot: Types.CombatantSnapshot)
	view.Combatants[snapshot.Slot] = {
		Snapshot = snapshot,
		Hp = snapshot.Hp,
		Energy = snapshot.Energy,
		Alive = snapshot.Hp > 0,
		Statuses = {},
	}
end

local function changeHp(view: BattleView, slot: number, delta: number)
	local combatant = view.Combatants[slot]
	if combatant ~= nil then
		combatant.Hp = math.clamp(combatant.Hp + delta, 0, combatant.Snapshot.MaxHp)
	end
end

local function clearTelegraphOf(view: BattleView, slot: number)
	local telegraph = view.Telegraph
	if telegraph ~= nil and telegraph.Source == slot then
		view.Telegraph = nil
	end
end

local function applyCombatEvent(view: BattleView, event: Types.CombatEvent)
	if event.Kind == "WaveStart" then
		for slot in view.Combatants do
			if slot >= GameConstants.Team.FirstEnemySlot then
				view.Combatants[slot] = nil
			end
		end
		for _, snapshot in event.Enemies do
			addCombatant(view, snapshot)
		end
		view.Wave = event.Wave
		view.TotalWaves = event.TotalWaves
		view.Telegraph = nil
	elseif event.Kind == "Attack" then
		changeHp(view, event.Target, -event.Damage)
	elseif event.Kind == "Heal" then
		changeHp(view, event.Target, event.Amount)
	elseif event.Kind == "StatusTick" then
		changeHp(view, event.Target, if event.Effect == "Regen" then event.Amount else -event.Amount)
	elseif event.Kind == "Ultimate" or event.Kind == "Interrupted" then
		-- O golpe carregado saiu ou foi interrompido: a janela fechou.
		clearTelegraphOf(view, event.Source)
	elseif event.Kind == "StatusApplied" then
		local combatant = view.Combatants[event.Target]
		if combatant ~= nil then
			combatant.Statuses[event.Effect] = true
		end
	elseif event.Kind == "StatusExpired" then
		local combatant = view.Combatants[event.Target]
		if combatant ~= nil then
			combatant.Statuses[event.Effect] = nil
		end
	elseif event.Kind == "Energy" then
		local combatant = view.Combatants[event.Slot]
		if combatant ~= nil then
			combatant.Energy = event.Energy
		end
	elseif event.Kind == "Telegraph" then
		view.Telegraph = {
			Source = event.Source,
			SkillId = event.SkillId,
			StartedAt = os.clock(),
			DurationSeconds = event.WindowTicks * view.TickSeconds,
		}
	elseif event.Kind == "Death" then
		local combatant = view.Combatants[event.Slot]
		if combatant ~= nil then
			combatant.Alive = false
			combatant.Hp = 0
			combatant.Statuses = {}
		end
		clearTelegraphOf(view, event.Slot)
	elseif event.Kind == "BattleEnd" then
		view.Phase = "Result"
		view.Telegraph = nil
		view.Result = { Victory = event.Victory, Stars = event.Stars, Reward = event.Reward }
	end
end

local function playTick(view: BattleView, packet: Types.CombatTickPacket)
	for _, event in packet.Events do
		if battle ~= view or view.Phase ~= "Running" then
			return -- um listener saiu da batalha, ou ela já terminou
		end
		applyCombatEvent(view, event)
		combatEvent:Fire(view, event)
		local result = view.Result
		if event.Kind == "BattleEnd" and result ~= nil then
			battleEnded:Fire(view, result)
		end
	end
end

local function onCombatTick(packet: Types.CombatTickPacket)
	local view = battle
	if view ~= nil and view.BattleId == packet.BattleId then
		playTick(view, packet)
		return
	end
	if not admitsModeBattle() then
		return
	end
	table.insert(pendingTicks, packet)
	if #pendingTicks > MAX_PENDING_TICKS then
		table.remove(pendingTicks, 1)
	end
end

local function beginBattle(packet: Types.BattleStartPacket)
	local view: BattleView = {
		BattleId = packet.BattleId,
		StageId = packet.StageId,
		ArenaThemeId = packet.ArenaThemeId,
		TickSeconds = packet.TickSeconds,
		Phase = "Running",
		IsTraining = packet.StageId == TRAINING_STAGE_ID,
		Wave = packet.Wave,
		TotalWaves = packet.TotalWaves,
		Combatants = {},
		Telegraph = nil,
		Result = nil,
	}
	for _, snapshot in packet.Allies do
		addCombatant(view, snapshot)
	end
	for _, snapshot in packet.Enemies do
		addCombatant(view, snapshot)
	end
	battle = view
	table.clear(ultimateSentAt)
	battleStarted:Fire(view)
	local buffered = pendingProgress
	pendingProgress = nil
	if buffered ~= nil and BattleAdmission.IsFresh(pendingProgressAt, os.clock(), PENDING_PROGRESS_SECONDS) then
		raidProgress = buffered
		raidProgressChanged:Fire(buffered)
	end

	local queued = pendingTicks
	pendingTicks = {}
	for _, tick in queued do
		if tick.BattleId == view.BattleId then
			playTick(view, tick)
		end
	end
end

-- BattleStart só chega por evento no Auto-Continue (o início manual volta na resposta do Request).
local function onBattleStart(packet: Types.BattleStartPacket)
	if not admitsModeBattle() then
		NetworkClient.RetreatBattle(packet.BattleId)
		return
	end
	stayInLobby = false
	beginBattle(packet)
end

local function startBattle(stageId: string): Types.Response<Types.BattleStartPacket>
	local wasInLobby = stayInLobby
	stayInLobby = false
	local response = NetworkClient.StartBattle(stageId)
	if response.Ok then
		beginBattle(response.Data)
	elseif battle == nil then
		stayInLobby = wasInLobby
	end
	return response
end

local function leaveBattle()
	local view = battle
	if view == nil then
		return
	end
	stayInLobby = true
	battle = nil
	pendingTicks = {}
	pendingProgress = nil
	if raidProgress ~= nil then
		raidProgress = nil
		raidProgressChanged:Fire(nil)
	end
	battleClosed:Fire()
	-- Encerra a batalha ou, na tela de resultado, cancela o Auto-Continue pendente no servidor.
	task.spawn(NetworkClient.RetreatBattle, view.BattleId)
end

-- [WAVE 2] Pacote de batalha vindo da resposta de StartRaid/StartInfinite/JoinWorldBoss/ChallengePvP.
-- Se o mesmo pacote já chegou por evento (membros da Raid recebem BattleStart), não duplica.
local function adoptBattle(packet: Types.BattleStartPacket?)
	if type(packet) ~= "table" or type(packet.BattleId) ~= "string" then
		return
	end
	local current = battle
	if current ~= nil and current.BattleId == packet.BattleId then
		return
	end
	stayInLobby = false
	local ok, err = pcall(function(): boolean
		beginBattle(packet)
		return true
	end)
	if not ok then
		warn(`[StateController] AdoptBattle falhou: {err}`)
	end
end

-- Chamado pela UI antes de pedir uma batalha de modo: o BattleStart pode chegar por evento antes da resposta.
local function expectModeBattle()
	expectModeUntil = os.clock() + EXPECT_MODE_SECONDS
end

-- Ultimate solo do herói (a do Awakening, se despertado) interrompe o chefe? Mesmo cálculo do servidor.
local function soloInterrupts(combatant: CombatantState): boolean
	local snapshot = combatant.Snapshot
	local hero = HeroCatalog.ById[snapshot.DefId]
	if hero == nil then
		return false
	end
	local ultimate = hero.Ultimate
	if snapshot.IsAwakened then
		for _, id in AwakeningCatalog.Order do
			local awakening = AwakeningCatalog.ById[id]
			if awakening.HeroId == snapshot.DefId and awakening.Ultimate ~= nil then
				ultimate = awakening.Ultimate
				break
			end
		end
	end
	return UltimateGate.SoloInterrupts(ultimate.CanInterrupt, ultimate.Target)
end

local function previewDuo(slot: number): (Types.DuoUltimateDef?, number?, number?)
	local view = battle
	if view == nil or view.Phase ~= "Running" then
		return nil, nil, nil
	end
	return UltimateGate.Preview(
		slot,
		view.Combatants :: any,
		GameConstants.Team.HeroSlots,
		view.Telegraph ~= nil,
		soloInterrupts :: any,
		DuoCatalog.Preview :: any
	)
end

local function canSendUltimate(view: BattleView, slot: number): boolean
	return UltimateGate.CanSend(
		slot,
		view.Combatants :: any,
		GameConstants.Team.HeroSlots,
		view.Telegraph ~= nil,
		soloInterrupts :: any,
		DuoCatalog.Preview :: any
	)
end

local function useUltimate(slot: number): boolean
	local view = battle
	if view == nil or view.Phase ~= "Running" then
		return false
	end
	-- Energia cheia OU dupla possível para o slot (Preview, a mesma regra do servidor): o servidor decide o que sai.
	if not canSendUltimate(view, slot) then
		return false
	end
	local now = os.clock()
	if now - (ultimateSentAt[slot] or 0) < ULTIMATE_DEBOUNCE_SECONDS then
		return false
	end
	ultimateSentAt[slot] = now
	NetworkClient.UseUltimate(view.BattleId, slot)
	return true
end

-- =====================================================================
-- Telemetria passiva de atividade (sinal auxiliar do AntiAbuseService)
-- =====================================================================

local function runActivityPing()
	local inputs = 0
	UserInputService.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType ~= Enum.UserInputType.Focus then
			inputs += 1
		end
	end)
	while true do
		task.wait(ACTIVITY_PING_SECONDS)
		local count = math.min(inputs, MAX_PING_INPUTS)
		inputs = 0
		if count > 0 and profile ~= nil then
			NetworkClient.SendActivityPing(count)
		end
	end
end

-- =====================================================================
-- API
-- =====================================================================

local StateController: ClientTypes.StateControllerApi = {
	-- Conecta nos Signals do NetworkClient antes de ele ligar os RemoteEvents.
	Init = function()
		NetworkClient.ProfilePatch:Connect(onProfilePatch)
		NetworkClient.CombatTick:Connect(onCombatTick)
		NetworkClient.BattleStart:Connect(onBattleStart)
		NetworkClient.SessionUpdate:Connect(function(view: Types.SessionView)
			session = view
			if profile ~= nil then
				sessionChanged:Fire(view)
			end
		end)
		NetworkClient.Notify:Connect(function(notification: Types.Notification)
			notified:Fire(notification)
		end)
		NetworkClient.RewardPopup:Connect(function(popup: Types.RewardPopup)
			rewardReceived:Fire(popup)
		end)
		NetworkClient.BadgeAwarded:Connect(function(payload: NetworkSchema.BadgeAwardedPayload)
			badgeAwarded:Fire(payload)
		end)
		NetworkClient.RaidRoomUpdate:Connect(function(view: Types.RaidRoomView?)
			raidRoom = view
			raidRoomChanged:Fire(view)
		end)
		NetworkClient.RaidProgress:Connect(function(view: Types.RaidProgressView)
			-- Progresso atrasado depois de sair da batalha é ignorado.
			if battle == nil then
				pendingProgress = view
				pendingProgressAt = os.clock()
				return
			end
			raidProgress = view
			raidProgressChanged:Fire(view)
		end)
		NetworkClient.RaidSummary:Connect(function(view: Types.RaidSummaryView)
			raidProgress = nil
			pendingProgress = nil
			raidProgressChanged:Fire(nil)
			raidSummaryReceived:Fire(view)
		end)
		NetworkClient.PvPResult:Connect(function(view: Types.PvPResultView)
			pvpResultReceived:Fire(view)
		end)
		NetworkClient.WorldBossUpdate:Connect(function(view: Types.WorldBossView)
			worldBoss = view
			worldBossChanged:Fire(view)
		end)
		NetworkClient.GuildUpdate:Connect(applyMyGuild)
		NetworkClient.GuildInviteReceived:Connect(onGuildInvite)
		NetworkClient.TradeUpdate:Connect(applyTrade)
		NetworkClient.TradeRequestReceived:Connect(onTradeRequest)
	end,

	Start = function()
		task.spawn(loadInitialState)
		task.spawn(runActivityPing)
	end,

	IsReady = function()
		return profile ~= nil
	end,
	WaitUntilReady = function()
		if profile == nil then
			ready:Wait()
		end
	end,
	GetProfile = getProfile,
	GetSession = getSession,
	GetOffline = function()
		return offline
	end,
	GetBattle = function()
		return battle
	end,
	ServerNow = function()
		return math.floor(Workspace:GetServerTimeNow())
	end,
	OwnsGamepass = function(key)
		return getProfile().Monetization.OwnedGamepasses[key] == true
	end,
	MaxBattleSpeed = function()
		if getProfile().Monetization.OwnedGamepasses.SpeedBoost == true then
			return GameConstants.Speed.GamepassMaxSpeed
		end
		return GameConstants.Speed.FreeMaxSpeed
	end,

	StartBattle = startBattle,
	LeaveBattle = leaveBattle,
	UseUltimate = useUltimate,
	PreviewDuo = previewDuo,
	UpdateSettings = function(changes)
		return NetworkClient.UpdateSettings(changes)
	end,
	ClaimOffline = function()
		local response = NetworkClient.ClaimOfflineRewards()
		if response.Ok or response.Error == "RequirementNotMet" then
			offline = nil
			offlineChanged:Fire()
		end
		return response
	end,
	AdoptBattle = adoptBattle,
	ExpectModeBattle = expectModeBattle,
	GetRaidRoom = function()
		return raidRoom
	end,
	GetRaidProgress = function()
		return raidProgress
	end,
	GetWorldBoss = function()
		return worldBoss
	end,
	GetMyGuild = function()
		return myGuild
	end,
	GetGuildInvites = function()
		return guildInvites
	end,
	ApplyMyGuild = applyMyGuild,
	SetGuildInvites = setGuildInvites,
	RemoveGuildInvite = removeGuildInvite,
	GetTrade = function()
		return currentTrade
	end,
	GetTradeRequest = function()
		return tradeRequest
	end,
	ApplyTrade = applyTrade,
	ClearTradeRequest = clearTradeRequest,

	Ready = ready,
	SectionChanged = sectionChanged,
	SessionChanged = sessionChanged,
	OfflineChanged = offlineChanged,
	BattleStarted = battleStarted,
	CombatEvent = combatEvent,
	BattleEnded = battleEnded,
	BattleClosed = battleClosed,
	Notified = notified,
	RewardReceived = rewardReceived,
	BadgeAwarded = badgeAwarded,
	RaidRoomChanged = raidRoomChanged,
	RaidProgressChanged = raidProgressChanged,
	RaidSummaryReceived = raidSummaryReceived,
	WorldBossChanged = worldBossChanged,
	PvPResultReceived = pvpResultReceived,
	GuildChanged = guildChanged,
	GuildInvitesChanged = guildInvitesChanged,
	GuildInviteArrived = guildInviteArrived,
	TradeChanged = tradeChanged,
	TradeRequestChanged = tradeRequestChanged,
}

return StateController
