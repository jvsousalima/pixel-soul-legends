--!strict
--[[
	CodeCatalog.luau — Códigos promocionais (Agente 2).

	Vive no SERVIDOR de propósito: a lista de códigos nunca é replicada ao cliente.
	Recompensas só BoundGems + Gold (+ AccountXp). Nunca PremiumGems nem MarketShards.
	Tudo nasce Soulbound (o CodeService também força ForceSoulbound).
	Chave = Code em MAIÚSCULAS, somente [A-Z0-9].
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")

local entries: { Types.CodeDef } = {
	-- Lançamento
	{
		Code = "PIXELSOUL",
		RequiredLevel = 1,
		RequiredChapter = 0,
		ExpiresAt = 0,
		Reward = { BoundGems = 300, Gold = 5000, Soulbound = true }, -- [BASE: calibrar no playtest]
	},
	{
		Code = "LAUNCHDAY",
		RequiredLevel = 1,
		RequiredChapter = 0,
		ExpiresAt = 0,
		Reward = { BoundGems = 200, Gold = 3000, AccountXp = 100, Soulbound = true }, -- [BASE: calibrar no playtest]
	},
	-- Marcos (nível + capítulo; níveis = GameConstants.Codes.MilestoneLevels)
	{
		Code = "SOULRISE15",
		RequiredLevel = 15,
		RequiredChapter = 2,
		ExpiresAt = 0,
		Reward = { BoundGems = 400, Gold = 10000, Soulbound = true }, -- [BASE: calibrar no playtest]
	},
	{
		Code = "SOULRISE30",
		RequiredLevel = 30,
		RequiredChapter = 4,
		ExpiresAt = 0,
		Reward = { BoundGems = 600, Gold = 25000, AccountXp = 500, Soulbound = true }, -- [BASE: calibrar no playtest]
	},
	{
		Code = "SOULRISE45",
		RequiredLevel = 45,
		RequiredChapter = 6,
		ExpiresAt = 0,
		Reward = { BoundGems = 800, Gold = 60000, AccountXp = 1000, Soulbound = true }, -- [BASE: calibrar no playtest]
	},
	{
		Code = "SOULRISE55",
		RequiredLevel = 55,
		RequiredChapter = 8,
		ExpiresAt = 0,
		Reward = { BoundGems = 1000, Gold = 120000, AccountXp = 2000, Soulbound = true }, -- [BASE: calibrar no playtest]
	},
}

local byId: { [string]: Types.CodeDef } = {}
local order: { string } = {}
for _, def in entries do
	table.freeze(def.Reward)
	byId[def.Code] = table.freeze(def)
	table.insert(order, def.Code)
end

local catalog: Types.Catalog<Types.CodeDef> = {
	ById = table.freeze(byId),
	Order = table.freeze(order),
}

return table.freeze(catalog)
