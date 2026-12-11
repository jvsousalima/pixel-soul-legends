--!strict
--[[
	ModesLogic.luau — Lógica pura dos modos de endgame (Agente 5, Wave 2).

	Sem Instances e sem require de catálogo (só Format, puro): roda no Lune. Cobre timers (World Boss,
	cooldowns), estado de botões (dificuldade, entrar/iniciar/pronto), filtro e ordenação de salas, placar
	de dano da Raid, ranking do resumo, tiers do World Boss, oponentes de PvP e Infinito. Nada aqui decide
	regra de jogo: desbloqueio, cooldown, dano e recompensa chegam prontos do servidor; a UI só apresenta.
	Veja tests/a5_modes_logic.spec.luau.
]]

local Format = require("./Format")

export type TabSpec = {
	Id: string,
	Text: string,
}

export type DifficultyInput = {
	Difficulty: string,
	Unlocked: boolean,
	UnlockText: string,
	LootText: string,
	CooldownUntil: number,
}

export type DifficultyState = {
	Status: string, -- "Locked" | "Cooldown" | "NoEntries" | "InRoom" | "Ready"
	CooldownSeconds: number,
	CanCreate: boolean,
	Reason: string, -- "" quando Ready
}

export type MemberInput = {
	UserId: number,
	Name: string,
	TeamPower: number,
	Ready: boolean,
	IsLeader: boolean,
}

export type RoomInput = {
	RoomId: string,
	RaidId: string,
	Difficulty: string,
	Visibility: string,
	State: string,
	LeaderUserId: number,
	MaxMembers: number,
	Members: { MemberInput },
}

export type RoomStatus = {
	IsLeader: boolean,
	MyReady: boolean,
	MemberCount: number,
	WaitingCount: number,
	CanStart: boolean,
	StartReason: string, -- "" quando CanStart
	ReadyText: string,
	CanToggleReady: boolean, -- o líder não precisa marcar pronto
}

export type JoinState = {
	CanJoin: boolean,
	Text: string,
}

export type DamageEntry = {
	UserId: number,
	Name: string,
	Damage: number,
}

export type MeterRow = {
	Rank: number,
	UserId: number,
	Name: string,
	Damage: number,
	Text: string,
	IsMe: boolean,
	Fraction: number, -- 0..1 relativo ao maior dano
}

export type ProgressInput = {
	BossHp: number,
	BossMaxHp: number,
	Phase: number,
	ElapsedSeconds: number,
}

export type RankInput = {
	UserId: number,
	Name: string,
	Damage: number,
	SharePercent: number,
	Qualified: boolean,
	IsMvp: boolean,
}

export type RankRow = {
	Rank: number,
	UserId: number,
	Name: string,
	DamageText: string,
	ShareText: string,
	Qualified: boolean,
	IsMvp: boolean,
	IsMe: boolean,
}

export type WorldBossInput = {
	Active: boolean,
	EndsAt: number,
	NextStartsAt: number,
	BossHp: number,
	BossMaxHp: number,
	MyDamage: number,
	Tier: string,
	CanClaim: boolean,
	Synced: boolean,
}

export type WorldBossTimer = {
	Mode: string, -- "Active" | "Waiting" | "Unknown"
	Seconds: number,
	Text: string,
}

export type TierInput = {
	Name: string,
	MinDamage: number,
}

export type NextTier = {
	Name: string, -- "" quando já está no último tier
	Needed: number, -- dano que falta
	Fraction: number, -- progresso 0..1 até o próximo tier
}

export type OpponentInput = {
	UserId: number,
	Name: string,
	TeamPower: number,
	Simulated: boolean,
	OnCooldown: boolean,
}

export type OpponentState = {
	Rewarded: boolean,
	Note: string,
}

export type InfiniteInput = {
	BestWave: number,
	CheckpointWave: number,
	CheckpointEvery: number,
}

export type InfiniteState = {
	CanCheckpoint: boolean,
	BestText: string,
	CheckpointText: string,
	StartText: string,
	NextCheckpointText: string,
}

local ModesLogic = {}

ModesLogic.Tabs = table.freeze({
	{ Id = "Campaign", Text = "CAMPANHA" },
	{ Id = "Raids", Text = "RAIDS" },
	{ Id = "Infinite", Text = "INFINITO" },
	{ Id = "WorldBoss", Text = "BOSS" },
	{ Id = "PvP", Text = "PVP" },
} :: { TabSpec })

ModesLogic.Visibilities = table.freeze({
	{ Id = "Solo", Text = "Solo" },
	{ Id = "Public", Text = "Público" },
	{ Id = "Friends", Text = "Só amigos" },
} :: { TabSpec })

local DIFFICULTY_LABELS: { [string]: string } = {
	Normal = "Normal",
	Hard = "Difícil",
	Nightmare = "Pesadelo",
	Abyss = "Abismo",
}

local VISIBILITY_LABELS: { [string]: string } = {
	Solo = "Solo",
	Public = "Público",
	Friends = "Só amigos",
}

local TIER_LABELS: { [string]: string } = {
	Bronze = "Bronze",
	Silver = "Prata",
	Gold = "Ouro",
	Mythic = "Mítico",
}

local RAID_NAMES: { [string]: string } = {
	ember_sanctum = "Santuário da Brasa Carmesim",
	tide_abyss = "Abismo da Maré Profunda",
	eclipse_throne = "Trono do Eclipse Eterno",
}

-- Nome da raid quando a definição do servidor não está à mão (lista de salas, resumo).
function ModesLogic.RaidName(raidId: string): string
	return RAID_NAMES[raidId] or raidId
end

function ModesLogic.DifficultyLabel(id: string): string
	return DIFFICULTY_LABELS[id] or id
end

function ModesLogic.VisibilityLabel(id: string): string
	return VISIBILITY_LABELS[id] or id
end

function ModesLogic.TierLabel(id: string): string
	if id == "" then
		return "Nenhum"
	end
	return TIER_LABELS[id] or id
end

function ModesLogic.IsKnownTab(id: string): boolean
	for _, tab in ModesLogic.Tabs do
		if tab.Id == id then
			return true
		end
	end
	return false
end

-- Mensagem de estado vazio quando o servidor ainda não responde ou recusa.
function ModesLogic.UnavailableText(code: string): string
	if code == "RequirementNotMet" or code == "Locked" then
		return "Este modo ainda está bloqueado para você."
	elseif code == "PolicyRestricted" then
		return "Indisponível na sua região."
	end
	return "Indisponível no momento. Tente novamente em instantes."
end

-- =====================================================================
-- Timers
-- =====================================================================

function ModesLogic.Remaining(untilUnix: number, now: number): number
	if untilUnix ~= untilUnix or untilUnix <= now then
		return 0
	end
	return math.ceil(untilUnix - now)
end

function ModesLogic.EntriesText(left: number, perDay: number): string
	return `Entradas hoje: {math.max(0, left)}/{math.max(0, perDay)}`
end

function ModesLogic.WorldBossTimer(view: WorldBossInput, now: number): WorldBossTimer
	if view.Active and view.EndsAt > now then
		local seconds = ModesLogic.Remaining(view.EndsAt, now)
		return { Mode = "Active", Seconds = seconds, Text = `Termina em {Format.Clock(seconds)}` }
	end
	if view.NextStartsAt > now then
		local seconds = ModesLogic.Remaining(view.NextStartsAt, now)
		return { Mode = "Waiting", Seconds = seconds, Text = `Próximo em {Format.Clock(seconds)}` }
	end
	return { Mode = "Unknown", Seconds = 0, Text = "Aguardando o próximo ciclo" }
end

-- =====================================================================
-- Raids: dificuldades, salas, lobby
-- =====================================================================

function ModesLogic.DifficultyState(
	difficulty: DifficultyInput,
	now: number,
	entriesLeft: number,
	inRoom: boolean
): DifficultyState
	if not difficulty.Unlocked then
		local reason = if difficulty.UnlockText ~= "" then difficulty.UnlockText else "Bloqueada"
		return { Status = "Locked", CooldownSeconds = 0, CanCreate = false, Reason = reason }
	end
	local cooldown = ModesLogic.Remaining(difficulty.CooldownUntil, now)
	if cooldown > 0 then
		return {
			Status = "Cooldown",
			CooldownSeconds = cooldown,
			CanCreate = false,
			Reason = `Disponível em {Format.Clock(cooldown)}`,
		}
	end
	if entriesLeft <= 0 then
		return { Status = "NoEntries", CooldownSeconds = 0, CanCreate = false, Reason = "Sem entradas hoje" }
	end
	if inRoom then
		return { Status = "InRoom", CooldownSeconds = 0, CanCreate = false, Reason = "Saia da sala atual primeiro" }
	end
	return { Status = "Ready", CooldownSeconds = 0, CanCreate = true, Reason = "" }
end

-- Salas abertas que o jogador pode ver: só Lobby, da raid escolhida (se houver), sem a sala dele.
-- Ordem: mais cheias primeiro (fecham grupo mais rápido), depois por id (estável).
function ModesLogic.FilterRooms(rooms: { RoomInput }, raidId: string?, myRoomId: string?): { RoomInput }
	local result: { RoomInput } = {}
	for _, room in rooms do
		if
			room.State == "Lobby"
			and (raidId == nil or raidId == "" or room.RaidId == raidId)
			and (myRoomId == nil or room.RoomId ~= myRoomId)
		then
			table.insert(result, room)
		end
	end
	table.sort(result, function(a: RoomInput, b: RoomInput): boolean
		local fullA = #a.Members >= a.MaxMembers
		local fullB = #b.Members >= b.MaxMembers
		if fullA ~= fullB then
			return not fullA
		end
		if #a.Members ~= #b.Members then
			return #a.Members > #b.Members
		end
		return a.RoomId < b.RoomId
	end)
	return result
end

function ModesLogic.JoinState(room: RoomInput, inRoom: boolean, entriesLeft: number): JoinState
	if inRoom then
		return { CanJoin = false, Text = "EM SALA" }
	end
	if #room.Members >= room.MaxMembers then
		return { CanJoin = false, Text = "CHEIA" }
	end
	if entriesLeft <= 0 then
		return { CanJoin = false, Text = "SEM ENTRADAS" }
	end
	return { CanJoin = true, Text = "ENTRAR" }
end

function ModesLogic.RoomStatus(room: RoomInput, myUserId: number): RoomStatus
	local isLeader = room.LeaderUserId == myUserId
	local myReady = false
	local waiting = 0
	for _, member in room.Members do
		if member.UserId == myUserId then
			myReady = member.Ready
		end
		if member.UserId ~= room.LeaderUserId and not member.Ready then
			waiting += 1
		end
	end
	local canStart = isLeader and room.State == "Lobby" and waiting == 0 and #room.Members >= 1
	local reason = ""
	if not isLeader then
		reason = "Só o líder inicia"
	elseif room.State ~= "Lobby" then
		reason = "Raid em andamento"
	elseif waiting > 0 then
		reason = `Aguardando {waiting} jogador(es)`
	end
	return {
		IsLeader = isLeader,
		MyReady = myReady,
		MemberCount = #room.Members,
		WaitingCount = waiting,
		CanStart = canStart,
		StartReason = reason,
		ReadyText = if myReady then "CANCELAR PRONTO" else "PRONTO",
		CanToggleReady = not isLeader and room.State == "Lobby",
	}
end

function ModesLogic.MemberStatusText(member: MemberInput): string
	if member.IsLeader then
		return "LÍDER"
	elseif member.Ready then
		return "PRONTO"
	end
	return "AGUARDANDO"
end

function ModesLogic.RoomTitle(room: RoomInput, raidName: string): string
	return `{raidName} - {ModesLogic.DifficultyLabel(room.Difficulty)}`
end

function ModesLogic.RoomSubtitle(room: RoomInput): string
	return `{#room.Members}/{room.MaxMembers} jogadores - {ModesLogic.VisibilityLabel(room.Visibility)}`
end

-- =====================================================================
-- HUD da Raid
-- =====================================================================

function ModesLogic.HpFraction(progress: ProgressInput): number
	if progress.BossMaxHp <= 0 or progress.BossHp ~= progress.BossHp then
		return 0
	end
	return math.clamp(progress.BossHp / progress.BossMaxHp, 0, 1)
end

function ModesLogic.HpText(progress: ProgressInput): string
	return `{Format.Number(math.max(0, progress.BossHp))}/{Format.Number(math.max(0, progress.BossMaxHp))}`
end

function ModesLogic.PhaseText(progress: ProgressInput): string
	return if progress.Phase >= 2 then "FASE 2" else "FASE 1"
end

function ModesLogic.IsEnraged(progress: ProgressInput): boolean
	return progress.Phase >= 2
end

-- Placar enxuto: top (maxRows) por dano; se o jogador está fora do top, ele ocupa a última linha com a
-- posição real. Empate de dano desempata por UserId (ordem estável entre atualizações).
function ModesLogic.MeterRows(
	entries: { DamageEntry },
	myUserId: number,
	maxRows: number,
	nameChars: number
): { MeterRow }
	local sorted: { DamageEntry } = table.clone(entries)
	table.sort(sorted, function(a: DamageEntry, b: DamageEntry): boolean
		if a.Damage ~= b.Damage then
			return a.Damage > b.Damage
		end
		return a.UserId < b.UserId
	end)
	local limit = math.max(1, maxRows)
	local topDamage = if #sorted > 0 then math.max(1, sorted[1].Damage) else 1
	local rows: { MeterRow } = {}
	local function build(index: number): MeterRow
		local entry = sorted[index]
		return {
			Rank = index,
			UserId = entry.UserId,
			Name = Format.Truncate(entry.Name, nameChars),
			Damage = entry.Damage,
			Text = Format.Number(entry.Damage),
			IsMe = entry.UserId == myUserId,
			Fraction = math.clamp(entry.Damage / topDamage, 0, 1),
		}
	end
	local myIndex: number? = nil
	for index, entry in sorted do
		if entry.UserId == myUserId then
			myIndex = index
			break
		end
	end
	for index = 1, math.min(limit, #sorted) do
		table.insert(rows, build(index))
	end
	local mine = myIndex
	if mine ~= nil and mine > limit then
		rows[limit] = build(mine)
	end
	return rows
end

-- =====================================================================
-- Resumo da Raid
-- =====================================================================

function ModesLogic.RankRows(ranking: { RankInput }, myUserId: number): { RankRow }
	local sorted: { RankInput } = table.clone(ranking)
	table.sort(sorted, function(a: RankInput, b: RankInput): boolean
		if a.Damage ~= b.Damage then
			return a.Damage > b.Damage
		end
		return a.UserId < b.UserId
	end)
	local rows: { RankRow } = {}
	for index, entry in sorted do
		table.insert(rows, {
			Rank = index,
			UserId = entry.UserId,
			Name = entry.Name,
			DamageText = Format.Number(entry.Damage),
			ShareText = Format.Percent(math.clamp(entry.SharePercent, 0, 100) / 100, 1),
			Qualified = entry.Qualified,
			IsMvp = entry.IsMvp,
			IsMe = entry.UserId == myUserId,
		})
	end
	return rows
end

function ModesLogic.MvpName(ranking: { RankInput }): string
	for _, entry in ranking do
		if entry.IsMvp then
			return entry.Name
		end
	end
	return ""
end

function ModesLogic.SummaryTitle(victory: boolean): string
	return if victory then "RAID CONCLUÍDA!" else "RAID FALHOU"
end

-- Nomes agrupados: ["a","a","b"] -> {"A x2","B"} (ids desconhecidos usam o próprio id).
function ModesLogic.GroupNames(ids: { string }, nameOf: (string) -> string): { string }
	local counts: { [string]: number } = {}
	local order: { string } = {}
	for _, id in ids do
		if counts[id] == nil then
			counts[id] = 0
			table.insert(order, id)
		end
		counts[id] += 1
	end
	local lines: { string } = {}
	for _, id in order do
		local name = nameOf(id)
		local count = counts[id]
		table.insert(lines, if count > 1 then `{name} x{count}` else name)
	end
	return lines
end

-- =====================================================================
-- World Boss
-- =====================================================================

function ModesLogic.WorldBossHpFraction(view: WorldBossInput): number
	if view.BossMaxHp <= 0 or view.BossHp ~= view.BossHp then
		return 0
	end
	return math.clamp(view.BossHp / view.BossMaxHp, 0, 1)
end

function ModesLogic.WorldBossHpText(view: WorldBossInput): string
	if view.BossMaxHp <= 0 then
		return "HP indisponível"
	end
	return `{Format.Number(math.max(0, view.BossHp))}/{Format.Number(view.BossMaxHp)}`
end

function ModesLogic.SyncNote(view: WorldBossInput): string
	if view.Synced then
		return ""
	end
	return "Sem sincronização global: modo local (o HP e o dano não são compartilhados com outros servidores)."
end

function ModesLogic.NextTier(damage: number, tiers: { TierInput }): NextTier
	local sorted: { TierInput } = table.clone(tiers)
	table.sort(sorted, function(a: TierInput, b: TierInput): boolean
		return a.MinDamage < b.MinDamage
	end)
	local previous = 0
	for _, tier in sorted do
		if damage < tier.MinDamage then
			local span = math.max(1, tier.MinDamage - previous)
			return {
				Name = tier.Name,
				Needed = tier.MinDamage - damage,
				Fraction = math.clamp((damage - previous) / span, 0, 1),
			}
		end
		previous = tier.MinDamage
	end
	return { Name = "", Needed = 0, Fraction = 1 }
end

function ModesLogic.JoinWorldBossState(view: WorldBossInput): JoinState
	if view.Active then
		return { CanJoin = true, Text = "PARTICIPAR" }
	end
	return { CanJoin = false, Text = "INATIVO" }
end

-- =====================================================================
-- PvP
-- =====================================================================

-- Oponentes de jogadores primeiro; simulado por último; dentro do grupo, o mais próximo do meu poder.
function ModesLogic.SortOpponents(opponents: { OpponentInput }, myPower: number): { OpponentInput }
	local sorted: { OpponentInput } = table.clone(opponents)
	table.sort(sorted, function(a: OpponentInput, b: OpponentInput): boolean
		if a.Simulated ~= b.Simulated then
			return not a.Simulated
		end
		local distA = math.abs(a.TeamPower - myPower)
		local distB = math.abs(b.TeamPower - myPower)
		if distA ~= distB then
			return distA < distB
		end
		return a.UserId < b.UserId
	end)
	return sorted
end

function ModesLogic.OpponentState(opponent: OpponentInput, winsToday: number, dailyLimit: number): OpponentState
	if winsToday >= dailyLimit then
		return { Rewarded = false, Note = "Limite diário atingido: sem recompensa" }
	end
	if opponent.OnCooldown then
		return { Rewarded = false, Note = "Em recarga: sem recompensa por enquanto" }
	end
	return { Rewarded = true, Note = "Vale recompensa" }
end

function ModesLogic.WinsText(winsToday: number, dailyLimit: number): string
	return `Vitórias com recompensa hoje: {math.min(winsToday, dailyLimit)}/{dailyLimit}`
end

function ModesLogic.PvPResultTitle(victory: boolean): string
	return if victory then "VITÓRIA NO DUELO!" else "DERROTA NO DUELO"
end

-- =====================================================================
-- Infinito
-- =====================================================================

function ModesLogic.InfiniteState(overview: InfiniteInput): InfiniteState
	local canCheckpoint = overview.CheckpointWave > 0
	local every = math.max(1, overview.CheckpointEvery)
	local nextCheckpoint = (overview.CheckpointWave // every + 1) * every
	return {
		CanCheckpoint = canCheckpoint,
		BestText = if overview.BestWave > 0 then `Recorde: onda {overview.BestWave}` else "Recorde: nenhum ainda",
		CheckpointText = if canCheckpoint
			then `Do checkpoint (onda {overview.CheckpointWave})`
			else "Sem checkpoint ainda",
		StartText = "Do início (onda 1)",
		NextCheckpointText = `Próximo checkpoint: onda {nextCheckpoint}`,
	}
end

return table.freeze(ModesLogic)
