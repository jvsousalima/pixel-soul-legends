--!strict
-- Testes do WorldLayout (Agente 4). Rodar: lune run tests/a4_world.spec.luau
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

check("5 temas", #WorldLayout.ThemeIds == 5)
local origins: { [string]: boolean } = {}
for _, id in WorldLayout.ThemeIds do
	local origin = WorldLayout.ArenaOrigin(id)
	local key = `{origin.X},{origin.Y},{origin.Z}`
	check("origem unica " .. id, not origins[key])
	origins[key] = true
	check("tema existe " .. id, WorldLayout.GetTheme(id) ~= nil)
end

for slot = 1, 5 do
	local p = WorldLayout.AllyPosition(slot)
	check("aliado a esquerda " .. slot, p.X < 0 and math.abs(p.X) < WorldLayout.ArenaFloor.HalfWidth)
end

local function overlaps(widths: { number })
	local positions = WorldLayout.EnemyPositions(widths)
	check("posicoes por inimigo", #positions == #widths)
	for i = 1, #positions do
		check("inimigo a direita " .. i, positions[i].X > 0)
		if i > 1 then
			local gap = positions[i].X - positions[i - 1].X - (widths[i] + widths[i - 1]) / 2
			check("sem sobreposicao " .. i, gap >= 0.3)
		end
	end
	local last = positions[#positions]
	check("dentro do piso", last.X + widths[#widths] / 2 <= WorldLayout.ArenaFloor.HalfWidth)
	local minX, maxX = WorldLayout.StageBounds(widths)
	check("StageBounds ordenado", minX < maxX)
end
overlaps({ 3.0, 3.0, 3.0 })
overlaps({ 3.8, 3.0, 3.8, 3.0, 3.0 })
overlaps({ 7.6 })
overlaps({ 7.6, 3.0, 3.0 })
check("largura chefe", WorldLayout.EnemyWidth(true, "DPS") == WorldLayout.BossWidth)
check("largura bruto", WorldLayout.EnemyWidth(false, "Tank") >= WorldLayout.MinionWidth)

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
