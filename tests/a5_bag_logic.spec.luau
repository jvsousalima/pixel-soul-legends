--!strict
--[[
	Testes da lógica pura da aba BAG (Agente 5): busca, filtro, ordenação, contadores, seleção, grade,
	plano de UPAR, pílulas de atributo e progresso do Awakening.
	Rodar com: lune run tests/a5_bag_logic.spec.luau
]]

local BagLogic = require("../src/client/UI/BagLogic")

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

local function entry(
	uid: string,
	name: string,
	kind: BagLogic.Kind,
	rank: number,
	level: number,
	element: string,
	role: string
): BagLogic.Entry
	return {
		Uid = uid,
		Kind = kind,
		DefId = string.lower(name),
		Rarity = "R" .. rank,
		RarityRank = rank,
		Element = element,
		Role = role,
		Name = name,
		Level = level,
		Copies = 0,
		Locked = false,
		Awakened = false,
		Shiny = false,
		Equipped = false,
	}
end

local entries: { BagLogic.Entry } = {
	entry("h1", "Cinder Apprentice", "Hero", 2, 10, "Fire", "DPS"),
	entry("h2", "Brine Guardian", "Hero", 3, 5, "Water", "Tank"),
	entry("h3", "Rune Tinkerer", "Hero", 4, 30, "Nature", "Support"),
	entry("h4", "Lumen Cadet", "Hero", 2, 10, "Light", "DPS"),
	entry("p1", "Ember Fox", "Pet", 3, 7, "Fire", ""),
	entry("p2", "Árvore Mística", "Pet", 1, 1, "Nature", ""),
}

-- Normalização e busca
check("normalize caixa", BagLogic.Normalize("  CINDER   Apprentice "), "cinder apprentice")
check("normalize acento", BagLogic.Normalize("Árvore MÍSTICA"), "arvore mistica")
check("normalize cedilha", BagLogic.Normalize("Coração"), "coracao")
check("normalize vazio", BagLogic.Normalize("   "), "")
check("normalize limite", #BagLogic.Normalize(string.rep("a", 500)), 40)
check("match parcial", BagLogic.NameMatches("Cinder Apprentice", "cind"), true)
check("match dois termos em qualquer ordem", BagLogic.NameMatches("Cinder Apprentice", "app cin"), true)
check("match um termo ausente", BagLogic.NameMatches("Cinder Apprentice", "cin zzz"), false)
check("match vazio passa", BagLogic.NameMatches("Qualquer", ""), true)
check("match acento na busca", BagLogic.NameMatches("Árvore Mística", "arvore"), true)
check("match caractere especial é literal", BagLogic.NameMatches("Cinder", "%"), false)

-- Filtro
local function names(list: { BagLogic.Entry }): string
	local parts: { string } = {}
	for _, item in list do
		table.insert(parts, item.Uid)
	end
	return table.concat(parts, ",")
end

check("filtro sem nada", #BagLogic.Filter(entries, { Query = "" }, nil), 6)
check("filtro busca", names(BagLogic.Filter(entries, { Query = "ru" }, nil)), "h3")
check("filtro busca maiúscula", names(BagLogic.Filter(entries, { Query = "EMBER" }, nil)), "p1")
check("filtro kind hero", #BagLogic.Filter(entries, { Query = "", Kind = "Hero" }, nil), 4)
check("filtro kind pet", #BagLogic.Filter(entries, { Query = "", Kind = "Pet" }, nil), 2)
check("filtro elemento", names(BagLogic.Filter(entries, { Query = "", Element = "Fire" }, nil)), "h1,p1")
check("filtro papel exclui pets", names(BagLogic.Filter(entries, { Query = "", Role = "DPS" }, nil)), "h1,h4")
check("filtro raridade", names(BagLogic.Filter(entries, { Query = "", Rarity = "R3" }, nil)), "h2,p1")
check("filtro combinado", names(BagLogic.Filter(entries, { Query = "", Element = "Fire", Kind = "Hero" }, nil)), "h1")
check("filtro combinado vazio", #BagLogic.Filter(entries, { Query = "ember", Element = "Water" }, nil), 0)
check(
	"filtro accept",
	names(BagLogic.Filter(entries, { Query = "" }, function(item: BagLogic.Entry): boolean
		return item.Level >= 10
	end)),
	"h1,h3,h4"
)

-- Ordenação
local sorted = table.clone(entries)
BagLogic.Sort(sorted, "Rarity")
check("ordem raridade (mais raro primeiro, depois nível)", names(sorted), "h3,p1,h2,h1,h4,p2")
BagLogic.Sort(sorted, "Level")
check("ordem nível", names(sorted), "h3,h1,h4,p1,h2,p2")
BagLogic.Sort(sorted, "Name")
check("ordem nome", names(sorted), "p2,h2,h1,p1,h4,h3")
local shuffled = { entries[6], entries[3], entries[1], entries[5], entries[2], entries[4] }
BagLogic.Sort(shuffled, "Rarity")
check("ordem estável independente da entrada", names(shuffled), "h3,p1,h2,h1,h4,p2")
check("sort label raridade", BagLogic.SortLabel("Rarity"), "Mais Raro primeiro")
check("sort ciclo", BagLogic.NextSort("Rarity"), "Level")
check("sort ciclo volta", BagLogic.NextSort("Name"), "Rarity")
check("sort desconhecido recomeça", BagLogic.NextSort("???"), "Rarity")

-- Ciclo de filtro
local elements = { "Fire", "Water", "Nature" }
check("ciclo nil -> primeiro", BagLogic.Cycle(elements, nil), "Fire")
check("ciclo meio", BagLogic.Cycle(elements, "Fire"), "Water")
check("ciclo último -> nil", BagLogic.Cycle(elements, "Nature"), nil)
check("ciclo inválido -> primeiro", BagLogic.Cycle(elements, "Dark"), "Fire")

-- Contadores e abas
local counts = BagLogic.Counts(entries)
check("contador all", counts.All, 6)
check("contador hero", counts.Hero, 4)
check("contador pet", counts.Pet, 2)
check("contador vazio", BagLogic.Counts({}).All, 0)
check("aba tudo", BagLogic.TabLabel("All", counts), "TUDO (6)")
check("aba heróis", BagLogic.TabLabel("Hero", counts), "HERÓIS (4)")
check("aba pets", BagLogic.TabLabel("Pet", counts), "PETS (2)")
check("aba moedas", BagLogic.TabLabel("Items", counts), "MOEDAS & ITENS")
check("aba gear", BagLogic.TabLabel("Gear", counts), "GEAR & CRESTS")
check("aba moedas curta", BagLogic.TabLabel("Items", counts, true), "MOEDAS")
check("aba gear curta", BagLogic.TabLabel("Gear", counts, true), "GEAR")
check("aba tudo curta", BagLogic.TabLabel("All", counts, true), "TUDO (6)")
check("sort curto raridade", BagLogic.SortShortLabel("Rarity"), "Raro v")
check("sort curto nivel", BagLogic.SortShortLabel("Level"), "Nível v")
check("sort curto nome", BagLogic.SortShortLabel("Name"), "A-Z")
check("aba kind hero", BagLogic.TabKind("Hero"), "Hero")
check("aba kind tudo", BagLogic.TabKind("All"), nil)
check("aba lista unidades: tudo", BagLogic.TabListsUnits("All"), true)
check("aba lista unidades: itens", BagLogic.TabListsUnits("Items"), false)
check("aba lista unidades: gear", BagLogic.TabListsUnits("Gear"), false)
check("ordem das abas", #BagLogic.TabOrder, 5)

-- Seleção
local visible = BagLogic.Filter(entries, { Query = "ember" }, nil)
check("seleção mantida visível", BagLogic.ReconcileSelection("p1", visible, entries), "p1")
check("seleção mantida mesmo filtrada", BagLogic.ReconcileSelection("h1", visible, entries), "h1")
check("seleção vendida cai na primeira visível", BagLogic.ReconcileSelection("h99", visible, entries), "p1")
check("seleção nil cai na primeira", BagLogic.ReconcileSelection(nil, visible, entries), "p1")
check("seleção sem nada", BagLogic.ReconcileSelection("h1", {}, {}), nil)
check("seleção cabe: herói na aba heróis", BagLogic.SelectionFitsTab(entries[1], "Hero"), true)
check("seleção cabe: pet na aba heróis", BagLogic.SelectionFitsTab(entries[5], "Hero"), false)
check("seleção cabe: qualquer na aba tudo", BagLogic.SelectionFitsTab(entries[5], "All"), true)
check("seleção cabe: nada na aba itens", BagLogic.SelectionFitsTab(entries[1], "Items"), false)
check("seleção cabe: nil", BagLogic.SelectionFitsTab(nil, "All"), false)

-- Grade
local columns, cell = BagLogic.GridMetrics(600, 92, 8, 6)
check("grade 600: colunas", columns, 6)
check("grade 600: lado", cell, 93)
local narrowColumns, narrowCell = BagLogic.GridMetrics(380, 92, 8, 6)
check("grade 380: colunas", narrowColumns, 3)
check("grade 380: tile cabe", narrowColumns * narrowCell + (narrowColumns - 1) * 8 <= 380, true)
local tinyColumns = BagLogic.GridMetrics(120, 92, 8, 6)
check("grade estreita: pelo menos 1 coluna", tinyColumns, 1)
local zeroColumns, zeroCell = BagLogic.GridMetrics(0, 92, 8, 6)
check("grade largura 0: não quebra", zeroColumns >= 1 and zeroCell >= 1, true)
local nanColumns = BagLogic.GridMetrics(0 / 0, 92, 8, 6)
check("grade NaN: não quebra", nanColumns >= 1, true)
local capColumns = BagLogic.GridMetrics(2000, 92, 8, 6)
check("grade respeita máximo de colunas", capColumns, 6)
check("grade tile quadrado dentro da largura", select(2, BagLogic.GridMetrics(1000, 92, 8, 6)) * 6 + 40 <= 1000, true)
check("page size", BagLogic.PageSize(5, 4), 20)
check("page size mínimo", BagLogic.PageSize(0, 0), 1)

-- Atributos
local current: BagLogic.Stats = { Attack = 100, Defense = 50, MaxHp = 1000, Speed = 100, CritChance = 0.1 }
local nextLevel: BagLogic.Stats = { Attack = 112.7, Defense = 54, MaxHp = 1120, Speed = 100, CritChance = 0.102 }
local pills = BagLogic.StatPills(current, nextLevel)
check("pílulas: 5", #pills, 5)
check("pílula HP", pills[1].Label .. pills[1].Value .. pills[1].Gain, "HP1.000+120")
check("pílula ATK ganho", pills[2].Gain, "+12")
check("pílula DEF ganho", pills[3].Gain, "+4")
check("pílula SPD sem ganho", pills[4].Gain, "")
check("pílula CRIT valor", pills[5].Value, "10%")
check("pílula CRIT ganho pequeno aparece", pills[5].Gain ~= "", true)
local noNext = BagLogic.StatPills(current, nil)
check("sem próximo nível: sem ganhos", noNext[1].Gain .. noNext[2].Gain .. noNext[5].Gain, "")
local flat = BagLogic.StatPills(current, current)
check("ganho zero não aparece", flat[1].Gain .. flat[5].Gain, "")

-- UPAR
local function cost(levels: number): number
	return levels * 100
end
local plan = BagLogic.UpgradePlan(10, 80, 350, cost, 10)
check("upar: room", plan.Room, 70)
check("upar: custo +1", plan.OneCost, 100)
check("upar: pode +1", plan.CanOne, true)
check("upar: max levels pelo ouro", plan.MaxLevels, 3)
check("upar: max custo", plan.MaxCost, 300)
check("upar: pode max", plan.CanMax, true)
local poor = BagLogic.UpgradePlan(10, 80, 50, cost, 10)
check("upar sem ouro: não pode +1", poor.CanOne, false)
check("upar sem ouro: max 0", poor.MaxLevels, 0)
check("upar sem ouro: custo mostra o +1", poor.MaxCost, 100)
check("upar sem ouro: não pode max", poor.CanMax, false)
local rich = BagLogic.UpgradePlan(10, 80, 1000000, cost, 10)
check("upar respeita limite por pedido", rich.MaxLevels, 10)
local nearMax = BagLogic.UpgradePlan(78, 80, 1000000, cost, 10)
check("upar respeita nível máximo", nearMax.MaxLevels, 2)
local atMax = BagLogic.UpgradePlan(80, 80, 1000000, cost, 10)
check("upar no máximo: nada", atMax.CanOne or atMax.CanMax, false)
check("upar no máximo: room 0", atMax.Room, 0)

-- Awakening
local wallet: { [string]: number } = { Gold = 500 }
local function currencyName(currency: string): string
	return if currency == "Gold" then "Ouro" else currency
end
local costs: { BagLogic.CostInput } = { { Currency = "Gold", Amount = 1000 } }
local progress = BagLogic.AwakeningProgress(40, 80, 2, 4, costs, wallet, currencyName)
check("awakening: 3 barras", #progress.Items, 3)
check("awakening: nível 50%", progress.Items[1].Ratio, 0.5)
check("awakening: cópias 50%", progress.Items[2].Ratio, 0.5)
check("awakening: custo 50%", progress.Items[3].Ratio, 0.5)
check("awakening: custo rótulo", progress.Items[3].Label, "Ouro")
check("awakening: não elegível", progress.Eligible, false)
check("awakening: faltam 3", #progress.Missing, 3)
check("awakening: progresso geral", progress.Overall, 0.5)
local ready = BagLogic.AwakeningProgress(80, 80, 4, 4, costs, { Gold = 5000 }, currencyName)
check("awakening: elegível", ready.Eligible, true)
check("awakening: nada falta", #ready.Missing, 0)
check("awakening: ratio máximo 1", ready.Items[3].Ratio, 1)
check("awakening: geral 1", ready.Overall, 1)
local onlyGold = BagLogic.AwakeningProgress(80, 80, 4, 4, costs, { Gold = 10 }, currencyName)
check("awakening: falta só o ouro", #onlyGold.Missing == 1 and onlyGold.Missing[1] == "Ouro", true)
check("awakening: requisito 0 conta como pronto", BagLogic.Ratio(0, 0), 1)
check("awakening: NaN vira 0", BagLogic.Ratio(0 / 0, 10), 0)
check("awakening: acima do requisito satura", BagLogic.Ratio(50, 10), 1)

check("nome normalizado em cache", BagLogic.NormalizedName("Árvore Mística"), BagLogic.Normalize("Árvore Mística"))
check("nome normalizado repetido", BagLogic.NormalizedName("Árvore Mística"), "arvore mistica")

-- Assinatura (evita reconstruir a grade sem necessidade)
local signature = BagLogic.Signature(entries)
check("assinatura estável", BagLogic.Signature(shuffled), signature)
local changedLevel = table.clone(entries)
changedLevel[1] = table.clone(entries[1])
changedLevel[1].Level = 11
check("assinatura muda com o nível", BagLogic.Signature(changedLevel) ~= signature, true)
local equippedChange = table.clone(entries)
equippedChange[2] = table.clone(entries[2])
equippedChange[2].Equipped = true
check("assinatura muda com equipado", BagLogic.Signature(equippedChange) ~= signature, true)
check("assinatura vazia", BagLogic.Signature({}), "")

-- Moedas e itens
check("itens: 4 entradas", #BagLogic.Items, 4)
for _, item in BagLogic.Items do
	check(`item {item.Id}: tem descrição`, item.Description ~= "", true)
	check(`item {item.Id}: tem onde obter`, #item.Where > 0, true)
	check(`item {item.Id}: tem ícone`, item.IconKey ~= "", true)
end
check("gear: texto Etapa 2", BagLogic.GearSoonText, "Em breve - Etapa 2")

print(`a5_bag_logic: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("a5_bag_logic: testes falharam")
end
