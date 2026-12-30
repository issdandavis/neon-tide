extends Node
## LearnBridge (autoload): Gym-style reset/step for any AI, JSON lines on 127.0.0.1.
## Inert unless Godot gets `-- --learn-bridge`. The normal game never opens a socket.
## Protocol: learn/README.md (whbt-learn/1), same wire as White Hat, Black Tricks.

const PROTOCOL := "whbt-learn/1"
const GAME_ID := "neon-tide"
const DISCRETE := [
	[0.0, 0.0], [0.0, -1.0], [0.7071, -0.7071], [1.0, 0.0], [0.7071, 0.7071],
	[0.0, 1.0], [-0.7071, 0.7071], [-1.0, 0.0], [-0.7071, -0.7071],
]
const TASKS := {
	"walk_dest": {
		"arrive_m": 2.5, "max_steps": 80, "dt": 0.25, "reward": "walk_dest",
		"goal_name": "the next corner of Av. Central", "along_m": 18.0, "drive": false,
	},
	"walk_campus": {
		"arrive_m": 2.5, "max_steps": 80, "dt": 0.25, "reward": "walk_dest",
		"goal_name": "the next corner of Av. Central", "along_m": 18.0, "drive": false,
	},
	"drive_waypoint": {
		"arrive_m": 8.0, "max_steps": 120, "dt": 0.25, "reward": "drive_waypoint",
		"goal_name": "the waypoint on Av. Central", "along_m": 70.0, "drive": true,
	},
}

var active := false
var port := 8870
var speed := 8.0
var task := "walk_dest"
var reward_name := "walk_dest"
var steps := 0
var seed_used := 1
var prev_obs := {}
var episode_done := false
var episode_ready := false
var crashed := false
var start_health := 1000.0

var stick := Vector2.ZERO
var want_enter := false
var want_exit := false
var want_jump := false
var want_sprint := false
var want_handbrake := false
var drive_throttle := 0.0
var drive_steer := 0.0
var use_car_axes := false

var goal := Vector3.ZERO
var start_pos := Vector3.ZERO
var start_yaw := 0.0
var spec: Dictionary = {}

var _server: TCPServer
var _peer: StreamPeerTCP
var _bytes := PackedByteArray()
var _busy := false
var _world_ready := false
var _hero: Vehicle


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var args := OS.get_cmdline_user_args()
	if not "--learn-bridge" in args:
		set_process(false)
		return
	active = true
	port = int(_arg(args, "--learn-port", "8870"))
	speed = maxf(0.1, float(_arg(args, "--learn-speed", "8")))
	task = _canon_task(_arg(args, "--learn-task", "walk_dest"))
	spec = TASKS[task]
	reward_name = str(spec["reward"])
	_server = TCPServer.new()
	var e := _server.listen(port, "127.0.0.1")
	if e != OK:
		printerr("LEARN_BRIDGE_LISTEN_FAILED port=%d err=%d" % [port, e])
		get_tree().quit(3)
		return
	print("LEARN_BRIDGE_READY port=%d backend=godot protocol=%s game=%s" % [port, PROTOCOL, GAME_ID])
	_boot_world()


func _boot_world() -> void:
	for i in 3600:
		await get_tree().process_frame
		if Game.player != null and Game.main != null and Game.hud != null:
			_world_ready = true
			_prepare_session()
			if "--learn-test" in OS.get_cmdline_user_args():
				var tester: Node = load("res://tests/learn_bridge_test.gd").new()
				tester.name = "LearnBridgeTest"
				add_child(tester)
			return
	printerr("LEARN_BRIDGE_WORLD_FAILED")
	get_tree().quit(4)


func _prepare_session() -> void:
	Game.settings["quality"] = 0
	Game.apply_settings()
	if Game.hud != null and Game.hud.is_menu_open():
		Game.hud.show_title(false)
		if Game.main != null and Game.main.has_method("_on_start_requested"):
			Game.main.call("_on_start_requested")
	var player := Game.player as Player
	if player != null:
		player.controls_enabled = true
		if player.rig != null:
			player.rig.set_mode(CameraRig.Mode.FOOT)
	get_tree().paused = true
	print("LEARN_BRIDGE_WORLD_READY")


static func _arg(args: PackedStringArray, name: String, def: String) -> String:
	for i in args.size():
		if args[i] == name and i + 1 < args.size():
			return args[i + 1]
		if args[i].begins_with(name + "="):
			return args[i].substr(name.length() + 1)
	return def


static func _canon_task(name: String) -> String:
	if name == "walk_campus" or name == "walk" or name == "":
		return "walk_dest"
	if TASKS.has(name):
		return name
	return "walk_dest"


func apply_to_player(player: Player, _delta: float) -> void:
	if want_exit and player.current_vehicle != null:
		player.exit_vehicle()
		want_exit = false
	if want_enter and player.current_vehicle == null:
		_try_enter(player)
		want_enter = false
	if player.current_vehicle is Vehicle:
		var car := player.current_vehicle as Vehicle
		if use_car_axes:
			car.throttle_in = drive_throttle
			car.steer_in = drive_steer
		else:
			_steer_toward(car, stick)
		car.brake_in = 0.0
		car.handbrake_in = want_handbrake
		car.horn_on = false
		player.anim.steer = car.steer_in
		return
	var mag := stick.length()
	if mag > 0.08:
		player.wish_dir = Vector3(stick.x, 0.0, stick.y).normalized()
		player.wish_speed = (Character.SPRINT_SPEED if want_sprint else Character.JOG_SPEED) * clampf(mag, 0.0, 1.0)
		player.face_dir = player.wish_dir
	else:
		player.wish_dir = Vector3.ZERO
		player.wish_speed = 0.0
		player.face_dir = Vector3.ZERO
	if want_jump and player.grounded and not player.swimming:
		player.jump_requested = true
	want_jump = false
	player.aiming = false


func _steer_toward(car: Vehicle, world_stick: Vector2) -> void:
	if world_stick.length() < 0.05:
		car.throttle_in = 0.0
		car.steer_in = 0.0
		return
	var desired := Vector3(world_stick.x, 0.0, world_stick.y)
	var fwd := -car.global_basis.z
	fwd.y = 0.0
	if fwd.length() < 0.01:
		fwd = Vector3.FORWARD
	fwd = fwd.normalized()
	var right := car.global_basis.x
	right.y = 0.0
	right = right.normalized()
	var throttle := clampf(desired.dot(fwd), -1.0, 1.0)
	# Vehicle steer_in is positive for left; basis.x is the car's right.
	var steer := clampf(-desired.dot(right) * 1.6, -1.0, 1.0)
	if throttle < 0.15 and desired.dot(fwd) < 0.4:
		throttle = 0.55
	car.throttle_in = throttle
	car.steer_in = steer


func _try_enter(player: Player) -> void:
	var best: Node3D = null
	var best_d := Player.INTERACT_RANGE + 1.5
	var p := player.global_position
	for n: Node in get_tree().get_nodes_in_group("vehicles"):
		var n3 := n as Node3D
		if n3 == null:
			continue
		var d := p.distance_to(n3.global_position)
		if d < best_d:
			best_d = d
			best = n3
	if best != null:
		player.enter_vehicle(best)


func _process(_delta: float) -> void:
	if not active:
		return
	if _server.is_connection_available():
		var c := _server.take_connection()
		if _peer != null and _peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			c.put_data(("{\"ok\":false,\"error\":{\"code\":\"busy\",\"message\":\"one client at a time\"}}\n").to_utf8_buffer())
			c.disconnect_from_host()
		else:
			_peer = c
			_peer.set_no_delay(true)
			_bytes = PackedByteArray()
	if _peer == null or _busy:
		return
	_peer.poll()
	if _peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		_peer = null
		return
	var n := _peer.get_available_bytes()
	if n > 0:
		var r := _peer.get_partial_data(n)
		if r[0] == OK:
			_bytes.append_array(r[1])
	var i := _bytes.find(10)
	if i < 0:
		return
	var line := _bytes.slice(0, i).get_string_from_utf8().strip_edges()
	_bytes = _bytes.slice(i + 1)
	if line == "":
		return
	_handle(line)


func _handle(line: String) -> void:
	var jp := JSON.new()
	var req = jp.data if jp.parse(line) == OK else null
	var out := {}
	if typeof(req) != TYPE_DICTIONARY:
		out = _fail("bad_json", "Send one JSON object per line.")
		req = {}
	else:
		var cmd := str(req.get("cmd", req.get("action", "")))
		match cmd:
			"hello":
				out = _hello()
			"spaces":
				out = {"ok": true, "spaces": _spaces()}
			"reset":
				_busy = true
				out = await _reset(req)
				_busy = false
			"step":
				_busy = true
				out = await _step(req)
				_busy = false
			"observe":
				out = _observe_reply()
			"close":
				out = {"ok": true, "bye": true}
			_:
				out = _fail("bad_cmd", "Unknown cmd. Use hello, spaces, reset, step, observe, close.")
		if req.has("id"):
			out["id"] = req["id"]
	if _peer != null:
		_peer.put_data((JSON.stringify(out, "", true) + "\n").to_utf8_buffer())
	if typeof(req) == TYPE_DICTIONARY and str(req.get("cmd", "")) == "close":
		_peer.disconnect_from_host()
		_peer = null


func _hello() -> Dictionary:
	return {
		"ok": true, "protocol": PROTOCOL, "backend": "godot", "game": GAME_ID,
		"task": task, "reward": reward_name, "speed": speed,
		"cmds": ["hello", "spaces", "reset", "step", "observe", "close"],
		"notes": "JSON lines on 127.0.0.1. reset first. step {action}. Headless with --learn-bridge.",
	}


func _spaces() -> Dictionary:
	return {
		"task": task,
		"observation": {
			"kind": "dict",
			"vector": {"shape": [12], "dtype": "float32", "low": -1.0, "high": 1.0},
			"text": "a short English line",
			"fields": ["x", "z", "y", "yaw", "goal", "goal_dx", "goal_dz", "goal_dist",
				"health", "wanted", "in_vehicle", "speed", "text", "vector", "nearby"],
		},
		"action": {
			"discrete": {"n": 9, "names": ["stay", "north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]},
			"continuous": {"shape": [2], "low": -1.0, "high": 1.0, "meaning": "stick [x, z] in world metres: +x east, +z south"},
			"json": "an int 0..8, or {\"stick\": [x, z]}, or {\"discrete\": n}, or {\"throttle\": t, \"steer\": s, \"enter\": true, \"exit\": true}",
		},
		"tasks": ["walk_dest", "walk_campus", "drive_waypoint"],
		"rewards": ["walk_dest", "walk_campus", "drive_waypoint", "sparse_arrive", "stay_put"],
	}


func _reset(req: Dictionary) -> Dictionary:
	if not _world_ready or Game.player == null:
		return _fail("not_ready", "The city is still loading. Try reset again.")
	if req.has("task"):
		var t := str(req.get("task"))
		if not TASKS.has(t) and t != "walk" and t != "walk_campus":
			return _fail("bad_task", "unknown task '%s'" % t)
		task = _canon_task(t)
		spec = TASKS[task]
		reward_name = str(spec["reward"])
	if req.has("reward"):
		var requested := str(req.get("reward"))
		if not _known_reward(requested):
			return _fail("bad_reward", "unknown reward '%s'" % requested)
		reward_name = requested
	seed_used = int(req.get("seed", 1))
	await _reset_episode()
	steps = 0
	episode_done = false
	crashed = false
	prev_obs = observation()
	return {"ok": true, "obs": prev_obs, "reward": 0.0, "done": false, "truncated": false, "info": _info(false)}


func _reset_episode() -> void:
	get_tree().paused = false
	var player := Game.player as Player
	var main: Node = Game.main
	Game.set_wanted(0)
	_cancel_gameplay_respawn()
	if player.current_vehicle != null:
		player.exit_vehicle()
	if not player.alive:
		player.respawn(player.global_position, player.facing)
	player.health = player.max_health
	player.armor = 0.0
	_hero = _find_hero_car()
	_place_course(main)
	_quiet_traffic()
	_restore_hero()
	if bool(spec.get("drive", false)):
		await _place_drive(player)
	else:
		if _hero != null:
			_park_hero_aside()
		player.teleport(start_pos, start_yaw)
		if player.rig != null:
			player.rig.yaw = start_yaw
			player.rig.set_mode(CameraRig.Mode.FOOT)
	stick = Vector2.ZERO
	use_car_axes = false
	want_enter = false
	want_exit = false
	want_jump = false
	want_sprint = false
	want_handbrake = false
	for i in 8:
		await get_tree().physics_frame
	episode_ready = true
	get_tree().paused = true


func _place_course(main: Node) -> void:
	var layout: CityLayout = main.get("layout")
	# Walk stays on the Av. Central sidewalk. Drive uses Av. Las Palmas: the monorail
	# station sits on the Av. Central median and blocks a car placed at the spawn kerb.
	var hint := Vector3(-620.0, 0.0, -340.0)
	if bool(spec.get("drive", false)):
		hint = Vector3(-740.0, 0.0, -400.0)
	var spot: Dictionary = main.call("_kerb_spot", hint, 0.35 if bool(spec.get("drive", false)) else 0.55, 1.0)
	var edge: RoadGraph.Edge = spot["edge"]
	var s0: float = float(spot["s"])
	var along: float = float(spec.get("along_m", 18.0))
	var s1 := clampf(s0 + along, 4.0, edge.length - 4.0)
	var c0: Vector2 = layout.graph.edge_point(edge, s0)
	var c1: Vector2 = layout.graph.edge_point(edge, s1)
	var side := 1.0
	var kerb0 := c0 + edge.right * (edge.half + 1.2) * side
	var kerb1 := c1 + edge.right * (edge.half + 1.2) * side
	var y0 := layout.graph.edge_y(edge, s0) + CityLayout.SIDEWALK_H + 0.05
	var y1 := layout.graph.edge_y(edge, s1) + CityLayout.SIDEWALK_H + 0.05
	start_pos = Vector3(kerb0.x, y0, kerb0.y)
	start_yaw = float(spot["yaw"])
	if bool(spec.get("drive", false)):
		var road_y := layout.graph.edge_y(edge, s0) + 0.7
		start_pos = Vector3(c0.x, road_y, c0.y)
		goal = Vector3(c1.x, layout.graph.edge_y(edge, s1) + 0.4, c1.y)
		var d: Vector2 = edge.dir
		start_yaw = Util.yaw_from_dir(Vector3(d.x, 0.0, d.y))
	else:
		goal = Vector3(kerb1.x, y1, kerb1.y)


func _cancel_gameplay_respawn() -> void:
	var main: Node = Game.main
	if main != null:
		main.set("_respawn_t", -1.0)


func _known_reward(name: String) -> bool:
	return name in ["walk_dest", "walk_campus", "drive_waypoint", "sparse_arrive", "stay_put"]


func _restore_hero() -> void:
	if _hero != null and is_instance_valid(_hero) and _hero.is_alive():
		_hero.repair()
		_hero.health = _hero.max_health
		return
	if _hero != null and is_instance_valid(_hero):
		var player := Game.player as Player
		if player != null and player.current_vehicle == _hero:
			player.exit_vehicle()
		_hero.name = "HeroCarWreck"
		_hero.queue_free()
	_hero = Vehicle.create("sport", Color(0.93, 0.36, 0.10))
	_hero.name = "HeroCar"
	Game.main.add_child(_hero)
	var traffic: Variant = Game.main.get("traffic")
	if traffic != null and traffic.get("foreign_vehicles") is Array:
		(traffic.get("foreign_vehicles") as Array).append(_hero)
	# Let queue_free finish so the next lookup does not keep the wreck.
	# The caller waits on physics frames after placing the car.


func _place_drive(player: Player) -> void:
	if _hero == null or not is_instance_valid(_hero) or not _hero.is_alive():
		_restore_hero()
	_hero.health = _hero.max_health
	_hero.linear_velocity = Vector3.ZERO
	_hero.angular_velocity = Vector3.ZERO
	_hero.global_transform = Transform3D(Util.yaw_basis(start_yaw), start_pos)
	_hero.throttle_in = 0.0
	_hero.steer_in = 0.0
	_hero.handbrake_in = false
	start_health = _hero.health
	for i in 20:
		await get_tree().physics_frame
	player.enter_vehicle(_hero)
	if player.rig != null:
		player.rig.set_mode(CameraRig.Mode.VEHICLE)


func _park_hero_aside() -> void:
	if _hero == null:
		return
	_hero.linear_velocity = Vector3.ZERO
	_hero.angular_velocity = Vector3.ZERO
	_hero.global_position = start_pos + Vector3(8.0, 0.4, 0.0)
	_hero.throttle_in = 0.0
	_hero.steer_in = 0.0
	_hero.handbrake_in = true


func _quiet_traffic() -> void:
	var main: Node = Game.main
	if main == null:
		return
	var traffic: Variant = main.get("traffic")
	if traffic != null:
		traffic.set("enabled", false)
	# Parked and AI cars sitting on the training lane would pin the hero car in place.
	var mid := (start_pos + goal) * 0.5
	for n: Node in get_tree().get_nodes_in_group("vehicles"):
		var car := n as Vehicle
		if car == null or car == _hero or str(car.name) == "HeroCar":
			continue
		if car.global_position.distance_to(start_pos) < 80.0 or car.global_position.distance_to(goal) < 40.0 or car.global_position.distance_to(mid) < 50.0:
			if traffic != null and traffic.has_method("release"):
				traffic.call("release", car)
			car.queue_free()


func _find_hero_car() -> Vehicle:
	if Game.main == null:
		return null
	var n := Game.main.get_node_or_null("HeroCar")
	if n is Vehicle:
		return n as Vehicle
	for v: Node in get_tree().get_nodes_in_group("vehicles"):
		if v is Vehicle and str(v.name) == "HeroCar":
			return v as Vehicle
	return null


func _step(req: Dictionary) -> Dictionary:
	if not episode_ready:
		return _fail("not_ready", "Send reset first.")
	if episode_done:
		return _fail("episode_done", "The episode is over. Send reset.")
	var parsed = _parse_action(req.get("action", req.get("act", 0)))
	if parsed == null:
		return _fail("bad_action", "action must be an int, [x, z], {stick:[x,z]} or {discrete:n}")
	get_tree().paused = false
	var sim_s: float = float(spec.get("dt", 0.25)) * speed
	var frames := maxi(1, int(round(sim_s * 60.0)))
	for i in frames:
		await get_tree().physics_frame
	steps += 1
	var obs := observation()
	var arrived := float(obs["goal_dist"]) <= float(spec["arrive_m"])
	var failed := _failed(obs)
	# Failures end the episode. Truncation is only the step limit.
	var terminated := arrived or failed
	var trunc := (not terminated) and steps >= int(spec["max_steps"])
	episode_done = terminated or trunc
	var reward := _reward(prev_obs, obs, arrived, failed)
	prev_obs = obs
	stick = Vector2.ZERO
	use_car_axes = false
	get_tree().paused = true
	return {"ok": true, "obs": obs, "reward": reward, "done": terminated, "truncated": trunc, "info": _info(arrived, failed)}


func _failed(obs: Dictionary) -> bool:
	var player := Game.player as Player
	if player == null:
		return true
	if not player.alive or player.health <= 0.0:
		return true
	if bool(spec.get("drive", false)):
		if crashed:
			return true
		if _hero != null and is_instance_valid(_hero):
			if not _hero.is_alive():
				crashed = true
				return true
			if _hero.health < start_health - 80.0:
				crashed = true
				return true
			if _hero.global_basis.y.dot(Vector3.UP) < 0.25:
				crashed = true
				return true
		if player.current_vehicle == null and steps > 2:
			return true
	else:
		if player.in_water or player.swimming:
			return true
	return false


func _observe_reply() -> Dictionary:
	if not episode_ready:
		return _fail("not_ready", "Send reset first.")
	return {"ok": true, "obs": observation(), "reward": 0.0, "done": episode_done, "truncated": false, "info": _info(false)}


func observation() -> Dictionary:
	var player := Game.player as Player
	var p := player.global_position if player != null else start_pos
	var yaw := player.facing if player != null else start_yaw
	var vel := Vector3.ZERO
	var in_vehicle := false
	var veh_health := 1.0
	var speed_ms := 0.0
	if player != null and player.current_vehicle != null and is_instance_valid(player.current_vehicle):
		in_vehicle = true
		var body := player.current_vehicle as Node3D
		p = body.global_position
		yaw = Util.yaw_from_dir(-body.global_basis.z)
		var rb := body as RigidBody3D
		if rb != null:
			vel = rb.linear_velocity
			speed_ms = vel.length()
		var h: Variant = body.get("health")
		var mh: Variant = body.get("max_health")
		if h is float and mh is float and float(mh) > 0.0:
			veh_health = clampf(float(h) / float(mh), 0.0, 1.0)
	elif player != null:
		vel = player.velocity
		speed_ms = Vector3(vel.x, 0.0, vel.z).length()
	var dx := goal.x - p.x
	var dz := goal.z - p.z
	var dist := Vector2(dx, dz).length()
	var arrived := dist <= float(spec.get("arrive_m", 2.5))
	var left := maxi(0, int(spec.get("max_steps", 80)) - steps)
	var vec := [
		clampf(p.x / 2000.0, -1.0, 1.0), clampf(p.z / 2000.0, -1.0, 1.0), clampf(yaw / PI, -1.0, 1.0),
		clampf(dx / 100.0, -1.0, 1.0), clampf(dz / 100.0, -1.0, 1.0), clampf(dist / 100.0, -1.0, 1.0),
		sin(yaw), cos(yaw), stick.x, stick.y, 1.0 if arrived else 0.0, float(left) / float(spec.get("max_steps", 80)),
	]
	var mode := "driving" if in_vehicle else "on foot"
	var text := "You are %s in San Verano, %.1f m from %s. Goal is %.1f m east and %.1f m south of you. Health %.0f, wanted %d." % [
		mode, dist, str(spec.get("goal_name", "the goal")), dx, dz,
		player.health if player != null else 0.0, Game.wanted,
	]
	return {
		"x": snappedf(p.x, 0.001), "z": snappedf(p.z, 0.001), "y": snappedf(p.y, 0.001), "yaw": snappedf(yaw, 0.001),
		"vx": snappedf(vel.x, 0.001), "vz": snappedf(vel.z, 0.001), "speed": snappedf(speed_ms, 0.001),
		"heading": snappedf(yaw, 0.001),
		"goal": [goal.x, goal.z], "goal_name": str(spec.get("goal_name", "the goal")),
		"goal_dx": snappedf(dx, 0.001), "goal_dz": snappedf(dz, 0.001), "goal_dist": snappedf(dist, 0.001),
		"health": snappedf(player.health if player != null else 0.0, 0.01),
		"wanted": Game.wanted, "in_vehicle": in_vehicle, "vehicle_health": snappedf(veh_health, 0.001),
		"crashed": crashed, "place": player.district if player != null else "",
		"clock": Game.clock_text(), "text": text, "vector": vec,
		"nearby": _nearby(p),
	}


func _nearby(p: Vector3) -> Array:
	var out: Array = []
	var items: Array = []
	for group_name: String in ["vehicles", "peds"]:
		for n: Node in get_tree().get_nodes_in_group(group_name):
			var n3 := n as Node3D
			if n3 == null:
				continue
			var d := p.distance_to(n3.global_position)
			if d < 40.0:
				items.append({"kind": group_name, "dist": d, "dx": n3.global_position.x - p.x, "dz": n3.global_position.z - p.z})
	items.sort_custom(func(a, b): return float(a["dist"]) < float(b["dist"]))
	for i in mini(8, items.size()):
		var it: Dictionary = items[i]
		out.append({
			"kind": it["kind"],
			"dist": snappedf(float(it["dist"]), 0.01),
			"dx": snappedf(float(it["dx"]), 0.01),
			"dz": snappedf(float(it["dz"]), 0.01),
		})
	return out


func _reward(prev: Dictionary, obs: Dictionary, arrived: bool, failed: bool) -> float:
	# Score by the requested reward name, matching learn/rewards.py.
	if reward_name == "stay_put":
		return 0.0
	if reward_name == "sparse_arrive":
		var arrive_m := 8.0 if bool(obs.get("in_vehicle", false)) else 2.5
		return 1.0 if float(obs.get("goal_dist", 99.0)) <= arrive_m else -0.01
	var before := float(prev.get("goal_dist", obs.get("goal_dist", 0.0)))
	var after := float(obs.get("goal_dist", 0.0))
	if reward_name == "drive_waypoint":
		var r := (before - after) * 0.05 - 0.01
		if after <= 8.0:
			r += 1.0
		if bool(obs.get("crashed", false)) or failed:
			r -= 0.5
		r -= (1.0 - float(obs.get("vehicle_health", 1.0))) * 0.05
		return snappedf(r, 0.0001)
	var walk := (before - after) * 0.1 - 0.01
	if after <= 2.5:
		walk += 1.0
	return snappedf(walk, 0.0001)


func _parse_action(action, reset_flags := true):
	if reset_flags:
		use_car_axes = false
		want_enter = false
		want_exit = false
		want_jump = false
		want_sprint = false
		want_handbrake = false
	if typeof(action) == TYPE_INT or typeof(action) == TYPE_FLOAT:
		var i := int(action)
		if i < 0 or i >= DISCRETE.size():
			return null
		stick = Vector2(DISCRETE[i][0], DISCRETE[i][1])
		return stick
	if typeof(action) == TYPE_ARRAY and action.size() == 2:
		stick = _clip_stick(float(action[0]), float(action[1]))
		return stick
	if typeof(action) == TYPE_DICTIONARY:
		if action.has("enter"):
			want_enter = bool(action["enter"])
		if action.has("exit"):
			want_exit = bool(action["exit"])
		if action.has("jump"):
			want_jump = bool(action["jump"])
		if action.has("sprint"):
			want_sprint = bool(action["sprint"])
		if action.has("handbrake"):
			want_handbrake = bool(action["handbrake"])
		if action.has("throttle") or action.has("steer"):
			use_car_axes = true
			drive_throttle = clampf(float(action.get("throttle", 0.0)), -1.0, 1.0)
			# JSON steer: +1 right, matching a typical net; vehicle wants +1 left.
			drive_steer = clampf(-float(action.get("steer", 0.0)), -1.0, 1.0)
			stick = Vector2(-drive_steer, -drive_throttle)
			return stick
		if action.has("discrete"):
			return _parse_action(action["discrete"], false)
		if action.has("stick") and typeof(action["stick"]) == TYPE_ARRAY and action["stick"].size() == 2:
			stick = _clip_stick(float(action["stick"][0]), float(action["stick"][1]))
			return stick
		if action.has("move"):
			return _parse_action(action["move"], false)
		if want_enter or want_exit or want_jump:
			stick = Vector2.ZERO
			return stick
	return null


func _clip_stick(x: float, z: float) -> Vector2:
	var n := sqrt(x * x + z * z)
	if n > 1.0:
		x /= n
		z /= n
	return Vector2(x, z)


func _info(arrived: bool, failed := false) -> Dictionary:
	return {
		"task": task, "reward": reward_name, "steps": steps, "seed": seed_used,
		"arrived": arrived, "failed": failed, "crashed": crashed, "backend": "godot", "game": GAME_ID, "speed": speed,
		"jump": want_jump, "sprint": want_sprint,
	}


func _fail(code: String, message: String) -> Dictionary:
	return {"ok": false, "error": {"code": code, "message": message}}
