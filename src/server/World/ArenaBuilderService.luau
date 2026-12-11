--!strict
--[[
	ArenaBuilderService.luau — Constrói o mundo 3D por código (Agente 4).

	PIVOT 2D: o jogador vê o palco 2D em tela cheia (PSL_Stage), então o 3D é só um lobby MÍNIMO e NEUTRO:
	chão, plaza, SpawnLocation, o ponto do Training Dummy do VIP Server e 4 paredes invisíveis. As antigas
	arenas 3D temáticas (e o lobby decorado) foram removidas. O nome do serviço foi mantido porque o
	Main.server o carrega por esse caminho.

	- Tudo Anchored, sem MeshId/TextureId inventado, sem scripts de runtime e sem conexões (nada a limpar).
	- Orçamento: Lobby <= 12 peças (ver PartCounts()).
	- O Model é recriado no Init (idempotente: o antigo é destruído antes).
]]

local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

local WorldLayout = require("@game/ReplicatedStorage/Shared/Modules/WorldLayout")

local GROUND_COLOR = Color3.fromHex("#6B7280")
local PLAZA_COLOR = Color3.fromHex("#9CA3AF")
local PAD_COLOR = Color3.fromHex("#4B5563")
local SPAWN_COLOR = Color3.fromHex("#D1D5DB")
local MARKER_COLOR = Color3.fromHex("#F3F4F6")

local WALL_HEIGHT = 60
local WALL_THICKNESS = 4
local GROUND_THICKNESS = 2
local PLAZA_DIAMETER = 48
local PAD_DIAMETER = 8

local partCounts: { [string]: number } = {}

type PartOptions = {
	Material: Enum.Material?,
	Shape: Enum.PartType?,
	Transparency: number?,
	Collide: boolean?,
}

local function addPart(
	model: Model,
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
	part.Material = Enum.Material.SmoothPlastic
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.CastShadow = false
	if options ~= nil then
		part.Material = options.Material or Enum.Material.SmoothPlastic
		if options.Shape ~= nil then
			part.Shape = options.Shape
		end
		part.Transparency = options.Transparency or 0
		part.CanCollide = options.Collide == true
		part.CanQuery = options.Collide == true
	end
	part.Parent = model
	return part
end

local function clearNamed(parent: Instance, name: string)
	local old = parent:FindFirstChild(name)
	if old ~= nil then
		old:Destroy()
	end
end

-- Disco horizontal (Cylinder gira em torno do eixo X; o CFrame o deita para o eixo Y).
local function disc(model: Model, name: string, center: Vector3, diameter: number, thickness: number, color: Color3)
	return addPart(
		model,
		name,
		Vector3.new(thickness, diameter, diameter),
		CFrame.new(center) * CFrame.Angles(0, 0, math.pi / 2),
		color,
		{ Shape = Enum.PartType.Cylinder }
	)
end

local function buildLobby(parent: Instance)
	local lobby = WorldLayout.Lobby
	local model = Instance.new("Model")
	model.Name = WorldLayout.LobbyName
	local half = lobby.HalfExtent
	local solid: PartOptions = { Material = Enum.Material.Slate, Collide = true }

	-- 1 chão (superfície em y = 0)
	addPart(
		model,
		"Ground",
		Vector3.new(half * 2, GROUND_THICKNESS, half * 2),
		CFrame.new(0, -GROUND_THICKNESS / 2, 0),
		GROUND_COLOR,
		solid
	)

	-- 2 plaza central (decorativa, rente ao chão)
	disc(model, "Plaza", Vector3.new(0, 0.05, 0), PLAZA_DIAMETER, 0.1, PLAZA_COLOR)

	-- 3 spawn
	local spawn = Instance.new("SpawnLocation")
	spawn.Name = WorldLayout.SpawnName
	spawn.Anchored = true
	spawn.Size = Vector3.new(lobby.SpawnSize, lobby.SpawnThickness, lobby.SpawnSize)
	spawn.CFrame = CFrame.new(lobby.SpawnPosition.X, lobby.SpawnPosition.Y, lobby.SpawnPosition.Z)
	spawn.Color = SPAWN_COLOR
	spawn.Material = Enum.Material.SmoothPlastic
	spawn.TopSurface = Enum.SurfaceType.Smooth
	spawn.BottomSurface = Enum.SurfaceType.Smooth
	spawn.CanCollide = true
	spawn.CanTouch = false
	spawn.CastShadow = false
	spawn.Neutral = true
	spawn.Duration = 0
	spawn.AllowTeamChangeOnTouch = false
	spawn.Parent = model

	-- 4 base do boneco de treino + 5 marcador do ponto (invisível; o servidor/cliente leem a posição por ele)
	local dummy = lobby.TrainingDummyPosition
	disc(model, "TrainingDummyPad", Vector3.new(dummy.X, dummy.Y + 0.05, dummy.Z), PAD_DIAMETER, 0.1, PAD_COLOR)
	local marker = addPart(
		model,
		WorldLayout.TrainingDummyPointName,
		Vector3.new(1, 1, 1),
		CFrame.new(dummy.X, dummy.Y + 0.5, dummy.Z),
		MARKER_COLOR,
		{ Transparency = 1 }
	)
	marker:SetAttribute("TrainingDummy", true)

	-- 6..9 paredes invisíveis nas bordas do chão (ninguém cai do mundo)
	local wallY = WALL_HEIGHT / 2
	local wallSpan = half * 2 + WALL_THICKNESS * 2
	local wallOffset = half + WALL_THICKNESS / 2
	local invisibleWall: PartOptions = { Transparency = 1, Collide = true }
	addPart(
		model,
		"WallNorth",
		Vector3.new(wallSpan, WALL_HEIGHT, WALL_THICKNESS),
		CFrame.new(0, wallY, -wallOffset),
		GROUND_COLOR,
		invisibleWall
	)
	addPart(
		model,
		"WallSouth",
		Vector3.new(wallSpan, WALL_HEIGHT, WALL_THICKNESS),
		CFrame.new(0, wallY, wallOffset),
		GROUND_COLOR,
		invisibleWall
	)
	addPart(
		model,
		"WallEast",
		Vector3.new(WALL_THICKNESS, WALL_HEIGHT, wallSpan),
		CFrame.new(wallOffset, wallY, 0),
		GROUND_COLOR,
		invisibleWall
	)
	addPart(
		model,
		"WallWest",
		Vector3.new(WALL_THICKNESS, WALL_HEIGHT, wallSpan),
		CFrame.new(-wallOffset, wallY, 0),
		GROUND_COLOR,
		invisibleWall
	)

	local count = 0
	for _, descendant in model:GetDescendants() do
		if descendant:IsA("BasePart") then
			count += 1
		end
	end
	partCounts[WorldLayout.LobbyName] = count
	model.Parent = parent
end

-- Iluminação neutra e leve: sem pós-processamento (Bloom/SunRays/ColorCorrection), só uma Atmosphere suave.
local function setupLighting()
	Lighting.ClockTime = 14
	Lighting.Brightness = 2
	Lighting.Ambient = Color3.fromHex("#8B93A1")
	Lighting.OutdoorAmbient = Color3.fromHex("#A3AAB8")
	Lighting.ExposureCompensation = 0
	Lighting.EnvironmentDiffuseScale = 0.5
	Lighting.EnvironmentSpecularScale = 0.3
	Lighting.GlobalShadows = false
	Lighting.ColorShift_Top = Color3.fromHex("#000000")

	clearNamed(Lighting, "PSL_Atmosphere")
	local atmosphere = Instance.new("Atmosphere")
	atmosphere.Name = "PSL_Atmosphere"
	atmosphere.Density = 0.2
	atmosphere.Offset = 0.1
	atmosphere.Color = Color3.fromHex("#B8C2D0")
	atmosphere.Decay = Color3.fromHex("#8A94A6")
	atmosphere.Glare = 0
	atmosphere.Haze = 0.6
	atmosphere.Parent = Lighting

	-- Restos de efeitos de versões anteriores (caso o lugar salvo ainda os tenha).
	clearNamed(Lighting, "PSL_ColorCorrection")
	clearNamed(Lighting, "PSL_Bloom")
	clearNamed(Lighting, "PSL_SunRays")

	local sky = Lighting:FindFirstChildOfClass("Sky")
	if sky == nil then
		sky = Instance.new("Sky")
		sky.Name = "PSL_Sky"
		sky.Parent = Lighting
	end
	sky.StarCount = 0
	sky.CelestialBodiesShown = false
end

-- =====================================================================
-- Serviço
-- =====================================================================

local ArenaBuilderService = {}

function ArenaBuilderService.Init()
	clearNamed(Workspace, WorldLayout.RootName)
	table.clear(partCounts)
	local root = Instance.new("Folder")
	root.Name = WorldLayout.RootName
	buildLobby(root)
	root.Parent = Workspace
	setupLighting()
end

function ArenaBuilderService.Start() end

-- Contagem de peças por Model (hoje só "Lobby"), útil no teste do Studio.
function ArenaBuilderService.PartCounts(): { [string]: number }
	return table.clone(partCounts)
end

return ArenaBuilderService
