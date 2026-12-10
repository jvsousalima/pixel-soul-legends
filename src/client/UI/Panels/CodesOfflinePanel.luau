--!strict
--[[
	CodesOfflinePanel.luau — Códigos promocionais e recompensa offline (Agente 5).

	A validação do código (existência, nível, capítulo, validade, uso único) é toda do servidor; aqui só
	se mostra o erro dele. O requisito exibido é o genérico (Nível + Capítulo): o catálogo de códigos
	nunca vai ao cliente. A recompensa offline mostra o teto de 12h (18h com VIP).
]]

local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local OfflineModal = require("../OfflineModal")
local Requests = require("../Requests")
local Toasts = require("../Toasts")
local Format = require("../Format")
local Theme = require("../Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local base: PanelBase.Handle? = nil

local function mount(content: GuiObject, trove: Trove.Trove)
	local scroll = PixelComponents.ScrollArea(content, { Name = "CodesScroll", Gap = 10 })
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

	label("Códigos", "Title", Color.BrassHi)
	local levels: { string } = {}
	for _, level in GameConstants.Codes.MilestoneLevels do
		table.insert(levels, tostring(level))
	end
	label(
		`Alguns códigos exigem nível e capítulo da campanha (marcos em {table.concat(levels, ", ")}). O servidor confirma o requisito e mostra o motivo se faltar algo. Cada código vale uma vez por conta e rende itens vinculados.`,
		"Muted",
		nil
	)

	order += 1
	local inputRow: Frame = New("Frame", {
		Name = "CodeRow",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 64),
		LayoutOrder = order,
	}, scroll.Scroll)
	local inputFrame = PixelComponents.PixelFrame(inputRow, {
		Style = "Inset",
		Size = UDim2.new(1, -190, 1, 0),
	})
	local box: TextBox = New("TextBox", {
		Name = "CodeInput",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		PlaceholderText = "Digite o código",
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = TextSize.Body,
		MaxVisibleGraphemes = GameConstants.Codes.MaxCodeLength,
		SelectionImageObject = Theme.SelectionImage(),
	}, inputFrame.Content)
	Theme.Tagged(box, Theme.Tag.Input)
	local redeem: PixelComponents.ButtonHandle
	local function submit()
		local stripped = string.gsub(box.Text, "%s+", "")
		local code = string.upper(stripped)
		if code == "" then
			Toasts.Show("Warning", "Digite um código.")
			return
		end
		if #code > GameConstants.Codes.MaxCodeLength then
			Toasts.Show("Warning", "Código longo demais.")
			return
		end
		Requests.Run(redeem, function()
			return NetworkClient.RedeemCode(code)
		end, function()
			box.Text = ""
		end, nil)
	end
	redeem = PixelComponents.PixelButton(inputRow, {
		Text = "Resgatar",
		Variant = "Primary",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(180, 60),
		OnClick = submit,
	})
	trove:Connect(box.FocusLost, function(enterPressed: boolean)
		if enterPressed then
			submit()
		end
	end)

	label("Recompensa offline", "Title", Color.BrassHi)
	local offlineLabel = PixelComponents.Label(scroll.Scroll, "", "Body", {
		LayoutOrder = 100,
		Wrap = true,
		TextSize = TextSize.Small,
	})
	local collect: PixelComponents.ButtonHandle
	collect = PixelComponents.PixelButton(scroll.Scroll, {
		Text = "Ver recompensa offline",
		Variant = "Secondary",
		Size = UDim2.fromOffset(320, 56),
		LayoutOrder = 101,
		OnClick = function()
			OfflineModal.Show()
		end,
	})

	local function redraw()
		local offline = StateController.GetOffline()
		local cap = GameConstants.Economy.OfflineCapSeconds
		local vipCap = cap + GameConstants.Economy.VipOfflineBonusSeconds
		local capText = `Teto: {Format.Duration(cap)} (VIP: {Format.Duration(vipCap)}).`
		if offline ~= nil then
			offlineLabel.Text =
				`Você tem uma recompensa de {Format.Duration(offline.SecondsAway)} esperando. {capText}`
		else
			offlineLabel.Text =
				`Nenhuma recompensa offline pendente. Ela se acumula enquanto você está fora. {capText}`
		end
		collect:SetEnabled(offline ~= nil)
	end

	base = PanelBase.new(trove, {
		Sections = { "Currencies" },
		Redraw = redraw,
		WatchSession = true,
	})
	trove:Add(StateController.OfflineChanged:Connect(function()
		local handle = base
		if handle ~= nil then
			handle.Invalidate()
		end
	end))
end

local panel: ClientTypes.PanelModule = {
	Id = "CodesOffline",
	Title = "Códigos e offline",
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
