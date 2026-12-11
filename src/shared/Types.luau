--!strict
--[[
	Types.luau — Contrato de tipos compartilhado (Fase 1, travado pelo Orquestrador).

	Regras do contrato:
	- Somente tipos. Este módulo não tem lógica e retorna uma tabela vazia.
	- Tudo o que vai para o ProfileData precisa ser serializável pelo ProfileStore:
	  sem Instances, sem userdata (Color3/Vector3), sem funções, sem tabelas mistas,
	  sem arrays com buracos. Dicionários sempre com chave string.
	- Mudanças neste arquivo só passam pelo Orquestrador (seção 0.2 do CLAUDE.md).
	- Campos marcados [ETAPA 2] já existem no perfil para que Raids, World Boss,
	  Infinite, PvP, Guildas, Trade e Auction House encaixem sem migração estrutural.
]]

-- =====================================================================
-- Enumerações (uniões de literais)
-- =====================================================================

export type Element = "Fire" | "Water" | "Nature" | "Light" | "Dark"

export type Rarity = "Common" | "Rare" | "Epic" | "Legendary" | "Mythic" | "Secret" | "Divine"

export type Role = "Tank" | "DPS" | "Support"

-- Moedas.
-- Gold: progresso, intransferível. BoundGems: grátis (códigos/AFK/login/badges), intransferível.
-- PremiumGems: compradas com Robux, intransferíveis, bloqueadas no Gacha se
--   ArePaidRandomItemsRestricted = true. MarketShards: única moeda negociável [ETAPA 2].
export type CurrencyId = "Gold" | "BoundGems" | "PremiumGems" | "MarketShards"

-- Moedas que podem pagar um Summon.
export type SummonCurrency = "BoundGems" | "PremiumGems"

export type StatId = "Attack" | "Defense" | "MaxHp" | "Speed" | "CritChance" | "CritDamage"

export type StatusEffectId =
	"Burn"
	| "Poison"
	| "Freeze"
	| "Stun"
	| "Silence"
	| "Shield"
	| "Regen"
	| "AttackUp"
	| "AttackDown"
	| "DefenseUp"
	| "DefenseDown"
	| "SpeedUp"

export type TargetRule =
	"FrontEnemy"
	| "LowestHpEnemy"
	| "RandomEnemy"
	| "AllEnemies"
	| "Self"
	| "LowestHpAlly"
	| "AllAllies"

export type SkillKind = "Basic" | "Ultimate" | "Passive"

export type ModeKind = "Story" | "Raid" | "WorldBoss" | "Infinite" | "BossRush" | "ElementalRush" | "PvP" | "GuildBoss"

export type RaidDifficulty = "Normal" | "Hard" | "Nightmare" | "Abyss"

export type GearSlot = "Weapon" | "Armor" | "Accessory" | "Relic"

-- [ETAPA 2] Passivas de Gear executadas pelo CombatEngine (valores em GearDef.Effect.Value).
export type GearEffectKind = "Revive" | "BurnAoe" | "StartShield" | "Lifesteal" | "CritSurge" | "SpeedAura"

export type BannerKind = "Standard" | "Limited" | "Pet"

export type BadgePillar = "Onboarding" | "Progression" | "Mastery" | "Collection" | "Social"

export type QuestPeriod = "Daily" | "Weekly"

export type BattleSpeed = number -- 1..GameConstants.Speed.GamepassMaxSpeed (validado no servidor)

-- Origem de uma unidade/item. Usado para Soulbound, auditoria e IsPaidItemTradingAllowed.
export type AcquisitionSource =
	"Gacha"
	| "PaidGacha"
	| "Story"
	| "Quest"
	| "Login"
	| "Badge"
	| "Index"
	| "Code"
	| "StarterPack"
	| "Shop"
	| "Raid"
	| "WorldBoss"
	| "Infinite"
	| "PvP"
	| "Trade"
	| "Auction"
	| "Mail"
	| "Admin"

-- Objetivos rastreáveis por Quests e Badges (contadores em ProfileData.Stats).
export type QuestObjective =
	"WinBattles"
	| "ClearStoryStages"
	| "SummonTimes"
	| "LevelUpHeroes"
	| "UseUltimates"
	| "InterruptBoss"
	| "SpendGold"
	| "HatchPets"
	| "CollectOffline"
	| "PlayWithFriends"
	| "ClearRaids"
	| "ReachInfiniteWave"

-- =====================================================================
-- Blocos de atributos e habilidades
-- =====================================================================

export type StatBlock = {
	Attack: number,
	Defense: number,
	MaxHp: number,
	Speed: number, -- Ações por segundo de simulação * 100 (ex.: 100 = 1 ação/s na velocidade 1x)
	CritChance: number, -- 0..1
	CritDamage: number, -- multiplicador extra, ex.: 0.5 = +50%
}

-- Modificador aditivo percentual (0.10 = +10%) aplicado sobre um atributo.
export type StatModifier = {
	Stat: StatId,
	Percent: number,
}

export type StatusApplication = {
	Effect: StatusEffectId,
	Chance: number, -- 0..1
	DurationTicks: number, -- em ticks de simulação
	Magnitude: number, -- percentual ou fração do ATK, conforme o efeito
}

export type SkillDef = {
	Id: string,
	Name: string,
	Description: string,
	Kind: SkillKind,
	Target: TargetRule,
	PowerMultiplier: number, -- multiplicador sobre o ATK (0 para habilidades sem dano)
	HealMultiplier: number, -- multiplicador sobre o ATK para cura (0 se não cura)
	EnergyCost: number, -- 0 para Basic/Passive; Ultimates usam GameConstants.Combat.MaxEnergy
	CooldownTicks: number,
	Effects: { StatusApplication },
	CanInterrupt: boolean, -- true se a Ultimate quebra o telegraph/escudo de um chefe
}

-- =====================================================================
-- Definições de catálogo (preenchidas pelos Agentes 2 e 3)
-- =====================================================================

export type HeroDef = {
	Id: string,
	Name: string,
	Title: string,
	Description: string,
	Element: Element,
	Rarity: Rarity,
	Role: Role,
	Faction: string,
	BaseStats: StatBlock,
	GrowthPerLevel: StatBlock,
	Basic: SkillDef,
	Ultimate: SkillDef,
	Passive: SkillDef?,
	AwakeningId: string?, -- nil se o herói não tem Awakening
	IsSummonable: boolean,
	SpriteKey: string, -- chave no AssetRegistry
}

export type CurrencyCost = {
	Currency: CurrencyId,
	Amount: number,
}

export type AwakeningDef = {
	Id: string,
	HeroId: string,
	Name: string,
	Description: string,
	RequiredLevel: number,
	RequiredDuplicates: number, -- cópias da mesma unidade consumidas
	Costs: { CurrencyCost },
	StatMultiplier: number, -- multiplicador aplicado ao StatBlock final
	Ultimate: SkillDef?, -- Ultimate substituída na forma despertada
	SpriteKey: string,
}

export type TeamUpDef = {
	Id: string,
	Name: string,
	Description: string,
	RequiredHeroIds: { string }, -- todos precisam estar no time (vazio = usa elemento/papel)
	RequiredElement: Element?, -- quantidade mínima de heróis deste elemento
	RequiredElementCount: number,
	Modifiers: { StatModifier },
}

-- =====================================================================
-- Fase 3.5: Ultimates Combinadas (Duo) e estilos de animação
-- =====================================================================

-- Estilo de ataque básico no palco (apenas apresentação; o servidor não depende dele).
export type AttackStyle = "Melee" | "Ranged" | "Heavy" | "Support"

-- Coreografia da Ultimate no palco (apresentação apenas).
export type UltimateStyle = "MultiSlash" | "ElementRain" | "Pillars" | "Dome" | "Strike" | "XBurst"

-- Ultimate Combinada: catálogo orientado a dados, 100% resolvida no servidor.
export type DuoUltimateDef = {
	Id: string,
	Name: string,
	Description: string,
	HeroIds: { string }, -- exatamente 2 HeroIds distintos (forma despertada conta como o herói base)
	PowerMultiplier: number, -- por golpe = soma das duas Ultimates x PowerBonus / 2 (total de 2 golpes = 1.35x a soma)
	HealMultiplier: number, -- multiplicador de cura sobre o ATK de cada parceiro (0 se não cura)
	Target: TargetRule,
	Effects: { StatusApplication }, -- status extra aplicado além dos efeitos das Ultimates
	CanInterrupt: boolean, -- vale só para a combinada MANUAL
	Style: UltimateStyle,
	VfxKeys: { string }, -- chaves em AssetRegistry.Vfx (duas cores/efeitos)
}

export type PetDef = {
	Id: string,
	Name: string,
	Description: string,
	Element: Element,
	Rarity: Rarity,
	TeamModifiers: { StatModifier }, -- passiva aplicada ao time inteiro
	Skill: SkillDef, -- habilidade periódica do pet
	ShinyMultiplier: number, -- ex.: 1.5 = passivas 50% mais fortes
	SpriteKey: string,
}

export type GearStatRoll = {
	Stat: StatId,
	Percent: number,
}

-- Value: Revive=fração de HP ao reviver (1x/batalha); BurnAoe=fração do ATK por tick de burn;
-- StartShield=fração do HP máx; Lifesteal=fração do dano; CritSurge=bônus de CritRate;
-- SpeedAura=bônus fracionário de Speed. Scale: ganho por nível de Reforge (fração do Value).
export type GearEffect = {
	Kind: GearEffectKind,
	Value: number,
	ScalePerReforge: number,
}

export type GearDef = {
	Id: string,
	Name: string,
	Description: string,
	Slot: GearSlot,
	Rarity: Rarity,
	BaseModifiers: { StatModifier },
	Passive: SkillDef?,
	Effect: GearEffect?, -- [ETAPA 2] passiva de combate real
	MaxReforge: number,
	SpriteKey: string,
}

export type CrestPassiveDef = {
	Id: string,
	Name: string,
	Stat: StatId,
	MinPercent: number,
	MaxPercent: number,
	Weight: number,
}

export type CrestDef = {
	Id: string,
	Name: string,
	Rarity: Rarity,
	Slots: number, -- quantidade de passivas roladas
	PoolIds: { string }, -- ids em CrestPassiveDef
	BaseRerollCost: CurrencyCost,
	LockCostMultiplier: number, -- custo multiplicado por (1 + travas * multiplicador)
	SpriteKey: string,
}

export type EnemyDef = {
	Id: string,
	Name: string,
	Element: Element,
	Role: Role,
	IsBoss: boolean,
	BaseStats: StatBlock,
	Basic: SkillDef,
	Ultimate: SkillDef?,
	TelegraphSkill: SkillDef?, -- ataque carregado que abre janela de Interrupt
	SpriteKey: string,
}

export type WaveDef = {
	EnemyIds: { string }, -- no máximo GameConstants.Combat.MaxEnemiesPerWave
	LevelOffset: number, -- nível do inimigo = nível base do estágio + offset
}

export type RewardBundle = {
	-- PremiumGems nunca aparece aqui de propósito: só entram via ProcessReceipt.
	Gold: number?,
	BoundGems: number?,
	MarketShards: number?, -- [ETAPA 2]
	AccountXp: number?,
	HeroIds: { string }?,
	PetIds: { string }?,
	GearIds: { string }?,
	TitleId: string?,
	Soulbound: boolean?, -- unidades/itens desta recompensa nascem Soulbound
}

export type StageDef = {
	Id: string, -- ex.: "story_1_3"
	Mode: ModeKind,
	Chapter: number,
	Stage: number,
	Name: string,
	RecommendedPower: number,
	EnemyLevel: number,
	Waves: { WaveDef },
	FirstClearReward: RewardBundle,
	RepeatReward: RewardBundle,
	ArenaThemeId: string,
}

export type ModeDef = {
	Id: string,
	Kind: ModeKind,
	Name: string,
	Description: string,
	UnlockAccountLevel: number,
	UnlockChapter: number, -- capítulo da campanha concluído exigido
	CooldownSeconds: number, -- 0 = sem cooldown; sempre medido no relógio global
	MaxPlayers: number,
	Difficulty: RaidDifficulty?,
	StageIds: { string },
	IsAvailableInMvp: boolean,
}

export type BannerDef = {
	Id: string,
	Name: string,
	Kind: BannerKind,
	AllowedCurrencies: { SummonCurrency },
	CostSingle: number,
	CostMulti: number, -- custo do 10x
	Rates: { [Rarity]: number }, -- probabilidades por raridade, somam 1
	Pool: { [Rarity]: { string } }, -- ids de HeroDef ou PetDef por raridade
	SoftPityStart: number,
	SoftPityRateStep: number, -- acréscimo por summon após o início do soft pity
	HardPity: number, -- garante HardPityRarity ou superior
	HardPityRarity: Rarity,
	ShinyChance: number, -- só para Kind = "Pet"
	StartsAt: number, -- unix; 0 = sempre
	EndsAt: number, -- unix; 0 = sem fim
}

export type BadgeDef = {
	Key: string,
	BadgeId: number, -- 0 = ainda não criado no Creator Hub (aviso + recompensa interna)
	Name: string,
	Description: string,
	Pillar: BadgePillar,
	Reward: RewardBundle,
	TitleId: string?,
}

export type TitleDef = {
	Id: string,
	Name: string,
	ColorHex: string,
	Description: string,
}

export type QuestDef = {
	Id: string,
	Period: QuestPeriod,
	Name: string,
	Description: string,
	Objective: QuestObjective,
	Target: number,
	Reward: RewardBundle,
}

export type LoginRewardDef = {
	Day: number, -- 1..7
	Reward: RewardBundle,
}

export type IndexMilestoneDef = {
	Id: string,
	Name: string,
	RequiredEntries: number,
	Modifiers: { StatModifier }, -- bônus permanente de conta
	GoldBonusPercent: number,
	Reward: RewardBundle,
}

export type CodeDef = {
	Code: string, -- sempre maiúsculo
	RequiredLevel: number,
	RequiredChapter: number,
	ExpiresAt: number, -- unix; 0 = sem validade
	Reward: RewardBundle, -- sempre BoundGems / itens Soulbound
}

export type GamepassKey =
	"SkipSummonAnimation"
	| "InstantCrestRoll"
	| "SpeedBoost"
	| "BiggerBag"
	| "MorePetStorage"
	| "Vip"
	| "DoubleDrops"

export type GamepassDef = {
	Key: GamepassKey,
	GamepassId: number, -- 0 = ainda não criado
	Name: string,
	Description: string,
	PriceRobux: number,
}

export type DevProductKind = "PremiumGems" | "StarterPack" | "Cosmetic"

export type DevProductDef = {
	Key: string,
	ProductId: number, -- 0 = ainda não criado
	Kind: DevProductKind,
	Name: string,
	Description: string,
	PriceRobux: number,
	PremiumGems: number, -- quantidade concedida (0 se não for pacote de gemas)
	DirectReward: RewardBundle?, -- itens diretos, nunca aleatórios
	MaxPurchases: number, -- por conta; 0 = ilimitado (contado em Monetization.ShopPurchases[Key])
	-- Recibo além de MaxPurchases: o jogador pagou Robux, então recebe estas PremiumGems (valor
	-- equivalente ao preço) no lugar da oferta. Obrigatório (> 0) quando MaxPurchases > 0.
	OverLimitPremiumGems: number,
}

-- O que um recibo deve entregar, dado quantas vezes o produto já foi comprado na conta.
export type DevProductGrant = {
	PremiumGems: number,
	DirectReward: RewardBundle?,
	IsOverLimit: boolean,
}

export type ShopItemDef = {
	Id: string,
	Name: string,
	Description: string,
	Cost: CurrencyCost, -- PremiumGems ou BoundGems; nunca um item aleatório
	Reward: RewardBundle,
	MaxPurchases: number, -- 0 = ilimitado
}

-- =====================================================================
-- Instâncias pertencentes ao jogador (persistidas no ProfileData)
-- =====================================================================

export type HeroInstance = {
	Uid: string,
	HeroId: string,
	Level: number,
	Xp: number,
	Awakened: boolean,
	Duplicates: number, -- cópias extras acumuladas para Awakening
	GearUids: { [GearSlot]: string }, -- slot -> Gear Uid [ETAPA 2]
	CrestUid: string?, -- [ETAPA 2]
	Locked: boolean, -- trava contra venda acidental
	IsSoulbound: boolean,
	IsPaidOrigin: boolean, -- veio de PremiumGems: trade só se IsPaidItemTradingAllowed
	Source: AcquisitionSource,
	AcquiredAt: number,
	ResaleLockUntil: number, -- unix; cooldown de revenda (Auction) [ETAPA 2]
}

export type PetInstance = {
	Uid: string,
	PetId: string,
	Level: number,
	IsShiny: boolean,
	Locked: boolean,
	IsSoulbound: boolean,
	IsPaidOrigin: boolean,
	Source: AcquisitionSource,
	AcquiredAt: number,
	ResaleLockUntil: number,
}

export type GearInstance = {
	Uid: string,
	GearId: string,
	ReforgeLevel: number,
	Rolls: { GearStatRoll },
	EquippedTo: string?, -- Hero Uid
	Locked: boolean,
	IsSoulbound: boolean,
	IsPaidOrigin: boolean,
	Source: AcquisitionSource,
	AcquiredAt: number,
	ResaleLockUntil: number,
}

export type CrestRoll = {
	PassiveId: string,
	Percent: number,
}

export type CrestInstance = {
	Uid: string,
	CrestId: string,
	Rolls: { CrestRoll },
	LockedSlots: { number }, -- índices de Rolls travados (Stat Lock)
	RerollCount: number,
	EquippedTo: string?,
	Locked: boolean,
	IsSoulbound: boolean,
	IsPaidOrigin: boolean,
	Source: AcquisitionSource,
	AcquiredAt: number,
	ResaleLockUntil: number,
}

-- =====================================================================
-- ProfileData (contrato de persistência — chave "User_<UserId>")
-- =====================================================================

export type Currencies = {
	Gold: number,
	BoundGems: number,
	PremiumGems: number,
	MarketShards: number,
}

export type AccountData = {
	Level: number,
	Xp: number,
	ActivePlaySeconds: number,
	HighestChapterCleared: number, -- 0 = nenhum
	HighestStageCleared: number, -- índice global: (capítulo - 1) * StagesPerChapter + estágio
	CreatedAt: number,
	LastLoginAt: number,
	LastLogoutAt: number,
	LoginSessions: number,
	LastStageId: string, -- último estágio jogado (base do Auto-Continue e da taxa offline); "" = nenhum
}

export type InventoryData = {
	Heroes: { [string]: HeroInstance }, -- Uid -> instância
	Pets: { [string]: PetInstance },
	Gear: { [string]: GearInstance }, -- [ETAPA 2]
	Crests: { [string]: CrestInstance }, -- [ETAPA 2]
	NextUid: number, -- gerador monotônico de Uid ("h12", "p3", ...)
}

export type TeamData = {
	-- Sempre 4 posições; "" = posição vazia (evita arrays com buracos).
	HeroUids: { string },
	PetUid: string, -- "" = sem pet
}

export type BannerPity = {
	SinceLegendaryOrBetter: number,
	SinceHardPity: number,
	TotalSummons: number,
}

export type GachaData = {
	Pity: { [string]: BannerPity }, -- BannerId -> pity
	TotalSummons: number,
	AutoSellRarities: { [string]: boolean }, -- Rarity -> vender automaticamente
}

export type BadgeData = {
	Awarded: { [string]: number }, -- BadgeKey -> unix em que foi concedida (cache)
	Pending: { [string]: boolean }, -- concedida internamente, aguardando BadgeService
}

export type TitleData = {
	Owned: { [string]: boolean },
	Equipped: string, -- "" = nenhum
}

export type QuestProgress = {
	Progress: number,
	Claimed: boolean,
}

export type LoginData = {
	LastClaimDay: number, -- dia UTC (os.time() // 86400) do último resgate
	CycleDay: number, -- 1..7 do próximo resgate
	ConsecutiveDays: number,
	BestStreak: number,
}

export type QuestData = {
	DailyPeriodId: number, -- dia UTC em que as diárias foram geradas
	WeeklyPeriodId: number, -- semana UTC em que as semanais foram geradas
	Daily: { [string]: QuestProgress },
	Weekly: { [string]: QuestProgress },
	Login: LoginData,
}

export type IndexData = {
	Heroes: { [string]: boolean }, -- HeroId descoberto
	Awakenings: { [string]: boolean }, -- AwakeningId descoberto
	Pets: { [string]: boolean },
	ShinyPets: { [string]: boolean },
	ClaimedMilestones: { [string]: boolean },
}

export type OfflineData = {
	LastCollectedAt: number, -- unix
	-- Taxa por segundo congelada no logout (calculada no servidor a partir do Power do time).
	GoldPerSecond: number,
	XpPerSecond: number,
}

export type MonetizationData = {
	-- PurchaseId -> unix do grant. Podado por idade (Persistence.PurchaseIdRetentionSeconds)
	-- e por teto (Persistence.MaxProcessedPurchaseIds), mais antigos primeiro.
	ProcessedPurchaseIds: { [string]: number },
	OwnedGamepasses: { [string]: boolean }, -- cache; a fonte da verdade é o MarketplaceService
	VipLastDailyClaimDay: number,
	ShopPurchases: { [string]: number }, -- ShopItemId ou DevProduct Key -> quantidade comprada
	TotalRobuxSpent: number,
}

-- O que o SERVIDOR faz ao fim de uma batalha vencida (loop idle server-authoritative).
export type AutoContinueMode = "Off" | "Repeat" | "Next"

export type SettingsData = {
	BattleSpeed: number, -- 1..3 (validado contra gamepass no servidor)
	AutoBattle: boolean, -- Ultimates automáticas (sem janela de Interrupt manual)
	AutoContinue: AutoContinueMode,
	SkipSummonAnimation: boolean,
	MusicVolume: number, -- 0..1
	SfxVolume: number, -- 0..1
}

export type StatsData = {
	BattlesWon: number,
	StoryStagesCleared: number,
	UltimatesUsed: number,
	InterruptsLanded: number,
	PetsHatched: number,
	ShinyPetsHatched: number,
	HeroesAwakened: number,
	GoldSpent: number,
	RaidsCleared: number, -- [ETAPA 2]
	AbyssRaidsCleared: number, -- [ETAPA 2]
	InfiniteBestWave: number, -- [ETAPA 2]
	WorldBossParticipations: number, -- [ETAPA 2]
	PvPWins: number, -- [ETAPA 2]
}

-- Timers anti-reset: sempre unix (os.time()), nunca relógio do servidor.
export type CooldownData = { [string]: number } -- chave -> unix em que libera

-- Diminishing returns por estágio repetido (anti auto-farm).
export type FarmWindow = {
	Clears: number,
	WindowStartedAt: number,
}

export type AntiFarmData = {
	Stages: { [string]: FarmWindow }, -- StageId -> janela
}

export type CodeData = {
	Redeemed: { [string]: number }, -- Code -> unix
}

-- [ETAPA 2] Trust/Risk — avaliado no servidor.
export type TrustData = {
	TrustScore: number, -- 0..100
	RiskScore: number, -- 0..100 (shadow flagging)
	Flags: { string }, -- sinais registrados (máx. GameConstants.AntiAbuse.MaxStoredFlags)
	LastEvaluatedAt: number,
	ThrottledUntil: number, -- unix; throttling silencioso
}

-- [ETAPA 2] Mailbox (devoluções da Auction House, prêmios de World Boss, compensações).
-- Instâncias inteiras anexadas (devolução de anúncio da Auction House, entrega de compra, trade).
-- Preservam Uid/rolls/reforge exatos; o resgate re-insere no inventário (checa capacidade).
export type MailAttachments = {
	Heroes: { HeroInstance }?,
	Pets: { PetInstance }?,
	Gear: { GearInstance }?,
	Crests: { CrestInstance }?,
}

export type MailItem = {
	Id: string,
	Subject: string,
	Body: string,
	Reward: RewardBundle,
	Attachments: MailAttachments?, -- [WAVE 4]
	SentAt: number,
	ExpiresAt: number, -- 0 = não expira
	Claimed: boolean,
}

export type MailboxData = {
	Items: { MailItem },
	NextMailId: number,
	AppliedIds: { [string]: number }?, -- [WAVE 4] deliveryIds já aplicados (deliveryId -> unix); poda ~45 dias
}

-- [ETAPA 2] Guilda.
export type GuildMembershipData = {
	GuildId: string, -- "" = sem guilda
	JoinedAt: number,
	WeeklyContribution: number,
	ContributionWeekId: number,
	-- [WAVE 3] Tudo que impede abuso de entrar/sair vive no PERFIL do jogador (nunca só na guilda):
	Points: number, -- pontos de contribuição gastáveis na Loja da Guilda
	BossDayKey: number, -- floor(os.time()/86400) da última entrada no Guild Boss
	BossEntriesUsed: number,
	LeftAt: number, -- unix da última saída (cooldown GameConstants.Guild.RejoinCooldownSeconds)
	MissionClaims: { [string]: number }, -- MissionId -> weekId já resgatado
}

export type GuildRole = "Leader" | "Officer" | "Member"

export type GuildMemberView = {
	UserId: number,
	Name: string,
	Role: GuildRole,
	WeeklyContribution: number,
	JoinedAt: number,
	Online: boolean,
}

export type GuildMissionView = {
	Id: string,
	Name: string,
	Description: string,
	Target: number,
	Progress: number, -- progresso agregado da guilda na semana
	Claimed: boolean, -- resgatado por este jogador nesta semana
	Reward: RewardBundle,
}

export type GuildBossView = {
	Name: string,
	MaxHp: number,
	Hp: number,
	MyDamage: number,
	EntriesLeft: number,
	DayKey: number,
}

export type GuildShopItemView = {
	Id: string,
	Name: string,
	Description: string,
	Cost: number, -- pontos de contribuição
	Reward: RewardBundle?,
	CrestId: string?, -- Crest Soulbound entregue pelo ProgressionService
	CosmeticTitleId: string?,
	Owned: boolean, -- itens únicos (cosmético) já comprados
}

export type GuildSummary = {
	GuildId: string,
	Name: string,
	Tag: string,
	MemberCount: number,
	MaxMembers: number,
	Open: boolean,
}

export type GuildView = {
	GuildId: string,
	Name: string,
	Tag: string,
	Open: boolean,
	CreatedAt: number,
	MemberCount: number,
	MaxMembers: number,
	MyRole: GuildRole,
	Members: { GuildMemberView },
	MyPoints: number,
	WeekId: number,
	Missions: { GuildMissionView },
	Boss: GuildBossView,
	Shop: { GuildShopItemView },
}

export type GuildOverview = {
	MyGuild: GuildView?,
	CreateCostGold: number,
	Search: { GuildSummary }, -- sugestões (guildas abertas) quando sem guilda
	PendingInvites: { GuildSummary },
}

-- [ETAPA 2] Mercado e trocas.
export type MarketData = {
	ActiveListingIds: { string },
	TotalSales: number,
	TotalPurchases: number,
	LastTradeAt: number,
}

-- =====================================================================
-- [ETAPA 2 / WAVE 2] Raids co-op, Infinito, World Boss global e PvP
-- =====================================================================

export type RaidRoomVisibility = "Solo" | "Public" | "Friends"
export type RaidRoomState = "Lobby" | "InProgress" | "Finished"

-- Persistido em ProfileData.Modes. Todos os timers em unix/dayKey (os.time()); nunca memória local.
export type ModesData = {
	RaidDayKey: number, -- floor(os.time()/86400) da última contagem de entradas
	RaidEntriesUsed: number,
	RaidBestDifficulty: { [string]: number }, -- RaidId -> maior índice de dificuldade vencida (0 = nenhuma; Normal=1..Abyss=4)
	RaidCooldownUntil: { [string]: number }, -- "<RaidId>:<Difficulty>" -> unix
	InfiniteCheckpointWave: number, -- múltiplos de GameConstants.Infinite.CheckpointEvery
	InfiniteBestWave: number,
	WorldBossCycleId: number, -- último ciclo em que participou
	WorldBossDamage: number, -- dano total no ciclo WorldBossCycleId
	WorldBossClaimedCycle: number, -- último ciclo cuja recompensa foi resgatada
	PvPDayKey: number,
	PvPRewardedToday: number, -- vitórias com recompensa hoje
	PvPLastOpponent: { [string]: number }, -- UserId(string) -> unix da última luta (cooldown anti win-trading)
}

export type RaidMemberView = {
	UserId: number,
	Name: string,
	TeamPower: number,
	Ready: boolean,
	IsLeader: boolean,
}

export type RaidRoomView = {
	RoomId: string,
	RaidId: string,
	Difficulty: RaidDifficulty,
	Visibility: RaidRoomVisibility,
	State: RaidRoomState,
	LeaderUserId: number,
	MaxMembers: number,
	Members: { RaidMemberView },
}

export type RaidDamageEntry = {
	UserId: number,
	Name: string,
	Damage: number,
}

-- Replicado periodicamente (ServerEvent RaidProgress) a todos os membros da sala em InProgress.
export type RaidProgressView = {
	RoomId: string,
	BossHp: number,
	BossMaxHp: number,
	Phase: number, -- 1 ou 2 (Fase 2 aos 50% de HP)
	Damage: { RaidDamageEntry }, -- ordenado por dano, já truncado
	ElapsedSeconds: number,
}

export type RaidRankEntry = {
	UserId: number,
	Name: string,
	Damage: number,
	SharePercent: number, -- 0..100
	Qualified: boolean, -- atingiu GameConstants.Raid.MinDamageSharePercent (ou participação mínima)
	IsMvp: boolean,
}

export type RaidSummaryView = {
	RoomId: string,
	RaidId: string,
	Difficulty: RaidDifficulty,
	Victory: boolean,
	Ranking: { RaidRankEntry },
	MyReward: RewardBundle?, -- nil se não qualificado ou derrota
	GearDropIds: { string }, -- ids de GearDef dropados para este jogador
	CrestDropIds: { string },
	BadgeIds: { string }, -- badges disparadas nesta raid
}

export type RaidDefView = {
	RaidId: string,
	Name: string,
	Element: Element,
	Mechanic: string, -- texto curto da mecânica
	Difficulties: { RaidDifficultyView },
}

export type RaidDifficultyView = {
	Difficulty: RaidDifficulty,
	Unlocked: boolean,
	UnlockText: string, -- ex.: "Vença Normal e alcance Nv. 30"
	LootText: string, -- tabela de loot legível
	CooldownUntil: number,
}

export type RaidOverview = {
	Raids: { RaidDefView },
	EntriesLeft: number,
	EntriesPerDay: number,
	Rooms: { RaidRoomView }, -- salas Lobby abertas e visíveis ao jogador
	MyRoom: RaidRoomView?,
}

export type WorldBossView = {
	Active: boolean,
	CycleId: number,
	EndsAt: number, -- unix fim do ciclo ativo (0 se inativo)
	NextStartsAt: number,
	BossName: string,
	BossHp: number, -- HP global restante (0 se inativo ou sem sincronização)
	BossMaxHp: number,
	MyDamage: number,
	Tier: string, -- "" | "Bronze" | "Silver" | "Gold" | "Mythic"
	CanClaim: boolean,
	Synced: boolean, -- false = fallback local do Studio (sem MemoryStore)
}

export type PvPOpponentView = {
	UserId: number, -- 0 = oponente simulado
	Name: string,
	TeamPower: number,
	Simulated: boolean,
	OnCooldown: boolean,
}

export type PvPOverview = {
	Opponents: { PvPOpponentView },
	WinsToday: number,
	DailyRewardedLimit: number,
	TotalWins: number,
}

export type PvPResultView = {
	Victory: boolean,
	OpponentName: string,
	Rewarded: boolean, -- false = limite diário ou cooldown (sem recompensa)
	Reward: RewardBundle?,
	TotalWins: number,
}

export type InfiniteOverview = {
	BestWave: number,
	CheckpointWave: number,
	CheckpointEvery: number,
}

-- =====================================================================
-- [ETAPA 2 / WAVE 4] Trading atômico, Auction House e Mailbox
-- =====================================================================

export type TradeItemKind = "Hero" | "Pet" | "Gear" | "Crest"

export type ItemRef = {
	Kind: TradeItemKind,
	Uid: string,
}

-- Visão compacta de um item negociável (o servidor monta; o cliente só exibe).
export type TradeItemView = {
	Kind: TradeItemKind,
	Uid: string,
	DefId: string,
	Name: string,
	Rarity: Rarity,
	Level: number, -- Hero/Pet: nível; Gear: ReforgeLevel; Crest: 0
	Awakened: boolean,
	IsShiny: boolean,
	IsSoulbound: boolean,
	IsPaidOrigin: boolean,
	ResaleLockUntil: number,
	Tradable: boolean, -- false = bloqueado (Soulbound/PaidOrigin restrito/ResaleLock/Equipado/Locked/no time)
	BlockedReason: string, -- "" quando Tradable
}

export type TradeSideView = {
	UserId: number,
	Name: string,
	Items: { TradeItemView },
	MarketShards: number,
	Confirmed: boolean,
}

export type TradeState = "Pending" | "Open" | "Countdown" | "Done" | "Cancelled"

export type TradeView = {
	TradeId: string,
	State: TradeState,
	Mine: TradeSideView,
	Theirs: TradeSideView,
	CountdownEndsAt: number, -- unix (os.time com fração) em que a troca conclui; 0 fora de Countdown
	DisparityWarning: boolean, -- valor aproximado >= GameConstants.Trade.DisparityWarningRatio
	CancelReason: string, -- "" ou motivo curto (Cancelled)
}

export type TradeRequestNotice = {
	TradeId: string,
	FromUserId: number,
	FromName: string,
}

export type PriceBand = {
	Floor: number,
	Ceiling: number,
	Median: number, -- 0 = sem histórico (usa tabela base por raridade)
}

export type AuctionListingView = {
	ListingId: string,
	SellerUserId: number,
	SellerName: string,
	Item: TradeItemView,
	Price: number, -- MarketShards
	ExpiresAt: number,
	IsMine: boolean,
	Band: PriceBand,
}

export type AuctionPage = {
	Listings: { AuctionListingView },
	Page: number,
	HasMore: boolean,
}

export type AuctionOverview = {
	Unlocked: boolean, -- Trust gate
	UnlockText: string,
	MyListings: { AuctionListingView },
	SlotsUsed: number,
	SlotsMax: number,
	SaleTax: number,
	ListingFee: number,
	DurationSeconds: number,
}

export type AuctionPreview = {
	Allowed: boolean,
	Reason: string, -- "" quando Allowed
	Band: PriceBand,
	ListingFeeAmount: number, -- cobrado e NÃO reembolsável
	SaleTaxAmount: number, -- queimado na venda
	NetProceeds: number,
}

export type AuctionBuyResult = {
	Item: TradeItemView,
	PricePaid: number,
	Currencies: Currencies,
}

export type MailClaimResult = {
	ClaimedIds: { string },
	FailedIds: { string }, -- inventário cheio etc.; itens ficam na caixa
	Currencies: Currencies,
}

export type ProfileData = {
	SchemaVersion: number,
	UserId: number, -- redundante com a chave, útil para auditoria/RTBF
	Currencies: Currencies,
	Account: AccountData,
	Inventory: InventoryData,
	Team: TeamData,
	Gacha: GachaData,
	Badges: BadgeData,
	Titles: TitleData,
	Quests: QuestData,
	Index: IndexData,
	Offline: OfflineData,
	Monetization: MonetizationData,
	Settings: SettingsData,
	Stats: StatsData,
	Cooldowns: CooldownData,
	AntiFarm: AntiFarmData,
	Codes: CodeData,
	-- [ETAPA 2] reservados:
	Trust: TrustData,
	Mailbox: MailboxData,
	Guild: GuildMembershipData,
	Market: MarketData,
	Modes: ModesData,
}

-- =====================================================================
-- Estado de sessão (memória do servidor, NÃO persistido)
-- =====================================================================

export type PolicyView = {
	ArePaidRandomItemsRestricted: boolean,
	IsPaidItemTradingAllowed: boolean,
	AllowedExternalLinkReferences: { string },
	Resolved: boolean, -- false enquanto a consulta ao PolicyService não terminou (tratar como restrito)
}

export type PrivateServerView = {
	IsPrivateServer: boolean,
	IsOwner: boolean,
	OwnerUserId: number,
	TrainingDummyEnabled: boolean,
}

export type SessionView = {
	ServerTime: number,
	FriendBonusPercent: number, -- 0..0.20
	FriendsInServer: number,
	IsVip: boolean,
	Policy: PolicyView,
	PrivateServer: PrivateServerView,
}

-- =====================================================================
-- Combate (deltas compactos replicados ao cliente)
-- =====================================================================

-- Slots de combatente: 1..4 heróis, 5 pet, 6..(5+MaxEnemiesPerWave) inimigos.
export type CombatantSnapshot = {
	Slot: number,
	DefId: string, -- HeroId, PetId ou EnemyId
	Element: Element,
	Rarity: Rarity,
	Role: Role,
	IsBoss: boolean,
	IsAwakened: boolean,
	IsShiny: boolean,
	Level: number,
	Hp: number,
	MaxHp: number,
	Energy: number,
	MaxEnergy: number,
}

export type CombatEvent =
	{ Kind: "WaveStart", Wave: number, TotalWaves: number, Enemies: { CombatantSnapshot } }
	| { Kind: "Attack", Source: number, Target: number, Damage: number, IsCrit: boolean, Effectiveness: number }
	| { Kind: "Heal", Source: number, Target: number, Amount: number }
	| { Kind: "Ultimate", Source: number, SkillId: string, Targets: { number } }
	| { Kind: "DuoUltimate", DuoId: string, Source: number, Partner: number, Targets: { number }, Manual: boolean }
	| { Kind: "StatusApplied", Target: number, Effect: StatusEffectId, DurationTicks: number }
	| { Kind: "StatusExpired", Target: number, Effect: StatusEffectId }
	| { Kind: "StatusTick", Target: number, Effect: StatusEffectId, Amount: number }
	| { Kind: "Energy", Slot: number, Energy: number }
	| { Kind: "Telegraph", Source: number, SkillId: string, WindowTicks: number }
	| { Kind: "Interrupted", Source: number, By: number }
	| { Kind: "Death", Slot: number }
	| { Kind: "BattleEnd", Victory: boolean, Reward: RewardBundle, Stars: number }

export type CombatTickPacket = {
	BattleId: string,
	Tick: number,
	Events: { CombatEvent },
}

export type BattleStartPacket = {
	BattleId: string,
	StageId: string,
	ArenaThemeId: string,
	TickSeconds: number,
	Speed: BattleSpeed,
	Allies: { CombatantSnapshot },
	Enemies: { CombatantSnapshot },
	Wave: number,
	TotalWaves: number,
}

-- =====================================================================
-- Resultados de ações (respostas de rede)
-- =====================================================================

export type SummonDrop = {
	Kind: "Hero" | "Pet",
	DefId: string,
	Rarity: Rarity,
	Uid: string, -- "" se foi auto-vendido
	IsNew: boolean, -- primeira vez no Index
	IsShiny: boolean,
	AutoSold: boolean,
	GoldFromAutoSell: number,
	WasPity: boolean,
}

export type SummonResult = {
	Drops: { SummonDrop },
	Pity: BannerPity,
	Currencies: Currencies,
}

export type OfflinePreview = {
	SecondsAway: number, -- já limitado ao teto
	CapSeconds: number,
	Reward: RewardBundle,
}

export type ProfileSection =
	"Currencies"
	| "Account"
	| "Inventory"
	| "Team"
	| "Gacha"
	| "Badges"
	| "Titles"
	| "Quests"
	| "Index"
	| "Settings"
	| "Stats"
	| "Cooldowns"
	| "Codes"
	| "Monetization"
	| "Mailbox"
	| "TradeUnlocked"

-- Delta granular de inventário (Summon, venda, level-up, awakening). O inventário inteiro só
-- viaja no InitialState.
export type InventoryDelta = {
	HeroesUpsert: { HeroInstance },
	HeroesRemoved: { string },
	PetsUpsert: { PetInstance },
	PetsRemoved: { string },
	GearUpsert: { GearInstance },
	GearRemoved: { string },
	CrestsUpsert: { CrestInstance },
	CrestsRemoved: { string },
}

-- Recorte de monetização visível ao cliente (sem PurchaseIds e sem gasto total).
export type ClientMonetizationView = {
	OwnedGamepasses: { [string]: boolean },
	ShopPurchases: { [string]: number },
	VipLastDailyClaimDay: number,
}

-- Patch tipado por seção. Trust/AntiFarm NUNCA vão ao cliente (anti-evasão do shadow flagging).
export type ProfilePatch =
	{ Section: "Currencies", Value: Currencies }
	| { Section: "Account", Value: AccountData }
	| { Section: "Inventory", Value: InventoryDelta }
	| { Section: "Team", Value: TeamData }
	| { Section: "Gacha", Value: GachaData }
	| { Section: "Badges", Value: BadgeData }
	| { Section: "Titles", Value: TitleData }
	| { Section: "Quests", Value: QuestData }
	| { Section: "Index", Value: IndexData }
	| { Section: "Settings", Value: SettingsData }
	| { Section: "Stats", Value: StatsData }
	| { Section: "Cooldowns", Value: CooldownData }
	| { Section: "Codes", Value: CodeData }
	| { Section: "Monetization", Value: ClientMonetizationView }
	| { Section: "Mailbox", Value: MailboxData }
	| { Section: "TradeUnlocked", Value: boolean }

-- Visão do perfil enviada ao cliente (sem Trust/AntiFarm internos: o cliente vê só o necessário).
export type ClientProfileView = {
	Currencies: Currencies,
	Account: AccountData,
	Inventory: InventoryData,
	Team: TeamData,
	Gacha: GachaData,
	Badges: BadgeData,
	Titles: TitleData,
	Quests: QuestData,
	Index: IndexData,
	Settings: SettingsData,
	Stats: StatsData,
	Cooldowns: CooldownData,
	Codes: CodeData,
	Monetization: ClientMonetizationView,
	Mailbox: MailboxData,
	TradeUnlocked: boolean, -- resultado do Trust gate, calculado no servidor [ETAPA 2]
}

-- Contrato de módulo de catálogo: todo *Catalog.luau retorna Catalog<Def> congelado.
-- Order define a ordem de exibição (UI/Index) e é a lista completa de ids.
export type Catalog<T> = {
	ById: { [string]: T },
	Order: { string },
}

export type InitialState = {
	Profile: ClientProfileView,
	Session: SessionView,
	Offline: OfflinePreview?,
}

export type NotifyLevel = "Info" | "Success" | "Warning" | "Error"

export type Notification = {
	Level: NotifyLevel,
	Key: string, -- chave estável para localização/UI
	Text: string,
}

export type RewardPopup = {
	Source: AcquisitionSource,
	Title: string,
	Reward: RewardBundle,
	-- PremiumGems ficam FORA do RewardBundle; o popup as mostra separadamente (0 = nenhuma).
	PremiumGems: number,
}

-- Origens permitidas para crédito de PremiumGems (as ÚNICAS três, todas derivadas de Robux):
-- Purchase = ProcessReceipt; VipDaily = 500/dia do VIP; VipBonus = +25% do VIP sobre gemas ganhas.
export type PremiumGemsOrigin = "Purchase" | "VipDaily" | "VipBonus"

-- Resposta do ClaimVipDaily.
export type VipDailyResult = {
	PremiumGems: number, -- quantidade creditada agora
	Currencies: Currencies, -- saldos após o crédito
	NextClaimAt: number, -- unix do próximo resgate (relógio global, anti-reset de VIP Server)
}

-- Códigos de erro estáveis devolvidos ao cliente.
export type ErrorCode =
	"RateLimited"
	| "InvalidPayload"
	| "NotReady"
	| "Busy"
	| "Duplicate"
	| "InsufficientFunds"
	| "NotFound"
	| "Locked"
	| "PolicyRestricted"
	| "RequirementNotMet"
	| "AlreadyClaimed"
	| "Cooldown"
	| "InventoryFull"
	| "InvalidState"
	| "Expired"
	| "Internal"

export type Failure = { Ok: false, Error: ErrorCode, Message: string }

-- Envelope de toda resposta de Request (RemoteFunction cliente -> servidor).
export type Response<T> = { Ok: true, Data: T } | Failure

return {}
