extends RefCounted
## Routing for the police chase: A* over the road graph and the right-hand lane polyline the
## units follow with pure pursuit.
##
## The graph is a planar set of straight edges between junctions, so a node path turns into a lane
## polyline by offsetting every edge to the right of its travel direction. Nothing here allocates
## unless a path is actually planned.

const LANE_W := 3.2            # must match RoadGraph.LANE_W
const MIN_HALF := 4.0          # a narrower carriageway cannot be turned round in, metres


## True when a police car may be routed along this edge and may count as on the asphalt on it.
## An alley has buildings on both sides and no room to turn a patrol car round, so it is not
## drivable as far as the chase is concerned; a carriageway narrower than MIN_HALF is refused for
## the same reason. Runways and taxiways only count when the goal is on the airfield.
static func usable(e: RoadGraph.Edge, runways: bool) -> bool:
	if e.kind == RoadGraph.Kind.ALLEY:
		return false
	if e.lanes > 0:
		return e.half >= MIN_HALF
	if not runways:
		return false
	return e.kind == RoadGraph.Kind.RUNWAY or e.kind == RoadGraph.Kind.TAXIWAY


## Id of the junction closest to p (xz plane), -1 when the graph is empty.
static func nearest_node(graph: RoadGraph, p: Vector3) -> int:
	if graph == null:
		return -1
	var best := -1
	var bd := 1.0e18
	for nd in graph.nodes:
		var dx: float = nd.pos.x - p.x
		var dz: float = nd.pos.y - p.z
		var d := dx * dx + dz * dz
		if d < bd:
			bd = d
			best = nd.id
	return best


static func edge_between(graph: RoadGraph, a: int, b: int) -> RoadGraph.Edge:
	if a < 0 or b < 0 or a >= graph.nodes.size() or b >= graph.nodes.size():
		return null
	for eid: int in graph.nodes[a].edges:
		var e: RoadGraph.Edge = graph.edges[eid]
		if (e.a == a and e.b == b) or (e.a == b and e.b == a):
			return e
	return null


## A* over the junctions, cost = edge length. Returns the node ids from `from` to `to`; empty
## when there is no usable route.
static func find_path(graph: RoadGraph, from: int, to: int, runways: bool) -> PackedInt32Array:
	var out := PackedInt32Array()
	if graph == null or from < 0 or to < 0 or from >= graph.nodes.size() or to >= graph.nodes.size():
		return out
	if from == to:
		out.append(from)
		return out
	var goal: Vector2 = graph.nodes[to].pos
	var open: Array[int] = [from]
	var cost := {from: 0.0}
	var came := {}
	var closed := {}
	var f := {from: goal.distance_to(graph.nodes[from].pos)}
	while not open.is_empty():
		var bi := 0
		var bf: float = f[open[0]]
		for i in range(1, open.size()):
			var fi: float = f[open[i]]
			if fi < bf:
				bf = fi
				bi = i
		var cur: int = open[bi]
		open.remove_at(bi)
		if cur == to:
			break
		closed[cur] = true
		var gc: float = cost[cur]
		for eid: int in graph.nodes[cur].edges:
			var e: RoadGraph.Edge = graph.edges[eid]
			if not usable(e, runways):
				continue
			var other: int = e.b if e.a == cur else e.a
			if closed.has(other):
				continue
			var ng: float = gc + e.length
			if cost.has(other) and ng >= float(cost[other]):
				continue
			cost[other] = ng
			f[other] = ng + goal.distance_to(graph.nodes[other].pos)
			came[other] = cur
			if not open.has(other):
				open.append(other)
	if not came.has(to):
		return out
	var node := to
	var guard := 0
	while node != from and guard <= graph.nodes.size():
		out.append(node)
		if not came.has(node):
			return PackedInt32Array()
		node = int(came[node])
		guard += 1
	if node != from:
		return PackedInt32Array()
	out.append(from)
	out.reverse()
	return out


## Distance along the edge of the perpendicular foot of p (arc length from node a).
static func project_s(e: RoadGraph.Edge, p: Vector2) -> float:
	var best_s := 0.0
	var bd := 1.0e18
	var pts := e.pts
	var acc := 0.0
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var ab := pts[i] - a
		var seg := ab.length()
		var l2 := ab.length_squared()
		var t := 0.0 if l2 < 1.0e-6 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < bd:
			bd = d
			best_s = acc + seg * t
		acc += seg
	return best_s


## Distance from p to the edge centre line, clamped to the ends of the polyline so the inside of a
## junction counts as road: every edge ends on the junction node.
static func dist_to_edge(e: RoadGraph.Edge, p: Vector2) -> float:
	var pts := e.pts
	if pts.is_empty():
		return 1.0e9
	if pts.size() == 1:
		return p.distance_to(pts[0])
	var best := 1.0e18
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var ab := pts[i] - a
		var l2 := ab.length_squared()
		var t := 0.0 if l2 < 1.0e-6 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < best:
			best = d
	return sqrt(best)


## Point of the right-hand lane of edge `e`, driven from `from_node`, at arc length s from node a.
## This is the lane centre the route uses, one lane width right of the edge centre line.
static func lane_point(graph: RoadGraph, e: RoadGraph.Edge, from_node: int, s: float) -> Vector2:
	if graph == null:
		return Vector2.ZERO
	var rev: bool = e.a != from_node
	var d: Vector2 = -e.dir if rev else e.dir
	var off: float = float(e.median) + LANE_W * 0.5
	return graph.edge_point(e, clampf(s, 0.0, e.length)) + RoadGraph.perp(d) * off


## Arc length of the point of `e` whose perpendicular foot is closest to p, measured from from_node.
static func along_from(e: RoadGraph.Edge, from_node: int, p: Vector2) -> float:
	var s := project_s(e, p)
	return s if e.a == from_node else e.length - s


## Turns a node path into the lane polyline (Vector2 world x, z), offset to the right of travel.
static func lane_path(graph: RoadGraph, path: PackedInt32Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(path.size() - 1):
		var a: int = path[i]
		var b: int = path[i + 1]
		var e := edge_between(graph, a, b)
		if e == null:
			continue
		var rev: bool = e.a != a
		var d: Vector2 = -e.dir if rev else e.dir
		var off: float = float(e.median) + LANE_W * 0.5
		var nrm := RoadGraph.perp(d)
		var last: int = e.pts.size() - 1
		var p0: Vector2 = (e.pts[last] if rev else e.pts[0]) + nrm * off
		var p1: Vector2 = (e.pts[0] if rev else e.pts[last]) + nrm * off
		# every edge contributes its own lane stub, so the out lane of one junction is joined to
		# the in lane of the next instead of jumping straight at the far end of the route
		if out.is_empty() or out[out.size() - 1].distance_squared_to(p0) > 0.0001:
			out.append(p0)
		out.append(p1)
	return out
