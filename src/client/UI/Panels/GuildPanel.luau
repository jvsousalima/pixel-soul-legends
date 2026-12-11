--!strict
--[[
	GuildPanel.luau — Guilda (Agente 5, Wave 3).

	Sem guilda: GuildJoinView (criar, buscar, convites). Com guilda: abas GERAL, MEMBROS, MISSÕES, BOSS e
	LOJA (um módulo por aba, Guild*Tab.luau). Estado inicial por GetGuild ao abrir; depois, GuildUpdate.
	Se o servidor falhar, mostra "indisponível" com TENTAR DE NOVO. Toda ação é um pedido ao servidor.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local GuildLogic = require("../GuildLogic")
local GuildJoinView = require("../GuildJoinView")
local GuildOverviewTab = require("../GuildOverviewTab")
local GuildMembersTab = require("../GuildMembersTab")
local GuildMissionsTab = require("../GuildMissionsTab")
local GuildBossTab = require("../GuildBossTab")
local GuildShopTab = require("../GuildShopTab")
local ModesWidgets = require("../ModesWidgets")

local New = PixelComponents.New

local activeId = "Overview"
local tabs: { [string]: ModesWidgets.TabHandle } = {}
local isOpen = false
local hooks: { Open: (() -> ())?, Close: (() -> ())? } = {}

local function mount(content: GuiObject, trove: Trove.Trove)
	local root: Frame = New("Frame", {
		Name = "GuildRoot",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)

	-- Carregando / indisponível.
	local stateHost: Frame = New("Frame", {
		Name = "GuildState",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, root)
	local stateList = PixelComponents.ScrollArea(stateHost, { Name = "GuildStateScroll", Gap = 8 })

	local joinView = GuildJoinView.Build(root, trove)

	-- Com guilda: barra de abas + corpo.
	local guildHost: Frame = New("Frame", {
		Name = "GuildHost",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, root)
	local buttonHeight = ModesWidgets.ButtonHeight()
	local tabBar = PixelComponents.Tabs(guildHost, {
		Tabs = GuildLogic.Tabs :: any,
		Initial = activeId,
		Size = UDim2.new(1, 0, 0, buttonHeight),
		OnSelect = function(id: string)
			if not GuildLogic.IsKnownTab(id) then
				return
			end
			local previous = tabs[activeId]
			if previous ~= nil then
				previous.Hide()
			end
			activeId = id
			local current = tabs[id]
			if current ~= nil and isOpen and StateController.GetMyGuild() ~= nil then
				current.Show()
			end
		end,
	})
	local body: Frame = New("Frame", {
		Name = "GuildBody",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, buttonHeight + 8),
		Size = UDim2.new(1, 0, 1, -(buttonHeight + 8)),
	}, guildHost)
	tabs.Overview = GuildOverviewTab.Build(body, trove)
	tabs.Members = GuildMembersTab.Build(body, trove)
	tabs.Missions = GuildMissionsTab.Build(body, trove)
	tabs.Boss = GuildBossTab.Build(body, trove)
	tabs.Shop = GuildShopTab.Build(body, trove)
	for _, tab in tabs do
		tab.Root.Visible = false
	end

	local status = "Loading" -- "Loading" | "Unavailable" | "Ready"
	local unavailableText = ""
	local loading = false
	local wasInGuild = false
	local viewKind = "" -- "State" | "Join" | "Guild": o que está na tela agora
	local load: () -> ()

	local function hideAll()
		viewKind = ""
		stateHost.Visible = false
		guildHost.Visible = false
		joinView.Hide()
		for _, tab in tabs do
			tab.Hide()
		end
	end

	local function renderState()
		ModesWidgets.Clear(stateList.Scroll)
		if status == "Unavailable" then
			ModesWidgets.StateBox(stateList.Scroll, 1, unavailableText, "TENTAR DE NOVO", function()
				status = "Loading"
				renderState()
				load()
			end)
		else
			ModesWidgets.StateBox(stateList.Scroll, 1, "Carregando guilda...", nil, nil)
		end
	end

	local function updateView()
		hideAll()
		if not isOpen then
			return
		end
		if status ~= "Ready" then
			viewKind = "State"
			stateHost.Visible = true
			renderState()
			return
		end
		local guild = StateController.GetMyGuild()
		if guild == nil then
			viewKind = "Join"
			joinView.Show()
			if wasInGuild then
				-- Acabou de sair/ser expulso: busca sugestões e convites atuais.
				wasInGuild = false
				load()
			end
			return
		end
		wasInGuild = true
		viewKind = "Guild"
		guildHost.Visible = true
		tabBar:Select(activeId, true)
		local current = tabs[activeId]
		if current ~= nil then
			current.Show()
		end
	end

	load = function()
		if loading then
			return
		end
		loading = true
		task.spawn(function()
			local response = NetworkClient.GetGuild()
			loading = false
			if not isOpen then
				return
			end
			if response.Ok then
				local overview: Types.GuildOverview = response.Data
				status = "Ready"
				joinView.SetData(overview.CreateCostGold, overview.Search)
				StateController.SetGuildInvites(overview.PendingInvites)
				StateController.ApplyMyGuild(overview.MyGuild)
				updateView()
			else
				if status ~= "Ready" then
					status = "Unavailable"
					unavailableText = GuildLogic.UnavailableText(response.Error)
				end
				updateView()
			end
		end)
	end

	trove:Add(StateController.GuildChanged:Connect(function()
		-- As abas se redesenham sozinhas; aqui só troca entre "sem guilda" e "com guilda".
		if isOpen and status == "Ready" and (StateController.GetMyGuild() ~= nil) ~= (viewKind == "Guild") then
			updateView()
		end
	end))
	trove:Add(function()
		hideAll()
	end)

	-- Abertura/fechamento chamam estas funções do módulo.
	hooks.Open = function()
		isOpen = true
		wasInGuild = StateController.GetMyGuild() ~= nil
		if status ~= "Ready" then
			status = "Loading"
		end
		updateView()
		load()
	end
	hooks.Close = function()
		isOpen = false
		hideAll()
	end
end

local panel: ClientTypes.PanelModule = {
	Id = "Guild",
	Title = "Guilda",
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
