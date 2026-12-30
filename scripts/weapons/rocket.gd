extends Node3D
## Rocket projectile: accelerates from 55 to 90 m/s, sweeps a ray every physics
## tick and detonates through `Fx.explosion` on the first thing it touches.

const Shot := preload("res://scripts/weapons/hitscan.gd")
const FxMat := preload("res://scripts/fx/fx_mat.gd")

const START_SPEED := 55.0
const MAX_SPEED := 90.0
const ACCEL := 34.0
const LIFE := 6.0
const TURN := 2.6

const TRAIL := {
	"tex": "smoke", "additive": false, "amount": 40, "life": 1.1, "spread": 20.0,
	"vel_min": 0.4, "vel_max": 1.4, "gravity": Vector3(0.0, 0.7, 0.0),
	"scale_min": 0.18, "scale_max": 0.55, "damping": 0.6, "emit_radius": 0.05,
	"life_jitter": 0.3,
	"colors": [Color(0.68, 0.66, 0.63, 0.55), Color(0.42, 0.41, 0.4, 0.35), Color(0.2, 0.2, 0.21, 0.0)],
	"offsets": [0.0, 0.4, 1.0],
}

var direction := Vector3.FORWARD
var target_point := Vector3.ZERO
var owner_node: Node
var blast_radius := 9.0
var blast_damage := 300.0
var speed := START_SPEED
var life := LIFE
var _done := false


func _ready() -> void:
	add_to_group("projectiles")


## Called by Weapon right after the projectile enters the tree.
func setup(start: Vector3, dir: Vector3, aim_point: Vector3, shooter: Node, radius: float, dmg: float) -> void:
	direction = dir.normalized()
	if direction.length_squared() < 0.5:
		direction = Vector3.FORWARD
	target_point = aim_point
	owner_node = shooter
	blast_radius = maxf(radius, 1.0)
	blast_damage = maxf(dmg, 1.0)
	global_position = start
	_orient()
	_build_visual()


func _physics_process(delta: float) -> void:
	if _done:
		return
	life -= delta
	if life <= 0.0:
		_done = true
		queue_free()
		return
	speed = minf(MAX_SPEED, speed + ACCEL * delta)
	var to_target := target_point - global_position
	if to_target.length_squared() > 0.5 and to_target.normalized().dot(direction) > 0.0:
		direction = direction.slerp(to_target.normalized(), clampf(delta * TURN, 0.0, 1.0)).normalized()
	var step := direction * speed * delta
	var space := Shot.space_of(self)
	if space != null:
		var hit := Shot.ray(space, global_position, global_position + step, Shot.hit_mask(), Shot.exclude_for(owner_node))
		if not hit.is_empty():
			_detonate(hit["position"])
			return
	var next := global_position + step
	if next.y < 0.0:
		Fx.water_splash(next, 1.3)
		_done = true
		queue_free()
		return
	global_position = next
	_orient()


func _orient() -> void:
	var up := Vector3.UP
	if absf(direction.dot(Vector3.UP)) > 0.98:
		up = Vector3.RIGHT
	global_transform = Transform3D(Basis.looking_at(-direction, up), global_position)


func _detonate(pos: Vector3) -> void:
	if _done:
		return
	_done = true
	Fx.explosion(pos, blast_radius, blast_damage, owner_node)
	queue_free()


func _build_visual() -> void:
	var body := MeshInstance3D.new()
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.075
	capsule.height = 0.55
	body.mesh = capsule
	body.material_override = FxMat.solid(Color(0.16, 0.17, 0.19), 0.45, 0.6)
	body.rotation = Vector3(PI * 0.5, 0.0, 0.0)
	body.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(body)
	var glow := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(0.5, 0.5)
	glow.mesh = q
	glow.material_override = FxMat.quad_material("flare", true, false)
	glow.position = Vector3(0.0, 0.0, 0.32)
	glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(glow)
	var trail := GPUParticles3D.new()
	trail.amount = int(TRAIL["amount"])
	trail.lifetime = float(TRAIL["life"])
	trail.one_shot = false
	trail.emitting = true
	trail.local_coords = false
	trail.fixed_fps = 0
	trail.visibility_aabb = AABB(Vector3(-8.0, -8.0, -8.0), Vector3(16.0, 16.0, 16.0))
	trail.process_material = FxMat.particle_material(TRAIL)
	trail.draw_pass_1 = FxMat.quad_mesh()
	trail.position = Vector3(0.0, 0.0, 0.28)
	trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(trail)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.7, 0.34)
	light.light_energy = 1.5
	light.omni_range = 7.0
	light.shadow_enabled = false
	light.position = Vector3(0.0, 0.0, 0.3)
	add_child(light)
