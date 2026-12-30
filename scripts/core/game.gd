extends Node
## Global game state: settings, input map, clock, wanted level, shared references.

signal wanted_changed(level: int)
signal money_changed(amount: int)
signal notify(text: String, kind: String)
signal district_changed(district: String)
signal settings_changed
signal camera_shake(strength: float, world_pos: Vector3)

const LAYER_WORLD := 1
const LAYER_VEHICLE := 2
const LAYER_CHARACTER := 4
const LAYER_DEBRIS := 8
const LAYER_TRIGGER := 16
const LAYER_PICKUP := 32
const LAYER_PROP := 64

const SETTINGS_PATH := "user://settings.cfg"
const DAY_MINUTES := 24.0     # real minutes for a full day at clock_scale 1
const QUALITY_NAMES := ["Low", "Medium", "High", "Ultra"]

const KEY_ACTIONS := {
	"move_forward": [KEY_W, KEY_UP],
	"move_back": [KEY_S, KEY_DOWN],
	"move_left": [KEY_A, KEY_LEFT],
	"move_right": [KEY_D, KEY_RIGHT],
	"sprint": [KEY_SHIFT],
	"jump": [KEY_SPACE],
	"interact": [KEY_F],
	"use": [KEY_E],
	"reload": [KEY_R],
	"weapon_1": [KEY_1],
	"weapon_2": [KEY_2],
	"weapon_3": [KEY_3],
	"weapon_4": [KEY_4],
	"weapon_5": [KEY_5],
	"weapon_6": [KEY_6],
	"horn": [KEY_H],
	"lights": [KEY_L],
	"radio_next": [KEY_G],
	"camera_mode": [KEY_C],
	"look_back": [KEY_B],
	"time_skip": [KEY_T],
	"pause": [KEY_ESCAPE],
	"map": [KEY_M],
	"fullscreen": [KEY_F11],
	"photo": [KEY_P],
	"quality_cycle": [KEY_F4],
	"cheat_weapons": [KEY_F8],
	"throttle_up": [KEY_SHIFT],
	"throttle_down": [KEY_CTRL],
	"yaw_left": [KEY_Q],
	"yaw_right": [KEY_E],
	"handbrake": [KEY_SPACE],
}
const MOUSE_ACTIONS := {
	"fire": [MOUSE_BUTTON_LEFT],
	"aim": [MOUSE_BUTTON_RIGHT],
	"weapon_next": [MOUSE_BUTTON_WHEEL_DOWN],
	"weapon_prev": [MOUSE_BUTTON_WHEEL_UP],
}

var main: Node
var world: Node
var player: Node3D
var hud: Node
var camera: Camera3D

var time_of_day := 17.3
var clock_scale := 1.0
var clock_paused := false
var night_factor := 0.0
var money := 250
var wanted := 0
var args := {}
var settings := {
	"quality": 2,
	"render_scale": 1.0,
	"fullscreen": false,
	"mouse_sens": 1.0,
	"invert_y": false,
	"vol_master": 0.8,
	"vol_music": 0.55,
	"vol_sfx": 0.9,
	"radio": true,
}
var _time_target := -1.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_parse_args()
	_load_settings()
	_setup_input()
	_setup_buses()
	apply_settings()


func _parse_args() -> void:
	for a: String in OS.get_cmdline_user_args():
		var s := a.trim_prefix("--")
		var eq := s.find("=")
		if eq >= 0:
			args[s.substr(0, eq)] = s.substr(eq + 1)
		else:
			args[s] = "1"
	if args.has("time"):
		time_of_day = float(args["time"])
	if args.has("quality"):
		settings["quality"] = clampi(int(args["quality"]), 0, 3)
	if args.has("scale"):
		settings["render_scale"] = clampf(float(args["scale"]), 0.4, 1.0)
	if args.has("fullscreen"):
		settings["fullscreen"] = true


func get_arg(key: String, fallback: String = "") -> String:
	return args.get(key, fallback)


func _load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		return
	for k: String in settings.keys():
		if cfg.has_section_key("settings", k):
			settings[k] = cfg.get_value("settings", k)


func save_settings() -> void:
	var cfg := ConfigFile.new()
	for k: String in settings.keys():
		cfg.set_value("settings", k, settings[k])
	cfg.save(SETTINGS_PATH)


func _setup_input() -> void:
	for action: String in KEY_ACTIONS:
		if not InputMap.has_action(action):
			InputMap.add_action(action, 0.3)
		for code: int in KEY_ACTIONS[action]:
			var ev := InputEventKey.new()
			ev.physical_keycode = code
			InputMap.action_add_event(action, ev)
	for action: String in MOUSE_ACTIONS:
		if not InputMap.has_action(action):
			InputMap.add_action(action, 0.3)
		for button: int in MOUSE_ACTIONS[action]:
			var mb := InputEventMouseButton.new()
			mb.button_index = button
			InputMap.action_add_event(action, mb)


func _setup_buses() -> void:
	for bus_name: String in ["Music", "SFX", "Ambient"]:
		if AudioServer.get_bus_index(bus_name) < 0:
			AudioServer.add_bus()
			var idx := AudioServer.bus_count - 1
			AudioServer.set_bus_name(idx, bus_name)
			AudioServer.set_bus_send(idx, "Master")


func apply_settings() -> void:
	var q: int = settings["quality"]
	var win := get_window()
	if not args.has("autotest"):
		win.mode = Window.MODE_FULLSCREEN if settings["fullscreen"] else Window.MODE_WINDOWED
	var vp := get_viewport()
	var scale: float = settings["render_scale"]
	vp.scaling_3d_scale = scale
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2 if (scale < 0.99 and q >= 1) else Viewport.SCALING_3D_MODE_BILINEAR
	vp.use_taa = q >= 1
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if q == 0 else Viewport.SCREEN_SPACE_AA_DISABLED
	vp.use_debanding = true
	var shadow_size := 4096 if q >= 2 else 2048
	RenderingServer.directional_shadow_atlas_set_size(shadow_size, true)
	vp.positional_shadow_atlas_size = shadow_size
	_set_bus("Master", settings["vol_master"])
	_set_bus("Music", settings["vol_music"])
	_set_bus("SFX", settings["vol_sfx"])
	_set_bus("Ambient", settings["vol_sfx"])
	settings_changed.emit()


func _set_bus(bus_name: String, linear: float) -> void:
	var idx := AudioServer.get_bus_index(bus_name)
	if idx >= 0:
		AudioServer.set_bus_volume_db(idx, linear_to_db(maxf(linear, 0.0001)))
		AudioServer.set_bus_mute(idx, linear <= 0.001)


func quality() -> int:
	return settings["quality"]


func _process(delta: float) -> void:
	if _time_target >= 0.0:
		var diff := fposmod(_time_target - time_of_day, 24.0)
		var step := delta * 2.5
		if diff <= step or diff > 24.0 - step:
			time_of_day = _time_target
			_time_target = -1.0
		else:
			time_of_day = fposmod(time_of_day + step, 24.0)
	elif not clock_paused and not get_tree().paused:
		time_of_day = fposmod(time_of_day + delta * clock_scale * 24.0 / (DAY_MINUTES * 60.0), 24.0)


## Fast-forward the clock by `hours` (animated).
func skip_time(hours: float) -> void:
	_time_target = fposmod(time_of_day + hours, 24.0)


func set_time(hours: float) -> void:
	_time_target = -1.0
	time_of_day = fposmod(hours, 24.0)


func clock_text() -> String:
	var h := int(time_of_day)
	var m := int((time_of_day - h) * 60.0)
	return "%02d:%02d" % [h, m]


func set_wanted(level: int) -> void:
	level = clampi(level, 0, 5)
	if level != wanted:
		wanted = level
		wanted_changed.emit(level)


func add_money(amount: int) -> void:
	money += amount
	money_changed.emit(money)


func notify_ui(text: String, kind: String = "info") -> void:
	notify.emit(text, kind)
