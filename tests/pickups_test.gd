extends Node3D
## Headless test for the pickup system.
##   timeout 280 godot --headless --path . res://tests/pickups_test.tscn --quit-after 20000
## The city is built by the instanced main scene ($World); gameplay is off there, so the test
## creates a real player and a pickup manager on open ground and walks the player around.

const PickupsScript := preload("res://scripts/pickups/pickups.gd")

const AREA := Vector3(-1150.0, 3.0, 800.0)     ## hills / airport flat, west of the city
const CASH_SPOT := 50

## Stand-in for the real HUD: records the blips and the notifications the manager sends.
class FakeHud extends Node:
	var blips: Array = []
	var notes: Array = []

	func add_blip(node: Node3D, kind: String) -> void:
		for b: Array in blips:
			if b[0] == node:
				b[1] = kind
				return
		blips.append([node, kind])

	func remove_blip(node: Node3D) -> void:
		for i in range(blips.size() - 1, -1, -1):
			if blips[i][0] == node:
				blips.remove_at(i)

	func notify(text: String, kind := "info") -> void:
		notes.append([text, kind])

	func hint(_text: String, _duration := 2.5) -> void:
		pass

	func is_menu_open() -> bool:
		return false

	func blip_kind(node: Node3D) -> String:
		for b: Array in blips:
			if b[0] == node:
				return String(b[1])
		return ""

	func last_note() -> Array:
		if notes.is_empty():
			return []
		return notes[notes.size() - 1]

var _pickups: Variant
var _player: Player
var _hud: FakeHud
var _checks := 0
var _fails := 0
var _events: Array = []
var _rng := Util.make_rng(20260214)


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print("PICKUPS TEST start")
	_run()


func _run() -> void:
	_check(Game.main != null, "world: main scene is built")
	_check(Game.player == null, "world: no player before the test makes one")
	var ground := _find_ground()
	var gy := _ground_at(ground.x, ground.z)
	_check(not is_nan(gy), "world: open ground at (%.0f, %.0f) y = %.2f" % [ground.x, ground.z, gy])
	if is_nan(gy):
		_finish()
		return

	_player = Player.new()
	_player.name = "Player"
	_player.configure(CharLook.random(_rng))
	add_child(_player)
	_player.teleport(Vector3(ground.x, gy + 0.2, ground.z), 0.0)
	await _frames(8)
	_check(Game.player == _player, "player: Game.player is set by the real player")
	_check(_player.current_vehicle == null, "player: starts on foot")

	_hud = FakeHud.new()
	_hud.name = "FakeHud"
	add_child(_hud)
	Game.hud = _hud

	_pickups = PickupsScript.new()
	_pickups.name = "Pickups"
	add_child(_pickups)
	_pickups.setup(Game.main)
	_pickups.connect(&"collected", _on_collected)
	_check(_pickups.active_count() == 0, "manager: starts empty")

	await _test_look()
	await _test_cull()
	await _test_cash()
	await _test_health()
	await _test_armor()
	await _test_weapon()
	await _test_respawn()
	await _test_drops()
	await _test_vehicle()
	await _test_many()
	_finish()


# ------------------------------------------------------------------------ look / cull

func _test_look() -> void:
	var spot := _ground_point(_player.global_position + Vector3(0.0, 0.0, -40.0))
	var nodes := {}
	for kind: String in ["cash", "health", "armor", "ammo", "weapon"]:
		var id := "cash"
		if kind == "weapon" or kind == "ammo":
			id = "pistol"
		nodes[kind] = _pickups.add_spot(kind, id, spot, 0.0)
	await _frames(3)
	var glow_ok := true
	var mesh_ok := true
	for kind: String in nodes:
		var node: Node3D = nodes[kind]
		var glow := node.find_child("Glow", true, false) as MeshInstance3D
		var spin := node.find_child("Spin", true, false) as Node3D
		if glow == null or spin == null or not (glow.mesh is QuadMesh):
			glow_ok = false
			continue
		var quad := glow.mesh as QuadMesh
		var mat := glow.material_override as StandardMaterial3D
		if absf(quad.size.x - 1.4) > 0.01 or mat == null:
			glow_ok = false
			continue
		if mat.billboard_mode != BaseMaterial3D.BILLBOARD_ENABLED:
			glow_ok = false
		if mat.blend_mode != BaseMaterial3D.BLEND_MODE_ADD:
			glow_ok = false
		if absf(mat.albedo_color.a - 0.5) > 0.01:
			glow_ok = false
		if mat.albedo_texture == null:
			glow_ok = false
		var parts := 0
		for c in spin.get_children():
			if c is MeshInstance3D:
				parts += 1
		if kind == "weapon":
			if node.find_child("Model", true, false) == null:
				mesh_ok = false
		elif parts < 2:
			mesh_ok = false
	_check(glow_ok, "look: every kind has a 1.4 m additive glow quad, alpha 0.5")
	_check(mesh_ok, "look: every kind is built from primitives, the weapon from make_weapon_model")
	var weapon_node: Node3D = nodes["weapon"]
	var model := weapon_node.find_child("Model", true, false) as Node3D
	_check(model != null and model.get_child_count() > 0, "look: the weapon model is a real node")
	if model != null:
		var box := _bounds_of(model)
		var longest := maxf(box.size.x, maxf(box.size.y, box.size.z))
		_check(absf(longest - 0.85) < 0.05, "look: the weapon model is scaled to %.2f m" % longest)
	var summary := ""
	for kind: String in nodes:
		summary += "%s:%s " % [kind, _hud.blip_kind(nodes[kind])]
	_check(_hud.blip_kind(nodes["weapon"]) == "pickup" and _hud.blip_kind(nodes["ammo"]) == "pickup",
			"blips: weapons and ammo are amber pickups (%s)" % summary.strip_edges())
	_check(_hud.blip_kind(nodes["health"]) == "shop" and _hud.blip_kind(nodes["armor"]) == "shop",
			"blips: health and armour are shop blips")
	for kind: String in nodes:
		_pickups.remove_spot(nodes[kind])
	await _frames(3)
	_check(_hud.blips.is_empty(), "blips: remove_spot drops the blip (%d left)" % _hud.blips.size())
	_check(_pickups.active_count() == 0, "look: the five probe spots are gone")


func _test_cull() -> void:
	var base := _player.global_position
	var near: Node3D = _pickups.add_spot("cash", "cash", _ground_point(base + Vector3(0.0, 0.0, -100.0)), 0.0)
	var far: Node3D = _pickups.add_spot("cash", "cash", _ground_point(base + Vector3(0.0, 0.0, -200.0)), 0.0)
	var distant: Node3D = _pickups.add_spot("cash", "cash", _ground_point(base + Vector3(0.0, 0.0, -320.0)), 0.0)
	await _frames(4)
	_check(near.visible, "cull: a pickup 100 m away is drawn")
	_check(not far.visible, "cull: a pickup 200 m away is hidden")
	_check(not distant.visible, "cull: a pickup 320 m away is hidden")
	var near_spin := near.find_child("Spin", true, false) as Node3D
	var distant_spin := distant.find_child("Spin", true, false) as Node3D
	_check(absf(near_spin.rotation.y) > 0.0001, "cull: a spot 100 m away spins")
	_check(absf(distant_spin.rotation.y) < 0.0001, "cull: a spot 320 m away is not simulated")
	for n: Node3D in [near, far, distant]:
		_pickups.remove_spot(n)
	await _frames(2)
	_check(_pickups.active_count() == 0, "cull: the probe spots are gone")


# --------------------------------------------------------------------------- checks

func _test_cash() -> void:
	var pos := _player.global_position
	var money0 := Game.money
	var spot: Variant = _pickups.add_spot("cash", "cash", pos, 0.0)
	_check(spot is Node3D, "cash: add_spot returns the spot node")
	await _frames(4)
	var ev := _last_event()
	_check(String(ev.get("kind", "")) == "cash", "cash: collected(kind = cash) fired")
	_check(int(ev.get("amount", 0)) == CASH_SPOT, "cash: collected reports the amount ($%d)" % int(ev.get("amount", 0)))
	_check(Game.money == money0 + CASH_SPOT, "cash: money %d -> %d" % [money0, Game.money])
	_check(_pickups.active_count() == 0, "cash: the spot is no longer active")
	var note := _hud.last_note()
	_check(String(note[0]) == "+$%d" % CASH_SPOT and String(note[1]) == "money",
			"cash: notified \"%s\" as %s" % [String(note[0]), String(note[1])])
	_check(_hud.blip_kind(spot) == "", "cash: taking the spot drops its blip")


func _test_health() -> void:
	_player.health = _player.max_health
	var pos := _player.global_position
	_pickups.add_spot("health", "health", pos, 0.0)
	await _frames(4)
	_check(is_equal_approx(_player.health, _player.max_health),
			"health: skipped at full health (%.0f)" % _player.health)
	_check(_pickups.active_count() == 1, "health: the spot is still there")
	_player.health = 20.0
	await _frames(4)
	_check(absf(_player.health - 70.0) < 0.01, "health: 20 -> %.0f after the pick up" % _player.health)


func _test_armor() -> void:
	_player.armor = 0.0
	var pos := _player.global_position
	_pickups.add_spot("armor", "armor", pos, 0.0)
	await _frames(4)
	_check(absf(_player.armor - 100.0) < 0.01, "armor: %.0f after the pick up" % _player.armor)


func _test_weapon() -> void:
	var pos := _player.global_position
	_check(not _player.has_weapon("rifle"), "weapon: the player has no rifle")
	_pickups.add_spot("weapon", "rifle", pos, 0.0)
	await _frames(4)
	_check(_player.has_weapon("rifle"), "weapon: the rifle spot gives the rifle")
	var note := _hud.last_note()
	_check(String(note[0]) == "Picked up the Rifle", "weapon: notified \"%s\"" % String(note[0]))
	var idx := Player.WEAPON_IDS.find("rifle")
	var w: Weapon = _player.weapons[idx]
	var reserve0 := w.reserve_ammo
	_pickups.add_spot("weapon", "rifle", pos, 0.0)
	await _frames(4)
	_check(w.reserve_ammo > reserve0, "weapon: the second spot only adds ammo (%d -> %d)" % [reserve0, w.reserve_ammo])
	_check(String(_hud.last_note()[0]) == "+ ammo", "weapon: notified \"+ ammo\" for the ammo")
	var reserve1 := w.reserve_ammo
	_pickups.add_spot("ammo", "rifle", pos, 0.0)
	await _frames(4)
	_check(w.reserve_ammo == reserve1 + w.mag_size * 2,
			"ammo: the ammo spot adds two magazines (%d -> %d)" % [reserve1, w.reserve_ammo])


func _test_respawn() -> void:
	var base := _player.global_position
	var there := _ground_point(base + Vector3(4.0, 0.0, 0.0))
	var node: Variant = _pickups.add_spot("cash", "cash", there, 2.0)
	await _frames(3)
	_check(_pickups.active_count() == 1, "respawn: the spot starts available")
	await _stand(there)
	await _frames(4)
	_check(_pickups.active_count() == 0, "respawn: collected the first time and now waiting")
	var span: Node3D = node as Node3D
	await _wait(0.6)
	_check(not span.visible, "respawn: the node is hidden while it waits")
	await _stand(base + Vector3(9.0, 0.0, 0.0))
	await _wait(2.6)
	_check(span.visible, "respawn: visible again 2 s after being taken")
	_check(_pickups.active_count() == 1, "respawn: the spot counts as active again")
	var money1 := Game.money
	await _stand(there)
	await _frames(4)
	_check(Game.money == money1 + CASH_SPOT, "respawn: collected a second time (%d -> %d)" % [money1, Game.money])


func _test_drops() -> void:
	var base := _player.global_position
	var blips0: int = _hud.blips.size()
	var from := base + Vector3(3.0, 0.6, 0.0)
	_pickups.drop("cash", "cash", from, 25, 30.0)
	var dn: Node3D = _pickups.find_child("Drop*", true, false) as Node3D
	_check(dn != null, "drop: a drop node exists")
	if dn == null:
		return
	await _frames(2)
	_check(_hud.blips.size() == blips0, "drop: no minimap blip for drops")
	await _wait(0.9)
	var gy := _ground_at(dn.global_position.x, dn.global_position.z)
	_check(absf(dn.global_position.y - gy) <= 0.3,
			"drop: landed on the ground (y %.2f, ground %.2f)" % [dn.global_position.y, gy])
	var money0 := Game.money
	await _stand(dn.global_position)
	await _frames(4)
	_check(Game.money == money0 + 25, "drop: collected when the player walks over it (%d -> %d)" % [money0, Game.money])
	await _wait(0.6)
	_check(not is_instance_valid(dn), "drop: the collected drop is freed after the vanish")

	var alive0: int = _pickups.active_count()
	var short_pos := _ground_point(base + Vector3(-30.0, 0.0, 0.0)) + Vector3(0.0, 0.6, 0.0)
	_pickups.drop("cash", "cash", short_pos, 10, 1.0)
	var dn2: Node3D = _pickups.find_child("Drop*", true, false) as Node3D
	_check(dn2 != null, "drop: the short-lived drop node exists")
	await _frames(2)
	_check(_pickups.active_count() == alive0 + 1, "drop: the short-lived drop is active")
	await _wait(1.6)
	await _frames(2)
	_check(dn2 == null or not is_instance_valid(dn2), "drop: the 1 s drop is gone after 1.6 s")


func _test_vehicle() -> void:
	var pos := _player.global_position
	var gy := _ground_at(pos.x, pos.z)
	var v := Vehicle.create("sedan")
	v.name = "TestCar"
	add_child(v)
	v.global_transform = Transform3D(Util.yaw_basis(0.0), Vector3(pos.x, gy + 0.75, pos.z))
	await _frames(6)
	_player.enter_vehicle(v)
	await _frames(6)
	_check(_player.current_vehicle == v, "vehicle: the player is driving the sedan")
	var before: int = _pickups.active_count()
	var money0 := Game.money
	_pickups.add_spot("cash", "cash", _player.global_position, 0.0)
	await _frames(10)
	_check(Game.money == money0, "vehicle: nothing is collected while seated (%d)" % Game.money)
	_check(_pickups.active_count() == before + 1, "vehicle: the cash spot is still waiting")
	_player.exit_vehicle()
	await _frames(8)
	_check(_player.current_vehicle == null, "vehicle: the player is back on foot")


func _test_many() -> void:
	await _stand(_player.global_position)
	var base := _player.global_position
	for i in 60:
		var a := TAU * float(i) / 60.0
		var x := base.x + cos(a) * 30.0
		var z := base.z + sin(a) * 30.0
		var y := _ground_at(x, z)
		if is_nan(y):
			y = base.y
		_pickups.add_spot("ammo", "pistol", Vector3(x, y, z), 0.0)
	await _frames(4)
	var n: int = _pickups.active_count()
	_check(n >= 60, "many: %d active pickups" % n)
	var t0 := Time.get_ticks_usec()
	for k in 120:
		_pickups.update(1.0 / 60.0)
	var per := float(Time.get_ticks_usec() - t0) / 120.0 / 1000.0
	print("pickups: %d active, manager %.3f ms per frame with 60 spots" % [n, per])
	_check(per < 4.0, "many: the manager costs %.3f ms per frame" % per)


# --------------------------------------------------------------------------- world

## A flat, open patch near AREA: the ground ray must agree with the height field, so the
## player is on the terrain and not on a roof or a road deck.
func _find_ground() -> Vector3:
	var layout: Variant = Game.main.get("layout")
	for i in 40:
		var a := float(i) * 2.3999632
		var r := 5.0 * sqrt(float(i))
		var x := AREA.x + cos(a) * r
		var z := AREA.z + sin(a) * r
		var y := _ground_at(x, z)
		if is_nan(y):
			continue
		if layout != null:
			var h := float(layout.height_at(x, z))
			if absf(y - h) > 0.4:
				continue
		return Vector3(x, y, z)
	return AREA


func _ground_at(x: float, z: float) -> float:
	var space := get_world_3d().direct_space_state
	if space == null:
		return NAN
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, 400.0, z), Vector3(x, -80.0, z), Game.LAYER_WORLD)
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return NAN
	var p: Vector3 = hit["position"]
	return p.y


## Put the player on their feet at `pos` (its y is re-derived from the ground).
func _stand(pos: Vector3) -> void:
	var gy := _ground_at(pos.x, pos.z)
	if is_nan(gy):
		gy = pos.y
	_player.teleport(Vector3(pos.x, gy + 0.2, pos.z), _player.facing)
	await _frames(3)


## `pos` moved onto the ground.
func _ground_point(pos: Vector3) -> Vector3:
	var gy := _ground_at(pos.x, pos.z)
	if is_nan(gy):
		return pos
	return Vector3(pos.x, gy, pos.z)


## Bounds of every mesh under `root`, in `root` space, scaled by its global scale (so the
## spin of a pickup does not foreshorten the measurement).
func _bounds_of(root: Node3D) -> AABB:
	var out := AABB()
	var first := true
	var stack: Array = [[root, Transform3D.IDENTITY]]
	while not stack.is_empty():
		var pair: Array = stack.pop_back()
		var n := pair[0] as Node
		var xf: Transform3D = pair[1]
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			if mi.mesh != null:
				var b: AABB = xf * mi.get_aabb()
				if first:
					out = b
					first = false
				else:
					out = out.merge(b)
		for c in n.get_children():
			var c3 := c as Node3D
			var child_xf := xf
			if c3 != null:
				child_xf = xf * c3.transform
			stack.append([c, child_xf])
	var scale := root.global_transform.basis.get_scale()
	return AABB(out.position * scale, out.size * scale)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _wait(sec: float) -> void:
	await get_tree().create_timer(sec).timeout


# --------------------------------------------------------------------------- report

func _on_collected(kind: String, id: String, amount: int) -> void:
	_events.append({"kind": kind, "id": id, "amount": amount})


func _last_event() -> Dictionary:
	if _events.is_empty():
		return {}
	return _events[_events.size() - 1]


func _check(ok: bool, label: String) -> void:
	_checks += 1
	var tag := "PASS  "
	if not ok:
		_fails += 1
		tag = "FAIL  "
	print(tag + label)


func _finish() -> void:
	if _fails == 0:
		print("PICKUPS TEST OK (%d checks)" % _checks)
		get_tree().quit(0)
	else:
		print("PICKUPS TEST FAILED: %d of %d checks" % [_fails, _checks])
		get_tree().quit(1)
