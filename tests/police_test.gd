extends Node3D
## Headless acceptance test for the police / wanted-level module.
##   timeout 280 godot --headless --path . res://tests/police_test.tscn --quit-after 20000
##
## Instances scenes/main.tscn (the whole city in about two seconds) as $World, puts a real Player on
## a Centro sidewalk, adds a Police node and runs the seven checks of the module contract at
## Engine.time_scale 3, printing one PASS / FAIL line per check:
##   1 wanted 0 spawns nothing
##   2 one assault -> wanted 1 -> a unit drives over, the cops get out and the player is busted
##   3 the arrest clears the units and the level
##   4 armed and dangerous: 3 cop shots and damage on the player
##   5 evasion: the level falls back to 0 and the units are cleared
##   6 a cop freed from outside the module leaves no broken tick and no undroppable unit
##   7 average physics time per frame, unit / cop counts

const PoliceScript := preload("res://scripts/police/police.gd")

const SPAWN := Vector3(-611.0, 2.2, -330.0)     # a Centro sidewalk
const HILLS := Vector3(-1150.0, 3.0, 800.0)     # far away, out of every unit's reach

var main: Node
var police
var player: Player
var rng := RandomNumberGenerator.new()

var _sim := 0.0
var _report_at := 10.0
var _fails := 0
var _timer: TickTimer


## Runs the police tick in the place of the engine (the police node keeps its position in the tree)
## and times it, so check 6 measures the module itself and not the whole physics frame.
class TickTimer extends Node:
	var target: Node
	var sum_usec := 0.0
	var ticks := 0
	var worst_usec := 0.0

	func _physics_process(delta: float) -> void:
		var t0 := Time.get_ticks_usec()
		target.call("_physics_process", delta)
		var dt := float(Time.get_ticks_usec() - t0)
		sum_usec += dt
		ticks += 1
		worst_usec = maxf(worst_usec, dt)
var _unit_peak := 0
var _cop_peak := 0

# check 2
var _busted_seen := false
var _near_best := 1.0e9
var _on_foot_seen := false
var _unit_seen := false

# check 4
var _watched := {}
var _shots := 0
var _min_health := 100.0
var _died := false


func _ready() -> void:
	main = $World
	rng.randomize()
	Engine.physics_ticks_per_second = 60
	Engine.max_fps = 0
	Engine.time_scale = 3.0
	var pos := _ground(SPAWN)
	var yaw := 0.9
	player = Player.new()
	player.name = "Player"
	player.configure(CharLook.random(rng))
	add_child(player)
	player.teleport(pos, yaw)
	player.rig.yaw = yaw
	police = PoliceScript.new()
	police.name = "Police"
	_timer = TickTimer.new()
	_timer.name = "PoliceTimer"
	_timer.target = police
	add_child(_timer)
	_timer.add_child(police)
	police.set_physics_process(false)
	police.setup(main)
	police.busted.connect(_on_busted)
	print("POLICE TEST START  ground=%s wanted=%d graph=%d nodes %d edges" % [
		str(pos), Game.wanted, main.get("layout").graph.nodes.size(), main.get("layout").graph.edges.size()])
	await _run()


func _on_busted() -> void:
	_busted_seen = true


# ---------------------------------------------------------------- harness

func _physics_process(delta: float) -> void:
	_sim += delta
	_sample()
	if _sim >= _report_at:
		_report_at += 10.0
		print("t=%5.1f wanted=%d units=%d cops=%d search=%s dist=%.0f shots=%d hp=%.0f" % [
			_sim, Game.wanted, police.unit_count(), police.cop_count(), str(police.is_searching()),
			_near_best, _shots, player.health])


func _sample() -> void:
	_unit_peak = maxi(_unit_peak, police.unit_count())
	_cop_peak = maxi(_cop_peak, police.cop_count())
	if _sim > 6.0:
		_min_health = minf(_min_health, player.health)
	if not player.alive:
		_died = true
	for n: Node in get_tree().get_nodes_in_group("characters"):
		var c := n as Character
		if c == null or not is_instance_valid(c) or c.is_player:
			continue
		if c.seated_in == null:
			_on_foot_seen = true
		var w: Weapon = c.weapon
		if w == null:
			continue
		var id := w.get_instance_id()
		if _watched.has(id):
			continue
		_watched[id] = true
		w.fired.connect(_on_cop_shot)
	for n: Node in get_tree().get_nodes_in_group("police"):
		var v := n as Vehicle
		if v == null or not is_instance_valid(v):
			continue
		_unit_seen = true
		_near_best = minf(_near_best, v.global_position.distance_to(player.global_position))


func _on_cop_shot(_w: Weapon) -> void:
	_shots += 1


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _check(ok: bool, text: String) -> void:
	if ok:
		print("PASS ", text)
	else:
		_fails += 1
		print("FAIL ", text)


func _ground(pos: Vector3) -> Vector3:
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.from = pos + Vector3.UP * 40.0
	q.to = pos - Vector3.UP * 40.0
	q.collision_mask = Game.LAYER_WORLD
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return pos
	return (hit["position"] as Vector3) + Vector3.UP * 0.05


# ---------------------------------------------------------------- checks

func _run() -> void:
	# 1 ---------------------------------------------------------------------------------------
	await _wait(5.0)
	_check(police.unit_count() == 0 and police.cop_count() == 0 and Game.wanted == 0,
		"1 wanted 0: %d units, %d cops after 5 s" % [police.unit_count(), police.cop_count()])

	# 2 ---------------------------------------------------------------------------------------
	_busted_seen = false
	_near_best = 1.0e9
	police.report_crime("assault", player.global_position, player)
	await get_tree().physics_frame
	await _wait(0.2)
	var lvl := Game.wanted
	var lvl_ok: bool = lvl == 1
	var t := 0.0
	while t < 70.0:
		if _busted_seen and _near_best < 40.0 and _on_foot_seen:
			break
		await _wait(0.25)
		t += 0.25
	_check(lvl_ok, "2a one assault -> wanted %d (expected 1)" % lvl)
	_check(_busted_seen and _near_best < 40.0 and _on_foot_seen,
		"2b pursuit: closest unit %.1f m, cops on foot=%s, busted=%s after %.1f s" % [
			_near_best, str(_on_foot_seen), str(_busted_seen), t])

	# 3 ---------------------------------------------------------------------------------------
	t = 0.0
	while t < 5.0 and (police.unit_count() > 0 or Game.wanted > 0):
		await _wait(0.25)
		t += 0.25
	_check(police.unit_count() == 0 and Game.wanted == 0,
		"3 after the arrest: %d units, wanted %d after %.1f s" % [police.unit_count(), Game.wanted, t])

	# 4 ---------------------------------------------------------------------------------------
	player.give_weapon("rifle")
	player.weapon_index = 3
	player.set_weapon(player.weapons[3])
	Game.set_wanted(3)
	_shots = 0
	_min_health = player.health
	t = 0.0
	while t < 90.0:
		if _shots >= 3 and (_min_health < player.max_health - 0.5 or _died):
			break
		await _wait(0.25)
		t += 0.25
	_check(_shots >= 3 and (_min_health < player.max_health - 0.5 or _died),
		"4 armed player at wanted 3: %d cop shots, player health %.0f -> %.0f, died=%s after %.1f s" % [
			_shots, player.max_health, _min_health, str(_died), t])

	# 5 ---------------------------------------------------------------------------------------
	Game.set_wanted(2)
	if not player.alive:
		player.respawn(_ground(HILLS), 0.0)
	player.teleport(_ground(HILLS), 0.0)
	t = 0.0
	while t < 90.0 and (Game.wanted > 0 or police.unit_count() > 0):
		await _wait(0.5)
		t += 0.5
	_check(Game.wanted == 0 and police.unit_count() == 0,
		"5 evasion: wanted %d, %d units after %.1f s" % [Game.wanted, police.unit_count(), t])

	# 6 ---------------------------------------------------------------------------------------
	# A cop freed from outside the module — its own corpse timer in the live bug, queue_free here —
	# leaves a unit record whose c.node points at a freed instance. Assigning that instance to a
	# typed variable is the runtime error itself, so the check after the assignment never runs:
	# _decide_cop aborted on every tick and _drop_unit aborted before it freed the car, so the unit
	# could never be dropped. The record has to be marked gone by the tick, and dropping the unit
	# afterwards must still remove it and free its car. This run's log is read for SCRIPT ERROR.
	player.teleport(_ground(SPAWN), 0.9)
	police.report_crime("assault", player.global_position, player)
	t = 0.0
	while t < 40.0 and police.unit_count() == 0:
		await _wait(0.25)
		t += 0.25
	var stale_unit = police._units[0] if police.unit_count() > 0 else null
	var stale_rec = null
	if stale_unit != null:
		for c in stale_unit.cops:
			if c.alive():
				stale_rec = c
				break
	var stale_live: bool = stale_rec != null and is_instance_valid(stale_unit.car)
	var stale_car: Vehicle = null
	if stale_live:
		stale_car = stale_unit.car
	var stale_n0: int = police.unit_count()
	var frames := 0
	if stale_live:
		var stale: Character = stale_rec.node
		stale.queue_free()
		for i in 12:
			await get_tree().physics_frame
			frames += 1
	# the freed instance is only ever handed to is_instance_valid, never compared with null
	var stale_gone: bool = stale_rec != null and stale_rec.gone and not is_instance_valid(stale_rec.node)
	var dropped := false
	if stale_live:
		var idx: int = police._units.find(stale_unit)
		if idx >= 0:
			police._drop_unit(idx, false)
			await get_tree().physics_frame
			await get_tree().physics_frame
			dropped = police.unit_count() == stale_n0 - 1 and not is_instance_valid(stale_car)
	_check(stale_live and stale_gone and dropped,
		"6 cop freed from outside: record gone=%s, units %d -> %d, car freed=%s after %d frames" % [
			str(stale_gone), stale_n0, police.unit_count(), str(not is_instance_valid(stale_car)),
			frames])

	# 7 ---------------------------------------------------------------------------------------
	var ms := 0.0
	var worst := 0.0
	if _timer.ticks > 0:
		ms = _timer.sum_usec / float(_timer.ticks) / 1000.0
		worst = _timer.worst_usec / 1000.0
	print("7 performance: police tick %.3f ms on average (worst %.2f ms) over %d ticks, peak %d units / %d cops" % [
		ms, worst, _timer.ticks, _unit_peak, _cop_peak])
	_check(ms > 0.0 and ms < 2.0 and _unit_peak <= 5 and _cop_peak <= 10,
		"7 police tick %.3f ms on average, max %d units / %d cops" % [ms, _unit_peak, _cop_peak])

	Engine.time_scale = 1.0
	if _fails == 0:
		print("POLICE TEST OK")
		get_tree().quit(0)
	else:
		print("POLICE TEST FAILED (%d checks)" % _fails)
		get_tree().quit(1)
