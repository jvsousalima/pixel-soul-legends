--!strict
--[[
	UnitActions.luau — Ações de uma unidade escolhida: equipar, travar e vender (Agente 5).

	Compartilhado pelos painéis HEROES (Team) e BAG (Forge). Cada ação só monta o pedido e chama o request
	que já existe (SetTeam, LockUnit, SellUnits): o servidor valida tudo e devolve o estado por ProfilePatch.
	A confirmação existe só para VENDER.
]]

local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local NetworkClient = require("../Controllers/NetworkClient")
local StateController = require("../Controllers/StateController")
local PixelComponents = require("./PixelComponents")
local Requests = require("./Requests")
local Toasts = require("./Toasts")
local BagLogic = require("./BagLogic")
local Format = require("./Format")

type Entry = BagLogic.Entry

local PET_SLOT = GameConstants.Team.HeroSlots + 1

local UnitActions = {}

local function copyTeam(): ({ string }, string)
	local team = StateController.GetProfile().Team
	local heroes: { string } = {}
	for slot = 1, GameConstants.Team.HeroSlots do
		heroes[slot] = team.HeroUids[slot] or ""
	end
	return heroes, team.PetUid
end

-- Slot do time ocupado pela unidade (1..4 heróis, 5 pet) ou 0.
function UnitActions.EquippedSlot(entry: Entry): number
	local heroes, petUid = copyTeam()
	if entry.Kind == "Pet" then
		return if petUid == entry.Uid then PET_SLOT else 0
	end
	return table.find(heroes, entry.Uid) or 0
end

function UnitActions.IsEquipped(entry: Entry): boolean
	return UnitActions.EquippedSlot(entry) > 0
end

-- Equipa (no slot pedido, senão no primeiro vazio) ou tira do time. Devolve false se não houve pedido.
function UnitActions.ToggleEquip(entry: Entry, targetSlot: number?, button: PixelComponents.ButtonHandle?): boolean
	local heroes, petUid = copyTeam()
	local equippedSlot = UnitActions.EquippedSlot(entry)
	if equippedSlot > 0 then
		if entry.Kind == "Hero" then
			heroes[equippedSlot] = ""
		else
			petUid = ""
		end
	elseif entry.Kind == "Pet" then
		petUid = entry.Uid
	else
		local slot = targetSlot
		if slot == nil or slot > GameConstants.Team.HeroSlots then
			slot = nil
			for index = 1, GameConstants.Team.HeroSlots do
				if heroes[index] == "" then
					slot = index
					break
				end
			end
		end
		if slot == nil then
			Toasts.Show("Warning", "Time cheio: toque num slot do time para escolher quem substituir.")
			return false
		end
		heroes[slot] = entry.Uid
	end
	Requests.Run(button, function()
		return NetworkClient.SetTeam(heroes, petUid)
	end, nil, nil)
	return true
end

function UnitActions.ToggleLock(entry: Entry, button: PixelComponents.ButtonHandle?)
	Requests.Run(button, function()
		return NetworkClient.LockUnit(entry.Uid, not entry.Locked)
	end, nil, nil)
end

function UnitActions.SellGold(entry: Entry): number
	local table_: { [string]: number } = GameConstants.Rarity.SellGold :: any
	return table_[entry.Rarity] or 0
end

function UnitActions.CanSell(entry: Entry): boolean
	return not entry.Locked and UnitActions.EquippedSlot(entry) == 0 and not entry.Awakened
end

-- Confirma e vende. onSold roda depois que o servidor aceitou.
function UnitActions.Sell(entry: Entry, onSold: (() -> ())?)
	if not UnitActions.CanSell(entry) then
		Toasts.Show("Warning", "Destrave e tire do time antes de vender. Despertados não podem ser vendidos.")
		return
	end
	local gold = UnitActions.SellGold(entry)
	PixelComponents.Confirm({
		Title = "Vender unidade?",
		Body = `{entry.Name} será vendido por {Format.Number(gold)} de ouro. Isso não pode ser desfeito.`,
		ConfirmText = "Vender",
		Danger = true,
		OnConfirm = function()
			Requests.Run(nil, function()
				return NetworkClient.SellUnits({ entry.Uid })
			end, function()
				if onSold ~= nil then
					onSold()
				end
			end, nil)
		end,
	})
end

return UnitActions
