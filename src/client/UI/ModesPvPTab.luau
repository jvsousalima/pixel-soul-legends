--!strict
--[[
	ModesPvPTab.luau — Aba PVP DUELS do ModesPanel (Agente 5, Wave 2).

	Lista de oponentes vinda do servidor (jogadores reais e o simulado), Team Power, aviso de recarga ou
	limite diário (sem recompensa), vitórias do dia e botão Desafiar. O resultado chega por PvPResult e
	é mostrado num modal curto.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local Requests = require("./Requests")
local Format = require("./Format")
local ModesLogic = require("./ModesLogic")
local ModesWidgets = require("./ModesWidgets")
local TeamMath = require("./TeamMath")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local ModesPvPTab = {}

function ModesPvPTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "PvP",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "PvPScroll", Gap = 8 })

	local shown = false
	local loading = false
	local overview: Types.PvPOverview? = nil
	local unavailable: string? = nil
	local redraw: () -> () = function() end

	local function load()
		if loading then
			return
		end
		loading = true
		task.spawn(function()
			local response = NetworkClient.GetPvPOverview()
			loading = false
			if not shown then
				return
			end
			if response.Ok then
				overview = response.Data
				unavailable = nil
			else
				overview = nil
				unavailable = ModesLogic.UnavailableText(response.Error)
			end
			redraw()
		end)
	end

	redraw = function()
		ModesWidgets.Clear(list.Scroll)
		local data = overview
		if data == nil then
			if unavailable ~= nil then
				ModesWidgets.StateBox(list.Scroll, 1, unavailable, "TENTAR DE NOVO", function()
					unavailable = nil
					redraw()
					load()
				end)
			else
				ModesWidgets.StateBox(list.Scroll, 1, "Carregando duelos...", nil, nil)
			end
			return
		end
		local power = TeamMath.Summarize(StateController.GetProfile()).Power
		local head = ModesWidgets.AutoCard(list.Scroll, 1, Color.Brass)
		ModesWidgets.Text(head, "DUELOS PVP", "Title", 1, Color.BrassHi, TextSize.Body)
		ModesWidgets.Text(head, `Seu Team Power: {Format.Number(power)}`, "Number", 2, Color.TealHi, TextSize.Small)
		ModesWidgets.Text(
			head,
			ModesLogic.WinsText(data.WinsToday, data.DailyRewardedLimit),
			"Body",
			3,
			nil,
			TextSize.Small
		)
		ModesWidgets.Text(head, `Vitórias totais: {Format.Number(data.TotalWins)}`, "Muted", 4, nil, TextSize.Small)
		local opponents = ModesLogic.SortOpponents(data.Opponents, power)
		if #opponents == 0 then
			ModesWidgets.StateBox(list.Scroll, 2, "Nenhum oponente disponível agora.", "ATUALIZAR", function()
				load()
			end)
			return
		end
		for index, opponent in opponents do
			local state = ModesLogic.OpponentState(opponent, data.WinsToday, data.DailyRewardedLimit)
			local card =
				ModesWidgets.AutoCard(list.Scroll, 1 + index, if state.Rewarded then Color.Teal else Color.SurfaceHi)
			local title = if opponent.Simulated then `{opponent.Name} (simulado)` else opponent.Name
			ModesWidgets.Text(card, Format.Truncate(title, 28), "Title", 1, Color.BrassHi, TextSize.Small)
			ModesWidgets.Text(card, `Team Power: {Format.Number(opponent.TeamPower)}`, "Body", 2, nil, TextSize.Small)
			ModesWidgets.Text(
				card,
				state.Note,
				"Muted",
				3,
				if state.Rewarded then Color.TealHi else Color.EmberHi,
				TextSize.Small
			)
			local challenge: PixelComponents.ButtonHandle
			challenge = PixelComponents.PixelButton(card, {
				Text = "DESAFIAR",
				Variant = if state.Rewarded then "Primary" else "Secondary",
				LayoutOrder = 4,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					Requests.Run(challenge, function()
						StateController.ExpectModeBattle()
						return NetworkClient.ChallengePvP(opponent.UserId)
					end, function(packet: Types.BattleStartPacket)
						StateController.AdoptBattle(packet)
						PanelManager.CloseAll()
					end, function()
						load()
					end)
				end,
			})
		end
	end

	-- Placar do dia mudou depois de um duelo: atualiza a lista ao voltar.
	trove:Add(StateController.PvPResultReceived:Connect(function()
		if shown then
			task.delay(1, function()
				if shown then
					load()
				end
			end)
		end
	end))
	trove:Add(StateController.SectionChanged:Connect(function(section: Types.ProfileSection)
		if shown and (section == "Team" or section == "Inventory") then
			redraw()
		end
	end))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			redraw()
			load()
		end,
		Hide = function()
			shown = false
			root.Visible = false
		end,
	}
end

return ModesPvPTab
