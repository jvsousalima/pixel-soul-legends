--!strict
--[[
	InputGate.luau — Regras puras de quando uma ação de input pode rodar (Agente 5).

	O palco fica vivo atrás dos painéis, então Ultimate/Auto/Velocidade continuam com PAINEL aberto, mas:
	  - com MODAL aberto (resultado, popup, confirmação) só o próprio modal responde;
	  - "Sair da batalha" nunca roda com painel ou modal aberto (evita retirada acidental);
	  - com um campo de texto focado nenhuma ação de Battle/Lobby roda (digitar um código não abre painéis).
]]

export type Kind = "Ultimate" | "Auto" | "Speed" | "Leave" | "Panel"

export type State = {
	ModalOpen: boolean,
	PanelOpen: boolean,
	TextFocused: boolean,
}

local InputGate = {}

function InputGate.Allow(kind: Kind, state: State): boolean
	if state.TextFocused or state.ModalOpen then
		return false
	end
	if kind == "Leave" then
		return not state.PanelOpen
	end
	return true
end

return InputGate
