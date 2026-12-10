--!strict
--[[
	Testes da lógica pura do palco (Agente 4, Fase 3.5): estilos, perfil/orçamento de VFX, curvas, geometria,
	layout do cut-in duplo e a regra de envio de Ultimate (UltimateGate). Rodar: lune run tests/a4_stage_fx.spec.luau
]]

local StageFxPlan = require("../src/client/Controllers/StageFxPlan")
local UltimateGate = require("../src/client/Controllers/UltimateGate")
local AssetRegistry = require("../src/shared/Modules/AssetRegistry")
local CombatStyleCatalog = require("../src/shared/Constants/CombatStyleCatalog")
local DuoCatalog = require("../src/shared/Constants/DuoCatalog")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local AwakeningCatalog = require("../src/shared/Constants/AwakeningCatalog")
local EnemyCatalog = require("../src/shared/Constants/EnemyCatalog")
local PetCatalog = require("../src/shared/Constants/PetCatalog")
local GameConstants = require("../src/shared/Constants/GameConstants")
local WorldLayout = require("../src/shared/Modules/WorldLayout")

local passed = 0
local failed = 0
local function check(name: string, condition: boolean)
	if condition then
		passed += 1
	else
		failed += 1
		print("FALHOU: " .. name)
	end
end

local function near(a: number, b: number, tolerance: number): boolean
	return math.abs(a - b) <= tolerance
end

-- ---------------------------------------------------------------------
-- Estilos: fallback e catálogo
-- ---------------------------------------------------------------------

check("chefe e sempre Heavy", StageFxPlan.ResolveAttackStyle("Melee", false, true) == "Heavy")
check("pet sem catalogo e Ranged", StageFxPlan.ResolveAttackStyle(nil, true, false) == "Ranged")
check("inimigo sem catalogo e Melee", StageFxPlan.ResolveAttackStyle(nil, false, false) == "Melee")
check("catalogo vence para heroi", StageFxPlan.ResolveAttackStyle("Support", false, false) == "Support")
check("estilo invalido cai no fallback", StageFxPlan.ResolveAttackStyle("Foo", false, false) == "Melee")
check("ult invalida: chefe XBurst", StageFxPlan.ResolveUltimateStyle("Foo", true) == "XBurst")
check("ult invalida: heroi Strike", StageFxPlan.ResolveUltimateStyle(nil, false) == "Strike")
check("ult valida mantida", StageFxPlan.ResolveUltimateStyle("Dome", true) == "Dome")

local attackStyles = { Melee = true, Ranged = true, Heavy = true, Support = true }
for _, id in HeroCatalog.Order do
	local style = CombatStyleCatalog.GetAttackStyle(id)
	check("estilo de ataque valido " .. id, attackStyles[style] == true)
	local resolved = StageFxPlan.ResolveAttackStyle(style, false, false)
	check("heroi usa o estilo do catalogo " .. id, resolved == style)
end
for _, id in PetCatalog.Order do
	check(
		"pet Ranged " .. id,
		StageFxPlan.ResolveAttackStyle(CombatStyleCatalog.GetPetAttackStyle(id), true, false) == "Ranged"
	)
end
for _, id in EnemyCatalog.Order do
	local def = EnemyCatalog.ById[id]
	local resolved = StageFxPlan.ResolveAttackStyle(CombatStyleCatalog.GetEnemyAttackStyle(id), false, def.IsBoss)
	check("inimigo estilo valido " .. id, attackStyles[resolved] == true)
	if def.IsBoss then
		check("chefe Heavy " .. id, resolved == "Heavy")
	end
end

local function checkSkill(skillId: string, def: any)
	local style = CombatStyleCatalog.GetUltimateStyle(skillId, def)
	local plan = StageFxPlan.UltimatePlan(style)
	check("plano da ult " .. skillId, plan ~= nil and plan.Hitstop >= 0 and plan.Shake > 0)
end
for _, id in HeroCatalog.Order do
	checkSkill(HeroCatalog.ById[id].Ultimate.Id, HeroCatalog.ById[id].Ultimate)
end
for _, id in AwakeningCatalog.Order do
	local ultimate = AwakeningCatalog.ById[id].Ultimate
	if ultimate ~= nil then
		checkSkill(ultimate.Id, ultimate)
	end
end
for _, id in EnemyCatalog.Order do
	local ultimate = EnemyCatalog.ById[id].Ultimate
	if ultimate ~= nil then
		checkSkill(ultimate.Id, ultimate)
	end
end

-- Estilo -> ingredientes de VFX
local multi = StageFxPlan.UltimatePlan("MultiSlash")
local rain = StageFxPlan.UltimatePlan("ElementRain")
local pillars = StageFxPlan.UltimatePlan("Pillars")
local dome = StageFxPlan.UltimatePlan("Dome")
local strike = StageFxPlan.UltimatePlan("Strike")
local xburst = StageFxPlan.UltimatePlan("XBurst")
check("MultiSlash: cortes em X + avanco", multi.Slashes >= 2 and multi.Cross and multi.Dash and multi.Column == "None")
check("ElementRain: colunas caem", rain.Column == "Fall" and rain.Slashes == 0 and not rain.Dash)
check("Pillars: colunas sobem + onda", pillars.Column == "Rise" and pillars.Shockwave)
check(
	"Dome: casco sem colunas e sem dano",
	dome.Dome and dome.Column == "None" and dome.Slashes == 0 and dome.Hitstop == 0
)
check("Strike: golpe central", strike.Column == "Fall" and strike.Shockwave and not strike.Cross)
check("XBurst: explosao + X", xburst.CenterBurst and xburst.Cross and xburst.Shockwave)
check("plano desconhecido = Strike", StageFxPlan.UltimatePlan("Foo").Column == strike.Column)

-- VFX existentes no registro
for _, element in { "Fire", "Water", "Nature", "Light", "Dark", "Foo" } do
	local key = StageFxPlan.ElementVfxKey(element)
	local spec = AssetRegistry.GetVfx(key)
	check("vfx do elemento existe " .. element, spec ~= nil and spec.Image ~= "")
end
check("fogo -> fire_pillar", StageFxPlan.ElementVfxKey("Fire") == "fire_pillar")
check("luz -> lightning_strike", StageFxPlan.ElementVfxKey("Light") == "lightning_strike")
check("trevas -> eclipse_burst", StageFxPlan.ElementVfxKey("Dark") == "eclipse_burst")
check(
	"tinta so quando a arte nao e nativa",
	not StageFxPlan.VfxNeedsTint("fire_pillar", "Fire") and StageFxPlan.VfxNeedsTint("anime_slash", "Fire")
)
check("chave desconhecida nao recebe tinta", not StageFxPlan.VfxNeedsTint("foo", "Fire"))
check("feixe so para Luz", StageFxPlan.UsesBeam("Light") and not StageFxPlan.UsesBeam("Fire"))
for _, key in { "fire_pillar", "lightning_strike", "eclipse_burst", "anime_slash" } do
	local ax, ay = StageFxPlan.VfxAnchor(key)
	check("ancora valida " .. key, ax >= 0 and ax <= 1 and ay >= 0 and ay <= 1 and AssetRegistry.GetVfx(key) ~= nil)
end

for _, duo in DuoCatalog.All do
	local plan = StageFxPlan.UltimatePlan(duo.Style)
	check("duo com plano " .. duo.Id, plan.Hitstop >= 0)
	for _, key in duo.VfxKeys do
		local spec = AssetRegistry.GetVfx(key)
		check(`duo {duo.Id} vfx {key} existe`, spec ~= nil and spec.Image ~= "")
	end
	local first, second = StageFxPlan.DuoVfxKeys(duo.VfxKeys, "Fire", "Water")
	check("duo duas chaves " .. duo.Id, AssetRegistry.GetVfx(first) ~= nil and AssetRegistry.GetVfx(second) ~= nil)
end
local fallbackA, fallbackB = StageFxPlan.DuoVfxKeys({}, "Fire", "Dark")
check("duo sem chaves usa elementos", fallbackA == "fire_pillar" and fallbackB == "eclipse_burst")
local singleA, singleB = StageFxPlan.DuoVfxKeys({ "anime_slash" }, "Fire", "Dark")
check("duo com 1 chave repete a chave", singleA == "anime_slash" and singleB == "anime_slash")

-- ---------------------------------------------------------------------
-- Perfil por velocidade/tela e orcamento de VFX
-- ---------------------------------------------------------------------

local disableAt = GameConstants.Duo.DisableSecondaryVfxAtSpeed
check("1x em tela grande = Full", StageFxPlan.TierFor(1, disableAt, false, 1080) == "Full")
check("2x ainda Full", StageFxPlan.TierFor(2, disableAt, false, 1080) == "Full")
check("3x = Minimal", StageFxPlan.TierFor(3, disableAt, false, 1080) == "Minimal")
check("tela pequena = Reduced", StageFxPlan.TierFor(1, disableAt, false, 375) == "Reduced")
check("movimento reduzido = Reduced", StageFxPlan.TierFor(1, disableAt, true, 1080) == "Reduced")
check("3x vence tela pequena", StageFxPlan.TierFor(3, disableAt, true, 375) == "Minimal")

local full = StageFxPlan.Profile("Full")
local reduced = StageFxPlan.Profile("Reduced")
local minimal = StageFxPlan.Profile("Minimal")
check(
	"Minimal descarta rastros, speedlines, dim e secundarios",
	minimal.Afterimages == 0 and minimal.Speedlines == 0 and not minimal.Dim and not minimal.SecondaryVfx
)
check("Minimal mantem cut-in curto", minimal.CutInSeconds > 0 and minimal.CutInSeconds < full.CutInSeconds)
check("Minimal duo curto", minimal.DuoCutInSeconds > 0 and minimal.DuoCutInSeconds < reduced.DuoCutInSeconds)
check(
	"Reduced entre Full e Minimal",
	full.Afterimages > reduced.Afterimages and reduced.Afterimages > minimal.Afterimages
)
check(
	"Reduced menos linhas que Full",
	reduced.Speedlines < full.Speedlines and reduced.MaxTargetsWithVfx <= full.MaxTargetsWithVfx
)
check(
	"atraso da combinada decresce",
	full.DuoEffectDelay > reduced.DuoEffectDelay and reduced.DuoEffectDelay > minimal.DuoEffectDelay
)

check("FxTime 1x inalterado", StageFxPlan.FxTime(1, 1) == 1)
check(
	"FxTime encurta com a velocidade",
	StageFxPlan.FxTime(1, 2) < 1 and StageFxPlan.FxTime(1, 3) < StageFxPlan.FxTime(1, 2)
)
check(
	"FxTime limita velocidade",
	StageFxPlan.FxTime(1, 99) == StageFxPlan.FxTime(1, 3) and StageFxPlan.FxTime(1, 0) == 1
)

local budget = StageFxPlan.NewBudget(GameConstants.Duo.MaxVfxPerSecond)
local allowed = 0
for _ = 1, 100 do
	if StageFxPlan.TryConsume(budget, 10.0, 1, false) then
		allowed += 1
	end
end
check("orcamento limita a MaxVfxPerSecond", allowed == GameConstants.Duo.MaxVfxPerSecond)
check("descartes contados", budget.Dropped == 100 - allowed)
check("essencial sempre passa", StageFxPlan.TryConsume(budget, 10.5, 1, true))
check("secundario continua barrado na mesma janela", not StageFxPlan.TryConsume(budget, 10.6, 1, false))
check("janela seguinte libera", StageFxPlan.TryConsume(budget, 11.1, 1, false))
check("relogio que volta reinicia a janela", StageFxPlan.TryConsume(budget, 3.0, 1, false))
local essentialBudget = StageFxPlan.NewBudget(2)
StageFxPlan.TryConsume(essentialBudget, 1, 1, true)
StageFxPlan.TryConsume(essentialBudget, 1.1, 1, true)
check("essenciais ocupam espaco e barram secundarios", not StageFxPlan.TryConsume(essentialBudget, 1.2, 1, false))

-- B7: consultar nao desconta; so Consume (efeito realmente desenhado) ocupa o orcamento.
local lazy = StageFxPlan.NewBudget(2)
for _ = 1, 10 do
	check("CanConsume nao desconta", StageFxPlan.CanConsume(lazy, 5.0, 1, false))
end
check("Count intacto apos consultas", lazy.Count == 0 and lazy.Dropped == 0)
StageFxPlan.Consume(lazy, 5.1, 1)
StageFxPlan.Consume(lazy, 5.2, 1)
check("Consume ocupa o orcamento", lazy.Count == 2)
check(
	"CanConsume barra e conta descarte quando cheio",
	not StageFxPlan.CanConsume(lazy, 5.3, 1, false) and lazy.Dropped == 1
)
check("CanConsume essencial passa cheio e nao desconta", StageFxPlan.CanConsume(lazy, 5.4, 1, true) and lazy.Count == 2)
check(
	"Consume rola a janela",
	(function(): boolean
		StageFxPlan.Consume(lazy, 6.5, 1)
		return lazy.Count == 1
	end)()
)

-- B8: Completed de launch antigo e ignorado.
check("completion valida", StageFxPlan.AcceptCompletion(true, 7, 7, true))
check("completion de launch antigo ignorada", not StageFxPlan.AcceptCompletion(true, 8, 7, true))
check("completion cancelada ignorada", not StageFxPlan.AcceptCompletion(true, 7, 7, false))
check("completion sem item ocupado ignorada", not StageFxPlan.AcceptCompletion(false, 7, 7, true))

-- ---------------------------------------------------------------------
-- Curvas de pose
-- ---------------------------------------------------------------------

local function inRange(value: number, low: number, high: number): boolean
	return value >= low - 1e-9 and value <= high + 1e-9
end
local previous = 0.0
local melee = true
local dash = true
for step = 0, 100 do
	local p = step / 100
	local m = StageFxPlan.MeleeCurve(p)
	local d = StageFxPlan.DashCurve(p)
	melee = melee and inRange(m, 0, 1)
	dash = dash and inRange(d, 0, 1)
	if p <= 0.25 then
		melee = melee and m >= previous - 1e-9
	end
	previous = m
end
check("MeleeCurve limitada a 0..1 e crescente na ida", melee)
check("DashCurve limitada a 0..1", dash)
check(
	"curvas zeram nas pontas",
	StageFxPlan.MeleeCurve(0) == 0 and StageFxPlan.MeleeCurve(1) == 0 and StageFxPlan.DashCurve(1) == 0
)
check("Melee alcanca o alvo na ida e segura", StageFxPlan.MeleeCurve(0.25) > 0.99 and StageFxPlan.MeleeCurve(0.35) == 1)
check("Dash segura mais que Melee", StageFxPlan.DashCurve(0.6) == 1 and StageFxPlan.MeleeCurve(0.6) < 1)

local poseOk = true
for step = 0, 100 do
	local p = step / 100
	local back, lean, squash = StageFxPlan.RangedPose(p)
	poseOk = poseOk and inRange(back, -1, 1) and inRange(lean, -10, 10) and inRange(squash, 0, 0.2)
	local height, forward, land = StageFxPlan.HeavyPose(p)
	poseOk = poseOk and inRange(height, 0, 1) and inRange(forward, 0, 1) and inRange(land, 0, 0.2)
	poseOk = poseOk and inRange(StageFxPlan.SupportPose(p), 0, 1)
end
check("poses ficam dentro dos limites", poseOk)
local _, landForward = StageFxPlan.HeavyPose(StageFxPlan.HeavyLandFraction)
local landHeight = StageFxPlan.HeavyPose(StageFxPlan.HeavyLandFraction)
check("pesado pousa no instante do pouso", near(landHeight, 0, 1e-6) and near(landForward, 1, 1e-6))
check("pesado sobe antes de pousar", StageFxPlan.HeavyPose(StageFxPlan.HeavyLandFraction * 0.5) > 0.9)
local backWind = StageFxPlan.RangedPose(StageFxPlan.RangedFireFraction - 0.001)
local _, leanFire = StageFxPlan.RangedPose(StageFxPlan.RangedFireFraction + 0.14)
check("disparo recua antes e inclina para a frente depois", backWind > 0.95 and leanFire > 3)
check("suporte flutua no meio", StageFxPlan.SupportPose(0.5) > 0.99)

for _, count in { 1, 2, 3 } do
	local steps = StageFxPlan.AfterimageSchedule(count, 0.34)
	check("rastros: quantidade " .. count, #steps == count)
	local ordered = true
	for index, step in steps do
		ordered = ordered
			and step.Fraction > 0
			and step.Fraction < 1
			and step.Delay > 0
			and step.Delay <= 0.34 * 0.25 + 1e-9
		if index > 1 then
			ordered = ordered and step.Delay > steps[index - 1].Delay and step.Fraction > steps[index - 1].Fraction
		end
	end
	check("rastros ordenados e dentro da ida " .. count, ordered)
end
check("sem rastros", #StageFxPlan.AfterimageSchedule(0, 0.34) == 0)
check("MeleeTimeAt inverte a curva", near(StageFxPlan.MeleeCurve(StageFxPlan.MeleeTimeAt(0.5)), 0.5, 1e-6))

check(
	"projetil entre 0,10 e 0,22 s (1x)",
	StageFxPlan.TravelSeconds(10, 1920, 1) == 0.1 and StageFxPlan.TravelSeconds(9999, 1920, 1) == 0.22
)
check("projetil mais rapido em 2x", StageFxPlan.TravelSeconds(900, 1920, 2) < StageFxPlan.TravelSeconds(900, 1920, 1))

-- ---------------------------------------------------------------------
-- Feixe de relampago: os extremos do eixo da arte caem em (x0,y0) e (x1,y1)
-- ---------------------------------------------------------------------

local function imagePoint(placement: StageFxPlan.BeamPlacement, px: number, py: number): (number, number)
	local rotation = math.rad(placement.Rotation)
	local ox = (px - 192) / 384 * placement.Size
	local oy = (py - 192) / 384 * placement.Size
	return placement.X + ox * math.cos(rotation) - oy * math.sin(rotation),
		placement.Y + ox * math.sin(rotation) + oy * math.cos(rotation)
end
for _, case in { { 100, 500, 700, 480 }, { 1500, 480, 300, 520 }, { 400, 300, 400, 700 }, { 0, 0, 10, 10 } } do
	local placement = StageFxPlan.BeamPlacement(case[1], case[2], case[3], case[4])
	local sx, sy = imagePoint(placement, 48, 40)
	local ex, ey = imagePoint(placement, 262, 335)
	check(`feixe liga origem ({case[1]},{case[2]})`, near(sx, case[1], 0.5) and near(sy, case[2], 0.5))
	check(`feixe liga alvo ({case[3]},{case[4]})`, near(ex, case[3], 0.5) and near(ey, case[4], 0.5))
	check("feixe com tamanho positivo", placement.Size > 0)
end

-- ---------------------------------------------------------------------
-- Cut-in duplo: dentro das zonas do HUD e da barra esquerda
-- ---------------------------------------------------------------------

local stage = WorldLayout.Stage
for _, resolution in { { 1544, 772 }, { 667, 375 }, { 1920, 1080 }, { 1024, 768 }, { 2560, 1080 }, { 812, 375 } } do
	local width, height = resolution[1], resolution[2]
	local layout = StageFxPlan.DuoLayout(width, height, stage.LeftBar, stage.TopHud, stage.BottomHud)
	local label = `{width}x{height}`
	local topLimit = height * stage.TopHud
	local bottomLimit = height * (1 - stage.BottomHud)
	check("faixa A abaixo do HUD do topo " .. label, layout.BandAY >= topLimit)
	check("faixa B acima do HUD do rodape " .. label, layout.BandBY + layout.BandHeight <= bottomLimit)
	check("faixas nao se sobrepoem " .. label, layout.BandBY >= layout.BandAY + layout.BandHeight)
	check(
		"retrato A fora da barra esquerda " .. label,
		layout.PortraitAX - layout.PortraitSize * 0.5 >= width * stage.LeftBar
	)
	check("retrato B dentro da tela " .. label, layout.PortraitBX + layout.PortraitSize * 0.5 <= width)
	check(
		"retratos nao se cruzam " .. label,
		layout.PortraitAX + layout.PortraitSize * 0.5 < layout.PortraitBX - layout.PortraitSize * 0.5
	)
	check(
		"retratos cabem nas faixas " .. label,
		layout.PortraitABottom - layout.PortraitSize >= topLimit - height * 0.03
			and layout.PortraitBBottom <= bottomLimit + height * 0.03
	)
	check(
		"titulo no centro e dentro da tela " .. label,
		layout.TitleX == width * 0.5
			and layout.TitleX - layout.TitleWidth * 0.5 >= 0
			and layout.TitleX + layout.TitleWidth * 0.5 <= width
	)
	check(
		"titulo entre as faixas " .. label,
		layout.TitleY > layout.BandAY and layout.TitleY < layout.BandBY + layout.BandHeight
	)
	check("nomes legiveis " .. label, layout.NameSize >= 12 and layout.NameAX < layout.NameBX)
end

-- ---------------------------------------------------------------------
-- UltimateGate: parceiro de dupla pronta pode clicar com 90-99%
-- ---------------------------------------------------------------------

type Combatant = UltimateGate.CombatantLike
local function member(heroId: string, energy: number, alive: boolean?, statuses: { [string]: boolean }?): Combatant
	return {
		Alive = alive ~= false,
		Energy = energy,
		Statuses = statuses or {},
		Snapshot = { DefId = heroId, MaxEnergy = 100 },
	}
end
local heroSlots = GameConstants.Team.HeroSlots
-- Mesmo cálculo do StateController: Ultimate solo do herói com CanInterrupt e alvo hostil.
local function interruptsOf(combatant: Combatant): boolean
	local hero = HeroCatalog.ById[combatant.Snapshot.DefId]
	return hero ~= nil and UltimateGate.SoloInterrupts(hero.Ultimate.CanInterrupt, hero.Ultimate.Target)
end
local function canSend(slot: number, combatants: { [number]: Combatant }, bossCharging: boolean?): boolean
	return UltimateGate.CanSend(
		slot,
		combatants,
		heroSlots,
		bossCharging == true,
		interruptsOf,
		DuoCatalog.Preview :: UltimateGate.PreviewFn
	)
end
local function previewOf(
	slot: number,
	combatants: { [number]: Combatant },
	bossCharging: boolean?
): (string?, number?, number?)
	local def, activator, partner = UltimateGate.Preview(
		slot,
		combatants,
		heroSlots,
		bossCharging == true,
		interruptsOf,
		DuoCatalog.Preview :: UltimateGate.PreviewFn
	)
	return if def ~= nil then (def :: any).Id else nil, activator, partner
end

local pair: { [number]: Combatant } = {
	[1] = member("cinder_apprentice", 100),
	[2] = member("lumen_cadet", 95),
	[3] = member("forge_warden", 40),
	[4] = member("rune_tinkerer", 99),
}
check("ativador com energia cheia envia", canSend(1, pair))
check("parceiro 95% de dupla pronta envia", canSend(2, pair))
check("heroi sem dupla e sem energia nao envia", not canSend(3, pair))
check("heroi 99% sem parceiro pronto nao envia", not canSend(4, pair))
check("slot inexistente nao envia", not canSend(5, pair) and not canSend(9, pair))
local previewId, activatorSlot, partnerSlot = previewOf(2, pair)
check(
	"Preview do parceiro devolve a dupla, o acionador e o parceiro",
	previewId ~= nil and activatorSlot == 1 and partnerSlot == 2
)
check("Preview do acionador devolve a mesma dupla", select(1, previewOf(1, pair)) == previewId)
check("Preview sem dupla = nil", previewOf(3, pair) == nil and previewOf(9, pair) == nil)

local at90: { [number]: Combatant } = { [1] = member("cinder_apprentice", 100), [2] = member("lumen_cadet", 90) }
local at89: { [number]: Combatant } = { [1] = member("cinder_apprentice", 100), [2] = member("lumen_cadet", 89) }
check("parceiro 90% envia", canSend(2, at90))
check("parceiro 89% nao envia", not canSend(2, at89))
check("ativador cheio ainda envia a ult solo com parceiro em 89%", canSend(1, at89))

local stunned: { [number]: Combatant } = {
	[1] = member("cinder_apprentice", 100),
	[2] = member("lumen_cadet", 95, true, { Stun = true }),
}
check("parceiro atordoado nao libera a dupla", not canSend(2, stunned))
for _, effect in { "Freeze", "Silence" } do
	local blocked: { [number]: Combatant } = {
		[1] = member("cinder_apprentice", 100),
		[2] = member("lumen_cadet", 95, true, { [effect] = true }),
	}
	check("parceiro com " .. effect .. " nao libera", not canSend(2, blocked))
end
local silencedActivator: { [number]: Combatant } = {
	[1] = member("cinder_apprentice", 100, true, { Silence = true }),
	[2] = member("lumen_cadet", 95),
}
check("ativador silenciado ainda envia (energia cheia: o servidor decide)", canSend(1, silencedActivator))
check("parceiro de ativador silenciado nao envia", not canSend(2, silencedActivator))
local deadPartner: { [number]: Combatant } = {
	[1] = member("cinder_apprentice", 100),
	[2] = member("lumen_cadet", 95, false),
}
check("parceiro morto nao envia", not canSend(2, deadPartner))
local petAndEnemy: { [number]: Combatant } = {
	[1] = member("cinder_apprentice", 100),
	[5] = member("cog_beetle", 95),
	[6] = member("lumen_cadet", 95),
}
check("pet e inimigos nao entram em duplas", not canSend(5, petAndEnemy) and not canSend(6, petAndEnemy))
check("membros so dos slots de heroi", #UltimateGate.BuildMembers(petAndEnemy, heroSlots) == 1)

-- Chefe carregando: a dupla que NAO interrompe nao substitui a solo que interrompe (regra A2 do DuoCatalog).
local moonrune = DuoCatalog.Get("moonrune_dome")
check("moonrune_dome nao interrompe", moonrune ~= nil and not moonrune.CanInterrupt)
local support: { [number]: Combatant } = {
	[1] = member("chrono_weaver", 100),
	[2] = member("rune_tinkerer", 95),
}
check("sem chefe a dupla Chrono/Rune libera o parceiro", canSend(2, support, false))
local chronoInterrupts = interruptsOf(support[1])
local runeInterrupts = interruptsOf(support[2])
if chronoInterrupts or runeInterrupts then
	check("chefe carregando descarta a dupla que nao interrompe", not canSend(2, support, true))
	check("chefe carregando: Preview nil para o parceiro", previewOf(2, support, true) == nil)
else
	check("chefe carregando mantem a dupla quando nenhuma solo interrompe", canSend(2, support, true))
end
-- Com uma solo que interrompe sintetizada, o contexto suprime a dupla que nao interrompe.
local function forced(combatant: Combatant): boolean
	return combatant.Snapshot.DefId == "chrono_weaver"
end
check(
	"contexto sintetico: solo interrompe + chefe carregando suprime",
	DuoCatalog.Preview(
		2,
		UltimateGate.BuildMembers(support, heroSlots),
		UltimateGate.BuildContext(support, heroSlots, true, forced)
	) == nil
)
check(
	"contexto sintetico sem chefe nao suprime",
	DuoCatalog.Preview(
		2,
		UltimateGate.BuildMembers(support, heroSlots),
		UltimateGate.BuildContext(support, heroSlots, false, forced)
	) ~= nil
)
check(
	"SoloInterrupts exige CanInterrupt e alvo hostil",
	UltimateGate.SoloInterrupts(true, "AllEnemies")
		and UltimateGate.SoloInterrupts(true, "FrontEnemy")
		and not UltimateGate.SoloInterrupts(true, "AllAllies")
		and not UltimateGate.SoloInterrupts(false, "AllEnemies")
)
local ctx = UltimateGate.BuildContext(pair, heroSlots, true, interruptsOf)
check(
	"contexto: chefe e uma entrada por heroi",
	ctx.BossCharging and ctx.SoloInterrupts ~= nil and ctx.SoloInterrupts[1] ~= nil and ctx.SoloInterrupts[4] ~= nil
)

print(`a4_stage_fx: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("a4_stage_fx falhou")
end
