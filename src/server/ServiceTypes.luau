--!strict
--[[
	ServiceTypes.luau — Interfaces dos serviços do servidor (Fase 1, Orquestrador).

	Por que existe: os Agentes 1, 2 e 3 trabalham em paralelo. Os Systems (Agentes 2 e 3)
	programam contra estas interfaces enquanto o Agente 1 implementa os serviços Core.

	Convenções obrigatórias:
	1. Todo serviço é um ModuleScript que retorna uma tabela com Init() e Start().
	   Main.server.luau chama Init() de todos (sem yield, sem chamar outros serviços) e depois
	   Start() de todos (pode conectar eventos e registrar handlers).
	2. Para provar conformidade, o serviço termina com:
	       local api: ServiceTypes.DataServiceApi = DataService
	       return api
	3. Direção das dependências (evita require circular):
	       Core/*      -> ServerConstants, ServiceTypes, GameEvents, shared/*, catálogos shared
	       Systems/*   -> Core/*, GameEvents, shared/*  (System -> System só via GameEvents,
	                      exceto ModeManagerService -> CombatEngine/TeamService)
	       World/*     -> shared/*
	   Core NUNCA requer Systems.
	4. Mutação de economia/inventário só dentro do mutex do jogador
	   (HandleRequest com UsePlayerLock = true, ou PlayerLockService.RunLocked).
	5. Quem executa a ação atualiza ProfileData.Stats ANTES de disparar o GameEvent; quem escuta
	   (Quest, Badge, Index) só lê. Assim nada é contado duas vezes.
	6. Requires do servidor para shared usam "@game/ReplicatedStorage/Shared/...".
	7. Listeners de GameEvents NÃO podem fazer yield antes de terminar de mutar o perfil: eventos
	   disparam de dentro de handlers que seguram o mutex (Signal usa task.spawn, que roda
	   síncrono até o primeiro yield). Trabalho com yield (BadgeService, HTTP) vai para filas.
	8. Um handler que faça yield dentro do lock precisa rebuscar DataService.GetProfile(player)
	   depois de cada yield e abortar se o perfil mudou ou foi liberado.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local NetworkSchema = require("@game/ReplicatedStorage/Shared/Modules/NetworkSchema")

export type Service = {
	Init: () -> (),
	Start: () -> (),
}

-- =====================================================================
-- Tipos auxiliares
-- =====================================================================

export type UidPrefix = "h" | "p" | "g" | "c"

export type UnitKind = "Hero" | "Pet"

export type UnitOptions = {
	Source: Types.AcquisitionSource,
	IsShiny: boolean?, -- só pets
	ForceSoulbound: boolean?,
	PaidOrigin: boolean?, -- veio de PremiumGems/Robux
}

export type GrantOptions = {
	Source: Types.AcquisitionSource,
	Reason: string, -- texto de auditoria
	ForceSoulbound: boolean?,
	PaidOrigin: boolean?,
	-- Aplica Friend Bonus, VIP e 2x Drops. Só para drops de batalha e recompensa offline.
	ApplyBoosts: boolean?,
	ShowPopup: boolean?, -- envia ServerEvent RewardPopup
}

export type GrantResult = {
	Granted: Types.RewardBundle, -- valores finais após boosts
	HeroUids: { string },
	PetUids: { string },
}

export type BattleResult = {
	StageId: string,
	Mode: Types.ModeKind,
	Victory: boolean,
	Stars: number,
	FirstClear: boolean,
	UltimatesUsed: number,
	InterruptsLanded: number,
	DurationTicks: number,
}

export type UnitAcquiredEvent = {
	Kind: UnitKind,
	DefId: string,
	Uid: string,
	Rarity: Types.Rarity,
	IsShiny: boolean,
	Source: Types.AcquisitionSource,
}

export type HandleOptions = {
	UsePlayerLock: boolean, -- true em toda Request que muta economia/inventário
}

export type RequestHandler<Req, Res> = (player: Player, request: Req) -> Types.Response<Res>

-- =====================================================================
-- Agente 1 — Core
-- =====================================================================

export type DataServiceApi = {
	Init: () -> (),
	Start: () -> (),
	-- nil se o perfil não está carregado ou já foi liberado.
	GetProfile: (player: Player) -> Types.ProfileData?,
	-- Aguarda o carregamento até timeoutSeconds; nil se o jogador saiu ou estourou o tempo.
	WaitForProfile: (player: Player, timeoutSeconds: number) -> Types.ProfileData?,
	-- Reenvia uma seção inteira ao cliente (respeitando os recortes de ClientProfileView).
	PushSection: (player: Player, section: Types.ProfileSection) -> (),
	NewInventoryDelta: () -> Types.InventoryDelta,
	PushInventoryDelta: (player: Player, delta: Types.InventoryDelta) -> (),
	-- Gera Uid único e monotônico ("h12") e avança Inventory.NextUid.
	NewUid: (profile: Types.ProfileData, prefix: UidPrefix) -> string,
	BuildInitialState: (player: Player) -> Types.InitialState?,
}

export type PlayerLockServiceApi = {
	Init: () -> (),
	Start: () -> (),
	-- Mutex por jogador. Ocupado => Fail("Busy"). Erro em fn => Fail("Internal") e o lock é liberado.
	RunLocked: <T>(player: Player, fn: () -> Types.Response<T>) -> Types.Response<T>,
	-- Trava dois jogadores sempre na ordem min(UserId) -> max(UserId) (sem deadlock). [ETAPA 2]
	RunLockedPair: <T>(a: Player, b: Player, fn: () -> Types.Response<T>) -> Types.Response<T>,
	IsLocked: (player: Player) -> boolean,
}

export type NetworkServiceApi = {
	Init: () -> (),
	Start: () -> (),
	-- Pipeline: rate limit -> perfil carregado -> Validate -> dedupe TxId -> lock -> pcall(handler).
	HandleRequest: <Req, Res>(
		spec: NetworkSchema.RequestSpec<Req>,
		options: HandleOptions,
		handler: RequestHandler<Req, Res>
	) -> (),
	HandleClientEvent: <T>(spec: NetworkSchema.ClientEventSpec<T>, handler: (player: Player, payload: T) -> ()) -> (),
	SendProfileReady: (player: Player) -> (),
	SendProfilePatch: (player: Player, patch: Types.ProfilePatch) -> (),
	SendSessionUpdate: (player: Player, view: Types.SessionView) -> (),
	SendBattleStart: (player: Player, packet: Types.BattleStartPacket) -> (),
	SendCombatTick: (player: Player, packet: Types.CombatTickPacket) -> (),
	Notify: (player: Player, level: Types.NotifyLevel, key: string, text: string) -> (),
	SendRewardPopup: (player: Player, popup: Types.RewardPopup) -> (),
	SendBadgeAwarded: (player: Player, payload: NetworkSchema.BadgeAwardedPayload) -> (),
}

export type ComplianceServiceApi = {
	Init: () -> (),
	Start: () -> (),
	-- Enquanto não resolvida, Resolved = false e tudo é tratado como restrito.
	GetPolicy: (player: Player) -> Types.PolicyView,
	CanUseCurrencyForGacha: (player: Player, currency: Types.SummonCurrency) -> boolean,
	CanTradePaidItems: (player: Player) -> boolean,
}

-- [WAVE 4A] Rascunho de correio entregue por EconomyService.DeliverMail.
export type MailDraft = {
	Subject: string,
	Body: string,
	Reward: Types.RewardBundle,
	Attachments: Types.MailAttachments?, -- instâncias inteiras (clonadas e validadas; Uids são reatribuídos no resgate)
	ExpiresInSeconds: number?, -- nil = GameConstants.Mailbox.DefaultExpirySeconds
}

export type EconomyServiceApi = {
	Init: () -> (),
	Start: () -> (),
	GetBalance: (player: Player, currency: Types.CurrencyId) -> number,
	CanAfford: (player: Player, costs: { Types.CurrencyCost }) -> boolean,
	-- Tudo-ou-nada; false sem alterar nada se faltar saldo. Chamar DENTRO do lock.
	TrySpend: (player: Player, costs: { Types.CurrencyCost }, reason: string) -> boolean,
	-- Concede moedas, XP de conta (com level-up), heróis/pets e títulos. Chamar DENTRO do lock.
	-- PremiumGems nunca entra por aqui: use CreditPremiumGems.
	Grant: (player: Player, bundle: Types.RewardBundle, options: GrantOptions) -> GrantResult,
	-- Ponto ÚNICO de criação de unidades: aplica regras de Soulbound/IsPaidOrigin, atualiza
	-- o Index e dispara GameEvents.UnitAcquired. Retorna o Uid. Chamar DENTRO do lock.
	CreateUnit: (player: Player, kind: UnitKind, defId: string, options: UnitOptions) -> string,
	-- Remove unidades (venda/merge). Falha inteira se alguma estiver Locked, no time ou inexistente.
	RemoveUnits: (player: Player, uids: { string }) -> boolean,
	-- ÚNICO caminho de crédito de PremiumGems. Chamadores permitidos:
	--   MonetizationService: "Purchase" (ProcessReceipt, referenceId = PurchaseId) e
	--                        "VipDaily" (referenceId = dia UTC);
	--   EconomyService.Grant: "VipBonus" (+25% do VIP sobre BoundGems ganhas, referenceId = Reason). Valida inteiro > 0, respeita MaxBalance, faz PushSection
	-- "Currencies" e registra auditoria. Retorna false sem alterar nada se inválido. DENTRO do lock.
	CreditPremiumGems: (
		player: Player,
		amount: number,
		origin: Types.PremiumGemsOrigin,
		referenceId: string
	) -> boolean,
	GetFriendBonus: (player: Player) -> number,
	-- Diminishing returns (anti auto-farm) + boosts sobre a recompensa repetível de um estágio.
	ApplyStageModifiers: (player: Player, stage: Types.StageDef, bundle: Types.RewardBundle) -> Types.RewardBundle,
	PreviewOffline: (player: Player) -> Types.OfflinePreview?,
	-- Recalcula a taxa offline a partir do Power atual (chamado no logout e ao trocar o time).
	SetOfflineRate: (player: Player, goldPerSecond: number, xpPerSecond: number) -> (),
	-- [WAVE 4A] Entrega correio ao destinatário (online neste servidor, offline ou em outro servidor). PODE YIELDAR
	-- (DataStore) quando o destinatário não está carregado aqui; seguro chamar dentro do lock de OUTRO jogador.
	-- Retorna (true, nil) = gravado na caixa do jogador; (true, "Queued") = caixa de entrada pendente cross-server
	-- (drenada no login e a cada ~60 s); (true, "MailboxFull") = caixa cheia, entrega fica pendente (nada se perde);
	-- (false, motivo) = rascunho inválido ("InvalidDraft") ou armazenamento indisponível ("Unavailable"/"InboxFull").
	DeliverMail: (userId: number, draft: MailDraft) -> (boolean, string?),
	-- Idempotente por deliveryId (sempre via caixa pendente; online, drena na hora). Pode yieldar.
	DeliverMailWithId: (userId: number, draft: MailDraft, deliveryId: string) -> (boolean, string?),
}

export type MonetizationServiceApi = {
	Init: () -> (),
	Start: () -> (),
	OwnsGamepass: (player: Player, key: Types.GamepassKey) -> boolean,
	IsVip: (player: Player) -> boolean,
	GetMaxBattleSpeed: (player: Player) -> number,
	GetHeroCapacity: (player: Player) -> number,
	GetPetCapacity: (player: Player) -> number,
}

export type AntiAbuseServiceApi = {
	Init: () -> (),
	Start: () -> (),
	-- Ação validada pelo servidor (credita tempo ativo e alimenta a telemetria de intervalos).
	RecordVerifiedAction: (player: Player, action: string, options: { Auto: boolean? }?) -> (),
	-- Tentativa em estado inválido (sinal de risco; nunca pune sozinho).
	RecordInvalidState: (player: Player, reason: string) -> (),
	IsThrottled: (player: Player) -> boolean,
	IsTradeUnlocked: (player: Player) -> boolean,
	GetTrustScore: (player: Player) -> number,
}

export type PrivateServerServiceApi = {
	Init: () -> (),
	Start: () -> (),
	IsPrivateServer: () -> boolean,
	GetView: (player: Player) -> Types.PrivateServerView,
	IsTrainingDummyEnabled: () -> boolean,
}

-- =====================================================================
-- Agente 3 — Systems consumidos por outros Systems
-- =====================================================================

export type TeamServiceApi = {
	Init: () -> (),
	Start: () -> (),
	GetTeamPower: (player: Player) -> number,
	-- Unidades válidas e montadas para o CombatEngine (stats finais com Team-Ups, Pet e Index).
	HasValidTeam: (player: Player) -> boolean,
}

return {}
