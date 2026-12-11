--!strict
--[[
	AuctionMailTab.luau — Aba CORREIO (Mailbox) (Agente 5, Wave 4).

	Lista as correspondências não resgatadas (devoluções de anúncio, compras, trocas, prêmios) com recompensas,
	itens anexados e expiração. RESGATAR individual e RESGATAR TUDO; inventário cheio deixa o item na caixa e
	avisa. A lista vem do perfil (seção Mailbox): o servidor atualiza sozinho depois de cada resgate.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local Format = require("./Format")
local Lookup = require("./Lookup")
local AuctionLogic = require("./AuctionLogic")
local TradeData = require("./TradeData")
local TradeItemRow = require("./TradeItemRow")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")

local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local MAX_ATTACHMENT_ROWS = 4

local AuctionMailTab = {}

local function toastClaim(result: Types.MailClaimResult)
	local summary = AuctionLogic.ClaimSummary(#result.ClaimedIds, #result.FailedIds)
	Toasts.Show(summary.Level, summary.Text)
end

function AuctionMailTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	local root: Frame = New("Frame", {
		Name = "AuctionMail",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
	}, parent)
	local list = PixelComponents.ScrollArea(root, { Name = "AuctionMailScroll", Gap = 8 })
	local container: Frame = New("Frame", {
		Name = "Dynamic",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, list.Scroll)
	New("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8) }, container)

	local shown = false
	local function render()
		if not shown then
			return
		end
		ModesWidgets.Clear(container)
		local mailbox = StateController.GetProfile().Mailbox
		local now = StateController.ServerNow()
		local inputs = TradeData.MailInputs(mailbox)
		local ordered = AuctionLogic.MailOrder(inputs, now)
		local byId: { [string]: Types.MailItem } = {}
		for _, mail in mailbox.Items do
			byId[mail.Id] = mail
		end

		local header = ModesWidgets.AutoCard(container, 1, Color.Brass)
		ModesWidgets.Text(header, "CORREIO", "Title", 1, Color.BrassHi, TextSize.Body)
		ModesWidgets.Text(
			header,
			"Devoluções de anúncios, compras e prêmios chegam aqui. Se o inventário estiver cheio, o item fica esperando na caixa.",
			"Muted",
			2,
			nil,
			TextSize.Small
		)
		local claimState = AuctionLogic.ClaimAllButton(#ordered)
		local claimAll: PixelComponents.ButtonHandle
		claimAll = PixelComponents.PixelButton(header, {
			Text = claimState.Text,
			Variant = claimState.Variant :: any,
			LayoutOrder = 3,
			Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
			OnClick = function()
				if not claimAll:IsEnabled() then
					return
				end
				Requests.Run(claimAll, function()
					return NetworkClient.ClaimAllMail()
				end, toastClaim, nil)
			end,
		})
		PixelComponents.FitText(claimAll.Label, TextSize.Body, 10)
		claimAll:SetEnabled(claimState.Enabled)

		if #ordered == 0 then
			ModesWidgets.StateBox(container, 2, "Sua caixa de correio está vazia.", nil, nil)
			return
		end
		for index, input in ordered do
			local mail = byId[input.Id]
			if mail == nil then
				continue
			end
			local card = ModesWidgets.AutoCard(container, 10 + index, Color.Teal)
			ModesWidgets.Text(card, mail.Subject, "Title", 1, Color.Ivory, TextSize.Body)
			if mail.Body ~= "" then
				ModesWidgets.Text(card, mail.Body, "Body", 2, nil, TextSize.Small)
			end
			local lines = Lookup.RewardLines(mail.Reward, nil, Format.Number)
			local texts: { string } = {}
			for _, line in lines do
				table.insert(texts, line.Text)
			end
			if #texts > 0 then
				ModesWidgets.Text(card, table.concat(texts, ", "), "Number", 3, Color.TealHi, TextSize.Small)
			end
			local attachments = TradeData.MailItems(mail.Attachments)
			if #attachments > 0 then
				ModesWidgets.Text(
					card,
					`Anexos: {AuctionLogic.AttachmentText(TradeData.AttachmentCounts(mail.Attachments))}`,
					"Body",
					4,
					Color.BrassHi,
					TextSize.Small
				)
				for rowIndex, item in attachments do
					if rowIndex > MAX_ATTACHMENT_ROWS then
						ModesWidgets.Text(
							card,
							`+ {#attachments - MAX_ATTACHMENT_ROWS} item(ns)`,
							"Muted",
							20,
							nil,
							TextSize.Small
						)
						break
					end
					TradeItemRow.Build(card, item, { Order = 10 + rowIndex })
				end
			end
			ModesWidgets.Text(card, AuctionLogic.MailExpiryText(mail.ExpiresAt, now), "Muted", 30, nil, TextSize.Small)
			local state = AuctionLogic.MailButton(input, now)
			local claim: PixelComponents.ButtonHandle
			claim = PixelComponents.PixelButton(card, {
				Text = state.Text,
				Variant = state.Variant :: any,
				LayoutOrder = 31,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					if not claim:IsEnabled() then
						return
					end
					Requests.Run(claim, function()
						return NetworkClient.ClaimMail(mail.Id)
					end, toastClaim, nil)
				end,
			})
			PixelComponents.FitText(claim.Label, TextSize.Body, 10)
			claim:SetEnabled(state.Enabled)
		end
	end

	trove:Add(StateController.SectionChanged:Connect(function(section: string)
		if shown and section == "Mailbox" then
			render()
		end
	end))
	return {
		Root = root,
		Show = function()
			shown = true
			root.Visible = true
			render()
		end,
		Hide = function()
			shown = false
			root.Visible = false
		end,
	}
end

return AuctionMailTab
