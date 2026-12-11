--!strict
--[[
	Testes de Raid Co-op (Agente 3, Wave 2A) — rodar com: lune run tests/a3d_raid.spec.luau

	Sobe os serviços REAIS (tests/support/world_loader + ProgressionService + RaidService + CombatEngine) num mundo
	Roblox falso com relógio virtual. Cobre: catálogo puro, solo, 2 a 4 jogadores com HP compartilhado, Fase 2
	exatamente uma vez, anti-leech, entradas diárias persistidas (reinício de VIP Server), cooldown, desbloqueio
	encadeado, TxId duplicado, permissões do líder, sala única/cheia, visibilidade Friends e mecânica de cada raid.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local RaidCatalog = require("../src/shared/Constants/RaidCatalog")
local GearCatalog = require("../src/shared/Constants/GearCatalog")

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
	return string.format("tx-raid-%06d", txCounter)
end

local BOSS_SLOT = GameConstants.Team.FirstEnemySlot

-- =====================================================================
-- Utilidades
-- =====================================================================

local function boot(options: any?): Server
	local server = Loader.boot(options)
	for _, name in { "Systems/ProgressionService", "Systems/BadgeAwardService", "Systems/RaidService" } do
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

-- Time forte (2 Legendary DPS com Interrupt + Tank + Support, nv 30) e conta nível 60.
local function strongTeam(server: Server, player: any)
	local profile = profileOf(server, player)
	profile.Account.Level = 60
	local uids: { string } = {}
	server.Services.PlayerLockService.RunLocked(player, function()
		for _, id in { "solar_smith", "abyssal_distiller", "thorn_automaton", "tide_alchemist" } do
			table.insert(uids, server.Services.EconomyService.CreateUnit(player, "Hero", id, { Source = "Gacha" }))
		end
		return { Ok = true, Data = true }
	end)
	for index, uid in uids do
		profile.Inventory.Heroes[uid].Level = 30
		profile.Team.HeroUids[index] = uid
	end
	return uids
end

local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.6)
	return server.World.Invoke(player, name, payload)
end

local function create(server: Server, player: any, raidId: string?, difficulty: string?, visibility: string?): any
	return invoke(server, player, "CreateRaidRoom", {
		RaidId = raidId or "ember_sanctum",
		Difficulty = difficulty or "Normal",
		Visibility = visibility or "Public",
	})
end

local function ready(server: Server, player: any, value: boolean?): any
	return invoke(server, player, "SetRaidReady", { Ready = value ~= false })
end

-- StartRaid tem Token Bucket lento (1 token a cada 5 s): o teste espera entre as chamadas.
local function start(server: Server, player: any, txId: string?): any
	server.World.Step(6)
	return invoke(server, player, "StartRaid", { TxId = txId or tx() })
end

-- Avança o relógio até a condição valer (passos de 0,5 s). Retorna se valeu.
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

local function lastSummary(server: Server, player: any): any
	local list = server.World.SentTo(player, "RaidSummary")
	return list[#list]
end

local function eventsOf(server: Server, player: any, kind: string): { any }
	local found: { any } = {}
	for _, packet in server.World.SentTo(player, "CombatTick") do
		for _, event in packet.Events do
			if event.Kind == kind then
				table.insert(found, event)
			end
		end
	end
	return found
end

local function riskOf(server: Server, player: any): number
	return server.Services.AntiAbuseService.GetRiskScore(player)
end

-- Gerador determinístico para RollLoot.
local function newRng(seed: number): any
	local state = seed
	local function nextNumber(): number
		state = (state * 48271) % 2147483647
		return state / 2147483647
	end
	return {
		NextNumber = function()
			return nextNumber()
		end,
		NextInteger = function(_: any, a: number, b: number)
			return a + math.floor(nextNumber() * (b - a + 1))
		end,
	}
end

-- =====================================================================
-- 1) Catálogo puro
-- =====================================================================
do
	check("3 raids com ids do contrato", #RaidCatalog.Order == 3 and RaidCatalog.ById["tide_abyss"] ~= nil)
	local hp1 = RaidCatalog.BossMaxHp("Normal", 1)
	local hp4 = RaidCatalog.BossMaxHp("Normal", 4)
	check("HP Normal solo = base", hp1 == GameConstants.Raid.BossHpBase.Normal)
	check(
		"HP escala por membro (+85% cada)",
		hp4 == math.floor(GameConstants.Raid.BossHpBase.Normal * (1 + GameConstants.Raid.HpPerExtraMember * 3))
	)
	check("HP cresce com a dificuldade", RaidCatalog.BossMaxHp("Abyss", 1) > RaidCatalog.BossMaxHp("Nightmare", 1))
	check("HP limita membros a 4", RaidCatalog.BossMaxHp("Normal", 9) == hp4)

	local boss = RaidCatalog.BuildBossSetup("tide_abyss", "Hard", 2, nil)
	check(
		"chefe: IsBoss, Telegraph e ATK por dificuldade",
		boss.IsBoss and boss.Telegraph ~= nil and boss.Stats.Attack == 27 * GameConstants.Raid.BossAttackMultiplier.Hard
	)
	local telegraph = boss.Telegraph :: any
	local shield: any = nil
	for _, effect in telegraph.Effects do
		if effect.Effect == "Shield" then
			shield = effect
		end
	end
	check("tide: Telegraph carrega Shield dimensionado ao HP", shield ~= nil and shield.Magnitude > 0)
	check(
		"HP do chefe escalável (hpScale)",
		RaidCatalog.BuildBossSetup("ember_sanctum", "Normal", 1, 0.5).Stats.MaxHp
			== math.floor(GameConstants.Raid.BossHpBase.Normal * 0.5)
	)

	-- Desbloqueio encadeado.
	local modes: any = { RaidBestDifficulty = {}, RaidCooldownUntil = {}, RaidDayKey = 0, RaidEntriesUsed = 0 }
	check("Normal Nv.20 liberado", RaidCatalog.IsUnlocked(modes, 20, "ember_sanctum", "Normal"))
	check("Normal abaixo do nível bloqueado", not RaidCatalog.IsUnlocked(modes, 19, "ember_sanctum", "Normal"))
	check("Hard exige vencer Normal", not RaidCatalog.IsUnlocked(modes, 60, "ember_sanctum", "Hard"))
	modes.RaidBestDifficulty.ember_sanctum = 1
	check("Hard libera depois do Normal (Nv.30)", RaidCatalog.IsUnlocked(modes, 30, "ember_sanctum", "Hard"))
	check("Hard exige o nível mesmo vencendo Normal", not RaidCatalog.IsUnlocked(modes, 29, "ember_sanctum", "Hard"))
	check("encadeamento é por raid", not RaidCatalog.IsUnlocked(modes, 60, "tide_abyss", "Hard"))
	check("Abyss exige Nightmare", not RaidCatalog.IsUnlocked(modes, 60, "ember_sanctum", "Abyss"))

	-- Entradas diárias.
	local now = 1800000000
	check("5 entradas num perfil novo", RaidCatalog.EntriesLeft(modes, now) == 5)
	for _ = 1, 5 do
		check("consome entrada", RaidCatalog.ConsumeEntry(modes, now))
	end
	check("sem entradas após 5", RaidCatalog.EntriesLeft(modes, now) == 0 and not RaidCatalog.ConsumeEntry(modes, now))
	check(
		"não reseta no mesmo dia",
		RaidCatalog.EntriesLeft(modes, now + 3600) == 0 or RaidCatalog.DayKey(now + 3600) ~= modes.RaidDayKey
	)
	check("reseta no dia seguinte", RaidCatalog.EntriesLeft(modes, now + 86400) == 5)

	-- Loot.
	local rng = newRng(12345)
	local normalGearEpic, normalCrestRare = true, true
	for _ = 1, 50 do
		local loot = RaidCatalog.RollLoot("ember_sanctum", "Normal", rng)
		normalGearEpic = normalGearEpic and #loot.GearIds == 1 and GearCatalog.ById[loot.GearIds[1]].Rarity == "Epic"
		for _, crestId in loot.CrestIds do
			normalCrestRare = normalCrestRare
				and require("../src/shared/Constants/CrestCatalog").ById[crestId].Rarity == "Rare"
		end
	end
	check("Normal: Gear Epic garantido e Crests Rare", normalGearEpic and normalCrestRare)
	local mythics, abyssAlwaysMythic, signature = 0, true, 0
	local hardMythic = 0
	for _ = 1, 400 do
		local abyss = RaidCatalog.RollLoot("ember_sanctum", "Abyss", rng)
		local hasMythic = false
		for _, gearId in abyss.GearIds do
			if GearCatalog.ById[gearId].Rarity == "Mythic" then
				hasMythic = true
				mythics += 1
				if gearId == "solar_phoenix_cloak" then
					signature += 1
				end
			end
		end
		abyssAlwaysMythic = abyssAlwaysMythic and hasMythic
		local hard = RaidCatalog.RollLoot("ember_sanctum", "Hard", rng)
		for _, gearId in hard.GearIds do
			if GearCatalog.ById[gearId].Rarity == "Mythic" then
				hardMythic += 1
			end
		end
	end
	check("Abyss: sempre 1 Gear Mythic", abyssAlwaysMythic and mythics == 400)
	check("Abyss ember favorece o Manto da Fênix (peso 4 de 8)", signature > 400 * 0.4 and signature < 400 * 0.6)
	check("Hard: Mythic raro (~5%)", hardMythic > 5 and hardMythic < 45)
	check(
		"LootText legível e por dificuldade",
		#RaidCatalog.LootText("Normal") > 10 and string.find(RaidCatalog.LootText("Abyss"), "Badge") ~= nil
	)
	check("Qualifies: dano 0 nunca", not RaidCatalog.Qualifies(0, 1000))
	check("Qualifies: 4% não / 5% sim", not RaidCatalog.Qualifies(40, 1000) and RaidCatalog.Qualifies(50, 1000))
end

-- =====================================================================
-- 2) Solo: vitória, recompensa, Stats, badge, cooldown e persistência
-- =====================================================================
do
	local server = boot()
	local raid = server.Services.RaidService
	local player = addPlayer(server, 9101)
	strongTeam(server, player)
	local profile = profileOf(server, player)
	local goldBefore = profile.Currencies.Gold
	local shardsBefore = profile.Currencies.MarketShards

	local overview = invoke(server, player, "GetRaidOverview", {})
	check(
		"overview ok: 3 raids, 4 dificuldades",
		overview.Ok and #overview.Data.Raids == 3 and #overview.Data.Raids[1].Difficulties == 4
	)
	check(
		"overview: 5 entradas, só Normal liberada",
		overview.Data.EntriesLeft == 5
			and overview.Data.Raids[1].Difficulties[1].Unlocked
			and not overview.Data.Raids[1].Difficulties[2].Unlocked
	)
	check(
		"overview: LootText e UnlockText preenchidos",
		#overview.Data.Raids[1].Difficulties[2].LootText > 0 and #overview.Data.Raids[1].Difficulties[2].UnlockText > 0
	)

	local hardLocked = create(server, player, "ember_sanctum", "Hard", "Solo")
	check("Hard bloqueada antes de vencer Normal", not hardLocked.Ok and hardLocked.Error == "Locked")

	local room = create(server, player, "ember_sanctum", "Normal", "Solo")
	check("sala Solo criada", room.Ok and room.Data.State == "Lobby" and room.Data.MaxMembers == 1)
	local second = create(server, player, "tide_abyss", "Normal", "Solo")
	check("não cria 2 salas", not second.Ok and second.Error == "InvalidState")

	local started = start(server, player, "tx-solo-000001")
	check(
		"StartRaid solo ok (BattleStartPacket)",
		started.Ok and started.Data.BattleId ~= nil and #started.Data.Enemies == 1
	)
	check("chefe com HP do contrato", started.Data.Enemies[1].MaxHp == GameConstants.Raid.BossHpBase.Normal)
	check(
		"1 entrada consumida",
		profile.Modes.RaidEntriesUsed == 1 and profile.Modes.RaidDayKey == RaidCatalog.DayKey(server.World.os.time())
	)
	check("sala em andamento", raid.GetRoomState(room.Data.RoomId).State == "InProgress")

	local finished = runUntil(server, function()
		return lastSummary(server, player) ~= nil
	end, 240)
	local summary = lastSummary(server, player)
	check("terminou com RaidSummary", finished and summary ~= nil)
	check("vitória", summary ~= nil and summary.Victory == true)
	check(
		"solo: ranking 1 entrada 100% qualificada MVP",
		summary ~= nil
			and #summary.Ranking == 1
			and summary.Ranking[1].Qualified
			and summary.Ranking[1].IsMvp
			and summary.Ranking[1].SharePercent == 100
	)
	check(
		"recompensa entregue",
		summary ~= nil and summary.MyReward ~= nil and (summary.MyReward.MarketShards or 0) >= 15
	)
	check(
		"Gear Epic dropado e no inventário",
		summary ~= nil and #summary.GearDropIds == 1 and GearCatalog.ById[summary.GearDropIds[1]].Rarity == "Epic"
	)
	local gearCount = 0
	for _, gear in profile.Inventory.Gear do
		if gear.Source == "Raid" then
			gearCount += 1
		end
	end
	check("Gear com Source Raid no perfil", gearCount == 1)
	check("MarketShards creditados", profile.Currencies.MarketShards >= shardsBefore + 15)
	check("ouro creditado (MVP +25%)", profile.Currencies.Gold >= goldBefore + math.floor(6000 * 1.25))
	check("Stats.RaidsCleared = 1", profile.Stats.RaidsCleared == 1 and profile.Stats.AbyssRaidsCleared == 0)
	check("RaidBestDifficulty = 1", profile.Modes.RaidBestDifficulty.ember_sanctum == 1)
	local cooldownKey = RaidCatalog.CooldownKey("ember_sanctum", "Normal")
	check("cooldown da raid/dificuldade", (profile.Modes.RaidCooldownUntil[cooldownKey] or 0) > server.World.os.time())
	check(
		"badge Primeira Raid concedida",
		profile.Badges.Awarded.FirstRaid ~= nil and summary ~= nil and summary.BadgeIds[1] == "FirstRaid"
	)
	check(
		"sala removida e jogador livre",
		raid.GetRoomCount() == 0 and server.Services.CombatEngine.GetBattleId(player) == nil
	)
	local ends = eventsOf(server, player, "BattleEnd")
	check(
		"BattleEnd de vitória com recompensa",
		#ends == 1 and ends[1].Victory == true and (ends[1].Reward.MarketShards or 0) >= 15
	)

	-- Cooldown e desbloqueio encadeado.
	local again = create(server, player, "ember_sanctum", "Normal", "Solo")
	check("cooldown bloqueia a mesma raid/dificuldade", not again.Ok and again.Error == "Cooldown")
	local tide = create(server, player, "tide_abyss", "Hard", "Solo")
	check("Hard de OUTRA raid segue bloqueada", not tide.Ok and tide.Error == "Locked")
	local hard = create(server, player, "ember_sanctum", "Hard", "Solo")
	check("Hard de ember liberada após vencer Normal", hard.Ok)
	invoke(server, player, "LeaveRaidRoom", {})
	server.World.Step(3700)
	local normalAgain = create(server, player, "ember_sanctum", "Normal", "Solo")
	check("cooldown vence pelo relógio global", normalAgain.Ok)
	check("sem erro em threads", #server.World.Errors == 0)
end

-- =====================================================================
-- 3) Co-op de 3 jogadores: HP compartilhado, Fase 2 uma vez, MVP e ranking
-- =====================================================================
do
	local server = boot()
	local raid = server.Services.RaidService
	local a = addPlayer(server, 9201)
	local b = addPlayer(server, 9202)
	local c = addPlayer(server, 9203)
	for _, p in { a, b, c } do
		strongTeam(server, p)
	end
	local created = create(server, a, "ember_sanctum", "Normal", "Public")
	check("líder cria sala Public", created.Ok)
	local roomId = created.Data.RoomId

	local overviewB = invoke(server, b, "GetRaidOverview", {})
	check(
		"sala Public aparece no overview de outro jogador",
		overviewB.Ok and #overviewB.Data.Rooms == 1 and overviewB.Data.Rooms[1].RoomId == roomId
	)
	local joinB = invoke(server, b, "JoinRaidRoom", { RoomId = roomId })
	local joinC = invoke(server, c, "JoinRaidRoom", { RoomId = roomId })
	check("2 entram", joinB.Ok and joinC.Ok and #joinC.Data.Members == 3)
	check("RaidRoomUpdate chegou ao líder", #server.World.SentTo(a, "RaidRoomUpdate") >= 3)

	local notReady = start(server, a)
	check("sem Ready dos membros não inicia", not notReady.Ok and notReady.Error == "RequirementNotMet")
	local startByB = start(server, b)
	check("não-líder não inicia", not startByB.Ok and startByB.Error == "RequirementNotMet")
	local riskBefore = riskOf(server, b)
	local kickByB = invoke(server, b, "KickRaidMember", { UserId = 9203 })
	check("não-líder não expulsa (e gera sinal de risco)", not kickByB.Ok and riskOf(server, b) > riskBefore)
	check("Ready dos membros", ready(server, b).Ok and ready(server, c).Ok)
	local roomView = invoke(server, c, "SetRaidReady", { Ready = true })
	check(
		"view mostra todos prontos",
		roomView.Ok
			and roomView.Data.Members[1].IsLeader
			and roomView.Data.Members[2].Ready
			and roomView.Data.Members[3].Ready
	)

	local txId = tx()
	local started = start(server, a, txId)
	check("líder inicia com 3", started.Ok)
	local duplicate = start(server, a, txId)
	check("TxId duplicado devolve a mesma resposta", duplicate.Ok and duplicate.Data.BattleId == started.Data.BattleId)
	local newTx = start(server, a)
	check("novo TxId com a sala em andamento falha", not newTx.Ok and newTx.Error == "InvalidState")
	for _, p in { a, b, c } do
		check("cada membro consumiu exatamente 1 entrada", profileOf(server, p).Modes.RaidEntriesUsed == 1)
		check("cada membro tem 1 batalha (BattleStart enviado)", server.Services.CombatEngine.GetBattleId(p) ~= nil)
	end
	check(
		"BattleStart chegou aos não-líderes",
		#server.World.SentTo(b, "BattleStart") == 1 and #server.World.SentTo(c, "BattleStart") == 1
	)
	local joinLate = invoke(server, addPlayer(server, 9204), "JoinRaidRoom", { RoomId = roomId })
	check("sala em andamento não aceita entrada", not joinLate.Ok)

	local bossMax = RaidCatalog.BossMaxHp("Normal", 3)
	local maxPhase2, lastHp, monotonic = 0, bossMax, true
	local finished = runUntil(server, function()
		local state = raid.GetRoomState(roomId)
		if state ~= nil then
			maxPhase2 = math.max(maxPhase2, state.Phase2Triggers)
			if state.BossHp > lastHp then
				monotonic = false
			end
			lastHp = state.BossHp
		end
		return lastSummary(server, a) ~= nil and lastSummary(server, b) ~= nil and lastSummary(server, c) ~= nil
	end, 240)
	check("os 3 receberam RaidSummary", finished)
	local summary = lastSummary(server, a)
	check("vitória compartilhada", summary ~= nil and summary.Victory)
	check("HP do chefe só diminui", monotonic)
	local total = 0
	local mvps = 0
	for _, entry in summary.Ranking do
		total += entry.Damage
		if entry.IsMvp then
			mvps += 1
		end
	end
	check("soma dos danos = HP máximo do chefe", math.abs(total - bossMax) <= 3)
	check(
		"3 no ranking, ordenado por dano, 1 MVP",
		#summary.Ranking == 3
			and summary.Ranking[1].Damage >= summary.Ranking[2].Damage
			and summary.Ranking[2].Damage >= summary.Ranking[3].Damage
			and mvps == 1
	)
	check(
		"os 3 qualificados recebem recompensa",
		lastSummary(server, a).MyReward ~= nil
			and lastSummary(server, b).MyReward ~= nil
			and lastSummary(server, c).MyReward ~= nil
	)
	check("só o MVP tem o bônus de ouro", summary.Ranking[1].IsMvp and not summary.Ranking[2].IsMvp)
	check("Fase 2 disparou exatamente uma vez", maxPhase2 == 1)
	for _, p in { a, b, c } do
		local boosts = 0
		for _, event in eventsOf(server, p, "StatusApplied") do
			if event.Target == BOSS_SLOT and event.Effect == "AttackUp" then
				boosts += 1
			end
		end
		check("combate local viu 1 evento AttackUp do chefe (Fase 2)", boosts == 1)
		local progress = server.World.SentTo(p, "RaidProgress")
		local phase2Seen, regressed, phase = false, false, 1
		for _, view in progress do
			if view.Phase == 2 then
				phase2Seen = true
			elseif phase2Seen then
				regressed = true
			end
			phase = view.Phase
		end
		check(
			"RaidProgress replicado (Fase 1 -> 2, sem voltar)",
			#progress >= 4 and phase2Seen and not regressed and phase >= 1
		)
		check(
			"Notify de Fase 2 uma vez",
			(function()
				local count = 0
				for _, entry in server.World.Sent do
					if entry.Player == p and entry.Name == "Notify" and entry.Payload.Key == "RaidPhase2" then
						count += 1
					end
				end
				return count == 1
			end)()
		)
		check(
			"jogador livre depois",
			server.Services.CombatEngine.GetBattleId(p) == nil and profileOf(server, p).Stats.RaidsCleared == 1
		)
	end
	check("sala removida", raid.GetRoomCount() == 0 and raid.GetRoomState(roomId) == nil)
	check("sem erro em threads", #server.World.Errors == 0)
end

-- =====================================================================
-- 4) Anti-leech, desconexão no meio e derrota por tempo
-- =====================================================================
do
	local server = boot()
	local raid = server.Services.RaidService
	raid.SetBossHpScale(0.5)
	local a = addPlayer(server, 9301)
	local b = addPlayer(server, 9302)
	local c = addPlayer(server, 9303)
	for _, p in { a, b, c } do
		strongTeam(server, p)
	end
	local created = create(server, a, "ember_sanctum", "Normal", "Public")
	local roomId = created.Data.RoomId
	invoke(server, b, "JoinRaidRoom", { RoomId = roomId })
	invoke(server, c, "JoinRaidRoom", { RoomId = roomId })
	ready(server, b)
	ready(server, c)
	local goldB = profileOf(server, b).Currencies.Gold
	check("inicia", start(server, a).Ok)

	-- B sai imediatamente (dano 0); C desconecta depois de causar dano.
	server.World.Step(2)
	local leave = invoke(server, b, "LeaveRaidRoom", {})
	check("recuar durante a raid é permitido", leave.Ok and server.Services.CombatEngine.GetBattleId(b) == nil)
	local stateAfterLeave = raid.GetRoomState(roomId)
	check("sala continua depois de B sair", stateAfterLeave ~= nil and stateAfterLeave.State == "InProgress")
	runUntil(server, function()
		local state = raid.GetRoomState(roomId)
		return state ~= nil and state.BossMaxHp - state.BossHp > 3000
	end, 120)
	server.World.RemovePlayer(c)
	local stateAfterDisconnect = raid.GetRoomState(roomId)
	check(
		"sala continua depois de C desconectar",
		stateAfterDisconnect ~= nil and stateAfterDisconnect.State == "InProgress"
	)
	runUntil(server, function()
		return lastSummary(server, a) ~= nil
	end, 300)
	local summary = lastSummary(server, a)
	check("A vence mesmo sem B e C", summary ~= nil and summary.Victory)
	local byName: { [number]: any } = {}
	for _, entry in summary.Ranking do
		byName[entry.UserId] = entry
	end
	check("C desconectado mantém o dano já causado", byName[9303] ~= nil and byName[9303].Damage > 0)
	check("B (saiu cedo) aparece sem qualificação", byName[9302] ~= nil and not byName[9302].Qualified)
	check("A é qualificado", byName[9301].Qualified)
	local summaryB = lastSummary(server, b)
	check(
		"B recebe RaidSummary sem recompensa",
		summaryB ~= nil and summaryB.MyReward == nil and #summaryB.GearDropIds == 0
	)
	local profileB = profileOf(server, b)
	check(
		"B não ganhou ouro, Stats nem cooldown",
		profileB.Currencies.Gold == goldB
			and profileB.Stats.RaidsCleared == 0
			and next(profileB.Modes.RaidCooldownUntil) == nil
	)
	check("B perdeu a entrada (consumida no início)", profileB.Modes.RaidEntriesUsed == 1)
	check("A recebeu recompensa", summary.MyReward ~= nil and profileOf(server, a).Stats.RaidsCleared == 1)
	check("sala removida", raid.GetRoomCount() == 0)
	check("sem erro em threads", #server.World.Errors == 0)
end

do
	-- Derrota por tempo: chefe gigante, ninguém recebe nada, entrada consumida, sem cooldown.
	local server = boot()
	local raid = server.Services.RaidService
	raid.SetBossHpScale(500)
	local a = addPlayer(server, 9311)
	local b = addPlayer(server, 9312)
	strongTeam(server, a)
	strongTeam(server, b)
	local created = create(server, a, "tide_abyss", "Normal", "Public")
	invoke(server, b, "JoinRaidRoom", { RoomId = created.Data.RoomId })
	ready(server, b)
	check("inicia", start(server, a).Ok)
	local finished = runUntil(server, function()
		return lastSummary(server, a) ~= nil and lastSummary(server, b) ~= nil
	end, GameConstants.Raid.TimeLimitSeconds + 60)
	local summary = lastSummary(server, a)
	check("derrota por tempo-limite", finished and summary ~= nil and not summary.Victory and summary.MyReward == nil)
	check(
		"sem Gear, Stats nem cooldown na derrota",
		profileOf(server, a).Stats.RaidsCleared == 0 and next(profileOf(server, a).Modes.RaidCooldownUntil) == nil
	)
	check("entrada consumida mesmo assim", profileOf(server, a).Modes.RaidEntriesUsed == 1)
	local ends = eventsOf(server, a, "BattleEnd")
	check("BattleEnd de derrota", #ends == 1 and ends[1].Victory == false)
	check("derrota depois do limite (>= 240 s)", server.World.Now >= GameConstants.Raid.TimeLimitSeconds)
	check("sala removida", raid.GetRoomCount() == 0 and server.Services.CombatEngine.GetActiveCount() == 0)
	check("sem erro em threads", #server.World.Errors == 0)
end

-- =====================================================================
-- 5) Entradas diárias persistidas (reset de VIP Server) e dia novo
-- =====================================================================
do
	local first = boot({ PrivateServer = { Id = "vip-raid-a", OwnerId = 9401 } })
	local owner = addPlayer(first, 9401)
	strongTeam(first, owner)
	for round = 1, GameConstants.Raid.EntriesPerDay do
		local made = create(first, owner, "ember_sanctum", "Normal", "Solo")
		check("cria sala " .. round, made.Ok)
		check("inicia " .. round, start(first, owner).Ok)
		first.World.Step(1)
		check("recua " .. round, invoke(first, owner, "LeaveRaidRoom", {}).Ok)
		first.World.Step(2)
	end
	check("5 entradas usadas", profileOf(first, owner).Modes.RaidEntriesUsed == 5)
	local blocked = create(first, owner, "ember_sanctum", "Normal", "Solo")
	check("sem entradas: criar falha", not blocked.Ok and blocked.Error == "RequirementNotMet")
	local overview = invoke(first, owner, "GetRaidOverview", {})
	check("overview mostra 0 entradas", overview.Ok and overview.Data.EntriesLeft == 0)

	local W1 = first.World
	local now = W1.os.time()
	W1.RemovePlayer(owner)
	W1.Step(2)
	-- "Reinício" do servidor privado 10 min depois: memória nova, mesmo Datastore.
	local second = boot({
		Datastore = W1.Datastore,
		EpochBase = now + 600,
		PrivateServer = { Id = "vip-raid-b", OwnerId = 9401 },
	})
	local owner2 = addPlayer(second, 9401)
	check("entradas continuam consumidas após reinício", profileOf(second, owner2).Modes.RaidEntriesUsed == 5)
	local blocked2 = create(second, owner2, "ember_sanctum", "Normal", "Solo")
	check("reinício do VIP não devolve entradas", not blocked2.Ok and blocked2.Error == "RequirementNotMet")
	local overview2 = invoke(second, owner2, "GetRaidOverview", {})
	check("overview pós-reinício: 0 entradas", overview2.Ok and overview2.Data.EntriesLeft == 0)

	-- Dia seguinte (relógio global): 5 entradas de novo.
	local third = boot({
		Datastore = second.World.Datastore,
		EpochBase = now + 90000,
	})
	second.World.RemovePlayer(owner2)
	second.World.Step(2)
	local owner3 = addPlayer(third, 9401)
	local overview3 = invoke(third, owner3, "GetRaidOverview", {})
	check("dia novo: 5 entradas", overview3.Ok and overview3.Data.EntriesLeft == 5)
	check("sem erro em threads", #first.World.Errors == 0 and #second.World.Errors == 0 and #third.World.Errors == 0)
end

-- =====================================================================
-- 6) Salas: única por jogador, cheia, kick, líder sai, Friends, VIP
-- =====================================================================
do
	local server = boot()
	local raid = server.Services.RaidService
	local players: { any } = {}
	for index = 1, 6 do
		local p = addPlayer(server, 9500 + index)
		strongTeam(server, p)
		table.insert(players, p)
	end
	local leader = players[1]
	local created = create(server, leader, "eclipse_throne", "Normal", "Public")
	local roomId = created.Data.RoomId
	for index = 2, 4 do
		check("entra " .. index, invoke(server, players[index], "JoinRaidRoom", { RoomId = roomId }).Ok)
	end
	local full = invoke(server, players[5], "JoinRaidRoom", { RoomId = roomId })
	check("sala cheia (4/4) recusa", not full.Ok and full.Error == "RequirementNotMet")
	local overviewFull = invoke(server, players[5], "GetRaidOverview", {})
	check("sala cheia some da lista", overviewFull.Ok and #overviewFull.Data.Rooms == 0)
	local dupJoin = invoke(server, players[2], "JoinRaidRoom", { RoomId = roomId })
	check("já está na sala: não entra de novo", not dupJoin.Ok and dupJoin.Error == "InvalidState")
	local otherRoom = create(server, players[3], "tide_abyss", "Normal", "Public")
	check("mesmo jogador não cria 2ª sala", not otherRoom.Ok and otherRoom.Error == "InvalidState")
	local unknown = invoke(server, players[5], "JoinRaidRoom", { RoomId = "room999" })
	check("sala inexistente = NotFound", not unknown.Ok and unknown.Error == "NotFound")

	-- Kick pelo líder: o expulso é avisado, o espaço volta e Ready de todos zera.
	ready(server, players[2])
	local kick = invoke(server, leader, "KickRaidMember", { UserId = players[4].UserId })
	check("líder expulsa", kick.Ok and #kick.Data.Members == 3)
	local lastUpdate: any = "nenhum"
	for _, entry in server.World.Sent do
		if entry.Player == players[4] and entry.Name == "RaidRoomUpdate" then
			lastUpdate = entry.Payload
		end
	end
	check("expulso recebe RaidRoomUpdate nil", lastUpdate == nil)
	local viewAfter = invoke(server, players[2], "SetRaidReady", { Ready = false })
	check("Ready zera com mudança de membros", viewAfter.Ok and not viewAfter.Data.Members[2].Ready)
	local selfKick = invoke(server, leader, "KickRaidMember", { UserId = leader.UserId })
	check("líder não se expulsa", not selfKick.Ok)
	check("expulso pode entrar em outra sala", create(server, players[4], "tide_abyss", "Normal", "Solo").Ok)

	-- Líder sai no Lobby: promove o mais antigo.
	check("líder sai", invoke(server, leader, "LeaveRaidRoom", {}).Ok)
	local promoted = invoke(server, players[3], "GetRaidOverview", {})
	check(
		"promovido a líder",
		promoted.Ok and promoted.Data.MyRoom ~= nil and promoted.Data.MyRoom.LeaderUserId == players[2].UserId
	)
	check("novo líder inicia sozinho depois de prontos", ready(server, players[3]).Ok and start(server, players[2]).Ok)
	runUntil(server, function()
		return lastSummary(server, players[2]) ~= nil
	end, 300)
	check("raid de 2 concluída", lastSummary(server, players[2]) ~= nil and lastSummary(server, players[2]).Victory)

	-- Friends: só amigos do líder; verificação que falha = acesso negado.
	local f1, f2, f3 = players[5], players[6], players[1]
	local friendsRoom = create(server, f1, "eclipse_throne", "Normal", "Friends")
	check("sala Friends criada", friendsRoom.Ok)
	local notFriend = invoke(server, f2, "JoinRaidRoom", { RoomId = friendsRoom.Data.RoomId })
	check("não-amigo não entra", not notFriend.Ok and notFriend.Error == "RequirementNotMet")
	local overviewNotFriend = invoke(server, f2, "GetRaidOverview", {})
	check("não-amigo não vê a sala Friends", overviewNotFriend.Ok and #overviewNotFriend.Data.Rooms == 0)
	server.World.SetFriends(f1.UserId, f2.UserId, true)
	server.World.Step(125) -- expira o cache de amizade (120 s)
	local overviewFriend = invoke(server, f2, "GetRaidOverview", {})
	check("amigo vê a sala Friends", overviewFriend.Ok and #overviewFriend.Data.Rooms == 1)
	f1.IsFriendsWithAsync = function()
		error("falha simulada do Roblox")
	end
	server.World.Step(125)
	local failedCheck = invoke(server, f3, "JoinRaidRoom", { RoomId = friendsRoom.Data.RoomId })
	check(
		"falha ao verificar amizade nega o acesso com segurança",
		not failedCheck.Ok and failedCheck.Error == "NotReady"
	)
	check("sem erro em threads", #server.World.Errors == 0)
	local unusedRaid = raid
	check(
		"limpeza: líder desconectando no Lobby fecha a sala vazia",
		(function()
			local before = unusedRaid.GetRoomCount()
			server.World.RemovePlayer(f1)
			return unusedRaid.GetRoomCount() == before - 1
		end)()
	)
end

do
	-- Servidor Privado: só o dono cria sala Public/Friends.
	local server = boot({ PrivateServer = { Id = "vip-raid-c", OwnerId = 9601 } })
	local owner = addPlayer(server, 9601)
	local guest = addPlayer(server, 9602)
	strongTeam(server, owner)
	strongTeam(server, guest)
	local guestPublic = create(server, guest, "ember_sanctum", "Normal", "Public")
	check("convidado não cria sala Public no VIP", not guestPublic.Ok and guestPublic.Error == "RequirementNotMet")
	check("convidado cria Solo", create(server, guest, "ember_sanctum", "Normal", "Solo").Ok)
	local ownerRoom = create(server, owner, "ember_sanctum", "Normal", "Friends")
	check("dono cria Friends no VIP", ownerRoom.Ok)
	server.World.SetFriends(9601, 9602, true)
	local third = addPlayer(server, 9603)
	strongTeam(server, third)
	server.World.SetFriends(9601, 9603, true)
	check("amigo do dono entra", invoke(server, third, "JoinRaidRoom", { RoomId = ownerRoom.Data.RoomId }).Ok)
end

-- =====================================================================
-- 7) Mecânicas: Telegraph/Shield/Interrupt (tide) e desistência manual
-- =====================================================================
do
	local server = boot()
	local raid = server.Services.RaidService
	raid.SetBossHpScale(1.5)
	local player = addPlayer(server, 9701)
	strongTeam(server, player)
	local profile = profileOf(server, player)
	profile.Settings.AutoBattle = false -- energia fica guardada para as Ultimates manuais do teste
	create(server, player, "tide_abyss", "Normal", "Solo")
	local started = start(server, player)
	check("tide inicia", started.Ok)
	local battleId = started.Data.BattleId
	local energy: { [number]: number } = {}
	local seen = 0
	local telegraphs, shieldsUp, interrupts, breaks = 0, 0, 0, 0
	local bossShield = false
	local fired = 0
	-- Dispara Ultimate manual (slot 1 ou 2) quando houver energia e algo a interromper.
	for _ = 1, 1500 do
		server.World.Step(0.2)
		local packets = server.World.SentTo(player, "CombatTick")
		for index = seen + 1, #packets do
			for _, event in packets[index].Events do
				if event.Kind == "Energy" then
					energy[event.Slot] = event.Energy
				elseif event.Kind == "Telegraph" then
					telegraphs += 1
				elseif event.Kind == "StatusApplied" and event.Target == BOSS_SLOT and event.Effect == "Shield" then
					shieldsUp += 1
					bossShield = true
				elseif event.Kind == "Interrupted" then
					interrupts += 1
				elseif event.Kind == "StatusExpired" and event.Target == BOSS_SLOT and event.Effect == "Shield" then
					bossShield = false
				end
			end
		end
		seen = #packets
		local slot = if (energy[1] or 0) >= 100 then 1 elseif (energy[2] or 0) >= 100 then 2 else 0
		if slot ~= 0 and bossShield and fired < 6 then
			-- Escudo erguido: o Interrupt manual precisa estourá-lo (Shield Break).
			fired += 1
			energy[slot] = 0
			server.World.Fire(player, "UseUltimate", { BattleId = battleId, Slot = slot })
			breaks += 1
		end
		if lastSummary(server, player) ~= nil then
			break
		end
	end
	check("Telegraph da Maré aparece", telegraphs >= 1)
	check("Telegraph não interrompido ergue o escudo no chefe", shieldsUp >= 1)
	check(
		"Interrupt manual pela rota do ModeManager (UseUltimate externo)",
		breaks >= 1 and #eventsOf(server, player, "Ultimate") >= 1
	)
	local expired = 0
	for _, event in eventsOf(server, player, "StatusExpired") do
		if event.Target == BOSS_SLOT and event.Effect == "Shield" then
			expired += 1
		end
	end
	check("Shield Break estoura o escudo do chefe", expired >= 1)
	check("sem erro em threads", #server.World.Errors == 0)
	invoke(server, player, "RetreatBattle", { BattleId = battleId })
	server.World.Step(5)
	check(
		"Retreat de raid pelo RetreatBattle libera o jogador",
		server.Services.CombatEngine.GetBattleId(player) == nil
	)
	check("sala some depois do Retreat", raid.GetRoomCount() == 0)
end

do
	-- ember aplica Burn em área; eclipse: Telegraph rápido (janela curta).
	local server = boot()
	local raid = server.Services.RaidService
	raid.SetBossHpScale(3)
	local player = addPlayer(server, 9801)
	strongTeam(server, player)
	create(server, player, "ember_sanctum", "Normal", "Solo")
	check("ember inicia", start(server, player).Ok)
	runUntil(server, function()
		return lastSummary(server, player) ~= nil
	end, 300)
	local burns = 0
	for _, event in eventsOf(server, player, "StatusApplied") do
		if event.Effect == "Burn" and event.Target <= 4 then
			burns += 1
		end
	end
	check("ember: Burn aplicado na equipe", burns >= 2)

	local window = 0
	local server2 = boot()
	local p2 = addPlayer(server2, 9811)
	strongTeam(server2, p2)
	server2.Services.RaidService.SetBossHpScale(3)
	create(server2, p2, "eclipse_throne", "Normal", "Solo")
	start(server2, p2)
	runUntil(server2, function()
		return #eventsOf(server2, p2, "Telegraph") >= 1
	end, 120)
	for _, event in eventsOf(server2, p2, "Telegraph") do
		window = event.WindowTicks
	end
	check(
		"eclipse: janela do Telegraph menor que o padrão",
		window > 0 and window < GameConstants.Combat.DefaultTelegraphWindowTicks
	)
end

print(string.format("a3d_raid: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a3d_raid falhou")
end
