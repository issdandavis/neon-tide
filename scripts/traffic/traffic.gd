class_name Traffic
extends Node3D
## Road traffic for NEON TIDE: AI cars that drive the road graph, obey the signals, queue behind
## each other, park along the kerbs and panic when a gun goes off.
##
## Every AI car is a real Vehicle (VehicleBody3D): this node only writes the driver inputs
## (throttle_in / steer_in / brake_in) at 10 Hz, staggered across the fleet, so the physics stays
## on for everyone. A car follows the centre line of its lane on the current edge and a quadratic
## Bezier through each junction (from the end of the incoming lane to the start of the outgoing
## lane, control point where the two lane lines meet).
##
## Usage: add the node under the world root at the origin, then call setup(main) once the city is
## built. Everything else is driven from _physics_process; other modules only call the public API.
##
## All coordinates are world space. Edges must be straight (the city graph builds them that way).
##
## Knobs: enabled (stop driving the fleet), max_cars (AI cars alive at once, default 26),
## max_parked (kerbside cars kept in slots, performance knob), driver_factory
## (func(vehicle: Vehicle) -> Node, called for every new AI car; with no factory a plain Node
## named "driver" is attached as a placeholder). signal_state(), nearest_vehicle(), release(),
## spawn_vehicle() and signal driver_bailed are the integration surface for the other modules.

signal driver_bailed(vehicle: Node)

const TrafficCarScript := preload("res://scripts/traffic/traffic_car.gd")
const TM := preload("res://scripts/traffic/traffic_math.gd")

# --- signals: 26 s cycle, 10 s green + 3 s yellow per group
const CYCLE := 26.0
const GREEN_T := 10.0
const YELLOW_T := 3.0

# --- driving
const AI_INTERVAL := 0.1          # seconds between two decisions of one car
const ROUTE_AHEAD := 60.0         # pick the next edge this far before the junction
const TURN_SPEED := 5.5           # m/s through a junction when turning
const THRU_SPEED := 9.0           # m/s through a junction when going straight
const PROFILE_ACC := 2.6          # comfortable deceleration used by the speed profile
const HARD_BRAKE_ACC := 7.0       # deceleration the obstacle probe has to cover
const FOLLOW_TIME := 1.2          # keep this much travel time behind the car in front
const FOLLOW_GAP := 2.5           # plus this much standing room
const HONK_AFTER := 8.0           # seconds blocked before the horn
const FLEE_TIME := 20.0
const FLEE_MULT := 1.6
const GUNSHOT_RADIUS := 70.0
const EXPLOSION_RADIUS := 90.0
const FLEE_CHANCE := 0.6

# --- population
const SPAWN_MIN := 130.0
const SPAWN_MAX := 230.0
const DROP_DIST := 280.0
const SPAWN_GAP := 9.0
const SPAWN_TICK := 0.35
const BLOCK_DROP_DIST := 60.0

# --- parking
const PARK_SLOT := 7.0
const PARK_CHANCE := 0.35
const PARK_KEEP := 170.0
const PARK_DROP := 230.0
const PARK_CLEAR := 6.5
const PARK_TICK := 1.0

# --- district mixes (weights out of the listed total)
const MIX_CITY := {
	"sedan": 30, "hatch": 24, "suv": 18, "taxi": 10, "pickup": 7, "van": 6, "sport": 3, "police": 2,
}
const MIX_HILLS := {
	"hatch": 30, "suv": 26, "pickup": 17, "sedan": 14, "van": 8, "sport": 3, "police": 1, "taxi": 1,
}
const MIX_PORT := {
	"van": 30, "pickup": 26, "sedan": 16, "suv": 14, "hatch": 9, "taxi": 3, "sport": 1, "police": 1,
}
const MIX_AIRPORT := {
	"sedan": 38, "taxi": 22, "van": 18, "hatch": 10, "suv": 6, "pickup": 4, "police": 2, "sport": 0,
}

var enabled := true
var max_cars := 26
var max_parked := 48               # performance knob: kerbside cars kept alive at once
var driver_factory: Callable
## Vehicles that are not part of the fleet but stand on the road (the player's own car, wrecks):
## the spawner keeps clear of them.
var foreign_vehicles: Array[Vehicle] = []

var main: Node
var graph: RoadGraph
var layout: CityLayout

var _cars: Array = []              # Array of TrafficCarScript (AI driven)
var _parked: Array = []            # Array of {v: Vehicle, key: Vector2i}
var _released := {}                # instance id -> true, cars handed to someone else
var _signals: Array = []           # node id -> Vector2i(edge_a0, edge_a1) of the first green group
var _slots := {}                   # edge id -> PackedVector2Array of (s, direction bit)
var _parked_keys := {}             # Vector2i(edge*2+dir, slot) -> true
var _clock := 0.0
var _signal_t := 0.0
var _spawn_t := 0.0
var _park_t := 0.0
var _focus := Vector3.ZERO
var _rng := RandomNumberGenerator.new()


# ------------------------------------------------------------------ public API

func setup(main_node: Node) -> void:
	main = main_node
	if main == null:
		push_warning("Traffic.setup: no main node")
		return
	layout = main.get("layout") as CityLayout
	if layout == null:
		push_error("Traffic.setup: main has no CityLayout")
		return
	graph = layout.graph
	_rng.randomize()
	_clock = 0.0
	_signal_t = 0.0
	_focus = _focus_pos()
	_build_signals()
	_build_slots()


## 0 = green, 1 = yellow, 2 = red for a car arriving on edge_id at node node_id.
## Non-signalised nodes (degree 2) and unknown edges always read green.
func signal_state(node_id: int, edge_id: int) -> int:
	if graph == null or node_id < 0 or node_id >= graph.nodes.size():
		return 0
	var nd = graph.nodes[node_id]
	if not nd.signalized or not nd.edges.has(edge_id):
		return 0
	var pr: Vector2i = _signals[node_id]
	if pr.x < 0:
		return 0
	var in_a := pr.x == edge_id or pr.y == edge_id
	var ph: float = nd.phase
	var t: float = fposmod(_signal_t + ph * CYCLE, CYCLE)
	if t < GREEN_T:
		return 0 if in_a else 2
	if t < GREEN_T + YELLOW_T:
		return 1 if in_a else 2
	if t < 2.0 * GREEN_T + YELLOW_T:
		return 2 if in_a else 0
	return 2 if in_a else 1


func on_gunshot(pos: Vector3, source: Node) -> void:
	_alert(pos, GUNSHOT_RADIUS, source)


func on_explosion(pos: Vector3) -> void:
	_alert(pos, EXPLOSION_RADIUS, null)


func nearest_vehicle(pos: Vector3, max_dist: float) -> Vehicle:
	var best: Vehicle = null
	var bd := max_dist
	for n in get_tree().get_nodes_in_group("vehicles"):
		var v := n as Vehicle
		if v == null or not is_instance_valid(v) or not v.is_alive():
			continue
		var d := v.global_position.distance_to(pos)
		if d <= bd:
			bd = d
			best = v
	return best


## A car that was taken over by the player (or anyone else): traffic never touches it again.
func release(vehicle: Vehicle) -> void:
	if vehicle == null or not is_instance_valid(vehicle):
		return
	_released[vehicle.get_instance_id()] = true
	for i in range(_cars.size() - 1, -1, -1):
		var rec = _cars[i]
		if rec.vehicle != vehicle:
			continue
		_cars.remove_at(i)
		_drop_driver(rec, vehicle)
	for i in range(_parked.size() - 1, -1, -1):
		var pr: Dictionary = _parked[i]
		if pr["v"] == vehicle:
			_parked_keys.erase(pr["key"])
			_parked.remove_at(i)
	vehicle.ai_controlled = false


## Spawns one car. With with_driver it joins the AI fleet and follows the nearest lane.
func spawn_vehicle(id: String, pos: Vector3, yaw: float, with_driver := true) -> Vehicle:
	return _create_car(id, pos, yaw, with_driver)


func _exit_tree() -> void:
	# shove the cars' engine loops back into the pool so nothing is left playing at shutdown
	for rec in _cars:
		if not is_instance_valid(rec.vehicle):
			continue
		var v: Vehicle = rec.vehicle
		if v.driver == rec.driver_node and not _released.has(v.get_instance_id()):
			v.set_driver(null)
	TrafficCarScript.clear_shape_cache()


# ------------------------------------------------------------------ diagnostics

func active_count() -> int:
	return _cars.size()


func parked_count() -> int:
	return _parked.size()


## Snapshot of the AI fleet for tests and debug overlays.
func car_states() -> Array:
	var out: Array = []
	for rec in _cars:
		var v: Vehicle = rec.vehicle
		if not is_instance_valid(v):
			continue
		out.append({
			"vehicle": v, "pos": v.global_position, "speed": v.get_speed(), "target": rec.target,
			"edge": rec.edge, "rev": rec.rev, "lane": rec.lane, "s": rec.s,
			"remaining": rec.remaining(), "in_junction": rec.in_junction, "node": rec.j_node,
			"next_edge": rec.next_edge, "at_stop_line": rec.at_stop_line, "flee": rec.flee,
			"lateral": rec.lateral(), "lat_signed": rec.lateral_signed(), "done": rec.done,
			"dist": v.global_position.distance_to(_focus),
		})
	return out


func parked_vehicles() -> Array:
	var out: Array = []
	for pr in _parked:
		var v: Vehicle = pr["v"]
		if is_instance_valid(v):
			out.append(v)
	return out


# ------------------------------------------------------------------ tick

func _physics_process(delta: float) -> void:
	if graph == null:
		return
	_clock += delta
	_signal_t += delta
	_focus = _focus_pos()
	if not enabled:
		for i in range(_cars.size() - 1, -1, -1):
			var rec = _cars[i]
			if not is_instance_valid(rec.vehicle):
				_cars.remove_at(i)
				continue
			var v: Vehicle = rec.vehicle
			v.throttle_in = 0.0
			v.brake_in = 1.0
			v.steer_in = 0.0
		return
	var space := get_world_3d().direct_space_state
	var f2 := Vector2(_focus.x, _focus.z)
	for i in range(_cars.size() - 1, -1, -1):
		var rec = _cars[i]
		if not is_instance_valid(rec.vehicle):
			_cars.remove_at(i)
			continue
		var v: Vehicle = rec.vehicle
		if rec.done:
			_tick_wreck(rec, i)
			continue
		rec.advance()
		rec.decision_t += delta
		if rec.decision_t >= AI_INTERVAL:
			rec.decision_t -= AI_INTERVAL
			_decide(rec, space)
		var dx: float = v.global_position.x - f2.x
		var dz: float = v.global_position.z - f2.y
		if rec.drop or dx * dx + dz * dz > DROP_DIST * DROP_DIST:
			_remove_car(i)
	_spawn_t += delta
	if _spawn_t >= SPAWN_TICK:
		_spawn_t = 0.0
		_spawn_tick()
	_park_t += delta
	_pin_parked()
	if _park_t >= PARK_TICK:
		_park_t = 0.0
		_park_tick()


## A parked car with nobody in it is held exactly in its slot: the vehicle simulation leaves a
## residual creep, and a kerbside car must stay put until someone takes it.
func _pin_parked() -> void:
	for i in range(_parked.size() - 1, -1, -1):
		var pr: Dictionary = _parked[i]
		var pv: Vehicle = pr["v"]
		if not is_instance_valid(pv):
			_parked_keys.erase(pr["key"])
			_parked.remove_at(i)
			continue
		if pv.driver != null or pv.get_speed() > 2.0:
			continue
		var lv := pv.linear_velocity
		pv.linear_velocity = Vector3(0.0, lv.y, 0.0)
		pv.angular_velocity = Vector3.ZERO


func _tick_wreck(rec, i: int) -> void:
	var v: Vehicle = rec.vehicle
	if _clock < rec.wreck_at:
		return
	if v.global_position.distance_to(_focus) < 80.0 and _in_view(v.global_position):
		return
	_cars.remove_at(i)
	v.queue_free()


# ------------------------------------------------------------------ signals and slots

func _build_signals() -> void:
	_signals.clear()
	_signals.resize(graph.nodes.size())
	_signals.fill(Vector2i(-1, -1))
	for nd in graph.nodes:
		if not nd.signalized or nd.edges.size() < 3:
			continue
		# the two most opposed edges: the pair whose directions are closest to a straight line
		# through the node (smallest angle between the two lanes, i.e. |cos| closest to 1)
		var best := -2.0
		var bi := 0
		var bj := 1
		var m: int = nd.edges.size()
		for i in m:
			for j in range(i + 1, m):
				var c: float = absf(cos(nd.angles[j] - nd.angles[i]))
				if c > best:
					best = c
					bi = i
					bj = j
		_signals[nd.id] = Vector2i(nd.edges[bi], nd.edges[bj])


func _build_slots() -> void:
	_slots.clear()
	for e in graph.edges:
		if e.lanes <= 0 or e.parking <= 0.05 or e.length < 30.0:
			continue
		var ka: int = graph.nodes[e.a].edges.find(e.id)
		var kb: int = graph.nodes[e.b].edges.find(e.id)
		var sa: float = 0.0 if ka < 0 else float(graph.nodes[e.a].starts[ka])
		var sb: float = 0.0 if kb < 0 else float(graph.nodes[e.b].starts[kb])
		var lo: float = sa + 7.0
		var hi: float = e.length - sb - 7.0
		var list := PackedVector2Array()
		var n: int = int(floor(e.length / PARK_SLOT))
		for k in n:
			var sv := float(k) * PARK_SLOT + PARK_SLOT * 0.5
			if sv < lo or sv > hi:
				continue
			if Util.hash01(e.id, k, 11) >= PARK_CHANCE:
				continue
			var dirbit := 0 if Util.hash01(e.id, k, 23) < 0.5 else 1
			list.append(Vector2(sv, float(dirbit)))
		if not list.is_empty():
			_slots[e.id] = list


# ------------------------------------------------------------------ spawning

func _spawn_tick() -> void:
	if not enabled or graph == null:
		return
	var have: int = _cars.size()
	if have >= max_cars:
		return
	var want: int = mini(3, max_cars - have)
	for i in want:
		if _try_spawn() == null:
			return


func _try_spawn() -> Vehicle:
	var fallback := Vector3.INF
	var fallback_yaw := 0.0
	var fallback_id := ""
	var n: int = graph.edges.size()
	if n == 0:
		return null
	for attempt in 40:
		var e = graph.edges[_rng.randi() % n]
		if e.lanes <= 0 or e.length < 30.0:
			continue
		if e.kind == RoadGraph.Kind.RUNWAY or e.kind == RoadGraph.Kind.TAXIWAY:
			continue
		var rev := (_rng.randi() % 2) == 0
		var lanes: int = int(e.lanes)
		var lane: int = _rng.randi() % lanes
		var sv := _rng.randf_range(14.0, e.length - 14.0)
		var p: Vector2 = TM.lane_point(e, rev, lane, sv)
		var dx: float = p.x - _focus.x
		var dz: float = p.y - _focus.z
		var d := sqrt(dx * dx + dz * dz)
		if d < SPAWN_MIN or d > SPAWN_MAX:
			continue
		var pos := Vector3(p.x, graph.edge_y(e, sv) + 0.7, p.y)
		if _district_weight(pos) < _rng.randf():
			continue
		if not _spawn_clear(pos):
			continue
		var dir: Vector2 = TM.dir_of(e, rev)
		var yaw := Util.yaw_from_dir(Vector3(dir.x, 0.0, dir.y))
		var id := _pick_id(pos)
		if not _in_view(pos):
			return _create_car(id, pos, yaw, true)
		fallback = pos
		fallback_yaw = yaw
		fallback_id = id
	if fallback != Vector3.INF:
		return _create_car(fallback_id, fallback, fallback_yaw, true)
	return null


## District mix for a position; the airport only gets a fraction of the attempts.
func _district_weight(pos: Vector3) -> float:
	var d := ""
	if layout != null:
		d = layout.district_at(pos.x, pos.z)
	if d == "Aeropuerto":
		return 0.35
	return 1.0


func _pick_id(pos: Vector3) -> String:
	var d := ""
	if layout != null:
		d = layout.district_at(pos.x, pos.z)
	var mix: Dictionary = MIX_CITY
	match d:
		"Colinas del Sol", "Barrio Coral", "Isla Norte", "Isla Estrella":
			mix = MIX_HILLS
		"Puerto Viejo", "Marina Azul":
			mix = MIX_PORT
		"Aeropuerto":
			mix = MIX_AIRPORT
	var total := 0
	for k in mix:
		total += int(mix[k])
	if total <= 0:
		return "sedan"
	var r := _rng.randi() % total
	for k in mix:
		r -= int(mix[k])
		if r < 0:
			return String(k)
	return "sedan"


func _spawn_clear(pos: Vector3) -> bool:
	var lim := SPAWN_GAP * SPAWN_GAP
	for rec in _cars:
		var v: Vehicle = rec.vehicle
		if is_instance_valid(v) and v.global_position.distance_squared_to(pos) < lim:
			return false
	for pr in _parked:
		var pv: Vehicle = pr["v"]
		if is_instance_valid(pv) and pv.global_position.distance_squared_to(pos) < lim:
			return false
	for fv in foreign_vehicles:
		if is_instance_valid(fv) and fv.global_position.distance_squared_to(pos) < lim:
			return false
	return true


func _create_car(id: String, pos: Vector3, yaw: float, with_driver: bool) -> Vehicle:
	var v := Vehicle.create(id)
	add_child(v)
	v.global_transform = Transform3D(Util.yaw_basis(yaw), pos)
	v.ai_controlled = with_driver
	if String(v.spec.get("kind", "")) == "police":
		v.add_to_group("police")
	if not with_driver:
		v.handbrake_in = true
		return v
	var rec = TrafficCarScript.new()
	rec.setup(v, graph)
	rec.route_from(pos, yaw)
	rec.set_speed_factor(_rng)
	rec.decision_t = _rng.randf() * AI_INTERVAL
	if rec.edge < 0:
		v.queue_free()
		return null
	_attach_driver(rec)
	_choose_next(rec)
	v.destroyed.connect(_on_car_destroyed)
	_cars.append(rec)
	return v


func _attach_driver(rec) -> void:
	var v: Vehicle = rec.vehicle
	var d: Node = null
	if driver_factory.is_valid():
		var r: Variant = driver_factory.call(v)
		if r is Node:
			d = r
	if d == null:
		# placeholder until the character system exists; parented to the car so it lives and
		# dies with it
		d = Node.new()
		d.name = "driver"
		v.add_child(d)
		rec.placeholder = true
	rec.driver_node = d
	v.set_driver(d)


## Drops the driver of a car that leaves the fleet (bail out, release, despawn).
func _drop_driver(rec, v: Vehicle) -> void:
	if not is_instance_valid(v):
		return
	if v.driver == rec.driver_node:
		v.set_driver(null)
	if rec.placeholder and rec.driver_node != null and is_instance_valid(rec.driver_node):
		rec.driver_node.queue_free()
	rec.driver_node = null


func _remove_car(i: int) -> void:
	var rec = _cars[i]
	_cars.remove_at(i)
	_drop_driver(rec, rec.vehicle)
	if is_instance_valid(rec.vehicle):
		rec.vehicle.queue_free()


func _on_car_destroyed(v: Node) -> void:
	if _released.has(v.get_instance_id()):
		return
	for rec in _cars:
		if rec.vehicle == v:
			rec.done = true
			rec.flee = false
			rec.wreck_at = _clock + _rng.randf_range(20.0, 40.0)
			if is_instance_valid(rec.vehicle):
				rec.vehicle.ai_controlled = false
			return


# ------------------------------------------------------------------ route choice

func _choose_next(rec) -> void:
	if rec.edge < 0 or graph == null:
		return
	var e = graph.edges[rec.edge]
	var node_id: int = e.a if rec.rev else e.b
	var nd = graph.nodes[node_id]
	var ki: int = nd.edges.find(rec.edge)
	var si: float = 0.0 if ki < 0 else float(nd.starts[ki])
	var din: Vector2 = TM.dir_of(e, rec.rev)
	var yaw_in := atan2(-din.x, -din.y)
	var eids: Array[int] = []
	var erevs: Array[bool] = []
	var ecats: Array[int] = []
	var counts: Array[int] = [0, 0, 0]
	for other in nd.edges:
		if other == rec.edge:
			continue
		var oe = graph.edges[other]
		if oe.lanes <= 0:
			continue
		var dout: Vector2 = graph.dir_at(nd, oe)
		var t := wrapf(atan2(-dout.x, -dout.y) - yaw_in, -PI, PI)
		var cat := 0
		if absf(t) < 0.8:
			cat = 0
		elif t < 0.0:
			cat = 1
		else:
			cat = 2
		eids.append(other)
		erevs.append(oe.b == node_id)
		ecats.append(cat)
		counts[cat] += 1
	var weights: Array[float] = [0.55, 0.25, 0.20]     # straight / right / left
	var total := 0.0
	for c in 3:
		if counts[c] > 0:
			total += weights[c]
	if total <= 0.0:
		_dead_end(rec)
		return
	var r := _rng.randf() * total
	var cat := -1
	for c in 3:
		if counts[c] <= 0:
			continue
		r -= weights[c]
		cat = c
		if r <= 0.0:
			break
	if counts[cat] <= 0:
		for c in 3:
			if counts[c] > 0:
				cat = c
	var pick := _rng.randi() % counts[cat]
	var idx := -1
	for i in ecats.size():
		if ecats[i] != cat:
			continue
		if pick == 0:
			idx = i
			break
		pick -= 1
	if idx < 0:
		return
	_set_next(rec, nd, e, node_id, si, eids[idx], erevs[idx], ecats[idx])


## Dead end: the road simply stops, so the car crawls to the end and turns round there
## (see _decide). It never builds a junction curve into the void.
func _dead_end(rec) -> void:
	rec.dead_end = true
	rec.has_next = false
	rec.next_edge = -1


func _set_next(rec, nd, e, node_id: int, si: float,
		next_id: int, next_rev: bool, cat: int) -> void:
	var oe = graph.edges[next_id]
	var ko: int = nd.edges.find(next_id)
	var so: float = 0.0 if ko < 0 else float(nd.starts[ko])
	var lanes_out: int = int(oe.lanes)
	var lane_out: int = clampi(int(rec.lane), 0, lanes_out - 1)
	if next_id != rec.edge:
		if cat == 1:
			lane_out = oe.lanes - 1          # right turn: kerb lane
		elif cat == 2:
			lane_out = 0                     # left turn: inner lane
	var s_in: float = si if rec.rev else e.length - si
	var s_out: float = (oe.length - so) if next_rev else so
	rec.next_edge = next_id
	rec.next_rev = next_rev
	rec.next_lane = lane_out
	rec.has_next = true
	rec.straight_next = cat == 0
	rec.j_node = node_id
	rec.j_s_in = si
	rec.exit_s = s_out
	rec.j_curve = TM.junction_curve(e, rec.rev, rec.lane, s_in, oe, next_rev, lane_out, s_out)
	rec.j_total = rec.j_curve["length"]


# ------------------------------------------------------------------ driving

func _decide(rec, space: PhysicsDirectSpaceState3D) -> void:
	var v: Vehicle = rec.vehicle
	if not is_instance_valid(v) or not v.is_alive():
		return
	if rec.needs_route:
		rec.needs_route = false
		_choose_next(rec)
	var e = graph.edges[rec.edge]
	var v_now: float = max(v.forward_speed, 0.0)
	var rem: float = rec.remaining()
	if not rec.has_next and rem <= ROUTE_AHEAD:
		_choose_next(rec)
		rem = rec.remaining()
	var limit: float = e.speed * rec.speed_factor
	if rec.turn_t > 0.0:
		rec.turn_t -= AI_INTERVAL
	var obstacle_bound := false
	var hard := false
	var waiting := false
	if rec.flee:
		limit *= FLEE_MULT
		rec.panic -= AI_INTERVAL
		if rec.panic <= 0.0:
			rec.flee = false
	# junction: turn at a sane speed, brake for the turn ahead of time
	var jv := THRU_SPEED
	if not rec.straight_next:
		jv = TURN_SPEED
	if rec.dead_end:
		# no exit: crawl up to the end of the tarmac and swing round
		limit = min(limit, sqrt(2.0 * PROFILE_ACC * max(rem - 4.0, 0.0)))
		if rem < 5.0 or rec.turn_t > 0.0:
			if rec.turn_t <= 0.0:
				rec.turn_t = 5.0
				rec.turn_around()
			limit = TURN_SPEED * 0.45
	if rec.in_junction:
		limit = min(limit, jv)
	elif rec.has_next:
		var d: float = max(rem - rec.j_s_in, 0.0)
		limit = min(limit, sqrt(jv * jv + 2.0 * PROFILE_ACC * d))
	# signals
	if rec.has_next and not rec.in_junction and not rec.flee:
		var st: int = signal_state(int(rec.j_node), int(rec.edge))
		var stop_at: float = rem - rec.stop_line_dist()
		if st == 2:
			if stop_at > 0.35:
				limit = min(limit, sqrt(2.0 * PROFILE_ACC * stop_at))
				waiting = stop_at < 3.5
			elif v_now < 3.0:
				limit = 0.0
				waiting = true
		elif st == 1:
			var can_stop := stop_at > 0.6 and v_now * v_now < 9.0 * (stop_at - 0.8)
			if can_stop:
				limit = min(limit, sqrt(2.0 * PROFILE_ACC * stop_at))
				waiting = stop_at < 3.5
	# one car at a time through a junction from a different approach: keeps crossing turns
	# from t-boning each other
	if not rec.in_junction and rec.has_next and not rec.flee and rem < rec.j_s_in + 30.0:
		if _junction_busy(rec, rec.j_node):
			var occ: float = rem - rec.stop_line_dist()
			if occ > 0.0:
				limit = min(limit, sqrt(2.0 * PROFILE_ACC * occ))
				waiting = true
	# obstacles
	var free: float = _free_distance(rec, space, v_now)
	if free < 1.0e8:
		var allowed: float = (free - FOLLOW_GAP) / FOLLOW_TIME
		if allowed < limit:
			limit = max(allowed, 0.0)
			obstacle_bound = true
		var stop_d: float = v_now * v_now / (2.0 * HARD_BRAKE_ACC) + 1.5
		if free < stop_d:
			limit = 0.0
			hard = true
			obstacle_bound = true
	if obstacle_bound and v_now < 1.2:
		rec.blocked += AI_INTERVAL
	else:
		rec.blocked = 0.0
	if rec.blocked > HONK_AFTER and rec.honk_cd <= 0.0:
		rec.honk_cd = 5.0
		Sfx.play("horn", v.global_position, -6.0)
	if rec.honk_cd > 0.0:
		rec.honk_cd -= AI_INTERVAL
	if rec.blocked > 20.0 and v.global_position.distance_to(_focus) > BLOCK_DROP_DIST:
		rec.drop = true
	rec.recover_cd = max(rec.recover_cd - AI_INTERVAL, 0.0)
	# jammed against geometry (kerb, wall, missed turn): re-route, then back out of it
	var lat: float = rec.lateral()
	var jam: bool = v_now < 1.2 and rec.throttle > 0.25 and not waiting and not rec.in_junction
	if jam:
		rec.stuck += AI_INTERVAL
	else:
		rec.stuck = 0.0
	if rec.stuck > 1.0 and lat > 4.0 and rec.recover_cd <= 0.0:
		rec.recover_cd = 0.8
		rec.recover()
		limit = 0.0
	elif rec.stuck > 1.5:
		rec.reverse_t = 1.6
		rec.stuck = 0.0
	# pedals
	var err: float = limit - v_now
	var thr := 0.0
	var brk := 0.0
	if limit < 0.35 and v_now < 0.6:
		brk = 1.0
	elif err > 0.0:
		thr = clampf(0.2 + err * 0.45, 0.0, 1.0)
	else:
		brk = clampf(-err * 0.5, 0.0, 1.0)
	if hard:
		thr = 0.0
		brk = 1.0
	if rec.reverse_t > 0.0:
		rec.reverse_t -= AI_INTERVAL
		thr = -0.65
		brk = 0.0
	# steering: pure pursuit on the lane line / junction curve. A tight junction curve needs a
	# look-ahead shorter than its radius or the car cuts the corner.
	var look := clampf(3.6 + 0.55 * v_now, 3.6, 12.0)
	if rec.in_junction:
		look = clampf(2.2 + 0.35 * v_now, 2.2, 4.5)
	var tp: Vector2 = rec.path_point(look)
	var dx: float = tp.x - v.global_position.x
	var dz: float = tp.y - v.global_position.z
	var far := sqrt(dx * dx + dz * dz)
	if far < 1.0:
		far = 1.0
	var f := -v.global_basis.z
	var yaw := atan2(-f.x, -f.z)
	var want := atan2(-dx, -dz)
	var err_a := wrapf(want - yaw, -PI, PI)
	var curv := 2.0 * sin(err_a) / far
	var ang := atan(2.6 * curv)
	var steer := clampf(ang / 0.55, -1.0, 1.0)
	if rec.reverse_t > 0.0:
		steer *= 0.5
	v.throttle_in = thr
	v.brake_in = brk
	v.steer_in = steer
	rec.throttle = thr
	rec.brake = brk
	rec.steer = steer
	rec.target = limit
	rec.at_stop_line = waiting and v_now < 1.5


## True when another car from a different approach is already crossing this junction.
func _junction_busy(rec, node_id: int) -> bool:
	if node_id < 0:
		return false
	for other in _cars:
		if other == rec or other.done:
			continue
		if other.in_junction and other.j_node == node_id and other.edge != rec.edge:
			return true
	return false


## Forward clearance in metres (stopping distance + 6 m box cast, vehicles and characters).
func _free_distance(rec, space: PhysicsDirectSpaceState3D, v_now: float) -> float:
	var v: Vehicle = rec.vehicle
	var length: float = v_now * v_now / (2.0 * HARD_BRAKE_ACC) + 6.0
	var b := v.global_basis.orthonormalized()
	var fwd := -b.z
	var xf := Transform3D(b, v.global_position + fwd * (length * 0.5 + 1.5))
	var q: PhysicsShapeQueryParameters3D = rec.query()
	q.shape = TrafficCarScript.probe_shape(length)
	q.transform = xf
	var hits := space.intersect_shape(q, 6)
	var best := 1.0e9
	var n := hits.size()
	for i in n:
		var c := hits[i].get("collider") as Node
		if c == null or c == v:
			continue
		var c3 := c as Node3D
		if c3 == null:
			continue
		var rel := c3.global_position - v.global_position
		var half := 0.45
		if c.is_in_group("vehicles"):
			half = 2.3
		var along: float = rel.dot(fwd) - half
		if along < best:
			best = along
	return best


# ------------------------------------------------------------------ reactions

func _alert(pos: Vector3, radius: float, _source: Node) -> void:
	if graph == null:
		return
	var r2 := radius * radius
	for i in range(_cars.size() - 1, -1, -1):
		var rec = _cars[i]
		if rec.done:
			continue
		var v: Vehicle = rec.vehicle
		if not is_instance_valid(v):
			continue
		if v.global_position.distance_squared_to(pos) > r2:
			continue
		if _rng.randf() < FLEE_CHANCE:
			rec.flee = true
			rec.panic = FLEE_TIME
			rec.blocked = 0.0
		else:
			_bail(i)


func _bail(i: int) -> void:
	var rec = _cars[i]
	var v: Vehicle = rec.vehicle
	_cars.remove_at(i)
	if not is_instance_valid(v):
		return
	_released[v.get_instance_id()] = true
	driver_bailed.emit(v)
	_drop_driver(rec, v)
	v.ai_controlled = false


# ------------------------------------------------------------------ parking

func _park_tick() -> void:
	if not enabled or graph == null:
		return
	for i in range(_parked.size() - 1, -1, -1):
		var pr: Dictionary = _parked[i]
		var v: Vehicle = pr["v"]
		var gone := not is_instance_valid(v)
		if not gone and v.global_position.distance_to(_focus) > PARK_DROP:
			gone = true
		if gone:
			if is_instance_valid(v):
				v.queue_free()
			_parked_keys.erase(pr["key"])
			_parked.remove_at(i)
	if _parked.size() >= max_parked:
		return
	var f2 := Vector2(_focus.x, _focus.z)
	var cands: Array = []
	for e in graph.edges:
		if not _slots.has(e.id):
			continue
		var a: Vector2 = e.pts[0]
		var b2: Vector2 = e.pts[e.pts.size() - 1]
		var mid: Vector2 = (a + b2) * 0.5
		if f2.distance_to(mid) > PARK_KEEP + e.length * 0.5:
			continue
		var list: PackedVector2Array = _slots[e.id]
		for k in list.size():
			var key := Vector2i(e.id * 2 + int(list[k].y), k)
			if _parked_keys.has(key):
				continue
			var rv := int(list[k].y) == 0
			var p: Vector2 = TM.kerb_point(e, rv, list[k].x)
			var d := f2.distance_to(p)
			if d > PARK_KEEP:
				continue
			cands.append({"key": key, "p": p, "d": d, "y": graph.edge_y(e, list[k].x),
				"yaw": Util.yaw_from_dir(Vector3(TM.dir_of(e, rv).x, 0.0, TM.dir_of(e, rv).y))})
	if cands.is_empty():
		return
	cands.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return x["d"] < y["d"])
	for c in cands:
		if _parked.size() >= max_parked:
			return
		var p: Vector2 = c["p"]
		if not _park_clear(p):
			continue
		var pos := Vector3(p.x, float(c["y"]) + 0.7, p.y)
		var v := _create_car(_pick_id(pos), pos, float(c["yaw"]), false)
		if v == null:
			continue
		_parked.append({"v": v, "key": c["key"]})
		_parked_keys[c["key"]] = true


func _park_clear(p: Vector2) -> bool:
	var lim := PARK_CLEAR * PARK_CLEAR
	for rec in _cars:
		var v: Vehicle = rec.vehicle
		if not is_instance_valid(v):
			continue
		var dx: float = v.global_position.x - p.x
		var dz: float = v.global_position.z - p.y
		if dx * dx + dz * dz < lim:
			return false
	for pr in _parked:
		var pv: Vehicle = pr["v"]
		if not is_instance_valid(pv):
			continue
		var dx2: float = pv.global_position.x - p.x
		var dz2: float = pv.global_position.z - p.y
		if dx2 * dx2 + dz2 * dz2 < lim:
			return false
	for fv in foreign_vehicles:
		if not is_instance_valid(fv):
			continue
		var dx3: float = fv.global_position.x - p.x
		var dz3: float = fv.global_position.z - p.y
		if dx3 * dx3 + dz3 * dz3 < lim:
			return false
	return true


# ------------------------------------------------------------------ helpers

func _focus_pos() -> Vector3:
	var p := Game.player
	if p != null and is_instance_valid(p):
		return p.global_position
	var c := Game.camera
	if c != null and is_instance_valid(c):
		return c.global_position
	return Vector3.ZERO


func _in_view(pos: Vector3) -> bool:
	var c := Game.camera
	if c == null or not is_instance_valid(c):
		return false
	return c.is_position_in_frustum(pos)
