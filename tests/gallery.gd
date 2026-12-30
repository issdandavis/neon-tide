extends Node3D
## Model gallery for visual review (run with a window):
##   godot --path . --resolution 1600x900 res://tests/gallery.tscn -- --out=.shots/gallery [--only=cars]
## --only= cars | chars | weapons | aircraft | boats

const OUT_DEFAULT := ".shots/gallery"
const BASE := Vector3(-1150.0, 0.0, 800.0)

var main: Node
var cam: Camera3D
var out := OUT_DEFAULT
var only := ""
var ground := 0.0


func _ready() -> void:
	main = $Main
	out = Game.get_arg("out", OUT_DEFAULT)
	only = Game.get_arg("only", "")
	DirAccess.make_dir_recursive_absolute(out)
	Game.set_time(16.5)
	ground = main._ground_at(BASE + Vector3(0.0, 2.0, 0.0))
	cam = Camera3D.new()
	cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	cam.near = 0.1
	cam.far = 3000.0
	add_child(cam)
	cam.make_current()
	Game.camera = cam
	await _frames(10)
	if only == "" or only == "cars":
		await _cars()
	if only == "" or only == "chars":
		await _chars()
	if only == "" or only == "weapons":
		await _weapons()
	if only == "" or only == "aircraft":
		await _aircraft()
	if only == "" or only == "boats":
		await _boats()
	print("GALLERY DONE")
	get_tree().quit()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _shot(label: String, pos: Vector3, target: Vector3, fov := 50.0, settle := 12) -> void:
	cam.fov = fov
	cam.global_position = pos
	cam.look_at(target, Vector3.UP)
	await _frames(settle)
	var img := get_viewport().get_texture().get_image()
	img.save_png(out.path_join(label + ".png"))
	print("GALLERY shot ", label)


func _model(rel: String) -> Node3D:
	var n: Node3D = (load("res://assets/models/%s.glb" % rel) as PackedScene).instantiate()
	PropMats.fix(n)
	return n


func _cars() -> void:
	var ids: Array[String] = ["sport", "sedan", "hatch", "suv", "pickup", "van", "taxi", "police"]
	var paints := [Color(0.62, 0.03, 0.03), Color(0.10, 0.22, 0.45), Color(0.85, 0.85, 0.82), Color(0.08, 0.08, 0.09),
			Color(0.55, 0.30, 0.12), Color(0.90, 0.90, 0.88), Color(1, 1, 1), Color(1, 1, 1)]
	var cars: Array = []
	for i in ids.size():
		var v := Vehicle.create(ids[i], paints[i])
		add_child(v)
		v.global_transform = Transform3D(Util.yaw_basis(0.0), Vector3(BASE.x - 16.0 + i * 4.6, ground + 0.7, BASE.z))
		cars.append(v)
	await _wait(2.5)
	await _shot("cars_wide", Vector3(BASE.x, ground + 4.5, BASE.z - 14.0), Vector3(BASE.x, ground + 0.6, BASE.z), 62.0, 30)
	for i in ids.size():
		var p: Vector3 = cars[i].global_position
		await _shot("car_%s_front" % ids[i], p + Vector3(-3.2, 1.4, -5.0), p + Vector3(0.0, 0.15, 0.0), 45.0)
		await _shot("car_%s_rear" % ids[i], p + Vector3(3.2, 1.5, 5.0), p + Vector3(0.0, 0.15, 0.0), 45.0)
	var sp: Vector3 = cars[0].global_position
	await _shot("car_sport_side", sp + Vector3(6.5, 0.9, 0.0), sp + Vector3(0.0, 0.1, 0.0), 45.0)
	await _shot("car_sport_wheel", sp + Vector3(2.0, 0.1, -2.2), sp + Vector3(0.9, -0.15, -1.35), 35.0)
	await _shot("car_sport_cockpit", sp + Vector3(-1.6, 1.9, -0.4), sp + Vector3(0.0, 0.45, 0.5), 50.0)
	await _shot("car_suv_front_close", cars[3].global_position + Vector3(-1.3, 0.9, -3.6), cars[3].global_position + Vector3(-0.3, 0.3, -1.6), 45.0)
	await _shot("car_pickup_bed", cars[4].global_position + Vector3(2.4, 2.4, 4.2), cars[4].global_position + Vector3(0.0, 0.4, 1.4), 50.0)
	Game.set_time(21.5)
	for v: Vehicle in cars:
		v.lights_on = true
	await _frames(40)
	await _shot("cars_night_wide", Vector3(BASE.x, ground + 4.5, BASE.z - 14.0), Vector3(BASE.x, ground + 0.6, BASE.z), 62.0, 20)
	await _shot("car_sport_night_front", sp + Vector3(-3.2, 1.4, -5.0), sp + Vector3(0.0, 0.15, 0.0), 45.0, 20)
	(cars[7] as Vehicle).siren_on = true
	await _shot("car_police_night", cars[7].global_position + Vector3(-3.2, 1.4, -5.0), cars[7].global_position + Vector3(0.0, 0.2, 0.0), 45.0, 30)
	Game.set_time(16.5)
	await _frames(20)
	for v: Vehicle in cars:
		v.queue_free()
	await _frames(5)


func _chars() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var roles: Array[String] = ["police", "pilot", "beach", "crew", "gang", "tourist", "sport", "rich", "medic"]
	var chars: Array = []
	var z := BASE.z + 30.0
	for i in roles.size():
		var c := Character.new()
		c.configure(CharLook.role(rng, roles[i]))
		add_child(c)
		c.teleport(Vector3(BASE.x - 6.0 + i * 1.5, ground, z), 0.0)
		chars.append(c)
	await _wait(1.0)
	await _shot("chars_line", Vector3(BASE.x, ground + 1.5, z - 7.5), Vector3(BASE.x, ground + 0.95, z), 50.0, 20)
	for i in chars.size():
		var p: Vector3 = chars[i].global_position
		await _shot("char_%s" % roles[i], p + Vector3(0.5, 1.58, -1.6), p + Vector3(0.0, 1.42, 0.0), 40.0)
	await _shot("chars_hands", chars[0].global_position + Vector3(-1.6, 1.1, -0.9), chars[0].global_position + Vector3(-0.3, 0.85, 0.0), 40.0)
	await _shot("chars_back", Vector3(BASE.x - 1.0, ground + 1.6, z + 3.2), Vector3(BASE.x - 1.0, ground + 1.1, z), 50.0, 10)
	# random looks, full body
	var rnd: Array = []
	for i in 6:
		var c := Character.new()
		c.configure(CharLook.random(rng))
		add_child(c)
		c.teleport(Vector3(BASE.x - 4.0 + i * 1.6, ground, z + 10.0), 0.0)
		rnd.append(c)
	await _wait(0.6)
	await _shot("chars_random", Vector3(BASE.x, ground + 1.3, z + 10.0 - 5.5), Vector3(BASE.x, ground + 0.9, z + 10.0), 50.0, 20)
	# weapons in hand
	var ids: Array[String] = ["pistol", "smg", "rifle", "shotgun", "rpg"]
	var armed: Array = []
	for i in ids.size():
		var c := Character.new()
		c.configure(CharLook.random(rng))
		add_child(c)
		c.teleport(Vector3(BASE.x - 4.0 + i * 2.0, ground, z + 20.0), 0.0)
		var w := Weapon.create(ids[i])
		w.set_model(_model("weapons/" + ids[i]))
		c.set_weapon(w)
		c.aiming = true
		armed.append(c)
	await _wait(0.8)
	await _shot("chars_armed", Vector3(BASE.x, ground + 1.5, z + 20.0 - 6.0), Vector3(BASE.x, ground + 1.05, z + 20.0), 50.0, 20)
	for i in armed.size():
		var p: Vector3 = armed[i].global_position
		await _shot("armed_%s" % ids[i], p + Vector3(1.2, 1.45, -1.5), p + Vector3(0.1, 1.25, -0.3), 40.0)
	for c: Node in chars + rnd + armed:
		c.queue_free()
	await _frames(5)


func _weapons() -> void:
	var ids: Array[String] = ["pistol", "smg", "rifle", "shotgun", "rpg"]
	var z := BASE.z + 45.0
	var nodes: Array = []
	for i in ids.size():
		var n := _model("weapons/" + ids[i])
		add_child(n)
		n.global_transform = Transform3D(Basis(Vector3.UP, PI * 0.5), Vector3(BASE.x - 3.0 + i * 1.5, ground + 1.2, z))
		nodes.append(n)
	await _frames(10)
	await _shot("weapons_all", Vector3(BASE.x, ground + 1.5, z - 4.2), Vector3(BASE.x, ground + 1.2, z), 50.0, 20)
	for i in nodes.size():
		var p: Vector3 = nodes[i].global_position
		await _shot("weapon_%s_a" % ids[i], p + Vector3(-0.9, 0.35, -0.9), p, 40.0, 8)
		await _shot("weapon_%s_b" % ids[i], p + Vector3(0.9, 0.3, 0.9), p, 40.0, 8)
	for n: Node in nodes:
		n.queue_free()


func _aircraft() -> void:
	var z := BASE.z - 40.0
	var jet := _model("aircraft/plane_jet")
	add_child(jet)
	jet.global_position = Vector3(BASE.x - 20.0, ground + 2.6, z)
	var prop := _model("aircraft/plane_prop")
	add_child(prop)
	prop.global_position = Vector3(BASE.x + 4.0, ground + 1.9, z)
	var heli := _model("aircraft/helicopter")
	add_child(heli)
	heli.global_position = Vector3(BASE.x + 22.0, ground + 1.6, z)
	await _frames(10)
	await _shot("aircraft_wide", Vector3(BASE.x, ground + 9.0, z - 34.0), Vector3(BASE.x, ground + 2.0, z), 60.0, 20)
	await _shot("jet_front", Vector3(BASE.x - 30.0, ground + 3.0, z - 17.0), Vector3(BASE.x - 20.0, ground + 2.6, z), 45.0)
	await _shot("jet_side", Vector3(BASE.x - 20.0, ground + 3.0, z - 22.0), Vector3(BASE.x - 20.0, ground + 2.6, z), 50.0)
	await _shot("jet_rear", Vector3(BASE.x - 8.0, ground + 6.0, z + 18.0), Vector3(BASE.x - 20.0, ground + 2.6, z), 45.0)
	await _shot("jet_engine", Vector3(BASE.x - 24.5, ground + 3.6, z + 6.5), Vector3(BASE.x - 24.0, ground + 2.8, z + 2.5), 45.0)
	await _shot("prop_front", Vector3(BASE.x - 1.0, ground + 2.4, z - 11.0), Vector3(BASE.x + 4.0, ground + 1.9, z), 45.0)
	await _shot("prop_side", Vector3(BASE.x + 4.0, ground + 2.2, z - 13.0), Vector3(BASE.x + 4.0, ground + 1.9, z), 50.0)
	await _shot("heli_front", Vector3(BASE.x + 16.0, ground + 2.6, z - 10.0), Vector3(BASE.x + 22.0, ground + 2.0, z), 45.0)
	await _shot("heli_side", Vector3(BASE.x + 22.0, ground + 2.4, z - 12.0), Vector3(BASE.x + 22.0, ground + 2.0, z), 50.0)
	await _shot("heli_cockpit", Vector3(BASE.x + 19.0, ground + 2.6, z - 5.5), Vector3(BASE.x + 22.0, ground + 2.0, z - 1.5), 45.0)
	for n: Node in [jet, prop, heli]:
		n.queue_free()


func _boats() -> void:
	var z := BASE.z + 60.0
	var names: Array[String] = ["boat_speed", "boat_cabin", "boat_ski"]
	var nodes: Array = []
	for i in names.size():
		var n := _model("aircraft/" + names[i])
		add_child(n)
		n.global_transform = Transform3D(Basis(Vector3.UP, PI * 0.5), Vector3(BASE.x - 8.0 + i * 9.0, ground + 0.75, z))
		nodes.append(n)
	await _frames(10)
	await _shot("boats_wide", Vector3(BASE.x, ground + 5.0, z - 12.0), Vector3(BASE.x, ground + 0.8, z), 55.0, 20)
	for i in nodes.size():
		var p: Vector3 = nodes[i].global_position
		await _shot("%s_front" % names[i], p + Vector3(-5.5, 2.2, -4.5), p + Vector3(0.0, 0.3, 0.0), 45.0)
		await _shot("%s_rear" % names[i], p + Vector3(5.5, 2.6, 4.5), p + Vector3(0.0, 0.3, 0.0), 45.0)
		await _shot("%s_cockpit" % names[i], p + Vector3(-1.5, 2.6, -2.6), p + Vector3(0.0, 0.5, 0.0), 50.0)
	for n: Node in nodes:
		n.queue_free()
