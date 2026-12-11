--!strict
--[[
	CombatMath.luau — Fórmulas puras de combate/progressão (Agente 3A).

	Sem APIs do Roblox: roda no servidor (CombatEngine/TeamService), na UI e no Lune.
	Onde há aleatoriedade, o chamador passa um `Random` (determinismo por batalha).

	Convenção de StatModifier.Percent (0.10 = +10%):
	- Attack, Defense, MaxHp, Speed: multiplicativo sobre o valor, somando os modificadores
	  do mesmo atributo (Valor * (1 + soma)).
	- CritChance, CritDamage: somados como pontos absolutos (0.05 = +5 pontos).
]]

local Types = require("../Types")
local GameConstants = require("../Constants/GameConstants")

type StatBlock = Types.StatBlock
type StatModifier = Types.StatModifier
type SkillDef = Types.SkillDef
type StatusApplication = Types.StatusApplication
type Element = Types.Element
type Rarity = Types.Rarity
type Role = Types.Role
type TargetRule = Types.TargetRule
type StatusEffectId = Types.StatusEffectId

export type CombatantKind = "Hero" | "Pet" | "Enemy"

-- Efeito de Gear com o valor final (Reforge e tetos aplicados). Um por Kind.
export type GearEffectResolved = {
	Kind: Types.GearEffectKind,
	Value: number,
}

-- Gear equipado como o CombatMath enxerga (sem depender do inventário).
export type EquippedGear = {
	Def: Types.GearDef,
	ReforgeLevel: number,
	Rolls: { Types.GearStatRoll },
}

-- Combatente já montado (stats finais) entregue ao CombatEngine.
export type CombatantSetup = {
	Slot: number,
	Kind: CombatantKind,
	DefId: string,
	Element: Element,
	Rarity: Rarity,
	Role: Role,
	IsBoss: boolean,
	IsAwakened: boolean,
	IsShiny: boolean,
	Level: number,
	Stats: StatBlock,
	Basic: SkillDef,
	Ultimate: SkillDef?,
	Passive: SkillDef?,
	Telegraph: SkillDef?,
	-- [ETAPA 2] Passivas de combate dos Gears equipados (já resolvidas por CombatMath.EquipmentEffects).
	-- nil/vazio = sem efeitos: a simulação fica idêntica à de uma equipe sem Gear.
	GearEffects: { GearEffectResolved }?,
}

export type TeamUpHeroRef = {
	HeroId: string,
	Element: Element,
}

local CombatMath = {}

-- =====================================================================
-- Ajustes de balanceamento próprios do combate [BASE: calibrar no playtest]
-- =====================================================================

CombatMath.Tuning = {
	-- Bônus por cópia extra da mesma unidade (soma sobre Attack/Defense/MaxHp), com teto de cópias.
	DuplicateBonusPerCopy = 0.02,
	MaxDuplicateCopies = 25,
	-- Multiplicador de atributos base por raridade.
	RarityStatMultiplier = {
		Common = 1.0,
		Rare = 1.15,
		Epic = 1.35,
		Legendary = 1.65,
		Mythic = 2.05,
		Secret = 2.6,
		Divine = 3.3,
	} :: { [Rarity]: number },
	-- Crescimento por nível, como fração do atributo base (ver BuildRoleStats).
	GrowthAttack = 0.10,
	GrowthDefense = 0.08,
	GrowthMaxHp = 0.12,
	-- Poder: peso ofensivo e defensivo do Power Rating.
	PowerOffenseWeight = 4,
	PowerBulkWeight = 0.4,
	-- Pet: ataque base (nível 1, Comum) e crescimento por nível.
	PetBaseAttack = 20,
	PetGrowthAttack = 0.08,
	-- Inimigos: crescimento por nível (mesmas frações dos heróis).
	EnemyGrowthAttack = 0.10,
	EnemyGrowthDefense = 0.08,
	EnemyGrowthMaxHp = 0.12,
	-- Status: Shield absorve Magnitude * ATK do aplicador * ShieldAttackScale; Burn/Regen: Magnitude * ATK
	-- do aplicador por intervalo; Poison: Magnitude * MaxHp do alvo por intervalo (em passos de simulação).
	ShieldAttackScale = 3,
	StatusIntervalTicks = 5,
	-- Veneno contra chefes e duração de controle contra chefes.
	BossPoisonFactor = 0.25,
	BossControlDurationFactor = 0.5,
	-- Time de referência para RecommendedPower: 4 heróis Raros (DPS, DPS, Tank, Support).
	ReferenceRarity = "Rare" :: Rarity,
	-- [ETAPA 2] Tetos do valor TOTAL de cada passiva de Gear (soma de vários itens + Reforge).
	-- Revive: fração do HP máx. ao reviver; BurnAoe: fração do ATK por pulso; StartShield: fração do HP máx.;
	-- Lifesteal: fração do dano; CritSurge: pontos de CritChance; SpeedAura: fração de Speed da equipe.
	GearEffectCaps = {
		Revive = 0.8,
		BurnAoe = 0.5,
		StartShield = 0.6,
		Lifesteal = 0.3,
		CritSurge = 0.25,
		SpeedAura = 0.25,
	} :: { [string]: number }, -- chave string: o luau-lsp 1.70 não indexa mapas com chave de união de literais
}

-- Ordem fixa de resolução/execução das passivas de Gear (determinismo).
local GEAR_EFFECT_ORDER: { Types.GearEffectKind } = {
	"Revive",
	"BurnAoe",
	"StartShield",
	"Lifesteal",
	"CritSurge",
	"SpeedAura",
}
CombatMath.GearEffectOrder = table.freeze(GEAR_EFFECT_ORDER)

local RoleBase: { [Role]: StatBlock } = {
	Tank = { Attack = 12, Defense = 18, MaxHp = 140, Speed = 90, CritChance = 0.05, CritDamage = 0.5 },
	DPS = { Attack = 22, Defense = 8, MaxHp = 80, Speed = 110, CritChance = 0.1, CritDamage = 0.5 },
	Support = { Attack = 14, Defense = 10, MaxHp = 95, Speed = 105, CritChance = 0.05, CritDamage = 0.5 },
}

local function round1(value: number): number
	return math.floor(value * 10 + 0.5) / 10
end

local function clamp(value: number, min: number, max: number): number
	if value < min then
		return min
	end
	if value > max then
		return max
	end
	return value
end

-- Atributos base (nível 1) e crescimento por nível de um papel numa raridade.
function CombatMath.BuildRoleStats(role: Role, rarity: Rarity): (StatBlock, StatBlock)
	local template = RoleBase[role]
	local mult = CombatMath.Tuning.RarityStatMultiplier[rarity]
	local base: StatBlock = {
		Attack = round1(template.Attack * mult),
		Defense = round1(template.Defense * mult),
		MaxHp = round1(template.MaxHp * mult),
		Speed = template.Speed,
		CritChance = template.CritChance,
		CritDamage = template.CritDamage,
	}
	local growth: StatBlock = {
		Attack = round1(base.Attack * CombatMath.Tuning.GrowthAttack),
		Defense = round1(base.Defense * CombatMath.Tuning.GrowthDefense),
		MaxHp = round1(base.MaxHp * CombatMath.Tuning.GrowthMaxHp),
		Speed = 0,
		CritChance = 0,
		CritDamage = 0,
	}
	return base, growth
end

-- =====================================================================
-- Construtores de habilidades e catálogos (usados pelos *Catalog.luau)
-- =====================================================================

function CombatMath.Effect(
	effect: StatusEffectId,
	chance: number,
	durationTicks: number,
	magnitude: number
): StatusApplication
	return { Effect = effect, Chance = chance, DurationTicks = durationTicks, Magnitude = magnitude }
end

local NO_EFFECTS: { StatusApplication } = {}

function CombatMath.BasicSkill(
	id: string,
	name: string,
	description: string,
	target: TargetRule,
	power: number,
	effects: { StatusApplication }?
): SkillDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Kind = "Basic",
		Target = target,
		PowerMultiplier = power,
		HealMultiplier = 0,
		EnergyCost = 0,
		CooldownTicks = 0,
		Effects = effects or NO_EFFECTS,
		CanInterrupt = false,
	}
end

function CombatMath.UltimateSkill(
	id: string,
	name: string,
	description: string,
	target: TargetRule,
	power: number,
	heal: number,
	effects: { StatusApplication }?,
	canInterrupt: boolean
): SkillDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Kind = "Ultimate",
		Target = target,
		PowerMultiplier = power,
		HealMultiplier = heal,
		EnergyCost = GameConstants.Combat.MaxEnergy,
		CooldownTicks = 0,
		Effects = effects or NO_EFFECTS,
		CanInterrupt = canInterrupt,
	}
end

-- Passiva: aplicada como status permanente no início da batalha (Effects com Chance 1).
function CombatMath.PassiveSkill(
	id: string,
	name: string,
	description: string,
	target: TargetRule,
	effects: { StatusApplication }
): SkillDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Kind = "Passive",
		Target = target,
		PowerMultiplier = 0,
		HealMultiplier = 0,
		EnergyCost = 0,
		CooldownTicks = 0,
		Effects = effects,
		CanInterrupt = false,
	}
end

-- Habilidade periódica (pet): dispara sozinha a cada cooldownTicks passos de simulação.
function CombatMath.PeriodicSkill(
	id: string,
	name: string,
	description: string,
	target: TargetRule,
	power: number,
	heal: number,
	cooldownTicks: number,
	effects: { StatusApplication }?
): SkillDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Kind = "Basic",
		Target = target,
		PowerMultiplier = power,
		HealMultiplier = heal,
		EnergyCost = 0,
		CooldownTicks = cooldownTicks,
		Effects = effects or NO_EFFECTS,
		CanInterrupt = false,
	}
end

-- Ataque carregado de chefe: abre a janela de Interrupt. CooldownTicks = intervalo entre telegraphs.
function CombatMath.TelegraphSkill(
	id: string,
	name: string,
	description: string,
	target: TargetRule,
	power: number,
	cooldownTicks: number,
	effects: { StatusApplication }?
): SkillDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Kind = "Ultimate",
		Target = target,
		PowerMultiplier = power,
		HealMultiplier = 0,
		EnergyCost = 0,
		CooldownTicks = cooldownTicks,
		Effects = effects or NO_EFFECTS,
		CanInterrupt = false,
	}
end

local function deepFreeze(value: any)
	if type(value) == "table" and not table.isfrozen(value) then
		for _, child in value do
			deepFreeze(child)
		end
		table.freeze(value)
	end
end

-- Monta um Catalog<T> congelado a partir de uma lista (a ordem da lista vira Catalog.Order).
function CombatMath.BuildCatalog<T>(defs: { T }, idOf: (T) -> string): Types.Catalog<T>
	local byId: { [string]: T } = {}
	local order: { string } = {}
	for _, def in defs do
		local id = idOf(def)
		assert(byId[id] == nil, "id duplicado no catálogo: " .. id)
		byId[id] = def
		table.insert(order, id)
	end
	local catalog: Types.Catalog<T> = { ById = byId, Order = order }
	deepFreeze(catalog)
	return catalog
end

-- =====================================================================
-- Atributos finais
-- =====================================================================

local function copyStats(stats: StatBlock): StatBlock
	return {
		Attack = stats.Attack,
		Defense = stats.Defense,
		MaxHp = stats.MaxHp,
		Speed = stats.Speed,
		CritChance = stats.CritChance,
		CritDamage = stats.CritDamage,
	}
end

CombatMath.CopyStats = copyStats

-- Atributos de um herói: base + crescimento, bônus de cópias e multiplicador de Awakening.
function CombatMath.HeroStatsAt(
	def: Types.HeroDef,
	level: number,
	duplicates: number,
	awakening: Types.AwakeningDef?
): StatBlock
	local lvl = clamp(math.floor(level), 1, GameConstants.Progression.MaxHeroLevelAwakened)
	local copies = clamp(math.floor(duplicates), 0, CombatMath.Tuning.MaxDuplicateCopies)
	local mult = (1 + CombatMath.Tuning.DuplicateBonusPerCopy * copies)
	if awakening ~= nil then
		mult *= awakening.StatMultiplier
	end
	local steps = lvl - 1
	return {
		Attack = (def.BaseStats.Attack + def.GrowthPerLevel.Attack * steps) * mult,
		Defense = (def.BaseStats.Defense + def.GrowthPerLevel.Defense * steps) * mult,
		MaxHp = (def.BaseStats.MaxHp + def.GrowthPerLevel.MaxHp * steps) * mult,
		Speed = def.BaseStats.Speed + def.GrowthPerLevel.Speed * steps,
		CritChance = clamp(
			def.BaseStats.CritChance + def.GrowthPerLevel.CritChance * steps,
			0,
			GameConstants.Combat.CritChanceCap
		),
		CritDamage = def.BaseStats.CritDamage + def.GrowthPerLevel.CritDamage * steps,
	}
end

-- Atributos do pet (só o Attack importa para a habilidade; o pet não é alvo no combate).
function CombatMath.PetStatsAt(def: Types.PetDef, level: number, isShiny: boolean): StatBlock
	local lvl = clamp(math.floor(level), 1, GameConstants.Progression.MaxPetLevel)
	local attack = CombatMath.Tuning.PetBaseAttack
		* CombatMath.Tuning.RarityStatMultiplier[def.Rarity]
		* (1 + CombatMath.Tuning.PetGrowthAttack * (lvl - 1))
	if isShiny then
		attack *= def.ShinyMultiplier
	end
	return {
		Attack = attack,
		Defense = 0,
		MaxHp = 1,
		Speed = 100,
		CritChance = 0.05,
		CritDamage = GameConstants.Combat.BaseCritDamage,
	}
end

-- Modificadores de equipe de um pet (a versão Shiny multiplica a força das passivas).
function CombatMath.PetModifiers(def: Types.PetDef, isShiny: boolean): { StatModifier }
	local result: { StatModifier } = {}
	local factor = if isShiny then def.ShinyMultiplier else 1
	for _, modifier in def.TeamModifiers do
		table.insert(result, { Stat = modifier.Stat, Percent = modifier.Percent * factor })
	end
	return result
end

-- Aplica modificadores (Team-Ups, Pet, Index) e devolve um StatBlock novo.
function CombatMath.ApplyModifiers(stats: StatBlock, modifiers: { StatModifier }): StatBlock
	local attack, defense, maxHp, speed, critChance, critDamage = 0, 0, 0, 0, 0, 0
	for _, modifier in modifiers do
		local stat = modifier.Stat
		if stat == "Attack" then
			attack += modifier.Percent
		elseif stat == "Defense" then
			defense += modifier.Percent
		elseif stat == "MaxHp" then
			maxHp += modifier.Percent
		elseif stat == "Speed" then
			speed += modifier.Percent
		elseif stat == "CritChance" then
			critChance += modifier.Percent
		else
			critDamage += modifier.Percent
		end
	end
	return {
		Attack = stats.Attack * (1 + attack),
		Defense = stats.Defense * (1 + defense),
		MaxHp = stats.MaxHp * (1 + maxHp),
		Speed = stats.Speed * (1 + speed),
		CritChance = clamp(stats.CritChance + critChance, 0, GameConstants.Combat.CritChanceCap),
		CritDamage = stats.CritDamage + critDamage,
	}
end

-- =====================================================================
-- Gear e Crest [ETAPA 2]
-- =====================================================================

-- Nível de Reforge saneado (0..max).
function CombatMath.ClampReforge(level: number, maxReforge: number): number
	if level ~= level then
		return 0
	end
	return clamp(math.floor(level), 0, maxReforge)
end

-- Modificadores de UM Gear: BaseModifiers * (1 + ReforgePerLevel * nível) + rolls da instância.
function CombatMath.GearModifiers(
	def: Types.GearDef,
	reforgeLevel: number,
	rolls: { Types.GearStatRoll }
): { StatModifier }
	local level = CombatMath.ClampReforge(reforgeLevel, def.MaxReforge)
	local factor = 1 + GameConstants.GearSystem.ReforgePerLevel * level
	local result: { StatModifier } = {}
	for _, modifier in def.BaseModifiers do
		table.insert(result, { Stat = modifier.Stat, Percent = modifier.Percent * factor })
	end
	for _, roll in rolls do
		table.insert(result, { Stat = roll.Stat, Percent = roll.Percent })
	end
	return result
end

-- Valor de uma passiva de Gear no nível de Reforge (sem teto de soma; o teto vem em EquipmentEffects).
function CombatMath.GearEffectValue(effect: Types.GearEffect, reforgeLevel: number, maxReforge: number): number
	local level = CombatMath.ClampReforge(reforgeLevel, maxReforge)
	return effect.Value * (1 + effect.ScalePerReforge * level)
end

-- Modificadores das passivas roladas de um Crest. `passiveStat` mapeia PassiveId -> StatId.
function CombatMath.CrestModifiers(
	rolls: { Types.CrestRoll },
	passiveStat: { [string]: Types.StatId }
): { StatModifier }
	local result: { StatModifier } = {}
	for _, roll in rolls do
		local stat: Types.StatId? = passiveStat[roll.PassiveId]
		if stat ~= nil then
			local modifier: StatModifier = { Stat = stat, Percent = roll.Percent }
			table.insert(result, modifier)
		end
	end
	return result
end

-- Todos os modificadores de equipamento de um herói (Gears + Crest), em ordem estável.
function CombatMath.EquipmentModifiers(
	gears: { EquippedGear },
	crestRolls: { Types.CrestRoll }?,
	passiveStat: { [string]: Types.StatId }
): { StatModifier }
	local result: { StatModifier } = {}
	for _, gear in gears do
		for _, modifier in CombatMath.GearModifiers(gear.Def, gear.ReforgeLevel, gear.Rolls) do
			table.insert(result, modifier)
		end
	end
	if crestRolls ~= nil then
		for _, modifier in CombatMath.CrestModifiers(crestRolls, passiveStat) do
			table.insert(result, modifier)
		end
	end
	return result
end

-- Passivas de combate dos Gears de um herói: UMA entrada por Kind, em GearEffectOrder.
-- Revive usa o maior valor (só dispara 1x por batalha); os demais somam, limitados por Tuning.GearEffectCaps.
function CombatMath.EquipmentEffects(gears: { EquippedGear }): { GearEffectResolved }
	local totals: { [Types.GearEffectKind]: number } = {}
	for _, gear in gears do
		local effect = gear.Def.Effect
		if effect ~= nil then
			local value = CombatMath.GearEffectValue(effect, gear.ReforgeLevel, gear.Def.MaxReforge)
			local current = totals[effect.Kind]
			if effect.Kind == "Revive" then
				totals[effect.Kind] = math.max(current or 0, value)
			else
				totals[effect.Kind] = (current or 0) + value
			end
		end
	end
	local result: { GearEffectResolved } = {}
	for _, kind: Types.GearEffectKind in GEAR_EFFECT_ORDER do
		local total = totals[kind]
		if total ~= nil and total > 0 then
			local resolved: GearEffectResolved = {
				Kind = kind,
				Value = math.min(total, CombatMath.Tuning.GearEffectCaps[kind]),
			}
			table.insert(result, resolved)
		end
	end
	return result
end

-- Atributos de um inimigo no nível dado (EnemyDef só traz o nível 1).
function CombatMath.EnemyStatsAt(def: Types.EnemyDef, level: number): StatBlock
	local steps = math.max(1, math.floor(level)) - 1
	return {
		Attack = def.BaseStats.Attack * (1 + CombatMath.Tuning.EnemyGrowthAttack * steps),
		Defense = def.BaseStats.Defense * (1 + CombatMath.Tuning.EnemyGrowthDefense * steps),
		MaxHp = def.BaseStats.MaxHp * (1 + CombatMath.Tuning.EnemyGrowthMaxHp * steps),
		Speed = def.BaseStats.Speed,
		CritChance = def.BaseStats.CritChance,
		CritDamage = def.BaseStats.CritDamage,
	}
end

-- =====================================================================
-- Dano
-- =====================================================================

local StrongAgainst: { [Element]: { [Element]: boolean } } = {}
for _, attacker: Element in GameConstants.Element.Order do
	local set: { [Element]: boolean } = {}
	for _, target: Element in GameConstants.Element.StrongAgainst[attacker] do
		set[target] = true
	end
	StrongAgainst[attacker] = set
end

-- Multiplicador elemental do atacante contra o defensor. Luz x Trevas é vantagem mútua.
function CombatMath.ElementMultiplier(attacker: Element, defender: Element): number
	if StrongAgainst[attacker][defender] == true then
		return GameConstants.Element.AdvantageMultiplier
	end
	if StrongAgainst[defender][attacker] == true then
		return GameConstants.Element.DisadvantageMultiplier
	end
	return 1
end

-- Mitigação por defesa: dano * Scaling / (Scaling + Defesa).
function CombatMath.Mitigate(rawDamage: number, defense: number): number
	local scaling = GameConstants.Combat.DefenseScaling
	return rawDamage * scaling / (scaling + math.max(0, defense))
end

function CombatMath.ClampCritChance(chance: number): number
	return clamp(chance, 0, GameConstants.Combat.CritChanceCap)
end

function CombatMath.RollCrit(rng: Random, critChance: number): boolean
	return rng:NextNumber() < CombatMath.ClampCritChance(critChance)
end

-- Dano final (inteiro, >= MinDamage).
function CombatMath.ComputeDamage(
	attack: number,
	powerMultiplier: number,
	defense: number,
	elementMultiplier: number,
	isCrit: boolean,
	critDamage: number,
	bonusMultiplier: number
): number
	local raw = attack * powerMultiplier * elementMultiplier * bonusMultiplier
	if isCrit then
		raw *= 1 + critDamage
	end
	local mitigated = CombatMath.Mitigate(raw, defense)
	return math.max(GameConstants.Combat.MinDamage, math.floor(mitigated + 0.5))
end

-- =====================================================================
-- Poder (Power Rating)
-- =====================================================================

function CombatMath.PowerOfStats(stats: StatBlock): number
	local critChance = CombatMath.ClampCritChance(stats.CritChance)
	local offense = stats.Attack * (1 + critChance * stats.CritDamage) * (stats.Speed / 100)
	local bulk = stats.MaxHp * (1 + stats.Defense / GameConstants.Combat.DefenseScaling)
	return math.floor(offense * CombatMath.Tuning.PowerOffenseWeight + bulk * CombatMath.Tuning.PowerBulkWeight + 0.5)
end

-- Soma o poder dos heróis e do pet (stats finais, com Team-Ups/Pet/Index já aplicados).
function CombatMath.TeamPower(heroStats: { StatBlock }, petStats: StatBlock?): number
	local total = 0
	for _, stats in heroStats do
		total += CombatMath.PowerOfStats(stats)
	end
	if petStats ~= nil then
		total += CombatMath.PowerOfStats(petStats)
	end
	return total
end

-- Poder de um time de referência (4 heróis Raros: DPS, DPS, Tank, Support) num nível.
-- Base do RecommendedPower dos estágios.
function CombatMath.ReferenceTeamPower(level: number): number
	local roles: { Role } = { "DPS", "DPS", "Tank", "Support" }
	local list: { StatBlock } = {}
	for _, role: Role in roles do
		local base, growth = CombatMath.BuildRoleStats(role, CombatMath.Tuning.ReferenceRarity)
		local steps = math.max(1, math.floor(level)) - 1
		table.insert(list, {
			Attack = base.Attack + growth.Attack * steps,
			Defense = base.Defense + growth.Defense * steps,
			MaxHp = base.MaxHp + growth.MaxHp * steps,
			Speed = base.Speed,
			CritChance = base.CritChance,
			CritDamage = base.CritDamage,
		})
	end
	return CombatMath.TeamPower(list, nil)
end

-- =====================================================================
-- Team-Ups
-- =====================================================================

-- Team-Ups ativos: por herói específico (todos presentes) ou por elemento (quantidade mínima).
function CombatMath.ActiveTeamUps(
	heroes: { TeamUpHeroRef },
	catalog: Types.Catalog<Types.TeamUpDef>
): { Types.TeamUpDef }
	local present: { [string]: boolean } = {}
	local elementCount: { [Element]: number } = {}
	for _, hero in heroes do
		present[hero.HeroId] = true
		elementCount[hero.Element] = (elementCount[hero.Element] or 0) + 1
	end
	local active: { Types.TeamUpDef } = {}
	for _, id in catalog.Order do
		local def = catalog.ById[id]
		local matches = true
		if #def.RequiredHeroIds > 0 then
			for _, heroId in def.RequiredHeroIds do
				if not present[heroId] then
					matches = false
					break
				end
			end
		end
		local requiredElement: Element? = def.RequiredElement
		if requiredElement ~= nil then
			if matches then
				matches = (elementCount[requiredElement] or 0) >= def.RequiredElementCount
			end
		elseif #def.RequiredHeroIds == 0 then
			matches = false
		end
		if matches then
			table.insert(active, def)
		end
	end
	return active
end

function CombatMath.TeamUpModifiers(teamUps: { Types.TeamUpDef }): { StatModifier }
	local result: { StatModifier } = {}
	for _, teamUp in teamUps do
		for _, modifier in teamUp.Modifiers do
			table.insert(result, modifier)
		end
	end
	return result
end

-- =====================================================================
-- Curvas de progressão (GameConstants.Progression)
-- =====================================================================

-- XP de conta necessário para sair do nível `level` para o seguinte.
function CombatMath.AccountXpToNext(level: number): number
	local lvl = math.max(1, math.floor(level))
	return math.floor(GameConstants.Progression.AccountXpBase * lvl ^ GameConstants.Progression.AccountXpExponent)
end

-- Ouro para subir um herói do nível `level` para `level + 1`.
function CombatMath.HeroLevelGoldCost(level: number): number
	local lvl = math.max(1, math.floor(level))
	return math.floor(
		GameConstants.Progression.HeroLevelGoldBase * lvl ^ GameConstants.Progression.HeroLevelGoldExponent
	)
end

-- Ouro total para subir `levels` níveis a partir de `fromLevel`.
function CombatMath.HeroLevelGoldCostRange(fromLevel: number, levels: number): number
	local total = 0
	for offset = 0, math.max(0, math.floor(levels)) - 1 do
		total += CombatMath.HeroLevelGoldCost(fromLevel + offset)
	end
	return total
end

-- Ouro para subir um pet do nível `level` para `level + 1`.
function CombatMath.PetLevelGoldCost(level: number): number
	local lvl = math.max(1, math.floor(level))
	return math.floor(GameConstants.Progression.PetLevelGoldBase * lvl ^ GameConstants.Progression.PetLevelGoldExponent)
end

function CombatMath.PetLevelGoldCostRange(fromLevel: number, levels: number): number
	local total = 0
	for offset = 0, math.max(0, math.floor(levels)) - 1 do
		total += CombatMath.PetLevelGoldCost(fromLevel + offset)
	end
	return total
end

function CombatMath.MaxHeroLevel(isAwakened: boolean): number
	return if isAwakened then GameConstants.Progression.MaxHeroLevelAwakened else GameConstants.Progression.MaxHeroLevel
end

-- =====================================================================
-- Estágios
-- =====================================================================

-- Índice global de um estágio da campanha: (capítulo - 1) * StagesPerChapter + estágio.
function CombatMath.GlobalStageIndex(chapter: number, stage: number): number
	return (chapter - 1) * GameConstants.Progression.StagesPerChapter + stage
end

-- Inverso de GlobalStageIndex (índice >= 1).
function CombatMath.StageFromIndex(index: number): (number, number)
	local per = GameConstants.Progression.StagesPerChapter
	return (index - 1) // per + 1, (index - 1) % per + 1
end

-- Efeitos benéficos aplicam-se aos aliados; usado pela UI e pelo engine.
local BeneficialEffects: { [StatusEffectId]: boolean } = {
	Shield = true,
	Regen = true,
	AttackUp = true,
	DefenseUp = true,
	SpeedUp = true,
}

function CombatMath.IsBeneficial(effect: StatusEffectId): boolean
	return BeneficialEffects[effect] == true
end

return table.freeze(CombatMath)
