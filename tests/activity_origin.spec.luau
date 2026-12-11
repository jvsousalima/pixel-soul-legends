--!strict
--[[
	Testes da origem (manual x Auto) reportada ao AntiAbuseService pelo ModeManager (Agente 3, Fase 4).
	Rodar com: lune run tests/activity_origin.spec.luau

	Prova (1) a lógica do ActivityOrigin com um recorder stub e relógio falso e (2) que o ModeManagerService
	encaminha as ações por ele (varredura do código-fonte), sem flag enviada pelo cliente.
]]

local fs = require("@lune/fs")
local ActivityOrigin = require("../src/server/Systems/ActivityOrigin")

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

type Call = { Player: any, Action: string, Auto: boolean?, HadOptions: boolean }

local calls: { Call } = {}

local function recorder(player: any, action: string, options: ActivityOrigin.Options?)
	table.insert(calls, {
		Player = player,
		Action = action,
		Auto = if options ~= nil then options.Auto else nil,
		HadOptions = options ~= nil,
	})
end

local tracker = ActivityOrigin.new(recorder)

local function last(): Call
	return calls[#calls]
end

local alice: any = { Name = "alice" }

-- Auto-Continue sempre é origem Auto
tracker.ReportAutoContinue(alice)
check("auto-continue: ação StartBattle", last().Action == "StartBattle")
check("auto-continue: Auto = true", last().Auto == true and last().HadOptions)

-- StartBattle do cliente (inclusive o auto-start do login) é sempre Auto, antes e depois de qualquer ultimate
tracker.ReportStartBattle(alice)
check("StartBattle: Auto = true", last().Action == "StartBattle" and last().Auto == true)
tracker.ReportUltimate(alice)
check("ultimate: ação UseUltimate manual (sem opções)", last().Action == "UseUltimate" and not last().HadOptions)
tracker.ReportStartBattle(alice)
check("StartBattle após ultimate continua Auto (nunca abre a janela)", last().Auto == true)

-- Nenhuma chamada carrega campo vindo do cliente: o recorder só recebe (player, action, {Auto}?)
local onlyKnownShape = true
for _, call in calls do
	if call.Action ~= "StartBattle" and call.Action ~= "UseUltimate" then
		onlyKnownShape = false
	end
	if call.HadOptions and call.Auto ~= true then
		onlyKnownShape = false
	end
end
check("recorder só recebe StartBattle/UseUltimate e opções {Auto = true}", onlyKnownShape)

-- ---------------------------------------------------------------------
-- Encaminhamento no ModeManagerService (varredura do código-fonte)
-- ---------------------------------------------------------------------

local source = fs.readFile("src/server/Systems/ModeManagerService.luau")
local function count(pattern: string): number
	local total = 0
	local init = 1
	while true do
		local first, lastIdx = string.find(source, pattern, init, true)
		if first == nil or lastIdx == nil then
			return total
		end
		total += 1
		init = lastIdx + 1
	end
end

check("ModeManager cria o tracker com o AntiAbuseService", count("ActivityOrigin.new(recordVerified)") == 1)
check("ModeManager: StartBattle do cliente passa pelo tracker", count("activity.ReportStartBattle(player)") == 1)
check("ModeManager: Auto-Continue passa pelo tracker", count("activity.ReportAutoContinue(player)") == 1)
check("ModeManager: UseUltimate passa pelo tracker", count("activity.ReportUltimate(player)") == 1)
check(
	"ModeManager: nenhuma chamada direta restante ao RecordVerifiedAction",
	count("AntiAbuseService.RecordVerifiedAction(") == 0
)
check(
	"ModeManager: sem estado por jogador no tracker",
	count("activity.OnJoin") == 0 and count("activity.OnLeave") == 0
)

print(`activity_origin: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes de ActivityOrigin falharam")
end
