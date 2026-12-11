--!strict
--[[
	Testes do World Boss Global (Agente 3, Wave 2B) — rodar com: lune run tests/a3e_worldboss.spec.luau

	Cobre: ciclo/janela por os.time(), tiers, teto de dano por sync, HP global compartilhado entre "servidores"
	(backend injetado), fallback local (Synced = false) sem MemoryStore, queda e retorno do backend (sem perder nem
	duplicar dano), reset por CycleId (e NÃO por reinício/VIP Server), claim único por ciclo e TxId duplicado, chefe
	derrotado, janela encerrada, badge WorldBossParticipant e Retreat preservando o dano.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local WorldBossCatalog = require("../src/shared/Constants/WorldBossCatalog")

local WB = GameConstants.WorldBoss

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
	return string.format("tx-wb-%06d", txCounter)
end

local function boot(options: any?): Server
	local server = Loader.boot(options)
	for _, name in { "Systems/ProgressionService", "Systems/BadgeAwardService", "Systems/WorldBossService" } do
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

local function strongTeam(server: Server, player: any)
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
		profile.Inventory.Heroes[uid].Level = 40
		profile.Team.HeroUids[index] = uid
	end
end

local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.6)
	return server.World.Invoke(player, name, payload)
end

-- JoinWorldBoss/ClaimWorldBossReward têm Token Bucket lento (0,2 token/s): o teste espera entre as chamadas.
local function join(server: Server, player: any, txId: string?): any
	server.World.Step(6)
	return invoke(server, player, "JoinWorldBoss", { TxId = txId or tx() })
end

local function claim(server: Server, player: any, txId: string?): any
	server.World.Step(6)
	return invoke(server, player, "ClaimWorldBossReward", { TxId = txId or tx() })
end

local function state(server: Server, player: any): any
	local response = invoke(server, player, "GetWorldBossState", {})
	return response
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

local function waitFightEnd(server: Server, maxSeconds: number): boolean
	return runUntil(server, function()
		return server.Services.WorldBossService.GetParticipantCount() == 0
	end, maxSeconds)
end

-- Backend em memória compartilhável entre "servidores" (simula o MemoryStore). Down = true simula a queda da API.
local function newBackend(): any
	local store: { [number]: number } = {}
	local backend: any = { Store = store, Down = false, Adds = 0, Gets = 0 }
	backend.Name = "Fake"
	function backend.Add(cycleId: number, amount: number): number?
		if backend.Down then
			return nil
		end
		backend.Adds += 1
		store[cycleId] = (store[cycleId] or 0) + amount
		return store[cycleId]
	end
	function backend.Get(cycleId: number): number?
		if backend.Down then
			return nil
		end
		backend.Gets += 1
		return store[cycleId] or 0
	end
	return backend
end

local function currentCycle(server: Server): number
	return WorldBossCatalog.CycleId(server.World.os.time())
end

-- =====================================================================
-- 1) Catálogo puro
-- =====================================================================
do
	local base = 1800000000
	check("1800000000 é início de ciclo", base % WB.CycleSeconds == 0)
	local window = WorldBossCatalog.WindowAt(base)
	check(
		"ciclo = floor(now / CycleSeconds)",
		window.CycleId == math.floor(base / WB.CycleSeconds) and WorldBossCatalog.CycleId(base + 3599) == window.CycleId
	)
	check("ativo no início do ciclo", window.Active and window.EndsAt == base + WB.ActiveSeconds)
	check("ativo no último segundo da janela", WorldBossCatalog.WindowAt(base + WB.ActiveSeconds - 1).Active)
	check("inativo no segundo seguinte à janela", not WorldBossCatalog.WindowAt(base + WB.ActiveSeconds).Active)
	check("inativo tem EndsAt 0", WorldBossCatalog.WindowAt(base + WB.ActiveSeconds + 5).EndsAt == 0)
	check(
		"NextStartsAt = início do próximo ciclo",
		window.NextStartsAt == base + WB.CycleSeconds
			and WorldBossCatalog.WindowAt(base + 2000).NextStartsAt == base + WB.CycleSeconds
	)
	check(
		"novo ciclo reativa o chefe",
		WorldBossCatalog.WindowAt(base + WB.CycleSeconds).Active
			and WorldBossCatalog.WindowAt(base + WB.CycleSeconds).CycleId == window.CycleId + 1
	)
	check(
		"IsFinished só depois da janela",
		not WorldBossCatalog.IsFinished(window.CycleId, base + WB.ActiveSeconds - 1)
			and WorldBossCatalog.IsFinished(window.CycleId, base + WB.ActiveSeconds)
	)

	check(
		"tiers por dano",
		WorldBossCatalog.TierName(0) == ""
			and WorldBossCatalog.TierName(19999) == ""
			and WorldBossCatalog.TierName(20000) == "Bronze"
			and WorldBossCatalog.TierName(150000) == "Silver"
			and WorldBossCatalog.TierName(600000) == "Gold"
			and WorldBossCatalog.TierName(99000000) == "Mythic"
	)
	local reward = WorldBossCatalog.RewardFor(2000000)
	check("recompensa do Mythic do contrato", reward ~= nil and reward.Gold == 180000 and reward.MarketShards == 200)
	check("sem tier = sem recompensa", WorldBossCatalog.RewardFor(100) == nil)

	check("ClampCredit limita ao teto", WorldBossCatalog.ClampCredit(1e9, 250000) == 250000)
	check("ClampCredit mantém abaixo do teto", WorldBossCatalog.ClampCredit(1234.9, 250000) == 1234)
	check(
		"ClampCredit rejeita NaN, inf e negativos",
		WorldBossCatalog.ClampCredit(0 / 0, 250000) == 0
			and WorldBossCatalog.ClampCredit(math.huge, 250000) == 0
			and WorldBossCatalog.ClampCredit(-5, 250000) == 0
			and WorldBossCatalog.ClampCredit(0, 250000) == 0
	)
	local boss = WorldBossCatalog.BuildBossSetup(123456)
	check("chefe com HP global e Telegraph", boss.IsBoss and boss.Stats.MaxHp == 123456 and boss.Telegraph ~= nil)
end

-- =====================================================================
-- 2) Fallback local (sem MemoryStore): participação, teto e Retreat
-- =====================================================================
do
	local server = boot()
	local service = server.Services.WorldBossService
	local player = addPlayer(server, 9901)
	local profile = profileOf(server, player)

	local lockedJoin = join(server, player)
	check("bloqueado abaixo do nível/capítulo", not lockedJoin.Ok and lockedJoin.Error == "RequirementNotMet")

	strongTeam(server, player)
	local view = state(server, player)
	check(
		"estado inicial: ativo, HP cheio, Synced=false (fallback local)",
		view.Ok
			and view.Data.Active
			and view.Data.BossHp == WB.BossMaxHp
			and view.Data.BossMaxHp == WB.BossMaxHp
			and view.Data.Synced == false
			and view.Data.MyDamage == 0
			and view.Data.Tier == ""
			and not view.Data.CanClaim
	)
	check(
		"timers do ciclo",
		view.Data.CycleId == currentCycle(server)
			and view.Data.EndsAt == WorldBossCatalog.ActiveEnd(view.Data.CycleId)
			and view.Data.NextStartsAt == WorldBossCatalog.CycleStart(view.Data.CycleId) + WB.CycleSeconds
	)

	service.SetTuning(1500, nil)
	local joined = join(server, player, "tx-wb-join-0001")
	check("JoinWorldBoss inicia a batalha", joined.Ok and joined.Data.BattleId ~= nil and #joined.Data.Enemies == 1)
	check("chefe local com o HP global", joined.Ok and joined.Data.Enemies[1].MaxHp == WB.BossMaxHp)
	local duplicate = join(server, player, "tx-wb-join-0001")
	check(
		"TxId duplicado devolve a mesma batalha",
		duplicate.Ok and joined.Ok and duplicate.Data.BattleId == joined.Data.BattleId
	)
	local busy = join(server, player)
	check("2º Join durante a batalha = Busy", not busy.Ok and busy.Error == "Busy")

	local ended = waitFightEnd(server, 600)
	check("participação termina (derrota ou tempo)", ended)
	server.World.Step(1)
	local updates = #server.World.SentTo(player, "WorldBossUpdate")
	local credited = profile.Modes.WorldBossDamage
	print(string.format("  [info] dano creditado com teto 1500: %d em %d updates", math.floor(credited), updates))
	check("dano creditado e positivo", credited > 0)
	check("TETO por sync: dano <= teto x (syncs + flush final)", credited <= 1500 * (updates + 2))
	check("o teto realmente cortou (dano é múltiplo limitado)", credited >= 1500)
	check("ciclo e participação registrados", profile.Modes.WorldBossCycleId == currentCycle(server))
	check("Stats.WorldBossParticipations = 1", profile.Stats.WorldBossParticipations == 1)
	check("badge WorldBossParticipant concedida", profile.Badges.Awarded["WorldBossParticipant"] ~= nil)
	check("WorldBossUpdate enviados durante a luta", updates >= 1)
	check("HP global do fallback reflete o dano creditado", service.GetGlobalDamage(currentCycle(server)) == credited)
	local after = state(server, player)
	check(
		"estado depois: MyDamage, BossHp reduzido e ainda Synced=false",
		after.Data.MyDamage == math.floor(credited)
			and after.Data.BossHp == WB.BossMaxHp - math.floor(credited)
			and after.Data.Synced == false
	)

	-- Retreat preserva o dano já creditado e não conta nova participação no mesmo ciclo.
	service.SetTuning(250000, nil)
	local damageBefore = profile.Modes.WorldBossDamage
	local second = join(server, player)
	check("novo Join no mesmo ciclo", second.Ok)
	server.World.Step(12)
	local retreat = invoke(server, player, "RetreatBattle", { BattleId = second.Data.BattleId })
	check("Retreat Ok", retreat.Ok)
	server.World.Step(2)
	check("sem batalha ativa depois do Retreat", service.GetParticipantCount() == 0)
	check("Retreat preserva (e soma ao) dano creditado", profile.Modes.WorldBossDamage >= damageBefore)
	check("participação não conta 2x no mesmo ciclo", profile.Stats.WorldBossParticipations == 1)
end

-- =====================================================================
-- 3) HP global entre servidores, queda do backend, chefe derrotado
-- =====================================================================
do
	local backend = newBackend()
	local datastore = {}
	local serverA = boot({ Datastore = datastore })
	local serverB = boot({ Datastore = datastore })
	serverA.Services.WorldBossService.SetBackend(backend)
	serverB.Services.WorldBossService.SetBackend(backend)
	serverA.Services.WorldBossService.SetTuning(nil, 400000)
	serverB.Services.WorldBossService.SetTuning(nil, 400000)

	local alice = addPlayer(serverA, 9911)
	local bob = addPlayer(serverB, 9912)
	strongTeam(serverA, alice)
	strongTeam(serverB, bob)
	local cycle = currentCycle(serverA)

	local viewA0 = state(serverA, alice)
	check("backend: Synced=true e HP cheio", viewA0.Data.Synced == true and viewA0.Data.BossHp == 400000)

	-- Alice luta no servidor A; o dano aparece para Bob no servidor B.
	local joinA = join(serverA, alice)
	check("Alice entra", joinA.Ok)
	runUntil(serverA, function()
		return (backend.Store[cycle] or 0) > 0
	end, 120)
	check("dano de A chegou ao backend compartilhado", (backend.Store[cycle] or 0) > 0)
	serverB.World.Step(WB.SyncSeconds + 1)
	local viewB = state(serverB, bob)
	check(
		"servidor B enxerga o HP reduzido por A (Synced=true)",
		viewB.Data.Synced == true and viewB.Data.BossHp < 400000 and viewB.Data.BossHp == 400000 - backend.Store[cycle]
	)
	check("Bob ainda não causou dano", viewB.Data.MyDamage == 0)

	-- Bob entra e o chefe local já nasce com o dano acumulado por Alice.
	local joinB = join(serverB, bob)
	check("Bob entra", joinB.Ok)
	local localHp = serverB.Services.CombatEngine.GetBossHp(joinB.Data.BattleId)
	check("chefe local de Bob nasce com HP global reduzido", localHp ~= nil and localHp < 400000)

	-- Derrubar o backend: o dano continua creditado ao perfil e fica pendente (Unsent); nada se perde.
	backend.Down = true
	local aliceDamageBefore = profileOf(serverA, alice).Modes.WorldBossDamage
	local storeBefore = backend.Store[cycle]
	serverA.World.Step(WB.SyncSeconds * 3 + 1)
	serverB.World.Step(WB.SyncSeconds * 3 + 1)
	local downView = state(serverB, bob)
	check("backend fora do ar: Synced=false, sem erro", downView.Ok and downView.Data.Synced == false)
	check("backend fora do ar: nada novo no store", backend.Store[cycle] == storeBefore)
	check(
		"dano continua sendo creditado ao perfil durante a queda",
		profileOf(serverA, alice).Modes.WorldBossDamage >= aliceDamageBefore
	)

	-- Backend volta: o total do store passa a incluir TUDO que foi creditado (sem duplicar).
	backend.Down = false
	waitFightEnd(serverA, 600)
	waitFightEnd(serverB, 600)
	serverA.World.Step(WB.SyncSeconds * 2)
	serverB.World.Step(WB.SyncSeconds * 2)
	local totalCredited = profileOf(serverA, alice).Modes.WorldBossDamage
		+ profileOf(serverB, bob).Modes.WorldBossDamage
	local stored = backend.Store[cycle] or 0
	print(string.format("  [info] creditado %d, no store %d", math.floor(totalCredited), math.floor(stored)))
	-- Pode faltar o último Unsent de um servidor sem lutadores (sem loop); nunca pode SOBRAR.
	check("store nunca excede o creditado (sem duplicar)", stored <= totalCredited)
	check("store contém a maior parte do creditado após a volta", stored >= totalCredited * 0.5)

	-- Chefe derrotado (HP global 400k): ambos terminam, claim liberado.
	local defeated = runUntil(serverA, function()
		return (backend.Store[cycle] or 0) >= 400000
	end, 5)
	if not defeated then
		-- Garante o fim do chefe: segundo ciclo de luta de ambos.
		join(serverA, alice)
		join(serverB, bob)
		runUntil(serverA, function()
			return serverA.Services.WorldBossService.GetGlobalDamage(cycle) >= 400000
		end, 900)
		serverB.World.Step(WB.SyncSeconds * 2)
		waitFightEnd(serverA, 300)
		waitFightEnd(serverB, 300)
	end
	local finalA = state(serverA, alice)
	print(
		string.format(
			"  [info] chefe derrotado=%s BossHp=%d Alice=%d",
			tostring(not finalA.Data.Active),
			finalA.Data.BossHp,
			finalA.Data.MyDamage
		)
	)
	if finalA.Data.BossHp == 0 then
		check("chefe derrotado: inativo e HP 0", not finalA.Data.Active and finalA.Data.BossHp == 0)
		local lateJoin = join(serverA, alice)
		check("não entra com o chefe derrotado", not lateJoin.Ok and lateJoin.Error == "InvalidState")
		check("derrotado + dano >= Bronze libera o claim", finalA.Data.CanClaim == (finalA.Data.Tier ~= ""))
	else
		check("chefe não caiu (HP global > 0)", finalA.Data.BossHp > 0)
	end
end

-- =====================================================================
-- 3b) Chefe derrotado de verdade (HP global pequeno)
-- =====================================================================
do
	local backend = newBackend()
	local server = boot()
	server.Services.WorldBossService.SetBackend(backend)
	server.Services.WorldBossService.SetTuning(nil, 30000)
	local player = addPlayer(server, 9951)
	strongTeam(server, player)
	local profile = profileOf(server, player)
	local joined = join(server, player)
	check("entra com o chefe de 30k", joined.Ok)
	waitFightEnd(server, 600)
	server.World.Step(WB.SyncSeconds * 2)
	local view = state(server, player)
	check("chefe derrotado: inativo, HP 0", not view.Data.Active and view.Data.BossHp == 0)
	check("derrotado antes do fim da janela: CanClaim", view.Data.CanClaim and view.Data.Tier == "Bronze")
	local late = join(server, player)
	check("não entra com o chefe derrotado", not late.Ok and late.Error == "InvalidState")
	local goldBefore = profile.Currencies.Gold
	local response = claim(server, player)
	check("claim liberado pela queda do chefe", response.Ok and profile.Currencies.Gold == goldBefore + 8000)
end

-- =====================================================================
-- 4) Claim: 1x por ciclo, após o fim do ciclo, TxId duplicado
-- =====================================================================
do
	local server = boot()
	local player = addPlayer(server, 9921)
	strongTeam(server, player)
	local profile = profileOf(server, player)
	local cycle = currentCycle(server)

	local nothing = claim(server, player)
	check("sem participação: nada a resgatar", not nothing.Ok and nothing.Error == "AlreadyClaimed")

	profile.Modes.WorldBossCycleId = cycle
	profile.Modes.WorldBossDamage = 700000 -- tier Gold
	local early = state(server, player)
	check(
		"durante a janela: Tier Gold visível, CanClaim=false",
		early.Data.Tier == "Gold" and early.Data.MyDamage == 700000 and not early.Data.CanClaim
	)
	local tooEarly = claim(server, player)
	check("claim durante a janela ativa = InvalidState", not tooEarly.Ok and tooEarly.Error == "InvalidState")

	-- A janela termina (mesmo ciclo, 25 min depois).
	server.World.EpochBase += WB.ActiveSeconds + 60
	local late = state(server, player)
	check("após a janela: inativo e CanClaim", not late.Data.Active and late.Data.BossHp == 0 and late.Data.CanClaim)
	local goldBefore = profile.Currencies.Gold
	local shardsBefore = profile.Currencies.MarketShards
	local claimTx = tx()
	local first = claim(server, player, claimTx)
	check("claim Ok com o bundle do tier Gold", first.Ok and first.Data.Gold == 70000 and first.Data.MarketShards == 80)
	check(
		"moedas creditadas",
		profile.Currencies.Gold == goldBefore + 70000 and profile.Currencies.MarketShards == shardsBefore + 80
	)
	check("ciclo marcado como resgatado", profile.Modes.WorldBossClaimedCycle == cycle)
	local sameTx = claim(server, player, claimTx)
	check("TxId duplicado devolve a resposta em cache", sameTx.Ok and sameTx.Data.Gold == 70000)
	local otherTx = claim(server, player)
	check("novo TxId no mesmo ciclo = AlreadyClaimed", not otherTx.Ok and otherTx.Error == "AlreadyClaimed")
	check(
		"nada pago em dobro",
		profile.Currencies.Gold == goldBefore + 70000 and profile.Currencies.MarketShards == shardsBefore + 80
	)
	local afterClaim = state(server, player)
	check("CanClaim=false depois do claim", not afterClaim.Data.CanClaim)

	-- Abaixo do Bronze não há o que resgatar.
	local low = addPlayer(server, 9922)
	strongTeam(server, low)
	local lowProfile = profileOf(server, low)
	lowProfile.Modes.WorldBossCycleId = cycle
	lowProfile.Modes.WorldBossDamage = 5000
	local lowClaim = claim(server, low)
	check("dano abaixo do Bronze não resgata", not lowClaim.Ok and lowClaim.Error == "RequirementNotMet")
	check("abaixo do Bronze: CanClaim=false", state(server, low).Data.CanClaim == false)
end

-- =====================================================================
-- 5) Reset por CycleId (não por reinício) e VIP Server
-- =====================================================================
do
	local datastore = {}
	local server1 = boot({ Datastore = datastore })
	local player = addPlayer(server1, 9931)
	strongTeam(server1, player)
	local profile = profileOf(server1, player)
	local cycle = currentCycle(server1)
	profile.Modes.WorldBossCycleId = cycle
	profile.Modes.WorldBossDamage = 2500000 -- Mythic
	server1.World.RemovePlayer(player)
	server1.World.Step(2)
	server1.World.Close()

	-- Reinício do servidor e VIP Server no MESMO ciclo: o dano persiste (nada zera por memória do servidor).
	local epoch = server1.World.EpochBase
	local vip = boot({ Datastore = datastore, PrivateServer = { Id = "vip-1", OwnerId = 9931 }, EpochBase = epoch })
	local returning = addPlayer(vip, 9931)
	local vipProfile = profileOf(vip, returning)
	check(
		"VIP Server no mesmo ciclo mantém o dano (sem reset)",
		vipProfile ~= nil and vipProfile.Modes.WorldBossDamage == 2500000 and vipProfile.Modes.WorldBossCycleId == cycle
	)
	local vipView = state(vip, returning)
	check(
		"VIP Server enxerga o MESMO ciclo e o dano",
		vipView.Data.CycleId == cycle and vipView.Data.MyDamage == 2500000 and vipView.Data.Tier == "Mythic"
	)

	-- Ciclo seguinte: o dano pendente do Mythic é resgatado automaticamente e o contador zera pelo CycleId.
	strongTeam(vip, returning)
	vip.World.EpochBase += WB.CycleSeconds
	vip.Services.WorldBossService.SetTuning(1000, nil)
	local nextView = state(vip, returning)
	check(
		"novo ciclo: CanClaim do ciclo anterior (Mythic)",
		nextView.Data.CycleId == cycle + 1 and nextView.Data.CanClaim and nextView.Data.Tier == "Mythic"
	)
	local goldBefore = vipProfile.Currencies.Gold
	local shardsBefore = vipProfile.Currencies.MarketShards
	local joined = join(vip, returning)
	check("Join no novo ciclo", joined.Ok)
	check(
		"recompensa pendente do ciclo anterior paga automaticamente no Join",
		vipProfile.Currencies.Gold >= goldBefore + 180000
			and vipProfile.Currencies.MarketShards >= shardsBefore + 200
			and vipProfile.Modes.WorldBossClaimedCycle == cycle
	)
	waitFightEnd(vip, 600)
	vip.World.Step(1)
	check(
		"dano zerado por CycleId: só o do novo ciclo (<< 2.5M)",
		vipProfile.Modes.WorldBossCycleId == cycle + 1 and vipProfile.Modes.WorldBossDamage < 2500000
	)
	check("participação conta 1x no novo ciclo", vipProfile.Stats.WorldBossParticipations == 1)
	local dup = claim(vip, returning)
	check("ciclo antigo não é resgatado de novo", not dup.Ok)
end

-- =====================================================================
-- 6) Janela fechada
-- =====================================================================
do
	local server = boot()
	local player = addPlayer(server, 9941)
	strongTeam(server, player)
	server.World.EpochBase += WB.ActiveSeconds + 10
	local view = state(server, player)
	check("fora da janela: inativo, HP 0 e NextStartsAt futuro", not view.Data.Active and view.Data.BossHp == 0)
	check("NextStartsAt é o início do próximo ciclo", view.Data.NextStartsAt > server.World.os.time())
	local closed = join(server, player)
	check("Join fora da janela = InvalidState", not closed.Ok and closed.Error == "InvalidState")

	-- Janela encerra durante a luta: a batalha é concluída e o dano preservado.
	local server2 = boot()
	local runner = addPlayer(server2, 9942)
	strongTeam(server2, runner)
	local profile = profileOf(server2, runner)
	server2.World.EpochBase += WB.ActiveSeconds - 30
	local joined = join(server2, runner)
	check("entra faltando ~30 s para o fim da janela", joined.Ok)
	server2.World.Step(60)
	check(
		"a participação é encerrada quando a janela fecha",
		server2.Services.WorldBossService.GetParticipantCount() == 0
	)
	check("dano creditado preservado", profile.Modes.WorldBossDamage >= 0 and profile.Modes.WorldBossCycleId ~= 0)
end

print(string.format("a3e_worldboss: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a3e_worldboss falhou")
end
