--!strict
--[[
	TradePanel.luau — Troca direta entre jogadores (Agente 5, Wave 4).

	Sem troca ativa: TradeLobbyView (Trust Gate, convite recebido, lista de jogadores). Com troca (ou
	resultado dela): TradeSessionView. O estado vem por evento TradeUpdate/resposta de Request no
	StateController; se o servidor falhar, cada ação mostra o erro amigável e a tela continua usável.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local TradeLobbyView = require("../TradeLobbyView")
local TradeSessionView = require("../TradeSessionView")
local ModesWidgets = require("../ModesWidgets")

local New = PixelComponents.New

local isOpen = false
local hooks: { Open: (() -> ())?, Close: (() -> ())? } = {}

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "TradeRoot",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	local lobby = TradeLobbyView.Build(root, trove)
	local session = TradeSessionView.Build(root, trove)
	local views: { ModesWidgets.TabHandle } = { lobby, session }
	local current: ModesWidgets.TabHandle? = nil

	local function show(view: ModesWidgets.TabHandle?)
		if current == view then
			return
		end
		for _, other in views do
			if other ~= view then
				other.Hide()
			end
		end
		current = view
		if view ~= nil then
			view.Show()
		end
	end

	local function update()
		if not isOpen then
			show(nil)
			return
		end
		show(if StateController.GetTrade() ~= nil then session else lobby)
	end

	trove:Add(StateController.TradeChanged:Connect(function(_view: Types.TradeView?)
		update()
	end))
	trove:Add(function()
		show(nil)
	end)
	hooks.Open = function()
		isOpen = true
		current = nil
		update()
	end
	hooks.Close = function()
		isOpen = false
		show(nil)
	end
end

local panel: ClientTypes.PanelModule = {
	Id = "Trade",
	Title = "Troca",
	Mount = mount,
	OnOpen = function()
		local hook = hooks.Open
		if hook ~= nil then
			hook()
		end
	end,
	OnClose = function()
		local hook = hooks.Close
		if hook ~= nil then
			hook()
		end
	end,
}

return panel
