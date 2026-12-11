--!strict
--[[
	ModesIntent.luau — Pedido de abertura do ModesPanel (Agente 5, Wave 2).

	O PrivateServerPanel grava "abra na aba Raids com visibilidade Só amigos" e o ModesPanel consome no
	OnOpen. Estado de UI apenas; nada vai ao servidor.
]]

export type Intent = {
	Tab: string?,
	Visibility: string?,
}

local ModesIntent = {}

local pending: Intent? = nil

function ModesIntent.Set(intent: Intent)
	pending = intent
end

-- Devolve e limpa o pedido (nil se não houver).
function ModesIntent.Consume(): Intent?
	local intent = pending
	pending = nil
	return intent
end

return ModesIntent
