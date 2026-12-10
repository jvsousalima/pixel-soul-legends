--!strict
--[[
	Testes do Agente 1 (rodar com: lune run tests/a1_core.spec.luau).
	Cobrem módulos puros: Trove e MonetizationCatalog.
]]

local Trove = require("../src/shared/Modules/Trove")
local MonetizationCatalog = require("../src/shared/Constants/MonetizationCatalog")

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

-- Trove: LIFO, reuso, tabelas com Destroy, Remove, Extend e erro isolado.
do
	local order: { number } = {}
	local trove = Trove.new()
	trove:Add(function()
		table.insert(order, 1)
	end)
	trove:Add(function()
		table.insert(order, 2)
	end)
	trove:Add({
		Destroy = function(_self: any)
			table.insert(order, 3)
		end,
	})
	check("Count", trove:Count() == 3)
	trove:Clean()
	check("LIFO", order[1] == 3 and order[2] == 2 and order[3] == 1)
	check("Count após Clean", trove:Count() == 0)

	local removedRan = false
	local removable = function()
		removedRan = true
	end
	trove:Add(removable)
	check("Remove retorna true", trove:Remove(removable))
	trove:Clean()
	check("Remove não limpa", not removedRan)

	local childRan = false
	local child = trove:Extend()
	child:Add(function()
		childRan = true
	end)
	trove:Destroy()
	check("Extend limpa o filho", childRan)

	local afterDestroy = false
	trove:Add(function()
		afterDestroy = true
	end)
	check("Add após Destroy limpa na hora", afterDestroy)

	local ok = pcall(function()
		Trove.new():Add(123 :: any)
	end)
	check("tipo inválido gera erro", not ok)

	local survivors = 0
	local isolated = Trove.new()
	isolated:Add(function()
		survivors += 1
	end)
	isolated:Add(function()
		error("falha proposital")
	end)
	isolated:Add(function()
		survivors += 1
	end)
	isolated:Clean()
	check("erro em um item não impede os demais", survivors == 2)
end

-- MonetizationCatalog
do
	local expectedPrices: { [string]: number } = {
		SkipSummonAnimation = 99,
		InstantCrestRoll = 99,
		SpeedBoost = 149,
		BiggerBag = 149,
		MorePetStorage = 149,
		Vip = 199,
		DoubleDrops = 399,
	}
	for key, price in expectedPrices do
		local def = MonetizationCatalog.GetGamepassByKey(key)
		check("gamepass " .. key, def ~= nil and def.PriceRobux == price and def.GamepassId == 0)
	end
	check("7 gamepasses", #MonetizationCatalog.Gamepasses.Order == 7)

	for _, key in MonetizationCatalog.DevProducts.Order do
		local def = MonetizationCatalog.DevProducts.ById[key]
		check("produto tem preço " .. key, def.PriceRobux > 0)
		check("produto concede algo " .. key, def.PremiumGems > 0 or def.DirectReward ~= nil)
		check(
			"PremiumGems fora do DirectReward " .. key,
			(def.DirectReward :: any) == nil or (def.DirectReward :: any).PremiumGems == nil
		)
	end
	check("5-6 produtos", #MonetizationCatalog.DevProducts.Order >= 5)
	for _, key in MonetizationCatalog.DevProducts.Order do
		local def = MonetizationCatalog.DevProducts.ById[key]
		check(
			"compensação acima do limite: " .. key,
			if def.MaxPurchases > 0 then def.OverLimitPremiumGems > 0 else def.OverLimitPremiumGems == 0
		)
		check("Key não colide com ShopItem: " .. key, MonetizationCatalog.ShopItems.ById[key] == nil)
	end
	local starter = MonetizationCatalog.DevProducts.ById["starter_pack"]
	check("starter pack: 149 Robux, 1 por conta", starter.PriceRobux == 149 and starter.MaxPurchases == 1)
	local first = MonetizationCatalog.ResolveDevProductGrant(starter, 0)
	local firstReward = first.DirectReward
	check("starter 1º recibo", first.PremiumGems == 1200 and not first.IsOverLimit)
	check("starter 1º recibo: ouro", firstReward ~= nil and firstReward.Gold == 25000)
	local second = MonetizationCatalog.ResolveDevProductGrant(starter, 1)
	check("starter 2º recibo: só gemas", second.IsOverLimit and second.DirectReward == nil)
	check("starter 2º recibo: menos que a oferta", second.PremiumGems > 0 and second.PremiumGems < first.PremiumGems)
	local small = MonetizationCatalog.DevProducts.ById["gems_medium"]
	check("pacote de gemas é ilimitado", not MonetizationCatalog.ResolveDevProductGrant(small, 999).IsOverLimit)
	for _, key in MonetizationCatalog.DevProducts.Order do
		local def = MonetizationCatalog.DevProducts.ById[key]
		if def.PriceRobux < starter.PriceRobux then
			check(
				"starter rende mais por Robux que " .. key,
				starter.PremiumGems / starter.PriceRobux > def.PremiumGems / def.PriceRobux
			)
		end
	end
	check("ids 0 nunca casam", MonetizationCatalog.GetDevProductById(0) == nil)

	for _, titleId in { "title_brass_baron", "title_star_cartographer", "title_eclipse_regent" } do
		local item = MonetizationCatalog.ShopItems.ById[titleId]
		check(
			"título " .. titleId,
			item ~= nil and item.Cost.Currency == "PremiumGems" and item.Reward.TitleId == titleId
		)
	end
	for _, id in MonetizationCatalog.ShopItems.Order do
		local item = MonetizationCatalog.ShopItems.ById[id]
		check("custo de loja válido " .. id, item.Cost.Currency == "PremiumGems" or item.Cost.Currency == "BoundGems")
	end
	check("catálogo congelado", table.isfrozen(MonetizationCatalog.Gamepasses.ById))
end

print(`a1_core: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes falharam")
end
