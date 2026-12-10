--!strict
--[[
	UltimateGate.luau — Regra PURA de "pode enviar UseUltimate para este slot?" (Agente 4, Fase 3.5).

	Energia cheia libera (regra antiga). Fora isso, só se `DuoCatalog.Preview` (a MESMA função do servidor)
	devolve uma dupla para esse slot: cobre o clique no acionador e no PARCEIRO (90-99%) e a regra de Interrupt com
	chefe carregando. Quem decide de verdade é sempre o servidor; aqui só se evita barrar o clique no cliente.
	Sem requires (roda no lune): o StateController injeta `DuoCatalog.Preview` e a leitura do catálogo.
]]

export type Member = { Slot: number, HeroId: string, Alive: boolean, Energy: number, CanAct: boolean }
export type Context = { BossCharging: boolean, SoloInterrupts: { [number]: boolean }? }

export type CombatantLike = {
	Alive: boolean,
	Energy: number,
	Statuses: { [string]: boolean },
	Snapshot: { DefId: string, MaxEnergy: number },
}

-- Mesma assinatura de DuoCatalog.Preview (a dupla é opaca aqui: só importa se existe).
export type PreviewFn = (clickedSlot: number, members: { Member }, context: Context?) -> (any, number?, number?)

local UltimateGate = {}

-- Atordoado, Congelado ou Silenciado não age.
local DISABLING: { string } = { "Stun", "Freeze", "Silence" }

-- Regras de alvo hostil (espelham ENEMY_RULES do CombatEngine).
local HOSTILE_TARGETS: { [string]: boolean } =
	{ FrontEnemy = true, LowestHpEnemy = true, RandomEnemy = true, AllEnemies = true }

local function canAct(combatant: CombatantLike): boolean
	if not combatant.Alive then
		return false
	end
	for _, effect in DISABLING do
		if combatant.Statuses[effect] == true then
			return false
		end
	end
	return true
end

-- A Ultimate solo interrompe o chefe? (CanInterrupt e alvo hostil.)
function UltimateGate.SoloInterrupts(canInterrupt: boolean, target: string): boolean
	return canInterrupt and HOSTILE_TARGETS[target] == true
end

-- Heróis ativos (slots 1..heroSlots) do estado atual, no formato do DuoCatalog.
function UltimateGate.BuildMembers(combatants: { [number]: CombatantLike }, heroSlots: number): { Member }
	local members: { Member } = {}
	for slot = 1, heroSlots do
		local combatant = combatants[slot]
		if combatant ~= nil then
			table.insert(members, {
				Slot = slot,
				HeroId = combatant.Snapshot.DefId,
				Alive = combatant.Alive,
				Energy = combatant.Energy,
				CanAct = canAct(combatant),
			})
		end
	end
	return members
end

-- Contexto de Interrupt (mesmo cálculo do servidor): chefe carregando + quais Ultimates solo interrompem.
function UltimateGate.BuildContext(
	combatants: { [number]: CombatantLike },
	heroSlots: number,
	bossCharging: boolean,
	interruptsOf: (CombatantLike) -> boolean
): Context
	local interrupts: { [number]: boolean } = {}
	for slot = 1, heroSlots do
		local combatant = combatants[slot]
		if combatant ~= nil then
			interrupts[slot] = interruptsOf(combatant)
		end
	end
	return { BossCharging = bossCharging, SoloInterrupts = interrupts }
end

-- (dupla, slot de quem aciona, slot do parceiro) para um clique em `slot`; só leitura.
function UltimateGate.Preview(
	slot: number,
	combatants: { [number]: CombatantLike },
	heroSlots: number,
	bossCharging: boolean,
	interruptsOf: (CombatantLike) -> boolean,
	preview: PreviewFn
): (any, number?, number?)
	if slot < 1 or slot > heroSlots or combatants[slot] == nil then
		return nil, nil, nil
	end
	return preview(
		slot,
		UltimateGate.BuildMembers(combatants, heroSlots),
		UltimateGate.BuildContext(combatants, heroSlots, bossCharging, interruptsOf)
	)
end

-- Energia cheia libera; fora disso, só se o Preview devolve dupla para o slot.
function UltimateGate.CanSend(
	slot: number,
	combatants: { [number]: CombatantLike },
	heroSlots: number,
	bossCharging: boolean,
	interruptsOf: (CombatantLike) -> boolean,
	preview: PreviewFn
): boolean
	local combatant = combatants[slot]
	if combatant == nil or not combatant.Alive then
		return false
	end
	if combatant.Energy >= combatant.Snapshot.MaxEnergy then
		return true
	end
	local duo = UltimateGate.Preview(slot, combatants, heroSlots, bossCharging, interruptsOf, preview)
	return duo ~= nil
end

return UltimateGate
