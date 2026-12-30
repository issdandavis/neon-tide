class_name DayNight
extends Node3D
## Sun, moon, sky, atmosphere and exposure driven by Game.time_of_day.

const HOURS := [0.0, 4.9, 5.6, 6.2, 7.5, 12.0, 16.0, 17.4, 18.5, 18.95, 19.4, 20.2, 24.0]

const ZENITH := [
	Color(0.004, 0.007, 0.020), Color(0.004, 0.007, 0.020), Color(0.050, 0.075, 0.210), Color(0.130, 0.230, 0.520),
	Color(0.120, 0.320, 0.760), Color(0.085, 0.270, 0.760), Color(0.095, 0.280, 0.740), Color(0.120, 0.250, 0.620),
	Color(0.130, 0.190, 0.500), Color(0.090, 0.100, 0.360), Color(0.035, 0.045, 0.170), Color(0.008, 0.012, 0.035),
	Color(0.006, 0.010, 0.028)]
const HORIZON := [
	Color(0.020, 0.022, 0.045), Color(0.020, 0.022, 0.045), Color(0.30, 0.20, 0.26), Color(0.62, 0.52, 0.58),
	Color(0.62, 0.76, 0.92), Color(0.52, 0.73, 0.95), Color(0.58, 0.76, 0.92), Color(0.72, 0.72, 0.80),
	Color(0.66, 0.52, 0.62), Color(0.52, 0.34, 0.50), Color(0.26, 0.15, 0.30), Color(0.045, 0.038, 0.080),
	Color(0.030, 0.030, 0.060)]
const GLOW_COLOR := [
	Color(0.3, 0.1, 0.2), Color(0.3, 0.1, 0.2), Color(1.0, 0.42, 0.22), Color(1.0, 0.55, 0.25),
	Color(1.0, 0.85, 0.62), Color(1.0, 0.95, 0.85), Color(1.0, 0.90, 0.70), Color(1.0, 0.62, 0.26),
	Color(1.0, 0.42, 0.14), Color(1.0, 0.32, 0.20), Color(0.8, 0.25, 0.30), Color(0.3, 0.1, 0.2),
	Color(0.3, 0.1, 0.2)]
const GLOW_STRENGTH := [0.0, 0.0, 0.9, 1.5, 0.8, 0.5, 0.7, 1.2, 1.8, 1.7, 0.9, 0.0, 0.0]
const CLOUD_LIT := [
	Color(0.030, 0.036, 0.060), Color(0.030, 0.036, 0.060), Color(0.80, 0.42, 0.36), Color(1.00, 0.68, 0.48),
	Color(1.0, 1.0, 1.0), Color(1.05, 1.05, 1.05), Color(1.0, 0.98, 0.94), Color(1.05, 0.84, 0.62),
	Color(1.10, 0.56, 0.34), Color(1.00, 0.42, 0.40), Color(0.36, 0.20, 0.34), Color(0.07, 0.08, 0.12),
	Color(0.060, 0.070, 0.110)]
const CLOUD_DARK := [
	Color(0.010, 0.012, 0.024), Color(0.010, 0.012, 0.024), Color(0.16, 0.12, 0.20), Color(0.32, 0.26, 0.36),
	Color(0.58, 0.64, 0.74), Color(0.62, 0.68, 0.78), Color(0.60, 0.66, 0.76), Color(0.48, 0.44, 0.55),
	Color(0.34, 0.25, 0.42), Color(0.22, 0.16, 0.32), Color(0.08, 0.07, 0.15), Color(0.02, 0.025, 0.045),
	Color(0.018, 0.022, 0.040)]
const FOG_DENSITY := [0.0007, 0.0007, 0.0012, 0.0012, 0.0006, 0.0004, 0.00045, 0.0006, 0.0007, 0.0008, 0.0008, 0.0007, 0.0007]
const VFOG_DENSITY := [0.0020, 0.0020, 0.0040, 0.0040, 0.0018, 0.0012, 0.0014, 0.0024, 0.0030, 0.0030, 0.0026, 0.0020, 0.0020]
const EXPOSURE := [1.2, 1.2, 1.1, 0.95, 0.9, 0.88, 0.9, 0.92, 0.95, 1.05, 1.12, 1.2, 1.2]
const AMBIENT := [
	Color(0.12, 0.16, 0.30), Color(0.12, 0.16, 0.30), Color(0.30, 0.30, 0.45), Color(0.45, 0.45, 0.60),
	Color(0.55, 0.65, 0.85), Color(0.55, 0.65, 0.85), Color(0.55, 0.65, 0.85), Color(0.60, 0.60, 0.75),
	Color(0.55, 0.48, 0.65), Color(0.40, 0.36, 0.60), Color(0.26, 0.28, 0.50), Color(0.20, 0.26, 0.45),
	Color(0.20, 0.26, 0.45)]

var sun: DirectionalLight3D
var moon: DirectionalLight3D
var env: Environment
var sky_mat: ShaderMaterial
var sun_dir := Vector3.UP
var moon_dir := Vector3.DOWN
var night := 0.0
var _last_time := -1.0
var _last_quality := -1

## Weather hooks, written by the weather system (0..1).
var overcast := 0.0      ## 0 clear sky .. 1 fully overcast
var rain := 0.0          ## 0 dry .. 1 downpour (adds haze)
var lightning := 0.0     ## brief sky flash
var _last_overcast := -1.0
var _last_rain := -1.0
var _last_lightning := -1.0


static func sun_direction(h: float) -> Vector3:
	var el: float
	var az: float
	if h >= 6.0 and h < 19.0:
		var t := (h - 6.0) / 13.0
		el = deg_to_rad(62.0) * sin(PI * t)
		az = deg_to_rad(90.0 + 180.0 * t)
	else:
		var hn := h if h >= 19.0 else h + 24.0
		var t := (hn - 19.0) / 11.0
		el = -deg_to_rad(42.0) * sin(PI * t)
		az = deg_to_rad(270.0 + 180.0 * t)
	var ce := cos(el)
	return Vector3(sin(az) * ce, sin(el), -cos(az) * ce)


static func _col(keys: Array, h: float) -> Color:
	var i := 0
	while i < HOURS.size() - 2 and h >= HOURS[i + 1]:
		i += 1
	var t := clampf((h - HOURS[i]) / (HOURS[i + 1] - HOURS[i]), 0.0, 1.0)
	return (keys[i] as Color).lerp(keys[i + 1] as Color, t)


static func _flt(keys: Array, h: float) -> float:
	var i := 0
	while i < HOURS.size() - 2 and h >= HOURS[i + 1]:
		i += 1
	var t := clampf((h - HOURS[i]) / (HOURS[i + 1] - HOURS[i]), 0.0, 1.0)
	return lerpf(keys[i], keys[i + 1], t)


static func _v3(c: Color) -> Vector3:
	return Vector3(c.r, c.g, c.b)


static func _up_for(d: Vector3) -> Vector3:
	return Vector3.UP if absf(d.y) < 0.99 else Vector3.FORWARD


func _ready() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 300.0
	sun.directional_shadow_blend_splits = true
	sun.shadow_bias = 0.05
	sun.shadow_normal_bias = 1.5
	sun.light_angular_distance = 0.35
	add_child(sun)
	moon = DirectionalLight3D.new()
	moon.name = "Moon"
	moon.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	moon.shadow_enabled = true
	moon.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	moon.directional_shadow_max_distance = 160.0
	moon.directional_shadow_blend_splits = true
	moon.shadow_bias = 0.05
	moon.shadow_normal_bias = 1.5
	moon.light_color = Color(0.62, 0.72, 1.0)
	add_child(moon)

	sky_mat = ShaderMaterial.new()
	sky_mat.shader = preload("res://shaders/sky.gdshader")
	sky_mat.set_shader_parameter("noise_tex", Tex.get_tex("cloud_noise", Color(0.5, 0.5, 0.5, 0.5)))
	var sky := Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_256
	sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL

	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.85
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_white = 6.0
	env.glow_enabled = true
	env.glow_intensity = 0.5
	env.glow_strength = 1.0
	env.glow_bloom = 0.03
	env.glow_hdr_threshold = 1.25
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_aerial_perspective = 0.85
	env.fog_sun_scatter = 0.25
	env.fog_sky_affect = 0.0
	env.volumetric_fog_anisotropy = 0.65
	env.volumetric_fog_length = 180.0
	env.volumetric_fog_detail_spread = 2.0
	env.volumetric_fog_ambient_inject = 0.25
	env.volumetric_fog_sky_affect = 0.0
	env.ssao_radius = 1.4
	env.ssao_intensity = 1.6
	env.ssao_power = 1.6
	env.ssao_detail = 0.5
	env.ssao_horizon = 0.06
	env.ssao_sharpness = 0.98
	env.ssao_light_affect = 0.15
	env.ssr_max_steps = 48
	env.ssr_fade_in = 0.15
	env.ssr_fade_out = 2.0
	env.ssr_depth_tolerance = 0.3
	env.sdfgi_cascades = 4
	env.sdfgi_min_cell_size = 0.4
	env.sdfgi_use_occlusion = true
	env.sdfgi_read_sky_light = true
	env.sdfgi_bounce_feedback = 0.5
	env.ssil_radius = 4.0
	env.ssil_intensity = 1.0
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.06
	env.adjustment_saturation = 1.12
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)
	apply(Game.time_of_day)


func _process(_delta: float) -> void:
	var h := Game.time_of_day
	var q := Game.quality()
	if (absf(h - _last_time) > 0.0015 or q != _last_quality or absf(overcast - _last_overcast) > 0.002
			or absf(rain - _last_rain) > 0.004 or absf(lightning - _last_lightning) > 0.002):
		_last_time = h
		_last_quality = q
		_last_overcast = overcast
		_last_rain = rain
		_last_lightning = lightning
		apply(h)


func apply(h: float) -> void:
	sun_dir = sun_direction(h)
	moon_dir = sun_direction(fposmod(h + 12.5, 24.0))
	var se := sun_dir.y
	var me := moon_dir.y
	night = Util.sstep(0.10, -0.14, se)
	Game.night_factor = night
	var oc := clampf(overcast, 0.0, 1.0)
	var rn := clampf(rain, 0.0, 1.0)
	var fl := clampf(lightning, 0.0, 1.0)

	# weather: overcast greys and darkens the sky, hides the sun and thickens the haze
	var zen := _col(ZENITH, h)
	var hor := _col(HORIZON, h)
	var zl := zen.get_luminance()
	var hl := hor.get_luminance()
	zen = zen.lerp(Color(zl, zl, zl * 1.06), oc * 0.85) * (1.0 - 0.38 * oc)
	hor = hor.lerp(Color(hl, hl, hl * 1.04), oc * 0.8) * (1.0 - 0.30 * oc)
	var cloud_lit := _col(CLOUD_LIT, h) * (1.0 - 0.45 * oc)
	var cloud_dark := _col(CLOUD_DARK, h) * (1.0 - 0.35 * oc)

	RenderingServer.global_shader_parameter_set(&"nt_night", night)
	RenderingServer.global_shader_parameter_set(&"nt_time", h)
	RenderingServer.global_shader_parameter_set(&"nt_sky_zen", _v3(zen))
	RenderingServer.global_shader_parameter_set(&"nt_sky_hor", _v3(hor))
	RenderingServer.global_shader_parameter_set(&"nt_sun_dir", sun_dir)
	RenderingServer.global_shader_parameter_set(&"nt_cloud_lit", _v3(cloud_lit))

	sun.basis = Basis.looking_at(-sun_dir, _up_for(sun_dir))
	sun.light_color = Color(1.0, 0.42, 0.16).lerp(Color(1.0, 0.80, 0.60), Util.sstep(0.0, 0.22, se)).lerp(Color(1.0, 0.96, 0.90), Util.sstep(0.2, 0.7, se)).lerp(Color(0.82, 0.86, 0.92), oc * 0.6)
	sun.light_energy = 1.15 * Util.sstep(-0.035, 0.22, se) * (1.0 - 0.78 * oc)
	sun.visible = se > -0.06
	RenderingServer.global_shader_parameter_set(&"nt_sun_col", _v3(sun.light_color) * sun.light_energy)
	moon.basis = Basis.looking_at(-moon_dir, _up_for(moon_dir))
	moon.light_energy = 0.2 * Util.sstep(0.0, 0.2, me) * night * (1.0 - 0.6 * oc)
	moon.visible = moon.light_energy > 0.005

	sky_mat.set_shader_parameter("zenith_color", _v3(zen))
	sky_mat.set_shader_parameter("horizon_color", _v3(hor))
	sky_mat.set_shader_parameter("ground_color", _v3(hor * 0.35))
	sky_mat.set_shader_parameter("sun_dir", sun_dir)
	sky_mat.set_shader_parameter("sun_color", _v3(sun.light_color))
	sky_mat.set_shader_parameter("sun_disk", Util.sstep(-0.06, 0.0, se) * (1.0 - oc))
	sky_mat.set_shader_parameter("glow_color", _v3(_col(GLOW_COLOR, h)))
	sky_mat.set_shader_parameter("glow_strength", _flt(GLOW_STRENGTH, h) * (1.0 - 0.8 * oc))
	sky_mat.set_shader_parameter("moon_dir", moon_dir)
	sky_mat.set_shader_parameter("night", night)
	sky_mat.set_shader_parameter("star_rotate", h * 0.2618)
	sky_mat.set_shader_parameter("cloud_cover", lerpf(0.42, 1.0, oc))
	sky_mat.set_shader_parameter("cloud_opacity", lerpf(0.95, 1.0, oc))
	sky_mat.set_shader_parameter("cloud_lit", _v3(cloud_lit))
	sky_mat.set_shader_parameter("cloud_dark", _v3(cloud_dark))

	var q := Game.quality()
	env.tonemap_exposure = _flt(EXPOSURE, h)
	env.fog_density = _flt(FOG_DENSITY, h) * (1.0 + 2.2 * oc + 1.5 * rn)
	env.fog_light_color = hor
	env.ambient_light_color = _col(AMBIENT, h)
	env.background_energy_multiplier = 1.0 + fl * 3.0
	env.ssao_enabled = q >= 1
	env.volumetric_fog_enabled = q >= 1
	env.volumetric_fog_density = _flt(VFOG_DENSITY, h) * (1.0 + 1.6 * oc)
	env.ambient_light_energy = lerpf(0.5, 0.8, night) + fl * 1.5
	env.ssr_enabled = q >= 2
	env.sdfgi_enabled = q >= 3
	env.ssil_enabled = q >= 3
	env.glow_intensity = lerpf(0.45, 0.85, night)
