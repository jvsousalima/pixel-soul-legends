--!strict
--[[
	PanelBase.luau — Ciclo de vida reativo dos painéis (Agente 5).

	- Redesenha só com o painel aberto: patches que chegam com ele fechado marcam "sujo" e o redesenho
	  acontece na próxima abertura. Vários patches no mesmo frame viram um único redesenho.
	- Ticker opcional (contagem regressiva): só roda enquanto o painel está aberto.
]]

local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")
local Types = require("@game/ReplicatedStorage/Shared/Types")
local StateController = require("../Controllers/StateController")

export type Options = {
	Sections: { Types.ProfileSection },
	Redraw: () -> (),
	-- Chamado a cada TickSeconds enquanto aberto (ex.: contagem para o reset diário).
	Tick: (() -> ())?,
	TickSeconds: number?,
	OnShow: (() -> ())?,
	OnHide: (() -> ())?,
	-- true: também redesenha quando a sessão muda (Policy, VIP, servidor privado).
	WatchSession: boolean?,
}

export type Handle = {
	Open: () -> (),
	Close: () -> (),
	Invalidate: () -> (),
	IsOpen: () -> boolean,
}

local PanelBase = {}

function PanelBase.new(trove: Trove.Trove, options: Options): Handle
	local open = false
	local dirty = true
	local queued = false
	local ticker: thread? = nil
	local watched: { [string]: boolean } = {}
	for _, section in options.Sections do
		watched[section] = true
	end

	local function redrawNow()
		queued = false
		if not open then
			return
		end
		dirty = false
		options.Redraw()
	end

	local function invalidate()
		if not open then
			dirty = true
			return
		end
		if not queued then
			queued = true
			task.defer(redrawNow)
		end
	end

	local function stopTicker()
		if ticker ~= nil then
			task.cancel(ticker)
			ticker = nil
		end
	end

	trove:Add(StateController.SectionChanged:Connect(function(section: Types.ProfileSection)
		if watched[section] == true then
			invalidate()
		end
	end))
	if options.WatchSession == true then
		trove:Add(StateController.SessionChanged:Connect(invalidate))
	end
	trove:Add(stopTicker)

	return {
		Open = function()
			open = true
			if dirty then
				redrawNow()
			end
			local onShow = options.OnShow
			if onShow ~= nil then
				onShow()
			end
			local tick = options.Tick
			if tick ~= nil then
				stopTicker()
				local interval = options.TickSeconds or 1
				ticker = task.spawn(function()
					while open do
						tick()
						task.wait(interval)
					end
				end)
			end
		end,
		Close = function()
			open = false
			stopTicker()
			local onHide = options.OnHide
			if onHide ~= nil then
				onHide()
			end
		end,
		Invalidate = invalidate,
		IsOpen = function()
			return open
		end,
	}
end

return PanelBase
