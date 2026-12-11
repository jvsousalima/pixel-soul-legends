--!strict
--[[
	GuildShopTab.luau — Aba LOJA da guilda (Agente 5, Wave 3).

	Itens pagos com pontos de guilda (ganhos doando ouro e vencendo o Guild Boss). Comprar pede
	confirmação; itens únicos já comprados aparecem como Possuído.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local Format = require("./Format")
local Lookup = require("./Lookup")
local GuildLogic = require("./GuildLogic")
local GuildTabBase = require("./GuildTabBase")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")
local Color = Theme.Color
local TextSize = Theme.TextSize

local GuildShopTab = {}

local function itemLines(item: Types.GuildShopItemView): { string }
	local lines: { string } = {}
	local reward = item.Reward
	if reward ~= nil then
		for _, line in Lookup.RewardLines(reward, nil, Format.Number) do
			table.insert(lines, line.Text)
		end
	end
	local crestId = item.CrestId
	if crestId ~= nil and crestId ~= "" then
		local def = CrestCatalog.ById[crestId]
		table.insert(lines, `Crest vinculado: {if def ~= nil then def.Name else crestId}`)
	end
	local titleId = item.CosmeticTitleId
	if titleId ~= nil and titleId ~= "" then
		table.insert(lines, `Título: {Lookup.TitleName(titleId)}`)
	end
	return lines
end

local function renderItem(container: Frame, order: number, guild: Types.GuildView, item: Types.GuildShopItemView)
	local state = GuildLogic.ShopButton(item.Cost, guild.MyPoints, item.Owned)
	local card = ModesWidgets.AutoCard(container, order, if item.Owned then Color.Muted else Color.Brass)
	ModesWidgets.Text(card, item.Name, "Title", 1, Color.BrassHi, TextSize.Body)
	ModesWidgets.Text(card, item.Description, "Body", 2, nil, TextSize.Small)
	local lines = itemLines(item)
	if #lines > 0 then
		ModesWidgets.Text(card, table.concat(lines, ", "), "Muted", 3, Color.TealHi, TextSize.Small)
	end
	ModesWidgets.Text(card, `Custo: {GuildLogic.PointsText(item.Cost)}`, "Number", 4, Color.BrassHi, TextSize.Small)
	local buy: PixelComponents.ButtonHandle
	buy = PixelComponents.PixelButton(card, {
		Text = state.Text,
		Variant = if state.Enabled then "Primary" else "Ghost",
		LayoutOrder = 5,
		Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
		OnClick = function()
			if not buy:IsEnabled() then
				return
			end
			PixelComponents.Confirm({
				Title = "Comprar item?",
				Body = `{item.Name} por {GuildLogic.PointsText(item.Cost)}. Você tem {GuildLogic.PointsText(
					guild.MyPoints
				)}.`,
				ConfirmText = "COMPRAR",
				OnConfirm = function()
					Requests.Run(buy, function()
						return NetworkClient.BuyGuildShopItem(item.Id)
					end, function(view: Types.GuildView)
						StateController.ApplyMyGuild(view)
						Toasts.Show("Success", `{item.Name} comprado.`)
					end, nil)
				end,
			})
		end,
	})
	PixelComponents.FitText(buy.Label, TextSize.Body, 10)
	buy:SetEnabled(state.Enabled)
end

function GuildShopTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	return GuildTabBase.Build(parent, trove, {
		Name = "GuildShop",
		Render = function(container: Frame, guild: Types.GuildView)
			local header = ModesWidgets.AutoCard(container, 0, Color.Teal)
			ModesWidgets.Text(
				header,
				`Seus pontos de guilda: {GuildLogic.PointsText(guild.MyPoints)}`,
				"Number",
				1,
				Color.TealHi,
				TextSize.Body
			)
			if #guild.Shop == 0 then
				ModesWidgets.StateBox(container, 1, "A loja da guilda está vazia no momento.", nil, nil)
				return
			end
			for index, item in guild.Shop do
				renderItem(container, index, guild, item)
			end
		end,
	})
end

return GuildShopTab
