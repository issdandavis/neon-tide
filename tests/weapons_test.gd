extends Node3D
## Headless smoke test for the weapons and FX modules.
##   godot --headless --path . res://tests/weapons_test.tscn --quit-after 900
## Physics and time are scaled up (240 Hz * 4) so a few simulated seconds cost a
## fraction of a real second and the whole run fits the frame budget.

const WeaponScript := preload("res://scripts/weapons/weapon.gd")

const IDS := ["fists", "pistol", "smg", "rifle", "shotgun"]
const PRESS_SECONDS := 1.8

var _fails: Array[String] = []
var _checks := 0
var _dt := 1.0 / 60.0
var _cam: Camera3D
var _target: Node
var _far: Node
var _metal: StaticBody3D
var _shake_count := 0
var _reload_events := 0
var _ammo_events := 0


func _ready() -> void:
	Engine.physics_ticks_per_second = 240
	Engine.time_scale = 4.0
	_dt = 1.0 / float(Engine.physics_ticks_per_second) * Engine.time_scale
	Game.camera_shake.connect(_on_shake)
	_target = get_node("Target")
	_far = get_node("FarTarget")
	_metal = get_node("MetalBlock")
	_check(str(_metal.get_meta("surface", "")) == "metal", "scene: metal block carries surface metadata")
	_check(bool(_target.call("is_alive")), "scene: target is alive at the start")
	_cam = Camera3D.new()
	_cam.name = "TestCamera"
	_cam.fov = 70.0
	add_child(_cam)
	_cam.global_position = Vector3(0.0, 1.6, 2.0)
	_cam.look_at(Vector3(0.0, 1.2, -20.0), Vector3.UP)
	_cam.make_current()
	Game.camera = _cam
	await get_tree().physics_frame
	await _run()


func _run() -> void:
	print("WEAPONS TEST start")
	for wid: String in IDS:
		await _test_weapon(wid)
	await _test_ammo()
	await _test_range()
	await _test_water()
	await _test_rocket()
	await _test_fx()
	_finish()


# ------------------------------------------------------------------------- weapons

func _test_weapon(wid: String) -> void:
	var def: Dictionary = WeaponScript.DEFS[wid]
	var w = WeaponScript.create(wid)
	add_child(w)
	w.set_owner_node(null)
	_check(w.id == wid, wid + ": id")
	_check(w.display_name == str(def["display_name"]), wid + ": display name")
	_check(w.icon_id == int(def["icon"]), wid + ": icon id")
	_check(w.mag_size == int(def["mag"]), wid + ": magazine size")
	_check(w.mag_ammo == int(def["mag"]), wid + ": starts loaded")
	_check(w.reserve_ammo == int(def["reserve"]), wid + ": starts with reserve")
	_check(w.auto == bool(def["auto"]), wid + ": auto flag")
	_check(w.get_muzzle_position().is_equal_approx(w.global_position), wid + ": muzzle falls back to the weapon")
	var model := Node3D.new()
	var marker := Marker3D.new()
	marker.name = "Muzzle"
	marker.position = Vector3(0.0, 0.0, -0.8)
	model.add_child(marker)
	w.set_model(model)
	_check(w.get_muzzle_position().is_equal_approx(Vector3(0.0, 0.0, -0.8)), wid + ": muzzle follows the model marker")

	var origin: Vector3 = Vector3(0.0, 1.4, -10.9) if wid == "fists" else Vector3(0.0, 1.6, -8.0)
	var aim: Vector3 = (_target as Node3D).global_position + Vector3(0.0, 0.1, 0.0)
	var dir := (aim - origin).normalized()
	var hits_before: int = _target.hits
	var shots := 0
	var elapsed := 0.0
	var gated := false
	while elapsed < PRESS_SECONDS:
		if w.try_fire(origin, dir, origin + dir * 0.5):
			shots += 1
			if not gated:
				gated = true
				_check(not w.try_fire(origin, dir, origin + dir * 0.5), wid + ": fire rate gate")
				_check(not w.can_fire(), wid + ": can_fire false during the cooldown")
		elapsed += _dt
		await get_tree().physics_frame
	_check(shots >= 2, wid + ": fires repeatedly (%d shots)" % shots)
	_check(w.mag_ammo >= 0 and (w.mag_size == 0 or w.mag_ammo <= w.mag_size), wid + ": magazine stays in range")
	if w.mag_size == 0:
		_check(w.mag_ammo == 0 and w.reserve_ammo == 0, wid + ": infinite ammo")
	else:
		var initial := int(def["mag"]) + int(def["reserve"])
		_check(w.mag_ammo + w.reserve_ammo + shots == initial,
			wid + ": ammo conserved (%d + %d + %d / %d)" % [w.mag_ammo, w.reserve_ammo, shots, initial])
	_check(_target.hits > hits_before, wid + ": damage counter moved (%d hits)" % (_target.hits - hits_before))
	w.queue_free()


func _test_ammo() -> void:
	var w = WeaponScript.create("pistol")
	add_child(w)
	w.set_owner_node(self)
	w.reload_started.connect(_on_reload_started)
	w.ammo_changed.connect(_on_ammo_changed)
	var origin := Vector3(0.0, 1.6, -8.0)
	var aim: Vector3 = (_target as Node3D).global_position
	var dir := (aim - origin).normalized()
	var fired := 0
	for i in 3:
		if w.try_fire(origin, dir, origin + dir * 0.5):
			fired += 1
		await _sim(0.25)
	_check(fired == 3, "ammo: three rounds fired")
	_check(w.mag_ammo == 9, "ammo: magazine down to 9 (%d)" % w.mag_ammo)
	_reload_events = 0
	_ammo_events = 0
	w.start_reload()
	_check(_reload_events == 1, "reload: reload_started emitted")
	_check(w.is_reloading(), "reload: reload in progress")
	_check(not w.try_fire(origin, dir, origin + dir * 0.5), "reload: cannot fire while reloading")
	await _sim(1.5)
	_check(not w.is_reloading(), "reload: finished after the reload time")
	_check(w.mag_ammo == 12, "reload: magazine refilled (%d)" % w.mag_ammo)
	_check(w.reserve_ammo == 93, "reload: reserve spent (%d)" % w.reserve_ammo)
	_check(_ammo_events >= 1, "reload: ammo_changed emitted")
	w.add_ammo(1000)
	_check(w.reserve_ammo == 384, "reload: add_ammo caps at 4x reserve (%d)" % w.reserve_ammo)
	w.mag_ammo = 0
	_check(not w.try_fire(origin, dir, origin + dir * 0.5), "reload: empty magazine refuses the shot")
	_check(w.is_reloading(), "reload: empty magazine starts a reload")
	var fists = WeaponScript.create("fists")
	add_child(fists)
	fists.start_reload()
	_check(not fists.is_reloading() and fists.mag_size == 0, "reload: fists never reload")
	fists.queue_free()
	w.queue_free()


func _test_range() -> void:
	var w = WeaponScript.create("rifle")
	add_child(w)
	w.set_owner_node(null)
	w.aiming = true
	var close_origin := Vector3(0.0, 1.4, -10.6)
	var close_point: Vector3 = (_target as Node3D).global_position + Vector3(0.0, 0.1, 0.0)
	var close_dir := (close_point - close_origin).normalized()
	var before: float = float(_target.damage_taken)
	_check(w.try_fire(close_origin, close_dir, close_origin + close_dir * 0.5), "range: close shot fired")
	await _sim(0.05)
	var close_damage: float = float(_target.damage_taken) - before
	await _sim(0.3)
	var far_origin := Vector3(0.0, 6.0, 0.0)
	var far_point: Vector3 = (_far as Node3D).global_position
	var far_dir := (far_point - far_origin).normalized()
	var far_before: float = float(_far.damage_taken)
	_check(w.try_fire(far_origin, far_dir, far_origin + far_dir * 0.5), "range: long shot fired")
	await _sim(0.1)
	var far_damage: float = float(_far.damage_taken) - far_before
	var expect_close: float = 34.0 * lerp(1.0, 0.6, close_origin.distance_to(close_point) / 300.0)
	var expect_far: float = 34.0 * lerp(1.0, 0.6, 200.0 / 300.0)
	print("     range close=%.2f (expect %.2f) far=%.2f (expect %.2f)" % [close_damage, expect_close, far_damage, expect_far])
	_check(close_damage > 0.0 and far_damage > 0.0, "range: both shots land")
	_check(absf(close_damage - expect_close) < expect_close * 0.06, "range: close damage matches the falloff curve")
	_check(absf(far_damage - expect_far) < expect_far * 0.06, "range: long damage matches the falloff curve")
	_check(close_damage > far_damage, "range: damage falls off with distance")
	w.queue_free()


func _test_water() -> void:
	var w = WeaponScript.create("pistol")
	add_child(w)
	w.set_owner_node(null)
	var origin := Vector3(0.0, 1.6, 300.0)
	var sea_point := Vector3(0.0, -1.0, 260.0)
	var dir := (sea_point - origin).normalized()
	var before: float = float(_target.damage_taken)
	var hits_before: int = int(_target.hits) + int(_far.hits)
	_check(w.try_fire(origin, dir, origin + dir * 0.5), "water: shot fired across open water")
	await _sim(0.1)
	_check(float(_target.damage_taken) == before and int(_target.hits) + int(_far.hits) == hits_before,
		"water: no damage over open water")
	w.queue_free()


func _test_rocket() -> void:
	var w = WeaponScript.create("rpg")
	add_child(w)
	w.set_owner_node(null)
	_check(w.kind == "rocket" and w.blast_radius == 9.0, "rpg: rocket with a 9 m blast")
	_check(w.mag_size == 1 and w.reserve_ammo == 8, "rpg: one loaded, eight spare")
	var origin := Vector3(0.0, 2.0, -4.0)
	var aim := Vector3(0.0, 0.05, -9.0)
	var dir := (aim - origin).normalized()
	var muzzle := Vector3(0.0, 2.1, -3.6)
	var before: float = float(_target.explosion_damage)
	var shakes := _shake_count
	_check(w.try_fire(origin, dir, muzzle), "rpg: rocket launched")
	_check(not w.try_fire(origin, dir, muzzle), "rpg: fire rate gate")
	_check(w.mag_ammo == 0, "rpg: tube empty after firing")
	_check(get_tree().get_nodes_in_group("projectiles").size() == 1, "rpg: projectile spawned")
	await _sim(1.5)
	_check(get_tree().get_nodes_in_group("projectiles").is_empty(), "rpg: projectile detonated")
	var gained: float = float(_target.explosion_damage) - before
	_check(gained > 20.0, "rpg: explosion damaged the target (%.1f)" % gained)
	_check(int(_target.kinds.get("explosion", 0)) >= 1, "rpg: damage kind is explosion")
	_check(_shake_count > shakes, "rpg: explosion shakes the camera")
	await _sim(0.3)
	_check(not w.try_fire(origin, dir, muzzle), "rpg: empty tube refuses the shot")
	_check(w.is_reloading(), "rpg: empty tube starts a reload")
	w.queue_free()


# ------------------------------------------------------------------------------ fx

func _test_fx() -> void:
	_check(Fx.get_child_count() >= 1, "fx: root node built")
	var root: Node = Fx.get_child(0)
	_check(root.get_child_count() >= 150, "fx: pools preallocated (%d nodes)" % root.get_child_count())
	var pos := Vector3(0.0, 1.0, 0.0)
	for kind: String in ["concrete", "metal", "wood", "dirt", "sand", "glass", "flesh", "water", "unknown"]:
		Fx.impact(kind, pos, Vector3.UP)
	Fx.tracer(Vector3(0.0, 1.5, 2.0), Vector3(0.0, 1.0, -6.0))
	Fx.muzzle_flash(Vector3(0.0, 1.5, 0.0), Vector3.FORWARD, false)
	Fx.muzzle_flash(Vector3(0.0, 1.5, 0.0), Vector3.FORWARD, true)
	Fx.blood(pos, Vector3.FORWARD)
	Fx.water_splash(Vector3(0.0, 0.0, -40.0), 1.5)
	Fx.glass_shatter(pos, 1.2)
	Fx.sparks(pos, Vector3.UP, 24)
	Fx.impact("concrete", pos + Vector3(0.0, 0.2, 0.0), Vector3.UP)
	var shakes := _shake_count
	Fx.shake(0.6, pos)
	_check(_shake_count == shakes + 1, "fx: shake emits Game.camera_shake")
	var fire_node: Node3D = Fx.fire(self, Vector3(0.0, 0.2, -6.0), 0.3, 1.0)
	var smoke_node: Node3D = Fx.smoke_column(self, Vector3(0.0, 0.2, -6.0), 0.3, 1.2)
	_check(fire_node != null and fire_node is Node3D, "fx: fire returns a Node3D")
	_check(smoke_node != null and smoke_node is Node3D, "fx: smoke_column returns a Node3D")
	await _sim(0.4)
	Fx.explosion(Vector3(0.0, 0.5, 12.0), 6.0, 120.0, null)
	Fx.explosion(Vector3(0.0, 0.5, 16.0), 10.0, 200.0, null)
	await _sim(4.2)
	_check(not is_instance_valid(fire_node), "fx: fire freed itself after its duration")
	_check(not is_instance_valid(smoke_node), "fx: smoke_column freed itself after its duration")


# ------------------------------------------------------------------------- helpers

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if ok:
		print("  ok   ", label)
	else:
		_fails.append(label)
		printerr("  FAIL ", label)


func _sim(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		t += _dt
		await get_tree().physics_frame


func _on_shake(_strength: float, _world_pos: Vector3) -> void:
	_shake_count += 1


func _on_reload_started(_weapon) -> void:
	_reload_events += 1


func _on_ammo_changed(_weapon) -> void:
	_ammo_events += 1


func _finish() -> void:
	_check(_shake_count > 0, "fx: camera_shake seen at least once")
	print("     frames used: ", Engine.get_process_frames())
	var ok := _fails.is_empty()
	if ok:
		print("WEAPONS TEST OK (%d checks)" % _checks)
	else:
		printerr("WEAPONS TEST FAILED: %d of %d checks" % [_fails.size(), _checks])
		for f: String in _fails:
			printerr("  - ", f)
	_silence()
	await get_tree().create_timer(0.25, true, false, true).timeout
	get_tree().quit(0 if ok else 1)


func _silence() -> void:
	AudioServer.set_bus_mute(0, true)
	for c in Sfx.get_children():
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
