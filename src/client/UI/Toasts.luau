--!strict
--[[
	Toasts.luau — Avisos rápidos, erros de Request e popup de recompensa (Agente 5).

	- Notified (servidor), BadgeAwarded e erros de Request viram toasts empilhados (máx. 3, pool de 4).
	- RewardReceived vira modal "Recompensa" em fila. Popups de "Story" durante a batalha (já aparecem no
	  resultado) e de Gacha (a revelação já mostra) viram toast curto. O que chegar antes do estado inicial
	  espera na fila até o carregamento terminar.
	- Nunca só por cor: cada nível tem ícone e texto.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local BadgeCatalog = require("@game/ReplicatedStorage/Shared/Constants/BadgeCatalog")
local StateController = require("../Controllers/StateController")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local AudioController = require("../Controllers/AudioController")
local PixelComponents = require("./PixelComponents")
local Theme = require("./Theme")
local Viewport = require("./Viewport")
local Format = require("./Format")
local Lookup = require("./Lookup")

type ToastSlot = {
	Button: TextButton,
	Frame: PixelComponents.FrameHandle,
	Text: TextLabel,
	Icon: Frame,
	IconHandle: any,
	Thread: thread?,
	Message: string,
	ShownAt: number,
	Active: boolean,
}

local New = PixelComponents.New
local Color = Theme.Color

local POOL_SIZE = 4
local MAX_VISIBLE = 3
local TOAST_HEIGHT = 68

local LEVEL_ACCENT: { [string]: Color3 } = {
	Info = Color.Muted,
	Success = Color.Teal,
	Warning = Color.Brass,
	Error = Color.Ember,
}
local LEVEL_ICON: { [string]: string } = {
	Info = "Arrow",
	Success = "Check",
	Warning = "Star",
	Error = "Close",
}
local LEVEL_SECONDS: { [string]: number } = { Info = 3.5, Success = 3.5, Warning = 4.5, Error = 5 }

-- Mensagens do servidor valem para estes códigos (têm o detalhe: quanto falta, qual requisito...).
local SERVER_TEXT_CODES: { [string]: boolean } = {
	InsufficientFunds = true,
	RequirementNotMet = true,
	Locked = true,
	PolicyRestricted = true,
	Cooldown = true,
	InventoryFull = true,
	InvalidState = true,
	AlreadyClaimed = true,
	Expired = true,
	NotFound = true,
}

local FIXED_TEXT: { [string]: string } = {
	RateLimited = "Aguarde um instante e tente de novo.",
	Busy = "Já há uma batalha ou ação em andamento. Aguarde um instante.",
	InvalidPayload = "Pedido inválido.",
	NotReady = "O jogo ainda está carregando. Tente em instantes.",
	Duplicate = "Esse pedido já foi processado.",
	InsufficientFunds = "Saldo insuficiente.",
	NotFound = "Item não encontrado.",
	Locked = "Esse item está travado.",
	PolicyRestricted = "Indisponível para a sua conta ou região.",
	RequirementNotMet = "Requisito não atendido.",
	AlreadyClaimed = "Já resgatado.",
	Cooldown = "Ainda em espera.",
	InventoryFull = "Inventário cheio.",
	InvalidState = "Ação indisponível agora.",
	Expired = "Expirado.",
	Internal = "Falha de conexão com o servidor. Tente novamente.",
}

local container: Frame? = nil
local slots: { ToastSlot } = {}
local ready = false
local popupQueue: { Types.RewardPopup } = {}
local popupOpen = false
-- Conquistas: um aviso por conquista por sessão; durante a tela de resultado esperam (não cobrem as recompensas).
local badgeToastShown: { [string]: boolean } = {}
local badgeToastQueue: { string } = {}

local Toasts = {}

-- Texto humano para um erro de Request.
function Toasts.ErrorText(code: string, serverMessage: string): string
	if SERVER_TEXT_CODES[code] == true and serverMessage ~= "" then
		return serverMessage
	end
	return FIXED_TEXT[code] or "Algo deu errado. Tente novamente."
end

local function relayout()
	local frame = container
	if frame == nil then
		return
	end
	local width = math.min(560, Viewport.DesignSize().X - 24)
	frame.Size = UDim2.fromOffset(width, 0)
end

local function dismiss(slot: ToastSlot)
	if slot.Thread ~= nil then
		task.cancel(slot.Thread)
		slot.Thread = nil
	end
	slot.Active = false
	slot.Button.Visible = false
end

local function buildSlot(parent: Frame, index: number): ToastSlot
	local button: TextButton = New("TextButton", {
		Name = "Toast" .. index,
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.new(1, 0, 0, TOAST_HEIGHT),
		Visible = false,
		LayoutOrder = index,
		Selectable = false,
	}, parent)
	local frame = PixelComponents.PixelFrame(button, { Style = "Card", Accent = Color.Muted, Fill = Color.Deep })
	local icon: Frame = New("Frame", {
		Name = "Icon",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 6, 0.5, 0),
		Size = UDim2.fromOffset(40, 40),
	}, frame.Content)
	local text = PixelComponents.Label(frame.Content, "", "Body", {
		Position = UDim2.fromOffset(56, 0),
		Size = UDim2.new(1, -62, 1, 0),
		TextSize = Theme.TextSize.Small,
		Wrap = true,
		Truncate = true,
	})
	text.Size = UDim2.new(1, -62, 1, 0)
	text.AutomaticSize = Enum.AutomaticSize.None
	local slot: ToastSlot = {
		Button = button,
		Frame = frame,
		Text = text,
		Icon = icon,
		IconHandle = nil,
		Thread = nil,
		Message = "",
		ShownAt = 0,
		Active = false,
	}
	button.Activated:Connect(function()
		dismiss(slot)
	end)
	return slot
end

local function activeCount(): number
	local count = 0
	for _, slot in slots do
		if slot.Active then
			count += 1
		end
	end
	return count
end

function Toasts.Show(level: string, rawText: string, seconds: number?)
	local text = Format.DisplayText(rawText)
	if container == nil or text == "" then
		return
	end
	-- Mesma mensagem já na tela: só renova o tempo.
	for _, slot in slots do
		if slot.Active and slot.Message == text then
			dismiss(slot)
			break
		end
	end
	local chosen: ToastSlot? = nil
	if activeCount() >= MAX_VISIBLE then
		local oldest: ToastSlot? = nil
		for _, slot in slots do
			if slot.Active and (oldest == nil or slot.ShownAt < oldest.ShownAt) then
				oldest = slot
			end
		end
		if oldest ~= nil then
			dismiss(oldest)
		end
	end
	for _, slot in slots do
		if not slot.Active then
			chosen = slot
			break
		end
	end
	local slot = chosen
	if slot == nil then
		return
	end
	slot.Active = true
	slot.Message = text
	slot.ShownAt = os.clock()
	slot.Text.Text = text
	slot.Frame:SetAccent(LEVEL_ACCENT[level] or Color.Muted)
	if slot.IconHandle ~= nil then
		slot.IconHandle:Destroy()
	end
	slot.IconHandle = SpriteRenderer.CreateIcon(slot.Icon, LEVEL_ICON[level] or "Arrow")
	slot.Button.LayoutOrder = math.floor(os.clock() * 100) % 1000000
	slot.Button.Visible = true
	slot.Thread = task.delay(seconds or LEVEL_SECONDS[level] or 4, function()
		slot.Thread = nil
		dismiss(slot)
	end)
	if level == "Error" then
		AudioController.PlaySfx("UiError")
	end
end

-- Resposta de falha de um Request vira toast de erro.
function Toasts.Failure(failure: Types.Failure)
	Toasts.Show("Error", Toasts.ErrorText(failure.Error, failure.Message))
end

-- =====================================================================
-- Popup de recompensa
-- =====================================================================

local function summarize(popup: Types.RewardPopup): string
	local lines = Lookup.RewardLines(popup.Reward, popup.PremiumGems, Format.Number)
	local parts: { string } = {}
	for _, line in lines do
		table.insert(parts, line.Text)
	end
	if #parts == 0 then
		return Lookup.PopupTitle(popup.Title)
	end
	return `{Lookup.PopupTitle(popup.Title)}: {table.concat(parts, ", ")}`
end

local showNextPopup: () -> ()

-- O palco roda sempre atrás da UI; só a tela de resultado segura os popups de recompensa.
local function holdPopups(): boolean
	local view = StateController.GetBattle()
	return view ~= nil and view.Phase == "Result"
end

local function showPopupModal(popup: Types.RewardPopup)
	-- Heróis e pets viram retratos; o resto segue como linhas de texto.
	local units: { string } = {}
	local heroIds: { string } = popup.Reward.HeroIds or {}
	local petIds: { string } = popup.Reward.PetIds or {}
	for _, id in heroIds do
		table.insert(units, id)
	end
	for _, id in petIds do
		table.insert(units, id)
	end
	local rest: Types.RewardBundle = table.clone(popup.Reward)
	if #units > 0 then
		rest.HeroIds = nil
		rest.PetIds = nil
	end
	local lines = Lookup.RewardLines(rest, popup.PremiumGems, Format.Number)
	local handle = PixelComponents.Modal({
		Title = Lookup.PopupTitle(popup.Title),
		Width = 520,
		-- Fechar (Continuar, toque fora ou Voltar) = visto: o servidor já pagou a recompensa e só avisa uma vez.
		-- Recolocar na fila fazia o popup (ex.: "Equipe inicial") reaparecer depois de uma batalha.
		OnClose = function()
			popupOpen = false
			task.defer(showNextPopup)
		end,
	})
	if handle == nil then
		popupOpen = false
		-- Sem ModalHost: não descarta em silêncio, avisa por toast.
		Toasts.Show("Success", summarize(popup))
		return
	end
	AudioController.PlaySfx("Reward")
	if #units > 0 then
		local row: Frame = New("Frame", {
			Name = "Units",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 150),
			LayoutOrder = 0,
		}, handle.Body)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
			Padding = UDim.new(0, 12),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, row)
		for index, id in units do
			local cell: Frame = New("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(112, 150),
				LayoutOrder = index,
			}, row)
			local back: Frame = New("Frame", {
				BackgroundColor3 = Color.Surface,
				Size = UDim2.fromOffset(112, 112),
				ClipsDescendants = true,
			}, cell)
			local hero = Lookup.Hero(id)
			local pet = Lookup.Pet(id)
			local rarity: string = if hero ~= nil then hero.Rarity elseif pet ~= nil then pet.Rarity else "Common"
			back.BackgroundColor3 = Lookup.RarityBackground(rarity)
			SpriteRenderer.CreatePortrait(back, id, nil)
			PixelComponents.Label(cell, Lookup.NameOf(id), "Body", {
				Position = UDim2.fromOffset(0, 114),
				Size = UDim2.fromOffset(112, 34),
				TextSize = Theme.TextSize.Small,
				AlignX = Enum.TextXAlignment.Center,
				Color = Lookup.RarityColor(rarity),
				Truncate = true,
			})
		end
	end
	if #lines == 0 and #units == 0 then
		PixelComponents.Label(handle.Body, "Recompensa recebida.", "Body", {
			AlignX = Enum.TextXAlignment.Center,
		})
	end
	for index, line in lines do
		local row: Frame = New("Frame", {
			Name = "Reward" .. index,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 44),
			LayoutOrder = index,
		}, handle.Body)
		local iconHolder: Frame = New("Frame", {
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 8, 0.5, 0),
			Size = UDim2.fromOffset(36, 36),
		}, row)
		SpriteRenderer.CreateIcon(iconHolder, line.Icon or "Gift")
		PixelComponents.Label(row, line.Text, "Body", {
			Position = UDim2.fromOffset(56, 0),
			Size = UDim2.new(1, -60, 1, 0),
			TextSize = Theme.TextSize.Body,
			Color = line.Color,
			Truncate = true,
		})
	end
	if popup.Reward.Soulbound == true then
		PixelComponents.Label(handle.Body, "Itens vinculados: não podem ser negociados.", "Muted", {
			Wrap = true,
			TextSize = Theme.TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
			LayoutOrder = 100,
		})
	end
	handle:AddButton("Continuar", "Primary", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

showNextPopup = function()
	if popupOpen or not ready or holdPopups() then
		return
	end
	local popup = table.remove(popupQueue, 1)
	if popup == nil then
		return
	end
	popupOpen = true
	showPopupModal(popup)
end

local function onRewardReceived(popup: Types.RewardPopup)
	local inBattle = ready and StateController.GetBattle() ~= nil
	local holding = ready and holdPopups()
	if popup.Source == "Gacha" or popup.Source == "PaidGacha" then
		Toasts.Show("Success", summarize(popup))
		return
	end
	-- A recompensa de fase já aparece na tela de resultado: sem toast nem popup duplicado.
	if popup.Source == "Story" and inBattle then
		return
	end
	table.insert(popupQueue, popup)
	if holding then
		-- A tela de resultado está aberta: o popup espera ela fechar. Só um toast curto.
		if popup.Source ~= "Badge" then
			Toasts.Show("Success", summarize(popup), 2.5)
		end
		return
	end
	showNextPopup()
end

-- =====================================================================
-- Ciclo de vida
-- =====================================================================

function Toasts.Init(root: Frame)
	local frame: Frame = New("Frame", {
		Name = "ToastStack",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 150),
		Size = UDim2.fromOffset(560, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	}, frame)
	container = frame
	for index = 1, POOL_SIZE do
		table.insert(slots, buildSlot(frame, index))
	end
	relayout()
	Viewport.Changed:Connect(relayout)
end

local function badgeMessage(badgeKey: string, titleId: string): string
	local def = BadgeCatalog.ById[badgeKey]
	local message = `Conquista desbloqueada: {if def ~= nil then def.Name else badgeKey}`
	if titleId ~= "" then
		message ..= ` (título {Lookup.TitleName(titleId)})`
	end
	return message
end

-- Mostra as conquistas que esperaram a tela de resultado fechar.
local function flushBadgeToasts()
	if holdPopups() then
		return
	end
	for _, message in badgeToastQueue do
		Toasts.Show("Success", message, 5)
	end
	table.clear(badgeToastQueue)
end

-- Conecta os eventos já no Start (antes do carregamento): recompensas esperam na fila.
function Toasts.Start()
	StateController.Notified:Connect(function(notification: Types.Notification)
		Toasts.Show(notification.Level, notification.Text)
	end)
	StateController.BadgeAwarded:Connect(function(payload)
		if badgeToastShown[payload.BadgeKey] == true then
			return
		end
		badgeToastShown[payload.BadgeKey] = true
		AudioController.PlaySfx("Badge")
		local message = badgeMessage(payload.BadgeKey, payload.TitleId)
		if ready and holdPopups() then
			table.insert(badgeToastQueue, message)
		else
			Toasts.Show("Success", message, 5)
		end
	end)
	StateController.RewardReceived:Connect(onRewardReceived)
	StateController.BattleClosed:Connect(function()
		task.defer(flushBadgeToasts)
		task.defer(showNextPopup)
	end)
	StateController.BattleStarted:Connect(function()
		task.defer(flushBadgeToasts)
		task.defer(showNextPopup)
	end)
end

-- Depois do InitialState: libera a fila de popups.
function Toasts.SetReady()
	ready = true
	showNextPopup()
end

return Toasts
