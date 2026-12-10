--!strict
--[[
	ComboIndicatorLogic.luau — Lógica pura do indicador COMBO! dos cards de Ultimate (Agente 5).

	Só APRESENTAÇÃO: o servidor decide e solta a Ultimate Combinada. Aqui o cliente apenas monta a lista de
	membros a partir do estado local (HP/energia/status dos 4 heróis), pergunta ao DuoCatalog quais duplas
	estão prontas e decide quais cards destacar.

	Sem Instances e sem require de módulos do jogo (o catálogo entra por injeção): roda no Lune.
	Veja tests/a5_combo_hud.spec.luau.
]]

-- Forma mínima de uma dupla (DuoUltimateDef é compatível).
export type DuoInfo = {
	Id: string,
	Name: string,
	HeroIds: { string },
}

-- Mesma forma de DuoCatalog.DuoMember.
export type Member = {
	Slot: number,
	HeroId: string,
	Alive: boolean,
	Energy: number,
	CanAct: boolean,
}

-- Mesma forma de DuoCatalog.PreviewContext.
export type PreviewContext = {
	BossCharging: boolean,
	SoloInterrupts: { [number]: boolean }?,
}

-- O que o HUD sabe de cada card (energia absoluta + máxima do snapshot).
export type CardInput = {
	Slot: number,
	HeroId: string, -- DefId do snapshot (forma despertada = herói base)
	Alive: boolean,
	Energy: number,
	MaxEnergy: number,
	Blocked: boolean, -- atordoado/congelado/silenciado
}

export type Highlight = {
	DuoId: string,
	DuoName: string,
	PartnerSlot: number,
}

-- API do DuoCatalog usada aqui (injetada).
export type Catalog = {
	-- O que um clique manual em `clickedSlot` dispararia: (dupla, slot do acionador, slot do parceiro).
	Preview: (clickedSlot: number, members: { Member }, context: PreviewContext?) -> (DuoInfo?, number?, number?),
	ForHero: (heroId: string) -> { DuoInfo },
	-- Forma despertada -> herói base (opcional; sem ela o HeroId já deve ser o base).
	BaseHeroId: ((heroId: string) -> string)?,
}

export type SealLayout = {
	SealWidth: number,
	SealHeight: number,
	ShowName: boolean,
	NameHeight: number,
}

-- Escala de energia que o DuoCatalog espera (GameConstants.Duo.ActivatorEnergy = energia cheia).
local ENERGY_SCALE = 100

local ComboIndicatorLogic = {}

-- Cards estreitos (celular) mostram só o selo; a linha com o nome da técnica some.
ComboIndicatorLogic.NameMinCardWidth = 120

local function isFinite(value: number): boolean
	return value == value and value > -math.huge and value < math.huge
end

-- Monta os DuoMember (ordenados por slot) a partir dos cards. CanAct = vivo e sem bloqueio de status.
function ComboIndicatorLogic.BuildMembers(cards: { CardInput }): { Member }
	local members: { Member } = {}
	for _, card in cards do
		local maxEnergy = if isFinite(card.MaxEnergy) and card.MaxEnergy > 0 then card.MaxEnergy else ENERGY_SCALE
		local energy = if isFinite(card.Energy) then math.max(0, card.Energy) else 0
		table.insert(members, {
			Slot = card.Slot,
			HeroId = card.HeroId,
			Alive = card.Alive,
			-- Multiplicar antes de dividir mantém inteiros exatos (90 * 100 / 100 = 90).
			Energy = energy * ENERGY_SCALE / maxEnergy,
			CanAct = card.Alive and not card.Blocked,
		})
	end
	table.sort(members, function(a: Member, b: Member)
		return a.Slot < b.Slot
	end)
	return members
end

-- Slot -> destaque. Um card tem COMBO! se um clique NELE dispararia a dupla (mesma função do servidor:
-- clique no acionador com energia cheia ou no parceiro com >= 90%). Com chefe carregando e a Ultimate solo
-- interrompendo, o Preview devolve nil e o card mantém o indicador de INTERRUPT da solo.
function ComboIndicatorLogic.Compute(
	cards: { CardInput },
	catalog: Catalog,
	context: PreviewContext?
): { [number]: Highlight }
	local result: { [number]: Highlight } = {}
	local members = ComboIndicatorLogic.BuildMembers(cards)
	for _, card in cards do
		local duo, activator, partner = catalog.Preview(card.Slot, members, context)
		if duo ~= nil and activator ~= nil and partner ~= nil and activator ~= partner then
			local other = if activator == card.Slot then partner else activator
			if other ~= card.Slot then
				result[card.Slot] = { DuoId = duo.Id, DuoName = duo.Name, PartnerSlot = other }
			end
		end
	end
	return result
end

function ComboIndicatorLogic.Same(a: Highlight?, b: Highlight?): boolean
	if a == nil or b == nil then
		return a == nil and b == nil
	end
	return a.DuoId == b.DuoId and a.PartnerSlot == b.PartnerSlot and a.DuoName == b.DuoName
end

-- Slots (ordenados) cujo destaque mudou entre dois estados: ligou, desligou ou trocou de dupla/parceiro.
function ComboIndicatorLogic.ChangedSlots(old: { [number]: Highlight }, new: { [number]: Highlight }): { number }
	local seen: { [number]: boolean } = {}
	local changed: { number } = {}
	for slot, highlight in old do
		seen[slot] = true
		if not ComboIndicatorLogic.Same(highlight, new[slot]) then
			table.insert(changed, slot)
		end
	end
	for slot, highlight in new do
		if not seen[slot] and not ComboIndicatorLogic.Same(old[slot], highlight) then
			table.insert(changed, slot)
		end
	end
	table.sort(changed)
	return changed
end

-- Tamanho do selo e se cabe a linha do nome (em unidades de design). Cards estreitos: selo menor, sem nome.
function ComboIndicatorLogic.Layout(cardWidth: number): SealLayout
	local narrow = cardWidth < ComboIndicatorLogic.NameMinCardWidth
	return {
		SealWidth = if narrow then 60 else 68,
		SealHeight = 24,
		ShowName = not narrow,
		NameHeight = 24,
	}
end

-- Dica de card: "Dupla: <parceiro> <técnica>" para a primeira dupla do herói cujo parceiro está no time.
-- Vazio se não há dupla possível, ou se a dupla já está pronta (o selo COMBO! já diz tudo).
function ComboIndicatorLogic.HintFor(
	slot: number,
	cards: { CardInput },
	catalog: Catalog,
	highlights: { [number]: Highlight },
	nameOf: (heroId: string) -> string
): string
	if highlights[slot] ~= nil then
		return ""
	end
	local own: CardInput? = nil
	for _, card in cards do
		if card.Slot == slot then
			own = card
			break
		end
	end
	if own == nil then
		return ""
	end
	local normalize = catalog.BaseHeroId
	local function baseOf(heroId: string): string
		return if normalize ~= nil then normalize(heroId) else heroId
	end
	local ownBase = baseOf(own.HeroId)
	for _, duo in catalog.ForHero(own.HeroId) do
		for _, card in cards do
			local cardBase = baseOf(card.HeroId)
			if card.Slot ~= slot and cardBase ~= ownBase and table.find(duo.HeroIds, cardBase) ~= nil then
				return `Dupla: {nameOf(cardBase)} - {duo.Name}`
			end
		end
	end
	return ""
end

return ComboIndicatorLogic
