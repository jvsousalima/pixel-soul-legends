--!strict
--[[
	GearCatalog.luau — 12 equipamentos de Raid (4 slots x 3 raridades) — Agente 3 (ETAPA 2).

	- Slots: Weapon, Armor, Accessory, Relic; em cada um, um item Epic, um Legendary e um Mythic.
	- BaseModifiers seguem o modelo de StatModifier (0.10 = +10% aditivo; CritChance/CritDamage em pontos).
	  Cada nível de Reforge soma GameConstants.GearSystem.ReforgePerLevel (12%) do valor base.
	- Effect: passiva real executada pelo CombatEngine (Revive, BurnAoe, StartShield, Lifesteal, CritSurge,
	  SpeedAura). Value é o valor no Reforge 0; ScalePerReforge é o ganho por nível (fração do Value).
	- SpriteKey vazio: o AssetRegistry ainda não tem ícones de Gear (nunca inventamos rbxassetid); a UI usa o
	  fallback procedural por raridade enquanto não houver arte.
	- Funções puras (sem APIs do Roblox): Get, List, BySlot, ReforgeCost, EffectiveModifiers, EffectiveEffect,
	  RollInstance (rolls por instância, determinístico dado um Random).
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")

type GearDef = Types.GearDef
type GearSlot = Types.GearSlot
type GearEffect = Types.GearEffect
type GearEffectKind = Types.GearEffectKind
type Rarity = Types.Rarity
type StatModifier = Types.StatModifier

local MAX_REFORGE = GameConstants.GearSystem.MaxReforge

local function gear(
	id: string,
	name: string,
	description: string,
	slot: GearSlot,
	rarity: Rarity,
	modifiers: { StatModifier },
	effectKind: GearEffectKind,
	effectValue: number,
	effectScale: number
): GearDef
	return {
		Id = id,
		Name = name,
		Description = description,
		Slot = slot,
		Rarity = rarity,
		BaseModifiers = modifiers,
		Passive = nil,
		Effect = { Kind = effectKind, Value = effectValue, ScalePerReforge = effectScale },
		MaxReforge = MAX_REFORGE,
		SpriteKey = "",
	}
end

local definitions: { GearDef } = {
	-- Weapon
	gear(
		"ember_fang_blade",
		"Lâmina Presa-de-Brasa",
		"Forjada nas brasas do Clã da Cinza: a cada segundo, queima todos os inimigos.",
		"Weapon",
		"Epic",
		{ { Stat = "Attack", Percent = 0.1 } },
		"BurnAoe",
		0.1,
		0.06
	),
	gear(
		"windcutter_katana",
		"Katana Corta-Vento",
		"Lâmina fina que encontra o ponto fraco: aumenta a chance de crítico de quem a empunha.",
		"Weapon",
		"Legendary",
		{ { Stat = "Attack", Percent = 0.12 }, { Stat = "CritDamage", Percent = 0.15 } },
		"CritSurge",
		0.08,
		0.06
	),
	gear(
		"soulrend_halberd",
		"Alabarda Rasga-Alma",
		"Alabarda ancestral que devolve parte do dano causado como vida.",
		"Weapon",
		"Mythic",
		{ { Stat = "Attack", Percent = 0.2 }, { Stat = "CritChance", Percent = 0.05 } },
		"Lifesteal",
		0.08,
		0.05
	),
	-- Armor
	gear(
		"ironbark_hauberk",
		"Cota de Casca-de-Ferro",
		"Armadura de casca endurecida: começa a batalha com um escudo de energia.",
		"Armor",
		"Epic",
		{ { Stat = "MaxHp", Percent = 0.12 }, { Stat = "Defense", Percent = 0.08 } },
		"StartShield",
		0.15,
		0.05
	),
	gear(
		"tidewall_plate",
		"Peitoral Muralha-da-Maré",
		"Placas de coral laqueado que sugam a energia vital dos golpes desferidos.",
		"Armor",
		"Legendary",
		{ { Stat = "MaxHp", Percent = 0.16 }, { Stat = "Defense", Percent = 0.12 } },
		"Lifesteal",
		0.05,
		0.05
	),
	gear(
		"solar_phoenix_cloak",
		"Manto da Fênix Solar",
		"Manto de penas rubras: ao cair em combate, renasce uma vez com parte da vida.",
		"Armor",
		"Mythic",
		{ { Stat = "MaxHp", Percent = 0.22 }, { Stat = "Defense", Percent = 0.15 } },
		"Revive",
		0.35,
		0.04
	),
	-- Accessory
	gear(
		"stormcaller_band",
		"Faixa do Chamador de Tempestades",
		"Faixa trançada com fios de relâmpago: acelera toda a equipe.",
		"Accessory",
		"Epic",
		{ { Stat = "Speed", Percent = 0.08 } },
		"SpeedAura",
		0.05,
		0.06
	),
	gear(
		"crimson_focus_charm",
		"Amuleto do Foco Carmesim",
		"Amuleto de jade vermelho que afia a mira do portador.",
		"Accessory",
		"Legendary",
		{ { Stat = "CritChance", Percent = 0.06 }, { Stat = "CritDamage", Percent = 0.2 } },
		"CritSurge",
		0.06,
		0.06
	),
	gear(
		"dawn_signet",
		"Selo da Aurora",
		"Selo dos guardiões do amanhecer: o ritmo da equipe inteira se eleva.",
		"Accessory",
		"Mythic",
		{ { Stat = "Attack", Percent = 0.1 }, { Stat = "MaxHp", Percent = 0.1 } },
		"SpeedAura",
		0.1,
		0.05
	),
	-- Relic
	gear(
		"ashen_censer",
		"Incensário de Cinzas",
		"Incensário ritual cujas cinzas ardentes consomem os inimigos a cada segundo.",
		"Relic",
		"Epic",
		{ { Stat = "Defense", Percent = 0.1 } },
		"BurnAoe",
		0.08,
		0.06
	),
	gear(
		"hollow_moon_orb",
		"Orbe da Lua Oca",
		"Orbe lunar que envolve o portador num escudo de luz no início da luta.",
		"Relic",
		"Legendary",
		{ { Stat = "MaxHp", Percent = 0.14 }, { Stat = "Speed", Percent = 0.05 } },
		"StartShield",
		0.18,
		0.05
	),
	gear(
		"heaven_seal_scroll",
		"Pergaminho do Selo Celeste",
		"Pergaminho proibido: um último fôlego traz o portador de volta uma vez por batalha.",
		"Relic",
		"Mythic",
		{ { Stat = "MaxHp", Percent = 0.12 }, { Stat = "Attack", Percent = 0.08 } },
		"Revive",
		0.35,
		0.04
	),
}

local catalog = CombatMath.BuildCatalog(definitions, function(def: GearDef): string
	return def.Id
end)

local GearCatalog = {}

GearCatalog.ById = catalog.ById
GearCatalog.Order = catalog.Order
local SLOT_LIST: { GearSlot } = { "Weapon", "Armor", "Accessory", "Relic" }
GearCatalog.Slots = table.freeze(SLOT_LIST)

-- Rolls extras por instância: quantidade por raridade e faixa de Percent (aditivos, sem escala de Reforge).
GearCatalog.RollCountByRarity = table.freeze({ Epic = 1, Legendary = 2, Mythic = 3 }) :: { [string]: number }
GearCatalog.RollMinPercent = 0.02
GearCatalog.RollMaxPercent = 0.05
local ROLLABLE_STATS: { Types.StatId } = { "Attack", "Defense", "MaxHp", "Speed", "CritChance", "CritDamage" }
GearCatalog.RollableStats = table.freeze(ROLLABLE_STATS)

function GearCatalog.Get(id: string): GearDef?
	return GearCatalog.ById[id]
end

-- Todos os Gears na ordem do catálogo.
function GearCatalog.List(): { GearDef }
	local list: { GearDef } = {}
	for _, id in GearCatalog.Order do
		table.insert(list, GearCatalog.ById[id])
	end
	return list
end

function GearCatalog.BySlot(slot: GearSlot): { GearDef }
	local list: { GearDef } = {}
	for _, id in GearCatalog.Order do
		local def = GearCatalog.ById[id]
		if def.Slot == slot then
			table.insert(list, def)
		end
	end
	return list
end

-- Custo do Reforge do nível atual `level` para `level + 1` (nil se já está no máximo ou nível inválido).
-- Gold = floor(GoldBase * (L+1)^GoldExponent); MarketShards = floor(ShardBase * (L+1)^ShardExponent).
function GearCatalog.ReforgeCost(level: number, maxReforge: number?): { Types.CurrencyCost }?
	local limit = maxReforge or MAX_REFORGE
	if level ~= level or level < 0 or level % 1 ~= 0 or level >= limit then
		return nil
	end
	local system = GameConstants.GearSystem
	local step = level + 1
	local gold: Types.CurrencyCost = {
		Currency = "Gold",
		Amount = math.floor(system.ReforgeGoldBase * step ^ system.ReforgeGoldExponent),
	}
	local shards: Types.CurrencyCost = {
		Currency = "MarketShards",
		Amount = math.floor(system.ReforgeShardBase * step ^ system.ReforgeShardExponent),
	}
	return { gold, shards }
end

-- Modificadores efetivos (BaseModifiers x Reforge + rolls da instância).
function GearCatalog.EffectiveModifiers(
	def: GearDef,
	reforgeLevel: number,
	rolls: { Types.GearStatRoll }?
): { StatModifier }
	return CombatMath.GearModifiers(def, reforgeLevel, rolls or {})
end

-- Passiva efetiva (valor já escalado pelo Reforge) ou nil.
function GearCatalog.EffectiveEffect(def: GearDef, reforgeLevel: number): CombatMath.GearEffectResolved?
	local effect = def.Effect
	if effect == nil then
		return nil
	end
	return { Kind = effect.Kind, Value = CombatMath.GearEffectValue(effect, reforgeLevel, def.MaxReforge) }
end

-- Rolls de uma nova instância (sem stat repetido). Determinístico dado o Random.
function GearCatalog.RollInstance(def: GearDef, rng: Random): { Types.GearStatRoll }
	local count = GearCatalog.RollCountByRarity[def.Rarity] or 0
	local pool: { Types.StatId } = table.clone(GearCatalog.RollableStats)
	local rolls: { Types.GearStatRoll } = {}
	for _ = 1, count do
		if #pool == 0 then
			break
		end
		local index = rng:NextInteger(1, #pool)
		local stat: Types.StatId = pool[index]
		table.remove(pool, index)
		local span = GearCatalog.RollMaxPercent - GearCatalog.RollMinPercent
		local percent = GearCatalog.RollMinPercent + span * rng:NextNumber()
		local roll: Types.GearStatRoll = { Stat = stat, Percent = math.floor(percent * 1000 + 0.5) / 1000 }
		table.insert(rolls, roll)
	end
	return rolls
end

return table.freeze(GearCatalog)
