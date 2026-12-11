--!strict
--[[
	UIRoot.luau — Entrada única da UI (Agente 5).

	Init: nada que faça yield. Start (numa thread própria, ver Main.client): esconde a CoreGui que o jogo
	não usa, cria as ScreenGuis, mostra a tela de carregamento até o InitialState chegar e monta HUD,
	painéis e avisos.

	DisplayOrder: HUD 10 < Painéis 20 < Modais 40 < Avisos 50 < Carregamento 100.
	HUD, painéis, modais e avisos usam ScreenInsets = CoreUISafeInsets (nada fica sob notch/barra do celular);
	Scrim, modais e carregamento ficam em tela inteira (None). Todas com ResetOnSpawn = false.
	O palco 2D (PSL_Stage, ordem 1) é do Agente 4 e roda atrás de tudo.
]]

local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")

local ClientTypes = require("../ClientTypes")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local InputActions = require("./InputActions")
local HUDController = require("./HUDController")
local Toasts = require("./Toasts")
local ModalHost = require("./ModalHost")
local OfflineModal = require("./OfflineModal")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local TeamPanel = require("./Panels/TeamPanel")
local SummonPanel = require("./Panels/SummonPanel")
local ForgePanel = require("./Panels/ForgePanel")
local ModesPanel = require("./Panels/ModesPanel")
local GuildPanel = require("./Panels/GuildPanel")
local TradePanel = require("./Panels/TradePanel")
local AuctionPanel = require("./Panels/AuctionPanel")
local BadgesIndexPanel = require("./Panels/BadgesIndexPanel")
local QuestsLoginPanel = require("./Panels/QuestsLoginPanel")
local ShopPanel = require("./Panels/ShopPanel")
local PrivateServerPanel = require("./Panels/PrivateServerPanel")
local CodesOfflinePanel = require("./Panels/CodesOfflinePanel")
local SettingsPanel = require("./Panels/SettingsPanel")

local New = PixelComponents.New
local Color = Theme.Color

local SLOW_LOADING_SECONDS = 10

local started = false

local function guarded(label: string, fn: () -> ())
	local ok, err = pcall(function(): boolean
		fn()
		return true
	end)
	if not ok then
		warn(`[UIRoot] {label} falhou: {err}`)
	end
end

-- hudTop: a HUD sobe até a borda superior (ocupa a faixa da topbar da Roblox, que no centro/direita fica vazia);
-- os elementos do canto esquerdo se afastam sozinhos dos botões da Roblox (ver HUDController).
local function createGui(name: string, order: number, fullScreen: boolean?, hudTop: boolean?): ScreenGui
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local gui: ScreenGui = New("ScreenGui", {
		Name = name,
		DisplayOrder = order,
		ResetOnSpawn = false,
		IgnoreGuiInset = false, -- ScreenInsets é quem manda (IgnoreGuiInset = true somaria um deslocamento negativo)
		ScreenInsets = if fullScreen == true
			then Enum.ScreenInsets.None
			elseif hudTop == true then Enum.ScreenInsets.DeviceSafeInsets
			else Enum.ScreenInsets.CoreUISafeInsets,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, playerGui)
	Theme.Link(gui)
	return gui
end

local function hideCoreGui()
	for _, coreGui in
		{
			Enum.CoreGuiType.Backpack,
			Enum.CoreGuiType.EmotesMenu,
			Enum.CoreGuiType.PlayerList,
			Enum.CoreGuiType.Health,
		}
	do
		guarded("SetCoreGuiEnabled", function()
			StarterGui:SetCoreGuiEnabled(coreGui, false)
		end)
	end
end

-- Tela de carregamento: cobre tudo até o InitialState chegar.
local function buildLoading(): (ScreenGui, TextLabel)
	local gui = createGui("PSL_Loading", 100, true)
	local root = Viewport.BindRoot(gui, "Root")
	local backdrop: Frame = New("Frame", {
		Name = "Backdrop",
		BackgroundColor3 = Color.Ink,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
	}, root)
	PixelComponents.Label(backdrop, "PIXEL SOUL LEGENDS", "Title", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.38),
		Size = UDim2.fromOffset(900, 70),
		TextSize = Theme.TextSize.Display,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.BrassHi,
	})
	local bar = PixelComponents.AnimatedBar(backdrop, {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.55),
		Size = UDim2.fromOffset(420, 28),
		Color = Color.Teal,
		Name = "Loading",
	})
	local status = PixelComponents.Label(backdrop, "Carregando...", "Body", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.63),
		Size = UDim2.fromOffset(700, 30),
		AlignX = Enum.TextXAlignment.Center,
	})
	task.spawn(function()
		local fraction = 0.1
		while backdrop.Parent ~= nil do
			fraction = if fraction >= 0.9 then 0.1 else fraction + 0.2
			bar:SetValue(fraction)
			task.wait(0.4)
		end
	end)
	return gui, status
end

local UIRoot: ClientTypes.Controller = {
	Init = function() end,
	Start = function()
		if started then
			return
		end
		started = true
		hideCoreGui()

		local loadingGui, loadingStatus = buildLoading()
		local slowThread = task.delay(SLOW_LOADING_SECONDS, function()
			loadingStatus.Text = "Conexão lenta... ainda carregando seu perfil."
		end)

		local hudGui = createGui("PSL_HUD", 10, false, true)
		local panelsGui = createGui("PSL_Panels", 20)
		local scrimGui = createGui("PSL_Scrim", 19, true)
		local modalsGui = createGui("PSL_Modals", 40, true)
		local toastsGui = createGui("PSL_Toasts", 50)
		local hudRoot = Viewport.BindRoot(hudGui, "Root", false)
		local panelsRoot = Viewport.BindRoot(panelsGui, "Root")
		local scrimRoot = Viewport.BindRoot(scrimGui, "Root")
		local modalsRoot = Viewport.BindRoot(modalsGui, "Root")
		local toastsRoot = Viewport.BindRoot(toastsGui, "Root")
		ModalHost.Set(modalsRoot)

		-- Avisos escutam já agora: recompensas que chegam antes do perfil esperam na fila.
		guarded("Toasts", function()
			Toasts.Init(toastsRoot)
			Toasts.Start()
		end)

		StateController.WaitUntilReady()
		task.cancel(slowThread)

		guarded("InputActions", InputActions.Setup)
		guarded("HUD", function()
			HUDController.Mount(hudRoot)
		end)
		guarded("Panels", function()
			PanelManager.Init(panelsRoot, scrimRoot)
			for _, module in
				{
					TeamPanel,
					SummonPanel,
					ForgePanel,
					ModesPanel,
					GuildPanel,
					TradePanel,
					AuctionPanel,
					BadgesIndexPanel,
					QuestsLoginPanel,
					ShopPanel,
					PrivateServerPanel,
					CodesOfflinePanel,
					SettingsPanel,
				}
			do
				PanelManager.Register(module)
			end
		end)
		guarded("HUD.Start", HUDController.Start)
		Toasts.SetReady()
		loadingGui:Destroy()

		if StateController.GetOffline() ~= nil then
			guarded("Offline", OfflineModal.Show)
		end
	end,
}

return UIRoot
