--!strict
--[[
	Lookup.luau — Consultas de catálogo e cores de dados para a UI (Agente 5).

	Só leitura: nomes, cores de raridade/elemento e texto de recompensas. Nada aqui concede ou calcula
	recompensa; apenas descreve o que o servidor decidiu.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local EnemyCatalog = require("@game/ReplicatedStorage/Shared/Constants/EnemyCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local TitleCatalog = require("@game/ReplicatedStorage/Shared/Constants/TitleCatalog")
local BadgeCatalog = require("@game/ReplicatedStorage/Shared/Constants/BadgeCatalog")

export type RewardLine = {
	Icon: string?, -- chave de ícone (SpriteRenderer.CreateIcon)
	Text: string,
	Color: Color3?,
}

-- O luau-lsp 1.70 não indexa { [Rarity]: T }; as tabelas de GameConstants são lidas como mapas string.
local rarityColorHex: { [string]: string } = GameConstants.Rarity.ColorHex :: any
local rarityName: { [string]: string } = GameConstants.Rarity.DisplayName :: any
local rarityRank: { [string]: number } = GameConstants.Rarity.Rank :: any
local rarityBackgroundHex: { [string]: string } = GameConstants.Rarity.PortraitBackgroundHex :: any
local elementColorHex: { [string]: string } = GameConstants.Element.ColorHex :: any
local elementName: { [string]: string } = GameConstants.Element.DisplayName :: any

local ROLE_NAMES: { [string]: string } = { Tank = "Tanque", DPS = "DPS", Support = "Suporte" }
local FALLBACK_COLOR = Color3.fromHex("#A9B2CC")

local hexCache: { [string]: Color3? } = {}
local skillNames: { [string]: string }? = nil

local Lookup = {}

function Lookup.Hex(hex: string): Color3
	local cached = hexCache[hex]
	if cached ~= nil then
		return cached
	end
	local ok, color = pcall(Color3.fromHex, hex)
	local result = if ok then color else FALLBACK_COLOR
	hexCache[hex] = result
	return result
end

function Lookup.RarityColor(rarity: string): Color3
	return Lookup.Hex(rarityColorHex[rarity] or "#A9B2CC")
end

function Lookup.RarityBackground(rarity: string): Color3
	return Lookup.Hex(rarityBackgroundHex[rarity] or "#2B303B")
end

function Lookup.RarityName(rarity: string): string
	return rarityName[rarity] or rarity
end

function Lookup.RarityRank(rarity: string): number
	return rarityRank[rarity] or 0
end

function Lookup.ElementColor(element: string): Color3
	return Lookup.Hex(elementColorHex[element] or "#A9B2CC")
end

function Lookup.ElementName(element: string): string
	return elementName[element] or element
end

function Lookup.RoleName(role: string): string
	return ROLE_NAMES[role] or role
end

function Lookup.Hero(heroId: string): Types.HeroDef?
	return HeroCatalog.ById[heroId]
end

function Lookup.Pet(petId: string): Types.PetDef?
	return PetCatalog.ById[petId]
end

function Lookup.Enemy(enemyId: string): Types.EnemyDef?
	return EnemyCatalog.ById[enemyId]
end

-- HeroId, PetId ou EnemyId -> nome de exibição.
function Lookup.NameOf(defId: string): string
	local hero = HeroCatalog.ById[defId]
	if hero ~= nil then
		return hero.Name
	end
	local pet = PetCatalog.ById[defId]
	if pet ~= nil then
		return pet.Name
	end
	local enemy = EnemyCatalog.ById[defId]
	if enemy ~= nil then
		return enemy.Name
	end
	return defId
end

function Lookup.TitleName(titleId: string): string
	local def = TitleCatalog.ById[titleId]
	return if def ~= nil then def.Name else titleId
end

function Lookup.TitleColor(titleId: string): Color3
	local def = TitleCatalog.ById[titleId]
	return if def ~= nil then Lookup.Hex(def.ColorHex) else FALLBACK_COLOR
end

function Lookup.BadgeName(key: string): string
	local def = BadgeCatalog.ById[key]
	return if def ~= nil then def.Name else key
end

-- Título de RewardPopup. O servidor manda o "Reason" cru ("badge:Chave", "StageClear:story_1_10",
-- "daily_login:day3"...): nunca mostrar assim.
function Lookup.PopupTitle(title: string): string
	local key = string.match(title, "^badge:(.+)$")
	if key ~= nil then
		return "Conquista: " .. Lookup.BadgeName(key)
	end
	local prefix, rest = string.match(title, "^([%w_]+):(.*)$")
	if prefix == nil then
		return if title == "" then "Recompensa" else title
	end
	if prefix == "StageClear" then
		return "Fase concluída"
	elseif prefix == "daily_login" then
		local day = string.match(rest or "", "day(%d+)")
		return if day ~= nil then `Login diário: dia {day}` else "Login diário"
	elseif prefix == "quest" then
		return "Missão concluída"
	elseif prefix == "index_milestone" then
		return "Marco do Index"
	elseif prefix == "code" then
		return "Código resgatado"
	elseif prefix == "autosell" then
		return "Auto-venda"
	end
	return "Recompensa"
end

-- Ultimate que o combatente usa agora (a da forma despertada substitui a do herói).
function Lookup.UltimateSkill(snapshot: Types.CombatantSnapshot): Types.SkillDef?
	local hero = HeroCatalog.ById[snapshot.DefId]
	if hero == nil then
		return nil
	end
	if snapshot.IsAwakened and hero.AwakeningId ~= nil then
		local awakening = AwakeningCatalog.ById[hero.AwakeningId]
		if awakening ~= nil and awakening.Ultimate ~= nil then
			return awakening.Ultimate
		end
	end
	return hero.Ultimate
end

local function buildSkillNames(): { [string]: string }
	local names: { [string]: string } = {}
	for _, id in EnemyCatalog.Order do
		local enemy = EnemyCatalog.ById[id]
		names[enemy.Basic.Id] = enemy.Basic.Name
		local ultimate = enemy.Ultimate
		if ultimate ~= nil then
			names[ultimate.Id] = ultimate.Name
		end
		local telegraph = enemy.TelegraphSkill
		if telegraph ~= nil then
			names[telegraph.Id] = telegraph.Name
		end
	end
	return names
end

-- Nome do golpe de chefe (telegraph) a partir do SkillId.
function Lookup.EnemySkillName(skillId: string): string
	local names = skillNames
	if names == nil then
		names = buildSkillNames()
		skillNames = names
	end
	return (names :: { [string]: string })[skillId] or "Golpe carregado"
end

local function numberText(prefix: string, value: number, name: string, formatNumber: (number) -> string): string
	return `{prefix}{formatNumber(value)} {name}`
end

-- Linhas de recompensa legíveis. PremiumGems vêm fora do bundle (RewardPopup.PremiumGems).
function Lookup.RewardLines(
	bundle: Types.RewardBundle,
	premiumGems: number?,
	formatNumber: (number) -> string
): { RewardLine }
	local lines: { RewardLine } = {}
	local function add(icon: string?, text: string, color: Color3?)
		table.insert(lines, { Icon = icon, Text = text, Color = color })
	end
	if (bundle.Gold or 0) > 0 then
		add("Gold", numberText("+", bundle.Gold :: number, "Ouro", formatNumber), nil)
	end
	if (bundle.BoundGems or 0) > 0 then
		add("BoundGems", numberText("+", bundle.BoundGems :: number, "Gemas Vinculadas", formatNumber), nil)
	end
	if premiumGems ~= nil and premiumGems > 0 then
		add("PremiumGems", numberText("+", premiumGems, "Gemas Premium", formatNumber), nil)
	end
	if (bundle.MarketShards or 0) > 0 then
		add("MarketShards", numberText("+", bundle.MarketShards :: number, "Fragmentos de Mercado", formatNumber), nil)
	end
	if (bundle.AccountXp or 0) > 0 then
		add("Star", numberText("+", bundle.AccountXp :: number, "XP de conta", formatNumber), nil)
	end
	local heroIds: { string } = bundle.HeroIds or {}
	for _, heroId in heroIds do
		local hero = HeroCatalog.ById[heroId]
		if hero ~= nil then
			add("Sword", hero.Name, Lookup.RarityColor(hero.Rarity))
		end
	end
	local petIds: { string } = bundle.PetIds or {}
	for _, petId in petIds do
		local pet = PetCatalog.ById[petId]
		if pet ~= nil then
			add("Pet", pet.Name, Lookup.RarityColor(pet.Rarity))
		end
	end
	local gearIds = bundle.GearIds
	if gearIds ~= nil and #gearIds > 0 then
		add("Gift", `{#gearIds} equipamento(s)`, nil)
	end
	if bundle.TitleId ~= nil and bundle.TitleId ~= "" then
		add("Crown", "Título: " .. Lookup.TitleName(bundle.TitleId), Lookup.TitleColor(bundle.TitleId))
	end
	return lines
end

return Lookup
