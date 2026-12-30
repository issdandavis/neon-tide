class_name CityLayout
extends RefCounted
## Hand-authored map of San Verano: land masses, height field, shore map.
## Coordinates: X = east, Z = south, metres. Sea level is y = 0.

const CITY_Y := 2.0          # road surface height
const GROUND_Y := 1.94       # terrain height under the city
const SIDEWALK_H := 0.15

const X0 := -1750.0
const Z0 := -1450.0
const X1 := 1150.0
const Z1 := 1350.0

# Land masses (centre x,z / half extents / corner radius).
const MAIN_C := Vector2(-800.0, -450.0)
const MAIN_H := Vector2(720.0, 760.0)
const MAIN_R := 140.0
const BEACH_C := Vector2(550.0, -300.0)
const BEACH_H := Vector2(330.0, 800.0)
const BEACH_R := 170.0
const AIRPORT_C := Vector2(-700.0, 800.0)
const AIRPORT_H := Vector2(700.0, 300.0)
const AIRPORT_R := 120.0
const CAY_C := Vector2(70.0, -150.0)
const CAY_R := Vector2(100.0, 140.0)
const LIGHT_C := Vector2(830.0, 650.0)
const LIGHT_R := 38.0
# Hills (x, z, height).
const HILL1 := Vector3(-1230.0, -960.0, 60.0)
const HILL2 := Vector3(-1050.0, -1100.0, 38.0)

const SHORE_MAP_SIZE := 512

var shore_map: ImageTexture
var map_rect := Vector4(X0, Z0, 1.0 / (X1 - X0), 1.0 / (Z1 - Z0))
var graph := RoadGraph.new()
var blocks: Array[Dictionary] = []

const K := RoadGraph.Kind
const MAIN_XS := [-1340.0, -1220.0, -1100.0, -980.0, -860.0, -740.0, -620.0, -500.0, -380.0, -260.0, -140.0]
const MAIN_ZS := [-1130.0, -1010.0, -890.0, -770.0, -650.0, -530.0, -410.0, -290.0, -170.0, -50.0, 70.0, 190.0]
const MAIN_XK := [0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 2]
const MAIN_ZK := [0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 0]
const MAIN_XN := ["Av. del Puerto", "Av. Coral", "Av. Los Pinos", "Av. del Parque", "Av. Santa Clara", "Av. Las Palmas", "Av. Central", "Av. del Sol", "Av. de la Luna", "Av. del Faro", "Bayshore Blvd"]
const ISLE_XS := [265.0, 385.0, 505.0, 625.0, 745.0]
const ISLE_ZS := [-1010.0, -890.0, -770.0, -650.0, -530.0, -410.0, -290.0, -170.0, -50.0, 70.0, 190.0, 310.0, 430.0]
const ISLE_XK := [1, 0, 1, 0, 2]
const ISLE_ZK := [0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]
const ISLE_XN := ["Av. Isla", "Av. del Mar", "Av. Flamingo", "Av. Palmera", "Ocean Drive"]


func district_at(x: float, z: float) -> String:
	if x > -60.0:
		if x < 200.0:
			return "Isla Estrella"
		if z > 190.0:
			return "South Point"
		if z < -770.0:
			return "Isla Norte"
		return "Playa Coral"
	if z > 420.0:
		return "Aeropuerto"
	if x > -620.0 and z < -410.0:
		return "Centro"
	if x > -860.0 and z < -170.0:
		return "Las Palmas"
	if z > 70.0:
		return "Marina Azul" if x > -500.0 else "Puerto Viejo"
	if x < -860.0 and z < -650.0:
		return "Colinas del Sol"
	return "Barrio Coral"


func _node_ok(x: float, z: float) -> bool:
	return land_sdf(x, z) > 36.0 and absf(height_at(x, z) - GROUND_Y) < 0.12


func _edge_ok(a: Vector2, b: Vector2) -> bool:
	for t: float in [0.1, 0.3, 0.5, 0.7, 0.9]:
		var p := a.lerp(b, t)
		if land_sdf(p.x, p.y) < 30.0 or absf(height_at(p.x, p.y) - GROUND_Y) > 0.12:
			return false
	return true


func _build_grid(xs: Array, zs: Array, xk: Array, zk: Array, xn: Array, zn: Array) -> void:
	var valid := {}
	for i in xs.size():
		for j in zs.size():
			if _node_ok(xs[i], zs[j]):
				valid[Vector2i(i, j)] = graph.add_node(Vector2(xs[i], zs[j]), CITY_Y)
	for i in xs.size():
		for j in zs.size():
			var k := Vector2i(i, j)
			if not valid.has(k):
				continue
			if i + 1 < xs.size() and valid.has(Vector2i(i + 1, j)):
				var a := Vector2(xs[i], zs[j])
				var b := Vector2(xs[i + 1], zs[j])
				if _edge_ok(a, b):
					# runs along x at z = zs[j]: a street
					var num := int(zn[j])
					var nm := "Calle %d" % (num if num > 0 else j + 1)
					graph.edges[graph.add_edge(valid[k], valid[Vector2i(i + 1, j)], zk[j])].name = nm
			if j + 1 < zs.size() and valid.has(Vector2i(i, j + 1)):
				var a2 := Vector2(xs[i], zs[j])
				var b2 := Vector2(xs[i], zs[j + 1])
				if _edge_ok(a2, b2):
					# runs along z at x = xs[i]: an avenue
					graph.edges[graph.add_edge(valid[k], valid[Vector2i(i, j + 1)], xk[i])].name = xn[i]


func _add_bridge(a: Vector2, b: Vector2, rise: float, bridge_name: String) -> void:
	var na := graph.find_node(a)
	var nb := graph.find_node(b)
	if na < 0 or nb < 0:
		push_warning("Bridge endpoint missing: %s" % bridge_name)
		return
	graph.edges[graph.add_edge(na, nb, K.BRIDGE, PackedVector2Array(), rise)].name = bridge_name


func _add_road(a: Vector2, b: Vector2, kind: int, road_name: String) -> void:
	var na := graph.find_node(a)
	var nb := graph.find_node(b)
	if na < 0:
		na = graph.add_node(a, CITY_Y)
	if nb < 0:
		nb = graph.add_node(b, CITY_Y)
	graph.edges[graph.add_edge(na, nb, kind)].name = road_name


## Builds the road network, the bridges and the city blocks.
func build_roads() -> void:
	var zn_main: Array = []
	for j in MAIN_ZS.size():
		zn_main.append(j + 1)
	var zn_isle: Array = []
	for j in ISLE_ZS.size():
		zn_isle.append(21 + j)
	_build_grid(MAIN_XS, MAIN_ZS, MAIN_XK, MAIN_ZK, MAIN_XN, zn_main)
	_build_grid(ISLE_XS, ISLE_ZS, ISLE_XK, ISLE_ZK, ISLE_XN, zn_isle)
	# Isla Estrella (causeway island)
	_add_road(Vector2(30.0, -170.0), Vector2(120.0, -170.0), K.STREET, "Isla Estrella")
	_add_bridge(Vector2(-140.0, -170.0), Vector2(30.0, -170.0), 7.0, "Puente de las Estrellas")
	_add_bridge(Vector2(120.0, -170.0), Vector2(265.0, -170.0), 6.0, "Puente de las Estrellas")
	# North causeway
	_add_bridge(Vector2(-140.0, -890.0), Vector2(265.0, -890.0), 11.0, "Puente Norte")
	# Airport island
	_add_road(Vector2(-500.0, 560.0), Vector2(-700.0, 560.0), K.STREET, "Aeropuerto")
	_add_road(Vector2(-700.0, 560.0), Vector2(-900.0, 560.0), K.STREET, "Aeropuerto")
	_add_road(Vector2(-900.0, 560.0), Vector2(-1250.0, 560.0), K.STREET, "Aeropuerto")
	_add_road(Vector2(-500.0, 560.0), Vector2(-300.0, 560.0), K.STREET, "Aeropuerto")
	_add_road(Vector2(-300.0, 560.0), Vector2(-100.0, 560.0), K.STREET, "Aeropuerto")
	_add_road(Vector2(-100.0, 560.0), Vector2(-100.0, 740.0), K.STREET, "Aeropuerto")
	_add_bridge(Vector2(-500.0, 190.0), Vector2(-500.0, 560.0), 10.0, "Puente del Aeropuerto")
	_add_bridge(Vector2(505.0, 430.0), Vector2(-100.0, 740.0), 16.0, "Puente del Mar")
	graph.finalize()
	for nd in graph.nodes:
		nd.district = district_at(nd.pos.x, nd.pos.y)
	# blocks = bounded faces on land
	for f: Dictionary in graph.compute_faces():
		var poly: PackedVector2Array = f["poly"]
		var c := Vector2.ZERO
		for p in poly:
			c += p
		c /= poly.size()
		var area := RoadGraph.signed_area(poly)
		if land_sdf(c.x, c.y) < 15.0 or area < 600.0:
			continue
		var sw := 0.0
		for eid: int in f["edges"]:
			sw = maxf(sw, graph.edges[eid].sidewalk)
		if sw < 1.0:
			sw = 3.5
		var d := district_at(c.x, c.y)
		var h := Util.hash01(roundi(c.x), roundi(c.y))
		var kind := "build"
		var lot := "pavers"
		match d:
			"Centro", "Las Palmas":
				kind = "park" if h < 0.06 else ("parking" if h < 0.12 else "build")
			"Barrio Coral", "Colinas del Sol", "Isla Norte", "Isla Estrella":
				lot = "grass"
				kind = "park" if h < 0.08 else "build"
			"Playa Coral", "South Point":
				kind = "park" if h < 0.05 else "build"
			"Puerto Viejo", "Marina Azul":
				lot = "pavers"
		if kind == "park" or kind == "parking":
			lot = "grass" if kind == "park" else "pavers"
		blocks.append({"poly": poly, "center": c, "area": area, "district": d, "kind": kind, "lot": lot,
				"sidewalk": sw, "nodes": f["nodes"], "edges": f["edges"]})


static func sd_rbox(px: float, pz: float, c: Vector2, h: Vector2, r: float) -> float:
	var qx := absf(px - c.x) - h.x + r
	var qz := absf(pz - c.y) - h.y + r
	var outside := sqrt(maxf(qx, 0.0) * maxf(qx, 0.0) + maxf(qz, 0.0) * maxf(qz, 0.0))
	var inside := minf(maxf(qx, qz), 0.0)
	return -(outside + inside - r)


static func sd_ellipse(px: float, pz: float, c: Vector2, r: Vector2) -> float:
	var nx := (px - c.x) / r.x
	var nz := (pz - c.y) / r.y
	return (1.0 - sqrt(nx * nx + nz * nz)) * minf(r.x, r.y)


## Signed distance to the coast in metres (positive on land).
func land_sdf(x: float, z: float) -> float:
	var d := sd_rbox(x, z, MAIN_C, MAIN_H, MAIN_R)
	d = Util.smax(d, sd_rbox(x, z, BEACH_C, BEACH_H, BEACH_R), 20.0)
	d = Util.smax(d, sd_rbox(x, z, AIRPORT_C, AIRPORT_H, AIRPORT_R), 20.0)
	d = Util.smax(d, sd_ellipse(x, z, CAY_C, CAY_R), 20.0)
	d = Util.smax(d, sd_ellipse(x, z, LIGHT_C, Vector2(LIGHT_R, LIGHT_R)), 10.0)
	return d


## 1 on the ocean-facing beach of the beach island, 0 elsewhere.
func beach_factor(x: float, z: float) -> float:
	return Util.sstep(690.0, 770.0, x) * Util.sstep(-1120.0, -1060.0, z) * Util.sstep(520.0, 460.0, z)


## Terrain height (without roads or buildings).
func height_at(x: float, z: float) -> float:
	var s := land_sdf(x, z)
	var b := beach_factor(x, z)
	var h := lerpf(GROUND_Y * Util.sstep(-1.0, 8.0, s), GROUND_Y * Util.sstep(-6.0, 80.0, s), b)
	h -= 7.5 * Util.sstep(0.0, -100.0, s)
	var inland := Util.sstep(15.0, 130.0, s)
	if inland > 0.0:
		var dx1 := x - HILL1.x
		var dz1 := z - HILL1.y
		var dx2 := x - HILL2.x
		var dz2 := z - HILL2.y
		h += inland * (HILL1.z * exp(-(dx1 * dx1 + dz1 * dz1) / (2.0 * 110.0 * 110.0))
				+ HILL2.z * exp(-(dx2 * dx2 + dz2 * dz2) / (2.0 * 90.0 * 90.0)))
	# the marina basin: dredged so that boats float right behind the quay wall (x -520..-215)
	var basin := Util.sstep(-524.0, -516.0, x) * Util.sstep(-211.0, -219.0, x) \
			* Util.sstep(311.0, 312.5, z) * Util.sstep(392.0, 368.0, z)
	if basin > 0.0:
		h = lerpf(h, minf(h, -3.6), basin)
	return h


## Bakes the shore map used by the water and terrain shaders.
## R = signed distance to the coast (m), G = beach factor, B = terrain height (m).
func build_shore_map() -> void:
	var n := SHORE_MAP_SIZE
	var data := PackedFloat32Array()
	data.resize(n * n * 4)
	var i := 0
	for iz in n:
		var z := Z0 + (iz + 0.5) / n * (Z1 - Z0)
		for ix in n:
			var x := X0 + (ix + 0.5) / n * (X1 - X0)
			data[i] = clampf(land_sdf(x, z), -130.0, 260.0)
			data[i + 1] = beach_factor(x, z)
			var hh := height_at(x, z)
			data[i + 2] = hh
			data[i + 3] = maxf(-hh, 0.0)
			i += 4
	var img := Image.create_from_data(n, n, false, Image.FORMAT_RGBAF, data.to_byte_array())
	shore_map = ImageTexture.create_from_image(img)
