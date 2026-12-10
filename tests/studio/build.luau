--!strict
--[[
	Gera os places de teste (o jogo real + o harness do servidor "PSLLiveTest"):
	  lune run tests/studio/build.luau       -> build/PixelSoulLegends_LiveTest.rbxl
	      roteiro automático do backend; SEM o cliente real, para os dois não disputarem os Remotes.
	  lune run tests/studio/build.luau play  -> build/PixelSoulLegends_Play.rbxl
	      o jogo completo (mundo + UI), para jogar e testar à mão.

	O ProductId do Starter Pack ainda é 0 (não criado no Creator Hub), então SÓ a cópia de teste recebe um
	id fictício para exercitar o ProcessReceipt. O código-fonte do jogo não é alterado.
]]

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local isPlay = process.args[1] == "play"
local PROJECT = if isPlay then "tests/studio/play.project.json" else "tests/studio/studio.project.json"
local OUTPUT = if isPlay then "build/PixelSoulLegends_Play.rbxl" else "build/PixelSoulLegends_LiveTest.rbxl"
local FAKE_STARTER_PACK_ID = 900000001

if not fs.isDir("build") then
	fs.writeDir("build")
end
local result = process.exec("rojo", { "build", PROJECT, "-o", OUTPUT })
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
