extends Node3D
## Headless acceptance test for the knockdown module.
##   timeout 290 godot --headless --path . res://tests/knockdown_test.tscn --quit-after 40000
##
## Instances scenes/main.tscn as $World (the city builds in about 2.5 s), creates Knockdown, calls
## setup($World) and runs the city at Engine.time_scale 3:
##   1 the knockable set is large and complete
##   2 a car at 12 m/s tears a hydrant off: loose body, geyser and sound, the car slows down
##   3 thresholds: 2 m/s leaves a hydrant, a trash can at 4 m/s comes loose
##   4 solid props (bollard, bus stop) never come loose
##   5 a lamp post at 14 m/s topples and lies down
##   6 an explosion knocks the props around it
##   7 lifetime: loose bodies shrink away and the node count comes back
##   8 script time per frame inside the budget

const KnockdownScript := preload("res://scripts/props/knockdown.gd")
const VehicleScript := preload("res://scripts/vehicles/vehicle.gd")

var _world: Node3D
var _kd: Node3D
var _props: Variant
var _layout: CityLayout
var _graph: RoadGraph
var _checks := 0
var _fails := 0
var _cars: Array = []
var _solid_grid := {}          # Vector2i 20 m cell -> Array[Vector3] of solid placements
var _knock_grid := {}          # Vector2i 20 m cell -> Array of [Vector3, min speed] for knockable ones
var _last_delta := 0.0
var _debug_drive := false
var _idle_us := 0.0
var _busy_us := 0.0


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print("KNOCKDOWN TEST start")
	Engine.time_scale = 3.0
	await _run()


func _physics_process(delta: float) -> void:
	_last_delta = delta


func _run() -> void:
	_world = get_node_or_null("World") as Node3D
	_check(_world != null, "world: main scene is instanced as World")
	if _world == null:
		_finish()
		return
	_props = _world.get("props")
	_check(_props != null, "world: the props are built")
	_layout = _world.get("layout") as CityLayout
	if _layout != null:
		_graph = _layout.graph
	if _props == null:
		_finish()
		return
	_kd = KnockdownScript.new()
	_kd.name = "Knockdown"
	add_child(_kd)
	_kd.setup(_world)
	await _wait(0.3)
	print("      physics delta %.4f s (time scale %.1f)" % [_last_delta, Engine.time_scale])
	_build_solid_grid()

	_check_table()
	await _check_idle_cost()
	await _check_hydrant_hit()
	await _check_thresholds()
	await _check_solid()
	await _check_lamp_topple()
	await _check_explosion()
	await _check_lifetime()
	_check_cost()
	_finish()


# ------------------------------------------------------------------------------------ checks

func _check_table() -> void:
	var pl: Array = _props.placements
	var by_model := {}
	var knockable := 0
	for p: Dictionary in pl:
		var m: String = p["model"]
		if not KnockdownScript.TABLE.has(m) or bool(p.get("taken", false)):
			continue
		knockable += 1
		by_model[m] = int(by_model.get(m, 0)) + 1
	var hydrants := int(by_model.get("hydrant", 0))
	var lamps := int(by_model.get("street_lamp", 0)) + int(by_model.get("street_lamp_double", 0))
	print("      knockable: %d props, %d hydrants, %d lamps, %d models" % [knockable, hydrants, lamps, by_model.size()])
	var keys: Array = by_model.keys()
	keys.sort()
	for m: String in keys:
		print("        %-20s %d" % [m, int(by_model[m])])
	_check(knockable > 1500, "1a. more than 1500 knockable props (%d)" % knockable)
	_check(hydrants > 100, "1a. more than 100 hydrants (%d)" % hydrants)
	_check(lamps > 100, "1a. more than 100 street lamps (%d)" % lamps)
	var missing: Array = []
	for m: String in KnockdownScript.TABLE:
		var total := int(_props.instance_count(m))
		if total <= 0:
			missing.append(m + " (not in the city)")
			continue
		if int(by_model.get(m, 0)) != total:
			missing.append("%s %d of %d" % [m, int(by_model.get(m, 0)), total])
	_check(missing.is_empty(), "1b. every model in the table is indexed %s" % str(missing))
	_check(int(_kd.knockable_count) == knockable, "1c. the module indexed %d of %d" % [int(_kd.knockable_count), knockable])


func _check_idle_cost() -> void:
	var car := _make_car(_hydrant_spot()["pos"] + Vector3.UP * 120.0, Vector3.RIGHT, 25.0)
	var s: Dictionary = await _measure(40)
	_idle_us = float(s["avg_us"])
	_retire(car)
	_check(_idle_us < 100.0, "8a. idle scan of a moving vehicle costs %.1f us per frame (< 100)" % _idle_us)


## A car at 12 m/s knocks a hydrant off its base.
func _check_hydrant_hit() -> void:
	var spot := _open_spot("hydrant", 12.0)
	_check(not spot.is_empty(), "2a. found a hydrant with a clear 10 m approach")
	if spot.is_empty():
		return
	var index: int = spot["index"]
	var base: Vector3 = spot["pos"]
	var car := _make_car(spot["car"], spot["dir"], 0.0)
	await _wait(0.35)
	car.linear_velocity = (spot["dir"] as Vector3) * 12.0
	var t := 0.0
	var slowest := 12.0
	var took := false
	while t < 2.0:
		await get_tree().physics_frame
		_hold(car, spot["dir"], 12.0)
		t += _step()
		slowest = minf(slowest, car.linear_velocity.length())
		if bool((_props.placements[index] as Dictionary)["taken"]):
			took = true
			break
	car.throttle_in = 0.0
	_check(took, "2b. the hydrant is taken within %.2f s of simulation" % t)
	if not took:
		_retire(car)
		return
	var body := _find_loose("hydrant", base, 12.0)
	_check(body != null, "2c. a loose hydrant body exists within 12 m")
	if body == null:
		print("      DEBUG loose=%d at %s" % [int(_kd.loose_count()), str(base)])
		print("        children=", _world.find_children("Loose_*", "RigidBody3D", true, false).size(),
				" api=", _kd.loose_bodies().size())
	_check(bool(_kd.geyser_running()), "2d. the geyser is running")
	var parts := 0
	for n: Node in _kd.find_children("*", "GPUParticles3D", true, false):
		if (n as GPUParticles3D).emitting:
			parts += 1
	_check(parts >= 2, "2e. %d particle systems are emitting" % parts)
	var loops := 0
	for n: Node in _kd.find_children("*", "AudioStreamPlayer3D", true, false):
		if (n as AudioStreamPlayer3D).playing:
			loops += 1
	_check(loops >= 1, "2f. %d geyser loop sound nodes are playing" % loops)
	await _wait(0.3)
	var speed: float = car.linear_velocity.length()
	_check(speed < 12.0 * 0.95, "2g. the car is slower: %.2f m/s (%.0f%%)" % [speed, 100.0 * speed / 12.0])
	print("      car speed 12.00 -> %.2f m/s, slowest before the hit %.2f" % [speed, slowest])
	_retire(car)


func _check_thresholds() -> void:
	# 2 m/s is below the hydrant's 5 m/s
	var spot := _open_spot("hydrant", 2.0)
	if spot.is_empty():
		_check(false, "3a. found a hydrant for the low-speed test")
		return
	var hydrant: int = spot["index"]
	var car := _make_car(spot["car"], spot["dir"], 2.0)
	await _drive(car, spot["dir"], 2.0, 5.0)
	_check(not bool((_props.placements[hydrant] as Dictionary)["taken"]),
			"3a. a hydrant survives a 2.0 m/s car")
	_retire(car)
	# 4 m/s is above the trash can's 2.5 m/s
	spot = _open_spot("trash_can", 4.0)
	if spot.is_empty():
		_check(false, "3b. found a trash can with a clear approach")
		return
	var can: int = spot["index"]
	car = _make_car(spot["car"], spot["dir"], 4.0)
	_debug_drive = true
	await _drive(car, spot["dir"], 4.0, 4.0)
	_debug_drive = false
	_check(bool((_props.placements[can] as Dictionary)["taken"]), "3b. a trash can comes loose at 4.0 m/s")
	print("      DEBUG can at %s car at %s d=%.2f speed=%.2f" % [str(spot["pos"]), str(car.global_position),
			car.global_position.distance_to(spot["pos"]), car.linear_velocity.length()])
	_retire(car)


func _check_solid() -> void:
	for model: String in ["bollard", "bus_stop"]:
		var spot := _open_spot(model, 30.0)
		if spot.is_empty():
			_check(false, "4. found a %s with a clear approach" % model)
			continue
		var index: int = spot["index"]
		var car := _make_car(spot["car"], spot["dir"], 0.0)
		await _wait(0.35)
		car.linear_velocity = (spot["dir"] as Vector3) * 30.0
		await _drive(car, spot["dir"], 30.0, 1.0)
		_check(not bool((_props.placements[index] as Dictionary)["taken"]),
				"4. a %s stays solid at 30 m/s" % model)
		_retire(car)


func _check_lamp_topple() -> void:
	var spot := _open_spot("street_lamp", 14.0)
	_check(not spot.is_empty(), "5a. found a lamp post with a clear 10 m approach")
	if spot.is_empty():
		return
	var index: int = spot["index"]
	var base: Vector3 = spot["pos"]
	var nl: Node = _world.get("night_lights")
	var head := base
	var nearest := 1.0e18
	for l: Dictionary in _props.lamps:
		var q: Vector3 = l["pos"]
		var dq := Vector2(q.x - base.x, q.z - base.z).length_squared()
		if dq < nearest:
			nearest = dq
			head = q
	var pool0 := _pool_at(nl, head)
	var car := _make_car(spot["car"], spot["dir"], 0.0)
	await _wait(0.35)
	car.linear_velocity = (spot["dir"] as Vector3) * 14.0
	var t := 0.0
	while t < 2.0 and not bool((_props.placements[index] as Dictionary)["taken"]):
		await get_tree().physics_frame
		_hold(car, spot["dir"], 14.0)
		t += _step()
	car.throttle_in = 0.0
	_check(bool((_props.placements[index] as Dictionary)["taken"]), "5b. the lamp post is taken")
	_retire(car)
	var body := _find_loose("street_lamp", base, 15.0)
	if body == null:
		body = _find_loose("street_lamp_double", base, 15.0)
	_check(body != null, "5c. the loose lamp exists")
	if body == null:
		return
	var worst := 90.0
	t = 0.0
	while t < 4.0:
		await get_tree().physics_frame
		t += _step()
		var up: Vector3 = body.global_transform.basis.y.normalized()
		worst = minf(worst, rad_to_deg(asin(clampf(absf(up.y), 0.0, 1.0))))
		if worst <= 30.0:
			break
	_check(worst <= 30.0, "5d. the lamp lies down: up axis %.0f deg from horizontal after %.2f s" % [worst, t])
	await _wait(1.6)
	var pool1 := _pool_at(nl, head)
	_check(pool0 > 40.0 and pool1 < pool0 * 0.2, "5e. the baked pool of light under the lamp goes out (%.0f -> %.0f)" % [pool0, pool1])


## Brightness (0..300) of the baked street-light map under a lamp head.
func _pool_at(nl: Node, at: Vector3) -> float:
	var tex := nl.get("light_map") as ImageTexture if nl != null else null
	if tex == null:
		return -1.0
	var img := tex.get_image()
	var x := int((at.x - CityLayout.X0) / 2.0)
	var y := int((at.z - CityLayout.Z0) / 2.0)
	if x < 0 or y < 0 or x >= img.get_width() or y >= img.get_height():
		return -1.0
	var c := img.get_pixel(x, y)
	return (c.r + c.g + c.b) * 100.0


func _check_explosion() -> void:
	var spot := _cluster()
	_check(not spot.is_empty(), "6a. found a cluster of at least four knockable props")
	if spot.is_empty():
		return
	var pos: Vector3 = spot["pos"]
	var near: Array = spot["near"]
	var before := 0
	for i: int in near:
		if bool((_props.placements[i] as Dictionary)["taken"]):
			before += 1
	Fx.explosion(pos, 8.0, 200.0, null)
	var after := 0
	for i: int in near:
		if bool((_props.placements[i] as Dictionary)["taken"]):
			after += 1
	var knocked := after - before
	_check(knocked >= 2, "6b. the explosion knocked %d of the %d props within 5 m" % [knocked, near.size()])
	var s: Dictionary = await _measure(40)
	_busy_us = float(s["avg_us"])
	print("      pile-up: %d loose bodies, %.1f us per frame" % [int(s["loose"]), _busy_us])


func _check_lifetime() -> void:
	_kd.lifetime = 6.0
	var loose_before := int(_kd.loose_count())
	var nodes_before := get_tree().get_node_count()
	print("      lifetime 6.0 s: %d loose bodies, %d nodes" % [loose_before, nodes_before])
	_check(loose_before > 0, "7a. loose bodies exist before the lifetime pass")
	await _wait(9.0)
	var nodes_after := get_tree().get_node_count()
	var loose_after := int(_kd.loose_count())
	var bodies := _world.find_children("Loose_*", "RigidBody3D", true, false)
	_check(loose_after == 0, "7b. every loose body is freed (%d left)" % loose_after)
	_check(bodies.is_empty(), "7c. no Loose_* node is left in the world (%d)" % bodies.size())
	_check(nodes_after <= nodes_before, "7d. node count is back: %d -> %d" % [nodes_before, nodes_after])


func _check_cost() -> void:
	_check(_busy_us < 400.0, "8b. pile-up costs %.1f us per frame (< 400)" % _busy_us)
	var s: Dictionary = _kd.stats()
	print("      module: %d frames, avg %.1f us, peak %.1f us, idle %.1f us" % [
			int(s["frames"]), float(s["avg_us"]), float(s["peak_us"]), _idle_us])
	_check(float(s["peak_us"]) < 8000.0, "8c. worst frame %.0f us (< 8 ms)" % float(s["peak_us"]))


# ------------------------------------------------------------------------------------ helpers

func _check(ok: bool, text: String) -> void:
	_checks += 1
	if ok:
		print("PASS  ", text)
	else:
		_fails += 1
		print("FAIL  ", text)


func _finish() -> void:
	for car: Node in _cars:
		if is_instance_valid(car):
			car.queue_free()
	if _fails == 0:
		print("KNOCKDOWN TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("KNOCKDOWN TEST FAILED (%d of %d checks)" % [_fails, _checks])
		get_tree().quit(1)


func _step() -> float:
	return Engine.time_scale / float(Engine.physics_ticks_per_second)


func _wait(seconds: float) -> void:
	var frames := int(ceil(seconds / _step()))
	for i in frames:
		await get_tree().physics_frame


## Holds a car at `speed` along `dir` with the engine. (Overwriting linear_velocity on every tick is not
## an option: a VehicleBody3D whose velocity is set each frame sinks onto its belly and stops.)
func _hold(car: Node3D, dir: Vector3, speed: float) -> void:
	var d := Vector3(dir.x, 0.0, dir.z).normalized()
	var v: float = (car as RigidBody3D).linear_velocity.dot(d)
	car.engine_on = true
	car.throttle_in = clampf((speed - v) * 0.6, -1.0, 1.0)


func _drive(car: Node3D, dir: Vector3, speed: float, seconds: float) -> void:
	var d := Vector3(dir.x, 0.0, dir.z).normalized()
	var frames := int(ceil(seconds / _step()))
	var start := car.global_position
	for i in frames:
		await get_tree().physics_frame
		if not is_instance_valid(car):
			return
		_hold(car, d, speed)
		if _debug_drive and i % 20 == 0:
			print("        drive %d: %s moved %.2f" % [i, str(car.global_position), car.global_position.distance_to(start)])


func _measure(frames: int) -> Dictionary:
	await _wait(0.1)
	_kd.reset_stats()
	for i in frames:
		await get_tree().physics_frame
	return _kd.stats()


func _make_car(pos: Vector3, dir: Vector3, speed: float) -> Node3D:
	var car := VehicleScript.create("sedan")
	car.name = "TestCar%d" % _cars.size()
	add_child(car)
	var yaw := Util.yaw_from_dir(Vector3(dir.x, 0.0, dir.z))
	car.global_transform = Transform3D(Util.yaw_basis(yaw), pos)
	car.handbrake_in = false
	car.brake_in = 0.0
	car.engine_on = false
	car.ai_controlled = false
	if speed > 0.0:
		car.linear_velocity = Vector3(dir.x, 0.0, dir.z).normalized() * speed
	_cars.append(car)
	return car


func _retire(car: Node) -> void:
	_cars.erase(car)
	if is_instance_valid(car):
		car.queue_free()


func _find_loose(model: String, near: Vector3, radius: float) -> Node3D:
	for n: Node in _kd.loose_bodies():
		var b := n as Node3D
		if b == null:
			continue
		if String(b.get_meta(&"knock_model", "")) != model:
			continue
		if b.global_position.distance_to(near) <= radius:
			return b
	return null


func _hydrant_spot() -> Dictionary:
	var pl: Array = _props.placements
	for p: Dictionary in pl:
		if p["model"] == "hydrant":
			return {"index": 0, "pos": p["pos"]}
	return {"pos": Vector3.ZERO}


## A placement of `model` with 10 m of level ground to approach from. Nothing that would stop a car
## driving at `speed` may sit on the approach: solid props, and knockable ones that need more speed.
func _open_spot(model: String, speed: float) -> Dictionary:
	var pl: Array = _props.placements
	for relax in 2:
		var tried := 0
		for i in pl.size():
			var p: Dictionary = pl[i]
			if p["model"] != model:
				continue
			if bool(p.get("taken", false)):
				continue
			tried += 1
			if tried > 1500:
				break
			var base: Vector3 = p["pos"]
			for k in 24:
				var a := TAU * float(k) / 24.0
				var dir := Vector3(cos(a), 0.0, sin(a))
				var car_pos := base - dir * 10.0
				if not _level(car_pos, base.y):
					continue
				if relax == 0 and not _clear(base, dir, speed):
					continue
				return {"index": i, "pos": base, "car": car_pos, "dir": dir}
	return {}


## Level ground under `p`, at most 0.6 m off `y0`.
func _level(p: Vector3, y0: float) -> bool:
	var space := _world.get_world_3d().direct_space_state
	if space == null:
		return false
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 25.0, p - Vector3.UP * 25.0)
	q.collision_mask = Game.LAYER_WORLD
	q.collide_with_areas = false
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return false
	var at: Vector3 = hit["position"]
	return absf(at.y - y0) < 0.6 and Vector2(at.x - p.x, at.z - p.z).length() < 3.0


## True when nothing that stops a car at `speed` sits on the 10 m approach from `base - dir * 10` to `base`.
func _clear(base: Vector3, dir: Vector3, speed: float) -> bool:
	var from := base - dir * 10.0
	var seg := base - from
	var l2 := maxf(seg.length_squared(), 0.001)
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			var key := Vector2i(floori(base.x / 20.0) + dx, floori(base.z / 20.0) + dz)
			if _solid_grid.has(key):
				for q: Vector3 in _solid_grid[key]:
					if _on_line(q, from, seg, l2):
						return false
			if _knock_grid.has(key):
				for e: Array in _knock_grid[key]:
					if float(e[1]) > speed - 0.5 and _on_line(e[0], from, seg, l2):
						return false
	# no building either: a wall on the line would deflect the car
	var side := Vector3(-dir.z, 0.0, dir.x)
	for i in 11:
		var c := from + seg * (float(i) / 10.0)
		for k: float in [-1.3, 0.0, 1.3]:
			var q := c + side * k
			if _props._in_building(q.x, q.z):
				return false
	return true


func _on_line(q: Vector3, from: Vector3, seg: Vector3, l2: float) -> bool:
	var t := clampf((q - from).dot(seg) / l2, 0.0, 1.0)
	var near := from + seg * t
	if Vector2(q.x - near.x, q.z - near.z).length() < 2.2:
		return true
	return Vector2(q.x - from.x, q.z - from.z).length() < 3.0


func _build_solid_grid() -> void:
	for p: Dictionary in _props.placements:
		var pos: Vector3 = p["pos"]
		var key := Vector2i(floori(pos.x / 20.0), floori(pos.z / 20.0))
		var model: String = p["model"]
		var knockable: bool = KnockdownScript.TABLE.has(model)
		var grid: Dictionary = _knock_grid if knockable else _solid_grid
		if not grid.has(key):
			grid[key] = []
		var list: Array = grid[key]
		if knockable:
			list.append([pos, float((KnockdownScript.TABLE[model] as Vector2).y)])
		else:
			list.append(pos)

## A spot with at least four knockable props within 5 m, and their indices.
func _cluster() -> Dictionary:
	var pl: Array = _props.placements
	var cells := {}
	for i in pl.size():
		var p: Dictionary = pl[i]
		if not KnockdownScript.TABLE.has(p["model"]) or bool(p.get("taken", false)):
			continue
		var pos: Vector3 = p["pos"]
		var key := Vector2i(floori(pos.x / 5.0), floori(pos.z / 5.0))
		if not cells.has(key):
			cells[key] = []
		var list: Array = cells[key]
		list.append(i)
	for i in pl.size():
		var p: Dictionary = pl[i]
		if not KnockdownScript.TABLE.has(p["model"]) or bool(p.get("taken", false)):
			continue
		var pos: Vector3 = p["pos"]
		var near: Array = []
		for dz in range(-1, 2):
			for dx in range(-1, 2):
				var key := Vector2i(floori(pos.x / 5.0) + dx, floori(pos.z / 5.0) + dz)
				if not cells.has(key):
					continue
				for j: int in cells[key]:
					var q: Vector3 = (pl[j] as Dictionary)["pos"]
					if (q - pos).length() <= 5.0:
						near.append(j)
		if near.size() >= 4:
			return {"pos": pos, "near": near}
	return {}
