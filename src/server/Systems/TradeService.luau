--!strict
--[[
	TradeService.luau — Trading direto atômico entre dois jogadores do MESMO servidor (Agente 2, Wave 4B).

	Fluxo: RequestTrade (convite expira em Trade.RequestExpirySeconds) -> RespondTrade -> SetTradeOffer (até
	MaxItemsPerSide itens + MarketShards, a ÚNICA moeda trocável) -> ConfirmTrade de ambos -> Countdown de
	Trade.CountdownSeconds que RESETA (confirmações zeradas, volta a Open) se qualquer oferta mudar -> execução.

	Execução atômica
	- PlayerLockService.RunLockedPair trava min(UserId) -> max(UserId) (sem deadlock, mesmo com convites cruzados).
	- DENTRO dos locks tudo é revalidado para os DOIS lados (Trust Gate, Soulbound, PaidOrigin x Policy de ambos,
	  ResaleLock, equipado/Locked/time/batalha, posse, saldo de MarketShards, MaxBalance e capacidade do receptor) e só
	  então aplicado, sem yield: tudo-ou-nada. Qualquer falha cancela sem mutar. Desconexão no meio cancela.
	- Uids são por perfil: o item movido recebe Uid novo no receptor; Rolls/Level/Awakened/Shiny/AcquiredAt são
	  preservados. Source passa a "Trade".

	Anti-abuso: tentativas inválidas (item de outro jogador, bloqueado, confirmar sem estado, trade alheia) chamam
	AntiAbuseService.RecordInvalidState. Alerta de disparidade (valor-base por raridade) só AVISA.

	Auditoria: DataStore "TradeAudit_v1" (chave "u<UserId>", últimas Trade.MaxAuditEntries), fallback em memória só no
	Studio. Só UserIds, sem nomes. Gravada fora dos locks.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ServiceTypes = require("../ServiceTypes")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local PlayerLockService = require("../Core/PlayerLockService") :: ServiceTypes.PlayerLockServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local ComplianceService = require("../Core/ComplianceService") :: ServiceTypes.ComplianceServiceApi
local EventSender = require("./EventSender")
local CombatEngine = require("./CombatEngine")
local MarketItems = require("./MarketItems")
local MarketStore = require("./MarketStore")

local T = GameConstants.Trade
local LOCK_RETRY_ATTEMPTS = 12
local LOCK_RETRY_SECONDS = 0.25
-- Teto diário de MarketShards ENVIADAS por troca direta, por jogador (anti-RMT/funneling). [Mover p/ GameConstants.Trade]
local TRADE_DAILY_SHARDS_CAP = GameConstants.Trade.DailyShardsCap
local SHARDS_MAX = GameConstants.Currency.Rules["MarketShards" :: Types.CurrencyId].MaxBalance

type Side = {
	Player: Player,
	UserId: number,
	Name: string,
	Items: { Types.ItemRef },
	Shards: number,
	Confirmed: boolean,
	Snapshots: { [string]: string }, -- impressão digital dos itens ofertados (anti bait-and-switch)
}

type Trade = {
	Id: string,
	A: Side,
	B: Side,
	State: Types.TradeState,
	CountdownEndsAt: number,
	Token: number,
	CancelReason: string,
}

local trove = Trove.new()
local tradesById: { [string]: Trade } = {}
local tradeByPlayer: { [Player]: Trade } = {}
local counter = 0
local auditBackend: MarketStore.Durable? = nil
local started = false
local sentCache: { [number]: { Day: number, Sent: number } } = {}

local TradeService = {}

-- =====================================================================
-- Utilidades
-- =====================================================================

local function isValidShards(value: number): boolean
	return value == value and value >= 0 and value <= SHARDS_MAX and value % 1 == 0
end

local function sideOf(trade: Trade, player: Player): Side?
	if trade.A.Player == player then
		return trade.A
	elseif trade.B.Player == player then
		return trade.B
	end
	return nil
end

local function otherSide(trade: Trade, side: Side): Side
	if side == trade.A then
		return trade.B
	end
	return trade.A
end

local function getAudit(): MarketStore.Durable
	if auditBackend ~= nil then
		return auditBackend
	end
	local resolved = MarketStore.ResolveDurable(GameConstants.Persistence.TradeAuditStoreName, "TradeService")
	if auditBackend ~= nil then
		return auditBackend :: any
	end
	auditBackend = resolved
	return resolved
end

local function presentProfile(player: Player): Types.ProfileData?
	if player.Parent ~= Players then
		return nil
	end
	return DataService.GetProfile(player)
end

local function today(): number
	return os.time() // 86400
end

-- Carrega (uma vez por dia) o total de MarketShards já enviadas por troca; pode dar yield.
local function ensureSent(userId: number)
	local cached = sentCache[userId]
	if cached ~= nil and cached.Day == today() then
		return
	end
	local ok, value = getAudit().Get("d" .. userId)
	local entry = { Day = today(), Sent = 0 }
	if ok and type(value) == "table" and value.Day == today() and type(value.Sent) == "number" then
		entry.Sent = value.Sent
	end
	sentCache[userId] = entry
end

local function sentToday(userId: number): number
	local cached = sentCache[userId]
	if cached ~= nil and cached.Day == today() then
		return cached.Sent
	end
	return 0
end

local function snapshotSide(side: Side)
	local snaps: { [string]: string } = {}
	local profile = presentProfile(side.Player)
	if profile ~= nil then
		for _, ref in side.Items do
			local item = MarketItems.Find(profile, ref)
			if item ~= nil then
				snaps[ref.Kind .. ":" .. ref.Uid] = MarketItems.Fingerprint(ref.Kind, item)
			end
		end
	end
	side.Snapshots = snaps
end

local function snapshotsMatch(side: Side): boolean
	local profile = presentProfile(side.Player)
	if profile == nil then
		return false
	end
	for _, ref in side.Items do
		local item = MarketItems.Find(profile, ref)
		if item == nil or side.Snapshots[ref.Kind .. ":" .. ref.Uid] ~= MarketItems.Fingerprint(ref.Kind, item) then
			return false
		end
	end
	return true
end

-- Item bloqueado para ESTE par (regras do dono + Policy do receptor para itens de origem paga).
local function blockReasonFor(owner: Player, receiver: Player, kind: Types.TradeItemKind, item: any): string
	local profile = presentProfile(owner)
	if profile == nil then
		return "perfil indisponível"
	end
	local reason = MarketItems.BlockReason(owner, profile, kind, item)
	if reason ~= "" then
		return reason
	end
	if item.IsPaidOrigin == true and not ComplianceService.CanTradePaidItems(receiver) then
		return "origem paga restrita para o receptor"
	end
	return ""
end

local function sideItemViews(trade: Trade, side: Side): { Types.TradeItemView }
	local views: { Types.TradeItemView } = {}
	local profile = presentProfile(side.Player)
	if profile == nil then
		return views
	end
	local other = otherSide(trade, side)
	for _, ref in side.Items do
		local item = MarketItems.Find(profile, ref)
		if item ~= nil then
			local view = MarketItems.View(side.Player, profile, ref.Kind, item)
			if view.Tradable then
				local extra = blockReasonFor(side.Player, other.Player, ref.Kind, item)
				if extra ~= "" then
					view.Tradable = false
					view.BlockedReason = extra
				end
			end
			table.insert(views, view)
		end
	end
	return views
end

local function sideView(trade: Trade, side: Side): Types.TradeSideView
	return {
		UserId = side.UserId,
		Name = side.Name,
		Items = sideItemViews(trade, side),
		MarketShards = side.Shards,
		Confirmed = side.Confirmed,
	}
end

local function sideValue(side: Side): number
	local profile = presentProfile(side.Player)
	local total = side.Shards
	if profile ~= nil then
		for _, ref in side.Items do
			local item = MarketItems.Find(profile, ref)
			if item ~= nil then
				total += MarketItems.BaseValue(ref.Kind, item)
			end
		end
	end
	return total
end

local function disparity(trade: Trade): boolean
	local a = sideValue(trade.A)
	local b = sideValue(trade.B)
	local high = math.max(a, b)
	local low = math.min(a, b)
	if high <= 0 then
		return false
	end
	return low == 0 or high / low >= T.DisparityWarningRatio
end

local function buildView(trade: Trade, viewer: Side): Types.TradeView
	local theirs = sideView(trade, otherSide(trade, viewer))
	for _, view in theirs.Items do
		-- O outro lado só sabe SE o item está indisponível, não o motivo (Soulbound, origem paga, etc.).
		if not view.Tradable then
			view.BlockedReason = "indisponível"
		end
	end
	return {
		TradeId = trade.Id,
		State = trade.State,
		Mine = sideView(trade, viewer),
		Theirs = theirs,
		CountdownEndsAt = if trade.State == "Countdown" then trade.CountdownEndsAt else 0,
		DisparityWarning = disparity(trade),
		CancelReason = trade.CancelReason,
	}
end

local function broadcast(trade: Trade)
	EventSender.Send(trade.A.Player, "TradeUpdate", buildView(trade, trade.A))
	EventSender.Send(trade.B.Player, "TradeUpdate", buildView(trade, trade.B))
end

local function release(trade: Trade)
	tradesById[trade.Id] = nil
	if tradeByPlayer[trade.A.Player] == trade then
		tradeByPlayer[trade.A.Player] = nil
	end
	if tradeByPlayer[trade.B.Player] == trade then
		tradeByPlayer[trade.B.Player] = nil
	end
end

local function cancelTrade(trade: Trade, reason: string)
	if trade.State == "Done" or trade.State == "Cancelled" then
		return
	end
	trade.State = "Cancelled"
	trade.CancelReason = reason
	trade.Token += 1
	trade.CountdownEndsAt = 0
	trade.A.Confirmed = false
	trade.B.Confirmed = false
	release(trade)
	broadcast(trade)
end

local function invalid(player: Player, reason: string)
	AntiAbuseService.RecordInvalidState(player, reason)
end

local function gateFail(player: Player): Types.Failure?
	if DataService.GetProfile(player) == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if not AntiAbuseService.IsTradeUnlocked(player) then
		return NetworkSchema.Fail(
			"RequirementNotMet",
			"troca bloqueada: nível/capítulo/tempo de jogo/idade da conta insuficientes"
		)
	end
	if AntiAbuseService.IsThrottled(player) then
		return NetworkSchema.Fail("Locked", "troca temporariamente indisponível")
	end
	return nil
end

-- Valida a oferta de `side` (itens existem, são do dono e negociáveis; saldo). (código, mensagem) se falhar.
local function offerFailure(trade: Trade, side: Side, items: { Types.ItemRef }, shards: number): Types.Failure?
	local profile = presentProfile(side.Player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil indisponível")
	end
	if #items > T.MaxItemsPerSide or not isValidShards(shards) then
		return NetworkSchema.Fail("InvalidPayload", "oferta inválida")
	end
	if shards > profile.Currencies.MarketShards then
		return NetworkSchema.Fail("InsufficientFunds", "MarketShards insuficientes")
	end
	if shards > 0 and sentToday(side.UserId) + shards > TRADE_DAILY_SHARDS_CAP then
		invalid(side.Player, "TradeDailyShardsCap")
		return NetworkSchema.Fail("InvalidState", "limite diário de MarketShards enviadas por troca")
	end
	local other = otherSide(trade, side)
	local seen: { [string]: boolean } = {}
	for _, ref in items do
		local key = ref.Kind .. ":" .. ref.Uid
		if seen[key] then
			return NetworkSchema.Fail("InvalidPayload", "item repetido")
		end
		seen[key] = true
		local item = MarketItems.Find(profile, ref)
		if item == nil then
			invalid(side.Player, "TradeForeignItem")
			return NetworkSchema.Fail("NotFound", "item não encontrado")
		end
		local reason = blockReasonFor(side.Player, other.Player, ref.Kind, item)
		if reason ~= "" then
			invalid(side.Player, "TradeBlockedItem")
			return NetworkSchema.Fail("InvalidState", "item não negociável: " .. reason)
		end
	end
	return nil
end

-- =====================================================================
-- Auditoria
-- =====================================================================

type AuditItem = { Kind: Types.TradeItemKind, DefId: string, Rarity: Types.Rarity, Level: number }

local function auditItems(profile: Types.ProfileData, refs: { Types.ItemRef }): { AuditItem }
	local list: { AuditItem } = {}
	for _, ref in refs do
		local item = MarketItems.Find(profile, ref)
		if item ~= nil then
			local described = MarketItems.Describe(ref.Kind, item)
			local view = MarketItems.View(nil, nil, ref.Kind, item)
			table.insert(list, {
				Kind = ref.Kind,
				DefId = if described ~= nil then described.DefId else "?",
				Rarity = if described ~= nil then described.Rarity else "Common",
				Level = view.Level,
			})
		end
	end
	return list
end

local function writeAudit(userId: number, entry: any)
	local backend = getAudit()
	backend.Update("u" .. userId, function(old: any): any
		local list: { any } = if type(old) == "table" then old else {}
		table.insert(list, entry)
		while #list > T.MaxAuditEntries do
			table.remove(list, 1)
		end
		return list
	end)
end

-- =====================================================================
-- Execução
-- =====================================================================

local KINDS: { Types.TradeItemKind } = { "Hero", "Pet", "Gear", "Crest" }

local function countKind(side: Side, kind: Types.TradeItemKind): number
	local count = 0
	for _, ref in side.Items do
		if ref.Kind == kind then
			count += 1
		end
	end
	return count
end

local function kindExceeds(
	giver: Side,
	receiver: Side,
	receiverProfile: Types.ProfileData,
	kind: Types.TradeItemKind
): boolean
	local incoming = countKind(giver, kind)
	if incoming == 0 then
		return false
	end
	local total = MarketItems.Count(receiverProfile, kind) + incoming - countKind(receiver, kind)
	return total > MarketItems.Capacity(receiver.Player, kind)
end

-- O receptor passaria da capacidade? (chegam os itens do doador; saem os do próprio receptor do mesmo tipo)
local function exceedsCapacity(giver: Side, receiver: Side, receiverProfile: Types.ProfileData): boolean
	for index = 1, #KINDS do
		if kindExceeds(giver, receiver, receiverProfile, KINDS[index]) then
			return true
		end
	end
	return false
end

local function applyTrade(trade: Trade): string?
	local a, b = trade.A, trade.B
	local profileA = presentProfile(a.Player)
	local profileB = presentProfile(b.Player)
	if profileA == nil or profileB == nil then
		return "jogador saiu"
	end
	for _, side in { a, b } do
		local failure = gateFail(side.Player)
		if failure ~= nil then
			return "requisito de troca não atendido"
		end
	end
	local failureA = offerFailure(trade, a, a.Items, a.Shards)
	if failureA ~= nil then
		return "oferta inválida"
	end
	local failureB = offerFailure(trade, b, b.Items, b.Shards)
	if failureB ~= nil then
		return "oferta inválida"
	end
	if not snapshotsMatch(a) or not snapshotsMatch(b) then
		return "um item mudou depois da confirmação"
	end
	-- MaxBalance do receptor (saldo líquido depois da troca).
	if
		profileA.Currencies.MarketShards - a.Shards + b.Shards > SHARDS_MAX
		or profileB.Currencies.MarketShards - b.Shards + a.Shards > SHARDS_MAX
	then
		return "limite de MarketShards do receptor"
	end
	-- Capacidade: itens que chegam menos itens do mesmo tipo que saem.
	if exceedsCapacity(a, b, profileB) or exceedsCapacity(b, a, profileA) then
		return "inventário do receptor cheio"
	end

	-- Tudo validado: aplica sem yield.
	local auditA = auditItems(profileA, a.Items)
	local auditB = auditItems(profileB, b.Items)
	local deltaA = DataService.NewInventoryDelta()
	local deltaB = DataService.NewInventoryDelta()
	local receivedAt = os.time()
	local moved: { { Kind: Types.TradeItemKind, Item: any, From: Types.ProfileData, To: Types.ProfileData } } = {}
	for _, ref in a.Items do
		table.insert(moved, { Kind = ref.Kind, Item = MarketItems.Find(profileA, ref), From = profileA, To = profileB })
	end
	for _, ref in b.Items do
		table.insert(moved, { Kind = ref.Kind, Item = MarketItems.Find(profileB, ref), From = profileB, To = profileA })
	end
	for _, entry in moved do
		local fromDelta = if entry.From == profileA then deltaA else deltaB
		local toDelta = if entry.To == profileA then deltaA else deltaB
		local snapshot = MarketItems.DeepCopy(entry.Item)
		MarketItems.Remove(entry.From, entry.Kind, snapshot.Uid, fromDelta)
		snapshot.Source = "Trade"
		snapshot.ResaleLockUntil = receivedAt + GameConstants.Auction.ResaleCooldownSeconds -- anti-flip
		MarketItems.Insert(entry.To, entry.Kind, snapshot, toDelta)
	end
	profileA.Currencies.MarketShards = profileA.Currencies.MarketShards - a.Shards + b.Shards
	profileB.Currencies.MarketShards = profileB.Currencies.MarketShards - b.Shards + a.Shards
	local now = os.time()
	profileA.Market.LastTradeAt = now
	profileB.Market.LastTradeAt = now
	for _, pair in { { a.UserId, a.Shards }, { b.UserId, b.Shards } } do
		local userId = pair[1]
		local sent = pair[2]
		if sent > 0 then
			local entry = { Day = today(), Sent = sentToday(userId) + sent }
			sentCache[userId] = entry
			task.spawn(function()
				getAudit().Update("d" .. userId, function(): any
					return { Day = entry.Day, Sent = entry.Sent }
				end)
			end)
		end
	end
	DataService.PushInventoryDelta(a.Player, deltaA)
	DataService.PushInventoryDelta(b.Player, deltaB)
	if a.Shards > 0 or b.Shards > 0 then
		DataService.PushSection(a.Player, "Currencies")
		DataService.PushSection(b.Player, "Currencies")
	end

	local warned = disparity(trade)
	task.spawn(function()
		writeAudit(a.UserId, {
			Id = trade.Id,
			At = now,
			With = b.UserId,
			Gave = auditA,
			Received = auditB,
			ShardsGave = a.Shards,
			ShardsGot = b.Shards,
			Disparity = warned,
		})
		writeAudit(b.UserId, {
			Id = trade.Id,
			At = now,
			With = a.UserId,
			Gave = auditB,
			Received = auditA,
			ShardsGave = b.Shards,
			ShardsGot = a.Shards,
			Disparity = warned,
		})
	end)
	return nil
end

local function runTrade(trade: Trade, token: number): Types.Response<boolean>
	if trade.Token ~= token or trade.State ~= "Countdown" then
		return NetworkSchema.Ok(false)
	end
	local reason = applyTrade(trade)
	if reason ~= nil then
		cancelTrade(trade, reason)
		return NetworkSchema.Ok(false)
	end
	trade.State = "Done"
	trade.CountdownEndsAt = 0
	trade.Token += 1
	release(trade)
	broadcast(trade)
	return NetworkSchema.Ok(true)
end

local function execute(trade: Trade, token: number)
	local attempts = 0
	while trade.Token == token and trade.State == "Countdown" do
		if trade.A.Player.Parent ~= Players or trade.B.Player.Parent ~= Players then
			cancelTrade(trade, "jogador saiu")
			return
		end
		local response = PlayerLockService.RunLockedPair(trade.A.Player, trade.B.Player, function()
			return runTrade(trade, token)
		end)
		if response.Ok or response.Error ~= "Busy" then
			if not response.Ok then
				cancelTrade(trade, "erro interno")
			end
			return
		end
		attempts += 1
		if attempts >= LOCK_RETRY_ATTEMPTS then
			cancelTrade(trade, "jogadores ocupados")
			return
		end
		task.wait(LOCK_RETRY_SECONDS)
	end
end

local function startCountdown(trade: Trade)
	trade.State = "Countdown"
	trade.Token += 1
	local token = trade.Token
	trade.CountdownEndsAt = os.time() + T.CountdownSeconds
	task.delay(T.CountdownSeconds, function()
		execute(trade, token)
	end)
end

local function resetToOpen(trade: Trade)
	trade.A.Confirmed = false
	trade.B.Confirmed = false
	if trade.State == "Countdown" then
		trade.State = "Open"
		trade.Token += 1
		trade.CountdownEndsAt = 0
	end
end

-- =====================================================================
-- Handlers
-- =====================================================================

local function findTrade(player: Player, tradeId: string): (Trade?, Side?)
	local trade = tradesById[tradeId]
	if trade == nil then
		return nil, nil
	end
	local side = sideOf(trade, player)
	if side == nil then
		invalid(player, "TradeForeignTrade")
		return nil, nil
	end
	return trade, side
end

local function inBattle(player: Player): boolean
	return CombatEngine.GetBattleId(player) ~= nil
end

local function handleRequestTrade(
	player: Player,
	request: NetworkSchema.RequestTradeRequest
): Types.Response<Types.TradeView>
	local unavailable = "jogador indisponível para troca" -- resposta única: não revela o estado do alvo
	local target = Players:GetPlayerByUserId(request.UserId)
	if target == nil or target == player then
		return NetworkSchema.Fail("NotFound", unavailable)
	end
	local mine = gateFail(player)
	if mine ~= nil then
		return mine
	end
	if tradeByPlayer[player] ~= nil then
		return NetworkSchema.Fail("Busy", "você já está em uma troca")
	end
	if getAudit().Name == "Unavailable" then
		return NetworkSchema.Fail("NotReady", "trocas indisponíveis no momento")
	end
	ensureSent(player.UserId)
	ensureSent(target.UserId)
	if
		target.Parent ~= Players
		or gateFail(target) ~= nil
		or tradeByPlayer[player] ~= nil
		or tradeByPlayer[target] ~= nil
		or inBattle(player)
		or inBattle(target)
	then
		return NetworkSchema.Fail("NotFound", unavailable)
	end
	counter += 1
	local trade: Trade = {
		Id = `T{player.UserId}-{counter}`,
		A = {
			Player = player,
			UserId = player.UserId,
			Name = player.Name,
			Items = {},
			Shards = 0,
			Confirmed = false,
			Snapshots = {},
		},
		B = {
			Player = target,
			UserId = target.UserId,
			Name = target.Name,
			Items = {},
			Shards = 0,
			Confirmed = false,
			Snapshots = {},
		},
		State = "Pending",
		CountdownEndsAt = 0,
		Token = 0,
		CancelReason = "",
	}
	tradesById[trade.Id] = trade
	tradeByPlayer[player] = trade
	tradeByPlayer[target] = trade
	EventSender.Send(
		target,
		"TradeRequestReceived",
		{
			TradeId = trade.Id,
			FromUserId = player.UserId,
			FromName = player.Name,
		} :: Types.TradeRequestNotice
	)
	task.delay(T.RequestExpirySeconds, function()
		if trade.State == "Pending" then
			cancelTrade(trade, "convite expirou")
		end
	end)
	return NetworkSchema.Ok(buildView(trade, trade.A))
end

local function handleRespondTrade(
	player: Player,
	request: NetworkSchema.RespondTradeRequest
): Types.Response<Types.TradeView?>
	local trade, side = findTrade(player, request.TradeId)
	if trade == nil or side == nil then
		return NetworkSchema.Fail("NotFound", "troca inexistente")
	end
	if side ~= trade.B or trade.State ~= "Pending" then
		invalid(player, "TradeRespondInvalid")
		return NetworkSchema.Fail("InvalidState", "convite inválido")
	end
	if not request.Accept then
		cancelTrade(trade, "convite recusado")
		return NetworkSchema.Ok(nil)
	end
	local gate = gateFail(player)
	if gate ~= nil then
		cancelTrade(trade, "requisito de troca não atendido")
		return gate
	end
	if inBattle(player) or inBattle(trade.A.Player) then
		cancelTrade(trade, "jogador em batalha")
		return NetworkSchema.Fail("InvalidState", "jogador em batalha")
	end
	trade.State = "Open"
	broadcast(trade)
	return NetworkSchema.Ok(buildView(trade, side))
end

local function sameOffer(side: Side, items: { Types.ItemRef }, shards: number): boolean
	if side.Shards ~= shards or #side.Items ~= #items then
		return false
	end
	local set: { [string]: boolean } = {}
	for _, ref in side.Items do
		set[ref.Kind .. ":" .. ref.Uid] = true
	end
	for _, ref in items do
		if not set[ref.Kind .. ":" .. ref.Uid] then
			return false
		end
	end
	return true
end

local function handleSetOffer(
	player: Player,
	request: NetworkSchema.SetTradeOfferRequest
): Types.Response<Types.TradeView>
	local trade, side = findTrade(player, request.TradeId)
	if trade == nil or side == nil then
		return NetworkSchema.Fail("NotFound", "troca inexistente")
	end
	if trade.State ~= "Open" and trade.State ~= "Countdown" then
		invalid(player, "TradeOfferInvalidState")
		return NetworkSchema.Fail("InvalidState", "a troca não está aberta")
	end
	local failure = offerFailure(trade, side, request.Items, request.MarketShards)
	if failure ~= nil then
		return failure
	end
	if not sameOffer(side, request.Items, request.MarketShards) then
		side.Items = request.Items
		side.Shards = request.MarketShards
		snapshotSide(side)
		resetToOpen(trade)
		broadcast(trade)
	end
	return NetworkSchema.Ok(buildView(trade, side))
end

local function handleConfirm(
	player: Player,
	request: NetworkSchema.ConfirmTradeRequest
): Types.Response<Types.TradeView>
	local trade, side = findTrade(player, request.TradeId)
	if trade == nil or side == nil then
		invalid(player, "TradeConfirmNoState")
		return NetworkSchema.Fail("NotFound", "troca inexistente")
	end
	if trade.State ~= "Open" and trade.State ~= "Countdown" then
		invalid(player, "TradeConfirmNoState")
		return NetworkSchema.Fail("InvalidState", "a troca não está aberta")
	end
	if request.Confirmed then
		if #trade.A.Items + #trade.B.Items == 0 and trade.A.Shards + trade.B.Shards == 0 then
			return NetworkSchema.Fail("InvalidState", "troca vazia")
		end
		local failure = offerFailure(trade, side, side.Items, side.Shards)
		if failure ~= nil then
			return failure
		end
		-- Item mudou desde que foi ofertado (nível, rolls, awakening...): revisem e confirmem de novo.
		local changed = false
		for _, each in { trade.A, trade.B } do
			if not snapshotsMatch(each) then
				snapshotSide(each)
				changed = true
			end
		end
		if changed then
			resetToOpen(trade)
			broadcast(trade)
			return NetworkSchema.Fail("InvalidState", "um item da troca mudou; revise e confirme de novo")
		end
		side.Confirmed = true
		if trade.A.Confirmed and trade.B.Confirmed and trade.State == "Open" then
			startCountdown(trade)
		end
	else
		side.Confirmed = false
		if trade.State == "Countdown" then
			resetToOpen(trade)
		end
	end
	broadcast(trade)
	return NetworkSchema.Ok(buildView(trade, side))
end

local function handleCancel(player: Player, request: NetworkSchema.TradeIdRequest): Types.Response<{}>
	local trade, side = findTrade(player, request.TradeId)
	if trade == nil or side == nil then
		return NetworkSchema.Fail("NotFound", "troca inexistente")
	end
	cancelTrade(trade, "cancelada pelo jogador")
	return NetworkSchema.Ok({})
end

-- =====================================================================
-- API / ciclo de vida
-- =====================================================================

function TradeService.Init() end

function TradeService.Start()
	if started then
		return
	end
	started = true
	NetworkService.HandleRequest(NetworkSchema.Requests.RequestTrade, { UsePlayerLock = false }, handleRequestTrade)
	NetworkService.HandleRequest(NetworkSchema.Requests.RespondTrade, { UsePlayerLock = false }, handleRespondTrade)
	NetworkService.HandleRequest(NetworkSchema.Requests.SetTradeOffer, { UsePlayerLock = false }, handleSetOffer)
	NetworkService.HandleRequest(NetworkSchema.Requests.ConfirmTrade, { UsePlayerLock = false }, handleConfirm)
	NetworkService.HandleRequest(NetworkSchema.Requests.CancelTrade, { UsePlayerLock = false }, handleCancel)
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		local trade = tradeByPlayer[player]
		if trade ~= nil then
			cancelTrade(trade, "jogador saiu")
		end
	end)
	task.spawn(getAudit)
end

-- Troca o armazenamento da auditoria (nil = resolve de novo). Teste/operação.
function TradeService.SetAuditBackend(backend: MarketStore.Durable?)
	auditBackend = backend
end

function TradeService.GetAuditBackendName(): string
	return getAudit().Name
end

-- Últimas entradas de auditoria do jogador (UserId); vazio se o store falhar.
function TradeService.GetAudit(userId: number): { any }
	local ok, value = getAudit().Get("u" .. userId)
	if ok and type(value) == "table" then
		return value :: { any }
	end
	return {}
end

function TradeService.GetTradeOf(player: Player): Types.TradeView?
	local trade = tradeByPlayer[player]
	if trade == nil then
		return nil
	end
	local side = sideOf(trade, player)
	if side == nil then
		return nil
	end
	return buildView(trade, side)
end

local service: ServiceTypes.Service = TradeService
assert(service ~= nil, "TradeService não cumpre Service")

return TradeService
