extends Node3D
## Headless test for the seagulls module.
##   timeout 290 godot --headless --path . res://tests/seagulls_test.tscn --quit-after 30000
##
## $World is res://scenes/main.tscn (the city builds in about 2 s).  The test adds a free
## Camera3D, hands it to Game.camera, then adds the Seagulls node and checks the counts, the
## shader, that every perched gull really stands on something, the flock motion and its range
## culling, the day / night visibility, and the script cost.
##
## The headless renderer keeps no MultiMesh instance data, so the instance transforms are read
## from the Seagulls mirrors (fly_transforms / perch_transforms), which hold exactly what is
## written into the MultiMeshes.

const SeagullsScript := preload("res://scripts/ambient/seagulls.gd")
const GULL_SHADER := preload("res://shaders/seagull.gdshader")

const PIER_CENTRE := Vector3(960.0, 22.0, -200.0)
const FLOCK_BOUND := 60.0            ## pier gulls must stay this close to the flock centre
const STEP_DT := 1.0 / 60.0
const MOTION_STEPS := 180            ## 3 simulated seconds

var _world: Node3D
var _gulls: Node
var _cam: Camera3D
var _tap: ErrorTap
var _checks := 0
var _fails := 0
var _build_ms := 0
var _frame_ms := 0.0
var _rail_gulls := 0
var _ground_gulls := 0


## Counts SCRIPT ERROR lines while it is installed.
class ErrorTap extends Logger:
	var script_errors := 0
	var lines: Array[String] = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			editor_notify: bool, error_type: int, script_backtraces: Array) -> void:
		if error_type == ERROR_TYPE_SCRIPT:
			script_errors += 1
			lines.append("%s:%d %s (%s)" % [file, line, code, function])


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print("SEAGULLS TEST start")
	_run()


func _run() -> void:
	_world = get_node_or_null("World") as Node3D
	_check(_world != null, "world: the main scene is instanced as World")
	if _world == null:
		_finish()
		return
	_check(Game.main == _world, "world: Game.main is the instanced city")
	await get_tree().physics_frame
	await get_tree().physics_frame
	# a free camera over the pier: the flock there must animate, the rest must stay put
	_cam = Camera3D.new()
	_cam.name = "SeagullTestCamera"
	add_child(_cam)
	_cam.global_position = PIER_CENTRE + Vector3(-30.0, -10.0, -40.0)
	_cam.look_at(PIER_CENTRE)
	Game.camera = _cam
	Game.set_time(13.0)
	await get_tree().process_frame
	_tap = ErrorTap.new()
	OS.add_logger(_tap)
	_gulls = SeagullsScript.new()
	_gulls.name = "Seagulls"
	add_child(_gulls)
	_gulls.setup(_world)
	var t0 := Time.get_ticks_usec()
	_gulls.build()
	_build_ms = int((Time.get_ticks_usec() - t0) / 1000)
	var before: int = _gulls.flying_count()
	_gulls.build()                                     # a second build must not duplicate anything
	_check(_gulls.flying_count() == before, "0. build() is idempotent (%d flying gulls)" % before)
	_gulls.step(STEP_DT)
	_check_api()
	_check_perched()
	await _check_motion()
	_check_flap_and_sound()
	await _check_night()
	_check_errors()
	_finish()


# ----------------------------------------------------------------------------------- checks

func _check_api() -> void:
	var fly := _gulls.fly_mmi as MultiMeshInstance3D
	var perch := _gulls.perch_mmi as MultiMeshInstance3D
	var have: bool = fly != null and perch != null and fly.multimesh != null and perch.multimesh != null
	_check(have, "1a. both MultiMeshInstance3D nodes exist and hold a MultiMesh")
	if not have:
		return
	var nfly: int = _gulls.flying_count()
	var nperch: int = _gulls.perched_count()
	_check(nfly >= 36 and nfly <= 48, "1b. flying_count() = %d (36..48)" % nfly)
	_check(nperch >= 30 and nperch <= 40, "1c. perched_count() = %d (30..40)" % nperch)
	_check(_gulls.flock_count >= 5 and _gulls.flock_count <= 6, "1d. flock_count = %d (5..6)" % _gulls.flock_count)
	var fm := fly.material_override as ShaderMaterial
	var pm := perch.material_override as ShaderMaterial
	var same: bool = fm != null and pm != null and fm.shader == GULL_SHADER and pm.shader == GULL_SHADER
	_check(same, "1e. the gull shader is the material_override of both meshes")
	_check(fm == pm, "1f. the two meshes share the same material instance")
	_check(fly.multimesh.instance_count == nfly, "1g. the flying MultiMesh holds %d instances" % fly.multimesh.instance_count)
	_check(perch.multimesh.instance_count == nperch, "1h. the perched MultiMesh holds %d instances" % perch.multimesh.instance_count)
	_check(_gulls.fly_transforms.size() == nfly and _gulls.perch_transforms.size() == nperch,
			"1i. the transform mirrors match the instance counts")
	_check(fly.multimesh.is_using_custom_data(), "1j. the flying MultiMesh carries custom data (flap phase / amount)")
	var no_shadow: bool = fly.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF \
			and perch.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_check(no_shadow, "1k. shadow casting is off on both meshes")
	var big: bool = fly.custom_aabb.size.length() > 1000.0 and fly.multimesh.custom_aabb.size.length() > 1000.0
	_check(big, "1l. the flying mesh has a custom AABB (%.0f m diagonal)" % fly.custom_aabb.size.length())
	var mmis := 0
	for ch in _gulls.get_children():
		if ch is MultiMeshInstance3D:
			mmis += 1
	_check(mmis == 2, "1m. the module renders through exactly %d MultiMeshInstance3D nodes" % mmis)
	_check(_gulls.get_child_count() == 2, "1n. no per-bird nodes (%d children)" % _gulls.get_child_count())


func _check_perched() -> void:
	var perch := _gulls.perch_mmi as MultiMeshInstance3D
	if perch == null:
		_check(false, "2. perched mesh missing")
		return
	var bad := 0
	_rail_gulls = 0
	_ground_gulls = 0
	for i in _gulls.perch_transforms.size():
		var feet: Vector3 = _gulls.perch_transforms[i].origin
		var under := _ray(feet + Vector3.UP * 0.02, feet - Vector3.UP * 0.12)
		if not under.is_empty() and absf((under["position"] as Vector3).y - feet.y) <= 0.12:
			_ground_gulls += 1
			continue
		var rail := _ray(feet + Vector3.UP * 0.5, feet - Vector3.UP * 0.1)
		if not rail.is_empty() and absf((rail["position"] as Vector3).y - feet.y) <= 0.6:
			_rail_gulls += 1
			continue
		bad += 1
		if bad <= 6:
			print("      no support under (%.2f, %.2f, %.2f)" % [feet.x, feet.y, feet.z])
	_check(bad == 0, "2a. every perched gull stands on world geometry (%d on the ground, %d on railings, %d floating)"
			% [_ground_gulls, _rail_gulls, bad])
	var outside := 0
	for i in _gulls.perch_transforms.size():
		var p: Vector3 = _gulls.perch_transforms[i].origin
		if p.y < 0.1 or p.y > 4.4:
			outside += 1
	_check(outside == 0, "2b. every perch is between the sea (y 0.1) and the railing top (y 4.4)")


func _check_motion() -> void:
	var fly := _gulls.fly_mmi as MultiMeshInstance3D
	if fly == null:
		_check(false, "3. flying mesh missing")
		return
	var xf0: Array[Transform3D] = _gulls.fly_transforms.duplicate()
	var n := xf0.size()
	var near: Array[int] = []
	var far_min := 1.0e9
	for i in n:
		var p: Vector3 = xf0[i].origin
		var d := Vector2(p.x - PIER_CENTRE.x, p.z - PIER_CENTRE.z).length()
		if d < 75.0:
			near.append(i)
		else:
			far_min = min(far_min, d)
	_check(near.size() >= 6 and near.size() <= 9, "3a. %d gulls orbit the pier flock" % near.size())
	_check(far_min > 500.0, "3b. the next flock is %.0f m away" % far_min)
	var t0 := Time.get_ticks_usec()
	for k in MOTION_STEPS:
		_gulls.step(STEP_DT)
	_frame_ms = float(Time.get_ticks_usec() - t0) / (float(MOTION_STEPS) * 1000.0)
	var moved := 0
	var worst := 0.0
	var worst_i := -1
	for i in near:
		var p: Vector3 = _gulls.fly_transforms[i].origin
		if p.distance_to(xf0[i].origin) > 0.05:
			moved += 1
		var d := p.distance_to(PIER_CENTRE)
		if d > worst:
			worst = d
			worst_i = i
	_check(moved == near.size(), "3c. all %d pier gulls moved after 3 simulated seconds" % near.size())
	_check(worst <= FLOCK_BOUND, "3d. the farthest pier gull is %.1f m from the flock centre (<= %.0f m)"
			% [worst, FLOCK_BOUND])
	if worst_i >= 0:
		var b: Basis = _gulls.fly_transforms[worst_i].basis
		var ok: bool = absf(b.determinant() - 1.0) < 0.02 and b.y.length() > 0.95
		_check(ok, "3e. the instance basis is a proper rotation (det %.3f, up %.2f)" % [b.determinant(), b.y.length()])
	# 2 km away: nothing may tick
	_cam.global_position = PIER_CENTRE + Vector3(2000.0, 0.0, 0.0)
	await get_tree().process_frame
	var snap: Array[Transform3D] = _gulls.fly_transforms.duplicate()
	for k in 60:
		_gulls.step(STEP_DT)
	var changed := 0
	var worst_d := 0.0
	for i in n:
		var p: Vector3 = _gulls.fly_transforms[i].origin
		if p.distance_to(snap[i].origin) > 1.0e-5:
			changed += 1
		worst_d = max(worst_d, p.distance_to(snap[i].origin))
	_check(changed == 0, "3f. with the camera 2 km away all %d gulls keep their transforms (worst move %.6f m)"
			% [n, worst_d])
	# and back near the pier: it ticks again
	_cam.global_position = PIER_CENTRE + Vector3(-30.0, -10.0, -40.0)
	await get_tree().process_frame
	var again := 0
	for i in near:
		if _gulls.fly_transforms[i].origin.distance_to(snap[i].origin) > 1.0e-5:
			again += 1
	_check(again == near.size(), "3g. back at the pier all %d pier gulls tick again" % near.size())


func _check_flap_and_sound() -> void:
	var lo := 2.0
	var hi := -1.0
	var n: int = _gulls.fly_flap.size()
	for k in 600:                                    # 10 simulated seconds
		_gulls.step(STEP_DT)
		for i in n:
			var f: float = _gulls.fly_flap[i]
			if f < lo:
				lo = f
			if f > hi:
				hi = f
	_check(n > 0 and hi > 0.85 and lo < 0.15,
			"6a. the gulls alternate between flapping and gliding (flap amount %.2f .. %.2f)" % [lo, hi])
	var c0: int = _gulls.calls
	for k in 1200:                                   # 20 simulated seconds by day
		_gulls.step(STEP_DT)
	_check(_gulls.calls > c0, "6b. a near gull calls once in a while (%d calls in 20 s)" % (_gulls.calls - c0))


func _check_night() -> void:
	var fly := _gulls.fly_mmi as MultiMeshInstance3D
	var perch := _gulls.perch_mmi as MultiMeshInstance3D
	if fly == null or perch == null:
		_check(false, "4. meshes missing")
		return
	Game.set_time(23.0)
	await get_tree().process_frame
	await get_tree().process_frame
	_gulls.step(0.0)
	_check(not fly.visible and perch.visible,
			"4a. at 23:00 (night_factor %.2f) the flying mesh is hidden and the perched one visible"
			% Game.night_factor)
	Game.set_time(13.0)
	await get_tree().process_frame
	await get_tree().process_frame
	_gulls.step(0.0)
	_check(fly.visible and perch.visible,
			"4b. at 13:00 (night_factor %.2f) both meshes are visible" % Game.night_factor)


func _check_errors() -> void:
	if _tap != null:
		_check(_tap.script_errors == 0, "5a. no SCRIPT ERROR lines while the module ran (%d)" % _tap.script_errors)
		for l in _tap.lines.slice(0, 8):
			print("      script error: " + l)
	_check(_frame_ms < 0.1, "5b. script time %.4f ms per frame for %d steps (< 0.1 ms)"
			% [_frame_ms, MOTION_STEPS])


# ------------------------------------------------------------------------------------ helpers

func _ray(from: Vector3, to: Vector3) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to, Game.LAYER_WORLD)
	return get_world_3d().direct_space_state.intersect_ray(q)


func _check(ok: bool, label: String) -> void:
	_checks += 1
	var tag := "PASS  "
	if not ok:
		_fails += 1
		tag = "FAIL  "
	print(tag + label)


func _finish() -> void:
	if _tap != null:
		OS.remove_logger(_tap)
		_tap = null
	# a gull call may still be playing in the Sfx pool; stop it so the exit is clean
	for ch in Sfx.get_children():
		var p := ch as AudioStreamPlayer3D
		if p != null:
			p.stop()
			p.stream = null
	var nfly := 0
	var nflock := 0
	var nperch := 0
	if _gulls != null:
		nfly = _gulls.flying_count()
		nflock = _gulls.flock_count
		nperch = _gulls.perched_count()
	print("      build() %d ms, %d flying gulls in %d flocks, %d perched (%d on railings, %d on the ground)"
			% [_build_ms, nfly, nflock, nperch, _rail_gulls, _ground_gulls])
	if _fails == 0:
		print("SEAGULLS TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("SEAGULLS TEST FAILED (%d of %d checks)" % [_fails, _checks])
		get_tree().quit(1)
