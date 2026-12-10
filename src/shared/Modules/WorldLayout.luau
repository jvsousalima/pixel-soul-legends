--!strict
--[[
	WorldLayout.luau — Nomes, posições e geometria do mundo, compartilhados entre servidor e cliente (Agente 4).

	Puro: só números e strings (sem Vector3/CFrame/Instances). Quem usa converte.

	Eixos de uma arena (espaço LOCAL, origem = centro do chão, y = 0 é a superfície):
	  +x = direita da tela (inimigos), -x = esquerda (heróis e pet), +z = para a câmera, y = para cima.
	A câmera fica em +z olhando para -z, levemente inclinada para baixo (diorama).
]]

export type Vec3 = { X: number, Y: number, Z: number }

export type Theme = {
	Id: string,
	Name: string,
	Element: string,
	OriginIndex: number,
	-- paleta do diorama
	FloorHex: string,
	FloorAltHex: string,
	DarkHex: string,
	MidHex: string,
	LightHex: string,
	AccentHex: string,
	GlowHex: string,
	-- iluminação aplicada LOCALMENTE pelo cliente durante a batalha
	SkyTopHex: string,
	SkyBottomHex: string,
	AmbientHex: string,
	OutdoorAmbientHex: string,
	ClockTime: number,
	Brightness: number,
	ExposureCompensation: number,
	AtmosphereColorHex: string,
	AtmosphereDecayHex: string,
	AtmosphereDensity: number,
	AtmosphereHaze: number,
	TintHex: string,
	Saturation: number,
	Contrast: number,
}

local WorldLayout = {}

WorldLayout.RootName = "PSLWorld"
WorldLayout.LobbyName = "Lobby"
WorldLayout.ArenasName = "Arenas"
WorldLayout.SpawnName = "PSLSpawn"
WorldLayout.LocalFolderName = "PSLLocalBattle" -- criado só no cliente

-- ---------------------------------------------------------------------
-- Lobby (praça celestial, origem do mundo)
-- ---------------------------------------------------------------------

WorldLayout.Lobby = {
	Radius = 64,
	-- Centro da peça de spawn (cima do 2º degrau da praça, y = 1.2).
	SpawnPosition = { X = 0, Y = 1.7, Z = 40 } :: Vec3,
	-- Boneco de treino do VIP Server (só visível no cliente quando habilitado).
	TrainingDummyPosition = { X = 26, Y = 1.2, Z = 30 } :: Vec3, -- pés do boneco
	OrreryCenter = { X = 0, Y = 2.4, Z = 0 } :: Vec3, -- topo do 3º degrau
}

-- ---------------------------------------------------------------------
-- Arenas (uma instância de cada, longe do lobby)
-- ---------------------------------------------------------------------

local ARENA_FIRST_X = 700
local ARENA_SPACING = 260

WorldLayout.ArenaFloor = {
	HalfWidth = 32,
	HalfDepth = 12,
	Thickness = 1.5,
}

local themes: { Theme } = {
	{
		Id = "arena_solar_forge",
		Name = "Forja Solar",
		Element = "Fire",
		OriginIndex = 0,
		FloorHex = "#6A3F32",
		FloorAltHex = "#7E4B38",
		DarkHex = "#2A1015",
		MidHex = "#8A4A36",
		LightHex = "#C8805A",
		AccentHex = "#F2643A",
		GlowHex = "#FFB347",
		SkyTopHex = "#3A0D1E",
		SkyBottomHex = "#E8702C",
		AmbientHex = "#6E4A3C",
		OutdoorAmbientHex = "#8A5A44",
		ClockTime = 17.2,
		Brightness = 2.4,
		ExposureCompensation = 0.1,
		AtmosphereColorHex = "#D9824E",
		AtmosphereDecayHex = "#5A2A18",
		AtmosphereDensity = 0.32,
		AtmosphereHaze = 1.6,
		TintHex = "#FFE2C8",
		Saturation = 0.12,
		Contrast = 0.1,
	},
	{
		Id = "arena_alchemic_tide",
		Name = "Maré Alquímica",
		Element = "Water",
		OriginIndex = 1,
		FloorHex = "#1F5E70",
		FloorAltHex = "#2A7487",
		DarkHex = "#0E2F3B",
		MidHex = "#2C8499",
		LightHex = "#8FD6E6",
		AccentHex = "#3AA0F2",
		GlowHex = "#7DF0E6",
		SkyTopHex = "#0B2A3A",
		SkyBottomHex = "#3E9DB8",
		AmbientHex = "#4A7A8A",
		OutdoorAmbientHex = "#5C95A6",
		ClockTime = 14.5,
		Brightness = 2.2,
		ExposureCompensation = 0,
		AtmosphereColorHex = "#8FD0DC",
		AtmosphereDecayHex = "#2D6678",
		AtmosphereDensity = 0.34,
		AtmosphereHaze = 1.4,
		TintHex = "#E2F8FF",
		Saturation = 0.1,
		Contrast = 0.08,
	},
	{
		Id = "arena_gear_garden",
		Name = "Jardim de Engrenagens",
		Element = "Nature",
		OriginIndex = 2,
		FloorHex = "#3E6B3A",
		FloorAltHex = "#4C7E44",
		DarkHex = "#1E3A22",
		MidHex = "#5E8F4C",
		LightHex = "#A8D77E",
		AccentHex = "#5BBF4A",
		GlowHex = "#E8F59A",
		SkyTopHex = "#1E4A44",
		SkyBottomHex = "#9AD28A",
		AmbientHex = "#5C8A56",
		OutdoorAmbientHex = "#74A267",
		ClockTime = 11.5,
		Brightness = 2.6,
		ExposureCompensation = 0.1,
		AtmosphereColorHex = "#BEE0A4",
		AtmosphereDecayHex = "#4A7A44",
		AtmosphereDensity = 0.28,
		AtmosphereHaze = 1.2,
		TintHex = "#F2FFE4",
		Saturation = 0.14,
		Contrast = 0.06,
	},
	{
		Id = "arena_golden_observatory",
		Name = "Observatório Áureo",
		Element = "Light",
		OriginIndex = 3,
		FloorHex = "#D9CDB0",
		FloorAltHex = "#C6B88F",
		DarkHex = "#6E5C34",
		MidHex = "#B89A52",
		LightHex = "#F4EBD0",
		AccentHex = "#F2A51A",
		GlowHex = "#FFF1B8",
		SkyTopHex = "#27385E",
		SkyBottomHex = "#F0C77A",
		AmbientHex = "#9A8E70",
		OutdoorAmbientHex = "#B8A982",
		ClockTime = 16.3,
		Brightness = 2.8,
		ExposureCompensation = 0.15,
		AtmosphereColorHex = "#F5D79B",
		AtmosphereDecayHex = "#8A6A38",
		AtmosphereDensity = 0.3,
		AtmosphereHaze = 1.3,
		TintHex = "#FFF3D6",
		Saturation = 0.1,
		Contrast = 0.06,
	},
	{
		Id = "arena_eclipse_clockwork",
		Name = "Relojoaria do Eclipse",
		Element = "Dark",
		OriginIndex = 4,
		FloorHex = "#3B4156",
		FloorAltHex = "#4A5270",
		DarkHex = "#10162E",
		MidHex = "#5A6485",
		LightHex = "#A8B4D8",
		AccentHex = "#7DE8DC",
		GlowHex = "#8CF6FF",
		SkyTopHex = "#050818",
		SkyBottomHex = "#25488A",
		AmbientHex = "#5A6485",
		OutdoorAmbientHex = "#6E7AA3",
		ClockTime = 23,
		Brightness = 1.8,
		ExposureCompensation = 0.25,
		AtmosphereColorHex = "#7E8DBA",
		AtmosphereDecayHex = "#262E4E",
		AtmosphereDensity = 0.3,
		AtmosphereHaze = 1.0,
		TintHex = "#E6EEFF",
		Saturation = 0.06,
		Contrast = 0.1,
	},
}

local themeById: { [string]: Theme } = {}
local themeIds: { string } = {}
for _, theme in themes do
	themeById[theme.Id] = theme
	table.insert(themeIds, theme.Id)
end

WorldLayout.Themes = themeById
WorldLayout.ThemeIds = themeIds
WorldLayout.DefaultThemeId = "arena_solar_forge"

function WorldLayout.GetTheme(themeId: string): Theme
	return themeById[themeId] or themeById[WorldLayout.DefaultThemeId]
end

function WorldLayout.ArenaOrigin(themeId: string): Vec3
	local theme = WorldLayout.GetTheme(themeId)
	return { X = ARENA_FIRST_X + theme.OriginIndex * ARENA_SPACING, Y = 0, Z = 0 }
end

-- ---------------------------------------------------------------------
-- Posições dos slots (espaço local da arena)
-- ---------------------------------------------------------------------

local ALLY_FIRST_X = -3.6
local ALLY_SPACING = 3.5
local ENEMY_FIRST_EDGE = 3.4 -- borda esquerda do 1º inimigo (deixa espaço para o avanço do ataque)
local ENEMY_GAP = 0.35
local Z_NEAR = 0.9
local Z_FAR = -0.5

WorldLayout.HeroWidth = 3.4
WorldLayout.PetWidth = 2.0
WorldLayout.MinionWidth = 3.0
WorldLayout.BruteWidth = 3.8
WorldLayout.BossWidth = 7.6
WorldLayout.MaxEnemies = 5
WorldLayout.PetPosition = { X = -17.6, Y = 0.9, Z = 0.7 } :: Vec3
-- Ponto que a câmera enquadra (centro vertical dos sprites).
WorldLayout.FocusHeight = 3.0

function WorldLayout.AllyPosition(slot: number): Vec3
	if slot == 5 then
		return WorldLayout.PetPosition
	end
	local index = math.clamp(slot, 1, 4)
	return { X = ALLY_FIRST_X - (index - 1) * ALLY_SPACING, Y = 0, Z = if index % 2 == 1 then Z_NEAR else Z_FAR }
end

function WorldLayout.EnemyWidth(isBoss: boolean, role: string): number
	if isBoss then
		return WorldLayout.BossWidth
	elseif role == "Tank" then
		return WorldLayout.BruteWidth
	end
	return WorldLayout.MinionWidth
end

-- widths: largura de cada inimigo na ordem dos slots 6..10 (nil = vazio, pula).
-- Devolve a posição de cada um (mesmo índice de widths). Inimigos grandes empurram os seguintes.
function WorldLayout.EnemyPositions(widths: { number }): { Vec3 }
	local positions: { Vec3 } = {}
	local edge = ENEMY_FIRST_EDGE
	for index, width in widths do
		positions[index] = {
			X = edge + width * 0.5,
			Y = 0,
			Z = if index % 2 == 1 then Z_NEAR else Z_FAR,
		}
		edge += width + ENEMY_GAP
	end
	return positions
end

-- Extensão horizontal (x mínimo/máximo, incluindo largura dos sprites) para o enquadramento.
function WorldLayout.StageBounds(enemyWidths: { number }): (number, number)
	local minX = WorldLayout.PetPosition.X - WorldLayout.PetWidth * 0.5
	local positions = WorldLayout.EnemyPositions(enemyWidths)
	local maxX = ENEMY_FIRST_EDGE + 3 * WorldLayout.MinionWidth
	for index, position in positions do
		maxX = math.max(maxX, position.X + enemyWidths[index] * 0.5)
	end
	return minX - 0.8, maxX + 0.8
end

return WorldLayout
