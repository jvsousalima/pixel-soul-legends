--!strict
--[[
	RaidHud.luau — HUD de Raid durante a batalha (Agente 5, Wave 2).

	Barra de HP da Raid com a marca da Fase 2 (50%) e um mini placar de dano (Damage Meter) enxuto:
	top-3 no celular e top-4 no PC, com a minha posição sempre visível. Alimentado só por
	StateController.RaidProgressChanged (o servidor decide HP, fase e dano). Fica escondido fora de Raids.
	Montado dentro do frame de batalha do HUDController; a posição da barra acompanha a do chefe.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local ModesLogic = require("./ModesLogic")
local Format = require("./Format")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local BAR_WIDTH = 420
local METER_WIDTH = 210
local ROW_HEIGHT = 24
local MAX_ROWS = 4

type MeterWidgets = {
	Row: Frame,
	Fill: Frame,
	Name: TextLabel,
	Value: TextLabel,
}

local RaidHud = {}

local trove = Trove.new()
local mounted = false
local barRoot: Frame? = nil
local phaseLabel: TextLabel? = nil
local timeLabel: TextLabel? = nil
local hpBar: PixelComponents.BarHandle? = nil
local meterRoot: Frame? = nil
local meterRows: { MeterWidgets } = {}

function RaidHud.IsActive(): boolean
	return StateController.GetRaidProgress() ~= nil
end

local function maxRows(): number
	return if Viewport.IsCompact() then 3 else MAX_ROWS
end

local function applyLayout()
	local bar = barRoot
	if bar ~= nil then
		-- Mesma altura do chefe (o HUD esconde a barra do chefe durante a Raid).
		local compact = Viewport.IsCompact()
		bar.Position = UDim2.new(0.5, 0, 0, if compact then 130 else 104)
	end
	local meter = meterRoot
	if meter ~= nil then
		meter.Position = UDim2.new(1, -12, 0, 104)
	end
end

local function refresh(progress: Types.RaidProgressView?)
	local bar = barRoot
	local meter = meterRoot
	if bar == nil or meter == nil then
		return
	end
	if progress == nil then
		bar.Visible = false
		meter.Visible = false
		return
	end
	bar.Visible = true
	meter.Visible = true
	local hp = hpBar
	if hp ~= nil then
		hp:SetValue(ModesLogic.HpFraction(progress))
		hp:SetText(ModesLogic.HpText(progress))
		hp:SetColor(if ModesLogic.IsEnraged(progress) then Color.EmberHi else Color.Ember)
	end
	local phase = phaseLabel
	if phase ~= nil then
		phase.Text = ModesLogic.PhaseText(progress)
		phase.TextColor3 = if ModesLogic.IsEnraged(progress) then Color.EmberHi else Color.BrassHi
	end
	local clock = timeLabel
	if clock ~= nil then
		local left = math.max(0, GameConstants.Raid.TimeLimitSeconds - progress.ElapsedSeconds)
		clock.Text = Format.Clock(left)
		clock.TextColor3 = if left <= 30 then Color.EmberHi else Color.Ivory
	end

	local rows = ModesLogic.MeterRows(progress.Damage, Players.LocalPlayer.UserId, maxRows(), 11)
	for index, widgets in meterRows do
		local row = rows[index]
		widgets.Row.Visible = row ~= nil
		if row ~= nil then
			widgets.Name.Text = `{row.Rank}. {row.Name}`
			widgets.Name.TextColor3 = if row.IsMe then Color.BrassHi else Color.Ivory
			widgets.Value.Text = row.Text
			widgets.Fill.Size = UDim2.fromScale(math.max(0.04, row.Fraction), 1)
			widgets.Fill.BackgroundColor3 = if row.IsMe then Color.Brass else Color.TealDark
		end
	end
end

function RaidHud.Mount(battle: Frame)
	if mounted then
		return
	end
	mounted = true
	local bar: Frame = New("Frame", {
		Name = "RaidBar",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Size = UDim2.fromOffset(BAR_WIDTH, 60),
		Visible = false,
	}, battle)
	barRoot = bar
	phaseLabel = PixelComponents.Label(bar, "FASE 1", "Title", {
		Size = UDim2.new(0.5, 0, 0, 26),
		TextSize = TextSize.Small,
		Color = Color.BrassHi,
	})
	timeLabel = PixelComponents.Label(bar, "", "Number", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0.5, 0, 0, 26),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Right,
	})
	local barHolder: Frame = New("Frame", {
		Name = "HpHolder",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, 28),
		Size = UDim2.new(1, 0, 0, 28),
	}, bar)
	hpBar = PixelComponents.AnimatedBar(barHolder, {
		Size = UDim2.fromScale(1, 1),
		Color = Color.Ember,
		ShowText = true,
		Name = "RaidHp",
	})
	-- Marca da Fase 2: risco claro na fração configurada (padrão 50%).
	local fraction = GameConstants.Raid.Phase2HpFraction
	New("Frame", {
		Name = "Phase2Marker",
		BackgroundColor3 = Color.Ivory,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(fraction, 0, 0, -3),
		Size = UDim2.new(0, 4, 1, 6),
		ZIndex = 8,
	}, barHolder)

	local meter: Frame = New("Frame", {
		Name = "DamageMeter",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Size = UDim2.fromOffset(METER_WIDTH, MAX_ROWS * (ROW_HEIGHT + 2)),
		Visible = false,
	}, battle)
	meterRoot = meter
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 2),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, meter)
	for index = 1, MAX_ROWS do
		local row: Frame = New("Frame", {
			Name = "Row" .. index,
			BackgroundColor3 = Color.Ink,
			BackgroundTransparency = 0.25,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, ROW_HEIGHT),
			LayoutOrder = index,
			Visible = false,
		}, meter)
		local fill: Frame = New("Frame", {
			Name = "Fill",
			BackgroundColor3 = Color.TealDark,
			BorderSizePixel = 0,
			Size = UDim2.fromScale(0.04, 1),
		}, row)
		local name = PixelComponents.Label(row, "", "Body", {
			Position = UDim2.fromOffset(4, 0),
			Size = UDim2.new(0.62, -4, 1, 0),
			TextSize = TextSize.Small,
			Truncate = true,
		})
		name.ZIndex = 3
		local value = PixelComponents.Label(row, "", "Number", {
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -4, 0, 0),
			Size = UDim2.new(0.38, -4, 1, 0),
			TextSize = TextSize.Small,
			AlignX = Enum.TextXAlignment.Right,
		})
		value.ZIndex = 3
		PixelComponents.FitText(value, TextSize.Small, 8)
		table.insert(meterRows, { Row = row, Fill = fill, Name = name, Value = value })
	end
	applyLayout()
	trove:Add(Viewport.Changed:Connect(applyLayout))
	trove:Add(StateController.RaidProgressChanged:Connect(refresh))
	trove:Add(StateController.BattleClosed:Connect(function()
		refresh(nil)
	end))
	refresh(StateController.GetRaidProgress())
end

return RaidHud
