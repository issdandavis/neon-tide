extends RefCounted
## One pooled one-shot particle emitter. `fire()` re-positions and restarts it so no
## node is ever allocated per shot.

const FxMat := preload("res://scripts/fx/fx_mat.gd")

var node: GPUParticles3D
var material: ParticleProcessMaterial


func _init(spec: Dictionary) -> void:
	material = FxMat.particle_material(spec)
	node = GPUParticles3D.new()
	node.name = "Burst_" + str(spec.get("tex", "fx"))
	node.amount = int(spec.get("amount", 16))
	node.lifetime = float(spec.get("life", 0.8))
	node.one_shot = true
	node.explosiveness = float(spec.get("explosiveness", 1.0))
	node.emitting = false
	node.local_coords = false
	node.fixed_fps = 0
	node.visibility_aabb = AABB(Vector3(-24.0, -24.0, -24.0), Vector3(48.0, 48.0, 48.0))
	node.draw_pass_1 = FxMat.quad_mesh()
	node.process_material = material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Emit a burst at `pos`; the node's local +Y is aligned with `basis`'s +Y
## (pass a basis whose Y axis is the surface normal / spray direction).
func fire(pos: Vector3, basis: Basis = Basis(), size_scale: float = 1.0, amount: int = 0) -> void:
	if node == null:
		return
	var s: float = clampf(size_scale, 0.05, 4.0)
	node.global_transform = Transform3D(basis.scaled(Vector3(s, s, s)), pos)
	if amount > 0:
		node.amount = clampi(amount, 1, 200)
	node.restart()
