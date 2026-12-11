--!strict
--[[
	GearTab.luau — Aba GEAR & CRESTS da BAG (Agente 5).

	Esquerda: barra (GEAR/CRESTS, slot, raridade, ordem) + grade de tiles. Direita (inspetor da BAG): ficha do
	item com atributos atual -> próximo, custo do Reforge em tempo real e botões REFORJAR / EQUIPAR / TRAVAR /
	VENDER; para Crest, as linhas de passiva com cadeado (Stat Lock), custo do Reroll conforme as travas e ROLAR.

	Só apresentação: cada botão chama um request e o estado novo chega por ProfilePatch (a BAG redesenha).
	A lógica de filtro, prévia e custo vive em GearLogic (pura e testada); os catálogos entram por GearData.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local GearData = require("./GearData")
local GearLogic = require("./GearLogic")
local ItemPicker = require("./ItemPicker")
local Format = require("./Format")
local Lookup = require("./Lookup")
local Requests = require("./Requests")
local Theme = require("./Theme")
local UnitGrid = require("./UnitGrid")
local UnitInspector = require("./UnitInspector")
local UnitTile = require("./UnitTile")
local Viewport = require("./Viewport")

export type Handle = {
	-- Reconstrói o que mudou (grade e inspetor) com o perfil atual.
	Redraw: (self: Handle) -> (),
}

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local PILL_HEIGHT = 44
local ACTION_HEIGHT = 64
local ACTION_HEIGHT_COMPACT = 52
local ROW_HEIGHT = 56
local ROW_HEIGHT_COMPACT = 52
local OK_GREEN = Color3.fromHex("#4CD964")
local BAD_RED = Color3.fromHex("#FF6B5C")
local SPIN_SECONDS = 0.7
local SPIN_STEP_SECONDS = 0.07
local RARITIES: { string } = { "Rare", "Epic", "Legendary", "Mythic" }

local GearTab = {}

-- Rótulos de moeda curtos para o botão (o nome completo aparece nas linhas de custo).
local function shortCostText(costs: { GearLogic.Cost }): string
	return GearLogic.CostText(costs, function(currency: string): string
		if currency == "Gold" then
			return "ouro"
		elseif currency == "MarketShards" then
			return "frag."
		end
		return GearData.CurrencyName(currency)
	end)
end

local function wallet(): { [string]: number }
	return StateController.GetProfile().Currencies :: any
end

function GearTab.new(host: Frame, inspector: UnitInspector.Handle, trove: Trove.Trove): Handle
	local kind: GearLogic.ItemKind = "Gear"
	local slotFilter: string? = nil
	local rarityFilter: string? = nil
	local sortId = "Rarity"
	local selectedUid: string? = nil
	local lockedSlots: { number } = {}
	local lockedFor = ""
	local items: { GearLogic.Item } = {}
	local visible: { GearLogic.Item } = {}
	local tiles: { [string]: UnitTile.TileHandle } = {}
	local lastSignature = ""
	local grid: UnitGrid.GridHandle? = nil
	local rollingUid: string? = nil
	local spinThread: thread? = nil
	local spinLabels: { TextLabel } = {}
	local rollReadyAt = 0
	local cooldownThread: thread? = nil
	local destroyed = false
	local redraw: () -> ()
	-- Um pedido por vez na aba: evita duplo clique gerar dois TxIds. Liberado em sucesso, erro e exceção.
	local busy = false
	local function runLocked<T>(
		button: PixelComponents.ButtonHandle?,
		call: () -> Types.Response<T>,
		onOk: ((data: T) -> ())?,
		onFail: ((failure: Types.Failure) -> ())?
	)
		if busy or (button ~= nil and not button:IsEnabled()) then
			return
		end
		busy = true
		Requests.Run(button, function(): Types.Response<T>
			local ok, result = pcall(call)
			busy = false
			if not ok then
				error(result, 0)
			end
			return result
		end, onOk, onFail)
	end

	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, host)

	-- ------------------------------------------------------------------
	-- Barra de filtros (uma linha; no celular rola na horizontal)
	-- ------------------------------------------------------------------

	local bar: ScrollingFrame = New("ScrollingFrame", {
		Name = "Toolbar",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, PILL_HEIGHT + 10),
		CanvasSize = UDim2.fromScale(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.X,
		ScrollingDirection = Enum.ScrollingDirection.X,
		ScrollBarThickness = 4,
		LayoutOrder = 1,
	}, host)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, bar)

	local function pill(text: string, order: number, onClick: () -> ()): PixelComponents.ButtonHandle
		local handle = PixelComponents.PixelButton(bar, {
			Text = text,
			Variant = "Ghost",
			Size = UDim2.fromOffset(120, PILL_HEIGHT),
			LayoutOrder = order,
			TextSize = TextSize.Small,
			OnClick = onClick,
		})
		handle.Label.TextWrapped = false
		return handle
	end

	local gearButton: PixelComponents.ButtonHandle
	local crestButton: PixelComponents.ButtonHandle
	local slotButton: PixelComponents.ButtonHandle
	local rarityButton: PixelComponents.ButtonHandle
	local sortButton: PixelComponents.ButtonHandle

	local function updateBar()
		local compact = Viewport.IsCompact()
		local height = math.max(PILL_HEIGHT, Viewport.MinTouch())
		bar.Size = UDim2.new(1, 0, 0, height + 10)
		local counts = GearLogic.Counts(items)
		gearButton:SetText(`GEAR ({counts.Gear})`)
		gearButton:SetVariant(if kind == "Gear" then "Primary" else "Ghost")
		crestButton:SetText(if compact then `CREST ({counts.Crest})` else `CRESTS ({counts.Crest})`)
		crestButton:SetVariant(if kind == "Crest" then "Primary" else "Ghost")
		slotButton:SetText(if slotFilter ~= nil then GearLogic.SlotLabel(slotFilter) else "Slot")
		slotButton:SetVariant(if slotFilter ~= nil then "Primary" else "Ghost")
		slotButton.Button.Visible = kind == "Gear"
		rarityButton:SetText(if rarityFilter ~= nil then Lookup.RarityName(rarityFilter) else "Raridade")
		rarityButton:SetVariant(if rarityFilter ~= nil then "Primary" else "Ghost")
		sortButton:SetText(GearLogic.SortShortLabel(sortId))
		sortButton:SetVariant("Secondary")
		gearButton.Button.Size = UDim2.fromOffset(if compact then 112 else 130, height)
		crestButton.Button.Size = UDim2.fromOffset(if compact then 124 else 150, height)
		slotButton.Button.Size = UDim2.fromOffset(if compact then 116 else 130, height)
		rarityButton.Button.Size = UDim2.fromOffset(if compact then 112 else 116, height)
		sortButton.Button.Size = UDim2.fromOffset(if compact then 96 else 100, height)
	end

	gearButton = pill("GEAR", 1, function()
		if kind ~= "Gear" then
			kind = "Gear"
			slotFilter = nil
			lastSignature = ""
			redraw()
		end
	end)
	crestButton = pill("CRESTS", 2, function()
		if kind ~= "Crest" then
			kind = "Crest"
			lastSignature = ""
			redraw()
		end
	end)
	slotButton = pill("Slot", 3, function()
		slotFilter = GearLogic.Cycle(GearLogic.GearSlots, slotFilter)
		lastSignature = ""
		redraw()
	end)
	rarityButton = pill("Raridade", 4, function()
		rarityFilter = GearLogic.Cycle(RARITIES, rarityFilter)
		lastSignature = ""
		redraw()
	end)
	sortButton = pill("", 5, function()
		sortId = GearLogic.NextSort(sortId)
		lastSignature = ""
		redraw()
	end)
	trove:Add(Viewport.Changed:Connect(updateBar))

	-- ------------------------------------------------------------------
	-- Grade
	-- ------------------------------------------------------------------

	local function applySelection()
		for uid, tile in tiles do
			tile:SetSelected(uid == selectedUid)
		end
	end

	local newGrid = UnitGrid.new(host, {
		MinCell = 110,
		MaxColumns = 5,
		Rows = 3,
		EmptyText = "Nada por aqui ainda. Equipamentos e Crests vêm de conteúdo avançado, como as Raids.",
		Size = UDim2.fromScale(1, 0),
		LayoutOrder = 2,
		Render = function(raw: any, holder: Frame, tileTrove: Trove.Trove)
			local item = raw :: GearLogic.Item
			local tile = UnitTile.new(holder, {
				Kind = "Item",
				IconKey = item.IconKey,
				Rarity = item.Rarity,
				RarityRank = item.RarityRank,
				LevelText = if item.Kind == "Gear" and item.Level > 0 then `+{item.Level}` else nil,
				Locked = item.Locked,
				Equipped = item.EquippedTo ~= nil,
				Selected = selectedUid == item.Uid,
				Name = "GearTile_" .. item.Uid,
				OnClick = function()
					selectedUid = item.Uid
					applySelection()
					redraw()
				end,
			})
			tiles[item.Uid] = tile
			tileTrove:Add(function()
				tiles[item.Uid] = nil
				tile:Destroy()
			end)
		end,
	})
	grid = newGrid
	New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, newGrid.Root)

	-- ------------------------------------------------------------------
	-- Inspetor: rodapé
	-- ------------------------------------------------------------------

	local function footerRow(height: number, order: number): Frame
		return UnitInspector.FooterRow(inspector, height, order)
	end

	local function manageHeight(): number
		return (if Viewport.IsCompact() then ROW_HEIGHT_COMPACT else ROW_HEIGHT) - 4
	end

	local function actionHeight(): number
		return if Viewport.IsCompact() then ACTION_HEIGHT_COMPACT else ACTION_HEIGHT
	end

	-- EQUIPAR (abre seletor de herói) / REMOVER, TRAVAR e VENDER (confirmação só na venda).
	local function addManageRow(item: GearLogic.Item, order: number)
		local row = footerRow(manageHeight(), order)
		local equipped = item.EquippedTo ~= nil
		local equip: PixelComponents.ButtonHandle
		equip = PixelComponents.PixelButton(row, {
			Text = if equipped then "REMOVER" else "EQUIPAR",
			Variant = if equipped then "Ghost" else "Secondary",
			Size = UDim2.new(1 / 3, -4, 1, 0),
			LayoutOrder = 1,
			TextSize = TextSize.Small,
			OnClick = function()
				if equipped then
					runLocked(equip, function(): Types.Response<any>
						if item.Kind == "Crest" then
							return NetworkClient.UnequipCrest(item.Uid)
						end
						return NetworkClient.UnequipGear(item.Uid)
					end, nil, nil)
				else
					ItemPicker.PickHeroForItem(item)
				end
			end,
		})
		local lock: PixelComponents.ButtonHandle
		lock = PixelComponents.PixelButton(row, {
			Text = if item.Locked then "DESTRAVAR" else "TRAVAR",
			Variant = "Ghost",
			Size = UDim2.new(1 / 3, -4, 1, 0),
			LayoutOrder = 2,
			TextSize = TextSize.Small,
			OnClick = function()
				runLocked(lock, function()
					return NetworkClient.LockUnit(item.Uid, not item.Locked)
				end, nil, nil)
			end,
		})
		local sell: PixelComponents.ButtonHandle
		sell = PixelComponents.PixelButton(row, {
			Text = `VENDER\n+{Format.Number(GearData.SellGold(item))}`,
			Variant = "Danger",
			Size = UDim2.new(1 / 3, -4, 1, 0),
			LayoutOrder = 3,
			TextSize = TextSize.Small,
			OnClick = function()
				if item.Locked or item.EquippedTo ~= nil then
					PixelComponents.Message(
						"Não dá para vender",
						"Destrave e remova o item do herói antes de vender."
					)
					return
				end
				PixelComponents.Confirm({
					Title = "Vender item?",
					Body = `{item.Name} será vendido por {Format.Number(GearData.SellGold(item))} de ouro. Isso não pode ser desfeito.`,
					ConfirmText = "Vender",
					Danger = true,
					OnConfirm = function()
						runLocked(sell, function()
							return NetworkClient.SellUnits({ item.Uid })
						end, nil, nil)
					end,
				})
			end,
		})
	end

	-- ------------------------------------------------------------------
	-- Inspetor: linhas de custo (Extra)
	-- ------------------------------------------------------------------

	local function addCostLines(parent: Instance, plan: GearLogic.CostPlan, firstOrder: number)
		for index, line in plan.Lines do
			local row: Frame = New("Frame", {
				Name = "Cost_" .. line.Currency,
				BackgroundColor3 = Color.Night,
				Size = UDim2.new(1, 0, 0, 38),
				LayoutOrder = firstOrder + index,
			}, parent)
			New("UIStroke", {
				Color = if line.Ok then Color.SurfaceHi else BAD_RED,
				Thickness = 2,
				ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
			}, row)
			local name = PixelComponents.Label(row, GearData.CurrencyName(line.Currency), "Muted", {
				Position = UDim2.fromOffset(8, 0),
				Size = UDim2.new(0.4, -8, 1, 0),
				TextSize = TextSize.Small,
			})
			PixelComponents.FitText(name, TextSize.Small, 12)
			local amount =
				PixelComponents.Label(row, `{Format.Number(line.Have)}/{Format.Number(line.Amount)}`, "Number", {
					Position = UDim2.fromScale(0.4, 0),
					Size = UDim2.new(0.6, -8, 1, 0),
					TextSize = TextSize.Small,
					AlignX = Enum.TextXAlignment.Right,
					Color = if line.Ok then OK_GREEN else BAD_RED,
				})
			PixelComponents.FitText(amount, TextSize.Small, 12)
		end
	end

	local function extraHolder(title: string): Frame
		local holder: Frame = New("Frame", {
			Name = "GearExtra",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 1,
		}, inspector.Extra)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, holder)
		PixelComponents.Label(holder, title, "Title", {
			Size = UDim2.new(1, 0, 0, 28),
			TextSize = TextSize.Small,
			Color = Color.BrassHi,
			LayoutOrder = 1,
		})
		return holder
	end

	-- ------------------------------------------------------------------
	-- Gear: Reforge
	-- ------------------------------------------------------------------

	local function drawGear(profile: Types.ClientProfileView, instance: Types.GearInstance)
		local detail = GearData.GearDetail(profile, instance)
		if detail == nil then
			inspector:ShowEmpty("Item não encontrado.")
			return
		end
		local item = detail.Item
		local tags: { string } = {
			GearLogic.SlotLabel(item.Slot),
			GearLogic.ReforgeLabel(item.Level, item.MaxLevel),
		}
		if detail.HeroName ~= nil then
			table.insert(tags, `Em {Format.Truncate(detail.HeroName, 12)}`)
		end
		if item.Soulbound then
			table.insert(tags, "Vinculado")
		end
		inspector:ShowGear({
			Uid = item.Uid,
			Name = item.Name,
			Rarity = item.Rarity,
			RarityRank = item.RarityRank,
			IconKey = item.IconKey,
			Tags = tags,
			Description = detail.Description,
			Rows = detail.Rows,
			PassiveText = detail.PassiveText,
			PassiveNextText = detail.PassiveNextText,
		})

		local plan = GearLogic.ReforgePlan(item.Level, item.MaxLevel, GearData.ReforgeCosts(instance), wallet())
		local holder = extraHolder("REFORGE")
		if plan.Maxed then
			PixelComponents.Label(holder, "Este equipamento já está no Reforge máximo.", "Muted", {
				Wrap = true,
				TextSize = TextSize.Small,
				LayoutOrder = 2,
			})
		else
			addCostLines(holder, plan.Costs, 1)
		end

		local reforgeRow = footerRow(actionHeight(), 1)
		local reforge: PixelComponents.ButtonHandle
		local text = plan.ButtonText
		if not plan.Maxed and not Viewport.IsCompact() then
			text = `{plan.ButtonText}\n{shortCostText(GearData.ReforgeCosts(instance) or {})}`
		end
		reforge = PixelComponents.PixelButton(reforgeRow, {
			Text = text,
			Variant = if plan.Maxed then "Ghost" else "Primary",
			Size = UDim2.fromScale(1, 1),
			TextSize = TextSize.Small,
			OnClick = function()
				runLocked(reforge, function()
					return NetworkClient.ReforgeGear(instance.Uid)
				end, nil, nil)
			end,
		})
		reforge:SetEnabled(plan.Affordable)
		addManageRow(item, 2)
	end

	-- ------------------------------------------------------------------
	-- Crest: Stat Lock e Reroll
	-- ------------------------------------------------------------------

	local function stopSpin()
		rollingUid = nil
		local thread = spinThread
		spinThread = nil
		if thread ~= nil then
			task.cancel(thread)
		end
		table.clear(spinLabels)
		if not destroyed then
			redraw()
		end
	end

	-- Animação curta (só apresentação): as linhas livres embaralham até o servidor responder.
	local function startSpin(uid: string)
		rollingUid = uid
		local random = Random.new()
		local endAt = os.clock() + SPIN_SECONDS
		local thread = task.spawn(function()
			while not destroyed and rollingUid == uid do
				for _, label in spinLabels do
					label.Text = Format.Bonus(random:NextNumber() * 0.2)
				end
				task.wait(SPIN_STEP_SECONDS)
			end
		end)
		spinThread = thread
		redraw()
		return endAt
	end

	local function drawCrest(profile: Types.ClientProfileView, instance: Types.CrestInstance)
		local detail = GearData.CrestDetail(profile, instance)
		if detail == nil then
			inspector:ShowEmpty("Item não encontrado.")
			return
		end
		local item = detail.Item
		if lockedFor ~= instance.Uid then
			lockedFor = instance.Uid
			lockedSlots = {}
		end
		lockedSlots = GearLogic.CleanLocks(lockedSlots, detail.Slots)
		local tags: { string } = { `Rerolls {instance.RerollCount}` }
		if detail.HeroName ~= nil then
			table.insert(tags, `Em {Format.Truncate(detail.HeroName, 12)}`)
		end
		if item.Soulbound then
			table.insert(tags, "Vinculado")
		end
		inspector:ShowGear({
			Uid = item.Uid,
			Name = item.Name,
			Rarity = item.Rarity,
			RarityRank = item.RarityRank,
			IconKey = item.IconKey,
			Tags = tags,
			Description = detail.Description,
			Rows = {},
			PassiveText = nil,
			PassiveNextText = nil,
		})

		local plan = GearLogic.RerollPlan(detail.Slots, lockedSlots, function(lockCount: number): { GearLogic.Cost }
			return GearData.RerollCosts(instance, lockCount)
		end, wallet())
		local lines = GearLogic.RollLines(instance.Rolls, lockedSlots, GearData.PassiveName)
		local spinning = rollingUid == instance.Uid
		table.clear(spinLabels)
		local holder = extraHolder(`PASSIVAS (TRAVAS {plan.LockCount}/{plan.MaxLocks})`)
		local rowHeight = math.max(if Viewport.IsCompact() then ROW_HEIGHT_COMPACT else ROW_HEIGHT, Viewport.MinTouch())
		for _, line in lines do
			local row: Frame = New("Frame", {
				Name = "Roll_" .. line.Index,
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, rowHeight),
				LayoutOrder = line.Index + 1,
			}, holder)
			local lock: PixelComponents.ButtonHandle
			lock = PixelComponents.PixelButton(row, {
				Text = "",
				IconKey = "Lock",
				Variant = if line.Locked then "Primary" else "Ghost",
				Size = UDim2.new(0, rowHeight, 1, 0),
				Name = "LockRoll" .. line.Index,
				OnClick = function()
					local updated, changed = GearLogic.ToggleLock(lockedSlots, line.Index, detail.Slots)
					if not changed then
						PixelComponents.Message(
							"Pelo menos uma linha rola",
							"Deixe ao menos uma passiva sem trava para o Reroll mudar algo."
						)
						return
					end
					lockedSlots = updated
					redraw()
				end,
			})
			lock.Button.Position = UDim2.fromOffset(0, 0)
			local rowFrame = PixelComponents.PixelFrame(row, {
				Style = "Inset",
				Name = "Line",
				Accent = if line.Locked then Color.BrassHi else nil,
				Position = UDim2.fromOffset(rowHeight + 6, 0),
				Size = UDim2.new(1, -(rowHeight + 6), 1, 0),
			})
			local name = PixelComponents.Label(rowFrame.Content, line.Name, "Body", {
				Position = UDim2.fromOffset(8, 0),
				Size = UDim2.new(0.6, -8, 1, 0),
				TextSize = TextSize.Small,
				Color = if line.Locked then Color.BrassHi else nil,
				Wrap = true,
			})
			PixelComponents.FitText(name, TextSize.Small, 12)
			local value = PixelComponents.Label(
				rowFrame.Content,
				if spinning and not line.Locked then "..." else line.Value,
				"Number",
				{
					Position = UDim2.fromScale(0.6, 0),
					Size = UDim2.new(0.4, -8, 1, 0),
					TextSize = TextSize.Small,
					AlignX = Enum.TextXAlignment.Right,
					Color = if line.Locked then Color.BrassHi else OK_GREEN,
				}
			)
			PixelComponents.FitText(value, TextSize.Small, 12)
			if spinning and not line.Locked then
				table.insert(spinLabels, value)
			end
		end
		local costHolder: Frame = New("Frame", {
			Name = "RerollCost",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 20,
		}, holder)
		New("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, costHolder)
		PixelComponents.Label(costHolder, "CUSTO DO REROLL (sobe com as travas)", "Muted", {
			Wrap = true,
			TextSize = TextSize.Small,
			LayoutOrder = 1,
		})
		addCostLines(costHolder, plan.Costs, 1)
		local instant = StateController.OwnsGamepass("InstantCrestRoll")
		PixelComponents.Label(
			holder,
			if instant
				then "Passe Reroll Instantâneo ativo: sem animação nem espera."
				else "Sem o passe Reroll Instantâneo (Loja): o Reroll tem animação e espera curta.",
			"Muted",
			{
				Wrap = true,
				TextSize = TextSize.Small,
				Color = if instant then Color.TealHi else nil,
				LayoutOrder = 30,
			}
		)

		local rollRow = footerRow(actionHeight(), 1)
		local waiting = not instant and os.clock() < rollReadyAt
		local roll: PixelComponents.ButtonHandle
		local label = if spinning then "ROLANDO..." elseif waiting then "AGUARDE..." else "ROLAR"
		if not spinning and not waiting and not Viewport.IsCompact() then
			label = `ROLAR\n{shortCostText(GearData.RerollCosts(instance, plan.LockCount))}`
		end
		roll = PixelComponents.PixelButton(rollRow, {
			Text = label,
			Variant = "Primary",
			Size = UDim2.fromScale(1, 1),
			TextSize = TextSize.Small,
			OnClick = function()
				local endAt = 0.0
				if not instant then
					endAt = startSpin(instance.Uid)
				end
				runLocked(roll, function()
					return NetworkClient.RerollCrest(instance.Uid, lockedSlots)
				end, function()
					if instant then
						return
					end
					rollReadyAt = os.clock() + GameConstants.CrestSystem.RerollCooldownSeconds
					local remaining = math.max(0, endAt - os.clock())
					task.delay(remaining, function()
						stopSpin()
						local thread = cooldownThread
						if thread ~= nil then
							task.cancel(thread)
						end
						cooldownThread = task.delay(GameConstants.CrestSystem.RerollCooldownSeconds, function()
							cooldownThread = nil
							if not destroyed then
								redraw()
							end
						end)
					end)
				end, function()
					stopSpin()
				end)
			end,
		})
		roll:SetEnabled(plan.Affordable and not spinning and not waiting)
		addManageRow(item, 2)
	end

	-- ------------------------------------------------------------------
	-- Redesenho
	-- ------------------------------------------------------------------

	local function drawInspector(profile: Types.ClientProfileView)
		inspector:ClearFooter()
		local uid = selectedUid
		if uid == nil then
			inspector:ShowEmpty(
				if kind == "Gear"
					then "Escolha um equipamento para ver os atributos, reforjar e equipar."
					else "Escolha um Crest para ver as passivas e rolar."
			)
			return
		end
		local gear = profile.Inventory.Gear[uid]
		local crest = profile.Inventory.Crests[uid]
		if gear ~= nil then
			drawGear(profile, gear)
		elseif crest ~= nil then
			drawCrest(profile, crest)
		else
			inspector:ShowEmpty("Item não encontrado.")
		end
	end

	redraw = function()
		if destroyed then
			return
		end
		local profile = StateController.GetProfile()
		items = GearData.Collect(profile)
		updateBar()
		local filtered = GearLogic.Filter(items, { Kind = kind, Slot = slotFilter, Rarity = rarityFilter })
		GearLogic.Sort(filtered, sortId)
		visible = filtered
		local signature = `{kind}|{slotFilter or ""}|{rarityFilter or ""}|{sortId}#{GearLogic.Signature(filtered)}`
		local current = grid
		if current ~= nil and signature ~= lastSignature then
			lastSignature = signature
			current:SetItems(filtered, true)
		end
		-- A escolha tem de ser do tipo mostrado; se sumiu (vendida) cai no primeiro visível.
		local selectedItem = GearLogic.Find(items, selectedUid)
		if selectedItem == nil or selectedItem.Kind ~= kind then
			selectedUid = GearLogic.ReconcileSelection(nil, visible, items)
		end
		applySelection()
		drawInspector(profile)
	end

	trove:Add(function()
		destroyed = true
		local thread = spinThread
		spinThread = nil
		if thread ~= nil then
			task.cancel(thread)
		end
		local cooldown = cooldownThread
		cooldownThread = nil
		if cooldown ~= nil then
			task.cancel(cooldown)
		end
		local current = grid
		grid = nil
		if current ~= nil then
			current:Destroy()
		end
	end)

	return {
		Redraw = function(_self: Handle)
			redraw()
		end,
	}
end

return GearTab
