extends Node3D
## Headless acceptance test for "nothing leaves the map".
##   timeout 200 godot --headless --path . res://tests/fall_test.tscn --quit-after 30000
##
## Instances scenes/main.tscn as $World (the city builds in about 2.5 s) and runs it at Engine.time_scale 3:
##   1 the open sea is deep: the terrain stops 7 m down, and a flat sea floor takes its place,
##     inside the map and beyond its edge
##   2 the player on land stands and stays put (no false swim)
##   3 the player set down over the open sea (stepping out of a boat) swims instead of sinking
##   4 a car dropped into the open sea comes to rest on the sea floor, and the player who leaves
##     it swims up to the surface
##   5 the safety net brings back a player put far below the world

const VehicleScript := preload("res://scripts/vehicles/vehicle.gd")

var _world: Node3D
var _layout: CityLayout
var _player: Player
var _cars: Array = []
var _checks := 0
var _fails := 0
const LAND := Vector2(-1150.0, 800.0)      ## open ground west of the city

var _deep := Vector3(1000.0, 0.0, 900.0)
var _land := Vector3.ZERO
var _rng := Util.make_rng(20260214)


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print("FALL TEST start")
	Engine.time_scale = 3.0
	await _run()


func _run() -> void:
	_world = get_node_or_null("World") as Node3D
	_check(_world != null, "world: main scene is instanced as World")
	if _world == null:
		_finish()
		return
	_layout = _world.get("layout") as CityLayout
	_check(_layout != null, "world: the layout exists")
	if _layout == null:
		_finish()
		return
	# gameplay is off in the module tests, so the test makes the player itself
	var gy := _ground_at(LAND.x, LAND.y)
	_check(not is_nan(gy), "world: open ground at (%.0f, %.0f) y = %.2f" % [LAND.x, LAND.y, gy])
	if is_nan(gy):
		_finish()
		return
	_player = Player.new()
	_player.name = "Player"
	_player.configure(CharLook.random(_rng))
	add_child(_player)
	_player.teleport(Vector3(LAND.x, gy + 0.2, LAND.y), 0.0)
	await _wait(0.5)
	_check_deep()
	await _check_land()
	await _check_swim()
	await _check_car()
	await _check_net()
	_finish()


# ------------------------------------------------------------------------------------ checks

func _check_deep() -> void:
	var h := _layout.height_at(_deep.x, _deep.z)
	_check(h < -7.0, "1. the open sea at (%.0f, %.0f) is %.1f m deep" % [_deep.x, _deep.z, h])
	var q := PhysicsRayQueryParameters3D.create(Vector3(_deep.x, 50.0, _deep.z),
			Vector3(_deep.x, -60.0, _deep.z), Game.LAYER_WORLD)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	var floor_y := -100.0 if hit.is_empty() else (hit["position"] as Vector3).y
	_check(absf(floor_y + 7.5) < 0.05, "1b. ... and has a flat sea floor at y=%.2f" % floor_y)
	var far := Vector3(CityLayout.X1 + 200.0, 50.0, CityLayout.Z1 + 200.0)
	var q2 := PhysicsRayQueryParameters3D.create(far, Vector3(far.x, -60.0, far.z), Game.LAYER_WORLD)
	var hit2 := get_world_3d().direct_space_state.intersect_ray(q2)
	var far_y := -100.0 if hit2.is_empty() else (hit2["position"] as Vector3).y
	_check(absf(far_y + 7.5) < 0.05, "1c. the sea 200 m beyond the map edge has a floor too (y=%.2f)" % far_y)


func _check_land() -> void:
	_land = _player.global_position
	await _wait(1.0)
	var p := _player.global_position
	_check(_player.grounded and not _player.swimming and not _player.in_water,
			"2a. on land the player stands (grounded=%s swimming=%s in_water=%s)" % [
				_player.grounded, _player.swimming, _player.in_water])
	_check(p.distance_to(_land) < 0.2, "2b. ... and stays put (moved %.2f m)" % p.distance_to(_land))


func _check_swim() -> void:
	_player.teleport(Vector3(_deep.x, 0.6, _deep.z), 0.0)
	var lowest := 0.6
	for i in int(ceil(3.0 / _step())):
		await get_tree().physics_frame
		lowest = minf(lowest, _player.global_position.y)
	var y := _player.global_position.y
	_check(_player.swimming, "3a. the player set down over the open sea is swimming")
	_check(lowest > -3.0 and y > -1.8 and y < -0.8,
			"3b. ... and floats at the surface (y=%.2f, lowest %.2f)" % [y, lowest])


func _check_car() -> void:
	var car := _make_car(Vector3(_deep.x + 40.0, 1.0, _deep.z), Vector3.FORWARD)
	await _wait(8.0)
	if not is_instance_valid(car):
		_check(false, "4. a car dropped into the open sea rests on the sea floor (the car was freed)")
		return
	var y := car.global_position.y
	var vy := (car as RigidBody3D).linear_velocity.y
	_check(y > -9.0 and y < -4.0 and absf(vy) < 0.6,
			"4a. a car dropped into the open sea rests on the sea floor (y=%.2f, vy=%.2f)" % [y, vy])
	# the player leaves the sunken car, as after driving into the sea, and swims up
	var exit_pos: Vector3 = car.call("get_exit_position")
	_player.stand_up(exit_pos, 0.0)
	await _wait(4.0)
	var py := _player.global_position.y
	_check(_player.swimming and py > -1.8 and py < -0.8,
			"4b. the player who leaves the sunken car swims up to the surface (left at y=%.2f, now %.2f)" % [exit_pos.y, py])
	_retire(car)


func _check_net() -> void:
	_player.teleport(Vector3(_land.x, -60.0, _land.z), 0.0)
	await _wait(0.5)
	var p := _player.global_position
	_check(p.y > 0.0 and _player.grounded and Vector2(p.x - _land.x, p.z - _land.z).length() < 1.0,
			"5. the safety net returns a player put 60 m below the world to the last safe spot (now %s)" % str(p))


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
		print("FALL TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("FALL TEST FAILED (%d of %d checks)" % [_fails, _checks])
		get_tree().quit(1)


func _ground_at(x: float, z: float) -> float:
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, 200.0, z), Vector3(x, -50.0, z), Game.LAYER_WORLD)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return NAN
	return (hit["position"] as Vector3).y


func _step() -> float:
	return Engine.time_scale / float(Engine.physics_ticks_per_second)


func _wait(seconds: float) -> void:
	var frames := int(ceil(seconds / _step()))
	for i in frames:
		await get_tree().physics_frame


func _make_car(pos: Vector3, dir: Vector3) -> Node3D:
	var car := VehicleScript.create("sedan")
	car.name = "TestCar%d" % _cars.size()
	add_child(car)
	var yaw := Util.yaw_from_dir(Vector3(dir.x, 0.0, dir.z))
	car.global_transform = Transform3D(Util.yaw_basis(yaw), pos)
	car.handbrake_in = false
	car.brake_in = 0.0
	car.engine_on = false
	car.ai_controlled = false
	_cars.append(car)
	return car


func _retire(car: Node) -> void:
	_cars.erase(car)
	if is_instance_valid(car):
		car.queue_free()
