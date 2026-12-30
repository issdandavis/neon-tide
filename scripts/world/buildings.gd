class_name Buildings
extends RefCounted
## Procedural architecture for San Verano: lots, towers, mid-rises, hotels, houses and
## warehouses with roofs, ledges, balconies, awnings, neon and signs.
## One merged facade mesh and one sign mesh per city block, one collision body for all.
## The mesh layout is documented at the top of shaders/facade.gdshader.
##
## 2D means (x, z). Footprints are positive-area polygons: the inside is on the
## perp(d) side of every edge, so the outside is -perp(d) and a viewer standing
## outside sees the edge run from right (start) to left (end).

const Y := CityLayout.CITY_Y + CityLayout.SIDEWALK_H
const UP := Vector3.UP

enum St { GLASS, OFFICE, DECO, CONDO, BRICK, HOUSE, WAREHOUSE, ROOF, CONCRETE, METAL, AWNING, NEON, GARAGE, TILE, RAILING }

const F_STORE := 1
const F_DOOR := 2
const F_BLANK := 4
const F_EXTRA := 8        # house: garage door in the bay after the door; metal: louvres; roof: helipad

const CORE := Vector2(-560.0, -590.0)
const SIGN_SIZE := 2048.0

const GLASS_COLS: Array[Color] = [
	Color(0.34, 0.50, 0.64), Color(0.28, 0.46, 0.44), Color(0.50, 0.43, 0.33), Color(0.20, 0.24, 0.30),
	Color(0.56, 0.64, 0.70), Color(0.15, 0.22, 0.34), Color(0.64, 0.52, 0.38), Color(0.30, 0.36, 0.42),
	Color(0.42, 0.58, 0.62), Color(0.24, 0.30, 0.28)]
const STONE_COLS: Array[Color] = [
	Color(0.74, 0.72, 0.68), Color(0.62, 0.60, 0.57), Color(0.80, 0.77, 0.70), Color(0.52, 0.50, 0.48),
	Color(0.70, 0.64, 0.56), Color(0.86, 0.84, 0.80), Color(0.58, 0.56, 0.52)]
const PASTEL_COLS: Array[Color] = [
	Color(0.98, 0.72, 0.76), Color(0.70, 0.92, 0.84), Color(0.99, 0.84, 0.66), Color(0.72, 0.85, 0.97),
	Color(0.99, 0.94, 0.66), Color(0.84, 0.76, 0.95), Color(0.96, 0.96, 0.93), Color(0.98, 0.66, 0.55),
	Color(0.60, 0.86, 0.90), Color(0.99, 0.90, 0.80), Color(0.78, 0.93, 0.72)]
const CONDO_COLS: Array[Color] = [
	Color(0.95, 0.95, 0.93), Color(0.90, 0.86, 0.78), Color(0.82, 0.84, 0.86), Color(0.80, 0.88, 0.94),
	Color(0.88, 0.82, 0.72), Color(0.96, 0.93, 0.84), Color(0.92, 0.84, 0.82)]
const BRICK_COLS: Array[Color] = [
	Color(0.56, 0.26, 0.19), Color(0.46, 0.25, 0.18), Color(0.68, 0.44, 0.30), Color(0.74, 0.60, 0.46),
	Color(0.38, 0.32, 0.30), Color(0.82, 0.80, 0.76), Color(0.52, 0.38, 0.32), Color(0.60, 0.34, 0.24)]
const HOUSE_COLS: Array[Color] = [
	Color(0.96, 0.95, 0.92), Color(0.98, 0.92, 0.78), Color(0.98, 0.86, 0.84), Color(0.82, 0.90, 0.96),
	Color(0.82, 0.94, 0.86), Color(0.86, 0.86, 0.84), Color(0.98, 0.82, 0.70), Color(0.90, 0.94, 0.76), Color(0.92, 0.84, 0.74)]
const SHED_COLS: Array[Color] = [
	Color(0.62, 0.66, 0.70), Color(0.45, 0.55, 0.62), Color(0.72, 0.70, 0.64), Color(0.50, 0.56, 0.48),
	Color(0.66, 0.40, 0.30), Color(0.82, 0.82, 0.80), Color(0.40, 0.46, 0.52)]
const TILE_COLS: Array[Color] = [
	Color(0.72, 0.36, 0.22), Color(0.62, 0.30, 0.20), Color(0.78, 0.48, 0.30), Color(0.68, 0.40, 0.26), Color(0.42, 0.40, 0.40)]
const NEON_COLS: Array[Color] = [
	Color(1.0, 0.10, 0.55), Color(0.10, 0.90, 1.0), Color(0.62, 0.25, 1.0), Color(1.0, 0.45, 0.10),
	Color(0.45, 1.0, 0.25), Color(1.0, 0.85, 0.20), Color(1.0, 0.15, 0.15), Color(0.20, 0.45, 1.0),
	Color(1.0, 0.80, 0.62), Color(0.10, 1.0, 0.65)]
const AWNING_COLS: Array[Color] = [
	Color(0.72, 0.14, 0.14), Color(0.12, 0.42, 0.26), Color(0.14, 0.22, 0.48), Color(0.92, 0.72, 0.16),
	Color(0.10, 0.50, 0.52), Color(0.90, 0.42, 0.12), Color(0.50, 0.12, 0.30), Color(0.20, 0.20, 0.22)]

var layout: CityLayout
var fac := MeshBuilder.new()
var sb := MeshBuilder.new()
var cb := MeshBuilder.new()
var rng := RandomNumberGenerator.new()
var signs: Array[Dictionary] = []
var wide_ids: Array[int] = []
var tall_ids: Array[int] = []
var n_buildings := 0
var col_faces := PackedVector3Array()
var footprints: Array[Rect2] = []     ## ground plan (x, z) of every building, for placing things around them
## Rectangles (x, z) that stay free of buildings; set before build().
static var keep_clear: Array[Rect2] = []


## Builds every building in the city under `parent`.
func build(parent: Node3D, city_layout: CityLayout) -> void:
	layout = city_layout
	_load_signs()
	var root := Node3D.new()
	root.name = "Buildings"
	parent.add_child(root)
	var fmat := _facade_material()
	var smat := _sign_material()
	var idx := 0
	var quads := 0
	var sign_quads := 0
	for b in layout.blocks:
		var kind: String = b["kind"]
		if kind != "build" and kind != "parking":
			continue
		var poly: PackedVector2Array = b["lot_poly"]
		fac = MeshBuilder.new()
		fac.use_custom = true
		sb = MeshBuilder.new()
		cb = MeshBuilder.new()
		var c: Vector2 = b["center"]
		rng = Util.make_rng(int(Util.hash01(roundi(c.x), roundi(c.y)) * 1.0e9))
		for r in _slab_rects(poly):
			_fill(r, poly, b["district"], kind)
		if not fac.is_empty():
			_add(root, "Block%03d" % idx, fac, fmat)
			quads += fac.indices.size() / 6
		if not sb.is_empty():
			_add(root, "Signs%03d" % idx, sb, smat)
			sign_quads += sb.indices.size() / 6
		col_faces.append_array(cb.faces())
		idx += 1
	if not col_faces.is_empty():
		var body := StaticBody3D.new()
		body.name = "BuildingBody"
		body.collision_layer = Game.LAYER_WORLD
		body.collision_mask = 0
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(col_faces)
		var cs := CollisionShape3D.new()
		cs.shape = shape
		body.add_child(cs)
		parent.add_child(body)
	print("buildings: %d in %d blocks, %d facade quads, %d signs, %d collision tris" % [
		n_buildings, idx, quads, sign_quads, col_faces.size() / 3])


func _load_signs() -> void:
	var path := "res://assets/textures/signs.json"
	if not FileAccess.file_exists(path):
		return
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(data) != TYPE_DICTIONARY:
		return
	for s: Dictionary in data["signs"]:
		var e := {"ink": s.get("ink", [s["x"], s["y"], s["w"], s["h"]])}
		if s["kind"] == "tall":
			tall_ids.append(signs.size())
		else:
			wide_ids.append(signs.size())
		signs.append(e)


func _facade_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = preload("res://shaders/facade.gdshader")
	m.set_shader_parameter("noise_tex", Tex.get_tex("noise_rgba", Color(0.5, 0.5, 0.5, 0.5)))
	m.set_shader_parameter("cloud_tex", Tex.get_tex("cloud_noise", Color(0.5, 0.5, 0.5, 0.5)))
	m.set_shader_parameter("plaster_tex", Tex.get_tex("plaster", Color(0.8, 0.8, 0.8)))
	m.set_shader_parameter("plaster_n", Tex.get_tex("plaster_n", Color(0.5, 0.5, 1.0)))
	m.set_shader_parameter("concrete_tex", Tex.get_tex("concrete", Color(0.6, 0.6, 0.6)))
	m.set_shader_parameter("concrete_n", Tex.get_tex("concrete_n", Color(0.5, 0.5, 1.0)))
	return m


func _sign_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = preload("res://shaders/sign.gdshader")
	m.set_shader_parameter("atlas", Tex.get_tex("signs", Color(1.0, 1.0, 1.0, 0.0)))
	return m


func _add(parent: Node3D, node_name: String, mb: MeshBuilder, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mb.to_mesh()
	mi.material_override = mat
	parent.add_child(mi)


func _pick(arr: Array) -> Variant:
	return arr[rng.randi() % arr.size()]


func _style_col(style: int) -> Color:
	match style:
		St.GLASS:
			return _pick(GLASS_COLS)
		St.OFFICE, St.GARAGE:
			return _pick(STONE_COLS)
		St.DECO:
			return _pick(PASTEL_COLS)
		St.CONDO:
			return _pick(CONDO_COLS)
		St.BRICK:
			return _pick(BRICK_COLS)
		St.HOUSE:
			return _pick(HOUSE_COLS)
	return _pick(SHED_COLS)


# ------------------------------------------------------------------ lots

## Axis-aligned rectangles that cover a polygon: horizontal slabs between the vertex
## z values, merged upwards where they line up.
static func _slab_rects(poly: PackedVector2Array) -> Array[Rect2]:
	var zs: Array[float] = []
	for p in poly:
		zs.append(p.y)
	zs.sort()
	var uniq: Array[float] = []
	for z in zs:
		if uniq.is_empty() or z - uniq[uniq.size() - 1] > 0.05:
			uniq.append(z)
	var rects: Array[Rect2] = []
	var n := poly.size()
	for i in uniq.size() - 1:
		var za := uniq[i]
		var zb := uniq[i + 1]
		var zm := (za + zb) * 0.5
		var xs: Array[float] = []
		for k in n:
			var p := poly[k]
			var q := poly[(k + 1) % n]
			if (p.y <= zm and q.y > zm) or (q.y <= zm and p.y > zm):
				xs.append(p.x + (q.x - p.x) * (zm - p.y) / (q.y - p.y))
		xs.sort()
		var k := 0
		while k + 1 < xs.size():
			rects.append(Rect2(xs[k], za, xs[k + 1] - xs[k], zb - za))
			k += 2
	var changed := true
	while changed:
		changed = false
		for i in rects.size():
			for j in rects.size():
				if i == j:
					continue
				var a := rects[i]
				var b := rects[j]
				if absf(a.end.y - b.position.y) > 0.06:
					continue
				var ov := minf(a.end.x, b.end.x) - maxf(a.position.x, b.position.x)
				if ov <= 0.0 or ov < 0.8 * minf(a.size.x, b.size.x):
					continue
				var merged := Rect2(minf(a.position.x, b.position.x), a.position.y,
					maxf(a.end.x, b.end.x) - minf(a.position.x, b.position.x), a.size.y + b.size.y)
				if not _inside(merged.grow(-1.3), poly, 0.0):
					continue
				rects[i] = merged
				rects.remove_at(j)
				changed = true
				break
			if changed:
				break
	var out: Array[Rect2] = []
	for r in rects:
		if r.size.x > 14.0 and r.size.y > 14.0 and r.get_area() > 500.0:
			out.append(r)
	return out


static func _inside(r: Rect2, poly: PackedVector2Array, clear: float) -> bool:
	var pts := PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)])
	var n := poly.size()
	for p in pts:
		if not Geometry2D.is_point_in_polygon(p, poly):
			return false
		if clear > 0.0:
			for k in n:
				var q := Geometry2D.get_closest_point_to_segment(p, poly[k], poly[(k + 1) % n])
				if p.distance_squared_to(q) < clear * clear:
					return false
	return true


## Shrinks a rectangle towards its centre until it lies inside the lot polygon.
func _fit(r: Rect2, poly: PackedVector2Array, clear := 0.4) -> Rect2:
	var q := r
	for i in 40:
		if _inside(q, poly, clear):
			return q
		var s := q.size * 0.95
		if s.x < 5.0 or s.y < 5.0:
			break
		q = Rect2(q.get_center() - s * 0.5, s)
	return q


## Recursive binary split into lots between min_size and max_size. Every split cuts the
## longer side and makes both halves strictly shorter, so it always terminates.
func _split(r: Rect2, min_size: float, max_size: float) -> Array[Rect2]:
	var out: Array[Rect2] = []
	var stack: Array[Rect2] = [r]
	while not stack.is_empty():
		var q: Rect2 = stack.pop_back()
		var along_x := q.size.x >= q.size.y
		var len := q.size.x if along_x else q.size.y
		if len <= max_size:
			out.append(q)
			continue
		var t := 0.5
		if len >= 2.0 * min_size:
			t = clampf(rng.randf_range(0.38, 0.62), min_size / len, 1.0 - min_size / len)
		if along_x:
			var w1 := q.size.x * t
			stack.append(Rect2(q.position, Vector2(w1, q.size.y)))
			stack.append(Rect2(q.position + Vector2(w1, 0.0), Vector2(q.size.x - w1, q.size.y)))
		else:
			var h1 := q.size.y * t
			stack.append(Rect2(q.position, Vector2(q.size.x, h1)))
			stack.append(Rect2(q.position + Vector2(0.0, h1), Vector2(q.size.x, q.size.y - h1)))
	return out


## Which sides of a lot lie on the block boundary: [north, east, south, west].
static func _street_sides(lot: Rect2, block: Rect2) -> Array:
	var eps := 0.6
	return [absf(lot.position.y - block.position.y) < eps, absf(lot.end.x - block.end.x) < eps,
		absf(lot.end.y - block.end.y) < eps, absf(lot.position.x - block.position.x) < eps]


func _front(st: Array) -> int:
	var ids: Array[int] = []
	for i in 4:
		if st[i]:
			ids.append(i)
	if ids.is_empty():
		return 0
	return ids[rng.randi() % ids.size()]


static func _rect_poly(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)])


## Per-edge data for _box: edge i of _rect_poly is [north, east, south, west][i].
func _sides(r: Rect2, st: Array, door: int, blank_nonstreet: bool) -> Array:
	var arr := []
	for i in 4:
		var street: bool = st[i]
		arr.append({"street": street, "door": i == door, "blank": blank_nonstreet and not street, "extra": false})
	return arr


func _cfg(style: int, col: Color, o := {}) -> Dictionary:
	var d := {
		"style": style, "col": col, "seed": rng.randf(), "bay": 3.6, "fh": 3.4, "g": 0.0,
		"store": false, "sides": [], "parapet": 0.9, "flags": 0,
	}
	for k: String in o:
		d[k] = o[k]
	return d


# ------------------------------------------------------------------ geometry

## One storey stack: walls with window cells, roof, parapet and collision.
func _box(poly: PackedVector2Array, y0: float, y1: float, c: Dictionary, ground := false, helipad := false) -> void:
	var n := poly.size()
	var ph: float = c["parapet"]
	var style: int = c["style"]
	var col: Color = c["col"]
	var sd: float = c["seed"]
	var fh: float = c["fh"]
	var g: float = c["g"] if ground else 0.0
	var sides: Array = c["sides"]
	var metric := style == St.METAL
	var top := y1 + ph
	var ca := Color(col.r, col.g, col.b, float(style) / 16.0)
	var inner := RoadGraph.inset_polygon(poly, 0.3)
	for i in n:
		var a := poly[i]
		var b := poly[(i + 1) % n]
		var l := a.distance_to(b)
		if l < 0.2:
			continue
		var d := (b - a) / l
		var out := -RoadGraph.perp(d)
		var to := Vector3(out.x, 0.0, out.y)
		var bl := Vector3(b.x, y0, b.y)
		var br := Vector3(a.x, y0, a.y)
		var hgt := top - y0
		if metric:
			fac.quad_to(bl, br, br + UP * hgt, bl + UP * hgt, to, Vector2(0, 0), Vector2(l, 0), Vector2(l, hgt), Vector2(0, hgt),
				ca, Vector2(l, hgt), Vector4(sd, float(c["flags"]), 0.0, 0.0))
		else:
			var s: Dictionary = sides[i]
			var nb := maxi(1, int(round(l / float(c["bay"]))))
			var w := l / nb
			var flags := 0
			var door_bay := 63
			if s["blank"]:
				flags |= F_BLANK
			if s["extra"]:
				flags |= F_EXTRA
			if ground and s["street"] and c["store"]:
				flags |= F_STORE
			if ground and s["door"]:
				flags |= F_DOOR
				door_bay = nb >> 1
			var z := float(nb * 64 + door_bay)
			if g > 0.0:
				fac.quad_to(bl, br, br + UP * g, bl + UP * g, to, Vector2(0, 0), Vector2(nb, 0), Vector2(nb, 1), Vector2(0, 1),
					ca, Vector2(w, g), Vector4(sd, flags, z, 1.0))
			var nf := maxi(1, int(round((y1 - y0 - g) / fh)))
			var v1 := 1.0 + float(nf) + ph / fh
			fac.quad_to(bl + UP * g, br + UP * g, br + UP * hgt, bl + UP * hgt, to, Vector2(0, 1), Vector2(nb, 1), Vector2(nb, v1), Vector2(0, v1),
				ca, Vector2(w, fh), Vector4(sd, flags, z, float(nf)))
		cb.quad_to(bl, br, br + UP * hgt, bl + UP * hgt, to)
		if ph < 0.01:
			continue
		# parapet: inner face and cap
		var ia := inner[i]
		var ib := inner[(i + 1) % n]
		var li := ia.distance_to(ib)
		if metric:
			fac.quad_to(Vector3(ia.x, y1, ia.y), Vector3(ib.x, y1, ib.y), Vector3(ib.x, top, ib.y), Vector3(ia.x, top, ia.y), -to,
				Vector2(0, 0), Vector2(li, 0), Vector2(li, ph), Vector2(0, ph), ca, Vector2(li, ph), Vector4(sd, float(c["flags"]), 0.0, 0.0))
		else:
			fac.quad_to(Vector3(ia.x, y1, ia.y), Vector3(ib.x, y1, ib.y), Vector3(ib.x, top, ib.y), Vector3(ia.x, top, ia.y), -to,
				Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1), ca, Vector2(li, ph), Vector4(sd, float(F_BLANK), 64.0, 1.0))
		var cc := Color(col.r * 0.8, col.g * 0.8, col.b * 0.8, float(St.CONCRETE) / 16.0)
		fac.quad_to(Vector3(a.x, top, a.y), Vector3(b.x, top, b.y), Vector3(ib.x, top, ib.y), Vector3(ia.x, top, ia.y), UP,
			a, b, ib, ia, cc, Vector2(l, 0.3), Vector4.ZERO)
	var rc := Color(0.5, 0.5, 0.5, float(St.ROOF) / 16.0)
	var ctr := Vector2.ZERO
	for p in poly:
		ctr += p
	ctr /= float(n)
	fac.polygon(inner, y1, rc, Vector2(inner[0].distance_to(inner[1]), inner[1].distance_to(inner[2])), 1.0,
		ctr if helipad else Vector2.ZERO, Vector4(sd, float(F_EXTRA) if helipad else 0.0, 0.0, 0.0))
	cb.polygon(inner, y1)


## Horizontal slab along a wall edge (cornice, eyebrow, balcony): top, bottom and front.
func _ledge(a: Vector2, b: Vector2, y: float, proj: float, thick: float, col: Color, style: int, mitre := true, uv2 := Vector2.ZERO) -> void:
	var d := (b - a).normalized()
	var o := -RoadGraph.perp(d)
	var ext := proj if mitre else 0.0
	var a1 := a + o * proj + d * ext
	var b1 := b + o * proj - d * ext
	var cc := Color(col.r, col.g, col.b, float(style) / 16.0)
	var ya := y - thick
	fac.quad_to(Vector3(a.x, y, a.y), Vector3(b.x, y, b.y), Vector3(b1.x, y, b1.y), Vector3(a1.x, y, a1.y), UP, a, b, b1, a1, cc, uv2, Vector4.ZERO)
	fac.quad_to(Vector3(a.x, ya, a.y), Vector3(b.x, ya, b.y), Vector3(b1.x, ya, b1.y), Vector3(a1.x, ya, a1.y), Vector3.DOWN, a, b, b1, a1, cc, uv2, Vector4.ZERO)
	var l1 := a1.distance_to(b1)
	fac.quad_to(Vector3(a1.x, ya, a1.y), Vector3(b1.x, ya, b1.y), Vector3(b1.x, y, b1.y), Vector3(a1.x, y, a1.y), Vector3(o.x, 0.0, o.y),
		Vector2(0, 0), Vector2(l1, 0), Vector2(l1, thick), Vector2(0, thick), cc, uv2, Vector4.ZERO)


## Balcony slab with a glass railing on the street side.
func _balcony(a: Vector2, b: Vector2, y: float, proj: float, col: Color) -> void:
	var d := (b - a).normalized()
	var o := -RoadGraph.perp(d)
	_ledge(a, b, y, proj, 0.16, col, St.CONCRETE, true)
	var a1 := a + o * (proj - 0.05) + d * proj
	var b1 := b + o * (proj - 0.05) - d * proj
	var l := a1.distance_to(b1)
	var cc := Color(0.5, 0.5, 0.5, float(St.RAILING) / 16.0)
	var p0 := Vector3(a1.x, y, a1.y)
	var p1 := Vector3(b1.x, y, b1.y)
	var p2 := Vector3(b1.x, y + 1.05, b1.y)
	var p3 := Vector3(a1.x, y + 1.05, a1.y)
	var to := Vector3(o.x, 0.0, o.y)
	fac.quad_to(p0, p1, p2, p3, to, Vector2(0, 0), Vector2(l, 0), Vector2(l, 1.05), Vector2(0, 1.05), cc, Vector2(l, 1.05), Vector4.ZERO)
	fac.quad_to(p0, p1, p2, p3, -to, Vector2(0, 0), Vector2(l, 0), Vector2(l, 1.05), Vector2(0, 1.05), cc, Vector2(l, 1.05), Vector4.ZERO)


## Vertical box standing out of a wall at p (fin, neon tube, sign leg).
func _fin(p: Vector2, d: Vector2, o: Vector2, w: float, depth: float, y0: float, y1: float, col: Color, style: int, uv2 := Vector2.ZERO, metric := true, cap := false) -> void:
	var p0 := p - d * w * 0.5
	var p1 := p + d * w * 0.5
	var q0 := p0 + o * depth
	var q1 := p1 + o * depth
	var cc := Color(col.r, col.g, col.b, float(style) / 16.0)
	var hgt := y1 - y0
	var sides := [[q0, q1, Vector3(o.x, 0.0, o.y), w], [p0, q0, Vector3(-d.x, 0.0, -d.y), depth], [p1, q1, Vector3(d.x, 0.0, d.y), depth]]
	for s: Array in sides:
		var a: Vector2 = s[0]
		var b: Vector2 = s[1]
		var to: Vector3 = s[2]
		var ul: float = s[3]
		if metric:
			fac.quad_to(Vector3(a.x, y0, a.y), Vector3(b.x, y0, b.y), Vector3(b.x, y1, b.y), Vector3(a.x, y1, a.y), to,
				Vector2(0, 0), Vector2(ul, 0), Vector2(ul, hgt), Vector2(0, hgt), cc, uv2, Vector4.ZERO)
		else:
			fac.quad_to(Vector3(a.x, y0, a.y), Vector3(b.x, y0, b.y), Vector3(b.x, y1, b.y), Vector3(a.x, y1, a.y), to,
				Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1), cc, Vector2(ul, hgt), Vector4(0.5, float(F_BLANK), 64.0, 1.0))
	if cap:
		fac.quad_to(Vector3(p0.x, y1, p0.y), Vector3(p1.x, y1, p1.y), Vector3(q1.x, y1, q1.y), Vector3(q0.x, y1, q0.y), UP,
			p0, p1, q1, q0, Color(col.r * 0.8, col.g * 0.8, col.b * 0.8, float(St.CONCRETE) / 16.0), Vector2.ZERO, Vector4.ZERO)


func _wq(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, n: Vector3, ulen: float, vlen: float, cc: Color, uv2: Vector2, cust: Vector4) -> void:
	fac.quad_to(p0, p1, p2, p3, n, Vector2(0, 0), Vector2(ulen, 0), Vector2(ulen, vlen), Vector2(0, vlen), cc, uv2, cust)


## Box with half extents h along the orthonormal axes (ax, ay, az); UVs in metres.
func _obox(c: Vector3, ax: Vector3, ay: Vector3, az: Vector3, h: Vector3, col: Color, style: int, uv2 := Vector2.ZERO, cust := Vector4.ZERO) -> void:
	var axes: Array[Vector3] = [ax, ay, az]
	var hs: Array[float] = [h.x, h.y, h.z]
	var cc := Color(col.r, col.g, col.b, float(style) / 16.0)
	for i in 3:
		var a := axes[i]
		var b := axes[(i + 1) % 3]
		var ha := hs[i]
		var hb := hs[(i + 1) % 3]
		var o := c + a * ha + b * hb
		var n := a.cross(b)
		_wq(o, o - a * (2.0 * ha), o - a * (2.0 * ha) - b * (2.0 * hb), o - b * (2.0 * hb), n, 2.0 * ha, 2.0 * hb, cc, uv2, cust)
		_wq(o, o - b * (2.0 * hb), o - a * (2.0 * ha) - b * (2.0 * hb), o - a * (2.0 * ha), -n, 2.0 * hb, 2.0 * ha, cc, uv2, cust)


func _rbox(r: Rect2, y0: float, y1: float, style: int, col: Color, flags: int, uv2 := Vector2.ZERO) -> void:
	_obox(Vector3(r.get_center().x, (y0 + y1) * 0.5, r.get_center().y), Vector3.RIGHT, UP, Vector3.BACK,
		Vector3(r.size.x * 0.5, (y1 - y0) * 0.5, r.size.y * 0.5), col, style, uv2, Vector4(0.5, float(flags), 0.0, 0.0))


func _awning(a: Vector2, b: Vector2, y: float, proj: float, drop: float, col: Color) -> void:
	var l := a.distance_to(b)
	var d := (b - a) / l
	var o := -RoadGraph.perp(d)
	var a1 := a + o * proj
	var b1 := b + o * proj
	var sl := sqrt(proj * proj + drop * drop)
	var cc := Color(col.r, col.g, col.b, float(St.AWNING) / 16.0)
	var up := Vector3(o.x * drop, proj, o.y * drop)
	var yl := y - drop
	fac.quad_to(Vector3(a.x, y, a.y), Vector3(b.x, y, b.y), Vector3(b1.x, yl, b1.y), Vector3(a1.x, yl, a1.y), up,
		Vector2(0, 0), Vector2(l, 0), Vector2(l, sl), Vector2(0, sl), cc, Vector2(l, sl), Vector4.ZERO)
	fac.quad_to(Vector3(a1.x, yl - 0.22, a1.y), Vector3(b1.x, yl - 0.22, b1.y), Vector3(b1.x, yl, b1.y), Vector3(a1.x, yl, a1.y), Vector3(o.x, 0.0, o.y),
		Vector2(0, 0), Vector2(l, 0), Vector2(l, 0.22), Vector2(0, 0.22), cc, Vector2(l, 0.22), Vector4.ZERO)
	fac.tri_to(Vector3(a.x, y, a.y), Vector3(a1.x, yl, a1.y), Vector3(a1.x, yl - 0.22, a1.y), Vector3(-d.x, 0.0, -d.y),
		Vector2(0, 0), Vector2(sl, 0), Vector2(sl, 0.22), cc, Vector2(l, sl), Vector4.ZERO)
	fac.tri_to(Vector3(b.x, y, b.y), Vector3(b1.x, yl, b1.y), Vector3(b1.x, yl - 0.22, b1.y), Vector3(d.x, 0.0, d.y),
		Vector2(0, 0), Vector2(sl, 0), Vector2(sl, 0.22), cc, Vector2(l, sl), Vector4.ZERO)


## Sign quad facing r x u (the viewer sees r to the right), cut from the atlas.
func _sign(c: Vector3, r: Vector3, u: Vector3, w: float, h: float, si: int, tint: Color, mode: float) -> void:
	if signs.is_empty():
		return
	var ink: Array = signs[si]["ink"]
	var pad := 3.0
	var u0 := (float(ink[0]) - pad) / SIGN_SIZE
	var v0 := (float(ink[1]) - pad) / SIGN_SIZE
	var u1 := (float(ink[0]) + float(ink[2]) + pad) / SIGN_SIZE
	var v1 := (float(ink[1]) + float(ink[3]) + pad) / SIGN_SIZE
	var bl := c - r * w * 0.5 - u * h * 0.5
	var br := c + r * w * 0.5 - u * h * 0.5
	var tr := c + r * w * 0.5 + u * h * 0.5
	var tl := c - r * w * 0.5 + u * h * 0.5
	sb.quad_to(bl, br, tr, tl, r.cross(u), Vector2(u0, v1), Vector2(u1, v1), Vector2(u1, v0), Vector2(u0, v0), tint, Vector2(rng.randf(), mode))


## Vertical blade sign standing out of a wall at p, readable from both directions.
func _blade(p: Vector2, d: Vector2, o: Vector2, y: float, si: int, tint: Color, hgt: float) -> void:
	if signs.is_empty():
		return
	var ink: Array = signs[si]["ink"]
	var w := hgt * float(ink[2]) / float(ink[3])
	var o3 := Vector3(o.x, 0.0, o.y)
	var d3 := Vector3(d.x, 0.0, d.y)
	var c := Vector3(p.x, y + hgt * 0.5 + 0.15, p.y) + o3 * (0.12 + (w + 0.3) * 0.5)
	_obox(c, o3, UP, d3, Vector3((w + 0.3) * 0.5, hgt * 0.5 + 0.15, 0.08), Color(0.07, 0.07, 0.08), St.METAL)
	_sign(c + d3 * 0.09, o3, UP, w, hgt, si, tint, 0.0)
	_sign(c - d3 * 0.09, -o3, UP, w, hgt, si, tint, 0.0)


## Sign on legs at the roof edge of the wall a -> b, facing the street.
func _roof_sign(a: Vector2, b: Vector2, y: float, si: int, tint: Color, pw: float, phh: float) -> void:
	if signs.is_empty():
		return
	var ink: Array = signs[si]["ink"]
	var asp := float(ink[2]) / float(ink[3])
	var d := (b - a).normalized()
	var o := -RoadGraph.perp(d)
	var o3 := Vector3(o.x, 0.0, o.y)
	var r3 := Vector3(-d.x, 0.0, -d.y)
	var mid := a.lerp(b, 0.5)
	var base := Vector3(mid.x, y, mid.y) - o3 * 0.9
	var cy := y + 1.3 + phh * 0.5
	_obox(Vector3(base.x, cy, base.z), r3, UP, o3, Vector3(pw * 0.5, phh * 0.5, 0.12), Color(0.08, 0.08, 0.09), St.METAL)
	var sh := minf(phh - 0.4, (pw - 0.6) / asp)
	_sign(Vector3(base.x, cy, base.z) + o3 * 0.14, r3, UP, sh * asp, sh, si, tint, 0.0)
	for s: float in [-0.36, 0.36]:
		var lp := base + r3 * (pw * s) - o3 * 0.25
		_fin(Vector2(lp.x, lp.z), d, o, 0.12, 0.12, y, y + 1.3, Color(0.10, 0.10, 0.11), St.METAL)


func _tank(c: Vector2, y: float) -> void:
	var r := 1.3
	var legs := 1.1
	var hgt := 2.5
	var col := Color(0.36, 0.26, 0.18)
	var cc := Color(col.r, col.g, col.b, float(St.METAL) / 16.0)
	var pts := PackedVector2Array()
	for i in 8:
		pts.append(c + Vector2(cos(TAU * i / 8.0), sin(TAU * i / 8.0)) * r)
	var yt := y + legs + hgt
	for i in 8:
		var a := pts[i]
		var b := pts[(i + 1) % 8]
		var mid := (a + b) * 0.5 - c
		var out := Vector3(mid.x, 0.0, mid.y).normalized()
		var l := a.distance_to(b)
		fac.quad_to(Vector3(a.x, y + legs, a.y), Vector3(b.x, y + legs, b.y), Vector3(b.x, yt, b.y), Vector3(a.x, yt, a.y), out,
			Vector2(0, 0), Vector2(l, 0), Vector2(l, hgt), Vector2(0, hgt), cc, Vector2(l, hgt), Vector4.ZERO)
		fac.tri_to(Vector3(a.x, yt, a.y), Vector3(b.x, yt, b.y), Vector3(c.x, yt + 0.8, c.y), Vector3(out.x, 0.6, out.z),
			Vector2(0, 0), Vector2(l, 0), Vector2(l * 0.5, 1.4), cc, Vector2.ZERO, Vector4.ZERO)
	for i in 4:
		var lp := c + Vector2(cos(TAU * i / 4.0 + 0.785), sin(TAU * i / 4.0 + 0.785)) * 0.9
		_rbox(Rect2(lp - Vector2(0.08, 0.08), Vector2(0.16, 0.16)), y, y + legs, St.METAL, Color(0.12, 0.12, 0.13), 0)


func _antenna(c: Vector2, y: float, hgt: float) -> void:
	_rbox(Rect2(c - Vector2(0.22, 0.22), Vector2(0.44, 0.44)), y, y + hgt, St.METAL, Color(0.22, 0.23, 0.25), 0)
	_rbox(Rect2(c - Vector2(0.3, 0.3), Vector2(0.6, 0.6)), y + hgt, y + hgt + 0.6, St.NEON, Color(1.0, 0.08, 0.06), 0, Vector2(rng.randf(), 2.0))


func _roof_clutter(r: Rect2, y: float, n: int, tank := false) -> void:
	if r.size.x < 7.0 or r.size.y < 7.0:
		return
	for i in n:
		var s := Vector2(rng.randf_range(1.4, 3.4), rng.randf_range(1.1, 2.2))
		var p := Vector2(rng.randf_range(r.position.x + 1.2, r.end.x - 1.2 - s.x), rng.randf_range(r.position.y + 1.2, r.end.y - 1.2 - s.y))
		_rbox(Rect2(p, s), y, y + rng.randf_range(0.9, 1.7), St.METAL, Color(0.60, 0.62, 0.64), F_EXTRA)
	if tank:
		_tank(Vector2(rng.randf_range(r.position.x + 2.5, r.end.x - 2.5), rng.randf_range(r.position.y + 2.5, r.end.y - 2.5)), y)


func _rq(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, toward: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, ud: Vector2, cc: Color, cz: Vector4) -> void:
	fac.quad_to(p0, p1, p2, p3, toward, ua, ub, uc, ud, cc, Vector2.ZERO, cz)
	cb.quad_to(p0, p1, p2, p3, toward)


func _rt(p0: Vector3, p1: Vector3, p2: Vector3, toward: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, cc: Color, cz: Vector4) -> void:
	fac.tri_to(p0, p1, p2, toward, ua, ub, uc, cc, Vector2.ZERO, cz)
	cb.tri_to(p0, p1, p2, toward)


## Pitched roof over a rectangle: hip (four slopes) or gable (two slopes and wall ends).
func _roof(r: Rect2, y: float, over: float, pitch: float, col: Color, wall_col: Color, gable: bool, roof_style: int, wall_style: int) -> void:
	var x0 := r.position.x - over
	var x1 := r.end.x + over
	var z0 := r.position.y - over
	var z1 := r.end.y + over
	var w := x1 - x0
	var dp := z1 - z0
	var span := minf(w, dp) * 0.5
	var rh := span * pitch
	var sl := sqrt(span * span + rh * rh)
	var ye := y - over * pitch
	var cc := Color(col.r, col.g, col.b, float(roof_style) / 16.0)
	var wc := Color(wall_col.r, wall_col.g, wall_col.b, float(wall_style) / 16.0)
	var cz := Vector4(rng.randf(), 0.0, 0.0, 0.0)
	var wz := Vector4(rng.randf(), float(F_BLANK), 64.0, 1.0)
	var a := Vector3(x0, ye, z0)
	var b := Vector3(x1, ye, z0)
	var c := Vector3(x1, ye, z1)
	var d := Vector3(x0, ye, z1)
	var north := Vector3(0.0, 1.0, -1.0)
	var south := Vector3(0.0, 1.0, 1.0)
	var west := Vector3(-1.0, 1.0, 0.0)
	var east := Vector3(1.0, 1.0, 0.0)
	if w >= dp:
		var zc := (z0 + z1) * 0.5
		var u0 := 0.0 if gable else span
		var u1 := w if gable else w - span
		var r0 := Vector3(x0 if gable else x0 + span, y + rh, zc)
		var r1 := Vector3(x1 if gable else x1 - span, y + rh, zc)
		_rq(a, b, r1, r0, north, Vector2(0, 0), Vector2(w, 0), Vector2(u1, sl), Vector2(u0, sl), cc, cz)
		_rq(c, d, r0, r1, south, Vector2(0, 0), Vector2(w, 0), Vector2(u0, sl), Vector2(u1, sl), cc, cz)
		if gable:
			var lw := r.size.y
			_rt(Vector3(r.position.x, y, r.end.y), Vector3(r.position.x, y, r.position.y), Vector3(r.position.x, y + rh, zc), Vector3(-1, 0, 0),
				Vector2(0, 0), Vector2(lw, 0), Vector2(lw * 0.5, rh), wc, wz)
			_rt(Vector3(r.end.x, y, r.position.y), Vector3(r.end.x, y, r.end.y), Vector3(r.end.x, y + rh, zc), Vector3(1, 0, 0),
				Vector2(0, 0), Vector2(lw, 0), Vector2(lw * 0.5, rh), wc, wz)
		else:
			_rt(d, a, r0, west, Vector2(0, 0), Vector2(dp, 0), Vector2(span, sl), cc, cz)
			_rt(b, c, r1, east, Vector2(0, 0), Vector2(dp, 0), Vector2(span, sl), cc, cz)
	else:
		var xc := (x0 + x1) * 0.5
		var u0 := 0.0 if gable else span
		var u1 := dp if gable else dp - span
		var r0 := Vector3(xc, y + rh, z0 if gable else z0 + span)
		var r1 := Vector3(xc, y + rh, z1 if gable else z1 - span)
		_rq(a, d, r1, r0, west, Vector2(0, 0), Vector2(dp, 0), Vector2(u1, sl), Vector2(u0, sl), cc, cz)
		_rq(b, c, r1, r0, east, Vector2(0, 0), Vector2(dp, 0), Vector2(u1, sl), Vector2(u0, sl), cc, cz)
		if gable:
			var lw := r.size.x
			_rt(Vector3(r.position.x, y, r.position.y), Vector3(r.end.x, y, r.position.y), Vector3(xc, y + rh, r.position.y), Vector3(0, 0, -1),
				Vector2(0, 0), Vector2(lw, 0), Vector2(lw * 0.5, rh), wc, wz)
			_rt(Vector3(r.position.x, y, r.end.y), Vector3(r.end.x, y, r.end.y), Vector3(xc, y + rh, r.end.y), Vector3(0, 0, 1),
				Vector2(0, 0), Vector2(lw, 0), Vector2(lw * 0.5, rh), wc, wz)
		else:
			_rt(a, b, r0, north, Vector2(0, 0), Vector2(w, 0), Vector2(span, sl), cc, cz)
			_rt(d, c, r1, south, Vector2(0, 0), Vector2(w, 0), Vector2(span, sl), cc, cz)


# ------------------------------------------------------------------ street level

func _shopfront(a: Vector2, b: Vector2, y0: float, g: float, bay: float, neon: Color, density: float) -> void:
	var l := a.distance_to(b)
	var d := (b - a) / l
	var o := -RoadGraph.perp(d)
	var nb := maxi(1, int(round(l / bay)))
	var w := l / nb
	var door_bay := nb >> 1
	for k in nb:
		if k == door_bay and rng.randf() < 0.4:
			continue
		var s0 := float(k) * w
		if rng.randf() < 0.40 * density:
			var span := 1
			if rng.randf() < 0.4 and k + 1 < nb and k + 1 != door_bay:
				span = 2
			_awning(a + d * (s0 + 0.08), a + d * (s0 + float(span) * w - 0.08), y0 + g - 1.04, 1.2, 0.55, _pick(AWNING_COLS))
		if rng.randf() < 0.70 * density and not wide_ids.is_empty():
			var si: int = _pick(wide_ids)
			var ink: Array = signs[si]["ink"]
			var asp := float(ink[2]) / float(ink[3])
			var h := 0.5
			var sw := minf(h * asp, w - 0.35)
			h = sw / asp
			var c := a + d * (s0 + w * 0.5) + o * 0.07
			var tint: Color = neon if rng.randf() < 0.6 else _pick(NEON_COLS)
			_sign(Vector3(c.x, y0 + g - 0.47, c.y), Vector3(-d.x, 0.0, -d.y), UP, sw, h, si, tint, 1.0 if rng.randf() < 0.12 else 0.0)


func _dress_shops(r: Rect2, st: Array, y0: float, g: float, bay: float, neon: Color, density: float) -> void:
	var poly := _rect_poly(r)
	for i in 4:
		if st[i]:
			_shopfront(poly[i], poly[(i + 1) % 4], y0, g, bay, neon, density)


# ------------------------------------------------------------------ districts

func _fill(r: Rect2, poly: PackedVector2Array, district: String, kind: String) -> void:
	if kind == "park":
		return
	# carve the keep-clear rectangles out of the slab, then fill what is left
	var parts: Array[Rect2] = [r]
	for k in keep_clear:
		var next: Array[Rect2] = []
		for p in parts:
			if not p.intersects(k):
				next.append(p)
				continue
			var ix0 := maxf(p.position.x, k.position.x)
			var iz0 := maxf(p.position.y, k.position.y)
			var ix1 := minf(p.end.x, k.end.x)
			var iz1 := minf(p.end.y, k.end.y)
			if ix0 - p.position.x > 8.0:
				next.append(Rect2(p.position.x, p.position.y, ix0 - p.position.x, p.size.y))
			if p.end.x - ix1 > 8.0:
				next.append(Rect2(ix1, p.position.y, p.end.x - ix1, p.size.y))
			if iz0 - p.position.y > 8.0:
				next.append(Rect2(ix0, p.position.y, ix1 - ix0, iz0 - p.position.y))
			if p.end.y - iz1 > 8.0:
				next.append(Rect2(ix0, iz1, ix1 - ix0, p.end.y - iz1))
		parts = next
	if parts.size() != 1 or parts[0] != r:
		for p in parts:
			_fill(p, poly, district, kind)
		return
	if kind == "parking":
		if district == "Centro" or district == "Las Palmas":
			var g := r.grow(-5.0)
			_garage(g, poly, _street_sides(r, r))
			footprints.append(g)
		return
	match district:
		"Centro":
			var hk := 1.0 - Util.sstep(40.0, 560.0, r.get_center().distance_to(CORE))
			if rng.randf() < 0.24 and minf(r.size.x, r.size.y) > 72.0:
				_tower(r, poly, _street_sides(r, r), hk, 1.0)
				footprints.append(r)
			else:
				for lot in _split(r, 30.0, 56.0):
					_tower(lot, poly, _street_sides(lot, r), hk, 0.82)
					footprints.append(lot)
		"Las Palmas":
			for lot in _split(r, 24.0, 42.0):
				_midrise(lot, poly, _street_sides(lot, r), 14.0, 46.0)
				footprints.append(lot)
		"Barrio Coral", "Colinas del Sol":
			_house_row(r, poly)
			footprints.append(r)
		"Playa Coral", "South Point", "Isla Norte":
			for lot in _split(r, 24.0, 48.0):
				_beach_lot(lot, poly, _street_sides(lot, r), district)
				footprints.append(lot)
		"Marina Azul", "Puerto Viejo":
			for lot in _split(r, 26.0, 60.0):
				_industrial(lot, poly, _street_sides(lot, r))
				footprints.append(lot)


## Downtown or beach tower, usually on a podium with shops.
func _tower(lot: Rect2, poly: PackedVector2Array, st: Array, hk: float, scale_h: float, style_override := -1) -> void:
	var h := lerpf(30.0, 210.0, hk) * rng.randf_range(0.5, 1.2) * scale_h
	var style := style_override
	if style < 0:
		var roll := rng.randf()
		style = St.GLASS if roll < 0.56 else (St.OFFICE if roll < 0.78 else St.CONDO)
	else:
		h = rng.randf_range(42.0, 96.0)
	var fh := 3.3 if style == St.CONDO else 3.9
	var g := 5.2
	var col := _style_col(style)
	var neon: Color = _pick(NEON_COLS)
	var front := _front(st)
	var base := _fit(lot.grow(-0.5), poly)
	var y := Y
	var on_podium := false
	if base.size.x > 36.0 and base.size.y > 36.0 and rng.randf() < 0.8:
		var pf := rng.randi_range(2, 4)
		var proll := rng.randf()
		var ps := St.OFFICE if proll < 0.4 else (St.GARAGE if proll < 0.62 else style)
		var pc := _style_col(ps) if ps != style else col
		var store := ps != St.GARAGE
		var ph := g + float(pf) * fh
		var bay := 4.4
		_box(_rect_poly(base), y, y + ph, _cfg(ps, pc, {"g": g, "store": store, "sides": _sides(base, st, front, true), "fh": fh, "bay": bay}), true)
		if store:
			_dress_shops(base, st, y, g, bay, neon, 0.75)
		_roof_clutter(base.grow(-1.5), y + ph, 3)
		y += ph
		on_podium = true
		var fx := rng.randf_range(0.5, 0.82)
		var fz := rng.randf_range(0.5, 0.82)
		if rng.randf() < 0.35:
			if rng.randf() < 0.5:
				fx = rng.randf_range(0.84, 0.93)
				fz = rng.randf_range(0.36, 0.46)
			else:
				fz = rng.randf_range(0.84, 0.93)
				fx = rng.randf_range(0.36, 0.46)
		var ts := Vector2(maxf(base.size.x * fx, 18.0), maxf(base.size.y * fz, 18.0))
		var lo := base.position + Vector2(3.0, 3.0) + ts * 0.5
		var hi := base.end - Vector2(3.0, 3.0) - ts * 0.5
		var c := Vector2(rng.randf_range(minf(lo.x, hi.x), maxf(lo.x, hi.x)), rng.randf_range(minf(lo.y, hi.y), maxf(lo.y, hi.y)))
		base = Rect2(c - ts * 0.5, ts)
	var nf := maxi(4, int(h / fh))
	var tiers := 1
	if nf >= 16:
		tiers = 2 if (nf < 34 or rng.randf() < 0.45) else 3
	var helipad := h > 150.0 and rng.randf() < 0.35
	var tr := base
	var f0 := 0
	var sd := rng.randf()
	var all_st: Array = [true, true, true, true]
	for t in tiers:
		var f1 := nf
		if t < tiers - 1:
			f1 = int(float(nf) * float(t + 1) / float(tiers) * rng.randf_range(0.92, 1.08))
		var y1 := y + float(f1 - f0) * fh
		_box(_rect_poly(tr), y, y1, _cfg(style, col, {"sides": _sides(tr, all_st, -1, false), "fh": fh, "bay": 3.6, "parapet": 1.1, "seed": sd}),
			false, helipad and t == tiers - 1)
		_tower_dress(tr, st, y, f1 - f0, fh, style, col, sd, not on_podium and t == 0)
		y = y1
		f0 = f1
		if t < tiers - 1:
			tr = tr.grow(-rng.randf_range(1.5, 3.5))
	if not helipad:
		_crown(tr, y, h)
	n_buildings += 1


func _tower_dress(r: Rect2, st: Array, y0: float, nf: int, fh: float, style: int, col: Color, sd: float, first: bool) -> void:
	var poly := _rect_poly(r)
	var k0 := 0 if first else 1
	if style == St.CONDO:
		var bc := col.darkened(0.12)
		for i in 4:
			if not st[i]:
				continue
			var a := poly[i]
			var b := poly[(i + 1) % 4]
			for k in range(k0, nf):
				_balcony(a, b, y0 + float(k) * fh + 0.02, 1.25, bc)
	elif style == St.OFFICE:
		var variant := int(sd * 3.0) % 3
		if variant == 1:
			for i in 4:
				if not st[i]:
					continue
				var a := poly[i]
				var b := poly[(i + 1) % 4]
				var l := a.distance_to(b)
				var d := (b - a) / l
				var o := -RoadGraph.perp(d)
				var nb := maxi(1, int(round(l / 3.6)))
				for k in range(1, nb):
					_fin(a + d * (l * float(k) / float(nb)), d, o, 0.28, 0.35, y0, y0 + float(nf) * fh, col.darkened(0.08), St.CONCRETE)
		elif variant == 2:
			for i in 4:
				if not st[i]:
					continue
				for k in range(k0 + 1, nf + 1):
					_ledge(poly[i], poly[(i + 1) % 4], y0 + float(k) * fh - 0.05, 0.4, 0.18, col.darkened(0.05), St.CONCRETE, false)
	elif sd < 0.4:
		for i in 4:
			_ledge(poly[i], poly[(i + 1) % 4], y0 + float(nf) * fh + 0.45, 0.45, 0.5, Color(0.30, 0.31, 0.33), St.METAL, true)


## Mechanical penthouse and antenna on top of a tower.
func _crown(r: Rect2, y: float, h: float) -> void:
	var cr := r.grow(-rng.randf_range(2.0, 4.0))
	if cr.size.x < 6.0 or cr.size.y < 6.0:
		cr = r.grow(-1.2)
	var ch := rng.randf_range(3.5, 7.5)
	var all_st: Array = [true, true, true, true]
	_box(_rect_poly(cr), y, y + ch, _cfg(St.METAL, Color(0.40, 0.42, 0.45), {"sides": _sides(cr, all_st, -1, false), "parapet": 0.25, "fh": ch, "bay": 100.0, "flags": F_EXTRA}), false)
	if h > 105.0:
		var cc := cr.get_center()
		_antenna(Vector2(cc.x + rng.randf_range(-2.0, 2.0), cc.y + rng.randf_range(-2.0, 2.0)), y + ch, rng.randf_range(14.0, 38.0))
	else:
		_roof_clutter(cr.grow(-1.0), y + ch, 2)


func _midrise(lot: Rect2, poly: PackedVector2Array, st: Array, hmin: float, hmax: float) -> void:
	var roll := rng.randf()
	var style := St.BRICK if roll < 0.32 else (St.OFFICE if roll < 0.55 else (St.CONDO if roll < 0.80 else (St.DECO if roll < 0.92 else St.GARAGE)))
	var h := rng.randf_range(hmin, hmax)
	var fh := 3.1 if style == St.BRICK else (3.0 if style == St.GARAGE else (3.3 if style == St.CONDO else 3.6))
	var g := 4.4 if style != St.GARAGE else 0.0
	var nf := maxi(2, int(h / fh))
	var col := _style_col(style)
	var neon: Color = _pick(NEON_COLS)
	var front := _front(st)
	var base := _fit(lot.grow(-rng.randf_range(0.0, 1.0)), poly)
	if base.size.x < 8.0 or base.size.y < 8.0:
		return
	var store := style != St.GARAGE and rng.randf() < 0.85
	var bay := 3.3 if style == St.BRICK else (7.5 if style == St.GARAGE else 3.8)
	var y1 := Y + g + float(nf) * fh
	var top := y1 + 1.0
	_box(_rect_poly(base), Y, y1, _cfg(style, col, {"g": g, "store": store, "sides": _sides(base, st, front, true), "fh": fh, "bay": bay, "parapet": 1.0}), true)
	var pp := _rect_poly(base)
	if store:
		_dress_shops(base, st, Y, g, bay, neon, 0.9)
	if style == St.BRICK or style == St.DECO:
		var cc := col.lightened(0.28)
		for i in 4:
			_ledge(pp[i], pp[(i + 1) % 4], top - 0.05, 0.4, 0.45, cc, St.CONCRETE, true)
	if style == St.DECO or style == St.CONDO:
		var lc := col.lightened(0.35) if style == St.DECO else col.darkened(0.1)
		for i in 4:
			if not st[i]:
				continue
			var a := pp[i]
			var b := pp[(i + 1) % 4]
			for k in range(1, nf):
				if style == St.DECO:
					_ledge(a, b, Y + g + float(k) * fh - 0.42, 0.45, 0.07, lc, St.CONCRETE, false)
				else:
					_balcony(a, b, Y + g + float(k) * fh + 0.02, 1.2, lc)
	_roof_clutter(base.grow(-1.0), y1, rng.randi_range(2, 5), style == St.BRICK and rng.randf() < 0.45)
	if (style == St.DECO or style == St.BRICK) and not tall_ids.is_empty() and rng.randf() < 0.4:
		var a := pp[front]
		var b := pp[(front + 1) % 4]
		var d := (b - a).normalized()
		var o := -RoadGraph.perp(d)
		_blade(a.lerp(b, rng.randf_range(0.2, 0.8)), d, o, Y + g + 1.0, _pick(tall_ids), neon, minf(4.5, y1 - Y - g - 1.5))
	n_buildings += 1


## Pastel art-deco hotel with a neon fin, shopfronts and a roof sign.
func _hotel(lot: Rect2, poly: PackedVector2Array, st: Array, ocean: bool) -> void:
	var front := _front(st)
	var base := _fit(lot.grow(-rng.randf_range(1.2, 2.6)), poly)
	if base.size.x < 9.0 or base.size.y < 9.0:
		return
	var nf := rng.randi_range(4, 10) if ocean else rng.randi_range(3, 8)
	var fh := 3.2
	var g := 4.6
	var col: Color = _pick(PASTEL_COLS)
	var accent: Color = Color(0.96, 0.96, 0.94) if rng.randf() < 0.6 else _pick(PASTEL_COLS)
	var neon: Color = _pick(NEON_COLS)
	var neon2: Color = _pick(NEON_COLS)
	var bay := 3.5
	var y1 := Y + g + float(nf) * fh
	var top := y1 + 1.0
	_box(_rect_poly(base), Y, y1, _cfg(St.DECO, col, {"g": g, "store": true, "sides": _sides(base, st, front, true), "fh": fh, "bay": bay, "parapet": 1.0}), true)
	var pp := _rect_poly(base)
	_dress_shops(base, st, Y, g, bay, neon, 1.0)
	for i in 4:
		if not st[i]:
			continue
		var a := pp[i]
		var b := pp[(i + 1) % 4]
		for k in range(1, nf):
			_ledge(a, b, Y + g + float(k) * fh - 0.42, 0.45, 0.07, accent, St.CONCRETE, false)
		_ledge(a, b, top - 0.12, 0.1, 0.09, neon2, St.NEON, true, Vector2(rng.randf(), 0.0))
	var a := pp[front]
	var b := pp[(front + 1) % 4]
	var d := (b - a).normalized()
	var o := -RoadGraph.perp(d)
	var mid := a.lerp(b, 0.5)
	var fin_h := top + rng.randf_range(1.5, 3.5)
	_fin(mid, d, o, 3.2, 0.6, Y + g, fin_h, accent, St.DECO, Vector2.ZERO, false, true)
	if not tall_ids.is_empty():
		var si: int = _pick(tall_ids)
		var ink: Array = signs[si]["ink"]
		var asp := float(ink[2]) / float(ink[3])
		var sh := minf(float(nf) * fh - 1.0, 7.0)
		var sw := minf(sh * asp, 2.4)
		sh = sw / asp
		var c := mid + o * 0.68
		_sign(Vector3(c.x, Y + g + 0.6 + sh * 0.5, c.y), Vector3(-d.x, 0.0, -d.y), UP, sw, sh, si, neon, 0.0)
		for s: float in [-1.0, 1.0]:
			var p := mid + d * (1.5 * s) + o * 0.6
			_fin(p, d, o, 0.09, 0.09, Y + g + 0.3, fin_h - 0.1, neon, St.NEON, Vector2(rng.randf(), 0.0))
	if rng.randf() < 0.5 and not wide_ids.is_empty():
		_roof_sign(a, b, y1, _pick(wide_ids), neon2, minf(a.distance_to(b) * 0.6, 9.0), 2.0)
	_roof_clutter(base.grow(-1.0), y1, rng.randi_range(1, 3))
	n_buildings += 1


func _house_row(r: Rect2, poly: PackedVector2Array) -> void:
	var n := maxi(1, int(round(r.size.x / 19.5)))
	var w := r.size.x / float(n)
	var rows := 2 if r.size.y > 62.0 else 1
	var dp := r.size.y / float(rows)
	for i in n:
		for j in rows:
			var lot := Rect2(r.position.x + float(i) * w, r.position.y + float(j) * dp, w, dp)
			_house(lot, poly, _street_sides(lot, r))


func _house(lot: Rect2, poly: PackedVector2Array, st: Array) -> void:
	var front := _front(st)
	var nf := 2 if rng.randf() < 0.38 else 1
	var fh := 3.0
	var col: Color = _pick(HOUSE_COLS)
	var ns := front == 0 or front == 2
	var along := lot.size.x if ns else lot.size.y
	var deep := lot.size.y if ns else lot.size.x
	var w := minf(rng.randf_range(9.0, 13.5), along - 4.0)
	var dp := minf(rng.randf_range(8.0, 11.0), deep - 9.0)
	var setback := rng.randf_range(5.0, 7.0)
	var off := (along - w) * rng.randf_range(0.25, 0.75)
	var base: Rect2
	match front:
		0:
			base = Rect2(lot.position.x + off, lot.position.y + setback, w, dp)
		2:
			base = Rect2(lot.position.x + off, lot.end.y - setback - dp, w, dp)
		1:
			base = Rect2(lot.end.x - setback - dp, lot.position.y + off, dp, w)
		_:
			base = Rect2(lot.position.x + setback, lot.position.y + off, dp, w)
	base = _fit(base, poly, 0.5)
	if base.size.x < 6.0 or base.size.y < 6.0:
		return
	var cfg := _cfg(St.HOUSE, col, {"sides": _sides(base, st, front, false), "fh": fh, "bay": 3.2, "parapet": 0.0})
	var pp := _rect_poly(base)
	var a := pp[front]
	var b := pp[(front + 1) % 4]
	var l := a.distance_to(b)
	var d := (b - a) / l
	var o := -RoadGraph.perp(d)
	var nb := maxi(1, int(round(l / 3.2)))
	var door_bay := nb >> 1
	var garage := l >= 10.4 and door_bay + 1 < nb and rng.randf() < 0.5
	if garage:
		var s: Dictionary = cfg["sides"][front]
		s["extra"] = true
	var y1 := Y + float(nf) * fh
	_box(pp, Y, y1, cfg, false)
	var tile: Color = _pick(TILE_COLS)
	_roof(base, y1, 0.55, 0.6, tile, col, rng.randf() < 0.25, St.TILE, St.HOUSE)
	if garage:
		# driveway from the garage door to the sidewalk
		var gc := b - d * ((float(door_bay + 1) + 0.5) * (l / float(nb)))
		var reach := 0.0
		match front:
			0:
				reach = gc.y - lot.position.y
			2:
				reach = lot.end.y - gc.y
			1:
				reach = lot.end.x - gc.x
			_:
				reach = gc.x - lot.position.x
		var p0 := gc + o * 0.05 - d * 1.6
		var p1 := gc + o * 0.05 + d * 1.6
		var p2 := gc + o * (reach + 0.4) + d * 1.6
		var p3 := gc + o * (reach + 0.4) - d * 1.6
		fac.quad_to(Vector3(p0.x, Y + 0.03, p0.y), Vector3(p1.x, Y + 0.03, p1.y), Vector3(p2.x, Y + 0.03, p2.y), Vector3(p3.x, Y + 0.03, p3.y), UP,
			p0, p1, p2, p3, Color(0.60, 0.59, 0.57, float(St.CONCRETE) / 16.0), Vector2.ZERO, Vector4.ZERO)
	n_buildings += 1


func _beach_lot(lot: Rect2, poly: PackedVector2Array, st: Array, district: String) -> void:
	var roll := rng.randf()
	var ocean: bool = st[1] and lot.end.x > 700.0
	if district == "Isla Norte" and roll < 0.22:
		_house(lot, poly, st)
	elif roll < (0.64 if ocean else 0.48):
		_hotel(lot, poly, st, ocean)
	elif roll < 0.86:
		_tower(lot, poly, st, 0.0, 1.0, St.CONDO)
	else:
		_midrise(lot, poly, st, 9.0, 24.0)


func _industrial(lot: Rect2, poly: PackedVector2Array, st: Array) -> void:
	var roll := rng.randf()
	if roll < 0.68:
		_warehouse(lot, poly, st)
	elif roll < 0.86:
		_midrise(lot, poly, st, 8.0, 22.0)
	else:
		_garage(lot.grow(-3.0), poly, st)


func _warehouse(lot: Rect2, poly: PackedVector2Array, st: Array) -> void:
	var base := _fit(lot.grow(-rng.randf_range(3.0, 7.0)), poly)
	if base.size.x < 10.0 or base.size.y < 10.0:
		return
	var fh := rng.randf_range(4.6, 6.0)
	var nf := 1 if rng.randf() < 0.6 else 2
	var col: Color = _pick(SHED_COLS)
	var front := _front(st)
	var bay := rng.randf_range(5.0, 7.0)
	var y1 := Y + float(nf) * fh
	var gable := rng.randf() < 0.45
	_box(_rect_poly(base), Y, y1, _cfg(St.WAREHOUSE, col, {"sides": _sides(base, st, front, false), "fh": fh, "bay": bay, "parapet": 0.0 if gable else 0.5}), false)
	if gable:
		_roof(base, y1, 0.3, 0.22, col.lightened(0.25), col, true, St.METAL, St.WAREHOUSE)
	else:
		_roof_clutter(base.grow(-1.0), y1, rng.randi_range(1, 4))
	n_buildings += 1


func _garage(r: Rect2, poly: PackedVector2Array, st: Array) -> void:
	var base := _fit(r, poly)
	if base.size.x < 12.0 or base.size.y < 12.0:
		return
	var nf := rng.randi_range(4, 6)
	var col: Color = _pick(STONE_COLS)
	_box(_rect_poly(base), Y, Y + float(nf) * 3.0, _cfg(St.GARAGE, col, {"sides": _sides(base, st, -1, false), "fh": 3.0, "bay": 7.5, "parapet": 1.0}), false)
	_roof_clutter(base.grow(-1.0), Y + float(nf) * 3.0, 2)
	n_buildings += 1
