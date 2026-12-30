extends Node
## Sound manager: pooled one-shot players, loop helpers, music.

const SFX_DIR := "res://assets/audio/sfx/"
const MUSIC_DIR := "res://assets/audio/music/"
const POOL_3D := 28
const POOL_2D := 8

var _cache := {}
var _pool3d: Array[AudioStreamPlayer3D] = []
var _pool2d: Array[AudioStreamPlayer] = []
var _next3d := 0
var _next2d := 0
var _music: AudioStreamPlayer
var _music_tracks: Array[String] = []
var _track_index := -1
var _radio_on := true


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	for i in POOL_3D:
		var p := AudioStreamPlayer3D.new()
		p.bus = "SFX"
		p.unit_size = 9.0
		p.max_distance = 140.0
		p.attenuation_filter_cutoff_hz = 20500.0
		p.attenuation_filter_db = -12.0
		p.max_polyphony = 1
		add_child(p)
		_pool3d.append(p)
	for i in POOL_2D:
		var p2 := AudioStreamPlayer.new()
		p2.bus = "SFX"
		add_child(p2)
		_pool2d.append(p2)
	_music = AudioStreamPlayer.new()
	_music.bus = "Music"
	_music.volume_db = -8.0
	add_child(_music)
	_music.finished.connect(_on_music_finished)
	_music_tracks = ["radio_neon_drive", "radio_sunset_boulevard", "radio_marea", "radio_night_race"]
	_radio_on = Game.settings["radio"]


func get_stream(sound: String) -> AudioStream:
	if _cache.has(sound):
		return _cache[sound]
	var path := SFX_DIR + sound + ".wav"
	var s: AudioStream = null
	if ResourceLoader.exists(path):
		s = load(path)
	_cache[sound] = s
	return s


## Play a positional one-shot. Returns the player so callers can tweak it.
func play(sound: String, pos: Vector3, vol_db := 0.0, pitch := 1.0, max_dist := 140.0) -> AudioStreamPlayer3D:
	var s := get_stream(sound)
	if s == null:
		return null
	var p := _pool3d[_next3d]
	_next3d = (_next3d + 1) % _pool3d.size()
	p.stream = s
	p.global_position = pos
	p.volume_db = vol_db
	p.pitch_scale = maxf(pitch, 0.05)
	p.max_distance = max_dist
	p.play()
	return p


## Play a non-positional one-shot (UI, player weapon).
func play_ui(sound: String, vol_db := 0.0, pitch := 1.0) -> AudioStreamPlayer:
	var s := get_stream(sound)
	if s == null:
		return null
	var p := _pool2d[_next2d]
	_next2d = (_next2d + 1) % _pool2d.size()
	p.stream = s
	p.volume_db = vol_db
	p.pitch_scale = pitch
	p.play()
	return p


## Create a looping player as a child of `parent` (engine, siren, ambience).
func make_loop(sound: String, parent: Node, is_3d := true, bus := "SFX") -> Node:
	var s := get_stream(sound)
	var p: Node
	if is_3d:
		var p3 := AudioStreamPlayer3D.new()
		p3.unit_size = 10.0
		p3.max_distance = 160.0
		p3.attenuation_filter_cutoff_hz = 20500.0
		p = p3
	else:
		p = AudioStreamPlayer.new()
	p.bus = bus
	if s != null:
		if s is AudioStreamWAV:
			var w := s as AudioStreamWAV
			w.loop_mode = AudioStreamWAV.LOOP_FORWARD
			w.loop_begin = 0
			w.loop_end = int(w.get_length() * w.mix_rate)
		p.stream = s
	parent.add_child(p)
	return p


# ---------------------------------------------------------------- music / radio

func radio_start() -> void:
	if not _radio_on or _music_tracks.is_empty():
		return
	if not _music.playing:
		_track_index = (_track_index + 1) % _music_tracks.size()
		_play_track()


func radio_stop() -> void:
	_music.stop()


func radio_next() -> String:
	if _music_tracks.is_empty():
		return ""
	_track_index = (_track_index + 1) % _music_tracks.size()
	_play_track()
	return _music_tracks[_track_index]


func radio_set_enabled(on: bool) -> void:
	_radio_on = on
	if not on:
		_music.stop()


func radio_station_name() -> String:
	if _track_index < 0:
		return ""
	return _music_tracks[_track_index]


func play_menu_music() -> void:
	_play_named("ambient_menu")


func _play_track() -> void:
	_play_named(_music_tracks[_track_index])


func _play_named(track: String) -> void:
	var path := MUSIC_DIR + track + ".ogg"
	if not ResourceLoader.exists(path):
		return
	var s: AudioStream = load(path)
	if s is AudioStreamOggVorbis:
		(s as AudioStreamOggVorbis).loop = true
	_music.stream = s
	_music.play()


func _on_music_finished() -> void:
	if _radio_on and _music.stream != null:
		_music.play()
