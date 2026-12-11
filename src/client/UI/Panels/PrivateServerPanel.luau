--!strict
--[[
	PrivateServerPanel.luau — Servidor privado (VIP Server) (Agente 5).

	Só é aberto em servidor privado. O dono vê amigos presentes e bônus, liga/desliga o Boneco de Treino,
	inicia o treino e convida amigos. Todos veem que cooldowns e recompensas seguem o horário global:
	fechar e reabrir o servidor não reinicia nada.
]]

local Players = game:GetService("Players")
local SocialService = game:GetService("SocialService")

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local PanelManager = require("../PanelManager")
local ModesIntent = require("../ModesIntent")
local ModesWidgets = require("../ModesWidgets")
local Toasts = require("../Toasts")
local Format = require("../Format")
local Theme = require("../Theme")

local Color = Theme.Color
local TextSize = Theme.TextSize

local base: PanelBase.Handle? = nil

local function canInvite(player: Player): boolean
	local ok, result = pcall(function(): boolean
		return SocialService:CanSendGameInviteAsync(player)
	end)
	return ok and result == true
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local scroll = PixelComponents.ScrollArea(content, { Name = "PrivateScroll", Gap = 10 })
	local order = 0
	local function label(text: string, kind: PixelComponents.LabelKind, color: Color3?)
		order += 1
		PixelComponents.Label(scroll.Scroll, text, kind, {
			LayoutOrder = order,
			Wrap = true,
			Color = color,
			TextSize = TextSize.Small,
		})
	end

	local function redraw()
		for _, child in scroll.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		order = 0
		local session = StateController.GetSession()
		local server = session.PrivateServer
		if not server.IsPrivateServer then
			label("Este não é um servidor privado.", "Muted", nil)
			return
		end
		label("Servidor privado protegido", "Title", Color.BrassHi)
		label(
			"Cooldowns, entradas e recompensas seguem o horário global e a sua conta: fechar e reabrir o servidor não reinicia nada. Progresso, timers e recompensas são os mesmos dos servidores públicos.",
			"Body",
			nil
		)
		label(
			`Amigos no servidor: {session.FriendsInServer} - bônus {Format.Bonus(session.FriendBonusPercent)} (máx. +20%).`,
			"Number",
			Color.TealHi
		)
		-- Atalho: abre os Modos na aba Raids com "Só amigos" já escolhido (sala privada com os amigos).
		order += 1
		local raidButton: PixelComponents.ButtonHandle
		raidButton = PixelComponents.PixelButton(scroll.Scroll, {
			Text = "CRIAR RAID PRIVADA",
			Variant = "Primary",
			LayoutOrder = order,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				ModesIntent.Set({ Tab = "Raids", Visibility = "Friends" })
				PanelManager.Open("Modes")
			end,
		})
		PixelComponents.FitText(raidButton.Label, Theme.TextSize.Body, 10)
		if not server.IsOwner then
			label("Só o dono controla o treino e os convites.", "Muted", nil)
			return
		end

		local names: { string } = {}
		for _, other in Players:GetPlayers() do
			if other ~= Players.LocalPlayer then
				table.insert(names, other.DisplayName)
			end
		end
		label(
			if #names > 0 then `Jogadores presentes: {table.concat(names, ", ")}` else "Você está sozinho aqui.",
			"Muted",
			nil
		)

		order += 1
		local toggle: PixelComponents.ToggleHandle
		toggle = PixelComponents.Toggle(scroll.Scroll, {
			Text = "Boneco de Treino na arena",
			Description = "Liga um alvo para medir o dano do seu time, sem gastar nada.",
			Value = server.TrainingDummyEnabled,
			LayoutOrder = order,
			OnChanged = function(value: boolean)
				Requests.Run(
					nil,
					function()
						return NetworkClient.SetTrainingDummy(value)
					end,
					nil,
					function()
						toggle:Set(not value)
					end
				)
			end,
		})

		order += 1
		local row: Frame = PixelComponents.New("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 60),
			LayoutOrder = order,
		}, scroll.Scroll)
		PixelComponents.New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		}, row)
		local train: PixelComponents.ButtonHandle
		train = PixelComponents.PixelButton(row, {
			Text = "Treinar",
			Variant = "Primary",
			Size = UDim2.fromOffset(220, 56),
			LayoutOrder = 1,
			OnClick = function()
				Requests.Run(train, function()
					return Requests.StartStage("training_dummy")
				end, nil, nil)
			end,
		})
		train:SetEnabled(server.TrainingDummyEnabled)
		local inviteBusy = false
		local invite: PixelComponents.ButtonHandle
		invite = PixelComponents.PixelButton(row, {
			Text = "Convidar amigos",
			Variant = "Secondary",
			Size = UDim2.fromOffset(260, 56),
			LayoutOrder = 2,
			OnClick = function()
				if inviteBusy then
					return
				end
				inviteBusy = true
				task.spawn(function()
					local player = Players.LocalPlayer
					if not canInvite(player) then
						Toasts.Show("Warning", "Não é possível enviar convites agora.")
						inviteBusy = false
						return
					end
					local ok = pcall(function(): boolean
						SocialService:PromptGameInvite(player)
						return true
					end)
					if not ok then
						Toasts.Show("Error", "Não foi possível abrir os convites.")
					end
					inviteBusy = false
				end)
			end,
		})
		invite:SetEnabled(true)
	end

	base = PanelBase.new(trove, {
		Sections = {},
		Redraw = redraw,
		WatchSession = true,
	})
	trove:Add(Players.PlayerAdded:Connect(function()
		local handle = base
		if handle ~= nil then
			handle.Invalidate()
		end
	end))
	trove:Add(Players.PlayerRemoving:Connect(function()
		local handle = base
		if handle ~= nil then
			handle.Invalidate()
		end
	end))
end

local panel: ClientTypes.PanelModule = {
	Id = "PrivateServer",
	Title = "Servidor privado",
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
