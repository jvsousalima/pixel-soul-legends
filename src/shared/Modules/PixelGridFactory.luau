--!strict
--[[
	PixelGridFactory.luau — Gerador PURO dos sprites procedurais em Pixel Grid (Agente 4).

	Usado quando o AssetRegistry ainda não tem id real. Sem Instances: devolve matrizes de cores "#RRGGBB"
	(testável no Lune). O SpriteRenderer converte em Frames.

	Leitura num relance (silhuetas distintas, desenhadas voltadas para a DIREITA e espelhadas quando preciso):
	- Tanque: largo e baixo, ombreiras, escudo grande na frente.
	- DPS: magro, arma longa passando da cabeça.
	- Suporte: capuz/chapéu, manto em sino, cajado com orbe brilhante.
	- Pet: criatura redonda pequena, sem pernas.
	- Inimigo comum (minion = criatura redonda com chifres) x brutamontes (brute = bloco com punhos enormes).
	- Chefe: 14x14 úteis, um desenho próprio por chefe.
	Contorno automático #14121D; cores do corpo vêm do elemento, detalhe da raridade. Determinístico por id.
]]

local GameConstants = require("../Constants/GameConstants")
local HeroCatalog = require("../Constants/HeroCatalog")
local AwakeningCatalog = require("../Constants/AwakeningCatalog")
local PetCatalog = require("../Constants/PetCatalog")
local EnemyCatalog = require("../Constants/EnemyCatalog")

export type PixelGrid = {
	Width: number,
	Height: number,
	Cells: { string }, -- (y * Width + x + 1), x/y 0-based; "" = transparente, senão "#RRGGBB"
}

export type PixelRect = { X: number, Y: number, W: number, H: number, Color: string }

export type UnitOptions = {
	Awakened: boolean?,
	Shiny: boolean?,
	Facing: string?, -- "Right" | "Left"
	Silhouette: boolean?,
}

export type UnitKind = "Hero" | "Pet" | "Minion" | "Brute" | "Boss" | "Dummy" | "Unknown"

export type UnitSpec = {
	Kind: UnitKind,
	Id: string,
	Element: string,
	Rarity: string,
	Role: string,
	Awakened: boolean,
}

local INK = "#14121D"
local SILHOUETTE = "#0B0A12"
local GOLD_DARK = "#B45309"

-- =====================================================================
-- Cores
-- =====================================================================

local function parseHex(hex: string): (number, number, number)
	local r = tonumber(string.sub(hex, 2, 3), 16) or 0
	local g = tonumber(string.sub(hex, 4, 5), 16) or 0
	local b = tonumber(string.sub(hex, 6, 7), 16) or 0
	return r, g, b
end

local function toHex(r: number, g: number, b: number): string
	return string.format(
		"#%02X%02X%02X",
		math.clamp(math.floor(r + 0.5), 0, 255),
		math.clamp(math.floor(g + 0.5), 0, 255),
		math.clamp(math.floor(b + 0.5), 0, 255)
	)
end

local function mix(a: string, b: string, t: number): string
	local ar, ag, ab = parseHex(a)
	local br, bg, bb = parseHex(b)
	return toHex(ar + (br - ar) * t, ag + (bg - ag) * t, ab + (bb - ab) * t)
end

local function hashString(text: string): number
	local h = 5381
	for i = 1, #text do
		h = (h * 33 + string.byte(text, i)) % 2147483647
	end
	return h
end

-- =====================================================================
-- Canvas de caracteres
-- =====================================================================

type Canvas = { W: number, H: number, Rows: { { string } } }

local function newCanvas(w: number, h: number): Canvas
	local rows: { { string } } = {}
	for y = 1, h do
		local row: { string } = {}
		for x = 1, w do
			row[x] = "."
		end
		rows[y] = row
	end
	return { W = w, H = h, Rows = rows }
end

local function setChar(canvas: Canvas, x: number, y: number, ch: string)
	if x >= 0 and x < canvas.W and y >= 0 and y < canvas.H then
		canvas.Rows[y + 1][x + 1] = ch
	end
end

local function getChar(canvas: Canvas, x: number, y: number): string
	if x >= 0 and x < canvas.W and y >= 0 and y < canvas.H then
		return canvas.Rows[y + 1][x + 1]
	end
	return "."
end

-- '.' = não toca; '-' = apaga; onlyEmpty = só preenche células vazias.
local function stamp(canvas: Canvas, rows: { string }, x0: number, y0: number, onlyEmpty: boolean)
	for dy, line in rows do
		for dx = 1, #line do
			local ch = string.sub(line, dx, dx)
			if ch ~= "." then
				local x, y = x0 + dx - 1, y0 + dy - 1
				if ch == "-" then
					setChar(canvas, x, y, ".")
				elseif not onlyEmpty or getChar(canvas, x, y) == "." then
					setChar(canvas, x, y, ch)
				end
			end
		end
	end
end

-- Primitivas para os chefes (coordenadas podem ser fracionárias).
local function round(n: number): number
	return math.floor(n + 0.5)
end

local function rect(c: Canvas, x: number, y: number, w: number, h: number, ch: string)
	for yy = y, y + h - 1 do
		for xx = x, x + w - 1 do
			setChar(c, xx, yy, ch)
		end
	end
end

local function ellipse(c: Canvas, cx: number, cy: number, rx: number, ry: number, ch: string)
	for yy = math.floor(cy - ry), math.ceil(cy + ry) do
		for xx = math.floor(cx - rx), math.ceil(cx + rx) do
			local dx, dy = (xx - cx) / rx, (yy - cy) / ry
			if dx * dx + dy * dy <= 1.0 then
				setChar(c, xx, yy, ch)
			end
		end
	end
end

local function ring(c: Canvas, cx: number, cy: number, rx: number, ry: number, ch: string)
	for yy = math.floor(cy - ry - 1), math.ceil(cy + ry + 1) do
		for xx = math.floor(cx - rx - 1), math.ceil(cx + rx + 1) do
			local dx, dy = (xx - cx) / rx, (yy - cy) / ry
			local d = dx * dx + dy * dy
			local edge = 1.0 / math.min(rx, ry)
			if d <= 1.0 + edge and d >= 1.0 - edge then
				setChar(c, xx, yy, ch)
			end
		end
	end
end

local function line(c: Canvas, x0: number, y0: number, x1: number, y1: number, ch: string)
	local steps = math.max(math.abs(x1 - x0), math.abs(y1 - y0))
	if steps == 0 then
		setChar(c, round(x0), round(y0), ch)
		return
	end
	for i = 0, steps do
		local t = i / steps
		setChar(c, round(x0 + (x1 - x0) * t), round(y0 + (y1 - y0) * t), ch)
	end
end

type PathPoint = { number }

-- Carimba discos ao longo de uma poligonal (corpos de serpente).
local function path(c: Canvas, points: { PathPoint }, ch: string)
	for i = 1, #points - 1 do
		local a, b = points[i], points[i + 1]
		local steps = math.max(2, math.ceil(math.max(math.abs(b[1] - a[1]), math.abs(b[2] - a[2])) * 2))
		for s = 0, steps do
			local t = s / steps
			local r = a[3] + (b[3] - a[3]) * t
			ellipse(c, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, r, r, ch)
		end
	end
end

-- Variante simétrica (espelha em x).
local function mirrorX(c: Canvas, x: number): number
	return c.W - 1 - x
end

local function rectS(c: Canvas, x: number, y: number, w: number, h: number, ch: string)
	rect(c, x, y, w, h, ch)
	rect(c, mirrorX(c, x + w - 1), y, w, h, ch)
end

local function pxS(c: Canvas, x: number, y: number, ch: string)
	setChar(c, x, y, ch)
	setChar(c, mirrorX(c, x), y, ch)
end

local function lineS(c: Canvas, x0: number, y0: number, x1: number, y1: number, ch: string)
	line(c, x0, y0, x1, y1, ch)
	line(c, mirrorX(c, x0), y0, mirrorX(c, x1), y1, ch)
end

-- Luz do topo-esquerdo: bordas voltadas para cima/esquerda clareiam, para baixo/direita escurecem.
local function autoShade(c: Canvas, base: string, light: string, dark: string)
	local result: { { string } } = {}
	for y = 0, c.H - 1 do
		local row: { string } = {}
		for x = 0, c.W - 1 do
			local ch = getChar(c, x, y)
			if ch == base then
				if getChar(c, x, y - 1) == "." or getChar(c, x - 1, y) == "." then
					ch = light
				elseif getChar(c, x, y + 1) == "." or getChar(c, x + 1, y) == "." then
					ch = dark
				end
			end
			row[x + 1] = ch
		end
		result[y + 1] = row
	end
	c.Rows = result
end

-- =====================================================================
-- Paletas
-- =====================================================================

local SKINS: { string } = { "#F6C9A0", "#E8B084", "#C98B5E", "#8D5B3B", "#F9DDC2", "#A9B8C4" }

local HAIRS: { [string]: string } = {
	copper = "#D9622B",
	brown = "#6B3F2A",
	black = "#2B2F4A",
	silver = "#D8DEE9",
	gold = "#E8C25A",
	teal = "#1F9E96",
	white = "#F4F1E8",
	crimson = "#B3262E",
	navy = "#25397A",
	green = "#3E8E41",
	rust = "#A8481F",
}

local FIXED_COLORS: { [string]: string } = {
	m = "#A9B2C3", -- metal
	M = "#E4E9F2",
	n = "#5E6677",
	g = "#D9A441", -- latão
	G = "#8E5E1F",
	w = "#FFFFFF",
	k = INK,
	r = "#E0344F",
	t = "#17B3A3",
	T = "#7DE8DC",
	o = "#FF8A3D",
	O = "#FFC857",
	q = "#3E8E41", -- folha
	Q = "#7DD66B",
	Y = "#FFD86B", -- ouro claro
	z = "#B45309",
}

local function elementBase(element: string): string
	local hex = GameConstants.Element.ColorHex[element :: any] or "#A8B0BC"
	if element == "Dark" then
		return mix(hex, "#FFFFFF", 0.38) -- Trevas clareado para contrastar com cenário escuro
	end
	return hex
end

local function rarityColor(rarity: string): string
	return GameConstants.Rarity.ColorHex[rarity :: any] or "#A8B0BC"
end

local function basePalette(element: string, rarity: string, awakened: boolean): { [string]: string }
	local base = elementBase(element)
	local palette = table.clone(FIXED_COLORS)
	palette.b = base
	palette.l = mix(base, "#FFFFFF", 0.38)
	palette.d = mix(base, INK, 0.45)
	palette.y = mix(base, "#FFFFFF", 0.7)
	palette.a = if awakened then "#FFD86B" else rarityColor(rarity)
	palette.c = mix(palette.a, INK, 0.4) -- capa
	if element == "Dark" then
		palette.y = "#8CF6FF"
	end
	return palette
end

-- =====================================================================
-- Canvas -> grid (contorno, espelho, recorte)
-- =====================================================================

local function canvasToGrid(canvas: Canvas, palette: { [string]: string }): PixelGrid
	local cells: { string } = {}
	for y = 1, canvas.H do
		for x = 1, canvas.W do
			local ch = canvas.Rows[y][x]
			cells[(y - 1) * canvas.W + x] = if ch == "." then "" else (palette[ch] or INK)
		end
	end
	return { Width = canvas.W, Height = canvas.H, Cells = cells }
end

local function addOutline(grid: PixelGrid, color: string, altColor: string?): PixelGrid
	local w, h = grid.Width + 2, grid.Height + 2
	local cells: { string } = table.create(w * h, "")
	for y = 0, grid.Height - 1 do
		for x = 0, grid.Width - 1 do
			cells[(y + 1) * w + x + 2] = grid.Cells[y * grid.Width + x + 1]
		end
	end
	local function filled(x: number, y: number): boolean
		if x < 0 or y < 0 or x >= grid.Width or y >= grid.Height then
			return false
		end
		return grid.Cells[y * grid.Width + x + 1] ~= ""
	end
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local i = y * w + x + 1
			if cells[i] == "" then
				local gx, gy = x - 1, y - 1
				if filled(gx - 1, gy) or filled(gx + 1, gy) or filled(gx, gy - 1) or filled(gx, gy + 1) then
					cells[i] = if altColor ~= nil and (x + y) % 2 == 0 then altColor else color
				end
			end
		end
	end
	return { Width = w, Height = h, Cells = cells }
end

local function mirrorGrid(grid: PixelGrid): PixelGrid
	local cells: { string } = {}
	for y = 0, grid.Height - 1 do
		for x = 0, grid.Width - 1 do
			cells[y * grid.Width + x + 1] = grid.Cells[y * grid.Width + (grid.Width - 1 - x) + 1]
		end
	end
	return { Width = grid.Width, Height = grid.Height, Cells = cells }
end

local function silhouetteGrid(grid: PixelGrid): PixelGrid
	local cells: { string } = {}
	for i, color in grid.Cells do
		cells[i] = if color == "" then "" else SILHOUETTE
	end
	return { Width = grid.Width, Height = grid.Height, Cells = cells }
end

local function cropGrid(grid: PixelGrid, x0: number, y0: number, w: number, h: number): PixelGrid
	local cells: { string } = {}
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local sx, sy = x0 + x, y0 + y
			local color = ""
			if sx >= 0 and sy >= 0 and sx < grid.Width and sy < grid.Height then
				color = grid.Cells[sy * grid.Width + sx + 1]
			end
			cells[y * w + x + 1] = color
		end
	end
	return { Width = w, Height = h, Cells = cells }
end

-- =====================================================================
-- Arte: heróis (canvas 10x10, voltados para a direita)
-- =====================================================================

type Look = { Skin: number, Hair: string, Head: number, Weapon: number }

local LOOKS: { [string]: Look } = {
	cinder_apprentice = { Skin = 2, Hair = "copper", Head = 1, Weapon = 1 },
	forge_warden = { Skin = 3, Hair = "brown", Head = 2, Weapon = 1 },
	solar_smith = { Skin = 3, Hair = "gold", Head = 3, Weapon = 3 },
	phoenix_horologist = { Skin = 4, Hair = "crimson", Head = 2, Weapon = 1 },
	brine_guardian = { Skin = 1, Hair = "navy", Head = 1, Weapon = 2 },
	chrono_weaver = { Skin = 5, Hair = "silver", Head = 1, Weapon = 1 },
	tide_alchemist = { Skin = 2, Hair = "teal", Head = 3, Weapon = 3 },
	abyssal_distiller = { Skin = 4, Hair = "white", Head = 3, Weapon = 2 },
	gear_sprout = { Skin = 1, Hair = "green", Head = 2, Weapon = 2 },
	rune_tinkerer = { Skin = 2, Hair = "rust", Head = 3, Weapon = 3 },
	thorn_automaton = { Skin = 6, Hair = "green", Head = 3, Weapon = 3 },
	verdant_clockmaker = { Skin = 3, Hair = "brown", Head = 2, Weapon = 1 },
	lumen_cadet = { Skin = 5, Hair = "gold", Head = 1, Weapon = 2 },
	aurum_sentinel = { Skin = 4, Hair = "gold", Head = 1, Weapon = 3 },
	star_cartographer = { Skin = 1, Hair = "navy", Head = 1, Weapon = 2 },
	astral_arbiter = { Skin = 5, Hair = "white", Head = 2, Weapon = 2 },
	dusk_pendulum = { Skin = 3, Hair = "navy", Head = 2, Weapon = 1 },
	eclipse_gearwright = { Skin = 6, Hair = "silver", Head = 3, Weapon = 3 },
	umbral_regulator = { Skin = 4, Hair = "black", Head = 2, Weapon = 2 },
	void_chronarch = { Skin = 1, Hair = "silver", Head = 1, Weapon = 1 },
}

local function lookFor(id: string): Look
	local known = LOOKS[id]
	if known ~= nil then
		return known
	end
	local h = hashString(id)
	local hairKeys = { "copper", "brown", "black", "silver", "gold", "teal", "white", "crimson", "navy", "green" }
	return {
		Skin = h % #SKINS + 1,
		Hair = hairKeys[h % #hairKeys + 1],
		Head = (h // 7) % 3 + 1,
		Weapon = (h // 13) % 3 + 1,
	}
end

type RoleArt = {
	HeadRow: number,
	BodyRow: number,
	Heads: { { string } },
	Body: { string },
	Weapons: { { string } },
	Cape: { string }?,
}

local ROLE_ART: { [string]: RoleArt } = {
	DPS = {
		HeadRow = 1,
		BodyRow = 5,
		Heads = {
			{ "..h..h....", ".hhhhhhh..", ".hhsses...", "..hsss...." },
			{ "..hhhh....", ".hhhhhh...", "hhhsses...", "h.hsss...." },
			{ "..mmmm....", ".mmmmmm...", ".hggses...", "..hsss...." },
		},
		Body = { "..bbbb....", "..blbbs...", "..aaaa....", "..dd.dd...", "..dd.dd..." },
		Weapons = {
			{
				"........MM",
				"........MM",
				".......MM.",
				".......Mm.",
				"......MM..",
				".....gMg..",
				"..........",
				"..........",
				"..........",
				"..........",
			},
			{
				"........M.",
				".......MmM",
				"........g.",
				"........g.",
				"........g.",
				"........g.",
				"......ssg.",
				"........g.",
				"........g.",
				"........g.",
			},
			{
				".......MMm",
				".......MMM",
				".......MMm",
				"........g.",
				"........g.",
				"........g.",
				"......ssg.",
				"........g.",
				"........g.",
				"..........",
			},
		},
		Cape = { "..........", "cc........", "cc........", "cc........" },
	},
	Tank = {
		HeadRow = 1,
		BodyRow = 5,
		Heads = {
			{ "...aa.....", ".mmmmmmm..", ".mMkkeem..", ".nmmmmmm.." },
			{ ".m.....m..", ".mmmmmmm..", ".mmkkeem..", ".nmmmmmn.." },
			{ "..hhhhh...", ".hhhhhhh..", ".hhsses...", "..msssm..." },
		},
		Body = { "mmbbbbm...", ".bbllb....", ".aaaaa....", ".bbdbb....", ".dd.dd...." },
		Weapons = {
			{
				"..........",
				"..........",
				"..........",
				"..........",
				"......gg..",
				".....gaag.",
				".....gawag",
				".....gaaag",
				".....gGGGg",
				"......ggg.",
			},
			{
				"..........",
				"..........",
				"..........",
				"..........",
				"......mmm.",
				"......mMam",
				"......mMam",
				"......mMam",
				"......mnnm",
				"......mmm.",
			},
			{
				"..........",
				"..........",
				"..........",
				"..........",
				".....mmmm.",
				".....maam.",
				".....maam.",
				"......mm..",
				"......mm..",
				".......m..",
			},
		},
		Cape = nil,
	},
	Support = {
		HeadRow = 1,
		BodyRow = 5,
		Heads = {
			{ "..hhhh....", ".hhhhhhh..", ".hhssehh..", "..hhsshh.." },
			{ "...hhh....", ".hhhhhhh..", ".HhssesH..", "..hsss...." },
			{ "..hhhh.h..", ".hhhhhhh..", ".hhggses..", "..hssss..." },
		},
		Body = { "..bbbb....", ".bbllbbss.", ".bbbbbbb..", "bbbbabbbb.", "ddddadddd." },
		Weapons = {
			{
				"........wy",
				"........yy",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
			},
			{
				".......gyg",
				".......ggg",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
			},
			{
				"........y.",
				".......yyy",
				"........y.",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
				".........g",
			},
		},
		Cape = nil,
	},
}

local HALO: { string } = { "...YyyY...", "Y.......Y." }
local AURA: { string } = {
	"..........",
	"..........",
	"Y.........",
	"..........",
	"..........",
	".........Y",
	"Y.........",
	"..........",
	".........Y",
}

local function buildHeroCanvas(spec: UnitSpec): (Canvas, { [string]: string })
	local art = ROLE_ART[spec.Role] or ROLE_ART.DPS
	local look = lookFor(spec.Id)
	local rank = GameConstants.Rarity.Rank[spec.Rarity :: any] or 1
	local palette = basePalette(spec.Element, spec.Rarity, spec.Awakened)
	local skin = SKINS[look.Skin] or SKINS[1]
	local hair = HAIRS[look.Hair] or HAIRS.brown
	palette.s = skin
	palette.S = mix(skin, INK, 0.25)
	palette.h = hair
	palette.H = mix(hair, INK, 0.4)
	palette.j = mix(hair, "#FFFFFF", 0.35)
	palette.e = if spec.Element == "Dark" then "#8CF6FF" else "#1B1830"

	local canvas = newCanvas(10, 10)
	if art.Cape ~= nil and (rank >= 4 or spec.Awakened) then
		stamp(canvas, art.Cape, 0, art.BodyRow, false)
	end
	stamp(canvas, art.Body, 0, art.BodyRow, false)
	stamp(canvas, art.Heads[look.Head] or art.Heads[1], 0, art.HeadRow, false)
	stamp(canvas, art.Weapons[look.Weapon] or art.Weapons[1], 0, 0, false)
	if spec.Awakened then
		stamp(canvas, HALO, 0, 0, true)
		stamp(canvas, AURA, 0, 0, true)
	end
	return canvas, palette
end

-- =====================================================================
-- Arte: inimigos comuns, brutamontes e boneco de treino
-- =====================================================================

local MINION_BASE: { string } = {
	"..b....b..",
	".bbbbbbbb.",
	".blbbebeb.",
	".bbbbbbbb.",
	".bbddkkdb.",
	"..bbbbbb..",
	"..d....d..",
}

local MINION_ORNAMENT: { [string]: { string } } = {
	Fire = { "....y.....", "...yoy....", "..b.oo.b.." },
	Water = { "....l.....", "...lll....", "..b.l..b.." },
	Nature = { "..q....q..", "...q..q...", "..bq..qb.." },
	Light = { "...yyyy...", "..y....y..", "..b....b.." },
	Dark = { "...g..g...", "....gg....", "...gnng..." },
}

local BRUTE_BASE: { string } = {
	"...n..n...",
	"...bbbb...",
	"..bbebeb..",
	"bbbbbbbbbb",
	"nbbllbbbbn",
	"nnbbbbbbnn",
	"nn.bddb.nn",
	"...dd.dd..",
}

local BRUTE_ORNAMENT: { [string]: { string } } = {
	Fire = { "..........", "..........", "..........", "..........", "..........", "...booob..", "...boyob.." },
	Water = {
		"..........",
		"..........",
		"..l....l..",
		"ll......ll",
		"..........",
		"...blllb..",
		"..........",
		"..........",
		"",
	},
	Nature = { "..q....q..", "..q....q..", "q........q", "q........q", "..........", "...bqqb...", "..........", "" },
	Light = { "..........", "..........", "..........", "..........", "...gggg...", "..gGyyGg..", "..........", "" },
	Dark = { "..........", "..........", "..........", "..........", "....yy....", "...yddy...", "....yy....", "" },
}

local DUMMY: { string } = {
	"....nn....",
	"...nggn...",
	"...gaag...",
	"....nn....",
	".bbbbbbbb.",
	"..bbllbb..",
	"..bbaabb..",
	"...bbbb...",
	"....bb....",
	"..nnnnnn..",
}

local function buildMinionCanvas(spec: UnitSpec): (Canvas, { [string]: string })
	local palette = basePalette(spec.Element, "Common", false)
	palette.a = palette.g
	palette.e = if spec.Element == "Dark" then "#8CF6FF" else "#FFE766"
	local canvas = newCanvas(10, 10)
	if spec.Kind == "Minion" then
		stamp(canvas, MINION_BASE, 0, 3, false)
		stamp(canvas, MINION_ORNAMENT[spec.Element] or MINION_ORNAMENT.Fire, 0, 1, false)
	elseif spec.Kind == "Brute" then
		stamp(canvas, BRUTE_BASE, 0, 2, false)
		stamp(canvas, BRUTE_ORNAMENT[spec.Element] or BRUTE_ORNAMENT.Fire, 0, 2, false)
	else
		palette = basePalette("Light", "Common", false)
		palette.b = "#B07A3E"
		palette.l = "#D9A441"
		palette.d = "#7A4E22"
		palette.a = "#E0344F"
		stamp(canvas, DUMMY, 0, 0, false)
	end
	return canvas, palette
end

-- =====================================================================
-- Arte: pets (canvas 6x6)
-- =====================================================================

local PET_ART: { [string]: { string } } = {
	ember_wisp = { "..yy..", ".yllb.", "bbebeb", "bbbbbb", ".bddb.", "..dd.." },
	cog_beetle = { "a....a", ".bbbb.", "bgbbgb", "bbebeb", ".dddd.", "..gg.." },
	lumen_moth = { "w....w", "lw..wl", "llbbll", "lbebel", ".lbbl.", "..bb.." },
	umbra_gearcat = { "bd..db", "bbbbbb", "gbbbbg", "bbebeb", ".dddd.", "..gg.." },
	brass_phoenixling = { "..yy..", ".oyyo.", "gbbbbg", "gbebeg", ".gbbg.", "..oo.." },
	mist_kelpie = { "..ll..", ".llbb.", "lbbbbb", "bbebeb", ".bbbb.", "..ll.." },
	chrono_koi = { "..lll.", "bblbbb", "bbbbeb", "bbabbb", "b.bddb", "..dd.." },
	orrery_fox = { "y....y", "bb..bb", "bbbbbb", "bbebeb", ".bwwb.", ".yyyy." },
}

local SHINY_PALETTE: { [string]: string } = {
	b = "#FFD35A",
	l = "#FFF6C8",
	d = "#E08A2B",
	a = "#17B3A3",
	y = "#FFFFFF",
	g = "#7DE8DC",
}

local function buildPetCanvas(spec: UnitSpec, shiny: boolean): (Canvas, { [string]: string })
	local palette = basePalette(spec.Element, spec.Rarity, false)
	palette.e = if spec.Element == "Dark" then "#8CF6FF" else INK
	local canvas = newCanvas(6, 6)
	local rows = PET_ART[spec.Id]
	if rows == nil then
		rows = { "..bb..", ".bllb.", "bbebeb", "bbbbbb", ".bddb.", "..dd.." }
	end
	stamp(canvas, rows, 0, 0, false)
	if shiny then
		for key, value in SHINY_PALETTE do
			palette[key] = value
		end
		stamp(canvas, { "w....w", "......", "......", "......", "......", "w....w" }, 0, 0, true)
	end
	return canvas, palette
end

-- =====================================================================
-- Arte: chefes (canvas 14x14, desenho próprio por chefe)
-- =====================================================================

local function drawSlagColossus(c: Canvas)
	lineS(c, 2, 0, 4, 3, "n")
	lineS(c, 3, 0, 4, 2, "n")
	rect(c, 4, 2, 6, 4, "b")
	pxS(c, 5, 3, "e")
	rect(c, 5, 5, 4, 1, "k")
	pxS(c, 5, 5, "w")
	rect(c, 1, 6, 12, 2, "b")
	pxS(c, 1, 5, "n")
	pxS(c, 2, 5, "n")
	rectS(c, 0, 8, 3, 3, "b")
	rectS(c, 0, 11, 3, 2, "n")
	rect(c, 3, 8, 8, 4, "b")
	rect(c, 6, 8, 2, 4, "y")
	pxS(c, 6, 9, "o")
	rectS(c, 3, 12, 3, 2, "b")
	rectS(c, 3, 13, 3, 1, "n")
	autoShade(c, "b", "l", "d")
	setChar(c, 2, 9, "o")
	setChar(c, 4, 10, "o")
	setChar(c, 10, 8, "o")
	setChar(c, 12, 1, "-")
end

local function drawLeviathan(c: Canvas)
	path(c, {
		{ 9.5, 3.5, 3 },
		{ 7, 6.5, 2.6 },
		{ 4.5, 8.5, 2.5 },
		{ 4.5, 11, 2.3 },
		{ 8, 12, 2 },
		{ 11, 11, 1.5 },
		{ 13, 9, 0.9 },
	}, "b")
	rect(c, 10, 5, 4, 1, "k")
	rect(c, 11, 4, 1, 1, "w")
	rect(c, 13, 4, 1, 1, "w")
	setChar(c, 10, 2, "e")
	for _, p in { { 7, 0 }, { 9, 0 }, { 10, 1 }, { 6, 1 } } do
		setChar(c, p[1], p[2], "M")
	end
	for _, p in { { 5, 7 }, { 3, 9 }, { 3, 12 }, { 7, 13 }, { 11, 13 } } do
		setChar(c, p[1], p[2], "M")
	end
	autoShade(c, "b", "l", "d")
	setChar(c, 6, 7, "T")
	setChar(c, 7, 12, "T")
end

local function drawBehemoth(c: Canvas)
	ellipse(c, 6.5, 8.5, 6, 3.4, "b")
	ellipse(c, 11, 7, 2.3, 2.3, "b")
	rect(c, 1, 11, 2, 3, "b")
	rect(c, 4, 11, 2, 3, "b")
	rect(c, 8, 11, 2, 3, "b")
	rect(c, 11, 10, 2, 4, "b")
	line(c, 10, 5, 9, 2, "g")
	line(c, 9, 2, 8, 0, "g")
	line(c, 9, 3, 11, 1, "g")
	line(c, 12, 5, 13, 2, "g")
	line(c, 13, 2, 13, 0, "g")
	line(c, 12, 3, 11, 2, "g")
	autoShade(c, "b", "l", "d")
	setChar(c, 12, 6, "e")
	rect(c, 2, 5, 3, 1, "q")
	rect(c, 6, 5, 2, 1, "q")
	setChar(c, 3, 11, "g")
	setChar(c, 6, 11, "g")
	setChar(c, 9, 11, "g")
	setChar(c, 0, 8, "-")
	setChar(c, 0, 9, "b")
end

local function drawOrreryTitan(c: Canvas)
	rect(c, 5, 2, 4, 3, "b")
	pxS(c, 4, 1, "g")
	pxS(c, 5, 0, "g")
	setChar(c, 6, 1, "g")
	setChar(c, 7, 1, "g")
	pxS(c, 5, 3, "e")
	rect(c, 4, 5, 6, 5, "b")
	rectS(c, 1, 5, 3, 3, "b")
	rectS(c, 1, 8, 2, 3, "b")
	rectS(c, 4, 10, 2, 3, "b")
	rectS(c, 3, 13, 3, 1, "n")
	autoShade(c, "b", "l", "d")
	ring(c, 6.5, 7.5, 6.3, 2.2, "g")
	rect(c, 6, 7, 2, 2, "y")
	setChar(c, 0, 8, "y")
	setChar(c, 13, 6, "y")
	setChar(c, 6, 5, "y")
end

local function drawHourlessWarden(c: Canvas)
	ellipse(c, 6.5, 3, 3, 3, "d")
	rect(c, 5, 2, 4, 3, "k")
	setChar(c, 5, 3, "e")
	setChar(c, 8, 3, "e")
	for y = 5, 13 do
		local half = 2 + (y - 5) * 0.55
		rect(c, round(6.5 - half), y, round(half * 2) + 1, 1, "d")
	end
	ring(c, 6.5, 8.5, 2.3, 2.3, "g")
	line(c, 6, 8, 6, 6, "w")
	line(c, 7, 8, 8, 9, "w")
	for x = 1, 12, 2 do
		setChar(c, x, 13, "-")
	end
	line(c, 13, 0, 11, 13, "n")
	rect(c, 9, 0, 4, 1, "M")
	rect(c, 8, 1, 2, 1, "M")
	setChar(c, 8, 2, "M")
	autoShade(c, "d", "b", "d")
end

local function drawMagmaPendulum(c: Canvas)
	rect(c, 0, 0, 6, 2, "n")
	line(c, 2, 2, 9, 9, "g")
	line(c, 3, 2, 10, 9, "g")
	rect(c, 0, 12, 9, 2, "o")
	rect(c, 1, 12, 4, 1, "y")
	ellipse(c, 10, 9.5, 3.6, 3.6, "n")
	ellipse(c, 10, 9.5, 2.7, 2.7, "b")
	rect(c, 9, 8, 1, 1, "e")
	rect(c, 11, 8, 1, 1, "e")
	rect(c, 9, 11, 3, 1, "k")
	setChar(c, 10, 5, "n")
	setChar(c, 14, 9, "n")
	setChar(c, 6, 9, "n")
	setChar(c, 10, 13, "n")
	autoShade(c, "b", "l", "d")
end

local function drawAstrolabe(c: Canvas)
	ring(c, 6.5, 5.5, 5.5, 5.2, "g")
	ring(c, 6.5, 5.5, 3.4, 3.2, "G")
	rect(c, 6, 0, 2, 11, "g")
	rect(c, 1, 5, 12, 1, "g")
	ellipse(c, 6.5, 5.5, 1.8, 1.8, "b")
	rect(c, 6, 5, 2, 1, "e")
	for _, x in { 3, 5, 8, 10 } do
		rect(c, x, 11, 1, 3, "b")
	end
	autoShade(c, "b", "l", "d")
end

local function drawVerdigrisWyrm(c: Canvas)
	path(c, {
		{ 11, 3.5, 2.6 },
		{ 7, 2.2, 2 },
		{ 3.5, 3.5, 2.2 },
		{ 2.5, 7.5, 2.4 },
		{ 4.5, 11, 2.4 },
		{ 8.5, 12, 2.2 },
		{ 11.5, 10, 1.8 },
		{ 12.5, 7, 1 },
	}, "b")
	setChar(c, 10, 0, "g")
	setChar(c, 12, 0, "g")
	setChar(c, 10, 1, "g")
	setChar(c, 12, 1, "g")
	rect(c, 12, 4, 2, 1, "k")
	setChar(c, 12, 5, "w")
	setChar(c, 11, 3, "e")
	autoShade(c, "b", "l", "d")
	for _, p in { { 3, 4 }, { 2, 8 }, { 9, 12 }, { 8, 3 } } do
		setChar(c, p[1], p[2], "T")
	end
end

local function drawSeraph(c: Canvas)
	for _, tip in { { 0, 0 }, { 0, 3 }, { 0, 6 }, { 1, 9 } } do
		lineS(c, 5, 6, tip[1], tip[2], "w")
		lineS(c, 5, 5, tip[1] + 1, tip[2], "w")
	end
	lineS(c, 5, 7, 2, 5, "l")
	lineS(c, 5, 8, 3, 8, "l")
	rect(c, 5, 5, 4, 5, "b")
	rect(c, 4, 9, 6, 4, "b")
	ellipse(c, 6.5, 3.3, 1.9, 1.9, "s")
	pxS(c, 5, 3, "e")
	ring(c, 6.5, 0.8, 2.6, 0.9, "y")
	autoShade(c, "b", "l", "d")
	rect(c, 6, 6, 2, 4, "w")
	rect(c, 13, 0, 1, 14, "g")
	rect(c, 13, 0, 1, 2, "M")
	setChar(c, 12, 1, "y")
end

local function drawEscapement(c: Canvas)
	ellipse(c, 6.5, 6.5, 5.0, 5.0, "b")
	for step = 0, 7 do
		local angle = step * math.pi / 4
		local x = round(6.5 + math.cos(angle) * 6.0)
		local y = round(6.5 + math.sin(angle) * 6.0)
		rect(c, math.clamp(x - 1, 0, 12), math.clamp(y - 1, 0, 12), 2, 2, "n")
	end
	ellipse(c, 6.5, 6.5, 3.4, 3.4, "d")
	ellipse(c, 6.5, 6.5, 2.2, 1.7, "k")
	setChar(c, 6, 6, "e")
	setChar(c, 7, 6, "e")
	ellipse(c, 11.5, 11.5, 1.6, 1.6, "g")
	setChar(c, 11, 11, "k")
end

local BOSS_ART: { [string]: (Canvas) -> () } = {
	boss_slag_colossus = drawSlagColossus,
	boss_brineglass_leviathan = drawLeviathan,
	boss_rootwork_behemoth = drawBehemoth,
	boss_gilded_orrery_titan = drawOrreryTitan,
	boss_hourless_warden = drawHourlessWarden,
	boss_magma_pendulum = drawMagmaPendulum,
	boss_drowned_astrolabe = drawAstrolabe,
	boss_verdigris_wyrm = drawVerdigrisWyrm,
	boss_meridian_seraph = drawSeraph,
	boss_eternal_escapement = drawEscapement,
}

local function buildBossCanvas(spec: UnitSpec): (Canvas, { [string]: string })
	local palette = basePalette(spec.Element, "Legendary", false)
	palette.e = if spec.Element == "Dark" then "#8CF6FF" else "#FFF1B8"
	palette.s = "#F6D9B8"
	palette.a = palette.g
	local canvas = newCanvas(14, 14)
	local draw = BOSS_ART[spec.Id]
	if draw ~= nil then
		draw(canvas)
	else
		ellipse(canvas, 6.5, 7, 5.5, 5.5, "b")
		setChar(canvas, 8, 5, "e")
		autoShade(canvas, "b", "l", "d")
	end
	return canvas, palette
end

-- =====================================================================
-- Arte: ícones (canvas 10x10, verticalmente centralizados)
-- =====================================================================

local ICON_PALETTE: { [string]: string } = {
	y = "#F2A51A",
	Y = "#FFD86B",
	z = "#B45309",
	w = "#FFFFFF",
	i = "#F3E9D2",
	r = "#E0344F",
	R = "#8E1B31",
	o = "#F2643A",
	O = "#FFB36B",
	c = "#17B3A3",
	C = "#7DE8DC",
	u = "#3D8BE0",
	U = "#A8D4FF",
	N = "#1E3A8A",
	g = "#5BBF4A",
	G = "#2F7A33",
	p = "#A8B0BC",
	P = "#5E6677",
	q = "#D9A441",
	Q = "#8E5E1F",
	v = "#9CA0D8",
	V = "#4A4780",
	s = "#F6C9A0",
	b = "#8B5A2B",
	k = INK,
}

local ICONS: { [string]: { string } } = {
	Gold = {
		"...zzzz...",
		"..zYYYYz..",
		".zYyyyyYz.",
		".zYyYzyYz.",
		".zYyYzyYz.",
		".zYyYzyYz.",
		".zYyyyyYz.",
		"..zYYYYz..",
		"...zzzz...",
	},
	BoundGems = {
		"...CCCC...",
		"..CwwCCc..",
		".CwCCCCcc.",
		".CCCCCCcc.",
		"..CCCCcc..",
		"...CCcc...",
		"....cc....",
	},
	PremiumGems = {
		"..uUUUUu..",
		".uUwUUUUu.",
		"uUUUUUUUUu",
		".uUUUUUUu.",
		"..uUUUUu..",
		"...uUUu...",
		"....uu....",
	},
	MarketShards = {
		"....YY....",
		"...YwYq...",
		"..YwYYYq..",
		"..YYYYYq..",
		"..qYYYqq..",
		"..qqYqqQ..",
		"...qqqQ...",
		"....QQ....",
	},
	Fire = {
		".....o....",
		"....oo....",
		"...ooOo...",
		"..oooOoo..",
		"..ooOyOo..",
		".oooOyyOo.",
		".ooOyyyOo.",
		".ooOyyyOo.",
		"..ooOyOo..",
		"...oooo...",
	},
	Water = {
		".....u....",
		"....uu....",
		"...uUUu...",
		"..uUwUUu..",
		".uUwUUUuu.",
		".uUUUUUuu.",
		".uUUUUuuu.",
		"..uuuuuu..",
		"...uuuu...",
	},
	Nature = {
		"........GG",
		".....GGggG",
		"...GGgggGG",
		"..GgggwgG.",
		".GggwggGG.",
		".GgwgggG..",
		"GggggGG...",
		"GgGGG.....",
		"bG........",
		"b.........",
	},
	Light = {
		".....Y....",
		"..Y..Y..Y.",
		"...YyyY...",
		"..YyyyyY..",
		"YYyywwyyYY",
		"..YyyyyY..",
		"...YyyY...",
		"..Y..Y..Y.",
		".....Y....",
	},
	Dark = {
		"...VVVV...",
		"..VvvvV...",
		".VvvV.....",
		".VvvV...C.",
		".VvvV.....",
		".VvvVV....",
		"..VvvvVVV.",
		"...VvvvvV.",
		"....VVVV..",
	},
	Tank = {
		"qqqqqqqqqq",
		"quuuUuuuuq",
		"quuUUuuuuq",
		"quuUuuuuuq",
		"quuuuuuuuq",
		".quuuuuuq.",
		"..quuuuq..",
		"...quuq...",
		"....qq....",
	},
	DPS = {
		"........wp",
		".......wpp",
		"......wpp.",
		".....wpp..",
		"..q.wpp...",
		"...qpp....",
		"...qq.....",
		"..bqq.....",
		".bb.......",
		".b........",
	},
	Support = {
		"...yyyy...",
		"..ywwyyy..",
		"..yyyyyy..",
		"...yyyy...",
		"....q.....",
		"....q.....",
		"...q......",
		"...q......",
		"..q.......",
		"..q.......",
	},
	Burn = {
		".....r....",
		"....rr....",
		"...rrOr...",
		"..rrrOrr..",
		"..rrOOOr..",
		".rrrOOOOr.",
		".rrOOYYOr.",
		".rrOYYYOr.",
		"..rrOYOr..",
		"...rrrr...",
	},
	Poison = {
		".....G....",
		"....GG....",
		"...GggG...",
		"..GgggGG..",
		"..GkgkgG..",
		".GgggggGG.",
		".GgkkkgGG.",
		"..GgggGG..",
		"...GGGG...",
	},
	Freeze = {
		".....U....",
		"..U..U..U.",
		"...U.U.U..",
		"....UUU...",
		"UUUUUwUUUU",
		"....UUU...",
		"...U.U.U..",
		"..U..U..U.",
		".....U....",
	},
	Stun = {
		"....YYYY..",
		"...YYy....",
		"..YYy.....",
		".YYYYYYy..",
		"....YYy...",
		"...YYy....",
		"..YYy.....",
		".Yy.......",
	},
	Silence = {
		".pppppppp.",
		"pwwwwwwwrp",
		"pwkwkwkrwp",
		"pwwwwwrwwp",
		"pwwwwrwwwp",
		".ppprpppp.",
		"...pp.....",
	},
	Shield = {
		"cccccccccc",
		"cCCCwCCCCc",
		"cCCwCCCCCc",
		"cCCCCCCCCc",
		".cCCCCCCc.",
		"..cCCCCc..",
		"...cCCc...",
		"....cc....",
	},
	Regen = {
		"...GGGG...",
		"...GggG...",
		"...GggG...",
		"GGGGggGGGG",
		"Gggggggggg",
		"Gggggggggg",
		"GGGGggGGGG",
		"...GggG...",
		"...GggG...",
		"...GGGG...",
	},
	AttackUp = {
		"....RR....",
		"...RrrR...",
		"..RrrrrR..",
		"....pp....",
		"....pp....",
		"....pp....",
		"..qqqqqq..",
		"....bb....",
		"....bb....",
	},
	AttackDown = {
		"....pp....",
		"....pp....",
		"....pp....",
		"..qqqqqq..",
		"....bb....",
		"..RRRRRR..",
		"...RrrR...",
		"....RR....",
	},
	DefenseUp = {
		"....gg....",
		"...gGGg...",
		"..gGGGGg..",
		"....GG....",
		".uuuuuuuu.",
		".uUuuuuuu.",
		"..uuuuuu..",
		"...uuuu...",
		"....uu....",
	},
	DefenseDown = {
		"....rr....",
		"....rr....",
		"..rrrrrr..",
		"...rrrr...",
		".uuuuuuuu.",
		".uUuuuuuu.",
		"..uuuuuu..",
		"...uuuu...",
		"....uu....",
	},
	SpeedUp = {
		".C..C..C..",
		"..C..C..C.",
		"...C..C..C",
		"..C..C..C.",
		".C..C..C..",
	},
	Interrupt = {
		"qqqqqqqqqq",
		"qcccYcccCq",
		"qccYYcccCq",
		"qcccYYcccq",
		".qcccYYcq.",
		"..qccYcq..",
		"...qcYq...",
		"....qq....",
	},
	Star = {
		".....Y....",
		".....YY...",
		"....YYyY..",
		"YYYYYyyYYY",
		".YYyyyyyY.",
		"..YyyyyY..",
		"..YyyyyY..",
		".YyyYYyyY.",
		".YyY..YyY.",
		"..Y....Y..",
	},
	Lock = {
		"...pppp...",
		"..pP..Pp..",
		"..p....p..",
		".qqqqqqqq.",
		".qYYYYYYq.",
		".qYYkkYYq.",
		".qYYkkYYq.",
		".qYYYkYYq.",
		".qqqqqqqq.",
	},
	Check = {
		"........gg",
		".......ggG",
		"......ggG.",
		"gg...ggG..",
		"ggg.ggG...",
		".gggggG...",
		"..gggG....",
		"...gG.....",
	},
	Close = {
		"rr......rr",
		"rrr....rrr",
		".rrr..rrr.",
		"..rrrrrr..",
		"...rrrr...",
		"...rrrr...",
		"..rrrrrr..",
		".rrr..rrr.",
		"rrr....rrr",
		"rr......rr",
	},
	Play = {
		"cc........",
		"cCcc......",
		"cCCCcc....",
		"cCCCCCcc..",
		"cCCCCCCCc.",
		"cCCCCCCCc.",
		"cCCCCCcc..",
		"cCCCcc....",
		"cCcc......",
		"cc........",
	},
	Auto = {
		"...cccc...",
		"..ccCCcc..",
		"..cC..Cc..",
		"..cC..Cc..",
		"..cCCCCc..",
		"..cC..Cc..",
		"..cC..Cc..",
	},
	Settings = {
		"....pp....",
		".pp.pp.pp.",
		".pppppppp.",
		"..pPPPPp..",
		"pppPkkPppp",
		"pppPkkPppp",
		"..pPPPPp..",
		".pppppppp.",
		".pp.pp.pp.",
		"....pp....",
	},
	Gift = {
		"..yyy.yyy.",
		".yYYyyYYy.",
		"...yyyy...",
		"rrrrYYrrrr",
		"rRrrYYrrRr",
		"rrrrYYrrrr",
		"RRRRYYRRRR",
		"rrrrYYrrrr",
		"rrrrYYrrrr",
		"RRRRYYRRRR",
	},
	Trophy = {
		".yyyyyyyy.",
		"yyYYYYYYyy",
		"y.YYwwYY.y",
		"y.YYYYYY.y",
		".yyYYYYyy.",
		"...yYYy...",
		"....yy....",
		"....yy....",
		"..qqqqqq..",
		"..QQQQQQ..",
	},
	Book = {
		"..uuuuuuu.",
		".uUUUUUUuw",
		".uUyyyyUuw",
		".uUUUUUUuw",
		".uUyyyUUuw",
		".uUUUUUUuw",
		".uuuuuuuuw",
		".NNNNNNNww",
	},
	Shop = {
		"rwrwrwrwrw",
		"RwRwRwRwRw",
		"rrrrrrrrrr",
		"..........",
		".b......b.",
		".b.yyyy.b.",
		".b.yYYy.b.",
		".bbbbbbbb.",
	},
	Sword = {
		"w........w",
		"pw......wp",
		".pw....wp.",
		"..pw..wp..",
		"...pwwp...",
		"...qwwq...",
		"..qp..pq..",
		".bq....qb.",
		"bb......bb",
	},
	Summon = {
		"....CC....",
		"...CwwC...",
		"..CCwwCC..",
		"CCCwwwwCCC",
		"CwwwwwwwwC",
		"CwwwwwwwwC",
		"CCCwwwwCCC",
		"..CCwwCC..",
		"...CwwC...",
		"....CC....",
	},
	Forge = {
		"ppppppppp.",
		"pwppppppPP",
		".PPPPPPPP.",
		"...PPPP...",
		"...PPPP...",
		"..PPPPPP..",
		".PPPPPPPP.",
	},
	Crown = {
		"y...yy...y",
		"yy..yy..yy",
		"yYy.yy.yYy",
		"yYYyyyyYYy",
		"yYYYYYYYYy",
		"yYrYYcYYry",
		"yYYYYYYYYy",
		"qqqqqqqqqq",
	},
	Speed = {
		"Y..Y......",
		"yY..yY....",
		".yY..yY...",
		"..yY..yY..",
		".yY..yY...",
		"yY..yY....",
		"Y..Y......",
	},
	Sound = {
		"....w.....",
		"...ww..w..",
		"wwwww...w.",
		"wwwww.w.w.",
		"wwwww.w.w.",
		"wwwww...w.",
		"...ww..w..",
		"....w.....",
	},
	Retreat = {
		"bbwwwwwww.",
		"bwwwwwwwww",
		"bwwwwwwwww",
		"bwwwwwwww.",
		"bbwwwwww..",
		"b.........",
		"b.........",
		"b.........",
		"bb........",
	},
	Pet = {
		".pp....pp.",
		"pPPp..pPPp",
		"pPPp..pPPp",
		".pp.pp.pp.",
		"..pPPPPp..",
		".pPPPPPPp.",
		".pPPPPPPp.",
		"..pPPPPp..",
	},
	Question = {
		"..wwwwww..",
		".wwwwwwww.",
		".ww....ww.",
		"......www.",
		".....www..",
		"....www...",
		"....ww....",
		"..........",
		"....ww....",
		"....ww....",
	},
	Arrow = {
		"......y...",
		"......yy..",
		"yyyyyyyyy.",
		"yYYYYYYYYy",
		"yyyyyyyyy.",
		"......yy..",
		"......y...",
	},
	Heart = {
		".rrr..rrr.",
		"rwrrrrrrrr",
		"rrrrrrrrrr",
		"rrrrrrrrrr",
		".rrrrrrrr.",
		"..rrrrrr..",
		"...rrrr...",
		"....rr....",
	},
	Exclaim = {
		"...yyyy...",
		"...yYYy...",
		"...yYYy...",
		"...yYYy...",
		"...yYYy...",
		"....yy....",
		"..........",
		"...yyyy...",
		"...yYYy...",
		"...yyyy...",
	},
}

local function buildIconCanvas(key: string): Canvas
	local rows = ICONS[key] or ICONS.Question
	local canvas = newCanvas(10, 10)
	stamp(canvas, rows, 0, (10 - #rows) // 2, false)
	return canvas
end

-- =====================================================================
-- API pública
-- =====================================================================

local PixelGridFactory = {}

local function describe(defId: string): UnitSpec
	local hero = HeroCatalog.ById[defId]
	local awakened = false
	if hero == nil then
		local awakening = AwakeningCatalog.ById[defId]
		if awakening ~= nil then
			hero = HeroCatalog.ById[awakening.HeroId]
			awakened = true
		end
	end
	if hero ~= nil then
		return {
			Kind = "Hero",
			Id = hero.Id,
			Element = hero.Element,
			Rarity = hero.Rarity,
			Role = hero.Role,
			Awakened = awakened,
		}
	end
	local pet = PetCatalog.ById[defId]
	if pet ~= nil then
		return {
			Kind = "Pet",
			Id = pet.Id,
			Element = pet.Element,
			Rarity = pet.Rarity,
			Role = "Support",
			Awakened = false,
		}
	end
	local enemy = EnemyCatalog.ById[defId]
	if enemy ~= nil then
		local kind: UnitKind = "Minion"
		if enemy.Id == "training_dummy" then
			kind = "Dummy"
		elseif enemy.IsBoss then
			kind = "Boss"
		elseif enemy.Role == "Tank" then
			kind = "Brute"
		end
		return {
			Kind = kind,
			Id = enemy.Id,
			Element = enemy.Element,
			Rarity = "Common",
			Role = enemy.Role,
			Awakened = false,
		}
	end
	return { Kind = "Unknown", Id = defId, Element = "Light", Rarity = "Common", Role = "DPS", Awakened = false }
end

function PixelGridFactory.Describe(defId: string): UnitSpec
	return describe(defId)
end

local function finishUnit(
	canvas: Canvas,
	palette: { [string]: string },
	spec: UnitSpec,
	options: UnitOptions?
): PixelGrid
	local grid = canvasToGrid(canvas, palette)
	local outlineColor = INK
	local alt: string? = nil
	if spec.Awakened then
		outlineColor = GOLD_DARK
	end
	grid = addOutline(grid, outlineColor, alt)
	local facing = if options ~= nil and options.Facing ~= nil
		then options.Facing
		else (if spec.Kind == "Hero" or spec.Kind == "Pet" then "Right" else "Left")
	if facing == "Left" then
		grid = mirrorGrid(grid)
	end
	if options ~= nil and options.Silhouette == true then
		grid = silhouetteGrid(grid)
	end
	return grid
end

-- Corpo inteiro (heróis/inimigos 12x12, pets 8x8, chefes 16x16, desconhecido = "?").
function PixelGridFactory.BuildUnit(defId: string, options: UnitOptions?): PixelGrid
	local spec = describe(defId)
	if options ~= nil and options.Awakened == true and spec.Kind == "Hero" then
		spec.Awakened = true
	end
	if spec.Kind == "Unknown" then
		local grid = addOutline(canvasToGrid(buildIconCanvas("Question"), ICON_PALETTE), INK, nil)
		if options ~= nil and options.Silhouette == true then
			grid = silhouetteGrid(grid)
		end
		return grid
	end
	local canvas: Canvas
	local palette: { [string]: string }
	if spec.Kind == "Hero" then
		canvas, palette = buildHeroCanvas(spec)
	elseif spec.Kind == "Pet" then
		canvas, palette = buildPetCanvas(spec, options ~= nil and options.Shiny == true)
	elseif spec.Kind == "Boss" then
		canvas, palette = buildBossCanvas(spec)
	else
		canvas, palette = buildMinionCanvas(spec)
	end
	return finishUnit(canvas, palette, spec, options)
end

-- Busto para retratos: recorta o topo (cabeça e ombros). Pets e "?" ficam inteiros.
function PixelGridFactory.BuildPortrait(defId: string, options: UnitOptions?): PixelGrid
	local grid = PixelGridFactory.BuildUnit(defId, options)
	local spec = describe(defId)
	if spec.Kind == "Pet" or spec.Kind == "Unknown" then
		return grid
	end
	local size = round(grid.Width * 0.7)
	return cropGrid(grid, (grid.Width - size) // 2, 0, size, size)
end

function PixelGridFactory.BuildIcon(key: string): PixelGrid
	local grid = addOutline(canvasToGrid(buildIconCanvas(key), ICON_PALETTE), INK, nil)
	return grid
end

function PixelGridFactory.HasIcon(key: string): boolean
	return ICONS[key] ~= nil
end

-- Junta pixels iguais em retângulos. Gulosos nas duas orientações (linha primeiro / coluna primeiro);
-- fica a que gera menos retângulos.
local function mergeDirection(grid: PixelGrid, columnsFirst: boolean): { PixelRect }
	local w, h = grid.Width, grid.Height
	local cells = grid.Cells
	local used: { [number]: boolean } = {}
	local rects: { PixelRect } = {}
	local function at(x: number, y: number): string
		return cells[y * w + x + 1]
	end
	local function free(x: number, y: number, color: string): boolean
		return x < w and y < h and at(x, y) == color and not used[y * w + x + 1]
	end
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local color = at(x, y)
			if color ~= "" and not used[y * w + x + 1] then
				local rw, rh = 1, 1
				if columnsFirst then
					while free(x, y + rh, color) do
						rh += 1
					end
					while true do
						local ok = true
						for dy = 0, rh - 1 do
							if not free(x + rw, y + dy, color) then
								ok = false
								break
							end
						end
						if not ok then
							break
						end
						rw += 1
					end
				else
					while free(x + rw, y, color) do
						rw += 1
					end
					while true do
						local ok = true
						for dx = 0, rw - 1 do
							if not free(x + dx, y + rh, color) then
								ok = false
								break
							end
						end
						if not ok then
							break
						end
						rh += 1
					end
				end
				for dy = 0, rh - 1 do
					for dx = 0, rw - 1 do
						used[(y + dy) * w + x + dx + 1] = true
					end
				end
				table.insert(rects, { X = x, Y = y, W = rw, H = rh, Color = color })
			end
		end
	end
	return rects
end

function PixelGridFactory.Merge(grid: PixelGrid): { PixelRect }
	local best = mergeDirection(grid, false)
	local columns = mergeDirection(grid, true)
	if #columns < #best then
		best = columns
	end
	-- Mesma busca a partir do canto oposto (grade girada 180 graus), mapeando os retângulos de volta.
	local flipped: { string } = {}
	local total = grid.Width * grid.Height
	for i = 1, total do
		flipped[i] = grid.Cells[total - i + 1]
	end
	local turned: PixelGrid = { Width = grid.Width, Height = grid.Height, Cells = flipped }
	for _, columnsFirst in { false, true } do
		local candidate = mergeDirection(turned, columnsFirst)
		if #candidate < #best then
			local mapped: { PixelRect } = {}
			for _, r in candidate do
				table.insert(mapped, {
					X = grid.Width - r.X - r.W,
					Y = grid.Height - r.Y - r.H,
					W = r.W,
					H = r.H,
					Color = r.Color,
				})
			end
			best = mapped
		end
	end
	return best
end

-- Linhas de texto para depuração ('#' = pixel, '.' = vazio).
function PixelGridFactory.ToText(grid: PixelGrid): { string }
	local lines: { string } = {}
	for y = 0, grid.Height - 1 do
		local parts: { string } = {}
		for x = 0, grid.Width - 1 do
			parts[x + 1] = if grid.Cells[y * grid.Width + x + 1] == "" then "." else "#"
		end
		table.insert(lines, table.concat(parts))
	end
	return lines
end

PixelGridFactory.IconKeys = (function(): { string }
	local keys: { string } = {}
	for key in ICONS do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end)()

-- Confere a largura de todos os templates escritos à mão. Devolve a lista de problemas (vazia = ok).
function PixelGridFactory.Audit(): { string }
	local problems: { string } = {}
	local function check(name: string, rows: { string }, width: number)
		for index, row in rows do
			if #row ~= width then
				table.insert(problems, `{name}[{index}] tem {#row} colunas (esperado {width}): "{row}"`)
			end
		end
	end
	for role, art in ROLE_ART do
		check(`{role}.Body`, art.Body, 10)
		for i, head in art.Heads do
			check(`{role}.Head{i}`, head, 10)
		end
		for i, weapon in art.Weapons do
			check(`{role}.Weapon{i}`, weapon, 10)
			if #weapon ~= 10 then
				table.insert(problems, `{role}.Weapon{i} tem {#weapon} linhas`)
			end
		end
		if art.Cape ~= nil then
			check(`{role}.Cape`, art.Cape, 10)
		end
	end
	check("MinionBase", MINION_BASE, 10)
	check("BruteBase", BRUTE_BASE, 10)
	check("Dummy", DUMMY, 10)
	check("Halo", HALO, 10)
	check("Aura", AURA, 10)
	for element, rows in MINION_ORNAMENT do
		check("MinionOrnament." .. element, rows, 10)
	end
	for element, rows in BRUTE_ORNAMENT do
		for index, row in rows do
			if row ~= "" and #row ~= 10 then
				table.insert(problems, `BruteOrnament.{element}[{index}] tem {#row} colunas`)
			end
		end
	end
	for id, rows in PET_ART do
		check("Pet." .. id, rows, 6)
		if #rows ~= 6 then
			table.insert(problems, `Pet.{id} tem {#rows} linhas`)
		end
	end
	for key, rows in ICONS do
		check("Icon." .. key, rows, 10)
		if #rows > 10 then
			table.insert(problems, `Icon.{key} tem {#rows} linhas`)
		end
	end
	return problems
end

return PixelGridFactory
