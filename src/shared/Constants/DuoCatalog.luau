--!strict
--[[
	DuoCatalog.luau — Ultimates Combinadas (Duo) — Agente 3 (Fase 3.5).

	Módulo puro, compartilhado entre servidor (CombatEngine) e cliente (HUD): nenhuma API do Roblox.
	O catálogo é só dado + as duas funções de decisão (Resolve/ReadyDuos). Quem executa é o servidor.

	Regras (decisões do usuário, Fase 3.5):
	- Quem aciona precisa de energia CHEIA (GameConstants.Duo.ActivatorEnergy); o parceiro, de pelo menos
	  PartnerEnergyFraction * MaxEnergy. Os dois precisam estar vivos e poder agir.
	  Silence NÃO aparece em DuoMember: o chamador (motor/HUD) já deve embutir "sem Silence" em `CanAct`.
	- Cada parceiro golpeia UMA vez com o PRÓPRIO ATK. PowerMultiplier (por golpe) = soma dos PowerMultiplier
	  das duas Ultimates * GameConstants.Duo.PowerBonus / 2 (calculado aqui a partir do HeroCatalog, sem
	  números mágicos): o bônus vale no TOTAL, ou seja, os dois golpes somados rendem ~PowerBonus x a soma
	  das duas Ultimates solo (com ATKs iguais). Duplas defensivas (Ultimates sem dano) usam o
	  PowerMultiplier dos ataques básicos como base; duplas de aliados (Dome) não causam dano
	  (PowerMultiplier = 0) e curam: HealMultiplier = soma das curas das duas Ultimates * PowerBonus
	  (aplicada por cada parceiro).
	- Forma despertada conta como o herói base: `HeroId` é sempre o id do HeroCatalog; ids terminados em
	  "_awakened" são normalizados para a base por segurança.
	- Prioridade = ordem de `DuoCatalog.All`. Herói em 2 duplas (Blaze Snap: Steam Eruption e Plasma
	  Cross): vence a PRIMEIRA dupla pronta do catálogo (Steam Eruption antes de Plasma Cross).
	- Interrupt: só a combinada MANUAL interrompe o telegraph do chefe (decidido no CombatEngine).
	- `Preview` é a ÚNICA função que decide o que um clique manual dispara: o servidor (RequestUltimate e
	  reprocessamento da fila), o HUD e o StateController usam exatamente a mesma, sem divergência.
	  `Resolve` (só clique no acionador) e `ReadyDuos` ficam por compatibilidade; o destaque por card
	  deve usar `Preview`.
]]

local Types = require("../Types")
local GameConstants = require("./GameConstants")
local HeroCatalog = require("./HeroCatalog")
local CombatMath = require("../Modules/CombatMath")

type DuoUltimateDef = Types.DuoUltimateDef
type SkillDef = Types.SkillDef
type StatusApplication = Types.StatusApplication
type TargetRule = Types.TargetRule
type UltimateStyle = Types.UltimateStyle

export type DuoMember = { Slot: number, HeroId: string, Alive: boolean, Energy: number, CanAct: boolean }
export type ReadyDuo = { Duo: DuoUltimateDef, SlotA: number, SlotB: number }
-- Contexto do clique manual para Preview. SoloInterrupts[slot] = a Ultimate SOLO desse herói interrompe
-- (CanInterrupt e alvo hostil). Ausente = sem regra de Interrupt.
export type PreviewContext = { BossCharging: boolean, SoloInterrupts: { [number]: boolean }? }

local E = CombatMath.Effect
local DUO = GameConstants.Duo
local MAX_ENERGY = GameConstants.Combat.MaxEnergy
local AWAKENED_SUFFIX = "_awakened"

local VALID_STYLES: { [string]: boolean } = {
	MultiSlash = true,
	ElementRain = true,
	Pillars = true,
	Dome = true,
	Strike = true,
	XBurst = true,
}

local ALLY_RULES: { [string]: boolean } = {
	Self = true,
	LowestHpAlly = true,
	AllAllies = true,
}

-- =====================================================================
-- Construção (valores derivados das Ultimates reais)
-- =====================================================================

local function heroOf(heroId: string): Types.HeroDef
	local def = HeroCatalog.ById[heroId]
	assert(def ~= nil, "DuoCatalog: herói inexistente no HeroCatalog: " .. heroId)
	return def
end

-- Poder POR GOLPE: o bônus vale no total (2 golpes, um por parceiro), então divide a soma por 2.
-- Soma das Ultimates; sem dano nas Ultimates (dupla de tanques), usa os ataques básicos.
local STRIKES_PER_DUO = 2
local function strikePower(heroA: Types.HeroDef, heroB: Types.HeroDef): number
	local ultimatePower = heroA.Ultimate.PowerMultiplier + heroB.Ultimate.PowerMultiplier
	if ultimatePower > 0 then
		return ultimatePower * DUO.PowerBonus / STRIKES_PER_DUO
	end
	return (heroA.Basic.PowerMultiplier + heroB.Basic.PowerMultiplier) * DUO.PowerBonus / STRIKES_PER_DUO
end

local function combinedHeal(heroA: Types.HeroDef, heroB: Types.HeroDef): number
	return (heroA.Ultimate.HealMultiplier + heroB.Ultimate.HealMultiplier) * DUO.PowerBonus
end

local function duo(
	id: string,
	name: string,
	description: string,
	heroIdA: string,
	heroIdB: string,
	target: TargetRule,
	effects: { StatusApplication },
	canInterrupt: boolean,
	style: UltimateStyle,
	vfxKeys: { string }
): DuoUltimateDef
	local heroA = heroOf(heroIdA)
	local heroB = heroOf(heroIdB)
	local supportive = ALLY_RULES[target] == true
	return {
		Id = id,
		Name = name,
		Description = description,
		HeroIds = { heroIdA, heroIdB },
		PowerMultiplier = if supportive then 0 else strikePower(heroA, heroB),
		HealMultiplier = combinedHeal(heroA, heroB),
		Target = target,
		Effects = effects,
		CanInterrupt = canInterrupt and not supportive,
		Style = style,
		VfxKeys = vfxKeys,
	}
end

-- A ordem desta lista É a prioridade de Resolve/ReadyDuos.
local definitions: { DuoUltimateDef } = {
	duo(
		"steam_eruption",
		"Steam Eruption",
		"Blaze Snap e Torrent Guard colidem fogo e maré: colunas de vapor em chamas queimam e enfraquecem todos os inimigos.",
		"cinder_apprentice",
		"brine_guardian",
		"AllEnemies",
		{ E("Burn", 1, 25, 0.25), E("AttackDown", 0.7, 20, 0.15) },
		true,
		"Pillars",
		{ "fire_pillar" }
	),
	duo(
		"plasma_cross",
		"Plasma Cross",
		"Blaze Snap e Volt Ronin cruzam chamas e relâmpago em cortes duplos que queimam e podem atordoar.",
		"cinder_apprentice",
		"lumen_cadet",
		"AllEnemies",
		{ E("Burn", 1, 20, 0.2), E("Stun", 0.4, 8, 0) },
		true,
		"MultiSlash",
		{ "anime_slash", "lightning_strike" }
	),
	duo(
		"moonrune_dome",
		"Moonrune Dome",
		"Rune Shaman e Mist Sage erguem uma cúpula de runas lunares que cura a equipe e reforça ataque, defesa e regeneração.",
		"rune_tinkerer",
		"chrono_weaver",
		"AllAllies",
		{ E("AttackUp", 1, 50, 0.25), E("DefenseUp", 1, 50, 0.2), E("Regen", 1, 40, 0.25) },
		false,
		"Dome",
		{ "anime_slash" }
	),
	duo(
		"molten_aegis",
		"Molten Aegis",
		"Magma Bulwark e Aura Paladin descem a égide fundida: onda de choque que fere, queima, expõe a defesa inimiga e restaura a dupla.",
		"forge_warden",
		"aurum_sentinel",
		"AllEnemies",
		{ E("Burn", 1, 25, 0.2), E("DefenseDown", 1, 30, 0.2) },
		true,
		"Strike",
		{ "lightning_strike", "fire_pillar" }
	),
	duo(
		"eclipse_judgement",
		"Eclipse Judgement",
		"Radiant Sovereign e Abyss Blade selam o eclipse: duplo corte em X que devasta, expõe a defesa e atordoa todos os inimigos.",
		"astral_arbiter",
		"void_chronarch",
		"AllEnemies",
		{ E("DefenseDown", 1, 40, 0.3), E("Stun", 0.5, 12, 0) },
		true,
		"XBurst",
		{ "eclipse_burst" }
	),
}

-- =====================================================================
-- Validação no carregamento
-- =====================================================================

local function pairKey(a: string, b: string): string
	if a < b then
		return a .. "+" .. b
	end
	return b .. "+" .. a
end

local byId: { [string]: DuoUltimateDef } = {}
local byHero: { [string]: { DuoUltimateDef } } = {}
local seenPairs: { [string]: boolean } = {}

for _, def in definitions do
	assert(byId[def.Id] == nil, "DuoCatalog: id duplicado " .. def.Id)
	assert(#def.HeroIds == 2, "DuoCatalog: a dupla precisa de exatamente 2 heróis: " .. def.Id)
	local heroA = def.HeroIds[1]
	local heroB = def.HeroIds[2]
	assert(heroA ~= heroB, "DuoCatalog: heróis iguais na dupla " .. def.Id)
	assert(
		HeroCatalog.ById[heroA] ~= nil and HeroCatalog.ById[heroB] ~= nil,
		"DuoCatalog: herói inválido em " .. def.Id
	)
	local key = pairKey(heroA, heroB)
	assert(not seenPairs[key], "DuoCatalog: par repetido em " .. def.Id)
	seenPairs[key] = true
	assert(#def.VfxKeys > 0, "DuoCatalog: VfxKeys vazio em " .. def.Id)
	assert(VALID_STYLES[def.Style] == true, "DuoCatalog: Style inválido em " .. def.Id)
	byId[def.Id] = def
	for _, heroId in def.HeroIds do
		local list = byHero[heroId]
		if list == nil then
			list = {}
			byHero[heroId] = list
		end
		table.insert(list, def)
	end
end

local function deepFreeze(value: any)
	if type(value) == "table" and not table.isfrozen(value) then
		for _, child in value do
			deepFreeze(child)
		end
		table.freeze(value)
	end
end

deepFreeze(definitions)
deepFreeze(byId)
deepFreeze(byHero)

-- =====================================================================
-- API pública
-- =====================================================================

local DuoCatalog = {}

-- Ordem = prioridade.
DuoCatalog.All = definitions
DuoCatalog.ById = byId

function DuoCatalog.Get(id: string): DuoUltimateDef?
	return byId[id]
end

local EMPTY: { DuoUltimateDef } = table.freeze({})

-- Duplas em que o herói participa, na ordem de prioridade do catálogo.
function DuoCatalog.ForHero(heroId: string): { DuoUltimateDef }
	return byHero[DuoCatalog.BaseHeroId(heroId)] or EMPTY
end

-- Forma despertada ("<heroId>_awakened") conta como o herói base.
function DuoCatalog.BaseHeroId(heroId: string): string
	local suffixLength = #AWAKENED_SUFFIX
	if #heroId > suffixLength and string.sub(heroId, -suffixLength) == AWAKENED_SUFFIX then
		return string.sub(heroId, 1, #heroId - suffixLength)
	end
	return heroId
end

local function canFire(member: DuoMember): boolean
	return member.Alive and member.CanAct
end

local function isActivator(member: DuoMember): boolean
	return canFire(member) and member.Energy >= DUO.ActivatorEnergy
end

local function isPartner(member: DuoMember): boolean
	return canFire(member) and member.Energy >= DUO.PartnerEnergyFraction * MAX_ENERGY
end

-- Primeiro membro (na ordem recebida) que seja `heroId`, esteja pronto como parceiro e não seja `except`.
local function findPartner(members: { DuoMember }, heroId: string, except: number): DuoMember?
	for _, member in members do
		if member.Slot ~= except and DuoCatalog.BaseHeroId(member.HeroId) == heroId and isPartner(member) then
			return member
		end
	end
	return nil
end

-- Decide se clicar em `clickedSlot` solta uma dupla. Retorna (dupla, slot do parceiro) ou (nil, nil).
-- O clicado precisa estar com energia cheia; o parceiro, com >= fração. Vence a primeira dupla pronta.
function DuoCatalog.Resolve(clickedSlot: number, members: { DuoMember }): (DuoUltimateDef?, number?)
	local clicked: DuoMember? = nil
	for _, member in members do
		if member.Slot == clickedSlot then
			clicked = member
			break
		end
	end
	if clicked == nil or not isActivator(clicked) then
		return nil, nil
	end
	local clickedHero = DuoCatalog.BaseHeroId(clicked.HeroId)
	for _, def in definitions do
		local partnerHero: string? = nil
		if def.HeroIds[1] == clickedHero then
			partnerHero = def.HeroIds[2]
		elseif def.HeroIds[2] == clickedHero then
			partnerHero = def.HeroIds[1]
		end
		if partnerHero ~= nil then
			local partner = findPartner(members, partnerHero, clickedSlot)
			if partner ~= nil then
				return def, partner.Slot
			end
		end
	end
	return nil, nil
end

-- Outro herói da dupla (nil se `heroId` não participa).
local function otherHero(def: DuoUltimateDef, heroId: string): string?
	if def.HeroIds[1] == heroId then
		return def.HeroIds[2]
	elseif def.HeroIds[2] == heroId then
		return def.HeroIds[1]
	end
	return nil
end

-- Primeiro membro (na ordem recebida) `heroId` com energia cheia e apto, diferente de `except`.
local function findActivator(members: { DuoMember }, heroId: string, except: number): DuoMember?
	for _, member in members do
		if member.Slot ~= except and DuoCatalog.BaseHeroId(member.HeroId) == heroId and isActivator(member) then
			return member
		end
	end
	return nil
end

-- O que um clique MANUAL em `clickedSlot` dispararia: (dupla, slot do acionador, slot do parceiro) ou
-- (nil, nil, nil) quando o clique cai na Ultimate solo. Cobre o clique no acionador (energia >= cheia, com
-- parceiro >= fração) e no parceiro (>= fração, com outro herói da dupla com energia cheia).
-- Regras: prioridade = ordem do catálogo (a primeira dupla possível vence); com chefe carregando
-- (`context.BossCharging`), uma dupla que NÃO interrompe nunca substitui a Ultimate solo do acionador que
-- interrompe (a dupla que interrompe vale mesmo se a solo não interrompe).
function DuoCatalog.Preview(
	clickedSlot: number,
	members: { DuoMember },
	context: PreviewContext?
): (DuoUltimateDef?, number?, number?)
	local clicked: DuoMember? = nil
	for _, member in members do
		if member.Slot == clickedSlot then
			clicked = member
			break
		end
	end
	if clicked == nil or not isPartner(clicked) then
		return nil, nil, nil
	end
	local clickedHero = DuoCatalog.BaseHeroId(clicked.HeroId)
	local clickedFull = isActivator(clicked)
	for _, def in definitions do
		local counterpart = otherHero(def, clickedHero)
		if counterpart == nil then
			continue
		end
		local activator: DuoMember? = nil
		local partner: DuoMember? = nil
		if clickedFull then
			local found = findPartner(members, counterpart, clickedSlot)
			if found ~= nil then
				activator, partner = clicked, found
			end
		end
		if activator == nil then
			local found = findActivator(members, counterpart, clickedSlot)
			if found ~= nil then
				activator, partner = found, clicked
			end
		end
		if activator ~= nil and partner ~= nil then
			local suppressed = false
			if context ~= nil and context.BossCharging and not def.CanInterrupt then
				local interrupts = context.SoloInterrupts
				suppressed = interrupts ~= nil and interrupts[activator.Slot] == true
			end
			if not suppressed then
				return def, activator.Slot, partner.Slot
			end
		end
	end
	return nil, nil, nil
end

-- Duplas prontas para o HUD (o destaque por card deve usar `Preview`). SlotA = quem aciona (energia cheia; se os dois estão cheios, o de menor
-- slot), SlotB = parceiro. Cada herói aparece em no máximo UMA dupla por chamada (a primeira do catálogo).
function DuoCatalog.ReadyDuos(members: { DuoMember }): { ReadyDuo }
	local sorted: { DuoMember } = table.clone(members)
	table.sort(sorted, function(a: DuoMember, b: DuoMember): boolean
		return a.Slot < b.Slot
	end)
	local ready: { ReadyDuo } = {}
	local used: { [number]: boolean } = {}
	for _, def in definitions do
		local found = false
		for _, first in sorted do
			if found then
				break
			end
			if used[first.Slot] or DuoCatalog.BaseHeroId(first.HeroId) ~= def.HeroIds[1] then
				continue
			end
			for _, second in sorted do
				if used[second.Slot] or DuoCatalog.BaseHeroId(second.HeroId) ~= def.HeroIds[2] then
					continue
				end
				local activator: DuoMember? = nil
				local partner: DuoMember? = nil
				if isActivator(first) and isPartner(second) then
					activator, partner = first, second
				elseif isActivator(second) and isPartner(first) then
					activator, partner = second, first
				end
				if activator ~= nil and partner ~= nil then
					-- Os dois cheios: aciona o de menor slot (determinístico).
					if isActivator(partner) and partner.Slot < activator.Slot then
						activator, partner = partner, activator
					end
					used[activator.Slot] = true
					used[partner.Slot] = true
					table.insert(ready, { Duo = def, SlotA = activator.Slot, SlotB = partner.Slot })
					found = true
					break
				end
			end
		end
	end
	return ready
end

return table.freeze(DuoCatalog)
