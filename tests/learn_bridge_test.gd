extends Node
## Headless regression checks for the learn bridge.
##   godot --headless --path . -- --learn-bridge --learn-test --learn-port 8891

var failed := 0
var passed := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_run()


func _ok(what: String, yes: bool, more := "") -> void:
	if yes:
		passed += 1
		print("PASS ", what)
	else:
		failed += 1
		print("FAIL ", what, " ", more)


func _run() -> void:
	_ok("learn bridge world ready", LearnBridge.active and LearnBridge._world_ready)
	await _test_modifiers()
	await _test_reward_dispatch()
	await _test_failure_terminates()
	await _test_respawn_cancelled()
	await _test_wreck_reset()
	_finish()


func _test_modifiers() -> void:
	var parsed = LearnBridge._parse_action({"discrete": 3, "jump": true, "sprint": true})
	_ok("discrete plus jump keeps jump", parsed != null and LearnBridge.want_jump, str(LearnBridge.want_jump))
	_ok("discrete plus sprint keeps sprint", LearnBridge.want_sprint, str(LearnBridge.want_sprint))
	parsed = LearnBridge._parse_action({"move": 5, "jump": true, "handbrake": true})
	_ok("move plus jump keeps jump", parsed != null and LearnBridge.want_jump)
	_ok("move plus handbrake keeps handbrake", LearnBridge.want_handbrake)


func _test_reward_dispatch() -> void:
	var reset: Dictionary = await LearnBridge._reset({"seed": 1, "task": "drive_waypoint", "reward": "walk_dest"})
	_ok("drive reset with walk_dest reward", reset.get("ok", false), str(reset.get("error")))
	_ok("requested reward is walk_dest", str(reset.get("info", {}).get("reward", "")) == "walk_dest", str(reset.get("info")))
	var prev := {"goal_dist": 20.0}
	var obs := {"goal_dist": 18.0, "in_vehicle": true, "vehicle_health": 0.5, "crashed": false}
	var walk_score: float = LearnBridge._reward(prev, obs, false, false)
	# walk_dest: (20-18)*0.1 - 0.01 = 0.19, and no vehicle-health penalty
	_ok("walk_dest reward ignores driving penalties", absf(walk_score - 0.19) < 0.0002, str(walk_score))
	LearnBridge.reward_name = "drive_waypoint"
	var drive_score: float = LearnBridge._reward(prev, obs, false, false)
	# drive: (20-18)*0.05 - 0.01 - 0.5*0.05 = 0.065
	_ok("drive_waypoint reward uses driving terms", absf(drive_score - 0.065) < 0.0002, str(drive_score))
	LearnBridge.reward_name = "stay_put"
	_ok("stay_put pays nothing", LearnBridge._reward(prev, obs, false, false) == 0.0)


func _test_failure_terminates() -> void:
	var reset: Dictionary = await LearnBridge._reset({"seed": 1, "task": "walk_dest", "reward": "walk_dest"})
	_ok("walk reset before death", reset.get("ok", false), str(reset.get("error")))
	var player := Game.player as Player
	player.apply_damage(1000.0, null, player.global_position, Vector3.UP, "test")
	_ok("player died for the failure test", not player.alive)
	var step: Dictionary = await LearnBridge._step({"action": 0})
	_ok("death step returns ok", step.get("ok", false), str(step.get("error")))
	_ok("death is terminated", bool(step.get("done", false)), str(step))
	_ok("death is not truncated", not bool(step.get("truncated", true)), str(step))
	_ok("death is marked failed", bool(step.get("info", {}).get("failed", false)), str(step.get("info")))


func _test_respawn_cancelled() -> void:
	var main: Node = Game.main
	_ok("learn death did not schedule clinic respawn", float(main.get("_respawn_t")) < 0.0, str(main.get("_respawn_t")))
	main.set("_respawn_t", 10.0)
	var reset: Dictionary = await LearnBridge._reset({"seed": 2, "task": "walk_dest"})
	_ok("reset after death succeeds", reset.get("ok", false), str(reset.get("error")))
	_ok("reset clears pending respawn", float(main.get("_respawn_t")) < 0.0, str(main.get("_respawn_t")))
	_ok("player is alive after reset", (Game.player as Player).alive)
	var before := (Game.player as Player).global_position
	var step: Dictionary = await LearnBridge._step({"action": 0})
	var after := (Game.player as Player).global_position
	_ok("later episode is not interrupted by clinic respawn", step.get("ok", false) and after.distance_to(before) < 3.0, str(after))


func _test_wreck_reset() -> void:
	var reset: Dictionary = await LearnBridge._reset({"seed": 1, "task": "drive_waypoint", "reward": "drive_waypoint"})
	_ok("drive reset before wreck", reset.get("ok", false), str(reset.get("error")))
	var car: Vehicle = LearnBridge._hero
	_ok("hero car exists", car != null and car.is_alive())
	if car != null:
		car.apply_damage(5000.0, null, car.global_position, Vector3.UP, "test")
		_ok("hero car started burning or died", (not car.is_alive()) or bool(car.get("_burning")), "alive=%s" % car.is_alive())
		if car.is_alive():
			car.explode()
		_ok("hero car exploded", not car.is_alive())
	var reset2: Dictionary = await LearnBridge._reset({"seed": 1, "task": "drive_waypoint", "reward": "drive_waypoint"})
	_ok("reset after explosion succeeds", reset2.get("ok", false), str(reset2.get("error")))
	var fresh: Vehicle = LearnBridge._hero
	_ok("reset replaces the wreck", fresh != null and is_instance_valid(fresh) and fresh.is_alive(), str(fresh))
	_ok("replacement is not burning", fresh != null and not bool(fresh.get("_burning")))
	_ok("player is back in a live car", (Game.player as Player).current_vehicle == fresh)
	var step: Dictionary = await LearnBridge._step({"action": {"throttle": 1.0, "steer": 0.0}})
	_ok("replacement car can drive", step.get("ok", false) and float(step.get("obs", {}).get("speed", 0.0)) > 1.0, str(step.get("obs", {}).get("speed")))


func _finish() -> void:
	print("LEARN TEST %d passed, %d failed" % [passed, failed])
	if failed == 0:
		print("TEST OK")
		get_tree().quit(0)
	else:
		print("TEST FAILED")
		get_tree().quit(1)
