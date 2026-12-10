--!strict
--[[
	AssetRegistry.luau — Centraliza TODOS os ids de imagem e som (Agente 4).

	Regra de ouro: nunca inventar `rbxassetid://`. Tudo começa vazio ("") e o cliente cai no fallback:
	- imagens: gerador procedural em Pixel Grid (PixelGridFactory + SpriteRenderer);
	- sons: arquivo nativo da engine (campo Fallback, só a lista NATIVE_SOUNDS) ou silêncio.
	Para publicar arte real, basta preencher uma entrada nas tabelas *_OVERRIDES abaixo.

	Pivot Anime Shonen: sprites reais (docs/PIVOT_SHONEN.md). Heróis/inimigos sem arte própria recebem ALIAS
	(stand-in por papel/elemento, chefes = chefe com tinta do elemento, minions/brutes provisórios). Pets seguem em
	Pixel Grid. Os campos opcionais de ImageSpec (TintHex, Scale, Faces, Aura, RectX/RectY) descrevem o alias.

	Módulo puro: sem Instances, requer apenas catálogos.
]]

local HeroCatalog = require("../Constants/HeroCatalog")
local AwakeningCatalog = require("../Constants/AwakeningCatalog")
local PetCatalog = require("../Constants/PetCatalog")
local EnemyCatalog = require("../Constants/EnemyCatalog")

export type ImageSpec = {
	Image: string, -- "" ou rbxassetid://<n>
	-- Sprite sheet horizontal (frames lado a lado). FrameCount 1 = imagem estática.
	FrameCount: number,
	FrameWidth: number, -- px de um quadro
	FrameHeight: number,
	FPS: number,
	-- Opcionais (alias/stand-in e recortes). Ausentes = comportamento padrão.
	TintHex: string?, -- tinta base (ImageColor3), ex. "#8A5048"
	Scale: number?, -- escala do desenho dentro do quadrado (ancorada nos pés), padrão 1
	Faces: ("Right" | "Left")?, -- lado para onde a arte olha; o renderer espelha se o pedido for o oposto
	Aura: boolean?, -- awakening: halo dourado atrás do sprite
	RectX: number?, -- recorte (px) para retratos; só vale com FrameWidth/FrameHeight > 0
	RectY: number?,
}

-- Entrada parcial aceita nos *_OVERRIDES (o resto recebe padrão).
export type ImageOverride = {
	Image: string,
	FrameCount: number?,
	FrameWidth: number?,
	FrameHeight: number?,
	FPS: number?,
	TintHex: string?,
	Scale: number?,
	Faces: ("Right" | "Left")?,
	Aura: boolean?,
	RectX: number?,
	RectY: number?,
}

export type SoundSpec = {
	Id: string, -- id final ("" = ainda não enviado); tem prioridade sobre Fallback
	Fallback: string, -- caminho rbxasset:// nativo ou ""
	Volume: number, -- 0..1 antes do volume de Settings
	Speed: number, -- PlaybackSpeed base
	MaxVoices: number, -- vozes simultâneas no pool
	Looped: boolean,
}

export type SoundOverride = {
	Id: string?,
	Fallback: string?,
	Volume: number?,
	Speed: number?,
	MaxVoices: number?,
}

-- =====================================================================
-- Onde colar os ids reais (formato: "rbxassetid://123456")
-- =====================================================================

-- Chave = SpriteKey do catálogo (herói, "<herói>_awakened", pet, inimigo, chefe, training_dummy).
local ID_HERO_FLAME = "rbxassetid://76991444117612"
local ID_HERO_THUNDER = "rbxassetid://106461062842845"
local ID_HERO_SPIRIT = "rbxassetid://80340113679329"
local ID_HERO_ECLIPSE = "rbxassetid://89139303623295"
local ID_BOSS_ONI = "rbxassetid://95798382488220"
local ID_BG_LANTERN = "rbxassetid://105891726422074"
local ID_BANNER_ECLIPSE = "rbxassetid://84920138723379"
local ID_VFX_SLASH = "rbxassetid://86715172416736"
local ID_VFX_FIRE_PILLAR = "rbxassetid://91863295028483"
local ID_VFX_LIGHTNING = "rbxassetid://109324116347517"
local ID_VFX_ECLIPSE_BURST = "rbxassetid://75212527269656"
local ID_MINION_SHADOW = "rbxassetid://86057440059717"
local ID_MINION_ONI = "rbxassetid://84335909004455"

local SPRITE_OVERRIDES: { [string]: ImageOverride } = {
	cinder_apprentice = { Image = ID_HERO_FLAME, Faces = "Right" }, -- Blaze Snap
	lumen_cadet = { Image = ID_HERO_THUNDER, Faces = "Right" }, -- Volt Ronin
	aurum_sentinel = { Image = ID_HERO_SPIRIT, Faces = "Right" }, -- Aura Paladin
	void_chronarch = { Image = ID_HERO_ECLIPSE, Faces = "Right" }, -- Abyss Blade (exclusivo)
	boss_slag_colossus = { Image = ID_BOSS_ONI, Faces = "Left" }, -- Crimson Shogun
	minion_shadow_rogue = { Image = ID_MINION_SHADOW, Faces = "Left" }, -- coluna Minion
	minion_cursed_oni = { Image = ID_MINION_ONI, Faces = "Left" }, -- coluna Brute
	-- PENDENTE de upload pelo usuário (Asset Manager): colar o id em Image e o stand-in some sozinho.
	-- Arquivos: assets/processed/hero_saint_jojo*.png e hero_megumi_mahoraga*.png (ver docs/PIVOT_SHONEN.md).
	saint_envoy = { Image = "", Faces = "Right" },
	saint_envoy_awakened = { Image = "", Faces = "Right" },
	shade_tamer = { Image = "", Faces = "Right" },
	shade_tamer_awakened = { Image = "", Faces = "Right" },
}
local PORTRAIT_OVERRIDES: { [string]: ImageOverride } = {}
-- Fundos de tela cheia e banners (chaves em AssetRegistry.Backdrops).
local BACKDROP_OVERRIDES: { [string]: ImageOverride } = {
	lantern_fortress = { Image = ID_BG_LANTERN }, -- palco 1440x810
	eclipse_rivals = { Image = ID_BANNER_ECLIPSE }, -- banner do Summon 1440x810
}
-- Efeitos de golpe (chaves em AssetRegistry.Vfx).
local VFX_OVERRIDES: { [string]: ImageOverride } = {
	anime_slash = { Image = ID_VFX_SLASH }, -- arco azul, curva aberta para a esquerda
	fire_pillar = { Image = ID_VFX_FIRE_PILLAR }, -- coluna de fogo vertical (384x384)
	lightning_strike = { Image = ID_VFX_LIGHTNING }, -- raio descendo da esquerda para o chão com explosão
	eclipse_burst = { Image = ID_VFX_ECLIPSE_BURST }, -- esfera escura com dois cortes vermelhos em X
}
-- Chave = IconKey (AssetRegistry.IconKeys).
local ICON_OVERRIDES: { [string]: ImageOverride } = {}
local SOUND_OVERRIDES: { [string]: SoundOverride } = {}

-- Sons nativos confirmados no cliente Roblox (não são uploads). Nada fora desta lista.
local NATIVE_SOUNDS: { string } = {
	"rbxasset://sounds/electronicpingshort.wav",
	"rbxasset://sounds/swordslash.wav",
	"rbxasset://sounds/swordlunge.wav",
	"rbxasset://sounds/unsheath.wav",
	"rbxasset://sounds/snap.mp3",
	"rbxasset://sounds/button.wav",
	"rbxasset://sounds/switch.wav",
	"rbxasset://sounds/clickfast.wav",
	"rbxasset://sounds/victory.wav",
	"rbxasset://sounds/bass.wav",
	"rbxasset://sounds/hit.wav",
	"rbxasset://sounds/splat.wav",
	"rbxasset://sounds/Kerplunk.wav",
}

local ICON_KEYS: { string } = {
	-- moedas
	"Gold",
	"BoundGems",
	"PremiumGems",
	"MarketShards",
	-- elementos
	"Fire",
	"Water",
	"Nature",
	"Light",
	"Dark",
	-- papéis
	"Tank",
	"DPS",
	"Support",
	-- status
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
	-- UI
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
	"Heart",
	"Exclaim",
}

local SFX_KEYS: { string } = {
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

local MUSIC_KEYS: { string } = { "Lobby", "Battle", "Boss" }

-- Padrão por SFX: arquivo nativo + velocidade/volume que diferenciam sons que reusam o mesmo arquivo.
local SFX_DEFAULTS: { [string]: SoundOverride } = {
	UiClick = { Fallback = "rbxasset://sounds/clickfast.wav", Volume = 0.5, Speed = 1.0, MaxVoices = 3 },
	UiOpen = { Fallback = "rbxasset://sounds/switch.wav", Volume = 0.5, Speed = 1.25, MaxVoices = 2 },
	UiClose = { Fallback = "rbxasset://sounds/switch.wav", Volume = 0.45, Speed = 0.8, MaxVoices = 2 },
	UiError = { Fallback = "rbxasset://sounds/bass.wav", Volume = 0.45, Speed = 1.6, MaxVoices = 2 },
	Reward = { Fallback = "rbxasset://sounds/electronicpingshort.wav", Volume = 0.6, Speed = 1.0, MaxVoices = 3 },
	LevelUp = { Fallback = "rbxasset://sounds/electronicpingshort.wav", Volume = 0.65, Speed = 1.5, MaxVoices = 2 },
	SummonRoll = { Fallback = "rbxasset://sounds/unsheath.wav", Volume = 0.55, Speed = 1.0, MaxVoices = 2 },
	SummonReveal = { Fallback = "rbxasset://sounds/electronicpingshort.wav", Volume = 0.6, Speed = 0.8, MaxVoices = 2 },
	SummonRare = { Fallback = "rbxasset://sounds/victory.wav", Volume = 0.55, Speed = 1.3, MaxVoices = 2 },
	Hit = { Fallback = "rbxasset://sounds/hit.wav", Volume = 0.5, Speed = 1.0, MaxVoices = 4 },
	Crit = { Fallback = "rbxasset://sounds/swordslash.wav", Volume = 0.7, Speed = 1.3, MaxVoices = 3 },
	Heal = { Fallback = "rbxasset://sounds/electronicpingshort.wav", Volume = 0.45, Speed = 1.25, MaxVoices = 3 },
	Ultimate = { Fallback = "rbxasset://sounds/swordlunge.wav", Volume = 0.75, Speed = 0.8, MaxVoices = 2 },
	Telegraph = { Fallback = "rbxasset://sounds/bass.wav", Volume = 0.8, Speed = 0.7, MaxVoices = 1 },
	Interrupt = { Fallback = "rbxasset://sounds/snap.mp3", Volume = 0.9, Speed = 0.8, MaxVoices = 1 },
	Death = { Fallback = "rbxasset://sounds/splat.wav", Volume = 0.55, Speed = 0.8, MaxVoices = 3 },
	Victory = { Fallback = "rbxasset://sounds/victory.wav", Volume = 0.7, Speed = 1.0, MaxVoices = 1 },
	Defeat = { Fallback = "rbxasset://sounds/Kerplunk.wav", Volume = 0.7, Speed = 0.6, MaxVoices = 1 },
	Badge = { Fallback = "rbxasset://sounds/electronicpingshort.wav", Volume = 0.7, Speed = 1.2, MaxVoices = 2 },
}

-- =====================================================================
-- Construção das tabelas
-- =====================================================================

local function isValidAssetId(id: string): boolean
	return id == "" or string.match(id, "^rbxassetid://%d+$") ~= nil
end

local function isNativeSound(path: string): boolean
	return path == "" or table.find(NATIVE_SOUNDS, path) ~= nil
end

local function makeImage(override: ImageOverride?): ImageSpec
	local spec: ImageSpec = { Image = "", FrameCount = 1, FrameWidth = 0, FrameHeight = 0, FPS = 8 }
	if override ~= nil and isValidAssetId(override.Image) then
		spec.Image = override.Image
		spec.FrameCount = math.max(1, math.floor(override.FrameCount or 1))
		spec.FrameWidth = override.FrameWidth or 0
		spec.FrameHeight = override.FrameHeight or 0
		spec.FPS = override.FPS or 8
		spec.TintHex = override.TintHex
		spec.Scale = override.Scale
		spec.Faces = override.Faces
		spec.Aura = override.Aura
		spec.RectX = override.RectX
		spec.RectY = override.RectY
	end
	if override ~= nil and override.Faces ~= nil then
		spec.Faces = override.Faces
	end
	return spec
end

local function cloneSpec(spec: ImageSpec): ImageSpec
	return table.clone(spec)
end

local function makeSound(key: string, looped: boolean): SoundSpec
	local default = SFX_DEFAULTS[key]
	local override = SOUND_OVERRIDES[key]
	local id = ""
	if override ~= nil and override.Id ~= nil and isValidAssetId(override.Id) then
		id = override.Id
	end
	local fallback = ""
	if default ~= nil and default.Fallback ~= nil and isNativeSound(default.Fallback) then
		fallback = default.Fallback
	end
	if override ~= nil and override.Fallback ~= nil and isNativeSound(override.Fallback) then
		fallback = override.Fallback
	end
	return {
		Id = id,
		Fallback = if looped then "" else fallback,
		Volume = (override and override.Volume) or (default and default.Volume) or 0.6,
		Speed = (override and override.Speed) or (default and default.Speed) or 1,
		MaxVoices = (override and override.MaxVoices) or (default and default.MaxVoices) or 2,
		Looped = looped,
	}
end

local spriteKeys: { string } = {}
local sprites: { [string]: ImageSpec } = {}
local portraits: { [string]: ImageSpec } = {}
local icons: { [string]: ImageSpec } = {}
local sounds: { [string]: SoundSpec } = {}

local KEY_FLAME = "cinder_apprentice"
local KEY_THUNDER = "lumen_cadet"
local KEY_SPIRIT = "aurum_sentinel"
local KEY_BOSS = "boss_slag_colossus"
local MINION_KEY = "minion_shadow_rogue"
local BRUTE_KEY = "minion_cursed_oni"

local function registerSprite(key: string)
	if sprites[key] == nil then
		table.insert(spriteKeys, key)
		sprites[key] = makeImage(SPRITE_OVERRIDES[key])
		portraits[key] = makeImage(PORTRAIT_OVERRIDES[key])
	end
end

for _, id in HeroCatalog.Order do
	registerSprite(HeroCatalog.ById[id].SpriteKey)
end
for _, id in AwakeningCatalog.Order do
	registerSprite(AwakeningCatalog.ById[id].SpriteKey)
end
for _, id in PetCatalog.Order do
	registerSprite(PetCatalog.ById[id].SpriteKey)
end
for _, id in EnemyCatalog.Order do
	registerSprite(EnemyCatalog.ById[id].SpriteKey)
end
-- Chaves reservadas para a arte futura de minions/brutes (vazias até o usuário enviar).
registerSprite(MINION_KEY)
registerSprite(BRUTE_KEY)

-- Heróis Secret ainda sem arte no Roblox (o usuário envia pelo Asset Manager e cola o id em SPRITE_OVERRIDES).
-- Element/Role só valem enquanto o HeroCatalog não tiver o herói; com o herói no catálogo, vale o do catálogo.
type PendingHero = { Key: string, AwakenedKey: string, Element: string, Role: string }
local PENDING_HEROES: { PendingHero } = {
	{ Key = "saint_envoy", AwakenedKey = "saint_envoy_awakened", Element = "Light", Role = "DPS" },
	{ Key = "shade_tamer", AwakenedKey = "shade_tamer_awakened", Element = "Dark", Role = "DPS" },
}
for _, pending in PENDING_HEROES do
	registerSprite(pending.Key)
	registerSprite(pending.AwakenedKey)
end

-- ---------------------------------------------------------------------
-- Alias (stand-ins) — docs/PIVOT_SHONEN.md seção 2
-- ---------------------------------------------------------------------

-- Regra de papel/elemento (os 3 heróis iniciais já ficam distintos): Tank -> spirit, Support -> thunder,
-- DPS -> flame (Fire/Water/Nature) ou thunder (Light/Dark).
local function heroStandInKey(role: string, element: string): string
	if role == "Tank" then
		return KEY_SPIRIT
	elseif role == "Support" then
		return KEY_THUNDER
	end
	if element == "Light" or element == "Dark" then
		return KEY_THUNDER
	end
	return KEY_FLAME
end

-- Minion provisório: herói espelhado com tinta sombria do elemento.
local MINION_STANDIN_KEY: { [string]: string } = {
	Fire = KEY_FLAME,
	Water = KEY_SPIRIT,
	Nature = KEY_THUNDER,
	Light = KEY_THUNDER,
	Dark = KEY_FLAME,
}
local MINION_DARK_TINT: { [string]: string } = {
	Fire = "#9A5A50",
	Water = "#506C98",
	Nature = "#52805A",
	Light = "#9C8F5E",
	Dark = "#4B4D6A",
}
-- Tinta suave para chefes/brutes por elemento (Fire fica na cor nativa da arte).
local ELEMENT_SOFT_TINT: { [string]: string } = {
	Fire = "#FFFFFF",
	Water = "#9CC8FF",
	Nature = "#A8E4A0",
	Light = "#FFE8A0",
	Dark = "#9CA2CC",
}
local PORTRAIT_RECT = { X = 52, Y = 6, Size = 272 } -- busto do sprite 384x384

local function portraitOf(base: ImageSpec): ImageSpec
	local spec = cloneSpec(base)
	spec.FrameWidth = PORTRAIT_RECT.Size
	spec.FrameHeight = PORTRAIT_RECT.Size
	spec.RectX = PORTRAIT_RECT.X
	spec.RectY = PORTRAIT_RECT.Y
	spec.Scale = nil
	return spec
end

local function setAlias(key: string, spec: ImageSpec, withPortrait: boolean)
	sprites[key] = spec
	if withPortrait and portraits[key] ~= nil and portraits[key].Image == "" then
		portraits[key] = portraitOf(spec)
	end
end

local function applyAliases()
	-- Heróis Secret pendentes de arte: stand-in do papel com tinta suave do elemento (Light/Dark); o awakening
	-- soma a aura dourada. Com id real em SPRITE_OVERRIDES, a arte própria tem prioridade.
	for _, pending in PENDING_HEROES do
		local catalogHero = HeroCatalog.ById[pending.Key]
		local element = if catalogHero ~= nil then catalogHero.Element else pending.Element
		local role = if catalogHero ~= nil then catalogHero.Role else pending.Role
		if sprites[pending.Key].Image == "" then
			local spec = cloneSpec(sprites[heroStandInKey(role, element)])
			spec.TintHex = ELEMENT_SOFT_TINT[element]
			setAlias(pending.Key, spec, true)
		elseif portraits[pending.Key].Image == "" then
			portraits[pending.Key] = portraitOf(sprites[pending.Key])
		end
		if sprites[pending.AwakenedKey].Image == "" then
			local spec = cloneSpec(sprites[pending.Key])
			spec.Aura = true
			sprites[pending.AwakenedKey] = spec
			portraits[pending.AwakenedKey] = portraitOf(spec)
		end
	end
	-- Heróis
	for _, id in HeroCatalog.Order do
		local def = HeroCatalog.ById[id]
		local key = def.SpriteKey
		if sprites[key].Image == "" then
			local base = sprites[heroStandInKey(def.Role, def.Element)]
			setAlias(key, cloneSpec(base), true)
		elseif portraits[key].Image == "" then
			portraits[key] = portraitOf(sprites[key])
		end
	end
	-- Awakening = sprite do herói base + aura dourada
	for _, id in AwakeningCatalog.Order do
		local def = AwakeningCatalog.ById[id]
		local baseHero = HeroCatalog.ById[def.HeroId]
		local ownArt = SPRITE_OVERRIDES[def.SpriteKey]
		if ownArt == nil or ownArt.Image == "" then
			local spec = cloneSpec(sprites[baseHero.SpriteKey])
			spec.Aura = true
			sprites[def.SpriteKey] = spec
			portraits[def.SpriteKey] = portraitOf(spec)
		elseif portraits[def.SpriteKey].Image == "" then
			portraits[def.SpriteKey] = portraitOf(sprites[def.SpriteKey])
		end
	end
	-- Inimigos
	local minionArt = sprites[MINION_KEY]
	local bruteArt = sprites[BRUTE_KEY]
	local bossArt = sprites[KEY_BOSS]
	for _, id in EnemyCatalog.Order do
		local def = EnemyCatalog.ById[id]
		local key = def.SpriteKey
		if def.IsBoss then
			if sprites[key].Image == "" then
				local spec = cloneSpec(bossArt)
				spec.TintHex = ELEMENT_SOFT_TINT[def.Element]
				spec.Scale = 1
				spec.Faces = "Left"
				setAlias(key, spec, false)
			end
		elseif string.sub(id, 1, 7) == "minion_" then
			local spec: ImageSpec
			if minionArt.Image ~= "" then
				spec = cloneSpec(minionArt)
				spec.TintHex = ELEMENT_SOFT_TINT[def.Element]
			else
				spec = cloneSpec(sprites[MINION_STANDIN_KEY[def.Element] or KEY_FLAME])
				spec.TintHex = MINION_DARK_TINT[def.Element]
				spec.Scale = 0.9
				spec.Faces = "Right" -- a arte olha para a direita; o renderer espelha para o inimigo
			end
			setAlias(key, spec, true)
		elseif string.sub(id, 1, 6) == "brute_" then
			local spec: ImageSpec
			if bruteArt.Image ~= "" then
				spec = cloneSpec(bruteArt)
				spec.TintHex = ELEMENT_SOFT_TINT[def.Element]
			else
				spec = cloneSpec(bossArt)
				spec.TintHex = ELEMENT_SOFT_TINT[def.Element]
				spec.Scale = 0.75
				spec.Faces = "Left"
			end
			setAlias(key, spec, false)
		end
	end
end
applyAliases()

local backdrops: { [string]: ImageSpec } = {}
for key, override in BACKDROP_OVERRIDES do
	backdrops[key] = makeImage(override)
end
local vfx: { [string]: ImageSpec } = {}
for key, override in VFX_OVERRIDES do
	vfx[key] = makeImage(override)
end

for _, key in ICON_KEYS do
	icons[key] = makeImage(ICON_OVERRIDES[key])
end
for _, key in SFX_KEYS do
	sounds[key] = makeSound(key, false)
end
for _, key in MUSIC_KEYS do
	sounds[key] = makeSound(key, true)
end

local AssetRegistry = {}

AssetRegistry.IconKeys = table.freeze(table.clone(ICON_KEYS))
AssetRegistry.SfxKeys = table.freeze(table.clone(SFX_KEYS))
AssetRegistry.MusicKeys = table.freeze(table.clone(MUSIC_KEYS))
AssetRegistry.SpriteKeys = table.freeze(spriteKeys)
AssetRegistry.NativeSounds = table.freeze(table.clone(NATIVE_SOUNDS))
AssetRegistry.Sprites = sprites :: { [string]: ImageSpec }
AssetRegistry.Portraits = portraits :: { [string]: ImageSpec }
AssetRegistry.Icons = icons :: { [string]: ImageSpec }
AssetRegistry.Backdrops = backdrops :: { [string]: ImageSpec }
AssetRegistry.Vfx = vfx :: { [string]: ImageSpec }
AssetRegistry.MinionKey = MINION_KEY
AssetRegistry.BruteKey = BRUTE_KEY
AssetRegistry.Sounds = sounds :: { [string]: SoundSpec }

function AssetRegistry.IsValidAssetId(id: string): boolean
	return isValidAssetId(id)
end

function AssetRegistry.IsNativeSound(path: string): boolean
	return isNativeSound(path)
end

-- Chave do sprite de um def (aplica o Awakening quando existe sprite despertado).
function AssetRegistry.SpriteKeyFor(defId: string, awakened: boolean): string
	if awakened then
		local awakenedKey = defId .. "_awakened"
		if sprites[awakenedKey] ~= nil then
			return awakenedKey
		end
	end
	return defId
end

-- Retornam nil quando não há id real (o chamador usa o fallback procedural).
function AssetRegistry.GetSprite(key: string): ImageSpec?
	local spec = sprites[key]
	if spec ~= nil and spec.Image ~= "" then
		return spec
	end
	return nil
end

function AssetRegistry.GetPortrait(key: string): ImageSpec?
	local spec = portraits[key]
	if spec ~= nil and spec.Image ~= "" then
		return spec
	end
	return nil
end

function AssetRegistry.GetIcon(key: string): ImageSpec?
	local spec = icons[key]
	if spec ~= nil and spec.Image ~= "" then
		return spec
	end
	return nil
end

-- Fundo de tela cheia/banner. Image == "" => o chamador usa o próprio fallback (cor sólida/gradiente).
function AssetRegistry.GetBackdrop(key: string): ImageSpec?
	return backdrops[key]
end

function AssetRegistry.GetVfx(key: string): ImageSpec?
	return vfx[key]
end

function AssetRegistry.GetSound(key: string): SoundSpec?
	return sounds[key]
end

-- Caminho a tocar: id final se houver, senão o nativo, senão "" (silêncio).
function AssetRegistry.ResolveSoundAsset(spec: SoundSpec): string
	if spec.Id ~= "" then
		return spec.Id
	end
	return spec.Fallback
end

return AssetRegistry
