--!strict
--[[
	ShopPanel.luau — Gamepasses, gemas, pacote inicial e itens por gemas (Agente 5).

	Compras com Robux abrem o prompt oficial do MarketplaceService; o cliente NUNCA concede nada: o
	servidor entrega no ProcessReceipt / checagem de gamepass e o perfil muda por patch. Id 0 no
	catálogo = produto ainda não criado: botão desabilitado "Em breve". O VIP resgata as 500 gemas
	diárias pelo servidor (relógio global).
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local MonetizationCatalog = require("@game/ReplicatedStorage/Shared/Constants/MonetizationCatalog")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local ClientTypes = require("../../ClientTypes")
local NetworkClient = require("../../Controllers/NetworkClient")
local StateController = require("../../Controllers/StateController")
local PixelComponents = require("../PixelComponents")
local PanelBase = require("../PanelBase")
local Requests = require("../Requests")
local Toasts = require("../Toasts")
local Progress = require("../Progress")
local Format = require("../Format")
local Lookup = require("../Lookup")
local Theme = require("../Theme")

local Color = Theme.Color
local TextSize = Theme.TextSize

local base: PanelBase.Handle? = nil

local function rewardText(bundle: Types.RewardBundle?, premium: number): string
	local parts: { string } = {}
	if premium > 0 then
		table.insert(parts, `{Format.Number(premium)} Gemas Premium`)
	end
	if bundle ~= nil then
		for _, line in Lookup.RewardLines(bundle, nil, Format.Number) do
			table.insert(parts, line.Text)
		end
	end
	return if #parts > 0 then table.concat(parts, ", ") else "-"
end

local function attempt(call: () -> ()): boolean
	local ok = pcall(function(): boolean
		call()
		return true
	end)
	return ok
end

local function prompt(call: () -> ())
	if not attempt(call) then
		Toasts.Show("Error", "Não foi possível abrir a compra agora. Tente de novo.")
	end
end

local function mount(content: GuiObject, trove: Trove.Trove)
	local scroll = PixelComponents.ScrollArea(content, { Name = "ShopScroll", Gap = 10 })
	local order = 0

	local function section(title: string)
		order += 1
		PixelComponents.Label(scroll.Scroll, title, "Title", {
			LayoutOrder = order,
			TextSize = TextSize.Body,
			Color = Color.BrassHi,
		})
	end

	local function card(
		name: string,
		description: string,
		lineThree: string?,
		accent: Color3,
		buttonText: string,
		enabled: boolean,
		onClick: (button: PixelComponents.ButtonHandle) -> ()
	)
		order += 1
		local frame = PixelComponents.PixelFrame(scroll.Scroll, {
			Style = "Card",
			LayoutOrder = order,
			Size = UDim2.new(1, 0, 0, 132),
			Accent = accent,
		})
		PixelComponents.Label(frame.Content, Format.DisplayText(name), "Title", {
			Position = UDim2.fromOffset(6, 2),
			Size = UDim2.new(1, -200, 0, 28),
			TextSize = TextSize.Small,
			Truncate = true,
		})
		PixelComponents.Label(frame.Content, Format.DisplayText(description), "Muted", {
			Position = UDim2.fromOffset(6, 30),
			Size = UDim2.new(1, -200, 0, 48),
			TextSize = TextSize.Small,
			Wrap = true,
			AlignY = Enum.TextYAlignment.Top,
		})
		if lineThree ~= nil then
			PixelComponents.Label(frame.Content, lineThree, "Body", {
				Position = UDim2.fromOffset(6, 82),
				Size = UDim2.new(1, -200, 0, 26),
				TextSize = TextSize.Small,
				Color = Color.BrassHi,
				Truncate = true,
			})
		end
		local button: PixelComponents.ButtonHandle
		button = PixelComponents.PixelButton(frame.Content, {
			Text = buttonText,
			Variant = if enabled then "Primary" else "Ghost",
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -6, 0.5, 0),
			Size = UDim2.fromOffset(180, 56),
			OnClick = function()
				onClick(button)
			end,
		})
		button:SetEnabled(enabled)
	end

	local function redraw()
		for _, child in scroll.Scroll:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		order = 0
		local profile = StateController.GetProfile()
		local session = StateController.GetSession()
		local now = StateController.ServerNow()
		local player = Players.LocalPlayer
		local policy = session.Policy
		local restricted = not policy.Resolved or policy.ArePaidRandomItemsRestricted

		if restricted then
			order += 1
			PixelComponents.Label(
				scroll.Scroll,
				"Nesta conta, Gemas Premium não compram Summons. Elas servem para itens diretos da loja.",
				"Muted",
				{ LayoutOrder = order, Wrap = true, TextSize = TextSize.Small }
			)
		end

		-- VIP diário
		if profile.Monetization.OwnedGamepasses.Vip == true then
			section("VIP")
			local available = Progress.VipDailyAvailable(profile, now)
			card(
				"Gemas diárias do VIP",
				"Resgate as Gemas Premium do dia. O reset segue o relógio global (meia-noite UTC).",
				if available
					then "Disponível agora"
					else `Próximo em {Format.Duration(Progress.SecondsToDailyReset(now))}`,
				if available then Color.Brass else Color.SurfaceHi,
				if available then "Resgatar" else "Já resgatado",
				available,
				function(button: PixelComponents.ButtonHandle)
					Requests.Run(button, function()
						return NetworkClient.ClaimVipDaily()
					end, nil, nil)
				end
			)
		end

		-- Pacote inicial em destaque (some quando o limite é atingido)
		for _, key in MonetizationCatalog.DevProducts.Order do
			local def = MonetizationCatalog.DevProducts.ById[key]
			if def ~= nil and def.Kind == "StarterPack" then
				local bought = profile.Monetization.ShopPurchases[def.Key] or 0
				if def.MaxPurchases == 0 or bought < def.MaxPurchases then
					section("Oferta especial")
					card(
						def.Name,
						def.Description,
						`{rewardText(def.DirectReward, def.PremiumGems)} - {def.PriceRobux} Robux`,
						Color.Brass,
						if def.ProductId == 0 then "Em breve" else `{def.PriceRobux} Robux`,
						def.ProductId ~= 0,
						function(_button: PixelComponents.ButtonHandle)
							prompt(function()
								MarketplaceService:PromptProductPurchase(player, def.ProductId)
							end)
						end
					)
				end
			end
		end

		section("Gamepasses")
		for _, key in MonetizationCatalog.Gamepasses.Order do
			local def = MonetizationCatalog.Gamepasses.ById[key]
			if def ~= nil then
				local owned = profile.Monetization.OwnedGamepasses[def.Key] == true
				local missing = def.GamepassId == 0
				card(
					def.Name,
					def.Description,
					if owned then "Adquirido" else `{def.PriceRobux} Robux`,
					if owned then Color.Teal else Color.BrassDark,
					if owned then "Adquirido" elseif missing then "Em breve" else `{def.PriceRobux} Robux`,
					not owned and not missing,
					function(_button: PixelComponents.ButtonHandle)
						prompt(function()
							MarketplaceService:PromptGamePassPurchase(player, def.GamepassId)
						end)
					end
				)
			end
		end

		section("Gemas e cosméticos")
		for _, key in MonetizationCatalog.DevProducts.Order do
			local def = MonetizationCatalog.DevProducts.ById[key]
			if def ~= nil and def.Kind ~= "StarterPack" then
				local bought = profile.Monetization.ShopPurchases[def.Key] or 0
				local limited = def.MaxPurchases > 0 and bought >= def.MaxPurchases
				card(
					def.Name,
					def.Description,
					`{rewardText(def.DirectReward, def.PremiumGems)} - {def.PriceRobux} Robux`,
					Color.BrassDark,
					if limited then "Esgotado" elseif def.ProductId == 0 then "Em breve" else `{def.PriceRobux} Robux`,
					not limited and def.ProductId ~= 0,
					function(_button: PixelComponents.ButtonHandle)
						prompt(function()
							MarketplaceService:PromptProductPurchase(player, def.ProductId)
						end)
					end
				)
			end
		end

		section("Loja de itens")
		local currencies: { [string]: number } = profile.Currencies :: any
		for _, id in MonetizationCatalog.ShopItems.Order do
			local def = MonetizationCatalog.ShopItems.ById[id]
			if def ~= nil then
				local bought = profile.Monetization.ShopPurchases[def.Id] or 0
				local limited = def.MaxPurchases > 0 and bought >= def.MaxPurchases
				local canPay = (currencies[def.Cost.Currency] or 0) >= def.Cost.Amount
				local costName = Theme.CurrencyName[def.Cost.Currency] or def.Cost.Currency
				card(
					def.Name,
					def.Description,
					`{rewardText(def.Reward, 0)}{if def.MaxPurchases > 0 then ` ({bought}/{def.MaxPurchases})` else ""}`,
					if canPay and not limited then Color.Brass else Color.SurfaceHi,
					if limited then "Esgotado" else `{Format.Number(def.Cost.Amount)} {costName}`,
					canPay and not limited,
					function(button: PixelComponents.ButtonHandle)
						Requests.Run(button, function()
							return NetworkClient.BuyShopItem(def.Id)
						end, nil, nil)
					end
				)
			end
		end
	end

	base = PanelBase.new(trove, {
		Sections = { "Monetization", "Currencies" },
		Redraw = redraw,
		WatchSession = true,
	})
end

local panel: ClientTypes.PanelModule = {
	Id = "Shop",
	Title = "Loja",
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
