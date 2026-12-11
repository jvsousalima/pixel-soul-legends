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

local Players = game:GetService("Players")
local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local CombatMath = require("@game/ReplicatedStorage/Shared/Modules/CombatMath")
local StageCatalog = require("@game/ReplicatedStorage/Shared/Constants/StageCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local DuoCatalog = require("@game/ReplicatedStorage/Shared/Constants/DuoCatalog")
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
local InputGate = require("./InputGate")
local PanelHints = require("./PanelHints")
local LayoutMath = require("./LayoutMath")
local TeamMath = require("./TeamMath")
local ComboIndicatorLogic = require("./ComboIndicatorLogic")
local RaidHud = require("./RaidHud")
local ModesModals = require("./ModesModals")
local AuctionLogic = require("./AuctionLogic")
local TradeData = require("./TradeData")
local TradeLogic = require("./TradeLogic")

type BattleView = ClientTypes.BattleView
type MenuSpec = {
	Panel: ClientTypes.PanelId,
	Text: string,
	Icon: string,
	Action: InputActions.ActionName,
}

type BarSpec = {
	Id: string,
	Text: string,
	Icon: string,
	Action: InputActions.ActionName?,
	CompactHidden: boolean?,
	CompactText: string?,
	OnClick: () -> (),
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
	RarityStroke: UIStroke,
	ElementHolder: Frame,
	Stars: { Frame },
	ElementIcon: ClientTypes.SpriteHandle?,
	Sprite: ClientTypes.SpriteHandle?,
	Overlay: Frame,
	OverlayText: TextLabel,
	InterruptTag: Frame,
	Stroke: UIStroke,
	Pulse: Tween?,
	Mode: string,
	DefId: string,
	-- COMBO! (Ultimate Combinada): só indica; o servidor solta a combinada.
	StarRow: Frame,
	ComboRing: Frame,
	ComboStroke: UIStroke,
	ComboSeal: PixelComponents.FrameHandle,
	ComboName: TextLabel,
	ComboFlash: Frame,
	Combo: ComboIndicatorLogic.Highlight?,
	ComboPulse: Tween?,
	ComboBounce: Tween?,
	ComboFlashTween: Tween?,
}

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

-- Atalhos de teclado dos painéis (a barra visual vive em barSpecs).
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

local TOP_CENTER_W = 520
local closedForRoom = ""
local SIDE_GAP = 6
local SUMMON_W = 230
local ULT_WIDTH = 150
local ULT_HEIGHT = 150
-- DuoCatalog cumpre a API de ComboIndicatorLogic.Catalog; o cast evita a invariância de tipos entre DuoUltimateDef e DuoInfo.
local comboCatalog: ComboIndicatorLogic.Catalog = DuoCatalog :: any
local COMBO_SEAL_POSITION = UDim2.fromOffset(4, 5)
local COMBO_SEAL_BOUNCE = UDim2.fromOffset(4, 2)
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
local accountBox: PixelComponents.FrameHandle? = nil
local battleRoot: Frame? = nil

-- Lobby
local pills: { [string]: PixelComponents.CurrencyPillHandle } = {}
local levelLabel: TextLabel? = nil
local xpBar: PixelComponents.BarHandle? = nil
local friendLabel: TextLabel? = nil
local vipTag: Frame? = nil
local menuFirstButton: TextButton? = nil
local sideBar: Frame? = nil
local barButtons: { { Spec: BarSpec, Handle: PixelComponents.ButtonHandle, Icon: Frame } } = {}
local barPills: { [string]: PixelComponents.PillHandle } = {}
local pendingCounts: { [string]: number } = {}
local playersLabel: TextLabel? = nil
local friendsPill: Frame? = nil
local ultBarFrame: Frame? = nil

-- Batalha
local stageLabel: TextLabel? = nil
local waveLabel: TextLabel? = nil
local bossFrame: Frame? = nil
local bossName: TextLabel? = nil
local bossBar: PixelComponents.BarHandle? = nil
local ultSlots: { UltSlot } = {}
local comboState: { [number]: ComboIndicatorLogic.Highlight } = {}
local autoButton: PixelComponents.ButtonHandle? = nil
local speedButtons: { PixelComponents.ButtonHandle } = {}
local telegraphBanner: Frame? = nil
local telegraphSkill: TextLabel? = nil
local telegraphHint: TextLabel? = nil
local telegraphBar: PixelComponents.BarHandle? = nil
local telegraphScale: UIScale? = nil
local telegraphFrame: PixelComponents.FrameHandle? = nil
local telegraphIcon: Frame? = nil
local telegraphTitle: TextLabel? = nil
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
local dirtyCombo = false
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

local function pendingTotalMore(): number
	return (pendingCounts.QuestsLogin or 0)
		+ (pendingCounts.BadgesIndex or 0)
		+ math.max(0, pendingCounts.CodesOffline or 0)
		+ (pendingCounts.Guild or 0)
		+ (pendingCounts.Trade or 0)
		+ (pendingCounts.Mail or 0)
end

local function updatePending()
	local view = profile()
	local now = StateController.ServerNow()
	local questCount = Progress.ClaimableQuests(view)
	if Progress.LoginAvailable(view, now) then
		questCount += 1
	end
	pendingCounts = {
		QuestsLogin = questCount,
		BadgesIndex = Progress.ClaimableMilestones(view),
		Shop = if Progress.VipDailyAvailable(view, now) then -1 else 0,
		CodesOffline = if StateController.GetOffline() ~= nil then -1 else 0,
		Guild = #StateController.GetGuildInvites(),
		Trade = if StateController.GetTradeRequest() ~= nil then 1 else 0,
		Mail = AuctionLogic.UnclaimedCount(TradeData.MailInputs(view.Mailbox), now),
	}
	local guildPill = barPills.GUILD
	if guildPill ~= nil then
		guildPill:SetCount(pendingCounts.Guild or 0)
	end
	local shopPill = barPills.SHOP
	if shopPill ~= nil then
		shopPill:SetCount(pendingCounts.Shop or 0)
	end
	local morePill = barPills.MORE
	if morePill ~= nil then
		local total = pendingTotalMore()
		morePill:SetCount(if (pendingCounts.CodesOffline or 0) < 0 and total == 0 then -1 else total)
	end
end

local function updateCurrencies(animate: boolean)
	local currencies: { [string]: number } = profile().Currencies :: any
	for id, pill in pills do
		pill:SetValue(currencies[id] or 0, animate)
	end
end

local function updateAccount()
	local account = profile().Account
	local label = levelLabel
	local bar = xpBar
	if label ~= nil then
		label.Text = `LV {account.Level}`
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
			label.Text = `FRIENDS {Format.Bonus(session.FriendBonusPercent)}`
			label.TextColor3 = Color.TealHi
		else
			label.Text = "FRIENDS +0%"
			label.TextColor3 = Color.Muted
		end
	end
	local vip = vipTag
	if vip ~= nil then
		vip.Visible = session.IsVip
	end
end

local function startNextStage()
	local index = Progress.NextStageIndex(profile())
	local stageId = Progress.StageIdFromIndex(index)
	Requests.Run(nil, function()
		return StateController.StartBattle(stageId)
	end, nil, nil)
end

local function openMoreMenu()
	local handle = PixelComponents.Modal({ Title = "Mais opções", Width = 640 })
	if handle == nil then
		return
	end
	local grid: Frame = New("Frame", {
		Name = "MoreGrid",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, handle.Body)
	New("UIGridLayout", {
		CellSize = UDim2.new(0.5, -6, 0, math.max(64, Viewport.MinTouch())),
		CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)
	local order = 0
	local function add(text: string, icon: string, count: number, onClick: () -> ())
		order += 1
		local label = if count > 0 then `{text} ({count})` else text
		PixelComponents.PixelButton(grid, {
			Text = label,
			IconKey = icon,
			Variant = "Secondary",
			LayoutOrder = order,
			OnClick = function()
				handle:Close()
				onClick()
			end,
		})
	end
	if Viewport.IsCompact() then
		add("Pets", "Summon", 0, function()
			PanelHints.RequestTeamKind("Pet")
			PanelManager.Open("Team", { Replace = true })
		end)
		add("Guild", "Crown", pendingCounts.Guild or 0, function()
			PanelManager.Open("Guild", { Replace = true })
		end)
	end
	add("Trade", "Gift", pendingCounts.Trade or 0, function()
		PanelManager.Open("Trade", { Replace = true })
	end)
	add("Mercado e correio", "Shop", pendingCounts.Mail or 0, function()
		PanelManager.Open("Auction", { Replace = true })
	end)
	add("Conquistas e Index", "Trophy", pendingCounts.BadgesIndex or 0, function()
		PanelManager.Open("BadgesIndex", { Replace = true })
	end)
	add("Missões e login", "Gift", pendingCounts.QuestsLogin or 0, function()
		PanelManager.Open("QuestsLogin", { Replace = true })
	end)
	add("Códigos e offline", "Book", math.max(0, pendingCounts.CodesOffline or 0), function()
		PanelManager.Open("CodesOffline", { Replace = true })
	end)
	add("Configurações", "Settings", 0, function()
		PanelManager.Open("Settings", { Replace = true })
	end)
	if StateController.GetSession().PrivateServer.IsPrivateServer then
		add("Servidor privado", "Crown", 0, function()
			PanelManager.Open("PrivateServer", { Replace = true })
		end)
	end
	handle:AddButton("Fechar", "Ghost", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

local function makeBarButton(parent: Instance, spec: BarSpec, order: number)
	local handle = PixelComponents.PixelButton(parent, {
		Text = "",
		Variant = "Secondary",
		Name = "Bar_" .. spec.Id,
		Size = UDim2.fromOffset(96, 96),
		MinHeight = 44,
		LayoutOrder = order,
		OnClick = spec.OnClick,
	})
	local iconHolder: Frame = New("Frame", {
		Name = "Icon",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 6),
		Size = UDim2.fromOffset(40, 40),
	}, handle.Face)
	SpriteRenderer.CreateIcon(iconHolder, spec.Icon)
	handle.Label.AnchorPoint = Vector2.new(0, 1)
	handle.Label.Position = UDim2.fromScale(0, 1)
	handle.Label.Size = UDim2.new(1, -8, 0, 26)
	handle.Label.Position = UDim2.new(0, 4, 1, 0)
	handle.Label.Text = spec.Text
	handle.Label.TextSize = TextSize.Small
	PixelComponents.FitText(handle.Label, 16, 10)
	barPills[spec.Id] = PixelComponents.BadgePill(handle.Button)
	if spec.Action ~= nil then
		PixelComponents.KeyHint(handle.Button, spec.Action, {
			Position = UDim2.fromOffset(2, 2),
			Size = UDim2.fromOffset(26, 26),
		})
	end
	table.insert(barButtons, { Spec = spec, Handle = handle, Icon = iconHolder })
	return handle
end

local function barSpecs(): { BarSpec }
	return {
		{
			Id = "PLAY",
			Text = "PLAY",
			Icon = "Crown",
			Action = "OpenModes",
			OnClick = function()
				PanelManager.Toggle("Modes")
			end,
		},
		{
			Id = "HEROES",
			Text = "HEROES",
			CompactText = "HERO",
			Icon = "Sword",
			Action = "OpenTeam",
			OnClick = function()
				PanelManager.Toggle("Team")
			end,
		},
		{
			Id = "BAG",
			Text = "BAG",
			Icon = "Forge",
			Action = "OpenForge",
			OnClick = function()
				PanelManager.Toggle("Forge")
			end,
		},
		{
			Id = "PETS",
			Text = "PETS",
			Icon = "Summon",
			CompactHidden = true,
			OnClick = function()
				PanelHints.RequestTeamKind("Pet")
				PanelManager.Open("Team", { Replace = true })
			end,
		},
		{
			Id = "GUILD",
			Text = "GUILD",
			Icon = "Crown",
			CompactHidden = true,
			OnClick = function()
				PanelManager.Toggle("Guild")
			end,
		},
		{ Id = "MORE", Text = "MORE", Icon = "Book", OnClick = openMoreMenu },
		{
			Id = "SHOP",
			Text = "SHOP",
			Icon = "Shop",
			Action = "OpenShop",
			OnClick = function()
				PanelManager.Toggle("Shop")
			end,
		},
	}
end

-- A HUD ocupa também a faixa da topbar da Roblox; o que fica à esquerda desce essa altura (em unidades de design).
local function coreTopInset(): number
	return math.ceil(GuiService:GetGuiInset().Y / math.max(0.1, Viewport.Scale()))
end

local function buildLobby(root: Frame)
	local frame: Frame = New("Frame", {
		Name = "Lobby",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, root)
	lobby = frame

	-- Canto superior esquerdo: LV e barra de XP.
	-- A HUD sobe até a borda superior: o canto esquerdo desce a altura da topbar da Roblox (botões do menu).
	local coreTop = coreTopInset()
	local account = pixelBox(frame, "Account", UDim2.fromOffset(250, 76), UDim2.fromOffset(12, 8 + coreTop))
	accountBox = account
	levelLabel = PixelComponents.Label(account.Content, "LV 1", "Number", {
		Position = UDim2.fromOffset(4, 0),
		Size = UDim2.new(1, -70, 0, 30),
		TextSize = TextSize.Body,
		Color = Color.BrassHi,
	})
	local vip: Frame = New("Frame", {
		Name = "Vip",
		BackgroundColor3 = Color.Brass,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -4, 0, 2),
		Size = UDim2.fromOffset(56, 26),
		Visible = false,
	}, account.Content)
	vipTag = vip
	PixelComponents.Label(vip, "VIP", "Ink", {
		Size = UDim2.fromScale(1, 1),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
	})
	xpBar = PixelComponents.AnimatedBar(account.Content, {
		Position = UDim2.fromOffset(4, 32),
		Size = UDim2.new(1, -8, 0, 28),
		Color = Color.Teal,
		ShowText = true,
		Name = "Xp",
	})

	-- Canto superior direito: moedas e jogadores (grade 2x2, cabe no celular).
	local top: Frame = New("Frame", {
		Name = "TopRight",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 8),
		Size = UDim2.fromOffset(296, 92),
	}, frame)
	New("UIGridLayout", {
		CellSize = UDim2.fromOffset(144, 42),
		CellPadding = UDim2.fromOffset(8, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
	}, top)
	local order = 0
	for _, id in { "PremiumGems", "BoundGems", "Gold" } do
		order += 1
		local pill = PixelComponents.CurrencyPill(top, id, { LayoutOrder = order, Size = UDim2.fromOffset(144, 42) })
		pills[id] = pill
	end
	order += 1
	local playersBox = pixelBox(top, "Players", UDim2.fromOffset(144, 42), nil)
	playersBox.Root.LayoutOrder = order
	local caption = PixelComponents.Label(playersBox.Content, "PLAYERS", "Muted", {
		Size = UDim2.new(1, 0, 0, 16),
		TextSize = 16,
		AlignX = Enum.TextXAlignment.Center,
	})
	PixelComponents.FitText(caption, 16, 12)
	playersLabel = PixelComponents.Label(playersBox.Content, "1/24", "Number", {
		Position = UDim2.fromOffset(0, 16),
		Size = UDim2.new(1, 0, 1, -16),
		TextSize = 22,
		AlignX = Enum.TextXAlignment.Center,
	})
	PixelComponents.FitText(playersLabel :: TextLabel, 22, 14)

	-- Barra vertical esquerda.
	local bar: Frame = New("Frame", {
		Name = "SideBar",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(12, 120),
		Size = UDim2.fromOffset(100, 500),
	}, frame)
	sideBar = bar
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, SIDE_GAP),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, bar)
	for index, spec in barSpecs() do
		local handle = makeBarButton(bar, spec, index)
		if index == 1 then
			menuFirstButton = handle.Button
		end
	end

	-- Rodapé: pílula FRIENDS e SUMMON gigante.
	local friends = pixelBox(frame, "Friends", UDim2.fromOffset(280, 36), nil)
	friends.Root.AnchorPoint = Vector2.new(0.5, 1)
	friendsPill = friends.Root
	friendLabel = PixelComponents.Label(friends.Content, "", "Muted", {
		Size = UDim2.new(1, -30, 1, 0),
		Position = UDim2.fromOffset(6, 0),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
	})
	PixelComponents.InfoButton(
		friends.Content,
		"Bônus de amigos: +5% de recompensas por amigo presente no servidor, até +20%.",
		{ AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 6, 0.5, 0) }
	)
	local summon = PixelComponents.PixelButton(frame, {
		Text = "SUMMON",
		IconKey = "Summon",
		Variant = "Primary",
		Name = "Summon",
		TextSize = TextSize.Heading,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -12, 1, -12),
		Size = UDim2.fromOffset(SUMMON_W, 100),
		MinHeight = 80,
		OnClick = function()
			PanelManager.Toggle("Summon")
		end,
	})
	PixelComponents.KeyHint(
		summon.Button,
		"OpenSummon",
		{ Position = UDim2.fromOffset(4, 4), Size = UDim2.fromOffset(26, 26) }
	)
end

-- Selo COMBO! e linha do nome da técnica conforme a largura do card (cards estreitos mostram só o selo).
local function applyComboLayout(ult: UltSlot)
	local layout = ComboIndicatorLogic.Layout(ult.Button.Size.X.Offset)
	ult.ComboSeal.Root.Size = UDim2.fromOffset(layout.SealWidth, layout.SealHeight)
	local showName = ult.Combo ~= nil and layout.ShowName
	ult.ComboName.Size = UDim2.new(1, 0, 0, layout.NameHeight)
	ult.ComboName.Visible = showName
	ult.SkillLabel.Visible = not showName
end

-- Compacto: barra com 5 botões (PETS e GUILD vão para MORE). Alturas vêm de LayoutMath.
local function layoutLobby()
	-- O card LV acompanha o inset da topbar da Roblox (muda com rotação e com a barra).
	local account = accountBox
	if account ~= nil then
		account.Root.Position = UDim2.fromOffset(12, 8 + coreTopInset())
	end
	local bar = sideBar
	if bar == nil then
		return
	end
	local compact = Viewport.IsCompact()
	local design = Viewport.DesignSize()
	local visibleCount = 0
	for _, entry in barButtons do
		local show = not (compact and entry.Spec.CompactHidden)
		entry.Handle.Button.Visible = show
		if show then
			visibleCount += 1
		end
	end
	local side = LayoutMath.SideButtonSize(design.Y, visibleCount, SIDE_GAP, 96)
	side = math.max(side, Viewport.MinTouch())
	local width = math.max(side, 84)
	bar.Position = UDim2.fromOffset(12, math.floor(design.Y * LayoutMath.TopZone) + 8 + coreTopInset())
	bar.Size = UDim2.fromOffset(width, visibleCount * (side + SIDE_GAP))
	for _, entry in barButtons do
		entry.Handle.Button.Size = UDim2.fromOffset(width, side)
		local iconSize = math.max(28, math.min(40, side - 34))
		entry.Icon.Size = UDim2.fromOffset(iconSize, iconSize)
		entry.Handle.Label.Visible = side >= 58
		entry.Handle.Label.Text = if compact and entry.Spec.CompactText ~= nil
			then entry.Spec.CompactText
			else entry.Spec.Text
	end
	-- Rodapé: SUMMON no canto, FRIENDS acima da fileira de cards (centro entre barra e SUMMON).
	local friends = friendsPill
	if friends ~= nil then
		local centerX = (width + 24 + design.X - SUMMON_W - 24) / 2
		friends.Position = UDim2.new(0, centerX, 1, -(ULT_HEIGHT + 16))
	end
	local ultBar = ultBarFrame
	if ultBar ~= nil then
		local available = design.X - width - SUMMON_W - 64
		local cardWidth = math.clamp(math.floor((available - 36) / 4), 96, ULT_WIDTH)
		ultBar.AnchorPoint = Vector2.new(0.5, 1)
		ultBar.Size = UDim2.fromOffset(cardWidth * 4 + 36, ULT_HEIGHT)
		ultBar.Position = UDim2.new(0, (width + 24 + design.X - SUMMON_W - 24) / 2, 1, -10)
		for _, ult in ultSlots do
			ult.Button.Size = UDim2.fromOffset(cardWidth, ULT_HEIGHT)
			applyComboLayout(ult)
		end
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

-- ---------------------------------------------------------------------
-- COMBO! (Ultimate Combinada): destaque nos dois cards da dupla pronta
-- ---------------------------------------------------------------------

local function stopComboTweens(ult: UltSlot)
	local pulse = ult.ComboPulse
	if pulse ~= nil then
		pulse:Cancel()
		ult.ComboPulse = nil
	end
	local bounce = ult.ComboBounce
	if bounce ~= nil then
		bounce:Cancel()
		ult.ComboBounce = nil
	end
end

local function stopComboFlash(ult: UltSlot)
	local flash = ult.ComboFlashTween
	if flash ~= nil then
		flash:Cancel()
		ult.ComboFlashTween = nil
	end
	ult.ComboFlash.Visible = false
end

local function isBlocked(combatant: ClientTypes.CombatantState): boolean
	for _, blocker in STATUS_BLOCKERS do
		if combatant.Statuses[blocker.Id] == true then
			return true
		end
	end
	return false
end

local function comboCards(view: BattleView): { ComboIndicatorLogic.CardInput }
	local cards: { ComboIndicatorLogic.CardInput } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		local combatant = view.Combatants[slot]
		if combatant ~= nil then
			table.insert(cards, {
				Slot = slot,
				HeroId = combatant.Snapshot.DefId,
				Alive = combatant.Alive,
				Energy = combatant.Energy,
				MaxEnergy = combatant.Snapshot.MaxEnergy,
				Blocked = isBlocked(combatant),
			})
		end
	end
	return cards
end

-- Cor do elemento levemente clareada para não sumir no fundo índigo (Trevas).
local function comboColor(combatant: ClientTypes.CombatantState?): Color3
	if combatant == nil then
		return Color.BrassHi
	end
	return Lookup.ElementColor(combatant.Snapshot.Element):Lerp(Color.Ivory, 0.25)
end

local function setCombo(ult: UltSlot, highlight: ComboIndicatorLogic.Highlight?, view: BattleView)
	stopComboTweens(ult)
	ult.Combo = highlight
	if highlight == nil then
		ult.ComboRing.Visible = false
		ult.ComboSeal.Root.Visible = false
		ult.StarRow.Visible = true
		applyComboLayout(ult)
		return
	end
	local own = comboColor(view.Combatants[ult.Slot])
	local partner = comboColor(view.Combatants[highlight.PartnerSlot])
	ult.ComboName.Text = highlight.DuoName
	ult.ComboStroke.Color = own
	ult.ComboStroke.Transparency = 0
	ult.ComboRing.Visible = true
	-- O selo ocupa o lugar das estrelas enquanto o COMBO! está ativo.
	ult.StarRow.Visible = false
	ult.ComboSeal.Root.Position = COMBO_SEAL_POSITION
	ult.ComboSeal.Root.Visible = true
	applyComboLayout(ult)
	-- Cada card pulsa da própria cor para a do parceiro: os dois se alternam em sincronia.
	local pulse = TweenService:Create(
		ult.ComboStroke,
		TweenInfo.new(0.45, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Color = partner, Transparency = 0.4 }
	)
	pulse:Play()
	ult.ComboPulse = pulse
	local bounce = TweenService:Create(
		ult.ComboSeal.Root,
		TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Position = COMBO_SEAL_BOUNCE }
	)
	bounce:Play()
	ult.ComboBounce = bounce
end

-- Contexto do clique manual: chefe carregando e quais Ultimates solo interrompem (alvo: todos os inimigos).
local function comboContext(view: BattleView): ComboIndicatorLogic.PreviewContext
	local interrupts: { [number]: boolean } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		local combatant = view.Combatants[slot]
		if combatant ~= nil then
			local skill = Lookup.UltimateSkill(combatant.Snapshot)
			interrupts[slot] = skill ~= nil and skill.CanInterrupt and skill.Target == "AllEnemies"
		end
	end
	return { BossCharging = view.Telegraph ~= nil, SoloInterrupts = interrupts }
end

-- Recalcula a dupla pronta e só mexe nos cards cujo destaque mudou.
local function refreshCombo(view: BattleView)
	local nextState: { [number]: ComboIndicatorLogic.Highlight } = {}
	if view.Phase == "Running" then
		nextState = ComboIndicatorLogic.Compute(comboCards(view), comboCatalog, comboContext(view))
	end
	local changed = ComboIndicatorLogic.ChangedSlots(comboState, nextState)
	comboState = nextState
	for _, slot in changed do
		local ult = ultSlots[slot]
		if ult ~= nil then
			setCombo(ult, nextState[slot], view)
		end
	end
end

local function clearCombo()
	comboState = {}
	for _, ult in ultSlots do
		stopComboTweens(ult)
		stopComboFlash(ult)
		ult.Combo = nil
		ult.ComboRing.Visible = false
		ult.ComboSeal.Root.Visible = false
		ult.StarRow.Visible = true
		applyComboLayout(ult)
	end
	dirtyCombo = false
end

-- Flash curto e combinado nos dois cards que soltaram a dupla.
local function flashCombo(slot: number)
	local ult = ultSlots[slot]
	if ult == nil or not ult.Button.Visible then
		return
	end
	stopComboFlash(ult)
	local flash = ult.ComboFlash
	flash.BackgroundTransparency = 0.2
	flash.Visible = true
	local tween = TweenService:Create(
		flash,
		TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ BackgroundTransparency = 1 }
	)
	tween.Completed:Once(function()
		-- Um flash cancelado por outro mais novo não pode esconder o novo.
		if ult.ComboFlashTween == tween then
			ult.ComboFlashTween = nil
			flash.Visible = false
		end
	end)
	ult.ComboFlashTween = tween
	tween:Play()
end

local function comboHint(slot: number): string
	local view = StateController.GetBattle()
	if view == nil then
		return ""
	end
	return ComboIndicatorLogic.HintFor(slot, comboCards(view), comboCatalog, comboState, Lookup.NameOf)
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
	ult.Sprite = SpriteRenderer.CreateSprite(ult.Portrait, snapshot.DefId, {
		Awakened = snapshot.IsAwakened,
		Shiny = snapshot.IsShiny,
	})
	local oldElement = ult.ElementIcon
	if oldElement ~= nil then
		oldElement:Destroy()
	end
	ult.ElementIcon = SpriteRenderer.CreateIcon(ult.ElementHolder, snapshot.Element)
	local rank = math.clamp(Lookup.RarityRank(snapshot.Rarity), 1, 5)
	for index, star in ult.Stars do
		star.Visible = index <= rank
	end
	ult.RarityStroke.Color = Lookup.RarityColor(snapshot.Rarity)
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
	local elementHolder: Frame = New("Frame", {
		Name = "Element",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(24, 24),
	}, content)
	local name = PixelComponents.Label(content, "", "Body", {
		Position = UDim2.fromOffset(28, 0),
		Size = UDim2.new(1, -28, 0, 32),
		TextSize = TextSize.Small,
	})
	PixelComponents.FitText(name, TextSize.Small, 12)
	local portrait: Frame = New("Frame", {
		Name = "Portrait",
		BackgroundColor3 = Color.Surface,
		Position = UDim2.fromOffset(0, 34),
		Size = UDim2.new(1, 0, 1, -74),
		ClipsDescendants = true,
	}, content)
	local rarityStroke: UIStroke = New("UIStroke", {
		Color = Color.SurfaceHi,
		Thickness = 3,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, portrait)
	-- Busto: o sprite de corpo inteiro é desenhado grande e ancorado no topo; o corte mostra cabeça e ombros.
	local portraitInner: Frame = New("Frame", {
		BackgroundTransparency = 1,
		-- AnchorPoint.Y > 0 sobe o sprite proporcionalmente ao próprio tamanho: o corte começa abaixo do topo da arte
		-- (que é só cabelo) e mostra o rosto, em qualquer tamanho de card.
		AnchorPoint = Vector2.new(0.5, 0.12),
		Position = UDim2.fromScale(0.5, 0),
		-- Altura em escala grande: o UIAspectRatioConstraint (FitWithinMaxSize) limita pela largura (1.7x) e dá um
		-- quadrado; com altura 0 o quadrado colapsava para 0x0 e o retrato sumia.
		Size = UDim2.fromScale(1.7, 50),
	}, portrait)
	New("UIAspectRatioConstraint", { AspectRatio = 1, DominantAxis = Enum.DominantAxis.Width }, portraitInner)
	local starRow: Frame = New("Frame", {
		Name = "Stars",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(4, 4),
		Size = UDim2.fromOffset(90, 16),
		ZIndex = 3,
	}, portrait)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 1),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, starRow)
	local starFrames: { Frame } = {}
	for index = 1, 5 do
		local star: Frame = New("Frame", {
			Name = "Star" .. index,
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(16, 16),
			LayoutOrder = index,
			ZIndex = 3,
		}, starRow)
		SpriteRenderer.CreateIcon(star, "Star")
		table.insert(starFrames, star)
	end
	local skillLabel = PixelComponents.Label(portrait, "", "Muted", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 20),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Truncate = true,
	})
	skillLabel.ZIndex = 3
	local tag: Frame = New("Frame", {
		Name = "InterruptTag",
		BackgroundColor3 = Color.Teal,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -2, 0, 2),
		Size = UDim2.fromOffset(40, 28),
		Visible = false,
		ZIndex = 4,
	}, portrait)
	local tagIcon: Frame = New("Frame", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(24, 24),
		ZIndex = 5,
	}, tag)
	SpriteRenderer.CreateIcon(tagIcon, "Interrupt")
	-- COMBO!: selo no lugar das estrelas e linha do nome da técnica sobre o nome da Ultimate.
	local seal = PixelComponents.PixelFrame(portrait, {
		Style = "Card",
		Fill = Color.BrassHi,
		Accent = Color.BrassDark,
		Name = "ComboSeal",
		Position = COMBO_SEAL_POSITION,
		Size = UDim2.fromOffset(68, 24),
		PadX = 2,
	})
	seal.Root.Visible = false
	seal.Root.ZIndex = 6
	local sealText = PixelComponents.Label(seal.Content, "COMBO!", "Ink", {
		Size = UDim2.fromScale(1, 1),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
	})
	sealText.ZIndex = 7
	PixelComponents.FitText(sealText, TextSize.Small, 12)
	local comboName = PixelComponents.Label(portrait, "", "Body", {
		Name = "ComboName",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 24),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.BrassHi,
	})
	comboName.BackgroundColor3 = Color.Ink
	comboName.BackgroundTransparency = 0.15
	comboName.ZIndex = 5
	comboName.Visible = false
	PixelComponents.FitText(comboName, TextSize.Small, 12)
	local hp = PixelComponents.AnimatedBar(content, {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, -20),
		Size = UDim2.new(1, 0, 0, 14),
		Color = Color3.fromHex("#4CD964"),
		Name = "Hp",
	})
	local energy = PixelComponents.AnimatedBar(content, {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 16),
		Color = Color3.fromHex("#3FA7FF"),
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
	-- Anel pulsante nas cores dos dois elementos (UIStroke próprio: não briga com o pulso Pronta/Interromper).
	local comboRing: Frame = New("Frame", {
		Name = "ComboRing",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Active = false,
		ZIndex = 9,
	}, frame.Root)
	local comboStroke: UIStroke = New("UIStroke", {
		Color = Color.BrassHi,
		Thickness = 4,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, comboRing)
	local comboFlash: Frame = New("Frame", {
		Name = "ComboFlash",
		BackgroundColor3 = Color.Ivory,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Active = false,
		ZIndex = 10,
	}, content)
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
		RarityStroke = rarityStroke,
		ElementHolder = elementHolder,
		Stars = starFrames,
		Sprite = nil,
		ElementIcon = nil,
		Overlay = overlay,
		OverlayText = overlayText,
		InterruptTag = tag,
		Stroke = stroke,
		Pulse = nil,
		Mode = "",
		DefId = "",
		StarRow = starRow,
		ComboRing = comboRing,
		ComboStroke = comboStroke,
		ComboSeal = seal,
		ComboName = comboName,
		ComboFlash = comboFlash,
		Combo = nil,
		ComboPulse = nil,
		ComboBounce = nil,
		ComboFlashTween = nil,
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
		stage.Text = if view.IsTraining
			then "Treino"
			else (string.match(stageDisplayName(view.StageId), "^(.-) %- ") or stageDisplayName(view.StageId))
	end
	if wave ~= nil then
		wave.Text = if view.IsTraining then "TRAINING" else `WAVE {view.Wave}/{view.TotalWaves}`
	end
	local settings = profile().Settings
	local auto = autoButton
	if auto ~= nil then
		auto:SetText(if settings.AutoBattle then "AUTO ON" else "AUTO")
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
	-- Em Raid, a barra de HP da Raid (RaidHud) ocupa o lugar da barra do chefe.
	if boss == nil or RaidHud.IsActive() then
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
	-- Abaixo da pilha do topo (faixa WAVE + controles; no toque os botões crescem até 44 px).
	local boss = bossFrame
	if boss ~= nil then
		boss.Position = UDim2.new(0.5, 0, 0, if compact then 130 else 104)
	end
	local banner = telegraphBanner
	local handle = telegraphFrame
	if banner ~= nil and handle ~= nil then
		banner.AnchorPoint = Vector2.new(0.5, 0)
		if compact then
			banner.Position = UDim2.new(0.5, 0, 0, 190)
			banner.Size = UDim2.fromOffset(520, 92)
		else
			banner.AnchorPoint = Vector2.new(0.5, 0.5)
			banner.Position = UDim2.fromScale(0.5, 0.4)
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
		local lastTenths = -1
		telegraphConnection = RunService.Heartbeat:Connect(function()
			local current = StateController.GetBattle()
			local active = if current ~= nil then current.Telegraph else nil
			local bar = telegraphBar
			if active == nil or bar == nil then
				return
			end
			local remaining = math.max(0, active.DurationSeconds - (os.clock() - active.StartedAt))
			-- Só atualiza quando o décimo de segundo muda (evita string.format e SetValue a cada frame).
			local tenths = math.floor(remaining * 10)
			if tenths ~= lastTenths then
				lastTenths = tenths
				bar:SetValue(remaining / math.max(0.01, active.DurationSeconds), true)
				bar:SetText(string.format("%.1f s", remaining))
			end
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

local function openBattleMenu()
	local handle = PixelComponents.Modal({ Title = "Menu", Width = 560 })
	if handle == nil then
		return
	end
	PixelComponents.Label(
		handle.Body,
		"A batalha roda no servidor e não pode ser pausada.",
		"Muted",
		{ TextSize = TextSize.Small, Wrap = true }
	)
	local settings = profile().Settings
	local continueHandle: PixelComponents.ButtonHandle? = nil
	local pending: Types.AutoContinueMode = settings.AutoContinue
	continueHandle = handle:AddButton(`Ao vencer: {AUTO_CONTINUE_LABELS[pending] or "Repetir"}`, "Secondary", function()
		local index = table.find(AUTO_CONTINUE_ORDER, pending) or 1
		pending = AUTO_CONTINUE_ORDER[index % #AUTO_CONTINUE_ORDER + 1]
		local shown: Types.AutoContinueMode = pending
		Requests.Run(nil, function()
			return StateController.UpdateSettings({ AutoContinue = shown })
		end, nil, nil)
		local button = continueHandle
		if button ~= nil then
			button:SetText(`Ao vencer: {AUTO_CONTINUE_LABELS[pending] or "Repetir"}`)
		end
	end)
	handle:AddButton("Configurações", "Ghost", function()
		handle:Close()
		PanelManager.Open("Settings", { Replace = true })
	end)
	handle:AddButton("Retirar-se", "Danger", function()
		handle:Close()
		HUDController.ConfirmLeave()
	end)
	handle:AddButton("Voltar", "Primary", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

local function buildTop(root: Frame)
	local column: Frame = New("Frame", {
		Name = "TopCenter",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 6),
		Size = UDim2.fromOffset(TOP_CENTER_W, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, root)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		Padding = UDim.new(0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, column)
	-- Faixa dourada: estágio à esquerda, WAVE à direita.
	local band = PixelComponents.PixelFrame(column, {
		Style = "Card",
		Name = "WaveBand",
		Accent = Color.Ink,
		Fill = Color.Brass,
		Size = UDim2.fromOffset(TOP_CENTER_W, 36),
		LayoutOrder = 1,
	})
	stageLabel = PixelComponents.Label(band.Content, "", "Ink", {
		Position = UDim2.fromOffset(8, 0),
		Size = UDim2.new(0.55, -8, 1, 0),
		TextSize = TextSize.Small,
	})
	PixelComponents.FitText(stageLabel :: TextLabel, TextSize.Small, 12)
	waveLabel = PixelComponents.Label(band.Content, "", "Ink", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -8, 0, 0),
		Size = UDim2.new(0.45, -8, 1, 0),
		TextSize = TextSize.Body,
		AlignX = Enum.TextXAlignment.Right,
	})
	PixelComponents.FitText(waveLabel :: TextLabel, TextSize.Body, 12)
	local controls: Frame = New("Frame", {
		Name = "Controls",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(TOP_CENTER_W, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
	}, column)
	New("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Top,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, controls)
	PixelComponents.PixelButton(controls, {
		Text = "MENU",
		Variant = "Ghost",
		Name = "BattleMenu",
		Size = UDim2.fromOffset(104, 52),
		LayoutOrder = 1,
		OnClick = openBattleMenu,
	})
	for speed = 1, GameConstants.Speed.GamepassMaxSpeed do
		local handle = PixelComponents.PixelButton(controls, {
			Text = `{speed}x`,
			Variant = "Ghost",
			Name = "Speed" .. speed,
			Size = UDim2.fromOffset(64, 52),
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
	local auto = PixelComponents.PixelButton(controls, {
		Text = "AUTO",
		Variant = "Secondary",
		Name = "Auto",
		Size = UDim2.fromOffset(104, 52),
		LayoutOrder = 10,
		Silent = true,
	})
	autoButton = auto
	InputActions.BindButton("ToggleAuto", auto.Button)
	trainingTag = PixelComponents.Label(column, "MODO TREINO", "Title", {
		Size = UDim2.fromOffset(TOP_CENTER_W, 24),
		TextSize = TextSize.Small,
		AlignX = Enum.TextXAlignment.Center,
		Color = Color.TealHi,
		LayoutOrder = 3,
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
		Position = UDim2.fromScale(0.5, 0.4),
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
	local battle: Frame = New("Frame", {
		Name = "Battle",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, root)
	battleRoot = battle
	buildTop(battle)
	buildBoss(battle)
	RaidHud.Mount(battle)
	local ultBar: Frame = New("Frame", {
		Name = "Ultimates",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -10),
		Size = UDim2.fromOffset(ULT_WIDTH * 4 + 36, ULT_HEIGHT),
	}, battle)
	ultBarFrame = ultBar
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
		-- Dica "Dupla: parceiro - técnica" (hover no PC, toque longo no celular); vazia quando não há dupla possível.
		PixelComponents.AttachTooltip(ult.Button, function(): string
			return comboHint(slot)
		end, trove)
	end
	trove:Add(function()
		for _, ult in ultSlots do
			stopComboTweens(ult)
			stopComboFlash(ult)
		end
	end)
	buildTelegraph(battle)
	layoutBattleCompact()
	trove:Add(Viewport.Changed:Connect(layoutBattleCompact))
	buildResult(battle)
	layoutLobby()
	trove:Add(Viewport.Changed:Connect(layoutLobby))
	trove:Add(Viewport.InputChanged:Connect(layoutLobby))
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
	if dirtyCombo then
		dirtyCombo = false
		local view = StateController.GetBattle()
		if view ~= nil then
			refreshCombo(view)
		end
	end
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
		-- Energia/vida/status de um herói muda quais Ultimates interrompem e quais duplas estão prontas.
		dirtyTelegraph = true
		dirtyCombo = true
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
	dirtyCombo = true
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
		dirtyCombo = true
		scheduleFlush()
	elseif event.Kind == "DuoUltimate" then
		-- Os dois cards zeram a energia pelos eventos Energy normais; aqui só o flash combinado e o nome da técnica.
		flashCombo(event.Source)
		flashCombo(event.Partner)
		if event.Manual then
			local duo = DuoCatalog.Get(event.DuoId)
			if duo ~= nil then
				Toasts.Show("Info", `Dupla: {duo.Name}!`, 2.2)
			end
		end
		markAllHeroes()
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
	-- O palco roda sempre: painéis e modais abertos continuam (nada é fechado a cada estágio novo).
	lobbyFrame.Visible = true
	battle.Visible = true
	hideResult()
	InputActions.SetBattleActive(true)
	clearCombo()
	for _, ult in ultSlots do
		refreshUltAssets(ult, view)
	end
	refreshCombo(view)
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
	clearCombo()
	InputActions.SetBattleActive(false)
	updateCurrencies(false)
	updateAccount()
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

function HUDController.ConfirmLeave()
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

-- Aplica as regras do InputGate (modal, painel, campo de texto focado) antes de cada ação de teclado/gamepad.
local function gated(kind: InputGate.Kind, handler: () -> ()): () -> ()
	return function()
		local allowed = InputGate.Allow(kind, {
			ModalOpen = PixelComponents.AnyModalOpen(),
			PanelOpen = PanelManager.AnyOpen(),
			TextFocused = UserInputService:GetFocusedTextBox() ~= nil,
		})
		if allowed then
			handler()
		end
	end
end

-- Conecta tudo depois do InitialState (perfil disponível).
function HUDController.Start()
	assert(mounted, "HUDController.Mount não foi chamado")
	for _, spec in MENU do
		trove:Add(InputActions.Connect(
			spec.Action,
			gated("Panel", function()
				PanelManager.Toggle(spec.Panel)
			end)
		))
	end
	for _, spec in SMALL_MENU do
		trove:Add(InputActions.Connect(
			spec.Action,
			gated("Panel", function()
				if spec.Panel == "PrivateServer" and not StateController.GetSession().PrivateServer.IsPrivateServer then
					return
				end
				PanelManager.Toggle(spec.Panel)
			end)
		))
	end
	trove:Add(InputActions.Connect(
		"Play",
		gated("Panel", function()
			if StateController.GetBattle() == nil then
				startNextStage()
			end
		end)
	))
	trove:Add(InputActions.Connect(
		"ToggleMenu",
		gated("Panel", function()
			if PanelManager.AnyOpen() then
				PanelManager.CloseAll()
			else
				HUDController.FocusMenu()
			end
		end)
	))
	for slot = 1, GameConstants.Team.HeroSlots do
		trove:Add(InputActions.Connect(
			("Ultimate" .. slot) :: any,
			gated("Ultimate", function()
				StateController.UseUltimate(slot)
			end)
		))
	end
	trove:Add(InputActions.Connect(
		"ToggleAuto",
		gated("Auto", function()
			local current = profile().Settings.AutoBattle
			Requests.Run(nil, function()
				return StateController.UpdateSettings({ AutoBattle = not current })
			end, nil, nil)
		end)
	))
	trove:Add(InputActions.Connect("CycleSpeed", gated("Speed", HUDController.CycleSpeed)))
	trove:Add(InputActions.Connect("LeaveBattle", gated("Leave", HUDController.ConfirmLeave)))

	trove:Add(StateController.SectionChanged:Connect(function(section: Types.ProfileSection)
		if section == "Currencies" then
			updateCurrencies(true)
		elseif section == "Account" then
			updateAccount()
			updatePending()
		elseif
			section == "Inventory"
			or section == "Team"
			or section == "Index"
			or section == "Quests"
			or section == "Monetization"
			or section == "Mailbox"
		then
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
	trove:Add(StateController.RaidProgressChanged:Connect(function(progress: Types.RaidProgressView?)
		updateBoss()
		-- Membros que recebem a Raid só por evento: fecha os painéis uma vez por sala.
		if progress ~= nil and progress.RoomId ~= closedForRoom then
			closedForRoom = progress.RoomId
			PanelManager.CloseAll()
		end
	end))
	trove:Add(StateController.BattleStarted:Connect(function()
		local room = StateController.GetRaidRoom()
		if room ~= nil and room.State == "InProgress" then
			PanelManager.CloseAll()
		end
	end))
	trove:Add(StateController.RaidSummaryReceived:Connect(ModesModals.ShowRaidSummary))
	trove:Add(StateController.PvPResultReceived:Connect(ModesModals.ShowPvPResult))
	trove:Add(StateController.GuildInvitesChanged:Connect(function()
		updatePending()
	end))
	trove:Add(StateController.GuildInviteArrived:Connect(function(summary: Types.GuildSummary)
		Toasts.Show("Info", `Convite de guilda: [{summary.Tag}] {summary.Name}.`)
	end))
	trove:Add(StateController.TradeRequestChanged:Connect(function(request: ClientTypes.PendingTradeRequest?)
		updatePending()
		if request ~= nil then
			Toasts.Show("Info", `{request.Notice.FromName} quer trocar com você. Abra MORE > Trade.`)
		end
	end))
	trove:Add(StateController.TradeChanged:Connect(function(view: Types.TradeView?)
		if view ~= nil and view.State == "Done" then
			Toasts.Show("Success", "Troca concluída!")
		elseif view ~= nil and view.State == "Cancelled" then
			Toasts.Show("Warning", TradeLogic.CancelReasonText(view.CancelReason))
		end
	end))
	trove:Add(StateController.CombatEvent:Connect(onCombatEvent))
	trove:Add(StateController.BattleEnded:Connect(function(view: BattleView, result: ClientTypes.BattleResultView)
		showResult(view, result)
		clearCombo()
		for _, ult in ultSlots do
			updateUltimate(ult)
		end
		updateTelegraph()
	end))

	updateCurrencies(false)
	updateAccount()
	updateSession()
	updatePending()
	layoutLobby()

	local function updatePlayers()
		local label = playersLabel
		if label ~= nil then
			label.Text = `{#Players:GetPlayers()}/{Players.MaxPlayers}`
		end
	end
	updatePlayers()
	trove:Add(Players.PlayerAdded:Connect(updatePlayers))
	trove:Add(Players.PlayerRemoving:Connect(function()
		task.defer(updatePlayers)
	end))

	-- Auto-start: o palco nunca fica vazio. Uma vez, ao ficar pronto sem batalha, com poucas tentativas curtas
	-- (sem spam); depois o laço vem do AutoContinue do servidor. Retirar-se manualmente não reinicia.
	task.spawn(function()
		for _, waitSeconds in { 1.5, 3, 6 } do
			task.wait(waitSeconds)
			if StateController.GetBattle() ~= nil then
				return
			end
			local index = Progress.NextStageIndex(profile())
			local stageId = Progress.StageIdFromIndex(index)
			local ok, response = pcall(function()
				return StateController.StartBattle(stageId)
			end)
			if ok and response.Ok then
				return
			end
		end
	end)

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
