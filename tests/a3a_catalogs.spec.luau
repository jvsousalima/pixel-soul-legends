--!strict
--[[
	Integridade dos catálogos do Agente 3A. Rodar: lune run tests/a3a_catalogs.spec.luau
]]

local GameConstants = require("../src/shared/Constants/GameConstants")
local CombatMath = require("../src/shared/Modules/CombatMath")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local AwakeningCatalog = require("../src/shared/Constants/AwakeningCatalog")
local TeamUpCatalog = require("../src/shared/Constants/TeamUpCatalog")
local PetCatalog = require("../src/shared/Constants/PetCatalog")
local EnemyCatalog = require("../src/shared/Constants/EnemyCatalog")
local ModeCatalog = require("../src/shared/Constants/ModeCatalog")
local StageCatalog = require("../src/shared/Constants/StageCatalog")
local TitleCatalog = require("../src/shared/Constants/TitleCatalog")
local Types = require("../src/shared/Types")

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

local function checkCatalog(name: string, catalog: Types.Catalog<any>)
	check(
		name .. ": congelado",
		table.isfrozen(catalog) and table.isfrozen(catalog.ById) and table.isfrozen(catalog.Order)
	)
	local seen: { [string]: boolean } = {}
	local consistent = true
	for _, id in catalog.Order do
		if catalog.ById[id] == nil or seen[id] then
			consistent = false
		end
		seen[id] = true
	end
	local count = 0
	for _ in catalog.ById do
		count += 1
	end
	check(name .. ": Order e ById consistentes", consistent and count == #catalog.Order)
end

checkCatalog("Hero", HeroCatalog)
checkCatalog("Awakening", AwakeningCatalog)
checkCatalog("TeamUp", TeamUpCatalog)
checkCatalog("Pet", PetCatalog)
checkCatalog("Enemy", EnemyCatalog)
checkCatalog("Mode", ModeCatalog)
checkCatalog("Stage", StageCatalog)

local function validSkill(skill: Types.SkillDef?, expectedKind: Types.SkillKind): boolean
	if skill == nil then
		return false
	end
	if skill.Kind ~= expectedKind or skill.Id == "" or skill.Name == "" then
		return false
	end
	if expectedKind == "Ultimate" and skill.EnergyCost > GameConstants.Combat.MaxEnergy then
		return false
	end
	for _, effect in skill.Effects do
		if effect.Chance <= 0 or effect.Chance > 1 or effect.DurationTicks < 0 then
			return false
		end
	end
	return skill.PowerMultiplier >= 0 and skill.HealMultiplier >= 0
end

-- Heróis
check("22 heróis", #HeroCatalog.Order == 22)
local rarities: { [string]: number } = {}
local elements: { [string]: number } = {}
local roles: { [string]: number } = {}
local skillIds: { [string]: boolean } = {}
local skillsOk = true
for _, id in HeroCatalog.Order do
	local def = HeroCatalog.ById[id]
	rarities[def.Rarity] = (rarities[def.Rarity] or 0) + 1
	elements[def.Element] = (elements[def.Element] or 0) + 1
	roles[def.Role] = (roles[def.Role] or 0) + 1
	check(id .. ": id coerente", def.Id == id and def.SpriteKey == id)
	check(id .. ": facção", def.Faction == GameConstants.Element.Faction[def.Element])
	check(id .. ": summonable", def.IsSummonable)
	if not validSkill(def.Basic, "Basic") or not validSkill(def.Ultimate, "Ultimate") then
		skillsOk = false
	end
	if def.Passive ~= nil and not validSkill(def.Passive, "Passive") then
		skillsOk = false
	end
	local heroSkills: { Types.SkillDef } = { def.Basic, def.Ultimate }
	if def.Passive ~= nil then
		table.insert(heroSkills, def.Passive)
	end
	for _, skill in heroSkills do
		if skillIds[skill.Id] then
			skillsOk = false
		end
		skillIds[skill.Id] = true
	end
	if def.AwakeningId ~= nil then
		local awakening = AwakeningCatalog.ById[def.AwakeningId]
		check(id .. ": awakening existe", awakening ~= nil)
		if awakening ~= nil then
			check(id .. ": awakening aponta de volta", awakening.HeroId == id and awakening.Id == id .. "_awakened")
		end
	end
	check(
		id .. ": stats positivos",
		def.BaseStats.Attack > 0 and def.BaseStats.MaxHp > 0 and def.GrowthPerLevel.MaxHp > 0
	)
end
check("skills válidas e únicas", skillsOk)
for _, rarity in GameConstants.Rarity.Order do
	check("raridade presente: " .. rarity, (rarities[rarity] or 0) >= 1)
end
-- Luz e Trevas ganharam o Saint Envoy e o Shade Tamer (Secret): 5 heróis; os demais elementos têm 4.
local expectedPerElement: { [string]: number } = { Fire = 4, Water = 4, Nature = 4, Light = 5, Dark = 5 }
for _, element in GameConstants.Element.Order do
	check(
		"elemento com " .. tostring(expectedPerElement[element]) .. " heróis: " .. element,
		elements[element] == expectedPerElement[element]
	)
end
for _, role in { "Tank", "DPS", "Support" } do
	check("papel presente: " .. role, (roles[role] or 0) >= 1)
end
check("há Secret", (rarities.Secret or 0) >= 1)
check("há Divine", (rarities.Divine or 0) >= 1)

local rune = HeroCatalog.ById.rune_tinkerer
check(
	"rune_tinkerer Epic/Nature/Support",
	rune ~= nil and rune.Rarity == "Epic" and rune.Element == "Nature" and rune.Role == "Support"
)
check("rune_tinkerer tem Awakening", rune ~= nil and rune.AwakeningId == "rune_tinkerer_awakened")
local weaver = HeroCatalog.ById.chrono_weaver
check(
	"chrono_weaver Rare/Water/Support",
	weaver ~= nil and weaver.Rarity == "Rare" and weaver.Element == "Water" and weaver.Role == "Support"
)
local envoy = HeroCatalog.ById.saint_envoy
check(
	"saint_envoy Secret/Light/Support com Awakening",
	envoy ~= nil
		and envoy.Rarity == "Secret"
		and envoy.Element == "Light"
		and envoy.Role == "Support"
		and envoy.AwakeningId == "saint_envoy_awakened"
)
local tamer = HeroCatalog.ById.shade_tamer
check(
	"shade_tamer Secret/Dark/DPS com Awakening",
	tamer ~= nil
		and tamer.Rarity == "Secret"
		and tamer.Element == "Dark"
		and tamer.Role == "DPS"
		and tamer.AwakeningId == "shade_tamer_awakened"
)
check(
	"shade_tamer: Ultimate AoE que interrompe e reforça aliados",
	tamer ~= nil
		and tamer.Ultimate.Target == "AllEnemies"
		and tamer.Ultimate.CanInterrupt
		and #tamer.Ultimate.Effects >= 2
)
local arbiter = HeroCatalog.ById.astral_arbiter
check(
	"astral_arbiter Divine/Light/DPS",
	arbiter ~= nil and arbiter.Rarity == "Divine" and arbiter.Element == "Light" and arbiter.Role == "DPS"
)

-- Awakenings
check("10 awakenings", #AwakeningCatalog.Order == 10)
local awakeningCount = 0
for _, id in HeroCatalog.Order do
	if HeroCatalog.ById[id].AwakeningId ~= nil then
		awakeningCount += 1
	end
end
check("10 heróis apontam para awakening", awakeningCount == 10)
for _, id in AwakeningCatalog.Order do
	local def = AwakeningCatalog.ById[id]
	local heroDef = HeroCatalog.ById[def.HeroId]
	check(id .. ": herói existe e aponta", heroDef ~= nil and heroDef.AwakeningId == id)
	check(id .. ": ultimate válida", validSkill(def.Ultimate, "Ultimate"))
	check(id .. ": multiplicador > 1", def.StatMultiplier > 1)
	check(id .. ": nível dentro do máximo", def.RequiredLevel <= GameConstants.Progression.MaxHeroLevel)
	check(id .. ": custos", #def.Costs >= 1 and def.Costs[1].Amount > 0)
end

-- Team-Ups
check("team-ups existem", #TeamUpCatalog.Order >= 5)
for _, id in TeamUpCatalog.Order do
	local def = TeamUpCatalog.ById[id]
	for _, heroId in def.RequiredHeroIds do
		check(id .. ": herói requerido existe (" .. heroId .. ")", HeroCatalog.ById[heroId] ~= nil)
	end
	check(id .. ": tem regra", #def.RequiredHeroIds > 0 or def.RequiredElement ~= nil)
	check(id .. ": modificadores", #def.Modifiers > 0)
	if def.RequiredElement ~= nil then
		check(
			id .. ": contagem de elemento",
			def.RequiredElementCount >= 1 and def.RequiredElementCount <= GameConstants.Team.HeroSlots
		)
	end
end
check("team-up elemental ativa", #CombatMath.ActiveTeamUps({
	{ HeroId = "cinder_apprentice", Element = "Fire" },
	{ HeroId = "forge_warden", Element = "Fire" },
	{ HeroId = "solar_smith", Element = "Fire" },
	{ HeroId = "chrono_weaver", Element = "Water" },
}, TeamUpCatalog) == 1)
check("team-up de dupla ativa", #CombatMath.ActiveTeamUps({
	{ HeroId = "rune_tinkerer", Element = "Nature" },
	{ HeroId = "chrono_weaver", Element = "Water" },
}, TeamUpCatalog) == 1)

-- Pets
check("8 pets", #PetCatalog.Order == 8)
local petRarities: { [string]: boolean } = {}
local petElements: { [string]: boolean } = {}
for _, id in PetCatalog.Order do
	local def = PetCatalog.ById[id]
	petRarities[def.Rarity] = true
	petElements[def.Element] = true
	check(id .. ": skill periódica", validSkill(def.Skill, "Basic") and def.Skill.CooldownTicks > 0)
	check(id .. ": shiny > 1", def.ShinyMultiplier > 1)
	check(id .. ": sprite", def.SpriteKey == id)
end
for _, rarity in GameConstants.Rarity.Order do
	check("pet raridade: " .. rarity, petRarities[rarity] == true)
end
for _, element in GameConstants.Element.Order do
	check("pet elemento: " .. element, petElements[element] == true)
end

-- Inimigos
for _, id in EnemyCatalog.Order do
	local def = EnemyCatalog.ById[id]
	check(id .. ": basic", validSkill(def.Basic, "Basic"))
	check(id .. ": sprite", def.SpriteKey == id)
	if def.IsBoss then
		check(id .. ": chefe tem telegraph", def.TelegraphSkill ~= nil and def.TelegraphSkill.CooldownTicks > 0)
		check(id .. ": chefe tem ultimate", def.Ultimate ~= nil)
	end
end
local dummy = EnemyCatalog.ById.training_dummy
check("dummy existe", dummy ~= nil)
check("dummy MaxHp", dummy ~= nil and dummy.BaseStats.MaxHp == GameConstants.PrivateServer.TrainingDummyMaxHp)

-- Estágios
local perChapter = GameConstants.Progression.StagesPerChapter
local chapters = GameConstants.Progression.StoryChapters
check("estágios da campanha + dummy", #StageCatalog.Order == chapters * perChapter + 1)
local themes: { [string]: boolean } = {}
local lastPower = 0
local lastLevel = 0
local enemiesOk = true
local wavesOk = true
for chapter = 1, chapters do
	for stage = 1, perChapter do
		local id = string.format("story_%d_%d", chapter, stage)
		local def = StageCatalog.ById[id]
		check(id .. ": existe", def ~= nil)
		if def ~= nil then
			check(id .. ": Mode Story", def.Mode == "Story" and def.Chapter == chapter and def.Stage == stage)
			check(id .. ": poder crescente", def.RecommendedPower >= lastPower or stage == perChapter)
			if stage < perChapter then
				lastPower = def.RecommendedPower
			end
			check(id .. ": nível não decresce", def.EnemyLevel >= lastLevel)
			lastLevel = def.EnemyLevel
			themes[def.ArenaThemeId] = true
			if #def.Waves < 1 or #def.Waves > GameConstants.Combat.MaxWaves then
				wavesOk = false
			end
			local hasBoss = false
			for _, wave in def.Waves do
				if #wave.EnemyIds < 1 or #wave.EnemyIds > GameConstants.Combat.MaxEnemiesPerWave then
					wavesOk = false
				end
				for _, enemyId in wave.EnemyIds do
					local enemy = EnemyCatalog.ById[enemyId]
					if enemy == nil then
						enemiesOk = false
					elseif enemy.IsBoss then
						hasBoss = true
					end
				end
			end
			check(id .. ": chefe só no último estágio", hasBoss == (stage == perChapter))
			check(
				id .. ": recompensas",
				(def.FirstClearReward.Gold or 0) > (def.RepeatReward.Gold or 0) and (def.RepeatReward.Gold or 0) > 0
			)
			check(id .. ": sem PremiumGems", (def.FirstClearReward :: any).PremiumGems == nil)
		end
	end
end
check("inimigos dos estágios existem", enemiesOk)
check("ondas válidas", wavesOk)
check(
	"5 temas de arena",
	(function()
		local count = 0
		for _ in themes do
			count += 1
		end
		return count == 5
	end)()
)
for _, theme in
	{
		"arena_solar_forge",
		"arena_alchemic_tide",
		"arena_gear_garden",
		"arena_golden_observatory",
		"arena_eclipse_clockwork",
	}
do
	check("tema " .. theme, themes[theme] == true)
end
local dummyStage = StageCatalog.ById.training_dummy
check("estágio training_dummy", dummyStage ~= nil and dummyStage.Chapter == 0 and dummyStage.Mode == "Story")
check(
	"training_dummy sem recompensa",
	dummyStage ~= nil
		and next(dummyStage.FirstClearReward :: any) == nil
		and next(dummyStage.RepeatReward :: any) == nil
)
check(
	"poder do capítulo 10 > capítulo 1",
	StageCatalog.ById.story_10_9.RecommendedPower > StageCatalog.ById.story_1_1.RecommendedPower
)

-- Onboarding (Gate 2, 1A): 3 heróis Comuns, um por papel, e gemas suficientes para o 1º Summon 10x.
do
	local starterIds = GameConstants.Onboarding.StarterHeroIds
	local starterRoles: { [string]: boolean } = {}
	check("3 heróis iniciais", #starterIds == 3 and #starterIds <= GameConstants.Team.HeroSlots)
	for _, heroId in starterIds do
		local def = HeroCatalog.ById[heroId]
		check("herói inicial existe e é Comum: " .. heroId, def ~= nil and def.Rarity == "Common")
		if def ~= nil then
			starterRoles[def.Role] = true
		end
	end
	check("papéis iniciais", starterRoles.Tank == true and starterRoles.DPS == true and starterRoles.Support == true)
	local gemsAfterFirstWin = GameConstants.Currency.StartingBoundGems
		+ (StageCatalog.ById.story_1_1.FirstClearReward.BoundGems or 0)
		+ GameConstants.Currency.FirstVictoryBoundGems
	check("470 gemas após a 1ª vitória", gemsAfterFirstWin == 470)
	check("1ª vitória libera o 10x", gemsAfterFirstWin >= GameConstants.Gacha.CostMulti)
end

-- Modos
local kinds: { [string]: boolean } = {}
for _, id in ModeCatalog.Order do
	local def = ModeCatalog.ById[id]
	kinds[def.Kind] = true
	check(id .. ": MVP só story", def.IsAvailableInMvp == (def.Kind == "Story"))
	for _, stageId in def.StageIds do
		check(id .. ": estágio existe " .. stageId, StageCatalog.ById[stageId] ~= nil)
	end
end
for _, kind in { "Story", "Raid", "WorldBoss", "Infinite", "BossRush", "ElementalRush", "PvP" } do
	check("modo " .. kind, kinds[kind] == true)
end
check("modo story com todos os estágios", #ModeCatalog.ById.story.StageIds == chapters * perChapter)

-- Tema Anime Shonen: nenhum texto visível pode lembrar o tema antigo (ids e chaves internas ficam de fora).
local FORBIDDEN = {
	"clock",
	"gear",
	"cog",
	"brass",
	"relojo",
	"engrenag",
	"latão",
	"alquim",
	"arcanepunk",
	"orrery",
	"astrolab",
	"pendulum",
	"escapement",
	"observat",
}

local function checkText(owner: string, text: string)
	local lowered = string.lower(text)
	for _, word in FORBIDDEN do
		if string.find(lowered, word, 1, true) ~= nil then
			check(string.format("texto proibido '%s' em %s: %s", word, owner, text), false)
			return
		end
	end
	passed += 1
end

local function checkSkill(owner: string, skill: Types.SkillDef?)
	if skill ~= nil then
		checkText(owner .. "/" .. skill.Id .. ".Name", skill.Name)
		checkText(owner .. "/" .. skill.Id .. ".Description", skill.Description)
	end
end

for _, id in HeroCatalog.Order do
	local def = HeroCatalog.ById[id]
	checkText(id .. ".Name", def.Name)
	checkText(id .. ".Title", def.Title)
	checkText(id .. ".Description", def.Description)
	checkText(id .. ".Faction", def.Faction)
	checkSkill(id, def.Basic)
	checkSkill(id, def.Ultimate)
	checkSkill(id, def.Passive)
end
for _, faction in GameConstants.Element.Faction do
	checkText("Element.Faction", faction)
end
for _, id in AwakeningCatalog.Order do
	local def = AwakeningCatalog.ById[id]
	checkText(id .. ".Name", def.Name)
	checkText(id .. ".Description", def.Description)
	checkSkill(id, def.Ultimate)
end
for _, id in EnemyCatalog.Order do
	local def = EnemyCatalog.ById[id]
	checkText(id .. ".Name", def.Name)
	checkSkill(id, def.Basic)
	checkSkill(id, def.Ultimate)
	checkSkill(id, def.TelegraphSkill)
end
for _, id in StageCatalog.Order do
	checkText(id .. ".Name", StageCatalog.ById[id].Name)
end
for _, id in TeamUpCatalog.Order do
	local def = TeamUpCatalog.ById[id]
	checkText(id .. ".Name", def.Name)
	checkText(id .. ".Description", def.Description)
end
for _, id in PetCatalog.Order do
	local def = PetCatalog.ById[id]
	checkText(id .. ".Name", def.Name)
	checkText(id .. ".Description", def.Description)
	checkSkill(id, def.Skill)
end
for _, id in TitleCatalog.Order do
	local def = TitleCatalog.ById[id]
	checkText(id .. ".Name", def.Name)
	checkText(id .. ".Description", def.Description)
end

print(string.format("a3a_catalogs: %d ok, %d falhas", passed, failed))
if failed > 0 then
	error("testes de catálogo falharam")
end
