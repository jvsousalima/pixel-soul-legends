--!strict
--[[
	StageFxPlan.luau — Lógica PURA das coreografias do palco 2D (Agente 4, Fase 3.5).

	Sem Instances e sem requires: roda no lune (tests/a4_stage_fx.spec.luau). Reúne tudo que é decisão e matemática:
	- estilo de ataque/Ultimate (com fallback quando o catálogo não conhece o id);
	- perfil de efeitos por velocidade/tela (orçamento de VFX, descarte de secundários a 3x);
	- curvas de pose (avanço corpo a corpo, recuo do disparo, salto pesado, flutuação do suporte);
	- posicionamento do feixe de relâmpago e do layout do cut-in duplo (zonas do HUD respeitadas);
	- mapeamento estilo -> ingredientes de VFX.
	O BattleStageController e o StageFx só executam o que este módulo decide.
]]

export type AttackStyle = "Melee" | "Ranged" | "Heavy" | "Support"
export type UltimateStyle = "MultiSlash" | "ElementRain" | "Pillars" | "Dome" | "Strike" | "XBurst"
export type Tier = "Full" | "Reduced" | "Minimal"

export type Profile = {
	Tier: Tier,
	Afterimages: number, -- rastros do avanço corpo a corpo
	Speedlines: number, -- linhas de velocidade das Ultimates
	Dim: boolean, -- escurecimento do palco
	SecondaryVfx: boolean, -- VFX decorativos (faíscas, anéis extras, pulsos)
	RainExtraColumns: number, -- colunas extras além de uma por alvo
	SlashesPerTarget: number, -- teto de cortes por alvo no MultiSlash/XBurst
	MaxTargetsWithVfx: number, -- alvos que recebem VFX de estilo (os demais só levam o impacto)
	CutInSeconds: number,
	DuoCutInSeconds: number,
	DuoEffectDelay: number, -- atraso (s, tempo real) da coreografia da combinada para o cut-in respirar
}

export type UltimatePlan = {
	Slashes: number, -- cortes por alvo
	Column: "None" | "Fall" | "Rise",
	Dome: boolean,
	Shockwave: boolean,
	CenterBurst: boolean,
	Cross: boolean, -- dois cortes gigantes em X no centro
	Dash: boolean, -- o conjurador avança até os alvos
	Hitstop: number,
	Shake: number,
}

export type AfterimageStep = { Delay: number, Fraction: number }

export type BeamPlacement = { X: number, Y: number, Size: number, Rotation: number }

export type DuoLayout = {
	BandHeight: number,
	BandAY: number,
	BandBY: number,
	PortraitSize: number,
	PortraitAX: number, -- centro horizontal
	PortraitBX: number,
	PortraitABottom: number, -- linha inferior (âncora 0.5, 1)
	PortraitBBottom: number,
	TitleX: number, -- centro
	TitleY: number,
	TitleWidth: number,
	TitleSize: number,
	NameSize: number,
	NameAX: number, -- início do texto alinhado à esquerda
	NameBX: number, -- fim do texto alinhado à direita
	NameAY: number,
	NameBY: number,
	NameWidth: number,
}

export type Budget = { Max: number, WindowStart: number, Count: number, Dropped: number }

local StageFxPlan = {}

-- =====================================================================
-- Estilos
-- =====================================================================

local ATTACK_STYLES: { [string]: boolean } = { Melee = true, Ranged = true, Heavy = true, Support = true }
local ULTIMATE_STYLES: { [string]: boolean } =
	{ MultiSlash = true, ElementRain = true, Pillars = true, Dome = true, Strike = true, XBurst = true }

-- Estilo vindo do catálogo (nil = catálogo não conhece): chefe é sempre Heavy; pet Ranged; resto Melee.
function StageFxPlan.ResolveAttackStyle(catalogStyle: string?, isPet: boolean, isBoss: boolean): AttackStyle
	if isBoss then
		return "Heavy"
	end
	if catalogStyle ~= nil and ATTACK_STYLES[catalogStyle] == true then
		return catalogStyle :: AttackStyle
	end
	if isPet then
		return "Ranged"
	end
	return "Melee"
end

function StageFxPlan.ResolveUltimateStyle(catalogStyle: string?, isBoss: boolean): UltimateStyle
	if catalogStyle ~= nil and ULTIMATE_STYLES[catalogStyle] == true then
		return catalogStyle :: UltimateStyle
	end
	return if isBoss then "XBurst" else "Strike"
end

local ULTIMATE_PLANS: { [string]: UltimatePlan } = {
	MultiSlash = {
		Slashes = 2,
		Column = "None",
		Dome = false,
		Shockwave = false,
		CenterBurst = false,
		Cross = true,
		Dash = true,
		Hitstop = 0.07,
		Shake = 0.35,
	},
	ElementRain = {
		Slashes = 0,
		Column = "Fall",
		Dome = false,
		Shockwave = false,
		CenterBurst = false,
		Cross = false,
		Dash = false,
		Hitstop = 0.04,
		Shake = 0.3,
	},
	Pillars = {
		Slashes = 0,
		Column = "Rise",
		Dome = false,
		Shockwave = true,
		CenterBurst = false,
		Cross = false,
		Dash = false,
		Hitstop = 0.05,
		Shake = 0.4,
	},
	Dome = {
		Slashes = 0,
		Column = "None",
		Dome = true,
		Shockwave = false,
		CenterBurst = false,
		Cross = false,
		Dash = false,
		Hitstop = 0,
		Shake = 0.1,
	},
	Strike = {
		Slashes = 1,
		Column = "Fall",
		Dome = false,
		Shockwave = true,
		CenterBurst = false,
		Cross = false,
		Dash = false,
		Hitstop = 0.1,
		Shake = 0.55,
	},
	XBurst = {
		Slashes = 2,
		Column = "None",
		Dome = false,
		Shockwave = true,
		CenterBurst = true,
		Cross = true,
		Dash = false,
		Hitstop = 0.12,
		Shake = 0.7,
	},
}

function StageFxPlan.UltimatePlan(style: string): UltimatePlan
	return ULTIMATE_PLANS[style] or ULTIMATE_PLANS.Strike
end

-- Arte de VFX que casa com o elemento (chaves de AssetRegistry.Vfx). Água/Natureza usam o arco de corte.
local ELEMENT_VFX: { [string]: string } = {
	Fire = "fire_pillar",
	Light = "lightning_strike",
	Dark = "eclipse_burst",
	Water = "anime_slash",
	Nature = "anime_slash",
}
-- Elemento para o qual a arte já nasce na cor certa (os demais recebem tinta suave).
local VFX_NATIVE_ELEMENT: { [string]: string } = {
	fire_pillar = "Fire",
	lightning_strike = "Light",
	eclipse_burst = "Dark",
	anime_slash = "Water",
}

function StageFxPlan.ElementVfxKey(element: string): string
	return ELEMENT_VFX[element] or "anime_slash"
end

-- Precisa de tinta? Chaves desconhecidas nunca recebem tinta.
function StageFxPlan.VfxNeedsTint(vfxKey: string, element: string): boolean
	local native = VFX_NATIVE_ELEMENT[vfxKey]
	return native ~= nil and native ~= element
end

-- Âncora (0..1) da arte para "pousar" no alvo e se é ancorada nos pés. O raio tem a explosão em ~(0,68; 0,87) da
-- imagem e a coluna de fogo termina perto da base; esfera e corte ficam centrados no corpo.
function StageFxPlan.VfxAnchor(vfxKey: string): (number, number, boolean)
	if vfxKey == "lightning_strike" then
		return 0.68, 0.87, true
	elseif vfxKey == "fire_pillar" then
		return 0.5, 0.95, true
	end
	return 0.5, 0.5, false
end

-- Dupla de chaves de VFX da combinada: as do catálogo; faltando, a arte do elemento de cada parceiro.
function StageFxPlan.DuoVfxKeys(vfxKeys: { string }, elementA: string, elementB: string): (string, string)
	local first = vfxKeys[1] or StageFxPlan.ElementVfxKey(elementA)
	local second = vfxKeys[2] or if vfxKeys[1] ~= nil then vfxKeys[1] else StageFxPlan.ElementVfxKey(elementB)
	return first, second
end

-- Feixe de relâmpago (lightning_strike) só para Luz; os outros elementos disparam projétil.
function StageFxPlan.UsesBeam(element: string): boolean
	return element == "Light"
end

-- =====================================================================
-- Perfil de efeitos (velocidade, tela pequena, movimento reduzido)
-- =====================================================================

local SMALL_SCREEN_HEIGHT = 520

function StageFxPlan.TierFor(speed: number, disableAtSpeed: number, reducedMotion: boolean, screenH: number): Tier
	if speed >= disableAtSpeed then
		return "Minimal"
	end
	if reducedMotion or screenH < SMALL_SCREEN_HEIGHT then
		return "Reduced"
	end
	return "Full"
end

local PROFILES: { [string]: Profile } = {
	Full = {
		Tier = "Full",
		Afterimages = 3,
		Speedlines = 10,
		Dim = true,
		SecondaryVfx = true,
		RainExtraColumns = 3,
		SlashesPerTarget = 2,
		MaxTargetsWithVfx = 5,
		CutInSeconds = 1.15,
		DuoCutInSeconds = 1.9,
		DuoEffectDelay = 0.45,
	},
	Reduced = {
		Tier = "Reduced",
		Afterimages = 1,
		Speedlines = 4,
		Dim = true,
		SecondaryVfx = true,
		RainExtraColumns = 0,
		SlashesPerTarget = 1,
		MaxTargetsWithVfx = 3,
		CutInSeconds = 0.9,
		DuoCutInSeconds = 1.5,
		DuoEffectDelay = 0.35,
	},
	Minimal = {
		Tier = "Minimal",
		Afterimages = 0,
		Speedlines = 0,
		Dim = false,
		SecondaryVfx = false,
		RainExtraColumns = 0,
		SlashesPerTarget = 1,
		MaxTargetsWithVfx = 2,
		CutInSeconds = 0.55,
		DuoCutInSeconds = 0.9,
		DuoEffectDelay = 0.15,
	},
}

function StageFxPlan.Profile(tier: string): Profile
	return PROFILES[tier]
end

-- Durações encurtam com a velocidade da batalha (1x = inalterado, 2x = /1,5, 3x = /2).
function StageFxPlan.FxTime(seconds: number, speed: number): number
	return seconds / (1 + 0.5 * (math.clamp(speed, 1, 3) - 1))
end

-- =====================================================================
-- Orçamento de VFX por segundo (janela fixa de 1 s)
-- =====================================================================

function StageFxPlan.NewBudget(maxPerSecond: number): Budget
	return { Max = maxPerSecond, WindowStart = -1e9, Count = 0, Dropped = 0 }
end

-- Consulta sem descontar: essenciais passam sempre; secundários só se couberem (descarte contado).
function StageFxPlan.CanConsume(budget: Budget, now: number, cost: number, essential: boolean): boolean
	if now - budget.WindowStart >= 1 or now < budget.WindowStart then
		budget.WindowStart = now
		budget.Count = 0
	end
	if essential then
		return true
	end
	if budget.Count + cost > budget.Max then
		budget.Dropped += 1
		return false
	end
	return true
end

-- Desconta (chamado só quando o efeito vai mesmo ser desenhado). Essenciais também contam, para os
-- secundários cederem espaço.
function StageFxPlan.Consume(budget: Budget, now: number, cost: number)
	if now - budget.WindowStart >= 1 or now < budget.WindowStart then
		budget.WindowStart = now
		budget.Count = 0
	end
	budget.Count += cost
end

function StageFxPlan.TryConsume(budget: Budget, now: number, cost: number, essential: boolean): boolean
	if not StageFxPlan.CanConsume(budget, now, cost, essential) then
		return false
	end
	StageFxPlan.Consume(budget, now, cost)
	return true
end

-- Um Completed só vale para o launch que o criou (o item pode já ter sido reaproveitado) e se ainda ocupado.
function StageFxPlan.AcceptCompletion(busy: boolean, currentId: number, handlerId: number, completed: boolean): boolean
	return busy and completed and currentId == handlerId
end

-- =====================================================================
-- Poses (p = progresso 0..1 do ataque)
-- =====================================================================

local MELEE_OUT = 0.25 -- fim da ida
local MELEE_HOLD = 0.42 -- início da volta
local MELEE_EXPONENT = 0.6

StageFxPlan.MeleeSeconds = 0.34
StageFxPlan.RangedSeconds = 0.4
StageFxPlan.HeavySeconds = 0.55
StageFxPlan.SupportSeconds = 0.45
StageFxPlan.DashSeconds = 0.8
StageFxPlan.HeavyLandFraction = 0.55 -- instante do pouso dentro do salto
StageFxPlan.RangedFireFraction = 0.35 -- instante do disparo dentro da pose
StageFxPlan.MeleeImpactFraction = 0.25 -- instante em que o golpe encosta

-- 0..1: ida rápida até o alvo, pausa e volta suave.
function StageFxPlan.MeleeCurve(p: number): number
	if p <= 0 or p >= 1 then
		return 0
	end
	if p < MELEE_OUT then
		return (p / MELEE_OUT) ^ MELEE_EXPONENT
	elseif p < MELEE_HOLD then
		return 1
	end
	local back = (p - MELEE_HOLD) / (1 - MELEE_HOLD)
	return 1 - back * back * (3 - 2 * back)
end

-- Avanço longo da combinada: ida até 30%, segura até 75%, volta.
function StageFxPlan.DashCurve(p: number): number
	if p <= 0 or p >= 1 then
		return 0
	end
	if p < 0.3 then
		local t = p / 0.3
		return 1 - (1 - t) * (1 - t) * (1 - t)
	elseif p < 0.75 then
		return 1
	end
	local back = (p - 0.75) / 0.25
	return 1 - back * back * (3 - 2 * back)
end

-- Instante (fração) em que a ida alcança `fraction` do trajeto, p.ex. para soltar rastros ao longo do avanço.
function StageFxPlan.MeleeTimeAt(fraction: number): number
	return MELEE_OUT * math.clamp(fraction, 0, 1) ^ (1 / MELEE_EXPONENT)
end

-- Rastros: `count` cópias espaçadas ao longo da ida. Delay em segundos reais desde o início do ataque.
function StageFxPlan.AfterimageSchedule(count: number, seconds: number): { AfterimageStep }
	local steps: { AfterimageStep } = {}
	for index = 1, count do
		local fraction = index / (count + 1)
		table.insert(steps, { Delay = seconds * StageFxPlan.MeleeTimeAt(fraction), Fraction = fraction })
	end
	return steps
end

-- Disparo: (recuo 0..1 positivo = para trás, inclinação em graus positiva = para a frente, escala extra).
function StageFxPlan.RangedPose(p: number): (number, number, number)
	if p <= 0 or p >= 1 then
		return 0, 0, 0
	end
	local fire = StageFxPlan.RangedFireFraction
	if p < fire then
		local t = p / fire
		local eased = 1 - (1 - t) * (1 - t)
		return eased, -7 * eased, 0.02 * eased
	elseif p < fire + 0.15 then
		local t = (p - fire) / 0.15
		return 1 - 1.5 * t, -7 + 12 * t, 0.02 + 0.05 * t
	end
	local t = (p - fire - 0.15) / (1 - fire - 0.15)
	local settle = 1 - t * t * (3 - 2 * t)
	return -0.5 * settle, 5 * settle, 0.07 * settle
end

-- Salto pesado: (altura 0..1, avanço 0..1, escala extra do pouso).
function StageFxPlan.HeavyPose(p: number): (number, number, number)
	if p <= 0 or p >= 1 then
		return 0, 0, 0
	end
	local land = StageFxPlan.HeavyLandFraction
	if p < land then
		local t = p / land
		return math.sin(t * math.pi), t * t * (3 - 2 * t), 0.04 * t
	elseif p < 0.75 then
		local t = (p - land) / (0.75 - land)
		return 0, 1, 0.1 * (1 - t)
	end
	local t = (p - 0.75) / 0.25
	return 0, 1 - t * t * (3 - 2 * t), 0
end

-- Suporte: flutuação suave (0..1) durante a conjuração.
function StageFxPlan.SupportPose(p: number): number
	if p <= 0 or p >= 1 then
		return 0
	end
	return math.sin(p * math.pi)
end

-- =====================================================================
-- Geometria
-- =====================================================================

-- A arte lightning_strike (384x384) tem o eixo do raio do canto superior esquerdo (48,40) até o centro da
-- explosão (262,335): ângulo ~54,05 graus abaixo do eixo X e ~95% da largura da imagem. Devolve onde colocar e
-- como girar a imagem (âncora 0.5,0.5) para o raio ligar (x0,y0) ao centro da explosão em (x1,y1).
local BEAM_AXIS_ANGLE = math.atan2(295, 214)
local BEAM_AXIS_LENGTH = math.sqrt(214 * 214 + 295 * 295) / 384
local BEAM_MID_OFFSET_X = ((48 + 262) / 2 - 192) / 384
local BEAM_MID_OFFSET_Y = ((40 + 335) / 2 - 192) / 384

function StageFxPlan.BeamPlacement(x0: number, y0: number, x1: number, y1: number): BeamPlacement
	local dx, dy = x1 - x0, y1 - y0
	local length = math.max(8, math.sqrt(dx * dx + dy * dy))
	local size = length / BEAM_AXIS_LENGTH
	local rotation = math.atan2(dy, dx) - BEAM_AXIS_ANGLE
	local cosR, sinR = math.cos(rotation), math.sin(rotation)
	local ox = (BEAM_MID_OFFSET_X * cosR - BEAM_MID_OFFSET_Y * sinR) * size
	local oy = (BEAM_MID_OFFSET_X * sinR + BEAM_MID_OFFSET_Y * cosR) * size
	return { X = (x0 + x1) * 0.5 - ox, Y = (y0 + y1) * 0.5 - oy, Size = size, Rotation = math.deg(rotation) }
end

-- Tempo de voo do projétil: ~1,6 larguras de tela por segundo, entre 0,10 e 0,22 s.
function StageFxPlan.TravelSeconds(distancePx: number, screenW: number, speed: number): number
	local raw = math.clamp(distancePx / math.max(1, screenW * 1.6), 0.1, 0.22)
	return StageFxPlan.FxTime(raw, speed)
end

-- Cut-in duplo (split-screen): duas faixas empilhadas (A à esquerda em cima, B à direita embaixo) dentro da área
-- livre entre HUD do topo e do rodapé; retrato de A respeita a barra de botões à esquerda.
function StageFxPlan.DuoLayout(
	screenW: number,
	screenH: number,
	leftBar: number,
	topHud: number,
	bottomHud: number
): DuoLayout
	local top = screenH * (topHud + 0.03)
	local bottom = screenH * (1 - bottomHud - 0.02)
	local gap = screenH * 0.045
	local bandHeight = math.min(screenH * 0.22, (bottom - top - gap) * 0.5)
	local bandAY = top
	local bandBY = top + bandHeight + gap
	local portrait = bandHeight * 1.05
	local leftLimit = screenW * leftBar + portrait * 0.5 + 4
	local portraitAX = math.max(screenW * 0.2, leftLimit)
	local portraitBX = screenW - math.max(screenW * 0.06, portrait * 0.5 + 6)
	local gapCenter = top + bandHeight + gap * 0.5
	return {
		BandHeight = bandHeight,
		BandAY = bandAY,
		BandBY = bandBY,
		PortraitSize = portrait,
		PortraitAX = portraitAX,
		PortraitBX = portraitBX,
		PortraitABottom = bandAY + bandHeight + screenH * 0.004,
		PortraitBBottom = bandBY + bandHeight + screenH * 0.004,
		TitleX = screenW * 0.5,
		TitleY = gapCenter,
		TitleWidth = screenW * 0.56,
		TitleSize = math.max(18, screenH * 0.075),
		NameSize = math.max(12, screenH * 0.04),
		NameAX = portraitAX + portrait * 0.5 + screenW * 0.015,
		NameBX = portraitBX - portrait * 0.5 - screenW * 0.015,
		NameAY = bandAY + bandHeight * 0.5,
		NameBY = bandBY + bandHeight * 0.5,
		NameWidth = screenW * 0.34,
	}
end

return StageFxPlan
