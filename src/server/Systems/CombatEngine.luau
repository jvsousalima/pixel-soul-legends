--!strict
--[[
	CombatEngine.luau — Simulador de combate determinístico, fixed tick, server-authoritative (Agente 3A).

	Regras de projeto:
	- UM único loop central a GameConstants.Combat.TickSeconds (5 Hz) para TODAS as batalhas. A velocidade
	  2x/3x executa 2/3 passos de simulação por tick (nunca aumenta a frequência).
	- Replicação só por deltas: a cada tick, um CombatTickPacket com os eventos do tick (máx.
	  MaxEventsPerPacket; o excedente vai no pacote seguinte). Nunca a tabela de combate inteira.
	- `Random.new(seed)` por batalha: mesma seed + mesmos pedidos de Ultimate = mesmo resultado.
	- Quem decide recompensa é o ModeManagerService: o engine só simula e avisa o término
	  (BattleFinished). O ModeManager então chama FinalizeBattle(battleId, reward, stars?), que envia o
	  evento BattleEnd (com a recompensa) e remove a batalha. Sem Finalize em ENDED_GRACE_SECONDS, o
	  engine finaliza sozinho com recompensa vazia (nunca vaza batalha).

	Semântica dos efeitos (ver CombatMath.Tuning):
	- Burn: Magnitude * ATK do aplicador a cada StatusIntervalTicks. Poison: Magnitude * MaxHp do alvo
	  (x BossPoisonFactor em chefes). Regen: cura Magnitude * ATK do aplicador. Shield: absorve
	  Magnitude * ATK * ShieldAttackScale. AttackUp/Down, DefenseUp/Down, SpeedUp: +-Magnitude.
	- Stun/Freeze: não age. Silence: não usa Ultimate. Controle contra chefe dura metade.
	- Passivas dos heróis viram status permanentes no início da batalha.
	- Interrupt: Ultimate MANUAL (RequestUltimate) com CanInterrupt, lançada com um chefe carregando o
	  Telegraph, cancela o ataque, atordoa o chefe e dá +InterruptDamageBonus de dano naquela Ultimate.
	- Efeitos benéficos (AttackUp, DefenseUp, SpeedUp, Regen, Shield) numa habilidade de alvo HOSTIL recaem
	  sobre a equipe de quem usou (ex.: "Adaptive Eight-Edge": dano nos inimigos e reforço nos aliados).
	- Passivas de Gear (ETAPA 2, CombatantSetup.GearEffects; sem Gear nada muda e o RNG não é consumido a mais):
	  Revive (1x por batalha, volta com Value x HP máx., evento Heal), BurnAoe (a cada StatusIntervalTicks passos,
	  Value x ATK em todos os inimigos vivos, evento StatusTick/Burn), StartShield (Shield de Value x HP máx. no
	  início), Lifesteal (cura Value x dano causado, evento Heal), CritSurge (+Value de CritChance) e SpeedAura
	  (+Value de Speed para todos os heróis enquanto o portador vive).
	- Ultimate Combinada (Duo, Fase 3.5): ver DuoCatalog. Se o slot pedido tem uma dupla pronta, o SERVIDOR
	  solta a combinada (um único evento DuoUltimate): consome a energia dos dois, cada parceiro golpeia
	  com o próprio ATK, os efeitos extras entram uma vez (pelo acionador) e só a combinada MANUAL com
	  CanInterrupt interrompe o telegraph do chefe. No Auto a combinada tem prioridade sobre as solo
	  (GameConstants.Duo.AutoPrefersDuo), dispara com Manual=false e NÃO interrompe.
- Shield Break (Wave 2): Ultimate/combinada MANUAL com CanInterrupt contra um chefe com Shield ativo quebra o
  escudo (evento StatusExpired/Shield), conta como Interrupt e dá o mesmo bônus de dano.

GANCHOS GENÉRICOS (Wave 2: Raid Co-op e, a seguir, Infinito / World Boss / PvP). Nenhum altera batalhas que não
os usam (ModeManagerService/Story continuam idênticos):
  (a) BattleParams.External.OnAllyDamage(battleId, damage): dano EFETIVO (HP, depois do escudo, sem overkill) que os
      aliados causaram a inimigos, acumulado e entregue UMA vez por passo de simulação (e antes do fim da
      batalha). Serve para HP compartilhado (Raid/World Boss). Roda dentro do loop do engine: nunca dá yield.
  (b) CombatEngine.Conclude(battleId, victory, reason): encerra de fora uma batalha EM ANDAMENTO com o resultado
      pedido (Victory/Defeat/Timeout...). Dispara o mesmo fim de batalha (External.OnFinished, ou o sinal global
      BattleFinished se não houver External) e o dono ainda precisa chamar FinalizeBattle. Com External, o
      BattleFinished global NÃO dispara (o ModeManagerService ignora a batalha). false se não está Running.
  (c) Override do chefe: o chamador monta o CombatantSetup do chefe com os Stats finais (HP/ATK/Speed). Depois da
      criação: CombatEngine.SetBossPhase(battleId, { AttackBonus, SpeedBonus, BossTuning }) (Fase 2: AttackUp e
      SpeedUp permanentes, visíveis como StatusApplied; Interrupt mais valioso), CombatEngine.ApplyExternalBossDamage
      (dano de outros jogadores no HP local do chefe, evento StatusTick/Burn) e BattleParams.BossTuning / MaxTicks
      (janela do Telegraph em ticks reais, bônus extra de Interrupt e de Interrupt por Ultimate Combinada, teto
      de ticks da batalha).
  (e) Ondas sem fim (Modo Infinito): External.NextWave(battleId, clearedWave) devolve a próxima onda (ou nil = Victory) e
      BattleParams.WaveRecoverFraction cura os heróis vivos a cada onda. Sem NextWave nada muda.
  (d) Times inimigos de heróis (PvP 4v4): Waves[1] pode ser um time arbitrário de até 4 CombatantSetup Kind "Hero"
      (de TeamService.BuildCombatants: Stats finais, GearEffects, Team-Ups e Crest já embutidos). O lado inimigo
      age sempre em Auto (Ultimates solo e Combinadas/Duo, passivas e efeitos de Gear). O PvP define as regras de
      fim via CombatEngine.Conclude / External.OnFinished. Não inclua Pet no time inimigo.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local DuoCatalog = require("@game/ReplicatedStorage/Shared/Constants/DuoCatalog")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local ServiceTypes = require("../ServiceTypes")
local NetworkService = require("../Core/NetworkService") :: ServiceTypes.NetworkServiceApi
local DataService = require("../Core/DataService") :: ServiceTypes.DataServiceApi
local MonetizationService = require("../Core/MonetizationService") :: ServiceTypes.MonetizationServiceApi

type CombatantSetup = CombatMath.CombatantSetup
type CombatEvent = Types.CombatEvent
type StatusEffectId = Types.StatusEffectId
type SkillDef = Types.SkillDef
type StatusApplication = Types.StatusApplication
type TargetRule = Types.TargetRule
type DuoUltimateDef = Types.DuoUltimateDef

-- Ganchos (a)/(b): um dono externo (Raid, World Boss, PvP...) recebe o fim da batalha e o dano dos aliados.
export type ExternalHooks = {
	-- Fim da batalha (substitui o sinal global BattleFinished). O dono precisa chamar FinalizeBattle.
	OnFinished: (summary: BattleSummary) -> (),
	-- Dano efetivo causado a inimigos pelos aliados desde a última chamada (nunca dá yield).
	OnAllyDamage: ((battleId: string, damage: number) -> ())?,
	-- Ondas sem fim (Modo Infinito): chamado quando a onda `clearedWave` (índice 1-based desta batalha) foi vencida.
	-- Retorna os inimigos da próxima onda (a batalha continua) ou nil para encerrar com Victory. Nunca dá yield.
	NextWave: ((battleId: string, clearedWave: number) -> { CombatantSetup }?)?,
}

-- Gancho (c): ajustes de chefe/Interrupt. Campos nil = valor padrão de GameConstants.Combat.
export type BossTuning = {
	TelegraphWindowTicks: number?, -- ticks REAIS (1x) de janela do Telegraph
	InterruptBonusExtra: number?, -- somado a InterruptDamageBonus
	DuoInterruptBonusExtra: number?, -- somado só quando o Interrupt vem de uma Ultimate Combinada manual
	-- Poison contra CHEFE usa min(HP máx., PoisonHpCap) como base: sem teto, o veneno (% do HP máx.) dissolveria
	-- chefes de milhões de HP (Raid/World Boss) em segundos.
	PoisonHpCap: number?,
}

export type BossPhaseTuning = {
	AttackBonus: number, -- fração de ATK (AttackUp permanente nos chefes vivos)
	SpeedBonus: number, -- fração de Speed (SpeedUp permanente nos chefes vivos)
	BossTuning: BossTuning?, -- mescla sobre o BossTuning atual (campos nil mantêm o valor)
}

export type BattleParams = {
	StageId: string,
	ArenaThemeId: string,
	-- Heróis (Slot 1..4) e, opcionalmente, o pet (Slot 5, Kind "Pet").
	Allies: { CombatantSetup },
	-- Um array de combatentes por onda (até MaxEnemiesPerWave cada). Os slots são atribuídos aqui.
	Waves: { { CombatantSetup } },
	Speed: number,
	AutoBattle: boolean,
	-- Treino: sem derrota por tempo e HP dos inimigos restaurado a cada DummyResetTicks (0 = nunca).
	IsEndless: boolean,
	DummyResetTicks: number,
	Seed: number?,
	-- [Wave 2] Opcionais; ausentes = comportamento da campanha.
	External: ExternalHooks?,
	MaxTicks: number?, -- teto de ticks (nil = GameConstants.Combat.MaxTicksPerBattle)
	BossTuning: BossTuning?,
	-- Fração do HP máx. que cada herói VIVO recupera a cada nova onda (Modo Infinito; nil = 0, como a campanha).
	WaveRecoverFraction: number?,
}

export type BattleSummary = {
	BattleId: string,
	Player: Player,
	StageId: string,
	Victory: boolean,
	Stars: number,
	UltimatesUsed: number,
	InterruptsLanded: number,
	DurationTicks: number,
	WavesCleared: number,
	Reason: string, -- "Victory" | "Defeat" | "Timeout"
}

export type UltimateRequestResult = "Queued" | "NoBattle" | "InvalidSlot" | "NoEnergy" | "Blocked" | "Duplicate"

type Status = {
	Effect: StatusEffectId,
	TicksLeft: number,
	Magnitude: number,
	SourceAttack: number,
	Pool: number, -- só Shield
	Elapsed: number,
}

type Unit = {
	Slot: number,
	IsAlly: boolean,
	Targetable: boolean,
	Setup: CombatantSetup,
	Hp: number,
	MaxHp: number,
	Energy: number,
	Alive: boolean,
	Meter: number,
	Cooldown: number,
	ChargeLeft: number, -- ticks REAIS do loop central (não passos de simulação) até o Telegraph disparar
	EnergyDirty: boolean,
	Statuses: { [StatusEffectId]: Status },
	-- Passivas de Gear resolvidas (0 = sem a passiva).
	ReviveValue: number,
	ReviveUsed: boolean,
	BurnValue: number,
	ShieldValue: number,
	LifestealValue: number,
	CritBonus: number,
	SpeedAuraValue: number,
}

-- Pedido manual enfileirado. PartnerSlot ~= nil: a dupla estava pronta e o parceiro fica reservado.
type ManualRequest = {
	Slot: number,
	PartnerSlot: number?,
}

type Battle = {
	Id: string,
	Player: Player,
	Params: BattleParams,
	Units: { [number]: Unit },
	Heroes: { Unit },
	Enemies: { Unit },
	Pet: Unit?,
	Rng: Random,
	Tick: number,
	StartDelay: number,
	Wave: number,
	TotalWaves: number,
	WaveTransition: number,
	Speed: number,
	Auto: boolean,
	SeenSettingSpeed: number,
	SeenSettingAuto: boolean,
	-- true no 1º passo de cada tick real: a carga de Telegraph decrementa só uma vez por tick.
	ChargeTickPending: boolean,
	Events: { CombatEvent },
	EventsSent: number,
	ManualQueue: { ManualRequest },
	-- Algum herói tem BurnAoe / SpeedAura (evita varrer a equipe à toa em batalhas sem Gear).
	HasGearBurn: boolean,
	HasSpeedAura: boolean,
	UltimatesUsed: number,
	InterruptsLanded: number,
	HeroDeaths: number,
	-- [Wave 2] Ganchos: dano de aliados pendente, teto de ticks e ajustes de chefe.
	AllyDamagePending: number,
	MaxTicks: number,
	TelegraphWindowTicks: number,
	InterruptBonusExtra: number,
	DuoInterruptBonusExtra: number,
	PoisonHpCap: number,
	State: "Running" | "Ended",
	Victory: boolean,
	Reason: string,
	EndedClock: number,
	StartPacket: Types.BattleStartPacket,
}

-- Passos entre uma onda limpa e a próxima (1 s em 1x).
local WAVE_TRANSITION_STEPS = 5
-- Passos de atordoamento num chefe interrompido (antes da redução de controle de chefe).
local INTERRUPT_STUN_STEPS = 24 -- [Fase 4] 16 -> 24
-- Passos de espera (em segundos reais) para o ModeManager finalizar uma batalha encerrada.
local ENDED_GRACE_SECONDS = 10
-- Passos iniciais sem simulação: dá tempo de o BattleStart chegar ao cliente antes do primeiro evento.
local START_DELAY_STEPS = 4
-- Pacotes extras por tick quando há muito atraso de eventos (teto de banda).
local MAX_PACKETS_PER_TICK = 3
local BACKLOG_EXTRA_PACKET_THRESHOLD = GameConstants.Combat.MaxEventsPerPacket * 2

local HERO_SLOTS = GameConstants.Team.HeroSlots
local PET_SLOT = GameConstants.Team.PetSlotIndex
local FIRST_ENEMY_SLOT = GameConstants.Team.FirstEnemySlot
local COMBAT = GameConstants.Combat

local STUN: StatusEffectId = "Stun"
local FREEZE: StatusEffectId = "Freeze"
local SILENCE: StatusEffectId = "Silence"
local SHIELD: StatusEffectId = "Shield"

local STATUS_ORDER: { StatusEffectId } = {
	"Burn",
	"Poison",
	"Freeze",
	"Stun",
	"Silence",
	"Shield",
	"Regen",
	"AttackUp",
	"AttackDown",
	"DefenseUp",
	"DefenseDown",
	"SpeedUp",
}

local ENEMY_RULES: { [TargetRule]: boolean } = {
	FrontEnemy = true,
	LowestHpEnemy = true,
	RandomEnemy = true,
	AllEnemies = true,
}

-- Efeitos que beneficiam quem os recebe: em habilidades de alvo hostil, recaem sobre a equipe do usuário.
local SUPPORTIVE_EFFECTS: { [StatusEffectId]: boolean } = {
	AttackUp = true,
	DefenseUp = true,
	SpeedUp = true,
	Regen = true,
	Shield = true,
}

local CONTROL_EFFECTS: { [StatusEffectId]: boolean } = {
	Stun = true,
	Freeze = true,
	Silence = true,
}

local battles: { [string]: Battle } = {}
local battleOfPlayer: { [Player]: Battle } = {}
local activeCount = 0
local battleCounter = 0
local loopRunning = false
local started = false

local CombatEngine = {}

CombatEngine.BattleFinished = Signal.new() :: Signal.Signal<BattleSummary>
-- Disparado quando uma batalha some por Stop/erro/saída do jogador (reason). Não dispara no Finalize normal.
CombatEngine.BattleStopped = Signal.new() :: Signal.Signal<Player, string, string>

-- =====================================================================
-- Utilidades
-- =====================================================================

local function clamp(value: number, min: number, max: number): number
	if value < min then
		return min
	end
	if value > max then
		return max
	end
	return value
end

local function emit(battle: Battle, event: CombatEvent)
	table.insert(battle.Events, event)
end

local function snapshot(unit: Unit): Types.CombatantSnapshot
	local setup = unit.Setup
	return {
		Slot = unit.Slot,
		DefId = setup.DefId,
		Element = setup.Element,
		Rarity = setup.Rarity,
		Role = setup.Role,
		IsBoss = setup.IsBoss,
		IsAwakened = setup.IsAwakened,
		IsShiny = setup.IsShiny,
		Level = setup.Level,
		Hp = math.ceil(unit.Hp),
		MaxHp = math.ceil(unit.MaxHp),
		Energy = unit.Energy,
		MaxEnergy = COMBAT.MaxEnergy,
	}
end

local function newUnit(setup: CombatantSetup, slot: number, isAlly: boolean, targetable: boolean): Unit
	local unit: Unit = {
		Slot = slot,
		IsAlly = isAlly,
		Targetable = targetable,
		Setup = setup,
		Hp = setup.Stats.MaxHp,
		MaxHp = setup.Stats.MaxHp,
		Energy = 0,
		Alive = true,
		Meter = 0,
		Cooldown = 0,
		ChargeLeft = 0,
		EnergyDirty = false,
		Statuses = {},
		ReviveValue = 0,
		ReviveUsed = false,
		BurnValue = 0,
		ShieldValue = 0,
		LifestealValue = 0,
		CritBonus = 0,
		SpeedAuraValue = 0,
	}
	local gearEffects = setup.GearEffects
	if gearEffects ~= nil and setup.Kind == "Hero" then
		for _, effect in gearEffects do
			if effect.Kind == "Revive" then
				unit.ReviveValue = effect.Value
			elseif effect.Kind == "BurnAoe" then
				unit.BurnValue = effect.Value
			elseif effect.Kind == "StartShield" then
				unit.ShieldValue = effect.Value
			elseif effect.Kind == "Lifesteal" then
				unit.LifestealValue = effect.Value
			elseif effect.Kind == "CritSurge" then
				unit.CritBonus = effect.Value
			else
				unit.SpeedAuraValue = effect.Value
			end
		end
	end
	local telegraph = setup.Telegraph
	if telegraph ~= nil then
		unit.Cooldown = telegraph.CooldownTicks // 2
	end
	if setup.Kind == "Pet" then
		unit.Cooldown = setup.Basic.CooldownTicks // 2
	end
	return unit
end

local function statMultiplier(unit: Unit, up: StatusEffectId, down: StatusEffectId?): number
	local multiplier = 1
	local upStatus = unit.Statuses[up]
	if upStatus ~= nil then
		multiplier += upStatus.Magnitude
	end
	if down ~= nil then
		local downStatus = unit.Statuses[down]
		if downStatus ~= nil then
			multiplier -= downStatus.Magnitude
		end
	end
	return math.max(0.1, multiplier)
end

local function effectiveAttack(unit: Unit): number
	return unit.Setup.Stats.Attack * statMultiplier(unit, "AttackUp", "AttackDown")
end

local function effectiveDefense(unit: Unit): number
	return unit.Setup.Stats.Defense * statMultiplier(unit, "DefenseUp", "DefenseDown")
end

local function effectiveSpeed(unit: Unit): number
	return unit.Setup.Stats.Speed * statMultiplier(unit, "SpeedUp", nil)
end

local function canAct(unit: Unit): boolean
	return unit.Alive and unit.Statuses[STUN] == nil and unit.Statuses[FREEZE] == nil
end

local function gainEnergy(unit: Unit, amount: number)
	if not unit.Alive or unit.Setup.Kind == "Pet" then
		return
	end
	local newEnergy = math.min(COMBAT.MaxEnergy, unit.Energy + amount)
	if newEnergy ~= unit.Energy then
		unit.Energy = newEnergy
		unit.EnergyDirty = true
	end
end

local function livingOf(list: { Unit }): { Unit }
	local result: { Unit } = {}
	for _, unit in list do
		if unit.Alive and unit.Targetable then
			table.insert(result, unit)
		end
	end
	return result
end

-- =====================================================================
-- Alvos
-- =====================================================================

local function resolveTargets(battle: Battle, actor: Unit, rule: TargetRule): { Unit }
	if rule == "Self" then
		return { actor }
	end
	local foes = livingOf(if actor.IsAlly then battle.Enemies else battle.Heroes)
	local friends = livingOf(if actor.IsAlly then battle.Heroes else battle.Enemies)
	if rule == "FrontEnemy" then
		local first = foes[1]
		return if first ~= nil then { first } else {}
	elseif rule == "AllEnemies" then
		return foes
	elseif rule == "RandomEnemy" then
		if #foes == 0 then
			return {}
		end
		return { foes[battle.Rng:NextInteger(1, #foes)] }
	elseif rule == "LowestHpEnemy" then
		local best: Unit? = nil
		for _, unit in foes do
			if best == nil or unit.Hp < best.Hp then
				best = unit
			end
		end
		return if best ~= nil then { best } else {}
	elseif rule == "AllAllies" then
		return friends
	else -- LowestHpAlly
		local best: Unit? = nil
		for _, unit in friends do
			if best == nil or unit.Hp / unit.MaxHp < best.Hp / best.MaxHp then
				best = unit
			end
		end
		return if best ~= nil then { best } else {}
	end
end

local function slotsOf(units: { Unit }): { number }
	local slots: { number } = {}
	for _, unit in units do
		table.insert(slots, unit.Slot)
	end
	return slots
end

-- =====================================================================
-- Dano, cura e status
-- =====================================================================

local function killUnit(battle: Battle, unit: Unit)
	if not unit.Alive then
		return
	end
	unit.Alive = false
	unit.Hp = 0
	unit.ChargeLeft = 0
	unit.Statuses = {}
	if unit.IsAlly and unit.Setup.Kind == "Hero" then
		battle.HeroDeaths += 1
	end
	emit(battle, { Kind = "Death", Slot = unit.Slot })
end

-- Aplica dano já calculado (escudo primeiro). Retorna o dano que de fato atingiu o HP.
-- NÃO mata: quem chama emite o evento do golpe e depois chama settleDeath, para o cliente receber
-- sempre o golpe antes do evento Death.
local function inflict(battle: Battle, target: Unit, amount: number): number
	local remaining = amount
	local shield = target.Statuses[SHIELD]
	if shield ~= nil then
		local absorbed = math.min(shield.Pool, remaining)
		shield.Pool -= absorbed
		remaining -= absorbed
		if shield.Pool <= 0 then
			target.Statuses[SHIELD] = nil
			emit(battle, { Kind = "StatusExpired", Target = target.Slot, Effect = "Shield" })
		end
	end
	if not target.IsAlly then
		battle.AllyDamagePending += math.max(0, math.min(remaining, target.Hp))
	end
	target.Hp -= remaining
	return remaining
end

local function settleDeath(battle: Battle, target: Unit)
	if target.Hp > 0 then
		return
	end
	-- Gear Revive: uma vez por batalha o herói volta com Value x HP máx. (o evento Heal repõe a barra no cliente).
	if target.ReviveValue > 0 and not target.ReviveUsed and target.Alive then
		target.ReviveUsed = true
		local restored = math.min(target.MaxHp, math.max(1, math.ceil(target.MaxHp * target.ReviveValue)))
		target.Hp = restored
		emit(battle, { Kind = "Heal", Source = target.Slot, Target = target.Slot, Amount = math.floor(restored) })
		return
	end
	killUnit(battle, target)
end

local function dealDamage(battle: Battle, source: Unit, target: Unit, power: number, bonus: number)
	local effectiveness = CombatMath.ElementMultiplier(source.Setup.Element, target.Setup.Element)
	local isCrit = CombatMath.RollCrit(battle.Rng, source.Setup.Stats.CritChance + source.CritBonus)
	local damage = CombatMath.ComputeDamage(
		effectiveAttack(source),
		power,
		effectiveDefense(target),
		effectiveness,
		isCrit,
		source.Setup.Stats.CritDamage,
		bonus
	)
	local dealt = inflict(battle, target, damage)
	emit(battle, {
		Kind = "Attack",
		Source = source.Slot,
		Target = target.Slot,
		Damage = dealt,
		IsCrit = isCrit,
		Effectiveness = effectiveness,
	})
	-- Gear Lifesteal: o portador recupera parte do dano que de fato atingiu o HP.
	if source.LifestealValue > 0 and source.Alive and dealt > 0 then
		local healed = math.min(math.floor(dealt * source.LifestealValue), math.floor(source.MaxHp - source.Hp))
		if healed > 0 then
			source.Hp += healed
			emit(battle, { Kind = "Heal", Source = source.Slot, Target = source.Slot, Amount = healed })
		end
	end
	settleDeath(battle, target)
	if target.Alive then
		gainEnergy(target, COMBAT.EnergyOnHitTaken)
	end
end

local function healUnit(battle: Battle, source: Unit, target: Unit, multiplier: number)
	if not target.Alive then
		return
	end
	local amount = math.floor(multiplier * effectiveAttack(source))
	local healed = math.min(amount, math.floor(target.MaxHp - target.Hp))
	if healed > 0 then
		target.Hp += healed
		emit(battle, { Kind = "Heal", Source = source.Slot, Target = target.Slot, Amount = healed })
	end
end

local function applyStatus(
	battle: Battle,
	source: Unit,
	target: Unit,
	effect: StatusApplication,
	forcedDuration: number?
)
	if not target.Alive then
		return
	end
	local duration = forcedDuration or effect.DurationTicks
	if CONTROL_EFFECTS[effect.Effect] and target.Setup.IsBoss then
		duration = math.max(1, math.floor(duration * CombatMath.Tuning.BossControlDurationFactor))
	end
	duration = math.max(1, duration)
	local pool = 0
	if effect.Effect == "Shield" then
		pool = effect.Magnitude * effectiveAttack(source) * CombatMath.Tuning.ShieldAttackScale
	end
	local existing = target.Statuses[effect.Effect]
	if existing ~= nil then
		existing.TicksLeft = math.max(existing.TicksLeft, duration)
		if effect.Magnitude >= existing.Magnitude then
			existing.Magnitude = effect.Magnitude
			existing.SourceAttack = effectiveAttack(source)
		end
		existing.Pool = math.max(existing.Pool, pool)
	else
		target.Statuses[effect.Effect] = {
			Effect = effect.Effect,
			TicksLeft = duration,
			Magnitude = effect.Magnitude,
			SourceAttack = effectiveAttack(source),
			Pool = pool,
			Elapsed = 0,
		}
	end
	emit(battle, { Kind = "StatusApplied", Target = target.Slot, Effect = effect.Effect, DurationTicks = duration })
end

-- Executa uma habilidade. `bonus` multiplica o dano (Interrupt).
local function useSkill(battle: Battle, actor: Unit, skill: SkillDef, bonus: number): { Unit }
	local targets = resolveTargets(battle, actor, skill.Target)
	if #targets == 0 then
		return targets
	end
	local hostile = ENEMY_RULES[skill.Target] == true
	if hostile and skill.PowerMultiplier > 0 then
		for _, target in targets do
			if target.Alive then
				dealDamage(battle, actor, target, skill.PowerMultiplier, bonus)
			end
		end
	end
	if skill.HealMultiplier > 0 then
		if hostile then
			healUnit(battle, actor, actor, skill.HealMultiplier)
		else
			for _, target in targets do
				healUnit(battle, actor, target, skill.HealMultiplier)
			end
		end
	end
	local allies: { Unit }? = nil
	for _, effect in skill.Effects do
		local recipients = targets
		if hostile and SUPPORTIVE_EFFECTS[effect.Effect] == true then
			if allies == nil then
				allies = resolveTargets(battle, actor, "AllAllies")
			end
			recipients = allies :: { Unit }
		end
		for _, target in recipients do
			if target.Alive and (effect.Chance >= 1 or battle.Rng:NextNumber() < effect.Chance) then
				applyStatus(battle, actor, target, effect, nil)
			end
		end
	end
	return targets
end

-- =====================================================================
-- Ultimates, Telegraph e Interrupt
-- =====================================================================

-- Cancela o Telegraph de todo chefe carregando (atordoa, conta o Interrupt e emite `Interrupted`).
-- Retorna o multiplicador de dano do golpe que interrompeu (1 se nada estava carregando).
local function landInterrupt(battle: Battle, unit: Unit, viaDuo: boolean): number
	local bonus = 1
	local interruptBonus = 1 + COMBAT.InterruptDamageBonus + battle.InterruptBonusExtra
	if viaDuo then
		interruptBonus += battle.DuoInterruptBonusExtra
	end
	for _, enemy in battle.Enemies do
		if enemy.Alive and enemy.ChargeLeft > 0 then
			enemy.ChargeLeft = 0
			local telegraph = enemy.Setup.Telegraph
			if telegraph ~= nil then
				enemy.Cooldown = telegraph.CooldownTicks
			end
			battle.InterruptsLanded += 1
			bonus = interruptBonus
			emit(battle, { Kind = "Interrupted", Source = enemy.Slot, By = unit.Slot })
			applyStatus(
				battle,
				unit,
				enemy,
				{ Effect = "Stun", Chance = 1, DurationTicks = INTERRUPT_STUN_STEPS, Magnitude = 0 },
				INTERRUPT_STUN_STEPS
			)
		end
		-- Shield Break: o Interrupt manual também estoura o escudo de um chefe (Raid de Água).
		if enemy.Alive and enemy.Setup.IsBoss and enemy.Statuses[SHIELD] ~= nil then
			enemy.Statuses[SHIELD] = nil
			emit(battle, { Kind = "StatusExpired", Target = enemy.Slot, Effect = "Shield" })
			battle.InterruptsLanded += 1
			bonus = interruptBonus
		end
	end
	return bonus
end

local function castUltimate(battle: Battle, unit: Unit, skill: SkillDef, manual: boolean)
	unit.Energy = 0
	unit.EnergyDirty = true
	local preview = resolveTargets(battle, unit, skill.Target)
	if unit.IsAlly then
		battle.UltimatesUsed += 1
	end
	emit(battle, { Kind = "Ultimate", Source = unit.Slot, SkillId = skill.Id, Targets = slotsOf(preview) })

	local bonus = 1
	if manual and unit.IsAlly and skill.CanInterrupt and ENEMY_RULES[skill.Target] == true then
		bonus = landInterrupt(battle, unit, false)
	end
	useSkill(battle, unit, skill, bonus)
end

-- Habilidades sintéticas das duplas (uma vez por dupla): reaproveitam useSkill.
-- Strike = dano/cura de cada parceiro (sem efeitos); Effects = efeitos extras, aplicados uma vez.
local duoStrikeSkills: { [string]: SkillDef } = {}
local duoEffectSkills: { [string]: SkillDef } = {}

local function duoSkills(def: DuoUltimateDef): (SkillDef, SkillDef)
	local strike = duoStrikeSkills[def.Id]
	local effects = duoEffectSkills[def.Id]
	if strike == nil or effects == nil then
		local base: SkillDef = {
			Id = def.Id,
			Name = def.Name,
			Description = def.Description,
			Kind = "Ultimate",
			Target = def.Target,
			PowerMultiplier = def.PowerMultiplier,
			HealMultiplier = def.HealMultiplier,
			EnergyCost = 0,
			CooldownTicks = 0,
			Effects = {},
			CanInterrupt = def.CanInterrupt,
		}
		strike = base
		effects = {
			Id = def.Id,
			Name = def.Name,
			Description = def.Description,
			Kind = "Ultimate",
			Target = def.Target,
			PowerMultiplier = 0,
			HealMultiplier = 0,
			EnergyCost = 0,
			CooldownTicks = 0,
			Effects = def.Effects,
			CanInterrupt = false,
		}
		duoStrikeSkills[def.Id] = strike
		duoEffectSkills[def.Id] = effects
	end
	return strike :: SkillDef, effects :: SkillDef
end

-- Solta a Ultimate Combinada: UM evento DuoUltimate; energia dos dois zerada; cada parceiro golpeia com o
-- próprio ATK. Só a combinada MANUAL com CanInterrupt interrompe o chefe (GameConstants.Duo.InterruptManualOnly;
-- mesmo fluxo de castUltimate).
local function castDuo(battle: Battle, activator: Unit, partner: Unit, def: DuoUltimateDef, manual: boolean)
	activator.Energy = 0
	activator.EnergyDirty = true
	partner.Energy = 0
	partner.EnergyDirty = true
	if activator.IsAlly then
		battle.UltimatesUsed += 2
	end
	local preview = resolveTargets(battle, activator, def.Target)
	emit(battle, {
		Kind = "DuoUltimate",
		DuoId = def.Id,
		Source = activator.Slot,
		Partner = partner.Slot,
		Targets = slotsOf(preview),
		Manual = manual,
	})

	local bonus = 1
	local mayInterrupt = manual or not GameConstants.Duo.InterruptManualOnly
	if mayInterrupt and def.CanInterrupt and ENEMY_RULES[def.Target] == true then
		bonus = landInterrupt(battle, activator, manual)
	end
	local strike, extra = duoSkills(def)
	useSkill(battle, activator, strike, bonus)
	if partner.Alive then
		useSkill(battle, partner, strike, bonus)
	end
	useSkill(battle, activator, extra, 1)
end

-- Membros da equipe no formato do DuoCatalog. `CanAct` embute "pode agir e não está silenciado"
-- (Silence não existe em DuoMember) e, se `reserved` existir, exclui os slots já reservados na fila.
local function duoMembers(
	battle: Battle,
	reserved: { [number]: boolean }?,
	enemySide: boolean?
): { DuoCatalog.DuoMember }
	local members: { DuoCatalog.DuoMember } = {}
	local side: { Unit } = if enemySide == true then battle.Enemies else battle.Heroes
	for _, hero in side do
		if hero.Setup.Kind ~= "Hero" then
			continue
		end
		table.insert(members, {
			Slot = hero.Slot,
			HeroId = hero.Setup.DefId,
			Alive = hero.Alive,
			Energy = hero.Energy,
			CanAct = canAct(hero)
				and hero.Statuses[SILENCE] == nil
				and not (reserved ~= nil and reserved[hero.Slot] == true),
		})
	end
	return members
end

-- Contexto de Interrupt para DuoCatalog.Preview (mesmo cálculo no clique e no reprocessamento da fila).
local function previewContext(battle: Battle): DuoCatalog.PreviewContext
	local charging = false
	for _, enemy in battle.Enemies do
		if enemy.Alive and enemy.ChargeLeft > 0 then
			charging = true
			break
		end
	end
	local soloInterrupts: { [number]: boolean } = {}
	for _, hero in battle.Heroes do
		local ultimate = hero.Setup.Ultimate
		soloInterrupts[hero.Slot] = ultimate ~= nil and ultimate.CanInterrupt and ENEMY_RULES[ultimate.Target] == true
	end
	return { BossCharging = charging, SoloInterrupts = soloInterrupts }
end

-- O que um clique manual em `slot` dispara agora: (dupla, acionador, parceiro) ou nils (Ultimate solo).
local function previewClick(
	battle: Battle,
	slot: number,
	reserved: { [number]: boolean }?
): (DuoUltimateDef?, number?, number?)
	return DuoCatalog.Preview(slot, duoMembers(battle, reserved), previewContext(battle))
end

local function beginTelegraph(battle: Battle, unit: Unit, skill: SkillDef)
	-- Janela em TEMPO REAL: ChargeLeft conta ticks do loop central (1 decremento por tick, em qualquer
	-- velocidade). WindowTicks do evento Telegraph também são ticks reais: o cliente multiplica por
	-- GameConstants.Combat.TickSeconds para obter segundos (2 s por padrão).
	unit.ChargeLeft = battle.TelegraphWindowTicks
	emit(battle, { Kind = "Telegraph", Source = unit.Slot, SkillId = skill.Id, WindowTicks = unit.ChargeLeft })
end

local function unleashTelegraph(battle: Battle, unit: Unit, skill: SkillDef)
	local preview = resolveTargets(battle, unit, skill.Target)
	emit(battle, { Kind = "Ultimate", Source = unit.Slot, SkillId = skill.Id, Targets = slotsOf(preview) })
	useSkill(battle, unit, skill, 1)
	unit.Cooldown = skill.CooldownTicks
end

-- =====================================================================
-- Fim de batalha e ondas
-- =====================================================================

local function anyAlive(list: { Unit }): boolean
	for _, unit in list do
		if unit.Alive then
			return true
		end
	end
	return false
end

local function starsFor(deaths: number): number
	if deaths == 0 then
		return 3
	elseif deaths <= 1 then
		return 2
	end
	return 1
end

-- Entrega o dano de aliados acumulado ao dono externo (gancho a). Pode encerrar a batalha (Conclude).
local function flushAllyDamage(battle: Battle)
	local pending = battle.AllyDamagePending
	if pending <= 0 then
		return
	end
	battle.AllyDamagePending = 0
	local external = battle.Params.External
	if external == nil or external.OnAllyDamage == nil then
		return
	end
	local callback = external.OnAllyDamage :: (string, number) -> ()
	local ok, err = pcall(function(): string?
		callback(battle.Id, pending)
		return nil
	end)
	if not ok then
		warn(string.format("[CombatEngine] OnAllyDamage falhou na batalha %s: %s", battle.Id, tostring(err)))
	end
end

local function endBattle(battle: Battle, victory: boolean, reason: string)
	if battle.State ~= "Running" then
		return
	end
	flushAllyDamage(battle)
	if battle.State ~= "Running" then
		return -- o dono concluiu a batalha dentro do gancho
	end
	battle.State = "Ended"
	battle.Victory = victory
	battle.Reason = reason
	battle.EndedClock = os.clock()
	local summary: BattleSummary = {
		BattleId = battle.Id,
		Player = battle.Player,
		StageId = battle.Params.StageId,
		Victory = victory,
		Stars = if victory then starsFor(battle.HeroDeaths) else 0,
		UltimatesUsed = battle.UltimatesUsed,
		InterruptsLanded = battle.InterruptsLanded,
		DurationTicks = battle.Tick,
		WavesCleared = if victory then battle.TotalWaves else math.max(0, battle.Wave - 1),
		Reason = reason,
	}
	local external = battle.Params.External
	if external ~= nil then
		local ok, err = pcall(function(): string?
			external.OnFinished(summary)
			return nil
		end)
		if not ok then
			warn(string.format("[CombatEngine] OnFinished falhou na batalha %s: %s", battle.Id, tostring(err)))
		end
	else
		CombatEngine.BattleFinished:Fire(summary)
	end
end

local function spawnWave(battle: Battle, waveIndex: number)
	for slot = FIRST_ENEMY_SLOT, FIRST_ENEMY_SLOT + COMBAT.MaxEnemiesPerWave - 1 do
		battle.Units[slot] = nil
	end
	local enemies: { Unit } = {}
	local setups = battle.Params.Waves[waveIndex]
	for index, setup in setups do
		if index > COMBAT.MaxEnemiesPerWave then
			break
		end
		local unit = newUnit(setup, FIRST_ENEMY_SLOT + index - 1, false, true)
		battle.Units[unit.Slot] = unit
		table.insert(enemies, unit)
		if unit.BurnValue > 0 then
			battle.HasGearBurn = true
		end
		if unit.SpeedAuraValue > 0 then
			battle.HasSpeedAura = true
		end
	end
	battle.Enemies = enemies
	battle.Wave = waveIndex
end

-- [Gancho a] Ondas sem fim: pede ao dono a próxima onda (anexada a Params.Waves). false = sem mais ondas.
local function requestNextWave(battle: Battle): boolean
	local external = battle.Params.External
	if external == nil or external.NextWave == nil then
		return false
	end
	local provider = external.NextWave :: (string, number) -> { CombatantSetup }?
	local ok, setups = pcall(function(): { CombatantSetup }?
		return provider(battle.Id, battle.Wave)
	end)
	if not ok then
		warn(string.format("[CombatEngine] NextWave falhou na batalha %s: %s", battle.Id, tostring(setups)))
		return false
	end
	if setups == nil or #setups < 1 or battle.State ~= "Running" then
		return false
	end
	-- Poda a onda já vencida (os inimigos dela já viraram Units): o array não cresce sem limite em corridas longas.
	battle.Params.Waves[battle.Wave] = {}
	table.insert(battle.Params.Waves, setups)
	battle.TotalWaves = #battle.Params.Waves
	return true
end

-- Retorna true se a batalha terminou ou uma transição de onda começou (o passo deve parar).
local function checkEnd(battle: Battle): boolean
	if battle.State ~= "Running" then
		return true
	end
	if not anyAlive(battle.Heroes) then
		endBattle(battle, false, "Defeat")
		return true
	end
	if battle.WaveTransition > 0 then
		return true
	end
	if not battle.Params.IsEndless and not anyAlive(battle.Enemies) then
		if battle.Wave < battle.TotalWaves or requestNextWave(battle) then
			battle.WaveTransition = WAVE_TRANSITION_STEPS
		else
			endBattle(battle, true, "Victory")
		end
		return true
	end
	return false
end

-- =====================================================================
-- Passo de simulação
-- =====================================================================

local function tickStatuses(battle: Battle, units: { Unit })
	for _, unit in units do
		if not unit.Alive then
			continue
		end
		local expired: { StatusEffectId } = {}
		-- Ordem fixa dos status: mesma seed => mesma sequência de eventos.
		for _, effectId: StatusEffectId in STATUS_ORDER do
			local status = unit.Statuses[effectId]
			if status == nil then
				continue
			end
			status.Elapsed += 1
			if status.Elapsed % CombatMath.Tuning.StatusIntervalTicks == 0 then
				if effectId == "Burn" then
					local amount = math.max(1, math.floor(status.Magnitude * status.SourceAttack))
					local dealt = inflict(battle, unit, amount)
					emit(battle, { Kind = "StatusTick", Target = unit.Slot, Effect = effectId, Amount = dealt })
					settleDeath(battle, unit)
				elseif effectId == "Poison" then
					local factor = if unit.Setup.IsBoss then CombatMath.Tuning.BossPoisonFactor else 1
					local hpBasis = if unit.Setup.IsBoss then math.min(unit.MaxHp, battle.PoisonHpCap) else unit.MaxHp
					local amount = math.max(1, math.floor(status.Magnitude * hpBasis * factor))
					local dealt = inflict(battle, unit, amount)
					emit(battle, { Kind = "StatusTick", Target = unit.Slot, Effect = effectId, Amount = dealt })
					settleDeath(battle, unit)
				elseif effectId == "Regen" then
					local amount = math.max(1, math.floor(status.Magnitude * status.SourceAttack))
					local healed = math.min(amount, math.floor(unit.MaxHp - unit.Hp))
					if healed > 0 then
						unit.Hp += healed
						emit(battle, { Kind = "StatusTick", Target = unit.Slot, Effect = effectId, Amount = healed })
					end
				end
				if not unit.Alive then
					break
				end
			end
			status.TicksLeft -= 1
			if status.TicksLeft <= 0 then
				table.insert(expired, effectId)
			end
		end
		if unit.Alive then
			for _, effectId: StatusEffectId in expired do
				unit.Statuses[effectId] = nil
				emit(battle, { Kind = "StatusExpired", Target = unit.Slot, Effect = effectId })
			end
		end
	end
end

-- Gear BurnAoe: pulso em todos os adversários vivos a cada StatusIntervalTicks passos (sem RNG).
local function burnPulse(battle: Battle, carriers: { Unit }, victims: { Unit })
	-- Teto de EQUIPE: soma dos portadores vivos num único pulso; acima do teto BurnAoe o total é reduzido
	-- proporcionalmente (Value total <= GearEffectCaps.BurnAoe).
	local totalValue = 0
	local totalDamage = 0
	for _, hero in carriers do
		if hero.Alive and hero.BurnValue > 0 then
			totalValue += hero.BurnValue
			totalDamage += hero.BurnValue * effectiveAttack(hero)
		end
	end
	if totalValue <= 0 then
		return
	end
	local cap = CombatMath.Tuning.GearEffectCaps.BurnAoe
	if totalValue > cap then
		totalDamage *= cap / totalValue
	end
	local amount = math.max(1, math.floor(totalDamage))
	for _, victim in livingOf(victims) do
		local dealt = inflict(battle, victim, amount)
		emit(battle, { Kind = "StatusTick", Target = victim.Slot, Effect = "Burn", Amount = dealt })
		settleDeath(battle, victim)
	end
end

local function tickGearBurn(battle: Battle)
	if not battle.HasGearBurn or battle.Tick % CombatMath.Tuning.StatusIntervalTicks ~= 0 then
		return
	end
	burnPulse(battle, battle.Heroes, battle.Enemies)
	burnPulse(battle, battle.Enemies, battle.Heroes)
end

-- Gear SpeedAura: multiplicador de Speed dos heróis de cada lado (1 sem aura). Vale enquanto o portador vive.
local function speedAuraMultiplier(battle: Battle, unit: Unit): number
	if not battle.HasSpeedAura or unit.Setup.Kind ~= "Hero" then
		return 1
	end
	local bonus = 0
	local side: { Unit } = if unit.IsAlly then battle.Heroes else battle.Enemies
	for _, hero in side do
		if hero.Alive then
			bonus += hero.SpeedAuraValue
		end
	end
	return 1 + math.min(bonus, CombatMath.Tuning.GearEffectCaps.SpeedAura)
end

local function actUnit(battle: Battle, unit: Unit)
	local setup = unit.Setup
	local ultimate = setup.Ultimate
	local silenced = unit.Statuses[SILENCE] ~= nil
	if setup.Kind == "Hero" then
		-- Time inimigo de heróis (PvP) age sempre em Auto.
		local autoCast = battle.Auto or not unit.IsAlly
		if autoCast and ultimate ~= nil and unit.Energy >= ultimate.EnergyCost and not silenced then
			if GameConstants.Duo.AutoPrefersDuo then
				local duo, partnerSlot = DuoCatalog.Resolve(unit.Slot, duoMembers(battle, nil, not unit.IsAlly))
				local partner = if partnerSlot ~= nil then battle.Units[partnerSlot] else nil
				if duo ~= nil and partner ~= nil then
					castDuo(battle, unit, partner, duo, false)
					return
				end
			end
			castUltimate(battle, unit, ultimate, false)
			return
		end
	else
		local telegraph = setup.Telegraph
		if telegraph ~= nil and unit.Cooldown <= 0 then
			beginTelegraph(battle, unit, telegraph)
			return
		end
		if ultimate ~= nil and unit.Energy >= ultimate.EnergyCost and not silenced then
			castUltimate(battle, unit, ultimate, false)
			return
		end
	end
	useSkill(battle, unit, setup.Basic, 1)
	gainEnergy(unit, COMBAT.EnergyPerBasic)
end

local function processManualQueue(battle: Battle)
	local queue = battle.ManualQueue
	if #queue == 0 then
		return
	end
	battle.ManualQueue = {}
	for index, request in queue do
		-- Sem inimigos vivos o pedido é descartado sem gastar energia (ex.: fim de onda no meio da fila).
		if not anyAlive(battle.Enemies) then
			break
		end
		local unit = battle.Units[request.Slot]
		local ultimate = if unit ~= nil then unit.Setup.Ultimate else nil
		if
			unit ~= nil
			and ultimate ~= nil
			and unit.Alive
			and unit.Energy >= ultimate.EnergyCost
			and canAct(unit)
			and unit.Statuses[SILENCE] == nil
		then
			-- Re-valida a dupla com as regras do clique (Preview). Não rouba heróis que têm pedido próprio
			-- no restante da fila; se a dupla não vale mais, cai na Ultimate solo do acionador.
			local duo: DuoUltimateDef? = nil
			local partner: Unit? = nil
			if request.PartnerSlot ~= nil then
				local reserved: { [number]: boolean } = {}
				for later = index + 1, #queue do
					reserved[queue[later].Slot] = true
					local laterPartner = queue[later].PartnerSlot
					if laterPartner ~= nil then
						reserved[laterPartner] = true
					end
				end
				local resolved, activatorSlot, partnerSlot = previewClick(battle, request.Slot, reserved)
				if resolved ~= nil and activatorSlot == request.Slot and partnerSlot ~= nil then
					duo = resolved
					partner = battle.Units[partnerSlot]
				end
			end
			if duo ~= nil and partner ~= nil then
				castDuo(battle, unit, partner, duo, true)
			else
				castUltimate(battle, unit, ultimate, true)
			end
			if checkEnd(battle) then
				return
			end
		end
	end
end

local function applyPassives(battle: Battle, units: { Unit })
	for _, unit in units do
		local passive = unit.Setup.Passive
		if passive ~= nil then
			local targets = resolveTargets(battle, unit, passive.Target)
			for _, effect in passive.Effects do
				for _, target in targets do
					applyStatus(battle, unit, target, effect, COMBAT.MaxTicksPerBattle)
				end
			end
		end
	end
end

-- Gear StartShield: Shield de Value x HP máx. no início da batalha (dura a batalha toda ou até quebrar).
local function applyGearStartEffects(battle: Battle, units: { Unit })
	for _, hero in units do
		if hero.ShieldValue > 0 then
			local pool = math.floor(hero.MaxHp * hero.ShieldValue)
			if pool > 0 then
				local existing = hero.Statuses[SHIELD]
				if existing ~= nil then
					existing.Pool += pool
				else
					hero.Statuses[SHIELD] = {
						Effect = SHIELD,
						TicksLeft = COMBAT.MaxTicksPerBattle,
						Magnitude = 0,
						SourceAttack = hero.Setup.Stats.Attack,
						Pool = pool,
						Elapsed = 0,
					}
				end
				emit(battle, {
					Kind = "StatusApplied",
					Target = hero.Slot,
					Effect = SHIELD,
					DurationTicks = COMBAT.MaxTicksPerBattle,
				})
			end
		end
	end
end

-- WaveRecoverFraction (Modo Infinito): cura os heróis vivos a cada nova onda (evento Heal repõe a barra no cliente).
local function recoverHeroes(battle: Battle)
	local fraction = battle.Params.WaveRecoverFraction
	if fraction == nil or fraction <= 0 then
		return
	end
	for _, hero in battle.Heroes do
		if hero.Alive then
			local healed = math.min(math.floor(hero.MaxHp * fraction), math.floor(hero.MaxHp - hero.Hp))
			if healed > 0 then
				hero.Hp += healed
				emit(battle, { Kind = "Heal", Source = hero.Slot, Target = hero.Slot, Amount = healed })
			end
		end
	end
end

local function runStepPhases(battle: Battle)
	if battle.WaveTransition > 0 then
		battle.WaveTransition -= 1
		if battle.WaveTransition == 0 then
			spawnWave(battle, battle.Wave + 1)
			recoverHeroes(battle)
			applyPassives(battle, battle.Enemies)
			applyGearStartEffects(battle, battle.Enemies)
			local snapshots: { Types.CombatantSnapshot } = {}
			for _, enemy in battle.Enemies do
				table.insert(snapshots, snapshot(enemy))
			end
			emit(battle, {
				Kind = "WaveStart",
				Wave = battle.Wave,
				TotalWaves = battle.TotalWaves,
				Enemies = snapshots,
			})
		end
		return
	end

	processManualQueue(battle)
	if battle.State ~= "Running" then
		return
	end

	tickStatuses(battle, battle.Heroes)
	tickStatuses(battle, battle.Enemies)
	tickGearBurn(battle)
	if checkEnd(battle) then
		return
	end

	-- Cooldowns, cargas de Telegraph e habilidade do pet.
	for _, enemy in battle.Enemies do
		-- Derrota já decidida neste passo (último herói caiu): nenhum evento pode sair depois dela.
		if not anyAlive(battle.Heroes) then
			break
		end
		if enemy.Alive then
			if enemy.Cooldown > 0 then
				enemy.Cooldown -= 1
			end
			-- Decisão de design: um stun/freeze comum NÃO cancela a carga; só o Interrupt (Ultimate manual
			-- com CanInterrupt, ver castUltimate) cancela o Telegraph.
			if enemy.ChargeLeft > 0 and battle.ChargeTickPending then
				enemy.ChargeLeft -= 1
				if enemy.ChargeLeft == 0 and enemy.Setup.Telegraph ~= nil then
					unleashTelegraph(battle, enemy, enemy.Setup.Telegraph)
				end
			end
		end
	end
	if checkEnd(battle) then
		return
	end
	local pet = battle.Pet
	if pet ~= nil then
		pet.Cooldown -= 1
		if pet.Cooldown <= 0 and anyAlive(battle.Enemies) then
			pet.Cooldown = pet.Setup.Basic.CooldownTicks
			local skill = pet.Setup.Basic
			local preview = resolveTargets(battle, pet, skill.Target)
			if #preview > 0 then
				emit(battle, { Kind = "Ultimate", Source = pet.Slot, SkillId = skill.Id, Targets = slotsOf(preview) })
				useSkill(battle, pet, skill, 1)
			end
		end
		if checkEnd(battle) then
			return
		end
	end

	-- Ações: heróis (por slot) e depois inimigos.
	local tickSeconds = COMBAT.TickSeconds
	local order: { Unit } = {}
	for _, unit in battle.Heroes do
		table.insert(order, unit)
	end
	for _, unit in battle.Enemies do
		table.insert(order, unit)
	end
	for _, unit in order do
		if unit.Alive and unit.ChargeLeft == 0 and canAct(unit) then
			unit.Meter =
				math.min(2, unit.Meter + effectiveSpeed(unit) * speedAuraMultiplier(battle, unit) / 100 * tickSeconds)
			if unit.Meter >= 1 then
				unit.Meter -= 1
				actUnit(battle, unit)
				if checkEnd(battle) then
					return
				end
			end
		end
	end

	-- Treino: restaura o HP do boneco periodicamente.
	local resetTicks = battle.Params.DummyResetTicks
	if resetTicks > 0 and battle.Tick % resetTicks == 0 then
		for _, enemy in battle.Enemies do
			if enemy.Alive and enemy.Hp < enemy.MaxHp then
				local healed = math.floor(enemy.MaxHp - enemy.Hp)
				enemy.Hp = enemy.MaxHp
				emit(battle, { Kind = "Heal", Source = enemy.Slot, Target = enemy.Slot, Amount = healed })
			end
		end
	end
	checkEnd(battle)
end

local function simulateStep(battle: Battle)
	if battle.State ~= "Running" then
		return
	end
	if battle.StartDelay > 0 then
		battle.StartDelay -= 1
		return
	end
	battle.Tick += 1
	if not battle.Params.IsEndless and battle.Tick >= battle.MaxTicks then
		endBattle(battle, false, "Timeout")
		return
	end
	runStepPhases(battle)
	flushAllyDamage(battle)
	if battle.State ~= "Running" then
		return
	end
	-- Energia dos heróis: um evento por herói alterado no passo.
	for _, unit in battle.Heroes do
		if unit.EnergyDirty then
			unit.EnergyDirty = false
			emit(battle, { Kind = "Energy", Slot = unit.Slot, Energy = unit.Energy })
		end
	end
end

-- =====================================================================
-- Replicação (deltas)
-- =====================================================================

local function sendPacket(battle: Battle): boolean
	local pending = #battle.Events - battle.EventsSent
	if pending <= 0 then
		return false
	end
	local count = math.min(pending, COMBAT.MaxEventsPerPacket)
	local slice: { CombatEvent } = table.create(count)
	for index = 1, count do
		slice[index] = battle.Events[battle.EventsSent + index]
	end
	battle.EventsSent += count
	if battle.EventsSent >= #battle.Events then
		battle.Events = {}
		battle.EventsSent = 0
	end
	NetworkService.SendCombatTick(battle.Player, { BattleId = battle.Id, Tick = battle.Tick, Events = slice })
	return true
end

local function flushAll(battle: Battle)
	local more = true
	while more do
		more = sendPacket(battle)
	end
end

local function removeBattle(battle: Battle)
	if battles[battle.Id] == nil then
		return
	end
	battles[battle.Id] = nil
	if battleOfPlayer[battle.Player] == battle then
		battleOfPlayer[battle.Player] = nil
	end
	activeCount -= 1
end

-- =====================================================================
-- Loop central (único) a 5 Hz
-- =====================================================================

local function syncSettings(battle: Battle)
	local profile = DataService.GetProfile(battle.Player)
	if profile == nil then
		return
	end
	local settings = profile.Settings
	if settings.BattleSpeed ~= battle.SeenSettingSpeed then
		battle.SeenSettingSpeed = settings.BattleSpeed
		battle.Speed = clamp(math.floor(settings.BattleSpeed), 1, MonetizationService.GetMaxBattleSpeed(battle.Player))
	end
	if settings.AutoBattle ~= battle.SeenSettingAuto then
		battle.SeenSettingAuto = settings.AutoBattle
		battle.Auto = settings.AutoBattle
	end
end

local function stopBattle(battle: Battle, reason: string, announce: boolean)
	if battles[battle.Id] == nil then
		return
	end
	battle.State = "Ended"
	if announce then
		emit(battle, { Kind = "BattleEnd", Victory = false, Reward = {}, Stars = 0 })
	end
	flushAll(battle)
	removeBattle(battle)
	CombatEngine.BattleStopped:Fire(battle.Player, battle.Id, reason)
end

-- Chamado pelo ModeManager depois de calcular a recompensa de uma batalha ENCERRADA: envia BattleEnd
-- (com a recompensa) e remove a batalha. `stars` nil = valor calculado pelo engine.
local function finalizeBattle(battleId: string, reward: Types.RewardBundle, stars: number?): boolean
	local battle = battles[battleId]
	if battle == nil or battle.State ~= "Ended" then
		return false
	end
	local finalStars = stars or (if battle.Victory then starsFor(battle.HeroDeaths) else 0)
	emit(battle, { Kind = "BattleEnd", Victory = battle.Victory, Reward = reward, Stars = finalStars })
	flushAll(battle)
	removeBattle(battle)
	return true
end

local function processBattle(battle: Battle)
	if battle.State == "Running" then
		syncSettings(battle)
		local steps = clamp(battle.Speed, 1, COMBAT.MaxStepsPerTick)
		battle.ChargeTickPending = true
		for _ = 1, steps do
			simulateStep(battle)
			battle.ChargeTickPending = false
			if battle.State ~= "Running" then
				break
			end
		end
	elseif os.clock() - battle.EndedClock > ENDED_GRACE_SECONDS then
		-- O ModeManager não finalizou (jogador saiu, erro): fecha com recompensa vazia.
		finalizeBattle(battle.Id, {}, nil)
		return
	end
	if battles[battle.Id] == nil then
		return
	end
	local packets = 0
	while packets < MAX_PACKETS_PER_TICK and sendPacket(battle) do
		packets += 1
		if #battle.Events - battle.EventsSent < BACKLOG_EXTRA_PACKET_THRESHOLD then
			break
		end
	end
end

local function loop()
	local nextTime = os.clock()
	while activeCount > 0 do
		nextTime += COMBAT.TickSeconds
		local delaySeconds = nextTime - os.clock()
		if delaySeconds < -1 then
			nextTime = os.clock() -- servidor travou: ressincroniza sem tentar recuperar o atraso
			delaySeconds = 0
		end
		task.wait(math.max(delaySeconds, 0))
		local snapshotList: { Battle } = {}
		for _, battle in battles do
			table.insert(snapshotList, battle)
		end
		for _, battle in snapshotList do
			if battles[battle.Id] ~= nil then
				local ok, err = pcall(function(): string?
					processBattle(battle)
					return nil
				end)
				if not ok then
					warn(string.format("[CombatEngine] erro na batalha %s: %s", battle.Id, tostring(err)))
					stopBattle(battle, "Error", true)
				end
			end
		end
	end
	loopRunning = false
end

local function ensureLoop()
	if not loopRunning then
		loopRunning = true
		task.spawn(loop)
	end
end

-- =====================================================================
-- API pública
-- =====================================================================

local function buildStartPacket(battle: Battle): Types.BattleStartPacket
	local allies: { Types.CombatantSnapshot } = {}
	for _, unit in battle.Heroes do
		table.insert(allies, snapshot(unit))
	end
	if battle.Pet ~= nil then
		table.insert(allies, snapshot(battle.Pet))
	end
	local enemies: { Types.CombatantSnapshot } = {}
	for _, unit in battle.Enemies do
		table.insert(enemies, snapshot(unit))
	end
	return {
		BattleId = battle.Id,
		StageId = battle.Params.StageId,
		ArenaThemeId = battle.Params.ArenaThemeId,
		TickSeconds = COMBAT.TickSeconds,
		Speed = battle.Speed,
		Allies = allies,
		Enemies = enemies,
		Wave = battle.Wave,
		TotalWaves = battle.TotalWaves,
	}
end

function CombatEngine.Init() end

function CombatEngine.Start()
	if started then
		return
	end
	started = true
	Players.PlayerRemoving:Connect(function(player: Player)
		local battle = battleOfPlayer[player]
		if battle ~= nil then
			stopBattle(battle, "PlayerLeft", false)
		end
	end)
end

-- Cria e registra uma batalha. Retorna (BattleId, nil) ou (nil, código de erro).
function CombatEngine.CreateBattle(player: Player, params: BattleParams): (string?, Types.ErrorCode?)
	CombatEngine.Start()
	if battleOfPlayer[player] ~= nil then
		return nil, "InvalidState"
	end
	if activeCount >= COMBAT.MaxConcurrentBattles then
		return nil, "Busy"
	end
	if #params.Waves < 1 or #params.Waves > COMBAT.MaxWaves or #params.Allies < 1 then
		return nil, "InvalidPayload"
	end
	for _, wave in params.Waves do
		if #wave < 1 then
			return nil, "InvalidPayload"
		end
	end

	battleCounter += 1
	local id = "b" .. tostring(battleCounter)
	local seed = params.Seed or (battleCounter * 7919 + (os.time() % 100000) + (player.UserId % 1000))
	local speed = clamp(math.floor(params.Speed), 1, MonetizationService.GetMaxBattleSpeed(player))
	local profile = DataService.GetProfile(player)

	local battle: Battle = {
		Id = id,
		Player = player,
		Params = params,
		Units = {},
		Heroes = {},
		Enemies = {},
		Pet = nil,
		Rng = Random.new(seed),
		Tick = 0,
		StartDelay = START_DELAY_STEPS,
		Wave = 1,
		TotalWaves = #params.Waves,
		WaveTransition = 0,
		Speed = speed,
		Auto = params.AutoBattle,
		SeenSettingSpeed = if profile ~= nil then profile.Settings.BattleSpeed else speed,
		SeenSettingAuto = if profile ~= nil then profile.Settings.AutoBattle else params.AutoBattle,
		ChargeTickPending = false,
		Events = {},
		EventsSent = 0,
		ManualQueue = {},
		HasGearBurn = false,
		HasSpeedAura = false,
		UltimatesUsed = 0,
		InterruptsLanded = 0,
		HeroDeaths = 0,
		AllyDamagePending = 0,
		MaxTicks = if params.MaxTicks ~= nil
			then math.max(1, math.floor(params.MaxTicks))
			else COMBAT.MaxTicksPerBattle,
		TelegraphWindowTicks = COMBAT.DefaultTelegraphWindowTicks,
		InterruptBonusExtra = 0,
		DuoInterruptBonusExtra = 0,
		PoisonHpCap = math.huge,
		State = "Running",
		Victory = false,
		Reason = "",
		EndedClock = 0,
		StartPacket = nil :: any,
	}

	for _, setup in params.Allies do
		if setup.Kind == "Pet" then
			local pet = newUnit(setup, PET_SLOT, true, false)
			battle.Units[PET_SLOT] = pet
			battle.Pet = pet
		elseif setup.Slot >= 1 and setup.Slot <= HERO_SLOTS and battle.Units[setup.Slot] == nil then
			local hero = newUnit(setup, setup.Slot, true, true)
			battle.Units[setup.Slot] = hero
			table.insert(battle.Heroes, hero)
		end
	end
	table.sort(battle.Heroes, function(a: Unit, b: Unit)
		return a.Slot < b.Slot
	end)
	if #battle.Heroes < 1 then
		return nil, "InvalidPayload"
	end

	for _, hero in battle.Heroes do
		if hero.BurnValue > 0 then
			battle.HasGearBurn = true
		end
		if hero.SpeedAuraValue > 0 then
			battle.HasSpeedAura = true
		end
	end

	local bossTuning = params.BossTuning
	if bossTuning ~= nil then
		battle.TelegraphWindowTicks =
			math.max(1, math.floor(bossTuning.TelegraphWindowTicks or battle.TelegraphWindowTicks))
		battle.InterruptBonusExtra = bossTuning.InterruptBonusExtra or 0
		battle.DuoInterruptBonusExtra = bossTuning.DuoInterruptBonusExtra or 0
		battle.PoisonHpCap = bossTuning.PoisonHpCap or math.huge
	end

	spawnWave(battle, 1)
	applyPassives(battle, battle.Heroes)
	applyGearStartEffects(battle, battle.Heroes)
	-- Time inimigo de heróis (PvP): passivas e efeitos de início também valem do lado inimigo.
	applyPassives(battle, battle.Enemies)
	applyGearStartEffects(battle, battle.Enemies)
	battle.StartPacket = buildStartPacket(battle)

	battles[id] = battle
	battleOfPlayer[player] = battle
	activeCount += 1
	ensureLoop()
	return id, nil
end

-- Pacote de abertura (BattleStart). Estável: não muda depois da criação.
function CombatEngine.GetStartPacket(battleId: string): Types.BattleStartPacket?
	local battle = battles[battleId]
	if battle == nil then
		return nil
	end
	return battle.StartPacket
end

function CombatEngine.GetBattleId(player: Player): string?
	local battle = battleOfPlayer[player]
	if battle == nil then
		return nil
	end
	return battle.Id
end

-- Pedido manual de Ultimate (já autenticado como dono da batalha pelo chamador).
function CombatEngine.RequestUltimate(battleId: string, slot: number): UltimateRequestResult
	local battle = battles[battleId]
	if battle == nil or battle.State ~= "Running" then
		return "NoBattle"
	end
	if slot < 1 or slot > HERO_SLOTS or slot % 1 ~= 0 then
		return "InvalidSlot"
	end
	local unit = battle.Units[slot]
	if unit == nil or not unit.Alive then
		return "InvalidSlot"
	end
	-- Slots já usados na fila (acionador ou parceiro reservado de uma dupla).
	local reserved: { [number]: boolean } = {}
	for _, request in battle.ManualQueue do
		reserved[request.Slot] = true
		if request.PartnerSlot ~= nil then
			reserved[request.PartnerSlot] = true
		end
	end
	if reserved[slot] == true then
		return "Duplicate"
	end
	local ultimate = unit.Setup.Ultimate
	if ultimate == nil or unit.Energy < ultimate.EnergyCost then
		-- Clique no PARCEIRO (energia >= fração) de uma dupla com acionador de energia cheia: o pedido vai
		-- para o acionador e o parceiro fica reservado.
		local duo, activatorSlot, partnerSlot = previewClick(battle, slot, reserved)
		if duo ~= nil and activatorSlot ~= nil and partnerSlot == slot then
			table.insert(battle.ManualQueue, { Slot = activatorSlot, PartnerSlot = partnerSlot })
			return "Queued"
		end
		-- Parceiro legítimo cuja dupla foi trocada pela Ultimate solo (regra do Interrupt): não é sinal de abuso.
		if DuoCatalog.Preview(slot, duoMembers(battle, reserved), nil) ~= nil then
			return "Blocked"
		end
		return "NoEnergy"
	end
	if not canAct(unit) or unit.Statuses[SILENCE] ~= nil then
		return "Blocked"
	end
	-- Dupla pronta: o servidor decide soltar a combinada (mesma função do HUD). O pedido vai para o
	-- acionador (o próprio clicado, que aqui tem energia cheia) e o parceiro fica reservado.
	local _, activatorSlot, partnerSlot = previewClick(battle, slot, reserved)
	if activatorSlot == slot then
		table.insert(battle.ManualQueue, { Slot = slot, PartnerSlot = partnerSlot })
	else
		table.insert(battle.ManualQueue, { Slot = slot, PartnerSlot = nil })
	end
	return "Queued"
end

-- Velocidade da batalha (limitada ao máximo permitido ao jogador). Retorna a velocidade efetiva.
function CombatEngine.SetSpeed(battleId: string, speed: number): number?
	local battle = battles[battleId]
	if battle == nil then
		return nil
	end
	battle.Speed = clamp(math.floor(speed), 1, MonetizationService.GetMaxBattleSpeed(battle.Player))
	return battle.Speed
end

function CombatEngine.SetAuto(battleId: string, auto: boolean): boolean
	local battle = battles[battleId]
	if battle == nil then
		return false
	end
	battle.Auto = auto
	return true
end

-- Encerra uma batalha EM ANDAMENTO imediatamente (Retreat, shutdown). Não dispara BattleFinished.
function CombatEngine.Stop(battleId: string, reason: string): boolean
	local battle = battles[battleId]
	-- Batalha já ENCERRADA aguarda o FinalizeBattle (recompensa): Stop não pode descartá-la.
	if battle == nil or battle.State == "Ended" then
		return false
	end
	stopBattle(battle, reason, reason ~= "PlayerLeft")
	return true
end

CombatEngine.FinalizeBattle = finalizeBattle

-- [Gancho b] Encerra de fora uma batalha EM ANDAMENTO com o resultado pedido. Retorna false se não está Running.
function CombatEngine.Conclude(battleId: string, victory: boolean, reason: string): boolean
	local battle = battles[battleId]
	if battle == nil or battle.State ~= "Running" then
		return false
	end
	endBattle(battle, victory, reason)
	return true
end

-- true se a batalha tem dono externo (Raid/World Boss/PvP): o ModeManagerService só repassa Ultimate/Retreat.
function CombatEngine.IsExternal(battleId: string): boolean
	local battle = battles[battleId]
	return battle ~= nil and battle.Params.External ~= nil
end

local function firstBoss(battle: Battle): Unit?
	for _, enemy in battle.Enemies do
		if enemy.Alive and enemy.Setup.IsBoss then
			return enemy
		end
	end
	return nil
end

-- [Gancho c] HP atual e máximo do chefe vivo (nil sem chefe vivo).
function CombatEngine.GetBossHp(battleId: string): (number?, number?)
	local battle = battles[battleId]
	if battle == nil then
		return nil, nil
	end
	local boss = firstBoss(battle)
	if boss == nil then
		return nil, nil
	end
	return boss.Hp, boss.MaxHp
end

-- [Gancho c] Dano causado por OUTROS jogadores ao mesmo chefe (HP compartilhado): reduz o HP local do chefe
-- (ignora o escudo local, o dano já foi calculado no combate de origem) e emite StatusTick/Burn para o cliente.
-- Retorna o dano aplicado (0 se a batalha não está rodando ou não há chefe vivo).
function CombatEngine.ApplyExternalBossDamage(battleId: string, amount: number): number
	local battle = battles[battleId]
	if battle == nil or battle.State ~= "Running" or amount ~= amount or amount <= 0 then
		return 0
	end
	local boss = firstBoss(battle)
	if boss == nil then
		return 0
	end
	local applied = math.min(math.floor(amount), math.max(0, math.ceil(boss.Hp) - 1))
	if applied <= 0 then
		return 0
	end
	-- Nunca mata o chefe local: quem encerra a raid é o dono (Conclude), evitando vitória local antecipada.
	boss.Hp -= applied
	emit(battle, { Kind = "StatusTick", Target = boss.Slot, Effect = "Burn", Amount = applied })
	return applied
end

-- [Gancho c] Fase 2 do chefe: AttackUp/SpeedUp permanentes (visíveis como StatusApplied) e ajustes de Interrupt.
-- Retorna false se a batalha não está rodando.
function CombatEngine.SetBossPhase(battleId: string, tuning: BossPhaseTuning): boolean
	local battle = battles[battleId]
	if battle == nil or battle.State ~= "Running" then
		return false
	end
	for _, enemy in battle.Enemies do
		if enemy.Alive and enemy.Setup.IsBoss then
			if tuning.AttackBonus > 0 then
				applyStatus(
					battle,
					enemy,
					enemy,
					{ Effect = "AttackUp", Chance = 1, DurationTicks = battle.MaxTicks, Magnitude = tuning.AttackBonus },
					battle.MaxTicks
				)
			end
			if tuning.SpeedBonus > 0 then
				applyStatus(
					battle,
					enemy,
					enemy,
					{ Effect = "SpeedUp", Chance = 1, DurationTicks = battle.MaxTicks, Magnitude = tuning.SpeedBonus },
					battle.MaxTicks
				)
			end
		end
	end
	local extra = tuning.BossTuning
	if extra ~= nil then
		if extra.TelegraphWindowTicks ~= nil then
			battle.TelegraphWindowTicks = math.max(1, math.floor(extra.TelegraphWindowTicks))
		end
		if extra.InterruptBonusExtra ~= nil then
			battle.InterruptBonusExtra = extra.InterruptBonusExtra
		end
		if extra.DuoInterruptBonusExtra ~= nil then
			battle.DuoInterruptBonusExtra = extra.DuoInterruptBonusExtra
		end
	end
	return true
end

-- Quantidade de batalhas ativas (monitoramento/testes).
function CombatEngine.GetActiveCount(): number
	return activeCount
end

return CombatEngine
