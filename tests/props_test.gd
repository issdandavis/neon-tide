extends Node3D
## Headless test for the props module.
##   timeout 250 godot --headless --path . res://tests/props_test.tscn --quit-after 30000
## The city is built by the instanced main scene ($World); gameplay is off there. The test
## creates Props, builds it and checks the placement rules, the colliders and the signals.

const PropsScript := preload("res://scripts/props/props.gd")

var _world: Node3D
var _props: Variant
var _layout: CityLayout
var _graph: RoadGraph
var _footprints: Array = []
var _lot_blocks: Array = []          # bbox + polygon of every block a prop may sit in
var _eg := {}                        # 30 m edge grid
var _checks := 0
var _fails := 0
var _rng := Util.make_rng(20260215)
var _build_us := 0


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print("PROPS TEST start")
	_run()


func _run() -> void:
	_world = get_node_or_null("World") as Node3D
	_check(_world != null, "world: main scene is instanced as World")
	if _world == null:
		_finish()
		return
	_check(Game.main == _world, "world: Game.main is the instanced city")
	_layout = _world.get("layout") as CityLayout
	_check(_layout != null, "world: the layout is built")
	if _layout == null:
		_finish()
		return
	_graph = _layout.graph
	var bld: Object = _world.get("buildings")
	if bld != null:
		var raw: Variant = bld.get("footprints")
		if raw is Array:
			_footprints = raw
	_check(_footprints.size() > 100, "world: %d building footprints" % _footprints.size())
	_props = PropsScript.new()
	if _props == null:
		_check(false, "props: the module failed to load")
		_finish()
		return
	_props.name = "Props"
	add_child(_props)
	_props.setup(_world)
	var t0 := Time.get_ticks_usec()
	_props.build()
	_build_us = Time.get_ticks_usec() - t0
	await get_tree().physics_frame
	await get_tree().physics_frame
	_build_grids()

	_check_build()
	_check_counts()
	_check_placement_rules()
	_check_spacing()
	_check_lamps()
	_check_colliders()
	await _check_signals()
	_check_nodes()
	await _check_performance()
	_print_counts()
	_finish()


# ------------------------------------------------------------------------------------ checks

func _check_build() -> void:
	var sec := float(_build_us) / 1000000.0
	print("      build() took %.3f s" % sec)
	_check(sec < 4.0, "1. build() finishes in %.3f s (< 4 s)" % sec)


func _check_counts() -> void:
	var c: Dictionary = _props.counts
	var lamp_entries := int(c.get("street_lamp", 0)) + 2 * int(c.get("street_lamp_double", 0))
	var pal := int(c.get("palm_a", 0)) + int(c.get("palm_b", 0))
	var tre := int(c.get("tree_a", 0)) + int(c.get("tree_b", 0))
	var deg := 0
	for nd: RoadGraph.Junction in _graph.nodes:
		if nd.signalized:
			deg += nd.edges.size()
	var ok := true
	ok = _range_check(ok, lamp_entries, 1200, 4000, "street_lamp + 2 * street_lamp_double", lamp_entries)
	ok = _range_check(ok, pal, 250, 100000, "palm_a + palm_b", pal)
	ok = _range_check(ok, tre, 120, 100000, "tree_a + tree_b", tre)
	if int(c.get("traffic_light", 0)) != deg:
		ok = false
		print("      traffic_light %d != sum of the signalized junction degrees %d"
				% [int(c.get("traffic_light", 0)), deg])
	ok = _range_check(ok, int(c.get("bench", 0)), 120, 1000000, "bench", int(c.get("bench", 0)))
	ok = _range_check(ok, int(c.get("billboard_1", 0)), 25, 1000000, "billboard_1", int(c.get("billboard_1", 0)))
	ok = _range_check(ok, int(c.get("billboard_2", 0)), 20, 1000000, "billboard_2", int(c.get("billboard_2", 0)))
	ok = _range_check(ok, int(c.get("bus_stop", 0)), 15, 1000000, "bus_stop", int(c.get("bus_stop", 0)))
	ok = _range_check(ok, int(c.get("beach_umbrella", 0)), 80, 1000000, "beach_umbrella",
			int(c.get("beach_umbrella", 0)))
	ok = _range_check(ok, int(c.get("sun_lounger", 0)), 160, 1000000, "sun_lounger",
			int(c.get("sun_lounger", 0)))
	ok = _range_check(ok, int(c.get("container", 0)), 80, 1000000, "container", int(c.get("container", 0)))
	if int(c.get("lifeguard_tower", 0)) != 5:
		ok = false
		print("      lifeguard_tower %d != 5" % int(c.get("lifeguard_tower", 0)))
	ok = _range_check(ok, int(c.get("fountain", 0)), 1, 1000000, "fountain", int(c.get("fountain", 0)))
	_check(ok, "2. counts are inside the required ranges (lamps %d, traffic lights %d)" % [lamp_entries, deg])


func _range_check(ok: bool, v: int, lo: int, hi: int, label: String, shown: int) -> bool:
	if v < lo or v > hi:
		print("      %s = %d is outside [%d, %d]" % [label, shown, lo, hi])
		return false
	return ok


func _check_placement_rules() -> void:
	var placed: Array = _props.placements
	var land_bad := 0
	var foot_bad := 0
	var kerb_bad := 0
	var median_bad := 0
	var land_ex := ""
	var foot_ex := ""
	var kerb_ex := ""
	for pl: Dictionary in placed:
		var p: Vector3 = pl["pos"]
		var model: String = pl["model"]
		if _layout.land_sdf(p.x, p.z) <= 1.0:
			land_bad += 1
			if land_ex == "":
				land_ex = "%s at %.1f, %.1f (sdf %.2f)" % [model, p.x, p.z, _layout.land_sdf(p.x, p.z)]
		for r: Rect2 in _footprints:
			if r.grow(1.0).has_point(Vector2(p.x, p.z)):
				foot_bad += 1
				if foot_ex == "":
					foot_ex = "%s at %.1f, %.1f" % [model, p.x, p.z]
				break
		var near := _nearest_edge(Vector2(p.x, p.z))
		var dist := float(near[0])
		var half := float(near[1])
		var is_median_model := model == "street_lamp_double" or model == "palm_a" or model == "palm_b"
		if is_median_model and dist <= 0.3:
			continue
		if is_median_model and model == "street_lamp_double":
			median_bad += 1
			if kerb_ex == "":
				kerb_ex = "median %s at %.1f, %.1f is %.2f from the centre line" % [model, p.x, p.z, dist]
			continue
		if model == "billboard_1":
			continue
		if _layout.beach_factor(p.x, p.z) > 0.4:
			continue
		if _in_lot(p):
			continue
		if dist < half + 0.3:
			kerb_bad += 1
			if kerb_ex == "":
				kerb_ex = "%s at %.1f, %.1f is %.2f from the centre line (half %.2f)" % [model, p.x, p.z,
						dist, half]
	var ok := true
	if land_bad > 0:
		ok = false
		print("      %d props off the land, e.g. %s" % [land_bad, land_ex])
	if foot_bad > 0:
		ok = false
		print("      %d props inside a building footprint, e.g. %s" % [foot_bad, foot_ex])
	if kerb_bad > 0:
		ok = false
		print("      %d pavement props too close to a centre line, e.g. %s" % [kerb_bad, kerb_ex])
	if median_bad > 0:
		ok = false
		print("      %d median props off the centre line, e.g. %s" % [median_bad, kerb_ex])
	_check(ok, "3. %d placements: on land, outside footprints, in the furniture zone" % placed.size())


func _check_spacing() -> void:
	var grid := {}
	var worst := 1.0e9
	var worst_s := ""
	for pl: Dictionary in _props.placements:
		var p: Vector3 = pl["pos"]
		var model: String = pl["model"]
		var c := Vector3i(int(floor(p.x)), int(floor(p.y)), int(floor(p.z)))
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					var arr: Array = grid.get(c + Vector3i(dx, dy, dz), [])
					for q: Array in arr:
						var d := (q[0] as Vector3).distance_to(p)
						if d < worst:
							worst = d
							worst_s = "%s / %s at %.1f, %.1f, %.1f" % [q[1], model, p.x, p.y, p.z]
		if not grid.has(c):
			grid[c] = []
		var cell: Array = grid[c]
		cell.append([p, model])
	print("      closest pair %.3f m (%s)" % [worst, worst_s])
	_check(worst >= 0.8, "4. no two placements closer than 0.8 m (closest %.3f m)" % worst)


func _check_lamps() -> void:
	var grid := {}
	for pl: Dictionary in _props.placements:
		if String(pl["model"]) != "street_lamp" and String(pl["model"]) != "street_lamp_double":
			continue
		var p: Vector3 = pl["pos"]
		var key := Vector2i(int(floor(p.x / 4.0)), int(floor(p.z / 4.0)))
		if not grid.has(key):
			grid[key] = []
		var arr: Array = grid[key]
		arr.append(p)
	var bad := 0
	var ex := ""
	for l: Dictionary in _props.lamps:
		var hp: Vector3 = l["pos"]
		var best := 1.0e9
		var best_y := 0.0
		var key2 := Vector2i(int(floor(hp.x / 4.0)), int(floor(hp.z / 4.0)))
		for dx in range(-1, 2):
			for dz in range(-1, 2):
				var arr2: Array = grid.get(key2 + Vector2i(dx, dz), [])
				for q: Vector3 in arr2:
					var d := Vector2(hp.x - q.x, hp.z - q.z).length()
					if d < best:
						best = d
						best_y = q.y
		var h := hp.y - best_y
		if best > 4.0 or h < 8.5 or h > 9.3:
			bad += 1
			if ex == "":
				ex = "lamp at %.1f, %.1f: nearest pole %.2f m, head %.2f m up" % [hp.x, hp.z, best, h]
	_check(bad == 0, "5. all %d lamp heads sit 8.5-9.3 m above a lamp below (bad %d%s)"
			% [_props.lamps.size(), bad, "" if ex == "" else ", " + ex])


func _check_colliders() -> void:
	var space := get_world_3d().direct_space_state
	var models := {"street_lamp": 20, "street_lamp_double": 20, "traffic_light": 20, "palm_a": 10,
			"palm_b": 10, "bench": 10, "container": 5}
	var tried := 0
	var hits := 0
	var misses: Array = []
	for model: String in models:
		var pool: Array = []
		for pl: Dictionary in _props.placements:
			if String(pl["model"]) == model:
				pool.append(pl)
		if pool.is_empty():
			continue
		var want := int(models[model])
		for i in want:
			var pl: Dictionary = pool[_rng.randi_range(0, pool.size() - 1)]
			var p: Vector3 = pl["pos"]
			var basis: Basis = pl["basis"]
			var dir := basis.x
			var shift := Vector3.ZERO
			var height := 1.0
			if model == "bench":
				dir = basis.z
				shift = basis.x * 0.6
				height = 0.6
			elif model == "container":
				dir = basis.z
			var origin := p + Vector3(0.0, height, 0.0) + shift
			var from := origin + Vector3(dir.x, 0.0, dir.z).normalized() * 1.4
			var q := PhysicsRayQueryParameters3D.create(from, origin, Game.LAYER_WORLD | Game.LAYER_PROP)
			q.hit_from_inside = false
			var hit := space.intersect_ray(q)
			tried += 1
			if not hit.is_empty():
				var hp: Vector3 = hit["position"]
				if from.distance_to(hp) <= 1.5:
					hits += 1
					continue
			if misses.size() < 4:
				misses.append("%s at %.1f, %.1f, %.1f" % [model, p.x, p.y, p.z])
	_check(tried > 0 and hits == tried, "6. %d of %d collider rays hit a world body within 1.5 m%s"
			% [hits, tried, "" if misses.is_empty() else " (missed: " + ", ".join(misses) + ")"])


func _check_signals() -> void:
	_props.update_signals()
	var before := _signal_snapshot()
	var writes_before := int(_props.signal_writes)
	await get_tree().create_timer(6.0).timeout
	_props.update_signals()
	var after := _signal_snapshot()
	var writes_after := int(_props.signal_writes)
	var changed := 0
	for key: String in before:
		if not after.has(key):
			continue
		if String(before[key]) != String(after[key]):
			changed += 1
	# The headless RenderingServer is a dummy: MultiMesh instance data cannot be read back,
	# so the module's own write counter and state table are what proves the rewrite.
	print("      %d instance custom data writes between the two calls" % (writes_after - writes_before))
	_check(before.size() > 0 and changed > 0 and writes_after > writes_before,
			"7. update_signals() changed %d of %d signal heads after 6 s" % [changed, before.size()])


## The states of the signal table, keyed by node:edge, in placement order.
func _signal_snapshot() -> Dictionary:
	var out := {}
	var sigs: Array = _props._signals
	for i in sigs.size():
		var rec: Dictionary = sigs[i]
		out["%d:%d" % [int(rec["node"]), int(rec["edge"])]] = str(int(rec["state"]))
	return out


func _check_nodes() -> void:
	var mm := 0
	var total := 0
	var stack: Array = [_props]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		total += 1
		if n is MultiMeshInstance3D:
			mm += 1
		for c in n.get_children():
			stack.append(c)
	var bodies := 0
	var shapes := 0
	for c in _props.get_children():
		if c is StaticBody3D:
			bodies += 1
			shapes += c.get_child_count()
	print("      %d MultiMeshInstance3D, %d nodes, %d StaticBody3D, %d collider shapes"
			% [mm, total, bodies, shapes])
	_check(mm < 2500 and total < 12000, "8. %d MultiMeshInstance3D (< 2500) and %d nodes (< 12000)"
			% [mm, total])


func _check_performance() -> void:
	var total := 0
	for i in 120:
		var t0 := Time.get_ticks_usec()
		_props.update_signals()
		total += Time.get_ticks_usec() - t0
		await get_tree().process_frame
	var per := float(total) / 120000.0
	_check(per < 2.0, "9. process cost %.3f ms per frame (update_signals, < 2 ms)" % per)


func _print_counts() -> void:
	var keys: Array = _props.counts.keys()
	keys.sort()
	var parts: Array = []
	var total := 0
	for k: String in keys:
		parts.append("%s=%d" % [k, int(_props.counts[k])])
		total += int(_props.counts[k])
	print("      counts: " + ", ".join(parts))
	print("      %d placements, %d lamps" % [total, _props.lamps.size()])
	print("      instance_count(street_lamp) = %d, instance_count(container) = %d"
			% [_props.instance_count("street_lamp"), _props.instance_count("container")])


# ------------------------------------------------------------------------------------ helpers

func _build_grids() -> void:
	for e: RoadGraph.Edge in _graph.edges:
		var s := 0.0
		while s <= e.length:
			var q := _graph.edge_point(e, s)
			var key := Vector2i(int(floor(q.x / 30.0)), int(floor(q.y / 30.0)))
			if not _eg.has(key):
				_eg[key] = []
			var arr: Array = _eg[key]
			if not arr.has(e.id):
				arr.append(e.id)
			s += 10.0
	for b: Dictionary in _layout.blocks:
		var lot: PackedVector2Array = b.get("lot_poly", PackedVector2Array())
		if lot.size() < 3:
			continue
		var lo := lot[0]
		var hi := lot[0]
		for p in lot:
			lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
			hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
		_lot_blocks.append({"rect": Rect2(lo, hi - lo), "poly": lot})


## [distance to the nearest edge centre line, that edge's half width].
func _nearest_edge(p: Vector2) -> Array:
	var key := Vector2i(int(floor(p.x / 30.0)), int(floor(p.y / 30.0)))
	var best := 1.0e18
	var half := 0.0
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var arr: Array = _eg.get(key + Vector2i(dx, dz), [])
			for eid: int in arr:
				var e: RoadGraph.Edge = _graph.edges[eid]
				var n := e.pts.size()
				for i in range(1, n):
					var a := e.pts[i - 1]
					var ab := e.pts[i] - a
					var l2 := ab.length_squared()
					var t := 0.0
					if l2 > 1.0e-9:
						t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
					var d := p.distance_squared_to(a + ab * t)
					if d < best:
						best = d
						half = e.half
	return [sqrt(best), half]


func _in_lot(p: Vector3) -> bool:
	var q := Vector2(p.x, p.z)
	for b: Dictionary in _lot_blocks:
		var r: Rect2 = b["rect"]
		if not r.grow(2.0).has_point(q):
			continue
		var poly: PackedVector2Array = b["poly"]
		if Geometry2D.is_point_in_polygon(q, poly):
			return true
	return false


func _check(ok: bool, label: String) -> void:
	_checks += 1
	var tag := "PASS  "
	if not ok:
		_fails += 1
		tag = "FAIL  "
	print(tag + label)


func _finish() -> void:
	if _fails == 0:
		print("PROPS TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("PROPS TEST FAILED (%d checks)" % _fails)
		get_tree().quit(1)
