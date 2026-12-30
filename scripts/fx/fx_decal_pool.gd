extends RefCounted
## Ring buffer of projected decals (bullet holes / scorch marks) with a timed fade.

const LIFE := 30.0
const FADE := 3.0

var _items: Array[Decal] = []
var _life: Array[float] = []
var _tint: Array[Color] = []
var _next := 0


func fill(parent: Node, count: int, tex_name: String) -> void:
	var tex := Tex.get_tex(tex_name)
	for i in count:
		var d := Decal.new()
		d.name = "Decal%d" % i
		d.texture_albedo = tex
		d.size = Vector3(0.22, 0.45, 0.22)
		d.albedo_mix = 1.0
		d.upper_fade = 0.12
		d.lower_fade = 0.35
		d.normal_fade = 0.35
		d.distance_fade_enabled = true
		d.distance_fade_begin = 55.0
		d.distance_fade_length = 25.0
		d.cull_mask = 0x0FFFFF & ~(Game.LAYER_TRIGGER | Game.LAYER_PICKUP)
		d.visible = false
		parent.add_child(d)
		_items.append(d)
		_life.append(0.0)
		_tint.append(Color(1.0, 1.0, 1.0, 1.0))


## Project a decal onto a surface. `normal` points out of the surface.
func add(pos: Vector3, normal: Vector3, size: float = 1.0, tint: Color = Color(0.55, 0.52, 0.48, 1.0)) -> void:
	if _items.is_empty():
		return
	var d := _items[_next]
	var idx := _next
	_next = (_next + 1) % _items.size()
	var up := normal.normalized()
	if up.length_squared() < 0.01:
		up = Vector3.UP
	var ref := Vector3.UP if absf(up.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var bx := ref.cross(up).normalized()
	var bz := up.cross(bx).normalized()
	d.global_transform = Transform3D(Basis(bx, up, bz), pos + up * 0.012)
	d.size = Vector3(0.22, 0.45, 0.22) * size
	d.modulate = tint
	d.visible = true
	_life[idx] = LIFE
	_tint[idx] = tint


func update(delta: float) -> void:
	for i in _items.size():
		if _life[i] <= 0.0:
			continue
		_life[i] -= delta
		if _life[i] <= 0.0:
			_items[i].visible = false
			_life[i] = 0.0
			continue
		if _life[i] < FADE:
			var t := _life[i] / FADE
			var c := _tint[i]
			c.a *= t
			_items[i].modulate = c


func active_count() -> int:
	var n := 0
	for i in _life.size():
		if _life[i] > 0.0:
			n += 1
	return n
