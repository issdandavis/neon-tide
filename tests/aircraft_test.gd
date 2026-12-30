extends Node3D
## Headless acceptance test for the aircraft module.
##   timeout 240 godot --headless --path . res://tests/aircraft_test.tscn --quit-after 6000
##
## The scene holds a large ground slab (layer WORLD) plus one plane, one helicopter and one boat,
## each with the placeholder visuals the craft build themselves. Simulation runs at 120 Hz with
## time_scale 2, so a 60 Hz frame carries two 1/60 s physics steps and the whole run fits inside
## --quit-after 6000.

const RUNWAY := Vector3(-300.0, 3.6, 240.0)
const HELI_PAD := Vector3(-900.0, 3.1, -300.0)
const SEA := Vector3(3000.0, 0.4, 0.0)

var _sim := 0.0
var _fails := 0

var plane: RigidBody3D
var heli: RigidBody3D
var boat: RigidBody3D
var _plane_crashes := 0
var _plane_landings := 0
var _boat_destroyed := 0


func _ready() -> void:
	plane = $Plane
	heli = $Helicopter
	boat = $Boat
	plane.crashed.connect(_on_plane_crashed)
	plane.landed.connect(_on_plane_landed)
	boat.destroyed.connect(_on_boat_destroyed)
	Engine.physics_ticks_per_second = 120
	Engine.time_scale = 2.0
	Engine.max_fps = 60
	_run.call_deferred()


func _physics_process(delta: float) -> void:
	_sim += delta
	if _sim > 180.0:
		print("FAIL  watchdog: simulation ran past 180 s")
		get_tree().quit(1)


func _on_plane_crashed(_craft: Node, _pos: Vector3) -> void:
	_plane_crashes += 1


func _on_plane_landed(_craft: Node) -> void:
	_plane_landings += 1


func _on_boat_destroyed(_craft: Node) -> void:
	_boat_destroyed += 1


# ---------------------------------------------------------------- harness

func wait_sim(seconds: float) -> void:
	var target := _sim + seconds
	var guard := 0
	while _sim < target:
		await get_tree().physics_frame
		guard += 1
		if guard > 30000:
			return


func check(ok: bool, label: String) -> void:
	if ok:
		print("PASS  ", label)
	else:
		print("FAIL  ", label)
		_fails += 1


func place(body: RigidBody3D, pos: Vector3, yaw_deg: float, v := Vector3.ZERO) -> void:
	body.global_transform = Transform3D(Basis(Vector3.UP, deg_to_rad(yaw_deg)), pos)
	body.linear_velocity = v
	body.angular_velocity = Vector3.ZERO


func forward_of(body: Node3D) -> Vector3:
	return -body.global_transform.basis.z


func bank_deg(body: Node3D) -> float:
	var up := body.global_transform.basis.y
	return rad_to_deg(acos(clampf(up.dot(Vector3.UP), -1.0, 1.0)))


func heading_of(body: Node3D) -> float:
	var f := forward_of(body)
	return Util.yaw_from_dir(Vector3(f.x, 0.0, f.z))


func pitch_deg(body: Node3D) -> float:
	return rad_to_deg(asin(clampf(forward_of(body).y, -1.0, 1.0)))


# ---------------------------------------------------------------- tests

func _run() -> void:
	print("AIRCRAFT TEST START: %d Hz physics, time_scale %.1f" % [Engine.physics_ticks_per_second, Engine.time_scale])
	await wait_sim(0.3)
	await test_plane_idle()
	await test_plane_takeoff()
	await test_plane_trim()
	await test_plane_crash()
	await test_helicopter()
	await test_boat()
	if _fails == 0:
		print("AIRCRAFT TEST OK")
		get_tree().quit(0)
	else:
		print("AIRCRAFT TEST FAILED: ", _fails, " check(s)")
		get_tree().quit(1)


## (1) engine off, nobody aboard: the plane sits still on its wheels and reports a landing.
func test_plane_idle() -> void:
	plane.player_control = false
	plane.engine_on = false
	plane.throttle = 0.0
	plane.pitch_in = 0.0
	plane.roll_in = 0.0
	plane.yaw_in = 0.0
	plane.brake_in = 0.0
	place(plane, RUNWAY, 0.0)
	await wait_sim(1.0)
	var start: Vector3 = plane.global_position
	await wait_sim(4.0)
	var drift: Vector3 = plane.global_position - start
	var moved := Vector3(drift.x, 0.0, drift.z).length()
	check(plane.on_ground and moved < 1.2 and plane.global_position.y > 2.0 and _plane_landings >= 1,
		"plane idle: on_ground=%s drift=%.2f m rpm=%.2f y=%.2f landed_signals=%d" % [plane.on_ground, moved, plane.rpm, plane.global_position.y, _plane_landings])


## (2) full throttle from a standstill, rotate above 30 m/s, climb to 10 m altitude, then top speed.
func test_plane_takeoff() -> void:
	place(plane, RUNWAY, 0.0)
	plane.engine_on = true
	plane.throttle = 1.0
	plane.pitch_in = 0.0
	plane.brake_in = 0.0
	await wait_sim(0.2)
	var start: Vector3 = plane.global_position
	var t0 := _sim
	var rotated := false
	var roll := -1.0
	var liftoff_t := -1.0
	var alt10_t := -1.0
	var top := 0.0
	while _sim - t0 < 45.0:
		if not rotated and plane.airspeed > 30.0:
			rotated = true
			plane.pitch_in = 1.0
		if rotated and plane.airspeed > 34.0:
			plane.pitch_in = 0.45
		top = max(top, plane.airspeed)
		if liftoff_t < 0.0 and not plane.on_ground:
			liftoff_t = _sim - t0
			roll = (plane.global_position - start).length()
		if alt10_t < 0.0 and plane.altitude >= 10.0:
			alt10_t = _sim - t0
			break
		await get_tree().physics_frame
	check(roll >= 0.0 and roll < 350.0,
		"plane take-off: ground roll %.1f m, liftoff at %.1f s, %.1f m/s" % [roll, liftoff_t, top])
	check(alt10_t >= 0.0 and alt10_t < 25.0,
		"plane climb: 10 m altitude at %.1f s (limit 25 s)" % alt10_t)
	# level flight at full throttle: proves the thrust/drag calibration
	plane.pitch_in = 0.0
	plane.throttle = 1.0
	place(plane, Vector3(0.0, 300.0, 0.0), 0.0, Vector3.FORWARD * 60.0)
	await wait_sim(0.3)
	var t1 := _sim
	top = plane.airspeed
	while _sim - t1 < 10.0:
		top = max(top, plane.airspeed)
		await get_tree().physics_frame
	check(top > 70.0,
		"plane top speed: %.1f m/s at full throttle (spec ~%.0f, stall %.0f)" % [top, plane.spec["max_speed"], plane.spec["stall_speed"]])


## (3) released level at 60 m/s with no input: stays roughly level.
func test_plane_trim() -> void:
	plane.throttle = 0.25
	plane.engine_on = true
	plane.pitch_in = 0.0
	plane.roll_in = 0.0
	plane.yaw_in = 0.0
	plane.brake_in = 0.0
	place(plane, Vector3(0.0, 300.0, 0.0), 0.0, Vector3.FORWARD * 60.0)
	await wait_sim(0.5)
	var alt0: float = plane.altitude
	var speed_min: float = plane.airspeed
	var speed_max: float = plane.airspeed
	var bank_max := 0.0
	var drift_max := 0.0
	var t0 := _sim
	while _sim - t0 < 10.0:
		drift_max = max(drift_max, absf(plane.altitude - alt0))
		bank_max = max(bank_max, bank_deg(plane))
		speed_min = min(speed_min, plane.airspeed)
		speed_max = max(speed_max, plane.airspeed)
		await get_tree().physics_frame
	check(drift_max < 20.0 and bank_max < 25.0,
		"plane trim: 10 s level, altitude drift %.1f m, bank %.1f deg, speed %.1f..%.1f m/s" % [drift_max, bank_max, speed_min, speed_max])


## (4) dropped from 150 m: emits crashed once and freezes.
func test_plane_crash() -> void:
	_plane_crashes = 0
	plane.engine_on = false
	plane.throttle = 0.0
	plane.pitch_in = 0.0
	plane.roll_in = 0.0
	place(plane, Vector3(0.0, 150.0, 0.0), 0.0)
	var t0 := _sim
	while _plane_crashes == 0 and _sim - t0 < 20.0:
		await get_tree().physics_frame
	await wait_sim(0.5)
	check(_plane_crashes == 1 and plane.freeze and not plane.is_alive(),
		"plane crash: signals=%d frozen=%s alive=%s after %.1f s" % [_plane_crashes, plane.freeze, plane.is_alive(), _sim - t0])


## (5) collective climbs, hover hold holds, yaw turns, nose-down flies forward.
func test_helicopter() -> void:
	heli.player_control = false
	heli.engine_on = true
	heli.collective_in = 0.0
	heli.pitch_in = 0.0
	heli.roll_in = 0.0
	heli.yaw_in = 0.0
	place(heli, HELI_PAD, 0.0)
	await wait_sim(1.0)
	var y0: float = heli.global_position.y
	var t_climb := _sim
	while _sim - t_climb < 1.6:
		heli.collective_in = 0.72
		await get_tree().physics_frame
	var climb: float = heli.linear_velocity.y
	var gained: float = heli.global_position.y - y0
	check(climb > 1.0 and gained > 2.0,
		"heli climb: collective 0.72 -> vs %.2f m/s, +%.1f m" % [climb, gained])
	# release the lever: the altitude hold takes over
	await wait_sim(3.5)
	var worst := 0.0
	var t0 := _sim
	while _sim - t0 < 5.0:
		worst = max(worst, absf(heli.linear_velocity.y))
		await get_tree().physics_frame
	check(worst <= 0.5, "heli hover hold: worst vertical speed %.2f m/s over 5 s" % worst)
	# yaw input turns the nose
	var h0 := heading_of(heli)
	var t1 := _sim
	while _sim - t1 < 2.0:
		heli.yaw_in = 1.0
		await get_tree().physics_frame
	heli.yaw_in = 0.0
	var turned := rad_to_deg(absf(wrapf(heading_of(heli) - h0, -PI, PI)))
	check(turned > 45.0, "heli yaw: turned %.0f deg in 2 s (target ~100 deg/s)" % turned)
	# nose down with full collective: translational lift has to beat the drag curve
	heli.pitch_in = -1.0
	var t2 := _sim
	while _sim - t2 < 10.0:
		heli.collective_in = 1.0
		heli.pitch_in = -1.0
		await get_tree().physics_frame
	heli.pitch_in = 0.0
	check(heli.airspeed > 30.0,
		"heli forward: %.1f m/s after 10 s nose down (spec top ~%.0f)" % [heli.airspeed, heli.spec["max_speed"]])


## (6) floats at rest, reaches 15 m/s under power, steering turns it, health 0 sinks it.
func test_boat() -> void:
	boat.player_control = false
	boat.engine_on = true
	boat.throttle_in = 0.0
	boat.steer_in = 0.0
	place(boat, SEA, 0.0)
	await wait_sim(3.0)
	var sum_y := 0.0
	var samples := 0
	var min_y := 99.0
	var max_y := -99.0
	var t0 := _sim
	while _sim - t0 < 5.0:
		var y: float = boat.global_position.y
		sum_y += y
		samples += 1
		min_y = min(min_y, y)
		max_y = max(max_y, y)
		await get_tree().physics_frame
	var mean_y := sum_y / float(max(samples, 1))
	check(absf(mean_y) <= 0.15,
		"boat float: mean y %.3f m (swell %.2f..%.2f, draft target %.2f)" % [mean_y, min_y, max_y, 0.3])
	var t1 := _sim
	var reached := -1.0
	var top := 0.0
	while _sim - t1 < 8.0:
		boat.throttle_in = 1.0
		top = max(top, boat.linear_velocity.length())
		if reached < 0.0 and boat.linear_velocity.length() >= 15.0:
			reached = _sim - t1
		await get_tree().physics_frame
	check(reached >= 0.0 and reached < 8.0,
		"boat throttle: 15 m/s after %.1f s, top %.1f m/s (spec ~30)" % [reached, top])
	var h0 := heading_of(boat)
	var t2 := _sim
	while _sim - t2 < 3.0:
		boat.throttle_in = 1.0
		boat.steer_in = 1.0
		await get_tree().physics_frame
	var turned := rad_to_deg(absf(wrapf(heading_of(boat) - h0, -PI, PI)))
	var speed_now := boat.linear_velocity.length()
	boat.steer_in = 0.0
	check(turned > 40.0, "boat steering: turned %.0f deg in 3 s at %.1f m/s" % [turned, speed_now])
	# health zero: destroyed, buoyancy off, sinks and freezes
	boat.apply_damage(1000.0, null, boat.global_position, Vector3.UP, "bullet")
	var t3 := _sim
	while not boat.freeze and _sim - t3 < 15.0:
		await get_tree().physics_frame
	check(_boat_destroyed == 1 and boat.freeze and boat.global_position.y < 0.0,
		"boat destroyed: signals=%d sinking_to=%.1f m frozen=%s alive=%s" % [_boat_destroyed, boat.global_position.y, boat.freeze, boat.is_alive()])
