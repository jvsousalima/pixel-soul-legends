--!strict
--[[
	Testes da lógica pura de Troca (Agente 5, Wave 4): bloqueio de itens, filtros, Fragmentos,
	contagem regressiva, botão CONFIRMAR/DESCONFIRMAR, status e lista de jogadores.
	Rodar com: lune run tests/a5_trade_logic.spec.luau
]]

local TradeLogic = require("../src/client/UI/TradeLogic")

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

local function item(uid: string, overrides: { [string]: any }?): TradeLogic.Item
	local base: { [string]: any } = {
		Kind = "Hero",
		Uid = uid,
		DefId = "x",
		Name = "Heroi " .. uid,
		Rarity = "Rare",
		RarityRank = 2,
		Level = 1,
		Awakened = false,
		IsShiny = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		ResaleLockUntil = 0,
		Locked = false,
		Equipped = false,
		InTeam = false,
		Tradable = true,
		BlockedReason = "",
		IconKey = "",
	}
	for key, value in overrides or {} do
		base[key] = value
	end
	return base :: any
end

local context: TradeLogic.Context = { Now = 1000, PaidTradingAllowed = false }

-- Bloqueios
check("livre", TradeLogic.BlockedReason(item("a"), context), "")
check("soulbound", TradeLogic.BlockedReason(item("a", { IsSoulbound = true }), context), "Vinculado à sua conta")
check(
	"pago bloqueado",
	string.find(TradeLogic.BlockedReason(item("a", { IsPaidOrigin = true }), context), "pagos") ~= nil,
	true
)
check(
	"pago liberado",
	TradeLogic.BlockedReason(item("a", { IsPaidOrigin = true }), { Now = 1000, PaidTradingAllowed = true }),
	""
)
check(
	"revenda",
	string.find(TradeLogic.BlockedReason(item("a", { ResaleLockUntil = 4600 }), context), "1h") ~= nil,
	true
)
check("revenda vencida", TradeLogic.BlockedReason(item("a", { ResaleLockUntil = 900 }), context), "")
check(
	"equipado",
	string.find(TradeLogic.BlockedReason(item("a", { Equipped = true }), context), "Equipado") ~= nil,
	true
)
check("no time", TradeLogic.BlockedReason(item("a", { InTeam = true }), context), "No time ativo")
check("travado", TradeLogic.BlockedReason(item("a", { Locked = true }), context), "Travado na bolsa")
check(
	"prioridade soulbound",
	TradeLogic.BlockedReason(item("a", { IsSoulbound = true, Equipped = true }), context),
	"Vinculado à sua conta"
)
local evaluated = TradeLogic.Evaluate(item("a", { Locked = true }), context)
check("evaluate tradable", evaluated.Tradable, false)
check("evaluate motivo", evaluated.BlockedReason, "Travado na bolsa")
check(
	"motivo servidor",
	TradeLogic.DisplayReason(item("a", { Tradable = false, BlockedReason = "Em troca" })),
	"Em troca"
)
check("motivo generico", TradeLogic.DisplayReason(item("a", { Tradable = false })), "Não negociável")
check("motivo vazio", TradeLogic.DisplayReason(item("a")), "")

-- Filtros
local items = {
	item("1", { Name = "Zed", RarityRank = 3, Rarity = "Epic" }),
	item("2", { Name = "Ana", Kind = "Pet", RarityRank = 3, Rarity = "Epic" }),
	item("3", { Name = "Bia", Tradable = false, BlockedReason = "x", RarityRank = 5, Rarity = "Mythic" }),
	item("4", { Name = "Cai", Kind = "Gear", RarityRank = 1, Rarity = "Common" }),
}
local all = TradeLogic.FilterItems(items, { Kind = "", Rarity = "", TradableOnly = false })
check("ordem negociavel primeiro", all[1].Uid, "2")
check("ordem raridade/nome", all[2].Uid, "1")
check("ordem bloqueado por ultimo", all[4].Uid, "3")
check("filtro kind", #TradeLogic.FilterItems(items, { Kind = "Pet", Rarity = "", TradableOnly = false }), 1)
check("filtro raridade", #TradeLogic.FilterItems(items, { Kind = "", Rarity = "Epic", TradableOnly = false }), 2)
check("filtro negociavel", #TradeLogic.FilterItems(items, { Kind = "", Rarity = "", TradableOnly = true }), 3)
check("conta negociaveis", TradeLogic.CountTradable(items), 3)
check("index uid", TradeLogic.IndexOfUid(items, "4"), 4)
check("index uid ausente", TradeLogic.IndexOfUid(items, "9"), nil)
check("refs", TradeLogic.Refs(items)[2].Kind, "Pet")

-- Toque
check("tap add", TradeLogic.TapItem(item("a"), false, 0, 8).Action, "Add")
check("tap remove", TradeLogic.TapItem(item("a"), true, 3, 8).Action, "Remove")
check(
	"tap bloqueado",
	TradeLogic.TapItem(item("a", { Tradable = false, BlockedReason = "Motivo" }), false, 0, 8).Message,
	"Motivo"
)
check("tap cheio", TradeLogic.TapItem(item("a"), false, 8, 8).Action, "Full")
check("tap remove quando cheio", TradeLogic.TapItem(item("a"), true, 8, 8).Action, "Remove")
check("contagem itens", TradeLogic.OfferCountText(2, 8), "2/8 itens")

-- Fragmentos
check("shards vazio", TradeLogic.ParseShards("", 500).Value, 0)
check("shards vazio ok", TradeLogic.ParseShards("", 500).Ok, true)
check("shards ok", TradeLogic.ParseShards("120", 500).Value, 120)
check("shards milhar", TradeLogic.ParseShards("1.200", 5000).Value, 1200)
check("shards letras", TradeLogic.ParseShards("12a", 500).Ok, false)
check("shards negativo", TradeLogic.ParseShards("-5", 500).Ok, false)
check("shards acima", TradeLogic.ParseShards("501", 500).Ok, false)
check("shards acima clamp", TradeLogic.ParseShards("501", 500).Value, 500)
check("shards enorme", TradeLogic.ParseShards("99999999999999", 500).Ok, false)
check("shards limite", TradeLogic.ParseShards("500", 500).Ok, true)
check("resumo nada", TradeLogic.SideSummary(0, 0), "Nada oferecido")
check("resumo item", TradeLogic.SideSummary(1, 0), "1 item")
check("resumo misto", TradeLogic.SideSummary(3, 1200), "3 itens + 1.200 Fragmentos")

-- Contagem
check("contagem 5", TradeLogic.CountdownSeconds(105, 100), 5)
check("contagem fracao", TradeLogic.CountdownSeconds(104.2, 100), 5)
check("contagem fim", TradeLogic.CountdownSeconds(100, 101), 0)
check("contagem zero", TradeLogic.CountdownSeconds(0, 100), 0)

-- Estado e botão
local function side(name: string, confirmed: boolean, count: number, shards: number): TradeLogic.SideInput
	local sideItems: { TradeLogic.Item } = {}
	for index = 1, count do
		table.insert(sideItems, item(`{name}{index}`))
	end
	return { UserId = 1, Name = name, Items = sideItems, MarketShards = shards, Confirmed = confirmed }
end
local function trade(state: string, mine: TradeLogic.SideInput, theirs: TradeLogic.SideInput): TradeLogic.TradeInput
	return {
		State = state,
		Mine = mine,
		Theirs = theirs,
		CountdownEndsAt = 0,
		DisparityWarning = false,
		CancelReason = "",
	}
end
check(
	"btn pendente",
	TradeLogic.ConfirmButton(trade("Pending", side("a", false, 1, 0), side("b", false, 0, 0))).Enabled,
	false
)
check(
	"btn vazio",
	TradeLogic.ConfirmButton(trade("Open", side("a", false, 0, 0), side("b", false, 0, 0))).Text,
	"OFEREÇA ALGO"
)
check(
	"btn confirmar",
	TradeLogic.ConfirmButton(trade("Open", side("a", false, 1, 0), side("b", false, 0, 0))).Text,
	"CONFIRMAR"
)
check(
	"btn confirmar habilitado",
	TradeLogic.ConfirmButton(trade("Open", side("a", false, 0, 50), side("b", false, 0, 0))).Enabled,
	true
)
check(
	"btn desconfirmar",
	TradeLogic.ConfirmButton(trade("Open", side("a", true, 1, 0), side("b", false, 0, 0))).Text,
	"DESCONFIRMAR"
)
check(
	"btn contagem desconfirmar",
	TradeLogic.ConfirmButton(trade("Countdown", side("a", true, 1, 0), side("b", true, 1, 0))).Enabled,
	true
)
check(
	"btn concluida",
	TradeLogic.ConfirmButton(trade("Done", side("a", true, 1, 0), side("b", true, 1, 0))).Enabled,
	false
)
check(
	"btn cancelada",
	TradeLogic.ConfirmButton(trade("Cancelled", side("a", false, 1, 0), side("b", false, 0, 0))).Text,
	"ENCERRADA"
)
check("editar aberto", TradeLogic.CanEditOffer("Open"), true)
check("editar contagem", TradeLogic.CanEditOffer("Countdown"), true)
check("editar pendente", TradeLogic.CanEditOffer("Pending"), false)
check("editar done", TradeLogic.CanEditOffer("Done"), false)
check("ativa", TradeLogic.IsActive("Pending"), true)
check("finalizada", TradeLogic.IsFinished("Cancelled"), true)

local counting = trade("Countdown", side("a", true, 1, 0), side("Bia", true, 1, 0))
counting.CountdownEndsAt = 105
check("status contagem", string.find(TradeLogic.StatusText(counting, 101), "4s") ~= nil, true)
check(
	"status pendente",
	string.find(TradeLogic.StatusText(trade("Pending", side("a", false, 0, 0), side("Bia", false, 0, 0)), 0), "Bia")
		~= nil,
	true
)
check(
	"status ele confirmou",
	string.find(
		TradeLogic.StatusText(trade("Open", side("a", false, 1, 0), side("Bia", true, 1, 0)), 0),
		"Bia confirmou"
	) ~= nil,
	true
)
check(
	"status cancelada padrao",
	TradeLogic.StatusText(trade("Cancelled", side("a", false, 0, 0), side("b", false, 0, 0)), 0),
	"Troca cancelada."
)
check("selo confirmado", TradeLogic.SideStatus(true), "CONFIRMADO")
check("selo revisando", TradeLogic.SideStatus(false), "REVISANDO")

-- Trust e erros
local limits: TradeLogic.TrustLimits = {
	MinLevel = 25,
	MinChapter = 5,
	MinPlayHours = 3,
	MinAgeDays = 14,
	AltMinLevel = 40,
	AltMinChapter = 8,
	AltMinPlayHours = 10,
}
check("trust texto", string.find(TradeLogic.TrustBlockedText(limits), "Nível 25") ~= nil, true)
check("erro requisito servidor", TradeLogic.UnavailableText("RequirementNotMet", "Falta nível"), "Falta nível")
check("erro requisito padrao", string.find(TradeLogic.UnavailableText("Locked", ""), "bloqueada") ~= nil, true)
check("erro generico", string.find(TradeLogic.UnavailableText("Internal", ""), "indisponível") ~= nil, true)
check("erro expirado", TradeLogic.UnavailableText("Expired", ""), "O convite expirou.")

-- Jogadores
local players: { TradeLogic.PlayerEntry } = {
	{ UserId = 3, Name = "zed", DisplayName = "Zed" },
	{ UserId = 1, Name = "me", DisplayName = "Me" },
	{ UserId = 2, Name = "ana", DisplayName = "Ana Maria" },
}
local others = TradeLogic.PlayerList(players, 1)
check("jogadores sem eu", #others, 2)
check("jogadores ordem", others[1].UserId, 2)
check("rotulo display", TradeLogic.PlayerLabel(others[1]), "Ana Maria (@ana)")
check("rotulo igual", TradeLogic.PlayerLabel({ UserId = 5, Name = "kai", DisplayName = "kai" }), "kai")
check("convite segundos", TradeLogic.InviteSecondsLeft(160, 100), 60)
check("convite vencido", TradeLogic.InviteSecondsLeft(90, 100), 0)
check("convite texto", TradeLogic.InviteText("Bia", 42), "Bia quer trocar com você (42s)")
check("botao convidar bloqueado", TradeLogic.InviteButton(false, false).Enabled, false)
check("botao convidar ok", TradeLogic.InviteButton(true, false).Enabled, true)
check("botao convidar enviando", TradeLogic.InviteButton(true, true).Enabled, false)

print(`a5_trade_logic: {passed} passaram, {failed} falharam`)
if failed > 0 then
	error("a5_trade_logic falhou")
end
