--!strict
--[[
	PanelManager.luau — Abre, fecha e empilha os painéis (Agente 5).

	- Uma janela só (moldura dourada) hospeda o conteúdo do painel do topo da pilha; os painéis são
	  montados na 1ª abertura (Mount) e depois só alternam Visible. Abrir um painel por cima de outro
	  (Open sem Replace) empilha; Voltar/B/Backspace/toque fora desempilha.
	- Enquanto a pilha não está vazia: contextos Menu+Block ligados (sem andar) e controles de toque
	  padrão escondidos (InputActions.PushMenu).
	- Painel em tela quase cheia no celular (Viewport.PanelSize) e tamanho fixo máximo no PC.
	- Gamepad: SelectedObject vai para o primeiro botão selecionável ao abrir.
]]

local GuiService = game:GetService("GuiService")

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local Signal = require("@game/ReplicatedStorage/Shared/Modules/Signal")
local ClientTypes = require("../ClientTypes")
local AudioController = require("../Controllers/AudioController")
local PixelComponents = require("./PixelComponents")
local InputActions = require("./InputActions")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

type PanelId = ClientTypes.PanelId

type PanelEntry = {
	Module: ClientTypes.PanelModule,
	Container: Frame?,
	Trove: Trove.Trove,
	Failed: boolean,
}

export type OpenOptions = {
	-- true: fecha tudo antes de abrir (navegação por atalho/menu). Padrão false: empilha.
	Replace: boolean?,
}

local New = PixelComponents.New

local entries: { [string]: PanelEntry } = {}
local stack: { string } = {}

local scrim: TextButton? = nil
local closeHandle: PixelComponents.ButtonHandle? = nil
local window: PixelComponents.FrameHandle? = nil
local titleLabel: TextLabel? = nil
local bodyHolder: Frame? = nil
local backButton: PixelComponents.ButtonHandle? = nil
local windowScale: UIScale? = nil
local releaseMenu: (() -> ())? = nil
local releaseBack: (() -> ())? = nil
local previousSelection: GuiObject? = nil

local opened: Signal.Signal<PanelId> = Signal.new()
local closed: Signal.Signal<PanelId> = Signal.new()
local stackChanged: Signal.Signal<> = Signal.new()

local PanelManager = {}

PanelManager.Opened = opened
PanelManager.Closed = closed
PanelManager.StackChanged = stackChanged

-- Executa o ciclo de vida do painel isolado: um painel quebrado não derruba a UI.
local function guarded(label: string, fn: () -> ()): boolean
	return (
		xpcall(fn, function(err: unknown): unknown
			warn(`[PanelManager] {label} falhou:\n{debug.traceback(tostring(err), 2)}`)
			return err
		end)
	)
end

local function top(): string?
	return stack[#stack]
end

local function resize()
	local handle = window
	if handle == nil then
		return
	end
	local size = Viewport.PanelSize()
	handle.Root.Size = UDim2.fromOffset(size.X, size.Y)
	local close = closeHandle
	if close ~= nil then
		close.Button.Size = UDim2.fromOffset(math.max(60, Viewport.MinTouch()), 52)
	end
end

local function focusFirst(container: Instance)
	if not Viewport.IsGamepad() then
		return
	end
	for _, descendant in container:GetDescendants() do
		if descendant:IsA("GuiButton") and descendant.Visible and descendant.Selectable then
			GuiService.SelectedObject = descendant
			return
		end
	end
end

local function showEntry(id: string)
	local entry = entries[id]
	if entry == nil then
		return
	end
	local holder = bodyHolder
	local titleText = titleLabel
	if holder == nil or titleText == nil then
		return
	end
	if entry.Container == nil and not entry.Failed then
		local container: Frame = New("Frame", {
			Name = id,
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Visible = false,
		}, holder)
		local ok = guarded(`Mount de {id}`, function()
			entry.Module.Mount(container, entry.Trove)
		end)
		if ok then
			entry.Container = container
		else
			entry.Failed = true
			container:Destroy()
		end
	end
	local container = entry.Container
	titleText.Text = entry.Module.Title
	if container == nil then
		titleText.Text = entry.Module.Title .. " (erro)"
		return
	end
	container.Visible = true
	local onOpen = entry.Module.OnOpen
	if onOpen ~= nil then
		guarded(`OnOpen de {id}`, onOpen)
	end
	focusFirst(container)
end

local function hideEntry(id: string)
	local entry = entries[id]
	if entry == nil then
		return
	end
	local container = entry.Container
	if container ~= nil then
		container.Visible = false
	end
	local onClose = entry.Module.OnClose
	if onClose ~= nil then
		guarded(`OnClose de {id}`, onClose)
	end
end

local function refreshChrome()
	local scrimFrame = scrim
	local back = backButton
	if scrimFrame ~= nil then
		scrimFrame.Visible = #stack > 0
	end
	local win = window
	if win ~= nil then
		win.Root.Visible = #stack > 0
	end
	if back ~= nil then
		back.Button.Visible = #stack > 1
	end
end

local function enterMenuState()
	if releaseMenu == nil then
		releaseMenu = InputActions.PushMenu()
		releaseBack = InputActions.PushBack(function()
			PanelManager.Close()
		end)
		previousSelection = GuiService.SelectedObject
		local scale = windowScale
		if scale ~= nil then
			scale.Scale = 0.94
			PixelComponents.Tween(scale, 0.14, { Scale = 1 }, Enum.EasingStyle.Back)
		end
		AudioController.PlaySfx("UiOpen")
	end
end

local function leaveMenuState()
	local release = releaseMenu
	if release ~= nil then
		release()
		releaseMenu = nil
	end
	local back = releaseBack
	if back ~= nil then
		back()
		releaseBack = nil
	end
	if Viewport.IsGamepad() then
		GuiService.SelectedObject = previousSelection
	end
	AudioController.PlaySfx("UiClose")
end

-- Monta scrim, janela e cabeçalho dentro do Root da ScreenGui de painéis.
function PanelManager.Init(root: Frame, scrimRoot: Frame)
	local scrimButton: TextButton = New("TextButton", {
		Name = "Scrim",
		BackgroundColor3 = Theme.Color.Scrim,
		BackgroundTransparency = 0.45,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Selectable = false,
	}, scrimRoot)
	scrim = scrimButton
	scrimButton.Activated:Connect(function()
		PanelManager.Close()
	end)

	local frame = PixelComponents.PixelFrame(root, {
		Style = "Panel",
		Name = "Window",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
	})
	window = frame
	-- O toque dentro da janela não deve fechar pelo scrim.
	New("TextButton", {
		Name = "Blocker",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Selectable = false,
		Size = UDim2.fromScale(1, 1),
	}, frame.Root)
	frame.Content.Parent = nil
	frame.Content.Parent = frame.Root
	windowScale = New("UIScale", { Scale = 1 }, frame.Root)

	local headerHeight = math.max(Theme.Metric.HeaderHeight, 60)
	local header: Frame = New("Frame", {
		Name = "Header",
		Size = UDim2.new(1, 0, 0, headerHeight),
		BackgroundColor3 = Theme.Color.Brass,
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
	}, frame.Content)
	-- Faixa de título dourada com brilho no topo e fio de tinta embaixo.
	New("Frame", {
		Name = "BandHighlight",
		BackgroundColor3 = Theme.Color.BrassHi,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 4),
	}, header)
	titleLabel = PixelComponents.Label(header, "", "Title", {
		Name = "Title",
		Position = UDim2.fromOffset(12, 0),
		Size = UDim2.new(1, -230, 1, 0),
		TextSize = Theme.TextSize.Large,
		Truncate = true,
		Color = Theme.Color.Ink,
	})
	-- Texto de tinta sobre a faixa dourada: o contorno de tinta do Label "Title" o transformava num borrão.
	local titleStroke = (titleLabel :: TextLabel):FindFirstChildOfClass("UIStroke")
	if titleStroke ~= nil then
		titleStroke:Destroy()
	end
	backButton = PixelComponents.PixelButton(header, {
		Text = "Voltar",
		Variant = "Ghost",
		Name = "Back",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -90, 0.5, 0),
		Size = UDim2.fromOffset(120, 52),
		OnClick = function()
			PanelManager.Close()
		end,
	})
	local backHandle = backButton :: PixelComponents.ButtonHandle
	backHandle.Button.Visible = false
	local close = PixelComponents.PixelButton(header, {
		Text = "X",
		Variant = "Danger",
		Name = "Close",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -8, 0.5, 0),
		Size = UDim2.fromOffset(60, 52),
		OnClick = function()
			PanelManager.CloseAll()
		end,
	})
	close.Label.TextColor3 = Theme.Color.Ivory
	close.Label.FontFace = Theme.Font.BodyBold
	close.Label.TextSize = Theme.TextSize.Heading
	closeHandle = close
	-- Fio de tinta sob a faixa de título.
	New("Frame", {
		Name = "Divider",
		BackgroundColor3 = Theme.Color.Ink,
		Position = UDim2.fromOffset(0, headerHeight),
		Size = UDim2.new(1, 0, 0, 4),
	}, frame.Content)
	bodyHolder = New("Frame", {
		Name = "Body",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(8, headerHeight + 8),
		Size = UDim2.new(1, -16, 1, -(headerHeight + 18)),
	}, frame.Content)

	frame.Root.Visible = false
	resize()
	Viewport.Changed:Connect(resize)
end

function PanelManager.Register(module: ClientTypes.PanelModule)
	assert(entries[module.Id] == nil, "painel duplicado: " .. module.Id)
	entries[module.Id] = { Module = module, Container = nil, Trove = Trove.new(), Failed = false }
end

function PanelManager.IsRegistered(id: PanelId): boolean
	return entries[id] ~= nil
end

function PanelManager.Top(): PanelId?
	return top() :: any
end

function PanelManager.IsOpen(id: PanelId): boolean
	return table.find(stack, id) ~= nil
end

function PanelManager.AnyOpen(): boolean
	return #stack > 0
end

function PanelManager.Open(id: PanelId, options: OpenOptions?)
	if entries[id] == nil then
		warn("[PanelManager] painel não registrado: " .. id)
		return
	end
	if top() == id then
		return
	end
	local replace = options ~= nil and options.Replace == true
	local previous = top()
	if previous ~= nil then
		hideEntry(previous)
	end
	if replace then
		for index = #stack, 1, -1 do
			local closedId = stack[index]
			table.remove(stack, index)
			if closedId ~= previous then
				closed:Fire(closedId :: any)
			end
		end
		if previous ~= nil then
			closed:Fire(previous :: any)
		end
	else
		local existing = table.find(stack, id)
		if existing ~= nil then
			table.remove(stack, existing)
		end
	end
	table.insert(stack, id)
	enterMenuState()
	refreshChrome()
	showEntry(id)
	opened:Fire(id)
	stackChanged:Fire()
end

-- Fecha o painel do topo (volta ao anterior da pilha, se houver).
function PanelManager.Close()
	local current = top()
	if current == nil then
		return
	end
	hideEntry(current)
	table.remove(stack, #stack)
	closed:Fire(current :: any)
	local below = top()
	if below ~= nil then
		showEntry(below)
	else
		leaveMenuState()
	end
	refreshChrome()
	stackChanged:Fire()
end

function PanelManager.CloseAll()
	while #stack > 0 do
		PanelManager.Close()
	end
end

-- Atalhos dos painéis: o mesmo atalho fecha; outro painel substitui o atual.
function PanelManager.Toggle(id: PanelId)
	if top() == id then
		PanelManager.CloseAll()
	else
		PanelManager.Open(id, { Replace = true })
	end
end

return PanelManager
