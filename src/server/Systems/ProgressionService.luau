--!strict
--[[
	ProgressionService.luau — Level-up, merge, Awakening, trava e venda de unidades (Agente 3B).

	- Todos os handlers rodam com UsePlayerLock = true (mutex por jogador, anti-dupe).
	- Nenhum valor vem do cliente além de ids/quantidades já validados pelo NetworkSchema: custos,
	  tetos de nível, requisitos e recompensas são decididos aqui.
	- Curvas de custo (GameConstants.Progression): o custo em ouro para subir do nível L para L+1 é
	  floor(Base * L ^ Exponent) (herói e pet). Calculado por CombatMath.HeroLevelGoldCostRange/PetLevelGoldCostRange.
	- Ouro de venda: GameConstants.Rarity.SellGold (heróis e pets); GameConstants.GearSystem.SellGoldByRarity e
	  GameConstants.CrestSystem.SellGoldByRarity (Gear e Crest).
	- [ETAPA 2] Gear de Raid e Crests: EquipGear/UnequipGear/ReforgeGear/EquipCrest/UnequipCrest/RerollCrest.
	  Um Gear por slot e por herói (equipar no mesmo slot devolve o anterior ao inventário); um Gear/Crest só pode
	  estar em um herói por vez (equipado em outro = InvalidState). Reforge e Reroll são sinks: o débito é
	  tudo-ou-nada (TrySpend) e acontece só depois de toda validação, então falha sem mutar nada. A idempotência
	  por TxId é do NetworkService (mesmo TxId = mesma resposta, sem cobrar duas vezes).
	- Stat Lock: RerollCrest mantém os Rolls dos slots travados e sorteia os demais sem repetir PassiveId; o
	  cooldown RerollCooldownSeconds é do servidor e a gamepass InstantCrestRoll o dispensa.
	- API para outros Systems (chamar DENTRO do lock do jogador): GrantGear, GrantCrest.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local ServerConstants = require("../ServerConstants")
local ServiceTypes = require("../ServiceTypes")
local GameEvents = require("../GameEvents")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi
local AntiAbuseService = require("../Core/AntiAbuseService") :: ServiceTypes.AntiAbuseServiceApi

local PROGRESSION = GameConstants.Progression
-- Mapa com chave string: o luau-lsp 1.70 não indexa { [Rarity]: T } (chave de união de literais).
local SELL_GOLD: { [string]: number } = GameConstants.Rarity.SellGold :: any
local GEAR_SELL_GOLD: { [string]: number } = GameConstants.GearSystem.SellGoldByRarity :: any
local CREST_SELL_GOLD: { [string]: number } = GameConstants.CrestSystem.SellGoldByRarity :: any

-- Origens que nascem Soulbound (mesma regra do EconomyService.CreateUnit).
local SOULBOUND_SOURCES: { [string]: boolean } = {
	Code = true,
	StarterPack = true,
}

export type GrantItemOptions = {
	ForceSoulbound: boolean?,
	PaidOrigin: boolean?,
	Rng: Random?,
}

local itemRandom = Random.new()
-- Último reroll bem-sucedido (os.clock) por jogador: cooldown do servidor.
local lastRerollClock: { [Player]: number } = {}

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

local function cloneGear(gear: Types.GearInstance): Types.GearInstance
	local rolls: { Types.GearStatRoll } = {}
	for _, roll in gear.Rolls do
		table.insert(rolls, { Stat = roll.Stat, Percent = roll.Percent })
	end
	return {
		Uid = gear.Uid,
		GearId = gear.GearId,
		ReforgeLevel = gear.ReforgeLevel,
		Rolls = rolls,
		EquippedTo = gear.EquippedTo,
		Locked = gear.Locked,
		IsSoulbound = gear.IsSoulbound,
		IsPaidOrigin = gear.IsPaidOrigin,
		Source = gear.Source,
		AcquiredAt = gear.AcquiredAt,
		ResaleLockUntil = gear.ResaleLockUntil,
	}
end

local function cloneCrest(crest: Types.CrestInstance): Types.CrestInstance
	local rolls: { Types.CrestRoll } = {}
	for _, roll in crest.Rolls do
		table.insert(rolls, { PassiveId = roll.PassiveId, Percent = roll.Percent })
	end
	return {
		Uid = crest.Uid,
		CrestId = crest.CrestId,
		Rolls = rolls,
		LockedSlots = table.clone(crest.LockedSlots),
		RerollCount = crest.RerollCount,
		EquippedTo = crest.EquippedTo,
		Locked = crest.Locked,
		IsSoulbound = crest.IsSoulbound,
		IsPaidOrigin = crest.IsPaidOrigin,
		Source = crest.Source,
		AcquiredAt = crest.AcquiredAt,
		ResaleLockUntil = crest.ResaleLockUntil,
	}
end

local function countKeys(map: { [string]: unknown }): number
	local count = 0
	for _ in map do
		count += 1
	end
	return count
end

-- Herói com Gear/Crest realmente equipados (não pode ser vendido nem consumido em merge).
local function heroHasEquipment(profile: Types.ProfileData, hero: Types.HeroInstance): boolean
	for _, uid in hero.GearUids do
		local gear = profile.Inventory.Gear[uid]
		if gear ~= nil and gear.EquippedTo == hero.Uid then
			return true
		end
	end
	local crestUid = hero.CrestUid
	if crestUid ~= nil then
		local crest = profile.Inventory.Crests[crestUid]
		if crest ~= nil and crest.EquippedTo == hero.Uid then
			return true
		end
	end
	return false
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
		if heroHasEquipment(profile, material) then
			return NetworkSchema.Fail("RequirementNotMet", "Desequipe o Gear e o Crest do material antes do merge.")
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
-- Gear e Crest: concessão (API para Raid/Gacha/testes) e equipar
-- ---------------------------------------------------------------------

-- Capacidade de Gear/Crest: base + bônus da gamepass BiggerBag (o mesmo bônus do inventário de heróis).
local function itemCapacity(player: Player, base: number): number
	if MonetizationService.OwnsGamepass(player, "BiggerBag") then
		return base + GameConstants.Inventory.BiggerBagBonus
	end
	return base
end

local function bornSoulbound(player: Player, source: Types.AcquisitionSource, options: GrantItemOptions?): boolean
	return (options ~= nil and options.ForceSoulbound == true)
		or SOULBOUND_SOURCES[source] == true
		or AntiAbuseService.GetTrustScore(player) < ServerConstants.Trust.SoulboundBelowTrustScore
end

-- Cria um Gear (rolls sorteados no servidor) e empurra o delta. Chamar DENTRO do lock do jogador.
-- Retorna (Uid, nil) ou (nil, "NotReady" | "NotFound" | "InventoryFull").
function ProgressionService.GrantGear(
	player: Player,
	gearId: string,
	source: Types.AcquisitionSource,
	options: GrantItemOptions?
): (string?, Types.ErrorCode?)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return nil, "NotReady"
	end
	local def = GearCatalog.ById[gearId]
	if def == nil then
		return nil, "NotFound"
	end
	if countKeys(profile.Inventory.Gear :: any) >= itemCapacity(player, GameConstants.Inventory.BaseGearCapacity) then
		return nil, "InventoryFull"
	end
	local rng = if options ~= nil and options.Rng ~= nil then options.Rng else itemRandom
	local uid = DataService.NewUid(profile, "g")
	local gear: Types.GearInstance = {
		Uid = uid,
		GearId = gearId,
		ReforgeLevel = 0,
		Rolls = GearCatalog.RollInstance(def, rng),
		EquippedTo = nil,
		Locked = false,
		IsSoulbound = bornSoulbound(player, source, options),
		IsPaidOrigin = options ~= nil and options.PaidOrigin == true,
		Source = source,
		AcquiredAt = os.time(),
		ResaleLockUntil = 0,
	}
	profile.Inventory.Gear[uid] = gear
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.GearUpsert, gear)
	DataService.PushInventoryDelta(player, delta)
	return uid, nil
end

-- Cria um Crest com todos os slots rolados. Mesmas regras de GrantGear.
function ProgressionService.GrantCrest(
	player: Player,
	crestId: string,
	source: Types.AcquisitionSource,
	options: GrantItemOptions?
): (string?, Types.ErrorCode?)
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return nil, "NotReady"
	end
	local def = CrestCatalog.ById[crestId]
	if def == nil then
		return nil, "NotFound"
	end
	if
		countKeys(profile.Inventory.Crests :: any) >= itemCapacity(player, GameConstants.Inventory.BaseCrestCapacity)
	then
		return nil, "InventoryFull"
	end
	local rng = if options ~= nil and options.Rng ~= nil then options.Rng else itemRandom
	local uid = DataService.NewUid(profile, "c")
	local crest: Types.CrestInstance = {
		Uid = uid,
		CrestId = crestId,
		Rolls = CrestCatalog.RollNew(def, rng),
		LockedSlots = {},
		RerollCount = 0,
		EquippedTo = nil,
		Locked = false,
		IsSoulbound = bornSoulbound(player, source, options),
		IsPaidOrigin = options ~= nil and options.PaidOrigin == true,
		Source = source,
		AcquiredAt = os.time(),
		ResaleLockUntil = 0,
	}
	profile.Inventory.Crests[uid] = crest
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.CrestsUpsert, crest)
	DataService.PushInventoryDelta(player, delta)
	return uid, nil
end

local function handleEquipGear(
	player: Player,
	request: NetworkSchema.EquipGearRequest
): Types.Response<NetworkSchema.EquipResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local gear = profile.Inventory.Gear[request.GearUid]
	if gear == nil then
		return NetworkSchema.Fail("NotFound", "Equipamento não encontrado.")
	end
	local hero = profile.Inventory.Heroes[request.HeroUid]
	if hero == nil then
		return NetworkSchema.Fail("NotFound", "Herói não encontrado.")
	end
	local def = GearCatalog.ById[gear.GearId]
	if def == nil then
		return NetworkSchema.Fail("Internal", "Definição do equipamento ausente.")
	end
	-- Dono que não existe mais (referência órfã) conta como livre.
	if gear.EquippedTo ~= nil and gear.EquippedTo ~= hero.Uid and profile.Inventory.Heroes[gear.EquippedTo] ~= nil then
		return NetworkSchema.Fail("InvalidState", "Equipamento já está em outro herói.")
	end

	local slot: Types.GearSlot = def.Slot
	local delta = DataService.NewInventoryDelta()
	local previousUid = hero.GearUids[slot]
	if previousUid ~= nil and previousUid ~= gear.Uid then
		local previous = profile.Inventory.Gear[previousUid]
		if previous ~= nil and previous.EquippedTo == hero.Uid then
			previous.EquippedTo = nil
			table.insert(delta.GearUpsert, previous)
		end
	end
	hero.GearUids[slot] = gear.Uid
	gear.EquippedTo = hero.Uid
	table.insert(delta.HeroesUpsert, hero)
	table.insert(delta.GearUpsert, gear)
	DataService.PushInventoryDelta(player, delta)
	return NetworkSchema.Ok({ Hero = cloneHero(hero), Gear = cloneGear(gear), Crest = nil })
end

local function handleUnequipGear(
	player: Player,
	request: NetworkSchema.UnequipGearRequest
): Types.Response<NetworkSchema.EquipResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local gear = profile.Inventory.Gear[request.GearUid]
	if gear == nil then
		return NetworkSchema.Fail("NotFound", "Equipamento não encontrado.")
	end
	local delta = DataService.NewInventoryDelta()
	local hero: Types.HeroInstance? = nil
	if gear.EquippedTo ~= nil then
		hero = profile.Inventory.Heroes[gear.EquippedTo]
		gear.EquippedTo = nil
		table.insert(delta.GearUpsert, gear)
	end
	-- Remove qualquer referência ao Gear nos slots do herói (inclusive referência órfã).
	if hero ~= nil then
		for _, slot: Types.GearSlot in GearCatalog.Slots do
			if hero.GearUids[slot] == gear.Uid then
				hero.GearUids[slot] = nil
			end
		end
		table.insert(delta.HeroesUpsert, hero)
	end
	DataService.PushInventoryDelta(player, delta)
	return NetworkSchema.Ok({
		Hero = if hero ~= nil then cloneHero(hero) else nil,
		Gear = cloneGear(gear),
		Crest = nil,
	})
end

local function handleReforgeGear(
	player: Player,
	request: NetworkSchema.ReforgeGearRequest
): Types.Response<NetworkSchema.ReforgeResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local gear = profile.Inventory.Gear[request.GearUid]
	if gear == nil then
		return NetworkSchema.Fail("NotFound", "Equipamento não encontrado.")
	end
	local def = GearCatalog.ById[gear.GearId]
	if def == nil then
		return NetworkSchema.Fail("Internal", "Definição do equipamento ausente.")
	end
	local cost = GearCatalog.ReforgeCost(gear.ReforgeLevel, def.MaxReforge)
	if cost == nil then
		return NetworkSchema.Fail("RequirementNotMet", "O equipamento já está no Reforge máximo.")
	end
	if not EconomyService.TrySpend(player, cost, "reforge_gear:" .. def.Id) then
		return NetworkSchema.Fail("InsufficientFunds", "Recursos insuficientes para o Reforge.")
	end

	gear.ReforgeLevel += 1
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.GearUpsert, gear)
	DataService.PushInventoryDelta(player, delta)
	pushCurrencies(player)
	return NetworkSchema.Ok({ Gear = cloneGear(gear), Currencies = cloneCurrencies(profile.Currencies) })
end

local function handleEquipCrest(
	player: Player,
	request: NetworkSchema.EquipCrestRequest
): Types.Response<NetworkSchema.EquipResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local crest = profile.Inventory.Crests[request.CrestUid]
	if crest == nil then
		return NetworkSchema.Fail("NotFound", "Crest não encontrado.")
	end
	local hero = profile.Inventory.Heroes[request.HeroUid]
	if hero == nil then
		return NetworkSchema.Fail("NotFound", "Herói não encontrado.")
	end
	if CrestCatalog.ById[crest.CrestId] == nil then
		return NetworkSchema.Fail("Internal", "Definição do Crest ausente.")
	end
	if
		crest.EquippedTo ~= nil
		and crest.EquippedTo ~= hero.Uid
		and profile.Inventory.Heroes[crest.EquippedTo] ~= nil
	then
		return NetworkSchema.Fail("InvalidState", "O Crest já está em outro herói.")
	end

	local delta = DataService.NewInventoryDelta()
	local previousUid = hero.CrestUid
	if previousUid ~= nil and previousUid ~= crest.Uid then
		local previous = profile.Inventory.Crests[previousUid]
		if previous ~= nil and previous.EquippedTo == hero.Uid then
			previous.EquippedTo = nil
			table.insert(delta.CrestsUpsert, previous)
		end
	end
	hero.CrestUid = crest.Uid
	crest.EquippedTo = hero.Uid
	table.insert(delta.HeroesUpsert, hero)
	table.insert(delta.CrestsUpsert, crest)
	DataService.PushInventoryDelta(player, delta)
	return NetworkSchema.Ok({ Hero = cloneHero(hero), Gear = nil, Crest = cloneCrest(crest) })
end

local function handleUnequipCrest(
	player: Player,
	request: NetworkSchema.UnequipCrestRequest
): Types.Response<NetworkSchema.EquipResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local crest = profile.Inventory.Crests[request.CrestUid]
	if crest == nil then
		return NetworkSchema.Fail("NotFound", "Crest não encontrado.")
	end
	local delta = DataService.NewInventoryDelta()
	local hero: Types.HeroInstance? = nil
	if crest.EquippedTo ~= nil then
		hero = profile.Inventory.Heroes[crest.EquippedTo]
		crest.EquippedTo = nil
		table.insert(delta.CrestsUpsert, crest)
	end
	if hero ~= nil then
		if hero.CrestUid == crest.Uid then
			hero.CrestUid = nil
		end
		table.insert(delta.HeroesUpsert, hero)
	end
	DataService.PushInventoryDelta(player, delta)
	return NetworkSchema.Ok({
		Hero = if hero ~= nil then cloneHero(hero) else nil,
		Gear = nil,
		Crest = cloneCrest(crest),
	})
end

local function handleRerollCrest(
	player: Player,
	request: NetworkSchema.RerollCrestRequest
): Types.Response<NetworkSchema.RerollResult>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end
	local crest = profile.Inventory.Crests[request.CrestUid]
	if crest == nil then
		return NetworkSchema.Fail("NotFound", "Crest não encontrado.")
	end
	local def = CrestCatalog.ById[crest.CrestId]
	if def == nil then
		return NetworkSchema.Fail("Internal", "Definição do Crest ausente.")
	end
	if not CrestCatalog.IsValidLock(def, request.LockedSlots) then
		AntiAbuseService.RecordInvalidState(player, "RerollCrest:InvalidLock")
		return NetworkSchema.Fail("InvalidPayload", "Travas inválidas para este Crest.")
	end

	-- Cooldown do servidor (a gamepass InstantCrestRoll o dispensa).
	local now = os.clock()
	local last = lastRerollClock[player]
	if
		last ~= nil
		and now - last < GameConstants.CrestSystem.RerollCooldownSeconds
		and not MonetizationService.OwnsGamepass(player, "InstantCrestRoll")
	then
		return NetworkSchema.Fail("Cooldown", "Aguarde um instante para rolar o Crest de novo.")
	end

	-- Sorteia antes de cobrar: a cobrança é a última coisa que pode falhar.
	local newRolls = CrestCatalog.Reroll(def, crest.Rolls, request.LockedSlots, itemRandom)
	if newRolls == nil then
		return NetworkSchema.Fail("Internal", "Não foi possível rolar o Crest.")
	end
	local cost = CrestCatalog.RerollCost(def, #request.LockedSlots, crest.RerollCount)
	if not EconomyService.TrySpend(player, { cost }, "reroll_crest:" .. def.Id) then
		return NetworkSchema.Fail("InsufficientFunds", "Recursos insuficientes para rolar o Crest.")
	end

	crest.Rolls = newRolls
	crest.LockedSlots = table.clone(request.LockedSlots)
	crest.RerollCount += 1
	lastRerollClock[player] = now
	local delta = DataService.NewInventoryDelta()
	table.insert(delta.CrestsUpsert, crest)
	DataService.PushInventoryDelta(player, delta)
	pushCurrencies(player)
	return NetworkSchema.Ok({ Crest = cloneCrest(crest), Currencies = cloneCurrencies(profile.Currencies) })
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
	local unitUids: { string } = {} -- heróis e pets (EconomyService.RemoveUnits)
	local gearUids: { string } = {}
	local crestUids: { string } = {}

	-- Validação completa ANTES de remover qualquer coisa (tudo-ou-nada).
	for _, uid in request.Uids do
		if seen[uid] then
			return NetworkSchema.Fail("InvalidPayload", "Unidades repetidas.")
		end
		seen[uid] = true

		local hero = profile.Inventory.Heroes[uid]
		local pet = profile.Inventory.Pets[uid]
		local gear = profile.Inventory.Gear[uid]
		local crest = profile.Inventory.Crests[uid]
		if hero ~= nil then
			local heroDef = HeroCatalog.ById[hero.HeroId]
			if heroDef == nil then
				return NetworkSchema.Fail("Internal", "Definição do herói ausente.")
			end
			if hero.Locked or isInTeam(profile, uid) then
				return NetworkSchema.Fail("Locked", "Há unidades travadas ou em uso no time.")
			end
			if heroHasEquipment(profile, hero) then
				return NetworkSchema.Fail(
					"RequirementNotMet",
					"Desequipe o Gear e o Crest do herói antes de vendê-lo."
				)
			end
			-- Protege investimento (despertados / com duplicatas acumuladas) contra "vender tudo" acidental.
			if hero.Awakened or hero.Duplicates > 0 then
				return NetworkSchema.Fail(
					"Locked",
					"Heróis despertados ou com duplicatas acumuladas não podem ser vendidos."
				)
			end
			table.insert(unitUids, uid)
			totalGold += SELL_GOLD[heroDef.Rarity] or 0
		elseif pet ~= nil then
			local petDef = PetCatalog.ById[pet.PetId]
			if petDef == nil then
				return NetworkSchema.Fail("Internal", "Definição do pet ausente.")
			end
			if pet.Locked or isInTeam(profile, uid) then
				return NetworkSchema.Fail("Locked", "Há unidades travadas ou em uso no time.")
			end
			table.insert(unitUids, uid)
			totalGold += SELL_GOLD[petDef.Rarity] or 0
		elseif gear ~= nil then
			local gearDef = GearCatalog.ById[gear.GearId]
			if gearDef == nil then
				return NetworkSchema.Fail("Internal", "Definição do equipamento ausente.")
			end
			if gear.Locked or gear.EquippedTo ~= nil then
				return NetworkSchema.Fail("Locked", "Há equipamentos travados ou equipados.")
			end
			table.insert(gearUids, uid)
			totalGold += GEAR_SELL_GOLD[gearDef.Rarity] or 0
		elseif crest ~= nil then
			local crestDef = CrestCatalog.ById[crest.CrestId]
			if crestDef == nil then
				return NetworkSchema.Fail("Internal", "Definição do Crest ausente.")
			end
			if crest.Locked or crest.EquippedTo ~= nil then
				return NetworkSchema.Fail("Locked", "Há Crests travados ou equipados.")
			end
			table.insert(crestUids, uid)
			totalGold += CREST_SELL_GOLD[crestDef.Rarity] or 0
		else
			return NetworkSchema.Fail("NotFound", "Unidade não encontrada.")
		end
	end

	-- RemoveUnits recusa a lista inteira se algo estiver Locked/no time (defesa em profundidade).
	-- Roda antes da remoção de Gear/Crest: se falhar, nada foi alterado.
	if #unitUids > 0 and not EconomyService.RemoveUnits(player, unitUids) then
		return NetworkSchema.Fail("Locked", "Não foi possível vender as unidades.")
	end
	if #gearUids > 0 or #crestUids > 0 then
		local delta = DataService.NewInventoryDelta()
		for _, uid in gearUids do
			profile.Inventory.Gear[uid] = nil
			table.insert(delta.GearRemoved, uid)
		end
		for _, uid in crestUids do
			profile.Inventory.Crests[uid] = nil
			table.insert(delta.CrestsRemoved, uid)
		end
		DataService.PushInventoryDelta(player, delta)
	end

	if totalGold > 0 then
		-- [BASE: calibrar no playtest] AcquisitionSource não tem "Sell": a venda ao lojista usa "Shop".
		EconomyService.Grant(player, { Gold = totalGold }, { Source = "Shop", Reason = "sell_units" })
	end

	-- O delta de remoção de heróis/pets já foi empurrado por EconomyService.RemoveUnits.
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
	NetworkService.HandleRequest(NetworkSchema.Requests.EquipGear, lock, handleEquipGear)
	NetworkService.HandleRequest(NetworkSchema.Requests.UnequipGear, lock, handleUnequipGear)
	NetworkService.HandleRequest(NetworkSchema.Requests.ReforgeGear, lock, handleReforgeGear)
	NetworkService.HandleRequest(NetworkSchema.Requests.EquipCrest, lock, handleEquipCrest)
	NetworkService.HandleRequest(NetworkSchema.Requests.UnequipCrest, lock, handleUnequipCrest)
	NetworkService.HandleRequest(NetworkSchema.Requests.RerollCrest, lock, handleRerollCrest)
	NetworkService.HandleRequest(NetworkSchema.Requests.LockUnit, lock, handleLockUnit)
	NetworkService.HandleRequest(NetworkSchema.Requests.SellUnits, lock, handleSellUnits)
	GameEvents.ProfileReleasing:Connect(function(player: Player)
		lastRerollClock[player] = nil
	end)
end

local service: ServiceTypes.Service = ProgressionService
return service
