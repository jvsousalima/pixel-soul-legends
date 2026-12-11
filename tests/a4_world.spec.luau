--!strict
-- Testes do WorldLayout e do lobby mínimo (Agente 4). Rodar: lune run tests/a4_world.spec.luau
local fs = require("@lune/fs")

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

-- ---------------------------------------------------------------------
-- Lobby 3D mínimo e neutro (ArenaBuilderService): dados puros + inspeção estática do fonte
-- ---------------------------------------------------------------------

local lobby = WorldLayout.Lobby
check("spawn sobre o chao", lobby.SpawnPosition.Y >= lobby.SpawnThickness / 2 and lobby.SpawnPosition.Y < 3)
check(
	"spawn dentro do chao",
	math.abs(lobby.SpawnPosition.X) + lobby.SpawnSize / 2 < lobby.HalfExtent
		and math.abs(lobby.SpawnPosition.Z) + lobby.SpawnSize / 2 < lobby.HalfExtent
)
check(
	"ponto do dummy dentro do chao",
	math.abs(lobby.TrainingDummyPosition.X) < lobby.HalfExtent
		and math.abs(lobby.TrainingDummyPosition.Z) < lobby.HalfExtent
)
check("dummy longe do spawn", math.abs(lobby.TrainingDummyPosition.X - lobby.SpawnPosition.X) > lobby.SpawnSize)
check("nomes do lobby", WorldLayout.LobbyName == "Lobby" and WorldLayout.SpawnName == "PSLSpawn")
check("nome do ponto do dummy", WorldLayout.TrainingDummyPointName == "TrainingDummyPoint")
check("sem arenas 3D no layout", (WorldLayout :: any).Themes == nil and (WorldLayout :: any).ArenaOrigin == nil)

local source = fs.readFile("src/server/World/ArenaBuilderService.luau")
local function countMatches(text: string, pattern: string): number
	local count = 0
	for _ in string.gmatch(text, pattern) do
		count += 1
	end
	return count
end

-- Peças: Ground, Plaza, SpawnLocation, TrainingDummyPad, TrainingDummyPoint e 4 paredes = 9 (orçamento <= 12).
local addPartCalls = countMatches(source, "addPart%(") - 2 -- definição + chamada interna de disc()
local discCalls = countMatches(source, "disc%(model,") -- 2 chamadas (Plaza e TrainingDummyPad)
local spawnCalls = countMatches(source, 'Instance%.new%("SpawnLocation"%)')
local expectedParts = addPartCalls + discCalls + spawnCalls
check("lobby com 9 pecas", expectedParts == 9)
check("lobby dentro do orcamento (<= 12)", expectedParts <= 12)
check("um unico SpawnLocation", spawnCalls == 1)
check("ponto do dummy no fonte", string.find(source, "TrainingDummyPointName", 1, true) ~= nil)
check("PartCounts exposto", string.find(source, "function ArenaBuilderService.PartCounts", 1, true) ~= nil)
check(
	"Init e Start expostos",
	string.find(source, "function ArenaBuilderService.Init", 1, true) ~= nil
		and string.find(source, "function ArenaBuilderService.Start", 1, true) ~= nil
)

local lowered = string.lower(source)
for _, word in { "gear", "orrery", "clockwork", "steam", "brass", "cog", "arcane", "forge", "observatory" } do
	check("sem tema steampunk: " .. word, string.find(lowered, word, 1, true) == nil)
end
for _, word in { "buildarena", "buildsolarforge", "buildlobbyinto", "bloomeffect", "sunrayseffect", "while true" } do
	check("sem codigo morto/pesado: " .. word, string.find(lowered, word, 1, true) == nil)
end

-- ---------------------------------------------------------------------
-- Palco 2D: zonas de HUD em 1544x772 e 667x375 (docs/PIVOT_SHONEN.md seção 3)
-- ---------------------------------------------------------------------

local stage = WorldLayout.Stage
local resolutions = { { 1544, 772 }, { 667, 375 }, { 1920, 800 }, { 1024, 768 }, { 2560, 1080 } }

local function checkPose(label: string, pose: WorldLayout.StagePose, ally: boolean, width: number, height: number)
	check(label .. " pes entre 58% e 72%", pose.Foot >= stage.FootMin and pose.Foot <= stage.FootMax)
	if ally then
		check(label .. " x em 8%-40%", pose.X >= stage.AllyXMin and pose.X <= stage.AllyXMax)
	else
		check(label .. " x em 60%-92%", pose.X >= stage.EnemyXMin and pose.X <= stage.EnemyXMax)
	end
	local scale = WorldLayout.StageAspectScale(width / height)
	local size = pose.Size * height * scale
	local top = (pose.Foot + stage.FootMargin * pose.Size * scale - pose.Size * scale) * height
	check(label .. " nada sob o HUD do topo", top >= stage.TopHud * height)
	-- Barras acima da cabeca (HP + energia + icones + nome ~ 13% da altura) ainda fora do HUD do topo.
	check(label .. " barras fora do HUD", top + 0.10 * size - 0.13 * height >= stage.TopHud * height - 1)
	check(
		label .. " sprite dentro da tela",
		pose.X * width - size * 0.5 >= -1 and pose.X * width + size * 0.5 <= width + 1
	)
	check(label .. " tamanho proporcional a altura", pose.Size > 0.1 and pose.Size < 0.6)
end

for _, resolution in resolutions do
	local width, height = resolution[1], resolution[2]
	local tag = `{width}x{height}`
	for slot = 1, 5 do
		checkPose(`{tag} aliado {slot}`, WorldLayout.StageAllyPose(slot), true, width, height)
	end
	for count = 1, stage.MaxEnemies do
		local flags: { boolean } = {}
		for index = 1, count do
			flags[index] = false
		end
		local poses = WorldLayout.StageEnemyPoses(flags)
		check(`{tag} {count} inimigos`, #poses == count)
		for index, pose in poses do
			checkPose(`{tag} inimigo {index}/{count}`, pose, false, width, height)
		end
	end
	checkPose(`{tag} chefe`, WorldLayout.StageEnemyPoses({ true })[1], false, width, height)
	local boss = WorldLayout.StageEnemyPoses({ false, false, true })
	for index, pose in boss do
		checkPose(`{tag} chefe+escoltas {index}`, pose, false, width, height)
	end
	checkPose(`{tag} boneco`, WorldLayout.StageDummyPose(), false, width, height)
end

-- Aliados nao se sobrepoem demais: centros separados por pelo menos 5% da largura.
local allyX: { number } = {}
for slot = 1, 4 do
	table.insert(allyX, WorldLayout.StageAllyPose(slot).X)
end
table.sort(allyX)
for index = 2, #allyX do
	check("aliados espacados " .. index, allyX[index] - allyX[index - 1] >= 0.05)
end
check("aliados a esquerda dos inimigos", allyX[#allyX] < stage.EnemyXMin)
check("fundo ampliado (piso perto de 65%)", stage.BackdropHeight > 1.3)

-- Sobreposição entre unidades: quem está atrás nunca fica coberto por mais de MaxOverlap do corpo visível.
local function maxCovered(poses: { WorldLayout.StagePose }, width: number, height: number): number
	local scale = WorldLayout.StageAspectScale(width / height)
	local worst = 0
	for first = 1, #poses do
		for second = first + 1, #poses do
			local a, b = poses[first], poses[second]
			local visA = stage.VisibleFraction * a.Size * height * scale
			local visB = stage.VisibleFraction * b.Size * height * scale
			local overlap = math.min(a.X * width + visA * 0.5, b.X * width + visB * 0.5)
				- math.max(a.X * width - visA * 0.5, b.X * width - visB * 0.5)
			if overlap > 0 then
				local backVis = if a.Foot <= b.Foot then visA else visB
				worst = math.max(worst, overlap / backVis)
			end
		end
	end
	return worst
end

for _, resolution in resolutions do
	local width, height = resolution[1], resolution[2]
	local tag = `{width}x{height}`
	local allies: { WorldLayout.StagePose } = {}
	for slot = 1, 5 do
		table.insert(allies, WorldLayout.StageAllyPose(slot))
	end
	local covered = maxCovered(allies, width, height)
	print(`  sobreposicao aliados {tag}: {string.format("%.0f", covered * 100)}%`)
	check(`{tag} aliados sem cobrir mais de 35% (heroi+pet)`, covered <= stage.MaxOverlap + 0.005)
	for count = 2, stage.MaxEnemies do
		local flags: { boolean } = {}
		for index = 1, count do
			flags[index] = false
		end
		local worst = maxCovered(WorldLayout.StageEnemyPoses(flags), width, height)
		check(`{tag} {count} inimigos sem cobrir mais de 35%`, worst <= stage.MaxOverlap + 0.005)
	end
	check(
		`{tag} chefe + 2 escoltas`,
		maxCovered(WorldLayout.StageEnemyPoses({ false, false, true }), width, height) <= stage.MaxOverlap + 0.005
	)
end

-- Zig-zag: aliados vizinhos alternam a linha dos pés (quem esta mais baixo desenha na frente).
for slot = 1, 3 do
	local a, b = WorldLayout.StageAllyPose(slot), WorldLayout.StageAllyPose(slot + 1)
	check("zig-zag de pes " .. slot, math.abs(a.Foot - b.Foot) >= 0.04)
end
check("pet na frente dos herois", WorldLayout.StageAllyPose(5).Foot >= WorldLayout.StageAllyPose(4).Foot)

print(`a4_world: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes falharam")
end
