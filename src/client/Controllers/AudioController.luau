--!strict
--[[
	AudioController.luau — SFX arcade e música (Agente 4).

	Audio API nova: AudioPlayer (Asset) -> Wire -> AudioFader (SFX ou Música) -> Wire -> AudioDeviceOutput.
	- Cada SFX tem um pequeno pool de vozes (criadas sob demanda) e limite por janela de tempo, para que muitos
	  "Hit" no mesmo tick não virem ruído nem estourem o número de vozes.
	- Fonte do som: id final do AssetRegistry (prioridade) -> arquivo nativo (Fallback) -> silêncio.
	  Sem som resolvido = no-op silencioso, sem erro e sem aviso repetido.
	- Volumes de Settings (MusicVolume/SfxVolume 0..1) com curva perceptual (quadrática).
	- Música Lobby/Battle/Boss troca sozinha pelos eventos do StateController, com crossfade.
]]

local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local ClientTypes = require("../ClientTypes")
local StateController = require("./StateController")
local AssetRegistry = require("@game/ReplicatedStorage/Shared/Modules/AssetRegistry")
local Trove = require("@game/ReplicatedStorage/Shared/Modules/Trove")

type SoundSpec = AssetRegistry.SoundSpec

type Pool = {
	Voices: { AudioPlayer },
	Next: number,
}

type MusicTrack = {
	Player: AudioPlayer,
	Fader: AudioFader,
}

local WINDOW_SECONDS = 0.1
local MIN_REPEAT_SECONDS = 0.03
local PITCH_JITTER = 0.06
local CROSSFADE_SECONDS = 1.2
local DEFAULT_MUSIC_VOLUME = 0.5
local DEFAULT_SFX_VOLUME = 0.8

local trove = Trove.new()
local rng = Random.new()
local folder: Folder? = nil
local sfxFader: AudioFader? = nil
local musicFader: AudioFader? = nil

local pools: { [string]: Pool } = {}
local recent: { [string]: { number } } = {}
local lastPlayed: { [string]: number } = {}
local tracks: { [string]: MusicTrack } = {}
local currentMusic: string? = nil
local musicVolume = DEFAULT_MUSIC_VOLUME
local sfxVolume = DEFAULT_SFX_VOLUME

local function curve(volume: number): number
	if volume ~= volume then
		return 0
	end
	local v = math.clamp(volume, 0, 1)
	return v * v
end

local function wire(source: Instance, target: Instance)
	local link = Instance.new("Wire")
	link.SourceInstance = source
	link.TargetInstance = target
	link.Parent = folder
end

local function setup()
	local root = Instance.new("Folder")
	root.Name = "PSLAudio"
	root.Parent = SoundService
	trove:Add(root)
	folder = root

	local device = Instance.new("AudioDeviceOutput")
	device.Name = "Output"
	device.Parent = root

	local sfx = Instance.new("AudioFader")
	sfx.Name = "SfxBus"
	sfx.Volume = curve(sfxVolume)
	sfx.Parent = root
	sfxFader = sfx
	wire(sfx, device)

	local music = Instance.new("AudioFader")
	music.Name = "MusicBus"
	music.Volume = curve(musicVolume)
	music.Parent = root
	musicFader = music
	wire(music, device)
end

local function applyVolumes()
	if sfxFader ~= nil then
		sfxFader.Volume = curve(sfxVolume)
	end
	if musicFader ~= nil then
		musicFader.Volume = curve(musicVolume)
	end
end

local function sanitize(value: number, fallback: number): number
	if value ~= value then
		return fallback
	end
	return math.clamp(value, 0, 1)
end

-- =====================================================================
-- SFX
-- =====================================================================

local function newVoice(spec: SoundSpec, asset: string): AudioPlayer
	local player = Instance.new("AudioPlayer")
	player.Asset = asset
	player.Looping = false
	player.Volume = spec.Volume
	player.PlaybackSpeed = spec.Speed
	player.Parent = folder
	if sfxFader ~= nil then
		wire(player, sfxFader)
	end
	return player
end

local function acquireVoice(key: string, spec: SoundSpec, asset: string): AudioPlayer
	local pool = pools[key]
	if pool == nil then
		pool = { Voices = {}, Next = 1 }
		pools[key] = pool
	end
	local maxVoices = math.max(1, spec.MaxVoices)
	if #pool.Voices < maxVoices then
		local voice = newVoice(spec, asset)
		table.insert(pool.Voices, voice)
		pool.Next = #pool.Voices % maxVoices + 1
		return voice
	end
	local voice = pool.Voices[pool.Next]
	pool.Next = pool.Next % maxVoices + 1
	return voice
end

local function withinWindow(key: string, spec: SoundSpec, now: number): boolean
	local last = lastPlayed[key]
	if last ~= nil and now - last < MIN_REPEAT_SECONDS then
		return false
	end
	local list = recent[key]
	if list == nil then
		list = {}
		recent[key] = list
	end
	local kept = 0
	for index = #list, 1, -1 do
		if now - list[index] > WINDOW_SECONDS then
			table.remove(list, index)
		else
			kept += 1
		end
	end
	if kept >= math.max(2, spec.MaxVoices - 1) then
		return false
	end
	table.insert(list, now)
	lastPlayed[key] = now
	return true
end

local function playSfx(key: ClientTypes.SfxKey)
	if sfxFader == nil then
		return
	end
	local spec = AssetRegistry.GetSound(key)
	if spec == nil then
		return
	end
	local asset = AssetRegistry.ResolveSoundAsset(spec)
	if asset == "" then
		return
	end
	if not withinWindow(key, spec, os.clock()) then
		return
	end
	local voice = acquireVoice(key, spec, asset)
	voice.PlaybackSpeed = spec.Speed * (1 + (rng:NextNumber() * 2 - 1) * PITCH_JITTER)
	voice.Volume = spec.Volume
	voice.TimePosition = 0
	voice:Play()
end

-- =====================================================================
-- Música
-- =====================================================================

local function trackFor(key: string): MusicTrack?
	local existing = tracks[key]
	if existing ~= nil then
		return existing
	end
	local spec = AssetRegistry.GetSound(key)
	if spec == nil or musicFader == nil then
		return nil
	end
	local asset = AssetRegistry.ResolveSoundAsset(spec)
	if asset == "" then
		return nil
	end
	local player = Instance.new("AudioPlayer")
	player.Asset = asset
	player.Looping = true
	player.Volume = spec.Volume
	player.Parent = folder
	local fader = Instance.new("AudioFader")
	fader.Volume = 0
	fader.Parent = folder
	wire(player, fader)
	wire(fader, musicFader)
	local track: MusicTrack = { Player = player, Fader = fader }
	tracks[key] = track
	return track
end

local function fadeTrack(track: MusicTrack, goal: number, stopAfter: boolean)
	local tween = TweenService:Create(
		track.Fader,
		TweenInfo.new(CROSSFADE_SECONDS, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
		{ Volume = goal }
	)
	tween:Play()
	if stopAfter then
		tween.Completed:Once(function()
			if track.Fader.Volume <= 0.001 then
				track.Player:Stop()
			end
		end)
	end
end

local function playMusic(key: ClientTypes.MusicKey)
	if currentMusic == key then
		return
	end
	local previous = currentMusic
	currentMusic = key
	if previous ~= nil and tracks[previous] ~= nil then
		fadeTrack(tracks[previous], 0, true)
	end
	local track = trackFor(key)
	if track ~= nil then
		if not track.Player.IsPlaying then
			track.Player:Play()
		end
		fadeTrack(track, 1, false)
	end
end

local function stopMusic()
	local previous = currentMusic
	currentMusic = nil
	if previous ~= nil and tracks[previous] ~= nil then
		fadeTrack(tracks[previous], 0, true)
	end
end

-- =====================================================================
-- Eventos do jogo
-- =====================================================================

local function bossAlive(view: ClientTypes.BattleView): boolean
	for _, combatant in view.Combatants do
		if combatant.Snapshot.IsBoss and combatant.Alive then
			return true
		end
	end
	return false
end

local function applySettings()
	if not StateController.IsReady() then
		return
	end
	local settings = StateController.GetProfile().Settings
	musicVolume = sanitize(settings.MusicVolume, DEFAULT_MUSIC_VOLUME)
	sfxVolume = sanitize(settings.SfxVolume, DEFAULT_SFX_VOLUME)
	applyVolumes()
end

local AudioController: ClientTypes.AudioControllerApi = {
	Init = function() end,

	Start = function()
		setup()
		trove:Add(StateController.SectionChanged:Connect(function(section)
			if section == "Settings" then
				applySettings()
			end
		end))
		trove:Add(StateController.BattleStarted:Connect(function(view)
			playMusic(if bossAlive(view) then "Boss" else "Battle")
		end))
		trove:Add(StateController.CombatEvent:Connect(function(view, event)
			if event.Kind == "WaveStart" then
				playMusic(if bossAlive(view) then "Boss" else "Battle")
			end
		end))
		trove:Add(StateController.BattleClosed:Connect(function()
			playMusic("Lobby")
		end))
		playMusic("Lobby")
		task.spawn(function()
			StateController.WaitUntilReady()
			applySettings()
		end)
	end,

	PlaySfx = playSfx,
	PlayMusic = playMusic,
	StopMusic = stopMusic,

	SetVolumes = function(music: number, sfx: number)
		musicVolume = sanitize(music, musicVolume)
		sfxVolume = sanitize(sfx, sfxVolume)
		applyVolumes()
	end,
}

return AudioController
