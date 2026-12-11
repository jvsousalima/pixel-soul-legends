--!strict
--[[
	TradeLogic.luau — Lógica pura da UI de Troca direta (Agente 5, Wave 4).

	Sem Instances e sem require de catálogo (só Format, puro): roda no Lune. Cobre o bloqueio visual dos itens
	(motivo exibido), filtros e ordenação da grade, validação do campo de Fragmentos, textos de estado da troca,
	contagem regressiva, botão CONFIRMAR/DESCONFIRMAR e a lista de jogadores. Nada aqui decide regra: o
	servidor valida tudo (Trust, Soulbound, Equipado, ResaleLock etc.); a UI só evita pedidos que ela já sabe
	que serão recusados. Veja tests/a5_trade_logic.spec.luau.
]]

local Format = require("./Format")

export type KindFilter = {
	Id: string, -- "" = todos
	Text: string,
}

-- Item pronto para exibir (o mesmo formato serve ao inventário local e ao TradeItemView do servidor).
export type Item = {
	Kind: string, -- Hero | Pet | Gear | Crest
	Uid: string,
	DefId: string,
	Name: string,
	Rarity: string,
	RarityRank: number,
	Level: number,
	Awakened: boolean,
	IsShiny: boolean,
	IsSoulbound: boolean,
	IsPaidOrigin: boolean,
	ResaleLockUntil: number,
	Locked: boolean, -- travado contra venda acidental
	Equipped: boolean, -- equipado em herói
	InTeam: boolean, -- no time ativo
	Tradable: boolean,
	BlockedReason: string, -- "" quando Tradable
	IconKey: string, -- ícone de Gear/Crest ("" para Hero/Pet)
}

export type Context = {
	Now: number,
	PaidTradingAllowed: boolean,
}

export type Filter = {
	Kind: string, -- "" = todos
	Rarity: string, -- "" = todas
	TradableOnly: boolean,
}

export type ShardsResult = {
	Ok: boolean,
	Value: number,
	Message: string, -- "" quando Ok
}

export type ButtonState = {
	Text: string,
	Enabled: boolean,
	Variant: string, -- "Primary" | "Secondary" | "Ghost" | "Danger"
}

export type SideInput = {
	UserId: number,
	Name: string,
	Items: { Item },
	MarketShards: number,
	Confirmed: boolean,
}

export type TradeInput = {
	State: string, -- Pending | Open | Countdown | Done | Cancelled
	Mine: SideInput,
	Theirs: SideInput,
	CountdownEndsAt: number,
	DisparityWarning: boolean,
	CancelReason: string,
}

export type PlayerEntry = {
	UserId: number,
	Name: string,
	DisplayName: string,
}

export type TrustLimits = {
	MinLevel: number,
	MinChapter: number,
	MinPlayHours: number,
	MinAgeDays: number,
	AltMinLevel: number,
	AltMinChapter: number,
	AltMinPlayHours: number,
}

local TradeLogic = {}

TradeLogic.KindFilters = table.freeze({
	{ Id = "", Text = "TUDO" },
	{ Id = "Hero", Text = "HERÓIS" },
	{ Id = "Pet", Text = "PETS" },
	{ Id = "Gear", Text = "GEAR" },
	{ Id = "Crest", Text = "CRESTS" },
} :: { KindFilter })

local KIND_NAMES: { [string]: string } = {
	Hero = "Herói",
	Pet = "Pet",
	Gear = "Equipamento",
	Crest = "Crest",
}

function TradeLogic.KindName(kind: string): string
	return KIND_NAMES[kind] or kind
end

function TradeLogic.IsKnownKind(kind: string): boolean
	return KIND_NAMES[kind] ~= nil
end

-- =====================================================================
-- Bloqueio de itens
-- =====================================================================

-- Motivo curto de um item não poder ser negociado ("" = pode). Ordem: o que o jogador não resolve sozinho
-- (vinculado, origem paga, revenda) vem antes do que ele resolve (equipado, no time, travado).
function TradeLogic.BlockedReason(item: Item, context: Context): string
	if item.IsSoulbound then
		return "Vinculado à sua conta"
	end
	if item.IsPaidOrigin and not context.PaidTradingAllowed then
		return "Troca de itens pagos indisponível"
	end
	if item.ResaleLockUntil > context.Now then
		return `Revenda liberada em {Format.Duration(item.ResaleLockUntil - context.Now)}`
	end
	if item.Equipped then
		return "Equipado: remova antes"
	end
	if item.InTeam then
		return "No time ativo"
	end
	if item.Locked then
		return "Travado na bolsa"
	end
	return ""
end

-- Preenche Tradable/BlockedReason de um item local (o servidor revalida na hora da troca).
function TradeLogic.Evaluate(item: Item, context: Context): Item
	local reason = TradeLogic.BlockedReason(item, context)
	item.BlockedReason = reason
	item.Tradable = reason == ""
	return item
end

-- Motivo exibido: o do servidor tem prioridade (ele conhece regras que o cliente não replica).
function TradeLogic.DisplayReason(item: Item): string
	if item.Tradable then
		return ""
	end
	if item.BlockedReason ~= "" then
		return Format.DisplayText(item.BlockedReason)
	end
	return "Não negociável"
end

-- =====================================================================
-- Grade de itens
-- =====================================================================

local function byDisplayOrder(a: Item, b: Item): boolean
	if a.Tradable ~= b.Tradable then
		return a.Tradable
	end
	if a.RarityRank ~= b.RarityRank then
		return a.RarityRank > b.RarityRank
	end
	if a.Name ~= b.Name then
		return a.Name < b.Name
	end
	if a.Level ~= b.Level then
		return a.Level > b.Level
	end
	return a.Uid < b.Uid
end

-- Filtra e ordena (negociáveis primeiro, depois raridade desc, nome). Não muta a entrada.
function TradeLogic.FilterItems(items: { Item }, filter: Filter): { Item }
	local result: { Item } = {}
	for _, item in items do
		if filter.Kind ~= "" and item.Kind ~= filter.Kind then
			continue
		end
		if filter.Rarity ~= "" and item.Rarity ~= filter.Rarity then
			continue
		end
		if filter.TradableOnly and not item.Tradable then
			continue
		end
		table.insert(result, item)
	end
	table.sort(result, byDisplayOrder)
	return result
end

function TradeLogic.CountTradable(items: { Item }): number
	local count = 0
	for _, item in items do
		if item.Tradable then
			count += 1
		end
	end
	return count
end

function TradeLogic.IndexOfUid(items: { Item }, uid: string): number?
	for index, item in items do
		if item.Uid == uid then
			return index
		end
	end
	return nil
end

-- Referências {Kind, Uid} para SetTradeOffer.
function TradeLogic.Refs(items: { Item }): { { Kind: string, Uid: string } }
	local refs: { { Kind: string, Uid: string } } = {}
	for _, item in items do
		table.insert(refs, { Kind = item.Kind, Uid = item.Uid })
	end
	return refs
end

-- Estado do toque num item da grade: adicionar, remover ou bloqueado (com motivo).
export type TapState = {
	Action: string, -- "Add" | "Remove" | "Blocked" | "Full"
	Message: string, -- aviso curto para toast ("" quando Add/Remove)
}

function TradeLogic.TapItem(item: Item, offered: boolean, offerCount: number, maxItems: number): TapState
	if offered then
		return { Action = "Remove", Message = "" }
	end
	if not item.Tradable then
		return { Action = "Blocked", Message = TradeLogic.DisplayReason(item) }
	end
	if offerCount >= maxItems then
		return { Action = "Full", Message = `Máximo de {maxItems} itens por lado.` }
	end
	return { Action = "Add", Message = "" }
end

function TradeLogic.OfferCountText(count: number, maxItems: number): string
	return `{count}/{maxItems} itens`
end

-- =====================================================================
-- Fragmentos
-- =====================================================================

-- Aceita só dígitos (ignora espaços, pontos e vírgulas de milhar). Vazio = 0. Acima do máximo = erro.
function TradeLogic.ParseShards(text: string, maxValue: number): ShardsResult
	local stripped = string.gsub(text, "[%s%.,]", "")
	if stripped == "" then
		return { Ok = true, Value = 0, Message = "" }
	end
	if string.find(stripped, "^%d+$") == nil then
		return { Ok = false, Value = 0, Message = "Digite só números." }
	end
	if #stripped > 12 then
		return { Ok = false, Value = 0, Message = `Máximo {Format.Number(maxValue)} Fragmentos.` }
	end
	local value = tonumber(stripped) :: number
	if value > maxValue then
		return { Ok = false, Value = maxValue, Message = `Você só tem {Format.Number(maxValue)} Fragmentos.` }
	end
	return { Ok = true, Value = value, Message = "" }
end

-- Texto de um lado: "3 itens + 1.200 Fragmentos" / "Nada oferecido".
function TradeLogic.SideSummary(items: number, shards: number): string
	local parts: { string } = {}
	if items > 0 then
		table.insert(parts, if items == 1 then "1 item" else `{items} itens`)
	end
	if shards > 0 then
		table.insert(parts, `{Format.Number(shards)} Fragmentos`)
	end
	if #parts == 0 then
		return "Nada oferecido"
	end
	return table.concat(parts, " + ")
end

function TradeLogic.IsEmptyOffer(side: SideInput): boolean
	return #side.Items == 0 and side.MarketShards <= 0
end

-- =====================================================================
-- Estado da troca
-- =====================================================================

-- Segundos inteiros que faltam (arredonda para cima: o 5 aparece antes do 4). 0 fora de Countdown.
function TradeLogic.CountdownSeconds(endsAt: number, now: number): number
	if endsAt <= 0 then
		return 0
	end
	return math.max(0, math.ceil(endsAt - now))
end

function TradeLogic.IsActive(state: string): boolean
	return state == "Pending" or state == "Open" or state == "Countdown"
end

function TradeLogic.IsFinished(state: string): boolean
	return state == "Done" or state == "Cancelled"
end

function TradeLogic.CancelReasonText(reason: string): string
	if reason == "" then
		return "Troca cancelada."
	end
	return Format.DisplayText(reason)
end

-- Linha de status no topo da troca.
function TradeLogic.StatusText(trade: TradeInput, now: number): string
	local state = trade.State
	if state == "Pending" then
		return `Aguardando {trade.Theirs.Name} aceitar o convite...`
	elseif state == "Countdown" then
		local seconds = TradeLogic.CountdownSeconds(trade.CountdownEndsAt, now)
		return `Concluindo em {seconds}s. Mudar a oferta reinicia a contagem.`
	elseif state == "Done" then
		return "Troca concluída! Os itens já estão com você."
	elseif state == "Cancelled" then
		return TradeLogic.CancelReasonText(trade.CancelReason)
	end
	if trade.Mine.Confirmed and not trade.Theirs.Confirmed then
		return `Você confirmou. Aguardando {trade.Theirs.Name}...`
	elseif trade.Theirs.Confirmed and not trade.Mine.Confirmed then
		return `{trade.Theirs.Name} confirmou. Revise a oferta e confirme.`
	end
	return "Monte sua oferta e confirme quando estiver pronto."
end

-- "Confirmado" / "Revisando" para o selo de cada lado.
function TradeLogic.SideStatus(confirmed: boolean): string
	return if confirmed then "CONFIRMADO" else "REVISANDO"
end

-- CONFIRMAR / DESCONFIRMAR. Desconfirmar vale também durante a contagem (cancela o relógio).
function TradeLogic.ConfirmButton(trade: TradeInput): ButtonState
	local state = trade.State
	if state == "Pending" then
		return { Text = "AGUARDANDO ACEITE", Enabled = false, Variant = "Ghost" }
	elseif state == "Done" then
		return { Text = "CONCLUÍDA", Enabled = false, Variant = "Ghost" }
	elseif state == "Cancelled" then
		return { Text = "ENCERRADA", Enabled = false, Variant = "Ghost" }
	end
	if trade.Mine.Confirmed then
		return { Text = "DESCONFIRMAR", Enabled = true, Variant = "Secondary" }
	end
	if TradeLogic.IsEmptyOffer(trade.Mine) and TradeLogic.IsEmptyOffer(trade.Theirs) then
		return { Text = "OFEREÇA ALGO", Enabled = false, Variant = "Ghost" }
	end
	return { Text = "CONFIRMAR", Enabled = true, Variant = "Primary" }
end

-- A oferta só pode ser editada enquanto a troca está aberta ou em contagem (editar reinicia a contagem).
function TradeLogic.CanEditOffer(state: string): boolean
	return state == "Open" or state == "Countdown"
end

function TradeLogic.DisparityText(): string
	return "ATENÇÃO: o valor desta troca parece muito desigual. Confira se não é um golpe antes de confirmar."
end

-- =====================================================================
-- Trust e erros
-- =====================================================================

function TradeLogic.TrustRequirementText(limits: TrustLimits): string
	return `Nível {limits.MinLevel}, Capítulo {limits.MinChapter} concluído, {limits.MinPlayHours}h de jogo ativo e conta com {limits.MinAgeDays} dias. Ou Nível {limits.AltMinLevel}, Capítulo {limits.AltMinChapter} e {limits.AltMinPlayHours}h de jogo.`
end

function TradeLogic.TrustBlockedText(limits: TrustLimits): string
	return `Troca bloqueada para proteger a economia. Requisitos: {TradeLogic.TrustRequirementText(limits)}`
end

-- Mensagem amigável por código de erro do servidor (a UI nunca mostra o código cru).
function TradeLogic.UnavailableText(code: string, serverMessage: string): string
	if (code == "RequirementNotMet" or code == "Locked") and serverMessage ~= "" then
		return serverMessage
	elseif code == "RequirementNotMet" or code == "Locked" then
		return "Troca ainda bloqueada para a sua conta."
	elseif code == "PolicyRestricted" then
		return "Troca indisponível na sua região."
	elseif code == "NotFound" then
		return "Jogador ou troca não encontrados."
	elseif code == "InvalidState" or code == "Busy" then
		return "Esse jogador está ocupado em outra troca."
	elseif code == "Expired" then
		return "O convite expirou."
	elseif code == "RateLimited" then
		return "Aguarde um instante e tente de novo."
	end
	return "Troca indisponível no momento. Tente novamente em instantes."
end

-- =====================================================================
-- Jogadores e convite
-- =====================================================================

-- Lista de jogadores do servidor sem o próprio, em ordem alfabética.
function TradeLogic.PlayerList(players: { PlayerEntry }, selfUserId: number): { PlayerEntry }
	local result: { PlayerEntry } = {}
	for _, player in players do
		if player.UserId ~= selfUserId and player.UserId > 0 then
			table.insert(result, player)
		end
	end
	table.sort(result, function(a: PlayerEntry, b: PlayerEntry): boolean
		local nameA = string.lower(a.DisplayName)
		local nameB = string.lower(b.DisplayName)
		if nameA ~= nameB then
			return nameA < nameB
		end
		return a.UserId < b.UserId
	end)
	return result
end

function TradeLogic.PlayerLabel(player: PlayerEntry): string
	if player.DisplayName ~= player.Name and player.DisplayName ~= "" then
		return `{player.DisplayName} (@{player.Name})`
	end
	return player.Name
end

function TradeLogic.InviteSecondsLeft(expiresAt: number, now: number): number
	return math.max(0, math.ceil(expiresAt - now))
end

function TradeLogic.InviteText(fromName: string, secondsLeft: number): string
	return `{fromName} quer trocar com você ({secondsLeft}s)`
end

-- Botão CONVIDAR de um jogador da lista.
function TradeLogic.InviteButton(unlocked: boolean, busy: boolean): ButtonState
	if not unlocked then
		return { Text = "BLOQUEADO", Enabled = false, Variant = "Ghost" }
	end
	if busy then
		return { Text = "ENVIANDO...", Enabled = false, Variant = "Ghost" }
	end
	return { Text = "CONVIDAR", Enabled = true, Variant = "Primary" }
end

return TradeLogic
