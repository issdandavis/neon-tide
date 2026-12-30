class_name Vehicle
extends VehicleBody3D
## Road vehicle: raycast-wheel physics with arcade assists, damage, lights, sounds and seats.
## A driver (the player or traffic AI) only writes throttle_in / steer_in / brake_in / handbrake_in.

signal destroyed(vehicle: Vehicle)
signal driver_changed(vehicle: Vehicle, driver: Node)
signal damaged(vehicle: Vehicle, amount: float, source: Node, hit_pos: Vector3, kind: String)

const MODEL_DIR := "res://assets/models/vehicles/"
const GRAVITY := 9.81
const CRASH_MIN_DV := 2.4        ## sudden velocity change (m/s) that counts as a crash
const CRASH_DAMAGE := 11.0       ## health lost per m/s above CRASH_MIN_DV
const SUSP_REST := 0.16
const SUSP_TRAVEL := 0.13
const GEAR_TOPS: Array[float] = [0.17, 0.34, 0.53, 0.76, 1.0]
const WHEEL_NAMES: Array[String] = ["wheel_fl", "wheel_fr", "wheel_rl", "wheel_rr"]
const PAINTS: Array[Color] = [
	Color(0.86, 0.86, 0.84), Color(0.60, 0.62, 0.65), Color(0.05, 0.05, 0.06), Color(0.19, 0.20, 0.22),
	Color(0.55, 0.05, 0.05), Color(0.07, 0.20, 0.52), Color(0.04, 0.08, 0.22), Color(0.07, 0.28, 0.16),
	Color(0.72, 0.64, 0.50), Color(0.82, 0.36, 0.06), Color(0.86, 0.70, 0.08), Color(0.05, 0.36, 0.40),
	Color(0.34, 0.06, 0.12),
]

## Tuning: accel = peak acceleration (m/s^2), brake_g = full-brake deceleration in g,
## grip / rear_grip = tyre friction, steer = max steering angle (rad), stiffness = suspension.
const SPECS := {
	"sport": {
		"name": "Cometa GT", "kind": "sport", "mass": 1350.0, "seats": 2, "max_speed_kmh": 245.0,
		"engine_sound": "engine_sport_loop", "accel": 8.4, "brake_g": 1.25, "grip": 2.7, "rear_grip": 2.5,
		"steer": 0.62, "downforce": 1.0, "health": 900.0, "stiffness": 48.0, "com_y": 0.33,
	},
	"sedan": {
		"name": "Brisa", "kind": "car", "mass": 1500.0, "seats": 4, "max_speed_kmh": 190.0,
		"engine_sound": "engine_car_loop", "accel": 5.4, "brake_g": 1.05, "grip": 2.2, "rear_grip": 2.2,
		"steer": 0.60, "downforce": 0.6, "health": 1000.0, "stiffness": 44.0, "com_y": 0.38,
	},
	"hatch": {
		"name": "Viento", "kind": "car", "mass": 1200.0, "seats": 4, "max_speed_kmh": 175.0,
		"engine_sound": "engine_car_loop", "accel": 5.0, "brake_g": 1.05, "grip": 2.2, "rear_grip": 2.2,
		"steer": 0.62, "downforce": 0.5, "health": 900.0, "stiffness": 44.0, "com_y": 0.38,
	},
	"suv": {
		"name": "Sierra", "kind": "suv", "mass": 2100.0, "seats": 4, "max_speed_kmh": 180.0,
		"engine_sound": "engine_truck_loop", "accel": 4.8, "brake_g": 1.0, "grip": 2.0, "rear_grip": 2.0,
		"steer": 0.58, "downforce": 0.5, "health": 1300.0, "stiffness": 42.0, "com_y": 0.50,
	},
	"pickup": {
		"name": "Ranchero", "kind": "pickup", "mass": 2200.0, "seats": 2, "max_speed_kmh": 165.0,
		"engine_sound": "engine_truck_loop", "accel": 4.4, "brake_g": 0.95, "grip": 1.9, "rear_grip": 1.85,
		"steer": 0.56, "downforce": 0.4, "health": 1400.0, "stiffness": 42.0, "com_y": 0.52,
	},
	"van": {
		"name": "Cargo", "kind": "van", "mass": 2400.0, "seats": 2, "max_speed_kmh": 145.0,
		"engine_sound": "engine_truck_loop", "accel": 3.6, "brake_g": 0.9, "grip": 1.8, "rear_grip": 1.85,
		"steer": 0.56, "downforce": 0.3, "health": 1400.0, "stiffness": 40.0, "com_y": 0.62,
	},
	"taxi": {
		"name": "Taxi", "kind": "taxi", "mass": 1500.0, "seats": 4, "max_speed_kmh": 195.0,
		"engine_sound": "engine_car_loop", "accel": 5.6, "brake_g": 1.05, "grip": 2.2, "rear_grip": 2.2,
		"steer": 0.60, "downforce": 0.6, "health": 1000.0, "stiffness": 44.0, "com_y": 0.38, "fixed_paint": true,
	},
	"police": {
		"name": "Police", "kind": "police", "mass": 1550.0, "seats": 4, "max_speed_kmh": 215.0,
		"engine_sound": "engine_car_loop", "accel": 7.0, "brake_g": 1.15, "grip": 2.5, "rear_grip": 2.5,
		"steer": 0.60, "downforce": 0.8, "health": 1300.0, "stiffness": 46.0, "com_y": 0.36, "fixed_paint": true,
	},
}

static var _slab_cache := {}
static var _smoke_mat: StandardMaterial3D
static var _smoke_curve: Curve
static var _smoke_ramp: Gradient

var vehicle_id := "sedan"
var spec: Dictionary = {}
var driver: Node = null
var is_player_driven := false
var ai_controlled := false
var health := 1000.0
var max_health := 1000.0
var engine_on := false
var throttle_in := 0.0
var steer_in := 0.0
var brake_in := 0.0
var handbrake_in := true
var lights_on := false
var siren_on := false
var horn_on := false
var auto_lights := true
var paint_color := Color(0.6, 0.6, 0.6)
var paint_override := false
var rpm := 0.0
var forward_speed := 0.0
var grounded := false
var model: Node3D
var wheels: Array[VehicleWheel3D] = []

var _body: MeshInstance3D
var _wheel_meshes: Array[Node3D] = []
var _wheel_radius := 0.34
var _wheel_spin := 0.0
var _seats: Array[Node3D] = []
var _doors: Array[Node3D] = []
var _lamp_head: Node3D
var _lamp_tail: Node3D
var _hood_local := Vector3(0.0, 0.9, -1.5)
var _headlights: Array[SpotLight3D] = []
var _tail_light: OmniLight3D
var _bar_lights: Array[OmniLight3D] = []
var _mats := {}
var _engine_snd: AudioStreamPlayer3D
var _skid_snd: AudioStreamPlayer3D
var _horn_snd: AudioStreamPlayer3D
var _siren_snd: AudioStreamPlayer3D
var _smoke_fx: CPUParticles3D
var _steer := 0.0
var _gear := 0
var _prev_vel := Vector3.ZERO
var _crash_cd := 0.0
var _alive := true
var _burning := false
var _burn_left := 0.0
var _burn_source: Node = null
var _exploded := false
var _wreck_t := 0.0
var _fx_t := 0.0
var _fire_node: Node3D
var _smoke_node: Node3D
var _flash_t := 0.0
var _flash_phase := -1
var _lights_state := false
var _braking := false
var _reversing := false
var _siren_state := false
var _horn_state := false
var _skid := 0.0
var _flip_t := 0.0
var _water_t := 0.0
var _hit_box: BoxShape3D
var _hit_xform := Transform3D()
var _exit_shape := CapsuleShape3D.new()
var _rng := RandomNumberGenerator.new()

# tuning copies of the spec (typed)
var _accel := 5.0
var _brake_g := 1.0
var _front_grip := 2.2
var _rear_grip := 2.2
var _wheelbase := 2.7
var _oy := 0.0                      ## height of the node origin (centre of mass) above the ground
var _steer_angle := 0.6
var _downforce := 0.5
var _top_speed := 50.0
var _engine_force := 7000.0


## Create a vehicle of the given model id; call before adding it to the tree.
static func create(id: String, paint := Color(-1.0, 0.0, 0.0)) -> Vehicle:
	var v := Vehicle.new()
	v.vehicle_id = id
	v.name = "Vehicle_" + id
	if paint.r >= 0.0:
		v.paint_override = true
		v.paint_color = paint
	return v


func _ready() -> void:
	_rng.randomize()
	add_to_group("vehicles")
	collision_layer = Game.LAYER_VEHICLE
	collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE
	contact_monitor = true
	max_contacts_reported = 6
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp = 0.12
	spec = (SPECS.get(vehicle_id, SPECS["sedan"]) as Dictionary).duplicate()
	spec["id"] = vehicle_id
	mass = spec["mass"]
	max_health = spec["health"]
	health = max_health
	_accel = spec["accel"]
	_brake_g = spec["brake_g"]
	_front_grip = spec["grip"]
	_rear_grip = spec["rear_grip"]
	_steer_angle = spec["steer"]
	_downforce = spec["downforce"]
	_top_speed = float(spec["max_speed_kmh"]) / 3.6
	_engine_force = _accel * mass
	if not paint_override and not spec.get("fixed_paint", false):
		paint_color = PAINTS[_rng.randi() % PAINTS.size()]
		paint_override = true
	# The node origin sits at the centre of mass. VehicleBody3D applies tyre side forces at
	# (contact height - origin height) * wheel_roll_influence, so a ground-level origin would
	# give the tyres full leverage about the centre of mass and roll the car in hard corners.
	_oy = spec["com_y"]
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3.ZERO
	_build_model()
	_build_wheels()
	_build_shapes()
	_build_lights()
	_exit_shape.radius = 0.32
	_exit_shape.height = 1.7


# ------------------------------------------------------------------ construction

static func _rel_xform(node: Node3D, ancestor: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != ancestor:
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf


static func _find(model_node: Node, node_name: String) -> Node3D:
	return model_node.find_child(node_name, true, false) as Node3D


func _build_model() -> void:
	var path := MODEL_DIR + vehicle_id + ".glb"
	if not ResourceLoader.exists(path):
		push_error("Vehicle model missing: " + path)
		return
	var scene := load(path) as PackedScene
	model = scene.instantiate() as Node3D
	model.name = "Model"
	model.position = Vector3(0.0, -_oy, 0.0)
	add_child(model)
	_body = _find(model, "body") as MeshInstance3D
	for nm: String in ["seat_driver", "seat_passenger"]:
		var s := _find(model, nm)
		if s != null:
			_seats.append(s)
	for nm: String in ["door_driver", "door_passenger"]:
		var d := _find(model, nm)
		if d != null:
			_doors.append(d)
	_lamp_head = _find(model, "light_head")
	_lamp_tail = _find(model, "light_tail")
	if _body == null or _body.mesh == null:
		return
	var mesh := _body.mesh
	for i in mesh.get_surface_count():
		var src := mesh.surface_get_material(i)
		if src == null:
			continue
		var mname := src.resource_name
		var base := src as BaseMaterial3D
		if base == null:
			continue
		match mname:
			"paint", "paint2", "glass", "headlight", "taillight", "reverse", "lightbar_red", "lightbar_blue", "taxi_sign":
				var m := base.duplicate() as BaseMaterial3D
				_tune_material(mname, m)
				_body.set_surface_override_material(i, m)
				_mats[mname] = m


func _tune_material(mname: String, m: BaseMaterial3D) -> void:
	match mname:
		"paint", "paint2":
			m.clearcoat_enabled = true
			m.clearcoat = 1.0
			m.clearcoat_roughness = 0.06
			m.metallic = 0.6
			m.roughness = 0.34
			if mname == "paint" and paint_override:
				m.albedo_color = paint_color
		"glass":
			m.albedo_color = Color(0.03, 0.04, 0.05, 0.62)
			m.roughness = 0.03
			m.metallic_specular = 0.9
		"headlight":
			m.emission_enabled = true
			m.emission_energy_multiplier = 0.0
		"taillight":
			m.emission_enabled = true
			m.emission_energy_multiplier = 0.25
		"reverse":
			m.emission_enabled = true
			m.emission = Color(1.0, 1.0, 0.95)
			m.emission_energy_multiplier = 0.0
		"lightbar_red", "lightbar_blue", "taxi_sign":
			m.emission_enabled = true
			m.emission_energy_multiplier = 0.15


func _build_wheels() -> void:
	if model == null:
		return
	var stiff: float = spec["stiffness"]
	var sag := GRAVITY / (4.0 * stiff)
	for i in WHEEL_NAMES.size():
		var wm := _find(model, WHEEL_NAMES[i])
		if wm == null:
			continue
		var radius := 0.34
		var mi := wm as MeshInstance3D
		if mi != null:
			radius = mi.get_aabb().size.y * 0.5
		var p := _rel_xform(wm, model).origin
		var w := VehicleWheel3D.new()
		w.name = "Wheel_" + WHEEL_NAMES[i].trim_prefix("wheel_")
		w.position = Vector3(p.x, p.y + SUSP_REST - sag - _oy, p.z)
		w.wheel_radius = radius
		w.wheel_rest_length = SUSP_REST
		w.suspension_travel = SUSP_TRAVEL
		w.suspension_stiffness = stiff
		w.suspension_max_force = mass * GRAVITY * 0.25 * 3.2
		w.damping_compression = 2.0
		w.damping_relaxation = 2.6
		w.wheel_roll_influence = 0.05
		w.use_as_traction = true
		w.use_as_steering = i < 2
		w.wheel_friction_slip = _front_grip if i < 2 else _rear_grip
		add_child(w)
		wm.get_parent().remove_child(wm)
		w.add_child(wm)
		wm.position = Vector3.ZERO
		wm.rotation = Vector3.ZERO
		wheels.append(w)
		_wheel_meshes.append(wm)
		_wheel_radius = radius
	if wheels.size() >= 4:
		_wheelbase = absf(wheels[0].position.z - wheels[2].position.z)


## Height profile of a body mesh in slices along its length (cached per model).
static func _slabs_for(id: String, mesh: Mesh) -> Dictionary:
	if _slab_cache.has(id):
		return _slab_cache[id]
	var aabb := mesh.get_aabb()
	var n := 10
	var z0 := aabb.position.z
	var dz := aabb.size.z / n
	var tops := PackedFloat32Array()
	tops.resize(n)
	tops.fill(0.0)
	for s in mesh.get_surface_count():
		var verts: PackedVector3Array = mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]
		for v in verts:
			var k := clampi(int((v.z - z0) / dz), 0, n - 1)
			if v.y > tops[k]:
				tops[k] = v.y
	var d := {"tops": tops, "z0": z0, "dz": dz, "hw": aabb.size.x * 0.5 - 0.09,
			"length": aabb.size.z, "height": aabb.size.y}
	_slab_cache[id] = d
	return d


func _build_shapes() -> void:
	if _body == null or _body.mesh == null:
		return
	var sl: Dictionary = _slabs_for(vehicle_id, _body.mesh)
	var tops: PackedFloat32Array = sl["tops"]
	var z0: float = sl["z0"]
	var dz: float = sl["dz"]
	var hw: float = sl["hw"]
	var y0 := 0.27
	for k in tops.size():
		var top := tops[k] - 0.03
		if top - y0 < 0.12:
			continue
		var shape := BoxShape3D.new()
		shape.size = Vector3(hw * 2.0, top - y0, dz)
		var cs := CollisionShape3D.new()
		cs.shape = shape
		cs.position = Vector3(0.0, (top + y0) * 0.5 - _oy, z0 + (k + 0.5) * dz)
		add_child(cs)
	var hk := clampi(int(0.9 / dz), 0, tops.size() - 1)
	_hood_local = Vector3(0.0, tops[hk] + 0.05 - _oy, z0 + 0.9)
	_hit_box = BoxShape3D.new()
	# a little inside the bodywork: someone standing beside a door or a kerb is not run over
	_hit_box.size = Vector3(hw * 2.0 - 0.1, float(sl["height"]), float(sl["length"]) + 0.1)
	_hit_xform = Transform3D(Basis(), Vector3(0.0, float(sl["height"]) * 0.5 - _oy, z0 + float(sl["length"]) * 0.5))


func _build_lights() -> void:
	if _body == null or _lamp_head == null:
		return
	var hw := _body.get_aabb().size.x * 0.5 - 0.30
	var base := _rel_xform(_lamp_head, self).origin
	for sx: float in [-1.0, 1.0]:
		var l := SpotLight3D.new()
		l.position = Vector3(sx * hw, base.y + 0.02, base.z - 0.04)
		l.rotation_degrees = Vector3(-3.0, 0.0, 0.0)
		l.spot_range = 60.0
		l.spot_angle = 30.0
		l.spot_angle_attenuation = 1.4
		l.spot_attenuation = 0.8
		l.light_color = Color(1.0, 0.95, 0.86)
		l.light_energy = 6.0
		l.light_specular = 0.6
		l.shadow_enabled = false
		l.visible = false
		add_child(l)
		_headlights.append(l)
	if _lamp_tail != null:
		var tb := _rel_xform(_lamp_tail, self).origin
		_tail_light = OmniLight3D.new()
		_tail_light.position = Vector3(0.0, tb.y, tb.z + 0.06)
		_tail_light.light_color = Color(1.0, 0.08, 0.04)
		_tail_light.light_energy = 1.6
		_tail_light.omni_range = 5.0
		_tail_light.shadow_enabled = false
		_tail_light.visible = false
		add_child(_tail_light)
	if spec["kind"] == "police":
		for sx: float in [-1.0, 1.0]:
			var b := OmniLight3D.new()
			b.position = Vector3(sx * 0.31, 1.66 - _oy, 0.25)
			b.light_color = Color(1.0, 0.08, 0.06) if sx < 0.0 else Color(0.08, 0.25, 1.0)
			b.light_energy = 5.0
			b.omni_range = 11.0
			b.shadow_enabled = false
			b.visible = false
			add_child(b)
			_bar_lights.append(b)


# ------------------------------------------------------------------ public API

func get_speed() -> float:
	return linear_velocity.length()


func get_speed_kmh() -> float:
	return linear_velocity.length() * 3.6


func get_seat_transform(seat: int = 0) -> Transform3D:
	if seat >= 0 and seat < _seats.size():
		return _seats[seat].global_transform
	return global_transform * Transform3D(Basis(), Vector3(0.0, 0.6, 0.0))


## A free spot beside the driver's door (falls back to the other side, then behind the car).
## A car that is rolling would run over anyone standing in its path, so while it reverses the
## spot in front of the bonnet is tried first and the one behind it is never used.
func get_exit_position() -> Vector3:
	var fwd := -global_basis.z
	var front := global_position + fwd * (_hit_box.size.z * 0.5 + 0.9)
	var reversing := linear_velocity.dot(fwd) < -1.0
	var cands: Array[Vector3] = []
	if reversing:
		cands.append(front)
	for d in _doors:
		cands.append(d.global_position)
	if cands.is_empty():
		cands.append(global_position - global_basis.x * 1.7 - Vector3.UP * _oy)
	if not reversing:
		cands.append(global_position + global_basis.z * (_hit_box.size.z * 0.5 + 0.9))
		cands.append(front)
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = _exit_shape
	q.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE
	q.exclude = [get_rid()]
	var space := get_world_3d().direct_space_state
	for c in cands:
		q.transform = Transform3D(Basis(), c + Vector3.UP * 0.95)
		if space.intersect_shape(q, 1).is_empty():
			return c
	return cands[0] + Vector3.UP * 0.7


func set_driver(node: Node) -> void:
	if driver == node:
		return
	driver = node
	is_player_driven = node != null and node == Game.player
	if node == null:
		throttle_in = 0.0
		steer_in = 0.0
		brake_in = 0.0
		handbrake_in = true
		horn_on = false
		_set_engine(false)
	else:
		handbrake_in = false
		_set_engine(_alive and not _burning)
	driver_changed.emit(self, node)


func toggle_lights() -> void:
	auto_lights = false
	lights_on = not lights_on


func is_alive() -> bool:
	return _alive


func repair() -> void:
	if not _alive:
		return
	health = max_health
	_burning = false
	if _fire_node != null and is_instance_valid(_fire_node):
		_fire_node.queue_free()
	_fire_node = null
	if _smoke_node != null and is_instance_valid(_smoke_node):
		_smoke_node.queue_free()
	_smoke_node = null


func apply_damage(amount: float, source: Node, hit_pos: Vector3, _hit_normal: Vector3, kind: String) -> void:
	if not _alive or amount <= 0.0:
		return
	damaged.emit(self, amount, source, hit_pos, kind)
	var k := 1.0
	match kind:
		"bullet":
			k = 0.55
		"melee":
			k = 0.2
		"fire":
			k = 0.6
	health -= amount * k
	if health <= 0.0:
		health = 0.0
		_start_burning(source)


func explode() -> void:
	if _exploded:
		return
	_exploded = true
	_alive = false
	_burning = false
	_set_engine(false)
	horn_on = false
	siren_on = false
	lights_on = false
	auto_lights = false
	var pos := global_position + Vector3.UP * (0.7 - _oy)
	var src: Node = _burn_source if _burn_source != null else self
	if driver != null and is_instance_valid(driver) and driver.has_method("apply_damage"):
		driver.call("apply_damage", 400.0, src, pos, Vector3.UP, "explosion")
	Fx.explosion(pos, 7.5, 260.0, src)
	apply_central_impulse((Vector3.UP * 5.0 + Vector3(_rng.randf_range(-1.0, 1.0), 0.0, _rng.randf_range(-1.0, 1.0)) * 2.0) * mass)
	apply_torque_impulse(Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-0.4, 0.4), _rng.randf_range(-1.0, 1.0)) * mass * 1.4)
	_burnt()
	_wreck_t = 0.0
	destroyed.emit(self)


# ------------------------------------------------------------------ physics

func _physics_process(delta: float) -> void:
	var vel := linear_velocity
	var v := vel.dot(-global_basis.z)
	var speed := vel.length()
	forward_speed = v
	_crash_cd = maxf(0.0, _crash_cd - delta)

	var contacts := 0
	for i in wheels.size():
		if wheels[i].is_in_contact():
			contacts += 1
	grounded = contacts >= 2

	# steering: full lock at parking speed; at speed just enough angle for ~70% of the tyres' grip
	var steer_max := minf(_steer_angle, atan(_wheelbase * _front_grip * GRAVITY * 0.7 / maxf(v * v, 0.01)))
	var target := clampf(steer_in, -1.0, 1.0) * steer_max
	_steer = Util.damp(_steer, target, lerpf(5.0, 10.0, Util.sstep(0.0, 12.0, absf(v))), delta)
	steering = _steer

	# engine, brakes, reverse
	var alive := _alive and not _burning
	var thr := clampf(throttle_in, -1.0, 1.0) if (engine_on and alive) else 0.0
	var brk := clampf(brake_in, 0.0, 1.0)
	var force := 0.0
	if thr > 0.0:
		if v < -1.5:
			brk = maxf(brk, thr)
		else:
			force = thr * _engine_force * clampf(1.0 - pow(maxf(v, 0.0) / (_top_speed * 1.12), 3.0), 0.0, 1.0)
	elif thr < 0.0:
		if v > 1.5:
			brk = maxf(brk, -thr)
		else:
			force = thr * _engine_force * 0.55 * clampf(1.0 - pow(absf(v) / (_top_speed * 0.28), 2.0), 0.0, 1.0)
	if brk > 0.0:
		force *= 1.0 - brk
	if absf(v) > _top_speed * 1.05 and force * v > 0.0:
		force = 0.0
	var brake_imp := brk * _brake_g * GRAVITY * mass * 0.25 * delta
	if handbrake_in or not alive:
		brake_imp = maxf(brake_imp, 0.8 * _brake_g * GRAVITY * mass * 0.25 * delta)
	# VehicleBody3D pushes towards +Z for a positive force; the models face -Z
	engine_force = -force * 0.25 if grounded else 0.0
	brake = brake_imp
	var slide := handbrake_in and speed > 3.0
	for i in wheels.size():
		if i >= 2:
			wheels[i].wheel_friction_slip = _rear_grip * (0.42 if slide else 1.0)

	# aero drag, rolling resistance, engine braking, downforce
	if grounded:
		var drag := (0.0006 * speed * speed + 0.15 + (0.45 if absf(thr) < 0.05 else 0.0)) * mass
		drag = minf(drag, mass * speed / delta)
		if speed > 0.05:
			apply_central_force(-vel / speed * drag)
		apply_central_force(-global_basis.y * (_downforce * speed * speed))
	else:
		angular_velocity = angular_velocity * (1.0 - minf(1.0, 0.9 * delta))

	# a car on its roof or side rights itself after a moment
	var up := global_basis.y
	var upright := up.dot(Vector3.UP)
	if upright < 0.35 and speed < 5.0:
		_flip_t += delta
		if _flip_t > 1.2:
			var axis := up.cross(Vector3.UP)
			if axis.length() > 0.01:
				apply_torque(axis.normalized() * ((1.0 - upright) * mass * 9.0) - angular_velocity * (mass * 1.2))
	else:
		_flip_t = 0.0

	# skid amount drives the tyre smoke and the screech
	var lat := absf(vel.dot(global_basis.x))
	var skid := clampf((lat - 2.2) / 5.0, 0.0, 1.0)
	if slide and speed > 5.0:
		skid = maxf(skid, 0.75)
	if brk > 0.8 and speed > 18.0:
		skid = maxf(skid, 0.3)
	if grounded and thr > 0.9 and v > 0.2 and v < 5.0 and _accel > 7.0:
		skid = maxf(skid, 0.4)
	if not grounded:
		skid = 0.0
	_skid = skid

	# fake gearbox: gives the engine note its rises and drops
	var g := _gear
	while g < GEAR_TOPS.size() - 1 and absf(v) > _top_speed * GEAR_TOPS[g] * 0.97:
		g += 1
	while g > 0 and absf(v) < _top_speed * GEAR_TOPS[g - 1] * 0.80:
		g -= 1
	_gear = g
	var lo: float = 0.0 if g == 0 else _top_speed * GEAR_TOPS[g - 1] * 0.62
	var hi: float = _top_speed * GEAR_TOPS[g]
	var rpm_target := 0.22 + 0.78 * clampf((absf(v) - lo) / maxf(hi - lo, 0.1), 0.0, 1.0)
	if not grounded:
		rpm_target = 0.3 + 0.7 * absf(thr)
	rpm = Util.damp(rpm, rpm_target, 9.0, delta)

	# wheel spin
	_wheel_spin -= v / maxf(_wheel_radius, 0.1) * delta
	for i in _wheel_meshes.size():
		if i >= 2 and handbrake_in and speed > 1.0:
			continue
		_wheel_meshes[i].rotation.x = _wheel_spin

	# water: the engine drowns and the car sinks slowly
	if global_position.y - _oy < -0.35:
		if _water_t == 0.0:
			Sfx.play("splash", global_position, -4.0, 0.8, 90.0)
			Fx.water_splash(Vector3(global_position.x, 0.0, global_position.z), 2.0)
		_water_t += delta
		apply_central_force(-vel * mass * 1.4 + Vector3.UP * mass * 3.2)
		if _water_t > 1.2 and engine_on:
			_set_engine(false)
			_burning = false
	else:
		_water_t = 0.0

	if _burning and _alive:
		_burn_left -= delta
		if _burn_left <= 0.0:
			explode()

	if speed > 2.5 and _hit_box != null:
		_hit_characters()
	_prev_vel = vel


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _crash_cd > 0.0 or state.get_contact_count() == 0:
		return
	var dv := (state.linear_velocity - _prev_vel).length()
	if dv > CRASH_MIN_DV:
		_on_crash(dv, state.get_contact_local_position(0), state.get_contact_collider_object(0))


func _on_crash(dv: float, pos: Vector3, other: Object) -> void:
	_crash_cd = 0.35
	apply_damage((dv - CRASH_MIN_DV) * CRASH_DAMAGE, other as Node, pos, Vector3.UP, "crash")
	Sfx.play("crash_%d" % _rng.randi_range(1, 3), pos, clampf(-14.0 + dv * 0.9, -14.0, 3.0),
			_rng.randf_range(0.9, 1.1), 110.0)
	if dv > 8.0:
		Sfx.play("glass_break", pos, -6.0, _rng.randf_range(0.9, 1.1), 80.0)
		Fx.glass_shatter(pos, 1.0)
	if dv > 4.0:
		Fx.sparks(pos, Vector3.UP, 10)
	if is_player_driven:
		Game.camera_shake.emit(clampf(dv / 16.0, 0.12, 1.0), pos)


func _hit_characters() -> void:
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = _hit_box
	q.transform = global_transform * _hit_xform
	q.collision_mask = Game.LAYER_CHARACTER
	var hits := get_world_3d().direct_space_state.intersect_shape(q, 6)
	for h: Dictionary in hits:
		var c := h["collider"] as Node
		if c == null or not c.has_method("apply_damage"):
			continue
		var c3 := c as Node3D
		if c3 == null:
			continue
		var cv := Vector3.ZERO
		var cb := c as CharacterBody3D
		if cb != null:
			cv = cb.velocity
		var rel := linear_velocity - cv
		if rel.length() < 2.5:
			continue
		c.call("apply_damage", (rel.length() - 1.5) * 7.0, self, c3.global_position, rel.normalized(), "crash")
		if c.has_method("push"):
			c.call("push", linear_velocity * 0.85 + Vector3.UP * 2.5)


func _start_burning(source: Node) -> void:
	if _burning:
		return
	_burning = true
	_burn_source = source
	_burn_left = _rng.randf_range(2.2, 4.2)
	_set_engine(false)
	if _fire_node == null or not is_instance_valid(_fire_node):
		_fire_node = Fx.fire(self, _hood_local, 40.0, 1.2)
	if _smoke_node == null or not is_instance_valid(_smoke_node):
		_smoke_node = Fx.smoke_column(self, _hood_local, 40.0, 1.3)


func _burnt() -> void:
	for mname: String in _mats:
		var m := _mats[mname] as BaseMaterial3D
		match mname:
			"paint", "paint2":
				m.albedo_color = Color(0.035, 0.03, 0.028)
				m.metallic = 0.0
				m.roughness = 0.95
				m.clearcoat_enabled = false
			"glass":
				m.albedo_color = Color(0.02, 0.02, 0.02, 0.94)
				m.roughness = 0.9
			_:
				m.emission_enabled = false
	for l in _headlights:
		l.visible = false
	if _tail_light != null:
		_tail_light.visible = false
	for b in _bar_lights:
		b.visible = false


# ------------------------------------------------------------------ per-frame visuals and audio

func _set_engine(on: bool) -> void:
	if engine_on == on:
		return
	engine_on = on
	if on:
		if _engine_snd == null:
			_engine_snd = Sfx.make_loop(spec["engine_sound"], self, true, "SFX") as AudioStreamPlayer3D
		if _engine_snd != null:
			_engine_snd.play()
		Sfx.play("car_start", global_position, -8.0, 1.0, 60.0)
	elif _engine_snd != null:
		_engine_snd.stop()


func _set_emit(mname: String, energy: float) -> void:
	var m := _mats.get(mname) as BaseMaterial3D
	if m != null:
		m.emission_energy_multiplier = energy


func _process(delta: float) -> void:
	_update_lights(delta)
	_update_audio()
	_update_smoke()
	if _exploded:
		_wreck_t += delta
		if _wreck_t > 45.0 and Game.camera != null and Game.camera.global_position.distance_to(global_position) > 70.0:
			queue_free()
	elif _alive and not _burning:
		_fx_t -= delta
		var h := health / max_health
		if h < 0.45 and _fx_t <= 0.0:
			_fx_t = 2.5
			Fx.smoke_column(self, _hood_local, 4.0, 0.8 if h > 0.2 else 1.1)
			if h < 0.2:
				Fx.fire(self, _hood_local, 2.6, 0.5)


func _update_lights(delta: float) -> void:
	if auto_lights:
		lights_on = _alive and driver != null and Game.night_factor > 0.35
	if _lights_state != lights_on:
		_lights_state = lights_on
		for l in _headlights:
			l.visible = lights_on
		_set_emit("headlight", 5.0 if lights_on else 0.0)
		_set_emit("taillight", 1.2 if lights_on else 0.25)
	var braking := _alive and (brake_in > 0.1 or (throttle_in < -0.1 and forward_speed > 1.5))
	if braking != _braking:
		_braking = braking
		_set_emit("taillight", 5.0 if braking else (1.2 if lights_on else 0.25))
		if _tail_light != null:
			_tail_light.visible = braking
	var reversing := _alive and throttle_in < -0.1 and forward_speed < -0.5
	if reversing != _reversing:
		_reversing = reversing
		_set_emit("reverse", 4.0 if reversing else 0.0)
	if siren_on != _siren_state:
		_siren_state = siren_on
		if siren_on:
			if _siren_snd == null:
				_siren_snd = Sfx.make_loop("siren_loop", self, true, "SFX") as AudioStreamPlayer3D
			if _siren_snd != null:
				_siren_snd.play()
		elif _siren_snd != null:
			_siren_snd.stop()
		if not siren_on:
			_flash_phase = -1
			for b in _bar_lights:
				b.visible = false
			_set_emit("lightbar_red", 0.15)
			_set_emit("lightbar_blue", 0.15)
	if siren_on:
		_flash_t += delta
		var ph := int(_flash_t * 7.0) % 2
		if ph != _flash_phase:
			_flash_phase = ph
			for i in _bar_lights.size():
				_bar_lights[i].visible = i == ph
			_set_emit("lightbar_red", 6.0 if ph == 0 else 0.15)
			_set_emit("lightbar_blue", 6.0 if ph == 1 else 0.15)
	if horn_on != _horn_state:
		_horn_state = horn_on
		if horn_on:
			if _horn_snd == null:
				_horn_snd = Sfx.make_loop("horn", self, true, "SFX") as AudioStreamPlayer3D
			if _horn_snd != null:
				_horn_snd.play()
		elif _horn_snd != null:
			_horn_snd.stop()


func _update_audio() -> void:
	if _engine_snd != null and engine_on:
		_engine_snd.pitch_scale = 0.55 + 1.35 * rpm
		_engine_snd.volume_db = lerpf(-17.0, -5.0, maxf(absf(throttle_in), rpm * 0.55))
	var want_skid := _skid > 0.15 and grounded
	if want_skid and _skid_snd == null:
		_skid_snd = Sfx.make_loop("skid_loop", self, true, "SFX") as AudioStreamPlayer3D
	if _skid_snd != null:
		if want_skid:
			if not _skid_snd.playing:
				_skid_snd.play()
			_skid_snd.volume_db = lerpf(-26.0, -5.0, _skid)
			_skid_snd.pitch_scale = 0.85 + 0.3 * clampf(linear_velocity.length() / 30.0, 0.0, 1.0)
		elif _skid_snd.playing:
			_skid_snd.stop()


func _update_smoke() -> void:
	var want := _skid > 0.35 and grounded
	if want and _smoke_fx == null:
		_build_smoke()
	if _smoke_fx != null:
		_smoke_fx.emitting = want


func _build_smoke() -> void:
	if _smoke_mat == null:
		_smoke_mat = StandardMaterial3D.new()
		_smoke_mat.albedo_texture = Tex.get_tex("smoke")
		_smoke_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_smoke_mat.vertex_color_use_as_albedo = true
		_smoke_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		_smoke_mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
		_smoke_mat.roughness = 1.0
		_smoke_curve = Curve.new()
		_smoke_curve.add_point(Vector2(0.0, 0.35))
		_smoke_curve.add_point(Vector2(1.0, 1.7))
		_smoke_ramp = Gradient.new()
		_smoke_ramp.offsets = PackedFloat32Array([0.0, 0.15, 1.0])
		_smoke_ramp.colors = PackedColorArray([Color(0.9, 0.9, 0.9, 0.0), Color(0.9, 0.9, 0.9, 0.42), Color(0.8, 0.8, 0.8, 0.0)])
	var quad := QuadMesh.new()
	quad.size = Vector2(1.3, 1.3)
	quad.material = _smoke_mat
	_smoke_fx = CPUParticles3D.new()
	_smoke_fx.emitting = false
	_smoke_fx.amount = 20
	_smoke_fx.lifetime = 1.2
	_smoke_fx.local_coords = false
	_smoke_fx.mesh = quad
	_smoke_fx.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	var track := 0.7
	var zr := 1.3
	if wheels.size() >= 4:
		track = absf(wheels[2].position.x)
		zr = wheels[2].position.z
	_smoke_fx.emission_box_extents = Vector3(track, 0.04, 0.12)
	_smoke_fx.direction = Vector3(0.0, 1.0, 0.0)
	_smoke_fx.spread = 35.0
	_smoke_fx.initial_velocity_min = 0.5
	_smoke_fx.initial_velocity_max = 1.5
	_smoke_fx.gravity = Vector3(0.0, 0.9, 0.0)
	_smoke_fx.scale_amount_min = 0.7
	_smoke_fx.scale_amount_max = 1.3
	_smoke_fx.scale_amount_curve = _smoke_curve
	_smoke_fx.color_ramp = _smoke_ramp
	_smoke_fx.position = Vector3(0.0, 0.12 - _oy, zr)
	_smoke_fx.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_smoke_fx)
