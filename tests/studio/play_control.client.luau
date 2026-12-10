--!strict
--[[
	Controle remoto do cliente REAL para testes no Studio (só no place gerado por "build.luau play").
	Expõe um BindableFunction "PSLPlayControl" em ReplicatedStorage, que o MCP do Studio invoca para chamar o
	StateController de verdade (ex.: iniciar batalha) e ler o estado da batalha. Nunca incluir no jogo.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

assert(RunService:IsStudio(), "controle de teste fora do Studio")

local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")

local client = Players.LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("Client")
local StateController = (require :: any)(client:WaitForChild("Controllers"):WaitForChild("StateController"))

local control = Instance.new("BindableFunction")
control.Name = "PSLPlayControl"

local actions: { [string]: (argument: any) -> any } = {
	Start = function(stageId: string)
		StateController.WaitUntilReady()
		return StateController.StartBattle(stageId)
	end,
	Leave = function()
		StateController.LeaveBattle()
		return true
	end,
	Ultimate = function(slot: number)
		return StateController.UseUltimate(slot)
	end,
	Settings = function(changes: any)
		return StateController.UpdateSettings(changes)
	end,
	OpenPanel = function(panelId: string)
		local PanelManager = (require :: any)(client:WaitForChild("UI"):WaitForChild("PanelManager"))
		PanelManager.CloseAll()
		if panelId ~= "" then
			PanelManager.Open(panelId)
		end
		return true
	end,
	Energies = function()
		local battle = StateController.GetBattle()
		if battle == nil then
			return "sem batalha"
		end
		local parts = {}
		for slot = 1, 4 do
			local hero = battle.Combatants[slot]
			if hero ~= nil then
				table.insert(parts, `{slot}:{hero.Snapshot.DefId} e={hero.Energy} hp={hero.Hp}`)
			end
		end
		return table.concat(parts, " | ")
	end,
	Phase = function()
		local battle = StateController.GetBattle()
		return if battle ~= nil then battle.Phase else "Lobby"
	end,
	-- Espera o chefe telegrafar (ou a batalha acabar). Devolve true se telegrafou.
	-- Enquanto isso joga como uma pessoa: usa cura/escudo assim que carregam e guarda a Ultimate de Interrupt.
	WaitTelegraph = function(timeoutSeconds: number)
		local startedAt = os.clock()
		while os.clock() - startedAt < timeoutSeconds do
			local battle = StateController.GetBattle()
			if battle == nil or battle.Phase ~= "Running" then
				return false
			end
			if battle.Telegraph ~= nil then
				return true
			end
			for slot = 1, 4 do
				local hero = battle.Combatants[slot]
				if hero ~= nil and not HeroCatalog.ById[hero.Snapshot.DefId].Ultimate.CanInterrupt then
					StateController.UseUltimate(slot)
				end
			end
			task.wait()
		end
		return false
	end,
}

control.OnInvoke = function(action: string, argument: any): any
	local handler = actions[action]
	assert(handler ~= nil, "ação de teste desconhecida")
	return handler(argument)
end
control.Parent = ReplicatedStorage
