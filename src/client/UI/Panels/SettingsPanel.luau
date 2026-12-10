--!strict
--[[
	SettingsPanel.luau — Música, efeitos, animação de Summon, velocidade e Auto-Continue (Agente 5).

	Os volumes têm prévia imediata (AudioController.SetVolumes) e só persistem ao soltar o controle, para
	não inundar o servidor. A velocidade 3x e pular a animação dependem de gamepass (validado no servidor).
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local StateController = require("../../Controllers/StateController")
local AudioController = require("../../Controllers/AudioController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local PanelManager = require("../PanelManager")
local Requests = require("../Requests")
local Toasts = require("../Toasts")
local Theme = require("../Theme")

local TextSize = Theme.TextSize

local base: PanelBase.Handle? = nil

local function save(
	changes: {
		BattleSpeed: number?,
		AutoBattle: boolean?,
		AutoContinue: Types.AutoContinueMode?,
		SkipSummonAnimation: boolean?,
		MusicVolume: number?,
		SfxVolume: number?,
	},
	onFail: (() -> ())?
)
	Requests.Run(nil, function()
		return StateController.UpdateSettings(changes)
	end, nil, onFail)
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local scroll = PixelComponents.ScrollArea(content, { Name = "SettingsScroll", Gap = 10 })
	local settings = StateController.GetProfile().Settings
	local music = settings.MusicVolume
	local sfx = settings.SfxVolume

	local musicSlider = PixelComponents.Slider(scroll.Scroll, {
		Text = "Música",
		Min = 0,
		Max = 1,
		Step = 0.05,
		Value = music,
		LayoutOrder = 1,
		OnChanged = function(value: number)
			music = value
			AudioController.SetVolumes(music, sfx)
		end,
		OnCommit = function(value: number)
			music = value
			save({ MusicVolume = value }, nil)
		end,
	})
	local sfxSlider = PixelComponents.Slider(scroll.Scroll, {
		Text = "Efeitos",
		Min = 0,
		Max = 1,
		Step = 0.05,
		Value = sfx,
		LayoutOrder = 2,
		OnChanged = function(value: number)
			sfx = value
			AudioController.SetVolumes(music, sfx)
		end,
		OnCommit = function(value: number)
			sfx = value
			save({ SfxVolume = value }, nil)
		end,
	})

	local skip: PixelComponents.ToggleHandle
	skip = PixelComponents.Toggle(scroll.Scroll, {
		Text = "Pular animação de Summon",
		Description = "Exige o gamepass Skip Summon Animation.",
		Value = settings.SkipSummonAnimation,
		LayoutOrder = 3,
		OnChanged = function(value: boolean)
			if value and not StateController.OwnsGamepass("SkipSummonAnimation") then
				Toasts.Show("Warning", "Disponível com o gamepass Skip Summon Animation. Veja a Loja.")
				skip:Set(false)
				PanelManager.Open("Shop")
				return
			end
			save({ SkipSummonAnimation = value }, function()
				skip:Set(not value)
			end)
		end,
	})

	local auto: PixelComponents.ToggleHandle
	auto = PixelComponents.Toggle(scroll.Scroll, {
		Text = "Batalha automática",
		Description = "As Ultimates são usadas sozinhas. Não interrompe os golpes carregados dos chefes.",
		Value = settings.AutoBattle,
		LayoutOrder = 4,
		OnChanged = function(value: boolean)
			save({ AutoBattle = value }, function()
				auto:Set(not value)
			end)
		end,
	})

	PixelComponents.Label(scroll.Scroll, "Velocidade da batalha", "Title", {
		LayoutOrder = 5,
		TextSize = TextSize.Small,
	})
	local speedTabs = PixelComponents.Tabs(scroll.Scroll, {
		Tabs = { { Id = "1", Text = "1x" }, { Id = "2", Text = "2x" }, { Id = "3", Text = "3x" } },
		Initial = tostring(settings.BattleSpeed),
		Size = UDim2.new(1, 0, 0, 52),
		LayoutOrder = 6,
		OnSelect = function(id: string)
			local speed = tonumber(id) or 1
			if speed > StateController.MaxBattleSpeed() then
				Toasts.Show("Warning", "A velocidade 3x é um gamepass. Veja a Loja.")
				PanelManager.Open("Shop")
				local handle = base
				if handle ~= nil then
					handle.Invalidate()
				end
				return
			end
			save({ BattleSpeed = speed }, nil)
		end,
	})

	PixelComponents.Label(scroll.Scroll, "Ao vencer uma batalha", "Title", {
		LayoutOrder = 7,
		TextSize = TextSize.Small,
	})
	local continueTabs = PixelComponents.Tabs(scroll.Scroll, {
		Tabs = {
			{ Id = "Off", Text = "Parar" },
			{ Id = "Repeat", Text = "Repetir" },
			{ Id = "Next", Text = "Próximo" },
		},
		Initial = settings.AutoContinue,
		Size = UDim2.new(1, 0, 0, 52),
		LayoutOrder = 8,
		OnSelect = function(id: string)
			local mode: Types.AutoContinueMode = "Off"
			if id == "Repeat" then
				mode = "Repeat"
			elseif id == "Next" then
				mode = "Next"
			end
			save({ AutoContinue = mode }, nil)
		end,
	})

	local function redraw()
		local current = StateController.GetProfile().Settings
		music = current.MusicVolume
		sfx = current.SfxVolume
		musicSlider:Set(music)
		sfxSlider:Set(sfx)
		skip:Set(current.SkipSummonAnimation)
		auto:Set(current.AutoBattle)
		speedTabs:Select(tostring(current.BattleSpeed), true)
		continueTabs:Select(current.AutoContinue, true)
	end

	base = PanelBase.new(trove, {
		Sections = { "Settings" },
		Redraw = redraw,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "Settings",
	Title = "Configurações",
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
