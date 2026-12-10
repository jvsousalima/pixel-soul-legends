--!strict
--[[
	MonetizationCatalog.luau — Gamepasses, Developer Products e itens da loja (Agente 1).

	- Todos os GamepassId/ProductId começam em 0 (ainda não criados no Creator Hub). O MonetizationService
	  ignora ids 0 com um aviso limpo; basta preencher aqui quando os ids reais existirem.
	- Nada aqui é item aleatório: pacotes de PremiumGems e itens diretos apenas (compliance PolicyService).
	- Preços e quantidades aprovados nos Gates 1 e 2.
	- A UI esconde um DevProduct quando ShopPurchases[Key] >= MaxPurchases (MaxPurchases > 0).
	- Módulo puro (sem Instances), testável no Lune.
]]

local Types = require("../Types")

type GamepassDef = Types.GamepassDef
type DevProductDef = Types.DevProductDef
type ShopItemDef = Types.ShopItemDef

local function gamepass(key: Types.GamepassKey, name: string, description: string, priceRobux: number): GamepassDef
	return {
		Key = key,
		GamepassId = 0,
		Name = name,
		Description = description,
		PriceRobux = priceRobux,
	}
end

-- Preços aprovados no Gate 1 (99-399 Robux).
local gamepassList: { GamepassDef } = {
	gamepass("SkipSummonAnimation", "Pular Animação de Summon", "Pule a animação dos Summons.", 99),
	gamepass("InstantCrestRoll", "Reroll Instantâneo de Crest", "Reroll de Crest sem tempo de espera.", 99),
	gamepass("SpeedBoost", "Velocidade 3x", "Libera a velocidade de batalha 3x.", 149),
	gamepass("BiggerBag", "Mochila Maior", "Aumenta a capacidade de heróis.", 149),
	gamepass("MorePetStorage", "Mais Espaço de Pets", "Aumenta a capacidade de pets.", 149),
	gamepass(
		"Vip",
		"VIP",
		"+25% de gemas ganhas (como PremiumGems), 500 PremiumGems por dia, +6h de offline e tag dourada.",
		199
	),
	gamepass("DoubleDrops", "Drops em Dobro", "Dobra Ouro, XP de conta e MarketShards de batalha.", 399),
}

local gamepasses: { [string]: GamepassDef } = {}
local gamepassOrder: { string } = {}
local gamepassesById: { [number]: GamepassDef } = {}
for _, def in gamepassList do
	gamepasses[def.Key] = table.freeze(def)
	table.insert(gamepassOrder, def.Key)
	if def.GamepassId > 0 then
		gamepassesById[def.GamepassId] = def
	end
end

-- Preços e quantidades dos pacotes de PremiumGems (Summon 10x = 450 gemas).
local devProductList: { DevProductDef } = {
	{
		Key = "gems_small",
		ProductId = 0,
		Kind = "PremiumGems",
		Name = "Punhado de Gemas",
		Description = "300 PremiumGems.",
		PriceRobux = 49,
		PremiumGems = 300,
		MaxPurchases = 0,
		OverLimitPremiumGems = 0,
	},
	{
		Key = "gems_medium",
		ProductId = 0,
		Kind = "PremiumGems",
		Name = "Bolsa de Gemas",
		Description = "700 PremiumGems.",
		PriceRobux = 99,
		PremiumGems = 700,
		MaxPurchases = 0,
		OverLimitPremiumGems = 0,
	},
	{
		Key = "gems_large",
		ProductId = 0,
		Kind = "PremiumGems",
		Name = "Baú de Gemas",
		Description = "1.900 PremiumGems.",
		PriceRobux = 249,
		PremiumGems = 1900,
		MaxPurchases = 0,
		OverLimitPremiumGems = 0,
	},
	{
		Key = "gems_huge",
		ProductId = 0,
		Kind = "PremiumGems",
		Name = "Cofre de Gemas",
		Description = "4.200 PremiumGems.",
		PriceRobux = 499,
		PremiumGems = 4200,
		MaxPurchases = 0,
		OverLimitPremiumGems = 0,
	},
	{
		Key = "gems_mega",
		ProductId = 0,
		Kind = "PremiumGems",
		Name = "Tesouro de Gemas",
		Description = "9.000 PremiumGems.",
		PriceRobux = 999,
		PremiumGems = 9000,
		MaxPurchases = 0,
		OverLimitPremiumGems = 0,
	},
	{
		Key = "starter_pack",
		ProductId = 0,
		Kind = "StarterPack",
		Name = "Pacote Inicial",
		Description = "1.200 PremiumGems e 25.000 de Ouro. Oferta única por conta, sem itens aleatórios.",
		PriceRobux = 149,
		PremiumGems = 1200,
		DirectReward = { Gold = 25000 }, -- direto e determinístico
		MaxPurchases = 1,
		-- 149 Robux na tarifa do pacote de 99 (700/99 por Robux), arredondado.
		OverLimitPremiumGems = 1050,
	},
}

local devProducts: { [string]: DevProductDef } = {}
local devProductOrder: { string } = {}
local devProductsById: { [number]: DevProductDef } = {}
for _, def in devProductList do
	devProducts[def.Key] = table.freeze(def)
	table.insert(devProductOrder, def.Key)
	if def.ProductId > 0 then
		devProductsById[def.ProductId] = def
	end
end

-- Os ids dos títulos são FIXOS: o TitleCatalog (Agente 3B) cria exatamente estes.
local shopItemList: { ShopItemDef } = {
	{
		Id = "title_brass_baron",
		Name = "Título: Lorde da Brasa",
		Description = "Título cosmético de prestígio.",
		Cost = { Currency = "PremiumGems", Amount = 600 },
		Reward = { TitleId = "title_brass_baron" },
		MaxPurchases = 1,
	},
	{
		Id = "title_star_cartographer",
		Name = "Título: Caçador de Cometas",
		Description = "Título cosmético de prestígio.",
		Cost = { Currency = "PremiumGems", Amount = 1200 },
		Reward = { TitleId = "title_star_cartographer" },
		MaxPurchases = 1,
	},
	{
		Id = "title_eclipse_regent",
		Name = "Título: Regente do Eclipse",
		Description = "Título cosmético de prestígio.",
		Cost = { Currency = "PremiumGems", Amount = 2500 },
		Reward = { TitleId = "title_eclipse_regent" },
		MaxPurchases = 1,
	},
	{
		Id = "gold_pouch",
		Name = "Bolsa de Ouro",
		Description = "10.000 de Ouro por 100 BoundGems.",
		Cost = { Currency = "BoundGems", Amount = 100 },
		Reward = { Gold = 10000 },
		MaxPurchases = 0,
	},
	{
		Id = "gold_chest",
		Name = "Baú de Ouro",
		Description = "60.000 de Ouro por 500 BoundGems.",
		Cost = { Currency = "BoundGems", Amount = 500 },
		Reward = { Gold = 60000 },
		MaxPurchases = 0,
	},
}

local shopItems: { [string]: ShopItemDef } = {}
local shopOrder: { string } = {}
for _, def in shopItemList do
	shopItems[def.Id] = def
	table.insert(shopOrder, def.Id)
end

local function deepFreeze(value: any)
	if type(value) == "table" and not table.isfrozen(value) then
		for _, child in value do
			deepFreeze(child)
		end
		table.freeze(value)
	end
end

local catalog = {
	Gamepasses = { ById = gamepasses, Order = gamepassOrder } :: Types.Catalog<GamepassDef>,
	DevProducts = { ById = devProducts, Order = devProductOrder } :: Types.Catalog<DevProductDef>,
	ShopItems = { ById = shopItems, Order = shopOrder } :: Types.Catalog<ShopItemDef>,
	GetGamepassByKey = function(key: string): GamepassDef?
		return gamepasses[key]
	end,
	-- Ids 0 (ainda não criados) nunca casam.
	GetGamepassById = function(gamepassId: number): GamepassDef?
		return gamepassesById[gamepassId]
	end,
	GetDevProductById = function(productId: number): DevProductDef?
		return devProductsById[productId]
	end,
	-- Decide o conteúdo de um recibo a partir de quantas vezes o produto já foi concedido na conta.
	ResolveDevProductGrant = function(def: DevProductDef, alreadyPurchased: number): Types.DevProductGrant
		if def.MaxPurchases > 0 and alreadyPurchased >= def.MaxPurchases then
			return { PremiumGems = def.OverLimitPremiumGems, DirectReward = nil, IsOverLimit = true }
		end
		return { PremiumGems = def.PremiumGems, DirectReward = def.DirectReward, IsOverLimit = false }
	end,
}

deepFreeze(catalog.Gamepasses)
deepFreeze(catalog.DevProducts)
deepFreeze(catalog.ShopItems)

return table.freeze(catalog)
