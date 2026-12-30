class_name Fireworks
extends Node3D
## The night fireworks show over the sea off the end of the pier: five launch barges 45 m past the
## pier head, shells that climb on a sparkling rocket and burst 80-150 m up, in peonies,
## chrysanthemums, rings, gold willows, palms, crackle and double shells.
##
## Everything is pooled: 14 one-shot burst emitters, 6 rocket trails, 3 burst lights and 6 burst
## flash sprites are created once in setup() and reused by stealing the slot that has been alive
## the longest. Nothing is allocated per shell, and the per-frame work is a handful of float
## compares plus the few emitters that are actually in flight.
##
## The show starts by itself when the clock passes 21:00, 22:00, 23:00 and 00:00 (see SHOW_HOURS),
## lasts 80 s, and never starts while it is not properly dark. `--fireworks[=<seconds>]` on the
## command line forces one at once.

signal shell_burst(pos: Vector3, color: Color)
signal show_started
signal show_ended

# ------------------------------------------------------------------ where
const PIER_ORIGIN := Vector3(838.0, 0.0, -200.0)
const PIER_LEN := 150.0
const END_LEN := 46.0
## Launch barges on the water 45 m beyond the pier head.
const LAUNCH_X := 1079.0
const LAUNCH_Y := 1.5
const LAUNCH_Z0 := -200.0
const LAUNCH_DZ: Array[float] = [-70.0, -35.0, 0.0, 35.0, 70.0]
const BURST_Y_MIN := 80.0
const BURST_Y_MAX := 150.0
const BURST_SIDE := 40.0
const CLIMB_MIN := 1.4
const CLIMB_MAX := 2.2

# ------------------------------------------------------------------ pool sizes
const BURSTS := 14
const ROCKETS := 6
const LIGHTS := 3
const FLASHES := 6
const SPARKS_MAX := 600
const LIGHT_RANGE := 400.0
const LIGHT_FADE := 0.8
const FLASH_TIME := 0.42

# ------------------------------------------------------------------ schedule
const SHOW_SECONDS := 80.0
const DEFAULT_ARG_SECONDS := 90.0
const SHOW_HOURS: Array[float] = [21.0, 22.0, 23.0, 0.0]
const NIGHT_MIN := 0.5
const FINALE_SECONDS := 12.0
const OPENING_SHELLS := 3
const OPENING_GAP := 2.0
const BODY_GAP_MIN := 0.5
const BODY_GAP_MAX := 1.2
const FINALE_GAP_MIN := 0.15
const FINALE_GAP_MAX := 0.3
const VOLLEY_SHELLS := 6
const VOLLEY_WINDOW := 1.0
## A clock step bigger than this is a teleport (set_time), not the clock running: no show.
const MAX_CLOCK_STEP := 2.0
const SHELLS_PER_FRAME := 6

# ------------------------------------------------------------------ look
const SHELL_TYPES: Array[String] = ["peony", "chrysanthemum", "ring", "willow", "palm", "crackle", "double"]
const OPENING_TYPES: Array[String] = ["willow", "chrysanthemum", "double"]
const GOLD := Color(1.0, 0.72, 0.20)
const RED := Color(1.0, 0.16, 0.12)
const GREEN := Color(0.24, 1.0, 0.30)
const BLUE := Color(0.24, 0.44, 1.0)
const PURPLE := Color(0.66, 0.24, 1.0)
const CYAN := Color(0.24, 0.95, 1.0)
const PINK := Color(1.0, 0.34, 0.74)
const WHITE := Color(1.0, 0.97, 0.90)
## Gold twice: the show leans warm.
const PALETTE: Array[Color] = [GOLD, GOLD, RED, GREEN, BLUE, PURPLE, CYAN, PINK, WHITE]
const HOT := 4.0
const SHELL_SCALE := 2.0      ## shells are this much wider than the first draft: a show that reads from the beach
const COOL_DOWN := 0.30

# ------------------------------------------------------------------ state
var running := false

var _main: Node
var _built := false
var _rng := RandomNumberGenerator.new()
var _now := 0.0

var _burst_root: Node3D
var _burst_emit: Array[GPUParticles3D] = []
var _burst_mat: Array[ParticleProcessMaterial] = []
var _slot_until: Array[float] = []
var _last_spread: Array[float] = []
var _last_flat: Array[float] = []

var _rocket_root: Node3D
var _heads: Array[Node3D] = []
var _glows: Array[MeshInstance3D] = []
var _rocket_emit: Array[GPUParticles3D] = []
var _r_active: Array[bool] = []
var _r_t: Array[float] = []
var _r_dur: Array[float] = []
var _r_from: Array[Vector3] = []
var _r_to: Array[Vector3] = []
var _r_kind: Array[String] = []
var _r_c1: Array[Color] = []
var _r_c2: Array[Color] = []
var _rockets_alive := 0

var _light_root: Node3D
var _lights: Array[OmniLight3D] = []
var _light_t: Array[float] = []
var _light_peak: Array[float] = []
var _lights_alive := 0

var _flash_root: Node3D
var _flash_nodes: Array[MeshInstance3D] = []
var _flash_mat: Array[StandardMaterial3D] = []
var _flash_t: Array[float] = []
var _flash_size: Array[float] = []
var _flash_col: Array[Color] = []
var _flashes_alive := 0
var _light_cursor := 0
var _flash_cursor := 0

var _spark_quad: QuadMesh
var _plain_quad: QuadMesh
var _spark_mat: StandardMaterial3D
var _streak_tex: ImageTexture
var _long_quad: QuadMesh
var _ramps := {}
var _shrink: CurveTexture
var _crackle_tex: GradientTexture1D

var _show_time := 0.0
var _duration := SHOW_SECONDS
var _finale_len := FINALE_SECONDS
var _volley_window := VOLLEY_WINDOW
var _volley_gap := VOLLEY_WINDOW / float(VOLLEY_SHELLS)
var _next_shell := 0.0
var _opening_fired := 0
var _volley := 0
var _shows := 0

var _last_clock := -1.0
var _launch_sound := ""
var _burst_sound := ""
var _crackle_sound := ""

var _prof_usec := 0
var _prof_frames := 0
var _prof_max_usec := 0


# ------------------------------------------------------------------ setup

func setup(main: Node) -> void:
	if _built:
		return
	_main = main
	_rng.seed = 0x4E454F4E
	_build_pools()
	_resolve_sounds()
	_built = true
	_last_clock = Game.time_of_day
	if _main != null:
		print("FIREWORKS ready: 5 barges %.0f m off the pier head, %d burst + %d rocket emitters" % [
				LAUNCH_X - (PIER_ORIGIN.x + PIER_LEN + END_LEN), BURSTS, ROCKETS])
	set_process(true)
	var forced: String = Game.get_arg("fireworks", "")
	if forced != "":
		var seconds := DEFAULT_ARG_SECONDS
		if forced.is_valid_float():
			seconds = maxf(forced.to_float(), 1.0)
		start_show(seconds)


func _build_pools() -> void:
	_spark_quad = _make_quad(true, 3.0)
	_long_quad = _make_quad(true, 7.5)
	_plain_quad = _make_quad(false)

	_burst_root = Node3D.new()
	_burst_root.name = "Bursts"
	_burst_root.top_level = true
	add_child(_burst_root)
	for i in BURSTS:
		var e := GPUParticles3D.new()
		e.name = "Burst%d" % i
		e.amount = SPARKS_MAX
		e.lifetime = 1.9
		e.one_shot = true
		e.explosiveness = 1.0
		e.emitting = false
		e.local_coords = false
		e.fixed_fps = 0
		e.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
		e.visibility_aabb = AABB(Vector3(-160.0, -160.0, -160.0), Vector3(320.0, 320.0, 320.0))
		e.draw_pass_1 = _spark_quad
		e.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		e.extra_cull_margin = 4.0
		var m := ParticleProcessMaterial.new()
		m.direction = Vector3.UP
		m.scale_curve = _shrink_curve()
		m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		m.emission_sphere_radius = 0.45
		m.lifetime_randomness = 0.32
		m.particle_flag_inherit_emitter_scale = false
		m.particle_flag_align_y = true
		e.process_material = m
		_burst_root.add_child(e)
		_burst_emit.append(e)
		_burst_mat.append(m)
		_slot_until.append(0.0)
		_last_spread.append(-1.0)
		_last_flat.append(-1.0)

	_rocket_root = Node3D.new()
	_rocket_root.name = "Rockets"
	_rocket_root.top_level = true
	add_child(_rocket_root)
	for i in ROCKETS:
		var head := Node3D.new()
		head.name = "Rocket%d" % i
		_rocket_root.add_child(head)
		var glow := MeshInstance3D.new()
		glow.name = "Glow"
		glow.mesh = _plain_quad
		glow.material_override = _glow_material(Color(1.0, 0.86, 0.58) * 3.6)
		glow.scale = Vector3(2.4, 2.4, 1.0)
		glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		glow.extra_cull_margin = 4.0
		glow.visible = false
		head.add_child(glow)
		var trail := GPUParticles3D.new()
		trail.name = "Trail"
		trail.amount = 34
		trail.lifetime = 0.55
		trail.one_shot = false
		trail.explosiveness = 0.0
		trail.emitting = false
		trail.local_coords = false
		trail.fixed_fps = 0
		trail.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
		trail.visibility_aabb = AABB(Vector3(-40.0, -80.0, -40.0), Vector3(80.0, 160.0, 80.0))
		trail.draw_pass_1 = _spark_quad
		trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		trail.extra_cull_margin = 4.0
		var tm := ParticleProcessMaterial.new()
		tm.direction = Vector3(0.0, -1.0, 0.0)
		tm.spread = 26.0
		tm.initial_velocity_min = 1.0
		tm.initial_velocity_max = 4.5
		tm.gravity = Vector3(0.0, -3.5, 0.0)
		tm.damping_min = 1.4
		tm.damping_max = 2.8
		tm.scale_min = 0.16
		tm.scale_max = 0.36
		tm.lifetime_randomness = 0.45
		tm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		tm.emission_sphere_radius = 0.18
		tm.color_ramp = _ramp(Color(1.0, 0.90, 0.62), Color(1.0, 0.55, 0.16), 1.5)
		tm.scale_curve = _shrink_curve()
		tm.particle_flag_inherit_emitter_scale = false
		tm.particle_flag_align_y = true
		trail.process_material = tm
		head.add_child(trail)
		_heads.append(head)
		_glows.append(glow)
		_rocket_emit.append(trail)
		_r_active.append(false)
		_r_t.append(0.0)
		_r_dur.append(1.0)
		_r_from.append(Vector3.ZERO)
		_r_to.append(Vector3.ZERO)
		_r_kind.append("peony")
		_r_c1.append(GOLD)
		_r_c2.append(GOLD)

	_light_root = Node3D.new()
	_light_root.name = "BurstLights"
	_light_root.top_level = true
	add_child(_light_root)
	for i in LIGHTS:
		var l := OmniLight3D.new()
		l.name = "Flash%d" % i
		l.omni_range = LIGHT_RANGE
		l.omni_attenuation = 1.4
		l.light_specular = 0.0
		l.light_volumetric_fog_energy = 2.5
		l.shadow_enabled = false
		l.light_energy = 0.0
		l.visible = false
		_light_root.add_child(l)
		_lights.append(l)
		_light_t.append(0.0)
		_light_peak.append(0.0)

	_flash_root = Node3D.new()
	_flash_root.name = "BurstFlashes"
	_flash_root.top_level = true
	add_child(_flash_root)
	for i in FLASHES:
		var mi := MeshInstance3D.new()
		mi.name = "FlashQuad%d" % i
		mi.mesh = _plain_quad
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.extra_cull_margin = 8.0
		mi.visible = false
		var mat := _glow_material(Color(1.0, 1.0, 1.0))
		mi.material_override = mat
		_flash_root.add_child(mi)
		_flash_nodes.append(mi)
		_flash_mat.append(mat)
		_flash_t.append(0.0)
		_flash_size.append(8.0)
		_flash_col.append(Color.WHITE)


func _resolve_sounds() -> void:
	_launch_sound = "explosion_small"
	if Sfx.get_stream("firework_launch") != null:
		_launch_sound = "firework_launch"
	_burst_sound = "explosion_big"
	if Sfx.get_stream("firework_burst") != null:
		_burst_sound = "firework_burst"
	_crackle_sound = ""
	if Sfx.get_stream("firework_crackle") != null:
		_crackle_sound = "firework_crackle"
	# load the streams now so the first shell does not pay for the decode
	Sfx.get_stream(_launch_sound)
	Sfx.get_stream(_burst_sound)
	# and warm the one-colour ramps: ~two thirds of the shells use one of these
	for c: Color in PALETTE:
		_ramp(c, c, HOT)
	_crackle_ramp()


# ------------------------------------------------------------------ public API

func start_show(seconds: float = 80.0) -> void:
	if not _built:
		return
	if running:
		stop_show()
	_shows += 1
	_rng.seed = 0x4E454F4E + _shows * 7919
	_duration = clampf(seconds, 1.0, 600.0)
	_finale_len = minf(FINALE_SECONDS, maxf(_duration * 0.3, 1.2))
	_volley_window = minf(VOLLEY_WINDOW, _finale_len * 0.25)
	_volley_gap = _volley_window / float(VOLLEY_SHELLS)
	_show_time = 0.0
	_next_shell = 0.0
	_opening_fired = 0
	_volley = 0
	running = true
	show_started.emit()


func stop_show() -> void:
	if not running:
		return
	running = false
	_next_shell = 1.0e9
	for i in ROCKETS:
		if _r_active[i]:
			_r_active[i] = false
			_glows[i].visible = false
			_rocket_emit[i].emitting = false
	_rockets_alive = 0
	show_ended.emit()


## How many burst emitters are still alive (<= BURSTS).  Used by the test and the debug overlay.
func live_bursts() -> int:
	var n := 0
	for i in BURSTS:
		if _slot_until[i] > _now:
			n += 1
	return n


func burst_emitter_count() -> int:
	return _burst_emit.size()


func rocket_emitter_count() -> int:
	return _rocket_emit.size()


func light_count() -> int:
	return _lights.size()


## Length of the show that was started, in seconds.
func show_duration() -> float:
	return _duration


## Seconds of show already played (0 while idle).
func show_time() -> float:
	if not running:
		return 0.0
	return _show_time


func profile_reset() -> void:
	_prof_usec = 0
	_prof_frames = 0
	_prof_max_usec = 0


## Average milliseconds of script time this module spends per frame since profile_reset().
func profile_ms() -> float:
	return float(_prof_usec) / 1000.0 / float(maxi(_prof_frames, 1))


func profile_max_ms() -> float:
	return float(_prof_max_usec) / 1000.0


# ------------------------------------------------------------------ frame

func _process(delta: float) -> void:
	if not _built:
		return
	var t0 := Time.get_ticks_usec()
	_now += delta
	_update_rockets(delta)
	_update_lights(delta)
	_update_flashes(delta)
	_expire_slots()
	if running:
		_tick_show(delta)
	_check_schedule()
	var used := Time.get_ticks_usec() - t0
	_prof_usec += used
	_prof_frames += 1
	if used > _prof_max_usec:
		_prof_max_usec = used


## Clock watcher: a show starts on the hour marks, but never in daylight.
func _check_schedule() -> void:
	var t: float = Game.time_of_day
	var step := fposmod(t - _last_clock, 24.0)
	if step <= 0.0 or step > MAX_CLOCK_STEP:
		_last_clock = t
		return
	var lo := _last_clock
	var hi := lo + step
	_last_clock = t
	if running:
		return
	for h: float in SHOW_HOURS:
		var mark := lo + fposmod(h - lo, 24.0)
		if mark > lo and mark <= hi:
			if Game.night_factor >= NIGHT_MIN:
				start_show(SHOW_SECONDS)
			return


func _tick_show(delta: float) -> void:
	_show_time += delta
	var guard := 0
	while running and _show_time >= _next_shell and guard < SHELLS_PER_FRAME:
		guard += 1
		_fire_shell()
	if running and _show_time >= _duration:
		stop_show()


# ------------------------------------------------------------------ one shell

func _fire_shell() -> void:
	var from := Vector3(LAUNCH_X, LAUNCH_Y, LAUNCH_Z0 + LAUNCH_DZ[_rng.randi() % LAUNCH_DZ.size()])
	var to := _burst_point(from)
	var kind := _pick_kind()
	var c1 := _pick_color(kind)
	var c2 := _pick_color(kind)
	if _rng.randf() > 0.34:
		c2 = c1
	_reserve_rocket(from, to, kind, c1, c2)
	_snd(_launch_sound, from, -12.0, 1.0, 1.0, 900.0)
	_advance_schedule()


func _burst_point(from: Vector3) -> Vector3:
	var a := _rng.randf() * TAU
	var r := sqrt(_rng.randf()) * BURST_SIDE
	return Vector3(from.x + cos(a) * r, _rng.randf_range(BURST_Y_MIN, BURST_Y_MAX), from.z + sin(a) * r)


func _pick_kind() -> String:
	var late := _show_time >= _duration - _finale_len
	var opening := _opening_fired < OPENING_SHELLS and _show_time < _duration - _finale_len
	if opening:
		return OPENING_TYPES[mini(_opening_fired, OPENING_TYPES.size() - 1)]
	if late and _rng.randf() < 0.55:
		return "willow"
	return SHELL_TYPES[_rng.randi() % SHELL_TYPES.size()]


func _pick_color(kind: String) -> Color:
	if kind == "willow":
		return GOLD
	if kind == "crackle":
		return WHITE
	return PALETTE[_rng.randi() % PALETTE.size()]


func _advance_schedule() -> void:
	if _show_time >= _duration - _volley_window:
		_volley += 1
		if _volley >= VOLLEY_SHELLS:
			_next_shell = _duration + 1.0
		else:
			_next_shell = _show_time + _volley_gap
	elif _show_time >= _duration - _finale_len:
		_next_shell = _show_time + _rng.randf_range(FINALE_GAP_MIN, FINALE_GAP_MAX)
	elif _opening_fired < OPENING_SHELLS:
		_opening_fired += 1
		_next_shell = _show_time + OPENING_GAP
	else:
		_next_shell = _show_time + _rng.randf_range(BODY_GAP_MIN, BODY_GAP_MAX)


# ------------------------------------------------------------------ rockets

func _reserve_rocket(from: Vector3, to: Vector3, kind: String, c1: Color, c2: Color) -> void:
	var slot := -1
	for i in ROCKETS:
		if not _r_active[i]:
			slot = i
			break
	if slot < 0:
		# all six are climbing (finale): burst the one furthest along and hand its slot over
		var best := -1.0
		for i in ROCKETS:
			var u: float = _r_t[i] / maxf(_r_dur[i], 0.001)
			if u > best:
				best = u
				slot = i
		if slot < 0:
			slot = 0
		_finish_rocket(slot)
	_r_active[slot] = true
	_r_t[slot] = 0.0
	_r_dur[slot] = _rng.randf_range(CLIMB_MIN, CLIMB_MAX)
	_r_from[slot] = from
	_r_to[slot] = to
	_r_kind[slot] = kind
	_r_c1[slot] = c1
	_r_c2[slot] = c2
	var head: Node3D = _heads[slot]
	head.global_position = from
	_glows[slot].visible = true
	var trail: GPUParticles3D = _rocket_emit[slot]
	trail.emitting = true
	trail.restart()
	_rockets_alive += 1


func _update_rockets(delta: float) -> void:
	if _rockets_alive == 0:
		return
	for i in ROCKETS:
		if not _r_active[i]:
			continue
		_r_t[i] += delta
		var u: float = _r_t[i] / maxf(_r_dur[i], 0.001)
		if u >= 1.0:
			_finish_rocket(i)
			continue
		# an accelerating climb: most of the height in the last half of the flight
		_heads[i].global_position = _r_from[i].lerp(_r_to[i], u * u)


func _finish_rocket(slot: int) -> void:
	var pos: Vector3 = _r_to[slot]
	var c1: Color = _r_c1[slot]
	var c2: Color = _r_c2[slot]
	var kind: String = _r_kind[slot]
	_r_active[slot] = false
	_rockets_alive = maxi(_rockets_alive - 1, 0)
	_glows[slot].visible = false
	_rocket_emit[slot].emitting = false
	burst_shell(pos, c1, c2, kind)
	shell_burst.emit(pos, c1)


## The burst itself: sparks, flash, light and sound at `pos`.
func burst_shell(pos: Vector3, c1: Color, c2: Color, kind: String) -> void:
	var basis := Basis(Vector3.UP, _rng.randf_range(0.0, TAU))
	if kind == "ring":
		basis = Basis(Vector3.RIGHT, _rng.randf_range(-1.0, 1.0) * PI * 0.5) * basis
	if kind == "double":
		_burst_slot(_take_slot(), pos, basis, c2, c2, "double_in")
		_burst_slot(_take_slot(), pos, basis, c1, c2, "double_out")
	else:
		_burst_slot(_take_slot(), pos, basis, c1, c2, kind)
	_flash(pos, c1, kind)
	_snd(_burst_sound, pos, -4.0, 0.85, 1.25, 1800.0)
	if kind == "crackle":
		_snd(_crackle_sound, pos, -8.0, 1.0, 1.0, 1200.0)


# ------------------------------------------------------------------ burst emitters

func _take_slot() -> int:
	var oldest := 0
	var best := 1.0e20
	for i in BURSTS:
		if _slot_until[i] <= _now:
			return i
		if _slot_until[i] < best:
			best = _slot_until[i]
			oldest = i
	return oldest


func _burst_slot(slot: int, pos: Vector3, basis: Basis, c1: Color, c2: Color, kind: String) -> void:
	var e: GPUParticles3D = _burst_emit[slot]
	var m: ParticleProcessMaterial = _burst_mat[slot]
	var amount := 220
	var speed := 27.0
	var life := 1.9
	var trail := 0.28
	var s_min := 0.50
	var s_max := 0.95
	var grav := -6.4
	var damp := 1.25
	var spread := 180.0
	var flat := 0.0
	match kind:
		"chrysanthemum":
			amount = _rng.randi_range(200, 300)
			speed = _rng.randf_range(22.0, 28.0)
			life = 2.25
			trail = 0.50
			grav = -6.8
			damp = 1.0
		"ring":
			amount = _rng.randi_range(170, 240)
			speed = _rng.randf_range(24.0, 32.0)
			life = 2.05
			flat = 1.0
			grav = -6.2
			damp = 1.15
			s_min = 0.42
			s_max = 0.80
		"willow":
			amount = _rng.randi_range(170, 250)
			speed = _rng.randf_range(17.0, 23.0)
			life = 3.30
			trail = 1.05
			grav = -4.2
			damp = 0.50
			s_min = 0.36
			s_max = 0.62
			c1 = GOLD
			c2 = GOLD
		"palm":
			amount = _rng.randi_range(90, 140)
			speed = _rng.randf_range(19.0, 26.0)
			life = 2.70
			trail = 0.85
			grav = -6.0
			damp = 0.85
			s_min = 1.05
			s_max = 1.90
			spread = 95.0
		"crackle":
			amount = _rng.randi_range(240, 320)
			speed = _rng.randf_range(22.0, 30.0)
			life = 1.55
			grav = -7.0
			damp = 1.5
			s_min = 0.34
			s_max = 0.62
			c1 = WHITE
			c2 = WHITE
		"double_in":
			amount = _rng.randi_range(90, 130)
			speed = _rng.randf_range(18.0, 20.5)
			life = 1.35
			grav = -6.0
			damp = 1.6
			s_min = 0.45
			s_max = 0.75
		"double_out":
			amount = _rng.randi_range(180, 260)
			speed = _rng.randf_range(30.0, 34.0)
			life = 1.90
			grav = -6.4
			damp = 1.25
		_:
			amount = _rng.randi_range(190, 260)
			speed = _rng.randf_range(24.0, 31.0)
			life = 1.75
			grav = -6.0
			damp = 1.35
	amount = clampi(int(amount * 1.8), 40, SPARKS_MAX)
	speed *= SHELL_SCALE
	life *= 1.25
	s_min *= 2.2
	s_max *= 2.2
	if not is_equal_approx(_last_spread[slot], spread):
		m.spread = spread
		_last_spread[slot] = spread
	if not is_equal_approx(_last_flat[slot], flat):
		m.flatness = flat
		_last_flat[slot] = flat
	m.gravity = Vector3(0.0, grav, 0.0)
	m.initial_velocity_min = speed * 0.84
	m.initial_velocity_max = speed
	m.damping_min = damp * 0.7
	m.damping_max = damp * 1.3
	m.scale_min = s_min
	m.scale_max = s_max
	if kind == "crackle":
		m.color_ramp = _crackle_ramp()
	else:
		m.color_ramp = _ramp(c1, c2, HOT)
	# the long streaks belong to the shells that hang in the air: willow, palm, chrysanthemum
	e.draw_pass_1 = _long_quad if trail >= 0.5 else _spark_quad
	e.lifetime = life + trail * 0.4
	e.amount_ratio = clampf(float(amount) / float(SPARKS_MAX), 0.05, 1.0)
	e.global_transform = Transform3D(basis, pos)
	e.restart()
	_slot_until[slot] = _now + life * 1.32 + trail + 0.25


func _expire_slots() -> void:
	for i in BURSTS:
		if _slot_until[i] > _now:
			continue
		if _burst_emit[i].emitting:
			_burst_emit[i].emitting = false


# ------------------------------------------------------------------ lights and flash sprites

func _flash(pos: Vector3, col: Color, kind: String) -> void:
	var li := _next_free(_light_t, _light_cursor)
	_light_cursor = (li + 1) % LIGHTS
	var l: OmniLight3D = _lights[li]
	if _light_t[li] <= 0.0:
		_lights_alive += 1
	l.global_position = pos
	var tint := col.lerp(Color.WHITE, 0.22)
	if l.light_color != tint:
		l.light_color = tint
	_light_peak[li] = _rng.randf_range(10.0, 17.0)
	_light_t[li] = LIGHT_FADE
	l.light_energy = _light_peak[li]
	l.visible = true

	var fi := _next_free(_flash_t, _flash_cursor)
	_flash_cursor = (fi + 1) % FLASHES
	if _flash_t[fi] <= 0.0:
		_flashes_alive += 1
	var node: MeshInstance3D = _flash_nodes[fi]
	var sz := 6.0
	if kind == "willow" or kind == "palm":
		sz = 4.5
	elif kind == "double":
		sz = 5.5
	elif kind == "crackle":
		sz = 4.0
	_flash_size[fi] = _rng.randf_range(sz * 0.85, sz * 1.25)
	_flash_col[fi] = col.lerp(Color.WHITE, 0.45) * 2.6
	_flash_t[fi] = FLASH_TIME
	node.global_position = pos
	node.scale = Vector3(_flash_size[fi], _flash_size[fi], 1.0)
	node.visible = true


## The next slot of a pool: the first idle one from `cursor`, else the one that expires first.
func _next_free(times: Array[float], cursor: int) -> int:
	var best := cursor
	for k in times.size():
		var i := (cursor + k) % times.size()
		if times[i] <= 0.0:
			return i
		if times[i] < times[best]:
			best = i
	return best


func _update_lights(delta: float) -> void:
	if _lights_alive == 0:
		return
	for i in LIGHTS:
		if _light_t[i] <= 0.0:
			continue
		_light_t[i] -= delta
		if _light_t[i] <= 0.0:
			_light_t[i] = 0.0
			_lights[i].light_energy = 0.0
			_lights[i].visible = false
			_lights_alive = maxi(_lights_alive - 1, 0)
			continue
		var k: float = _light_t[i] / LIGHT_FADE
		_lights[i].light_energy = _light_peak[i] * k * k


func _update_flashes(delta: float) -> void:
	if _flashes_alive == 0:
		return
	for i in FLASHES:
		if _flash_t[i] <= 0.0:
			continue
		_flash_t[i] -= delta
		if _flash_t[i] <= 0.0:
			_flash_t[i] = 0.0
			_flash_nodes[i].visible = false
			_flashes_alive = maxi(_flashes_alive - 1, 0)
			continue
		var k: float = _flash_t[i] / FLASH_TIME
		var s: float = _flash_size[i] * (1.0 + 4.0 * (1.0 - k))
		_flash_nodes[i].scale = Vector3(s, s, 1.0)
		var c: Color = _flash_col[i]
		c.a = k * k
		_flash_mat[i].albedo_color = c


# ------------------------------------------------------------------ materials

func _make_quad(spark: bool, length := 1.0) -> QuadMesh:
	var q := QuadMesh.new()
	q.size = Vector2(1.0, 1.0)
	if spark:
		q.size = Vector2(0.55, length)
		q.material = _spark_material()
	return q


func _spark_material() -> StandardMaterial3D:
	if _spark_mat != null:
		return _spark_mat
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = _streak_texture()
	# no billboard here: the emitter points every quad along its velocity and turns it to the camera
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_receive_shadows = true
	m.disable_ambient_light = true
	m.disable_fog = true
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	_spark_mat = m
	return m


## A spark streak: a bright head at the top (the leading end) that thins out toward the tail.
func _streak_texture() -> ImageTexture:
	if _streak_tex != null:
		return _streak_tex
	var w := 32
	var h := 128
	var img := Image.create(w, h, true, Image.FORMAT_RGBA8)
	for y in h:
		var v := float(y) / float(h - 1)
		var along := pow(1.0 - v, 1.5) * (0.30 + 0.70 * exp(-v * 10.0))
		for x in w:
			var u := (float(x) + 0.5) / float(w) - 0.5
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, clampf(along * exp(-u * u * 26.0), 0.0, 1.0)))
	img.generate_mipmaps()
	_streak_tex = ImageTexture.create_from_image(img)
	return _streak_tex


func _glow_material(hdr: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.albedo_texture = Tex.get_tex("glow")
	m.albedo_color = hdr
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.billboard_keep_scale = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_receive_shadows = true
	m.disable_ambient_light = true
	m.disable_fog = true
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	return m


## Sparks shrink to a speck as they burn out.  One shared curve for every emitter.
func _shrink_curve() -> CurveTexture:
	if _shrink != null:
		return _shrink
	var curve := Curve.new()
	curve.add_point(Vector2(0.0, 1.0))
	curve.add_point(Vector2(0.20, 1.0))
	curve.add_point(Vector2(0.60, 0.68))
	curve.add_point(Vector2(1.0, 0.14))
	_shrink = CurveTexture.new()
	_shrink.curve = curve
	return _shrink


## White glitter: the alpha dips and flares again on the way down, so the shell twinkles.
func _crackle_ramp() -> GradientTexture1D:
	if _crackle_tex != null:
		return _crackle_tex
	var white := WHITE
	var cols := PackedColorArray([
		Color(1.0, 1.0, 1.0) * 3.0,
		white * 2.2,
		Color(white.r, white.g, white.b, 0.25) * 2.0,
		white * 3.2,
		Color(white.r, white.g, white.b, 0.4) * 1.6,
		Color(white.r * COOL_DOWN, white.g * COOL_DOWN, white.b * COOL_DOWN, 0.0),
	])
	var offs := PackedFloat32Array([0.0, 0.12, 0.26, 0.42, 0.68, 1.0])
	var g := Gradient.new()
	g.colors = cols
	g.offsets = offs
	var t := GradientTexture1D.new()
	t.gradient = g
	t.use_hdr = true
	_crackle_tex = t
	return t


## White-hot core -> shell colour -> second colour -> transparent, as an HDR ramp.
func _ramp(c1: Color, c2: Color, hot: float) -> GradientTexture1D:
	var a := c1.to_rgba32()
	var b := c2.to_rgba32()
	var h := int(roundf(hot * 100.0))
	var row: Dictionary = _ramps.get(a, {})
	var tail: Dictionary = row.get(b, {})
	if tail.has(h):
		return tail[h]
	var mid := 0.45
	if a != b:
		mid = 0.52
	var cols := PackedColorArray([
		Color(1.0, 1.0, 1.0) * hot,
		c1 * (hot * 0.86),
		c1 * (hot * 0.70),
		c2 * (hot * 0.46),
		Color(c2.r * COOL_DOWN, c2.g * COOL_DOWN, c2.b * COOL_DOWN, 0.0),
	])
	var offs := PackedFloat32Array([0.0, 0.09, 0.34, mid + 0.26, 1.0])
	var g := Gradient.new()
	g.colors = cols
	g.offsets = offs
	g.interpolation_mode = Gradient.GRADIENT_INTERPOLATE_CUBIC
	var t := GradientTexture1D.new()
	t.gradient = g
	t.use_hdr = true
	tail[h] = t
	row[b] = tail
	_ramps[a] = row
	return t


func _snd(sound: String, pos: Vector3, vol_db: float, pitch_min: float, pitch_max: float, dist: float) -> void:
	if sound == "":
		return
	var pitch := pitch_min
	if pitch_max > pitch_min:
		pitch = _rng.randf_range(pitch_min, pitch_max)
	Sfx.play(sound, pos, vol_db, pitch, dist)
