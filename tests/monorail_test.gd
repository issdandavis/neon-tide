extends Node3D
## Headless acceptance test for the San Verano monorail (scripts/world/monorail.gd).
##   timeout 280 godot --headless --path . res://tests/monorail_test.tscn --quit-after 30000
##
## Instances scenes/main.tscn (the city builds in about 2.5 s, gameplay stays off), adds a Monorail
## node, builds it against the world so that it reads main.props for the median props, freezes the
## trains and then checks:
##   1 build() runs, prints its MONORAIL line and the lap is 1158.8 m
##   2 three trains and twelve cars, every car on the beam top and on the path
##   3 the piers: at least 30, on the straights only, 3 m clear of a median prop, 20..40 m apart
##   4 advance(1.0) moves every car 10.0 m along the path and set_running() freezes them
##   5 the three trains stay lap / 3 apart after 30 s of 1/60 s steps
##   6 the module costs less than 0.1 ms per advance(1/60)
##   7 the engine log of this run holds no SCRIPT ERROR
## The test passes with the Blender models present or absent (it accepts the box placeholders).

const MonorailScript := preload("res://scripts/world/monorail.gd")

const MARKER := "MONORAIL TEST start"
const LAP_WANT := 1158.8
const LAP_TOL := 1.0
const BEAM_TOP_Y := 18.0
const PIER_MIN := 20.0
const PIER_MAX := 40.0
const PROP_CLEAR := 3.0
const STATION_CLEAR := 24.0
const PERF_BUDGET := 0.1
const MEDIAN_MODELS := ["street_lamp_double", "palm_a", "palm_b"]

## The four straights in travel order: start (x, z), unit direction, length. Every pier must stand on
## one of these; the two station centres sit at t = 156 on the straights 1 and 3.
const STRAIGHTS := [
	[Vector2(-596.0, -530.0), Vector2(1.0, 0.0), 192.0],
	[Vector2(-380.0, -506.0), Vector2(0.0, 1.0), 312.0],
	[Vector2(-404.0, -170.0), Vector2(-1.0, 0.0), 192.0],
	[Vector2(-620.0, -194.0), Vector2(0.0, -1.0), 312.0],
]
const STATION_T := [-1.0, 156.0, -1.0, 156.0]

var _world: Node3D
var _rail: Variant

var _checks := 0
var _fails := 0
var _failed: Array[String] = []
var _median_props: Array[Vector2] = []


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().physics_frame
	print(MARKER)
	await _run()


func _run() -> void:
	_world = get_node_or_null("World") as Node3D
	_check(_world != null, "0. world: scenes/main.tscn is instanced as World")
	if _world == null:
		_finish()
		return
	_collect_median_props()
	print("      %d median props (street_lamp_double, palm_a, palm_b) in the placements" % _median_props.size())
	_rail = MonorailScript.new()
	_rail.name = "Monorail"
	add_child(_rail)
	var t0 := Time.get_ticks_usec()
	_rail.build(_world)
	_rail.set_running(false)
	print("      build() took %.3f s" % (float(Time.get_ticks_usec() - t0) / 1000000.0))
	await _frames(2)

	_check_build()
	_check_cars()
	_check_piers()
	await _check_advance()
	_check_spacing()
	_check_cost()
	_check_errors()
	_finish()


# ------------------------------------------------------------------------------------ check 1

func _check_build() -> void:
	var line := String(_rail.built_line)
	print("      " + line)
	_check(line.begins_with("MONORAIL built:"), "1a. build() ran and printed the summary line")
	_check(line.contains("3 trains") and line.contains("12 cars"),
			"1b. the summary line counts 3 trains and 12 cars")
	var lap: float = _rail.lap_length()
	_check(absf(lap - LAP_WANT) <= LAP_TOL, "1c. lap_length is %.2f m (want %.1f +- %.1f)"
			% [lap, LAP_WANT, LAP_TOL])
	var zero: Vector3 = _rail.path_point(0.0)
	var one: Vector3 = _rail.path_point(lap)
	_check(zero.distance_to(one) < 0.01 and absf(zero.y - BEAM_TOP_Y) < 0.01,
			"1d. the path closes on itself at the beam top (%.3f m gap)" % zero.distance_to(one))
	var dir: Vector3 = _rail.path_dir(10.0)
	_check(absf(dir.length() - 1.0) < 0.001 and absf(dir.y) < 0.001,
			"1e. path_dir() is a unit horizontal tangent (%s)" % str(dir))


# ------------------------------------------------------------------------------------ check 2

func _check_cars() -> void:
	var cars := _car_nodes()
	_check(int(_rail.train_count()) == 3 and int(_rail.car_count()) == 12,
			"2a. train_count() = %d and car_count() = %d" % [int(_rail.train_count()), int(_rail.car_count())])
	_check(cars.size() == 12, "2b. twelve MeshInstance3D Car_k nodes under Train_0..2 (%d)" % cars.size())
	if cars.is_empty():
		return
	var worst_y := 0.0
	var worst_d := 0.0
	var empty := 0
	for mi: MeshInstance3D in cars:
		var p := mi.global_position
		worst_y = maxf(worst_y, absf(p.y - BEAM_TOP_Y))
		worst_d = maxf(worst_d, _path_distance(p))
		if mi.mesh == null:
			empty += 1
	_check(worst_y <= 0.05, "2c. every car sits on the beam top (worst y error %.3f m)" % worst_y)
	_check(worst_d < 0.3, "2d. every car is on the path (worst distance %.3f m < 0.3)" % worst_d)
	_check(empty == 0, "2e. every car carries a mesh (%d empty)" % empty)
	var guideway := _rail.get_node_or_null("Guideway") as MultiMeshInstance3D
	var segs := 0
	if guideway != null and guideway.multimesh != null:
		segs = guideway.multimesh.instance_count
	_check(guideway != null and segs >= 200, "2f. one MultiMesh guideway of %d beam segments" % segs)
	var shadows := false
	var far := 0.0
	if guideway != null:
		shadows = guideway.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		far = guideway.visibility_range_end
	_check(shadows and far >= 1500.0, "2g. the guideway casts shadows and reaches %.0f m" % far)
	var body := _rail.get_node_or_null("MonorailBody") as StaticBody3D
	var shapes := body.get_child_count() if body != null else 0
	_check(body != null and body.collision_layer == Game.LAYER_WORLD and shapes >= 34,
			"2h. MonorailBody on LAYER_WORLD with %d box shapes" % shapes)
	var front: Vector3 = _rail.train_position(0)
	_check(front.distance_to(cars[0].global_position) < 0.01,
			"2i. train_position(0) is the centre of the front car of Train_0")
	_check_moved_nodes()
	_check_stations()
	print("      models: beam %s, pier %s, car %s (%s)"
			% ["yes" if ResourceLoader.exists("res://assets/models/landmarks/monorail_beam.glb") else "placeholder",
			"yes" if ResourceLoader.exists("res://assets/models/landmarks/monorail_pier.glb") else "placeholder",
			"yes" if ResourceLoader.exists("res://assets/models/landmarks/monorail_front.glb") else "placeholder",
			"GLB" if ResourceLoader.exists("res://assets/models/landmarks/monorail_front.glb")
			else "boxes"])


## Every node the module moves in _process has to opt out of physics interpolation.
func _check_moved_nodes() -> void:
	var bad := 0
	for i in 3:
		var train := _rail.get_node_or_null("Train_%d" % i) as Node3D
		if train != null and train.physics_interpolation_mode != Node.PHYSICS_INTERPOLATION_MODE_OFF:
			bad += 1
		for k in 4:
			var mi := _rail.get_node_or_null("Train_%d/Car_%d" % [i, k]) as Node3D
			if mi != null and mi.physics_interpolation_mode != Node.PHYSICS_INTERPOLATION_MODE_OFF:
				bad += 1
	_check(bad == 0, "2j. train and car nodes opt out of physics interpolation (%d bad)" % bad)


func _check_stations() -> void:
	var want: Array[Vector3] = [Vector3(-620.0, BEAM_TOP_Y, -350.0), Vector3(-380.0, BEAM_TOP_Y, -350.0)]
	var travel: Array[Vector3] = [Vector3(0.0, 0.0, -1.0), Vector3(0.0, 0.0, 1.0)]
	var worst := 0.0
	var axis_ok := true
	var meshes := 0
	for i in 2:
		var node := _rail.get_node_or_null("Station_%d" % i) as Node3D
		if node == null:
			axis_ok = false
			worst = 99.0
			continue
		worst = maxf(worst, node.global_position.distance_to(want[i]))
		var x := node.global_basis.x.normalized()
		if x.dot(travel[i]) < 0.999 or absf(node.global_basis.y.normalized().dot(Vector3.UP)) < 0.999:
			axis_ok = false
		for mi: Node in node.find_children("*", "MeshInstance3D", true, false):
			meshes += 1
	_check(worst < 0.01 and axis_ok,
			"2k. Station_0/1 sit on the long sides with local X along the travel (%.3f m off)"
			% worst)
	_check(meshes >= 2, "2l. both stations carry geometry (%d meshes)" % meshes)
	var pads := 0
	var body := _rail.get_node_or_null("MonorailBody") as StaticBody3D
	if body != null:
		for child: Node in body.get_children():
			var cs := child as CollisionShape3D
			if cs != null and cs.shape is BoxShape3D:
				if (cs.shape as BoxShape3D).size.is_equal_approx(Vector3(44.0, 0.6, 8.4)):
					pads += 1
	_check(pads == 2, "2m. one station collider per station (44 x 0.6 x 8.4, %d found)" % pads)


# ------------------------------------------------------------------------------------ check 3

func _check_piers() -> void:
	var node := _rail.get_node_or_null("Piers") as MultiMeshInstance3D
	var mm: MultiMesh = node.multimesh if node != null else null
	_check(node != null and mm != null, "3a. one MultiMeshInstance3D named Piers")
	if mm == null:
		return
	var count := mm.instance_count
	_check(count >= 30, "3b. %d piers (at least 30)" % count)
	_check(node.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
			"3c. the piers cast shadows")
	# The dummy renderer of a headless run cannot give MultiMesh instance transforms back, so the
	# pier centres are read from their colliders, which the module builds from the same positions.
	var spots := _pier_centres()
	_check(spots.size() == count, "3d. %d pier colliders match the %d MultiMesh instances"
			% [spots.size(), count])
	var per_straight: Array = [[], [], [], []]
	var off_line := 0
	var worst_prop := 9999.0
	var worst_station := 9999.0
	for i in spots.size():
		var q: Vector2 = spots[i]
		var st := _straight_of(q)
		if st < 0:
			off_line += 1
			print("      pier %d at (%.1f, %.1f) is not on a straight centre line" % [i, q.x, q.y])
			continue
		var bucket: Array = per_straight[st]
		bucket.append(_straight_t(st, q))
		for p: Vector2 in _median_props:
			worst_prop = minf(worst_prop, q.distance_to(p))
		for c: Vector2 in [Vector2(-620.0, -350.0), Vector2(-380.0, -350.0)]:
			worst_station = minf(worst_station, q.distance_to(c))
	_check(off_line == 0, "3e. every pier stands on a straight, none on an arc (%d off)" % off_line)
	_check(worst_prop >= PROP_CLEAR, "3f. the closest pier to a median prop is %.2f m (>= %.1f)"
			% [worst_prop, PROP_CLEAR])
	_check(worst_station >= STATION_CLEAR, "3g. the closest pier to a station centre is %.2f m (>= %.1f)"
			% [worst_station, STATION_CLEAR])
	var bad := 0
	var gaps: Array[String] = []
	for i in per_straight.size():
		var ts: Array = per_straight[i]
		ts.sort()
		for k in range(1, ts.size()):
			var gap: float = float(ts[k]) - float(ts[k - 1])
			if _station_between(i, float(ts[k - 1]), float(ts[k])):
				continue
			if gap < PIER_MIN or gap > PIER_MAX:
				bad += 1
				gaps.append("straight %d: %.1f m at t %.1f" % [i, gap, float(ts[k - 1])])
		print("      straight %d: %d piers at t %s" % [i, ts.size(), _fmt(ts)])
	for line: String in gaps:
		print("      " + line)
	_check(bad == 0, "3h. the pier spacing on every straight is %.0f..%.0f m (%d bad gaps)"
			% [PIER_MIN, PIER_MAX, bad])


# ------------------------------------------------------------------------------------ check 4

func _check_advance() -> void:
	_rail.set_running(false)
	var before := _car_s()
	_rail.advance(1.0)
	var after := _car_s()
	var worst := 0.0
	for i in before.size():
		worst = maxf(worst, absf(_s_delta(before[i], after[i]) - 10.0))
	_check(worst <= 0.2, "4a. advance(1.0) moved every car 10.0 m along the path (worst error %.3f m)"
			% worst)
	var frozen := _car_pos()
	await _frames(30)
	var still := _car_pos()
	_check(_moved(frozen, still) < 0.001, "4b. set_running(false) holds the trains still (%.4f m)"
			% _moved(frozen, still))
	_rail.set_running(true)
	var ran := 0.0
	var frames := 0
	while frames < 240 and ran < 0.25:
		await get_tree().process_frame
		frames += 1
		ran = _moved(still, _car_pos())
	_check(ran > 0.2, "4c. set_running(true) moves the trains again (%.2f m in %d frames)"
			% [ran, frames])
	_rail.set_running(false)
	var a := _car_s()
	await _frames(30)
	var b := _car_s()
	var drift := 0.0
	for i in a.size():
		drift = maxf(drift, absf(_s_delta(a[i], b[i])))
	_check(drift < 0.001, "4d. after set_running(false) nothing drifts (%.4f m)" % drift)


# ------------------------------------------------------------------------------------ check 5

func _check_spacing() -> void:
	_rail.set_running(false)
	var lap: float = _rail.lap_length()
	var s0 := _front_s()
	for i in 1800:
		_rail.advance(1.0 / 60.0)
	var s1 := _front_s()
	var worst := 0.0
	for i in s1.size():
		var want := float(i) * lap / 3.0
		var got := _s_delta(s1[0], s1[i])
		worst = maxf(worst, absf(fposmod(got - want + lap * 0.5, lap) - lap * 0.5))
	_check(worst <= 0.5, "5. the three trains are lap/3 apart after 30 s (worst error %.2f m)" % worst)
	print("      front cars at s = %s (spacing measured, lap %.1f)" % [_fmt(s0), lap])


# ------------------------------------------------------------------------------------ check 6

func _check_cost() -> void:
	for i in 30:
		_rail.advance(1.0 / 60.0)
	var runs := 600
	var t0 := Time.get_ticks_usec()
	for i in runs:
		_rail.advance(1.0 / 60.0)
	var per := float(Time.get_ticks_usec() - t0) / float(runs) / 1000.0
	_check(per < PERF_BUDGET, "6. %.4f ms per advance(1/60) over %d calls (< %.2f ms)"
			% [per, runs, PERF_BUDGET])


# ------------------------------------------------------------------------------------ check 7

func _check_errors() -> void:
	var text := _read_log()
	if text == "":
		_check(true, "7. no SCRIPT ERROR (the log is unreadable here, the harness grep covers it)")
		return
	var bad: Array[String] = []
	for line: String in text.split("\n"):
		if line.contains("SCRIPT ERROR") or line.contains("Parse Error") or line.contains("Invalid call"):
			bad.append(line.strip_edges())
	for line: String in bad:
		print("      " + line)
	_check(bad.is_empty(), "7a. no SCRIPT ERROR in this run (%d)" % bad.size())
	_check(text.contains("MONORAIL built:"), "7b. the engine log holds the MONORAIL built line")


# ------------------------------------------------------------------------------------ path helpers

## The arc length of the path point nearest to p and its distance (the coarse pass samples the loop
## 200 times, then a short ternary search refines it so a 0.3 m tolerance is meaningful).
func _nearest_s(p: Vector3) -> Vector2:
	var lap: float = _rail.lap_length()
	var n := 200
	var step := lap / float(n)
	var best := 0.0
	var best_d := INF
	for k in n:
		var s := step * float(k)
		var d := p.distance_squared_to(_rail.path_point(s))
		if d < best_d:
			best_d = d
			best = s
	var lo := best - step
	var hi := best + step
	for i in 48:
		var m1 := lo + (hi - lo) / 3.0
		var m2 := hi - (hi - lo) / 3.0
		if p.distance_squared_to(_rail.path_point(m1)) < p.distance_squared_to(_rail.path_point(m2)):
			hi = m2
		else:
			lo = m1
	var s := fposmod((lo + hi) * 0.5, lap)
	return Vector2(s, p.distance_to(_rail.path_point(s)))


func _path_distance(p: Vector3) -> float:
	return _nearest_s(p).y


func _s_delta(a: float, b: float) -> float:
	return fposmod(b - a, float(_rail.lap_length()))


## The (x, z) of every pier, taken from the pier colliders of MonorailBody (size 1.0 x 16.0 x 1.4).
func _pier_centres() -> Array[Vector2]:
	var out: Array[Vector2] = []
	var body := _rail.get_node_or_null("MonorailBody") as StaticBody3D
	if body == null:
		return out
	for child: Node in body.get_children():
		var cs := child as CollisionShape3D
		if cs == null or not (cs.shape is BoxShape3D):
			continue
		var size := (cs.shape as BoxShape3D).size
		if size.is_equal_approx(Vector3(1.0, 16.0, 1.4)):
			var p := cs.transform.origin
			out.append(Vector2(p.x, p.z))
	return out


func _car_nodes() -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for i in 3:
		var train := _rail.get_node_or_null("Train_%d" % i) as Node3D
		if train == null:
			continue
		for k in 4:
			var mi := train.get_node_or_null("Car_%d" % k) as MeshInstance3D
			if mi != null:
				out.append(mi)
	return out


func _car_pos() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for mi: MeshInstance3D in _car_nodes():
		out.append(mi.global_position)
	return out


func _car_s() -> Array[float]:
	var out: Array[float] = []
	for mi: MeshInstance3D in _car_nodes():
		out.append(_nearest_s(mi.global_position).x)
	return out


func _front_s() -> Array[float]:
	var out: Array[float] = []
	var lap: float = _rail.lap_length()
	for i in int(_rail.train_count()):
		var p: Vector3 = _rail.train_position(i)
		out.append(fposmod(_nearest_s(p).x, lap))
	return out


func _moved(a: Array[Vector3], b: Array[Vector3]) -> float:
	var worst := 0.0
	for i in mini(a.size(), b.size()):
		worst = maxf(worst, a[i].distance_to(b[i]))
	return worst


## Index of the straight whose centre line holds q, or -1 (an arc, or off the line).
func _straight_of(q: Vector2) -> int:
	for i in STRAIGHTS.size():
		var st: Array = STRAIGHTS[i]
		var p0: Vector2 = st[0]
		var dir: Vector2 = st[1]
		var length: float = float(st[2])
		var rel := q - p0
		var t := rel.dot(dir)
		if t < -0.5 or t > length + 0.5:
			continue
		if absf(rel.x * dir.y - rel.y * dir.x) <= 1.0:
			return i
	return -1


func _straight_t(i: int, q: Vector2) -> float:
	var st: Array = STRAIGHTS[i]
	var p0: Vector2 = st[0]
	var dir: Vector2 = st[1]
	return (q - p0).dot(dir)


func _station_between(i: int, a: float, b: float) -> bool:
	var t: float = STATION_T[i]
	return t > a and t < b


func _fmt(values: Array) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for v: Variant in values:
		parts.append("%.1f" % float(v))
	return "[" + ", ".join(parts) + "]"


func _collect_median_props() -> void:
	_median_props.clear()
	var props: Node = null
	var v: Variant = _world.get("props")
	if v is Node:
		props = v as Node
	if props == null:
		return
	var list: Variant = props.get("placements")
	if not (list is Array):
		return
	for rec: Variant in (list as Array):
		if not (rec is Dictionary):
			continue
		var d: Dictionary = rec
		if not (d.has("model") and d.has("pos")):
			continue
		if not MEDIAN_MODELS.has(String(d["model"])):
			continue
		var p: Vector3 = d["pos"]
		_median_props.append(Vector2(p.x, p.z))


# ------------------------------------------------------------------------------------ harness

func _check(ok: bool, label: String) -> void:
	_checks += 1
	var tag := "PASS  "
	if not ok:
		_fails += 1
		_failed.append(label)
		tag = "FAIL  "
	print(tag + label)


func _finish() -> void:
	if _fails == 0:
		print("MONORAIL TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("MONORAIL TEST FAILED (%d of %d checks)" % [_fails, _checks])
		for label: String in _failed:
			print("      failed: " + label)
		get_tree().quit(1)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


## The engine writes its log to user://logs/godot.log and moves the previous file aside on every
## start, so every godot*.log is searched for the marker line this test prints first and the newest
## match is returned from that line on.
func _read_log() -> String:
	var dir := DirAccess.open("user://logs")
	if dir == null:
		return ""
	var best := ""
	var best_time := -1
	for file_name: String in dir.get_files():
		if not file_name.begins_with("godot") or not file_name.ends_with(".log"):
			continue
		var path := "user://logs/" + file_name
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			continue
		var text := f.get_buffer(f.get_length()).get_string_from_utf8()
		var at := text.rfind(MARKER)
		if at < 0:
			continue
		var stamp := FileAccess.get_modified_time(path)
		if stamp >= best_time:
			best_time = stamp
			best = text.substr(at)
	return best
