--!strict
--[[
	Harness de 2 jogadores simultâneos (Agente 1, Fase 4) — rodar com: lune run tests/a1_two_players.spec.luau

	Sobe os serviços REAIS (Core + TeamService/IndexService/CombatEngine/ModeManagerService) dentro de um
	mundo Roblox falso (tests/support/fake_world.luau, relógio virtual) e exercita dois jogadores ao mesmo
	tempo pelos Remotes de verdade (validação, rate limit, lock, handlers). O que o Lune NÃO cobre
	(Players/Friends reais do Roblox, game.PrivateServerId real, replicação) fica no roteiro de Studio:
	docs/ROTEIRO_TESTE_STUDIO.md.
]]

local Loader = (require :: any)("./support/world_loader")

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

local HERO_ID = "cinder_apprentice"

type Server = any

local function newServer(options: any?): Server
	return Loader.boot(options)
end

local function loaded(server: Server, userId: number, accountAge: number?): any
	local player = server.World.AddPlayer({ UserId = userId, AccountAge = accountAge })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	return player
end

-- Entrega um herói e o coloca no slot 1 (pelo caminho real: lock + CreateUnit).
local function equipHero(server: Server, player: any)
	local services = server.Services
	services.PlayerLockService.RunLocked(player, function()
		local uid = services.EconomyService.CreateUnit(player, "Hero", HERO_ID, { Source = "Gacha" })
		local profile = services.DataService.GetProfile(player)
		profile.Team.HeroUids[1] = uid
		profile.Inventory.Heroes[uid].Level = 40 -- vitória garantida: o teste é de isolamento, não de balanceamento
		return { Ok = true, Data = uid }
	end)
end

local function profileOf(server: Server, player: any): any
	return server.Services.DataService.GetProfile(player)
end

local function runUntil(server: Server, predicate: () -> boolean, maxSeconds: number): boolean
	local elapsed = 0
	while elapsed < maxSeconds do
		if predicate() then
			return true
		end
		server.World.Step(0.1)
		elapsed += 0.1
	end
	return predicate()
end

-- =====================================================================
-- 1) Isolamento de batalha entre dois jogadores
-- =====================================================================
do
	local server = newServer()
	local W = server.World
	local engine = server.Services.CombatEngine
	local a = loaded(server, 1001)
	local b = loaded(server, 1002)
	check("A e B carregaram perfil", profileOf(server, a) ~= nil and profileOf(server, b) ~= nil)
	check("perfis são tabelas distintas", profileOf(server, a) ~= profileOf(server, b))
	equipHero(server, a)
	equipHero(server, b)

	local startA = W.Invoke(a, "StartBattle", { StageId = "story_1_1" })
	local startB = W.Invoke(b, "StartBattle", { StageId = "story_1_1" })
	check("A iniciou batalha", startA.Ok == true)
	check("B iniciou batalha", startB.Ok == true)
	local idA = if startA.Ok then startA.Data.BattleId else ""
	local idB = if startB.Ok then startB.Data.BattleId else ""
	check("BattleIds distintos", idA ~= "" and idA ~= idB)
	check(
		"engine mapeia cada jogador à própria batalha",
		engine.GetBattleId(a) == idA and engine.GetBattleId(b) == idB
	)
	check("2 batalhas ativas", engine.GetActiveCount() == 2)

	-- A segunda StartBattle de A é recusada (já há batalha) e não toca em B.
	local again = W.Invoke(a, "StartBattle", { StageId = "story_1_1" })
	check("A não abre 2 batalhas", again.Ok == false and again.Error == "Busy")
	check("B segue com a mesma batalha", engine.GetBattleId(b) == idB)

	-- A desiste: B segue intacto.
	local goldA = profileOf(server, a).Currencies.Gold
	local goldB = profileOf(server, b).Currencies.Gold
	local retreat = W.Invoke(a, "RetreatBattle", { BattleId = idA })
	check("A desistiu", retreat.Ok == true)
	check("batalha de A encerrada", engine.GetBattleId(a) == nil)
	check("batalha de B continua", engine.GetBattleId(b) == idB)
	check("desistir não paga recompensa a A", profileOf(server, a).Currencies.Gold == goldA)

	-- Passa B pelo fim da batalha.
	local finished = runUntil(server, function()
		return engine.GetBattleId(b) ~= idB
	end, 600)
	check("batalha de B terminou", finished)
	local profileB = profileOf(server, b)
	check("B ganhou ouro da vitória", profileB.Currencies.Gold > goldB)
	check("B avançou a campanha", profileB.Account.HighestStageCleared >= 1)
	check("A não ganhou nada da vitória de B", profileOf(server, a).Currencies.Gold == goldA)
	check("A não avançou a campanha", profileOf(server, a).Account.HighestStageCleared == 0)
	check("sem erro em threads", #W.Errors == 0)
end

-- =====================================================================
-- 2) A sai no meio da batalha: B não é afetado e nada vaza
-- =====================================================================
do
	local server = newServer()
	local W = server.World
	local engine = server.Services.CombatEngine
	local lock = server.Services.PlayerLockService
	local handlersBaseline = W.ConnectedHandlers()
	local a = loaded(server, 2001)
	local b = loaded(server, 2002)
	equipHero(server, a)
	equipHero(server, b)
	local startA = W.Invoke(a, "StartBattle", { StageId = "story_1_1" })
	local startB = W.Invoke(b, "StartBattle", { StageId = "story_1_1" })
	local idB = startB.Data.BattleId
	check("ambas iniciaram", startA.Ok == true and startB.Ok == true)
	W.Step(1)

	W.RemovePlayer(a)
	W.Step(1)
	check("batalha de A removida do engine", engine.GetBattleId(a) == nil)
	check("1 batalha ativa (B)", engine.GetActiveCount() == 1)
	check("B continua na própria batalha", engine.GetBattleId(b) == idB)
	check("lock de A liberado", not lock.IsLocked(a))
	check("A deixou de ter perfil carregado", profileOf(server, a) == nil)
	local ended = runUntil(server, function()
		return engine.GetBattleId(b) ~= idB
	end, 600)
	check("B termina a batalha normalmente", ended)
	check("B recebeu a vitória", profileOf(server, b).Account.HighestStageCleared >= 1)
	check("sem erro em threads", #W.Errors == 0)
	check(
		"sessão de A foi liberada no Datastore",
		W.Datastore["User_2001"] ~= nil and W.Datastore["User_2001"].Locked == false
	)
	check("sessão de B segue ativa", W.Datastore["User_2002"] ~= nil and W.Datastore["User_2002"].Locked == true)

	-- Entra e sai várias vezes: o número de handlers conectados não cresce (sem vazamento de conexões).
	for round = 1, 5 do
		local temp = loaded(server, 3000 + round)
		W.RemovePlayer(temp)
		W.Step(1)
	end
	check("handlers de serviço estáveis após entra/sai", W.ConnectedHandlers() == handlersBaseline)
end

-- =====================================================================
-- 3) Friend Bonus: +5% por amigo, máximo +20%
-- =====================================================================
do
	local server = newServer()
	local W = server.World
	local economy = server.Services.EconomyService
	W.SetFriends(4001, 4002, true)
	local a = loaded(server, 4001)
	local b = loaded(server, 4002)
	local c = loaded(server, 4003)
	W.Step(2)
	check("A e B amigos: +5%", math.abs(economy.GetFriendBonus(a) - 0.05) < 1e-9)
	check("B vê A: +5%", math.abs(economy.GetFriendBonus(b) - 0.05) < 1e-9)
	check("C sem amigos: 0%", economy.GetFriendBonus(c) == 0)
	check("GetFriendsInServer coerente", economy.GetFriendsInServer(a) == 1 and economy.GetFriendsInServer(c) == 0)

	-- Bônus se aplica ao Grant com ApplyBoosts, só para quem tem amigo.
	local function goldFor(player: any): number
		local result: any
		server.Services.PlayerLockService.RunLocked(player, function()
			result = economy.Grant(player, { Gold = 1000 }, { Source = "Story", Reason = "test", ApplyBoosts = true })
			return { Ok = true, Data = true }
		end)
		return result.Granted.Gold or 0
	end
	check("Grant de A com bônus de 5%", goldFor(a) == 1050)
	check("Grant de C sem bônus", goldFor(c) == 1000)

	-- Teto de +20%: 5 amigos (6 jogadores) ainda dá 20%.
	local others: { any } = {}
	for index = 1, 5 do
		local userId = 4100 + index
		W.SetFriends(4001, userId, true)
		table.insert(others, loaded(server, userId))
	end
	W.Step(2)
	check("A com 6 amigos: teto +20%", math.abs(economy.GetFriendBonus(a) - 0.2) < 1e-9)

	-- Amigo sai: bônus recalculado.
	for _, other in others do
		W.RemovePlayer(other)
	end
	W.RemovePlayer(b)
	W.Step(2)
	check("sem amigos no servidor: bônus volta a 0", economy.GetFriendBonus(a) == 0)
	check("sem erro em threads", #W.Errors == 0)
end

-- =====================================================================
-- 4) VIP Server: dono x convidado, Training Dummy, sem recompensa
-- =====================================================================
do
	local server = newServer({ PrivateServer = { Id = "vip-test", OwnerId = 5001 } })
	local W = server.World
	local privateService = server.Services.PrivateServerService
	local anti = server.Services.AntiAbuseService
	local owner = loaded(server, 5001)
	local guest = loaded(server, 5002)
	equipHero(server, owner)
	check("servidor é privado", privateService.IsPrivateServer())
	check("dono reconhecido", privateService.GetView(owner).IsOwner and not privateService.GetView(guest).IsOwner)

	local riskBefore = anti.GetRiskScore(guest)
	local guestToggle = W.Invoke(guest, "SetTrainingDummy", { Enabled = true })
	check("convidado NÃO liga o dummy", guestToggle.Ok == false and guestToggle.Error == "RequirementNotMet")
	check("dummy segue desligado", not privateService.IsTrainingDummyEnabled())
	check("convidado gera sinal de abuso", anti.GetRiskScore(guest) > riskBefore)
	check("dono não tem risco por isso", anti.GetRiskScore(owner) == 0)

	local ownerToggle = W.Invoke(owner, "SetTrainingDummy", { Enabled = true })
	check("dono liga o dummy", ownerToggle.Ok == true and privateService.IsTrainingDummyEnabled())
	check("convidado recebeu SessionUpdate com dummy", #W.SentTo(guest, "SessionUpdate") > 0)

	-- Treino: sem recompensa e sem ouro/xp/progresso.
	local profile = profileOf(server, owner)
	local before =
		{ Gold = profile.Currencies.Gold, Xp = profile.Account.Xp, Stage = profile.Account.HighestStageCleared }
	local start = W.Invoke(owner, "StartBattle", { StageId = "training_dummy" })
	check("dono inicia o treino", start.Ok == true)
	W.Step(60)
	local battleId = server.Services.CombatEngine.GetBattleId(owner)
	check("treino segue ativo (sem fim)", battleId ~= nil)
	if battleId ~= nil then
		W.Invoke(owner, "RetreatBattle", { BattleId = battleId })
	end
	check("treino não paga ouro", profile.Currencies.Gold == before.Gold)
	check("treino não dá XP", profile.Account.Xp == before.Xp)
	check("treino não avança campanha", profile.Account.HighestStageCleared == before.Stage)
	check("treino não conta como tempo ativo (Trust)", profile.Account.ActivePlaySeconds == 0)

	-- Convidado não consegue usar o treino se o dono desligar.
	W.Invoke(owner, "SetTrainingDummy", { Enabled = false })
	local guestStart = W.Invoke(guest, "StartBattle", { StageId = "training_dummy" })
	check("treino desligado é recusado", guestStart.Ok == false)

	-- Dono sai com o dummy ligado: desliga para todos.
	W.Invoke(owner, "SetTrainingDummy", { Enabled = true })
	W.RemovePlayer(owner)
	W.Step(1)
	check("dono saiu: dummy desligado", not privateService.IsTrainingDummyEnabled())
	check("sem erro em threads", #W.Errors == 0)
end

-- Servidor público: ninguém liga o dummy.
do
	local server = newServer()
	local W = server.World
	local p = loaded(server, 5101)
	local response = W.Invoke(p, "SetTrainingDummy", { Enabled = true })
	check("servidor público recusa dummy", response.Ok == false)
	check("e registra sinal de abuso", server.Services.AntiAbuseService.GetRiskScore(p) > 0)
end

-- =====================================================================
-- 5) Cooldowns e recompensas presos ao perfil / os.time(), não à memória do servidor
-- =====================================================================
do
	local first = newServer({ PrivateServer = { Id = "vip-a", OwnerId = 6001 } })
	local W1 = first.World
	local p1 = loaded(first, 6001)
	local profile1 = profileOf(first, p1)
	local now = W1.os.time()
	profile1.Cooldowns["raid_test"] = now + 3600
	profile1.Currencies.Gold = 777
	first.Services.PrivateServerService.GetView(p1)
	W1.Invoke(p1, "SetTrainingDummy", { Enabled = true })
	W1.RemovePlayer(p1)
	W1.Step(2)
	local datastore = W1.Datastore

	-- "Reinício" do servidor privado 30 min depois: memória nova, Datastore igual, relógio global à frente.
	local second = newServer({
		Datastore = datastore,
		EpochBase = W1.os.time() + 1800,
		PrivateServer = { Id = "vip-b", OwnerId = 6001 },
	})
	local W2 = second.World
	local p2 = loaded(second, 6001)
	local profile2 = profileOf(second, p2)
	check("ouro persistiu no reinício", profile2.Currencies.Gold == 777)
	check("cooldown persistiu no perfil", profile2.Cooldowns["raid_test"] == now + 3600)
	check("cooldown ainda ativo (relógio global)", W2.os.time() < profile2.Cooldowns["raid_test"])
	check("dummy (memória) começa desligado", not second.Services.PrivateServerService.IsTrainingDummyEnabled())
	W2.Step(1900)
	check("cooldown vence só pelo relógio global", W2.os.time() >= profile2.Cooldowns["raid_test"])
	check("sem erro em threads", #W2.Errors == 0)
end

-- =====================================================================
-- 6) Limpeza no PlayerRemoving (locks, Trust/AntiAbuse, ActivityOrigin)
-- =====================================================================
do
	local server = newServer()
	local W = server.World
	local lock = server.Services.PlayerLockService
	local anti = server.Services.AntiAbuseService
	local a = loaded(server, 7001)
	local b = loaded(server, 7002)
	equipHero(server, a)
	equipHero(server, b)

	-- A gera risco e segura um lock longo; ao sair, tudo some e B segue operando.
	for _ = 1, 3 do
		W.Invoke(a, "RetreatBattle", { BattleId = "inexistente" })
	end
	local thread = coroutine.create(function()
		lock.RunLocked(a, function()
			server.World.task.wait(2)
			return { Ok = true, Data = true }
		end)
	end)
	coroutine.resume(thread)
	check("A com lock ocupado", lock.IsLocked(a))
	W.RemovePlayer(a)
	W.Step(5)
	check("lock de A liberado após sair", not lock.IsLocked(a))
	check("risco de A descartado", anti.GetRiskScore(a) == 0)
	check("B não é afetado pelo risco de A", anti.GetRiskScore(b) == 0)
	local response = W.Invoke(b, "StartBattle", { StageId = "story_1_1" })
	check("B segue jogando", response.Ok == true)

	-- A volta: estado novo (ActivityOrigin trata como login recente, sem herdar ação manual anterior).
	local a2 = loaded(server, 7001)
	check("A reentra com perfil novo carregado", profileOf(server, a2) ~= nil)
	check("A reentra sem risco herdado", anti.GetRiskScore(a2) == 0)
	check("sem erro em threads", #W.Errors == 0)
end

-- =====================================================================
-- Etapa 2: helpers para Raid / Trade / Auction (serviços reais, backends injetados)
-- =====================================================================
local GameConstants = require("../src/shared/Constants/GameConstants")
local RaidCatalog = require("../src/shared/Constants/RaidCatalog")

local txCounter = 0
local function tx(): string
	txCounter += 1
	return string.format("tx-2p-%06d", txCounter)
end

local function countOf(map: any): number
	local count = 0
	for _ in map do
		count += 1
	end
	return count
end

-- Sobe Core + Progression/Badge/Raid/Trade/Auction, com backends em memória (sem DataStore/MemoryStore reais).
local function bootEtapa2(): (Server, any)
	local server = newServer()
	for _, name in
		{
			"Systems/ProgressionService",
			"Systems/BadgeAwardService",
			"Systems/RaidService",
			"Systems/TradeService",
			"Systems/AuctionHouseService",
		}
	do
		local module = server.Require(name)
		module.Init()
		module.Start()
		server.Services[string.match(name, "/(.+)") :: string] = module
	end
	local store = server.Require("Systems/MarketStore")
	local env: any = { Delay = 0, Index = store.NewMemoryIndex() }
	local function wrap(memory: any, delayed: boolean): any
		local wrapper: any = { Name = "Fake" }
		function wrapper.Update(key: string, transform: (any) -> any): boolean
			if delayed and env.Delay > 0 then
				server.World.task.wait(env.Delay)
			end
			return memory.Update(key, transform)
		end
		function wrapper.Get(key: string): (boolean, any)
			if delayed and env.Delay > 0 then
				server.World.task.wait(env.Delay)
			end
			return memory.Get(key)
		end
		function wrapper.Remove(key: string): boolean
			return memory.Remove(key)
		end
		return wrapper
	end
	env.Auction = wrap(store.NewMemoryDurable(), true)
	env.Audit = wrap(store.NewMemoryDurable(), false)
	env.Mail = wrap(store.NewMemoryDurable(), false)
	server.Services.AuctionHouseService.SetBackend(env.Auction, env.Index)
	server.Services.TradeService.SetAuditBackend(env.Audit)
	server.Services.EconomyService.SetMailInboxBackend(env.Mail) -- correio REAL (sem SetMailer)
	return server, env
end

local function addTrusted(server: Server, userId: number): any
	local player = loaded(server, userId, 30)
	server.World.Step(1)
	local profile = profileOf(server, player)
	profile.Account.Level = 60
	profile.Account.HighestChapterCleared = 6
	profile.Account.ActivePlaySeconds = 4 * 3600
	profile.Currencies.MarketShards = 5000
	return player
end

local function giveHero(server: Server, player: any, heroId: string, extra: any?): string
	local profile = profileOf(server, player)
	local uid = server.Services.DataService.NewUid(profile, "h")
	local hero: any = {
		Uid = uid,
		HeroId = heroId,
		Level = 7,
		Xp = 0,
		Awakened = true,
		Duplicates = 0,
		GearUids = {},
		CrestUid = nil,
		Locked = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		Source = "Gacha",
		AcquiredAt = 100,
		ResaleLockUntil = 0,
	}
	for key, value in extra or {} do
		hero[key] = value
	end
	profile.Inventory.Heroes[uid] = hero
	return uid
end

local function call(server: Server, player: any, name: string, payload: any, wait: number): any
	server.World.Step(wait)
	return server.World.Invoke(player, name, payload)
end

-- =====================================================================
-- 7) Raid Co-op: 2 jogadores, HP do chefe compartilhado, entradas por jogador
-- =====================================================================
do
	local server = bootEtapa2()
	local W = server.World
	local raid = server.Services.RaidService
	local a = loaded(server, 8001)
	local b = loaded(server, 8002)
	local outsider = loaded(server, 8003)
	for _, p in { a, b } do
		local profile = profileOf(server, p)
		profile.Account.Level = 60
		local uids: { string } = {}
		server.Services.PlayerLockService.RunLocked(p, function()
			for _, id in { "solar_smith", "abyssal_distiller", "thorn_automaton", "tide_alchemist" } do
				table.insert(uids, server.Services.EconomyService.CreateUnit(p, "Hero", id, { Source = "Gacha" }))
			end
			return { Ok = true, Data = true }
		end)
		for index, uid in uids do
			profile.Inventory.Heroes[uid].Level = 30
			profile.Team.HeroUids[index] = uid
		end
	end
	local goldOutsider = profileOf(server, outsider).Currencies.Gold

	local created = call(
		server,
		a,
		"CreateRaidRoom",
		{ RaidId = "ember_sanctum", Difficulty = "Normal", Visibility = "Public" },
		0.6
	)
	check("A cria a sala Public", created.Ok == true)
	local roomId = created.Data.RoomId
	local joined = call(server, b, "JoinRaidRoom", { RoomId = roomId }, 0.6)
	check("B entra na sala de A", joined.Ok == true and #joined.Data.Members == 2)
	check("A recebeu RaidRoomUpdate com B", #W.SentTo(a, "RaidRoomUpdate") >= 2)
	local early = call(server, a, "StartRaid", { TxId = tx() }, 6.6)
	check("líder não inicia antes do Ready de B", early.Ok == false)
	check("B fica pronto", call(server, b, "SetRaidReady", { Ready = true }, 0.6).Ok == true)
	local started = call(server, a, "StartRaid", { TxId = tx() }, 6.6)
	check("A inicia a raid em dupla", started.Ok == true)
	check("A e B em batalhas do engine", server.Services.CombatEngine.GetBattleId(a) ~= nil)
	check("B em batalha do engine", server.Services.CombatEngine.GetBattleId(b) ~= nil)
	check(
		"cada um consumiu exatamente 1 entrada",
		profileOf(server, a).Modes.RaidEntriesUsed == 1 and profileOf(server, b).Modes.RaidEntriesUsed == 1
	)
	check("terceiro jogador não gastou entrada", profileOf(server, outsider).Modes.RaidEntriesUsed == 0)

	local bossMax = RaidCatalog.BossMaxHp("Normal", 2)
	local lastHp, monotonic, maxPhase2 = bossMax, true, 0
	local done = runUntil(server, function()
		local state = raid.GetRoomState(roomId)
		if state ~= nil then
			if state.BossHp > lastHp then
				monotonic = false
			end
			lastHp = state.BossHp
			maxPhase2 = math.max(maxPhase2, state.Phase2Triggers)
		end
		local sa = W.SentTo(a, "RaidSummary")
		local sb = W.SentTo(b, "RaidSummary")
		return #sa > 0 and #sb > 0
	end, 300)
	check("A e B receberam RaidSummary", done)
	local summaryA = W.SentTo(a, "RaidSummary")[1]
	local summaryB = W.SentTo(b, "RaidSummary")[1]
	check("vitória compartilhada nos dois", summaryA.Victory == true and summaryB.Victory == true)
	check("HP do chefe único só diminui", monotonic)
	local total = 0
	for _, entry in summaryA.Ranking do
		total += entry.Damage
	end
	check("soma dos danos dos 2 = HP máximo (chefe único)", #summaryA.Ranking == 2 and math.abs(total - bossMax) <= 3)
	check("Fase 2 disparou exatamente uma vez", maxPhase2 == 1)
	check("ambos qualificados recebem recompensa", summaryA.MyReward ~= nil and summaryB.MyReward ~= nil)
	check(
		"A e B contam 1 raid concluída",
		profileOf(server, a).Stats.RaidsCleared == 1 and profileOf(server, b).Stats.RaidsCleared == 1
	)
	check(
		"sala removida e jogadores livres",
		raid.GetRoomCount() == 0 and server.Services.CombatEngine.GetBattleId(a) == nil
	)
	check("terceiro jogador sem recompensa", profileOf(server, outsider).Currencies.Gold == goldOutsider)
	check("sem erro em threads", #W.Errors == 0)
end

-- =====================================================================
-- 8) Trade direto: convite, oferta, confirmação dupla, countdown, atomicidade, Soulbound
-- =====================================================================
do
	local server, env = bootEtapa2()
	local W = server.World
	local T = GameConstants.Trade
	local trade = server.Services.TradeService
	local a = addTrusted(server, 8101)
	local b = addTrusted(server, 8102)
	local heroUid = giveHero(server, a, "cinder_apprentice", { Level = 22 })
	local soulUid = giveHero(server, a, "cinder_apprentice", { IsSoulbound = true })
	local shardsA = profileOf(server, a).Currencies.MarketShards
	local shardsB = profileOf(server, b).Currencies.MarketShards

	local requestResponse = call(server, a, "RequestTrade", { UserId = 8102 }, 0.4)
	check("convite criado (Pending)", requestResponse.Ok == true and requestResponse.Data.State == "Pending")
	check("B recebeu o convite", #W.SentTo(b, "TradeRequestReceived") == 1)
	local tradeId = requestResponse.Data.TradeId
	check(
		"A não aceita o próprio convite",
		not call(server, a, "RespondTrade", { TradeId = tradeId, Accept = true }, 0.4).Ok
	)
	check("B aceita", call(server, b, "RespondTrade", { TradeId = tradeId, Accept = true }, 0.4).Ok)

	local soulOffer = call(
		server,
		a,
		"SetTradeOffer",
		{ TradeId = tradeId, Items = { { Kind = "Hero", Uid = soulUid } }, MarketShards = 0 },
		0.4
	)
	check("item Soulbound bloqueado na oferta", soulOffer.Ok == false)
	check("A segue com o Soulbound", profileOf(server, a).Inventory.Heroes[soulUid] ~= nil)
	check(
		"A oferece herói + 100 shards",
		call(
			server,
			a,
			"SetTradeOffer",
			{ TradeId = tradeId, Items = { { Kind = "Hero", Uid = heroUid } }, MarketShards = 100 },
			0.4
		).Ok
	)
	check(
		"B oferece 10 shards",
		call(server, b, "SetTradeOffer", { TradeId = tradeId, Items = {}, MarketShards = 10 }, 0.4).Ok
	)
	check("A confirma", call(server, a, "ConfirmTrade", { TradeId = tradeId, Confirmed = true }, 0.4).Ok)
	local both = call(server, b, "ConfirmTrade", { TradeId = tradeId, Confirmed = true }, 0.4)
	check(
		"dupla confirmação inicia countdown",
		both.Ok and both.Data.State == "Countdown" and both.Data.CountdownEndsAt > 0
	)
	check("nada muda durante o countdown", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)

	-- Mudança de oferta no meio do countdown reseta; a troca antiga não executa.
	W.Step(2)
	local changed = call(server, b, "SetTradeOffer", { TradeId = tradeId, Items = {}, MarketShards = 20 }, 0.4)
	check("mudança reseta (Open, sem confirmações)", changed.Ok and changed.Data.State == "Open")
	W.Step(T.CountdownSeconds + 2)
	check("troca antiga NÃO executa", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	call(server, a, "ConfirmTrade", { TradeId = tradeId, Confirmed = true }, 0.4)
	call(server, b, "ConfirmTrade", { TradeId = tradeId, Confirmed = true }, 0.4)
	W.Step(T.CountdownSeconds + 1)

	check(
		"A perdeu o herói e B o recebeu (atômico)",
		profileOf(server, a).Inventory.Heroes[heroUid] == nil and countOf(profileOf(server, b).Inventory.Heroes) >= 1
	)
	local movedLevel = 0
	for _, hero in profileOf(server, b).Inventory.Heroes do
		if hero.HeroId == "cinder_apprentice" and hero.Source == "Trade" then
			movedLevel = hero.Level
		end
	end
	check("herói preservou Level e ganhou Source Trade", movedLevel == 22)
	check(
		"shards: A -100 +20, B +100 -20",
		profileOf(server, a).Currencies.MarketShards == shardsA - 80
			and profileOf(server, b).Currencies.MarketShards == shardsB + 80
	)
	check("A não perdeu o Soulbound", profileOf(server, a).Inventory.Heroes[soulUid] ~= nil)
	check("estado Done para os dois", W.SentTo(a, "TradeUpdate")[#W.SentTo(a, "TradeUpdate")].State == "Done")
	local auditA = trade.GetAudit(8101)
	local auditB = trade.GetAudit(8102)
	check(
		"auditoria persistida só com UserIds",
		#auditA == 1 and #auditB == 1 and auditA[1].With == 8102 and auditB[1].With == 8101
	)
	check("backend de auditoria é o injetado", trade.GetAuditBackendName() == "Fake" and env.Audit ~= nil)
	check("sem erro em threads", #W.Errors == 0)
end

-- =====================================================================
-- 9) Auction House: listar, compra concorrente (só 1 vence), proventos pelo Mailbox REAL
-- =====================================================================
do
	local server, env = bootEtapa2()
	local W = server.World
	local service = server.Services.AuctionHouseService
	local seller = addTrusted(server, 8201)
	local buyer1 = addTrusted(server, 8202)
	local buyer2 = addTrusted(server, 8203)
	local heroUid = giveHero(server, seller, "umbral_regulator") -- Legendary: faixa 300..1500
	local totalBefore = 0
	for _, p in { seller, buyer1, buyer2 } do
		totalBefore += profileOf(server, p).Currencies.MarketShards
	end

	local listed = call(
		server,
		seller,
		"CreateAuctionListing",
		{ Item = { Kind = "Hero", Uid = heroUid }, Price = 1000, TxId = tx() },
		4
	)
	check(
		"listagem criada com taxa 2% queimada",
		listed.Ok and profileOf(server, seller).Currencies.MarketShards == 5000 - 20
	)
	check("item foi para o escrow", profileOf(server, seller).Inventory.Heroes[heroUid] == nil)
	local listingId = listed.Data.ListingId
	local seen = call(server, buyer1, "SearchAuction", { Kind = "", Rarity = "", Sort = "PriceAsc", Page = 1 }, 2.5)
	check("B1 enxerga o anúncio na busca", seen.Ok and #seen.Data.Listings == 1)

	env.Delay = 0.05
	local out: any = {}
	for slot, player in { one = buyer1, two = buyer2 } do
		local remote =
			W.game:GetService("ReplicatedStorage"):FindFirstChild("PSLRemotes"):FindFirstChild("BuyAuctionListing")
		W.task.spawn(function()
			out[slot] = remote.OnServerInvoke(player, { ListingId = listingId, TxId = tx() })
		end)
	end
	W.Step(10)
	env.Delay = 0
	local oks = (if out.one ~= nil and out.one.Ok then 1 else 0) + (if out.two ~= nil and out.two.Ok then 1 else 0)
	check("compra concorrente: exatamente 1 vence", out.one ~= nil and out.two ~= nil and oks == 1)
	local winner = if out.one ~= nil and out.one.Ok then buyer1 else buyer2
	local loser = if winner == buyer1 then buyer2 else buyer1
	check(
		"só o vencedor pagou 1000",
		profileOf(server, winner).Currencies.MarketShards == 4000
			and profileOf(server, loser).Currencies.MarketShards == 5000
	)
	W.Step(5)

	-- Proventos e item chegam pelo Mailbox real e são resgatados via ClaimAllMail.
	local sellerProfile = profileOf(server, seller)
	local winnerProfile = profileOf(server, winner)
	check(
		"vendedor tem 1 carta de proventos",
		#sellerProfile.Mailbox.Items == 1 and sellerProfile.Mailbox.Items[1].Reward.MarketShards == 900
	)
	check(
		"comprador tem 1 carta com o herói",
		#winnerProfile.Mailbox.Items == 1 and #winnerProfile.Mailbox.Items[1].Attachments.Heroes == 1
	)
	check("perdedor não recebeu carta", #profileOf(server, loser).Mailbox.Items == 0)
	local claimedSeller = call(server, seller, "ClaimAllMail", { TxId = tx() }, 2)
	check("vendedor resgata 900 shards", claimedSeller.Ok and sellerProfile.Currencies.MarketShards == 5000 - 20 + 900)
	local claimedBuyer = call(server, winner, "ClaimAllMail", { TxId = tx() }, 2)
	check("comprador resgata o herói", claimedBuyer.Ok)
	local gotHero: any = nil
	for _, hero in winnerProfile.Inventory.Heroes do
		if hero.HeroId == "umbral_regulator" then
			gotHero = hero
		end
	end
	check(
		"herói entregue com cooldown de revenda de 24 h",
		gotHero ~= nil and gotHero.Source == "Auction" and gotHero.ResaleLockUntil > W.os.time() + 86000
	)
	local resale = call(
		server,
		winner,
		"CreateAuctionListing",
		{ Item = { Kind = "Hero", Uid = gotHero.Uid }, Price = 1000, TxId = tx() },
		4
	)
	check("revenda imediata bloqueada", resale.Ok == false)
	local totalAfter = 0
	for _, p in { seller, buyer1, buyer2 } do
		totalAfter += profileOf(server, p).Currencies.MarketShards
	end
	check("queimado = taxa de listagem 20 + imposto 100", totalBefore - totalAfter == 120)
	check("anúncio fechado", service.ReadListing(listingId).Status == "Closed")
	check("sem erro em threads", #W.Errors == 0)
end

print(string.format("\na1_two_players: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("a1_two_players falhou")
end
