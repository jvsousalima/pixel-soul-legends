--!strict
--[[
	PixelComponents.luau — Fachada única dos componentes pixel-art (Agente 5).

	Reúne PixelCore (texto, moldura, botão, barra, badge, tooltip), PixelWidgets (CurrencyPill, UnitCard,
	Tabs, Toggle, Slider, EmptyState, ScrollArea, KeyHint, GridPager) e Modal (Modal, Confirm). Os painéis
	só precisam deste require.
]]

local Core = require("./PixelCore")
local Widgets = require("./PixelWidgets")
local Modal = require("./Modal")

export type LabelKind = Core.LabelKind
export type LabelOptions = Core.LabelOptions
export type FrameStyle = Core.FrameStyle
export type FrameOptions = Core.FrameOptions
export type FrameHandle = Core.FrameHandle
export type ButtonVariant = Core.ButtonVariant
export type ButtonOptions = Core.ButtonOptions
export type ButtonHandle = Core.ButtonHandle
export type BarOptions = Core.BarOptions
export type BarHandle = Core.BarHandle
export type PillHandle = Core.PillHandle
export type ScrollOptions = Widgets.ScrollOptions
export type ScrollHandle = Widgets.ScrollHandle
export type CurrencyPillHandle = Widgets.CurrencyPillHandle
export type UnitCardOptions = Widgets.UnitCardOptions
export type UnitCardHandle = Widgets.UnitCardHandle
export type TabSpec = Widgets.TabSpec
export type TabsOptions = Widgets.TabsOptions
export type TabsHandle = Widgets.TabsHandle
export type ToggleOptions = Widgets.ToggleOptions
export type ToggleHandle = Widgets.ToggleHandle
export type SliderOptions = Widgets.SliderOptions
export type SliderHandle = Widgets.SliderHandle
export type PagerOptions = Widgets.PagerOptions
export type PagerHandle = Widgets.PagerHandle
export type ModalOptions = Modal.ModalOptions
export type ModalHandle = Modal.ModalHandle
export type ConfirmOptions = Modal.ConfirmOptions

local PixelComponents = {
	New = Core.New,
	Tag = Core.Tag,
	Tween = Core.Tween,
	PlaySfx = Core.PlaySfx,
	AddLayer = Core.AddLayer,
	Label = Core.Label,
	FitText = Core.FitText,
	PixelFrame = Core.PixelFrame,
	PixelButton = Core.PixelButton,
	AnimatedBar = Core.AnimatedBar,
	BadgePill = Core.BadgePill,
	AttachTooltip = Core.AttachTooltip,
	InfoButton = Core.InfoButton,
	ShowTooltip = Core.ShowTooltip,
	HideTooltip = Core.HideTooltip,
	ScrollArea = Widgets.ScrollArea,
	CurrencyPill = Widgets.CurrencyPill,
	UnitCard = Widgets.UnitCard,
	UnitCardSize = Widgets.UnitCardSize,
	Tabs = Widgets.Tabs,
	Toggle = Widgets.Toggle,
	Slider = Widgets.Slider,
	EmptyState = Widgets.EmptyState,
	KeyHint = Widgets.KeyHint,
	GridPager = Widgets.GridPager,
	Modal = Modal.Open,
	FocusFooter = Modal.FocusFooter,
	Confirm = Modal.Confirm,
	CloseAllModals = Modal.CloseAll,
	AnyModalOpen = Modal.AnyOpen,
	Message = Modal.Message,
}

return PixelComponents
