--!strict
--[[
	GameEvents.luau — Barramento de eventos do servidor (Fase 1, Orquestrador).

	Desacopla os Systems: Quests, Badges e Index escutam, e o dono da ação dispara.
	Regra: o serviço que executa a ação atualiza ProfileData.Stats ANTES de disparar o evento.
	Todos os sinais são do servidor; nada aqui é replicado.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local ServiceTypes = require("./ServiceTypes")

type Signal<T...> = Signal.Signal<T...>

export type SummonCompletedEvent = {
	BannerId: string,
	Count: number,
	Kind: Types.BannerKind,
	PaidWithPremium: boolean,
}

export type HeroLeveledEvent = {
	Uid: string,
	HeroId: string,
	Levels: number,
	NewLevel: number,
}

export type HeroAwakenedEvent = {
	Uid: string,
	HeroId: string,
	AwakeningId: string,
}

local GameEvents = {
	-- DataService (Agente 1)
	ProfileLoaded = Signal.new() :: Signal<Player, Types.ProfileData>,
	ProfileReleasing = Signal.new() :: Signal<Player, Types.ProfileData>,

	-- EconomyService (Agente 1)
	UnitAcquired = Signal.new() :: Signal<Player, ServiceTypes.UnitAcquiredEvent>,
	CurrencySpent = Signal.new() :: Signal<Player, Types.CurrencyId, number>,
	AccountLevelChanged = Signal.new() :: Signal<Player, number, number>, -- antigo, novo
	OfflineCollected = Signal.new() :: Signal<Player, number>, -- segundos
	FriendsChanged = Signal.new() :: Signal<Player, number>, -- amigos no servidor

	-- GachaService (Agente 3)
	SummonCompleted = Signal.new() :: Signal<Player, SummonCompletedEvent>,

	-- ModeManagerService (Agente 3)
	BattleEnded = Signal.new() :: Signal<Player, ServiceTypes.BattleResult>,

	-- ProgressionService (Agente 3)
	HeroLeveled = Signal.new() :: Signal<Player, HeroLeveledEvent>,
	HeroAwakened = Signal.new() :: Signal<Player, HeroAwakenedEvent>,

	-- TeamService (Agente 3)
	TeamChanged = Signal.new() :: Signal<Player>,

	-- QuestService (Agente 3)
	LoginClaimed = Signal.new() :: Signal<Player, number>, -- dias consecutivos
	QuestClaimed = Signal.new() :: Signal<Player, string>,

	-- BadgeAwardService (Agente 3)
	BadgeAwarded = Signal.new() :: Signal<Player, string>,

	-- CodeService (Agente 2)
	CodeRedeemed = Signal.new() :: Signal<Player, string>,
}

return table.freeze(GameEvents)
