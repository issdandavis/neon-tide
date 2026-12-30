extends RefCounted
## Pooled additive quads: muzzle-flash pops (billboard) and expanding shock rings (flat).

const FxMat := preload("res://scripts/fx/fx_mat.gd")

var _items: Array[MeshInstance3D] = []
var _mats: Array[StandardMaterial3D] = []
var _life: Array[float] = []
var _max_life: Array[float] = []
var _start: Array[float] = []
var _grow: Array[float] = []
var _color: Array[Color] = []
var _next := 0


func fill(parent: Node, count: int, tex_name: String, billboard: bool, mesh: Mesh = null) -> void:
	var m0 := mesh
	if m0 == null:
		m0 = FxMat.quad_mesh()
	for i in count:
		var mi := MeshInstance3D.new()
		mi.name = "Quad%d" % i
		mi.mesh = m0
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var m := FxMat.quad_material(tex_name, true, billboard)
		mi.material_override = m
		mi.visible = false
		parent.add_child(mi)
		_items.append(mi)
		_mats.append(m)
		_life.append(0.0)
		_max_life.append(1.0)
		_start.append(1.0)
		_grow.append(0.0)
		_color.append(Color(1.0, 0.85, 0.5, 1.0))


## Pop a quad at `pos` with the given basis, growing from `size` to `size * (1 + grow)`.
func pop(pos: Vector3, basis: Basis, size: float, color: Color, life: float, grow: float = 0.0) -> void:
	if _items.is_empty():
		return
	var i := _next
	_next = (_next + 1) % _items.size()
	var mi := _items[i]
	mi.global_transform = Transform3D(basis.scaled(Vector3(size, size, size)), pos)
	mi.visible = true
	var c := color
	_mats[i].albedo_color = c
	_color[i] = c
	_start[i] = size
	_grow[i] = grow
	_life[i] = life
	_max_life[i] = maxf(life, 0.001)


func update(delta: float) -> void:
	for i in _items.size():
		if _life[i] <= 0.0:
			continue
		_life[i] -= delta
		if _life[i] <= 0.0:
			_life[i] = 0.0
			_items[i].visible = false
			continue
		var t := 1.0 - _life[i] / _max_life[i]
		var s := _start[i] * (1.0 + _grow[i] * t)
		_items[i].scale = Vector3(s, s, s)
		var c := _color[i]
		c.a = _color[i].a * (1.0 - t)
		_mats[i].albedo_color = c
