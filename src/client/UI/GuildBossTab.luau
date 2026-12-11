--!strict
--[[
	GuildBossTab.luau — Aba GUILD BOSS (Agente 5, Wave 3).

	HP agregado dos membros, meu dano, entradas de hoje e ATACAR. A batalha começa pela resposta do
	servidor: ExpectModeBattle ANTES do pedido e AdoptBattle(packet) depois, como nas abas de Modos.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local PanelManager = require("./PanelManager")
local Requests = require("./Requests")
local Format = require("./Format")
local GuildLogic = require("./GuildLogic")
local GuildTabBase = require("./GuildTabBase")
local ModesWidgets = require("./ModesWidgets")
local Theme = require("./Theme")
local New = PixelComponents.New
local Color = Theme.Color
local TextSize = Theme.TextSize

local GuildBossTab = {}

function GuildBossTab.Build(parent: GuiObject, trove: Trove.Trove): ModesWidgets.TabHandle
	return GuildTabBase.Build(parent, trove, {
		Name = "GuildBoss",
		Render = function(container: Frame, guild: Types.GuildView)
			local boss = guild.Boss
			local card = ModesWidgets.AutoCard(container, 1, Color.Ember)
			ModesWidgets.Text(
				card,
				if boss.Name ~= "" then boss.Name else "GUILD BOSS",
				"Title",
				1,
				Color.EmberHi,
				TextSize.Body
			)
			local barHolder: Frame = New("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 32),
				LayoutOrder = 2,
			}, card)
			local bar = PixelComponents.AnimatedBar(barHolder, {
				Size = UDim2.fromScale(1, 1),
				Color = Color.Ember,
				ShowText = true,
				Name = "GuildBossHp",
			})
			bar:SetValue(GuildLogic.BossHpFraction(boss.Hp, boss.MaxHp), true)
			bar:SetText(GuildLogic.BossHpText(boss.Hp, boss.MaxHp))
			ModesWidgets.Text(
				card,
				"O HP é compartilhado: cada ataque dos membros da guilda reduz o mesmo chefe, que renova a cada dia.",
				"Muted",
				3,
				nil,
				TextSize.Small
			)

			local mine = ModesWidgets.AutoCard(container, 2, Color.Teal)
			ModesWidgets.Text(
				mine,
				`Seu dano hoje: {Format.Number(boss.MyDamage)}`,
				"Number",
				1,
				Color.TealHi,
				TextSize.Small
			)
			ModesWidgets.Text(
				mine,
				GuildLogic.BossEntriesText(boss.EntriesLeft, GameConstants.Guild.BossEntriesPerDay),
				"Body",
				2,
				nil,
				TextSize.Small
			)
			ModesWidgets.Text(
				mine,
				`Cada {Format.Number(GameConstants.Guild.BossPointsPerDamage)} de dano rende 1 ponto de guilda (até {GameConstants.Guild.BossMaxPointsPerEntry} por entrada).`,
				"Muted",
				3,
				nil,
				TextSize.Small
			)

			local state = GuildLogic.BossButton(boss.Hp, boss.EntriesLeft)
			local attack: PixelComponents.ButtonHandle
			attack = PixelComponents.PixelButton(mine, {
				Text = state.Text,
				Variant = if state.Enabled then "Primary" else "Ghost",
				LayoutOrder = 4,
				Size = UDim2.new(1, 0, 0, ModesWidgets.ButtonHeight()),
				OnClick = function()
					Requests.Run(attack, function()
						StateController.ExpectModeBattle()
						return NetworkClient.AttackGuildBoss()
					end, function(packet: Types.BattleStartPacket)
						StateController.AdoptBattle(packet)
						PanelManager.CloseAll()
					end, function()
						GuildTabBase.Resync()
					end)
				end,
			})
			PixelComponents.FitText(attack.Label, TextSize.Body, 10)
			attack:SetEnabled(state.Enabled)
			if state.Reason ~= "" then
				ModesWidgets.Text(mine, state.Reason, "Muted", 5, Color.EmberHi, TextSize.Small)
			end
		end,
	})
end

return GuildBossTab
