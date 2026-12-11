--!strict
--[[
	ModesModals.luau — Modais de fim de Raid e de duelo PvP (Agente 5, Wave 2).

	Raid: ranking por dano (parcela e qualificação), MVP, recompensa, drops de Gear/Crest (nomes dos
	catálogos) e badges. PvP: vitória/derrota, recompensa ou aviso de "sem recompensa". Tudo vem pronto
	do servidor; a UI só apresenta.
]]

local Players = game:GetService("Players")

local Types = require("@game/ReplicatedStorage/Shared/Types")
local GearCatalog = require("@game/ReplicatedStorage/Shared/Constants/GearCatalog")
local CrestCatalog = require("@game/ReplicatedStorage/Shared/Constants/CrestCatalog")
local PixelComponents = require("./PixelComponents")
local Format = require("./Format")
local Lookup = require("./Lookup")
local ModesLogic = require("./ModesLogic")
local Theme = require("./Theme")

local Color = Theme.Color
local TextSize = Theme.TextSize

local ModesModals = {}

local raidModal: PixelComponents.ModalHandle? = nil
local pvpModal: PixelComponents.ModalHandle? = nil

local function gearName(id: string): string
	local def = GearCatalog.ById[id]
	return if def ~= nil then def.Name else id
end

local function crestName(id: string): string
	local def = CrestCatalog.ById[id]
	return if def ~= nil then def.Name else id
end

local function addLines(handle: PixelComponents.ModalHandle, title: string, lines: { string }, order: number): number
	if #lines == 0 then
		return order
	end
	order += 1
	PixelComponents.Label(handle.Body, title, "Title", {
		LayoutOrder = order,
		TextSize = TextSize.Small,
		Color = Color.BrassHi,
	})
	for _, line in lines do
		order += 1
		PixelComponents.Label(handle.Body, line, "Body", {
			LayoutOrder = order,
			Wrap = true,
			TextSize = TextSize.Small,
		})
	end
	return order
end

function ModesModals.ShowRaidSummary(summary: Types.RaidSummaryView)
	local previous = raidModal
	if previous ~= nil and previous:IsOpen() then
		previous:Close()
	end
	local handle = PixelComponents.Modal({
		Title = ModesLogic.SummaryTitle(summary.Victory),
		Width = 620,
		Closable = true,
		TitleColor = if summary.Victory then Color.TealHi else Color.EmberHi,
	})
	if handle == nil then
		return
	end
	raidModal = handle
	local order = 0
	order += 1
	PixelComponents.Label(
		handle.Body,
		`{ModesLogic.RaidName(summary.RaidId)} - {ModesLogic.DifficultyLabel(summary.Difficulty)}`,
		"Body",
		{ LayoutOrder = order, Wrap = true, Color = Color.BrassHi, TextSize = TextSize.Small }
	)
	local mvp = ModesLogic.MvpName(summary.Ranking)
	if mvp ~= "" then
		order += 1
		PixelComponents.Label(handle.Body, `MVP: {mvp}`, "Number", {
			LayoutOrder = order,
			Wrap = true,
			Color = Color.BrassHi,
			TextSize = TextSize.Small,
		})
	end
	order += 1
	PixelComponents.Label(handle.Body, "Ranking de dano", "Title", {
		LayoutOrder = order,
		TextSize = TextSize.Small,
		Color = Color.BrassHi,
	})
	local myId = Players.LocalPlayer.UserId
	for _, row in ModesLogic.RankRows(summary.Ranking, myId) do
		order += 1
		local suffix = if row.IsMvp then " (MVP)" elseif not row.Qualified then " (sem recompensa)" else ""
		PixelComponents.Label(
			handle.Body,
			`{row.Rank}. {Format.Truncate(row.Name, 18)} - {row.DamageText} ({row.ShareText}){suffix}`,
			"Body",
			{
				LayoutOrder = order,
				Wrap = true,
				TextSize = TextSize.Small,
				Color = if row.IsMe then Color.BrassHi elseif row.Qualified then Color.Ivory else Color.Muted,
			}
		)
	end
	local reward = summary.MyReward
	if reward ~= nil then
		local lines: { string } = {}
		for _, line in Lookup.RewardLines(reward, nil, Format.Number) do
			table.insert(lines, line.Text)
		end
		order = addLines(handle, "Sua recompensa", lines, order)
	elseif summary.Victory then
		order += 1
		PixelComponents.Label(handle.Body, "Sem recompensa: dano abaixo do mínimo da raid.", "Muted", {
			LayoutOrder = order,
			Wrap = true,
			TextSize = TextSize.Small,
		})
	end
	order = addLines(handle, "Equipamentos", ModesLogic.GroupNames(summary.GearDropIds, gearName), order)
	order = addLines(handle, "Crests", ModesLogic.GroupNames(summary.CrestDropIds, crestName), order)
	local badges: { string } = {}
	for _, badgeId in summary.BadgeIds do
		table.insert(badges, Lookup.BadgeName(badgeId))
	end
	order = addLines(handle, "Conquistas", badges, order)
	handle:AddButton("Fechar", "Primary", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

function ModesModals.ShowPvPResult(result: Types.PvPResultView)
	local previous = pvpModal
	if previous ~= nil and previous:IsOpen() then
		previous:Close()
	end
	local handle = PixelComponents.Modal({
		Title = ModesLogic.PvPResultTitle(result.Victory),
		Width = 520,
		Closable = true,
		TitleColor = if result.Victory then Color.TealHi else Color.EmberHi,
	})
	if handle == nil then
		return
	end
	pvpModal = handle
	PixelComponents.Label(handle.Body, `Oponente: {Format.Truncate(result.OpponentName, 24)}`, "Body", {
		LayoutOrder = 1,
		Wrap = true,
		TextSize = TextSize.Small,
	})
	local reward = result.Reward
	if result.Rewarded and reward ~= nil then
		for index, line in Lookup.RewardLines(reward, nil, Format.Number) do
			PixelComponents.Label(handle.Body, line.Text, "Number", {
				LayoutOrder = 1 + index,
				Wrap = true,
				Color = line.Color,
				TextSize = TextSize.Small,
			})
		end
	else
		PixelComponents.Label(
			handle.Body,
			"Sem recompensa desta vez (limite diário ou oponente em recarga).",
			"Muted",
			{ LayoutOrder = 2, Wrap = true, TextSize = TextSize.Small }
		)
	end
	PixelComponents.Label(handle.Body, `Vitórias totais: {Format.Number(result.TotalWins)}`, "Muted", {
		LayoutOrder = 50,
		Wrap = true,
		TextSize = TextSize.Small,
	})
	handle:AddButton("Fechar", "Primary", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

return ModesModals
