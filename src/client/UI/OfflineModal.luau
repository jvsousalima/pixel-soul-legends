--!strict
--[[
	OfflineModal.luau — Recompensa offline (Agente 5).

	Mostra o tempo fora, o teto (12h, até 18h com VIP) e as recompensas. Coletar vai ao servidor
	(StateController.ClaimOffline); o saldo muda pelo ProfilePatch. Reabrível pelo painel de Códigos.
]]

local Types = require("@game/ReplicatedStorage/Shared/Types")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Format = require("./Format")
local Lookup = require("./Lookup")
local Theme = require("./Theme")

local OfflineModal = {}

local current: PixelComponents.ModalHandle? = nil

function OfflineModal.Show()
	local preview = StateController.GetOffline()
	if preview == nil then
		return
	end
	local existing = current
	if existing ~= nil and existing:IsOpen() then
		return
	end
	local handle = PixelComponents.Modal({ Title = "Bem-vindo de volta!", Width = 600, Closable = true })
	if handle == nil then
		return
	end
	current = handle
	local offline: Types.OfflinePreview = preview
	local capped = offline.SecondsAway >= offline.CapSeconds
	PixelComponents.Label(
		handle.Body,
		`Você ficou fora por {Format.Duration(offline.SecondsAway)}.`,
		"Body",
		{ Wrap = true, LayoutOrder = 1 }
	)
	PixelComponents.Label(
		handle.Body,
		`Teto offline: {Format.Duration(offline.CapSeconds)}.{if capped then " Você atingiu o teto." else ""}`,
		"Muted",
		{ Wrap = true, LayoutOrder = 2, TextSize = Theme.TextSize.Small }
	)
	local lines = Lookup.RewardLines(offline.Reward, nil, Format.Number)
	for index, line in lines do
		PixelComponents.Label(handle.Body, line.Text, "Number", {
			LayoutOrder = 2 + index,
			Color = line.Color,
			Wrap = true,
		})
	end
	if #lines == 0 then
		PixelComponents.Label(handle.Body, "Nada para coletar desta vez.", "Muted", { LayoutOrder = 3 })
	end
	local collect: PixelComponents.ButtonHandle? = nil
	collect = handle:AddButton("Coletar", "Primary", function()
		Requests.Run(collect, function()
			return StateController.ClaimOffline()
		end, function()
			handle:Close()
		end, nil)
	end)
	handle:AddButton("Depois", "Ghost", function()
		handle:Close()
	end)
	PixelComponents.FocusFooter(handle)
end

return OfflineModal
