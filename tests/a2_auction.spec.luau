--!strict
--[[
	Testes da Auction House (Agente 2, Wave 4B) — rodar com: lune run tests/a2_auction.spec.luau

	Cobre: listar (taxa 2% queimada, escrow, TxId duplicado), faixa de preço (base por raridade e mediana de vendas),
	preview, compra concorrente (só um vence), cancelar x comprar, imposto 10% queimado com valores exatos, entrega por
	correio com cooldown de revenda de 24 h, revenda bloqueada, Soulbound/PaidOrigin x Policy, Trust Gate, slots por
	nível, expiração com devolução por correio, reserva órfã, liquidação retomada após falha de correio, busca/ordenação/
	paginação e fallback de armazenamento só no Studio.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")

local A = GameConstants.Auction

local passed = 0
local failed = 0

local function check(name: string, condition: boolean)
	if condition then
		passed += 1
	else
		failed += 1
		print("FALHOU: " .. name)
	end
end

type Server = any

local HERO = "umbral_regulator" -- Legendary: base 600 -> faixa 300..1500
local EPIC_HERO = "eclipse_gearwright" -- Epic: base 120 -> faixa 60..300

local txCounter = 0
local function tx(): string
	txCounter += 1
	return string.format("tx-auction-%06d", txCounter)
end

-- Ambiente: store/índice/correio compartilháveis entre "servidores". Delay faz o store ceder o turno (concorrência real).
type Env = { Durable: any, Index: any, Mails: any, Delivered: any, MailFailing: boolean, Delay: number }

local function newEnv(server: Server): Env
	local store = server.Require("Systems/MarketStore")
	local memory = store.NewMemoryDurable()
	local env: Env = {
		Durable = nil,
		Index = store.NewMemoryIndex(),
		Mails = {},
		Delivered = {},
		MailFailing = false,
		Delay = 0,
	}
	local wrapper: any = { Name = "Fake" }
	function wrapper.Update(key: string, transform: (any) -> any): boolean
		if env.Delay > 0 then
			server.World.task.wait(env.Delay)
		end
		return memory.Update(key, transform)
	end
	function wrapper.Get(key: string): (boolean, any)
		if env.Delay > 0 then
			server.World.task.wait(env.Delay)
		end
		return memory.Get(key)
	end
	function wrapper.Remove(key: string): boolean
		return memory.Remove(key)
	end
	env.Durable = wrapper
	return env
end

local function attach(server: Server, env: Env)
	local service = server.Services.AuctionHouseService
	service.SetBackend(env.Durable, env.Index)
	service.SetMailer(function(userId: number, draft: any, deliveryId: string): (boolean, string?)
		if env.MailFailing then
			return false, "Unavailable"
		end
		if env.Delivered[deliveryId] then
			return true, nil
		end
		env.Delivered[deliveryId] = true
		env.Mails[userId] = env.Mails[userId] or {}
		table.insert(env.Mails[userId], { Draft = draft, Id = deliveryId })
		return true, nil
	end)
end

local function boot(env: Env?): (Server, Env)
	local server = Loader.boot()
	local module = server.Require("Systems/AuctionHouseService")
	module.Init()
	module.Start()
	server.Services.AuctionHouseService = module
	local useEnv = env or newEnv(server)
	attach(server, useEnv)
	return server, useEnv
end

local function addPlayer(server: Server, userId: number, unlocked: boolean?, restricted: boolean?): any
	server.World.Config.PolicyRestricted = restricted == true
	local player = server.World.AddPlayer({ UserId = userId, AccountAge = 30 })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	server.World.Step(1)
	server.World.Config.PolicyRestricted = false
	local profile = server.Services.DataService.GetProfile(player)
	if unlocked ~= false then
		profile.Account.Level = 30
		profile.Account.HighestChapterCleared = 6
		profile.Account.ActivePlaySeconds = 4 * 3600
	end
	profile.Currencies.MarketShards = 5000
	return player
end

local function profileOf(server: Server, player: any): any
	return server.Services.DataService.GetProfile(player)
end

local function giveHero(server: Server, player: any, heroId: string, extra: any?): string
	local profile = profileOf(server, player)
	local uid = server.Services.DataService.NewUid(profile, "h")
	local hero: any = {
		Uid = uid,
		HeroId = heroId,
		Level = 7,
		Xp = 0,
		Awakened = true,
		Duplicates = 0,
		GearUids = {},
		CrestUid = nil,
		Locked = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		Source = "Gacha",
		AcquiredAt = 100,
		ResaleLockUntil = 0,
	}
	for key, value in extra or {} do
		hero[key] = value
	end
	profile.Inventory.Heroes[uid] = hero
	return uid
end

local function call(server: Server, player: any, name: string, payload: any): any
	server.World.Step(if name == "SearchAuction" or name == "GetAuctionOverview" then 2.5 else 4)
	return server.World.Invoke(player, name, payload)
end

-- Dispara o Request sem esperar (para concorrência); o resultado cai em out[slot].
local function callAsync(server: Server, player: any, name: string, payload: any, out: any, slot: string)
	local folder = server.World.game:GetService("ReplicatedStorage"):FindFirstChild("PSLRemotes")
	local remote = folder:FindFirstChild(name)
	server.World.task.spawn(function()
		out[slot] = remote.OnServerInvoke(player, payload)
	end)
end

local function create(server: Server, player: any, uid: string, price: number, kind: string?, txId: string?): any
	return call(server, player, "CreateAuctionListing", {
		Item = { Kind = kind or "Hero", Uid = uid },
		Price = price,
		TxId = txId or tx(),
	})
end

local function buy(server: Server, player: any, listingId: string, txId: string?): any
	return call(server, player, "BuyAuctionListing", { ListingId = listingId, TxId = txId or tx() })
end

local function cancel(server: Server, player: any, listingId: string): any
	return call(server, player, "CancelAuctionListing", { ListingId = listingId, TxId = tx() })
end

local function shards(server: Server, player: any): number
	return profileOf(server, player).Currencies.MarketShards
end

local function countOf(map: any): number
	local count = 0
	for _ in map do
		count += 1
	end
	return count
end

local function mailsOf(env: Env, userId: number): { any }
	return env.Mails[userId] or {}
end

local function search(server: Server, player: any, kind: string?, rarity: string?, sort: string?, page: number?): any
	return call(server, player, "SearchAuction", {
		Kind = kind or "",
		Rarity = rarity or "",
		Sort = sort or "PriceAsc",
		Page = page or 1,
	})
end

-- =====================================================================
-- 1) Listar: taxa queimada, escrow, TxId duplicado, preview, overview
-- =====================================================================
do
	local server, env = boot()
	local W = server.World
	local seller = addPlayer(server, 9901)
	local heroUid = giveHero(server, seller, HERO)
	local service = server.Services.AuctionHouseService

	check("fee exata (2%, mín. 1)", service.Fee(1000) == 20 and service.Fee(1) == 1 and service.Fee(60) == 2)
	check(
		"imposto exato (10%, mínimo 1 abaixo de 10)",
		service.Tax(1000) == 100
			and service.Tax(9) == 1
			and service.Tax(1) == 1
			and service.Tax(35) == 3
			and service.Tax(100) == 10
	)

	local preview =
		call(server, seller, "PreviewAuctionListing", { Item = { Kind = "Hero", Uid = heroUid }, Price = 1000 })
	check(
		"preview: faixa, taxa, imposto e líquido",
		preview.Ok
			and preview.Data.Allowed
			and preview.Data.Band.Floor == 300
			and preview.Data.Band.Ceiling == 1500
			and preview.Data.Band.Median == 0
			and preview.Data.ListingFeeAmount == 20
			and preview.Data.SaleTaxAmount == 100
			and preview.Data.NetProceeds == 900
	)
	local outPreview =
		call(server, seller, "PreviewAuctionListing", { Item = { Kind = "Hero", Uid = heroUid }, Price = 299 })
	check(
		"preview: fora da faixa não permite",
		outPreview.Ok and not outPreview.Data.Allowed and outPreview.Data.Reason ~= ""
	)

	-- Faixa: piso e teto.
	local before = shards(server, seller)
	local low = create(server, seller, heroUid, 299)
	local high = create(server, seller, heroUid, 1501)
	check("abaixo do piso recusado", not low.Ok)
	check("acima do teto recusado", not high.Ok)
	check(
		"recusa não cobra nem tira o item",
		shards(server, seller) == before and profileOf(server, seller).Inventory.Heroes[heroUid] ~= nil
	)

	local txId = tx()
	local created = create(server, seller, heroUid, 1000, "Hero", txId)
	check("listagem criada", created.Ok and created.Data.Price == 1000 and created.Data.IsMine)
	check("taxa de listagem de 2% cobrada (queimada)", shards(server, seller) == before - 20)
	check("item saiu do inventário para o escrow", profileOf(server, seller).Inventory.Heroes[heroUid] == nil)
	local record = service.ReadListing(created.Data.ListingId)
	check(
		"escrow guarda a instância com rolls/awakened",
		record ~= nil and record.Status == "Active" and record.Item.Awakened == true and record.Item.Uid == heroUid
	)
	check("ActiveListingIds no perfil", profileOf(server, seller).Market.ActiveListingIds[1] == created.Data.ListingId)
	local duplicate = create(server, seller, heroUid, 1000, "Hero", txId)
	check(
		"TxId duplicado: mesma listagem, sem nova cobrança",
		duplicate.Ok and duplicate.Data.ListingId == created.Data.ListingId and shards(server, seller) == before - 20
	)
	local again = create(server, seller, heroUid, 1000)
	check("item já em escrow não lista de novo", not again.Ok)

	local overview = call(server, seller, "GetAuctionOverview", {})
	check(
		"overview: slots e listagem própria",
		overview.Ok
			and overview.Data.Unlocked
			and overview.Data.SlotsUsed == 1
			and overview.Data.SlotsMax == 6
			and #overview.Data.MyListings == 1
			and overview.Data.SaleTax == A.SaleTax
			and overview.Data.ListingFee == A.ListingFee
	)
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 2) Compra: valores exatos, imposto queimado, correio, cooldown, histórico
-- =====================================================================
do
	local server, env = boot()
	local W = server.World
	local seller = addPlayer(server, 9911)
	local buyer = addPlayer(server, 9912)
	local heroUid = giveHero(server, seller, HERO)
	local service = server.Services.AuctionHouseService
	local totalBefore = shards(server, seller) + shards(server, buyer)
	local listing = create(server, seller, heroUid, 1000).Data

	local own = buy(server, seller, listing.ListingId)
	check("não compra o próprio anúncio", not own.Ok and own.Error == "InvalidState")
	local poor = addPlayer(server, 9913)
	profileOf(server, poor).Currencies.MarketShards = 10
	local poorBuy = buy(server, poor, listing.ListingId)
	check(
		"sem fundos: recusado e reserva não fica",
		not poorBuy.Ok
			and poorBuy.Error == "InsufficientFunds"
			and service.ReadListing(listing.ListingId).Status == "Active"
	)

	local result = buy(server, buyer, listing.ListingId)
	check("compra ok", result.Ok and result.Data.PricePaid == 1000 and result.Data.Currencies.MarketShards == 4000)
	W.Step(2)
	local record = service.ReadListing(listing.ListingId)
	check("anúncio fechado (tombstone sem item)", record ~= nil and record.Status == "Closed" and record.Item == nil)
	local buyerMails = mailsOf(env, 9912)
	local sellerMails = mailsOf(env, 9911)
	check(
		"comprador recebeu o item por correio",
		#buyerMails == 1 and buyerMails[1].Draft.Attachments.Heroes[1].HeroId == HERO
	)
	local delivered = buyerMails[1].Draft.Attachments.Heroes[1]
	check("item preservou Awakened/Level", delivered.Awakened == true and delivered.Level == 7)
	check(
		"cooldown de revenda de 24 h no item",
		delivered.ResaleLockUntil >= W.os.time() - 5 + A.ResaleCooldownSeconds - 5
			and delivered.ResaleLockUntil <= W.os.time() + A.ResaleCooldownSeconds
			and delivered.Source == "Auction"
	)
	check(
		"vendedor recebeu preço - 10% por correio",
		#sellerMails == 1 and sellerMails[1].Draft.Reward.MarketShards == 900
	)
	check("comprador pagou 1000", shards(server, buyer) == 4000)
	local mailed = sellerMails[1].Draft.Reward.MarketShards
	local burned = totalBefore - (shards(server, seller) + shards(server, buyer) + mailed)
	check("queimado = taxa de listagem (20) + imposto (100)", burned == 120)
	check(
		"estatísticas de mercado",
		profileOf(server, buyer).Market.TotalPurchases == 1 and profileOf(server, seller).Market.TotalSales == 1
	)
	check("anúncio some da busca", #search(server, buyer).Data.Listings == 0)
	check("lista do vendedor limpa", #profileOf(server, seller).Market.ActiveListingIds == 0)
	check("segunda compra: indisponível", not buy(server, poor, listing.ListingId).Ok)
	-- Comprador reaplica o item no inventário (como o resgate do correio) e tenta revender antes de 24 h.
	local profile = profileOf(server, buyer)
	local uid = server.Services.DataService.NewUid(profile, "h")
	delivered.Uid = uid
	profile.Inventory.Heroes[uid] = delivered
	local early = create(server, buyer, uid, 1000)
	check("revenda antes de 24 h bloqueada", not early.Ok)
	W.Step(A.ResaleCooldownSeconds + 10)
	local later = create(server, buyer, uid, 1000)
	check("revenda após 24 h liberada", later.Ok)
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 3) Concorrência: duas compras, e cancelar x comprar
-- =====================================================================
do
	local server, env = boot()
	local W = server.World
	local seller = addPlayer(server, 9921)
	local buyer1 = addPlayer(server, 9922)
	local buyer2 = addPlayer(server, 9923)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 800).Data
	env.Delay = 0.05
	local out: any = {}
	callAsync(server, buyer1, "BuyAuctionListing", { ListingId = listing.ListingId, TxId = tx() }, out, "one")
	callAsync(server, buyer2, "BuyAuctionListing", { ListingId = listing.ListingId, TxId = tx() }, out, "two")
	W.Step(10)
	env.Delay = 0
	local oks = (if out.one ~= nil and out.one.Ok then 1 else 0) + (if out.two ~= nil and out.two.Ok then 1 else 0)
	check("compra concorrente: exatamente um vence", out.one ~= nil and out.two ~= nil and oks == 1)
	local winnerShards = shards(server, buyer1) + shards(server, buyer2)
	check("só um pagou (5000 + 4200)", winnerShards == 5000 + 5000 - 800)
	W.Step(5)
	check("um único item entregue", #mailsOf(env, 9922) + #mailsOf(env, 9923) == 1)
	check(
		"um único pagamento ao vendedor",
		#mailsOf(env, 9921) == 1 and mailsOf(env, 9921)[1].Draft.Reward.MarketShards == 720
	)

	-- Cancelar x comprar: nos dois sentidos de largada.
	for _, buyFirst in { true, false } do
		local uid = giveHero(server, seller, HERO)
		local l = create(server, seller, uid, 900).Data
		local sellerBefore = #mailsOf(env, 9921)
		local buyerShards = shards(server, buyer1)
		env.Delay = 0.05
		local res: any = {}
		if buyFirst then
			callAsync(server, buyer1, "BuyAuctionListing", { ListingId = l.ListingId, TxId = tx() }, res, "buy")
			callAsync(server, seller, "CancelAuctionListing", { ListingId = l.ListingId, TxId = tx() }, res, "cancel")
		else
			callAsync(server, seller, "CancelAuctionListing", { ListingId = l.ListingId, TxId = tx() }, res, "cancel")
			callAsync(server, buyer1, "BuyAuctionListing", { ListingId = l.ListingId, TxId = tx() }, res, "buy")
		end
		W.Step(10)
		env.Delay = 0
		W.Step(5)
		local bought = res.buy ~= nil and res.buy.Ok == true
		local cancelled = res.cancel ~= nil and res.cancel.Ok == true
		check("cancelar x comprar: só um vence", res.buy ~= nil and res.cancel ~= nil and bought ~= cancelled)
		local newMails = #mailsOf(env, 9921) - sellerBefore
		if bought then
			check(
				"compra venceu: comprador pagou e seller recebeu 810",
				shards(server, buyer1) == buyerShards - 900 and newMails == 1
			)
		else
			check("cancelamento venceu: comprador não pagou", shards(server, buyer1) == buyerShards)
			local last = mailsOf(env, 9921)[#mailsOf(env, 9921)]
			check(
				"item voltou por correio (nunca direto)",
				newMails == 1
					and last.Draft.Attachments.Heroes[1].HeroId == HERO
					and profileOf(server, seller).Inventory.Heroes[uid] == nil
			)
		end
	end
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 4) Cancelar, anúncio alheio, Trust Gate, Soulbound/PaidOrigin e Policy
-- =====================================================================
do
	local server, env = boot()
	local W = server.World
	local seller = addPlayer(server, 9931)
	local other = addPlayer(server, 9932)
	local locked = addPlayer(server, 9933, false)
	local restricted = addPlayer(server, 9934, true, true)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 700).Data

	local foreign = cancel(server, other, listing.ListingId)
	check("cancelar anúncio alheio recusado", not foreign.Ok and foreign.Error == "NotFound")
	local ok = cancel(server, seller, listing.ListingId)
	W.Step(3)
	check("cancelamento ok", ok.Ok)
	check(
		"item voltou por correio com Attachments",
		#mailsOf(env, 9931) == 1 and mailsOf(env, 9931)[1].Draft.Attachments.Heroes[1].Uid == heroUid
	)
	check(
		"taxa de listagem NÃO reembolsada",
		shards(server, seller) == 5000 - server.Services.AuctionHouseService.Fee(700)
	)
	check(
		"cancelar de novo é idempotente (sem 2º correio)",
		cancel(server, seller, listing.ListingId).Ok
			and (function()
				W.Step(3)
				return #mailsOf(env, 9931) == 1
			end)()
	)

	local soul = giveHero(server, seller, HERO, { IsSoulbound = true })
	check("Soulbound bloqueado", not create(server, seller, soul, 700).Ok)
	local paid = giveHero(server, seller, HERO, { IsPaidOrigin = true })
	local paidListing = create(server, seller, paid, 700)
	check("origem paga com policy liberada: pode listar", paidListing.Ok)
	local blockedBuy = buy(server, restricted, paidListing.Data.ListingId)
	check("comprador restrito não compra origem paga", not blockedBuy.Ok and blockedBuy.Error == "PolicyRestricted")
	local view = search(server, restricted)
	check("busca esconde origem paga do restrito", view.Ok and #view.Data.Listings == 0)
	check("busca mostra ao não restrito", #search(server, other).Data.Listings == 1)
	local restrictedPaid = giveHero(server, restricted, HERO, { IsPaidOrigin = true })
	check("vendedor restrito não lista origem paga", not create(server, restricted, restrictedPaid, 700).Ok)

	local lockedHero = giveHero(server, locked, HERO)
	local gateCreate = create(server, locked, lockedHero, 700)
	check("Trust Gate: vendedor sem requisito", not gateCreate.Ok and gateCreate.Error == "RequirementNotMet")
	local gateBuy = buy(server, locked, paidListing.Data.ListingId)
	check("Trust Gate: comprador sem requisito", not gateBuy.Ok and gateBuy.Error == "RequirementNotMet")
	check("Trust Gate: busca bloqueada", not search(server, locked).Ok)
	local gateOverview = call(server, locked, "GetAuctionOverview", {})
	check(
		"Trust Gate: overview informa bloqueio",
		gateOverview.Ok and not gateOverview.Data.Unlocked and gateOverview.Data.UnlockText ~= ""
	)

	-- Equipado/time/Locked.
	local teamed = giveHero(server, seller, HERO)
	profileOf(server, seller).Team.HeroUids[1] = teamed
	check("herói do time bloqueado", not create(server, seller, teamed, 700).Ok)
	local lockedItem = giveHero(server, seller, HERO, { Locked = true })
	check("item Locked bloqueado", not create(server, seller, lockedItem, 700).Ok)
	-- Posse alheia.
	local stolen = giveHero(server, other, HERO)
	for _ = 1, 40 do
		stolen = giveHero(server, other, HERO)
	end
	check("item de outro jogador recusado", not create(server, seller, stolen, 700).Ok)
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 5) Slots por nível e faixa pela mediana de vendas
-- =====================================================================
do
	local server, env = boot()
	local W = server.World
	local seller = addPlayer(server, 9941)
	local buyer = addPlayer(server, 9942)
	profileOf(server, buyer).Currencies.MarketShards = 100000
	profileOf(server, seller).Currencies.MarketShards = 100000
	local service = server.Services.AuctionHouseService
	-- 6 slots no nível 30.
	local ids: { string } = {}
	for index = 1, 6 do
		local uid = giveHero(server, seller, EPIC_HERO)
		local response = create(server, seller, uid, 100)
		check("slot " .. index, response.Ok)
		if response.Ok then
			table.insert(ids, response.Data.ListingId)
		end
	end
	local extra = giveHero(server, seller, EPIC_HERO)
	local seventh = create(server, seller, extra, 100)
	check("7º anúncio sem slot", not seventh.Ok and seventh.Error == "RequirementNotMet")
	profileOf(server, seller).Account.Level = 100
	check("nível 100: slots sobem (teto 10)", call(server, seller, "GetAuctionOverview", {}).Data.SlotsMax == 10)
	check("agora cabe", create(server, seller, extra, 100).Ok)
	-- Vendas reais registram o par comprador/vendedor; a mediana só vale com 8 vendas DISTINTAS.
	for index = 1, 3 do
		check("venda " .. index, buy(server, buyer, ids[index]).Ok)
	end
	W.Step(5)
	check("3 vendas ainda não formam mediana", service.ComputeBand("Hero", EPIC_HERO, "Epic").Median == 0)
	env.Durable.Update("H:Hero:" .. EPIC_HERO, function(old: any): any
		for index = 1, 7 do
			table.insert(old, { Id = "fake" .. index, P = 100, S = 1000 + index, B = 2000 + index })
		end
		return old
	end)
	service.SetBackend(env.Durable, env.Index) -- limpa o cache de histórico
	local band = service.ComputeBand("Hero", EPIC_HERO, "Epic")
	check("mediana das vendas = 100 -> faixa 50..250", band.Median == 100 and band.Floor == 50 and band.Ceiling == 250)
	local u1 = giveHero(server, seller, EPIC_HERO)
	check("preço 49 abaixo do piso da mediana", not create(server, seller, u1, 49).Ok)
	check("preço 251 acima do teto da mediana", not create(server, seller, u1, 251).Ok)
	check("preço 250 no teto", create(server, seller, u1, 250).Ok)
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 6) Expiração, reserva órfã e liquidação retomada
-- =====================================================================
do
	local server, env = boot()
	local W = server.World
	local service = server.Services.AuctionHouseService
	local seller = addPlayer(server, 9951)
	local buyer = addPlayer(server, 9952)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 600).Data

	-- Reserva órfã (servidor do comprador caiu entre reservar e pagar).
	env.Durable.Update("L:" .. listing.ListingId, function(old: any): any
		old.Status = "Reserved"
		old.Buyer = 123456
		old.BuyTxId = "dead-server-tx"
		old.ReservedAt = W.os.time()
		return old
	end)
	env.Index.Put("Due", listing.ListingId, listing.ListingId, W.os.time() + 65, 99999) -- fila do varredor
	check("reservado: outros não compram", not buy(server, buyer, listing.ListingId).Ok)
	W.Step(service and 200 or 0)
	check("reserva órfã volta a Active pelo varredor", service.ReadListing(listing.ListingId).Status == "Active")
	check("e volta a ser comprável", buy(server, buyer, listing.ListingId).Ok)
	W.Step(5)

	-- Liquidação com correio fora do ar é retomada.
	local hero2 = giveHero(server, seller, HERO)
	local second = create(server, seller, hero2, 600).Data
	env.MailFailing = true
	local sold = buy(server, buyer, second.ListingId)
	W.Step(3)
	check("compra ok mesmo com correio fora", sold.Ok)
	local pending = service.ReadListing(second.ListingId)
	check(
		"registro Sold aguarda liquidação (item no escrow)",
		pending.Status == "Sold" and pending.Item ~= nil and not pending.BuyerDelivered
	)
	local mailsBefore = #mailsOf(env, 9952)
	env.MailFailing = false
	W.Step(200)
	check(
		"varredor retoma e entrega UMA vez",
		#mailsOf(env, 9952) == mailsBefore + 1 and service.ReadListing(second.ListingId).Status == "Closed"
	)
	check(
		"vendedor pago uma vez",
		(function()
			local count = 0
			for _, mail in mailsOf(env, 9951) do
				if mail.Id == "ah-s-" .. second.ListingId then
					count += 1
				end
			end
			return count == 1
		end)()
	)

	-- Expiração: devolve por correio e limpa a busca.
	local hero3 = giveHero(server, seller, HERO)
	local third = create(server, seller, hero3, 600).Data
	local returnsBefore = #mailsOf(env, 9951)
	check("visível na busca antes de vencer", #search(server, buyer).Data.Listings == 1)
	W.Step(A.ListingDurationSeconds + 200)
	check(
		"expirado: item devolvido por correio",
		#mailsOf(env, 9951) == returnsBefore + 1
			and mailsOf(env, 9951)[#mailsOf(env, 9951)].Draft.Attachments.Heroes[1].Uid == hero3
	)
	check(
		"expirado: fechado e fora da busca",
		service.ReadListing(third.ListingId).Status == "Closed" and #search(server, buyer).Data.Listings == 0
	)
	check("expirado não compra", not buy(server, buyer, third.ListingId).Ok)
	check("lista do perfil limpa", #profileOf(server, seller).Market.ActiveListingIds == 0)
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 7) Cross-server: dois servidores, mesmo escrow e índice
-- =====================================================================
do
	local serverA, env = boot()
	local serverB = boot(env)
	local seller = addPlayer(serverA, 9961)
	local buyer = addPlayer(serverB, 9962)
	local heroUid = giveHero(serverA, seller, HERO)
	local listing = create(serverA, seller, heroUid, 650).Data
	local seen = search(serverB, buyer)
	check(
		"servidor B enxerga o anúncio de A",
		seen.Ok and #seen.Data.Listings == 1 and seen.Data.Listings[1].SellerUserId == 9961
	)
	check("B compra", buy(serverB, buyer, listing.ListingId).Ok)
	serverB.World.Step(5)
	check(
		"vendedor (offline em B) é pago por correio",
		#mailsOf(env, 9961) == 1 and mailsOf(env, 9961)[1].Draft.Reward.MarketShards == 585
	)
	check(
		"A vê o anúncio fechado",
		serverA.Services.AuctionHouseService.ReadListing(listing.ListingId).Status == "Closed"
	)
end

-- =====================================================================
-- 8) Busca: filtros, ordenação e paginação
-- =====================================================================
do
	local server, env = boot()
	local seller = addPlayer(server, 9971)
	local viewer = addPlayer(server, 9972)
	local prices = { 500, 300, 900 }
	for _, price in prices do
		create(server, seller, giveHero(server, seller, HERO), price)
	end
	create(server, seller, giveHero(server, seller, EPIC_HERO), 100)
	local asc = search(server, viewer, "", "", "PriceAsc").Data.Listings
	check("PriceAsc ordenado", #asc == 4 and asc[1].Price == 100 and asc[2].Price == 300 and asc[4].Price == 900)
	local desc = search(server, viewer, "", "", "PriceDesc").Data.Listings
	check("PriceDesc ordenado", desc[1].Price == 900 and desc[4].Price == 100)
	local newest = search(server, viewer, "", "", "Newest").Data.Listings
	check("Newest retorna todos", #newest == 4)
	check("filtro de raridade", #search(server, viewer, "", "Epic").Data.Listings == 1)
	check(
		"filtro de tipo",
		#search(server, viewer, "Pet").Data.Listings == 0 and #search(server, viewer, "Hero").Data.Listings == 4
	)
	check(
		"visão marca o dono e a faixa",
		asc[1].IsMine == false and asc[1].Band.Floor == 60 and asc[1].Item.Kind == "Hero"
	)
	check("própria listagem marcada IsMine", search(server, seller).Data.Listings[1].IsMine == true)
	-- Paginação com 45 anúncios sintéticos no índice.
	for index = 1, 45 do
		local entry = {
			Id = "S" .. index,
			Seller = 5000 + index,
			SellerName = "Bot",
			Kind = "Hero",
			ItemUid = "h" .. index,
			DefId = HERO,
			Name = "X",
			Rarity = "Legendary",
			Level = 1,
			Awakened = false,
			IsShiny = false,
			IsPaid = false,
			Price = 1000 + index,
			CreatedAt = 1,
			ExpiresAt = server.World.os.time() + 5000,
		}
		env.Index.Put("Price", entry.Id, entry, entry.Price, 99999)
	end
	local page1 = search(server, viewer, "", "", "PriceAsc", 1)
	local page2 = search(server, viewer, "", "", "PriceAsc", 2)
	local page3 = search(server, viewer, "", "", "PriceAsc", 3)
	check("página 1 cheia e com mais", #page1.Data.Listings == A.PageSize and page1.Data.HasMore)
	check("página 2 diferente da 1", page2.Data.Listings[1].ListingId ~= page1.Data.Listings[1].ListingId)
	check("página 3 é a última", #page3.Data.Listings == 4 + 45 - 2 * A.PageSize and not page3.Data.HasMore)
	local stale = call(server, viewer, "BuyAuctionListing", { ListingId = "S1", TxId = tx() })
	check("entrada sem registro durável: compra recusada e índice limpo", not stale.Ok and stale.Error == "NotFound")
end

-- =====================================================================
-- 9) Armazenamento: produção sem backend = NotReady; fallback só no Studio
-- =====================================================================
do
	local server = Loader.boot()
	local module = server.Require("Systems/AuctionHouseService")
	module.Init()
	module.Start()
	server.Services.AuctionHouseService = module
	local seller = addPlayer(server, 9981)
	local heroUid = giveHero(server, seller, HERO)
	local before = shards(server, seller)
	local names: any = nil
	server.World.task.spawn(function()
		local durableName, indexName = module.GetBackendNames()
		names = { durableName, indexName }
	end)
	server.World.Step(20)
	check(
		"produção: backends indisponíveis (nunca memória)",
		names ~= nil and names[1] == "Unavailable" and names[2] == "Unavailable"
	)
	local down = create(server, seller, heroUid, 700)
	check("produção: NotReady", not down.Ok and down.Error == "NotReady")
	check(
		"NotReady não cobra nem tira o item",
		shards(server, seller) == before and profileOf(server, seller).Inventory.Heroes[heroUid] ~= nil
	)
	check("busca NotReady", search(server, seller).Error == "NotReady")

	module.SetBackend(nil, nil)
	server.World.game:GetService("RunService").IsStudio = function(_self: any): boolean
		return true
	end
	local studio: any = nil
	server.World.task.spawn(function()
		local durableName, indexName = module.GetBackendNames()
		studio = { durableName, indexName }
	end)
	server.World.Step(10)
	check("Studio: fallback em memória", studio ~= nil and studio[1] == "Memory" and studio[2] == "Memory")
	module.SetMailer(function(_userId: number, _draft: any, _id: string): (boolean, string?)
		return true, nil
	end)
	local worked = create(server, seller, heroUid, 700)
	check("Studio: listagem funciona na memória", worked.Ok)
end

-- =====================================================================
-- 10) Correções do QA: guardas, replay, escrow Pending, marcadores de compra, wash-trading, máscara
-- =====================================================================
do
	-- B2: uid real do vendedor nunca vai a terceiros; M7: replay de compra concluída; C1: cancelar duas vezes.
	local server, env = boot()
	local W = server.World
	local seller = addPlayer(server, 9951)
	local buyer = addPlayer(server, 9952)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 1000).Data
	local found = search(server, buyer).Data.Listings[1]
	check(
		"busca expõe o ListingId no lugar do uid real",
		found.Item.Uid == listing.ListingId and found.Item.Uid ~= heroUid
	)
	check("anúncio do vendedor também mascarado", listing.Item.Uid == listing.ListingId)
	local txId = tx()
	local first = buy(server, buyer, listing.ListingId, txId)
	check("compra ok", first.Ok)
	local afterFirst = shards(server, buyer)
	W.Step(5)
	local again = buy(server, buyer, listing.ListingId, txId)
	check("mesmo TxId depois de concluída: sucesso idempotente", again.Ok and again.Data.PricePaid == 1000)
	check("não cobra de novo", shards(server, buyer) == afterFirst)
	check("só uma entrega ao comprador", #mailsOf(env, 9952) == 1)
	local other = buy(server, buyer, listing.ListingId, tx())
	check("outro TxId no anúncio vendido: recusado", not other.Ok)
end

do
	-- C1: cancelar duas vezes e Process concorrente devolvem UMA vez só.
	local server, env = boot()
	local W = server.World
	local service = server.Services.AuctionHouseService
	local seller = addPlayer(server, 9953)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 1000).Data
	check("cancelar", cancel(server, seller, listing.ListingId).Ok)
	cancel(server, seller, listing.ListingId)
	cancel(server, seller, listing.ListingId)
	env.Delay = 0.5
	local out: any = {}
	for index = 1, 4 do
		W.task.spawn(function()
			out[index] = service.Process(listing.ListingId)
		end)
	end
	W.Step(10)
	env.Delay = 0
	W.Step(10)
	local returns = 0
	for _, mail in mailsOf(env, 9953) do
		if string.sub(mail.Id, 1, 5) == "ah-r-" then
			returns += 1
		end
	end
	check("item devolvido exatamente uma vez", returns == 1)
	local inFlight = 0
	for index = 1, 4 do
		if out[index] == "InFlight" then
			inFlight += 1
		end
	end
	check("processos concorrentes no mesmo id são barrados", inFlight >= 3)
end

do
	-- M2: wash-trading: o mesmo par vendendo várias vezes conta como uma venda.
	local server, env = boot()
	local W = server.World
	local service = server.Services.AuctionHouseService
	env.Durable.Update("H:Hero:" .. EPIC_HERO, function(): any
		local list: { any } = {}
		for index = 1, 12 do
			table.insert(list, { Id = "w" .. index, P = 100, S = 1, B = 2 })
		end
		return list
	end)
	service.SetBackend(env.Durable, env.Index)
	check("12 vendas do mesmo par não formam mediana", service.ComputeBand("Hero", EPIC_HERO, "Epic").Median == 0)
	env.Durable.Update("H:Hero:" .. EPIC_HERO, function(): any
		local list: { any } = {}
		for index = 1, 10 do
			table.insert(list, {
				Id = "x" .. index,
				P = if index == 1 then 1 else if index == 10 then 100000 else 100,
				S = index,
				B = 50 + index,
			})
		end
		return list
	end)
	service.SetBackend(env.Durable, env.Index)
	check("mediana aparada ignora os extremos", service.ComputeBand("Hero", EPIC_HERO, "Epic").Median == 100)
	W.Step(1)
end

do
	-- M1: crash entre escrow Pending e ativação.
	local server, env = boot()
	local W = server.World
	local service = server.Services.AuctionHouseService
	local seller = addPlayer(server, 9954)
	local profile = profileOf(server, seller)
	-- (a) item AINDA no perfil: nada saiu, o escrow é descartado sem devolver nada.
	local keepUid = giveHero(server, seller, HERO)
	local now = W.os.time()
	local function pending(id: string, uid: string): any
		return {
			Id = id,
			Seller = 9954,
			SellerName = "S",
			Kind = "Hero",
			DefId = HERO,
			Name = "X",
			Rarity = "Legendary",
			Item = {
				Uid = uid,
				HeroId = HERO,
				Level = 7,
				Xp = 0,
				Awakened = true,
				Duplicates = 0,
				GearUids = {},
				Locked = false,
				IsSoulbound = false,
				IsPaidOrigin = false,
				Source = "Gacha",
				AcquiredAt = 1,
				ResaleLockUntil = 0,
			},
			Price = 500,
			Fee = 10,
			CreatedAt = now,
			ExpiresAt = now + 86400,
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
	end
	env.Durable.Update("L:crashA", function(): any
		return pending("crashA", keepUid)
	end)
	check("Pending recente: aguarda", service.Process("crashA") == "Pending")
	W.Step(130)
	service.Process("crashA")
	W.Step(5)
	check(
		"Pending com item no perfil: descartado sem devolver",
		profile.Inventory.Heroes[keepUid] ~= nil and #mailsOf(env, 9954) == 0
	)
	-- (b) item ausente: devolve por correio.
	env.Durable.Update("L:crashB", function(): any
		return pending("crashB", "h_gone")
	end)
	W.Step(130)
	service.Process("crashB")
	W.Step(5)
	check(
		"Pending com item ausente: devolvido por correio",
		#mailsOf(env, 9954) == 1 and mailsOf(env, 9954)[1].Id == "ah-r-crashB"
	)
end

do
	-- M1: marcadores de compra (débito persistido, Sold perdido) são resolvidos no login.
	local server, env = boot()
	local W = server.World
	local service = server.Services.AuctionHouseService
	local seller = addPlayer(server, 9955)
	local buyer = addPlayer(server, 9956)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 1000).Data
	local buyerProfile = profileOf(server, buyer)
	-- Cenário 1: marcador sem reserva minha (anúncio ainda Active): estorna.
	buyerProfile.Currencies.MarketShards -= 1000
	table.insert(buyerProfile.Market.ActiveListingIds, "buy:" .. listing.ListingId .. ":1000")
	local before = shards(server, buyer)
	service.ReconcileBuyer(buyer)
	W.Step(2)
	check(
		"marcador órfão: estornado e removido",
		shards(server, buyer) == before + 1000 and #buyerProfile.Market.ActiveListingIds == 0
	)
	-- Cenário 2: reserva minha com débito persistido: conclui a compra (sem estornar).
	local txId = tx()
	env.Durable.Update("L:" .. listing.ListingId, function(rec: any): any
		rec.Status = "Reserved"
		rec.Buyer = 9956
		rec.BuyTxId = txId
		rec.ReservedAt = W.os.time()
		return rec
	end)
	buyerProfile.Currencies.MarketShards -= 1000
	table.insert(buyerProfile.Market.ActiveListingIds, "buy:" .. listing.ListingId .. ":1000")
	local mid = shards(server, buyer)
	service.ReconcileBuyer(buyer)
	W.Step(10)
	local record = service.ReadListing(listing.ListingId)
	check(
		"reserva minha: concluída (Sold/Closed) sem estorno",
		(record.Status == "Closed" or record.Status == "Sold") and record.Buyer == 9956 and shards(server, buyer) == mid
	)
	check("marcador removido e item entregue", #buyerProfile.Market.ActiveListingIds == 0 and #mailsOf(env, 9956) == 1)
end

do
	-- M4: falha no correio não derruba o varredor; reprocessa depois com backoff.
	local server, env = boot()
	local W = server.World
	local service = server.Services.AuctionHouseService
	local seller = addPlayer(server, 9957)
	local heroUid = giveHero(server, seller, HERO)
	local listing = create(server, seller, heroUid, 1000).Data
	service.SetMailer(function(): (boolean, string?)
		error("boom")
	end)
	W.Step(A.ListingDurationSeconds + 10)
	local ok = pcall(service.Sweep)
	check("Sweep sobrevive a erro no processamento", ok)
	attach(server, env)
	W.Step(4000)
	service.Sweep()
	W.Step(5)
	check("depois do backoff o item volta por correio", #mailsOf(env, 9957) == 1)
	check("anúncio encerrado", service.ReadListing(listing.ListingId).Status == "Closed")
end

print(string.format("a2_auction: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a2_auction falhou")
end
