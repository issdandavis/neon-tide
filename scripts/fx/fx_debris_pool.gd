extends RefCounted
## Pooled rigid-body chunks thrown by explosions. Idle chunks are frozen, hidden
## and moved off every collision layer so they cost nothing.

const FxMat := preload("res://scripts/fx/fx_mat.gd")
const LIFE := 7.0

var _items: Array[RigidBody3D] = []
var _life: Array[float] = []
var _next := 0


func fill(parent: Node, count: int) -> void:
	var mesh := FxMat.box_mesh()
	var mat := FxMat.solid(Color(0.23, 0.22, 0.21), 0.85, 0.05)
	for i in count:
		var rb := RigidBody3D.new()
		rb.name = "Chunk%d" % i
		rb.mass = 6.0
		rb.freeze = true
		rb.collision_layer = 0
		rb.collision_mask = 0
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = mat
		mi.scale = Vector3(0.34, 0.24, 0.28)
		rb.add_child(mi)
		var cs := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = Vector3(0.34, 0.24, 0.28)
		cs.shape = shape
		rb.add_child(cs)
		rb.visible = false
		parent.add_child(rb)
		_items.append(rb)
		_life.append(0.0)


func burst(pos: Vector3, count: int, rng: RandomNumberGenerator) -> void:
	if _items.is_empty():
		return
	var n: int = min(count, _items.size())
	for k in n:
		var i := _next
		_next = (_next + 1) % _items.size()
		var rb := _items[i]
		var dir := Vector3(rng.randf_range(-1.0, 1.0), rng.randf_range(0.25, 1.0), rng.randf_range(-1.0, 1.0)).normalized()
		rb.freeze = true
		rb.global_position = pos + dir * rng.randf_range(0.2, 0.9)
		rb.rotation = Vector3(rng.randf_range(0.0, TAU), rng.randf_range(0.0, TAU), rng.randf_range(0.0, TAU))
		rb.linear_velocity = Vector3.ZERO
		rb.angular_velocity = Vector3.ZERO
		rb.visible = true
		rb.collision_layer = Game.LAYER_DEBRIS
		rb.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
		rb.freeze = false
		rb.sleeping = false
		var speed := rng.randf_range(7.0, 15.0)
		rb.apply_central_impulse(dir * speed * rb.mass)
		rb.angular_velocity = Vector3(rng.randf_range(-9.0, 9.0), rng.randf_range(-9.0, 9.0), rng.randf_range(-9.0, 9.0))
		_life[i] = LIFE


func update(delta: float) -> void:
	for i in _items.size():
		if _life[i] <= 0.0:
			continue
		_life[i] -= delta
		if _life[i] <= 0.0:
			_life[i] = 0.0
			var rb := _items[i]
			rb.freeze = true
			rb.collision_layer = 0
			rb.collision_mask = 0
			rb.visible = false
