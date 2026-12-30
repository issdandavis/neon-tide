class_name RoadGraph
extends RefCounted
## Planar road network: nodes (junctions) and edges (road segments).
## All 2D maths uses Vector2(x, z). For a travel direction d, "right" is perp(d) = (-d.y, d.x).

enum Kind { STREET, AVENUE, BOULEVARD, BRIDGE, RUNWAY, TAXIWAY, ALLEY }

const LANE_W := 3.2
const BRIDGE_FLAT := 24.0     # metres of level deck at each end of a bridge


class Junction:
	var id := 0
	var pos := Vector2.ZERO
	var y := 0.0
	var edges: Array[int] = []          # incident edge ids, sorted by ascending direction angle
	var angles: Array[float] = []       # direction angle of each incident edge
	var corners: Array[Vector2] = []    # corners[k] = kerb corner between edges[k] and edges[k + 1] (CCW)
	var starts: Array[float] = []       # distance from the node where each edge's strip begins
	var signalized := false
	var phase := 0.0
	var district := ""


class Edge:
	var id := 0
	var a := -1
	var b := -1
	var kind := 0
	var half := 5.4            # carriageway half width (kerb to kerb)
	var lanes := 1             # lanes per direction
	var median := 0.0          # half width of the central median
	var parking := 2.2         # parking lane width (0 = none)
	var sidewalk := 3.5
	var pts := PackedVector2Array()
	var ys := PackedFloat32Array()
	var length := 0.0
	var rise := 0.0            # bridge arch height
	var name := ""
	var speed := 13.0
	var bridge := false
	var dir := Vector2.RIGHT   # unit direction a -> b
	var right := Vector2.DOWN


var nodes: Array[Junction] = []
var edges: Array[Edge] = []
var _grid := {}


static func perp(d: Vector2) -> Vector2:
	return Vector2(-d.y, d.x)


static func signed_area(p: PackedVector2Array) -> float:
	var a := 0.0
	var n := p.size()
	for i in n:
		var q := p[(i + 1) % n]
		a += p[i].x * q.y - q.x * p[i].y
	return a * 0.5


## Offset a positive-area polygon inwards by dist (mitred).
static func inset_polygon(p: PackedVector2Array, dist: float) -> PackedVector2Array:
	var n := p.size()
	var out := PackedVector2Array()
	out.resize(n)
	for i in n:
		var p0 := p[(i - 1 + n) % n]
		var p1 := p[i]
		var p2 := p[(i + 1) % n]
		var d1 := (p1 - p0).normalized()
		var d2 := (p2 - p1).normalized()
		var n1 := perp(d1)
		var n2 := perp(d2)
		var m := n1 + n2
		var ml := m.length()
		if ml < 1e-4:
			out[i] = p1 + n1 * dist
			continue
		m /= ml
		out[i] = p1 + m * (dist / maxf(m.dot(n1), 0.3))
	return out


## Round the corners of a polygon. Nearly straight corners stay single vertices, so two
## polygons derived from each other keep matching vertex counts.
static func round_polygon(p: PackedVector2Array, radius: float, segs := 4) -> PackedVector2Array:
	var n := p.size()
	var out := PackedVector2Array()
	for i in n:
		var p0 := p[(i - 1 + n) % n]
		var p1 := p[i]
		var p2 := p[(i + 1) % n]
		var d1 := p0 - p1
		var d2 := p2 - p1
		var l1 := d1.length()
		var l2 := d2.length()
		if l1 < 1e-4 or l2 < 1e-4:
			out.append(p1)
			continue
		d1 /= l1
		d2 /= l2
		var ang := acos(clampf(d1.dot(d2), -1.0, 1.0))
		if ang > deg_to_rad(172.0) or ang < deg_to_rad(20.0) or radius < 0.05:
			out.append(p1)
			continue
		var t := radius / tan(ang * 0.5)
		var tmax := 0.45 * minf(l1, l2)
		var r := radius
		if t > tmax:
			t = tmax
			r = t * tan(ang * 0.5)
		var a := p1 + d1 * t
		var b := p1 + d2 * t
		var c := p1 + (d1 + d2).normalized() * (r / sin(ang * 0.5))
		var a0 := atan2(a.y - c.y, a.x - c.x)
		var a1 := atan2(b.y - c.y, b.x - c.x)
		var da := wrapf(a1 - a0, -PI, PI)
		for s in segs + 1:
			var aa := a0 + da * float(s) / float(segs)
			out.append(c + Vector2(cos(aa), sin(aa)) * r)
	return out


func add_node(p: Vector2, y: float) -> int:
	var key := Vector2i(roundi(p.x), roundi(p.y))
	if _grid.has(key):
		return _grid[key]
	var nd := Junction.new()
	nd.id = nodes.size()
	nd.pos = p
	nd.y = y
	nodes.append(nd)
	_grid[key] = nd.id
	return nd.id


func find_node(p: Vector2) -> int:
	var key := Vector2i(roundi(p.x), roundi(p.y))
	return _grid.get(key, -1)


func add_edge(a: int, b: int, kind: int, pts := PackedVector2Array(), rise := 0.0) -> int:
	var e := Edge.new()
	e.id = edges.size()
	e.a = a
	e.b = b
	e.kind = kind
	e.rise = rise
	e.bridge = kind == Kind.BRIDGE
	match kind:
		Kind.STREET:
			e.lanes = 1
			e.parking = 2.2
			e.sidewalk = 3.5
			e.speed = 11.0
		Kind.AVENUE:
			e.lanes = 2
			e.parking = 2.2
			e.sidewalk = 4.0
			e.speed = 15.0
		Kind.BOULEVARD:
			e.lanes = 2
			e.median = 1.5
			e.parking = 0.0
			e.sidewalk = 5.0
			e.speed = 15.0
		Kind.BRIDGE:
			e.lanes = 2
			e.median = 0.5
			e.parking = 0.0
			e.sidewalk = 2.2
			e.speed = 22.0
		Kind.ALLEY:
			e.lanes = 1
			e.parking = 0.0
			e.sidewalk = 0.0
			e.speed = 6.0
		_:
			e.lanes = 0
			e.parking = 0.0
			e.sidewalk = 0.0
	e.half = e.median + e.lanes * LANE_W + e.parking
	if pts.size() < 2:
		pts = PackedVector2Array([nodes[a].pos, nodes[b].pos])
	e.pts = pts
	var total := 0.0
	for i in range(1, pts.size()):
		total += pts[i - 1].distance_to(pts[i])
	e.length = total
	e.dir = (pts[pts.size() - 1] - pts[0]).normalized()
	e.right = perp(e.dir)
	edges.append(e)
	nodes[a].edges.append(e.id)
	nodes[b].edges.append(e.id)
	return e.id


func dir_at(nd: Junction, e: Edge) -> Vector2:
	return _edge_dir(nd, e)


func _edge_dir(nd: Junction, e: Edge) -> Vector2:
	var other := e.pts[1] if e.a == nd.id else e.pts[e.pts.size() - 2]
	return (other - nd.pos).normalized()


## Height of an edge's centre line at distance s from node a.
func edge_y(e: Edge, s: float) -> float:
	if not e.bridge:
		return nodes[e.a].y
	var span := e.length - 2.0 * BRIDGE_FLAT
	if span <= 1.0:
		return nodes[e.a].y
	var t := clampf((s - BRIDGE_FLAT) / span, 0.0, 1.0)
	var sn := sin(PI * t)
	return nodes[e.a].y + e.rise * sn * sn


func edge_point(e: Edge, s: float) -> Vector2:
	if e.pts.size() == 2:
		return e.pts[0] + e.dir * s
	var acc := 0.0
	for i in range(1, e.pts.size()):
		var seg := e.pts[i - 1].distance_to(e.pts[i])
		if acc + seg >= s:
			return e.pts[i - 1].lerp(e.pts[i], (s - acc) / maxf(seg, 0.001))
		acc += seg
	return e.pts[e.pts.size() - 1]


## Sorts incident edges and computes junction corners and strip start distances.
func finalize() -> void:
	for nd in nodes:
		var m := nd.edges.size()
		if m == 0:
			continue
		var dirs: Array[Vector2] = []
		var angs: Array[float] = []
		for eid in nd.edges:
			var d := _edge_dir(nd, edges[eid])
			dirs.append(d)
			angs.append(atan2(d.y, d.x))
		var order := Array(range(m))
		order.sort_custom(func(i: int, j: int) -> bool: return angs[i] < angs[j])
		var sorted_ids: Array[int] = []
		var sorted_dirs: Array[Vector2] = []
		var sorted_angs: Array[float] = []
		for k: int in order:
			sorted_ids.append(nd.edges[k])
			sorted_dirs.append(dirs[k])
			sorted_angs.append(angs[k])
		nd.edges = sorted_ids
		nd.angles = sorted_angs
		nd.corners.resize(m)
		nd.starts.resize(m)
		if m == 1:
			nd.corners[0] = nd.pos + sorted_dirs[0] * (edges[sorted_ids[0]].half + 1.0)
			nd.starts[0] = 0.0
			continue
		var a_right: Array[float] = []
		var a_left: Array[float] = []
		a_right.resize(m)
		a_left.resize(m)
		for k in m:
			var j := (k + 1) % m
			var ei := edges[sorted_ids[k]]
			var ej := edges[sorted_ids[j]]
			var phi := wrapf(sorted_angs[j] - sorted_angs[k], 0.0, TAU)
			var ai := 0.0
			var aj := 0.0
			var s := sin(phi)
			if absf(s) > 0.02:
				ai = (ej.half + ei.half * cos(phi)) / s
				aj = (ei.half + ej.half * cos(phi)) / s
			var lim_i := 0.45 * ei.length
			var lim_j := 0.45 * ej.length
			ai = clampf(ai, -lim_i, lim_i)
			aj = clampf(aj, -lim_j, lim_j)
			nd.corners[k] = nd.pos + sorted_dirs[k] * ai + perp(sorted_dirs[k]) * ei.half
			a_right[k] = ai
			a_left[j] = aj
		for k in m:
			if m == 2:
				nd.starts[k] = maxf(a_right[k], a_left[k])
			else:
				# never closer than the road's own half width: strips then never overlap
				nd.starts[k] = maxf(edges[sorted_ids[k]].half, maxf(a_right[k], a_left[k]))
		nd.signalized = m >= 3
		nd.phase = fposmod(nd.pos.x * 0.013 + nd.pos.y * 0.007, 1.0)


## Finds the bounded faces of the planar graph (city blocks).
## Returns an Array of Dictionaries with keys poly, nodes, edges.
func compute_faces() -> Array:
	var faces: Array = []
	var visited := {}
	for e in edges:
		for dir in 2:
			var start_key := e.id * 2 + dir
			if visited.has(start_key):
				continue
			var poly := PackedVector2Array()
			var fnodes: Array[int] = []
			var fedges: Array[int] = []
			var cur_e := e.id
			var cur_dir := dir
			var guard := 0
			while not visited.has(cur_e * 2 + cur_dir) and guard < 2000:
				visited[cur_e * 2 + cur_dir] = true
				var ce := edges[cur_e]
				var u := ce.a if cur_dir == 0 else ce.b
				var v := ce.b if cur_dir == 0 else ce.a
				var nu := nodes[u]
				var ku := nu.edges.find(cur_e)
				if nu.edges.size() == 1:
					# dead end: the kerb wraps around the end of the road
					var du := (nu.pos - nodes[v].pos).normalized()
					var hw := edges[cur_e].half
					poly.append(nu.pos + perp(du) * hw)
					poly.append(nu.pos - perp(du) * hw)
				else:
					# corner between the incoming edge (index ku + 1) and the outgoing one (ku)
					poly.append(nu.corners[ku])
				fnodes.append(u)
				fedges.append(cur_e)
				var nv := nodes[v]
				var kv := nv.edges.find(cur_e)
				var next_e := nv.edges[(kv - 1 + nv.edges.size()) % nv.edges.size()]
				cur_dir = 0 if edges[next_e].a == v else 1
				cur_e = next_e
				guard += 1
			if poly.size() >= 3 and signed_area(poly) > 200.0:
				faces.append({"poly": poly, "nodes": fnodes, "edges": fedges})
	return faces


## Nearest edge to a point (brute force; fine for HUD / spawn queries).
func nearest_edge(p: Vector2) -> Edge:
	var best: Edge = null
	var bd := 1e18
	for e in edges:
		var q := e.pts[0]
		var ab := e.pts[e.pts.size() - 1] - q
		var t := clampf((p - q).dot(ab) / maxf(ab.length_squared(), 0.001), 0.0, 1.0)
		var d := p.distance_squared_to(q + ab * t)
		if d < bd:
			bd = d
			best = e
	return best
