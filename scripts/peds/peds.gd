class_name Peds
extends Node3D
## The crowd of NEON TIDE: pedestrians on the sidewalks around the player, and the drivers you can
## see behind the wheel of every traffic car.
##
## Pedestrians are real Characters (group "peds", is_player false) added as children of this node
## and driven only through the Character API. Each of them keeps to the sidewalk lines of the road
## graph: it walks one edge, crosses the junction on the straight line between two sidewalk ends,
## and picks the next edge at random (never a U-turn outside a dead end). On top of the route sits a
## small mind (scripts/peds/ped.gd): strolling, idling, talking pairs, panic on gunfire and
## explosions, hands up under a gun, carjackings, fist and pistol fights.
##
## Usage: add the node under the world root and call setup(main) once the city exists. The manager
## fills up to max_peds living pedestrians 35..120 m from the player, drops the ones beyond 150 m
## and the corpses their corpse_time has run out, and answers for everything the other modules ask:
## spawn_at(), on_gunshot(), on_explosion(), driver_factory() (assign it to traffic.driver_factory)
## and the signals ped_died / ped_attacked / driver_bailed.
##
## Performance: every pedestrian thinks every 0.15..0.4 s, never every frame; the manager's own work
## is a few distance checks, one aim scan at 6 Hz and a vehicle cache at 8 Hz, and it measures its
## own script time (self_time_ms()). Ray queries are created once and reused.
##
## Knobs: enabled (stops spawning and thinking), max_peds (36 by default).

signal ped_died(ped: Character, killer: Node)
signal ped_attacked(ped: Character, attacker: Node, kind: String)
signal driver_bailed(driver: Character, car: Vehicle)

const PedScript := preload("res://scripts/peds/ped.gd")
const Routes := preload("res://scripts/peds/ped_routes.gd")
const DriversScript := preload("res://scripts/peds/drivers.gd")

# --- population
const SPAWN_MIN := 35.0          ## metres from the player
const SPAWN_MAX := 120.0
const SPAWN_INTERVAL := 0.1      ## seconds between two spawn rounds (at most 2 bodies per tick)
const SPAWN_TRIES := 28
const DROP_DIST := 150.0
const CORPSE_TIME := 25.0        ## seconds a body stays; the node is freed right after

# --- reactions
const AIM_RATE := 0.16           ## 6 Hz gun scan
const AIM_NEAR := 20.0           ## pedestrians further away are not even looked at
const AIM_RANGE := 12.0
const AIM_COS := 0.966           ## cos 15 degrees
const FIGHT_AIM_RANGE := 15.0
const SHOT_RADIUS := 50.0
const BOOM_RADIUS := 80.0

# --- vehicles
const CAR_CACHE := 0.12          ## seconds between two snapshots of the moving cars
const CAR_RANGE := 9.0
const CAR_SPEED := 4.0
const TALK_DISTANCE := 4.0      ## pedestrians this close may stop and talk

# --- district looks (role -> weight); anything else is a plain random civilian
const DISTRICT_ROLES := {
	"Playa Coral": {"beach": 6, "tourist": 4, "sport": 1, "crew": 1, "rich": 1},
	"South Point": {"beach": 5, "tourist": 4, "sport": 1, "crew": 1, "rich": 1},
	"Centro": {"rich": 4, "sport": 3, "tourist": 3},
	"Las Palmas": {"rich": 4, "sport": 3, "tourist": 3},
	"Puerto Viejo": {"crew": 5, "tourist": 1, "sport": 1},
	"Marina Azul": {"crew": 5, "tourist": 1, "sport": 1},
	"Barrio Coral": {"gang": 3, "crew": 1, "sport": 2, "tourist": 1},
	"Colinas del Sol": {"gang": 2, "crew": 1, "sport": 2},
	"Aeropuerto": {"pilot": 5, "tourist": 3, "rich": 2},
}

var enabled := true
var max_peds := 36

var main: Node
var layout: CityLayout
var graph: RoadGraph

var _peds: Array = []            ## PedScript, living and dead alike until the body is freed
var _rng := RandomNumberGenerator.new()
var _drivers                      ## DriversScript
var _traffic: Node
var _focus := Vector3.ZERO
var _have_focus := false

var _spawn_t := 0.0
var _aim_t := 0.0
var _car_t := 0.0
var _view_t := 0.0
var _hit_t := 0.0
var _driver_t := 0.0

# moving cars, refreshed at CAR_CACHE: two flat arrays, no allocation in the hot path
var _car_pos: Array[Vector3] = []
var _car_vel: Array[Vector3] = []
var _car_n := 0

var _ray := PhysicsRayQueryParameters3D.new()
var _spot_q := PhysicsShapeQueryParameters3D.new()
var _spot_shape := SphereShape3D.new()

# own script time, microseconds
var _phys_usec := 0
var _phys_frames := 0
var _proc_usec := 0
var _proc_frames := 0


# ------------------------------------------------------------------ public API

func setup(main_node: Node) -> void:
	main = main_node
	_rng.randomize()
	layout = null
	if main != null:
		layout = main.get("layout") as CityLayout
	graph = null
	if layout != null:
		graph = layout.graph
	_ray.collision_mask = Game.LAYER_WORLD
	_ray.collide_with_areas = false
	_ray.collide_with_bodies = true
	_spot_shape.radius = 0.4
	_spot_q.shape = _spot_shape
	_spot_q.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
	_spot_q.collide_with_areas = false
	_spot_q.collide_with_bodies = true
	_ensure_drivers()
	_phys_usec = 0
	_phys_frames = 0
	_proc_usec = 0
	_proc_frames = 0
	_focus = Vector3.ZERO
	_have_focus = false
	if graph == null:
		push_warning("Peds.setup: no road graph")
	_try_traffic()


func count() -> int:
	var n := 0
	for ped in _peds:
		if ped.alive and is_instance_valid(ped.body):
			n += 1
	return n


## Force a pedestrian at a spot. role "" is a random civilian (or the look given), "gang" is an
## aggressive fist fighter and "armed" an aggressive one with a pistol.
func spawn_at(pos: Vector3, yaw: float, look = null, role: String = "") -> Character:
	if graph == null:
		return null
	var ch := _make_ped(pos, yaw, look, role)
	return ch


## A gun went off: everybody within 50 m reacts.
func on_gunshot(pos: Vector3, source: Node) -> void:
	if not enabled:
		return
	for ped in _peds:
		if not ped.alive:
			continue
		if not is_instance_valid(ped.body):
			continue
		if ped.body.global_position.distance_squared_to(pos) > SHOT_RADIUS * SHOT_RADIUS:
			continue
		if source != null and ped.aggressive and is_instance_valid(source) and source == Game.player:
			ped.provoke(source)
		else:
			ped.panic(pos, 10.0, 16.0)


## An explosion: everybody within 80 m reacts, harder.
func on_explosion(pos: Vector3) -> void:
	if not enabled:
		return
	for ped in _peds:
		if not ped.alive:
			continue
		if not is_instance_valid(ped.body):
			continue
		if ped.body.global_position.distance_squared_to(pos) > BOOM_RADIUS * BOOM_RADIUS:
			continue
		ped.panic(pos, 10.0, 16.0)


## Traffic asks for a visible driver for one of its cars.
func driver_factory(car: Vehicle) -> Node:
	if not enabled:
		return null
	_ensure_drivers()
	if _drivers == null:
		return null
	return _drivers.make(car)


# ------------------------------------------------------------------ diagnostics

## State of one pedestrian's mind: "stroll", "idle", "talk", "flee", "cower", "gun", "fight", "down".
func state_of(body: Character) -> String:
	for ped in _peds:
		if ped.body == body:
			return ped.state_name()
	return ""


func is_aggressive(body: Character) -> bool:
	for ped in _peds:
		if ped.body == body:
			return ped.aggressive
	return false


## Where one pedestrian walks (see scripts/peds/ped.gd route_info): state, crossing, edge, side and
## its lateral offset from the kerb of that edge. Empty for a body this manager does not know.
func route_info(body: Character) -> Dictionary:
	for ped in _peds:
		if ped.body == body:
			return ped.route_info()
	return {}


func driver_count() -> int:
	if _drivers == null:
		return 0
	return _drivers.active_count()


func pooled_driver_count() -> int:
	if _drivers == null:
		return 0
	return _drivers.pool_count()


## Mean of this node's own script time per frame, in milliseconds.
func self_time_ms() -> float:
	return phys_time_ms() + proc_time_ms()


func phys_time_ms() -> float:
	if _phys_frames == 0:
		return 0.0
	return float(_phys_usec) / float(_phys_frames) / 1000.0


func proc_time_ms() -> float:
	if _proc_frames == 0:
		return 0.0
	return float(_proc_usec) / float(_proc_frames) / 1000.0


func reset_timing() -> void:
	_phys_usec = 0
	_phys_frames = 0
	_proc_usec = 0
	_proc_frames = 0


# ------------------------------------------------------------------ tick

func _physics_process(delta: float) -> void:
	if not enabled:
		return
	var t0 := Time.get_ticks_usec()
	if Game.player == null or graph == null:
		_stop_all()
	else:
		_update_focus()
		_try_traffic()
		_tick_peds(delta)
		_tick_cars(delta)
		_tick_hits(delta)
		_tick_aim(delta)
		_tick_spawn(delta)
		_driver_t += delta
		if _driver_t >= 0.25:
			_driver_t = 0.0
			if _drivers != null:
				_drivers.tick()
	_phys_usec += Time.get_ticks_usec() - t0
	_phys_frames += 1


func _process(delta: float) -> void:
	if not enabled:
		return
	var t0 := Time.get_ticks_usec()
	_view_t += delta
	if _view_t >= 0.25:
		_view_t = 0.0
		if _drivers != null:
			_drivers.update_view()
	_proc_usec += Time.get_ticks_usec() - t0
	_proc_frames += 1


## Nothing to steer around: everybody just stands where they are.
func _stop_all() -> void:
	for ped in _peds:
		if ped.alive and is_instance_valid(ped.body):
			ped.body.wish_speed = 0.0
			ped.body.wish_dir = Vector3.ZERO


func _update_focus() -> void:
	var pl: Node3D = Game.player
	if pl == null:
		return
	var ride := pl.get("current_vehicle") as Node3D
	if ride != null and is_instance_valid(ride):
		_focus = ride.global_position
	else:
		_focus = pl.global_position
	_have_focus = true


func _tick_peds(delta: float) -> void:
	var space := get_world_3d().direct_space_state
	var drop2 := DROP_DIST * DROP_DIST
	for i in range(_peds.size() - 1, -1, -1):
		var ped = _peds[i]
		if not is_instance_valid(ped.body):
			# the body went away behind our back (its own corpse timer, or any other queue_free):
			# putting a freed instance into a typed variable is a runtime error that would abort the
			# whole tick, so the record is tested and dropped first
			_peds.remove_at(i)
			continue
		var body: Character = ped.body
		if body == null or not is_instance_valid(body):
			_peds.remove_at(i)
			continue
		if not ped.alive:
			ped.dead_t += delta
			if ped.dead_t > maxf(body.corpse_time, 1.0) + 0.2:
				_drop_ped(i)
			continue
		if _have_focus and body.global_position.distance_squared_to(_focus) > drop2:
			_drop_ped(i)
			continue
		ped.think_t += delta
		if ped.think_t >= ped.think_dt:
			var dt: float = ped.think_t
			ped.think_t = 0.0
			ped.think(dt, space)
		ped.tick_move(delta, space)


func _drop_ped(i: int) -> void:
	if i < 0 or i >= _peds.size():
		return
	var ped = _peds[i]
	_peds.remove_at(i)
	if not is_instance_valid(ped.body):
		# same hazard as the tick: a freed instance must never reach the typed local
		return
	var body: Character = ped.body
	if body != null and is_instance_valid(body):
		body.queue_free()


# ------------------------------------------------------------------ spawning

func _tick_spawn(delta: float) -> void:
	if not _have_focus:
		return
	if count() >= max_peds:
		return
	_spawn_t += delta
	if _spawn_t < SPAWN_INTERVAL:
		return
	_spawn_t = 0.0
	var made := 0
	while made < 2 and count() < max_peds:
		if not _spawn_one():
			break
		made += 1


func _spawn_one() -> bool:
	var cam: Camera3D = Game.camera
	var fallback_pos := Vector3.ZERO
	var fallback_yaw := 0.0
	var have_fallback := false
	for i in SPAWN_TRIES:
		var e: RoadGraph.Edge = graph.edges[_rng.randi() % graph.edges.size()]
		if not Routes.walkable(e):
			continue
		var trim := Routes.trim_of(e)
		var s := _rng.randf_range(trim, e.length - trim)
		var side := 1 if _rng.randf() < 0.5 else -1
		var lat := _rng.randf_range(-Routes.LAT_MAX, Routes.LAT_MAX)
		var p := Routes.sidewalk_point(graph, e, s, side, lat)
		var d := p.distance_to(_focus)
		if d < SPAWN_MIN or d > SPAWN_MAX:
			continue
		var along := Vector3(e.dir.x, 0.0, e.dir.y)
		if _rng.randf() < 0.5:
			along = -along
		var yaw := Util.yaw_from_dir(along)
		if not have_fallback:
			fallback_pos = p
			fallback_yaw = yaw
			have_fallback = true
		var off_camera := cam == null or not cam.is_position_in_frustum(p)
		if off_camera or d > 60.0:
			_make_ped(p, yaw, null, "")
			return true
	if have_fallback:
		_make_ped(fallback_pos, fallback_yaw, null, "")
		return true
	return false


func _make_ped(pos: Vector3, yaw: float, look: Variant, role: String) -> Character:
	pos = _clear_spot(pos)
	var district_name := ""
	if layout != null:
		district_name = layout.district_at(pos.x, pos.z)
	var use_look: CharLook = look as CharLook
	var aggressive := false
	var armed := false
	if role == "gang" or role == "armed":
		aggressive = true
		armed = role == "armed"
		if use_look == null:
			use_look = CharLook.role(_rng, "gang")
	elif use_look == null:
		aggressive = _rng.randf() < _aggressive_chance(district_name)
		if aggressive:
			use_look = CharLook.role(_rng, "crew" if _is_port(district_name) else "gang")
		else:
			use_look = _district_look(district_name)
	var ch := Character.new()
	ch.name = "Ped"
	ch.is_player = false
	ch.configure(use_look)
	ch.corpse_time = CORPSE_TIME
	ch.add_to_group("peds")
	add_child(ch)
	ch.teleport(pos, yaw)
	var ped = PedScript.new()
	ped.setup(self, ch, _rng, district_name)
	ped.aggressive = aggressive
	if aggressive:
		ped.arm("pistol" if armed else "fists")
	ped.route_from(pos, yaw)
	ch.damaged.connect(_on_ped_damaged.bind(ped))
	ch.died.connect(_on_ped_died.bind(ped))
	_peds.append(ped)
	return ch


## A point on the same sidewalk that no prop occupies: the walk band overlaps the shelter of a bus
## stop, and a body put down inside one would start out stuck against it.
func _clear_spot(p: Vector3) -> Vector3:
	if graph == null:
		return p
	var space := get_world_3d().direct_space_state
	if space == null or _spot_free(space, p):
		return p
	var e: RoadGraph.Edge = Routes.nearest_edge(graph, p)
	if e == null:
		return p
	var q := Vector2(p.x, p.z)
	var side: int = Routes.side_of(graph, e, p)
	var s: float = clampf(Routes.project_s(e, q), Routes.trim_of(e), e.length - Routes.trim_of(e))
	var off: float = Routes.lateral_of(graph, e, side, p)
	for d: float in [0.45, -0.45, 0.9, -0.9, 1.4, -1.4]:
		var o: float = clampf(off + d, 0.6, maxf(e.sidewalk - 0.4, 0.6))
		if absf(o - off) < 0.05:
			continue
		var alt: Vector3 = Routes.point_at_offset(graph, e, s, side, o)
		if _spot_free(space, alt):
			return alt
	return p


func _spot_free(space: PhysicsDirectSpaceState3D, p: Vector3) -> bool:
	_spot_q.transform = Transform3D(Basis(), p + Vector3.UP * 0.95)
	return space.intersect_shape(_spot_q, 1).is_empty()


func _aggressive_chance(district_name: String) -> float:
	match district_name:
		"Centro", "Aeropuerto":
			return 0.0
		"Barrio Coral", "Colinas del Sol":
			return 0.17
		"Puerto Viejo", "Marina Azul":
			return 0.09
	return 0.06


func _is_port(district_name: String) -> bool:
	return district_name == "Puerto Viejo" or district_name == "Marina Azul"


func _district_look(district_name: String) -> CharLook:
	var table: Dictionary = DISTRICT_ROLES.get(district_name, {})
	if table.is_empty() or _rng.randf() < 0.18:
		return CharLook.random(_rng)
	var total := 0
	for k: String in table:
		total += int(table[k])
	var roll := _rng.randi() % maxi(total, 1)
	for k: String in table:
		roll -= int(table[k])
		if roll < 0:
			return CharLook.role(_rng, k)
	return CharLook.random(_rng)


## Two pedestrians close to each other stop and talk for a while.
func try_pair(a) -> void:
	if a == null or not a.alive or a.state != PedScript.State.STROLL or a.crossing:
		return
	var best = null
	var bd := TALK_DISTANCE * TALK_DISTANCE
	for b in _peds:
		if b == a or not b.alive:
			continue
		if not is_instance_valid(b.body):
			continue
		if b.state != PedScript.State.STROLL or b.crossing:
			continue
		var d: float = a.body.global_position.distance_squared_to(b.body.global_position)
		if d < bd:
			bd = d
			best = b
	if best == null:
		return
	var dur := _rng.randf_range(8.0, 20.0)
	a.begin_talk(best.body, dur)
	best.begin_talk(a.body, dur)



# ------------------------------------------------------------------ danger

func _tick_aim(delta: float) -> void:
	_aim_t += delta
	if _aim_t < AIM_RATE:
		return
	_aim_t = 0.0
	var pl: Node3D = Game.player
	if pl == null:
		return
	var w: Weapon = pl.get("weapon") as Weapon
	var threatening: bool = bool(pl.get("aiming")) and w != null and w.kind != "melee"
	if not threatening:
		for ped in _peds:
			if ped.threat:
				ped.set_threat(false, Vector3.ZERO)
		return
	var space := get_world_3d().direct_space_state
	var origin: Vector3 = pl.call("get_aim_origin")
	var adir: Vector3 = pl.get("aim_dir")
	var pp: Vector3 = pl.global_position
	for ped in _peds:
		if not ped.alive:
			continue
		if not is_instance_valid(ped.body):
			continue
		var body: Character = ped.body
		var d := body.global_position.distance_to(pp)
		if d > AIM_NEAR:
			if ped.threat:
				ped.set_threat(false, Vector3.ZERO)
			continue
		var on := d <= AIM_RANGE and _aimed_at(space, body, origin, adir)
		if on:
			if ped.aggressive and d <= FIGHT_AIM_RANGE:
				ped.provoke(pl)
			else:
				ped.set_threat(true, pp)
		elif ped.threat:
			ped.set_threat(false, Vector3.ZERO)


func _aimed_at(space: PhysicsDirectSpaceState3D, body: Character, origin: Vector3, adir: Vector3) -> bool:
	var chest: Vector3 = body.get_aim_origin()
	var to := chest - origin
	if to.length_squared() < 0.04:
		return true
	if to.normalized().dot(adir) < AIM_COS:
		return false
	return _clear_line(space, origin, chest)


func _clear_line(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> bool:
	if space == null:
		return false
	_ray.from = from
	_ray.to = to
	_ray.collision_mask = Game.LAYER_WORLD
	return space.intersect_ray(_ray).is_empty()


func _tick_cars(delta: float) -> void:
	_car_t += delta
	if _car_t < CAR_CACHE:
		return
	_car_t = 0.0
	_car_n = 0
	for n in get_tree().get_nodes_in_group("vehicles"):
		var v := n as Vehicle
		if v == null or not is_instance_valid(v):
			continue
		var lv := v.linear_velocity
		if lv.length_squared() < CAR_SPEED * CAR_SPEED:
			continue
		if _car_n >= _car_pos.size():
			_car_pos.append(Vector3.ZERO)
			_car_vel.append(Vector3.ZERO)
		_car_pos[_car_n] = v.global_position
		_car_vel[_car_n] = lv
		_car_n += 1


## A car heading at somebody at speed makes them jump aside.
func _tick_hits(delta: float) -> void:
	_hit_t += delta
	if _hit_t < 0.1:
		return
	_hit_t = 0.0
	if _car_n == 0:
		return
	var range2 := CAR_RANGE * CAR_RANGE
	for ped in _peds:
		if not ped.alive:
			continue
		if not is_instance_valid(ped.body):
			continue
		var body: Character = ped.body
		var p := body.global_position
		for i in _car_n:
			var cp := _car_pos[i]
			if cp.distance_squared_to(p) > range2:
				continue
			var vel := _car_vel[i]
			var to := p - cp
			to.y = 0.0
			var l := to.length()
			if l < 0.4:
				continue
			to /= l
			var closing := vel.dot(to)
			if closing < CAR_SPEED + 0.5:
				continue
			var side := Vector3(-vel.z, 0.0, vel.x)
			if side.dot(to) < 0.0:
				side = -side
			ped.dodge(side.normalized())
			break


# ------------------------------------------------------------------ damage and death

func _on_ped_damaged(ch: Node3D, _amount: float, source: Node, kind: String, ped) -> void:
	ped_attacked.emit(ch as Character, source, kind)
	if is_instance_valid(ped):
		ped.hurt(source, kind)


func _on_ped_died(ch: Node3D, ped) -> void:
	if not ped.alive:
		return
	ped.alive = false
	ped.dead_t = 0.0
	ped_died.emit(ch as Character, ped.last_source)


# ------------------------------------------------------------------ visible drivers

func _ensure_drivers() -> void:
	if _drivers != null:
		return
	_drivers = DriversScript.new()
	_drivers.setup(self)


func _try_traffic() -> void:
	if _traffic != null and is_instance_valid(_traffic):
		return
	if main == null:
		return
	var t: Variant = main.get("traffic")
	var node := t as Node
	if node == null:
		return
	_traffic = node
	if node.has_signal("driver_bailed") and not node.is_connected("driver_bailed", _on_traffic_bailed):
		node.connect("driver_bailed", _on_traffic_bailed)


## The player took the car: the driver gets out, becomes a pedestrian and runs (or turns on him).
func bail_driver(driver: Character, car: Vehicle, player: Node) -> void:
	if driver == null or not is_instance_valid(driver):
		return
	_ensure_drivers()
	var ag: Variant = driver.get("aggressive")
	var aggressive := ag is bool and bool(ag)
	if not _drivers.eject(driver, car):
		return
	_adopt_body(driver, true, aggressive)
	driver_bailed.emit(driver, car)


func _on_traffic_bailed(vehicle: Node) -> void:
	var car := vehicle as Vehicle
	if car == null or not is_instance_valid(car):
		return
	var drv := car.driver as Character
	if drv == null or not is_instance_valid(drv):
		return
	_ensure_drivers()
	if not _drivers.owns(drv):
		return
	bail_driver(drv, car, Game.player)


## Turn a body that already exists (a bailed driver) into a pedestrian.
func _adopt_body(body: Character, fleeing: bool, aggressive: bool) -> void:
	if body == null or not is_instance_valid(body):
		return
	for known in _peds:
		if known.body == body:
			# already ours (traffic handed the same body over a second time): one record per body
			return
	body.add_to_group("peds")
	body.corpse_time = CORPSE_TIME
	body.collide_vehicles = true
	var pos := body.global_position
	var district_name := ""
	if layout != null:
		district_name = layout.district_at(pos.x, pos.z)
	var ped = PedScript.new()
	ped.setup(self, body, _rng, district_name)
	ped.aggressive = aggressive
	ped.route_from(pos, body.facing)
	body.damaged.connect(_on_ped_damaged.bind(ped))
	body.died.connect(_on_ped_died.bind(ped))
	_peds.append(ped)
	if not body.alive:
		# the body died before this manager knew it (shot through the window, killed in the crash):
		# its died signal has already fired, so its own corpse timer is the only thing counting down.
		# Adopt the corpse: _tick_peds then drops it through the normal dead path, and it never
		# flees, provokes or arms.
		ped.alive = false
		ped.dead_t = 0.0
		return
	if ped.aggressive:
		ped.arm("pistol" if _rng.randf() < 0.4 else "fists")
		ped.provoke(Game.player)
	elif fleeing and Game.player is Node3D:
		var from := (Game.player as Node3D).global_position
		ped.flee(from, 10.0, 16.0)
