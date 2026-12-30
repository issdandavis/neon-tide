class_name Weather
extends Node3D
## NEON TIDE weather: clouds roll in, it rains, the roads soak, lightning hits and it clears again.
##
## A small state machine (CLEAR -> OVERCAST -> RAIN -> CLEARING) drives the DayNight
## hooks `overcast`, `rain` and `lightning`, the global shader parameter `nt_wet` and a
## camera-following rain volume plus a ground splash layer. Everything fades out while the
## camera is under cover (a ray straight up hits the world layer within 30 m).
##
##   var w := preload("res://scripts/fx/weather.gd").new()
##   add_child(w)
##   w.force_rain(1.0)   # force_clear() hands control back and lets the sky brighten

signal rain_started
signal rain_stopped

enum State { CLEAR, OVERCAST, RAIN, CLEARING }

# ------------------------------------------------------------------ timing (seconds)
const CLOUD_IN_TIME := 60.0          ## clouds roll in
const RAIN_MIN_TIME := 120.0         ## shortest downpour
const RAIN_MAX_TIME := 300.0         ## longest downpour
const RAIN_ATTACK := 0.14            ## fraction of the downpour spent building up
const RAIN_RELEASE := 0.22           ## fraction spent tapering off
const CLEAR_TIME := 40.0             ## rain fades out
const CLOUD_OUT_TIME := 90.0         ## the overcast breaks up
const WET_TIME := 45.0               ## nt_wet 0 -> 1 in the rain
const DRY_TIME := 180.0              ## nt_wet 1 -> 0 once it stops
const FIRST_RAIN_MIN := 300.0        ## first downpour 5-9 minutes after start
const FIRST_RAIN_MAX := 540.0
const GAP_MIN := 400.0               ## then every 7-15 minutes
const GAP_MAX := 880.0
const FORCE_CLOUD_TIME := 15.0       ## clouds obey force_rain/force_clear quickly
const MAX_STEP := 0.02               ## state machine substep (robust at high time_scale)

# ------------------------------------------------------------------ rain volume
const RAIN_BOX := Vector3(14.0, 8.0, 14.0)   ## half extents: 28 x 16 x 28 m
const RAIN_AHEAD := 6.0                      ## centred slightly ahead of the camera
const RAIN_LIFT := 10.0                      ## box bottom sits at camera height + 2 m
const RAIN_CLEAR_HEIGHT := 2.0               ## streaks die below this (camera space)
const RAIN_FALL_MIN := 18.0
const RAIN_FALL_MAX := 24.0
const RAIN_LIFETIME := 1.15
const RAIN_ALPHA_DAY := 0.30
const RAIN_ALPHA_NIGHT := 0.16
const RAIN_AMOUNTS := [2500, 3300, 4600, 6000]   ## by quality (low .. ultra)
const SPLASH_AMOUNTS := [90, 140, 220, 320]
const SPLASH_RADIUS := 11.0
const COVER_RAY := 30.0                      ## bridges, roofs
const COVER_FADE := 0.5                      ## fade out in 0.5 s under cover
const COVER_DUCK := 0.35                     ## rain still audible (muffled) under cover
const RAY_INTERVAL := 0.12

# ------------------------------------------------------------------ lightning
const HEAVY_RAIN := 0.55
const STRIKE_MIN := 12.0
const STRIKE_MAX := 40.0
const FLASH_ENERGY := 2.5
const FLASH_COLOR := Color(0.72, 0.82, 1.0)
const CLOSE_STRIKE := 600.0                  ## metres: full camera shake
const SHAKE_STRENGTH := 0.15

const RAIN_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform vec4 tint : source_color = vec4(0.74, 0.82, 0.96, 0.28);
uniform float clear_height = 2.0;

varying vec4 v_color;

void vertex() {
	v_color = COLOR;
}

void fragment() {
	// VERTEX is the fragment position in view space; INV_VIEW_MATRIX turns it back into
	// world space so the cut stays horizontal when the camera rolls (aircraft, photo mode).
	vec3 wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float cam_y = INV_VIEW_MATRIX[3].y;
	float kill = smoothstep(cam_y - 1.6, cam_y + clear_height, wpos.y);
	float taper = smoothstep(0.0, 0.18, UV.y) * (1.0 - smoothstep(0.82, 1.0, UV.y));
	ALBEDO = tint.rgb * v_color.rgb;
	ALPHA = tint.a * v_color.a * kill * taper;
}
"""

## Rain intensity, 0 (dry) .. 1 (downpour).
var intensity := 0.0
## Wetness written to the `nt_wet` global shader parameter, 0 .. 1.
var wet := 0.0
## Current State.
var state := State.CLEAR

var rain_particles: GPUParticles3D
var splash_particles: GPUParticles3D
var flash_light: DirectionalLight3D

## Diagnostics (also used by the headless test).
var strikes := 0
var thunders := 0
var peak_flash := 0.0

var _overcast := 0.0
var _overcast_target := 0.0
var _overcast_rate := 1.0 / CLOUD_OUT_TIME
var _flash_level := 0.0
var _state_t := 0.0
var _next_rain := FIRST_RAIN_MIN
var _rain_dur := RAIN_MIN_TIME
var _rain_peak := 0.8
var _clear_from := 0.0
var _strike_timer := STRIKE_MIN
var _time := 0.0

var _forced := false
var _forced_value := 0.0

var _cover_vis := 1.0
var _covered := false
var _ray_t := 0.0
var _has_ground := false
var _ground_pos := Vector3.ZERO

var _wet_sent := -1.0
var _night_sent := -1.0
var _quality := -1
var _snd_gain := 0.0
var _was_raining := false
var _last_cam := Vector3.ZERO
var _cam_init := false

var _pulses: Array[Dictionary] = []
var _thunder: Array[Dictionary] = []
var _wind := Vector3(4.0, 0.0, 1.5)

var _rng := RandomNumberGenerator.new()
var _rain_mat: ShaderMaterial
var _rain_pm: ParticleProcessMaterial
var _splash_mat: StandardMaterial3D
var _snd: AudioStreamPlayer


func _ready() -> void:
	_rng.randomize()
	_next_rain = _rng.randf_range(FIRST_RAIN_MIN, FIRST_RAIN_MAX)
	_build_rain()
	_build_splash()
	_build_flash()
	_build_sound()


# ------------------------------------------------------------------------- public API

## Force a rain intensity (0 .. 1). The state machine stops scheduling until force_clear().
func force_rain(v: float) -> void:
	_forced = true
	_forced_value = clampf(v, 0.0, 1.0)
	if _forced_value > 0.02:
		if state != State.RAIN:
			state = State.RAIN
			_state_t = 0.0
		_strike_timer = _rng.randf_range(STRIKE_MIN, STRIKE_MAX)


## Hand control back to the state machine and let the rain fade, then the roads dry.
func force_clear() -> void:
	_forced = false
	_forced_value = 0.0
	state = State.CLEARING
	_state_t = 0.0
	_clear_from = intensity
	_overcast_target = 0.0
	_overcast_rate = 1.0 / CLOUD_OUT_TIME


func is_raining() -> bool:
	return intensity > 0.02


func state_name() -> String:
	match state:
		State.CLEAR:
			return "clear"
		State.OVERCAST:
			return "overcast"
		State.RAIN:
			return "rain"
		_:
			return "clearing"


func is_forced() -> bool:
	return _forced


# ------------------------------------------------------------------------- frame loop

func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	var steps := clampi(int(ceil(delta / MAX_STEP)), 1, 256)
	var h := delta / float(steps)
	for _i in steps:
		_step(h)
	_apply(delta)


func _step(dt: float) -> void:
	_time += dt
	_wind = Vector3(sin(_time * 0.23) * 5.0 + sin(_time * 0.071) * 2.0, 0.0,
			cos(_time * 0.17) * 4.0 + cos(_time * 0.061) * 1.5)
	if _forced:
		_overcast_target = clampf(0.55 + 0.45 * _forced_value, 0.0, 1.0)
		_overcast_rate = 1.0 / FORCE_CLOUD_TIME
		intensity = Util.damp(intensity, _forced_value, 2.2, dt)
		if intensity < 0.0005:
			intensity = 0.0
	else:
		_step_state(dt)
	_overcast = move_toward(_overcast, _overcast_target, _overcast_rate * dt)
	if intensity > HEAVY_RAIN:
		_strike_timer -= dt
		if _strike_timer <= 0.0:
			_strike()
			_strike_timer = _rng.randf_range(STRIKE_MIN, STRIKE_MAX)
	_step_wet(dt)
	_step_flash(dt)


func _step_state(dt: float) -> void:
	_state_t += dt
	match state:
		State.CLEAR:
			intensity = 0.0
			_overcast_target = 0.0
			_overcast_rate = 1.0 / CLOUD_OUT_TIME
			if _state_t >= _next_rain:
				_enter_overcast()
		State.OVERCAST:
			intensity = 0.0
			_overcast_target = 1.0
			_overcast_rate = 1.0 / CLOUD_IN_TIME
			if _state_t >= CLOUD_IN_TIME:
				_enter_rain()
		State.RAIN:
			_overcast_target = 1.0
			_overcast_rate = 1.0 / CLOUD_IN_TIME
			intensity = _rain_profile()
			if _state_t >= _rain_dur:
				_enter_clearing()
		_:
			_overcast_target = 0.0
			_overcast_rate = 1.0 / CLOUD_OUT_TIME
			var f := clampf(_state_t / CLEAR_TIME, 0.0, 1.0)
			intensity = _clear_from * (1.0 - f * f * (3.0 - 2.0 * f))
			if _state_t >= CLEAR_TIME:
				intensity = 0.0
				_enter_clear(_rng.randf_range(GAP_MIN, GAP_MAX))


func _enter_clear(gap: float) -> void:
	state = State.CLEAR
	_state_t = 0.0
	_next_rain = gap
	intensity = 0.0


func _enter_overcast() -> void:
	state = State.OVERCAST
	_state_t = 0.0
	intensity = 0.0


func _enter_rain() -> void:
	state = State.RAIN
	_state_t = 0.0
	_rain_dur = _rng.randf_range(RAIN_MIN_TIME, RAIN_MAX_TIME)
	_rain_peak = _rng.randf_range(0.45, 1.0)
	_strike_timer = _rng.randf_range(STRIKE_MIN, STRIKE_MAX)


func _enter_clearing() -> void:
	state = State.CLEARING
	_state_t = 0.0
	_clear_from = intensity


func _rain_profile() -> float:
	var d := _rain_dur
	var attack := clampf(d * RAIN_ATTACK, 6.0, 25.0)
	var release := clampf(d * RAIN_RELEASE, 8.0, 40.0)
	var t := _state_t
	var e := 1.0
	if t < attack:
		e = Util.sstep(0.0, attack, t)
	elif t > d - release:
		e = Util.sstep(d, d - release, t)
	var gust := 0.84 + 0.16 * sin(_time * 0.83) * sin(_time * 0.31 + 1.7)
	return clampf(_rain_peak * e * gust, 0.0, 1.0)


func _step_wet(dt: float) -> void:
	if intensity > 0.02:
		wet = min(1.0, wet + dt * clampf(intensity * 1.3, 0.25, 1.0) / WET_TIME)
	else:
		wet = max(0.0, wet - dt / DRY_TIME)


# ------------------------------------------------------------------------- lightning

func _step_flash(dt: float) -> void:
	var level := 0.0
	if not _pulses.is_empty():
		var keep: Array[Dictionary] = []
		for p: Dictionary in _pulses:
			var t := float(p["t"]) + dt
			p["t"] = t
			var dur: float = max(float(p["dur"]), 0.001)
			var x := t / dur
			if x < 1.0:
				if x > 0.0:
					var amp := float(p["amp"])
					level = max(level, amp * pow(1.0 - x, 1.2) * Util.sstep(0.0, 0.02, t))
				keep.append(p)
		_pulses = keep
	_flash_level = level
	peak_flash = max(peak_flash, level * FLASH_ENERGY)
	if not _thunder.is_empty():
		var waiting: Array[Dictionary] = []
		for q: Dictionary in _thunder:
			var t2 := float(q["t"]) - dt
			q["t"] = t2
			if t2 > 0.0:
				waiting.append(q)
			else:
				var pos: Vector3 = q["pos"]
				Sfx.play(str(q["sound"]), pos, float(q["db"]), float(q["pitch"]), 900.0)
				thunders += 1
		_thunder = waiting


## One storm strike: 1-3 quick flashes, a thunder clap with a delay and a jolt of the camera.
func _strike() -> void:
	strikes += 1
	var dist := _rng.randf_range(250.0, 3000.0)
	var n := _rng.randi_range(1, 3)
	var offset := 0.0
	for i in n:
		var dur := _rng.randf_range(0.06, 0.10)
		var amp: float = _rng.randf_range(0.9, 1.0) if i == 0 else _rng.randf_range(0.4, 0.8)
		_pulses.append({"t": -offset, "dur": dur, "amp": amp})
		offset += dur + _rng.randf_range(0.01, 0.03)
	if flash_light != null:
		var dir := Vector3(_rng.randf_range(-0.6, 0.6), -1.0, _rng.randf_range(-0.6, 0.6)).normalized()
		flash_light.basis = Basis.looking_at(dir, Vector3.UP if absf(dir.y) < 0.99 else Vector3.FORWARD)
	var near := clampf(dist / 3000.0, 0.0, 1.0)
	var cam := Game.camera
	var cam_pos := global_position
	if cam != null:
		cam_pos = cam.global_position
	_thunder.append({
		"t": 0.6 + 2.4 * near,
		"pos": cam_pos + Vector3(_rng.randf_range(-35.0, 35.0), 45.0, _rng.randf_range(-35.0, 35.0)),
		"db": -3.0 - 11.0 * near,
		"pitch": 1.0 - 0.12 * near,
		"sound": "thunder",
	})
	# close strikes kick the camera, distant ones only rumble in the frame
	var strength: float = max(0.03, SHAKE_STRENGTH * Util.sstep(2600.0, CLOSE_STRIKE, dist))
	Game.camera_shake.emit(strength, cam_pos)


# ------------------------------------------------------------------------- visuals

func _apply(delta: float) -> void:
	if _ray_t <= 0.0:
		_ray_t = RAY_INTERVAL
		_refresh_rays()
	else:
		_ray_t -= delta
	_cover_vis = move_toward(_cover_vis, 0.0 if _covered else 1.0, delta / COVER_FADE)

	var env := _daynight()
	if env != null:
		env.overcast = clampf(_overcast, 0.0, 1.0)
		env.rain = clampf(intensity, 0.0, 1.0)
		env.lightning = clampf(_flash_level, 0.0, 1.0)

	if flash_light != null:
		flash_light.light_energy = _flash_level * FLASH_ENERGY
		flash_light.visible = _flash_level > 0.004

	if absf(wet - _wet_sent) > 0.0008:
		_wet_sent = wet
		RenderingServer.global_shader_parameter_set(&"nt_wet", clampf(wet, 0.0, 1.0))

	_update_quality()

	var cam := Game.camera
	var cam_pos := global_position
	var fwd := Vector3.FORWARD
	if cam != null:
		cam_pos = cam.global_position
		var f := -cam.global_basis.z
		f.y = 0.0
		fwd = f.normalized() if f.length_squared() > 0.0001 else Vector3.FORWARD
		if _cam_init and _last_cam.distance_to(cam_pos) > 150.0:
			if rain_particles != null:
				rain_particles.restart()
		_cam_init = true
		_last_cam = cam_pos

	var vis := clampf(intensity * _cover_vis, 0.0, 1.0)
	if rain_particles != null:
		rain_particles.global_position = cam_pos + fwd * RAIN_AHEAD + Vector3.UP * RAIN_LIFT
		rain_particles.amount_ratio = vis
		rain_particles.emitting = vis > 0.004
	if splash_particles != null:
		var splash_on := vis > 0.004 and _has_ground and not _covered
		splash_particles.emitting = splash_on
		splash_particles.amount_ratio = vis if splash_on else 0.0
		if _has_ground:
			splash_particles.global_position = _ground_pos + Vector3.UP * 0.06
	if _rain_pm != null:
		_rain_pm.gravity = Vector3(_wind.x, -2.0, _wind.z)

	var night := clampf(Game.night_factor, 0.0, 1.0)
	if _rain_mat != null and absf(night - _night_sent) > 0.02:
		_night_sent = night
		var b := lerpf(1.0, 0.55, night)
		_rain_mat.set_shader_parameter("tint",
				Color(0.74 * b, 0.82 * b, 0.96 * b, lerpf(RAIN_ALPHA_DAY, RAIN_ALPHA_NIGHT, night)))
		if _splash_mat != null:
			_splash_mat.albedo_color = Color(1.0, 1.0, 1.0, lerpf(1.0, 0.55, night))

	if _snd != null:
		# under a bridge or a roof the rain is muffled, not gone
		var snd_vis: float = clampf(intensity * lerpf(COVER_DUCK, 1.0, _cover_vis), 0.0, 1.0)
		var target: float = 0.0 if snd_vis <= 0.002 else 0.05 + 0.62 * snd_vis
		_snd_gain = Util.damp(_snd_gain, target, 3.0, delta)
		_snd.volume_db = linear_to_db(max(_snd_gain, 0.0001))
		_snd.pitch_scale = 0.94 + 0.10 * snd_vis

	var raining := intensity > 0.02
	if raining and not _was_raining:
		_was_raining = true
		rain_started.emit()
	elif not raining and _was_raining:
		_was_raining = false
		rain_stopped.emit()


func _refresh_rays() -> void:
	if not is_inside_tree():
		return
	var cam := Game.camera
	if cam == null:
		return
	var space := get_world_3d().direct_space_state
	if space == null:
		return
	var eye := cam.global_position
	var up_q := PhysicsRayQueryParameters3D.create(eye + Vector3.UP * 0.3,
			eye + Vector3.UP * COVER_RAY, Game.LAYER_WORLD)
	_covered = not space.intersect_ray(up_q).is_empty()
	if not _covered:
		# bridge decks and roofs are triangle meshes without back-face collision, so the
		# upward ray slips through them: probe from the top of the volume downwards instead
		var roof_q := PhysicsRayQueryParameters3D.create(eye + Vector3.UP * COVER_RAY,
				eye + Vector3.UP * 1.0, Game.LAYER_WORLD)
		_covered = not space.intersect_ray(roof_q).is_empty()
	var down_q := PhysicsRayQueryParameters3D.create(eye + Vector3.UP * 0.4,
			eye - Vector3.UP * 60.0, Game.LAYER_WORLD)
	var hit := space.intersect_ray(down_q)
	_has_ground = not hit.is_empty()
	if _has_ground:
		var p: Vector3 = hit["position"]
		_ground_pos = p


func _update_quality() -> void:
	var q := Game.quality()
	if q == _quality:
		return
	_quality = q
	var qi := clampi(q, 0, 3)
	if rain_particles != null:
		rain_particles.amount = int(RAIN_AMOUNTS[qi])
	if splash_particles != null:
		splash_particles.amount = int(SPLASH_AMOUNTS[qi])


func _daynight() -> DayNight:
	var m: Variant = Game.main
	if m == null:
		return null
	var e: Variant = m.get("env")
	if e == null:
		return null
	return e as DayNight


## Never leave the sky overcast or the roads wet when the node is removed.
func _exit_tree() -> void:
	_snd_gain = 0.0
	if _snd != null:
		_snd.stop()
	var env := _daynight()
	if env != null:
		env.overcast = 0.0
		env.rain = 0.0
		env.lightning = 0.0
	RenderingServer.global_shader_parameter_set(&"nt_wet", 0.0)


# ------------------------------------------------------------------------- construction

func _build_rain() -> void:
	var shader := Shader.new()
	shader.code = RAIN_SHADER
	_rain_mat = ShaderMaterial.new()
	_rain_mat.shader = shader
	_rain_mat.set_shader_parameter("tint", Color(0.74, 0.82, 0.96, RAIN_ALPHA_DAY))
	_rain_mat.set_shader_parameter("clear_height", RAIN_CLEAR_HEIGHT)

	var quad := QuadMesh.new()
	quad.size = Vector2(0.028, 0.62)
	quad.material = _rain_mat

	_rain_pm = ParticleProcessMaterial.new()
	_rain_pm.direction = Vector3(0.0, -1.0, 0.0)
	_rain_pm.spread = 4.0
	_rain_pm.initial_velocity_min = RAIN_FALL_MIN
	_rain_pm.initial_velocity_max = RAIN_FALL_MAX
	_rain_pm.gravity = Vector3(_wind.x, -2.0, _wind.z)
	_rain_pm.damping_min = 0.0
	_rain_pm.damping_max = 0.4
	_rain_pm.scale_min = 0.8
	_rain_pm.scale_max = 1.4
	_rain_pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	_rain_pm.emission_box_extents = RAIN_BOX
	_rain_pm.lifetime_randomness = 0.25
	_rain_pm.color = Color(1.0, 1.0, 1.0, 1.0)
	_rain_pm.color_ramp = _ramp([Color(1, 1, 1, 0.0), Color(1, 1, 1, 1.0), Color(1, 1, 1, 1.0),
			Color(1, 1, 1, 0.0)], [0.0, 0.12, 0.86, 1.0])

	rain_particles = GPUParticles3D.new()
	rain_particles.name = "Rain"
	rain_particles.amount = int(RAIN_AMOUNTS[clampi(Game.quality(), 0, 3)])
	rain_particles.amount_ratio = 0.0
	rain_particles.lifetime = RAIN_LIFETIME
	rain_particles.preprocess = 0.5
	rain_particles.local_coords = false
	rain_particles.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
	rain_particles.explosiveness = 0.0
	rain_particles.randomness = 0.5
	rain_particles.fixed_fps = 0
	rain_particles.interpolate = true
	rain_particles.fract_delta = true
	rain_particles.visibility_aabb = AABB(Vector3(-40.0, -40.0, -40.0), Vector3(80.0, 80.0, 80.0))
	rain_particles.process_material = _rain_pm
	rain_particles.draw_pass_1 = quad
	rain_particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rain_particles.emitting = false
	add_child(rain_particles)


func _build_splash() -> void:
	var mat := StandardMaterial3D.new()
	_splash_mat = mat
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_MIX
	mat.vertex_color_use_as_albedo = true
	mat.albedo_texture = Tex.get_tex("glow", Color(1.0, 1.0, 1.0, 0.5))
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.billboard_keep_scale = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.disable_receive_shadows = true
	mat.disable_ambient_light = true
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	var quad := QuadMesh.new()
	quad.size = Vector2(0.15, 0.15)
	quad.material = mat

	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3(0.0, 1.0, 0.0)
	pm.spread = 70.0
	pm.initial_velocity_min = 0.5
	pm.initial_velocity_max = 1.7
	pm.gravity = Vector3(0.0, -9.0, 0.0)
	pm.scale_min = 0.35
	pm.scale_max = 0.95
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(SPLASH_RADIUS, 0.02, SPLASH_RADIUS)
	pm.color = Color(0.78, 0.86, 0.96, 0.30)
	pm.color_ramp = _ramp([Color(1, 1, 1, 0.0), Color(1, 1, 1, 0.85), Color(1, 1, 1, 0.0)],
			[0.0, 0.25, 1.0])

	splash_particles = GPUParticles3D.new()
	splash_particles.name = "Splash"
	splash_particles.amount = int(SPLASH_AMOUNTS[clampi(Game.quality(), 0, 3)])
	splash_particles.amount_ratio = 0.0
	splash_particles.lifetime = 0.32
	splash_particles.local_coords = false
	splash_particles.explosiveness = 0.0
	splash_particles.randomness = 0.6
	splash_particles.fixed_fps = 0
	splash_particles.interpolate = true
	splash_particles.fract_delta = true
	splash_particles.visibility_aabb = AABB(Vector3(-16.0, -2.0, -16.0), Vector3(32.0, 6.0, 32.0))
	splash_particles.process_material = pm
	splash_particles.draw_pass_1 = quad
	splash_particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	splash_particles.emitting = false
	add_child(splash_particles)


func _build_flash() -> void:
	flash_light = DirectionalLight3D.new()
	flash_light.name = "Lightning"
	flash_light.light_color = FLASH_COLOR
	flash_light.light_energy = 0.0
	flash_light.shadow_enabled = false
	flash_light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	flash_light.visible = false
	flash_light.basis = Basis.looking_at(Vector3(0.25, -1.0, 0.15).normalized(), Vector3.UP)
	add_child(flash_light)


func _build_sound() -> void:
	var p := Sfx.make_loop("rain_loop", self, false, "Ambient")
	if p is AudioStreamPlayer:
		_snd = p as AudioStreamPlayer
		_snd.name = "RainLoop"
		_snd.volume_db = -80.0
		_snd.play()


static func _ramp(colors: Array, offsets: Array) -> GradientTexture1D:
	var g := Gradient.new()
	var cols := PackedColorArray()
	for c: Color in colors:
		cols.append(c)
	g.colors = cols
	var offs := PackedFloat32Array()
	for o: float in offsets:
		offs.append(o)
	g.offsets = offs
	var t := GradientTexture1D.new()
	t.gradient = g
	return t
