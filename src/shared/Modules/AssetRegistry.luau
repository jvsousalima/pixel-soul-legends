--!strict
--[[
	AssetRegistry.luau — Centraliza TODOS os ids de imagem e som (Agente 4).

	Regra de ouro: nunca inventar `rbxassetid://`. Tudo começa vazio ("") e o cliente cai no fallback:
	- imagens: gerador procedural em Pixel Grid (PixelGridFactory + SpriteRenderer);
	- sons: arquivo nativo da engine (campo Fallback, só a lista NATIVE_SOUNDS) ou silêncio.
	Para publicar arte real, basta preencher uma entrada nas tabelas *_OVERRIDES abaixo.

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
}

-- Entrada parcial aceita nos *_OVERRIDES (o resto recebe padrão).
export type ImageOverride = {
	Image: string,
	FrameCount: number?,
	FrameWidth: number?,
	FrameHeight: number?,
	FPS: number?,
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
local SPRITE_OVERRIDES: { [string]: ImageOverride } = {}
local PORTRAIT_OVERRIDES: { [string]: ImageOverride } = {}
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
	end
	return spec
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
