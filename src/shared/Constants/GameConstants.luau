--!strict
--[[
	GameConstants.luau — Constantes globais de design, economia e segurança (Fase 1, Orquestrador).

	- Módulo puro: sem Instances e sem userdata (cores em hex) para rodar também no Lune.
	- Valores marcados [BALANCEAMENTO] são propostas aprovadas no Gate 1 e podem ser ajustados
	  sem mudar contratos.
	- NewProfileTemplate() é a única fonte do formato inicial do ProfileData.
]]

local Types = require("../Types")

type Rarity = Types.Rarity
type Element = Types.Element
type CurrencyId = Types.CurrencyId

local GameConstants = {}

-- =====================================================================
-- Identidade
-- =====================================================================

GameConstants.Game = {
	Name = "Pixel Soul Legends",
	Theme = "Anime Shonen",
	Version = "0.1.0",
	SchemaVersion = 1,
	MaxPlayers = 24,
}

-- =====================================================================
-- Persistência
-- =====================================================================

GameConstants.Persistence = {
	ProfileStoreName = "PlayerProfiles_v1",
	-- Padrão exigido pelo RTBF automático da Roblox: "User_{UserId}".
	ProfileKeyPrefix = "User_",
	-- Sem API Services (Studio não publicado) o ProfileStore cai no mock em memória sozinho.
	-- Studio com API Services DESLIGADO: ProfileStore usa mock em memória automaticamente.
	-- Studio com API Services LIGADO: grava no DataStore real, a menos que isto seja true.
	ForceMockInStudio = false,
	-- Idempotência de ProcessReceipt: PurchaseId -> unix, podado por idade e por teto.
	MaxProcessedPurchaseIds = 500,
	PurchaseIdRetentionSeconds = 30 * 86400,
	-- Convenção de migração: subir Game.SchemaVersion e registrar Migrations[versãoAnterior]
	-- no DataService (Agente 1). Migrações são puras, idempotentes e só adicionam/convertem campos.
	-- [ETAPA 2] Stores auxiliares; chaves de jogador sempre ProfileKeyPrefix .. UserId (RTBF).
	TradeAuditStoreName = "TradeAudit_v1",
	AuctionEscrowStoreName = "AuctionEscrow_v1",
	GuildStoreName = "Guilds_v1",
	KickMessageSessionLocked = "Seu perfil está aberto em outro servidor. Tente novamente em alguns segundos.",
	KickMessageLoadFailed = "Não foi possível carregar seu perfil com segurança. Tente entrar novamente.",
}

-- =====================================================================
-- Raridades (7 níveis)
-- =====================================================================

local RarityOrder: { Rarity } = { "Common", "Rare", "Epic", "Legendary", "Mythic", "Secret", "Divine" }

local RarityRank: { [Rarity]: number } = {
	Common = 1,
	Rare = 2,
	Epic = 3,
	Legendary = 4,
	Mythic = 5,
	Secret = 6,
	Divine = 7,
}

GameConstants.Rarity = {
	Order = RarityOrder,
	Rank = RarityRank,
	DisplayName = {
		Common = "Comum",
		Rare = "Raro",
		Epic = "Épico",
		Legendary = "Lendário",
		Mythic = "Mítico",
		Secret = "Secreto",
		Divine = "Divino",
	} :: { [Rarity]: string },
	-- Cor principal (bordas, textos, partículas). Paleta Anime Shonen (dourado e índigo), sem roxo neon.
	ColorHex = {
		Common = "#A8B0BC",
		Rare = "#3D8BE0",
		Epic = "#8C6BB8",
		Legendary = "#F2A51A",
		Mythic = "#E0344F",
		Secret = "#17B3A3",
		Divine = "#FFF1B8",
	} :: { [Rarity]: string },
	-- Fundo dos retratos (seção 4.2C do CLAUDE.md).
	PortraitBackgroundHex = {
		Common = "#2B303B",
		Rare = "#1E293B",
		Epic = "#4C1D95",
		Legendary = "#B45309",
		Mythic = "#9F1239",
		Secret = "#0F766E",
		Divine = "#0F766E",
	} :: { [Rarity]: string },
	-- [BALANCEAMENTO] Ouro recebido ao vender/auto-vender um herói desta raridade.
	SellGold = {
		Common = 20,
		Rare = 60,
		Epic = 200,
		Legendary = 800,
		Mythic = 3000,
		Secret = 10000,
		Divine = 25000,
	} :: { [Rarity]: number },
	-- Raridades que podem ser auto-vendidas (nunca Legendary ou acima).
	AutoSellAllowed = {
		Common = true,
		Rare = true,
		Epic = true,
		Legendary = false,
		Mythic = false,
		Secret = false,
		Divine = false,
	} :: { [Rarity]: boolean },
}

-- =====================================================================
-- Elementos
-- =====================================================================

local ElementOrder: { Element } = { "Fire", "Water", "Nature", "Light", "Dark" }

GameConstants.Element = {
	Order = ElementOrder,
	DisplayName = {
		Fire = "Fogo",
		Water = "Água",
		Nature = "Natureza",
		Light = "Luz",
		Dark = "Trevas",
	} :: { [Element]: string },
	ColorHex = {
		Fire = "#F2643A",
		Water = "#3AA0F2",
		Nature = "#5BBF4A",
		Light = "#F5D45B",
		Dark = "#3E3A6B",
	} :: { [Element]: string },
	-- Clã temático de cada elemento (Anime Shonen).
	Faction = {
		Fire = "Clã da Brasa",
		Water = "Dojo da Maré Azul",
		Nature = "Irmandade da Floresta",
		Light = "Ordem do Alvorecer",
		Dark = "Seita do Eclipse",
	} :: { [Element]: string },
	-- Atacante -> lista de elementos sobre os quais tem vantagem.
	StrongAgainst = {
		Fire = { "Nature" },
		Water = { "Fire" },
		Nature = { "Water" },
		Light = { "Dark" },
		Dark = { "Light" },
	} :: { [Element]: { Element } },
	AdvantageMultiplier = 1.25, -- [BALANCEAMENTO]
	DisadvantageMultiplier = 0.8, -- [BALANCEAMENTO] Fire/Water/Nature no sentido inverso
}

-- =====================================================================
-- Time e Combate
-- =====================================================================

GameConstants.Team = {
	HeroSlots = 4,
	PetSlots = 1,
	PetSlotIndex = 5, -- slot do pet no combate
	FirstEnemySlot = 6,
}

GameConstants.Combat = {
	TickSeconds = 0.2, -- 5 Hz fixo; 2x/3x roda 2/3 passos por tick (não aumenta a frequência)
	MaxStepsPerTick = 3,
	MaxEnergy = 100,
	EnergyPerBasic = 20,
	EnergyOnHitTaken = 10,
	MaxEnemiesPerWave = 5,
	MaxWaves = 10,
	MaxTicksPerBattle = 1800, -- 6 min de simulação em 1x; ao estourar = derrota
	DefenseScaling = 300, -- dano * Scaling / (Scaling + Defesa) [BALANCEAMENTO]
	MinDamage = 1,
	CritChanceCap = 0.75,
	BaseCritDamage = 0.5,
	-- Janela tática: Ultimate manual dentro do telegraph interrompe o chefe.
	InterruptDamageBonus = 0.60, -- [Fase 4] 0.35 -> 0.60 (calibração aprovada)
	InterruptLootBonus = 0.35,
	DefaultTelegraphWindowTicks = 12, -- 2.4 s em 1x [Fase 4: 10 -> 12]
	MaxConcurrentBattles = 24,
	MaxEventsPerPacket = 64,
	ResultScreenSeconds = 3,
}

-- Fase 3.5: Ultimates Combinadas (Duo). [BALANCEAMENTO: calibrar na Fase 4]
GameConstants.Duo = {
	ActivatorEnergy = 100, -- energia mínima de quem aciona (cheia)
	PartnerEnergyFraction = 0.9, -- fração mínima da energia máxima do parceiro
	PowerBonus = 1.35, -- dano TOTAL da dupla = 1.35x a soma dos PowerMultiplier (dividido por 2 golpes). A cura NÃO é dividida (decisão do usuário na Fase 4)
	InterruptManualOnly = true, -- Auto dispara a combinada, mas não interrompe o chefe
	AutoPrefersDuo = true, -- dupla pronta tem prioridade sobre Ultimates solo no Auto
	MaxVfxPerSecond = 24, -- orçamento de VFX no palco (cliente corta efeitos secundários acima disso)
	DisableSecondaryVfxAtSpeed = 3, -- a partir deste Speed o palco descarta speedlines e VFX secundários
}

GameConstants.Speed = {
	Allowed = { 1, 2, 3 } :: { number },
	FreeMaxSpeed = 2, -- 1x e 2x grátis
	GamepassMaxSpeed = 3, -- gamepass "SpeedBoost" libera 3x
}

-- =====================================================================
-- Progressão [BALANCEAMENTO]
-- =====================================================================

GameConstants.Progression = {
	MaxAccountLevel = 100,
	AccountXpBase = 100, -- XP para subir do nível L = floor(Base * L ^ Exponent)
	AccountXpExponent = 1.5,
	MaxHeroLevel = 80,
	MaxHeroLevelAwakened = 100,
	HeroLevelGoldBase = 40, -- custo em ouro do nível L = floor(Base * L ^ Exponent)
	HeroLevelGoldExponent = 1.35,
	MaxLevelsPerRequest = 10,
	MaxMergeMaterials = 10,
	MaxPetLevel = 50,
	PetLevelGoldBase = 60,
	PetLevelGoldExponent = 1.4,
	StoryChapters = 10,
	StagesPerChapter = 10,
}

-- =====================================================================
-- Gear de Raid e Crests [ETAPA 2 / BALANCEAMENTO]
-- =====================================================================

GameConstants.GearSystem = {
	Slots = { "Weapon", "Armor", "Accessory", "Relic" },
	MaxReforge = 10,
	-- Custo do Reforge do nível L (L = nível atual -> L+1), L = 0..MaxReforge-1:
	--   Gold = floor(GoldBase * (L + 1) ^ GoldExponent); MarketShards = floor(ShardBase * (L + 1) ^ ShardExponent)
	ReforgeGoldBase = 2000,
	ReforgeGoldExponent = 1.6,
	ReforgeShardBase = 4,
	ReforgeShardExponent = 1.3,
	-- Cada nível de Reforge multiplica BaseModifiers por (1 + ReforgePerLevel * nível).
	ReforgePerLevel = 0.12,
	SellGoldByRarity = { Epic = 800, Legendary = 2500, Mythic = 8000 },
}

GameConstants.CrestSystem = {
	-- Slots por raridade: Rare 2, Epic 3, Mythic 4.
	SlotsByRarity = { Rare = 2, Epic = 3, Mythic = 4 },
	-- Custo do reroll = BaseRerollCost * (1 + travas * LockCostMultiplier) * (1 + RerollCount * CountGrowth)
	RerollCountGrowth = 0.05,
	MaxRerollCountForCost = 40,
	-- Gamepass InstantCrestRoll: pula o cooldown de reroll (cliente também pula a animação).
	RerollCooldownSeconds = 3,
	SellGoldByRarity = { Rare = 400, Epic = 1500, Mythic = 6000 },
}

-- =====================================================================
-- Modos de endgame [ETAPA 2 / BALANCEAMENTO]
-- =====================================================================

GameConstants.Raid = {
	RaidIds = { "ember_sanctum", "tide_abyss", "eclipse_throne" },
	DifficultyOrder = { "Normal", "Hard", "Nightmare", "Abyss" },
	EntriesPerDay = 5, -- compartilhado entre todas as raids; salvo em Profile.Modes (anti-reset VIP)
	MaxMembers = 4,
	MinMembers = 1,
	-- Nível de conta mínimo por dificuldade (além de vencer a anterior na mesma raid).
	MinAccountLevel = { Normal = 20, Hard = 30, Nightmare = 45, Abyss = 60 },
	-- HP do chefe = BossHpBase[dif] * (1 + HpPerExtraMember * (membros - 1)).
	BossHpBase = { Normal = 60000, Hard = 180000, Nightmare = 520000, Abyss = 1500000 },
	HpPerExtraMember = 0.85,
	BossAttackMultiplier = { Normal = 1.0, Hard = 1.4, Nightmare = 1.9, Abyss = 2.6 },
	Phase2HpFraction = 0.5,
	Phase2AttackBonus = 0.35,
	Phase2SpeedBonus = 0.2,
	TimeLimitSeconds = 240, -- derrota se o chefe sobreviver
	-- Anti-leech: recompensa só com >= MinDamageSharePercent do dano proporcional (100/membros * fator) OU tempo ativo.
	MinDamageSharePercent = 5,
	MvpGoldBonus = 0.25,
	ReadyCountdownSeconds = 3,
	RoomIdleTimeoutSeconds = 300,
	ProgressReplicationSeconds = 0.5,
	MaxRoomsListed = 12,
}

GameConstants.Infinite = {
	CheckpointEvery = 10,
	BadgeWave = 50,
	-- Escalonamento por onda W: HP/ATK dos inimigos * (1 + ScalePerWave * W) ^ ScaleExponent.
	ScalePerWave = 0.06,
	ScaleExponent = 1.15,
	BossEvery = 10,
	-- Recompensa por onda concluída (ouro) e a cada checkpoint (shards + chance de Crest).
	GoldPerWaveBase = 250,
	GoldPerWaveGrowth = 1.04,
	ShardsPerCheckpoint = 8,
	CrestChancePerCheckpoint = 0.1,
}

GameConstants.WorldBoss = {
	CycleSeconds = 3600, -- ciclo baseado em os.time()
	ActiveSeconds = 1200, -- ativo nos primeiros 20 min de cada hora
	BossMaxHp = 50000000,
	-- Teto anti-exploit: dano máximo creditado por jogador por tick de sincronização.
	MaxDamagePerSync = 250000,
	SyncSeconds = 5,
	-- Tiers de recompensa por dano acumulado do jogador no ciclo.
	Tiers = {
		{ Name = "Bronze", MinDamage = 20000, Gold = 8000, MarketShards = 10 },
		{ Name = "Silver", MinDamage = 150000, Gold = 25000, MarketShards = 30 },
		{ Name = "Gold", MinDamage = 600000, Gold = 70000, MarketShards = 80 },
		{ Name = "Mythic", MinDamage = 2000000, Gold = 180000, MarketShards = 200 },
	},
	MemoryStoreMap = "WorldBoss_v1",
}

GameConstants.PvP = {
	TeamSize = 4,
	DailyRewardedWins = 10,
	OpponentCooldownSeconds = 1800, -- mesmo oponente só rende recompensa a cada 30 min
	WinGold = 1500,
	WinMarketShards = 2,
	LossGold = 300,
	TimeLimitSeconds = 120,
	MaxOpponentsListed = 8,
}

-- =====================================================================
-- Gacha [BALANCEAMENTO + COMPLIANCE]
-- =====================================================================

GameConstants.Gacha = {
	MultiCount = 10,
	MaxSummonsPerRequest = 10,
	-- Probabilidades exibidas na UI exatamente como estão aqui (somam 1).
	StandardRates = {
		Common = 0.5,
		Rare = 0.3,
		Epic = 0.14,
		Legendary = 0.05,
		Mythic = 0.009,
		Secret = 0.0009,
		Divine = 0.0001,
	} :: { [Rarity]: number },
	PetRates = {
		Common = 0.55,
		Rare = 0.28,
		Epic = 0.12,
		Legendary = 0.04,
		Mythic = 0.009,
		Secret = 0.0009,
		Divine = 0.0001,
	} :: { [Rarity]: number },
	-- Soft pity: a partir do summon 40 sem Lendário+, +5 p.p. por summon (garantido no 60).
	SoftPityStart = 40,
	SoftPityRateStep = 0.05,
	-- Hard pity: Mítico garantido a cada 200 summons sem Mítico+.
	HardPity = 200,
	HardPityRarity = "Mythic" :: Rarity,
	ShinyChance = 0.01,
	CostSingle = 50,
	CostMulti = 450,
	-- Moedas aceitas; PremiumGems some da lista quando ArePaidRandomItemsRestricted = true.
	AllowedCurrencies = { "BoundGems", "PremiumGems" } :: { Types.SummonCurrency },
	-- Casas decimais do PERCENTUAL exibido: 0.0001 -> "0.01%". A UI mostra também a taxa
	-- efetiva atual quando o soft pity estiver ativo.
	OddsPercentDecimals = 2,
}

-- =====================================================================
-- Economia
-- =====================================================================

export type CurrencyRule = {
	Transferable: boolean, -- pode ir para outro jogador (Trade)
	AuctionAllowed: boolean, -- aceita na Auction House
	-- true = NÃO pode pagar Summon se Policy.ArePaidRandomItemsRestricted (ou Policy não resolvida).
	BlockedInGachaWhenRestricted: boolean,
	MaxBalance: number,
}

GameConstants.Currency = {
	Order = { "Gold", "BoundGems", "PremiumGems", "MarketShards" } :: { CurrencyId },
	Rules = {
		Gold = { Transferable = false, AuctionAllowed = false, BlockedInGachaWhenRestricted = false, MaxBalance = 1e12 },
		BoundGems = {
			Transferable = false,
			AuctionAllowed = false,
			BlockedInGachaWhenRestricted = false,
			MaxBalance = 1e9,
		},
		PremiumGems = {
			Transferable = false,
			AuctionAllowed = false,
			BlockedInGachaWhenRestricted = true,
			MaxBalance = 1e9,
		},
		MarketShards = {
			Transferable = true,
			AuctionAllowed = true,
			BlockedInGachaWhenRestricted = false,
			MaxBalance = 1e9,
		},
	} :: { [CurrencyId]: CurrencyRule },
	StartingGold = 500,
	StartingBoundGems = 300,
	-- Onboarding: com os heróis iniciais, as 300 gemas ficam intactas até a 1ª vitória, que rende
	-- +20 (first clear do 1_1) +150 (badge "Primeira Vitória") = 470, o bastante para o Summon 10x (450).
	FirstVictoryBoundGems = 150,
}

-- Heróis iniciais (Gate 2, decisão 1A): concedidos uma única vez, Soulbound e já equipados nesta
-- ordem de slot. Um Tank, um DPS e um Support Comuns.
GameConstants.Onboarding = {
	StarterHeroIds = { "brine_guardian", "cinder_apprentice", "gear_sprout" },
}

GameConstants.Economy = {
	FriendBonusPerFriend = 0.05,
	FriendBonusMax = 0.2,
	OfflineCapSeconds = 12 * 3600,
	VipOfflineBonusSeconds = 6 * 3600,
	MaxOfflineCapSeconds = 18 * 3600,
	OfflineMinSeconds = 60,
	-- [APROVADO GATE 1] Tudo que nasce de Robux entra como PremiumGems (bloqueada no Gacha se restrito):
	-- o bônus de +25% de gemas do VIP (calculado sobre BoundGems ganhas) e as 500 gemas diárias do VIP.
	VipGemBonusPercent = 0.25,
	VipGemBonusCurrency = "PremiumGems" :: CurrencyId,
	VipDailyGems = 500,
	VipDailyGemsCurrency = "PremiumGems" :: CurrencyId,
	DoubleDropsMultiplier = 2,
	-- Diminishing returns em estágios muito abaixo do nível da conta (anti auto-farm).
	DiminishingReturns = {
		LevelGap = 10, -- só vale se EnemyLevel < AccountLevel - LevelGap
		WindowSeconds = 3600,
		FreeClearsPerWindow = 20,
		DecayPerClear = 0.05,
		MinMultiplier = 0.2,
		AppliesToGold = true,
		AppliesToMarketShards = true,
	},
}

GameConstants.Inventory = {
	BaseHeroCapacity = 150,
	BiggerBagBonus = 150,
	BasePetCapacity = 50,
	MorePetStorageBonus = 50,
	BaseGearCapacity = 200,
	BaseCrestCapacity = 100,
	MaxSellPerRequest = 50,
}

-- =====================================================================
-- Anti-Abuso / Trust Score
-- =====================================================================

GameConstants.Trust = {
	-- Caminho padrão (todas as condições).
	MinAccountLevel = 25,
	MinChapterCleared = 5,
	MinActivePlaySeconds = 3 * 3600,
	MinAccountAgeDays = 14,
	-- Caminho alternativo por progresso (contas novas legítimas).
	AltMinAccountLevel = 40,
	AltMinChapterCleared = 8,
	AltMinActivePlaySeconds = 10 * 3600,
	-- Fase 4: batalhas iniciadas automaticamente (Auto-Continue e auto-start do login) só creditam tempo ativo
	-- se houve uma AÇÃO MANUAL real nos últimos AutoActionWindowSeconds, com teto de crédito por hora.
	AutoActionWindowSeconds = 600,
	AutoCreditCapPerHourSeconds = 1800,
	-- Limiares de detecção ficam em src/server/ServerConstants.luau (não replicam ao cliente).
}

-- =====================================================================
-- [ETAPA 2] Mercado, Trade, Guildas
-- =====================================================================

GameConstants.Auction = {
	SaleTax = 0.1, -- queimado
	ListingFee = 0.02, -- não reembolsável
	PriceFloorMultiplier = 0.5,
	PriceCeilingMultiplier = 2.5,
	MedianWindowSales = 50,
	MinSlots = 3,
	MaxSlots = 10,
	LevelsPerExtraSlot = 10,
	ListingDurationSeconds = 24 * 3600,
	ResaleCooldownSeconds = 24 * 3600,
	-- Tabela base por raridade (MarketShards) quando não há histórico de vendas do item. [BASE]
	BasePriceByRarity = {
		Common = 5,
		Rare = 25,
		Epic = 120,
		Legendary = 600,
		Mythic = 3000,
		Secret = 12000,
		Divine = 40000,
	},
	MinHistory = 8, -- vendas distintas mínimas para a mediana valer (anti wash-trading)
	TrimFraction = 0.1, -- fração descartada em cada ponta antes da mediana
	PendingTimeoutSeconds = 120,
	MaxBackoffSeconds = 3600,
	ReserveTimeoutSeconds = 60,
	MinPrice = 1,
	MaxPrice = 100000000,
	PageSize = 20,
	MaxPages = 25,
	SearchesPerMinute = 30,
}

GameConstants.Trade = {
	DailyShardsCap = 50000, -- MarketShards máximos enviados por jogador por dia via troca direta
	RequestExpirySeconds = 60,
	CountdownSeconds = 5,
	MaxItemsPerSide = 8,
	DisparityWarningRatio = 5,
	RequestTimeoutSeconds = 60,
	MaxAuditEntries = 20,
}

GameConstants.Mailbox = {
	MaxItems = 100, -- ao lotar, entregas novas falham com erro tratado (nunca apagam itens)
	DefaultExpirySeconds = 30 * 86400, -- itens expirados são podados no login
}

GameConstants.Guild = {
	MaxMembers = 30,
	MaxOfficers = 5,
	CreateCostGold = 50000, -- sink
	NameMinLength = 3,
	NameMaxLength = 16,
	TagMinLength = 2,
	TagMaxLength = 4,
	RejoinCooldownSeconds = 24 * 3600, -- anti hop de guilda (guardado no perfil)
	-- Pontos de contribuição: 1 ponto por ContributionGoldPerPoint de ouro doado.
	ContributionGoldPerPoint = 100,
	MaxContributionGoldPerRequest = 1000000,
	WeekSeconds = 7 * 86400,
	MaxSearchResults = 12,
	MaxPendingInvites = 5,
	InviteExpirySeconds = 600,
	-- Guild Boss diário: dano agregado dos membros; limite de entradas por jogador/dia no PERFIL.
	BossEntriesPerDay = 1,
	BossMaxHp = 4000000,
	BossTimeLimitSeconds = 120,
	BossPointsPerDamage = 20000, -- 1 ponto a cada N de dano causado
	BossMaxPointsPerEntry = 150,
	StoreName = "Guilds_v1",
}

-- =====================================================================
-- Retenção: Códigos, Badges, Quests, Index
-- =====================================================================

GameConstants.Codes = {
	MilestoneLevels = { 15, 30, 45, 55 } :: { number },
	MaxCodeLength = 24,
	AttemptsPerMinute = 5,
}

GameConstants.Badges = {
	QueueIntervalSeconds = 1,
	RetryBaseSeconds = 2,
	MaxRetries = 6,
}

GameConstants.Quests = {
	DailyCount = 5,
	WeeklyCount = 5,
	LoginCycleDays = 7,
	DaySeconds = 86400,
	WeekSeconds = 7 * 86400,
	-- Semana UTC começa na segunda: (os.time() + WeekOffsetSeconds) // WeekSeconds.
	WeekOffsetSeconds = 3 * 86400,
}

GameConstants.Index = {
	MaxGlobalBonusPercent = 0.1,
}

-- =====================================================================
-- VIP Server / Servidores Privados
-- =====================================================================

GameConstants.PrivateServer = {
	TrainingDummyMaxHp = 1e9,
	TrainingDummyResetSeconds = 30,
}

-- =====================================================================
-- Rede
-- =====================================================================

GameConstants.Network = {
	RemoteFolderName = "PSLRemotes",
	MaxStringLength = 64,
	MaxIdLength = 48,
	MaxArrayLength = 50,
	MaxTxIdLength = 40,
	ProfileWaitTimeoutSeconds = 20, -- GetInitialState aguarda o perfil no servidor até este limite
	MinTxIdLength = 8,
	-- Dedupe: chave = Remote.Name .. ":" .. TxId, com hash do payload validado. Mesmo TxId com
	-- payload diferente => erro "Duplicate". Cache só da sessão: handlers de economia continuam
	-- obrigatoriamente idempotentes por estado + mutex (o cache não garante correção sozinho).
	-- Token Bucket padrão (sobrescrito por Remote em NetworkSchema).
	DefaultBucketCapacity = 10,
	DefaultBucketRefillPerSecond = 5,
	RecentTxIdsPerPlayer = 64,
}

-- =====================================================================
-- Template do ProfileData
-- =====================================================================

-- Retorna um template novo (nunca compartilhar a mesma tabela entre perfis).
function GameConstants.NewProfileTemplate(): Types.ProfileData
	return {
		SchemaVersion = GameConstants.Game.SchemaVersion,
		UserId = 0,
		Currencies = {
			Gold = GameConstants.Currency.StartingGold,
			BoundGems = GameConstants.Currency.StartingBoundGems,
			PremiumGems = 0,
			MarketShards = 0,
		},
		Account = {
			Level = 1,
			Xp = 0,
			ActivePlaySeconds = 0,
			HighestChapterCleared = 0,
			HighestStageCleared = 0,
			CreatedAt = 0,
			LastLoginAt = 0,
			LastLogoutAt = 0,
			LoginSessions = 0,
			LastStageId = "",
		},
		Inventory = {
			Heroes = {},
			Pets = {},
			Gear = {},
			Crests = {},
			NextUid = 1,
		},
		Team = {
			HeroUids = { "", "", "", "" },
			PetUid = "",
		},
		Gacha = {
			Pity = {},
			TotalSummons = 0,
			AutoSellRarities = {},
		},
		Badges = {
			Awarded = {},
			Pending = {},
		},
		Titles = {
			Owned = {},
			Equipped = "",
		},
		Quests = {
			DailyPeriodId = 0,
			WeeklyPeriodId = 0,
			Daily = {},
			Weekly = {},
			Login = {
				LastClaimDay = 0,
				CycleDay = 1,
				ConsecutiveDays = 0,
				BestStreak = 0,
			},
		},
		Index = {
			Heroes = {},
			Awakenings = {},
			Pets = {},
			ShinyPets = {},
			ClaimedMilestones = {},
		},
		Offline = {
			LastCollectedAt = 0,
			GoldPerSecond = 0,
			XpPerSecond = 0,
		},
		Monetization = {
			ProcessedPurchaseIds = {},
			OwnedGamepasses = {},
			VipLastDailyClaimDay = 0,
			ShopPurchases = {},
			TotalRobuxSpent = 0,
		},
		Settings = {
			BattleSpeed = 1,
			AutoBattle = true,
			AutoContinue = "Repeat",
			SkipSummonAnimation = false,
			MusicVolume = 0.6,
			SfxVolume = 0.8,
		},
		Stats = {
			BattlesWon = 0,
			StoryStagesCleared = 0,
			UltimatesUsed = 0,
			InterruptsLanded = 0,
			PetsHatched = 0,
			ShinyPetsHatched = 0,
			HeroesAwakened = 0,
			GoldSpent = 0,
			RaidsCleared = 0,
			AbyssRaidsCleared = 0,
			InfiniteBestWave = 0,
			WorldBossParticipations = 0,
			PvPWins = 0,
		},
		Cooldowns = {},
		AntiFarm = {
			Stages = {},
		},
		Codes = {
			Redeemed = {},
		},
		Trust = {
			TrustScore = 0,
			RiskScore = 0,
			Flags = {},
			LastEvaluatedAt = 0,
			ThrottledUntil = 0,
		},
		Mailbox = {
			Items = {},
			NextMailId = 1,
		},
		Guild = {
			GuildId = "",
			JoinedAt = 0,
			WeeklyContribution = 0,
			ContributionWeekId = 0,
			Points = 0,
			BossDayKey = 0,
			BossEntriesUsed = 0,
			LeftAt = 0,
			MissionClaims = {},
		},
		Modes = {
			RaidDayKey = 0,
			RaidEntriesUsed = 0,
			RaidBestDifficulty = {},
			RaidCooldownUntil = {},
			InfiniteCheckpointWave = 0,
			InfiniteBestWave = 0,
			WorldBossCycleId = 0,
			WorldBossDamage = 0,
			WorldBossClaimedCycle = 0,
			PvPDayKey = 0,
			PvPRewardedToday = 0,
			PvPLastOpponent = {},
		},
		Market = {
			ActiveListingIds = {},
			TotalSales = 0,
			TotalPurchases = 0,
			LastTradeAt = 0,
		},
	}
end

-- Congela recursivamente todas as tabelas de constantes (o template continua mutável).
local function deepFreeze(value: any)
	if type(value) == "table" and not table.isfrozen(value) then
		for _, child in value do
			deepFreeze(child)
		end
		table.freeze(value)
	end
end

for _, section in GameConstants do
	deepFreeze(section)
end

return table.freeze(GameConstants)
