--!strict
--[[
	Testes de Guildas — Guild Boss, missões semanais, contribuição e loja (Agente 2, Wave 3)
	rodar com: lune run tests/a2_guild_boss.spec.luau

	Cobre: Guild Boss real no CombatEngine (dano creditado com teto, HP agregado, pontos), limite de entradas no
	PERFIL (anti hop: sair/criar outra guilda não dá 2ª entrada no dia), virada de dia, chefe derrotado com bônus,
	contribuição de ouro (sink, pontos, teto semanal), missões (resgate único por semana, TxId duplicado, virada de
	semana), vitórias em lote com teto por membro e loja (tudo-ou-nada, Soulbound, título único).
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local GuildCatalog = require("../src/shared/Constants/GuildCatalog")

local G = GameConstants.Guild
local BOSS = GuildCatalog.Boss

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
	return string.format("tx-gboss-%06d", txCounter)
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy: any = {}
	for key, entry in value do
		copy[key] = deepCopy(entry)
	end
	return copy
end

local function newBackend(): any
	local data: any = {}
	local backend: any = { Data = data, Down = false, Name = "Fake" }
	function backend.Update(key: string, transform: (any) -> any): boolean
		if backend.Down then
			return false
		end
		local result = transform(deepCopy(data[key]))
		if result ~= nil then
			data[key] = deepCopy(result)
		end
		if backend.RetryOnce then
			-- Simula o timeout do UpdateAsync que JÁ gravou: o retry roda a transformação de novo sobre o dado novo.
			local again = transform(deepCopy(data[key]))
			if again ~= nil then
				data[key] = deepCopy(again)
			end
		end
		return true
	end
	function backend.Get(key: string): (boolean, any)
		if backend.Down then
			return false, nil
		end
		return true, deepCopy(data[key])
	end
	function backend.Remove(key: string): boolean
		data[key] = nil
		return true
	end
	return backend
end

local function boot(backend: any): Server
	local server = Loader.boot()
	for _, name in { "Systems/ProgressionService", "Systems/BadgeAwardService", "Systems/GuildService" } do
		local module = server.Require(name)
		module.Init()
		module.Start()
		server.Services[string.match(name, "/(.+)") :: string] = module
	end
	server.Services.GuildService.SetBackend(backend)
	server.Services.GuildService.SetTextFilter(function(text: string, _player: any): (boolean, string?)
		return true, text
	end)
	return server
end

local function addPlayer(server: Server, userId: number, name: string?): any
	local player = server.World.AddPlayer({ UserId = userId, Name = name })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	local loaded = server.Services.DataService.GetProfile(player)
	if loaded ~= nil then
		loaded.Account.Level = math.max(loaded.Account.Level, GuildCatalog.MinAccountLevel)
	end
	return player
end

local function profileOf(server: Server, player: any): any
	return server.Services.DataService.GetProfile(player)
end

local function call(server: Server, player: any, name: string, payload: any, wait: number?): any
	server.World.Step(wait or 5.5)
	return server.World.Invoke(player, name, payload)
end

local function createGuild(server: Server, player: any, name: string, tag: string): any
	profileOf(server, player).Currencies.Gold += G.CreateCostGold
	return call(server, player, "CreateGuild", { Name = name, Tag = tag, TxId = tx() }, 11)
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

local function waitFightEnd(server: Server, player: any): boolean
	return runUntil(server, function()
		return server.Services.CombatEngine.GetBattleId(player) == nil
	end, 900)
end

local function record(backend: any, guildId: string): any
	return backend.Data["g:" .. guildId]
end

local function setRecord(backend: any, guildId: string, fn: (any) -> ())
	backend.Update("g:" .. guildId, function(old: any): any
		fn(old)
		return old
	end)
end

-- =====================================================================
-- 1) Guild Boss: combate real, teto, pontos, entradas no perfil, anti hop
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(backend)
	local hero = addPlayer(server, 8001, "Heroi")
	local mate = addPlayer(server, 8002, "Parceiro")
	strongTeam(server, hero)
	strongTeam(server, mate)

	local noGuild = call(server, hero, "AttackGuildBoss", { TxId = tx() })
	check("sem guilda: InvalidState", not noGuild.Ok and noGuild.Error == "InvalidState")

	local made = createGuild(server, hero, "Boss Hunters", "BHT")
	local guildId = made.Data.GuildId
	call(server, hero, "SetGuildOpen", { Open = true })
	check("parceiro entra", call(server, mate, "JoinGuild", { GuildId = guildId }).Ok)
	check(
		"chefe do dia nasce com HP cheio",
		made.Data.Boss.Hp == G.BossMaxHp and made.Data.Boss.EntriesLeft == G.BossEntriesPerDay
	)

	local attackTx = tx()
	local started = call(server, hero, "AttackGuildBoss", { TxId = attackTx })
	check(
		"AttackGuildBoss inicia o combate real",
		started.Ok and started.Data.BattleId ~= nil and #started.Data.Enemies == 1
	)
	check("chefe local com o HP agregado da guilda", started.Ok and started.Data.Enemies[1].MaxHp == G.BossMaxHp)
	local dup = call(server, hero, "AttackGuildBoss", { TxId = attackTx })
	check(
		"TxId duplicado devolve a mesma batalha",
		dup.Ok and started.Ok and dup.Data.BattleId == started.Data.BattleId
	)
	local busy = call(server, hero, "AttackGuildBoss", { TxId = tx() })
	check("2º ataque durante a luta = Busy", not busy.Ok and busy.Error == "Busy")
	check("entrada consumida no PERFIL ao iniciar", profileOf(server, hero).Guild.BossEntriesUsed == 1)

	local pointsBefore = profileOf(server, hero).Guild.Points
	check("luta termina", waitFightEnd(server, hero))
	server.World.Step(2)
	local rec = record(backend, guildId)
	local damage = rec.BossDamage[tostring(8001)] or 0
	print(string.format("  [info] dano creditado no Guild Boss: %d", math.floor(damage)))
	check("dano creditado e positivo", damage > 0)
	check("teto de dano por entrada respeitado", damage <= BOSS.MaxCreditPerEntry)
	check("HP agregado do chefe diminuiu exatamente pelo dano", rec.BossHp == G.BossMaxHp - damage)
	check("missão de dano soma o dano creditado", (rec.Progress.boss_damage or 0) == damage)
	check(
		"pontos por dano (BossPointsPerDamage, teto por entrada)",
		profileOf(server, hero).Guild.Points - pointsBefore == GuildCatalog.BossPoints(damage)
	)

	-- Segundo membro vê o HP reduzido no próprio combate.
	local mateStart = call(server, mate, "AttackGuildBoss", { TxId = tx() })
	check("outro membro entra com o mesmo chefe", mateStart.Ok)
	local localHp = server.Services.CombatEngine.GetBossHp(mateStart.Data.BattleId)
	check("chefe de quem entra depois já nasce reduzido", localHp ~= nil and localHp < G.BossMaxHp)
	waitFightEnd(server, mate)
	server.World.Step(2)
	check("HP agregado soma os dois", record(backend, guildId).BossHp < rec.BossHp)

	-- Entradas diárias: persistidas no perfil.
	local again = call(server, hero, "AttackGuildBoss", { TxId = tx() })
	check("sem 2ª entrada no dia", not again.Ok and again.Error == "Cooldown")

	-- Anti hop: sair e criar OUTRA guilda no mesmo dia não devolve a entrada.
	local left = call(server, hero, "LeaveGuild", {}, 11)
	check("herói sai da guilda", left.Ok)
	local hop = createGuild(server, hero, "Second Chance", "SCH")
	check("cria outra guilda (criar não tem cooldown)", hop.Ok)
	local hopAttack = call(server, hero, "AttackGuildBoss", { TxId = tx() })
	check("sair/entrar em outra guilda NÃO dá 2ª entrada", not hopAttack.Ok and hopAttack.Error == "Cooldown")
	check("entradas continuam no perfil", profileOf(server, hero).Guild.BossEntriesUsed == 1)
	local hopJoin = call(server, hero, "LeaveGuild", {}, 11)
	local joinBack = call(server, hero, "JoinGuild", { GuildId = guildId })
	check(
		"reentrada na guilda antiga bloqueada pelo cooldown",
		hopJoin.Ok and not joinBack.Ok and joinBack.Error == "Cooldown"
	)

	-- Virada de dia (relógio global): o chefe e as entradas renovam.
	server.World.EpochBase += 86400
	local newDay = call(server, mate, "GetGuild", {})
	check(
		"novo dia: HP do chefe renovado e entrada disponível",
		newDay.Ok and newDay.Data.MyGuild.Boss.Hp == G.BossMaxHp and newDay.Data.MyGuild.Boss.EntriesLeft == 1
	)
	local nextDay = call(server, mate, "AttackGuildBoss", { TxId = tx() })
	check("novo dia: nova entrada", nextDay.Ok)
	server.Services.CombatEngine.Stop(nextDay.Data.BattleId, "Retreat")
	server.World.Step(2)
	check("Retreat encerra a participação sem erro", server.Services.CombatEngine.GetBattleId(mate) == nil)
end

-- =====================================================================
-- 2) Chefe derrotado: bônus, e quem chega depois não entra
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(backend)
	local killer = addPlayer(server, 8101, "Matador")
	local late = addPlayer(server, 8102, "Atrasado")
	strongTeam(server, killer)
	strongTeam(server, late)
	local made = createGuild(server, killer, "Titan Slayers", "TTS")
	local guildId = made.Data.GuildId
	call(server, killer, "SetGuildOpen", { Open = true })
	check("segundo membro entra", call(server, late, "JoinGuild", { GuildId = guildId }).Ok)

	setRecord(backend, guildId, function(old: any)
		old.BossHp = 500 -- quase morto
	end)
	local gemsBefore = profileOf(server, killer).Currencies.BoundGems
	local pointsBefore = profileOf(server, killer).Guild.Points
	local started = call(server, killer, "AttackGuildBoss", { TxId = tx() })
	check("ataca o chefe quase morto", started.Ok)
	waitFightEnd(server, killer)
	server.World.Step(2)
	local rec = record(backend, guildId)
	check("chefe derrotado: HP 0 e marcado", rec.BossHp == 0 and rec.BossDefeated == true)
	check("dano creditado limitado ao HP restante", (rec.BossDamage[tostring(8101)] or 0) == 500)
	check(
		"bônus do golpe final (gemas e pontos)",
		profileOf(server, killer).Currencies.BoundGems >= gemsBefore + (BOSS.DefeatBonusReward.BoundGems or 0)
			and profileOf(server, killer).Guild.Points >= pointsBefore + BOSS.DefeatBonusPoints
	)
	check(
		"bônus da guilda: missão de dano recebe progresso extra",
		(rec.Progress.boss_damage or 0) >= math.floor(G.BossMaxHp * BOSS.DefeatMissionBonusFraction)
	)
	local lateAttack = call(server, late, "AttackGuildBoss", { TxId = tx() })
	check("chefe derrotado hoje: InvalidState", not lateAttack.Ok and lateAttack.Error == "InvalidState")
	local view = call(server, late, "GetGuild", {})
	check(
		"visão mostra HP 0 e 0 entradas",
		view.Ok and view.Data.MyGuild.Boss.Hp == 0 and view.Data.MyGuild.Boss.EntriesLeft == 0
	)
	check("o profile de quem não atacou segue intacto", profileOf(server, late).Guild.BossEntriesUsed == 0)
end

-- =====================================================================
-- 3) Contribuição, missões semanais, vitórias, hop de resgate
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(backend)
	local leader = addPlayer(server, 8201, "Lider")
	local member = addPlayer(server, 8202, "Membro")
	local made = createGuild(server, leader, "Mission Crew", "MSC")
	local guildId = made.Data.GuildId
	call(server, leader, "SetGuildOpen", { Open = true })
	check("membro entra", call(server, member, "JoinGuild", { GuildId = guildId }).Ok)
	local profile = profileOf(server, leader)

	-- Contribuição.
	profile.Currencies.Gold = 1000
	local tooSmall = call(server, leader, "ContributeGuild", { Gold = 99, TxId = tx() })
	check("doação abaixo do mínimo é inválida", not tooSmall.Ok and tooSmall.Error == "InvalidPayload")
	local poor = call(server, leader, "ContributeGuild", { Gold = 5000, TxId = tx() })
	check(
		"sem ouro: InsufficientFunds e nada muda",
		not poor.Ok and profile.Currencies.Gold == 1000 and profile.Guild.Points == 0
	)
	local donateTx = tx()
	local donated = call(server, leader, "ContributeGuild", { Gold = 250, TxId = donateTx })
	check(
		"doar 250: cobra só 200 (2 pontos)",
		donated.Ok and profile.Currencies.Gold == 800 and profile.Guild.Points == 2
	)
	check("MyPoints na visão", donated.Ok and donated.Data.MyPoints == 2)
	local donatedAgain = call(server, leader, "ContributeGuild", { Gold = 250, TxId = donateTx })
	check(
		"TxId duplicado não cobra duas vezes",
		donatedAgain.Ok and profile.Currencies.Gold == 800 and profile.Guild.Points == 2
	)
	check("progresso da missão de ouro", record(backend, guildId).Progress.donate_gold == 200)
	check("contribuição semanal do perfil e do registro", profile.Guild.WeeklyContribution == 200)

	profile.Currencies.Gold = 1000000
	local big = call(server, leader, "ContributeGuild", { Gold = G.MaxContributionGoldPerRequest, TxId = tx() })
	check(
		"teto semanal por jogador limita a doação",
		big.Ok
			and profile.Guild.WeeklyContribution == GuildCatalog.WeeklyGoldCapPerMember
			and profile.Currencies.Gold == 1000000 - (GuildCatalog.WeeklyGoldCapPerMember - 200)
	)
	local capped = call(server, leader, "ContributeGuild", { Gold = 1000, TxId = tx() })
	check("depois do teto: Cooldown", not capped.Ok and capped.Error == "Cooldown")
	check(
		"sem guilda não doa",
		not call(server, addPlayer(server, 8299, "Sozinho"), "ContributeGuild", { Gold = 100, TxId = tx() }).Ok
	)

	-- Missões: resgate individual, uma vez por semana.
	local early = call(server, leader, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() })
	check("missão incompleta: RequirementNotMet", not early.Ok and early.Error == "RequirementNotMet")
	local unknown = call(server, leader, "ClaimGuildMission", { MissionId = "nao_existe", TxId = tx() })
	check("missão inexistente", not unknown.Ok and unknown.Error == "NotFound")

	-- Vitórias em lote (teto por membro na semana).
	local events = server.Require("GameEvents")
	for _ = 1, 40 do
		events.BattleEnded:Fire(member, { StageId = "x", Mode = "Story", Victory = true, Stars = 3 })
	end
	events.BattleEnded:Fire(member, { StageId = "x", Mode = "Story", Victory = false, Stars = 0 })
	server.World.Step(GuildCatalog.WinFlushSeconds + 2)
	check(
		"vitórias contam em lote com teto por membro",
		record(backend, guildId).Progress.win_battles == GuildCatalog.MaxWinsPerMemberPerWeek
	)

	setRecord(backend, guildId, function(old: any)
		old.Progress.win_battles = 150
	end)
	local goldBefore = profile.Currencies.Gold
	local gemsBefore = profile.Currencies.BoundGems
	local pointsBefore = profile.Guild.Points
	local claimTx = tx()
	local claimed = call(server, leader, "ClaimGuildMission", { MissionId = "win_battles", TxId = claimTx })
	local def = GuildCatalog.MissionById.win_battles
	check("resgate paga a recompensa da missão", claimed.Ok and claimed.Data.BoundGems == def.Reward.BoundGems)
	check(
		"moedas e pontos creditados",
		profile.Currencies.Gold == goldBefore + (def.Reward.Gold or 0)
			and profile.Currencies.BoundGems >= gemsBefore + (def.Reward.BoundGems or 0)
			and profile.Guild.Points == pointsBefore + def.Points
	)
	local weekId = GuildCatalog.WeekId(server.World.os.time())
	check("resgate registrado no PERFIL", profile.Guild.MissionClaims.win_battles == weekId)
	local sameTx = call(server, leader, "ClaimGuildMission", { MissionId = "win_battles", TxId = claimTx })
	check(
		"TxId duplicado devolve o cache sem pagar",
		sameTx.Ok and profile.Currencies.Gold == goldBefore + (def.Reward.Gold or 0)
	)
	local second = call(server, leader, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() })
	check("2º resgate na semana = AlreadyClaimed", not second.Ok and second.Error == "AlreadyClaimed")
	local claimView = call(server, leader, "GetGuild", {})
	local missionView: any = nil
	for _, mission in claimView.Data.MyGuild.Missions do
		if mission.Id == "win_battles" then
			missionView = mission
		end
	end
	check(
		"visão marca a missão como resgatada",
		missionView ~= nil and missionView.Claimed and missionView.Progress == 150
	)

	-- Outro membro resgata a própria cota.
	local memberClaim = call(server, member, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() })
	check(
		"cada membro resgata uma vez",
		memberClaim.Ok and profileOf(server, member).Guild.MissionClaims.win_battles == weekId
	)

	-- Virada de semana: progresso zera (relógio global) e o resgate libera de novo.
	server.World.EpochBase += G.WeekSeconds
	local nextWeek = call(server, leader, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() })
	check("nova semana: progresso zerado", not nextWeek.Ok and nextWeek.Error == "RequirementNotMet")
	setRecord(backend, guildId, function(old: any)
		old.WeekId = weekId + 1
		old.Progress.win_battles = 150
	end)
	local reclaim = call(server, leader, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() })
	check("nova semana libera novo resgate", reclaim.Ok and profile.Guild.MissionClaims.win_battles == weekId + 1)
end

-- =====================================================================
-- 4) Loja da Guilda: tudo-ou-nada, Soulbound, título único
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(backend)
	local buyer = addPlayer(server, 8301, "Comprador")
	local outsider = addPlayer(server, 8302, "Fora")
	createGuild(server, buyer, "Shop Squad", "SHP")
	local profile = profileOf(server, buyer)

	check(
		"sem guilda não compra",
		not call(server, outsider, "BuyGuildShopItem", { ItemId = "gems_small", TxId = tx() }).Ok
	)
	local missing = call(server, buyer, "BuyGuildShopItem", { ItemId = "nao_existe", TxId = tx() })
	check("item inexistente", not missing.Ok and missing.Error == "NotFound")
	local broke = call(server, buyer, "BuyGuildShopItem", { ItemId = "gems_small", TxId = tx() })
	check(
		"sem pontos: InsufficientFunds e nada muda",
		not broke.Ok and broke.Error == "InsufficientFunds" and profile.Guild.Points == 0
	)

	profile.Guild.Points = 5000
	local gems = profile.Currencies.BoundGems
	local buyTx = tx()
	local bought = call(server, buyer, "BuyGuildShopItem", { ItemId = "gems_small", TxId = buyTx })
	local gemsItem = GuildCatalog.ShopById.gems_small
	check(
		"troca pontos por BoundGems",
		bought.Ok
			and profile.Guild.Points == 5000 - gemsItem.Cost
			and profile.Currencies.BoundGems >= gems + (gemsItem.Reward.BoundGems or 0)
	)
	local dup = call(server, buyer, "BuyGuildShopItem", { ItemId = "gems_small", TxId = buyTx })
	check("TxId duplicado não cobra duas vezes", dup.Ok and profile.Guild.Points == 5000 - gemsItem.Cost)

	-- Crest Soulbound.
	local pointsBeforeCrest = profile.Guild.Points
	local crest = call(server, buyer, "BuyGuildShopItem", { ItemId = "crest_bronze", TxId = tx() })
	local soulbound = false
	local crestCount = 0
	for _, entry in profile.Inventory.Crests do
		crestCount += 1
		soulbound = entry.IsSoulbound
	end
	check(
		"Crest entregue Soulbound",
		crest.Ok
			and crestCount == 1
			and soulbound
			and profile.Guild.Points == pointsBeforeCrest - GuildCatalog.ShopById.crest_bronze.Cost
	)

	-- Inventário cheio: tudo-ou-nada (pontos intactos, nada entregue).
	for index = 1, GameConstants.Inventory.BaseCrestCapacity do
		profile.Inventory.Crests["fill" .. index] = { Uid = "fill" .. index }
	end
	local pointsFull = profile.Guild.Points
	local full = call(server, buyer, "BuyGuildShopItem", { ItemId = "crest_silver", TxId = tx() })
	check(
		"inventário cheio: falha sem cobrar",
		not full.Ok and full.Error == "InventoryFull" and profile.Guild.Points == pointsFull
	)
	for index = 1, GameConstants.Inventory.BaseCrestCapacity do
		profile.Inventory.Crests["fill" .. index] = nil
	end

	-- Título cosmético: compra única.
	local titleId = GuildCatalog.ShopById.title_guild_prestige.CosmeticTitleId :: string
	local titleBuy = call(server, buyer, "BuyGuildShopItem", { ItemId = "title_guild_prestige", TxId = tx() })
	check("título comprado", titleBuy.Ok and profile.Titles.Owned[titleId] == true)
	local pointsAfterTitle = profile.Guild.Points
	local titleAgain = call(server, buyer, "BuyGuildShopItem", { ItemId = "title_guild_prestige", TxId = tx() })
	check(
		"título é compra única",
		not titleAgain.Ok and titleAgain.Error == "AlreadyClaimed" and profile.Guild.Points == pointsAfterTitle
	)
	local view = call(server, buyer, "GetGuild", {})
	local owned = false
	for _, item in view.Data.MyGuild.Shop do
		if item.Id == "title_guild_prestige" then
			owned = item.Owned
		end
	end
	check("visão marca o título como Owned", owned)
end

-- =====================================================================
-- 5) Retry de UpdateAsync não conta em dobro (doação, vitórias, dano do chefe), pontos pelo dano aplicado
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(backend)
	local hero = addPlayer(server, 8401, "Heroi")
	local mate = addPlayer(server, 8402, "Parceiro")
	strongTeam(server, hero)
	local made = createGuild(server, hero, "Retry Club", "RTC")
	local guildId = made.Data.GuildId
	call(server, hero, "SetGuildOpen", { Open = true })
	check("parceiro entra", call(server, mate, "JoinGuild", { GuildId = guildId }).Ok)
	local profile = profileOf(server, hero)

	backend.RetryOnce = true
	profile.Currencies.Gold = 1000
	local donated = call(server, hero, "ContributeGuild", { Gold = 300, TxId = tx() })
	check(
		"doação com retry do store conta uma vez",
		donated.Ok and record(backend, guildId).Progress.donate_gold == 300
	)
	check(
		"contribuição do membro não dobra",
		record(backend, guildId).Members[tostring(8401)].WeeklyContribution == 300
			and profile.Guild.WeeklyContribution == 300
	)

	local events = server.Require("GameEvents")
	for _ = 1, 5 do
		events.BattleEnded:Fire(mate, { StageId = "x", Mode = "Story", Victory = true, Stars = 3 })
	end
	events.BattleEnded:Fire(mate, { StageId = "x", Mode = "PvP", Victory = true, Stars = 0 })
	events.BattleEnded:Fire(mate, { StageId = "x", Mode = "Raid", Victory = true, Stars = 0 })
	server.World.Step(GuildCatalog.WinFlushSeconds + 2)
	check("vitórias com retry contam uma vez (só Story/Infinite)", record(backend, guildId).Progress.win_battles == 5)

	-- Dano do chefe com retry: um único crédito e pontos pelo aplicado.
	local pointsBefore = profile.Guild.Points
	local started = call(server, hero, "AttackGuildBoss", { TxId = tx() })
	check("ataca o chefe", started.Ok)
	check("luta termina", waitFightEnd(server, hero))
	server.World.Step(2)
	backend.RetryOnce = false
	local rec = record(backend, guildId)
	local damage = rec.BossDamage[tostring(8401)] or 0
	check(
		"dano creditado uma vez",
		damage > 0 and rec.BossHp == G.BossMaxHp - damage and (rec.Progress.boss_damage or 0) == damage
	)
	check("pontos pelo dano aplicado", profile.Guild.Points - pointsBefore == GuildCatalog.BossPoints(damage))
end

do
	-- Chefe já morto no momento do flush: dano aplicado 0 => 0 pontos.
	local backend = newBackend()
	local server = boot(backend)
	local hero = addPlayer(server, 8411, "Heroi")
	strongTeam(server, hero)
	local made = createGuild(server, hero, "Late Hit", "LTH")
	local guildId = made.Data.GuildId
	local profile = profileOf(server, hero)
	local started = call(server, hero, "AttackGuildBoss", { TxId = tx() })
	check("ataca o chefe", started.Ok)
	server.World.Step(3)
	setRecord(backend, guildId, function(old: any)
		old.BossHp = 0
		old.BossDefeated = true
	end)
	local pointsBefore = profile.Guild.Points
	check("luta termina", waitFightEnd(server, hero))
	server.World.Step(2)
	local rec = record(backend, guildId)
	check("chefe já morto: nenhum dano aplicado", (rec.BossDamage[tostring(8411)] or 0) == 0)
	check("chefe já morto: 0 pontos e sem bônus", profile.Guild.Points == pointsBefore)
end

-- =====================================================================
-- 6) Gate de resgate (free-rider) e teto semanal da loja
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(backend)
	local leader = addPlayer(server, 8501, "Lider")
	local rider = addPlayer(server, 8502, "Carona")
	local made = createGuild(server, leader, "Rider Test", "RDR")
	local guildId = made.Data.GuildId
	call(server, leader, "SetGuildOpen", { Open = true })
	check("carona entra", call(server, rider, "JoinGuild", { GuildId = guildId }).Ok)
	setRecord(backend, guildId, function(old: any)
		old.Progress.win_battles = 150
	end)
	local denied = call(server, rider, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() })
	check("quem não contribuiu na semana não resgata", not denied.Ok and denied.Error == "RequirementNotMet")
	check("nada pago ao carona", profileOf(server, rider).Guild.MissionClaims.win_battles == nil)
	setRecord(backend, guildId, function(old: any)
		old.Members[tostring(8502)].JoinedAt = 0 -- já era membro antes da semana
	end)
	check(
		"membro de antes da semana resgata",
		call(server, rider, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() }).Ok
	)

	-- Contribuição na semana também libera (outro jogador).
	local donor = addPlayer(server, 8503, "Doador")
	check("doador entra", call(server, donor, "JoinGuild", { GuildId = guildId }).Ok)
	profileOf(server, donor).Currencies.Gold = 500
	check("doador contribui", call(server, donor, "ContributeGuild", { Gold = 200, TxId = tx() }).Ok)
	check(
		"quem contribuiu resgata",
		call(server, donor, "ClaimGuildMission", { MissionId = "win_battles", TxId = tx() }).Ok
	)

	-- Teto semanal por item da loja.
	local profile = profileOf(server, leader)
	profile.Guild.Points = 10000
	local small = GuildCatalog.ShopById.gems_small
	check("gems_small tem teto semanal", small.WeeklyLimit == 2)
	check("1ª compra", call(server, leader, "BuyGuildShopItem", { ItemId = "gems_small", TxId = tx() }).Ok)
	check("2ª compra", call(server, leader, "BuyGuildShopItem", { ItemId = "gems_small", TxId = tx() }).Ok)
	local pointsAfter = profile.Guild.Points
	local gems = profile.Currencies.BoundGems
	local third = call(server, leader, "BuyGuildShopItem", { ItemId = "gems_small", TxId = tx() })
	check(
		"3ª compra na semana: Cooldown e nada muda",
		not third.Ok
			and third.Error == "Cooldown"
			and profile.Guild.Points == pointsAfter
			and profile.Currencies.BoundGems == gems
	)
	check(
		"gems_large: 1 por semana",
		call(server, leader, "BuyGuildShopItem", { ItemId = "gems_large", TxId = tx() }).Ok
	)
	local largeAgain = call(server, leader, "BuyGuildShopItem", { ItemId = "gems_large", TxId = tx() })
	check("gems_large 2ª na semana recusada", not largeAgain.Ok and largeAgain.Error == "Cooldown")
	server.World.EpochBase += G.WeekSeconds
	check(
		"nova semana libera a compra",
		call(server, leader, "BuyGuildShopItem", { ItemId = "gems_small", TxId = tx() }).Ok
	)
end

print(string.format("a2_guild_boss: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a2_guild_boss falhou")
end
