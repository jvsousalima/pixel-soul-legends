--!strict
--[[
	BagLogic.luau — Lógica pura da aba BAG e dos navegadores de unidades (Agente 5).

	Sem Instances e sem require de módulos do jogo (só Format e LayoutMath, também puros): roda no Lune.
	Cobre busca por nome (sem acento, sem caixa), filtros, ordenação, contadores das abas, seleção,
	métricas da grade, plano de "UPAR", pílulas de atributo com ganho do próximo nível e progresso do
	Awakening. Nada aqui decide regra de jogo: custos e requisitos chegam prontos dos catálogos/servidor.
	Veja tests/a5_bag_logic.spec.luau.
]]

local Format = require("./Format")
local LayoutMath = require("./LayoutMath")

export type Kind = "Hero" | "Pet"

export type Entry = {
	Uid: string,
	Kind: Kind,
	DefId: string,
	Rarity: string,
	RarityRank: number,
	Element: string,
	Role: string, -- "" para pets
	Name: string,
	Level: number,
	Copies: number,
	Locked: boolean,
	Awakened: boolean,
	Shiny: boolean,
	Equipped: boolean,
}

export type FilterState = {
	Query: string,
	Element: string?,
	Role: string?,
	Rarity: string?,
	Kind: Kind?, -- nil = heróis e pets
}

export type TabId = "All" | "Hero" | "Pet" | "Items" | "Gear"

export type Counts = {
	All: number,
	Hero: number,
	Pet: number,
}

export type Stats = {
	Attack: number,
	Defense: number,
	MaxHp: number,
	Speed: number,
	CritChance: number,
}

export type StatPill = {
	Id: string,
	Label: string,
	Value: string,
	Gain: string, -- "" quando não há ganho
}

export type UpgradePlan = {
	Room: number,
	OneCost: number,
	CanOne: boolean,
	MaxLevels: number,
	MaxCost: number,
	CanMax: boolean,
}

export type CostInput = {
	Currency: string,
	Amount: number,
}

export type ProgressItem = {
	Id: string,
	Label: string,
	Current: number,
	Required: number,
	Ratio: number,
	Ok: boolean,
}

export type AwakeningProgress = {
	Items: { ProgressItem },
	Eligible: boolean,
	Overall: number,
	Missing: { string },
}

export type ItemInfo = {
	Id: string,
	Name: string,
	IconKey: string,
	Description: string,
	Where: { string },
}

local BagLogic = {}

BagLogic.SortIds = { "Rarity", "Level", "Name" } :: { string }

local SORT_LABELS: { [string]: string } = {
	Rarity = "Mais Raro primeiro",
	Level = "Maior Nível primeiro",
	Name = "Nome A-Z",
}

BagLogic.TabOrder = { "All", "Hero", "Pet", "Items", "Gear" } :: { TabId }

BagLogic.GearSoonText = "Em breve - Etapa 2"

-- Moedas e itens mostrados na aba MOEDAS & ITENS (a descrição e o "onde obter" são texto de apresentação).
BagLogic.Items = {
	{
		Id = "Gold",
		Name = "Ouro",
		IconKey = "Gold",
		Description = "Moeda de progresso: sobe o nível de heróis e pets e paga o Awakening.",
		Where = {
			"Vencer fases da campanha",
			"Recompensa offline",
			"Vender unidades que você não usa",
		},
	},
	{
		Id = "BoundGems",
		Name = "Gemas Vinculadas",
		IconKey = "BoundGems",
		Description = "Gemas ganhas jogando. Pagam Invocações e não podem ser negociadas.",
		Where = {
			"Missões diárias e semanais",
			"Login diário e códigos",
			"Conquistas e recompensa offline",
		},
	},
	{
		Id = "PremiumGems",
		Name = "Gemas Premium",
		IconKey = "PremiumGems",
		Description = "Gemas compradas com Robux. Pagam Invocações onde a região permite.",
		Where = {
			"Pacotes de gemas na Loja",
		},
	},
	{
		Id = "Titles",
		Name = "Títulos",
		IconKey = "Crown",
		Description = "Títulos de prestígio exibidos ao lado do seu nome.",
		Where = {
			"Conquistas (cada uma pode dar um título)",
			"Equipe o título no painel de Conquistas",
		},
	},
} :: { ItemInfo }

-- ---------------------------------------------------------------------
-- Busca
-- ---------------------------------------------------------------------

local ACCENT_FOLDS: { { string } } = {
	{ "á", "a" },
	{ "à", "a" },
	{ "â", "a" },
	{ "ã", "a" },
	{ "ä", "a" },
	{ "Á", "a" },
	{ "À", "a" },
	{ "Â", "a" },
	{ "Ã", "a" },
	{ "é", "e" },
	{ "è", "e" },
	{ "ê", "e" },
	{ "ë", "e" },
	{ "É", "e" },
	{ "Ê", "e" },
	{ "í", "i" },
	{ "ì", "i" },
	{ "î", "i" },
	{ "ï", "i" },
	{ "Í", "i" },
	{ "ó", "o" },
	{ "ò", "o" },
	{ "ô", "o" },
	{ "õ", "o" },
	{ "ö", "o" },
	{ "Ó", "o" },
	{ "Ô", "o" },
	{ "Õ", "o" },
	{ "ú", "u" },
	{ "ù", "u" },
	{ "û", "u" },
	{ "ü", "u" },
	{ "Ú", "u" },
	{ "ç", "c" },
	{ "Ç", "c" },
	{ "ñ", "n" },
}

local MAX_QUERY_LENGTH = 40

-- Minúsculas, sem acento, espaços colapsados e aparados; limita o tamanho (campo de texto do cliente).
function BagLogic.Normalize(text: string): string
	local result = string.sub(text, 1, MAX_QUERY_LENGTH * 4)
	for _, pair in ACCENT_FOLDS do
		result = string.gsub(result, pair[1], pair[2])
	end
	result = string.lower(result)
	result = string.gsub(result, "%s+", " ")
	result = string.gsub(result, "^ ", "")
	result = string.gsub(result, " $", "")
	return string.sub(result, 1, MAX_QUERY_LENGTH)
end

local function tokensOf(query: string): { string }
	local tokens: { string } = {}
	for token in string.gmatch(query, "%S+") do
		table.insert(tokens, token)
	end
	return tokens
end

-- Nome normalizado com memória: os nomes vêm dos catálogos (conjunto pequeno e fixo), então o custo dos
-- ~36 gsub roda uma vez por nome, não a cada comparação do sort.
local nameCache: { [string]: string } = {}
local nameCacheSize = 0
local NAME_CACHE_LIMIT = 1024

function BagLogic.NormalizedName(name: string): string
	local cached = nameCache[name]
	if cached ~= nil then
		return cached
	end
	if nameCacheSize >= NAME_CACHE_LIMIT then
		table.clear(nameCache)
		nameCacheSize = 0
	end
	local normalized = BagLogic.Normalize(name)
	nameCache[name] = normalized
	nameCacheSize += 1
	return normalized
end

-- Todos os termos da busca precisam aparecer no nome (query já normalizada).
function BagLogic.NameMatches(name: string, normalizedQuery: string): boolean
	if normalizedQuery == "" then
		return true
	end
	local haystack = BagLogic.NormalizedName(name)
	for _, token in tokensOf(normalizedQuery) do
		if string.find(haystack, token, 1, true) == nil then
			return false
		end
	end
	return true
end

-- ---------------------------------------------------------------------
-- Filtro, ordenação e contadores
-- ---------------------------------------------------------------------

function BagLogic.Passes(entry: Entry, state: FilterState, normalizedQuery: string): boolean
	if state.Kind ~= nil and entry.Kind ~= state.Kind then
		return false
	end
	if state.Element ~= nil and entry.Element ~= state.Element then
		return false
	end
	if state.Rarity ~= nil and entry.Rarity ~= state.Rarity then
		return false
	end
	-- Papel só filtra heróis; pets não têm papel e saem da lista quando o filtro está ligado.
	if state.Role ~= nil and entry.Role ~= state.Role then
		return false
	end
	return BagLogic.NameMatches(entry.Name, normalizedQuery)
end

function BagLogic.Filter(entries: { Entry }, state: FilterState, accept: ((entry: Entry) -> boolean)?): { Entry }
	local query = BagLogic.Normalize(state.Query)
	local result: { Entry } = {}
	for _, entry in entries do
		if BagLogic.Passes(entry, state, query) and (accept == nil or accept(entry)) then
			table.insert(result, entry)
		end
	end
	return result
end

-- Ordena no lugar. Sempre desempata por nível, nome e Uid: a ordem é estável entre redesenhos.
function BagLogic.Sort(entries: { Entry }, sortId: string)
	table.sort(entries, function(a: Entry, b: Entry): boolean
		if sortId == "Level" and a.Level ~= b.Level then
			return a.Level > b.Level
		end
		if sortId == "Name" then
			local nameA = BagLogic.NormalizedName(a.Name)
			local nameB = BagLogic.NormalizedName(b.Name)
			if nameA ~= nameB then
				return nameA < nameB
			end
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

-- Assinatura estável do que a grade mostra (uid, nível, flags, cópias): se não mudou, o painel não
-- precisa reconstruir os tiles quando chega um patch que não afeta unidades (ex.: só o ouro mudou).
function BagLogic.Signature(entries: { Entry }): string
	local sorted = table.clone(entries)
	table.sort(sorted, function(a: Entry, b: Entry): boolean
		return a.Uid < b.Uid
	end)
	local parts: { string } = {}
	for _, entry in sorted do
		table.insert(
			parts,
			`{entry.Uid}:{entry.Level}:{entry.Copies}:{if entry.Locked then 1 else 0}{if entry.Awakened then 1 else 0}{if entry.Equipped
				then 1
				else 0}{if entry.Shiny then 1 else 0}`
		)
	end
	return table.concat(parts, "|")
end

function BagLogic.SortLabel(sortId: string): string
	return SORT_LABELS[sortId] or sortId
end

local SORT_SHORT_LABELS: { [string]: string } = {
	Rarity = "Raro v",
	Level = "Nível v",
	Name = "A-Z",
}

-- Rótulo curto para a barra de pills (cabe numa linha só, inclusive no celular).
function BagLogic.SortShortLabel(sortId: string): string
	return SORT_SHORT_LABELS[sortId] or sortId
end

-- Próximo valor de um filtro que cicla: nil (todos) -> options[1] -> ... -> options[n] -> nil.
function BagLogic.Cycle(options: { string }, current: string?): string?
	if current == nil then
		return options[1]
	end
	local index = table.find(options, current)
	if index == nil then
		return options[1]
	end
	return options[index + 1]
end

-- Próxima ordenação (cicla sempre).
function BagLogic.NextSort(current: string): string
	local index = table.find(BagLogic.SortIds, current) or 0
	return BagLogic.SortIds[index % #BagLogic.SortIds + 1]
end

function BagLogic.Counts(entries: { Entry }): Counts
	local counts: Counts = { All = 0, Hero = 0, Pet = 0 }
	for _, entry in entries do
		counts.All += 1
		if entry.Kind == "Hero" then
			counts.Hero += 1
		else
			counts.Pet += 1
		end
	end
	return counts
end

-- ---------------------------------------------------------------------
-- Abas
-- ---------------------------------------------------------------------

function BagLogic.TabLabel(tab: TabId, counts: Counts, compact: boolean?): string
	if tab == "All" then
		return `TUDO ({counts.All})`
	elseif tab == "Hero" then
		return `HERÓIS ({counts.Hero})`
	elseif tab == "Pet" then
		return `PETS ({counts.Pet})`
	elseif tab == "Items" then
		return if compact == true then "MOEDAS" else "MOEDAS & ITENS"
	end
	return if compact == true then "GEAR" else "GEAR & CRESTS"
end

-- Tipo de unidade que a aba lista (nil = a aba não lista unidades).
function BagLogic.TabKind(tab: TabId): Kind?
	if tab == "Hero" then
		return "Hero"
	elseif tab == "Pet" then
		return "Pet"
	end
	return nil
end

function BagLogic.TabListsUnits(tab: TabId): boolean
	return tab == "All" or tab == "Hero" or tab == "Pet"
end

-- ---------------------------------------------------------------------
-- Seleção
-- ---------------------------------------------------------------------

local function contains(entries: { Entry }, uid: string): boolean
	for _, entry in entries do
		if entry.Uid == uid then
			return true
		end
	end
	return false
end

-- Mantém a unidade escolhida enquanto ela existir (mesmo escondida por um filtro: o inspetor continua nela);
-- se foi vendida ou nunca houve escolha, cai na primeira da lista visível; sem nada, nil.
function BagLogic.ReconcileSelection(selected: string?, visible: { Entry }, all: { Entry }): string?
	if selected ~= nil and (contains(visible, selected) or contains(all, selected)) then
		return selected
	end
	local first = visible[1]
	if first ~= nil then
		return first.Uid
	end
	return nil
end

-- A unidade escolhida só faz sentido numa aba se a aba lista o tipo dela.
function BagLogic.SelectionFitsTab(entry: Entry?, tab: TabId): boolean
	if entry == nil then
		return false
	end
	local kind = BagLogic.TabKind(tab)
	if kind ~= nil then
		return entry.Kind == kind
	end
	return tab == "All"
end

-- ---------------------------------------------------------------------
-- Grade
-- ---------------------------------------------------------------------

-- Colunas e lado do tile quadrado para uma largura útil (em unidades de design).
function BagLogic.GridMetrics(width: number, minCell: number, gap: number, maxColumns: number): (number, number)
	local usable = if width == width and width > 0 then width else minCell
	local columns = math.clamp(LayoutMath.Columns(usable, minCell, gap), 1, math.max(1, maxColumns))
	local cell = math.floor((usable - gap * (columns - 1)) / columns)
	return columns, math.max(1, cell)
end

function BagLogic.PageSize(columns: number, rows: number): number
	return math.max(1, columns) * math.max(1, rows)
end

-- ---------------------------------------------------------------------
-- Atributos
-- ---------------------------------------------------------------------

local function gainOf(current: number, nextValue: number): string
	local delta = math.floor(nextValue) - math.floor(current)
	if delta > 0 then
		return `+{Format.Number(delta)}`
	end
	return ""
end

-- HP, ATK, DEF, SPD e CRIT; `nextStats` (nível + 1) gera o ganho em verde (vazio quando não há).
function BagLogic.StatPills(stats: Stats, nextStats: Stats?): { StatPill }
	local critGain = ""
	if nextStats ~= nil and nextStats.CritChance - stats.CritChance >= 0.0005 then
		critGain = Format.Bonus(nextStats.CritChance - stats.CritChance)
	end
	return {
		{
			Id = "Hp",
			Label = "HP",
			Value = Format.Number(stats.MaxHp),
			Gain = if nextStats ~= nil then gainOf(stats.MaxHp, nextStats.MaxHp) else "",
		},
		{
			Id = "Atk",
			Label = "ATK",
			Value = Format.Number(stats.Attack),
			Gain = if nextStats ~= nil then gainOf(stats.Attack, nextStats.Attack) else "",
		},
		{
			Id = "Def",
			Label = "DEF",
			Value = Format.Number(stats.Defense),
			Gain = if nextStats ~= nil then gainOf(stats.Defense, nextStats.Defense) else "",
		},
		{
			Id = "Spd",
			Label = "SPD",
			Value = Format.Number(stats.Speed),
			Gain = if nextStats ~= nil then gainOf(stats.Speed, nextStats.Speed) else "",
		},
		{
			Id = "Crit",
			Label = "CRIT",
			Value = Format.Percent(stats.CritChance, 0),
			Gain = critGain,
		},
	}
end

-- ---------------------------------------------------------------------
-- UPAR (+1) e UPAR (+MAX)
-- ---------------------------------------------------------------------

-- `costOf(levels)` = ouro total para subir `levels` níveis (o mesmo cálculo do servidor, só para exibir).
function BagLogic.UpgradePlan(
	level: number,
	maxLevel: number,
	gold: number,
	costOf: (levels: number) -> number,
	maxPerRequest: number
): UpgradePlan
	local room = math.max(0, maxLevel - level)
	local cap = math.min(room, math.max(1, maxPerRequest))
	if room <= 0 then
		return { Room = 0, OneCost = 0, CanOne = false, MaxLevels = 0, MaxCost = 0, CanMax = false }
	end
	local oneCost = costOf(1)
	local best = 0
	for levels = 1, cap do
		if costOf(levels) <= gold then
			best = levels
		else
			break
		end
	end
	return {
		Room = room,
		OneCost = oneCost,
		CanOne = oneCost <= gold,
		MaxLevels = best,
		MaxCost = if best > 0 then costOf(best) else oneCost,
		CanMax = best > 0,
	}
end

-- ---------------------------------------------------------------------
-- Awakening
-- ---------------------------------------------------------------------

function BagLogic.Ratio(current: number, required: number): number
	if required <= 0 then
		return 1
	end
	if current ~= current then
		return 0
	end
	return math.clamp(current / required, 0, 1)
end

local function progressItem(id: string, label: string, current: number, required: number): ProgressItem
	return {
		Id = id,
		Label = label,
		Current = current,
		Required = required,
		Ratio = BagLogic.Ratio(current, required),
		Ok = current >= required,
	}
end

function BagLogic.AwakeningProgress(
	level: number,
	requiredLevel: number,
	copies: number,
	requiredCopies: number,
	costs: { CostInput },
	wallet: { [string]: number },
	currencyName: (currency: string) -> string
): AwakeningProgress
	local items: { ProgressItem } = {
		progressItem("Level", "Nível", level, requiredLevel),
		progressItem("Copies", "Cópias", copies, requiredCopies),
	}
	for _, cost in costs do
		table.insert(
			items,
			progressItem("Cost_" .. cost.Currency, currencyName(cost.Currency), wallet[cost.Currency] or 0, cost.Amount)
		)
	end
	local eligible = true
	local total = 0
	local missing: { string } = {}
	for _, item in items do
		total += item.Ratio
		if not item.Ok then
			eligible = false
			table.insert(missing, item.Label)
		end
	end
	return {
		Items = items,
		Eligible = eligible,
		Overall = total / math.max(1, #items),
		Missing = missing,
	}
end

return BagLogic
