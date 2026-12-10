--!strict
--[[
	ArenaBuilderService.luau — Constrói o mundo por código: Lobby (praça celestial com orrery) e as 5
	arenas diorama 2.5D (Agente 4).

	- Tudo Anchored, sem MeshId/TextureId inventado (só Parts, Cylinders, Balls e Materials).
	- Arenas: UM Model por tema, ModelStreamingMode = Persistent (a câmera vai até lá sem o personagem).
	  Os 24 jogadores usam a mesma arena; cada cliente desenha só a própria batalha (a arena não tem estado).
	- Marcadores: Folder "Slots" (Slot1..Slot10) e "CameraAnchor" em cada arena.
	- A iluminação por arena é trocada LOCALMENTE pelo CameraController; aqui o servidor só deixa o lobby pronto.
	- Orçamento de peças: Lobby <= ~500, arena <= ~140 (ver PartCounts()).
]]

local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

local WorldLayout = require("@game/ReplicatedStorage/Shared/Modules/WorldLayout")

type Theme = WorldLayout.Theme

type PartOptions = {
	Material: Enum.Material?,
	Shape: Enum.PartType?,
	Transparency: number?,
	Reflectance: number?,
	Collide: boolean?,
	Shadow: boolean?,
}

type Builder = { Model: Model, Count: number }

local PI = math.pi
local STONE_DARK = Color3.fromHex("#1B2438")
local STONE = Color3.fromHex("#243049")
local STONE_LIGHT = Color3.fromHex("#34456A")
local BRASS = Color3.fromHex("#C8963E")
local BRASS_DARK = Color3.fromHex("#8E5E1F")
local IVORY = Color3.fromHex("#F3E9D2")
local WARM = Color3.fromHex("#FFB35A")
local TEAL = Color3.fromHex("#17B3A3")
local ELEMENT_COLORS: { Color3 } = {
	Color3.fromHex("#F2643A"),
	Color3.fromHex("#3AA0F2"),
	Color3.fromHex("#5BBF4A"),
	Color3.fromHex("#F5D45B"),
	Color3.fromHex("#8F9BD0"),
}

local partCounts: { [string]: number } = {}

-- =====================================================================
-- Helpers de construção
-- =====================================================================

local function newBuilder(name: string): Builder
	local model = Instance.new("Model")
	model.Name = name
	return { Model = model, Count = 0 }
end

local function addPart(
	builder: Builder,
	name: string,
	size: Vector3,
	cframe: CFrame,
	color: Color3,
	options: PartOptions?
): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	local collide = false
	local shadow = false
	if options ~= nil then
		part.Material = options.Material or Enum.Material.SmoothPlastic
		if options.Shape ~= nil then
			part.Shape = options.Shape
		end
		part.Transparency = options.Transparency or 0
		part.Reflectance = options.Reflectance or 0
		collide = options.Collide == true
		shadow = options.Shadow == true
	end
	part.CanCollide = collide
	part.CanTouch = false
	part.CanQuery = collide
	part.CastShadow = shadow
	part.Parent = builder.Model
	builder.Count += 1
	return part
end

-- Placas de fundo: ocultas por padrão (não aparecem no lobby nem em outras arenas). O CameraController mostra,
-- só neste cliente, as da arena ativa (atributo Backdrop + BackdropTransparency).
local function markBackdrop(part: Part): Part
	part:SetAttribute("Backdrop", true)
	part:SetAttribute("BackdropTransparency", part.Transparency)
	part.Transparency = 1
	return part
end

local function box(
	builder: Builder,
	name: string,
	center: Vector3,
	size: Vector3,
	color: Color3,
	options: PartOptions?
): Part
	return addPart(builder, name, size, CFrame.new(center), color, options)
end

local function withShape(options: PartOptions?, shape: Enum.PartType): PartOptions
	local result: PartOptions = {}
	if options ~= nil then
		result.Material = options.Material
		result.Transparency = options.Transparency
		result.Reflectance = options.Reflectance
		result.Collide = options.Collide
		result.Shadow = options.Shadow
	end
	result.Shape = shape
	return result
end

-- Cilindro VERTICAL (eixo y).
local function column(
	builder: Builder,
	name: string,
	center: Vector3,
	radius: number,
	height: number,
	color: Color3,
	options: PartOptions?
): Part
	return addPart(
		builder,
		name,
		Vector3.new(height, radius * 2, radius * 2),
		CFrame.new(center) * CFrame.Angles(0, 0, PI / 2),
		color,
		withShape(options, Enum.PartType.Cylinder)
	)
end

-- Cilindro com eixo ao longo de X.
local function beamX(
	builder: Builder,
	name: string,
	center: Vector3,
	length: number,
	radius: number,
	color: Color3,
	options: PartOptions?
): Part
	return addPart(
		builder,
		name,
		Vector3.new(length, radius * 2, radius * 2),
		CFrame.new(center),
		color,
		withShape(options, Enum.PartType.Cylinder)
	)
end

-- Disco voltado para a câmera (eixo ao longo de z): engrenagens, sóis, relógios.
local function plate(
	builder: Builder,
	name: string,
	center: Vector3,
	radius: number,
	thickness: number,
	color: Color3,
	options: PartOptions?
): Part
	return addPart(
		builder,
		name,
		Vector3.new(thickness, radius * 2, radius * 2),
		CFrame.new(center) * CFrame.Angles(0, PI / 2, 0),
		color,
		withShape(options, Enum.PartType.Cylinder)
	)
end

local function ball(
	builder: Builder,
	name: string,
	center: Vector3,
	diameter: number,
	color: Color3,
	options: PartOptions?
): Part
	return addPart(
		builder,
		name,
		Vector3.new(diameter, diameter, diameter),
		CFrame.new(center),
		color,
		withShape(options, Enum.PartType.Ball)
	)
end

-- Anel de barras no plano XZ (horizontal) ou inclinado por `tilt`.
local function barRing(
	builder: Builder,
	name: string,
	center: Vector3,
	tilt: CFrame,
	radius: number,
	count: number,
	thickness: number,
	color: Color3,
	options: PartOptions?
)
	local length = 2 * PI * radius / count * 1.12
	local base = CFrame.new(center) * tilt
	for i = 1, count do
		local angle = (i - 1) / count * 2 * PI
		addPart(
			builder,
			name,
			Vector3.new(length, thickness, thickness),
			base * CFrame.Angles(0, angle, 0) * CFrame.new(0, 0, radius),
			color,
			options
		)
	end
end

-- Engrenagem de cenário (plano XY, de frente para a câmera): corpo + miolo + dentes.
local function gear(
	builder: Builder,
	name: string,
	center: Vector3,
	radius: number,
	teeth: number,
	body: Color3,
	hub: Color3,
	options: PartOptions?
)
	plate(builder, name .. "Body", center, radius, 2, body, options)
	plate(builder, name .. "Hub", center + Vector3.new(0, 0, 1.1), radius * 0.45, 0.6, hub, options)
	local toothSize = radius * 0.28
	for i = 1, teeth do
		local angle = (i - 1) / teeth * 2 * PI
		addPart(
			builder,
			name .. "Tooth",
			Vector3.new(toothSize, toothSize * 1.15, 2),
			CFrame.new(
				center
					+ Vector3.new(
						math.cos(angle) * (radius + toothSize * 0.35),
						math.sin(angle) * (radius + toothSize * 0.35),
						0
					)
			) * CFrame.Angles(0, 0, angle),
			body,
			options
		)
	end
end

local function hex(value: string): Color3
	return Color3.fromHex(value)
end

-- =====================================================================
-- Arenas
-- =====================================================================

type Ctx = {
	B: Builder,
	O: Vector3,
	T: Theme,
	Floor: Color3,
	FloorAlt: Color3,
	Dark: Color3,
	Mid: Color3,
	Light: Color3,
	Accent: Color3,
	Glow: Color3,
}

local function at(ctx: Ctx, x: number, y: number, z: number): Vector3
	return ctx.O + Vector3.new(x, y, z)
end

local NEON: PartOptions = { Material = Enum.Material.Neon }
local METAL: PartOptions = { Material = Enum.Material.Metal }
local GLASS: PartOptions = { Material = Enum.Material.Glass, Transparency = 0.5, Reflectance = 0.1 }

-- Chão limpo (onde os sprites leem bem), cenário de fundo em camadas e marcadores de slot.
local function buildCommon(ctx: Ctx, floorMaterial: Enum.Material)
	local b = ctx.B
	local floor = WorldLayout.ArenaFloor
	box(
		b,
		"Floor",
		at(ctx, 0, -floor.Thickness * 0.5, 0),
		Vector3.new(floor.HalfWidth * 2, floor.Thickness, floor.HalfDepth * 2),
		ctx.Floor,
		{ Material = floorMaterial, Shadow = true }
	)
	for i = 0, 7 do
		box(
			b,
			"FloorLine",
			at(ctx, 0, 0.03, -10.5 + i * 3),
			Vector3.new(floor.HalfWidth * 2, 0.06, 1.1),
			ctx.FloorAlt,
			{ Material = floorMaterial }
		)
	end
	box(
		b,
		"TrimFront",
		at(ctx, 0, 0.1, floor.HalfDepth + 0.2),
		Vector3.new(floor.HalfWidth * 2, 0.5, 0.5),
		ctx.Accent,
		METAL
	)
	box(
		b,
		"TrimBack",
		at(ctx, 0, 0.1, -floor.HalfDepth - 0.2),
		Vector3.new(floor.HalfWidth * 2, 0.5, 0.5),
		ctx.Accent,
		METAL
	)
	for _, side in { -1, 1 } do
		column(
			b,
			"SideColumn",
			at(ctx, side * (floor.HalfWidth - 1), 7, -9),
			1.3,
			14,
			ctx.Mid,
			{ Material = Enum.Material.Concrete }
		)
		box(
			b,
			"SideCap",
			at(ctx, side * (floor.HalfWidth - 1), 14.3, -9),
			Vector3.new(3.6, 0.8, 3.6),
			ctx.Accent,
			METAL
		)
	end
	-- Chão estendido sob todo o cenário (sem vazio nas bordas) e faixas de céu atrás.
	markBackdrop(
		box(b, "Ground", at(ctx, 0, -1.8, -110), Vector3.new(600, 1, 300), ctx.Dark, { Material = Enum.Material.Slate })
	)
	-- Céu: faixas OPACAS e contíguas (sem sobreposição, logo sem z-fighting/moiré), cobrindo qualquer proporção.
	local skyTop = hex(ctx.T.SkyTopHex)
	local skyBottom = hex(ctx.T.SkyBottomHex)
	local bands = 8
	for i = 1, bands do
		local t = (i - 1) / (bands - 1)
		markBackdrop(
			box(
				b,
				"SkyBand",
				at(ctx, 0, -20 + (i - 0.5) * 50, -150),
				Vector3.new(1400, 50, 2),
				skyBottom:Lerp(skyTop, t),
				nil
			)
		)
	end

	local slots = Instance.new("Folder")
	slots.Name = "Slots"
	slots.Parent = b.Model
	local enemyWidths: { number } = {}
	for index = 1, WorldLayout.MaxEnemies do
		enemyWidths[index] = WorldLayout.MinionWidth
	end
	local enemyPositions = WorldLayout.EnemyPositions(enemyWidths)
	for slot = 1, 10 do
		local localPos = if slot <= 5 then WorldLayout.AllyPosition(slot) else enemyPositions[slot - 5]
		local marker = addPart(
			b,
			`Slot{slot}`,
			Vector3.new(0.4, 0.2, 0.4),
			CFrame.new(at(ctx, localPos.X, localPos.Y + 0.1, localPos.Z)),
			ctx.Accent,
			{ Transparency = 1 }
		)
		marker.Parent = slots
	end
	local minX, maxX = WorldLayout.StageBounds(enemyWidths)
	local anchor = addPart(
		b,
		"CameraAnchor",
		Vector3.new(0.4, 0.4, 0.4),
		CFrame.new(at(ctx, (minX + maxX) * 0.5, WorldLayout.FocusHeight, 0)),
		ctx.Accent,
		{ Transparency = 1 }
	)
	anchor.Parent = b.Model
end

local function buildSolarForge(ctx: Ctx)
	local b = ctx.B
	local lavaCore = hex("#FFD27A")
	-- parede de fundo em camadas opacas: laranja incandescente (embaixo) a vinho (em cima)
	local wallLow = hex("#E8702C")
	local wallHigh = hex("#4A1224")
	for i = 1, 6 do
		local t = (i - 1) / 5
		box(
			b,
			"WallLayer",
			at(ctx, 0, (i - 0.5) * 12 - 1, -120),
			Vector3.new(400, 12, 3),
			wallLow:Lerp(wallHigh, t),
			nil
		)
	end
	-- rios de lava emissivos: no chão ao redor da faixa dos sprites e ao fundo
	box(b, "LavaChannel", at(ctx, 0, 0.07, -8.2), Vector3.new(64, 0.14, 1.4), ctx.Accent, NEON)
	box(b, "LavaChannelCore", at(ctx, 0, 0.1, -8.2), Vector3.new(64, 0.1, 0.45), lavaCore, NEON)
	box(b, "LavaFront", at(ctx, 0, -0.5, 14.4), Vector3.new(200, 0.2, 2.6), ctx.Accent, NEON)
	box(b, "LavaFrontCore", at(ctx, 0, -0.38, 14.4), Vector3.new(200, 0.1, 0.8), lavaCore, NEON)
	for _, z in { -26, -44 } do
		box(b, "LavaRiver", at(ctx, 0, -1.2, z), Vector3.new(600, 0.2, 5), ctx.Accent, NEON)
		box(b, "LavaRiverCore", at(ctx, 0, -1.08, z), Vector3.new(600, 0.1, 1.6), lavaCore, NEON)
	end
	for _, x in { -44, -16, 16, 44 } do
		box(b, "LavaFall", at(ctx, x, -1.15, -35), Vector3.new(3, 0.2, 22), ctx.Accent, NEON)
	end
	box(b, "LavaCrack", at(ctx, -22, 0.07, 6), Vector3.new(7, 0.12, 0.5), ctx.Accent, NEON)
	box(b, "LavaCrack", at(ctx, 22, 0.07, 7), Vector3.new(7, 0.12, 0.5), ctx.Accent, NEON)
	-- fornalhas (camada 1) com metal incandescente
	for index, x in { -24, -8, 8, 24 } do
		box(b, "Furnace", at(ctx, x, 3, -16), Vector3.new(7, 6, 5), ctx.Mid, { Material = Enum.Material.Brick })
		box(b, "FurnaceMouth", at(ctx, x, 2.2, -13.45), Vector3.new(3.6, 2.4, 0.3), ctx.Glow, NEON)
		box(b, "FurnaceBand", at(ctx, x, 5.6, -13.4), Vector3.new(7.2, 0.4, 0.3), ctx.Accent, NEON)
		local chimney = column(b, "Chimney", at(ctx, x + 2.2, 9.5, -16.5), 0.9, 8, ctx.Light, METAL)
		box(b, "ChimneyGlow", at(ctx, x + 2.2, 13.6, -16.5), Vector3.new(2.2, 0.4, 2.2), ctx.Accent, NEON)
		if index == 1 or index == 3 then
			local embers = Instance.new("ParticleEmitter")
			embers.Rate = 7
			embers.Lifetime = NumberRange.new(2, 3.5)
			embers.Speed = NumberRange.new(3, 6)
			embers.SpreadAngle = Vector2.new(25, 25)
			embers.Size = NumberSequence.new(0.35, 0)
			embers.LightEmission = 1
			embers.Color = ColorSequence.new(ctx.Glow, ctx.Accent)
			embers.Parent = chimney
		end
	end
	-- engrenagens gigantes (camada 2): aro metálico quente, miolo incandescente
	for index, x in { -30, 2, 32 } do
		local radius = if index == 2 then 17 else 12
		gear(b, "Gear", at(ctx, x, 12, -34), radius, 10, ctx.Mid, ctx.Accent, METAL)
	end
	-- chaminés e sol-forja (camada 3)
	for _, x in { -60, -30, 0, 30, 60 } do
		column(b, "Smokestack", at(ctx, x, 35, -75), 4.5, 70, ctx.Dark, { Material = Enum.Material.Concrete })
		column(b, "StackGlow", at(ctx, x, 69.5, -75), 4.7, 1.2, ctx.Accent, NEON)
	end
	plate(b, "ForgeSun", at(ctx, 0, 58, -98), 34, 1, ctx.Glow, NEON)
	plate(b, "ForgeSunCore", at(ctx, 0, 58, -96.5), 25, 1, lavaCore, NEON)
	-- bigornas no primeiro plano (topo em brasa)
	for _, side in { -1, 1 } do
		box(b, "AnvilBase", at(ctx, side * 27, 0.8, 8.5), Vector3.new(3, 1.6, 2), ctx.Dark, METAL)
		box(b, "AnvilTop", at(ctx, side * 27, 1.9, 8.5), Vector3.new(4.4, 0.8, 2.2), ctx.Accent, NEON)
	end
end

local function buildAlchemicTide(ctx: Ctx)
	local b = ctx.B
	box(
		b,
		"ShallowWater",
		at(ctx, 0, 0.08, 10.2),
		Vector3.new(64, 0.16, 3.6),
		ctx.Accent,
		{ Material = Enum.Material.Glass, Transparency = 0.45 }
	)
	for index, radius in { 9, 6.5, 4 } do
		column(
			b,
			"TideRing",
			at(ctx, 0, 0.03 + index * 0.02, -1),
			radius,
			0.06,
			ctx.FloorAlt:Lerp(ctx.Light, index * 0.12),
			nil
		)
	end
	-- tubos de vidro com líquido brilhante
	for index, x in { -26, -16, -6, 6, 16, 26 } do
		column(b, "GlassTube", at(ctx, x, 5, -15), 1.6, 10, ctx.Light, GLASS)
		local level = 3.5 + (index % 3) * 1.6
		column(b, "Liquid", at(ctx, x, level * 0.5, -15), 1.2, level, ctx.Glow, NEON)
		column(b, "TubeCap", at(ctx, x, 10.2, -15), 1.9, 0.6, ctx.Mid, METAL)
	end
	-- tubulações de latão
	for _, y in { 4, 8, 12 } do
		beamX(b, "Pipe", at(ctx, 0, y, -22), 64, 1.1, ctx.Mid, METAL)
		for _, x in { -24, -8, 8, 24 } do
			beamX(b, "PipeJoint", at(ctx, x, y, -22), 1, 1.5, ctx.Light, METAL)
		end
	end
	-- alambiques
	for _, x in { -29, -11, 11, 29 } do
		ball(b, "Flask", at(ctx, x, 2.6, -9.5), 5, ctx.Light, GLASS)
		ball(b, "FlaskLiquid", at(ctx, x, 1.6, -9.5), 3, ctx.Accent, NEON)
		column(b, "FlaskNeck", at(ctx, x, 6.2, -9.5), 0.8, 3, ctx.Light, GLASS)
	end
	-- colunas (camada 3)
	for _, x in { -60, -40, -20, 0, 20, 40, 60 } do
		column(b, "TideColumn", at(ctx, x, 30, -62), 2.5, 60, ctx.Mid, { Material = Enum.Material.Concrete })
	end
	-- bolhas
	for i = 1, 14 do
		local x = -34 + (i * 53 % 68)
		local y = 4 + (i * 37 % 26)
		ball(
			b,
			"Bubble",
			at(ctx, x, y, -26 - (i % 4) * 4),
			0.8 + (i % 3) * 0.4,
			ctx.Glow,
			{ Material = Enum.Material.Neon, Transparency = 0.3 }
		)
	end
end

local function buildGearGarden(ctx: Ctx)
	local b = ctx.B
	local wood = hex("#6B4A2B")
	-- trilha de pedras
	box(b, "Path", at(ctx, 0, 0.04, 4.5), Vector3.new(64, 0.08, 4), ctx.FloorAlt, { Material = Enum.Material.Pebble })
	for i = 1, 10 do
		column(
			b,
			"StepStone",
			at(ctx, -28 + i * 5.6, 0.07, 9.4),
			1.2,
			0.14,
			ctx.Light,
			{ Material = Enum.Material.Slate }
		)
	end
	-- árvores (camada 1)
	for index, x in { -28, -14, 0, 14, 28 } do
		local height = 8 + (index % 3) * 2
		column(b, "Trunk", at(ctx, x, height * 0.5, -16), 1, height, wood, { Material = Enum.Material.Wood })
		ball(b, "Leaves", at(ctx, x, height + 2.5, -16), 8, ctx.Mid, { Material = Enum.Material.Grass })
		ball(b, "Leaves", at(ctx, x - 2.4, height + 0.8, -15), 5.5, ctx.Accent, { Material = Enum.Material.Grass })
		ball(b, "Leaves", at(ctx, x + 2.4, height + 1.2, -15), 5.5, ctx.Floor, { Material = Enum.Material.Grass })
	end
	for index, x in { -21, -7, 7, 21, 31, -31 } do
		box(
			b,
			"Hedge",
			at(ctx, x, 1.5, -12.6),
			Vector3.new(7, 3, 2.6),
			if index % 2 == 0 then ctx.Dark else ctx.Floor,
			{ Material = Enum.Material.Grass }
		)
	end
	-- engrenagens cobertas de musgo (camada 2)
	gear(b, "Gear", at(ctx, -22, 13, -36), 13, 10, ctx.Mid, ctx.Dark, METAL)
	gear(b, "Gear", at(ctx, 20, 15, -38), 16, 10, ctx.Dark, ctx.Mid, METAL)
	-- treliças de latão
	for _, side in { -1, 1 } do
		local x = side * 20
		column(b, "TrellisPost", at(ctx, x - 3, 4.5, -9), 0.35, 9, ctx.Light, METAL)
		column(b, "TrellisPost", at(ctx, x + 3, 4.5, -9), 0.35, 9, ctx.Light, METAL)
		box(b, "TrellisTop", at(ctx, x, 9.2, -9), Vector3.new(6.8, 0.5, 0.5), ctx.Light, METAL)
		box(b, "TrellisBar", at(ctx, x - 1.7, 8.4, -9), Vector3.new(2.6, 0.4, 0.4), ctx.Light, METAL)
		box(b, "TrellisBar", at(ctx, x + 1.7, 8.4, -9), Vector3.new(2.6, 0.4, 0.4), ctx.Light, METAL)
	end
	-- copas gigantes ao fundo (camada 3)
	for _, x in { -80, -40, 0, 40, 80 } do
		column(b, "FarTrunk", at(ctx, x, 20, -72), 3.2, 40, wood, { Material = Enum.Material.Wood })
		ball(b, "FarCanopy", at(ctx, x, 46, -72), 42, ctx.Mid, { Material = Enum.Material.Grass })
	end
	-- feixes de luz
	for _, x in { -40, -14, 16, 42 } do
		box(
			b,
			"LightShaft",
			at(ctx, x, 30, -48),
			Vector3.new(3.5, 70, 3.5),
			ctx.Glow,
			{ Material = Enum.Material.Neon, Transparency = 0.88 }
		)
	end
	-- flores
	for i = 1, 12 do
		ball(b, "Flower", at(ctx, -30 + i * 5, 0.35, 11.2), 0.7, if i % 2 == 0 then ctx.Glow else ctx.Accent, NEON)
	end
end

local function buildGoldenObservatory(ctx: Ctx)
	local b = ctx.B
	local marble: PartOptions = { Material = Enum.Material.Marble }
	-- incrustações de ouro
	for _, radius in { 6, 9.5 } do
		column(b, "GoldInlay", at(ctx, 0, 0.04, -1), radius + 0.3, 0.06, ctx.Accent, METAL)
		column(b, "InlayFill", at(ctx, 0, 0.07, -1), radius, 0.06, ctx.Floor, marble)
	end
	-- colunas (camada 1)
	for _, x in { -30, -18, -6, 6, 18, 30 } do
		box(b, "ColumnBase", at(ctx, x, 0.5, -15), Vector3.new(3.6, 1, 3.6), ctx.Light, marble)
		column(b, "ColumnShaft", at(ctx, x, 7, -15), 1.2, 12, ctx.Light, marble)
		box(b, "ColumnCap", at(ctx, x, 13.5, -15), Vector3.new(3.8, 1, 3.8), ctx.Accent, METAL)
	end
	box(b, "Architrave", at(ctx, 0, 15, -15), Vector3.new(66, 2, 3.2), ctx.Light, marble)
	-- observatório com domo e telescópio (camada 2)
	box(b, "Hall", at(ctx, 0, 8, -40), Vector3.new(52, 16, 24), ctx.Light, marble)
	ball(b, "Dome", at(ctx, 0, 16, -40), 36, ctx.Mid, { Material = Enum.Material.Metal, Reflectance = 0.15 })
	box(b, "DomeSlit", at(ctx, 0, 22, -23), Vector3.new(3.2, 14, 0.4), ctx.Glow, NEON)
	addPart(
		b,
		"Telescope",
		Vector3.new(24, 4, 4),
		CFrame.new(at(ctx, 16, 26, -26)) * CFrame.Angles(0, 0, PI / 4),
		ctx.Accent,
		withShape(METAL, Enum.PartType.Cylinder)
	)
	box(b, "TelescopeMount", at(ctx, 16, 15, -26), Vector3.new(3, 10, 3), ctx.Dark, METAL)
	-- halo de estrelas (camada 3)
	barRing(b, "StarHalo", at(ctx, 0, 42, -80), CFrame.Angles(PI / 2, 0, 0), 36, 24, 1.6, ctx.Glow, NEON)
	plate(b, "HaloSun", at(ctx, 0, 42, -80), 16, 1, ctx.Glow, { Material = Enum.Material.Neon, Transparency = 0.3 })
	-- degraus e estrelas flutuantes
	for i = 0, 2 do
		box(b, "Step", at(ctx, 0, 0.3 + i * 0.3, -12.2 - i * 1.2), Vector3.new(64, 0.6, 1.4), ctx.FloorAlt, marble)
	end
	for i = 1, 10 do
		ball(b, "Star", at(ctx, -48 + i * 9.6, 20 + (i * 17 % 30), -55 - (i % 3) * 8), 1.3, ctx.Glow, NEON)
	end
end

local function buildEclipseClockwork(ctx: Ctx)
	local b = ctx.B
	-- mostrador de relógio no chão
	column(b, "ClockRim", at(ctx, 0, 0.04, -1), 10.4, 0.06, ctx.Mid, METAL)
	column(b, "ClockFace", at(ctx, 0, 0.07, -1), 10, 0.06, ctx.FloorAlt, nil)
	for i = 1, 12 do
		local angle = (i - 1) / 12 * 2 * PI
		addPart(
			b,
			"HourMark",
			Vector3.new(0.5, 0.06, 1.5),
			CFrame.new(at(ctx, 0, 0.11, -1)) * CFrame.Angles(0, angle, 0) * CFrame.new(0, 0, 8.4),
			ctx.Light,
			nil
		)
	end
	box(b, "HandLong", at(ctx, 0, 0.12, -1), Vector3.new(0.5, 0.06, 7), ctx.Accent, NEON)
	box(b, "HandShort", at(ctx, 2, 0.12, -1), Vector3.new(4, 0.06, 0.5), ctx.Accent, NEON)
	-- eclipse (camada 3): halo azul, coroa teal, anel dourado e disco escuro, todos opacos e em z distintos
	plate(b, "EclipseHalo", at(ctx, 0, 55, -100), 38, 1, hex("#1B3E78"), NEON)
	plate(b, "EclipseCorona", at(ctx, 0, 55, -98.8), 30, 1, ctx.Accent, NEON)
	plate(b, "EclipseRing", at(ctx, 0, 55, -97.6), 27, 1, hex("#F2C14A"), NEON)
	plate(b, "EclipseDisc", at(ctx, 0, 55, -96.4), 24, 1.2, hex("#04050C"), nil)
	-- pêndulos (camada 2)
	for _, x in { -30, 0, 30 } do
		column(b, "PendulumRod", at(ctx, x, 27, -30), 0.3, 30, ctx.Mid, METAL)
		ball(b, "PendulumBob", at(ctx, x, 10, -30), 6, ctx.Light, { Material = Enum.Material.Metal, Reflectance = 0.2 })
		box(b, "PendulumMount", at(ctx, x, 43, -30), Vector3.new(4, 2, 4), ctx.Dark, METAL)
	end
	-- torres sombrias
	for _, x in { -62, -42, -22, 22, 42, 62 } do
		box(b, "Tower", at(ctx, x, 20, -48), Vector3.new(8, 40, 8), ctx.Dark, { Material = Enum.Material.Slate })
		box(
			b,
			"TowerFace",
			at(ctx, x - 1.4, 18, -43.9),
			Vector3.new(5.2, 34, 0.3),
			hex("#1E2A52"),
			{ Material = Enum.Material.Slate }
		)
		box(b, "TowerWindow", at(ctx, x, 26, -43.6), Vector3.new(1.2, 6, 0.3), ctx.Glow, NEON)
		box(b, "TowerRoof", at(ctx, x, 41, -48), Vector3.new(9.2, 2, 9.2), ctx.Mid, METAL)
	end
	-- engrenagens do relógio
	gear(b, "Gear", at(ctx, -14, 22, -58), 15, 10, ctx.Mid, ctx.Dark, METAL)
	gear(b, "Gear", at(ctx, 20, 30, -60), 20, 10, ctx.Dark, ctx.Mid, METAL)
	gear(b, "Gear", at(ctx, 46, 16, -56), 11, 10, ctx.Mid, ctx.Dark, METAL)
	-- lâmpadas
	for i = 1, 8 do
		local x = -28 + (i - 1) * 8
		column(b, "LampPost", at(ctx, x, 1, -10.6), 0.15, 2, ctx.Mid, METAL)
		ball(b, "LampOrb", at(ctx, x, 2.3, -10.6), 1.4, ctx.Glow, NEON)
	end
end

local THEME_BUILDERS: { [string]: (Ctx) -> () } = {
	arena_solar_forge = buildSolarForge,
	arena_alchemic_tide = buildAlchemicTide,
	arena_gear_garden = buildGearGarden,
	arena_golden_observatory = buildGoldenObservatory,
	arena_eclipse_clockwork = buildEclipseClockwork,
}

local FLOOR_MATERIALS: { [string]: Enum.Material } = {
	arena_solar_forge = Enum.Material.Slate,
	arena_alchemic_tide = Enum.Material.Marble,
	arena_gear_garden = Enum.Material.Grass,
	arena_golden_observatory = Enum.Material.Marble,
	arena_eclipse_clockwork = Enum.Material.Slate,
}

local function buildArena(themeId: string, parent: Instance)
	local theme = WorldLayout.GetTheme(themeId)
	local origin = WorldLayout.ArenaOrigin(themeId)
	local builder = newBuilder(themeId)
	local ctx: Ctx = {
		B = builder,
		O = Vector3.new(origin.X, origin.Y, origin.Z),
		T = theme,
		Floor = hex(theme.FloorHex),
		FloorAlt = hex(theme.FloorAltHex),
		Dark = hex(theme.DarkHex),
		Mid = hex(theme.MidHex),
		Light = hex(theme.LightHex),
		Accent = hex(theme.AccentHex),
		Glow = hex(theme.GlowHex),
	}
	buildCommon(ctx, FLOOR_MATERIALS[themeId] or Enum.Material.Slate)
	local themed = THEME_BUILDERS[themeId]
	if themed ~= nil then
		themed(ctx)
	end
	builder.Model:SetAttribute("ThemeId", themeId)
	builder.Model:SetAttribute("Origin", ctx.O)
	builder.Model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	builder.Model.Parent = parent
	partCounts[themeId] = builder.Count
end

-- =====================================================================
-- Lobby: praça celestial com orrery
-- =====================================================================

local function lamp(builder: Builder, position: Vector3, height: number)
	box(
		builder,
		"PillarBase",
		position + Vector3.new(0, 0.6, 0),
		Vector3.new(3.2, 1.2, 3.2),
		STONE_LIGHT,
		{ Material = Enum.Material.Slate, Collide = true, Shadow = true }
	)
	column(
		builder,
		"PillarShaft",
		position + Vector3.new(0, 1.2 + height * 0.5, 0),
		0.9,
		height,
		STONE,
		{ Material = Enum.Material.Marble, Collide = true, Shadow = true }
	)
	box(
		builder,
		"PillarCap",
		position + Vector3.new(0, 1.2 + height + 0.4, 0),
		Vector3.new(3.2, 0.8, 3.2),
		BRASS,
		{ Material = Enum.Material.Metal, Shadow = true }
	)
	local orb = ball(builder, "PillarLamp", position + Vector3.new(0, 1.2 + height + 1.6, 0), 1.7, WARM, NEON)
	local light = Instance.new("PointLight")
	light.Color = WARM
	light.Range = 26
	light.Brightness = 1.6
	light.Shadows = false
	light.Parent = orb
end

local function buildLobbyInto(parent: Instance)
	local b = newBuilder(WorldLayout.LobbyName)
	local solid: PartOptions = { Material = Enum.Material.Slate, Collide = true, Shadow = true }
	local brassOptions: PartOptions = { Material = Enum.Material.Metal, Collide = true }

	-- terreno e degraus da praça (3 camadas de altura), piso liso em anéis concêntricos de 2 tons
	local paveA = Color3.fromHex("#3F5079")
	local paveB = Color3.fromHex("#566A94")
	local smooth: PartOptions = { Material = Enum.Material.SmoothPlastic, Collide = true, Shadow = true }
	column(b, "FarGround", Vector3.new(0, -8, 0), 150, 1, Color3.fromHex("#0F1526"), { Material = Enum.Material.Slate })
	column(b, "BrassRim1", Vector3.new(0, -1, 0), 64.8, 1.8, BRASS_DARK, brassOptions)
	column(b, "Tier1", Vector3.new(0, -1, 0), 64, 2, paveA, smooth)
	column(b, "BrassRim2", Vector3.new(0, -0.5, 0), 46.8, 3.1, BRASS, brassOptions)
	column(b, "Tier2", Vector3.new(0, -0.4, 0), 46, 3.2, paveA, smooth)
	column(b, "BrassRim3", Vector3.new(0, 0.1, 0), 26.8, 4.3, BRASS, brassOptions)
	column(b, "Tier3", Vector3.new(0, 0.2, 0), 26, 4.4, paveA, smooth)
	local flat: PartOptions = { Material = Enum.Material.SmoothPlastic }
	local ringSets: { { Top: number, Radii: { number } } } = {
		{ Top = 0, Radii = { 60, 56, 52 } },
		{ Top = 1.2, Radii = { 42, 38, 34, 30 } },
		{ Top = 2.4, Radii = { 22, 18, 14, 10 } },
	}
	for _, set in ringSets do
		for k, radius in set.Radii do
			column(
				b,
				"FloorRing",
				Vector3.new(0, set.Top + 0.02 * k, 0),
				radius,
				0.04,
				if k % 2 == 1 then paveB else paveA,
				flat
			)
		end
	end

	-- caminhos: 8 direções (múltiplos de 45°) da praça central até o muro; lajes claras com friso de latão,
	-- niveladas com o piso de cada degrau
	local slabLight = Color3.fromHex("#D9D2BE")
	local segments: { { Top: number, Start: number, Length: number, Count: number } } = {
		{ Top = 2.4, Start = 10, Length = 6.8, Count = 2 },
		{ Top = 1.2, Start = 28, Length = 7.6, Count = 2 },
		{ Top = 0, Start = 48, Length = 6.6, Count = 2 },
	}
	for direction = 0, 7 do
		local angle = direction * PI / 4
		local frame = CFrame.Angles(0, angle, 0)
		for _, segment in segments do
			for index = 1, segment.Count do
				local radius = segment.Start + (index - 1) * (segment.Length + 0.6) + segment.Length * 0.5
				-- a plataforma de spawn ocupa o fim do caminho de +z
				local skip = direction == 0 and segment.Top == 1.2 and index == 2
				if not skip then
					addPart(
						b,
						"PathFrieze",
						Vector3.new(4.1, 0.08, segment.Length + 0.5),
						frame * CFrame.new(0, segment.Top + 0.1, radius),
						BRASS,
						brassOptions
					)
					addPart(
						b,
						"PathSlab",
						Vector3.new(3.5, 0.06, segment.Length),
						frame * CFrame.new(0, segment.Top + 0.13, radius),
						slabLight,
						flat
					)
				end
			end
		end
	end

	-- pedestal e orrery
	local center = WorldLayout.Lobby.OrreryCenter
	local top = Vector3.new(center.X, center.Y, center.Z)
	column(
		b,
		"OrreryBase",
		top + Vector3.new(0, 1, 0),
		8,
		2,
		BRASS_DARK,
		{ Material = Enum.Material.Metal, Collide = true, Shadow = true }
	)
	column(
		b,
		"OrreryDais",
		top + Vector3.new(0, 2.5, 0),
		5.4,
		3,
		STONE_LIGHT,
		{ Material = Enum.Material.Marble, Collide = true, Shadow = true }
	)
	column(b, "OrreryPillar", top + Vector3.new(0, 9, 0), 0.9, 12, BRASS, METAL)
	local sunPosition = top + Vector3.new(0, 16, 0)
	local sun = ball(b, "OrrerySun", sunPosition, 7, hex("#FFD58A"), NEON)
	ball(b, "OrrerySunHalo", sunPosition, 10.5, hex("#FFB35A"), { Material = Enum.Material.Neon, Transparency = 0.8 })
	local sunLight = Instance.new("PointLight")
	sunLight.Color = WARM
	sunLight.Range = 70
	sunLight.Brightness = 2.2
	sunLight.Parent = sun

	local rings: { { Radius: number, Tilt: CFrame, Color: Color3 } } = {
		{ Radius = 9.5, Tilt = CFrame.identity, Color = BRASS },
		{ Radius = 13.5, Tilt = CFrame.Angles(math.rad(38), 0, 0), Color = BRASS_DARK },
		{ Radius = 17.5, Tilt = CFrame.Angles(0, 0, math.rad(-52)), Color = IVORY },
	}
	for index, ringDef in rings do
		barRing(
			b,
			"OrreryRing",
			sunPosition,
			ringDef.Tilt,
			ringDef.Radius,
			20,
			0.7,
			ringDef.Color,
			{ Material = Enum.Material.Metal, Shadow = false }
		)
		local planetAngle = index * 1.9
		local offset = (CFrame.new(sunPosition) * ringDef.Tilt * CFrame.Angles(0, planetAngle, 0) * CFrame.new(
			0,
			0,
			ringDef.Radius
		)).Position
		ball(b, "OrreryPlanet", offset, 2.4 + index * 0.4, ELEMENT_COLORS[index], { Material = Enum.Material.Neon })
		local offset2 = (CFrame.new(sunPosition) * ringDef.Tilt * CFrame.Angles(0, planetAngle + PI, 0) * CFrame.new(
			0,
			0,
			ringDef.Radius
		)).Position
		ball(
			b,
			"OrreryPlanet",
			offset2,
			1.6 + index * 0.3,
			ELEMENT_COLORS[index + 2],
			{ Material = Enum.Material.Neon }
		)
	end
	for i = 1, 4 do
		addPart(
			b,
			"OrrerySpoke",
			Vector3.new(9.5, 0.5, 0.5),
			CFrame.new(sunPosition) * CFrame.Angles(0, (i - 1) * PI / 2, 0) * CFrame.new(4.75, 0, 0),
			BRASS,
			METAL
		)
	end

	-- pilares com lanternas quentes
	for i = 1, 12 do
		local angle = (i - 1) / 12 * 2 * PI + PI / 12
		lamp(b, Vector3.new(math.sin(angle) * 54, 0, math.cos(angle) * 54), 9)
	end

	-- muro baixo e paredes invisíveis (ninguém cai)
	local wallLength = 2 * PI * 64.4 / 36 * 1.05
	for i = 1, 36 do
		local angle = (i - 1) / 36 * 2 * PI
		addPart(
			b,
			"Wall",
			Vector3.new(wallLength, 3, 1.4),
			CFrame.Angles(0, angle, 0) * CFrame.new(0, 1.5, 64.4),
			if i % 4 == 0 then BRASS_DARK else STONE_LIGHT,
			solid
		)
	end
	local barrierLength = 2 * PI * 66.5 / 8 * 1.1
	for i = 1, 8 do
		local angle = (i - 1) / 8 * 2 * PI
		addPart(
			b,
			"Barrier",
			Vector3.new(barrierLength, 80, 2),
			CFrame.Angles(0, angle, 0) * CFrame.new(0, 40, 66.5),
			STONE,
			{ Transparency = 1, Collide = true }
		)
	end

	-- estandartes dos 5 elementos: mastro vertical, travessa de latão e pano liso com emblema em partes
	local tier2Top = 1.2
	for i = 1, 8 do
		local angle = (i - 1) / 8 * 2 * PI + PI / 8
		local element = (i - 1) % 5 + 1
		local frame = CFrame.new(math.sin(angle) * 36, tier2Top, math.cos(angle) * 36) * CFrame.Angles(0, angle, 0)
		addPart(b, "BannerPole", Vector3.new(0.4, 11, 0.4), frame * CFrame.new(0, 5.5, 0), BRASS, METAL)
		addPart(b, "BannerBar", Vector3.new(3.6, 0.25, 0.3), frame * CFrame.new(0, 11.2, -0.15), BRASS, METAL)
		-- o pano fica do lado da praça (-z local), colado ao mastro
		addPart(
			b,
			"BannerCloth",
			Vector3.new(2.6, 5, 0.12),
			frame * CFrame.new(0, 8.5, -0.26),
			ELEMENT_COLORS[element],
			{ Material = Enum.Material.SmoothPlastic }
		)
		addPart(
			b,
			"BannerEmblem",
			Vector3.new(1.3, 1.3, 0.1),
			frame * CFrame.new(0, 9.2, -0.36) * CFrame.Angles(0, 0, PI / 4),
			IVORY,
			{ Material = Enum.Material.SmoothPlastic }
		)
		addPart(
			b,
			"BannerEmblemCore",
			Vector3.new(0.6, 0.6, 0.12),
			frame * CFrame.new(0, 9.2, -0.4) * CFrame.Angles(0, 0, PI / 4),
			STONE_DARK,
			{ Material = Enum.Material.SmoothPlastic }
		)
	end

	-- torres-marco fora do muro
	for i = 1, 6 do
		local angle = (i - 1) / 6 * 2 * PI + PI / 6
		local base = Vector3.new(math.sin(angle) * 104, 0, math.cos(angle) * 104)
		box(
			b,
			"SpireBase",
			base + Vector3.new(0, -1, 0),
			Vector3.new(11, 10, 11),
			STONE_LIGHT,
			{ Material = Enum.Material.Slate }
		)
		column(b, "SpireTower", base + Vector3.new(0, 26, 0), 3.2, 44, STONE, { Material = Enum.Material.Marble })
		column(b, "SpireRing", base + Vector3.new(0, 30, 0), 4.6, 1.2, BRASS, METAL)
		box(b, "SpireWindow", base + Vector3.new(0, 20, 0), Vector3.new(1.2, 7, 6.5), WARM, NEON)
		box(b, "SpireWindow", base + Vector3.new(0, 38, 0), Vector3.new(6.5, 5, 1.2), TEAL, NEON)
		ball(b, "SpireOrb", base + Vector3.new(0, 51, 0), 4.2, ELEMENT_COLORS[(i - 1) % 5 + 1], NEON)
		column(b, "SpireCrown", base + Vector3.new(0, 49, 0), 2.6, 1, BRASS, METAL)
	end

	-- ponto de nascimento: placa baixa de pedra escura com friso de latão fino e brilho teal discreto
	local spawnPosition = WorldLayout.Lobby.SpawnPosition
	local plateTop = 1.2 + 0.4
	local spawn = Instance.new("SpawnLocation")
	spawn.Name = WorldLayout.SpawnName
	spawn.Anchored = true
	spawn.Neutral = true
	spawn.Duration = 0
	spawn.CanTouch = false
	spawn.Size = Vector3.new(8, 0.4, 8)
	spawn.Position = Vector3.new(spawnPosition.X, plateTop - 0.2, spawnPosition.Z)
	spawn.Color = STONE_DARK
	spawn.Material = Enum.Material.SmoothPlastic
	spawn.TopSurface = Enum.SurfaceType.Smooth
	spawn.Transparency = 0
	spawn.Parent = b.Model
	b.Count += 1
	local sx, sz = spawnPosition.X, spawnPosition.Z
	addPart(b, "SpawnFrieze", Vector3.new(8.2, 0.1, 0.3), CFrame.new(sx, plateTop + 0.03, sz - 3.9), BRASS, METAL)
	addPart(b, "SpawnFrieze", Vector3.new(8.2, 0.1, 0.3), CFrame.new(sx, plateTop + 0.03, sz + 3.9), BRASS, METAL)
	addPart(b, "SpawnFrieze", Vector3.new(0.3, 0.1, 7.6), CFrame.new(sx - 3.9, plateTop + 0.03, sz), BRASS, METAL)
	addPart(b, "SpawnFrieze", Vector3.new(0.3, 0.1, 7.6), CFrame.new(sx + 3.9, plateTop + 0.03, sz), BRASS, METAL)
	column(b, "SpawnGlow", Vector3.new(sx, plateTop + 0.02, sz), 2.4, 0.04, TEAL, NEON)

	b.Model.Parent = parent
	partCounts[WorldLayout.LobbyName] = b.Count
end

-- =====================================================================
-- Iluminação do lobby
-- =====================================================================

local function clearNamed(parent: Instance, name: string)
	local old = parent:FindFirstChild(name)
	if old ~= nil then
		old:Destroy()
	end
end

local function setupLobbyLighting()
	Lighting.ClockTime = 19.6
	Lighting.Brightness = 2.6
	Lighting.Ambient = Color3.fromHex("#566690")
	Lighting.OutdoorAmbient = Color3.fromHex("#8896BE")
	Lighting.ExposureCompensation = 0.1
	Lighting.EnvironmentDiffuseScale = 0.6
	Lighting.EnvironmentSpecularScale = 0.5
	Lighting.GlobalShadows = true
	Lighting.ColorShift_Top = Color3.fromHex("#FFC98A")

	clearNamed(Lighting, "PSL_Atmosphere")
	local atmosphere = Instance.new("Atmosphere")
	atmosphere.Name = "PSL_Atmosphere"
	atmosphere.Density = 0.34
	atmosphere.Offset = 0.2
	atmosphere.Color = Color3.fromHex("#5C70A8")
	atmosphere.Decay = Color3.fromHex("#8A6A4A")
	atmosphere.Glare = 0.2
	atmosphere.Haze = 1.6
	atmosphere.Parent = Lighting

	clearNamed(Lighting, "PSL_ColorCorrection")
	local correction = Instance.new("ColorCorrectionEffect")
	correction.Name = "PSL_ColorCorrection"
	correction.TintColor = Color3.fromHex("#FFE9CF")
	correction.Saturation = 0.12
	correction.Contrast = 0.1
	correction.Parent = Lighting

	clearNamed(Lighting, "PSL_Bloom")
	local bloom = Instance.new("BloomEffect")
	bloom.Name = "PSL_Bloom"
	bloom.Intensity = 0.3
	bloom.Size = 24
	bloom.Threshold = 1.3
	bloom.Parent = Lighting

	clearNamed(Lighting, "PSL_SunRays")
	local rays = Instance.new("SunRaysEffect")
	rays.Name = "PSL_SunRays"
	rays.Intensity = 0.08
	rays.Spread = 0.6
	rays.Parent = Lighting

	local sky = Lighting:FindFirstChildOfClass("Sky")
	if sky == nil then
		sky = Instance.new("Sky")
		sky.Name = "PSL_Sky"
		sky.Parent = Lighting
	end
	-- Noite celestial sem texturas inventadas: só estrelas e corpos celestes do próprio motor.
	sky.StarCount = 3000
	sky.CelestialBodiesShown = true
end

-- =====================================================================
-- Serviço
-- =====================================================================

local ArenaBuilderService = {}

function ArenaBuilderService.Init()
	clearNamed(Workspace, WorldLayout.RootName)
	local root = Instance.new("Folder")
	root.Name = WorldLayout.RootName
	local arenas = Instance.new("Folder")
	arenas.Name = WorldLayout.ArenasName
	for _, themeId in WorldLayout.ThemeIds do
		buildArena(themeId, arenas)
	end
	arenas.Parent = root
	buildLobbyInto(root)
	root.Parent = Workspace
	setupLobbyLighting()
end

function ArenaBuilderService.Start() end

-- Contagem de peças por Model (Lobby e arenas), útil no teste do Studio.
function ArenaBuilderService.PartCounts(): { [string]: number }
	return table.clone(partCounts)
end

return ArenaBuilderService
