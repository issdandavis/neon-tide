extends RefCounted
## Shared ray / hit-resolution helpers for weapons and projectiles.

const MAX_DEPTH := 24


## Everything a bullet can hit: world, vehicles, characters, debris.
static func hit_mask() -> int:
	return Game.LAYER_WORLD | Game.LAYER_VEHICLE | Game.LAYER_CHARACTER | Game.LAYER_DEBRIS


## What fists can hit: characters and vehicles.
static func strike_mask() -> int:
	return Game.LAYER_VEHICLE | Game.LAYER_CHARACTER


static func space_of(node: Node3D) -> PhysicsDirectSpaceState3D:
	if node == null or not node.is_inside_tree():
		return null
	var w := node.get_world_3d()
	if w == null:
		return null
	return w.direct_space_state


## Thin wrapper around intersect_ray that keeps the call sites short.
static func ray(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, mask: int,
		exclude: Array[RID] = []) -> Dictionary:
	if space == null:
		return {}
	var q := PhysicsRayQueryParameters3D.create(from, to, mask, exclude)
	q.collide_with_areas = false
	q.collide_with_bodies = true
	q.hit_from_inside = false
	return space.intersect_ray(q)


## RIDs of the shooter and every collision object it owns, so a shot never hits itself.
static func exclude_for(owner_node: Node) -> Array[RID]:
	var out: Array[RID] = []
	if owner_node == null:
		return out
	_collect_rids(owner_node, out, 0)
	return out


static func _collect_rids(n: Node, out: Array[RID], depth: int) -> void:
	if n == null or depth > 4:
		return
	if n is CollisionObject3D:
		out.append((n as CollisionObject3D).get_rid())
	for c in n.get_children():
		_collect_rids(c, out, depth + 1)


## First ancestor (or self) that implements the damageable contract.
static func damageable(node: Node) -> Node:
	var n := node
	for i in MAX_DEPTH:
		if n == null:
			return null
		if n.has_method("apply_damage"):
			return n
		n = n.get_parent()
	return null


## Surface kind from collider metadata, then groups, then concrete.
static func surface_kind(node: Node) -> String:
	var n := node
	for i in 4:
		if n == null:
			break
		if n.has_meta("surface"):
			return str(n.get_meta("surface"))
		n = n.get_parent()
	if node == null:
		return "concrete"
	if node.is_in_group("characters") or node.is_in_group("peds") or node.is_in_group("player"):
		return "flesh"
	if node.is_in_group("vehicles") or node.is_in_group("aircraft") or node.is_in_group("boats"):
		return "metal"
	return "concrete"


## Fraction along `from -> to` where the segment crosses sea level, or -1 if it does not.
static func water_crossing(from: Vector3, to: Vector3) -> float:
	if from.y <= 0.0 or to.y >= 0.0:
		return -1.0
	return from.y / (from.y - to.y)
