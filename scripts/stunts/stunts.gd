class_name Stunts
extends Node3D
## Stunt jumps for NEON TIDE: six ramps in the city and a measured jump off each of them.
##
## `setup(main)` then `build()`. Every physics frame the module watches the vehicle the player
## drives (`Game.player.current_vehicle`) or, in tests, `test_vehicle`. A vehicle that climbs a
## ramp's deck arms a jump; when its wheels leave the deck the jump starts, the airtime and the
## horizontal distance from the take-off point are measured, time is slowed down while the
## vehicle is in the air, and a landing that is far enough and upright pays cash. The best
## distance per ramp is kept in `best` and saved to `user://stunts.cfg`.
##
## `jump_landed` fires for a counted jump only (a wipeout or a short hop is just announced in
## the HUD), and `total_jumps` counts the counted jumps. A splashdown counts whatever attitude
## the car hits the water at, because there is no landing to be upright on; a landing on ground
## must have the wheels down.

signal jump_landed(ramp_name: String, distance: float, airtime: float, reward: int, record: bool)

const RAMP_MODEL := "res://assets/models/props/stunt_ramp.glb"
const RECORDS_PATH := "user://stunts.cfg"
const RECORDS_SECTION := "best"

## Deck geometry of the model: the low edge sits on its origin, the deck is 5 m wide and
## climbs 2.6 m over 9 m toward local +Z.
const RAMP_LEN := 9.0
const RAMP_HALF_W := 2.5
const RAMP_H := 2.6

## Arming window in the ramp frame (x sideways, y up, z along the deck) and the minimum speed
## up the deck. The vehicle origin sits at the centre of mass, about 0.3-0.6 m above the wheels.
const ARM_X := 2.6
const ARM_Z0 := 0.0
const ARM_Z1 := 9.4
const ARM_Y0 := -0.3
const ARM_Y1 := 3.2
const ARM_UP_SPEED := 6.0

## A car is longer than the last stretch of deck it hangs over: once its origin is past the end
## of the deck the jump starts even if the rear wheels still touch.
const LAUNCH_Z := 10.0
const LAUNCH_MIN_SPEED := 3.0
const LEAVE_SIDE := 3.2

const SEA_Y := 0.2
const LAND_HOLD := 0.15        ## seconds with all wheels down that count as a landing
const AIR_MAX := 12.0          ## a jump is closed after this long in the air
const UPRIGHT_MIN := 0.5       ## up dot world up at landing for a counted jump

const SLOW_AFTER := 0.3        ## seconds in the air before the slow motion starts
const SLOW_SCALE := 0.45
const SLOW_MAX_MS := 10000     ## never leave time slowed down longer than this (real time)

const MIN_JUMP := 8.0          ## metres
const CASH_PER_M := 10.0
const BLIP_KIND := "mission"

const S_IDLE := 0
const S_ARMED := 1
const S_AIR := 2

## The six ramps: the low edge at (`x`, `z`), the direction the deck climbs, the nominal ground
## height for the downward ground ray and an optional fixed deck height.
## The beach ramp sits at x = 827 instead of the brief's 815: the palm at (779.7, 60.0) stood
## 35 m before the low edge, inside the 40 m approach, and moving the ramp 12 m along +X (its
## free axis) puts it 47 m back and clears the whole run-up.
const SPOTS := [
	{"name": "pier", "x": 1023.0, "z": -191.0, "facing": Vector3(1.0, 0.0, 0.0),
			"ground": Landmarks.DECK_Y, "fixed": Landmarks.DECK_Y},
	{"name": "beach", "x": 827.0, "z": 60.0, "facing": Vector3(1.0, 0.0, 0.0),
			"ground": 1.7, "fixed": -1.0},
	{"name": "marina", "x": -375.0, "z": 290.0, "facing": Vector3(0.0, 0.0, 1.0),
			"ground": 2.1, "fixed": -1.0},
	{"name": "port", "x": -930.0, "z": 290.0, "facing": Vector3(0.0, 0.0, 1.0),
			"ground": 2.1, "fixed": -1.0},
	{"name": "runway_east", "x": -700.0, "z": 1028.0, "facing": Vector3(1.0, 0.0, 0.0),
			"ground": 2.1, "fixed": -1.0},
	{"name": "runway_west", "x": -200.0, "z": 992.0, "facing": Vector3(-1.0, 0.0, 0.0),
			"ground": 2.1, "fixed": -1.0},
]

## The ramps in build order: name, pos (the low edge, world space), yaw, facing, takeoff,
## node, body (the static collider) and marker (the minimap blip).
var ramps: Array = []
## Best distance in metres per ramp name, loaded from user://stunts.cfg.
var best: Dictionary = {}
## The vehicle the module watches when the player is on foot (the headless tests set this).
var test_vehicle: Vehicle = null
## How many jumps counted (distance >= 8 m and upright).
var total_jumps: int = 0

var _main: Node
var _state := S_IDLE
var _ramp: Dictionary = {}
var _veh: Vehicle = null
var _takeoff := Vector3.ZERO
var _takeoff_speed := 0.0
var _air_t := 0.0
var _land_t := 0.0
var _slow := false
var _slow_ms := 0
var _slow_saved := 1.0
var _slow_locked := false


## Reads the world references and the saved records. Call before build().
func setup(main: Node) -> void:
	_main = main
	_load_records()


## Instances the six ramps with their collider and minimap blip. Safe to call once.
func build() -> void:
	if not ramps.is_empty():
		return
	var scene := load(RAMP_MODEL) as PackedScene
	if scene == null:
		push_error("Stunts: missing ramp model " + RAMP_MODEL)
		return
	for spot: Dictionary in SPOTS:
		_add_ramp(spot, scene)


# ------------------------------------------------------------------------------ construction

func _add_ramp(spot: Dictionary, scene: PackedScene) -> void:
	var ramp_name := String(spot["name"])
	var facing := (spot["facing"] as Vector3).normalized()
	var yaw := atan2(facing.x, facing.z)
	var x := float(spot["x"])
	var z := float(spot["z"])
	var y := float(spot["fixed"])
	if y < 0.0:
		y = _ground_at(x, z, float(spot["ground"]))
	var pos := Vector3(x, y, z)
	var basis := Basis(Vector3.UP, yaw)

	var node := Node3D.new()
	node.name = "Ramp_" + ramp_name
	add_child(node)
	node.global_transform = Transform3D(basis, pos)

	var model := scene.instantiate()
	if model != null:
		model.name = "Model"
		PropMats.fix(model)
		node.add_child(model)

	var body := StaticBody3D.new()
	body.name = "RampBody"
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	body.set_meta(&"surface", "wood")
	var shape := ConvexPolygonShape3D.new()
	shape.points = PackedVector3Array([
		Vector3(-RAMP_HALF_W, 0.0, 0.0), Vector3(RAMP_HALF_W, 0.0, 0.0),
		Vector3(-RAMP_HALF_W, 0.0, RAMP_LEN), Vector3(RAMP_HALF_W, 0.0, RAMP_LEN),
		Vector3(-RAMP_HALF_W, RAMP_H, RAMP_LEN), Vector3(RAMP_HALF_W, RAMP_H, RAMP_LEN),
	])
	var cs := CollisionShape3D.new()
	cs.name = "RampShape"
	cs.shape = shape
	body.add_child(cs)
	node.add_child(body)

	var marker := Node3D.new()
	marker.name = "Blip"
	marker.position = Vector3(0.0, 0.4, RAMP_LEN * 0.5)
	node.add_child(marker)
	if Game.hud != null and is_instance_valid(Game.hud) and Game.hud.has_method("add_blip"):
		Game.hud.call("add_blip", marker, BLIP_KIND)

	var ramp := {
		"name": ramp_name,
		"pos": node.global_position,
		"yaw": yaw,
		"facing": facing,
		"takeoff": node.global_position + facing * RAMP_LEN + Vector3.UP * RAMP_H,
		"node": node,
		"body": body,
		"marker": marker,
		"basis": basis,
	}
	ramps.append(ramp)


## The physics space of the world (build() may run before this node is in the tree).
func _space() -> PhysicsDirectSpaceState3D:
	if _main is Node3D and (_main as Node3D).is_inside_tree():
		return (_main as Node3D).get_world_3d().direct_space_state
	if is_inside_tree():
		return get_world_3d().direct_space_state
	return null


## The height of the world under (x, z), found with a ray from 3 m above `nominal`.
func _ground_at(x: float, z: float, nominal: float) -> float:
	var space := _space()
	if space == null:
		return nominal
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, nominal + 3.0, z),
			Vector3(x, nominal - 8.0, z), Game.LAYER_WORLD)
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return nominal
	return (hit["position"] as Vector3).y


# ------------------------------------------------------------------------------- jump states

func _physics_process(delta: float) -> void:
	if ramps.is_empty() or get_tree().paused:
		return
	if _state == S_AIR:
		_step_air(delta)
		return
	var v := watched_vehicle()
	if v == null:
		_disarm()
		return
	if _state == S_ARMED and v != _veh:
		_disarm()
		return
	if _state == S_IDLE:
		_arm(v)
	else:
		_step_armed(v)


## The vehicle the module follows: the player's car when they are driving, otherwise the test
## hook. Anything else (a plane, a boat, an empty seat) is ignored.
func watched_vehicle() -> Vehicle:
	var p := Game.player
	if p != null and is_instance_valid(p):
		var cv: Variant = p.get("current_vehicle")
		if cv is Vehicle and is_instance_valid(cv):
			return cv as Vehicle
	if test_vehicle != null and is_instance_valid(test_vehicle):
		return test_vehicle
	return null


func _arm(v: Vehicle) -> void:
	if not v.grounded or not v.is_alive():
		return
	var r := _ramp_under(v)
	if r.is_empty():
		return
	_ramp = r["ramp"]
	_veh = v
	_takeoff_speed = maxf((r["lv"] as Vector3).z, 0.0)
	_state = S_ARMED


## The ramp whose arming window holds the vehicle, with the local position and velocity.
func _ramp_under(v: Vehicle) -> Dictionary:
	var p := v.global_position
	for ramp: Dictionary in ramps:
		var inv := (ramp["basis"] as Basis).transposed()
		var lp := inv * (p - (ramp["pos"] as Vector3))
		if absf(lp.x) > ARM_X or lp.z < ARM_Z0 or lp.z > ARM_Z1 or lp.y < ARM_Y0 or lp.y > ARM_Y1:
			continue
		var lv := inv * v.linear_velocity
		if lv.z < ARM_UP_SPEED:
			continue
		return {"ramp": ramp, "lp": lp, "lv": lv}
	return {}


func _step_armed(v: Vehicle) -> void:
	var ramp: Dictionary = _ramp
	var inv := (ramp["basis"] as Basis).transposed()
	var lp := inv * (v.global_position - (ramp["pos"] as Vector3))
	var lv := inv * v.linear_velocity
	if absf(lp.x) > LEAVE_SIDE or lp.z < -1.0 or lp.y < ARM_Y0 - 0.2:
		_disarm()         # went off the side or back down the ramp
		return
	if v.grounded and lp.z <= LAUNCH_Z:
		_takeoff_speed = maxf(lv.z, 0.0)
		return
	if lv.z < LAUNCH_MIN_SPEED or absf(lv.x) > absf(lv.z):
		_disarm()         # rolled off sideways or backwards: no jump
		return
	_begin_air(v, ramp)


func _begin_air(v: Vehicle, ramp: Dictionary) -> void:
	var facing: Vector3 = ramp["facing"]
	_takeoff = (ramp["pos"] as Vector3) + facing * RAMP_LEN + Vector3.UP * RAMP_H
	_veh = v
	_air_t = 0.0
	_land_t = 0.0
	_slow_locked = false
	_state = S_AIR


func _step_air(delta: float) -> void:
	var v := _veh
	if v == null or not is_instance_valid(v) or not v.is_alive() or watched_vehicle() != v:
		_abort_jump()     # destroyed or the driver left the car
		return
	_air_t += delta
	if _air_t >= SLOW_AFTER and not _slow and not _slow_locked:
		_slow_begin()
	if _slow and Time.get_ticks_msec() - _slow_ms > SLOW_MAX_MS:
		_slow_end()
		_slow_locked = true
	var pos := v.global_position
	if pos.y < SEA_Y:
		_finish(v, pos, true)
		return
	if _all_wheels_down(v):
		_land_t += delta
		if _land_t >= LAND_HOLD:
			_finish(v, pos, false)
			return
	else:
		_land_t = 0.0
	if _air_t >= AIR_MAX:
		_finish(v, pos, false)


## All four wheels on the ground (a car that lost a wheel or is on its side never lands).
func _all_wheels_down(v: Vehicle) -> bool:
	if v.wheels.is_empty():
		return v.grounded
	for w: VehicleWheel3D in v.wheels:
		if not w.is_in_contact():
			return false
	return true


func _abort_jump() -> void:
	_state = S_IDLE
	_ramp = {}
	_veh = null
	_land_t = 0.0
	_slow_end()


func _disarm() -> void:
	_state = S_IDLE
	_ramp = {}
	_veh = null
	_land_t = 0.0


func _finish(v: Vehicle, at: Vector3, splash: bool) -> void:
	var ramp_name := String(_ramp.get("name", ""))
	var airtime := _air_t
	var distance := Vector2(at.x - _takeoff.x, at.z - _takeoff.z).length()
	var upright := v.global_basis.y.dot(Vector3.UP) > UPRIGHT_MIN
	_state = S_IDLE
	_ramp = {}
	_veh = null
	_land_t = 0.0
	_slow_end()
	if not splash and not upright:
		Game.notify_ui("WIPEOUT  %.1f m" % distance, "warn")
		return
	if distance < MIN_JUMP:
		return
	var record := distance > float(best.get(ramp_name, 0.0))
	var reward := int(round(distance * CASH_PER_M))
	if record:
		best[ramp_name] = distance
		_save_records()
		reward *= 2
	total_jumps += 1
	Game.add_money(reward)
	var tag := "STUNT JUMP"
	if splash:
		tag = "SPLASHDOWN"
	var line := "%s  %.1f m  +$%d" % [tag, distance, reward]
	if record:
		line += "  NEW RECORD"
	Game.notify_ui(line, "money")
	Sfx.play_ui("cash")
	jump_landed.emit(ramp_name, distance, airtime, reward, record)


# ------------------------------------------------------------------------------ slow motion

func _slow_begin() -> void:
	if get_tree().paused:
		return
	_slow_saved = Engine.time_scale
	_slow_ms = Time.get_ticks_msec()
	_slow = true
	Engine.time_scale = SLOW_SCALE


func _slow_end() -> void:
	if not _slow:
		return
	_slow = false
	Engine.time_scale = _slow_saved


func _exit_tree() -> void:
	_slow_end()


# --------------------------------------------------------------------------------- records

func _load_records() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(RECORDS_PATH) != OK:
		return
	for key: String in cfg.get_section_keys(RECORDS_SECTION):
		best[key] = float(cfg.get_value(RECORDS_SECTION, key))


func _save_records() -> void:
	var cfg := ConfigFile.new()
	for key: Variant in best:
		cfg.set_value(RECORDS_SECTION, String(key), float(best[key]))
	var err := cfg.save(RECORDS_PATH)
	if err != OK:
		push_warning("Stunts: could not save " + RECORDS_PATH)
