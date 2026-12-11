--!strict
--[[
	Harness de teste ao vivo (servidor). SÓ existe no place gerado por tests/studio/build.luau.
	Expõe ao cliente de teste atalhos que o jogo real não tem (ler o perfil, adiantar a campanha, simular
	um recibo). Nunca incluir no default.project.json.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local DataService = require("@game/ServerScriptService/Server/Core/DataService")
local MonetizationService = require("@game/ServerScriptService/Server/Core/MonetizationService")
local EconomyService = require("@game/ServerScriptService/Server/Core/EconomyService")
local AntiAbuseService = require("@game/ServerScriptService/Server/Core/AntiAbuseService")
local PlayerLockService = require("@game/ServerScriptService/Server/Core/PlayerLockService")
local PrivateServerService = require("@game/ServerScriptService/Server/Core/PrivateServerService")
local CombatEngine = require("@game/ServerScriptService/Server/Systems/CombatEngine")
local ProgressionService = require("@game/ServerScriptService/Server/Systems/ProgressionService")
local RaidService = require("@game/ServerScriptService/Server/Systems/RaidService")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")

assert(RunService:IsStudio(), "harness de teste fora do Studio")

local remote = Instance.new("RemoteFunction")
remote.Name = "PSLLiveTest"

local actions: { [string]: (player: Player, argument: any) -> any } = {
	-- Concede um kit de Gear/Crest e moedas para testar a aba GEAR & CRESTS no Studio.
	GrantGearKit = function(player)
		local granted = 0
		for _, def in GearCatalog.List() do
			if ProgressionService.GrantGear(player, def.Id, "Test") ~= nil then
				granted += 1
			end
		end
		for _, def in CrestCatalog.List() do
			if ProgressionService.GrantCrest(player, def.Id, "Test") ~= nil then
				granted += 1
			end
		end
		local profile = DataService.GetProfile(player)
		if profile ~= nil then
			profile.Currencies.Gold += 200000
			profile.Currencies.MarketShards += 500
		end
		return granted
	end,
	-- Teste com 2 clientes (Test > Clients and Servers): estado de isolamento visto pelo servidor.
	TwoPlayerProbe = function(player)
		local profile = DataService.GetProfile(player)
		return {
			UserId = player.UserId,
			PlayersInServer = #game:GetService("Players"):GetPlayers(),
			FriendsInServer = EconomyService.GetFriendsInServer(player),
			FriendBonus = EconomyService.GetFriendBonus(player),
			BattleId = CombatEngine.GetBattleId(player),
			ActiveBattles = CombatEngine.GetActiveCount(),
			Locked = PlayerLockService.IsLocked(player),
			RiskScore = AntiAbuseService.GetRiskScore(player),
			IsPrivateServer = PrivateServerService.IsPrivateServer(),
			Gold = if profile ~= nil then profile.Currencies.Gold else -1,
			HighestStageCleared = if profile ~= nil then profile.Account.HighestStageCleared else -1,
		}
	end,
	-- Etapa 2 (Trade/Auction/Raid): destrava o Trust Gate e dá shards + 2 heróis negociáveis para o teste com 2 clientes.
	PrepareMarket = function(player)
		local profile = DataService.GetProfile(player)
		assert(profile ~= nil, "sem perfil")
		profile.Account.Level = 60
		profile.Account.HighestChapterCleared = 6
		profile.Account.ActivePlaySeconds = 4 * 3600
		profile.Currencies.MarketShards += 5000
		local granted = 0
		PlayerLockService.RunLocked(player, function()
			for _, heroId in { "umbral_regulator", "eclipse_gearwright" } do
				if EconomyService.CreateUnit(player, "Hero", heroId, { Source = "Gacha" }) ~= nil then
					granted += 1
				end
			end
			return { Ok = true, Data = true }
		end)
		DataService.PushSection(player, "Account")
		DataService.PushSection(player, "Currencies")
		DataService.PushSection(player, "Inventory")
		return granted
	end,
	-- Etapa 2: estado visto pelo servidor (correio, anúncios, shards, salas de raid) para comparar entre os 2 clientes.
	Etapa2Probe = function(player)
		local profile = DataService.GetProfile(player)
		local heroCount = 0
		if profile ~= nil then
			for _ in profile.Inventory.Heroes do
				heroCount += 1
			end
		end
		return {
			UserId = player.UserId,
			MarketShards = if profile ~= nil then profile.Currencies.MarketShards else -1,
			MailItems = if profile ~= nil then #profile.Mailbox.Items else -1,
			ActiveListings = if profile ~= nil then #profile.Market.ActiveListingIds else -1,
			HeroCount = heroCount,
			RaidsCleared = if profile ~= nil then profile.Stats.RaidsCleared else -1,
			RaidEntriesUsed = if profile ~= nil then profile.Modes.RaidEntriesUsed else -1,
			RaidRooms = RaidService.GetRoomCount(),
			BattleId = CombatEngine.GetBattleId(player),
			Locked = PlayerLockService.IsLocked(player),
		}
	end,
	Snapshot = function(player)
		return DataService.GetProfile(player)
	end,
	-- Deixa o jogador na porta do primeiro chefe (1_10), com o time no nível pedido.
	PrepareBoss = function(player, heroLevel: number)
		local profile = DataService.GetProfile(player)
		assert(profile ~= nil, "sem perfil")
		profile.Account.HighestStageCleared = 9
		for _, uid in profile.Team.HeroUids do
			local hero = profile.Inventory.Heroes[uid]
			if hero ~= nil then
				hero.Level = heroLevel
			end
		end
		return true
	end,
	-- Libera a campanha até `Stage` (índice global) com o time no nível pedido.
	JumpTo = function(player, argument: { Stage: number, HeroLevel: number })
		local profile = DataService.GetProfile(player)
		assert(profile ~= nil, "sem perfil")
		profile.Account.HighestStageCleared = argument.Stage
		profile.Account.HighestChapterCleared = argument.Stage // 10
		for _, uid in profile.Team.HeroUids do
			local hero = profile.Inventory.Heroes[uid]
			if hero ~= nil then
				hero.Level = argument.HeroLevel
			end
		end
		DataService.PushSection(player, "Inventory")
		DataService.PushSection(player, "Account")
		return true
	end,
	GiveCurrency = function(player, argument: { Gold: number, BoundGems: number, PremiumGems: number })
		local profile = DataService.GetProfile(player)
		assert(profile ~= nil, "sem perfil")
		profile.Currencies.Gold += argument.Gold
		profile.Currencies.BoundGems += argument.BoundGems
		profile.Currencies.PremiumGems += argument.PremiumGems
		DataService.PushSection(player, "Currencies")
		return true
	end,
	SimulateOffline = function(player, seconds: number)
		local profile = DataService.GetProfile(player)
		assert(profile ~= nil, "sem perfil")
		local now = os.time()
		profile.Account.LastLoginAt = now
		profile.Account.LastLogoutAt = now - seconds
		profile.Offline.LastCollectedAt = 0
		return true
	end,
	Receipt = function(player, argument: { PurchaseId: string, ProductId: number })
		local decision = MonetizationService.HandleReceipt({
			PlayerId = player.UserId,
			ProductId = argument.ProductId,
			PurchaseId = argument.PurchaseId,
			CurrencySpent = 149,
		})
		return decision.Name
	end,
}

remote.OnServerInvoke = function(player: Player, action: unknown, argument: unknown): any
	local handler = actions[tostring(action)]
	assert(handler ~= nil, "ação de teste desconhecida")
	return handler(player, argument)
end
remote.Parent = ReplicatedStorage
