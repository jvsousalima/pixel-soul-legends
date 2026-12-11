--!strict
--[[
	GuildJoinView.luau — Estado "Criar ou Buscar Guilda" (Agente 5, Wave 3).

	Convites pendentes (ACEITAR/RECUSAR), criar guilda (nome e tag validados localmente, custo verde/vermelho
	conforme o ouro, aviso de filtro de texto) e busca por nome/tag com sugestões abertas (ENTRAR). Os
	campos de texto ficam na parte estática: nunca são recriados por uma atualização.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local GuildLogic = require("./GuildLogic")
local GuildTabBase = require("./GuildTabBase")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

export type JoinViewHandle = {
	Root: Frame,
	Show: () -> (),
	Hide: () -> (),
	SetData: (createCost: number, suggestions: { Types.GuildSummary }) -> (),
}

local GuildJoinView = {}

local function textField(parent: Instance, order: number, placeholder: string, maxGraphemes: number): TextBox
	local holder: Frame = New("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		LayoutOrder = order,
	}, parent)
	local frame = PixelComponents.PixelFrame(holder, {
		Style = "Inset",
		Size = UDim2.fromScale(1, 1),
	})
	local box: TextBox = New("TextBox", {
		Name = "Field",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		PlaceholderText = placeholder,
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = TextSize.Body,
		MaxVisibleGraphemes = maxGraphemes,
		SelectionImageObject = Theme.SelectionImage(),
	}, frame.Content)
	Theme.Tagged(box, Theme.Tag.Input)
	return box
end

local function buildCreateCard(scroll: ScrollingFrame, trove: Trove.Trove, getCost: () -> number)
	local limits = GuildTabBase.Limits()
	local card = ModesWidgets.AutoCard(scroll, 2, Color.Brass)
	ModesWidgets.Text(card, "CRIAR GUILDA", "Title", 1, Color.BrassHi, TextSize.Body)
	local nameBox = textField(card, 2, `Nome ({limits.NameMin}-{limits.NameMax} letras ou números)`, limits.NameMax)
	local tagBox = textField(card, 3, `Tag ({limits.TagMin}-{limits.TagMax} letras ou números)`, limits.TagMax)
	local hint = ModesWidgets.Text(card, "", "Muted", 4, Color.EmberHi, TextSize.Small)
	local costLabel = ModesWidgets.Text(card, "", "Number", 5, Color.TealHi, TextSize.Small)
	ModesWidgets.Text(
		card,
		"O nome é filtrado pelo Roblox: nomes impróprios são recusados. A tag aparece sempre em maiúsculas.",
		"Muted",
		6,
		nil,
		TextSize.Small
	)
	local create: PixelComponents.ButtonHandle
	local function refresh()
		local name = GuildLogic.ValidateName(nameBox.Text, limits)
		local tag = GuildLogic.ValidateTag(tagBox.Text, limits)
		local gold = StateController.GetProfile().Currencies.Gold
		local cost = GuildLogic.CostState(gold, getCost())
		costLabel.Text = cost.Text
		costLabel.TextColor3 = if cost.Affordable then Color.TealHi else Color.EmberHi
		local state = GuildLogic.CanCreate(name, tag, cost)
		-- Campo vazio ainda não é erro: só avisa depois que o jogador começou a digitar.
		local touched = nameBox.Text ~= "" or tagBox.Text ~= ""
		hint.Text = if touched then state.Reason else ""
		create:SetEnabled(state.Enabled)
	end
	create = PixelComponents.PixelButton(card, {
		Text = "CRIAR GUILDA",
		Variant = "Primary",
		LayoutOrder = 7,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			if not create:IsEnabled() then
				return
			end
			local name = GuildLogic.ValidateName(nameBox.Text, limits)
			local tag = GuildLogic.ValidateTag(tagBox.Text, limits)
			if not name.Ok or not tag.Ok then
				refresh()
				return
			end
			PixelComponents.Confirm({
				Title = "Criar guilda?",
				Body = `[{tag.Value}] {name.Value} custa {GuildLogic.CostState(0, getCost()).Text}. O ouro é gasto na criação.`,
				ConfirmText = "CRIAR",
				OnConfirm = function()
					Requests.Run(create, function()
						return NetworkClient.CreateGuild(name.Value, tag.Value)
					end, function(view: Types.GuildView)
						nameBox.Text = ""
						tagBox.Text = ""
						StateController.ApplyMyGuild(view)
						Toasts.Show("Success", `Guilda [{view.Tag}] {view.Name} criada.`)
					end, nil)
				end,
			})
		end,
	})
	PixelComponents.FitText(create.Label, TextSize.Body, 10)
	trove:Add(nameBox:GetPropertyChangedSignal("Text"):Connect(refresh))
	trove:Add(tagBox:GetPropertyChangedSignal("Text"):Connect(refresh))
	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if section == "Currencies" then
			refresh()
		end
	end))
	return refresh
end

function GuildJoinView.Build(parent: GuiObject, trove: Trove.Trove): JoinViewHandle
	local root: Frame = New("Frame", {
		Name = "GuildJoin",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "GuildJoinScroll", Gap = 8 })

	local shown = false
	local createCost: number = GameConstants.Guild.CreateCostGold
	local suggestions: { Types.GuildSummary } = {}
	local results: { Types.GuildSummary }? = nil
	local resultsQuery = ""

	-- 1) Convites pendentes (dinâmico).
	local invitesHolder: Frame = New("Frame", {
		Name = "Invites",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
	}, list.Scroll)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, invitesHolder)

	-- 2) Criar (estático).
	local refreshCreate = buildCreateCard(list.Scroll, trove, function(): number
		return createCost
	end)

	-- 3) Buscar (estático) + resultados (dinâmico).
	local searchCard = ModesWidgets.AutoCard(list.Scroll, 3, Color.Teal)
	ModesWidgets.Text(searchCard, "BUSCAR GUILDA", "Title", 1, Color.TealHi, TextSize.Body)
	local searchRow = ModesWidgets.Row(searchCard, 2, ModesWidgets.ButtonHeight())
	local searchFrame = PixelComponents.PixelFrame(searchRow, {
		Style = "Inset",
		Size = UDim2.new(0.6, -4, 1, 0),
	})
	local searchBox: TextBox = New("TextBox", {
		Name = "GuildSearch",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		PlaceholderText = "Nome ou tag",
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = TextSize.Body,
		MaxVisibleGraphemes = 24,
		SelectionImageObject = Theme.SelectionImage(),
	}, searchFrame.Content)
	Theme.Tagged(searchBox, Theme.Tag.Input)

	local resultsHolder: Frame = New("Frame", {
		Name = "Results",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 4,
	}, list.Scroll)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, resultsHolder)

	local function renderInvites()
		ModesWidgets.Clear(invitesHolder)
		if not shown then
			return
		end
		for index, invite in StateController.GetGuildInvites() do
			local card = ModesWidgets.AutoCard(invitesHolder, index, Color.Brass)
			ModesWidgets.Text(card, `CONVITE: [{invite.Tag}] {invite.Name}`, "Title", 1, Color.BrassHi, TextSize.Body)
			ModesWidgets.Text(
				card,
				GuildLogic.MembersText(invite.MemberCount, invite.MaxMembers),
				"Muted",
				2,
				nil,
				TextSize.Small
			)
			local row = ModesWidgets.Row(card, 3, ModesWidgets.ButtonHeight())
			local accept: PixelComponents.ButtonHandle
			accept = ModesWidgets.SplitButton(row, 2, 1, "ACEITAR", "Primary", function()
				Requests.Run(accept, function()
					return NetworkClient.RespondGuildInvite(invite.GuildId, true)
				end, function(view: Types.GuildView?)
					StateController.RemoveGuildInvite(invite.GuildId)
					if view ~= nil then
						StateController.ApplyMyGuild(view)
					end
				end, function()
					-- Convite vencido ou guilda cheia: some da lista.
					StateController.RemoveGuildInvite(invite.GuildId)
				end)
			end)
			PixelComponents.FitText(accept.Label, TextSize.Body, 10)
			local decline: PixelComponents.ButtonHandle
			decline = ModesWidgets.SplitButton(row, 2, 2, "RECUSAR", "Ghost", function()
				Requests.Run(decline, function()
					return NetworkClient.RespondGuildInvite(invite.GuildId, false)
				end, function()
					StateController.RemoveGuildInvite(invite.GuildId)
				end, function()
					StateController.RemoveGuildInvite(invite.GuildId)
				end)
			end)
			PixelComponents.FitText(decline.Label, TextSize.Body, 10)
		end
	end

	local function renderResults()
		ModesWidgets.Clear(resultsHolder)
		if not shown then
			return
		end
		local entries = results or suggestions
		local title = if results ~= nil then `RESULTADOS PARA "{resultsQuery}"` else "GUILDAS ABERTAS"
		local header = ModesWidgets.AutoCard(resultsHolder, 0, Color.Muted)
		ModesWidgets.Text(header, title, "Title", 1, Color.BrassHi, TextSize.Small)
		if #entries == 0 then
			ModesWidgets.Text(
				header,
				if results ~= nil then "Nenhuma guilda encontrada." else "Nenhuma guilda aberta no momento.",
				"Muted",
				2,
				nil,
				TextSize.Small
			)
			return
		end
		for index, summary in entries do
			local state = GuildLogic.JoinState(summary)
			local card = ModesWidgets.AutoCard(resultsHolder, index, if state.Enabled then Color.Teal else Color.Muted)
			ModesWidgets.Text(card, `[{summary.Tag}] {summary.Name}`, "Title", 1, Color.Ivory, TextSize.Body)
			ModesWidgets.Text(
				card,
				`{GuildLogic.MembersText(summary.MemberCount, summary.MaxMembers)}  |  {if summary.Open
					then "Aberta"
					else "Fechada"}`,
				"Muted",
				2,
				nil,
				TextSize.Small
			)
			local join: PixelComponents.ButtonHandle
			join = PixelComponents.PixelButton(card, {
				Text = state.Text,
				Variant = if state.Enabled then "Primary" else "Ghost",
				LayoutOrder = 3,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					Requests.Run(join, function()
						return NetworkClient.JoinGuild(summary.GuildId)
					end, function(view: Types.GuildView)
						StateController.ApplyMyGuild(view)
						Toasts.Show("Success", `Você entrou em [{view.Tag}] {view.Name}.`)
					end, nil)
				end,
			})
			PixelComponents.FitText(join.Label, TextSize.Body, 10)
			join:SetEnabled(state.Enabled)
		end
	end

	local searchButton: PixelComponents.ButtonHandle
	local function runSearch()
		local query = GuildLogic.NormalizeQuery(searchBox.Text, 24)
		Requests.Run(searchButton, function()
			return NetworkClient.SearchGuilds(query)
		end, function(data)
			if query == "" then
				results = nil
				suggestions = data.Guilds
			else
				results = data.Guilds
				resultsQuery = query
			end
			renderResults()
		end, nil)
	end
	searchButton = PixelComponents.PixelButton(searchRow, {
		Text = "BUSCAR",
		Variant = "Secondary",
		LayoutOrder = 2,
		Size = UDim2.new(0.4, -4, 0, ModesWidgets.ButtonHeight()),
		OnClick = runSearch,
	})
	PixelComponents.FitText(searchButton.Label, TextSize.Body, 10)
	trove:Add(searchBox.FocusLost:Connect(function(enterPressed: boolean)
		if enterPressed then
			runSearch()
		end
	end))
	trove:Add(StateController.GuildInvitesChanged:Connect(renderInvites))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			refreshCreate()
			renderInvites()
			renderResults()
		end,
		Hide = function()
			shown = false
			root.Visible = false
		end,
		SetData = function(cost: number, found: { Types.GuildSummary })
			createCost = cost
			suggestions = found
			results = nil
			searchBox.Text = ""
			refreshCreate()
			renderResults()
		end,
	}
end

return GuildJoinView
