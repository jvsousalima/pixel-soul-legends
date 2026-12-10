--!strict
--[[
	MonetizationService.luau — Gamepasses, ProcessReceipt idempotente, VIP diário e loja.

	ProcessReceipt (CLAUDE.md §1.5):
	1. Perfil não carregado => NotProcessedYet.
	2. Dentro do mutex do jogador: se o PurchaseId já está em ProcessedPurchaseIds, não concede de novo;
	   senão concede (PremiumGems via CreditPremiumGems "Purchase"; DirectReward via Grant com PaidOrigin) e
	   registra o PurchaseId (+ TotalRobuxSpent) na MESMA mutação, sem yield no meio.
	3. Fora do mutex, espera o PurchaseId constar em Profile.LastSavedData (DataService.WaitUntilPurchaseSaved)
	   e só então devolve PurchaseGranted. Se não der tempo, NotProcessedYet (o Roblox reenvia o recibo; o
	   PurchaseId registrado impede a concessão dupla).
	4. Produtos com MaxPurchases (Starter Pack, 1 por conta): a contagem fica em ShopPurchases[Key], que a
	   UI usa para esconder a oferta. O servidor não consegue impedir um prompt aberto em paralelo, então um
	   recibo além do limite nunca fica pendente nem é engolido: entrega OverLimitPremiumGems e é confirmado.

	Extra: HandleReceipt (o próprio callback) é exposto para os testes de integração no Studio; nenhum
	Remote chega nele.

	Ids 0 no MonetizationCatalog (ainda não criados) geram um aviso limpo e são ignorados.

	Dependências de camada: requer DataService, EconomyService, NetworkService e PlayerLockService; injeta
	OwnsGamepass/IsVip no EconomyService e IsVip/GetMaxBattleSpeed/OwnsGamepass no DataService.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local MonetizationCatalog = require("@game/ReplicatedStorage/Shared/Constants/MonetizationCatalog")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local HeroCatalog: Types.Catalog<Types.HeroDef> = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog: Types.Catalog<Types.PetDef> = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GameEvents = require("../GameEvents")
local ServiceTypes = require("../ServiceTypes")
local DataService = require("./DataService")
local EconomyService = require("./EconomyService")
local NetworkService = require("./NetworkService")
local PlayerLockService = require("./PlayerLockService")

local DAY_SECONDS = GameConstants.Quests.DaySeconds
local PROFILE_WAIT_SECONDS = 30
local LOCK_RETRY_ATTEMPTS = 40
local LOCK_RETRY_SECONDS = 0.25
local SAVE_WAIT_SECONDS = 90

local trove = Trove.new()
local owned: { [Player]: { [string]: boolean } } = {}
local warnedMissingIds: { [string]: boolean } = {}

-- =====================================================================
-- Gamepasses
-- =====================================================================

local function warnMissingId(label: string)
	if not warnedMissingIds[label] then
		warnedMissingIds[label] = true
		warn(`[MonetizationService] {label} ainda sem id no MonetizationCatalog (0); ignorado`)
	end
end

local function ownsGamepass(player: Player, key: Types.GamepassKey): boolean
	local cache = owned[player]
	if cache == nil then
		return false
	end
	return cache[key] == true
end

local function isVip(player: Player): boolean
	return ownsGamepass(player, "Vip")
end

local function getMaxBattleSpeed(player: Player): number
	if ownsGamepass(player, "SpeedBoost") then
		return GameConstants.Speed.GamepassMaxSpeed
	end
	return GameConstants.Speed.FreeMaxSpeed
end

local function getHeroCapacity(player: Player): number
	local capacity = GameConstants.Inventory.BaseHeroCapacity
	if ownsGamepass(player, "BiggerBag") then
		capacity += GameConstants.Inventory.BiggerBagBonus
	end
	return capacity
end

local function getPetCapacity(player: Player): number
	local capacity = GameConstants.Inventory.BasePetCapacity
	if ownsGamepass(player, "MorePetStorage") then
		capacity += GameConstants.Inventory.MorePetStorageBonus
	end
	return capacity
end

local function setOwned(player: Player, key: string, value: boolean)
	local cache = owned[player]
	if cache == nil then
		return
	end
	local changed = cache[key] ~= value
	cache[key] = value
	local profile = DataService.GetProfile(player)
	if profile ~= nil then
		profile.Monetization.OwnedGamepasses[key] = value
	end
	if changed then
		DataService.PushSection(player, "Monetization")
		if key == "Vip" then
			DataService.PushSession(player)
		end
	end
end

local function refreshGamepasses(player: Player)
	for _, key in MonetizationCatalog.Gamepasses.Order do
		local def = MonetizationCatalog.Gamepasses.ById[key]
		if player.Parent ~= Players then
			return
		end
		if def.GamepassId <= 0 then
			warnMissingId(`Gamepass {key}`)
		else
			local ok, result = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, def.GamepassId)
			end)
			if ok then
				setOwned(player, key, result == true)
			else
				warn(`[MonetizationService] UserOwnsGamePassAsync falhou ({key}): {tostring(result)}`)
			end
		end
	end
end

local function onProfileLoaded(player: Player, profile: Types.ProfileData)
	local cache: { [string]: boolean } = {}
	for key, value in profile.Monetization.OwnedGamepasses do
		if MonetizationCatalog.Gamepasses.ById[key] ~= nil and value == true then
			cache[key] = true
		end
	end
	owned[player] = cache
	task.spawn(refreshGamepasses, player)
end

local function onGamepassPurchaseFinished(player: Player, gamePassId: number, wasPurchased: boolean)
	if not wasPurchased then
		return
	end
	local def = MonetizationCatalog.GetGamepassById(gamePassId)
	if def == nil then
		return
	end
	setOwned(player, def.Key, true)
	NetworkService.Notify(player, "Success", "GamepassOwned", `{def.Name} ativado!`)
end

-- =====================================================================
-- ProcessReceipt
-- =====================================================================

local function rewardSource(product: Types.DevProductDef): Types.AcquisitionSource
	if product.Kind == "StarterPack" then
		return "StarterPack"
	end
	return "Shop"
end

-- Concede e registra o PurchaseId na mesma mutação. Retorna true se a compra está registrada.
local function grantProduct(
	player: Player,
	profile: Types.ProfileData,
	product: Types.DevProductDef,
	purchaseId: string,
	robuxSpent: number
): boolean
	local ids = profile.Monetization.ProcessedPurchaseIds
	if ids[purchaseId] ~= nil then
		return true
	end
	local alreadyPurchased = profile.Monetization.ShopPurchases[product.Key] or 0
	local content = MonetizationCatalog.ResolveDevProductGrant(product, alreadyPurchased)
	if content.IsOverLimit then
		warn(
			`[MonetizationService] {product.Key} além do limite por conta (UserId {player.UserId}, `
				.. `PurchaseId {purchaseId}): entregando {content.PremiumGems} PremiumGems equivalentes`
		)
	end
	-- 1) PremiumGems primeiro: só falha por quantidade inválida, antes de qualquer concessão.
	if content.PremiumGems > 0 then
		local credited = EconomyService.CreditPremiumGems(player, content.PremiumGems, "Purchase", purchaseId)
		if not credited then
			warn(`[MonetizationService] CreditPremiumGems recusou {product.Key} (PurchaseId {purchaseId})`)
			return false
		end
	end
	-- 2) Registro IMEDIATO do PurchaseId (mesma mutação, sem yield): a partir daqui nunca há retry que credite de novo.
	ids[purchaseId] = os.time()
	profile.Monetization.ShopPurchases[product.Key] = alreadyPurchased + 1
	profile.Monetization.TotalRobuxSpent += robuxSpent
	DataService.PrunePurchaseIds(profile)
	DataService.PushSection(player, "Monetization")

	-- 3) DirectReward: falha só gera aviso e log de reparo.
	local reward = content.DirectReward
	if reward ~= nil then
		local ok, err = pcall(function()
			EconomyService.Grant(player, reward, {
				Source = rewardSource(product),
				Reason = `Compra: {product.Name}`,
				PaidOrigin = true,
				ShowPopup = false,
			})
		end)
		if not ok then
			warn(
				`[MonetizationService] REPARO NECESSARIO: DirectReward de {product.Key} falhou `
					.. `(UserId {player.UserId}, PurchaseId {purchaseId}): {tostring(err)}`
			)
		end
	end

	-- 4) Popup em pcall separado (cosmético).
	pcall(function()
		NetworkService.SendRewardPopup(player, {
			Source = rewardSource(product),
			Title = if content.IsOverLimit
				then `{product.Name} já adquirido: gemas equivalentes`
				else `Compra: {product.Name}`,
			Reward = reward or {},
			PremiumGems = content.PremiumGems,
		})
	end)
	return true
end

local function runWithLockRetry(player: Player, fn: () -> Types.Response<boolean>): Types.Response<boolean>
	local response = PlayerLockService.RunLocked(player, fn)
	local attempts = 1
	while
		not response.Ok
		and response.Error == "Busy"
		and attempts < LOCK_RETRY_ATTEMPTS
		and player.Parent == Players
	do
		task.wait(LOCK_RETRY_SECONDS)
		response = PlayerLockService.RunLocked(player, fn)
		attempts += 1
	end
	return response
end

local function processReceipt(receiptInfo: { [string]: any }): Enum.ProductPurchaseDecision
	local notYet = Enum.ProductPurchaseDecision.NotProcessedYet
	local playerId = receiptInfo.PlayerId
	local productId = receiptInfo.ProductId
	local purchaseId = receiptInfo.PurchaseId
	if type(playerId) ~= "number" or type(productId) ~= "number" or type(purchaseId) ~= "string" then
		warn("[MonetizationService] recibo malformado")
		return notYet
	end

	local player = Players:GetPlayerByUserId(playerId)
	if player == nil then
		return notYet
	end
	local profile = DataService.WaitForProfile(player, PROFILE_WAIT_SECONDS)
	if profile == nil then
		return notYet
	end

	local product = MonetizationCatalog.GetDevProductById(productId)
	if product == nil then
		warn(`[MonetizationService] ProductId {productId} sem produto no catálogo; recibo mantido pendente`)
		return notYet
	end

	local robuxSpent = product.PriceRobux
	local spent = receiptInfo.CurrencySpent
	if type(spent) == "number" and spent == spent and spent >= 0 and spent ~= math.huge then
		robuxSpent = spent
	end

	local response = runWithLockRetry(player, function(): Types.Response<boolean>
		-- Revalida o perfil dentro do lock (o jogador pode ter saído durante a espera).
		local current = DataService.GetProfile(player)
		if current == nil then
			return NetworkSchema.Fail("NotReady", "perfil indisponível")
		end
		if grantProduct(player, current, product, purchaseId, robuxSpent) then
			return NetworkSchema.Ok(true)
		end
		return NetworkSchema.Fail("Internal", "falha ao conceder")
	end)
	if not response.Ok then
		return notYet
	end

	-- Fora do lock: só confirma depois que o PurchaseId está gravado no DataStore.
	if DataService.WaitUntilPurchaseSaved(player, purchaseId, SAVE_WAIT_SECONDS) then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	return notYet
end

-- =====================================================================
-- Handlers
-- =====================================================================

local function copyCurrencies(profile: Types.ProfileData): Types.Currencies
	return table.clone(profile.Currencies)
end

local function registerHandlers()
	NetworkService.HandleRequest(
		NetworkSchema.Requests.ClaimVipDaily,
		{ UsePlayerLock = true },
		function(player: Player, _request: NetworkSchema.EmptyRequest): Types.Response<Types.VipDailyResult>
			local profile = DataService.GetProfile(player)
			if profile == nil then
				return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
			end
			if not isVip(player) then
				return NetworkSchema.Fail("RequirementNotMet", "requer o gamepass VIP")
			end
			-- Relógio global (os.time): fechar/reabrir servidor nunca reseta o resgate.
			local today = os.time() // DAY_SECONDS
			if profile.Monetization.VipLastDailyClaimDay >= today then
				return NetworkSchema.Fail("AlreadyClaimed", "resgate diário já realizado")
			end
			local amount = GameConstants.Economy.VipDailyGems
			if not EconomyService.CreditPremiumGems(player, amount, "VipDaily", string.format("%d", today)) then
				return NetworkSchema.Fail("Internal", "falha ao creditar")
			end
			profile.Monetization.VipLastDailyClaimDay = today
			DataService.PushSection(player, "Monetization")
			NetworkService.SendRewardPopup(player, {
				Source = "Login",
				Title = "VIP diário",
				Reward = {},
				PremiumGems = amount,
			})
			return NetworkSchema.Ok({
				PremiumGems = amount,
				Currencies = copyCurrencies(profile),
				NextClaimAt = (today + 1) * DAY_SECONDS,
			})
		end
	)

	NetworkService.HandleRequest(
		NetworkSchema.Requests.BuyShopItem,
		{ UsePlayerLock = true },
		function(player: Player, request: NetworkSchema.BuyShopItemRequest): Types.Response<Types.Currencies>
			local profile = DataService.GetProfile(player)
			if profile == nil then
				return NetworkSchema.Fail("NotReady", "perfil ainda não carregado")
			end
			local item = MonetizationCatalog.ShopItems.ById[request.ItemId]
			if item == nil then
				return NetworkSchema.Fail("NotFound", "item inexistente")
			end
			local currency = item.Cost.Currency
			if currency ~= "PremiumGems" and currency ~= "BoundGems" then
				return NetworkSchema.Fail("InvalidState", "moeda de loja inválida")
			end
			local purchased = profile.Monetization.ShopPurchases[item.Id] or 0
			if item.MaxPurchases > 0 and purchased >= item.MaxPurchases then
				return NetworkSchema.Fail("AlreadyClaimed", "limite de compras atingido")
			end
			local titleId = item.Reward.TitleId
			if titleId ~= nil and profile.Titles.Owned[titleId] == true then
				return NetworkSchema.Fail("AlreadyClaimed", "você já possui este título")
			end
			-- Pré-checagens do que pode falhar na concessão, ANTES do débito.
			local rewardHeroIds: { string } = item.Reward.HeroIds or {}
			local rewardPetIds: { string } = item.Reward.PetIds or {}
			for _, heroId in rewardHeroIds do
				if HeroCatalog.ById[heroId] == nil then
					return NetworkSchema.Fail("InvalidState", "item de loja inválido")
				end
			end
			for _, petId in rewardPetIds do
				if PetCatalog.ById[petId] == nil then
					return NetworkSchema.Fail("InvalidState", "item de loja inválido")
				end
			end
			local heroCount = 0
			for _ in profile.Inventory.Heroes do
				heroCount += 1
			end
			local petCount = 0
			for _ in profile.Inventory.Pets do
				petCount += 1
			end
			if
				heroCount + #rewardHeroIds > getHeroCapacity(player)
				or petCount + #rewardPetIds > getPetCapacity(player)
			then
				return NetworkSchema.Fail("InventoryFull", "inventário cheio")
			end
			if not EconomyService.TrySpend(player, { item.Cost }, `Shop:{item.Id}`) then
				return NetworkSchema.Fail("InsufficientFunds", "saldo insuficiente")
			end

			local ok, err = pcall(function()
				EconomyService.Grant(player, item.Reward, {
					Source = "Shop",
					Reason = `Loja: {item.Name}`,
					PaidOrigin = currency == "PremiumGems",
					ShowPopup = true,
				})
			end)
			if not ok then
				warn(`[MonetizationService] falha ao conceder {item.Id}: {tostring(err)}`)
				EconomyService.Refund(player, item.Cost, `Shop:{item.Id}`)
				return NetworkSchema.Fail("Internal", "falha ao conceder o item")
			end
			profile.Monetization.ShopPurchases[item.Id] = purchased + 1
			DataService.PushSection(player, "Monetization")
			return NetworkSchema.Ok(copyCurrencies(profile))
		end
	)
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

local function start()
	EconomyService.SetEntitlementProvider({ OwnsGamepass = ownsGamepass, IsVip = isVip })
	DataService.SetSessionProviders({
		IsVip = isVip,
		GetMaxBattleSpeed = getMaxBattleSpeed,
		OwnsGamepass = ownsGamepass,
	})
	registerHandlers()

	for _, key in MonetizationCatalog.DevProducts.Order do
		local def = MonetizationCatalog.DevProducts.ById[key]
		if def.ProductId <= 0 then
			warnMissingId(`DevProduct {key}`)
		end
	end

	MarketplaceService.ProcessReceipt = processReceipt
	trove:Connect(MarketplaceService.PromptGamePassPurchaseFinished, onGamepassPurchaseFinished)
	trove:Add(GameEvents.ProfileLoaded:Connect(onProfileLoaded))
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		owned[player] = nil
	end)
	for _, player in Players:GetPlayers() do
		local profile = DataService.GetProfile(player)
		if profile ~= nil then
			onProfileLoaded(player, profile)
		end
	end
end

local MonetizationService = {
	Init = function() end,
	Start = start,
	OwnsGamepass = ownsGamepass,
	IsVip = isVip,
	GetMaxBattleSpeed = getMaxBattleSpeed,
	GetHeroCapacity = getHeroCapacity,
	GetPetCapacity = getPetCapacity,
	HandleReceipt = processReceipt,
}

local _conformance: ServiceTypes.MonetizationServiceApi = MonetizationService
return MonetizationService
