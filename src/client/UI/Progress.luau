--!strict
--[[
	Progress.luau — Contagens de pendência e navegação de estágios para a UI (Agente 5).

	Só leitura do perfil (StateController): serve às pílulas de pendência do HUD e aos painéis. O servidor
	continua validando todo resgate.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local QuestCatalog = require("@game/ReplicatedStorage/Shared/Constants/QuestCatalog")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local StageCatalog = require("@game/ReplicatedStorage/Shared/Constants/StageCatalog")

local DAY = GameConstants.Quests.DaySeconds

local Progress = {}

function Progress.DayOf(now: number): number
	return now // DAY
end

function Progress.WeekOf(now: number): number
	return (now + GameConstants.Quests.WeekOffsetSeconds) // GameConstants.Quests.WeekSeconds
end

-- Segundos até o próximo reset diário (meia-noite UTC) e semanal (segunda UTC).
function Progress.SecondsToDailyReset(now: number): number
	return (Progress.DayOf(now) + 1) * DAY - now
end

function Progress.SecondsToWeeklyReset(now: number): number
	local weekSeconds = GameConstants.Quests.WeekSeconds
	return (Progress.WeekOf(now) + 1) * weekSeconds - GameConstants.Quests.WeekOffsetSeconds - now
end

local function claimableIn(progress: { [string]: Types.QuestProgress }): number
	local count = 0
	for questId, entry in progress do
		local def = QuestCatalog.Quests.ById[questId]
		if def ~= nil and not entry.Claimed and entry.Progress >= def.Target then
			count += 1
		end
	end
	return count
end

function Progress.ClaimableQuests(profile: Types.ClientProfileView): number
	return claimableIn(profile.Quests.Daily) + claimableIn(profile.Quests.Weekly)
end

function Progress.LoginAvailable(profile: Types.ClientProfileView, now: number): boolean
	return profile.Quests.Login.LastClaimDay < Progress.DayOf(now)
end

function Progress.VipDailyAvailable(profile: Types.ClientProfileView, now: number): boolean
	return profile.Monetization.OwnedGamepasses.Vip == true
		and profile.Monetization.VipLastDailyClaimDay < Progress.DayOf(now)
end

-- Entradas descobertas e total do Index (mesma contagem do IndexService do servidor).
function Progress.IndexEntries(index: Types.IndexData): (number, number)
	local count = 0
	for _, heroId in HeroCatalog.Order do
		if index.Heroes[heroId] == true then
			count += 1
		end
	end
	for _, awakeningId in AwakeningCatalog.Order do
		if index.Awakenings[awakeningId] == true then
			count += 1
		end
	end
	for _, petId in PetCatalog.Order do
		if index.Pets[petId] == true then
			count += 1
		end
		if index.ShinyPets[petId] == true then
			count += 1
		end
	end
	local total = #HeroCatalog.Order + #AwakeningCatalog.Order + 2 * #PetCatalog.Order
	return count, total
end

function Progress.ClaimableMilestones(profile: Types.ClientProfileView): number
	local entries = Progress.IndexEntries(profile.Index)
	local count = 0
	for _, id in QuestCatalog.IndexMilestones.Order do
		local def = QuestCatalog.IndexMilestones.ById[id]
		if profile.Index.ClaimedMilestones[id] ~= true and entries >= def.RequiredEntries then
			count += 1
		end
	end
	return count
end

-- =====================================================================
-- Estágios da campanha
-- =====================================================================

function Progress.StageId(chapter: number, stage: number): string
	return string.format("story_%d_%d", chapter, stage)
end

function Progress.TotalStages(): number
	return GameConstants.Progression.StoryChapters * GameConstants.Progression.StagesPerChapter
end

-- Índice global (1..100) do estágio que o botão JOGAR inicia: o seguinte ao último vencido.
-- Depois do último estágio, repete o último (IsRepeat = true).
function Progress.NextStageIndex(profile: Types.ClientProfileView): (number, boolean)
	local total = Progress.TotalStages()
	local nextIndex = profile.Account.HighestStageCleared + 1
	if nextIndex > total then
		return total, true
	end
	return math.max(1, nextIndex), false
end

function Progress.StageIdFromIndex(index: number): string
	local chapter, stage = CombatMath.StageFromIndex(index)
	return Progress.StageId(chapter, stage)
end

-- Estágio seguinte ao informado (nil se for o último ou se não existir).
function Progress.FollowingStageId(stageId: string): string?
	local def = StageCatalog.ById[stageId]
	if def == nil or def.Mode ~= "Story" or def.Chapter < 1 then
		return nil
	end
	local index = CombatMath.GlobalStageIndex(def.Chapter, def.Stage)
	if index >= Progress.TotalStages() then
		return nil
	end
	return Progress.StageIdFromIndex(index + 1)
end

-- Um estágio está liberado se o anterior da campanha já foi vencido.
function Progress.IsStageUnlocked(profile: Types.ClientProfileView, chapter: number, stage: number): boolean
	return CombatMath.GlobalStageIndex(chapter, stage) <= profile.Account.HighestStageCleared + 1
end

function Progress.IsStageCleared(profile: Types.ClientProfileView, chapter: number, stage: number): boolean
	return CombatMath.GlobalStageIndex(chapter, stage) <= profile.Account.HighestStageCleared
end

return Progress
