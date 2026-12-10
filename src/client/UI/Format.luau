--!strict
--[[
	Format.luau — Formatação pt-BR de números, porcentagens e tempo (Agente 5).

	Módulo puro (sem Instances e sem requires), testável no Lune.
	Números: 1.234 / 12,3 mil / 4,5 mi / 1,2 bi.
]]

local Format = {}

local function groupThousands(value: number): string
	local text = tostring(math.floor(value))
	local result = ""
	local count = 0
	for index = #text, 1, -1 do
		result = string.sub(text, index, index) .. result
		count += 1
		if count % 3 == 0 and index > 1 then
			result = "." .. result
		end
	end
	return result
end

-- Uma casa decimal truncada (nunca mostra mais do que o jogador tem); remove ",0".
local function scaled(value: number, divisor: number, suffix: string): string
	local tenths = math.floor(value / divisor * 10)
	local whole = tenths // 10
	local decimal = tenths % 10
	if decimal == 0 then
		return `{whole}{suffix}`
	end
	return `{whole},{decimal}{suffix}`
end

function Format.Number(value: number): string
	if value ~= value then
		return "0"
	end
	if value < 0 then
		return "-" .. Format.Number(-value)
	end
	if value == math.huge then
		return "∞"
	end
	if value < 10000 then
		return groupThousands(value)
	elseif value < 1e6 then
		return scaled(value, 1e3, " mil")
	elseif value < 1e9 then
		return scaled(value, 1e6, " mi")
	elseif value < 1e12 then
		return scaled(value, 1e9, " bi")
	end
	return scaled(value, 1e12, " tri")
end

-- fraction 0..1 -> "12,34%". Casas fixas (as odds do Gacha sempre mostram 2 casas).
function Format.Percent(fraction: number, decimals: number?): string
	local places = math.clamp(math.floor(decimals or 2), 0, 4)
	local text = string.format("%." .. places .. "f", fraction * 100)
	return (string.gsub(text, "%.", ",")) .. "%"
end

-- "+5%" para bônus; fraction 0.05.
function Format.Bonus(fraction: number): string
	local percent = fraction * 100
	if math.abs(percent - math.floor(percent + 0.5)) < 0.05 then
		return string.format("%+d%%", math.floor(percent + 0.5))
	end
	return (string.gsub(string.format("%+.1f%%", percent), "%.", ","))
end

-- 3725 -> "1h 02min"; 125 -> "2min 05s"; 40 -> "40s".
function Format.Duration(seconds: number): string
	local total = math.max(0, math.floor(seconds))
	local hours = total // 3600
	local minutes = (total % 3600) // 60
	local secs = total % 60
	if hours > 0 then
		return string.format("%dh %02dmin", hours, minutes)
	elseif minutes > 0 then
		return string.format("%dmin %02ds", minutes, secs)
	end
	return `{secs}s`
end

-- 3725 -> "1:02:05"; 125 -> "02:05".
function Format.Clock(seconds: number): string
	local total = math.max(0, math.floor(seconds))
	local hours = total // 3600
	local minutes = (total % 3600) // 60
	local secs = total % 60
	if hours > 0 then
		return string.format("%d:%02d:%02d", hours, minutes, secs)
	end
	return string.format("%02d:%02d", minutes, secs)
end

-- Corta com reticências sem partir no meio de um acento (conta por caracteres UTF-8).
function Format.Truncate(text: string, maxChars: number): string
	if utf8.len(text) == nil or (utf8.len(text) :: number) <= maxChars then
		return text
	end
	local cut = utf8.offset(text, maxChars) :: number
	return string.sub(text, 1, cut - 1) .. "…"
end

-- Nomes internos de moeda que o servidor ou o catálogo possam deixar escapar viram texto de jogador.
function Format.DisplayText(text: string): string
	local result = string.gsub(text, "PremiumGems", "Gemas Premium")
	result = string.gsub(result, "BoundGems", "Gemas Vinculadas")
	result = string.gsub(result, "MarketShards", "Fragmentos")
	return result
end

-- A PressStart2P não tem maiúsculas acentuadas (e não é confiável com minúsculas acentuadas):
-- qualquer letra latina acentuada (UTF-8 C3 xx) manda o texto para a fonte de corpo.
function Format.NeedsFallbackFont(text: string): boolean
	return string.find(text, "\xC3[\x80-\xBF]") ~= nil
end

function Format.HasAccentedCapital(text: string): boolean
	return string.find(text, "\xC3[\x80-\x9E]") ~= nil
end

return table.freeze(Format)
