--!strict
--[[
	LayoutMath.luau — Contas puras de escala e layout responsivo (Agente 5).

	Base 1280x720 (viewport útil, já descontando ScreenInsets). Todo o layout é desenhado em "unidades de
	design" e o UIScale único converte para pixels. Sem Instances: testável no Lune.
]]

local LayoutMath = {}

LayoutMath.BaseWidth = 1280
LayoutMath.BaseHeight = 720
LayoutMath.MinScale = 0.6
LayoutMath.MaxScale = 2
-- Alvo de toque mínimo em pixels EFETIVOS (depois do UIScale).
LayoutMath.MinTouchPixels = 44
-- Corpo de texto nunca abaixo disto em pixels efetivos; o design usa >= MinTextDesign no MinScale.
LayoutMath.MinTextPixels = 12
LayoutMath.MinTextDesign = 20

function LayoutMath.ComputeScale(width: number, height: number): number
	if width ~= width or height ~= height or width <= 0 or height <= 0 then
		return 1
	end
	local raw = math.min(width / LayoutMath.BaseWidth, height / LayoutMath.BaseHeight)
	return math.clamp(raw, LayoutMath.MinScale, LayoutMath.MaxScale)
end

-- Tamanho do viewport em unidades de design.
function LayoutMath.DesignSize(width: number, height: number, scale: number): (number, number)
	local safe = math.max(scale, 0.01)
	return width / safe, height / safe
end

-- Zonas do HUD em fração da altura/largura da tela (contrato do palco 2D).
LayoutMath.TopZone = 0.15
LayoutMath.BottomZone = 0.28
LayoutMath.SideBarZone = 0.12

-- Altura máxima do card de herói (rodapé) em unidades de design.
function LayoutMath.HeroCardHeight(designHeight: number): number
	return math.min(math.floor(designHeight * LayoutMath.BottomZone) - 10, 170)
end

-- Altura de cada botão da barra esquerda para caber `count` botões entre o topo e o rodapé.
function LayoutMath.SideButtonSize(designHeight: number, count: number, gap: number, maxSize: number): number
	local available = designHeight - (designHeight * LayoutMath.TopZone + 8) - 12
	return math.min(maxSize, math.floor((available - gap * (count - 1)) / math.max(1, count)))
end

-- Menor altura/largura de um alvo de toque, em unidades de design.
function LayoutMath.MinTouchDesign(scale: number): number
	return math.ceil(LayoutMath.MinTouchPixels / math.max(scale, 0.01))
end

-- Telas baixas ou estreitas (celular em paisagem): painéis quase em tela cheia.
function LayoutMath.IsCompact(width: number, height: number): boolean
	return height < 520 or width < 900
end

-- Tamanho do painel principal em unidades de design.
function LayoutMath.PanelSize(designWidth: number, designHeight: number, compact: boolean): (number, number)
	if compact then
		return math.max(320, designWidth - 24), math.max(240, designHeight - 16)
	end
	-- Deixa uma faixa do palco visível ao redor no PC.
	return math.min(designWidth * 0.8, 1040), math.min(designHeight * 0.82, 580)
end

-- Quantas colunas de células cabem numa largura (com espaçamento entre elas).
function LayoutMath.Columns(available: number, cellWidth: number, gap: number): number
	if cellWidth <= 0 then
		return 1
	end
	return math.max(1, math.floor((available + gap) / (cellWidth + gap)))
end

-- Página (índice 1-based) de um item e total de páginas.
function LayoutMath.PageCount(itemCount: number, pageSize: number): number
	return math.max(1, math.ceil(math.max(0, itemCount) / math.max(1, pageSize)))
end

return table.freeze(LayoutMath)
