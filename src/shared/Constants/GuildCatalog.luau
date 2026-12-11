--!strict
--[[
	GuildCatalog.luau — Missões semanais, Guild Boss, Loja e regras puras de texto das Guildas (Agente 2, Wave 3).

	Módulo PURO e congelado (sem estado, sem I/O):
	- Semana = floor(os.time() / GameConstants.Guild.WeekSeconds); dia = floor(os.time() / 86400).
	- 3 missões semanais agregadas da guilda (progresso somado por todos os membros); o resgate é individual e vive no
	  PERFIL (Guild.MissionClaims[id] = weekId).
	- Guild Boss diário: HP agregado dos membros, teto de dano creditado por entrada (anti-exploit), bônus ao derrotar.
	- Loja: troca pontos de contribuição por BoundGems, Crest Soulbound e um título cosmético (único).
	- Validação de nome/tag: formato + lista curta de palavras bloqueadas (o filtro do TextService é aplicado no
	  servidor em cima disto; aqui nunca se aceita texto sem as duas camadas).
	[BASE: calibrar no playtest] Metas, custos da loja, teto por entrada e bônus.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")

local G = GameConstants.Guild

export type MissionMetric = "DonatedGold" | "BattlesWon" | "BossDamage"

export type MissionDef = {
	Id: string,
	Name: string,
	Description: string,
	Metric: MissionMetric,
	Target: number,
	Reward: Types.RewardBundle,
	Points: number, -- pontos de contribuição extras ao resgatar
}

export type ShopItemDef = {
	Id: string,
	Name: string,
	Description: string,
	Cost: number,
	Reward: Types.RewardBundle?,
	CrestId: string?, -- Crest entregue Soulbound
	CosmeticTitleId: string?, -- título único (compra uma vez)
	-- Teto de compras por semana (por jogador, guardado no perfil em MissionClaims["shop:<id>"]). nil = sem teto.
	WeeklyLimit: number?,
}

local GuildCatalog = {}

-- =====================================================================
-- Tempo
-- =====================================================================

function GuildCatalog.WeekId(now: number): number
	return math.floor(now / G.WeekSeconds)
end

function GuildCatalog.DayKey(now: number): number
	return math.floor(now / 86400)
end

-- =====================================================================
-- Missões semanais
-- =====================================================================

-- Cada membro conta no máximo isto de vitórias por semana para a missão de batalhas (anti auto-farm).
-- Conta mínima (nível) para criar/entrar em guilda: barra alts recém-criados.
GuildCatalog.MinAccountLevel = 10
GuildCatalog.MaxWinsPerMemberPerWeek = 30
-- Teto de ouro doado (e portanto de pontos por ouro) por membro e semana.
GuildCatalog.WeeklyGoldCapPerMember = 300000
-- Intervalo (relógio real) entre envios das vitórias acumuladas ao store.
GuildCatalog.WinFlushSeconds = 20
-- Intervalo da releitura cross-server das guildas com membros online neste servidor.
GuildCatalog.RefreshSeconds = 60
-- Cache só de exibição (GetGuild); toda mutação lê o store.
GuildCatalog.ViewCacheSeconds = 5

local missionList: { MissionDef } = {
	{
		Id = "donate_gold",
		Name = "Cofre da Guilda",
		Description = "Doem ouro à guilda (600.000 no total).",
		Metric = "DonatedGold",
		Target = 600000,
		Reward = { BoundGems = 60, Gold = 20000 },
		Points = 40,
	},
	{
		Id = "win_battles",
		Name = "Marcha de Vitórias",
		Description = "Vençam 150 batalhas somando todos os membros.",
		Metric = "BattlesWon",
		Target = 150,
		Reward = { BoundGems = 50, Gold = 15000 },
		Points = 30,
	},
	{
		Id = "boss_damage",
		Name = "Caçadores do Colosso",
		Description = "Causem 3.000.000 de dano no Guild Boss.",
		Metric = "BossDamage",
		Target = 3000000,
		Reward = { BoundGems = 80, Gold = 25000 },
		Points = 50,
	},
}

local missionById: { [string]: MissionDef } = {}
for _, mission in missionList do
	assert(missionById[mission.Id] == nil, "GuildCatalog: missão duplicada " .. mission.Id)
	table.freeze(mission.Reward)
	table.freeze(mission)
	missionById[mission.Id] = mission
end

GuildCatalog.Missions = table.freeze(missionList)
GuildCatalog.MissionById = table.freeze(missionById)

-- =====================================================================
-- Guild Boss
-- =====================================================================

GuildCatalog.Boss = table.freeze({
	Name = "Colosso da Escória",
	RaidTemplateId = "ember_sanctum", -- reaproveita o chefe e o Telegraph de uma raid existente
	Difficulty = "Normal",
	ArenaThemeId = "arena_solar_forge",
	-- Teto de dano creditado por entrada (10% do HP): o chefe exige vários membros.
	MaxCreditPerEntry = math.floor(G.BossMaxHp * 0.1),
	-- Quem dá o golpe final recebe este bônus; a guilda recebe progresso extra na missão de dano.
	DefeatBonusReward = table.freeze({ BoundGems = 40 } :: Types.RewardBundle),
	DefeatBonusPoints = 60,
	DefeatMissionBonusFraction = 0.25, -- fração de BossMaxHp somada à missão boss_damage
})

-- Pontos de contribuição ganhos com `damage` de dano (teto por entrada).
function GuildCatalog.BossPoints(damage: number): number
	if damage ~= damage or damage <= 0 or damage == math.huge then
		return 0
	end
	return math.min(G.BossMaxPointsPerEntry, math.floor(damage / G.BossPointsPerDamage))
end

-- =====================================================================
-- Contribuição de ouro
-- =====================================================================

-- Pontos por `gold` doados (só múltiplos inteiros de ContributionGoldPerPoint contam).
function GuildCatalog.PointsForGold(gold: number): number
	if gold ~= gold or gold <= 0 or gold == math.huge then
		return 0
	end
	return math.floor(gold / G.ContributionGoldPerPoint)
end

-- =====================================================================
-- Loja da Guilda
-- =====================================================================

local shopList: { ShopItemDef } = {
	{
		Id = "gems_small",
		Name = "Pacote de Gemas Vinculadas",
		Description = "100 BoundGems.",
		Cost = 300,
		Reward = { BoundGems = 100 },
		WeeklyLimit = 2, -- 200 BoundGems/semana no máximo por esta via
	},
	{
		Id = "gems_large",
		Name = "Baú de Gemas Vinculadas",
		Description = "350 BoundGems.",
		Cost = 1000,
		Reward = { BoundGems = 350 },
		WeeklyLimit = 1,
	},
	{
		Id = "crest_bronze",
		Name = "Brasão do Sigilo de Bronze (Soulbound)",
		Description = "Um Crest Raro vinculado à sua conta.",
		Cost = 800,
		CrestId = "bronze_sigil_crest",
	},
	{
		Id = "crest_silver",
		Name = "Brasão do Dragão de Prata (Soulbound)",
		Description = "Um Crest Épico vinculado à sua conta.",
		Cost = 2500,
		CrestId = "silver_dragon_crest",
	},
	{
		Id = "title_guild_prestige",
		Name = "Título: Desafiante de Titãs",
		Description = "Título cosmético exclusivo (compra única).",
		Cost = 1500,
		CosmeticTitleId = "title_titan_challenger",
	},
}

local shopById: { [string]: ShopItemDef } = {}
for _, item in shopList do
	assert(shopById[item.Id] == nil, "GuildCatalog: item de loja duplicado " .. item.Id)
	if item.Reward ~= nil then
		table.freeze(item.Reward)
	end
	table.freeze(item)
	shopById[item.Id] = item
end

GuildCatalog.ShopItems = table.freeze(shopList)
GuildCatalog.ShopById = table.freeze(shopById)

-- =====================================================================
-- Texto: normalização, unicidade e lista de bloqueio
-- =====================================================================

-- Palavras que bloqueiam por substring (após normalizar leetspeak, sem espaços/símbolos).
local BLOCKED_SUBSTRINGS: { string } = {
	"fuck",
	"shit",
	"bitch",
	"nigg",
	"nazi",
	"hitler",
	"porn",
	"caralho",
	"merda",
	"porra",
	"viado",
	"roblox",
	"admin",
	"moderator",
}

-- Palavras curtas que só bloqueiam como palavra inteira (evita falso positivo em "Grapes", "Sussex").
local BLOCKED_TOKENS: { [string]: boolean } = {
	sex = true,
	rape = true,
	cum = true,
	ass = true,
	dick = true,
	cock = true,
	mod = true,
	gm = true,
	cu = true,
	puta = true,
	fdp = true,
}

local LEET: { [string]: string } = {
	["0"] = "o",
	["1"] = "i",
	["3"] = "e",
	["4"] = "a",
	["5"] = "s",
	["7"] = "t",
	["@"] = "a",
	["$"] = "s",
}

local function leetNormalize(text: string): string
	local lowered = string.lower(text)
	return (string.gsub(lowered, "[013457@$]", function(char: string): string
		return LEET[char] or char
	end))
end

-- true se o texto contém palavra proibida (substring no texto compactado ou token inteiro).
function GuildCatalog.ContainsBlockedWord(text: string): boolean
	local normalized = leetNormalize(text)
	local compact = string.gsub(normalized, "[^%a]", "")
	for _, word in BLOCKED_SUBSTRINGS do
		if string.find(compact, word, 1, true) ~= nil then
			return true
		end
	end
	for token in string.gmatch(normalized, "%a+") do
		if BLOCKED_TOKENS[token] == true then
			return true
		end
	end
	return false
end

-- Chave de unicidade (case-insensitive, sem espaços): "Iron  Fox" e "ironfox" colidem.
function GuildCatalog.NameKey(name: string): string
	return (string.gsub(string.lower(name), "%s", ""))
end

function GuildCatalog.TagKey(tag: string): string
	return string.lower(tag)
end

-- Valida o formato do nome. Retorna (nome, nil) ou (nil, motivo).
function GuildCatalog.ValidateName(name: string): (string?, string?)
	if #name < G.NameMinLength or #name > G.NameMaxLength then
		return nil, `o nome deve ter entre {G.NameMinLength} e {G.NameMaxLength} caracteres`
	end
	if string.match(name, "^[%w ]+$") == nil then
		return nil, "o nome só aceita letras, números e espaços"
	end
	if
		string.match(name, "^ ") ~= nil
		or string.match(name, " $") ~= nil
		or string.find(name, "  ", 1, true) ~= nil
	then
		return nil, "o nome não pode ter espaços sobrando"
	end
	if string.match(name, "%a") == nil then
		return nil, "o nome precisa de pelo menos uma letra"
	end
	if GuildCatalog.ContainsBlockedWord(name) then
		return nil, "nome não permitido"
	end
	return name, nil
end

-- Valida o formato da tag (maiúsculas). Retorna (tag, nil) ou (nil, motivo).
function GuildCatalog.ValidateTag(tag: string): (string?, string?)
	local upper = string.upper(tag)
	if #upper < G.TagMinLength or #upper > G.TagMaxLength then
		return nil, `a tag deve ter entre {G.TagMinLength} e {G.TagMaxLength} caracteres`
	end
	if string.match(upper, "^%w+$") == nil then
		return nil, "a tag só aceita letras e números"
	end
	if string.match(upper, "%a") == nil then
		return nil, "a tag precisa de pelo menos uma letra"
	end
	if GuildCatalog.ContainsBlockedWord(upper) then
		return nil, "tag não permitida"
	end
	return upper, nil
end

return table.freeze(GuildCatalog)
