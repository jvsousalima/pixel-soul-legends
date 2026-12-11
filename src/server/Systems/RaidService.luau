--!strict
--[[
	RaidService.luau — Raids co-op (1 a 4 jogadores) contra um chefe com HP COMPARTILHADO (Agente 3, Wave 2A).

	Salas
	- As salas vivem só na memória do servidor (RoomId único). TUDO que precisa sobreviver a reset de servidor/VIP
	  fica em Profile.Modes: entradas diárias (RaidDayKey = floor(os.time()/86400)), cooldowns "<RaidId>:<Dif>" em
	  os.time(), RaidBestDifficulty. Fechar e reabrir um VIP Server nunca devolve entradas nem zera cooldowns.
	- Visibilidade: Solo (1 jogador, não listada), Public, Friends (só amigos do líder; Player:IsFriendsWithAsync em
	  pcall com cache; falha na verificação = acesso negado). Em Servidor Privado só o dono cria sala Public/Friends.
	- Líder: CreateRaidRoom/StartRaid/KickRaidMember. Qualquer mudança de membros zera todos os Ready (ninguém é
	  trocado "escondido" depois do pronto). Líder que sai no Lobby promove o membro mais antigo ou fecha a sala.
	- StartRaid (só o líder, 1 a 4 membros, todos Ready): trava TODOS os membros no PlayerLockService (ordem de
	  UserId), valida desbloqueio/cooldown/entradas/time/"sem outra batalha" de cada um, cria os combates e SÓ ENTÃO
	  consome 1 entrada de cada membro (tudo-ou-nada). TxId duplicado = resposta em cache (NetworkService): nunca
	  consome duas entradas.

	Combate
	- Cada jogador roda o PRÓPRIO combate no CombatEngine (seu time x o mesmo chefe). O dano EFETIVO dos aliados
	  (External.OnAllyDamage) reduz o HP global da sala; o dano dos outros chega ao chefe local por
	  CombatEngine.ApplyExternalBossDamage (agrupado a cada ProgressReplicationSeconds). RaidProgress (BossHp, Fase,
	  placar) sai nesse mesmo ritmo.
	- Fase 2 aos Phase2HpFraction (EXATAMENTE uma vez): CombatEngine.SetBossPhase em todos os combates da sala
	  (AttackUp/SpeedUp permanentes = evento StatusApplied visível; Interrupt mais valioso) + Notify + RaidProgress.
	- Mecânica por raid: Burn em área e fúria (ember), escudo erguido pelo Telegraph quebrado por Interrupt/Shield
	  Break (tide), Telegraphs rápidos que premiam a Ultimate Combinada manual (eclipse). Ver RaidCatalog.
	- Vitória: HP global 0. Derrota: TimeLimitSeconds (tempo REAL) ou todos mortos/saíram. Quem desconecta mantém o
	  dano já causado (ranking); a sala continua.

	Fim
	- RaidSummary com ranking e MVP. Recompensa SÓ para vitória e jogador qualificado (dano >= MinDamageSharePercent
	  do total): dano 0 / AFK / alt parado não recebe nada. Drops via ProgressionService.GrantGear/GrantCrest dentro
	  do lock do jogador; inventário cheio converte o item em ouro de venda (avisa) sem perder o resto.
	  Recompensa sem boosts (Friend/VIP/2x): MarketShards entra na economia só pela tabela da raid.
	- Stats.RaidsCleared / AbyssRaidsCleared + GameEvents.BattleEnded(Mode "Raid") => badges FirstRaid/AbyssRaid
	  (regras já existentes no BadgeAwardService) e missões ClearRaids.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local RaidCatalog = require("@game/ReplicatedStorage/Shared/Constants/RaidCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local PlayerLockService = require("../Core/PlayerLockService") :: ServiceTypes.PlayerLockServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local PrivateServerService = require("../Core/PrivateServerService") :: ServiceTypes.PrivateServerServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi
local EventSender = require("./EventSender")
local CombatEngine = require("./CombatEngine")
local TeamService = require("./TeamService")

-- Dependência explícita permitida (mesmo Agente 3): concessão de itens dentro do lock do jogador.
type ProgressionApi = {
	GrantGear: (
		player: Player,
		gearId: string,
		source: Types.AcquisitionSource,
		options: { ForceSoulbound: boolean?, PaidOrigin: boolean?, Rng: Random? }?
	) -> (string?, Types.ErrorCode?),
	GrantCrest: (
		player: Player,
		crestId: string,
		source: Types.AcquisitionSource,
		options: { ForceSoulbound: boolean?, PaidOrigin: boolean?, Rng: Random? }?
	) -> (string?, Types.ErrorCode?),
}
local ProgressionService = require("./ProgressionService") :: ProgressionApi

type RaidDifficulty = Types.RaidDifficulty
type RewardBundle = Types.RewardBundle

type Member = {
	Player: Player,
	UserId: number,
	Name: string,
	Ready: boolean,
	JoinedAt: number,
	TeamPower: number,
	Damage: number,
	BattleId: string?,
	BattleDone: boolean, -- o combate local acabou (morte, saída, fim da sala)
	Left: boolean, -- saiu/recuou depois do início (mantém dano e elegibilidade)
	ExternalPending: number, -- dano dos aliados ainda não aplicado ao chefe local
	Summary: CombatEngine.BattleSummary?,
}

type Room = {
	Id: string,
	RaidId: string,
	Difficulty: RaidDifficulty,
	Visibility: Types.RaidRoomVisibility,
	State: Types.RaidRoomState,
	LeaderUserId: number,
	Members: { Member },
	LastActivity: number, -- os.clock
	-- Combate
	BossMaxHp: number,
	BossHp: number,
	Phase: number,
	Phase2Triggers: number,
	TotalDamage: number,
	StartedClock: number,
	Finishing: boolean,
	SettlePending: number,
	Starting: boolean, -- StartRaid esperando os locks: a sala não aceita Join/Kick
}

type FriendEntry = { Value: boolean, At: number }

local RAID = GameConstants.Raid
local FRIEND_CACHE_SECONDS = 120
local LOCK_RETRY_ATTEMPTS = 12
local LOCK_RETRY_SECONDS = 0.25
-- Teto de ticks do combate local: o tempo é controlado pelo serviço (relógio real); isto só impede o Timeout do
-- engine antes do limite mesmo a 3x.
local MAX_BATTLE_TICKS = math.ceil(RAID.TimeLimitSeconds / GameConstants.Combat.TickSeconds)
		* GameConstants.Combat.MaxStepsPerTick
	+ 200
local PROGRESS_DAMAGE_ROWS = 4

local trove = Trove.new()
local rooms: { [string]: Room } = {}
local roomOfPlayer: { [Player]: Room } = {}
local battleIndex: { [string]: { Room: Room, Member: Member } } = {}
local friendCache: { [number]: { [number]: FriendEntry } } = {}
local roomCounter = 0
local loopRunning = false
local started = false
local hpScale = 1

local GEAR_SELL_GOLD: { [string]: number } = GameConstants.GearSystem.SellGoldByRarity :: any
local CREST_SELL_GOLD: { [string]: number } = GameConstants.CrestSystem.SellGoldByRarity :: any

local RaidService = {}

-- =====================================================================
-- Utilidades
-- =====================================================================

local function isBusy<T>(response: Types.Response<T>): boolean
	return not response.Ok and response.Error == "Busy"
end

-- RunLocked com retentativa: o fim da sala acontece fora de um Request, então o lock pode estar ocupado.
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

local function findMember(room: Room, userId: number): Member?
	for _, member in room.Members do
		if member.UserId == userId then
			return member
		end
	end
	return nil
end

local function liveMembers(room: Room): { Member }
	local list: { Member } = {}
	for _, member in room.Members do
		if not member.Left then
			table.insert(list, member)
		end
	end
	return list
end

local function refreshPower(member: Member)
	if member.Player.Parent ~= nil then
		member.TeamPower = TeamService.GetTeamPower(member.Player)
	end
end

local function viewOf(room: Room): Types.RaidRoomView
	local members: { Types.RaidMemberView } = {}
	for _, member in liveMembers(room) do
		table.insert(members, {
			UserId = member.UserId,
			Name = member.Name,
			TeamPower = member.TeamPower,
			Ready = member.Ready or member.UserId == room.LeaderUserId,
			IsLeader = member.UserId == room.LeaderUserId,
		})
	end
	return {
		RoomId = room.Id,
		RaidId = room.RaidId,
		Difficulty = room.Difficulty,
		Visibility = room.Visibility,
		State = room.State,
		LeaderUserId = room.LeaderUserId,
		MaxMembers = if room.Visibility == "Solo" then 1 else RAID.MaxMembers,
		Members = members,
	}
end

local function broadcastRoom(room: Room)
	local view = viewOf(room)
	for _, member in liveMembers(room) do
		EventSender.Send(member.Player, "RaidRoomUpdate", view)
	end
end

local function touch(room: Room)
	room.LastActivity = os.clock()
end

local function resetReady(room: Room)
	for _, member in room.Members do
		member.Ready = false
	end
end

-- Amizade com cache e pcall. nil = não foi possível verificar (o chamador nega o acesso).
local function areFriends(leader: Player, other: Player): boolean?
	if leader == other then
		return true
	end
	local perLeader = friendCache[leader.UserId]
	if perLeader == nil then
		perLeader = {}
		friendCache[leader.UserId] = perLeader
	end
	local cached = perLeader[other.UserId]
	if cached ~= nil and os.clock() - cached.At < FRIEND_CACHE_SECONDS then
		return cached.Value
	end
	local ok, result = pcall(function(): boolean
		return leader:IsFriendsWithAsync(other.UserId)
	end)
	if not ok or type(result) ~= "boolean" then
		return nil
	end
	local current = friendCache[leader.UserId]
	if current ~= nil then
		current[other.UserId] = { Value = result, At = os.clock() }
	end
	return result
end

local function leaderPlayer(room: Room): Player?
	local leader = findMember(room, room.LeaderUserId)
	if leader == nil or leader.Player.Parent == nil then
		return nil
	end
	return leader.Player
end

-- Retorna (código, mensagem) se o jogador NÃO pode entrar nesta raid/dificuldade agora; nil se pode.
local function eligibilityFailure(
	player: Player,
	profile: Types.ProfileData,
	raidId: string,
	difficulty: string
): (Types.ErrorCode?, string?)
	if not RaidCatalog.IsUnlocked(profile.Modes, profile.Account.Level, raidId, difficulty) then
		return "Locked", RaidCatalog.UnlockText(raidId, difficulty)
	end
	local now = os.time()
	if now < (profile.Modes.RaidCooldownUntil[RaidCatalog.CooldownKey(raidId, difficulty)] or 0) then
		return "Cooldown", "raid em recarga"
	end
	if RaidCatalog.EntriesLeft(profile.Modes, now) <= 0 then
		return "RequirementNotMet", "sem entradas diárias de raid"
	end
	if TeamService.BuildCombatants(player) == nil then
		return "RequirementNotMet", "monte um time com pelo menos um herói"
	end
	return nil, nil
end

-- =====================================================================
-- Salas
-- =====================================================================

local ensureLoop: () -> ()
local refundEntry: (member: Member, profile: Types.ProfileData) -> ()
local refunded: { [Member]: boolean } = setmetatable({}, { __mode = "k" }) :: any

local function dropBattleIndex(room: Room)
	for _, member in room.Members do
		if member.BattleId ~= nil then
			battleIndex[member.BattleId] = nil
		end
	end
end

-- Remove a sala e avisa os membros presentes (RaidRoomUpdate nil).
local function closeRoom(room: Room)
	if rooms[room.Id] == nil then
		return
	end
	rooms[room.Id] = nil
	dropBattleIndex(room)
	for _, member in room.Members do
		if roomOfPlayer[member.Player] == room then
			roomOfPlayer[member.Player] = nil
			EventSender.Send(member.Player, "RaidRoomUpdate", nil)
		end
	end
end

-- Tira um membro do Lobby. Líder que sai promove o mais antigo ou fecha a sala.
local function removeFromLobby(room: Room, member: Member, notify: boolean)
	local index = table.find(room.Members, member)
	if index ~= nil then
		table.remove(room.Members, index)
	end
	if roomOfPlayer[member.Player] == room then
		roomOfPlayer[member.Player] = nil
	end
	if notify then
		EventSender.Send(member.Player, "RaidRoomUpdate", nil)
	end
	if #room.Members == 0 then
		closeRoom(room)
		return
	end
	if member.UserId == room.LeaderUserId then
		local oldest = room.Members[1]
		for _, other in room.Members do
			if other.JoinedAt < oldest.JoinedAt then
				oldest = other
			end
		end
		room.LeaderUserId = oldest.UserId
	end
	resetReady(room)
	touch(room)
	broadcastRoom(room)
end

-- =====================================================================
-- Combate: dano compartilhado, Fase 2 e fim
-- =====================================================================

local function activeBattleMembers(room: Room): { Member }
	local list: { Member } = {}
	for _, member in room.Members do
		if member.BattleId ~= nil and not member.BattleDone then
			table.insert(list, member)
		end
	end
	return list
end

local function progressView(room: Room): Types.RaidProgressView
	local sorted: { Member } = table.clone(room.Members)
	table.sort(sorted, function(a: Member, b: Member): boolean
		if a.Damage ~= b.Damage then
			return a.Damage > b.Damage
		end
		return a.JoinedAt < b.JoinedAt
	end)
	local damage: { Types.RaidDamageEntry } = {}
	for index = 1, math.min(#sorted, PROGRESS_DAMAGE_ROWS) do
		local member = sorted[index]
		table.insert(damage, { UserId = member.UserId, Name = member.Name, Damage = math.floor(member.Damage) })
	end
	return {
		RoomId = room.Id,
		BossHp = math.max(0, math.ceil(room.BossHp)),
		BossMaxHp = room.BossMaxHp,
		Phase = room.Phase,
		Damage = damage,
		ElapsedSeconds = math.floor(math.max(0, os.clock() - room.StartedClock)),
	}
end

local function sendProgress(room: Room)
	local view = progressView(room)
	for _, member in room.Members do
		if not member.Left then
			EventSender.Send(member.Player, "RaidProgress", view)
		end
	end
end

-- Aplica ao chefe local de cada combate o dano que os OUTROS jogadores causaram desde o último envio.
local function flushExternalDamage(room: Room)
	for _, member in activeBattleMembers(room) do
		local pending = member.ExternalPending
		if pending > 0 then
			member.ExternalPending = 0
			CombatEngine.ApplyExternalBossDamage(member.BattleId :: string, pending)
		end
	end
end

local function enterPhaseTwo(room: Room)
	room.Phase = 2
	room.Phase2Triggers += 1
	local attackBonus, speedBonus, extra = RaidCatalog.Phase2Tuning(room.RaidId)
	for _, member in activeBattleMembers(room) do
		CombatEngine.SetBossPhase(member.BattleId :: string, {
			AttackBonus = attackBonus,
			SpeedBonus = speedBonus,
			BossTuning = extra,
		})
		NetworkService.Notify(member.Player, "Warning", "RaidPhase2", "O chefe entrou na Fase 2: fúria total!")
	end
	sendProgress(room)
end

local settleRoom: (room: Room, victory: boolean, reason: string) -> ()

local function finishRoom(room: Room, victory: boolean, reason: string)
	if room.Finishing then
		return
	end
	room.Finishing = true
	room.State = "Finished"
	for _, member in room.Members do
		local battleId = member.BattleId
		if battleId ~= nil and not member.BattleDone then
			CombatEngine.Conclude(battleId, victory, reason)
			member.BattleDone = true
		end
	end
	task.spawn(settleRoom, room, victory, reason)
end

local function onAllyDamage(room: Room, member: Member, damage: number)
	if room.Finishing or room.State ~= "InProgress" or damage ~= damage or damage <= 0 then
		return
	end
	local applied = math.min(damage, room.BossHp)
	if applied <= 0 then
		return
	end
	room.BossHp -= applied
	room.TotalDamage += applied
	member.Damage += applied
	for _, other in room.Members do
		if other ~= member then
			other.ExternalPending += applied
		end
	end
	if room.BossHp <= 0 then
		room.BossHp = 0
		finishRoom(room, true, "Victory")
		return
	end
	if room.Phase == 1 and room.BossHp <= room.BossMaxHp * RAID.Phase2HpFraction then
		enterPhaseTwo(room)
	end
end

local function allBattlesDone(room: Room): boolean
	for _, member in room.Members do
		if member.BattleId ~= nil and not member.BattleDone then
			return false
		end
	end
	return true
end

local function onMemberBattleEnded(room: Room, member: Member, summary: CombatEngine.BattleSummary?)
	member.BattleDone = true
	if summary ~= nil then
		member.Summary = summary
	end
	if room.Finishing then
		return
	end
	-- Vitória do combate local com HP global ainda > 0 (o dano dos aliados chega em lotes): o chefe local morreu, então o
	-- restante conta como dano deste membro. Nunca finaliza como Wipe com membros vencendo.
	if summary ~= nil and summary.Victory and room.State == "InProgress" and room.BossHp > 0 then
		onAllyDamage(room, member, room.BossHp)
		if room.Finishing then
			return
		end
	end
	-- Combate local terminou sozinho (todos os heróis caíram): fecha a tela dele agora. A recompensa só sai no fim.
	if summary ~= nil and member.BattleId ~= nil then
		local battleId = member.BattleId :: string
		task.defer(function()
			CombatEngine.FinalizeBattle(battleId, {}, 0)
		end)
	end
	if allBattlesDone(room) then
		finishRoom(room, false, "Wipe")
	end
end

-- =====================================================================
-- Liquidação (dentro do lock de cada jogador)
-- =====================================================================

type RankInfo = { Entry: Types.RaidRankEntry, Member: Member }

local function buildRanking(room: Room, victory: boolean): ({ RankInfo }, { Types.RaidRankEntry })
	local sorted: { Member } = table.clone(room.Members)
	table.sort(sorted, function(a: Member, b: Member): boolean
		if a.Damage ~= b.Damage then
			return a.Damage > b.Damage
		end
		return a.JoinedAt < b.JoinedAt
	end)
	local total = 0
	for _, member in sorted do
		total += member.Damage
	end
	local infos: { RankInfo } = {}
	local entries: { Types.RaidRankEntry } = {}
	local mvpGiven = false
	for _, member in sorted do
		local qualified = RaidCatalog.Qualifies(member.Damage, total)
		local isMvp = victory and qualified and not mvpGiven
		if isMvp then
			mvpGiven = true
		end
		local entry: Types.RaidRankEntry = {
			UserId = member.UserId,
			Name = member.Name,
			Damage = math.floor(member.Damage),
			SharePercent = if total > 0 then math.floor(member.Damage / total * 1000) / 10 else 0,
			Qualified = qualified,
			IsMvp = isMvp,
		}
		table.insert(infos, { Entry = entry, Member = member })
		table.insert(entries, entry)
	end
	return infos, entries
end

local RAID_BADGES = { "FirstRaid", "AbyssRaid" }

-- Concede recompensa/Stats de UM membro. Chamar DENTRO do lock do jogador.
local function settleInsideLock(
	room: Room,
	member: Member,
	entry: Types.RaidRankEntry,
	victory: boolean,
	loot: RaidCatalog.LootResult?,
	result: { Reward: RewardBundle?, Gear: { string }, Crests: { string }, Badges: { string } }
)
	local player = member.Player
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return
	end
	local summary = member.Summary
	local rewarded = victory and entry.Qualified
	local awardedBefore: { [string]: boolean } = {}
	for _, key in RAID_BADGES do
		awardedBefore[key] = profile.Badges.Awarded[key] ~= nil
	end

	if summary ~= nil then
		profile.Stats.UltimatesUsed += summary.UltimatesUsed
		profile.Stats.InterruptsLanded += summary.InterruptsLanded
	end

	local firstClear = false
	if rewarded and loot ~= nil then
		profile.Stats.BattlesWon += 1
		profile.Stats.RaidsCleared += 1
		if room.Difficulty == "Abyss" then
			profile.Stats.AbyssRaidsCleared += 1
		end
		local index = RaidCatalog.DifficultyIndex(room.Difficulty)
		local best = profile.Modes.RaidBestDifficulty[room.RaidId] or 0
		firstClear = index > best
		profile.Modes.RaidBestDifficulty[room.RaidId] = math.max(best, index)
		profile.Modes.RaidCooldownUntil[RaidCatalog.CooldownKey(room.RaidId, room.Difficulty)] = os.time()
			+ RaidCatalog.CooldownSeconds(room.Difficulty)

		local gold = loot.Bundle.Gold or 0
		if entry.IsMvp then
			gold = math.floor(gold * (1 + RAID.MvpGoldBonus))
		end
		local deliveredGear: { string } = {}
		local deliveredCrests: { string } = {}
		local missed: { string } = {}
		for _, gearId in loot.GearIds do
			local uid = ProgressionService.GrantGear(player, gearId, "Raid", nil)
			local def = GearCatalog.ById[gearId]
			if uid ~= nil then
				table.insert(deliveredGear, gearId)
			elseif def ~= nil then
				gold += GEAR_SELL_GOLD[def.Rarity] or 0
				table.insert(missed, def.Name)
			end
		end
		for _, crestId in loot.CrestIds do
			local uid = ProgressionService.GrantCrest(player, crestId, "Raid", nil)
			local def = CrestCatalog.ById[crestId]
			if uid ~= nil then
				table.insert(deliveredCrests, crestId)
			elseif def ~= nil then
				gold += CREST_SELL_GOLD[def.Rarity] or 0
				table.insert(missed, def.Name)
			end
		end
		if #missed > 0 then
			warn(
				`[RaidService] inventário cheio de {player.UserId}: convertido em ouro ({table.concat(missed, ", ")})`
			)
			NetworkService.Notify(
				player,
				"Warning",
				"RaidDropFull",
				"Inventário cheio: "
					.. table.concat(missed, ", ")
					.. " virou ouro. Libere espaço antes da próxima raid."
			)
		end
		local grantResult = EconomyService.Grant(player, {
			Gold = gold,
			MarketShards = loot.Bundle.MarketShards,
			AccountXp = loot.Bundle.AccountXp,
		}, {
			Source = "Raid",
			Reason = `Raid:{room.RaidId}:{room.Difficulty}`,
			ApplyBoosts = false,
			ShowPopup = true,
		})
		local granted: RewardBundle = table.clone(grantResult.Granted)
		granted.GearIds = deliveredGear
		result.Reward = granted
		result.Gear = deliveredGear
		result.Crests = deliveredCrests
	end

	DataService.PushSection(player, "Stats")
	local battleResult: ServiceTypes.BattleResult = {
		StageId = `{room.RaidId}:{room.Difficulty}`,
		Mode = "Raid",
		Victory = rewarded,
		Stars = if summary ~= nil then summary.Stars else 0,
		FirstClear = firstClear,
		UltimatesUsed = if summary ~= nil then summary.UltimatesUsed else 0,
		InterruptsLanded = if summary ~= nil then summary.InterruptsLanded else 0,
		DurationTicks = if summary ~= nil then summary.DurationTicks else 0,
	}
	GameEvents.BattleEnded:Fire(player, battleResult)
	for _, key in RAID_BADGES do
		if not awardedBefore[key] and profile.Badges.Awarded[key] ~= nil then
			table.insert(result.Badges, key)
		end
	end
end

local function cleanupRoom(room: Room)
	rooms[room.Id] = nil
	dropBattleIndex(room)
	for _, member in room.Members do
		if roomOfPlayer[member.Player] == room then
			roomOfPlayer[member.Player] = nil
			EventSender.Send(member.Player, "RaidRoomUpdate", nil)
		end
	end
end

local function settleMember(
	room: Room,
	member: Member,
	entry: Types.RaidRankEntry,
	ranking: { Types.RaidRankEntry },
	victory: boolean,
	loot: RaidCatalog.LootResult?
)
	local player = member.Player
	local result = {
		Reward = nil :: RewardBundle?,
		Gear = {} :: { string },
		Crests = {} :: { string },
		Badges = {} :: { string },
	}
	if player.Parent ~= nil and DataService.GetProfile(player) ~= nil then
		local response = runLockedWithRetry(player, function()
			settleInsideLock(room, member, entry, victory, loot, result)
			return NetworkSchema.Ok(true)
		end)
		if not response.Ok then
			warn(`[RaidService] não foi possível liquidar {player.UserId} em {room.Id}: {response.Message}`)
		end
	end
	-- Fecha a tela de batalha com a recompensa (se o combate ainda aguarda o Finalize).
	local battleId = member.BattleId
	if battleId ~= nil then
		local stars = if member.Summary ~= nil then member.Summary.Stars else 0
		CombatEngine.FinalizeBattle(battleId, result.Reward or {}, stars)
	end
	local summaryView: Types.RaidSummaryView = {
		RoomId = room.Id,
		RaidId = room.RaidId,
		Difficulty = room.Difficulty,
		Victory = victory,
		Ranking = ranking,
		MyReward = result.Reward,
		GearDropIds = result.Gear,
		CrestDropIds = result.Crests,
		BadgeIds = result.Badges,
	}
	EventSender.Send(player, "RaidSummary", summaryView)
	if victory and entry.IsMvp then
		NetworkService.Notify(player, "Success", "RaidMvp", "Você foi o MVP da raid!")
	end
end

function settleRoom(room: Room, victory: boolean, _reason: string)
	local infos, ranking = buildRanking(room, victory)
	local rng = Random.new()
	local pending = #infos
	room.SettlePending = pending
	for _, info in infos do
		local member = info.Member
		local entry = info.Entry
		local loot: RaidCatalog.LootResult? = nil
		if victory and entry.Qualified then
			loot = RaidCatalog.RollLoot(room.RaidId, room.Difficulty, rng :: any)
		end
		task.spawn(function()
			local ok, err = pcall(function(): string?
				settleMember(room, member, entry, ranking, victory, loot)
				return nil
			end)
			if not ok then
				warn(`[RaidService] erro ao liquidar {member.UserId} em {room.Id}: {tostring(err)}`)
				if member.BattleId ~= nil then
					CombatEngine.FinalizeBattle(member.BattleId :: string, {}, 0)
				end
			end
			room.SettlePending -= 1
			if room.SettlePending <= 0 then
				cleanupRoom(room)
			end
		end)
	end
	if #infos == 0 then
		cleanupRoom(room)
	end
end

-- =====================================================================
-- Loop (progresso, dano compartilhado, tempo-limite e salas ociosas)
-- =====================================================================

local function tickRoom(room: Room, now: number)
	if room.State == "Lobby" then
		if now - room.LastActivity >= RAID.RoomIdleTimeoutSeconds then
			closeRoom(room)
		end
	elseif room.State == "InProgress" and not room.Finishing then
		flushExternalDamage(room)
		if now - room.StartedClock >= RAID.TimeLimitSeconds then
			finishRoom(room, false, "Timeout")
		else
			sendProgress(room)
		end
	end
end

local function loop()
	while next(rooms) ~= nil do
		task.wait(RAID.ProgressReplicationSeconds)
		local now = os.clock()
		local snapshot: { Room } = {}
		for _, room in rooms do
			table.insert(snapshot, room)
		end
		for _, room in snapshot do
			if rooms[room.Id] ~= nil then
				local ok, err = pcall(function(): string?
					tickRoom(room, now)
					return nil
				end)
				if not ok then
					warn(`[RaidService] erro no tick da sala {room.Id}: {tostring(err)}`)
				end
			end
		end
	end
	loopRunning = false
end

function ensureLoop()
	if not loopRunning then
		loopRunning = true
		task.spawn(loop)
	end
end

-- =====================================================================
-- Handlers de rede
-- =====================================================================

local function newMember(player: Player, joinedAt: number): Member
	local member: Member = {
		Player = player,
		UserId = player.UserId,
		Name = player.Name,
		Ready = false,
		JoinedAt = joinedAt,
		TeamPower = 0,
		Damage = 0,
		BattleId = nil,
		BattleDone = false,
		Left = false,
		ExternalPending = 0,
		Summary = nil,
	}
	refreshPower(member)
	return member
end

local function handleOverview(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.RaidOverview>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local now = os.time()
	local defs: { Types.RaidDefView } = {}
	for _, raidId in RaidCatalog.Order do
		local raid = RaidCatalog.ById[raidId]
		local difficulties: { Types.RaidDifficultyView } = {}
		for _, difficulty in RaidCatalog.Difficulties do
			table.insert(difficulties, {
				Difficulty = difficulty :: Types.RaidDifficulty,
				Unlocked = RaidCatalog.IsUnlocked(profile.Modes, profile.Account.Level, raidId, difficulty),
				UnlockText = RaidCatalog.UnlockText(raidId, difficulty),
				LootText = RaidCatalog.LootText(difficulty),
				CooldownUntil = profile.Modes.RaidCooldownUntil[RaidCatalog.CooldownKey(raidId, difficulty)] or 0,
			})
		end
		table.insert(defs, {
			RaidId = raid.Id,
			Name = raid.Name,
			Element = raid.Element,
			Mechanic = raid.Mechanic,
			Difficulties = difficulties,
		})
	end

	local mine = roomOfPlayer[player]
	local listed: { Room } = {}
	for _, room in rooms do
		if room.State == "Lobby" and room.Visibility ~= "Solo" and room ~= mine and #room.Members < RAID.MaxMembers then
			table.insert(listed, room)
		end
	end
	table.sort(listed, function(a: Room, b: Room): boolean
		return a.Id < b.Id
	end)
	local visible: { Types.RaidRoomView } = {}
	for _, room in listed do
		if #visible >= RAID.MaxRoomsListed then
			break
		end
		local show = room.Visibility == "Public"
		if room.Visibility == "Friends" then
			local leader = leaderPlayer(room)
			show = leader ~= nil and areFriends(leader, player) == true
		end
		if show and rooms[room.Id] == room and room.State == "Lobby" then
			table.insert(visible, viewOf(room))
		end
	end
	return NetworkSchema.Ok({
		Raids = defs,
		EntriesLeft = RaidCatalog.EntriesLeft(profile.Modes, now),
		EntriesPerDay = RAID.EntriesPerDay,
		Rooms = visible,
		MyRoom = if mine ~= nil then viewOf(mine) else nil,
	})
end

local function handleCreate(
	player: Player,
	request: NetworkSchema.CreateRaidRoomRequest
): Types.Response<Types.RaidRoomView>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if roomOfPlayer[player] ~= nil then
		return NetworkSchema.Fail("InvalidState", "você já está em uma sala")
	end
	if CombatEngine.GetBattleId(player) ~= nil then
		return NetworkSchema.Fail("Busy", "termine a batalha atual primeiro")
	end
	if request.Visibility ~= "Solo" and PrivateServerService.IsPrivateServer() then
		if not PrivateServerService.GetView(player).IsOwner then
			AntiAbuseService.RecordInvalidState(player, "CreateRaidRoom:NotPrivateOwner")
			return NetworkSchema.Fail("RequirementNotMet", "só o dono do servidor privado cria salas Públicas/Amigos")
		end
	end
	local code: Types.ErrorCode?, message: string? =
		eligibilityFailure(player, profile, request.RaidId, request.Difficulty)
	if code ~= nil then
		return NetworkSchema.Fail(code, message or "indisponível")
	end

	roomCounter += 1
	local joinedAt = os.clock()
	local room: Room = {
		Id = `room{roomCounter}`,
		RaidId = request.RaidId,
		Difficulty = request.Difficulty,
		Visibility = request.Visibility,
		State = "Lobby",
		LeaderUserId = player.UserId,
		Members = {},
		LastActivity = joinedAt,
		BossMaxHp = 0,
		BossHp = 0,
		Phase = 1,
		Phase2Triggers = 0,
		TotalDamage = 0,
		StartedClock = 0,
		Finishing = false,
		SettlePending = 0,
		Starting = false,
	}
	table.insert(room.Members, newMember(player, joinedAt))
	rooms[room.Id] = room
	roomOfPlayer[player] = room
	ensureLoop()
	broadcastRoom(room)
	return NetworkSchema.Ok(viewOf(room))
end

local function handleJoin(
	player: Player,
	request: NetworkSchema.JoinRaidRoomRequest
): Types.Response<Types.RaidRoomView>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if roomOfPlayer[player] ~= nil then
		return NetworkSchema.Fail("InvalidState", "você já está em uma sala")
	end
	if CombatEngine.GetBattleId(player) ~= nil then
		return NetworkSchema.Fail("Busy", "termine a batalha atual primeiro")
	end
	local room = rooms[request.RoomId]
	if room == nil or room.State ~= "Lobby" then
		return NetworkSchema.Fail("NotFound", "sala inexistente ou já iniciada")
	end
	if room.Starting then
		return NetworkSchema.Fail("Busy", "a raid está iniciando")
	end
	if room.Visibility == "Solo" then
		AntiAbuseService.RecordInvalidState(player, "JoinRaidRoom:Solo")
		return NetworkSchema.Fail("RequirementNotMet", "sala individual")
	end
	if room.Visibility == "Friends" then
		local leader = leaderPlayer(room)
		local friend = if leader ~= nil then areFriends(leader, player) else nil
		if friend == nil then
			return NetworkSchema.Fail("NotReady", "não foi possível verificar a amizade agora")
		end
		if not friend then
			AntiAbuseService.RecordInvalidState(player, "JoinRaidRoom:NotFriend")
			return NetworkSchema.Fail("RequirementNotMet", "sala só para amigos do líder")
		end
	end
	-- Reavalia tudo: a verificação de amizade pode ter cedido a vez.
	room = rooms[request.RoomId]
	if room == nil or room.State ~= "Lobby" then
		return NetworkSchema.Fail("NotFound", "sala inexistente ou já iniciada")
	end
	if roomOfPlayer[player] ~= nil then
		return NetworkSchema.Fail("InvalidState", "você já está em uma sala")
	end
	if room.Starting then
		return NetworkSchema.Fail("Busy", "a raid está iniciando")
	end
	if #room.Members >= RAID.MaxMembers then
		return NetworkSchema.Fail("RequirementNotMet", "sala cheia")
	end
	local code: Types.ErrorCode?, message: string? = eligibilityFailure(player, profile, room.RaidId, room.Difficulty)
	if code ~= nil then
		return NetworkSchema.Fail(code, message or "indisponível")
	end
	table.insert(room.Members, newMember(player, os.clock()))
	roomOfPlayer[player] = room
	resetReady(room)
	touch(room)
	broadcastRoom(room)
	return NetworkSchema.Ok(viewOf(room))
end

local function handleLeave(
	player: Player,
	_request: NetworkSchema.EmptyRequest
): Types.Response<NetworkSchema.EmptyResult>
	local room = roomOfPlayer[player]
	if room == nil then
		return NetworkSchema.Ok({})
	end
	local member = findMember(room, player.UserId)
	if member == nil then
		roomOfPlayer[player] = nil
		return NetworkSchema.Ok({})
	end
	if room.State == "Lobby" then
		removeFromLobby(room, member, true)
		return NetworkSchema.Ok({})
	end
	-- Sala em andamento: recua do combate mantendo o dano já causado (continua elegível ao fim).
	member.Left = true
	roomOfPlayer[player] = nil
	local battleId = member.BattleId
	if battleId ~= nil and not member.BattleDone then
		CombatEngine.Stop(battleId, "Retreat")
	end
	member.BattleDone = true
	EventSender.Send(player, "RaidRoomUpdate", nil)
	if room.State == "InProgress" and not room.Finishing and allBattlesDone(room) then
		finishRoom(room, false, "Wipe")
	end
	return NetworkSchema.Ok({})
end

local function handleReady(
	player: Player,
	request: NetworkSchema.SetRaidReadyRequest
): Types.Response<Types.RaidRoomView>
	local room = roomOfPlayer[player]
	if room == nil then
		AntiAbuseService.RecordInvalidState(player, "SetRaidReady:NoRoom")
		return NetworkSchema.Fail("InvalidState", "você não está em uma sala")
	end
	if room.State ~= "Lobby" then
		return NetworkSchema.Fail("InvalidState", "a raid já começou")
	end
	local member = findMember(room, player.UserId)
	if member == nil then
		return NetworkSchema.Fail("InvalidState", "você não está em uma sala")
	end
	member.Ready = request.Ready
	refreshPower(member)
	touch(room)
	broadcastRoom(room)
	return NetworkSchema.Ok(viewOf(room))
end

local function handleKick(
	player: Player,
	request: NetworkSchema.KickRaidMemberRequest
): Types.Response<Types.RaidRoomView>
	local room = roomOfPlayer[player]
	if room == nil then
		AntiAbuseService.RecordInvalidState(player, "KickRaidMember:NoRoom")
		return NetworkSchema.Fail("InvalidState", "você não está em uma sala")
	end
	if room.LeaderUserId ~= player.UserId then
		AntiAbuseService.RecordInvalidState(player, "KickRaidMember:NotLeader")
		return NetworkSchema.Fail("RequirementNotMet", "só o líder pode expulsar")
	end
	if room.State ~= "Lobby" then
		return NetworkSchema.Fail("InvalidState", "a raid já começou")
	end
	if room.Starting then
		return NetworkSchema.Fail("Busy", "a raid está iniciando")
	end
	local target = findMember(room, request.UserId)
	if target == nil or target.UserId == room.LeaderUserId then
		AntiAbuseService.RecordInvalidState(player, "KickRaidMember:BadTarget")
		return NetworkSchema.Fail("NotFound", "membro inexistente")
	end
	removeFromLobby(room, target, true)
	return NetworkSchema.Ok(viewOf(room))
end

-- Trava todos os jogadores (menos `held`, cujo lock já está tomado pelo pipeline do Request) em ordem de UserId.
local function runLockedAll<T>(players: { Player }, held: Player, fn: () -> Types.Response<T>): Types.Response<T>
	local ordered: { Player } = table.clone(players)
	table.sort(ordered, function(a: Player, b: Player): boolean
		return a.UserId < b.UserId
	end)
	local function step(index: number): Types.Response<T>
		if index > #ordered then
			return fn()
		end
		local current = ordered[index]
		if current == held then
			return step(index + 1)
		end
		return PlayerLockService.RunLocked(current, function()
			return step(index + 1)
		end)
	end
	return step(1)
end

local function handleStart(
	player: Player,
	_request: NetworkSchema.TxOnlyRequest
): Types.Response<Types.BattleStartPacket>
	local room = roomOfPlayer[player]
	if room == nil then
		AntiAbuseService.RecordInvalidState(player, "StartRaid:NoRoom")
		return NetworkSchema.Fail("InvalidState", "você não está em uma sala")
	end
	if room.LeaderUserId ~= player.UserId then
		AntiAbuseService.RecordInvalidState(player, "StartRaid:NotLeader")
		return NetworkSchema.Fail("RequirementNotMet", "só o líder pode iniciar")
	end
	if room.State ~= "Lobby" or room.Finishing then
		return NetworkSchema.Fail("InvalidState", "a raid já começou")
	end
	if room.Starting then
		return NetworkSchema.Fail("Busy", "a raid já está iniciando")
	end
	-- Snapshot da composição (UserId + Ready) ANTES de esperar os locks: se algo mudar enquanto esperamos
	-- (líder saiu, alguém entrou/saiu, Ready desmarcado) o início é abortado sem consumir entradas.
	local members: { Member } = table.clone(room.Members)
	if #members < RAID.MinMembers or #members > RAID.MaxMembers then
		return NetworkSchema.Fail("InvalidState", "número de jogadores inválido")
	end
	local snapshot: { { UserId: number, Ready: boolean } } = {}
	local leaderUserId = room.LeaderUserId
	local players: { Player } = {}
	for _, member in members do
		table.insert(snapshot, { UserId = member.UserId, Ready = member.Ready or member.UserId == leaderUserId })
		if member.Player.Parent == nil then
			return NetworkSchema.Fail("InvalidState", "um jogador saiu; tente novamente")
		end
		if member.UserId ~= room.LeaderUserId and not member.Ready then
			return NetworkSchema.Fail("RequirementNotMet", member.Name .. " ainda não está pronto")
		end
		table.insert(players, member.Player)
	end

	room.Starting = true
	local response = runLockedAll(players, player, function(): Types.Response<Types.BattleStartPacket>
		-- Tudo abaixo roda sem yield: a validação e a criação dos combates são atômicas.
		if room.State ~= "Lobby" or rooms[room.Id] ~= room then
			return NetworkSchema.Fail("InvalidState", "a raid já começou")
		end
		if room.LeaderUserId ~= leaderUserId or #room.Members ~= #snapshot then
			return NetworkSchema.Fail("InvalidState", "a sala mudou; tente novamente")
		end
		for index, entry in snapshot do
			local current = room.Members[index]
			if
				current == nil
				or current ~= members[index]
				or current.UserId ~= entry.UserId
				or current.Player.Parent == nil
				or (current.Ready or current.UserId == leaderUserId) ~= entry.Ready
			then
				return NetworkSchema.Fail("InvalidState", "a sala mudou; tente novamente")
			end
		end
		local raid = RaidCatalog.ById[room.RaidId]
		local now = os.time()
		for _, member in members do
			local profile = DataService.GetProfile(member.Player)
			if profile == nil then
				return NetworkSchema.Fail("NotReady", member.Name .. " está carregando")
			end
			if CombatEngine.GetBattleId(member.Player) ~= nil then
				return NetworkSchema.Fail("Busy", member.Name .. " está em outra batalha")
			end
			local code: Types.ErrorCode?, message: string? =
				eligibilityFailure(member.Player, profile, room.RaidId, room.Difficulty)
			if code ~= nil then
				return NetworkSchema.Fail(code, member.Name .. ": " .. (message or "indisponível"))
			end
		end

		local bossMaxHp = 0
		local created: { { Member: Member, BattleId: string, Packet: Types.BattleStartPacket } } = {}
		local function rollback()
			for _, item in created do
				CombatEngine.Stop(item.BattleId, "Error")
			end
		end
		for _, member in members do
			local profile = DataService.GetProfile(member.Player) :: Types.ProfileData
			local team = TeamService.BuildCombatants(member.Player)
			if team == nil then
				rollback()
				return NetworkSchema.Fail("RequirementNotMet", member.Name .. " sem time válido")
			end
			local boss = RaidCatalog.BuildBossSetup(room.RaidId, room.Difficulty, #members, hpScale)
			bossMaxHp = boss.Stats.MaxHp
			local speed = math.clamp(
				math.floor(profile.Settings.BattleSpeed),
				1,
				MonetizationService.GetMaxBattleSpeed(member.Player)
			)
			local params: CombatEngine.BattleParams = {
				StageId = `raid:{room.RaidId}:{room.Difficulty}`,
				ArenaThemeId = raid.ArenaThemeId,
				Allies = team.Allies,
				Waves = { { boss } },
				Speed = speed,
				AutoBattle = profile.Settings.AutoBattle,
				IsEndless = false,
				DummyResetTicks = 0,
				Seed = nil,
				External = {
					OnFinished = function(summary: CombatEngine.BattleSummary)
						onMemberBattleEnded(room, member, summary)
					end,
					OnAllyDamage = function(_battleId: string, damage: number)
						onAllyDamage(room, member, damage)
					end,
				},
				MaxTicks = MAX_BATTLE_TICKS,
				BossTuning = RaidCatalog.Phase1Tuning(room.RaidId),
			}
			local battleId: string?, errorCode: Types.ErrorCode? = CombatEngine.CreateBattle(member.Player, params)
			if battleId == nil then
				rollback()
				return NetworkSchema.Fail(errorCode or "Internal", "não foi possível iniciar a batalha")
			end
			local packet = CombatEngine.GetStartPacket(battleId)
			if packet == nil then
				CombatEngine.Stop(battleId, "Error")
				rollback()
				return NetworkSchema.Fail("Internal", "batalha sem pacote inicial")
			end
			table.insert(created, { Member = member, BattleId = battleId, Packet = packet })
		end

		local leaderItem: { Member: Member, BattleId: string, Packet: Types.BattleStartPacket }? = nil
		for _, item in created do
			if item.Member.Player == player then
				leaderItem = item
			end
		end
		if leaderItem == nil then
			rollback()
			return NetworkSchema.Fail("InvalidState", "o líder não está mais na sala")
		end

		-- Commit: consome 1 entrada de CADA membro e marca a sala em andamento.
		for _, item in created do
			local profile = DataService.GetProfile(item.Member.Player) :: Types.ProfileData
			RaidCatalog.ConsumeEntry(profile.Modes, now)
			item.Member.BattleId = item.BattleId
			battleIndex[item.BattleId] = { Room = room, Member = item.Member }
		end
		room.State = "InProgress"
		room.BossMaxHp = bossMaxHp
		room.BossHp = bossMaxHp
		room.Phase = 1
		room.TotalDamage = 0
		room.StartedClock = os.clock()
		touch(room)

		for _, item in created do
			if item ~= leaderItem then
				NetworkService.SendBattleStart(item.Member.Player, item.Packet)
			end
		end
		broadcastRoom(room)
		sendProgress(room)
		ensureLoop()
		return NetworkSchema.Ok(leaderItem.Packet)
	end)
	room.Starting = false
	return response
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

local function onBattleStopped(player: Player, battleId: string, reason: string)
	local info = battleIndex[battleId]
	if info == nil then
		return
	end
	local room = info.Room
	local member = info.Member
	if member.BattleDone then
		return
	end
	member.BattleDone = true
	if reason == "Retreat" and not room.Finishing then
		member.Left = true
		if roomOfPlayer[player] == room then
			roomOfPlayer[player] = nil
			EventSender.Send(player, "RaidRoomUpdate", nil)
		end
	end
	if room.State == "InProgress" and not room.Finishing and allBattlesDone(room) then
		finishRoom(room, false, "Wipe")
	end
end

-- Devolve a entrada diária (uma única vez por membro) a quem sai sem ter causado dano.
function refundEntry(member: Member, profile: Types.ProfileData)
	if refunded[member] then
		return
	end
	refunded[member] = true
	local modes = profile.Modes
	if modes.RaidDayKey == RaidCatalog.DayKey(os.time()) then
		modes.RaidEntriesUsed = math.max(0, modes.RaidEntriesUsed - 1)
	end
end

local function onPlayerRemoving(player: Player)
	friendCache[player.UserId] = nil
	for _, perLeader in friendCache do
		perLeader[player.UserId] = nil
	end
	local room = roomOfPlayer[player]
	roomOfPlayer[player] = nil
	if room == nil then
		return
	end
	local member = findMember(room, player.UserId)
	if member == nil then
		return
	end
	if room.State == "Lobby" then
		removeFromLobby(room, member, false)
		return
	end
	-- Em andamento: mantém o dano no ranking; o combate local é encerrado pelo CombatEngine (PlayerLeft).
	-- Sem dano causado não há como qualificar (e o perfil some antes do fim da sala): devolve a entrada diária.
	-- O perfil ainda está carregado aqui (o DataService libera depois, no próprio PlayerRemoving).
	if room.State == "InProgress" and member.Damage <= 0 and not member.Left then
		local leavingProfile = DataService.GetProfile(player)
		if leavingProfile ~= nil then
			refundEntry(member, leavingProfile)
		end
	end
	local battleId = member.BattleId
	if battleId ~= nil and not member.BattleDone then
		CombatEngine.Stop(battleId, "PlayerLeft")
	end
	member.BattleDone = true
	if room.State == "InProgress" and not room.Finishing and allBattlesDone(room) then
		finishRoom(room, false, "Wipe")
	end
end

function RaidService.Init() end

function RaidService.Start()
	if started then
		return
	end
	started = true
	CombatEngine.Start()
	NetworkService.HandleRequest(NetworkSchema.Requests.GetRaidOverview, { UsePlayerLock = false }, handleOverview)
	NetworkService.HandleRequest(NetworkSchema.Requests.CreateRaidRoom, { UsePlayerLock = false }, handleCreate)
	NetworkService.HandleRequest(NetworkSchema.Requests.JoinRaidRoom, { UsePlayerLock = false }, handleJoin)
	NetworkService.HandleRequest(NetworkSchema.Requests.LeaveRaidRoom, { UsePlayerLock = false }, handleLeave)
	NetworkService.HandleRequest(NetworkSchema.Requests.SetRaidReady, { UsePlayerLock = false }, handleReady)
	NetworkService.HandleRequest(NetworkSchema.Requests.KickRaidMember, { UsePlayerLock = false }, handleKick)
	-- O líder já fica travado pelo pipeline; os demais membros são travados dentro do handler.
	NetworkService.HandleRequest(NetworkSchema.Requests.StartRaid, { UsePlayerLock = true }, handleStart)

	CombatEngine.BattleStopped:Connect(onBattleStopped)
	trove:Connect(Players.PlayerRemoving, onPlayerRemoving)
	-- Rede de segurança independente da ordem dos PlayerRemoving: o perfil ainda existe quando o DataService o libera.
	GameEvents.ProfileReleasing:Connect(function(player: Player, profile: Types.ProfileData)
		local room = roomOfPlayer[player]
		if room == nil or room.State ~= "InProgress" then
			return
		end
		local member = findMember(room, player.UserId)
		if member ~= nil and member.Damage <= 0 and not member.Left then
			refundEntry(member, profile)
		end
	end)
end

-- Ajuste de balanceamento/teste: multiplica o HP do chefe de TODAS as próximas raids (1 = oficial).
function RaidService.SetBossHpScale(scale: number)
	hpScale = if scale == scale and scale > 0 then scale else 1
end

-- Estado resumido de uma sala (monitoramento/testes). nil se a sala não existe mais.
function RaidService.GetRoomState(roomId: string): {
	State: Types.RaidRoomState,
	BossHp: number,
	BossMaxHp: number,
	Phase: number,
	Phase2Triggers: number,
	Members: number,
}?
	local room = rooms[roomId]
	if room == nil then
		return nil
	end
	return {
		State = room.State,
		BossHp = room.BossHp,
		BossMaxHp = room.BossMaxHp,
		Phase = room.Phase,
		Phase2Triggers = room.Phase2Triggers,
		Members = #room.Members,
	}
end

function RaidService.GetRoomCount(): number
	local count = 0
	for _ in rooms do
		count += 1
	end
	return count
end

local service: ServiceTypes.Service = RaidService
assert(service ~= nil, "RaidService não cumpre Service")

return RaidService
