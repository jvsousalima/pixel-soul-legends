--!strict
--[[
	NetworkSchema.luau — Contrato de rede (Fase 1, travado pelo Orquestrador).

	Topologia:
	- Request      : RemoteFunction cliente -> servidor. Resposta sempre Types.Response<T>.
	                 O servidor NUNCA chama InvokeClient.
	- ClientEvent  : RemoteEvent cliente -> servidor (alta frequência, sem resposta).
	- ServerEvent  : RemoteEvent servidor -> cliente.
	Todos ficam em ReplicatedStorage/<GameConstants.Network.RemoteFolderName>/<Nome>,
	criados SOMENTE pelo NetworkService no servidor.

	Segurança (CLAUDE.md §1.3):
	- Todo payload do cliente passa pelo Validate do Remote antes de qualquer lógica.
	- Validate devolve uma tabela NOVA e tipada (nunca repassa a tabela do cliente adiante).
	- Rejeita: tipo errado, chaves extras, NaN, ±inf, negativos fora da faixa,
	  inteiros quebrados, strings gigantes/UTF-8 inválido/caracteres de controle e arrays com buracos.
	- Cada Remote tem seu Token Bucket (RateLimit). O NetworkService aplica antes do Validate.

	Idempotência (TxId):
	- Chave de dedupe = Remote.Name .. ":" .. TxId, guardando o hash do payload validado.
	- Mesmo TxId + mesmo payload => devolve a resposta em cache da sessão.
	- Mesmo TxId + payload diferente => Fail("Duplicate").
	- O cache é só de sessão: todo handler de economia continua idempotente por estado + mutex.

	Carregamento:
	- RequiresProfile = true: o NetworkService devolve Fail("NotReady") se o perfil não estiver
	  carregado, ANTES do Validate.
	- GetInitialState é a ÚNICA exceção (RequiresProfile = false): o handler chama
	  DataService.WaitForProfile(player, Network.ProfileWaitTimeoutSeconds) e só devolve
	  Fail("NotReady") se o tempo estourar. O servidor também dispara o ServerEvent ProfileReady.

	ActivityPing:
	- Sinal AUXILIAR de baixo peso. ActivePlaySeconds (Trust gate) só é creditado a partir de
	  sinais que o servidor verifica (Requests aceitos variados, UseUltimate válido, batalhas).

	Request              -> Resposta (T)              -> Dono do handler
	  GetInitialState     -> Types.InitialState        -> Agente 1 (DataService)
	  UpdateSettings      -> Types.SettingsData        -> Agente 1 (DataService)
	  ClaimOfflineRewards -> Types.RewardBundle        -> Agente 1 (EconomyService)
	  ClaimVipDaily       -> Types.VipDailyResult      -> Agente 1 (MonetizationService)
	  BuyShopItem         -> Types.Currencies          -> Agente 1 (MonetizationService)
	  SetTrainingDummy    -> Types.PrivateServerView   -> Agente 1 (PrivateServerService)
	  RedeemCode          -> Types.RewardBundle        -> Agente 2 (CodeService)
	  Summon              -> Types.SummonResult        -> Agente 3 (GachaService)
	  SetAutoSell         -> Types.GachaData           -> Agente 3 (GachaService; checa Rarity.AutoSellAllowed)
	  SetTeam             -> Types.TeamData            -> Agente 3 (TeamService)
	  LevelUpHero         -> Types.HeroInstance        -> Agente 3 (ProgressionService)
	  LevelUpPet          -> Types.PetInstance         -> Agente 3 (ProgressionService)
	  MergeDuplicates     -> Types.HeroInstance        -> Agente 3 (ProgressionService)
	  AwakenHero          -> Types.HeroInstance        -> Agente 3 (ProgressionService)
	  GetRaidOverview     -> Types.RaidOverview        -> Agente 3 (RaidService) [WAVE 2]
	  CreateRaidRoom      -> Types.RaidRoomView        -> Agente 3 (RaidService)
	  JoinRaidRoom        -> Types.RaidRoomView        -> Agente 3 (RaidService)
	  LeaveRaidRoom       -> EmptyResult               -> Agente 3 (RaidService)
	  SetRaidReady        -> Types.RaidRoomView        -> Agente 3 (RaidService)
	  KickRaidMember      -> Types.RaidRoomView        -> Agente 3 (RaidService)
	  StartRaid           -> Types.BattleStartPacket   -> Agente 3 (RaidService; só o líder; consome 1 entrada diária)
	  StartInfinite       -> Types.BattleStartPacket   -> Agente 3 (ModeManagerService)
	  GetInfiniteOverview -> Types.InfiniteOverview    -> Agente 3 (ModeManagerService)
	  GetWorldBossState   -> Types.WorldBossView       -> Agente 3 (WorldBossService)
	  JoinWorldBoss       -> Types.BattleStartPacket   -> Agente 3 (WorldBossService)
	  ClaimWorldBossReward-> Types.RewardBundle        -> Agente 3 (WorldBossService)
	  GetPvPOverview      -> Types.PvPOverview         -> Agente 3 (PvPService)
	  ChallengePvP        -> Types.BattleStartPacket   -> Agente 3 (PvPService; resultado via ServerEvent PvPResult)
	  GetGuild            -> Types.GuildOverview       -> Agente 2 (GuildService) [WAVE 3]
	  SearchGuilds        -> GuildSearchResult         -> Agente 2 (GuildService)
	  CreateGuild         -> Types.GuildView           -> Agente 2 (GuildService; sink 50.000 Gold)
	  JoinGuild           -> Types.GuildView           -> Agente 2 (GuildService; só guildas abertas)
	  InviteToGuild       -> EmptyResult               -> Agente 2 (GuildService)
	  RespondGuildInvite  -> Types.GuildView?          -> Agente 2 (GuildService)
	  LeaveGuild          -> EmptyResult               -> Agente 2 (GuildService)
	  SetGuildRole        -> Types.GuildView           -> Agente 2 (GuildService)
	  KickGuildMember     -> Types.GuildView           -> Agente 2 (GuildService)
	  SetGuildOpen        -> Types.GuildView           -> Agente 2 (GuildService)
	  ContributeGuild     -> Types.GuildView           -> Agente 2 (GuildService)
	  ClaimGuildMission   -> Types.RewardBundle        -> Agente 2 (GuildService)
	  AttackGuildBoss     -> Types.BattleStartPacket   -> Agente 2 (GuildService)
	  BuyGuildShopItem    -> Types.GuildView           -> Agente 2 (GuildService)
	  RequestTrade        -> Types.TradeView           -> Agente 2 (TradeService) [WAVE 4]
	  RespondTrade        -> Types.TradeView?          -> Agente 2 (TradeService)
	  SetTradeOffer       -> Types.TradeView           -> Agente 2 (TradeService)
	  ConfirmTrade        -> Types.TradeView           -> Agente 2 (TradeService)
	  CancelTrade         -> EmptyResult               -> Agente 2 (TradeService)
	  GetAuctionOverview  -> Types.AuctionOverview     -> Agente 2 (AuctionHouseService)
	  SearchAuction       -> Types.AuctionPage         -> Agente 2 (AuctionHouseService)
	  PreviewAuctionListing -> Types.AuctionPreview    -> Agente 2 (AuctionHouseService)
	  CreateAuctionListing -> Types.AuctionListingView -> Agente 2 (AuctionHouseService)
	  CancelAuctionListing -> EmptyResult              -> Agente 2 (AuctionHouseService; devolve ao Mailbox)
	  BuyAuctionListing   -> Types.AuctionBuyResult    -> Agente 2 (AuctionHouseService)
	  ClaimMail           -> Types.MailClaimResult     -> Agente 1 (EconomyService/DataService)
	  ClaimAllMail        -> Types.MailClaimResult     -> Agente 1 (EconomyService/DataService)
	  EquipGear           -> EquipResult               -> Agente 3 (ProgressionService) [ETAPA 2]
	  UnequipGear         -> EquipResult               -> Agente 3 (ProgressionService) [ETAPA 2]
	  ReforgeGear         -> ReforgeResult             -> Agente 3 (ProgressionService) [ETAPA 2]
	  EquipCrest          -> EquipResult               -> Agente 3 (ProgressionService) [ETAPA 2]
	  UnequipCrest        -> EquipResult               -> Agente 3 (ProgressionService) [ETAPA 2]
	  RerollCrest         -> RerollResult              -> Agente 3 (ProgressionService) [ETAPA 2]
	  LockUnit            -> EmptyResult               -> Agente 3 (ProgressionService)
	  SellUnits           -> SellResult                -> Agente 3 (ProgressionService)
	  StartBattle         -> Types.BattleStartPacket   -> Agente 3 (ModeManagerService)
	  RetreatBattle       -> EmptyResult               -> Agente 3 (ModeManagerService)
	  ClaimQuest          -> Types.RewardBundle        -> Agente 3 (QuestService)
	  ClaimDailyLogin     -> Types.RewardBundle        -> Agente 3 (QuestService)
	  ClaimIndexMilestone -> Types.RewardBundle        -> Agente 3 (IndexService)
	  EquipTitle          -> Types.TitleData           -> Agente 3 (BadgeAwardService)
	ClientEvent:
	  UseUltimate         -> Agente 3 (ModeManagerService -> CombatEngine)
	  ActivityPing        -> Agente 1 (AntiAbuseService)
]]

local Types = require("../Types")
local GameConstants = require("../Constants/GameConstants")

local NET = GameConstants.Network

-- =====================================================================
-- Tipos do contrato
-- =====================================================================

export type RateLimit = {
	Capacity: number,
	RefillPerSecond: number,
}

export type Validator<T> = (payload: unknown) -> (T?, string?)

export type RequestSpec<T> = {
	Name: string,
	Kind: "Request",
	RateLimit: RateLimit,
	RequiresProfile: boolean,
	Validate: Validator<T>,
}

export type ClientEventSpec<T> = {
	Name: string,
	Kind: "ClientEvent",
	RateLimit: RateLimit,
	RequiresProfile: boolean,
	Validate: Validator<T>,
}

export type ServerEventSpec = {
	Name: string,
	Kind: "ServerEvent",
}

-- Forma apagada para o NetworkService iterar/registrar specs sem cast por Remote.
export type AnySpec = {
	Name: string,
	Kind: "Request" | "ClientEvent",
	RateLimit: RateLimit,
	RequiresProfile: boolean,
	Validate: (payload: unknown) -> (unknown?, string?),
}

-- Payloads de Request
export type EmptyRequest = {}
export type EmptyResult = {}

export type SummonRequest = {
	BannerId: string,
	Count: number, -- 1 ou GameConstants.Gacha.MultiCount
	Currency: Types.SummonCurrency,
	TxId: string,
}

export type SetTeamRequest = {
	HeroUids: { string }, -- exatamente 4 posições, "" = vazio
	PetUid: string, -- "" = sem pet
}

export type SetAutoSellRequest = {
	Rarity: Types.Rarity,
	Enabled: boolean,
}

export type LevelUpPetRequest = {
	PetUid: string,
	Levels: number, -- 1..MaxLevelsPerRequest
	TxId: string,
}

export type LevelUpHeroRequest = {
	HeroUid: string,
	Levels: number, -- 1..MaxLevelsPerRequest
	TxId: string,
}

export type MergeDuplicatesRequest = {
	TargetUid: string,
	MaterialUids: { string }, -- 1..Progression.MaxMergeMaterials, mesma HeroId do alvo, sem repetição
	TxId: string,
}

export type AwakenHeroRequest = {
	HeroUid: string,
	TxId: string,
}

-- [ETAPA 2] Gear/Crest. Todos mutam sob PlayerLock e são idempotentes por TxId.
export type EquipGearRequest = {
	GearUid: string,
	HeroUid: string, -- o slot vem do GearDef; substitui o Gear anterior do slot (volta ao inventário)
	TxId: string,
}

export type UnequipGearRequest = {
	GearUid: string,
	TxId: string,
}

export type ReforgeGearRequest = {
	GearUid: string,
	TxId: string,
}

export type EquipCrestRequest = {
	CrestUid: string,
	HeroUid: string, -- 1 Crest por herói; substitui o anterior
	TxId: string,
}

export type UnequipCrestRequest = {
	CrestUid: string,
	TxId: string,
}

export type RerollCrestRequest = {
	CrestUid: string,
	LockedSlots: { number }, -- índices 1-based de Rolls a manter (Stat Lock); sem repetição, < Slots
	TxId: string,
}

export type EquipResult = {
	Hero: Types.HeroInstance?, -- herói afetado (nil se o item não estava equipado)
	Gear: Types.GearInstance?,
	Crest: Types.CrestInstance?,
}

export type ReforgeResult = {
	Gear: Types.GearInstance,
	Currencies: Types.Currencies,
}

export type RerollResult = {
	Crest: Types.CrestInstance,
	Currencies: Types.Currencies,
}

-- [WAVE 2] Raids co-op, Infinito, World Boss, PvP.
export type CreateRaidRoomRequest = {
	RaidId: string,
	Difficulty: Types.RaidDifficulty,
	Visibility: Types.RaidRoomVisibility,
}

export type JoinRaidRoomRequest = {
	RoomId: string,
}

export type SetRaidReadyRequest = {
	Ready: boolean,
}

export type KickRaidMemberRequest = {
	UserId: number,
}

export type TxOnlyRequest = {
	TxId: string,
}

export type StartInfiniteRequest = {
	FromCheckpoint: boolean,
	TxId: string,
}

export type ChallengePvPRequest = {
	OpponentUserId: number, -- 0 = oponente simulado
	TxId: string,
}

-- [WAVE 3] Guildas. Nome/Tag são validados em formato aqui e filtrados (TextService) no servidor.
export type GuildSearchResult = {
	Guilds: { Types.GuildSummary },
}

export type SearchGuildsRequest = {
	Query: string, -- "" = sugestões
}

export type CreateGuildRequest = {
	Name: string,
	Tag: string,
	TxId: string,
}

export type GuildIdRequest = {
	GuildId: string,
}

export type InviteToGuildRequest = {
	UserId: number,
}

export type RespondGuildInviteRequest = {
	GuildId: string,
	Accept: boolean,
}

export type SetGuildRoleRequest = {
	UserId: number,
	Role: Types.GuildRole, -- só "Officer" ou "Member" (Leader não é atribuível)
}

export type KickGuildMemberRequest = {
	UserId: number,
}

export type SetGuildOpenRequest = {
	Open: boolean,
}

export type ContributeGuildRequest = {
	Gold: number,
	TxId: string,
}

export type ClaimGuildMissionRequest = {
	MissionId: string,
	TxId: string,
}

export type BuyGuildShopItemRequest = {
	ItemId: string,
	TxId: string,
}

-- [WAVE 4] Trade, Auction House, Mailbox.
export type RequestTradeRequest = {
	UserId: number,
}

export type RespondTradeRequest = {
	TradeId: string,
	Accept: boolean,
}

export type SetTradeOfferRequest = {
	TradeId: string,
	Items: { Types.ItemRef }, -- 0..GameConstants.Trade.MaxItemsPerSide
	MarketShards: number, -- 0..MaxTradeShards (inteiro)
}

export type ConfirmTradeRequest = {
	TradeId: string,
	Confirmed: boolean,
}

export type TradeIdRequest = {
	TradeId: string,
}

export type SearchAuctionRequest = {
	Kind: string, -- "" ou Hero/Pet/Gear/Crest
	Rarity: string, -- "" ou raridade
	Sort: string, -- "PriceAsc" | "PriceDesc" | "Newest"
	Page: number, -- 1..GameConstants.Auction.MaxPages
}

export type PreviewAuctionListingRequest = {
	Item: Types.ItemRef,
	Price: number,
}

export type CreateAuctionListingRequest = {
	Item: Types.ItemRef,
	Price: number, -- MarketShards, inteiro, dentro da faixa
	TxId: string,
}

export type ListingIdRequest = {
	ListingId: string,
	TxId: string,
}

export type ClaimMailRequest = {
	MailId: string,
	TxId: string,
}

export type LockUnitRequest = {
	Uid: string,
	Locked: boolean,
}

export type SellUnitsRequest = {
	Uids: { string }, -- 1..MaxSellPerRequest, sem repetição
	TxId: string,
}

export type SellResult = {
	GoldGained: number,
	SoldUids: { string },
	Currencies: Types.Currencies,
}

export type StartBattleRequest = {
	StageId: string,
}

export type BattleRefRequest = {
	BattleId: string,
}

-- Campos opcionais: só os presentes são alterados.
export type UpdateSettingsRequest = {
	BattleSpeed: number?,
	AutoBattle: boolean?,
	AutoContinue: Types.AutoContinueMode?,
	SkipSummonAnimation: boolean?,
	MusicVolume: number?,
	SfxVolume: number?,
}

export type ClaimQuestRequest = {
	QuestId: string,
}

export type ClaimIndexMilestoneRequest = {
	MilestoneId: string,
}

export type EquipTitleRequest = {
	TitleId: string, -- "" = remover título
}

export type BuyShopItemRequest = {
	ItemId: string,
	TxId: string,
}

export type RedeemCodeRequest = {
	Code: string, -- normalizado para MAIÚSCULAS pelo validador
	TxId: string,
}

export type SetTrainingDummyRequest = {
	Enabled: boolean,
}

-- Payloads de ClientEvent
export type UseUltimateEvent = {
	BattleId: string,
	Slot: number, -- 1..HeroSlots
}

export type ActivityPingEvent = {
	InputCount: number, -- 0..500 entradas desde o último ping (telemetria passiva)
}

-- Payloads de ServerEvent
export type ProfileReadyPayload = {
	ServerTime: number,
}

export type BadgeAwardedPayload = {
	BadgeKey: string,
	TitleId: string, -- "" se a badge não dá título
}

-- =====================================================================
-- Primitivas de validação (reutilizáveis pelos serviços do servidor)
-- =====================================================================

local V = {}

function V.isFiniteNumber(value: unknown): boolean
	if type(value) ~= "number" then
		return false
	end
	local n = value :: number
	return n == n and n ~= math.huge and n ~= -math.huge
end

function V.number(value: unknown, min: number, max: number): number?
	if not V.isFiniteNumber(value) then
		return nil
	end
	local n = value :: number
	if n < min or n > max then
		return nil
	end
	return n
end

function V.integer(value: unknown, min: number, max: number): number?
	local n = V.number(value, min, max)
	if n == nil or n % 1 ~= 0 then
		return nil
	end
	return n
end

-- Retorna (válido, valor). Necessário porque `false` é um valor legítimo.
function V.boolean(value: unknown): (boolean, boolean)
	if type(value) ~= "boolean" then
		return false, false
	end
	return true, value :: boolean
end

function V.string(value: unknown, maxLength: number): string?
	if type(value) ~= "string" then
		return nil
	end
	local s = value :: string
	if #s > maxLength or utf8.len(s) == nil or string.find(s, "%c") ~= nil then
		return nil
	end
	return s
end

-- Identificadores de catálogo e Uids: [A-Za-z0-9_-], 1..MaxIdLength.
function V.id(value: unknown): string?
	local s = V.string(value, NET.MaxIdLength)
	if s == nil or #s == 0 or string.match(s, "^[%w_%-]+$") == nil then
		return nil
	end
	return s
end

-- Igual a V.id, mas aceita "" (posição vazia / remover).
function V.optionalId(value: unknown): string?
	if value == "" then
		return ""
	end
	return V.id(value)
end

-- TxId gerado pelo cliente para idempotência de retentativas: [A-Za-z0-9-], 8..40.
function V.txId(value: unknown): string?
	local s = V.string(value, NET.MaxTxIdLength)
	if s == nil or #s < NET.MinTxIdLength or string.match(s, "^[%w%-]+$") == nil then
		return nil
	end
	return s
end

function V.enum(value: unknown, allowed: { [string]: boolean }): string?
	if type(value) ~= "string" then
		return nil
	end
	local s = value :: string
	if allowed[s] ~= true then
		return nil
	end
	return s
end

-- Garante uma tabela-dicionário cujas chaves são todas strings permitidas.
function V.shape(value: unknown, allowedKeys: { [string]: boolean }): { [string]: unknown }?
	if type(value) ~= "table" then
		return nil
	end
	local t = value :: { [unknown]: unknown }
	for key in t do
		-- Para na primeira chave não permitida: payloads com milhares de chaves saem cedo.
		if type(key) ~= "string" or allowedKeys[key :: string] ~= true then
			return nil
		end
	end
	return t :: any
end

-- Garante um array denso 1..n (sem buracos, sem chaves extras), com n <= maxLength.
function V.array(value: unknown, maxLength: number): { unknown }?
	if type(value) ~= "table" then
		return nil
	end
	local t = value :: { [unknown]: unknown }
	local count = 0
	for key in t do
		if type(key) ~= "number" then
			return nil
		end
		count += 1
		if count > maxLength then
			return nil
		end
	end
	for index = 1, count do
		if t[index] == nil then
			return nil
		end
	end
	return t :: any
end

-- Array de ids distintos. allowEmptyEntries aceita "" (posições vazias), que não contam como repetição.
function V.idArray(value: unknown, minLength: number, maxLength: number, allowEmptyEntries: boolean): { string }?
	local raw = V.array(value, maxLength)
	if raw == nil or #raw < minLength then
		return nil
	end
	local result: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, entry in raw do
		local id = if allowEmptyEntries then V.optionalId(entry) else V.id(entry)
		if id == nil then
			return nil
		end
		if id ~= "" then
			if seen[id] then
				return nil
			end
			seen[id] = true
		end
		table.insert(result, id)
	end
	return result
end

local function keySet(keys: { string }): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for _, key in keys do
		set[key] = true
	end
	return table.freeze(set)
end

local SUMMON_CURRENCIES = keySet({ "BoundGems", "PremiumGems" })
local RARITIES: { [string]: boolean } = {}
for _, rarity in GameConstants.Rarity.Order do
	RARITIES[rarity] = true
end
table.freeze(RARITIES)

-- =====================================================================
-- Validadores por Remote
-- =====================================================================

local EMPTY_KEYS = keySet({})

-- Aceita nil (InvokeServer() sem argumento) ou tabela vazia.
local function validateEmpty(payload: unknown): (EmptyRequest?, string?)
	if payload ~= nil and V.shape(payload, EMPTY_KEYS) == nil then
		return nil, "payload deve ser uma tabela vazia"
	end
	return {}, nil
end

local SUMMON_KEYS = keySet({ "BannerId", "Count", "Currency", "TxId" })
local function validateSummon(payload: unknown): (SummonRequest?, string?)
	local t = V.shape(payload, SUMMON_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local bannerId = V.id(t.BannerId)
	local count = V.integer(t.Count, 1, GameConstants.Gacha.MultiCount)
	local currency = V.enum(t.Currency, SUMMON_CURRENCIES)
	local txId = V.txId(t.TxId)
	if bannerId == nil or count == nil or currency == nil or txId == nil then
		return nil, "campos inválidos"
	end
	if count ~= 1 and count ~= GameConstants.Gacha.MultiCount then
		return nil, "quantidade de summon inválida"
	end
	return {
		BannerId = bannerId,
		Count = count,
		Currency = currency :: Types.SummonCurrency,
		TxId = txId,
	},
		nil
end

local SET_TEAM_KEYS = keySet({ "HeroUids", "PetUid" })
local function validateSetTeam(payload: unknown): (SetTeamRequest?, string?)
	local t = V.shape(payload, SET_TEAM_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local slots = GameConstants.Team.HeroSlots
	local heroUids = V.idArray(t.HeroUids, slots, slots, true)
	local petUid = V.optionalId(t.PetUid)
	if heroUids == nil or petUid == nil then
		return nil, "campos inválidos"
	end
	return { HeroUids = heroUids, PetUid = petUid }, nil
end

local SET_AUTO_SELL_KEYS = keySet({ "Rarity", "Enabled" })
local function validateSetAutoSell(payload: unknown): (SetAutoSellRequest?, string?)
	local t = V.shape(payload, SET_AUTO_SELL_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local rarity = V.enum(t.Rarity, RARITIES)
	local okEnabled, enabled = V.boolean(t.Enabled)
	if rarity == nil or not okEnabled then
		return nil, "campos inválidos"
	end
	return { Rarity = rarity :: Types.Rarity, Enabled = enabled }, nil
end

local LEVEL_UP_KEYS = keySet({ "HeroUid", "Levels", "TxId" })
local function validateLevelUpHero(payload: unknown): (LevelUpHeroRequest?, string?)
	local t = V.shape(payload, LEVEL_UP_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local heroUid = V.id(t.HeroUid)
	local levels = V.integer(t.Levels, 1, GameConstants.Progression.MaxLevelsPerRequest)
	local txId = V.txId(t.TxId)
	if heroUid == nil or levels == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { HeroUid = heroUid, Levels = levels, TxId = txId }, nil
end

local LEVEL_UP_PET_KEYS = keySet({ "PetUid", "Levels", "TxId" })
local function validateLevelUpPet(payload: unknown): (LevelUpPetRequest?, string?)
	local t = V.shape(payload, LEVEL_UP_PET_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local petUid = V.id(t.PetUid)
	local levels = V.integer(t.Levels, 1, GameConstants.Progression.MaxLevelsPerRequest)
	local txId = V.txId(t.TxId)
	if petUid == nil or levels == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { PetUid = petUid, Levels = levels, TxId = txId }, nil
end

local MERGE_KEYS = keySet({ "TargetUid", "MaterialUids", "TxId" })
local function validateMergeDuplicates(payload: unknown): (MergeDuplicatesRequest?, string?)
	local t = V.shape(payload, MERGE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local targetUid = V.id(t.TargetUid)
	local materialUids = V.idArray(t.MaterialUids, 1, GameConstants.Progression.MaxMergeMaterials, false)
	local txId = V.txId(t.TxId)
	if targetUid == nil or materialUids == nil or txId == nil then
		return nil, "campos inválidos"
	end
	if table.find(materialUids, targetUid) ~= nil then
		return nil, "o alvo não pode ser material"
	end
	return { TargetUid = targetUid, MaterialUids = materialUids, TxId = txId }, nil
end

local AWAKEN_KEYS = keySet({ "HeroUid", "TxId" })
local function validateAwakenHero(payload: unknown): (AwakenHeroRequest?, string?)
	local t = V.shape(payload, AWAKEN_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local heroUid = V.id(t.HeroUid)
	local txId = V.txId(t.TxId)
	if heroUid == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { HeroUid = heroUid, TxId = txId }, nil
end

local EQUIP_GEAR_KEYS = keySet({ "GearUid", "HeroUid", "TxId" })
local function validateEquipGear(payload: unknown): (EquipGearRequest?, string?)
	local t = V.shape(payload, EQUIP_GEAR_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local gearUid = V.id(t.GearUid)
	local heroUid = V.id(t.HeroUid)
	local txId = V.txId(t.TxId)
	if gearUid == nil or heroUid == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { GearUid = gearUid, HeroUid = heroUid, TxId = txId }, nil
end

local ITEM_TX_KEYS_GEAR = keySet({ "GearUid", "TxId" })
local function validateGearTx(payload: unknown): (UnequipGearRequest?, string?)
	local t = V.shape(payload, ITEM_TX_KEYS_GEAR)
	if t == nil then
		return nil, "formato inválido"
	end
	local gearUid = V.id(t.GearUid)
	local txId = V.txId(t.TxId)
	if gearUid == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { GearUid = gearUid, TxId = txId }, nil
end

local EQUIP_CREST_KEYS = keySet({ "CrestUid", "HeroUid", "TxId" })
local function validateEquipCrest(payload: unknown): (EquipCrestRequest?, string?)
	local t = V.shape(payload, EQUIP_CREST_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local crestUid = V.id(t.CrestUid)
	local heroUid = V.id(t.HeroUid)
	local txId = V.txId(t.TxId)
	if crestUid == nil or heroUid == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { CrestUid = crestUid, HeroUid = heroUid, TxId = txId }, nil
end

local ITEM_TX_KEYS_CREST = keySet({ "CrestUid", "TxId" })
local function validateUnequipCrest(payload: unknown): (UnequipCrestRequest?, string?)
	local t = V.shape(payload, ITEM_TX_KEYS_CREST)
	if t == nil then
		return nil, "formato inválido"
	end
	local crestUid = V.id(t.CrestUid)
	local txId = V.txId(t.TxId)
	if crestUid == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { CrestUid = crestUid, TxId = txId }, nil
end

local REROLL_CREST_KEYS = keySet({ "CrestUid", "LockedSlots", "TxId" })
local function validateRerollCrest(payload: unknown): (RerollCrestRequest?, string?)
	local t = V.shape(payload, REROLL_CREST_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local crestUid = V.id(t.CrestUid)
	local txId = V.txId(t.TxId)
	local raw = V.array(t.LockedSlots, 3)
	if crestUid == nil or txId == nil or raw == nil then
		return nil, "campos inválidos"
	end
	local seen: { [number]: boolean } = {}
	local locked: { number } = {}
	for _, entry in raw do
		local index = V.integer(entry, 1, 4)
		if index == nil or seen[index] then
			return nil, "slot inválido"
		end
		seen[index] = true
		table.insert(locked, index)
	end
	table.sort(locked)
	return { CrestUid = crestUid, LockedSlots = locked, TxId = txId }, nil
end

local CREATE_RAID_KEYS = keySet({ "RaidId", "Difficulty", "Visibility" })
local RAID_ID_SET: { [string]: boolean } = {}
for _, id in GameConstants.Raid.RaidIds do
	RAID_ID_SET[id] = true
end
table.freeze(RAID_ID_SET)
local RAID_DIFFICULTY_SET: { [string]: boolean } = {}
for _, id in GameConstants.Raid.DifficultyOrder do
	RAID_DIFFICULTY_SET[id] = true
end
table.freeze(RAID_DIFFICULTY_SET)
local RAID_VISIBILITY_SET = keySet({ "Solo", "Public", "Friends" })
local function validateCreateRaidRoom(payload: unknown): (CreateRaidRoomRequest?, string?)
	local t = V.shape(payload, CREATE_RAID_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local raidId = V.enum(t.RaidId, RAID_ID_SET)
	local difficulty = V.enum(t.Difficulty, RAID_DIFFICULTY_SET)
	local visibility = V.enum(t.Visibility, RAID_VISIBILITY_SET)
	if raidId == nil or difficulty == nil or visibility == nil then
		return nil, "campos inválidos"
	end
	return {
		RaidId = raidId,
		Difficulty = difficulty :: Types.RaidDifficulty,
		Visibility = visibility :: Types.RaidRoomVisibility,
	},
		nil
end

local JOIN_RAID_KEYS = keySet({ "RoomId" })
local function validateJoinRaidRoom(payload: unknown): (JoinRaidRoomRequest?, string?)
	local t = V.shape(payload, JOIN_RAID_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local roomId = V.id(t.RoomId)
	if roomId == nil then
		return nil, "campos inválidos"
	end
	return { RoomId = roomId }, nil
end

local SET_READY_KEYS = keySet({ "Ready" })
local function validateSetRaidReady(payload: unknown): (SetRaidReadyRequest?, string?)
	local t = V.shape(payload, SET_READY_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local okReady, ready = V.boolean(t.Ready)
	if not okReady then
		return nil, "campos inválidos"
	end
	return { Ready = ready }, nil
end

local KICK_KEYS = keySet({ "UserId" })
local function validateKickRaidMember(payload: unknown): (KickRaidMemberRequest?, string?)
	local t = V.shape(payload, KICK_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local userId = V.integer(t.UserId, 1, 9007199254740991)
	if userId == nil then
		return nil, "campos inválidos"
	end
	return { UserId = userId }, nil
end

local TX_ONLY_KEYS = keySet({ "TxId" })
local function validateTxOnly(payload: unknown): (TxOnlyRequest?, string?)
	local t = V.shape(payload, TX_ONLY_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local txId = V.txId(t.TxId)
	if txId == nil then
		return nil, "campos inválidos"
	end
	return { TxId = txId }, nil
end

local START_INFINITE_KEYS = keySet({ "FromCheckpoint", "TxId" })
local function validateStartInfinite(payload: unknown): (StartInfiniteRequest?, string?)
	local t = V.shape(payload, START_INFINITE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local okFlag, fromCheckpoint = V.boolean(t.FromCheckpoint)
	local txId = V.txId(t.TxId)
	if not okFlag or txId == nil then
		return nil, "campos inválidos"
	end
	return { FromCheckpoint = fromCheckpoint, TxId = txId }, nil
end

local CHALLENGE_PVP_KEYS = keySet({ "OpponentUserId", "TxId" })
local function validateChallengePvP(payload: unknown): (ChallengePvPRequest?, string?)
	local t = V.shape(payload, CHALLENGE_PVP_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local userId = V.integer(t.OpponentUserId, 0, 9007199254740991)
	local txId = V.txId(t.TxId)
	if userId == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { OpponentUserId = userId, TxId = txId }, nil
end

local SEARCH_GUILDS_KEYS = keySet({ "Query" })
local function validateSearchGuilds(payload: unknown): (SearchGuildsRequest?, string?)
	local t = V.shape(payload, SEARCH_GUILDS_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local query = V.string(t.Query, 24)
	if query == nil then
		return nil, "campos inválidos"
	end
	return { Query = query }, nil
end

local CREATE_GUILD_KEYS = keySet({ "Name", "Tag", "TxId" })
local function validateCreateGuild(payload: unknown): (CreateGuildRequest?, string?)
	local t = V.shape(payload, CREATE_GUILD_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local name = V.string(t.Name, GameConstants.Guild.NameMaxLength)
	local tag = V.string(t.Tag, GameConstants.Guild.TagMaxLength)
	local txId = V.txId(t.TxId)
	if name == nil or tag == nil or txId == nil then
		return nil, "campos inválidos"
	end
	if #name < GameConstants.Guild.NameMinLength or #tag < GameConstants.Guild.TagMinLength then
		return nil, "tamanho inválido"
	end
	if string.match(name, "^[%w ]+$") == nil or string.match(tag, "^[%w]+$") == nil then
		return nil, "caracteres inválidos"
	end
	return { Name = name, Tag = string.upper(tag), TxId = txId }, nil
end

local GUILD_ID_KEYS = keySet({ "GuildId" })
local function validateGuildId(payload: unknown): (GuildIdRequest?, string?)
	local t = V.shape(payload, GUILD_ID_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local guildId = V.id(t.GuildId)
	if guildId == nil then
		return nil, "campos inválidos"
	end
	return { GuildId = guildId }, nil
end

local INVITE_GUILD_KEYS = keySet({ "UserId" })
local function validateInviteToGuild(payload: unknown): (InviteToGuildRequest?, string?)
	local t = V.shape(payload, INVITE_GUILD_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local userId = V.integer(t.UserId, 1, 9007199254740991)
	if userId == nil then
		return nil, "campos inválidos"
	end
	return { UserId = userId }, nil
end

local RESPOND_INVITE_KEYS = keySet({ "GuildId", "Accept" })
local function validateRespondGuildInvite(payload: unknown): (RespondGuildInviteRequest?, string?)
	local t = V.shape(payload, RESPOND_INVITE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local guildId = V.id(t.GuildId)
	local okAccept, accept = V.boolean(t.Accept)
	if guildId == nil or not okAccept then
		return nil, "campos inválidos"
	end
	return { GuildId = guildId, Accept = accept }, nil
end

local GUILD_ROLE_SET = keySet({ "Officer", "Member" })
local SET_GUILD_ROLE_KEYS = keySet({ "UserId", "Role" })
local function validateSetGuildRole(payload: unknown): (SetGuildRoleRequest?, string?)
	local t = V.shape(payload, SET_GUILD_ROLE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local userId = V.integer(t.UserId, 1, 9007199254740991)
	local role = V.enum(t.Role, GUILD_ROLE_SET)
	if userId == nil or role == nil then
		return nil, "campos inválidos"
	end
	return { UserId = userId, Role = role :: Types.GuildRole }, nil
end

local SET_GUILD_OPEN_KEYS = keySet({ "Open" })
local function validateSetGuildOpen(payload: unknown): (SetGuildOpenRequest?, string?)
	local t = V.shape(payload, SET_GUILD_OPEN_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local okOpen, open = V.boolean(t.Open)
	if not okOpen then
		return nil, "campos inválidos"
	end
	return { Open = open }, nil
end

local CONTRIBUTE_GUILD_KEYS = keySet({ "Gold", "TxId" })
local function validateContributeGuild(payload: unknown): (ContributeGuildRequest?, string?)
	local t = V.shape(payload, CONTRIBUTE_GUILD_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local gold = V.integer(
		t.Gold,
		GameConstants.Guild.ContributionGoldPerPoint,
		GameConstants.Guild.MaxContributionGoldPerRequest
	)
	local txId = V.txId(t.TxId)
	if gold == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { Gold = gold, TxId = txId }, nil
end

local CLAIM_GUILD_MISSION_KEYS = keySet({ "MissionId", "TxId" })
local function validateClaimGuildMission(payload: unknown): (ClaimGuildMissionRequest?, string?)
	local t = V.shape(payload, CLAIM_GUILD_MISSION_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local missionId = V.id(t.MissionId)
	local txId = V.txId(t.TxId)
	if missionId == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { MissionId = missionId, TxId = txId }, nil
end

local BUY_GUILD_SHOP_KEYS = keySet({ "ItemId", "TxId" })
local function validateBuyGuildShopItem(payload: unknown): (BuyGuildShopItemRequest?, string?)
	local t = V.shape(payload, BUY_GUILD_SHOP_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local itemId = V.id(t.ItemId)
	local txId = V.txId(t.TxId)
	if itemId == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { ItemId = itemId, TxId = txId }, nil
end

local ITEM_KIND_SET = keySet({ "Hero", "Pet", "Gear", "Crest" })
local ITEM_REF_KEYS = keySet({ "Kind", "Uid" })
local function parseItemRef(value: unknown): Types.ItemRef?
	local t = V.shape(value, ITEM_REF_KEYS)
	if t == nil then
		return nil
	end
	local kind = V.enum(t.Kind, ITEM_KIND_SET)
	local uid = V.id(t.Uid)
	if kind == nil or uid == nil then
		return nil
	end
	return { Kind = kind :: Types.TradeItemKind, Uid = uid }
end

local REQUEST_TRADE_KEYS = keySet({ "UserId" })
local function validateRequestTrade(payload: unknown): (RequestTradeRequest?, string?)
	local t = V.shape(payload, REQUEST_TRADE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local userId = V.integer(t.UserId, 1, 9007199254740991)
	if userId == nil then
		return nil, "campos inválidos"
	end
	return { UserId = userId }, nil
end

local RESPOND_TRADE_KEYS = keySet({ "TradeId", "Accept" })
local function validateRespondTrade(payload: unknown): (RespondTradeRequest?, string?)
	local t = V.shape(payload, RESPOND_TRADE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local tradeId = V.id(t.TradeId)
	local okAccept, accept = V.boolean(t.Accept)
	if tradeId == nil or not okAccept then
		return nil, "campos inválidos"
	end
	return { TradeId = tradeId, Accept = accept }, nil
end

local SET_TRADE_OFFER_KEYS = keySet({ "TradeId", "Items", "MarketShards" })
local function validateSetTradeOffer(payload: unknown): (SetTradeOfferRequest?, string?)
	local t = V.shape(payload, SET_TRADE_OFFER_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local tradeId = V.id(t.TradeId)
	local shards = V.integer(t.MarketShards, 0, GameConstants.Auction.MaxPrice)
	local raw = V.array(t.Items, GameConstants.Trade.MaxItemsPerSide)
	if tradeId == nil or shards == nil or raw == nil then
		return nil, "campos inválidos"
	end
	local items: { Types.ItemRef } = {}
	local seen: { [string]: boolean } = {}
	for _, entry in raw do
		local ref = parseItemRef(entry)
		if ref == nil or seen[ref.Uid] then
			return nil, "item inválido"
		end
		seen[ref.Uid] = true
		table.insert(items, ref)
	end
	return { TradeId = tradeId, Items = items, MarketShards = shards }, nil
end

local CONFIRM_TRADE_KEYS = keySet({ "TradeId", "Confirmed" })
local function validateConfirmTrade(payload: unknown): (ConfirmTradeRequest?, string?)
	local t = V.shape(payload, CONFIRM_TRADE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local tradeId = V.id(t.TradeId)
	local okConfirmed, confirmed = V.boolean(t.Confirmed)
	if tradeId == nil or not okConfirmed then
		return nil, "campos inválidos"
	end
	return { TradeId = tradeId, Confirmed = confirmed }, nil
end

local TRADE_ID_KEYS = keySet({ "TradeId" })
local function validateTradeId(payload: unknown): (TradeIdRequest?, string?)
	local t = V.shape(payload, TRADE_ID_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local tradeId = V.id(t.TradeId)
	if tradeId == nil then
		return nil, "campos inválidos"
	end
	return { TradeId = tradeId }, nil
end

local AUCTION_KIND_SET = keySet({ "", "Hero", "Pet", "Gear", "Crest" })
local AUCTION_SORT_SET = keySet({ "PriceAsc", "PriceDesc", "Newest" })
local SEARCH_AUCTION_KEYS = keySet({ "Kind", "Rarity", "Sort", "Page" })
local function validateSearchAuction(payload: unknown): (SearchAuctionRequest?, string?)
	local t = V.shape(payload, SEARCH_AUCTION_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local kind = V.enum(t.Kind, AUCTION_KIND_SET)
	local rarity = if t.Rarity == "" then "" else V.enum(t.Rarity, RARITIES)
	local sort = V.enum(t.Sort, AUCTION_SORT_SET)
	local page = V.integer(t.Page, 1, GameConstants.Auction.MaxPages)
	if kind == nil or rarity == nil or sort == nil or page == nil then
		return nil, "campos inválidos"
	end
	return { Kind = kind, Rarity = rarity, Sort = sort, Page = page }, nil
end

local PREVIEW_AUCTION_KEYS = keySet({ "Item", "Price" })
local function validatePreviewAuctionListing(payload: unknown): (PreviewAuctionListingRequest?, string?)
	local t = V.shape(payload, PREVIEW_AUCTION_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local item = parseItemRef(t.Item)
	local price = V.integer(t.Price, GameConstants.Auction.MinPrice, GameConstants.Auction.MaxPrice)
	if item == nil or price == nil then
		return nil, "campos inválidos"
	end
	return { Item = item, Price = price }, nil
end

local CREATE_AUCTION_KEYS = keySet({ "Item", "Price", "TxId" })
local function validateCreateAuctionListing(payload: unknown): (CreateAuctionListingRequest?, string?)
	local t = V.shape(payload, CREATE_AUCTION_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local item = parseItemRef(t.Item)
	local price = V.integer(t.Price, GameConstants.Auction.MinPrice, GameConstants.Auction.MaxPrice)
	local txId = V.txId(t.TxId)
	if item == nil or price == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { Item = item, Price = price, TxId = txId }, nil
end

local LISTING_ID_KEYS = keySet({ "ListingId", "TxId" })
local function validateListingId(payload: unknown): (ListingIdRequest?, string?)
	local t = V.shape(payload, LISTING_ID_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local listingId = V.id(t.ListingId)
	local txId = V.txId(t.TxId)
	if listingId == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { ListingId = listingId, TxId = txId }, nil
end

local CLAIM_MAIL_KEYS = keySet({ "MailId", "TxId" })
local function validateClaimMail(payload: unknown): (ClaimMailRequest?, string?)
	local t = V.shape(payload, CLAIM_MAIL_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local mailId = V.id(t.MailId)
	local txId = V.txId(t.TxId)
	if mailId == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { MailId = mailId, TxId = txId }, nil
end

local LOCK_KEYS = keySet({ "Uid", "Locked" })
local function validateLockUnit(payload: unknown): (LockUnitRequest?, string?)
	local t = V.shape(payload, LOCK_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local uid = V.id(t.Uid)
	local okLocked, locked = V.boolean(t.Locked)
	if uid == nil or not okLocked then
		return nil, "campos inválidos"
	end
	return { Uid = uid, Locked = locked }, nil
end

local SELL_KEYS = keySet({ "Uids", "TxId" })
local function validateSellUnits(payload: unknown): (SellUnitsRequest?, string?)
	local t = V.shape(payload, SELL_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local uids = V.idArray(t.Uids, 1, GameConstants.Inventory.MaxSellPerRequest, false)
	local txId = V.txId(t.TxId)
	if uids == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { Uids = uids, TxId = txId }, nil
end

local START_BATTLE_KEYS = keySet({ "StageId" })
local function validateStartBattle(payload: unknown): (StartBattleRequest?, string?)
	local t = V.shape(payload, START_BATTLE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local stageId = V.id(t.StageId)
	if stageId == nil then
		return nil, "campos inválidos"
	end
	return { StageId = stageId }, nil
end

local BATTLE_REF_KEYS = keySet({ "BattleId" })
local function validateBattleRef(payload: unknown): (BattleRefRequest?, string?)
	local t = V.shape(payload, BATTLE_REF_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local battleId = V.id(t.BattleId)
	if battleId == nil then
		return nil, "campos inválidos"
	end
	return { BattleId = battleId }, nil
end

local SETTINGS_KEYS =
	keySet({ "BattleSpeed", "AutoBattle", "AutoContinue", "SkipSummonAnimation", "MusicVolume", "SfxVolume" })
local AUTO_CONTINUE_MODES = keySet({ "Off", "Repeat", "Next" })
local function validateUpdateSettings(payload: unknown): (UpdateSettingsRequest?, string?)
	local t = V.shape(payload, SETTINGS_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local result: UpdateSettingsRequest = {}
	local changed = false
	if t.BattleSpeed ~= nil then
		local speed = V.integer(t.BattleSpeed, 1, GameConstants.Speed.GamepassMaxSpeed)
		if speed == nil then
			return nil, "velocidade inválida"
		end
		result.BattleSpeed = speed
		changed = true
	end
	if t.AutoBattle ~= nil then
		local ok, value = V.boolean(t.AutoBattle)
		if not ok then
			return nil, "AutoBattle inválido"
		end
		result.AutoBattle = value
		changed = true
	end
	if t.AutoContinue ~= nil then
		local mode = V.enum(t.AutoContinue, AUTO_CONTINUE_MODES)
		if mode == nil then
			return nil, "AutoContinue inválido"
		end
		result.AutoContinue = mode :: Types.AutoContinueMode
		changed = true
	end
	if t.SkipSummonAnimation ~= nil then
		local ok, value = V.boolean(t.SkipSummonAnimation)
		if not ok then
			return nil, "SkipSummonAnimation inválido"
		end
		result.SkipSummonAnimation = value
		changed = true
	end
	if t.MusicVolume ~= nil then
		local volume = V.number(t.MusicVolume, 0, 1)
		if volume == nil then
			return nil, "MusicVolume inválido"
		end
		result.MusicVolume = volume
		changed = true
	end
	if t.SfxVolume ~= nil then
		local volume = V.number(t.SfxVolume, 0, 1)
		if volume == nil then
			return nil, "SfxVolume inválido"
		end
		result.SfxVolume = volume
		changed = true
	end
	if not changed then
		return nil, "nenhuma configuração enviada"
	end
	return result, nil
end

local CLAIM_QUEST_KEYS = keySet({ "QuestId" })
local function validateClaimQuest(payload: unknown): (ClaimQuestRequest?, string?)
	local t = V.shape(payload, CLAIM_QUEST_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local questId = V.id(t.QuestId)
	if questId == nil then
		return nil, "campos inválidos"
	end
	return { QuestId = questId }, nil
end

local CLAIM_MILESTONE_KEYS = keySet({ "MilestoneId" })
local function validateClaimIndexMilestone(payload: unknown): (ClaimIndexMilestoneRequest?, string?)
	local t = V.shape(payload, CLAIM_MILESTONE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local milestoneId = V.id(t.MilestoneId)
	if milestoneId == nil then
		return nil, "campos inválidos"
	end
	return { MilestoneId = milestoneId }, nil
end

local EQUIP_TITLE_KEYS = keySet({ "TitleId" })
local function validateEquipTitle(payload: unknown): (EquipTitleRequest?, string?)
	local t = V.shape(payload, EQUIP_TITLE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local titleId = V.optionalId(t.TitleId)
	if titleId == nil then
		return nil, "campos inválidos"
	end
	return { TitleId = titleId }, nil
end

local BUY_SHOP_KEYS = keySet({ "ItemId", "TxId" })
local function validateBuyShopItem(payload: unknown): (BuyShopItemRequest?, string?)
	local t = V.shape(payload, BUY_SHOP_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local itemId = V.id(t.ItemId)
	local txId = V.txId(t.TxId)
	if itemId == nil or txId == nil then
		return nil, "campos inválidos"
	end
	return { ItemId = itemId, TxId = txId }, nil
end

local REDEEM_KEYS = keySet({ "Code", "TxId" })
local function validateRedeemCode(payload: unknown): (RedeemCodeRequest?, string?)
	local t = V.shape(payload, REDEEM_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local code = V.string(t.Code, GameConstants.Codes.MaxCodeLength)
	local txId = V.txId(t.TxId)
	if code == nil or txId == nil or #code == 0 or string.match(code, "^%w+$") == nil then
		return nil, "código inválido"
	end
	return { Code = string.upper(code), TxId = txId }, nil
end

local TRAINING_KEYS = keySet({ "Enabled" })
local function validateSetTrainingDummy(payload: unknown): (SetTrainingDummyRequest?, string?)
	local t = V.shape(payload, TRAINING_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local ok, enabled = V.boolean(t.Enabled)
	if not ok then
		return nil, "campos inválidos"
	end
	return { Enabled = enabled }, nil
end

local USE_ULTIMATE_KEYS = keySet({ "BattleId", "Slot" })
local function validateUseUltimate(payload: unknown): (UseUltimateEvent?, string?)
	local t = V.shape(payload, USE_ULTIMATE_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local battleId = V.id(t.BattleId)
	local slot = V.integer(t.Slot, 1, GameConstants.Team.HeroSlots)
	if battleId == nil or slot == nil then
		return nil, "campos inválidos"
	end
	return { BattleId = battleId, Slot = slot }, nil
end

local ACTIVITY_KEYS = keySet({ "InputCount" })
local function validateActivityPing(payload: unknown): (ActivityPingEvent?, string?)
	local t = V.shape(payload, ACTIVITY_KEYS)
	if t == nil then
		return nil, "formato inválido"
	end
	local inputCount = V.integer(t.InputCount, 0, 500)
	if inputCount == nil then
		return nil, "campos inválidos"
	end
	return { InputCount = inputCount }, nil
end

-- =====================================================================
-- Registro de Remotes
-- =====================================================================

local function limit(capacity: number, refillPerSecond: number): RateLimit
	return table.freeze({ Capacity = capacity, RefillPerSecond = refillPerSecond })
end

local function request<T>(
	name: string,
	rateLimit: RateLimit,
	requiresProfile: boolean,
	validate: Validator<T>
): RequestSpec<T>
	return table.freeze({
		Name = name,
		Kind = "Request" :: "Request",
		RateLimit = rateLimit,
		RequiresProfile = requiresProfile,
		Validate = validate,
	})
end

local function clientEvent<T>(name: string, rateLimit: RateLimit, validate: Validator<T>): ClientEventSpec<T>
	return table.freeze({
		Name = name,
		Kind = "ClientEvent" :: "ClientEvent",
		RateLimit = rateLimit,
		RequiresProfile = true,
		Validate = validate,
	})
end

local function serverEvent(name: string): ServerEventSpec
	return table.freeze({ Name = name, Kind = "ServerEvent" :: "ServerEvent" })
end

local Requests = table.freeze({
	GetInitialState = request("GetInitialState", limit(2, 0.2), false, validateEmpty),
	Summon = request("Summon", limit(3, 1), true, validateSummon),
	SetTeam = request("SetTeam", limit(5, 2), true, validateSetTeam),
	SetAutoSell = request("SetAutoSell", limit(10, 2), true, validateSetAutoSell),
	LevelUpHero = request("LevelUpHero", limit(6, 3), true, validateLevelUpHero),
	LevelUpPet = request("LevelUpPet", limit(6, 3), true, validateLevelUpPet),
	MergeDuplicates = request("MergeDuplicates", limit(4, 1), true, validateMergeDuplicates),
	AwakenHero = request("AwakenHero", limit(3, 0.5), true, validateAwakenHero),
	GetRaidOverview = request("GetRaidOverview", limit(4, 1), true, validateEmpty),
	CreateRaidRoom = request("CreateRaidRoom", limit(3, 0.3), true, validateCreateRaidRoom),
	JoinRaidRoom = request("JoinRaidRoom", limit(4, 0.5), true, validateJoinRaidRoom),
	LeaveRaidRoom = request("LeaveRaidRoom", limit(4, 1), true, validateEmpty),
	SetRaidReady = request("SetRaidReady", limit(6, 2), true, validateSetRaidReady),
	KickRaidMember = request("KickRaidMember", limit(4, 1), true, validateKickRaidMember),
	StartRaid = request("StartRaid", limit(2, 0.2), true, validateTxOnly),
	StartInfinite = request("StartInfinite", limit(3, 0.5), true, validateStartInfinite),
	GetInfiniteOverview = request("GetInfiniteOverview", limit(4, 1), true, validateEmpty),
	GetWorldBossState = request("GetWorldBossState", limit(4, 0.5), true, validateEmpty),
	JoinWorldBoss = request("JoinWorldBoss", limit(2, 0.2), true, validateTxOnly),
	ClaimWorldBossReward = request("ClaimWorldBossReward", limit(2, 0.2), true, validateTxOnly),
	GetPvPOverview = request("GetPvPOverview", limit(4, 0.5), true, validateEmpty),
	ChallengePvP = request("ChallengePvP", limit(2, 0.2), true, validateChallengePvP),
	GetGuild = request("GetGuild", limit(4, 0.5), true, validateEmpty),
	SearchGuilds = request("SearchGuilds", limit(4, 0.5), true, validateSearchGuilds),
	CreateGuild = request("CreateGuild", limit(2, 0.1), true, validateCreateGuild),
	JoinGuild = request("JoinGuild", limit(3, 0.2), true, validateGuildId),
	InviteToGuild = request("InviteToGuild", limit(4, 0.5), true, validateInviteToGuild),
	RespondGuildInvite = request("RespondGuildInvite", limit(4, 0.5), true, validateRespondGuildInvite),
	LeaveGuild = request("LeaveGuild", limit(2, 0.1), true, validateEmpty),
	SetGuildRole = request("SetGuildRole", limit(4, 0.5), true, validateSetGuildRole),
	KickGuildMember = request("KickGuildMember", limit(4, 0.5), true, validateKickRaidMember),
	SetGuildOpen = request("SetGuildOpen", limit(4, 0.5), true, validateSetGuildOpen),
	ContributeGuild = request("ContributeGuild", limit(4, 1), true, validateContributeGuild),
	ClaimGuildMission = request("ClaimGuildMission", limit(4, 1), true, validateClaimGuildMission),
	AttackGuildBoss = request("AttackGuildBoss", limit(2, 0.2), true, validateTxOnly),
	BuyGuildShopItem = request("BuyGuildShopItem", limit(4, 1), true, validateBuyGuildShopItem),
	RequestTrade = request("RequestTrade", limit(3, 0.3), true, validateRequestTrade),
	RespondTrade = request("RespondTrade", limit(4, 0.5), true, validateRespondTrade),
	SetTradeOffer = request("SetTradeOffer", limit(10, 3), true, validateSetTradeOffer),
	ConfirmTrade = request("ConfirmTrade", limit(6, 2), true, validateConfirmTrade),
	CancelTrade = request("CancelTrade", limit(4, 1), true, validateTradeId),
	GetAuctionOverview = request("GetAuctionOverview", limit(4, 0.5), true, validateEmpty),
	SearchAuction = request(
		"SearchAuction",
		limit(10, GameConstants.Auction.SearchesPerMinute / 60),
		true,
		validateSearchAuction
	),
	PreviewAuctionListing = request("PreviewAuctionListing", limit(10, 3), true, validatePreviewAuctionListing),
	CreateAuctionListing = request("CreateAuctionListing", limit(3, 0.3), true, validateCreateAuctionListing),
	CancelAuctionListing = request("CancelAuctionListing", limit(4, 0.5), true, validateListingId),
	BuyAuctionListing = request("BuyAuctionListing", limit(4, 0.5), true, validateListingId),
	ClaimMail = request("ClaimMail", limit(6, 2), true, validateClaimMail),
	ClaimAllMail = request("ClaimAllMail", limit(2, 0.2), true, validateTxOnly),
	EquipGear = request("EquipGear", limit(8, 3), true, validateEquipGear),
	UnequipGear = request("UnequipGear", limit(8, 3), true, validateGearTx),
	ReforgeGear = request("ReforgeGear", limit(6, 2), true, validateGearTx),
	EquipCrest = request("EquipCrest", limit(8, 3), true, validateEquipCrest),
	UnequipCrest = request("UnequipCrest", limit(8, 3), true, validateUnequipCrest),
	RerollCrest = request("RerollCrest", limit(6, 1.5), true, validateRerollCrest),
	LockUnit = request("LockUnit", limit(10, 5), true, validateLockUnit),
	SellUnits = request("SellUnits", limit(3, 1), true, validateSellUnits),
	StartBattle = request("StartBattle", limit(3, 0.5), true, validateStartBattle),
	RetreatBattle = request("RetreatBattle", limit(3, 1), true, validateBattleRef),
	UpdateSettings = request("UpdateSettings", limit(6, 2), true, validateUpdateSettings),
	ClaimQuest = request("ClaimQuest", limit(6, 2), true, validateClaimQuest),
	ClaimDailyLogin = request("ClaimDailyLogin", limit(2, 0.2), true, validateEmpty),
	ClaimIndexMilestone = request("ClaimIndexMilestone", limit(4, 1), true, validateClaimIndexMilestone),
	ClaimOfflineRewards = request("ClaimOfflineRewards", limit(2, 0.2), true, validateEmpty),
	ClaimVipDaily = request("ClaimVipDaily", limit(2, 0.2), true, validateEmpty),
	EquipTitle = request("EquipTitle", limit(5, 1), true, validateEquipTitle),
	BuyShopItem = request("BuyShopItem", limit(3, 1), true, validateBuyShopItem),
	RedeemCode = request(
		"RedeemCode",
		limit(GameConstants.Codes.AttemptsPerMinute, GameConstants.Codes.AttemptsPerMinute / 60),
		true,
		validateRedeemCode
	),
	SetTrainingDummy = request("SetTrainingDummy", limit(3, 0.5), true, validateSetTrainingDummy),
})

local ClientEvents = table.freeze({
	UseUltimate = clientEvent("UseUltimate", limit(8, 4), validateUseUltimate),
	ActivityPing = clientEvent("ActivityPing", limit(2, 0.1), validateActivityPing),
})

-- Payload de cada ServerEvent:
--   ProfileReady  -> ProfileReadyPayload
--   ProfilePatch  -> Types.ProfilePatch
--   SessionUpdate -> Types.SessionView
--   BattleStart   -> Types.BattleStartPacket
--   CombatTick    -> Types.CombatTickPacket
--   Notify        -> Types.Notification
--   RewardPopup   -> Types.RewardPopup
--   BadgeAwarded  -> BadgeAwardedPayload
local ServerEvents = table.freeze({
	ProfileReady = serverEvent("ProfileReady"),
	ProfilePatch = serverEvent("ProfilePatch"),
	SessionUpdate = serverEvent("SessionUpdate"),
	BattleStart = serverEvent("BattleStart"),
	CombatTick = serverEvent("CombatTick"),
	Notify = serverEvent("Notify"),
	RewardPopup = serverEvent("RewardPopup"),
	BadgeAwarded = serverEvent("BadgeAwarded"),
	-- [WAVE 2] RaidRoomUpdate -> RaidRoomView? (nil = sala fechada/saiu); RaidProgress -> RaidProgressView;
	-- RaidSummary -> RaidSummaryView; PvPResult -> PvPResultView; WorldBossUpdate -> WorldBossView.
	RaidRoomUpdate = serverEvent("RaidRoomUpdate"),
	RaidProgress = serverEvent("RaidProgress"),
	RaidSummary = serverEvent("RaidSummary"),
	PvPResult = serverEvent("PvPResult"),
	WorldBossUpdate = serverEvent("WorldBossUpdate"),
	-- [WAVE 3] GuildUpdate -> GuildView? (nil = saiu/foi expulso); GuildInviteReceived -> GuildSummary.
	GuildUpdate = serverEvent("GuildUpdate"),
	GuildInviteReceived = serverEvent("GuildInviteReceived"),
	-- [WAVE 4] TradeUpdate -> TradeView? (nil = encerrada/fechada); TradeRequestReceived -> TradeRequestNotice.
	TradeUpdate = serverEvent("TradeUpdate"),
	TradeRequestReceived = serverEvent("TradeRequestReceived"),
})

-- Construtores de resposta (servidor) para manter o envelope consistente.
local function ok<T>(data: T): Types.Response<T>
	return { Ok = true, Data = data }
end

-- Failure é membro de Response<T> para qualquer T, então não precisa de genérico.
local function fail(errorCode: Types.ErrorCode, message: string): Types.Failure
	return { Ok = false, Error = errorCode, Message = message }
end

-- Lista apagada de todos os Requests e ClientEvents (para o NetworkService criar Remotes).
local function listSpecs(): { AnySpec }
	local list: { AnySpec } = {}
	for _, spec in Requests :: { [string]: any } do
		table.insert(list, spec :: AnySpec)
	end
	for _, spec in ClientEvents :: { [string]: any } do
		table.insert(list, spec :: AnySpec)
	end
	table.sort(list, function(a, b)
		return a.Name < b.Name
	end)
	return list
end

local NetworkSchema = {
	RemoteFolderName = NET.RemoteFolderName,
	ListSpecs = listSpecs,
	Requests = Requests,
	ClientEvents = ClientEvents,
	ServerEvents = ServerEvents,
	Validate = table.freeze(V),
	Ok = ok,
	Fail = fail,
}

return table.freeze(NetworkSchema)
