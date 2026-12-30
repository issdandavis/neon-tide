extends RefCounted
## Sidewalk geometry and routing for the pedestrian system.
##
## A pedestrian walks the sidewalk band of one road edge at a time. The walkable part of an edge
## stops TRIM metres short of each junction, so nobody cuts through the middle of a crossing; the
## step from one edge to the next is the straight line between those two sidewalk ends, which is
## the crosswalk. Every point a pedestrian can stand on is therefore either on a sidewalk band or
## between two of them across a junction, never inside a block.
##
## Edge e's sidewalk on side s (+1 right of the a -> b direction, -1 left) runs from the kerb at
##   edge_point(e, s_along) + s * e.right * (e.half + off)
## and the band people walk in starts behind the street furniture (bollards and meters 0.4..0.45 m
## from the kerb, hydrants, trees, mailboxes and planters 0.6..0.8 m, benches 1.55 m) and ends short
## of the building line:
##   lo = min(BAND_KERB, e.sidewalk - BAND_WIDE), hi = e.sidewalk - BAND_EDGE
## (boulevard 2.25..4.55, avenue 2.25..3.55, street 2.25..3.05, bridge 0.95..1.75). A lateral
## slack lat in +/- LAT_MAX is mapped onto that band, so pedestrians do not walk in single file.
## Every lateral distance here is measured from the kerb line: off 0 is the kerb, positive is the
## sidewalk, negative is the carriageway. point_at_offset() and lateral_of() share that origin.
## What still reaches into the band (a bus stop stands 1.2..2.6 m from the kerb) is walked around
## by the obstacle probe in ped.gd.

const TRIM := 10.0        ## metres of edge left unwalked at each junction end
const LAT_MAX := 0.8      ## lateral slack across the band
const BAND_KERB := 2.25   ## closest the band comes to the kerb (behind benches and meters)
const BAND_WIDE := 1.25   ## room a narrow sidewalk keeps for the band
const BAND_EDGE := 0.45   ## the band stops this far short of the building line


## Length of the unwalked stub at each end of an edge.
static func trim_of(e: RoadGraph.Edge) -> float:
	return minf(TRIM, e.length * 0.3)


## True for edges a pedestrian may use: a real sidewalk and room to walk on it.
static func walkable(e: RoadGraph.Edge) -> bool:
	return e.sidewalk > 0.4 and e.length > 2.0 * trim_of(e) + 4.0


## Lateral band of the sidewalk of an edge, measured from the kerb: x nearest, y furthest.
static func band(e: RoadGraph.Edge) -> Vector2:
	var lo: float = min(BAND_KERB, e.sidewalk - BAND_WIDE)
	var hi: float = e.sidewalk - BAND_EDGE
	return Vector2(lo, max(hi, lo))


## Distance from the kerb of a lateral slack (+/- LAT_MAX) inside the band of an edge.
static func band_offset(e: RoadGraph.Edge, lat: float) -> float:
	var b := band(e)
	var t: float = 0.5 + clampf(lat, -LAT_MAX, LAT_MAX) / (2.0 * LAT_MAX)
	return lerpf(b.x, b.y, t)


## World point on the sidewalk of an edge at a distance `off` from the kerb (0 = the kerb line,
## negative inside the carriageway, positive toward the building line).
static func point_at_offset(graph: RoadGraph, e: RoadGraph.Edge, s_along: float, side: int, off: float) -> Vector3:
	var c: Vector2 = graph.edge_point(e, s_along)
	var p: Vector2 = c + e.right * (float(side) * (e.half + off))
	return Vector3(p.x, graph.edge_y(e, s_along) + CityLayout.SIDEWALK_H, p.y)


## World point on the sidewalk of an edge: s_along from node a, side +1 / -1, lateral slack.
static func sidewalk_point(graph: RoadGraph, e: RoadGraph.Edge, s_along: float, side: int, lat: float) -> Vector3:
	return point_at_offset(graph, e, s_along, side, band_offset(e, lat))


## Distance of a world point from the kerb of `e`, measured on the sidewalk of side `side`: the
## same origin point_at_offset uses, so positive is on the sidewalk and negative on the road.
static func lateral_of(graph: RoadGraph, e: RoadGraph.Edge, side: int, p: Vector3) -> float:
	var q := Vector2(p.x, p.z)
	var s: float = clampf(project_s(e, q), 0.0, e.length)
	var c: Vector2 = graph.edge_point(e, s)
	return (q - c).dot(e.right) * float(side) - e.half


## Distance from node a to the first walkable point next to `at_node`.
static func entry_s(e: RoadGraph.Edge, at_node: int) -> float:
	return trim_of(e) if e.a == at_node else e.length - trim_of(e)


## Distance from node a to the far walkable point, seen from `at_node`.
static func far_s(e: RoadGraph.Edge, at_node: int) -> float:
	return e.length - trim_of(e) if e.a == at_node else trim_of(e)


## Sidewalk point where the edge meets the walkable area at `at_node`.
static func entry_point(graph: RoadGraph, e: RoadGraph.Edge, at_node: int, side: int, lat: float) -> Vector3:
	return sidewalk_point(graph, e, entry_s(e, at_node), side, lat)


## Sidewalk point at the other end of the edge, seen from `at_node`.
static func far_point(graph: RoadGraph, e: RoadGraph.Edge, at_node: int, side: int, lat: float) -> Vector3:
	return sidewalk_point(graph, e, far_s(e, at_node), side, lat)


## The node at the end of the edge opposite `at_node`.
static func other_node(e: RoadGraph.Edge, at_node: int) -> int:
	return e.b if e.a == at_node else e.a


## +1 or -1: the side of the edge the world point `p` lies on, measured on the perpendicular of
## the centre line (not on an end point, which is ambiguous halfway along an edge).
static func side_of(graph: RoadGraph, e: RoadGraph.Edge, p: Vector3) -> int:
	var q := Vector2(p.x, p.z)
	var s: float = clampf(project_s(e, q), 0.0, e.length)
	var c: Vector2 = graph.edge_point(e, s)
	return 1 if (q - c).dot(e.right) >= 0.0 else -1


## +1 or -1: the side of the edge whose sidewalk is nearer to `near`.
static func nearer_side(graph: RoadGraph, e: RoadGraph.Edge, at_node: int, near: Vector2) -> int:
	var p: Vector3 = entry_point(graph, e, at_node, 1, 0.0)
	var q: Vector3 = entry_point(graph, e, at_node, -1, 0.0)
	var d1: float = Vector2(p.x, p.z).distance_squared_to(near)
	var d2: float = Vector2(q.x, q.z).distance_squared_to(near)
	return 1 if d1 <= d2 else -1


## Next edge at a junction: any incident edge other than the one we came from (a dead end turns
## back). When fleeing, the edge that carries us furthest from the danger wins.
static func pick_next(graph: RoadGraph, node_id: int, from: RoadGraph.Edge, rng: RandomNumberGenerator,
		danger: Vector3, flee: bool) -> RoadGraph.Edge:
	if node_id < 0 or node_id >= graph.nodes.size():
		return from
	var nd: RoadGraph.Junction = graph.nodes[node_id]
	var cands: Array[RoadGraph.Edge] = []
	for eid: int in nd.edges:
		var e: RoadGraph.Edge = graph.edges[eid]
		if e != from and walkable(e):
			cands.append(e)
	if cands.is_empty():
		return from
	if not flee:
		return cands[rng.randi() % cands.size()]
	var best: RoadGraph.Edge = from
	var best_score := -1.0e18
	var near: Vector2 = nd.pos
	for e: RoadGraph.Edge in cands:
		var s_side: int = nearer_side(graph, e, node_id, near)
		var p: Vector3 = far_point(graph, e, node_id, s_side, 0.0)
		var score: float = p.distance_squared_to(danger) + rng.randf() * 600.0
		if score > best_score:
			best_score = score
			best = e
	return best


## Nearest walkable edge to a world position (brute force; only used when placing somebody).
static func nearest_edge(graph: RoadGraph, pos: Vector3) -> RoadGraph.Edge:
	var best: RoadGraph.Edge = null
	var bd := 1.0e18
	var p := Vector2(pos.x, pos.z)
	for e: RoadGraph.Edge in graph.edges:
		if not walkable(e):
			continue
		var s: float = clampf(project_s(e, p), trim_of(e), e.length - trim_of(e))
		var q: Vector2 = graph.edge_point(e, s)
		var d: float = q.distance_squared_to(p)
		if d < bd:
			bd = d
			best = e
	return best


## Distance along the edge of the perpendicular foot of p.
static func project_s(e: RoadGraph.Edge, p: Vector2) -> float:
	var best_s := 0.0
	var bd := 1.0e18
	var pts := e.pts
	var acc := 0.0
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var b := pts[i]
		var ab := b - a
		var l2 := ab.length_squared()
		var t := 0.0 if l2 < 1.0e-6 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var q := a + ab * t
		var d := q.distance_squared_to(p)
		if d < bd:
			bd = d
			best_s = acc + ab.length() * t
		acc += ab.length()
	return best_s
