--!strict
--[[
	GuildMissionsTab.luau — Aba MISSÕES da guilda (Agente 5, Wave 3).

	As missões da semana têm progresso agregado da guilda inteira; cada jogador resgata a sua recompensa
	uma vez por semana quando a meta é atingida. O servidor valida; a UI só mostra e pede.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Format = require("./Format")
local Lookup = require("./Lookup")
local GuildLogic = require("./GuildLogic")
local GuildTabBase = require("./GuildTabBase")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")
local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local GuildMissionsTab = {}

local function rewardText(bundle: Types.RewardBundle): string
	local parts: { string } = {}
	for _, line in Lookup.RewardLines(bundle, nil, Format.Number) do
		table.insert(parts, line.Text)
	end
	if #parts == 0 then
		return "Recompensa da guilda"
	end
	return table.concat(parts, ", ")
end

local function renderMission(container: Frame, order: number, mission: Types.GuildMissionView)
	local progress = GuildLogic.MissionProgress(mission.Progress, mission.Target)
	local state = GuildLogic.MissionButton(mission.Progress, mission.Target, mission.Claimed)
	local accent = if mission.Claimed then Color.Muted elseif progress.Complete then Color.Teal else Color.Brass
	local card = ModesWidgets.AutoCard(container, order, accent)
	ModesWidgets.Text(card, mission.Name, "Title", 1, Color.BrassHi, TextSize.Body)
	ModesWidgets.Text(card, mission.Description, "Body", 2, nil, TextSize.Small)
	local barHolder: Frame = New("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 32),
		LayoutOrder = 3,
	}, card)
	local bar = PixelComponents.AnimatedBar(barHolder, {
		Size = UDim2.fromScale(1, 1),
		Color = if progress.Complete then Color.Teal else Color.Brass,
		ShowText = true,
		Name = "MissionProgress",
	})
	bar:SetValue(progress.Fraction, true)
	bar:SetText(progress.Text)
	ModesWidgets.Text(card, `Recompensa: {rewardText(mission.Reward)}`, "Muted", 4, nil, TextSize.Small)
	local claim: PixelComponents.ButtonHandle
	claim = PixelComponents.PixelButton(card, {
		Text = state.Text,
		Variant = if state.Enabled then "Primary" else "Ghost",
		LayoutOrder = 5,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			Requests.Run(claim, function()
				return NetworkClient.ClaimGuildMission(mission.Id)
			end, function()
				GuildTabBase.Resync()
			end, function()
				GuildTabBase.Resync()
			end)
		end,
	})
	PixelComponents.FitText(claim.Label, TextSize.Body, 10)
	claim:SetEnabled(state.Enabled)
end

function GuildMissionsTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	return GuildTabBase.Build(parent, trove, {
		Name = "GuildMissions",
		Render = function(container: Frame, guild: Types.GuildView)
			local intro = ModesWidgets.AutoCard(container, 0, Color.Muted)
			ModesWidgets.Text(
				intro,
				"Missões da semana: o progresso é de toda a guilda. Doe ouro e vença o Guild Boss para avançar.",
				"Muted",
				1,
				nil,
				TextSize.Small
			)
			if #guild.Missions == 0 then
				ModesWidgets.StateBox(container, 1, "Nenhuma missão ativa nesta semana.", nil, nil)
				return
			end
			for index, mission in guild.Missions do
				renderMission(container, index, mission)
			end
		end,
	})
end

return GuildMissionsTab
