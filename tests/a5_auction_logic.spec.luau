--!strict
--[[
	Testes da lógica pura do Leilão e do Correio (Agente 5, Wave 4): abas, filtros, paginação, preço contra
	a faixa, botões (listar, comprar, correio) e textos de resgate.
	Rodar com: lune run tests/a5_auction_logic.spec.luau
]]

local AuctionLogic = require("../src/client/UI/AuctionLogic")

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

-- Abas
check("abas", #AuctionLogic.Tabs, 4)
check("aba conhecida", AuctionLogic.IsKnownTab("Mail"), true)
check("aba desconhecida", AuctionLogic.IsKnownTab("X"), false)

-- Filtros
check("cicla kind", AuctionLogic.NextOption(AuctionLogic.KindOptions, ""), "Hero")
check("cicla kind volta", AuctionLogic.NextOption(AuctionLogic.KindOptions, "Crest"), "")
check("cicla desconhecido", AuctionLogic.NextOption(AuctionLogic.SortOptions, "?"), "PriceAsc")
check("cicla sort", AuctionLogic.NextOption(AuctionLogic.SortOptions, "Newest"), "PriceAsc")
check("rarity opcoes", #AuctionLogic.RarityOptions, 8)
check("texto kind", AuctionLogic.KindText("Pet"), "Tipo: Pets")
check("texto kind padrao", AuctionLogic.KindText("Zzz"), "Tipo: Todos")
check("texto sort", AuctionLogic.SortText("PriceDesc"), "Ordem: Maior preço")
local base = AuctionLogic.DefaultFilter()
check("filtro padrao", base.Page, 1)
local paged: AuctionLogic.SearchFilter = { Kind = "", Rarity = "", Sort = "PriceAsc", Page = 4 }
local changed = AuctionLogic.WithFilter(paged, "Rarity", "Epic")
check("filtro muda raridade", changed.Rarity, "Epic")
check("filtro volta pagina 1", changed.Page, 1)
check("filtro original intacto", paged.Page, 4)
check("chave filtro", AuctionLogic.FilterKey(changed), "|Epic|PriceAsc|1")

-- Paginação
check("pagina 1 sem anterior", AuctionLogic.PageState(1, true, 25, false).CanPrev, false)
check("pagina 1 proxima", AuctionLogic.PageState(1, true, 25, false).CanNext, true)
check("pagina sem mais", AuctionLogic.PageState(3, false, 25, false).CanNext, false)
check("pagina max", AuctionLogic.PageState(25, true, 25, false).CanNext, false)
check("pagina ocupada", AuctionLogic.PageState(3, true, 25, true).CanPrev, false)
check("pagina texto", AuctionLogic.PageState(3, true, 25, false).Text, "Página 3")
check("resultados vazio", string.find(AuctionLogic.ResultsText(0, 1), "Nenhum") ~= nil, true)
check("resultados pagina vazia", AuctionLogic.ResultsText(0, 2), "Nada mais nesta página.")
check("resultados um", AuctionLogic.ResultsText(1, 1), "1 anúncio")
check("resultados varios", AuctionLogic.ResultsText(12, 1), "12 anúncios")

-- Preço
check("preco vazio", AuctionLogic.ParsePrice("", 1, 1000).Ok, false)
check("preco vazio sem msg", AuctionLogic.ParsePrice("", 1, 1000).Message, "")
check("preco ok", AuctionLogic.ParsePrice("250", 1, 1000).Value, 250)
check("preco milhar", AuctionLogic.ParsePrice("1.000", 1, 5000).Value, 1000)
check("preco letras", AuctionLogic.ParsePrice("a1", 1, 1000).Ok, false)
check("preco zero", AuctionLogic.ParsePrice("0", 1, 1000).Ok, false)
check("preco acima", AuctionLogic.ParsePrice("1001", 1, 1000).Ok, false)
check("preco enorme", AuctionLogic.ParsePrice("99999999999999999", 1, 1000).Ok, false)
check("preco limite", AuctionLogic.ParsePrice("1000", 1, 1000).Ok, true)
check("preco negativo", AuctionLogic.ParsePrice("-3", 1, 1000).Ok, false)
local band: AuctionLogic.Band = { Floor = 100, Ceiling = 500, Median = 250 }
check("faixa ok", AuctionLogic.PriceStatus(100, band), "Ok")
check("faixa teto", AuctionLogic.PriceStatus(500, band), "Ok")
check("faixa baixo", AuctionLogic.PriceStatus(99, band), "Low")
check("faixa alto", AuctionLogic.PriceStatus(501, band), "High")
check("faixa vazio", AuctionLogic.PriceStatus(0, band), "Empty")
check("faixa desconhecida", AuctionLogic.PriceStatus(50, { Floor = 0, Ceiling = 0, Median = 0 }), "Unknown")
check("faixa texto mediana", string.find(AuctionLogic.BandText(band), "mediana 250") ~= nil, true)
check(
	"faixa texto base",
	string.find(AuctionLogic.BandText({ Floor = 5, Ceiling = 25, Median = 0 }), "sem histórico") ~= nil,
	true
)
check("status baixo texto", string.find(AuctionLogic.PriceStatusText("Low", band), "mínimo") ~= nil, true)
check("status ok texto", AuctionLogic.PriceStatusText("Ok", band), "")
local preview: AuctionLogic.Preview = {
	Allowed = true,
	Reason = "",
	Band = band,
	ListingFeeAmount = 5,
	SaleTaxAmount = 25,
	NetProceeds = 225,
}
local lines = AuctionLogic.PreviewLines(preview, 0.1, 0.02)
check("linhas prévia", #lines, 3)
check("linha taxa listagem", string.find(lines[1], "2%%") ~= nil, true)
check("linha imposto", string.find(lines[2], "10%%") ~= nil, true)
check("linha liquido", string.find(lines[3], "225") ~= nil, true)

-- Listar
local function listInput(overrides: { [string]: any }?): AuctionLogic.ListInput
	local input: { [string]: any } = {
		Unlocked = true,
		HasItem = true,
		ItemTradable = true,
		ItemReason = "",
		PriceOk = true,
		PriceStatus = "Ok",
		PreviewPending = false,
		PreviewAllowed = true,
		PreviewReason = "",
		HavePreview = true,
		SlotsUsed = 1,
		SlotsMax = 3,
		CanAffordFee = true,
	}
	for key, value in overrides or {} do
		input[key] = value
	end
	return input :: any
end
check("listar ok", AuctionLogic.ListButton(listInput()).Enabled, true)
check("listar texto", AuctionLogic.ListButton(listInput()).Text, "LISTAR")
check("listar bloqueado", AuctionLogic.ListButton(listInput({ Unlocked = false })).Enabled, false)
check("listar sem item", AuctionLogic.ListButton(listInput({ HasItem = false })).Text, "ESCOLHA UM ITEM")
check(
	"listar item bloqueado",
	AuctionLogic.ListButton(listInput({ ItemTradable = false, ItemReason = "Equipado" })).Reason,
	"Equipado"
)
check("listar sem vagas", AuctionLogic.ListButton(listInput({ SlotsUsed = 3 })).Text, "SEM VAGAS")
check(
	"listar sem preco",
	AuctionLogic.ListButton(listInput({ PriceOk = false, PriceStatus = "Empty" })).Text,
	"DIGITE O PREÇO"
)
check("listar abaixo", AuctionLogic.ListButton(listInput({ PriceStatus = "Low" })).Text, "FORA DA FAIXA")
check("listar acima", AuctionLogic.ListButton(listInput({ PriceStatus = "High" })).Enabled, false)
check("listar calculando", AuctionLogic.ListButton(listInput({ PreviewPending = true })).Text, "CALCULANDO...")
check("listar sem prévia", AuctionLogic.ListButton(listInput({ HavePreview = false })).Enabled, false)
check(
	"listar prévia negada",
	AuctionLogic.ListButton(listInput({ PreviewAllowed = false, PreviewReason = "Cooldown" })).Reason,
	"Cooldown"
)
check("listar sem taxa", AuctionLogic.ListButton(listInput({ CanAffordFee = false })).Text, "SEM FRAGMENTOS")
check("vagas texto", AuctionLogic.SlotsText(2, 5), "Vagas de anúncio: 2/5")

-- Compra e tempo
check("tempo", AuctionLogic.TimeLeftText(7300, 100), "2h 00min")
check("tempo expirado", AuctionLogic.TimeLeftText(100, 100), "Expirado")
check("comprar ok", AuctionLogic.BuyButton(false, 100, 500, true, false).Enabled, true)
check("comprar texto", AuctionLogic.BuyButton(false, 100, 500, true, false).Text, "COMPRAR 100")
check("comprar faltam", AuctionLogic.BuyButton(false, 100, 40, true, false).Text, "FALTAM 60")
check("comprar meu", AuctionLogic.BuyButton(true, 100, 500, true, false).Text, "SEU ANÚNCIO")
check("comprar expirado", AuctionLogic.BuyButton(false, 100, 500, true, true).Enabled, false)
check("comprar bloqueado", AuctionLogic.BuyButton(false, 100, 500, false, false).Text, "BLOQUEADO")
check("compra confirma", string.find(AuctionLogic.BuyConfirmText("Espada", 100, 24), "24h") ~= nil, true)
check("cancelar confirma", string.find(AuctionLogic.CancelConfirmText("Espada"), "não é reembolsada") ~= nil, true)
check("erro leilao servidor", AuctionLogic.UnavailableText("RequirementNotMet", "Falta nível 25"), "Falta nível 25")
check("erro leilao generico", string.find(AuctionLogic.UnavailableText("Internal", ""), "indisponível") ~= nil, true)
check("resumo taxas", string.find(AuctionLogic.TaxSummary(0.1, 0.02), "10%%") ~= nil, true)

-- Correio
local mails: { AuctionLogic.MailInput } = {
	{ Id = "1", Claimed = false, SentAt = 10, ExpiresAt = 0 },
	{ Id = "2", Claimed = true, SentAt = 20, ExpiresAt = 0 },
	{ Id = "3", Claimed = false, SentAt = 30, ExpiresAt = 500 },
	{ Id = "4", Claimed = false, SentAt = 40, ExpiresAt = 50 },
}
check("correio nao resgatadas", AuctionLogic.UnclaimedCount(mails, 100), 2)
local ordered = AuctionLogic.MailOrder(mails, 100)
check("correio ordem tamanho", #ordered, 2)
check("correio mais nova primeiro", ordered[1].Id, "3")
check("correio expirada fora", AuctionLogic.IsMailExpired(50, 100), true)
check("correio sem expiracao", AuctionLogic.IsMailExpired(0, 100), false)
check("correio expira texto", AuctionLogic.MailExpiryText(0, 100), "Não expira")
check("correio expira em", string.find(AuctionLogic.MailExpiryText(3700, 100), "Expira em") ~= nil, true)
check("correio botao", AuctionLogic.MailButton(mails[1], 100).Enabled, true)
check("correio botao resgatada", AuctionLogic.MailButton(mails[2], 100).Text, "RESGATADO")
check("correio botao expirada", AuctionLogic.MailButton(mails[4], 100).Text, "EXPIRADO")
check("resgatar tudo", AuctionLogic.ClaimAllButton(3).Text, "RESGATAR TUDO (3)")
check("resgatar tudo vazio", AuctionLogic.ClaimAllButton(0).Enabled, false)
local counts: AuctionLogic.MailAttachmentCounts = { Heroes = 2, Pets = 1, Gear = 0, Crests = 1 }
check("anexos total", AuctionLogic.AttachmentTotal(counts), 4)
check("anexos texto", AuctionLogic.AttachmentText(counts), "2 heróis, 1 pet, 1 crest")
check("anexos vazio", AuctionLogic.AttachmentText({ Heroes = 0, Pets = 0, Gear = 0, Crests = 0 }), "")
check("resgate cheio", AuctionLogic.ClaimSummary(0, 1).Level, "Warning")
check("resgate parcial", string.find(AuctionLogic.ClaimSummary(2, 1).Text, "ficou na caixa") ~= nil, true)
check("resgate um", AuctionLogic.ClaimSummary(1, 0).Text, "Correspondência resgatada.")
check("resgate varios", AuctionLogic.ClaimSummary(3, 0).Text, "3 correspondências resgatadas.")
check("resgate nada", AuctionLogic.ClaimSummary(0, 0).Level, "Info")
check("contem id", AuctionLogic.ContainsId({ "a", "b" }, "b"), true)

print(`a5_auction_logic: {passed} passaram, {failed} falharam`)
if failed > 0 then
	error("a5_auction_logic falhou")
end
