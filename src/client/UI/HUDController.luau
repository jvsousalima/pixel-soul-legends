--!strict
--[[
	HUDController.luau — HUD do lobby e da batalha (Agente 5).

	Lobby: moedas (BoundGems x PremiumGems bem distintas), nível/XP, bônus de amigos, menu de painéis com
	pílulas de pendência e o botão JOGAR (próximo estágio da campanha).
	Batalha: topo (estágio, onda, sair, Auto, velocidade 1x/2x/3x, Auto-Continue), barra de chefe,
	4 botões de Ultimate (HP, energia, pronta, morto/atordoado), aviso INTERROMPA! com o tempo REAL
	restante, e a tela de resultado (estrelas, recompensas, Repetir/Próximo/Lobby).

	Regras:
	- Ultimates, Auto e Sair estão ligados às InputActions por InputBinding.UIButton: NÃO há Activated
	  nesses botões (evita disparo duplo). Velocidade e Auto-Continue usam Activated.
	- Só atualiza o que mudou (eventos de combate marcam slots sujos; um flush por frame).
	- O cliente apenas apresenta: nenhum valor de combate é calculado aqui.
]]

local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local StageCatalog = require("@game/ReplicatedStorage/Shared/Constants/StageCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../ClientTypes")
local StateController = require("../Controllers/StateController")
local SpriteRenderer = require("../Controllers/SpriteRenderer")
local AudioController = require("../Controllers/AudioController")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local InputActions = require("./InputActions")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local Theme = require("./Theme")
local Viewport = require("./Viewport")
local Format = require("./Format")
local Lookup = require("./Lookup")
local Progress = require("./Progress")
local TeamMath = require("./TeamMath")

type BattleView = ClientTypes.BattleView
type MenuSpec = {
	Panel: ClientTypes.PanelId,
	Text: string,
	Icon: string,
	Action: InputActions.ActionName,
}

type UltSlot = {
	Slot: number,
	Button: TextButton,
	Frame: PixelComponents.FrameHandle,
	Name: TextLabel,
	SkillLabel: TextLabel,
	HpBar: PixelComponents.BarHandle,
	EnergyBar: PixelComponents.BarHandle,
	Portrait: Frame,
	PortraitBack: Frame,
	Sprite: ClientTypes.SpriteHandle?,
	Overlay: Frame,
	OverlayText: TextLabel,
	InterruptTag: Frame,
	Stroke: UIStroke,
	Pulse: Tween?,
	Mode: string,
	DefId: string,
}

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local MENU: { MenuSpec } = {
	{ Panel = "Team", Text = "Time", Icon = "Sword", Action = "OpenTeam" },
	{ Panel = "Summon", Text = "Invocar", Icon = "Summon", Action = "OpenSummon" },
	{ Panel = "Forge", Text = "Forja", Icon = "Forge", Action = "OpenForge" },
	{ Panel = "Modes", Text = "Modos", Icon = "Crown", Action = "OpenModes" },
	{ Panel = "QuestsLogin", Text = "Missões", Icon = "Gift", Action = "OpenQuests" },
	{ Panel = "BadgesIndex", Text = "Conquistas", Icon = "Trophy", Action = "OpenBadges" },
	{ Panel = "Shop", Text = "Loja", Icon = "Shop", Action = "OpenShop" },
}

local SMALL_MENU: { MenuSpec } = {
	{ Panel = "CodesOffline", Text = "Códigos e offline", Icon = "Book", Action = "OpenCodes" },
	{ Panel = "Settings", Text = "Configurações", Icon = "Settings", Action = "OpenSettings" },
	{ Panel = "PrivateServer", Text = "Servidor privado", Icon = "Crown", Action = "OpenPrivate" },
}

local ULT_WIDTH = 168
local ULT_HEIGHT = 136
local AUTO_CONTINUE_LABELS: { [string]: string } = { Off = "Parar", Repeat = "Repetir", Next = "Próximo" }
local AUTO_CONTINUE_ORDER: { Types.AutoContinueMode } = { "Off", "Repeat", "Next" }
local STATUS_BLOCKERS: { { Id: string, Text: string } } = {
	{ Id = "Stun", Text = "ATORDOADO" },
	{ Id = "Freeze", Text = "CONGELADO" },
	{ Id = "Silence", Text = "SILENCIADO" },
}

local trove = Trove.new()
local mounted = false
local lobby: Frame? = nil
local battleRoot: Frame? = nil

-- Lobby
local pills: { [string]: PixelComponents.CurrencyPillHandle } = {}
local shardPill: Frame? = nil
local levelLabel: TextLabel? = nil
local xpBar: PixelComponents.BarHandle? = nil
local friendLabel: TextLabel? = nil
local vipTag: Frame? = nil
local menuPills: { [string]: PixelComponents.PillHandle } = {}
local menuFirstButton: TextButton? = nil
local menuBarFrame: Frame? = nil
local menuButtons: { { Handle: PixelComponents.ButtonHandle, Icon: Frame } } = {}
local privateButton: PixelComponents.ButtonHandle? = nil
local playButton: PixelComponents.ButtonHandle? = nil
local playSub: TextLabel? = nil
local playPower: TextLabel? = nil

-- Batalha
local stageLabel: TextLabel? = nil
local waveLabel: TextLabel? = nil
local bossFrame: Frame? = nil
local bossName: TextLabel? = nil
local bossBar: PixelComponents.BarHandle? = nil
local ultSlots: { UltSlot } = {}
local autoButton: PixelComponents.ButtonHandle? = nil
local speedButtons: { PixelComponents.ButtonHandle } = {}
local continueButton: PixelComponents.ButtonHandle? = nil
local telegraphBanner: Frame? = nil
local telegraphSkill: TextLabel? = nil
local telegraphHint: TextLabel? = nil
local telegraphBar: PixelComponents.BarHandle? = nil
local telegraphScale: UIScale? = nil
local telegraphFrame: PixelComponents.FrameHandle? = nil
local telegraphIcon: Frame? = nil
local telegraphTitle: TextLabel? = nil
local topCenter: Frame? = nil
local speedLocks: { [number]: Frame? } = {}
local telegraphPulse: Tween? = nil
local telegraphConnection: RBXScriptConnection? = nil
local trainingTag: TextLabel? = nil

-- Resultado
local resultFrame: Frame? = nil
local resultTitle: TextLabel? = nil
local resultStars: { Frame } = {}
local resultStarHandles: { ClientTypes.SpriteHandle } = {}
local resultList: ScrollingFrame? = nil
local resultInfo: TextLabel? = nil
local resultNext: PixelComponents.ButtonHandle? = nil
local resultStop: PixelComponents.ButtonHandle? = nil
local resultCountdown: thread? = nil

local dirtySlots: { [number]: boolean } = {}
local dirtyBoss = false
local dirtyTelegraph = false
local dirtyTop = false
local flushQueued = false

local HUDController = {}

-- =====================================================================
-- Utilidades
-- =====================================================================

local function profile(): Types.ClientProfileView
	return StateController.GetProfile()
end

local function pixelBox(parent: Instance, name: string, size: UDim2, position: UDim2?): PixelComponents.FrameHandle
	return PixelComponents.PixelFrame(parent, {
		Style = "Card",
		Name = name,
		Size = size,
		Position = position,
		Fill = Color.Deep,
		Accent = Color.BrassDark,
	})
end

local function stageDisplayName(stageId: string): string
	local def = StageCatalog.ById[stageId]
	if def == nil then
		return stageId
	end
	if def.Chapter > 0 then
		return `{def.Chapter}-{def.Stage} {def.Name}`
	end
	return def.Name
end

-- =====================================================================
-- Lobby
-- =====================================================================

local function updatePending()
	local view = profile()
	local now = StateController.ServerNow()
	local questCount = Progress.ClaimableQuests(view)
	if Progress.LoginAvailable(view, now) then
		questCount += 1
	end
	local pending: { [string]: number } = {
		QuestsLogin = questCount,
		BadgesIndex = Progress.ClaimableMilestones(view),
		Shop = if Progress.VipDailyAvailable(view, now) then -1 else 0,
		CodesOffline = if StateController.GetOffline() ~= nil then -1 else 0,
	}
	for panel, pill in menuPills do
		pill:SetCount(pending[panel] or 0)
	end
end

local function updateCurrencies(animate: boolean)
	local currencies: { [string]: number } = profile().Currencies :: any
	for id, pill in pills do
		pill:SetValue(currencies[id] or 0, animate)
	end
	local shards = shardPill
	if shards ~= nil then
		shards.Visible = (currencies.MarketShards or 0) > 0
	end
end

local function updateAccount()
	local account = profile().Account
	local label = levelLabel
	local bar = xpBar
	if label ~= nil then
		label.Text = `NV {account.Level}`
	end
	if bar ~= nil then
		if account.Level >= GameConstants.Progression.MaxAccountLevel then
			bar:SetValue(1, true)
			bar:SetText("MÁX")
		else
			local needed = CombatMath.AccountXpToNext(account.Level)
			bar:SetValue(account.Xp / math.max(1, needed))
			bar:SetText(`{Format.Number(account.Xp)}/{Format.Number(needed)}`)
		end
	end
end

local function updateSession()
	local session = StateController.GetSession()
	local label = friendLabel
	if label ~= nil then
		if session.FriendBonusPercent > 0 then
			label.Text = `Amigos {session.FriendsInServer}: {Format.Bonus(session.FriendBonusPercent)}`
			label.TextColor3 = Color.TealHi
		else
			label.Text = "Amigos: +5% cada (máx. 20%)"
			label.TextColor3 = Color.Muted
		end
	end
	local vip = vipTag
	if vip ~= nil then
		vip.Visible = session.IsVip
	end
	local private = privateButton
	if private ~= nil then
		private.Button.Visible = session.PrivateServer.IsPrivateServer
	end
end

local function updatePlayButton()
	local view = profile()
	local index, isRepeat = Progress.NextStageIndex(view)
	local chapter, stage = CombatMath.StageFromIndex(index)
	local stageId = Progress.StageId(chapter, stage)
	local def = StageCatalog.ById[stageId]
	local sub = playSub
	if sub ~= nil then
		sub.Text = if isRepeat then `Repetir {chapter}-{stage}` else `Cap. {chapter} - Estágio {stage}`
	end
	local power = playPower
	if power ~= nil and def ~= nil then
		local summary = TeamMath.Summarize(view)
		power.Text = `Poder {Format.Number(summary.Power)} / rec. {Format.Number(def.RecommendedPower)}`
		power.TextColor3 = if summary.Power >= def.RecommendedPower then Color.Ink else Color.EmberDark
	end
end

local function startNextStage()
	local button = playButton
	local index = Progress.NextStageIndex(profile())
	local stageId = Progress.StageIdFromIndex(index)
	Requests.Run(button, function()
		return StateController.StartBattle(stageId)
	end, nil, nil)
end

local function makeMenuButton(parent: Instance, spec: MenuSpec, order: number): PixelComponents.ButtonHandle
	local handle = PixelComponents.PixelButton(parent, {
		Text = "",
		Variant = "Ghost",
		Name = "Menu_" .. spec.Panel,
		Size = UDim2.fromOffset(100, 92),
		MinHeight = 88,
		LayoutOrder = order,
		OnClick = function()
			PanelManager.Toggle(spec.Panel)
		end,
	})
	local iconHolder: Frame = New("Frame", {
		Name = "Icon",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 8),
		Size = UDim2.fromOffset(44, 44),
	}, handle.Face)
	SpriteRenderer.CreateIcon(iconHolder, spec.Icon)
	handle.Label.AnchorPoint = Vector2.new(0, 1)
	handle.Label.Position = UDim2.fromScale(0, 1)
	handle.Label.Size = UDim2.new(1, 0, 0, 28)
	handle.Label.Text = spec.Text
	handle.Label.TextSize = TextSize.Small
	table.insert(menuButtons, { Handle = handle, Icon = iconHolder })
	menuPills[spec.Panel] = PixelComponents.BadgePill(handle.Button)
	PixelComponents.KeyHint(handle.Button, spec.Action, {
		Position = UDim2.fromOffset(4, 4),
		Size = UDim2.fromOffset(28, 28),
	})
	return handle
end

local function buildLobby(root: Frame)
	local frame: Frame = New("Frame", {
		Name = "Lobby",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, root)
	lobby = frame

	-- Canto superior esquerdo: nível, XP e bônus de amigos.
	local account = pixelBox(frame, "Account", UDim2.fromOffset(320, 112), UDim2.fromOffset(12, 8))
	levelLabel = PixelComponents.Label(account.Content, "NV 1", "Number", {
		Position = UDim2.fromOffset(6, 2),
		Size = UDim2.fromOffset(150, 30),
		TextSize = TextSize.Body,
		Color = Color.BrassHi,
	})
	local vip: Frame = New("Frame", {
		Name = "Vip",
		BackgroundColor3 = Color.Brass,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -6, 0, 4),
		Size = UDim2.fromOffset(64, 26),
		Visible = false,
	}, account.Content)
	vipTag = vip
	PixelComponents.Label(vip, "VIP", "Ink", {
		Size = UDim2.fromScale(1, 1),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
	})
	xpBar = PixelComponents.AnimatedBar(account.Content, {
		Position = UDim2.fromOffset(6, 36),
		Size = UDim2.new(1, -12, 0, 26),
		Color = Color.Teal,
		ShowText = true,
		Name = "Xp",
	})
	friendLabel = PixelComponents.Label(account.Content, "", "Muted", {
		Position = UDim2.fromOffset(6, 68),
		Size = UDim2.new(1, -52, 0, 28),
		TextSize = TextSize.Small,
		Truncate = true,
	})
	PixelComponents.InfoButton(
		account.Content,
		"Bônus de amigos: +5% de recompensas por amigo presente no servidor, até +20%.",
		{ AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, 4, 1, 6) }
	)

	-- Canto superior direito: moedas e atalhos pequenos.
	local top: Frame = New("Frame", {
		Name = "TopRight",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 8),
		Size = UDim2.fromOffset(640, 56),
	}, frame)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, top)
	local order = 0
	for _, id in { "Gold", "BoundGems", "PremiumGems", "MarketShards" } do
		order += 1
		local pill = PixelComponents.CurrencyPill(top, id, { LayoutOrder = order, Size = UDim2.fromOffset(152, 48) })
		pills[id] = pill
		if id == "MarketShards" then
			shardPill = pill.Root
		end
	end

	local smallRow: Frame = New("Frame", {
		Name = "SmallMenu",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 64),
		Size = UDim2.fromOffset(240, 60),
	}, frame)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, smallRow)
	for index, spec in SMALL_MENU do
		local handle = PixelComponents.PixelButton(smallRow, {
			Text = "",
			IconKey = spec.Icon,
			Variant = "Ghost",
			Name = "Small_" .. spec.Panel,
			Size = UDim2.fromOffset(68, 56),
			LayoutOrder = index,
			OnClick = function()
				PanelManager.Toggle(spec.Panel)
			end,
		})
		PixelComponents.AttachTooltip(handle.Button, spec.Text, nil)
		menuPills[spec.Panel] = PixelComponents.BadgePill(handle.Button)
		if spec.Panel == "PrivateServer" then
			privateButton = handle
			handle.Button.Visible = false
		end
	end

	-- Barra de menu (embaixo à esquerda) e botão JOGAR (embaixo à direita).
	local bar: Frame = New("Frame", {
		Name = "MenuBar",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 12, 1, -12),
		Size = UDim2.fromOffset(#MENU * 108, 96),
	}, frame)
	menuBarFrame = bar
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
	}, bar)
	for index, spec in MENU do
		local handle = makeMenuButton(bar, spec, index)
		if index == 1 then
			menuFirstButton = handle.Button
		end
	end

	local play = PixelComponents.PixelButton(frame, {
		Text = "JOGAR",
		Variant = "Primary",
		Name = "Play",
		TextSize = TextSize.Heading,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -12, 1, -12),
		Size = UDim2.fromOffset(250, 116),
		MinHeight = 100,
		OnClick = startNextStage,
	})
	playButton = play
	play.Label.Size = UDim2.new(1, 0, 0, 48)
	play.Label.Position = UDim2.fromOffset(0, 6)
	playSub = PixelComponents.Label(play.Face, "", "Ink", {
		Position = UDim2.fromOffset(0, 52),
		Size = UDim2.new(1, 0, 0, 26),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
	})
	playPower = PixelComponents.Label(play.Face, "", "Ink", {
		Position = UDim2.fromOffset(0, 78),
		Size = UDim2.new(1, 0, 0, 26),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
	})
	PixelComponents.KeyHint(play.Button, "Play", { Position = UDim2.fromOffset(6, 6), Size = UDim2.fromOffset(28, 28) })
end

-- No toque o analógico virtual ocupa o terço inferior esquerdo e o pulo o inferior direito:
-- o menu vira uma fileira só de ícones sob o cartão de perfil e o JOGAR vai ao centro inferior.
local function layoutLobby()
	local bar = menuBarFrame
	local play = playButton
	if bar == nil or play == nil then
		return
	end
	local touch = Viewport.IsTouch()
	if touch then
		local side = math.max(64, Viewport.MinTouch() + 4)
		bar.AnchorPoint = Vector2.zero
		bar.Position = UDim2.fromOffset(12, 128)
		bar.Size = UDim2.fromOffset(#MENU * (side + 8), side)
		for _, entry in menuButtons do
			entry.Handle.Button.Size = UDim2.fromOffset(side, side)
			entry.Handle.Label.Visible = false
			entry.Icon.AnchorPoint = Vector2.new(0.5, 0.5)
			entry.Icon.Position = UDim2.fromScale(0.5, 0.5)
			entry.Icon.Size = UDim2.fromOffset(math.max(44, side - 20), math.max(44, side - 20))
		end
		play.Button.AnchorPoint = Vector2.new(0.5, 1)
		play.Button.Position = UDim2.new(0.5, 0, 1, -12)
	else
		bar.AnchorPoint = Vector2.new(0, 1)
		bar.Position = UDim2.new(0, 12, 1, -12)
		bar.Size = UDim2.fromOffset(#MENU * 108, 96)
		for _, entry in menuButtons do
			entry.Handle.Button.Size = UDim2.fromOffset(100, 92)
			entry.Handle.Label.Visible = true
			entry.Icon.AnchorPoint = Vector2.new(0.5, 0)
			entry.Icon.Position = UDim2.new(0.5, 0, 0, 8)
			entry.Icon.Size = UDim2.fromOffset(44, 44)
		end
		play.Button.AnchorPoint = Vector2.new(1, 1)
		play.Button.Position = UDim2.new(1, -12, 1, -12)
	end
end

-- =====================================================================
-- Batalha: Ultimates
-- =====================================================================

local function stopPulse(ult: UltSlot)
	local pulse = ult.Pulse
	if pulse ~= nil then
		pulse:Cancel()
		ult.Pulse = nil
	end
end

local function setUltMode(ult: UltSlot, mode: string, overlayText: string)
	if ult.Mode ~= mode then
		stopPulse(ult)
		ult.Mode = mode
		if mode == "Ready" or mode == "Interrupt" then
			ult.Stroke.Color = if mode == "Interrupt" then Color.TealHi else Color.BrassHi
			ult.Stroke.Transparency = 0
			ult.Stroke.Enabled = true
			local tween = TweenService:Create(
				ult.Stroke,
				TweenInfo.new(0.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
				{ Transparency = 0.8 }
			)
			tween:Play()
			ult.Pulse = tween
		else
			ult.Stroke.Enabled = false
		end
		local accent = Color.SurfaceHi
		if mode == "Interrupt" then
			accent = Color.Teal
		elseif mode == "Ready" then
			accent = Color.Brass
		end
		ult.Frame:SetAccent(accent)
	end
	local overlay = ult.Overlay
	if mode == "Dead" or mode == "Blocked" then
		overlay.Visible = true
		overlay.BackgroundTransparency = if mode == "Dead" then 0.25 else 0.45
		ult.OverlayText.Text = overlayText
	elseif mode == "Dim" then
		overlay.Visible = true
		overlay.BackgroundTransparency = 0.55
		ult.OverlayText.Text = ""
	else
		overlay.Visible = false
	end
	ult.InterruptTag.Visible = mode == "Interrupt"
end

local function updateUltimate(ult: UltSlot)
	local view = StateController.GetBattle()
	local combatant = if view ~= nil then view.Combatants[ult.Slot] else nil
	if view == nil or combatant == nil then
		ult.Button.Visible = false
		return
	end
	ult.Button.Visible = true
	local snapshot = combatant.Snapshot
	ult.HpBar:SetValue(combatant.Hp / math.max(1, snapshot.MaxHp))
	ult.EnergyBar:SetValue(combatant.Energy / math.max(1, snapshot.MaxEnergy))

	local skill = Lookup.UltimateSkill(snapshot)
	local ready = combatant.Alive and combatant.Energy >= snapshot.MaxEnergy and view.Phase == "Running"
	local canInterrupt = skill ~= nil and skill.CanInterrupt
	local telegraphActive = view.Telegraph ~= nil

	local blockedText = ""
	for _, blocker in STATUS_BLOCKERS do
		if combatant.Statuses[blocker.Id] == true then
			blockedText = blocker.Text
			break
		end
	end

	if not combatant.Alive then
		setUltMode(ult, "Dead", "CAÍDO")
	elseif blockedText ~= "" then
		setUltMode(ult, "Blocked", blockedText)
	elseif telegraphActive and ready and canInterrupt then
		setUltMode(ult, "Interrupt", "")
	elseif telegraphActive and not canInterrupt then
		setUltMode(ult, "Dim", "")
	elseif ready then
		setUltMode(ult, "Ready", "")
	else
		setUltMode(ult, "Idle", "")
	end
end

local function refreshUltAssets(ult: UltSlot, view: BattleView)
	local combatant = view.Combatants[ult.Slot]
	if combatant == nil then
		ult.Button.Visible = false
		return
	end
	local snapshot = combatant.Snapshot
	local old = ult.Sprite
	if old ~= nil then
		old:Destroy()
	end
	ult.Sprite = SpriteRenderer.CreatePortrait(ult.Portrait, snapshot.DefId, {
		Awakened = snapshot.IsAwakened,
		Shiny = snapshot.IsShiny,
	})
	ult.DefId = snapshot.DefId
	ult.PortraitBack.BackgroundColor3 = Lookup.RarityBackground(snapshot.Rarity)
	ult.Name.Text = Lookup.NameOf(snapshot.DefId)
	local skill = Lookup.UltimateSkill(snapshot)
	ult.SkillLabel.Text = if skill ~= nil then skill.Name else "Ultimate"
	ult.Mode = "?"
	updateUltimate(ult)
end

local function buildUltimate(parent: Frame, slot: number): UltSlot
	local button: TextButton = New("TextButton", {
		Name = "Ultimate" .. slot,
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromOffset(ULT_WIDTH, ULT_HEIGHT),
		LayoutOrder = slot,
		Visible = false,
		SelectionImageObject = Theme.SelectionImage(),
	}, parent)
	local constraint: UISizeConstraint = New("UISizeConstraint", {}, button)
	Viewport.TrackTouchHeight(constraint, ULT_HEIGHT)
	local frame = PixelComponents.PixelFrame(button, { Style = "Card", Fill = Color.Night, Accent = Color.SurfaceHi })
	local content = frame.Content
	local name = PixelComponents.Label(content, "", "Body", {
		Size = UDim2.new(1, -34, 0, 24),
		TextSize = TextSize.Small,
		Truncate = true,
	})
	local portrait: Frame = New("Frame", {
		Name = "Portrait",
		BackgroundColor3 = Color.Surface,
		Position = UDim2.fromOffset(0, 26),
		Size = UDim2.fromOffset(62, 62),
		ClipsDescendants = true,
	}, content)
	local portraitInner: Frame = New("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(1, -4, 1, -4),
	}, portrait)
	local skillLabel = PixelComponents.Label(content, "", "Muted", {
		Position = UDim2.fromOffset(68, 26),
		Size = UDim2.new(1, -68, 0, 62),
		TextSize = TextSize.Small,
		Wrap = true,
		Truncate = true,
		AlignY = Enum.TextYAlignment.Top,
	})
	skillLabel.AutomaticSize = Enum.AutomaticSize.None
	skillLabel.Size = UDim2.new(1, -68, 0, 62)
	local tag: Frame = New("Frame", {
		Name = "InterruptTag",
		BackgroundColor3 = Color.Teal,
		Position = UDim2.fromOffset(30, 60),
		Size = UDim2.fromOffset(40, 28),
		Visible = false,
		ZIndex = 4,
	}, content)
	local tagIcon: Frame = New("Frame", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(24, 24),
		ZIndex = 5,
	}, tag)
	SpriteRenderer.CreateIcon(tagIcon, "Interrupt")
	local hp = PixelComponents.AnimatedBar(content, {
		Position = UDim2.fromOffset(0, 92),
		Size = UDim2.new(1, 0, 0, 12),
		Color = Color.Teal,
		Name = "Hp",
	})
	local energy = PixelComponents.AnimatedBar(content, {
		Position = UDim2.fromOffset(0, 108),
		Size = UDim2.new(1, 0, 0, 16),
		Color = Color.BrassHi,
		Name = "Energy",
	})
	local overlay: Frame = New("Frame", {
		Name = "Overlay",
		BackgroundColor3 = Color.Ink,
		BackgroundTransparency = 0.4,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 8,
	}, content)
	local overlayText = PixelComponents.Label(overlay, "", "Title", {
		Size = UDim2.fromScale(1, 1),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.EmberHi,
	})
	overlayText.ZIndex = 9
	local stroke: UIStroke = New("UIStroke", {
		Color = Color.BrassHi,
		Thickness = 4,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Enabled = false,
	}, frame.Root)
	PixelComponents.KeyHint(frame.Content, ("Ultimate" .. slot) :: any, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, -2),
		Size = UDim2.fromOffset(28, 28),
	})

	return {
		Slot = slot,
		Button = button,
		Frame = frame,
		Name = name,
		SkillLabel = skillLabel,
		HpBar = hp,
		EnergyBar = energy,
		Portrait = portraitInner,
		PortraitBack = portrait,
		Sprite = nil,
		Overlay = overlay,
		OverlayText = overlayText,
		InterruptTag = tag,
		Stroke = stroke,
		Pulse = nil,
		Mode = "",
		DefId = "",
	}
end

-- =====================================================================
-- Batalha: topo, chefe, telegraph
-- =====================================================================

local function updateTop()
	local view = StateController.GetBattle()
	if view == nil then
		return
	end
	local stage = stageLabel
	local wave = waveLabel
	if stage ~= nil then
		stage.Text = if view.IsTraining then "Boneco de Treino" else stageDisplayName(view.StageId)
	end
	if wave ~= nil then
		wave.Text = if view.IsTraining then "Sem limite de tempo" else `Onda {view.Wave}/{view.TotalWaves}`
	end
	local settings = profile().Settings
	local auto = autoButton
	if auto ~= nil then
		auto:SetText(if settings.AutoBattle then "AUTO: SIM" else "AUTO: NÃO")
		auto:SetVariant(if settings.AutoBattle then "Secondary" else "Ghost")
	end
	local maxSpeed = StateController.MaxBattleSpeed()
	for index, handle in speedButtons do
		local locked = index > maxSpeed
		handle:SetText(`{index}x`)
		local lock = speedLocks[index]
		if lock ~= nil then
			lock.Visible = locked
		end
		handle:SetVariant(if index == settings.BattleSpeed then "Primary" else "Ghost")
	end
	local continue = continueButton
	if continue ~= nil then
		continue:SetText(`Ao vencer:\n{AUTO_CONTINUE_LABELS[settings.AutoContinue] or "Repetir"}`)
		continue.Button.Visible = not view.IsTraining
	end
	local tag = trainingTag
	if tag ~= nil then
		tag.Visible = view.IsTraining
	end
end

local function updateBoss()
	local view = StateController.GetBattle()
	local frame = bossFrame
	if frame == nil then
		return
	end
	local boss: ClientTypes.CombatantState? = nil
	if view ~= nil then
		local first = GameConstants.Team.FirstEnemySlot
		for slot = first, first + GameConstants.Combat.MaxEnemiesPerWave do
			local candidate = view.Combatants[slot]
			if candidate ~= nil and candidate.Snapshot.IsBoss and candidate.Alive then
				boss = candidate
				break
			end
		end
	end
	if boss == nil then
		frame.Visible = false
		return
	end
	frame.Visible = true
	local name = bossName
	local bar = bossBar
	if name ~= nil then
		name.Text = Lookup.NameOf(boss.Snapshot.DefId)
	end
	if bar ~= nil then
		bar:SetValue(boss.Hp / math.max(1, boss.Snapshot.MaxHp))
		bar:SetText(`{Format.Number(boss.Hp)}/{Format.Number(boss.Snapshot.MaxHp)}`)
	end
end

local function stopTelegraphLoop()
	local connection = telegraphConnection
	if connection ~= nil then
		connection:Disconnect()
		telegraphConnection = nil
	end
	local pulse = telegraphPulse
	if pulse ~= nil then
		pulse:Cancel()
		telegraphPulse = nil
	end
end

-- Nomes dos heróis com Ultimate que interrompe e pronta agora.
local function interruptCandidates(view: BattleView): { string }
	local ready: { string } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		local combatant = view.Combatants[slot]
		if combatant ~= nil and combatant.Alive then
			local skill = Lookup.UltimateSkill(combatant.Snapshot)
			if skill ~= nil and skill.CanInterrupt and combatant.Energy >= combatant.Snapshot.MaxEnergy then
				table.insert(ready, Lookup.NameOf(combatant.Snapshot.DefId))
			end
		end
	end
	return ready
end

-- Compacto (celular): título da fase em outra linha, abaixo de AUTO/1x/2x; o aviso de interrupção
-- vira uma faixa baixa logo abaixo da barra do chefe, sem cobrir os heróis.
local function layoutBattleCompact()
	local compact = Viewport.IsCompact()
	local center = topCenter
	if center ~= nil then
		center.AnchorPoint = Vector2.new(0.5, 0)
		center.Position = if compact then UDim2.new(0.5, 0, 0, 62) else UDim2.fromScale(0.5, 0)
	end
	local boss = bossFrame
	if boss ~= nil then
		boss.Position = UDim2.new(0.5, 0, 0, if compact then 124 else 76)
	end
	local banner = telegraphBanner
	local handle = telegraphFrame
	if banner ~= nil and handle ~= nil then
		banner.AnchorPoint = Vector2.new(0.5, 0)
		if compact then
			banner.Position = UDim2.new(0.5, 0, 0, 184)
			banner.Size = UDim2.fromOffset(520, 92)
		else
			banner.AnchorPoint = Vector2.new(0.5, 0.5)
			banner.Position = UDim2.fromScale(0.5, 0.3)
			banner.Size = UDim2.fromOffset(540, 176)
		end
		local icon = telegraphIcon
		if icon ~= nil then
			icon.Size = if compact then UDim2.fromOffset(36, 36) else UDim2.fromOffset(56, 56)
		end
		local title = telegraphTitle
		if title ~= nil then
			title.Position = UDim2.fromOffset(if compact then 52 else 76, if compact then 2 else 6)
			title.Size = UDim2.new(1, if compact then -60 else -84, 0, if compact then 30 else 36)
		end
		local skill = telegraphSkill
		if skill ~= nil then
			skill.Position = UDim2.fromOffset(if compact then 52 else 76, if compact then 30 else 42)
			skill.Size = UDim2.new(1, if compact then -60 else -84, 0, 24)
		end
		local bar = telegraphBar
		if bar ~= nil then
			bar.Root.Position = if compact then UDim2.fromOffset(8, 54) else UDim2.fromOffset(8, 76)
			bar.Root.Size = UDim2.new(1, -16, 0, if compact then 24 else 32)
		end
		local hint = telegraphHint
		if hint ~= nil then
			hint.Visible = not compact
		end
	end
end

local function updateTelegraph()
	local banner = telegraphBanner
	if banner == nil then
		return
	end
	local view = StateController.GetBattle()
	local telegraph = if view ~= nil then view.Telegraph else nil
	if view == nil or telegraph == nil or view.Phase ~= "Running" then
		banner.Visible = false
		stopTelegraphLoop()
		return
	end
	local wasVisible = banner.Visible
	banner.Visible = true
	local skill = telegraphSkill
	if skill ~= nil then
		skill.Text = `Golpe: {Lookup.EnemySkillName(telegraph.SkillId)}`
	end
	local hint = telegraphHint
	if hint ~= nil then
		local ready = interruptCandidates(view)
		local text: string
		if #ready > 0 then
			text = `Toque na Ultimate de {table.concat(ready, " ou ")}!`
		else
			text = "Nenhuma Ultimate que interrompe está pronta."
		end
		if profile().Settings.AutoBattle then
			text ..= " O Auto não interrompe: faça manualmente."
		end
		hint.Text = text
		hint.TextColor3 = if #ready > 0 then Color.TealHi else Color.EmberHi
	end
	if not wasVisible then
		AudioController.PlaySfx("Telegraph")
	end
	if telegraphConnection == nil then
		telegraphConnection = RunService.Heartbeat:Connect(function()
			local current = StateController.GetBattle()
			local active = if current ~= nil then current.Telegraph else nil
			local bar = telegraphBar
			if active == nil or bar == nil then
				return
			end
			local remaining = math.max(0, active.DurationSeconds - (os.clock() - active.StartedAt))
			bar:SetValue(remaining / math.max(0.01, active.DurationSeconds), true)
			bar:SetText(string.format("%.1f s", remaining))
		end)
		local scale = telegraphScale
		if scale ~= nil then
			scale.Scale = 1
			local tween = TweenService:Create(
				scale,
				TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
				{ Scale = 1.05 }
			)
			tween:Play()
			telegraphPulse = tween
		end
	end
end

local function buildTop(root: Frame)
	local top: Frame = New("Frame", {
		Name = "Top",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(12, 8),
		Size = UDim2.new(1, -24, 0, 60),
	}, root)
	local leave = PixelComponents.PixelButton(top, {
		Text = "Sair",
		Variant = "Danger",
		Name = "Leave",
		Size = UDim2.fromOffset(110, 56),
		Silent = true,
	})
	InputActions.BindButton("LeaveBattle", leave.Button)
	PixelComponents.KeyHint(
		leave.Button,
		"LeaveBattle",
		{ Position = UDim2.fromOffset(2, 2), Size = UDim2.fromOffset(26, 26) }
	)

	local center: Frame = New("Frame", {
		Name = "Center",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.fromOffset(340, 60),
	}, top)
	topCenter = center
	stageLabel = PixelComponents.Label(center, "", "Title", {
		Size = UDim2.new(1, 0, 0, 30),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
	})
	waveLabel = PixelComponents.Label(center, "", "Number", {
		Position = UDim2.fromOffset(0, 30),
		Size = UDim2.new(1, 0, 0, 28),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.BrassHi,
	})
	trainingTag = PixelComponents.Label(top, "MODO TREINO", "Title", {
		Position = UDim2.fromOffset(0, 62),
		Size = UDim2.fromOffset(200, 24),
		TextSize = TextSize.Small,
		Color = Color.TealHi,
	})

	local controls: Frame = New("Frame", {
		Name = "Controls",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(500, 56),
	}, top)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, controls)
	local auto = PixelComponents.PixelButton(controls, {
		Text = "AUTO",
		Variant = "Secondary",
		Name = "Auto",
		Size = UDim2.fromOffset(120, 56),
		LayoutOrder = 1,
		Silent = true,
	})
	autoButton = auto
	InputActions.BindButton("ToggleAuto", auto.Button)
	for speed = 1, GameConstants.Speed.GamepassMaxSpeed do
		local handle = PixelComponents.PixelButton(controls, {
			Text = `{speed}x`,
			Variant = "Ghost",
			Name = "Speed" .. speed,
			Size = UDim2.fromOffset(62, 56),
			LayoutOrder = 1 + speed,
			OnClick = function()
				HUDController.SetSpeed(speed)
			end,
		})
		table.insert(speedButtons, handle)
		local lock: Frame = New("Frame", {
			Name = "Lock",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -2, 0, 2),
			Size = UDim2.fromOffset(22, 22),
			Visible = false,
			ZIndex = 6,
		}, handle.Button)
		SpriteRenderer.CreateIcon(lock, "Lock")
		table.insert(speedLocks, lock)
	end
	continueButton = PixelComponents.PixelButton(controls, {
		Text = "Ao vencer:\nRepetir",
		Variant = "Ghost",
		Name = "AutoContinue",
		Size = UDim2.fromOffset(150, 56),
		LayoutOrder = 10,
		OnClick = function()
			HUDController.CycleAutoContinue()
		end,
	})
end

local function buildBoss(root: Frame)
	local frame: Frame = New("Frame", {
		Name = "Boss",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 76),
		Size = UDim2.fromOffset(560, 56),
		Visible = false,
	}, root)
	bossFrame = frame
	bossName = PixelComponents.Label(frame, "", "Title", {
		Size = UDim2.new(1, 0, 0, 26),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.EmberHi,
		Truncate = true,
	})
	bossBar = PixelComponents.AnimatedBar(frame, {
		Position = UDim2.fromOffset(0, 28),
		Size = UDim2.new(1, 0, 0, 28),
		Color = Color.Ember,
		ShowText = true,
		Name = "BossHp",
	})
end

local function buildTelegraph(root: Frame)
	local frame = PixelComponents.PixelFrame(root, {
		Style = "Card",
		Name = "Interrupt",
		Accent = Color.Ember,
		Fill = Color.Deep,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.3),
		Size = UDim2.fromOffset(540, 176),
	})
	frame.Root.Visible = false
	frame.Root.ZIndex = 20
	telegraphBanner = frame.Root
	telegraphFrame = frame
	telegraphScale = New("UIScale", { Scale = 1 }, frame.Root)
	local icon: Frame = New("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(8, 8),
		Size = UDim2.fromOffset(56, 56),
	}, frame.Content)
	telegraphIcon = icon
	SpriteRenderer.CreateIcon(icon, "Interrupt")
	telegraphTitle = PixelComponents.Label(frame.Content, "INTERROMPA!", "Title", {
		Position = UDim2.fromOffset(76, 6),
		Size = UDim2.new(1, -84, 0, 36),
		TextSize = TextSize.Heading,
		Color = Color.EmberHi,
	})
	telegraphSkill = PixelComponents.Label(frame.Content, "", "Body", {
		Position = UDim2.fromOffset(76, 42),
		Size = UDim2.new(1, -84, 0, 28),
		TextSize = TextSize.Body,
		Truncate = true,
	})
	telegraphBar = PixelComponents.AnimatedBar(frame.Content, {
		Position = UDim2.fromOffset(8, 76),
		Size = UDim2.new(1, -16, 0, 32),
		Color = Color.Ember,
		ShowText = true,
		Name = "Window",
	})
	local hint = PixelComponents.Label(frame.Content, "", "Body", {
		Position = UDim2.fromOffset(8, 112),
		Size = UDim2.new(1, -16, 0, 50),
		TextSize = TextSize.Small,
		Wrap = true,
		AlignY = Enum.TextYAlignment.Top,
	})
	hint.AutomaticSize = Enum.AutomaticSize.None
	hint.Size = UDim2.new(1, -16, 0, 50)
	telegraphHint = hint
end

-- =====================================================================
-- Resultado
-- =====================================================================

local function cancelCountdown()
	local thread = resultCountdown
	if thread ~= nil then
		task.cancel(thread)
		resultCountdown = nil
	end
end

local function hideResult()
	cancelCountdown()
	local frame = resultFrame
	if frame ~= nil then
		frame.Visible = false
	end
end

local function defeatTips(view: BattleView): string
	local stage = StageCatalog.ById[view.StageId]
	local summary = TeamMath.Summarize(profile())
	local tips: { string } = {}
	if stage ~= nil and summary.Power < stage.RecommendedPower then
		table.insert(
			tips,
			`Seu poder ({Format.Number(summary.Power)}) está abaixo do recomendado ({Format.Number(
				stage.RecommendedPower
			)}). Suba o nível dos heróis na Forja.`
		)
	end
	if summary.HeroCount < GameConstants.Team.HeroSlots then
		table.insert(tips, "Seu time não está completo: monte 4 heróis e um pet no painel Time.")
	end
	if #summary.TeamUps == 0 then
		table.insert(tips, "Nenhum Team-Up ativo. Combine heróis do mesmo elemento ou duplas especiais.")
	end
	table.insert(tips, "Contra chefes, use a Ultimate no aviso INTERROMPA! para quebrar o golpe.")
	table.insert(tips, "Faça Summons para conseguir heróis mais fortes.")
	local picked: { string } = {}
	for index = 1, math.min(3, #tips) do
		table.insert(picked, "- " .. tips[index])
	end
	return table.concat(picked, "\n")
end

local function showResult(view: BattleView, result: ClientTypes.BattleResultView)
	local frame = resultFrame
	local title = resultTitle
	local list = resultList
	local info = resultInfo
	if frame == nil or title == nil or list == nil or info == nil then
		return
	end
	cancelCountdown()
	frame.Visible = true
	title.Text = if result.Victory then "VITÓRIA!" else "DERROTA"
	title.TextColor3 = if result.Victory then Color.BrassHi else Color.EmberHi
	AudioController.PlaySfx(if result.Victory then "Victory" else "Defeat")

	for index, star in resultStars do
		star.Visible = result.Victory
		local handle = resultStarHandles[index]
		if handle ~= nil then
			handle:SetTransparency(if index <= result.Stars then 0 else 0.75)
		end
	end

	for _, child in list:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	if result.Victory then
		local lines = Lookup.RewardLines(result.Reward, nil, Format.Number)
		for index, line in lines do
			local row: Frame = New("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 34),
				LayoutOrder = index,
			}, list)
			local holder: Frame = New("Frame", {
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.new(0, 4, 0.5, 0),
				Size = UDim2.fromOffset(28, 28),
			}, row)
			SpriteRenderer.CreateIcon(holder, line.Icon or "Gift")
			PixelComponents.Label(row, line.Text, "Body", {
				Position = UDim2.fromOffset(40, 0),
				Size = UDim2.new(1, -44, 1, 0),
				TextSize = TextSize.Small,
				Color = line.Color,
				Truncate = true,
			})
		end
		if #lines == 0 then
			PixelComponents.Label(list, "Sem recompensas desta vez (retorno reduzido ao repetir).", "Muted", {
				Wrap = true,
				TextSize = TextSize.Small,
			})
		end
	else
		PixelComponents.Label(list, defeatTips(view), "Body", { Wrap = true, TextSize = TextSize.Small })
	end

	local nextStage = Progress.FollowingStageId(view.StageId)
	local nextHandle = resultNext
	if nextHandle ~= nil then
		nextHandle.Button.Visible = result.Victory and not view.IsTraining
		nextHandle:SetEnabled(result.Victory and nextStage ~= nil)
	end

	local settings = profile().Settings
	local auto = result.Victory and settings.AutoContinue ~= "Off" and not view.IsTraining
	local stop = resultStop
	if stop ~= nil then
		stop.Button.Visible = auto
	end
	info.Visible = auto
	if auto then
		local startedAt = os.clock()
		local seconds = GameConstants.Combat.ResultScreenSeconds
		resultCountdown = task.spawn(function()
			while true do
				local remaining = seconds - (os.clock() - startedAt)
				if remaining <= 0 then
					info.Text = "Iniciando a próxima batalha..."
					return
				end
				info.Text = string.format("Próxima batalha em %d s", math.ceil(remaining))
				task.wait(0.2)
			end
		end)
	end
end

local function buildResult(root: Frame)
	local holder: Frame = New("Frame", {
		Name = "Result",
		BackgroundColor3 = Color.Scrim,
		BackgroundTransparency = 0.5,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 30,
	}, root)
	resultFrame = holder
	local frame = PixelComponents.PixelFrame(holder, {
		Style = "Panel",
		Name = "Window",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(600, 430),
	})
	frame.Root.ZIndex = 31
	New("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 12) }, frame.Content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, frame.Content)
	resultTitle = PixelComponents.Label(frame.Content, "", "Title", {
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 44),
		TextSize = TextSize.Display,
		AlignX = Enum.TextXAlignment.Center,
	})
	local starRow: Frame = New("Frame", {
		Name = "Stars",
		BackgroundTransparency = 1,
		LayoutOrder = 2,
		Size = UDim2.new(1, 0, 0, 52),
	}, frame.Content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		Padding = UDim.new(0, 8),
	}, starRow)
	for index = 1, 3 do
		local star: Frame = New("Frame", {
			Name = "Star" .. index,
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(52, 52),
			LayoutOrder = index,
		}, starRow)
		table.insert(resultStars, star)
		table.insert(resultStarHandles, SpriteRenderer.CreateIcon(star, "Star"))
	end
	local scroll = PixelComponents.ScrollArea(frame.Content, {
		Name = "Rewards",
		LayoutOrder = 3,
		Size = UDim2.fromScale(1, 0),
		Gap = 2,
	})
	New("UIFlexItem", { FlexMode = Enum.UIFlexMode.Fill }, scroll.Scroll)
	resultList = scroll.Scroll
	resultInfo = PixelComponents.Label(frame.Content, "", "Number", {
		LayoutOrder = 4,
		Size = UDim2.new(1, 0, 0, 28),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.TealHi,
	})
	local buttons: Frame = New("Frame", {
		Name = "Buttons",
		BackgroundTransparency = 1,
		LayoutOrder = 5,
		Size = UDim2.new(1, 0, 0, 64),
	}, frame.Content)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, buttons)
	local function restartStage(stageId: string?, handle: PixelComponents.ButtonHandle?)
		if stageId == nil then
			return
		end
		Requests.Run(handle, function()
			return StateController.StartBattle(stageId)
		end, nil, nil)
	end
	local repeatButton: PixelComponents.ButtonHandle? = nil
	repeatButton = PixelComponents.PixelButton(buttons, {
		Text = "Repetir",
		Variant = "Primary",
		Size = UDim2.fromOffset(136, 52),
		LayoutOrder = 1,
		OnClick = function()
			local view = StateController.GetBattle()
			if view ~= nil then
				restartStage(view.StageId, repeatButton)
			end
		end,
	})
	resultNext = PixelComponents.PixelButton(buttons, {
		Text = "Próximo",
		Variant = "Secondary",
		Size = UDim2.fromOffset(136, 52),
		LayoutOrder = 2,
		OnClick = function()
			local view = StateController.GetBattle()
			if view ~= nil then
				restartStage(Progress.FollowingStageId(view.StageId), resultNext)
			end
		end,
	})
	resultStop = PixelComponents.PixelButton(buttons, {
		Text = "Parar",
		Variant = "Danger",
		Size = UDim2.fromOffset(120, 52),
		LayoutOrder = 3,
		OnClick = function()
			StateController.LeaveBattle()
		end,
	})
	PixelComponents.PixelButton(buttons, {
		Text = "Lobby",
		Variant = "Ghost",
		Size = UDim2.fromOffset(120, 52),
		LayoutOrder = 4,
		OnClick = function()
			StateController.LeaveBattle()
		end,
	})
end

-- =====================================================================
-- Montagem
-- =====================================================================

function HUDController.Mount(root: Frame)
	if mounted then
		return
	end
	mounted = true
	buildLobby(root)
	layoutLobby()
	trove:Add(Viewport.InputChanged:Connect(layoutLobby))
	local battle: Frame = New("Frame", {
		Name = "Battle",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, root)
	battleRoot = battle
	buildTop(battle)
	buildBoss(battle)
	local ultBar: Frame = New("Frame", {
		Name = "Ultimates",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -10),
		Size = UDim2.fromOffset(ULT_WIDTH * 4 + 36, ULT_HEIGHT),
	}, battle)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
		Padding = UDim.new(0, 12),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, ultBar)
	for slot = 1, GameConstants.Team.HeroSlots do
		local ult = buildUltimate(ultBar, slot)
		table.insert(ultSlots, ult)
		InputActions.BindButton(("Ultimate" .. slot) :: any, ult.Button)
	end
	buildTelegraph(battle)
	layoutBattleCompact()
	trove:Add(Viewport.Changed:Connect(layoutBattleCompact))
	buildResult(battle)
end

local function flush()
	flushQueued = false
	if StateController.GetBattle() == nil then
		return
	end
	for slot in dirtySlots do
		local ult = ultSlots[slot]
		if ult ~= nil then
			updateUltimate(ult)
		end
	end
	table.clear(dirtySlots)
	if dirtyBoss then
		dirtyBoss = false
		updateBoss()
	end
	if dirtyTelegraph then
		dirtyTelegraph = false
		updateTelegraph()
	end
	if dirtyTop then
		dirtyTop = false
		updateTop()
	end
end

local function scheduleFlush()
	if not flushQueued then
		flushQueued = true
		task.defer(flush)
	end
end

local function markSlot(slot: number)
	if slot >= 1 and slot <= GameConstants.Team.HeroSlots then
		dirtySlots[slot] = true
		-- Energia/vida de um herói muda quais Ultimates interrompem: reavalia o aviso.
		dirtyTelegraph = true
	elseif slot >= GameConstants.Team.FirstEnemySlot then
		dirtyBoss = true
	end
	scheduleFlush()
end

local function markAllHeroes()
	for slot = 1, GameConstants.Team.HeroSlots do
		dirtySlots[slot] = true
	end
	dirtyTelegraph = true
	scheduleFlush()
end

local function onCombatEvent(_view: BattleView, event: Types.CombatEvent)
	if
		event.Kind == "Attack"
		or event.Kind == "Heal"
		or event.Kind == "StatusTick"
		or event.Kind == "StatusApplied"
		or event.Kind == "StatusExpired"
	then
		markSlot(event.Target)
	elseif event.Kind == "Energy" or event.Kind == "Death" then
		markSlot(event.Slot)
	elseif event.Kind == "WaveStart" then
		dirtyTop = true
		dirtyBoss = true
		scheduleFlush()
	elseif event.Kind == "Telegraph" or event.Kind == "Ultimate" then
		markAllHeroes()
	elseif event.Kind == "Interrupted" then
		if event.By >= 1 and event.By <= GameConstants.Team.HeroSlots then
			AudioController.PlaySfx("Interrupt")
		end
		markAllHeroes()
	end
end

local function showBattle(view: BattleView)
	local lobbyFrame = lobby
	local battle = battleRoot
	if lobbyFrame == nil or battle == nil then
		return
	end
	PanelManager.CloseAll()
	PixelComponents.CloseAllModals()
	PixelComponents.HideTooltip()
	lobbyFrame.Visible = false
	battle.Visible = true
	hideResult()
	InputActions.SetBattleActive(true)
	for _, ult in ultSlots do
		refreshUltAssets(ult, view)
	end
	updateTop()
	updateBoss()
	updateTelegraph()
end

local function showLobby()
	local lobbyFrame = lobby
	local battle = battleRoot
	if lobbyFrame == nil or battle == nil then
		return
	end
	battle.Visible = false
	lobbyFrame.Visible = true
	hideResult()
	stopTelegraphLoop()
	for _, ult in ultSlots do
		stopPulse(ult)
		ult.Mode = ""
	end
	InputActions.SetBattleActive(false)
	updateCurrencies(false)
	updateAccount()
	updatePlayButton()
	updatePending()
end

-- =====================================================================
-- Ações públicas e ciclo de vida
-- =====================================================================

function HUDController.SetSpeed(speed: number)
	if speed > StateController.MaxBattleSpeed() then
		Toasts.Show("Warning", "A velocidade 3x é um gamepass. Veja a Loja.")
		PanelManager.Open("Shop")
		return
	end
	Requests.Run(nil, function()
		return StateController.UpdateSettings({ BattleSpeed = speed })
	end, nil, nil)
end

function HUDController.CycleSpeed()
	local current = profile().Settings.BattleSpeed
	local maxSpeed = StateController.MaxBattleSpeed()
	HUDController.SetSpeed(current % maxSpeed + 1)
end

function HUDController.CycleAutoContinue()
	local current = profile().Settings.AutoContinue
	local index = table.find(AUTO_CONTINUE_ORDER, current) or 1
	local nextMode: Types.AutoContinueMode = AUTO_CONTINUE_ORDER[index % #AUTO_CONTINUE_ORDER + 1]
	Requests.Run(nil, function()
		return StateController.UpdateSettings({ AutoContinue = nextMode })
	end, nil, nil)
end

function HUDController.FocusMenu()
	local first = menuFirstButton
	if first ~= nil and Viewport.IsGamepad() then
		GuiService.SelectedObject = first
	end
end

local function confirmLeave()
	local view = StateController.GetBattle()
	if view == nil then
		return
	end
	if view.Phase == "Result" then
		StateController.LeaveBattle()
		return
	end
	PixelComponents.Confirm({
		Title = "Sair da batalha?",
		Body = "Você volta ao lobby e a batalha em andamento é abandonada.",
		ConfirmText = "Sair",
		CancelText = "Continuar",
		Danger = true,
		OnConfirm = function()
			StateController.LeaveBattle()
		end,
	})
end

-- Conecta tudo depois do InitialState (perfil disponível).
function HUDController.Start()
	assert(mounted, "HUDController.Mount não foi chamado")
	for _, spec in MENU do
		trove:Add(InputActions.Connect(spec.Action, function()
			PanelManager.Toggle(spec.Panel)
		end))
	end
	for _, spec in SMALL_MENU do
		trove:Add(InputActions.Connect(spec.Action, function()
			if spec.Panel == "PrivateServer" and not StateController.GetSession().PrivateServer.IsPrivateServer then
				return
			end
			PanelManager.Toggle(spec.Panel)
		end))
	end
	trove:Add(InputActions.Connect("Play", function()
		if StateController.GetBattle() == nil then
			startNextStage()
		end
	end))
	trove:Add(InputActions.Connect("ToggleMenu", function()
		if PanelManager.AnyOpen() then
			PanelManager.CloseAll()
		else
			HUDController.FocusMenu()
		end
	end))
	for slot = 1, GameConstants.Team.HeroSlots do
		trove:Add(InputActions.Connect(("Ultimate" .. slot) :: any, function()
			StateController.UseUltimate(slot)
		end))
	end
	trove:Add(InputActions.Connect("ToggleAuto", function()
		local current = profile().Settings.AutoBattle
		Requests.Run(nil, function()
			return StateController.UpdateSettings({ AutoBattle = not current })
		end, nil, nil)
	end))
	trove:Add(InputActions.Connect("CycleSpeed", HUDController.CycleSpeed))
	trove:Add(InputActions.Connect("LeaveBattle", confirmLeave))

	trove:Add(StateController.SectionChanged:Connect(function(section: Types.ProfileSection)
		if section == "Currencies" then
			updateCurrencies(true)
		elseif section == "Account" then
			updateAccount()
			updatePlayButton()
			updatePending()
		elseif section == "Inventory" or section == "Team" or section == "Index" then
			updatePlayButton()
			updatePending()
		elseif section == "Quests" or section == "Monetization" then
			updatePending()
		elseif section == "Settings" then
			dirtyTop = true
			scheduleFlush()
		end
	end))
	trove:Add(StateController.SessionChanged:Connect(updateSession))
	trove:Add(StateController.OfflineChanged:Connect(updatePending))
	trove:Add(StateController.BattleStarted:Connect(showBattle))
	trove:Add(StateController.BattleClosed:Connect(showLobby))
	trove:Add(StateController.CombatEvent:Connect(onCombatEvent))
	trove:Add(StateController.BattleEnded:Connect(function(view: BattleView, result: ClientTypes.BattleResultView)
		showResult(view, result)
		for _, ult in ultSlots do
			updateUltimate(ult)
		end
		updateTelegraph()
	end))

	updateCurrencies(false)
	updateAccount()
	updateSession()
	updatePlayButton()
	updatePending()

	-- Dia virando com o jogo aberto: reavalia pendências (login diário, VIP) uma vez por minuto no lobby.
	trove:Add(task.spawn(function()
		while true do
			task.wait(60)
			if StateController.GetBattle() == nil then
				updatePending()
			end
		end
	end))

	local active = StateController.GetBattle()
	if active ~= nil then
		showBattle(active)
		local result = active.Result
		if active.Phase == "Result" and result ~= nil then
			showResult(active, result)
		end
	end
end

return HUDController
