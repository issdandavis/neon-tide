class_name Boats
extends Node3D
## Speedboats: six hulls the player can board (four marina berths, one off the beach, one off the
## port quay), two ambient cruisers lapping the bay, and the wake every moving hull leaves behind
## (stern spray, rooster tail, bow wave and the flat foam trail on the water).
##
## Boat origins sit at the waterline: with the boat spec's draft the hull settles with its origin
## on the swell, bobbing about 0.2 m either way.
## The manager node itself keeps an identity transform, so foam quads can live in world space.

const BoatScript := preload("res://scripts/aircraft/boat.gd")
const CraftBase := preload("res://scripts/aircraft/craft_base.gd")
const CharacterScript := preload("res://scripts/characters/character.gd")
const CharLookScript := preload("res://scripts/characters/char_look.gd")

const MODEL_PATH := "res://assets/models/aircraft/boat_speed.glb"
const SEED := 91307

const BODY_Y := 0.35               ## boat origin above sea level when spawned
const HULL_HALF := 1.3             ## half the hull beam (the exit marker clears it)

## Moored spots, bow pointing along SPOT_DIR. The four marina hulls face bow-out (+Z) into the
## basin; the beach and port hulls face open water.
const SPOT_POS: Array[Vector2] = [
	Vector2(-432.0, 325.5), Vector2(-408.0, 325.5), Vector2(-326.0, 325.5), Vector2(-228.0, 325.5),
	Vector2(935.0, -110.0), Vector2(-975.0, 350.0),
]
const SPOT_DIR: Array[Vector3] = [
	Vector3(0.0, 0.0, 1.0), Vector3(0.0, 0.0, 1.0), Vector3(0.0, 0.0, 1.0), Vector3(0.0, 0.0, 1.0),
	Vector3(1.0, 0.0, 0.25), Vector3(0.5, 0.0, 0.9),
]

## Cruiser loop: marina basin, the gap east of it, along the south shore, round the lighthouse
## headland, north past the pier end and back down the west channel. Every leg stays at least
## 34 m off the shore (checked with land_sdf).
const WAYPOINTS: Array[Vector2] = [
	Vector2(-450.0, 420.0), Vector2(110.0, 480.0), Vector2(250.0, 620.0), Vector2(900.0, 830.0),
	Vector2(990.0, 500.0), Vector2(1050.0, -220.0), Vector2(1120.0, -700.0), Vector2(700.0, -1340.0),
	Vector2(-1300.0, -1340.0), Vector2(-1700.0, -1200.0), Vector2(-1690.0, 320.0),
]
const CRUISER_START: Array[Vector2] = [Vector2(-450.0, 420.0), Vector2(-100.0, -1340.0)]
const CRUISER_WP: Array[int] = [1, 8]
const CRUISER_DIR: Array[Vector3] = [Vector3(1.0, 0.0, 0.1), Vector3(-1.0, 0.0, 0.0)]

const CRUISE_SPEED := 10.5         ## m/s the cruisers hold
const MIN_CRUISE := 7.0
const WP_REACH := 55.0             ## a waypoint counts as reached inside this radius
const GUARD_STEP := 0.2            ## seconds between depth and player probes
const GUARD_AHEAD := 26.0
const GUARD_CLEAR := -24.0         ## steer off when the water ahead is shallower than this
const GUARD_SIDE := 24.0
const PLAYER_CLEAR := 14.0
const PLAYER_SEEK := 18.0

const STERN_SPEED := 2.0           ## m/s where the stern spray starts
const BOW_SPEED := 5.0
const ROOSTER_SPEED := 10.0
const FOAM_SPEED := 1.5
const FOAM_STEP := 1.6             ## metres of travel between foam quads
const FOAM_MAX := 96
const FOAM_LIFE := 7.0
const FOAM_Y := 0.06               ## quads ride this far above the swell
const FOAM_WIDE0 := 2.2
const FOAM_WIDE1 := 4.5
const FOAM_LONG := 3.0
const FOAM_ALPHA := 0.62

const RESPAWN_DELAY := 40.0
const RESPAWN_CLEAR := 40.0        ## the replacement waits until the camera is this far away
const DEAD_LINGER := 20.0
const SINK_FREE_Y := -3.0
const PILOT_LINGER := 45.0

## The six moored hulls (valid nodes; a wrecked boat is dropped until it respawns).
var boats: Array = []
## Per-frame script cost of this module, microseconds (smoothed).
var avg_usec := 0.0

var _layout: CityLayout = null
var _rng: RandomNumberGenerator = null
var _slots: Array[Slot] = []
var _loose: Array[Dictionary] = []
var _time := 0.0
var _zero_xf := Transform3D()

var _smoke_tex: Texture2D = null
var _glow_tex: Texture2D = null
var _noise_tex: Texture2D = null
var _foam_tex: Texture2D = null
var _foam_mesh: PlaneMesh = null
var _foam_mat: ShaderMaterial = null
var _quad_mats := {}
var _light := 1.0

var _spent := 0
var _frames := 0


## One boat: a moored hull or a cruiser, plus everything hanging off it.
class Slot:
	var boat_name := ""
	var spot := Vector3.ZERO
	var yaw := 0.0
	var cruiser := false
	var start_wp := 0
	var node: Node3D = null
	var rig: BoatRig = null
	var pilot: Node = null
	var wp := 0
	var dying := false
	var dead_t := 0.0
	var respawn_t := 0.0
	var released := false
	var stuck_t := 0.0
	var guard_t := 0.0
	var avoid_steer := 0.0
	var avoid_slow := 0.0


## Emitters and the foam ring buffer of one hull.
class BoatRig:
	var node: Node3D = null
	var stern: Array[GPUParticles3D] = []
	var rooster: GPUParticles3D = null
	var bow: Array[GPUParticles3D] = []
	var foam: MultiMeshInstance3D = null
	var mm: MultiMesh = null
	var born := PackedFloat32Array()   ## spawn time of each ring-buffer slot
	var head := 0
	var live := 0
	var last_drop := Vector3.ZERO


# ---------------------------------------------------------------- setup

func setup(main: Node) -> void:
	_layout = null
	if main != null:
		_layout = main.get("layout") as CityLayout


func build() -> void:
	_clear()
	_rng = Util.make_rng(SEED)
	_build_assets()
	for i in SPOT_POS.size():
		var slot := Slot.new()
		slot.boat_name = "Boat_%d" % i
		slot.spot = Vector3(SPOT_POS[i].x, BODY_Y, SPOT_POS[i].y)
		slot.yaw = Util.yaw_from_dir(SPOT_DIR[i])
		_slots.append(slot)
		_spawn(slot)
	for i in CRUISER_START.size():
		var slot := Slot.new()
		slot.boat_name = "Cruiser_%d" % i
		slot.cruiser = true
		slot.spot = Vector3(CRUISER_START[i].x, BODY_Y, CRUISER_START[i].y)
		slot.yaw = Util.yaw_from_dir(CRUISER_DIR[i])
		slot.start_wp = CRUISER_WP[i]
		_slots.append(slot)
		_spawn(slot)
	_refresh_boats()


## Nearest hull (moored or cruiser) to `pos`.
func nearest(pos: Vector3) -> Node3D:
	var best: Node3D = null
	var best_d := INF
	for slot: Slot in _slots:
		if slot.node == null or not is_instance_valid(slot.node):
			continue
		var d := slot.node.global_position.distance_to(pos)
		if d < best_d:
			best_d = d
			best = slot.node
	return best


## Live foam quads of a boat (0..FOAM_MAX), -1 when there is no such boat. The headless test
## reads this instead of the MultiMesh, whose instance data the dummy renderer does not keep.
func foam_live(boat_name: String) -> int:
	for slot: Slot in _slots:
		if slot.boat_name == boat_name and slot.rig != null:
			return slot.rig.live
	return -1


## Put a fresh hull on every spot (and restart the cruisers on their loop).
func respawn_all() -> void:
	for slot: Slot in _slots:
		_free_slot_nodes(slot)
		slot.dying = false
		slot.dead_t = 0.0
		slot.respawn_t = 0.0
		slot.released = false
		_spawn(slot)
	_refresh_boats()


# ---------------------------------------------------------------- spawning

func _spawn(slot: Slot) -> void:
	var boat: Node3D = BoatScript.new()
	boat.name = slot.boat_name
	add_child(boat)
	boat.global_transform = Transform3D(Util.yaw_basis(slot.yaw), slot.spot)
	var model := _make_model()
	if model != null:
		boat.call(&"set_model", model)
		_fix_exit(model)
	slot.node = boat
	slot.dying = false
	slot.dead_t = 0.0
	slot.respawn_t = 0.0
	slot.released = false
	slot.rig = _attach_wake(boat)
	_attach_foam(slot)
	if boat.has_signal(&"destroyed"):
		boat.connect(&"destroyed", _on_boat_destroyed.bind(slot))
	if slot.cruiser:
		slot.wp = slot.start_wp
		slot.guard_t = 0.0
		slot.avoid_steer = 0.0
		slot.avoid_slow = 0.0
		boat.set(&"player_control", false)
		boat.set(&"engine_on", true)
		slot.pilot = _make_pilot(boat)
		boat.set(&"pilot", slot.pilot)
	if Game.hud != null:
		Game.hud.call(&"add_blip", boat, "boat")


func _make_model() -> Node3D:
	if not ResourceLoader.exists(MODEL_PATH):
		push_warning("Boats: missing model " + MODEL_PATH)
		return null
	return (load(MODEL_PATH) as PackedScene).instantiate() as Node3D


## The model's own exit marker sits 0.7 m off the hull side; push it out so the player steps
## clear of the gunwale (1.45 m outboard).
func _fix_exit(model: Node3D) -> void:
	var marker := model.find_child("exit", true, false) as Node3D
	if marker != null:
		marker.position = Vector3(-(HULL_HALF + 1.45), 0.0, 0.35)


func _make_pilot(boat: Node3D) -> Node:
	var pilot: Node = CharacterScript.new()
	pilot.name = "Pilot"
	pilot.call(&"configure", CharLookScript.random(_rng))
	add_child(pilot)
	pilot.set(&"anim_lod", 2)
	pilot.call(&"sit", boat, boat.call(&"get_seat_transform", 0), 0.9)
	var anim: Variant = pilot.get(&"anim")
	if anim != null:
		anim.set(&"wheel", Vector3(0.0, 0.34, -0.46))
		anim.set(&"seat_legs", Vector2(0.30, 0.60))
		anim.set(&"seat_recline", 0.12)
	return pilot


func _refresh_boats() -> void:
	boats.clear()
	for slot: Slot in _slots:
		if not slot.cruiser and slot.node != null and is_instance_valid(slot.node):
			boats.append(slot.node)


## Take a node out of the tree at once (so its name is free again for the replacement) and let
## the engine delete it at the end of the frame.
func _drop_node(node: Node) -> void:
	if node == null or not is_instance_valid(node):
		return
	var parent := node.get_parent()
	if parent != null:
		parent.remove_child(node)
	node.queue_free()


func _free_slot_nodes(slot: Slot) -> void:
	if slot.node != null and is_instance_valid(slot.node):
		if Game.hud != null and Game.hud.has_method(&"remove_blip"):
			Game.hud.call(&"remove_blip", slot.node)
		_drop_node(slot.node)
	slot.node = null
	if slot.rig != null:
		_drop_node(slot.rig.foam)
	slot.rig = null
	if slot.pilot != null:
		_drop_node(slot.pilot)
	slot.pilot = null


func _clear() -> void:
	for slot: Slot in _slots:
		_free_slot_nodes(slot)
	_slots.clear()
	for entry: Dictionary in _loose:
		var n: Node = entry.get("node")
		_drop_node(n)
	_loose.clear()
	boats.clear()


func _on_boat_destroyed(_boat: Node, slot: Slot) -> void:
	if slot.dying:
		return
	slot.dying = true
	slot.dead_t = 0.0
	if slot.cruiser:
		_stand_pilot_up(slot)
	_refresh_boats()


## The cruiser is gone: the pilot ends up in the water.
func _stand_pilot_up(slot: Slot) -> void:
	var pilot := slot.pilot
	slot.pilot = null
	if pilot == null or not is_instance_valid(pilot):
		return
	var pos: Vector3 = pilot.global_position
	var yaw := 0.0
	if slot.node != null and is_instance_valid(slot.node):
		pos = slot.node.global_position + Vector3.UP * 0.4
		yaw = Util.yaw_from_dir(-slot.node.global_basis.z)
	pilot.call(&"stand_up", pos, yaw)
	_loose.append({"node": pilot, "t": 0.0})


# ---------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_time += delta
	# the foam and the spray are unshaded: take the daylight away from them at night
	var light := lerpf(1.0, 0.2, clampf(Game.night_factor, 0.0, 1.0))
	if _foam_mat != null:
		_foam_mat.set_shader_parameter(&"now", _time)
		_foam_mat.set_shader_parameter(&"light", light)
	if absf(light - _light) > 0.01:
		_light = light
		for mesh: QuadMesh in _quad_mats.values():
			var mat := mesh.material as StandardMaterial3D
			var tint: Color = mesh.get_meta(&"tint", Color.WHITE)
			if mat != null:
				mat.albedo_color = Color(tint.r * light, tint.g * light, tint.b * light, tint.a)
	for slot: Slot in _slots:
		_tick_effects(slot)
	_tick_loose_pilots(delta)
	_add_cost(Time.get_ticks_usec() - t0)


func _physics_process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	for slot: Slot in _slots:
		_tick_control(slot, delta)
	_add_cost(Time.get_ticks_usec() - t0)


func _add_cost(usec: int) -> void:
	_spent += usec
	_frames += 1
	if _frames >= 60:
		var avg := float(_spent) / float(_frames)
		avg_usec = avg if avg_usec <= 0.0 else lerpf(avg_usec, avg, 0.5)
		_spent = 0
		_frames = 0


func _tick_loose_pilots(delta: float) -> void:
	for entry: Dictionary in _loose:
		entry["t"] = float(entry["t"]) + delta
	for i in range(_loose.size() - 1, -1, -1):
		var entry: Dictionary = _loose[i]
		if float(entry["t"]) <= PILOT_LINGER:
			continue
		_drop_node(entry.get("node"))
		_loose.remove_at(i)


# ---------------------------------------------------------------- control, death and respawn

func _tick_control(slot: Slot, dt: float) -> void:
	if slot.node == null or not is_instance_valid(slot.node):
		if not slot.dying:
			return
		slot.respawn_t -= dt
		if slot.respawn_t <= 0.0 and _camera_far(slot.spot):
			_spawn(slot)
			_refresh_boats()
		return
	if slot.dying:
		slot.dead_t += dt
		var y := slot.node.global_position.y
		var sinking := slot.node.has_method(&"is_sinking") and bool(slot.node.call(&"is_sinking"))
		if (sinking and y < SINK_FREE_Y) or slot.dead_t >= DEAD_LINGER:
			_free_slot_nodes(slot)
			_refresh_boats()
			slot.respawn_t = RESPAWN_DELAY
		return
	if slot.cruiser:
		_drive(slot, dt)


func _camera_far(pos: Vector3) -> bool:
	var cam := Game.camera
	if cam != null and is_instance_valid(cam):
		return cam.global_position.distance_to(pos) > RESPAWN_CLEAR
	var player := Game.player
	if player != null and is_instance_valid(player):
		return player.global_position.distance_to(pos) > RESPAWN_CLEAR
	return true


func _drive(slot: Slot, dt: float) -> void:
	var body := slot.node as RigidBody3D
	if body == null:
		return
	var driver: Variant = body.get(&"pilot")
	if bool(body.get(&"player_control")) or (driver != null and driver != slot.pilot):
		if not bool(body.get(&"player_control")):
			body.set(&"player_control", true)
		slot.released = true
		return
	if slot.released:
		slot.released = false
		slot.wp = _resume_wp(body.global_position, -body.global_basis.z)
	var pos := body.global_position
	var fwd := -body.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length_squared() > 0.0001 else Vector3.FORWARD
	var to := _wp_point(slot.wp) - pos
	to.y = 0.0
	if to.length() < WP_REACH:
		slot.wp = (slot.wp + 1) % WAYPOINTS.size()
		to = _wp_point(slot.wp) - pos
		to.y = 0.0
	if to.length_squared() < 0.01:
		to = fwd
	var err := wrapf(Util.yaw_from_dir(to) - Util.yaw_from_dir(fwd), -PI, PI)
	slot.guard_t -= dt
	if slot.guard_t <= 0.0:
		slot.guard_t = GUARD_STEP
		_guard(slot, pos, fwd)
	var steer := clampf(-err * 1.6 + slot.avoid_steer, -1.0, 1.0)
	var way := body.linear_velocity.dot(fwd)
	# a hull that stops making way (aground, boxed in) looks for the next waypoint
	if way < 2.0:
		slot.stuck_t += dt
		if slot.stuck_t > 6.0:
			slot.stuck_t = 0.0
			slot.wp = (slot.wp + 1) % WAYPOINTS.size()
	else:
		slot.stuck_t = 0.0
	var want := maxf(CRUISE_SPEED * (1.0 - slot.avoid_slow), MIN_CRUISE)
	var throttle := clampf(0.45 + (want - way) * 0.12, -0.3, 1.0)
	throttle *= clampf(1.0 - absf(err) * 0.8, 0.3, 1.0)
	body.set(&"throttle_in", throttle)
	body.set(&"steer_in", steer)
	if not bool(body.get(&"engine_on")):
		body.set(&"engine_on", true)


## Keep off the shallows and out of the player's way (steer_in positive = starboard).
func _guard(slot: Slot, pos: Vector3, fwd: Vector3) -> void:
	slot.avoid_steer = 0.0
	slot.avoid_slow = 0.0
	if _layout != null:
		var right := fwd.cross(Vector3.UP)
		if right.length_squared() > 0.0001:
			right = right.normalized()
			var ahead := pos + fwd * GUARD_AHEAD
			var here := _layout.land_sdf(ahead.x, ahead.z)
			if here > GUARD_CLEAR:
				var left_sdf := _layout.land_sdf(ahead.x - right.x * GUARD_SIDE, ahead.z - right.z * GUARD_SIDE)
				var right_sdf := _layout.land_sdf(ahead.x + right.x * GUARD_SIDE, ahead.z + right.z * GUARD_SIDE)
				slot.avoid_steer = 0.8 if right_sdf > left_sdf else -0.8
				slot.avoid_slow = clampf((here - GUARD_CLEAR) / 26.0, 0.0, 0.6)
	var player := _player_boat()
	if player != null and player != slot.node:
		var away := pos - player.global_position
		away.y = 0.0
		var d := away.length()
		if d < PLAYER_CLEAR + PLAYER_SEEK and d > 0.01:
			var right2 := fwd.cross(Vector3.UP)
			var side := away.normalized().dot(right2)
			slot.avoid_steer += 0.9 if side > 0.0 else -0.9
			slot.avoid_slow = maxf(slot.avoid_slow, clampf((PLAYER_CLEAR + PLAYER_SEEK - d) / PLAYER_SEEK, 0.0, 0.7))


func _player_boat() -> Node3D:
	for slot: Slot in _slots:
		if slot.node != null and is_instance_valid(slot.node) and bool(slot.node.get(&"player_control")):
			return slot.node
	return null


func _wp_point(index: int) -> Vector3:
	var p: Vector2 = WAYPOINTS[index]
	return Vector3(p.x, 0.0, p.y)


## Waypoint to aim for when the player hands a cruiser back: the nearest one that lies ahead.
func _resume_wp(pos: Vector3, fwd: Vector3) -> int:
	var wp := _nearest_wp(pos)
	var to := _wp_point(wp) - pos
	to.y = 0.0
	if to.length_squared() > 0.01 and fwd.normalized().dot(to.normalized()) < 0.0:
		wp = (wp + 1) % WAYPOINTS.size()
	return wp


func _nearest_wp(pos: Vector3) -> int:
	var best := 0
	var best_d := INF
	for i in WAYPOINTS.size():
		var d := Vector2(pos.x - WAYPOINTS[i].x, pos.z - WAYPOINTS[i].y).length_squared()
		if d < best_d:
			best_d = d
			best = i
	return best


# ---------------------------------------------------------------- wake

func _tick_effects(slot: Slot) -> void:
	var rig := slot.rig
	if rig == null or rig.mm == null:
		return
	if slot.dying or slot.node == null or not is_instance_valid(slot.node):
		_silence(rig)
		_expire_foam(rig)
		return
	var body := slot.node as RigidBody3D
	if body == null:
		return
	var v := body.linear_velocity
	var speed := v.length()
	var way := -v.dot(body.global_basis.z)
	var stern := speed > STERN_SPEED
	var ratio := clampf((speed - STERN_SPEED) / 16.0, 0.15, 1.0)
	for p: GPUParticles3D in rig.stern:
		_emit(p, stern, ratio)
	_emit(rig.rooster, way > ROOSTER_SPEED, clampf((way - ROOSTER_SPEED) / 10.0, 0.25, 1.0))
	var bow_ratio := clampf((way - BOW_SPEED) / 9.0, 0.2, 1.0)
	for p: GPUParticles3D in rig.bow:
		_emit(p, way > BOW_SPEED, bow_ratio)
	if speed > FOAM_SPEED:
		var pos := body.global_position
		var flat := Vector3(pos.x, 0.0, pos.z)
		if rig.last_drop.distance_squared_to(flat) >= FOAM_STEP * FOAM_STEP:
			_drop_foam(rig, body, flat)
	_expire_foam(rig)


func _emit(p: GPUParticles3D, on: bool, ratio: float) -> void:
	if p == null:
		return
	if p.emitting != on:
		p.emitting = on
	if on and absf(p.amount_ratio - ratio) > 0.05:
		p.amount_ratio = ratio


func _silence(rig: BoatRig) -> void:
	for p: GPUParticles3D in rig.stern:
		_emit(p, false, 0.0)
	_emit(rig.rooster, false, 0.0)
	for p: GPUParticles3D in rig.bow:
		_emit(p, false, 0.0)


func _drop_foam(rig: BoatRig, body: RigidBody3D, flat: Vector3) -> void:
	var yaw := Util.yaw_from_dir(-body.global_basis.z)
	# the water mesh is drawn flat (no vertex displacement), so keep the quads just above it in a
	# trough and let them ride the same swell the hull does
	var surface := maxf(CraftBase.water_height(flat.x, flat.z, _time), 0.0) + FOAM_Y
	rig.mm.set_instance_transform(rig.head, Transform3D(Basis(Vector3.UP, yaw), Vector3(flat.x, surface, flat.z)))
	rig.mm.set_instance_custom_data(rig.head, Color(_time, _rng.randf(), 0.0, 1.0))
	rig.born[rig.head] = _time
	rig.head = (rig.head + 1) % FOAM_MAX
	rig.live = mini(rig.live + 1, FOAM_MAX)
	rig.last_drop = flat


func _expire_foam(rig: BoatRig) -> void:
	var tail := (rig.head - rig.live + FOAM_MAX) % FOAM_MAX
	while rig.live > 0:
		if _time - rig.born[tail] <= FOAM_LIFE:
			return
		rig.mm.set_instance_transform(tail, _zero_xf)
		rig.live -= 1
		tail = (tail + 1) % FOAM_MAX


# ---------------------------------------------------------------- effect assets

func _build_assets() -> void:
	_smoke_tex = Tex.get_tex("smoke", Color(0.85, 0.90, 1.0))
	_glow_tex = Tex.get_tex("glow", Color(0.80, 0.90, 1.0))
	_noise_tex = Tex.get_tex("noise_rgba", Color(0.5, 0.5, 0.5, 1.0))
	_foam_tex = Tex.get_tex("foam", Color(0.5, 0.5, 0.5, 1.0))
	_quad_mats.clear()
	_zero_xf = Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO)
	if _foam_mesh == null:
		_foam_mesh = PlaneMesh.new()
		_foam_mesh.size = Vector2.ONE
		_foam_mesh.orientation = PlaneMesh.FACE_Y
		_foam_mesh.material = null
	var shader := Shader.new()
	shader.code = FOAM_SHADER
	_foam_mat = ShaderMaterial.new()
	_foam_mat.shader = shader
	_foam_mat.set_shader_parameter(&"now", 0.0)
	_foam_mat.set_shader_parameter(&"lifetime", FOAM_LIFE)
	_foam_mat.set_shader_parameter(&"width_start", FOAM_WIDE0)
	_foam_mat.set_shader_parameter(&"width_end", FOAM_WIDE1)
	_foam_mat.set_shader_parameter(&"length_m", FOAM_LONG)
	_foam_mat.set_shader_parameter(&"strength", FOAM_ALPHA)
	_foam_mat.set_shader_parameter(&"foam_tex", _foam_tex)
	_foam_mat.set_shader_parameter(&"noise_tex", _noise_tex)


const FOAM_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, blend_mix;

uniform float now = 0.0;
uniform float lifetime = 7.0;
uniform float width_start = 2.2;
uniform float width_end = 4.5;
uniform float length_m = 3.0;
uniform float strength = 0.62;
uniform sampler2D foam_tex : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D noise_tex : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform vec4 tint : source_color = vec4(0.93, 0.97, 1.0, 1.0);
uniform float light = 1.0;

varying float v_age;
varying float v_seed;
varying vec2 v_uv;

void vertex() {
	v_seed = INSTANCE_CUSTOM.g;
	float born = INSTANCE_CUSTOM.r;
	v_age = clamp((now - born) / max(lifetime, 0.001), 0.0, 1.0);
	VERTEX.x *= mix(width_start, width_end, v_age);
	VERTEX.z *= length_m;
	v_uv = UV;
}

void fragment() {
	float across = abs(v_uv.x - 0.5);
	float along = abs(v_uv.y - 0.5);
	float shape = smoothstep(0.5, 0.10, across) * smoothstep(0.5, 0.03, along);
	float base = texture(foam_tex, v_uv * vec2(1.7, 1.1) + vec2(v_seed * 3.3, v_seed * 1.9)).r;
	float grain = texture(noise_tex, v_uv * vec2(3.0, 2.0) + vec2(v_seed * 4.7, v_seed * 1.3)).r;
	float streak = texture(noise_tex, v_uv * vec2(9.0, 1.2) + vec2(v_seed * 7.7, v_seed * 0.7)).g;
	float mask = clamp(base * 0.55 + grain * 0.5 + streak * 0.55, 0.0, 1.0);
	float foam = smoothstep(0.16, 0.72, mask);
	float fade = (1.0 - v_age) * (1.0 - v_age);
	ALBEDO = tint.rgb * light;
	ALPHA = clamp(fade * shape * (0.35 + 0.65 * foam) * strength, 0.0, 1.0);
}
"""


func _attach_wake(boat: Node3D) -> BoatRig:
	var rig := BoatRig.new()
	rig.node = boat
	var holder := Node3D.new()
	holder.name = "Wake"
	boat.add_child(holder)
	rig.stern.append(_stern_sprayer(holder, -1.0, "SternSprayL"))
	rig.stern.append(_stern_sprayer(holder, 1.0, "SternSprayR"))
	rig.rooster = _rooster_tail(holder)
	rig.bow.append(_bow_sprayer(holder, -1.0, "BowSprayL"))
	rig.bow.append(_bow_sprayer(holder, 1.0, "BowSprayR"))
	return rig


func _new_sprayer(pname: String, parent: Node3D, local: Vector3, amount: int, lifetime: float) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = pname
	p.local_coords = false
	p.amount = amount
	p.amount_ratio = 1.0
	p.lifetime = lifetime
	p.explosiveness = 0.0
	p.randomness = 0.4
	p.fixed_fps = 60
	p.interpolate = true
	p.emitting = false
	p.position = local
	p.visibility_aabb = AABB(Vector3(-10.0, -8.0, -10.0), Vector3(28.0, 26.0, 28.0))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(p)
	return p


func _stern_sprayer(parent: Node3D, side: float, pname: String) -> GPUParticles3D:
	var p := _new_sprayer(pname, parent, Vector3(0.95 * side, -0.15, 3.3), 30, 1.0)
	p.process_material = _spray_process(Vector3(0.0, 0.55, 1.0), 24.0, 2.0, 5.0, Vector3(0.0, -9.8, 0.0), 0.35, 1.5, 0.55, 1.1, 0.3)
	p.draw_pass_1 = _particle_quad(_smoke_tex, Color(0.90, 0.96, 1.0), false)
	return p


func _rooster_tail(parent: Node3D) -> GPUParticles3D:
	var p := _new_sprayer("RoosterTail", parent, Vector3(0.0, 0.05, 3.6), 44, 1.1)
	p.process_material = _spray_process(Vector3(0.0, 1.0, 0.16), 9.0, 7.0, 10.0, Vector3(0.0, -6.5, 0.0), 0.28, 1.05, 0.9, 0.5, 0.18)
	p.draw_pass_1 = _particle_quad(_glow_tex, Color(0.97, 1.0, 1.0), true)
	return p


func _bow_sprayer(parent: Node3D, side: float, pname: String) -> GPUParticles3D:
	var p := _new_sprayer(pname, parent, Vector3(0.75 * side, 0.0, -2.7), 22, 0.6)
	p.process_material = _spray_process(Vector3(0.8 * side, 0.55, -0.25), 16.0, 3.0, 6.0, Vector3(0.0, -9.8, 0.0), 0.3, 1.2, 0.5, 0.8, 0.25)
	p.draw_pass_1 = _particle_quad(_smoke_tex, Color(0.88, 0.95, 1.0), false)
	return p


func _spray_process(dir: Vector3, spread: float, vmin: float, vmax: float, gravity: Vector3,
		scale0: float, scale1: float, alpha: float, damping: float, randomness: float) -> ParticleProcessMaterial:
	var m := ParticleProcessMaterial.new()
	m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	m.emission_sphere_radius = 0.3
	m.direction = dir.normalized()
	m.spread = spread
	m.initial_velocity_min = vmin
	m.initial_velocity_max = vmax
	m.gravity = gravity
	m.damping_min = damping
	m.damping_max = damping
	m.lifetime_randomness = randomness
	m.scale_min = 1.0
	m.scale_max = 1.0
	m.scale_curve = _curve_tex(scale0, scale1)
	m.color_ramp = _ramp_tex(alpha)
	m.angle_min = 0.0
	m.angle_max = 360.0
	m.angular_velocity_min = -25.0
	m.angular_velocity_max = 25.0
	m.inherit_velocity_ratio = 0.35
	return m


func _curve_tex(from: float, to: float) -> CurveTexture:
	var curve := Curve.new()
	curve.add_point(Vector2(0.0, from))
	curve.add_point(Vector2(1.0, to))
	var tex := CurveTexture.new()
	tex.curve = curve
	tex.texture_mode = CurveTexture.TEXTURE_MODE_RGB
	return tex


func _ramp_tex(alpha: float) -> GradientTexture1D:
	var grad := Gradient.new()
	grad.set_color(0, Color(1.0, 1.0, 1.0, alpha))
	grad.add_point(0.35, Color(1.0, 1.0, 1.0, alpha * 0.75))
	grad.set_color(1, Color(1.0, 1.0, 1.0, 0.0))
	var tex := GradientTexture1D.new()
	tex.gradient = grad
	return tex


func _particle_quad(tex: Texture2D, tint: Color, additive: bool) -> QuadMesh:
	var key := "%s|%s|%s" % [tex.resource_path, tint.to_html(), additive]
	var mesh: QuadMesh = _quad_mats.get(key)
	if mesh != null:
		return mesh
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.vertex_color_use_as_albedo = true
	mat.albedo_texture = tex
	mat.albedo_color = tint
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	mat.disable_receive_shadows = true
	mat.roughness = 1.0
	mesh = QuadMesh.new()
	mesh.size = Vector2.ONE
	mesh.material = mat
	mesh.set_meta(&"tint", tint)
	_quad_mats[key] = mesh
	return mesh


func _attach_foam(slot: Slot) -> void:
	var rig := slot.rig
	if rig == null:
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _foam_mesh
	mm.instance_count = FOAM_MAX
	mm.custom_aabb = AABB(Vector3(-4000.0, -80.0, -4000.0), Vector3(8000.0, 160.0, 8000.0))
	for i in FOAM_MAX:
		mm.set_instance_transform(i, _zero_xf)
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Foam_" + slot.boat_name
	mmi.multimesh = mm
	mmi.material_override = _foam_mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	rig.mm = mm
	rig.foam = mmi
	rig.born = PackedFloat32Array()
	rig.born.resize(FOAM_MAX)
	rig.born.fill(-1000.0)
	rig.head = 0
	rig.live = 0
	rig.last_drop = Vector3(slot.spot.x, 0.0, slot.spot.z)
