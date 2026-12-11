--!strict
--[[
	InfiniteCatalog.luau — Modo Infinito: ondas sem fim com escalonamento contínuo (Agente 3, Wave 2B).

	Tudo aqui é PURO (sem serviços): escalonamento por onda, composição de cada onda (chefe a cada BossEvery),
	recompensa de ouro por onda e de Shards/Crest por checkpoint. O ModeManagerService só orquestra o combate.

	Regras (GameConstants.Infinite):
	- HP e ATK dos inimigos da onda W = base do nível BaseEnemyLevel x (1 + ScalePerWave * W) ^ ScaleExponent.
	- Onda de chefe a cada BossEvery (chefe da campanha em rotação + escoltas); o resto é composto por lacaios/brutos.
	- Checkpoint a cada CheckpointEvery ondas: ao alcançá-lo o progresso é salvo e a recompensa é paga.
	- Anti-farm por mecânica: ondas até o recorde (repetidas) pagam só ReplayGoldFactor do ouro e NÃO repagam
	  Shards/Crest do checkpoint; só o avanço real sobre o recorde paga cheio.
	[BASE: calibrar no playtest] BaseEnemyLevel, BossHpFactor, WaveRecoverFraction, ReplayGoldFactor, MaxTicks.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")
local EnemyCatalog = require("./EnemyCatalog")

type CombatantSetup = CombatMath.CombatantSetup
type Element = Types.Element

local INF = GameConstants.Infinite

local InfiniteCatalog = {}

InfiniteCatalog.BaseEnemyLevel = 20
InfiniteCatalog.BossHpFactor = 1.6
InfiniteCatalog.BossWaveGoldFactor = 2
-- Fração do HP máx. que os heróis vivos recuperam a cada nova onda.
InfiniteCatalog.WaveRecoverFraction = 0.15
InfiniteCatalog.ReplayGoldFactor = 0.35
InfiniteCatalog.MaxShardMultiplier = 5
-- Teto DIÁRIO de ouro vindo de ondas repetidas (abaixo do recorde): anti AFK-farm. Guardado em Profile.Cooldowns
-- (chaves abaixo, com o dayKey = floor(os.time() / 86400)); só o avanço real sobre o recorde paga sem teto.
InfiniteCatalog.ReplayDailyGoldCap = 20000
InfiniteCatalog.ReplayDayKey = "InfiniteReplayDay"
InfiniteCatalog.ReplayGoldKey = "InfiniteReplayGold"
-- Teto de passos de simulação de uma corrida (Timeout = derrota; paga o que acumulou).
InfiniteCatalog.MaxTicks = 40000
InfiniteCatalog.StageId = "infinite"
InfiniteCatalog.ArenaThemeId = "arena_golden_observatory"

local bossIds: { string } = {}
for _, id in EnemyCatalog.Order do
	if EnemyCatalog.ById[id].IsBoss then
		table.insert(bossIds, id)
	end
end

-- Multiplicador de HP/ATK da onda W (>= 1; cresce de forma contínua e monotônica).
function InfiniteCatalog.Scale(wave: number): number
	local w = math.max(0, wave)
	return (1 + INF.ScalePerWave * w) ^ INF.ScaleExponent
end

function InfiniteCatalog.IsBossWave(wave: number): boolean
	return wave >= INF.BossEvery and wave % INF.BossEvery == 0
end

function InfiniteCatalog.IsCheckpoint(wave: number): boolean
	return wave >= INF.CheckpointEvery and wave % INF.CheckpointEvery == 0
end

-- Maior checkpoint <= wave (0 se ainda não passou do primeiro).
function InfiniteCatalog.CheckpointFor(wave: number): number
	return math.floor(math.max(0, wave) / INF.CheckpointEvery) * INF.CheckpointEvery
end

-- Primeira onda de uma corrida: a seguinte ao checkpoint salvo (ou 1).
function InfiniteCatalog.StartWave(fromCheckpoint: boolean, checkpointWave: number): number
	if fromCheckpoint and checkpointWave >= INF.CheckpointEvery then
		return InfiniteCatalog.CheckpointFor(checkpointWave) + 1
	end
	return 1
end

-- Quantidade de inimigos da onda (2 a 5; onda de chefe tem o chefe + escoltas).
function InfiniteCatalog.EnemyCount(wave: number): number
	local base = math.clamp(2 + math.floor((math.max(1, wave) - 1) / 10), 2, GameConstants.Combat.MaxEnemiesPerWave)
	if InfiniteCatalog.IsBossWave(wave) then
		return math.min(GameConstants.Combat.MaxEnemiesPerWave, base + 1)
	end
	return base
end

function InfiniteCatalog.BossIdFor(wave: number): string
	local index = (math.floor(wave / INF.BossEvery) - 1) % #bossIds + 1
	return bossIds[math.max(1, index)]
end

local function buildSetup(enemyId: string, wave: number, hpFactor: number): CombatantSetup
	local def = EnemyCatalog.ById[enemyId]
	local scale = InfiniteCatalog.Scale(wave)
	local stats = CombatMath.EnemyStatsAt(def, InfiniteCatalog.BaseEnemyLevel)
	stats.Attack *= scale
	stats.MaxHp = math.floor(stats.MaxHp * scale * hpFactor)
	return {
		Slot = 0,
		Kind = "Enemy",
		DefId = def.Id,
		Element = def.Element,
		Rarity = if def.IsBoss then "Legendary" else "Common",
		Role = def.Role,
		IsBoss = def.IsBoss,
		IsAwakened = false,
		IsShiny = false,
		Level = InfiniteCatalog.BaseEnemyLevel + math.floor(wave / 5),
		Stats = stats,
		Basic = def.Basic,
		Ultimate = def.Ultimate,
		Passive = nil,
		Telegraph = def.TelegraphSkill,
	}
end

-- Inimigos da onda W (1-based, absoluta). Slots são atribuídos pelo engine.
function InfiniteCatalog.BuildWave(wave: number): { CombatantSetup }
	local count = InfiniteCatalog.EnemyCount(wave)
	local setups: { CombatantSetup } = {}
	local bossWave = InfiniteCatalog.IsBossWave(wave)
	if bossWave then
		table.insert(setups, buildSetup(InfiniteCatalog.BossIdFor(wave), wave, InfiniteCatalog.BossHpFactor))
	end
	local elements = GameConstants.Element.Order
	for index = #setups + 1, count do
		local element: Element = elements[(wave + index) % #elements + 1]
		local prefix = if index % 3 == 1 then "brute_" else "minion_"
		table.insert(setups, buildSetup(prefix .. string.lower(element), wave, 1))
	end
	return setups
end

-- Ouro de UMA onda concluída (ondas de chefe pagam em dobro).
function InfiniteCatalog.GoldForWave(wave: number): number
	local gold = INF.GoldPerWaveBase * INF.GoldPerWaveGrowth ^ (math.max(1, wave) - 1)
	if InfiniteCatalog.IsBossWave(wave) then
		gold *= InfiniteCatalog.BossWaveGoldFactor
	end
	return math.floor(gold)
end

-- Ouro das ondas (fromWave, toWave]. Ondas <= bestBefore são repetição (ReplayGoldFactor).
function InfiniteCatalog.GoldForRange(afterWave: number, toWave: number, bestBefore: number): number
	local total = 0
	for wave = afterWave + 1, toWave do
		local gold = InfiniteCatalog.GoldForWave(wave)
		if wave <= bestBefore then
			gold = math.floor(gold * InfiniteCatalog.ReplayGoldFactor)
		end
		total += gold
	end
	return total
end

-- Separa o ouro de (afterWave, toWave] em (ondas novas acima do recorde, ondas repetidas já com ReplayGoldFactor).
function InfiniteCatalog.GoldSplit(afterWave: number, toWave: number, bestBefore: number): (number, number)
	local fresh = 0
	local replay = 0
	for wave = afterWave + 1, toWave do
		local gold = InfiniteCatalog.GoldForWave(wave)
		if wave <= bestBefore then
			replay += math.floor(gold * InfiniteCatalog.ReplayGoldFactor)
		else
			fresh += gold
		end
	end
	return fresh, replay
end

-- Shards do checkpoint (cresce até MaxShardMultiplier x).
function InfiniteCatalog.CheckpointShards(checkpoint: number): number
	local multiplier = math.clamp(checkpoint / INF.CheckpointEvery, 1, InfiniteCatalog.MaxShardMultiplier)
	return math.floor(INF.ShardsPerCheckpoint * multiplier)
end

function InfiniteCatalog.CheckpointCrestRarity(checkpoint: number): string
	if checkpoint >= INF.CheckpointEvery * 3 then
		return "Epic"
	end
	return "Rare"
end

-- Checkpoints em (afterWave, toWave] que ainda não foram o recorde (pagam Shards/Crest).
function InfiniteCatalog.NewCheckpoints(afterWave: number, toWave: number, bestBefore: number): { number }
	local list: { number } = {}
	for wave = afterWave + 1, toWave do
		if InfiniteCatalog.IsCheckpoint(wave) and wave > bestBefore then
			table.insert(list, wave)
		end
	end
	return list
end

return InfiniteCatalog
