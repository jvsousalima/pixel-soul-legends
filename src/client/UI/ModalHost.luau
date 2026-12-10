--!strict
--[[
	ModalHost.luau — Camada onde modais e tooltips são desenhados (Agente 5).

	Quem cria a camada (UIRoot, ScreenGui própria acima dos painéis) registra o Root aqui; componentes
	que precisam de overlay (Tooltip, Modal, Confirm) só consultam. Sem dependências: evita ciclo entre
	PixelComponents e Modal.
]]

local host: Frame? = nil

local ModalHost = {}

function ModalHost.Set(frame: Frame)
	host = frame
end

function ModalHost.Get(): Frame?
	return host
end

return ModalHost
