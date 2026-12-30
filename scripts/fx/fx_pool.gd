extends RefCounted
## Ring-buffer node pool: `next()` hands back the least recently used item for recycling.

var _items: Array[Node] = []
var _next := 0


## Create `count` nodes through `factory` and add them under `parent`.
func fill(parent: Node, factory: Callable, count: int) -> void:
	for i in count:
		var n: Node = factory.call()
		if n == null:
			continue
		parent.add_child(n)
		_items.append(n)


func next() -> Node:
	if _items.is_empty():
		return null
	var n: Node = _items[_next]
	_next = (_next + 1) % _items.size()
	return n


func count() -> int:
	return _items.size()
