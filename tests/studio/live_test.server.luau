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

assert(RunService:IsStudio(), "harness de teste fora do Studio")

local remote = Instance.new("RemoteFunction")
remote.Name = "PSLLiveTest"

local actions: { [string]: (player: Player, argument: any) -> any } = {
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
