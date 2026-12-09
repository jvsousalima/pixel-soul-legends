--!strict
--[[
	Testes de contrato da Fase 1 (rodar com: lune run tests/contracts.spec.luau).
	Cobrem GameConstants, o template do ProfileData e os validadores do NetworkSchema.
]]

local GameConstants = require("../src/shared/Constants/GameConstants")
local NetworkSchema = require("../src/shared/Modules/NetworkSchema")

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

local function accepts(validate: (unknown) -> (any, string?), payload: unknown): boolean
	local value = validate(payload)
	return value ~= nil
end

-- ---------------------------------------------------------------------
-- GameConstants
-- ---------------------------------------------------------------------

local function sumRates(rates: { [string]: number }): number
	local total = 0
	for _, rate in rates do
		total += rate
	end
	return total
end

check("7 raridades", #GameConstants.Rarity.Order == 7)
for index, rarity in GameConstants.Rarity.Order do
	check("rank coerente " .. rarity, GameConstants.Rarity.Rank[rarity] == index)
	check("taxa padrão definida " .. rarity, GameConstants.Gacha.StandardRates[rarity] ~= nil)
	check("taxa pet definida " .. rarity, GameConstants.Gacha.PetRates[rarity] ~= nil)
	check("cor definida " .. rarity, GameConstants.Rarity.ColorHex[rarity] ~= nil)
end
check("taxas padrão somam 1", math.abs(sumRates(GameConstants.Gacha.StandardRates) - 1) < 1e-9)
check("taxas pet somam 1", math.abs(sumRates(GameConstants.Gacha.PetRates) - 1) < 1e-9)
check("5 elementos", #GameConstants.Element.Order == 5)
check("constantes congeladas", table.isfrozen(GameConstants.Economy))
check("sub-tabelas congeladas", table.isfrozen(GameConstants.Economy.DiminishingReturns))
check("escrita em constante falha", not pcall(function()
	(GameConstants.Economy :: any).FriendBonusMax = 99
end))
check(
	"PremiumGems não vai para o Gacha se restrito",
	GameConstants.Currency.Rules.PremiumGems.BlockedInGachaWhenRestricted
		and not GameConstants.Currency.Rules.BoundGems.BlockedInGachaWhenRestricted
)
check("PremiumGems intransferível", not GameConstants.Currency.Rules.PremiumGems.Transferable)
check("BoundGems intransferível", not GameConstants.Currency.Rules.BoundGems.Transferable)
check(
	"só MarketShards na Auction",
	GameConstants.Currency.Rules.MarketShards.AuctionAllowed and not GameConstants.Currency.Rules.Gold.AuctionAllowed
)
check("teto offline 12h", GameConstants.Economy.OfflineCapSeconds == 43200)
check("teto offline máximo 18h", GameConstants.Economy.MaxOfflineCapSeconds == 64800)

-- ---------------------------------------------------------------------
-- Template do ProfileData
-- ---------------------------------------------------------------------

local function isSerializable(value: unknown, path: string): (boolean, string)
	local kind = type(value)
	if kind == "number" then
		local n = value :: number
		if n ~= n or n == math.huge or n == -math.huge then
			return false, path .. " (número não finito)"
		end
		return true, ""
	elseif kind == "string" or kind == "boolean" then
		return true, ""
	elseif kind ~= "table" then
		return false, path .. " (tipo " .. kind .. ")"
	end
	local t = value :: { [unknown]: unknown }
	local hasString, hasNumber, count = false, false, 0
	for key, child in t do
		count += 1
		if type(key) == "string" then
			hasString = true
		elseif type(key) == "number" then
			hasNumber = true
		else
			return false, path .. " (chave inválida)"
		end
		local ok, where = isSerializable(child, path .. "." .. tostring(key))
		if not ok then
			return false, where
		end
	end
	if hasString and hasNumber then
		return false, path .. " (tabela mista)"
	end
	if hasNumber then
		for i = 1, count do
			if t[i] == nil then
				return false, path .. " (array com buraco)"
			end
		end
	end
	return true, ""
end

local templateA = GameConstants.NewProfileTemplate()
local templateB = GameConstants.NewProfileTemplate()
local serializable, where = isSerializable(templateA, "Profile")
check("template serializável " .. where, serializable)
check("template novo a cada chamada", templateA ~= templateB and templateA.Inventory ~= templateB.Inventory)
check("template mutável", not table.isfrozen(templateA))
check("time com 4 posições", #templateA.Team.HeroUids == GameConstants.Team.HeroSlots)
check("schema version", templateA.SchemaVersion == GameConstants.Game.SchemaVersion)
check(
	"campos Etapa 2 reservados",
	templateA.Trust ~= nil and templateA.Mailbox ~= nil and templateA.Guild ~= nil and templateA.Market ~= nil
)

-- ---------------------------------------------------------------------
-- NetworkSchema
-- ---------------------------------------------------------------------

local R = NetworkSchema.Requests
local E = NetworkSchema.ClientEvents
local TX = "tx-12345678"

for name, spec in R do
	check("request nome " .. name, spec.Name == name)
	check("request rate " .. name, spec.RateLimit.Capacity > 0 and spec.RateLimit.RefillPerSecond > 0)
end
for name, spec in E do
	check("evento nome " .. name, spec.Name == name)
end

local summon = R.Summon.Validate
check("summon válido 1x", accepts(summon, { BannerId = "standard", Count = 1, Currency = "BoundGems", TxId = TX }))
check("summon válido 10x", accepts(summon, { BannerId = "standard", Count = 10, Currency = "PremiumGems", TxId = TX }))
check("summon rejeita 2x", not accepts(summon, { BannerId = "standard", Count = 2, Currency = "BoundGems", TxId = TX }))
check(
	"summon rejeita NaN",
	not accepts(summon, { BannerId = "standard", Count = 0 / 0, Currency = "BoundGems", TxId = TX })
)
check(
	"summon rejeita inf",
	not accepts(summon, { BannerId = "standard", Count = math.huge, Currency = "BoundGems", TxId = TX })
)
check(
	"summon rejeita fração",
	not accepts(summon, { BannerId = "standard", Count = 1.5, Currency = "BoundGems", TxId = TX })
)
check("summon rejeita moeda", not accepts(summon, { BannerId = "standard", Count = 1, Currency = "Gold", TxId = TX }))
check(
	"summon rejeita chave extra",
	not accepts(summon, { BannerId = "standard", Count = 1, Currency = "BoundGems", TxId = TX, Luck = 99 })
)
check(
	"summon rejeita TxId curto",
	not accepts(summon, { BannerId = "standard", Count = 1, Currency = "BoundGems", TxId = "abc" })
)
check(
	"summon rejeita TxId gigante",
	not accepts(summon, { BannerId = "standard", Count = 1, Currency = "BoundGems", TxId = string.rep("a", 500) })
)
check(
	"summon rejeita id com espaço",
	not accepts(summon, { BannerId = "stan dard", Count = 1, Currency = "BoundGems", TxId = TX })
)
check("summon rejeita não-tabela", not accepts(summon, "Summon"))
check("summon rejeita nil", not accepts(summon, nil))

local setTeam = R.SetTeam.Validate
check("time válido", accepts(setTeam, { HeroUids = { "h1", "h2", "", "" }, PetUid = "" }))
check("time rejeita duplicado", not accepts(setTeam, { HeroUids = { "h1", "h1", "", "" }, PetUid = "" }))
check("time rejeita 3 posições", not accepts(setTeam, { HeroUids = { "h1", "h2", "h3" }, PetUid = "" }))
check("time rejeita 5 posições", not accepts(setTeam, { HeroUids = { "h1", "h2", "h3", "h4", "h5" }, PetUid = "" }))
local sparse: { [number]: string } = {}
sparse[1] = "h1"
sparse[2] = "h2"
sparse[4] = "h4"
sparse[5] = "h5"
check("time rejeita array com buraco", not accepts(setTeam, { HeroUids = sparse, PetUid = "" }))
-- selene: allow(mixed_table)
check("time rejeita tabela mista", not accepts(setTeam, { HeroUids = { "h1", "", "", "", X = "y" }, PetUid = "" }))

local settings = R.UpdateSettings.Validate
check("settings válido parcial", accepts(settings, { MusicVolume = 0.5 }))
check("settings rejeita vazio", not accepts(settings, {}))
check("settings rejeita volume > 1", not accepts(settings, { SfxVolume = 1.5 }))
check("settings rejeita volume negativo", not accepts(settings, { SfxVolume = -0.1 }))
check("settings rejeita velocidade 4", not accepts(settings, { BattleSpeed = 4 }))
check("settings rejeita bool como string", not accepts(settings, { AutoBattle = "true" }))

local redeem = R.RedeemCode.Validate
local code = redeem({ Code = "launch2026", TxId = TX })
check("código normalizado", code ~= nil and code.Code == "LAUNCH2026")
check("código rejeita símbolo", not accepts(redeem, { Code = "LAUNCH-2026", TxId = TX }))
check("código rejeita controle", not accepts(redeem, { Code = "AB\0CD", TxId = TX }))
check("código rejeita longo", not accepts(redeem, { Code = string.rep("A", 100), TxId = TX }))

local merge = R.MergeDuplicates.Validate
check("merge válido", accepts(merge, { TargetUid = "h1", MaterialUids = { "h2", "h3" }, TxId = TX }))
check("merge rejeita alvo como material", not accepts(merge, { TargetUid = "h1", MaterialUids = { "h1" }, TxId = TX }))
check("merge rejeita vazio", not accepts(merge, { TargetUid = "h1", MaterialUids = {}, TxId = TX }))

local sell = R.SellUnits.Validate
local tooMany: { string } = {}
for i = 1, GameConstants.Inventory.MaxSellPerRequest + 1 do
	tooMany[i] = "h" .. i
end
check("venda rejeita acima do limite", not accepts(sell, { Uids = tooMany, TxId = TX }))

local ultimate = E.UseUltimate.Validate
check("ultimate válido", accepts(ultimate, { BattleId = "b1", Slot = 4 }))
check("ultimate rejeita slot 5 (pet)", not accepts(ultimate, { BattleId = "b1", Slot = 5 }))
check("ultimate rejeita slot 0", not accepts(ultimate, { BattleId = "b1", Slot = 0 }))

check("empty aceita {}", accepts(R.ClaimDailyLogin.Validate, {}))
check("empty aceita nil", accepts(R.ClaimDailyLogin.Validate, nil))
check("empty rejeita string", not accepts(R.ClaimDailyLogin.Validate, "x"))
check("settings AutoContinue válido", accepts(settings, { AutoContinue = "Next" }))
check("settings AutoContinue inválido", not accepts(settings, { AutoContinue = "Forever" }))
check("pet level válido", accepts(R.LevelUpPet.Validate, { PetUid = "p1", Levels = 3, TxId = TX }))
check("pet level rejeita 0", not accepts(R.LevelUpPet.Validate, { PetUid = "p1", Levels = 0, TxId = TX }))
local specCount = 0
for _ in R do
	specCount += 1
end
for _ in E do
	specCount += 1
end
check("ListSpecs cobre todos", #NetworkSchema.ListSpecs() == specCount)
check("ProfileReady existe", NetworkSchema.ServerEvents.ProfileReady ~= nil)
check(
	"template sem Trust exposto em patch",
	templateA.Account.LastStageId == "" and templateA.Settings.AutoContinue == "Repeat"
)
check("PurchaseIds é dicionário", next(templateA.Monetization.ProcessedPurchaseIds) == nil)
check("AntiAbuse fora do shared", (GameConstants :: any).AntiAbuse == nil)
check("empty rejeita chave", not accepts(R.ClaimDailyLogin.Validate, { Day = 7 }))

local okResponse = NetworkSchema.Ok({ Value = 1 })
local failResponse = NetworkSchema.Fail("Busy", "aguarde")
check("envelope ok", okResponse.Ok == true)
check("envelope fail", failResponse.Ok == false)

print(string.format("Contratos: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("testes de contrato falharam")
end
