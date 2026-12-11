--!strict
--[[
	TradeSessionView.luau — Tela da troca dupla ativa (Agente 5, Wave 4).

	Minha oferta | oferta do outro, campo de Fragmentos, CONFIRMAR/DESCONFIRMAR, contagem de 5 s
	(CountdownEndsAt), alerta de disparidade e a grade "SEUS ITENS" (bloqueados apagados, com o motivo).
	A oferta é editada localmente e enviada ao servidor em série (um SetTradeOffer por vez, o último estado
	vence); a resposta/evento TradeUpdate é sempre a verdade e substitui o estado local quando nada está em voo.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local Format = require("./Format")
local TradeLogic = require("./TradeLogic")
local TradeData = require("./TradeData")
local TradeField = require("./TradeField")
local TradeItemRow = require("./TradeItemRow")
local TradeInventoryGrid = require("./TradeInventoryGrid")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local TradeSessionView = {}

function TradeSessionView.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "TradeSession",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "TradeSessionScroll", Gap = 8 })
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
	local statusHolder = holder("Status", 1)
	local offersHolder = holder("Offers", 2)
	local actionsHolder = holder("Actions", 4)

	local shown = false
	local localUids: { string } = {}
	local localKinds: { [string]: string } = {}
	local localShards = 0
	local inflight = false
	local dirty = false
	local countdownLabel: TextLabel? = nil
	local myItems: { TradeLogic.Item } = {}
	local myByUid: { [string]: TradeLogic.Item } = {}
	local currentTradeId = ""

	local function currentTrade(): Types.TradeView?
		return StateController.GetTrade()
	end

	local function refreshMyItems()
		local session = StateController.GetSession()
		local context = TradeData.Context(StateController.ServerNow(), session)
		myItems = TradeData.Collect(StateController.GetProfile(), context)
		myByUid = {}
		for _, item in myItems do
			myByUid[item.Uid] = item
		end
	end

	-- Campo de Fragmentos (estático: nunca recriado por uma atualização).
	local shardsCard = ModesWidgets.AutoCard(list.Scroll, 3, Color.Brass)
	ModesWidgets.Text(shardsCard, "FRAGMENTOS NA OFERTA", "Title", 1, Color.BrassHi, TextSize.Small)
	local shardsBox = TradeField.Build(shardsCard, 2, "0", 12)
	local shardsHint = ModesWidgets.Text(shardsCard, "", "Muted", 3, nil, TextSize.Small)

	local redraw: () -> ()
	local grid: TradeInventoryGrid.Handle

	local function setShardsText(value: number)
		if not shardsBox:IsFocused() then
			shardsBox.Text = if value > 0 then tostring(value) else ""
		end
	end

	local function updateShardsHint()
		local have = StateController.GetProfile().Currencies.MarketShards
		local parsed = TradeLogic.ParseShards(shardsBox.Text, have)
		shardsHint.Text = if parsed.Ok then `Você tem {Format.Number(have)} Fragmentos.` else parsed.Message
		shardsHint.TextColor3 = if parsed.Ok then Color.Muted else Color.EmberHi
	end

	-- Substitui o estado local pelo do servidor quando nada está em voo.
	local function syncFromTrade(view: Types.TradeView)
		if inflight or dirty then
			return
		end
		localUids = {}
		localKinds = {}
		for _, item in view.Mine.Items do
			table.insert(localUids, item.Uid)
			localKinds[item.Uid] = item.Kind
		end
		localShards = view.Mine.MarketShards
		setShardsText(localShards)
	end

	local function sendOffer()
		if inflight then
			dirty = true
			return
		end
		inflight = true
		task.spawn(function()
			repeat
				dirty = false
				local view = currentTrade()
				if view == nil then
					break
				end
				local refs: { Types.ItemRef } = {}
				for _, uid in localUids do
					local kind = localKinds[uid]
					if kind ~= nil then
						table.insert(refs, { Kind = kind :: Types.TradeItemKind, Uid = uid })
					end
				end
				local response = NetworkClient.SetTradeOffer(view.TradeId, refs, localShards)
				if response.Ok then
					StateController.ApplyTrade(response.Data)
				else
					Toasts.Failure(response)
					dirty = false
					inflight = false
					local latest = currentTrade()
					if latest ~= nil then
						syncFromTrade(latest)
					end
					break
				end
			until not dirty
			inflight = false
			if shown then
				redraw()
			end
		end)
	end

	local function offeredSet(): { [string]: boolean }
		local set: { [string]: boolean } = {}
		for _, uid in localUids do
			set[uid] = true
		end
		return set
	end

	local function onTap(item: TradeLogic.Item)
		local view = currentTrade()
		if view == nil then
			return
		end
		if not TradeLogic.CanEditOffer(view.State) then
			Toasts.Show("Info", "A troca não aceita mudanças agora.")
			return
		end
		local set = offeredSet()
		local tap = TradeLogic.TapItem(item, set[item.Uid] == true, #localUids, GameConstants.Trade.MaxItemsPerSide)
		if tap.Action == "Remove" then
			local index = table.find(localUids, item.Uid)
			if index ~= nil then
				table.remove(localUids, index)
			end
		elseif tap.Action == "Add" then
			table.insert(localUids, item.Uid)
			localKinds[item.Uid] = item.Kind
		else
			Toasts.Show("Warning", tap.Message)
			return
		end
		redraw()
		sendOffer()
	end

	local function sideCard(
		container: Instance,
		order: number,
		title: string,
		confirmed: boolean,
		items: { TradeLogic.Item },
		shards: number,
		editable: boolean,
		width: UDim2
	)
		local card = ModesWidgets.AutoCard(container, order, if confirmed then Color.Teal else Color.Muted)
		card.Size = width
		ModesWidgets.Text(card, title, "Title", 1, Color.BrassHi, TextSize.Small)
		ModesWidgets.Text(
			card,
			TradeLogic.SideStatus(confirmed),
			"Number",
			2,
			if confirmed then Color.TealHi else Color.Muted,
			TextSize.Small
		)
		ModesWidgets.Text(card, TradeLogic.SideSummary(#items, shards), "Body", 3, nil, TextSize.Small)
		ModesWidgets.Text(
			card,
			TradeLogic.OfferCountText(#items, GameConstants.Trade.MaxItemsPerSide),
			"Muted",
			4,
			nil,
			TextSize.Small
		)
		for index, item in items do
			TradeItemRow.Build(card, item, {
				Order = 10 + index,
				OnClick = if editable
					then function()
						onTap(item)
					end
					else nil,
				Badge = if editable then "Toque para remover" else nil,
			})
		end
	end

	redraw = function()
		if not shown then
			return
		end
		local view = currentTrade()
		if view == nil then
			return
		end
		refreshMyItems()
		ModesWidgets.Clear(statusHolder)
		ModesWidgets.Clear(offersHolder)
		ModesWidgets.Clear(actionsHolder)
		local now = StateController.ServerNow()
		local editable = TradeLogic.CanEditOffer(view.State)

		-- Visão lógica: minha oferta usa o estado local (instantâneo); a do outro vem do servidor.
		local mineItems: { TradeLogic.Item } = {}
		for _, uid in localUids do
			local item = myByUid[uid]
			if item ~= nil then
				table.insert(mineItems, item)
			end
		end
		local theirItems = TradeData.FromViews(view.Theirs.Items)
		local input: TradeLogic.TradeInput = {
			State = view.State,
			Mine = {
				UserId = view.Mine.UserId,
				Name = view.Mine.Name,
				Items = mineItems,
				MarketShards = localShards,
				Confirmed = view.Mine.Confirmed,
			},
			Theirs = {
				UserId = view.Theirs.UserId,
				Name = view.Theirs.Name,
				Items = theirItems,
				MarketShards = view.Theirs.MarketShards,
				Confirmed = view.Theirs.Confirmed,
			},
			CountdownEndsAt = view.CountdownEndsAt,
			DisparityWarning = view.DisparityWarning,
			CancelReason = view.CancelReason,
		}

		-- Status.
		local accent = if view.State == "Done"
			then Color.Teal
			elseif view.State == "Cancelled" then Color.Ember
			elseif view.State == "Countdown" then Color.Brass
			else Color.Muted
		local statusCard = ModesWidgets.AutoCard(statusHolder, 1, accent)
		ModesWidgets.Text(statusCard, `TROCA COM {view.Theirs.Name}`, "Title", 1, Color.BrassHi, TextSize.Body)
		ModesWidgets.Text(statusCard, TradeLogic.StatusText(input, now), "Body", 2, nil, TextSize.Small)
		countdownLabel = nil
		if view.State == "Countdown" then
			countdownLabel = ModesWidgets.Text(
				statusCard,
				`{TradeLogic.CountdownSeconds(view.CountdownEndsAt, now)}`,
				"Number",
				3,
				Color.BrassHi,
				TextSize.Display
			)
		end
		if view.DisparityWarning and TradeLogic.IsActive(view.State) then
			local warning = ModesWidgets.AutoCard(statusHolder, 2, Color.Ember)
			ModesWidgets.Text(warning, "ALERTA DE DISPARIDADE", "Title", 1, Color.EmberHi, TextSize.Body)
			ModesWidgets.Text(warning, TradeLogic.DisparityText(), "Body", 2, nil, TextSize.Small)
		end

		-- Ofertas lado a lado (PC) ou empilhadas (celular).
		local compact = Viewport.IsCompact()
		local wrapper: Frame = New("Frame", {
			Name = "Sides",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
		}, offersHolder)
		New("UIListLayout", {
			FillDirection = if compact then Enum.FillDirection.Vertical else Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Top,
		}, wrapper)
		local width = if compact then UDim2.fromScale(1, 0) else UDim2.new(0.5, -4, 0, 0)
		sideCard(wrapper, 1, "SUA OFERTA", input.Mine.Confirmed, mineItems, localShards, editable, width)
		sideCard(
			wrapper,
			2,
			`OFERTA DE {string.upper(view.Theirs.Name)}`,
			input.Theirs.Confirmed,
			theirItems,
			view.Theirs.MarketShards,
			false,
			width
		)

		shardsCard.Visible = editable
		updateShardsHint()

		-- Ações.
		local actionCard = ModesWidgets.AutoCard(actionsHolder, 1, Color.Brass)
		local row = ModesWidgets.Row(actionCard, 1, ModesWidgets.ButtonHeight())
		if TradeLogic.IsFinished(view.State) then
			local close: PixelComponents.ButtonHandle
			close = PixelComponents.PixelButton(row, {
				Text = "FECHAR",
				Variant = "Primary",
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					StateController.ApplyTrade(nil)
				end,
			})
			PixelComponents.FitText(close.Label, TextSize.Body, 10)
		else
			local state = TradeLogic.ConfirmButton(input)
			local confirm: PixelComponents.ButtonHandle
			confirm = ModesWidgets.SplitButton(row, 2, 1, state.Text, state.Variant :: any, function()
				if not confirm:IsEnabled() then
					return
				end
				if inflight or dirty then
					Toasts.Show("Info", "Aguarde: enviando sua oferta.")
					return
				end
				local latest = currentTrade()
				if latest == nil then
					return
				end
				Requests.Run(confirm, function()
					return NetworkClient.ConfirmTrade(latest.TradeId, not latest.Mine.Confirmed)
				end, function(updated: Types.TradeView)
					StateController.ApplyTrade(updated)
				end, nil)
			end)
			PixelComponents.FitText(confirm.Label, TextSize.Body, 10)
			confirm:SetEnabled(state.Enabled)
			local cancel: PixelComponents.ButtonHandle
			cancel = ModesWidgets.SplitButton(row, 2, 2, "CANCELAR TROCA", "Danger", function()
				local latest = currentTrade()
				if latest == nil then
					return
				end
				Requests.Run(cancel, function()
					return NetworkClient.CancelTrade(latest.TradeId)
				end, function()
					StateController.ApplyTrade(nil)
				end, nil)
			end)
			PixelComponents.FitText(cancel.Label, TextSize.Body, 10)
		end
		grid.Root.Visible = editable
		if editable then
			grid.Refresh()
		end
	end

	grid = TradeInventoryGrid.Build(list.Scroll, trove, {
		Name = "TradeInventory",
		Title = "SEUS ITENS",
		Order = 5,
		GetItems = function()
			return myItems
		end,
		IsMarked = function(item: TradeLogic.Item): boolean
			return table.find(localUids, item.Uid) ~= nil
		end,
		MarkedBadge = "NA OFERTA",
		OnTap = onTap,
		EmptyText = "Você não tem itens.",
	})

	trove:Add(shardsBox:GetPropertyChangedSignal("Text"):Connect(updateShardsHint))
	trove:Add(shardsBox.FocusLost:Connect(function()
		local have = StateController.GetProfile().Currencies.MarketShards
		local parsed = TradeLogic.ParseShards(shardsBox.Text, have)
		if not parsed.Ok then
			Toasts.Show("Warning", parsed.Message)
			shardsBox.Text = if localShards > 0 then tostring(localShards) else ""
			return
		end
		if parsed.Value ~= localShards then
			localShards = parsed.Value
			redraw()
			sendOffer()
		end
	end))
	trove:Add(StateController.TradeChanged:Connect(function(view: Types.TradeView?)
		if view == nil then
			currentTradeId = ""
			return
		end
		if view.TradeId ~= currentTradeId then
			currentTradeId = view.TradeId
			inflight = false
			dirty = false
		end
		syncFromTrade(view)
		redraw()
	end))
	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if shown and (section == "Inventory" or section == "Team" or section == "Currencies") then
			redraw()
		end
	end))

	local ticker = ModesWidgets.Ticker(trove, 0.25, function()
		local view = currentTrade()
		if view == nil or view.State ~= "Countdown" then
			return
		end
		local seconds = TradeLogic.CountdownSeconds(view.CountdownEndsAt, StateController.ServerNow())
		local label = countdownLabel
		if label ~= nil then
			label.Text = `{seconds}`
		end
	end)

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			local view = currentTrade()
			if view ~= nil then
				currentTradeId = view.TradeId
				syncFromTrade(view)
			end
			redraw()
			ticker.Start()
		end,
		Hide = function()
			shown = false
			root.Visible = false
			ticker.Stop()
		end,
	}
end

return TradeSessionView
