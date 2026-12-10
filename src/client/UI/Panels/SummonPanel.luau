--!strict
--[[
	SummonPanel.luau — Banners, Summon 1x/10x, probabilidades e Pity (Agente 5).

	Compliance: as probabilidades (por raridade E por unidade) ficam a um toque do botão de compra e
	mostram a taxa base e a efetiva atual (soft/hard pity) com 2 casas decimais. Se a região restringe
	itens aleatórios pagos (ou a consulta ainda não terminou), PremiumGems não aparece como pagamento.
	O sorteio é 100% do servidor: aqui só se apresenta o resultado.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local GachaOdds = require("@game/ReplicatedStorage/Shared/Modules/GachaOdds")
local BannerCatalog = require("@game/ReplicatedStorage/Shared/Constants/BannerCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local AudioController = require("../../Controllers/AudioController")
local SpriteRenderer = require("../../Controllers/SpriteRenderer")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local Format = require("../Format")
local Lookup = require("../Lookup")
local Theme = require("../Theme")
local Viewport = require("../Viewport")
local AssetRegistry = require("@game/ReplicatedStorage/Shared/Modules/AssetRegistry")

type BannerDef = Types.BannerDef
type SummonDrop = Types.SummonDrop

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local HISTORY_LIMIT = 40
local RARE_RANK = 4 -- Legendary para cima ganha suspense maior

local history: { SummonDrop } = {}
local base: PanelBase.Handle? = nil

local function pushHistory(drops: { SummonDrop })
	for _, drop in drops do
		table.insert(history, 1, drop)
	end
	while #history > HISTORY_LIMIT do
		table.remove(history)
	end
end

local function percent(fraction: number): string
	return Format.Percent(fraction, GameConstants.Gacha.OddsPercentDecimals)
end

local function paidAllowed(): boolean
	local policy = StateController.GetSession().Policy
	return policy.Resolved and not policy.ArePaidRandomItemsRestricted
end

local function allowedCurrencies(banner: BannerDef): { Types.SummonCurrency }
	local result: { Types.SummonCurrency } = {}
	for _, currency in banner.AllowedCurrencies do
		if currency ~= "PremiumGems" or paidAllowed() then
			table.insert(result, currency)
		end
	end
	return result
end

local function dropCard(
	parent: Instance,
	drop: SummonDrop,
	size: UDim2,
	silhouette: boolean
): PixelComponents.UnitCardHandle
	local hero = Lookup.Hero(drop.DefId)
	local pet = Lookup.Pet(drop.DefId)
	local element: string = if hero ~= nil then hero.Element elseif pet ~= nil then pet.Element else "Light"
	return PixelComponents.UnitCard(parent, {
		DefId = drop.DefId,
		Kind = drop.Kind,
		Rarity = drop.Rarity,
		Element = element,
		Role = if hero ~= nil then hero.Role else nil,
		Shiny = drop.IsShiny,
		Silhouette = silhouette,
		Size = size,
	})
end

-- =====================================================================
-- Probabilidades (obrigatório e sempre a um toque)
-- =====================================================================

local function openOdds(banner: BannerDef)
	local profile = StateController.GetProfile()
	local odds = GachaOdds.GetDisplayOdds(banner, profile.Gacha.Pity[banner.Id])
	local handle = PixelComponents.Modal({ Title = `Probabilidades: {banner.Name}`, Width = 720 })
	if handle == nil then
		return
	end
	local order = 0
	local function add(text: string, kind: PixelComponents.LabelKind, color: Color3?)
		order += 1
		PixelComponents.Label(handle.Body, text, kind, {
			Wrap = true,
			LayoutOrder = order,
			Color = color,
			TextSize = TextSize.Small,
		})
	end
	add("Taxa base e taxa atual do próximo sorteio, por raridade:", "Body")
	for _, rarity in odds.Order do
		local baseRate = odds.Base[rarity] or 0
		local current = odds.Effective[rarity] or 0
		local text = `{Lookup.RarityName(rarity)}: {percent(baseRate)}`
		if math.abs(current - baseRate) > 1e-9 then
			text ..= ` (agora {percent(current)})`
		end
		add(text, "Number", Lookup.RarityColor(rarity))
	end
	if odds.SoftPityActive then
		add("Soft pity ativo: a chance de raridades altas está maior neste sorteio.", "Muted", Color.TealHi)
	end
	if odds.HardPityNext then
		add("O próximo sorteio é garantido pelo pity.", "Muted", Color.BrassHi)
	end
	add("Chance por unidade (uniforme dentro da raridade):", "Body")
	local pool: { [string]: { string } } = banner.Pool :: any
	for _, rarity in odds.Order do
		local ids: { string } = pool[rarity] or {}
		local rate = odds.Effective[rarity] or 0
		if rate > 0 then
			if #ids == 0 then
				add(
					`{Lookup.RarityName(rarity)}: sem unidades neste banner agora; o sorteio cai para a raridade abaixo.`,
					"Muted"
				)
			else
				local each = rate / #ids
				local names: { string } = {}
				for _, id in ids do
					table.insert(names, Lookup.NameOf(id))
				end
				add(
					`{Lookup.RarityName(rarity)} ({percent(each)} cada): {table.concat(names, ", ")}`,
					"Muted",
					Lookup.RarityColor(rarity)
				)
			end
		end
	end
	if banner.Kind == "Pet" then
		add(`Chance de pet Shiny: {percent(banner.ShinyChance)}.`, "Body")
	end
	if banner.SoftPityStart > 0 then
		add(`Soft pity a partir do sorteio {banner.SoftPityStart} sem raridade alta.`, "Muted")
	end
	if banner.HardPity > 0 then
		add(
			`Garantia de {Lookup.RarityName(banner.HardPityRarity)} ou melhor em até {banner.HardPity} sorteios.`,
			"Muted"
		)
	end
	handle:AddButton("Entendi", "Primary", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

local function openHistory()
	local handle = PixelComponents.Modal({ Title = "Histórico desta sessão", Width = 640 })
	if handle == nil then
		return
	end
	if #history == 0 then
		PixelComponents.Label(handle.Body, "Nenhum sorteio nesta sessão ainda.", "Muted", { Wrap = true })
	end
	for index, drop in history do
		local extra = ""
		if drop.IsNew then
			extra ..= " - NOVO"
		end
		if drop.IsShiny then
			extra ..= " - Shiny"
		end
		if drop.AutoSold then
			extra ..= ` - vendido (+{Format.Number(drop.GoldFromAutoSell)} ouro)`
		end
		PixelComponents.Label(
			handle.Body,
			`{Lookup.RarityName(drop.Rarity)}: {Lookup.NameOf(drop.DefId)}{extra}`,
			"Body",
			{ LayoutOrder = index, Color = Lookup.RarityColor(drop.Rarity), TextSize = TextSize.Small, Wrap = true }
		)
	end
	handle:AddButton("Fechar", "Primary", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

-- =====================================================================
-- Revelação
-- =====================================================================

local function buildSummary(handle: PixelComponents.ModalHandle, drops: { SummonDrop })
	handle.Body:ClearAllChildren()
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	}, handle.Body)
	local grid: Frame = New("Frame", {
		Name = "Summary",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
	}, handle.Body)
	New("UIGridLayout", {
		CellSize = UDim2.fromOffset(112, 152),
		CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	}, grid)
	local sold = 0
	local fresh = 0
	for index, drop in drops do
		local holder: Frame = New("Frame", { BackgroundTransparency = 1, LayoutOrder = index }, grid)
		dropCard(holder, drop, UDim2.fromScale(1, 1), false)
		if drop.AutoSold then
			sold += drop.GoldFromAutoSell
		end
		if drop.IsNew then
			fresh += 1
		end
	end
	local text = `{#drops} sorteio(s). Novidades no Index: {fresh}.`
	if sold > 0 then
		text ..= ` Auto-venda: +{Format.Number(sold)} ouro.`
	end
	PixelComponents.Label(handle.Body, text, "Body", { LayoutOrder = 2, Wrap = true, TextSize = TextSize.Small })
end

-- Palco da revelação: raios e halo de pixels na cor da raridade, corpo inteiro grande, entrada com
-- squash/overshoot, brilho e tremida proporcionais à raridade. Tudo Frames e tweens.
type Stage = {
	Root: TextButton,
	Show: (drop: SummonDrop, mystery: boolean) -> (),
	Clear: () -> (),
}

local function buildStage(parent: Instance, onTap: () -> ()): Stage
	local stageHeight = math.clamp(Viewport.PanelSize().Y - 220, 240, 380)
	local bodySide = math.floor(stageHeight * 0.52)
	local root: TextButton = New("TextButton", {
		Name = "Stage",
		BackgroundColor3 = Color.Deep,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		ClipsDescendants = true,
		Size = UDim2.new(1, 0, 0, stageHeight),
		LayoutOrder = 1,
	}, parent)
	root.Activated:Connect(onTap)
	local layer: Frame = New("Frame", {
		Name = "Layer",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, root)
	local tweens: { Tween } = {}
	local shakeThread: thread? = nil

	local function clear()
		for _, tween in tweens do
			tween:Cancel()
		end
		table.clear(tweens)
		if shakeThread ~= nil then
			task.cancel(shakeThread)
			shakeThread = nil
		end
		layer:ClearAllChildren()
		layer.Position = UDim2.fromOffset(0, 0)
	end

	local function show(drop: SummonDrop, mystery: boolean)
		clear()
		local rank = Lookup.RarityRank(drop.Rarity)
		local tint = if mystery then Color.Muted else Lookup.RarityColor(drop.Rarity)
		local strength = if mystery then 0.2 else math.clamp(rank / 7, 0.25, 1)

		-- Raios girando devagar (container maior que o palco para cobrir a rotação).
		local rays: Frame = New("Frame", {
			Name = "Rays",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromOffset(900, 900),
		}, layer)
		local rayCount = 6 + math.floor(strength * 10)
		for index = 1, rayCount do
			New("Frame", {
				Name = "Ray",
				BackgroundColor3 = tint,
				BackgroundTransparency = 0.82 - strength * 0.3,
				BorderSizePixel = 0,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromOffset(14 + strength * 18, 450),
				Rotation = (index - 1) * (360 / rayCount),
			}, rays)
		end
		table.insert(tweens, PixelComponents.Tween(rays, 14, { Rotation = 360 }, Enum.EasingStyle.Linear))

		-- Halo de pixels: quadrados concêntricos em degrau.
		for index = 1, 3 do
			local size = 120 + index * 70
			New("Frame", {
				Name = "Halo",
				BackgroundColor3 = tint,
				BackgroundTransparency = 0.55 + index * 0.1 - strength * 0.15,
				BorderSizePixel = 0,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.46),
				Size = UDim2.fromOffset(size, size),
			}, layer)
		end

		local body: Frame = New("Frame", {
			Name = "Body",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.fromOffset(bodySide, bodySide),
		}, layer)
		body.AnchorPoint = Vector2.new(0.5, 0)
		body.Position = UDim2.new(0.5, 0, 0, 8)
		local bodyScale: UIScale = New("UIScale", { Scale = 0.2 }, body)
		SpriteRenderer.CreateSprite(body, drop.DefId, { Shiny = drop.IsShiny, Silhouette = mystery })
		if mystery then
			bodyScale.Scale = 0.9
			return
		end

		-- Squash/overshoot de entrada.
		table.insert(tweens, PixelComponents.Tween(bodyScale, 0.45, { Scale = 1 }, Enum.EasingStyle.Back))

		-- Brilho branco que some (mais forte e demorado nas raridades altas).
		local flash: Frame = New("Frame", {
			Name = "Flash",
			BackgroundColor3 = Color.Ivory,
			BackgroundTransparency = 0.3 - strength * 0.25,
			BorderSizePixel = 0,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 5,
		}, layer)
		table.insert(tweens, PixelComponents.Tween(flash, 0.25 + strength * 0.5, { BackgroundTransparency = 1 }))

		-- Tremida do palco: só de Raro para cima e proporcional.
		if rank >= 2 then
			local magnitude = rank * 1.6
			local rng = Random.new()
			shakeThread = task.spawn(function()
				local steps = 6 + rank * 2
				for _ = 1, steps do
					layer.Position =
						UDim2.fromOffset(rng:NextInteger(-magnitude, magnitude), rng:NextInteger(-magnitude, magnitude))
					task.wait(0.04)
				end
				layer.Position = UDim2.fromOffset(0, 0)
			end)
		end

		-- Rótulo grande e selos.
		PixelComponents.Label(layer, Lookup.RarityName(drop.Rarity), "Title", {
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -58),
			Size = UDim2.new(1, -20, 0, 40),
			TextSize = TextSize.Heading,
			AlignX = Enum.TextXAlignment.Center,
			Color = tint,
		}).ZIndex =
			4
		PixelComponents.Label(layer, Lookup.NameOf(drop.DefId), "Body", {
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -12),
			Size = UDim2.new(1, -20, 0, 40),
			TextSize = TextSize.Large,
			AlignX = Enum.TextXAlignment.Center,
			Truncate = true,
		}).ZIndex =
			4
		local stampX = 14
		local function stamp(text: string, color: Color3)
			local tag: Frame = New("Frame", {
				Name = "Stamp",
				BackgroundColor3 = color,
				BorderSizePixel = 0,
				Position = UDim2.fromOffset(stampX, 14),
				Size = UDim2.fromOffset(130, 38),
				Rotation = -4,
				ZIndex = 6,
			}, layer)
			PixelComponents.Label(tag, text, "Ink", {
				Size = UDim2.fromScale(1, 1),
				TextSize = TextSize.Body,
				AlignX = Enum.TextXAlignment.Center,
			}).ZIndex =
				7
			stampX += 140
		end
		if drop.IsNew then
			stamp("NOVO!", Color.TealHi)
		end
		if drop.IsShiny then
			stamp("SHINY!", Color.BrassHi)
		end
		if drop.AutoSold then
			stamp(`+{Format.Number(drop.GoldFromAutoSell)} ouro`, Color.Brass)
		end
		local rare = rank >= RARE_RANK
		AudioController.PlaySfx(if rare then "SummonRare" else "SummonReveal")
	end

	return { Root = root, Show = show, Clear = clear }
end

local function showReveal(drops: { SummonDrop }, skipAnimation: boolean)
	local handle = PixelComponents.Modal({ Title = "Invocação", Width = 700 })
	if handle == nil then
		return
	end
	if skipAnimation or #drops == 0 then
		buildSummary(handle, drops)
		handle:AddButton("Fechar", "Primary", function()
			handle:Close()
		end)
		PixelComponents.FocusFooter(handle)
		return
	end

	local index = 0
	local revealed = true
	local generation = 0
	local finished = false
	local stage: Stage? = nil
	local nextButton: PixelComponents.ButtonHandle? = nil
	local skipButton: PixelComponents.ButtonHandle? = nil

	local function finish()
		finished = true
		generation += 1
		local current = stage
		if current ~= nil then
			current.Clear()
			current.Root:Destroy()
			stage = nil
		end
		buildSummary(handle, drops)
		local skip = skipButton
		if skip ~= nil then
			skip.Button.Visible = false
		end
		local next = nextButton
		if next ~= nil then
			next:SetText("Fechar")
		end
	end

	local function step()
		if finished then
			handle:Close()
			return
		end
		local current = stage
		if current == nil then
			return
		end
		if not revealed then
			-- Toque durante o suspense revela já.
			generation += 1
			revealed = true
			current.Show(drops[index], false)
			return
		end
		index += 1
		if index > #drops then
			finish()
			return
		end
		local drop = drops[index]
		revealed = false
		generation += 1
		local mine = generation
		current.Show(drop, true)
		AudioController.PlaySfx("SummonRoll")
		local wait = if Lookup.RarityRank(drop.Rarity) >= RARE_RANK then 0.9 else 0.45
		task.delay(wait, function()
			if generation == mine and not revealed and handle:IsOpen() then
				revealed = true
				current.Show(drop, false)
			end
		end)
	end

	stage = buildStage(handle.Body, step)
	nextButton = handle:AddButton("Próximo", "Primary", step)
	skipButton = handle:AddButton("Pular", "Ghost", function()
		if not finished then
			finish()
		end
	end)
	PixelComponents.FocusFooter(handle)
	step()
end

-- =====================================================================
-- Painel
-- =====================================================================

local function mount(content: GuiObject, trove: Trove.Trove)
	local bannerId: string = BannerCatalog.Order[1]
	local currency: Types.SummonCurrency = "BoundGems"
	local function invalidate()
		local handle = base
		if handle ~= nil then
			handle.Invalidate()
		end
	end

	local scroll = PixelComponents.ScrollArea(content, { Name = "SummonScroll", Gap = 10 })

	-- Vitrine: banner do Eclipse com os dois heróis em destaque sobre as falésias.
	local showcase: Frame = New("Frame", {
		Name = "Showcase",
		BackgroundColor3 = Color.Deep,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Size = UDim2.new(1, 0, 0, 260),
		LayoutOrder = 0,
	}, scroll.Scroll)
	-- Destaques da vitrine de HERÓIS (escolha de arte do produto). NÃO afetam as odds: as taxas vêm do
	-- BannerCatalog e valem igualmente para todo o pool.
	local FEATURED_HEROES: { { DefId: string, AnchorX: number } } = {
		{ DefId = "void_chronarch", AnchorX = 0.22 },
		{ DefId = "aurum_sentinel", AnchorX = 0.78 },
	}
	local heroLayer: Frame = New("Frame", {
		Name = "HeroLayer",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, showcase)
	-- Aba de pets: fundo neutro com o título do banner, sem herói nenhum.
	local petLayer: Frame = New("Frame", {
		Name = "PetLayer",
		BackgroundColor3 = Color.Night,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, showcase)
	local petTitle = PixelComponents.Label(petLayer, "", "Title", {
		Size = UDim2.fromScale(1, 0.5),
		TextSize = TextSize.Heading,
		AlignX = Enum.TextXAlignment.Center,
	})
	PixelComponents.FitText(petTitle, TextSize.Heading, 8)
	local petNote =
		PixelComponents.Label(petLayer, "Sem destaques: as taxas abaixo valem para todos os pets do banner.", "Muted", {
			Position = UDim2.fromScale(0, 0.5),
			Size = UDim2.fromScale(1, 0.4),
			TextSize = TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
			Wrap = true,
		})
	PixelComponents.FitText(petNote, TextSize.Small, 8)
	local backdrop = AssetRegistry.GetBackdrop("eclipse_rivals")
	if backdrop ~= nil and backdrop.Image ~= "" then
		New("ImageLabel", {
			Name = "Banner",
			BackgroundTransparency = 1,
			Image = backdrop.Image,
			ScaleType = Enum.ScaleType.Crop,
			ResampleMode = Enum.ResamplerMode.Pixelated,
			Size = UDim2.fromScale(1, 1),
		}, heroLayer)
	else
		local fallback: Frame = New("Frame", {
			Name = "BannerFallback",
			BackgroundColor3 = Color.Night,
			Size = UDim2.fromScale(1, 1),
		}, heroLayer)
		New("UIGradient", {
			Color = ColorSequence.new(Color.SurfaceHi, Color.Deep),
			Rotation = 90,
		}, fallback)
	end
	local featuredTags: { TextLabel } = {}
	local function featured(defId: string, anchorX: number, label: string)
		local holder: Frame = New("Frame", {
			Name = "Featured_" .. defId,
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(anchorX, 0, 1, -34),
			Size = UDim2.fromScale(0.3, 0.82),
		}, heroLayer)
		SpriteRenderer.CreateSprite(holder, defId, nil)
		local tag = PixelComponents.Label(heroLayer, label, "Title", {
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(anchorX, 0, 1, -6),
			Size = UDim2.new(0.4, 0, 0, 26),
			TextSize = TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
			Truncate = true,
		})
		tag.ZIndex = 4
		table.insert(featuredTags, tag)
	end
	for _, item in FEATURED_HEROES do
		featured(item.DefId, item.AnchorX, Lookup.NameOf(item.DefId))
	end
	local fairness = PixelComponents.Label(
		heroLayer,
		"Heróis em destaque não têm bônus de chance. As taxas abaixo valem para toda a vitrine.",
		"Body",
		{
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 0, 6),
			Size = UDim2.new(0.8, 0, 0, 44),
			TextSize = TextSize.Small,
			AlignX = Enum.TextXAlignment.Center,
			Wrap = true,
		}
	)
	fairness.ZIndex = 5
	fairness.BackgroundTransparency = 0.35
	fairness.BackgroundColor3 = Color.Ink
	fairness.AutomaticSize = Enum.AutomaticSize.None
	fairness.Size = UDim2.new(0.9, 0, 0, 44)
	PixelComponents.FitText(fairness, TextSize.Small, 8)
	local function updateShowcase()
		local banner = BannerCatalog.ById[bannerId]
		local isPet = banner ~= nil and banner.Kind == "Pet"
		heroLayer.Visible = not isPet
		petLayer.Visible = isPet
		petTitle.Text = if banner ~= nil then banner.Name else ""
	end
	updateShowcase()
	local tabs = PixelComponents.Tabs(scroll.Scroll, {
		Tabs = (function(): { PixelComponents.TabSpec }
			local list: { PixelComponents.TabSpec } = {}
			for _, id in BannerCatalog.Order do
				table.insert(list, { Id = id, Text = BannerCatalog.ById[id].Name })
			end
			return list
		end)(),
		Initial = bannerId,
		Size = UDim2.new(1, 0, 0, 52),
		LayoutOrder = 1,
		OnSelect = function(id: string)
			bannerId = id
			updateShowcase()
			invalidate()
		end,
	})
	tabs.Root.Name = "Banners"

	local info = PixelComponents.PixelFrame(scroll.Scroll, {
		Style = "Card",
		Name = "Info",
		LayoutOrder = 2,
		Size = UDim2.fromScale(1, 0),
	})
	info.Root.AutomaticSize = Enum.AutomaticSize.Y
	info.Content.AutomaticSize = Enum.AutomaticSize.Y
	info.Content.Size = UDim2.fromScale(1, 0)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, info.Content)
	New("UIPadding", {
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
	}, info.Content)
	local rateRow: Frame = New("Frame", {
		Name = "Rates",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
	}, info.Content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Wraps = true,
		Padding = UDim.new(0, 14),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, rateRow)
	local pityLabel = PixelComponents.Label(info.Content, "", "Body", {
		LayoutOrder = 2,
		Wrap = true,
		TextSize = TextSize.Small,
	})
	local policyLabel = PixelComponents.Label(info.Content, "", "Muted", {
		LayoutOrder = 3,
		Wrap = true,
		TextSize = TextSize.Small,
	})

	local buyRow: Frame = New("Frame", {
		Name = "Buy",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 72),
		LayoutOrder = 3,
	}, scroll.Scroll)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, buyRow)
	-- Compacto (celular): banner baixo e botões de compra logo abaixo, visíveis sem rolar.
	local function layoutCompact()
		local compact = Viewport.IsCompact()
		showcase.Size = UDim2.new(1, 0, 0, if compact then 96 else 260)
		buyRow.LayoutOrder = if compact then 1 else 3
		tabs.Root.LayoutOrder = if compact then 2 else 1
		info.Root.LayoutOrder = if compact then 3 else 2
		for _, tag in featuredTags do
			tag.Visible = not compact
		end
		fairness.Size = UDim2.new(0.9, 0, 0, if compact then 40 else 44)
	end
	layoutCompact()
	trove:Add(Viewport.Changed:Connect(layoutCompact))
	local currencyButton: PixelComponents.ButtonHandle
	local singleButton: PixelComponents.ButtonHandle
	local multiButton: PixelComponents.ButtonHandle

	local function currentBanner(): BannerDef
		return BannerCatalog.ById[bannerId] or BannerCatalog.ById[BannerCatalog.Order[1]]
	end

	local function summon(count: number, button: PixelComponents.ButtonHandle)
		local banner = currentBanner()
		local profile = StateController.GetProfile()
		local skip = profile.Settings.SkipSummonAnimation and StateController.OwnsGamepass("SkipSummonAnimation")
		Requests.Run(button, function()
			return NetworkClient.Summon(banner.Id, count, currency)
		end, function(result: Types.SummonResult)
			pushHistory(result.Drops)
			showReveal(result.Drops, skip)
		end, nil)
	end

	currencyButton = PixelComponents.PixelButton(buyRow, {
		Text = "",
		Variant = "Secondary",
		Size = UDim2.fromOffset(250, 64),
		LayoutOrder = 1,
		OnClick = function()
			local list = allowedCurrencies(currentBanner())
			local index = table.find(list, currency) or 0
			currency = list[index % math.max(1, #list) + 1] or "BoundGems"
			invalidate()
		end,
	})
	singleButton = PixelComponents.PixelButton(buyRow, {
		Text = "",
		Variant = "Primary",
		Size = UDim2.fromOffset(200, 64),
		LayoutOrder = 2,
		OnClick = function()
			summon(1, singleButton)
		end,
	})
	multiButton = PixelComponents.PixelButton(buyRow, {
		Text = "",
		Variant = "Primary",
		Size = UDim2.fromOffset(240, 64),
		LayoutOrder = 3,
		OnClick = function()
			summon(GameConstants.Gacha.MultiCount, multiButton)
		end,
	})

	local row2: Frame = New("Frame", {
		Name = "Links",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 56),
		LayoutOrder = 4,
	}, scroll.Scroll)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, row2)
	PixelComponents.PixelButton(row2, {
		Text = "Chances",
		Variant = "Secondary",
		IconKey = "Question",
		Size = UDim2.fromOffset(220, 52),
		LayoutOrder = 1,
		OnClick = function()
			openOdds(currentBanner())
		end,
	})
	PixelComponents.PixelButton(row2, {
		Text = "Histórico",
		Variant = "Ghost",
		Size = UDim2.fromOffset(180, 52),
		LayoutOrder = 2,
		OnClick = openHistory,
	})

	local autoSell = PixelComponents.PixelFrame(scroll.Scroll, {
		Style = "Card",
		Name = "AutoSell",
		LayoutOrder = 5,
		Size = UDim2.fromScale(1, 0),
	})
	autoSell.Root.AutomaticSize = Enum.AutomaticSize.Y
	autoSell.Content.AutomaticSize = Enum.AutomaticSize.Y
	autoSell.Content.Size = UDim2.fromScale(1, 0)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, autoSell.Content)
	New("UIPadding", {
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
	}, autoSell.Content)
	PixelComponents.Label(autoSell.Content, "Auto-venda (só raridades baixas, rende ouro)", "Title", {
		LayoutOrder = 1,
		TextSize = TextSize.Small,
		Wrap = true,
	})
	local toggles: { [string]: PixelComponents.ToggleHandle } = {}
	local allowed: { [string]: boolean } = GameConstants.Rarity.AutoSellAllowed :: any
	local order = 1
	for _, rarity in GameConstants.Rarity.Order :: any do
		if allowed[rarity] == true then
			order += 1
			local toggle: PixelComponents.ToggleHandle
			toggle = PixelComponents.Toggle(autoSell.Content, {
				Text = `Vender {Lookup.RarityName(rarity)} automaticamente`,
				Value = false,
				LayoutOrder = order,
				OnChanged = function(value: boolean)
					Requests.Run(
						nil,
						function()
							return NetworkClient.SetAutoSell(rarity :: Types.Rarity, value)
						end,
						nil,
						function()
							toggle:Set(not value)
						end
					)
				end,
			})
			toggles[rarity] = toggle
		end
	end

	local function redraw()
		local profile = StateController.GetProfile()
		local banner = currentBanner()
		local list = allowedCurrencies(banner)
		if table.find(list, currency) == nil then
			currency = list[1] or "BoundGems"
		end
		local odds = GachaOdds.GetDisplayOdds(banner, profile.Gacha.Pity[banner.Id])
		for _, child in rateRow:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		for index, rarity in odds.Order do
			local rate = odds.Effective[rarity] or 0
			if rate > 0 then
				local label = PixelComponents.Label(
					rateRow,
					`{Lookup.RarityName(rarity)} {percent(rate)}`,
					"Number",
					{ LayoutOrder = index, Color = Lookup.RarityColor(rarity), TextSize = TextSize.Small }
				)
				label.AutomaticSize = Enum.AutomaticSize.X
				label.Size = UDim2.fromOffset(0, 28)
			end
		end
		local pityText = `Sorteios sem raridade alta: {odds.Pity.SinceLegendaryOrBetter}`
		if banner.HardPity > 0 then
			pityText ..= ` - garantia em {odds.SummonsUntilHardPity}`
		end
		if banner.SoftPityStart > 0 then
			pityText ..= if odds.SoftPityActive
				then " - soft pity ativo"
				else ` - soft pity em {odds.SummonsUntilSoftPity}`
		end
		pityLabel.Text = pityText
		local policy = StateController.GetSession().Policy
		if policy.Resolved and not policy.ArePaidRandomItemsRestricted then
			policyLabel.Text = "Gemas Premium (Robux) compram Summons. Probabilidades sempre visíveis."
		else
			policyLabel.Text = "Nesta conta, Summons só usam Gemas Vinculadas (ganhas jogando)."
		end

		currencyButton:SetText(if currency == "PremiumGems" then "Pagar: Premium" else "Pagar: Vinculadas")
		currencyButton.Button.Visible = #list > 1
		local balance = (profile.Currencies :: any)[currency] or 0
		singleButton:SetText(`1x: {Format.Number(banner.CostSingle)}`)
		multiButton:SetText(`{GameConstants.Gacha.MultiCount}x: {Format.Number(banner.CostMulti)}`)
		singleButton:SetEnabled(balance >= banner.CostSingle)
		multiButton:SetEnabled(balance >= banner.CostMulti)

		for rarity, toggle in toggles do
			toggle:Set(profile.Gacha.AutoSellRarities[rarity] == true)
		end
	end

	base = PanelBase.new(trove, {
		Sections = { "Gacha", "Currencies", "Settings", "Monetization" },
		Redraw = redraw,
		WatchSession = true,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "Summon",
	Title = "Invocar",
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
