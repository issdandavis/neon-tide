extends RefCounted
## One AI-driven car: its route along the road graph, the geometry queries the driver needs and
## the per-car timers. Created once per car by Traffic; nothing here allocates per frame.

const TM := preload("res://scripts/traffic/traffic_math.gd")

const SHAPE_W := 1.9           # obstacle probe width (m)
const SHAPE_H := 1.6

var vehicle: Vehicle = null
var graph: RoadGraph = null

# --- route: current edge + direction + lane + distance s from node a
var edge := -1
var rev := false
var lane := 0
var s := 0.0

# --- next edge, chosen ROUTE_AHEAD metres before the junction
var next_edge := -1
var next_rev := false
var next_lane := 0
var has_next := false
var straight_next := true

# --- junction traversal
var in_junction := false
var j_node := -1
var j_curve := {}
var j_dist := 0.0
var j_total := 0.0
var j_s_in := 0.0              # distance from the node where the incoming strip ends
var exit_s := 0.0              # s on the outgoing edge just after the curve

# --- driver
var speed_factor := 1.0
var decision_t := 0.0
var target := 0.0
var throttle := 0.0
var brake := 0.0
var steer := 0.0

# --- state
var flee := false
var panic := 0.0
var blocked := 0.0
var honk_cd := 0.0
var at_stop_line := false
var wreck_at := -1.0
var done := false
var drop := false
var stuck := 0.0
var reverse_t := 0.0
var needs_route := false
var recover_cd := 0.0
var dead_end := false           # the edge ahead ends in nothing: turn round at the end
var turn_t := 0.0
var placeholder := false
var driver_node: Node = null

var _query := PhysicsShapeQueryParameters3D.new()
var _exclude: Array[RID] = []

static var _shape_cache := {}


func setup(v: Vehicle, g: RoadGraph) -> void:
	vehicle = v
	graph = g
	_exclude.clear()
	_exclude.append(v.get_rid())
	_query.collision_mask = Game.LAYER_VEHICLE | Game.LAYER_CHARACTER
	_query.collide_with_bodies = true
	_query.collide_with_areas = false
	_query.exclude = _exclude


## Drops the shared probe shapes (called when the Traffic node leaves the tree).
static func clear_shape_cache() -> void:
	_shape_cache.clear()


## Probe shape for the look-ahead box cast, cached per metre of length.
static func probe_shape(length: float) -> BoxShape3D:
	var key := clampi(int(ceil(length)), 8, 64)
	var sh: BoxShape3D = _shape_cache.get(key)
	if sh == null:
		sh = BoxShape3D.new()
		sh.size = Vector3(SHAPE_W, SHAPE_H, float(key))
		_shape_cache[key] = sh
	return sh


func query() -> PhysicsShapeQueryParameters3D:
	return _query


## Snaps the car onto the nearest traffic lane at pos, travelling roughly along yaw.
func route_from(pos: Vector3, yaw: float) -> void:
	var p := Vector2(pos.x, pos.z)
	var best := -1
	var bd := 1e18
	for i in graph.edges.size():
		var e = graph.edges[i]
		if e.lanes <= 0:
			continue
		var a: Vector2 = e.pts[0]
		var ab: Vector2 = e.pts[e.pts.size() - 1] - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 0.0001:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < bd:
			bd = d
			best = i
	edge = best
	rev = false
	lane = 0
	s = 0.0
	if edge < 0:
		return
	var e2 = graph.edges[edge]
	var f: Vector3 = Util.forward_from_yaw(yaw)
	rev = Vector2(f.x, f.z).dot(e2.dir) < 0.0
	s = TM.lane_s(e2, p)
	var centre: Vector2 = e2.pts[0] + e2.dir * s
	var med: float = e2.median
	var off: float = (p - centre).dot(RoadGraph.perp(travel_dir()))
	var lanes: int = int(e2.lanes)
	lane = clampi(int(floor((off - med) / TM.LANE_W)), 0, lanes - 1)


func travel_dir() -> Vector2:
	if edge < 0:
		return Vector2.RIGHT
	return TM.dir_of(graph.edges[edge], rev)


func pos2() -> Vector2:
	return Vector2(vehicle.global_position.x, vehicle.global_position.z)


## Metres from the car to the node it is heading for (always >= 0).
func remaining() -> float:
	if edge < 0:
		return 1000.0
	var e = graph.edges[edge]
	var total_len: float = e.length
	var r: float = s if rev else total_len - s
	return r if r > 0.0 else 0.0


## Distance from the node to the stop line of the junction ahead.
func stop_line_dist() -> float:
	return j_s_in + 1.5


## Follows the true position along the route: projection on the lane line, or on the junction
## curve, and switches to the outgoing edge when the curve is finished.
func advance() -> void:
	if edge < 0:
		return
	if in_junction:
		var tr := TM.curve_track(j_curve, pos2())
		j_dist = tr.x
		if j_dist >= j_total - 0.15 or tr.y > 6.0:
			_enter_next()
		return
	var e = graph.edges[edge]
	var p := pos2()
	s = TM.lane_s(e, p)
	if recover_cd <= 0.0 and (TM.lane_overshoot(e, rev, p) > 3.0
			or absf(TM.lane_lateral(e, rev, lane, p)) > 6.0):
		recover_cd = 1.0
		recover()
		return
	if has_next and remaining() <= j_s_in:
		in_junction = true
		j_dist = 0.0


func _enter_next() -> void:
	if next_edge < 0:
		in_junction = false
		return
	edge = next_edge
	rev = next_rev
	lane = next_lane
	s = exit_s
	has_next = false
	next_edge = -1
	in_junction = false
	j_node = -1
	j_curve = {}
	j_dist = 0.0
	j_total = 0.0
	j_s_in = 0.0


## World point `ahead` metres further along the route (lane line, junction curve, next lane).
func path_point(ahead: float) -> Vector2:
	if edge < 0:
		return pos2()
	if in_junction:
		var d := j_dist + ahead
		if d <= j_total:
			return TM.curve_point(j_curve, d)
		if next_edge >= 0:
			return _exit_point(d - j_total)
		return TM.curve_point(j_curve, j_total)
	var e = graph.edges[edge]
	var rem := remaining()
	if ahead <= rem:
		var sf: float = s + (-ahead if rev else ahead)
		return TM.lane_point(e, rev, lane, clampf(sf, 0.0, e.length))
	if has_next and not j_curve.is_empty():
		var d2 := ahead - rem
		if d2 <= j_total:
			return TM.curve_point(j_curve, d2)
		if next_edge >= 0:
			return _exit_point(d2 - j_total)
	return TM.lane_point(e, rev, lane, s)


## Point `beyond` metres along the outgoing edge after the junction curve.
func _exit_point(beyond: float) -> Vector2:
	var eo = graph.edges[next_edge]
	var so: float = exit_s + (-beyond if next_rev else beyond)
	return TM.lane_point(eo, next_rev, next_lane, clampf(so, 0.0, eo.length))


## End of the road: head back along the same edge, on the other side of the centre line.
func turn_around() -> void:
	var e = graph.edges[edge]
	rev = not rev
	s = TM.lane_s(e, pos2())
	dead_end = false
	has_next = false
	next_edge = -1


## Snaps the route back onto the nearest traffic lane; the driver then steers back to it.
## Used when a car ends up far off its lane (collision, kerb, missed turn).
func recover() -> void:
	var f: Vector3 = -vehicle.global_basis.z
	has_next = false
	next_edge = -1
	in_junction = false
	j_node = -1
	j_curve = {}
	j_dist = 0.0
	j_total = 0.0
	j_s_in = 0.0
	dead_end = false
	needs_route = true
	route_from(vehicle.global_position, Util.yaw_from_dir(f))


## Signed speed limit scale for this driver (0.85 - 1.1).
func set_speed_factor(r: RandomNumberGenerator) -> void:
	speed_factor = r.randf_range(0.85, 1.1)


## Signed distance from the lane centre line (positive = right of travel); diagnostics only.
func lateral_signed() -> float:
	var p := pos2()
	if in_junction and not j_curve.is_empty():
		return TM.curve_lateral(j_curve, p)
	if edge >= 0:
		return TM.lane_lateral(graph.edges[edge], rev, lane, p)
	return 0.0


## Distance of the car from its own lane corridor (metres).
func lateral() -> float:
	return absf(lateral_signed())
