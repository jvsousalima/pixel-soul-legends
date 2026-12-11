--!strict
--[[
	Testes do Mailbox (Agente 1, Wave 4A) — rodar com: lune run tests/a1_mailbox.spec.luau
	Cobre: entrega online, offline drenada no login, idempotência de deliveryId, lotação sem perda, resgate com
	inventário cheio, TxId duplicado, anexos (Uid novo, flags preservadas) e poda/expiração no login.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local GearCatalog = require("../src/shared/Constants/GearCatalog")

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

local txCounter = 0
local function tx(): string
	txCounter += 1
	return string.format("tx-mail-%06d", txCounter)
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy: any = {}
	for key, entry in value do
		copy[key] = deepCopy(entry)
	end
	return copy
end

local function newBackend(): any
	local data: any = {}
	local backend: any = { Data = data, Name = "Fake" }
	function backend.Update(key: string, transform: (any) -> any): boolean
		if backend.Down then
			return false
		end
		local result = transform(deepCopy(data[key]))
		if result ~= nil then
			data[key] = deepCopy(result)
		end
		return true
	end
	function backend.Get(key: string): (boolean, any)
		if backend.Down then
			return false, nil
		end
		return true, deepCopy(data[key])
	end
	return backend
end

local function boot(backend: any): Server
	local server = Loader.boot()
	server.Services.EconomyService.SetMailInboxBackend(backend)
	return server
end

local function addPlayer(server: Server, userId: number): any
	local player = server.World.AddPlayer({ UserId = userId })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	server.World.Step(0.5)
	return player
end

local function profileOf(server: Server, player: any): any
	return server.Services.DataService.GetProfile(player)
end

local function claim(server: Server, player: any, mailId: string, txId: string?): any
	server.World.Step(2)
	return server.World.Invoke(player, "ClaimMail", { MailId = mailId, TxId = txId or tx() })
end

local function claimAll(server: Server, player: any): any
	server.World.Step(2)
	return server.World.Invoke(player, "ClaimAllMail", { TxId = tx() })
end

local function draft(gold: number): any
	return { Subject = "Teste", Body = "Corpo", Reward = { Gold = gold } }
end

local function firstHeroId(): string
	local id = next(HeroCatalog.ById)
	return id :: string
end

local function heroInstance(uid: string, soulbound: boolean): any
	return {
		Uid = uid,
		HeroId = firstHeroId(),
		Level = 7,
		Xp = 0,
		Awakened = false,
		Duplicates = 0,
		GearUids = { Weapon = "g99" },
		CrestUid = "c99",
		Locked = true,
		IsSoulbound = soulbound,
		IsPaidOrigin = true,
		Source = "Trade",
		AcquiredAt = 1,
		ResaleLockUntil = 1800999999,
	}
end

-- 1. Entrega online + resgate + TxId duplicado.
do
	local server = boot(newBackend())
	local player = addPlayer(server, 6001)
	local profile = profileOf(server, player)
	local eco = server.Services.EconomyService
	local ok, note = eco.DeliverMail(6001, draft(500))
	check("online entrega ok", ok == true and note == nil)
	check("online grava na caixa", #profile.Mailbox.Items == 1 and profile.Mailbox.Items[1].Claimed == false)
	check(
		"ExpiresAt padrao 30d",
		profile.Mailbox.Items[1].ExpiresAt - profile.Mailbox.Items[1].SentAt
			== GameConstants.Mailbox.DefaultExpirySeconds
	)
	local id = profile.Mailbox.Items[1].Id
	local goldBefore = profile.Currencies.Gold
	local sameTx = tx()
	local r1 = claim(server, player, id, sameTx)
	check("claim ok", r1.Ok == true and r1.Data.ClaimedIds[1] == id and #r1.Data.FailedIds == 0)
	check("ouro creditado", profile.Currencies.Gold == goldBefore + 500)
	check("item removido", #profile.Mailbox.Items == 0)
	local r2 = claim(server, player, id, sameTx)
	check("TxId duplicado devolve a mesma resposta", r2.Ok == true and r2.Data.ClaimedIds[1] == id)
	check("TxId duplicado nao concede 2x", profile.Currencies.Gold == goldBefore + 500)
	local r3 = claim(server, player, id, nil)
	check("novo TxId sobre item inexistente falha", r3.Ok == false)
	check(
		"rascunho invalido",
		select(1, eco.DeliverMail(6001, { Subject = "x", Body = "y", Reward = { Gold = -5 } })) == false
	)
	check(
		"GearIds na recompensa recusado",
		select(1, eco.DeliverMail(6001, { Subject = "x", Body = "y", Reward = { GearIds = { "a" } } })) == false
	)
end

-- 2/3. Offline drenada no login + idempotencia de deliveryId (inclusive entre sessoes).
do
	local backend = newBackend()
	local server = boot(backend)
	local eco = server.Services.EconomyService
	local ok, note = eco.DeliverMail(6002, draft(100))
	check("offline enfileira", ok == true and note == "Queued")
	local ok2 = eco.DeliverMailWithId(6002, draft(100), "fixed-delivery-1")
	local ok3, note3 = eco.DeliverMailWithId(6002, draft(100), "fixed-delivery-1")
	check("deliveryId repetido ok sem duplicar", ok2 == true and ok3 == true and note3 == "Queued")
	check("pendentes = 2", #backend.Data["u6002"].Pending == 2)
	local player = addPlayer(server, 6002)
	local profile = profileOf(server, player)
	check("drenada no login", #profile.Mailbox.Items == 2)
	check("Id da pendente comeca com d", string.sub(profile.Mailbox.Items[1].Id, 1, 1) == "d")
	server.World.Step(61)
	check("confirmada apos o atraso", #backend.Data["u6002"].Pending == 0)
	check("Done registra os ids", backend.Data["u6002"].Done["fixed-delivery-1"] ~= nil)
	server.World.RemovePlayer(player)
	server.World.Step(5)
	local okAgain = eco.DeliverMailWithId(6002, draft(100), "fixed-delivery-1")
	check("reenvio offline apos confirmar nao duplica", okAgain == true and #backend.Data["u6002"].Pending == 0)
	local again = addPlayer(server, 6002)
	profile = profileOf(server, again)
	check("relogin sem duplicar", #profile.Mailbox.Items == 2)
	-- Entrega nova para jogador online vai direto.
	local _, direct = eco.DeliverMail(6002, draft(5))
	check("online direto", direct == nil and #profile.Mailbox.Items == 3)
end

-- 4. Lotacao sem perda.
do
	local backend = newBackend()
	local server = boot(backend)
	local eco = server.Services.EconomyService
	local player = addPlayer(server, 6003)
	local profile = profileOf(server, player)
	for _ = 1, GameConstants.Mailbox.MaxItems do
		eco.DeliverMail(6003, draft(1))
	end
	check("caixa lotada", #profile.Mailbox.Items == GameConstants.Mailbox.MaxItems)
	local ok, note = eco.DeliverMail(6003, draft(777))
	check("lotada sinaliza e nao perde", ok == true and note == "MailboxFull")
	check("itens antigos preservados", #profile.Mailbox.Items == GameConstants.Mailbox.MaxItems)
	check("fica pendente", #backend.Data["u6003"].Pending == 1)
	server.World.Step(61)
	check("sem espaco continua pendente", #backend.Data["u6003"].Pending == 1 and #profile.Mailbox.Items == 100)
	local firstId = profile.Mailbox.Items[1].Id
	claim(server, player, firstId, nil)
	server.World.Step(61)
	check("drena quando abre espaco", #profile.Mailbox.Items == GameConstants.Mailbox.MaxItems)
	local last = profile.Mailbox.Items[#profile.Mailbox.Items]
	check("entrega pendente chegou", last.Reward.Gold == 777)
	local result = claimAll(server, player)
	check("claim all resgata tudo", result.Ok == true and #result.Data.ClaimedIds == GameConstants.Mailbox.MaxItems)
	check("caixa vazia", #profile.Mailbox.Items == 0)
end

-- 5. Anexos e inventario cheio.
do
	local server = boot(newBackend())
	local eco = server.Services.EconomyService
	local player = addPlayer(server, 6004)
	local profile = profileOf(server, player)
	local gearId = next(GearCatalog.ById) :: string
	local attached = heroInstance("h1", true)
	attached.Level = 13
	local gearAttached: any = {
		Uid = "g1",
		GearId = gearId,
		ReforgeLevel = 2,
		Rolls = {},
		EquippedTo = "h1",
		Locked = false,
		IsSoulbound = false,
		IsPaidOrigin = false,
		Source = "Raid",
		AcquiredAt = 1,
		ResaleLockUntil = 0,
	}
	local ok = eco.DeliverMail(6004, {
		Subject = "Anexo",
		Body = "x",
		Reward = { Gold = 10 },
		Attachments = { Heroes = { attached }, Gear = { gearAttached } },
	})
	check("anexos aceitos", ok == true)
	attached.Level = 99
	check("anexo foi clonado", profile.Mailbox.Items[1].Attachments.Heroes[1].Level == 13)
	check("anexo invalido recusado", select(
		1,
		eco.DeliverMail(6004, {
			Subject = "x",
			Body = "y",
			Reward = {},
			Attachments = { Heroes = { { Uid = "h", HeroId = "nao_existe", IsSoulbound = true } } },
		})
	) == false)
	local mailId = profile.Mailbox.Items[1].Id
	local saved = table.clone(profile.Inventory.Heroes)
	-- Enche o inventario de herois.
	for index = 1, GameConstants.Inventory.BaseHeroCapacity do
		profile.Inventory.Heroes["fill" .. index] = heroInstance("fill" .. index, false)
	end
	local gold = profile.Currencies.Gold
	local full = claim(server, player, mailId, nil)
	check(
		"inventario cheio: FailedIds",
		full.Ok == true and full.Data.FailedIds[1] == mailId and #full.Data.ClaimedIds == 0
	)
	check("item fica na caixa", #profile.Mailbox.Items == 1 and profile.Mailbox.Items[1].Claimed == false)
	check("nada aplicado parcialmente", profile.Currencies.Gold == gold and next(profile.Inventory.Gear) == nil)
	for index = 1, 5 do
		profile.Inventory.Heroes["fill" .. index] = nil
	end
	local good = claim(server, player, mailId, nil)
	check("cabe agora", good.Ok == true and good.Data.ClaimedIds[1] == mailId)
	local newHero: any = nil
	for uid, hero in profile.Inventory.Heroes do
		if hero.Level == 13 then
			newHero = hero
			check("Uid reatribuido", uid ~= "h1" and hero.Uid == uid)
		end
	end
	check("flags preservadas", newHero ~= nil and newHero.IsSoulbound == true and newHero.IsPaidOrigin == true)
	check("ResaleLock preservado", newHero ~= nil and newHero.ResaleLockUntil == 1800999999)
	check("equip limpo", newHero ~= nil and next(newHero.GearUids) == nil and newHero.CrestUid == nil)
	local gearCount = 0
	for _, gear in profile.Inventory.Gear do
		gearCount += 1
		check("gear sem EquippedTo", gear.EquippedTo == nil and gear.ReforgeLevel == 2)
	end
	check("gear reinserido", gearCount == 1)
	check("caixa limpa apos resgate", #profile.Mailbox.Items == 0)
	local _ = saved
end

-- 6. Expiracao/poda no login.
do
	local backend = newBackend()
	local server = boot(backend)
	local eco = server.Services.EconomyService
	local player = addPlayer(server, 6005)
	local profile = profileOf(server, player)
	eco.DeliverMail(6005, { Subject = "curto", Body = "x", Reward = { Gold = 1 }, ExpiresInSeconds = 100 })
	eco.DeliverMail(6005, {
		Subject = "anexo",
		Body = "x",
		Reward = {},
		ExpiresInSeconds = 100,
		Attachments = { Heroes = { heroInstance("h5", false) } },
	})
	eco.DeliverMail(6005, { Subject = "longo", Body = "x", Reward = { Gold = 1 } })
	check("3 correios", #profile.Mailbox.Items == 3)
	server.World.Step(150)
	local expired = claim(server, player, profile.Mailbox.Items[1].Id, nil)
	check("resgate de expirado sem anexo falha", expired.Ok == false and expired.Error == "Expired")
	local all = claimAll(server, player)
	check("claim all pula expirado sem anexo", all.Ok == true and #all.Data.ClaimedIds == 2)
	-- Reinsere um expirado sem anexo e um com anexo, depois relogin: poda so remove o sem anexo.
	table.insert(profile.Mailbox.Items, {
		Id = "m900",
		Subject = "x",
		Body = "y",
		Reward = { Gold = 1 },
		SentAt = 1,
		ExpiresAt = 2,
		Claimed = false,
	})
	table.insert(profile.Mailbox.Items, {
		Id = "m901",
		Subject = "x",
		Body = "y",
		Reward = {},
		Attachments = { Heroes = { heroInstance("h6", false) } },
		SentAt = 1,
		ExpiresAt = 2,
		Claimed = false,
	})
	table.insert(profile.Mailbox.Items, {
		Id = "m902",
		Subject = "x",
		Body = "y",
		Reward = {},
		SentAt = 1,
		ExpiresAt = 0,
		Claimed = true,
	})
	table.insert(profile.Mailbox.Items, {
		Id = "m903",
		Subject = "x",
		Body = "y",
		Reward = { Gold = 1 },
		SentAt = 1,
		ExpiresAt = 0,
		Claimed = false,
	})
	server.World.RemovePlayer(player)
	for _ = 1, 30 do
		server.World.Step(0.5)
	end
	local again = addPlayer(server, 6005)
	local reloaded = profileOf(server, again)
	local ids: { [string]: boolean } = {}
	for _, item in reloaded.Mailbox.Items do
		ids[item.Id] = true
	end
	check("poda remove expirado sem anexo e resgatado", not ids["m900"] and not ids["m902"])
	check("poda mantem anexo e nao vencido", ids["m901"] == true and ids["m903"] == true)
end

-- 7. C1/A1: DeliverMailWithId online passa pela caixa pendente, dedupe persistente no perfil, ACK que falha.
do
	local backend = newBackend()
	local server = boot(backend)
	local eco = server.Services.EconomyService
	local player = addPlayer(server, 6006)
	local profile = profileOf(server, player)
	local ok1, note1 = eco.DeliverMailWithId(6006, draft(40), "online-id-1")
	check("WithId online entregue", ok1 == true and note1 == nil and #profile.Mailbox.Items == 1)
	check("WithId passou pela pendente", backend.Data["u6006"] ~= nil)
	check(
		"AppliedIds persistido",
		profile.Mailbox.AppliedIds ~= nil and profile.Mailbox.AppliedIds["online-id-1"] ~= nil
	)
	local ok2 = eco.DeliverMailWithId(6006, draft(40), "online-id-1")
	check("repetir id online nao duplica", ok2 == true and #profile.Mailbox.Items == 1)
	claim(server, player, profile.Mailbox.Items[1].Id, nil)
	check("resgatado", #profile.Mailbox.Items == 0)
	eco.DeliverMailWithId(6006, draft(40), "online-id-1")
	check("repetir apos resgate nao recria", #profile.Mailbox.Items == 0)
	-- ACK falha no logout: relogin nao reaplica (AppliedIds do perfil).
	eco.DeliverMailWithId(6006, draft(7), "online-id-2")
	claim(server, player, profile.Mailbox.Items[1].Id, nil)
	backend.Down = true
	server.World.RemovePlayer(player)
	for _ = 1, 30 do
		server.World.Step(0.5)
	end
	backend.Down = false
	local again = addPlayer(server, 6006)
	local reloaded = profileOf(server, again)
	server.World.Step(125)
	check("ACK falho nao duplica no relogin", #reloaded.Mailbox.Items == 0)
	check("pendente confirmada depois", #backend.Data["u6006"].Pending == 0)
end

-- 8. M6: validade longa e clamp de 365 dias.
do
	local server = boot(newBackend())
	local eco = server.Services.EconomyService
	local player = addPlayer(server, 6007)
	local profile = profileOf(server, player)
	eco.DeliverMail(
		6007,
		{ Subject = "venda", Body = "x", Reward = { MarketShards = 50 }, ExpiresInSeconds = 200 * 86400 }
	)
	eco.DeliverMail(
		6007,
		{ Subject = "venda", Body = "x", Reward = { MarketShards = 50 }, ExpiresInSeconds = 900 * 86400 }
	)
	local first, second = profile.Mailbox.Items[1], profile.Mailbox.Items[2]
	check("validade de 200d respeitada", first.ExpiresAt - first.SentAt == 200 * 86400)
	check("validade limitada a 365d", second.ExpiresAt - second.SentAt == 365 * 86400)
end

-- 9. B5: excesso acima de MaxBalance nao consome o correio.
do
	local server = boot(newBackend())
	local eco = server.Services.EconomyService
	local player = addPlayer(server, 6008)
	local profile = profileOf(server, player)
	local maxGold = GameConstants.Currency.Rules.Gold.MaxBalance
	profile.Currencies.Gold = maxGold - 5
	eco.DeliverMail(6008, draft(100))
	local id = profile.Mailbox.Items[1].Id
	local blocked = claim(server, player, id, nil)
	check(
		"saldo cheio: FailedIds",
		blocked.Ok == true and blocked.Data.FailedIds[1] == id and #blocked.Data.ClaimedIds == 0
	)
	check("correio mantido e saldo intacto", #profile.Mailbox.Items == 1 and profile.Currencies.Gold == maxGold - 5)
	local all = claimAll(server, player)
	check("claim all tambem falha sem consumir", #all.Data.FailedIds == 1 and #profile.Mailbox.Items == 1)
	profile.Currencies.Gold = 0
	local good = claim(server, player, id, nil)
	check("resgata com espaco", good.Data.ClaimedIds[1] == id and profile.Currencies.Gold == 100)
end

print(string.format("a1_mailbox: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("a1_mailbox falhou")
end
