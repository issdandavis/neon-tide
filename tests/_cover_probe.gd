extends Node3D

const WeatherScript := preload("res://scripts/fx/weather.gd")

var _w: Variant


func _ready() -> void:
	await get_tree().process_frame
	Game.clock_paused = true
	var cam := Camera3D.new()
	add_child(cam)
	cam.make_current()
	Game.camera = cam
	_w = WeatherScript.new()
	add_child(_w)
	_w.force_rain(1.0)
	Engine.time_scale = 6.0
	var spots: Array[Vector3] = [
		Vector3(-60.0, 6.0, -170.0),    # under the Puente de las Estrellas deck
		Vector3(100.0, 8.0, -890.0),    # under the Puente Norte deck
		Vector3(-618.0, 3.2, -240.0),   # open avenue
		Vector3(800.0, 4.0, -300.0),    # open beach
	]
	for spot: Vector3 in spots:
		cam.global_position = spot
		for i in 30:
			await get_tree().process_frame
		print("spot=%s covered=%s cover_vis=%.2f amount_ratio=%.2f" % [spot,
			_w.get("_covered"), float(_w.get("_cover_vis")), float(_w.rain_particles.amount_ratio)])
	get_tree().quit(0)
