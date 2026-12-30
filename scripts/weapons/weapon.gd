class_name Weapon
extends Node3D
## A weapon: melee probe, hitscan with distance falloff, or rocket launcher.
## Firing, reload and spread bloom are all driven by frame deltas, never wall-clock.

signal fired(weapon)
signal reload_started(weapon)
signal ammo_changed(weapon)

const Shot := preload("res://scripts/weapons/hitscan.gd")
const Rocket := preload("res://scripts/weapons/rocket.gd")
## Self reference: the global class cache is refreshed by the lead agent, so the
## script type is spelled through a preload until then (same class either way).
const WeaponScript := preload("res://scripts/weapons/weapon.gd")

const BLOOM_MAX := 2.5
const BLOOM_PER_SHOT := 0.45
const BLOOM_RECOVER := 3.75      # 1.5 units of bloom per 0.4 s
const WHIZ_RADIUS := 2.0

const DEFS := {
	"fists": {
		"display_name": "Fists", "kind": "melee", "type": "melee", "icon": 0,
		"damage": 22.0, "rate": 2.4, "mag": 0, "reserve": 0, "spread": 0.0, "pellets": 1,
		"range": 1.7, "auto": false, "reload": 0.0,
		"sounds": ["punch_1", "punch_2", "punch_3"], "sound": "punch_1",
		"vol": -5.0, "max_dist": 25.0,
	},
	"pistol": {
		"display_name": "Pistol", "kind": "hitscan", "type": "hitscan", "icon": 1,
		"damage": 26.0, "rate": 5.0, "mag": 12, "reserve": 96, "spread": 0.7, "pellets": 1,
		"range": 120.0, "auto": false, "reload": 1.3,
		"sounds": ["shot_pistol"], "sound": "shot_pistol",
		"vol": -4.0, "max_dist": 80.0,
	},
	"smg": {
		"display_name": "SMG", "kind": "hitscan", "type": "hitscan", "icon": 2,
		"damage": 15.0, "rate": 13.0, "mag": 30, "reserve": 240, "spread": 2.0, "pellets": 1,
		"range": 90.0, "auto": true, "reload": 1.8,
		"sounds": ["shot_smg"], "sound": "shot_smg",
		"vol": -5.0, "max_dist": 70.0,
	},
	"rifle": {
		"display_name": "Rifle", "kind": "hitscan", "type": "hitscan", "icon": 3,
		"damage": 34.0, "rate": 9.0, "mag": 30, "reserve": 180, "spread": 0.9, "pellets": 1,
		"range": 300.0, "auto": true, "reload": 2.1,
		"sounds": ["shot_rifle"], "sound": "shot_rifle",
		"vol": -3.0, "max_dist": 130.0,
	},
	"shotgun": {
		"display_name": "Shotgun", "kind": "hitscan", "type": "hitscan", "icon": 4,
		"damage": 12.0, "rate": 1.25, "mag": 6, "reserve": 36, "spread": 4.5, "pellets": 9,
		"range": 45.0, "auto": false, "reload": 2.6,
		"sounds": ["shot_shotgun"], "sound": "shot_shotgun",
		"vol": -2.0, "max_dist": 110.0,
	},
	"rpg": {
		"display_name": "Launcher", "kind": "rocket", "type": "rocket", "icon": 5,
		"damage": 300.0, "rate": 0.6, "mag": 1, "reserve": 8, "spread": 0.3, "pellets": 1,
		"range": 0.0, "auto": false, "reload": 2.8, "radius": 9.0,
		"sounds": ["rocket_launch"], "sound": "rocket_launch",
		"vol": -1.0, "max_dist": 180.0,
	},
}

var id := ""
var display_name := ""
var icon_id := 0
var mag_ammo := 0
var mag_size := 0
var reserve_ammo := 0
var owner_node: Node
var aiming := false

var kind := "hitscan"
var damage := 10.0
var fire_rate := 5.0
var spread_deg := 1.0
var pellets := 1
var range_m := 100.0
var auto := false
var reload_time := 1.5
var sound := ""
var sound_vol := -4.0
var sound_dist := 80.0
var blast_radius := 9.0
var blast_damage := 300.0

var _cooldown := 0.0
var _reload_left := 0.0
var _reloading := false
var _bloom := 1.0
var _start_reserve := 0
var _sounds: Array[String] = []
var _rng := RandomNumberGenerator.new()
var _model: Node3D
var _muzzle: Node3D


## Build a weapon from DEFS. Unknown ids fall back to the pistol.
static func create(wid: String) -> WeaponScript:
	var w: WeaponScript = WeaponScript.new()
	w.id = wid
	var key := wid
	if not DEFS.has(key):
		key = "pistol"
	w._apply_def(DEFS[key])
	return w


func _ready() -> void:
	_rng.randomize()
	set_physics_process(true)


func _physics_process(delta: float) -> void:
	if _cooldown > 0.0:
		_cooldown = maxf(0.0, _cooldown - delta)
	if _bloom > 1.0:
		_bloom = maxf(1.0, _bloom - BLOOM_RECOVER * delta)
	if _reloading:
		_reload_left -= delta
		if _reload_left <= 0.0:
			_finish_reload()


func _apply_def(d: Dictionary) -> void:
	display_name = str(d["display_name"])
	kind = str(d["kind"])
	icon_id = int(d["icon"])
	damage = float(d["damage"])
	fire_rate = float(d["rate"])
	mag_size = int(d["mag"])
	mag_ammo = mag_size
	_start_reserve = int(d["reserve"])
	reserve_ammo = _start_reserve
	spread_deg = float(d["spread"])
	pellets = int(d["pellets"])
	range_m = float(d["range"])
	auto = bool(d["auto"])
	reload_time = float(d["reload"])
	sound = str(d["sound"])
	sound_vol = float(d["vol"])
	sound_dist = float(d["max_dist"])
	blast_radius = float(d.get("radius", 9.0))
	blast_damage = damage
	_sounds.clear()
	for s: String in d["sounds"]:
		_sounds.append(s)


# ------------------------------------------------------------------ setup / state

func set_owner_node(n: Node) -> void:
	owner_node = n


func set_model(node: Node3D) -> void:
	if node == null:
		return
	if _model != null and is_instance_valid(_model):
		_model.queue_free()
	_model = node
	add_child(node)
	_muzzle = _find_muzzle(node)


func get_muzzle_position() -> Vector3:
	if _muzzle == null or not is_instance_valid(_muzzle):
		_muzzle = _find_muzzle(self)
	if _muzzle != null and is_instance_valid(_muzzle):
		return _muzzle.global_position
	return global_position


func _find_muzzle(n: Node) -> Node3D:
	for c in n.get_children():
		if c is Node3D and str(c.name) == "Muzzle":
			return c as Node3D
		var deeper := _find_muzzle(c)
		if deeper != null:
			return deeper
	return null


func can_fire() -> bool:
	if _cooldown > 0.0 or _reloading:
		return false
	if mag_size <= 0:
		return true
	return mag_ammo > 0


func is_reloading() -> bool:
	return _reloading


func start_reload() -> void:
	if _reloading or mag_size <= 0 or reserve_ammo <= 0 or mag_ammo >= mag_size:
		return
	_reloading = true
	_reload_left = maxf(reload_time, 0.05)
	reload_started.emit(self)


func add_ammo(n: int) -> void:
	if n <= 0 or mag_size <= 0 or _start_reserve <= 0:
		return
	reserve_ammo = mini(reserve_ammo + n, _start_reserve * 4)
	ammo_changed.emit(self)


# -------------------------------------------------------------------------- firing

## Fire one shot along the aim ray. Returns true when a shot actually left the barrel.
func try_fire(aim_origin: Vector3, aim_dir: Vector3, muzzle_pos: Vector3) -> bool:
	if _cooldown > 0.0 or _reloading:
		return false
	if mag_size > 0 and mag_ammo <= 0:
		if reserve_ammo > 0:
			start_reload()
		return false
	var dir := aim_dir.normalized()
	if dir.length_squared() < 0.5:
		dir = -global_transform.basis.z
	_cooldown = 1.0 / maxf(fire_rate, 0.01)
	if mag_size > 0:
		mag_ammo -= 1
	_bloom = minf(BLOOM_MAX, _bloom + BLOOM_PER_SHOT)
	match kind:
		"melee":
			_fire_melee(aim_origin, dir, muzzle_pos)
		"rocket":
			_fire_rocket(aim_origin, dir, muzzle_pos)
		_:
			_fire_hitscan(aim_origin, dir, muzzle_pos)
	ammo_changed.emit(self)
	fired.emit(self)
	return true


func _spread_dir(dir: Vector3) -> Vector3:
	var angle := deg_to_rad(spread_deg) * _bloom
	if aiming:
		angle *= 0.5
	if angle <= 0.0001:
		return dir
	var radius := angle * sqrt(_rng.randf())
	var phi := _rng.randf() * TAU
	var up := Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var right := dir.cross(up).normalized()
	var up2 := right.cross(dir).normalized()
	var offset := right * (cos(phi) * radius) + up2 * (sin(phi) * radius)
	return (dir + offset).normalized()


func _fire_hitscan(aim_origin: Vector3, aim_dir: Vector3, muzzle_pos: Vector3) -> void:
	_play_sound(muzzle_pos)
	Fx.muzzle_flash(muzzle_pos, aim_dir, pellets > 1)
	var space := Shot.space_of(self)
	if space == null:
		return
	var excl := Shot.exclude_for(owner_node)
	var reach := maxf(range_m, 1.0)
	for i in pellets:
		var dir := _spread_dir(aim_dir)
		var end := aim_origin + dir * reach
		var normal := -dir
		var hit_node: Node = null
		var res := Shot.ray(space, aim_origin, end, Shot.hit_mask(), excl)
		if not res.is_empty():
			end = res["position"]
			normal = res["normal"]
			hit_node = res["collider"] as Node
		var water := Shot.water_crossing(aim_origin, end)
		if water >= 0.0:
			var wp := aim_origin.lerp(end, water)
			Fx.water_splash(wp, 0.8)
			Fx.tracer(muzzle_pos, wp)
			_whiz(aim_origin, wp, null)
			continue
		if hit_node != null:
			Fx.impact(Shot.surface_kind(hit_node), end, normal)
			_apply_hit(hit_node, aim_origin, end, normal, "bullet", reach)
		Fx.tracer(muzzle_pos, end)
		_whiz(aim_origin, end, hit_node)


func _fire_melee(aim_origin: Vector3, aim_dir: Vector3, muzzle_pos: Vector3) -> void:
	_play_sound(muzzle_pos)
	var space := Shot.space_of(self)
	if space == null:
		return
	var excl := Shot.exclude_for(owner_node)
	var right := aim_dir.cross(Vector3.UP)
	if right.length_squared() < 0.01:
		right = Vector3.RIGHT
	right = right.normalized()
	var up2 := right.cross(aim_dir).normalized()
	var offsets: Array[Vector3] = [Vector3.ZERO, right * 0.25, -right * 0.25, up2 * 0.25, -up2 * 0.25]
	var struck: Array[Node] = []
	for off: Vector3 in offsets:
		var from := aim_origin + off
		var res := Shot.ray(space, from, from + aim_dir * range_m, Shot.strike_mask(), excl)
		if res.is_empty():
			continue
		var node := res["collider"] as Node
		if node == null:
			continue
		var target := Shot.damageable(node)
		if target == null or struck.has(target):
			continue
		struck.append(target)
		var pos: Vector3 = res["position"]
		var normal: Vector3 = res["normal"]
		var surface := Shot.surface_kind(node)
		Fx.impact("flesh" if surface == "flesh" else "metal", pos, normal)
		if target.has_method("is_alive") and not bool(target.call("is_alive")):
			continue
		target.call("apply_damage", damage, owner_node, pos, normal, "melee")


func _fire_rocket(aim_origin: Vector3, aim_dir: Vector3, muzzle_pos: Vector3) -> void:
	_play_sound(muzzle_pos)
	Fx.muzzle_flash(muzzle_pos, aim_dir, true)
	var target := aim_origin + aim_dir * 200.0
	var space := Shot.space_of(self)
	if space != null:
		var res := Shot.ray(space, aim_origin, target, Shot.hit_mask(), Shot.exclude_for(owner_node))
		if not res.is_empty():
			target = res["position"]
	var r := Rocket.new()
	r.name = "Rocket"
	_projectile_host().add_child(r)
	r.setup(muzzle_pos, aim_dir, target, owner_node, blast_radius, blast_damage)


func _apply_hit(node: Node, aim_origin: Vector3, hit_pos: Vector3, normal: Vector3, kind_name: String, reach: float) -> void:
	var target := Shot.damageable(node)
	if target == null:
		return
	if target.has_method("is_alive") and not bool(target.call("is_alive")):
		return
	var dist := aim_origin.distance_to(hit_pos)
	var falloff: float = lerp(1.0, 0.6, clampf(dist / reach, 0.0, 1.0))
	target.call("apply_damage", damage * falloff, owner_node, hit_pos, normal, kind_name)


func _projectile_host() -> Node:
	var tree := get_tree()
	if tree != null and tree.current_scene != null:
		return tree.current_scene
	if is_inside_tree():
		return tree.root
	return self


func _whiz(from: Vector3, to: Vector3, hit_node: Node) -> void:
	var cam := Game.camera
	if cam == null:
		return
	if hit_node != null and _is_player(hit_node):
		return
	var cp := Geometry3D.get_closest_point_to_segment(cam.global_position, from, to)
	if cp.distance_to(cam.global_position) > WHIZ_RADIUS:
		return
	Sfx.play("whiz", cp, -7.0, _rng.randf_range(0.96, 1.04), 30.0)


func _is_player(node: Node) -> bool:
	if node == null:
		return false
	if Game.player != null and node == Game.player:
		return true
	if node.is_in_group("player"):
		return true
	if owner_node != null and node == owner_node and owner_node.is_in_group("player"):
		return true
	return false


func _play_sound(pos: Vector3) -> void:
	var snd := sound
	if not _sounds.is_empty():
		snd = _sounds[_rng.randi() % _sounds.size()]
	if snd == "":
		return
	Sfx.play(snd, pos, sound_vol, _rng.randf_range(0.96, 1.04), sound_dist)


func _finish_reload() -> void:
	_reloading = false
	_reload_left = 0.0
	var need := mag_size - mag_ammo
	var take: int = mini(need, reserve_ammo)
	mag_ammo += take
	reserve_ammo -= take
	ammo_changed.emit(self)
