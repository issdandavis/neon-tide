class_name Airport
extends Node3D
## San Verano International, on the southern island: runway 09/27, the parallel taxiway, the aprons,
## the terminal, the control tower, hangars, airfield lights and the aircraft parked on the aprons.
## Everything is generated here; the buildings come from assets/models/landmarks (made by
## tools/blender/gen_airport.py) and the aircraft from assets/models/aircraft.
##
## X east, Z south, the road surface is y = 2.0 and the airfield surfaces sit 2 cm above it.

const SURF_Y := 2.02
const PAINT_Y := 2.05
const RUNWAY_Z := 1010.0
const RUNWAY_X0 := -1330.0
const RUNWAY_X1 := -70.0
const RUNWAY_HALF := 23.0
const TAXI_Z := 890.0
const TAXI_X0 := -1280.0
const TAXI_X1 := -120.0
const TAXI_HALF := 10.0
const APRON_Z1 := 880.0
const TERMINAL := Vector3(-700.0, SURF_Y, 625.0)
const TOWER := Vector3(-560.0, SURF_Y, 625.0)
const HELIPAD := Vector2(-300.0, 800.0)
const HANGAR_X: Array[float] = [-1190.0, -1120.0, -1050.0]
const HANGAR_Z := 673.0
const CARGO := Vector3(-220.0, SURF_Y, 690.0)
const JET_X: Array[float] = [-757.4, -697.4, -637.4]
const JET_Z := 696.0
const MASTS: Array[Vector2] = [
	Vector2(-872.0, 648.0), Vector2(-588.0, 648.0), Vector2(-872.0, 770.0), Vector2(-408.0, 770.0),
	Vector2(-1226.0, 730.0), Vector2(-886.0, 730.0), Vector2(-70.0, 770.0),
]
const TEXT_SHADER := preload("res://shaders/neon_text.gdshader")

## Collision shapes per model, in the model's frame: ["box", centre, size], ["cyl", centre, radius, height]
## or ["hull", ...] (hangar roof).
const SHAPES := {
	"terminal": [
		["box", Vector3(0.0, 7.0, 0.0), Vector3(178.0, 13.4, 42.0)],
		["box", Vector3(0.0, 0.2, 0.0), Vector3(186.0, 0.4, 56.0)],
	],
	"tower": [
		["box", Vector3(0.0, 3.5, 0.0), Vector3(20.0, 7.0, 15.0)],
		["cyl", Vector3(0.0, 22.5, 0.0), 3.3, 31.0],
		["cyl", Vector3(0.0, 43.4, 0.0), 6.6, 5.0],
	],
	"hangar": [
		["box", Vector3(0.0, -0.1, 0.0), Vector3(60.0, 0.2, 46.0)],
		["box", Vector3(-29.7, 4.0, 0.0), Vector3(0.6, 8.0, 46.0)],
		["box", Vector3(29.7, 4.0, 0.0), Vector3(0.6, 8.0, 46.0)],
		["box", Vector3(0.0, 9.0, -22.7), Vector3(60.0, 18.0, 0.6)],
		["box", Vector3(-26.0, 6.0, 22.7), Vector3(8.0, 12.0, 0.6)],
		["box", Vector3(26.0, 6.0, 22.7), Vector3(8.0, 12.0, 0.6)],
		["box", Vector3(-22.0, 6.0, 23.2), Vector3(8.0, 12.0, 0.9)],
		["box", Vector3(22.0, 6.0, 23.2), Vector3(8.0, 12.0, 0.9)],
		["box", Vector3(0.0, 15.0, 22.7), Vector3(44.0, 6.0, 0.6)],
		["hull"],
	],
	"jetbridge": [
		["box", Vector3(0.0, 3.2, 2.0), Vector3(4.4, 5.6, 4.0)],
		["box", Vector3(0.0, 3.1, 13.0), Vector3(3.0, 3.0, 18.0)],
	],
	"fuel_tank": [["cyl", Vector3(0.0, 6.2, 0.0), 4.5, 12.0]],
	"baggage_train": [["box", Vector3(0.0, 0.9, 4.6), Vector3(1.6, 1.8, 12.4)]],
	"fuel_truck": [["box", Vector3(0.0, 1.6, 0.0), Vector3(2.3, 3.0, 9.6)]],
}

var main: Node
var marker: Node3D

var _surf := MeshBuilder.new()
var _white := MeshBuilder.new()
var _yellow := MeshBuilder.new()
var _boxes: Array = []
var _mats := {}
var _lamps: Array[OmniLight3D] = []
var _radar: Node3D
var _beacon: Node3D
var _sock: Node3D
var _lamp_t := 0.0
var _time := 0.0


func build(main_node: Node) -> void:
	main = main_node
	name = "Airport"
	_build_surfaces()
	_build_markings()
	_build_buildings()
	_build_lights()
	_build_craft()
	marker = Node3D.new()
	marker.name = "AirportMarker"
	marker.position = TERMINAL + Vector3(0.0, 14.0, 0.0)
	add_child(marker)


# ------------------------------------------------------------------ surfaces

static func _p(v: Vector2, y := SURF_Y) -> Vector3:
	return Vector3(v.x, y, v.y)


## A strip from a to b, `half` wide on each side of the centre line. The shader gets u = metres to the
## right of the travel direction, v = metres from a, kind and (for the runway) the designators.
func _strip(a: Vector2, b: Vector2, half: float, kind: int, num := 0.0) -> void:
	var d := (b - a).normalized()
	var r := Vector2(-d.y, d.x)
	var la := a - r * half
	var lb := b - r * half
	var rb := b + r * half
	var ra := a + r * half
	var ln := a.distance_to(b)
	var c := Color(half / 30.0, 0.0, 0.0, kind / 8.0)
	_surf.quad_to(_p(la), _p(lb), _p(rb), _p(ra), Vector3.UP, Vector2(-half, 0.0), Vector2(-half, ln),
		Vector2(half, ln), Vector2(half, 0.0), c, Vector2(ln, num))
	_box(la, lb, rb, ra)


## An axis-aligned apron rectangle (kind 6).
func _rect(x0: float, z0: float, x1: float, z1: float) -> void:
	var a := Vector2(x0, z0)
	var b := Vector2(x1, z0)
	var c := Vector2(x1, z1)
	var d := Vector2(x0, z1)
	var col := Color(0.0, 0.0, 0.0, 6.0 / 8.0)
	_surf.quad_to(_p(a), _p(b), _p(c), _p(d), Vector3.UP, Vector2(0.0, 0.0), Vector2(x1 - x0, 0.0),
		Vector2(x1 - x0, z1 - z0), Vector2(0.0, z1 - z0), col, Vector2(x1 - x0, z1 - z0))
	_box(a, b, c, d)


func _box(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> void:
	var lo := Vector2(minf(minf(a.x, b.x), minf(c.x, d.x)), minf(minf(a.y, b.y), minf(c.y, d.y)))
	var hi := Vector2(maxf(maxf(a.x, b.x), maxf(c.x, d.x)), maxf(maxf(a.y, b.y), maxf(c.y, d.y)))
	_boxes.append([Vector3((lo.x + hi.x) * 0.5, SURF_Y - 0.15, (lo.y + hi.y) * 0.5), Vector3(hi.x - lo.x, 0.3, hi.y - lo.y)])


func _build_surfaces() -> void:
	# runway 09/27 (designators 09 at the western end, 27 at the eastern end) and the parallel taxiway
	_strip(Vector2(RUNWAY_X0, RUNWAY_Z), Vector2(RUNWAY_X1, RUNWAY_Z), RUNWAY_HALF, 2, 9.27)
	_strip(Vector2(TAXI_X0, TAXI_Z), Vector2(TAXI_X1, TAXI_Z), TAXI_HALF, 3)
	for x: float in [-1250.0, -900.0, -550.0, -150.0]:
		_strip(Vector2(x, TAXI_Z + TAXI_HALF), Vector2(x, RUNWAY_Z - RUNWAY_HALF), TAXI_HALF, 3)
	for x: float in [-1150.0, -700.0, -450.0, -200.0]:
		_strip(Vector2(x, APRON_Z1), Vector2(x, TAXI_Z - TAXI_HALF), 12.0, 3)
	# aprons: main (terminal), general aviation (hangars), helipad, forecourt, fuel farm, hangar floors
	_rect(-880.0, 640.0, -400.0, APRON_Z1)
	_rect(-1230.0, 696.0, -880.0, APRON_Z1)
	_rect(-360.0, 745.0, -60.0, APRON_Z1)
	_rect(-790.0, 568.9, -610.0, 597.0)
	_rect(-352.0, 598.0, -288.0, 622.0)
	_rect(-1222.0, 650.0, -1018.0, 696.0)
	_rect(-252.0, 667.0, -188.0, 713.0)
	# gates from the airport road
	_strip(Vector2(-895.0, 568.9), Vector2(-895.0, 696.0), 8.0, 3)
	_strip(Vector2(-405.0, 568.9), Vector2(-405.0, 640.0), 8.0, 3)

	var mi := MeshInstance3D.new()
	mi.name = "Surfaces"
	mi.mesh = _surf.to_mesh()
	mi.material_override = _road_material()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)

	var body := StaticBody3D.new()
	body.name = "SurfacesBody"
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	add_child(body)
	for b: Array in _boxes:
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = b[1]
		cs.shape = sh
		cs.position = b[0]
		body.add_child(cs)


## The city's road material (so the airfield shares its asphalt, rain and night look), with the
## floodlight positions added for the aprons.
func _road_material() -> ShaderMaterial:
	var mat: ShaderMaterial = null
	if main != null:
		var roads_node := main.get_node_or_null("Roads") as MeshInstance3D
		if roads_node != null:
			mat = roads_node.material_override as ShaderMaterial
	if mat == null:
		mat = RoadMesher.new()._road_material()
	var fp := PackedVector3Array()
	fp.resize(8)
	for i in 8:
		fp[i] = Vector3(MASTS[i].x, MASTS[i].y, 1.0) if i < MASTS.size() else Vector3.ZERO
	mat.set_shader_parameter("flood_pos", fp)
	return mat


# ------------------------------------------------------------------ painted lines

func _line(mb: MeshBuilder, a: Vector2, b: Vector2, w: float) -> void:
	var d := (b - a).normalized()
	var r := Vector2(-d.y, d.x) * (w * 0.5)
	mb.quad_to(_p(a - r, PAINT_Y), _p(b - r, PAINT_Y), _p(b + r, PAINT_Y), _p(a + r, PAINT_Y), Vector3.UP)


func _build_markings() -> void:
	# lead-in lines and stop bars for the stands
	for x in JET_X:
		_line(_yellow, Vector2(x, APRON_Z1), Vector2(x, JET_Z - 9.0), 0.3)
		_line(_yellow, Vector2(x - 4.0, JET_Z - 9.0), Vector2(x + 4.0, JET_Z - 9.0), 0.3)
	for x: float in [-1170.0, -1060.0]:
		_line(_yellow, Vector2(x, APRON_Z1), Vector2(x, 781.0), 0.3)
		_line(_yellow, Vector2(x - 3.0, 781.0), Vector2(x + 3.0, 781.0), 0.3)
	# taxi lane along the southern edge of the aprons
	_line(_yellow, Vector2(-1220.0, 862.0), Vector2(-420.0, 862.0), 0.3)
	_line(_yellow, Vector2(-340.0, 862.0), Vector2(-80.0, 862.0), 0.3)
	# service road in front of the terminal
	var x := -872.0
	while x < -410.0:
		_line(_white, Vector2(x, 660.0), Vector2(x + 3.0, 660.0), 0.18)
		_line(_white, Vector2(x, 668.0), Vector2(x + 3.0, 668.0), 0.18)
		x += 6.0
	# helipad: ring and H
	var n := 48
	for i in n:
		var a0 := TAU * float(i) / n
		var a1 := TAU * float(i + 1) / n
		_line(_white, HELIPAD + Vector2(cos(a0), sin(a0)) * 11.0, HELIPAD + Vector2(cos(a1), sin(a1)) * 11.0, 0.9)
	_line(_white, HELIPAD + Vector2(-3.0, -4.5), HELIPAD + Vector2(-3.0, 4.5), 1.2)
	_line(_white, HELIPAD + Vector2(3.0, -4.5), HELIPAD + Vector2(3.0, 4.5), 1.2)
	_line(_white, HELIPAD + Vector2(-3.0, 0.0), HELIPAD + Vector2(3.0, 0.0), 1.2)

	var paint := func(mb: MeshBuilder, node_name: String, col: Color) -> void:
		if mb.is_empty():
			return
		var mi := MeshInstance3D.new()
		mi.name = node_name
		mi.mesh = mb.to_mesh()
		var mat := StandardMaterial3D.new()
		mat.albedo_color = col
		mat.roughness = 0.75
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
	paint.call(_white, "PaintWhite", Color(0.80, 0.80, 0.77))
	paint.call(_yellow, "PaintYellow", Color(0.86, 0.60, 0.07))


# ------------------------------------------------------------------ buildings

func _build_buildings() -> void:
	_place("terminal", TERMINAL)
	var tower := _place("tower", TOWER)
	if tower != null:
		_radar = tower.find_child("radar", true, false) as Node3D
		_beacon = tower.find_child("beacon", true, false) as Node3D
	for i in HANGAR_X.size():
		_place("hangar", Vector3(HANGAR_X[i], SURF_Y, HANGAR_Z))
		_sign("hangar_%d" % (i + 1), Vector3(HANGAR_X[i], SURF_Y + 14.6, HANGAR_Z + 23.5), 0.0, 15.0, Color(1.0, 0.75, 0.2))
	_place("hangar", CARGO)
	_sign("cargo", CARGO + Vector3(0.0, 14.6, 23.5), 0.0, 12.0, Color(1.0, 0.75, 0.2))
	for x: float in [-760.0, -700.0, -640.0]:
		_place("jetbridge", Vector3(x, SURF_Y, TERMINAL.z + 26.0), 0.0, 1.5)
	for x: float in [-340.0, -320.0, -300.0]:
		_place("fuel_tank", Vector3(x, SURF_Y, 610.0))
	_place("baggage_train", Vector3(-820.0, SURF_Y, 720.0), PI * 0.5)
	_place("baggage_train", Vector3(-600.0, SURF_Y, 742.0), -PI * 0.42)
	_place("baggage_train", Vector3(-1010.0, SURF_Y, 730.0), PI * 0.1)
	_place("fuel_truck", Vector3(-310.0, SURF_Y, 650.0), PI * 0.5)
	_place("fuel_truck", Vector3(-980.0, SURF_Y, 742.0), -PI * 0.6)
	var sock := _place("windsock", Vector3(-700.0, SURF_Y, 950.0))
	if sock != null:
		_sock = sock.find_child("sock", true, false) as Node3D
	_place("windsock", Vector3(-240.0, SURF_Y, 760.0))
	# lettering on the terminal roof
	_sign("san_verano", TERMINAL + Vector3(0.0, 20.4, -30.6), PI, 64.0, Color(1.0, 0.25, 0.55))
	_sign("san_verano", TERMINAL + Vector3(0.0, 20.4, 30.6), 0.0, 64.0, Color(1.0, 0.25, 0.55))
	# airport sign at the bridgehead
	var post := MeshInstance3D.new()
	var pm := BoxMesh.new()
	pm.size = Vector3(0.5, 9.0, 0.5)
	post.mesh = pm
	post.material_override = _steel()
	post.position = Vector3(-512.0, SURF_Y + 4.5, 574.0)
	add_child(post)
	_sign("aeropuerto", Vector3(-512.0, SURF_Y + 8.2, 573.7), PI, 10.0, Color(0.3, 0.9, 1.0))


func _place(id: String, pos: Vector3, yaw := 0.0, stretch := 1.0) -> Node3D:
	var path := "res://assets/models/landmarks/%s.glb" % id
	if not ResourceLoader.exists(path):
		push_warning("Airport: missing model " + id)
		return null
	var node := (load(path) as PackedScene).instantiate() as Node3D
	node.name = id
	PropMats.fix(node)
	add_child(node)
	node.transform = Transform3D(Util.yaw_basis(yaw).scaled(Vector3(1.0, 1.0, stretch)), pos)
	var body := StaticBody3D.new()
	body.name = id + "Body"
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	body.position = pos
	body.rotation.y = yaw
	add_child(body)
	for s: Array in SHAPES.get(id, []):
		var cs := CollisionShape3D.new()
		if s[0] == "box":
			var sh := BoxShape3D.new()
			sh.size = s[2]
			cs.shape = sh
			cs.position = s[1]
		elif s[0] == "cyl":
			var cy := CylinderShape3D.new()
			cy.radius = s[2]
			cy.height = s[3]
			cs.shape = cy
			cs.position = s[1]
		else:
			var pts := PackedVector3Array()
			for i in 9:
				var a := PI * (1.0 - float(i) / 8.0)
				for z: float in [-23.0, 23.0]:
					pts.append(Vector3(30.0 * cos(a), 8.0 + 10.0 * sin(a), z))
			var hull := ConvexPolygonShape3D.new()
			hull.points = pts
			cs.shape = hull
		body.add_child(cs)
	return node


func _steel() -> StandardMaterial3D:
	if not _mats.has("_steel"):
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.45, 0.47, 0.50)
		m.metallic = 0.85
		m.roughness = 0.4
		_mats["_steel"] = m
	return _mats["_steel"]


func _sign(tex_id: String, pos: Vector3, yaw: float, width: float, tint: Color) -> void:
	var path := "res://assets/textures/text/%s.png" % tex_id
	if not ResourceLoader.exists(path):
		return
	var tex := load(path) as Texture2D
	var q := QuadMesh.new()
	q.size = Vector2(width, width * float(tex.get_height()) / float(tex.get_width()))
	var mat := ShaderMaterial.new()
	mat.shader = TEXT_SHADER
	mat.set_shader_parameter("tex", tex)
	mat.set_shader_parameter("tint", tint)
	var mi := MeshInstance3D.new()
	mi.name = "Sign_" + tex_id
	mi.mesh = q
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	mi.transform = Transform3D(Util.yaw_basis(yaw), pos)


# ------------------------------------------------------------------ lights

func _build_lights() -> void:
	var white := PackedVector3Array()
	var green := PackedVector3Array()
	var red := PackedVector3Array()
	var blue := PackedVector3Array()
	var x := RUNWAY_X0 + 5.0
	while x < RUNWAY_X1:
		for s: float in [-1.0, 1.0]:
			white.append(Vector3(x, SURF_Y, RUNWAY_Z + s * (RUNWAY_HALF + 0.6)))
		x += 30.0
	for i in 13:
		var z := RUNWAY_Z - 21.0 + 3.5 * i
		green.append(Vector3(RUNWAY_X0 + 1.5, SURF_Y, z))
		red.append(Vector3(RUNWAY_X1 - 1.5, SURF_Y, z))
	# approach bars beyond both ends
	for xx: float in [RUNWAY_X0 - 22.0, RUNWAY_X0 - 44.0, RUNWAY_X1 + 22.0, RUNWAY_X1 + 44.0]:
		for i in 5:
			white.append(Vector3(xx, SURF_Y + 0.6, RUNWAY_Z - 6.0 + 3.0 * i))
	# PAPI beside the western touchdown zone
	for i in 4:
		var papi := white if i < 2 else red
		papi.append(Vector3(RUNWAY_X0 + 300.0, SURF_Y + 0.5, RUNWAY_Z - RUNWAY_HALF - 8.0 - 4.0 * i))
	x = TAXI_X0 + 5.0
	while x < TAXI_X1:
		for s: float in [-1.0, 1.0]:
			blue.append(Vector3(x, SURF_Y, TAXI_Z + s * (TAXI_HALF + 0.5)))
		x += 30.0
	_lamps_mesh("EdgeWhite", white, Color(1.0, 0.96, 0.88))
	_lamps_mesh("Threshold", green, Color(0.1, 1.0, 0.3))
	_lamps_mesh("EndRed", red, Color(1.0, 0.08, 0.05))
	_lamps_mesh("TaxiBlue", blue, Color(0.15, 0.35, 1.0))
	for p in MASTS:
		_mast(p)


func _lamps_mesh(node_name: String, pts: PackedVector3Array, col: Color) -> void:
	if pts.is_empty():
		return
	var sphere := SphereMesh.new()
	sphere.radius = 0.34
	sphere.height = 0.68
	sphere.radial_segments = 8
	sphere.rings = 4
	sphere.material = PropMats.glow(col, 0.05, 9.0)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = sphere
	mm.instance_count = pts.size()
	for i in pts.size():
		mm.set_instance_transform(i, Transform3D(Basis(), pts[i] + Vector3(0.0, 0.25, 0.0)))
	var mmi := MultiMeshInstance3D.new()
	mmi.name = node_name
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)


func _mast(p: Vector2) -> void:
	var pole := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.18
	cm.bottom_radius = 0.42
	cm.height = 26.0
	cm.radial_segments = 10
	pole.mesh = cm
	pole.material_override = _steel()
	pole.position = Vector3(p.x, SURF_Y + 13.0, p.y)
	add_child(pole)
	var head := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(3.8, 0.9, 0.8)
	head.mesh = bm
	head.material_override = PropMats.glow(Color(1.0, 0.93, 0.80), 0.25, 7.0)
	head.position = Vector3(p.x, SURF_Y + 26.3, p.y)
	head.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(head)
	var light := OmniLight3D.new()
	light.position = Vector3(p.x, SURF_Y + 24.0, p.y)
	light.omni_range = 95.0
	light.omni_attenuation = 1.3
	light.light_color = Color(1.0, 0.93, 0.80)
	light.light_energy = 0.0
	light.shadow_enabled = false
	light.visible = false
	add_child(light)
	_lamps.append(light)


# ------------------------------------------------------------------ aircraft

func _build_craft() -> void:
	_spawn_plane("prop", Vector2(-1120.0, 678.0))
	_spawn_plane("prop", Vector2(-1170.0, 792.0))
	_spawn_plane("prop", Vector2(-1060.0, 792.0))
	for x in JET_X:
		_spawn_plane("jet", Vector2(x, JET_Z))
	var heli := Helicopter.new()
	heli.name = "Helicopter"
	add_child(heli)
	heli.global_transform = Transform3D(Util.yaw_basis(0.5), Vector3(HELIPAD.x, SURF_Y + 1.1, HELIPAD.y))
	heli.set_model(_model("aircraft/helicopter"))


func _spawn_plane(kind: String, p: Vector2) -> PlaneCraft:
	var plane := PlaneCraft.new()
	plane.spec = {"kind": kind}
	plane.name = "Plane_" + kind
	add_child(plane)
	var gear := float(plane.spec.get("gear_height", 1.55))
	plane.global_transform = Transform3D(Basis(), Vector3(p.x, SURF_Y + gear + 0.12, p.y))
	plane.set_model(_model("aircraft/plane_%s" % kind))
	return plane


func _model(rel: String) -> Node3D:
	var path := "res://assets/models/%s.glb" % rel
	if not ResourceLoader.exists(path):
		return null
	return (load(path) as PackedScene).instantiate() as Node3D


# ------------------------------------------------------------------ animation

func _process(delta: float) -> void:
	_time += delta
	if _radar != null:
		_radar.rotate_y(delta * 1.6)
	if _beacon != null:
		_beacon.rotate_y(delta * 3.2)
	if _sock != null:
		_sock.rotation = Vector3(sin(_time * 1.3) * 0.07 - 0.12, 0.9 + sin(_time * 0.37) * 0.25, 0.0)
	_lamp_t -= delta
	if _lamp_t <= 0.0:
		_lamp_t = 0.25
		var env := main.get("env") as DayNight if main != null else null
		var night := env.night if env != null else 0.0
		for l in _lamps:
			l.visible = night > 0.03
			l.light_energy = 2.4 * night
