extends Node3D
## Diagnostic probe: builds the city, puts the player on a Centro street, calls
## report_crime("assault") and traces every unit once per second.
##   timeout 250 godot --headless --path . res://tests/_police_probe.tscn --quit-after 30000
##   timeout 250 godot --headless --path . res://tests/_police_probe.tscn --quit-after 30000 -- --far
##
## What it prints per unit and per second: car position, speed, throttle / brake / steer, path size,
## path segment, stuck / reverse / no-progress timers, the value returned by _free_ahead(), the
## distance to the first path point and to the player. When a car is slower than 0.5 m/s for more
## than 2 s it also lists every collider inside the clearance box and the point the route wants.
##
## --far is the deterministic reproduction of the one stall that 1 run in 8 used to show: one unit
## only, placed exactly where the far unit jammed — wedged in the parking lane at the mouth of
## Calle 8 with its nose 3.7 m from the building line and its route leading off behind it (x -519.6,
## z -284.9, buildings and parking meters around it), the player on the usual Centro sidewalk. The
## car cannot turn round in the five metres of carriageway it has, so the run passes only when the
## unit either drives out or is re-dispatched and arrives: no STALL line and an arrival.

const PoliceScript := preload("res://scripts/police/police.gd")

const SPAWN := Vector3(-611.0, 2.2, -330.0)
const FAR_SPOT := Vector3(-519.6, 2.4, -284.9)   ## where the far unit jammed, from the stall log
const FAR_FACE := Vector3(0.0, 0.0, -1.0)        ## nose into the building line, 3.7 m from it
const END_AT := 140.0
const FAR_END := 100.0
const FAR_ARRIVE := 26.0

var main: Node
var police
var player: Player
var rng := RandomNumberGenerator.new()
var sim := 0.0
var nxt := 1.0
var shots := 0
var watched := {}
var slow := {}
var done := false
var stall_best := {}
var stall_t := {}
var arrive_t := {}
var ground_at := {}             ## per car: the spot it has to get 8 m away from to prove it still drives
var ground_t := {}
var busted := false
var phase := 0
var phase_t := 0.0
var far := false
var far_spawns := 0
var far_best := 1.0e9
var perf_mode := false
var perf_sum := 0.0
var perf_n := 0
var perf_stage := 0


func _ready() -> void:
	main = $World
	# --graph prints the street graph around a point and quits: routing questions (which junction a
	# unit has to drive to, whether the route first runs away from the player) are read off it
	if _has_arg("--graph"):
		_dump_graph(Vector3(-700.0, 0.0, -330.0), 220.0)
		get_tree().quit(0)
		return
	# --perf measures the physics frame with the city alone and then with three units on the road, so
	# the police module's share of the frame can be read off without the rest of the scene in the way
	if _has_arg("--perf"):
		perf_mode = true
		Engine.time_scale = 3.0
		return
	rng.randomize()
	far = _has_arg("--far")
	Engine.physics_ticks_per_second = 60
	Engine.max_fps = 0
	Engine.time_scale = 3.0
	player = Player.new()
	player.configure(CharLook.random(rng))
	add_child(player)
	player.teleport(_ground(SPAWN), 0.9)
	player.died.connect(func(_c): print("PLAYER DIED hp=", player.health))
	player.damaged.connect(func(_c, a, _s, k): print("   player hit %.0f %s hp=%.0f" % [a, k, player.health]))
	police = PoliceScript.new()
	add_child(police)
	police.setup(main)
	police.busted.connect(func():
		busted = true
		print("  BUSTED at sim %.1f" % sim))
	police.unit_spawned.connect(_on_spawn)
	Game.wanted_changed.connect(func(l): print("  WANTED -> ", l, " heat=", police.heat))
	if far:
		_far_start()
	else:
		police.report_crime("assault", player.global_position, player)
	print("PROBE START wanted=%d units=%d player=%s%s" % [
		Game.wanted, police.unit_count(), str(player.global_position.snapped(Vector3.ONE * 0.1)),
		"  FAR" if far else ""])


## Command-line switch after `--`, e.g. `... --far`; the engine's own options sit before it.
func _has_arg(flag: String) -> bool:
	for a: String in OS.get_cmdline_user_args():
		if a == flag:
			return true
	for a: String in OS.get_cmdline_args():
		if a == flag:
			return true
	return false


## Places the single unit of the far mode exactly where the stall log found it: parked against the
## north kerb of the street, nose to the building line, props beside it, 101 m from the player.
func _far_start() -> void:
	police.max_units = 1
	Game.set_wanted(1)
	police.report_crime("assault", player.global_position, player)
	_dump_spot(FAR_SPOT)
	var pos: Vector3 = _ground(FAR_SPOT) + Vector3.UP * 0.4
	police._spawn_unit(pos, Util.yaw_from_dir(FAR_FACE))
	print("FAR MODE one unit at %s facing north, player %s" % [
		str(pos.snapped(Vector3.ONE * 0.1)), str(player.global_position.snapped(Vector3.ONE * 0.1))])


## Every street near a point, with the junction ids a route has to use. Two-way: the a and b ends
## are listed so a direction of travel can be read straight off the log.
func _dump_graph(centre: Vector3, radius: float) -> void:
	var graph: RoadGraph = main.get("layout").graph
	var c := Vector2(centre.x, centre.z)
	print("GRAPH AROUND %s r=%.0f  %d nodes %d edges" % [str(c), radius, graph.nodes.size(), graph.edges.size()])
	for nd: RoadGraph.Junction in graph.nodes:
		if nd.pos.distance_to(c) > radius:
			continue
		print("  NODE %d at %s edges=%s" % [nd.id, str(nd.pos.snapped(Vector2.ONE * 0.1)), str(nd.edges)])
	for e: RoadGraph.Edge in graph.edges:
		var mid: Vector2 = (graph.nodes[e.a].pos + graph.nodes[e.b].pos) * 0.5
		if mid.distance_to(c) > radius:
			continue
		print("  EDGE %d %s half=%.1f lanes=%d a=%d%s b=%d%s len=%.0f dir=%s" % [
			e.id, _kind_name(e.kind), e.half, e.lanes, e.a,
			str(graph.nodes[e.a].pos.snapped(Vector2.ONE * 0.1)), e.b,
			str(graph.nodes[e.b].pos.snapped(Vector2.ONE * 0.1)), e.length,
			str(e.dir.snapped(Vector2.ONE * 0.01))])


## The road and the props around a point, so a wedged car can be read off the log.
func _dump_spot(pos: Vector3) -> void:
	var graph: RoadGraph = main.get("layout").graph
	var p := Vector2(pos.x, pos.z)
	var shown := 0
	for e: RoadGraph.Edge in graph.edges:
		var d := PoliceScript.RouteScript.dist_to_edge(e, p)
		if d > 25.0:
			continue
		print("FAR EDGE id=%d kind=%s half=%.1f lanes=%d median=%.1f parking=%.1f d=%.2f on=%s" % [
			e.id, _kind_name(e.kind), e.half, e.lanes, e.median, e.parking, d,
			str(PoliceScript.RouteScript.usable(e, true))])
		shown += 1
		if shown >= 8:
			break
	var props: Object = main.get("props")
	if props == null:
		return
	for pl: Dictionary in props.get("placements"):
		var pp: Vector3 = pl["pos"]
		if Vector2(pp.x - pos.x, pp.z - pos.z).length() < 8.0:
			print("FAR PROP %s at %s" % [pl["model"], str(pp.snapped(Vector3.ONE * 0.1))])


func _kind_name(kind: int) -> String:
	match kind:
		RoadGraph.Kind.STREET:
			return "STREET"
		RoadGraph.Kind.AVENUE:
			return "AVENUE"
		RoadGraph.Kind.BOULEVARD:
			return "BOULEVARD"
		RoadGraph.Kind.BRIDGE:
			return "BRIDGE"
		RoadGraph.Kind.RUNWAY:
			return "RUNWAY"
		RoadGraph.Kind.TAXIWAY:
			return "TAXIWAY"
		RoadGraph.Kind.ALLEY:
			return "ALLEY"
	return "?"


func _on_spawn(v: Vehicle) -> void:
	far_spawns += 1
	var fwd: Vector3 = -v.global_basis.z
	var lo := 0.0
	var hi := 0.0
	for ch in v.get_children():
		var cs := ch as CollisionShape3D
		if cs == null:
			continue
		var bx := cs.shape as BoxShape3D
		if bx == null:
			continue
		lo = minf(lo, cs.position.z - bx.size.z * 0.5)
		hi = maxf(hi, cs.position.z + bx.size.z * 0.5)
	print("  SPAWN d=%.0f pos=%s fwd=%s ground=%.2f extents z=[%.2f, %.2f]" % [
		v.global_position.distance_to(player.global_position),
		str(v.global_position.snapped(Vector3.ONE * 0.1)), str(fwd.snapped(Vector3.ONE * 0.01)),
		_ground_at(v.global_position), lo, hi])


func _ground(pos: Vector3) -> Vector3:
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.from = pos + Vector3.UP * 40.0
	q.to = pos - Vector3.UP * 40.0
	q.collision_mask = Game.LAYER_WORLD
	var hit := space.intersect_ray(q)
	return (hit["position"] as Vector3) + Vector3.UP * 0.05 if not hit.is_empty() else pos


func _ground_at(pos: Vector3) -> float:
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.from = pos + Vector3.UP * 3.0
	q.to = pos - Vector3.UP * 6.0
	q.collision_mask = Game.LAYER_WORLD
	var hit := space.intersect_ray(q)
	return (hit["position"] as Vector3).y if not hit.is_empty() else -999.0


func _watch_shots() -> void:
	for n: Node in get_tree().get_nodes_in_group("characters"):
		var c := n as Character
		if c == null or c.is_player:
			continue
		var w: Weapon = c.weapon
		if w == null:
			continue
		var id := w.get_instance_id()
		if watched.has(id):
			continue
		watched[id] = true
		w.fired.connect(func(_ww): shots += 1)


func _node_chain(n: Node) -> String:
	var s := ""
	var g := 0
	while n != null and g < 5:
		s = "/" + String(n.name) + s
		n = n.get_parent()
		g += 1
	return s


## Everything the clearance box touches, plus a bonnet-height ray: this is what the car sees.
func _blockers(car: Vehicle, space: PhysicsDirectSpaceState3D) -> String:
	var b := car.global_basis.orthonormalized()
	var fwd := -b.z
	var box := BoxShape3D.new()
	box.size = police.PROBE_SIZE
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = box
	q.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE
	q.exclude = [car.get_rid()]
	q.transform = Transform3D(b, car.global_position + Vector3.UP * police.PROBE_RISE +
		fwd * police.PROBE_AHEAD)
	var hits := space.intersect_shape(q, 8)
	var out := ""
	for h in hits:
		# intersect_shape hands back an empty dictionary once it runs out of room for the hits
		if not h.has("collider"):
			continue
		var c: Node = h["collider"] as Node
		var p := Vector3.ZERO
		if c is Node3D:
			p = (c as Node3D).global_position
		out += " [%s %s at %s d=%.2f]" % [c.get_class() if c != null else "?", _node_chain(c),
			str(p.snapped(Vector3.ONE * 0.1)),
			car.global_position.distance_to(h.get("point", p) as Vector3)]
	if out == "":
		out = " [box clear]"
	var rq := PhysicsRayQueryParameters3D.new()
	rq.from = car.global_position + Vector3.UP * 0.55 + fwd * 2.3
	rq.to = rq.from + fwd * 14.0
	rq.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE
	rq.exclude = [car.get_rid()]
	var hit := space.intersect_ray(rq)
	if hit.is_empty():
		out += " ray clear"
	else:
		out += " ray: %s d=%.1f" % [_node_chain(hit["collider"] as Node),
			(rq.from as Vector3).distance_to(hit["position"] as Vector3)]
	return out


## The drivable edges around a car, with the distance from the car to their centre line: tells at a
## glance whether a stopped unit is inside the kerb or on the pavement.
func _road_info(car: Vehicle) -> String:
	var graph: RoadGraph = main.get("layout").graph
	var p := Vector2(car.global_position.x, car.global_position.z)
	var out := ""
	var shown := 0
	for e: RoadGraph.Edge in graph.edges:
		if e.lanes <= 0:
			continue
		var d := PoliceScript.RouteScript.dist_to_edge(e, p)
		if d > e.half + 8.0:
			continue
		out += " [edge %d half=%.1f lanes=%d d=%.2f inside=%s]" % [e.id, e.half, e.lanes, d,
			str(d <= e.half - police.KERB_MARGIN)]
		shown += 1
		if shown >= 6:
			break
	return out if out != "" else " none within 8 m"


## Three ways a unit can fail, all three measured on what the car does, not on how its wheels turn:
##  wedged      farther than 60 m out and the car has not got 8 m away from where it last was for
##              10 s: it is rocking on its lock against a kerb, a building or a parking meter. This
##              is the failure the probe is named after. The police module re-dispatches a unit that
##              has not moved 6 m in 5.5 s, so a car that is still wedged at 10 s is a real one, and
##              the margin keeps this rule from flagging a slow recovery the module is about to end.
##  never       farther than 60 m and the distance to the player has not come down by 2 m for 25 s:
##              a car that keeps driving but never arrives. It used to be 9 s, which flagged healthy
##              detours: on this grid one block to the junction that leads to the player is 120 m,
##              10 s at 12 m/s, and the straight line to the player grows for all of it.
##  no cops out inside 60 m, stopped, and on_foot still false for 20 s.
func _stall_check(delta: float) -> void:
	if police == null:
		return
	for u in police._units:
		var car: Vehicle = u.car
		if car == null or not is_instance_valid(car) or u.on_foot:
			continue
		var d := car.global_position.distance_to(player.global_position)
		var key := car.get_instance_id()
		var best: float = stall_best.get(key, 1.0e9)
		if d < best - 2.0:
			stall_best[key] = d
			stall_t[key] = 0.0
		elif d > 60.0:
			stall_t[key] = float(stall_t.get(key, 0.0)) + delta
		else:
			stall_t[key] = 0.0
		if not ground_at.has(key):
			ground_at[key] = car.global_position
		var anchor: Vector3 = ground_at[key]
		if car.global_position.distance_to(anchor) > 8.0:
			ground_at[key] = car.global_position
			ground_t[key] = 0.0
		else:
			ground_t[key] = float(ground_t.get(key, 0.0)) + delta
		if d <= 60.0 and car.get_speed() < 0.5:
			arrive_t[key] = float(arrive_t.get(key, 0.0)) + delta
		else:
			arrive_t[key] = 0.0
		var far_stall: bool = d > 60.0 and float(ground_t.get(key, 0.0)) > 10.0
		var never: bool = float(stall_t.get(key, 0.0)) > 25.0
		var near_stall: bool = float(arrive_t.get(key, 0.0)) > 20.0
		if far_stall or never or near_stall:
			var space := get_world_3d().direct_space_state
			var why: String = "wedged" if far_stall else "never"
			if not far_stall and not never:
				why = "no cops out"
			print("STALL(%s) at sim %.1f car=%s d=%.1f kmh=%.1f thr=%.2f steer=%.2f brake=%.2f rev=%.1f stuck=%.1f no_prog=%.1f path=%d seg=%d first=%s" % [
				why, sim, str(car.global_position.snapped(Vector3.ONE * 0.1)), d, car.get_speed_kmh(), u.throttle,
				u.steer, u.brake, u.reverse_t, u.stuck_t, u.no_prog, u.path.size(), u.seg,
				str(u.path[0].snapped(Vector2.ONE * 0.1)) if u.path.size() > 0 else "-"])

			print("  BLOCKERS:", _blockers(car, space))
			print("  ROAD:", _road_info(car))
			print("  PATH:", u.path)
			for n: Node in get_tree().get_nodes_in_group("vehicles"):
				var v := n as Vehicle
				if v == null or v == car or not is_instance_valid(v):
					continue
				var dv := v.global_position.distance_to(car.global_position)
				if dv < 25.0:
					print("  NEAR vehicle %s at %s d=%.1f kmh=%.1f" % [v.vehicle_id, str(v.global_position.snapped(Vector3.ONE * 0.1)), dv, v.get_speed_kmh()])
			var props: Object = main.get("props")
			if props != null:
				for pl: Dictionary in props.get("placements"):
					var pp: Vector3 = pl["pos"]
					if Vector2(pp.x - car.global_position.x, pp.z - car.global_position.z).length() < 6.0:
						print("  NEAR prop %s at %s" % [pl["model"], str(pp.snapped(Vector3.ONE * 0.1))])
			var traffic: Object = main.get("traffic")
			var graph: RoadGraph = main.get("layout").graph
			var nid := -1
			var nd_best := 1.0e9
			for i in graph.nodes.size():
				var nd: RoadGraph.Junction = graph.nodes[i]
				var dn := Vector2(nd.pos.x - car.global_position.x, nd.pos.y - car.global_position.z).length()
				if dn < nd_best:
					nd_best = dn
					nid = i
			if traffic != null and nid >= 0:
				var nd2: RoadGraph.Junction = graph.nodes[nid]
				for eid: int in nd2.edges:
					print("  SIGNAL node %d edge %d state=%s" % [nid, eid, str(traffic.signal_state(nid, eid))])
			get_tree().quit(0)


func _physics_process(delta: float) -> void:
	if perf_mode:
		_perf_tick()
		return
	sim += delta
	_watch_shots()
	if done:
		return
	_stall_check(delta)
	phase_t += delta
	if far:
		_far_tick()
		return
	# phase 1 mirrors check 4: armed player at wanted 3, cops have to shoot and hit
	if phase == 0 and (busted or sim > 45.0):
		phase = 1
		phase_t = 0.0
		print("PHASE 1 at %.1f: rifle, wanted 3 (busted=%s)" % [sim, str(busted)])
		player.give_weapon("rifle")
		player.weapon_index = 3
		player.set_weapon(player.weapons[3])
		Game.set_wanted(3)
	if sim >= nxt:
		nxt += 1.0
		_trace()
	if phase == 1 and (phase_t > 60.0 or not player.alive):
		done = true
		print("PROBE END phase1 sim=%.1f wanted=%d units=%d cops=%d shots=%d hp=%.0f died=%s" % [
			sim, Game.wanted, police.unit_count(), police.cop_count(), shots, player.health, str(not player.alive)])
		get_tree().quit(0)
	if sim >= END_AT:
		done = true
		print("PROBE END sim=%.1f wanted=%d units=%d cops=%d shots=%d hp=%.0f" % [
			sim, Game.wanted, police.unit_count(), police.cop_count(), shots, player.health])
		get_tree().quit(0)


## Far mode ends when the unit (the first one or its substitute) is at the player, when the cops
## have got out of it, or when the run is over. Reaching the end without a STALL line is a pass.
## 300 frames per stage: the city alone, the city with the player, then three units chasing him.
## The jump from stage 1 to stage 2 is what the police module costs a physics frame.
func _perf_tick() -> void:
	perf_sum += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
	perf_n += 1
	if perf_n < 300:
		return
	print("PERF stage %d units=%d: %.2f ms per physics frame" % [
		perf_stage, police.unit_count() if police != null else 0, perf_sum / float(perf_n) * 1000.0])
	perf_sum = 0.0
	perf_n = 0
	perf_stage += 1
	if perf_stage == 1:
		player = Player.new()
		player.configure(CharLook.random(rng))
		add_child(player)
		player.teleport(_ground(SPAWN), 0.9)
	elif perf_stage == 2:
		police = PoliceScript.new()
		add_child(police)
		police.setup(main)
		Game.set_wanted(3)
	elif perf_stage >= 3:
		get_tree().quit(0)


func _far_tick() -> void:
	far_best = 1.0e9
	var foot := false
	for u in police._units:
		var car: Vehicle = u.car
		if car == null or not is_instance_valid(car):
			continue
		far_best = minf(far_best, car.global_position.distance_to(player.global_position))
		if u.on_foot:
			foot = true
	var arrived: bool = far_best <= FAR_ARRIVE or foot
	if sim >= nxt:
		nxt += 1.0
		_trace()
		print("   FAR best=%.1f spawns=%d" % [far_best, far_spawns])
	if arrived or sim >= FAR_END:
		done = true
		print("FAR END sim=%.1f arrived=%s best=%.1f spawns=%d units=%d cops=%d busted=%s" % [
			sim, str(arrived), far_best, far_spawns, police.unit_count(), police.cop_count(),
			str(busted)])
		print("FAR OK no stall" if arrived else "FAR FAILED no arrival")
		get_tree().quit(0 if arrived else 1)


func _trace() -> void:
	var space := get_world_3d().direct_space_state
	var pp := player.global_position
	print("t=%5.1f wanted=%d search=%s unseen=%.1f last=%s units=%d cops=%d shots=%d" % [
		sim, Game.wanted, str(police.is_searching()), police._unseen,
		str((police._last_known as Vector3).snapped(Vector3.ONE)), police.unit_count(),
		police.cop_count(), shots])
	for u in police._units:
		var car: Vehicle = u.car
		if car == null or not is_instance_valid(car):
			print("   car invalid")
			continue
		var speed := car.get_speed()
		var free: float = police._free_ahead(car, space, speed, null)
		var fwd: Vector3 = -car.global_basis.z
		var first := Vector2.ZERO
		var first_ok: bool = u.path.size() > 0
		if first_ok:
			first = u.path[0]
		var d_first := 0.0
		if first_ok:
			d_first = Vector2(car.global_position.x, car.global_position.z).distance_to(first)
		var ahead := ""
		if first_ok:
			var to_first := Vector3(first.x - car.global_position.x, 0.0, first.y - car.global_position.z)
			ahead = "%.0f deg" % rad_to_deg(fwd.angle_to(to_first))
		print("   car pos=%s d=%6.1f v=%5.1f fwd_v=%5.1f thr=%4.2f brk=%4.2f steer=%5.2f free=%8.1f path=%2d seg=%2d first=%s d1=%5.1f ahead=%s stuck=%.1f rev=%.1f no_prog=%4.1f best=%6.1f foot=%s tgt=%s on=%s ov=%.1f" % [
			str(car.global_position.snapped(Vector3.ONE * 0.1)), car.global_position.distance_to(pp),
			speed, car.forward_speed, u.throttle, u.brake, u.steer, free, u.path.size(), u.seg,
			str(first.snapped(Vector2.ONE * 0.1)), d_first, ahead, u.stuck_t, u.reverse_t,
			u.no_prog, u.best_d, str(u.on_foot), str((u.target as Vector2).snapped(Vector2.ONE * 0.1)),
			str(police._on_road(u, Vector2(car.global_position.x, car.global_position.z))), u.overtake])
		var cops := ""
		for c in u.cops:
			if c.node == null or not is_instance_valid(c.node):
				cops += " gone"
				continue
			cops += " [seat %d %s d=%.1f hp=%.0f aim=%s]" % [c.seat,
				"foot" if c.node.seated_in == null else "car",
				c.node.global_position.distance_to(pp), c.node.health, str(c.node.aiming)]
		print("     cops:", cops)
		var key := car.get_instance_id()
		if speed < 0.5:
			slow[key] = float(slow.get(key, 0.0)) + 1.0
			if float(slow[key]) > 2.0:
				print("     BLOCKED%.1fs:%s" % [slow[key], _blockers(car, space)])
		else:
			slow[key] = 0.0
