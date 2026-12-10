--!strict
--[[
	IndexService.luau — Hero & Pet Index (bestiário) e marcos com bônus permanentes (Agente 3B).

	- O Index é preenchido por quem cria/desperta a unidade (EconomyService.CreateUnit e
	  ProgressionService.AwakenHero). Este serviço só lê o perfil, calcula bônus e processa o resgate
	  de marcos (ClaimIndexMilestone) dentro do mutex do jogador.
	- API pública pura sobre o perfil (o TeamService do Agente 3A depende de GetBonuses; a assinatura
	  é contrato): GetBonuses(profile) -> (modificadores de atributo, bônus de ouro em fração).
	- Entradas do Index = heróis + awakenings + pets + shinies descobertos (somente ids que ainda
	  existem nos catálogos, para a porcentagem nunca passar de 100%).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local QuestCatalog = require("@game/ReplicatedStorage/Shared/Constants/QuestCatalog")
local ServiceTypes = require("../ServiceTypes")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local EconomyService = require("../Core/EconomyService") :: ServiceTypes.EconomyServiceApi

local MAX_BONUS = GameConstants.Index.MaxGlobalBonusPercent

local IndexService = {}

-- Total de entradas possíveis nos catálogos atuais.
function IndexService.GetTotalEntries(): number
	return #HeroCatalog.Order + #AwakeningCatalog.Order + 2 * #PetCatalog.Order
end

-- Entradas já descobertas (somente ids existentes nos catálogos).
function IndexService.GetEntryCount(profile: Types.ProfileData): number
	local index = profile.Index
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
	return count
end

-- Fração 0..1 do Index completo (usada pela badge IndexHalf).
function IndexService.GetCompletionPercent(profile: Types.ProfileData): number
	local total = IndexService.GetTotalEntries()
	if total <= 0 then
		return 0
	end
	return math.min(1, IndexService.GetEntryCount(profile) / total)
end

-- Bônus permanentes dos marcos RECLAMADOS. Cada atributo e o ouro são limitados a
-- GameConstants.Index.MaxGlobalBonusPercent. Função pura: não altera o perfil.
function IndexService.GetBonuses(profile: Types.ProfileData): ({ Types.StatModifier }, number)
	local totals: { [string]: number } = {}
	local statOrder: { Types.StatId } = {}
	local goldBonus = 0

	for _, milestoneId in QuestCatalog.IndexMilestones.Order do
		if profile.Index.ClaimedMilestones[milestoneId] == true then
			local definition = QuestCatalog.IndexMilestones.ById[milestoneId]
			if definition ~= nil then
				for _, modifier in definition.Modifiers do
					local current = totals[modifier.Stat]
					if current == nil then
						table.insert(statOrder, modifier.Stat)
						current = 0
					end
					totals[modifier.Stat] = current + modifier.Percent
				end
				goldBonus += definition.GoldBonusPercent
			end
		end
	end

	local modifiers: { Types.StatModifier } = {}
	for _, stat in statOrder do
		local percent = math.min(totals[stat] or 0, MAX_BONUS)
		if percent > 0 then
			table.insert(modifiers, { Stat = stat :: Types.StatId, Percent = percent })
		end
	end
	return modifiers, math.min(goldBonus, MAX_BONUS)
end

local function handleClaimMilestone(
	player: Player,
	request: NetworkSchema.ClaimIndexMilestoneRequest
): Types.Response<Types.RewardBundle>
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return NetworkSchema.Fail("NotReady", "Perfil ainda não carregado.")
	end

	local definition = QuestCatalog.IndexMilestones.ById[request.MilestoneId]
	if definition == nil then
		return NetworkSchema.Fail("NotFound", "Marco do Index não encontrado.")
	end
	if profile.Index.ClaimedMilestones[definition.Id] == true then
		return NetworkSchema.Fail("AlreadyClaimed", "Marco já resgatado.")
	end
	local entries = IndexService.GetEntryCount(profile)
	if entries < definition.RequiredEntries then
		return NetworkSchema.Fail("RequirementNotMet", `Requer {definition.RequiredEntries} entradas no Index.`)
	end

	-- Marca ANTES de conceder, dentro do lock (anti-dupe).
	profile.Index.ClaimedMilestones[definition.Id] = true
	local result = EconomyService.Grant(player, definition.Reward, {
		Source = "Index",
		Reason = "index_milestone:" .. definition.Id,
		ShowPopup = true,
	})
	DataService.PushSection(player, "Index")
	return NetworkSchema.Ok(result.Granted)
end

function IndexService.Init() end

function IndexService.Start()
	NetworkService.HandleRequest(
		NetworkSchema.Requests.ClaimIndexMilestone,
		{ UsePlayerLock = true },
		handleClaimMilestone
	)
end

-- Prova de conformidade com Service; devolve a tabela completa para expor GetBonuses etc.
local _conformance: ServiceTypes.Service = IndexService
return IndexService
