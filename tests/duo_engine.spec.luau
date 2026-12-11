--!strict
--[[
	Testes do CombatEngine com Ultimates Combinadas (Duo) — Agente 3, Fase 3.5.
	Rodar com: lune run tests/duo_engine.spec.luau

	Usa o CombatEngine REAL: gera uma cópia em build/duo_engine/ trocando só os serviços do Roblox por stubs,
	o loop de 5 Hz por passos manuais e `Random` por um gerador determinístico (LCG). A cópia ganha dois
	ganchos de teste (Step e Peek); o arquivo original não é alterado.
]]

local fs = require("@lune/fs")
local CombatMath = require("../src/shared/Modules/CombatMath")
local GameConstants = require("../src/shared/Constants/GameConstants")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")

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

local OUT_DIR = "build/duo_engine"

local function loadEngine(): any
	local source = fs.readFile("src/server/Systems/CombatEngine.luau")
	local function swap(from: string, to: string)
		local first, last = string.find(source, from, 1, true)
		assert(first ~= nil and last ~= nil, "CombatEngine mudou; ajuste o spec: " .. from)
		source = string.sub(source, 1, first - 1) .. to .. string.sub(source, last + 1)
	end
	swap('game:GetService("Players")', "{ PlayerRemoving = { Connect = function() end } } :: any")
	swap('require("../ServiceTypes")', "nil")
	for _, service in { "NetworkService", "DataService", "MonetizationService" } do
		swap(`require("../Core/{service}") :: ServiceTypes.{service}Api`, `(require("./stubs") :: any).{service}`)
	end
	swap("	activeCount += 1\n	ensureLoop()", "	activeCount += 1")
	swap(
		"return CombatEngine",
		"(CombatEngine :: any).Step = function(id: string)\n	processBattle(battles[id])\nend\n"
			.. "(CombatEngine :: any).Peek = function(id: string)\n	return battles[id]\nend\nreturn CombatEngine"
	)
	swap("@game/ReplicatedStorage/Shared/Modules/Signal", "./Signal")
	source = string.gsub(source, "@game/ReplicatedStorage/Shared/", "../../src/shared/")
	source = [[local task = require("@lune/task")
local Random = {
	new = function(seed: number): any
		local state = math.floor(seed) % 2147483647
		if state <= 0 then
			state += 2147483646
		end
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
	end,
}
]] .. source
	if not fs.isDir("build") then
		fs.writeDir("build")
	end
	if not fs.isDir(OUT_DIR) then
		fs.writeDir(OUT_DIR)
	end
	fs.writeFile(OUT_DIR .. "/CombatEngine.luau", source)
	fs.writeFile(
		OUT_DIR .. "/Signal.luau",
		'local task = require("@lune/task")\n' .. fs.readFile("src/shared/Modules/Signal.luau")
	)
	fs.writeFile(
		OUT_DIR .. "/stubs.luau",
		[[local sink: { (player: any, packet: any) -> () } = {}
return {
	Sink = sink,
	NetworkService = { SendCombatTick = function(player, packet) sink[1](player, packet) end },
	DataService = { GetProfile = function() return nil end },
	MonetizationService = { GetMaxBattleSpeed = function() return 3 end },
}]]
	)
	return (require :: any)("../build/duo_engine/CombatEngine")
end

local Engine = loadEngine()
local stubs = (require :: any)("../build/duo_engine/stubs")

-- ---------------------------------------------------------------------
-- Montagem de batalhas controladas
-- ---------------------------------------------------------------------

local START_STEPS = 4
local ENEMY_SLOT = GameConstants.Team.FirstEnemySlot

local function allySetups(heroIds: { string }, speeds: { number }?): { any }
	local list = {}
	for slot, heroId in heroIds do
		local def = HeroCatalog.ById[heroId]
		local stats = table.clone(CombatMath.HeroStatsAt(def, 20, 0, nil))
		-- Velocidade 0: o herói não age sozinho; o teste controla a energia e quem age.
		stats.Speed = if speeds ~= nil and speeds[slot] ~= nil then speeds[slot] else 0
		stats.CritChance = 0.3
		table.insert(list, {
			Slot = slot,
			Kind = "Hero",
			DefId = def.Id,
			Element = def.Element,
			Rarity = def.Rarity,
			Role = def.Role,
			IsBoss = false,
			IsAwakened = false,
			IsShiny = false,
			Level = 20,
			Stats = stats,
			Basic = def.Basic,
			Ultimate = def.Ultimate,
			Passive = def.Passive,
			Telegraph = nil,
		})
	end
	return list
end

local function dummy(index: number, isBoss: boolean): any
	return {
		Slot = index,
		Kind = "Enemy",
		DefId = if isBoss then "test_boss" else "test_dummy",
		Element = "Fire",
		Rarity = "Common",
		Role = "Tank",
		IsBoss = isBoss,
		IsAwakened = false,
		IsShiny = false,
		Level = 20,
		Stats = { Attack = 1, Defense = 10, MaxHp = 1e7, Speed = 0, CritChance = 0, CritDamage = 0 },
		Basic = CombatMath.BasicSkill("test_basic", "Golpe", "Golpe de teste", "FrontEnemy", 0.1, nil),
		Ultimate = nil,
		Passive = nil,
		Telegraph = if isBoss
			then CombatMath.TelegraphSkill("test_telegraph", "Carga", "Ataque carregado", "AllAllies", 1, 100, nil)
			else nil,
	}
end

type Run = {
	Id: string,
	Events: { any },
	Battle: any,
	Player: any,
}

local playerCounter = 0

local function startRun(
	heroIds: { string },
	options: { Auto: boolean?, Boss: boolean?, Seed: number?, Speeds: { number }? }?
): Run
	playerCounter += 1
	local player: any = { UserId = playerCounter }
	local run: Run = { Id = "", Events = {}, Battle = nil, Player = player }
	stubs.Sink[1] = function(_player: any, packet: any)
		for _, event in packet.Events do
			table.insert(run.Events, event)
		end
	end
	local isBoss = options ~= nil and options.Boss == true
	local wave = if isBoss
		then { dummy(ENEMY_SLOT, true), dummy(ENEMY_SLOT + 1, false) }
		else { dummy(ENEMY_SLOT, false), dummy(ENEMY_SLOT + 1, false) }
	local id, code = Engine.CreateBattle(player, {
		StageId = "test",
		ArenaThemeId = "",
		Allies = allySetups(heroIds, if options ~= nil then options.Speeds else nil),
		Waves = { wave },
		Speed = 1,
		AutoBattle = options ~= nil and options.Auto == true,
		IsEndless = true,
		DummyResetTicks = 0,
		Seed = if options ~= nil and options.Seed ~= nil then options.Seed else 12345,
	})
	assert(id ~= nil, tostring(code))
	run.Id = id
	run.Battle = Engine.Peek(id)
	for _ = 1, START_STEPS do
		Engine.Step(id)
	end
	return run
end

local function step(run: Run, count: number?)
	for _ = 1, count or 1 do
		Engine.Step(run.Id)
	end
end

local function finish(run: Run)
	Engine.Stop(run.Id, "test")
end

local function countKind(events: { any }, kind: string): number
	local total = 0
	for _, event in events do
		if event.Kind == kind then
			total += 1
		end
	end
	return total
end

local function firstOf(events: { any }, kind: string): any
	for _, event in events do
		if event.Kind == kind then
			return event
		end
	end
	return nil
end

local function setEnergy(run: Run, slot: number, energy: number)
	run.Battle.Units[slot].Energy = energy
end

local function silence(run: Run, slot: number)
	run.Battle.Units[slot].Statuses.Silence =
		{ Effect = "Silence", TicksLeft = 500, Magnitude = 0, SourceAttack = 0, Pool = 0, Elapsed = 0 }
end

local function serialize(events: { any }): string
	local parts: { string } = {}
	for _, event in events do
		local keys: { string } = {}
		for key in event do
			table.insert(keys, key)
		end
		table.sort(keys)
		local fields: { string } = {}
		for _, key in keys do
			local value = event[key]
			if type(value) == "table" then
				value = "[" .. table.concat(value, ",") .. "]"
			end
			table.insert(fields, key .. "=" .. tostring(value))
		end
		table.insert(parts, table.concat(fields, ";"))
	end
	return table.concat(parts, "\n")
end

local STARTERS = { "cinder_apprentice", "brine_guardian" }

-- ---------------------------------------------------------------------
-- 1. Manual: dupla pronta dispara UM DuoUltimate, consome os dois, sem evento Ultimate
-- ---------------------------------------------------------------------

do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 95)
	check("manual: pedido enfileirado", Engine.RequestUltimate(run.Id, 1) == "Queued")
	check("manual: acionador duplicado", Engine.RequestUltimate(run.Id, 1) == "Duplicate")
	check("manual: parceiro reservado na fila = Duplicate", Engine.RequestUltimate(run.Id, 2) == "Duplicate")
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("manual: 1 evento DuoUltimate", countKind(run.Events, "DuoUltimate") == 1)
	check("manual: nenhum Ultimate solo", countKind(run.Events, "Ultimate") == 0)
	check(
		"manual: campos do evento",
		duo ~= nil and duo.DuoId == "steam_eruption" and duo.Source == 1 and duo.Partner == 2 and duo.Manual == true
	)
	check("manual: Targets = os 2 inimigos", duo ~= nil and #duo.Targets == 2)
	check("manual: energia dos DOIS zerada", run.Battle.Units[1].Energy == 0 and run.Battle.Units[2].Energy == 0)
	check("manual: eventos de energia dos dois", countKind(run.Events, "Energy") >= 2)
	check("manual: UltimatesUsed +1 por parceiro", run.Battle.UltimatesUsed == 2)
	local sources: { [number]: number } = {}
	for _, event in run.Events do
		if event.Kind == "Attack" then
			sources[event.Source] = (sources[event.Source] or 0) + 1
		end
	end
	check("manual: cada parceiro golpeia todos os inimigos", sources[1] == 2 and sources[2] == 2)
	check("manual: efeito extra aplicado (Burn)", countKind(run.Events, "StatusApplied") >= 2)
	check("manual: fila esvaziada", #run.Battle.ManualQueue == 0)
	check("manual: nova dupla sem energia = NoEnergy", Engine.RequestUltimate(run.Id, 1) == "NoEnergy")
	finish(run)
end

-- 1b. Dano de cada parceiro usa o próprio ATK (Blaze Snap bate mais que Torrent Guard no mesmo alvo).
do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	run.Battle.Units[1].Setup.Stats.CritChance = 0
	run.Battle.Units[2].Setup.Stats.CritChance = 0
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	local damageBySource: { [number]: number } = {}
	for _, event in run.Events do
		if event.Kind == "Attack" and event.Target == ENEMY_SLOT then
			damageBySource[event.Source] = event.Damage
		end
	end
	local attackA = run.Battle.Units[1].Setup.Stats.Attack
	local attackB = run.Battle.Units[2].Setup.Stats.Attack
	check(
		"ATK próprio: ordem dos ATKs coerente com o dano",
		(attackA > attackB) == (damageBySource[1] > damageBySource[2])
	)
	-- Cada parceiro golpeia UMA vez com PowerMultiplier = soma * bônus / 2 (o bônus vale no total).
	local DuoCatalog = require("../src/shared/Constants/DuoCatalog")
	local steamDef = DuoCatalog.ById.steam_eruption
	local enemy = run.Battle.Units[ENEMY_SLOT]
	local effectiveness = CombatMath.ElementMultiplier(run.Battle.Units[1].Setup.Element, enemy.Setup.Element)
	local effectivenessB = CombatMath.ElementMultiplier(run.Battle.Units[2].Setup.Element, enemy.Setup.Element)
	local expectedA = CombatMath.ComputeDamage(
		attackA,
		steamDef.PowerMultiplier,
		enemy.Setup.Stats.Defense,
		effectiveness,
		false,
		0,
		1
	)
	local expectedB = CombatMath.ComputeDamage(
		attackB,
		steamDef.PowerMultiplier,
		enemy.Setup.Stats.Defense,
		effectivenessB,
		false,
		0,
		1
	)
	check("dano exato do acionador (poder por golpe)", damageBySource[1] == expectedA)
	check("dano exato do parceiro (poder por golpe)", damageBySource[2] == expectedB)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 2. Energia insuficiente do parceiro, parceiro morto ou silenciado: cai na Ultimate solo
-- ---------------------------------------------------------------------

do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 89)
	check("parceiro 89: pedido aceito (solo)", Engine.RequestUltimate(run.Id, 1) == "Queued")
	step(run)
	check(
		"parceiro 89: Ultimate solo",
		countKind(run.Events, "Ultimate") == 1 and countKind(run.Events, "DuoUltimate") == 0
	)
	check(
		"parceiro 89: só o acionador gasta energia",
		run.Battle.Units[1].Energy == 0 and run.Battle.Units[2].Energy >= 89
	)
	check("parceiro 89: UltimatesUsed = 1", run.Battle.UltimatesUsed == 1)
	finish(run)
end

do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	silence(run, 2)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	check(
		"parceiro silenciado: solo",
		countKind(run.Events, "Ultimate") == 1 and countKind(run.Events, "DuoUltimate") == 0
	)
	finish(run)
end

do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	run.Battle.Units[2].Alive = false
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	check("parceiro morto: solo", countKind(run.Events, "Ultimate") == 1 and countKind(run.Events, "DuoUltimate") == 0)
	finish(run)
end

-- Parceiro morre ENTRE o pedido e a resolução: revalida e cai no solo.
do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	check("revalida: dupla enfileirada", Engine.RequestUltimate(run.Id, 1) == "Queued")
	check("revalida: o pedido reservou o parceiro", run.Battle.ManualQueue[1].PartnerSlot == 2)
	run.Battle.Units[2].Alive = false
	step(run)
	check(
		"revalida: cai na Ultimate solo",
		countKind(run.Events, "Ultimate") == 1 and countKind(run.Events, "DuoUltimate") == 0
	)
	finish(run)
end

-- Acionador silenciado: o pedido é bloqueado como antes.
do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	silence(run, 1)
	check("acionador silenciado: Blocked", Engine.RequestUltimate(run.Id, 1) == "Blocked")
	finish(run)
end

-- Quem já tem a Ultimate solo enfileirada não vira parceiro de outra dupla.
do
	local run = startRun({ "cinder_apprentice", "brine_guardian", "lumen_cadet" })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	setEnergy(run, 3, 100)
	-- Clique no 3 primeiro: Volt Ronin + Blaze Snap (plasma_cross) se Blaze estiver pronta... prioridade:
	-- Volt Ronin só tem plasma_cross, então reserva Blaze Snap.
	check("Volt Ronin aciona", Engine.RequestUltimate(run.Id, 3) == "Queued")
	check("plasma reservou o Blaze Snap", run.Battle.ManualQueue[1].PartnerSlot == 1)
	check("Blaze Snap reservado = Duplicate", Engine.RequestUltimate(run.Id, 1) == "Duplicate")
	check(
		"Torrent Guard sobra e vai solo",
		Engine.RequestUltimate(run.Id, 2) == "Queued" and run.Battle.ManualQueue[2].PartnerSlot == nil
	)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("plasma_cross saiu", duo ~= nil and duo.DuoId == "plasma_cross" and duo.Source == 3 and duo.Partner == 1)
	check("Torrent Guard soltou a solo", countKind(run.Events, "Ultimate") == 1)
	finish(run)
end

-- Prioridade do Blaze Snap: steam_eruption antes de plasma_cross.
do
	local run = startRun({ "cinder_apprentice", "brine_guardian", "lumen_cadet" })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	setEnergy(run, 3, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("prioridade: steam_eruption vence", duo ~= nil and duo.DuoId == "steam_eruption" and duo.Partner == 2)
	check("prioridade: Volt Ronin intacto", run.Battle.Units[3].Energy >= 100)
	finish(run)
end

-- Forma despertada conta como o herói base.
do
	local run = startRun({ "rune_tinkerer", "chrono_weaver" })
	run.Battle.Units[2].Setup.IsAwakened = true
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 90)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("despertado: moonrune_dome dispara", duo ~= nil and duo.DuoId == "moonrune_dome")
	finish(run)
end

-- ---------------------------------------------------------------------
-- 3. Interrupt: só a combinada MANUAL com CanInterrupt interrompe o chefe em telegraph
-- ---------------------------------------------------------------------

do
	local run = startRun(STARTERS, { Boss = true })
	local boss = run.Battle.Units[ENEMY_SLOT]
	boss.ChargeLeft = 5
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	check("interrupt manual: evento Interrupted", countKind(run.Events, "Interrupted") == 1)
	check("interrupt manual: carga cancelada", boss.ChargeLeft == 0)
	check("interrupt manual: InterruptsLanded = 1", run.Battle.InterruptsLanded == 1)
	check("interrupt manual: chefe atordoado", boss.Statuses.Stun ~= nil)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("interrupt manual: Manual = true", duo ~= nil and duo.Manual == true)
	finish(run)
end

-- Dano com Interrupt é maior que sem Interrupt (+InterruptDamageBonus nas duas batidas).
do
	local function bossDamage(charging: boolean): number
		local run = startRun(STARTERS, { Boss = true })
		for _, slot in { 1, 2 } do
			run.Battle.Units[slot].Setup.Stats.CritChance = 0
		end
		if charging then
			run.Battle.Units[ENEMY_SLOT].ChargeLeft = 5
		end
		setEnergy(run, 1, 100)
		setEnergy(run, 2, 100)
		Engine.RequestUltimate(run.Id, 1)
		step(run)
		local total = 0
		for _, event in run.Events do
			if event.Kind == "Attack" and event.Target == ENEMY_SLOT then
				total += event.Damage
			end
		end
		finish(run)
		return total
	end
	local plain = bossDamage(false)
	local interrupting = bossDamage(true)
	check(
		"interrupt manual: bônus de dano aplicado",
		interrupting > plain * (1 + GameConstants.Combat.InterruptDamageBonus) * 0.95
	)
end

-- Dupla sem CanInterrupt (cura) não interrompe nem no manual.
do
	local run = startRun({ "rune_tinkerer", "chrono_weaver" }, { Boss = true })
	local boss = run.Battle.Units[ENEMY_SLOT]
	boss.ChargeLeft = 5
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	check("dome manual: não interrompe", countKind(run.Events, "Interrupted") == 0 and boss.ChargeLeft > 0)
	check("dome manual: DuoUltimate emitido", countKind(run.Events, "DuoUltimate") == 1)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 4. Auto: dispara a combinada (Manual=false), com prioridade, sem interromper
-- ---------------------------------------------------------------------

do
	local run = startRun(STARTERS, { Auto = true, Boss = true, Speeds = { 600, 0 } })
	local boss = run.Battle.Units[ENEMY_SLOT]
	boss.ChargeLeft = 50
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 95)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("auto: DuoUltimate com Manual = false", duo ~= nil and duo.Manual == false and duo.DuoId == "steam_eruption")
	check("auto: sem Ultimate solo", countKind(run.Events, "Ultimate") == 0)
	check("auto: NÃO interrompe o chefe", countKind(run.Events, "Interrupted") == 0 and boss.ChargeLeft > 0)
	check("auto: InterruptsLanded = 0", run.Battle.InterruptsLanded == 0)
	check("auto: energia dos dois consumida", run.Battle.Units[1].Energy < 100 and run.Battle.Units[2].Energy < 95)
	finish(run)
end

do
	-- Parceiro sem energia suficiente no Auto: Ultimate solo normal.
	local run = startRun(STARTERS, { Auto = true, Speeds = { 600, 0 } })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 50)
	step(run)
	check(
		"auto: sem dupla pronta, solo",
		countKind(run.Events, "Ultimate") == 1 and countKind(run.Events, "DuoUltimate") == 0
	)
	finish(run)
end

do
	-- Auto prioriza a dupla sobre a solo mesmo quando o acionador poderia soltar a solo.
	local run = startRun({ "astral_arbiter", "void_chronarch" }, { Auto = true, Speeds = { 600, 0 } })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check(
		"auto: Eclipse Judgement tem prioridade sobre a solo",
		duo ~= nil and duo.DuoId == "eclipse_judgement" and countKind(run.Events, "Ultimate") == 0
	)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 5. Efeitos benéficos em habilidade hostil recaem sobre os aliados (Shade Tamer) e Dome cura/reforça
-- ---------------------------------------------------------------------

do
	local run = startRun({ "shade_tamer", "brine_guardian" })
	setEnergy(run, 1, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	check(
		"shade_tamer: AttackUp/DefenseUp nos aliados",
		run.Battle.Units[2].Statuses.AttackUp ~= nil and run.Battle.Units[2].Statuses.DefenseUp ~= nil
	)
	check("shade_tamer: buffs nele mesmo", run.Battle.Units[1].Statuses.AttackUp ~= nil)
	check(
		"shade_tamer: inimigos sem buffs",
		run.Battle.Units[ENEMY_SLOT].Statuses.AttackUp == nil and run.Battle.Units[ENEMY_SLOT].Statuses.DefenseUp == nil
	)
	check("shade_tamer: dano nos inimigos", countKind(run.Events, "Attack") == 2)
	finish(run)
end

do
	local run = startRun({ "rune_tinkerer", "chrono_weaver" })
	run.Battle.Units[2].Hp = run.Battle.Units[2].MaxHp * 0.5
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	check(
		"dome: cura o aliado ferido",
		countKind(run.Events, "Heal") >= 1 and run.Battle.Units[2].Hp > run.Battle.Units[2].MaxHp * 0.5
	)
	check(
		"dome: buffs na equipe",
		run.Battle.Units[1].Statuses.AttackUp ~= nil and run.Battle.Units[2].Statuses.DefenseUp ~= nil
	)
	check("dome: não causa dano", countKind(run.Events, "Attack") == 0)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 6. Determinismo: mesma seed e mesmos pedidos = mesmo log de eventos
-- ---------------------------------------------------------------------

local function scripted(seed: number): string
	local run = startRun(
		{ "cinder_apprentice", "brine_guardian", "lumen_cadet", "chrono_weaver" },
		{ Auto = true, Boss = true, Seed = seed, Speeds = { 120, 110, 130, 100 } }
	)
	for index = 1, 80 do
		if index == 20 then
			run.Battle.Auto = false
			setEnergy(run, 1, 100)
			setEnergy(run, 2, 100)
			Engine.RequestUltimate(run.Id, 1)
		elseif index == 22 then
			run.Battle.Auto = true
		end
		step(run)
	end
	local log = serialize(run.Events)
	finish(run)
	return log
end

local logA = scripted(777)
local logB = scripted(777)
local logC = scripted(4242)
check("determinismo: log não vazio", #logA > 0 and string.find(logA, "DuoUltimate", 1, true) ~= nil)
check("determinismo: mesma seed = mesmo log", logA == logB)
check("determinismo: seed diferente = log diferente", logA ~= logC)

-- ---------------------------------------------------------------------
-- 7. Eventos compactos e fila segura
-- ---------------------------------------------------------------------

do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	local fields = 0
	for _ in duo do
		fields += 1
	end
	check("evento compacto: 6 campos", fields == 6)
	check("slot inválido", Engine.RequestUltimate(run.Id, 9) == "InvalidSlot")
	check("batalha inexistente", Engine.RequestUltimate("nao_existe", 1) == "NoBattle")
	finish(run)
end

-- ---------------------------------------------------------------------
-- 8. Clique no PARCEIRO (energia 90-99%): enfileira para o acionador e não é sinal de abuso
--    (o ModeManager só penaliza "NoEnergy" e "InvalidSlot")
-- ---------------------------------------------------------------------

local function isAbuseSignal(result: string): boolean
	return result == "NoEnergy" or result == "InvalidSlot"
end

for _, partnerEnergy in { 90, 95, 99 } do
	local run = startRun(STARTERS)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, partnerEnergy)
	local result = Engine.RequestUltimate(run.Id, 2)
	check(`parceiro {partnerEnergy}%: Queued sem abuso`, result == "Queued" and not isAbuseSignal(result))
	local request = run.Battle.ManualQueue[1]
	check(
		`parceiro {partnerEnergy}%: pedido vai para o acionador`,
		request ~= nil and request.Slot == 1 and request.PartnerSlot == 2
	)
	check(`parceiro {partnerEnergy}%: acionador já reservado`, Engine.RequestUltimate(run.Id, 1) == "Duplicate")
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check(
		`parceiro {partnerEnergy}%: dupla dispara (Source = acionador)`,
		duo ~= nil and duo.Source == 1 and duo.Partner == 2 and duo.Manual == true
	)
	check(
		`parceiro {partnerEnergy}%: energia dos dois zerada`,
		run.Battle.Units[1].Energy == 0 and run.Battle.Units[2].Energy == 0
	)
	finish(run)
end

do
	-- Sem acionador de energia cheia, ou parceiro abaixo de 90%: continua NoEnergy.
	local run = startRun(STARTERS)
	setEnergy(run, 1, 99)
	setEnergy(run, 2, 95)
	check("parceiro 95% sem acionador cheio: NoEnergy", Engine.RequestUltimate(run.Id, 2) == "NoEnergy")
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 89)
	check("parceiro 89%: NoEnergy", Engine.RequestUltimate(run.Id, 2) == "NoEnergy")
	check("nada enfileirado", #run.Battle.ManualQueue == 0)
	finish(run)
end

do
	-- Parceiro silenciado/atordoado/congelado não é acionável como parceiro.
	for _, effect in { "Silence", "Stun", "Freeze" } do
		local run = startRun(STARTERS)
		setEnergy(run, 1, 100)
		setEnergy(run, 2, 95)
		run.Battle.Units[2].Statuses[effect] =
			{ Effect = effect, TicksLeft = 500, Magnitude = 0, SourceAttack = 0, Pool = 0, Elapsed = 0 }
		check(`parceiro com {effect}: clique nele não enfileira`, Engine.RequestUltimate(run.Id, 2) ~= "Queued")
		check(
			`parceiro com {effect}: acionador cai na solo`,
			Engine.RequestUltimate(run.Id, 1) == "Queued" and run.Battle.ManualQueue[1].PartnerSlot == nil
		)
		step(run)
		check(
			`parceiro com {effect}: Ultimate solo`,
			countKind(run.Events, "Ultimate") == 1 and countKind(run.Events, "DuoUltimate") == 0
		)
		finish(run)
	end
	for _, effect in { "Stun", "Freeze" } do
		local run = startRun(STARTERS)
		setEnergy(run, 1, 100)
		setEnergy(run, 2, 100)
		run.Battle.Units[1].Statuses[effect] =
			{ Effect = effect, TicksLeft = 500, Magnitude = 0, SourceAttack = 0, Pool = 0, Elapsed = 0 }
		check(`acionador com {effect}: Blocked`, Engine.RequestUltimate(run.Id, 1) == "Blocked")
		finish(run)
	end
end

-- ---------------------------------------------------------------------
-- 9. Chefe em telegraph: a dupla que NÃO interrompe não substitui a solo que interrompe
-- ---------------------------------------------------------------------

do
	-- Chrono Weaver (solo interrompe) + Rune Shaman (solo não): clicar no Chrono = solo + Interrupt.
	local run = startRun({ "rune_tinkerer", "chrono_weaver" }, { Boss = true })
	local boss = run.Battle.Units[ENEMY_SLOT]
	boss.ChargeLeft = 5
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	check("telegraph: clique no Chrono enfileira", Engine.RequestUltimate(run.Id, 2) == "Queued")
	check(
		"telegraph: Chrono vai SOLO",
		run.Battle.ManualQueue[1].Slot == 2 and run.Battle.ManualQueue[1].PartnerSlot == nil
	)
	step(run)
	check(
		"telegraph: solo do Chrono interrompe",
		countKind(run.Events, "Interrupted") == 1 and countKind(run.Events, "DuoUltimate") == 0
	)
	finish(run)
end

do
	-- Clicar no Rune Shaman (solo não interrompe, dupla também não): a dupla vale.
	local run = startRun({ "rune_tinkerer", "chrono_weaver" }, { Boss = true })
	run.Battle.Units[ENEMY_SLOT].ChargeLeft = 5
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 95)
	check(
		"telegraph: Rune aciona a dupla (nenhuma solo interrompe pelo Rune)",
		Engine.RequestUltimate(run.Id, 1) == "Queued"
	)
	check(
		"telegraph: Chrono SOLO interrompe, mas o acionador é o Rune: dupla",
		run.Battle.ManualQueue[1].PartnerSlot == 2
	)
	finish(run)
end

do
	-- Clique no parceiro (Rune 95) com Chrono cheio e chefe carregando: a dupla perderia o Interrupt do
	-- Chrono, então não vale; resposta Blocked (cenário legítimo, não é abuso).
	local run = startRun({ "rune_tinkerer", "chrono_weaver" }, { Boss = true })
	run.Battle.Units[ENEMY_SLOT].ChargeLeft = 5
	setEnergy(run, 1, 95)
	setEnergy(run, 2, 100)
	local result = Engine.RequestUltimate(run.Id, 1)
	check("telegraph: parceiro que trocaria o Interrupt = Blocked", result == "Blocked" and not isAbuseSignal(result))
	check("telegraph: nada enfileirado", #run.Battle.ManualQueue == 0)
	-- Sem chefe carregando a mesma jogada vale.
	run.Battle.Units[ENEMY_SLOT].ChargeLeft = 0
	check(
		"sem telegraph: o mesmo clique enfileira a dupla",
		Engine.RequestUltimate(run.Id, 1) == "Queued" and run.Battle.ManualQueue[1].Slot == 2
	)
	finish(run)
end

do
	-- Dupla que interrompe com solo que não interrompe: a dupla vale (Molten Aegis).
	local run = startRun({ "forge_warden", "aurum_sentinel" }, { Boss = true })
	local boss = run.Battle.Units[ENEMY_SLOT]
	boss.ChargeLeft = 5
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	Engine.RequestUltimate(run.Id, 1)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check(
		"telegraph: dupla que interrompe vale",
		duo ~= nil and duo.DuoId == "molten_aegis" and countKind(run.Events, "Interrupted") == 1
	)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 10. Duas duplas no mesmo tick (fila e Auto)
-- ---------------------------------------------------------------------

local FOUR = { "cinder_apprentice", "brine_guardian", "astral_arbiter", "void_chronarch" }

do
	local run = startRun(FOUR)
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 95)
	setEnergy(run, 3, 100)
	setEnergy(run, 4, 95)
	check("2 duplas: 1ª na fila", Engine.RequestUltimate(run.Id, 1) == "Queued")
	check("2 duplas: 2ª na fila", Engine.RequestUltimate(run.Id, 3) == "Queued")
	step(run)
	local ids: { string } = {}
	for _, event in run.Events do
		if event.Kind == "DuoUltimate" then
			table.insert(ids, event.DuoId)
		end
	end
	check("2 duplas (manual): ambas no mesmo tick", table.concat(ids, ",") == "steam_eruption,eclipse_judgement")
	check(
		"2 duplas (manual): 4 energias zeradas",
		run.Battle.Units[1].Energy
				+ run.Battle.Units[2].Energy
				+ run.Battle.Units[3].Energy
				+ run.Battle.Units[4].Energy
			== 0
	)
	check("2 duplas (manual): UltimatesUsed = 4", run.Battle.UltimatesUsed == 4)
	finish(run)
end

do
	local run = startRun(FOUR, { Auto = true, Speeds = { 600, 0, 600, 0 } })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 95)
	setEnergy(run, 3, 100)
	setEnergy(run, 4, 95)
	step(run)
	check(
		"2 duplas (auto): ambas no mesmo tick",
		countKind(run.Events, "DuoUltimate") == 2 and countKind(run.Events, "Ultimate") == 0
	)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 11. Re-resolução da fila (B1) e fim de onda no meio da fila (B2)
-- ---------------------------------------------------------------------

do
	-- Parceiro original fica inapto: re-resolve com OUTRO parceiro (Blaze Snap passa a plasma_cross com o Volt Ronin).
	local run = startRun({ "cinder_apprentice", "brine_guardian", "lumen_cadet" })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	setEnergy(run, 3, 100)
	check(
		"re-resolução: steam enfileirada",
		Engine.RequestUltimate(run.Id, 1) == "Queued" and run.Battle.ManualQueue[1].PartnerSlot == 2
	)
	silence(run, 2)
	step(run)
	local duo = firstOf(run.Events, "DuoUltimate")
	check("re-resolução: parceiro diferente", duo ~= nil and duo.DuoId == "plasma_cross" and duo.Partner == 3)
	finish(run)
end

do
	-- Não rouba herói que tem pedido próprio na fila: Volt Ronin (3) está na fila; o Blaze Snap, sem o
	-- Torrent Guard, cai na solo em vez de pegar o Volt Ronin.
	local run = startRun({ "cinder_apprentice", "brine_guardian", "lumen_cadet" })
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	setEnergy(run, 3, 100)
	check("reserva: steam na fila", Engine.RequestUltimate(run.Id, 1) == "Queued")
	check(
		"reserva: Volt Ronin com pedido próprio",
		Engine.RequestUltimate(run.Id, 3) == "Queued" and run.Battle.ManualQueue[2].PartnerSlot == nil
	)
	silence(run, 2)
	step(run)
	check("reserva: sem dupla", countKind(run.Events, "DuoUltimate") == 0)
	check("reserva: as duas solo saem", countKind(run.Events, "Ultimate") == 2)
	finish(run)
end

do
	-- Fim de onda no meio da fila: o primeiro pedido mata todos os inimigos, o segundo é descartado sem gastar energia.
	local run = startRun(FOUR)
	for _, enemy in run.Battle.Enemies do
		enemy.Hp = 1
	end
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 95)
	setEnergy(run, 3, 100)
	setEnergy(run, 4, 95)
	Engine.RequestUltimate(run.Id, 1)
	Engine.RequestUltimate(run.Id, 3)
	step(run)
	check("fim de onda: só a primeira dupla sai", countKind(run.Events, "DuoUltimate") == 1)
	check(
		"fim de onda: energia da segunda dupla preservada",
		run.Battle.Units[3].Energy >= 100 and run.Battle.Units[4].Energy >= 95
	)
	finish(run)
end

do
	-- Sem inimigos vivos: o pedido é descartado e a energia fica intacta.
	local run = startRun(STARTERS)
	for _, enemy in run.Battle.Enemies do
		enemy.Alive = false
		enemy.Hp = 0
	end
	setEnergy(run, 1, 100)
	setEnergy(run, 2, 100)
	check("sem alvos: pedido aceito", Engine.RequestUltimate(run.Id, 1) == "Queued")
	step(run)
	check(
		"sem alvos: nenhum evento de Ultimate",
		countKind(run.Events, "DuoUltimate") == 0 and countKind(run.Events, "Ultimate") == 0
	)
	check("sem alvos: energia intacta", run.Battle.Units[1].Energy == 100 and run.Battle.Units[2].Energy == 100)
	finish(run)
end

-- ---------------------------------------------------------------------
-- 12. Preview (DuoCatalog) vs servidor: todas as combinações de energia nas duplas do catálogo real
-- ---------------------------------------------------------------------

do
	local DuoCatalog = require("../src/shared/Constants/DuoCatalog")
	local energies = { 100, 95, 90, 89, 50 }
	local mismatches = 0
	local combos = 0
	for _, def in DuoCatalog.All do
		local run = startRun({ def.HeroIds[1], def.HeroIds[2] }, { Boss = true })
		for _, charging in { false, true } do
			for _, energyA in energies do
				for _, energyB in energies do
					for _, clicked in { 1, 2 } do
						combos += 1
						run.Battle.ManualQueue = {}
						run.Battle.Units[ENEMY_SLOT].ChargeLeft = if charging then 5 else 0
						setEnergy(run, 1, energyA)
						setEnergy(run, 2, energyB)
						local members: { any } = {
							{ Slot = 1, HeroId = def.HeroIds[1], Alive = true, Energy = energyA, CanAct = true },
							{ Slot = 2, HeroId = def.HeroIds[2], Alive = true, Energy = energyB, CanAct = true },
						}
						local solo: { [number]: boolean } = {}
						for slot, heroId in def.HeroIds do
							local ultimate = HeroCatalog.ById[heroId].Ultimate
							solo[slot] = ultimate.CanInterrupt and ultimate.Target == "AllEnemies"
						end
						local previewDuo, activator, partner =
							DuoCatalog.Preview(clicked, members, { BossCharging = charging, SoloInterrupts = solo })
						local result = Engine.RequestUltimate(run.Id, clicked)
						local request = run.Battle.ManualQueue[1]
						local clickedEnergy = if clicked == 1 then energyA else energyB
						local ok: boolean
						if previewDuo ~= nil then
							ok = result == "Queued"
								and request ~= nil
								and request.Slot == activator
								and request.PartnerSlot == partner
						elseif clickedEnergy >= 100 then
							ok = result == "Queued"
								and request ~= nil
								and request.Slot == clicked
								and request.PartnerSlot == nil
						else
							ok = (result == "NoEnergy" or result == "Blocked") and request == nil
						end
						if not ok then
							mismatches += 1
							print(
								`  divergência {def.Id} cobrando={charging} A={energyA} B={energyB} clique={clicked} -> {result}`
							)
						end
					end
				end
			end
		end
		finish(run)
	end
	check(`Preview x servidor: {combos} combinações sem divergência`, mismatches == 0)
end

print(`duo_engine: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes do CombatEngine (Duo) falharam")
end
