--!strict
--[[
	PanelHints.luau — Pedidos de navegação entre HUD e painéis (Agente 5).

	O HUD pede "abra o Time na aba de pets" antes de abrir o painel; o TeamPanel consome o pedido ao montar
	e, se já estiver montado, recebe o aviso pelo ouvinte registrado.
]]

export type TeamKind = "Hero" | "Pet"

local PanelHints = {}

local pendingTeamKind: TeamKind? = nil :: TeamKind?
local teamListener: ((kind: TeamKind) -> ())? = nil

function PanelHints.RequestTeamKind(kind: TeamKind)
	pendingTeamKind = kind
	local listener = teamListener
	if listener ~= nil then
		listener(kind)
	end
end

-- Devolve e limpa o pedido pendente (nil se não houver).
function PanelHints.ConsumeTeamKind(): TeamKind?
	local kind: TeamKind? = pendingTeamKind
	pendingTeamKind = nil
	return kind
end

function PanelHints.SetTeamListener(listener: ((kind: TeamKind) -> ())?)
	teamListener = listener
end

local pendingForgeUid: string? = nil :: string?

-- O Time pede "melhore esta unidade": a Forja seleciona o Uid ao abrir.
function PanelHints.RequestForgeUid(uid: string)
	pendingForgeUid = uid
end

function PanelHints.ConsumeForgeUid(): string?
	local uid: string? = pendingForgeUid
	pendingForgeUid = nil
	return uid
end

return PanelHints
