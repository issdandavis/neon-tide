extends RefCounted
## Pooled OmniLight3D flashes (muzzle blasts, sparks, explosions).

var _items: Array[OmniLight3D] = []
var _energy: Array[float] = []
var _life: Array[float] = []
var _max_life: Array[float] = []
var _next := 0


func fill(parent: Node, count: int) -> void:
	for i in count:
		var l := OmniLight3D.new()
		l.name = "Flash%d" % i
		l.shadow_enabled = false
		l.light_energy = 0.0
		l.omni_range = 8.0
		l.visible = false
		parent.add_child(l)
		_items.append(l)
		_energy.append(0.0)
		_life.append(0.0)
		_max_life.append(1.0)


func flash(pos: Vector3, energy: float, light_range: float, color: Color, life: float) -> void:
	if _items.is_empty():
		return
	var i := _next
	_next = (_next + 1) % _items.size()
	var l := _items[i]
	l.global_position = pos
	l.light_color = color
	l.omni_range = light_range
	l.light_energy = energy
	l.visible = true
	_energy[i] = energy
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
			_items[i].light_energy = 0.0
			continue
		var t := _life[i] / _max_life[i]
		_items[i].light_energy = _energy[i] * t * t
