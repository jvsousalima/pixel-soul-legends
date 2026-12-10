--!strict
--[[
	ComplianceService.luau — PolicyService (Paid Random Items) e regras regionais.

	- Consulta PolicyService:GetPolicyInfoForPlayerAsync no login, com pcall + retry com backoff.
	- Até a consulta resolver, Resolved = false e TUDO é tratado como restrito (fail-safe).
	- Ao resolver, o jogador recebe um SessionUpdate com a política efetiva.
]]

local PolicyService = game:GetService("PolicyService")
local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ServiceTypes = require("../ServiceTypes")
local DataService = require("./DataService")

local BASE_RETRY_SECONDS = 2
local MAX_RETRY_SECONDS = 60

local trove = Trove.new()

local UNRESOLVED_POLICY: Types.PolicyView = table.freeze({
	ArePaidRandomItemsRestricted = true,
	IsPaidItemTradingAllowed = false,
	AllowedExternalLinkReferences = table.freeze({}) :: { string },
	Resolved = false,
})

local policies: { [Player]: Types.PolicyView } = {}

local function getPolicy(player: Player): Types.PolicyView
	return policies[player] or UNRESOLVED_POLICY
end

local function toStringList(value: unknown): { string }
	local result: { string } = {}
	if type(value) == "table" then
		for _, entry in value :: { unknown } do
			if type(entry) == "string" then
				table.insert(result, entry)
			end
		end
	end
	return result
end

local function resolvePolicy(player: Player)
	local attempt = 0
	while player.Parent == Players and policies[player] == nil do
		local ok, info = pcall(function()
			return PolicyService:GetPolicyInfoForPlayerAsync(player)
		end)
		if ok and type(info) == "table" then
			local raw = info :: { [string]: unknown }
			local view: Types.PolicyView = {
				ArePaidRandomItemsRestricted = raw.ArePaidRandomItemsRestricted ~= false,
				IsPaidItemTradingAllowed = raw.IsPaidItemTradingAllowed == true,
				AllowedExternalLinkReferences = table.freeze(toStringList(raw.AllowedExternalLinkReferences)),
				Resolved = true,
			}
			if player.Parent == Players then
				policies[player] = table.freeze(view)
				DataService.PushSession(player)
			end
			return
		end
		attempt += 1
		local delaySeconds = math.min(MAX_RETRY_SECONDS, BASE_RETRY_SECONDS * 2 ^ (attempt - 1))
		warn(
			`[ComplianceService] PolicyService falhou para UserId {player.UserId} (tentativa {attempt}); retry em {delaySeconds}s`
		)
		task.wait(delaySeconds)
	end
end

local function canUseCurrencyForGacha(player: Player, currency: Types.SummonCurrency): boolean
	local rule = GameConstants.Currency.Rules[currency]
	if rule == nil then
		return false
	end
	if rule.BlockedInGachaWhenRestricted then
		local policy = getPolicy(player)
		if not policy.Resolved or policy.ArePaidRandomItemsRestricted then
			return false
		end
	end
	return true
end

local function canTradePaidItems(player: Player): boolean
	local policy = getPolicy(player)
	return policy.Resolved and policy.IsPaidItemTradingAllowed
end

local function start()
	DataService.SetSessionProviders({ GetPolicy = getPolicy })
	trove:Connect(Players.PlayerAdded, function(player: Player)
		task.spawn(resolvePolicy, player)
	end)
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		policies[player] = nil
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(resolvePolicy, player)
	end
end

local ComplianceService = {
	Init = function() end,
	Start = start,
	GetPolicy = getPolicy,
	CanUseCurrencyForGacha = canUseCurrencyForGacha,
	CanTradePaidItems = canTradePaidItems,
}

local api: ServiceTypes.ComplianceServiceApi = ComplianceService
return api
