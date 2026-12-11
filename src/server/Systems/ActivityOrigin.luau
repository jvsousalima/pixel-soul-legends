--!strict
--[[
	ActivityOrigin.luau — Origem (manual x Auto) das ações que o ModeManager reporta ao AntiAbuseService
	(Agente 3, Fase 4 / Trust). Fonte única da regra: StartBattle e Auto-Continue SEMPRE são origem Auto;
	só UseUltimate aceito pelo servidor (energia/estado validados, ultimate enfileirada em batalha ativa) é manual.

	Regra (Fase 4): batalhas iniciadas automaticamente só creditam tempo ativo se houve uma AÇÃO MANUAL real nos
	últimos GameConstants.Trust.AutoActionWindowSeconds, com teto por hora (aplicados pelo AntiAbuseService).
	Nenhum flag do cliente concede crédito. O StartBattle do cliente nunca abre a janela: o servidor não distingue
	o clique humano do auto-start do login nem de um loop de bot, então o tratamento mais conservador vale sempre.
	O espaçamento mínimo entre ultimates que abrem a janela fica no TrustCredit (Kind "Ultimate").

	Módulo puro (sem Roblox): roda no Lune. Sem estado por jogador (nada para limpar no PlayerRemoving).
]]

export type Options = { Auto: boolean? }
export type Recorder = (player: Player, action: string, options: Options?) -> ()

export type Tracker = {
	-- StartBattle pedido pelo cliente (já aceito pelo servidor): sempre Auto.
	ReportStartBattle: (player: Player) -> (),
	-- Auto-Continue iniciado pelo servidor.
	ReportAutoContinue: (player: Player) -> (),
	-- UseUltimate aceito (Queued): ação manual.
	ReportUltimate: (player: Player) -> (),
}

local ActivityOrigin = {}

function ActivityOrigin.new(recorder: Recorder): Tracker
	local tracker = {} :: Tracker

	function tracker.ReportStartBattle(player: Player)
		recorder(player, "StartBattle", { Auto = true })
	end

	function tracker.ReportAutoContinue(player: Player)
		recorder(player, "StartBattle", { Auto = true })
	end

	function tracker.ReportUltimate(player: Player)
		recorder(player, "UseUltimate")
	end

	return tracker
end

return ActivityOrigin
