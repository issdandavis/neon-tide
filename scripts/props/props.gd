class_name Props
extends Node3D
## Streetscape: street lamps, traffic signals, pavement furniture, vegetation, billboards,
## the beach and the port stacks. The city layout decides where everything goes; the models
## come from the lead agent's GLBs and are batched into one MultiMeshInstance3D per model and
## 200 m cell. Collision is one StaticBody3D per 200 m cell with primitive shapes for the
## solid props.

const K := RoadGraph.Kind

const CELL := 200.0                 # render / collision cell size (m)
const SEP := 0.9                    # minimum distance between two solid props (m)
const SW_H := CityLayout.SIDEWALK_H
const LOT_Y := CityLayout.CITY_Y + CityLayout.SIDEWALK_H
const ROAD_MARGIN := 0.35           # kept clear of every kerb (the test wants 0.3)
const FURN := 0.6                   # default furniture-zone offset behind the kerb (m)

const PROP_DIR := "res://assets/models/props/"
const VEG_DIR := "res://assets/models/vegetation/"
const AD_DIR := "res://assets/textures/ads/"
const AD_SHADER := preload("res://shaders/ad_night.gdshader")

const WARM := Color(1.0, 0.78, 0.50)
const SODIUM := Color(1.0, 0.62, 0.28)
const BEACH_GLOW := Color(1.0, 0.72, 0.62)
const COOL := Color(0.82, 0.90, 1.0)
const LAMP_RADIUS := 16.0
const LAMP_HEIGHT := 8.9

const LANDSCAPE_ADS: Array[String] = ["verano_cola", "flamingo_air", "radio_tide", "luxe", "mango_mambo",
		"tidebreak", "verano_nights", "pacifica_beer", "solaris", "neon_tide", "aqua_viva", "san_verano_intl",
		"coco_loco", "zenith"]
const PORTRAIT_ADS: Array[String] = ["verano_cola_p", "flamingo_air_p", "radio_tide_p", "luxe_p", "mango_mambo_p",
		"tidebreak_p", "verano_nights_p", "visit_san_verano"]

const PALM_DISTRICTS: Array[String] = ["Playa Coral", "South Point", "Isla Estrella"]
const TREE_DISTRICTS: Array[String] = ["Barrio Coral", "Colinas del Sol", "Isla Norte"]
const METER_DISTRICTS: Array[String] = ["Centro", "Las Palmas", "Playa Coral", "Isla Norte"]
const PORT_DISTRICTS: Array[String] = ["Puerto Viejo", "Marina Azul"]

const BEACH_COLS: Array[Color] = [Color(0.88, 0.22, 0.20), Color(0.96, 0.80, 0.20), Color(0.18, 0.72, 0.68),
		Color(0.96, 0.50, 0.16), Color(0.95, 0.95, 0.93), Color(0.20, 0.46, 0.82)]
const CONTAINER_COLS: Array[Color] = [Color(0.56, 0.23, 0.17), Color(0.16, 0.32, 0.56), Color(0.18, 0.46, 0.30),
		Color(0.86, 0.46, 0.12), Color(0.56, 0.57, 0.59), Color(0.42, 0.25, 0.50)]

const VIS_RANGE := {"billboard_1": 700.0, "billboard_2": 700.0, "billboard_3": 700.0,
		"palm_a": 500.0, "palm_b": 500.0, "tree_a": 500.0, "tree_b": 500.0,
		"street_lamp": 300.0, "street_lamp_double": 300.0, "traffic_light": 260.0,
		"cinema_screen": 900.0, "marina_sign": 600.0, "kiosk": 320.0, "market_stall": 260.0,
		"cafe_table": 170.0}
const VIS_DEFAULT := 150.0
const NO_SHADOW: Array[String] = ["bush", "beach_umbrella", "sun_lounger", "traffic_cone", "parking_meter",
		"bollard", "cafe_table", "crate", "barrel"]
## Half length along the prop's own X of the wide props: both ends must clear the buildings
## as well, so a 12.7 m board never stabs through a facade.
const LONG_EXTENT := {"billboard_1": 6.0, "billboard_2": 2.2, "bus_stop": 2.3, "container": 3.0}

var main: Node
var lamps: Array = []
var counts: Dictionary = {}
var placements: Array = []
var extra: Array = []                ## [model, pos, basis, color, custom] queued from outside (set dressing)
var signal_writes := 0              # debug: custom data writes issued by update_signals()

var layout: CityLayout
var graph: RoadGraph

var _models := {}                   # model id -> {mesh: Mesh, local: Transform3D, ad: int}
var _variants := {}                 # "model|ad" -> Mesh
var _buckets := {}                  # key -> {Vector2i cell -> {x: Array, c: Array, u: Array}}
var _mm_by_key := {}                # key -> {Vector2i cell -> MultiMesh}
var _hash := {}                     # Vector3i -> Array[Vector3]
var _bodies := {}                   # Vector2i -> StaticBody3D
var _fp := {}                       # Vector2i -> Array[Rect2] (footprints grown)
var _edge_grid := {}                # Vector2i -> Array[int]
var _signals: Array = []            # {node, edge, pos, mm, index, state, phase, par}
var _signal_tick := -1
var _build_ms := 0
var _ad_land := 0                   # next landscape sheet (billboard_1)
var _ad_port := 0                   # next portrait sheet (billboard_2, bus_stop)


func setup(main_node: Node) -> void:
	main = main_node
	if main == null:
		return
	layout = main.get("layout") as CityLayout
	if layout != null:
		graph = layout.graph


## Creates every prop. Must stay under four seconds on this machine.
func build() -> void:
	if graph == null:
		push_warning("Props.build(): no city layout")
		return
	if not placements.is_empty():
		return
	var t0 := Time.get_ticks_msec()
	_index_footprints()
	_index_edges()
	_build_lamps()
	_build_signals()
	_build_furniture()
	_build_vegetation()
	_build_parks()
	_build_lots()
	_build_billboards()
	_build_beach()
	_build_port()
	for e: Array in extra:
		_add(e[0], e[1], e[2], e[3], "", e[4], true)
	extra.clear()
	_flush()
	_build_colliders()
	_build_ms = Time.get_ticks_msec() - t0
	print("PROPS built in ", _build_ms, " ms: ", placements.size(), " props, ", lamps.size(),
			" lamps, ", _signals.size(), " signals, ", _mm_by_key.size(), " multimesh keys")


func instance_count(model_id: String) -> int:
	return int(counts.get(model_id, 0))


## Queues one instance placed from outside the street generator (the set dressing of the landmarks).
## build() creates it together with the generated props, so it shares their MultiMeshes, their
## colliders and the knock-down table.
func add_extra(model: String, pos: Vector3, basis := Basis.IDENTITY, col := Color.WHITE,
		custom := Color(0.0, 0.0, 0.0, 0.0)) -> void:
	extra.append([model, pos, basis, col, custom])


## Refreshes the traffic signal lamps. Called by the lead every 0.1 s.
func update_signals() -> void:
	if _signals.is_empty():
		return
	var t := Time.get_ticks_msec()
	var tick := int(t / 500)
	var tr: Object = main.get("traffic") if main != null else null
	if tr == null and tick == _signal_tick:
		return
	_signal_tick = tick
	var cam: Camera3D = null
	if is_inside_tree():
		cam = get_viewport().get_camera_3d()
	var cp := Vector3.ZERO
	if cam != null:
		cp = cam.global_position
	for rec: Dictionary in _signals:
		var p: Vector3 = rec["pos"]
		if cam != null:
			var dx := p.x - cp.x
			var dz := p.z - cp.z
			if dx * dx + dz * dz > 250000.0:
				continue
		var st := 0
		if tr != null:
			st = int(tr.call("signal_state", rec["node"], rec["edge"]))
		else:
			st = _cycle_state(rec)
		if st == int(rec["state"]):
			continue
		rec["state"] = st
		var mm: MultiMesh = rec["mm"]
		mm.set_instance_custom_data(int(rec["index"]), Color(float(st), 0.0, 0.0, 0.0))
		signal_writes += 1


# --------------------------------------------------------------------------------- geometry

func _basis_x(x2: Vector2) -> Basis:
	var x := Vector3(x2.x, 0.0, x2.y).normalized()
	if x.length_squared() < 0.5:
		x = Vector3.RIGHT
	return Basis(x, Vector3.UP, Vector3(-x.z, 0.0, x.x))


func _basis_z(z2: Vector2) -> Basis:
	var z := Vector3(z2.x, 0.0, z2.y).normalized()
	if z.length_squared() < 0.5:
		z = Vector3.BACK
	return Basis(Vector3(z.z, 0.0, -z.x), Vector3.UP, z)


func _yaw_basis(yaw: float) -> Basis:
	return Basis(Vector3.UP, yaw)


func _perp(d: Vector2) -> Vector2:
	return Vector2(-d.y, d.x)


## (s0, s1): the straight part of the edge between the two junction boxes.
func _range(e: RoadGraph.Edge) -> Vector2:
	var nda: RoadGraph.Junction = graph.nodes[e.a]
	var s0 := float(nda.starts[nda.edges.find(e.id)])
	var ndb: RoadGraph.Junction = graph.nodes[e.b]
	var s1 := e.length - float(ndb.starts[ndb.edges.find(e.id)])
	return Vector2(s0, s1)


func _cell(p: Vector3) -> Vector2i:
	return Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))


func _edge_dist(p: Vector2, e: RoadGraph.Edge) -> float:
	var best := 1.0e18
	var n := e.pts.size()
	for i in range(1, n):
		var a := e.pts[i - 1]
		var ab := e.pts[i] - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 1.0e-9:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < best:
			best = d
	return sqrt(best)


## True when p is at least (half + ROAD_MARGIN) away from the centre line of every nearby road.
func _road_clear(p: Vector2) -> bool:
	var c := Vector2i(int(floor(p.x / 30.0)), int(floor(p.y / 30.0)))
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var ids: Array = _edge_grid.get(c + Vector2i(dx, dz), [])
			for eid: int in ids:
				var e: RoadGraph.Edge = graph.edges[eid]
				if _edge_dist(p, e) < e.half + ROAD_MARGIN:
					return false
	return true


func _index_edges() -> void:
	for e: RoadGraph.Edge in graph.edges:
		var step := 10.0
		var s := 0.0
		while s <= e.length:
			var q := graph.edge_point(e, s)
			var key := Vector2i(int(floor(q.x / 30.0)), int(floor(q.y / 30.0)))
			if not _edge_grid.has(key):
				_edge_grid[key] = []
			var arr: Array = _edge_grid[key]
			if not arr.has(e.id):
				arr.append(e.id)
			s += step


func _index_footprints() -> void:
	var bld: Object = main.get("buildings")
	var fps: Array = []
	if bld != null:
		var raw: Variant = bld.get("footprints")
		if raw is Array:
			fps = raw
	for r: Rect2 in fps:
		var g := r.grow(3.2)
		var c0 := Vector2i(int(floor(g.position.x / 32.0)), int(floor(g.position.y / 32.0)))
		var c1 := Vector2i(int(floor(g.end.x / 32.0)), int(floor(g.end.y / 32.0)))
		for cx in range(c0.x, c1.x + 1):
			for cz in range(c0.y, c1.y + 1):
				var key := Vector2i(cx, cz)
				if not _fp.has(key):
					_fp[key] = []
				var arr: Array = _fp[key]
				arr.append(r)


func _in_building(x: float, z: float, margin := 1.6) -> bool:
	var key := Vector2i(int(floor(x / 32.0)), int(floor(z / 32.0)))
	var arr: Array = _fp.get(key, [])
	var p := Vector2(x, z)
	for r: Rect2 in arr:
		if r.grow(margin).has_point(p):
			return true
	return false


# ------------------------------------------------------------------------------- placement

func _free(p: Vector3) -> bool:
	var c := Vector3i(int(floor(p.x)), int(floor(p.y)), int(floor(p.z)))
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			for dz in range(-1, 2):
				var arr: Array = _hash.get(c + Vector3i(dx, dy, dz), [])
				for q: Vector3 in arr:
					if q.distance_squared_to(p) < SEP * SEP:
						return false
	return true


func _hash_add(p: Vector3) -> void:
	var key := Vector3i(int(floor(p.x)), int(floor(p.y)), int(floor(p.z)))
	if not _hash.has(key):
		_hash[key] = []
	var arr: Array = _hash[key]
	arr.append(p)


func _bucket(key: String, cell: Vector2i) -> Dictionary:
	if not _buckets.has(key):
		_buckets[key] = {}
	var cells: Dictionary = _buckets[key]
	if not cells.has(cell):
		cells[cell] = {"x": [], "c": [], "u": []}
	return cells[cell]


## Records one instance. Returns its index inside the bucket, or -1 when the slot is taken.
func _add(model: String, pos: Vector3, basis: Basis, col := Color.WHITE, variant := "",
		custom := Color(0.0, 0.0, 0.0, 0.0), force := false) -> int:
	if layout.land_sdf(pos.x, pos.z) <= 1.0:
		return -1
	if _in_building(pos.x, pos.z):
		return -1
	var ext: float = float(LONG_EXTENT.get(model, 0.0))
	if ext > 0.0:
		for sx: float in [-1.0, 1.0]:
			var q := pos + basis.x * (ext * sx)
			if _in_building(q.x, q.z) or layout.land_sdf(q.x, q.z) <= 1.0:
				return -1
	if not force and not _free(pos):
		return -1
	_hash_add(pos)
	counts[model] = int(counts.get(model, 0)) + 1
	var cell := _cell(pos)
	var key := model if variant == "" else model + "|" + variant
	var b := _bucket(key, cell)
	var xs: Array = b["x"]
	var cs: Array = b["c"]
	var us: Array = b["u"]
	xs.append(Transform3D(basis, pos))
	cs.append(col)
	us.append(custom)
	var slot := xs.size() - 1
	placements.append({"model": model, "pos": pos, "basis": basis, "cell": cell, "key": key, "slot": slot,
			"color": col, "custom": custom, "shapes": [], "taken": false})
	return slot


func _lamp_entry(pos: Vector3, col: Color) -> void:
	lamps.append({"pos": pos, "color": col, "radius": LAMP_RADIUS})


func _lamp_color(p: Vector2, is_bridge: bool) -> Color:
	if is_bridge:
		return COOL
	var d := layout.district_at(p.x, p.y)
	if d == "Aeropuerto":
		return COOL
	if d == "Puerto Viejo" or d == "Marina Azul":
		return SODIUM
	if d == "Playa Coral" or d == "South Point" or p.x > 700.0:
		return BEACH_GLOW
	return WARM


# ----------------------------------------------------------------------------------- lamps

func _build_lamps() -> void:
	for e: RoadGraph.Edge in graph.edges:
		var r := _range(e)
		var s0 := r.x
		var s1 := r.y
		if s1 - s0 < 5.0:
			continue
		if e.bridge:
			# boulevard-style double lamps on the median, only where the deck is over land
			var sd := s0 + 8.0
			while sd <= s1 - 2.5:
				var pd := graph.edge_point(e, sd)
				var yd := graph.edge_y(e, sd) + SW_H
				var basis := _basis_x(e.right)
				var idx := _add("street_lamp_double", Vector3(pd.x, yd, pd.y), basis)
				if idx >= 0:
					var col := COOL
					var off := Vector3(e.right.x, 0.0, e.right.y) * 2.55
					_lamp_entry(Vector3(pd.x, yd, pd.y) + off + Vector3.UP * LAMP_HEIGHT, col)
					_lamp_entry(Vector3(pd.x, yd, pd.y) - off + Vector3.UP * LAMP_HEIGHT, col)
				sd += 28.0
			continue
		for side: int in [1, -1]:
			var s := s0 + (6.0 if side > 0 else 21.0)
			while s <= s1 - 2.5:
				var p2 := graph.edge_point(e, s)
				var pos2 := p2 + e.right * (float(side) * (e.half + 0.55))
				if _road_clear(pos2):
					var y := graph.edge_y(e, s) + SW_H
					var ax := -e.right * float(side)
					var basis := _basis_x(ax)
					var pos := Vector3(pos2.x, y, pos2.y)
					if _add("street_lamp", pos, basis) >= 0:
						var head := pos + Vector3(ax.x, 0.0, ax.y) * 2.55 + Vector3.UP * LAMP_HEIGHT
						_lamp_entry(head, _lamp_color(pos2, false))
				s += 30.0


# --------------------------------------------------------------------------------- signals

func _build_signals() -> void:
	for nd: RoadGraph.Junction in graph.nodes:
		if not nd.signalized:
			continue
		var k := 0
		for eid: int in nd.edges:
			var e: RoadGraph.Edge = graph.edges[eid]
			var st := float(nd.starts[k])
			var d := graph.dir_at(nd, e)
			var p2 := nd.pos + d * (st + 0.8) - _perp(d) * (e.half + 0.7)
			var y := graph.edge_y(e, st + 0.8) + SW_H
			var pos := Vector3(p2.x, y, p2.y)
			var basis := _basis_z(d)
			var st0 := _cycle_state_preview(nd, k)
			var idx := _add("traffic_light", pos, basis, Color.WHITE, "", Color(float(st0), 0.0, 0.0, 0.0), true)
			if idx >= 0:
				_signals.append({"node": nd.id, "edge": eid, "pos": pos, "mm": null, "index": idx,
						"state": st0, "phase": nd.phase * 20.0, "par": k % 2, "cell": _cell(pos)})
			k += 1


func _cycle_state_preview(nd: RoadGraph.Junction, k: int) -> int:
	var t := Time.get_ticks_msec() / 1000.0
	var local := fposmod(t + nd.phase * 20.0, 20.0)
	var win := fposmod(local - float(k % 2) * 10.0, 20.0)
	if win < 8.0:
		return 0
	if win < 10.0:
		return 1
	return 2


func _cycle_state(rec: Dictionary) -> int:
	var t := Time.get_ticks_msec() / 1000.0
	var local := fposmod(t + float(rec["phase"]), 20.0)
	var win := fposmod(local - float(rec["par"]) * 10.0, 20.0)
	if win < 8.0:
		return 0
	if win < 10.0:
		return 1
	return 2


# ------------------------------------------------------------------------------- furniture

func _side_offset(e: RoadGraph.Edge, side: int, off: float) -> Vector2:
	return e.right * (float(side) * off)


func _build_furniture() -> void:
	for e: RoadGraph.Edge in graph.edges:
		if e.bridge:
			continue
		var r := _range(e)
		var s0 := r.x
		var s1 := r.y
		if s1 - s0 < 5.0:
			continue
		var mid := graph.edge_point(e, (s0 + s1) * 0.5)
		var district := layout.district_at(mid.x, mid.y)
		for side: int in [1, -1]:
			# hydrant
			var sh := s0 + 9.0 if side > 0 else s1 - 9.0
			_furnish(e, "hydrant", sh, side, e.half + FURN, false)
			# trash cans at both strip ends
			_furnish(e, "trash_can", s0 + 4.0, side, e.half + FURN, false)
			_furnish(e, "trash_can", s1 - 4.0, side, e.half + FURN, false)
			# parking meters (one kerb per edge: they serve the bays on the +1 side)
			if e.parking > 0.5 and METER_DISTRICTS.has(district) and side > 0:
				var s := s0 + 3.0
				while s <= s1 - 2.5:
					_furnish(e, "parking_meter", s, side, e.half + 0.45, false)
					s += 6.5
			# planters on the boulevards and Ocean Drive
			if e.kind == K.BOULEVARD or e.name == "Ocean Drive":
				var sp := s0 + 11.0 + (0.0 if side > 0 else 11.0)
				while sp <= s1 - 2.5:
					_furnish(e, "planter", sp, side, e.half + 0.8, true)
					sp += 22.0
			# news box / mailbox
			if side > 0:
				if Util.hash01(e.id, 11) < 0.35:
					_furnish(e, "news_box", s0 + 12.0, side, e.half + 0.75, false, true)
				if Util.hash01(e.id, 12) < 0.35:
					_furnish(e, "mailbox", s0 + 12.0, side, e.half + 0.75, false, true)
			# port / marina clutter
			if PORT_DISTRICTS.has(district):
				var sc := s0 + 6.0
				while sc <= s1 - 2.5:
					if side > 0:
						_furnish(e, "traffic_cone", sc, side, e.half + FURN, false)
					sc += 12.0
				var sb := s0 + 8.0
				while sb <= s1 - 2.5:
					if side < 0:
						_furnish(e, "barrier", sb, side, e.half + FURN, true)
					sb += 44.0
				var sdup := s0 + 20.0
				while sdup <= s1 - 2.5:
					if side < 0:
						_furnish(e, "dumpster", sdup, side, e.half + FURN, true)
					sdup += 66.0
		# benches on the avenues and boulevards
		if e.kind == K.AVENUE or e.kind == K.BOULEVARD:
			for side: int in [1, -1]:
				var sb2 := s0 + 22.5 + (0.0 if side > 0 else 22.5)
				var bn := 0
				while sb2 <= s1 - 2.5:
					if _furnish(e, "bench", sb2, side, e.half + 1.55, false) >= 0:
						if bn % 2 == 0:
							_furnish(e, "trash_can", sb2 + 1.35, side, e.half + 1.55, false)
						bn += 1
					sb2 += 45.0
		# bus stop, one per edge on the lower-id end
		if e.kind == K.AVENUE or e.kind == K.BOULEVARD:
			var frac := 0.4
			var sbt := 0.0
			if e.a < e.b:
				sbt = s0 + (s1 - s0) * frac
			else:
				sbt = s1 - (s1 - s0) * frac
			_bus_stop(e, sbt, 1)
		# stop sign where the edge ends at a two-edge junction
		var ndb: RoadGraph.Junction = graph.nodes[e.b]
		if ndb.edges.size() == 2:
			_furnish(e, "stop_sign", s1 - 2.6, 1, e.half + 0.7, false, false, true, false)
	# bollards at the causeway ends of every bridge
	for e: RoadGraph.Edge in graph.edges:
		if not e.bridge:
			continue
		for end_s: float in [0.6, e.length - 10.0]:
			var s := end_s
			var stop := end_s + 10.0
			while s <= stop:
				for side: int in [1, -1]:
					_furnish(e, "bollard", s, side, e.half + 0.4, false, false, false, false)
				s += 2.2


## Places one pavement prop facing the road (or away from it).
func _furnish(e: RoadGraph.Edge, model: String, s: float, side: int, off: float, along_x: bool,
		away := false, down_road := false, guard := true) -> int:
	var r := _range(e)
	if guard and (s < r.x + 2.4 or s > r.y - 2.4):
		return -1
	var p2 := graph.edge_point(e, s) + _side_offset(e, side, off)
	if not _road_clear(p2):
		return -1
	var y := graph.edge_y(e, s) + SW_H
	var basis: Basis
	if down_road:
		var facing := -e.dir if side > 0 else e.dir
		basis = _basis_z(facing)
	elif along_x:
		basis = _basis_x(e.dir)
	else:
		var to_road := -_side_offset(e, side, 1.0)
		if away:
			to_road = -to_road
		basis = _basis_z(to_road)
	return _add(model, Vector3(p2.x, y, p2.y), basis)


func _bus_stop(e: RoadGraph.Edge, s: float, side: int) -> int:
	var r := _range(e)
	if s < r.x + 2.4 or s > r.y - 2.4:
		return -1
	var p2 := graph.edge_point(e, s) + _side_offset(e, side, e.half + 1.9)
	if not _road_clear(p2):
		return -1
	var y := graph.edge_y(e, s) + SW_H
	var basis := _basis_z(-_side_offset(e, side, 1.0))
	return _board("bus_stop", Vector3(p2.x, y, p2.y), basis, false)


# ------------------------------------------------------------------------------ vegetation

func _veg_color(h: float) -> Color:
	var v := 0.88 + 0.24 * h
	var g := 1.0 + (Util.hash01(int(h * 100000.0), 7) - 0.5) * 0.08
	return Color(v, v * g, v * (1.0 + (Util.hash01(int(h * 100000.0), 9) - 0.5) * 0.08))


func _build_vegetation() -> void:
	for e: RoadGraph.Edge in graph.edges:
		if e.bridge:
			continue
		var r := _range(e)
		var s0 := r.x
		var s1 := r.y
		if s1 - s0 < 5.0:
			continue
		# median palms on the boulevards, between the median lamps
		if e.median >= 1.0:
			var k := 0
			var s := s0 + 15.0
			while s <= s1 - 2.5:
				var p2 := graph.edge_point(e, s)
				var y := graph.edge_y(e, s) + SW_H
				var id := "palm_a" if k % 2 == 0 else "palm_b"
				_add(id, Vector3(p2.x, y, p2.y), _yaw_basis(Util.hash01(e.id, k, 7) * TAU),
						_veg_color(Util.hash01(e.id, k, 8)))
				k += 1
				s += 14.0
		var mid := graph.edge_point(e, (s0 + s1) * 0.5)
		var ocean := e.name == "Ocean Drive"
		var district := layout.district_at(mid.x, mid.y)
		var step := 0.0
		var off: float = e.half + FURN
		var stagger := 0.0
		if ocean:
			step = 16.0
			off = e.half + 1.0
			stagger = 8.0
		elif PALM_DISTRICTS.has(district):
			step = 20.0
		elif TREE_DISTRICTS.has(district):
			step = 18.0
		if step <= 0.0:
			continue
		var want_palm := ocean or PALM_DISTRICTS.has(district)
		for side: int in [1, -1]:
			var s2 := s0 + 6.0 + (stagger if side < 0 else 0.0)
			var j := 0
			while s2 <= s1 - 2.5:
				var p3 := graph.edge_point(e, s2)
				var ok_here := true
				if not ocean:
					var d2 := layout.district_at(p3.x, p3.y)
					ok_here = PALM_DISTRICTS.has(d2) if want_palm else TREE_DISTRICTS.has(d2)
				if ok_here and Util.hash01(e.id, j, side + 3) >= 0.15:
					var q2 := p3 + _side_offset(e, side, off)
					if _road_clear(q2):
						var y2 := graph.edge_y(e, s2) + SW_H
						var h := Util.hash01(e.id, j, side + 5)
						var model := "palm_a"
						if want_palm:
							model = "palm_a" if h < 0.5 else "palm_b"
						else:
							model = "tree_a" if h < 0.5 else "tree_b"
						_add(model, Vector3(q2.x, y2, q2.y), _yaw_basis(h * TAU), _veg_color(h))
				j += 1
				s2 += step


# ----------------------------------------------------------------------------------- parks

func _lot_poly(b: Dictionary) -> PackedVector2Array:
	if b.has("lot_poly"):
		return b["lot_poly"]
	var poly: PackedVector2Array = b["poly"]
	var sw := float(b.get("sidewalk", 3.5))
	return RoadGraph.inset_polygon(poly, sw)


func _poly_border_dist(poly: PackedVector2Array, p: Vector2) -> float:
	var best := 1.0e18
	var n := poly.size()
	for i in n:
		var a := poly[i]
		var b2 := poly[(i + 1) % n]
		var ab := b2 - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 1.0e-9:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		best = minf(best, p.distance_squared_to(a + ab * t))
	return sqrt(best)


func _rand_in_poly(poly: PackedVector2Array, inset: float, rng: RandomNumberGenerator, tries := 40) -> Vector2:
	var lo := Vector2(1.0e18, 1.0e18)
	var hi := Vector2(-1.0e18, -1.0e18)
	for p in poly:
		lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
		hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
	for i in tries:
		var q := Vector2(lerpf(lo.x, hi.x, rng.randf()), lerpf(lo.y, hi.y, rng.randf()))
		if not Geometry2D.is_point_in_polygon(q, poly):
			continue
		if _poly_border_dist(poly, q) < inset:
			continue
		return q
	return Vector2(1.0e18, 1.0e18)


func _build_parks() -> void:
	for b: Dictionary in layout.blocks:
		if String(b["kind"]) != "park":
			continue
		var lot := _lot_poly(b)
		if lot.size() < 3:
			continue
		var area := float(b["area"])
		var c: Vector2 = b["center"]
		var rng := Util.make_rng(int(round(c.x)) * 7919 + int(round(c.y)) * 104729 + 17)
		var trees := int(clamp(area / 350.0, 6.0, 40.0))
		var palms := int(clamp(area / 900.0, 2.0, 12.0))
		var bushes := int(minf(area / 220.0, 40.0))
		_scatter(lot, trees, false, rng)
		_scatter(lot, palms, true, rng)
		_scatter(lot, bushes, false, rng, "bush")
		# benches along the border, facing inwards
		var benches := 0
		var n := lot.size()
		var cum := 0.0
		var next_d := 12.5
		for i in n:
			var a := lot[i]
			var b2 := lot[(i + 1) % n]
			var seg := a.distance_to(b2)
			if seg < 0.1:
				continue
			var d := (b2 - a) / seg
			var inward := _perp(d)
			var t := next_d - cum
			while t <= seg:
				var q := a + d * t + inward * 1.2
				if _add("bench", Vector3(q.x, LOT_Y, q.y), _basis_z(inward)) >= 0:
					benches += 1
					if benches % 2 == 0:
						var tq := q + d * 1.35
						_add("trash_can", Vector3(tq.x, LOT_Y, tq.y), _basis_z(inward))
				next_d += 25.0
				t = next_d - cum
			cum += seg
		# 2 to 6 lamps along the longest side, arms pointing in
		var li := 0
		var llen := 0.0
		for i in n:
			var a2 := lot[i]
			var b3 := lot[(i + 1) % n]
			var sl := a2.distance_to(b3)
			if sl > llen:
				llen = sl
				li = i
		var la := lot[li]
		var lb := lot[(li + 1) % n]
		var ld := (lb - la) / maxf(llen, 0.001)
		var lin := _perp(ld)
		var count := int(clamp(llen / 45.0, 2.0, 6.0))
		var lamp_col := _lamp_color(c, false)
		for i in count:
			var t2 := (float(i) + 0.5) / float(count) * llen
			var q2 := la + ld * t2 + lin * 1.5
			var pos2 := Vector3(q2.x, LOT_Y, q2.y)
			if _add("street_lamp", pos2, _basis_x(lin)) >= 0:
				_lamp_entry(pos2 + Vector3(lin.x, 0.0, lin.y) * 2.55 + Vector3.UP * LAMP_HEIGHT, lamp_col)
		# fountain in the big parks, benches around it
		if area > 6000.0 and Geometry2D.is_point_in_polygon(c, lot):
			var fpos := Vector3(c.x, LOT_Y, c.y)
			if _add("fountain", fpos, Basis.IDENTITY) >= 0:
				for i in 4:
					var ang := TAU * float(i) / 4.0 + 0.4
					var dir := Vector2(cos(ang), sin(ang))
					var bp := c + dir * 6.5
					if Geometry2D.is_point_in_polygon(bp, lot):
						_add("bench", Vector3(bp.x, LOT_Y, bp.y), _basis_z(-dir))


func _scatter(lot: PackedVector2Array, count: int, palms: bool, rng: RandomNumberGenerator,
		forced := "") -> void:
	for i in count:
		var q := _rand_in_poly(lot, 2.0, rng)
		if q.x > 1.0e17:
			continue
		var model := forced
		if model == "":
			var h := rng.randf()
			if palms:
				model = "palm_a" if h < 0.5 else "palm_b"
			else:
				model = "tree_a" if h < 0.5 else "tree_b"
		var yaw := rng.randf() * TAU
		var col := Color.WHITE
		if model != "bush":
			col = _veg_color(rng.randf())
		_add(model, Vector3(q.x, LOT_Y, q.y), _yaw_basis(yaw), col)


# ------------------------------------------------------------------------------------ lots

func _build_lots() -> void:
	for b: Dictionary in layout.blocks:
		if String(b["kind"]) != "parking":
			continue
		var lot := _lot_poly(b)
		if lot.size() < 3:
			continue
		var district := String(b["district"])
		var c: Vector2 = b["center"]
		if district == "Centro" or district == "Las Palmas":
			continue
		# four trees or palms at the corners, three metres in
		var n := lot.size()
		var placed := 0
		var rng := Util.make_rng(int(round(c.x)) * 31 + int(round(c.y)) * 57 + 3)
		for i in n:
			if placed >= 4:
				break
			var a := lot[i]
			var b2 := lot[(i + 1) % n]
			var d := (b2 - a).normalized()
			var q := a + d * 3.0 + _perp(d) * 3.0
			if not Geometry2D.is_point_in_polygon(q, lot):
				continue
			var model := "palm_a" if rng.randf() < 0.5 else "tree_b"
			if _add(model, Vector3(q.x, LOT_Y, q.y), _yaw_basis(rng.randf() * TAU), _veg_color(rng.randf())) >= 0:
				placed += 1
		# two dumpsters along one side
		var mid := lot[0].lerp(lot[1], 0.5)
		var d2 := (lot[1] - lot[0]).normalized()
		for i in 2:
			var q2 := mid + d2 * (float(i) * 3.2 - 1.6) + _perp(d2) * 2.0
			if Geometry2D.is_point_in_polygon(q2, lot):
				_add("dumpster", Vector3(q2.x, LOT_Y, q2.y), _basis_z(_perp(d2)))
		# two lamps on the side nearest the block centre
		var near := lot[0]
		var bestd := 1.0e18
		for p in lot:
			var dd := p.distance_to(c)
			if dd < bestd:
				bestd = dd
				near = p
		var dir := (c - near).normalized()
		var inward := Vector2(-dir.y, dir.x)
		for i in 2:
			var q3 := near + dir * 1.5 + inward * (float(i) * 8.0 - 4.0)
			if not Geometry2D.is_point_in_polygon(q3, lot):
				continue
			var pos := Vector3(q3.x, LOT_Y, q3.y)
			if _add("street_lamp", pos, _basis_x(-inward)) >= 0:
				_lamp_entry(pos + Vector3(-inward.x, 0.0, -inward.y) * 2.55 + Vector3.UP * LAMP_HEIGHT,
						_lamp_color(c, false))
	# billboard in every parking lot
	for b: Dictionary in layout.blocks:
		if String(b["kind"]) != "parking":
			continue
		_lot_billboard(b)


func _lot_billboard(b: Dictionary) -> void:
	var lot := _lot_poly(b)
	if lot.size() < 3:
		return
	var c: Vector2 = b["center"]
	var road := graph.nearest_edge(c)
	if road == null:
		return
	# the lot edge that faces the road
	var best := lot[0]
	var bestd := 1.0e18
	var n := lot.size()
	for i in n:
		var a := lot[i]
		var b2 := lot[(i + 1) % n]
		var mid := a.lerp(b2, 0.5)
		var d := _edge_dist(mid, road)
		if d < bestd:
			bestd = d
			best = mid
	var inward := c - best
	if inward.length() < 0.1:
		inward = Vector2.RIGHT
	inward = inward.normalized()
	for inset: float in [4.0, 2.6, 1.8]:
		var pos2 := best + inward * inset
		if _board("billboard_1", Vector3(pos2.x, LOT_Y, pos2.y), _basis_z(-inward), true) >= 0:
			return


# ------------------------------------------------------------------------------- billboards

## Places a board with the next sheet of the landscape or portrait set.
func _board(model: String, pos: Vector3, basis: Basis, landscape: bool) -> int:
	var ad := ""
	if landscape:
		ad = LANDSCAPE_ADS[_ad_land % LANDSCAPE_ADS.size()]
	else:
		ad = PORTRAIT_ADS[_ad_port % PORTRAIT_ADS.size()]
	var idx := _add(model, pos, basis, Color.WHITE, ad)
	if idx >= 0:
		if landscape:
			_ad_land += 1
		else:
			_ad_port += 1
	return idx


func _build_billboards() -> void:
	for e: RoadGraph.Edge in graph.edges:
		if e.bridge:
			continue
		var r := _range(e)
		var airport := layout.district_at(graph.edge_point(e, e.length * 0.5).x,
				graph.edge_point(e, e.length * 0.5).y) == "Aeropuerto"
		if e.kind == K.AVENUE:
			# big boards on the far kerb, facing the cars coming from a
			var s := r.x + 40.0
			while s <= r.y - 5.0:
				for extra: float in [0.0, 16.0, 32.0]:
					var ss := s + extra
					if ss > r.y - 5.0:
						break
					var p2 := graph.edge_point(e, ss)
					var done := false
					for off: float in [5.5, 3.4, 2.6]:
						var q := p2 - e.right * (e.half + off)
						if not _road_clear(q):
							continue
						var y := graph.edge_y(e, ss) + SW_H
						if _board("billboard_1", Vector3(q.x, y, q.y), _basis_z(e.dir), true) >= 0:
							done = true
							break
					if done:
						break
				s += 240.0
			# small boards on the near kerb, facing the cars coming from b
			_boards_small(e)
		elif e.kind == K.BOULEVARD:
			_boards_small(e)
		if airport and e.name == "Aeropuerto":
			# four boards along the airport road, facing the carriageway
			for i in 4:
				var s4 := r.x + (float(i) + 0.5) / 4.0 * (r.y - r.x)
				if s4 < r.x + 2.5 or s4 > r.y - 2.5:
					continue
				var p5 := graph.edge_point(e, s4)
				var side := 1.0 if i % 2 == 0 else -1.0
				var q4 := p5 + e.right * (side * (e.half + 6.0))
				if not _road_clear(q4):
					continue
				var y4 := graph.edge_y(e, s4) + SW_H
				_board("billboard_1", Vector3(q4.x, y4, q4.y), _basis_z(-e.right * side), true)


## billboard_2 every 150 m on the +1 kerb, facing the traffic that comes from b.
func _boards_small(e: RoadGraph.Edge) -> void:
	var r := _range(e)
	var s := r.x + 55.0
	while s <= r.y - 5.0:
		for ds: float in [0.0, 4.0, 8.0, 12.0]:
			var ss := s + ds
			if ss > r.y - 5.0 or ss < r.x + 2.5:
				continue
			var p3 := graph.edge_point(e, ss)
			var q2 := p3 + e.right * (e.half + 1.0)
			if not _road_clear(q2):
				continue
			var y2 := graph.edge_y(e, ss) + SW_H
			if _board("billboard_2", Vector3(q2.x, y2, q2.y), _basis_z(-e.dir), false) >= 0:
				break
		s += 150.0


# ----------------------------------------------------------------------------------- beach

func _build_beach() -> void:
	var rows := 0
	var z := -1020.0
	while z <= 450.0:
		var h := Util.hash01(int(round(z)), 3)
		if h >= 0.3:
			var x := 788.0 + Util.hash01(int(round(z)), 4) * 24.0
			var gy := layout.height_at(x, z)
			if gy > 0.9:
				var tint := BEACH_COLS[int(Util.hash01(int(round(z)), 5) * 6.0) % 6]
				var yaw := Util.hash01(int(round(z)), 6) * TAU
				var pos := Vector3(x, gy, z)
				if _add("beach_umbrella", pos, _yaw_basis(yaw), tint) >= 0:
					rows += 1
					# two loungers, heads toward the road (-X), feet toward the sea (+X)
					var lb := _basis_z(Vector2(1.0, 0.0))
					var t1 := BEACH_COLS[(int(Util.hash01(int(round(z)), 7) * 6.0) + 2) % 6]
					var t2 := BEACH_COLS[(int(Util.hash01(int(round(z)), 8) * 6.0) + 4) % 6]
					var p1 := Vector3(x, gy, z - 1.3)
					var p2 := Vector3(x, gy, z + 1.3)
					_add("sun_lounger", p1, lb, t1)
					_add("sun_lounger", p2, lb, t2)
		z += 11.0
	# lifeguard towers
	for tz: float in [-900.0, -600.0, -300.0, 0.0, 300.0]:
		var gy := layout.height_at(800.0, tz)
		_add("lifeguard_tower", Vector3(800.0, gy, tz), _basis_z(Vector2(1.0, 0.0)), Color.WHITE, "", 
				Color(0.0, 0.0, 0.0, 0.0), true)
	# food carts
	for cz: float in [-820.0, -480.0, -140.0, 200.0]:
		var gy2 := layout.height_at(778.0, cz)
		_add("food_cart", Vector3(778.0, gy2, cz), _basis_z(Vector2(1.0, 0.0)), Color.WHITE, "",
				Color(0.0, 0.0, 0.0, 0.0), true)
	# two loose rows of palms behind the beach
	for row: int in 2:
		var px := 771.0 if row == 0 else 779.0
		var pz := -1020.0
		while pz <= 450.0:
			var hh := Util.hash01(int(round(pz)), row + 21)
			if hh > 0.12:
				var jitter := (Util.hash01(int(round(pz)), row + 31) - 0.5) * 3.0
				var gx := px + jitter
				var gy3 := layout.height_at(gx, pz)
				if gy3 > 0.9:
					var model := "palm_b" if hh < 0.75 else "palm_a"
					_add(model, Vector3(gx, gy3, pz), _yaw_basis(hh * TAU), _veg_color(hh))
			pz += 15.0


# ------------------------------------------------------------------------------------ port

func _build_port() -> void:
	for b: Dictionary in layout.blocks:
		if String(b["kind"]) != "build":
			continue
		var district := String(b["district"])
		if not PORT_DISTRICTS.has(district):
			continue
		var lot := _lot_poly(b)
		if lot.size() < 3:
			continue
		var area := float(b["area"])
		var want := int(minf(40.0, area / 900.0))
		if want < 1:
			continue
		var c: Vector2 = b["center"]
		var rng := Util.make_rng(int(round(c.x)) * 7919 + int(round(c.y)) * 104729 + 91)
		var stacks := 0
		var guard := 0
		while stacks < want and guard < want * 14:
			guard += 1
			var p := _rand_in_poly(lot, 4.0, rng, 12)
			if p.x > 1.0e17:
				continue
			var n := 2 + rng.randi_range(0, 3)
			var high := 1 + rng.randi_range(0, 2)
			var tint := CONTAINER_COLS[rng.randi_range(0, CONTAINER_COLS.size() - 1)]
			var ok := true
			var spots: Array[Vector2] = []
			for i in n:
				var q := p + Vector2((float(i) - float(n - 1) * 0.5) * 6.5, 0.0)
				if not Geometry2D.is_point_in_polygon(q, lot) or _poly_border_dist(lot, q) < 3.0:
					ok = false
					break
				if _in_building(q.x, q.y, 3.0):
					ok = false
					break
				spots.append(q)
			if not ok:
				continue
			var yaw := rng.randf() * TAU
			var placed := 0
			for q2: Vector2 in spots:
				for layer in high:
					var y := LOT_Y + float(layer) * 2.62
					if _add("container", Vector3(q2.x, y, q2.y), _yaw_basis(yaw), tint) >= 0:
						placed += 1
			if placed > 0:
				stacks += 1
	# airport stacks and cones
	var base := Vector2(-1250.0, 520.0)
	var rng2 := Util.make_rng(9973)
	var made := 0
	var guard2 := 0
	while made < 6 and guard2 < 90:
		guard2 += 1
		var p2 := base + Vector2(rng2.randf_range(-40.0, 40.0), rng2.randf_range(-30.0, 30.0))
		var tint2 := CONTAINER_COLS[rng2.randi_range(0, CONTAINER_COLS.size() - 1)]
		var n2 := 5
		var yaw2 := 0.0
		var ok2 := true
		var pts: Array[Vector2] = []
		for i in n2:
			var q3 := p2 + Vector2((float(i) - float(n2 - 1) * 0.5) * 6.5, 0.0)
			if _in_building(q3.x, q3.y) or layout.land_sdf(q3.x, q3.y) < 2.0:
				ok2 = false
				break
			pts.append(q3)
		if not ok2:
			continue
		var high2 := 3
		var put := false
		for q4: Vector2 in pts:
			for layer2 in high2:
				var gy := layout.height_at(q4.x, q4.y) + float(layer2) * 2.62
				if _add("container", Vector3(q4.x, gy, q4.y), _yaw_basis(yaw2), tint2) >= 0:
					put = true
		if put:
			made += 1
	for i in 10:
		var ang := TAU * float(i) / 10.0
		var q5 := base + Vector2(cos(ang), sin(ang)) * (16.0 + float(i % 3) * 4.0)
		var gy2 := layout.height_at(q5.x, q5.y)
		_add("traffic_cone", Vector3(q5.x, gy2, q5.y), _yaw_basis(ang))


# ---------------------------------------------------------------------------------- render

func _model(id: String) -> Dictionary:
	if _models.has(id):
		return _models[id]
	var path := VEG_DIR + id + ".glb"
	if not ResourceLoader.exists(path):
		path = PROP_DIR + id + ".glb"
	var rec := {"mesh": null, "local": Transform3D.IDENTITY, "ad": -1}
	var ps := load(path) as PackedScene
	if ps == null:
		push_warning("Props: missing model " + id)
		_models[id] = rec
		return rec
	var node := ps.instantiate()
	var mi: MeshInstance3D = null
	var stack: Array = [[node, Transform3D.IDENTITY]]
	while not stack.is_empty():
		var pair: Array = stack.pop_back()
		var n: Node = pair[0]
		var xf: Transform3D = pair[1]
		var n3 := n as Node3D
		var here := xf
		if n3 != null:
			here = xf * n3.transform
		if n is MeshInstance3D and mi == null:
			mi = n as MeshInstance3D
			rec["local"] = here
		for ch in n.get_children():
			stack.append([ch, here])
	if mi != null and mi.mesh != null:
		var src := mi.mesh
		for i in src.get_surface_count():
			var m := src.surface_get_material(i) as BaseMaterial3D
			if m != null and m.resource_name == "ad":
				rec["ad"] = i
		rec["mesh"] = PropMats.fixed_mesh(src)
	node.free()
	_models[id] = rec
	return rec


func _mesh_for(key: String) -> Mesh:
	if _variants.has(key):
		return _variants[key]
	var parts := key.split("|")
	var rec := _model(parts[0])
	var base: Mesh = rec["mesh"]
	if parts.size() < 2 or base == null:
		return base
	var ad := int(rec["ad"])
	if ad < 0:
		return base
	var tex := load(AD_DIR + parts[1] + ".png") as Texture2D
	var out := base.duplicate() as Mesh
	var m := ShaderMaterial.new()
	m.shader = AD_SHADER
	m.set_shader_parameter("tex", tex)
	out.surface_set_material(ad, m)
	_variants[key] = out
	return out


func _flush() -> void:
	for key: String in _buckets:
		var mesh := _mesh_for(key)
		if mesh == null:
			continue
		var model := key.split("|")[0]
		var cells: Dictionary = _buckets[key]
		var by_cell := {}
		var local: Transform3D = _model(model)["local"]
		for cell: Vector2i in cells:
			var b: Dictionary = cells[cell]
			var xs: Array = b["x"]
			var n := xs.size()
			if n == 0:
				continue
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.use_custom_data = true
			mm.mesh = mesh
			mm.instance_count = n
			var cs: Array = b["c"]
			var us: Array = b["u"]
			for i in n:
				var xf: Transform3D = xs[i]
				mm.set_instance_transform(i, xf * local)
				mm.set_instance_color(i, cs[i])
				mm.set_instance_custom_data(i, us[i])
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "%s_%d_%d" % [key.replace("|", "_"), cell.x, cell.y]
			mmi.multimesh = mm
			var vr := float(VIS_RANGE.get(model, VIS_DEFAULT))
			mmi.visibility_range_end = vr
			mmi.visibility_range_end_margin = 15.0
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if NO_SHADOW.has(model) \
					else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			add_child(mmi)
			by_cell[cell] = mm
		_mm_by_key[key] = by_cell
	# resolve the signal instances now that the MultiMeshes exist
	var tl: Dictionary = _mm_by_key.get("traffic_light", {})
	for rec: Dictionary in _signals:
		var cell: Vector2i = rec["cell"]
		if tl.has(cell):
			rec["mm"] = tl[cell]
		else:
			rec["state"] = -1
	var keep: Array = []
	for rec: Dictionary in _signals:
		if rec["mm"] != null:
			keep.append(rec)
	_signals = keep


# ------------------------------------------------------------------------------- colliders

## Thin street furniture: solid for walkers and vehicles, ignored by bullets, sight lines and the camera.
const THIN := {
	"street_lamp": true, "street_lamp_double": true, "traffic_light": true,
	"palm_a": true, "palm_b": true, "tree_a": true, "tree_b": true,
	"bench": true, "trash_can": true, "hydrant": true, "bollard": true,
	"news_box": true, "mailbox": true, "stop_sign": true, "planter": true, "barrier": true,
	"cafe_table": true, "crate": true, "barrel": true, "market_stall": true, "marina_sign": true,
}

func _collider_spec(model: String) -> Array:
	match model:
		"street_lamp", "street_lamp_double", "traffic_light":
			return [[1, Vector3(0.16, 7.0, 0.0), Vector3(0.0, 3.5, 0.0)]]
		"palm_a", "palm_b", "tree_a", "tree_b":
			return [[1, Vector3(0.28, 5.0, 0.0), Vector3(0.0, 2.5, 0.0)]]
		"bench":
			return [[0, Vector3(1.8, 0.9, 0.5), Vector3(0.0, 0.45, 0.0)]]
		"bus_stop":
			return [[0, Vector3(4.6, 2.6, 1.4), Vector3(0.0, 1.3, 0.0)]]
		"trash_can":
			return [[1, Vector3(0.33, 1.0, 0.0), Vector3(0.0, 0.5, 0.0)]]
		"hydrant":
			return [[1, Vector3(0.22, 0.75, 0.0), Vector3(0.0, 0.375, 0.0)]]
		"bollard":
			return [[1, Vector3(0.11, 0.9, 0.0), Vector3(0.0, 0.45, 0.0)]]
		"news_box":
			return [[0, Vector3(0.5, 1.15, 0.45), Vector3(0.0, 0.575, 0.0)]]
		"mailbox":
			return [[0, Vector3(0.55, 1.2, 0.55), Vector3(0.0, 0.6, 0.0)]]
		"dumpster":
			return [[0, Vector3(2.1, 1.3, 1.2), Vector3(0.0, 0.65, 0.0)]]
		"barrier":
			return [[0, Vector3(2.0, 0.85, 0.6), Vector3(0.0, 0.425, 0.0)]]
		"stop_sign":
			return [[1, Vector3(0.04, 3.0, 0.0), Vector3(0.0, 1.5, 0.0)]]
		"container":
			return [[0, Vector3(6.1, 2.6, 2.45), Vector3(0.0, 1.3, 0.0)]]
		"billboard_1":
			return [[0, Vector3(12.0, 5.0, 0.5), Vector3(0.0, 9.5, 0.0)],
					[1, Vector3(0.25, 7.0, 0.0), Vector3(4.5, 3.5, 0.0)],
					[1, Vector3(0.25, 7.0, 0.0), Vector3(-4.5, 3.5, 0.0)]]
		"billboard_2":
			return [[0, Vector3(4.4, 6.0, 0.4), Vector3(0.0, 6.0, 0.0)],
					[1, Vector3(0.2, 3.0, 0.0), Vector3(0.0, 1.5, 0.0)]]
		"lifeguard_tower":
			return [[0, Vector3(3.2, 2.2, 3.2), Vector3(0.0, 3.2, 0.0)]]
		"food_cart":
			return [[0, Vector3(2.6, 2.2, 1.6), Vector3(0.0, 1.1, 0.0)]]
		"fountain":
			return [[1, Vector3(4.0, 0.7, 0.0), Vector3(0.0, 0.35, 0.0)]]
		"planter":
			return [[0, Vector3(1.8, 1.0, 0.7), Vector3(0.0, 0.5, 0.0)]]
		"market_stall":
			return [[0, Vector3(3.3, 2.6, 2.3), Vector3(0.0, 1.3, 0.0)]]
		"cafe_table":
			return [[1, Vector3(0.5, 0.8, 0.0), Vector3(0.0, 0.4, 0.0)]]
		"kiosk":
			return [[0, Vector3(4.3, 2.9, 3.1), Vector3(0.0, 1.45, 0.0)]]
		"cinema_screen":
			return [[0, Vector3(15.0, 11.5, 0.6), Vector3(0.0, 5.75, -0.15)],
					[0, Vector3(1.0, 1.9, 0.8), Vector3(-8.5, 0.95, 0.2)],
					[0, Vector3(1.0, 1.9, 0.8), Vector3(8.5, 0.95, 0.2)]]
		"crate":
			return [[0, Vector3(0.84, 0.6, 0.84), Vector3(0.0, 0.3, 0.0)]]
		"barrel":
			return [[1, Vector3(0.36, 0.9, 0.0), Vector3(0.0, 0.45, 0.0)]]
		"marina_sign":
			return [[1, Vector3(0.14, 5.6, 0.0), Vector3(-5.0, 2.8, 0.0)],
					[1, Vector3(0.14, 5.6, 0.0), Vector3(5.0, 2.8, 0.0)]]
	return []


func _build_colliders() -> void:
	for p: Dictionary in placements:
		var model: String = p["model"]
		var spec := _collider_spec(model)
		if spec.is_empty():
			continue
		var pos: Vector3 = p["pos"]
		var basis: Basis = p["basis"]
		var body := _body(_cell(pos), THIN.has(model))
		for entry: Array in spec:
			var kind: int = entry[0]
			var size: Vector3 = entry[1]
			var off: Vector3 = entry[2]
			var shape: Shape3D = null
			if kind == 1:
				var cy := CylinderShape3D.new()
				cy.radius = size.x
				cy.height = size.y
				shape = cy
			else:
				var bx := BoxShape3D.new()
				bx.size = size
				shape = bx
			var cs := CollisionShape3D.new()
			cs.shape = shape
			cs.transform = Transform3D(basis, pos + basis * off)
			body.add_child(cs)
			(p["shapes"] as Array).append(cs)


## Takes one placed prop out of the static world: its MultiMesh instance is hidden and its colliders
## are switched off. `index` is the position in `placements`. Returns what a loose copy needs to look
## the same: {model, mesh, transform, local, color, custom, thin, spec} (transform = the placement frame,
## local = the mesh node's transform inside the GLB, spec = _collider_spec(model), the collider
## boxes/cylinders in the prop's local space), or {} when the index is unknown or the prop was already taken.
func detach(index: int) -> Dictionary:
	if index < 0 or index >= placements.size():
		return {}
	var p: Dictionary = placements[index]
	if bool(p.get("taken", false)):
		return {}
	var by_cell: Dictionary = _mm_by_key.get(p["key"], {})
	var mm: MultiMesh = by_cell.get(p["cell"], null)
	if mm == null:
		return {}
	p["taken"] = true
	var slot: int = p["slot"]
	# the placement frame comes from the record, not from a MultiMesh read-back (which is unreliable
	# while physics interpolation is on, and empty in a headless run)
	var xf := Transform3D(p["basis"] as Basis, p["pos"] as Vector3)
	mm.set_instance_transform(slot, Transform3D(Basis().scaled(Vector3.ZERO), xf.origin))
	for cs: CollisionShape3D in p["shapes"]:
		cs.set_deferred(&"disabled", true)
	return {"model": p["model"], "mesh": mm.mesh, "transform": xf, "local": model_local(p["model"]),
			"color": p["color"], "custom": p["custom"], "thin": THIN.has(p["model"]),
			"spec": _collider_spec(p["model"])}


## Transform of the mesh node inside a model's GLB, relative to the placement frame.
func model_local(model_id: String) -> Transform3D:
	return _model(model_id)["local"]


func _body(cell: Vector2i, thin: bool = false) -> StaticBody3D:
	var key := Vector3i(cell.x, cell.y, 1 if thin else 0)
	if _bodies.has(key):
		return _bodies[key]
	var b := StaticBody3D.new()
	b.name = "Cell_%d_%d%s" % [cell.x, cell.y, "_thin" if thin else ""]
	b.collision_layer = Game.LAYER_PROP if thin else Game.LAYER_WORLD
	b.collision_mask = 0
	b.set_meta(&"surface", "metal" if thin else "concrete")
	add_child(b)
	_bodies[key] = b
	return b
