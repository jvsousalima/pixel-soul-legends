--!strict
--[[
	ModeCatalog.luau — Um ModeDef por modo — Agente 3A.

	MVP: só "story" tem IsAvailableInMvp = true. Os demais estão catalogados para que Raids, World Boss,
	Infinite, Rush e PvP encaixem na Etapa 2 sem mudar contratos.
	CooldownSeconds é sempre medido no relógio global (os.time()) guardado em Profile.Cooldowns.
	[BASE: calibrar no playtest] Requisitos de nível/capítulo e cooldowns dos modos da Etapa 2.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local CombatMath = require("../Modules/CombatMath")

type ModeDef = Types.ModeDef

local function storyStageIds(): { string }
	local ids: { string } = {}
	for chapter = 1, GameConstants.Progression.StoryChapters do
		for stage = 1, GameConstants.Progression.StagesPerChapter do
			table.insert(ids, string.format("story_%d_%d", chapter, stage))
		end
	end
	return ids
end

local function mode(
	id: string,
	kind: Types.ModeKind,
	name: string,
	description: string,
	unlockLevel: number,
	unlockChapter: number,
	cooldownSeconds: number,
	maxPlayers: number,
	difficulty: Types.RaidDifficulty?,
	stageIds: { string },
	available: boolean
): ModeDef
	return {
		Id = id,
		Kind = kind,
		Name = name,
		Description = description,
		UnlockAccountLevel = unlockLevel,
		UnlockChapter = unlockChapter,
		CooldownSeconds = cooldownSeconds,
		MaxPlayers = maxPlayers,
		Difficulty = difficulty,
		StageIds = stageIds,
		IsAvailableInMvp = available,
	}
end

local modes: { ModeDef } = {
	mode(
		"story",
		"Story",
		"Campanha",
		"10 capítulos de 10 estágios. Cada capítulo termina num chefe com janela de Interrupt.",
		1,
		0,
		0,
		1,
		nil,
		storyStageIds(),
		true
	),
	mode(
		"raid_normal",
		"Raid",
		"Raid Normal",
		"Raid cooperativa de até 4 jogadores contra um chefe de equipamento.",
		20,
		3,
		3600,
		4,
		"Normal",
		{},
		false
	),
	mode(
		"raid_hard",
		"Raid",
		"Raid Difícil",
		"Raid cooperativa com janelas de Interrupt mais exigentes.",
		30,
		5,
		7200,
		4,
		"Hard",
		{},
		false
	),
	mode(
		"raid_nightmare",
		"Raid",
		"Raid Pesadelo",
		"Raid de endgame com telegraphs encadeados.",
		45,
		8,
		14400,
		4,
		"Nightmare",
		{},
		false
	),
	mode(
		"raid_abyss",
		"Raid",
		"Raid Abismo",
		"A raid mais difícil: recompensas de Mythic e materiais de Reforge.",
		60,
		10,
		21600,
		4,
		"Abyss",
		{},
		false
	),
	mode(
		"world_boss",
		"WorldBoss",
		"World Boss Global",
		"Chefe global sincronizado entre todos os servidores (inclusive VIP Servers).",
		25,
		5,
		43200,
		24,
		nil,
		{},
		false
	),
	mode(
		"infinite",
		"Infinite",
		"Modo Infinito",
		"Ondas sem fim com dificuldade crescente.",
		30,
		5,
		0,
		1,
		nil,
		{},
		false
	),
	mode(
		"boss_rush",
		"BossRush",
		"Boss Rush",
		"Enfrente todos os chefes da campanha em sequência.",
		35,
		10,
		14400,
		1,
		nil,
		{},
		false
	),
	mode(
		"elemental_rush",
		"ElementalRush",
		"Elemental Rush",
		"Ondas de um único elemento: monte o time certo.",
		30,
		6,
		14400,
		1,
		nil,
		{},
		false
	),
	mode("pvp_duel", "PvP", "Duelo PvP", "Duelos assíncronos entre times de jogadores.", 25, 5, 0, 2, nil, {}, false),
}

return CombatMath.BuildCatalog(modes, function(def: ModeDef): string
	return def.Id
end)
