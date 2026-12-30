extends Node3D
## Headless test for the fireworks module.
##   timeout 290 godot --headless --path . res://tests/fireworks_test.tscn --quit-after 30000
##
## Instances the city (about 2 s), stands a free camera on the beach looking at the pier head,
## adds the Fireworks module and drives it through the whole contract with Engine.time_scale 3:
## no show by day, a 20 s show at 21:30 with bursts 80-150 m over the sea, the 21:00 schedule,
## the pooled-emitter and light budgets, no engine errors, and the per-frame script cost.
## Run it without a --fireworks argument (that argument forces a show at setup).

const FireworksScript := preload("res://scripts/fx/fireworks.gd")

const BEACH := Vector3(818.0, 6.0, -150.0)
const PIER_END := Vector3(1079.0, 115.0, -200.0)
const BURST_X := 1079.0
const BURST_X_TOL := 45.0
const BURST_Y_MIN := 80.0
const BURST_Y_MAX := 150.0
const SCRIPT_MS_MAX := 0.1

var _fails: Array[String] = []
var _checks := 0
var _cam: Camera3D
var _fw: Node3D
var _tap: ErrorTap
var _light_nodes: Array[Node] = []
var _burst_nodes: Array[Node] = []
var _rocket_nodes: Array[Node] = []
var _particle_nodes: Array[Node] = []

var _burst_pos: Array[Vector3] = []
var _burst_col: Array[Color] = []
var _started := 0
var _ended := 0
var _saw_running := false

var _emit_max := 0
var _live_max := 0
var _lit_max := 0


class ErrorTap extends Logger:
	var errors: Array[String] = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING:
			return
		errors.append("%s %s:%d %s %s" % [function, file, line, code, rationale])


func _ready() -> void:
	Engine.time_scale = 3.0
	_tap = ErrorTap.new()
	OS.add_logger(_tap)
	await get_tree().process_frame
	if Game.main == null:
		_check(false, "world: the main scene is built")
		_finish()
		return
	Game.clock_paused = true
	_make_camera()
	_fw = FireworksScript.new()
	_fw.name = "Fireworks"
	add_child(_fw)
	_fw.setup(Game.main)
	_fw.shell_burst.connect(_on_burst)
	_fw.show_started.connect(_on_started)
	_fw.show_ended.connect(_on_ended)
	_light_nodes = _fw.find_children("*", "OmniLight3D", true, false)
	_burst_nodes = _fw.find_children("Burst*", "GPUParticles3D", true, false)
	_rocket_nodes = _fw.find_children("Trail", "GPUParticles3D", true, false)
	_particle_nodes = _fw.find_children("*", "GPUParticles3D", true, false)
	await _run()


func _run() -> void:
	print("FIREWORKS TEST start")
	_check(Game.get_arg("fireworks", "") == "", "setup: run without a --fireworks argument")
	await _test_config()
	await _test_day()
	await _test_show()
	await _test_schedule()
	await _test_arg()
	await _test_budget()
	await _test_errors()
	_finish()


# ------------------------------------------------------------------------- 0: the emitters

func _test_config() -> void:
	var e := _burst_nodes[0] as GPUParticles3D
	_check(e.one_shot, "config: burst emitters are one-shot")
	_check(is_equal_approx(e.explosiveness, 1.0), "config: explosiveness 1.0")
	_check(not e.local_coords, "config: local_coords off")
	_check(e.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "config: bursts cast no shadows")
	_check(e.amount == 600, "config: 600 spark budget per emitter")
	_check(e.visibility_aabb.size.y > 200.0, "config: visibility AABB %.0f m tall" % e.visibility_aabb.size.y)
	var quad := e.draw_pass_1 as QuadMesh
	_check(quad != null, "config: sparks are quads")
	if quad != null:
		var mat := quad.material as StandardMaterial3D
		_check(mat != null, "config: spark quad has a material")
		if mat != null:
			_check(mat.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED, "config: sparks are unshaded")
			_check(mat.blend_mode == BaseMaterial3D.BLEND_MODE_ADD, "config: sparks are additive")
			_check(mat.billboard_mode == BaseMaterial3D.BILLBOARD_DISABLED, "config: spark streaks are not billboarded (the emitter aligns them)")
			_check(mat.albedo_texture != null and mat.albedo_texture.get_width() == 32, "config: sparks use the streak texture")
	var pm := e.process_material as ParticleProcessMaterial
	_check(pm != null, "config: burst process material")
	var l := _light_nodes[0] as OmniLight3D
	_check(is_equal_approx(l.omni_range, 400.0), "config: burst lights reach %.0f m" % l.omni_range)
	_check(not l.shadow_enabled, "config: burst lights cast no shadows")
	var tr := _rocket_nodes[0] as GPUParticles3D
	_check(not tr.one_shot, "config: rocket trails are continuous")
	_check(not tr.local_coords, "config: rocket trails stay in the world")
	_check(tr.visibility_aabb.size.y > 100.0, "config: rocket trail AABB %.0f m" % tr.visibility_aabb.size.y)
	# one isolated burst, far from the launch points, to read the live emitter state
	_fw.burst_shell(Vector3(4000.0, 300.0, 4000.0), Color(1.0, 0.2, 0.1), Color(1.0, 0.2, 0.1), "peony")
	_check(e.emitting, "config: the emitter restarts on a burst")
	_check(pm.color_ramp != null, "config: sparks get a colour ramp")
	_check(pm.scale_curve != null, "config: sparks shrink over their life")
	_check(pm.initial_velocity_max >= 30.0 and pm.initial_velocity_max <= 70.0,
			"config: spark speed %.1f m/s (30-70)" % pm.initial_velocity_max)
	_check(not pm.gravity.is_equal_approx(Vector3.ZERO), "config: sparks are pulled down (%.1f m/s2)" % pm.gravity.y)
	_check(e.amount_ratio >= 150.0 / 600.0, "config: %d sparks in the burst (150-600)" % int(e.amount_ratio * 600.0 + 0.5))
	_fw.stop_show()
	await _sim(4.0)


# ------------------------------------------------------------------------- 1: daytime

func _test_day() -> void:
	Game.set_time(13.0)
	await _sim(0.3)
	_check(Game.night_factor < 0.5, "day: it is daylight (night %.2f)" % Game.night_factor)
	_check(not _fw.running, "day: no show is running at 13:00")
	var before := _burst_pos.size()
	var t := 0.0
	while t < 20.0:
		await get_tree().process_frame
		_sample()
		t += get_process_delta_time()
	_check(not _fw.running, "day: no show started in 20 s at 13:00")
	_check(_started == 0, "day: show_started never fired")
	_check(_burst_pos.size() == before, "day: no shell burst (%d)" % _burst_pos.size())


# ------------------------------------------------------------------------- 2: a 20 s show

func _test_show() -> void:
	Game.set_time(21.5)
	await _sim(0.3)
	_check(Game.night_factor >= 0.5, "show: it is night (night %.2f)" % Game.night_factor)
	_burst_pos.clear()
	_burst_col.clear()
	_fw.start_show(20.0)
	_check(_started == 1, "show: show_started fired (%d)" % _started)
	_check(_fw.running, "show: running right after start_show")
	_fw.profile_reset()
	var t := 0.0
	while t < 25.0:
		await get_tree().process_frame
		_sample()
		if _fw.running:
			_saw_running = true
		t += get_process_delta_time()
	var ms: float = _fw.profile_ms()
	_check(_saw_running, "show: running stayed true during the show")
	_check(not _fw.running, "show: running is false after the show")
	_check(_ended == 1, "show: show_ended fired once (%d)" % _ended)
	_check(_burst_pos.size() >= 14, "show: %d shell bursts in 25 s" % _burst_pos.size())
	var y_min := 1.0e9
	var y_max := -1.0e9
	var x_min := 1.0e9
	var x_max := -1.0e9
	for p: Vector3 in _burst_pos:
		y_min = minf(y_min, p.y)
		y_max = maxf(y_max, p.y)
		x_min = minf(x_min, p.x)
		x_max = maxf(x_max, p.x)
	_check(y_min >= BURST_Y_MIN - 0.01 and y_max <= BURST_Y_MAX + 0.01,
			"show: bursts %.1f to %.1f m above the sea" % [y_min, y_max])
	_check(x_min >= BURST_X - BURST_X_TOL and x_max <= BURST_X + BURST_X_TOL,
			"show: bursts at x %.1f to %.1f (launch line %.0f)" % [x_min, x_max, BURST_X])
	var colours := {}
	for c: Color in _burst_col:
		colours[c.to_rgba32()] = true
	_check(colours.size() >= 3, "show: %d different shell colours" % colours.size())
	print("     peak live burst emitters during the show: %d" % _live_max)
	_check(ms < SCRIPT_MS_MAX, "cost: %.4f ms of script per frame (max %.4f, budget %.2f)" % [
			ms, _fw.profile_max_ms(), SCRIPT_MS_MAX])


# ------------------------------------------------------------------------- 3: the clock schedule

func _test_schedule() -> void:
	var ended_before := _ended
	var started_before := _started
	Game.clock_paused = false
	Game.set_time(20.0 + 50.0 / 60.0)
	await _sim(0.1)
	_check(not _fw.running, "schedule: no show at 20:59:50")
	var t := 0.0
	while t < 20.0 and not _fw.running:
		await get_tree().process_frame
		_sample()
		t += get_process_delta_time()
	_check(_fw.running, "schedule: a show started by itself after 21:00 (%.0f s of clock)" % t)
	_check(_started == started_before + 1, "schedule: show_started fired once more")
	_check(_ended == ended_before, "schedule: the finished show did not emit show_ended again")
	Game.clock_paused = true
	_fw.stop_show()
	await _sim(0.2)
	_check(not _fw.running, "schedule: stop_show stops it")


# ------------------------------------------------------------------------- 4: the command line

func _test_arg() -> void:
	var had := Game.args.has("fireworks")
	var saved: Variant = Game.args.get("fireworks", "")
	Game.args["fireworks"] = "12"
	var forced: Node3D = FireworksScript.new()
	forced.name = "FireworksForced"
	add_child(forced)
	forced.setup(Game.main)
	_check(bool(forced.running), "arg: --fireworks=12 forces a show at once")
	_check(is_equal_approx(float(forced.show_duration()), 12.0),
			"arg: the numeric value is the duration (%.0f s)" % float(forced.show_duration()))
	forced.stop_show()
	forced.queue_free()
	Game.args["fireworks"] = "yes"
	var plain: Node3D = FireworksScript.new()
	plain.name = "FireworksPlain"
	add_child(plain)
	plain.setup(Game.main)
	_check(is_equal_approx(float(plain.show_duration()), 90.0),
			"arg: a non-numeric value gives the 90 s default (%.0f s)" % float(plain.show_duration()))
	plain.stop_show()
	plain.queue_free()
	if had:
		Game.args["fireworks"] = saved
	else:
		Game.args.erase("fireworks")
	await _sim(0.2)


# ------------------------------------------------------------------------- 5: the pools

func _test_budget() -> void:
	_check(_fw.burst_emitter_count() == 14, "pools: %d burst emitters (14)" % _fw.burst_emitter_count())
	_check(_fw.rocket_emitter_count() == 6, "pools: %d rocket emitters (6)" % _fw.rocket_emitter_count())
	_check(_fw.light_count() == 3, "pools: %d burst lights (3)" % _fw.light_count())
	_check(_burst_nodes.size() == 14, "pools: 14 burst emitters in the tree (%d)" % _burst_nodes.size())
	_check(_particle_nodes.size() == 20, "pools: 20 particle nodes in total, never more (%d)" % _particle_nodes.size())
	_check(_light_nodes.size() == 3, "pools: 3 omni lights in the tree (%d)" % _light_nodes.size())
	_check(_emit_max <= 14, "pools: at most 14 burst emitters emitting at once (%d)" % _emit_max)
	_check(_live_max <= 14, "pools: at most 14 bursts alive at once (%d)" % _live_max)
	_check(_live_max >= 6, "pools: the finale reuses the pool, %d bursts alive together" % _live_max)
	_check(_lit_max <= 3, "pools: at most 3 lights lit at once (%d)" % _lit_max)
	# nothing was allocated per shell: the tree still holds exactly the setup pools
	var particles_now := _fw.find_children("*", "GPUParticles3D", true, false).size()
	_check(particles_now == 20, "pools: still 20 particle nodes after the shows (%d)" % particles_now)
	var lights_now := _fw.find_children("*", "OmniLight3D", true, false).size()
	_check(lights_now == 3, "pools: still 3 lights after the shows (%d)" % lights_now)
	var quads_now := _fw.find_children("FlashQuad*", "MeshInstance3D", true, false).size()
	_check(quads_now == 6, "pools: still 6 burst flash sprites (%d)" % quads_now)


# ------------------------------------------------------------------------- 6: no engine errors

func _test_errors() -> void:
	var n := _tap.errors.size()
	_check(n == 0, "errors: no engine or script errors (%d)" % n)
	for e: String in _tap.errors:
		print("     error: ", e)


# ------------------------------------------------------------------------- helpers

func _make_camera() -> void:
	_cam = Camera3D.new()
	_cam.name = "FireworksCam"
	_cam.fov = 62.0
	_cam.far = 5000.0
	add_child(_cam)
	_cam.global_position = BEACH
	_cam.look_at(PIER_END, Vector3.UP)
	_cam.make_current()
	Game.camera = _cam


func _sample() -> void:
	var emitting := 0
	for n: Node in _burst_nodes:
		if (n as GPUParticles3D).emitting:
			emitting += 1
	_emit_max = maxi(_emit_max, emitting)
	_live_max = maxi(_live_max, int(_fw.live_bursts()))
	var lit := 0
	for n: Node in _light_nodes:
		var l := n as OmniLight3D
		if l.visible and l.light_energy > 0.001:
			lit += 1
	_lit_max = maxi(_lit_max, lit)


func _sim(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		await get_tree().process_frame
		_sample()
		t += get_process_delta_time()


func _on_burst(pos: Vector3, color: Color) -> void:
	_burst_pos.append(pos)
	_burst_col.append(color)


func _on_started() -> void:
	_started += 1


func _on_ended() -> void:
	_ended += 1


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if ok:
		print("  ok   ", label)
	else:
		_fails.append(label)
		print("  FAIL ", label)


func _finish() -> void:
	Engine.time_scale = 1.0
	if _tap != null:
		OS.remove_logger(_tap)
	if _fw != null and _fw.has_method("stop_show"):
		_fw.stop_show()
	print("     checks: %d, frames: %d" % [_checks, Engine.get_process_frames()])
	var ok := _fails.is_empty()
	if ok:
		print("FIREWORKS TEST OK")
	else:
		print("FIREWORKS TEST FAILED: %d of %d checks" % [_fails.size(), _checks])
		for f: String in _fails:
			print("  - ", f)
	await get_tree().create_timer(0.25, true, false, true).timeout
	get_tree().quit(0 if ok else 1)
