class_name Monorail
extends Node3D
## The San Verano monorail: a scenic elevated railway looping through the city centre on the medians
## of four boulevards.
##
## Path: A(-620,-530) -> B(-380,-530) -> C(-380,-170) -> D(-620,-170) -> A, in travel order, every
## corner rounded with R = 24 m, so the lap is 2*192 + 2*312 + 2*pi*24 = 1158.8 m. The top of the
## guideway beam is at y = 18.0 everywhere. The path is kept as eight arc-length parametrised pieces
## (four straights and four arcs) so path_point() and path_dir() are exact.
##
## The guideway and the piers are one MultiMesh each; the two stations and the twelve cars are the
## lead agent's Blender models (assets/models/landmarks/monorail_*.glb) with plain box placeholders
## for when a model is missing or not imported yet. Everything the module moves in _process opts out
## of physics interpolation.

const BEAM_TOP_Y := 18.0
const BEAM_H := 1.2
const BEAM_W := 0.9
const CORNER_R := 24.0
const STRAIGHT_STEP := 6.0
const ARC_STEP := 3.0
const BEAM_MODEL_LEN := 6.0
const STATION_LEN := 44.0
const SPEED := 10.0
const TRAIN_COUNT := 3
const CARS_PER_TRAIN := 4
const CAR_SLOT := 11.4
const BOGIE := 3.6
const PIER_SPACING := 28.0
const PIER_MIN := 20.0
const PIER_MAX := 40.0
const PROP_CLEAR := 3.0
const MEDIAN_CLEAR := 1.5
const STATION_CLEAR := 24.0

const MODELS := "res://assets/models/landmarks/"
const BEAM_MODEL := MODELS + "monorail_beam.glb"
const PIER_MODEL := MODELS + "monorail_pier.glb"
const STATION_MODEL := MODELS + "monorail_station.glb"
const FRONT_MODEL := MODELS + "monorail_front.glb"
const MID_MODEL := MODELS + "monorail_mid.glb"
const TAIL_MODEL := MODELS + "monorail_tail.glb"

## Corners of the loop, in travel order, as (x, z).
const CORNERS: Array[Vector2] = [Vector2(-620.0, -530.0), Vector2(-380.0, -530.0),
		Vector2(-380.0, -170.0), Vector2(-620.0, -170.0)]
## Station centres, on the medians of the two long sides.
const STATIONS: Array[Vector2] = [Vector2(-620.0, -350.0), Vector2(-380.0, -350.0)]
## Props that stand in the boulevard medians and must keep 3 m clear of a pier.
const MEDIAN_MODELS: Array[String] = ["street_lamp_double", "palm_a", "palm_b"]

## The last build's summary line, printed once by build() (read by the autotest).
var built_line := ""
## Platform lights of the two stations, for the baked street lighting ({pos, color, radius}).
var lamps: Array = []

var _pieces: Array[Dictionary] = []      # the eight path pieces, in travel order
var _straights: Array[Dictionary] = []   # the four straight pieces, in travel order
var _lap := 0.0
var _built := false
var _running := true
var _beam_count := 0

var _straight_props: Array = []          # per straight: arc lengths of the median props on it
var _straight_stations: Array = []       # per straight: arc lengths of the station centres on it
var _station_s: Array[float] = []
var _station_dir: Array[Vector3] = []
var _station_pos: Array[Vector3] = []

var _pier_pos: Array[Vector3] = []
var _pier_basis: Array[Basis] = []

var _trains: Array[Node3D] = []
var _cars: Array[MeshInstance3D] = []
var _train_s: PackedFloat64Array = PackedFloat64Array()
var _front: PackedVector3Array = PackedVector3Array()
var _car_meshes := {}


# ------------------------------------------------------------------------------ public API

## Builds the whole module once. `main` is the world node; main.props is the already built Props.
func build(main: Node) -> void:
	if _built:
		return
	_built = true
	_make_path()
	_collect_props(main)
	_station_data()
	_plan_piers()
	_build_guideway()
	_build_piers()
	_build_stations()
	_build_colliders()
	_build_trains()
	built_line = "MONORAIL built: lap %.1f m, %d piers, %d beam segments, %d trains, %d cars" % [
			_lap, _pier_pos.size(), _beam_count, TRAIN_COUNT, _cars.size()]
	print(built_line)


func train_count() -> int:
	return TRAIN_COUNT


func car_count() -> int:
	return CARS_PER_TRAIN * TRAIN_COUNT


## The length of one lap in metres.
func lap_length() -> float:
	return _lap


## World point on top of the guideway beam at arc length s (wraps around the loop).
func path_point(s: float) -> Vector3:
	if _pieces.is_empty() or _lap <= 0.0:
		return Vector3(0.0, BEAM_TOP_Y, 0.0)
	var t := fposmod(s, _lap)
	var pc := _piece_at(t)
	var u := t - float(pc["s0"])
	if bool(pc["arc"]):
		var phi := float(pc["phi0"]) + float(pc["dphi"]) * (u / float(pc["len"]))
		var c: Vector2 = pc["c"]
		return Vector3(c.x + cos(phi) * CORNER_R, BEAM_TOP_Y, c.y + sin(phi) * CORNER_R)
	var p0: Vector2 = pc["p0"]
	var d: Vector2 = pc["dir"]
	return Vector3(p0.x + d.x * u, BEAM_TOP_Y, p0.y + d.y * u)


## Unit tangent of travel at arc length s.
func path_dir(s: float) -> Vector3:
	if _pieces.is_empty() or _lap <= 0.0:
		return Vector3(1.0, 0.0, 0.0)
	var t := fposmod(s, _lap)
	var pc := _piece_at(t)
	var u := t - float(pc["s0"])
	if bool(pc["arc"]):
		var phi := float(pc["phi0"]) + float(pc["dphi"]) * (u / float(pc["len"]))
		var sgn := signf(float(pc["dphi"]))
		return Vector3(-sin(phi) * sgn, 0.0, cos(phi) * sgn)
	var d: Vector2 = pc["dir"]
	return Vector3(d.x, 0.0, d.y)


## World position of the centre of the front car of train i.
func train_position(i: int) -> Vector3:
	if i < 0 or i >= _front.size():
		return Vector3.ZERO
	return _front[i]


## Moves every train by delta seconds at the constant line speed.
func advance(delta: float) -> void:
	if _lap <= 0.0 or _cars.is_empty() or delta == 0.0:
		return
	var step := delta * SPEED
	for i in _train_s.size():
		_train_s[i] = fposmod(_train_s[i] + step, _lap)
	_place_trains()


## Arc length of the centre of the front car of train i.
func train_s(i: int) -> float:
	if i < 0 or i >= _train_s.size():
		return 0.0
	return _train_s[i]


## Puts the front car of train i at arc length s (the scripted views use it).
func set_train_s(i: int, s: float) -> void:
	if i < 0 or i >= _train_s.size() or _lap <= 0.0:
		return
	_train_s[i] = fposmod(s, _lap)
	_place_trains()


func station_count() -> int:
	return _station_pos.size()


## World position of station i (on top of the beam, at the middle of the platforms).
func station_position(i: int) -> Vector3:
	if i < 0 or i >= _station_pos.size():
		return Vector3.ZERO
	return _station_pos[i]


## Arc length of the middle of station i.
func station_s(i: int) -> float:
	if i < 0 or i >= _station_s.size():
		return 0.0
	return _station_s[i]


## Pauses or resumes the trains (the autotest drives advance() itself).
func set_running(on: bool) -> void:
	_running = on


func _process(delta: float) -> void:
	if _running:
		advance(delta)


# ------------------------------------------------------------------------------ the path

func _make_path() -> void:
	var n := CORNERS.size()
	var s := 0.0
	for i in n:
		var p := CORNERS[i]
		var d_in := _corner_dir(i, true)
		var d_out := _corner_dir(i, false)
		var c := p + (d_out - d_in) * CORNER_R
		var start := p - d_in * CORNER_R
		var end := p + d_out * CORNER_R
		var phi0 := (start - c).angle()
		var phi1 := (end - c).angle()
		var dphi := wrapf(phi1 - phi0, -PI, PI)
		var alen := CORNER_R * absf(dphi)
		var arc := {"arc": true, "s0": s, "len": alen, "c": c, "phi0": phi0, "dphi": dphi}
		_pieces.append(arc)
		s += alen
		# the straight that leaves this corner runs to the start of the next corner's arc
		var nxt := _arc_start((i + 1) % n)
		var st := {"arc": false, "s0": s, "len": end.distance_to(nxt), "p0": end,
				"dir": (nxt - end).normalized()}
		_pieces.append(st)
		_straights.append(st)
		s += float(st["len"])
	_lap = s


func _corner_dir(i: int, incoming: bool) -> Vector2:
	var n := CORNERS.size()
	var p := CORNERS[i]
	if incoming:
		return (p - CORNERS[(i + n - 1) % n]).normalized()
	return (CORNERS[(i + 1) % n] - p).normalized()


func _arc_start(i: int) -> Vector2:
	return CORNERS[i] - _corner_dir(i, true) * CORNER_R


func _piece_at(t: float) -> Dictionary:
	for pc: Dictionary in _pieces:
		if t < float(pc["s0"]) + float(pc["len"]):
			return pc
	return _pieces[_pieces.size() - 1]


## The number of beam segments a piece is cut into (6 m on the straights, 3 m on the arcs).
func _segments(pc: Dictionary) -> int:
	var step := ARC_STEP if bool(pc["arc"]) else STRAIGHT_STEP
	return maxi(1, int(round(float(pc["len"]) / step)))


# ------------------------------------------------------------------------------ median props

func _collect_props(main: Node) -> void:
	_straight_props.clear()
	for i in _straights.size():
		var per: Array = []
		_straight_props.append(per)
	var node: Node = null
	if main != null:
		var v: Variant = main.get("props")
		if v is Node:
			node = v as Node
	if node == null:
		return
	var list: Variant = node.get("placements")
	if not (list is Array):
		return
	for rec: Variant in (list as Array):
		if not (rec is Dictionary):
			continue
		var d: Dictionary = rec
		if not (d.has("model") and d.has("pos")):
			continue
		if not MEDIAN_MODELS.has(String(d["model"])):
			continue
		var p: Vector3 = d["pos"]
		var q := Vector2(p.x, p.z)
		for i in _straights.size():
			var st: Dictionary = _straights[i]
			var p0: Vector2 = st["p0"]
			var dir: Vector2 = st["dir"]
			var rel := q - p0
			var t := rel.dot(dir)
			if t < 0.0 or t > float(st["len"]):
				continue
			if absf(rel.x * dir.y - rel.y * dir.x) > MEDIAN_CLEAR:
				continue
			var per: Array = _straight_props[i]
			per.append(t)


func _station_data() -> void:
	_station_s.clear()
	_station_dir.clear()
	_station_pos.clear()
	_straight_stations.clear()
	for i in _straights.size():
		var per: Array[float] = []
		_straight_stations.append(per)
	for c: Vector2 in STATIONS:
		for i in _straights.size():
			var st: Dictionary = _straights[i]
			var p0: Vector2 = st["p0"]
			var dir: Vector2 = st["dir"]
			var rel := c - p0
			var t := rel.dot(dir)
			if t < -0.01 or t > float(st["len"]) + 0.01:
				continue
			if absf(rel.x * dir.y - rel.y * dir.x) > 0.01:
				continue
			var per: Array[float] = _straight_stations[i]
			per.append(t)
			var s := float(st["s0"]) + t
			_station_s.append(s)
			_station_pos.append(Vector3(c.x, BEAM_TOP_Y, c.y))
			_station_dir.append(path_dir(s))
			break


# ------------------------------------------------------------------------------ piers

## Plans the pier positions: the midpoints between consecutive median props 20..40 m apart, a pier
## every ~30 m where there are none, cleaned so that consecutive piers on a straight stay 20..40 m
## apart, no pier comes within 3 m of a median prop and none within 24 m of a station centre.
func _plan_piers() -> void:
	_pier_pos.clear()
	_pier_basis.clear()
	for i in _straights.size():
		var st: Dictionary = _straights[i]
		var length := float(st["len"])
		var props: Array = _straight_props[i]
		props.sort()
		var blocked: Array[float] = _straight_stations[i]
		var cand: Array[float] = []
		for k in range(1, props.size()):
			var gap := float(props[k]) - float(props[k - 1])
			if gap >= PIER_MIN and gap <= PIER_MAX:
				cand.append((float(props[k]) + float(props[k - 1])) * 0.5)
		if cand.is_empty():
			cand = _even_positions(length)
		var chosen: Array[float] = []
		var last := -100000.0
		for t: float in cand:
			if t - last < PIER_MIN:
				continue
			if _near_station(blocked, t) or _near_prop(props, t):
				continue
			chosen.append(t)
			last = t
		_fill_piers(chosen, props, blocked)
		var dir: Vector2 = st["dir"]
		var p0: Vector2 = st["p0"]
		var d3 := Vector3(dir.x, 0.0, dir.y)
		var basis := Basis(d3, Vector3.UP, d3.cross(Vector3.UP))
		for t: float in chosen:
			_pier_pos.append(Vector3(p0.x + dir.x * t, BEAM_TOP_Y, p0.y + dir.y * t))
			_pier_basis.append(basis)


## Splits gaps wider than PIER_MAX unless a station zone (which has its own piers) is inside.
func _fill_piers(chosen: Array[float], props: Array, blocked: Array[float]) -> void:
	var guard := 0
	while guard < 12:
		guard += 1
		var inserted := false
		for k in range(chosen.size() - 1):
			if chosen[k + 1] - chosen[k] <= PIER_MAX:
				continue
			if _station_between(blocked, chosen[k], chosen[k + 1]):
				continue
			var lo := chosen[k] + PIER_MIN
			var hi := chosen[k + 1] - PIER_MIN
			var spot := _free_spot((chosen[k] + chosen[k + 1]) * 0.5, lo, hi, props, blocked)
			if spot < 0.0:
				continue
			chosen.insert(k + 1, spot)
			inserted = true
			break
		if not inserted:
			return


func _even_positions(length: float) -> Array[float]:
	var n := maxi(1, int(round(length / PIER_SPACING)))
	var sp := length / float(n)
	var out: Array[float] = []
	for k in n:
		out.append(sp * (float(k) + 0.5))
	return out


func _free_spot(mid: float, lo: float, hi: float, props: Array, blocked: Array[float]) -> float:
	if hi < lo:
		lo = (lo + hi) * 0.5
		hi = lo
	var off := 0.0
	while off <= (hi - lo) * 0.5 + 0.01:
		for sgn: float in [-1.0, 1.0]:
			var t := mid + sgn * off
			if t < lo or t > hi:
				continue
			if _near_prop(props, t) or _near_station(blocked, t):
				continue
			return t
		off += 0.5
	return -1.0


func _near_prop(props: Array, t: float) -> bool:
	for p: Variant in props:
		if absf(float(p) - t) < PROP_CLEAR:
			return true
	return false


func _near_station(blocked: Array[float], t: float) -> bool:
	for s: float in blocked:
		if absf(s - t) < STATION_CLEAR:
			return true
	return false


func _station_between(blocked: Array[float], a: float, b: float) -> bool:
	for s: float in blocked:
		if s > a and s < b:
			return true
	return false


func _build_piers() -> void:
	var mesh: Mesh = null
	var off := Vector3.ZERO
	var src := _load_scene(PIER_MODEL)
	if src != null:
		mesh = _first_mesh(src)
		src.free()
	if mesh == null:
		var box := BoxMesh.new()
		box.size = Vector3(1.0, 14.8, 1.4)
		box.material = PropMats.prop(Color(0.46, 0.45, 0.43), 0.9, 0.0)
		mesh = box
		off = Vector3(0.0, -8.6, 0.0)
	mesh = PropMats.fixed_mesh(mesh)
	var xforms: Array[Transform3D] = []
	for i in _pier_pos.size():
		xforms.append(Transform3D(_pier_basis[i], _pier_pos[i] + off))
	_multimesh("Piers", mesh, xforms)


# ------------------------------------------------------------------------------ guideway

func _build_guideway() -> void:
	var mesh: Mesh = null
	var off := Vector3.ZERO
	var src := _load_scene(BEAM_MODEL)
	if src != null:
		mesh = _first_mesh(src)
		src.free()
	if mesh == null:
		var box := BoxMesh.new()
		box.size = Vector3(BEAM_MODEL_LEN, BEAM_H, BEAM_W)
		box.material = PropMats.prop(Color(0.62, 0.61, 0.58), 0.85, 0.0)
		mesh = box
		off = Vector3(0.0, -BEAM_H * 0.5, 0.0)
	mesh = PropMats.fixed_mesh(mesh)
	var xforms: Array[Transform3D] = []
	for pc: Dictionary in _pieces:
		var n := _segments(pc)
		var step := float(pc["len"]) / float(n)
		for k in n:
			var s0 := float(pc["s0"]) + step * float(k)
			var a := path_point(s0)
			var b := path_point(s0 + step)
			var chord := b - a
			var x := chord.normalized()
			if chord.length_squared() < 1e-9:
				x = path_dir(s0 + step * 0.5)
			var z := x.cross(Vector3.UP)
			var basis := Basis(x * (step / BEAM_MODEL_LEN), Vector3.UP, z)
			xforms.append(Transform3D(basis, (a + b) * 0.5 + off))
	_beam_count = xforms.size()
	_multimesh("Guideway", mesh, xforms)


func _multimesh(node_name: String, mesh: Mesh, xforms: Array[Transform3D]) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
	mm.custom_aabb = AABB(Vector3(-700.0, 0.0, -600.0), Vector3(400.0, 40.0, 500.0))
	var node := MultiMeshInstance3D.new()
	node.name = node_name
	node.multimesh = mm
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	node.visibility_range_end = 1500.0
	add_child(node)
	return node


# ------------------------------------------------------------------------------ stations

func _build_stations() -> void:
	lamps.clear()
	var have_model := ResourceLoader.exists(STATION_MODEL)
	var mat := PropMats.prop(Color(0.66, 0.65, 0.62), 0.85, 0.0)
	for i in _station_pos.size():
		var node := Node3D.new()
		node.name = "Station_%d" % i
		add_child(node)
		var d := _station_dir[i]
		var basis := Basis(d, Vector3.UP, d.cross(Vector3.UP))
		_set_xform(node, Transform3D(basis, _station_pos[i]))
		# the platform lighting spills onto the boulevard below (the baked light map is top-down)
		for lx: float in [-15.0, -5.0, 5.0, 15.0]:
			lamps.append({"pos": _station_pos[i] + d * lx + Vector3(0.0, -2.5, 0.0),
					"color": Color(1.0, 0.86, 0.62), "radius": 15.0})
		if have_model:
			var n := _load_scene(STATION_MODEL)
			if n != null:
				PropMats.fix(n)
				node.add_child(n)
				_shadows(n)
				continue
		for side: float in [-1.0, 1.0]:
			var mi := MeshInstance3D.new()
			var box := BoxMesh.new()
			box.size = Vector3(STATION_LEN, 0.6, 2.65)
			box.material = mat
			mi.mesh = box
			mi.position = Vector3(0.0, 0.0, side * 2.875)
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			node.add_child(mi)


# ------------------------------------------------------------------------------ colliders

func _build_colliders() -> void:
	var body := StaticBody3D.new()
	body.name = "MonorailBody"
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	add_child(body)
	for i in _pier_pos.size():
		_add_box(body, Vector3(1.0, 16.0, 1.4), _pier_pos[i] + Vector3(0.0, -8.0, 0.0), _pier_basis[i])
	for st: Dictionary in _straights:
		var dir: Vector2 = st["dir"]
		var p0: Vector2 = st["p0"]
		var half := float(st["len"]) * 0.5
		var d3 := Vector3(dir.x, 0.0, dir.y)
		var pos := Vector3(p0.x + dir.x * half, BEAM_TOP_Y - BEAM_H * 0.5, p0.y + dir.y * half)
		_add_box(body, Vector3(float(st["len"]), BEAM_H, BEAM_W), pos,
				Basis(d3, Vector3.UP, d3.cross(Vector3.UP)))
	for pc: Dictionary in _pieces:
		if not bool(pc["arc"]):
			continue
		var n := _segments(pc)
		var step := float(pc["len"]) / float(n)
		for k in n:
			var s0 := float(pc["s0"]) + step * float(k)
			var a := path_point(s0)
			var b := path_point(s0 + step)
			var chord := b - a
			var d3 := chord.normalized()
			if chord.length_squared() < 1e-9:
				d3 = path_dir(s0 + step * 0.5)
			var mid := (a + b) * 0.5 + Vector3(0.0, -BEAM_H * 0.5, 0.0)
			_add_box(body, Vector3(step, BEAM_H, BEAM_W), mid,
					Basis(d3, Vector3.UP, d3.cross(Vector3.UP)))
	for i in _station_pos.size():
		var d := _station_dir[i]
		var sb := Basis(d, Vector3.UP, d.cross(Vector3.UP))
		_add_box(body, Vector3(STATION_LEN, 0.6, 8.4), _station_pos[i], sb)
		# the three piers of the station model stand in the median; their footing is 1.7 x 2.1 m
		for px: float in [-16.0, 0.0, 16.0]:
			_add_box(body, Vector3(1.7, 16.0, 2.1), _station_pos[i] + d * px + Vector3(0.0, -8.0, 0.0), sb)


func _add_box(body: StaticBody3D, size: Vector3, pos: Vector3, basis := Basis.IDENTITY) -> void:
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = size
	cs.shape = sh
	cs.transform = Transform3D(basis, pos)
	body.add_child(cs)


# ------------------------------------------------------------------------------ trains

func _build_trains() -> void:
	var meshes: Array[Mesh] = [_car_mesh(FRONT_MODEL), _car_mesh(MID_MODEL), _car_mesh(MID_MODEL),
			_car_mesh(TAIL_MODEL)]
	for i in TRAIN_COUNT:
		var train := Node3D.new()
		train.name = "Train_%d" % i
		train.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		add_child(train)
		_trains.append(train)
		for k in CARS_PER_TRAIN:
			var mi := MeshInstance3D.new()
			mi.name = "Car_%d" % k
			mi.mesh = meshes[k]
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			mi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
			train.add_child(mi)
			PropMats.fix(mi)
			_cars.append(mi)
		_train_s.append(_lap * float(i) / float(TRAIN_COUNT))
		_front.append(Vector3.ZERO)
	_place_trains()


func _car_mesh(path: String) -> Mesh:
	if _car_meshes.has(path):
		return _car_meshes[path] as Mesh
	var mesh: Mesh = null
	var src := _load_scene(path)
	if src != null:
		mesh = _first_mesh(src)
		src.free()
	if mesh != null:
		mesh = PropMats.fixed_mesh(mesh)
	else:
		# the placeholder body spans y 0.25..3.25 and z -1.45..1.45, like the model
		mesh = _box_mesh(Vector3(11.0, 3.0, 2.9), Vector3(0.0, 1.75, 0.0),
				PropMats.prop(Color(0.92, 0.92, 0.90), 0.55, 0.10))
	_car_meshes[path] = mesh
	return mesh


func _place_trains() -> void:
	var k := 0
	for i in _trains.size():
		var base := _train_s[i]
		for c in CARS_PER_TRAIN:
			if k >= _cars.size():
				return
			var xf := _car_transform(base - float(c) * CAR_SLOT)
			_set_xform(_cars[k], xf)
			if c == 0:
				_front[i] = xf.origin
			k += 1


## The car sits between its two bogies: the midpoint of the path points at s -+ 3.6, with local +X
## pointing from the rear bogie to the front one. Up is always +Y.
func _car_transform(s: float) -> Transform3D:
	var a := path_point(s - BOGIE)
	var b := path_point(s + BOGIE)
	var mid := (a + b) * 0.5
	var chord := b - a
	var x := chord.normalized() if chord.length_squared() > 1e-9 else path_dir(s)
	var z := x.cross(Vector3.UP)
	if z.length_squared() < 1e-9:
		z = Vector3(0.0, 0.0, 1.0)
	return Transform3D(Basis(x, Vector3.UP, z.normalized()), mid)


# ------------------------------------------------------------------------------ helpers

func _set_xform(node: Node3D, xf: Transform3D) -> void:
	if node.is_inside_tree():
		node.global_transform = xf
	else:
		node.transform = xf


func _load_scene(path: String) -> Node3D:
	if not ResourceLoader.exists(path):
		return null
	var ps := load(path) as PackedScene
	if ps == null:
		return null
	var n := ps.instantiate()
	if n is Node3D:
		return n as Node3D
	n.free()
	return null


func _first_mesh(root: Node) -> Mesh:
	if root is MeshInstance3D:
		var own := (root as MeshInstance3D).mesh
		if own != null:
			return own
	for n: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			return mi.mesh
	return null


func _shadows(root: Node) -> void:
	if root is MeshInstance3D:
		(root as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	for n: Node in root.find_children("*", "MeshInstance3D", true, false):
		(n as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON


## A box with its pivot where the caller wants it (the car and station placeholders need an off-centre
## body, which a BoxMesh cannot express).
func _box_mesh(size: Vector3, centre: Vector3, mat: Material) -> ArrayMesh:
	var mb := MeshBuilder.new()
	var lo := centre - size * 0.5
	var hi := centre + size * 0.5
	var a := Vector3(lo.x, lo.y, lo.z)
	var b := Vector3(hi.x, lo.y, lo.z)
	var c := Vector3(hi.x, lo.y, hi.z)
	var d := Vector3(lo.x, lo.y, hi.z)
	var e := Vector3(lo.x, hi.y, lo.z)
	var f := Vector3(hi.x, hi.y, lo.z)
	var g := Vector3(hi.x, hi.y, hi.z)
	var k := Vector3(lo.x, hi.y, hi.z)
	mb.quad_to(a, b, c, d, Vector3.DOWN)
	mb.quad_to(e, f, g, k, Vector3.UP)
	mb.quad_to(a, b, f, e, Vector3(0.0, 0.0, -1.0))
	mb.quad_to(d, c, g, k, Vector3(0.0, 0.0, 1.0))
	mb.quad_to(a, d, k, e, Vector3(-1.0, 0.0, 0.0))
	mb.quad_to(b, c, g, f, Vector3(1.0, 0.0, 0.0))
	var mesh := mb.to_mesh()
	mesh.surface_set_material(0, mat)
	return mesh
