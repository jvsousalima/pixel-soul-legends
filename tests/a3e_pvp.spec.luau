--!strict
--[[
	Testes dos Duelos PvP 4v4 (Agente 3, Wave 2B) — rodar com: lune run tests/a3e_pvp.spec.luau

	Cobre: funções puras (cooldown, dia, snapshot, escala), overview, combate 4v4 no CombatEngine REAL contra o
	snapshot de outro jogador e contra o simulado, recompensa (Gold/MarketShards), cooldown por oponente, limite
	diário, desistência, não desafiar a si mesmo, oponente inexistente e oponente real intacto.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")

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
	return string.format("tx-pvp-%06d", txCounter)
end

local function boot(): Server
	local server = Loader.boot()
	for _, name in { "Systems/ProgressionService", "Systems/BadgeAwardService", "Systems/PvPService" } do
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

local function unlock(server: Server, player: any)
	local profile = profileOf(server, player)
	profile.Account.Level = 60
	profile.Account.HighestChapterCleared = 10
end

local function strongTeam(server: Server, player: any, level: number)
	unlock(server, player)
	local profile = profileOf(server, player)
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

local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.6)
	return server.World.Invoke(player, name, payload)
end

-- ChallengePvP tem Token Bucket lento (0,2 token/s).
local function challenge(server: Server, player: any, opponentId: number, txId: string?): any
	server.World.Step(6)
	return invoke(server, player, "ChallengePvP", { OpponentUserId = opponentId, TxId = txId or tx() })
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

local function results(server: Server, player: any): { any }
	return server.World.SentTo(player, "PvPResult")
end

local function fight(server: Server, player: any, opponentId: number): (any, any?)
	local before = #results(server, player)
	local started = challenge(server, player, opponentId)
	if not started.Ok then
		return started, nil
	end
	runUntil(server, function()
		return #results(server, player) > before
	end, 400)
	server.World.Step(1)
	local list = results(server, player)
	return started, list[#list]
end

-- =====================================================================
-- 1) Funções puras
-- =====================================================================
do
	local server = boot()
	local pvp = server.Services.PvPService
	check("DayKey = floor(t / 86400)", pvp.DayKey(172800) == 2 and pvp.DayKey(172799) == 1)
	local last = { ["7"] = 1000 }
	check("cooldown ativo dentro da janela", pvp.OnCooldown(last, "7", 1000 + PVP.OpponentCooldownSeconds - 1))
	check("cooldown liberado no limite", not pvp.OnCooldown(last, "7", 1000 + PVP.OpponentCooldownSeconds))
	check("sem registro = sem cooldown", not pvp.OnCooldown(last, "8", 1001))
	check(
		"RewardedLeft: dia novo zera, mesmo dia desconta",
		pvp.RewardedLeft({ PvPDayKey = 0, PvPRewardedToday = 99 }, 86400 * 5) == PVP.DailyRewardedWins
			and pvp.RewardedLeft({ PvPDayKey = 5, PvPRewardedToday = 4 }, 86400 * 5 + 10) == PVP.DailyRewardedWins - 4
			and pvp.RewardedLeft({ PvPDayKey = 5, PvPRewardedToday = 99 }, 86400 * 5) == 0
	)
	local function setup(slot: number, kind: string, hp: number): any
		return {
			Slot = slot,
			Kind = kind,
			Stats = { Attack = 100, Defense = 50, MaxHp = hp, Speed = 90, CritChance = 0.1, CritDamage = 0.5 },
		}
	end
	local snapshot =
		pvp.HeroSnapshot({ setup(3, "Hero", 300), setup(1, "Hero", 100), setup(5, "Pet", 50), setup(2, "Hero", 200) })
	check(
		"HeroSnapshot: só heróis, ordenados por slot, sem Pet",
		#snapshot == 3 and snapshot[1].Slot == 1 and snapshot[3].Slot == 3
	)
	local five = {}
	for slot = 1, 6 do
		table.insert(five, setup(slot, "Hero", 100))
	end
	check("HeroSnapshot limita a TeamSize", #pvp.HeroSnapshot(five) == PVP.TeamSize)
	local original = setup(1, "Hero", 1000)
	local scaled = pvp.ScaleTeam({ original }, 0.5)
	check(
		"ScaleTeam reduz Attack/Defense/MaxHp sem mutar o original",
		scaled[1].Stats.MaxHp == 500 and scaled[1].Stats.Attack == 50 and original.Stats.MaxHp == 1000
	)
end

-- =====================================================================
-- 2) Overview, requisitos e entradas inválidas
-- =====================================================================
do
	local server = boot()
	local alice = addPlayer(server, 9701)
	local bob = addPlayer(server, 9702)
	local aliceProfile = profileOf(server, alice)

	local locked = challenge(server, alice, 0)
	check("bloqueado abaixo do nível/capítulo", not locked.Ok and locked.Error == "RequirementNotMet")

	strongTeam(server, alice, 40)
	unlock(server, bob)
	local overview = invoke(server, alice, "GetPvPOverview", {})
	check("overview Ok", overview.Ok)
	local opponents = overview.Data.Opponents
	check(
		"lista Bob (real) e o simulado por último",
		#opponents == 2 and opponents[1].UserId == 9702 and opponents[2].UserId == 0
	)
	check("simulado marcado e com poder derivado do meu", opponents[2].Simulated and opponents[2].TeamPower > 0)
	check("real não é simulado nem está em cooldown", not opponents[1].Simulated and not opponents[1].OnCooldown)
	check(
		"limites diários no overview",
		overview.Data.DailyRewardedLimit == PVP.DailyRewardedWins and overview.Data.WinsToday == 0
	)
	check("não lista a si mesmo", opponents[1].UserId ~= 9701 and opponents[2].UserId ~= 9701)

	local riskBefore = server.Services.AntiAbuseService.GetRiskScore(alice)
	local self = challenge(server, alice, 9701)
	check("desafiar a si mesmo = InvalidState", not self.Ok and self.Error == "InvalidState")
	local ghost = challenge(server, alice, 424242)
	check("oponente inexistente = NotFound", not ghost.Ok and ghost.Error == "NotFound")
	check("tentativas inválidas elevam o risco", server.Services.AntiAbuseService.GetRiskScore(alice) > riskBefore)
	check("nenhuma batalha criada por entradas inválidas", server.Services.CombatEngine.GetBattleId(alice) == nil)
	check("sem recompensa por tentativas inválidas", aliceProfile.Stats.PvPWins == 0)
end

-- =====================================================================
-- 3) Duelo real: snapshot do outro jogador, recompensa, cooldown, intocado
-- =====================================================================
do
	local server = boot()
	local alice = addPlayer(server, 9711)
	local bob = addPlayer(server, 9712)
	strongTeam(server, alice, 60)
	unlock(server, bob) -- Bob mantém só o time inicial: Alice deve vencer
	local aliceProfile = profileOf(server, alice)
	local bobProfile = profileOf(server, bob)
	local bobGold = bobProfile.Currencies.Gold
	local bobShards = bobProfile.Currencies.MarketShards
	local goldBefore = aliceProfile.Currencies.Gold
	local shardsBefore = aliceProfile.Currencies.MarketShards

	local started, result = fight(server, alice, 9712)
	check(
		"duelo inicia com BattleStartPacket 4v4",
		started.Ok and #started.Data.Enemies >= 1 and #started.Data.Enemies <= 4
	)
	check("inimigos são heróis do snapshot (não chefe)", started.Ok and started.Data.Enemies[1].IsBoss ~= true)
	check("PvPResult recebido", result ~= nil)
	check("Alice venceu o time inicial do Bob", result ~= nil and result.Victory == true)
	check("nome do oponente no resultado", result ~= nil and result.OpponentName == bob.Name)
	check(
		"recompensa real: Gold + MarketShards",
		result ~= nil
			and result.Rewarded
			and aliceProfile.Currencies.Gold >= goldBefore + PVP.WinGold
			and aliceProfile.Currencies.MarketShards == shardsBefore + PVP.WinMarketShards
	)
	check("Stats.PvPWins e TotalWins", aliceProfile.Stats.PvPWins == 1 and result ~= nil and result.TotalWins == 1)
	check(
		"contador diário e cooldown gravados no perfil",
		aliceProfile.Modes.PvPRewardedToday == 1 and aliceProfile.Modes.PvPLastOpponent["9712"] ~= nil
	)
	check(
		"oponente real NÃO foi afetado",
		bobProfile.Currencies.Gold == bobGold
			and bobProfile.Currencies.MarketShards == bobShards
			and bobProfile.Stats.PvPWins == 0
			and server.Services.CombatEngine.GetBattleId(bob) == nil
	)
	check("combate finalizado (sem batalha presa)", server.Services.CombatEngine.GetBattleId(alice) == nil)

	-- Mesmo oponente dentro do cooldown: vence, conta a vitória, mas NÃO paga.
	local goldMid = aliceProfile.Currencies.Gold
	local shardsMid = aliceProfile.Currencies.MarketShards
	local _, second = fight(server, alice, 9712)
	check("2º duelo contra o mesmo oponente vence", second ~= nil and second.Victory == true)
	check("cooldown: sem recompensa", second ~= nil and not second.Rewarded and second.Reward == nil)
	check(
		"cooldown: moedas intactas",
		aliceProfile.Currencies.Gold == goldMid and aliceProfile.Currencies.MarketShards == shardsMid
	)
	check(
		"vitória em cooldown NÃO conta em Stats.PvPWins (só vitória recompensada)",
		aliceProfile.Stats.PvPWins == 1
	)
	check("contador diário não subiu", aliceProfile.Modes.PvPRewardedToday == 1)

	local overview = invoke(server, alice, "GetPvPOverview", {})
	local bobEntry = overview.Data.Opponents[1]
	check("overview marca OnCooldown do Bob", bobEntry.UserId == 9712 and bobEntry.OnCooldown)
	check("overview mostra WinsToday = 1", overview.Data.WinsToday == 1 and overview.Data.TotalWins == 1)

	-- Passado o cooldown, paga de novo.
	server.World.Step(PVP.OpponentCooldownSeconds + 5)
	local _, third = fight(server, alice, 9712)
	check("após o cooldown volta a pagar", third ~= nil and third.Victory and third.Rewarded)
end

-- =====================================================================
-- 4) Simulado, limite diário, derrota e desistência
-- =====================================================================
do
	local server = boot()
	local alice = addPlayer(server, 9721)
	strongTeam(server, alice, 60)
	local profile = profileOf(server, alice)
	local shardsBefore = profile.Currencies.MarketShards
	local goldBefore = profile.Currencies.Gold

	local started, result = fight(server, alice, 0)
	check("duelo contra o simulado resolve no engine", started.Ok and result ~= nil)
	check("nome do simulado", result ~= nil and #result.OpponentName > 0)
	if result ~= nil and result.Victory then
		check(
			"simulado paga só ouro (sem MarketShards)",
			result.Rewarded
				and profile.Currencies.MarketShards == shardsBefore
				and profile.Currencies.Gold >= goldBefore + PVP.WinGold
		)
		local _, again = fight(server, alice, 0)
		check("simulado também respeita o cooldown", again ~= nil and not again.Rewarded)
	else
		check("derrota paga só o consolo", result ~= nil and profile.Currencies.Gold >= goldBefore)
	end

	-- Limite diário esgotado: vence sem recompensa.
	local server2 = boot()
	local carol = addPlayer(server2, 9731)
	local dave = addPlayer(server2, 9732)
	strongTeam(server2, carol, 60)
	unlock(server2, dave)
	local carolProfile = profileOf(server2, carol)
	carolProfile.Modes.PvPDayKey = server2.Services.PvPService.DayKey(server2.World.os.time())
	carolProfile.Modes.PvPRewardedToday = PVP.DailyRewardedWins
	local goldBefore2 = carolProfile.Currencies.Gold
	local _, capped = fight(server2, carol, 9732)
	check("limite diário: vence sem recompensa", capped ~= nil and capped.Victory and not capped.Rewarded)
	check("limite diário: moedas intactas", carolProfile.Currencies.Gold == goldBefore2)
	check("limite diário: contador não passa do teto", carolProfile.Modes.PvPRewardedToday == PVP.DailyRewardedWins)
	-- Virada do dia reabre o limite.
	server2.World.Step(86400)
	carolProfile.Modes.PvPLastOpponent = {}
	local _, nextDay = fight(server2, carol, 9732)
	check(
		"novo dia: limite reaberto e paga",
		nextDay ~= nil and nextDay.Victory and nextDay.Rewarded and carolProfile.Modes.PvPRewardedToday == 1
	)

	-- Desistência: sem recompensa, sem batalha presa, 2º desafio durante a luta = Busy.
	local server3 = boot()
	local eve = addPlayer(server3, 9741)
	strongTeam(server3, eve, 60)
	local eveProfile = profileOf(server3, eve)
	local first = challenge(server3, eve, 0)
	check("duelo inicia", first.Ok)
	local busy = server3.World.Invoke(eve, "ChallengePvP", { OpponentUserId = 0, TxId = tx() })
	check("2º desafio durante a luta = Busy", not busy.Ok and busy.Error == "Busy")
	local goldBefore3 = eveProfile.Currencies.Gold
	local retreat = server3.World.Invoke(eve, "RetreatBattle", { BattleId = first.Data.BattleId })
	check("Retreat Ok", retreat.Ok)
	server3.World.Step(3)
	local list = results(server3, eve)
	check("desistência: PvPResult sem recompensa", #list == 1 and not list[1].Victory and not list[1].Rewarded)
	check(
		"desistência: sem ouro e sem vitória",
		eveProfile.Currencies.Gold == goldBefore3 and eveProfile.Stats.PvPWins == 0
	)
	check("desistência libera o jogador", server3.Services.CombatEngine.GetBattleId(eve) == nil)
end

print(string.format("a3e_pvp: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a3e_pvp falhou")
end
