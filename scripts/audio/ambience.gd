class_name Ambience
extends Node
## NEON TIDE ambient soundscape: city hum, surf, crickets, beach crowds, wind and gulls.
##
## A non-positional mixer that follows Game.camera (position, speed, altitude) and the
## clock. Every channel is a looping AudioStreamPlayer on the "Ambient" bus whose volume is
## smoothed towards a target gain, so moving between districts or times of day is a slide,
## never a cut.
##
##   var a := preload("res://scripts/audio/ambience.gd").new()
##   add_child(a)
##   a.setup(Game.main)

const LOOPS := ["city_loop", "ocean_loop", "crickets_loop", "crowd_loop", "wind_loop"]
const BUS := "Ambient"
const DAMP := 1.8                 ## volume smoothing (per second)

## District loudness for the city hum.
const DISTRICT_GAIN := {
	"Centro": 1.0,
	"Las Palmas": 1.0,
	"Playa Coral": 1.0,
	"Isla Norte": 1.0,
	"South Point": 1.0,
	"Puerto Viejo": 0.55,
	"Marina Azul": 0.55,
	"Aeropuerto": 0.55,
	"Isla Estrella": 0.45,
	"Colinas del Sol": 0.30,
	"Barrio Coral": 0.30,
}
const CRICKET_GAIN := {
	"Colinas del Sol": 1.0,
	"Barrio Coral": 1.0,
	"Isla Estrella": 0.9,
	"South Point": 0.55,
	"Puerto Viejo": 0.55,
	"Aeropuerto": 0.35,
	"Marina Azul": 0.35,
	"Isla Norte": 0.20,
	"Playa Coral": 0.20,
	"Las Palmas": 0.10,
	"Centro": 0.06,
}

## ocean_loop: full within OCEAN_NEAR of the shore, silent beyond OCEAN_FAR.
const OCEAN_NEAR := 25.0
const OCEAN_FAR := 220.0
const WIND_SPEED_LOW := 10.0
const WIND_SPEED_HIGH := 70.0
const WIND_ALT_LOW := 35.0
const WIND_ALT_HIGH := 220.0
const SEAGULL_MIN := 8.0
const SEAGULL_MAX := 25.0

var master_volume := 1.0

var city_loop: AudioStreamPlayer
var ocean_loop: AudioStreamPlayer
var crickets_loop: AudioStreamPlayer
var crowd_loop: AudioStreamPlayer
var wind_loop: AudioStreamPlayer

## Diagnostics (also used by the headless test).
var seagulls := 0

var _layout: Variant = null
var _player := {}
var _gain := {}
var _built := false
var _parks: Array[Rect2] = []
var _cam_last := Vector3.ZERO
var _cam_init := false
var _speed := 0.0
var _seagull_t := SEAGULL_MIN
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	_seagull_t = _rng.randf_range(SEAGULL_MIN, SEAGULL_MAX)
	_resolve_layout()
	_build()


## Called once after the world is built. `main` is the scene root (Game.main).
func setup(main: Node) -> void:
	if main != null:
		_layout = main.get("layout")
		_collect_parks()
	_build()


## Current smoothed gain of a channel (0 .. 1, before master_volume).
func gain_of(channel: String) -> float:
	return float(_gain.get(channel, 0.0))


func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	if _layout == null:
		_resolve_layout()
	_update_camera(delta)
	_update_channels(delta)
	_update_seagulls(delta)


# ------------------------------------------------------------------------- camera

func _update_camera(delta: float) -> void:
	var cam := Game.camera
	if cam == null:
		return
	var p := cam.global_position
	if _cam_init:
		var step: float = p.distance_to(_cam_last) / max(delta, 0.0001)
		if step < 250.0:
			_speed = Util.damp(_speed, step, 4.0, delta)
		else:
			_speed = 0.0
	else:
		_cam_init = true
	_cam_last = p


func _resolve_layout() -> void:
	var m: Variant = Game.main
	if m == null:
		return
	_layout = m.get("layout")
	_collect_parks()


func _collect_parks() -> void:
	_parks.clear()
	if _layout == null:
		return
	var blocks: Variant = _layout.get("blocks")
	if blocks == null:
		return
	for b: Variant in blocks:
		if b == null:
			continue
		var d: Dictionary = b
		if str(d.get("kind", "")) != "park":
			continue
		var poly: PackedVector2Array = d.get("poly", PackedVector2Array())
		if poly.size() < 3:
			continue
		var mn := Vector2(1e9, 1e9)
		var mx := Vector2(-1e9, -1e9)
		for q: Vector2 in poly:
			mn = Vector2(min(mn.x, q.x), min(mn.y, q.y))
			mx = Vector2(max(mx.x, q.x), max(mx.y, q.y))
		var size := mx - mn - Vector2(12.0, 12.0)
		if size.x > 4.0 and size.y > 4.0:
			_parks.append(Rect2(mn + Vector2(6.0, 6.0), size))


func _in_park(x: float, z: float) -> bool:
	var p := Vector2(x, z)
	for r: Rect2 in _parks:
		if r.has_point(p):
			return true
	return false


# ------------------------------------------------------------------------- channels

func _update_channels(delta: float) -> void:
	var cam := Game.camera
	if cam != null:
		var targets := _targets(cam.global_position)
		for k: String in targets:
			var cur := float(_gain.get(k, 0.0))
			_gain[k] = Util.damp(cur, float(targets[k]), DAMP, delta)
	for k: String in _player:
		_apply_gain(k)


func _apply_gain(channel: String) -> void:
	var pl: AudioStreamPlayer = _player.get(channel)
	if pl == null:
		return
	var g := clampf(float(_gain.get(channel, 0.0)) * max(master_volume, 0.0), 0.0, 1.0)
	pl.volume_db = linear_to_db(max(g, 0.0001))


func _targets(p: Vector3) -> Dictionary:
	var out := {"city_loop": 0.0, "ocean_loop": 0.0, "crickets_loop": 0.0, "crowd_loop": 0.0,
			"wind_loop": 0.0}
	if _layout == null:
		out["city_loop"] = 0.5
		out["wind_loop"] = Util.sstep(WIND_SPEED_LOW, WIND_SPEED_HIGH, _speed)
		return out
	var x := p.x
	var z := p.z
	var sdf: float = _layout.land_sdf(x, z)
	var district: String = _layout.district_at(x, z)
	var night := clampf(Game.night_factor, 0.0, 1.0)

	# city hum: dense downtown loud, hills quiet, open water and the apron almost silent
	var city := float(DISTRICT_GAIN.get(district, 0.35))
	city *= 1.0 - 0.85 * Util.sstep(-40.0, -300.0, sdf)
	if district == "Aeropuerto" and sdf > 100.0:
		city *= 0.12
	out["city_loop"] = clampf(city, 0.0, 1.0)

	# surf: loud on the shoreline, gone once you are far inland or far out at sea
	var shore := absf(sdf)
	out["ocean_loop"] = Util.sstep(OCEAN_FAR, OCEAN_NEAR, shore)

	# crickets: at night in the quiet districts and the parks, gone downtown
	var cricket_night := Util.sstep(0.35, 0.75, night)
	var cricket_loc := float(CRICKET_GAIN.get(district, 0.25))
	if _in_park(x, z):
		cricket_loc = 1.0
	out["crickets_loop"] = clampf(cricket_night * cricket_loc, 0.0, 1.0)

	# crowds: daytime beach and the boardwalk strip behind the sand, quiet in the evening, silent late
	var beach: float = _layout.beach_factor(x, z)
	var band := Util.sstep(-1120.0, -1060.0, z) * Util.sstep(520.0, 460.0, z)
	var boulevard := Util.sstep(600.0, 700.0, x) * band
	var crowd_loc: float = max(beach, 0.45 * boulevard)
	out["crowd_loop"] = clampf(_crowd_hour(Game.time_of_day) * crowd_loc, 0.0, 1.0)

	# wind: road and airspeed plus altitude
	var by_speed := Util.sstep(WIND_SPEED_LOW, WIND_SPEED_HIGH, _speed) * 0.8
	var by_alt := Util.sstep(WIND_ALT_LOW, WIND_ALT_HIGH, p.y) * 0.9
	out["wind_loop"] = clampf(max(by_speed, by_alt), 0.0, 1.0)
	return out


## Beach crowd level by hour: none at night, full at midday, thinning until 23:00.
func _crowd_hour(h: float) -> float:
	if h < 6.5 or h > 23.0:
		return 0.0
	if h < 8.0:
		return Util.sstep(6.5, 8.0, h)
	if h <= 19.0:
		return 1.0
	if h <= 21.0:
		return lerpf(1.0, 0.45, (h - 19.0) / 2.0)
	return lerpf(0.45, 0.0, (h - 21.0) / 2.0)


# ------------------------------------------------------------------------- one-shots

func _update_seagulls(delta: float) -> void:
	_seagull_t -= delta
	if _seagull_t > 0.0:
		return
	_seagull_t = _rng.randf_range(SEAGULL_MIN, SEAGULL_MAX)
	_try_seagull()


func _try_seagull() -> void:
	var cam := Game.camera
	if cam == null or _layout == null:
		return
	if Game.night_factor > 0.35 or master_volume < 0.01:
		return
	var p := cam.global_position
	var sdf: float = _layout.land_sdf(p.x, p.z)
	if absf(sdf) > 90.0:
		return
	var fwd := -cam.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length_squared() > 0.001 else Vector3.FORWARD
	var right := Vector3(-fwd.z, 0.0, fwd.x)
	var pos := p + fwd * _rng.randf_range(14.0, 45.0) + right * _rng.randf_range(-22.0, 22.0) \
			+ Vector3.UP * _rng.randf_range(6.0, 20.0)
	Sfx.play("seagull_%d" % _rng.randi_range(1, 3), pos,
			_rng.randf_range(-12.0, -5.0) + linear_to_db(master_volume), _rng.randf_range(0.9, 1.12), 120.0)
	seagulls += 1


# ------------------------------------------------------------------------- construction

func _build() -> void:
	if _built:
		return
	_built = true
	for loop_name: String in LOOPS:
		var node := Sfx.make_loop(loop_name, self, false, BUS)
		if node is AudioStreamPlayer:
			var pl := node as AudioStreamPlayer
			pl.name = loop_name.to_pascal_case()
			pl.volume_db = linear_to_db(0.0001)
			pl.play()
			_player[loop_name] = pl
			_gain[loop_name] = 0.0
	city_loop = _player.get("city_loop")
	ocean_loop = _player.get("ocean_loop")
	crickets_loop = _player.get("crickets_loop")
	crowd_loop = _player.get("crowd_loop")
	wind_loop = _player.get("wind_loop")
