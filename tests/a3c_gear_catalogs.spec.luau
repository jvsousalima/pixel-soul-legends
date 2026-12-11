--!strict
--[[
	Testes de GearCatalog, CrestCatalog e das fórmulas de equipamento do CombatMath (Agente 3, ETAPA 2).
	Rodar: lune run tests/a3c_gear_catalogs.spec.luau
]]

local GameConstants = require("../src/shared/Constants/GameConstants")
local GearCatalog = require("../src/shared/Constants/GearCatalog")
local CrestCatalog = require("../src/shared/Constants/CrestCatalog")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local CombatMath = require("../src/shared/Modules/CombatMath")
local Types = require("../src/shared/Types")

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

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-9
end

-- Lune não tem `Random`: LCG mínimo com NextNumber/NextInteger.
local function newRandom(seed: number): any
	local state = seed % 2147483647
	if state <= 0 then
		state += 2147483646
	end
	local function nextNumber(): number
		state = (state * 48271) % 2147483647
		return state / 2147483647
	end
	return {
		NextNumber = function(_self: any): number
			return nextNumber()
		end,
		NextInteger = function(_self: any, a: number, b: number): number
			return a + math.floor(nextNumber() * (b - a + 1))
		end,
	}
end

-- =====================================================================
-- GearCatalog
-- =====================================================================
do
	local list = GearCatalog.List()
	check("12 gears", #list == 12)
	check("Order tem 12", #GearCatalog.Order == 12)
	check("MaxReforge global = 10", GameConstants.GearSystem.MaxReforge == 10)

	local kinds: { [string]: number } = {}
	local seenIds: { [string]: boolean } = {}
	for _, def in list do
		check("id único " .. def.Id, not seenIds[def.Id])
		seenIds[def.Id] = true
		check("MaxReforge de " .. def.Id, def.MaxReforge == GameConstants.GearSystem.MaxReforge)
		check(
			"raridade Epic..Mythic " .. def.Id,
			def.Rarity == "Epic" or def.Rarity == "Legendary" or def.Rarity == "Mythic"
		)
		check("BaseModifiers não vazio " .. def.Id, #def.BaseModifiers >= 1)
		for _, modifier in def.BaseModifiers do
			check("modifier positivo " .. def.Id, modifier.Percent > 0 and modifier.Percent < 1)
		end
		check("SpriteKey vazio (sem arte/rbxassetid inventado) " .. def.Id, def.SpriteKey == "")
		check("nome/descrição " .. def.Id, #def.Name > 0 and #def.Description > 0)
		local effect = def.Effect
		check("Effect real " .. def.Id, effect ~= nil and effect.Value > 0 and effect.ScalePerReforge > 0)
		if effect ~= nil then
			kinds[effect.Kind] = (kinds[effect.Kind] or 0) + 1
		end
	end
	for _, kind in { "Revive", "BurnAoe", "StartShield", "Lifesteal", "CritSurge", "SpeedAura" } do
		check("efeito presente: " .. kind, (kinds[kind] or 0) >= 1)
	end

	for _, slot in { "Weapon", "Armor", "Accessory", "Relic" } do
		local bySlot = GearCatalog.BySlot(slot :: any)
		check("3 gears no slot " .. slot, #bySlot == 3)
		local rarities: { [string]: boolean } = {}
		for _, def in bySlot do
			check("slot correto " .. def.Id, def.Slot == slot)
			rarities[def.Rarity] = true
		end
		check(
			"Epic+Legendary+Mythic em " .. slot,
			rarities.Epic == true and rarities.Legendary == true and rarities.Mythic == true
		)
	end

	check("Get existente", GearCatalog.Get("solar_phoenix_cloak") ~= nil)
	check("Get inexistente", GearCatalog.Get("nao_existe") == nil)
	check("catálogo congelado", table.isfrozen(GearCatalog) and table.isfrozen(GearCatalog.ById))

	-- Revive base 35%.
	local cloak = GearCatalog.ById["solar_phoenix_cloak"]
	check("Revive 35%", cloak.Effect ~= nil and cloak.Effect.Kind == "Revive" and near(cloak.Effect.Value, 0.35))
	local shielded = GearCatalog.ById["ironbark_hauberk"]
	check(
		"StartShield 15%",
		shielded.Effect ~= nil and shielded.Effect.Kind == "StartShield" and near(shielded.Effect.Value, 0.15)
	)
end

-- =====================================================================
-- Reforge: custo e modificadores efetivos
-- =====================================================================
do
	local system = GameConstants.GearSystem
	local previousGold = 0
	for level = 0, system.MaxReforge - 1 do
		local cost = GearCatalog.ReforgeCost(level)
		check("custo existe no nível " .. level, cost ~= nil)
		if cost ~= nil then
			check(
				"custo tem Gold+MarketShards " .. level,
				#cost == 2 and cost[1].Currency == "Gold" and cost[2].Currency == "MarketShards"
			)
			check("Gold cresce " .. level, cost[1].Amount > previousGold)
			check(
				"Gold fórmula " .. level,
				cost[1].Amount == math.floor(system.ReforgeGoldBase * (level + 1) ^ system.ReforgeGoldExponent)
			)
			check(
				"Shards fórmula " .. level,
				cost[2].Amount == math.floor(system.ReforgeShardBase * (level + 1) ^ system.ReforgeShardExponent)
			)
			previousGold = cost[1].Amount
		end
	end
	local first = GearCatalog.ReforgeCost(0)
	check("nível 0 custa 2000 Gold / 4 Shards", first ~= nil and first[1].Amount == 2000 and first[2].Amount == 4)
	check("nível máximo sem custo", GearCatalog.ReforgeCost(system.MaxReforge) == nil)
	check("nível negativo sem custo", GearCatalog.ReforgeCost(-1) == nil)
	check("nível fracionário sem custo", GearCatalog.ReforgeCost(1.5) == nil)
	check("NaN sem custo", GearCatalog.ReforgeCost(0 / 0) == nil)

	local blade = GearCatalog.ById["ember_fang_blade"]
	local base = GearCatalog.EffectiveModifiers(blade, 0, nil)
	check("nível 0 = base", #base == 1 and near(base[1].Percent, 0.1))
	local at5 = GearCatalog.EffectiveModifiers(blade, 5, nil)
	check("nível 5 = base x 1.6", near(at5[1].Percent, 0.1 * 1.6))
	local at10 = GearCatalog.EffectiveModifiers(blade, 10, nil)
	check("nível 10 = base x 2.2", near(at10[1].Percent, 0.1 * 2.2))
	local beyond = GearCatalog.EffectiveModifiers(blade, 99, nil)
	check("nível acima do máximo é limitado", near(beyond[1].Percent, 0.1 * 2.2))
	local withRolls = GearCatalog.EffectiveModifiers(blade, 0, { { Stat = "Speed", Percent = 0.03 } })
	check(
		"rolls somam sem escala",
		#withRolls == 2 and withRolls[2].Stat == "Speed" and near(withRolls[2].Percent, 0.03)
	)

	local effect0 = GearCatalog.EffectiveEffect(blade, 0)
	local effect10 = GearCatalog.EffectiveEffect(blade, 10)
	check("efeito nível 0", effect0 ~= nil and near(effect0.Value, 0.1))
	check("efeito nível 10 cresce", effect10 ~= nil and effect10.Value > 0.15)

	-- Rolls de instância: contagem por raridade, sem stat repetido, determinístico.
	for _, def in GearCatalog.List() do
		local rolls = GearCatalog.RollInstance(def, newRandom(11))
		local expected = GearCatalog.RollCountByRarity[def.Rarity]
		check("rolls por raridade " .. def.Id, #rolls == expected)
		local seenStat: { [string]: boolean } = {}
		for _, roll in rolls do
			check("roll sem repetição " .. def.Id, not seenStat[roll.Stat])
			seenStat[roll.Stat] = true
			check(
				"roll na faixa " .. def.Id,
				roll.Percent >= GearCatalog.RollMinPercent - 1e-9 and roll.Percent <= GearCatalog.RollMaxPercent + 1e-9
			)
		end
		local again = GearCatalog.RollInstance(def, newRandom(11))
		local same = #again == #rolls
		for index, roll in rolls do
			same = same and again[index].Stat == roll.Stat and again[index].Percent == roll.Percent
		end
		check("rolls determinísticos " .. def.Id, same)
	end
end

-- =====================================================================
-- CrestCatalog
-- =====================================================================
do
	check("3 crests", #CrestCatalog.List() == 3)
	check("pool de 12 passivas", #CrestCatalog.Passives.Order == 12)
	local slotsByRarity: { [string]: number } = { Rare = 2, Epic = 3, Mythic = 4 }
	local stats: { [string]: boolean } = {}
	for _, id in CrestCatalog.Passives.Order do
		local def = CrestCatalog.Passives.ById[id]
		check("peso > 0 " .. id, def.Weight > 0)
		check("faixa válida " .. id, def.MinPercent > 0 and def.MaxPercent > def.MinPercent and def.MaxPercent < 1)
		stats[def.Stat] = true
	end
	for _, stat in { "Attack", "Defense", "MaxHp", "Speed", "CritChance", "CritDamage" } do
		check("passiva cobre " .. stat, stats[stat] == true)
	end
	for _, def in CrestCatalog.List() do
		check("slots por raridade " .. def.Id, def.Slots == slotsByRarity[def.Rarity])
		check("pool >= slots " .. def.Id, #def.PoolIds >= def.Slots)
		for _, passiveId in def.PoolIds do
			check("passiva existe " .. def.Id, CrestCatalog.Passives.ById[passiveId] ~= nil)
		end
		check("custo base > 0 " .. def.Id, def.BaseRerollCost.Amount > 0)
		check("LockCostMultiplier > 0 " .. def.Id, def.LockCostMultiplier > 0)
		check("SpriteKey vazio " .. def.Id, def.SpriteKey == "")
	end
	check(
		"raridades Rare/Epic/Mythic",
		CrestCatalog.ById["bronze_sigil_crest"].Rarity == "Rare"
			and CrestCatalog.ById["silver_dragon_crest"].Rarity == "Epic"
			and CrestCatalog.ById["golden_sun_crest"].Rarity == "Mythic"
	)

	-- Roll inicial: sem PassiveId repetido, dentro da faixa, determinístico.
	for _, def in CrestCatalog.List() do
		for seed = 1, 40 do
			local rolls = CrestCatalog.RollNew(def, newRandom(seed))
			check("RollNew tem " .. def.Slots, #rolls == def.Slots)
			local used: { [string]: boolean } = {}
			for _, roll in rolls do
				check("sem PassiveId repetido", not used[roll.PassiveId])
				used[roll.PassiveId] = true
				local passive = CrestCatalog.Passives.ById[roll.PassiveId]
				check("passiva do pool", table.find(def.PoolIds, roll.PassiveId) ~= nil)
				check(
					"percent na faixa",
					roll.Percent >= passive.MinPercent - 1e-9 and roll.Percent <= passive.MaxPercent + 1e-9
				)
			end
		end
	end
	local a = CrestCatalog.RollNew(CrestCatalog.ById["golden_sun_crest"], newRandom(5))
	local b = CrestCatalog.RollNew(CrestCatalog.ById["golden_sun_crest"], newRandom(5))
	local same = #a == #b
	for index, roll in a do
		same = same and b[index].PassiveId == roll.PassiveId and b[index].Percent == roll.Percent
	end
	check("RollNew determinístico", same)

	-- Pesos: passiva comum sai bem mais que a rara numa amostra grande.
	local counts: { [string]: number } = {}
	local rng = newRandom(99)
	for _ = 1, 4000 do
		local picked = CrestCatalog.PickPassive(CrestCatalog.ById["golden_sun_crest"].PoolIds, rng, {})
		if picked ~= nil then
			counts[picked.Id] = (counts[picked.Id] or 0) + 1
		end
	end
	check(
		"peso: fury_of_the_clan (100) > hunters_focus (30)",
		(counts.fury_of_the_clan or 0) > (counts.hunters_focus or 0) * 2
	)

	-- Custo: BaseRerollCost * (1 + travas * mult) * (1 + count * growth).
	local epic = CrestCatalog.ById["silver_dragon_crest"]
	local c0 = CrestCatalog.RerollCost(epic, 0, 0)
	check("custo base", c0.Currency == "MarketShards" and c0.Amount == 20)
	local c2 = CrestCatalog.RerollCost(epic, 2, 10)
	check("custo 2 travas, 10 rerolls = 90", c2.Amount == 90)
	local previous = 0
	for locks = 0, 3 do
		local cost = CrestCatalog.RerollCost(epic, locks, 0)
		check("custo cresce com travas " .. locks, cost.Amount > previous)
		previous = cost.Amount
	end
	previous = 0
	for count = 0, 20, 5 do
		local cost = CrestCatalog.RerollCost(epic, 1, count)
		check("custo cresce com rerolls " .. count, cost.Amount > previous)
		previous = cost.Amount
	end
	local capped = CrestCatalog.RerollCost(epic, 0, GameConstants.CrestSystem.MaxRerollCountForCost)
	local beyond = CrestCatalog.RerollCost(epic, 0, 9999)
	check("RerollCount tem teto no custo", capped.Amount == beyond.Amount)

	-- Stat Lock: slot travado nunca muda; sem PassiveId repetido; lock inválido recusado.
	local mythic = CrestCatalog.ById["golden_sun_crest"]
	for seed = 1, 150 do
		local current = CrestCatalog.RollNew(mythic, newRandom(seed))
		local locked = if seed % 3 == 0 then { 1, 3 } elseif seed % 3 == 1 then { 2 } else { 1, 2, 4 }
		local result = CrestCatalog.Reroll(mythic, current, locked, newRandom(seed * 31 + 7))
		check("Reroll devolve", result ~= nil)
		if result ~= nil then
			local used: { [string]: boolean } = {}
			for index, roll in result do
				check("sem repetição após reroll", not used[roll.PassiveId])
				used[roll.PassiveId] = true
				if table.find(locked, index) ~= nil then
					check(
						"slot travado intacto",
						roll.PassiveId == current[index].PassiveId and roll.Percent == current[index].Percent
					)
				end
			end
			check("não muta a entrada", #current == 4)
		end
	end
	check(
		"lock total recusado",
		CrestCatalog.Reroll(mythic, CrestCatalog.RollNew(mythic, newRandom(1)), { 1, 2, 3, 4 }, newRandom(2)) == nil
	)
	check("lock fora de faixa recusado", not CrestCatalog.IsValidLock(mythic, { 5 }))
	check("lock zero recusado", not CrestCatalog.IsValidLock(mythic, { 0 }))
	check("lock repetido recusado", not CrestCatalog.IsValidLock(mythic, { 1, 1 }))
	check("lock fracionário recusado", not CrestCatalog.IsValidLock(mythic, { 1.5 }))
	check("lock vazio válido", CrestCatalog.IsValidLock(mythic, {}))
	local rare = CrestCatalog.ById["bronze_sigil_crest"]
	check("Rare: travar os 2 recusado", not CrestCatalog.IsValidLock(rare, { 1, 2 }))
	check("Rare: índice 3 recusado", not CrestCatalog.IsValidLock(rare, { 3 }))
end

-- =====================================================================
-- Stats com Gear + Reforge + Crest; efeitos; Power
-- =====================================================================
do
	local hero = HeroCatalog.ById[HeroCatalog.Order[1]]
	local base = CombatMath.HeroStatsAt(hero, 20, 0, nil)
	local blade = GearCatalog.ById["ember_fang_blade"]
	local armor = GearCatalog.ById["ironbark_hauberk"]
	local crestDef = CrestCatalog.ById["bronze_sigil_crest"]
	local crestRolls =
		{ { PassiveId = "fury_of_the_clan", Percent = 0.1 }, { PassiveId = "stone_skin", Percent = 0.06 } }

	-- Sem equipamento: idêntico ao pipeline antigo.
	local none = CombatMath.EquipmentModifiers({}, nil, CrestCatalog.PassiveStat)
	check("sem equipamento = sem modificadores", #none == 0)

	local gears: { CombatMath.EquippedGear } = {
		{ Def = blade, ReforgeLevel = 5, Rolls = {} },
		{ Def = armor, ReforgeLevel = 0, Rolls = { { Stat = "Attack", Percent = 0.02 } } },
	}
	local mods = CombatMath.EquipmentModifiers(gears, crestRolls, CrestCatalog.PassiveStat)
	local final = CombatMath.ApplyModifiers(base, mods)
	-- Attack: blade 0.10*1.6 = 0.16, roll 0.02, crest 0.10 => x1.28
	check("Attack = base x (1 + 0.16 + 0.02 + 0.10)", near(final.Attack, base.Attack * 1.28))
	-- Defense: armor 0.08 + crest 0.06 => x1.14
	check("Defense = base x 1.14", near(final.Defense, base.Defense * 1.14))
	-- MaxHp: armor 0.12
	check("MaxHp = base x 1.12", near(final.MaxHp, base.MaxHp * 1.12))
	check("Speed intacto", near(final.Speed, base.Speed))

	-- Aditivo com outros modificadores (Team-Up/Pet/Index).
	local shared = { { Stat = "Attack" :: any, Percent = 0.2 } }
	local combined = table.clone(shared)
	for _, modifier in mods do
		table.insert(combined, modifier)
	end
	local withShared = CombatMath.ApplyModifiers(base, combined)
	check("soma aditiva com Team-Up", near(withShared.Attack, base.Attack * (1 + 0.2 + 0.28)))

	-- Reforge sobe o poder.
	local power0 = CombatMath.PowerOfStats(
		CombatMath.ApplyModifiers(
			base,
			CombatMath.EquipmentModifiers(
				{ { Def = blade, ReforgeLevel = 0, Rolls = {} } },
				nil,
				CrestCatalog.PassiveStat
			)
		)
	)
	local power10 = CombatMath.PowerOfStats(
		CombatMath.ApplyModifiers(
			base,
			CombatMath.EquipmentModifiers(
				{ { Def = blade, ReforgeLevel = 10, Rolls = {} } },
				nil,
				CrestCatalog.PassiveStat
			)
		)
	)
	local powerNone = CombatMath.PowerOfStats(base)
	check("Power: gear > nada", power0 > powerNone)
	check("Power: reforge 10 > reforge 0", power10 > power0)

	-- Crest desconhecido é ignorado.
	local ghost = CombatMath.CrestModifiers({ { PassiveId = "fantasma", Percent = 0.5 } }, CrestCatalog.PassiveStat)
	check("passiva desconhecida ignorada", #ghost == 0)
	check("crest tem slots", crestDef.Slots == 2)

	-- Efeitos resolvidos.
	local cloak = GearCatalog.ById["solar_phoenix_cloak"]
	local scroll = GearCatalog.ById["heaven_seal_scroll"]
	local effects = CombatMath.EquipmentEffects({ { Def = cloak, ReforgeLevel = 0, Rolls = {} } })
	check("um efeito Revive", #effects == 1 and effects[1].Kind == "Revive" and near(effects[1].Value, 0.35))
	local maxRevive = CombatMath.EquipmentEffects({
		{ Def = cloak, ReforgeLevel = 10, Rolls = {} },
		{ Def = scroll, ReforgeLevel = 0, Rolls = {} },
	})
	check("Revive não soma: usa o maior (0.35 x 1.4)", #maxRevive == 1 and near(maxRevive[1].Value, 0.35 * 1.4))
	local speedStack = CombatMath.EquipmentEffects({
		{ Def = GearCatalog.ById["stormcaller_band"], ReforgeLevel = 10, Rolls = {} },
		{ Def = GearCatalog.ById["dawn_signet"], ReforgeLevel = 10, Rolls = {} },
	})
	check("SpeedAura soma (0.05 x 1.6 + 0.10 x 1.5)", #speedStack == 1 and near(speedStack[1].Value, 0.08 + 0.15))
	local oversized: Types.GearDef = table.clone(GearCatalog.ById["stormcaller_band"])
	oversized.Effect = { Kind = "SpeedAura", Value = 0.9, ScalePerReforge = 0 }
	local capped = CombatMath.EquipmentEffects({ { Def = oversized, ReforgeLevel = 0, Rolls = {} } })
	check(
		"SpeedAura respeita o teto",
		#capped == 1 and near(capped[1].Value, CombatMath.Tuning.GearEffectCaps.SpeedAura)
	)
	check("sem Gear não há efeitos", #CombatMath.EquipmentEffects({}) == 0)
	local ordered = CombatMath.EquipmentEffects({
		{ Def = GearCatalog.ById["windcutter_katana"], ReforgeLevel = 0, Rolls = {} },
		{ Def = GearCatalog.ById["ember_fang_blade"], ReforgeLevel = 0, Rolls = {} },
		{ Def = cloak, ReforgeLevel = 0, Rolls = {} },
	})
	check(
		"ordem fixa de efeitos",
		#ordered == 3
			and ordered[1].Kind == "Revive"
			and ordered[2].Kind == "BurnAoe"
			and ordered[3].Kind == "CritSurge"
	)
	check(
		"ClampReforge",
		CombatMath.ClampReforge(-5, 10) == 0
			and CombatMath.ClampReforge(50, 10) == 10
			and CombatMath.ClampReforge(3.9, 10) == 3
			and CombatMath.ClampReforge(0 / 0, 10) == 0
	)
end

print(string.format("a3c_gear_catalogs: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("a3c_gear_catalogs falhou")
end
