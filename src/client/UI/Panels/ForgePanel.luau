--!strict
--[[
	ForgePanel.luau — Nível, fusão de cópias e Awakening (Agente 5).

	Esquerda: coleção filtrável. Direita: a unidade escolhida, com custos calculados pelo CombatMath
	(os mesmos do servidor, só para exibir) e requisitos marcados. Gear e Crest são da Etapa 2 e não
	aparecem aqui. Toda ação vai ao servidor; o saldo e o nível mudam pelo ProfilePatch.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local AwakeningCatalog = require("@game/ReplicatedStorage/Shared/Constants/AwakeningCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local UnitBrowser = require("../UnitBrowser")
local UnitInfo = require("../UnitInfo")
local Format = require("../Format")
local Lookup = require("../Lookup")
local PanelHints = require("../PanelHints")
local Theme = require("../Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local base: PanelBase.Handle? = nil
local openHook: (() -> ())? = nil

local function gold(): number
	return StateController.GetProfile().Currencies.Gold
end

local function requirement(ok: boolean, text: string): UnitInfo.Line
	return {
		Text = (if ok then "OK - " else "FALTA - ") .. text,
		Kind = "Body",
		Color = if ok then Color.TealHi else Color.EmberHi,
	}
end

-- Maior quantidade (até o limite por pedido) que o ouro atual paga.
local function affordableLevels(costOf: (levels: number) -> number, room: number): number
	local best = 0
	for levels = 1, math.min(room, GameConstants.Progression.MaxLevelsPerRequest) do
		if costOf(levels) <= gold() then
			best = levels
		else
			break
		end
	end
	return best
end

local function statDelta(before: Types.StatBlock, after: Types.StatBlock): string
	return `ATQ {Format.Number(before.Attack)} > {Format.Number(after.Attack)}  DEF {Format.Number(before.Defense)} > {Format.Number(
		after.Defense
	)}` .. `  VIDA {Format.Number(before.MaxHp)} > {Format.Number(after.MaxHp)}`
end

local function costText(costs: { Types.CurrencyCost }): (string, boolean)
	local parts: { string } = {}
	local affordable = true
	local currencies: { [string]: number } = StateController.GetProfile().Currencies :: any
	for _, cost in costs do
		table.insert(parts, `{Format.Number(cost.Amount)} {Theme.CurrencyName[cost.Currency] or cost.Currency}`)
		if (currencies[cost.Currency] or 0) < cost.Amount then
			affordable = false
		end
	end
	return table.concat(parts, ", "), affordable
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local selectedUid: string? = nil
	local kind: UnitBrowser.Kind = "Hero"
	local browser: UnitBrowser.Handle? = nil

	local root: Frame = New("Frame", {
		Name = "Forge",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	local left: Frame = New("Frame", {
		Name = "Left",
		BackgroundTransparency = 1,
		Size = UDim2.new(0, 520, 1, 0),
	}, root)
	local right: Frame = New("Frame", {
		Name = "Right",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(532, 0),
		Size = UDim2.new(1, -532, 1, 0),
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, left)
	local detail = PixelComponents.ScrollArea(right, { Name = "Detail", Gap = 8 })

	local redraw: () -> () = function() end

	local tabs = PixelComponents.Tabs(left, {
		Tabs = { { Id = "Hero", Text = "Heróis" }, { Id = "Pet", Text = "Pets" } },
		Initial = "Hero",
		Size = UDim2.new(1, 0, 0, 48),
		LayoutOrder = 1,
		OnSelect = function(id: string)
			kind = if id == "Pet" then "Pet" else "Hero"
			selectedUid = nil
			local current = browser
			if current ~= nil then
				current:SetKind(kind)
			end
			redraw()
		end,
	})
	tabs.Root.Name = "KindTabs"

	browser = UnitBrowser.new(left, trove, {
		Kind = "Hero",
		Flex = true,
		LayoutOrder = 2,
		PageSize = 12,
		SelectedUid = function()
			return selectedUid
		end,
		OnSelect = function(entry: UnitBrowser.Entry)
			selectedUid = entry.Uid
			redraw()
		end,
	})

	local function clearDetail()
		for _, child in detail.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
	end

	local order = 0
	local function addLabel(text: string, kindName: PixelComponents.LabelKind, color: Color3?)
		order += 1
		PixelComponents.Label(detail.Scroll, text, kindName, {
			Wrap = true,
			LayoutOrder = order,
			Color = color,
			TextSize = TextSize.Small,
		})
	end
	local function addLines(lines: { UnitInfo.Line })
		for _, line in lines do
			order += 1
			PixelComponents.Label(detail.Scroll, line.Text, line.Kind, {
				Wrap = true,
				LayoutOrder = order,
				Color = line.Color,
				TextSize = TextSize.Small,
			})
		end
	end
	local function buttonRow(): Frame
		order += 1
		local row: Frame = New("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 56),
			LayoutOrder = order,
		}, detail.Scroll)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		}, row)
		return row
	end

	local function levelButtons(
		uid: string,
		level: number,
		maxLevel: number,
		costOf: (levels: number) -> number,
		send: (uid: string, levels: number) -> Types.Response<any>
	)
		local room = maxLevel - level
		if room <= 0 then
			addLabel("Nível máximo atingido.", "Muted", nil)
			return
		end
		local row = buttonRow()
		local choices: { number } = { 1, 5, 10 }
		for index, count in choices do
			local fit = math.min(count, room)
			local cost = costOf(fit)
			local button: PixelComponents.ButtonHandle
			button = PixelComponents.PixelButton(row, {
				Text = `+{count}\n{Format.Number(cost)}`,
				Variant = "Secondary",
				Size = UDim2.fromOffset(116, 56),
				LayoutOrder = index,
				OnClick = function()
					Requests.Run(button, function()
						return send(uid, fit)
					end, nil, nil)
				end,
			})
			button:SetEnabled(cost <= gold())
		end
		local best = affordableLevels(costOf, room)
		local maxButton: PixelComponents.ButtonHandle
		maxButton = PixelComponents.PixelButton(row, {
			Text = if best > 0 then `Máx +{best}\n{Format.Number(costOf(best))}` else "Máx\nsem ouro",
			Variant = "Primary",
			Size = UDim2.fromOffset(132, 56),
			LayoutOrder = 4,
			OnClick = function()
				Requests.Run(maxButton, function()
					return send(uid, best)
				end, nil, nil)
			end,
		})
		maxButton:SetEnabled(best > 0)
	end

	local function drawHero(instance: Types.HeroInstance)
		local def = HeroCatalog.ById[instance.HeroId]
		if def == nil then
			return
		end
		addLabel(def.Name, "Title", Lookup.RarityColor(def.Rarity))
		addLines(UnitInfo.Hero(instance))
		addLabel(`Ouro: {Format.Number(gold())}`, "Number", Color.BrassHi)
		local maxLevel = CombatMath.MaxHeroLevel(instance.Awakened)
		levelButtons(instance.Uid, instance.Level, maxLevel, function(levels: number): number
			return CombatMath.HeroLevelGoldCostRange(instance.Level, levels)
		end, function(uid: string, levels: number): Types.Response<any>
			return NetworkClient.LevelUpHero(uid, levels)
		end)

		local awakening = if def.AwakeningId ~= nil then AwakeningCatalog.ById[def.AwakeningId] else nil
		if awakening == nil then
			addLabel("Este herói não possui Awakening.", "Muted", nil)
			return
		end
		if instance.Awakened then
			addLabel(`Despertado: {awakening.Name}`, "Body", Color.BrassHi)
			return
		end

		addLabel(`Awakening: {awakening.Name}`, "Title", nil)
		addLabel(awakening.Description, "Muted", nil)
		local before = CombatMath.HeroStatsAt(def, instance.Level, instance.Duplicates, nil)
		local after = CombatMath.HeroStatsAt(def, instance.Level, instance.Duplicates, awakening)
		addLabel("Antes > depois:", "Body", nil)
		addLabel(statDelta(before, after), "Number", Color.TealHi)
		if awakening.Ultimate ~= nil then
			addLabel(`Nova Ultimate: {awakening.Ultimate.Name}. {awakening.Ultimate.Description}`, "Muted", nil)
		end

		local levelOk = instance.Level >= awakening.RequiredLevel
		local dupOk = instance.Duplicates >= awakening.RequiredDuplicates
		local costString, costOk = costText(awakening.Costs)
		addLines({
			requirement(levelOk, `Nível {awakening.RequiredLevel} (atual {instance.Level})`),
			requirement(dupOk, `Cópias fundidas {instance.Duplicates}/{awakening.RequiredDuplicates}`),
			requirement(costOk, `Custo: {costString}`),
		})

		-- Fusão: só cópias soltas do mesmo herói (sem trava, fora do time, sem progresso).
		local profile = StateController.GetProfile()
		local inTeam: { [string]: boolean } = {}
		for _, uid in profile.Team.HeroUids do
			inTeam[uid] = true
		end
		local materials: { string } = {}
		for uid, other in profile.Inventory.Heroes do
			if
				uid ~= instance.Uid
				and other.HeroId == instance.HeroId
				and not other.Locked
				and not other.Awakened
				and other.Duplicates == 0
				and not inTeam[uid]
			then
				table.insert(materials, uid)
			end
		end
		table.sort(materials)
		local needed = awakening.RequiredDuplicates - instance.Duplicates
		local usable = math.min(#materials, needed, GameConstants.Progression.MaxMergeMaterials)
		local row = buttonRow()
		local mergeButton: PixelComponents.ButtonHandle
		mergeButton = PixelComponents.PixelButton(row, {
			Text = if usable > 0 then `Fundir {usable} cópia(s)` else "Sem cópias livres",
			Variant = "Secondary",
			Size = UDim2.fromOffset(240, 56),
			LayoutOrder = 1,
			OnClick = function()
				local picked: { string } = {}
				for index = 1, usable do
					table.insert(picked, materials[index])
				end
				PixelComponents.Confirm({
					Title = "Fundir cópias?",
					Body = `{usable} cópia(s) de {def.Name} serão consumidas para o Awakening. Isso não pode ser desfeito.`,
					ConfirmText = "Fundir",
					Danger = true,
					OnConfirm = function()
						Requests.Run(mergeButton, function()
							return NetworkClient.MergeDuplicates(instance.Uid, picked)
						end, nil, nil)
					end,
				})
			end,
		})
		mergeButton:SetEnabled(usable > 0)
		local awakenButton: PixelComponents.ButtonHandle
		awakenButton = PixelComponents.PixelButton(row, {
			Text = "Despertar",
			Variant = "Primary",
			Size = UDim2.fromOffset(180, 56),
			LayoutOrder = 2,
			OnClick = function()
				Requests.Run(awakenButton, function()
					return NetworkClient.AwakenHero(instance.Uid)
				end, nil, nil)
			end,
		})
		awakenButton:SetEnabled(levelOk and dupOk and costOk)
	end

	local function drawPet(instance: Types.PetInstance)
		local def = PetCatalog.ById[instance.PetId]
		if def == nil then
			return
		end
		addLabel(def.Name, "Title", Lookup.RarityColor(def.Rarity))
		addLines(UnitInfo.Pet(instance))
		addLabel(`Ouro: {Format.Number(gold())}`, "Number", Color.BrassHi)
		levelButtons(
			instance.Uid,
			instance.Level,
			GameConstants.Progression.MaxPetLevel,
			function(levels: number): number
				return CombatMath.PetLevelGoldCostRange(instance.Level, levels)
			end,
			function(uid: string, levels: number): Types.Response<any>
				return NetworkClient.LevelUpPet(uid, levels)
			end
		)
	end

	redraw = function()
		order = 0
		clearDetail()
		local profile = StateController.GetProfile()
		if selectedUid == nil then
			-- Seleciona a primeira unidade (menor Uid, estável) para o detalhe nunca abrir vazio.
			local inventory: { [string]: any } = if kind == "Hero"
				then profile.Inventory.Heroes
				else profile.Inventory.Pets
			local first: string? = nil
			for key in inventory do
				if first == nil or key < first then
					first = key
				end
			end
			selectedUid = first
		end
		local uid = selectedUid
		local hero = if uid ~= nil then profile.Inventory.Heroes[uid] else nil
		local pet = if uid ~= nil then profile.Inventory.Pets[uid] else nil
		if kind == "Hero" and hero ~= nil then
			drawHero(hero)
		elseif kind == "Pet" and pet ~= nil then
			drawPet(pet)
		else
			selectedUid = nil
			addLabel("Escolha uma unidade da coleção para melhorar.", "Muted", nil)
		end
		local current = browser
		if current ~= nil then
			current:Refresh()
		end
	end

	openHook = function()
		local requested = PanelHints.ConsumeForgeUid()
		if requested == nil then
			return
		end
		selectedUid = requested
		kind = if StateController.GetProfile().Inventory.Pets[requested] ~= nil then "Pet" else "Hero"
		tabs:Select(kind, true)
		local current = browser
		if current ~= nil then
			current:SetKind(kind)
		end
	end
	trove:Add(function()
		openHook = nil
	end)
	base = PanelBase.new(trove, {
		Sections = { "Inventory", "Currencies", "Team" },
		Redraw = redraw,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "Forge",
	Title = "Forja",
	Mount = mount,
	OnOpen = function()
		local handle = base
		local hook = openHook
		if hook ~= nil then
			hook()
		end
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
