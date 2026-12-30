class_name Boat
extends "res://scripts/aircraft/craft_base.gd"
## Speedboat: five buoyancy points on a small swell, a stern propeller, planing lift and a rudder
## that needs way on. Bow -Z, up +Y, starboard +X.

const SPEC_BOAT := {
	"id": "boat_speed",
	"name": "Tide Runner",
	"kind": "boat",
	"mass": 900.0,
	"max_thrust": 7000.0,
	"seats": 2,
	"engine_sound": "engine_boat_loop",
	"size": Vector3(2.6, 1.6, 7.0),
}

const DRAFT := 0.3                 ## hull sits this deep at rest
const POINT_Y := -0.3
const BUOY_DAMP := 0.85            ## fraction of critical damping per point
const REVERSE_THRUST := 0.35

const TOP_SPEED := 30.0
const DRAG_LIN_PER_KG := 0.28
const PLANE_START := 6.0
const PLANE_END := 22.0
const PLANE_DRAG := 0.45           ## drag left once fully on the plane (fraction removed)
const PLANE_LIFT := 0.55

const KEEL_LIN_PER_KG := 0.9
const KEEL_QUAD := 1.4
const KEEL_MAX_G := 14.0

const RUDDER_RATE := 0.5
const RUDDER_GAIN := 0.8
const VECTOR_GAIN := 5200.0
const SLIP_LIMIT := 0.35
const HULL_DAMP := 6.0
const BANK_MAX := 0.24
const BANK_KP := 22.0
const BANK_KD := 11.0

const GRAVITY := 9.81

const IMPACT_DAMAGE_SPEED := 12.0
const SINK_DEPTH := -4.0

const IDLE_RPM := 0.1
const SPOOL_RATE := 1.4

var throttle_in := 0.0
var steer_in := 0.0

var _max_thrust := 7000.0
var _size := Vector3(2.6, 1.6, 7.0)
var _points: Array[Vector3] = []
var _buoy_k := 5886.0
var _buoy_c := 1800.0
var _drag_lin := 250.0
var _drag_quad := 400.0
var _keel_lin := 810.0
var _keel_quad := 1260.0
var _keel_max := 19800.0
var _i_roll := 1.0
var _i_pitch := 1.0
var _i_yaw := 1.0
var _buoyancy := true
var _sinking := false
var _sunk := false
var _prop: Node3D = null
var _impact_cool := 0.0


func _apply_spec() -> void:
	_resolve_spec(SPEC_BOAT)
	super._apply_spec()
	mass = _spec_float("mass", 900.0)
	_size = _spec_vec("size", Vector3(2.6, 1.6, 7.0))
	_max_thrust = _spec_float("max_thrust", 7000.0)
	_buoy_k = (mass * GRAVITY) / (5.0 * DRAFT)
	_buoy_c = 2.0 * sqrt(_buoy_k * mass / 5.0) * BUOY_DAMP
	_drag_lin = mass * DRAG_LIN_PER_KG
	_drag_quad = (_max_thrust / (1.0 - PLANE_DRAG) - _drag_lin * TOP_SPEED) / (TOP_SPEED * TOP_SPEED)
	_keel_lin = mass * KEEL_LIN_PER_KG
	_keel_quad = mass * KEEL_QUAD
	_keel_max = mass * KEEL_MAX_G
	_i_roll = mass * (_size.y * _size.y + _size.x * _size.x) / 12.0
	_i_pitch = mass * (_size.z * _size.z + _size.y * _size.y) / 12.0
	_i_yaw = mass * (_size.x * _size.x + _size.z * _size.z) / 12.0
	if _ready_done:
		_rebuild()


func _after_ready() -> void:
	_rebuild()


func _rebuild() -> void:
	_make_box(_size)
	_make_placeholder(_size, Color(0.85, 0.86, 0.9))
	angular_damp = 0.15
	linear_damp = 0.05
	add_to_group("boats")
	_points = [
		Vector3(0.0, POINT_Y, -_size.z * 0.42),
		Vector3(0.0, POINT_Y, _size.z * 0.42),
		Vector3(-_size.x * 0.36, POINT_Y, _size.z * 0.08),
		Vector3(_size.x * 0.36, POINT_Y, _size.z * 0.08),
		Vector3(0.0, POINT_Y, 0.0),
	]
	_prop = _find_part("propeller")


# ---------------------------------------------------------------- input / engine

func _update_controls(dt: float) -> void:
	if player_control:
		throttle_in = Input.get_axis(&"move_back", &"move_forward")
		steer_in = Input.get_axis(&"move_left", &"move_right")
	throttle_in = clampf(throttle_in, -1.0, 1.0)
	steer_in = clampf(steer_in, -1.0, 1.0)
	if engine_on:
		var target := IDLE_RPM + (1.0 - IDLE_RPM) * absf(throttle_in)
		rpm = move_toward(rpm, target, SPOOL_RATE * dt)
	else:
		rpm = move_toward(rpm, 0.0, 2.0 * dt)


# ---------------------------------------------------------------- physics

func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _sunk:
		return
	var dt := state.step
	_update_controls(dt)

	var xf := state.transform
	var b := xf.basis
	var up := b.y
	var fwd := -b.z
	var right := b.x
	var v := state.linear_velocity
	var speed := v.length()
	var force := Vector3.ZERO
	var torque := Vector3.ZERO
	var torque_local := Vector3.ZERO

	if _sinking:
		force -= v * (mass * 1.2)
		force += Vector3.DOWN * (mass * GRAVITY * 0.25)
		state.apply_central_force(force)
		state.apply_torque(torque)
		if xf.origin.y < SINK_DEPTH:
			_sunk = true
			_freeze_body()
		return

	var fwd_speed := v.dot(fwd)
	var lat_speed := v.dot(right)

	# ---- buoyancy on the swell
	if _buoyancy:
		for p in _points.size():
			var local: Vector3 = _points[p]
			var offset := b * local
			var point := xf.origin + offset
			var surface := water_height(point.x, point.z, _time)
			var depth := surface - point.y
			if depth <= 0.0:
				continue
			var v_point := v + state.angular_velocity.cross(offset)
			var push: float = max(_buoy_k * depth - _buoy_c * v_point.y, 0.0)
			var f := Vector3.UP * push
			force += f
			torque += offset.cross(f)

	# ---- planing: the bow climbs out and the hull drag drops away
	var planing := clampf((speed - PLANE_START) / (PLANE_END - PLANE_START), 0.0, 1.0)
	if planing > 0.0:
		force += Vector3.UP * (planing * PLANE_LIFT * mass * GRAVITY)
		torque += (b * Vector3(0.0, -0.2, -_size.z * 0.18)).cross(Vector3.UP * (planing * PLANE_LIFT * mass * GRAVITY))

	# ---- propeller thrust at the stern
	var drive := 0.0
	if engine_on:
		drive = throttle_in if throttle_in > 0.0 else throttle_in * REVERSE_THRUST
	if absf(drive) > 0.001:
		var stern := b * Vector3(0.0, -0.15, _size.z * 0.28)
		var push := fwd * (_max_thrust * drive)
		force += push
		torque += stern.cross(push)

	# ---- hull resistance
	var drag_scale := 1.0 - PLANE_DRAG * planing
	var forward_drag := -fwd_speed * (_drag_lin + _drag_quad * absf(fwd_speed)) * drag_scale
	force += fwd * forward_drag
	var lateral := -lat_speed * (_keel_lin + _keel_quad * absf(lat_speed))
	lateral = clampf(lateral, -_keel_max, _keel_max)
	force += right * lateral

	# ---- rudder: needs way on, with thrust vectoring at walking pace
	var steer := clampf(steer_in, -1.0, 1.0)
	var yaw_rate := state.angular_velocity.dot(up)
	var way := clampf(absf(fwd_speed) / 12.0, 0.0, 1.4)
	var slip := atan2(lat_speed, max(absf(fwd_speed), 2.0))
	var carve := clampf(1.0 - (absf(slip) - SLIP_LIMIT) * 2.0, 0.0, 1.0)
	var yaw_target := -steer * way * RUDDER_RATE * carve
	torque_local.y += (yaw_target - yaw_rate) * _i_yaw * RUDDER_GAIN
	var slow := 1.0 - clampf(absf(fwd_speed) / 6.0, 0.0, 1.0)
	if slow > 0.0 and absf(steer) > 0.01:
		torque_local.y -= steer * VECTOR_GAIN * slow * (0.35 + absf(throttle_in))

	# ---- hull damping on the roll and pitch axes (the keel is under the waterline)
	torque -= fwd * (state.angular_velocity.dot(fwd) * _i_roll * HULL_DAMP)
	torque -= right * (state.angular_velocity.dot(right) * _i_pitch * HULL_DAMP)

	# ---- banking into the turn
	var roll_now := -atan2(right.dot(Vector3.UP), up.dot(Vector3.UP))
	var roll_rate := state.angular_velocity.dot(fwd)
	var bank_target := steer * BANK_MAX * way
	torque += fwd * ((bank_target - roll_now) * _i_roll * BANK_KP - roll_rate * _i_roll * BANK_KD)

	state.apply_central_force(force)
	state.apply_torque(b * torque_local + torque)
	_after_step(state)


func _after_step(state: PhysicsDirectBodyState3D) -> void:
	_impact_cool = max(_impact_cool - state.step, 0.0)
	var count := state.get_contact_count()
	for i in count:
		if _impact_cool > 0.0:
			break
		var n := state.get_contact_local_normal(i)
		var rel := state.get_contact_local_velocity_at_position(i) - state.get_contact_collider_velocity_at_position(i)
		var normal_speed := absf(rel.dot(n))
		if normal_speed > IMPACT_DAMAGE_SPEED:
			_impact_cool = 0.5
			apply_damage((normal_speed - IMPACT_DAMAGE_SPEED) * 8.0, null, state.transform.origin, n, "crash")
			_splash_fx(state.transform.origin)


## Health zero: the boat breaks up, loses buoyancy and goes down with the propeller stopped.
func _destroy() -> void:
	_break_up(global_position, 14.0, 400.0)


func _destroyed_hook() -> void:
	_buoyancy = false
	_sinking = true
	_prop = null


# ---------------------------------------------------------------- visuals

func _animate(dt: float) -> void:
	if _prop == null:
		_prop = _find_part("propeller")
		if _prop == null:
			return
	_prop.rotate_object_local(Vector3(0.0, 0.0, 1.0), dt * rpm * 45.0)


# ---------------------------------------------------------------- public API

func get_seat_transform(seat: int = 0) -> Transform3D:
	var marker := _find_part("seat_%d" % seat)
	if marker != null:
		return marker.global_transform
	var offset := _seat_offset(seat, _size.x * 0.22, _size.y * 0.02, _size.z * 0.06)
	return global_transform * Transform3D(Basis(), offset)


func get_exit_position() -> Vector3:
	var marker := _find_part("exit")
	if marker != null:
		return marker.global_position
	return global_transform * Vector3(-_size.x * 0.5 - 1.2, -0.4, 0.0)


func get_speed() -> float:
	return linear_velocity.length()


func is_sinking() -> bool:
	return _sinking
