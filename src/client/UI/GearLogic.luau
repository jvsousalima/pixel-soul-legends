--!strict
--[[
	GearLogic.luau — Lógica pura de Gear e Crests na BAG e no inspetor (Agente 5).

	Sem Instances e sem require de catálogo (só Format, puro): roda no Lune. Cobre filtro/ordenação dos
	itens, linhas "valor atual -> próximo" do Reforge, planos de custo (Gold + Fragmentos), Stat Lock do
	Reroll de Crest, textos de passivas e a lista de slots de um herói. Nada aqui decide regra de jogo:
	custos, stats e resultados chegam prontos do catálogo/servidor; a UI só apresenta.
	Veja tests/a5_gear_logic.spec.luau.
]]

local Format = require("./Format")

export type ItemKind = "Gear" | "Crest"

export type Item = {
	Uid: string,
	Kind: ItemKind,
	DefId: string,
	Name: string,
	Rarity: string,
	RarityRank: number,
	Slot: string, -- Weapon | Armor | Accessory | Relic | Crest
	Level: number, -- Gear: nível de Reforge; Crest: quantos Rerolls já fez
	MaxLevel: number, -- Gear: máximo de Reforge; Crest: 0
	Locked: boolean,
	EquippedTo: string?,
	Soulbound: boolean,
	IconKey: string,
}

export type Filter = {
	Kind: ItemKind,
	Slot: string?, -- só Gear
	Rarity: string?,
}

export type Cost = {
	Currency: string,
	Amount: number,
}

export type CostLine = {
	Currency: string,
	Amount: number,
	Have: number,
	Ok: boolean,
}

export type CostPlan = {
	Lines: { CostLine },
	Affordable: boolean,
	Missing: { string }, -- ids das moedas que faltam
}

export type Modifier = {
	Stat: string,
	Percent: number,
}

export type StatRow = {
	Stat: string,
	Label: string,
	Current: string,
	Next: string, -- "" quando não há próximo nível
	Gain: string, -- "" quando não há ganho
}

export type ReforgePlan = {
	Maxed: boolean,
	Affordable: boolean,
	Costs: CostPlan,
	ButtonText: string, -- só o nível/estado; o custo vai em linhas próprias
}

export type RerollPlan = {
	LockCount: number,
	MaxLocks: number,
	CanLockMore: boolean,
	Costs: CostPlan,
	Affordable: boolean,
}

export type RollLine = {
	Index: number,
	Name: string,
	Value: string,
	Locked: boolean,
}

export type HeroChoice = {
	Uid: string,
	Name: string,
	Level: number,
	InTeam: boolean,
	Current: string?, -- nome do item que ocupa o slot hoje
}

export type HeroSlot = {
	Slot: string,
	Uid: string?,
}

local GearLogic = {}

GearLogic.SlotOrder = { "Weapon", "Armor", "Accessory", "Relic", "Crest" } :: { string }
GearLogic.GearSlots = { "Weapon", "Armor", "Accessory", "Relic" } :: { string }
GearLogic.SortIds = { "Rarity", "Level", "Name" } :: { string }

local SLOT_LABELS: { [string]: string } = {
	Weapon = "Arma",
	Armor = "Armadura",
	Accessory = "Acessório",
	Relic = "Relíquia",
	Crest = "Crest",
}

local SLOT_SHORT: { [string]: string } = {
	Weapon = "ARMA",
	Armor = "ARMAD.",
	Accessory = "ACESS.",
	Relic = "RELÍQ.",
	Crest = "CREST",
}

local STAT_LABELS: { [string]: string } = {
	Attack = "ATK",
	Defense = "DEF",
	MaxHp = "HP",
	Speed = "SPD",
	CritChance = "CRIT",
	CritDamage = "CRIT DMG",
}

local SORT_SHORT: { [string]: string } = {
	Rarity = "Raro v",
	Level = "Nível v",
	Name = "A-Z",
}

function GearLogic.SlotLabel(slot: string): string
	return SLOT_LABELS[slot] or slot
end

function GearLogic.SlotShort(slot: string): string
	return SLOT_SHORT[slot] or string.upper(slot)
end

function GearLogic.StatLabel(stat: string): string
	return STAT_LABELS[stat] or stat
end

function GearLogic.SortShortLabel(sortId: string): string
	return SORT_SHORT[sortId] or sortId
end

function GearLogic.NextSort(current: string): string
	local index = table.find(GearLogic.SortIds, current) or 0
	return GearLogic.SortIds[index % #GearLogic.SortIds + 1]
end

-- Próximo valor de um filtro que cicla: nil (todos) -> options[1] -> ... -> options[n] -> nil.
function GearLogic.Cycle(options: { string }, current: string?): string?
	if current == nil then
		return options[1]
	end
	local index = table.find(options, current)
	if index == nil then
		return options[1]
	end
	return options[index + 1]
end

-- ---------------------------------------------------------------------
-- Filtro, ordenação, contadores
-- ---------------------------------------------------------------------

function GearLogic.Filter(items: { Item }, filter: Filter): { Item }
	local result: { Item } = {}
	for _, item in items do
		if item.Kind ~= filter.Kind then
			continue
		end
		if filter.Slot ~= nil and filter.Kind == "Gear" and item.Slot ~= filter.Slot then
			continue
		end
		if filter.Rarity ~= nil and item.Rarity ~= filter.Rarity then
			continue
		end
		table.insert(result, item)
	end
	return result
end

-- Ordena no lugar; sempre desempata por nível, nome e Uid (ordem estável entre redesenhos).
function GearLogic.Sort(items: { Item }, sortId: string)
	table.sort(items, function(a: Item, b: Item): boolean
		if sortId == "Level" and a.Level ~= b.Level then
			return a.Level > b.Level
		end
		if sortId == "Name" and a.Name ~= b.Name then
			return a.Name < b.Name
		end
		if a.RarityRank ~= b.RarityRank then
			return a.RarityRank > b.RarityRank
		end
		if a.Level ~= b.Level then
			return a.Level > b.Level
		end
		if a.Name ~= b.Name then
			return a.Name < b.Name
		end
		return a.Uid < b.Uid
	end)
end

function GearLogic.Counts(items: { Item }): { Gear: number, Crest: number }
	local counts = { Gear = 0, Crest = 0 }
	for _, item in items do
		if item.Kind == "Gear" then
			counts.Gear += 1
		else
			counts.Crest += 1
		end
	end
	return counts
end

-- Assinatura do que a grade mostra: se não mudou, não reconstrói os tiles.
function GearLogic.Signature(items: { Item }): string
	local sorted = table.clone(items)
	table.sort(sorted, function(a: Item, b: Item): boolean
		return a.Uid < b.Uid
	end)
	local parts: { string } = {}
	for _, item in sorted do
		table.insert(
			parts,
			`{item.Uid}:{item.Level}:{if item.Locked then 1 else 0}:{item.EquippedTo or "-"}:{if item.Soulbound
				then 1
				else 0}`
		)
	end
	return table.concat(parts, "|")
end

function GearLogic.Find(items: { Item }, uid: string?): Item?
	if uid == nil then
		return nil
	end
	for _, item in items do
		if item.Uid == uid then
			return item
		end
	end
	return nil
end

-- Mantém a escolha enquanto existir; senão o primeiro visível; sem nada, nil.
function GearLogic.ReconcileSelection(selected: string?, visible: { Item }, all: { Item }): string?
	if GearLogic.Find(all, selected) ~= nil then
		return selected
	end
	local first = visible[1]
	if first ~= nil then
		return first.Uid
	end
	return nil
end

-- Itens que podem ir para o slot de um herói (Gear do mesmo slot, ou Crests), melhores primeiro; os que já estão
-- em outro herói vão para o fim. `heroUid` = herói que está escolhendo.
function GearLogic.PickerItems(items: { Item }, kind: ItemKind, slot: string, heroUid: string): { Item }
	local result: { Item } = {}
	for _, item in items do
		if item.Kind == kind and (kind == "Crest" or item.Slot == slot) and item.EquippedTo ~= heroUid then
			table.insert(result, item)
		end
	end
	table.sort(result, function(a: Item, b: Item): boolean
		local freeA = a.EquippedTo == nil
		local freeB = b.EquippedTo == nil
		if freeA ~= freeB then
			return freeA
		end
		if a.RarityRank ~= b.RarityRank then
			return a.RarityRank > b.RarityRank
		end
		if a.Level ~= b.Level then
			return a.Level > b.Level
		end
		return a.Uid < b.Uid
	end)
	return result
end

-- Heróis para o seletor "equipar em": time primeiro, depois nível; corta em `limit`.
function GearLogic.SortHeroChoices(choices: { HeroChoice }, limit: number): { HeroChoice }
	local sorted = table.clone(choices)
	table.sort(sorted, function(a: HeroChoice, b: HeroChoice): boolean
		if a.InTeam ~= b.InTeam then
			return a.InTeam
		end
		if a.Level ~= b.Level then
			return a.Level > b.Level
		end
		if a.Name ~= b.Name then
			return a.Name < b.Name
		end
		return a.Uid < b.Uid
	end)
	local result: { HeroChoice } = {}
	for index = 1, math.min(#sorted, math.max(0, limit)) do
		result[index] = sorted[index]
	end
	return result
end

-- ---------------------------------------------------------------------
-- Slots do herói
-- ---------------------------------------------------------------------

-- Weapon, Armor, Accessory, Relic e Crest, nessa ordem (Uid nil = vazio).
function GearLogic.HeroSlots(gearUids: { [string]: string }, crestUid: string?): { HeroSlot }
	local result: { HeroSlot } = {}
	for _, slot in GearLogic.GearSlots do
		local uid = gearUids[slot]
		table.insert(result, { Slot = slot, Uid = if uid ~= nil and uid ~= "" then uid else nil })
	end
	table.insert(result, { Slot = "Crest", Uid = if crestUid ~= nil and crestUid ~= "" then crestUid else nil })
	return result
end

function GearLogic.ShortName(name: string, maxChars: number): string
	return Format.Truncate(name, maxChars)
end

-- ---------------------------------------------------------------------
-- Custos
-- ---------------------------------------------------------------------

function GearLogic.CostPlan(costs: { Cost }, wallet: { [string]: number }): CostPlan
	local lines: { CostLine } = {}
	local missing: { string } = {}
	local affordable = true
	for _, cost in costs do
		local have = wallet[cost.Currency] or 0
		local ok = have >= cost.Amount
		table.insert(lines, { Currency = cost.Currency, Amount = cost.Amount, Have = have, Ok = ok })
		if not ok then
			affordable = false
			table.insert(missing, cost.Currency)
		end
	end
	return { Lines = lines, Affordable = affordable, Missing = missing }
end

-- "2.000 Ouro + 4 Fragmentos".
function GearLogic.CostText(costs: { Cost }, nameOf: (currency: string) -> string): string
	local parts: { string } = {}
	for _, cost in costs do
		table.insert(parts, `{Format.Number(cost.Amount)} {nameOf(cost.Currency)}`)
	end
	if #parts == 0 then
		return "Grátis"
	end
	return table.concat(parts, " + ")
end

-- ---------------------------------------------------------------------
-- Reforge
-- ---------------------------------------------------------------------

-- Linhas "atual -> próximo" por atributo. `nextMods` nil = nível máximo (sem próximo).
function GearLogic.StatRows(current: { Modifier }, nextMods: { Modifier }?): { StatRow }
	local nextByStat: { [string]: number } = {}
	if nextMods ~= nil then
		for _, mod in nextMods do
			nextByStat[mod.Stat] = (nextByStat[mod.Stat] or 0) + mod.Percent
		end
	end
	local rows: { StatRow } = {}
	local seen: { [string]: boolean } = {}
	for _, mod in current do
		if seen[mod.Stat] then
			continue
		end
		seen[mod.Stat] = true
		local total = 0
		for _, other in current do
			if other.Stat == mod.Stat then
				total += other.Percent
			end
		end
		local nextValue = nextByStat[mod.Stat]
		local gain = ""
		local nextText = ""
		if nextValue ~= nil then
			nextText = Format.Bonus(nextValue)
			if nextValue - total >= 0.0005 then
				gain = Format.Bonus(nextValue - total)
			end
		end
		table.insert(rows, {
			Stat = mod.Stat,
			Label = GearLogic.StatLabel(mod.Stat),
			Current = Format.Bonus(total),
			Next = nextText,
			Gain = gain,
		})
	end
	return rows
end

-- Estado do botão REFORJAR. `costs` = custo do próximo nível (nil/vazio quando no máximo).
function GearLogic.ReforgePlan(
	level: number,
	maxLevel: number,
	costs: { Cost }?,
	wallet: { [string]: number }
): ReforgePlan
	if level >= maxLevel or costs == nil then
		return {
			Maxed = true,
			Affordable = false,
			Costs = { Lines = {}, Affordable = false, Missing = {} },
			ButtonText = "NÍVEL MÁXIMO",
		}
	end
	local plan = GearLogic.CostPlan(costs, wallet)
	return {
		Maxed = false,
		Affordable = plan.Affordable,
		Costs = plan,
		ButtonText = `REFORJAR +{level + 1}`,
	}
end

function GearLogic.ReforgeLabel(level: number, maxLevel: number): string
	return `Reforge {level}/{maxLevel}`
end

function GearLogic.EffectText(kind: string, value: number): string
	local percent = Format.Percent(value, 0)
	if kind == "Revive" then
		return `Revive 1x por batalha com {percent} do HP.`
	elseif kind == "BurnAoe" then
		return `Queima todos os inimigos: {percent} do ATK por tick.`
	elseif kind == "StartShield" then
		return `Começa a batalha com escudo de {percent} do HP.`
	elseif kind == "Lifesteal" then
		return `Recupera {percent} do dano causado como vida.`
	elseif kind == "CritSurge" then
		return `+{percent} de chance de crítico.`
	elseif kind == "SpeedAura" then
		return `+{percent} de velocidade.`
	end
	return `Efeito {kind}: {percent}.`
end

-- ---------------------------------------------------------------------
-- Crest: Stat Lock e Reroll
-- ---------------------------------------------------------------------

function GearLogic.IsLocked(locked: { number }, index: number): boolean
	return table.find(locked, index) ~= nil
end

-- Máximo de travas: sempre sobra pelo menos uma linha para rolar (o servidor exige < Slots).
function GearLogic.MaxLocks(slots: number): number
	return math.max(0, slots - 1)
end

-- Liga/desliga a trava da linha `index` (1-based). Devolve a lista nova (ordenada) e se houve mudança.
function GearLogic.ToggleLock(locked: { number }, index: number, slots: number): ({ number }, boolean)
	if index < 1 or index > slots or index ~= math.floor(index) then
		return table.clone(locked), false
	end
	local result: { number } = {}
	local found = false
	for _, value in locked do
		if value == index then
			found = true
		else
			table.insert(result, value)
		end
	end
	if not found then
		if #locked >= GearLogic.MaxLocks(slots) then
			return table.clone(locked), false
		end
		table.insert(result, index)
	end
	table.sort(result)
	return result, true
end

-- Remove índices inválidos (a Crest mudou de quantidade de linhas) e repetidos.
function GearLogic.CleanLocks(locked: { number }, slots: number): { number }
	local result: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, value in locked do
		if value >= 1 and value <= slots and value == math.floor(value) and not seen[value] then
			seen[value] = true
			table.insert(result, value)
		end
	end
	table.sort(result)
	while #result > GearLogic.MaxLocks(slots) do
		table.remove(result)
	end
	return result
end

-- `costOf(lockCount)` = custo do Reroll com essa quantidade de travas (função pura do CrestCatalog).
function GearLogic.RerollPlan(
	slots: number,
	locked: { number },
	costOf: (lockCount: number) -> { Cost },
	wallet: { [string]: number }
): RerollPlan
	local count = #locked
	local plan = GearLogic.CostPlan(costOf(count), wallet)
	return {
		LockCount = count,
		MaxLocks = GearLogic.MaxLocks(slots),
		CanLockMore = count < GearLogic.MaxLocks(slots),
		Costs = plan,
		Affordable = plan.Affordable,
	}
end

-- Linhas do Crest para exibir (passiva e valor já formatados). `nameOf(passiveId)` vem do catálogo.
function GearLogic.RollLines(
	rolls: { { PassiveId: string, Percent: number } },
	locked: { number },
	nameOf: (passiveId: string) -> string
): { RollLine }
	local lines: { RollLine } = {}
	for index, roll in rolls do
		table.insert(lines, {
			Index = index,
			Name = nameOf(roll.PassiveId),
			Value = Format.Bonus(roll.Percent),
			Locked = GearLogic.IsLocked(locked, index),
		})
	end
	return lines
end

return GearLogic
