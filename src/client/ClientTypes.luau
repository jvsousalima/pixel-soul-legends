--!strict
--[[
	ClientTypes.luau — Contrato do cliente (Fase 3, travado pelo Orquestrador).

	Por que existe: o Agente 4 (mundo, sprites, câmera, áudio) e o Agente 5 (UI) trabalham em paralelo.
	Cada um programa contra estas interfaces, sem depender da implementação do outro.

	Convenções:
	1. Todo módulo com ciclo de vida retorna uma tabela com Init() e Start().
	   Main.client.luau chama Init() de todos (sem yield, sem chamar outros módulos) e depois Start().
	   Uma falha em um módulo é reportada e não impede os demais.
	2. Para provar conformidade: `local api: ClientTypes.XApi = X` / `return api`.
	3. Direção das dependências:
	       NetworkClient     -> shared/*
	       StateController   -> NetworkClient
	       demais Controllers -> StateController (e entre si, sem ciclos)
	       UI/*              -> StateController, NetworkClient, SpriteRenderer, AudioController
	   Controllers NUNCA requerem UI.
	4. O cliente só apresenta: nenhum cálculo de dano, RNG, recompensa ou preço é decidido aqui.
	5. Perfil, sessão e batalha são SOMENTE LEITURA para quem consome (nunca mutar as tabelas).
	6. Tudo que conecta eventos ou cria instâncias temporárias usa Trove.

	Fluxo de uma ação que muda o perfil:
	   UI -> NetworkClient.X(...) -> servidor -> ProfilePatch -> StateController.SectionChanged -> UI redesenha.
	   A resposta do Request serve para feedback (erro, animação), não para atualizar saldos à mão.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")

type Response<T> = Types.Response<T>
type Signal<T...> = Signal.Signal<T...>

export type Controller = {
	Init: () -> (),
	Start: () -> (),
}

-- =====================================================================
-- Rede (Orquestrador)
-- =====================================================================

-- Toda função faz yield e NUNCA lança erro: falhas locais (remote ausente, queda) viram
-- { Ok = false, Error = "Internal", Message = ... }. TxId é gerado aqui dentro.
export type NetworkClientApi = {
	Init: () -> (),
	Start: () -> (),

	GetInitialState: () -> Response<Types.InitialState>,
	UpdateSettings: (changes: NetworkSchema.UpdateSettingsRequest) -> Response<Types.SettingsData>,
	ClaimOfflineRewards: () -> Response<Types.RewardBundle>,
	ClaimVipDaily: () -> Response<Types.VipDailyResult>,
	BuyShopItem: (itemId: string) -> Response<Types.Currencies>,
	SetTrainingDummy: (enabled: boolean) -> Response<Types.PrivateServerView>,
	RedeemCode: (code: string) -> Response<Types.RewardBundle>,
	Summon: (bannerId: string, count: number, currency: Types.SummonCurrency) -> Response<Types.SummonResult>,
	SetAutoSell: (rarity: Types.Rarity, enabled: boolean) -> Response<Types.GachaData>,
	SetTeam: (heroUids: { string }, petUid: string) -> Response<Types.TeamData>,
	LevelUpHero: (heroUid: string, levels: number) -> Response<Types.HeroInstance>,
	LevelUpPet: (petUid: string, levels: number) -> Response<Types.PetInstance>,
	MergeDuplicates: (targetUid: string, materialUids: { string }) -> Response<Types.HeroInstance>,
	AwakenHero: (heroUid: string) -> Response<Types.HeroInstance>,
	EquipGear: (gearUid: string, heroUid: string) -> Response<NetworkSchema.EquipResult>,
	UnequipGear: (gearUid: string) -> Response<NetworkSchema.EquipResult>,
	ReforgeGear: (gearUid: string) -> Response<NetworkSchema.ReforgeResult>,
	EquipCrest: (crestUid: string, heroUid: string) -> Response<NetworkSchema.EquipResult>,
	UnequipCrest: (crestUid: string) -> Response<NetworkSchema.EquipResult>,
	RerollCrest: (crestUid: string, lockedSlots: { number }) -> Response<NetworkSchema.RerollResult>,
	LockUnit: (uid: string, locked: boolean) -> Response<NetworkSchema.EmptyResult>,
	SellUnits: (uids: { string }) -> Response<NetworkSchema.SellResult>,
	StartBattle: (stageId: string) -> Response<Types.BattleStartPacket>,
	RetreatBattle: (battleId: string) -> Response<NetworkSchema.EmptyResult>,
	ClaimQuest: (questId: string) -> Response<Types.RewardBundle>,
	ClaimDailyLogin: () -> Response<Types.RewardBundle>,
	ClaimIndexMilestone: (milestoneId: string) -> Response<Types.RewardBundle>,
	EquipTitle: (titleId: string) -> Response<Types.TitleData>,

	-- [WAVE 2] Raids co-op, Infinito, World Boss e PvP.
	GetRaidOverview: () -> Response<Types.RaidOverview>,
	CreateRaidRoom: (
		raidId: string,
		difficulty: Types.RaidDifficulty,
		visibility: Types.RaidRoomVisibility
	) -> Response<Types.RaidRoomView>,
	JoinRaidRoom: (roomId: string) -> Response<Types.RaidRoomView>,
	LeaveRaidRoom: () -> Response<NetworkSchema.EmptyResult>,
	SetRaidReady: (ready: boolean) -> Response<Types.RaidRoomView>,
	KickRaidMember: (userId: number) -> Response<Types.RaidRoomView>,
	StartRaid: () -> Response<Types.BattleStartPacket>,
	StartInfinite: (fromCheckpoint: boolean) -> Response<Types.BattleStartPacket>,
	GetInfiniteOverview: () -> Response<Types.InfiniteOverview>,
	GetWorldBossState: () -> Response<Types.WorldBossView>,
	JoinWorldBoss: () -> Response<Types.BattleStartPacket>,
	ClaimWorldBossReward: () -> Response<Types.RewardBundle>,
	GetPvPOverview: () -> Response<Types.PvPOverview>,
	ChallengePvP: (opponentUserId: number) -> Response<Types.BattleStartPacket>,

	-- [WAVE 3] Guildas.
	GetGuild: () -> Response<Types.GuildOverview>,
	SearchGuilds: (query: string) -> Response<NetworkSchema.GuildSearchResult>,
	CreateGuild: (name: string, tag: string) -> Response<Types.GuildView>,
	JoinGuild: (guildId: string) -> Response<Types.GuildView>,
	InviteToGuild: (userId: number) -> Response<NetworkSchema.EmptyResult>,
	RespondGuildInvite: (guildId: string, accept: boolean) -> Response<Types.GuildView?>,
	LeaveGuild: () -> Response<NetworkSchema.EmptyResult>,
	SetGuildRole: (userId: number, role: Types.GuildRole) -> Response<Types.GuildView>,
	KickGuildMember: (userId: number) -> Response<Types.GuildView>,
	SetGuildOpen: (open: boolean) -> Response<Types.GuildView>,
	ContributeGuild: (gold: number) -> Response<Types.GuildView>,
	ClaimGuildMission: (missionId: string) -> Response<Types.RewardBundle>,
	AttackGuildBoss: () -> Response<Types.BattleStartPacket>,
	BuyGuildShopItem: (itemId: string) -> Response<Types.GuildView>,

	-- [WAVE 4] Trade, Auction House e Mailbox. TxId onde o schema exige é gerado aqui dentro.
	RequestTrade: (userId: number) -> Response<Types.TradeView>,
	RespondTrade: (tradeId: string, accept: boolean) -> Response<Types.TradeView?>,
	SetTradeOffer: (tradeId: string, items: { Types.ItemRef }, marketShards: number) -> Response<Types.TradeView>,
	ConfirmTrade: (tradeId: string, confirmed: boolean) -> Response<Types.TradeView>,
	CancelTrade: (tradeId: string) -> Response<NetworkSchema.EmptyResult>,
	GetAuctionOverview: () -> Response<Types.AuctionOverview>,
	SearchAuction: (kind: string, rarity: string, sort: string, page: number) -> Response<Types.AuctionPage>,
	PreviewAuctionListing: (item: Types.ItemRef, price: number) -> Response<Types.AuctionPreview>,
	CreateAuctionListing: (item: Types.ItemRef, price: number) -> Response<Types.AuctionListingView>,
	CancelAuctionListing: (listingId: string) -> Response<NetworkSchema.EmptyResult>,
	BuyAuctionListing: (listingId: string) -> Response<Types.AuctionBuyResult>,
	ClaimMail: (mailId: string) -> Response<Types.MailClaimResult>,
	ClaimAllMail: () -> Response<Types.MailClaimResult>,

	-- Sem resposta, sem yield.
	UseUltimate: (battleId: string, slot: number) -> (),
	SendActivityPing: (inputCount: number) -> (),

	-- Eventos crus do servidor. Só o StateController deve consumi-los; o resto usa o StateController.
	ProfilePatch: Signal<Types.ProfilePatch>,
	SessionUpdate: Signal<Types.SessionView>,
	BattleStart: Signal<Types.BattleStartPacket>,
	CombatTick: Signal<Types.CombatTickPacket>,
	Notify: Signal<Types.Notification>,
	RewardPopup: Signal<Types.RewardPopup>,
	BadgeAwarded: Signal<NetworkSchema.BadgeAwardedPayload>,
	RaidRoomUpdate: Signal<Types.RaidRoomView?>,
	RaidProgress: Signal<Types.RaidProgressView>,
	RaidSummary: Signal<Types.RaidSummaryView>,
	PvPResult: Signal<Types.PvPResultView>,
	WorldBossUpdate: Signal<Types.WorldBossView>,
	GuildUpdate: Signal<Types.GuildView?>,
	GuildInviteReceived: Signal<Types.GuildSummary>,
	TradeUpdate: Signal<Types.TradeView?>,
	TradeRequestReceived: Signal<Types.TradeRequestNotice>,
}

-- =====================================================================
-- Estado (Orquestrador)
-- =====================================================================

export type CombatantState = {
	Snapshot: Types.CombatantSnapshot, -- como chegou do servidor (Hp/Energy iniciais)
	Hp: number,
	Energy: number,
	Alive: boolean,
	Statuses: { [string]: boolean }, -- StatusEffectId ativo
}

export type TelegraphState = {
	Source: number, -- slot do chefe
	SkillId: string,
	StartedAt: number, -- os.clock()
	DurationSeconds: number, -- tempo REAL (não muda com 2x/3x)
}

export type BattleResultView = {
	Victory: boolean,
	Stars: number,
	Reward: Types.RewardBundle,
}

-- Running: em combate. Result: terminou, mostrando o resultado (o Auto-Continue do servidor pode
-- iniciar outra batalha depois de Combat.ResultScreenSeconds).
export type BattlePhase = "Running" | "Result"

export type BattleView = {
	BattleId: string,
	StageId: string,
	ArenaThemeId: string,
	TickSeconds: number,
	Phase: BattlePhase,
	IsTraining: boolean,
	Wave: number,
	TotalWaves: number,
	Combatants: { [number]: CombatantState }, -- slot -> estado (1..4 heróis, 5 pet, 6..10 inimigos)
	Telegraph: TelegraphState?,
	Result: BattleResultView?,
}

-- Convite de troca recebido: vale RequestExpirySeconds a partir de ReceivedAt (relógio do servidor).
export type PendingTradeRequest = {
	Notice: Types.TradeRequestNotice,
	ReceivedAt: number,
	ExpiresAt: number,
}

export type StateControllerApi = {
	Init: () -> (),
	Start: () -> (),

	IsReady: () -> boolean,
	-- Bloqueia até o InitialState chegar.
	WaitUntilReady: () -> (),
	-- Só chamar depois de Ready (antes disso lança erro).
	GetProfile: () -> Types.ClientProfileView,
	GetSession: () -> Types.SessionView,
	GetOffline: () -> Types.OfflinePreview?, -- nil depois de coletado
	GetBattle: () -> BattleView?, -- nil = jogador no lobby
	-- Relógio do servidor (unix), para cooldowns, reset diário e bônus VIP.
	ServerNow: () -> number,
	OwnsGamepass: (key: Types.GamepassKey) -> boolean,
	MaxBattleSpeed: () -> number,

	-- Ações que também mudam o estado local (as demais vão direto no NetworkClient).
	StartBattle: (stageId: string) -> Response<Types.BattleStartPacket>,
	-- Sai da batalha ou da tela de resultado para o lobby. Cancela o Auto-Continue pendente.
	LeaveBattle: () -> (),
	UseUltimate: (slot: number) -> boolean, -- false se não pode agora (sem energia, morto, fora de combate)
	-- Só leitura: (dupla, slot de quem aciona, slot do parceiro) que um clique em `slot` dispararia agora
	-- (DuoCatalog.Preview com members/contexto do estado atual). nil fora de combate.
	PreviewDuo: (slot: number) -> (Types.DuoUltimateDef?, number?, number?),
	UpdateSettings: (changes: NetworkSchema.UpdateSettingsRequest) -> Response<Types.SettingsData>,
	ClaimOffline: () -> Response<Types.RewardBundle>,
	-- [WAVE 2] Entra numa batalha cujo pacote veio na resposta de um Request de modo (Raid, Infinito,
	-- World Boss, PvP). Mesmo caminho do início manual de estágio.
	AdoptBattle: (packet: Types.BattleStartPacket?) -> (), -- nil/inválido é ignorado
	-- Chamar antes de pedir StartRaid/StartInfinite/JoinWorldBoss/ChallengePvP: aceita o BattleStart por evento.
	ExpectModeBattle: () -> (),
	-- Último estado recebido por evento (nil = nada ativo). Só leitura.
	GetRaidRoom: () -> Types.RaidRoomView?,
	GetRaidProgress: () -> Types.RaidProgressView?, -- só enquanto há batalha de Raid
	GetWorldBoss: () -> Types.WorldBossView?,
	-- [WAVE 3] Guilda: último estado conhecido (evento GuildUpdate ou resposta de Request). Só leitura.
	GetMyGuild: () -> Types.GuildView?,
	GetGuildInvites: () -> { Types.GuildSummary },
	-- A UI aplica aqui o GuildView que veio na resposta de um Request (nil = saiu da guilda).
	ApplyMyGuild: (view: Types.GuildView?) -> (),
	SetGuildInvites: (invites: { Types.GuildSummary }) -> (),
	RemoveGuildInvite: (guildId: string) -> (),
	-- [WAVE 4] Troca atual (evento TradeUpdate ou resposta de Request) e convite pendente. Só leitura.
	GetTrade: () -> Types.TradeView?,
	GetTradeRequest: () -> PendingTradeRequest?, -- nil também quando o convite já venceu
	-- A UI aplica aqui o TradeView que veio na resposta de um Request (nil = nenhuma troca).
	ApplyTrade: (view: Types.TradeView?) -> (),
	ClearTradeRequest: () -> (),

	Ready: Signal<>,
	SectionChanged: Signal<Types.ProfileSection>,
	SessionChanged: Signal<Types.SessionView>,
	OfflineChanged: Signal<>,
	-- Nova batalha (manual ou Auto-Continue). O estado já está em GetBattle().
	BattleStarted: Signal<BattleView>,
	-- Um por evento, na ordem do servidor, DEPOIS de aplicado ao BattleView.
	CombatEvent: Signal<BattleView, Types.CombatEvent>,
	BattleEnded: Signal<BattleView, BattleResultView>,
	-- O jogador voltou ao lobby: esconder arena/HUD de combate.
	BattleClosed: Signal<>,
	Notified: Signal<Types.Notification>,
	RewardReceived: Signal<Types.RewardPopup>,
	BadgeAwarded: Signal<NetworkSchema.BadgeAwardedPayload>,
	RaidRoomChanged: Signal<Types.RaidRoomView?>,
	-- nil = a Raid terminou ou o jogador saiu da batalha (esconder o HUD de Raid).
	RaidProgressChanged: Signal<Types.RaidProgressView?>,
	RaidSummaryReceived: Signal<Types.RaidSummaryView>,
	WorldBossChanged: Signal<Types.WorldBossView>,
	PvPResultReceived: Signal<Types.PvPResultView>,
	GuildChanged: Signal<Types.GuildView?>,
	GuildInvitesChanged: Signal<{ Types.GuildSummary }>,
	GuildInviteArrived: Signal<Types.GuildSummary>,
	TradeChanged: Signal<Types.TradeView?>,
	TradeRequestChanged: Signal<PendingTradeRequest?>,
}

-- =====================================================================
-- Sprites (Agente 4): usado pela arena E pela UI
-- =====================================================================

export type SpriteFacing = "Right" | "Left"

export type SpriteOptions = {
	Awakened: boolean?, -- herói despertado (usa AwakeningDef.SpriteKey quando houver)
	Shiny: boolean?, -- pet shiny
	Facing: SpriteFacing?, -- padrão: "Right" para heróis/pets, "Left" para inimigos
	Silhouette: boolean?, -- sombra preta (unidade não descoberta no Index)
}

export type SpriteHandle = {
	-- Preenche o pai mantendo proporção 1:1 (UIAspectRatioConstraint). Reposicionável por quem criou.
	Root: GuiObject,
	SetFlash: (self: SpriteHandle, color: Color3, strength: number) -> (), -- 0..1 (hit flash)
	SetTransparency: (self: SpriteHandle, transparency: number) -> (),
	Destroy: (self: SpriteHandle) -> (),
}

export type SpriteRendererApi = {
	-- Corpo inteiro. defId = HeroId, PetId ou EnemyId. Usa ImageLabel (Pixelated) quando o AssetRegistry
	-- tem id; senão desenha o fallback em Pixel Grid. Nunca lança erro: defId desconhecido vira um "?".
	CreateSprite: (parent: Instance, defId: string, options: SpriteOptions?) -> SpriteHandle,
	-- Busto para cards, HUD de Ultimates e Gacha. Sem fundo nem borda (a UI desenha a moldura).
	CreatePortrait: (parent: Instance, defId: string, options: SpriteOptions?) -> SpriteHandle,
	-- Ícone de moeda, elemento, papel, status ou UI (chaves em AssetRegistry.IconKeys).
	CreateIcon: (parent: Instance, iconKey: string) -> SpriteHandle,
}

-- =====================================================================
-- Câmera e áudio (Agente 4)
-- =====================================================================

export type CameraControllerApi = {
	Init: () -> (),
	Start: () -> (),
	-- Reage sozinho a BattleStarted/BattleClosed. Shake: intensidade 0..1, com teto e decaimento.
	Shake: (intensity: number) -> (),
}

export type SfxKey =
	"UiClick"
	| "UiOpen"
	| "UiClose"
	| "UiError"
	| "Reward"
	| "LevelUp"
	| "SummonRoll"
	| "SummonReveal"
	| "SummonRare"
	| "Hit"
	| "Crit"
	| "Heal"
	| "Ultimate"
	| "Telegraph"
	| "Interrupt"
	| "Death"
	| "Victory"
	| "Defeat"
	| "Badge"

export type MusicKey = "Lobby" | "Battle" | "Boss"

export type AudioControllerApi = {
	Init: () -> (),
	Start: () -> (),
	-- Sem id no AssetRegistry = silencioso, sem erro e sem aviso repetido.
	PlaySfx: (key: SfxKey) -> (),
	PlayMusic: (key: MusicKey) -> (),
	StopMusic: () -> (),
	-- Prévia imediata dos sliders; a persistência é StateController.UpdateSettings.
	SetVolumes: (music: number, sfx: number) -> (),
}

-- =====================================================================
-- UI (Agente 5)
-- =====================================================================

export type PanelId =
	"Team"
	| "Summon"
	| "Forge"
	| "Modes"
	| "Guild"
	| "Trade"
	| "Auction"
	| "BadgesIndex"
	| "QuestsLogin"
	| "Shop"
	| "PrivateServer"
	| "CodesOffline"
	| "Settings"

-- Cada arquivo de Panels/ retorna um PanelModule. O PanelManager monta o painel na 1ª abertura.
export type PanelModule = {
	Id: PanelId,
	Title: string,
	-- Cria o conteúdo dentro de `content`; tudo que conecta/cria entra em `trove`.
	Mount: (content: GuiObject, trove: Trove.Trove) -> (),
	OnOpen: (() -> ())?,
	OnClose: (() -> ())?,
}

return {}
