--!strict
--[[
	WorldLayout.luau — Nomes e geometria do mundo, compartilhados entre servidor e cliente (Agente 4).

	Puro: só números e strings (sem Vector3/CFrame/Instances). Quem usa converte.

	PIVOT 2D: o jogador não vê mais a arena 3D. O mundo 3D é só um lobby mínimo e neutro (chão, spawn e o ponto do
	Training Dummy do VIP Server) construído por ArenaBuilderService. A seção "Palco 2D" (WorldLayout.Stage*)
	descreve o palco em tela cheia (frações da largura/altura da tela) usado pelo BattleStageController.
]]

export type Vec3 = { X: number, Y: number, Z: number }

local WorldLayout = {}

WorldLayout.RootName = "PSLWorld"
WorldLayout.LobbyName = "Lobby"
WorldLayout.SpawnName = "PSLSpawn"
WorldLayout.TrainingDummyPointName = "TrainingDummyPoint"

-- ---------------------------------------------------------------------
-- Lobby mínimo (origem do mundo; a superfície do chão fica em y = 0)
-- ---------------------------------------------------------------------

WorldLayout.Lobby = {
	-- Metade do lado do chão quadrado (o jogador nunca precisa sair daqui).
	HalfExtent = 80,
	-- Lado da peça de spawn (centro em y = SpawnThickness / 2).
	SpawnSize = 8,
	SpawnThickness = 1,
	SpawnPosition = { X = 0, Y = 0.5, Z = 0 } :: Vec3,
	-- Ponto do boneco de treino do VIP Server (pés do boneco, sobre o chão).
	TrainingDummyPosition = { X = 18, Y = 0, Z = 0 } :: Vec3,
}

-- =====================================================================
-- Palco 2D (frações da tela; docs/PIVOT_SHONEN.md seção 3)
-- =====================================================================

-- X = centro horizontal (fração da LARGURA), Foot = linha dos pés (fração da ALTURA), Size = lado do quadrado do
-- sprite (fração da ALTURA; unidades proporcionais à altura em qualquer proporção de tela).
export type StagePose = { X: number, Foot: number, Size: number }

WorldLayout.Stage = {
	TopHud = 0.15, -- HUD do topo ocupa até 15% da altura
	BottomHud = 0.28, -- HUD do rodapé ocupa os 28% finais
	LeftBar = 0.12, -- barra de botões à esquerda (fração da largura)
	FootMin = 0.58,
	FootMax = 0.72,
	AllyXMin = 0.08,
	AllyXMax = 0.40,
	EnemyXMin = 0.60,
	EnemyXMax = 0.92,
	HeroSize = 0.32,
	PetSize = 0.16,
	EnemySize = 0.30,
	BossSize = 0.50,
	DummySize = 0.28,
	-- Os sprites têm ~6% de margem transparente abaixo dos pés.
	FootMargin = 0.06,
	-- Largura visível do corpo dentro do quadrado do sprite (usada para medir sobreposição).
	VisibleFraction = 0.66,
	-- Sobreposição máxima aceita: fração do corpo de quem está ATRÁS coberta por quem está na frente.
	MaxOverlap = 0.35,
	-- O fundo (16:9) é ampliado: altura = 1.5x a da tela, colado no rodapé, para que o piso comece perto de 65%.
	BackdropHeight = 1.6,
	MaxEnemies = 5,
}

-- Perspectiva: quanto mais baixo (perto da câmera), um pouco maior.
local function perspective(foot: number): number
	return 1 + (foot - 0.69) * 1.2
end

-- slot 1..4 = heróis, 5 = pet.
-- Zig-zag: linhas de trás (0,66) e da frente (0,715) alternadas; o pet fica na frente de todos.
local ALLY_X = { 0.155, 0.237, 0.318, 0.40, 0.09 }
local ALLY_FOOT = { 0.66, 0.715, 0.66, 0.715, 0.72 }

function WorldLayout.StageAllyPose(slot: number): StagePose
	local index = math.clamp(math.floor(slot), 1, 5)
	local foot = ALLY_FOOT[index]
	local base = if index == 5 then WorldLayout.Stage.PetSize else WorldLayout.Stage.HeroSize
	return { X = ALLY_X[index], Foot = foot, Size = base * perspective(foot) }
end

local ENEMY_FOOT = { 0.665, 0.715, 0.665, 0.715, 0.665 }

-- isBoss: um booleano por inimigo, na ordem dos slots 6..10. Chefe encostado à direita; os demais à esquerda dele
-- (sem chefe, distribuídos de 64% a 87%, para caber em 4:3).
function WorldLayout.StageEnemyPoses(isBoss: { boolean }): { StagePose }
	local stage = WorldLayout.Stage
	local poses: { StagePose } = {}
	local count = #isBoss
	local hasBoss = false
	for _, flag in isBoss do
		if flag then
			hasBoss = true
		end
	end
	local others = 0
	for _, flag in isBoss do
		if not flag then
			others += 1
		end
	end
	local order = 0
	for index, flag in isBoss do
		local foot = ENEMY_FOOT[(index - 1) % #ENEMY_FOOT + 1]
		if flag then
			poses[index] = { X = 0.78, Foot = 0.70, Size = stage.BossSize }
		else
			order += 1
			local x: number
			if hasBoss then
				x = 0.61 + (order - 1) * 0.075
			elseif count == 1 then
				x = 0.78
			else
				x = 0.64 + (order - 1) * (0.23 / math.max(1, others - 1))
			end
			local factor = if hasBoss then 0.9 elseif count >= 5 then 0.78 else 1
			poses[index] = { X = x, Foot = foot, Size = stage.EnemySize * factor * perspective(foot) }
		end
	end
	return poses
end

-- Em telas mais quadradas que 16:9 as unidades encolhem (o espaço horizontal por unidade cai com a proporção).
function WorldLayout.StageAspectScale(aspect: number): number
	return math.clamp(aspect / (16 / 9), 0.5, 1)
end

function WorldLayout.StageDummyPose(): StagePose
	return { X = 0.78, Foot = 0.70, Size = WorldLayout.Stage.DummySize }
end

-- Topo do quadrado do sprite (fração da altura), usado para posicionar barras.
function WorldLayout.StageSquareTop(pose: StagePose): number
	return pose.Foot + WorldLayout.Stage.FootMargin * pose.Size - pose.Size
end

return WorldLayout
