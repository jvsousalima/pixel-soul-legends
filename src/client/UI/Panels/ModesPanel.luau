--!strict
--[[
	ModesPanel.luau — Modos de jogo (Agente 5).

	Abas: CAMPANHA, RAIDS (co-op), INFINITO, BOSS (World Boss global) e PVP. Cada aba é um módulo em
	UI/Modes*Tab.luau; este painel só hospeda as abas, aplica o pedido de abertura (ModesIntent, usado
	pelo atalho "Criar Raid privada" do servidor privado) e liga/desliga o ciclo de vida da aba ativa.
	Iniciar qualquer batalha é sempre um pedido ao servidor.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local PixelComponents = require("../PixelComponents")
local ModesIntent = require("../ModesIntent")
local ModesLogic = require("../ModesLogic")
local ModesWidgets = require("../ModesWidgets")
local ModesCampaignTab = require("../ModesCampaignTab")
local ModesRaidsTab = require("../ModesRaidsTab")
local ModesInfiniteTab = require("../ModesInfiniteTab")
local ModesWorldBossTab = require("../ModesWorldBossTab")
local ModesPvPTab = require("../ModesPvPTab")

local New = PixelComponents.New

local activeId = "Campaign"
local tabs: { [string]: ModesWidgets.TabHandle } = {}
local raids: ModesRaidsTab.RaidsHandle? = nil
local tabBar: PixelComponents.TabsHandle? = nil
local isOpen = false

local function selectTab(id: string)
	if not ModesLogic.IsKnownTab(id) then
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
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "ModesRoot",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	local bar = PixelComponents.Tabs(root, {
		Tabs = ModesLogic.Tabs :: any,
		Initial = activeId,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnSelect = selectTab,
	})
	tabBar = bar
	local body: Frame = New("Frame", {
		Name = "ModesBody",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, ModesWidgets.ButtonHeight() + 8),
		Size = UDim2.new(1, 0, 1, -(ModesWidgets.ButtonHeight() + 8)),
	}, root)
	tabs.Campaign = ModesCampaignTab.Build(body, trove)
	local raidsTab = ModesRaidsTab.Build(body, trove)
	raids = raidsTab
	tabs.Raids = raidsTab
	tabs.Infinite = ModesInfiniteTab.Build(body, trove)
	tabs.WorldBoss = ModesWorldBossTab.Build(body, trove)
	tabs.PvP = ModesPvPTab.Build(body, trove)
	for id, tab in tabs do
		tab.Root.Visible = id == activeId
	end
end

local panel: ClientTypes.PanelModule = {
	Id = "Modes",
	Title = "Modos",
	Mount = mount,
	OnOpen = function()
		isOpen = true
		local intent = ModesIntent.Consume()
		if intent ~= nil then
			local handle = raids
			if intent.Visibility ~= nil and handle ~= nil then
				handle.SetVisibility(intent.Visibility)
			end
			local wanted = intent.Tab
			local bar = tabBar
			if wanted ~= nil and bar ~= nil and ModesLogic.IsKnownTab(wanted) and wanted ~= activeId then
				bar:Select(wanted, true)
				selectTab(wanted)
				return
			end
		end
		local current = tabs[activeId]
		if current ~= nil then
			current.Show()
		end
	end,
	OnClose = function()
		isOpen = false
		local current = tabs[activeId]
		if current ~= nil then
			current.Hide()
		end
	end,
}

return panel
