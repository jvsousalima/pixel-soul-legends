--!strict
--[[
	Testes da regra de crédito de tempo ativo com ações automáticas (Agente 1, Fase 4).
	Rodar com: lune run tests/a1_trust_auto.spec.luau
	Usa o módulo puro src/server/Core/TrustCredit.luau (mesma regra do AntiAbuseService, sem Roblox).
]]

local TrustCredit = require("../src/server/Core/TrustCredit")
local GameConstants = require("../src/shared/Constants/GameConstants")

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

local config: TrustCredit.Config = {
	WindowSeconds = GameConstants.Trust.AutoActionWindowSeconds,
	CapPerHourSeconds = GameConstants.Trust.AutoCreditCapPerHourSeconds,
	IdleTimeoutSeconds = 120,
}

local function total(results: { TrustCredit.Result }): number
	local sum = 0
	for _, result in results do
		sum += result.Credit
	end
	return sum
end

check("constantes da decisão", config.WindowSeconds == 600 and config.CapPerHourSeconds == 1800)

-- 1) Auto sem ação manual = 0 crédito (e não altera estado de crédito).
do
	local state = TrustCredit.newState()
	local results: { TrustCredit.Result } = {}
	for tick = 1, 200 do
		table.insert(results, TrustCredit.record(state, config, tick * 10, "Auto"))
	end
	check("auto sem manual = 0", total(results) == 0)
	check("auto sem manual não toca LastVerifiedAt", state.LastVerifiedAt == nil)
	check("auto sem manual não abre janela", not TrustCredit.isWindowOpen(state, config, 2000))
end

-- 2) Login auto-start não abre a janela: depois dele, outro auto continua valendo 0.
do
	local state = TrustCredit.newState()
	TrustCredit.record(state, config, 0, "Auto") -- auto-start do login
	check("auto-start não abre a janela", state.LastManualAt == nil)
	local result = TrustCredit.record(state, config, 30, "Auto")
	check("auto logo após o login = 0", result.Credit == 0)
end

-- 3) Auto dentro da janela credita; macro não é alimentado.
do
	local state = TrustCredit.newState()
	TrustCredit.record(state, config, 100, "Manual")
	local result = TrustCredit.record(state, config, 160, "Auto")
	check("auto dentro da janela credita delta (60)", result.Credit == 60)
	check("auto não alimenta macro", result.MacroInterval == nil)
	local manual = TrustCredit.record(state, config, 220, "Manual")
	check("manual credita delta desde o último crédito", manual.Credit == 60)
	check("intervalo manual = 120 (entre manuais)", manual.MacroInterval == 120)
end

-- 4) Intervalos de auto não alimentam o detector (apenas manuais geram intervalo).
do
	local state = TrustCredit.newState()
	local intervals = 0
	TrustCredit.record(state, config, 0, "Manual")
	for tick = 1, 30 do
		local result = TrustCredit.record(state, config, tick * 5, "Auto")
		if result.MacroInterval ~= nil then
			intervals += 1
		end
	end
	check("30 autos periódicos geram 0 intervalos de macro", intervals == 0)
end

-- 5) Teto por hora móvel (1800 s) e liberação quando a hora rola.
do
	local state = TrustCredit.newState()
	local credited = 0
	local now = 0
	-- Manual a cada 500 s mantém a janela aberta; autos a cada 100 s tentam creditar.
	local nextManual = 0
	while now < 3500 do
		if now >= nextManual then
			TrustCredit.record(state, config, now, "Manual")
			nextManual = now + 500
		else
			credited += TrustCredit.record(state, config, now, "Auto").Credit
		end
		now += 100
	end
	check("teto/hora respeitado", credited <= 1800)
	check("teto/hora alcançado (autos creditaram bastante)", credited > 0)

	-- Janela aberta e cap esgotado: auto dá 0.
	local capped = TrustCredit.newState()
	capped.AutoCredits = { { At = 1000, Amount = 1800 } }
	capped.LastVerifiedAt = 1000
	capped.LastManualAt = 1050
	check("cap estourado = 0", TrustCredit.record(capped, config, 1100, "Auto").Credit == 0)
	check("cap: crédito usado = 1800", TrustCredit.autoCreditUsed(capped, 1100) == 1800)
	-- Uma hora depois a entrada sai da janela móvel.
	capped.LastManualAt = 4600
	capped.LastVerifiedAt = 4560
	check("cap libera após 1h móvel", TrustCredit.record(capped, config, 4620, "Auto").Credit == 60)
end

-- 6) Janela expira aos 600 s.
do
	local state = TrustCredit.newState()
	TrustCredit.record(state, config, 0, "Manual")
	check("janela aberta em 600 s", TrustCredit.isWindowOpen(state, config, 600))
	check("janela fechada em 601 s", not TrustCredit.isWindowOpen(state, config, 601))
	local late = TrustCredit.record(state, config, 601, "Auto")
	check("auto após a janela = 0", late.Credit == 0)
	local early = TrustCredit.record(state, config, 590, "Auto")
	check("auto dentro da janela credita (limitado pelo idle)", early.Credit > 0 and early.Credit <= 120)
end

-- 7) Manual renova a janela.
do
	local state = TrustCredit.newState()
	TrustCredit.record(state, config, 0, "Manual")
	TrustCredit.record(state, config, 500, "Manual")
	check("manual renova a janela", TrustCredit.isWindowOpen(state, config, 1000))
end

-- 8) Macro: intervalos manuais até a janela (600 s) alimentam o detector; acima dela não.
do
	local state = TrustCredit.newState()
	TrustCredit.record(state, config, 0, "Manual")
	check(
		"intervalo de 540 s alimenta o detector",
		TrustCredit.record(state, config, 540, "Manual").MacroInterval == 540
	)
	check("intervalo de 601 s não alimenta", TrustCredit.record(state, config, 1141, "Manual").MacroInterval == nil)
end

-- 9) Cap que zera o crédito não move LastVerifiedAt.
do
	local state = TrustCredit.newState()
	state.AutoCredits = { { At = 1000, Amount = 1800 } }
	state.LastVerifiedAt = 1000
	state.LastManualAt = 1050
	TrustCredit.record(state, config, 1100, "Auto")
	check("cap zerado não anda LastVerifiedAt", state.LastVerifiedAt == 1000)
end

-- 10) UseUltimate: abre a janela no máximo 1x a cada 30 s.
do
	local state = TrustCredit.newState()
	check("1a ultimate abre a janela", TrustCredit.record(state, config, 100, "Ultimate").MacroInterval == nil)
	check("1a ultimate abriu", state.LastManualAt == 100)
	local early = TrustCredit.record(state, config, 110, "Ultimate")
	check("ultimate em <30 s não renova nem credita", early.Credit == 0 and state.LastManualAt == 100)
	local later = TrustCredit.record(state, config, 130, "Ultimate")
	check("ultimate após 30 s renova e credita", state.LastManualAt == 130 and later.Credit == 30)
	check("ultimate sustentada gera intervalos constantes", later.MacroInterval == 30)
end

-- 11) Ping só credita com manual <= 120 s e passa pelo teto horário.
do
	local state = TrustCredit.newState()
	check("ping sem manual = 0", TrustCredit.recordPing(state, config, 10, 5) == 0)
	TrustCredit.record(state, config, 100, "Manual")
	check("ping logo após manual credita", TrustCredit.recordPing(state, config, 110, 5) == 5)
	check("ping com manual > 120 s = 0", TrustCredit.recordPing(state, config, 300, 5) == 0)
	state.AutoCredits = { { At = 305, Amount = 1800 } }
	state.LastManualAt = 310
	check("ping respeita o teto horário", TrustCredit.recordPing(state, config, 320, 5) == 0)
end

-- 12) Simulações de horas: bot x humano.
local PING_WEIGHT = 0.25
local PING_INTERVAL = 30

-- Replica a composição do AntiAbuseService: ações verificadas + pings (InputCount > 0 a cada 30 s).
local function simulate(hours: number, manualEvery: number, autoEvery: number): number
	local state = TrustCredit.newState()
	local active = 0
	local lastPing: number? = nil
	local horizon = hours * 3600
	local nextManual = 0
	local nextAuto = autoEvery
	local nextPing = PING_INTERVAL
	local now = 0
	while now <= horizon do
		local nextEvent = math.min(nextManual, nextAuto, nextPing)
		now = nextEvent
		if now > horizon then
			break
		end
		if nextManual == now then
			active += TrustCredit.record(state, config, now, "Manual").Credit
			nextManual += manualEvery
		end
		if nextAuto == now then
			active += TrustCredit.record(state, config, now, "Auto").Credit
			nextAuto += autoEvery
		end
		if nextPing == now then
			local last = lastPing
			if last ~= nil then
				local delta = math.min(now - last, config.IdleTimeoutSeconds)
				active += TrustCredit.recordPing(state, config, now, delta * PING_WEIGHT)
			end
			lastPing = now
			nextPing += PING_INTERVAL
		end
	end
	return active
end

do
	-- Bot: 1 ação manual a cada 540 s + Auto-Continue a cada 30 s + pings.
	local perHour = simulate(1, 540, 30)
	local sixHours = simulate(6, 540, 30)
	local tradeGate = 3 * 3600
	print(`bot simulado: {perHour} s de tempo ativo na 1a hora; {sixHours} s em 6 h (gate de Trading = {tradeGate} s)`)
	check("bot: tempo ativo/h <= teto (1800)", perHour <= 1800)
	check("bot: 6 h <= 6 x 1800", sixHours <= 6 * 1800)
	check("bot: gate de Trading (3 h) não é atingido em 5 h", simulate(5, 540, 30) < tradeGate)
	check("bot: nem em 6 h passa do gate (<= 10800)", sixHours <= tradeGate)

	-- Humano: ação a cada 20 s durante 1 h continua acumulando (sem teto).
	local human = simulate(1, 20, 60)
	check("humano ativo acumula > 3000 s/h", human > 3000)
end

print(`a1_trust_auto: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes falharam")
end
