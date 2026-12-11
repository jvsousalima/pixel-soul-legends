--!strict
--[[
	Testes de Gear/Crest no ProgressionService REAL (Agente 3, ETAPA 2) — rodar com:
	lune run tests/a3c_gear_progression.spec.luau

	Sobe os serviços reais (tests/support/world_loader) e exercita os Remotes de verdade: validação de schema,
	dedupe de TxId, mutex, handlers, TeamService (stats) e economia.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local GearCatalog = require("../src/shared/Constants/GearCatalog")
local CrestCatalog = require("../src/shared/Constants/CrestCatalog")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local CombatMath = require("../src/shared/Modules/CombatMath")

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

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-6
end

type Server = any

local txCounter = 0
local function tx(): string
	txCounter += 1
	return string.format("tx-gear-%06d", txCounter)
end

local function boot(): (Server, any, any)
	local server = Loader.boot()
	local progression = server.Require("Systems/ProgressionService")
	progression.Init()
	progression.Start()
	server.Services.ProgressionService = progression
	local player = server.World.AddPlayer({ UserId = 9001 })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	return server, player, server.Services.DataService.GetProfile(player)
end

local function locked(server: Server, player: any, fn: () -> any): any
	local result: any = nil
	server.Services.PlayerLockService.RunLocked(player, function()
		result = fn()
		return { Ok = true, Data = true }
	end)
	return result
end

local function grantGear(server: Server, player: any, gearId: string, source: string?): string
	local result = locked(server, player, function()
		local u, e = server.Services.ProgressionService.GrantGear(player, gearId, source or "Raid")
		return { u, e }
	end)
	assert(result[1] ~= nil, tostring(result[2]))
	return result[1]
end

local function grantCrest(server: Server, player: any, crestId: string): string
	local result = locked(server, player, function()
		local u, e = server.Services.ProgressionService.GrantCrest(player, crestId, "Raid")
		return { u, e }
	end)
	assert(result[1] ~= nil, tostring(result[2]))
	return result[1]
end

-- Avança o relógio virtual antes de cada chamada: os Token Buckets do NetworkService se recompõem.
local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.6)
	return server.World.Invoke(player, name, payload)
end

local function currenciesCopy(profile: any): any
	return table.clone(profile.Currencies)
end

local function sameCurrencies(a: any, b: any): boolean
	return a.Gold == b.Gold
		and a.BoundGems == b.BoundGems
		and a.PremiumGems == b.PremiumGems
		and a.MarketShards == b.MarketShards
end

-- =====================================================================
-- Concessão, inventário e soulbound
-- =====================================================================
do
	local server, player, profile = boot()
	local uid = grantGear(server, player, "ember_fang_blade")
	local gear = profile.Inventory.Gear[uid]
	check("GrantGear cria instância", gear ~= nil and gear.GearId == "ember_fang_blade" and gear.ReforgeLevel == 0)
	check("GrantGear: rolls por raridade (Epic = 1)", #gear.Rolls == 1)
	check("GrantGear: Source preservada", gear.Source == "Raid")
	check("GrantGear: não equipado/destravado", gear.EquippedTo == nil and gear.Locked == false)
	local second = grantGear(server, player, "ember_fang_blade")
	check("Uids distintos", second ~= uid)

	local codeUid = grantGear(server, player, "ember_fang_blade", "Code")
	check("origem Code nasce Soulbound", profile.Inventory.Gear[codeUid].IsSoulbound == true)

	local bad = locked(server, player, function()
		local u, e = server.Services.ProgressionService.GrantGear(player, "nao_existe", "Raid")
		return { u, e }
	end)
	check("GrantGear id desconhecido = NotFound", bad[1] == nil and bad[2] == "NotFound")

	-- Capacidade.
	local capacity = GameConstants.Inventory.BaseGearCapacity
	local count = 0
	for _ in profile.Inventory.Gear do
		count += 1
	end
	for index = count + 1, capacity do
		profile.Inventory.Gear["fill" .. index] = profile.Inventory.Gear[uid]
	end
	local full = locked(server, player, function()
		local u, e = server.Services.ProgressionService.GrantGear(player, "ember_fang_blade", "Raid")
		return { u, e }
	end)
	check("InventoryFull no teto de Gear", full[1] == nil and full[2] == "InventoryFull")

	local crestUid = grantCrest(server, player, "golden_sun_crest")
	local crest = profile.Inventory.Crests[crestUid]
	check("GrantCrest: 4 rolls no Mythic", crest ~= nil and #crest.Rolls == 4 and crest.RerollCount == 0)
	for index = 1, GameConstants.Inventory.BaseCrestCapacity do
		profile.Inventory.Crests["fill" .. index] = crest
	end
	local crestFull = locked(server, player, function()
		local u, e = server.Services.ProgressionService.GrantCrest(player, "golden_sun_crest", "Raid")
		return { u, e }
	end)
	check("InventoryFull no teto de Crest", crestFull[1] == nil and crestFull[2] == "InventoryFull")
end

-- =====================================================================
-- Equipar / desequipar Gear + stats reais no TeamService
-- =====================================================================
do
	local server, player, profile = boot()
	local heroA = profile.Team.HeroUids[1]
	local heroB = profile.Team.HeroUids[2]
	local blade = grantGear(server, player, "ember_fang_blade")
	local katana = grantGear(server, player, "windcutter_katana")
	local cloak = grantGear(server, player, "solar_phoenix_cloak")
	local TeamService = server.Services.TeamService

	local before = TeamService.BuildCombatants(player)
	local powerBefore = TeamService.GetTeamPower(player)
	check("sem Gear: sem GearEffects", before.Allies[1].GearEffects == nil)

	local r = invoke(server, player, "EquipGear", { GearUid = blade, HeroUid = heroA, TxId = tx() })
	check("EquipGear ok", r.Ok == true)
	check("herói aponta para o Gear", profile.Inventory.Heroes[heroA].GearUids.Weapon == blade)
	check("Gear aponta para o herói", profile.Inventory.Gear[blade].EquippedTo == heroA)
	check("resposta traz Hero e Gear", r.Ok and r.Data.Hero.Uid == heroA and r.Data.Gear.Uid == blade)

	-- Stats: base x (1 + T + G); T = bônus compartilhado já presente.
	local after = TeamService.BuildCombatants(player)
	local def = HeroCatalog.ById[profile.Inventory.Heroes[heroA].HeroId]
	local instance = profile.Inventory.Heroes[heroA]
	local base = CombatMath.HeroStatsAt(def, instance.Level, instance.Duplicates, nil)
	local sharedBonus = before.Allies[1].Stats.Attack / base.Attack - 1
	local gearBonus = 0
	for _, modifier in
		CombatMath.GearModifiers(GearCatalog.ById["ember_fang_blade"], 0, profile.Inventory.Gear[blade].Rolls)
	do
		if modifier.Stat == "Attack" then
			gearBonus += modifier.Percent
		end
	end
	check(
		"Attack = base x (1 + T + G)",
		near(after.Allies[1].Stats.Attack, base.Attack * (1 + sharedBonus + gearBonus))
	)
	check("Gear aumenta o Power do time", TeamService.GetTeamPower(player) > powerBefore)
	check("herói sem Gear não muda", near(after.Allies[2].Stats.Attack, before.Allies[2].Stats.Attack))
	local effects = after.Allies[1].GearEffects
	check("BurnAoe chega ao CombatantSetup", effects ~= nil and #effects == 1 and effects[1].Kind == "BurnAoe")

	-- Mesmo TxId = mesma resposta, nada muda.
	local repeatTx = tx()
	local first = invoke(server, player, "EquipGear", { GearUid = katana, HeroUid = heroA, TxId = repeatTx })
	local again = invoke(server, player, "EquipGear", { GearUid = katana, HeroUid = heroA, TxId = repeatTx })
	check(
		"TxId repetido devolve a mesma resposta",
		first.Ok == true and again.Ok == true and again.Data.Gear.Uid == katana
	)

	-- Substitui o anterior do mesmo slot.
	check("slot Weapon agora é a katana", profile.Inventory.Heroes[heroA].GearUids.Weapon == katana)
	check("Gear anterior volta ao inventário", profile.Inventory.Gear[blade].EquippedTo == nil)

	-- Anti-dupe: o mesmo Gear não vai para dois heróis.
	local steal = invoke(server, player, "EquipGear", { GearUid = katana, HeroUid = heroB, TxId = tx() })
	check("equipar o mesmo Gear em 2 heróis é recusado", steal.Ok == false and steal.Error == "InvalidState")
	check("herói B segue sem Gear", profile.Inventory.Heroes[heroB].GearUids.Weapon == nil)
	check("Gear segue no herói A", profile.Inventory.Gear[katana].EquippedTo == heroA)

	-- Slots diferentes convivem.
	local armorOk = invoke(server, player, "EquipGear", { GearUid = cloak, HeroUid = heroA, TxId = tx() })
	check("Armor no mesmo herói", armorOk.Ok == true and profile.Inventory.Heroes[heroA].GearUids.Armor == cloak)
	local setup = TeamService.BuildCombatants(player).Allies[1]
	local kinds: { [string]: boolean } = {}
	for _, effect in setup.GearEffects or {} do
		kinds[effect.Kind] = true
	end
	check("Revive e CritSurge ativos", kinds.Revive == true and kinds.CritSurge == true)

	-- Desequipar.
	local un = invoke(server, player, "UnequipGear", { GearUid = cloak, TxId = tx() })
	check("UnequipGear ok", un.Ok == true and profile.Inventory.Gear[cloak].EquippedTo == nil)
	check("slot Armor limpo", profile.Inventory.Heroes[heroA].GearUids.Armor == nil)
	local unAgain = invoke(server, player, "UnequipGear", { GearUid = cloak, TxId = tx() })
	check("Unequip de item solto é idempotente", unAgain.Ok == true and unAgain.Data.Hero == nil)
	invoke(server, player, "UnequipGear", { GearUid = katana, TxId = tx() })
	local restored = TeamService.BuildCombatants(player)
	check(
		"sem Gear equipado os stats voltam ao original",
		near(restored.Allies[1].Stats.Attack, before.Allies[1].Stats.Attack)
	)
	check("sem Gear equipado: sem GearEffects", restored.Allies[1].GearEffects == nil)

	-- Erros.
	check(
		"Gear inexistente",
		invoke(server, player, "EquipGear", { GearUid = "g9999", HeroUid = heroA, TxId = tx() }).Error == "NotFound"
	)
	check(
		"herói inexistente",
		invoke(server, player, "EquipGear", { GearUid = blade, HeroUid = "h9999", TxId = tx() }).Error == "NotFound"
	)
	check("payload inválido", invoke(server, player, "EquipGear", { GearUid = blade, TxId = tx() }).Ok == false)

	-- Um jogador não equipa item de outro jogador.
	local other = server.World.AddPlayer({ UserId = 9002 })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(other) ~= nil then
			break
		end
	end
	local otherProfile = server.Services.DataService.GetProfile(other)
	local otherHero = otherProfile.Team.HeroUids[1]
	local foreign = invoke(server, other, "EquipGear", { GearUid = blade, HeroUid = otherHero, TxId = tx() })
	check("não equipa item de outro jogador", foreign.Ok == false and foreign.Error == "NotFound")
	check("herói alheio segue vazio", otherProfile.Inventory.Heroes[otherHero].GearUids.Weapon == nil)
	-- Os Uids são por jogador ("h1" existe nos dois perfis): equipar age só no inventário de quem pediu.
	invoke(server, player, "EquipGear", { GearUid = blade, HeroUid = otherHero, TxId = tx() })
	check("pedido de A nunca toca o perfil de B", otherProfile.Inventory.Heroes[otherHero].GearUids.Weapon == nil)
end

-- =====================================================================
-- Reforge: custo, falha sem fundos, máximo, idempotência
-- =====================================================================
do
	local server, player, profile = boot()
	local uid = grantGear(server, player, "soulrend_halberd", "Code")
	profile.Currencies.Gold = 0
	profile.Currencies.MarketShards = 0

	local snapshot = currenciesCopy(profile)
	local broke = invoke(server, player, "ReforgeGear", { GearUid = uid, TxId = tx() })
	check("sem fundos: InsufficientFunds", broke.Ok == false and broke.Error == "InsufficientFunds")
	check(
		"sem fundos: nada mutado",
		profile.Inventory.Gear[uid].ReforgeLevel == 0 and sameCurrencies(snapshot, profile.Currencies)
	)

	-- Só Gold (sem Shards) também falha sem mutar.
	profile.Currencies.Gold = 1e6
	local snapshot2 = currenciesCopy(profile)
	local partial = invoke(server, player, "ReforgeGear", { GearUid = uid, TxId = tx() })
	check(
		"faltando Shards: recusa tudo-ou-nada",
		partial.Ok == false and partial.Error == "InsufficientFunds" and sameCurrencies(snapshot2, profile.Currencies)
	)

	profile.Currencies.Gold = 10000000
	profile.Currencies.MarketShards = 100000
	local startGold = profile.Currencies.Gold
	local startShards = profile.Currencies.MarketShards
	local expectedGold = 0
	local expectedShards = 0
	for level = 0, GameConstants.GearSystem.MaxReforge - 1 do
		local cost = GearCatalog.ReforgeCost(level)
		assert(cost ~= nil, "custo de Reforge ausente")
		expectedGold += cost[1].Amount
		expectedShards += cost[2].Amount
		local ok = invoke(server, player, "ReforgeGear", { GearUid = uid, TxId = tx() })
		check("reforge nível " .. level + 1, ok.Ok == true and ok.Data.Gear.ReforgeLevel == level + 1)
		check("Currencies na resposta", ok.Ok and ok.Data.Currencies.Gold == startGold - expectedGold)
	end
	check("gastou exatamente a soma dos custos (Gold)", profile.Currencies.Gold == startGold - expectedGold)
	check(
		"gastou exatamente a soma dos custos (Shards)",
		profile.Currencies.MarketShards == startShards - expectedShards
	)
	check("nível 10 atingido", profile.Inventory.Gear[uid].ReforgeLevel == 10)

	local atMax = currenciesCopy(profile)
	local over = invoke(server, player, "ReforgeGear", { GearUid = uid, TxId = tx() })
	check("acima do máximo: RequirementNotMet", over.Ok == false and over.Error == "RequirementNotMet")
	check(
		"acima do máximo: não cobra",
		sameCurrencies(atMax, profile.Currencies) and profile.Inventory.Gear[uid].ReforgeLevel == 10
	)
	check("flag Soulbound preservada", profile.Inventory.Gear[uid].IsSoulbound == true)

	-- Anti-dupe: mesmo TxId não cobra duas vezes.
	local fresh = grantGear(server, player, "ironbark_hauberk")
	local goldBefore = profile.Currencies.Gold
	local txId = tx()
	local one = invoke(server, player, "ReforgeGear", { GearUid = fresh, TxId = txId })
	local two = invoke(server, player, "ReforgeGear", { GearUid = fresh, TxId = txId })
	local costFirst = GearCatalog.ReforgeCost(0)
	assert(costFirst ~= nil, "custo de Reforge ausente")
	check(
		"TxId repetido: 1 só nível",
		one.Ok == true and two.Ok == true and profile.Inventory.Gear[fresh].ReforgeLevel == 1
	)
	check("TxId repetido: cobrou 1 vez", profile.Currencies.Gold == goldBefore - costFirst[1].Amount)

	-- Reforge sobe os stats efetivos do equipado.
	local heroUid = profile.Team.HeroUids[1]
	invoke(server, player, "EquipGear", { GearUid = uid, HeroUid = heroUid, TxId = tx() })
	local def = GearCatalog.ById["soulrend_halberd"]
	local mods10 = CombatMath.GearModifiers(def, 10, profile.Inventory.Gear[uid].Rolls)
	local mods0 = CombatMath.GearModifiers(def, 0, profile.Inventory.Gear[uid].Rolls)
	local total10, total0 = 0, 0
	for _, modifier in mods10 do
		total10 += modifier.Percent
	end
	for _, modifier in mods0 do
		total0 += modifier.Percent
	end
	check("Reforge 10 > Reforge 0 em bônus total", total10 > total0)
	check(
		"Gear desconhecido no Reforge = NotFound",
		invoke(server, player, "ReforgeGear", { GearUid = "g9999", TxId = tx() }).Error == "NotFound"
	)
end

-- =====================================================================
-- Crest: equipar, Reroll, Stat Lock, custo, cooldown, gamepass
-- =====================================================================
do
	local server, player, profile = boot()
	local heroA = profile.Team.HeroUids[1]
	local heroB = profile.Team.HeroUids[2]
	local rare = grantCrest(server, player, "bronze_sigil_crest")
	local epic = grantCrest(server, player, "silver_dragon_crest")
	local mythic = grantCrest(server, player, "golden_sun_crest")
	local TeamService = server.Services.TeamService

	local power0 = TeamService.GetTeamPower(player)
	local eq = invoke(server, player, "EquipCrest", { CrestUid = rare, HeroUid = heroA, TxId = tx() })
	check(
		"EquipCrest ok",
		eq.Ok == true
			and profile.Inventory.Heroes[heroA].CrestUid == rare
			and profile.Inventory.Crests[rare].EquippedTo == heroA
	)
	check("Crest aumenta o Power", TeamService.GetTeamPower(player) > power0)
	local steal = invoke(server, player, "EquipCrest", { CrestUid = rare, HeroUid = heroB, TxId = tx() })
	check(
		"mesmo Crest em 2 heróis é recusado",
		steal.Ok == false and steal.Error == "InvalidState" and profile.Inventory.Heroes[heroB].CrestUid == nil
	)
	local swap = invoke(server, player, "EquipCrest", { CrestUid = epic, HeroUid = heroA, TxId = tx() })
	check(
		"Crest novo substitui o anterior",
		swap.Ok == true
			and profile.Inventory.Crests[rare].EquippedTo == nil
			and profile.Inventory.Heroes[heroA].CrestUid == epic
	)
	local un = invoke(server, player, "UnequipCrest", { CrestUid = epic, TxId = tx() })
	check(
		"UnequipCrest ok",
		un.Ok == true
			and profile.Inventory.Heroes[heroA].CrestUid == nil
			and profile.Inventory.Crests[epic].EquippedTo == nil
	)
	check(
		"Crest inexistente",
		invoke(server, player, "EquipCrest", { CrestUid = "c9999", HeroUid = heroA, TxId = tx() }).Error == "NotFound"
	)

	-- Reroll com Stat Lock.
	profile.Currencies.Gold = 1000000
	profile.Currencies.MarketShards = 100000
	local crest = profile.Inventory.Crests[rare]
	local keep = { PassiveId = crest.Rolls[1].PassiveId, Percent = crest.Rolls[1].Percent }
	local def = CrestCatalog.ById["bronze_sigil_crest"]
	local goldBefore = profile.Currencies.Gold
	local expectedCost = CrestCatalog.RerollCost(def, 1, 0)
	local r = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = { 1 }, TxId = tx() })
	check("RerollCrest ok", r.Ok == true)
	check(
		"slot 1 travado mantém o Roll",
		crest.Rolls[1].PassiveId == keep.PassiveId and crest.Rolls[1].Percent == keep.Percent
	)
	check("slot 2 sem repetir PassiveId", crest.Rolls[2].PassiveId ~= crest.Rolls[1].PassiveId)
	check("RerollCount subiu", crest.RerollCount == 1)
	check("LockedSlots gravado", #crest.LockedSlots == 1 and crest.LockedSlots[1] == 1)
	check(
		"custo cobrado (1 trava)",
		expectedCost.Currency == "Gold" and profile.Currencies.Gold == goldBefore - expectedCost.Amount
	)
	check("resposta traz Currencies", r.Ok and r.Data.Currencies.Gold == profile.Currencies.Gold)

	-- Cooldown do servidor.
	local goldAfter = profile.Currencies.Gold
	local rapid = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = {}, TxId = tx() })
	check("cooldown: Cooldown", rapid.Ok == false and rapid.Error == "Cooldown")
	check("cooldown: não cobra nem muda", profile.Currencies.Gold == goldAfter and crest.RerollCount == 1)
	server.World.Step(GameConstants.CrestSystem.RerollCooldownSeconds + 0.5)
	local costSecond = CrestCatalog.RerollCost(def, 0, 1)
	local goldBeforeSecond = profile.Currencies.Gold
	local second = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = {}, TxId = tx() })
	check("depois do cooldown rola de novo", second.Ok == true and crest.RerollCount == 2)
	check(
		"custo cresce com RerollCount",
		costSecond.Amount > CrestCatalog.RerollCost(def, 0, 0).Amount
			and profile.Currencies.Gold == goldBeforeSecond - costSecond.Amount
	)

	-- Locks inválidos não cobram.
	server.World.Step(5)
	local snap = currenciesCopy(profile)
	for _, locks in { { 1, 2 }, { 3 }, { 4 } } do
		local bad = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = locks, TxId = tx() })
		check("lock inválido recusado", bad.Ok == false and bad.Error == "InvalidPayload")
		server.World.Step(0.5)
	end
	check("lock inválido não cobra", sameCurrencies(snap, profile.Currencies))
	local dup = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = { 1, 1 }, TxId = tx() })
	check("lock duplicado recusado pelo schema", dup.Ok == false)

	-- Sem fundos: nada muda.
	server.World.Step(5)
	profile.Currencies.Gold = 0
	local rollsBefore = {}
	for _, roll in crest.Rolls do
		table.insert(rollsBefore, roll.PassiveId .. ":" .. roll.Percent)
	end
	local countBefore = crest.RerollCount
	local poor = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = {}, TxId = tx() })
	check("sem fundos: InsufficientFunds", poor.Ok == false and poor.Error == "InsufficientFunds")
	local rollsAfter = {}
	for _, roll in crest.Rolls do
		table.insert(rollsAfter, roll.PassiveId .. ":" .. roll.Percent)
	end
	check(
		"sem fundos: rolls e contador intactos",
		table.concat(rollsBefore, ",") == table.concat(rollsAfter, ",") and crest.RerollCount == countBefore
	)

	-- Mesmo TxId não cobra duas vezes.
	server.World.Step(5)
	profile.Currencies.Gold = 1000000
	local txId = tx()
	local goldStart = profile.Currencies.Gold
	local a = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = { 2 }, TxId = txId })
	local b = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = { 2 }, TxId = txId })
	local c1 = CrestCatalog.RerollCost(def, 1, countBefore)
	check(
		"TxId repetido: 1 cobrança só",
		a.Ok == true
			and b.Ok == true
			and profile.Currencies.Gold == goldStart - c1.Amount
			and crest.RerollCount == countBefore + 1
	)

	-- Mythic: o Stat Lock vale em dezenas de rerolls e o custo cresce com as travas.
	local mythicCrest = profile.Inventory.Crests[mythic]
	local lockedSlots = { 1, 3 }
	local keep1 = mythicCrest.Rolls[1].PassiveId .. mythicCrest.Rolls[1].Percent
	local keep3 = mythicCrest.Rolls[3].PassiveId .. mythicCrest.Rolls[3].Percent
	local alwaysKept = true
	local alwaysUnique = true
	local changedFree = false
	local freeBefore = mythicCrest.Rolls[2].PassiveId .. mythicCrest.Rolls[2].Percent
	for _ = 1, 25 do
		server.World.Step(4)
		local res = invoke(server, player, "RerollCrest", { CrestUid = mythic, LockedSlots = lockedSlots, TxId = tx() })
		if res.Ok ~= true then
			alwaysKept = false
			break
		end
		alwaysKept = alwaysKept
			and (mythicCrest.Rolls[1].PassiveId .. mythicCrest.Rolls[1].Percent == keep1)
			and (mythicCrest.Rolls[3].PassiveId .. mythicCrest.Rolls[3].Percent == keep3)
		local seen: { [string]: boolean } = {}
		for _, roll in mythicCrest.Rolls do
			alwaysUnique = alwaysUnique and not seen[roll.PassiveId]
			seen[roll.PassiveId] = true
		end
		if mythicCrest.Rolls[2].PassiveId .. mythicCrest.Rolls[2].Percent ~= freeBefore then
			changedFree = true
		end
	end
	check("Stat Lock: slots travados nunca mudam em 25 rerolls", alwaysKept)
	check("Stat Lock: PassiveId nunca repete", alwaysUnique)
	check("slots livres mudam", changedFree)
	local mythicDef = CrestCatalog.ById["golden_sun_crest"]
	check(
		"custo cresce com travas (Mythic)",
		CrestCatalog.RerollCost(mythicDef, 2, 0).Amount > CrestCatalog.RerollCost(mythicDef, 1, 0).Amount
			and CrestCatalog.RerollCost(mythicDef, 1, 0).Amount > CrestCatalog.RerollCost(mythicDef, 0, 0).Amount
	)

	-- Gamepass InstantCrestRoll pula o cooldown (só no servidor).
	server.World.Step(5)
	local owns = true
	local patched = pcall(function()
		server.Services.MonetizationService.OwnsGamepass = function(_player: any, key: string): boolean
			return owns and key == "InstantCrestRoll"
		end
	end)
	if patched then
		local x = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = {}, TxId = tx() })
		local y = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = {}, TxId = tx() })
		check("InstantCrestRoll: rerolls em sequência", x.Ok == true and y.Ok == true)
		owns = false
		local z = invoke(server, player, "RerollCrest", { CrestUid = rare, LockedSlots = {}, TxId = tx() })
		check("sem a gamepass o cooldown volta", z.Ok == false and z.Error == "Cooldown")
	else
		check("MonetizationService é congelado (gamepass não testável no harness)", false)
	end
end

-- =====================================================================
-- Venda: equipado/Locked bloqueiam; ouro por raridade; tudo-ou-nada
-- =====================================================================
do
	local server, player, profile = boot()
	local heroA = profile.Team.HeroUids[1]
	local blade = grantGear(server, player, "ember_fang_blade") -- Epic
	local cloak = grantGear(server, player, "solar_phoenix_cloak") -- Mythic
	local katana = grantGear(server, player, "windcutter_katana") -- Legendary
	local rare = grantCrest(server, player, "bronze_sigil_crest")
	local mythicCrest = grantCrest(server, player, "golden_sun_crest")
	local spare = locked(server, player, function()
		return server.Services.EconomyService.CreateUnit(player, "Hero", HeroCatalog.Order[1], { Source = "Gacha" })
	end)

	invoke(server, player, "EquipGear", { GearUid = blade, HeroUid = heroA, TxId = tx() })
	invoke(server, player, "EquipCrest", { CrestUid = rare, HeroUid = heroA, TxId = tx() })

	local goldBefore = profile.Currencies.Gold
	local sellEquipped = invoke(server, player, "SellUnits", { Uids = { blade }, TxId = tx() })
	check(
		"Gear equipado não vende",
		sellEquipped.Ok == false and sellEquipped.Error == "Locked" and profile.Inventory.Gear[blade] ~= nil
	)
	local sellCrestEquipped = invoke(server, player, "SellUnits", { Uids = { rare }, TxId = tx() })
	check(
		"Crest equipado não vende",
		sellCrestEquipped.Ok == false and sellCrestEquipped.Error == "Locked" and profile.Inventory.Crests[rare] ~= nil
	)

	-- Locked via LockUnit (Gear e Crest).
	check(
		"LockUnit trava Gear",
		invoke(server, player, "LockUnit", { Uid = cloak, Locked = true }).Ok == true
			and profile.Inventory.Gear[cloak].Locked == true
	)
	check(
		"LockUnit trava Crest",
		invoke(server, player, "LockUnit", { Uid = mythicCrest, Locked = true }).Ok == true
			and profile.Inventory.Crests[mythicCrest].Locked == true
	)
	local sellLocked = invoke(server, player, "SellUnits", { Uids = { cloak }, TxId = tx() })
	check(
		"Gear Locked não vende",
		sellLocked.Ok == false and sellLocked.Error == "Locked" and profile.Inventory.Gear[cloak] ~= nil
	)
	local sellLockedCrest = invoke(server, player, "SellUnits", { Uids = { mythicCrest }, TxId = tx() })
	check("Crest Locked não vende", sellLockedCrest.Ok == false and profile.Inventory.Crests[mythicCrest] ~= nil)

	-- Tudo-ou-nada: um item vendável + um bloqueado = nada acontece.
	local mixedBad = invoke(server, player, "SellUnits", { Uids = { katana, blade }, TxId = tx() })
	check(
		"lista com item bloqueado: nada é vendido",
		mixedBad.Ok == false and profile.Inventory.Gear[katana] ~= nil and profile.Currencies.Gold == goldBefore
	)

	-- Venda válida: herói solto + gear + crest.
	invoke(server, player, "LockUnit", { Uid = cloak, Locked = false })
	invoke(server, player, "LockUnit", { Uid = mythicCrest, Locked = false })
	local heroDef = HeroCatalog.ById[HeroCatalog.Order[1]]
	local heroGold = (GameConstants.Rarity.SellGold :: any)[heroDef.Rarity] or 0
	local expected = heroGold
		+ GameConstants.GearSystem.SellGoldByRarity.Legendary
		+ GameConstants.GearSystem.SellGoldByRarity.Mythic
		+ GameConstants.CrestSystem.SellGoldByRarity.Mythic
	local goldPre = profile.Currencies.Gold
	local sold = invoke(server, player, "SellUnits", { Uids = { spare, katana, cloak, mythicCrest }, TxId = tx() })
	check("venda mista ok", sold.Ok == true)
	check("ouro = soma por raridade", sold.Ok and sold.Data.GoldGained == expected)
	check("ouro creditado", profile.Currencies.Gold == goldPre + expected)
	check(
		"itens removidos",
		profile.Inventory.Gear[katana] == nil
			and profile.Inventory.Gear[cloak] == nil
			and profile.Inventory.Crests[mythicCrest] == nil
			and profile.Inventory.Heroes[spare] == nil
	)
	check("equipados continuam", profile.Inventory.Gear[blade] ~= nil and profile.Inventory.Crests[rare] ~= nil)

	-- Depois de desequipar, vende.
	invoke(server, player, "UnequipGear", { GearUid = blade, TxId = tx() })
	local sellBlade = invoke(server, player, "SellUnits", { Uids = { blade }, TxId = tx() })
	check(
		"Gear solto vende por raridade Epic",
		sellBlade.Ok == true and sellBlade.Data.GoldGained == GameConstants.GearSystem.SellGoldByRarity.Epic
	)
	check("herói não fica com ponteiro órfão", profile.Inventory.Heroes[heroA].GearUids.Weapon == nil)
	check(
		"uid inexistente = NotFound",
		invoke(server, player, "SellUnits", { Uids = { "g9999" }, TxId = tx() }).Error == "NotFound"
	)
end

-- =====================================================================
-- QA Wave 1: herói equipado não vende, dono órfão é livre, capacidade BiggerBag
-- =====================================================================
do
	local server, player, profile = boot()
	local spare = locked(server, player, function()
		return server.Services.EconomyService.CreateUnit(player, "Hero", HeroCatalog.Order[1], { Source = "Gacha" })
	end)
	local gear = grantGear(server, player, "ember_fang_blade")
	local crest = grantCrest(server, player, "bronze_sigil_crest")
	invoke(server, player, "EquipGear", { GearUid = gear, HeroUid = spare, TxId = tx() })
	local sell = invoke(server, player, "SellUnits", { Uids = { spare }, TxId = tx() })
	check(
		"herói com Gear não vende",
		sell.Ok == false and sell.Error == "RequirementNotMet" and profile.Inventory.Heroes[spare] ~= nil
	)
	invoke(server, player, "UnequipGear", { GearUid = gear, TxId = tx() })
	invoke(server, player, "EquipCrest", { CrestUid = crest, HeroUid = spare, TxId = tx() })
	local sellCrest = invoke(server, player, "SellUnits", { Uids = { spare }, TxId = tx() })
	check("herói com Crest não vende", sellCrest.Ok == false and sellCrest.Error == "RequirementNotMet")
	invoke(server, player, "UnequipCrest", { CrestUid = crest, TxId = tx() })
	check(
		"sem equipamento o herói vende",
		invoke(server, player, "SellUnits", { Uids = { spare }, TxId = tx() }).Ok == true
	)

	-- Dono inexistente = livre.
	local heroA = profile.Team.HeroUids[1]
	profile.Inventory.Gear[gear].EquippedTo = "h9999"
	check(
		"Gear com dono órfão é equipável",
		invoke(server, player, "EquipGear", { GearUid = gear, HeroUid = heroA, TxId = tx() }).Ok == true
	)
	profile.Inventory.Crests[crest].EquippedTo = "h9999"
	check(
		"Crest com dono órfão é equipável",
		invoke(server, player, "EquipCrest", { CrestUid = crest, HeroUid = heroA, TxId = tx() }).Ok == true
	)
end

do
	local server, player, profile = boot()
	local template = grantGear(server, player, "ember_fang_blade")
	local base = GameConstants.Inventory.BaseGearCapacity
	local count = 0
	for _ in profile.Inventory.Gear do
		count += 1
	end
	for index = count + 1, base do
		profile.Inventory.Gear["fill" .. index] = profile.Inventory.Gear[template]
	end
	local function tryGrant(): any
		return locked(server, player, function()
			local u, e = server.Services.ProgressionService.GrantGear(player, "ember_fang_blade", "Raid")
			return { u, e }
		end)
	end
	check("sem BiggerBag: cheio na capacidade base", tryGrant()[2] == "InventoryFull")
	local patched = pcall(function()
		server.Services.MonetizationService.OwnsGamepass = function(_player: any, key: string): boolean
			return key == "BiggerBag"
		end
	end)
	check("MonetizationService permite patch no harness", patched)
	if patched then
		check("com BiggerBag: capacidade ampliada", tryGrant()[1] ~= nil)
	end
end

print(string.format("a3c_gear_progression: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("a3c_gear_progression falhou")
end
