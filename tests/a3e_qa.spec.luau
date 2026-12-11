--!strict
--[[
	Correções de QA da Wave 2 (Agente 3) — rodar com: lune run tests/a3e_qa.spec.luau

	Cobre: Raid (início atômico/Starting, entrada devolvida a quem sai sem dano, vitória local com HP global > 0),
	World Boss (dano pendente salvo ao sair, backend que lança erro), Infinito (ondas não pagas liquidadas ao sair uma
	só vez, teto diário de ouro de ondas repetidas, origem "Infinite"), PvP (derrota recompensada também no teto diário).
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local InfiniteCatalog = require("../src/shared/Constants/InfiniteCatalog")

local WB = GameConstants.WorldBoss
local PVP = GameConstants.PvP

local passed = 0
local failed = 0

local function check(name: string, condition: boolean)
	if condition then
		passed += 1
	else
		failed += 1
		print("FALHOU: " .. name)
	end
end

type Server = any

local txCounter = 0
local function tx(): string
	txCounter += 1
	return string.format("tx-qa-%06d", txCounter)
end

local function boot(): Server
	local server = Loader.boot()
	for _, name in
		{
			"Systems/ProgressionService",
			"Systems/BadgeAwardService",
			"Systems/RaidService",
			"Systems/WorldBossService",
			"Systems/PvPService",
		}
	do
		local module = server.Require(name)
		module.Init()
		module.Start()
		server.Services[string.match(name, "/(.+)") :: string] = module
	end
	return server
end

local function addPlayer(server: Server, userId: number): any
	local player = server.World.AddPlayer({ UserId = userId })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	return player
end

local function profileOf(server: Server, player: any): any
	return server.Services.DataService.GetProfile(player)
end

local function strongTeam(server: Server, player: any, level: number)
	local profile = profileOf(server, player)
	profile.Account.Level = 60
	profile.Account.HighestChapterCleared = 10
	local uids: { string } = {}
	server.Services.PlayerLockService.RunLocked(player, function()
		for _, id in { "solar_smith", "abyssal_distiller", "thorn_automaton", "tide_alchemist" } do
			table.insert(uids, server.Services.EconomyService.CreateUnit(player, "Hero", id, { Source = "Gacha" }))
		end
		return { Ok = true, Data = true }
	end)
	for index, uid in uids do
		profile.Inventory.Heroes[uid].Level = level
		profile.Team.HeroUids[index] = uid
	end
end

local function unlock(server: Server, player: any)
	local profile = profileOf(server, player)
	profile.Account.Level = 60
	profile.Account.HighestChapterCleared = 10
end

local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.6)
	return server.World.Invoke(player, name, payload)
end

local function slow(server: Server, player: any, name: string, payload: any): any
	server.World.Step(6)
	return invoke(server, player, name, payload)
end

local function runUntil(server: Server, condition: () -> boolean, maxSeconds: number): boolean
	local elapsed = 0
	while elapsed < maxSeconds do
		if condition() then
			return true
		end
		server.World.Step(0.5)
		elapsed += 0.5
	end
	return condition()
end

local function waveStarts(server: Server, player: any): number
	local best = 0
	for _, packet in server.World.SentTo(player, "CombatTick") do
		for _, event in packet.Events do
			if event.Kind == "WaveStart" and event.Wave > best then
				best = event.Wave
			end
		end
	end
	return best
end

-- =====================================================================
-- 1) Raid
-- =====================================================================
do
	local server = boot()
	local raid = server.Services.RaidService
	local leader = addPlayer(server, 9601)
	local member = addPlayer(server, 9602)
	strongTeam(server, leader, 30)
	strongTeam(server, member, 30)
	local leaderProfile = profileOf(server, leader)
	local memberProfile = profileOf(server, member)

	-- Lock de um membro ocupado: StartRaid falha SEM consumir entradas e sem deixar a sala presa em "starting".
	local room = invoke(
		server,
		leader,
		"CreateRaidRoom",
		{ RaidId = "ember_sanctum", Difficulty = "Normal", Visibility = "Public" }
	)
	check("sala criada", room.Ok)
	local joined = invoke(server, member, "JoinRaidRoom", { RoomId = room.Data.RoomId })
	check("membro entra", joined.Ok)
	invoke(server, member, "SetRaidReady", { Ready = true })
	local holder = false
	server.World.task.spawn(function()
		server.Services.PlayerLockService.RunLocked(member, function()
			holder = true
			server.World.task.wait(20)
			return { Ok = true, Data = true }
		end)
	end)
	server.World.Step(0.1)
	check("lock do membro está ocupado", holder)
	local blocked = slow(server, leader, "StartRaid", { TxId = tx() })
	check("StartRaid com membro ocupado falha", not blocked.Ok)
	check(
		"sem entradas consumidas",
		leaderProfile.Modes.RaidEntriesUsed == 0 and memberProfile.Modes.RaidEntriesUsed == 0
	)
	check("sala continua em Lobby", raid.GetRoomState(room.Data.RoomId).State == "Lobby")
	server.World.Step(25)
	local retry = slow(server, leader, "StartRaid", { TxId = tx() })
	check(
		"depois de liberar, a sala inicia (Starting foi limpo)",
		retry.Ok and retry.Data ~= nil and retry.Data.BattleId ~= nil
	)
	check(
		"1 entrada de cada membro",
		leaderProfile.Modes.RaidEntriesUsed == 1 and memberProfile.Modes.RaidEntriesUsed == 1
	)

	-- Quem sai sem causar dano recebe a entrada de volta (perfil ainda carregado no PlayerRemoving).
	server.World.RemovePlayer(member)
	check("saiu sem dano: entrada devolvida", memberProfile.Modes.RaidEntriesUsed == 0)
	check("o líder mantém a entrada consumida", leaderProfile.Modes.RaidEntriesUsed == 1)
end

do
	-- Vitória do combate local com HP global > 0: nunca finaliza como Wipe.
	local server = boot()
	local player = addPlayer(server, 9611)
	strongTeam(server, player, 30)
	local room = invoke(
		server,
		player,
		"CreateRaidRoom",
		{ RaidId = "ember_sanctum", Difficulty = "Normal", Visibility = "Solo" }
	)
	local started = slow(server, player, "StartRaid", { TxId = tx() })
	check("raid solo inicia", room.Ok and started.Ok)
	server.World.Step(1)
	local state = server.Services.RaidService.GetRoomState(room.Data.RoomId)
	check("HP global ainda > 0", state ~= nil and state.BossHp > 0)
	server.Services.CombatEngine.Conclude(started.Data.BattleId, true, "Victory")
	server.World.Step(5)
	local summaries = server.World.SentTo(player, "RaidSummary")
	check("resumo enviado", #summaries == 1)
	check(
		"vitória local com HP global > 0 vira vitória da raid (não Wipe)",
		summaries[1] ~= nil and summaries[1].Victory == true
	)
	check(
		"o restante do HP é creditado como dano do membro",
		summaries[1] ~= nil and summaries[1].Ranking[1].Qualified
	)
end

-- =====================================================================
-- 2) World Boss: dano pendente salvo ao sair; backend que lança erro
-- =====================================================================
do
	local server = boot()
	local service = server.Services.WorldBossService
	local player = addPlayer(server, 9621)
	strongTeam(server, player, 40)
	local profile = profileOf(server, player)
	local joined = slow(server, player, "JoinWorldBoss", { TxId = tx() })
	check("entra no World Boss", joined.Ok)
	server.World.Step(WB.SyncSeconds - 2) -- antes do próximo sync: o dano ainda está pendente
	check("nada creditado ainda", profile.Modes.WorldBossDamage == 0)
	server.World.RemovePlayer(player)
	check("sair credita o dano pendente (sem descartar)", profile.Modes.WorldBossDamage > 0)
	check("participação única registrada", profile.Stats.WorldBossParticipations == 1)
	server.World.Step(3)
	check("sem participantes depois da saída", service.GetParticipantCount() == 0)

	local throwing = true
	local adds = 0
	service.SetBackend({
		Name = "Throwing",
		Add = function(_cycle: number, _amount: number): number?
			adds += 1
			if throwing then
				error("backend quebrado")
			end
			return 123
		end,
		Get = function(_cycle: number): number?
			if throwing then
				error("backend quebrado")
			end
			return 0
		end,
	})
	local other = addPlayer(server, 9622)
	strongTeam(server, other, 40)
	local second = slow(server, other, "JoinWorldBoss", { TxId = tx() })
	check("entra com backend que lança erro", second.Ok)
	server.World.Step(WB.SyncSeconds * 3 + 1)
	local view = invoke(server, other, "GetWorldBossState", {})
	check("estado continua respondendo (fallback local)", view.Ok and view.Data.Synced == false)
	throwing = false
	server.World.Step(WB.SyncSeconds * 3)
	check("syncing não ficou preso: o backend voltou a ser chamado", adds >= 2)
	local recovered = invoke(server, other, "GetWorldBossState", {})
	check("Synced=true após o retorno do backend", recovered.Ok and recovered.Data.Synced == true)
end

-- =====================================================================
-- 3) Infinito: saída liquida uma vez, teto diário de repetição, origem
-- =====================================================================
do
	local server = boot()
	local player = addPlayer(server, 9631)
	strongTeam(server, player, 60)
	local profile = profileOf(server, player)
	local goldBefore = profile.Currencies.Gold
	server.World.Step(2)
	local started = invoke(server, player, "StartInfinite", { FromCheckpoint = false, TxId = tx() })
	check("corrida inicia", started.Ok)
	runUntil(server, function()
		return waveStarts(server, player) >= 3
	end, 300)
	check(
		"ao menos 2 ondas concluídas, ainda sem checkpoint",
		waveStarts(server, player) >= 3 and profile.Modes.InfiniteBestWave == 0
	)
	server.World.RemovePlayer(player)
	local paid = profile.Currencies.Gold - goldBefore
	check("sair paga as ondas não pagas (ouro e recorde)", paid > 0 and profile.Modes.InfiniteBestWave >= 2)
	local bestAfter = profile.Modes.InfiniteBestWave
	local goldAfter = profile.Currencies.Gold
	server.World.Step(10)
	check(
		"pago uma só vez (sem corrida com o BattleStopped)",
		profile.Currencies.Gold == goldAfter and profile.Modes.InfiniteBestWave == bestAfter
	)
end

do
	local server = boot()
	local player = addPlayer(server, 9641)
	strongTeam(server, player, 60)
	local profile = profileOf(server, player)
	-- Tudo abaixo do recorde é repetição; teto diário de ouro de repetição já esgotado.
	profile.Modes.InfiniteBestWave = 100
	profile.Stats.InfiniteBestWave = 49 -- abaixo da badge (a badge pagaria ouro)
	local dayKey = math.floor(server.World.os.time() / 86400)
	profile.Cooldowns[InfiniteCatalog.ReplayDayKey] = dayKey
	profile.Cooldowns[InfiniteCatalog.ReplayGoldKey] = InfiniteCatalog.ReplayDailyGoldCap
	local goldBefore = profile.Currencies.Gold
	server.World.Step(2)
	local started = invoke(server, player, "StartInfinite", { FromCheckpoint = false, TxId = tx() })
	check("corrida de repetição inicia", started.Ok)
	runUntil(server, function()
		return waveStarts(server, player) >= 3
	end, 300)
	goldBefore = profile.Currencies.Gold -- descarta ouro de outras fontes (ex.: recompensas de badge) já creditado
	invoke(server, player, "RetreatBattle", { BattleId = started.Data.BattleId })
	server.World.Step(3)
	check("teto diário esgotado: repetição não paga ouro", profile.Currencies.Gold == goldBefore)
	check(
		"contador do teto persistido em Cooldowns",
		profile.Cooldowns[InfiniteCatalog.ReplayGoldKey] == InfiniteCatalog.ReplayDailyGoldCap
	)

	-- Dia seguinte: o teto reabre.
	server.World.EpochBase += 86400
	server.World.Step(2)
	goldBefore = profile.Currencies.Gold
	local again = invoke(server, player, "StartInfinite", { FromCheckpoint = false, TxId = tx() })
	check("nova corrida no dia seguinte", again.Ok)
	runUntil(server, function()
		return waveStarts(server, player) >= 6
	end, 300)
	goldBefore = profile.Currencies.Gold
	invoke(server, player, "RetreatBattle", { BattleId = again.Data.BattleId })
	server.World.Step(3)
	check("novo dia: repetição volta a pagar (com o fator reduzido)", profile.Currencies.Gold > goldBefore)
	check(
		"novo dia: respeita o teto",
		(profile.Cooldowns[InfiniteCatalog.ReplayGoldKey] or 0) <= InfiniteCatalog.ReplayDailyGoldCap
			and profile.Cooldowns[InfiniteCatalog.ReplayDayKey] == dayKey + 1
	)
end

-- =====================================================================
-- 4) PvP: derrota recompensada também limitada pelo teto diário
-- =====================================================================
do
	local server = boot()
	local weak = addPlayer(server, 9651)
	local strong = addPlayer(server, 9652)
	unlock(server, weak)
	strongTeam(server, strong, 80)
	local profile = profileOf(server, weak)
	local today = server.Services.PvPService.DayKey(server.World.os.time())

	profile.Modes.PvPDayKey = today
	profile.Modes.PvPRewardedToday = PVP.DailyRewardedWins - 1
	local goldBefore = profile.Currencies.Gold
	local started = slow(server, weak, "ChallengePvP", { OpponentUserId = 9652, TxId = tx() })
	check("duelo inicia", started.Ok)
	runUntil(server, function()
		return #server.World.SentTo(weak, "PvPResult") >= 1
	end, 400)
	server.World.Step(1)
	local first = server.World.SentTo(weak, "PvPResult")[1]
	check("o time inicial perde para o time forte", first ~= nil and not first.Victory)
	check(
		"1ª derrota com teto livre paga o consolo",
		first ~= nil and first.Rewarded and profile.Currencies.Gold >= goldBefore + PVP.LossGold
	)
	check("a derrota consumiu o teto diário combinado", profile.Modes.PvPRewardedToday == PVP.DailyRewardedWins)
	check("derrota não conta como vitória", profile.Stats.PvPWins == 0)

	-- Teto atingido: outra derrota (contra o simulado ou outro oponente) não paga mais.
	profile.Modes.PvPLastOpponent = {}
	local goldMid = profile.Currencies.Gold
	local second = slow(server, weak, "ChallengePvP", { OpponentUserId = 9652, TxId = tx() })
	check("2º duelo inicia", second.Ok)
	runUntil(server, function()
		return #server.World.SentTo(weak, "PvPResult") >= 2
	end, 400)
	server.World.Step(1)
	local result2 = server.World.SentTo(weak, "PvPResult")[2]
	check(
		"teto diário atingido: derrota sem consolo",
		result2 ~= nil and not result2.Rewarded and profile.Currencies.Gold == goldMid
	)
	check("contador não passa do teto", profile.Modes.PvPRewardedToday == PVP.DailyRewardedWins)
end

print(string.format("a3e_qa: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a3e_qa falhou")
end
