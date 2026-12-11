--!strict
--[[
	Testes da lógica pura dos modos (Agente 5, Wave 2): timers, estado de dificuldade e de sala, filtro de
	salas, placar de dano, ranking do resumo, World Boss, PvP e Infinito.
	Rodar com: lune run tests/a5_modes_logic.spec.luau
]]

local ModesLogic = require("../src/client/UI/ModesLogic")

local passed = 0
local failed = 0

local function check(name: string, actual: any, expected: any)
	if actual == expected then
		passed += 1
	else
		failed += 1
		print(`FALHOU: {name} -> obtido {tostring(actual)}, esperado {tostring(expected)}`)
	end
end

-- Rótulos e abas
check("abas", #ModesLogic.Tabs, 5)
check("aba conhecida", ModesLogic.IsKnownTab("Raids"), true)
check("aba desconhecida", ModesLogic.IsKnownTab("X"), false)
check("dificuldade", ModesLogic.DifficultyLabel("Nightmare"), "Pesadelo")
check("dificuldade desconhecida", ModesLogic.DifficultyLabel("Z"), "Z")
check("raid nome", ModesLogic.RaidName("eclipse_throne"), "Trono do Eclipse Eterno")
check("raid nome desconhecida", ModesLogic.RaidName("x"), "x")
check("visibilidade", ModesLogic.VisibilityLabel("Friends"), "Só amigos")
check("tier vazio", ModesLogic.TierLabel(""), "Nenhum")
check("tier prata", ModesLogic.TierLabel("Silver"), "Prata")
check("indisponivel bloqueado", ModesLogic.UnavailableText("Locked"), "Este modo ainda está bloqueado para você.")
check("indisponivel generico", string.find(ModesLogic.UnavailableText("Internal"), "Indisponível") ~= nil, true)

-- Timers
check("remaining futuro", ModesLogic.Remaining(110, 100), 10)
check("remaining fracionado", ModesLogic.Remaining(100.2, 100), 1)
check("remaining passado", ModesLogic.Remaining(90, 100), 0)
check("remaining nan", ModesLogic.Remaining(0 / 0, 100), 0)
check("entradas", ModesLogic.EntriesText(3, 5), "Entradas hoje: 3/5")
check("entradas negativas", ModesLogic.EntriesText(-1, 5), "Entradas hoje: 0/5")

local boss: ModesLogic.WorldBossInput = {
	Active = true,
	EndsAt = 1000 + 725,
	NextStartsAt = 1000 + 3600,
	BossHp = 25000000,
	BossMaxHp = 50000000,
	MyDamage = 100000,
	Tier = "Bronze",
	CanClaim = false,
	Synced = true,
}
local timer = ModesLogic.WorldBossTimer(boss, 1000)
check("wb ativo modo", timer.Mode, "Active")
check("wb ativo segundos", timer.Seconds, 725)
check("wb ativo texto", timer.Text, "Termina em 12:05")
local waiting = ModesLogic.WorldBossTimer({
	Active = false,
	EndsAt = 0,
	NextStartsAt = 1000 + 3725,
	BossHp = 0,
	BossMaxHp = 50000000,
	MyDamage = 0,
	Tier = "",
	CanClaim = false,
	Synced = false,
}, 1000)
check("wb espera modo", waiting.Mode, "Waiting")
check("wb espera texto", waiting.Text, "Próximo em 1:02:05")
local expired = ModesLogic.WorldBossTimer({
	Active = true,
	EndsAt = 900,
	NextStartsAt = 0,
	BossHp = 0,
	BossMaxHp = 0,
	MyDamage = 0,
	Tier = "",
	CanClaim = false,
	Synced = true,
}, 1000)
check("wb expirado", expired.Mode, "Unknown")
check("wb hp fracao", ModesLogic.WorldBossHpFraction(boss), 0.5)
check("wb hp texto", ModesLogic.WorldBossHpText(boss), "25 mi/50 mi")
check(
	"wb sem hp max",
	ModesLogic.WorldBossHpFraction({
		Active = false,
		EndsAt = 0,
		NextStartsAt = 0,
		BossHp = 5,
		BossMaxHp = 0,
		MyDamage = 0,
		Tier = "",
		CanClaim = false,
		Synced = false,
	}),
	0
)
check("sync nota vazia", ModesLogic.SyncNote(boss), "")
check("sync nota local", string.find(
	ModesLogic.SyncNote({
		Active = false,
		EndsAt = 0,
		NextStartsAt = 0,
		BossHp = 0,
		BossMaxHp = 0,
		MyDamage = 0,
		Tier = "",
		CanClaim = false,
		Synced = false,
	}),
	"Sem sincronização global"
) ~= nil, true)
check("wb participar", ModesLogic.JoinWorldBossState(boss).CanJoin, true)
check(
	"wb inativo",
	ModesLogic.JoinWorldBossState({
		Active = false,
		EndsAt = 0,
		NextStartsAt = 0,
		BossHp = 0,
		BossMaxHp = 0,
		MyDamage = 0,
		Tier = "",
		CanClaim = false,
		Synced = true,
	}).Text,
	"INATIVO"
)

local tiers: { ModesLogic.TierInput } = {
	{ Name = "Silver", MinDamage = 150000 },
	{ Name = "Bronze", MinDamage = 20000 },
	{ Name = "Gold", MinDamage = 600000 },
}
local nextTier = ModesLogic.NextTier(0, tiers)
check("tier proximo bronze", nextTier.Name, "Bronze")
check("tier falta", nextTier.Needed, 20000)
check("tier fracao zero", nextTier.Fraction, 0)
nextTier = ModesLogic.NextTier(85000, tiers)
check("tier proximo prata", nextTier.Name, "Silver")
check("tier falta prata", nextTier.Needed, 65000)
check("tier fracao meio", nextTier.Fraction, 0.5)
nextTier = ModesLogic.NextTier(900000, tiers)
check("tier final", nextTier.Name, "")
check("tier final fracao", nextTier.Fraction, 1)

-- Dificuldade
local function diff(unlocked: boolean, cooldownUntil: number): ModesLogic.DifficultyInput
	return {
		Difficulty = "Hard",
		Unlocked = unlocked,
		UnlockText = "Vença Normal e alcance Nv. 30",
		LootText = "Loot",
		CooldownUntil = cooldownUntil,
	}
end
local state = ModesLogic.DifficultyState(diff(false, 0), 100, 5, false)
check("dif bloqueada", state.Status, "Locked")
check("dif bloqueada razao", state.Reason, "Vença Normal e alcance Nv. 30")
check("dif bloqueada nao cria", state.CanCreate, false)
state = ModesLogic.DifficultyState(diff(true, 100 + 90), 100, 5, false)
check("dif cooldown", state.Status, "Cooldown")
check("dif cooldown seg", state.CooldownSeconds, 90)
check("dif cooldown texto", state.Reason, "Disponível em 01:30")
state = ModesLogic.DifficultyState(diff(true, 0), 100, 0, false)
check("dif sem entradas", state.Status, "NoEntries")
state = ModesLogic.DifficultyState(diff(true, 0), 100, 2, true)
check("dif em sala", state.Status, "InRoom")
state = ModesLogic.DifficultyState(diff(true, 50), 100, 2, false)
check("dif pronta", state.Status, "Ready")
check("dif pode criar", state.CanCreate, true)
state = ModesLogic.DifficultyState({
	Difficulty = "Normal",
	Unlocked = false,
	UnlockText = "",
	LootText = "",
	CooldownUntil = 0,
}, 0, 5, false)
check("dif bloqueada sem texto", state.Reason, "Bloqueada")

-- Salas
local function member(id: number, ready: boolean, leader: boolean): ModesLogic.MemberInput
	return { UserId = id, Name = "P" .. id, TeamPower = 1000 * id, Ready = ready, IsLeader = leader }
end
local function room(id: string, raid: string, count: number, stateName: string): ModesLogic.RoomInput
	local members: { ModesLogic.MemberInput } = {}
	for index = 1, count do
		table.insert(members, member(index, true, index == 1))
	end
	return {
		RoomId = id,
		RaidId = raid,
		Difficulty = "Normal",
		Visibility = "Public",
		State = stateName,
		LeaderUserId = 1,
		MaxMembers = 4,
		Members = members,
	}
end
local rooms: { ModesLogic.RoomInput } = {
	room("c", "ember_sanctum", 1, "Lobby"),
	room("a", "ember_sanctum", 4, "Lobby"),
	room("b", "tide_abyss", 2, "Lobby"),
	room("d", "ember_sanctum", 3, "Lobby"),
	room("e", "ember_sanctum", 2, "InProgress"),
}
local all = ModesLogic.FilterRooms(rooms, nil, nil)
check("filtro tira em andamento", #all, 4)
check("cheia por ultimo", all[#all].RoomId, "a")
check("mais cheia (nao cheia) primeiro", all[1].RoomId, "d")
local ember = ModesLogic.FilterRooms(rooms, "ember_sanctum", nil)
check("filtro raid", #ember, 3)
local noMine = ModesLogic.FilterRooms(rooms, nil, "d")
check("filtro minha sala", #noMine, 3)
check("filtro raid vazio", #ModesLogic.FilterRooms(rooms, "", nil), 4)

check("join ok", ModesLogic.JoinState(rooms[3], false, 2).Text, "ENTRAR")
check("join cheia", ModesLogic.JoinState(rooms[2], false, 2).CanJoin, false)
check("join cheia texto", ModesLogic.JoinState(rooms[2], false, 2).Text, "CHEIA")
check("join em sala", ModesLogic.JoinState(rooms[3], true, 2).Text, "EM SALA")
check("join sem entradas", ModesLogic.JoinState(rooms[3], false, 0).Text, "SEM ENTRADAS")

-- Status da sala
local lobby: ModesLogic.RoomInput = {
	RoomId = "r",
	RaidId = "ember_sanctum",
	Difficulty = "Hard",
	Visibility = "Friends",
	State = "Lobby",
	LeaderUserId = 1,
	MaxMembers = 4,
	Members = { member(1, false, true), member(2, true, false), member(3, false, false) },
}
local leaderStatus = ModesLogic.RoomStatus(lobby, 1)
check("lider", leaderStatus.IsLeader, true)
check("lider nao inicia (aguardando)", leaderStatus.CanStart, false)
check("lider aguardando 1", leaderStatus.WaitingCount, 1)
check("lider razao", leaderStatus.StartReason, "Aguardando 1 jogador(es)")
check("lider nao alterna pronto", leaderStatus.CanToggleReady, false)
lobby.Members[3].Ready = true
leaderStatus = ModesLogic.RoomStatus(lobby, 1)
check("lider inicia", leaderStatus.CanStart, true)
check("lider razao vazia", leaderStatus.StartReason, "")
local memberStatus = ModesLogic.RoomStatus(lobby, 2)
check("membro nao lider", memberStatus.IsLeader, false)
check("membro nao inicia", memberStatus.CanStart, false)
check("membro razao", memberStatus.StartReason, "Só o líder inicia")
check("membro pronto texto", memberStatus.ReadyText, "CANCELAR PRONTO")
check("membro alterna pronto", memberStatus.CanToggleReady, true)
local solo: ModesLogic.RoomInput = {
	RoomId = "s",
	RaidId = "tide_abyss",
	Difficulty = "Normal",
	Visibility = "Solo",
	State = "Lobby",
	LeaderUserId = 9,
	MaxMembers = 4,
	Members = { member(9, false, true) },
}
check("solo inicia direto", ModesLogic.RoomStatus(solo, 9).CanStart, true)
solo.State = "InProgress"
check("em andamento nao inicia", ModesLogic.RoomStatus(solo, 9).CanStart, false)
check("membro status lider", ModesLogic.MemberStatusText(member(1, false, true)), "LÍDER")
check("membro status pronto", ModesLogic.MemberStatusText(member(2, true, false)), "PRONTO")
check("membro status aguardando", ModesLogic.MemberStatusText(member(3, false, false)), "AGUARDANDO")
check("sala titulo", ModesLogic.RoomTitle(lobby, "Santuário"), "Santuário - Difícil")
check("sala subtitulo", ModesLogic.RoomSubtitle(lobby), "3/4 jogadores - Só amigos")

-- HUD
local progress: ModesLogic.ProgressInput = { BossHp = 30000, BossMaxHp = 60000, Phase = 1, ElapsedSeconds = 10 }
check("hp fracao", ModesLogic.HpFraction(progress), 0.5)
check("hp texto", ModesLogic.HpText(progress), "30 mil/60 mil")
check("fase 1", ModesLogic.PhaseText(progress), "FASE 1")
check("nao enfurecido", ModesLogic.IsEnraged(progress), false)
progress.Phase = 2
check("fase 2", ModesLogic.PhaseText(progress), "FASE 2")
check("enfurecido", ModesLogic.IsEnraged(progress), true)
check("hp max zero", ModesLogic.HpFraction({ BossHp = 1, BossMaxHp = 0, Phase = 1, ElapsedSeconds = 0 }), 0)
check("hp acima do max", ModesLogic.HpFraction({ BossHp = 99, BossMaxHp = 10, Phase = 1, ElapsedSeconds = 0 }), 1)

local damage: { ModesLogic.DamageEntry } = {
	{ UserId = 5, Name = "Eco", Damage = 100 },
	{ UserId = 2, Name = "Bravo", Damage = 900 },
	{ UserId = 3, Name = "Charlie", Damage = 900 },
	{ UserId = 4, Name = "Delta", Damage = 500 },
	{ UserId = 1, Name = "Alfa NomeMuitoLongoDemais", Damage = 700 },
}
local rows = ModesLogic.MeterRows(damage, 2, 3, 8)
check("placar linhas", #rows, 3)
check("placar lider", rows[1].UserId, 2)
check("placar desempate", rows[2].UserId, 3)
check("placar terceiro", rows[3].UserId, 1)
check("placar nome truncado", rows[3].Name, "Alfa No…")
check("placar eu", rows[1].IsMe, true)
check("placar fracao", rows[3].Fraction, 700 / 900)
rows = ModesLogic.MeterRows(damage, 5, 3, 8)
check("placar eu fora do top", rows[3].UserId, 5)
check("placar eu rank real", rows[3].Rank, 5)
check("placar eu marcado", rows[3].IsMe, true)
check("placar vazio", #ModesLogic.MeterRows({}, 1, 3, 8), 0)
check("placar menos linhas", #ModesLogic.MeterRows({ damage[1] }, 5, 4, 8), 1)

-- Resumo
local ranking: { ModesLogic.RankInput } = {
	{ UserId = 2, Name = "Bravo", Damage = 300, SharePercent = 25, Qualified = true, IsMvp = false },
	{ UserId = 1, Name = "Alfa", Damage = 900, SharePercent = 75, Qualified = true, IsMvp = true },
	{ UserId = 3, Name = "Leech", Damage = 0, SharePercent = 0, Qualified = false, IsMvp = false },
}
local rank = ModesLogic.RankRows(ranking, 2)
check("rank ordem", rank[1].Name, "Alfa")
check("rank mvp", rank[1].IsMvp, true)
check("rank share", rank[1].ShareText, "75,0%")
check("rank eu", rank[2].IsMe, true)
check("rank nao qualificado", rank[3].Qualified, false)
check("mvp nome", ModesLogic.MvpName(ranking), "Alfa")
check("mvp ausente", ModesLogic.MvpName({}), "")
check("titulo vitoria", ModesLogic.SummaryTitle(true), "RAID CONCLUÍDA!")
check("titulo derrota", ModesLogic.SummaryTitle(false), "RAID FALHOU")
local grouped = ModesLogic.GroupNames({ "a", "b", "a", "a" }, function(id: string)
	return string.upper(id)
end)
check("agrupa quantidade", #grouped, 2)
check("agrupa repetido", grouped[1], "A x3")
check("agrupa unico", grouped[2], "B")

-- PvP
local opponents: { ModesLogic.OpponentInput } = {
	{ UserId = 0, Name = "Sombra", TeamPower = 5000, Simulated = true, OnCooldown = false },
	{ UserId = 7, Name = "Longe", TeamPower = 9000, Simulated = false, OnCooldown = false },
	{ UserId = 8, Name = "Perto", TeamPower = 5200, Simulated = false, OnCooldown = true },
}
local sorted = ModesLogic.SortOpponents(opponents, 5000)
check("pvp jogador perto primeiro", sorted[1].Name, "Perto")
check("pvp jogador longe", sorted[2].Name, "Longe")
check("pvp simulado ultimo", sorted[3].Simulated, true)
check("pvp recompensa", ModesLogic.OpponentState(opponents[2], 3, 10).Rewarded, true)
check("pvp recarga", ModesLogic.OpponentState(opponents[3], 3, 10).Rewarded, false)
check("pvp limite", ModesLogic.OpponentState(opponents[2], 10, 10).Note, "Limite diário atingido: sem recompensa")
check("pvp vitorias texto", ModesLogic.WinsText(4, 10), "Vitórias com recompensa hoje: 4/10")
check("pvp vitorias acima do limite", ModesLogic.WinsText(14, 10), "Vitórias com recompensa hoje: 10/10")
check("pvp titulo", ModesLogic.PvPResultTitle(false), "DERROTA NO DUELO")

-- Infinito
local infinite = ModesLogic.InfiniteState({ BestWave = 33, CheckpointWave = 30, CheckpointEvery = 10 })
check("inf checkpoint", infinite.CanCheckpoint, true)
check("inf recorde", infinite.BestText, "Recorde: onda 33")
check("inf checkpoint texto", infinite.CheckpointText, "Do checkpoint (onda 30)")
check("inf proximo", infinite.NextCheckpointText, "Próximo checkpoint: onda 40")
infinite = ModesLogic.InfiniteState({ BestWave = 0, CheckpointWave = 0, CheckpointEvery = 10 })
check("inf sem checkpoint", infinite.CanCheckpoint, false)
check("inf sem recorde", infinite.BestText, "Recorde: nenhum ainda")
check("inf proximo inicial", infinite.NextCheckpointText, "Próximo checkpoint: onda 10")

print(`a5_modes_logic: {passed} ok, {failed} falhas`)
if failed > 0 then
	error(`{failed} falhas`)
end
