--!strict
--[[
	ProgressionService.luau — Level-up, merge, Awakening, trava e venda de unidades (Agente 3B).

	- Todos os handlers rodam com UsePlayerLock = true (mutex por jogador, anti-dupe).
	- Nenhum valor vem do cliente além de ids/quantidades já validados pelo NetworkSchema: custos,
	  tetos de nível, requisitos e recompensas são decididos aqui.
	- Curvas de custo (GameConstants.Progression): o custo em ouro para subir do nível L para L+1 é
	  floor(Base * L ^ Exponent) (herói e pet). Calculado por CombatMath.HeroLevelGoldCostRange/PetLevelGoldCostRange.
	- Ouro de venda: GameConstants.Rarity.SellGold (heróis e pets).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi

local PROGRESSION = GameConstants.Progression
-- Mapa com chave string: o luau-lsp 1.70 não indexa { [Rarity]: T } (chave de união de literais).
local SELL_GOLD: { [string]: number } = GameConstants.Rarity.SellGold :: any

local ProgressionService = {}

-- ---------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------

local function cloneHero(hero: Types.HeroInstance): Types.HeroInstance
	local gear = table.clone(hero.GearUids)
	return {
		Uid = hero.Uid,
		HeroId = hero.HeroId,
		Level = hero.Level,
		Xp = hero.Xp,
		Awakened = hero.Awakened,
		Duplicates = hero.Duplicates,
		GearUids = gear,
		CrestUid = hero.CrestUid,
		Locked = hero.Locked,
		IsSoulbound = hero.IsSoulbound,
		IsPaidOrigin = hero.IsPaidOrigin,
		Source = hero.Source,
		AcquiredAt = hero.AcquiredAt,
		ResaleLockUntil = hero.ResaleLockUntil,
	}
end

local function clonePet(pet: Types.PetInstance): Types.PetInstance
	return {
		Uid = pet.Uid,
		PetId = pet.PetId,
		Level = pet.Level,
		IsShiny = pet.IsShiny,
		Locked = pet.Locked,
		IsSoulbound = pet.IsSoulbound,
		IsPaidOrigin = pet.IsPaidOrigin,
		Source = pet.Source,
		AcquiredAt = pet.AcquiredAt,
		ResaleLockUntil = pet.ResaleLockUntil,
	}
end

local function cloneCurrencies(source: Types.Currencies): Types.Currencies
	return {
		Gold = source.Gold,
		BoundGems = source.BoundGems,
		PremiumGems = source.PremiumGems,
		MarketShards = source.MarketShards,
	}
end

local function isInTeam(profile: Types.ProfileData, uid: string): boolean
	if profile.Team.PetUid == uid then
		return true
	end
	return table.find(profile.Team.HeroUids, uid) ~= nil
end

local function pushCurrencies(player: Player)
	DataService.PushSection(player, "Currencies")
end

-- ---------------------------------------------------------------------
-- LevelUpHero / LevelUpPet
-- ---------------------------------------------------------------------

local function handleLevelUpHero(
	player: Player,
	request: NetworkSchema.LevelUpHeroRequest
): Types.Response<Types.HeroInstance>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local hero = profile.Inventory.Heroes[request.HeroUid]
	if hero == nil then
		return NetworkSchema.Fail("NotFound", "Herói não encontrado.")
	end
	if HeroCatalog.ById[hero.HeroId] == nil then
		return NetworkSchema.Fail("Internal", "Definição do herói ausente.")
	end

	local cap = if hero.Awakened then PROGRESSION.MaxHeroLevelAwakened else PROGRESSION.MaxHeroLevel
	local room = cap - hero.Level
	if room <= 0 then
		return NetworkSchema.Fail("RequirementNotMet", "O herói já está no nível máximo.")
	end
	local levels = math.min(request.Levels, room)
	local cost = CombatMath.HeroLevelGoldCostRange(hero.Level, levels)

	if not EconomyService.TrySpend(player, { { Currency = "Gold", Amount = cost } }, "levelup_hero") then
		return NetworkSchema.Fail("InsufficientFunds", "Ouro insuficiente.")
	end

	hero.Level += levels
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.HeroesUpsert, hero)
	DataService.PushInventoryDelta(player, delta)
	pushCurrencies(player)

	GameEvents.HeroLeveled:Fire(player, {
		Uid = hero.Uid,
		HeroId = hero.HeroId,
		Levels = levels,
		NewLevel = hero.Level,
	})
	return NetworkSchema.Ok(cloneHero(hero))
end

local function handleLevelUpPet(
	player: Player,
	request: NetworkSchema.LevelUpPetRequest
): Types.Response<Types.PetInstance>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local pet = profile.Inventory.Pets[request.PetUid]
	if pet == nil then
		return NetworkSchema.Fail("NotFound", "Pet não encontrado.")
	end
	if PetCatalog.ById[pet.PetId] == nil then
		return NetworkSchema.Fail("Internal", "Definição do pet ausente.")
	end

	local room = PROGRESSION.MaxPetLevel - pet.Level
	if room <= 0 then
		return NetworkSchema.Fail("RequirementNotMet", "O pet já está no nível máximo.")
	end
	local levels = math.min(request.Levels, room)
	local cost = CombatMath.PetLevelGoldCostRange(pet.Level, levels)

	if not EconomyService.TrySpend(player, { { Currency = "Gold", Amount = cost } }, "levelup_pet") then
		return NetworkSchema.Fail("InsufficientFunds", "Ouro insuficiente.")
	end

	pet.Level += levels
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.PetsUpsert, pet)
	DataService.PushInventoryDelta(player, delta)
	pushCurrencies(player)
	return NetworkSchema.Ok(clonePet(pet))
end

-- ---------------------------------------------------------------------
-- MergeDuplicates
-- ---------------------------------------------------------------------

local function handleMergeDuplicates(
	player: Player,
	request: NetworkSchema.MergeDuplicatesRequest
): Types.Response<Types.HeroInstance>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local target = profile.Inventory.Heroes[request.TargetUid]
	if target == nil then
		return NetworkSchema.Fail("NotFound", "Herói alvo não encontrado.")
	end
	local heroDef = HeroCatalog.ById[target.HeroId]
	if heroDef == nil then
		return NetworkSchema.Fail("Internal", "Definição do herói ausente.")
	end
	if heroDef.AwakeningId == nil then
		return NetworkSchema.Fail("RequirementNotMet", "Este herói não possui Awakening.")
	end
	local awakening = AwakeningCatalog.ById[heroDef.AwakeningId]
	if awakening == nil then
		return NetworkSchema.Fail("Internal", "Definição do Awakening ausente.")
	end
	if target.Awakened then
		return NetworkSchema.Fail("InvalidState", "O herói alvo já está despertado.")
	end

	local materialCount = #request.MaterialUids
	if materialCount < 1 or materialCount > PROGRESSION.MaxMergeMaterials then
		return NetworkSchema.Fail("InvalidPayload", "Quantidade de materiais inválida.")
	end
	-- Não consome mais cópias do que o Awakening exige.
	if target.Duplicates + materialCount > awakening.RequiredDuplicates then
		return NetworkSchema.Fail("RequirementNotMet", "Cópias demais: o Awakening já precisa de menos duplicatas.")
	end

	local seen: { [string]: boolean } = {}
	for _, uid in request.MaterialUids do
		if uid == target.Uid or seen[uid] then
			return NetworkSchema.Fail("InvalidPayload", "Materiais inválidos.")
		end
		seen[uid] = true
		local material = profile.Inventory.Heroes[uid]
		if material == nil then
			return NetworkSchema.Fail("NotFound", "Material não encontrado.")
		end
		if material.HeroId ~= target.HeroId then
			return NetworkSchema.Fail("RequirementNotMet", "Os materiais precisam ser do mesmo herói.")
		end
		if material.Locked or isInTeam(profile, uid) then
			return NetworkSchema.Fail("Locked", "Material travado ou em uso no time.")
		end
		-- Evita perder valor: materiais despertados ou com duplicatas acumuladas não entram.
		if material.Awakened or material.Duplicates > 0 then
			return NetworkSchema.Fail("RequirementNotMet", "Material despertado ou com duplicatas acumuladas.")
		end
	end

	if not EconomyService.RemoveUnits(player, request.MaterialUids) then
		return NetworkSchema.Fail("Locked", "Não foi possível consumir os materiais.")
	end

	target.Duplicates += materialCount
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.HeroesUpsert, target)
	-- Os materiais removidos já foram empurrados por EconomyService.RemoveUnits.
	DataService.PushInventoryDelta(player, delta)
	return NetworkSchema.Ok(cloneHero(target))
end

-- ---------------------------------------------------------------------
-- AwakenHero
-- ---------------------------------------------------------------------

local function handleAwakenHero(
	player: Player,
	request: NetworkSchema.AwakenHeroRequest
): Types.Response<Types.HeroInstance>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local hero = profile.Inventory.Heroes[request.HeroUid]
	if hero == nil then
		return NetworkSchema.Fail("NotFound", "Herói não encontrado.")
	end
	local heroDef = HeroCatalog.ById[hero.HeroId]
	if heroDef == nil then
		return NetworkSchema.Fail("Internal", "Definição do herói ausente.")
	end
	if heroDef.AwakeningId == nil then
		return NetworkSchema.Fail("RequirementNotMet", "Este herói não possui Awakening.")
	end
	local awakening = AwakeningCatalog.ById[heroDef.AwakeningId]
	if awakening == nil then
		return NetworkSchema.Fail("Internal", "Definição do Awakening ausente.")
	end
	if hero.Awakened then
		return NetworkSchema.Fail("InvalidState", "O herói já está despertado.")
	end
	if hero.Level < awakening.RequiredLevel then
		return NetworkSchema.Fail("RequirementNotMet", `Requer nível {awakening.RequiredLevel}.`)
	end
	if hero.Duplicates < awakening.RequiredDuplicates then
		return NetworkSchema.Fail("RequirementNotMet", `Requer {awakening.RequiredDuplicates} duplicatas.`)
	end
	if not EconomyService.TrySpend(player, awakening.Costs, "awaken:" .. awakening.Id) then
		return NetworkSchema.Fail("InsufficientFunds", "Recursos insuficientes para o Awakening.")
	end

	hero.Duplicates -= awakening.RequiredDuplicates
	hero.Awakened = true
	profile.Index.Awakenings[awakening.Id] = true
	profile.Stats.HeroesAwakened += 1

	local delta = DataService.NewInventoryDelta()
	table.insert(delta.HeroesUpsert, hero)
	DataService.PushInventoryDelta(player, delta)
	DataService.PushSection(player, "Index")
	DataService.PushSection(player, "Stats")
	pushCurrencies(player)

	GameEvents.HeroAwakened:Fire(player, {
		Uid = hero.Uid,
		HeroId = hero.HeroId,
		AwakeningId = awakening.Id,
	})
	return NetworkSchema.Ok(cloneHero(hero))
end

-- ---------------------------------------------------------------------
-- LockUnit
-- ---------------------------------------------------------------------

local function handleLockUnit(
	player: Player,
	request: NetworkSchema.LockUnitRequest
): Types.Response<NetworkSchema.EmptyResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local inventory = profile.Inventory
	local delta = DataService.NewInventoryDelta()

	local hero = inventory.Heroes[request.Uid]
	local pet = inventory.Pets[request.Uid]
	local gear = inventory.Gear[request.Uid]
	local crest = inventory.Crests[request.Uid]
	if hero ~= nil then
		hero.Locked = request.Locked
		table.insert(delta.HeroesUpsert, hero)
	elseif pet ~= nil then
		pet.Locked = request.Locked
		table.insert(delta.PetsUpsert, pet)
	elseif gear ~= nil then
		gear.Locked = request.Locked
		table.insert(delta.GearUpsert, gear)
	elseif crest ~= nil then
		crest.Locked = request.Locked
		table.insert(delta.CrestsUpsert, crest)
	else
		return NetworkSchema.Fail("NotFound", "Unidade não encontrada.")
	end

	DataService.PushInventoryDelta(player, delta)
	return NetworkSchema.Ok({})
end

-- ---------------------------------------------------------------------
-- SellUnits
-- ---------------------------------------------------------------------

local function handleSellUnits(
	player: Player,
	request: NetworkSchema.SellUnitsRequest
): Types.Response<NetworkSchema.SellResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	if #request.Uids < 1 or #request.Uids > GameConstants.Inventory.MaxSellPerRequest then
		return NetworkSchema.Fail("InvalidPayload", "Quantidade de unidades inválida.")
	end

	local totalGold = 0
	local seen: { [string]: boolean } = {}

	for _, uid in request.Uids do
		if seen[uid] then
			return NetworkSchema.Fail("InvalidPayload", "Unidades repetidas.")
		end
		seen[uid] = true

		local hero = profile.Inventory.Heroes[uid]
		local pet = profile.Inventory.Pets[uid]
		local rarity: Types.Rarity
		if hero ~= nil then
			local heroDef = HeroCatalog.ById[hero.HeroId]
			if heroDef == nil then
				return NetworkSchema.Fail("Internal", "Definição do herói ausente.")
			end
			if hero.Locked or isInTeam(profile, uid) then
				return NetworkSchema.Fail("Locked", "Há unidades travadas ou em uso no time.")
			end
			-- Protege investimento (despertados / com duplicatas acumuladas) contra "vender tudo" acidental.
			if hero.Awakened or hero.Duplicates > 0 then
				return NetworkSchema.Fail(
					"Locked",
					"Heróis despertados ou com duplicatas acumuladas não podem ser vendidos."
				)
			end
			rarity = heroDef.Rarity
		elseif pet ~= nil then
			local petDef = PetCatalog.ById[pet.PetId]
			if petDef == nil then
				return NetworkSchema.Fail("Internal", "Definição do pet ausente.")
			end
			if pet.Locked or isInTeam(profile, uid) then
				return NetworkSchema.Fail("Locked", "Há unidades travadas ou em uso no time.")
			end
			rarity = petDef.Rarity
		else
			return NetworkSchema.Fail("NotFound", "Unidade não encontrada.")
		end
		totalGold += SELL_GOLD[rarity] or 0
	end

	-- RemoveUnits recusa a lista inteira se algo estiver Locked/no time (defesa em profundidade).
	if not EconomyService.RemoveUnits(player, request.Uids) then
		return NetworkSchema.Fail("Locked", "Não foi possível vender as unidades.")
	end

	if totalGold > 0 then
		-- [BASE: calibrar no playtest] AcquisitionSource não tem "Sell": a venda ao lojista usa "Shop".
		EconomyService.Grant(player, { Gold = totalGold }, { Source = "Shop", Reason = "sell_units" })
	end

	-- O delta de remoção já foi empurrado por EconomyService.RemoveUnits.
	pushCurrencies(player)

	local sold: { string } = {}
	for _, uid in request.Uids do
		table.insert(sold, uid)
	end
	return NetworkSchema.Ok({
		GoldGained = totalGold,
		SoldUids = sold,
		Currencies = cloneCurrencies(profile.Currencies),
	})
end

-- ---------------------------------------------------------------------
-- Ciclo de vida
-- ---------------------------------------------------------------------

function ProgressionService.Init() end

function ProgressionService.Start()
	local lock: ServiceTypes.HandleOptions = { UsePlayerLock = true }
	NetworkService.HandleRequest(NetworkSchema.Requests.LevelUpHero, lock, handleLevelUpHero)
	NetworkService.HandleRequest(NetworkSchema.Requests.LevelUpPet, lock, handleLevelUpPet)
	NetworkService.HandleRequest(NetworkSchema.Requests.MergeDuplicates, lock, handleMergeDuplicates)
	NetworkService.HandleRequest(NetworkSchema.Requests.AwakenHero, lock, handleAwakenHero)
	NetworkService.HandleRequest(NetworkSchema.Requests.LockUnit, lock, handleLockUnit)
	NetworkService.HandleRequest(NetworkSchema.Requests.SellUnits, lock, handleSellUnits)
end

local service: ServiceTypes.Service = ProgressionService
return service
