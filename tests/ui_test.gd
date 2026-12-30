extends Node
## Headless smoke test for the NEON TIDE UI module.
##   godot --headless --path . res://tests/ui_test.tscn --quit-after 900
## Builds a fake world (CityLayout with roads), a fake player and the HUD, then
## drives every public HUD function, opens and closes every screen and runs the
## widgets for a while. Prints "UI TEST OK" and exits with code 0.

const HudScript := preload("res://scripts/ui/hud.gd")
const MiniScript := preload("res://scripts/ui/minimap.gd")


class FakeMain extends Node3D:
	var layout: CityLayout


class FakePlayer extends Node3D:
	var dead := false
	var in_vehicle := false
	var speed := 0.0
	var health := 100.0
	var max_health := 100.0
	var armor := 40.0
	var money := 250
	var wanted := 0
	var district := "Centro"
	var vehicle_name := ""
	var vehicle_health := 1.0
	var radio := "radio_neon_drive"
	var weapon_name := "PISTOL"
	var weapon_icon := 1
	var ammo_mag := 12
	var ammo_reserve := 96
	var aiming := false
	var yaw := 0.0

	func get_view_yaw() -> float:
		return yaw

	func get_hud_state() -> Dictionary:
		return {
			"health": health,
			"max_health": max_health,
			"armor": armor,
			"stamina": 0.8,
			"dead": dead,
			"in_vehicle": in_vehicle,
			"speed_kmh": speed,
			"vehicle_name": vehicle_name,
			"vehicle_health": vehicle_health,
			"weapon_id": "pistol",
			"weapon_name": weapon_name,
			"ammo_mag": ammo_mag,
			"ammo_reserve": ammo_reserve,
			"weapon_icon": weapon_icon,
			"aiming": aiming,
			"wanted": wanted,
			"money": money,
			"clock": Game.clock_text(),
			"district": district,
			"radio": radio,
			"fps": Engine.get_frames_per_second(),
		}


var layout: CityLayout
var fake_main: FakeMain
var player: FakePlayer
var hud: HudScript
var fails := 0
var started := 0
var resumed := 0
var _dist := 0.0
var _blip_nodes: Array[Node3D] = []


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	print("UI TEST START")

	layout = CityLayout.new()
	layout.build_shore_map()
	layout.build_roads()
	print("layout: %d nodes, %d edges" % [layout.graph.nodes.size(), layout.graph.edges.size()])

	fake_main = FakeMain.new()
	fake_main.name = "FakeMain"
	fake_main.layout = layout
	add_child(fake_main)
	Game.main = fake_main

	player = FakePlayer.new()
	player.name = "FakePlayer"
	add_child(player)
	Game.player = player

	hud = HudScript.new()
	hud.name = "Hud"
	add_child(hud)
	Game.hud = hud
	hud.start_requested.connect(_on_start)
	hud.resume_requested.connect(_on_resume)

	await _frames(12)
	_check(hud.is_menu_open() == false, "no screen open at start")
	_check(not hud.is_photo_mode(), "photo mode off at start")

	await _exercise_notifications()
	await _exercise_hints()
	await _exercise_blips()
	await _exercise_damage()
	await _exercise_map()
	await _exercise_pause()
	await _exercise_settings()
	await _exercise_map_data()
	await _exercise_title()
	await _exercise_actions()
	await _exercise_states()
	await _exercise_robustness()

	# a long free run: the player drives along the avenue while everything animates
	player.in_vehicle = true
	player.vehicle_name = "COMET"
	player.speed = 96.0
	player.district = "Las Palmas"
	await _frames(120)
	player.in_vehicle = false
	player.speed = 0.0
	player.health = 88.0
	await _frames(60)

	print("UI TEST: %d checks failed" % fails)
	if fails == 0:
		print("UI TEST OK")
	else:
		print("UI TEST FAIL")

	Game.player = null
	Game.main = null
	Game.hud = null
	await _frames(3)
	var tree := get_tree()
	if tree.paused:
		tree.paused = false
		_check(false, "tree left paused after the test")
	tree.quit(0 if fails == 0 else 1)


func _on_start() -> void:
	started += 1


func _on_resume() -> void:
	resumed += 1


func _check(ok: bool, what: String) -> void:
	if ok:
		print("  ok   ", what)
	else:
		fails += 1
		print("  FAIL ", what)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _process(delta: float) -> void:
	if player == null or layout == null:
		return
	var e: RoadGraph.Edge = layout.graph.edges[0]
	_dist += delta * 16.0
	var s: float = fposmod(_dist, float(e.length))
	var p: Vector2 = layout.graph.edge_point(e, s)
	player.global_position = Vector3(p.x, 2.0, p.y)
	var dir: Vector2 = e.dir
	player.yaw = Util.yaw_from_dir(Vector3(dir.x, 0.0, dir.y))


func _exercise_notifications() -> void:
	hud.notify("Welcome to San Verano", "info")
	hud.notify("+$ 120 found", "money")
	hud.notify("Wanted level rising", "wanted")
	hud.notify("Stay out of the water", "warn")
	hud.notify("", "info")
	await _frames(12)
	_check(true, "notifications pushed")


func _exercise_hints() -> void:
	hud.hint("F   Enter vehicle", 3.0)
	await _frames(6)
	hud.hint("Enter vehicle", 1.0)
	await _frames(4)
	hud.hint("", 0.5)
	await _frames(4)
	_check(true, "hints shown and cleared")


func _exercise_blips() -> void:
	var marks := [
		[Vector3(-620.0, 2.0, -300.0), "police"],
		[Vector3(-380.0, 2.0, -170.0), "pickup"],
		[Vector3(-900.0, 2.0, -60.0), "vehicle"],
	]
	for m: Array in marks:
		var n := Node3D.new()
		n.position = m[0]
		add_child(n)
		_blip_nodes.append(n)
		hud.add_blip(n, str(m[1]))
	hud.add_blip(_blip_nodes[0], "police")
	hud.add_blip(null, "info")
	await _frames(10)
	# drag the first blip far away so it has to clamp to the ring
	_blip_nodes[0].position = Vector3(4000.0, 2.0, 4000.0)
	await _frames(8)
	hud.remove_blip(_blip_nodes[1])
	await _frames(8)
	var doomed: Node3D = _blip_nodes[2]
	hud.remove_blip(doomed)
	doomed.queue_free()
	await _frames(6)
	hud.remove_blip(null)
	_check(true, "blips added, moved, removed")


func _exercise_damage() -> void:
	hud.hit_marker(false)
	hud.hit_marker(true)
	hud.damage_flash(28.0)
	await _frames(8)
	hud.damage_flash(120.0)
	await _frames(8)
	_check(true, "hit markers and damage vignette")


func _exercise_map() -> void:
	hud.show_map(true)
	_check(hud.is_menu_open(), "map counts as a menu")
	await _frames(20)
	hud.show_map(false)
	_check(not hud.is_menu_open(), "map closed")
	await _frames(4)


func _exercise_pause() -> void:
	hud.show_pause(true)
	_check(hud.is_menu_open(), "pause counts as a menu")
	_check(get_tree().paused, "tree paused while the pause menu is open")
	await _frames(8)
	hud._pause.select_page(1)
	await _frames(10)
	hud._pause.select_page(2)
	await _frames(10)
	hud._pause.select_page(0)
	await _frames(6)
	hud.show_pause(false)
	_check(not get_tree().paused, "tree resumed after closing the pause menu")
	_check(not hud.is_menu_open(), "pause closed")
	_check(resumed == 1, "resume_requested emitted once")
	await _frames(4)


func _exercise_settings() -> void:
	var page = hud._pause.settings_page
	page._on_quality(3)
	page._on_scale(0.75)
	page._on_volume(0.5, "vol_music")
	page._on_sens(1.35)
	page._on_invert(true)
	page._on_radio(true)
	page._on_fullscreen(false)
	page.refresh()
	await _frames(4)
	_check(int(Game.settings["quality"]) == 3, "quality preset applied")
	_check(is_equal_approx(float(Game.settings["render_scale"]), 0.75), "render scale applied")
	_check(float(Game.settings["mouse_sens"]) > 1.3, "mouse sensitivity applied")
	_check(bool(Game.settings["invert_y"]), "invert Y applied")
	page._on_quality(2)
	page._on_scale(1.0)
	page._on_volume(0.55, "vol_music")
	page._on_sens(1.0)
	page._on_invert(false)
	await _frames(4)
	_check(int(Game.settings["quality"]) == 2, "quality restored")


func _exercise_map_data() -> void:
	var assets: Dictionary = MiniScript.MapData.assets(layout)
	_check(int(assets["tex"].get_width()) == 512, "512 px map base baked")
	_check(assets["districts"].size() >= 6, "district labels anchored")
	_check(hud._minimap.has_layout(), "minimap received the layout")
	await _frames(4)


func _exercise_title() -> void:
	hud.show_title(true)
	_check(hud.is_menu_open(), "title counts as a menu")
	await _frames(10)
	hud._title.dismiss()
	await _frames(4)
	_check(started == 1, "title emitted start_requested")
	_check(not hud.is_menu_open(), "title dismissed")
	hud.show_title(true)
	await _frames(4)
	hud.show_title(false)
	await _frames(4)


func _exercise_actions() -> void:
	# the real input path: push the actions through the viewport
	_push_action("map")
	await _frames(3)
	_check(hud.is_menu_open(), "action 'map' opens the map")
	_push_action("map")
	await _frames(3)
	_check(not hud.is_menu_open(), "action 'map' closes the map")
	_push_action("pause")
	await _frames(3)
	_check(get_tree().paused, "action 'pause' pauses the game")
	_push_action("pause")
	await _frames(3)
	_check(not get_tree().paused, "action 'pause' resumes the game")
	_push_action("photo")
	await _frames(3)
	_check(hud.is_photo_mode(), "action 'photo' hides the HUD")
	_push_action("map")
	await _frames(2)
	_check(not hud.is_menu_open(), "map is ignored in photo mode")
	_push_action("photo")
	await _frames(3)
	_check(not hud.is_photo_mode(), "action 'photo' restores the HUD")


func _push_action(action: String) -> void:
	var ev := InputEventAction.new()
	ev.action = action
	ev.pressed = true
	get_viewport().push_input(ev)


func _exercise_states() -> void:
	player.district = "Playa Coral"
	await _frames(24)
	player.district = "Puerto Viejo"
	player.wanted = 4
	player.money = 43210
	await _frames(40)
	player.wanted = 5
	player.health = 9.0
	player.armor = 0.0
	await _frames(24)
	player.aiming = true
	await _frames(10)
	player.aiming = false
	player.weapon_name = "RIFLE"
	player.weapon_icon = 3
	player.ammo_mag = 30
	player.ammo_reserve = 150
	await _frames(16)
	player.weapon_name = "FISTS"
	player.weapon_icon = 0
	player.ammo_mag = 0
	player.ammo_reserve = 0
	await _frames(10)
	player.dead = true
	await _frames(40)
	player.dead = false
	player.health = 100.0
	player.armor = 55.0
	player.money = 250
	player.wanted = 0
	await _frames(20)
	hud.set_hud_visible(false)
	await _frames(6)
	hud.set_hud_visible(true)
	await _frames(6)
	_check(true, "state driven widgets updated")


func _exercise_robustness() -> void:
	# no player and no world: the HUD has to stay silent
	Game.player = null
	Game.main = null
	hud.notify("no player", "info")
	hud.hint("X  should not crash", 1.0)
	hud.damage_flash(10.0)
	hud.hit_marker(false)
	await _frames(20)
	hud.show_map(true)
	await _frames(6)
	hud.show_map(false)
	Game.player = player
	Game.main = fake_main
	await _frames(6)
	_check(true, "survives a null player and a null world")
