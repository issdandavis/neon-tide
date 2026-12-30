extends RefCounted
## Lane and junction geometry for the traffic system.
## All 2D vectors are Vector2(x, z) metres; "right of travel" is RoadGraph.perp(d) = (-d.y, d.x).
## Every edge in the city graph is straight (two points), so lane_point() is the lane centre at
## distance s from node a, offset to the right of the travel direction.

const LANE_W := 3.2            # must match RoadGraph.LANE_W
const CURVE_SEGS := 12         # segments used to arc-length parametrise a junction curve
const PARALLEL_EPS := 0.002


## Unit travel direction along e (a -> b, or b -> a when rev).
static func dir_of(e, rev: bool) -> Vector2:
	return -e.dir if rev else e.dir


## Distance of lane i (0 = innermost) from the centre line.
static func lane_offset(e, lane: int) -> float:
	return e.median + LANE_W * (float(lane) + 0.5)


## Distance of the parking lane centre from the centre line (outermost metres of the carriageway).
static func kerb_offset(e) -> float:
	return e.median + LANE_W * float(e.lanes) + e.parking * 0.5


## Lane centre at distance s from node a.
static func lane_point(e, rev: bool, lane: int, s: float) -> Vector2:
	var n := RoadGraph.perp(dir_of(e, rev))
	return e.pts[0] + e.dir * s + n * lane_offset(e, lane)


## Parking lane centre at distance s from node a.
static func kerb_point(e, rev: bool, s: float) -> Vector2:
	var n := RoadGraph.perp(dir_of(e, rev))
	return e.pts[0] + e.dir * s + n * kerb_offset(e)


## Distance along the edge (from node a) of the point closest to p.
static func lane_s(e, p: Vector2) -> float:
	return clampf((p - e.pts[0]).dot(e.dir), 0.0, e.length)


## How far p is past the end of the edge in the travel direction (0 while still on it).
static func lane_overshoot(e, rev: bool, p: Vector2) -> float:
	var raw: float = (p - e.pts[0]).dot(e.dir)
	var total: float = e.length
	var over: float = -raw if rev else raw - total
	return over if over > 0.0 else 0.0


## Signed distance of p from a lane centre line; positive means p is right of the travel direction.
static func lane_lateral(e, rev: bool, lane: int, p: Vector2) -> float:
	var n := RoadGraph.perp(dir_of(e, rev))
	var base: Vector2 = e.pts[0] + n * lane_offset(e, lane)
	return (p - base).dot(n)


## Point where the line (p0, d0) meets the line (p1, d1); the midpoint when they are parallel.
static func meet(p0: Vector2, d0: Vector2, p1: Vector2, d1: Vector2) -> Vector2:
	var den := d0.x * d1.y - d0.y * d1.x
	if absf(den) < PARALLEL_EPS:
		return (p0 + p1) * 0.5
	var dp := p1 - p0
	var t := (dp.x * d1.y - dp.y * d1.x) / den
	return p0 + d0 * t


## Quadratic Bezier through a junction: from the end of the incoming lane to the start of the
## outgoing lane, control point at the intersection of the two lane lines. Returns
## {"pts": PackedVector2Array, "cum": PackedFloat32Array, "length": float}.
static func junction_curve(e_in, rev_in: bool, lane_in: int, s_in: float,
		e_out, rev_out: bool, lane_out: int, s_out: float) -> Dictionary:
	var p0 := lane_point(e_in, rev_in, lane_in, s_in)
	var p2 := lane_point(e_out, rev_out, lane_out, s_out)
	var p1 := meet(p0, dir_of(e_in, rev_in), p2, dir_of(e_out, rev_out))
	var pts := PackedVector2Array()
	var cum := PackedFloat32Array()
	pts.resize(CURVE_SEGS + 1)
	cum.resize(CURVE_SEGS + 1)
	pts[0] = p0
	cum[0] = 0.0
	var total := 0.0
	var prev := p0
	for i in range(1, CURVE_SEGS + 1):
		var t := float(i) / float(CURVE_SEGS)
		var u := 1.0 - t
		var q := p0 * (u * u) + p1 * (2.0 * u * t) + p2 * (t * t)
		total += prev.distance_to(q)
		pts[i] = q
		cum[i] = total
		prev = q
	return {"pts": pts, "cum": cum, "length": total}


## Point at arc length d along a curve built by junction_curve().
static func curve_point(curve: Dictionary, d: float) -> Vector2:
	var pts: PackedVector2Array = curve["pts"]
	var cum: PackedFloat32Array = curve["cum"]
	if d <= 0.0:
		return pts[0]
	if d >= float(curve["length"]):
		return pts[pts.size() - 1]
	for i in range(1, cum.size()):
		if cum[i] >= d:
			var seg: float = cum[i] - cum[i - 1]
			if seg < 0.0001:
				seg = 0.0001
			return pts[i - 1].lerp(pts[i], (d - cum[i - 1]) / seg)
	return pts[pts.size() - 1]


## Arc length of the point of the curve closest to p.
static func curve_project(curve: Dictionary, p: Vector2) -> float:
	var pts: PackedVector2Array = curve["pts"]
	var cum: PackedFloat32Array = curve["cum"]
	var best := 0.0
	var bd := 1e18
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var b := pts[i]
		var ab := b - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 0.000001:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var q := a + ab * t
		var d := p.distance_squared_to(q)
		if d < bd:
			bd = d
			best = cum[i - 1] + (cum[i] - cum[i - 1]) * t
	return best


## Arc length of the closest point of the curve and its distance from p, in one pass.
## Returns Vector2(arc_length, distance).
static func curve_track(curve: Dictionary, p: Vector2) -> Vector2:
	var pts: PackedVector2Array = curve["pts"]
	var cum: PackedFloat32Array = curve["cum"]
	var best := 0.0
	var bd := 1e18
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var b := pts[i]
		var ab := b - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 0.000001:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < bd:
			bd = d
			best = cum[i - 1] + (cum[i] - cum[i - 1]) * t
	return Vector2(best, sqrt(bd))


## Distance of p from the curve polyline.
static func curve_lateral(curve: Dictionary, p: Vector2) -> float:
	var pts: PackedVector2Array = curve["pts"]
	var bd := 1e18
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var b := pts[i]
		var ab := b - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 0.000001:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < bd:
			bd = d
	return sqrt(bd)
