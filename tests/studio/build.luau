--!strict
--[[
	Gera build/PixelSoulLegends_LiveTest.rbxl: o jogo real + o harness de teste ao vivo.
	Rodar com: lune run tests/studio/build.luau

	O ProductId do Starter Pack ainda é 0 (não criado no Creator Hub), então SÓ a cópia de teste recebe um
	id fictício para exercitar o ProcessReceipt. O código-fonte do jogo não é alterado.
]]

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local OUTPUT = "build/PixelSoulLegends_LiveTest.rbxl"
local FAKE_STARTER_PACK_ID = 900000001

if not fs.isDir("build") then
	fs.writeDir("build")
end
local result = process.exec("rojo", { "build", "tests/studio/studio.project.json", "-o", OUTPUT })
if not result.ok then
	error("rojo build falhou:\n" .. result.stderr)
end

local place = roblox.deserializePlace(fs.readFile(OUTPUT))
local shared = place:GetService("ReplicatedStorage"):FindFirstChild("Shared")
local catalog = shared:FindFirstChild("Constants"):FindFirstChild("MonetizationCatalog")
local source: string = catalog.Source
local original = 'Key = "starter_pack",\n\t\tProductId = 0,'
if string.find(source, original, 1, true) == nil then
	error("MonetizationCatalog mudou de formato: ajuste tests/studio/build.luau")
end
local patched = string.gsub(
	source,
	'Key = "starter_pack",\n\t\tProductId = 0,',
	`Key = "starter_pack",\n\t\tProductId = {FAKE_STARTER_PACK_ID},`
)
catalog.Source = patched
fs.writeFile(OUTPUT, roblox.serializePlace(place))
print("OK: " .. OUTPUT)
