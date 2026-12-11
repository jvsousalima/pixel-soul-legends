--!strict
--[[
	ModesWorldBossTab.luau — Aba BOSS (World Boss global) do ModesPanel (Agente 5, Wave 2).

	HP global, timer do ciclo (relógio do servidor), dano meu, tier, participar e resgatar recompensa.
	Quando Synced = false o painel avisa que o chefe é local ("sem sincronização global"). Atualiza por
	Request ao abrir e por evento WorldBossUpdate; o timer corre localmente a cada segundo.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local Requests = require("./Requests")
local Format = require("./Format")
local ModesLogic = require("./ModesLogic")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local ModesWorldBossTab = {}

local function tierInputs(): { ModesLogic.TierInput }
	local tiers: { ModesLogic.TierInput } = {}
	for _, tier in GameConstants.WorldBoss.Tiers do
		table.insert(tiers, { Name = tier.Name, MinDamage = tier.MinDamage })
	end
	return tiers
end

function ModesWorldBossTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "WorldBoss",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "WorldBossScroll", Gap = 8 })

	local shown = false
	local loading = false
	local view: Types.WorldBossView? = nil
	local unavailable: string? = nil
	local timerLabel: TextLabel? = nil
	local redraw: () -> () = function() end

	local function load()
		if loading then
			return
		end
		loading = true
		task.spawn(function()
			local response = NetworkClient.GetWorldBossState()
			loading = false
			if not shown then
				return
			end
			if response.Ok then
				view = response.Data
				unavailable = nil
			else
				view = nil
				unavailable = ModesLogic.UnavailableText(response.Error)
			end
			redraw()
		end)
	end

	redraw = function()
		ModesWidgets.Clear(list.Scroll)
		timerLabel = nil
		local data = view
		if data == nil then
			if unavailable ~= nil then
				ModesWidgets.StateBox(list.Scroll, 1, unavailable, "TENTAR DE NOVO", function()
					unavailable = nil
					redraw()
					load()
				end)
			else
				ModesWidgets.StateBox(list.Scroll, 1, "Carregando World Boss...", nil, nil)
			end
			return
		end
		local now = StateController.ServerNow()
		local card = ModesWidgets.AutoCard(list.Scroll, 1, if data.Active then Color.Ember else Color.Muted)
		ModesWidgets.Text(
			card,
			if data.BossName ~= "" then data.BossName else "WORLD BOSS",
			"Title",
			1,
			Color.EmberHi,
			TextSize.Body
		)
		timerLabel = ModesWidgets.Text(
			card,
			ModesLogic.WorldBossTimer(data, now).Text,
			"Number",
			2,
			Color.BrassHi,
			TextSize.Small
		)
		local barHolder: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 32),
			LayoutOrder = 3,
		}, card)
		local bar = PixelComponents.AnimatedBar(barHolder, {
			Size = UDim2.fromScale(1, 1),
			Color = Color.Ember,
			ShowText = true,
			Name = "WorldBossHp",
		})
		bar:SetValue(ModesLogic.WorldBossHpFraction(data), true)
		bar:SetText(ModesLogic.WorldBossHpText(data))
		local note = ModesLogic.SyncNote(data)
		if note ~= "" then
			ModesWidgets.Text(card, note, "Muted", 4, Color.EmberHi, TextSize.Small)
		end

		local mine = ModesWidgets.AutoCard(list.Scroll, 2, Color.Teal)
		ModesWidgets.Text(
			mine,
			`Seu dano no ciclo: {Format.Number(data.MyDamage)}`,
			"Number",
			1,
			Color.TealHi,
			TextSize.Small
		)
		ModesWidgets.Text(mine, `Tier atual: {ModesLogic.TierLabel(data.Tier)}`, "Body", 2, nil, TextSize.Small)
		local nextTier = ModesLogic.NextTier(data.MyDamage, tierInputs())
		if nextTier.Name ~= "" then
			ModesWidgets.Text(
				mine,
				`Próximo: {ModesLogic.TierLabel(nextTier.Name)} - faltam {Format.Number(nextTier.Needed)} de dano`,
				"Muted",
				3,
				nil,
				TextSize.Small
			)
		else
			ModesWidgets.Text(mine, "Você atingiu o tier máximo!", "Muted", 3, Color.BrassHi, TextSize.Small)
		end

		local actions = ModesWidgets.AutoCard(list.Scroll, 3, Color.Brass)
		local joinState = ModesLogic.JoinWorldBossState(data)
		local join: PixelComponents.ButtonHandle
		join = PixelComponents.PixelButton(actions, {
			Text = joinState.Text,
			Variant = "Primary",
			LayoutOrder = 1,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				Requests.Run(join, function()
					StateController.ExpectModeBattle()
					return NetworkClient.JoinWorldBoss()
				end, function(packet: Types.BattleStartPacket)
					StateController.AdoptBattle(packet)
					PanelManager.CloseAll()
				end, function()
					load()
				end)
			end,
		})
		join:SetEnabled(joinState.CanJoin)
		local claim: PixelComponents.ButtonHandle
		claim = PixelComponents.PixelButton(actions, {
			Text = "RESGATAR RECOMPENSA",
			Variant = "Secondary",
			LayoutOrder = 2,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				Requests.Run(claim, function()
					return NetworkClient.ClaimWorldBossReward()
				end, function()
					load()
				end, function()
					load()
				end)
			end,
		})
		PixelComponents.FitText(claim.Label, TextSize.Body, 10)
		claim:SetEnabled(data.CanClaim)
		if not data.CanClaim then
			ModesWidgets.Text(
				actions,
				"A recompensa fica disponível quando o ciclo termina e você atingiu um tier.",
				"Muted",
				3,
				nil,
				TextSize.Small
			)
		end
	end

	local ticker = ModesWidgets.Ticker(trove, 1, function()
		local data = view
		local label = timerLabel
		if data == nil or label == nil then
			return
		end
		local timer = ModesLogic.WorldBossTimer(data, StateController.ServerNow())
		label.Text = timer.Text
		-- O ciclo virou (acabou o ativo ou começou o próximo): busca o estado novo uma vez.
		if timer.Mode == "Unknown" or (timer.Mode == "Active") ~= data.Active then
			load()
		end
	end)

	trove:Add(StateController.WorldBossChanged:Connect(function(update: Types.WorldBossView)
		if not shown then
			return
		end
		view = update
		unavailable = nil
		redraw()
	end))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			view = StateController.GetWorldBoss() or view
			redraw()
			load()
			ticker.Start()
		end,
		Hide = function()
			shown = false
			root.Visible = false
			ticker.Stop()
		end,
	}
end

return ModesWorldBossTab
