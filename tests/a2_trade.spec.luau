--!strict
--[[
	Testes do Trading direto (Agente 2, Wave 4B) — rodar com: lune run tests/a2_trade.spec.luau

	Cobre: fluxo completo e atômico (itens com rolls preservados, MarketShards, auditoria), countdown que reseta,
	Trust Gate dos dois lados, Soulbound/PaidOrigin x Policy do receptor/ResaleLock/equipado/time/Locked/posse alheia,
	desconexão no meio, convites cruzados e lock ocupado (sem deadlock), inventário cheio do receptor, alerta de
	disparidade, expiração do convite, teto da auditoria e fallback de auditoria só no Studio.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")

local T = GameConstants.Trade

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

local function boot(): Server
	local server = Loader.boot()
	local module = server.Require("Systems/TradeService")
	module.Init()
	module.Start()
	server.Services.TradeService = module
	local store: any = {}
	local backend: any = { Name = "Fake", Data = store }
	function backend.Update(key: string, transform: (any) -> any): boolean
		local result = transform(store[key])
		if result ~= nil then
			store[key] = result
		end
		return true
	end
	function backend.Get(key: string): (boolean, any)
		return true, store[key]
	end
	function backend.Remove(key: string): boolean
		store[key] = nil
		return true
	end
	module.SetAuditBackend(backend)
	server.Audit = backend
	return server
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
	profile.Currencies.MarketShards = 1000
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
		Awakened = false,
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

local function givePet(server: Server, player: any, petId: string, extra: any?): string
	local profile = profileOf(server, player)
	local uid = server.Services.DataService.NewUid(profile, "p")
	local pet: any = {
		Uid = uid,
		PetId = petId,
		Level = 3,
		IsShiny = true,
		Locked = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		Source = "Gacha",
		AcquiredAt = 100,
		ResaleLockUntil = 0,
	}
	for key, value in extra or {} do
		pet[key] = value
	end
	profile.Inventory.Pets[uid] = pet
	return uid
end

local function giveGear(server: Server, player: any, extra: any?): string
	local profile = profileOf(server, player)
	local uid = server.Services.DataService.NewUid(profile, "g")
	local gear: any = {
		Uid = uid,
		GearId = "ironbark_hauberk",
		ReforgeLevel = 2,
		Rolls = { { Stat = "Atk", Percent = 7 }, { Stat = "Hp", Percent = 11 } },
		EquippedTo = nil,
		Locked = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		Source = "Raid",
		AcquiredAt = 100,
		ResaleLockUntil = 0,
	}
	for key, value in extra or {} do
		gear[key] = value
	end
	profile.Inventory.Gear[uid] = gear
	return uid
end

local function invoke(server: Server, player: any, name: string, payload: any): any
	server.World.Step(0.4)
	return server.World.Invoke(player, name, payload)
end

local function request(server: Server, a: any, b: any): any
	return invoke(server, a, "RequestTrade", { UserId = b.UserId })
end

-- Abre uma troca A->B já aceita. Retorna o TradeId.
local function open(server: Server, a: any, b: any): string
	local response = request(server, a, b)
	assert(response.Ok, "RequestTrade falhou: " .. tostring(response.Message))
	local tradeId = response.Data.TradeId
	local accept = invoke(server, b, "RespondTrade", { TradeId = tradeId, Accept = true })
	assert(accept.Ok, "RespondTrade falhou")
	return tradeId
end

local function offer(server: Server, player: any, tradeId: string, items: any, shards: number): any
	return invoke(server, player, "SetTradeOffer", { TradeId = tradeId, Items = items, MarketShards = shards })
end

local function confirm(server: Server, player: any, tradeId: string, value: boolean): any
	return invoke(server, player, "ConfirmTrade", { TradeId = tradeId, Confirmed = value })
end

local function countOf(map: any): number
	local count = 0
	for _ in map do
		count += 1
	end
	return count
end

local function lastView(server: Server, player: any): any
	local list = server.World.SentTo(player, "TradeUpdate")
	return list[#list]
end

-- =====================================================================
-- 1) Fluxo completo e atômico
-- =====================================================================
do
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9101)
	local b = addPlayer(server, 9102)
	local heroUid = giveHero(server, a, "cinder_apprentice", { Awakened = true, Level = 22, AcquiredAt = 555 })
	local gearUid = giveGear(server, a)
	local petUid = givePet(server, b, "lumen_moth")

	local requestResponse = request(server, a, b)
	check("convite criado", requestResponse.Ok and requestResponse.Data.State == "Pending")
	local notices = W.SentTo(b, "TradeRequestReceived")
	check("alvo recebeu o convite", #notices == 1 and notices[1].FromUserId == 9101)
	local tradeId = requestResponse.Data.TradeId
	check(
		"A não pode aceitar o próprio convite",
		not invoke(server, a, "RespondTrade", { TradeId = tradeId, Accept = true }).Ok
	)
	local second = request(server, b, a)
	check("segunda troca do par é recusada", not second.Ok and second.Error == "Busy")
	local accept = invoke(server, b, "RespondTrade", { TradeId = tradeId, Accept = true })
	check("alvo aceitou", accept.Ok and accept.Data.State == "Open")

	local setA = offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid }, { Kind = "Gear", Uid = gearUid } }, 100)
	check(
		"A ofereceu 2 itens + 100 shards",
		setA.Ok and #setA.Data.Mine.Items == 2 and setA.Data.Mine.MarketShards == 100
	)
	local setB = offer(server, b, tradeId, { { Kind = "Pet", Uid = petUid } }, 0)
	check("B ofereceu o pet", setB.Ok and #setB.Data.Theirs.Items == 2)

	local goldBefore = profileOf(server, a).Currencies.Gold
	check("A confirma", confirm(server, a, tradeId, true).Ok)
	local both = confirm(server, b, tradeId, true)
	check(
		"ambos confirmados inicia o countdown",
		both.Ok and both.Data.State == "Countdown" and both.Data.CountdownEndsAt > 0
	)
	check("nada muda durante o countdown", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	W.Step(T.CountdownSeconds + 1)

	local profileA = profileOf(server, a)
	local profileB = profileOf(server, b)
	check("A perdeu os itens", profileA.Inventory.Heroes[heroUid] == nil and profileA.Inventory.Gear[gearUid] == nil)
	check("A recebeu o pet", countOf(profileA.Inventory.Pets) == 1)
	check("B recebeu herói e gear", countOf(profileB.Inventory.Heroes) >= 1 and countOf(profileB.Inventory.Gear) == 1)
	local movedHero: any = nil
	for _, hero in profileB.Inventory.Heroes do
		if hero.HeroId == "cinder_apprentice" and hero.Level == 22 then
			movedHero = hero
		end
	end
	check(
		"herói preservou Awakened/Level/AcquiredAt e ganhou Source Trade",
		movedHero ~= nil and movedHero.Awakened == true and movedHero.AcquiredAt == 555 and movedHero.Source == "Trade"
	)
	local movedGear: any = nil
	for _, gear in profileB.Inventory.Gear do
		movedGear = gear
	end
	check(
		"gear preservou rolls e reforge",
		movedGear ~= nil
			and movedGear.ReforgeLevel == 2
			and #movedGear.Rolls == 2
			and movedGear.Rolls[1].Percent == 7
			and movedGear.EquippedTo == nil
	)
	local movedPet: any = nil
	for _, pet in profileA.Inventory.Pets do
		movedPet = pet
	end
	check("pet shiny preservado", movedPet ~= nil and movedPet.IsShiny == true and movedPet.Source == "Trade")
	check("MarketShards trocadas", profileA.Currencies.MarketShards == 900 and profileB.Currencies.MarketShards == 1100)
	check("outras moedas intactas", profileA.Currencies.Gold == goldBefore)
	check("estado Done enviado a ambos", lastView(server, a).State == "Done" and lastView(server, b).State == "Done")
	check("troca encerrada: novo convite possível", request(server, a, b).Ok)
	local auditA = server.Services.TradeService.GetAudit(9101)
	local auditB = server.Services.TradeService.GetAudit(9102)
	check(
		"auditoria persistida para os dois (só UserIds)",
		#auditA == 1
			and #auditB == 1
			and auditA[1].With == 9102
			and auditB[1].With == 9101
			and auditA[1].ShardsGave == 100
	)
	check("auditoria sem nome", auditA[1].Name == nil and auditA[1].SellerName == nil)
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 2) Countdown reseta se a oferta muda
-- =====================================================================
do
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9201)
	local b = addPlayer(server, 9202)
	local heroUid = giveHero(server, a, "cinder_apprentice")
	local gearUid = giveGear(server, a)
	local tradeId = open(server, a, b)
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 0)
	offer(server, b, tradeId, {}, 10)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(3)
	local changed = offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid }, { Kind = "Gear", Uid = gearUid } }, 0)
	check("oferta alterada volta a Open sem confirmações", changed.Ok and changed.Data.State == "Open")
	check("confirmações zeradas", changed.Data.Mine.Confirmed == false and changed.Data.Theirs.Confirmed == false)
	check("countdown zerado", changed.Data.CountdownEndsAt == 0)
	W.Step(T.CountdownSeconds + 2)
	check("troca antiga NÃO executa", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	-- Mesma oferta reenviada não reseta.
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(2)
	local same = offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid }, { Kind = "Gear", Uid = gearUid } }, 0)
	check("oferta idêntica não reseta", same.Ok and same.Data.State == "Countdown")
	-- Desconfirmar durante o countdown também cancela a contagem.
	local unconfirm = confirm(server, b, tradeId, false)
	check("desconfirmar volta a Open", unconfirm.Ok and unconfirm.Data.State == "Open")
	W.Step(T.CountdownSeconds + 2)
	check("sem execução após desconfirmar", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(T.CountdownSeconds + 1)
	check("reconfirmando, executa no fim do novo countdown", profileOf(server, a).Inventory.Heroes[heroUid] == nil)
	check("shards de B chegaram a A", profileOf(server, a).Currencies.MarketShards == 1010)
end

-- =====================================================================
-- 3) Trust Gate dos dois lados e perda do requisito no meio
-- =====================================================================
do
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9301)
	local b = addPlayer(server, 9302, false)
	local c = addPlayer(server, 9303, false)
	local denied = request(server, a, b)
	local missing = invoke(server, a, "RequestTrade", { UserId = 123456789 })
	check(
		"alvo sem Trust Gate: recusado com resposta GENÉRICA (igual a alvo inexistente)",
		not denied.Ok and denied.Error == missing.Error and denied.Message == missing.Message
	)
	local deniedSelf = request(server, c, a)
	check("solicitante sem Trust Gate: recusado", not deniedSelf.Ok and deniedSelf.Error == "RequirementNotMet")
	check("sem troca criada", server.Services.TradeService.GetTradeOf(a) == nil)
	-- Caminho alternativo (Nv.40 + Cap.8 + 10h) conta como liberado.
	local profileB = profileOf(server, b)
	profileB.Account.Level = 40
	profileB.Account.HighestChapterCleared = 8
	profileB.Account.ActivePlaySeconds = 10 * 3600
	check("caminho alternativo libera", request(server, a, b).Ok)
	local tradeId = server.Services.TradeService.GetTradeOf(a).TradeId
	invoke(server, b, "RespondTrade", { TradeId = tradeId, Accept = true })
	local heroUid = giveHero(server, a, "cinder_apprentice")
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 0)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(2)
	profileB.Account.Level = 5 -- perde o requisito durante o countdown
	W.Step(T.CountdownSeconds)
	check("perdeu o gate no meio: nada muda", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	check("troca cancelada", lastView(server, a).State == "Cancelled")
end

-- =====================================================================
-- 4) Itens bloqueados e posse
-- =====================================================================
do
	local server = boot()
	local a = addPlayer(server, 9401)
	local b = addPlayer(server, 9402)
	local restricted = addPlayer(server, 9403, true, true)
	check(
		"policy do receptor restrita resolvida",
		server.Services.ComplianceService.GetPolicy(restricted).IsPaidItemTradingAllowed == false
	)
	local soul = giveHero(server, a, "cinder_apprentice", { IsSoulbound = true })
	local paid = giveHero(server, a, "cinder_apprentice", { IsPaidOrigin = true })
	local locked = giveHero(server, a, "cinder_apprentice", { Locked = true })
	local resale = giveHero(server, a, "cinder_apprentice", { ResaleLockUntil = server.World.os.time() + 3600 })
	local teamed = giveHero(server, a, "cinder_apprentice")
	profileOf(server, a).Team.HeroUids[1] = teamed
	local equippedGear = giveGear(server, a, { EquippedTo = teamed })
	local foreign = ""
	for _ = 1, 30 do
		foreign = giveHero(server, b, "cinder_apprentice") -- Uid alto: não colide com nenhum Uid de A
	end
	local good = giveHero(server, a, "cinder_apprentice")
	local tradeId = open(server, a, b)
	local function blocked(kind: string, uid: string): any
		return offer(server, a, tradeId, { { Kind = kind, Uid = uid } }, 0)
	end
	check("Soulbound bloqueado", not blocked("Hero", soul).Ok)
	check("Locked bloqueado", not blocked("Hero", locked).Ok)
	check("ResaleLock bloqueado", not blocked("Hero", resale).Ok)
	check("herói no time bloqueado", not blocked("Hero", teamed).Ok)
	check("gear equipado bloqueado", not blocked("Gear", equippedGear).Ok)
	local foreignResponse = blocked("Hero", foreign)
	check("item de outro jogador: NotFound", not foreignResponse.Ok and foreignResponse.Error == "NotFound")
	check("origem paga com receptor sem policy ainda negocia (receptor irrestrito)", blocked("Hero", paid).Ok)
	check("item bom passa", blocked("Hero", good).Ok)
	check(
		"sem itens no estado ao falhar: oferta anterior mantida",
		#server.Services.TradeService.GetTradeOf(a).Mine.Items == 1
	)
	check("excesso de shards recusado", offer(server, a, tradeId, {}, 5000).Error == "InsufficientFunds")
	check(
		"risco registrado nas tentativas inválidas",
		profileOf(server, a).Trust.RiskScore > 0 or #profileOf(server, a).Trust.Flags > 0
	)
	-- Receptor restrito x origem paga.
	server.Services.TradeService.GetTradeOf(a)
	invoke(server, a, "CancelTrade", { TradeId = tradeId })
	local tradeRestricted = open(server, a, restricted)
	local blockedPaid = offer(server, a, tradeRestricted, { { Kind = "Hero", Uid = paid } }, 0)
	check("origem paga bloqueada quando o RECEPTOR é restrito", not blockedPaid.Ok)
	local restrictedPaid = giveHero(server, restricted, "cinder_apprentice", { IsPaidOrigin = true })
	local blockedOwn = invoke(server, restricted, "SetTradeOffer", {
		TradeId = tradeRestricted,
		Items = { { Kind = "Hero", Uid = restrictedPaid } },
		MarketShards = 0,
	})
	check("origem paga bloqueada quando o DONO é restrito", not blockedOwn.Ok)
	check("item comum passa com restrito", offer(server, a, tradeRestricted, { { Kind = "Hero", Uid = good } }, 0).Ok)
end

-- =====================================================================
-- 5) Desconexão no meio e estado inválido
-- =====================================================================
do
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9501)
	local b = addPlayer(server, 9502)
	local heroUid = giveHero(server, a, "cinder_apprentice")
	local tradeId = open(server, a, b)
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 50)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(2)
	W.RemovePlayer(b)
	W.Step(T.CountdownSeconds + 1)
	check("desconexão cancela sem mutar", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	check("shards intactas", profileOf(server, a).Currencies.MarketShards == 1000)
	check("A foi avisado do cancelamento", lastView(server, a).State == "Cancelled")
	check("A pode abrir nova troca", server.Services.TradeService.GetTradeOf(a) == nil)

	local c = addPlayer(server, 9503)
	local noState = invoke(server, a, "ConfirmTrade", { TradeId = "T9501-999", Confirmed = true })
	check("confirmar troca inexistente: NotFound", not noState.Ok and noState.Error == "NotFound")
	local tradeId2 = request(server, a, c).Data.TradeId
	local early = confirm(server, a, tradeId2, true)
	check("confirmar convite Pending: InvalidState", not early.Ok and early.Error == "InvalidState")
	local stranger = addPlayer(server, 9504)
	local foreignTrade = invoke(server, stranger, "SetTradeOffer", { TradeId = tradeId2, Items = {}, MarketShards = 0 })
	check("trade alheia: NotFound", not foreignTrade.Ok and foreignTrade.Error == "NotFound")
	check(
		"troca vazia não pode ser confirmada",
		(function()
			invoke(server, c, "RespondTrade", { TradeId = tradeId2, Accept = true })
			return not confirm(server, a, tradeId2, true).Ok
		end)()
	)
	-- Convite expira.
	local d = addPlayer(server, 9505)
	local e = addPlayer(server, 9506)
	local pending = request(server, d, e)
	W.Step(T.RequestExpirySeconds + 1)
	check(
		"convite expira",
		pending.Ok and lastView(server, d).State == "Cancelled" and server.Services.TradeService.GetTradeOf(e) == nil
	)
	-- Recusa.
	local f = addPlayer(server, 9507)
	local g = addPlayer(server, 9508)
	local tradeId3 = request(server, f, g).Data.TradeId
	local decline = invoke(server, g, "RespondTrade", { TradeId = tradeId3, Accept = false })
	check(
		"recusa devolve nil e cancela",
		decline.Ok and decline.Data == nil and lastView(server, f).State == "Cancelled"
	)
end

-- =====================================================================
-- 6) Convites cruzados e lock ocupado: sem deadlock
-- =====================================================================
do
	local server = boot()
	local W = server.World
	local lockService = server.Services.PlayerLockService
	local a = addPlayer(server, 9601)
	local b = addPlayer(server, 9602)
	local heroUid = giveHero(server, a, "cinder_apprentice")
	local petUid = givePet(server, b, "lumen_moth")
	W.Step(2)
	local results: { any } = {}
	W.task.spawn(function()
		results[1] = W.Invoke(a, "RequestTrade", { UserId = 9602 })
	end)
	W.task.spawn(function()
		results[2] = W.Invoke(b, "RequestTrade", { UserId = 9601 })
	end)
	W.Step(1)
	local okCount = 0
	for _, result in results do
		if result.Ok then
			okCount += 1
		end
	end
	check("convites cruzados: exatamente um vence", okCount == 1)
	local view = server.Services.TradeService.GetTradeOf(a)
	check("A e B na mesma troca", view ~= nil and server.Services.TradeService.GetTradeOf(b).TradeId == view.TradeId)
	local tradeId = view.TradeId
	local starter = if view.Mine.UserId == 9601 then a else b
	local responder = if starter == a then b else a
	invoke(server, responder, "RespondTrade", { TradeId = tradeId, Accept = true })
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 0)
	offer(server, b, tradeId, { { Kind = "Pet", Uid = petUid } }, 0)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	-- O lock de B fica ocupado por outra ação durante 2 s do countdown: a troca espera e conclui, sem travar.
	W.task.spawn(function()
		lockService.RunLocked(b, function()
			W.task.wait(7)
			return { Ok = true, Data = true }
		end)
	end)
	W.Step(T.CountdownSeconds + 1)
	check("lock ocupado: ainda não executou", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	W.Step(5)
	check("lock liberado: troca concluída", profileOf(server, a).Inventory.Heroes[heroUid] == nil)
	check("locks livres no final", not lockService.IsLocked(a) and not lockService.IsLocked(b))
	check("sem erros em threads", #W.Errors == 0)
end

-- =====================================================================
-- 7) Inventário cheio do receptor, disparidade e auditoria
-- =====================================================================
do
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9701)
	local b = addPlayer(server, 9702)
	local heroUid = giveHero(server, a, "cinder_apprentice")
	local profileB = profileOf(server, b)
	profileB.Inventory.Heroes = {} -- sem os heróis iniciais: lota exatamente a capacidade
	profileB.Team.HeroUids = { "", "", "", "" }
	local lastB = ""
	for _ = 1, GameConstants.Inventory.BaseHeroCapacity do
		lastB = giveHero(server, b, "cinder_apprentice")
	end
	local tradeId = open(server, a, b)
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 25)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(T.CountdownSeconds + 1)
	check("receptor lotado: cancelado sem mutar", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	check(
		"shards intactas",
		profileOf(server, a).Currencies.MarketShards == 1000 and profileB.Currencies.MarketShards == 1000
	)
	check("motivo informado", lastView(server, a).State == "Cancelled" and lastView(server, a).CancelReason ~= "")

	-- Troca 1:1 do mesmo tipo com receptor lotado funciona (sai um, entra um).
	local swapB = lastB
	profileB.Team.HeroUids[1] = ""
	local countBefore = countOf(profileB.Inventory.Heroes)
	local tradeId2 = open(server, a, b)
	offer(server, a, tradeId2, { { Kind = "Hero", Uid = heroUid } }, 0)
	offer(server, b, tradeId2, { { Kind = "Hero", Uid = swapB } }, 0)
	confirm(server, a, tradeId2, true)
	confirm(server, b, tradeId2, true)
	W.Step(T.CountdownSeconds + 1)
	check(
		"troca 1:1 com receptor lotado conclui",
		profileOf(server, a).Inventory.Heroes[heroUid] == nil and countOf(profileB.Inventory.Heroes) == countBefore
	)
end

do
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9801)
	local b = addPlayer(server, 9802)
	local petDivine = givePet(server, a, "orrery_fox")
	local common = ""
	for _ = 1, 20 do
		common = givePet(server, b, "ember_wisp") -- Uid alto: não colide com os de A
	end
	local rare = givePet(server, b, "lumen_moth")
	local tradeId = open(server, a, b)
	local first = offer(server, a, tradeId, { { Kind = "Pet", Uid = petDivine } }, 0)
	check("a oferta unilateral avisa disparidade", first.Ok and first.Data.DisparityWarning == true)
	local fair = offer(server, b, tradeId, { { Kind = "Pet", Uid = rare } }, 0)
	check("Divine x Rare ainda avisa (>= 5x)", fair.Data.DisparityWarning == true)
	local balanced = offer(server, a, tradeId, { { Kind = "Pet", Uid = common } }, 20)
	check("item de outro jogador: recusado (e sem alerta falso)", not balanced.Ok)
	local ok2 = offer(server, a, tradeId, {}, 30)
	check("30 shards x Rare(25): sem alerta", ok2.Ok and ok2.Data.DisparityWarning == false)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(T.CountdownSeconds + 1)
	check(
		"disparidade só avisa: trade conclui",
		profileOf(server, a).Inventory.Pets[rare] == nil and countOf(profileOf(server, a).Inventory.Pets) == 2
	)
	-- Teto da auditoria.
	local store = server.Audit
	local seeded: { any } = {}
	for index = 1, T.MaxAuditEntries do
		table.insert(seeded, { Id = "old" .. index, At = index })
	end
	store.Data["u9801"] = seeded
	local c = addPlayer(server, 9803)
	local tradeId2 = open(server, a, c)
	offer(server, a, tradeId2, {}, 5)
	confirm(server, a, tradeId2, true)
	confirm(server, c, tradeId2, true)
	W.Step(T.CountdownSeconds + 1)
	local audit = server.Services.TradeService.GetAudit(9801)
	check(
		"auditoria respeita MaxAuditEntries",
		#audit == T.MaxAuditEntries and audit[#audit].With == 9803 and audit[1].Id == "old2"
	)
end

-- =====================================================================
-- 9) Correções do QA: bait-and-switch, trava de revenda, teto diário, máscara
-- =====================================================================
do
	-- A2: item muda depois de ofertado.
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9901)
	local b = addPlayer(server, 9902)
	local heroUid = giveHero(server, a, "cinder_apprentice")
	local tradeId = open(server, a, b)
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 0)
	profileOf(server, a).Inventory.Heroes[heroUid].Level = 99 -- mudou entre ofertar e confirmar
	local rejected = confirm(server, b, tradeId, true)
	check("confirmar com item alterado: recusado", not rejected.Ok and rejected.Error == "InvalidState")
	check("confirmações zeradas após a mudança", server.Services.TradeService.GetTradeOf(a).Mine.Confirmed == false)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(2)
	profileOf(server, a).Inventory.Heroes[heroUid].Awakened = true -- troca de isca DURANTE o countdown
	W.Step(T.CountdownSeconds + 1)
	check("item alterado no countdown: nada muda", profileOf(server, a).Inventory.Heroes[heroUid] ~= nil)
	check(
		"troca cancelada com motivo",
		lastView(server, a).State == "Cancelled" and lastView(server, a).CancelReason ~= ""
	)
end

do
	-- M3: item recebido por troca fica travado 24 h; B2: motivo bloqueado mascarado ao outro lado.
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9911)
	local b = addPlayer(server, 9912)
	local heroUid = giveHero(server, a, "cinder_apprentice")
	local tradeId = open(server, a, b)
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 0)
	profileOf(server, a).Inventory.Heroes[heroUid].Locked = true
	local viewB = server.Services.TradeService.GetTradeOf(b)
	local viewA = server.Services.TradeService.GetTradeOf(a)
	check(
		"lado de fora vê só 'indisponível'",
		viewB.Theirs.Items[1].Tradable == false and viewB.Theirs.Items[1].BlockedReason == "indisponível"
	)
	check(
		"dono vê o motivo real",
		viewA.Mine.Items[1].BlockedReason ~= "" and viewA.Mine.Items[1].BlockedReason ~= "indisponível"
	)
	profileOf(server, a).Inventory.Heroes[heroUid].Locked = false
	offer(server, a, tradeId, { { Kind = "Hero", Uid = heroUid } }, 0)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(T.CountdownSeconds + 1)
	local received: any = nil
	local receivedUid = ""
	for uid, hero in profileOf(server, b).Inventory.Heroes do
		if hero.Source == "Trade" then
			received = hero
			receivedUid = uid
		end
	end
	check(
		"recebido por troca ganha trava de revenda de 24 h",
		received ~= nil and received.ResaleLockUntil >= W.os.time() + GameConstants.Auction.ResaleCooldownSeconds - 5
	)
	local c = addPlayer(server, 9913)
	local tradeId2 = open(server, b, c)
	check(
		"não repassa na hora (anti-flip)",
		not offer(server, b, tradeId2, { { Kind = "Hero", Uid = receivedUid } }, 0).Ok
	)
	W.Step(GameConstants.Auction.ResaleCooldownSeconds + 10)
	check("depois de 24 h pode repassar", offer(server, b, tradeId2, { { Kind = "Hero", Uid = receivedUid } }, 0).Ok)
end

do
	-- M3: teto diário de MarketShards enviadas.
	local server = boot()
	local W = server.World
	local a = addPlayer(server, 9921)
	local b = addPlayer(server, 9922)
	profileOf(server, a).Currencies.MarketShards = 100000
	server.Audit.Data["d9921"] = { Day = W.os.time() // 86400, Sent = 49900 }
	local tradeId = open(server, a, b)
	local over = offer(server, a, tradeId, {}, 200)
	check("acima do teto diário: recusado", not over.Ok and over.Error == "InvalidState")
	check("no limite exato passa", offer(server, a, tradeId, {}, 100).Ok)
	confirm(server, a, tradeId, true)
	confirm(server, b, tradeId, true)
	W.Step(T.CountdownSeconds + 1)
	check("troca de 100 concluiu", profileOf(server, b).Currencies.MarketShards == 1100)
	check("total enviado persistido", server.Audit.Data["d9921"].Sent == 50000)
	local tradeId2 = open(server, a, b)
	check("teto esgotado: nem 1 shard", not offer(server, a, tradeId2, {}, 1).Ok)
	check("receber continua livre", offer(server, b, tradeId2, {}, 5).Ok)
end

-- =====================================================================
-- 8) Fallback de auditoria: memória só no Studio
-- =====================================================================
do
	local server = boot()
	local module = server.Services.TradeService
	module.SetAuditBackend(nil)
	local name: string? = nil
	server.World.task.spawn(function()
		name = module.GetAuditBackendName()
	end)
	server.World.Step(10)
	check("produção sem DataStore: auditoria indisponível (nunca memória)", name == "Unavailable")
	module.SetAuditBackend(nil)
	server.World.game:GetService("RunService").IsStudio = function(_self: any): boolean
		return true
	end
	local studioName: string? = nil
	server.World.task.spawn(function()
		studioName = module.GetAuditBackendName()
	end)
	server.World.Step(5)
	check("Studio: auditoria em memória", studioName == "Memory")
end

print(string.format("a2_trade: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a2_trade falhou")
end
