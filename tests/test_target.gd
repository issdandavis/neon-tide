extends StaticBody3D
## Damageable test dummy: records every hit, its amount and its kind.

var health := 1000000.0
var max_health := 1000000.0
var hits := 0
var damage_taken := 0.0
var explosion_damage := 0.0
var last_damage := 0.0
var last_kind := ""
var last_source: Node
var last_hit_pos := Vector3.ZERO
var last_hit_normal := Vector3.ZERO
var kinds := {}
var kind_damage := {}


func apply_damage(amount: float, source: Node, hit_pos: Vector3, hit_normal: Vector3, kind: String) -> void:
	if not is_alive():
		return
	hits += 1
	damage_taken += amount
	last_damage = amount
	last_kind = kind
	last_source = source
	last_hit_pos = hit_pos
	last_hit_normal = hit_normal
	kinds[kind] = int(kinds.get(kind, 0)) + 1
	var per_kind: float = float(kind_damage.get(kind, 0.0)) + amount
	kind_damage[kind] = per_kind
	if kind == "explosion":
		explosion_damage += amount
	health = maxf(0.0, health - amount)


func is_alive() -> bool:
	return health > 0.0
