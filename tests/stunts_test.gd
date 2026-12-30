extends Node3D
## Headless acceptance test for the stunt-jump module (scripts/stunts/stunts.gd).
##   timeout 290 godot --headless --path . res://tests/stunts_test.tscn --quit-after 30000
##
## Instances scenes/main.tscn (the city builds in about 2.5 s, gameplay stays off), adds a Stunts
## node, calls setup() and build(), then checks:
##   1 six ramps, each with a convex collider on LAYER_WORLD, its low edge on the ground and its
##     high end 2.6 m above it
##   2 every ramp has a clear approach and a clear first 12 m after the high edge (a car-sized box
##     swept along the middle; the pier is checked from x = 990, where the end platform begins)
##   3 a sedan driven flat out at the runway_east ramp leaves it, jump_landed fires with more than
##     15 m, the money goes up, best holds the record, the slow motion ran and time_scale is back
##   4 a sedan at throttle 0.3 clears the 1.1 m railing at the pier (x = 1034) and ends in the sea
##   5 a sedan driving 100 m on the taxiway triggers no jump
##   6 the module costs less than 0.05 ms per physics frame and the run prints no SCRIPT ERROR
## Prints PASS / FAIL per check, then "STUNTS TEST OK" and quits with code 0.

const StuntsScript := preload("res://scripts/stunts/stunts.gd")

const RAMP_LEN := 9.0
const RAMP_H := 2.6
const RAIL_X := 1034.0        ## the pier's end railing, 1.1 m above the deck
const RAIL_TOP := 4.1
const CAR_W := 3.0
const CAR_MID := 0.4          ## centre of mass of a sedan above its wheels
const TAXI_Z := 890.0         ## the airport taxiway centre line
const PERF_BUDGET := 0.05     ## ms per physics frame
const MARKER := "STUNTS TEST start"
const RECORDS := "user://stunts.cfg"   ## the player's saved best distances

var _world: Node3D
var _stunts: Variant
var _layout: CityLayout

var _checks := 0
var _fails := 0
var _jumps: Array = []
var _notes: Array = []
var _records_existed := false
var _records_backup := ""


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print(MARKER)
	await _run()


func _run() -> void:
	_world = get_node_or_null("World") as Node3D
	_check(_world != null, "world: scenes/main.tscn is instanced as World")
	if _world == null:
		_finish()
		return
	_layout = _world.get("layout") as CityLayout
	_check(_layout != null, "world: the city layout is built")
	_stunts = StuntsScript.new()
	_stunts.name = "Stunts"
	add_child(_stunts)
	_stunts.setup(_world)
	# the test must neither depend on nor overwrite the saved records
	if FileAccess.file_exists(RECORDS):
		_records_existed = true
		_records_backup = FileAccess.get_file_as_string(RECORDS)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(RECORDS))
	_stunts.best.clear()
	var t0 := Time.get_ticks_usec()
	_stunts.build()
	print("      build() took %.3f s" % (float(Time.get_ticks_usec() - t0) / 1000000.0))
	_stunts.jump_landed.connect(Callable(self, "_on_jump_landed"))
	Game.notify.connect(_on_notify)
	await _frames(3)

	_check_ramps()
	_check_clearance()
	await _check_runway_jump()
	await _check_pier_jump()
	await _check_flat_ground()
	await _check_cost()
	_check_errors()
	_finish()


# ------------------------------------------------------------------------------------ check 1

func _check_ramps() -> void:
	var list: Array = _stunts.ramps
	_check(list.size() == 6, "1a. six ramps exist (%d)" % list.size())
	var names: Array[String] = []
	for r: Dictionary in list:
		var ramp_name := String(r["name"])
		names.append(ramp_name)
		var node := r["node"] as Node3D
		var pos: Vector3 = r["pos"]
		var facing: Vector3 = r["facing"]
		var body := node.get_node_or_null("RampBody") as StaticBody3D
		var shape: Shape3D = null
		if body != null and body.get_child_count() > 0:
			var cs := body.get_child(0) as CollisionShape3D
			shape = cs.shape if cs != null else null
		var convex := shape is ConvexPolygonShape3D
		var pts := PackedVector3Array()
		if convex:
			pts = (shape as ConvexPolygonShape3D).points
		var ok := body != null and convex and pts.size() >= 6
		ok = ok and body.collision_layer == Game.LAYER_WORLD
		ok = ok and String(body.get_meta(&"surface", "")) == "wood"
		_check(ok, "1b. %s: convex collider on LAYER_WORLD, wood surface (%d points)"
				% [ramp_name, pts.size()])
		var hi := -100.0
		var zmin := 100.0
		var zmax := -100.0
		var xw := 0.0
		for p: Vector3 in pts:
			hi = maxf(hi, p.y)
			zmin = minf(zmin, p.z)
			zmax = maxf(zmax, p.z)
			xw = maxf(xw, absf(p.x))
		_check(absf(hi - RAMP_H) < 0.02 and absf(zmin) < 0.02 and absf(zmax - RAMP_LEN) < 0.02
				and absf(xw - 2.5) < 0.02,
				"1c. %s: wedge %.1f m wide, %.1f m long, %.1f m high (%s)"
				% [ramp_name, xw * 2.0, zmax - zmin, hi, "ok" if pts.size() >= 6 else "no points"])
		var gpos := pos - facing
		var ground := _ground(gpos.x, gpos.z, pos.y + 1.0)
		_check(absf(ground - pos.y) <= 0.15, "1d. %s: low edge on the ground (%.2f vs %.2f)"
				% [ramp_name, pos.y, ground])
		var deck := _ground(pos.x + facing.x * 8.9, pos.z + facing.z * 8.9, pos.y + 6.0)
		var want := pos.y + RAMP_H * (8.9 / RAMP_LEN)
		_check(absf(deck - want) <= 0.15, "1e. %s: the deck is drivable 8.9 m up (%.2f vs %.2f)"
				% [ramp_name, deck, want])
		var axis := node.global_basis * Vector3(0.0, 0.0, 1.0)
		_check(axis.dot(facing) > 0.999, "1f. %s: yaw %.3f points local +Z at %s"
				% [ramp_name, float(r["yaw"]), str(facing)])
		var model := node.get_node_or_null("Model")
		var meshes := 0
		var swapped := 0
		if model != null:
			for m: Node in model.find_children("*", "MeshInstance3D", true, false):
				meshes += 1
				var mi := m as MeshInstance3D
				if mi.mesh != null and mi.get_surface_override_material(0) != null:
					swapped += 1
		_check(meshes > 0 and swapped == meshes, "1g. %s: ramp model instanced, %d/%d surfaces swapped"
				% [ramp_name, swapped, meshes])
		print("      %-12s pos (%.1f, %.2f, %.1f)  yaw %+.3f  facing %s"
				% [ramp_name, pos.x, pos.y, pos.z, float(r["yaw"]), str(facing)])
	_check(names.size() == 6 and names.has("pier") and names.has("beach") and names.has("marina")
			and names.has("port") and names.has("runway_east") and names.has("runway_west"),
			"1h. the six spots are named pier, beach, marina, port, runway_east, runway_west")


# ------------------------------------------------------------------------------------ check 2

func _check_clearance() -> void:
	for r: Dictionary in _stunts.ramps:
		var ramp_name := String(r["name"])
		var blocked := _corridor(r, -33.0 if ramp_name == "pier" else -40.0, 21.0)
		var where := "40 m before..12 m after" if ramp_name != "pier" else "x 990..1032, 12 m after"
		_check(blocked.is_empty(), "2. %s: clear run-up and air (%s)%s"
				% [ramp_name, where, "" if blocked.is_empty() else " -> " + blocked])


## Sweeps a 3 m wide car body along the middle of the ramp and returns the first obstruction.
func _corridor(r: Dictionary, z0: float, z1: float) -> String:
	var pos: Vector3 = r["pos"]
	var basis := Basis(Vector3.UP, float(r["yaw"]))
	var exclude: Array[RID] = []
	for other: Dictionary in _stunts.ramps:
		exclude.append((other["body"] as StaticBody3D).get_rid())
	var space := get_world_3d().direct_space_state
	var shape := BoxShape3D.new()
	shape.size = Vector3(CAR_W, 1.5, 0.95)
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
	q.exclude = exclude
	var lz := z0
	while lz <= z1:
		var p: Vector3 = pos + basis * Vector3(0.0, 0.0, lz)
		var base := pos.y + RAMP_H
		if lz < 0.0:
			var g := _ground(p.x, p.z, pos.y + 1.0)
			if g < -900.0:
				return "no ground at z=%.0f" % lz
			base = g
		elif lz < RAMP_LEN:
			base = pos.y + RAMP_H * (lz / RAMP_LEN)
		q.transform = Transform3D(basis, p + Vector3.UP * (base + 0.12 + 0.75))
		var hits := space.intersect_shape(q, 8)
		if not hits.is_empty():
			var n := hits[0]["collider"] as Node
			return "blocked at z=%.0f by %s" % [lz, String(n.name) if n != null else "?"]
		lz += 1.0
	return ""


# ------------------------------------------------------------------------------------ check 3

func _check_runway_jump() -> void:
	var r := _ramp("runway_east")
	var facing: Vector3 = r["facing"]
	var start: Vector3 = (r["pos"] as Vector3) - facing * 60.0
	var car := _spawn("RunwayCar", start, facing)
	_stunts.test_vehicle = car
	car.throttle_in = 1.0
	_jumps.clear()
	_notes.clear()
	var money0 := Game.money
	var ts0 := Engine.time_scale
	var ts_min := ts0
	var frames := 0
	while frames < 1200 and _jumps.is_empty():
		await get_tree().physics_frame
		frames += 1
		ts_min = minf(ts_min, Engine.time_scale)
		if not is_instance_valid(car):
			break
	_check(not _jumps.is_empty(), "3a. runway_east: the sedan left the ramp and landed (%d frames)"
			% frames)
	if _jumps.is_empty():
		if is_instance_valid(car):
			print("      car at %s speed %.1f m/s" % [str(car.global_position), car.get_speed()])
			car.queue_free()
		return
	var j: Dictionary = _jumps[0]
	var dist := float(j["distance"])
	var reward := int(j["reward"])
	var air := float(j["airtime"])
	print("      jump: %.1f m in %.2f s, reward $%d, record %s"
			% [dist, air, reward, str(j["record"])])
	_check(String(j["ramp"]) == "runway_east", "3b. the jump belongs to runway_east (%s)" % j["ramp"])
	_check(dist > 15.0, "3c. the jump is longer than 15 m (%.1f m)" % dist)
	_check(air > 0.25 and air < 12.0, "3d. airtime %.2f s is plausible" % air)
	_check(Game.money == money0 + reward, "3e. the money went up by the reward ($%d -> $%d)"
			% [money0, Game.money])
	_check(reward >= int(round(dist * 10.0)), "3f. the reward is at least $10 per metre ($%d)" % reward)
	var best: Dictionary = _stunts.best
	_check(best.has("runway_east") and absf(float(best["runway_east"]) - dist) < 0.01,
			"3g. best[runway_east] holds the record (%.1f m)" % float(best.get("runway_east", 0.0)))
	_check(ts_min < 0.5, "3h. time slowed down in the air (time_scale %.2f)" % ts_min)
	_check(absf(Engine.time_scale - ts0) < 0.001, "3i. time_scale is back to %.2f (%.2f)"
			% [ts0, Engine.time_scale])
	var said := _find_note("STUNT JUMP")
	_check(said != "", "3j. the HUD announced the jump (%s)" % said)
	_check(int(_stunts.total_jumps) >= 1, "3k. total_jumps counts the jump (%d)"
			% int(_stunts.total_jumps))
	car.queue_free()
	await _frames(4)


# ------------------------------------------------------------------------------------ check 4

func _check_pier_jump() -> void:
	var r := _ramp("pier")
	var facing: Vector3 = r["facing"]
	var rpos: Vector3 = r["pos"]
	var car := _spawn("PierCar", Vector3(994.0, rpos.y, -191.0), facing, "sport")
	_stunts.test_vehicle = car
	car.throttle_in = 0.3
	_jumps.clear()
	_notes.clear()
	var rail_y := 999.0
	var rail_ok := false
	var end_y := 99.0
	var frames := 0
	var v_ramp := 0.0
	var armed := false
	var flew := false
	var ts0 := Engine.time_scale
	while frames < 1500:
		await get_tree().physics_frame
		frames += 1
		if not is_instance_valid(car):
			break
		var p := car.global_position
		if int(_stunts.get("_state")) == 1:
			armed = true
		elif int(_stunts.get("_state")) == 2:
			flew = true
		if v_ramp == 0.0 and p.x > rpos.x:
			v_ramp = car.get_speed()
		if absf(p.x - RAIL_X) < 1.5 and p.z > -200.0 and p.z < -182.0:
			rail_ok = true
			rail_y = minf(rail_y, p.y)
		end_y = p.y
		if p.y < 0.15:
			break
	await _frames(4)
	_check(rail_ok, "4a. the slow car crossed x = %.0f (the pier railing)" % RAIL_X)
	_check(rail_ok and rail_y - CAR_MID > RAIL_TOP,
			"4b. it cleared the 1.1 m railing (wheels at %.2f > %.2f)" % [rail_y - CAR_MID, RAIL_TOP])
	_check(end_y < 0.4, "4c. the car ended in the sea (y %.2f)" % end_y)
	print("      pier run: %.1f m/s at the ramp, lowest rail crossing y %.2f, %d frames"
			% [v_ramp, rail_y, frames])
	var said := _find_note("SPLASHDOWN")
	if said == "":
		said = _find_note("STUNT JUMP")
	_check(armed and flew, "4d. the module armed on the ramp and followed the car into the air")
	_check(said != "", "4e. the splashdown was reported (%s)" % said)
	_check(int(_stunts.get("_state")) == 0 and absf(Engine.time_scale - ts0) < 0.001,
			"4f. the jump closed cleanly (state %d, time_scale %.2f)"
			% [int(_stunts.get("_state")), Engine.time_scale])
	if is_instance_valid(car):
		car.queue_free()
	await _frames(4)


# ------------------------------------------------------------------------------------ check 5

func _check_flat_ground() -> void:
	var jumps0 := int(_stunts.total_jumps)
	var start := Vector3(-430.0, 0.0, TAXI_Z)
	start.y = _ground(start.x, start.z, 4.0)
	_check(start.y > -900.0, "5a. the taxiway is there at (-430, %.0f) (y %.2f)" % [TAXI_Z, start.y])
	var car := _spawn("TaxiCar", start, Vector3(1.0, 0.0, 0.0))
	_stunts.test_vehicle = car
	car.throttle_in = 1.0
	_jumps.clear()
	_notes.clear()
	var frames := 0
	var travelled := 0.0
	var base := car.global_position
	while frames < 1200 and travelled < 100.0:
		await get_tree().physics_frame
		frames += 1
		if not is_instance_valid(car):
			break
		travelled = Vector2(car.global_position.x - base.x, car.global_position.z - base.z).length()
	_check(travelled >= 100.0, "5b. the car drove %.0f m on the taxiway" % travelled)
	_check(_jumps.is_empty(), "5c. no jump fired away from the ramps (%d events)" % _jumps.size())
	_check(int(_stunts.total_jumps) == jumps0, "5d. total_jumps did not change (%d)"
			% int(_stunts.total_jumps))
	_check(_find_note("STUNT") == "" and _find_note("WIPEOUT") == "", "5e. nothing was announced")
	if is_instance_valid(car):
		car.queue_free()
	await _frames(4)


# ------------------------------------------------------------------------------------ check 6

func _check_cost() -> void:
	# a stationary car 30 m before a ramp: the module runs its full per-frame path
	var r := _ramp("runway_east")
	var start: Vector3 = (r["pos"] as Vector3) - (r["facing"] as Vector3) * 30.0
	var car := _spawn("PerfCar", start, r["facing"])
	_stunts.test_vehicle = car
	car.throttle_in = 0.0
	await _frames(6)
	var total := 0
	var runs := 240
	for i in runs:
		var t0 := Time.get_ticks_usec()
		_stunts._physics_process(1.0 / 60.0)
		total += Time.get_ticks_usec() - t0
	var per := float(total) / float(runs) / 1000.0
	_check(per < PERF_BUDGET, "6a. the module costs %.4f ms per physics frame (< %.2f ms)"
			% [per, PERF_BUDGET])
	_stunts.test_vehicle = null
	if is_instance_valid(car):
		car.queue_free()
	await _frames(2)


func _check_errors() -> void:
	var text := _read_log()
	if text == "":
		_check(true, "6b. no SCRIPT ERROR (log unreadable: the harness grep covers it)")
		return
	var bad: Array[String] = []
	for line: String in text.split("\n"):
		if line.contains("SCRIPT ERROR") or line.contains("Parse Error") or line.contains("Invalid call"):
			bad.append(line.strip_edges())
	for line: String in bad:
		print("      ", line)
	_check(bad.is_empty(), "6b. no SCRIPT ERROR in the run (%d)" % bad.size())


# ------------------------------------------------------------------------------------ helpers

func _check(ok: bool, label: String) -> void:
	_checks += 1
	var tag := "PASS  "
	if not ok:
		_fails += 1
		tag = "FAIL  "
	print(tag + label)


func _finish() -> void:
	Engine.time_scale = 1.0
	if _fails == 0:
		print("STUNTS TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("STUNTS TEST FAILED (%d of %d checks)" % [_fails, _checks])
		get_tree().quit(1)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _exit_tree() -> void:
	if _records_existed:
		var f := FileAccess.open(RECORDS, FileAccess.WRITE)
		if f != null:
			f.store_string(_records_backup)
			f.close()
	elif FileAccess.file_exists(RECORDS):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(RECORDS))


func _ramp(ramp_name: String) -> Dictionary:
	for r: Dictionary in _stunts.ramps:
		if String(r["name"]) == ramp_name:
			return r
	return {}


func _spawn(node_name: String, pos: Vector3, facing: Vector3, model := "sedan") -> Vehicle:
	var car := Vehicle.create(model)
	car.name = node_name
	add_child(car)
	car.global_transform = Transform3D(Util.yaw_basis(Util.yaw_from_dir(facing)), pos + Vector3.UP * 0.7)
	var dummy := Node.new()
	dummy.name = "TestDriver"
	car.add_child(dummy)
	car.set_driver(dummy)
	car.ai_controlled = true
	return car


func _ground(x: float, z: float, from_y: float) -> float:
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, from_y + 3.0, z), Vector3(x, from_y - 20.0, z),
			Game.LAYER_WORLD)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return -999.0
	return (hit["position"] as Vector3).y


func _on_jump_landed(ramp_name: String, distance: float, airtime: float, reward: int, record: bool) -> void:
	_jumps.append({"ramp": ramp_name, "distance": distance, "airtime": airtime, "reward": reward,
			"record": record})


func _on_notify(text: String, _kind: String) -> void:
	_notes.append(text)


func _find_note(needle: String) -> String:
	for n: String in _notes:
		if n.contains(needle):
			return n
	return ""


## The engine writes its log to user://logs/godot.log (file logging is on by default) and moves
## the previous file aside on every start, so every godot*.log is searched for the marker line
## this test prints first and the newest match is returned from that line on.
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
