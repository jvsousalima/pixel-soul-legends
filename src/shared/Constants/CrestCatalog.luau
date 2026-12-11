--!strict
--[[
	CrestCatalog.luau — 3 Crests (Rare 2 slots, Epic 3, Mythic 4) + pool de 12 passivas roláveis — Agente 3 (ETAPA 2).

	- Cada slot de um Crest guarda uma CrestRoll { PassiveId, Percent }; o Percent é um StatModifier aditivo
	  (mesmo modelo do CombatMath: 0.10 = +10%; CritChance/CritDamage em pontos).
	- Sorteio ponderado por Weight (passivas fortes são mais raras). Nunca repete PassiveId no mesmo Crest.
	- Qualidade de rolagem por raridade: u' = q + (1 - q) * u (Epic/Mythic puxam o valor para a faixa alta).
	- Stat Lock: slots travados mantêm o Roll; custo do reroll = BaseRerollCost * (1 + travas * LockCostMultiplier)
	  * (1 + RerollCount * GameConstants.CrestSystem.RerollCountGrowth), com RerollCount limitado por
	  MaxRerollCountForCost.
	- Funções puras: tudo recebe o Random por parâmetro (determinístico para testes e para o servidor).
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")

type CrestDef = Types.CrestDef
type CrestPassiveDef = Types.CrestPassiveDef
type CrestRoll = Types.CrestRoll
type Rarity = Types.Rarity

local SLOTS = GameConstants.CrestSystem.SlotsByRarity :: { [string]: number }

local function passive(
	id: string,
	name: string,
	stat: Types.StatId,
	minPercent: number,
	maxPercent: number,
	weight: number
): CrestPassiveDef
	return { Id = id, Name = name, Stat = stat, MinPercent = minPercent, MaxPercent = maxPercent, Weight = weight }
end

local passiveDefs: { CrestPassiveDef } = {
	passive("fury_of_the_clan", "Fúria do Clã", "Attack", 0.04, 0.12, 100),
	passive("honed_edge", "Fio Afiado", "Attack", 0.03, 0.09, 100),
	passive("warlord_brand", "Marca do Senhor da Guerra", "Attack", 0.08, 0.18, 35),
	passive("stone_skin", "Pele de Pedra", "Defense", 0.04, 0.12, 100),
	passive("bulwark_vow", "Voto do Baluarte", "Defense", 0.06, 0.16, 60),
	passive("vital_spring", "Fonte Vital", "MaxHp", 0.05, 0.15, 100),
	passive("elder_vigor", "Vigor dos Anciões", "MaxHp", 0.08, 0.2, 50),
	passive("swift_step", "Passo Veloz", "Speed", 0.03, 0.08, 80),
	passive("wind_whisper", "Sussurro do Vento", "Speed", 0.04, 0.1, 45),
	passive("keen_eye", "Olho Atento", "CritChance", 0.02, 0.06, 70),
	passive("hunters_focus", "Foco do Caçador", "CritChance", 0.03, 0.08, 30),
	passive("crushing_fate", "Destino Esmagador", "CritDamage", 0.08, 0.25, 45),
}

local passiveCatalog = CombatMath.BuildCatalog(passiveDefs, function(def: CrestPassiveDef): string
	return def.Id
end)

local allPassiveIds: { string } = table.clone(passiveCatalog.Order)

-- Rare usa as 8 passivas mais comuns; Epic, 10; Mythic, as 12.
local function poolOf(count: number): { string }
	local ids: { string } = {}
	for index = 1, count do
		ids[index] = allPassiveIds[index]
	end
	return ids
end

local function crest(
	id: string,
	name: string,
	rarity: Rarity,
	pool: { string },
	baseCost: Types.CurrencyCost,
	lockMultiplier: number
): CrestDef
	return {
		Id = id,
		Name = name,
		Rarity = rarity,
		Slots = SLOTS[rarity],
		PoolIds = pool,
		BaseRerollCost = baseCost,
		LockCostMultiplier = lockMultiplier,
		SpriteKey = "",
	}
end

local crestDefs: { CrestDef } = {
	crest(
		"bronze_sigil_crest",
		"Brasão do Sigilo de Bronze",
		"Rare",
		poolOf(8),
		{ Currency = "Gold", Amount = 3000 },
		0.75
	),
	crest(
		"silver_dragon_crest",
		"Brasão do Dragão de Prata",
		"Epic",
		poolOf(10),
		{ Currency = "MarketShards", Amount = 20 },
		1
	),
	crest(
		"golden_sun_crest",
		"Brasão do Sol Dourado",
		"Mythic",
		poolOf(12),
		{ Currency = "MarketShards", Amount = 50 },
		1.25
	),
}

local crestCatalog = CombatMath.BuildCatalog(crestDefs, function(def: CrestDef): string
	return def.Id
end)

local CrestCatalog = {}

CrestCatalog.ById = crestCatalog.ById
CrestCatalog.Order = crestCatalog.Order
CrestCatalog.Passives = passiveCatalog

-- PassiveId -> StatId (para CombatMath.CrestModifiers).
local passiveStat: { [string]: Types.StatId } = {}
for _, id in passiveCatalog.Order do
	passiveStat[id] = passiveCatalog.ById[id].Stat
end
CrestCatalog.PassiveStat = table.freeze(passiveStat)

-- Viés de qualidade da rolagem por raridade (0 = uniforme em [Min, Max]).
CrestCatalog.RollQuality = table.freeze({ Rare = 0, Epic = 0.15, Mythic = 0.3 }) :: { [string]: number }

function CrestCatalog.Get(id: string): CrestDef?
	return CrestCatalog.ById[id]
end

function CrestCatalog.List(): { CrestDef }
	local list: { CrestDef } = {}
	for _, id in CrestCatalog.Order do
		table.insert(list, CrestCatalog.ById[id])
	end
	return list
end

-- Sorteio ponderado de uma passiva do pool, ignorando as já usadas (`excluded`). nil se não sobrou nenhuma.
function CrestCatalog.PickPassive(poolIds: { string }, rng: Random, excluded: { [string]: boolean }): CrestPassiveDef?
	local total = 0
	for _, id in poolIds do
		if excluded[id] ~= true then
			total += passiveCatalog.ById[id].Weight
		end
	end
	if total <= 0 then
		return nil
	end
	local target = rng:NextNumber() * total
	local last: CrestPassiveDef? = nil
	for _, id in poolIds do
		if excluded[id] ~= true then
			local def = passiveCatalog.ById[id]
			last = def
			if target < def.Weight then
				return def
			end
			target -= def.Weight
		end
	end
	return last
end

function CrestCatalog.RollValue(def: CrestPassiveDef, rarity: Rarity, rng: Random): number
	local quality = CrestCatalog.RollQuality[rarity] or 0
	local u = quality + (1 - quality) * rng:NextNumber()
	local value = def.MinPercent + (def.MaxPercent - def.MinPercent) * u
	return math.floor(value * 1000 + 0.5) / 1000
end

-- Rolls iniciais de um Crest (um por slot, sem PassiveId repetido).
function CrestCatalog.RollNew(def: CrestDef, rng: Random): { CrestRoll }
	local rolls: { CrestRoll } = {}
	local used: { [string]: boolean } = {}
	for _ = 1, def.Slots do
		local picked = CrestCatalog.PickPassive(def.PoolIds, rng, used)
		if picked == nil then
			break
		end
		used[picked.Id] = true
		table.insert(rolls, { PassiveId = picked.Id, Percent = CrestCatalog.RollValue(picked, def.Rarity, rng) })
	end
	return rolls
end

-- Valida o Stat Lock: índices inteiros únicos em 1..Slots e ao menos um slot livre.
function CrestCatalog.IsValidLock(def: CrestDef, lockedSlots: { number }): boolean
	local seen: { [number]: boolean } = {}
	for _, index in lockedSlots do
		if index ~= index or index % 1 ~= 0 or index < 1 or index > def.Slots or seen[index] then
			return false
		end
		seen[index] = true
	end
	return #lockedSlots < def.Slots
end

-- Reroll: mantém os Rolls dos slots travados e sorteia os demais (sem repetir PassiveId). nil se o lock é inválido.
function CrestCatalog.Reroll(
	def: CrestDef,
	current: { CrestRoll },
	lockedSlots: { number },
	rng: Random
): { CrestRoll }?
	if #current ~= def.Slots or not CrestCatalog.IsValidLock(def, lockedSlots) then
		return nil
	end
	local locked: { [number]: boolean } = {}
	local used: { [string]: boolean } = {}
	for _, index in lockedSlots do
		locked[index] = true
		used[current[index].PassiveId] = true
	end
	local result: { CrestRoll } = {}
	for index = 1, def.Slots do
		if locked[index] then
			local kept = current[index]
			result[index] = { PassiveId = kept.PassiveId, Percent = kept.Percent }
		else
			local picked = CrestCatalog.PickPassive(def.PoolIds, rng, used)
			if picked == nil then
				return nil
			end
			used[picked.Id] = true
			result[index] = { PassiveId = picked.Id, Percent = CrestCatalog.RollValue(picked, def.Rarity, rng) }
		end
	end
	return result
end

-- Custo do reroll: BaseRerollCost * (1 + travas * LockCostMultiplier) * (1 + RerollCount * CountGrowth).
function CrestCatalog.RerollCost(def: CrestDef, lockedCount: number, rerollCount: number): Types.CurrencyCost
	local system = GameConstants.CrestSystem
	local locks = math.max(0, math.floor(lockedCount))
	local count = math.clamp(math.floor(rerollCount), 0, system.MaxRerollCountForCost)
	local amount = def.BaseRerollCost.Amount
		* (1 + locks * def.LockCostMultiplier)
		* (1 + count * system.RerollCountGrowth)
	return { Currency = def.BaseRerollCost.Currency, Amount = math.max(1, math.floor(amount + 0.5)) }
end

return table.freeze(CrestCatalog)
