--!strict
--[[
	AuctionHouseService.luau — Auction House cross-server anti-inflação (Agente 2, Wave 4B). Moeda: MarketShards.

	Arquitetura
	- ESCROW DURÁVEL (DataStore "AuctionEscrow_v1"): chave "L:<id>" = registro completo do anúncio (com a instância do
	  item, estado e flags de liquidação), "S:<UserId>" = ids dos anúncios abertos do vendedor, "H:<Kind>:<DefId>" =
	  últimas MedianWindowSales vendas (mediana -> faixa de preço). É a FONTE DE VERDADE; toda transição de estado é uma
	  UpdateAsync compare-and-set (Active -> Reserved -> Sold | Active -> Cancelled | Active -> Expired).
	- ÍNDICE (MemoryStoreService): SortedMap por preço, por data e por vencimento (fila de trabalho do varredor) + HashMap
	  por id. É só uma dica de busca; entradas velhas são corrigidas pelo registro durável.
	- Em produção sem backend os handlers respondem NotReady (nunca aceitam). Fallback em memória só no Studio.

	Dinheiro (tudo em MarketShards; nada vai a BoundGems/Gold/PremiumGems)
	- Listar: taxa de listagem 2% (mínimo 1) NÃO reembolsável, queimada. Item sai do inventário para o escrow.
	- Vender: comprador paga o preço; vendedor recebe preço - 10% (imposto queimado) por correio (online/offline).
	- Item comprado chega por correio com ResaleLockUntil = hora da compra + 24 h.

	Concorrência / recuperação
	- Compra: reserva atômica (só um comprador vence), TrySpend, marca Sold. Falha depois da reserva devolve a reserva
	  e estorna. Liquidação (correio ao comprador/vendedor, histórico) é idempotente por flags + deliveryId, e retomada
	  pelo varredor (fila "Due") se o servidor cair no meio. Cancelar x comprar: só um vence (CAS).
	- Expiração e devolução SEMPRE por correio (nunca direto no inventário, que pode estar cheio).

	Anti-RMT: Trust Gate, throttling por RiskScore, faixa 0.5x..2.5x da mediana, slots por nível, cooldown de revenda,
	RecordInvalidState em tentativas inválidas.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi
local ComplianceService = require("../Core/ComplianceService") :: ServiceTypes.ComplianceServiceApi
local PlayerLockService = require("../Core/PlayerLockService") :: ServiceTypes.PlayerLockServiceApi
local MarketItems = require("./MarketItems")
local MarketStore = require("./MarketStore")

local A = GameConstants.Auction
local MIN_HISTORY = GameConstants.Auction.MinHistory
local TRIM_FRACTION = GameConstants.Auction.TrimFraction
local PENDING_TIMEOUT_SECONDS = GameConstants.Auction.PendingTimeoutSeconds
local MAX_BACKOFF_SECONDS = GameConstants.Auction.MaxBackoffSeconds
local HISTORY_CACHE_SECONDS = 30
local RESERVE_TIMEOUT_SECONDS = GameConstants.Auction.ReserveTimeoutSeconds
local SWEEP_SECONDS = 60
local SWEEP_BATCH = 20
local RETRY_SECONDS = 120
local INDEX_TTL_EXTRA = 86400
local SEARCH_FETCH = 200
local SEARCH_MAX_FETCHES = 5
local TAX_PERMILLE = math.floor(A.SaleTax * 1000 + 0.5)
local FEE_PERMILLE = math.floor(A.ListingFee * 1000 + 0.5)

type Status = "Pending" | "Active" | "Reserved" | "Sold" | "Cancelled" | "Expired" | "Closed"

type Listing = {
	Id: string,
	Seller: number,
	SellerName: string,
	Kind: Types.TradeItemKind,
	DefId: string,
	Name: string,
	Rarity: Types.Rarity,
	Item: any?,
	Price: number,
	Fee: number,
	CreatedAt: number,
	ExpiresAt: number,
	Status: Status,
	Buyer: number,
	BuyTxId: string,
	ReservedAt: number,
	PaidAt: number,
	Tax: number,
	Net: number,
	BuyerDelivered: boolean,
	SellerPaid: boolean,
	HistoryDone: boolean,
	Returned: boolean,
}

type IndexEntry = {
	Id: string,
	Seller: number,
	SellerName: string,
	Kind: Types.TradeItemKind,
	DefId: string,
	Name: string,
	Rarity: Types.Rarity,
	Level: number,
	Awakened: boolean,
	IsShiny: boolean,
	IsPaid: boolean,
	Price: number,
	CreatedAt: number,
	ExpiresAt: number,
}

export type Mailer = (userId: number, draft: ServiceTypes.MailDraft, deliveryId: string) -> (boolean, string?)

local durable: MarketStore.Durable? = nil
local index: MarketStore.Index? = nil
local mailer: Mailer? = nil
local historyCache: { [string]: { At: number, Prices: { number } } } = {}
local started = false
local running = false

local AuctionHouseService = {}

-- =====================================================================
-- Backends
-- =====================================================================

local function getDurable(): MarketStore.Durable
	if durable ~= nil then
		return durable
	end
	local resolved = MarketStore.ResolveDurable(GameConstants.Persistence.AuctionEscrowStoreName, "AuctionHouse")
	if durable ~= nil then
		return durable :: any
	end
	durable = resolved
	return resolved
end

local function getIndex(): MarketStore.Index
	if index ~= nil then
		return index
	end
	local resolved = MarketStore.ResolveIndex("AuctionHouse_v1", "AuctionHouse")
	if index ~= nil then
		return index :: any
	end
	index = resolved
	return resolved
end

local function isReady(): boolean
	return getDurable().Name ~= "Unavailable" and getIndex().Name ~= "Unavailable"
end

local function deliver(userId: number, draft: ServiceTypes.MailDraft, deliveryId: string): (boolean, string?)
	if mailer ~= nil then
		return mailer(userId, draft, deliveryId)
	end
	return EconomyService.DeliverMailWithId(userId, draft, deliveryId)
end

-- Compare-and-set no registro: `mutate` altera e devolve true para aplicar. (alcançou o store, aplicou, registro)
local function cas(key: string, mutate: (rec: Listing) -> boolean): (boolean, boolean, Listing?)
	local applied = false
	local result: Listing? = nil
	local reached = getDurable().Update(key, function(old: any): any
		applied = false
		result = nil
		if type(old) ~= "table" then
			return nil
		end
		local rec = old :: Listing
		if mutate(rec) then
			applied = true
			result = rec
			return rec
		end
		return nil
	end)
	return reached, reached and applied, result
end

local function readListing(id: string): (boolean, Listing?)
	local reached, value = getDurable().Get("L:" .. id)
	if not reached then
		return false, nil
	end
	if type(value) ~= "table" then
		return true, nil
	end
	return true, value :: Listing
end

-- =====================================================================
-- Preço, faixa e histórico
-- =====================================================================

local function listingFee(price: number): number
	return math.max(1, math.ceil(price * FEE_PERMILLE / 1000))
end

local function saleTax(price: number): number
	if price < 10 then
		return math.max(1, math.ceil(price * TAX_PERMILLE / 1000)) -- preços baixos: sempre queima pelo menos 1
	end
	return math.floor(price * TAX_PERMILLE / 1000)
end

local function historyKey(kind: string, defId: string): string
	return `H:{kind}:{defId}`
end

local function readHistory(kind: string, defId: string): { number }
	local key = historyKey(kind, defId)
	local cached = historyCache[key]
	if cached ~= nil and os.clock() - cached.At < HISTORY_CACHE_SECONDS then
		return cached.Prices
	end
	local reached, value = getDurable().Get(key)
	local prices: { number } = {}
	if reached and type(value) == "table" then
		local seenPairs: { [string]: boolean } = {}
		for _, entry in value :: { any } do
			if type(entry) == "table" and type(entry.P) == "number" then
				-- Vendas repetidas do mesmo par comprador/vendedor na janela contam uma vez (wash-trading).
				local pairKey = tostring(entry.S) .. ">" .. tostring(entry.B)
				if entry.S == nil or not seenPairs[pairKey] then
					seenPairs[pairKey] = true
					table.insert(prices, entry.P)
				end
			end
		end
	end
	historyCache[key] = { At = os.clock(), Prices = prices }
	return prices
end

local function medianOf(prices: { number }): number
	if #prices < MIN_HISTORY then
		return 0
	end
	local all = table.clone(prices)
	table.sort(all)
	local trim = math.floor(#all * TRIM_FRACTION)
	local sorted: { number } = {}
	for position = trim + 1, #all - trim do
		table.insert(sorted, all[position])
	end
	local mid = #sorted // 2
	if #sorted % 2 == 1 then
		return sorted[mid + 1]
	end
	return math.floor((sorted[mid] + sorted[mid + 1]) / 2)
end

local function bandOf(kind: string, defId: string, rarity: Types.Rarity): Types.PriceBand
	local median = medianOf(readHistory(kind, defId))
	local reference = if median > 0 then median else (A.BasePriceByRarity[rarity] or A.MinPrice)
	return {
		Floor = math.max(A.MinPrice, math.floor(reference * A.PriceFloorMultiplier)),
		Ceiling = math.min(A.MaxPrice, math.ceil(reference * A.PriceCeilingMultiplier)),
		Median = median,
	}
end

local function recordSale(listing: Listing)
	local key = historyKey(listing.Kind, listing.DefId)
	local ok = getDurable().Update(key, function(old: any): any
		local list: { any } = if type(old) == "table" then old else {}
		for _, entry in list do
			if type(entry) == "table" and entry.Id == listing.Id then
				return nil
			end
		end
		table.insert(list, { Id = listing.Id, P = listing.Price, S = listing.Seller, B = listing.Buyer })
		while #list > A.MedianWindowSales do
			table.remove(list, 1)
		end
		return list
	end)
	historyCache[key] = nil
	if not ok then
		error("history")
	end
end

-- =====================================================================
-- Vistas
-- =====================================================================

local function indexEntryOf(listing: Listing): IndexEntry
	local item = listing.Item
	local level = 0
	if item ~= nil then
		level = MarketItems.View(nil, nil, listing.Kind, item).Level
	end
	return {
		Id = listing.Id,
		Seller = listing.Seller,
		SellerName = listing.SellerName,
		Kind = listing.Kind,
		DefId = listing.DefId,
		Name = listing.Name,
		Rarity = listing.Rarity,
		Level = level,
		Awakened = listing.Kind == "Hero" and item ~= nil and (item :: any).Awakened == true,
		IsShiny = listing.Kind == "Pet" and item ~= nil and (item :: any).IsShiny == true,
		IsPaid = item ~= nil and (item :: any).IsPaidOrigin == true,
		Price = listing.Price,
		CreatedAt = listing.CreatedAt,
		ExpiresAt = listing.ExpiresAt,
	}
end

local function viewOfEntry(entry: IndexEntry, viewerUserId: number): Types.AuctionListingView
	return {
		ListingId = entry.Id,
		SellerUserId = entry.Seller,
		SellerName = entry.SellerName,
		Item = {
			Kind = entry.Kind,
			Uid = entry.Id, -- uid real do vendedor nunca vai a terceiros: o anúncio é a referência
			DefId = entry.DefId,
			Name = entry.Name,
			Rarity = entry.Rarity,
			Level = entry.Level,
			Awakened = entry.Awakened,
			IsShiny = entry.IsShiny,
			IsSoulbound = false,
			IsPaidOrigin = entry.IsPaid,
			ResaleLockUntil = 0,
			Tradable = true,
			BlockedReason = "",
		},
		Price = entry.Price,
		ExpiresAt = entry.ExpiresAt,
		IsMine = entry.Seller == viewerUserId,
		Band = bandOf(entry.Kind, entry.DefId, entry.Rarity),
	}
end

local function slotsMax(profile: Types.ProfileData): number
	return math.min(A.MaxSlots, A.MinSlots + profile.Account.Level // A.LevelsPerExtraSlot)
end

local function unlockText(): string
	local trust = GameConstants.Trust
	return `Requer Nv.{trust.MinAccountLevel}, Capítulo {trust.MinChapterCleared}, {trust.MinActivePlaySeconds // 3600}h de jogo e {trust.MinAccountAgeDays} dias de conta (ou Nv.{trust.AltMinAccountLevel}, Capítulo {trust.AltMinChapterCleared}, {trust.AltMinActivePlaySeconds // 3600}h de jogo).`
end

-- =====================================================================
-- Índice
-- =====================================================================

local function indexPut(listing: Listing): boolean
	local idx = getIndex()
	local entry = indexEntryOf(listing)
	local ttl = math.max(60, listing.ExpiresAt - os.time()) + INDEX_TTL_EXTRA
	local ok1 = idx.Put("Price", listing.Id, entry, listing.Price, ttl)
	local ok2 = idx.Put("Time", listing.Id, entry, listing.CreatedAt, ttl)
	local ok3 = idx.Put("Due", listing.Id, listing.Id, listing.ExpiresAt, ttl)
	local ok4 = idx.PutHash(listing.Id, entry, ttl)
	return ok1 and ok2 and ok3 and ok4
end

local function indexRemoveSearch(id: string)
	local idx = getIndex()
	idx.Remove("Price", id)
	idx.Remove("Time", id)
	idx.RemoveHash(id)
end

local function indexRemoveAll(id: string)
	indexRemoveSearch(id)
	getIndex().Remove("Due", id)
end

local function requeue(id: string, dueAt: number)
	getIndex().Put("Due", id, id, dueAt, 3 * 86400)
end

-- =====================================================================
-- Vendedor: índice "S:" e perfil
-- =====================================================================

local function readSellerIds(userId: number): (boolean, { string })
	local reached, value = getDurable().Get("S:" .. userId)
	if not reached then
		return false, {}
	end
	local ids: { string } = {}
	if type(value) == "table" then
		for _, id in value :: { any } do
			if type(id) == "string" then
				table.insert(ids, id)
			end
		end
	end
	return true, ids
end

local function sellerIdsAdd(userId: number, id: string): boolean
	return getDurable().Update("S:" .. userId, function(old: any): any
		local list: { any } = if type(old) == "table" then old else {}
		if table.find(list, id) == nil then
			table.insert(list, id)
		end
		return list
	end)
end

local function sellerIdsRemove(userId: number, id: string): boolean
	return getDurable().Update("S:" .. userId, function(old: any): any
		if type(old) ~= "table" then
			return nil
		end
		local list = old :: { any }
		local at = table.find(list, id)
		if at == nil then
			return nil
		end
		table.remove(list, at)
		return list
	end)
end

local function profileListIds(userId: number, id: string, add: boolean)
	local player = Players:GetPlayerByUserId(userId)
	if player == nil then
		return
	end
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return
	end
	local list = profile.Market.ActiveListingIds
	local at = table.find(list, id)
	if add and at == nil then
		table.insert(list, id)
	elseif not add and at ~= nil then
		table.remove(list, at)
	end
end

-- Fecha o anúncio: tira do índice, do vendedor e libera o item do registro (tombstone para idempotência).
local function closeListing(listing: Listing)
	cas("L:" .. listing.Id, function(rec: Listing): boolean
		if rec.Status == "Closed" then
			return false
		end
		rec.Status = "Closed"
		rec.Item = nil
		return true
	end)
	indexRemoveAll(listing.Id)
	sellerIdsRemove(listing.Seller, listing.Id)
	profileListIds(listing.Seller, listing.Id, false)
end

-- =====================================================================
-- Liquidação (idempotente e retomável)
-- =====================================================================

local function itemForBuyer(listing: Listing): any
	local item = MarketItems.DeepCopy(listing.Item)
	item.ResaleLockUntil = listing.PaidAt + A.ResaleCooldownSeconds
	item.Source = "Auction"
	item.Locked = false
	item.EquippedTo = nil
	return item
end

local function markFlag(id: string, flag: string): boolean
	local _, applied = cas("L:" .. id, function(rec: Listing): boolean
		local record = rec :: any
		if record[flag] == true then
			return false
		end
		record[flag] = true
		return true
	end)
	return applied
end

-- Retorna true quando tudo foi liquidado e o anúncio foi fechado.
local function settleSale(listing: Listing): boolean
	if listing.Item == nil then
		closeListing(listing)
		return true
	end
	local complete = true
	if not listing.BuyerDelivered then
		local ok = deliver(listing.Buyer, {
			Subject = "Compra no Mercado",
			Body = `Você comprou {listing.Name} por {listing.Price} MarketShards.`,
			Reward = {},
			Attachments = MarketItems.Attachment(listing.Kind, itemForBuyer(listing)),
		}, "ah-b-" .. listing.Id)
		if ok then
			markFlag(listing.Id, "BuyerDelivered")
			listing.BuyerDelivered = true
		else
			complete = false
		end
	end
	if not listing.SellerPaid then
		local ok = true
		if listing.Net > 0 then
			ok = deliver(listing.Seller, {
				Subject = "Venda no Mercado",
				Body = `{listing.Name} foi vendido por {listing.Price} MarketShards (imposto de {listing.Tax} queimado).`,
				Reward = { MarketShards = listing.Net },
			}, "ah-s-" .. listing.Id)
		end
		if ok then
			if markFlag(listing.Id, "SellerPaid") then
				local seller = Players:GetPlayerByUserId(listing.Seller)
				local profile = if seller ~= nil then DataService.GetProfile(seller) else nil
				if profile ~= nil then
					profile.Market.TotalSales += 1
					profile.Market.LastTradeAt = os.time()
				end
			end
			listing.SellerPaid = true
		else
			complete = false
		end
	end
	if not listing.HistoryDone then
		local ok = pcall(recordSale, listing)
		if ok then
			markFlag(listing.Id, "HistoryDone")
			listing.HistoryDone = true
		else
			complete = false
		end
	end
	if complete then
		closeListing(listing)
	else
		requeue(listing.Id, os.time() + RETRY_SECONDS)
	end
	return complete
end

-- Devolve o item ao vendedor por correio (cancelamento/expiração). true = devolvido e fechado.
local function returnItem(listing: Listing): boolean
	if listing.Item == nil then
		closeListing(listing)
		return true
	end
	local item = MarketItems.DeepCopy(listing.Item)
	item.EquippedTo = nil
	local ok = deliver(listing.Seller, {
		Subject = "Anúncio devolvido",
		Body = `O anúncio de {listing.Name} terminou e o item voltou para você.`,
		Reward = {},
		Attachments = MarketItems.Attachment(listing.Kind, item),
	}, "ah-r-" .. listing.Id)
	if not ok then
		requeue(listing.Id, os.time() + RETRY_SECONDS)
		return false
	end
	markFlag(listing.Id, "Returned")
	closeListing(listing)
	return true
end

-- Anúncio "Pending" velho (o servidor caiu entre gravar o escrow e ativar). Decide pelo perfil ATUAL do vendedor:
-- item ainda lá = nada saiu, descarta; item ausente = saiu e nunca foi ativado, devolve por correio.
local function resolvePending(listing: Listing, now: number): string
	if now - listing.CreatedAt < PENDING_TIMEOUT_SECONDS then
		requeue(listing.Id, listing.CreatedAt + PENDING_TIMEOUT_SECONDS + 5)
		return "Pending"
	end
	local player = Players:GetPlayerByUserId(listing.Seller)
	local profile = if player ~= nil then DataService.GetProfile(player) else nil
	if profile == nil or listing.Item == nil then
		requeue(listing.Id, now + RETRY_SECONDS)
		return "PendingWaiting"
	end
	local stillThere = MarketItems.Find(profile, { Kind = listing.Kind, Uid = (listing.Item :: any).Uid }) ~= nil
	local _, applied, updated = cas("L:" .. listing.Id, function(rec: Listing): boolean
		if rec.Status ~= "Pending" then
			return false
		end
		rec.Status = if stillThere then "Closed" else "Cancelled"
		if stillThere then
			rec.Item = nil
		end
		return true
	end)
	if applied and updated ~= nil then
		if stillThere then
			indexRemoveAll(listing.Id)
			sellerIdsRemove(listing.Seller, listing.Id)
		else
			returnItem(updated)
		end
	end
	return "PendingResolved"
end

-- Avança UM anúncio pelo seu estado (varredor, leitura, login do vendedor).
local function processInner(id: string): string
	local reached, listing = readListing(id)
	if not reached then
		requeue(id, os.time() + RETRY_SECONDS)
		return "Unreachable"
	end
	if listing == nil then
		indexRemoveAll(id)
		return "Missing"
	end
	local now = os.time()
	if listing.Status == "Closed" then
		indexRemoveAll(id)
		return "Closed"
	elseif listing.Status == "Pending" then
		return resolvePending(listing, now)
	elseif listing.Status == "Sold" then
		settleSale(listing)
		return "Settled"
	elseif listing.Status == "Cancelled" or listing.Status == "Expired" then
		returnItem(listing)
		return "Returned"
	elseif listing.Status == "Reserved" then
		if listing.PaidAt == 0 and now - listing.ReservedAt >= RESERVE_TIMEOUT_SECONDS then
			local _, released, restored = cas("L:" .. id, function(rec: Listing): boolean
				if rec.Status ~= "Reserved" or rec.PaidAt ~= 0 or now - rec.ReservedAt < RESERVE_TIMEOUT_SECONDS then
					return false
				end
				rec.Status = "Active"
				rec.Buyer = 0
				rec.BuyTxId = ""
				rec.ReservedAt = 0
				return true
			end)
			if released and restored ~= nil then
				indexPut(restored)
				requeue(id, restored.ExpiresAt)
			end
			return "Released"
		end
		requeue(id, now + 30)
		return "Reserved"
	end
	-- Active
	if listing.ExpiresAt <= now then
		local _, applied, updated = cas("L:" .. id, function(rec: Listing): boolean
			if rec.Status ~= "Active" or rec.ExpiresAt > now then
				return false
			end
			rec.Status = "Expired"
			return true
		end)
		if applied and updated ~= nil then
			indexRemoveSearch(id)
			returnItem(updated)
			return "Expired"
		end
		return "Raced"
	end
	requeue(id, listing.ExpiresAt)
	return "Active"
end

local inFlight: { [string]: boolean } = {}
local failures: { [string]: number } = {}

-- Protegido: um por id por vez (neste servidor), erro vira backoff exponencial com contador por anúncio.
-- Multi-servidor: cada passo é CAS no registro e as entregas têm deliveryId determinístico (sem duplicar).
local function process(id: string): string
	if inFlight[id] then
		return "InFlight"
	end
	inFlight[id] = true
	local ok, result = pcall(processInner, id)
	inFlight[id] = nil
	if not ok then
		local count = (failures[id] or 0) + 1
		failures[id] = count
		warn(`[AuctionHouse] falha {count}x ao processar {id}: {tostring(result)}`)
		pcall(requeue, id, os.time() + math.min(MAX_BACKOFF_SECONDS, RETRY_SECONDS * 2 ^ (count - 1)))
		return "Error"
	end
	failures[id] = nil
	return result :: string
end

-- Varredura: processa os vencimentos/pendências da fila "Due". Retorna quantos foram processados.
function AuctionHouseService.Sweep(): number
	if not isReady() then
		return 0
	end
	local okRange, reached, items = pcall(function()
		return getIndex().Range("Due", false, SWEEP_BATCH, nil)
	end)
	if not okRange or not reached then
		return 0
	end
	local now = os.time()
	local count = 0
	for _, item in items do
		if item.SortKey <= now then
			process(item.Id)
			count += 1
		end
	end
	return count
end

-- Processa todos os anúncios do vendedor (login/overview): expira, devolve e limpa a lista do perfil.
local reconciling: { [number]: boolean } = {}

local function reconcileSeller(userId: number)
	if reconciling[userId] then
		return
	end
	reconciling[userId] = true
	local reached, ids = readSellerIds(userId)
	if not reached then
		reconciling[userId] = nil
		return
	end
	for _, id in ids do
		process(id)
	end
	local player = Players:GetPlayerByUserId(userId)
	local profile = if player ~= nil then DataService.GetProfile(player) else nil
	if profile ~= nil then
		local _, fresh = readSellerIds(userId)
		-- Preserva os marcadores de compra em andamento ("buy:<id>:<preço>").
		for _, entry in profile.Market.ActiveListingIds do
			if string.sub(entry, 1, 4) == "buy:" then
				table.insert(fresh, entry)
			end
		end
		profile.Market.ActiveListingIds = fresh
	end
	reconciling[userId] = nil
end

-- =====================================================================
-- Handlers
-- =====================================================================

local function gateFailure(player: Player): Types.Failure?
	if DataService.GetProfile(player) == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if not AntiAbuseService.IsTradeUnlocked(player) then
		return NetworkSchema.Fail("RequirementNotMet", "Mercado bloqueado: " .. unlockText())
	end
	return nil
end

local function notReady(): Types.Failure
	return NetworkSchema.Fail("NotReady", "Mercado indisponível no momento")
end

local function activeSellerListings(userId: number): (boolean, { Listing })
	local reached, ids = readSellerIds(userId)
	if not reached then
		return false, {}
	end
	local list: { Listing } = {}
	for _, id in ids do
		local ok, listing = readListing(id)
		if
			ok
			and listing ~= nil
			and (listing.Status == "Active" or listing.Status == "Reserved" or listing.Status == "Pending")
		then
			table.insert(list, listing)
		end
	end
	return true, list
end

local function handleOverview(player: Player, _request: {}): Types.Response<Types.AuctionOverview>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local unlocked = AntiAbuseService.IsTradeUnlocked(player)
	local overview: Types.AuctionOverview = {
		Unlocked = unlocked,
		UnlockText = unlockText(),
		MyListings = {},
		SlotsUsed = 0,
		SlotsMax = slotsMax(profile),
		SaleTax = A.SaleTax,
		ListingFee = A.ListingFee,
		DurationSeconds = A.ListingDurationSeconds,
	}
	if not unlocked then
		return NetworkSchema.Ok(overview)
	end
	if not isReady() then
		return notReady()
	end
	reconcileSeller(player.UserId)
	local reached, listings = activeSellerListings(player.UserId)
	if not reached then
		return notReady()
	end
	for _, listing in listings do
		table.insert(overview.MyListings, viewOfEntry(indexEntryOf(listing), player.UserId))
	end
	overview.SlotsUsed = #listings
	return NetworkSchema.Ok(overview)
end

local function matches(
	entry: IndexEntry,
	request: NetworkSchema.SearchAuctionRequest,
	now: number,
	paidOk: boolean
): boolean
	if entry.ExpiresAt <= now then
		return false
	end
	if request.Kind ~= "" and entry.Kind ~= request.Kind then
		return false
	end
	if request.Rarity ~= "" and entry.Rarity ~= request.Rarity then
		return false
	end
	if entry.IsPaid and not paidOk then
		return false
	end
	return true
end

local function handleSearch(
	player: Player,
	request: NetworkSchema.SearchAuctionRequest
): Types.Response<Types.AuctionPage>
	local gate = gateFailure(player)
	if gate ~= nil then
		return gate
	end
	if not isReady() then
		return notReady()
	end
	local map: "Price" | "Time" = if request.Sort == "Newest" then "Time" else "Price"
	local descending = request.Sort ~= "PriceAsc"
	local now = os.time()
	local paidOk = ComplianceService.CanTradePaidItems(player)
	local wanted = request.Page * A.PageSize + 1
	local found: { IndexEntry } = {}
	local cursor: MarketStore.RangeItem? = nil
	local expiredSeen: { string } = {}
	for _ = 1, SEARCH_MAX_FETCHES do
		local reached, rows = getIndex().Range(map, descending, SEARCH_FETCH, cursor)
		if not reached then
			return notReady()
		end
		for _, row in rows do
			local entry = row.Value :: IndexEntry
			if type(entry) == "table" then
				if entry.ExpiresAt <= now then
					table.insert(expiredSeen, entry.Id)
				elseif matches(entry, request, now, paidOk) then
					table.insert(found, entry)
				end
			end
		end
		if #rows < SEARCH_FETCH or #found >= wanted then
			break
		end
		cursor = rows[#rows]
	end
	if #expiredSeen > 0 then
		task.spawn(function()
			for _, id in expiredSeen do
				process(id)
			end
		end)
	end
	local page: Types.AuctionPage = { Listings = {}, Page = request.Page, HasMore = #found > request.Page * A.PageSize }
	local first = (request.Page - 1) * A.PageSize + 1
	for position = first, math.min(#found, first + A.PageSize - 1) do
		table.insert(page.Listings, viewOfEntry(found[position], player.UserId))
	end
	return NetworkSchema.Ok(page)
end

-- Motivo de recusa de uma listagem (ou nil). Também devolve o item e a faixa.
local function listingProblem(
	player: Player,
	profile: Types.ProfileData,
	ref: Types.ItemRef,
	price: number
): (string?, any?, Types.PriceBand?)
	local item = MarketItems.Find(profile, ref)
	if item == nil then
		AntiAbuseService.RecordInvalidState(player, "AuctionForeignItem")
		return "item não encontrado", nil, nil
	end
	local reason = MarketItems.BlockReason(player, profile, ref.Kind, item)
	if reason ~= "" then
		AntiAbuseService.RecordInvalidState(player, "AuctionBlockedItem")
		return "item não negociável: " .. reason, item, nil
	end
	local described = MarketItems.Describe(ref.Kind, item)
	if described == nil then
		return "item desconhecido", item, nil
	end
	local band = bandOf(ref.Kind, described.DefId, described.Rarity)
	if price < band.Floor or price > band.Ceiling then
		AntiAbuseService.RecordInvalidState(player, "AuctionPriceOutOfBand")
		return `preço fora da faixa ({band.Floor} a {band.Ceiling})`, item, band
	end
	return nil, item, band
end

local function handlePreview(
	player: Player,
	request: NetworkSchema.PreviewAuctionListingRequest
): Types.Response<Types.AuctionPreview>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local price = request.Price
	local preview: Types.AuctionPreview = {
		Allowed = false,
		Reason = "",
		Band = { Floor = A.MinPrice, Ceiling = A.MaxPrice, Median = 0 },
		ListingFeeAmount = listingFee(price),
		SaleTaxAmount = saleTax(price),
		NetProceeds = price - saleTax(price),
	}
	local item = MarketItems.Find(profile, request.Item)
	if item ~= nil then
		local described = MarketItems.Describe(request.Item.Kind, item)
		if described ~= nil then
			preview.Band = bandOf(request.Item.Kind, described.DefId, described.Rarity)
		end
	end
	local gate = gateFailure(player)
	if gate ~= nil then
		preview.Reason = gate.Message
	elseif not isReady() then
		preview.Reason = "Mercado indisponível no momento"
	elseif item == nil then
		preview.Reason = "item não encontrado"
	else
		local reason = MarketItems.BlockReason(player, profile, request.Item.Kind, item)
		if reason ~= "" then
			preview.Reason = "item não negociável: " .. reason
		elseif price < preview.Band.Floor or price > preview.Band.Ceiling then
			preview.Reason = `preço fora da faixa ({preview.Band.Floor} a {preview.Band.Ceiling})`
		elseif profile.Currencies.MarketShards < preview.ListingFeeAmount then
			preview.Reason = "MarketShards insuficientes para a taxa de listagem"
		else
			local reached, listings = activeSellerListings(player.UserId)
			if not reached then
				preview.Reason = "Mercado indisponível no momento"
			elseif #listings >= slotsMax(profile) then
				preview.Reason = "sem slots de anúncio livres"
			else
				preview.Allowed = true
			end
		end
	end
	return NetworkSchema.Ok(preview)
end

local function listingIdFor(userId: number, txId: string): string
	return `A{userId}-{string.sub(string.gsub(txId, "-", ""), 1, 24)}`
end

-- Visão do item comprado a partir do registro (também serve ao replay de um TxId já concluído).
local function boughtView(record: Listing): Types.TradeItemView
	local view: Types.TradeItemView
	if record.Item ~= nil then
		view = MarketItems.View(nil, nil, record.Kind, itemForBuyer(record))
	else
		view = {
			Kind = record.Kind,
			Uid = record.Id,
			DefId = record.DefId,
			Name = record.Name,
			Rarity = record.Rarity,
			Level = 0,
			Awakened = false,
			IsShiny = false,
			IsSoulbound = false,
			IsPaidOrigin = false,
			ResaleLockUntil = record.PaidAt + A.ResaleCooldownSeconds,
			Tradable = false,
			BlockedReason = "",
		}
	end
	view.Tradable = false
	view.BlockedReason = "bloqueado para revenda"
	view.Uid = record.Id
	return view
end

-- Criar: o escrow é gravado ANTES (Pending, invisível e não comprável), depois — sem yield — o item sai do perfil e
-- a taxa é cobrada, e só então o anúncio vira Active. Crash entre as etapas: resolvePending decide pelo perfil
-- carregado do vendedor (item ainda no perfil = descarta; ausente = devolve por correio). Janela residual: o perfil
-- ser salvo SEM o item no instante exato entre a remoção e a ativação E o servidor cair; aí o item volta por correio
-- (a taxa fica queimada). Nunca duplica nem perde o item.
local function handleCreate(
	player: Player,
	request: NetworkSchema.CreateAuctionListingRequest
): Types.Response<Types.AuctionListingView>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local gate = gateFailure(player)
	if gate ~= nil then
		return gate
	end
	if AntiAbuseService.IsThrottled(player) then
		return NetworkSchema.Fail("Locked", "listagem temporariamente indisponível")
	end
	if not isReady() then
		return notReady()
	end
	local id = listingIdFor(player.UserId, request.TxId)
	local reachedExisting, existing = readListing(id)
	if not reachedExisting then
		return notReady()
	end
	if existing ~= nil then
		if existing.Status == "Pending" then
			return NetworkSchema.Fail("Busy", "listagem em andamento")
		end
		return NetworkSchema.Ok(viewOfEntry(indexEntryOf(existing), player.UserId))
	end
	local problem, item = listingProblem(player, profile, request.Item, request.Price)
	if problem ~= nil or item == nil then
		return NetworkSchema.Fail("InvalidState", problem or "item inválido")
	end
	local fee = listingFee(request.Price)
	if profile.Currencies.MarketShards < fee then
		return NetworkSchema.Fail("InsufficientFunds", "MarketShards insuficientes para a taxa de listagem")
	end
	reconcileSeller(player.UserId)
	local reachedSlots, listings = activeSellerListings(player.UserId)
	if not reachedSlots then
		return notReady()
	end
	if #listings >= slotsMax(profile) then
		return NetworkSchema.Fail("RequirementNotMet", "sem slots de anúncio livres")
	end
	local described = MarketItems.Describe(request.Item.Kind, item) :: MarketItems.Described
	local now = os.time()
	local listing: Listing = {
		Id = id,
		Seller = player.UserId,
		SellerName = player.Name,
		Kind = request.Item.Kind,
		DefId = described.DefId,
		Name = described.Name,
		Rarity = described.Rarity,
		Item = MarketItems.DeepCopy(item),
		Price = request.Price,
		Fee = fee,
		CreatedAt = now,
		ExpiresAt = now + A.ListingDurationSeconds,
		Status = "Pending",
		Buyer = 0,
		BuyTxId = "",
		ReservedAt = 0,
		PaidAt = 0,
		Tax = 0,
		Net = 0,
		BuyerDelivered = false,
		SellerPaid = false,
		HistoryDone = false,
		Returned = false,
	}
	local function discard()
		getDurable().Remove("L:" .. id)
		sellerIdsRemove(player.UserId, id)
		getIndex().Remove("Due", id)
	end
	-- 1) Escrow primeiro.
	local wrote = getDurable().Update("L:" .. id, function(old: any): any
		if old ~= nil then
			return nil
		end
		return listing
	end)
	if not wrote then
		return notReady()
	end
	if not sellerIdsAdd(player.UserId, id) then
		discard()
		return notReady()
	end
	requeue(id, now + PENDING_TIMEOUT_SECONDS + 5)
	-- 2) Sem yield: revalida, cobra a taxa (queimada) e tira o item.
	local current = MarketItems.Find(profile, request.Item)
	if
		current ~= item
		or MarketItems.BlockReason(player, profile, request.Item.Kind, current) ~= ""
		or not EconomyService.TrySpend(player, { { Currency = "MarketShards", Amount = fee } }, "AuctionListingFee")
	then
		discard()
		return NetworkSchema.Fail("InvalidState", "o item ou o saldo mudou; tente de novo")
	end
	local delta = DataService.NewInventoryDelta()
	MarketItems.Remove(profile, request.Item.Kind, request.Item.Uid, delta)
	DataService.PushInventoryDelta(player, delta)
	-- 3) Ativa.
	local _, activated = cas("L:" .. id, function(rec: Listing): boolean
		if rec.Status ~= "Pending" then
			return false
		end
		rec.Status = "Active"
		return true
	end)
	if not activated then
		-- Não ativou: devolve o item e a taxa e apaga o escrow.
		local restoreDelta = DataService.NewInventoryDelta()
		MarketItems.Insert(profile, request.Item.Kind, listing.Item, restoreDelta)
		DataService.PushInventoryDelta(player, restoreDelta)
		EconomyService.Grant(player, { MarketShards = fee }, { Source = "Auction", Reason = "AuctionListingFeeRefund" })
		discard()
		return notReady()
	end
	listing.Status = "Active"
	local indexed = indexPut(listing)
	if not indexed then
		indexed = indexPut(listing)
	end
	if not indexed then
		-- Índice fora do ar: não deixa um anúncio invisível; devolve o item por correio.
		local _, cancelled = cas("L:" .. id, function(rec: Listing): boolean
			if rec.Status ~= "Active" then
				return false
			end
			rec.Status = "Cancelled"
			return true
		end)
		if cancelled then
			task.defer(process, id)
		end
		return notReady()
	end
	table.insert(profile.Market.ActiveListingIds, id)
	AntiAbuseService.RecordVerifiedAction(player, "AuctionList")
	return NetworkSchema.Ok(viewOfEntry(indexEntryOf(listing), player.UserId))
end

local function releaseReservation(id: string, buyer: number, txId: string)
	cas("L:" .. id, function(rec: Listing): boolean
		if rec.Status ~= "Reserved" or rec.Buyer ~= buyer or rec.BuyTxId ~= txId or rec.PaidAt ~= 0 then
			return false
		end
		rec.Status = "Active"
		rec.Buyer = 0
		rec.BuyTxId = ""
		rec.ReservedAt = 0
		return true
	end)
end

local function buyMarker(id: string, price: number): string
	return `buy:{id}:{price}`
end

local function removeMarker(profile: Types.ProfileData, marker: string)
	local at = table.find(profile.Market.ActiveListingIds, marker)
	if at ~= nil then
		table.remove(profile.Market.ActiveListingIds, at)
	end
end

-- Marca como Sold. Replay (já Sold por este comprador e TxId) conta como aplicado.
local function markSold(id: string, buyerId: number, txId: string, tax: number): (boolean, Listing?)
	local _, sold, record = cas("L:" .. id, function(rec: Listing): boolean
		if rec.Status == "Sold" and rec.Buyer == buyerId and rec.BuyTxId == txId then
			return true
		end
		if rec.Status ~= "Reserved" or rec.Buyer ~= buyerId or rec.BuyTxId ~= txId or rec.PaidAt ~= 0 then
			return false
		end
		rec.Status = "Sold"
		rec.PaidAt = os.time()
		rec.Tax = tax
		rec.Net = rec.Price - tax
		return true
	end)
	return sold, record
end

-- Compra: reserva atômica -> débito + marcador no perfil (mesmo salvamento, sem yield) -> Sold -> liquidação.
-- O marcador "buy:<id>:<preço>" em Market.ActiveListingIds permite recuperar um crash entre o débito e o Sold:
-- reconcileBuyer (no login) conclui a compra se a reserva ainda é do comprador, ou estorna.
local function handleBuy(
	player: Player,
	request: NetworkSchema.ListingIdRequest
): Types.Response<Types.AuctionBuyResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	local gate = gateFailure(player)
	if gate ~= nil then
		return gate
	end
	if not isReady() then
		return notReady()
	end
	local id = request.ListingId
	local reached, listing = readListing(id)
	if not reached then
		return notReady()
	end
	if listing == nil then
		indexRemoveAll(id)
		return NetworkSchema.Fail("NotFound", "anúncio não existe mais")
	end
	-- Replay do mesmo TxId já concluído: sucesso idempotente (sem cobrar de novo).
	if
		(listing.Status == "Sold" or listing.Status == "Closed")
		and listing.Buyer == player.UserId
		and listing.BuyTxId == request.TxId
	then
		task.defer(process, id)
		return NetworkSchema.Ok({
			Item = boughtView(listing),
			PricePaid = listing.Price,
			Currencies = table.clone(profile.Currencies),
		})
	end
	if listing.Seller == player.UserId then
		AntiAbuseService.RecordInvalidState(player, "AuctionBuyOwn")
		return NetworkSchema.Fail("InvalidState", "você não pode comprar o próprio anúncio")
	end
	local retrying = listing.Status == "Reserved" and listing.Buyer == player.UserId and listing.BuyTxId == request.TxId
	if listing.Status == "Reserved" and not retrying then
		task.spawn(process, id) -- reserva órfã vencida é solta na leitura
	end
	if not retrying and listing.Status ~= "Active" then
		return NetworkSchema.Fail("NotFound", "anúncio indisponível")
	end
	local now = os.time()
	if listing.ExpiresAt <= now then
		task.spawn(process, id)
		return NetworkSchema.Fail("Expired", "anúncio expirado")
	end
	local itemIsPaid = listing.Item ~= nil and (listing.Item :: any).IsPaidOrigin == true
	if itemIsPaid and not ComplianceService.CanTradePaidItems(player) then
		return NetworkSchema.Fail("PolicyRestricted", "item de origem paga indisponível na sua região")
	end
	if profile.Currencies.MarketShards < listing.Price then
		return NetworkSchema.Fail("InsufficientFunds", "MarketShards insuficientes")
	end
	-- 1) Reserva atômica: só um comprador vence.
	local txId = request.TxId
	local buyerId = player.UserId
	local reachedReserve, reserved = cas("L:" .. id, function(rec: Listing): boolean
		if rec.Status == "Reserved" and rec.Buyer == buyerId and rec.BuyTxId == txId and rec.PaidAt == 0 then
			return true
		end
		if rec.Status ~= "Active" or rec.ExpiresAt <= now or rec.Seller == buyerId then
			return false
		end
		rec.Status = "Reserved"
		rec.Buyer = buyerId
		rec.BuyTxId = txId
		rec.ReservedAt = now
		return true
	end)
	if not reachedReserve then
		return notReady()
	end
	if not reserved then
		return NetworkSchema.Fail("NotFound", "anúncio indisponível")
	end
	indexRemoveSearch(id)
	requeue(id, now + RESERVE_TIMEOUT_SECONDS + 5) -- se este servidor cair, o varredor solta a reserva
	-- 2) Debita e marca no perfil (sem yield entre os dois).
	local marker = buyMarker(id, listing.Price)
	if not EconomyService.TrySpend(player, { { Currency = "MarketShards", Amount = listing.Price } }, "AuctionBuy") then
		releaseReservation(id, buyerId, txId)
		indexPut(listing)
		return NetworkSchema.Fail("InsufficientFunds", "MarketShards insuficientes")
	end
	table.insert(profile.Market.ActiveListingIds, marker)
	-- 3) Marca vendido (com imposto e líquido fixados no registro).
	local sold, record = markSold(id, buyerId, txId, saleTax(listing.Price))
	if not sold or record == nil then
		-- Relê antes de estornar: pode ter sido aplicado mesmo com a resposta do store perdida.
		local _, latest = readListing(id)
		if
			latest ~= nil
			and latest.Status ~= "Active"
			and latest.Buyer == buyerId
			and latest.BuyTxId == txId
			and latest.PaidAt ~= 0
		then
			sold, record = true, latest
		end
	end
	if not sold or record == nil then
		EconomyService.Grant(
			player,
			{ MarketShards = listing.Price },
			{ Source = "Auction", Reason = "AuctionBuyRefund" }
		)
		removeMarker(profile, marker)
		releaseReservation(id, buyerId, txId)
		indexPut(listing)
		return NetworkSchema.Fail("NotReady", "não foi possível concluir a compra; valor estornado")
	end
	removeMarker(profile, marker)
	profile.Market.TotalPurchases += 1
	profile.Market.LastTradeAt = os.time()
	AntiAbuseService.RecordVerifiedAction(player, "AuctionBuy")
	-- 4) Liquida depois de soltar o lock do comprador (retomável pelo varredor se falhar no meio).
	task.defer(process, id)
	return NetworkSchema.Ok({
		Item = boughtView(record),
		PricePaid = record.Price,
		Currencies = table.clone(profile.Currencies),
	})
end

-- Login do comprador: resolve marcadores de compras interrompidas por queda do servidor.
local function reconcileBuyer(player: Player)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return
	end
	local markers: { string } = {}
	for _, entry in profile.Market.ActiveListingIds do
		if string.sub(entry, 1, 4) == "buy:" then
			table.insert(markers, entry)
		end
	end
	for _, marker in markers do
		local id, priceText = string.match(marker, "^buy:([%w_%-]+):(%d+)$")
		local price = tonumber(priceText)
		if id ~= nil and price ~= nil then
			local reached, record = readListing(id)
			if reached then
				local mine = record ~= nil and record.Buyer == player.UserId
				local complete = false
				if mine and (record :: Listing).Status == "Reserved" and (record :: Listing).PaidAt == 0 then
					-- Débito persistiu e a reserva ainda é minha: conclui a compra.
					local sold =
						markSold(id, player.UserId, (record :: Listing).BuyTxId, saleTax((record :: Listing).Price))
					complete = sold
				elseif mine and (record :: Listing).PaidAt ~= 0 then
					complete = true
				end
				PlayerLockService.RunLocked(player, function(): Types.Response<boolean>
					if table.find(profile.Market.ActiveListingIds, marker) == nil then
						return NetworkSchema.Ok(false)
					end
					if complete then
						profile.Market.TotalPurchases += 1
					else
						EconomyService.Grant(
							player,
							{ MarketShards = price },
							{ Source = "Auction", Reason = "AuctionBuyRecoveryRefund" }
						)
					end
					removeMarker(profile, marker)
					return NetworkSchema.Ok(true)
				end)
				if complete then
					process(id)
				end
			end
		end
	end
end

local function handleCancel(player: Player, request: NetworkSchema.ListingIdRequest): Types.Response<{}>
	if DataService.GetProfile(player) == nil then
		return NetworkSchema.Fail("NotReady", "perfil não carregado")
	end
	if not isReady() then
		return notReady()
	end
	local id = request.ListingId
	local reached, listing = readListing(id)
	if not reached then
		return notReady()
	end
	if listing == nil then
		return NetworkSchema.Fail("NotFound", "anúncio não existe mais")
	end
	if listing.Seller ~= player.UserId then
		AntiAbuseService.RecordInvalidState(player, "AuctionCancelForeign")
		return NetworkSchema.Fail("NotFound", "anúncio não encontrado")
	end
	if listing.Status == "Closed" and listing.Returned then
		return NetworkSchema.Ok({}) -- já cancelado/expirado e devolvido
	end
	if listing.Status == "Cancelled" or listing.Status == "Expired" then
		-- Já encerrado: a devolução é do processo/varredor (guardado por id), nunca duplicada aqui.
		task.defer(process, id)
		return NetworkSchema.Ok({})
	end
	local reachedCas, applied, updated = cas("L:" .. id, function(rec: Listing): boolean
		if rec.Status ~= "Active" then
			return false
		end
		rec.Status = "Cancelled"
		return true
	end)
	if not reachedCas then
		return notReady()
	end
	if not applied or updated == nil then
		return NetworkSchema.Fail("InvalidState", "anúncio já vendido ou em venda")
	end
	indexRemoveSearch(id)
	task.defer(process, id)
	return NetworkSchema.Ok({})
end

-- =====================================================================
-- Ciclo de vida / API de teste e operação
-- =====================================================================

function AuctionHouseService.Init() end

function AuctionHouseService.Start()
	if started then
		return
	end
	started = true
	running = true
	NetworkService.HandleRequest(NetworkSchema.Requests.GetAuctionOverview, { UsePlayerLock = false }, handleOverview)
	NetworkService.HandleRequest(NetworkSchema.Requests.SearchAuction, { UsePlayerLock = false }, handleSearch)
	NetworkService.HandleRequest(NetworkSchema.Requests.PreviewAuctionListing, { UsePlayerLock = false }, handlePreview)
	NetworkService.HandleRequest(NetworkSchema.Requests.CreateAuctionListing, { UsePlayerLock = true }, handleCreate)
	NetworkService.HandleRequest(NetworkSchema.Requests.CancelAuctionListing, { UsePlayerLock = true }, handleCancel)
	NetworkService.HandleRequest(NetworkSchema.Requests.BuyAuctionListing, { UsePlayerLock = true }, handleBuy)
	GameEvents.ProfileLoaded:Connect(function(player: Player, _profile: Types.ProfileData)
		task.spawn(function()
			if isReady() then
				reconcileSeller(player.UserId)
				reconcileBuyer(player)
			end
		end)
	end)
	task.spawn(function()
		isReady()
		while running do
			task.wait(SWEEP_SECONDS)
			if running then
				AuctionHouseService.Sweep()
			end
		end
	end)
	game:BindToClose(function()
		running = false
	end)
end

function AuctionHouseService.SetBackend(newDurable: MarketStore.Durable?, newIndex: MarketStore.Index?)
	durable = newDurable
	index = newIndex
	historyCache = {}
end

function AuctionHouseService.SetMailer(newMailer: Mailer?)
	mailer = newMailer
end

function AuctionHouseService.GetBackendNames(): (string, string)
	return getDurable().Name, getIndex().Name
end

-- Resolve compras interrompidas do jogador (também roda no login). Teste/operação.
function AuctionHouseService.ReconcileBuyer(player: Player)
	reconcileBuyer(player)
end

function AuctionHouseService.Process(id: string): string
	return process(id)
end

function AuctionHouseService.ReadListing(id: string): any
	local _, listing = readListing(id)
	return listing
end

function AuctionHouseService.ComputeBand(kind: string, defId: string, rarity: Types.Rarity): Types.PriceBand
	return bandOf(kind, defId, rarity)
end

function AuctionHouseService.Fee(price: number): number
	return listingFee(price)
end

function AuctionHouseService.Tax(price: number): number
	return saleTax(price)
end

local service: ServiceTypes.Service = AuctionHouseService
assert(service ~= nil, "AuctionHouseService não cumpre Service")

return AuctionHouseService
