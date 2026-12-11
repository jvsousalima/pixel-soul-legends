--!strict
--[[
	TitleCatalog.luau — Títulos cosméticos equipáveis (Agente 3B).

	- Módulo puro e congelado (Types.Catalog<TitleDef>).
	- Fontes: badges (BadgeCatalog.TitleId) e loja (os 3 títulos de prestígio vendidos pelo
	  MonetizationCatalog do Agente 1: title_brass_baron, title_star_cartographer, title_eclipse_regent).
	- Títulos não dão poder: são sink de endgame sem power creep (CLAUDE.md §2.2.4).
]]

local Types = require("../Types")

type TitleDef = Types.TitleDef

local definitions: { TitleDef } = {
	-- Títulos de prestígio vendidos na loja (ids combinados com o Agente 1: NÃO mudar).
	{
		Id = "title_brass_baron",
		Name = "Lorde da Brasa",
		ColorHex = "#C8963C",
		Description = "Prestígio do Clã da Brasa: chamas que nunca se apagam.",
	},
	{
		Id = "title_star_cartographer",
		Name = "Caçador de Cometas",
		ColorHex = "#F5D45B",
		Description = "Persegue cometas pela Ordem do Alvorecer.",
	},
	{
		Id = "title_eclipse_regent",
		Name = "Regente do Eclipse",
		ColorHex = "#7C86D6",
		Description = "Governa a Seita do Eclipse entre as sombras.",
	},
	-- Títulos concedidos por badges.
	{
		Id = "title_gear_pilgrim",
		Name = "Peregrino do Dojo",
		ColorHex = "#5BBF4A",
		Description = "Concluiu o Capítulo 5 da campanha.",
	},
	{
		Id = "title_celestial_conqueror",
		Name = "Conquistador Celestial",
		ColorHex = "#F2A51A",
		Description = "Concluiu os 10 capítulos da campanha.",
	},
	{
		Id = "title_apprentice_tinker",
		Name = "Novato Promissor",
		ColorHex = "#3AA0F2",
		Description = "Alcançou o nível de conta 25.",
	},
	{
		Id = "title_master_artificer",
		Name = "Mestre do Dojo",
		ColorHex = "#F2643A",
		Description = "Alcançou o nível de conta 50.",
	},
	{
		Id = "title_awakened_spark",
		Name = "Faísca Desperta",
		ColorHex = "#F5D45B",
		Description = "Despertou um herói pela primeira vez.",
	},
	{
		Id = "title_raid_breaker",
		Name = "Quebra-Raid",
		ColorHex = "#E0344F",
		Description = "Concluiu a primeira Raid.",
	},
	{
		Id = "title_abyss_walker",
		Name = "Andarilho do Abismo",
		ColorHex = "#17B3A3",
		Description = "Concluiu a Raid Abyss.",
	},
	{
		Id = "title_endless_vigil",
		Name = "Vigília Infinita",
		ColorHex = "#A8B0BC",
		Description = "Chegou à onda 50 do Modo Infinito.",
	},
	{
		Id = "title_titan_challenger",
		Name = "Desafiante do Colosso",
		ColorHex = "#E0344F",
		Description = "Participou de um World Boss.",
	},
	{
		Id = "title_guild_veteran",
		Name = "Veterano da Guilda",
		ColorHex = "#2E9E8F",
		Description = "Título exclusivo da Loja da Guilda.",
	},
	{
		Id = "title_duelist_gold",
		Name = "Duelista Dourado",
		ColorHex = "#F2A51A",
		Description = "Venceu 10 duelos PvP.",
	},
	{
		Id = "title_mythic_seeker",
		Name = "Caçador de Mitos",
		ColorHex = "#E0344F",
		Description = "Obteve uma unidade Mítica.",
	},
	{
		Id = "title_secret_keeper",
		Name = "Guardião do Segredo",
		ColorHex = "#17B3A3",
		Description = "Obteve uma unidade Secreta ou Divina.",
	},
	{
		Id = "title_shiny_whisperer",
		Name = "Sussurrador de Brilhos",
		ColorHex = "#FFF1B8",
		Description = "Chocou um pet Shiny.",
	},
	{
		Id = "title_archivist",
		Name = "Arquivista dos Heróis",
		ColorHex = "#3D8BE0",
		Description = "Completou 50% do Index.",
	},
	{
		Id = "title_guild_comrade",
		Name = "Camarada de Guilda",
		ColorHex = "#5BBF4A",
		Description = "Entrou em uma guilda.",
	},
	{
		Id = "title_faithful_visitor",
		Name = "Visitante Fiel",
		ColorHex = "#8C6BB8",
		Description = "Fez login por 7 dias consecutivos.",
	},
}

local byId: { [string]: TitleDef } = {}
local order: { string } = {}

for _, definition in definitions do
	assert(byId[definition.Id] == nil, "TitleCatalog: id duplicado " .. definition.Id)
	table.freeze(definition)
	byId[definition.Id] = definition
	table.insert(order, definition.Id)
end

local catalog: Types.Catalog<TitleDef> = {
	ById = table.freeze(byId),
	Order = table.freeze(order),
}

return table.freeze(catalog)
