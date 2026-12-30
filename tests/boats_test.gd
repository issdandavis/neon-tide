extends Node3D
## Headless test for the boats module: marina spawns, planing, steering, wake and foam, the exit
## position, destruction and respawn, the two bay cruisers, and the per-frame script budget.
##
##   timeout 290 godot --headless --path . res://tests/boats_test.tscn --quit-after 40000

const BoatsScript := preload("res://scripts/boats/boats.gd")

const SPOTS: Array[Vector2] = [
	Vector2(-432.0, 325.5), Vector2(-408.0, 325.5), Vector2(-326.0, 325.5), Vector2(-228.0, 325.5),
	Vector2(935.0, -110.0), Vector2(-975.0, 350.0),
]
const HULL_HALF := 1.3
const BUDGET_IDLE := 150.0        ## microseconds per frame, hulls moored
const BUDGET_MOVE := 300.0        ## microseconds per frame, hulls under way

var _world: Node3D
var _layout: CityLayout
var _boats: Node3D
var _sim := 0.0
var _fails: Array[String] = []


func _ready() -> void:
	Engine.time_scale = 3.0
	_world = get_node("World") as Node3D
	_layout = _world.get("layout") as CityLayout
	await get_tree().physics_frame
	_boats = BoatsScript.new()
	_boats.name = "Boats"
	add_child(_boats)
	_boats.setup(_world)
	_boats.build()
	await get_tree().physics_frame
	await _run()


func _physics_process(delta: float) -> void:
	_sim += delta


# ---------------------------------------------------------------- checks

func _run() -> void:
	var t_start := Time.get_ticks_msec()

	# ---- 1. the six moored hulls settle and stay put
	print("--- 1. moored boats")
	var idle_us := 0.0
	await _wait(4.0)
	idle_us = float(_boats.get(&"avg_usec"))
	var group := get_tree().get_nodes_in_group(&"boats")
	var moored := 0
	for n: Node in group:
		if String(n.name).begins_with("Boat_"):
			moored += 1
	_check(moored == 6, "six moored boats in group boats (got %d)" % moored)
	var hulls: Array = []
	for i in SPOTS.size():
		var b := _named("Boat_%d" % i)
		if b == null:
			_check(false, "Boat_%d missing" % i)
			continue
		hulls.append(b)
		_check(b.get_parent() == _boats, "%s is a child of the boats node" % b.name)
		_check(bool(b.call(&"is_alive")), "%s is not wrecked" % b.name)
		_check(not bool(b.call(&"is_sinking")), "%s is not sinking" % b.name)
		var drift := Vector2(b.global_position.x - SPOTS[i].x, b.global_position.z - SPOTS[i].y).length()
		_check(drift < 1.5, "%s drifted %.2f m from its spot" % [b.name, drift])
	# one swell period of samples, so the bob averages out around the waterline
	var ysum := PackedFloat32Array()
	var ylow := PackedFloat32Array()
	var yhigh := PackedFloat32Array()
	var count := hulls.size()
	ysum.resize(count)
	ylow.resize(count)
	yhigh.resize(count)
	ylow.fill(99.0)
	yhigh.fill(-99.0)
	for k in 30:
		await _wait(0.2)
		for i in count:
			var h: Node3D = hulls[i]
			var y := h.global_position.y
			ysum[i] += y
			ylow[i] = minf(ylow[i], y)
			yhigh[i] = maxf(yhigh[i], y)
	for i in count:
		var h: Node3D = hulls[i]
		var y_mean := ysum[i] / 30.0
		_check(y_mean > -0.1 and y_mean < 0.8, "%s floats at y %.2f (%.2f..%.2f)" % [h.name, y_mean, ylow[i], yhigh[i]])
		_check(ylow[i] > -0.7, "%s keeps her hull up (low %.2f)" % [h.name, ylow[i]])

	# ---- 2. full throttle out to sea
	print("--- 2. planing out of the berth")
	var b0 := _named("Boat_0")
	var start := b0.global_position
	b0.set(&"engine_on", true)
	b0.set(&"throttle_in", 1.0)
	var max_speed := 0.0
	var max_y := 0.0
	var max_pitch := 0.0
	var wake_seen := false
	var foamed := false
	var t_begin := _sim
	while _sim < t_begin + 8.0:
		await get_tree().physics_frame
		if _sim > t_begin + 6.0:
			# swing to starboard on the last stretch so she does not run up the south shore
			b0.set(&"steer_in", 1.0)
		var body := b0 as RigidBody3D
		var speed := body.linear_velocity.length()
		max_speed = maxf(max_speed, speed)
		max_y = maxf(max_y, absf(b0.global_position.y))
		var fwd := -b0.global_basis.z
		max_pitch = maxf(max_pitch, rad_to_deg(absf(atan2(fwd.y, Vector2(fwd.x, fwd.z).length()))))
		if not foamed:
			var live := int(_boats.call(&"foam_live", "Boat_0"))
			if live > 0:
				foamed = true
		if not wake_seen and speed > 15.0:
			var left := b0.get_node_or_null("Wake/SternSprayL") as GPUParticles3D
			var right := b0.get_node_or_null("Wake/SternSprayR") as GPUParticles3D
			if left != null and right != null and left.emitting and right.emitting:
				wake_seen = true
	_check(bool(b0.get(&"player_control")) == false, "player_control stayed false")
	_check(max_speed > 20.0, "top speed %.1f m/s" % max_speed)
	_check(max_y < 1.2, "hull stayed within %.2f m of sea level" % max_y)
	_check(max_pitch < 20.0, "pitch peaked at %.1f deg" % max_pitch)
	var ran := Vector2(b0.global_position.x - start.x, b0.global_position.z - start.z).length()
	_check(ran > 80.0, "ran %.0f m from the berth" % ran)

	# ---- 4a. launch and wake while under way
	print("--- 4. wake and spray")
	_check(wake_seen, "stern spray follows a moving hull")
	_check(foamed, "foam trail drops quads")

	# ---- 3. steering to starboard at 12 m/s
	print("--- 3. steering")
	b0.set(&"throttle_in", 0.0)
	b0.set(&"steer_in", 0.0)
	var guard := _sim + 14.0
	while (b0 as RigidBody3D).linear_velocity.length() > 12.5 and _sim < guard:
		await get_tree().physics_frame
	b0.set(&"throttle_in", 0.35)
	b0.set(&"steer_in", 1.0)
	var f0 := (-b0.global_basis.z).normalized()
	var r0 := b0.global_basis.x.normalized()
	var steer_speed := (b0 as RigidBody3D).linear_velocity.length()
	await _wait(2.0)
	var f1 := (-b0.global_basis.z).normalized()
	var turned := rad_to_deg(acos(clampf(f0.dot(f1), -1.0, 1.0)))
	_check(turned > 12.0, "heading turned %.1f deg in 2 s from %.1f m/s" % [turned, steer_speed])
	_check(f1.dot(r0) > 0.2, "nose swung to starboard (dot %.2f)" % f1.dot(r0))
	b0.set(&"steer_in", 0.0)
	b0.set(&"throttle_in", 0.0)

	# ---- 4b. a boat at rest emits nothing
	var b2 := _named("Boat_2")
	var quiet := _silent(b2, "Boat_2")
	_check(quiet == "", "moored boat emits nothing (%s)" % quiet)
	b0.set(&"throttle_in", -1.0)
	guard = _sim + 12.0
	while _sim < guard and (b0 as RigidBody3D).linear_velocity.length() > 0.6:
		await get_tree().physics_frame
	b0.set(&"throttle_in", 0.0)
	b0.set(&"engine_on", false)
	await _wait(9.0)
	quiet = _silent(b0, "Boat_0")
	_check(quiet == "", "a stopped boat emits nothing and its trail fades (%s)" % quiet)

	# ---- 5. the exit is at sea level, clear of the hull, in open water
	print("--- 5. exit position")
	var exit_sum := 0.0
	var exit_low := 99.0
	var exit_high := -99.0
	var exit_point: Vector3 = b0.call(&"get_exit_position")
	for k in 10:
		await _wait(0.2)
		exit_point = b0.call(&"get_exit_position")
		exit_sum += exit_point.y
		exit_low = minf(exit_low, exit_point.y)
		exit_high = maxf(exit_high, exit_point.y)
	var exit_mean := exit_sum / 10.0
	var local := b0.global_transform.affine_inverse() * exit_point
	var outboard := absf(local.x) - HULL_HALF
	_check(absf(exit_mean) < 0.4, "exit at sea level (mean %.2f, %.2f..%.2f)" % [exit_mean, exit_low, exit_high])
	_check(outboard > 1.0 and outboard < 2.5, "exit %.2f m off the hull side" % outboard)
	_check(_layout.land_sdf(exit_point.x, exit_point.z) < -6.0, "exit is over open water")

	# ---- 6. destruction, sinking and respawn
	print("--- 6. destruction and respawn")
	var b1 := _named("Boat_1")
	var sank := [false]
	b1.connect(&"destroyed", func(_wreck: Node) -> void: sank[0] = true)
	var old_id := b1.get_instance_id()
	b1.call(&"apply_damage", 5000.0, null, b1.global_position, Vector3.UP, "explosion")
	await get_tree().physics_frame
	_check(sank[0], "destroyed emitted")
	_check(bool(b1.call(&"is_sinking")), "the wreck lost buoyancy")
	var deep_y := 0.0
	guard = _sim + 14.0
	while _sim < guard:
		await get_tree().physics_frame
		if is_instance_valid(b1):
			deep_y = minf(deep_y, b1.global_position.y)
	_check(deep_y < -1.0, "the wreck sank to y %.1f" % deep_y)
	var fresh: Node3D = null
	guard = _sim + 90.0
	while _sim < guard and fresh == null:
		await get_tree().physics_frame
		var candidate := _named("Boat_1")
		if candidate != null and candidate.get_instance_id() != old_id:
			fresh = candidate
	_check(fresh != null, "Boat_1 came back after the respawn delay")
	if fresh != null:
		var drift := Vector2(fresh.global_position.x - SPOTS[1].x, fresh.global_position.z - SPOTS[1].y).length()
		_check(drift < 2.0, "the replacement sits at her berth (%.2f m off)" % drift)
		_check(bool(fresh.call(&"is_alive")), "the replacement is not wrecked")
		_check(bool(fresh.call(&"is_sinking")) == false, "the replacement floats")

	# ---- 7. the cruisers keep the loop
	print("--- 7. cruisers")
	var c0 := _named("Cruiser_0")
	var c1 := _named("Cruiser_1")
	_check(c0 != null and c1 != null, "two cruisers exist")
	if c0 != null and c1 != null:
		_check(c0.global_position.distance_to(c1.global_position) > 1000.0, "cruisers start far apart")
		for c: Node3D in [c0, c1]:
			var pilot := _seated_in(c)
			_check(pilot != null, "%s has a seated pilot" % c.name)
			if pilot != null:
				_check(pilot.is_in_group(&"characters"), "%s pilot is a character" % c.name)
				_check(pilot.get(&"weapon") == null, "%s pilot carries no weapon" % c.name)
		# the controller must let go the moment the player boards, and pick the loop up again after
		c0.set(&"player_control", true)
		c0.set(&"pilot", self)
		c0.set(&"throttle_in", 0.0)
		await _wait(0.4)
		var held := float(c0.get(&"throttle_in"))
		await _wait(1.2)
		_check(absf(float(c0.get(&"throttle_in")) - held) < 0.001,
				"the cruiser controller let go when the player boarded")
		c0.set(&"player_control", false)
		c0.set(&"pilot", null)
		await _wait(1.5)
		_check(float(c0.get(&"throttle_in")) > 0.2, "the controller resumed after the player left")
		await _wait(4.0)
		var from0 := c0.global_position
		var from1 := c1.global_position
		var slowest := 99.0
		var fastest := 0.0
		var shallowest := -999.0
		print("cruisers at %s and %s" % [str(c0.global_position.round()), str(c1.global_position.round())])
		var until := _sim + 60.0
		while _sim < until:
			await get_tree().physics_frame
			for c: Node3D in [c0, c1]:
				var speed := (c as RigidBody3D).linear_velocity.length()
				slowest = minf(slowest, speed)
				fastest = maxf(fastest, speed)
				shallowest = maxf(shallowest, _layout.land_sdf(c.global_position.x, c.global_position.z))
		print("cruisers now at %s and %s" % [str(c0.global_position.round()), str(c1.global_position.round())])
		_check(c0.global_position.distance_to(from0) > 200.0,
				"Cruiser_0 covered %.0f m" % c0.global_position.distance_to(from0))
		_check(c1.global_position.distance_to(from1) > 200.0,
				"Cruiser_1 covered %.0f m" % c1.global_position.distance_to(from1))
		_check(slowest > 6.0, "cruisers stayed above 6 m/s (low %.1f)" % slowest)
		_check(fastest < 16.0, "cruisers stayed below 16 m/s (high %.1f)" % fastest)
		_check(shallowest < -5.0, "cruisers stayed in water (closest shore %.1f m)" % shallowest)

	# ---- 7b. a wrecked cruiser puts her pilot in the water and comes back
	print("--- 7b. cruiser destruction")
	var wreck := _named("Cruiser_1")
	var swimmer := _seated_in(wreck) if wreck != null else null
	if wreck != null:
		var wreck_id := wreck.get_instance_id()
		wreck.call(&"apply_damage", 5000.0, null, wreck.global_position, Vector3.UP, "explosion")
		await _wait(0.5)
		_check(swimmer != null and is_instance_valid(swimmer), "the cruiser pilot survived the blast")
		if swimmer != null and is_instance_valid(swimmer):
			_check(swimmer.get(&"seated_in") == null, "the pilot stood up in the water")
			var body := swimmer.get(&"model") as Node
			_check(body == null or body.get_parent() == swimmer, "the pilot's model came back to his body")
		var back: Node3D = null
		var wait_until := _sim + 90.0
		while _sim < wait_until and back == null:
			await get_tree().physics_frame
			var candidate := _named("Cruiser_1")
			if candidate != null and candidate.get_instance_id() != wreck_id:
				back = candidate
		_check(back != null, "Cruiser_1 came back after the respawn delay")
		if back != null:
			_check(_seated_in(back) != null, "the new cruiser carries a pilot")

	# ---- 8. script cost
	print("--- 8. script cost")
	var move_us := float(_boats.get(&"avg_usec"))
	_check(idle_us < BUDGET_IDLE, "idle cost %.1f us per frame" % idle_us)
	_check(move_us < BUDGET_MOVE, "moving cost %.1f us per frame" % move_us)
	print("boats script cost: %.1f us/frame moored, %.1f us/frame with three hulls under way"
			% [idle_us, move_us])

	# ---- 9. the module API the lead agent wires in
	print("--- 9. API")
	var anchor := _named("Boat_3")
	var near := _boats.call(&"nearest", anchor.global_position + Vector3(2.0, 0.0, 1.0)) as Node3D
	_check(near != null and near == anchor, "nearest() finds Boat_3 (got %s)" % String(near.name))
	_boats.call(&"respawn_all")
	await _wait(0.4)
	var rebuilt := get_tree().get_nodes_in_group(&"boats")
	_check(rebuilt.size() == 8, "respawn_all leaves eight boats in the group (got %d)" % rebuilt.size())
	for i in SPOTS.size():
		var b := _named("Boat_%d" % i)
		if b == null:
			_check(false, "respawn_all lost Boat_%d" % i)
			continue
		var drift := Vector2(b.global_position.x - SPOTS[i].x, b.global_position.z - SPOTS[i].y).length()
		_check(drift < 2.5, "respawn_all put Boat_%d back on its spot (%.2f m off)" % [i, drift])
	for i in 2:
		var c := _named("Cruiser_%d" % i)
		_check(c != null, "respawn_all rebuilt Cruiser_%d" % i)
		if c != null:
			_check(_seated_in(c) != null, "Cruiser_%d has a pilot again" % i)
	print("boats test ran %.1f s of simulated time in %.1f s real" % [_sim, (Time.get_ticks_msec() - t_start) / 1000.0])
	var foam_node := _boats.get_node_or_null("Foam_Boat_0") as MultiMeshInstance3D
	var mat := foam_node.material_override as ShaderMaterial if foam_node != null else null
	var uniforms := 0
	if mat != null and mat.shader != null:
		uniforms = mat.shader.get_shader_uniform_list().size()
	var wanted: Array[String] = ["now", "lifetime", "width_start", "width_end", "length_m", "strength",
			"foam_tex", "noise_tex", "tint", "light"]
	var have: Array[String] = []
	if mat != null and mat.shader != null:
		for u: Dictionary in mat.shader.get_shader_uniform_list():
			have.append(String(u["name"]))
	var missing: Array[String] = []
	for w in wanted:
		if not have.has(w):
			missing.append(w)
	_check(mat != null and missing.is_empty(), "the foam quad shader parses (%d uniforms)%s"
			% [uniforms, "" if missing.is_empty() else ", missing " + ", ".join(missing)])

	_boats.queue_free()
	await get_tree().physics_frame
	if _fails.is_empty():
		print("BOATS TEST OK")
		get_tree().quit(0)
	else:
		print("BOATS TEST FAILED: %d problem(s)" % _fails.size())
		for f: String in _fails:
			print("  - " + f)
		get_tree().quit(1)


# ---------------------------------------------------------------- helpers

func _check(ok: bool, msg: String) -> void:
	if not ok:
		_fails.append(msg)
		print("FAIL: " + msg)


func _wait(seconds: float) -> void:
	var until := _sim + seconds
	while _sim < until:
		await get_tree().physics_frame


func _named(boat_name: String) -> Node3D:
	for n: Node in get_tree().get_nodes_in_group(&"boats"):
		if String(n.name) == boat_name and n is Node3D and is_instance_valid(n):
			return n as Node3D
	return null


func _seated_in(boat: Node3D) -> Node3D:
	for n: Node in get_tree().get_nodes_in_group(&"characters"):
		if n is Node3D and n.get(&"seated_in") == boat:
			return n as Node3D
	return null


## "" when a boat is quiet, otherwise what is still running.
func _silent(boat: Node3D, boat_name: String) -> String:
	if boat == null:
		return "no boat"
	var holder := boat.get_node_or_null("Wake")
	if holder == null:
		return "no wake"
	var busy := ""
	for n: Node in holder.get_children():
		var p := n as GPUParticles3D
		if p != null and p.emitting:
			busy += String(p.name) + " "
	var quads := int(_boats.call(&"foam_live", boat_name))
	if busy != "" or quads != 0:
		return "emitting [%s], %d quads" % [busy, quads]
	return ""
