extends Node3D
## Temporary visual probe (deleted after use): renders the weather to /tmp PNGs.

const WeatherScript := preload("res://scripts/fx/weather.gd")

var _cam: Camera3D
var _w: Variant


func _ready() -> void:
	await get_tree().process_frame
	_cam = Camera3D.new()
	_cam.name = "ProbeCam"
	_cam.fov = 70.0
	add_child(_cam)
	_cam.make_current()
	Game.camera = _cam
	Game.clock_paused = true
	_w = WeatherScript.new()
	_w.name = "Weather"
	add_child(_w)
	Game.set_time(17.3)
	_w.force_rain(1.0)
	await _sim(26.0)
	print("STATE dusk rain=", _w.intensity, " wet=", _w.wet, " overcast=", Game.main.env.overcast)
	await _shot("storm_street_dusk", Vector3(-618.0, 3.2, -240.0), Vector3(-620.0, 5.0, -340.0), 70.0)
	await _shot("storm_look_up", Vector3(-618.0, 3.0, -300.0), Vector3(-616.0, 40.0, -318.0), 80.0)
	await _shot("storm_boulevard", Vector3(-137.0, 3.6, -250.0), Vector3(-138.0, 3.2, -700.0), 62.0)
	await _shot("storm_under_bridge", Vector3(-60.0, 4.0, -170.0), Vector3(-130.0, 5.5, -170.0), 75.0)
	await _shot("storm_chase_low", Vector3(-616.0, 2.4, -330.0), Vector3(-620.0, 6.0, -420.0), 72.0)
	Game.set_time(12.0)
	await _sim(1.5)
	print("STATE noon rain=", _w.intensity, " wet=", _w.wet, " overcast=", Game.main.env.overcast)
	await _shot("storm_street_noon", Vector3(-618.0, 3.2, -240.0), Vector3(-620.0, 5.0, -340.0), 70.0)
	await _shot("storm_aerial", Vector3(-250.0, 120.0, 300.0), Vector3(-700.0, 30.0, -400.0), 60.0)
	Game.set_time(22.2)
	await _sim(1.5)
	await _shot("storm_night", Vector3(-618.0, 3.2, -240.0), Vector3(-620.0, 5.0, -340.0), 70.0)
	await _shot("storm_beach", Vector3(830.0, 4.5, -300.0), Vector3(700.0, 3.0, -380.0), 72.0)
	Engine.time_scale = 1.0
	print("PROBE DONE")
	get_tree().quit(0)


func _sim(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		await get_tree().process_frame
		t += get_process_delta_time()


func _shot(label: String, pos: Vector3, look: Vector3, fov: float) -> void:
	_cam.fov = fov
	_cam.global_position = pos
	_cam.look_at(look, Vector3.UP)
	await _sim(0.6)
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if img == null:
		print("PROBE image null for ", label)
		return
	img.save_png("/tmp/%s.png" % label)
	print("PROBE saved /tmp/%s.png (rain=%.2f wet=%.2f)" % [label, float(_w.intensity), float(_w.wet)])
