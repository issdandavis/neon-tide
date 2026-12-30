extends RefCounted
## Pool of stretched additive boxes used as bullet tracers with a short fade.

const FxMat := preload("res://scripts/fx/fx_mat.gd")
const LIFE := 0.07

var _items: Array[MeshInstance3D] = []
var _mats: Array[StandardMaterial3D] = []
var _life: Array[float] = []
var _next := 0


func fill(parent: Node, count: int) -> void:
	var mesh := FxMat.box_mesh()
	for i in count:
		var mi := MeshInstance3D.new()
		mi.name = "Tracer%d" % i
		mi.mesh = mesh
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.albedo_color = Color(1.0, 0.86, 0.62, 1.0)
		m.disable_receive_shadows = true
		m.disable_ambient_light = true
		m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		mi.material_override = m
		mi.visible = false
		parent.add_child(mi)
		_items.append(mi)
		_mats.append(m)
		_life.append(0.0)


func add(from: Vector3, to: Vector3, width: float = 0.045) -> void:
	if _items.is_empty():
		return
	var dir := to - from
	var length := dir.length()
	if length < 0.15:
		return
	var z := dir / length
	var ref := Vector3.UP if absf(z.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var x := ref.cross(z).normalized()
	var y := z.cross(x).normalized()
	var i := _next
	_next = (_next + 1) % _items.size()
	var mi := _items[i]
	mi.global_transform = Transform3D(Basis(x, y, z) * Basis.from_scale(Vector3(width, width, length)), (from + to) * 0.5)
	mi.visible = true
	var c := _mats[i].albedo_color
	c.a = 1.0
	_mats[i].albedo_color = c
	_life[i] = LIFE


func update(delta: float) -> void:
	for i in _items.size():
		if _life[i] <= 0.0:
			continue
		_life[i] -= delta
		var t := clampf(_life[i] / LIFE, 0.0, 1.0)
		if t <= 0.0:
			_items[i].visible = false
			continue
		var c := _mats[i].albedo_color
		c.a = t
		_mats[i].albedo_color = c


func active_count() -> int:
	var n := 0
	for i in _life.size():
		if _life[i] > 0.0:
			n += 1
	return n
