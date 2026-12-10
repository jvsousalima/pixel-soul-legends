--!strict
--[[
	Simulador de batalhas fora do Studio, para calibrar números (não é um teste de aprovação).
	Rodar com: lune run tests/sim/battle_sim.luau

	Usa o CombatEngine REAL: gera uma cópia em build/sim/ só trocando serviços Roblox por stubs e o loop de
	5 Hz por passos manuais. Times e estágios vêm dos catálogos do jogo. Gear, pet, Team-Ups e bônus de
	Index não entram: o resultado é o piso de um jogador sem esses extras.
]]

local fs = require("@lune/fs")
local CombatMath = require("../../src/shared/Modules/CombatMath")
local EnemyCatalog = require("../../src/shared/Constants/EnemyCatalog")
local GameConstants = require("../../src/shared/Constants/GameConstants")
local HeroCatalog = require("../../src/shared/Constants/HeroCatalog")
local StageCatalog = require("../../src/shared/Constants/StageCatalog")

local RUNS = 40
local TICK = GameConstants.Combat.TickSeconds

local function loadEngine(): any
	local source = fs.readFile("src/server/Systems/CombatEngine.luau")
	local function swap(from: string, to: string)
		local first, last = string.find(source, from, 1, true)
		assert(first ~= nil and last ~= nil, "CombatEngine mudou; ajuste o simulador: " .. from)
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
		"(CombatEngine :: any).Step = function(id: string)\n	processBattle(battles[id])\nend\nreturn CombatEngine"
	)
	-- O Signal usa a biblioteca task (inexistente no Lune): a cópia importa a versão do Lune.
	swap("@game/ReplicatedStorage/Shared/Modules/Signal", "./Signal")
	source = string.gsub(source, "@game/ReplicatedStorage/Shared/", "../../src/shared/")
	source = [[local task = require("@lune/task")
local Random = { new = function(_seed: number): any
	return {
		NextNumber = function() return math.random() end,
		NextInteger = function(_: any, a: number, b: number) return math.random(a, b) end,
	}
end }
]] .. source
	if not fs.isDir("build") then
		fs.writeDir("build")
	end
	if not fs.isDir("build/sim") then
		fs.writeDir("build/sim")
	end
	fs.writeFile("build/sim/CombatEngine.luau", source)
	fs.writeFile(
		"build/sim/Signal.luau",
		'local task = require("@lune/task")\n' .. fs.readFile("src/shared/Modules/Signal.luau")
	)
	fs.writeFile(
		"build/sim/stubs.luau",
		[[local sink: { (player: any, packet: any) -> () } = {}
return {
	Sink = sink,
	NetworkService = { SendCombatTick = function(player, packet) sink[1](player, packet) end },
	DataService = { GetProfile = function() return nil end },
	MonetizationService = { GetMaxBattleSpeed = function() return 3 end },
}]]
	)
	return (require :: any)("../../build/sim/CombatEngine")
end

local Engine = loadEngine()
local stubs = (require :: any)("../../build/sim/stubs")

local function allies(heroIds: { string }, level: number): { any }
	local list = {}
	for slot, heroId in heroIds do
		local def = HeroCatalog.ById[heroId]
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
			Level = level,
			Stats = CombatMath.HeroStatsAt(def, level, 0, nil),
			Basic = def.Basic,
			Ultimate = def.Ultimate,
			Passive = def.Passive,
			Telegraph = nil,
		})
	end
	return list
end

local function waves(stageId: string): { { any } }
	local stage = StageCatalog.ById[stageId]
	local list = {}
	for _, wave in stage.Waves do
		local setups = {}
		for index, enemyId in wave.EnemyIds do
			local def = EnemyCatalog.ById[enemyId]
			local level = math.max(1, stage.EnemyLevel + wave.LevelOffset)
			table.insert(setups, {
				Slot = index,
				Kind = "Enemy",
				DefId = def.Id,
				Element = def.Element,
				Rarity = "Common",
				Role = def.Role,
				IsBoss = def.IsBoss,
				IsAwakened = false,
				IsShiny = false,
				Level = level,
				Stats = CombatMath.EnemyStatsAt(def, level),
				Basic = def.Basic,
				Ultimate = def.Ultimate,
				Passive = nil,
				Telegraph = def.TelegraphSkill,
			})
		end
		table.insert(list, setups)
	end
	return list
end

type Outcome = { Win: boolean, Seconds: number, BossSeconds: number, Telegraphs: number, Interrupts: number }

-- manual = Auto desligado: guarda as Ultimates e só usa as de Interrupt durante o telegraph (as demais, livres).
local function run(heroIds: { string }, level: number, stageId: string, speed: number, manual: boolean): Outcome
	local outcome: Outcome = { Win = false, Seconds = 0, BossSeconds = 0, Telegraphs = 0, Interrupts = 0 }
	local player: any = { UserId = math.random(1, 1e6) }
	local energy: { [number]: number } = {}
	local ended = false
	local ticks = 0
	local bossAt = -1
	local charging = false
	stubs.Sink[1] = function(_player: any, packet: any)
		for _, event in packet.Events do
			if event.Kind == "Energy" then
				energy[event.Slot] = event.Energy
			elseif event.Kind == "WaveStart" and event.Wave == event.TotalWaves then
				bossAt = ticks
			elseif event.Kind == "Telegraph" then
				outcome.Telegraphs += 1
				charging = true
			elseif event.Kind == "Interrupted" then
				outcome.Interrupts += 1
				charging = false
			end
		end
	end
	local id, code = Engine.CreateBattle(player, {
		StageId = stageId,
		ArenaThemeId = "",
		Allies = allies(heroIds, level),
		Waves = waves(stageId),
		Speed = speed,
		AutoBattle = not manual,
		IsEndless = false,
		DummyResetTicks = 0,
		Seed = math.random(1, 1e6),
	})
	assert(id ~= nil, code)
	local connection = Engine.BattleFinished:Connect(function(summary: any)
		outcome.Win = summary.Victory
		ended = true
	end)
	while not ended and ticks < 4000 do
		ticks += 1
		if manual then
			for slot, heroId in heroIds do
				local canInterrupt = HeroCatalog.ById[heroId].Ultimate.CanInterrupt
				if (energy[slot] or 0) >= 100 and (charging or not canInterrupt) then
					Engine.RequestUltimate(id, slot)
					if canInterrupt then
						charging = false
					end
				end
			end
		end
		Engine.Step(id)
	end
	connection:Disconnect()
	Engine.FinalizeBattle(id, {}, nil)
	outcome.Seconds = ticks * TICK
	outcome.BossSeconds = if bossAt >= 0 then (ticks - bossAt) * TICK else 0
	return outcome
end

local function report(label: string, heroIds: { string }, levels: { number }, stageId: string, manual: boolean)
	local stage = StageCatalog.ById[stageId]
	print(`\n{label} em {stageId} (inimigo nv {stage.EnemyLevel}) | {if manual then "manual" else "auto"}`)
	print("nível  vitória  duração  chefe(s)  telegraphs  interrupts  (1x)  | telegraphs a 2x")
	for _, level in levels do
		local wins, seconds, bossSeconds, telegraphs, interrupts, fast = 0, 0, 0, 0, 0, 0
		for _ = 1, RUNS do
			local result = run(heroIds, level, stageId, 1, manual)
			wins += if result.Win then 1 else 0
			seconds += result.Seconds
			bossSeconds += result.BossSeconds
			telegraphs += result.Telegraphs
			interrupts += result.Interrupts
			fast += run(heroIds, level, stageId, 2, manual).Telegraphs
		end
		print(
			string.format(
				"%5d  %6.0f%%  %6.1fs  %7.1f  %10.2f  %10.2f        | %.2f",
				level,
				wins / RUNS * 100,
				seconds / RUNS,
				bossSeconds / RUNS,
				telegraphs / RUNS,
				interrupts / RUNS,
				fast / RUNS
			)
		)
	end
end

local starter = GameConstants.Onboarding.StarterHeroIds
local starterPlus = { starter[1], starter[2], starter[3], "chrono_weaver" }
local epic = { "forge_warden", "thorn_automaton", "rune_tinkerer", "chrono_weaver" }
report("Time inicial (3 Comuns)", starter, { 1, 2, 3 }, "story_1_1", false)
report("Time inicial + 1 Raro", starterPlus, { 1, 2, 4, 6, 8 }, "story_1_5", false)
report("Time inicial (3 Comuns)", starter, { 8, 11, 14, 16, 18, 20 }, "story_1_10", true)
for _, manual in { false, true } do
	report("Time inicial + 1 Raro", starterPlus, { 5, 8, 11, 14, 17, 20, 25 }, "story_1_10", manual)
end
report("2 Raros + 2 Épicos", epic, { 15, 20, 25, 30 }, "story_3_10", true)
report("2 Raros + 2 Épicos", epic, { 30, 35, 40, 50 }, "story_5_10", true)
