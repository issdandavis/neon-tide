class_name RoadMesher
extends RefCounted
## Builds the drivable city surface from the road graph: asphalt strips and junctions,
## kerbs, sidewalks, lots, medians and bridge decks, plus one static collision body.
##
## Geometry rules (2D means x, z):
##   * a strip runs along an edge between two junction polygons and never overlaps them
##   * a junction polygon is the convex hull of the strip start points of the node
##   * the sector between two neighbouring edges has a kerb corner; usable angles get a
##     fillet of radius KERB_R, which leaves a small spandrel of asphalt between the
##     sharp corner and the arc
##   * sides that belong to a city block get a kerb, a sidewalk ring and a lot; every
##     other side gets a sidewalk band along its kerb line

const Y := CityLayout.CITY_Y
const SW_H := CityLayout.SIDEWALK_H
const KERB_R := 6.0
const ARC_SEGS := 4
const DECK_T := 1.2
const PARAPET_H := 0.9
const PARAPET_T := 0.3
const RAIL_H := 0.42
const PIER_SPACING := 44.0
const MEDIAN_START := 9.0
const KERB_COL := Color(1.0, 0.0, 0.0, 1.0)
const JUNCTION_COL := Color(0.0, 0.0, 0.0, 0.5)

var graph: RoadGraph
var layout: CityLayout
var road := MeshBuilder.new()
var walk := MeshBuilder.new()
var grass := MeshBuilder.new()
var dirt := MeshBuilder.new()
var pavers := MeshBuilder.new()
var concrete := MeshBuilder.new()
var steel := MeshBuilder.new()
var col := MeshBuilder.new()
var _inner := {}
var _ext := {}
var _flags := {}


static func _p(v: Vector2, y: float) -> Vector3:
	return Vector3(v.x, y, v.y)


static func _clean(p: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for v in p:
		if out.is_empty() or out[out.size() - 1].distance_to(v) > 0.02:
			out.append(v)
	if out.size() > 1 and out[0].distance_to(out[out.size() - 1]) < 0.02:
		out.remove_at(out.size() - 1)
	return out


## Half-edge key of a side of edge k at a node (right = on the right when leaving the node).
func _side_key(nd: RoadGraph.Junction, k: int, right: bool) -> int:
	var e := graph.edges[nd.edges[k]]
	var away := 0 if e.a == nd.id else 1
	return e.id * 2 + (away if right else 1 - away)


func _is_outer_sector(nd: RoadGraph.Junction, k: int) -> bool:
	var m := nd.edges.size()
	return not _inner.has(_side_key(nd, k, true)) and not _inner.has(_side_key(nd, (k + 1) % m, false))


## Far end of the kerb line of edge k (on the given side) at the node on the other end.
func _kerb_far(nd: RoadGraph.Junction, k: int, right: bool) -> Vector2:
	var e := graph.edges[nd.edges[k]]
	var o := graph.nodes[e.b if e.a == nd.id else e.a]
	var ko := o.edges.find(e.id)
	var m := o.edges.size()
	if m == 1:
		var r := RoadGraph.perp(graph.dir_at(o, e))
		return o.pos + r * e.half * (1.0 if right else -1.0)
	return o.corners[(ko - 1 + m) % m] if right else o.corners[ko]


## Fillet of the kerb corner in sector k (between edges k and k + 1): centre, radius and
## arc points from the tangent point on edge k to the tangent point on edge k + 1.
## Same maths as RoadGraph.round_polygon, so block kerbs and spandrels line up exactly.
func _fillet(nd: RoadGraph.Junction, k: int) -> Dictionary:
	var m := nd.edges.size()
	if m < 2:
		return {}
	var j := (k + 1) % m
	var phi := wrapf(nd.angles[j] - nd.angles[k], 0.0, TAU)
	# the outside of a sharp bend gets a wide arc that keeps the road width
	var outer := m == 2 and phi > deg_to_rad(210.0)
	if phi < deg_to_rad(20.0) or phi > deg_to_rad(340.0) or (phi > deg_to_rad(172.0) and not outer):
		return {}
	var c: Vector2 = nd.corners[k]
	var ek := graph.edges[nd.edges[k]]
	var ej := graph.edges[nd.edges[j]]
	var dk := graph.dir_at(nd, ek)
	var dj := graph.dir_at(nd, ej)
	var r := ek.half + ej.half if outer else KERB_R
	var t := absf(r / tan(phi * 0.5))
	if not outer:
		var tmax := 0.45 * minf(c.distance_to(_kerb_far(nd, k, true)), c.distance_to(_kerb_far(nd, j, false)))
		if t > tmax:
			t = tmax
			r = t * tan(phi * 0.5)
	var o := c + (dk + dj).normalized() * (r / sin(phi * 0.5))
	var a0 := (c + dk * t - o).angle()
	var a1 := (c + dj * t - o).angle()
	var da := wrapf(a1 - a0, -PI, PI)
	var arc := PackedVector2Array()
	for s in ARC_SEGS + 1:
		arc.append(o + Vector2.from_angle(a0 + da * float(s) / ARC_SEGS) * r)
	return {"c": c, "o": o, "r": r, "t": t, "arc": arc, "outer": outer,
		"sk": (c - nd.pos).dot(dk) + t, "sj": (c - nd.pos).dot(dj) + t}


## Distance from the node along edge k where the kerb line of the given side begins.
func _side_start(nd: RoadGraph.Junction, k: int, right: bool) -> float:
	var m := nd.edges.size()
	if m < 2:
		return nd.starts[k]
	var sec := k if right else (k - 1 + m) % m
	if _is_outer_sector(nd, sec):
		var f := _fillet(nd, sec)
		if not f.is_empty():
			return f["sk"] if right else f["sj"]
	return nd.starts[k]


func _build_strip(e: RoadGraph.Edge) -> void:
	var na := graph.nodes[e.a]
	var nb := graph.nodes[e.b]
	var ka := na.edges.find(e.id)
	var kb := nb.edges.find(e.id)
	var s0: float = na.starts[ka]
	var s1: float = e.length - nb.starts[kb]
	_ext[e.id] = Vector2(s0, s1)
	var kind := 0
	if e.bridge:
		kind = 1
	elif e.kind == RoadGraph.Kind.RUNWAY:
		kind = 2
	elif e.kind == RoadGraph.Kind.TAXIWAY:
		kind = 3
	var flags := 0
	if kind == 0:
		if na.edges.size() >= 3:
			flags |= 1
		if nb.edges.size() >= 3:
			flags |= 2
	_flags[e.id] = flags
	if s1 - s0 < 1.0:
		return
	var segs := 1
	if e.bridge:
		segs = maxi(4, int(ceil((s1 - s0) / 12.0)))
	var c := Color(e.lanes / 3.0, e.median / 3.0, e.parking / 3.0, kind / 8.0)
	var uv2 := Vector2(s1 - s0, float(flags))
	for i in segs:
		var sa := lerpf(s0, s1, float(i) / segs)
		var sb := lerpf(s0, s1, float(i + 1) / segs)
		var pa := graph.edge_point(e, sa)
		var pb := graph.edge_point(e, sb)
		var ya := graph.edge_y(e, sa)
		var yb := graph.edge_y(e, sb)
		var la := _p(pa - e.right * e.half, ya)
		var ra := _p(pa + e.right * e.half, ya)
		var lb := _p(pb - e.right * e.half, yb)
		var rb := _p(pb + e.right * e.half, yb)
		var va := sa - s0
		var vb := sb - s0
		road.quad_to(la, lb, rb, ra, Vector3.UP, Vector2(-e.half, va), Vector2(-e.half, vb), Vector2(e.half, vb), Vector2(e.half, va), c, uv2)
		col.quad_to(la, lb, rb, ra, Vector3.UP)


## Flat triangle facing up.
func _tri_up(mb: MeshBuilder, a: Vector2, b: Vector2, c: Vector2, col := Color.WHITE) -> void:
	if (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y) < 0.0:
		var t := b
		b = c
		c = t
	mb.tri(_p(a, Y), _p(b, Y), _p(c, Y), a, b, c, col)


func _build_junction(nd: RoadGraph.Junction) -> void:
	var m := nd.edges.size()
	if m < 2:
		return
	var pts := PackedVector2Array()
	for k in m:
		var e := graph.edges[nd.edges[k]]
		var d := graph.dir_at(nd, e)
		var r := RoadGraph.perp(d)
		var s: float = nd.starts[k]
		pts.append(nd.pos + d * s - r * e.half)
		pts.append(nd.pos + d * s + r * e.half)
		if m >= 3:
			pts.append(nd.corners[k])
	var hull := _clean(Geometry2D.convex_hull(pts))
	if hull.size() >= 3 and absf(RoadGraph.signed_area(hull)) > 0.5:
		road.polygon(hull, Y, JUNCTION_COL)
		col.polygon(hull, Y)
	for k in m:
		var f := _fillet(nd, k)
		if f.is_empty():
			continue
		# spandrel between the sharp kerb corner and the arc; on the outside of a bend
		# the asphalt is the whole sector inside the arc instead
		var arc: PackedVector2Array = f["arc"]
		var centre: Vector2 = f["o"] if f["outer"] else f["c"]
		road.fan(centre, arc, Y, JUNCTION_COL)
		col.fan(centre, arc, Y)
		if f["outer"]:
			# close the gap between the arc's radii and the strip ends
			var j := (k + 1) % m
			var ek := graph.edges[nd.edges[k]]
			var ej := graph.edges[nd.edges[j]]
			var dk := graph.dir_at(nd, ek)
			var dj := graph.dir_at(nd, ej)
			var pk := nd.pos + dk * nd.starts[k] + RoadGraph.perp(dk) * ek.half
			var pj := nd.pos + dj * nd.starts[j] - RoadGraph.perp(dj) * ej.half
			var last := arc[arc.size() - 1]
			_tri_up(road, centre, arc[0], pk, JUNCTION_COL)
			_tri_up(col, centre, arc[0], pk)
			_tri_up(road, centre, last, pj, JUNCTION_COL)
			_tri_up(col, centre, last, pj)


func _build_block(b: Dictionary) -> void:
	var p := _clean(b["poly"])
	if p.size() < 3:
		return
	if RoadGraph.signed_area(p) < 0.0:
		p.reverse()
	var pr := RoadGraph.round_polygon(p, KERB_R, ARC_SEGS)
	var sw: float = b["sidewalk"]
	var q := RoadGraph.inset_polygon(pr, sw)
	b["kerb"] = pr
	b["lot_poly"] = q
	var y := Y + SW_H
	var n := pr.size()
	var cum := 0.0
	for i in n:
		var j := (i + 1) % n
		var a := pr[i]
		var c := pr[j]
		var l := a.distance_to(c)
		if l < 0.01:
			continue
		var out := -RoadGraph.perp((c - a) / l)
		walk.quad_to(_p(a, Y), _p(c, Y), _p(c, y), _p(a, y), Vector3(out.x, 0.0, out.y),
			Vector2(cum, 0.0), Vector2(cum + l, 0.0), Vector2(cum + l, SW_H), Vector2(cum, SW_H), KERB_COL)
		walk.quad_to(_p(a, y), _p(c, y), _p(q[j], y), _p(q[i], y), Vector3.UP,
			Vector2(cum, 0.0), Vector2(cum + l, 0.0), Vector2(cum + l, sw), Vector2(cum, sw))
		col.quad_to(_p(a, y), _p(c, y), _p(q[j], y), _p(q[i], y), Vector3.UP)
		cum += l
	var lot: String = b["lot"]
	var mb := grass if lot == "grass" else (dirt if lot == "dirt" else pavers)
	mb.polygon(q, y)
	col.polygon(q, y)


## Sidewalk band between a kerb polyline and its offset (the sidewalk lies on the left of
## the travel direction), with a kerb face towards the road on the right.
func _band(pts: PackedVector2Array, offs: PackedVector2Array, ys: PackedFloat32Array, drop: float) -> void:
	var cum := 0.0
	for i in pts.size() - 1:
		var a := pts[i]
		var b := pts[i + 1]
		var l := a.distance_to(b)
		if l < 0.01:
			continue
		var out := RoadGraph.perp((b - a) / l)
		var ya := ys[i]
		var yb := ys[i + 1]
		walk.quad_to(_p(a, ya - drop), _p(b, yb - drop), _p(b, yb), _p(a, ya), Vector3(out.x, 0.0, out.y),
			Vector2(cum, 0.0), Vector2(cum + l, 0.0), Vector2(cum + l, drop), Vector2(cum, drop), KERB_COL)
		var wa := a.distance_to(offs[i])
		var wb := b.distance_to(offs[i + 1])
		walk.quad_to(_p(a, ya), _p(b, yb), _p(offs[i + 1], yb), _p(offs[i], ya), Vector3.UP,
			Vector2(cum, 0.0), Vector2(cum + l, 0.0), Vector2(cum + l, wb), Vector2(cum, wa))
		col.quad_to(_p(a, ya), _p(b, yb), _p(offs[i + 1], yb), _p(offs[i], ya), Vector3.UP)
		cum += l


## Sidewalks for every road side that has no city block behind it.
func _build_outer() -> void:
	for e in graph.edges:
		if _inner.has(e.id * 2) and _inner.has(e.id * 2 + 1):
			continue
		var na := graph.nodes[e.a]
		var nb := graph.nodes[e.b]
		var ka := na.edges.find(e.id)
		var kb := nb.edges.find(e.id)
		var ext: Vector2 = _ext.get(e.id, Vector2(0.0, e.length))
		var segs := 1
		if e.bridge:
			segs = maxi(4, int(ceil((ext.y - ext.x) / 12.0)))
		for side in 2:
			if _inner.has(e.id * 2 + side):
				continue
			var sig := 1.0 if side == 0 else -1.0
			var sa: float
			var sb: float
			if side == 0:
				sa = e.length - _side_start(nb, kb, false)
				sb = _side_start(na, ka, true)
			else:
				sa = _side_start(na, ka, false)
				sb = e.length - _side_start(nb, kb, true)
			if absf(sb - sa) < 0.5:
				continue
			var pts := PackedVector2Array()
			var offs := PackedVector2Array()
			var ys := PackedFloat32Array()
			for i in segs + 1:
				var s := lerpf(sa, sb, float(i) / segs)
				var c := graph.edge_point(e, s) + e.right * (sig * e.half)
				pts.append(c)
				offs.append(c + e.right * (sig * e.sidewalk))
				ys.append(graph.edge_y(e, s) + SW_H)
			_band(pts, offs, ys, 0.6 if e.bridge else SW_H)
	for nd in graph.nodes:
		_build_outer_sectors(nd)


func _build_outer_sectors(nd: RoadGraph.Junction) -> void:
	var m := nd.edges.size()
	var y := Y + SW_H
	if m == 1:
		var e := graph.edges[nd.edges[0]]
		var r := RoadGraph.perp(graph.dir_at(nd, e))
		var a := nd.pos + r * e.half
		var b := nd.pos - r * e.half
		_band(PackedVector2Array([a, b]), PackedVector2Array([a + r * e.sidewalk, b - r * e.sidewalk]), PackedFloat32Array([y, y]), SW_H)
		return
	for k in m:
		if not _is_outer_sector(nd, k):
			continue
		var j := (k + 1) % m
		var ek := graph.edges[nd.edges[k]]
		var ej := graph.edges[nd.edges[j]]
		var dk := graph.dir_at(nd, ek)
		var dj := graph.dir_at(nd, ej)
		var rk := RoadGraph.perp(dk)
		var rj := RoadGraph.perp(dj)
		var f := _fillet(nd, k)
		var pts := PackedVector2Array()
		var offs := PackedVector2Array()
		var ys := PackedFloat32Array()
		if f.is_empty():
			var c: Vector2 = nd.corners[k]
			var mit := (rk - rj).normalized()
			var sk: float = nd.starts[k]
			var sj: float = nd.starts[j]
			pts.append(nd.pos + dk * sk + rk * ek.half)
			pts.append(c)
			pts.append(nd.pos + dj * sj - rj * ej.half)
			offs.append(pts[0] + rk * ek.sidewalk)
			offs.append(c + mit * (maxf(ek.sidewalk, ej.sidewalk) / maxf(mit.dot(rk), 0.3)))
			offs.append(pts[2] - rj * ej.sidewalk)
			ys = PackedFloat32Array([y, y, y])
		else:
			var arc: PackedVector2Array = f["arc"]
			var o: Vector2 = f["o"]
			var r: float = f["r"]
			for i in arc.size():
				var sw := lerpf(ek.sidewalk, ej.sidewalk, float(i) / float(arc.size() - 1))
				pts.append(arc[i])
				# the sidewalk lies inside the arc, or outside it on the outside of a bend
				offs.append(o + (arc[i] - o).normalized() * (r + sw if f["outer"] else r - sw))
				ys.append(y)
			if f["outer"]:
				pts.reverse()
				offs.reverse()
				ys.reverse()
		_band(pts, offs, ys, SW_H)


func _wall(mb: MeshBuilder, p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, toward: Vector3, ulen: float, vlen: float) -> void:
	mb.quad_to(p0, p1, p2, p3, toward, Vector2(0.0, 0.0), Vector2(ulen, 0.0), Vector2(ulen, vlen), Vector2(0.0, vlen))


## Box with half extents h along the orthonormal axes (ax, ay, az); UVs in metres.
func _box(mb: MeshBuilder, c: Vector3, ax: Vector3, ay: Vector3, az: Vector3, h: Vector3, collide := false) -> void:
	if ax.cross(ay).dot(az) < 0.0:
		az = -az
	var axes: Array[Vector3] = [ax, ay, az]
	var hs: Array[float] = [h.x, h.y, h.z]
	for i in 3:
		var a := axes[i]
		var b := axes[(i + 1) % 3]
		var ha := hs[i]
		var hb := hs[(i + 1) % 3]
		var o := c + a * ha + b * hb
		var n := a.cross(b)
		var p0 := o
		var p1 := o - a * (2.0 * ha)
		var p2 := o - a * (2.0 * ha) - b * (2.0 * hb)
		var p3 := o - b * (2.0 * hb)
		_wall(mb, p0, p1, p2, p3, n, 2.0 * ha, 2.0 * hb)
		_wall(mb, p0, p3, p2, p1, -n, 2.0 * hb, 2.0 * ha)
		if collide:
			_wall(col, p0, p1, p2, p3, n, 2.0 * ha, 2.0 * hb)
			_wall(col, p0, p3, p2, p1, -n, 2.0 * hb, 2.0 * ha)


func _build_median(e: RoadGraph.Edge) -> void:
	var ext: Vector2 = _ext.get(e.id, Vector2(0.0, e.length))
	var rgt := Vector3(e.right.x, 0.0, e.right.y)
	var up := Vector3.UP
	if e.bridge:
		var segs := maxi(4, int(ceil((ext.y - ext.x) / 12.0)))
		var h := 0.8
		for i in segs:
			var sa := lerpf(ext.x, ext.y, float(i) / segs)
			var sb := lerpf(ext.x, ext.y, float(i + 1) / segs)
			var ca := graph.edge_point(e, sa)
			var cb := graph.edge_point(e, sb)
			var ya := graph.edge_y(e, sa)
			var yb := graph.edge_y(e, sb)
			for sig: float in [-1.0, 1.0]:
				var a := _p(ca + e.right * (sig * e.median), ya)
				var b := _p(cb + e.right * (sig * e.median), yb)
				_wall(concrete, a, b, b + up * h, a + up * h, rgt * sig, sb - sa, h)
				_wall(col, a, b, b + up * h, a + up * h, rgt * sig, sb - sa, h)
			var la := _p(ca - e.right * e.median, ya + h)
			var lb := _p(cb - e.right * e.median, yb + h)
			var ra := _p(ca + e.right * e.median, ya + h)
			var rb := _p(cb + e.right * e.median, yb + h)
			_wall(concrete, la, lb, rb, ra, up, sb - sa, 2.0 * e.median)
			_wall(col, la, lb, rb, ra, up, sb - sa, 2.0 * e.median)
		return
	var flags: int = _flags.get(e.id, 0)
	var ma := ext.x + (MEDIAN_START if flags & 1 else 3.0)
	var mb := ext.y - (MEDIAN_START if flags & 2 else 3.0)
	if mb - ma < 2.0 * e.median + 1.0:
		return
	var poly := PackedVector2Array()
	for i in 7:
		var a := PI * i / 6.0
		poly.append(graph.edge_point(e, ma + e.median - e.median * sin(a)) + e.right * (e.median * cos(a)))
	for i in 7:
		var a := PI * i / 6.0
		poly.append(graph.edge_point(e, mb - e.median + e.median * sin(a)) - e.right * (e.median * cos(a)))
	if RoadGraph.signed_area(poly) < 0.0:
		poly.reverse()
	var inner := RoadGraph.inset_polygon(poly, 0.22)
	var y := Y + SW_H
	var cum := 0.0
	for i in poly.size():
		var j := (i + 1) % poly.size()
		var a := poly[i]
		var c := poly[j]
		var l := a.distance_to(c)
		if l < 0.01:
			continue
		var out := -RoadGraph.perp((c - a) / l)
		walk.quad_to(_p(a, Y), _p(c, Y), _p(c, y), _p(a, y), Vector3(out.x, 0.0, out.y),
			Vector2(cum, 0.0), Vector2(cum + l, 0.0), Vector2(cum + l, SW_H), Vector2(cum, SW_H), KERB_COL)
		walk.quad_to(_p(a, y), _p(c, y), _p(inner[j], y), _p(inner[i], y), Vector3.UP,
			Vector2(cum, 0.0), Vector2(cum + l, 0.0), Vector2(cum + l, 0.22), Vector2(cum, 0.22))
		col.quad_to(_p(a, Y), _p(c, Y), _p(c, y), _p(a, y), Vector3(out.x, 0.0, out.y))
		cum += l
	grass.polygon(inner, y)
	col.polygon(poly, y)


func _build_bridge(e: RoadGraph.Edge) -> void:
	var ext: Vector2 = _ext.get(e.id, Vector2(0.0, e.length))
	var segs := maxi(4, int(ceil((ext.y - ext.x) / 12.0)))
	var hw := e.half + e.sidewalk
	var fwd := Vector3(e.dir.x, 0.0, e.dir.y)
	var rgt := Vector3(e.right.x, 0.0, e.right.y)
	var up := Vector3.UP
	var top := SW_H + PARAPET_H
	for i in segs:
		var sa := lerpf(ext.x, ext.y, float(i) / segs)
		var sb := lerpf(ext.x, ext.y, float(i + 1) / segs)
		var ca := graph.edge_point(e, sa)
		var cb := graph.edge_point(e, sb)
		var ya := graph.edge_y(e, sa)
		var yb := graph.edge_y(e, sb)
		var sl := sb - sa
		var mid := (ca + cb) * 0.5
		var ground := layout.height_at(mid.x, mid.y)
		var under := minf(ya, yb) - DECK_T
		var lo := maxf(under, ground - 0.6)
		for sig: float in [-1.0, 1.0]:
			var oa := _p(ca + e.right * (sig * hw), ya)
			var ob := _p(cb + e.right * (sig * hw), yb)
			var ia := _p(ca + e.right * (sig * (hw - PARAPET_T)), ya)
			var ib := _p(cb + e.right * (sig * (hw - PARAPET_T)), yb)
			_wall(concrete, Vector3(oa.x, lo, oa.z), Vector3(ob.x, lo, ob.z), ob + up * top, oa + up * top, rgt * sig, sl, ya + top - lo)
			_wall(concrete, ia + up * top, ib + up * top, ob + up * top, oa + up * top, up, sl, PARAPET_T)
			_wall(concrete, ia, ib, ib + up * PARAPET_H, ia + up * PARAPET_H, -rgt * sig, sl, PARAPET_H)
			_wall(col, ia, ib, ib + up * PARAPET_H, ia + up * PARAPET_H, -rgt * sig, sl, PARAPET_H)
			# steel hand rail on the parapet
			var ro := rgt * (sig * (hw - PARAPET_T * 0.5))
			var ra := Vector3(ca.x, ya + top + RAIL_H, ca.y) + ro
			var rb := Vector3(cb.x, yb + top + RAIL_H, cb.y) + ro
			var rd := (rb - ra).normalized()
			var rs := rd.cross(up).normalized()
			_box(steel, (ra + rb) * 0.5, rd, up, rs, Vector3(ra.distance_to(rb) * 0.5, 0.035, 0.035))
			_box(steel, Vector3(ca.x, ya + top + RAIL_H * 0.5, ca.y) + ro, fwd, up, rgt, Vector3(0.035, RAIL_H * 0.5, 0.035))
			_box(steel, Vector3(cb.x, yb + top + RAIL_H * 0.5, cb.y) + ro, fwd, up, rgt, Vector3(0.035, RAIL_H * 0.5, 0.035))
		if ground < under - 0.2:
			var la := _p(ca - e.right * hw, ya - DECK_T)
			var lb := _p(cb - e.right * hw, yb - DECK_T)
			var ra2 := _p(ca + e.right * hw, ya - DECK_T)
			var rb2 := _p(cb + e.right * hw, yb - DECK_T)
			_wall(concrete, la, lb, rb2, ra2, Vector3.DOWN, sl, 2.0 * hw)
	# piers over the water
	var span := e.length - 2.0 * RoadGraph.BRIDGE_FLAT
	var n := maxi(1, int(round(span / PIER_SPACING)))
	for i in n:
		var s := RoadGraph.BRIDGE_FLAT + span * (i + 0.5) / n
		var c := graph.edge_point(e, s)
		if layout.height_at(c.x, c.y) > -0.5:
			continue
		var y := graph.edge_y(e, s) - DECK_T
		if y < 1.0:
			continue
		_box(concrete, Vector3(c.x, (y - 11.0) * 0.5, c.y), fwd, up, rgt, Vector3(1.3, (y + 11.0) * 0.5, hw - 2.4), true)
		_box(concrete, Vector3(c.x, y - 0.6, c.y), fwd, up, rgt, Vector3(2.0, 0.6, hw - 0.6))


func _road_material() -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/road.gdshader")
	mat.set_shader_parameter("asphalt_tex", Tex.get_tex("asphalt", Color(0.12, 0.12, 0.13)))
	mat.set_shader_parameter("asphalt_n", Tex.get_tex("asphalt_n", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("noise_tex", Tex.get_tex("noise_rgba", Color(0.5, 0.5, 0.5, 0.5)))
	return mat


func _ground_material(kind: int, tex: String, fallback: Color) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/ground.gdshader")
	mat.set_shader_parameter("kind", kind)
	mat.set_shader_parameter("tex_a", Tex.get_tex(tex, fallback))
	mat.set_shader_parameter("tex_n", Tex.get_tex(tex + "_n", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("noise_tex", Tex.get_tex("noise_rgba", Color(0.5, 0.5, 0.5, 0.5)))
	return mat


func _add(parent: Node3D, node_name: String, mb: MeshBuilder, mat: Material, shadows := true) -> void:
	if mb.is_empty():
		return
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mb.to_mesh()
	mi.material_override = mat
	if not shadows:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


## Concrete quays south of the waterfront road: the port apron and the marina promenade, each
## with a wall down into the water.
func _build_quay() -> void:
	var y := CityLayout.CITY_Y - 0.01
	var z0 := 195.4
	var z1 := 312.0
	for seg: Array in [[-1380.0, -880.0], [-520.0, -215.0]]:
		var x0: float = seg[0]
		var x1: float = seg[1]
		var n := int(ceil((x1 - x0) / 20.0))
		for i in n:
			var xa := lerpf(x0, x1, float(i) / n)
			var xb := lerpf(x0, x1, float(i + 1) / n)
			var a := Vector3(xa, y, z0)
			var b := Vector3(xa, y, z1)
			var c := Vector3(xb, y, z1)
			var d := Vector3(xb, y, z0)
			pavers.quad_to(a, b, c, d, Vector3.UP, Vector2(xa, z0), Vector2(xa, z1), Vector2(xb, z1), Vector2(xb, z0))
			col.quad_to(a, b, c, d, Vector3.UP)
			var a0 := Vector3(xa, -4.0, z1)
			var c0 := Vector3(xb, -4.0, z1)
			concrete.quad_to(a0, c0, c, b, Vector3(0.0, 0.0, 1.0), Vector2(xa, -4.0), Vector2(xb, -4.0), Vector2(xb, y), Vector2(xa, y))
			col.quad_to(a0, c0, c, b, Vector3(0.0, 0.0, 1.0))


## Builds all road geometry under the parent.
func build(parent: Node3D, city_layout: CityLayout) -> void:
	layout = city_layout
	graph = layout.graph
	for b in layout.blocks:
		var fn: Array = b["nodes"]
		var fe: Array = b["edges"]
		for i in fe.size():
			var e := graph.edges[fe[i]]
			_inner[e.id * 2 + (0 if e.a == fn[i] else 1)] = true
	for e in graph.edges:
		_build_strip(e)
	for nd in graph.nodes:
		_build_junction(nd)
	for b in layout.blocks:
		_build_block(b)
	_build_outer()
	_build_quay()
	for e in graph.edges:
		if e.bridge:
			_build_bridge(e)
		if e.median > 0.2:
			_build_median(e)
	_add(parent, "Roads", road, _road_material(), false)
	_add(parent, "Sidewalks", walk, _ground_material(0, "concrete", Color(0.55, 0.55, 0.53)), false)
	_add(parent, "LotsGrass", grass, _ground_material(1, "grass", Color(0.07, 0.16, 0.03)), false)
	_add(parent, "LotsDirt", dirt, _ground_material(2, "sand", Color(0.45, 0.36, 0.26)), false)
	_add(parent, "LotsPavers", pavers, _ground_material(3, "concrete", Color(0.5, 0.5, 0.5)), false)
	_add(parent, "Concrete", concrete, _ground_material(4, "concrete", Color(0.55, 0.55, 0.53)))
	if not steel.is_empty():
		var sm := StandardMaterial3D.new()
		sm.albedo_color = Color(0.30, 0.32, 0.35)
		sm.metallic = 0.85
		sm.roughness = 0.38
		_add(parent, "Rails", steel, sm)
	if not col.is_empty():
		var body := StaticBody3D.new()
		body.name = "CityBody"
		body.collision_layer = Game.LAYER_WORLD
		body.collision_mask = 0
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(col.faces())
		var cs := CollisionShape3D.new()
		cs.shape = shape
		body.add_child(cs)
		parent.add_child(body)
	print("roads: %d strips, %d nodes, %d blocks, %d collision tris" % [graph.edges.size(), graph.nodes.size(), layout.blocks.size(), col.indices.size() / 3])
