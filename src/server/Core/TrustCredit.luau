--!strict
--[[
	TrustCredit.luau — Regra pura de crédito de tempo ativo (ActivePlaySeconds) e de intervalos de macro.
	Sem dependências do Roblox: testável no Lune (tests/a1_trust_auto.spec.luau).

	Dois tipos de ação verificada, ambos derivados NO SERVIDOR (nenhum flag do cliente concede crédito):
	- "Manual": interação real validada pelo servidor (Summon, SetTeam que mudou o time, Claim*, LevelUp*...).
	  Abre a janela manual (AutoActionWindowSeconds), credita o delta desde a última ação creditada
	  (limitado por IdleTimeoutSeconds) e alimenta o detector de macro com o intervalo entre ações manuais
	  (aceita intervalos até a janela inteira, para flagrar um bot de 1 ação a cada ~9 min).
	  Se a ação manual vem depois de uma pausa maior que IdleTimeoutSeconds (a janela estava sendo sustentada
	  só por automáticos), o crédito dela passa pelo MESMO teto horário dos automáticos.
	- "Auto": originada automaticamente ou que o servidor não consegue provar manual (Auto-Continue,
	  auto-start do login, StartBattle: nunca abre a janela). NUNCA abre a janela e nunca alimenta o detector de macro. Só credita
	  se a janela manual estiver aberta, e limitada a AutoCreditCapPerHourSeconds por hora móvel.
]]

export type Config = {
	WindowSeconds: number, -- janela manual (GameConstants.Trust.AutoActionWindowSeconds)
	CapPerHourSeconds: number, -- teto de crédito automático por hora móvel
	IdleTimeoutSeconds: number, -- teto de delta por ação (ServerConstants.Trust.ActivityIdleTimeoutSeconds)
	UltimateSpacingSeconds: number?, -- espaçamento mínimo entre aberturas de janela por UseUltimate (padrão 30)
}

-- "Ultimate": UseUltimate aceito. Vale como Manual, mas só se passou UltimateSpacingSeconds desde a última ação
-- manual (um macro de 1 ultimate por janela não sustenta a janela barato; um macro sustentado aparece no detector).
export type Kind = "Manual" | "Auto" | "Ultimate"

type AutoEntry = { At: number, Amount: number }

export type State = {
	LastVerifiedAt: number?, -- última ação que PASSOU pelo crédito (manual, ou auto com janela aberta)
	LastManualAt: number?, -- abre/renova a janela manual
	LastManualIntervalAt: number?, -- referência dos intervalos de macro (só ações manuais)
	AutoCredits: { AutoEntry }, -- créditos automáticos dentro da hora móvel
}

export type Result = {
	Credit: number, -- segundos a somar em ActivePlaySeconds
	MacroInterval: number?, -- intervalo (s) para o detector de macro; nil = não alimentar
}

local HOUR_SECONDS = 3600

local TrustCredit = {}

function TrustCredit.newState(): State
	return { LastVerifiedAt = nil, LastManualAt = nil, LastManualIntervalAt = nil, AutoCredits = {} }
end

function TrustCredit.isWindowOpen(state: State, config: Config, now: number): boolean
	local manualAt = state.LastManualAt
	return manualAt ~= nil and now - manualAt <= config.WindowSeconds
end

-- Crédito usado na hora móvel (poda entradas antigas).
function TrustCredit.autoCreditUsed(state: State, now: number): number
	local kept: { AutoEntry } = {}
	local used = 0
	for _, entry in state.AutoCredits do
		if now - entry.At < HOUR_SECONDS then
			table.insert(kept, entry)
			used += entry.Amount
		end
	end
	state.AutoCredits = kept
	return used
end

local function pendingDelta(state: State, config: Config, now: number): number
	local last = state.LastVerifiedAt
	if last == nil or now <= last then
		return 0
	end
	return math.min(now - last, config.IdleTimeoutSeconds)
end

-- Aplica o teto horário a `amount`, registra o que foi creditado e devolve o crédito final.
local function capped(state: State, config: Config, now: number, amount: number): number
	if amount <= 0 then
		return 0
	end
	local allowed = math.max(0, config.CapPerHourSeconds - TrustCredit.autoCreditUsed(state, now))
	local credit = math.min(amount, allowed)
	if credit > 0 then
		table.insert(state.AutoCredits, { At = now, Amount = credit })
	end
	return credit
end

-- Credita e move LastVerifiedAt. Se o teto zera um crédito que existiria, LastVerifiedAt NÃO anda
-- (a ação capada não "paga" o tempo que o teto negou).
local function settle(state: State, config: Config, now: number, subjectToCap: boolean): number
	local raw = pendingDelta(state, config, now)
	local credit = if subjectToCap then capped(state, config, now, raw) else raw
	if raw > 0 and credit == 0 then
		return 0
	end
	state.LastVerifiedAt = now
	return credit
end

function TrustCredit.record(state: State, config: Config, now: number, kind: Kind): Result
	if kind == "Ultimate" then
		local manualAt = state.LastManualAt
		if manualAt ~= nil and now - manualAt < (config.UltimateSpacingSeconds or 30) then
			return { Credit = 0, MacroInterval = nil }
		end
		kind = "Manual"
	end

	if kind == "Manual" then
		local previousManual = state.LastManualAt
		local sparse = previousManual ~= nil and now - previousManual > config.IdleTimeoutSeconds
		state.LastManualAt = now
		local credit = settle(state, config, now, sparse)
		local previous = state.LastManualIntervalAt
		state.LastManualIntervalAt = now
		local interval: number? = nil
		if previous ~= nil and now > previous and now - previous <= config.WindowSeconds then
			interval = now - previous
		end
		return { Credit = credit, MacroInterval = interval }
	end

	if not TrustCredit.isWindowOpen(state, config, now) then
		return { Credit = 0, MacroInterval = nil }
	end
	return { Credit = settle(state, config, now, true), MacroInterval = nil }
end

-- ActivityPing (sinal declarado pelo cliente): só credita com ação MANUAL real em <= IdleTimeoutSeconds e passa
-- pelo teto horário. `seconds` já vem ponderado pelo chamador.
function TrustCredit.recordPing(state: State, config: Config, now: number, seconds: number): number
	local manualAt = state.LastManualAt
	if manualAt == nil or now - manualAt > config.IdleTimeoutSeconds then
		return 0
	end
	return capped(state, config, now, seconds)
end

return TrustCredit
