--!strict
--[[
	GuildMembersTab.luau — Aba MEMBROS da guilda (Agente 5, Wave 3).

	Lista ordenada (líder, oficiais, membros; online primeiro) com contribuição semanal e as ações que o
	papel permite (promover/rebaixar só o líder; expulsar conforme permissão). Líder e oficiais também veem
	o convite por UserId e a lista de jogadores do servidor. O campo de texto fica na parte estática: nunca é
	recriado por uma atualização da guilda.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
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
local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local MAX_LISTED_PLAYERS = 12

local GuildMembersTab = {}

local function inviteTo(button: PixelComponents.ButtonHandle, userId: number, onDone: (() -> ())?)
	Requests.Run(button, function()
		return NetworkClient.InviteToGuild(userId)
	end, function()
		Toasts.Show("Success", "Convite enviado.")
		if onDone ~= nil then
			onDone()
		end
	end, nil)
end

-- Card de convite: campo de UserId + jogadores presentes no servidor.
local function buildInvite(scroll: ScrollingFrame, trove: Trove.Trove): (guild: Types.GuildView) -> ()
	local card = ModesWidgets.AutoCard(scroll, 1, Color.Teal)
	ModesWidgets.Text(card, "CONVIDAR", "Title", 1, Color.TealHi, TextSize.Body)
	local inputRow = ModesWidgets.Row(card, 2, ModesWidgets.ButtonHeight())
	local inputFrame = PixelComponents.PixelFrame(inputRow, {
		Style = "Inset",
		Size = UDim2.new(0.55, -4, 1, 0),
	})
	local box: TextBox = New("TextBox", {
		Name = "InviteUserId",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		PlaceholderText = "UserId do jogador",
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = TextSize.Body,
		MaxVisibleGraphemes = 16,
		SelectionImageObject = Theme.SelectionImage(),
	}, inputFrame.Content)
	Theme.Tagged(box, Theme.Tag.Input)
	local send: PixelComponents.ButtonHandle
	send = PixelComponents.PixelButton(inputRow, {
		Text = "CONVIDAR",
		Variant = "Primary",
		LayoutOrder = 2,
		Size = UDim2.new(0.45, -4, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			local userId = GuildLogic.ParseUserId(box.Text)
			if userId == nil then
				Toasts.Show("Warning", "Digite um UserId válido (só números).")
				return
			end
			inviteTo(send, userId, function()
				box.Text = ""
			end)
		end,
	})
	PixelComponents.FitText(send.Label, TextSize.Body, 10)
	ModesWidgets.Text(card, "Jogadores neste servidor:", "Muted", 3, nil, TextSize.Small)
	local listHolder: Frame = New("Frame", {
		Name = "ServerPlayers",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 4,
	}, card)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, listHolder)

	local lastGuild: Types.GuildView? = nil
	local function rebuildPlayers()
		ModesWidgets.Clear(listHolder)
		local guild = lastGuild
		if guild == nil or not card.Visible then
			return
		end
		local present: { GuildLogic.PlayerInput } = {}
		for _, player in Players:GetPlayers() do
			table.insert(present, { UserId = player.UserId, Name = player.DisplayName })
		end
		local invitable = GuildLogic.InvitablePlayers(present, guild.Members :: any, Players.LocalPlayer.UserId)
		if #invitable == 0 then
			ModesWidgets.Text(listHolder, "Ninguém mais por aqui para convidar.", "Muted", 1, nil, TextSize.Small)
			return
		end
		for index, player in invitable do
			if index > MAX_LISTED_PLAYERS then
				break
			end
			local button: PixelComponents.ButtonHandle
			button = PixelComponents.PixelButton(listHolder, {
				Text = Format.Truncate(player.Name, 22),
				Variant = "Ghost",
				LayoutOrder = index,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					inviteTo(button, player.UserId, nil)
				end,
			})
			PixelComponents.FitText(button.Label, TextSize.Body, 10)
		end
	end
	trove:Add(Players.PlayerAdded:Connect(rebuildPlayers))
	trove:Add(Players.PlayerRemoving:Connect(function()
		task.defer(rebuildPlayers)
	end))

	return function(guild: Types.GuildView)
		lastGuild = guild
		card.Visible = GuildLogic.CanInvite(guild.MyRole)
		rebuildPlayers()
	end
end

local function memberAccent(role: string): Color3
	if role == "Leader" then
		return Color.BrassHi
	elseif role == "Officer" then
		return Color.Teal
	end
	return Color.Muted
end

local function renderMember(
	container: Frame,
	order: number,
	guild: Types.GuildView,
	member: GuildLogic.MemberInput,
	officers: number
)
	local me = Players.LocalPlayer
	local perms =
		GuildLogic.MemberPermissions(guild.MyRole, me.UserId, member, officers, GuildTabBase.Limits().MaxOfficers)
	local card = ModesWidgets.AutoCard(container, order, memberAccent(member.Role))
	local suffix = if member.UserId == me.UserId then " (você)" else ""
	ModesWidgets.Text(
		card,
		`{GuildLogic.RoleLabel(member.Role)}: {member.Name}{suffix}`,
		"Title",
		1,
		if member.Online then Color.Ivory else Color.Muted,
		TextSize.Body
	)
	ModesWidgets.Text(
		card,
		`{if member.Online then "Online" else "Offline"}  |  Doou na semana: {Format.Number(member.WeeklyContribution)} Ouro`,
		"Muted",
		2,
		if member.Online then Color.TealHi else nil,
		TextSize.Small
	)
	local count = 0
	if perms.CanPromote then
		count += 1
	end
	if perms.CanDemote then
		count += 1
	end
	if perms.CanKick then
		count += 1
	end
	if count == 0 and perms.Reason == "" then
		return
	end
	if perms.Reason ~= "" then
		ModesWidgets.Text(card, perms.Reason, "Muted", 3, Color.EmberHi, TextSize.Small)
	end
	if count == 0 then
		return
	end
	local row = ModesWidgets.Row(card, 4, ModesWidgets.ButtonHeight())
	local slot = 0
	local function setRole(button: PixelComponents.ButtonHandle, role: Types.GuildRole)
		Requests.Run(button, function()
			return NetworkClient.SetGuildRole(member.UserId, role)
		end, function(view: Types.GuildView)
			StateController.ApplyMyGuild(view)
		end, nil)
	end
	if perms.CanPromote then
		slot += 1
		local button: PixelComponents.ButtonHandle
		button = ModesWidgets.SplitButton(row, count, slot, "PROMOVER", "Primary", function()
			setRole(button, "Officer")
		end)
		PixelComponents.FitText(button.Label, TextSize.Body, 10)
	end
	if perms.CanDemote then
		slot += 1
		local button: PixelComponents.ButtonHandle
		button = ModesWidgets.SplitButton(row, count, slot, "REBAIXAR", "Secondary", function()
			setRole(button, "Member")
		end)
		PixelComponents.FitText(button.Label, TextSize.Body, 10)
	end
	if perms.CanKick then
		slot += 1
		local button: PixelComponents.ButtonHandle
		button = ModesWidgets.SplitButton(row, count, slot, "EXPULSAR", "Danger", function()
			if not button:IsEnabled() then
				return
			end
			PixelComponents.Confirm({
				Title = "Expulsar membro?",
				Body = `{member.Name} sai da guilda e só poderá voltar com novo convite ou se ela estiver aberta.`,
				ConfirmText = "EXPULSAR",
				Danger = true,
				OnConfirm = function()
					Requests.Run(button, function()
						return NetworkClient.KickGuildMember(member.UserId)
					end, function(view: Types.GuildView)
						StateController.ApplyMyGuild(view)
					end, nil)
				end,
			})
		end)
		PixelComponents.FitText(button.Label, TextSize.Body, 10)
	end
end

function GuildMembersTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	return GuildTabBase.Build(parent, trove, {
		Name = "GuildMembers",
		BuildStatic = buildInvite,
		Render = function(container: Frame, guild: Types.GuildView)
			local members = GuildLogic.SortMembers(guild.Members :: any)
			local officers = GuildLogic.CountOfficers(members)
			for index, member in members do
				renderMember(container, index, guild, member, officers)
			end
		end,
	})
end

return GuildMembersTab
