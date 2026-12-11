--!strict
--[[
	AuctionLogic.luau — Lógica pura da UI da Casa de Leilões e do Correio (Agente 5, Wave 4).

	Sem Instances e sem require de catálogo (só Format, puro): roda no Lune. Cobre abas, filtros e paginação do
	Mercado, validação de preço contra a faixa permitida, prévia de imposto, estados dos botões (listar,
	comprar), tempo restante e o Correio (ordem, expiração, anexos, resgate). Nada aqui decide regra: faixa,
	imposto e permissão chegam prontos do servidor; a UI só evita pedidos que ela já sabe que serão recusados.
	Veja tests/a5_auction_logic.spec.luau.
]]

local Format = require("./Format")

export type TabSpec = {
	Id: string,
	Text: string,
}

export type Band = {
	Floor: number,
	Ceiling: number,
	Median: number,
}

export type Preview = {
	Allowed: boolean,
	Reason: string,
	Band: Band,
	ListingFeeAmount: number,
	SaleTaxAmount: number,
	NetProceeds: number,
}

export type PriceResult = {
	Ok: boolean,
	Value: number,
	Message: string, -- "" quando Ok ou vazio
}

export type ButtonState = {
	Text: string,
	Enabled: boolean,
	Variant: string, -- "Primary" | "Secondary" | "Ghost" | "Danger"
	Reason: string, -- por que está desabilitado ("" caso contrário)
}

export type SearchFilter = {
	Kind: string,
	Rarity: string,
	Sort: string,
	Page: number,
}

export type MailAttachmentCounts = {
	Heroes: number,
	Pets: number,
	Gear: number,
	Crests: number,
}

export type MailInput = {
	Id: string,
	Claimed: boolean,
	SentAt: number,
	ExpiresAt: number,
}

local AuctionLogic = {}

AuctionLogic.Tabs = table.freeze({
	{ Id = "Market", Text = "MERCADO" },
	{ Id = "Sell", Text = "VENDER" },
	{ Id = "Mine", Text = "MEUS ANÚNCIOS" },
	{ Id = "Mail", Text = "CORREIO" },
} :: { TabSpec })

function AuctionLogic.IsKnownTab(id: string): boolean
	for _, tab in AuctionLogic.Tabs do
		if tab.Id == id then
			return true
		end
	end
	return false
end

-- =====================================================================
-- Filtros e paginação
-- =====================================================================

AuctionLogic.KindOptions = table.freeze({ "", "Hero", "Pet", "Gear", "Crest" })
AuctionLogic.RarityOptions = table.freeze({ "", "Common", "Rare", "Epic", "Legendary", "Mythic", "Secret", "Divine" })
AuctionLogic.SortOptions = table.freeze({ "PriceAsc", "PriceDesc", "Newest" })

local KIND_TEXT: { [string]: string } = {
	[""] = "Tipo: Todos",
	Hero = "Tipo: Heróis",
	Pet = "Tipo: Pets",
	Gear = "Tipo: Gear",
	Crest = "Tipo: Crests",
}

local RARITY_TEXT: { [string]: string } = {
	[""] = "Raridade: Todas",
	Common = "Raridade: Comum",
	Rare = "Raridade: Raro",
	Epic = "Raridade: Épico",
	Legendary = "Raridade: Lendário",
	Mythic = "Raridade: Mítico",
	Secret = "Raridade: Secreto",
	Divine = "Raridade: Divino",
}

local SORT_TEXT: { [string]: string } = {
	PriceAsc = "Ordem: Menor preço",
	PriceDesc = "Ordem: Maior preço",
	Newest = "Ordem: Recentes",
}

function AuctionLogic.KindText(kind: string): string
	return KIND_TEXT[kind] or KIND_TEXT[""]
end

function AuctionLogic.RarityText(rarity: string): string
	return RARITY_TEXT[rarity] or RARITY_TEXT[""]
end

function AuctionLogic.SortText(sort: string): string
	return SORT_TEXT[sort] or SORT_TEXT.PriceAsc
end

-- Próxima opção de um botão que cicla (volta ao início no fim). Valor desconhecido vira a primeira opção.
function AuctionLogic.NextOption(options: { string }, current: string): string
	for index, option in options do
		if option == current then
			return options[index % #options + 1]
		end
	end
	return options[1]
end

function AuctionLogic.DefaultFilter(): SearchFilter
	return { Kind = "", Rarity = "", Sort = "PriceAsc", Page = 1 }
end

function AuctionLogic.FilterKey(filter: SearchFilter): string
	return `{filter.Kind}|{filter.Rarity}|{filter.Sort}|{filter.Page}`
end

-- Qualquer mudança de Tipo/Raridade/Ordem volta para a página 1.
function AuctionLogic.WithFilter(filter: SearchFilter, field: string, value: string): SearchFilter
	local nextFilter: SearchFilter = {
		Kind = filter.Kind,
		Rarity = filter.Rarity,
		Sort = filter.Sort,
		Page = 1,
	}
	if field == "Kind" then
		nextFilter.Kind = value
	elseif field == "Rarity" then
		nextFilter.Rarity = value
	elseif field == "Sort" then
		nextFilter.Sort = value
	end
	return nextFilter
end

export type PageState = {
	Text: string,
	CanPrev: boolean,
	CanNext: boolean,
}

function AuctionLogic.PageState(page: number, hasMore: boolean, maxPages: number, busy: boolean): PageState
	return {
		Text = `Página {page}`,
		CanPrev = page > 1 and not busy,
		CanNext = hasMore and page < maxPages and not busy,
	}
end

function AuctionLogic.ResultsText(count: number, page: number): string
	if count == 0 then
		return if page > 1 then "Nada mais nesta página." else "Nenhum anúncio encontrado com esses filtros."
	end
	return if count == 1 then "1 anúncio" else `{count} anúncios`
end

-- =====================================================================
-- Preço e faixa
-- =====================================================================

function AuctionLogic.PriceText(price: number): string
	return `{Format.Number(price)} Fragmentos`
end

-- Só dígitos (ignora espaços, pontos e vírgulas). Vazio = sem preço (Ok = false, sem mensagem).
function AuctionLogic.ParsePrice(text: string, minPrice: number, maxPrice: number): PriceResult
	local stripped = string.gsub(text, "[%s%.,]", "")
	if stripped == "" then
		return { Ok = false, Value = 0, Message = "" }
	end
	if string.find(stripped, "^%d+$") == nil then
		return { Ok = false, Value = 0, Message = "Digite só números." }
	end
	if #stripped > 12 then
		return { Ok = false, Value = 0, Message = `Preço máximo: {Format.Number(maxPrice)}.` }
	end
	local value = tonumber(stripped) :: number
	if value < minPrice then
		return { Ok = false, Value = value, Message = `Preço mínimo: {Format.Number(minPrice)}.` }
	end
	if value > maxPrice then
		return { Ok = false, Value = value, Message = `Preço máximo: {Format.Number(maxPrice)}.` }
	end
	return { Ok = true, Value = value, Message = "" }
end

function AuctionLogic.BandText(band: Band): string
	if band.Ceiling <= 0 then
		return "Faixa de preço indisponível."
	end
	local range = `{Format.Number(band.Floor)} a {Format.Number(band.Ceiling)}`
	if band.Median > 0 then
		return `Faixa permitida: {range} (mediana {Format.Number(band.Median)})`
	end
	return `Faixa permitida: {range} (sem histórico: preço base)`
end

-- "Baixo"/"Alto" quando fora da faixa; "Ok" dentro. Faixa zerada = desconhecida (nunca bloqueia no cliente).
function AuctionLogic.PriceStatus(price: number, band: Band): string
	if price <= 0 then
		return "Empty"
	end
	if band.Ceiling <= 0 then
		return "Unknown"
	end
	if price < band.Floor then
		return "Low"
	elseif price > band.Ceiling then
		return "High"
	end
	return "Ok"
end

function AuctionLogic.PriceStatusText(status: string, band: Band): string
	if status == "Low" then
		return `Preço abaixo do mínimo ({Format.Number(band.Floor)}).`
	elseif status == "High" then
		return `Preço acima do máximo ({Format.Number(band.Ceiling)}).`
	end
	return ""
end

-- Linhas transparentes da prévia (imposto de venda queimado + taxa de listagem não reembolsável).
function AuctionLogic.PreviewLines(preview: Preview, saleTax: number, listingFee: number): { string }
	return {
		`Taxa de listagem ({Format.Percent(listingFee, 0)}): {Format.Number(preview.ListingFeeAmount)} Fragmentos, paga agora e não reembolsável.`,
		`Imposto de venda ({Format.Percent(saleTax, 0)}): {Format.Number(preview.SaleTaxAmount)} Fragmentos, queimados na venda.`,
		`Você recebe se vender: {Format.Number(preview.NetProceeds)} Fragmentos.`,
	}
end

function AuctionLogic.TaxSummary(saleTax: number, listingFee: number): string
	return `Imposto de {Format.Percent(saleTax, 0)} na venda + taxa de listagem de {Format.Percent(listingFee, 0)} (não reembolsável).`
end

-- =====================================================================
-- Listar
-- =====================================================================

export type ListInput = {
	Unlocked: boolean,
	HasItem: boolean,
	ItemTradable: boolean,
	ItemReason: string,
	PriceOk: boolean,
	PriceStatus: string, -- "Empty" | "Unknown" | "Low" | "High" | "Ok"
	PreviewPending: boolean,
	PreviewAllowed: boolean,
	PreviewReason: string,
	HavePreview: boolean,
	SlotsUsed: number,
	SlotsMax: number,
	CanAffordFee: boolean,
}

function AuctionLogic.ListButton(input: ListInput): ButtonState
	local function blocked(text: string, reason: string): ButtonState
		return { Text = text, Enabled = false, Variant = "Ghost", Reason = reason }
	end
	if not input.Unlocked then
		return blocked("BLOQUEADO", "Casa de Leilões bloqueada.")
	end
	if not input.HasItem then
		return blocked("ESCOLHA UM ITEM", "Escolha um item para vender.")
	end
	if not input.ItemTradable then
		return blocked("ITEM BLOQUEADO", input.ItemReason)
	end
	if input.SlotsMax > 0 and input.SlotsUsed >= input.SlotsMax then
		return blocked("SEM VAGAS", "Todas as vagas de anúncio estão em uso.")
	end
	if not input.PriceOk or input.PriceStatus == "Empty" then
		return blocked("DIGITE O PREÇO", "")
	end
	if input.PriceStatus == "Low" or input.PriceStatus == "High" then
		return blocked("FORA DA FAIXA", "O preço precisa ficar dentro da faixa permitida.")
	end
	if input.PreviewPending or not input.HavePreview then
		return blocked("CALCULANDO...", "")
	end
	if not input.PreviewAllowed then
		return blocked("NÃO PERMITIDO", input.PreviewReason)
	end
	if not input.CanAffordFee then
		return blocked("SEM FRAGMENTOS", "Você não tem Fragmentos para a taxa de listagem.")
	end
	return { Text = "LISTAR", Enabled = true, Variant = "Primary", Reason = "" }
end

function AuctionLogic.SlotsText(used: number, max: number): string
	return `Vagas de anúncio: {used}/{max}`
end

-- =====================================================================
-- Cartão de anúncio
-- =====================================================================

-- "23h 59min" / "12min 05s" / "Expirado".
function AuctionLogic.TimeLeftText(expiresAt: number, now: number): string
	local left = expiresAt - now
	if left <= 0 then
		return "Expirado"
	end
	return Format.Duration(left)
end

function AuctionLogic.BuyButton(
	isMine: boolean,
	price: number,
	shards: number,
	unlocked: boolean,
	expired: boolean
): ButtonState
	if not unlocked then
		return { Text = "BLOQUEADO", Enabled = false, Variant = "Ghost", Reason = "Casa de Leilões bloqueada." }
	end
	if isMine then
		return { Text = "SEU ANÚNCIO", Enabled = false, Variant = "Ghost", Reason = "" }
	end
	if expired then
		return { Text = "EXPIRADO", Enabled = false, Variant = "Ghost", Reason = "" }
	end
	if shards < price then
		return {
			Text = `FALTAM {Format.Number(price - shards)}`,
			Enabled = false,
			Variant = "Ghost",
			Reason = "Fragmentos insuficientes.",
		}
	end
	return { Text = `COMPRAR {Format.Number(price)}`, Enabled = true, Variant = "Primary", Reason = "" }
end

function AuctionLogic.BuyConfirmText(itemName: string, price: number, resaleHours: number): string
	return `{itemName} por {AuctionLogic.PriceText(price)}. Depois da compra o item fica {resaleHours}h sem poder ser revendido.`
end

function AuctionLogic.CancelConfirmText(itemName: string): string
	return `{itemName} volta para o seu CORREIO. A taxa de listagem não é reembolsada.`
end

-- =====================================================================
-- Erros
-- =====================================================================

function AuctionLogic.UnavailableText(code: string, serverMessage: string): string
	if (code == "RequirementNotMet" or code == "Locked") and serverMessage ~= "" then
		return serverMessage
	elseif code == "RequirementNotMet" or code == "Locked" then
		return "A Casa de Leilões ainda está bloqueada para a sua conta."
	elseif code == "PolicyRestricted" then
		return "Indisponível na sua região."
	elseif code == "RateLimited" then
		return "Muitas buscas seguidas. Aguarde um instante."
	end
	return "Casa de Leilões indisponível no momento. Tente novamente em instantes."
end

-- =====================================================================
-- Correio
-- =====================================================================

function AuctionLogic.IsMailExpired(expiresAt: number, now: number): boolean
	return expiresAt > 0 and expiresAt <= now
end

function AuctionLogic.MailExpiryText(expiresAt: number, now: number): string
	if expiresAt <= 0 then
		return "Não expira"
	end
	if expiresAt <= now then
		return "Expirado"
	end
	return `Expira em {Format.Duration(expiresAt - now)}`
end

-- Correspondências que o jogador ainda pode resgatar (não resgatadas e não vencidas).
function AuctionLogic.UnclaimedCount(items: { MailInput }, now: number): number
	local count = 0
	for _, item in items do
		if not item.Claimed and not AuctionLogic.IsMailExpired(item.ExpiresAt, now) then
			count += 1
		end
	end
	return count
end

-- Não resgatadas primeiro (mais novas no topo); as já resgatadas ficam de fora da lista.
function AuctionLogic.MailOrder(items: { MailInput }, now: number): { MailInput }
	local result: { MailInput } = {}
	for _, item in items do
		if not item.Claimed and not AuctionLogic.IsMailExpired(item.ExpiresAt, now) then
			table.insert(result, item)
		end
	end
	table.sort(result, function(a: MailInput, b: MailInput): boolean
		if a.SentAt ~= b.SentAt then
			return a.SentAt > b.SentAt
		end
		return a.Id > b.Id
	end)
	return result
end

function AuctionLogic.MailButton(item: MailInput, now: number): ButtonState
	if item.Claimed then
		return { Text = "RESGATADO", Enabled = false, Variant = "Ghost", Reason = "" }
	end
	if AuctionLogic.IsMailExpired(item.ExpiresAt, now) then
		return { Text = "EXPIRADO", Enabled = false, Variant = "Ghost", Reason = "" }
	end
	return { Text = "RESGATAR", Enabled = true, Variant = "Primary", Reason = "" }
end

function AuctionLogic.ClaimAllButton(unclaimed: number): ButtonState
	if unclaimed <= 0 then
		return { Text = "CAIXA VAZIA", Enabled = false, Variant = "Ghost", Reason = "" }
	end
	return { Text = `RESGATAR TUDO ({unclaimed})`, Enabled = true, Variant = "Primary", Reason = "" }
end

function AuctionLogic.AttachmentTotal(counts: MailAttachmentCounts): number
	return counts.Heroes + counts.Pets + counts.Gear + counts.Crests
end

-- "2 heróis, 1 pet, 3 equipamentos, 1 crest".
function AuctionLogic.AttachmentText(counts: MailAttachmentCounts): string
	local parts: { string } = {}
	if counts.Heroes > 0 then
		table.insert(parts, if counts.Heroes == 1 then "1 herói" else `{counts.Heroes} heróis`)
	end
	if counts.Pets > 0 then
		table.insert(parts, if counts.Pets == 1 then "1 pet" else `{counts.Pets} pets`)
	end
	if counts.Gear > 0 then
		table.insert(parts, if counts.Gear == 1 then "1 equipamento" else `{counts.Gear} equipamentos`)
	end
	if counts.Crests > 0 then
		table.insert(parts, if counts.Crests == 1 then "1 crest" else `{counts.Crests} crests`)
	end
	return table.concat(parts, ", ")
end

-- Resultado de um resgate: o que entrou e o que ficou na caixa (inventário cheio).
export type ClaimSummary = {
	Level: string, -- "Success" | "Warning" | "Info"
	Text: string,
}

function AuctionLogic.ClaimSummary(claimed: number, failed: number): ClaimSummary
	if claimed > 0 and failed > 0 then
		return {
			Level = "Warning",
			Text = `{claimed} resgatado(s). {failed} ficou na caixa: libere espaço no inventário e tente de novo.`,
		}
	elseif failed > 0 then
		return {
			Level = "Warning",
			Text = "Inventário cheio: o item continua no correio. Libere espaço e tente de novo.",
		}
	elseif claimed > 0 then
		return {
			Level = "Success",
			Text = if claimed == 1 then "Correspondência resgatada." else `{claimed} correspondências resgatadas.`,
		}
	end
	return { Level = "Info", Text = "Nada para resgatar." }
end

function AuctionLogic.ContainsId(ids: { string }, id: string): boolean
	return table.find(ids, id) ~= nil
end

return AuctionLogic
