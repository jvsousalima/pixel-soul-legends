--!strict
--[[
	Testes dos módulos puros da UI (Agente 5): Format e LayoutMath.
	Rodar com: lune run tests/a5_ui_math.spec.luau
]]

local Format = require("../src/client/UI/Format")
local LayoutMath = require("../src/client/UI/LayoutMath")
local InputGate = require("../src/client/UI/InputGate")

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

check("num 0", Format.Number(0), "0")
check("num 999", Format.Number(999), "999")
check("num 1234", Format.Number(1234), "1.234")
check("num 9999", Format.Number(9999), "9.999")
check("num 12345", Format.Number(12345), "12,3 mil")
check("num 12000", Format.Number(12000), "12 mil")
check("num 4.5mi", Format.Number(4500000), "4,5 mi")
check("num 1.2bi", Format.Number(1200000000), "1,2 bi")
check("num neg", Format.Number(-1234), "-1.234")
check("num nan", Format.Number(0 / 0), "0")
check("num frac", Format.Number(12.9), "12")

check("pct 0.0001", Format.Percent(0.0001), "0,01%")
check("pct 0.5", Format.Percent(0.5), "50,00%")
check("pct 0 dec", Format.Percent(0.05, 0), "5%")
check("bonus 5", Format.Bonus(0.05), "+5%")
check("bonus 2.5", Format.Bonus(0.025), "+2,5%")

check("dur h", Format.Duration(3725), "1h 02min")
check("dur m", Format.Duration(125), "2min 05s")
check("dur s", Format.Duration(40), "40s")
check("dur neg", Format.Duration(-5), "0s")
check("clock h", Format.Clock(3725), "1:02:05")
check("clock m", Format.Clock(125), "02:05")
check("trunc short", Format.Truncate("abc", 5), "abc")
check("trunc long", Format.Truncate("abcdefgh", 4), "abc…")
check("trunc utf8", Format.Truncate("ação longa", 4), "açã…")

check("scale base", LayoutMath.ComputeScale(1280, 720), 1)
check("scale small clamp", LayoutMath.ComputeScale(667, 375), 0.6)
check("scale 844x390", LayoutMath.ComputeScale(844, 390), 0.6)
check("scale 1920x1080", LayoutMath.ComputeScale(1920, 1080), 1.5)
check("scale 2560x1080", LayoutMath.ComputeScale(2560, 1080), 1.5)
check("scale huge clamp", LayoutMath.ComputeScale(10000, 10000), 2)
check("scale 1024x768", LayoutMath.ComputeScale(1024, 768), 0.8)
check("scale invalid", LayoutMath.ComputeScale(0, 0), 1)
check("scale nan", LayoutMath.ComputeScale(0 / 0, 100), 1)
check("touch design at 0.6", LayoutMath.MinTouchDesign(0.6), 74)
check("touch design at 1", LayoutMath.MinTouchDesign(1), 44)
-- Garantia central: alvo mínimo em pixels efetivos >= 44 em todas as telas exigidas.
for _, size in { { 667, 375 }, { 844, 390 }, { 1024, 768 }, { 1366, 768 }, { 1920, 1080 }, { 2560, 1080 } } do
	local scale = LayoutMath.ComputeScale(size[1], size[2])
	check(`touch px {size[1]}x{size[2]}`, LayoutMath.MinTouchDesign(scale) * scale >= 44, true)
	check(`text px {size[1]}x{size[2]}`, LayoutMath.MinTextDesign * scale >= 12, true)
end
check("compact se", LayoutMath.IsCompact(667, 375), true)
check("compact 844", LayoutMath.IsCompact(844, 390), true)
check("compact pc", LayoutMath.IsCompact(1366, 768), false)
check("compact 1024", LayoutMath.IsCompact(1024, 768), false)
local pw, ph = LayoutMath.PanelSize(1112, 625, true)
check("panel compact w", pw, 1088)
check("panel compact h", ph, 609)
local bw, bh = LayoutMath.PanelSize(1920, 1080, false)
check("panel big w", bw, 1040)
check("panel big h", bh, 580)
check("panel leaves stage visible w", bw < 1280, true)
check("panel leaves stage visible h", bh < 720, true)
check("columns", LayoutMath.Columns(700, 100, 8), 6)
check("columns min", LayoutMath.Columns(10, 100, 8), 1)
check("pages", LayoutMath.PageCount(0, 24), 1)
check("pages 25", LayoutMath.PageCount(25, 24), 2)

check("accent capital VITÓRIA", Format.HasAccentedCapital("VITÓRIA"), true)
check("accent capital CÓDIGOS", Format.HasAccentedCapital("CÓDIGOS"), true)
check("accent capital plain", Format.HasAccentedCapital("VITORIA"), false)
check("accent lower only", Format.HasAccentedCapital("códigos"), false)
check("fallback font lower accent", Format.NeedsFallbackFont("Códigos e offline"), true)
check("fallback font plain", Format.NeedsFallbackFont("Codigos"), false)
check("display premium", Format.DisplayText("+5 PremiumGems"), "+5 Gemas Premium")

-- Zonas do HUD (15% topo, 28% rodapé, 12% barra esquerda).
check("zone top", LayoutMath.TopZone, 0.15)
check("zone bottom", LayoutMath.BottomZone, 0.28)
check("zone side", LayoutMath.SideBarZone, 0.12)
for _, size in { { 667, 375 }, { 1544, 772 } } do
	local scale = LayoutMath.ComputeScale(size[1], size[2])
	local designH = size[2] / scale
	local designW = size[1] / scale
	local card = LayoutMath.HeroCardHeight(designH)
	check(`card <= 28% {size[1]}x{size[2]}`, card <= designH * 0.28, true)
	-- Barra esquerda: 5 botões no compacto, 7 no PC; cada um >= alvo de toque e cabendo na tela.
	local count = if LayoutMath.IsCompact(size[1], size[2]) then 5 else 7
	local side = LayoutMath.SideButtonSize(designH, count, 6, 96)
	local touchDesign = LayoutMath.MinTouchDesign(scale)
	check(`side button touch {size[1]}x{size[2]}`, side >= touchDesign, true)
	check(`side bar fits {size[1]}x{size[2]}`, (side * count + 6 * (count - 1)) <= designH - designH * 0.15, true)
	check(`side bar width zone {size[1]}x{size[2]}`, 96 <= designW * LayoutMath.SideBarZone + 40, true)
end

-- InputGate: modal, painel e campo de texto.
local free = { ModalOpen = false, PanelOpen = false, TextFocused = false }
check("gate ult free", InputGate.Allow("Ultimate", free), true)
check("gate leave free", InputGate.Allow("Leave", free), true)
check("gate ult panel", InputGate.Allow("Ultimate", { ModalOpen = false, PanelOpen = true, TextFocused = false }), true)
check("gate leave panel", InputGate.Allow("Leave", { ModalOpen = false, PanelOpen = true, TextFocused = false }), false)
check(
	"gate ult modal",
	InputGate.Allow("Ultimate", { ModalOpen = true, PanelOpen = false, TextFocused = false }),
	false
)
check("gate auto modal", InputGate.Allow("Auto", { ModalOpen = true, PanelOpen = false, TextFocused = false }), false)
check("gate panel modal", InputGate.Allow("Panel", { ModalOpen = true, PanelOpen = false, TextFocused = false }), false)
check(
	"gate text blocks panel",
	InputGate.Allow("Panel", { ModalOpen = false, PanelOpen = false, TextFocused = true }),
	false
)
check(
	"gate text blocks ult",
	InputGate.Allow("Ultimate", { ModalOpen = false, PanelOpen = false, TextFocused = true }),
	false
)

print(`a5_ui_math: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes falharam")
end
