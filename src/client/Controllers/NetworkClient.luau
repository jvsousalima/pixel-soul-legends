--!strict
--[[
	NetworkClient.luau — Wrapper tipado dos Remotes (Fase 3, Orquestrador).

	- Os Remotes são criados pelo NetworkService no servidor; aqui só são localizados por nome.
	- Requests nunca lançam erro: falha local vira { Ok = false, Error = "Internal" }.
	- TxId (idempotência) é gerado aqui, um por chamada.
	- Os Signals existem desde o require, então o StateController os conecta no Init, antes de o Start
	  ligar os RemoteEvents: nenhum evento inicial se perde.
]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local ClientTypes = require("../ClientTypes")

local CONNECTION_FAILURE = "Falha de conexão com o servidor. Tente novamente."

local remoteFolder: Instance? = nil

local function findRemote(name: string): Instance?
	local folder = remoteFolder
	if folder == nil then
		folder = ReplicatedStorage:WaitForChild(NetworkSchema.RemoteFolderName, 30)
		if folder == nil then
			return nil
		end
		remoteFolder = folder
	end
	return (folder :: Instance):WaitForChild(name, 10)
end

-- O servidor valida o payload e responde sempre no envelope Types.Response.
local function invoke(name: string, payload: { [string]: any }): any
	local remote = findRemote(name)
	if remote == nil or not remote:IsA("RemoteFunction") then
		return NetworkSchema.Fail("Internal", CONNECTION_FAILURE)
	end
	local ok, result = pcall(remote.InvokeServer, remote, payload)
	if not ok or type(result) ~= "table" or type(result.Ok) ~= "boolean" then
		return NetworkSchema.Fail("Internal", CONNECTION_FAILURE)
	end
	return result
end

local function fire(name: string, payload: { [string]: any })
	local folder = remoteFolder
	local remote = if folder ~= nil then folder:FindFirstChild(name) else nil
	if remote ~= nil and remote:IsA("RemoteEvent") then
		remote:FireServer(payload)
	end
end

local function newTxId(): string
	return HttpService:GenerateGUID(false)
end

local Requests = NetworkSchema.Requests
local ServerEvents = NetworkSchema.ServerEvents

local profilePatch: Signal.Signal<Types.ProfilePatch> = Signal.new()
local sessionUpdate: Signal.Signal<Types.SessionView> = Signal.new()
local battleStart: Signal.Signal<Types.BattleStartPacket> = Signal.new()
local combatTick: Signal.Signal<Types.CombatTickPacket> = Signal.new()
local notify: Signal.Signal<Types.Notification> = Signal.new()
local rewardPopup: Signal.Signal<Types.RewardPopup> = Signal.new()
local badgeAwarded: Signal.Signal<NetworkSchema.BadgeAwardedPayload> = Signal.new()
local raidRoomUpdate: Signal.Signal<Types.RaidRoomView?> = Signal.new()
local raidProgress: Signal.Signal<Types.RaidProgressView> = Signal.new()
local raidSummary: Signal.Signal<Types.RaidSummaryView> = Signal.new()
local pvpResult: Signal.Signal<Types.PvPResultView> = Signal.new()
local worldBossUpdate: Signal.Signal<Types.WorldBossView> = Signal.new()
local guildUpdate: Signal.Signal<Types.GuildView?> = Signal.new()
local guildInviteReceived: Signal.Signal<Types.GuildSummary> = Signal.new()
local tradeUpdate: Signal.Signal<Types.TradeView?> = Signal.new()
local tradeRequestReceived: Signal.Signal<Types.TradeRequestNotice> = Signal.new()

local function connect(spec: NetworkSchema.ServerEventSpec, signal: any)
	local remote = findRemote(spec.Name)
	if remote == nil or not remote:IsA("RemoteEvent") then
		warn(`[NetworkClient] RemoteEvent {spec.Name} não encontrado`)
		return
	end
	remote.OnClientEvent:Connect(function(payload: any)
		signal:Fire(payload)
	end)
end

local NetworkClient: ClientTypes.NetworkClientApi = {
	Init = function() end,

	-- Faz yield até os Remotes replicarem.
	Start = function()
		connect(ServerEvents.ProfilePatch, profilePatch)
		connect(ServerEvents.SessionUpdate, sessionUpdate)
		connect(ServerEvents.BattleStart, battleStart)
		connect(ServerEvents.CombatTick, combatTick)
		connect(ServerEvents.Notify, notify)
		connect(ServerEvents.RewardPopup, rewardPopup)
		connect(ServerEvents.BadgeAwarded, badgeAwarded)
		connect(ServerEvents.RaidRoomUpdate, raidRoomUpdate)
		connect(ServerEvents.RaidProgress, raidProgress)
		connect(ServerEvents.RaidSummary, raidSummary)
		connect(ServerEvents.PvPResult, pvpResult)
		connect(ServerEvents.WorldBossUpdate, worldBossUpdate)
		connect(ServerEvents.GuildUpdate, guildUpdate)
		connect(ServerEvents.GuildInviteReceived, guildInviteReceived)
		connect(ServerEvents.TradeUpdate, tradeUpdate)
		connect(ServerEvents.TradeRequestReceived, tradeRequestReceived)
	end,

	GetInitialState = function()
		return invoke(Requests.GetInitialState.Name, {})
	end,
	UpdateSettings = function(changes)
		return invoke(Requests.UpdateSettings.Name, changes :: any)
	end,
	ClaimOfflineRewards = function()
		return invoke(Requests.ClaimOfflineRewards.Name, {})
	end,
	ClaimVipDaily = function()
		return invoke(Requests.ClaimVipDaily.Name, {})
	end,
	BuyShopItem = function(itemId)
		return invoke(Requests.BuyShopItem.Name, { ItemId = itemId, TxId = newTxId() })
	end,
	SetTrainingDummy = function(enabled)
		return invoke(Requests.SetTrainingDummy.Name, { Enabled = enabled })
	end,
	RedeemCode = function(code)
		return invoke(Requests.RedeemCode.Name, { Code = code, TxId = newTxId() })
	end,
	Summon = function(bannerId, count, currency)
		return invoke(Requests.Summon.Name, {
			BannerId = bannerId,
			Count = count,
			Currency = currency,
			TxId = newTxId(),
		})
	end,
	SetAutoSell = function(rarity, enabled)
		return invoke(Requests.SetAutoSell.Name, { Rarity = rarity, Enabled = enabled })
	end,
	SetTeam = function(heroUids, petUid)
		return invoke(Requests.SetTeam.Name, { HeroUids = heroUids, PetUid = petUid })
	end,
	LevelUpHero = function(heroUid, levels)
		return invoke(Requests.LevelUpHero.Name, { HeroUid = heroUid, Levels = levels, TxId = newTxId() })
	end,
	LevelUpPet = function(petUid, levels)
		return invoke(Requests.LevelUpPet.Name, { PetUid = petUid, Levels = levels, TxId = newTxId() })
	end,
	MergeDuplicates = function(targetUid, materialUids)
		return invoke(Requests.MergeDuplicates.Name, {
			TargetUid = targetUid,
			MaterialUids = materialUids,
			TxId = newTxId(),
		})
	end,
	AwakenHero = function(heroUid)
		return invoke(Requests.AwakenHero.Name, { HeroUid = heroUid, TxId = newTxId() })
	end,
	EquipGear = function(gearUid, heroUid)
		return invoke(Requests.EquipGear.Name, { GearUid = gearUid, HeroUid = heroUid, TxId = newTxId() })
	end,
	UnequipGear = function(gearUid)
		return invoke(Requests.UnequipGear.Name, { GearUid = gearUid, TxId = newTxId() })
	end,
	ReforgeGear = function(gearUid)
		return invoke(Requests.ReforgeGear.Name, { GearUid = gearUid, TxId = newTxId() })
	end,
	EquipCrest = function(crestUid, heroUid)
		return invoke(Requests.EquipCrest.Name, { CrestUid = crestUid, HeroUid = heroUid, TxId = newTxId() })
	end,
	UnequipCrest = function(crestUid)
		return invoke(Requests.UnequipCrest.Name, { CrestUid = crestUid, TxId = newTxId() })
	end,
	RerollCrest = function(crestUid, lockedSlots)
		return invoke(Requests.RerollCrest.Name, { CrestUid = crestUid, LockedSlots = lockedSlots, TxId = newTxId() })
	end,
	LockUnit = function(uid, locked)
		return invoke(Requests.LockUnit.Name, { Uid = uid, Locked = locked })
	end,
	SellUnits = function(uids)
		return invoke(Requests.SellUnits.Name, { Uids = uids, TxId = newTxId() })
	end,
	StartBattle = function(stageId)
		return invoke(Requests.StartBattle.Name, { StageId = stageId })
	end,
	RetreatBattle = function(battleId)
		return invoke(Requests.RetreatBattle.Name, { BattleId = battleId })
	end,
	ClaimQuest = function(questId)
		return invoke(Requests.ClaimQuest.Name, { QuestId = questId })
	end,
	ClaimDailyLogin = function()
		return invoke(Requests.ClaimDailyLogin.Name, {})
	end,
	ClaimIndexMilestone = function(milestoneId)
		return invoke(Requests.ClaimIndexMilestone.Name, { MilestoneId = milestoneId })
	end,
	EquipTitle = function(titleId)
		return invoke(Requests.EquipTitle.Name, { TitleId = titleId })
	end,

	GetRaidOverview = function()
		return invoke(Requests.GetRaidOverview.Name, {})
	end,
	CreateRaidRoom = function(raidId, difficulty, visibility)
		return invoke(
			Requests.CreateRaidRoom.Name,
			{ RaidId = raidId, Difficulty = difficulty, Visibility = visibility }
		)
	end,
	JoinRaidRoom = function(roomId)
		return invoke(Requests.JoinRaidRoom.Name, { RoomId = roomId })
	end,
	LeaveRaidRoom = function()
		return invoke(Requests.LeaveRaidRoom.Name, {})
	end,
	SetRaidReady = function(ready)
		return invoke(Requests.SetRaidReady.Name, { Ready = ready })
	end,
	KickRaidMember = function(userId)
		return invoke(Requests.KickRaidMember.Name, { UserId = userId })
	end,
	StartRaid = function()
		return invoke(Requests.StartRaid.Name, { TxId = newTxId() })
	end,
	StartInfinite = function(fromCheckpoint)
		return invoke(Requests.StartInfinite.Name, { FromCheckpoint = fromCheckpoint, TxId = newTxId() })
	end,
	GetInfiniteOverview = function()
		return invoke(Requests.GetInfiniteOverview.Name, {})
	end,
	GetWorldBossState = function()
		return invoke(Requests.GetWorldBossState.Name, {})
	end,
	JoinWorldBoss = function()
		return invoke(Requests.JoinWorldBoss.Name, { TxId = newTxId() })
	end,
	ClaimWorldBossReward = function()
		return invoke(Requests.ClaimWorldBossReward.Name, { TxId = newTxId() })
	end,
	GetPvPOverview = function()
		return invoke(Requests.GetPvPOverview.Name, {})
	end,
	ChallengePvP = function(opponentUserId)
		return invoke(Requests.ChallengePvP.Name, { OpponentUserId = opponentUserId, TxId = newTxId() })
	end,

	GetGuild = function()
		return invoke(Requests.GetGuild.Name, {})
	end,
	SearchGuilds = function(query)
		return invoke(Requests.SearchGuilds.Name, { Query = query })
	end,
	CreateGuild = function(name, tag)
		return invoke(Requests.CreateGuild.Name, { Name = name, Tag = tag, TxId = newTxId() })
	end,
	JoinGuild = function(guildId)
		return invoke(Requests.JoinGuild.Name, { GuildId = guildId })
	end,
	InviteToGuild = function(userId)
		return invoke(Requests.InviteToGuild.Name, { UserId = userId })
	end,
	RespondGuildInvite = function(guildId, accept)
		return invoke(Requests.RespondGuildInvite.Name, { GuildId = guildId, Accept = accept })
	end,
	LeaveGuild = function()
		return invoke(Requests.LeaveGuild.Name, {})
	end,
	SetGuildRole = function(userId, role)
		return invoke(Requests.SetGuildRole.Name, { UserId = userId, Role = role })
	end,
	KickGuildMember = function(userId)
		return invoke(Requests.KickGuildMember.Name, { UserId = userId })
	end,
	SetGuildOpen = function(open)
		return invoke(Requests.SetGuildOpen.Name, { Open = open })
	end,
	ContributeGuild = function(gold)
		return invoke(Requests.ContributeGuild.Name, { Gold = gold, TxId = newTxId() })
	end,
	ClaimGuildMission = function(missionId)
		return invoke(Requests.ClaimGuildMission.Name, { MissionId = missionId, TxId = newTxId() })
	end,
	AttackGuildBoss = function()
		return invoke(Requests.AttackGuildBoss.Name, { TxId = newTxId() })
	end,
	BuyGuildShopItem = function(itemId)
		return invoke(Requests.BuyGuildShopItem.Name, { ItemId = itemId, TxId = newTxId() })
	end,

	RequestTrade = function(userId)
		return invoke(Requests.RequestTrade.Name, { UserId = userId })
	end,
	RespondTrade = function(tradeId, accept)
		return invoke(Requests.RespondTrade.Name, { TradeId = tradeId, Accept = accept })
	end,
	SetTradeOffer = function(tradeId, items, marketShards)
		return invoke(Requests.SetTradeOffer.Name, { TradeId = tradeId, Items = items, MarketShards = marketShards })
	end,
	ConfirmTrade = function(tradeId, confirmed)
		return invoke(Requests.ConfirmTrade.Name, { TradeId = tradeId, Confirmed = confirmed })
	end,
	CancelTrade = function(tradeId)
		return invoke(Requests.CancelTrade.Name, { TradeId = tradeId })
	end,
	GetAuctionOverview = function()
		return invoke(Requests.GetAuctionOverview.Name, {})
	end,
	SearchAuction = function(kind, rarity, sort, page)
		return invoke(Requests.SearchAuction.Name, { Kind = kind, Rarity = rarity, Sort = sort, Page = page })
	end,
	PreviewAuctionListing = function(item, price)
		return invoke(Requests.PreviewAuctionListing.Name, { Item = item, Price = price })
	end,
	CreateAuctionListing = function(item, price)
		return invoke(Requests.CreateAuctionListing.Name, { Item = item, Price = price, TxId = newTxId() })
	end,
	CancelAuctionListing = function(listingId)
		return invoke(Requests.CancelAuctionListing.Name, { ListingId = listingId, TxId = newTxId() })
	end,
	BuyAuctionListing = function(listingId)
		return invoke(Requests.BuyAuctionListing.Name, { ListingId = listingId, TxId = newTxId() })
	end,
	ClaimMail = function(mailId)
		return invoke(Requests.ClaimMail.Name, { MailId = mailId, TxId = newTxId() })
	end,
	ClaimAllMail = function()
		return invoke(Requests.ClaimAllMail.Name, { TxId = newTxId() })
	end,

	UseUltimate = function(battleId, slot)
		fire(NetworkSchema.ClientEvents.UseUltimate.Name, { BattleId = battleId, Slot = slot })
	end,
	SendActivityPing = function(inputCount)
		fire(NetworkSchema.ClientEvents.ActivityPing.Name, { InputCount = inputCount })
	end,

	ProfilePatch = profilePatch,
	SessionUpdate = sessionUpdate,
	BattleStart = battleStart,
	CombatTick = combatTick,
	Notify = notify,
	RewardPopup = rewardPopup,
	BadgeAwarded = badgeAwarded,
	RaidRoomUpdate = raidRoomUpdate,
	RaidProgress = raidProgress,
	RaidSummary = raidSummary,
	PvPResult = pvpResult,
	WorldBossUpdate = worldBossUpdate,
	GuildUpdate = guildUpdate,
	GuildInviteReceived = guildInviteReceived,
	TradeUpdate = tradeUpdate,
	TradeRequestReceived = tradeRequestReceived,
}

return NetworkClient
