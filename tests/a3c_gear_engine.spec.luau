--!strict
--[[
	Testes das passivas de Gear no CombatEngine REAL (Agente 3, ETAPA 2).
	Rodar com: lune run tests/a3c_gear_engine.spec.luau

	Mesma técnica do duo_engine: copia o CombatEngine para build/gear_engine/ trocando só os serviços do
	Roblox por stubs, o loop de 5 Hz por passos manuais e `Random` por um LCG determinístico.
]]

local fs = require("@lune/fs")
local CombatMath = require("../src/shared/Modules/CombatMath")
local GameConstants = require("../src/shared/Constants/GameConstants")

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

local OUT_DIR = "build/gear_engine"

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
	return (require :: any)("../build/gear_engine/CombatEngine")
end

local Engine = loadEngine()
local stubs = (require :: any)("../build/gear_engine/stubs")

local START_STEPS = 4
local ENEMY_SLOT = GameConstants.Team.FirstEnemySlot

type HeroSpec = {
	Hp: number?,
	Attack: number?,
	Speed: number?,
	CritChance: number?,
	Effects: { CombatMath.GearEffectResolved }?,
}

local function hero(slot: number, spec: HeroSpec): any
	return {
		Slot = slot,
		Kind = "Hero",
		DefId = "test_hero_" .. slot,
		Element = "Water",
		Rarity = "Epic",
		Role = "DPS",
		IsBoss = false,
		IsAwakened = false,
		IsShiny = false,
		Level = 20,
		Stats = {
			Attack = spec.Attack or 100,
			Defense = 0,
			MaxHp = spec.Hp or 1000,
			Speed = spec.Speed or 0,
			CritChance = spec.CritChance or 0,
			CritDamage = 0.5,
		},
		Basic = CombatMath.BasicSkill("test_hero_basic", "Golpe", "Golpe de teste", "FrontEnemy", 1, nil),
		Ultimate = nil,
		Passive = nil,
		Telegraph = nil,
		GearEffects = spec.Effects,
	}
end

type EnemySpec = { Hp: number?, Attack: number?, Speed: number? }

local function enemy(index: number, spec: EnemySpec): any
	return {
		Slot = index,
		Kind = "Enemy",
		DefId = "test_dummy",
		Element = "Fire",
		Rarity = "Common",
		Role = "Tank",
		IsBoss = false,
		IsAwakened = false,
		IsShiny = false,
		Level = 20,
		Stats = {
			Attack = spec.Attack or 1,
			Defense = 0,
			MaxHp = spec.Hp or 1e7,
			Speed = spec.Speed or 0,
			CritChance = 0,
			CritDamage = 0,
		},
		Basic = CombatMath.BasicSkill("test_basic", "Golpe", "Golpe de teste", "FrontEnemy", 1, nil),
		Ultimate = nil,
		Passive = nil,
		Telegraph = nil,
	}
end

type Run = { Id: string, Events: { any }, Battle: any }

local playerCounter = 0

local function startRun(heroes: { any }, enemies: { any }, seed: number?): Run
	playerCounter += 1
	local player: any = { UserId = playerCounter }
	local run: Run = { Id = "", Events = {}, Battle = nil }
	stubs.Sink[1] = function(_player: any, packet: any)
		for _, event in packet.Events do
			table.insert(run.Events, event)
		end
	end
	local id, code = Engine.CreateBattle(player, {
		StageId = "test",
		ArenaThemeId = "",
		Allies = heroes,
		Waves = { enemies },
		Speed = 1,
		AutoBattle = false,
		IsEndless = true,
		DummyResetTicks = 0,
		Seed = seed or 4242,
	})
	assert(id ~= nil, tostring(code))
	run.Id = id
	run.Battle = Engine.Peek(id)
	for _ = 1, START_STEPS do
		Engine.Step(id)
	end
	return run
end

local function stepN(run: Run, count: number)
	for _ = 1, count do
		Engine.Step(run.Id)
	end
end

local function countWhere(run: Run, predicate: (any) -> boolean): number
	local count = 0
	for _, event in run.Events do
		if predicate(event) then
			count += 1
		end
	end
	return count
end

local function serialize(run: Run): string
	local parts: { string } = {}
	for _, event in run.Events do
		local keys: { string } = {}
		for key in event do
			table.insert(keys, key)
		end
		table.sort(keys)
		local fields: { string } = {}
		for _, key in keys do
			local value = event[key]
			if type(value) ~= "table" then
				table.insert(fields, key .. "=" .. tostring(value))
			end
		end
		table.insert(parts, table.concat(fields, ","))
	end
	return table.concat(parts, "|")
end

-- =====================================================================
-- Revive: 1x por batalha, 35% do HP
-- =====================================================================
do
	local killer = enemy(ENEMY_SLOT, { Attack = 1e6, Speed = 100 })
	local withRevive = startRun({ hero(1, { Hp = 1000, Effects = { { Kind = "Revive", Value = 0.35 } } }) }, { killer })
	stepN(withRevive, 80)
	local revives = countWhere(withRevive, function(event: any): boolean
		return event.Kind == "Heal" and event.Source == 1 and event.Target == 1
	end)
	local deaths = countWhere(withRevive, function(event: any): boolean
		return event.Kind == "Death" and event.Slot == 1
	end)
	check("Revive dispara exatamente 1 vez", revives == 1)
	check("herói morre depois do Revive (1 Death)", deaths == 1)
	local amount = 0
	for _, event in withRevive.Events do
		if event.Kind == "Heal" and event.Source == 1 then
			amount = event.Amount
		end
	end
	check("Revive devolve 35% do HP máx.", amount == 350)

	-- Ordem: golpe, Heal (revive), golpe, Death.
	local sequence: { string } = {}
	for _, event in withRevive.Events do
		if event.Kind == "Attack" or event.Kind == "Heal" or event.Kind == "Death" then
			table.insert(sequence, event.Kind)
		end
	end
	check("ordem Attack > Heal > Attack > Death", table.concat(sequence, ",") == "Attack,Heal,Attack,Death")

	local control = startRun({ hero(1, { Hp = 1000 }) }, { enemy(ENEMY_SLOT, { Attack = 1e6, Speed = 100 }) })
	stepN(control, 80)
	check("sem Gear: morre direto, sem Heal", countWhere(control, function(event: any): boolean
		return event.Kind == "Heal"
	end) == 0 and countWhere(control, function(event: any): boolean
		return event.Kind == "Death"
	end) == 1)

	-- O escudo/Revive não vazam para o inimigo e o estado do Revive é por batalha.
	local second = startRun(
		{ hero(1, { Hp = 1000, Effects = { { Kind = "Revive", Value = 0.35 } } }) },
		{ enemy(ENEMY_SLOT, { Attack = 1e6, Speed = 100 }) },
		777
	)
	stepN(second, 80)
	check("nova batalha tem seu próprio Revive", countWhere(second, function(event: any): boolean
		return event.Kind == "Heal" and event.Source == 1
	end) == 1)
end

-- =====================================================================
-- BurnAoe
-- =====================================================================
do
	local run = startRun(
		{ hero(1, { Attack = 200, Effects = { { Kind = "BurnAoe", Value = 0.5 } } }) },
		{ enemy(ENEMY_SLOT, { Hp = 100000 }), enemy(ENEMY_SLOT + 1, { Hp = 100000 }) }
	)
	local interval = CombatMath.Tuning.StatusIntervalTicks
	stepN(run, interval * 4)
	local ticks = countWhere(run, function(event: any): boolean
		return event.Kind == "StatusTick" and event.Effect == "Burn"
	end)
	check("BurnAoe: 4 pulsos x 2 inimigos", ticks == 8)
	local expected = math.floor(0.5 * 200)
	local allMatch = true
	for _, event in run.Events do
		if event.Kind == "StatusTick" and event.Effect == "Burn" and event.Amount ~= expected then
			allMatch = false
		end
	end
	check("BurnAoe: dano = Value x ATK", allMatch)
	local battle = run.Battle
	check(
		"BurnAoe: todos os inimigos perdem HP",
		battle.Units[ENEMY_SLOT].Hp < 100000 and battle.Units[ENEMY_SLOT + 1].Hp < 100000
	)
end

-- =====================================================================
-- StartShield
-- =====================================================================
do
	local run = startRun(
		{ hero(1, { Hp = 2000, Effects = { { Kind = "StartShield", Value = 0.15 } } }), hero(2, { Hp = 2000 }) },
		{ enemy(ENEMY_SLOT, {}) }
	)
	local shield = run.Battle.Units[1].Statuses.Shield
	check("StartShield: escudo = 15% do HP máx.", shield ~= nil and shield.Pool == 300)
	check("StartShield: só quem tem o Gear", run.Battle.Units[2].Statuses.Shield == nil)
	check("StartShield: evento StatusApplied", countWhere(run, function(event: any): boolean
		return event.Kind == "StatusApplied" and event.Effect == "Shield" and event.Target == 1
	end) == 1)

	-- O escudo absorve antes do HP.
	local tank = startRun(
		{ hero(1, { Hp = 2000, Effects = { { Kind = "StartShield", Value = 0.15 } } }) },
		{ enemy(ENEMY_SLOT, { Attack = 100, Speed = 100 }) }
	)
	stepN(tank, 6)
	local unit = tank.Battle.Units[1]
	check(
		"escudo absorveu o golpe antes do HP",
		unit.Hp == 2000 and unit.Statuses.Shield ~= nil and unit.Statuses.Shield.Pool < 300
	)
end

-- =====================================================================
-- Lifesteal
-- =====================================================================
do
	local run = startRun(
		{ hero(1, { Hp = 1000, Attack = 400, Speed = 100, Effects = { { Kind = "Lifesteal", Value = 0.25 } } }) },
		{ enemy(ENEMY_SLOT, { Hp = 1e6 }) }
	)
	run.Battle.Units[1].Hp = 400
	stepN(run, 30)
	local healed = countWhere(run, function(event: any): boolean
		return event.Kind == "Heal" and event.Source == 1 and event.Target == 1
	end)
	check("Lifesteal cura o portador", healed >= 1 and run.Battle.Units[1].Hp > 400)
	local ok = true
	for _, event in run.Events do
		if event.Kind == "Heal" and event.Source == 1 then
			-- 25% do dano do golpe anterior.
			ok = ok and event.Amount > 0
		end
	end
	check("Lifesteal só com Amount > 0", ok)
	check("Lifesteal nunca passa do HP máx.", run.Battle.Units[1].Hp <= 1000)

	local plain = startRun({ hero(1, { Hp = 1000, Attack = 400, Speed = 100 }) }, { enemy(ENEMY_SLOT, { Hp = 1e6 }) })
	plain.Battle.Units[1].Hp = 400
	stepN(plain, 30)
	check("sem Lifesteal não há Heal", countWhere(plain, function(event: any): boolean
		return event.Kind == "Heal"
	end) == 0)
end

-- =====================================================================
-- CritSurge
-- =====================================================================
do
	local function crits(effects: { CombatMath.GearEffectResolved }?): number
		local run = startRun(
			{ hero(1, { Attack = 100, Speed = 300, CritChance = 0, Effects = effects }) },
			{ enemy(ENEMY_SLOT, { Hp = 1e9 }) },
			99
		)
		stepN(run, 400)
		return countWhere(run, function(event: any): boolean
			return event.Kind == "Attack" and event.Source == 1 and event.IsCrit == true
		end)
	end
	check("sem CritSurge e CritChance 0: nenhum crítico", crits(nil) == 0)
	check("CritSurge 0.25 gera críticos", crits({ { Kind = "CritSurge", Value = 0.25 } }) >= 10)
end

-- =====================================================================
-- SpeedAura
-- =====================================================================
do
	local function attacksOfSlot2(aura: boolean): number
		local carrier: HeroSpec = { Speed = 100 }
		if aura then
			carrier.Effects = { { Kind = "SpeedAura", Value = 0.25 } }
		end
		local run = startRun({ hero(1, carrier), hero(2, { Speed = 100 }) }, { enemy(ENEMY_SLOT, { Hp = 1e9 }) }, 5)
		stepN(run, 200)
		return countWhere(run, function(event: any): boolean
			return event.Kind == "Attack" and event.Source == 2
		end)
	end
	local base = attacksOfSlot2(false)
	local boosted = attacksOfSlot2(true)
	check("SpeedAura acelera a equipe (+25% de Speed, no teto)", boosted >= math.floor(base * 1.2))
	check("sem aura, taxa de ataque base > 0", base > 0)
end

-- =====================================================================
-- Tetos de EQUIPE (vários portadores)
-- =====================================================================
do
	local function observerAttacks(auras: { number }): number
		local heroes: { any } = {}
		for index = 1, 3 do
			local aura = auras[index]
			local spec: HeroSpec = { Speed = 100 }
			if aura ~= nil then
				spec.Effects = { { Kind = "SpeedAura", Value = aura } }
			end
			table.insert(heroes, hero(index, spec))
		end
		table.insert(heroes, hero(4, { Speed = 100 }))
		local run = startRun(heroes, { enemy(ENEMY_SLOT, { Hp = 1e9 }) }, 8)
		stepN(run, 200)
		return countWhere(run, function(event: any): boolean
			return event.Kind == "Attack" and event.Source == 4
		end)
	end
	local cap = CombatMath.Tuning.GearEffectCaps.SpeedAura
	local stacked = observerAttacks({ 0.2, 0.2, 0.2 }) -- soma 0.6 > teto
	local single = observerAttacks({ cap })
	local none = observerAttacks({})
	check("SpeedAura de equipe limitada ao teto (3 portadores = 1 no teto)", stacked == single)
	check("SpeedAura no teto ainda acelera", single > none)

	local function burnTicks(values: { number }): { number }
		local heroes: { any } = {}
		for index, value in values do
			table.insert(heroes, hero(index, { Attack = 200, Effects = { { Kind = "BurnAoe", Value = value } } }))
		end
		local run = startRun(heroes, { enemy(ENEMY_SLOT, { Hp = 1e9 }) })
		stepN(run, CombatMath.Tuning.StatusIntervalTicks * 4)
		local amounts: { number } = {}
		for _, event in run.Events do
			if event.Kind == "StatusTick" and event.Effect == "Burn" then
				table.insert(amounts, event.Amount)
			end
		end
		return amounts
	end
	local capped = burnTicks({ 0.4, 0.4 }) -- total 0.8 > teto 0.5: escala 0.625 sobre 160
	check("BurnAoe: um único pulso por intervalo (4 pulsos)", #capped == 4)
	check("BurnAoe: total limitado ao teto", capped[1] == 100)
	local under = burnTicks({ 0.1, 0.1 })
	check("BurnAoe: abaixo do teto soma sem reduzir", #under == 4 and under[1] == 40)
end

-- =====================================================================
-- Sem Gear nada muda (nil == lista vazia) e a simulação é determinística
-- =====================================================================
do
	local function build(effects: { CombatMath.GearEffectResolved }?): Run
		local setupHero = hero(1, { Attack = 150, Speed = 120, CritChance = 0.3, Effects = effects })
		local second = hero(2, { Attack = 90, Speed = 100, CritChance = 0.2 })
		return startRun({ setupHero, second }, {
			enemy(ENEMY_SLOT, { Hp = 5000, Attack = 30, Speed = 110 }),
			enemy(ENEMY_SLOT + 1, { Hp = 5000, Attack = 30, Speed = 90 }),
		}, 31337)
	end
	-- O sink dos stubs é único: cada corrida é construída e simulada inteira antes da próxima.
	local a = build(nil)
	stepN(a, 300)
	local b = build({})
	stepN(b, 300)
	local c = build(nil)
	stepN(c, 300)
	check("nil == {} (mesma sequência de eventos)", serialize(a) == serialize(b))
	check("mesma seed, mesma simulação", serialize(a) == serialize(c))
	check("houve eventos", #a.Events > 20)
end

print(string.format("a3c_gear_engine: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("a3c_gear_engine falhou")
end
