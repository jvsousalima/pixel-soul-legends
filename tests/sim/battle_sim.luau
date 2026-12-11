--!strict
--[[
	Simulador de batalhas e calibração (Agente 3) — fora do Studio; NÃO é um teste de aprovação.
	Rodar com: lune run tests/sim/battle_sim.luau [-- seção ...]
	Seções: baseline, offline, campaign, interrupt, duo, secret (sem argumento roda todas).

	Usa o CombatEngine REAL: gera uma cópia em build/sim/ só trocando serviços Roblox por stubs, o loop de
	5 Hz por passos manuais, `Random` por um LCG determinístico (mesma seed = mesma batalha) e expondo
	ganchos de calibração (_G.SIM_COMBAT = cópia mutável de GameConstants.Combat; _G.SIM_STUN = passos de
	stun do Interrupt). O jogo NÃO é alterado: as propostas ficam em PROPOSAL e são aplicadas só aqui
	(escalando stats dos inimigos no setup e mexendo nas cópias mutáveis).

	Times e estágios vêm dos catálogos. Gear, pet, Team-Ups e bônus de Index não entram: o resultado é o
	piso de um jogador sem esses extras.
]]

local fs = require("@lune/fs")
local process = require("@lune/process")
local CombatMath = require("../../src/shared/Modules/CombatMath")
local DuoCatalog = require("../../src/shared/Constants/DuoCatalog")
local EnemyCatalog = require("../../src/shared/Constants/EnemyCatalog")
local GameConstants = require("../../src/shared/Constants/GameConstants")
local HeroCatalog = require("../../src/shared/Constants/HeroCatalog")
local StageCatalog = require("../../src/shared/Constants/StageCatalog")

local RUNS = 40
local TICK = GameConstants.Combat.TickSeconds

-- =====================================================================
-- Carga do engine real com stubs
-- =====================================================================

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
		"(CombatEngine :: any).Step = function(id: string)\n	processBattle(battles[id])\nend\n"
			.. "(CombatEngine :: any).Peek = function(id: string)\n	return battles[id]\nend\nreturn CombatEngine"
	)
	-- Ganchos de calibração (só nesta cópia).
	swap(
		"local COMBAT = GameConstants.Combat",
		"local COMBAT = table.clone(GameConstants.Combat);\n(_G :: any).SIM_COMBAT = COMBAT"
	)
	swap("local INTERRUPT_STUN_STEPS = 16", "local INTERRUPT_STUN_UNUSED = 16")
	source = string.gsub(source, "INTERRUPT_STUN_STEPS", "((_G :: any).SIM_STUN or 16)")
	-- O Signal usa a biblioteca task (inexistente no Lune): a cópia importa a versão do Lune.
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
-- selene: allow(global_usage)
local simCombat: any = (_G :: any).SIM_COMBAT
local DEFAULT_COMBAT = table.clone(GameConstants.Combat)

-- =====================================================================
-- Parâmetros: ATUAL (o que o jogo faz hoje) e PROPOSTA (aplicada só no simulador)
-- =====================================================================

export type Mods = {
	-- Multiplicadores sobre os stats dos inimigos (depois do EnemyStatsAt).
	BossHp: number?,
	BossAtk: number?,
	BossDef: number?,
	EnemyHp: number?, -- minions e brutes
	EnemyAtk: number?,
	-- Nível extra só do chefe (soma ao LevelOffset da onda).
	BossLevelBonus: number?,
	-- Poder do ataque carregado do chefe (padrão do catálogo: 2.5).
	TelegraphPower: number?,
	-- Interrupt.
	InterruptBonus: number?, -- GameConstants.Combat.InterruptDamageBonus (0.35)
	StunSteps: number?, -- passos de stun no chefe (16, metade contra chefe)
	WindowTicks: number?, -- DefaultTelegraphWindowTicks (10)
}

local CURRENT: Mods = {}

local function merge(a: Mods, b: Mods): Mods
	local result: any = table.clone(a)
	for key, value in b do
		result[key] = value
	end
	return result
end

-- Valores propostos (ver relatório da Fase 4). Nada disto está aplicado ao jogo.
-- Campanha: só o HP dos CHEFES (BOSS_STATS.MaxHp 650 -> 1300). Interrupt: bônus, stun e janela (ver seção 3).
local PROPOSAL_CAMPAIGN: Mods = { BossHp = 2.0 }
local PROPOSAL: Mods = merge(PROPOSAL_CAMPAIGN, { InterruptBonus = 0.6, StunSteps = 24, WindowTicks = 12 })

-- =====================================================================
-- Montagem
-- =====================================================================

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

local function scaled(stats: any, hp: number, atk: number, def: number): any
	local copy = table.clone(stats)
	copy.MaxHp = copy.MaxHp * hp
	copy.Attack = copy.Attack * atk
	copy.Defense = copy.Defense * def
	return copy
end

local function waves(stageId: string, mods: Mods): { { any } }
	local stage = StageCatalog.ById[stageId]
	local list = {}
	for _, wave in stage.Waves do
		local setups = {}
		for index, enemyId in wave.EnemyIds do
			local def = EnemyCatalog.ById[enemyId]
			local level =
				math.max(1, stage.EnemyLevel + wave.LevelOffset + (if def.IsBoss then mods.BossLevelBonus or 0 else 0))
			local stats = CombatMath.EnemyStatsAt(def, level)
			if def.IsBoss then
				stats = scaled(stats, mods.BossHp or 1, mods.BossAtk or 1, mods.BossDef or 1)
			else
				stats = scaled(stats, mods.EnemyHp or 1, mods.EnemyAtk or 1, 1)
			end
			local telegraph = def.TelegraphSkill
			if telegraph ~= nil and mods.TelegraphPower ~= nil then
				telegraph = table.clone(telegraph)
				telegraph.PowerMultiplier = mods.TelegraphPower
			end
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
				Stats = stats,
				Basic = def.Basic,
				Ultimate = def.Ultimate,
				Passive = nil,
				Telegraph = telegraph,
			})
		end
		table.insert(list, setups)
	end
	return list
end

local function applyEngineMods(mods: Mods)
	for key, value in DEFAULT_COMBAT do
		simCombat[key] = value
	end
	simCombat.InterruptDamageBonus = mods.InterruptBonus or DEFAULT_COMBAT.InterruptDamageBonus
	simCombat.DefaultTelegraphWindowTicks = mods.WindowTicks or DEFAULT_COMBAT.DefaultTelegraphWindowTicks;
	-- selene: allow(global_usage)
	(_G :: any).SIM_STUN = mods.StunSteps
end

-- =====================================================================
-- Execução de uma batalha
-- =====================================================================

-- auto: Auto ligado. hold: Auto desligado; segura as Ultimates que interrompem para o Telegraph em TODAS as ondas
-- (as demais saem na hora) — o jogador ingênuo que desperdiça energia nas ondas comuns. holdboss: Auto desligado;
-- usa as Ultimates livremente nas ondas comuns e só segura as que interrompem na onda do CHEFE (jogador atento). reactive: Auto ligado + o jogador interrompe com uma
-- Ultimate que interrompe, se houver energia, quando vê o Telegraph (o Auto gasta as Ultimates antes).
export type Policy = "auto" | "hold" | "holdboss" | "reactive"

export type Opts = {
	Heroes: { string },
	Level: number,
	Stage: string,
	Policy: Policy,
	Speed: number?,
	Seed: number,
	Reaction: number?, -- ticks até o jogador reagir ao Telegraph (padrão 3 = 0,6 s)
	Mods: Mods?,
}

type Outcome = {
	Win: boolean,
	Seconds: number,
	BossSeconds: number,
	Telegraphs: number,
	TelegraphHits: number,
	Interrupts: number,
	Deaths: number,
	Ultimates: number,
	Duos: number,
}

local playerCounter = 0

local function run(opts: Opts): Outcome
	local mods = opts.Mods or CURRENT
	applyEngineMods(mods)
	local outcome: Outcome = {
		Win = false,
		Seconds = 0,
		BossSeconds = 0,
		Telegraphs = 0,
		TelegraphHits = 0,
		Interrupts = 0,
		Deaths = 0,
		Ultimates = 0,
		Duos = 0,
	}
	playerCounter += 1
	local player: any = { UserId = playerCounter }
	local energy: { [number]: number } = {}
	local ended = false
	local ticks = 0
	local bossAt = -1
	local inBossWave = false
	local chargeSeenAt = -1
	local heroCount = #opts.Heroes
	stubs.Sink[1] = function(_player: any, packet: any)
		for _, event in packet.Events do
			local kind = event.Kind
			if kind == "Energy" then
				energy[event.Slot] = event.Energy
			elseif kind == "WaveStart" and event.Wave == event.TotalWaves then
				bossAt = ticks
				inBossWave = true
			elseif kind == "Telegraph" then
				outcome.Telegraphs += 1
				chargeSeenAt = ticks
			elseif kind == "Interrupted" then
				outcome.Interrupts += 1
				chargeSeenAt = -1
			elseif kind == "Ultimate" then
				if event.Source > heroCount and string.find(event.SkillId, "_telegraph", 1, true) ~= nil then
					outcome.TelegraphHits += 1
					chargeSeenAt = -1
				elseif event.Source <= heroCount then
					outcome.Ultimates += 1
				end
			elseif kind == "DuoUltimate" then
				outcome.Duos += 1
			elseif kind == "Death" and event.Slot <= heroCount then
				outcome.Deaths += 1
			end
		end
	end
	local id, code = Engine.CreateBattle(player, {
		StageId = opts.Stage,
		ArenaThemeId = "",
		Allies = allies(opts.Heroes, opts.Level),
		Waves = waves(opts.Stage, mods),
		Speed = opts.Speed or 1,
		AutoBattle = opts.Policy == "auto" or opts.Policy == "reactive",
		IsEndless = false,
		DummyResetTicks = 0,
		Seed = opts.Seed,
	})
	assert(id ~= nil, code)
	local connection = Engine.BattleFinished:Connect(function(summary: any)
		outcome.Win = summary.Victory
		ended = true
	end)
	local reaction = opts.Reaction or 3
	while not ended and ticks < 4000 do
		ticks += 1
		local reacted = chargeSeenAt >= 0 and ticks - chargeSeenAt >= reaction
		if opts.Policy == "hold" or opts.Policy == "holdboss" then
			for slot, heroId in opts.Heroes do
				local canInterrupt = HeroCatalog.ById[heroId].Ultimate.CanInterrupt
				if opts.Policy == "holdboss" and not inBossWave then
					canInterrupt = false
				end
				if (energy[slot] or 0) >= 100 and ((reacted and canInterrupt) or not canInterrupt) then
					Engine.RequestUltimate(id, slot)
					if canInterrupt then
						chargeSeenAt = -1
					end
				end
			end
		elseif opts.Policy == "reactive" and reacted then
			for slot, heroId in opts.Heroes do
				if (energy[slot] or 0) >= 100 and HeroCatalog.ById[heroId].Ultimate.CanInterrupt then
					Engine.RequestUltimate(id, slot)
					chargeSeenAt = -1
					break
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

type Aggregate = {
	Win: number,
	Seconds: number,
	BossSeconds: number,
	Telegraphs: number,
	TelegraphHits: number,
	Interrupts: number,
	Deaths: number,
	Ultimates: number,
	Duos: number,
}

local function aggregate(opts: Opts, runs: number): Aggregate
	local total: Aggregate = {
		Win = 0,
		Seconds = 0,
		BossSeconds = 0,
		Telegraphs = 0,
		TelegraphHits = 0,
		Interrupts = 0,
		Deaths = 0,
		Ultimates = 0,
		Duos = 0,
	}
	for index = 1, runs do
		local o = table.clone(opts)
		o.Seed = opts.Seed + index * 7919
		local result = run(o)
		total.Win += if result.Win then 1 else 0
		total.Seconds += result.Seconds
		total.BossSeconds += result.BossSeconds
		total.Telegraphs += result.Telegraphs
		total.TelegraphHits += result.TelegraphHits
		total.Interrupts += result.Interrupts
		total.Deaths += result.Deaths
		total.Ultimates += result.Ultimates
		total.Duos += result.Duos
	end
	for key, value in total do
		(total :: any)[key] = value / runs
	end
	return total
end

local function pct(value: number): string
	return string.format("%3.0f%%", value * 100)
end

local function cell(a: Aggregate): string
	return string.format(
		"%s %5.1fs b%4.1f d%.1f t%.1f/%.1f",
		pct(a.Win),
		a.Seconds,
		a.BossSeconds,
		a.Deaths,
		a.Interrupts,
		a.Telegraphs
	)
end

local starter = GameConstants.Onboarding.StarterHeroIds
local starterPlus = { starter[1], starter[2], starter[3], "chrono_weaver" }
local epic = { "forge_warden", "thorn_automaton", "rune_tinkerer", "chrono_weaver" }
local sections: { [string]: boolean } = {}
for _, name in process.args do
	sections[name] = true
end
local function wants(name: string): boolean
	return next(sections) == nil or sections[name] == true
end

local function legend()
	print(
		"legenda de cada célula: vitória, duração, segundos de chefe (b), mortes de heróis (d), interrupts/telegraphs (t)"
	)
end

-- =====================================================================
-- Baseline (relatórios originais)
-- =====================================================================

local function report(label: string, heroIds: { string }, levels: { number }, stageId: string, policy: Policy)
	local stage = StageCatalog.ById[stageId]
	print(`\n{label} em {stageId} (inimigo nv {stage.EnemyLevel}) | {policy}`)
	print("nível  vitória  duração  chefe(s)  telegraphs  interrupts  (1x)  | telegraphs a 2x")
	for _, level in levels do
		local base: Opts = { Heroes = heroIds, Level = level, Stage = stageId, Policy = policy, Seed = 1000 + level }
		local a = aggregate(base, RUNS)
		local fast = table.clone(base)
		fast.Speed = 2
		local b = aggregate(fast, RUNS)
		print(
			string.format(
				"%5d  %6.0f%%  %6.1fs  %7.1f  %10.2f  %10.2f        | %.2f",
				level,
				a.Win * 100,
				a.Seconds,
				a.BossSeconds,
				a.Telegraphs,
				a.Interrupts,
				b.Telegraphs
			)
		)
	end
end

if wants("baseline") then
	report("Time inicial (3 Comuns)", starter, { 1, 2, 3 }, "story_1_1", "auto")
	report("Time inicial + 1 Raro", starterPlus, { 1, 2, 4, 6, 8 }, "story_1_5", "auto")
	report("Time inicial (3 Comuns)", starter, { 8, 11, 14, 16, 18, 20 }, "story_1_10", "hold")
	for _, policy in { "auto", "hold" } do
		report("Time inicial + 1 Raro", starterPlus, { 5, 8, 11, 14, 17, 20, 25 }, "story_1_10", policy :: Policy)
	end
	report("2 Raros + 2 Épicos", epic, { 15, 20, 25, 30 }, "story_3_10", "hold")
	report("2 Raros + 2 Épicos", epic, { 30, 35, 40, 50 }, "story_5_10", "hold")
end

-- =====================================================================
-- (1) XP offline: fórmula do TeamService.computeOfflineRates (sem engine)
-- =====================================================================

local OFFLINE_ASSUMED_BATTLE_SECONDS = 45
local OFFLINE_MIN_POWER_RATIO = 0.25

local function offlineRates(
	stageIndex: number,
	heroLevel: number,
	goldEfficiency: number,
	xpEfficiency: number
): (number, number, number)
	local chapter, stage = CombatMath.StageFromIndex(stageIndex)
	local def = StageCatalog.ById[string.format("story_%d_%d", chapter, stage)]
	local statBlocks = {}
	for _, heroId in starterPlus do
		table.insert(statBlocks, CombatMath.HeroStatsAt(HeroCatalog.ById[heroId], heroLevel, 0, nil))
	end
	local power = CombatMath.TeamPower(statBlocks, nil)
	local ratio = math.clamp(power / math.max(1, def.RecommendedPower), OFFLINE_MIN_POWER_RATIO, 1)
	local gold = (def.RepeatReward.Gold or 0) * ratio / OFFLINE_ASSUMED_BATTLE_SECONDS * goldEfficiency
	local xp = (def.RepeatReward.AccountXp or 0) * ratio / OFFLINE_ASSUMED_BATTLE_SECONDS * xpEfficiency
	return gold * 3600, xp * 3600, ratio
end

if wants("offline") then
	print("\n=== (1) XP/Ouro offline por hora (time inicial + 1 Raro, sem bônus) ===")
	print(
		"fórmula atual: eficiência 0,5 para ouro e XP; proposta: XP com eficiência própria (OFFLINE_XP_EFFICIENCY)"
	)
	local proposals = { 0.15, 0.10, 0.05 }
	print(
		"estágio  nvHeróis  razão  ouro/h  XP/h atual  XP/h 0,15  XP/h 0,10  XP/h 0,05 | nível-conta p/ 12h (atual -> 0,10)"
	)
	local function levelAfter(xpPerHour: number, hours: number, startLevel: number): number
		local xp = xpPerHour * hours
		local level = startLevel
		while level < GameConstants.Progression.MaxAccountLevel do
			local need = CombatMath.AccountXpToNext(level)
			if xp < need then
				break
			end
			xp -= need
			level += 1
		end
		return level
	end
	for _, row in { { 5, 5 }, { 10, 8 }, { 10, 12 }, { 20, 18 }, { 30, 26 }, { 50, 42 } } do
		local gold, xp, ratio = offlineRates(row[1], row[2], 0.5, 0.5)
		local line = string.format("%7d  %8d  %5.2f  %6.0f  %10.0f", row[1], row[2], ratio, gold, xp)
		for _, xpEff in proposals do
			local _, proposed = offlineRates(row[1], row[2], 0.5, xpEff)
			line ..= string.format("  %9.0f", proposed)
		end
		line ..= string.format(
			" | %d -> %d",
			levelAfter(xp, 12, 1),
			levelAfter(select(2, offlineRates(row[1], row[2], 0.5, 0.10)), 12, 1)
		)
		print(line)
	end
	-- Comparação com o jogo ativo (um estágio a cada ~35 s: duração medida + 3 s de resultado).
	local activeSeconds = 35
	local chapter, stage = CombatMath.StageFromIndex(10)
	local def = StageCatalog.ById[string.format("story_%d_%d", chapter, stage)]
	local activeXp = (def.RepeatReward.AccountXp or 0) * 3600 / activeSeconds
	print(
		string.format(
			"XP/h jogando ativo no estágio 10 (1 estágio a cada %ds, sem diminishing returns): %.0f",
			activeSeconds,
			activeXp
		)
	)
	print(
		string.format(
			"custo de XP: nível 10 -> 11 = %d, 24 -> 25 = %d, 1 -> 25 (soma) = %d",
			CombatMath.AccountXpToNext(10),
			CombatMath.AccountXpToNext(24),
			(function(): number
				local total = 0
				for level = 1, 24 do
					total += CombatMath.AccountXpToNext(level)
				end
				return total
			end)()
		)
	)
end

-- =====================================================================
-- (2) Campanha: Auto vs chefe 1_10 e estágios iniciais
-- =====================================================================

local function table2(
	title: string,
	heroIds: { string },
	stage: string,
	levels: { number },
	variants: { { Name: string, Policy: Policy, Mods: Mods } }
)
	local def = StageCatalog.ById[stage]
	print(`\n{title} | {stage} (inimigo nv {def.EnemyLevel}, chefe +2)`)
	local header = "nível"
	for _, variant in variants do
		header ..= string.format(" | %-34s", variant.Name)
	end
	print(header)
	for _, level in levels do
		local line = string.format("%5d", level)
		for _, variant in variants do
			local a = aggregate({
				Heroes = heroIds,
				Level = level,
				Stage = stage,
				Policy = variant.Policy,
				Seed = 5000 + level,
				Mods = variant.Mods,
			}, RUNS)
			line ..= " | " .. string.format("%-34s", cell(a))
		end
		print(line)
	end
end

if wants("campaign") then
	legend()
	print("\n=== (2) Campanha: curva dos inimigos (Auto) ===")
	local variants = {
		{ Name = "atual", Policy = "auto" :: Policy, Mods = CURRENT },
		{ Name = "boss HP x1.5", Policy = "auto" :: Policy, Mods = { BossHp = 1.5 } },
		{ Name = "boss HP x2 (proposta)", Policy = "auto" :: Policy, Mods = PROPOSAL_CAMPAIGN },
		{ Name = "boss HP x2.5", Policy = "auto" :: Policy, Mods = { BossHp = 2.5 } },
		{ Name = "boss HP x2 ATK x1.25", Policy = "auto" :: Policy, Mods = { BossHp = 2, BossAtk = 1.25 } },
	}
	table2(
		"Chefe do capítulo 1 (time inicial + 1 Raro)",
		starterPlus,
		"story_1_10",
		{ 3, 5, 6, 7, 8, 9, 10, 11, 12, 14 },
		variants
	)
	print("\nEstágios iniciais NÃO podem ficar frustrantes (Auto; a proposta só mexe nos chefes):")
	local early = {
		{ Name = "atual", Policy = "auto" :: Policy, Mods = CURRENT },
		{ Name = "proposta (boss HP x2)", Policy = "auto" :: Policy, Mods = PROPOSAL_CAMPAIGN },
	}
	for _, stage in { "story_1_1", "story_1_5", "story_1_9" } do
		local def = StageCatalog.ById[stage]
		table2(
			"Time inicial + 1 Raro",
			starterPlus,
			stage,
			{ math.max(1, def.EnemyLevel - 1), def.EnemyLevel + 1 },
			early
		)
	end
	local both = {
		{ Name = "atual", Policy = "auto" :: Policy, Mods = CURRENT },
		{ Name = "proposta (boss HP x2)", Policy = "auto" :: Policy, Mods = PROPOSAL_CAMPAIGN },
	}
	table2("Chefes seguintes (2 Raros + 2 Épicos)", epic, "story_2_10", { 12, 15, 17, 19, 22 }, both)
	table2("Chefes seguintes (2 Raros + 2 Épicos)", epic, "story_3_10", { 18, 22, 24, 26, 30 }, both)
	local late = { "solar_smith", "umbral_regulator", "star_cartographer", "abyssal_distiller" }
	table2("Chefes tardios (4 Lendários)", late, "story_5_10", { 32, 36, 40, 44 }, both)
	table2("Chefes tardios (4 Lendários)", late, "story_10_10", { 64, 70, 76, 82 }, both)
end

-- =====================================================================
-- (3) Interrupt: Auto x manual (segurando a Ultimate) x reativo
-- =====================================================================

if wants("interrupt") then
	legend()
	print("\n=== (3) Interrupt: política do jogador x ajustes (base: chefes com HP x2, a proposta da campanha) ===")
	local function study(
		title: string,
		heroIds: { string },
		stage: string,
		levels: { number },
		mods: Mods,
		modsName: string
	)
		local variants = {
			{ Name = "auto [" .. modsName .. "]", Policy = "auto" :: Policy, Mods = mods },
			{ Name = "hold [" .. modsName .. "]", Policy = "hold" :: Policy, Mods = mods },
			{ Name = "holdboss [" .. modsName .. "]", Policy = "holdboss" :: Policy, Mods = mods },
			{ Name = "reactive [" .. modsName .. "]", Policy = "reactive" :: Policy, Mods = mods },
		}
		table2(title, heroIds, stage, levels, variants)
	end
	study("Time inicial + 1 Raro", starterPlus, "story_1_10", { 6, 8, 10, 12 }, PROPOSAL_CAMPAIGN, "atual")
	study("Time inicial + 1 Raro", starterPlus, "story_1_10", { 6, 8, 10, 12 }, PROPOSAL, "proposta")
	study("2 Raros + 2 Épicos", epic, "story_3_10", { 20, 24, 28 }, PROPOSAL_CAMPAIGN, "atual")
	study("2 Raros + 2 Épicos", epic, "story_3_10", { 20, 24, 28 }, PROPOSAL, "proposta")
	print("\n--- varredura 1 (1_10 nv 8 e 3_10 nv 24, chefe HP x2): bônus de dano x stun ---")
	print("bônus  stun | 1_10: auto       holdboss     reactive    | 3_10: auto       holdboss     reactive")
	for _, bonus in { 0.35, 0.6, 1.0 } do
		for _, stun in { 16, 24, 32 } do
			local mods = merge(PROPOSAL_CAMPAIGN, { InterruptBonus = bonus, StunSteps = stun })
			local line = string.format("%5.2f  %4d |", bonus, stun)
			for _, setup in { { starterPlus, "story_1_10", 8 }, { epic, "story_3_10", 24 } } do
				for _, policy in { "auto", "holdboss", "reactive" } do
					local a = aggregate({
						Heroes = setup[1],
						Level = setup[3],
						Stage = setup[2],
						Policy = policy :: Policy,
						Seed = 777,
						Mods = mods,
					}, RUNS)
					line ..= string.format(" %s %4.1fs", pct(a.Win), a.Seconds)
				end
				line ..= " |"
			end
			print(line)
		end
	end
	print(
		"\n--- varredura 2 (bônus 0,6 / stun 24): janela e poder do ataque carregado; reação do jogador = 3 ticks ---"
	)
	print("janela poder | 1_10 nv8: auto       holdboss     reactive    | mortes auto/holdboss")
	for _, window in { 8, 10, 12, 15 } do
		for _, power in { 2.5, 3.5, 4.5 } do
			local mods = merge(PROPOSAL, { WindowTicks = window, TelegraphPower = power })
			local line = string.format("%6d %5.1f |", window, power)
			local deaths: { string } = {}
			for _, policy in { "auto", "holdboss", "reactive" } do
				local a = aggregate({
					Heroes = starterPlus,
					Level = 8,
					Stage = "story_1_10",
					Policy = policy :: Policy,
					Seed = 777,
					Mods = mods,
				}, RUNS)
				line ..= string.format(" %s %4.1fs", pct(a.Win), a.Seconds)
				if policy ~= "reactive" then
					table.insert(deaths, string.format("%.1f", a.Deaths))
				end
			end
			print(line .. " | " .. table.concat(deaths, "/"))
		end
	end
end

-- =====================================================================
-- (4) Duplas: dano total e custo (burst contra bonecos)
-- =====================================================================

type Burst = { Damage: number, Events: number }

-- Energia, ATK e golpes controlados: devolve o dano total de uma ação num boneco de HP enorme.
local function burst(
	heroIds: { string },
	level: number,
	enemyCount: number,
	energies: { number },
	clicks: { number }
): number
	playerCounter += 1
	applyEngineMods(CURRENT)
	local player: any = { UserId = playerCounter }
	local list = allies(heroIds, level)
	for _, setup in list do
		setup.Stats = table.clone(setup.Stats)
		setup.Stats.Speed = 0
		setup.Stats.CritChance = 0
	end
	local enemyDef = EnemyCatalog.ById.minion_fire
	local enemies = {}
	for index = 1, enemyCount do
		local stats = table.clone(CombatMath.EnemyStatsAt(enemyDef, level))
		stats.MaxHp = 1e9
		stats.Speed = 0
		stats.Attack = 1
		table.insert(enemies, {
			Slot = index,
			Kind = "Enemy",
			DefId = enemyDef.Id,
			Element = "Dark",
			Rarity = "Common",
			Role = "DPS",
			IsBoss = false,
			IsAwakened = false,
			IsShiny = false,
			Level = level,
			Stats = stats,
			Basic = enemyDef.Basic,
			Ultimate = nil,
			Passive = nil,
			Telegraph = nil,
		})
	end
	local damage = 0
	stubs.Sink[1] = function(_player: any, packet: any)
		for _, event in packet.Events do
			if event.Kind == "Attack" and event.Source <= #heroIds then
				damage += event.Damage
			end
		end
	end
	local id = Engine.CreateBattle(player, {
		StageId = "burst",
		ArenaThemeId = "",
		Allies = list,
		Waves = { enemies },
		Speed = 1,
		AutoBattle = false,
		IsEndless = true,
		DummyResetTicks = 0,
		Seed = 99,
	})
	assert(id ~= nil, "id ausente")
	for _ = 1, 4 do
		Engine.Step(id)
	end
	local battle = Engine.Peek(id)
	for slot, value in energies do
		battle.Units[slot].Energy = value
	end
	for _, slot in clicks do
		Engine.RequestUltimate(id, slot)
	end
	Engine.Step(id)
	Engine.Stop(id, "sim")
	return damage
end

if wants("duo") then
	print("\n=== (4) Duplas: dano instantâneo (3 inimigos Dark nv=N, sem crítico) e comparação com as 2 solo ===")
	print("PowerMultiplier por golpe = soma das Ultimates x 1,35 / 2 (o bônus vale no total)")
	print("dupla               nível  poder/golpe  total   2 solo  razão(dupla/solo)  efeitos extras")
	for _, def in DuoCatalog.All do
		local a, b = def.HeroIds[1], def.HeroIds[2]
		for _, level in { 10, 30 } do
			local heroes = { a, b }
			local duoDamage = burst(heroes, level, 3, { 100, 100 }, { 1 })
			local soloA = burst(heroes, level, 3, { 100, 0 }, { 1 })
			local soloB = burst(heroes, level, 3, { 0, 100 }, { 2 })
			local solo = soloA + soloB
			local effects: { string } = {}
			for _, effect in def.Effects do
				table.insert(effects, `{effect.Effect}{string.format("%.0f%%", effect.Chance * 100)}`)
			end
			print(
				string.format(
					"%-19s %5d  %11.3f  %6d  %6d  %17s  %s",
					def.Id,
					level,
					def.PowerMultiplier,
					duoDamage,
					solo,
					if solo > 0 then string.format("%.2fx", duoDamage / solo) else "n/d (sem dano solo)",
					table.concat(effects, ",")
				)
			)
		end
	end
	print("\nTotal de poder das duas Ultimates solo x poder total da dupla (soma por golpe x 2):")
	for _, def in DuoCatalog.All do
		local soloSum = HeroCatalog.ById[def.HeroIds[1]].Ultimate.PowerMultiplier
			+ HeroCatalog.ById[def.HeroIds[2]].Ultimate.PowerMultiplier
		print(
			string.format(
				"  %-19s soma solo %.2f | por golpe %.3f | total %.3f | cura (cada parceiro) %.3f | Interrupt %s",
				def.Id,
				soloSum,
				def.PowerMultiplier,
				def.PowerMultiplier * 2,
				def.HealMultiplier,
				tostring(def.CanInterrupt)
			)
		)
	end
end

-- =====================================================================
-- (5) Pool Secret: contribuição de cada herói a um time fixo
-- =====================================================================

if wants("secret") then
	legend()
	print(
		"\n=== (5) Pool Secret: cada herói no lugar do 4º slot (3 fixos: forge_warden, rune_tinkerer, solar_smith) ==="
	)
	local fixed = { "forge_warden", "rune_tinkerer", "solar_smith" }
	local candidates = {
		"void_chronarch",
		"saint_envoy",
		"shade_tamer",
		"astral_arbiter",
		"phoenix_horologist",
		"star_cartographer",
		"umbral_regulator",
	}
	for _, stage in { "story_3_10", "story_5_10" } do
		local def = StageCatalog.ById[stage]
		print(`\n{stage} (inimigo nv {def.EnemyLevel}) | Auto, time = nível do inimigo - 10, chefes HP x2`)
		print("herói                 raridade   papel     vitória  duração  chefe(s)  mortes  Ultimates/batalha")
		for _, heroId in candidates do
			local team = { fixed[1], fixed[2], fixed[3], heroId }
			local a = aggregate({
				Heroes = team,
				Level = def.EnemyLevel - 10,
				Stage = stage,
				Policy = "auto",
				Seed = 31337,
				Mods = PROPOSAL_CAMPAIGN,
			}, RUNS)
			local hero = HeroCatalog.ById[heroId]
			print(
				string.format(
					"%-21s %-9s  %-8s  %6.0f%%  %6.1fs  %8.1f  %6.2f  %.1f",
					heroId,
					hero.Rarity,
					hero.Role,
					a.Win * 100,
					a.Seconds,
					a.BossSeconds,
					a.Deaths,
					a.Ultimates
				)
			)
		end
	end
end
