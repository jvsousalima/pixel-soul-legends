--!strict
--[[
	ModesRaidsTab.luau — Aba RAIDS CO-OP do ModesPanel (Agente 5, Wave 2).

	Seletor das 3 raids (identidade elemental e mecânica), 4 dificuldades (cadeado, UnlockText, LootText,
	cooldown), entradas do dia, criação de sala (Solo / Público / Só amigos), lista de salas abertas e a
	sala atual (membros, Team Power, Pronto, expulsar, sair, iniciar). O servidor decide tudo: a UI só
	apresenta e pede. Respostas com falha viram toast; sem servidor a aba mostra "indisponível" com
	botão de nova tentativa.
	Lógica de estado em ModesLogic (testada em tests/a5_modes_logic.spec.luau).
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local Requests = require("./Requests")
local Format = require("./Format")
local Lookup = require("./Lookup")
local ModesLogic = require("./ModesLogic")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

export type RaidsHandle = ModesWidgets.TabHandle & {
	SetVisibility: (visibility: string) -> (),
}

local POLL_SECONDS = 6

local ModesRaidsTab = {}

-- As entradas de ModesLogic usam strings simples; os tipos do servidor são uniões de literais.
local function asRoom(room: Types.RaidRoomView): ModesLogic.RoomInput
	return room :: any
end

local function asDifficulty(difficulty: Types.RaidDifficultyView): ModesLogic.DifficultyInput
	return difficulty :: any
end

local function nowUnix(): number
	return StateController.ServerNow()
end

local function myUserId(): number
	return Players.LocalPlayer.UserId
end

-- Assinatura barata do que a lista mostra: o polling só redesenha se algo mudou (não rouba toques).
local function signature(overview: Types.RaidOverview?, room: Types.RaidRoomView?): string
	local parts: { string } = {}
	if overview ~= nil then
		table.insert(parts, `E{overview.EntriesLeft}`)
		for _, entry in overview.Rooms do
			table.insert(parts, `{entry.RoomId}:{#entry.Members}:{entry.State}`)
		end
		for _, raid in overview.Raids do
			for _, difficulty in raid.Difficulties do
				table.insert(
					parts,
					`{raid.RaidId}{difficulty.Difficulty}{if difficulty.Unlocked then 1 else 0}{difficulty.CooldownUntil}`
				)
			end
		end
	end
	if room ~= nil then
		table.insert(parts, `R{room.RoomId}:{room.State}:{room.LeaderUserId}`)
		for _, member in room.Members do
			table.insert(parts, `{member.UserId}{if member.Ready then "r" else "w"}{member.TeamPower}`)
		end
	end
	return table.concat(parts, "|")
end

function ModesRaidsTab.Build(parent: GuiObject, trove: Trove.Trove): RaidsHandle
	local root: Frame = New("Frame", {
		Name = "Raids",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "RaidsScroll", Gap = 8 })

	local shown = false
	local overview: Types.RaidOverview? = nil
	local myRoom: Types.RaidRoomView? = nil
	local unavailable: string? = nil
	local loading = false
	local selectedRaid = ""
	local selectedDifficulty = "Normal"
	local visibility = "Solo"
	local lastSignature = ""
	local cooldownLabels: { { Label: TextLabel, Until: number, Prefix: string } } = {}
	local redraw: () -> () = function() end

	local function raidDef(raidId: string): Types.RaidDefView?
		local data = overview
		if data == nil then
			return nil
		end
		for _, raid in data.Raids do
			if raid.RaidId == raidId then
				return raid
			end
		end
		return nil
	end

	local function raidName(raidId: string): string
		local def = raidDef(raidId)
		return if def ~= nil and def.Name ~= "" then def.Name else ModesLogic.RaidName(raidId)
	end

	local function load(silent: boolean)
		if loading then
			return
		end
		loading = true
		task.spawn(function()
			local response = NetworkClient.GetRaidOverview()
			loading = false
			if not shown then
				return
			end
			if response.Ok then
				local data = response.Data
				overview = data
				unavailable = nil
				-- O evento RaidRoomUpdate é mais novo que a resposta quando o jogador está numa sala.
				myRoom = StateController.GetRaidRoom() or data.MyRoom
				local first = data.Raids[1]
				if selectedRaid == "" and first ~= nil then
					selectedRaid = first.RaidId
				end
				local current = signature(data, myRoom)
				if silent and current == lastSignature then
					return
				end
				lastSignature = current
			else
				unavailable = ModesLogic.UnavailableText(response.Error)
				overview = nil
				lastSignature = ""
			end
			redraw()
		end)
	end

	local function retry()
		unavailable = nil
		overview = nil
		redraw()
		load(false)
	end

	-- ------------------------------------------------------------------
	-- Sala atual
	-- ------------------------------------------------------------------

	local function buildMyRoom(room: Types.RaidRoomView, order: number)
		local status = ModesLogic.RoomStatus(asRoom(room), myUserId())
		local card = ModesWidgets.AutoCard(list.Scroll, order, Color.TealHi)
		ModesWidgets.Text(card, "SUA SALA", "Title", 1, Color.TealHi, TextSize.Small)
		ModesWidgets.Text(
			card,
			ModesLogic.RoomTitle(asRoom(room), raidName(room.RaidId)),
			"Title",
			2,
			Color.BrassHi,
			TextSize.Body
		)
		ModesWidgets.Text(card, ModesLogic.RoomSubtitle(asRoom(room)), "Muted", 3, nil, TextSize.Small)
		for index, member in room.Members do
			local row = ModesWidgets.Row(card, 10 + index, ModesWidgets.ButtonHeight(), 6)
			local info: Frame = New("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, -(if status.IsLeader and not member.IsLeader then 126 else 0), 1, 0),
				LayoutOrder = 1,
			}, row)
			PixelComponents.Label(info, Format.Truncate(member.Name, 16), "Body", {
				Size = UDim2.fromScale(0.56, 0.5),
				TextSize = TextSize.Small,
				Truncate = true,
				Color = if member.UserId == myUserId() then Color.BrassHi else Color.Ivory,
			})
			PixelComponents.Label(info, ModesLogic.MemberStatusText(member), "Body", {
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.fromScale(1, 0),
				Size = UDim2.fromScale(0.44, 0.5),
				TextSize = TextSize.Small,
				AlignX = Enum.TextXAlignment.Right,
				Color = if member.IsLeader then Color.BrassHi elseif member.Ready then Color.TealHi else Color.Muted,
			})
			PixelComponents.Label(info, `Poder {Format.Number(member.TeamPower)}`, "Muted", {
				Position = UDim2.fromScale(0, 0.5),
				Size = UDim2.fromScale(1, 0.5),
				TextSize = TextSize.Small,
			})
			if status.IsLeader and not member.IsLeader then
				local kick: PixelComponents.ButtonHandle
				kick = PixelComponents.PixelButton(row, {
					Text = "EXPULSAR",
					Variant = "Danger",
					LayoutOrder = 2,
					Size = UDim2.fromOffset(120, ModesWidgets.ButtonHeight()),
					OnClick = function()
						Requests.Run(kick, function()
							return NetworkClient.KickRaidMember(member.UserId)
						end, function(updated: Types.RaidRoomView)
							myRoom = updated
							redraw()
						end, nil)
					end,
				})
				PixelComponents.FitText(kick.Label, TextSize.Small, 10)
			end
		end
		local actions = ModesWidgets.Row(card, 100, ModesWidgets.ButtonHeight())
		if status.IsLeader then
			local start: PixelComponents.ButtonHandle
			start = ModesWidgets.SplitButton(actions, 2, 1, "INICIAR", "Primary", function()
				Requests.Run(start, function()
					StateController.ExpectModeBattle()
					return NetworkClient.StartRaid()
				end, function(packet: Types.BattleStartPacket)
					StateController.AdoptBattle(packet)
					PanelManager.CloseAll()
				end, nil)
			end)
			start:SetEnabled(status.CanStart)
		else
			local ready: PixelComponents.ButtonHandle
			ready = ModesWidgets.SplitButton(
				actions,
				2,
				1,
				status.ReadyText,
				if status.MyReady then "Ghost" else "Primary",
				function()
					Requests.Run(ready, function()
						return NetworkClient.SetRaidReady(not status.MyReady)
					end, function(updated: Types.RaidRoomView)
						myRoom = updated
						redraw()
					end, nil)
				end
			)
			PixelComponents.FitText(ready.Label, TextSize.Body, 10)
			ready:SetEnabled(status.CanToggleReady)
		end
		local leave: PixelComponents.ButtonHandle
		leave = ModesWidgets.SplitButton(actions, 2, 2, "SAIR", "Danger", function()
			Requests.Run(leave, function()
				return NetworkClient.LeaveRaidRoom()
			end, function()
				myRoom = nil
				load(false)
				redraw()
			end, nil)
		end)
		if status.StartReason ~= "" then
			ModesWidgets.Text(card, status.StartReason, "Muted", 101, Color.EmberHi, TextSize.Small)
		end
	end

	-- ------------------------------------------------------------------
	-- Seletor de raid, dificuldades, criar sala, salas abertas
	-- ------------------------------------------------------------------

	local function buildRaidSelector(data: Types.RaidOverview, order: number)
		local row = ModesWidgets.Row(list.Scroll, order, 76)
		local count = math.max(1, #data.Raids)
		for index, raid in data.Raids do
			local selected = raid.RaidId == selectedRaid
			local button: PixelComponents.ButtonHandle
			button = PixelComponents.PixelButton(row, {
				Text = raid.Name,
				Variant = if selected then "Primary" else "Ghost",
				LayoutOrder = index,
				Size = UDim2.new(1 / count, -8 * (count - 1) / count, 0, 76),
				MinHeight = 76,
				OnClick = function()
					if selectedRaid ~= raid.RaidId then
						selectedRaid = raid.RaidId
						redraw()
					end
				end,
			})
			PixelComponents.FitText(button.Label, TextSize.Small, 10)
		end
	end

	local function buildRaidInfo(raid: Types.RaidDefView, order: number)
		local card = ModesWidgets.AutoCard(list.Scroll, order, Lookup.ElementColor(raid.Element))
		local head = ModesWidgets.Row(card, 1, 40)
		local icon: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(36, 36),
			LayoutOrder = 1,
		}, head)
		SpriteRenderer.CreateIcon(icon, raid.Element)
		PixelComponents.Label(head, `{raid.Name} ({Lookup.ElementName(raid.Element)})`, "Title", {
			Size = UDim2.new(1, -48, 1, 0),
			LayoutOrder = 2,
			TextSize = TextSize.Small,
			Truncate = true,
			Color = Color.BrassHi,
		})
		ModesWidgets.Text(card, `Mecânica: {raid.Mechanic}`, "Body", 2, nil, TextSize.Small)
	end

	local function buildDifficulties(data: Types.RaidOverview, raid: Types.RaidDefView, order: number)
		local now = nowUnix()
		for index, difficulty in raid.Difficulties do
			local state = ModesLogic.DifficultyState(asDifficulty(difficulty), now, data.EntriesLeft, myRoom ~= nil)
			local locked = state.Status == "Locked"
			local selected = difficulty.Difficulty == selectedDifficulty
			local accent = if locked then Color.SurfaceHi elseif selected then Color.BrassHi else Color.Teal
			local card = ModesWidgets.AutoCard(list.Scroll, order + index, accent)
			local head = ModesWidgets.Row(card, 1, 32)
			PixelComponents.Label(head, ModesLogic.DifficultyLabel(difficulty.Difficulty), "Title", {
				Size = UDim2.fromScale(0.45, 1),
				LayoutOrder = 1,
				TextSize = TextSize.Small,
				Color = if locked then Color.Muted else Color.BrassHi,
			})
			local statusLabel = PixelComponents.Label(
				head,
				if locked then "BLOQUEADA" elseif state.Status == "Cooldown" then state.Reason else "DISPONÍVEL",
				"Number",
				{
					Size = UDim2.new(0.55, -8, 1, 0),
					LayoutOrder = 2,
					TextSize = TextSize.Small,
					AlignX = Enum.TextXAlignment.Right,
					Color = if locked
						then Color.Muted
						elseif state.Status == "Cooldown" then Color.EmberHi
						else Color.TealHi,
				}
			)
			PixelComponents.FitText(statusLabel, TextSize.Small, 10)
			if state.Status == "Cooldown" then
				table.insert(
					cooldownLabels,
					{ Label = statusLabel, Until = difficulty.CooldownUntil, Prefix = "Disponível em " }
				)
			end
			if locked then
				ModesWidgets.Text(card, state.Reason, "Body", 2, Color.EmberHi, TextSize.Small)
			end
			if difficulty.LootText ~= "" then
				ModesWidgets.Text(card, `Loot: {difficulty.LootText}`, "Muted", 3, nil, TextSize.Small)
			end
			local choose: PixelComponents.ButtonHandle
			choose = PixelComponents.PixelButton(card, {
				Text = if selected then "ESCOLHIDA" else "ESCOLHER",
				Variant = if selected then "Secondary" else "Ghost",
				LayoutOrder = 4,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					if selectedDifficulty ~= difficulty.Difficulty then
						selectedDifficulty = difficulty.Difficulty
						redraw()
					end
				end,
			})
			choose:SetEnabled(not locked)
		end
	end

	local function buildCreate(data: Types.RaidOverview, raid: Types.RaidDefView, order: number)
		local card = ModesWidgets.AutoCard(list.Scroll, order, Color.Brass)
		ModesWidgets.Text(card, "CRIAR SALA", "Title", 1, Color.BrassHi, TextSize.Small)
		ModesWidgets.Text(
			card,
			`{raid.Name} - {ModesLogic.DifficultyLabel(selectedDifficulty)}`,
			"Body",
			2,
			nil,
			TextSize.Small
		)
		local selector = ModesWidgets.Row(card, 3, ModesWidgets.ButtonHeight())
		for index, option in ModesLogic.Visibilities do
			ModesWidgets.SplitButton(
				selector,
				#ModesLogic.Visibilities,
				index,
				option.Text,
				if visibility == option.Id then "Primary" else "Ghost",
				function()
					if visibility ~= option.Id then
						visibility = option.Id
						redraw()
					end
				end
			)
		end
		local chosen: Types.RaidDifficultyView? = nil
		for _, difficulty in raid.Difficulties do
			if difficulty.Difficulty == selectedDifficulty then
				chosen = difficulty
			end
		end
		local state = if chosen ~= nil
			then ModesLogic.DifficultyState(asDifficulty(chosen), nowUnix(), data.EntriesLeft, myRoom ~= nil)
			else nil
		local create: PixelComponents.ButtonHandle
		create = PixelComponents.PixelButton(card, {
			Text = "CRIAR SALA",
			Variant = "Primary",
			LayoutOrder = 4,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				Requests.Run(create, function()
					return NetworkClient.CreateRaidRoom(
						raid.RaidId,
						selectedDifficulty :: Types.RaidDifficulty,
						visibility :: Types.RaidRoomVisibility
					)
				end, function(room: Types.RaidRoomView)
					myRoom = room
					load(false)
					redraw()
				end, nil)
			end,
		})
		create:SetEnabled(state ~= nil and state.CanCreate)
		if state ~= nil and not state.CanCreate and state.Reason ~= "" then
			ModesWidgets.Text(card, state.Reason, "Muted", 5, Color.EmberHi, TextSize.Small)
		end
	end

	local function buildRooms(data: Types.RaidOverview, order: number)
		local rooms =
			ModesLogic.FilterRooms(data.Rooms :: any, selectedRaid, if myRoom ~= nil then myRoom.RoomId else nil)
		ModesWidgets.Text(list.Scroll, `Salas abertas ({#rooms})`, "Title", order, Color.BrassHi, TextSize.Small)
		if #rooms == 0 then
			ModesWidgets.Text(
				list.Scroll,
				"Nenhuma sala aberta para esta raid. Crie a sua!",
				"Muted",
				order + 1,
				nil,
				TextSize.Small
			)
			return
		end
		for index, room in rooms do
			local card = ModesWidgets.AutoCard(list.Scroll, order + index, Color.Teal)
			ModesWidgets.Text(
				card,
				ModesLogic.RoomTitle(room, raidName(room.RaidId)),
				"Title",
				1,
				Color.BrassHi,
				TextSize.Small
			)
			ModesWidgets.Text(card, ModesLogic.RoomSubtitle(room), "Muted", 2, nil, TextSize.Small)
			local names: { string } = {}
			for _, member in room.Members do
				table.insert(names, Format.Truncate(member.Name, 14))
			end
			ModesWidgets.Text(card, table.concat(names, ", "), "Body", 3, nil, TextSize.Small)
			local join = ModesLogic.JoinState(room, myRoom ~= nil, data.EntriesLeft)
			local button: PixelComponents.ButtonHandle
			button = PixelComponents.PixelButton(card, {
				Text = join.Text,
				Variant = "Secondary",
				LayoutOrder = 4,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					Requests.Run(button, function()
						return NetworkClient.JoinRaidRoom(room.RoomId)
					end, function(joined: Types.RaidRoomView)
						myRoom = joined
						load(false)
						redraw()
					end, function()
						load(false)
					end)
				end,
			})
			button:SetEnabled(join.CanJoin)
		end
	end

	redraw = function()
		ModesWidgets.Clear(list.Scroll)
		table.clear(cooldownLabels)
		local data = overview
		if data == nil then
			if unavailable ~= nil then
				ModesWidgets.StateBox(list.Scroll, 1, unavailable, "TENTAR DE NOVO", retry)
			else
				ModesWidgets.StateBox(list.Scroll, 1, "Carregando raids...", nil, nil)
			end
			return
		end
		local order = 0
		local function nextOrder(step: number): number
			order += step
			return order
		end
		ModesWidgets.Text(
			list.Scroll,
			ModesLogic.EntriesText(data.EntriesLeft, data.EntriesPerDay),
			"Number",
			nextOrder(1),
			if data.EntriesLeft > 0 then Color.TealHi else Color.EmberHi,
			TextSize.Small
		)
		local room = myRoom
		if room ~= nil then
			buildMyRoom(room, nextOrder(1))
		end
		buildRaidSelector(data, nextOrder(1))
		local raid = raidDef(selectedRaid)
		if raid == nil then
			ModesWidgets.StateBox(list.Scroll, nextOrder(1), "Nenhuma raid disponível no momento.", "ATUALIZAR", retry)
			return
		end
		buildRaidInfo(raid, nextOrder(1))
		buildDifficulties(data, raid, nextOrder(10))
		order += 10
		buildCreate(data, raid, nextOrder(1))
		buildRooms(data, nextOrder(10))
		order += 100
		local refresh: PixelComponents.ButtonHandle
		refresh = PixelComponents.PixelButton(list.Scroll, {
			Text = "ATUALIZAR SALAS",
			Variant = "Ghost",
			LayoutOrder = nextOrder(1),
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				Requests.Run(refresh, function()
					return NetworkClient.GetRaidOverview()
				end, function(fresh: Types.RaidOverview)
					overview = fresh
					myRoom = StateController.GetRaidRoom() or fresh.MyRoom
					lastSignature = signature(fresh, myRoom)
					redraw()
				end, nil)
			end,
		})
	end

	-- Contagem regressiva dos cooldowns; quando um zera, redesenha (o botão volta a habilitar).
	local ticker = ModesWidgets.Ticker(trove, 1, function()
		local now = nowUnix()
		for _, entry in cooldownLabels do
			local remaining = ModesLogic.Remaining(entry.Until, now)
			if remaining <= 0 then
				redraw()
				return
			end
			entry.Label.Text = entry.Prefix .. Format.Clock(remaining)
		end
	end)
	local poller = ModesWidgets.Ticker(trove, POLL_SECONDS, function()
		if shown then
			load(true)
		end
	end)

	trove:Add(StateController.RaidRoomChanged:Connect(function(room: Types.RaidRoomView?)
		if not shown then
			return
		end
		myRoom = room
		if room ~= nil and room.State == "InProgress" then
			PanelManager.CloseAll()
			return
		end
		lastSignature = ""
		redraw()
	end))

	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			redraw()
			load(false)
			ticker.Start()
			poller.Start()
		end,
		Hide = function()
			shown = false
			root.Visible = false
			ticker.Stop()
			poller.Stop()
		end,
		SetVisibility = function(value: string)
			for _, option in ModesLogic.Visibilities do
				if option.Id == value then
					visibility = value
				end
			end
		end,
	}
end

return ModesRaidsTab
