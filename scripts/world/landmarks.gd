class_name Landmarks
extends Node3D
## The set pieces of San Verano: the pier with its Ferris wheel, the lighthouse, the port cranes and
## the container ship, the marina, the gas station and the diner, the radio mast and the hillside
## letters, and the blimp that circles the bay.  Builds the models, their colliders, the entries
## for the night light map and the few moving parts.

const PIER_ORIGIN := Vector3(838.0, 0.0, -200.0)
const DECK_Y := 3.0
const PIER_LEN := 150.0
const END_LEN := 46.0
const END_W := 38.0
const PIER_W := 14.0
const HUB_H := 28.0
const WHEEL_R := 22.0
const CRANE_X: Array[float] = [-1262.0, -1168.0, -1000.0]
const CRANE_Z := 292.0
const SHIP_POS := Vector3(-1215.0, 0.0, 327.0)
const DOCK_X: Array[float] = [-420.0, -330.0, -240.0]
const DOCK_Z := 320.3            # the gangway of the dock model starts 8.3 m north of this, at the quay wall
const MAST_POS := Vector2(-1230.0, -960.0)
const BLIMP_C := Vector2(-250.0, -250.0)
const BLIMP_R := Vector2(760.0, 520.0)
const BLIMP_Y := 270.0
const GAS_POS := Vector3(-590.0, 2.15, -380.0)
const DINER_POS := Vector3(-586.0, 2.15, -318.0)
const LETTER_SCALE := 1.5
const PLATFORM_H := 2.75           ## boarding platform above the pier deck
const PLATFORM_HALF := Vector2(2.2, 1.9)
const STAIR_RUN := 3.6
const SEAT_X := 0.60               ## benches sit this far from the cabin centre, toward +/- X
const SEAT_Y := -2.35              ## hip height inside the cabin (pivot at 0, floor at -2.90)
const WHEEL_SPEED := 0.11          ## rad/s with nobody riding
const RIDE_SPEED := 0.13           ## rad/s with a rider
const HURRY_SPEED := 0.26          ## rad/s when the rider wants off
const BOARD_SPEED := 0.16          ## rad/s while the wheel brings the next cabin round
const WHEEL_ACCEL := 0.07          ## rad/s^2
const STOP_DECEL := 0.10           ## rad/s^2
const HOP_ANGLE := 0.85            ## a cabin this close to the bottom (either side) can be left at once

enum Ride { NONE, BOARDING, RIDING, EXITING }
const WARM := Color(1.0, 0.78, 0.50)
const COOL := Color(0.82, 0.90, 1.0)
const PINK := Color(1.0, 0.36, 0.62)

var main: Node
var layout: CityLayout
var lamps: Array = []
var _wheel: Node3D
var _gondolas: Array[Node3D] = []
var _seats: Array = []              ## per cabin: [seat at -X, seat at +X]
var extra: Array = []               ## set dressing handed to Props: [model, pos, basis, color, custom]
var _lights_mat: StandardMaterial3D  ## the bulbs of the market string lights
var _walkers: Array = []            ## {body, zone, target, t, state, pace, from, stuck_t, rng, flee_t, flee_to, ...}
var _guests := 0
var _people: Array[Character] = []   ## every guest of the promenade (panic, crime bookkeeping)
var _rise_info := {}                 ## per seated guest: where to stand when they get up
var _attacker := {}                  ## per guest: who hurt them last
var _crowd_rng := RandomNumberGenerator.new()
var _performers := {}                ## per busker / fisherman: {home, yaw, via, state, path, t, danger, from, stuck, prop, line, bobber, audio}
var _taken: Array = []              ## per cabin: [bench at -X taken, bench at +X taken]
var _riders: Array = []             ## {cabin, bench, body, seat, phase, rate, side}
var _wheel_a := 0.0                ## wheel angle in rad (not wrapped)
var _wheel_w := WHEEL_SPEED        ## angular speed in rad/s
var _ride := Ride.NONE
var _rider: Player
var _ride_seat: Node3D
var _ride_index := -1
var _board_side := 1.0
var _ride_start_a := 0.0
var _ride_t := 0.0
var _stop_target := 0.0
var _beam_node: Node3D
var _beam_mat: ShaderMaterial
var _beam_lights: Array[SpotLight3D] = []
var _blimp: Node3D
var _blimp_a := 0.6
var _boats: Array[Node3D] = []
var _time := 0.0


## The strip of the block east of Av. Central that holds the gas station and the diner.
const KEEP_CLEAR := Rect2(-620.0, -406.0, 52.0, 110.0)

## Keeps the lots that hold the gas station and the diner free of buildings.  Call after
## CityLayout.build_roads() and before Buildings.build().
static func reserve_lots(_layout: CityLayout) -> void:
	Buildings.keep_clear = [KEEP_CLEAR]


func build(main_node: Node) -> void:
	main = main_node
	layout = main.get("layout") as CityLayout
	_build_pier()
	_build_lighthouse()
	_build_port()
	_build_marina()
	_build_waterfront()
	_build_roadside()
	_build_mast_and_letters()
	_build_blimp()


func _process(delta: float) -> void:
	_time += delta
	var night: float = Game.night_factor
	if _beam_node != null:
		_beam_node.rotate_y(delta * 0.45)
		_beam_node.visible = night > 0.03
		_beam_mat.set_shader_parameter("strength", 0.07 * night)
		for l in _beam_lights:
			l.light_energy = 40.0 * night
	if _blimp != null:
		_blimp_a = fmod(_blimp_a + delta * 0.016, TAU)
		var p := Vector3(BLIMP_C.x + BLIMP_R.x * cos(_blimp_a), BLIMP_Y + 6.0 * sin(_blimp_a * 3.0), BLIMP_C.y + BLIMP_R.y * sin(_blimp_a))
		var v := Vector3(-BLIMP_R.x * sin(_blimp_a), 0.0, BLIMP_R.y * cos(_blimp_a)).normalized()
		_blimp.global_transform = Transform3D(Basis.looking_at(v, Vector3.UP) * Basis(Vector3.UP, PI * 0.5), p)
	for i in _boats.size():
		var b := _boats[i]
		b.position.y = 0.05 * sin(_time * 0.9 + i * 1.7)
		b.rotation.z = deg_to_rad(1.6) * sin(_time * 0.7 + i * 2.3)
		b.rotation.x = deg_to_rad(0.8) * sin(_time * 0.5 + i)
	_update_riders(delta)
	_update_crowd(delta)
	if _lights_mat != null:
		_lights_mat.albedo_color = Color(1.0, 0.80, 0.50) * lerpf(0.9, 3.2, clampf(night, 0.0, 1.0))


func _physics_process(delta: float) -> void:
	if _wheel != null:
		_update_wheel(delta)


# ------------------------------------------------------------------ helpers

func _model(id: String) -> Node3D:
	var path := "res://assets/models/landmarks/%s.glb" % id
	if not ResourceLoader.exists(path):
		push_warning("Landmarks: missing model " + path)
		return null
	var n: Node3D = (load(path) as PackedScene).instantiate()
	PropMats.fix(n)
	add_child(n)
	return n


func _prop(id: String, pos: Vector3, basis := Basis.IDENTITY) -> Node3D:
	var path := "res://assets/models/props/%s.glb" % id
	if not ResourceLoader.exists(path):
		return null
	var n: Node3D = (load(path) as PackedScene).instantiate()
	PropMats.fix(n)
	add_child(n)
	n.global_transform = Transform3D(basis, pos)
	return n


func _body(body_name: String) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = body_name
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	add_child(body)
	return body


func _box(body: StaticBody3D, size: Vector3, pos: Vector3, basis := Basis.IDENTITY) -> void:
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = size
	cs.shape = sh
	cs.transform = Transform3D(basis, pos)
	body.add_child(cs)


## A box that runs from a to b (centres of its two ends).
func _beam(body: StaticBody3D, a: Vector3, b: Vector3, width: float, thick: float) -> void:
	var z := (b - a).normalized()
	var x := Vector3.UP.cross(z)
	if x.length() < 0.01:
		x = Vector3.RIGHT
	x = x.normalized()
	var y := z.cross(x)
	_box(body, Vector3(width, thick, a.distance_to(b)), (a + b) * 0.5, Basis(x, y, z))


func _cylinder(body: StaticBody3D, radius: float, height: float, pos: Vector3) -> void:
	var cs := CollisionShape3D.new()
	var sh := CylinderShape3D.new()
	sh.radius = radius
	sh.height = height
	cs.shape = sh
	cs.position = pos
	body.add_child(cs)


func _lamp(pos: Vector3, color: Color, radius: float) -> void:
	lamps.append({"pos": pos, "color": color, "radius": radius})


## Faces the model's +Z along dir (a horizontal vector), +X to the left of it.
func _facing(dir: Vector3) -> Basis:
	var z := Vector3(dir.x, 0.0, dir.z).normalized()
	return Basis(Vector3.UP.cross(z), Vector3.UP, z)


# ------------------------------------------------------------------ pier and Ferris wheel

func _build_pier() -> void:
	var pier := _model("pier")
	if pier == null:
		return
	pier.global_position = PIER_ORIGIN
	var wheel := _model("ferris_wheel")
	if wheel != null:
		wheel.global_position = PIER_ORIGIN + Vector3(PIER_LEN + END_LEN * 0.5, DECK_Y + HUB_H, 0.0)
		_wheel = wheel.find_child("Wheel", true, false) as Node3D
		if _wheel != null:
			for i in 16:
				var g := _wheel.find_child("Gondola_%02d" % i, true, false) as Node3D
				if g != null:
					_gondolas.append(g)
					var pair: Array[Node3D] = []
					for s: float in [-1.0, 1.0]:
						var seat := Node3D.new()
						seat.name = "SeatA" if s < 0.0 else "SeatB"
						# a bench along the X wall, facing the middle of the cabin
						seat.transform = Transform3D(Basis(Vector3.UP, s * PI * 0.5), Vector3(s * SEAT_X, SEAT_Y, 0.0))
						g.add_child(seat)
						pair.append(seat)
					_seats.append(pair)
			_build_riders()
			add_to_group(&"interactables")
	var o := PIER_ORIGIN
	var body := _body("PierBody")
	_box(body, Vector3(PIER_LEN, 0.5, PIER_W), o + Vector3(PIER_LEN * 0.5, DECK_Y - 0.25, 0.0))
	_box(body, Vector3(END_LEN, 0.5, END_W), o + Vector3(PIER_LEN + END_LEN * 0.5, DECK_Y - 0.25, 0.0))
	_beam(body, o + Vector3(-38.0, 1.99 - 0.15, 0.0), o + Vector3(0.0, DECK_Y - 0.15, 0.0), PIER_W, 0.3)
	for sz: float in [-1.0, 1.0]:
		_box(body, Vector3(PIER_LEN, 1.1, 0.12), o + Vector3(PIER_LEN * 0.5, DECK_Y + 0.55, sz * PIER_W * 0.5))
		_box(body, Vector3(END_LEN, 1.1, 0.12), o + Vector3(PIER_LEN + END_LEN * 0.5, DECK_Y + 0.55, sz * END_W * 0.5))
		_box(body, Vector3(0.12, 1.1, (END_W - PIER_W) * 0.5), o + Vector3(PIER_LEN, DECK_Y + 0.55, sz * (PIER_W + END_W) * 0.25))
		_box(body, Vector3(1.1, 8.8, 1.1), o + Vector3(0.8, DECK_Y + 4.4, sz * (PIER_W * 0.5 + 0.55)))
		_box(body, Vector3(4.2, 2.9, 3.2), o + Vector3(PIER_LEN + 5.0, DECK_Y + 1.45, sz * (END_W * 0.5 - 5.0)))
		for sx: float in [-1.0, 1.0]:
			_beam(body, o + Vector3(PIER_LEN + END_LEN * 0.5 + sx * 9.5, DECK_Y + 0.6, sz * 3.6),
					o + Vector3(PIER_LEN + END_LEN * 0.5, DECK_Y + HUB_H, sz * 2.55), 0.9, 0.9)
	_box(body, Vector3(0.12, 1.1, END_W), o + Vector3(PIER_LEN + END_LEN, DECK_Y + 0.55, 0.0))
	_box(body, Vector3(4.2, 2.9, 3.2), o + Vector3(PIER_LEN + END_LEN - 5.0, DECK_Y + 1.45, 0.0))
	_box(body, Vector3(2.4, 2.6, 3.0), o + Vector3(PIER_LEN + END_LEN * 0.5 - 12.5, DECK_Y + 1.3, 0.0))
	# boarding platform, stairs and rails
	var pc := wheel_platform()
	_box(body, Vector3(PLATFORM_HALF.x * 2.0, 0.25, PLATFORM_HALF.y * 2.0), pc + Vector3(0.0, -0.125, 0.0))
	for sz: float in [-1.0, 1.0]:
		_beam(body, pc + Vector3(0.0, -0.13, sz * PLATFORM_HALF.y), pc + Vector3(0.0, -PLATFORM_H - 0.13, sz * (PLATFORM_HALF.y + STAIR_RUN)), 1.7, 0.2)
		_box(body, Vector3(1.7, 1.3, 1.8), pc + Vector3(0.0, -PLATFORM_H + 0.65, sz * (PLATFORM_HALF.y + 0.9)))
		_box(body, Vector3(1.7, 0.6, 0.9), pc + Vector3(0.0, -PLATFORM_H + 0.30, sz * (PLATFORM_HALF.y + 2.25)))
		for sx: float in [-1.0, 1.0]:
			_box(body, Vector3(1.32, 1.0, 0.08), pc + Vector3(sx * 1.54, 0.5, sz * PLATFORM_HALF.y))
			_box(body, Vector3(0.18, 2.8, 0.18), pc + Vector3(sx * 1.08, -PLATFORM_H + 1.4, sz * (PLATFORM_HALF.y + 3.78)))
	# night lighting
	for k in 8:
		_lamp(o + Vector3(10.0 + 17.0 * k, DECK_Y + 4.2, -6.5 if k % 2 == 0 else 6.5), WARM, 11.0)
	for k in 3:
		_lamp(o + Vector3(PIER_LEN + 6.0 + 16.0 * k, DECK_Y + 4.2, END_W * 0.5 - 2.0), WARM, 11.0)
		_lamp(o + Vector3(PIER_LEN + 6.0 + 16.0 * k, DECK_Y + 4.2, -END_W * 0.5 + 2.0), WARM, 11.0)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			_lamp(pc + Vector3(sx * 2.05, 2.3, sz * (PLATFORM_HALF.y - 0.12)), WARM, 7.0)
	_lamp(o + Vector3(PIER_LEN + END_LEN * 0.5, DECK_Y + 8.0, 0.0), PINK, 34.0)
	_lamp(o + Vector3(0.8, DECK_Y + 5.0, 0.0), PINK, 12.0)


# ------------------------------------------------------------------ the Ferris wheel ride
## Centre of the boarding platform under the wheel.
func wheel_platform() -> Vector3:
	return PIER_ORIGIN + Vector3(PIER_LEN + END_LEN * 0.5, DECK_Y + PLATFORM_H, 0.0)


func _on_platform(p: Node3D) -> bool:
	var d := p.global_position - wheel_platform()
	return absf(d.x) <= PLATFORM_HALF.x + 0.15 and absf(d.z) <= PLATFORM_HALF.y + 0.15 \
			and d.y > -0.6 and d.y < 1.5


## HUD text when the player can use the wheel with F, else "".
func interact_prompt(player: Node3D) -> String:
	if _ride == Ride.NONE:
		if player != null and player.get("current_vehicle") == null and player.get("seated_in") == null \
				and bool(player.call("is_alive")) and _on_platform(player):
			return "F  Ride the Ferris wheel"
	elif _ride == Ride.RIDING and player == _rider and _ride_t < 10.0:
		return "F  %s    C  Change view" % _exit_verb()
	return ""


func interact(player: Node3D) -> void:
	if _ride == Ride.NONE:
		if interact_prompt(player) != "":
			_begin_boarding()
	elif _ride == Ride.RIDING and player == _rider:
		_begin_exit()


## People in the cabins.  They sit the way the player does, look out at the view, and follow the
## player with their eyes when the player is on the pier.  Cabins 3 and 11 never hold more than
## one rider, so there is always a bench free somewhere.
func _build_riders() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4411
	_taken.clear()
	for k in _gondolas.size():
		var pair: Array = _seats[k]
		var taken := [false, false]
		var r := rng.randf()
		var n := 0 if r < 0.16 else (1 if r < 0.60 else 2)
		if k % 8 == 3:
			n = mini(n, 1)
		var first := rng.randi() % 2
		for j in n:
			var s := (first + j) % 2
			var seat: Node3D = pair[s]
			var c := Character.new()
			c.name = "Rider_%02d_%d" % [k, s]
			c.configure(CharLook.random(rng))
			add_child(c)
			c.anim_lod = 2
			c.sit(seat, seat.global_transform, 0.9)
			c.anim.wheel = Vector3(0.0, rng.randf_range(0.0, 0.06), -rng.randf_range(0.32, 0.40))
			c.anim.seat_legs = Vector2(rng.randf_range(0.44, 0.49), rng.randf_range(0.46, 0.53))
			c.anim.seat_recline = rng.randf_range(0.02, 0.14)
			c.anim.variation = rng.randf()
			for m: Node in c.model.find_children("*", "MeshInstance3D", true, false):
				var mi := m as MeshInstance3D
				mi.visibility_range_end = 380.0
				mi.visibility_range_end_margin = 30.0
			taken[s] = true
			_riders.append({"cabin": k, "bench": s, "body": c, "seat": seat,
					"phase": rng.randf() * TAU, "rate": rng.randf_range(0.12, 0.3),
					"side": 1.0 if rng.randf() < 0.5 else -1.0})
		_taken.append(taken)


func _update_riders(delta: float) -> void:
	if _riders.is_empty():
		return
	var cam := get_viewport().get_camera_3d()
	var eye := cam.global_position if cam != null else wheel_platform()
	var p := Game.player as Node3D
	var pp := p.global_position if p != null else eye
	var watch := p != null and pp.distance_squared_to(wheel_platform()) < 40.0 * 40.0
	var k := 1.0 - exp(-delta * 3.0)
	for r: Dictionary in _riders:
		if not is_instance_valid(r["body"]):
			continue
		var c: Character = r["body"]
		var seat: Node3D = r["seat"]
		var d2 := eye.distance_squared_to(seat.global_position)
		var lod := 0 if d2 < 30.0 * 30.0 else (1 if d2 < 90.0 * 90.0 else 2)
		if c.anim_lod != lod:
			c.anim_lod = lod
		if d2 > 130.0 * 130.0:
			continue
		var rate: float = r["rate"]
		var phase: float = r["phase"]
		var yaw: float = float(r["side"]) * (0.55 + 0.35 * sin(_time * rate + phase))
		var pitch := -0.12 + 0.10 * sin(_time * rate * 0.7 + phase * 1.7)
		if watch:
			var head := seat.global_position + Vector3(0.0, 0.62, 0.0)
			var to := pp - head
			if to.length_squared() < 26.0 * 26.0:
				var local := seat.global_basis.inverse() * to
				var wy := atan2(-local.x, -local.z)
				if absf(wy) < 1.9:
					yaw = clampf(wy, -1.2, 1.2)
					pitch = clampf(atan2(local.y, Vector2(local.x, local.z).length()), -0.6, 0.6)
		c.anim.look_yaw = lerpf(c.anim.look_yaw, yaw, k)
		c.anim.look_pitch = lerpf(c.anim.look_pitch, pitch, k)


func _cabin_free(k: int) -> bool:
	return _seat_free(k, 0) or _seat_free(k, 1)


func _seat_free(k: int, bench: int) -> bool:
	return k >= _taken.size() or not bool(_taken[k][bench])


func rider_count() -> int:
	return _riders.size()


func free_cabins() -> int:
	var n := 0
	for k in _gondolas.size():
		if _cabin_free(k):
			n += 1
	return n


## A cabin with two riders (-1 when there is none).
func full_cabin() -> int:
	for k in _taken.size():
		if _taken[k][0] and _taken[k][1]:
			return k
	return -1


## A cabin with one rider (-1 when there is none).
func single_cabin() -> int:
	for k in _taken.size():
		if _taken[k][0] != _taken[k][1]:
			return k
	return -1


## World position of the hanger of cabin k.
func cabin_position(k: int) -> Vector3:
	return _gondolas[k].global_position if k >= 0 and k < _gondolas.size() else wheel_platform()


## How far cabin k still has to turn before it hangs at the bottom of the wheel (0 = there).
func _gondola_ahead(k: int) -> float:
	return fposmod(-(TAU * k / 16.0 + _wheel_a + PI * 0.5), TAU)


func _begin_boarding() -> void:
	# the cabin that can be stopped at the bottom soonest
	var need := _wheel_w * _wheel_w / (2.0 * STOP_DECEL) + 0.02
	var best := -1
	var best_d := 1.0e9
	for k in _gondolas.size():
		var d := _gondola_ahead(k)
		if d >= need and d < best_d and _cabin_free(k):
			best_d = d
			best = k
	if best < 0:
		return
	_ride_index = best
	_stop_target = _wheel_a + best_d
	_ride = Ride.BOARDING


## What F does for the rider right now.
func _exit_verb() -> String:
	var phi := absf(wrapf(TAU * _ride_index / 16.0 + _wheel_a + PI * 0.5, -PI, PI))
	if phi <= HOP_ANGLE:
		return "Step off" if absf(WHEEL_R * sin(phi)) <= PLATFORM_HALF.x else "Hop down"
	return "Get off at the bottom"


func _begin_exit() -> void:
	var ahead := _gondola_ahead(_ride_index)
	var past := fposmod(TAU - ahead, TAU)
	var glide := _wheel_w * _wheel_w / (2.0 * STOP_DECEL)
	if ahead <= HOP_ANGLE:
		# on its way down and low enough: stop at the platform, or as soon as the wheel can
		_stop_target = _wheel_a + maxf(ahead, glide)
	elif past <= HOP_ANGLE:
		# past the platform and still low: stop right here and hop down to the deck
		_stop_target = _wheel_a + glide
	else:
		_stop_target = _wheel_a + ahead
	_ride = Ride.EXITING


func _seat_rider() -> void:
	var p := Game.player as Player
	if p == null or not p.alive or p.current_vehicle != null or p.seated_in != null or not _on_platform(p):
		_ride = Ride.NONE
		return
	var g := _gondolas[_ride_index]
	var local := g.to_local(p.global_position)
	var pair: Array = _seats[_ride_index]
	_board_side = 1.0 if local.z >= 0.0 else -1.0
	var idx := 0 if local.x <= 0.0 else 1
	if not _seat_free(_ride_index, idx):
		idx = 1 - idx
	if not _seat_free(_ride_index, idx):
		_ride = Ride.NONE
		return
	_ride_seat = pair[idx]
	_rider = p
	p.begin_ride(self, _ride_seat, 0.9)
	_ride = Ride.RIDING
	_ride_start_a = _wheel_a
	_ride_t = 0.0
	Sfx.play("car_door", p.global_position, -8.0, 1.2)


func _release_rider() -> void:
	var p := _rider
	var side := _board_side
	var phi := wrapf(TAU * _ride_index / 16.0 + _wheel_a + PI * 0.5, -PI, PI)   # angle from the bottom
	var dx := WHEEL_R * sin(phi)
	var c := wheel_platform()
	_ride = Ride.NONE
	_rider = null
	_ride_seat = null
	if p == null or not is_instance_valid(p):
		return
	var pos := c + Vector3(dx, 0.03, side * 1.66)
	if absf(dx) > PLATFORM_HALF.x + 0.4:
		# hopped down from a cabin that is past the platform
		pos = Vector3(c.x + dx, PIER_ORIGIN.y + DECK_Y + 0.05, c.z + side * 2.4)
	p.end_ride(pos, Util.yaw_from_dir(Vector3(0.0, 0.0, -side)))
	if Game.hud != null:
		Game.notify_ui("Thanks for riding the San Verano Wheel", "info")


func _update_wheel(delta: float) -> void:
	match _ride:
		Ride.BOARDING:
			var bp := Game.player as Node3D
			if bp == null or not _on_platform(bp):
				_ride = Ride.NONE
		Ride.RIDING, Ride.EXITING:
			_ride_t += delta
			if _rider == null or not is_instance_valid(_rider) or _rider.seated_in != _ride_seat or not _rider.alive:
				_ride = Ride.NONE
				_rider = null
				_ride_seat = null
	var want := WHEEL_SPEED
	var stopping := false
	match _ride:
		Ride.BOARDING:
			want = BOARD_SPEED
			stopping = true
		Ride.RIDING:
			want = RIDE_SPEED
			if _wheel_a - _ride_start_a >= TAU - 0.35:
				_begin_exit()
		Ride.EXITING:
			want = HURRY_SPEED if _stop_target - _wheel_a > 0.9 else RIDE_SPEED
			stopping = true
	if stopping:
		want = minf(want, sqrt(2.0 * STOP_DECEL * maxf(_stop_target - _wheel_a, 0.0)))
	if _wheel_w < want:
		_wheel_w = minf(want, _wheel_w + WHEEL_ACCEL * delta)
	else:
		_wheel_w = maxf(want, _wheel_w - STOP_DECEL * delta)
	if stopping and _stop_target - _wheel_a <= 0.002:
		_wheel_a = maxf(_wheel_a, _stop_target)
		_wheel_w = 0.0
		if _ride == Ride.BOARDING:
			_seat_rider()
		else:
			_release_rider()
	else:
		_wheel_a += _wheel_w * delta
	_wheel.rotation.z = fmod(_wheel_a, TAU)
	for g in _gondolas:
		g.rotation.z = -_wheel.rotation.z

# ------------------------------------------------------------------ lighthouse

func _build_lighthouse() -> void:
	var n := _model("lighthouse")
	if n == null:
		return
	var c := CityLayout.LIGHT_C
	var base := Vector3(c.x, layout.height_at(c.x, c.y) - 0.1, c.y)
	n.global_position = base
	var body := _body("LighthouseBody")
	_cylinder(body, 4.6, 30.0, base + Vector3(0.0, 15.0, 0.0))
	_box(body, Vector3(8.0, 3.6, 6.0), base + Vector3(-11.0, 1.8, -2.0))
	# the rotating beam: two cones of light and two spot lights
	_beam_node = Node3D.new()
	_beam_node.name = "Beam"
	add_child(_beam_node)
	_beam_node.global_position = base + Vector3(0.0, 31.0, 0.0)
	_beam_mat = ShaderMaterial.new()
	_beam_mat.shader = preload("res://shaders/beam.gdshader")
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var length := 260.0
	var segs := 20
	for dir: float in [1.0, -1.0]:
		for k in segs:
			var a0 := TAU * k / segs
			var a1 := TAU * (k + 1) / segs
			var n0 := Vector3(cos(a0) * 1.0, sin(a0) * 1.0, 0.0)
			var n1 := Vector3(cos(a1) * 1.0, sin(a1) * 1.0, 0.0)
			var f0 := Vector3(cos(a0) * 11.0, sin(a0) * 11.0, -dir * length)
			var f1 := Vector3(cos(a1) * 11.0, sin(a1) * 11.0, -dir * length)
			st.set_color(Color(1.0, 0.95, 0.80, 1.0))
			st.add_vertex(n0)
			st.set_color(Color(1.0, 0.95, 0.80, 0.0))
			st.add_vertex(f0)
			st.set_color(Color(1.0, 0.95, 0.80, 0.0))
			st.add_vertex(f1)
			st.set_color(Color(1.0, 0.95, 0.80, 1.0))
			st.add_vertex(n0)
			st.set_color(Color(1.0, 0.95, 0.80, 0.0))
			st.add_vertex(f1)
			st.set_color(Color(1.0, 0.95, 0.80, 1.0))
			st.add_vertex(n1)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _beam_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_beam_node.add_child(mi)
	for dir: float in [1.0, -1.0]:
		var l := SpotLight3D.new()
		l.spot_range = 420.0
		l.spot_angle = 5.0
		l.spot_attenuation = 0.35
		l.light_color = Color(1.0, 0.95, 0.82)
		l.light_volumetric_fog_energy = 6.0
		l.shadow_enabled = false
		l.light_energy = 0.0
		_beam_node.add_child(l)
		if dir < 0.0:
			l.rotation.y = PI
		_beam_lights.append(l)


# ------------------------------------------------------------------ port

func _build_port() -> void:
	for i in CRANE_X.size():
		var n := _model("gantry_crane")
		if n == null:
			return
		var p := Vector3(CRANE_X[i], 1.9, CRANE_Z)
		n.global_position = p
		var body := _body("CraneBody%d" % i)
		for sx: float in [-1.0, 1.0]:
			for sz: float in [-1.0, 1.0]:
				_box(body, Vector3(1.7, 44.0, 1.7), p + Vector3(sx * 9.0, 22.0, sz * 7.0))
		_lamp(p + Vector3(0.0, 12.0, 22.0), Color(0.85, 0.92, 1.0), 30.0)
		_lamp(p + Vector3(0.0, 12.0, 4.0), Color(0.85, 0.92, 1.0), 22.0)
	var ship := _model("cargo_ship")
	if ship != null:
		ship.global_position = SHIP_POS
		var body := _body("ShipBody")
		_box(body, Vector3(148.0, 9.0, 23.0), SHIP_POS + Vector3(-2.0, 4.5, 0.0))
		_box(body, Vector3(16.0, 17.0, 21.0), SHIP_POS + Vector3(-60.0, 17.5, 0.0))
		_box(body, Vector3(98.0, 9.0, 21.0), SHIP_POS + Vector3(-1.0, 13.5, 0.0))
		_lamp(SHIP_POS + Vector3(-60.0, 14.0, 0.0), Color(1.0, 0.92, 0.80), 26.0)


# ------------------------------------------------------------------ marina

func _build_marina() -> void:
	for i in DOCK_X.size():
		var n := _model("marina_dock")
		if n == null:
			return
		var o := Vector3(DOCK_X[i], 0.0, DOCK_Z)
		n.global_position = o
		var body := _body("DockBody%d" % i)
		_box(body, Vector3(54.0, 0.7, 2.6), o + Vector3(0.0, 0.2, 0.0))
		for k in 7:
			_box(body, Vector3(1.3, 0.7, 7.5), o + Vector3(-24.0 + k * 8.0, 0.2, 1.3 + 3.75))
		_beam(body, o + Vector3(0.0, 0.4, -1.3), o + Vector3(0.0, 1.94, -8.3), 1.9, 0.3)
		for x: float in [-22.0, -6.0, 10.0, 24.0]:
			_lamp(o + Vector3(x, 3.2, -1.0), WARM, 8.0)
		# boats in the berths between the fingers
		var plan := [0, 2, 3, 5] if i != 1 else [1, 2, 4]
		for k: int in plan:
			var big := (k + i) % 3 == 0
			var b := _model("yacht" if big else "sailboat")
			if b == null:
				continue
			var bx := -24.0 + k * 8.0 + 4.0
			b.global_transform = Transform3D(Basis(Vector3.UP, PI * 0.5 + (0.04 if k % 2 == 0 else -0.05)),
					o + Vector3(bx, 0.0, 1.3 + (8.6 if big else 5.6)))
			_boats.append(b)
			var bb := _body("BoatBody%d_%d" % [i, k])
			_box(bb, Vector3(3.0 if big else 2.9, 3.0 if big else 1.6, 15.0 if big else 9.4), b.position + Vector3(0.0, 1.2 if big else 0.4, 0.0))


# ------------------------------------------------------------------ waterfront dressing

## The Marina Azul promenade (x -520..-215, z 195..312): lamps and palms along the road, a drive-in
## at the west end, a night market under string lights, the fountain court and a cafe terrace.
## Everything that stands is handed to Props, which gives it a MultiMesh instance, a collider and
## a place in the knock-down table; the string lights and the ground decals are built here.
func _dress_promenade() -> void:
	var y := CityLayout.CITY_Y - 0.01
	var body := _body("PromenadeBody")
	var rng := RandomNumberGenerator.new()
	rng.seed = 90417
	var south := Basis.IDENTITY                # the model's front (+Z) looks south, over the water
	var north := Basis(Vector3.UP, PI)
	var east := Basis(Vector3.UP, PI * 0.5)    # ... looks east
	var cols: Array[Color] = [Color(0.86, 0.20, 0.18), Color(0.16, 0.52, 0.62), Color(0.95, 0.72, 0.16),
			Color(0.20, 0.55, 0.32), Color(0.90, 0.42, 0.30), Color(0.45, 0.30, 0.70)]
	# ---- along the road: double lamps with their arms across the promenade, palms between them
	var x := -500.0
	var k := 0
	while x <= -235.0:
		var lp := Vector3(x, y, 201.0)
		_x("street_lamp_double", lp, east)
		_lamp(lp + Vector3(0.0, 8.8, -2.5), WARM, 15.0)
		_lamp(lp + Vector3(0.0, 8.8, 2.5), WARM, 15.0)
		if x + 20.0 <= -235.0:
			_x("palm_a" if k % 2 == 0 else "palm_b", Vector3(x + 20.0, y, 203.0), Basis(Vector3.UP, rng.randf() * TAU))
		x += 40.0
		k += 1
	# ---- the quay edge: bollards, benches and lamps looking over the water
	x = -515.0
	while x <= -220.0:
		_x("bollard", Vector3(x, y, 310.6))
		x += 5.0
	x = -510.0
	while x <= -225.0:
		if not _near_dock(x, 4.0):
			_x("bench", Vector3(x, y, 305.0), south)
		x += 20.0
	x = -505.0
	while x <= -230.0:
		if not _near_dock(x, 5.0):
			var qp := Vector3(x, y, 308.0)
			_x("street_lamp", qp, east)          # the arm reaches north, over the promenade
			_lamp(qp + Vector3(0.0, 8.8, -2.5), WARM, 14.0)
		x += 30.0
	# ---- a row of palms between the court and the quay
	x = -505.0
	k = 0
	while x <= -225.0:
		if not _near_dock(x, 6.0):
			_x("palm_a" if k % 2 == 0 else "palm_b", Vector3(x, y, 293.0), Basis(Vector3.UP, rng.randf() * TAU))
		x += 15.0
		k += 1
	# ---- palms and benches in the strips either side of the market
	x = -500.0
	k = 0
	while x <= -232.0:
		_x("palm_a" if k % 2 == 0 else "palm_b", Vector3(x, y, 222.0), Basis(Vector3.UP, rng.randf() * TAU))
		if k % 2 == 0:
			_x("bench", Vector3(x + 8.0, y, 227.0), south)
			_x("bench", Vector3(x + 8.0, y, 277.0), north)
		x += 16.0
		k += 1
	# ---- the drive-in at the west end
	var cs := Vector3(-506.0, y, 252.0)
	_x("cinema_screen", cs, east)
	_lamp(cs + Vector3(5.0, 6.0, 0.0), Color(0.78, 0.84, 1.0), 30.0)
	var loungers: Array = []
	for row in 4:
		for i in 10:
			if rng.randf() < 0.14:
				continue
			var sp := Vector3(-494.0 + row * 5.0 + rng.randf_range(-0.4, 0.4), y, 243.0 + i * 2.0 + rng.randf_range(-0.25, 0.25))
			var lb := Basis(Vector3.UP, -PI * 0.5 + rng.randf_range(-0.09, 0.09))
			_x("sun_lounger", sp, lb, cols[rng.randi() % cols.size()])
			loungers.append([sp, lb])
	_decal(Vector3(-481.0, y, 252.0), Vector2(40.0, 28.0), "res://assets/textures/props/lawn.png", Color(0.78, 0.82, 0.74))
	# ---- the night market: two rows of stalls facing each other across a lane, under string lights
	var lz := 252.0
	var sx := -452.0
	k = 0
	while sx <= -388.0:
		_x("market_stall", Vector3(sx, y, lz - 6.5), south, cols[k % cols.size()])
		if k % 3 == 1:
			_x("food_cart", Vector3(sx, y, lz + 6.2), north, cols[(k + 2) % cols.size()])
		else:
			_x("market_stall", Vector3(sx, y, lz + 6.5), north, cols[(k + 3) % cols.size()])
		var side := -1.0 if rng.randf() < 0.5 else 1.0
		var cz := lz - 6.9 + rng.randf_range(-0.3, 0.3)
		_x("crate", Vector3(sx + side * 2.5, y, cz), Basis(Vector3.UP, rng.randf() * 0.6))
		if rng.randf() < 0.5:
			_x("crate", Vector3(sx + side * 2.5, y + 0.6, cz), Basis(Vector3.UP, rng.randf() * 0.6))
		if rng.randf() < 0.6:
			_x("barrel", Vector3(sx - side * 2.4, y, lz + 6.6 + rng.randf_range(-0.4, 0.4)))
		if k % 2 == 0:
			_lamp(Vector3(sx, y + 3.4, lz), Color(1.0, 0.80, 0.52), 12.0)
		sx += 8.0
		k += 1
	_x("marina_sign", Vector3(-380.0, y, lz), east)
	_x("marina_sign", Vector3(-460.0, y, lz), east)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var sb := SurfaceTool.new()
	sb.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 10:
		var px := -456.0 + i * 8.0
		var a := Vector3(px, y + 4.3, lz - 4.4)
		var b := Vector3(px, y + 4.3, lz + 4.4)
		for s: float in [-1.0, 1.0]:
			var base := Vector3(px, y, lz + s * 4.4)
			_pole(st, base, 4.4)
			_cylinder(body, 0.07, 4.4, base + Vector3(0.0, 2.2, 0.0))
		_string(st, sb, a, b, 0.55)
		if i < 9:
			_string(st, sb, b, a + Vector3(8.0, 0.0, 0.0), 0.55)
	var lights := MeshInstance3D.new()
	lights.name = "MarketLights"
	var mesh := st.commit()
	sb.commit(mesh)
	_lights_mat = StandardMaterial3D.new()
	_lights_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_lights_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var wire_mat := StandardMaterial3D.new()
	wire_mat.albedo_color = Color(0.07, 0.075, 0.08)
	wire_mat.roughness = 0.55
	wire_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, wire_mat)
	mesh.surface_set_material(1, _lights_mat)
	lights.mesh = mesh
	lights.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(lights)
	# ---- the fountain court
	var fc := Vector3(-330.0, y, 250.0)
	_x("fountain", fc)
	_lamp(fc + Vector3(0.0, 2.6, 0.0), Color(0.55, 0.85, 1.0), 10.0)
	for i in 6:
		var a := TAU * i / 6.0 + 0.3
		var d := Vector3(cos(a), 0.0, sin(a))
		_x("bench", fc + d * 9.5, Basis(Vector3.UP, atan2(-d.x, -d.z)))
		var a2 := a + TAU / 12.0
		var d2 := Vector3(cos(a2), 0.0, sin(a2))
		_x("planter", fc + d2 * 10.0, Basis(Vector3.UP, atan2(-d2.x, -d2.z) - PI * 0.5))
	for i in 4:
		var a := TAU * i / 4.0 + PI * 0.25
		var d := Vector3(cos(a), 0.0, sin(a))
		_x("palm_a" if i % 2 == 0 else "palm_b", fc + d * 15.0, Basis(Vector3.UP, rng.randf() * TAU))
		var b := TAU * i / 4.0
		var e := Vector3(cos(b), 0.0, sin(b))
		var qp := fc + e * 17.0
		_x("street_lamp", qp, Basis(Vector3.UP, atan2(e.z, -e.x)))
		_lamp(qp - e * 2.5 + Vector3(0.0, 8.8, 0.0), WARM, 15.0)
	_decal(fc, Vector2(40.0, 40.0), "res://assets/textures/props/plaza_mosaic.png")
	# ---- the cafe terrace
	var kc := Vector3(-262.0, y, 217.0)
	_x("kiosk", kc, south)
	_lamp(kc + Vector3(0.0, 2.3, 2.8), Color(1.0, 0.86, 0.66), 12.0)
	var tables: Array = []
	for ix in 6:
		for iz in 4:
			if rng.randf() < 0.12:
				continue
			var tp := Vector3(-281.0 + ix * 7.5 + rng.randf_range(-1.0, 1.0), y, 229.5 + iz * 6.5 + rng.randf_range(-0.9, 0.9))
			var tb := Basis(Vector3.UP, rng.randf() * TAU)
			_x("cafe_table", tp, tb, cols[rng.randi() % cols.size()])
			tables.append([tp, tb])
	var hz := 226.0
	while hz <= 256.0:
		_x("planter", Vector3(-290.0, y, hz), east)
		_x("planter", Vector3(-234.0, y, hz), east)
		hz += 2.4
	var hx := -287.6
	while hx <= -236.0:
		_x("planter", Vector3(hx, y, 259.0), south)
		hx += 2.4
	_lamp(Vector3(-262.0, y + 3.0, 238.0), WARM, 14.0)
	_lamp(Vector3(-262.0, y + 3.0, 251.0), WARM, 14.0)
	for tp: Vector3 in [fc + Vector3(11.0, 0.0, 11.0), fc + Vector3(-11.0, 0.0, -11.0), Vector3(-380.0, y, 263.0),
			Vector3(-460.0, y, 241.0), Vector3(-262.0, y, 262.5)]:
		_x("trash_can", tp)
	_build_crowd(tables, loungers)


## People on the promenade: vendors behind the stalls, strollers in the market lane and round the
## fountain, guests at the cafe tables and an audience on the cinema lawn.  The strollers walk
## between random spots of their zone and stop to use a phone or chat.  Every guest can be shot;
## a gunshot or an explosion makes everyone nearby get up and run.
func _build_crowd(tables: Array, loungers: Array) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77123
	_crowd_rng.seed = 5150
	var y := CityLayout.CITY_Y - 0.01
	var lz := 252.0
	var fc := Vector3(-330.0, y, 250.0)
	# vendors behind the counters of the north row
	var sx := -452.0
	var k := 0
	while sx <= -388.0:
		if k % 3 != 2:
			_person(Vector3(sx + rng.randf_range(-0.5, 0.5), y, lz - 6.3), 0.0, "crossed" if k % 2 == 0 else "", rng)
		sx += 8.0
		k += 1
	# strollers
	for i in 8:
		_walker("lane", Vector3(rng.randf_range(-452.0, -390.0), y, lz + rng.randf_range(-3.0, 3.0)), rng)
	for i in 6:
		var a := rng.randf() * TAU
		_walker("court", fc + Vector3(cos(a), 0.0, sin(a)) * 12.6, rng)
	# two people on every other bench of the court
	for i in 6:
		if i % 3 == 2:
			continue
		var a := TAU * i / 6.0 + 0.3
		var d := Vector3(cos(a), 0.0, sin(a))
		var b := Basis(Vector3.UP, atan2(-d.x, -d.z))
		_seated(fc + d * 9.5 + b * Vector3(0.42 if i % 2 == 0 else -0.42, 0.58, 0.06), b * Basis(Vector3.UP, PI),
				Vector2(0.45, 0.42), 0.10, rng)
	# guests at the cafe tables: the chairs stand 0.8 m from the table at 0.55 rad, its opposite and a quarter turn on
	for i in tables.size():
		if i % 2 == 1:
			continue
		var tp: Vector3 = tables[i][0]
		var tb: Basis = tables[i][1]
		var a := 0.55 if i % 4 == 0 else 0.55 + PI
		var cp := tp + tb * Vector3(0.80 * cos(a), 0.0, -0.80 * sin(a))
		var cb := tb * Basis(Vector3.UP, a + PI * 0.5)
		_seated(cp + Vector3(0.0, 0.57, 0.0), cb, Vector2(0.45, 0.40), 0.04, rng, 0.2, 0.8)
	# the audience on the lawn
	for i in loungers.size():
		if i % 3 == 2:
			continue
		var lp: Vector3 = loungers[i][0]
		var lb: Basis = loungers[i][1]
		_seated(lp + lb * Vector3(0.0, 0.43, 0.25), lb * Basis(Vector3.UP, PI), Vector2(0.12, 0.86), 0.72, rng, 1.5, 0.0)
	# joggers on the seafront strip, between the palms and the benches
	for i in 4:
		_walker("jog", Vector3(-480.0 + i * 70.0 + rng.randf_range(-10.0, 10.0), y, 299.0 + rng.randf_range(-1.0, 1.0)), rng, true)
	# three dancers between the market and the fountain
	var dc := Vector3(-364.0, y, 260.0)
	for i in 3:
		var a := TAU * i / 3.0 + 0.4
		var d := Vector3(cos(a), 0.0, sin(a))
		_person(dc + d * 1.15, atan2(d.x, d.z), "dance", rng, "sport")
	# photographers: one at the quay edge with the bay behind the lens, one at the fountain
	_person(Vector3(-298.0, y, 307.5), -PI * 0.5, "photo", rng, "tourist")
	_person(fc + Vector3(5.3, 0.0, 5.3), PI * 0.25, "photo", rng, "tourist")
	_build_busker(Vector3(-352.0, y, 248.0), -PI * 0.5, rng)
	_build_fishermen(rng)


func _person(pos: Vector3, yaw: float, gesture: String, rng: RandomNumberGenerator, role := "") -> Character:
	var c := Character.new()
	c.name = "Guest_%02d" % _guests
	_guests += 1
	c.configure(CharLook.role(rng, role) if role != "" else (CharLook.role(rng, "tourist") if rng.randf() < 0.4 else CharLook.random(rng)))
	add_child(c)
	c.global_position = pos
	c.facing = yaw
	c.rotation = Vector3(0.0, yaw, 0.0)
	c.anim_lod = 2
	c.anim.gesture = gesture
	c.anim.variation = rng.randf()
	for m: Node in c.model.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		mi.visibility_range_end = 320.0
		mi.visibility_range_end_margin = 30.0
	c.damaged.connect(_on_guest_damaged)
	c.died.connect(_on_guest_died)
	_people.append(c)
	return c


## A guest sitting on something: `hip` is the world position of the hip point and the basis
## looks the way the sitter looks (its -Z).  When they get up they stand `fwd` metres in front
## of the seat and `side` metres to its side.
func _seated(hip: Vector3, basis: Basis, legs: Vector2, recline: float, rng: RandomNumberGenerator,
		fwd := 0.75, side := 0.0) -> void:
	var seat := Node3D.new()
	seat.name = "Seat_%02d" % _guests
	add_child(seat)
	seat.global_transform = Transform3D(basis, hip)
	var c := _person(hip, 0.0, "", rng)
	c.sit(seat, seat.global_transform, 1.0)
	c.anim.wheel = Vector3(0.0, 0.02, -0.36)
	c.anim.seat_legs = legs
	c.anim.seat_recline = recline
	# a seated guest can still be shot: keep the body on the character layer with a torso-sized capsule
	for n: Node in c.get_children():
		var cs := n as CollisionShape3D
		if cs != null:
			(cs.shape as CapsuleShape3D).height = 0.95
			cs.position.y = 0.475
	c.collision_layer = Game.LAYER_CHARACTER
	_rise_info[c] = {"fwd": fwd, "side": side * (1.0 if rng.randf() < 0.5 else -1.0)}


func _walker(zone: String, pos: Vector3, rng: RandomNumberGenerator, jog := false) -> void:
	var c := _person(pos, rng.randf() * TAU, "", rng, "sport" if jog else "")
	var rec := _walker_record(c, zone, rng, jog)
	if jog:
		rec["target"] = _jog_spot(pos, rng)
		rec["t"] = 60.0
	_walkers.append(rec)


func _walker_record(c: Character, zone: String, rng: RandomNumberGenerator, jog := false) -> Dictionary:
	return {"body": c, "zone": zone, "target": _zone_spot(zone, rng), "t": rng.randf_range(1.0, 12.0),
		"state": 0, "jog": jog,
		"pace": Character.JOG_SPEED * rng.randf_range(0.88, 1.06) if jog else rng.randf_range(1.05, 1.45),
		"from": c.global_position, "stuck_t": 0.0, "rng": rng,
		"flee_t": 0.0, "flee_to": Vector3.ZERO, "flee_from": Vector3.ZERO, "flee_stuck": 0.0, "danger": Vector3.ZERO}


func _zone_spot(zone: String, rng: RandomNumberGenerator) -> Vector3:
	var y := CityLayout.CITY_Y - 0.01
	if zone == "lane":
		return Vector3(rng.randf_range(-454.0, -386.0), y, 252.0 + rng.randf_range(-3.8, 3.8))
	var a := rng.randf() * TAU
	var r := rng.randf_range(11.6, 13.6)
	return Vector3(-330.0 + cos(a) * r, y, 250.0 + sin(a) * r)


## The far end of a jogging leg: the other half of the seafront strip.
func _jog_spot(from: Vector3, rng: RandomNumberGenerator) -> Vector3:
	var x := rng.randf_range(-300.0, -245.0) if from.x < -372.0 else rng.randf_range(-495.0, -440.0)
	return Vector3(x, CityLayout.CITY_Y - 0.01, 299.0 + rng.randf_range(-1.2, 1.2))


func _update_crowd(delta: float) -> void:
	_update_performers(delta)
	if _walkers.is_empty():
		return
	var cam := get_viewport().get_camera_3d()
	var eye := cam.global_position if cam != null else Vector3.ZERO
	for w: Dictionary in _walkers:
		if not is_instance_valid(w["body"]):
			continue
		var c: Character = w["body"]
		if not c.alive:
			continue
		var p := c.global_position
		var d2 := eye.distance_squared_to(p)
		var lod := 0 if d2 < 25.0 * 25.0 else (1 if d2 < 150.0 * 150.0 else 2)
		if c.anim_lod != lod:
			c.anim_lod = lod
		if d2 > 150.0 * 150.0:
			c.wish_speed = 0.0
			continue
		var rng: RandomNumberGenerator = w["rng"]
		if float(w["flee_t"]) > 0.0:
			_flee(w, c, p, delta, rng)
			continue
		var t := float(w["t"]) - delta
		w["t"] = t
		if int(w["state"]) == 0:
			var to: Vector3 = (w["target"] as Vector3) - p
			to.y = 0.0
			if to.length() < 0.7 or t <= 0.0:
				if bool(w["jog"]) and rng.randf() < 0.7:
					# most of the time a jogger turns round and runs back without stopping
					w["target"] = _jog_spot(p, rng)
					w["t"] = 60.0
					w["from"] = p
					w["stuck_t"] = 0.0
				else:
					w["state"] = 1
					w["t"] = rng.randf_range(2.0, 5.0) if bool(w["jog"]) else rng.randf_range(3.0, 9.0)
					c.wish_speed = 0.0
					c.face_dir = Vector3(rng.randf_range(-1.0, 1.0), 0.0, rng.randf_range(-1.0, 1.0)).normalized()
					var gs: Array[String] = ["phone", "crossed", "talk", ""]
					c.anim.gesture = gs[rng.randi() % gs.size()]
			else:
				c.wish_dir = to.normalized()
				c.wish_speed = float(w["pace"])
				var st := float(w["stuck_t"]) + delta
				if st > 3.0:
					if (w["from"] as Vector3).distance_to(p) < 0.6:
						w["t"] = 0.0
						w["from"] = p
						w["stuck_t"] = 0.0
				else:
					w["stuck_t"] = st
		else:
			if t <= 0.0:
				w["state"] = 0
				w["t"] = 40.0
				w["target"] = _zone_spot(w["zone"], rng)
				w["from"] = p
				w["stuck_t"] = 0.0
				c.anim.gesture = ""
				c.face_dir = Vector3.ZERO


# ------------------------------------------------------------------ panic

## A gun went off: every guest within 50 m runs.
func on_gunshot(pos: Vector3, _source: Node) -> void:
	for c: Character in _people:
		if is_instance_valid(c) and c.alive and c.global_position.distance_squared_to(pos) < 50.0 * 50.0:
			_panic(c, pos)


## An explosion: every guest within 80 m runs.
func on_explosion(pos: Vector3) -> void:
	for c: Character in _people:
		if is_instance_valid(c) and c.alive and c.global_position.distance_squared_to(pos) < 80.0 * 80.0:
			_panic(c, pos)


func _panic(c: Character, danger: Vector3) -> void:
	if not is_instance_valid(c) or not c.alive:
		return
	if _performers.has(c):
		# the musician and the fishermen keep their prop and run for it, then come back
		var pw: Dictionary = _performers[c]
		pw["state"] = 1
		pw["danger"] = danger
		pw["path"] = _performer_path(pw, c.global_position, false)
		pw["t"] = _crowd_rng.randf_range(9.0, 14.0)
		pw["from"] = c.global_position
		pw["stuck"] = 0.0
		if pw.has("audio"):
			(pw["audio"] as AudioStreamPlayer3D).stream_paused = true
		return
	if c.seated_in != null:
		_rise(c)
	var w: Dictionary = {}
	for q: Dictionary in _walkers:
		if q["body"] == c:
			w = q
			break
	if w.is_empty():
		w = _walker_record(c, "lane" if c.global_position.x < -360.0 else "court", _crowd_rng)
		_walkers.append(w)
	w["flee_t"] = _crowd_rng.randf_range(8.0, 13.0)
	w["flee_to"] = _flee_spot(c.global_position, danger)
	w["flee_from"] = c.global_position
	w["flee_stuck"] = 0.0
	w["danger"] = danger
	c.anim.gesture = ""
	c.face_dir = Vector3.ZERO


## Runs to the flee spot, then calms down and strolls again.
func _flee(w: Dictionary, c: Character, p: Vector3, delta: float, rng: RandomNumberGenerator) -> void:
	var ft := float(w["flee_t"]) - delta
	w["flee_t"] = ft
	var to: Vector3 = (w["flee_to"] as Vector3) - p
	to.y = 0.0
	if to.length() < 1.2 or ft <= 0.0:
		w["flee_t"] = 0.0
		w["state"] = 1
		w["t"] = rng.randf_range(4.0, 9.0)
		c.wish_speed = 0.0
		var gs: Array[String] = ["cower", "phone", "crossed", ""]
		c.anim.gesture = gs[rng.randi() % gs.size()]
		c.face_dir = Vector3(rng.randf_range(-1.0, 1.0), 0.0, rng.randf_range(-1.0, 1.0)).normalized()
		return
	c.wish_dir = to.normalized()
	c.wish_speed = Character.SPRINT_SPEED
	var st := float(w["flee_stuck"]) + delta
	if st > 1.0:
		if (w["flee_from"] as Vector3).distance_to(p) < 1.0:
			w["flee_to"] = _flee_spot(p, w["danger"] as Vector3)
		w["flee_from"] = p
		w["flee_stuck"] = 0.0
	else:
		w["flee_stuck"] = st


## A spot 35 to 60 m away from the danger that is still on the promenade.
func _flee_spot(from: Vector3, danger: Vector3) -> Vector3:
	var y := CityLayout.CITY_Y - 0.01
	var away := from - danger
	away.y = 0.0
	if away.length_squared() < 0.01:
		away = Vector3(1.0, 0.0, 0.0)
	away = away.normalized().rotated(Vector3.UP, _crowd_rng.randf_range(-0.9, 0.9))
	var to := from + away * _crowd_rng.randf_range(35.0, 60.0)
	to.x = clampf(to.x, -505.0, -230.0)
	to.z = clampf(to.z, 206.0, 304.0)
	if Vector2(to.x - from.x, to.z - from.z).length() < 8.0:
		to = Vector3(_crowd_rng.randf_range(-490.0, -240.0), y, _crowd_rng.randf_range(210.0, 300.0))
	to.y = y
	return to


## A seated guest gets up (when shot, or when frightened).
func _rise(c: Character) -> void:
	var seat := c.seated_in
	if seat == null or not is_instance_valid(seat):
		return
	var b := seat.global_basis
	var fwd := -b.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var info: Dictionary = _rise_info.get(c, {})
	var p := seat.global_position + fwd * float(info.get("fwd", 0.75)) + b.x * float(info.get("side", 0.0))
	p.y = CityLayout.CITY_Y - 0.01
	c.stand_up(p, atan2(-fwd.x, -fwd.z))
	for n: Node in c.get_children():
		var cs := n as CollisionShape3D
		if cs != null:
			(cs.shape as CapsuleShape3D).height = Character.BODY_TOP - Character.FLOAT
			cs.position.y = Character.FLOAT + (Character.BODY_TOP - Character.FLOAT) * 0.5
	_rise_info.erase(c)


func _on_guest_damaged(node: Node3D, _amount: float, source: Node, _kind: String) -> void:
	var c := node as Character
	if c == null:
		return
	_attacker[c] = source
	if c.seated_in != null:
		_rise(c)
	var pos := c.global_position
	_report("assault", pos, source)
	if _performers.has(c):
		_panic(c, pos)
	for g: Character in _people:
		if g != c and is_instance_valid(g) and g.alive and g.global_position.distance_squared_to(pos) < 35.0 * 35.0:
			_panic(g, pos)


func _on_guest_died(node: Node3D) -> void:
	var c := node as Character
	if c == null:
		return
	var killer: Node = _attacker.get(c, null)
	_attacker.erase(c)
	_people.erase(c)
	_rise_info.erase(c)
	for i in range(_walkers.size() - 1, -1, -1):
		if _walkers[i]["body"] == c:
			_walkers.remove_at(i)
	var pos := c.global_position
	if _performers.has(c):
		var pw: Dictionary = _performers[c]
		_performers.erase(c)
		if pw.has("audio"):
			(pw["audio"] as AudioStreamPlayer3D).stop()
		var prop: Node3D = pw["prop"] if is_instance_valid(pw["prop"]) else null
		if prop != null:
			var xf := prop.global_transform
			prop.get_parent().remove_child(prop)
			add_child(prop)
			prop.global_transform = Transform3D(xf.basis.orthonormalized(), Vector3(pos.x + 0.5, pos.y + 0.05, pos.z + 0.3))
		for k: String in ["line", "bobber"]:
			var m: MeshInstance3D = pw[k]
			if m != null:
				m.visible = false
	if _report("homicide", pos, killer):
		var pk: Node = main.get("pickups")
		if pk != null and pk.has_method("drop"):
			pk.drop("cash", "", pos + Vector3(0.4, 0.9, 0.3), randi_range(10, 140), 60.0)


## Reports a crime to the police when the player did it; true when it was the player.
func _report(kind: String, pos: Vector3, source: Node) -> bool:
	if main == null or not main.has_method("_by_player") or not bool(main.call("_by_player", source)):
		return false
	var police: Node = main.get("police")
	if police != null and police.has_method("report_crime"):
		police.report_crime(kind, pos, Game.player)
	return true

# ------------------------------------------------------------------ busker and fishermen

## A prop held by a guest; the animator poses it for the "music" and "fish" gestures.
func _held(c: Character, id: String) -> Node3D:
	var path := "res://assets/models/props/%s.glb" % id
	if not ResourceLoader.exists(path) or c.skel == null:
		return null
	var n: Node3D = (load(path) as PackedScene).instantiate()
	PropMats.fix(n)
	c.skel.add_child(n)
	c.anim.prop_node = n
	return n


## A model standing on the ground (no collider).
func _decor(id: String, pos: Vector3, yaw: float) -> Node3D:
	var path := "res://assets/models/props/%s.glb" % id
	if not ResourceLoader.exists(path):
		return null
	var n: Node3D = (load(path) as PackedScene).instantiate()
	PropMats.fix(n)
	add_child(n)
	n.global_transform = Transform3D(Basis(Vector3.UP, yaw), pos)
	return n


## The street musician west of the fountain court: guitar, an open case for tips, a small audience.
func _build_busker(pos: Vector3, yaw: float, rng: RandomNumberGenerator) -> void:
	var c := _person(pos, yaw, "music", rng)
	var fwd := Vector3(-sin(yaw), 0.0, -cos(yaw))
	var w := {"home": pos, "yaw": yaw, "via": [], "state": 0, "path": [], "t": 0.0, "danger": Vector3.ZERO,
		"from": pos, "stuck": 0.0, "prop": _held(c, "guitar"), "line": null, "bobber": null}
	var audio: Node = Sfx.make_loop("busker_guitar", self)
	if audio is AudioStreamPlayer3D:
		var a := audio as AudioStreamPlayer3D
		a.global_position = pos + Vector3(0.0, 1.1, 0.0)
		a.unit_size = 4.0
		a.max_distance = 70.0
		a.volume_db = -5.0
		a.attenuation_filter_cutoff_hz = 7000.0
		a.play()
		w["audio"] = a
	_performers[c] = w
	_decor("guitar_case", pos + fwd * 1.25, yaw + PI)
	# the audience: a loose arc in front of the musician
	var gs: Array[String] = ["crossed", "", "crossed", "dance", "", "phone"]
	for i in gs.size():
		var a2 := (float(i) / float(gs.size() - 1) - 0.5) * 1.9 + rng.randf_range(-0.08, 0.08)
		var d := fwd.rotated(Vector3.UP, a2)
		_person(pos + d * rng.randf_range(2.7, 3.6), atan2(d.x, d.z), gs[i], rng)


## Three fishermen at the ends of the marina fingers, with a rod, a line in the water and a bucket.
func _build_fishermen(rng: RandomNumberGenerator) -> void:
	var spots := [[0, 3], [1, 5], [2, 3]]
	for s: Array in spots:
		var dx: float = DOCK_X[int(s[0])]
		var x := dx + (-24.0 + int(s[1]) * 8.0)
		var home := Vector3(x, 0.56, 328.5)
		var c := _person(home, PI, "fish", rng, "rich" if rng.randf() < 0.5 else "tourist")
		var w := {"home": home, "yaw": PI, "state": 0, "path": [], "t": 0.0, "danger": Vector3.ZERO,
			"from": home, "stuck": 0.0, "prop": _held(c, "fishing_rod"), "line": null, "bobber": null,
			"via": [Vector3(x, 0.56, 321.0), Vector3(dx, 0.56, 320.3), Vector3(dx, 2.0, 310.5), Vector3(dx, CityLayout.CITY_Y - 0.01, 304.0)]}
		var line := MeshInstance3D.new()
		var lm := BoxMesh.new()
		lm.size = Vector3(0.012, 0.012, 1.0)
		line.mesh = lm
		line.material_override = PropMats.prop(Color(0.92, 0.92, 0.88), 0.5, 0.0)
		line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(line)
		var bob := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 0.05
		sm.height = 0.10
		sm.radial_segments = 10
		sm.rings = 5
		bob.mesh = sm
		bob.material_override = PropMats.prop(Color(0.90, 0.10, 0.06), 0.35, 0.0)
		bob.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(bob)
		w["line"] = line
		w["bobber"] = bob
		_performers[c] = w
		_decor("bucket", home + Vector3(0.5, -0.01, -0.55), rng.randf() * TAU)


## The way a performer runs: from the dock up the gangway to a spot on the promenade, or back home.
func _performer_path(w: Dictionary, p: Vector3, to_home: bool) -> Array:
	var via: Array = w["via"]
	var home: Vector3 = w["home"]
	var out: Array = []
	if to_home:
		var dh := Vector2(p.x - home.x, p.z - home.z).length()
		for i in range(via.size() - 1, -1, -1):
			var q: Vector3 = via[i]
			if Vector2(q.x - home.x, q.z - home.z).length() <= dh + 0.5:
				out.append(q)
		out.append(home)
		return out
	if p.z > 313.0:
		out.append_array(via)
	out.append(_flee_spot(p, w["danger"] as Vector3))
	return out


func _update_performers(delta: float) -> void:
	if _performers.is_empty():
		return
	var cam := get_viewport().get_camera_3d()
	var eye := cam.global_position if cam != null else Vector3.ZERO
	for c: Character in _performers:
		if not is_instance_valid(c) or not c.alive:
			continue
		var w: Dictionary = _performers[c]
		var p := c.global_position
		var d2 := eye.distance_squared_to(p)
		var lod := 0 if d2 < 25.0 * 25.0 else (1 if d2 < 150.0 * 150.0 else 2)
		if c.anim_lod != lod:
			c.anim_lod = lod
		var st := int(w["state"])
		var line: MeshInstance3D = w["line"]
		if line != null:
			line.visible = st == 0 and d2 < 70.0 * 70.0
			(w["bobber"] as MeshInstance3D).visible = line.visible
		if st == 0:
			c.wish_speed = 0.0
			c.face_dir = Vector3.ZERO
			if line != null and line.visible:
				_update_line(w, c)
			continue
		if d2 > 200.0 * 200.0:
			c.wish_speed = 0.0
			continue
		var path: Array = w["path"]
		if path.is_empty():
			continue
		var to: Vector3 = (path[0] as Vector3) - p
		to.y = 0.0
		if to.length() < 0.8:
			path.pop_front()
			if path.is_empty():
				if st == 1:
					w["state"] = 2
					w["path"] = _performer_path(w, p, true)
					w["t"] = _crowd_rng.randf_range(5.0, 9.0)
					w["from"] = p
					w["stuck"] = 0.0
				else:
					w["state"] = 0
					c.wish_speed = 0.0
					c.facing = float(w["yaw"])
					if w.has("audio"):
						(w["audio"] as AudioStreamPlayer3D).stream_paused = false
			continue
		c.wish_dir = to.normalized()
		c.wish_speed = Character.SPRINT_SPEED if st == 1 else Character.JOG_SPEED
		var sk := float(w["stuck"]) + delta
		if sk > 1.5:
			if (w["from"] as Vector3).distance_to(p) < 0.6:
				# stuck against something: give up and go home
				w["state"] = 2
				w["path"] = _performer_path(w, p, true)
				w["t"] = 30.0
			w["from"] = p
			w["stuck"] = 0.0
		else:
			w["stuck"] = sk
		var tt := float(w["t"]) - delta
		w["t"] = tt
		if tt <= 0.0 and st == 1:
			w["state"] = 2
			w["path"] = _performer_path(w, p, true)
			w["t"] = 30.0


## Stretches the fishing line from the tip of the rod to the bobber on the water.
func _update_line(w: Dictionary, c: Character) -> void:
	if not is_instance_valid(w["prop"]):
		return
	var prop: Node3D = w["prop"]
	var tip := prop.global_transform * Vector3(3.0, 0.0, 0.0)
	var home: Vector3 = w["home"]
	var bob := Vector3(home.x + 0.25 * sin(_time * 0.6 + home.x), 0.04 + 0.015 * sin(_time * 2.1 + home.x), home.z + 3.4)
	(w["bobber"] as MeshInstance3D).global_position = bob
	var z := bob - tip
	var len := z.length()
	if len < 0.01:
		return
	z /= len
	var x := z.cross(Vector3.UP)
	x = x.normalized() if x.length_squared() > 1e-6 else Vector3.RIGHT
	(w["line"] as MeshInstance3D).global_transform = Transform3D(Basis(x, z.cross(x), z * len), (tip + bob) * 0.5)


## One prop for Props (see extra).
func _x(model: String, pos: Vector3, basis := Basis.IDENTITY, col := Color.WHITE) -> void:
	extra.append([model, pos, basis, col, Color(0.0, 0.0, 0.0, 0.0)])


func _near_dock(x: float, margin: float) -> bool:
	for dx: float in DOCK_X:
		if absf(x - dx) < margin:
			return true
	return false


## A picture laid on the ground: the top of the projection box sits just above the paving, so
## nothing that stands on it is painted.
func _decal(pos: Vector3, extent: Vector2, tex_path: String, tint := Color.WHITE) -> void:
	var tex := load(tex_path) as Texture2D
	if tex == null:
		return
	var d := Decal.new()
	d.texture_albedo = tex
	d.modulate = tint
	d.size = Vector3(extent.x, 3.0, extent.y)
	d.upper_fade = 0.0
	d.lower_fade = 0.0
	add_child(d)
	d.global_position = pos - Vector3(0.0, 1.45, 0.0)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, col: Color) -> void:
	for v: Vector3 in [a, b, c, a, c, d]:
		st.set_color(col)
		st.set_normal(Vector3.UP)
		st.add_vertex(v)


func _pole(st: SurfaceTool, base: Vector3, h: float, r := 0.05) -> void:
	var col := Color(0.10, 0.11, 0.12)
	var top := base + Vector3(0.0, h, 0.0)
	for i in 4:
		var a0 := TAU * i / 4.0
		var a1 := TAU * (i + 1) / 4.0
		var o0 := Vector3(cos(a0), 0.0, sin(a0)) * r
		var o1 := Vector3(cos(a1), 0.0, sin(a1)) * r
		_quad(st, base + o0, base + o1, top + o1, top + o0, col)


## A catenary of bulbs from a to b.
func _string(st: SurfaceTool, sb: SurfaceTool, a: Vector3, b: Vector3, sag: float) -> void:
	var n := 10
	var prev := a
	var wire := Color(0.03, 0.03, 0.035)
	var up := Vector3(0.0, 0.012, 0.0)
	for i in range(1, n + 1):
		var t := float(i) / n
		var p := a.lerp(b, t) - Vector3(0.0, sag * 4.0 * t * (1.0 - t), 0.0)
		var side := (p - prev).cross(Vector3.UP).normalized() * 0.012
		_quad(st, prev - side, prev + side, p + side, p - side, wire)
		_quad(st, prev - up, prev + up, p + up, p - up, wire)
		prev = p
	var count := int(a.distance_to(b) / 0.8)
	var warm := Color(1.0, 0.80, 0.50)
	var dx := Vector3(0.05, 0.0, 0.0)
	var dy := Vector3(0.0, 0.075, 0.0)
	var dz := Vector3(0.0, 0.0, 0.05)
	for i in count:
		var t := (i + 0.5) / count
		var c := a.lerp(b, t) - Vector3(0.0, sag * 4.0 * t * (1.0 - t) + 0.13, 0.0)
		_quad(sb, c - dx - dy, c + dx - dy, c + dx + dy, c - dx + dy, warm)
		_quad(sb, c - dz - dy, c + dz - dy, c + dz + dy, c - dz + dy, warm)


## Lamps, palms and benches on the marina promenade, floodlights and container stacks on the
## port quay (both quays are built by RoadMesher._build_quay).
func _build_waterfront() -> void:
	var y := CityLayout.CITY_Y - 0.01
	var body := _body("WaterfrontBody")
	var rng := RandomNumberGenerator.new()
	rng.seed = 90417
	_dress_promenade()
	var x := -1360.0
	while x <= -900.0:
		_prop("street_lamp_double", Vector3(x, y, 200.5))
		_cylinder(body, 0.16, 9.0, Vector3(x, y + 4.5, 200.5))
		_lamp(Vector3(x + 2.5, y + 8.8, 200.5), COOL, 20.0)
		_lamp(Vector3(x - 2.5, y + 8.8, 200.5), COOL, 20.0)
		x += 60.0
	# container stacks on the apron, with lanes between the blocks
	var cols: Array[Color] = [Color(0.56, 0.23, 0.17), Color(0.16, 0.32, 0.56), Color(0.18, 0.46, 0.30),
			Color(0.86, 0.46, 0.12), Color(0.56, 0.57, 0.59), Color(0.42, 0.25, 0.50)]
	var xf: Array = []
	var cl: Array = []
	var ix := 0
	var cx := -1352.0
	while cx <= -905.0:
		if ix % 9 > 1:
			for iz in 10:
				if rng.randf() < 0.36:
					continue
				var h := 1 + rng.randi_range(0, 3)
				var cz := 214.0 + iz * 2.9
				var col := cols[rng.randi() % cols.size()]
				for j in h:
					xf.append(Transform3D(Basis.IDENTITY, Vector3(cx, y + j * 2.6, cz)))
					cl.append(col.lerp(cols[rng.randi() % cols.size()], 0.25 * rng.randf()))
				_box(body, Vector3(6.0, h * 2.6, 2.4), Vector3(cx, y + h * 1.3, cz))
		cx += 6.5
		ix += 1
	var path := "res://assets/models/props/container.glb"
	if xf.is_empty() or not ResourceLoader.exists(path):
		return
	var src: Node3D = (load(path) as PackedScene).instantiate()
	var mesh: Mesh = null
	for n: Node in src.find_children("*", "MeshInstance3D", true, false):
		mesh = (n as MeshInstance3D).mesh
		break
	src.free()
	if mesh == null:
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = PropMats.fixed_mesh(mesh)
	mm.instance_count = xf.size()
	for i in xf.size():
		mm.set_instance_transform(i, xf[i])
		mm.set_instance_color(i, cl[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "QuayContainers"
	mmi.multimesh = mm
	mmi.visibility_range_end = 1200.0
	add_child(mmi)


# ------------------------------------------------------------------ gas station and diner

func _build_roadside() -> void:
	var west := _facing(Vector3(-1.0, 0.0, 0.0))
	var gas := _model("gas_station")
	if gas != null:
		gas.global_transform = Transform3D(west, GAS_POS)
		var body := _body("GasBody")
		_box(body, Vector3(15.0, 4.6, 8.0), GAS_POS + west * Vector3(0.0, 2.3, -10.0))
		for sx: float in [-5.5, 5.5]:
			for sz: float in [-3.0, 3.0]:
				_box(body, Vector3(0.6, 5.2, 0.6), GAS_POS + west * Vector3(sx, 2.6, sz))
			_box(body, Vector3(1.2, 2.1, 7.4), GAS_POS + west * Vector3(sx, 1.05, 0.0))
		_cylinder(body, 0.3, 9.5, GAS_POS + west * Vector3(14.5, 4.75, 11.0))
		_lamp(GAS_POS + Vector3(0.0, 4.6, 0.0), Color(1.0, 0.93, 0.80), 15.0)
		_lamp(GAS_POS + west * Vector3(0.0, 3.0, -6.5), Color(0.7, 0.95, 1.0), 11.0)
	var diner := _model("diner")
	if diner != null:
		diner.global_transform = Transform3D(west, DINER_POS)
		var body := _body("DinerBody")
		_box(body, Vector3(20.0, 4.3, 8.0), DINER_POS + Vector3(0.0, 2.15, 0.0))
		_box(body, Vector3(4.4, 0.3, 2.4), DINER_POS + west * Vector3(0.0, 2.85, 5.2))
		_lamp(DINER_POS + Vector3(0.0, 3.0, 0.0), Color(1.0, 0.60, 0.68), 13.0)
		_lamp(DINER_POS + west * Vector3(0.0, 2.5, 7.0), Color(1.0, 0.60, 0.68), 10.0)
	# a little greenery and light on the rest of the lot
	var y := CityLayout.CITY_Y + CityLayout.SIDEWALK_H
	var palms: Array[Vector3] = [Vector3(-604.0, y, -357.0), Vector3(-604.0, y, -345.0), Vector3(-604.0, y, -333.0),
			Vector3(-573.0, y, -352.0), Vector3(-573.0, y, -340.0), Vector3(-573.0, y, -326.0), Vector3(-604.0, y, -302.0),
			Vector3(-574.0, y, -302.0)]
	for i in palms.size():
		_prop("palm_a" if i % 2 == 0 else "palm_b", palms[i], Basis(Vector3.UP, i * 1.9))
	for i in 4:
		var lp := Vector3(-589.0 + (i % 2) * 11.0, y, -355.0 + (i / 2) * 20.0)
		_prop("street_lamp_double", lp)
		_lamp(lp + Vector3(2.5, 8.8, 0.0), WARM, 15.0)
		_lamp(lp + Vector3(-2.5, 8.8, 0.0), WARM, 15.0)


# ------------------------------------------------------------------ radio mast and hillside letters

func _build_mast_and_letters() -> void:
	var mast := _model("radio_mast")
	if mast != null:
		var p := Vector3(MAST_POS.x, layout.height_at(MAST_POS.x, MAST_POS.y) - 0.4, MAST_POS.y)
		mast.global_position = p
		var body := _body("MastBody")
		_cylinder(body, 3.2, 40.0, p + Vector3(0.0, 20.0, 0.0))
	var letters := _model("hill_letters")
	if letters == null:
		return
	var hill := MAST_POS
	var d := (Vector2(-560.0, -590.0) - hill).normalized()
	var side := Vector2(-d.y, d.x)
	var n := 0
	for ch: Node in letters.get_children():
		var l := ch as Node3D
		if l == null:
			continue
		var off := (4.5 - float(n)) * 9.2 * LETTER_SCALE
		var q := hill + d * 66.0 + side * off
		var lb := _facing(Vector3(d.x, 0.0, d.y)).scaled(Vector3.ONE * LETTER_SCALE)
		l.global_transform = Transform3D(lb, Vector3(q.x, layout.height_at(q.x, q.y) - 0.6, q.y))
		n += 1
	_lamp(Vector3(hill.x + d.x * 62.0, layout.height_at(hill.x + d.x * 62.0, hill.y + d.y * 62.0) + 6.0, hill.y + d.y * 62.0),
			Color(1.0, 0.96, 0.86), 30.0)


# ------------------------------------------------------------------ blimp

func _build_blimp() -> void:
	_blimp = _model("blimp")
	if _blimp == null:
		return
	_blimp.position = Vector3(BLIMP_C.x + BLIMP_R.x, BLIMP_Y, BLIMP_C.y)
