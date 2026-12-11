--!strict
--[[
	ModesInfiniteTab.luau — Aba INFINITO do ModesPanel (Agente 5, Wave 2).

	Recorde, checkpoint e os dois modos de início (do começo ou do checkpoint). O servidor guarda o
	progresso; a UI só pede e apresenta. Sem servidor: "indisponível" com nova tentativa.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local Requests = require("./Requests")
local ModesLogic = require("./ModesLogic")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local ModesInfiniteTab = {}

function ModesInfiniteTab.Build(parent: GuiObject, _trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "Infinite",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "InfiniteScroll", Gap = 8 })

	local shown = false
	local loading = false
	local overview: Types.InfiniteOverview? = nil
	local unavailable: string? = nil
	local redraw: () -> () = function() end

	local function load()
		if loading then
			return
		end
		loading = true
		task.spawn(function()
			local response = NetworkClient.GetInfiniteOverview()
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

	local function start(button: PixelComponents.ButtonHandle, fromCheckpoint: boolean)
		Requests.Run(button, function()
			StateController.ExpectModeBattle()
			return NetworkClient.StartInfinite(fromCheckpoint)
		end, function(packet: Types.BattleStartPacket)
			StateController.AdoptBattle(packet)
			PanelManager.CloseAll()
		end, nil)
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
				ModesWidgets.StateBox(list.Scroll, 1, "Carregando modo Infinito...", nil, nil)
			end
			return
		end
		local state = ModesLogic.InfiniteState(data)
		local info = ModesWidgets.AutoCard(list.Scroll, 1, Color.Brass)
		ModesWidgets.Text(info, "MODO INFINITO", "Title", 1, Color.BrassHi, TextSize.Body)
		ModesWidgets.Text(
			info,
			"Ondas sem fim, cada uma mais forte que a anterior. A cada checkpoint você ganha Fragmentos e uma chance de Crest. Chefes aparecem a cada 10 ondas.",
			"Body",
			2,
			nil,
			TextSize.Small
		)
		ModesWidgets.Text(info, state.BestText, "Number", 3, Color.TealHi, TextSize.Small)
		ModesWidgets.Text(info, state.NextCheckpointText, "Muted", 4, nil, TextSize.Small)

		local actions = ModesWidgets.AutoCard(list.Scroll, 2, Color.Teal)
		local fromStart: PixelComponents.ButtonHandle
		fromStart = PixelComponents.PixelButton(actions, {
			Text = state.StartText,
			Variant = "Primary",
			LayoutOrder = 1,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				start(fromStart, false)
			end,
		})
		PixelComponents.FitText(fromStart.Label, TextSize.Body, 10)
		local fromCheckpoint: PixelComponents.ButtonHandle
		fromCheckpoint = PixelComponents.PixelButton(actions, {
			Text = state.CheckpointText,
			Variant = "Secondary",
			LayoutOrder = 2,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				start(fromCheckpoint, true)
			end,
		})
		PixelComponents.FitText(fromCheckpoint.Label, TextSize.Body, 10)
		fromCheckpoint:SetEnabled(state.CanCheckpoint)
	end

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

return ModesInfiniteTab
