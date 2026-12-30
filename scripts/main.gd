extends Node3D
## Scene root: builds the world and runs the scripted tests.

const Autotest := preload("res://scripts/core/autotest.gd")
const CharacterScript := preload("res://scripts/characters/character.gd")
const CharLook := preload("res://scripts/characters/char_look.gd")
const WeaponScript := preload("res://scripts/weapons/weapon.gd")
const PlayerScript := preload("res://scripts/player/player.gd")
const LandmarksScript := preload("res://scripts/world/landmarks.gd")
const BalloonsScript := preload("res://scripts/world/balloons.gd")
const SeagullsScript := preload("res://scripts/ambient/seagulls.gd")
const FireworksScript := preload("res://scripts/fx/fireworks.gd")
const StuntsScript := preload("res://scripts/stunts/stunts.gd")
const KnockdownScript := preload("res://scripts/props/knockdown.gd")
const BoatsScript := preload("res://scripts/boats/boats.gd")
const MonorailScript := preload("res://scripts/world/monorail.gd")
const Hitscan := preload("res://scripts/weapons/hitscan.gd")

## Where the player starts: the kerb of Av. Central, just south of the junction with Calle 7.
const START_HINT := Vector3(-620.0, 0.0, -340.0)
const RESPAWN_DELAY := 10.0
const CONTROLS_HINT := "WASD move   Mouse look   F enter / leave vehicle   1-6 weapons   RMB aim   LMB fire   M map"

var env: DayNight
var traffic: Traffic
var weather: Weather
var ambience: Ambience
var hud: Hud
var player: Player
var gameplay := false

var _respawn_t := -1.0
var _signal_t := 0.0
var _photo := false
var _mode_before_photo := 0
var layout: CityLayout
var terrain: Terrain
var water: Water
var roads: RoadMesher
var buildings: Buildings
var airport: Airport
var night_lights: NightLights
var landmarks: Node3D
var balloons: Node3D
var props: Props
var peds: Peds
var police: Police
var pickups: Pickups
var seagulls: Node3D
var fireworks: Node3D
var stunts: Node3D
var knockdown: Node3D
var boats: Node3D
var monorail: Node3D


func _ready() -> void:
	Game.main = self
	var test: String = Game.get_arg("autotest")
	# the test scenes instance this scene under a test root and bring their own systems
	gameplay = get_parent() == get_tree().root and (test == "" or test == "play" or test == "benchplay" or test == "wheel" or test == "show" or test == "fw" or test == "knock" or test == "boats" or test == "benchmarina" or test == "crowd" or test == "cheat")
	var t0 := Time.get_ticks_msec()
	env = DayNight.new()
	env.name = "DayNight"
	add_child(env)
	layout = CityLayout.new()
	layout.build_shore_map()
	layout.build_roads()
	LandmarksScript.reserve_lots(layout)
	print("layout ", Time.get_ticks_msec() - t0, " ms")
	terrain = Terrain.new()
	terrain.name = "Terrain"
	add_child(terrain)
	terrain.build(layout)
	print("terrain ", Time.get_ticks_msec() - t0, " ms")
	water = Water.new()
	water.name = "Water"
	add_child(water)
	water.build(layout)
	print("water ", Time.get_ticks_msec() - t0, " ms")
	roads = RoadMesher.new()
	roads.build(self, layout)
	buildings = Buildings.new()
	buildings.build(self, layout)
	airport = Airport.new()
	add_child(airport)
	airport.build(self)
	landmarks = LandmarksScript.new()
	landmarks.name = "Landmarks"
	add_child(landmarks)
	landmarks.build(self)
	balloons = BalloonsScript.new()
	balloons.name = "Balloons"
	add_child(balloons)
	balloons.build()
	props = Props.new()
	props.name = "Props"
	add_child(props)
	props.setup(self)
	for e: Array in landmarks.extra:
		props.add_extra(e[0], e[1], e[2], e[3], e[4])
	props.build()
	monorail = MonorailScript.new()
	monorail.name = "Monorail"
	add_child(monorail)
	monorail.build(self)
	night_lights = NightLights.new()
	night_lights.name = "NightLights"
	add_child(night_lights)
	_bake_lights()
	print("WORLD BUILT in ", Time.get_ticks_msec() - t0, " ms")
	if gameplay:
		_start_gameplay()
	if Game.args.has("autotest"):
		var at := Autotest.new()
		at.name = "Autotest"
		add_child(at)
		_register_tests(at)
		at.start(self, Game.get_arg("autotest"))


## Bakes the street lighting from every lamp list in the world (props, landmarks).
func _bake_lights() -> void:
	var lamps: Array = []
	var p := get_node_or_null("Props")
	if p != null and p.get("lamps") != null:
		lamps.append_array(p.get("lamps"))
	if landmarks != null and landmarks.get("lamps") != null:
		lamps.append_array(landmarks.get("lamps"))
	if monorail != null and monorail.get("lamps") != null:
		lamps.append_array(monorail.get("lamps"))
	night_lights.bake(lamps, Rect2(CityLayout.X0, CityLayout.Z0, CityLayout.X1 - CityLayout.X0, CityLayout.Z1 - CityLayout.Z0))
	print("street lamps: ", lamps.size())


func _register_tests(at: Node) -> void:
	at.register("env", _test_env)
	at.register("bench", _test_bench)
	at.register("city", _test_city)
	at.register("top", _test_top)
	at.register("bld", _test_bld)
	at.register("drive", _test_drive)
	at.register("chars", _test_chars)
	at.register("play", _test_play)
	at.register("airport", _test_airport)
	at.register("props", _test_props)
	at.register("tour", _test_tour)
	at.register("balloons", _test_balloons)
	at.register("wheel", _test_wheel)
	at.register("benchplay", _test_benchplay)
	at.register("show", _test_show)
	at.register("fw", _test_fw)
	at.register("knock", _test_knock)
	at.register("boats", _test_boats)
	at.register("benchmarina", _test_bench_marina)
	at.register("crowd", _test_crowd)
	at.register("mono", _test_mono)
	at.register("npc", _test_npc)
	at.register("cheat", _test_cheat)


## The F8 test cheat hands out every weapon:  --autotest=cheat
func _test_cheat(t: Node) -> void:
	await t.wait(0.5)
	for down: bool in [true, false]:
		var ev := InputEventKey.new()
		ev.keycode = KEY_F8
		ev.physical_keycode = KEY_F8
		ev.pressed = down
		Input.parse_input_event(ev)
		await t.frames(3)
	var have := []
	for i in player.owned.size():
		if player.owned[i]:
			var w: Weapon = player.weapons[i]
			have.append("%s %d+%d" % [w.display_name, w.mag_ammo, w.reserve_ammo])
	print("CHEAT owned=", player.owned, " -> ", ", ".join(have))


func _test_wheel(t: Node) -> void:
	t.set_time(20.4)
	var c: Vector3 = landmarks.call("wheel_platform")
	player.teleport(c + Vector3(0.5, 0.1, 1.2), 0.0)
	player.rig.yaw = PI * 0.5
	await t.wait(0.8)
	print("WHEEL prompt: ", landmarks.call("interact_prompt", player))
	await t.shot("platform", 6)
	t.press("interact")
	await t.frames(3)
	t.release("interact")
	var t0 := Time.get_ticks_msec() / 1000.0
	while player.ride == null and Time.get_ticks_msec() / 1000.0 - t0 < 12.0:
		await t.wait(0.1)
	print("WHEEL boarded=", player.ride != null, " after ", snappedf(Time.get_ticks_msec() / 1000.0 - t0, 0.1), " s")
	await t.wait(1.5)
	await t.shot("boarded", 6)
	await t.wait(10.0)
	player.rig.yaw = PI * 0.5
	await t.shot("rising_city", 4)
	await t.wait(11.0)
	await t.shot("top_city", 4)
	player.rig.yaw = -PI * 0.5
	await t.shot("top_sea", 4)
	player.rig.yaw = PI * 0.25
	player.rig.pitch = -0.35
	await t.shot("top_down", 4)
	t.press("camera_mode")
	await t.frames(3)
	t.release("camera_mode")
	player.rig.yaw = PI * 0.5
	player.rig.pitch = -0.1
	await t.shot("first_person", 30)
	t.press("camera_mode")
	await t.frames(3)
	t.release("camera_mode")
	t.press("interact")
	await t.frames(3)
	t.release("interact")
	t0 = Time.get_ticks_msec() / 1000.0
	while player.ride != null and Time.get_ticks_msec() / 1000.0 - t0 < 40.0:
		await t.wait(0.1)
	print("WHEEL left=", player.ride == null, " after ", snappedf(Time.get_ticks_msec() / 1000.0 - t0, 0.1), " s at ", player.global_position)
	await t.wait(1.0)
	await t.shot("off", 6)
	# by day: a closer look at the cabin, then hop off straight away
	t.set_time(16.5)
	await t.wait(1.0)
	player.teleport(c + Vector3(-0.6, 0.1, -1.3), 0.0)
	await t.wait(0.8)
	t.press("interact")
	await t.frames(3)
	t.release("interact")
	t0 = Time.get_ticks_msec() / 1000.0
	while player.ride == null and Time.get_ticks_msec() / 1000.0 - t0 < 12.0:
		await t.wait(0.1)
	print("WHEEL day boarded=", player.ride != null, " after ", snappedf(Time.get_ticks_msec() / 1000.0 - t0, 0.1), " s")
	player.rig.ride_dist = 3.0
	player.rig.yaw = PI * 0.5
	player.rig.pitch = -0.1
	await t.wait(2.5)
	await t.shot("day_cabin", 20)
	t.press("camera_mode")
	await t.frames(3)
	t.release("camera_mode")
	player.rig.yaw = -PI * 0.5
	await t.wait(0.5)
	await t.shot("day_first_person", 30)
	t.press("camera_mode")
	await t.frames(3)
	t.release("camera_mode")
	t.press("interact")
	await t.frames(3)
	t.release("interact")
	t0 = Time.get_ticks_msec() / 1000.0
	while player.ride != null and Time.get_ticks_msec() / 1000.0 - t0 < 40.0:
		await t.wait(0.1)
	print("WHEEL day left=", player.ride == null, " after ", snappedf(Time.get_ticks_msec() / 1000.0 - t0, 0.1), " s at ", player.global_position)
	await t.wait(1.0)
	await t.shot("day_off", 6)
	# the people in the cabins
	print("WHEEL riders=", landmarks.call("rider_count"), " free cabins=", landmarks.call("free_cabins"))
	var k2: int = landmarks.call("full_cabin")
	var k1: int = landmarks.call("single_cabin")
	landmarks.set("_wheel_w", 0.0)
	for k: int in [k2, k1]:
		if k < 0:
			continue
		var g: Vector3 = landmarks.call("cabin_position", k)
		t.view(g + Vector3(2.6, -1.0, 6.5), g + Vector3(0.0, -1.9, 0.0), 40.0)
		await t.shot("riders_%d" % k, 12)
	t.set_time(22.5)
	if k2 >= 0:
		var g2: Vector3 = landmarks.call("cabin_position", k2)
		t.view(g2 + Vector3(2.6, -1.0, 6.5), g2 + Vector3(0.0, -1.9, 0.0), 40.0)
		await t.shot("riders_night", 30)
	print("WHEEL TEST DONE")


func _test_bench(t: Node) -> void:
	t.set_time(17.3)
	t.view(Vector3(905.0, 9.0, -260.0), Vector3(300.0, 40.0, -520.0), 62.0)
	await t.frames(30)
	for q in 4:
		Game.settings["quality"] = q
		Game.apply_settings()
		var ms: float = await t.bench(90)
		print("BENCH quality=%d frame=%.2f ms (%.1f fps)" % [q, ms, 1000.0 / ms])


func _test_city(t: Node) -> void:
	t.set_time(17.3)
	t.view(Vector3(-250.0, 380.0, 420.0), Vector3(-700.0, 0.0, -400.0), 55.0)
	await t.shot("aerial")
	t.view(Vector3(-300.0, 1500.0, -50.0), Vector3(-300.0, 0.0, -50.01), 60.0)
	await t.shot("map")
	t.view(Vector3(-617.0, 3.4, 40.0), Vector3(-619.0, 3.0, -300.0), 62.0)
	await t.shot("avenue")
	t.view(Vector3(-598.0, 13.0, -500.0), Vector3(-620.0, 2.0, -530.0), 55.0)
	await t.shot("junction")
	t.view(Vector3(-137.0, 3.6, -250.0), Vector3(-138.0, 3.2, -700.0), 62.0)
	await t.shot("boulevard")
	t.view(Vector3(-70.0, 5.0, -110.0), Vector3(-45.0, 7.0, -170.0), 62.0)
	await t.shot("bridge")
	t.set_time(21.5)
	RenderingServer.global_shader_parameter_set(&"nt_wet", 1.0)
	t.view(Vector3(-617.0, 3.4, 40.0), Vector3(-619.0, 3.0, -300.0), 62.0)
	await t.shot("avenue_wet_night")
	RenderingServer.global_shader_parameter_set(&"nt_wet", 0.0)


func _test_top(t: Node) -> void:
	t.set_time(12.5)
	t.view(Vector3(-620.0, 110.0, -530.0), Vector3(-620.0, 0.0, -529.99), 40.0)
	await t.shot("junction_central")
	t.view(Vector3(-140.0, 110.0, -290.0), Vector3(-140.0, 0.0, -289.99), 40.0)
	await t.shot("boulevard")
	t.view(Vector3(-500.0, 170.0, 190.0), Vector3(-500.0, 0.0, 190.01), 40.0)
	await t.shot("bridge_end")
	t.view(Vector3(75.0, 150.0, -170.0), Vector3(75.0, 0.0, -169.99), 40.0)
	await t.shot("cay")
	t.view(Vector3(505.0, 190.0, 430.0), Vector3(505.0, 0.0, 430.01), 40.0)
	await t.shot("five_way")
	t.view(Vector3(-100.0, 190.0, 700.0), Vector3(-100.0, 0.0, 700.01), 40.0)
	await t.shot("airport_bend")


func _test_env(t: Node) -> void:
	var times := [[17.3, "golden"], [18.45, "sunset"], [19.25, "dusk"], [22.0, "night"], [6.35, "sunrise"], [12.5, "noon"]]
	for s: Array in times:
		t.set_time(s[0])
		t.view(Vector3(905.0, 9.0, -260.0), Vector3(300.0, 40.0, -520.0), 62.0)
		await t.shot(s[1])
	t.set_time(12.5)
	t.view(Vector3(-150.0, 620.0, 1250.0), Vector3(-500.0, 0.0, 100.0), 60.0)
	await t.shot("aerial_noon")
	t.set_time(18.3)
	t.view(Vector3(60.0, 6.0, 150.0), Vector3(-200.0, 30.0, -300.0), 65.0)
	await t.shot("bay_sunset")


func _test_bld(t: Node) -> void:
	t.set_time(17.3)
	t.view(Vector3(-494.0, 4.4, -360.0), Vector3(-506.0, 34.0, -560.0), 62.0)
	await t.shot("centro_street")
	t.view(Vector3(-120.0, 150.0, 260.0), Vector3(-560.0, 50.0, -590.0), 55.0)
	await t.shot("skyline")
	t.view(Vector3(752.0, 4.6, -250.0), Vector3(722.0, 14.0, -400.0), 62.0)
	await t.shot("ocean_drive")
	t.view(Vector3(-915.0, 7.0, -40.0), Vector3(-960.0, 3.0, -150.0), 62.0)
	await t.shot("houses")
	t.view(Vector3(-440.0, 9.0, 62.0), Vector3(-440.0, 5.0, 140.0), 62.0)
	await t.shot("industrial")
	t.view(Vector3(-560.0, 460.0, -560.0), Vector3(-560.0, 0.0, -559.99), 55.0)
	await t.shot("roofs")
	t.set_time(21.5)
	t.view(Vector3(-120.0, 150.0, 260.0), Vector3(-560.0, 50.0, -590.0), 55.0)
	await t.shot("skyline_night")
	t.view(Vector3(752.0, 4.6, -250.0), Vector3(722.0, 14.0, -400.0), 62.0)
	await t.shot("ocean_drive_night")
	t.view(Vector3(-494.0, 4.4, -360.0), Vector3(-506.0, 34.0, -560.0), 62.0)
	await t.shot("centro_street_night")

func _test_airport(t: Node) -> void:
	t.set_time(16.8)
	t.view(Vector3(-380.0, 230.0, 420.0), Vector3(-760.0, 0.0, 820.0), 55.0)
	await t.shot("aerial")
	t.view(Vector3(-700.0, 5.0, 566.0), Vector3(-700.0, 12.0, 625.0), 70.0)
	await t.shot("terminal_front")
	t.view(Vector3(-560.0, 7.0, 790.0), Vector3(-720.0, 6.0, 680.0), 60.0)
	await t.shot("apron")
	t.view(Vector3(-1318.0, 5.2, 1010.0), Vector3(-1100.0, 3.0, 1010.0), 60.0)
	await t.shot("threshold")
	t.view(Vector3(-1090.0, 6.0, 760.0), Vector3(-1130.0, 4.0, 680.0), 60.0)
	await t.shot("hangars")
	t.view(Vector3(-275.0, 6.0, 830.0), Vector3(-300.0, 3.0, 800.0), 60.0)
	await t.shot("helipad")
	t.view(Vector3(-690.0, 9.0, 775.0), Vector3(-705.0, 3.0, 690.0), 60.0)
	await t.shot("jets")
	t.view(Vector3(-800.0, 4.5, 722.0), Vector3(-740.0, 3.5, 694.0), 60.0)
	await t.shot("jet_side")
	t.view(Vector3(-1110.0, 4.5, 735.0), Vector3(-1120.0, 3.0, 676.0), 60.0)
	await t.shot("hangar_inside")
	t.view(Vector3(-1115.0, 7.0, 850.0), Vector3(-1115.0, 2.0, 790.0), 60.0)
	await t.shot("ga_apron")
	t.view(Vector3(-520.0, 5.0, 690.0), Vector3(-560.0, 30.0, 625.0), 65.0)
	await t.shot("tower")
	t.set_time(21.5)
	await t.frames(40)
	t.view(Vector3(-700.0, 5.0, 566.0), Vector3(-700.0, 12.0, 625.0), 70.0)
	await t.shot("terminal_night")
	t.view(Vector3(-560.0, 7.0, 790.0), Vector3(-720.0, 6.0, 680.0), 60.0)
	await t.shot("apron_night")
	t.view(Vector3(-380.0, 230.0, 420.0), Vector3(-760.0, 0.0, 820.0), 55.0)
	await t.shot("aerial_night")


## Frame cost with the whole game running (traffic, pedestrians, police, props, landmarks):
##   --autotest=benchplay [--time=18.0]
func _test_benchplay(t: Node) -> void:
	t.set_time(float(Game.get_arg("time", "18.0")))
	await t.wait(6.0)
	player.rig.cam.make_current()
	var n := 300
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	await t.frames(30)
	var t0 := Time.get_ticks_usec()
	var phys := 0.0
	var proc := 0.0
	for i in n:
		await get_tree().process_frame
		phys += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
		proc += Performance.get_monitor(Performance.TIME_PROCESS)
	var ms := float(Time.get_ticks_usec() - t0) / n / 1000.0
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	print("BENCHPLAY frame=%.2f ms (%.1f fps) physics=%.2f ms process=%.2f ms peds_phys=%.2f peds_proc=%.2f draw_calls=%d prims=%d cars=%d parked=%d peds=%d drivers=%d" % [
		ms, 1000.0 / ms, phys / n * 1000.0, proc / n * 1000.0, peds.phys_time_ms(), peds.proc_time_ms(),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
		traffic.active_count(), traffic.parked_count(), peds.count(), peds.driver_count()])
	await t.shot("bench")


## Frame cost at the marina promenade with the whole game running:  --autotest=benchmarina
func _test_bench_marina(t: Node) -> void:
	t.set_time(17.3)
	for v: Array in [["market", Vector3(-364.0, 5.5, 252.0), Vector3(-420.0, 1.6, 252.0), 62.0],
			["court", Vector3(-308.0, 8.0, 228.0), Vector3(-330.0, 1.5, 250.0), 62.0],
			["cinema", Vector3(-468.0, 5.0, 266.0), Vector3(-503.0, 6.5, 252.0), 62.0],
			["promenade", Vector3(-367.0, 130.0, 345.0), Vector3(-367.0, 0.0, 252.0), 50.0]]:
		t.view(v[1], v[2], v[3])
		await t.frames(30)
		var ms: float = await t.bench(90)
		print("BENCHMARINA %s frame=%.2f ms (%.1f fps) draw_calls=%d prims=%d" % [v[0], ms, 1000.0 / ms,
				int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
				int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))])


## One close shot per balloon:  --autotest=balloons [--time=21.5]
func _test_balloons(t: Node) -> void:
	t.set_time(float(Game.get_arg("time", "15.0")))
	var items: Array = balloons.get("_items")
	for i in items.size():
		var node := items[i]["node"] as Node3D
		var p := node.global_position
		t.view(p + Vector3(42.0, -10.0, 46.0), p + Vector3(0.0, 7.0, 0.0), 52.0)
		await t.shot("balloon_%d" % i)


## The street performers and the fishermen:  --autotest=npc
func _test_npc(t: Node) -> void:
	var y := CityLayout.CITY_Y - 0.01
	var perf: Dictionary = landmarks.get("_performers")
	print("NPC performers=", perf.size(), " guests=", landmarks.get("_people").size())
	t.set_time(16.5)
	t.view(Vector3(-350.4, y + 1.45, 248.7), Vector3(-352.0, y + 1.15, 248.0), 50.0)
	await t.shot("busker")
	t.view(Vector3(-351.2, y + 1.5, 244.6), Vector3(-352.0, y + 1.0, 248.0), 55.0)
	await t.shot("busker_side")
	t.view(Vector3(-345.5, y + 2.6, 251.0), Vector3(-352.0, y + 1.0, 248.2), 55.0)
	await t.shot("audience")
	t.view(Vector3(-360.0, y + 1.6, 256.5), Vector3(-364.0, y + 1.0, 260.0), 55.0)
	await t.shot("dancers")
	t.view(Vector3(-321.5, y + 1.6, 252.0), Vector3(-324.7, y + 1.3, 255.3), 50.0)
	await t.shot("photographer")
	t.view(Vector3(-422.2, 2.3, 332.8), Vector3(-420.0, 1.3, 329.2), 60.0)
	await t.shot("fisherman")
	var jog: Character = null
	for w: Dictionary in landmarks.get("_walkers"):
		if bool(w["jog"]):
			jog = w["body"]
			break
	if jog != null:
		var jp := jog.global_position
		print("NPC jogger at ", jp, " speed=", jog.velocity.length())
		t.view(jp + Vector3(3.5, 1.5, -4.5), jp + Vector3(0.0, 1.0, 0.0), 55.0)
		await t.shot("jogger", 2)
	t.set_time(21.5)
	t.view(Vector3(-350.4, y + 1.45, 248.7), Vector3(-352.0, y + 1.15, 248.0), 50.0)
	await t.shot("busker_night")
	t.view(Vector3(-422.2, 2.3, 332.8), Vector3(-420.0, 1.3, 329.2), 60.0)
	await t.shot("fisherman_night")
	# gunshots on the court and at the dock: the musician and the fishermen run and the music stops
	landmarks.call("on_gunshot", Vector3(-352.0, y, 250.0), null)
	landmarks.call("on_gunshot", Vector3(-420.0, 0.5, 326.0), null)
	await t.wait(2.5)
	var fleeing := 0
	for c: Character in perf:
		if int(perf[c]["state"]) == 1:
			fleeing += 1
	print("NPC after two gunshots: performers fleeing=", fleeing, " of ", perf.size())
	t.view(Vector3(-345.5, y + 6.0, 256.0), Vector3(-352.0, y + 1.0, 248.0), 62.0)
	await t.shot("busker_flees")
	t.view(Vector3(-423.0, 6.0, 335.0), Vector3(-420.0, 1.0, 320.0), 62.0)
	await t.shot("fisherman_flees")
	# they come back when it is quiet again
	await t.wait(42.0)
	var home := 0
	for c: Character in perf:
		var w: Dictionary = perf[c]
		var hp: Vector3 = w["home"]
		var d := Vector2(c.global_position.x - hp.x, c.global_position.z - hp.z).length()
		print("NPC performer state=", w["state"], " distance from home=", snappedf(d, 0.1), " y=", snappedf(c.global_position.y, 0.01))
		if int(w["state"]) == 0 and d < 1.0:
			home += 1
	print("NPC performers back at work: ", home, " of ", perf.size())


## The monorail by day and by night:  --autotest=mono

func _test_mono(t: Node) -> void:
	print("MONO ", monorail.get("built_line"))
	monorail.call("set_running", false)
	# train 0 stands in the west station, train 1 runs along the north boulevard
	monorail.call("set_train_s", 0, float(monorail.call("station_s", 0)) + 20.0)
	monorail.call("set_train_s", 1, _mono_s_near(Vector3(-500.0, 18.0, -530.0)) + 17.0)
	var p0: Vector3 = monorail.call("train_position", 0)
	var p1: Vector3 = monorail.call("train_position", 1)
	print("MONO train 0 front at ", p0, " train 1 front at ", p1, " stations=", monorail.call("station_count"))
	for tm: float in [15.0, 21.5]:
		t.set_time(tm)
		var tag := "day" if tm < 18.0 else "night"
		t.view(Vector3(-628.5, 4.0, -296.0), Vector3(-619.0, 16.5, -350.0), 66.0)
		await t.shot(tag + "_street")
		t.view(p1 + Vector3(13.0, 3.0, 12.0), p1 + Vector3(-4.0, 1.6, 0.0), 55.0)
		await t.shot(tag + "_train")
		t.view(Vector3(-596.0, 24.0, -318.0), Vector3(-620.0, 19.5, -352.0), 60.0)
		await t.shot(tag + "_station")
		t.view(Vector3(-500.0, 150.0, -120.0), Vector3(-500.0, 10.0, -350.0), 55.0)
		await t.shot(tag + "_aerial")
	monorail.call("set_running", true)


## The arc length of the path point nearest to a world position.
func _mono_s_near(target: Vector3) -> float:
	var lap: float = monorail.call("lap_length")
	var best := 0.0
	var bd := 1e9
	var s := 0.0
	while s < lap:
		var q: Vector3 = monorail.call("path_point", s)
		var d := Vector2(q.x - target.x, q.z - target.z).length()
		if d < bd:
			bd = d
			best = s
		s += 1.0
	return best


## A walk through the set pieces:  --autotest=tour [--time=21.5] [--only=<part of a label>]
func _test_tour(t: Node) -> void:
	t.set_time(float(Game.get_arg("time", "16.5")))
	var views := [
		["gas_diner", Vector3(-626.5, 4.2, -318.0), Vector3(-590.0, 3.5, -366.0), 62.0],
		["diner", Vector3(-614.0, 3.3, -312.0), Vector3(-586.0, 4.2, -318.0), 62.0],
		["shop_street", Vector3(-497.0, 3.6, -372.0), Vector3(-505.0, 3.4, -410.0), 62.0],
		["pier_beach", Vector3(815.0, 4.5, -140.0), Vector3(975.0, 20.0, -200.0), 62.0],
		["pier_deck", Vector3(852.0, 5.0, -200.0), Vector3(1010.0, 14.0, -200.0), 66.0],
		["lighthouse", Vector3(745.0, 7.0, 545.0), Vector3(830.0, 18.0, 650.0), 55.0],
		["port", Vector3(-1085.0, 14.0, 245.0), Vector3(-1215.0, 18.0, 322.0), 62.0],
		["marina", Vector3(-318.0, 10.0, 262.0), Vector3(-335.0, 0.0, 322.0), 62.0],
		["marina_docks", Vector3(-292.0, 7.5, 306.0), Vector3(-372.0, 0.0, 332.0), 62.0],
		["marina_top", Vector3(-330.0, 150.0, 331.0), Vector3(-330.0, 0.0, 330.99), 50.0],
		["marina_dock_close", Vector3(-422.0, 3.4, 318.0), Vector3(-402.0, 0.4, 334.0), 66.0],
		["marina_berth", Vector3(-400.0, 6.0, 344.0), Vector3(-420.0, 0.5, 326.0), 60.0],
		["marina_market", Vector3(-364.0, 5.5, 252.0), Vector3(-420.0, 1.6, 252.0), 62.0],
		["marina_market_close", Vector3(-416.0, 3.0, 255.5), Vector3(-424.0, 1.5, 246.5), 60.0],
		["marina_fountain", Vector3(-308.0, 8.0, 228.0), Vector3(-330.0, 1.5, 250.0), 62.0],
		["marina_cafe", Vector3(-246.0, 6.0, 264.0), Vector3(-264.0, 1.6, 226.0), 62.0],
		["marina_cinema", Vector3(-468.0, 5.0, 266.0), Vector3(-503.0, 6.5, 252.0), 62.0],
		["marina_prom_top", Vector3(-367.0, 130.0, 345.0), Vector3(-367.0, 0.0, 252.0), 50.0],
		["marina_cinema_close", Vector3(-486.3, 3.9, 245.0), Vector3(-486.6, 2.95, 248.8), 55.0],
		["marina_cafe_close", Vector3(-259.0, 4.4, 234.5), Vector3(-264.0, 3.2, 230.0), 60.0],
		["marina_guests", Vector3(-321.0, 4.8, 263.0), Vector3(-330.0, 3.4, 250.0), 62.0],
		["hill_letters", Vector3(-930.0, 70.0, -800.0), Vector3(-1185.0, 58.0, -932.0), 35.0],
		["skyline", Vector3(-120.0, 150.0, 260.0), Vector3(-560.0, 50.0, -590.0), 55.0],
		["map", Vector3(-200.0, 1900.0, -170.0), Vector3(-200.0, 0.0, -175.0), 50.0],
		["busker", Vector3(-350.4, 3.45, 248.7), Vector3(-352.0, 3.15, 248.0), 50.0],
		["fisherman", Vector3(-422.2, 2.3, 332.8), Vector3(-420.0, 1.3, 329.2), 60.0],
		["monorail_street", Vector3(-634.0, 4.2, -300.0), Vector3(-620.0, 17.0, -350.0), 62.0],
		["monorail_aerial", Vector3(-500.0, 150.0, -120.0), Vector3(-500.0, 10.0, -350.0), 55.0],
		["balloon_bay", Vector3(-170.0, 7.0, -330.0), Vector3(-40.0, 95.0, -520.0), 70.0],
		["balloon_hill", Vector3(-700.0, 30.0, -560.0), Vector3(-1050.0, 130.0, -900.0), 55.0],
		["balloon_port", Vector3(-1000.0, 12.0, 150.0), Vector3(-1100.0, 95.0, 260.0), 62.0],
	]
	var only := Game.get_arg("only", "")
	for v: Array in views:
		if only != "" and not String(v[0]).contains(only):
			continue
		t.view(v[1], v[2], v[3])
		await t.shot(v[0])


## Gulls and trees by day, the fireworks over the pier at night, a stunt ramp:  --autotest=show
func _test_show(t: Node) -> void:
	t.set_time(15.5)
	await t.wait(2.0)
	# a suburban street with trees
	for e: RoadGraph.Edge in layout.graph.edges:
		var m := layout.graph.edge_point(e, e.length * 0.5)
		if e.kind == RoadGraph.Kind.STREET and not e.bridge and layout.district_at(m.x, m.y) == "Barrio Coral":
			var a := layout.graph.edge_point(e, 4.0)
			var b := layout.graph.edge_point(e, 44.0)
			var y := layout.graph.edge_y(e, 4.0)
			t.view(Vector3(a.x, y + 2.4, a.y), Vector3(b.x, y + 4.5, b.y), 62.0)
			await t.shot("street_trees", 30)
			break
	t.view(Vector3(764.0, 4.5, -96.0), Vector3(776.0, 7.5, -170.0), 62.0)
	await t.shot("beach_palms", 30)
	t.view(Vector3(806.0, 4.2, 70.0), Vector3(829.0, 2.6, 60.0), 60.0)
	await t.shot("beach_ramp", 30)
	t.view(Vector3(958.0, 5.6, -204.5), Vector3(1012.0, 7.0, -196.0), 62.0)
	await t.shot("pier_gulls", 40)
	t.view(Vector3(930.0, 9.0, -218.0), Vector3(1010.0, 16.0, -200.0), 55.0)
	await t.shot("wheel_day", 30)
	# the show: from the beach, from the deck, from a boat, then the finale
	t.set_time(20.9)
	await t.wait(2.0)
	fireworks.call("start_show", 45.0)
	await t.wait(8.0)
	t.view(Vector3(812.0, 3.6, -150.0), Vector3(1060.0, 62.0, -200.0), 62.0)
	await t.shot("fireworks_beach", 6)
	print("SHOW live=", fireworks.call("live_bursts"))
	await t.wait(8.0)
	t.view(Vector3(852.0, 5.2, -200.0), Vector3(1079.0, 52.0, -200.0), 70.0)
	await t.shot("fireworks_deck", 6)
	await t.wait(8.0)
	t.view(Vector3(1105.0, 3.0, -335.0), Vector3(1050.0, 48.0, -205.0), 75.0)
	await t.shot("fireworks_sea", 6)
	await t.wait(10.0)
	t.view(Vector3(812.0, 3.6, -150.0), Vector3(1060.0, 62.0, -200.0), 62.0)
	await t.shot("finale_beach", 6)
	print("SHOW live=", fireworks.call("live_bursts"))
	await t.wait(3.0)
	t.view(Vector3(852.0, 5.2, -200.0), Vector3(1079.0, 52.0, -200.0), 70.0)
	await t.shot("finale_deck", 6)
	await t.wait(9.0)
	t.view(Vector3(930.0, 9.0, -218.0), Vector3(1010.0, 16.0, -200.0), 55.0)
	await t.shot("wheel_night", 20)
	print("SHOW fireworks running=", fireworks.get("running"), " ramps=", stunts.get("ramps").size(), " flocks=", seagulls.get("flock_count"))


## One shell at a time, close up, to judge the sparks:  --autotest=fw
func _test_fw(t: Node) -> void:
	t.set_time(20.5)
	await t.wait(1.0)
	t.view(Vector3(812.0, 3.6, -150.0), Vector3(960.0, 72.0, -180.0), 50.0)
	await t.wait(0.5)
	var kinds: Array[String] = ["peony", "willow"]
	for kind: String in kinds:
		fireworks.call("burst_shell", Vector3(960.0, 75.0, -180.0), Color(1.0, 0.3, 0.2), Color(1.0, 0.7, 0.3), kind)
		await t.wait(0.12)
		await t.shot(kind + "_1", 1)
		await t.wait(0.3)
		await t.shot(kind + "_2", 1)
		await t.wait(0.5)
		await t.shot(kind + "_3", 1)
		await t.wait(0.8)
		await t.shot(kind + "_4", 1)
		await t.wait(2.5)


# ------------------------------------------------------------------ props gallery

func _first_mesh(root: Node) -> Mesh:
	if root is MeshInstance3D:
		return (root as MeshInstance3D).mesh
	for n: Node in root.find_children("*", "MeshInstance3D", true, false):
		return (n as MeshInstance3D).mesh
	return null


func _prop(path: String) -> Node3D:
	var n: Node3D = (load(path) as PackedScene).instantiate()
	PropMats.fix(n)
	return n


func _multimesh(mesh: Mesh, xforms: Array, colors: Array, custom: Array) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
		mm.set_instance_color(i, colors[i])
		mm.set_instance_custom_data(i, custom[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	return mmi


func _test_props(t: Node) -> void:
	t.set_time(16.5)
	var base := Vector3(-1150.0, 0.0, 800.0)
	base.y = _ground_at(base + Vector3(0.0, 2.0, 0.0))
	var ids: Array[String] = ["street_lamp", "street_lamp_double", "traffic_light", "bench", "bus_stop", "trash_can", "hydrant", "bollard", "parking_meter", "news_box", "mailbox", "dumpster", "traffic_cone", "barrier", "stop_sign", "container", "billboard_1", "billboard_2", "billboard_3", "beach_umbrella", "sun_lounger", "lifeguard_tower", "food_cart", "fountain", "planter"]
	var veg: Array[String] = ["palm_a", "palm_b", "tree_a", "tree_b", "bush"]
	var lamps: Array = []
	for i in ids.size():
		var n := _prop("res://assets/models/props/%s.glb" % ids[i])
		add_child(n)
		n.global_position = base + Vector3((i % 13) * 8.0 - 48.0, 0.0, -floorf(i / 13.0) * 14.0)
		if ids[i] == "street_lamp" or ids[i] == "street_lamp_double":
			lamps.append({"pos": n.global_position + Vector3(2.5, 8.8, 0.0), "color": Color(1.0, 0.82, 0.58), "radius": 16.0})
		if ids[i] == "billboard_3":
			n.global_position = base + Vector3(-48.0, 0.0, -28.0)
	for i in veg.size():
		var n2 := _prop("res://assets/models/vegetation/%s.glb" % veg[i])
		add_child(n2)
		n2.global_position = base + Vector3(i * 12.0 - 30.0, 0.0, 30.0)
	# more lamps so the ground shows pools of light
	for i in 6:
		lamps.append({"pos": base + Vector3(-40.0 + i * 16.0, 8.8, 22.0), "color": Color(1.0, 0.82, 0.58), "radius": 16.0})
	night_lights.bake(lamps, Rect2(CityLayout.X0, CityLayout.Z0, CityLayout.X1 - CityLayout.X0, CityLayout.Z1 - CityLayout.Z0))

	var cols := [Color(0.75, 0.16, 0.10), Color(0.10, 0.32, 0.62), Color(0.12, 0.50, 0.30), Color(0.85, 0.55, 0.10), Color(0.55, 0.55, 0.58), Color(0.50, 0.12, 0.40)]
	var xf: Array = []
	var cl: Array = []
	var cu: Array = []
	for i in 6:
		xf.append(Transform3D(Basis.IDENTITY, base + Vector3(-48.0 + i * 7.0, 0.0, 48.0)))
		cl.append(cols[i])
		cu.append(Color(0, 0, 0, 0))
	add_child(_multimesh(PropMats.fixed_mesh(_first_mesh(_prop("res://assets/models/props/container.glb"))), xf, cl, cu))
	xf.clear()
	cl.clear()
	for i in 8:
		xf.append(Transform3D(Util.yaw_basis(i * 0.8), base + Vector3(10.0 + i * 6.0, 0.0, 36.0 + (i % 2) * 8.0)))
		cl.append(Color(0.85 + 0.03 * i, 1.0, 0.85))
		cu.append(Color(0, 0, 0, 0))
	add_child(_multimesh(PropMats.fixed_mesh(_first_mesh(_prop("res://assets/models/vegetation/palm_a.glb"))), xf, cl, cu))
	xf.clear()
	cl.clear()
	cu.clear()
	for i in 3:
		xf.append(Transform3D(Basis.IDENTITY, base + Vector3(-48.0 + i * 9.0, 0.0, 60.0)))
		cl.append(Color(1, 1, 1))
		cu.append(Color(i, 0, 0, 0))
	add_child(_multimesh(PropMats.fixed_mesh(_first_mesh(_prop("res://assets/models/props/traffic_light.glb"))), xf, cl, cu))
	# a car and a character under the lamps, for the pooled real lights
	var car := Vehicle.create("sport", Color(0.62, 0.03, 0.03))
	add_child(car)
	car.global_transform = Transform3D(Util.yaw_basis(-PI * 0.5), base + Vector3(-20.0, 0.7, 22.0))
	var ch := _spawn_char(base + Vector3(-27.0, 0.0, 24.0), 0.4, CharLook.random(RandomNumberGenerator.new()))

	t.view(base + Vector3(0.0, 16.0, 78.0), base + Vector3(0.0, 2.0, 14.0), 60.0)
	await t.shot("all_day")
	t.view(base + Vector3(-44.0, 3.2, 12.0), base + Vector3(-38.0, 2.0, -4.0), 55.0)
	await t.shot("small_day")
	t.view(base + Vector3(8.0, 3.0, 46.0), base + Vector3(2.0, 2.2, 30.0), 60.0)
	await t.shot("veg_day")
	t.set_time(21.5)
	await t.frames(30)
	t.view(base + Vector3(0.0, 16.0, 78.0), base + Vector3(0.0, 2.0, 14.0), 60.0)
	await t.shot("all_night")
	t.view(base + Vector3(-44.0, 3.2, 12.0), base + Vector3(-38.0, 2.0, -4.0), 55.0)
	await t.shot("small_night")
	t.view(base + Vector3(-30.0, 2.6, 36.0), base + Vector3(-22.0, 1.6, 22.0), 55.0)
	await t.shot("car_night")
	t.view(base + Vector3(-44.0, 2.4, 66.0), base + Vector3(-38.0, 4.6, 60.0), 45.0)
	await t.shot("signal_night")
	t.view(base + Vector3(8.0, 3.0, 46.0), base + Vector3(2.0, 2.2, 30.0), 60.0)
	await t.shot("veg_night")
	car.queue_free()
	ch.queue_free()
	print("PROPS gallery done")


func _drive_state(label: String, car: Vehicle, ground_y: float) -> void:
	var p := car.global_position
	print("DRIVE %-14s v=%6.1f km/h  pos=(%8.1f, %6.2f, %7.1f)  yaw=%7.1f  up=%.3f  hp=%4.0f" % [
		label, car.get_speed_kmh(), p.x, p.y - ground_y - float(car.spec["com_y"]), p.z, rad_to_deg(car.global_rotation.y),
		car.global_basis.y.dot(Vector3.UP), car.health])


func _ground_at(pos: Vector3) -> float:
	var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * 5.0, pos - Vector3.UP * 20.0, Game.LAYER_WORLD)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return pos.y
	return (hit["position"] as Vector3).y


func _test_drive(t: Node) -> void:
	t.set_time(17.3)
	var shots := DisplayServer.get_name() != "headless"
	Engine.time_scale = 3.0
	var pad_y := _ground_at(Vector3(-1150.0, 2.0, 800.0))
	print("DRIVE pad y=", pad_y, " land=", layout.land_sdf(-1100.0, 800.0))
	var car := Vehicle.create("sport", Color(0.62, 0.03, 0.03))
	add_child(car)
	car.global_transform = Transform3D(Util.yaw_basis(-PI * 0.5), Vector3(-1150.0, pad_y + 0.7, 800.0))
	car.set_driver(self)
	await t.wait(2.5)
	_drive_state("settle", car, pad_y)
	print("DRIVE wheels=", car.wheels.size(), " radius=", car.wheels[0].wheel_radius, " wheel y=", car.wheels[0].position.y)

	# launch
	car.throttle_in = 1.0
	var t100 := -1.0
	var elapsed := 0.0
	for i in 24:
		await t.wait(0.5)
		elapsed += 0.5
		if t100 < 0.0 and car.get_speed_kmh() >= 100.0:
			t100 = elapsed
		if i % 2 == 1:
			_drive_state("accel %.0fs" % elapsed, car, pad_y)
	print("DRIVE 0-100 km/h in %.1f s" % t100)
	if shots:
		t.view(car.global_position + Vector3(-7.0, 2.4, 0.0), car.global_position + Vector3(0.0, 0.8, 0.0), 62.0)
		await t.shot("chase")

	# braking
	car.throttle_in = 0.0
	car.brake_in = 1.0
	var p0 := car.global_position
	var v0 := car.get_speed()
	var tb := 0.0
	while car.get_speed() > 0.5 and tb < 12.0:
		await t.wait(0.1)
		tb += 0.1
	print("DRIVE brake from %.0f km/h: %.1f m in %.1f s (%.2f g)" % [
		v0 * 3.6, car.global_position.distance_to(p0), tb, v0 / maxf(tb, 0.01) / 9.81])
	car.brake_in = 0.0

	# steady left turn at 50 km/h
	car.throttle_in = 1.0
	while car.get_speed_kmh() < 50.0:
		await t.wait(0.1)
	car.throttle_in = 0.3
	var yaw0 := car.global_rotation.y
	var up_min := 1.0
	for i in 20:
		car.steer_in = 1.0
		await t.wait(0.1)
		up_min = minf(up_min, car.global_basis.y.dot(Vector3.UP))
	var dyaw := wrapf(car.global_rotation.y - yaw0, -PI, PI)
	print("DRIVE left turn 2 s at %.0f km/h: yaw change %.0f deg (positive = left), radius %.1f m, min up %.3f" % [
		car.get_speed_kmh(), rad_to_deg(dyaw), car.get_speed() / maxf(absf(dyaw) / 2.0, 0.001), up_min])
	car.steer_in = 0.0
	car.throttle_in = 0.0
	car.brake_in = 1.0
	await t.wait(1.5)
	car.brake_in = 0.0

	# handbrake turn at 70 km/h
	car.throttle_in = 1.0
	while car.get_speed_kmh() < 70.0:
		await t.wait(0.1)
	car.throttle_in = 0.0
	yaw0 = car.global_rotation.y
	car.steer_in = 1.0
	car.handbrake_in = true
	await t.wait(1.2)
	car.handbrake_in = false
	car.steer_in = 0.0
	dyaw = wrapf(car.global_rotation.y - yaw0, -PI, PI)
	_drive_state("handbrake", car, pad_y)
	print("DRIVE handbrake turn 1.2 s: yaw change %.0f deg" % rad_to_deg(dyaw))
	car.brake_in = 1.0
	await t.wait(1.5)
	car.brake_in = 0.0

	# slalom at about 100 km/h
	car.throttle_in = 1.0
	while car.get_speed_kmh() < 100.0:
		await t.wait(0.1)
	up_min = 1.0
	var slip_max := 0.0
	for i in 10:
		car.steer_in = 1.0 if i % 2 == 0 else -1.0
		car.throttle_in = 0.5
		await t.wait(0.5)
		up_min = minf(up_min, car.global_basis.y.dot(Vector3.UP))
		slip_max = maxf(slip_max, absf(car.linear_velocity.dot(car.global_basis.x)))
	car.steer_in = 0.0
	car.throttle_in = 0.0
	print("DRIVE slalom at %.0f km/h: min up %.3f, max sideways slip %.1f m/s" % [car.get_speed_kmh(), up_min, slip_max])
	car.brake_in = 1.0
	await t.wait(2.0)
	car.brake_in = 0.0

	# drop test
	car.global_transform = Transform3D(Basis(Vector3.FORWARD, 0.35), Vector3(-900.0, pad_y + 4.4, 900.0))
	car.linear_velocity = Vector3(8.0, 0.0, 0.0)
	await t.wait(3.0)
	_drive_state("after drop", car, pad_y)

	# destruction
	car.apply_damage(5000.0, null, car.global_position, Vector3.UP, "bullet")
	await t.wait(6.0)
	print("DRIVE after damage: alive=", car.is_alive(), " exploded=", car._exploded, " pos y=", car.global_position.y - pad_y)

	# every model: ride height and stability
	var ids: Array[String] = ["sport", "sedan", "hatch", "suv", "pickup", "van", "taxi", "police"]
	var lineup: Array[Vehicle] = []
	for i in ids.size():
		var v := Vehicle.create(ids[i])
		add_child(v)
		v.global_transform = Transform3D(Util.yaw_basis(-PI * 0.5), Vector3(-1150.0, pad_y + 0.7, 760.0 + i * 4.0))
		v.set_driver(self)
		lineup.append(v)
	await t.wait(3.0)
	for v in lineup:
		_drive_state(v.vehicle_id, v, pad_y)
	car.queue_free()
	if shots:
		Engine.time_scale = 1.0
		t.set_time(17.3)
		await t.frames(20)
		t.view(Vector3(-1138.0, pad_y + 3.4, 801.0), Vector3(-1150.0, pad_y + 0.7, 775.0), 58.0)
		await t.shot("lineup_day")
		t.view(Vector3(-1141.0, pad_y + 1.5, 793.5), Vector3(-1150.0, pad_y + 0.6, 789.0), 50.0)
		await t.shot("lineup_sport")
		t.set_time(21.5)
		await t.frames(30)
		t.view(Vector3(-1138.0, pad_y + 3.4, 801.0), Vector3(-1150.0, pad_y + 0.7, 775.0), 58.0)
		await t.shot("lineup_night")
		lineup[7].siren_on = true
		t.view(Vector3(-1143.0, pad_y + 1.6, 786.0), Vector3(-1150.0, pad_y + 0.8, 784.5), 55.0)
		await t.shot("police_night")
		# in the city: parked on Av. Central with the lights on
		var city_car := lineup[0]
		city_car.global_transform = Transform3D(Util.yaw_basis(0.0), Vector3(-618.4, 2.7, -350.0))
		await t.wait(2.0)
		t.view(Vector3(-613.0, 3.3, -362.0), Vector3(-618.4, 2.7, -350.0), 55.0)
		await t.shot("city_night_front")
		t.view(Vector3(-624.0, 3.6, -338.0), Vector3(-618.4, 2.7, -350.0), 55.0)
		await t.shot("city_night_rear")
		t.set_time(17.3)
		await t.frames(30)
		t.view(Vector3(-613.0, 3.3, -362.0), Vector3(-618.4, 2.7, -350.0), 55.0)
		await t.shot("city_day_front")
	Engine.time_scale = 1.0


func _spawn_char(pos: Vector3, yaw: float, look: CharLook, weapon_id := "") -> CharacterScript:
	var c: CharacterScript = CharacterScript.new()
	c.configure(look)
	add_child(c)
	c.teleport(pos, yaw)
	if weapon_id != "":
		var w := WeaponScript.create(weapon_id)
		var wm: Node3D = load("res://assets/models/weapons/%s.glb" % weapon_id).instantiate()
		w.set_model(wm)
		c.set_weapon(w)
	return c


func _freeze_shot(t: Node, label: String, pos: Vector3, target: Vector3, fov := 50.0) -> void:
	# the test camera is moved while time stands still, so it must not be physics-interpolated
	(t.cam as Camera3D).physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	Engine.time_scale = 0.0
	t.view(pos, target, fov)
	await t.shot(label, 6)
	Engine.time_scale = 1.0


func _test_chars(t: Node) -> void:
	t.set_time(16.5)
	var base := Vector3(-1150.0, 0.0, 800.0)
	base.y = _ground_at(base + Vector3(0.0, 2.0, 0.0))
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var fwd := Vector3.FORWARD
	# locomotion
	var loco := [
		[_spawn_char(base + Vector3(-3.0, 0.0, 30.0), 0.0, CharLook.random(rng)), 0.0],
		[_spawn_char(base + Vector3(-1.0, 0.0, 30.0), 0.0, CharLook.random(rng)), 1.5],
		[_spawn_char(base + Vector3(1.0, 0.0, 30.0), 0.0, CharLook.random(rng)), 3.9],
		[_spawn_char(base + Vector3(3.0, 0.0, 30.0), 0.0, CharLook.random(rng)), 6.9],
	]
	for e: Array in loco:
		var ch: CharacterScript = e[0]
		ch.wish_dir = fwd
		ch.wish_speed = e[1]
	# weapons
	var gun_z := -5.0
	var pistol := _spawn_char(base + Vector3(-3.0, 0.0, gun_z), 0.0, CharLook.role(rng, "police"), "pistol")
	pistol.aiming = true
	var smg := _spawn_char(base + Vector3(-1.5, 0.0, gun_z), 0.0, CharLook.random(rng), "smg")
	smg.aiming = true
	var rifle := _spawn_char(base + Vector3(0.0, 0.0, gun_z), 0.0, CharLook.random(rng), "rifle")
	rifle.aiming = true
	var shotgun := _spawn_char(base + Vector3(1.5, 0.0, gun_z), 0.0, CharLook.role(rng, "crew"), "shotgun")
	var rpg := _spawn_char(base + Vector3(3.0, 0.0, gun_z), 0.0, CharLook.role(rng, "gang"), "rpg")
	rpg.aiming = true
	# gestures
	var gest_z := 16.0
	var names: Array[String] = ["hands_up", "wave", "phone", "dance", "cower", "crossed", "talk", "point"]
	for i in names.size():
		var ch := _spawn_char(base + Vector3(-5.25 + i * 1.5, 0.0, gest_z), 0.0, CharLook.random(rng))
		ch.anim.gesture = names[i]
	await t.wait(1.6)
	print("CHARS loco z:", loco[1][0].global_position.z - base.z, " ", loco[2][0].global_position.z - base.z, " ", loco[3][0].global_position.z - base.z)
	var lz := (loco[2][0] as Node3D).global_position.z - base.z
	var wz := (loco[1][0] as Node3D).global_position.z - base.z
	await _freeze_shot(t, "loco_side", base + Vector3(-10.0, 1.3, lz - 1.0), base + Vector3(0.0, 1.0, lz - 1.0), 52.0)
	await _freeze_shot(t, "loco_front", base + Vector3(0.0, 1.5, lz - 9.0), base + Vector3(0.0, 1.0, lz), 52.0)
	await _freeze_shot(t, "walk_close", base + Vector3(-6.0, 1.1, wz - 0.6), base + Vector3(-1.0, 0.95, wz - 0.6), 42.0)
	await _freeze_shot(t, "guns_front", base + Vector3(0.0, 1.5, gun_z - 7.5), base + Vector3(0.0, 1.05, gun_z), 50.0)
	await _freeze_shot(t, "guns_right", base + Vector3(7.5, 1.4, gun_z - 0.8), base + Vector3(0.0, 1.05, gun_z - 0.4), 50.0)
	await _freeze_shot(t, "guns_close", base + Vector3(1.6, 1.55, gun_z - 1.7), base + Vector3(0.0, 1.25, gun_z), 55.0)
	await _freeze_shot(t, "hands_close", base + Vector3(-0.8, 1.5, gun_z - 1.0), base + Vector3(-0.05, 1.32, gun_z - 0.3), 40.0)
	await _freeze_shot(t, "rpg_close", base + Vector3(4.3, 1.6, gun_z - 1.3), base + Vector3(3.0, 1.4, gun_z - 0.1), 45.0)
	await _freeze_shot(t, "guns_back", base + Vector3(0.9, 1.9, gun_z + 3.2), base + Vector3(0.0, 1.2, gun_z - 4.0), 60.0)
	await _freeze_shot(t, "gestures", base + Vector3(0.0, 1.5, gest_z - 8.5), base + Vector3(0.0, 1.0, gest_z), 52.0)
	print("CHARS done")


# ------------------------------------------------------------------ gameplay

## A spot on the sidewalk beside the road nearest to `hint`. `along` is the fraction of the edge
## from its first node, `side` +1 the right-hand side of the a -> b direction.
func _kerb_spot(hint: Vector3, along: float, side: float) -> Dictionary:
	var e := layout.graph.nearest_edge(Vector2(hint.x, hint.z))
	var s := e.length * along
	var c: Vector2 = layout.graph.edge_point(e, s)
	var d: Vector2 = e.dir * side
	var p := c + e.right * (e.half + 1.2) * side
	var y := layout.graph.edge_y(e, s) + CityLayout.SIDEWALK_H + 0.02
	return {"pos": Vector3(p.x, y, p.y), "yaw": Util.yaw_from_dir(Vector3(d.x, 0.0, d.y)), "edge": e, "s": s}


func _hero_look() -> CharLook:
	var l := CharLook.new()
	l.kind = "m"
	l.skin = Color(0.80, 0.60, 0.45)
	l.hair = Color(0.10, 0.07, 0.05)
	l.hair_style = "hair_short"
	l.top = Color(0.08, 0.50, 0.55)
	l.top2 = Color(0.96, 0.90, 0.78)
	l.top_pattern = 3.0
	l.bottom = Color(0.90, 0.87, 0.80)
	l.bottom_style = "pants_long"
	l.bottom_pattern = 0.0
	l.shoes = Color(0.92, 0.92, 0.90)
	l.glasses = true
	return l


func _start_gameplay() -> void:
	traffic = Traffic.new()
	traffic.name = "Traffic"
	add_child(traffic)
	traffic.setup(self)

	peds = Peds.new()
	peds.name = "Peds"
	add_child(peds)
	peds.setup(self)
	traffic.driver_factory = peds.driver_factory

	police = Police.new()
	police.name = "Police"
	add_child(police)
	police.setup(self)

	pickups = Pickups.new()
	pickups.name = "Pickups"
	add_child(pickups)
	pickups.setup(self)
	_place_pickups()

	weather = Weather.new()
	weather.name = "Weather"
	add_child(weather)

	ambience = Ambience.new()
	ambience.name = "Ambience"
	add_child(ambience)
	ambience.setup(self)

	var spot := _kerb_spot(START_HINT, 0.55, 1.0)
	player = PlayerScript.new()
	player.name = "Player"
	player.configure(_hero_look())
	add_child(player)
	player.teleport(spot["pos"], spot["yaw"])
	for w: Weapon in player.weapons:
		w.set_model(make_weapon_model(w.id))
	player.died.connect(_on_player_died)
	player.rig.yaw = spot["yaw"]

	# the hero's car, parked at the kerb beside the player
	var e: RoadGraph.Edge = spot["edge"]
	var c: Vector2 = layout.graph.edge_point(e, spot["s"])
	var k := c + e.right * (e.half - maxf(e.parking, 2.2) * 0.5)
	var car := Vehicle.create("sport", Color(0.93, 0.36, 0.10))
	car.name = "HeroCar"
	add_child(car)
	car.global_transform = Transform3D(Util.yaw_basis(spot["yaw"]), Vector3(k.x, layout.graph.edge_y(e, spot["s"]) + 0.7, k.y))
	traffic.foreign_vehicles.append(car)

	# gulls over the water, the fireworks barges off the pier head, the stunt ramps
	seagulls = SeagullsScript.new()
	seagulls.name = "Seagulls"
	add_child(seagulls)
	seagulls.setup(self)
	seagulls.build()

	fireworks = FireworksScript.new()
	fireworks.name = "Fireworks"
	add_child(fireworks)
	fireworks.setup(self)

	stunts = StuntsScript.new()
	stunts.name = "Stunts"
	add_child(stunts)
	stunts.setup(self)
	stunts.build()
	fireworks.connect("show_started", _on_fireworks_started)

	# street furniture that comes loose when something hits it hard enough
	knockdown = KnockdownScript.new()
	knockdown.name = "Knockdown"
	add_child(knockdown)
	knockdown.setup(self)

	hud = Hud.new()
	hud.name = "Hud"
	add_child(hud)
	Game.hud = hud

	# speedboats at the marina, off the beach and off the port, two cruisers on the bay, wakes
	boats = BoatsScript.new()
	boats.name = "Boats"
	add_child(boats)
	boats.setup(self)
	boats.build()
	hud.start_requested.connect(_on_start_requested)
	hud.add_blip(airport.marker, "aircraft")
	if Game.get_arg("autotest") == "" and not Game.args.has("learn-bridge"):
		player.rig.orbit_center = spot["pos"]
		player.rig.orbit_radius = 7.5
		player.rig.orbit_height = 2.2
		player.rig.set_mode(CameraRig.Mode.ORBIT)
		hud.show_title(true)
	elif Game.args.has("learn-bridge"):
		player.rig.set_mode(CameraRig.Mode.FOOT)
		player.rig.yaw = spot["yaw"]
	_wire_events()
	print("GAME started at ", spot["pos"], " on ", e.name)


# ------------------------------------------------------------------ the living city

## Fixed pickups: kind, id, where to look for the nearest road (x, z), fraction along it, side,
## respawn seconds. Parks get a health pack each (see _place_pickups).
const PICKUP_SPOTS := [
	["health", "", -620.0, -318.0, 0.5, 1.0, 120.0],
	["cash", "", -620.0, -352.0, 0.5, 1.0, 180.0],
	["ammo", "pistol", -600.0, -400.0, 0.5, -1.0, 60.0],
	["weapon", "smg", -500.0, -530.0, 0.5, 1.0, 240.0],
	["weapon", "rifle", -260.0, -170.0, 0.5, -1.0, 240.0],
	["weapon", "shotgun", -980.0, -650.0, 0.5, 1.0, 240.0],
	["armor", "", -740.0, -290.0, 0.5, 1.0, 240.0],
	["health", "", -380.0, 70.0, 0.5, -1.0, 120.0],
	["weapon", "smg", 505.0, -410.0, 0.5, 1.0, 240.0],
	["weapon", "shotgun", 745.0, -650.0, 0.5, 1.0, 240.0],
	["armor", "", 265.0, -170.0, 0.5, 1.0, 240.0],
	["cash", "", 745.0, 190.0, 0.5, -1.0, 180.0],
	["weapon", "rifle", -1100.0, 190.0, 0.5, 1.0, 240.0],
	["weapon", "rpg", -700.0, 560.0, 0.5, 1.0, 300.0],
	["armor", "", -1250.0, 560.0, 0.5, -1.0, 240.0],
	["health", "", -500.0, 560.0, 0.5, 1.0, 120.0],
]


func _place_pickups() -> void:
	for s: Array in PICKUP_SPOTS:
		var k := _kerb_spot(Vector3(s[2], 0.0, s[3]), s[4], s[5])
		var p: Vector3 = k["pos"]
		pickups.add_spot(s[0], s[1], p + Vector3(0.0, 0.05, 0.0), s[6])
	for b: Dictionary in layout.blocks:
		if b["kind"] != "park":
			continue
		var c: Vector2 = b["center"]
		pickups.add_spot("health", "", Vector3(c.x, CityLayout.CITY_Y + CityLayout.SIDEWALK_H + 0.05, c.y), 150.0)


func _on_fireworks_started() -> void:
	Game.notify_ui("Fireworks over the pier head", "info")


func _wire_events() -> void:
	peds.ped_died.connect(_on_ped_died)
	peds.ped_attacked.connect(_on_ped_attacked)
	peds.driver_bailed.connect(_on_driver_bailed)
	for w: Weapon in player.weapons:
		w.fired.connect(_on_player_fired)
	Fx.exploded.connect(_on_explosion)


func _on_player_fired(weapon: Weapon) -> void:
	if weapon.kind == "melee":
		return
	var pos := player.global_position + Vector3(0.0, 1.4, 0.0)
	peds.on_gunshot(pos, player)
	traffic.on_gunshot(pos, player)
	if landmarks.has_method("on_gunshot"):
		landmarks.call("on_gunshot", pos, player)
	police.report_crime("gunfire", pos, player)


func _on_explosion(pos: Vector3, _radius: float, source: Node) -> void:
	peds.on_explosion(pos)
	traffic.on_explosion(pos)
	if landmarks.has_method("on_explosion"):
		landmarks.call("on_explosion", pos)
	if source != null and source == player:
		police.report_crime("explosion", pos, player)


func _by_player(who: Node) -> bool:
	if who == null or not is_instance_valid(who):
		return false
	if who == player:
		return true
	var v := who as Vehicle
	return v != null and v.driver == player


func _on_ped_died(ped: Character, killer: Node) -> void:
	var pos := ped.global_position
	if _by_player(killer):
		police.report_crime("homicide", pos, player)
	var w := ped.weapon
	if w != null and w.id != "fists":
		pickups.drop("weapon", w.id, pos + Vector3(0.0, 1.0, 0.0), 0, 60.0)
	pickups.drop("cash", "", pos + Vector3(0.4, 0.9, 0.3), randi_range(10, 140), 60.0)


func _on_ped_attacked(ped: Character, attacker: Node, _kind: String) -> void:
	if _by_player(attacker):
		police.report_crime("assault", ped.global_position, player)


func _on_driver_bailed(_driver: Character, car: Vehicle) -> void:
	if is_instance_valid(car) and car.driver == player:
		police.report_crime("carjack", car.global_position, player)


## The weapon model for a weapon id (null for fists or a missing file).
func make_weapon_model(id: String) -> Node3D:
	var path := "res://assets/models/weapons/%s.glb" % id
	if id == "fists" or not ResourceLoader.exists(path):
		return null
	return (load(path) as PackedScene).instantiate() as Node3D


## Called by the police module when the player is arrested.
func on_busted() -> void:
	if player.current_vehicle != null:
		player.exit_vehicle()
	var spot := _kerb_spot(player.global_position, 0.5, 1.0)
	var fine := mini(Game.money, 150 + int(Game.money * 0.2))
	Game.add_money(-fine)
	Game.set_wanted(0)
	if police != null:
		police.clear()
	player.reset_loadout()
	player.respawn(spot["pos"], spot["yaw"])
	player.rig.set_target(player)
	player.rig.set_mode(CameraRig.Mode.FOOT)
	player.rig.yaw = spot["yaw"]
	Game.notify_ui("BUSTED.  Bail and fines -$%d" % fine, "wanted")


func _on_start_requested() -> void:
	player.rig.set_mode(CameraRig.Mode.FOOT)
	player.rig.yaw = player.facing
	hud.hint(CONTROLS_HINT, 9.0)
	hud.notify("Welcome to San Verano", "info")


func _process(delta: float) -> void:
	_signal_t += delta
	if _signal_t >= 0.1:
		_signal_t = 0.0
		if props != null:
			props.update_signals()
	if not gameplay:
		return
	if _respawn_t > 0.0:
		_respawn_t -= delta
		if _respawn_t <= 0.0:
			_respawn()
	var photo: bool = hud.is_photo_mode()
	if photo != _photo:
		_photo = photo
		if photo:
			_mode_before_photo = player.rig.mode
			player.rig.set_mode(CameraRig.Mode.FREE)
		else:
			player.rig.set_mode(_mode_before_photo)


func _unhandled_input(event: InputEvent) -> void:
	if not gameplay:
		return
	if _respawn_t > 0.0 and _respawn_t < RESPAWN_DELAY - 1.2 \
			and (event.is_action_pressed("ui_accept") or event.is_action_pressed("interact")):
		_respawn_t = 0.0
		_respawn()
	elif event.is_action_pressed("time_skip"):
		Game.skip_time(1.0)
	elif event.is_action_pressed("quality_cycle"):
		Game.settings["quality"] = (int(Game.settings["quality"]) + 1) % 4
		Game.apply_settings()
		hud.notify("Graphics quality: " + Game.QUALITY_NAMES[Game.settings["quality"]], "info")
	elif event.is_action_pressed("fullscreen"):
		Game.settings["fullscreen"] = not Game.settings["fullscreen"]
		Game.apply_settings()
	elif event.is_action_pressed("cheat_weapons"):
		_give_all_weapons()


## Test cheat (F8): every weapon, each with a full reserve.
func _give_all_weapons() -> void:
	var reserve := {"pistol": 96, "smg": 240, "rifle": 180, "shotgun": 36, "rpg": 8}
	for id: String in reserve:
		player.give_weapon(id, int(reserve[id]))
	hud.notify("All weapons", "info")


func _on_player_died(_who: Node3D) -> void:
	# Training episodes reset on their own. A delayed clinic respawn would
	# teleport the player out of a later episode.
	if LearnBridge.active:
		_respawn_t = -1.0
		return
	_respawn_t = RESPAWN_DELAY
	hud.hint("", 0.0)


func _respawn() -> void:
	var spot := _kerb_spot(player.global_position, 0.5, 1.0)
	var bill := mini(Game.money, 100 + int(Game.money * 0.1))
	Game.add_money(-bill)
	Game.set_wanted(0)
	if police != null:
		police.clear()
	player.respawn(spot["pos"], spot["yaw"])
	player.rig.set_mode(CameraRig.Mode.FOOT)
	player.rig.yaw = spot["yaw"]
	Game.notify_ui("Patched up at the clinic.  -$%d" % bill, "warn")


func _test_play(t: Node) -> void:
	t.set_time(17.3)
	var rig := player.rig
	player.damaged.connect(func(_c: Node3D, amount: float, source: Node, kind: String) -> void:
		print("PLAY damaged %.1f by %s kind=%s at %s" % [amount, source, kind, player.global_position]))
	await t.wait(2.0)
	rig.cam.make_current()
	rig.yaw = player.facing - 2.2
	rig.pitch = -0.16
	await t.wait(0.6)
	await t.shot("start")
	print("PLAY player=", player.global_position, " grounded=", player.grounded, " cars=", traffic.active_count(), " parked=", traffic.parked_count())

	# pistol: draw, aim, fire
	await _tap(t, "weapon_2")
	t.press("aim")
	await t.wait(0.7)
	await t.shot("aim")
	for i in 3:
		await _tap(t, "fire")
		await t.wait(0.3)
	await t.shot("fire")
	t.release("aim")
	print("PLAY weapon=", player.weapon.id, " mag=", player.weapon.mag_ammo, "/", player.weapon.reserve_ammo)

	# into the car
	rig.yaw = player.facing
	await _tap(t, "interact")
	await t.wait(1.2)
	print("PLAY in vehicle=", player.current_vehicle, " near=", player._near)
	await t.shot("car")
	# pull out of the parking lane into the road, then drive south in the inner lane
	t.press("move_forward")
	await _follow_lane(t, 1.2, -624.8)
	var car := player.current_vehicle as Vehicle
	var vmax := 0.0
	var elapsed := 0.0
	while elapsed < 5.0:
		await _follow_lane(t, 0.1, -621.6)
		elapsed += 0.1
		vmax = maxf(vmax, car.get_speed_kmh())
		if elapsed > 2.4 and elapsed < 2.6:
			print("PLAY speed=%.1f km/h pos=%s" % [car.get_speed_kmh(), car.global_position])
			await t.shot("driving")
	print("PLAY top speed %.1f km/h, now %.1f km/h at %s" % [vmax, car.get_speed_kmh(), car.global_position])
	t.release("move_forward")
	t.press("move_back")
	var brake_t := 0.0
	while car.get_speed() > 1.5 and brake_t < 8.0:
		await t.wait(0.1)
		brake_t += 0.1
	t.release("move_back")
	await t.wait(0.5)
	print("PLAY stopped after %.1f s at %s" % [brake_t, car.global_position])
	await _tap(t, "interact")
	await t.wait(1.0)
	print("PLAY on foot again=", player.current_vehicle == null, " pos=", player.global_position)
	t.set_time(21.5)
	rig.yaw = player.facing + PI
	rig.pitch = -0.05
	await t.wait(2.5)
	await t.shot("night")
	print("PLAY done")


## The marina berths, a cruiser under way with her wake, and the player at the helm of a speedboat.
func _test_boats(t: Node) -> void:
	t.set_time(15.0)
	await t.wait(1.0)
	t.view(Vector3(-420.0, 7.0, 352.0), Vector3(-420.0, 0.5, 326.0), 60.0)
	await t.shot("marina_berths", 12)
	t.view(Vector3(-404.0, 2.2, 334.0), Vector3(-408.0, 0.8, 326.0), 55.0)
	await t.shot("moored_close", 12)
	var cruiser: Node3D = null
	for slot in boats.get("_slots"):
		if slot.cruiser and slot.node != null and is_instance_valid(slot.node):
			cruiser = slot.node
			break
	if cruiser != null:
		await t.wait(6.0)
		var p := cruiser.global_position
		var fwd := -cruiser.global_transform.basis.z
		var side := cruiser.global_transform.basis.x
		print("BOATS cruiser at ", p, " speed %.1f" % (cruiser as RigidBody3D).linear_velocity.length(), " foam ", boats.foam_live(String(cruiser.name)))
		t.view(p - fwd * 16.0 + side * 9.0 + Vector3.UP * 5.0, p + fwd * 4.0 + Vector3.UP * 0.8, 55.0)
		await t.shot("cruiser_wake", 8)
		t.view(p + fwd * 9.0 - side * 5.0 + Vector3.UP * 2.0, p + Vector3.UP * 1.0, 50.0)
		await t.shot("cruiser_front", 8)
	# the player takes a hull out
	var b := boats.nearest(Vector3(-408.0, 0.0, 325.5)) as Node3D
	player.teleport(b.call("get_exit_position"), 0.0)
	await t.wait(0.4)
	player.enter_vehicle(b)
	await t.wait(1.5)
	print("BOATS boarded=", player.current_vehicle == b, " control=", b.get("player_control"), " engine=", b.get("engine_on"))
	t.press("move_forward")
	await t.wait(4.2)
	var p2 := b.global_position
	var f2 := -b.global_transform.basis.z
	var s2 := b.global_transform.basis.x
	print("BOATS player boat at ", p2, " speed %.1f" % (b as RigidBody3D).linear_velocity.length(), " foam ", boats.foam_live(String(b.name)))
	t.view(p2 - f2 * 15.0 + s2 * 10.0 + Vector3.UP * 5.5, p2 + f2 * 3.0, 55.0)
	await t.shot("player_wake", 6)
	t.view(p2 + f2 * 10.0 - s2 * 4.0 + Vector3.UP * 1.8, p2 + Vector3.UP * 0.9, 50.0)
	await t.shot("player_front", 6)
	t.release("move_forward")
	t.press("move_back")
	await t.wait(2.5)
	t.release("move_back")
	t.set_time(20.6)
	await t.wait(2.0)
	p2 = b.global_position
	f2 = -b.global_transform.basis.z
	s2 = b.global_transform.basis.x
	t.view(p2 - f2 * 15.0 + s2 * 10.0 + Vector3.UP * 5.5, p2 + f2 * 3.0, 55.0)
	await t.shot("player_night", 20)
	player.exit_vehicle()
	await t.wait(1.0)
	print("BOATS done, on foot again=", player.current_vehicle == null, " boats=", boats.boats.size(), " cost us=", boats.avg_usec)

## The promenade crowd: a seated guest can be shot where they sit, and gunfire makes everyone run.
func _test_crowd(t: Node) -> void:
	t.set_time(16.5)
	var y := CityLayout.CITY_Y - 0.01
	var people: Array = landmarks.get("_people")
	var walkers: Array = landmarks.get("_walkers")
	var seated := 0
	for c: Character in people:
		if c.seated_in != null:
			seated += 1
	print("CROWD guests=", people.size(), " seated=", seated, " walkers=", walkers.size())
	var victim: Character = null
	for c: Character in people:
		if c.seated_in != null and c.global_position.x > -300.0 and c.global_position.x < -240.0:
			victim = c
			break
	player.teleport(Vector3(-262.0, y, 208.0), PI)
	player.rig.yaw = PI
	await t.wait(0.8)
	if victim != null:
		var from := victim.global_position + Vector3(0.0, 0.5, -6.0)
		var to := victim.global_position + Vector3(0.0, 0.45, 0.0)
		var hit := Hitscan.ray(get_world_3d().direct_space_state, from, to, Hitscan.hit_mask())
		var who: Node = Hitscan.damageable(hit.get("collider", null)) if not hit.is_empty() else null
		var hp0 := victim.health
		if who != null:
			who.call("apply_damage", 30.0, player, hit["position"], hit["normal"], "bullet")
		print("CROWD shot a seated guest: hit=", who == victim, " health ", hp0, " -> ", victim.health,
				" stood up=", victim.seated_in == null)
	var fleeing := 0
	for w: Dictionary in walkers:
		if float(w["flee_t"]) > 0.0:
			fleeing += 1
	print("CROWD fleeing after the shot: ", fleeing, " wanted=", Game.wanted)
	# a guest killed where they stand must leave no record behind once the body has gone
	var doomed: Character = null
	for w: Dictionary in walkers:
		if is_instance_valid(w["body"]) and (w["body"] as Character).alive:
			doomed = w["body"]
			break
	var walkers_before := walkers.size()
	if doomed != null:
		doomed.corpse_time = 1.0
		doomed.apply_damage(9999.0, player, doomed.global_position, Vector3.UP, "bullet")
	await t.wait(7.0)
	var stale := 0
	for w: Dictionary in walkers:
		if not is_instance_valid(w["body"]):
			stale += 1
	print("CROWD killed guest: body freed=", not is_instance_valid(doomed), " stale walker records=", stale, " walkers ", walkers_before, " -> ", walkers.size())
	await t.wait(1.6)
	t.view(Vector3(-300.0, y + 9.0, 205.0), Vector3(-300.0, y + 1.0, 245.0), 60.0)
	await t.shot("cafe_panic", 10)
	# a pistol shot in the market: everybody within 50 m runs
	player.teleport(Vector3(-420.0, y, 252.0), PI * 0.5)
	player.rig.yaw = PI * 0.5
	await t.wait(0.6)
	await _tap(t, "weapon_2")
	await t.wait(0.5)
	await _tap(t, "fire")
	await t.wait(2.2)
	fleeing = 0
	for w: Dictionary in walkers:
		if float(w["flee_t"]) > 0.0:
			fleeing += 1
	print("CROWD fleeing after the gunshot: ", fleeing, " wanted=", Game.wanted)
	t.view(Vector3(-420.0, y + 14.0, 225.0), Vector3(-420.0, y + 1.0, 258.0), 62.0)
	await t.shot("market_panic", 10)
	await t.wait(6.0)
	fleeing = 0
	for w: Dictionary in walkers:
		if float(w["flee_t"]) > 0.0:
			fleeing += 1
	print("CROWD fleeing 8 s later: ", fleeing)

## A car careering along a pavement: furniture in the air, a lamp post down, a hydrant geyser.
func _test_knock(t: Node) -> void:
	t.set_time(15.5)
	var pl: Array = props.placements
	var h := Vector3.ZERO
	var h_index := -1
	var best := 1.0e18
	for i in pl.size():
		var p: Dictionary = pl[i]
		if p["model"] != "hydrant":
			continue
		var q: Vector3 = p["pos"]
		var d := Vector2(q.x - START_HINT.x, q.z - START_HINT.z).length_squared()
		if d < best:
			best = d
			h = q
			h_index = i
	var e := layout.graph.nearest_edge(Vector2(h.x, h.z))
	# the point of the road centre line nearest to the hydrant
	var c := Vector2.ZERO
	var cd := 1.0e18
	var s := 0.0
	while s <= e.length:
		var q2 := layout.graph.edge_point(e, s)
		var d2 := q2.distance_squared_to(Vector2(h.x, h.z))
		if d2 < cd:
			cd = d2
			c = q2
		s += 1.0
	var dir := Vector3(e.dir.x, 0.0, e.dir.y)
	var to_road := Vector3(c.x - h.x, 0.0, c.y - h.z).normalized()
	var car := Vehicle.create("sport", Color(0.93, 0.36, 0.10))
	car.name = "KnockCar"
	add_child(car)
	# the car comes off the road at a shallow angle and mounts the pavement on the hydrant's line
	var start := h - dir * 26.0 + to_road * 4.5
	car.global_transform = Transform3D(Util.yaw_basis(Util.yaw_from_dir(dir)), start + Vector3.UP * 0.5)
	car.set_driver(self)
	car.engine_on = true
	car.ai_controlled = false
	await t.wait(0.6)
	var cam_a := h + to_road * 6.5 + dir * 9.0 + Vector3.UP * 1.7
	var cam_b := h + to_road * 3.0 - dir * 7.0 + Vector3.UP * 1.5
	print("KNOCK hydrant ", h_index, " at ", h, " road ", e.name, " dir ", dir, " to_road ", to_road)
	t.view(cam_a, h + Vector3.UP * 1.6, 58.0)
	await t.shot("before", 10)
	var taken_at := -1.0
	var elapsed := 0.0
	var loose_max := 0
	var stage := 0
	while elapsed < 11.0:
		var pos := car.global_position
		var along := (pos - h).dot(dir)
		var aim := h if along < -9.0 else h + dir * (along + 9.0)
		var local := car.global_transform.affine_inverse() * aim
		car.steer_in = clampf(-atan2(local.x, -local.z) / 0.5, -1.0, 1.0)
		var v := car.linear_velocity.dot(dir)
		car.throttle_in = clampf((13.0 - v) * 0.5, -1.0, 1.0) if along < 18.0 else 0.0
		car.brake_in = 0.0 if along < 18.0 else 1.0
		await get_tree().physics_frame
		elapsed += 1.0 / 60.0
		loose_max = maxi(loose_max, knockdown.loose_count())
		if int(elapsed * 60.0) % 30 == 0:
			print("KNOCK   t=%.1f along=%.1f lateral=%.2f v=%.1f y=%.2f thr=%.2f loose=%d" % [elapsed, along, (pos - h).dot(to_road), car.linear_velocity.length(), pos.y - h.y, car.throttle_in, knockdown.loose_count()])
		if taken_at < 0.0 and bool((pl[h_index] as Dictionary)["taken"]):
			taken_at = elapsed
			print("KNOCK hydrant taken after %.2f s, car at %.1f m/s" % [elapsed, car.linear_velocity.length()])
		var since := elapsed - taken_at if taken_at >= 0.0 else -1.0
		if stage == 0 and since > 0.2:
			stage = 1
			t.view(cam_a, h + Vector3.UP * 1.6, 58.0)
			await t.shot("impact", 4)
		elif stage == 1 and since > 1.3:
			stage = 2
			t.view(cam_a, h + Vector3.UP * 2.4, 58.0)
			await t.shot("geyser", 4)
		elif stage == 2 and since > 3.2:
			stage = 3
			t.view(cam_b, h + Vector3.UP * 1.8, 62.0)
			await t.shot("after", 4)
		elif stage == 3 and since > 5.5:
			stage = 4
			t.set_time(21.0)
			await t.wait(1.5)
			t.view(cam_a, h + Vector3.UP * 2.4, 58.0)
			await t.shot("night", 20)
			break
	car.throttle_in = 0.0
	car.steer_in = 0.0
	car.brake_in = 1.0
	print("KNOCK loose max ", loose_max, " now ", knockdown.loose_count(), " geyser ", knockdown.geyser_running(), " stats ", knockdown.stats())
	car.queue_free()

## Test helper: steer the player's car along a north-south lane at x = lane_x through the
## movement keys for a while (pure pursuit on a point 14 m ahead).
func _follow_lane(t: Node, seconds: float, lane_x: float) -> void:
	var car := player.current_vehicle as Vehicle
	var elapsed := 0.0
	while elapsed < seconds:
		var p := car.global_position
		var ahead := Vector3(lane_x, p.y, p.z + 14.0)
		var local := car.global_transform.affine_inverse() * ahead
		var s := clampf(-atan2(local.x, -local.z) / 0.45, -1.0, 1.0)
		t.release("move_left")
		t.release("move_right")
		if s > 0.12:
			t.press("move_left")
		elif s < -0.12:
			t.press("move_right")
		await t.frames(1)
		elapsed += get_process_delta_time()
	t.release("move_left")
	t.release("move_right")


func _tap(t: Node, action: String) -> void:
	t.press(action)
	await t.frames(3)
	t.release(action)
