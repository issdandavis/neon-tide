extends Node3D
## Headless acceptance test for the traffic module.
##   timeout 280 godot --headless --path . res://tests/traffic_test.tscn --quit-after 20000
##
## Instances scenes/main.tscn (the whole city in about two seconds), adds a Traffic node, calls
## setup() and parks a plain Node3D in the middle of Centro as Game.player. It then simulates 90 s
## of game time at Engine.time_scale 3 and prints one PASS / FAIL line per check:
##   1 cars spawn up to max_cars and keep moving
##   2 no car leaves its lane corridor for more than 3 s
##   3 cars queue at red stop lines and never drive through a red light faster than 3 m/s
##   4 no two cars overlap at the end
##   5 the population stays stable through despawn and respawn
##   6 kerbside parked cars exist and stay put
##   7 a gunshot makes nearby drivers floor it or bail out
##   8 signal_state agrees with the 26 s cycle, degree-2 nodes are never signalised
##   9 average physics time per frame
## plus a smoke test of spawn_vehicle / release / nearest_vehicle.

const TrafficScript := preload("res://scripts/traffic/traffic.gd")

const RUN_SECONDS := 90.0
const SAMPLE_DT := 0.1
const FOCUS := Vector3(-500.0, 2.0, -530.0)     # a signalised Centro junction
const GUN_AT := 60.0
const GUN_WINDOW := 5.0
const API_AT := 3.0
const LANE_W := 3.2

var main: Node
var traffic
var graph: RoadGraph
var focus: Node3D

var _sim := 0.0
var _next_sample := 0.0
var _report_at := 15.0
var _done := false
var _fails := 0

# 1: cars and motion
var _speed_sum := 0.0
var _speed_n := 0
var _max_cars_seen := 0

# 2: lane corridor
var _outside := {}
var _max_outside := 0.0
var _worst_lat := 0.0

# 3: stop lines and red-light running
var _stopped_red := {}
var _prev_in := {}
var _prev_speed := {}
var _prev_node := {}
var _prev_rem := {}
var _approach_red := {}
var _red_worst := 0.0
var _red_count := 0

# 5: population
var _seen := {}
var _spawns := 0
var _despawns := 0
var _counts: Array[int] = []
var _count_t := 0.0

# 6: parked cars
var _park_snap := {}
var _park_ok := false

# 7: gunshot
var _gun_done := false
var _gun_eval := false
var _gun_t := 0.0
var _gun_target := 0
var _gun_vehicle: Vehicle = null
var _gun_speed0 := 0.0
var _gun_best := 0.0
var _gun_fled := 0
var _gun_bails := 0
var _gun_ok := false
var _gun_text := ""

# 8: signals
var _sig_node := -1
var _sig_edges: Array[int] = []
var _sig_prev := {}
var _sig_timer := {}
var _sig_durs := {}
var _non_red_min := -1
var _non_red_max := -1

# 9: physics cost
var _phys_sum := 0.0
var _phys_n := 0

# API smoke test
var _api_done := false
var _api_ok := false
var _api_text := ""


func _ready() -> void:
	main = $World
	var lay: CityLayout = main.get("layout")
	graph = lay.graph
	focus = Node3D.new()
	focus.name = "Focus"
	add_child(focus)
	focus.global_position = FOCUS
	Game.player = focus
	traffic = TrafficScript.new()
	traffic.name = "Traffic"
	add_child(traffic)
	traffic.setup(main)
	traffic.driver_bailed.connect(_on_driver_bailed)
	_pick_signal_node()
	Engine.physics_ticks_per_second = 60
	Engine.time_scale = 3.0
	Engine.max_fps = 0
	print("TRAFFIC TEST START  edges=%d nodes=%d max_cars=%d focus=%s signal_node=%d" % [
		graph.edges.size(), graph.nodes.size(), int(traffic.max_cars), str(FOCUS), _sig_node])


func _on_driver_bailed(_v: Node) -> void:
	_gun_bails += 1


# ---------------------------------------------------------------- harness

func _physics_process(delta: float) -> void:
	if _done:
		return
	_sim += delta
	_phys_sum += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
	_phys_n += 1
	if not _api_done and _sim >= API_AT:
		_api_done = true
		_api_check()
	while _sim >= _next_sample:
		_next_sample += SAMPLE_DT
		_sample()
	if _sim >= _report_at:
		_report_at += 15.0
		_print_status()
	if _sim >= RUN_SECONDS:
		_done = true
		_evaluate()


func _pick_signal_node() -> void:
	var best := 1.0e18
	var f := Vector2(FOCUS.x, FOCUS.z)
	for nd in graph.nodes:
		if not nd.signalized or nd.edges.size() != 4:
			continue
		var d: float = (nd.pos as Vector2).distance_squared_to(f)
		if d < best:
			best = d
			_sig_node = nd.id
			_sig_edges = []
			for eid: int in nd.edges:
				_sig_edges.append(eid)


## Every public entry point the other modules use, in one frame (nothing is simulated in between).
func _api_check() -> void:
	var before: int = traffic.active_count()
	var e = graph.nearest_edge(Vector2(FOCUS.x, FOCUS.z))
	var mid: Vector2 = (e.pts[0] + e.pts[e.pts.size() - 1]) * 0.5
	var pos := Vector3(mid.x, graph.edge_y(e, 0.0) + 0.7, mid.y)
	var yaw := Util.yaw_from_dir(Vector3(e.dir.x, 0.0, e.dir.y))
	var v: Vehicle = traffic.spawn_vehicle("taxi", pos, yaw, true)
	var spawned: bool = v != null and v.driver != null and traffic.active_count() == before + 1
	var near: Vehicle = traffic.nearest_vehicle(pos, 6.0)
	var found: bool = near == v
	traffic.release(v)
	var released: bool = traffic.active_count() == before and v.driver == null
	var empty: Vehicle = traffic.spawn_vehicle("sedan", pos, yaw, false)
	var parked: bool = empty != null and empty.driver == null and traffic.active_count() == before
	if empty != null:
		empty.queue_free()
	if v != null:
		v.queue_free()
	_api_ok = spawned and found and released and parked
	_api_text = "spawn_vehicle=%s nearest_vehicle=%s release=%s no-driver=%s" % [
		str(spawned), str(found), str(released), str(parked)]


# ---------------------------------------------------------------- sampling

func _sample() -> void:
	var states: Array = traffic.car_states()
	var ids := {}
	var sum := 0.0
	var n := 0
	for st in states:
		if st["done"]:
			continue
		var v: Vehicle = st["vehicle"]
		if not is_instance_valid(v):
			continue
		var id := v.get_instance_id()
		ids[id] = true
		if not _seen.has(id):
			_spawns += 1
		var sp: float = st["speed"]
		sum += sp
		n += 1
		_sample_corridor(st, id)
		_sample_signal(st, id, sp)
		if _gun_done and id == _gun_target:
			_gun_best = max(_gun_best, sp)
			if st["flee"]:
				_gun_fled = 1
	for id in _seen:
		if not ids.has(id):
			_despawns += 1
	_seen = ids
	_max_cars_seen = max(_max_cars_seen, n)
	_speed_sum += sum / float(maxi(n, 1))
	_speed_n += 1
	_count_t += SAMPLE_DT
	if _count_t >= 0.5 and _sim > 12.0:
		_count_t = 0.0
		_counts.append(n)
	_sample_signals()
	if not _gun_done and _sim >= GUN_AT:
		_fire_gunshot()
	if _gun_done and not _gun_eval and _sim >= _gun_t + GUN_WINDOW:
		_gun_eval = true
		_eval_gun()
	if not _park_ok and _sim >= 20.0:
		_park_ok = true
		for pv in traffic.parked_vehicles():
			var p: Vehicle = pv
			_park_snap[p.get_instance_id()] = p.global_position


## Distance of a car from its own lane corridor, recomputed from the graph by the test.
func _corridor_lat(st: Dictionary) -> float:
	var v: Vehicle = st["vehicle"]
	var p := Vector2(v.global_position.x, v.global_position.z)
	if st["in_junction"]:
		var node: int = int(st["node"])
		if node < 0:
			return 0.0
		var nd = graph.nodes[node]
		var np: Vector2 = nd.pos
		var span := 13.0
		for sv: float in nd.starts:
			span = max(span, sv + 3.0)
		return max(p.distance_to(np) - span, 0.0)
	var e = graph.edges[int(st["edge"])]
	var dir: Vector2 = -e.dir if bool(st["rev"]) else e.dir
	var nrm := RoadGraph.perp(dir)
	var base: Vector2 = e.pts[0] + nrm * (float(e.median) + LANE_W * (float(st["lane"]) + 0.5))
	return absf((p - base).dot(nrm))


func _sample_corridor(st: Dictionary, id: int) -> void:
	var lat := _corridor_lat(st)
	_worst_lat = max(_worst_lat, lat)
	if lat > 5.0:
		var t: float = float(_outside.get(id, 0.0)) + SAMPLE_DT
		_outside[id] = t
		_max_outside = max(_max_outside, t)
	else:
		_outside[id] = 0.0


func _sample_signal(st: Dictionary, id: int, sp: float) -> void:
	var in_j: bool = st["in_junction"]
	var was: bool = _prev_in.get(id, false)
	var node: int = int(st["node"])
	var edge: int = int(st["edge"])
	var rem: float = st["remaining"]
	# a car that drove over the stop line into the junction while the light was already red
	if in_j and not was and not st["flee"] and _sim < GUN_AT:
		var state: int = traffic.signal_state(node, edge)
		if state == 2 and bool(_approach_red.get(id, false)) and float(_prev_speed.get(id, 0.0)) > 2.5:
			var k: int = graph.nodes[node].edges.find(edge)
			var line := 0.0
			if k >= 0:
				line = float(graph.nodes[node].starts[k]) + 1.5
			var was_outside: bool = int(_prev_node.get(id, -1)) == node and float(_prev_rem.get(id, 1.0e9)) > line
			if was_outside:
				_red_count += 1
				_red_worst = max(_red_worst, sp)
	_prev_in[id] = in_j
	_prev_speed[id] = sp
	_prev_node[id] = node
	_prev_rem[id] = rem
	if in_j or edge < 0 or node < 0 or rem > 34.0:
		_approach_red[id] = false
		return
	_approach_red[id] = traffic.signal_state(node, edge) == 2
	if sp >= 1.5:
		return
	# stopped on the stop line of a red light
	var nd = graph.nodes[node]
	var ki: int = nd.edges.find(edge)
	if ki < 0:
		return
	var line_d: float = float(nd.starts[ki]) + 1.5
	if rem <= line_d + 4.0 and traffic.signal_state(node, edge) == 2:
		_stopped_red[id] = true


func _sample_signals() -> void:
	if _sig_node < 0:
		return
	var non_red := 0
	for eid in _sig_edges:
		var s: int = traffic.signal_state(_sig_node, eid)
		if s != 2:
			non_red += 1
		if _sim < 6.0:
			_sig_prev[eid] = s
			_sig_timer[eid] = 0.0
			continue
		if not _sig_prev.has(eid):
			_sig_prev[eid] = s
			_sig_timer[eid] = 0.0
			continue
		var prev: int = _sig_prev[eid]
		_sig_timer[eid] = float(_sig_timer[eid]) + SAMPLE_DT
		if s != prev:
			var key := "%d:%d" % [eid, prev]
			var arr: Array = _sig_durs.get(key, [])
			arr.append(float(_sig_timer[eid]))
			_sig_durs[key] = arr
			_sig_prev[eid] = s
			_sig_timer[eid] = 0.0
	if _non_red_min < 0 or non_red < _non_red_min:
		_non_red_min = non_red
	_non_red_max = max(_non_red_max, non_red)


# ---------------------------------------------------------------- gunshot

func _fire_gunshot() -> void:
	_gun_done = true
	_gun_t = _sim
	var best := 1.0e18
	var states: Array = traffic.car_states()
	for st in states:
		if st["done"]:
			continue
		var v: Vehicle = st["vehicle"]
		if not is_instance_valid(v) or v.get_speed() < 3.0:
			continue
		var d: float = v.global_position.distance_squared_to(FOCUS)
		if d < best:
			best = d
			_gun_target = v.get_instance_id()
			_gun_vehicle = v
			_gun_speed0 = v.get_speed()
			traffic.on_gunshot(v.global_position, null)
	print("GUNSHOT at t=%.1f on vehicle %d moving %.1f m/s" % [_sim, _gun_target, _gun_speed0])


func _eval_gun() -> void:
	var gone := not _seen.has(_gun_target)
	var bailed := gone and is_instance_valid(_gun_vehicle) and _gun_vehicle.driver == null
	if bailed and _gun_bails <= 0:
		_gun_ok = false
		_gun_text = "bailed but driver_bailed was never emitted"
		return
	_gun_ok = gone or _gun_best > _gun_speed0 + 1.0 or _gun_fled > 0
	_gun_text = "target %d %.1f -> %.1f m/s, fled=%s, gone=%s, bailed=%s, driver_bailed x%d" % [
		_gun_target, _gun_speed0, _gun_best, str(_gun_fled > 0), str(gone), str(bailed), _gun_bails]


func _print_status() -> void:
	var mean := 0.0
	if _speed_n > 0:
		mean = _speed_sum / float(_speed_n)
	print("t=%5.1f cars=%2d parked=%2d mean=%.1f m/s stopped_at_red=%d red_crossings=%d spawns=%d despawns=%d" % [
		_sim, traffic.active_count(), traffic.parked_count(), mean, _stopped_red.size(), _red_count,
		_spawns, _despawns])


# ---------------------------------------------------------------- evaluation

func _evaluate() -> void:
	print("TRAFFIC TEST DONE at %.1f s of game time" % _sim)
	Engine.time_scale = 1.0
	var mean_speed := 0.0
	if _speed_n > 0:
		mean_speed = _speed_sum / float(_speed_n)

	_check(_max_cars_seen >= int(traffic.max_cars) and mean_speed > 4.0,
		"1 cars spawn up to max_cars and keep moving: %d / %d cars, mean speed %.2f m/s" % [
			_max_cars_seen, int(traffic.max_cars), mean_speed])

	_check(_max_outside <= 3.0,
		"2 lane corridor: worst lateral %.2f m, longest time >5 m out %.2f s" % [
			_worst_lat, _max_outside])

	_check(_stopped_red.size() >= 3 and _red_worst < 3.0,
		"3 stop lines: %d distinct cars queued on red, %d red-light crossings, worst %.2f m/s" % [
			_stopped_red.size(), _red_count, _red_worst])

	var overlaps := _count_overlaps()
	_check(overlaps == 0, "4 no overlapping cars at the end (%d overlaps)" % overlaps)

	_check(_population_ok(), "5 population stable: %d spawns, %d despawns, min/mean/max %d/%d/%d" % [
		_spawns, _despawns, _count_min(), _count_mean(), _count_max()])

	var drifted := _park_drift()
	_check(_park_snap.size() >= 4 and traffic.parked_count() >= 4 and drifted < 1.0,
		"6 parked cars: %d at t=20, %d now, worst drift %.2f m" % [
			_park_snap.size(), traffic.parked_count(), drifted])

	_check(_gun_ok, "7 gunshot panic: " + _gun_text)

	_check(_signal_ok(), "8 signal cycle: served %d..%d at a time, %s; degree-2 nodes all green" % [
		_non_red_min, _non_red_max, _signal_text()])

	var ms := 0.0
	if _phys_n > 0:
		ms = _phys_sum / float(_phys_n) * 1000.0
	_check(ms > 0.0 and ms < 16.0, "9 physics time: %.2f ms per frame (%d frames)" % [ms, _phys_n])

	_check(_api_ok, "API spawn_vehicle / release / nearest_vehicle: " + _api_text)

	if _fails == 0:
		print("TRAFFIC TEST OK")
		get_tree().quit(0)
	else:
		print("TRAFFIC TEST FAILED (%d checks)" % _fails)
		get_tree().quit(1)


func _check(ok: bool, text: String) -> void:
	if ok:
		print("PASS ", text)
	else:
		_fails += 1
		print("FAIL ", text)


func _count_min() -> int:
	var m := 1 << 30
	for c in _counts:
		m = mini(m, c)
	return m


func _count_max() -> int:
	var m := 0
	for c in _counts:
		m = maxi(m, c)
	return m


func _count_mean() -> int:
	if _counts.is_empty():
		return 0
	var total := 0
	for c in _counts:
		total += c
	return int(round(float(total) / float(_counts.size())))


func _population_ok() -> bool:
	if _spawns < 5 or _despawns < 1 or _counts.is_empty():
		return false
	if _count_min() < int(traffic.max_cars) - 6:      # a gunshot can empty a few cars at once
		return false
	if _count_max() > int(traffic.max_cars):
		return false
	var tail := _counts.slice(_counts.size() * 2 / 3)
	for c in tail:
		if c < int(traffic.max_cars) - 3:
			return false
	return true


func _park_drift() -> float:
	var worst := 0.0
	for pv in traffic.parked_vehicles():
		var p: Vehicle = pv
		var id := p.get_instance_id()
		if not _park_snap.has(id):
			continue
		worst = max(worst, p.global_position.distance_to(_park_snap[id]))
	return worst


func _signal_ok() -> bool:
	if _non_red_min != 2 or _non_red_max != 2:
		return false
	for eid in _sig_edges:
		var g: Array = _sig_durs.get("%d:0" % eid, [])
		var y: Array = _sig_durs.get("%d:1" % eid, [])
		if g.is_empty() or y.is_empty():
			return false
		for d in g:
			if float(d) < 8.5 or float(d) > 11.5:
				return false
		for d in y:
			if float(d) < 1.8 or float(d) > 4.2:
				return false
	# degree-2 nodes never carry a signal
	for nd in graph.nodes:
		if nd.signalized:
			continue
		for eid: int in nd.edges:
			if traffic.signal_state(nd.id, eid) != 0:
				return false
	return true


func _signal_text() -> String:
	var parts: Array[String] = []
	for eid in _sig_edges:
		parts.append("e%d %s/%s" % [eid, _fmt(_sig_durs.get("%d:0" % eid, [])),
			_fmt(_sig_durs.get("%d:1" % eid, []))])
	return "node %d green/yellow %s" % [_sig_node, ", ".join(parts)]


func _fmt(a: Array) -> String:
	if a.is_empty():
		return "[]"
	var s := "["
	for i in a.size():
		s += "%.1f" % float(a[i])
		if i < a.size() - 1:
			s += " "
	return s + "]"


## Oriented box overlap between every pair of vehicles, using each car's own hit box.
func _count_overlaps() -> int:
	var boxes: Array = []
	for n in get_tree().get_nodes_in_group("vehicles"):
		var v := n as Vehicle
		if v == null or not is_instance_valid(v) or not v.is_alive():
			continue
		var box: BoxShape3D = v._hit_box
		if box == null:
			continue
		var xf: Transform3D = v.global_transform * v._hit_xform
		var ax := xf.basis.x.normalized()
		var az := xf.basis.z.normalized()
		boxes.append({
			"c": Vector2(xf.origin.x, xf.origin.z), "p": xf.origin,
			"ax": Vector2(ax.x, ax.z), "az": Vector2(az.x, az.z),
			"hx": box.size.x * 0.5 - 0.16, "hz": box.size.z * 0.5 - 0.16,
		})
	var hits := 0
	for i in boxes.size():
		for j in range(i + 1, boxes.size()):
			var a: Dictionary = boxes[i]
			var b: Dictionary = boxes[j]
			if (a["p"] as Vector3).distance_to(b["p"]) > 14.0:
				continue
			var pen := _penetration(a, b)
			if pen > 0.3:
				hits += 1
				print("  overlap %.2f m: %s and %s" % [pen, str(a["p"]), str(b["p"])])
	return hits


func _penetration(a: Dictionary, b: Dictionary) -> float:
	var best := 1.0e9
	var axes: Array[Vector2] = [a["ax"], a["az"], b["ax"], b["az"]]
	for axis: Vector2 in axes:
		var aa: Vector2 = a["ax"]
		var ab: Vector2 = a["az"]
		var ba: Vector2 = b["ax"]
		var bb: Vector2 = b["az"]
		var ca: Vector2 = a["c"]
		var cb: Vector2 = b["c"]
		var ra: float = float(a["hx"]) * absf(aa.dot(axis)) + float(a["hz"]) * absf(ab.dot(axis))
		var rb: float = float(b["hx"]) * absf(ba.dot(axis)) + float(b["hz"]) * absf(bb.dot(axis))
		best = min(best, ra + rb - absf((cb - ca).dot(axis)))
	return best
