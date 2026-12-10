--!strict
--[[
	BadgeCatalog.luau — 21 Badges em 5 pilares (CLAUDE.md §2.3) (Agente 3B).

	- Módulo puro e congelado (Types.Catalog<BadgeDef>); a chave estável (Key) identifica a badge no
	  perfil (Badges.Awarded[Key]) e na UI.
	- BadgeId = 0 em todas: o Creator Hub ainda não tem os ids. O BadgeAwardService emite um aviso
	  limpo (uma vez por chave) e concede a recompensa interna normalmente (útil no Studio).
	- Badges de Raid / World Boss / PvP / Guilda / Modo Infinito só disparam na Etapa 2, mas já
	  existem no catálogo e leem os campos de ProfileData.Stats/Guild.
	- Valores de recompensa marcados [BASE: calibrar no playtest] (BoundGems e Gold; sem PremiumGems).
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")

type BadgeDef = Types.BadgeDef

-- [BASE: calibrar no playtest] Todas as recompensas abaixo, exceto FirstVictory (aprovada no Gate 1).
local definitions: { BadgeDef } = {
	-- Onboarding (primeiros 15 minutos)
	{
		Key = "FirstSummon",
		BadgeId = 0,
		Name = "Primeira Invocação",
		Description = "Realize seu primeiro Summon.",
		Pillar = "Onboarding",
		Reward = { Gold = 300, BoundGems = 20 },
	},
	{
		Key = "FirstVictory",
		BadgeId = 0,
		Name = "Primeira Vitória",
		Description = "Vença sua primeira batalha.",
		Pillar = "Onboarding",
		-- APROVADO Gate 1: 300 iniciais + 150 = primeiro Summon 10x (450 gemas).
		Reward = { BoundGems = GameConstants.Currency.FirstVictoryBoundGems },
	},
	{
		Key = "FullTeam",
		BadgeId = 0,
		Name = "Time Completo",
		Description = "Monte um time com 4 heróis e 1 pet.",
		Pillar = "Onboarding",
		Reward = { Gold = 500, BoundGems = 30 },
	},
	{
		Key = "FirstPetHatched",
		BadgeId = 0,
		Name = "Primeiro Pet",
		Description = "Choque seu primeiro pet.",
		Pillar = "Onboarding",
		Reward = { Gold = 400, BoundGems = 30 },
	},
	-- Progressão
	{
		Key = "Chapter1",
		BadgeId = 0,
		Name = "Capítulo 1 Concluído",
		Description = "Conclua o Capítulo 1 da campanha.",
		Pillar = "Progression",
		Reward = { Gold = 1000, BoundGems = 50 },
	},
	{
		Key = "Chapter5",
		BadgeId = 0,
		Name = "Capítulo 5 Concluído",
		Description = "Conclua o Capítulo 5 da campanha.",
		Pillar = "Progression",
		Reward = { Gold = 5000, BoundGems = 100 },
		TitleId = "title_gear_pilgrim",
	},
	{
		Key = "Chapter10",
		BadgeId = 0,
		Name = "Capítulo 10 Concluído",
		Description = "Conclua os 10 capítulos da campanha.",
		Pillar = "Progression",
		Reward = { Gold = 20000, BoundGems = 300 },
		TitleId = "title_celestial_conqueror",
	},
	{
		Key = "Level25",
		BadgeId = 0,
		Name = "Nível 25",
		Description = "Alcance o nível de conta 25.",
		Pillar = "Progression",
		Reward = { Gold = 5000, BoundGems = 100 },
		TitleId = "title_apprentice_tinker",
	},
	{
		Key = "Level50",
		BadgeId = 0,
		Name = "Nível 50",
		Description = "Alcance o nível de conta 50.",
		Pillar = "Progression",
		Reward = { Gold = 25000, BoundGems = 250 },
		TitleId = "title_master_artificer",
	},
	{
		Key = "FirstAwakening",
		BadgeId = 0,
		Name = "Primeiro Despertar",
		Description = "Desperte um herói pela primeira vez.",
		Pillar = "Progression",
		Reward = { Gold = 5000, BoundGems = 150 },
		TitleId = "title_awakened_spark",
	},
	-- Maestria / Endgame (Etapa 2: os contadores já existem em ProfileData.Stats)
	{
		Key = "FirstRaid",
		BadgeId = 0,
		Name = "Primeira Raid",
		Description = "Conclua sua primeira Raid.",
		Pillar = "Mastery",
		Reward = { Gold = 5000, BoundGems = 100 },
		TitleId = "title_raid_breaker",
	},
	{
		Key = "AbyssRaid",
		BadgeId = 0,
		Name = "Raid Abyss",
		Description = "Conclua uma Raid na dificuldade Abyss.",
		Pillar = "Mastery",
		Reward = { Gold = 20000, BoundGems = 300 },
		TitleId = "title_abyss_walker",
	},
	{
		Key = "InfiniteWave50",
		BadgeId = 0,
		Name = "Onda 50",
		Description = "Chegue à onda 50 do Modo Infinito.",
		Pillar = "Mastery",
		Reward = { Gold = 10000, BoundGems = 200 },
		TitleId = "title_endless_vigil",
	},
	{
		Key = "WorldBossParticipant",
		BadgeId = 0,
		Name = "Desafiante do Titã",
		Description = "Participe de um World Boss.",
		Pillar = "Mastery",
		Reward = { Gold = 5000, BoundGems = 100 },
		TitleId = "title_titan_challenger",
	},
	{
		Key = "PvPWins10",
		BadgeId = 0,
		Name = "Duelista",
		Description = "Vença 10 duelos PvP.",
		Pillar = "Mastery",
		Reward = { Gold = 5000, BoundGems = 150 },
		TitleId = "title_duelist_gold",
	},
	-- Coleção / Sorte
	{
		Key = "MythicUnit",
		BadgeId = 0,
		Name = "Lenda Viva",
		Description = "Obtenha uma unidade Mítica.",
		Pillar = "Collection",
		Reward = { Gold = 5000, BoundGems = 100 },
		TitleId = "title_mythic_seeker",
	},
	{
		Key = "SecretOrDivineUnit",
		BadgeId = 0,
		Name = "Segredo Revelado",
		Description = "Obtenha uma unidade Secreta ou Divina.",
		Pillar = "Collection",
		Reward = { Gold = 15000, BoundGems = 250 },
		TitleId = "title_secret_keeper",
	},
	{
		Key = "ShinyPet",
		BadgeId = 0,
		Name = "Brilho Raro",
		Description = "Choque um pet Shiny.",
		Pillar = "Collection",
		Reward = { Gold = 5000, BoundGems = 150 },
		TitleId = "title_shiny_whisperer",
	},
	{
		Key = "IndexHalf",
		BadgeId = 0,
		Name = "Meio Bestiário",
		Description = "Complete 50% do Index.",
		Pillar = "Collection",
		Reward = { Gold = 10000, BoundGems = 300 },
		TitleId = "title_archivist",
	},
	-- Social / Retenção
	{
		Key = "JoinGuild",
		BadgeId = 0,
		Name = "Companheiro de Guilda",
		Description = "Entre em uma guilda.",
		Pillar = "Social",
		Reward = { Gold = 2000, BoundGems = 50 },
		TitleId = "title_guild_comrade",
	},
	{
		Key = "Login7Days",
		BadgeId = 0,
		Name = "Semana Fiel",
		Description = "Faça login por 7 dias consecutivos.",
		Pillar = "Social",
		Reward = { Gold = 3000, BoundGems = 150 },
		TitleId = "title_faithful_visitor",
	},
}

local byKey: { [string]: BadgeDef } = {}
local order: { string } = {}

for _, definition in definitions do
	assert(byKey[definition.Key] == nil, "BadgeCatalog: chave duplicada " .. definition.Key)
	table.freeze(definition.Reward)
	table.freeze(definition)
	byKey[definition.Key] = definition
	table.insert(order, definition.Key)
end

local catalog: Types.Catalog<BadgeDef> = {
	ById = table.freeze(byKey),
	Order = table.freeze(order),
}

return table.freeze(catalog)
