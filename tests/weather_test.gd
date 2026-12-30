extends Node3D
## Headless test for the weather and ambience modules.
##   timeout 240 godot --headless --path . res://tests/weather_test.tscn --quit-after 12000
## The city is built by the instanced main scene; time is accelerated with Engine.time_scale so
## minutes of weather cost a few real seconds.

const WeatherScript := preload("res://scripts/fx/weather.gd")
const AmbienceScript := preload("res://scripts/audio/ambience.gd")

const LOOPS := ["city_loop", "ocean_loop", "crickets_loop", "crowd_loop", "wind_loop"]

const DOWNTOWN := Vector3(-618.0, 3.4, -300.0)
const BEACH := Vector3(800.0, 4.0, -300.0)
const HILLS := Vector3(-1050.0, 20.0, -800.0)

var _fails: Array[String] = []
var _checks := 0
var _cam: Camera3D
var _main: Variant
var _env: Variant
var _weather: Variant
var _amb: Variant
var _shake := 0
var _started := 0
var _stopped := 0


func _ready() -> void:
	Game.camera_shake.connect(_on_shake)
	await get_tree().process_frame
	_main = Game.main
	_check(Game.main != null, "world: main scene is built")
	if Game.main == null:
		_finish()
		return
	_env = _main.get("env")
	_check(_env != null, "world: DayNight exists")
	_check(_main.get("layout") != null, "world: CityLayout exists")
	Game.clock_paused = true
	_make_camera(DOWNTOWN, DOWNTOWN + Vector3(0.0, -0.4, -80.0))
	_weather = WeatherScript.new()
	_weather.name = "Weather"
	add_child(_weather)
	_weather.rain_started.connect(_on_rain_started)
	_weather.rain_stopped.connect(_on_rain_stopped)
	await get_tree().process_frame
	await _run()


func _run() -> void:
	print("WEATHER TEST start")
	await _test_initial()
	await _test_natural_cycle()
	await _test_forced_rain()
	await _test_cover()
	await _test_clear()
	await _test_lightning()
	await _test_ambience()
	_finish()


# ------------------------------------------------------------------------- weather

func _test_initial() -> void:
	_check(float(_weather.intensity) == 0.0, "weather: starts dry")
	_check(str(_weather.state_name()) == "clear", "weather: starts clear")
	_check(float(_env.overcast) == 0.0 and float(_env.rain) == 0.0, "weather: hooks start at 0")
	_check(ProjectSettings.has_setting("shader_globals/nt_wet"),
			"weather: nt_wet is a registered global shader parameter")
	_check(float(_weather.wet) == 0.0, "weather: nt_wet starts at 0")
	var rain: Variant = _weather.rain_particles
	var splash: Variant = _weather.splash_particles
	_check(rain is GPUParticles3D, "weather: rain particle volume exists")
	_check(splash is GPUParticles3D, "weather: splash particle volume exists")
	_check(_weather.flash_light is DirectionalLight3D, "weather: lightning light exists")
	_check(_weather.get("flash_light").shadow_enabled == false, "weather: lightning casts no shadows")
	var next := float(_weather.get("_next_rain"))
	_check(next >= 300.0 and next <= 540.0, "weather: first rain scheduled 5-9 min in (%.0f s)" % next)
	# particle budget follows the quality setting
	var q := Game.quality()
	var expected: Array = WeatherScript.RAIN_AMOUNTS
	_check(int(rain.amount) == int(expected[clampi(q, 0, 3)]), "weather: particle amount matches quality %d (%d)" % [q, rain.amount])
	Game.settings["quality"] = 0
	await get_tree().process_frame
	_check(int(rain.amount) == 2500, "weather: 2500 streaks at quality 0")
	Game.settings["quality"] = 3
	await get_tree().process_frame
	_check(int(rain.amount) == 6000, "weather: 6000 streaks at quality 3")
	Game.settings["quality"] = q
	await get_tree().process_frame
	Engine.time_scale = 60.0


func _test_natural_cycle() -> void:
	# pull the first clear spell forward so the state machine runs through its phases
	_weather.set("_next_rain", 0.5)
	await _sim(1.5)
	_check(str(_weather.state_name()) == "overcast", "weather: clouds roll in after the clear spell")
	await _sim(70.0)
	_check(str(_weather.state_name()) == "rain", "weather: overcast turns into rain")
	_check(float(_env.overcast) > 0.8, "weather: overcast hook reached %.2f" % float(_env.overcast))
	await _sim(12.0)
	_check(float(_weather.intensity) > 0.05, "weather: natural rain has intensity %.2f" % float(_weather.intensity))
	_check(_started >= 1, "weather: rain_started fired")


func _test_forced_rain() -> void:
	_weather.force_rain(1.0)
	await _sim(2.0)
	_check(float(_weather.intensity) > 0.5, "weather: force_rain raises intensity (%.2f)" % float(_weather.intensity))
	_check(_weather.is_raining(), "weather: is_raining after force_rain")
	await _sim(25.0)
	_check(float(_env.rain) > 0.5, "weather: rain hook follows (%.2f)" % float(_env.rain))
	_check(float(_env.overcast) > 0.6, "weather: overcast hook follows (%.2f)" % float(_env.overcast))
	var rain: Variant = _weather.rain_particles
	_check(bool(rain.emitting), "weather: rain particles emitting")
	_check(float(rain.amount_ratio) > 0.5, "weather: rain particles at %.0f%% density" % (float(rain.amount_ratio) * 100.0))
	var splash: Variant = _weather.splash_particles
	_check(bool(splash.emitting), "weather: splash layer emitting on the open road")
	await _sim(30.0)
	_check(float(_weather.wet) > 0.5, "weather: nt_wet rises with rain (%.2f)" % float(_weather.wet))


func _test_cover() -> void:
	# a roof over the camera must fade the rain out in 0.5 s
	var body := StaticBody3D.new()
	body.name = "TestRoof"
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(30.0, 1.0, 30.0)
	shape.shape = box
	body.add_child(shape)
	add_child(body)
	body.global_position = _cam.global_position + Vector3.UP * 9.0
	Engine.time_scale = 6.0
	await _sim(1.6)
	var rain: Variant = _weather.rain_particles
	_check(float(rain.amount_ratio) < 0.15, "weather: rain fades under cover (%.2f)" % float(rain.amount_ratio))
	_check(not bool(_weather.splash_particles.emitting), "weather: splashes stop under cover")
	body.queue_free()
	await _sim(1.6)
	_check(float(rain.amount_ratio) > 0.5, "weather: rain returns in the open (%.2f)" % float(rain.amount_ratio))


func _test_clear() -> void:
	Engine.time_scale = 60.0
	_weather.force_clear()
	await _sim(50.0)
	_check(float(_weather.intensity) < 0.01, "weather: force_clear stops the rain (%.3f)" % float(_weather.intensity))
	_check(float(_env.rain) < 0.02, "weather: rain hook back to 0 (%.3f)" % float(_env.rain))
	_check(_stopped == 1, "weather: rain_stopped fired")
	_check(not bool(_weather.rain_particles.emitting), "weather: rain particles stopped")
	_check(not bool(_weather.splash_particles.emitting), "weather: splash particles stopped")
	await _sim(170.0)
	_check(float(_env.overcast) < 0.02, "weather: overcast hook back to 0 (%.3f)" % float(_env.overcast))
	_check(float(_weather.wet) < 0.02, "weather: nt_wet back to 0 (%.3f)" % float(_weather.wet))


func _test_lightning() -> void:
	Engine.time_scale = 10.0
	_weather.force_rain(1.0)
	var strikes_before := int(_weather.strikes)
	await _sim(4.0)
	_check(float(_weather.intensity) > 0.9, "weather: heavy rain again (%.2f)" % float(_weather.intensity))
	var last := int(_weather.strikes)
	var watch := 0.0
	var hook_peak := 0.0
	var flash_peak := 0.0
	var t := 0.0
	while t < 65.0:
		await get_tree().process_frame
		var dt := get_process_delta_time()
		t += dt
		if int(_weather.strikes) != last:
			last = int(_weather.strikes)
			watch = 0.6
		if watch > 0.0:
			watch -= dt
			hook_peak = max(hook_peak, float(_env.lightning))
			flash_peak = max(flash_peak, float(_weather.flash_light.light_energy))
	await _sim(5.0)
	var fired := int(_weather.strikes) - strikes_before
	_check(fired > 0, "weather: %d lightning strike(s) in 65 s of heavy rain" % fired)
	_check(flash_peak > 0.5, "weather: lightning light flashes (peak energy %.2f)" % flash_peak)
	_check(float(_weather.peak_flash) > 1.0, "weather: flash reaches the 2.5 energy budget (%.2f)" % float(_weather.peak_flash))
	_check(hook_peak > 0.0, "weather: lightning hook moves (peak %.2f)" % hook_peak)
	_check(_shake > 0, "weather: camera_shake emitted by lightning")
	_check(int(_weather.thunders) > 0, "weather: thunder played (%d)" % int(_weather.thunders))
	_check(_started >= 2, "weather: rain_started fired again")


# ------------------------------------------------------------------------- ambience

func _test_ambience() -> void:
	Engine.time_scale = 3.0
	_amb = AmbienceScript.new()
	_amb.name = "Ambience"
	add_child(_amb)
	_amb.setup(Game.main)
	await get_tree().process_frame
	for l: String in LOOPS:
		var pl: Variant = _amb.get(l)
		_check(pl is AudioStreamPlayer, "ambience: %s player exists" % l)
		if pl is AudioStreamPlayer:
			var p := pl as AudioStreamPlayer
			_check(p.stream != null, "ambience: %s has a stream" % l)
			_check(str(p.bus) == "Ambient", "ambience: %s on the Ambient bus" % l)
			_check(p.playing, "ambience: %s is looping" % l)

	Game.set_time(12.0)
	_move_camera(DOWNTOWN, DOWNTOWN + Vector3(0.0, -0.4, -80.0))
	await _sim(3.0)
	var city_d := _db("city_loop")
	var ocean_d := _db("ocean_loop")
	var crowd_d := _db("crowd_loop")
	var cricket_d := _db("crickets_loop")
	print("     downtown noon: city %.1f ocean %.1f crowd %.1f crickets %.1f" % [city_d, ocean_d, crowd_d, cricket_d])
	_check(city_d > -12.0, "ambience: busy downtown city hum (%.1f dB)" % city_d)
	_check(ocean_d < -35.0, "ambience: no surf deep in the city (%.1f dB)" % ocean_d)
	_check(crowd_d < -35.0, "ambience: no beach crowd downtown (%.1f dB)" % crowd_d)

	_move_camera(BEACH, BEACH + Vector3(0.0, -1.0, -80.0))
	await _sim(3.0)
	var ocean_b := _db("ocean_loop")
	var crowd_b := _db("crowd_loop")
	print("     beach noon: city %.1f ocean %.1f crowd %.1f" % [_db("city_loop"), ocean_b, crowd_b])
	_check(ocean_b > ocean_d + 6.0, "ambience: surf rises at the beach (%.1f -> %.1f dB)" % [ocean_d, ocean_b])
	_check(crowd_b > crowd_d + 6.0, "ambience: crowd rises at the beach (%.1f -> %.1f dB)" % [crowd_d, crowd_b])
	_check(crowd_b > -20.0, "ambience: beach crowd audible by day (%.1f dB)" % crowd_b)

	# altitude drives the wind layer
	_move_camera(BEACH + Vector3(0.0, 300.0, 0.0), BEACH + Vector3(0.0, 0.0, 40.0))
	await _sim(3.0)
	var wind_high := _db("wind_loop")
	print("     high above the beach: wind %.1f" % wind_high)
	_check(wind_high > -12.0, "ambience: wind with altitude (%.1f dB)" % wind_high)

	Game.set_time(23.5)
	_move_camera(HILLS, HILLS + Vector3(0.0, 0.0, -80.0))
	await _sim(3.0)
	var cricket_n := _db("crickets_loop")
	var crowd_n := _db("crowd_loop")
	print("     hills 23:30: crickets %.1f crowd %.1f (night %.2f)" % [cricket_n, crowd_n, Game.night_factor])
	_check(Game.night_factor > 0.8, "ambience: it is night (%.2f)" % Game.night_factor)
	_check(cricket_n > -20.0, "ambience: crickets at night in the hills (%.1f dB)" % cricket_n)
	_check(cricket_n > cricket_d + 6.0, "ambience: crickets fade in after dark (%.1f -> %.1f dB)" % [cricket_d, cricket_n])
	_check(crowd_n < -35.0, "ambience: beach crowd silent after 23:00 (%.1f dB)" % crowd_n)

	var before := _db("city_loop")
	_amb.master_volume = 0.25
	await _sim(2.0)
	var after := _db("city_loop")
	_check(after < before - 9.0, "ambience: master_volume scales the mix (%.1f -> %.1f dB)" % [before, after])
	_amb.master_volume = 1.0


func _db(channel: String) -> float:
	var pl: Variant = _amb.get(channel)
	if pl == null:
		return -80.0
	return float(pl.volume_db)


# ------------------------------------------------------------------------- helpers

func _make_camera(pos: Vector3, look: Vector3) -> void:
	_cam = Camera3D.new()
	_cam.name = "TestCamera"
	_cam.fov = 70.0
	add_child(_cam)
	_cam.global_position = pos
	_cam.look_at(look, Vector3.UP)
	_cam.make_current()
	Game.camera = _cam


func _move_camera(pos: Vector3, look: Vector3) -> void:
	_cam.global_position = pos
	_cam.look_at(look, Vector3.UP)


func _sim(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		await get_tree().process_frame
		t += get_process_delta_time()


func _on_shake(_strength: float, _pos: Vector3) -> void:
	_shake += 1


func _on_rain_started() -> void:
	_started += 1


func _on_rain_stopped() -> void:
	_stopped += 1


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if ok:
		print("  ok   ", label)
	else:
		_fails.append(label)
		printerr("  FAIL ", label)


func _finish() -> void:
	Engine.time_scale = 1.0
	print("     checks: %d, frames: %d" % [_checks, Engine.get_process_frames()])
	var ok := _fails.is_empty()
	if ok:
		print("WEATHER TEST OK")
	else:
		printerr("WEATHER TEST FAILED: %d of %d checks" % [_fails.size(), _checks])
		for f: String in _fails:
			printerr("  - ", f)
	_cleanup()
	await get_tree().create_timer(0.25, true, false, true).timeout
	get_tree().quit(0 if ok else 1)


func _cleanup() -> void:
	AudioServer.set_bus_mute(0, true)
	if _weather != null:
		_weather.queue_free()
	if _amb != null:
		_amb.queue_free()
	for c: Node in Sfx.get_children():
		if c is AudioStreamPlayer3D:
			var p3 := c as AudioStreamPlayer3D
			p3.stop()
			p3.stream = null
			p3.queue_free()
		elif c is AudioStreamPlayer:
			var p2 := c as AudioStreamPlayer
			p2.stop()
			p2.stream = null
			p2.queue_free()
