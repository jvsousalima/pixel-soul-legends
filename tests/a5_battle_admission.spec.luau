--!strict
--[[
	Testes da decisão de admissão de BattleStart (Agente 5).
	Rodar com: lune run tests/a5_battle_admission.spec.luau
]]

local BattleAdmission = require("../src/client/Controllers/BattleAdmission")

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

check(
	"auto-continue normal",
	BattleAdmission.Accept({ StayInLobby = false, InRaidRoom = false, ExpectingModeBattle = false }),
	true
)
check(
	"auto-continue recusado no lobby",
	BattleAdmission.Accept({ StayInLobby = true, InRaidRoom = false, ExpectingModeBattle = false }),
	false
)
check(
	"membro de raid aceita",
	BattleAdmission.Accept({ StayInLobby = true, InRaidRoom = true, ExpectingModeBattle = false }),
	true
)
check(
	"modo pedido aceita",
	BattleAdmission.Accept({ StayInLobby = true, InRaidRoom = false, ExpectingModeBattle = true }),
	true
)
check("fresco", BattleAdmission.IsFresh(100, 105, 15), true)
check("velho", BattleAdmission.IsFresh(100, 120, 15), false)
check("relogio voltou", BattleAdmission.IsFresh(100, 90, 15), false)

print(`a5_battle_admission: {passed} ok, {failed} falhas`)
if failed > 0 then
	error(`{failed} falhas`)
end
