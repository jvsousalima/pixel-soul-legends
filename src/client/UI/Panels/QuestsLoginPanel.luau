--!strict
--[[
	QuestsLoginPanel.luau — Login diário de 7 dias e missões diárias/semanais (Agente 5).

	O progresso vem do perfil; o resgate é validado no servidor. O contador de reset usa o horário do
	servidor (StateController.ServerNow) e só roda com o painel aberto.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local QuestCatalog = require("@game/ReplicatedStorage/Shared/Constants/QuestCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local Progress = require("../Progress")
local Format = require("../Format")
local Lookup = require("../Lookup")
local Theme = require("../Theme")
local Viewport = require("../Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local base: PanelBase.Handle? = nil

local function rewardText(bundle: Types.RewardBundle): string
	local parts: { string } = {}
	for _, line in Lookup.RewardLines(bundle, nil, Format.Number) do
		table.insert(parts, line.Text)
	end
	return if #parts > 0 then table.concat(parts, ", ") else "-"
end

local function sortedQuestIds(progress: { [string]: Types.QuestProgress }): { string }
	local ids: { string } = {}
	for id in progress do
		if QuestCatalog.Quests.ById[id] ~= nil then
			table.insert(ids, id)
		end
	end
	table.sort(ids)
	return ids
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local tab = "Login"
	local tabs: PixelComponents.TabsHandle
	local redraw: () -> () = function() end

	local root: Frame = New("Frame", {
		Name = "Quests",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	tabs = PixelComponents.Tabs(root, {
		Tabs = {
			{ Id = "Login", Text = "Login diário" },
			{ Id = "Daily", Text = "Diárias" },
			{ Id = "Weekly", Text = "Semanais" },
		},
		Initial = "Login",
		Size = UDim2.new(1, 0, 0, 52),
		OnSelect = function(id: string)
			tab = id
			redraw()
		end,
	})
	local timer = PixelComponents.Label(root, "", "Muted", {
		Position = UDim2.fromOffset(0, 58),
		Size = UDim2.new(1, 0, 0, 28),
		TextSize = TextSize.Small,
	})
	local list = PixelComponents.ScrollArea(root, {
		Name = "List",
		Position = UDim2.fromOffset(0, 90),
		Size = UDim2.new(1, 0, 1, -90),
		Gap = 8,
	})

	local function updateTimer()
		local now = StateController.ServerNow()
		if tab == "Weekly" then
			timer.Text = `Reinicia em {Format.Duration(Progress.SecondsToWeeklyReset(now))}`
		else
			timer.Text = `Reinicia em {Format.Duration(Progress.SecondsToDailyReset(now))} (meia-noite UTC)`
		end
	end

	local function drawLogin(profile: Types.ClientProfileView)
		local login = profile.Quests.Login
		local available = Progress.LoginAvailable(profile, StateController.ServerNow())
		PixelComponents.Label(
			list.Scroll,
			`Sequência atual: {login.ConsecutiveDays} dia(s). Melhor: {login.BestStreak}.`,
			"Body",
			{ LayoutOrder = 1, TextSize = TextSize.Small, Wrap = true }
		)
		local grid: Frame = New("Frame", {
			Name = "Days",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 2,
		}, list.Scroll)
		local columns = if Viewport.PanelSize().X >= 900 then 7 else 4
		New("UIGridLayout", {
			CellSize = UDim2.new(1 / columns, -8 * (columns - 1) / columns - 1, 0, 150),
			CellPadding = UDim2.fromOffset(8, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, grid)
		for index, def in QuestCatalog.LoginRewards do
			local isNext = index == login.CycleDay
			local done = index < login.CycleDay or (isNext and not available)
			local frame = PixelComponents.PixelFrame(grid, {
				Style = "Card",
				LayoutOrder = index,
				Accent = if isNext and available
					then Color.Brass
					elseif done then Color.Teal
					elseif index == 7 then Color.BrassHi
					else Color.SurfaceHi,
			})
			PixelComponents.Label(frame.Content, `Dia {def.Day}`, "Title", {
				Size = UDim2.new(1, 0, 0, 28),
				TextSize = TextSize.Small,
				AlignX = Enum.TextXAlignment.Center,
			})
			PixelComponents.Label(frame.Content, rewardText(def.Reward), "Body", {
				Position = UDim2.fromOffset(4, 30),
				Size = UDim2.new(1, -8, 0, 70),
				TextSize = TextSize.Small,
				Wrap = true,
				AlignX = Enum.TextXAlignment.Center,
				AlignY = Enum.TextYAlignment.Top,
			})
			PixelComponents.Label(
				frame.Content,
				if done then "RESGATADO" elseif isNext and available then "HOJE" else "EM BREVE",
				"Number",
				{
					AnchorPoint = Vector2.new(0, 1),
					Position = UDim2.fromScale(0, 1),
					Size = UDim2.new(1, 0, 0, 28),
					TextSize = TextSize.Small,
					AlignX = Enum.TextXAlignment.Center,
					Color = if done then Color.TealHi elseif isNext then Color.BrassHi else Color.Muted,
				}
			)
		end
		local claim: PixelComponents.ButtonHandle
		claim = PixelComponents.PixelButton(list.Scroll, {
			Text = if available then "Resgatar login de hoje" else "Volte amanhã",
			Variant = "Primary",
			Size = UDim2.fromOffset(320, 56),
			LayoutOrder = 3,
			OnClick = function()
				Requests.Run(claim, function()
					return NetworkClient.ClaimDailyLogin()
				end, nil, nil)
			end,
		})
		claim:SetEnabled(available)
	end

	local function drawQuests(profile: Types.ClientProfileView, period: "Daily" | "Weekly")
		local progress = if period == "Daily" then profile.Quests.Daily else profile.Quests.Weekly
		local ids = sortedQuestIds(progress)
		if #ids == 0 then
			PixelComponents.Label(list.Scroll, "Nenhuma missão ativa agora.", "Muted", { LayoutOrder = 1 })
		end
		for index, id in ids do
			local def = QuestCatalog.Quests.ById[id]
			local entry = progress[id]
			local ready = entry.Progress >= def.Target
			local frame = PixelComponents.PixelFrame(list.Scroll, {
				Style = "Card",
				LayoutOrder = index,
				Size = UDim2.new(1, 0, 0, 128),
				Accent = if entry.Claimed then Color.SurfaceHi elseif ready then Color.Brass else Color.BrassDark,
			})
			PixelComponents.Label(frame.Content, def.Name, "Title", {
				Position = UDim2.fromOffset(6, 2),
				Size = UDim2.new(1, -170, 0, 28),
				TextSize = TextSize.Small,
				Truncate = true,
			})
			PixelComponents.Label(frame.Content, def.Description, "Muted", {
				Position = UDim2.fromOffset(6, 30),
				Size = UDim2.new(1, -170, 0, 24),
				TextSize = TextSize.Small,
				Truncate = true,
			})
			local bar = PixelComponents.AnimatedBar(frame.Content, {
				Position = UDim2.fromOffset(6, 58),
				Size = UDim2.new(1, -170, 0, 22),
				Color = if ready then Color.Teal else Color.Brass,
				ShowText = true,
			})
			local shown = math.min(entry.Progress, def.Target)
			bar:SetValue(shown / math.max(1, def.Target), true)
			bar:SetText(`{Format.Number(shown)}/{Format.Number(def.Target)}`)
			PixelComponents.Label(frame.Content, `Recompensa: {rewardText(def.Reward)}`, "Body", {
				Position = UDim2.fromOffset(6, 82),
				Size = UDim2.new(1, -170, 0, 24),
				TextSize = TextSize.Small,
				Color = Color.BrassHi,
				Truncate = true,
			})
			local claim: PixelComponents.ButtonHandle
			claim = PixelComponents.PixelButton(frame.Content, {
				Text = if entry.Claimed then "Resgatada" elseif ready then "Resgatar" else "Em andamento",
				Variant = if ready and not entry.Claimed then "Primary" else "Ghost",
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -6, 0.5, 0),
				Size = UDim2.fromOffset(150, 52),
				OnClick = function()
					Requests.Run(claim, function()
						return NetworkClient.ClaimQuest(id)
					end, nil, nil)
				end,
			})
			claim:SetEnabled(ready and not entry.Claimed)
		end
	end

	redraw = function()
		for _, child in list.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		local profile = StateController.GetProfile()
		local now = StateController.ServerNow()
		local function claimable(progress: { [string]: Types.QuestProgress }): number
			local count = 0
			for id, entry in progress do
				local def = QuestCatalog.Quests.ById[id]
				if def ~= nil and not entry.Claimed and entry.Progress >= def.Target then
					count += 1
				end
			end
			return count
		end
		tabs:SetBadge("Login", if Progress.LoginAvailable(profile, now) then -1 else 0)
		tabs:SetBadge("Daily", claimable(profile.Quests.Daily))
		tabs:SetBadge("Weekly", claimable(profile.Quests.Weekly))
		if tab == "Login" then
			drawLogin(profile)
		elseif tab == "Daily" then
			drawQuests(profile, "Daily")
		else
			drawQuests(profile, "Weekly")
		end
		updateTimer()
	end

	local lastDay = 0
	base = PanelBase.new(trove, {
		Sections = { "Quests", "Monetization" },
		Redraw = redraw,
		Tick = function()
			updateTimer()
			-- Virou o dia com o painel aberto: as missões novas chegam por patch; reavalia o login.
			local day = Progress.DayOf(StateController.ServerNow())
			if lastDay ~= 0 and day ~= lastDay then
				redraw()
			end
			lastDay = day
		end,
		TickSeconds = 1,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "QuestsLogin",
	Title = "Missões e Login",
	Mount = mount,
	OnOpen = function()
		local handle = base
		if handle ~= nil then
			handle.Open()
		end
	end,
	OnClose = function()
		local handle = base
		if handle ~= nil then
			handle.Close()
		end
	end,
}

return panel
