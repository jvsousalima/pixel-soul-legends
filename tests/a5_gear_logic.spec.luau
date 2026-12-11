--!strict
--[[
	Testes da lógica pura de Gear e Crests (Agente 5): filtro, ordenação, slots do herói, custos, linhas de
	Reforge, Stat Lock e plano de Reroll.
	Rodar com: lune run tests/a5_gear_logic.spec.luau
]]

local GearLogic = require("../src/client/UI/GearLogic")

local passed = 0
local failed = 0

local function check(name: string, actual: any, expected: any)
	if actual == expected then
		passed += 1
	else
		failed += 1
		print(`FALHOU: {name} -> obtido {tostring(actual)}, esperado {tostring(expected)}`)
	end
end

local function item(uid: string, kind: GearLogic.ItemKind, slot: string, rank: number, level: number, equipped: string?)
	local result: GearLogic.Item = {
		Uid = uid,
		Kind = kind,
		DefId = uid,
		Name = "Item " .. uid,
		Rarity = "R" .. rank,
		RarityRank = rank,
		Slot = slot,
		Level = level,
		MaxLevel = if kind == "Gear" then 10 else 0,
		Locked = false,
		EquippedTo = equipped,
		Soulbound = false,
		IconKey = "Sword",
	}
	return result
end

local items: { GearLogic.Item } = {
	item("g1", "Gear", "Weapon", 3, 2, nil),
	item("g2", "Gear", "Weapon", 5, 0, "h1"),
	item("g3", "Gear", "Armor", 4, 7, nil),
	item("g4", "Gear", "Weapon", 5, 4, nil),
	item("c1", "Crest", "Crest", 4, 3, nil),
	item("c2", "Crest", "Crest", 3, 0, "h2"),
}

-- Filtro e contadores
check("filtro gear", #GearLogic.Filter(items, { Kind = "Gear" }), 4)
check("filtro crest", #GearLogic.Filter(items, { Kind = "Crest" }), 2)
check("filtro slot", #GearLogic.Filter(items, { Kind = "Gear", Slot = "Weapon" }), 3)
check("filtro raridade", #GearLogic.Filter(items, { Kind = "Gear", Rarity = "R5" }), 2)
check("slot ignorado em crest", #GearLogic.Filter(items, { Kind = "Crest", Slot = "Weapon" }), 2)
local counts = GearLogic.Counts(items)
check("contagem gear", counts.Gear, 4)
check("contagem crest", counts.Crest, 2)

-- Ordenação
local sorted = GearLogic.Filter(items, { Kind = "Gear" })
GearLogic.Sort(sorted, "Rarity")
check("rarity 1", sorted[1].Uid, "g4")
check("rarity 2", sorted[2].Uid, "g2")
GearLogic.Sort(sorted, "Level")
check("level 1", sorted[1].Uid, "g3")
GearLogic.Sort(sorted, "Name")
check("name 1", sorted[1].Uid, "g1")
check("next sort", GearLogic.NextSort("Rarity"), "Level")
check("next sort wrap", GearLogic.NextSort("Name"), "Rarity")
check("cycle nil", GearLogic.Cycle({ "A", "B" }, nil), "A")
check("cycle fim", GearLogic.Cycle({ "A", "B" }, "B"), nil)

-- Assinatura e seleção
local signatureA = GearLogic.Signature(items)
local changed = table.clone(items)
changed[1] = item("g1", "Gear", "Weapon", 3, 3, nil)
check("assinatura estável", GearLogic.Signature(items), signatureA)
check("assinatura muda com nível", GearLogic.Signature(changed) == signatureA, false)
check("seleção mantida", GearLogic.ReconcileSelection("g3", {}, items), "g3")
check("seleção cai no primeiro", GearLogic.ReconcileSelection("zz", { items[1] }, items), "g1")
check("seleção vazia", GearLogic.ReconcileSelection(nil, {}, items), nil)

-- Seletor
local picker = GearLogic.PickerItems(items, "Gear", "Weapon", "h9")
check("picker tamanho", #picker, 3)
check("picker livres primeiro", picker[1].Uid, "g4")
check("picker equipado por último", picker[3].Uid, "g2")
check("picker exclui o já equipado no herói", #GearLogic.PickerItems(items, "Gear", "Weapon", "h1"), 2)
check("picker crest", #GearLogic.PickerItems(items, "Crest", "Crest", "h9"), 2)

-- Seletor de heróis
local choices: { GearLogic.HeroChoice } = {
	{ Uid = "h1", Name = "Zed", Level = 5, InTeam = false },
	{ Uid = "h2", Name = "Ana", Level = 9, InTeam = false },
	{ Uid = "h3", Name = "Bia", Level = 3, InTeam = true },
	{ Uid = "h4", Name = "Cai", Level = 3, InTeam = true },
}
local ordered = GearLogic.SortHeroChoices(choices, 3)
check("heróis limite", #ordered, 3)
check("heróis time primeiro", ordered[1].Uid, "h3")
check("heróis desempate nome", ordered[2].Uid, "h4")
check("heróis nível", ordered[3].Uid, "h2")
check("heróis sem mutar", choices[1].Uid, "h1")
check("heróis limite zero", #GearLogic.SortHeroChoices(choices, 0), 0)

-- Slots do herói
local slots = GearLogic.HeroSlots({ Weapon = "g1", Relic = "" } :: any, "c1")
check("slots total", #slots, 5)
check("slot arma", slots[1].Uid, "g1")
check("slot armadura vazio", slots[2].Uid, nil)
check("slot relíquia vazio", slots[4].Uid, nil)
check("slot crest", slots[5].Uid, "c1")
check("slot crest nome", slots[5].Slot, "Crest")
check("sem crest", GearLogic.HeroSlots({}, nil)[5].Uid, nil)

-- Custos
local wallet = { Gold = 3000, MarketShards = 3 }
local plan =
	GearLogic.CostPlan({ { Currency = "Gold", Amount = 2000 }, { Currency = "MarketShards", Amount = 4 } }, wallet)
check("custo sem fundos", plan.Affordable, false)
check("custo falta shards", plan.Missing[1], "MarketShards")
check("custo linha ok", plan.Lines[1].Ok, true)
check("custo linha falta", plan.Lines[2].Ok, false)
check("custo com fundos", GearLogic.CostPlan({ { Currency = "Gold", Amount = 3000 } }, wallet).Affordable, true)
check("custo vazio", GearLogic.CostPlan({}, wallet).Affordable, true)
check(
	"texto custo",
	GearLogic.CostText({ { Currency = "Gold", Amount = 2000 }, { Currency = "MarketShards", Amount = 4 } }, function(id)
		return if id == "Gold" then "Ouro" else "Fragmentos"
	end),
	"2.000 Ouro + 4 Fragmentos"
)

-- Reforge
local reforge = GearLogic.ReforgePlan(2, 10, { { Currency = "Gold", Amount = 100 } }, wallet)
check("reforge ok", reforge.Affordable, true)
check("reforge texto", reforge.ButtonText, "REFORJAR +3")
check("reforge maxed", GearLogic.ReforgePlan(10, 10, nil, wallet).Maxed, true)
check(
	"reforge maxed nunca paga",
	GearLogic.ReforgePlan(10, 10, { { Currency = "Gold", Amount = 1 } }, wallet).Affordable,
	false
)
check(
	"reforge sem fundos",
	GearLogic.ReforgePlan(0, 10, { { Currency = "Gold", Amount = 9999 } }, wallet).Affordable,
	false
)
check("label reforge", GearLogic.ReforgeLabel(3, 10), "Reforge 3/10")

local rows = GearLogic.StatRows({ { Stat = "Attack", Percent = 0.1 }, { Stat = "MaxHp", Percent = 0.05 } }, {
	{ Stat = "Attack", Percent = 0.112 },
	{ Stat = "MaxHp", Percent = 0.056 },
})
check("linhas", #rows, 2)
check("linha atual", rows[1].Current, "+10%")
check("linha próximo", rows[1].Next, "+11,2%")
check("linha ganho", rows[1].Gain, "+1,2%")
check("linha rótulo", rows[2].Label, "HP")
local maxedRows = GearLogic.StatRows({ { Stat = "Speed", Percent = 0.2 } }, nil)
check("sem próximo", maxedRows[1].Next, "")
check("sem ganho", maxedRows[1].Gain, "")
local merged = GearLogic.StatRows({ { Stat = "Attack", Percent = 0.1 }, { Stat = "Attack", Percent = 0.05 } }, nil)
check("une mesmo atributo", #merged, 1)
check("soma mesmo atributo", merged[1].Current, "+15%")

-- Passivas
check("texto revive", GearLogic.EffectText("Revive", 0.3), "Revive 1x por batalha com 30% do HP.")
check("texto desconhecido", string.find(GearLogic.EffectText("Foo", 0.1), "Foo", 1, true) ~= nil, true)

-- Stat Lock
check("max travas", GearLogic.MaxLocks(3), 2)
check("max travas 1 slot", GearLogic.MaxLocks(1), 0)
local locks, did = GearLogic.ToggleLock({}, 2, 3)
check("trava liga", did, true)
check("trava lista", locks[1], 2)
locks, did = GearLogic.ToggleLock(locks, 1, 3)
check("segunda trava", #locks, 2)
check("ordenada", locks[1], 1)
locks, did = GearLogic.ToggleLock(locks, 3, 3)
check("limite de travas", did, false)
check("limite mantém", #locks, 2)
locks, did = GearLogic.ToggleLock(locks, 1, 3)
check("destrava", #locks, 1)
check("destrava restante", locks[1], 2)
_, did = GearLogic.ToggleLock({}, 9, 3)
check("índice fora", did, false)
_, did = GearLogic.ToggleLock({}, 1, 1)
check("1 slot não trava", did, false)
local cleaned = GearLogic.CleanLocks({ 3, 1, 1, 9, 2 }, 3)
check("limpa tamanho", #cleaned, 2)
check("limpa ordem", cleaned[1], 1)
check("limpa segundo", cleaned[2], 2)

-- Plano de Reroll: custo sobe com as travas.
local function costOf(lockCount: number): { GearLogic.Cost }
	return { { Currency = "Gold", Amount = 1000 * (1 + lockCount) } }
end
local noLock = GearLogic.RerollPlan(3, {}, costOf, wallet)
check("reroll sem trava custo", noLock.Costs.Lines[1].Amount, 1000)
check("reroll sem trava paga", noLock.Affordable, true)
check("reroll pode travar", noLock.CanLockMore, true)
local twoLocks = GearLogic.RerollPlan(3, { 1, 2 }, costOf, wallet)
check("reroll 2 travas custo", twoLocks.Costs.Lines[1].Amount, 3000)
check("reroll 2 travas paga", twoLocks.Affordable, true)
check("reroll cheio", twoLocks.CanLockMore, false)
check("reroll max", twoLocks.MaxLocks, 2)
check("reroll sem fundos", GearLogic.RerollPlan(4, { 1, 2, 3 }, costOf, wallet).Affordable, false)

-- Linhas de roll
local rollLines = GearLogic.RollLines(
	{ { PassiveId = "a", Percent = 0.08 }, { PassiveId = "b", Percent = 0.125 } },
	{ 2 },
	function(id)
		return "P_" .. id
	end
)
check("roll nome", rollLines[1].Name, "P_a")
check("roll valor", rollLines[1].Value, "+8%")
check("roll valor decimal", rollLines[2].Value, "+12,5%")
check("roll travado", rollLines[2].Locked, true)
check("roll livre", rollLines[1].Locked, false)

-- Rótulos
check("slot label", GearLogic.SlotLabel("Relic"), "Relíquia")
check("slot desconhecido", GearLogic.SlotLabel("X"), "X")
check("stat label", GearLogic.StatLabel("CritDamage"), "CRIT DMG")
check("nome curto", GearLogic.ShortName("Manto da Fênix Solar", 8), "Manto d…")

print(`a5_gear_logic: {passed} ok, {failed} falhas`)
if failed > 0 then
	error(`{failed} falhas`)
end
