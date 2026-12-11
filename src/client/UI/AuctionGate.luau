--!strict
--[[
	AuctionGate.luau — Estado "carregando / indisponível / bloqueado" das abas do Leilão (Agente 5, Wave 4).

	Render devolve true quando as ações estão liberadas (overview carregado e Trust Gate aberto). Fora disso
	desenha o cartão certo: carregando, indisponível com TENTAR DE NOVO, ou o UnlockText do servidor.
]]

local AuctionStore = require("./AuctionStore")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local Color = Theme.Color
local TextSize = Theme.TextSize

local AuctionGate = {}

function AuctionGate.Render(container: Instance, order: number): boolean
	local status = AuctionStore.Status()
	local overview = AuctionStore.Get()
	if overview == nil then
		if status == "Unavailable" then
			ModesWidgets.StateBox(
				container,
				order,
				AuctionStore.UnavailableText(),
				"TENTAR DE NOVO",
				AuctionStore.Retry
			)
		else
			ModesWidgets.StateBox(container, order, "Carregando Casa de Leilões...", nil, nil)
		end
		return false
	end
	if not overview.Unlocked then
		local card = ModesWidgets.AutoCard(container, order, Color.Ember)
		ModesWidgets.Text(card, "CASA DE LEILÕES BLOQUEADA", "Title", 1, Color.EmberHi, TextSize.Body)
		local text = if overview.UnlockText ~= ""
			then overview.UnlockText
			else "Requisitos de confiança da conta ainda não atingidos."
		ModesWidgets.Text(card, text, "Body", 2, nil, TextSize.Small)
		return false
	end
	return true
end

return AuctionGate
