--!strict
--[[
	ModesCampaignTab.luau — Aba CAMPANHA do ModesPanel (Agente 5).

	10 capítulos x 10 estágios, com estado (vencido, disponível, bloqueado), poder recomendado x poder do
	time, recompensa, inimigos e elemento. Modos ainda sem servidor (Boss Rush, Rush Elemental) aparecem
	discretos como "Em breve", com o requisito. Iniciar a batalha é sempre um pedido ao servidor.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local StageCatalog = require("@game/ReplicatedStorage/Shared/Constants/StageCatalog")
local ModeCatalog = require("@game/ReplicatedStorage/Shared/Constants/ModeCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local StateController = require("../Controllers/StateController")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local PixelComponents = require("./PixelComponents")
local PanelBase = require("./PanelBase")
local Requests = require("./Requests")
local Progress = require("./Progress")
local TeamMath = require("./TeamMath")
local Format = require("./Format")
local Lookup = require("./Lookup")
local Theme = require("./Theme")
local Viewport = require("./Viewport")
local ModesWidgets = require("./ModesWidgets")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local ROW_HEIGHT = 140

local function uniqueEnemyNames(stage: Types.StageDef): (string, string?)
	local seen: { [string]: boolean } = {}
	local names: { string } = {}
	local element: string? = nil
	for _, wave in stage.Waves do
		for _, enemyId in wave.EnemyIds do
			if not seen[enemyId] then
				seen[enemyId] = true
				table.insert(names, Lookup.NameOf(enemyId))
				local enemy = Lookup.Enemy(enemyId)
				if enemy ~= nil and (element == nil or enemy.IsBoss) then
					element = enemy.Element :: string
				end
			end
		end
	end
	return table.concat(names, ", "), element
end

local function rewardText(bundle: Types.RewardBundle): string
	local lines = Lookup.RewardLines(bundle, nil, Format.Number)
	local parts: { string } = {}
	for _, line in lines do
		table.insert(parts, line.Text)
	end
	return if #parts > 0 then table.concat(parts, ", ") else "sem recompensa"
end

local ModesCampaignTab = {}

function ModesCampaignTab.Build(content: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local base: PanelBase.Handle? = nil
	local chapter = 1
	local followed = false

	local root: Frame = New("Frame", {
		Name = "Modes",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, content)
	local header: Frame = New("Frame", {
		Name = "Header",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 56),
	}, root)
	local previous: PixelComponents.ButtonHandle
	local nextChapter: PixelComponents.ButtonHandle
	local redraw: () -> () = function() end
	previous = PixelComponents.PixelButton(header, {
		Text = "<",
		Variant = "Secondary",
		Size = UDim2.fromOffset(math.max(64, Viewport.MinTouch()), 52),
		OnClick = function()
			chapter = math.max(1, chapter - 1)
			redraw()
		end,
	})
	nextChapter = PixelComponents.PixelButton(header, {
		Text = ">",
		Variant = "Secondary",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(math.max(64, Viewport.MinTouch()), 52),
		OnClick = function()
			chapter = math.min(GameConstants.Progression.StoryChapters, chapter + 1)
			redraw()
		end,
	})
	local chapterLabel = PixelComponents.Label(header, "", "Title", {
		Position = UDim2.fromOffset(72, 0),
		Size = UDim2.new(1, -144, 0, 52),
		AlignX = Enum.TextXAlignment.Center,
		TextSize = TextSize.Body,
		Truncate = true,
	})
	local list = PixelComponents.ScrollArea(root, {
		Name = "Stages",
		Position = UDim2.fromOffset(0, 64),
		Size = UDim2.new(1, 0, 1, -64),
		Gap = 8,
	})

	local function addStageRow(profile: Types.ClientProfileView, stage: Types.StageDef, power: number)
		local cleared = Progress.IsStageCleared(profile, stage.Chapter, stage.Stage)
		local unlocked = Progress.IsStageUnlocked(profile, stage.Chapter, stage.Stage)
		local frame = PixelComponents.PixelFrame(list.Scroll, {
			Style = "Card",
			Name = "Stage" .. stage.Stage,
			LayoutOrder = stage.Stage,
			Size = UDim2.new(1, 0, 0, ROW_HEIGHT),
			Accent = if cleared then Color.Teal elseif unlocked then Color.Brass else Color.SurfaceHi,
		})
		local enemies, element = uniqueEnemyNames(stage)
		local isBoss = stage.Stage == GameConstants.Progression.StagesPerChapter
		local state = if cleared then "VENCIDO" elseif unlocked then "DISPONÍVEL" else "BLOQUEADO"
		PixelComponents.Label(
			frame.Content,
			`{stage.Chapter}-{stage.Stage} {stage.Name}{if isBoss then " (CHEFE)" else ""}`,
			"Title",
			{
				Size = UDim2.new(1, -190, 0, 28),
				Position = UDim2.fromOffset(6, 2),
				TextSize = TextSize.Small,
				Truncate = true,
			}
		)
		PixelComponents.Label(frame.Content, state, "Number", {
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -6, 0, 2),
			Size = UDim2.fromOffset(180, 28),
			AlignX = Enum.TextXAlignment.Right,
			TextSize = TextSize.Small,
			Color = if cleared then Color.TealHi elseif unlocked then Color.BrassHi else Color.Muted,
		})
		local powerOk = power >= stage.RecommendedPower
		PixelComponents.Label(
			frame.Content,
			`Poder {Format.Number(power)} / recomendado {Format.Number(stage.RecommendedPower)}{if powerOk
				then ""
				else " - ABAIXO"}`,
			"Body",
			{
				Position = UDim2.fromOffset(6, 32),
				Size = UDim2.new(1, -170, 0, 26),
				TextSize = TextSize.Small,
				Color = if powerOk then Color.TealHi else Color.EmberHi,
				Truncate = true,
			}
		)
		PixelComponents.Label(
			frame.Content,
			`Inimigos: {enemies}{if element ~= nil then ` ({Lookup.ElementName(element)})` else ""}`,
			"Muted",
			{
				Position = UDim2.fromOffset(6, 58),
				Size = UDim2.new(1, -170, 0, 26),
				TextSize = TextSize.Small,
				Truncate = true,
			}
		)
		PixelComponents.Label(
			frame.Content,
			`{if cleared then "Repetição" else "Primeira vez"}: {rewardText(
				if cleared then stage.RepeatReward else stage.FirstClearReward
			)}`,
			"Muted",
			{
				Position = UDim2.fromOffset(6, 84),
				Size = UDim2.new(1, -170, 0, 26),
				TextSize = TextSize.Small,
				Truncate = true,
			}
		)
		if element ~= nil then
			local icon: Frame = New("Frame", {
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.new(1, -6, 0, 34),
				Size = UDim2.fromOffset(32, 32),
			}, frame.Content)
			SpriteRenderer.CreateIcon(icon, element)
		end
		local play: PixelComponents.ButtonHandle
		play = PixelComponents.PixelButton(frame.Content, {
			Text = if cleared then "Repetir" else "Jogar",
			Variant = if unlocked then "Primary" else "Ghost",
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, -6, 1, -4),
			Size = UDim2.fromOffset(140, 48),
			OnClick = function()
				Requests.Run(play, function()
					return Requests.StartStage(stage.Id)
				end, nil, nil)
			end,
		})
		play:SetEnabled(unlocked)
	end

	redraw = function()
		for _, child in list.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		local profile = StateController.GetProfile()
		if not followed then
			followed = true
			local index = Progress.NextStageIndex(profile)
			chapter = (CombatMath.StageFromIndex(index))
		end
		chapterLabel.Text = `Capítulo {chapter}/{GameConstants.Progression.StoryChapters}`
		previous:SetEnabled(chapter > 1)
		nextChapter:SetEnabled(chapter < GameConstants.Progression.StoryChapters)
		local power = TeamMath.Summarize(profile).Power
		for stageNumber = 1, GameConstants.Progression.StagesPerChapter do
			local stage = StageCatalog.ById[Progress.StageId(chapter, stageNumber)]
			if stage ~= nil then
				addStageRow(profile, stage, power)
			end
		end

		local account = profile.Account
		local order = 100
		local first = true
		for _, modeId in ModeCatalog.Order do
			local mode = ModeCatalog.ById[modeId]
			if mode ~= nil and (mode.Kind == "BossRush" or mode.Kind == "ElementalRush") then
				if first then
					first = false
					order += 1
					PixelComponents.Label(list.Scroll, "Em breve", "Title", {
						LayoutOrder = order,
						TextSize = TextSize.Small,
						Color = Color.Muted,
					})
				end
				order += 1
				local requirement = `Requer nível {mode.UnlockAccountLevel}`
				if mode.UnlockChapter > 0 then
					requirement ..= ` e capítulo {mode.UnlockChapter} concluído`
				end
				local met = account.Level >= mode.UnlockAccountLevel
					and account.HighestChapterCleared >= mode.UnlockChapter
				PixelComponents.Label(
					list.Scroll,
					`{mode.Name} - em breve. {requirement}{if met then " (você já cumpre)" else ""}.`,
					"Muted",
					{ LayoutOrder = order, Wrap = true, TextSize = TextSize.Small }
				)
			end
		end
	end

	base = PanelBase.new(trove, {
		Sections = { "Account", "Inventory", "Team", "Index" },
		Redraw = redraw,
		OnHide = function()
			followed = false
			local handle = base
			if handle ~= nil then
				handle.Invalidate()
			end
		end,
	})
	return {
		Root = root,
		Show = function()
			root.Visible = true
			local handle = base
			if handle ~= nil then
				handle.Open()
			end
		end,
		Hide = function()
			root.Visible = false
			local handle = base
			if handle ~= nil then
				handle.Close()
			end
		end,
	}
end

return ModesCampaignTab
