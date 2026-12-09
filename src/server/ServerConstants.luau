--!strict
--[[
	ServerConstants.luau — Constantes que NUNCA replicam ao cliente (Fase 1, Orquestrador).
	Limiares de detecção ficam aqui para que exploiters não calibrem macros contra eles.
]]

local ServerConstants = {}

ServerConstants.Trust = {
	-- Unidades/itens obtidos abaixo deste TrustScore nascem Soulbound.
	SoulboundBelowTrustScore = 30,
	-- ActivePlaySeconds: cada ação VERIFICADA credita o tempo desde a ação verificada anterior,
	-- limitado a este teto (ficar parado mais que isso não conta como jogo ativo).
	ActivityIdleTimeoutSeconds = 120,
	-- Peso do ActivityPing (sinal declarado pelo cliente) no crédito de tempo ativo.
	ActivityPingWeight = 0.25,
	EvaluateIntervalSeconds = 60,
}

ServerConstants.AntiAbuse = {
	MacroMinSamples = 30, -- intervalos de ação analisados
	MacroStdDevSeconds = 0.015, -- desvio-padrão abaixo disso = assinatura de macro
	InvalidStateWeight = 5, -- RiskScore por chamada em estado inválido
	MacroSignalWeight = 15,
	RiskDecayPerHour = 5,
	ThrottleRiskScore = 60, -- throttling silencioso a partir daqui
	ReviewRiskScore = 85, -- revisão de trade/auction [ETAPA 2]
	ThrottleSeconds = 6 * 3600,
	MaxStoredFlags = 20,
	-- Nunca punir com um único sinal: exige pelo menos este número de sinais distintos.
	MinDistinctSignalsToThrottle = 2,
}

table.freeze(ServerConstants.Trust)
table.freeze(ServerConstants.AntiAbuse)

return table.freeze(ServerConstants)
