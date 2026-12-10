--!strict
--[[
	Testes da lógica pura do indicador COMBO! do HUD (Agente 5).
	Rodar com: lune run tests/a5_combo_hud.spec.luau
]]

local Logic = require("../src/client/UI/ComboIndicatorLogic")
local DuoCatalog = require("../src/shared/Constants/DuoCatalog")

local passed = 0
local failed = 0

local function check(name: string, actual: any, expected: any)
	if actual == expected then
		passed += 1
	else
		failed += 1
		print(`FALHOU: {name} -> obtido {tostring(actual)}, esperado {tostring(expected)}`)
	end
end

local function card(slot: number, heroId: string, energy: number, alive: boolean?, blocked: boolean?): Logic.CardInput
	return {
		Slot = slot,
		HeroId = heroId,
		Alive = alive ~= false,
		Energy = energy,
		MaxEnergy = 100,
		Blocked = blocked == true,
	}
end

local function count(map: { [number]: Logic.Highlight }): number
	local total = 0
	for _ in map do
		total += 1
	end
	return total
end

-- ---------------------------------------------------------------------
-- Catálogo falso: Preview com a regra 100 + >= 90, duas duplas compartilhando o herói "a".
-- ---------------------------------------------------------------------

local duoAB: Logic.DuoInfo = { Id = "ab", Name = "Dupla AB", HeroIds = { "a", "b" } }
local duoAC: Logic.DuoInfo = { Id = "ac", Name = "Dupla AC", HeroIds = { "a", "c" } }
local stubDuos = { duoAB, duoAC }

local function find(members: { Logic.Member }, slot: number): Logic.Member?
	for _, member in members do
		if member.Slot == slot then
			return member
		end
	end
	return nil
end

local stub: Logic.Catalog = {
	Preview = function(
		clicked: number,
		members: { Logic.Member },
		_context: Logic.PreviewContext?
	): (Logic.DuoInfo?, number?, number?)
		local self = find(members, clicked)
		if self == nil or not self.CanAct or self.Energy < 90 then
			return nil, nil, nil
		end
		for _, duo in stubDuos do
			if table.find(duo.HeroIds, self.HeroId) ~= nil then
				for _, other in members do
					if other.Slot ~= clicked and other.CanAct and table.find(duo.HeroIds, other.HeroId) ~= nil then
						if self.Energy >= 100 and other.Energy >= 90 then
							return duo, clicked, other.Slot
						elseif other.Energy >= 100 and self.Energy >= 90 then
							return duo, other.Slot, clicked
						end
					end
				end
			end
		end
		return nil, nil, nil
	end,
	ForHero = function(heroId: string): { Logic.DuoInfo }
		local result: { Logic.DuoInfo } = {}
		for _, duo in stubDuos do
			if table.find(duo.HeroIds, heroId) ~= nil then
				table.insert(result, duo)
			end
		end
		return result
	end,
	BaseHeroId = nil,
}

-- BuildMembers
local members =
	Logic.BuildMembers({ card(3, "c", 50), card(1, "a", 100), card(2, "b", 90, false), card(4, "d", 70, true, true) })
check("members ordenados", members[1].Slot == 1 and members[2].Slot == 2 and members[4].Slot == 4, true)
check("members CanAct vivo", members[1].CanAct, true)
check("members morto não age", members[2].CanAct, false)
check("members bloqueado não age", members[4].CanAct, false)
check("members energia", members[3].Energy, 50)
local scaled =
	Logic.BuildMembers({ { Slot = 1, HeroId = "a", Alive = true, Energy = 45, MaxEnergy = 50, Blocked = false } })
check("members reescala energia", scaled[1].Energy, 90)
local garbage =
	Logic.BuildMembers({ { Slot = 1, HeroId = "a", Alive = true, Energy = 0 / 0, MaxEnergy = 0, Blocked = false } })
check("members NaN vira 0", garbage[1].Energy, 0)

-- Par pronto: 100 + 90, os dois cards destacados (clique em qualquer um dispara)
local ready = Logic.Compute({ card(1, "a", 100), card(2, "b", 90) }, stub, nil)
check("par 100+90 destaca 2 cards", count(ready), 2)
check("par: slot 1 parceiro 2", ready[1].PartnerSlot, 2)
check("par: slot 2 parceiro 1", ready[2].PartnerSlot, 1)
check("par: nome da técnica", ready[1].DuoName, "Dupla AB")
check("100+89 não", count(Logic.Compute({ card(1, "a", 100), card(2, "b", 89) }, stub, nil)), 0)
check("90+90 não", count(Logic.Compute({ card(1, "a", 90), card(2, "b", 90) }, stub, nil)), 0)
local reversed = Logic.Compute({ card(1, "a", 95), card(4, "b", 100) }, stub, nil)
check("ativador no slot maior", count(reversed), 2)
check("parceiro morto não", count(Logic.Compute({ card(1, "a", 100), card(2, "b", 100, false) }, stub, nil)), 0)
check("ativador morto não", count(Logic.Compute({ card(1, "a", 100, false), card(2, "b", 100) }, stub, nil)), 0)
check(
	"parceiro bloqueado não",
	count(Logic.Compute({ card(1, "a", 100), card(2, "b", 100, true, true) }, stub, nil)),
	0
)

-- Por card: o destaque mostra a dupla que o clique NAQUELE card dispararia
local three = Logic.Compute({ card(1, "a", 100), card(2, "b", 100), card(3, "c", 100) }, stub, nil)
check("três cheios: 3 cards com combo", count(three), 3)
check("três cheios: a clica -> primeira dupla", three[1].DuoId, "ab")
check("três cheios: b clica -> ab", three[2].DuoId, "ab")
check("três cheios: c clica -> ac com a", three[3].DuoId, "ac")
check("três cheios: c tem parceiro a (slot 1)", three[3].PartnerSlot, 1)
local fallback = Logic.Compute({ card(1, "a", 100), card(2, "b", 10), card(3, "c", 100) }, stub, nil)
check("segunda dupla assume", fallback[1].DuoId, "ac")
check("segunda dupla parceiro", fallback[1].PartnerSlot, 3)
check("b sem energia não destaca", fallback[2], nil)

-- Catálogo malicioso: acionador == parceiro é ignorado
local broken: Logic.Catalog = {
	Preview = function(): (Logic.DuoInfo?, number?, number?)
		return duoAB, 1, 1
	end,
	ForHero = stub.ForHero,
	BaseHeroId = nil,
}
check("mesmo slot ignorado", count(Logic.Compute({ card(1, "a", 100) }, broken, nil)), 0)

-- Contexto repassado ao catálogo
local seen: Logic.PreviewContext? = nil
local spy: Logic.Catalog = {
	Preview = function(
		_c: number,
		_m: { Logic.Member },
		context: Logic.PreviewContext?
	): (Logic.DuoInfo?, number?, number?)
		seen = context
		return nil, nil, nil
	end,
	ForHero = stub.ForHero,
	BaseHeroId = nil,
}
Logic.Compute({ card(1, "a", 100) }, spy, { BossCharging = true, SoloInterrupts = { [1] = true } })
check("contexto repassado", seen ~= nil and seen.BossCharging, true)

-- Remoção do destaque (energia consumida / morte) e troca
local before = Logic.Compute({ card(1, "a", 100), card(2, "b", 90) }, stub, nil)
local after = Logic.Compute({ card(1, "a", 0), card(2, "b", 0) }, stub, nil)
local removed = Logic.ChangedSlots(before, after)
check("remoção: 2 slots mudaram", #removed, 2)
check("remoção: ordenados", removed[1] == 1 and removed[2] == 2, true)
check("sem mudança", #Logic.ChangedSlots(before, before), 0)
check("aparição: 2 slots", #Logic.ChangedSlots(after, before), 2)
local alive = Logic.Compute({ card(1, "a", 100), card(2, "b", 100) }, stub, nil)
local died = Logic.Compute({ card(1, "a", 100), card(2, "b", 100, false) }, stub, nil)
check("morte remove os dois", #Logic.ChangedSlots(alive, died), 2)
check("morte: nenhum destaque", count(died), 0)

-- Same
check("Same nil nil", Logic.Same(nil, nil), true)
check("Same nil x", Logic.Same(nil, alive[1]), false)
check("Same igual", Logic.Same(alive[1], alive[1]), true)

-- Layout (mobile/estreito)
local wide = Logic.Layout(150)
local narrow = Logic.Layout(96)
check("layout largo mostra nome", wide.ShowName, true)
check("layout estreito sem nome", narrow.ShowName, false)
check("layout estreito selo menor", narrow.SealWidth < wide.SealWidth, true)
check("layout limite 120", Logic.Layout(120).ShowName, true)
check("layout limite 119", Logic.Layout(119).ShowName, false)
check("selo cabe no card estreito", narrow.SealWidth <= 96 - 12, true)

-- Dica
local function names(id: string): string
	return string.upper(id)
end
local cards = { card(1, "a", 20), card(2, "b", 20), card(3, "c", 100) }
check("dica: primeira dupla com parceiro no time", Logic.HintFor(1, cards, stub, {}, names), "Dupla: B - Dupla AB")
check("dica: b só tem dupla com a", Logic.HintFor(2, cards, stub, {}, names), "Dupla: A - Dupla AB")
check("dica: sem parceiro no time", Logic.HintFor(1, { card(1, "a", 0), card(2, "z", 0) }, stub, {}, names), "")
check("dica: dupla pronta não dica", Logic.HintFor(1, cards, stub, { [1] = ready[1] }, names), "")
check("dica: slot inexistente", Logic.HintFor(9, cards, stub, {}, names), "")
check("dica: herói sem dupla", Logic.HintFor(1, { card(1, "q", 0), card(2, "b", 0) }, stub, {}, names), "")

-- ---------------------------------------------------------------------
-- Catálogo real (DuoCatalog.Preview): mesma regra do servidor
-- ---------------------------------------------------------------------

local BLAZE, BRINE, VOLT = "cinder_apprentice", "brine_guardian", "lumen_cadet"
local RUNE, CHRONO = "rune_tinkerer", "chrono_weaver"

local real = Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 90) }, DuoCatalog, nil)
check("real: 100+90 pronta nos dois cards", count(real), 2)
check("real: nome da técnica", real[1].DuoName, "Steam Eruption")
check(
	"real: parceiro 95 destaca os dois",
	count(Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 95) }, DuoCatalog, nil)),
	2
)
check("real: 100+89 não", count(Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 89) }, DuoCatalog, nil)), 0)
check("real: morto não", count(Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 100, false) }, DuoCatalog, nil)), 0)
check(
	"real: atordoado não",
	count(Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 100, true, true) }, DuoCatalog, nil)),
	0
)
check(
	"real: despertado = base",
	count(Logic.Compute({ card(1, BLAZE .. "_awakened", 100), card(2, BRINE, 95) }, DuoCatalog, nil)),
	2
)

-- Blaze em duas duplas com Blaze/Brine/Volt cheios: cada card mostra o que o clique dispararia
local trio = Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 100), card(3, VOLT, 100) }, DuoCatalog, nil)
check("real trio: 3 cards com combo", count(trio), 3)
check("real trio: Blaze -> Steam Eruption (prioridade)", trio[1].DuoName, "Steam Eruption")
check("real trio: Blaze com Brine", trio[1].PartnerSlot, 2)
check("real trio: Brine -> Steam Eruption", trio[2].DuoName, "Steam Eruption")
check("real trio: Volt -> Plasma Cross", trio[3].DuoName, "Plasma Cross")
check("real trio: Volt com Blaze", trio[3].PartnerSlot, 1)
-- Brine a 95: o parceiro também mostra COMBO e a dupla é a mesma
local trio95 = Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 95), card(3, VOLT, 100) }, DuoCatalog, nil)
check("real trio95: Brine destaca Steam Eruption", trio95[2].DuoName, "Steam Eruption")

-- Chefe carregando: Chrono (solo interrompe) cai na solo; Rune (solo não interrompe) mantém a dupla
local team = { card(1, RUNE, 100), card(2, CHRONO, 100) }
local charging: Logic.PreviewContext = { BossCharging = true, SoloInterrupts = { [1] = false, [2] = true } }
local idle: Logic.PreviewContext = { BossCharging = false, SoloInterrupts = { [1] = false, [2] = true } }
local withBoss = Logic.Compute(team, DuoCatalog, charging)
check("real chefe: Chrono sem COMBO (mantém INTERRUPT solo)", withBoss[2], nil)
check("real chefe: Rune mantém COMBO", withBoss[1] ~= nil and withBoss[1].DuoName == "Moonrune Dome", true)
local noBoss = Logic.Compute(team, DuoCatalog, idle)
check("real sem chefe: os dois com COMBO", count(noBoss), 2)
-- Telegraph começa/termina: o destaque aparece e some
check("telegraph: início remove 1 card", #Logic.ChangedSlots(noBoss, withBoss), 1)
check("telegraph: fim devolve 1 card", #Logic.ChangedSlots(withBoss, noBoss), 1)
-- Dupla que interrompe vale com chefe carregando
local aegis = Logic.Compute(
	{ card(1, "forge_warden", 100), card(2, "aurum_sentinel", 100) },
	DuoCatalog,
	{ BossCharging = true, SoloInterrupts = { [1] = true, [2] = true } }
)
check("real chefe: dupla que interrompe vale", count(aegis), 2)

-- Morte remove
local dead = Logic.Compute({ card(1, BLAZE, 100), card(2, BRINE, 100, false), card(3, VOLT, 100) }, DuoCatalog, nil)
check("real morte: Brine morto, Blaze+Volt seguem", count(dead), 2)
check("real morte: Blaze -> Plasma Cross", dead[1].DuoName, "Plasma Cross")

local realHint = Logic.HintFor(1, { card(1, BLAZE, 10), card(2, BRINE, 10) }, DuoCatalog, {}, names)
check("real: dica traz parceiro e técnica", realHint, `Dupla: {string.upper(BRINE)} - Steam Eruption`)

print(`a5_combo_hud: {passed} passaram, {failed} falharam`)
if failed > 0 then
	error("a5_combo_hud: testes falharam")
end
