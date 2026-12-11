--!strict
--[[
	GuildOverviewTab.luau — Aba GERAL da guilda (Agente 5, Wave 3).

	Resumo (papel, membros, pontos), Aberta/Fechada (só o líder), doação de ouro por pontos e SAIR com
	confirmação. Todo pedido passa por Requests.Run (botão travado enquanto em voo).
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
local GuildLogic = require("./GuildLogic")
local GuildTabBase = require("./GuildTabBase")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")
local Players = game:GetService("Players")

local Color = Theme.Color
local TextSize = Theme.TextSize

local DONATION_AMOUNTS: { number } = { 1000, 10000, 100000 }

local GuildOverviewTab = {}

local function myWeeklyContribution(guild: Types.GuildView): number
	local me = Players.LocalPlayer
	for _, member in guild.Members do
		if member.UserId == me.UserId then
			return member.WeeklyContribution
		end
	end
	return 0
end

local function renderSummary(container: Frame, guild: Types.GuildView)
	local card = ModesWidgets.AutoCard(container, 1, Color.Brass)
	ModesWidgets.Text(card, `[{guild.Tag}] {guild.Name}`, "Title", 1, Color.BrassHi, TextSize.Body)
	ModesWidgets.Text(
		card,
		`Seu papel: {GuildLogic.RoleLabel(guild.MyRole)}  |  {GuildLogic.MembersText(
			guild.MemberCount,
			guild.MaxMembers
		)}  |  {GuildLogic.OnlineCount(guild.Members :: any)} online`,
		"Body",
		2,
		nil,
		TextSize.Small
	)
	ModesWidgets.Text(
		card,
		`Seus pontos: {GuildLogic.PointsText(guild.MyPoints)}  |  Doado na semana: {Format.Number(
			myWeeklyContribution(guild)
		)} Ouro`,
		"Number",
		3,
		Color.TealHi,
		TextSize.Small
	)
	ModesWidgets.Text(
		card,
		if guild.Open then "Guilda ABERTA: qualquer jogador pode entrar." else "Guilda FECHADA: só entra com convite.",
		"Muted",
		4,
		if guild.Open then Color.TealHi else Color.EmberHi,
		TextSize.Small
	)
	if GuildLogic.CanToggleOpen(guild.MyRole) then
		local toggle: PixelComponents.ButtonHandle
		toggle = PixelComponents.PixelButton(card, {
			Text = if guild.Open then "FECHAR GUILDA" else "ABRIR GUILDA",
			Variant = "Secondary",
			LayoutOrder = 5,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				Requests.Run(toggle, function()
					return NetworkClient.SetGuildOpen(not guild.Open)
				end, function(view: Types.GuildView)
					StateController.ApplyMyGuild(view)
				end, nil)
			end,
		})
		PixelComponents.FitText(toggle.Label, TextSize.Body, 10)
	end
end

local function renderDonation(container: Frame)
	local limits = GuildTabBase.Limits()
	local gold = StateController.GetProfile().Currencies.Gold
	local card = ModesWidgets.AutoCard(container, 2, Color.Teal)
	ModesWidgets.Text(card, "DOAR OURO", "Title", 1, Color.TealHi, TextSize.Body)
	ModesWidgets.Text(
		card,
		`Você tem {Format.Number(gold)} Ouro. {limits.GoldPerPoint} Ouro doados = 1 ponto de guilda (missões, loja e ranking semanal).`,
		"Muted",
		2,
		nil,
		TextSize.Small
	)
	local options = GuildLogic.ContributeOptions(DONATION_AMOUNTS, gold, limits)
	local row = ModesWidgets.Row(card, 3, ModesWidgets.ButtonHeight())
	for index, option in options do
		local button: PixelComponents.ButtonHandle
		button = ModesWidgets.SplitButton(
			row,
			#options,
			index,
			`{Format.Number(option.Gold)} = {option.Points} pts`,
			"Primary",
			function()
				Requests.Run(button, function()
					return NetworkClient.ContributeGuild(option.Gold)
				end, function(view: Types.GuildView)
					StateController.ApplyMyGuild(view)
					Toasts.Show("Success", `Doação feita: +{option.Points} pontos.`)
				end, nil)
			end
		)
		PixelComponents.FitText(button.Label, TextSize.Small, 8)
		button:SetEnabled(option.Enabled)
	end
end

local function renderLeave(container: Frame, guild: Types.GuildView)
	local card = ModesWidgets.AutoCard(container, 3, Color.Muted)
	local leave: PixelComponents.ButtonHandle
	leave = PixelComponents.PixelButton(card, {
		Text = "SAIR DA GUILDA",
		Variant = "Danger",
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			if not leave:IsEnabled() then
				return
			end
			PixelComponents.Confirm({
				Title = "Sair da guilda?",
				Body = GuildLogic.LeaveWarning(
					guild.MyRole,
					guild.MemberCount,
					GameConstants.Guild.RejoinCooldownSeconds
				),
				ConfirmText = "SAIR",
				Danger = true,
				OnConfirm = function()
					Requests.Run(leave, function()
						return NetworkClient.LeaveGuild()
					end, function()
						StateController.ApplyMyGuild(nil)
					end, nil)
				end,
			})
		end,
	})
	PixelComponents.FitText(leave.Label, TextSize.Body, 10)
end

function GuildOverviewTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	return GuildTabBase.Build(parent, trove, {
		Name = "GuildOverview",
		Section = "Currencies",
		Render = function(container: Frame, guild: Types.GuildView)
			renderSummary(container, guild)
			renderDonation(container)
			renderLeave(container, guild)
		end,
	})
end

return GuildOverviewTab
