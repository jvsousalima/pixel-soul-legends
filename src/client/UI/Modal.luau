--!strict
--[[
	Modal.luau — Diálogos modais pixel-art (Agente 5): Modal genérico e Confirm.

	- Desenhados na camada ModalHost (acima dos painéis). Toque fora fecha (se Closable); Voltar (B/Backspace)
	  fecha o do topo. Enquanto aberto, liga os contextos Menu/Block (sem andar, sem toque de movimento).
	- Altura segue o conteúdo até o limite do viewport; o corpo rola quando passa disso.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local Core = require("./PixelCore")
local Theme = require("./Theme")
local Viewport = require("./Viewport")
local InputActions = require("./InputActions")
local ModalHost = require("./ModalHost")
local AudioController = require("../Controllers/AudioController")
local GuiService = game:GetService("GuiService")

local Color = Theme.Color
local New = Core.New

local TITLE_HEIGHT = 40
local FOOTER_HEIGHT = 60
local CHROME = 16 + 16 + 20 -- bordas da moldura + padding + espaçamentos

export type ModalOptions = {
	Title: string,
	Width: number?,
	Closable: boolean?,
	OnClose: (() -> ())?,
	TitleColor: Color3?,
}

export type ModalHandle = {
	Root: TextButton,
	Body: ScrollingFrame,
	Footer: Frame,
	Trove: Trove.Trove,
	AddButton: (self: ModalHandle, text: string, variant: Core.ButtonVariant, onClick: () -> ()) -> Core.ButtonHandle,
	Close: (self: ModalHandle) -> (),
	IsOpen: (self: ModalHandle) -> boolean,
}

local Modal = {}

local openHandles: { [any]: boolean } = {}

function Modal.Open(options: ModalOptions): ModalHandle?
	local host = ModalHost.Get()
	if host == nil then
		warn("[Modal] ModalHost não registrado")
		return nil
	end
	local closable = options.Closable ~= false
	local trove = Trove.new()
	local open = true

	local scrim: TextButton = New("TextButton", {
		Name = "Modal",
		BackgroundColor3 = Color.Scrim,
		BackgroundTransparency = 0.35,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 10,
	}, host)
	trove:Add(scrim)

	local viewportWidth = Viewport.DesignSize().X
	local width = math.min(options.Width or 600, viewportWidth - 32)
	local frame = Core.PixelFrame(scrim, {
		Style = "Panel",
		Name = "Dialog",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(width, 200),
	})
	-- Capturar o toque dentro do diálogo para não fechar pelo scrim.
	local dialogBlocker: TextButton = New("TextButton", {
		Name = "Blocker",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromScale(1, 1),
	}, frame.Root)
	-- ZIndexBehavior Sibling: sem isto o bloqueador (criado depois) fica por cima e engole os cliques.
	dialogBlocker.ZIndex = 1
	frame.Content.ZIndex = 2
	frame.Root.ZIndex = 11
	local popScale: UIScale = New("UIScale", { Scale = 0.9 }, frame.Root)

	local content = frame.Content
	New("UIPadding", {
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
	}, content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 10),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	}, content)

	local title = Core.Label(content, options.Title, "Title", {
		Name = "Title",
		Size = UDim2.new(1, 0, 0, TITLE_HEIGHT),
		TextSize = Theme.TextSize.Large,
		AlignX = Enum.TextXAlignment.Center,
		LayoutOrder = 1,
		Truncate = true,
		Color = options.TitleColor or Color.BrassHi,
	})
	title.ZIndex = 12

	local body: ScrollingFrame = New("ScrollingFrame", {
		Name = "Body",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 80),
		CanvasSize = UDim2.fromOffset(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 10,
		ScrollBarImageColor3 = Color.BrassHi,
		LayoutOrder = 2,
		ZIndex = 12,
	}, content)
	local bodyList: UIListLayout = New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	}, body)
	New("UIPadding", { PaddingRight = UDim.new(0, 12) }, body)

	local footer: Frame = New("Frame", {
		Name = "Footer",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, FOOTER_HEIGHT),
		LayoutOrder = 3,
		ZIndex = 12,
	}, content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, 12),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, footer)

	local function relayout()
		if not open then
			return
		end
		local scale = Viewport.Scale()
		local maxHeight = Viewport.DesignSize().Y - 32
		local maxBody = math.max(80, maxHeight - TITLE_HEIGHT - FOOTER_HEIGHT - CHROME)
		local bodyHeight = math.clamp(bodyList.AbsoluteContentSize.Y / scale, 40, maxBody)
		body.Size = UDim2.new(1, 0, 0, bodyHeight)
		frame.Root.Size = UDim2.fromOffset(width, bodyHeight + TITLE_HEIGHT + FOOTER_HEIGHT + CHROME)
	end
	trove:Connect(bodyList:GetPropertyChangedSignal("AbsoluteContentSize"), relayout)
	trove:Add(Viewport.Changed:Connect(relayout))

	local releaseMenu = InputActions.PushMenu()
	local handle: ModalHandle
	local releaseBack: () -> () = function() end

	local function close()
		if not open then
			return
		end
		open = false
		openHandles[handle] = nil
		releaseMenu()
		releaseBack()
		AudioController.PlaySfx("UiClose")
		local onClose = options.OnClose
		trove:Destroy()
		if onClose ~= nil then
			onClose()
		end
	end

	if closable then
		releaseBack = InputActions.PushBack(close)
		trove:Connect(scrim.Activated, close)
	else
		releaseBack = InputActions.PushBack(function() end)
	end

	local buttonCount = 0
	handle = {
		Root = scrim,
		Body = body,
		Footer = footer,
		Trove = trove,
		AddButton = function(
			_self: ModalHandle,
			text: string,
			variant: Core.ButtonVariant,
			onClick: () -> ()
		): Core.ButtonHandle
			buttonCount += 1
			return Core.PixelButton(footer, {
				Text = text,
				Variant = variant,
				Size = UDim2.fromOffset(200, 52),
				LayoutOrder = buttonCount,
				OnClick = onClick,
			})
		end,
		Close = function(_self: ModalHandle)
			close()
		end,
		IsOpen = function(_self: ModalHandle)
			return open
		end,
	}

	openHandles[handle] = true
	AudioController.PlaySfx("UiOpen")
	Core.Tween(popScale, 0.14, { Scale = 1 }, Enum.EasingStyle.Back)
	relayout()
	task.defer(relayout)
	return handle
end

-- Fecha todos os modais abertos (ex.: começou uma batalha).
function Modal.AnyOpen(): boolean
	return next(openHandles) ~= nil
end

function Modal.CloseAll()
	local list: { any } = {}
	for handle in openHandles do
		table.insert(list, handle)
	end
	for _, handle in list do
		(handle :: ModalHandle):Close()
	end
end

-- Seleciona o primeiro botão do rodapé quando o jogador usa gamepad.
function Modal.FocusFooter(handle: ModalHandle)
	if Viewport.IsGamepad() then
		for _, child in handle.Footer:GetChildren() do
			if child:IsA("TextButton") then
				GuiService.SelectedObject = child
				return
			end
		end
	end
end

export type ConfirmOptions = {
	Title: string,
	Body: string,
	ConfirmText: string?,
	CancelText: string?,
	Danger: boolean?,
	OnConfirm: () -> (),
	OnCancel: (() -> ())?,
	Width: number?,
}

function Modal.Confirm(options: ConfirmOptions): ModalHandle?
	local handle = Modal.Open({ Title = options.Title, Width = options.Width or 560 })
	if handle == nil then
		return nil
	end
	local text = Core.Label(handle.Body, options.Body, "Body", {
		Wrap = true,
		TextSize = Theme.TextSize.Body,
		AlignX = Enum.TextXAlignment.Center,
	})
	text.ZIndex = 13
	if options.CancelText ~= "" then
		handle:AddButton(options.CancelText or "Cancelar", "Ghost", function()
			handle:Close()
			local onCancel = options.OnCancel
			if onCancel ~= nil then
				onCancel()
			end
		end)
	end
	handle:AddButton(
		options.ConfirmText or "Confirmar",
		if options.Danger == true then "Danger" else "Primary",
		function()
			handle:Close()
			options.OnConfirm()
		end
	)
	Modal.FocusFooter(handle)
	return handle
end

-- Mensagem informativa com um único botão.
function Modal.Message(title: string, body: string): ModalHandle?
	return Modal.Confirm({
		Title = title,
		Body = body,
		ConfirmText = "OK",
		CancelText = "",
		OnConfirm = function() end,
	})
end

return Modal
