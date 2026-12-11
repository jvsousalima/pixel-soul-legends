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

print(string.format("\na1_two_players: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("a1_two_players falhou")
end
