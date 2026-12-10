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

print(`a4_world: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes falharam")
end
