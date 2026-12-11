--!strict
--[[
	WorldBossCatalog.luau — World Boss Global: ciclo, janela, tiers e chefe (Agente 3, Wave 2B).

	Tudo PURO: o ciclo vem SEMPRE de os.time() (nunca da memória do servidor) para que VIP Servers, reinícios e
	servidores diferentes enxerguem o mesmo ciclo.
	- CycleId = floor(now / CycleSeconds); o chefe está ativo nos primeiros ActiveSeconds de cada ciclo.
	- Dano do jogador no ciclo vira Tier (Bronze..Mythic); a recompensa é resgatada UMA vez por ciclo.
	- O chefe de combate reaproveita a mecânica do Trono do Eclipse (Telegraph rápido + Interrupt) numa versão Hard.
	[BASE: calibrar no playtest] Atributos do chefe (dificuldade Hard da raid), duração do combate individual.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")
local RaidCatalog = require("./RaidCatalog")

type CombatantSetup = CombatMath.CombatantSetup

local WB = GameConstants.WorldBoss

export type Window = {
	CycleId: number,
	Active: boolean,
	CycleStartsAt: number,
	EndsAt: number, -- fim da janela ativa (0 se inativo)
	NextStartsAt: number,
}

export type TierDef = {
	Name: string,
	MinDamage: number,
	Gold: number,
	MarketShards: number,
}

local WorldBossCatalog = {}

WorldBossCatalog.BossName = "Imperador do Fim dos Tempos"
WorldBossCatalog.RaidTemplateId = "eclipse_throne"
WorldBossCatalog.Difficulty = "Hard"
-- Duração máxima de UMA participação individual (tempo de simulação real, em segundos).
WorldBossCatalog.BattleSeconds = 240

function WorldBossCatalog.CycleId(now: number): number
	return math.floor(now / WB.CycleSeconds)
end

function WorldBossCatalog.CycleStart(cycleId: number): number
	return cycleId * WB.CycleSeconds
end

-- Fim da janela ativa do ciclo.
function WorldBossCatalog.ActiveEnd(cycleId: number): number
	return cycleId * WB.CycleSeconds + WB.ActiveSeconds
end

function WorldBossCatalog.WindowAt(now: number): Window
	local cycleId = WorldBossCatalog.CycleId(now)
	local startsAt = WorldBossCatalog.CycleStart(cycleId)
	local active = now >= startsAt and now < startsAt + WB.ActiveSeconds
	return {
		CycleId = cycleId,
		Active = active,
		CycleStartsAt = startsAt,
		EndsAt = if active then startsAt + WB.ActiveSeconds else 0,
		NextStartsAt = startsAt + WB.CycleSeconds,
	}
end

-- true se o ciclo (já encerrado ou ainda em curso) terminou a janela ativa em `now`.
function WorldBossCatalog.IsFinished(cycleId: number, now: number): boolean
	return now >= WorldBossCatalog.ActiveEnd(cycleId)
end

-- Tier mais alto alcançado (nil abaixo do Bronze).
function WorldBossCatalog.TierFor(damage: number): TierDef?
	local best: TierDef? = nil
	for _, tier in WB.Tiers do
		if damage >= tier.MinDamage then
			best = tier
		end
	end
	return best
end

function WorldBossCatalog.TierName(damage: number): string
	local tier = WorldBossCatalog.TierFor(damage)
	return if tier ~= nil then tier.Name else ""
end

function WorldBossCatalog.RewardFor(damage: number): Types.RewardBundle?
	local tier = WorldBossCatalog.TierFor(damage)
	if tier == nil then
		return nil
	end
	return { Gold = tier.Gold, MarketShards = tier.MarketShards }
end

-- Dano creditável num sync: inteiro finito entre 0 e o teto (NaN/inf/negativo = 0).
function WorldBossCatalog.ClampCredit(pending: number, cap: number): number
	if pending ~= pending or pending <= 0 or pending == math.huge then
		return 0
	end
	return math.floor(math.min(pending, cap))
end

-- Chefe de combate individual (HP máx. = HP global).
function WorldBossCatalog.BuildBossSetup(maxHp: number): CombatantSetup
	local setup = RaidCatalog.BuildBossSetup(WorldBossCatalog.RaidTemplateId, WorldBossCatalog.Difficulty, 1, nil)
	setup.Stats.MaxHp = math.max(1, math.floor(maxHp))
	return setup
end

return WorldBossCatalog
