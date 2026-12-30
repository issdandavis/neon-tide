class_name Knockdown
extends Node3D
## Destructible street furniture. A vehicle that hits a trash can, hydrant, sign, bench or lamp post
## at speed tears it out of the static world and turns it into a loose rigid body that tumbles away;
## a knocked hydrant leaves a geyser.
##
## The props stay in the Props module, which owns the MultiMeshes and the colliders. This node only
## indexes its placements once, watches the moving vehicles and spawns the replacements:
## `props.detach(index)` hands over the mesh, transform and collider spec of one placed prop.
##
##   var kd := KnockdownScript.new()
##   add_child(kd)
##   kd.setup(main)                 # after main.props is built
##
## A loose copy is a RigidBody3D on LAYER_DEBRIS with one MultiMeshInstance3D child: the same mesh,
## one instance, the same colour and custom data as the placed prop, so it looks identical until it
## comes to rest somewhere else.

const PropsScript := preload("res://scripts/props/props.gd")
const VehicleScript := preload("res://scripts/vehicles/vehicle.gd")

## model -> Vector2(mass kg, lowest vehicle speed m/s). Everything not listed stays solid.
const TABLE := {
	"traffic_cone": Vector2(3.0, 1.5),
	"sun_lounger": Vector2(12.0, 2.5),
	"beach_umbrella": Vector2(8.0, 2.5),
	"trash_can": Vector2(18.0, 2.5),
	"parking_meter": Vector2(22.0, 4.0),
	"news_box": Vector2(28.0, 4.0),
	"mailbox": Vector2(35.0, 4.0),
	"stop_sign": Vector2(30.0, 5.0),
	"barrier": Vector2(40.0, 5.0),
	"hydrant": Vector2(60.0, 5.0),
	"food_cart": Vector2(120.0, 6.0),
	"bench": Vector2(70.0, 7.0),
	"street_lamp": Vector2(300.0, 8.0),
	"street_lamp_double": Vector2(320.0, 8.0),
	"traffic_light": Vector2(220.0, 9.0),
	"planter": Vector2(150.0, 9.0),
	"dumpster": Vector2(400.0, 12.0),
	"cafe_table": Vector2(25.0, 3.0),
	"crate": Vector2(20.0, 2.5),
	"barrel": Vector2(35.0, 3.0),
	"market_stall": Vector2(140.0, 6.0),
}

## Long, upright props topple over instead of being thrown.
const UPRIGHT := {"street_lamp": true, "street_lamp_double": true, "traffic_light": true, "stop_sign": true}
## Heavy, wide props slide off the bumper and roll.
const BULKY := {"bench": true, "barrier": true, "food_cart": true, "planter": true, "dumpster": true,
		"market_stall": true, "crate": true}
## Props whose light dies with the lamp.
const LIT := {"street_lamp": true, "street_lamp_double": true, "traffic_light": true}

const CELL := 8.0                   # index cell size (m)
const MIN_SPEED := 1.5              # a vehicle slower than this is not scanned at all (m/s)
const VERTICAL := 2.5               # a prop within this height of the body can be hit (m)
const GRIP := 0.3                   # footprint growth in front of the bodywork (m)
const MAX_LOOSE := 80               # loose bodies alive at once
const CULL_DIST := 120.0            # loose bodies further than this from the camera are freed (m)
const EXCEPTION_TIME := 0.5         # the copy ignores the car that tore it off for this long (s)
const TRAFFIC_TIME := 3.0           # after this a loose body stops colliding with vehicles (s)
const SHRINK_TIME := 1.0            # fade-out of a loose body (s)
const GEYSER_TIME := 22.0           # a geyser runs this long (s)
const GEYSER_TAPER := 3.0           # and thins out over the last part of it (s)
const GEYSER_POOL := 3              # geysers alive at once; more hydrants reuse the oldest
const GEYSER_LIFE := 2.0            # extra time a spent geyser keeps its last particles (s)

## The props module (see props.gd). Set by setup().
var props: PropsScript
var main: Node

var lifetime := 45.0                # seconds a loose body lives before it shrinks and is freed
var knockable_count := 0            # placements the table covers, after setup()
var model_counts := {}              # model -> knockable placements

var _grid := {}                     # Vector2i cell -> Array[int] placements
var _loose: Array = []              # Loose
var _geysers: Array = []            # Geyser
var _geyser_turn := 0
var _foot := {}                     # int vehicle instance id -> Rect2 local footprint (x / z)
var _rng := Util.make_rng(0x4E54)
var _frames := 0
var _sum_us := 0.0
var _peak_us := 0.0


class Loose:
	var body: RigidBody3D
	var visual: MultiMeshInstance3D
	var car: Node3D = null
	var model := ""
	var age := 0.0
	var excepted := true            # still ignoring the car that hit it
	var traffic := true             # still collides with vehicles
	var dying := false
	var shrink := 0.0


class Geyser:
	var node: Node3D
	var column: GPUParticles3D
	var mist: GPUParticles3D
	var patch: Decal
	var loop: Node = null
	var age := 0.0
	var active := false


# ------------------------------------------------------------------------------ public API

## Indexes the knockable placements and listens for explosions. `main` must have a built props node.
func setup(main_node: Node) -> void:
	main = main_node
	props = null
	if main != null:
		var p: Variant = main.get("props")
		if p is PropsScript:
			props = p
	if props == null:
		push_warning("Knockdown.setup(): main has no built props node")
		return
	_build_index()
	if not Fx.exploded.is_connected(_on_exploded):
		Fx.exploded.connect(_on_exploded)


func is_knockable(model: String) -> bool:
	return TABLE.has(model)


func model_count(model: String) -> int:
	return int(model_counts.get(model, 0))


func loose_count() -> int:
	return _loose.size()


## The loose bodies alive right now (a copy).
func loose_bodies() -> Array:
	var out: Array = []
	for rec: Loose in _loose:
		if is_instance_valid(rec.body):
			out.append(rec.body)
	return out


func geyser_running() -> bool:
	for g: Geyser in _geysers:
		if g.active and g.column != null and g.column.emitting:
			return true
	return false


## Script cost and population, for the test and the lead's perf overlay.
func stats() -> Dictionary:
	return {
		"frames": _frames,
		"avg_us": _sum_us / maxf(float(_frames), 1.0),
		"peak_us": _peak_us,
		"loose": _loose.size(),
		"geysers": _geysers.size(),
		"knockable": knockable_count,
	}


func reset_stats() -> void:
	_frames = 0
	_sum_us = 0.0
	_peak_us = 0.0


## Tears one placement off the world by hand (the vehicles and explosions go through this too).
func knock_at(index: int, velocity: Vector3, from: Node = null) -> bool:
	if props == null or index < 0 or index >= props.placements.size():
		return false
	var p: Dictionary = props.placements[index]
	var model: String = p["model"]
	if not TABLE.has(model):
		return false
	if bool(p.get("taken", false)):
		return false
	var ent: Vector2 = TABLE[model]
	var d: Dictionary = props.detach(index)
	if d.is_empty():
		return false
	var base: Vector3 = p["pos"]
	var dir := Vector3(velocity.x, 0.0, velocity.z)
	if dir.length_squared() < 0.01:
		dir = Vector3.FORWARD
	dir = dir.normalized()
	var speed := velocity.length()
	var lin: Vector3
	var ang: Vector3
	if UPRIGHT.has(model):
		lin = velocity * 0.45
		ang = Vector3.UP.cross(dir) * _rng.randf_range(2.5, 3.5)
	elif BULKY.has(model):
		lin = velocity * 0.6 + Vector3.UP * 1.5
		ang = _axis() * _rng.randf_range(1.0, 3.0)
	else:
		lin = velocity * _rng.randf_range(0.75, 1.0) + Vector3.UP * _rng.randf_range(2.0, 4.5) \
				+ Vector3(-dir.z, 0.0, dir.x) * _rng.randf_range(-1.5, 1.5)
		ang = _axis() * _rng.randf_range(4.0, 10.0)
	if speed < ent.y:
		# below the threshold nothing comes loose; the hand knock is only used by tools
		lin = Vector3.ZERO
		ang = Vector3.ZERO
	_spawn(index, d, model, ent.x, lin, ang, null)
	if model == "hydrant":
		_start_geyser(base)
	return true


# ------------------------------------------------------------------------------- indexing

func _build_index() -> void:
	_grid.clear()
	model_counts.clear()
	knockable_count = 0
	var pl: Array = props.placements
	for i in pl.size():
		var p: Dictionary = pl[i]
		var model: String = p["model"]
		if not TABLE.has(model) or bool(p.get("taken", false)):
			continue
		knockable_count += 1
		model_counts[model] = int(model_counts.get(model, 0)) + 1
		var cell := _cell(p["pos"] as Vector3)
		if not _grid.has(cell):
			_grid[cell] = []
		var list: Array = _grid[cell]
		list.append(i)


static func _cell(p: Vector3) -> Vector2i:
	return Vector2i(floori(p.x / CELL), floori(p.z / CELL))


# --------------------------------------------------------------------------------- ticking

func _physics_process(delta: float) -> void:
	if props == null:
		return
	var t0 := Time.get_ticks_usec()
	_scan(delta)
	_tick_loose(delta)
	_tick_geysers(delta)
	var us := float(Time.get_ticks_usec() - t0)
	_frames += 1
	_sum_us += us
	if us > _peak_us:
		_peak_us = us


# --------------------------------------------------------------------------- vehicle scan

func _scan(delta: float) -> void:
	var tree := get_tree()
	if tree == null:
		return
	for group: String in ["vehicles", "aircraft"]:
		var cars: Array = tree.get_nodes_in_group(group)
		var want_vehicle := group == "vehicles"
		for n: Node in cars:
			var rb := n as RigidBody3D
			if rb == null or rb.is_queued_for_deletion() or not rb.is_inside_tree():
				continue
			if want_vehicle and not (rb is VehicleScript):
				continue
			var vel := rb.linear_velocity
			var speed := vel.length()
			if speed < MIN_SPEED:
				continue
			_scan_one(rb, vel, speed, delta)


func _scan_one(v: Node3D, vel: Vector3, speed: float, delta: float) -> void:
	var foot := _footprint(v)
	foot = foot.grow(GRIP + speed * delta)
	var xf := v.global_transform
	var inv := xf.affine_inverse()
	var cell := _cell(xf.origin)
	var pl: Array = props.placements
	var hits: Array = []
	for dz: int in [-1, 0, 1]:
		for dx: int in [-1, 0, 1]:
			var key := cell + Vector2i(dx, dz)
			if not _grid.has(key):
				continue
			var list: Array = _grid[key]
			for i: int in list:
				var p: Dictionary = pl[i]
				if bool(p.get("taken", false)):
					continue
				var local := inv * (p["pos"] as Vector3)
				if absf(local.y) > VERTICAL:
					continue
				if not foot.has_point(Vector2(local.x, local.z)):
					continue
				hits.append(i)
	if hits.is_empty():
		return
	for i: int in hits:
		_vehicle_knock(i, v, vel)


## Local X/Z footprint of a vehicle: the union of its collision shapes, in the body's own space.
func _footprint(v: Node) -> Rect2:
	var id := v.get_instance_id()
	if _foot.has(id):
		return _foot[id]
	var min_x := 1.0e9
	var min_z := 1.0e9
	var max_x := -1.0e9
	var max_z := -1.0e9
	var any := false
	for n: Node in v.find_children("*", "CollisionShape3D", true, false):
		var cs := n as CollisionShape3D
		if cs == null or cs.shape == null:
			continue
		var box: AABB = _rel_xform(cs, v) * _shape_aabb(cs.shape)
		min_x = minf(min_x, box.position.x)
		min_z = minf(min_z, box.position.z)
		max_x = maxf(max_x, box.position.x + box.size.x)
		max_z = maxf(max_z, box.position.z + box.size.z)
		any = true
	if not any:
		min_x = -1.0
		min_z = -2.0
		max_x = 1.0
		max_z = 2.0
	var foot := Rect2(min_x, min_z, max_x - min_x, max_z - min_z)
	if _foot.size() > 512:
		_foot.clear()
	_foot[id] = foot
	return foot


static func _shape_aabb(shape: Shape3D) -> AABB:
	if shape is BoxShape3D:
		var b := shape as BoxShape3D
		return AABB(-b.size * 0.5, b.size)
	if shape is CylinderShape3D:
		var c := shape as CylinderShape3D
		return AABB(Vector3(-c.radius, -c.height * 0.5, -c.radius), Vector3(c.radius * 2.0, c.height, c.radius * 2.0))
	if shape is SphereShape3D:
		var s := shape as SphereShape3D
		return AABB(Vector3(-s.radius, -s.radius, -s.radius), Vector3.ONE * s.radius * 2.0)
	if shape is CapsuleShape3D:
		var k := shape as CapsuleShape3D
		return AABB(Vector3(-k.radius, -k.height * 0.5, -k.radius), Vector3(k.radius * 2.0, k.height, k.radius * 2.0))
	return AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE)


static func _rel_xform(n: Node, ancestor: Node) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = n
	while cur != null and cur != ancestor:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf


# ---------------------------------------------------------------------------------- knocks

func _vehicle_knock(index: int, v: Node3D, vel: Vector3) -> void:
	var p: Dictionary = props.placements[index]
	var model: String = p["model"]
	if not TABLE.has(model):
		return
	var ent: Vector2 = TABLE[model]
	if vel.length() < ent.y:
		return
	var d: Dictionary = props.detach(index)
	if d.is_empty():
		return
	var base: Vector3 = p["pos"]
	var dir := Vector3(vel.x, 0.0, vel.z)
	if dir.length_squared() < 0.0025:
		dir = -v.global_transform.basis.z
	dir.y = 0.0
	dir = dir.normalized()
	var lin: Vector3
	var ang: Vector3
	if UPRIGHT.has(model):
		# topple about the horizontal axis across the travel direction: the top falls away from the car
		lin = vel * 0.45
		ang = Vector3.UP.cross(dir) * _rng.randf_range(2.5, 3.5)
	elif BULKY.has(model):
		lin = vel * 0.6 + Vector3.UP * 1.5
		ang = _axis() * _rng.randf_range(1.0, 3.0)
	else:
		lin = vel * _rng.randf_range(0.75, 1.0) + Vector3.UP * _rng.randf_range(2.0, 4.5) \
				+ Vector3(-dir.z, 0.0, dir.x) * _rng.randf_range(-1.5, 1.5)
		ang = _axis() * _rng.randf_range(4.0, 10.0)
	_spawn(index, d, model, ent.x, lin, ang, v)
	_feedback(v, ent.x, base)
	if model == "hydrant":
		_start_geyser(base)


func _blast_knock(index: int, pos: Vector3) -> void:
	var p: Dictionary = props.placements[index]
	var model: String = p["model"]
	if not TABLE.has(model) or bool(p.get("taken", false)):
		return
	var ent: Vector2 = TABLE[model]
	var d: Dictionary = props.detach(index)
	if d.is_empty():
		return
	var base: Vector3 = p["pos"]
	var away := Vector3(base.x - pos.x, 0.0, base.z - pos.z)
	if away.length_squared() < 0.01:
		away = Vector3(_rng.randf_range(-1.0, 1.0), 0.0, _rng.randf_range(-1.0, 1.0))
	away = away.normalized()
	var lin := away * _rng.randf_range(6.0, 14.0) + Vector3.UP * _rng.randf_range(4.0, 8.0)
	_spawn(index, d, model, ent.x, lin, _axis() * _rng.randf_range(3.0, 9.0), null)
	if model == "hydrant":
		_start_geyser(base)


## Impact feedback: sound, the vehicle's lost speed and the damage it takes.
func _feedback(v: Node3D, mass: float, at: Vector3) -> void:
	var pos := at + Vector3.UP * 0.4
	var k := clampf(log(mass / 3.0) / log(400.0 / 3.0), 0.0, 1.0)
	Sfx.play("impact_metal", pos, -5.0, lerpf(1.25, 0.8, k), 90.0)
	if mass >= 150.0:
		Sfx.play("crash_1", pos, -7.0, 1.0, 120.0)
	var rb := v as RigidBody3D
	if rb == null:
		return
	# an impulse, not a velocity set: a vehicle body whose velocity is overwritten tick after tick sinks
	var loss := clampf(mass / (mass + 800.0), 0.02, 0.25)
	rb.apply_central_impulse(-rb.linear_velocity * (loss * rb.mass))
	v.call("apply_damage", 1.0 + mass * 0.02, null, pos, Vector3.UP, "crash")


func _axis() -> Vector3:
	var a := Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0))
	if a.length_squared() < 0.01:
		a = Vector3.UP
	return a.normalized()


# ------------------------------------------------------------------------------- loose body

func _spawn(index: int, d: Dictionary, model: String, mass: float, lin: Vector3, ang: Vector3,
		car: Node3D) -> Loose:
	var xf: Transform3D = d["transform"]
	var local: Transform3D = d.get("local", Transform3D.IDENTITY)
	var body := RigidBody3D.new()
	body.name = "Loose_%s_%d" % [model, index]
	body.mass = mass
	body.collision_layer = Game.LAYER_DEBRIS
	body.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_DEBRIS | Game.LAYER_VEHICLE
	var pm := PhysicsMaterial.new()
	pm.friction = 0.7
	pm.bounce = 0.25
	body.physics_material_override = pm
	body.linear_damp = 0.05
	body.angular_damp = 0.4
	body.set_meta(&"knock_model", model)
	body.add_to_group(&"knock_debris")
	add_child(body)
	body.global_transform = xf
	# the body sits on the placement frame, so the collider spec is used as it is
	var spec: Array = d["spec"]
	if spec.is_empty():
		var box := BoxShape3D.new()
		var a: AABB = (d["mesh"] as Mesh).get_aabb()
		box.size = Vector3(maxf(a.size.x, 0.2), maxf(a.size.y, 0.2), maxf(a.size.z, 0.2))
		var cs := CollisionShape3D.new()
		cs.shape = box
		cs.transform = local * Transform3D(Basis.IDENTITY, a.get_center())
		body.add_child(cs)
	else:
		for entry: Array in spec:
			var size: Vector3 = entry[1]
			var off: Vector3 = entry[2]
			var shape: Shape3D = null
			if int(entry[0]) == 1:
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
			cs.transform = Transform3D(xf.basis, xf.basis * off)
			body.add_child(cs)
	var mesh: Mesh = d["mesh"]
	if LIT.has(model):
		mesh = _dark_mesh(mesh)
		if model != "traffic_light":
			_kill_lamps(xf.origin)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = 1
	mm.set_instance_transform(0, local)
	mm.set_instance_color(0, d["color"])
	mm.set_instance_custom_data(0, d["custom"])
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Mesh"
	mmi.multimesh = mm
	mmi.extra_cull_margin = 2.0
	body.add_child(mmi)
	body.linear_velocity = lin
	body.angular_velocity = ang
	var rec := Loose.new()
	rec.body = body
	rec.visual = mmi
	rec.model = model
	rec.age = 0.0
	if car != null and is_instance_valid(car):
		body.add_collision_exception_with(car)
		rec.car = car
	else:
		rec.excepted = false
	_loose.append(rec)
	while _loose.size() > MAX_LOOSE:
		var old: Loose = _loose.pop_front()
		if is_instance_valid(old.body):
			old.body.queue_free()
	return rec


## The baked pool of light under a lamp dies with the lamp.
func _kill_lamps(at: Vector3) -> void:
	var nl: Node = main.get("night_lights") if main != null else null
	if nl != null and nl.has_method("dim_lamps_near"):
		nl.call("dim_lamps_near", at, 4.5)


## A copy of `src` with every light-emitting surface swapped for a dark material.
func _dark_mesh(src: Mesh) -> Mesh:
	var out := src.duplicate() as Mesh
	var dark: StandardMaterial3D = null
	for i in out.get_surface_count():
		if not _emits(out.surface_get_material(i)):
			continue
		if dark == null:
			dark = StandardMaterial3D.new()
			dark.albedo_color = Color(0.045, 0.045, 0.055)
			dark.roughness = 0.55
			dark.metallic = 0.1
		out.surface_set_material(i, dark)
	return out


static func _emits(m: Material) -> bool:
	if m == null:
		return false
	if m is BaseMaterial3D:
		var b := m as BaseMaterial3D
		if b.emission_enabled and b.emission_energy_multiplier > 0.0:
			return true
	if m is ShaderMaterial:
		# the prop materials are shader swaps (PropMats), so the lamp lens keeps no material name
		var sm := m as ShaderMaterial
		if sm.shader != null:
			var path := sm.shader.resource_path.to_lower()
			if path.contains("emissive") or path.contains("signal"):
				return true
	var n := m.resource_name.to_lower()
	return n.contains("light") or n.contains("lamp") or n.contains("signal") or n.contains("glow")


# ------------------------------------------------------------------------------- lifecycle

func _tick_loose(delta: float) -> void:
	if _loose.is_empty():
		return
	var have_cam := false
	var cam := Vector3.ZERO
	var vp := get_viewport()
	if vp != null:
		var c := vp.get_camera_3d()
		if c != null:
			have_cam = true
			cam = c.global_position
	for i in range(_loose.size() - 1, -1, -1):
		var rec: Loose = _loose[i]
		if not is_instance_valid(rec.body):
			_loose.remove_at(i)
			continue
		rec.age += delta
		if rec.excepted and rec.age >= EXCEPTION_TIME:
			rec.excepted = false
			if rec.car != null and is_instance_valid(rec.car):
				rec.body.remove_collision_exception_with(rec.car)
			rec.car = null
		if rec.traffic and rec.age >= TRAFFIC_TIME:
			rec.traffic = false
			rec.body.collision_mask &= ~Game.LAYER_VEHICLE
		if have_cam and rec.age > 1.0 and rec.body.global_position.distance_squared_to(cam) > CULL_DIST * CULL_DIST:
			rec.body.queue_free()
			_loose.remove_at(i)
			continue
		if not rec.dying and rec.age >= lifetime:
			rec.dying = true
			rec.body.freeze = true
			rec.body.collision_layer = 0
			rec.body.collision_mask = 0
		if rec.dying:
			rec.shrink += delta
			var k := clampf(1.0 - rec.shrink / SHRINK_TIME, 0.0, 1.0)
			rec.visual.scale = Vector3.ONE * maxf(k, 0.02)
			if rec.shrink >= SHRINK_TIME:
				rec.body.queue_free()
				_loose.remove_at(i)


# ----------------------------------------------------------------------------------- geysers

func _start_geyser(base: Vector3) -> void:
	var g: Geyser = null
	for cand: Geyser in _geysers:
		if not cand.active:
			g = cand
			break
	if g == null:
		if _geysers.size() < GEYSER_POOL:
			g = _build_geyser()
		else:
			g = _geysers[_geyser_turn % _geysers.size()]
			_geyser_turn += 1
			_stop_loop(g)
	_run_geyser(g, base)


func _build_geyser() -> Geyser:
	var g := Geyser.new()
	var node := Node3D.new()
	node.name = "Geyser%d" % _geysers.size()
	node.visible = false
	add_child(node)
	g.node = node

	var col_mat := _water_mat("smoke", false)
	var col_pm := ParticleProcessMaterial.new()
	col_pm.direction = Vector3.UP
	col_pm.spread = 4.0
	col_pm.initial_velocity_min = 11.0
	col_pm.initial_velocity_max = 13.0
	col_pm.gravity = Vector3(0.0, -9.8, 0.0)
	col_pm.scale_min = 0.5
	col_pm.scale_max = 0.5
	col_pm.scale_curve = _curve([[0.0, 1.0], [0.55, 1.9], [1.0, 2.8]])
	col_pm.color_ramp = _ramp([Color(0.80, 0.90, 1.0, 0.7), Color(0.88, 0.94, 1.0, 0.6),
			Color(0.94, 0.97, 1.0, 0.0)], [0.0, 0.3, 1.0])
	col_pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	col_pm.emission_sphere_radius = 0.12
	col_pm.lifetime_randomness = 0.2
	col_pm.angle_min = -180.0
	col_pm.angle_max = 180.0
	var col := GPUParticles3D.new()
	col.name = "Column"
	col.amount = 220
	col.lifetime = 1.6
	col.local_coords = false
	col.explosiveness = 0.0
	col.randomness = 0.35
	col.fixed_fps = 0
	col.interpolate = true
	col.fract_delta = true
	col.visibility_aabb = AABB(Vector3(-8.0, -1.0, -8.0), Vector3(16.0, 16.0, 16.0))
	col.process_material = col_pm
	var col_quad := QuadMesh.new()
	col_quad.size = Vector2(1.0, 1.0)
	col_quad.material = col_mat
	col.draw_pass_1 = col_quad
	col.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	col.emitting = false
	node.add_child(col)
	g.column = col

	var mist_mat := _water_mat("smoke", false)
	var mist_pm := ParticleProcessMaterial.new()
	mist_pm.direction = Vector3.UP
	mist_pm.spread = 75.0
	mist_pm.initial_velocity_min = 2.5
	mist_pm.initial_velocity_max = 5.5
	mist_pm.gravity = Vector3(0.0, -5.0, 0.0)
	mist_pm.scale_min = 1.2
	mist_pm.scale_max = 2.2
	mist_pm.scale_curve = _curve([[0.0, 0.7], [1.0, 1.6]])
	mist_pm.color_ramp = _ramp([Color(0.84, 0.92, 1.0, 0.30), Color(0.90, 0.95, 1.0, 0.16),
			Color(0.94, 0.97, 1.0, 0.0)], [0.0, 0.35, 1.0])
	mist_pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	mist_pm.emission_sphere_radius = 0.45
	mist_pm.lifetime_randomness = 0.3
	var mist := GPUParticles3D.new()
	mist.name = "Mist"
	mist.amount = 60
	mist.lifetime = 1.2
	mist.local_coords = false
	mist.explosiveness = 0.0
	mist.randomness = 0.5
	mist.fixed_fps = 0
	mist.interpolate = true
	mist.fract_delta = true
	mist.position = Vector3(0.0, 0.15, 0.0)
	mist.visibility_aabb = AABB(Vector3(-6.0, -1.0, -6.0), Vector3(12.0, 4.0, 12.0))
	mist.process_material = mist_pm
	var mist_quad := QuadMesh.new()
	mist_quad.size = Vector2(1.0, 1.0)
	mist_quad.material = mist_mat
	mist.draw_pass_1 = mist_quad
	mist.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mist.emitting = false
	node.add_child(mist)
	g.mist = mist

	# the wet patch is a decal, so it lies on the pavement and on the road at their own heights
	var grad := Gradient.new()
	grad.set_color(0, Color(1.0, 1.0, 1.0, 1.0))
	grad.set_color(1, Color(1.0, 1.0, 1.0, 0.0))
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	tex.width = 128
	tex.height = 128
	var patch := Decal.new()
	patch.name = "Wet"
	patch.texture_albedo = tex
	patch.modulate = Color(0.03, 0.05, 0.06, 0.55)
	patch.size = Vector3(6.5, 0.7, 6.5)
	patch.position = Vector3(0.0, 0.2, 0.0)
	patch.scale = Vector3.ONE * 0.08
	patch.upper_fade = 0.3
	patch.lower_fade = 0.3
	node.add_child(patch)
	g.patch = patch

	_geysers.append(g)
	return g


func _run_geyser(g: Geyser, base: Vector3) -> void:
	g.node.global_position = base
	g.node.visible = true
	g.age = 0.0
	g.active = true
	g.column.emitting = true
	g.column.amount_ratio = 1.0
	g.mist.emitting = true
	g.mist.amount_ratio = 1.0
	g.patch.scale = Vector3.ONE * 0.08
	g.patch.modulate = Color(0.03, 0.05, 0.06, 0.55)
	if g.loop == null:
		g.loop = Sfx.make_loop("rain_loop", g.node, true)
	if g.loop is AudioStreamPlayer3D:
		var p := g.loop as AudioStreamPlayer3D
		p.name = "GeyserLoop"
		p.unit_size = 12.0
		p.max_distance = 120.0
		p.position = Vector3(0.0, 0.4, 0.0)
		p.pitch_scale = 1.4
		p.volume_db = -6.0
		p.play()
	Sfx.play("splash", base, -4.0, 0.8, 80.0)


func _tick_geysers(delta: float) -> void:
	for g: Geyser in _geysers:
		if not g.active:
			continue
		g.age += delta
		var left := GEYSER_TIME - g.age
		if left <= 0.0:
			g.active = false
			g.column.emitting = false
			g.mist.emitting = false
			g.node.visible = false
			_stop_loop(g)
			continue
		var k := clampf(left / GEYSER_TAPER, 0.0, 1.0)
		var grow := clampf(g.age / 1.5, 0.0, 1.0)
		g.patch.scale = Vector3.ONE * lerpf(0.08, 1.0, grow)
		g.patch.modulate = Color(0.03, 0.05, 0.06, 0.55 * lerpf(0.35, 1.0, k))
		g.column.amount_ratio = lerpf(0.25, 1.0, k)
		g.mist.amount_ratio = lerpf(0.25, 1.0, k)
		if g.loop is AudioStreamPlayer3D:
			(g.loop as AudioStreamPlayer3D).volume_db = lerpf(-34.0, -6.0, k)


func _stop_loop(g: Geyser) -> void:
	if g.loop == null or not is_instance_valid(g.loop):
		g.loop = null
		return
	if g.loop is AudioStreamPlayer3D:
		(g.loop as AudioStreamPlayer3D).stop()
	g.loop.queue_free()
	g.loop = null


func _on_exploded(pos: Vector3, radius: float, _source: Node) -> void:
	if props == null:
		return
	var r := radius * 0.7
	var r2 := r * r
	var c0 := _cell(pos - Vector3(r, 0.0, r))
	var c1 := _cell(pos + Vector3(r, 0.0, r))
	for cz in range(c0.y, c1.y + 1):
		for cx in range(c0.x, c1.x + 1):
			var key := Vector2i(cx, cz)
			if not _grid.has(key):
				continue
			var list: Array = _grid[key]
			for i: int in list:
				var p: Dictionary = props.placements[i]
				if bool(p.get("taken", false)):
					continue
				var base: Vector3 = p["pos"]
				var dx := base.x - pos.x
				var dz := base.z - pos.z
				if dx * dx + dz * dz > r2:
					continue
				_blast_knock(i, pos)


# ---------------------------------------------------------------------------------- helpers

func _water_mat(tex_name: String, additive: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = Tex.get_tex(tex_name, Color(1.0, 1.0, 1.0, 0.5))
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.billboard_keep_scale = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_receive_shadows = true
	m.disable_ambient_light = true
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	return m


static func _ramp(cols: Array, offs: Array) -> GradientTexture1D:
	var g := Gradient.new()
	var c := PackedColorArray()
	for col: Color in cols:
		c.append(col)
	g.colors = c
	var o := PackedFloat32Array()
	for off: float in offs:
		o.append(off)
	g.offsets = o
	var t := GradientTexture1D.new()
	t.gradient = g
	t.use_hdr = true
	return t


static func _curve(points: Array) -> CurveTexture:
	var c := Curve.new()
	for pair: Array in points:
		c.add_point(Vector2(float(pair[0]), float(pair[1])))
	var t := CurveTexture.new()
	t.curve = c
	return t
