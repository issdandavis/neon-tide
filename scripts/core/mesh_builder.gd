class_name MeshBuilder
extends RefCounted
## Accumulates flat-shaded geometry and bakes it into an ArrayMesh.

var verts := PackedVector3Array()
var normals := PackedVector3Array()
var uvs := PackedVector2Array()
var uv2s := PackedVector2Array()
var colors := PackedColorArray()
var customs := PackedFloat32Array()
var indices := PackedInt32Array()
var use_custom := false


func is_empty() -> bool:
	return indices.is_empty()


func _push_cust(c: Vector4, count: int) -> void:
	if not use_custom:
		return
	for i in count:
		customs.append(c.x)
		customs.append(c.y)
		customs.append(c.z)
		customs.append(c.w)


## Quad with corners a, b, c, d given clockwise as seen from the front.
func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, ua := Vector2.ZERO, ub := Vector2.ZERO, uc := Vector2.ZERO, ud := Vector2.ZERO, col := Color.WHITE, uv2 := Vector2.ZERO, cust := Vector4.ZERO) -> void:
	var n := (c - a).cross(b - a)
	if n.length_squared() < 1e-10:
		return
	n = n.normalized()
	var base := verts.size()
	verts.append(a)
	verts.append(b)
	verts.append(c)
	verts.append(d)
	for i in 4:
		normals.append(n)
		uv2s.append(uv2)
		colors.append(col)
	uvs.append(ua)
	uvs.append(ub)
	uvs.append(uc)
	uvs.append(ud)
	_push_cust(cust, 4)
	indices.append_array(PackedInt32Array([base, base + 1, base + 2, base, base + 2, base + 3]))


func tri(a: Vector3, b: Vector3, c: Vector3, ua := Vector2.ZERO, ub := Vector2.ZERO, uc := Vector2.ZERO, col := Color.WHITE, uv2 := Vector2.ZERO, cust := Vector4.ZERO) -> void:
	var n := (c - a).cross(b - a)
	if n.length_squared() < 1e-10:
		return
	n = n.normalized()
	var base := verts.size()
	verts.append(a)
	verts.append(b)
	verts.append(c)
	for i in 3:
		normals.append(n)
		uv2s.append(uv2)
		colors.append(col)
	uvs.append(ua)
	uvs.append(ub)
	uvs.append(uc)
	_push_cust(cust, 3)
	indices.append_array(PackedInt32Array([base, base + 1, base + 2]))


## Flat polygon facing up, triangulated by ear clipping. UV = (point - origin) * uv_scale.
func polygon(pts: PackedVector2Array, y: float, col := Color.WHITE, uv2 := Vector2.ZERO, uv_scale := 1.0, origin := Vector2.ZERO, cust := Vector4.ZERO) -> void:
	var idx := Geometry2D.triangulate_polygon(pts)
	for t in range(0, idx.size(), 3):
		var p0 := pts[idx[t]]
		var p1 := pts[idx[t + 1]]
		var p2 := pts[idx[t + 2]]
		var area := (p1.x - p0.x) * (p2.y - p0.y) - (p2.x - p0.x) * (p1.y - p0.y)
		if absf(area) < 1e-5:
			continue
		if area < 0.0:
			var tmp := p1
			p1 = p2
			p2 = tmp
		tri(Vector3(p0.x, y, p0.y), Vector3(p1.x, y, p1.y), Vector3(p2.x, y, p2.y),
			(p0 - origin) * uv_scale, (p1 - origin) * uv_scale, (p2 - origin) * uv_scale, col, uv2, cust)


## Star-shaped polygon facing up, triangulated as a fan around the centre point.
func fan(centre: Vector2, pts: PackedVector2Array, y: float, col := Color.WHITE, uv2 := Vector2.ZERO, uv_scale := 1.0) -> void:
	var c := Vector3(centre.x, y, centre.y)
	var n := pts.size()
	var area := 0.0
	for i in n:
		var q := pts[(i + 1) % n]
		area += pts[i].x * q.y - q.x * pts[i].y
	if area < 0.0:
		pts.reverse()
	for i in n:
		var p0 := pts[i]
		var p1 := pts[(i + 1) % n]
		if absf((p0.x - centre.x) * (p1.y - centre.y) - (p1.x - centre.x) * (p0.y - centre.y)) < 1e-5:
			continue
		tri(c, Vector3(p0.x, y, p0.y), Vector3(p1.x, y, p1.y), centre * uv_scale, p0 * uv_scale, p1 * uv_scale, col, uv2)


## Quad wound so that its normal points along `toward` (b and d swap when needed).
func quad_to(a: Vector3, b: Vector3, c: Vector3, d: Vector3, toward: Vector3, ua := Vector2.ZERO, ub := Vector2.ZERO, uc := Vector2.ZERO, ud := Vector2.ZERO, col := Color.WHITE, uv2 := Vector2.ZERO, cust := Vector4.ZERO) -> void:
	var n := (c - a).cross(b - a)
	if n.length_squared() < 1e-10:
		n = (d - a).cross(b - a)
	if n.dot(toward) < 0.0:
		quad(a, d, c, b, ua, ud, uc, ub, col, uv2, cust)
	else:
		quad(a, b, c, d, ua, ub, uc, ud, col, uv2, cust)


## Triangle wound so that its normal points along `toward`.
func tri_to(a: Vector3, b: Vector3, c: Vector3, toward: Vector3, ua := Vector2.ZERO, ub := Vector2.ZERO, uc := Vector2.ZERO, col := Color.WHITE, uv2 := Vector2.ZERO, cust := Vector4.ZERO) -> void:
	var n := (c - a).cross(b - a)
	if n.dot(toward) < 0.0:
		tri(a, c, b, ua, uc, ub, col, uv2, cust)
	else:
		tri(a, b, c, ua, ub, uc, col, uv2, cust)


func to_mesh() -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var flags := 0
	if use_custom and customs.size() == verts.size() * 4:
		arrays[Mesh.ARRAY_CUSTOM0] = customs
		flags = Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	return m


## Triangle soup for a ConcavePolygonShape3D.
func faces() -> PackedVector3Array:
	var out := PackedVector3Array()
	out.resize(indices.size())
	for i in indices.size():
		out[i] = verts[indices[i]]
	return out
