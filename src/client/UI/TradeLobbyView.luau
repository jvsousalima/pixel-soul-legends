--!strict
--[[
	TradeLobbyView.luau — Estado "sem troca ativa" do TradePanel (Agente 5, Wave 4).

	Status do Trust Gate, convite recebido (ACEITAR/RECUSAR com contagem) e lista dos jogadores do servidor
	com CONVIDAR. Toda ação é um pedido ao servidor; a resposta vira TradeView no StateController.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local TradeLogic = require("./TradeLogic")
local TradeData = require("./TradeData")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local TradeLobbyView = {}

function TradeLobbyView.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "TradeLobby",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "TradeLobbyScroll", Gap = 8 })
	local function holder(name: string, order: number): Frame
		local frame: Frame = New("Frame", {
			Name = name,
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = order,
		}, list.Scroll)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, frame)
		return frame
	end
	local trustHolder = holder("Trust", 1)
	local inviteHolder = holder("Invite", 2)
	local playersHolder = holder("Players", 3)

	local shown = false
	local inviteLabel: TextLabel? = nil

	local function unlocked(): boolean
		return StateController.GetProfile().TradeUnlocked
	end

	local function renderTrust()
		ModesWidgets.Clear(trustHolder)
		local ok = unlocked()
		local card = ModesWidgets.AutoCard(trustHolder, 1, if ok then Color.Teal else Color.Ember)
		if ok then
			ModesWidgets.Text(
				card,
				"Troca liberada. Escolha um jogador do servidor para convidar.",
				"Body",
				1,
				Color.TealHi,
				TextSize.Small
			)
		else
			ModesWidgets.Text(card, "TROCA BLOQUEADA", "Title", 1, Color.EmberHi, TextSize.Body)
			ModesWidgets.Text(
				card,
				TradeLogic.TrustBlockedText(TradeData.TrustLimits()),
				"Body",
				2,
				nil,
				TextSize.Small
			)
		end
	end

	local function renderInvite()
		ModesWidgets.Clear(inviteHolder)
		inviteLabel = nil
		local request = StateController.GetTradeRequest()
		if request == nil then
			return
		end
		local notice = request.Notice
		local card = ModesWidgets.AutoCard(inviteHolder, 1, Color.Brass)
		ModesWidgets.Text(card, "CONVITE DE TROCA", "Title", 1, Color.BrassHi, TextSize.Body)
		inviteLabel = ModesWidgets.Text(
			card,
			TradeLogic.InviteText(
				notice.FromName,
				TradeLogic.InviteSecondsLeft(request.ExpiresAt, StateController.ServerNow())
			),
			"Body",
			2,
			nil,
			TextSize.Small
		)
		local row = ModesWidgets.Row(card, 3, ModesWidgets.ButtonHeight())
		local accept: PixelComponents.ButtonHandle
		accept = ModesWidgets.SplitButton(row, 2, 1, "ACEITAR", "Primary", function()
			Requests.Run(accept, function()
				return NetworkClient.RespondTrade(notice.TradeId, true)
			end, function(view: Types.TradeView?)
				StateController.ClearTradeRequest()
				StateController.ApplyTrade(view)
			end, function()
				-- Convite vencido ou jogador ocupado: some da lista.
				StateController.ClearTradeRequest()
			end)
		end)
		PixelComponents.FitText(accept.Label, TextSize.Body, 10)
		local decline: PixelComponents.ButtonHandle
		decline = ModesWidgets.SplitButton(row, 2, 2, "RECUSAR", "Ghost", function()
			Requests.Run(decline, function()
				return NetworkClient.RespondTrade(notice.TradeId, false)
			end, function()
				StateController.ClearTradeRequest()
			end, function()
				StateController.ClearTradeRequest()
			end)
		end)
		PixelComponents.FitText(decline.Label, TextSize.Body, 10)
	end

	local function renderPlayers()
		ModesWidgets.Clear(playersHolder)
		local entries: { TradeLogic.PlayerEntry } = {}
		for _, player in Players:GetPlayers() do
			table.insert(entries, { UserId = player.UserId, Name = player.Name, DisplayName = player.DisplayName })
		end
		local others = TradeLogic.PlayerList(entries, Players.LocalPlayer.UserId)
		local header = ModesWidgets.AutoCard(playersHolder, 0, Color.Muted)
		ModesWidgets.Text(header, "JOGADORES NO SERVIDOR", "Title", 1, Color.BrassHi, TextSize.Small)
		if #others == 0 then
			ModesWidgets.Text(header, "Ninguém mais está neste servidor agora.", "Muted", 2, nil, TextSize.Small)
			return
		end
		local ok = unlocked()
		for index, player in others do
			local card = ModesWidgets.AutoCard(playersHolder, index, Color.Teal)
			ModesWidgets.Text(card, TradeLogic.PlayerLabel(player), "Title", 1, Color.Ivory, TextSize.Body)
			local state = TradeLogic.InviteButton(ok, false)
			local invite: PixelComponents.ButtonHandle
			invite = PixelComponents.PixelButton(card, {
				Text = state.Text,
				Variant = if state.Enabled then "Primary" else "Ghost",
				LayoutOrder = 2,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					if not invite:IsEnabled() then
						return
					end
					Requests.Run(invite, function()
						return NetworkClient.RequestTrade(player.UserId)
					end, function(view: Types.TradeView)
						Toasts.Show("Info", `Convite enviado para {player.DisplayName}.`)
						StateController.ApplyTrade(view)
					end, nil)
				end,
			})
			PixelComponents.FitText(invite.Label, TextSize.Body, 10)
			invite:SetEnabled(state.Enabled)
		end
	end

	local function renderAll()
		if not shown then
			return
		end
		renderTrust()
		renderInvite()
		renderPlayers()
	end

	local ticker = ModesWidgets.Ticker(trove, 1, function()
		local label = inviteLabel
		local request = StateController.GetTradeRequest()
		if label ~= nil and request ~= nil then
			label.Text = TradeLogic.InviteText(
				request.Notice.FromName,
				TradeLogic.InviteSecondsLeft(request.ExpiresAt, StateController.ServerNow())
			)
		end
	end)
	trove:Add(StateController.TradeRequestChanged:Connect(function()
		if shown then
			renderInvite()
		end
	end))
	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if shown and section == "TradeUnlocked" then
			renderAll()
		end
	end))
	trove:Add(Players.PlayerAdded:Connect(function()
		if shown then
			renderPlayers()
		end
	end))
	trove:Add(Players.PlayerRemoving:Connect(function()
		if shown then
			task.defer(renderPlayers)
		end
	end))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			renderAll()
			ticker.Start()
		end,
		Hide = function()
			shown = false
			root.Visible = false
			ticker.Stop()
		end,
	}
end

return TradeLobbyView
