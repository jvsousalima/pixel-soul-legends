--!strict
--[[
	ModesWidgets.luau — Blocos visuais compartilhados das abas de Modos (Agente 5, Wave 2).

	Cartões com altura automática (texto nunca é cortado), linhas de botões com alvo de toque mínimo,
	estado "indisponível" com botão Tentar de novo e a interface comum das abas.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local PixelComponents = require("./PixelComponents")
local Theme = require("./Theme")
local Viewport = require("./Viewport")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

export type TabHandle = {
	Root: Frame,
	Show: () -> (),
	Hide: () -> (),
}

local ModesWidgets = {}

-- Altura de botão: >= alvo de toque mínimo em qualquer tela.
function ModesWidgets.ButtonHeight(): number
	return math.max(52, Viewport.MinTouch())
end

function ModesWidgets.Clear(container: Instance)
	for _, child in container:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

-- Cartão com altura automática: filhos empilhados em coluna (use LayoutOrder).
function ModesWidgets.AutoCard(parent: Instance, order: number, accent: Color3): Frame
	local card: Frame = New("Frame", {
		Name = "Card",
		BackgroundColor3 = Color.Surface,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = order,
	}, parent)
	New("UIStroke", {
		Color = accent,
		Thickness = 3,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, card)
	New("UIPadding", {
		PaddingLeft = UDim.new(0, 10),
		PaddingRight = UDim.new(0, 10),
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
	}, card)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, card)
	return card
end

-- Texto com quebra automática de linha, em coluna.
function ModesWidgets.Text(
	parent: Instance,
	text: string,
	kind: PixelComponents.LabelKind,
	order: number,
	color: Color3?,
	size: number?
): TextLabel
	return PixelComponents.Label(parent, text, kind, {
		LayoutOrder = order,
		Wrap = true,
		Color = color,
		TextSize = size or TextSize.Small,
	})
end

-- Linha horizontal de altura fixa (botões lado a lado, rótulo + valor).
function ModesWidgets.Row(parent: Instance, order: number, height: number, gap: number?): Frame
	local row: Frame = New("Frame", {
		Name = "Row",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, height),
		LayoutOrder = order,
	}, parent)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, gap or 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, row)
	return row
end

-- Botão que divide a linha em `count` partes iguais.
function ModesWidgets.SplitButton(
	row: Instance,
	count: number,
	order: number,
	text: string,
	variant: PixelComponents.ButtonVariant,
	onClick: () -> ()
): PixelComponents.ButtonHandle
	local gap = 8
	return PixelComponents.PixelButton(row, {
		Text = text,
		Variant = variant,
		LayoutOrder = order,
		Size = UDim2.new(1 / count, -gap * (count - 1) / count, 0, ModesWidgets.ButtonHeight()),
		OnClick = onClick,
	})
end

-- "Carregando..." / "Indisponível" com botão de nova tentativa. Retorna o contêiner.
function ModesWidgets.StateBox(
	parent: Instance,
	order: number,
	text: string,
	retryText: string?,
	onRetry: (() -> ())?
): Frame
	local card = ModesWidgets.AutoCard(parent, order, Color.Muted)
	ModesWidgets.Text(card, text, "Muted", 1, nil, TextSize.Body)
	if retryText ~= nil and onRetry ~= nil then
		local row = ModesWidgets.Row(card, 2, ModesWidgets.ButtonHeight())
		PixelComponents.PixelButton(row, {
			Text = retryText,
			Variant = "Secondary",
			Size = UDim2.fromOffset(240, ModesWidgets.ButtonHeight()),
			OnClick = onRetry,
		})
	end
	return card
end

-- Laço de 1 s ligado ao ciclo de vida da aba: Start no Show, Stop no Hide e no Trove.
function ModesWidgets.Ticker(trove: Trove.Trove, seconds: number, step: () -> ()): { Start: () -> (), Stop: () -> () }
	local thread: thread? = nil
	local function stop()
		local current = thread
		if current ~= nil then
			task.cancel(current)
			thread = nil
		end
	end
	trove:Add(stop)
	return {
		Start = function()
			stop()
			thread = task.spawn(function()
				while true do
					task.wait(seconds)
					step()
				end
			end)
		end,
		Stop = stop,
	}
end

return ModesWidgets
