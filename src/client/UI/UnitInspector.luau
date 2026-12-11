--!strict
--[[
	UnitInspector.luau — Inspetor visual da unidade/item escolhido (Agente 5).

	Coluna direita da BAG e do HEROES: quadro grande com borda grossa da cor da raridade e sprite ampliado
	(toggle BASE/AWAKENED quando há Awakening), cabeçalho com nome, tags, estrelas e PWR, grade de atributos
	em pills (com o ganho do próximo nível em verde), uma área "Extra" para o painel dono (evolução, Team-Up)
	e um rodapé fixo de botões. Sem paredão de texto: habilidades ficam numa seção curta no fim da rolagem.

	Só apresentação. Os números chegam do estado do servidor (perfil) e das fórmulas do CombatMath, como
	nas telas antigas; nenhuma regra de jogo nasce aqui.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../ClientTypes")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local BagLogic = require("./BagLogic")
local Format = require("./Format")
local GearData = require("./GearData")
local GearLogic = require("./GearLogic")
local ItemPicker = require("./ItemPicker")
local Lookup = require("./Lookup")
local TeamMath = require("./TeamMath")
local Theme = require("./Theme")
local UnitInfo = require("./UnitInfo")
local Viewport = require("./Viewport")

export type FormView = {
	Stats: { BagLogic.StatPill },
	Power: number,
	Level: number,
	Skills: { UnitInfo.Line },
}

export type Model = {
	Uid: string,
	Name: string,
	DefId: string,
	Kind: BagLogic.Kind,
	Rarity: string,
	RarityRank: number,
	Element: string,
	Role: string,
	MaxLevel: number,
	Awakened: boolean,
	Shiny: boolean,
	Base: FormView,
	AwakenedForm: FormView?, -- nil = o herói não tem Awakening
	Slots: { GearData.SlotView }?, -- só heróis: 4 de Gear + 1 de Crest (toque abre o seletor)
}

-- Gear ou Crest escolhido (ShowGear): cabeçalho, atributos atual -> próximo e passiva.
export type ItemModel = {
	Uid: string,
	Name: string,
	Rarity: string,
	RarityRank: number,
	IconKey: string,
	Tags: { string },
	Description: string,
	Rows: { GearLogic.StatRow },
	PassiveText: string?,
	PassiveNextText: string?,
}

export type Handle = {
	Root: Frame,
	-- Rodapé fixo (UIListLayout vertical): o painel dono cria as fileiras de botões aqui.
	Footer: Frame,
	-- Área entre os atributos e as habilidades, esvaziada a cada Show.
	Extra: Frame,
	Show: (self: Handle, model: Model) -> (),
	ShowItem: (self: Handle, info: BagLogic.ItemInfo, amountText: string) -> (),
	ShowGear: (self: Handle, model: ItemModel) -> (),
	ShowEmpty: (self: Handle, text: string) -> (),
	-- true quando o toggle está em AWAKENED.
	AwakenedView: (self: Handle) -> boolean,
	ClearFooter: (self: Handle) -> (),
	Destroy: (self: Handle) -> (),
}

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local GAIN_GREEN = Color3.fromHex("#4CD964")
local HEADER_HEIGHT = 164
local STAGE_SIZE = 112
local STAT_HEIGHT = 38
local STAT_GAP = 6
local MAX_STARS = 5
local SLOT_HEIGHT = 84

local UnitInspector = {}

-- Métricas do cabeçalho: quadro do sprite menor no celular, para sobrar largura ao texto.
local function refreshMetrics()
	if Viewport.IsCompact() then
		HEADER_HEIGHT = 150
		STAGE_SIZE = 80
	else
		HEADER_HEIGHT = 164
		STAGE_SIZE = 112
	end
end

-- ---------------------------------------------------------------------
-- Modelos (heróis e pets)
-- ---------------------------------------------------------------------

local function withForm(instance: Types.HeroInstance, awakened: boolean, level: number): Types.HeroInstance
	local copy: Types.HeroInstance = table.clone(instance)
	copy.Awakened = awakened
	copy.Level = level
	return copy
end

local function heroForm(instance: Types.HeroInstance, awakened: boolean): FormView?
	local current = withForm(instance, awakened, instance.Level)
	local stats = TeamMath.HeroStats(current)
	if stats == nil then
		return nil
	end
	local maxLevel = CombatMath.MaxHeroLevel(awakened)
	local nextStats: Types.StatBlock? = nil
	if instance.Level < maxLevel then
		nextStats = TeamMath.HeroStats(withForm(instance, awakened, instance.Level + 1))
	end
	return {
		Stats = BagLogic.StatPills(stats, nextStats),
		Power = CombatMath.PowerOfStats(stats),
		Level = instance.Level,
		Skills = UnitInfo.HeroSkills(instance, awakened),
	}
end

function UnitInspector.HeroModel(instance: Types.HeroInstance): Model?
	local def = HeroCatalog.ById[instance.HeroId]
	if def == nil then
		return nil
	end
	local base = heroForm(instance, false)
	if base == nil then
		return nil
	end
	local awakenedForm: FormView? = nil
	if def.AwakeningId ~= nil then
		awakenedForm = heroForm(instance, true)
	end
	-- Herói já despertado: a forma "base" mostrada é a atual; o toggle deixa comparar com a sem Awakening.
	return {
		Uid = instance.Uid,
		Name = def.Name,
		DefId = def.Id,
		Kind = "Hero",
		Rarity = def.Rarity :: string,
		RarityRank = Lookup.RarityRank(def.Rarity :: string),
		Element = def.Element :: string,
		Role = def.Role :: string,
		MaxLevel = CombatMath.MaxHeroLevel(instance.Awakened),
		Awakened = instance.Awakened,
		Shiny = false,
		Base = base,
		AwakenedForm = awakenedForm,
		Slots = GearData.HeroSlotViews(StateController.GetProfile(), instance),
	}
end

function UnitInspector.PetModel(instance: Types.PetInstance): Model?
	local def = PetCatalog.ById[instance.PetId]
	if def == nil then
		return nil
	end
	local stats = CombatMath.PetStatsAt(def, instance.Level, instance.IsShiny)
	local nextStats: Types.StatBlock? = nil
	if instance.Level < GameConstants.Progression.MaxPetLevel then
		nextStats = CombatMath.PetStatsAt(def, instance.Level + 1, instance.IsShiny)
	end
	return {
		Uid = instance.Uid,
		Name = def.Name,
		DefId = def.Id,
		Kind = "Pet",
		Rarity = def.Rarity :: string,
		RarityRank = Lookup.RarityRank(def.Rarity :: string),
		Element = def.Element :: string,
		Role = "",
		MaxLevel = GameConstants.Progression.MaxPetLevel,
		Awakened = false,
		Shiny = instance.IsShiny,
		Base = {
			Stats = BagLogic.StatPills(stats, nextStats),
			Power = CombatMath.PowerOfStats(stats),
			Level = instance.Level,
			Skills = UnitInfo.PetSkills(instance),
		},
		AwakenedForm = nil,
	}
end

-- ---------------------------------------------------------------------
-- Peças reutilizáveis
-- ---------------------------------------------------------------------

-- Etiqueta compacta que cresce com o texto.
local function tag(parent: Instance, text: string, color: Color3, order: number, iconKey: string?): Frame
	local holder: Frame = New("Frame", {
		Name = "Tag" .. order,
		BackgroundColor3 = color:Lerp(Color.Ink, 0.55),
		Size = UDim2.fromOffset(0, 28),
		AutomaticSize = Enum.AutomaticSize.X,
		LayoutOrder = order,
	}, parent)
	New("UIStroke", { Color = color, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, holder)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, holder)
	New("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 8) }, holder)
	if iconKey ~= nil then
		local icon: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(20, 20),
			LayoutOrder = 1,
		}, holder)
		SpriteRenderer.CreateIcon(icon, iconKey)
	end
	local label = PixelComponents.Label(holder, text, "Body", {
		Size = UDim2.fromOffset(0, 28),
		TextSize = TextSize.Small,
		LayoutOrder = 2,
	})
	label.AutomaticSize = Enum.AutomaticSize.X
	return holder
end

local function starRow(parent: Instance, rank: number, size: number, order: number): Frame
	local row: Frame = New("Frame", {
		Name = "Stars",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, size),
		AutomaticSize = Enum.AutomaticSize.X,
		LayoutOrder = order,
	}, parent)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, row)
	for index = 1, math.clamp(rank, 1, MAX_STARS) do
		local star: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(size, size),
			LayoutOrder = index,
		}, row)
		SpriteRenderer.CreateIcon(star, "Star")
	end
	return row
end

local function sectionTitle(parent: Instance, text: string, order: number): TextLabel
	return PixelComponents.Label(parent, text, "Title", {
		Size = UDim2.new(1, 0, 0, 28),
		TextSize = TextSize.Small,
		Color = Color.BrassHi,
		LayoutOrder = order,
	})
end

-- Barra de progresso com rótulo à esquerda (nível, cópias, custo). Devolve a linha.
function UnitInspector.ProgressRow(parent: Instance, label: string, ratio: number, text: string, order: number): Frame
	local row: Frame = New("Frame", {
		Name = "Progress_" .. label,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 30),
		LayoutOrder = order,
	}, parent)
	local name = PixelComponents.Label(row, label, "Muted", {
		Size = UDim2.new(0, 84, 1, 0),
		TextSize = TextSize.Small,
		Truncate = true,
	})
	PixelComponents.FitText(name, TextSize.Small, 12)
	local bar = PixelComponents.AnimatedBar(row, {
		Position = UDim2.fromOffset(90, 3),
		Size = UDim2.new(1, -90, 1, -6),
		Color = if ratio >= 1 then GAIN_GREEN else Color.Brass,
		ShowText = true,
		TextSize = TextSize.Small,
	})
	bar:SetValue(ratio, true)
	bar:SetText(text)
	return row
end

-- Fileira horizontal de botões dentro do rodapé fixo do inspetor.
function UnitInspector.FooterRow(inspector: Handle, height: number, order: number): Frame
	local row: Frame = New("Frame", {
		Name = "Row" .. order,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, math.max(height, Viewport.MinTouch())),
		LayoutOrder = order,
	}, inspector.Footer)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, row)
	return row
end

-- ---------------------------------------------------------------------
-- Inspetor
-- ---------------------------------------------------------------------

function UnitInspector.new(parent: Instance, trove: Trove.Trove): Handle
	local root: Frame = New("Frame", {
		Name = "Inspector",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, parent)
	local scrollHandle = PixelComponents.ScrollArea(root, { Name = "Body", Gap = 8, LayoutOrder = 1 })
	local scroll = scrollHandle.Scroll
	-- Rodapé fixo na base; o corpo rolável reserva exatamente a altura dele (nada fica sob os botões).
	local footer: Frame = New("Frame", {
		Name = "Footer",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		ZIndex = 2,
	}, root)
	local function fitBody()
		local scale = math.max(Viewport.Scale(), 0.01)
		local footerHeight = footer.AbsoluteSize.Y / scale
		local reserve = if footerHeight > 0 then footerHeight + 8 else 0
		scroll.Size = UDim2.new(1, 0, 1, -reserve)
	end
	footer:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitBody)
	task.defer(fitBody)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, footer)

	local extra: Frame = New("Frame", {
		Name = "Extra",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 50,
	})
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, extra)

	local awakenedView = false
	local shownUid = ""
	local current: Model? = nil
	local dynamic: { Instance } = {}
	local sprite: ClientTypes.SpriteHandle? = nil
	local render: () -> ()

	local function clearDynamic()
		local old = sprite
		if old ~= nil then
			old:Destroy()
			sprite = nil
		end
		for _, instance in dynamic do
			instance:Destroy()
		end
		table.clear(dynamic)
		for _, child in extra:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		extra.Parent = nil
	end

	local function track(instance: any): any
		table.insert(dynamic, instance)
		return instance
	end

	-- Cabeçalho: quadro com sprite à esquerda; nome, tags, estrelas e PWR à direita.
	local function buildHeader(model: Model, form: FormView, showAwakenedSprite: boolean)
		refreshMetrics()
		local rarityColor = Lookup.RarityColor(model.Rarity)
		local frame = PixelComponents.PixelFrame(scroll, {
			Style = "Panel",
			Name = "Header",
			Accent = rarityColor,
			Fill = Color.Deep,
			Size = UDim2.new(1, 0, 0, HEADER_HEIGHT),
			LayoutOrder = 1,
		})
		track(frame.Root)
		local stage: Frame = New("Frame", {
			Name = "Stage",
			BackgroundColor3 = Color.Night:Lerp(Lookup.RarityBackground(model.Rarity), 0.4),
			Position = UDim2.fromOffset(4, 4),
			Size = UDim2.new(0, STAGE_SIZE, 1, -8),
			ClipsDescendants = true,
		}, frame.Content)
		local spriteHolder: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(2, 2),
			Size = UDim2.new(1, -4, 1, -4),
		}, stage)
		sprite = SpriteRenderer.CreateSprite(spriteHolder, model.DefId, {
			Awakened = showAwakenedSprite,
			Shiny = model.Shiny,
		})
		local info: Frame = New("Frame", {
			Name = "Info",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(STAGE_SIZE + 14, 4),
			Size = UDim2.new(1, -(STAGE_SIZE + 18), 1, -8),
			ClipsDescendants = true,
		}, frame.Content)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, info)
		local name = PixelComponents.Label(info, model.Name, "Title", {
			Size = UDim2.new(1, 0, 0, 34),
			TextSize = TextSize.Large,
			Color = rarityColor,
			LayoutOrder = 1,
		})
		PixelComponents.FitText(name, TextSize.Large, 14)
		local tags: Frame = New("Frame", {
			Name = "Tags",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 2,
		}, info)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Wraps = true,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, tags)
		tag(tags, Lookup.RarityName(model.Rarity), rarityColor, 1, nil)
		tag(tags, Lookup.ElementName(model.Element), Lookup.ElementColor(model.Element), 2, model.Element)
		if model.Role ~= "" then
			tag(tags, Lookup.RoleName(model.Role), Color.Muted, 3, model.Role)
		end
		-- Estrelas e PWR na mesma linha, dentro do cabeçalho.
		local meta: Frame = New("Frame", {
			Name = "Meta",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 24),
			LayoutOrder = 3,
		}, info)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 10),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, meta)
		starRow(meta, model.RarityRank, 16, 1)
		local power = PixelComponents.Label(meta, `PWR {Format.Number(form.Power)}`, "Number", {
			Size = UDim2.fromOffset(0, 24),
			TextSize = TextSize.Small,
			Color = Color.BrassHi,
			LayoutOrder = 2,
		})
		power.AutomaticSize = Enum.AutomaticSize.X
	end

	local function buildStats(model: Model, form: FormView)
		local count = #form.Stats + 1
		local rows = math.ceil(count / 2)
		local grid: Frame = track(New("Frame", {
			Name = "Stats",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, rows * STAT_HEIGHT + (rows - 1) * STAT_GAP),
			LayoutOrder = 3,
		}, scroll))
		New("UIGridLayout", {
			CellSize = UDim2.new(0.5, -STAT_GAP / 2, 0, STAT_HEIGHT),
			CellPadding = UDim2.fromOffset(STAT_GAP, STAT_GAP),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, grid)
		local function cell(order: number, label: string, value: string, gain: string)
			local pill: Frame = New("Frame", {
				Name = "Stat_" .. label,
				BackgroundColor3 = Color.Night,
				LayoutOrder = order,
			}, grid)
			New(
				"UIStroke",
				{ Color = Color.SurfaceHi, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border },
				pill
			)
			local name = PixelComponents.Label(pill, label, "Muted", {
				Position = UDim2.fromOffset(8, 0),
				Size = UDim2.new(0.3, -8, 1, 0),
				TextSize = TextSize.Small,
			})
			PixelComponents.FitText(name, TextSize.Small, 12)
			local number = PixelComponents.Label(pill, value, "Body", {
				Position = UDim2.fromScale(0.3, 0),
				Size = UDim2.fromScale(0.4, 1),
				TextSize = TextSize.Small,
				AlignX = Enum.TextXAlignment.Right,
			})
			PixelComponents.FitText(number, TextSize.Small, 12)
			if gain ~= "" then
				local plus = PixelComponents.Label(pill, gain, "Body", {
					Position = UDim2.new(0.7, 4, 0, 0),
					Size = UDim2.new(0.3, -8, 1, 0),
					TextSize = TextSize.Small,
					Color = GAIN_GREEN,
				})
				PixelComponents.FitText(plus, TextSize.Small, 12)
			end
		end
		for index, stat in form.Stats do
			cell(index, stat.Label, stat.Value, stat.Gain)
		end
		cell(count, "NV", `{form.Level}/{model.MaxLevel}`, "")
	end

	-- 4 slots de Gear + 1 de Crest: ícone por raridade, nome curto; tocar abre o seletor de itens compatíveis.
	local function buildSlots(model: Model)
		local slots = model.Slots
		if slots == nil or #slots == 0 then
			return
		end
		local columns = if Viewport.IsCompact() then 3 else 5
		local rows = math.ceil(#slots / columns)
		local cellHeight = math.max(SLOT_HEIGHT, Viewport.MinTouch())
		local holder: Frame = track(New("Frame", {
			Name = "Equipment",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 4,
		}, scroll))
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, holder)
		sectionTitle(holder, "EQUIPAMENTO", 1)
		local grid: Frame = New("Frame", {
			Name = "Slots",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, rows * cellHeight + (rows - 1) * STAT_GAP),
			LayoutOrder = 2,
		}, holder)
		New("UIGridLayout", {
			CellSize = UDim2.new(1 / columns, -STAT_GAP * (columns - 1) / columns, 0, cellHeight),
			CellPadding = UDim2.fromOffset(STAT_GAP, STAT_GAP),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, grid)
		for index, view in slots do
			local filled = view.Uid ~= nil
			local accent = if filled then Lookup.RarityColor(view.Rarity) else Color.SurfaceHi
			local button: TextButton = New("TextButton", {
				Name = "Slot_" .. view.Slot,
				BackgroundTransparency = 1,
				Text = "",
				AutoButtonColor = false,
				LayoutOrder = index,
				SelectionImageObject = Theme.SelectionImage(),
			}, grid)
			local frame = PixelComponents.PixelFrame(button, {
				Style = "Card",
				Name = "Frame",
				Accent = accent,
				Fill = if filled then Color.Surface else Color.Deep,
				PadX = 0,
			})
			local title = GearLogic.SlotShort(view.Slot)
			if filled and view.Slot ~= "Crest" and view.Level > 0 then
				title = `{title} +{view.Level}`
			end
			local slotLabel = PixelComponents.Label(frame.Content, title, "Muted", {
				Position = UDim2.fromOffset(2, 2),
				Size = UDim2.new(1, -4, 0, 16),
				TextSize = 16,
				AlignX = Enum.TextXAlignment.Center,
			})
			PixelComponents.FitText(slotLabel, 16, 10)
			local iconHolder: Frame = New("Frame", {
				Name = "Icon",
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 20),
				Size = UDim2.fromOffset(32, 32),
			}, frame.Content)
			SpriteRenderer.CreateIcon(iconHolder, view.IconKey)
			if not filled then
				-- Slot vazio: ícone do slot esmaecido.
				for _, child in iconHolder:GetDescendants() do
					if child:IsA("Frame") then
						child.BackgroundTransparency = math.max(child.BackgroundTransparency, 0.7)
					end
				end
			end
			local nameLabel = PixelComponents.Label(
				frame.Content,
				if filled then GearLogic.ShortName(view.Name, 10) else "VAZIO",
				if filled then "Body" else "Muted",
				{
					Position = UDim2.new(0, 2, 1, -24),
					Size = UDim2.new(1, -4, 0, 20),
					TextSize = 16,
					AlignX = Enum.TextXAlignment.Center,
				}
			)
			PixelComponents.FitText(nameLabel, 16, 10)
			local heroUid = model.Uid
			button.Activated:Connect(function()
				PixelComponents.PlaySfx("UiClick")
				ItemPicker.PickItemForHero(heroUid, view.Slot)
			end)
		end
	end

	local function buildSkills(form: FormView)
		if #form.Skills == 0 then
			return
		end
		local holder: Frame = track(New("Frame", {
			Name = "Skills",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 60,
		}, scroll))
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, holder)
		sectionTitle(holder, "HABILIDADES", 1)
		UnitInfo.Render(holder, form.Skills, 2)
	end

	render = function()
		local model = current
		if model == nil then
			return
		end
		local old = sprite
		if old ~= nil then
			old:Destroy()
			sprite = nil
		end
		for _, instance in dynamic do
			instance:Destroy()
		end
		table.clear(dynamic)
		local form = if awakenedView and model.AwakenedForm ~= nil then model.AwakenedForm else model.Base
		buildHeader(model, form, awakenedView)
		if model.AwakenedForm ~= nil then
			local tabs = PixelComponents.Tabs(scroll, {
				Tabs = { { Id = "Base", Text = "BASE" }, { Id = "Awakened", Text = "AWAKENED" } },
				Initial = if awakenedView then "Awakened" else "Base",
				Size = UDim2.new(1, 0, 0, 40),
				LayoutOrder = 2,
				OnSelect = function(id: string)
					awakenedView = id == "Awakened"
					render()
				end,
			})
			tabs.Root.Name = "FormTabs"
			track(tabs.Root)
		end
		buildStats(model, form)
		buildSlots(model)
		extra.Parent = scroll
		buildSkills(form)
	end

	local function resetScroll()
		scroll.CanvasPosition = Vector2.zero
	end

	trove:Add(function()
		clearDynamic()
		root:Destroy()
	end)

	local handle: Handle
	handle = {
		Root = root,
		Footer = footer,
		Extra = extra,
		Show = function(_self: Handle, model: Model)
			clearDynamic()
			local sameUnit = shownUid == model.Uid
			if not sameUnit then
				awakenedView = model.Awakened and model.AwakenedForm ~= nil
				resetScroll()
			elseif model.AwakenedForm == nil then
				awakenedView = false
			end
			shownUid = model.Uid
			current = model
			render()
		end,
		ShowItem = function(_self: Handle, info: BagLogic.ItemInfo, amountText: string)
			clearDynamic()
			refreshMetrics()
			current = nil
			shownUid = "item:" .. info.Id
			awakenedView = false
			resetScroll()
			local frame = PixelComponents.PixelFrame(scroll, {
				Style = "Panel",
				Name = "ItemHeader",
				Accent = Color.Brass,
				Fill = Color.Deep,
				Size = UDim2.new(1, 0, 0, HEADER_HEIGHT),
				LayoutOrder = 1,
			})
			track(frame.Root)
			local iconStage: Frame = New("Frame", {
				BackgroundColor3 = Color.Night,
				Position = UDim2.fromOffset(4, 4),
				Size = UDim2.new(0, STAGE_SIZE, 1, -8),
			}, frame.Content)
			local iconHolder: Frame = New("Frame", {
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromOffset(88, 88),
			}, iconStage)
			SpriteRenderer.CreateIcon(iconHolder, info.IconKey)
			local name = PixelComponents.Label(frame.Content, info.Name, "Title", {
				Position = UDim2.fromOffset(STAGE_SIZE + 14, 12),
				Size = UDim2.new(1, -(STAGE_SIZE + 18), 0, 36),
				TextSize = TextSize.Large,
				Color = Color.BrassHi,
			})
			PixelComponents.FitText(name, TextSize.Large, 14)
			PixelComponents.Label(frame.Content, "VOCÊ TEM", "Muted", {
				Position = UDim2.fromOffset(STAGE_SIZE + 14, 54),
				Size = UDim2.new(1, -(STAGE_SIZE + 18), 0, 26),
				TextSize = TextSize.Small,
			})
			local amount = PixelComponents.Label(frame.Content, amountText, "Number", {
				Position = UDim2.fromOffset(STAGE_SIZE + 14, 82),
				Size = UDim2.new(1, -(STAGE_SIZE + 18), 0, 36),
				TextSize = TextSize.Large,
				Color = Color.Ivory,
			})
			PixelComponents.FitText(amount, TextSize.Large, 12)
			local description = PixelComponents.Label(scroll, info.Description, "Body", {
				Wrap = true,
				TextSize = TextSize.Small,
				LayoutOrder = 2,
			})
			track(description)
			local box = PixelComponents.PixelFrame(scroll, {
				Style = "Inset",
				Name = "WhereBox",
				Size = UDim2.fromScale(1, 0),
				LayoutOrder = 3,
			})
			box.Root.AutomaticSize = Enum.AutomaticSize.Y
			box.Content.AutomaticSize = Enum.AutomaticSize.Y
			box.Content.Position = UDim2.fromOffset(0, 0)
			box.Content.Size = UDim2.fromScale(1, 0)
			track(box.Root)
			New("UIListLayout", {
				FillDirection = Enum.FillDirection.Vertical,
				Padding = UDim.new(0, 4),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}, box.Content)
			New("UIPadding", {
				PaddingLeft = UDim.new(0, 10),
				PaddingRight = UDim.new(0, 8),
				PaddingTop = UDim.new(0, 8),
				PaddingBottom = UDim.new(0, 8),
			}, box.Content)
			sectionTitle(box.Content, "ONDE OBTER:", 1)
			for index, line in info.Where do
				PixelComponents.Label(box.Content, `- {line}`, "Body", {
					Wrap = true,
					TextSize = TextSize.Small,
					LayoutOrder = index + 1,
				})
			end
		end,
		ShowGear = function(_self: Handle, model: ItemModel)
			clearDynamic()
			refreshMetrics()
			current = nil
			local sameItem = shownUid == "gear:" .. model.Uid
			shownUid = "gear:" .. model.Uid
			awakenedView = false
			if not sameItem then
				resetScroll()
			end
			local rarityColor = Lookup.RarityColor(model.Rarity)
			local frame = PixelComponents.PixelFrame(scroll, {
				Style = "Panel",
				Name = "GearHeader",
				Accent = rarityColor,
				Fill = Color.Deep,
				Size = UDim2.new(1, 0, 0, HEADER_HEIGHT),
				LayoutOrder = 1,
			})
			track(frame.Root)
			local stage: Frame = New("Frame", {
				Name = "Stage",
				BackgroundColor3 = Color.Night:Lerp(Lookup.RarityBackground(model.Rarity), 0.4),
				Position = UDim2.fromOffset(4, 4),
				Size = UDim2.new(0, STAGE_SIZE, 1, -8),
				ClipsDescendants = true,
			}, frame.Content)
			local iconHolder: Frame = New("Frame", {
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromOffset(STAGE_SIZE - 24, STAGE_SIZE - 24),
			}, stage)
			SpriteRenderer.CreateIcon(iconHolder, model.IconKey)
			local info: Frame = New("Frame", {
				Name = "Info",
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(STAGE_SIZE + 14, 4),
				Size = UDim2.new(1, -(STAGE_SIZE + 18), 1, -8),
				ClipsDescendants = true,
			}, frame.Content)
			New("UIListLayout", {
				FillDirection = Enum.FillDirection.Vertical,
				Padding = UDim.new(0, 4),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}, info)
			local name = PixelComponents.Label(info, model.Name, "Title", {
				Size = UDim2.new(1, 0, 0, if Viewport.IsCompact() then 54 else 62),
				TextSize = TextSize.Body,
				Color = rarityColor,
				Wrap = true,
				LayoutOrder = 1,
			})
			PixelComponents.FitText(name, TextSize.Body, 12)
			local tags: Frame = New("Frame", {
				Name = "Tags",
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				LayoutOrder = 2,
			}, info)
			New("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				Wraps = true,
				Padding = UDim.new(0, 4),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}, tags)
			tag(tags, Lookup.RarityName(model.Rarity), rarityColor, 1, nil)
			for index, text in model.Tags do
				tag(tags, text, Color.Muted, index + 1, nil)
			end
			local meta: Frame = New("Frame", {
				Name = "Meta",
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 20),
				LayoutOrder = 3,
			}, info)
			starRow(meta, model.RarityRank, 16, 1)

			local order = 2
			if model.Description ~= "" then
				local description = PixelComponents.Label(scroll, model.Description, "Body", {
					Wrap = true,
					TextSize = TextSize.Small,
					LayoutOrder = order,
				})
				track(description)
			end
			order = 3
			if #model.Rows > 0 then
				local list: Frame = track(New("Frame", {
					Name = "GearStats",
					BackgroundTransparency = 1,
					Size = UDim2.fromScale(1, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					LayoutOrder = order,
				}, scroll))
				New("UIListLayout", {
					FillDirection = Enum.FillDirection.Vertical,
					Padding = UDim.new(0, STAT_GAP),
					SortOrder = Enum.SortOrder.LayoutOrder,
				}, list)
				for index, row in model.Rows do
					local pill: Frame = New("Frame", {
						Name = "GearStat_" .. row.Label,
						BackgroundColor3 = Color.Night,
						Size = UDim2.new(1, 0, 0, STAT_HEIGHT),
						LayoutOrder = index,
					}, list)
					New("UIStroke", {
						Color = Color.SurfaceHi,
						Thickness = 2,
						ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
					}, pill)
					local label = PixelComponents.Label(pill, row.Label, "Muted", {
						Position = UDim2.fromOffset(8, 0),
						Size = UDim2.new(0.3, -8, 1, 0),
						TextSize = TextSize.Small,
					})
					PixelComponents.FitText(label, TextSize.Small, 12)
					local currentLabel = PixelComponents.Label(pill, row.Current, "Body", {
						Position = UDim2.fromScale(0.3, 0),
						Size = UDim2.fromScale(0.3, 1),
						TextSize = TextSize.Small,
						AlignX = Enum.TextXAlignment.Right,
					})
					PixelComponents.FitText(currentLabel, TextSize.Small, 12)
					if row.Next ~= "" then
						local nextLabel = PixelComponents.Label(pill, `> {row.Next}`, "Body", {
							Position = UDim2.new(0.6, 6, 0, 0),
							Size = UDim2.new(0.4, -10, 1, 0),
							TextSize = TextSize.Small,
							Color = GAIN_GREEN,
						})
						PixelComponents.FitText(nextLabel, TextSize.Small, 12)
					end
				end
			end
			local passiveText = model.PassiveText
			if passiveText ~= nil then
				local box: Frame = track(New("Frame", {
					Name = "Passive",
					BackgroundTransparency = 1,
					Size = UDim2.fromScale(1, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					LayoutOrder = 4,
				}, scroll))
				New("UIListLayout", {
					FillDirection = Enum.FillDirection.Vertical,
					Padding = UDim.new(0, 4),
					SortOrder = Enum.SortOrder.LayoutOrder,
				}, box)
				sectionTitle(box, "PASSIVA", 1)
				PixelComponents.Label(box, passiveText, "Body", {
					Wrap = true,
					TextSize = TextSize.Small,
					LayoutOrder = 2,
				})
				local nextText = model.PassiveNextText
				if nextText ~= nil then
					PixelComponents.Label(box, `Próximo Reforge: {nextText}`, "Muted", {
						Wrap = true,
						TextSize = TextSize.Small,
						Color = GAIN_GREEN,
						LayoutOrder = 3,
					})
				end
			end
			extra.Parent = scroll
		end,
		ShowEmpty = function(_self: Handle, text: string)
			clearDynamic()
			current = nil
			shownUid = ""
			awakenedView = false
			local label = PixelComponents.Label(scroll, text, "Muted", {
				Wrap = true,
				TextSize = TextSize.Small,
				LayoutOrder = 1,
			})
			track(label)
		end,
		AwakenedView = function(_self: Handle): boolean
			return awakenedView
		end,
		ClearFooter = function(_self: Handle)
			for _, child in footer:GetChildren() do
				if child:IsA("GuiObject") then
					child:Destroy()
				end
			end
		end,
		Destroy = function(_self: Handle)
			clearDynamic()
			root:Destroy()
		end,
	}
	return handle
end

return UnitInspector
