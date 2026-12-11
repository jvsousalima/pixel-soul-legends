--!strict
--[[
	Testes do Modo Infinito (Agente 3, Wave 2B) — rodar com: lune run tests/a3e_infinite.spec.luau

	Cobre: escalonamento puro (monotônico, chefe a cada BossEvery, checkpoint), ouro/shards com anti-farm de repetição,
	retomada do checkpoint, recorde/checkpoint persistidos em Profile.Modes e Stats, Retreat pagando o acumulado,
	TxId duplicado, derrota encerrando e pagando, badge InfiniteWave50 e bloqueio por nível.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local InfiniteCatalog = require("../src/shared/Constants/InfiniteCatalog")

local INF = GameConstants.Infinite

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
	return string.format("tx-inf-%06d", txCounter)
end

local function boot(): Server
	local server = Loader.boot()
	for _, name in { "Systems/ProgressionService", "Systems/BadgeAwardService" } do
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

-- Conta nível 60, capítulo 10 concluído e 4 heróis nv `level`.
local function strongTeam(server: Server, player: any, level: number?)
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
		profile.Inventory.Heroes[uid].Level = level or 30
		profile.Team.HeroUids[index] = uid
	end
end

local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.6)
	return server.World.Invoke(player, name, payload)
end

local function startInfinite(server: Server, player: any, fromCheckpoint: boolean, txId: string?): any
	-- StartInfinite tem Token Bucket (3 / 0,5 s): o teste espera entre as chamadas.
	server.World.Step(2)
	return invoke(server, player, "StartInfinite", { FromCheckpoint = fromCheckpoint, TxId = txId or tx() })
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

local function battleEnded(server: Server, player: any): boolean
	for _, packet in server.World.SentTo(player, "CombatTick") do
		for _, event in packet.Events do
			if event.Kind == "BattleEnd" then
				return true
			end
		end
	end
	return false
end

local function maxWaveSeen(server: Server, player: any): number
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
-- 1) Escalonamento e catálogo puro
-- =====================================================================
do
	check("Scale(0) = 1", math.abs(InfiniteCatalog.Scale(0) - 1) < 1e-9)
	local monotonic = true
	for wave = 1, 300 do
		if InfiniteCatalog.Scale(wave) <= InfiniteCatalog.Scale(wave - 1) then
			monotonic = false
		end
	end
	check("Scale é estritamente crescente (onda 0..300)", monotonic)
	check(
		"Scale segue (1 + ScalePerWave*W)^ScaleExponent",
		math.abs(InfiniteCatalog.Scale(50) - (1 + INF.ScalePerWave * 50) ^ INF.ScaleExponent) < 1e-9
	)
	check("Scale não tem teto (onda 1000 > onda 100)", InfiniteCatalog.Scale(1000) > InfiniteCatalog.Scale(100))

	check("chefe a cada BossEvery", InfiniteCatalog.IsBossWave(10) and InfiniteCatalog.IsBossWave(20))
	check("onda comum não é chefe", not InfiniteCatalog.IsBossWave(9) and not InfiniteCatalog.IsBossWave(11))
	check(
		"onda 0 não é chefe nem checkpoint",
		not InfiniteCatalog.IsBossWave(0) and not InfiniteCatalog.IsCheckpoint(0)
	)
	check(
		"checkpoint a cada CheckpointEvery",
		InfiniteCatalog.IsCheckpoint(10) and not InfiniteCatalog.IsCheckpoint(15)
	)
	check(
		"CheckpointFor arredonda para baixo",
		InfiniteCatalog.CheckpointFor(9) == 0
			and InfiniteCatalog.CheckpointFor(10) == 10
			and InfiniteCatalog.CheckpointFor(37) == 30
	)
	check(
		"StartWave: do zero ou do checkpoint + 1",
		InfiniteCatalog.StartWave(false, 30) == 1
			and InfiniteCatalog.StartWave(true, 30) == 31
			and InfiniteCatalog.StartWave(true, 0) == 1
	)

	local bossWave = InfiniteCatalog.BuildWave(10)
	local normalWave = InfiniteCatalog.BuildWave(9)
	check("onda de chefe tem exatamente 1 chefe", #bossWave >= 2 and bossWave[1].IsBoss and not bossWave[2].IsBoss)
	check("onda comum não tem chefe", not normalWave[1].IsBoss and not normalWave[#normalWave].IsBoss)
	local maxCount = 0
	for wave = 1, 200 do
		maxCount = math.max(maxCount, #InfiniteCatalog.BuildWave(wave))
	end
	check("no máximo MaxEnemiesPerWave inimigos", maxCount == GameConstants.Combat.MaxEnemiesPerWave)
	check("onda 1 tem 2 inimigos", #InfiniteCatalog.BuildWave(1) == 2)

	-- HP/ATK crescem com a onda para o MESMO tipo de inimigo (ondas 3 e 13 têm a mesma composição de papéis).
	local early = InfiniteCatalog.BuildWave(1)[1]
	local late = InfiniteCatalog.BuildWave(21)[1]
	check("HP dos inimigos cresce com a onda", late.Stats.MaxHp > early.Stats.MaxHp * 2)
	check("ATK dos inimigos cresce com a onda", late.Stats.Attack > early.Stats.Attack * 2)
	check(
		"chefes giram entre os chefes da campanha",
		InfiniteCatalog.BossIdFor(10) ~= InfiniteCatalog.BossIdFor(20)
			and InfiniteCatalog.BossIdFor(10) == InfiniteCatalog.BossIdFor(10 + 10 * 10)
	)

	-- Ouro: cresce, chefe paga em dobro, repetição paga só ReplayGoldFactor.
	check("ouro cresce com a onda", InfiniteCatalog.GoldForWave(30) > InfiniteCatalog.GoldForWave(5))
	check(
		"ouro da onda de chefe é o dobro da fórmula",
		InfiniteCatalog.GoldForWave(10) == math.floor(INF.GoldPerWaveBase * INF.GoldPerWaveGrowth ^ 9 * 2)
	)
	local full = InfiniteCatalog.GoldForRange(0, 20, 0)
	local replay = InfiniteCatalog.GoldForRange(0, 20, 20)
	check("repetição abaixo do recorde paga menos", replay < full and replay > 0)
	check("repetição paga ~ReplayGoldFactor", math.abs(replay / full - InfiniteCatalog.ReplayGoldFactor) < 0.02)
	check("faixa vazia paga 0", InfiniteCatalog.GoldForRange(10, 10, 0) == 0)
	check(
		"checkpoints novos só acima do recorde",
		#InfiniteCatalog.NewCheckpoints(0, 30, 0) == 3
			and #InfiniteCatalog.NewCheckpoints(0, 30, 20) == 1
			and #InfiniteCatalog.NewCheckpoints(0, 30, 30) == 0
	)
	check(
		"Shards do checkpoint crescem e têm teto",
		InfiniteCatalog.CheckpointShards(10) == INF.ShardsPerCheckpoint
			and InfiniteCatalog.CheckpointShards(30) == INF.ShardsPerCheckpoint * 3
			and InfiniteCatalog.CheckpointShards(1000)
				== INF.ShardsPerCheckpoint * InfiniteCatalog.MaxShardMultiplier
	)
end

-- =====================================================================
-- 2) Requisitos, overview e retomada do checkpoint
-- =====================================================================
do
	local server = boot()
	local player = addPlayer(server, 9801)
	local profile = profileOf(server, player)

	local locked = startInfinite(server, player, false)
	check("bloqueado abaixo do nível/capítulo", not locked.Ok and locked.Error == "RequirementNotMet")

	strongTeam(server, player)
	local overview = invoke(server, player, "GetInfiniteOverview", {})
	check(
		"overview inicial zerada com CheckpointEvery",
		overview.Ok
			and overview.Data.BestWave == 0
			and overview.Data.CheckpointWave == 0
			and overview.Data.CheckpointEvery == INF.CheckpointEvery
	)

	profile.Modes.InfiniteCheckpointWave = 20
	profile.Modes.InfiniteBestWave = 25
	local overview2 = invoke(server, player, "GetInfiniteOverview", {})
	check("overview reflete o perfil", overview2.Data.BestWave == 25 and overview2.Data.CheckpointWave == 20)

	local txId = tx()
	local resumed = startInfinite(server, player, true, txId)
	check("retomada do checkpoint inicia", resumed.Ok and resumed.Data.BattleId ~= nil)
	local expected = InfiniteCatalog.BuildWave(21)
	check(
		"retomada começa na onda checkpoint + 1 (HP do inimigo da onda 21)",
		resumed.Ok and resumed.Data.Enemies[1].MaxHp == math.floor(expected[1].Stats.MaxHp)
	)
	local again = startInfinite(server, player, true, txId)
	check(
		"TxId duplicado devolve a mesma resposta (sem 2ª batalha)",
		again.Ok and resumed.Ok and again.Data.BattleId == resumed.Data.BattleId
	)
	local second = startInfinite(server, player, false)
	check("2ª corrida durante a primeira = Busy", not second.Ok and second.Error == "Busy")

	local goldBefore = profile.Currencies.Gold
	server.World.Step(1)
	local retreat = invoke(server, player, "RetreatBattle", { BattleId = resumed.Data.BattleId })
	check("Retreat responde Ok", retreat.Ok)
	server.World.Step(2)
	check("Retreat sem onda concluída não paga nada", profile.Currencies.Gold == goldBefore)
	check(
		"checkpoint e recorde preservados",
		profile.Modes.InfiniteCheckpointWave == 20 and profile.Modes.InfiniteBestWave == 25
	)

	local fromScratch = startInfinite(server, player, false)
	local wave1 = InfiniteCatalog.BuildWave(1)
	check(
		"sem FromCheckpoint começa na onda 1",
		fromScratch.Ok and fromScratch.Data.Enemies[1].MaxHp == math.floor(wave1[1].Stats.MaxHp)
	)
	invoke(server, player, "RetreatBattle", { BattleId = fromScratch.Data.BattleId })
	server.World.Step(2)

	profile.Modes.InfiniteCheckpointWave = 0
	local noCheckpoint = startInfinite(server, player, true)
	check(
		"FromCheckpoint sem checkpoint começa na onda 1",
		noCheckpoint.Ok and noCheckpoint.Data.Enemies[1].MaxHp == math.floor(wave1[1].Stats.MaxHp)
	)
	invoke(server, player, "RetreatBattle", { BattleId = noCheckpoint.Data.BattleId })
	server.World.Step(2)
end

-- =====================================================================
-- 3) Corrida real: ondas, checkpoint, recorde, derrota paga o acumulado
-- =====================================================================
do
	local server = boot()
	local player = addPlayer(server, 9811)
	strongTeam(server, player, 60)
	local profile = profileOf(server, player)
	local goldBefore = profile.Currencies.Gold
	local shardsBefore = profile.Currencies.MarketShards

	local started = startInfinite(server, player, false)
	check("corrida inicia", started.Ok)
	local ended = runUntil(server, function()
		return battleEnded(server, player)
	end, 3000)
	check("corrida termina (derrota)", ended)
	server.World.Step(3)

	local best = profile.Modes.InfiniteBestWave
	print(
		"  [info] onda máxima da corrida: "
			.. tostring(best)
			.. " (WaveStart visto: "
			.. maxWaveSeen(server, player)
			.. ")"
	)
	check("alcançou ao menos uma onda", best >= 1)
	check("recorde espelhado em Stats", profile.Stats.InfiniteBestWave == best)
	check(
		"checkpoint = maior múltiplo de CheckpointEvery <= recorde",
		profile.Modes.InfiniteCheckpointWave == InfiniteCatalog.CheckpointFor(best)
	)
	local expectedGold = InfiniteCatalog.GoldForRange(0, best, 0)
	check("ouro pago = soma das ondas concluídas", profile.Currencies.Gold - goldBefore >= expectedGold)
	local checkpoints = InfiniteCatalog.NewCheckpoints(0, best, 0)
	local expectedShards = 0
	for _, checkpoint in checkpoints do
		expectedShards += InfiniteCatalog.CheckpointShards(checkpoint)
	end
	check("Shards pagos por checkpoint alcançado", profile.Currencies.MarketShards - shardsBefore == expectedShards)

	-- Nova corrida do zero: ondas repetidas pagam só o replay e não repagam Shards.
	local goldMid = profile.Currencies.Gold
	local shardsMid = profile.Currencies.MarketShards
	local bestMid = best
	server.World.Step(5)
	local second = startInfinite(server, player, false)
	check("2ª corrida inicia depois do fim da 1ª", second.Ok)
	runUntil(server, function()
		return profile.Currencies.Gold > goldMid
	end, 600)
	invoke(server, player, "RetreatBattle", { BattleId = second.Data.BattleId })
	server.World.Step(3)
	local paidSecond = profile.Currencies.Gold - goldMid
	local replayFloor = InfiniteCatalog.GoldForRange(0, 10, bestMid)
	check(
		"checkpoint da repetição pagou só o ouro reduzido (35%)",
		paidSecond >= replayFloor and paidSecond < InfiniteCatalog.GoldForRange(0, 10, 0) * 0.6
	)
	check("repetição não repaga Shards nem sobe o recorde", profile.Currencies.MarketShards == shardsMid)
	check("recorde intacto após repetição", profile.Modes.InfiniteBestWave == bestMid)
end

-- =====================================================================
-- 4) Badge InfiniteWave50 (regra existente sobre Stats.InfiniteBestWave)
-- =====================================================================
do
	local server = boot()
	-- A onda 50 real exige equipamento de endgame: aqui a cópia do catálogo DESTE servidor fica mais branda para
	-- provar o fluxo recorde -> Stats -> badge sem depender de balanceamento.
	local serverCatalog = server.Require("../shared/Constants/InfiniteCatalog")
	serverCatalog.BaseEnemyLevel = 1
	serverCatalog.BossHpFactor = 1
	local player = addPlayer(server, 9821)
	strongTeam(server, player, 80)
	local profile = profileOf(server, player)
	profile.Modes.InfiniteCheckpointWave = 40
	profile.Modes.InfiniteBestWave = 40
	profile.Stats.InfiniteBestWave = 40
	local started = startInfinite(server, player, true)
	check("corrida do checkpoint 40 inicia", started.Ok)
	runUntil(server, function()
		return battleEnded(server, player) or profile.Stats.InfiniteBestWave >= 50
	end, 4000)
	if started.Ok then
		invoke(server, player, "RetreatBattle", { BattleId = started.Data.BattleId })
	end
	server.World.Step(5)
	print("  [info] recorde após corrida do checkpoint 40: " .. tostring(profile.Stats.InfiniteBestWave))
	check("recorde passou de 49 (onda 50 alcançada)", profile.Stats.InfiniteBestWave >= 50)
	check("badge InfiniteWave50 concedida", profile.Badges.Awarded["InfiniteWave50"] ~= nil)
end

print(string.format("a3e_infinite: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a3e_infinite falhou")
end
