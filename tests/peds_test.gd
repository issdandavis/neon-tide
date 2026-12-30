extends Node3D
## Headless acceptance test for the pedestrian system (scripts/peds/).
##   timeout 280 godot --headless --path . res://tests/peds_test.tscn --quit-after 60000
##
## Instances scenes/main.tscn as $World (gameplay is off inside a test scene), puts a real Player on
## a Centro sidewalk, adds a Traffic node and a Peds node and runs the ten checks of the module
## contract at Engine.time_scale 3:
##   1 after 25 s: at least 20 living pedestrians within 130 m, all on walkable ground
##   2 over 20 s: every walker moved more than 4 m, nobody stuck for 6 s
##   3 over 60 s: at least three different idle gestures
##   4 gunshot: 60 % flee / cower / hands up after 2 s, no corpse and +8 m after 20 s
##   5 gun pointed: hands up within 1.5 s, runs when the aim goes away
##   6 a pedestrian killed by the player emits ped_died(ped, player) and is freed
##   7 a car at 12 m/s damages a pedestrian (crash) on a stretch of sidewalk verified free of props
##   8 every AI traffic car has a seated driver; a carjacked driver steps out and runs; a freed
##     car does not leave its driver behind
##   9 an armed aggressive pedestrian hurt by the player shoots back
##  10 manager script time under 1.5 ms per frame with 36 pedestrians, physics frame under 16 ms
##  11 nobody walking along a sidewalk is hit by a vehicle or found past the kerb line
##  12 a body freed from outside Peds leaves no stale record behind, and the manager still counts
##     its pedestrians right
##  13 a body handed to the manager twice is one pedestrian
##  14 a body already dead when it is adopted comes in as a corpse and leaves on the dead path

const PedsScript := preload("res://scripts/peds/peds.gd")
const TrafficScript := preload("res://scripts/traffic/traffic.gd")
const Routes := preload("res://scripts/peds/ped_routes.gd")

const START_HINT := Vector3(-611.0, 2.2, -330.0)   # a Centro sidewalk
const GUNSHOT_AT := 60.0
const WALK_WINDOW := 20.0
const WALK_STILL_MAX := 10.0                # seconds of the window a walker may stand still
const PERF_FRAMES := 320                    # physics frames sampled by check 10
const CRASH_SPEED := 12.0                   # m/s the car of check 7 is driven at
const CRASH_GAP := 24.0                     # metres between that car and the pedestrian it hits
const CRASH_CLEAR := 10.0                   # metres of the crash run kept free of other people
const KERB_TOL := 0.3                       # metres a sidewalk walker may stand past the kerb line
const IDLE_GESTURES: Array[String] = ["phone", "crossed", "wave", "point", "dance", "talk"]

var main: Node
var peds
var traffic
var player: Player
var graph: RoadGraph
var layout: CityLayout
var rng := RandomNumberGenerator.new()

var _fails := 0
var _sim := 0.0
var _sample_t := 0.0
var _junction_r := PackedFloat32Array()

# check 1
var _near20 := 0
var _walk_ok := true
var _walk_worst := 0.0
var _walk_text := ""

# check 2
var _walk_ids := {}
var _walk_best := {}         # instance id -> furthest it ever got from its start
var _walk_still := {}        # instance id -> seconds it stood still in the window
var _moved := 0
var _walk_n := 0
var _moved_text := ""
var _track := {}
var _max_stuck := 0.0
var _stuck_text := ""

# check 3
var _gestures := {}

# check 4
var _shot_at := Vector3.ZERO
var _shot_ids := {}
var _shot_dist0 := {}
var _shot_done := false
var _shot_flee := -1.0
var _shot_dead := -1
var _shot_killed := {}
var _shot_growth := -1.0
var _shot_text := ""

# check 5
var _aim_ped: Character
var _aim_hold := false
var _aim_seen := false
var _aim_t := 0.0
var _aim_ran := false
var _aim_text := ""

# check 6
var _kill_ped: Character
var _kill_signal := false
var _kill_killer: Node
var _kill_freed := false
var _kill_text := ""

# check 7
var _crash_ped: Character
var _crash_hp := 100.0
var _crash_hp_end := 100.0
var _crash_seen := false
var _crash_text := ""

# check 8
var _drv_cars := 0
var _drv_seated := 0
var _bail_ok := false
var _bail_signal := false
var _bail_ran := false
var _orphan_ok := false
var _drv_text := ""

# check 9
var _armed_ped: Character
var _hp0 := 100.0
var _hp_min := 100.0
var _shot_back := false

# check 10
var _phys_sum := 0.0
var _phys_n := 0
var _perf_live := false
var _perf_sum := 0.0
var _perf_n := 0
var _perf_ms := 0.0
var _mgr_ms := 0.0
var _perf_live_min := 0

# check 11
var _side_ids := {}          # instance id -> true, every sidewalk walker surveyed
var _side_n := 0             # samples taken
var _bad_hit := 0            # sidewalk walkers hit by a vehicle
var _bad_off := 0            # samples of a sidewalk walker inside the carriageway
var _worst_off := 0.0        # metres past the kerb of the worst of them
var _bad_notes: Array[String] = []
var _staged_ids := {}        # peds the test itself put down for a staged scenario

# check 12
var _stale_ok := false
var _stale_text := ""

# check 13
var _twice_ok := false
var _twice_text := ""

# check 14
var _corpse_ok := false
var _corpse_text := ""


func _ready() -> void:
	main = $World
	rng.randomize()
	layout = main.get("layout") as CityLayout
	graph = layout.graph
	Engine.physics_ticks_per_second = 60
	Engine.max_fps = 0
	Engine.time_scale = 3.0
	_cache_junctions()
	var spot := _sidewalk_spot(START_HINT, 0.0)
	player = Player.new()
	player.name = "Player"
	player.configure(CharLook.random(rng))
	add_child(player)
	player.teleport(spot["pos"], spot["yaw"])
	player.rig.yaw = spot["yaw"]
	player.controls_enabled = false
	peds = PedsScript.new()
	peds.name = "Peds"
	add_child(peds)
	peds.setup(main)
	peds.ped_died.connect(_on_ped_died)
	peds.ped_attacked.connect(_on_ped_attacked)
	peds.driver_bailed.connect(_on_driver_bailed)
	traffic = TrafficScript.new()
	traffic.name = "Traffic"
	add_child(traffic)
	traffic.setup(main)
	traffic.driver_factory = peds.driver_factory
	print("PEDS TEST START  player=%s edges=%d nodes=%d max_peds=%d" % [
		str(spot["pos"]), graph.edges.size(), graph.nodes.size(), int(peds.max_peds)])
	await _run()


# ---------------------------------------------------------------- harness

func _physics_process(delta: float) -> void:
	if player == null or not is_instance_valid(player):
		return
	_sim += delta
	_phys_sum += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
	_phys_n += 1
	if _aim_hold and _aim_ped != null and is_instance_valid(_aim_ped):
		_track_aim()
	_sample_t += delta
	if _sample_t >= 0.1:
		_track_stuck(_sample_t)
		_track_sidewalk()
		_track_gestures()
		_sample_t = 0.0
	if _armed_ped != null and is_instance_valid(_armed_ped):
		_hp_min = minf(_hp_min, player.health)
	if _perf_live:
		_perf_sum += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
		_perf_n += 1
		_perf_live_min = mini(_perf_live_min, peds.count())


func _sample() -> void:
	if _sim >= 25.0 and _sim <= 25.2 and _near20 == 0:
		_sample_check1()
		_sample_walkers()


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _focus() -> Vector3:
	if player.current_vehicle != null and is_instance_valid(player.current_vehicle):
		return player.current_vehicle.global_position
	return player.global_position


## Put the player back on his feet at full health (a check must never start on a corpse).
func _restore_player() -> void:
	if player == null or not is_instance_valid(player):
		return
	if player.current_vehicle != null and is_instance_valid(player.current_vehicle):
		player.exit_vehicle()
	player.respawn(player.global_position, player.facing)
	player.health = player.max_health
	player.armor = 0.0
	player.aiming = false


func _ground(pos: Vector3) -> Vector3:
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.from = pos + Vector3.UP * 40.0
	q.to = pos - Vector3.UP * 40.0
	q.collision_mask = Game.LAYER_WORLD
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return pos
	return (hit["position"] as Vector3) + Vector3.UP * 0.05


## A sidewalk point near a hint, `along` metres down the edge from the nearest point to the hint.
func _sidewalk_spot(hint: Vector3, along: float) -> Dictionary:
	var e := Routes.nearest_edge(graph, hint)
	var p := Vector2(hint.x, hint.z)
	var trim := Routes.trim_of(e)
	var s: float = clampf(Routes.project_s(e, p), trim, e.length - trim)
	s = clampf(s + along, trim, e.length - trim)
	var side := Routes.side_of(graph, e, hint)
	var pos := Routes.sidewalk_point(graph, e, s, side, 0.0)
	var d := e.dir
	if along < 0.0:
		d = -d
	return {"pos": Vector3(pos.x, pos.y + 0.1, pos.z), "yaw": Util.yaw_from_dir(Vector3(d.x, 0.0, d.y)),
		"edge": e, "s": s, "side": side}


func _cache_junctions() -> void:
	_junction_r.resize(graph.nodes.size())
	for nd: RoadGraph.Junction in graph.nodes:
		var r := 0.0
		for k in nd.edges.size():
			var e: RoadGraph.Edge = graph.edges[nd.edges[k]]
			r = maxf(r, nd.starts[k] + Routes.trim_of(e) + e.half + e.sidewalk)
		_junction_r[nd.id] = r


## Lateral distance of a point from the nearest road centre line, minus half + sidewalk.
func _walk_margin(p: Vector3) -> float:
	var q := Vector2(p.x, p.z)
	var best := 1.0e9
	for e: RoadGraph.Edge in graph.edges:
		var s: float = clampf(Routes.project_s(e, q), 0.0, e.length)
		var c: Vector2 = graph.edge_point(e, s)
		best = minf(best, c.distance_to(q) - (e.half + e.sidewalk))
	return best


func _in_junction(p: Vector3) -> bool:
	var q := Vector2(p.x, p.z)
	for nd: RoadGraph.Junction in graph.nodes:
		if q.distance_to(nd.pos) <= _junction_r[nd.id] + 1.5:
			return true
	return false


# ---------------------------------------------------------------- sampling helpers

func _sample_check1() -> void:
	var focus := _focus()
	_near20 = 0
	_walk_worst = -1.0e9
	for n: Node in get_tree().get_nodes_in_group("peds"):
		var c := n as Character
		if c == null or not is_instance_valid(c) or not c.is_alive() or c.seated_in != null:
			continue
		if c.global_position.distance_to(focus) > 130.0:
			continue
		_near20 += 1
		var margin := _walk_margin(c.global_position)
		if margin > _walk_worst:
			_walk_worst = margin
		if margin > 1.5 and not _in_junction(c.global_position):
			_walk_ok = false
			if _walk_text.length() < 120:
				_walk_text += "%s margin %.1f  " % [str(c.global_position), margin]
	_walk_text = "worst margin %.2f m" % _walk_worst + ("" if _walk_ok else "  " + _walk_text)


func _sample_walkers() -> void:
	for n: Node in get_tree().get_nodes_in_group("peds"):
		var c := n as Character
		if c == null or not is_instance_valid(c) or not c.is_alive():
			continue
		if c.wish_speed > 0.2:
			_walk_ids[c.get_instance_id()] = c.global_position
			_walk_best[c.get_instance_id()] = 0.0
			_walk_still[c.get_instance_id()] = 0.0
		_track[c.get_instance_id()] = {"anchor": c.global_position, "t": 0.0, "worst": 0.0}


func _track_stuck(delta: float) -> void:
	for key: int in _track.keys():
		var c := instance_from_id(key) as Character
		var st: Dictionary = _track[key]
		if c == null or not is_instance_valid(c) or not c.is_alive():
			continue
		var p := c.global_position
		if c.wish_speed > 0.2:
			var anchor: Vector3 = st["anchor"]
			if anchor.distance_to(p) > 0.5:
				st["anchor"] = p
				st["t"] = 0.0
			else:
				st["t"] = float(st["t"]) + delta
		else:
			st["anchor"] = p
			st["t"] = 0.0
		var t: float = st["t"]
		if t > _max_stuck:
			_max_stuck = t
			_stuck_text = "%s still at %s (%s, sim %.1f, wish %.2f)" % [str(c.name), str(p), peds.state_of(c), _sim, c.wish_speed]
		if _walk_best.has(key):
			# how far it ever got from where it stood at the start, and how long it stood still
			var start: Vector3 = _walk_ids[key]
			_walk_best[key] = maxf(float(_walk_best[key]), p.distance_to(start))
			if c.wish_speed <= 0.2:
				_walk_still[key] = float(_walk_still[key]) + delta


func _track_aim() -> void:
	var eye: Vector3 = player.get_aim_origin()
	var chest: Vector3 = _aim_ped.get_aim_origin()
	player.aiming = true
	player.aim_dir = (chest - eye).normalized()


## Check 3: the gestures in use, ten times a second until the gunshot ends the everyday life.
func _track_gestures() -> void:
	if _sim > GUNSHOT_AT + 1.0:
		return
	for node: Node in get_tree().get_nodes_in_group("peds"):
		var c := node as Character
		if c == null or not is_instance_valid(c) or c.anim == null:
			continue
		var g: String = c.anim.gesture
		if g != "" and IDLE_GESTURES.has(g):
			_gestures[g] = true


## Check 11, sampled ten times a second for the whole run: somebody who walks along a sidewalk
## (not crossing a junction, not fleeing or fighting) stays behind the kerb line of its edge. The
## offset and the kerb distance come from Peds, which knows which edge and side the body walks.
func _track_sidewalk() -> void:
	for node: Node in get_tree().get_nodes_in_group("peds"):
		var c := node as Character
		if c == null or not is_instance_valid(c) or not c.is_alive() or c.seated_in != null:
			continue
		if _staged_ids.has(c.get_instance_id()) or _in_junction(c.global_position):
			continue
		if not _is_sidewalk_walker(c):
			continue
		_side_n += 1
		_side_ids[c.get_instance_id()] = true
		var info: Dictionary = peds.route_info(c)
		var over: float = -float(info["off"])   # negative offset = inside the carriageway
		if over > KERB_TOL:
			_bad_off += 1
			_worst_off = maxf(_worst_off, over)
			_note_bad("on the road", c)


## True when Peds says this body walks along the sidewalk of an edge: not on the straight line
## between two edges across a junction, and not in one of the states that run across a road.
func _is_sidewalk_walker(ch: Character) -> bool:
	if ch == null or not is_instance_valid(ch) or not ch.is_alive():
		return false
	var info: Dictionary = peds.route_info(ch)
	if info.is_empty() or bool(info["crossing"]) or bool(info["returning"]):
		return false
	var st := str(info["state"])
	return st != "flee" and st != "fight" and st != "down"


func _note_bad(what: String, ch: Character) -> void:
	if _bad_notes.size() >= 4:
		return
	var info: Dictionary = peds.route_info(ch)
	_bad_notes.append("%s at %s edge %d side %d off %.2f sidewalk %.2f (%s, sim %.0f)" % [
		what, str(ch.global_position), int(info.get("edge", -1)), int(info.get("side", 0)),
		float(info.get("off", 0.0)), float(info.get("sidewalk", 0.0)), str(info.get("state", "?")), _sim])


## A ped the test puts down for a staged scenario is not part of the crowd: check 11 leaves it out.
func _staged(ch: Character) -> Character:
	if ch != null and is_instance_valid(ch):
		_staged_ids[ch.get_instance_id()] = true
	return ch


## Steering input (-1..1, positive steers left) that points a car at a world position.
func _steer_to(car: Vehicle, target: Vector3) -> float:
	var fwd := -car.global_basis.z
	var to := target - car.global_position
	fwd.y = 0.0
	to.y = 0.0
	if fwd.length_squared() < 0.01 or to.length_squared() < 0.01:
		return 0.0
	return clampf(fwd.normalized().signed_angle_to(to.normalized(), Vector3.UP) * 2.5, -1.0, 1.0)


## Distance from a point to a segment, in the ground plane.
func _seg_dist(a: Vector3, b: Vector3, p: Vector3) -> float:
	var ab := Vector3(b.x - a.x, 0.0, b.z - a.z)
	var ap := Vector3(p.x - a.x, 0.0, p.z - a.z)
	var l2 := ab.length_squared()
	if l2 < 1.0e-4:
		return ap.length()
	var t: float = clampf(ap.dot(ab) / l2, 0.0, 1.0)
	return (ap - ab * t).length()


## True when the centre line of an edge stays within 0.4 m of its own chord: the crash run of
## check 7 is a straight line, and the band of a curving street would leave it.
func _straight(e: RoadGraph.Edge) -> bool:
	var a: Vector2 = graph.edge_point(e, 0.0)
	var b: Vector2 = graph.edge_point(e, e.length)
	var ab := b - a
	var l2 := ab.length_squared()
	if l2 < 1.0:
		return false
	for i in range(1, e.pts.size() - 1):
		var q: Vector2 = e.pts[i]
		var t: float = clampf((q - a).dot(ab) / l2, 0.0, 1.0)
		if (a + ab * t).distance_to(q) > 0.4:
			return false
	return true


## True when a car-shaped box can slide along the straight line from `a` to `b` without touching a
## body of LAYER_WORLD, LAYER_PROP or LAYER_VEHICLE, at bumper (0.45 m) and bonnet (0.9 m) height.
func _run_clear(a: Vector3, b: Vector3) -> bool:
	var space := get_world_3d().direct_space_state
	var run := b - a
	run.y = 0.0
	if run.length_squared() < 1.0:
		return false
	run = run.normalized()
	var box := BoxShape3D.new()
	box.size = Vector3(1.9, 0.5, 1.9)          # the footprint of the car, not a thin probe
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = box
	q.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE
	q.collide_with_areas = false
	q.collide_with_bodies = true
	q.motion = run * a.distance_to(b)
	var basis := Basis.looking_at(run, Vector3.UP)
	var y: float = maxf(_ground(a).y, _ground(b).y)
	for h: float in [0.45, 0.9]:
		q.transform = Transform3D(basis, Vector3(a.x, y + h, a.z))
		var res := space.cast_motion(q)
		if res.size() >= 2 and res[1] < 0.999:
			return false
	return true


## A straight, furniture-free stretch of sidewalk near the player for the crash of check 7: the
## car must reach the pedestrian without touching LAYER_WORLD or LAYER_PROP, no traffic car may
## stand on the run and no bystander may be close enough to be hit instead of the target.
func _crash_run() -> Dictionary:
	var focus := _focus()
	var crowd := _crowd_within(focus, 1.0e9)
	var cands: Array = []
	for e: RoadGraph.Edge in graph.edges:
		if e.bridge or not Routes.walkable(e) or e.sidewalk < 3.0:
			continue
		var trim := Routes.trim_of(e)
		if e.length - 2.0 * trim < CRASH_GAP + 6.0 or not _straight(e):
			continue
		var mid: Vector2 = graph.edge_point(e, e.length * 0.5)
		var d: float = mid.distance_to(Vector2(focus.x, focus.z))
		if d > 120.0:
			continue
		cands.append([d, e])
	cands.sort_custom(func(x, y): return float(x[0]) < float(y[0]))
	for gap_people: float in [CRASH_CLEAR, 6.0, 3.0]:
		for i in mini(cands.size(), 64):
			var e: RoadGraph.Edge = cands[i][1]
			var trim := Routes.trim_of(e)
			var side: int = Routes.nearer_side(graph, e, e.a, Vector2(focus.x, focus.z))
			var bnd := Routes.band(e)
			var line: float = clampf((bnd.x + bnd.y) * 0.5, 1.35, maxf(e.sidewalk - 1.15, 1.35))
			var s1: float = e.length - trim - 1.0
			var s0: float = s1 - CRASH_GAP
			if s0 < trim + 1.0:
				continue
			var from: Vector3 = Routes.point_at_offset(graph, e, s0, side, line)
			var to: Vector3 = Routes.point_at_offset(graph, e, s1, side, line)
			if _seg_dist(from, to, player.global_position) < 8.0:
				continue
			if _seg_dist(from, to, focus) < 8.0:
				continue
			var busy := false
			for c: Character in crowd:
				if _seg_dist(from, to, c.global_position) < gap_people:
					busy = true
					break
			if busy:
				continue
			var back: Vector3 = from + (from - to).normalized() * 2.6
			if not _run_clear(back, to):
				continue
			return {"from": from, "to": to, "edge": e}
	return {}


## Every living pedestrian on foot (a driver in a seat is not one) within `radius` of `pos`.
func _crowd_within(pos: Vector3, radius: float) -> Array[Character]:
	var out: Array[Character] = []
	for node: Node in get_tree().get_nodes_in_group("peds"):
		var c := node as Character
		if c == null or not is_instance_valid(c) or not c.is_alive() or c.seated_in != null:
			continue
		if c.global_position.distance_to(pos) <= radius:
			out.append(c)
	return out


## Where the crowd is thickest: the living pedestrian with the most other living pedestrians
## within 40 m of it (the first one wins on a tie).
func _densest_spot() -> Vector3:
	var crowd := _crowd_within(_focus(), 1.0e9)
	var best := _focus()
	var best_n := -1
	for a: Character in crowd:
		var p := a.global_position
		var n := 0
		for b: Character in crowd:
			if b != a and b.global_position.distance_to(p) <= 40.0:
				n += 1
		if n > best_n:
			best_n = n
			best = p
	return best


## A new pedestrian on the sidewalk 6..18 m from `pos`, clear of the people already around it.
func _spawn_near(pos: Vector3, around: Array[Character]) -> Character:
	for i in 30:
		var along := rng.randf_range(6.0, 18.0)
		if rng.randf() < 0.5:
			along = -along
		var spot := _sidewalk_spot(pos, along)
		var p: Vector3 = spot["pos"]
		var d := p.distance_to(pos)
		if d < 6.0 or d > 18.0:
			continue
		var clear := true
		for c: Character in around:
			if c.global_position.distance_to(p) < 1.5:
				clear = false
				break
		if not clear:
			continue
		var ch: Character = peds.spawn_at(p, float(spot["yaw"]), null, "")
		if ch != null:
			return ch
	return null


func _count_state(state: String) -> int:
	var n := 0
	for node: Node in get_tree().get_nodes_in_group("peds"):
		var c := node as Character
		if c == null or not is_instance_valid(c) or not c.is_alive():
			continue
		if peds.state_of(c) == state:
			n += 1
	return n


# ---------------------------------------------------------------- record list

## The records the manager keeps for one body: none when it does not know the body, one normally.
## A body freed from outside Peds keeps its record until the next tick drops it, so ped.body is
## never read here without a validity check.
func _records_for(id: int) -> Array:
	var out: Array = []
	for ped in peds._peds:
		if is_instance_valid(ped.body) and ped.body.get_instance_id() == id:
			out.append(ped)
	return out


## Records whose Character is already gone: the tick has to leave none of them in the list.
func _stale_records() -> int:
	var n := 0
	for ped in peds._peds:
		if not is_instance_valid(ped.body):
			n += 1
	return n


# ---------------------------------------------------------------- signals

func _on_ped_died(ch: Character, killer: Node) -> void:
	# a pedestrian run over while fleeing the shot is not a victim of the shot
	if ch != null and is_instance_valid(ch) and _shot_ids.has(ch.get_instance_id()) and not (killer is Vehicle):
		_shot_killed[ch.get_instance_id()] = true
	if ch == _kill_ped:
		_kill_signal = true
		_kill_killer = killer


## Check 11: a vehicle hit on somebody who is walking along a sidewalk (not crossing a junction,
## not fleeing or fighting) is a failure of the walk band or of the avoidance.
func _on_ped_attacked(ped: Character, attacker: Node, kind: String) -> void:
	if kind != "crash" or not (attacker is Vehicle):
		return
	if ped == null or not is_instance_valid(ped) or _staged_ids.has(ped.get_instance_id()):
		return
	if _is_sidewalk_walker(ped):
		_bad_hit += 1
		_note_bad("hit by a vehicle", ped)


func _on_driver_bailed(_driver: Character, _car: Vehicle) -> void:
	_bail_signal = true


# ---------------------------------------------------------------- checks

func _run() -> void:
	# 1 & 2 ------------------------------------------------------------------------------------
	await _wait(25.0)
	_sample_check1()
	_sample_walkers()
	await _wait(WALK_WINDOW)
	# every walker that kept walking must have got more than 4 m from where it started; whoever
	# stood still for most of the window (idling, or a talking pair, both by design) is not counted
	_walk_n = 0
	_moved = 0
	var stopped := 0
	for id: int in _walk_ids.keys():
		var c := instance_from_id(id) as Character
		if c == null or not is_instance_valid(c) or not c.is_alive():
			continue
		if float(_walk_still.get(id, 0.0)) > WALK_STILL_MAX:
			stopped += 1
			continue
		_walk_n += 1
		if float(_walk_best.get(id, 0.0)) > 4.0:
			_moved += 1
	_moved_text = "%d of %d walkers moved > 4 m (%d stopped to idle or talk)" % [_moved, _walk_n, stopped]

	# 3 ----------------------------------------------------------------------------------------
	await _wait(60.0 - _sim + 0.2)
	_sample()
	print("t=%5.1f peds=%d gestures=%s" % [_sim, peds.count(), str(_gestures.keys())])

	# 4 ----------------------------------------------------------------------------------------
	# The shot goes off where people are: at the living pedestrian with the most other living
	# pedestrians within 40 m. The crowd is spawned 35..120 m from the player, so the player's own
	# spot is usually empty and the check would measure nothing. If that spot has fewer than four
	# neighbours, more people are put on its sidewalk 6..18 m away.
	_shot_at = _densest_spot()
	var near := _crowd_within(_shot_at, 40.0)
	var added := 0
	while near.size() < 4:
		var extra := _spawn_near(_shot_at, near)
		if extra == null:
			break
		near.append(extra)
		added += 1
	await get_tree().physics_frame
	near = _crowd_within(_shot_at, 40.0)
	for c: Character in near:
		_shot_ids[c.get_instance_id()] = c.global_position.distance_to(_shot_at)
	print("gunshot at %s: %d on foot within 40 m (%d new)" % [str(_shot_at), near.size(), added])
	peds.on_gunshot(_shot_at, null)
	await _wait(2.0)
	var reacting := 0
	var present := 0
	for node: Node in get_tree().get_nodes_in_group("peds"):
		var c := node as Character
		if c == null or not is_instance_valid(c) or not c.is_alive():
			continue
		if not _shot_ids.has(c.get_instance_id()):
			continue
		present += 1
		var st: String = peds.state_of(c)
		if st == "flee" or st == "cower" or st == "gun":
			reacting += 1
	_shot_flee = float(reacting) / float(maxi(present, 1))
	await _wait(18.0)
	var dead := 0
	var sum := 0.0
	var n := 0
	for id: int in _shot_ids.keys():
		var c := instance_from_id(id) as Character
		if c == null or not is_instance_valid(c):
			continue
		if not c.is_alive():
			if _shot_killed.has(id):
				dead += 1
			continue
		sum += c.global_position.distance_to(_shot_at)
		n += 1
	_shot_dead = dead
	_shot_growth = -1.0
	if n > 0:
		var mean := 0.0
		for id: int in _shot_ids.keys():
			mean += float(_shot_ids[id])
		mean /= float(_shot_ids.size())
		_shot_growth = sum / float(n) - mean
	_shot_text = "%d of %d near the shot reacted (%.0f%%), %d dead, mean distance %+.1f m, %d left" % [
		reacting, present, _shot_flee * 100.0, dead, _shot_growth, n]

	# 5 ----------------------------------------------------------------------------------------
	var spot := _sidewalk_spot(player.global_position, 6.0)
	_aim_ped = _staged(peds.spawn_at(spot["pos"], spot["yaw"], CharLook.random(rng), ""))
	if _aim_ped != null:
		player.set_weapon(player.weapons[1])
		_aim_hold = true
		player.aiming = true
		player.aim_dir = (_aim_ped.get_aim_origin() - player.get_aim_origin()).normalized()
		_track_aim()
		_aim_t = 0.0
		while _aim_t < 1.5:
			await _wait(0.1)
			_aim_t += 0.1
			if is_instance_valid(_aim_ped) and _aim_ped.anim != null and _aim_ped.anim.gesture == "hands_up":
				_aim_seen = true
				break
		var start := _aim_ped.global_position
		_aim_hold = false
		player.aiming = false
		var t := 0.0
		while t < 3.0:
			await _wait(0.1)
			t += 0.1
			if not is_instance_valid(_aim_ped):
				_aim_ran = true
				break
			var run: bool = _aim_ped.anim.gesture != "hands_up" and (
				_aim_ped.global_position.distance_to(start) > 1.2 or peds.state_of(_aim_ped) == "flee")
			if run:
				_aim_ran = true
				break
		_aim_text = "gesture %s after %.1f s, then %s" % [
			"hands_up" if _aim_seen else str(_aim_ped.anim.gesture), _aim_t,
			"ran" if _aim_ran else "stood"]
	# 6 ----------------------------------------------------------------------------------------
	var kspot := _sidewalk_spot(player.global_position, -5.0)
	_kill_ped = _staged(peds.spawn_at(kspot["pos"], kspot["yaw"], CharLook.random(rng), ""))
	if _kill_ped != null:
		_kill_ped.corpse_time = 2.0
		_kill_ped.apply_damage(400.0, player, _kill_ped.global_position, Vector3.UP, "bullet")
		var t2 := 0.0
		while t2 < 6.0 and not _kill_freed:
			await _wait(0.1)
			t2 += 0.1
			if not is_instance_valid(_kill_ped):
				_kill_freed = true
		_kill_text = "ped_died=%s killer=%s freed=%s after %.1f s" % [
			str(_kill_signal), "player" if _kill_killer == player else "other", str(_kill_freed), t2]

	# 7 ----------------------------------------------------------------------------------------
	# The street furniture that now lines the sidewalks stops a car long before a pedestrian, so
	# the crash is staged on a straight stretch of sidewalk whose whole length is verified clear
	# of LAYER_WORLD and LAYER_PROP colliders (a car-shaped box swept along the path at bumper and
	# bonnet height) and free of traffic cars and bystanders. The car comes down that stretch at
	# 12 m/s, steered at one pedestrian standing in its lane; the only thing in its way is that
	# pedestrian, so the crash measures the car hitting a person.
	var run := _crash_run()
	if not run.is_empty():
		var car := Vehicle.create("sedan")
		car.name = "TestCar"
		add_child(car)
		var from: Vector3 = run["from"]
		var to: Vector3 = run["to"]
		var cdir := to - from
		cdir.y = 0.0
		cdir = cdir.normalized()
		var cstart := _ground(from) + Vector3.UP * 0.5
		car.global_transform = Transform3D(Util.yaw_basis(Util.yaw_from_dir(cdir)), cstart)
		var dummy := Node.new()
		dummy.name = "TestDriver"
		car.add_child(dummy)
		car.set_driver(dummy)
		car.linear_velocity = cdir * CRASH_SPEED
		_crash_ped = _staged(peds.spawn_at(to, Util.yaw_from_dir(-cdir), CharLook.random(rng), ""))
		if _crash_ped != null:
			_crash_hp = _crash_ped.health
			_crash_ped.damaged.connect(_on_crash_damaged.bind(_crash_ped))
			var t3 := 0.0
			while t3 < 10.0:
				car.throttle_in = 1.0
				if is_instance_valid(_crash_ped):
					car.steer_in = _steer_to(car, _crash_ped.global_position)
				await _wait(0.1)
				t3 += 0.1
				if _crash_seen:
					break
			_crash_hp_end = _crash_ped.health if is_instance_valid(_crash_ped) else 0.0
			_crash_text = "car %.0f m/s at a pedestrian %.0f m away on a clear sidewalk: %s, health %.0f -> %.0f" % [
				CRASH_SPEED, from.distance_to(to), "crash" if _crash_seen else "no crash",
				_crash_hp, _crash_hp_end]
		car.queue_free()
	else:
		_crash_text = "no straight sidewalk stretch free of furniture near the player"

	# 8 ----------------------------------------------------------------------------------------
	await _wait(4.0)
	var cars: Array[Vehicle] = []
	for node: Node in get_tree().get_nodes_in_group("vehicles"):
		var v := node as Vehicle
		if v == null or not is_instance_valid(v) or not v.ai_controlled:
			continue
		cars.append(v)
	_drv_cars = cars.size()
	for v: Vehicle in cars:
		var d := v.driver
		if d is Character and (d as Character).seated_in != null:
			_drv_seated += 1
	# two calm cars close to the player: a driver who steps out further than the manager's 150 m
	# despawn distance is freed before the check can see him run
	var calm: Array[Vehicle] = []
	var scan := 0.0
	while scan < 30.0 and calm.size() < 2:
		calm.clear()
		for v2: Vehicle in cars:
			if not is_instance_valid(v2) or not v2.ai_controlled:
				continue
			if v2.global_position.distance_to(_focus()) > 130.0:
				continue
			var dt := v2.driver
			var ag: Variant = dt.get("aggressive") if dt != null else null
			if dt is Character and not (ag is bool and bool(ag)):
				calm.append(v2)
		if calm.size() < 2:
			await _wait(0.5)
			scan += 0.5
	if calm.size() >= 2:
		var car_a: Vehicle = calm[0]
		var car_b: Vehicle = calm[1]
		var id_b := car_b.get_instance_id()
		var drv_a := car_a.driver as Character
		# the second driver is captured now: traffic may drop car_b (and its driver) at any moment
		var drv_b := car_b.driver as Character
		var had_b := drv_b != null and is_instance_valid(drv_b)
		var from := drv_a.global_position
		var exit_pos := car_a.get_exit_position()
		_bail_signal = false
		drv_a.call("on_carjack", car_a, player)
		# sampled in the same frame, before the new pedestrian has taken a step or the car has moved:
		# on his feet at the door, and Peds has fired driver_bailed
		var out: bool = is_instance_valid(drv_a) and drv_a.seated_in == null
		var beside: bool = out and drv_a.global_position.distance_to(exit_pos) < 2.0
		_bail_ok = out and beside and _bail_signal
		var away := from.distance_to(player.global_position)
		# up to six seconds: a driver that steps out into traffic may be knocked down first and
		# then gets up and runs, which is still the driver fleeing on foot
		var now := -1.0
		var st := ""
		var t_bail := 0.0
		while t_bail < 6.0 and not _bail_ran:
			await _wait(0.25)
			t_bail += 0.25
			if not is_instance_valid(drv_a):
				break
			now = drv_a.global_position.distance_to(player.global_position)
			st = peds.state_of(drv_a)
			_bail_ran = st == "flee" or now > away + 1.0
		if is_instance_valid(car_b):
			car_b.queue_free()
		await _wait(0.5)
		var st_b := ""
		if not had_b:
			_orphan_ok = false
			st_b = "no driver"
		elif not is_instance_valid(drv_b):
			_orphan_ok = true
			st_b = "freed with the car"
		else:
			var seat_b := drv_b.seated_in
			# car_b is freed by now and a freed object compares equal to null, so compare ids
			var dead_seat := typeof(seat_b) == TYPE_OBJECT and not is_instance_valid(seat_b)
			var par_b := drv_b.get_parent()
			var seat_ok := not dead_seat and (seat_b == null or seat_b.get_instance_id() != id_b)
			var par_ok := par_b == null or par_b.get_instance_id() != id_b
			_orphan_ok = seat_ok and par_ok
			if dead_seat:
				st_b = "left in a dead seat"
			elif seat_b == null:
				var par := drv_b.get_parent()
				st_b = "out of the car, parent " + ("none" if par == null else str(par.name))
			elif is_instance_valid(seat_b):
				st_b = "reseated in %s" % str(seat_b.name)
			else:
				st_b = "left in a dead seat"
		print("driver: %d AI cars, seated %d, bail %s (out %s, beside %s, signal %s), ran %s (%s at %.1f m from %.1f m), freed car %s (%s)" % [
			_drv_cars, _drv_seated, str(_bail_ok), str(out), str(beside),
			str(_bail_signal), str(_bail_ran), st, now, away, str(_orphan_ok), st_b])
		_drv_text = "%d of %d AI cars seated; carjack: out beside the car=%s signal=%s runs=%s; freed car leaves no driver behind=%s" % [
			_drv_seated, _drv_cars, str(_bail_ok), str(_bail_signal), str(_bail_ran), str(_orphan_ok)]

	# 9 ----------------------------------------------------------------------------------------
	_restore_player()
	var aspot := _sidewalk_spot(player.global_position, 10.0)
	_armed_ped = _staged(peds.spawn_at(aspot["pos"], aspot["yaw"], null, "armed"))
	if _armed_ped != null:
		_hp0 = player.health
		_hp_min = player.health
		_armed_ped.apply_damage(12.0, player, _armed_ped.global_position, Vector3.UP, "bullet")
		var t4 := 0.0
		while t4 < 20.0:
			await _wait(0.2)
			t4 += 0.2
			_hp_min = minf(_hp_min, player.health)
			if player.health < _hp0 - 0.5:
				_shot_back = true
				break
		# end the fight and put the player back on his feet before the timing check
		_armed_ped.apply_damage(1000.0, null, _armed_ped.global_position, Vector3.UP, "bullet")
		_restore_player()

	# 10 ---------------------------------------------------------------------------------------
	var wait_n := 0.0
	while peds.count() < int(peds.max_peds) and wait_n < 30.0:
		await _wait(0.5)
		wait_n += 0.5
	peds.reset_timing()
	_perf_sum = 0.0
	_perf_n = 0
	_perf_live_min = peds.count()
	_perf_live = true
	var t5 := 0.0
	while _perf_n < PERF_FRAMES and t5 < 40.0:
		await _wait(0.5)
		t5 += 0.5
	_perf_live = false
	_perf_ms = 0.0
	if _perf_n > 0:
		_perf_ms = _perf_sum / float(_perf_n) * 1000.0
	_mgr_ms = peds.self_time_ms()

	# 12 ---------------------------------------------------------------------------------------
	# A body freed from outside Peds (the Character's own corpse timer in the live bug, queue_free
	# here) leaves a record pointing at a freed instance. Putting that instance into the typed
	# variable of the tick is a runtime error that aborts the whole tick, so the record has to be
	# dropped instead, and the manager must still count its pedestrians right afterwards.
	_restore_player()
	var stale_spot := _sidewalk_spot(player.global_position, 4.0)
	var stale: Character = _staged(peds.spawn_at(stale_spot["pos"], stale_spot["yaw"], null, ""))
	var stale_made := stale != null
	var stale_id := 0
	var stale_n0 := 0
	if stale_made:
		stale_id = stale.get_instance_id()
		stale_n0 = peds.count()
		stale.queue_free()
	await get_tree().physics_frame
	await get_tree().physics_frame
	var stale_left := _records_for(stale_id).size()
	var stale_bad := _stale_records()
	# the body is freed by now and compares equal to null, so the spawn result was kept above
	_stale_ok = stale_made and stale_left == 0 and stale_bad == 0 and peds.count() == stale_n0 - 1
	_stale_text = "body freed from outside: %d record(s) left, %d stale record(s), count %d for the %d before" % [
		stale_left, stale_bad, peds.count(), stale_n0]

	# 13 ---------------------------------------------------------------------------------------
	# The same body handed to the manager twice (traffic releasing a driver the carjack already
	# handed over) is one pedestrian: two records on one Character would think it twice and free it
	# twice.
	var twice_spot := _sidewalk_spot(player.global_position, -4.0)
	var twice: Character = _staged(Character.new())
	twice.name = "AdoptTwice"
	twice.is_player = false
	twice.configure(CharLook.random(rng))
	add_child(twice)
	twice.teleport(twice_spot["pos"], twice_spot["yaw"])
	var twice_id := twice.get_instance_id()
	peds._adopt_body(twice, true, false)
	peds._adopt_body(twice, true, false)
	await get_tree().physics_frame
	var twice_n := _records_for(twice_id).size()
	var twice_state: String = peds.state_of(twice)
	_twice_ok = twice_n == 1 and twice_state != ""
	_twice_text = "%d record(s) for a body adopted twice (%s)" % [
		twice_n, "not known to the manager" if twice_state == "" else "state " + twice_state]
	# the manager owns the body now, so its record goes when the body does
	twice.queue_free()
	await get_tree().physics_frame
	await get_tree().physics_frame

	# 14 ---------------------------------------------------------------------------------------
	# A driver shot through the window, or killed in the crash, is dead before the carjack hands him
	# over: his died signal fired before _adopt_body could connect to it. He has to come in as a
	# corpse (no flee, no fight, no weapon) and leave on the dead path, not by freeing himself under
	# a record that still says alive.
	var corpse_spot := _sidewalk_spot(player.global_position, 7.0)
	var corpse: Character = _staged(Character.new())
	corpse.name = "AdoptCorpse"
	corpse.is_player = false
	corpse.configure(CharLook.random(rng))
	add_child(corpse)
	corpse.teleport(corpse_spot["pos"], corpse_spot["yaw"])
	corpse.corpse_time = 1.0
	corpse.apply_damage(400.0, player, corpse.global_position, Vector3.UP, "bullet")
	await get_tree().physics_frame
	var corpse_id := corpse.get_instance_id()
	# aggressive on purpose: a dead aggressive driver must still not be armed or provoked
	peds._adopt_body(corpse, true, true)
	corpse.corpse_time = 1.0      # adoption puts the manager's 25 s back: keep this corpse short
	var rec: Array = _records_for(corpse_id)
	var rec_ped: Variant = null
	if not rec.is_empty():
		rec_ped = rec[0]
	var as_corpse: bool = rec_ped != null and not bool(rec_ped.alive) and float(rec_ped.dead_t) < 0.05
	var rec_state: String = "" if rec_ped == null else str(rec_ped.state_name())
	var rec_armed: bool = rec_ped != null and rec_ped.pistol != null
	var t6 := 0.0
	while t6 < 5.0 and not _records_for(corpse_id).is_empty():
		await _wait(0.1)
		t6 += 0.1
	await get_tree().physics_frame
	var corpse_left := _records_for(corpse_id).size()
	var corpse_freed := not is_instance_valid(corpse)
	_corpse_ok = as_corpse and not rec_armed and corpse_left == 0 and corpse_freed and t6 < 3.0 and (
		rec_state != "flee" and rec_state != "fight")
	_corpse_text = "dead body adopted as a corpse=%s (%s, armed=%s): %d record(s) left after %.1f s, body freed=%s" % [
		str(as_corpse), "unknown" if rec_state == "" else rec_state, str(rec_armed),
		corpse_left, t6, str(corpse_freed)]

	_evaluate()


func _on_crash_damaged(_ch: Node3D, _amount: float, _source: Node, kind: String, ped: Character) -> void:
	if kind == "crash" and is_instance_valid(ped):
		_crash_seen = true


# ---------------------------------------------------------------- report

func _evaluate() -> void:
	Engine.time_scale = 1.0
	print("PEDS TEST DONE at %.1f s of game time, %d pedestrians, %d drivers" % [
		_sim, peds.count(), peds.driver_count()])

	_check(_near20 >= 20 and _walk_ok,
		"1 %d living pedestrians within 130 m, walkable: %s" % [_near20, _walk_text])

	_check(_walk_n > 0 and _moved == _walk_n and _max_stuck < 6.0,
		"2 %s, longest stuck %.1f s %s" % [_moved_text, _max_stuck, _stuck_text])

	_check(_gestures.size() >= 3, "3 idle gestures seen: %s" % str(_gestures.keys()))

	_check(_shot_flee >= 0.6 and _shot_dead == 0 and _shot_growth >= 8.0, "4 gunshot: " + _shot_text)

	_check(_aim_seen and _aim_ran, "5 gun pointed: " + _aim_text)

	_check(_kill_signal and _kill_killer == player and _kill_freed, "6 killed by the player: " + _kill_text)

	_check(_crash_seen and _crash_hp_end < _crash_hp, "7 " + _crash_text)

	_check(_drv_cars > 0 and _drv_seated == _drv_cars and _bail_ok and _bail_ran and _orphan_ok,
		"8 " + _drv_text)

	_check(_shot_back, "9 armed pedestrian shot back: player health %.0f -> %.0f" % [_hp0, _hp_min])

	_check(_mgr_ms < 1.5 and _perf_ms > 0.0 and _perf_ms < 16.0 and peds.count() >= 36,
		"10 manager %.3f ms/frame, physics %.2f ms/frame, %d pedestrians (%d live min, %d frames)" % [
			_mgr_ms, _perf_ms, peds.count(), _perf_live_min, _perf_n])

	var notes := ""
	for s: String in _bad_notes:
		notes += s + "  "
	var worst := ""
	if _bad_off > 0:
		worst = " (worst %.2f m past the kerb)" % _worst_off
	if notes != "":
		worst += "  " + notes
	_check(_bad_hit == 0 and _bad_off == 0 and _side_ids.size() > 0,
		"11 %d sidewalk walkers surveyed in %d samples: %d hit by a vehicle, %d seen in the carriageway%s" % [
			_side_ids.size(), _side_n, _bad_hit, _bad_off, worst])

	_check(_stale_ok, "12 " + _stale_text)

	_check(_twice_ok, "13 " + _twice_text)

	_check(_corpse_ok, "14 " + _corpse_text)

	if _fails == 0:
		print("PEDS TEST OK")
		get_tree().quit(0)
	else:
		print("PEDS TEST FAILED (%d checks)" % _fails)
		get_tree().quit(1)


func _check(ok: bool, text: String) -> void:
	if ok:
		print("PASS ", text)
	else:
		_fails += 1
		print("FAIL ", text)
