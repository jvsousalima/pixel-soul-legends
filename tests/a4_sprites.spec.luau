--!strict
--[[
	Testes do AssetRegistry + PixelGridFactory (Agente 4). Rodar: lune run tests/a4_sprites.spec.luau
]]

local AssetRegistry = require("../src/shared/Modules/AssetRegistry")
local PixelGridFactory = require("../src/shared/Modules/PixelGridFactory")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local AwakeningCatalog = require("../src/shared/Constants/AwakeningCatalog")
local PetCatalog = require("../src/shared/Constants/PetCatalog")
local EnemyCatalog = require("../src/shared/Constants/EnemyCatalog")

local passed = 0
local failed = 0

local function check(name: string, condition: boolean)
	if condition then
		passed += 1
	else
		failed += 1
		print("FALHOU: " .. name)
	end
end

type Grid = PixelGridFactory.PixelGrid

local function signature(grid: Grid): string
	return `{grid.Width}x{grid.Height}:` .. table.concat(grid.Cells, ",")
end

local function maskSignature(grid: Grid): string
	local parts: { string } = {}
	for _, color in grid.Cells do
		table.insert(parts, if color == "" then "0" else "1")
	end
	return table.concat(parts)
end

local function filled(grid: Grid): number
	local count = 0
	for _, color in grid.Cells do
		if color ~= "" then
			count += 1
		end
	end
	return count
end

local function validHex(color: string): boolean
	return color == "" or string.match(color, "^#%x%x%x%x%x%x$") ~= nil
end

local function gridIsValid(grid: Grid): boolean
	if #grid.Cells ~= grid.Width * grid.Height then
		return false
	end
	for _, color in grid.Cells do
		if not validHex(color) then
			return false
		end
	end
	return filled(grid) > 0
end

-- Os retângulos cobrem exatamente os pixels pintados, sem sobreposição.
local function mergeIsExact(grid: Grid): boolean
	local covered: { [number]: string } = {}
	for _, rect in PixelGridFactory.Merge(grid) do
		for dy = 0, rect.H - 1 do
			for dx = 0, rect.W - 1 do
				local index = (rect.Y + dy) * grid.Width + rect.X + dx + 1
				if covered[index] ~= nil or grid.Cells[index] ~= rect.Color then
					return false
				end
				covered[index] = rect.Color
			end
		end
	end
	for index, color in grid.Cells do
		if color ~= "" and covered[index] ~= color then
			return false
		end
	end
	return true
end

-- ---------------------------------------------------------------------
-- Templates e ids
-- ---------------------------------------------------------------------

local problems = PixelGridFactory.Audit()
for _, problem in problems do
	print("AUDIT: " .. problem)
end
check("templates com larguras corretas (Audit)", #problems == 0)

local function checkId(id: string): boolean
	return AssetRegistry.IsValidAssetId(id) and (id == "" or string.match(id, "^rbxassetid://%d+$") ~= nil)
end
for key, spec in AssetRegistry.Sprites do
	check("sprite id valido " .. key, checkId(spec.Image))
end
for key, spec in AssetRegistry.Portraits do
	check("retrato id valido " .. key, checkId(spec.Image))
end
for key, spec in AssetRegistry.Icons do
	check("icone id valido " .. key, checkId(spec.Image))
end
for key, spec in AssetRegistry.Sounds do
	check("som id valido " .. key, checkId(spec.Id))
	check(
		"som fallback nativo " .. key,
		spec.Fallback == "" or table.find(AssetRegistry.NativeSounds, spec.Fallback) ~= nil
	)
	check("som volume " .. key, spec.Volume > 0 and spec.Volume <= 1 and spec.Speed > 0 and spec.MaxVoices >= 1)
end
check("id falso rejeitado", not AssetRegistry.IsValidAssetId("rbxassetid://abc"))
check("id vazio aceito", AssetRegistry.IsValidAssetId(""))
check("path nao nativo rejeitado", not AssetRegistry.IsNativeSound("rbxasset://sounds/inventado.wav"))

local sfxExpected = {
	"UiClick",
	"UiOpen",
	"UiClose",
	"UiError",
	"Reward",
	"LevelUp",
	"SummonRoll",
	"SummonReveal",
	"SummonRare",
	"Hit",
	"Crit",
	"Heal",
	"Ultimate",
	"Telegraph",
	"Interrupt",
	"Death",
	"Victory",
	"Defeat",
	"Badge",
}
for _, key in sfxExpected do
	local spec = AssetRegistry.GetSound(key)
	check("SfxKey " .. key, spec ~= nil and AssetRegistry.ResolveSoundAsset(spec) ~= "")
end
for _, key in { "Lobby", "Battle", "Boss" } do
	local spec = AssetRegistry.GetSound(key)
	check("MusicKey " .. key .. " silencioso", spec ~= nil and AssetRegistry.ResolveSoundAsset(spec) == "")
end
check(
	"Crit soa diferente de Hit",
	(AssetRegistry.GetSound("Crit") :: any).Speed ~= (AssetRegistry.GetSound("Hit") :: any).Speed
)

-- ---------------------------------------------------------------------
-- Pivot: arte real, alias e fundos (docs/PIVOT_SHONEN.md)
-- ---------------------------------------------------------------------

local ID_FLAME = "rbxassetid://76991444117612"
local ID_THUNDER = "rbxassetid://106461062842845"
local ID_SPIRIT = "rbxassetid://80340113679329"
local ID_ECLIPSE = "rbxassetid://89139303623295"
local ID_BOSS = "rbxassetid://95798382488220"
local ID_MINION = "rbxassetid://86057440059717"
local ID_BRUTE = "rbxassetid://84335909004455"
local heroImages = { [ID_FLAME] = true, [ID_THUNDER] = true, [ID_SPIRIT] = true, [ID_ECLIPSE] = true }

local function spriteOf(key: string): AssetRegistry.ImageSpec
	return AssetRegistry.Sprites[key]
end

check("cinder_apprentice = flame", spriteOf("cinder_apprentice").Image == ID_FLAME)
check("lumen_cadet = thunder", spriteOf("lumen_cadet").Image == ID_THUNDER)
check("aurum_sentinel = spirit", spriteOf("aurum_sentinel").Image == ID_SPIRIT)
check("void_chronarch = eclipse", spriteOf("void_chronarch").Image == ID_ECLIPSE)
check("boss_slag_colossus = boss", spriteOf("boss_slag_colossus").Image == ID_BOSS)
check(
	"os 3 iniciais com sprites distintos",
	spriteOf("cinder_apprentice").Image ~= spriteOf("brine_guardian").Image
		and spriteOf("brine_guardian").Image ~= spriteOf("gear_sprout").Image
		and spriteOf("cinder_apprentice").Image ~= spriteOf("gear_sprout").Image
)
check("brine_guardian (Tank) = spirit", spriteOf("brine_guardian").Image == ID_SPIRIT)
check("gear_sprout (Support) = thunder", spriteOf("gear_sprout").Image == ID_THUNDER)

local exclusiveEclipse = 0
for _, id in HeroCatalog.Order do
	local def = HeroCatalog.ById[id]
	local spec = spriteOf(def.SpriteKey)
	check("heroi com sprite real " .. id, spec.Image ~= "" and heroImages[spec.Image] == true)
	if spec.Image == ID_ECLIPSE then
		exclusiveEclipse += 1
		check("eclipse so do void_chronarch", id == "void_chronarch")
	end
	local portrait = AssetRegistry.Portraits[def.SpriteKey]
	check(
		"retrato recortado " .. id,
		portrait.Image == spec.Image and portrait.FrameWidth > 0 and portrait.FrameHeight > 0
	)
	if id ~= "void_chronarch" and id ~= "cinder_apprentice" and id ~= "lumen_cadet" and id ~= "aurum_sentinel" then
		local expected = if def.Role == "Tank"
			then ID_SPIRIT
			elseif def.Role == "Support" then ID_THUNDER
			elseif def.Element == "Light" or def.Element == "Dark" then ID_THUNDER
			else ID_FLAME
		check("regra de papel/elemento " .. id, spec.Image == expected)
	end
end
check("sprite do eclipse exclusivo", exclusiveEclipse == 1)

for _, id in AwakeningCatalog.Order do
	local def = AwakeningCatalog.ById[id]
	local spec = spriteOf(def.SpriteKey)
	check(
		"despertado usa o sprite do heroi base " .. id,
		spec.Image == spriteOf(HeroCatalog.ById[def.HeroId].SpriteKey).Image
	)
	check("despertado com aura " .. id, spec.Aura == true)
	check("heroi base sem aura " .. id, spriteOf(def.HeroId).Aura ~= true)
end

for _, id in PetCatalog.Order do
	check("pet segue em Pixel Grid " .. id, spriteOf(PetCatalog.ById[id].SpriteKey).Image == "")
end

check(
	"chave minion com arte real",
	spriteOf(AssetRegistry.MinionKey).Image == ID_MINION and spriteOf(AssetRegistry.MinionKey).Faces == "Left"
)
check(
	"chave brute com arte real",
	spriteOf(AssetRegistry.BruteKey).Image == ID_BRUTE and spriteOf(AssetRegistry.BruteKey).Faces == "Left"
)
for _, id in EnemyCatalog.Order do
	local def = EnemyCatalog.ById[id]
	local spec = spriteOf(def.SpriteKey)
	if def.IsBoss then
		check("chefe usa a arte do chefe " .. id, spec.Image == ID_BOSS and spec.Faces == "Left")
		if id ~= "boss_slag_colossus" then
			-- O chefe com arte própria (Fire) fica na cor nativa; os demais ganham tinta do elemento.
			check(
				"chefe com tinta do elemento " .. id,
				spec.TintHex ~= nil and string.match(spec.TintHex, "^#%x%x%x%x%x%x$") ~= nil
			)
			check("chefe em escala cheia " .. id, spec.Scale == 1)
		end
	elseif string.sub(id, 1, 7) == "minion_" then
		check("minion usa a arte propria " .. id, spec.Image == ID_MINION and spec.Faces == "Left")
		check("minion com tinta suave do elemento " .. id, spec.TintHex ~= nil)
	elseif string.sub(id, 1, 6) == "brute_" then
		check(
			"brute usa a arte propria " .. id,
			spec.Image == ID_BRUTE and spec.Faces == "Left" and spec.TintHex ~= nil
		)
	elseif id == "training_dummy" then
		check("boneco de treino segue em Pixel Grid", spec.Image == "")
	end
end

local lantern = AssetRegistry.GetBackdrop("lantern_fortress")
local rivals = AssetRegistry.GetBackdrop("eclipse_rivals")
local slash = AssetRegistry.GetVfx("anime_slash")
check("fundo lantern_fortress", lantern ~= nil and lantern.Image == "rbxassetid://105891726422074")
check("banner eclipse_rivals", rivals ~= nil and rivals.Image == "rbxassetid://84920138723379")
check("vfx anime_slash", slash ~= nil and slash.Image == "rbxassetid://86715172416736")
for key, id in
	{
		fire_pillar = "rbxassetid://91863295028483",
		lightning_strike = "rbxassetid://109324116347517",
		eclipse_burst = "rbxassetid://75212527269656",
	}
do
	local vfx = AssetRegistry.GetVfx(key)
	check("vfx " .. key, vfx ~= nil and vfx.Image == id)
end
-- Heróis Secret pendentes de upload: stand-in com tinta do elemento; awakening = base + aura; sem id inventado.
for _, pending in
	{
		{ "saint_envoy", "#FFE8A0" },
		{ "shade_tamer", "#9CA2CC" },
	}
do
	local key = pending[1]
	local base = AssetRegistry.Sprites[key]
	local awakenedKey = AssetRegistry.SpriteKeyFor(key, true)
	local awakened = AssetRegistry.Sprites[key .. "_awakened"]
	check("chave pendente registrada " .. key, base ~= nil and awakened ~= nil)
	check("pendente usa stand-in com arte real " .. key, base ~= nil and heroImages[base.Image] == true)
	check(
		"pendente com tinta do elemento " .. key,
		base ~= nil and base.TintHex == pending[2] and base.Faces == "Right"
	)
	check(
		"pendente awakened com aura " .. key,
		awakened ~= nil and awakened.Aura == true and awakened.Image == base.Image
	)
	check("SpriteKeyFor despertado " .. key, awakenedKey == key .. "_awakened")
	check(
		"retrato do pendente " .. key,
		AssetRegistry.GetPortrait(key) ~= nil and AssetRegistry.GetPortrait(key .. "_awakened") ~= nil
	)
	local original = AssetRegistry.Sprites[key]
	check("nenhum id novo foi inventado " .. key, original ~= nil and checkId(original.Image))
end
local seenKeys: { [string]: boolean } = {}
for _, key in AssetRegistry.SpriteKeys do
	check("chave de sprite unica " .. key, not seenKeys[key])
	seenKeys[key] = true
end

check(
	"fundo desconhecido = nil",
	AssetRegistry.GetBackdrop("nao_existe") == nil and AssetRegistry.GetVfx("nao_existe") == nil
)
for key, spec in AssetRegistry.Backdrops do
	check("fundo id valido " .. key, checkId(spec.Image))
end
for key, spec in AssetRegistry.Vfx do
	check("vfx id valido " .. key, checkId(spec.Image))
end

-- ---------------------------------------------------------------------
-- Ícones
-- ---------------------------------------------------------------------

local requiredIcons = {
	"Gold",
	"BoundGems",
	"PremiumGems",
	"MarketShards",
	"Fire",
	"Water",
	"Nature",
	"Light",
	"Dark",
	"Tank",
	"DPS",
	"Support",
	"Burn",
	"Poison",
	"Freeze",
	"Stun",
	"Silence",
	"Shield",
	"Regen",
	"AttackUp",
	"AttackDown",
	"DefenseUp",
	"DefenseDown",
	"SpeedUp",
	"Interrupt",
	"Star",
	"Lock",
	"Check",
	"Close",
	"Play",
	"Auto",
	"Settings",
	"Gift",
	"Trophy",
	"Book",
	"Shop",
	"Sword",
	"Summon",
	"Forge",
	"Crown",
	"Speed",
	"Sound",
	"Retreat",
	"Pet",
	"Question",
	"Arrow",
}
local iconSignatures: { [string]: string } = {}
for _, key in requiredIcons do
	check("icone existe " .. key, table.find(AssetRegistry.IconKeys, key) ~= nil and PixelGridFactory.HasIcon(key))
end
for _, key in AssetRegistry.IconKeys do
	check("icone desenhado " .. key, PixelGridFactory.HasIcon(key))
	local grid = PixelGridFactory.BuildIcon(key)
	check("icone valido " .. key, gridIsValid(grid) and grid.Width == 12 and grid.Height == 12 and mergeIsExact(grid))
	local sig = signature(grid)
	check("icone unico " .. key, iconSignatures[sig] == nil)
	iconSignatures[sig] = key
end
check(
	"icone desconhecido vira ?",
	signature(PixelGridFactory.BuildIcon("NaoExiste")) == signature(PixelGridFactory.BuildIcon("Question"))
)

-- ---------------------------------------------------------------------
-- Unidades: validade, determinismo, orçamento de retângulos, unicidade
-- ---------------------------------------------------------------------

local function checkUnit(group: string, id: string, size: number, budget: number)
	local grid = PixelGridFactory.BuildUnit(id, nil)
	local again = PixelGridFactory.BuildUnit(id, nil)
	check(`{group} {id} valido`, gridIsValid(grid) and grid.Width == size and grid.Height == size)
	check(`{group} {id} deterministico`, signature(grid) == signature(again))
	local rects = #PixelGridFactory.Merge(grid)
	check(`{group} {id} orcamento ({rects} <= {budget})`, rects <= budget)
	check(`{group} {id} merge exato`, mergeIsExact(grid))
	check(`{group} {id} silhueta`, filled(PixelGridFactory.BuildUnit(id, { Silhouette = true })) == filled(grid))
end

local heroSignatures: { [string]: string } = {}
local roleMasks: { [string]: { [string]: boolean } } = {}
for _, id in HeroCatalog.Order do
	local def = HeroCatalog.ById[id]
	checkUnit("heroi", id, 12, 48)
	local grid = PixelGridFactory.BuildUnit(id, nil)
	local sig = signature(grid)
	check("heroi unico " .. id, heroSignatures[sig] == nil)
	heroSignatures[sig] = id
	roleMasks[def.Role] = roleMasks[def.Role] or {}
	roleMasks[def.Role][maskSignature(grid)] = true
	check(
		"heroi tem espelho (inimigo olha p/ esquerda) " .. id,
		signature(PixelGridFactory.BuildUnit(id, { Facing = "Left" })) ~= sig
	)
end
check(
	"papeis com silhuetas proprias",
	next(roleMasks.Tank) ~= nil and next(roleMasks.DPS) ~= nil and next(roleMasks.Support) ~= nil
)
for maskTank in roleMasks.Tank do
	check(
		"silhueta Tanque difere de DPS/Suporte",
		roleMasks.DPS[maskTank] == nil and roleMasks.Support[maskTank] == nil
	)
end

for _, id in AwakeningCatalog.Order do
	checkUnit("despertado", id, 12, 64)
	local def = AwakeningCatalog.ById[id]
	check(
		"despertado difere do base " .. id,
		signature(PixelGridFactory.BuildUnit(id, nil)) ~= signature(PixelGridFactory.BuildUnit(def.HeroId, nil))
	)
	local viaOption = PixelGridFactory.BuildUnit(def.HeroId, { Awakened = true })
	check(
		"Awakened pela opcao = pela chave " .. id,
		signature(viaOption) == signature(PixelGridFactory.BuildUnit(id, nil))
	)
end

local petSignatures: { [string]: boolean } = {}
for _, id in PetCatalog.Order do
	checkUnit("pet", id, 8, 30)
	local sig = signature(PixelGridFactory.BuildUnit(id, nil))
	check("pet unico " .. id, not petSignatures[sig])
	petSignatures[sig] = true
	check("pet shiny difere " .. id, signature(PixelGridFactory.BuildUnit(id, { Shiny = true })) ~= sig)
end

local bossSignatures: { [string]: boolean } = {}
local enemySignatures: { [string]: boolean } = {}
local bossCount = 0
for _, id in EnemyCatalog.Order do
	local def = EnemyCatalog.ById[id]
	local grid = PixelGridFactory.BuildUnit(id, nil)
	if def.IsBoss then
		bossCount += 1
		checkUnit("chefe", id, 16, 80)
		check("chefe unico " .. id, not bossSignatures[signature(grid)])
		bossSignatures[signature(grid)] = true
	else
		checkUnit("inimigo", id, 12, 60)
		check("inimigo unico " .. id, not enemySignatures[signature(grid)])
		enemySignatures[signature(grid)] = true
	end
end
check("10 chefes", bossCount == 10)

local sampleHero = PixelGridFactory.BuildUnit("solar_smith", nil)
local sampleMinion = PixelGridFactory.BuildUnit("minion_fire", nil)
local sampleBrute = PixelGridFactory.BuildUnit("brute_fire", nil)
check("minion difere de brute", maskSignature(sampleMinion) ~= maskSignature(sampleBrute))
check("minion difere de heroi", maskSignature(sampleMinion) ~= maskSignature(sampleHero))

-- Retratos e desconhecidos
for _, id in HeroCatalog.Order do
	local portrait = PixelGridFactory.BuildPortrait(id, nil)
	check("retrato valido " .. id, gridIsValid(portrait) and portrait.Width == portrait.Height)
end
local unknown = PixelGridFactory.BuildUnit("id_que_nao_existe", nil)
check(
	"desconhecido vira ?",
	signature(unknown) == signature(PixelGridFactory.BuildUnit("id_que_nao_existe", nil)) and gridIsValid(unknown)
)

print(`a4_sprites: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes falharam")
end
