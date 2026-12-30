extends Node
## Effects hub (autoload `Fx`): pooled impacts, tracers, muzzle flashes, blood,
## splashes, explosions, fire and smoke. Nothing is allocated per shot — every
## burst, decal, tracer, light flash and debris chunk lives in a ring pool.

const FxMat := preload("res://scripts/fx/fx_mat.gd")
const BurstGroup := preload("res://scripts/fx/fx_burst_group.gd")
const DecalPool := preload("res://scripts/fx/fx_decal_pool.gd")
const TracerPool := preload("res://scripts/fx/fx_tracer_pool.gd")
const LightPool := preload("res://scripts/fx/fx_light_pool.gd")
const QuadPool := preload("res://scripts/fx/fx_quad_pool.gd")
const DebrisPool := preload("res://scripts/fx/fx_debris_pool.gd")
const Emitter := preload("res://scripts/fx/fx_emitter.gd")

const DECALS := 96
const TRACERS := 32
const LIGHT_FLASHES := 8
const FLASH_QUADS := 8
const RINGS := 6
const DEBRIS := 18

## Particle specs. `colors` drive a gradient ramp, `gravity` is world space.
const SPECS := {
	"dust": {
		"tex": "smoke", "additive": false, "amount": 10, "life": 0.85, "spread": 55.0,
		"vel_min": 1.0, "vel_max": 3.4, "gravity": Vector3(0.0, -2.2, 0.0),
		"scale_min": 0.22, "scale_max": 0.62, "damping": 2.2, "damping_jitter": 1.2,
		"emit_radius": 0.08, "life_jitter": 0.35,
		"colors": [Color(0.86, 0.83, 0.78, 0.6), Color(0.72, 0.69, 0.64, 0.28), Color(0.6, 0.58, 0.55, 0.0)],
		"offsets": [0.0, 0.45, 1.0],
	},
	"sand": {
		"tex": "smoke", "additive": false, "amount": 10, "life": 0.95, "spread": 55.0,
		"vel_min": 0.9, "vel_max": 3.0, "gravity": Vector3(0.0, -2.0, 0.0),
		"scale_min": 0.24, "scale_max": 0.68, "damping": 2.0, "damping_jitter": 1.0,
		"emit_radius": 0.08, "life_jitter": 0.35,
		"colors": [Color(0.86, 0.76, 0.56, 0.62), Color(0.74, 0.64, 0.45, 0.3), Color(0.64, 0.55, 0.38, 0.0)],
		"offsets": [0.0, 0.45, 1.0],
	},
	"wood": {
		"tex": "smoke", "additive": false, "amount": 9, "life": 0.8, "spread": 55.0,
		"vel_min": 1.0, "vel_max": 3.2, "gravity": Vector3(0.0, -2.4, 0.0),
		"scale_min": 0.2, "scale_max": 0.55, "damping": 2.2, "damping_jitter": 1.0,
		"emit_radius": 0.08, "life_jitter": 0.35,
		"colors": [Color(0.62, 0.48, 0.34, 0.6), Color(0.46, 0.35, 0.25, 0.3), Color(0.34, 0.26, 0.19, 0.0)],
		"offsets": [0.0, 0.45, 1.0],
	},
	"chips": {
		"tex": "glow", "additive": false, "amount": 8, "life": 0.75, "spread": 62.0,
		"vel_min": 2.2, "vel_max": 6.0, "gravity": Vector3(0.0, -9.8, 0.0),
		"scale_min": 0.035, "scale_max": 0.08, "damping": 0.0, "emit_radius": 0.06,
		"life_jitter": 0.3, "spin": 6.0,
		"colors": [Color(0.32, 0.3, 0.28, 1.0), Color(0.2, 0.19, 0.18, 0.9), Color(0.12, 0.11, 0.1, 0.0)],
		"offsets": [0.0, 0.7, 1.0],
	},
	"spark": {
		"tex": "flare", "additive": true, "amount": 16, "life": 0.5, "spread": 40.0,
		"vel_min": 5.0, "vel_max": 13.0, "gravity": Vector3(0.0, -11.0, 0.0),
		"scale_min": 0.05, "scale_max": 0.11, "damping": 1.5, "emit_radius": 0.05,
		"life_jitter": 0.4, "explosiveness": 0.95,
		"colors": [Color(1.0, 0.96, 0.8, 1.0), Color(1.0, 0.65, 0.18, 0.9), Color(0.7, 0.16, 0.02, 0.0)],
		"offsets": [0.0, 0.55, 1.0],
	},
	"blood": {
		"tex": "glow", "additive": false, "amount": 14, "life": 0.7, "spread": 55.0,
		"vel_min": 1.8, "vel_max": 5.5, "gravity": Vector3(0.0, -10.0, 0.0),
		"scale_min": 0.05, "scale_max": 0.16, "damping": 1.0, "emit_radius": 0.06,
		"life_jitter": 0.35,
		"colors": [Color(0.55, 0.03, 0.04, 0.95), Color(0.34, 0.02, 0.02, 0.7), Color(0.2, 0.0, 0.0, 0.0)],
		"offsets": [0.0, 0.6, 1.0],
	},
	"glass": {
		"tex": "glow", "additive": false, "amount": 16, "life": 0.9, "spread": 70.0,
		"vel_min": 2.0, "vel_max": 7.0, "gravity": Vector3(0.0, -10.0, 0.0),
		"scale_min": 0.03, "scale_max": 0.1, "damping": 1.0, "emit_radius": 0.08,
		"life_jitter": 0.4, "spin": 8.0,
		"colors": [Color(0.88, 0.96, 1.0, 0.9), Color(0.66, 0.86, 1.0, 0.6), Color(0.6, 0.82, 1.0, 0.0)],
		"offsets": [0.0, 0.6, 1.0],
	},
	"water": {
		"tex": "smoke", "additive": false, "amount": 18, "life": 0.9, "spread": 32.0,
		"vel_min": 3.0, "vel_max": 7.5, "gravity": Vector3(0.0, -11.0, 0.0),
		"scale_min": 0.12, "scale_max": 0.42, "damping": 1.2, "emit_radius": 0.12,
		"life_jitter": 0.3,
		"colors": [Color(0.92, 0.97, 1.0, 0.85), Color(0.76, 0.89, 1.0, 0.5), Color(0.7, 0.86, 1.0, 0.0)],
		"offsets": [0.0, 0.5, 1.0],
	},
	"muzzle": {
		"tex": "muzzle", "additive": true, "amount": 5, "life": 0.16, "spread": 28.0,
		"vel_min": 2.0, "vel_max": 6.0, "gravity": Vector3.ZERO,
		"scale_min": 0.18, "scale_max": 0.42, "damping": 3.0, "emit_radius": 0.04,
		"life_jitter": 0.25, "explosiveness": 1.0,
		"colors": [Color(1.0, 0.95, 0.8, 1.0), Color(1.0, 0.7, 0.25, 0.6), Color(1.0, 0.4, 0.05, 0.0)],
		"offsets": [0.0, 0.5, 1.0],
	},
	"fireball": {
		"tex": "flare", "additive": true, "amount": 26, "life": 0.85, "spread": 180.0,
		"vel_min": 1.5, "vel_max": 7.0, "gravity": Vector3(0.0, 1.5, 0.0),
		"scale_min": 0.9, "scale_max": 2.4, "damping": 1.4, "emit_radius": 0.3,
		"life_jitter": 0.3, "explosiveness": 1.0,
		"colors": [Color(1.0, 1.0, 0.9, 1.0), Color(1.0, 0.75, 0.25, 0.9), Color(0.85, 0.25, 0.03, 0.5), Color(0.15, 0.1, 0.08, 0.0)],
		"offsets": [0.0, 0.3, 0.65, 1.0],
	},
	"smoke": {
		"tex": "smoke", "additive": false, "amount": 22, "life": 3.2, "spread": 30.0,
		"vel_min": 0.8, "vel_max": 3.0, "gravity": Vector3(0.0, 1.1, 0.0),
		"scale_min": 0.9, "scale_max": 2.4, "damping": 0.8, "emit_radius": 0.35,
		"life_jitter": 0.35, "explosiveness": 0.85,
		"colors": [Color(0.3, 0.29, 0.28, 0.7), Color(0.18, 0.17, 0.17, 0.5), Color(0.09, 0.09, 0.1, 0.0)],
		"offsets": [0.0, 0.4, 1.0],
	},
	"ember": {
		"tex": "flare", "additive": true, "amount": 18, "life": 1.1, "spread": 75.0,
		"vel_min": 4.0, "vel_max": 12.0, "gravity": Vector3(0.0, -6.0, 0.0),
		"scale_min": 0.06, "scale_max": 0.14, "damping": 1.0, "emit_radius": 0.2,
		"life_jitter": 0.4,
		"colors": [Color(1.0, 0.8, 0.4, 1.0), Color(1.0, 0.45, 0.1, 0.8), Color(0.6, 0.15, 0.02, 0.0)],
		"offsets": [0.0, 0.6, 1.0],
	},
	"fire_emit": {
		"tex": "flare", "additive": true, "amount": 16, "life": 0.9, "spread": 26.0,
		"vel_min": 1.2, "vel_max": 3.0, "gravity": Vector3(0.0, 2.0, 0.0),
		"scale_min": 0.35, "scale_max": 0.9, "damping": 0.6, "emit_radius": 0.3,
		"life_jitter": 0.3, "explosiveness": 0.0,
		"colors": [Color(1.0, 0.75, 0.3, 0.9), Color(1.0, 0.4, 0.1, 0.6), Color(0.15, 0.05, 0.02, 0.0)],
		"offsets": [0.0, 0.55, 1.0],
	},
	"smoke_emit": {
		"tex": "smoke", "additive": false, "amount": 14, "life": 3.0, "spread": 22.0,
		"vel_min": 0.6, "vel_max": 1.8, "gravity": Vector3(0.0, 0.45, 0.0),
		"scale_min": 0.9, "scale_max": 2.2, "damping": 0.5, "emit_radius": 0.35,
		"life_jitter": 0.3, "explosiveness": 0.0,
		"colors": [Color(0.26, 0.25, 0.24, 0.55), Color(0.14, 0.14, 0.15, 0.35), Color(0.08, 0.08, 0.09, 0.0)],
		"offsets": [0.0, 0.45, 1.0],
	},
}

var _root: Node3D
var _rng := RandomNumberGenerator.new()
var _dust: BurstGroup
var _sand: BurstGroup
var _wood: BurstGroup
var _chips: BurstGroup
var _sparks: BurstGroup
var _blood: BurstGroup
var _glass: BurstGroup
var _water: BurstGroup
var _muzzle: BurstGroup
var _fireball: BurstGroup
var _smoke: BurstGroup
var _ember: BurstGroup
var _decals: DecalPool
var _tracers: TracerPool
var _lights: LightPool
var _flashes: QuadPool
var _rings: QuadPool
var _debris: DebrisPool
var _blast_depth := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_rng.randomize()
	_root = Node3D.new()
	_root.name = "FxRoot"
	_root.top_level = true
	add_child(_root)
	_dust = _burst("dust", 6)
	_sand = _burst("sand", 5)
	_wood = _burst("wood", 4)
	_chips = _burst("chips", 6)
	_sparks = _burst("spark", 8)
	_blood = _burst("blood", 5)
	_glass = _burst("glass", 4)
	_water = _burst("water", 4)
	_muzzle = _burst("muzzle", 6)
	_fireball = _burst("fireball", 4)
	_smoke = _burst("smoke", 4)
	_ember = _burst("ember", 4)
	_decals = DecalPool.new()
	_decals.fill(_root, DECALS, "bullet_hole")
	_tracers = TracerPool.new()
	_tracers.fill(_root, TRACERS)
	_lights = LightPool.new()
	_lights.fill(_root, LIGHT_FLASHES)
	_flashes = QuadPool.new()
	_flashes.fill(_root, FLASH_QUADS, "muzzle", true)
	_rings = QuadPool.new()
	_rings.fill(_root, RINGS, "", false, FxMat.ring_mesh())
	_debris = DebrisPool.new()
	_debris.fill(_root, DEBRIS)


func _process(delta: float) -> void:
	if _root == null:
		return
	_decals.update(delta)
	_tracers.update(delta)
	_lights.update(delta)
	_flashes.update(delta)
	_rings.update(delta)
	_debris.update(delta)


# ------------------------------------------------------------------ public API

## Bullet impact on a surface. `normal` points out of the surface.
## Emitted for every explosion (rockets, exploding vehicles), so the world can react to it.
signal exploded(pos: Vector3, radius: float, source: Node)


func impact(kind: String, pos: Vector3, normal: Vector3) -> void:
	if _root == null:
		return
	var up := normal
	if up.length_squared() < 0.0001:
		up = Vector3.UP
	up = up.normalized()
	var b := _basis_from_y(up)
	match kind:
		"metal":
			_sparks.fire(pos + up * 0.04, b, 1.0)
			_chips.fire(pos + up * 0.02, b, 0.55)
			_lights.flash(pos + up * 0.18, 1.8, 5.0, Color(1.0, 0.72, 0.35), 0.11)
			_decals.add(pos, up, 0.6, Color(0.32, 0.3, 0.29, 1.0))
			_sound("impact_metal", pos, -5.0, 75.0)
			if _rng.randf() < 0.28:
				_sound("ricochet", pos, -9.0, 110.0)
		"glass":
			glass_shatter(pos, 0.9)
			_decals.add(pos, up, 1.6, Color(0.86, 0.92, 0.98, 0.8))
		"flesh":
			blood(pos, up)
			_sound("impact_flesh", pos, -5.0, 45.0)
		"wood":
			_wood.fire(pos + up * 0.04, b, 1.0)
			_chips.fire(pos + up * 0.02, b, 1.0)
			_decals.add(pos, up, 0.9, Color(0.2, 0.15, 0.11, 1.0))
			_sound("impact_concrete", pos, -7.0, 55.0)
		"sand":
			_sand.fire(pos + up * 0.04, b, 1.1)
			_decals.add(pos, up, 1.0, Color(0.55, 0.48, 0.36, 0.7))
			_sound("impact_concrete", pos, -12.0, 40.0)
		"dirt":
			_sand.fire(pos + up * 0.04, b, 1.0)
			_chips.fire(pos + up * 0.02, b, 0.9)
			_decals.add(pos, up, 1.0, Color(0.24, 0.19, 0.14, 1.0))
			_sound("impact_concrete", pos, -9.0, 45.0)
		"water":
			water_splash(pos, 0.8)
		_:
			_dust.fire(pos + up * 0.04, b, 1.0)
			_chips.fire(pos + up * 0.02, b, 1.0)
			_decals.add(pos, up, 1.0, Color(0.4, 0.38, 0.36, 1.0))
			_sound("impact_concrete", pos, -6.0, 65.0)


## Bullet trail from the muzzle to the hit point.
func tracer(from: Vector3, to: Vector3) -> void:
	if _root == null:
		return
	_tracers.add(from, to, 0.045)


func muzzle_flash(pos: Vector3, dir: Vector3, big: bool = false) -> void:
	if _root == null:
		return
	var d := dir
	if d.length_squared() < 0.0001:
		d = Vector3.FORWARD
	d = d.normalized()
	var s := 1.8 if big else 1.0
	_muzzle.fire(pos + d * 0.1, _basis_from_y(d), s)
	_flashes.pop(pos + d * 0.16, Basis(), 0.55 * s, Color(1.0, 0.92, 0.68, 0.95), 0.065, 0.45)
	_lights.flash(pos + d * 0.2, 2.4 * s, 8.0, Color(1.0, 0.86, 0.55), 0.08)


## Blood spray along `dir` (usually the bullet direction).
func blood(pos: Vector3, dir: Vector3) -> void:
	if _root == null:
		return
	var d := dir
	if d.length_squared() < 0.0001:
		d = Vector3.UP
	_blood.fire(pos, _basis_from_y(d.normalized()), 1.0)


func water_splash(pos: Vector3, size: float = 1.0) -> void:
	if _root == null:
		return
	var s := clampf(size, 0.2, 3.0)
	_water.fire(pos, Basis(), s)
	_rings.pop(pos + Vector3.UP * 0.05, Basis(), 0.5 * s, Color(0.85, 0.95, 1.0, 0.8), 0.5, 2.6)
	_lights.flash(pos + Vector3.UP * 0.3, 0.6 * s, 4.0, Color(0.7, 0.88, 1.0), 0.15)
	_sound("splash", pos, -4.0, 60.0)


func glass_shatter(pos: Vector3, size: float = 1.0) -> void:
	if _root == null:
		return
	var s := clampf(size, 0.2, 3.0)
	_glass.fire(pos, Basis(), s)
	_sound("glass_break", pos, -4.0, 70.0)


func sparks(pos: Vector3, dir: Vector3, count: int = 12) -> void:
	if _root == null:
		return
	var d := dir
	if d.length_squared() < 0.0001:
		d = Vector3.UP
	_sparks.fire(pos, _basis_from_y(d.normalized()), 1.0, count)


## Explosion: fireball, smoke, sparks, debris, flash, shock ring, scorch decal,
## shake, sound and radial damage.
func explosion(pos: Vector3, radius: float = 8.0, damage: float = 200.0, source: Node = null) -> void:
	if _root == null:
		return
	var r := maxf(radius, 1.0)
	var s := clampf(r / 8.0, 0.45, 2.4)
	_fireball.fire(pos + Vector3.UP * 0.35 * s, Basis(), s)
	_ember.fire(pos, Basis(), s)
	_sparks.fire(pos, Basis(), s * 1.2)
	_smoke.fire(pos + Vector3.UP * 0.5 * s, Basis(), s * 1.1)
	_emitter("smoke_emit", null, pos + Vector3.UP * 0.5 * s, 2.6, s * 1.3, Color.WHITE, 0.0)
	_rings.pop(pos + Vector3.UP * 0.25, Basis(), r * 0.25, Color(1.0, 0.88, 0.66, 0.85), 0.5, 3.0)
	_lights.flash(pos + Vector3.UP * 0.6, 9.0 * s, r * 3.2, Color(1.0, 0.72, 0.35), 0.55)
	_debris.burst(pos, 6, _rng)
	_scorch(pos, r)
	_sound("explosion_big" if r > 5.0 else "explosion_small", pos, 0.0, 260.0)
	shake(clampf(0.5 + r * 0.07, 0.25, 1.6), pos)
	_blast(pos, r, damage, source)
	exploded.emit(pos, r, source)


## Burning emitter that lives `duration` seconds under `parent`, then frees itself.
func fire(parent: Node3D, local_pos: Vector3, duration: float = 6.0, size: float = 1.0) -> Node3D:
	return _emitter("fire_emit", parent, local_pos, duration, size, Color(1.0, 0.62, 0.25), 1.8)


## Smoke column that lives `duration` seconds under `parent`, then frees itself.
func smoke_column(parent: Node3D, local_pos: Vector3, duration: float = 8.0, size: float = 1.0) -> Node3D:
	return _emitter("smoke_emit", parent, local_pos, duration, size, Color.WHITE, 0.0)


func shake(strength: float, pos: Vector3) -> void:
	Game.camera_shake.emit(strength, pos)


# ---------------------------------------------------------------------- internals

func _burst(spec_name: String, count: int) -> BurstGroup:
	var g := BurstGroup.new()
	var spec: Dictionary = SPECS[spec_name]
	g.fill(_root, spec, count)
	return g


func _emitter(spec_name: String, parent: Node3D, local_pos: Vector3, duration: float, size: float,
		light_color: Color, energy: float) -> Node3D:
	var spec: Dictionary = SPECS[spec_name]
	var host: Node3D = _root
	if parent != null and parent.is_inside_tree():
		host = parent
	var e: Node3D = Emitter.new()
	e.name = "Fx" + spec_name
	host.add_child(e)
	e.position = local_pos
	e.build(spec, maxf(size, 0.1), maxf(duration, 0.05), light_color, energy)
	return e


func _sound(sound_name: String, pos: Vector3, vol_db: float, max_dist: float) -> void:
	Sfx.play(sound_name, pos, vol_db, _rng.randf_range(0.94, 1.07), max_dist)


func _basis_from_y(up: Vector3) -> Basis:
	var y := up.normalized()
	var ref := Vector3.UP if absf(y.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var x := ref.cross(y).normalized()
	var z := x.cross(y).normalized()
	return Basis(x, y, z) * Basis(Vector3.UP, _rng.randf_range(0.0, TAU))


func _space() -> PhysicsDirectSpaceState3D:
	if _root == null or not _root.is_inside_tree():
		return null
	var w := _root.get_world_3d()
	if w == null:
		return null
	return w.direct_space_state


func _scorch(pos: Vector3, radius: float) -> void:
	var space := _space()
	var normal := Vector3.UP
	var centre := pos
	if space != null:
		var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * radius * 0.5, pos - Vector3.UP * (radius + 1.5))
		q.collision_mask = Game.LAYER_WORLD
		q.collide_with_areas = false
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			centre = hit["position"]
			normal = hit["normal"]
	_decals.add(centre, normal, radius * 0.55, Color(0.06, 0.055, 0.05, 0.92))
	for i in 3:
		var off := Vector3(_rng.randf_range(-1.0, 1.0), 0.0, _rng.randf_range(-1.0, 1.0)) * radius * 0.35
		_decals.add(centre + off, normal, radius * 0.3, Color(0.1, 0.09, 0.08, 0.8))


## Radial explosion damage: bodies inside `radius`, damage falls off quadratically.
func _blast(pos: Vector3, radius: float, damage: float, source: Node) -> void:
	if _blast_depth >= 4:
		return
	var space := _space()
	if space == null:
		return
	_blast_depth += 1
	var shape := SphereShape3D.new()
	shape.radius = radius
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), pos)
	q.collision_mask = Game.LAYER_WORLD | Game.LAYER_VEHICLE | Game.LAYER_CHARACTER | Game.LAYER_DEBRIS
	q.collide_with_areas = false
	q.collide_with_bodies = true
	var hits: Array[Dictionary] = space.intersect_shape(q, 48)
	var seen := {}
	var targets: Array[Node] = []
	var bodies: Array[RigidBody3D] = []
	for hit: Dictionary in hits:
		var col: Object = hit.get("collider")
		if col == null:
			continue
		var node := col as Node
		if node == null:
			continue
		if seen.has(node.get_instance_id()):
			continue
		seen[node.get_instance_id()] = true
		var target := _damageable(node)
		if target != null and not targets.has(target):
			targets.append(target)
		var rb := _rigid_body(node)
		if rb != null and not bodies.has(rb):
			bodies.append(rb)
	for target: Node in targets:
		if not is_instance_valid(target):
			continue
		var tp := pos
		if target is Node3D:
			tp = (target as Node3D).global_position
		var d: float = clampf(tp.distance_to(pos), 0.0, radius)
		var f: float = 1.0 - d / radius
		var amount: float = damage * f * f
		if amount <= 0.5:
			continue
		if target.has_method("is_alive") and not bool(target.call("is_alive")):
			continue
		var away := tp - pos
		if away.length_squared() < 0.01:
			away = Vector3.UP
		target.call("apply_damage", amount, source, tp, away.normalized(), "explosion")
	for rb: RigidBody3D in bodies:
		if not is_instance_valid(rb):
			continue
		var push := rb.global_position - pos
		if push.length_squared() < 0.01:
			push = Vector3.UP
		var k: float = clampf(1.0 - push.length() / (radius * 1.6), 0.0, 1.0)
		rb.apply_impulse(push.normalized() * (rb.mass * 13.0 * k))
	_blast_depth -= 1
	for i in 3:
		var dir := Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-0.2, 0.5), _rng.randf_range(-1.0, 1.0)).normalized()
		var ray := PhysicsRayQueryParameters3D.create(pos, pos + dir * radius)
		ray.collision_mask = Game.LAYER_WORLD
		ray.collide_with_areas = false
		var hit2 := space.intersect_ray(ray)
		if hit2.is_empty():
			continue
		var world_node := hit2["collider"] as Node
		var normal: Vector3 = hit2["normal"]
		impact(_surface_kind(world_node), hit2["position"], normal)


func _damageable(node: Node) -> Node:
	var n := node
	for i in 24:
		if n == null:
			return null
		if n.has_method("apply_damage"):
			return n
		n = n.get_parent()
	return null


func _rigid_body(node: Node) -> RigidBody3D:
	var n := node
	for i in 24:
		if n == null:
			return null
		if n is RigidBody3D:
			return n as RigidBody3D
		n = n.get_parent()
	return null


func _surface_kind(node: Node) -> String:
	var n := node
	for i in 4:
		if n == null:
			break
		if n.has_meta("surface"):
			return str(n.get_meta("surface"))
		n = n.get_parent()
	if node == null:
		return "concrete"
	if node.is_in_group("characters") or node.is_in_group("peds") or node.is_in_group("player"):
		return "flesh"
	if node.is_in_group("vehicles") or node.is_in_group("aircraft") or node.is_in_group("boats"):
		return "metal"
	return "concrete"
