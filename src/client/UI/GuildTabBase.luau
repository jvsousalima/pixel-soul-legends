--!strict
--[[
	GuildTabBase.luau — Esqueleto comum das abas da guilda (Agente 5, Wave 3).

	Cada aba tem uma área rolável com (a) uma parte ESTÁTICA opcional, construída uma vez (campos de texto
	nunca são destruídos por uma atualização) e (b) um contêiner DINÂMICO apagado e redesenhado a cada
	GuildUpdate (ou mudança da seção de perfil escolhida) enquanto a aba está visível.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local GuildLogic = require("./GuildLogic")
local ModesWidgets = require("./ModesWidgets")

local New = PixelComponents.New

export type TabConfig = {
	Name: string,
	-- Construído uma vez; devolve a função que a aba chama a cada redesenho (ou nil).
	BuildStatic: ((scroll: ScrollingFrame, trove: Trove.Trove) -> ((guild: Types.GuildView) -> ())?)?,
	Render: (container: Frame, guild: Types.GuildView) -> (),
	Section: string?, -- seção do perfil que também força redesenho (ex.: "Currencies")
}

local GuildTabBase = {}

function GuildTabBase.Limits(): GuildLogic.Limits
	local guild = GameConstants.Guild
	return {
		NameMin = guild.NameMinLength,
		NameMax = guild.NameMaxLength,
		TagMin = guild.TagMinLength,
		TagMax = guild.TagMaxLength,
		MaxOfficers = guild.MaxOfficers,
		GoldPerPoint = guild.ContributionGoldPerPoint,
		MinContribution = guild.ContributionGoldPerPoint,
		MaxContribution = guild.MaxContributionGoldPerRequest,
	}
end

-- Busca o estado completo no servidor (depois de um resgate, por exemplo).
function GuildTabBase.Resync()
	task.spawn(function()
		local response = NetworkClient.GetGuild()
		if response.Ok then
			StateController.ApplyMyGuild(response.Data.MyGuild)
			StateController.SetGuildInvites(response.Data.PendingInvites)
		end
	end)
end

function GuildTabBase.Build(parent: GuiObject, trove: Trove.Trove, config: TabConfig): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = config.Name,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = config.Name .. "Scroll", Gap = 8 })
	local buildStatic = config.BuildStatic
	local updateStatic: ((guild: Types.GuildView) -> ())? = nil
	if buildStatic ~= nil then
		updateStatic = buildStatic(list.Scroll, trove)
	end
	local container: Frame = New("Frame", {
		Name = "Dynamic",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 100,
	}, list.Scroll)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, container)

	local shown = false
	local function redraw()
		if not shown then
			return
		end
		local guild = StateController.GetMyGuild()
		if guild == nil then
			return
		end
		local update = updateStatic
		if update ~= nil then
			update(guild)
		end
		ModesWidgets.Clear(container)
		config.Render(container, guild)
	end

	trove:Add(StateController.GuildChanged:Connect(redraw))
	local section = config.Section
	if section ~= nil then
		trove:Add(StateController.SectionChanged:Connect(function(changed: string)
			if changed == section then
				redraw()
			end
		end))
	end

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			redraw()
		end,
		Hide = function()
			shown = false
			root.Visible = false
		end,
	}
end

return GuildTabBase
