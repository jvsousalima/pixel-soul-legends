--!strict
--[[
	AuctionPanel.luau — Casa de Leilões (MERCADO, VENDER, MEUS ANÚNCIOS) e Correio (Agente 5, Wave 4).

	O AuctionOverview (Trust Gate, vagas, imposto) é buscado ao abrir; se o servidor falhar cada aba mostra
	"indisponível" com TENTAR DE NOVO. O CORREIO funciona mesmo com o leilão bloqueado (devoluções e prêmios).
	Toda ação é um pedido ao servidor; preço, faixa e imposto vêm dele.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local AuctionLogic = require("../AuctionLogic")
local AuctionStore = require("../AuctionStore")
local AuctionMarketTab = require("../AuctionMarketTab")
local AuctionSellTab = require("../AuctionSellTab")
local AuctionMineTab = require("../AuctionMineTab")
local AuctionMailTab = require("../AuctionMailTab")
local TradeData = require("../TradeData")
local ModesWidgets = require("../ModesWidgets")

local New = PixelComponents.New

local activeId = "Market"
local tabs: { [string]: ModesWidgets.TabHandle } = {}
local isOpen = false
local hooks: { Open: (() -> ())?, Close: (() -> ())? } = {}

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "AuctionRoot",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	local buttonHeight = ModesWidgets.ButtonHeight()
	local tabBar = PixelComponents.Tabs(root, {
		Tabs = AuctionLogic.Tabs :: any,
		Initial = activeId,
		Size = UDim2.new(1, 0, 0, buttonHeight),
		OnSelect = function(id: string)
			if not AuctionLogic.IsKnownTab(id) then
				return
			end
			local previous = tabs[activeId]
			if previous ~= nil then
				previous.Hide()
			end
			activeId = id
			local current = tabs[id]
			if current ~= nil and isOpen then
				current.Show()
			end
		end,
	})
	local body: Frame = New("Frame", {
		Name = "AuctionBody",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, buttonHeight + 8),
		Size = UDim2.new(1, 0, 1, -(buttonHeight + 8)),
	}, root)
	tabs.Market = AuctionMarketTab.Build(body, trove)
	tabs.Sell = AuctionSellTab.Build(body, trove)
	tabs.Mine = AuctionMineTab.Build(body, trove)
	tabs.Mail = AuctionMailTab.Build(body, trove)
	for _, tab in tabs do
		tab.Root.Visible = false
	end

	local function updateBadge()
		local inputs = TradeData.MailInputs(StateController.GetProfile().Mailbox)
		tabBar:SetBadge("Mail", AuctionLogic.UnclaimedCount(inputs, StateController.ServerNow()))
	end
	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if section == "Mailbox" then
			updateBadge()
		end
	end))

	local function hideAll()
		for _, tab in tabs do
			tab.Hide()
		end
	end
	trove:Add(hideAll)

	hooks.Open = function()
		isOpen = true
		updateBadge()
		tabBar:Select(activeId, true)
		local current = tabs[activeId]
		if current ~= nil then
			current.Show()
		end
		AuctionStore.Load()
	end
	hooks.Close = function()
		isOpen = false
		hideAll()
	end
end

local panel: ClientTypes.PanelModule = {
	Id = "Auction",
	Title = "Mercado",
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
