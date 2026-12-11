--!strict
--[[
	RaidCatalog.luau — 3 Raids co-op temáticas x 4 dificuldades (Agente 3, Wave 2A).

	Tudo aqui é PURO (sem serviços): HP e stats do chefe, desbloqueio encadeado, entradas diárias, tabelas de loot
	legíveis para a UI e rolagem de loot com `Random` injetado. O RaidService só orquestra salas e combates.

	- ember_sanctum  "Santuário da Brasa Carmesim" (Fogo): Burn em área e fúria flamejante na Fase 2.
	- tide_abyss     "Abismo da Maré Profunda" (Água): o Telegraph ergue um escudo no chefe; só um Interrupt manual
	                 cancela a carga E o Shield Break estoura o escudo já erguido (ver CombatEngine).
	- eclipse_throne "Trono do Eclipse Eterno" (Trevas): Telegraphs rápidos e janelas curtas; a Ultimate Combinada
	                 (Duo) manual que interrompe recebe um bônus extra de dano.
	Os chefes reaproveitam o DefId de chefes da campanha (mesmo sprite/nome de arte); os stats/skills vêm daqui.
	[BASE: calibrar no playtest] Ataque/defesa/velocidade dos chefes, tabelas de loot e escudos.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")
local GearCatalog = require("./GearCatalog")
local CrestCatalog = require("./CrestCatalog")
local ModeCatalog = require("./ModeCatalog")

type RaidDifficulty = Types.RaidDifficulty
type CombatantSetup = CombatMath.CombatantSetup
type Rarity = Types.Rarity

-- Estrutura mínima de `Random` (injetável nos testes).
export type RandomLike = {
	NextNumber: (self: any) -> number,
	NextInteger: (self: any, min: number, max: number) -> number,
}

export type BossTuningDef = {
	TelegraphWindowTicks: number?,
	InterruptBonusExtra: number?,
	DuoInterruptBonusExtra: number?,
	PoisonHpCap: number?,
}

export type Phase2Def = {
	AttackBonus: number, -- somado a GameConstants.Raid.Phase2AttackBonus
	SpeedBonus: number, -- somado a GameConstants.Raid.Phase2SpeedBonus
	Tuning: BossTuningDef,
}

export type RaidDef = {
	Id: string,
	Name: string,
	Element: Types.Element,
	Mechanic: string,
	BossName: string,
	BossDefId: string, -- DefId visual (chefe da campanha)
	ArenaThemeId: string,
	BossAttackBase: number, -- ATK do Normal; as demais dificuldades multiplicam por Raid.BossAttackMultiplier
	BossSpeed: number,
	ShieldHpFraction: number, -- > 0: o Telegraph ergue Shield de (fração x HP máx.) no chefe
	TelegraphCooldownTicks: number,
	Tuning: BossTuningDef, -- Fase 1
	Phase2: Phase2Def,
	MythicWeights: { [string]: number }, -- Gear Mítico sorteado no Abyss/Nightmare/Hard (peso por gearId)
	Basic: Types.SkillDef,
	Ultimate: Types.SkillDef,
	Telegraph: Types.SkillDef,
}

export type DropChance = { Rarity: Rarity, Chance: number }

export type LootTable = {
	Gold: number,
	MarketShards: number,
	AccountXp: number,
	Gear: { DropChance }, -- cada linha rola de forma independente
	Crests: { DropChance },
}

export type LootResult = {
	GearIds: { string },
	CrestIds: { string },
	Bundle: Types.RewardBundle, -- Gold / MarketShards / AccountXp
}

local E = CombatMath.Effect

local RaidCatalog = {}

-- Teto de HP usado pelo Poison (% do HP máx.) contra o chefe da raid: o dano do veneno não escala com HP de milhões.
-- [BASE: calibrar no playtest]
RaidCatalog.PoisonHpCap = 20000

RaidCatalog.Order = GameConstants.Raid.RaidIds
RaidCatalog.Difficulties = GameConstants.Raid.DifficultyOrder

-- Nível exibido do chefe por dificuldade (só cosmético/escala de leitura).
local BOSS_LEVEL: { [string]: number } = { Normal = 25, Hard = 35, Nightmare = 50, Abyss = 65 }
-- Defesa do chefe por dificuldade (mitigação = Scaling / (Scaling + DEF)).
local BOSS_DEFENSE: { [string]: number } = { Normal = 30, Hard = 48, Nightmare = 70, Abyss = 100 }

local function def(raid: RaidDef): RaidDef
	return raid
end

local raids: { RaidDef } = {
	def({
		Id = "ember_sanctum",
		Name = "Santuário da Brasa Carmesim",
		Element = "Fire",
		Mechanic = "O chefe espalha Queimadura em toda a equipe e entra em fúria flamejante na Fase 2.",
		BossName = "Xogum Carmesim",
		BossDefId = "boss_slag_colossus",
		ArenaThemeId = "arena_solar_forge",
		BossAttackBase = 30,
		BossSpeed = 92,
		ShieldHpFraction = 0,
		TelegraphCooldownTicks = 60,
		Tuning = {},
		Phase2 = { AttackBonus = 0.15, SpeedBonus = 0.05, Tuning = { InterruptBonusExtra = 0.1 } },
		MythicWeights = { solar_phoenix_cloak = 4, heaven_seal_scroll = 2, soulrend_halberd = 1, dawn_signet = 1 },
		Basic = CombatMath.BasicSkill(
			"raid_ember_basic",
			"Garra Carmesim",
			"Golpe pesado que deixa brasas no alvo.",
			"FrontEnemy",
			1.0,
			{ E("Burn", 0.5, 20, 0.12) }
		),
		Ultimate = CombatMath.UltimateSkill(
			"raid_ember_ult",
			"Chuva de Brasas",
			"Brasas caem sobre toda a equipe e queimam por vários segundos.",
			"AllEnemies",
			0.8,
			0,
			{ E("Burn", 1, 30, 0.15) },
			false
		),
		Telegraph = CombatMath.TelegraphSkill(
			"raid_ember_telegraph",
			"Corte Final Carmesim",
			"O xogum ergue a lâmina em chamas: interrompa com uma Ultimate manual!",
			"AllEnemies",
			2.2,
			60,
			{ E("Burn", 1, 25, 0.2) }
		),
	}),
	def({
		Id = "tide_abyss",
		Name = "Abismo da Maré Profunda",
		Element = "Water",
		Mechanic = "A Maré Cristalina ergue um escudo no chefe: interrompa com uma Ultimate manual para cancelar e quebrar o escudo.",
		BossName = "Dragão Azul do Abismo",
		BossDefId = "boss_brineglass_leviathan",
		ArenaThemeId = "arena_alchemic_tide",
		BossAttackBase = 27,
		BossSpeed = 90,
		ShieldHpFraction = 0.03,
		TelegraphCooldownTicks = 55,
		Tuning = { InterruptBonusExtra = 0.15 },
		Phase2 = { AttackBonus = 0.1, SpeedBonus = 0.1, Tuning = { InterruptBonusExtra = 0.25 } },
		MythicWeights = { soulrend_halberd = 4, dawn_signet = 2, solar_phoenix_cloak = 1, heaven_seal_scroll = 1 },
		Basic = CombatMath.BasicSkill(
			"raid_tide_basic",
			"Mordida Gélida",
			"Mordida que enfraquece o ataque do alvo.",
			"FrontEnemy",
			1.0,
			{ E("AttackDown", 0.4, 20, 0.1) }
		),
		Ultimate = CombatMath.UltimateSkill(
			"raid_tide_ult",
			"Torrente Abissal",
			"Uma torrente varre a equipe inteira.",
			"AllEnemies",
			0.9,
			0,
			{ E("DefenseDown", 0.6, 20, 0.1) },
			false
		),
		Telegraph = CombatMath.TelegraphSkill(
			"raid_tide_telegraph",
			"Maré Cristalina",
			"O dragão concentra a maré e vai erguer um escudo: interrompa com uma Ultimate manual!",
			"AllEnemies",
			1.8,
			55,
			-- A magnitude real do Shield é calculada em BuildBossSetup (fração do HP do chefe).
			{ E("Shield", 1, 40, 1) }
		),
	}),
	def({
		Id = "eclipse_throne",
		Name = "Trono do Eclipse Eterno",
		Element = "Dark",
		Mechanic = "Telegraphs rápidos e janelas curtas: coordene Ultimates Combinadas (Duo) manuais para interromper com dano extra.",
		BossName = "Imperador da Noite Eterna",
		BossDefId = "boss_eternal_escapement",
		ArenaThemeId = "arena_eclipse_clockwork",
		BossAttackBase = 29,
		BossSpeed = 95,
		ShieldHpFraction = 0,
		TelegraphCooldownTicks = 36,
		Tuning = { TelegraphWindowTicks = 9, DuoInterruptBonusExtra = 0.4 },
		Phase2 = {
			AttackBonus = 0.12,
			SpeedBonus = 0.08,
			Tuning = { TelegraphWindowTicks = 8, DuoInterruptBonusExtra = 0.6 },
		},
		MythicWeights = { dawn_signet = 3, heaven_seal_scroll = 3, soulrend_halberd = 1, solar_phoenix_cloak = 1 },
		Basic = CombatMath.BasicSkill(
			"raid_eclipse_basic",
			"Lâmina do Crepúsculo",
			"Corte sombrio que reduz o ataque do alvo.",
			"FrontEnemy",
			1.0,
			{ E("AttackDown", 0.4, 20, 0.1) }
		),
		Ultimate = CombatMath.UltimateSkill(
			"raid_eclipse_ult",
			"Lua Morta",
			"Um raio do eclipse atinge o herói mais ferido.",
			"LowestHpEnemy",
			2.0,
			0,
			nil,
			false
		),
		Telegraph = CombatMath.TelegraphSkill(
			"raid_eclipse_telegraph",
			"Execução do Eclipse",
			"O imperador prepara a execução: interrompa já, de preferência com uma Ultimate Combinada!",
			"AllEnemies",
			1.5,
			36,
			{ E("DefenseDown", 1, 25, 0.12) }
		),
	}),
}

local byId: { [string]: RaidDef } = {}
for _, raid in raids do
	byId[raid.Id] = raid
end
RaidCatalog.ById = table.freeze(byId)

-- =====================================================================
-- Dificuldade, desbloqueio e entradas diárias
-- =====================================================================

-- Índice 1..4 da dificuldade (0 se desconhecida).
function RaidCatalog.DifficultyIndex(difficulty: string): number
	for index, id in GameConstants.Raid.DifficultyOrder do
		if id == difficulty then
			return index
		end
	end
	return 0
end

function RaidCatalog.CooldownKey(raidId: string, difficulty: string): string
	return raidId .. ":" .. difficulty
end

-- Cooldown (segundos) após vencer a raid; vem do ModeCatalog (raid_<dificuldade>).
function RaidCatalog.CooldownSeconds(difficulty: string): number
	local mode = ModeCatalog.ById["raid_" .. string.lower(difficulty)]
	if mode == nil then
		return 0
	end
	return mode.CooldownSeconds
end

-- Desbloqueio encadeado: nível da conta + vencer a dificuldade anterior NA MESMA raid.
function RaidCatalog.IsUnlocked(
	modes: Types.ModesData,
	accountLevel: number,
	raidId: string,
	difficulty: string
): boolean
	local index = RaidCatalog.DifficultyIndex(difficulty)
	if index == 0 or byId[raidId] == nil then
		return false
	end
	local minLevel = (GameConstants.Raid.MinAccountLevel :: { [string]: number })[difficulty]
	if accountLevel < minLevel then
		return false
	end
	local best = modes.RaidBestDifficulty[raidId] or 0
	return best >= index - 1
end

function RaidCatalog.UnlockText(raidId: string, difficulty: string): string
	local index = RaidCatalog.DifficultyIndex(difficulty)
	local minLevel = (GameConstants.Raid.MinAccountLevel :: { [string]: number })[difficulty]
	if index <= 1 then
		return string.format("Requer Nv. %d", minLevel)
	end
	local previous = GameConstants.Raid.DifficultyOrder[index - 1]
	local raid = byId[raidId]
	local name = if raid ~= nil then raid.Name else raidId
	return string.format("Requer Nv. %d e vitória em %s no %s", minLevel, previous, name)
end

function RaidCatalog.DayKey(now: number): number
	return math.floor(now / 86400)
end

-- Entradas restantes hoje (dayKey do relógio global, nunca da memória do servidor).
function RaidCatalog.EntriesLeft(modes: Types.ModesData, now: number): number
	local perDay = GameConstants.Raid.EntriesPerDay
	if modes.RaidDayKey ~= RaidCatalog.DayKey(now) then
		return perDay
	end
	return math.max(0, perDay - modes.RaidEntriesUsed)
end

-- Consome 1 entrada (zera o contador num novo dia). false sem alterar nada se não há entradas.
function RaidCatalog.ConsumeEntry(modes: Types.ModesData, now: number): boolean
	if RaidCatalog.EntriesLeft(modes, now) <= 0 then
		return false
	end
	local today = RaidCatalog.DayKey(now)
	if modes.RaidDayKey ~= today then
		modes.RaidDayKey = today
		modes.RaidEntriesUsed = 0
	end
	modes.RaidEntriesUsed += 1
	return true
end

-- =====================================================================
-- Chefe
-- =====================================================================

-- HP do chefe = BossHpBase[dif] x (1 + HpPerExtraMember x (membros - 1)).
function RaidCatalog.BossMaxHp(difficulty: string, members: number): number
	local base = (GameConstants.Raid.BossHpBase :: { [string]: number })[difficulty]
	local count = math.clamp(math.floor(members), GameConstants.Raid.MinMembers, GameConstants.Raid.MaxMembers)
	return math.floor(base * (1 + GameConstants.Raid.HpPerExtraMember * (count - 1)))
end

function RaidCatalog.BossAttack(raidId: string, difficulty: string): number
	local raid = byId[raidId]
	local multiplier = (GameConstants.Raid.BossAttackMultiplier :: { [string]: number })[difficulty]
	return raid.BossAttackBase * multiplier
end

-- CombatantSetup do chefe (Slot 0: o engine atribui o slot). `hpScale` só para ajuste/teste (1 = oficial).
function RaidCatalog.BuildBossSetup(
	raidId: string,
	difficulty: string,
	members: number,
	hpScale: number?
): CombatantSetup
	local raid = byId[raidId]
	local maxHp = math.max(1, math.floor(RaidCatalog.BossMaxHp(difficulty, members) * (hpScale or 1)))
	local attack = RaidCatalog.BossAttack(raidId, difficulty)
	local telegraph = raid.Telegraph
	if raid.ShieldHpFraction > 0 then
		-- Shield absorve Magnitude x ATK x ShieldAttackScale: dimensiona para (fração x HP máx.).
		local magnitude = raid.ShieldHpFraction * maxHp / (attack * CombatMath.Tuning.ShieldAttackScale)
		local effects: { Types.StatusApplication } = {}
		for _, effect in telegraph.Effects do
			if effect.Effect == "Shield" then
				table.insert(effects, E("Shield", effect.Chance, effect.DurationTicks, magnitude))
			else
				table.insert(effects, effect)
			end
		end
		local copy: Types.SkillDef = table.clone(telegraph)
		copy.Effects = effects
		telegraph = copy
	end
	return {
		Slot = 0,
		Kind = "Enemy",
		DefId = raid.BossDefId,
		Element = raid.Element,
		Rarity = "Legendary",
		Role = "Tank",
		IsBoss = true,
		IsAwakened = false,
		IsShiny = false,
		Level = BOSS_LEVEL[difficulty],
		Stats = {
			Attack = attack,
			Defense = BOSS_DEFENSE[difficulty],
			MaxHp = maxHp,
			Speed = raid.BossSpeed,
			CritChance = 0.05,
			CritDamage = 0.5,
		},
		Basic = raid.Basic,
		Ultimate = raid.Ultimate,
		Passive = nil,
		Telegraph = telegraph,
	}
end

-- Ajustes de Fase 1 (BattleParams.BossTuning).
function RaidCatalog.Phase1Tuning(raidId: string): BossTuningDef
	local tuning = table.clone(byId[raidId].Tuning)
	tuning.PoisonHpCap = RaidCatalog.PoisonHpCap
	return tuning
end

-- Ajustes de Fase 2 (CombatEngine.SetBossPhase): bônus globais + extras da raid.
function RaidCatalog.Phase2Tuning(raidId: string): (number, number, BossTuningDef)
	local phase2 = byId[raidId].Phase2
	return GameConstants.Raid.Phase2AttackBonus + phase2.AttackBonus,
		GameConstants.Raid.Phase2SpeedBonus + phase2.SpeedBonus,
		table.clone(phase2.Tuning)
end

-- =====================================================================
-- Loot
-- =====================================================================

local LOOT: { [string]: LootTable } = {
	Normal = {
		Gold = 6000,
		MarketShards = 15,
		AccountXp = 1200,
		Gear = { { Rarity = "Epic", Chance = 1 } },
		Crests = { { Rarity = "Rare", Chance = 0.6 } },
	},
	Hard = {
		Gold = 15000,
		MarketShards = 35,
		AccountXp = 2800,
		Gear = { { Rarity = "Legendary", Chance = 1 }, { Rarity = "Mythic", Chance = 0.05 } },
		Crests = { { Rarity = "Epic", Chance = 0.5 } },
	},
	Nightmare = {
		Gold = 40000,
		MarketShards = 70,
		AccountXp = 6000,
		Gear = { { Rarity = "Legendary", Chance = 1 }, { Rarity = "Mythic", Chance = 0.15 } },
		Crests = { { Rarity = "Epic", Chance = 0.8 }, { Rarity = "Mythic", Chance = 0.03 } },
	},
	Abyss = {
		Gold = 100000,
		MarketShards = 140,
		AccountXp = 12000,
		Gear = { { Rarity = "Mythic", Chance = 1 }, { Rarity = "Legendary", Chance = 0.5 } },
		Crests = { { Rarity = "Epic", Chance = 1 }, { Rarity = "Mythic", Chance = 0.35 } },
	},
}

function RaidCatalog.LootTable(difficulty: string): LootTable
	return LOOT[difficulty]
end

local RARITY_PT: { [string]: string } = {
	Rare = "Raro",
	Epic = "Épico",
	Legendary = "Lendário",
	Mythic = "Mítico",
}

local function percentText(chance: number): string
	if chance >= 1 then
		return "garantido"
	end
	return string.format("%d%%", math.floor(chance * 100 + 0.5))
end

-- Tabela de loot legível para a UI (exatamente as chances usadas em RollLoot).
function RaidCatalog.LootText(difficulty: string): string
	local table_ = LOOT[difficulty]
	local parts: { string } = {}
	for _, drop in table_.Gear do
		table.insert(parts, string.format("Equipamento %s %s", RARITY_PT[drop.Rarity], percentText(drop.Chance)))
	end
	for _, drop in table_.Crests do
		table.insert(parts, string.format("Brasão %s %s", RARITY_PT[drop.Rarity], percentText(drop.Chance)))
	end
	table.insert(parts, string.format("%d Market Shards", table_.MarketShards))
	table.insert(parts, string.format("%d Ouro", table_.Gold))
	if difficulty == "Abyss" then
		table.insert(parts, "Badge Raid Abyss")
	end
	return table.concat(parts, ", ")
end

local function idsOfRarity(order: { string }, byIdMap: { [string]: { Rarity: Rarity } }, rarity: Rarity): { string }
	local ids: { string } = {}
	for _, id in order do
		if byIdMap[id].Rarity == rarity then
			table.insert(ids, id)
		end
	end
	return ids
end

local function pickWeighted(weights: { [string]: number }, candidates: { string }, rng: RandomLike): string
	local total = 0
	for _, id in candidates do
		total += weights[id] or 1
	end
	local roll = rng:NextNumber() * total
	for _, id in candidates do
		roll -= weights[id] or 1
		if roll < 0 then
			return id
		end
	end
	return candidates[#candidates]
end

-- Rola o loot de UM jogador qualificado. Cada linha de Gear/Crest é independente; o Gear Mítico usa o peso da raid.
function RaidCatalog.RollLoot(raidId: string, difficulty: string, rng: RandomLike): LootResult
	local raid = byId[raidId]
	local loot = LOOT[difficulty]
	local result: LootResult = {
		GearIds = {},
		CrestIds = {},
		Bundle = { Gold = loot.Gold, MarketShards = loot.MarketShards, AccountXp = loot.AccountXp },
	}
	local gearById = (GearCatalog.ById :: any) :: { [string]: { Rarity: Rarity } }
	local crestById = (CrestCatalog.ById :: any) :: { [string]: { Rarity: Rarity } }
	for _, drop in loot.Gear do
		if drop.Chance >= 1 or rng:NextNumber() < drop.Chance then
			local candidates = idsOfRarity(GearCatalog.Order, gearById, drop.Rarity)
			if #candidates > 0 then
				local weights: { [string]: number } = if drop.Rarity == "Mythic" then raid.MythicWeights else {}
				table.insert(result.GearIds, pickWeighted(weights, candidates, rng))
			end
		end
	end
	for _, drop in loot.Crests do
		if drop.Chance >= 1 or rng:NextNumber() < drop.Chance then
			local candidates = idsOfRarity(CrestCatalog.Order, crestById, drop.Rarity)
			if #candidates > 0 then
				table.insert(result.CrestIds, candidates[rng:NextInteger(1, #candidates)])
			end
		end
	end
	return result
end

-- =====================================================================
-- Ranking anti-leech
-- =====================================================================

-- Qualificado = dano > 0 e participação >= MinDamageSharePercent do dano total da sala.
function RaidCatalog.Qualifies(damage: number, totalDamage: number): boolean
	if damage <= 0 or totalDamage <= 0 then
		return false
	end
	return damage / totalDamage * 100 >= GameConstants.Raid.MinDamageSharePercent
end

return RaidCatalog
