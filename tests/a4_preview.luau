--!strict
--[[
	Exporta todos os grids procedurais para build/a4_preview.json (lido por tests/a4_contact_sheet.py,
	que gera a folha de contato PNG). Rodar: lune run tests/a4_preview.luau
]]

local fs = require("@lune/fs")
local serde = require("@lune/serde")

local PixelGridFactory = require("../src/shared/Modules/PixelGridFactory")
local AssetRegistry = require("../src/shared/Modules/AssetRegistry")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local AwakeningCatalog = require("../src/shared/Constants/AwakeningCatalog")
local PetCatalog = require("../src/shared/Constants/PetCatalog")
local EnemyCatalog = require("../src/shared/Constants/EnemyCatalog")

type Entry = { Group: string, Name: string, Width: number, Height: number, Cells: { string }, Rects: number }

local entries: { Entry } = {}

local function add(group: string, name: string, grid: PixelGridFactory.PixelGrid)
	table.insert(entries, {
		Group = group,
		Name = name,
		Width = grid.Width,
		Height = grid.Height,
		Cells = grid.Cells,
		Rects = #PixelGridFactory.Merge(grid),
	})
end

for _, id in HeroCatalog.Order do
	add("hero", id, PixelGridFactory.BuildUnit(id, nil))
end
for _, id in AwakeningCatalog.Order do
	add("awakened", id, PixelGridFactory.BuildUnit(id, nil))
end
for _, id in HeroCatalog.Order do
	add("portrait", id, PixelGridFactory.BuildPortrait(id, nil))
end
for _, id in PetCatalog.Order do
	add("pet", id, PixelGridFactory.BuildUnit(id, nil))
end
for _, id in PetCatalog.Order do
	add("pet_shiny", id, PixelGridFactory.BuildUnit(id, { Shiny = true }))
end
for _, id in EnemyCatalog.Order do
	local def = EnemyCatalog.ById[id]
	add(if def.IsBoss then "boss" else "enemy", id, PixelGridFactory.BuildUnit(id, nil))
end
add("silhouette", "solar_smith", PixelGridFactory.BuildUnit("solar_smith", { Silhouette = true }))
add("silhouette", "boss_slag_colossus", PixelGridFactory.BuildUnit("boss_slag_colossus", { Silhouette = true }))
for _, key in AssetRegistry.IconKeys do
	add("icon", key, PixelGridFactory.BuildIcon(key))
end

fs.writeFile("build/a4_preview.json", serde.encode("json", entries))
print(`OK: {#entries} grids em build/a4_preview.json`)
