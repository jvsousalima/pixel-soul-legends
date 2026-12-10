--!strict
--[[
	BadgesIndexPanel.luau — Conquistas, títulos, Bestiário e marcos de Index (Agente 5).

	Conquistas e marcos são concedidos/validados pelo servidor. Unidades ainda não descobertas aparecem
	como silhueta. O resgate de marco e a troca de título são pedidos ao servidor.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local BadgeCatalog = require("@game/ReplicatedStorage/Shared/Constants/BadgeCatalog")
local TitleCatalog = require("@game/ReplicatedStorage/Shared/Constants/TitleCatalog")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")
local PetCatalog = require("@game/ReplicatedStorage/Shared/Constants/PetCatalog")
local QuestCatalog = require("@game/ReplicatedStorage/Shared/Constants/QuestCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local Progress = require("../Progress")
local Format = require("../Format")
local Lookup = require("../Lookup")
local Theme = require("../Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local PILLAR_NAMES: { [string]: string } = {
	Onboarding = "Primeiros passos",
	Progression = "Progressão",
	Mastery = "Maestria",
	Collection = "Coleção",
	Social = "Social",
}

local STAT_NAMES: { [string]: string } = {
	Attack = "ATQ",
	Defense = "DEF",
	MaxHp = "VIDA",
	Speed = "VEL",
	CritChance = "CRIT",
	CritDamage = "DANO CRIT",
}

local base: PanelBase.Handle? = nil

local function rewardText(bundle: Types.RewardBundle): string
	local parts: { string } = {}
	for _, line in Lookup.RewardLines(bundle, nil, Format.Number) do
		table.insert(parts, line.Text)
	end
	return if #parts > 0 then table.concat(parts, ", ") else "-"
end

local function bonusText(def: Types.IndexMilestoneDef): string
	local parts: { string } = {}
	for _, modifier in def.Modifiers do
		table.insert(parts, `{STAT_NAMES[modifier.Stat] or modifier.Stat} {Format.Bonus(modifier.Percent)}`)
	end
	if def.GoldBonusPercent > 0 then
		table.insert(parts, `Ouro {Format.Bonus(def.GoldBonusPercent)}`)
	end
	return if #parts > 0 then table.concat(parts, ", ") else "-"
end

type Discovered = {
	Kind: "Hero" | "Pet",
	DefId: string,
	Known: boolean,
	Shiny: boolean,
}

local function mount(content: GuiObject, trove: Trove.Trove)
	local tab = "Badges"
	local tabs: PixelComponents.TabsHandle
	local redraw: () -> () = function() end

	local root: Frame = New("Frame", {
		Name = "BadgesIndex",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	tabs = PixelComponents.Tabs(root, {
		Tabs = {
			{ Id = "Badges", Text = "Conquistas" },
			{ Id = "Titles", Text = "Títulos" },
			{ Id = "Bestiary", Text = "Bestiário" },
			{ Id = "Milestones", Text = "Marcos" },
		},
		Initial = "Badges",
		Size = UDim2.new(1, 0, 0, 52),
		OnSelect = function(id: string)
			tab = id
			redraw()
		end,
	})
	local summary = PixelComponents.Label(root, "", "Body", {
		Position = UDim2.fromOffset(0, 58),
		Size = UDim2.new(1, 0, 0, 28),
		TextSize = TextSize.Small,
	})
	local body: Frame = New("Frame", {
		Name = "Body",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, 90),
		Size = UDim2.new(1, 0, 1, -90),
	}, root)

	local list = PixelComponents.ScrollArea(body, { Name = "List", Gap = 8 })
	local pager = PixelComponents.GridPager(body, {
		CellSize = PixelComponents.UnitCardSize,
		Gap = 8,
		PageSize = 24,
		EmptyText = "Nenhuma unidade no catálogo.",
		Render = function(item: any, holder: Frame, cardTrove: Trove.Trove)
			local entry = item :: Discovered
			local hero = if entry.Kind == "Hero" then HeroCatalog.ById[entry.DefId] else nil
			local pet = if entry.Kind == "Pet" then PetCatalog.ById[entry.DefId] else nil
			local rarity: string = if hero ~= nil then hero.Rarity elseif pet ~= nil then pet.Rarity else "Common"
			local element: string = if hero ~= nil then hero.Element elseif pet ~= nil then pet.Element else "Light"
			local card = PixelComponents.UnitCard(holder, {
				DefId = entry.DefId,
				Kind = entry.Kind,
				Rarity = rarity,
				Element = element,
				Role = if hero ~= nil then hero.Role else nil,
				Shiny = entry.Shiny,
				Silhouette = not entry.Known,
				Dim = not entry.Known,
			})
			cardTrove:Add(function()
				card:Destroy()
			end)
		end,
	})
	trove:Add(function()
		pager:Destroy()
	end)

	local function clearList()
		for _, child in list.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
	end

	local function drawBadges(profile: Types.ClientProfileView)
		local order = 0
		local lastPillar = ""
		local earned = 0
		for _, key in BadgeCatalog.Order do
			local def = BadgeCatalog.ById[key]
			if def ~= nil then
				local got = profile.Badges.Awarded[key] ~= nil
				if got then
					earned += 1
				end
				if def.Pillar ~= lastPillar then
					lastPillar = def.Pillar
					order += 1
					PixelComponents.Label(list.Scroll, PILLAR_NAMES[def.Pillar] or def.Pillar, "Title", {
						LayoutOrder = order,
						TextSize = TextSize.Small,
						Color = Color.BrassHi,
					})
				end
				order += 1
				local frame = PixelComponents.PixelFrame(list.Scroll, {
					Style = "Card",
					LayoutOrder = order,
					Size = UDim2.new(1, 0, 0, 100),
					Accent = if got then Color.Teal else Color.SurfaceHi,
				})
				PixelComponents.Label(frame.Content, def.Name, "Title", {
					Position = UDim2.fromOffset(6, 2),
					Size = UDim2.new(1, -150, 0, 28),
					TextSize = TextSize.Small,
					Truncate = true,
				})
				PixelComponents.Label(frame.Content, def.Description, "Muted", {
					Position = UDim2.fromOffset(6, 30),
					Size = UDim2.new(1, -150, 0, 26),
					TextSize = TextSize.Small,
					Truncate = true,
				})
				local reward = `Recompensa: {rewardText(def.Reward)}`
				if def.TitleId ~= nil then
					reward ..= ` + título {Lookup.TitleName(def.TitleId)}`
				end
				PixelComponents.Label(frame.Content, reward, "Body", {
					Position = UDim2.fromOffset(6, 58),
					Size = UDim2.new(1, -150, 0, 26),
					TextSize = TextSize.Small,
					Color = Color.BrassHi,
					Truncate = true,
				})
				PixelComponents.Label(frame.Content, if got then "CONQUISTADA" else "PENDENTE", "Number", {
					AnchorPoint = Vector2.new(1, 0.5),
					Position = UDim2.new(1, -6, 0.5, 0),
					Size = UDim2.fromOffset(140, 28),
					AlignX = Enum.TextXAlignment.Right,
					TextSize = TextSize.Small,
					Color = if got then Color.TealHi else Color.Muted,
				})
			end
		end
		summary.Text = `Conquistas: {earned}/{#BadgeCatalog.Order}`
	end

	local function drawTitles(profile: Types.ClientProfileView)
		local equipped = profile.Titles.Equipped
		local owned = 0
		local order = 0
		for _, id in TitleCatalog.Order do
			local def = TitleCatalog.ById[id]
			if def ~= nil then
				local has = profile.Titles.Owned[id] == true
				if has then
					owned += 1
				end
				order += 1
				local frame = PixelComponents.PixelFrame(list.Scroll, {
					Style = "Card",
					LayoutOrder = order,
					Size = UDim2.new(1, 0, 0, 92),
					Accent = if equipped == id then Color.Brass elseif has then Color.Teal else Color.SurfaceHi,
				})
				PixelComponents.Label(frame.Content, def.Name, "Title", {
					Position = UDim2.fromOffset(6, 2),
					Size = UDim2.new(1, -190, 0, 28),
					TextSize = TextSize.Small,
					Color = if has then Lookup.TitleColor(id) else Color.Muted,
					Truncate = true,
				})
				PixelComponents.Label(frame.Content, def.Description, "Muted", {
					Position = UDim2.fromOffset(6, 32),
					Size = UDim2.new(1, -190, 0, 46),
					TextSize = TextSize.Small,
					Wrap = true,
					AlignY = Enum.TextYAlignment.Top,
				})
				local button: PixelComponents.ButtonHandle
				button = PixelComponents.PixelButton(frame.Content, {
					Text = if equipped == id then "Remover" elseif has then "Equipar" else "Bloqueado",
					Variant = if has then "Primary" else "Ghost",
					AnchorPoint = Vector2.new(1, 0.5),
					Position = UDim2.new(1, -6, 0.5, 0),
					Size = UDim2.fromOffset(170, 52),
					OnClick = function()
						Requests.Run(button, function()
							return NetworkClient.EquipTitle(if equipped == id then "" else id)
						end, nil, nil)
					end,
				})
				button:SetEnabled(has)
			end
		end
		summary.Text = `Títulos: {owned}/{#TitleCatalog.Order}`
	end

	local function drawMilestones(profile: Types.ClientProfileView)
		local entries, total = Progress.IndexEntries(profile.Index)
		summary.Text = `Index: {entries}/{total} entradas descobertas`
		local order = 0
		for _, id in QuestCatalog.IndexMilestones.Order do
			local def = QuestCatalog.IndexMilestones.ById[id]
			local claimed = profile.Index.ClaimedMilestones[id] == true
			local ready = entries >= def.RequiredEntries
			order += 1
			local frame = PixelComponents.PixelFrame(list.Scroll, {
				Style = "Card",
				LayoutOrder = order,
				Size = UDim2.new(1, 0, 0, 128),
				Accent = if claimed then Color.SurfaceHi elseif ready then Color.Brass else Color.BrassDark,
			})
			PixelComponents.Label(frame.Content, `{def.Name} ({def.RequiredEntries} entradas)`, "Title", {
				Position = UDim2.fromOffset(6, 2),
				Size = UDim2.new(1, -170, 0, 28),
				TextSize = TextSize.Small,
				Truncate = true,
			})
			local bar = PixelComponents.AnimatedBar(frame.Content, {
				Position = UDim2.fromOffset(6, 32),
				Size = UDim2.new(1, -170, 0, 22),
				Color = if ready then Color.Teal else Color.Brass,
				ShowText = true,
			})
			local shown = math.min(entries, def.RequiredEntries)
			bar:SetValue(shown / math.max(1, def.RequiredEntries), true)
			bar:SetText(`{shown}/{def.RequiredEntries}`)
			PixelComponents.Label(frame.Content, `Bônus permanente: {bonusText(def)}`, "Body", {
				Position = UDim2.fromOffset(6, 58),
				Size = UDim2.new(1, -170, 0, 24),
				TextSize = TextSize.Small,
				Color = Color.TealHi,
				Truncate = true,
			})
			PixelComponents.Label(frame.Content, `Recompensa: {rewardText(def.Reward)}`, "Body", {
				Position = UDim2.fromOffset(6, 84),
				Size = UDim2.new(1, -170, 0, 24),
				TextSize = TextSize.Small,
				Color = Color.BrassHi,
				Truncate = true,
			})
			local claim: PixelComponents.ButtonHandle
			claim = PixelComponents.PixelButton(frame.Content, {
				Text = if claimed then "Resgatado" elseif ready then "Resgatar" else "Falta coleção",
				Variant = if ready and not claimed then "Primary" else "Ghost",
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -6, 0.5, 0),
				Size = UDim2.fromOffset(150, 52),
				OnClick = function()
					Requests.Run(claim, function()
						return NetworkClient.ClaimIndexMilestone(id)
					end, nil, nil)
				end,
			})
			claim:SetEnabled(ready and not claimed)
		end
	end

	local function drawBestiary(profile: Types.ClientProfileView)
		local entries, total = Progress.IndexEntries(profile.Index)
		summary.Text = `Descobertas: {entries}/{total} (inclui despertos e pets Shiny)`
		local items: { Discovered } = {}
		for _, id in HeroCatalog.Order do
			table.insert(items, { Kind = "Hero", DefId = id, Known = profile.Index.Heroes[id] == true, Shiny = false })
		end
		for _, id in PetCatalog.Order do
			table.insert(items, {
				Kind = "Pet",
				DefId = id,
				Known = profile.Index.Pets[id] == true,
				Shiny = profile.Index.ShinyPets[id] == true,
			})
		end
		pager:SetItems(items, true)
	end

	redraw = function()
		clearList()
		local profile = StateController.GetProfile()
		local showPager = tab == "Bestiary"
		pager.Root.Visible = showPager
		list.Scroll.Visible = not showPager
		if tab == "Badges" then
			drawBadges(profile)
		elseif tab == "Titles" then
			drawTitles(profile)
		elseif tab == "Milestones" then
			drawMilestones(profile)
		else
			drawBestiary(profile)
		end
		tabs:SetBadge("Milestones", Progress.ClaimableMilestones(profile))
	end

	base = PanelBase.new(trove, {
		Sections = { "Badges", "Titles", "Index", "Inventory" },
		Redraw = redraw,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "BadgesIndex",
	Title = "Conquistas e Index",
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
