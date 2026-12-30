extends RefCounted
## Round-robin group of identical particle bursts so overlapping effects do not
## cut each other short.

const FxBurst := preload("res://scripts/fx/fx_burst.gd")

var _bursts: Array[FxBurst] = []
var _next := 0


func fill(parent: Node, spec: Dictionary, count: int) -> void:
	for i in count:
		var b := FxBurst.new(spec)
		parent.add_child(b.node)
		_bursts.append(b)


func fire(pos: Vector3, basis: Basis = Basis(), size_scale: float = 1.0, amount: int = 0) -> void:
	if _bursts.is_empty():
		return
	var b := _bursts[_next]
	_next = (_next + 1) % _bursts.size()
	b.fire(pos, basis, size_scale, amount)
