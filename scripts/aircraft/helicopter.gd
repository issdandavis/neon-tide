class_name Helicopter
extends "res://scripts/aircraft/craft_base.gd"
## Arcade helicopter: rotor thrust along the body up axis, attitude commands through a critically
## damped PD torque, a collective with an altitude-hold assist, and four skid rays.
##
## Body frame: nose -Z, up +Y, right +X. `pitch_in` +1 pulls the nose up (move_back), -1 pushes it
## down (move_forward, the way you accelerate).

const SPEC_HELI := {
	"id": "helicopter",
	"name": "Mosca 4",
	"kind": "heli",
	"mass": 1400.0,
	"max_thrust": 24050.0,
	"stall_speed": 0.0,
	"max_speed": 70.0,
	"seats": 2,
	"engine_sound": "engine_heli_loop",
	"gear_height": 0.95,
	"size": Vector3(2.6, 1.6, 6.4),
}

const THRUST_WEIGHT := 1.75       ## max rotor thrust / weight
const GROUND_EFFECT_HEIGHT := 6.0
const GROUND_EFFECT_GAIN := 0.25
const TRANS_LIFT_SPEED := 40.0
const TRANS_LIFT_GAIN := 0.12
const ATTITUDE_MAX := 0.4887      ## 28 deg
const ATTITUDE_KP := 16.0
const ATTITUDE_KD := 8.0
const YAW_RATE_MAX := 1.745       ## 100 deg/s
const YAW_GAIN := 6.0
const YAW_HOLD_GAIN := 1.2
const COLLECTIVE_RATE := 0.6
const COLLECTIVE_ASSIST_RATE := 2.2
const HOLD_GAIN := 3.0
const HOLD_ACCEL_MAX := 7.0
const COLLECTIVE_IDLE := 0.5
const DRAG_LINEAR := 26.0
const DRAG_QUAD := 2.0

const SKID_SPRING := 42000.0
const SKID_DAMP := 5200.0
const SKID_TRAVEL := 0.35
const SKID_LAT_MU := 1.1
const SKID_LAT_STIFF := 0.6
const SKID_ROLL_MU := 0.08
const SKID_ROLL_STIFF := 0.8

const GRAVITY := 9.81

const CRASH_IMPACT := 11.0
const CRASH_WALL := 22.0
const WATER_LINE := 0.6
const SAFE_SINK := 4.0
const SAFE_AIRSPEED := 35.0

const IDLE_RPM := 0.15
const SPOOL_UP := 0.8
const SPOOL_DOWN := 1.2

var collective_in := 0.0:
	set(value):
		collective_in = clampf(value, 0.0, 1.0)
		if not _assisting:
			_collective_idle = 0.0

var pitch_in := 0.0
var roll_in := 0.0
var yaw_in := 0.0
var on_ground := false
var airspeed := 0.0
var altitude := 0.0
var auto_collective := true

var _max_thrust := 24050.0
var _size := Vector3(2.6, 1.6, 6.4)
var _gear_height := 0.95
var _inertia := 1.0
var _i_yaw := 1.0
var _skids: Array[Vector3] = []
var _skid_load: Array[float] = []
var _skid_down: Array[bool] = []
var _collective_idle := 99.0
var _assisting := false
var _hold_yaw := 0.0
var _hold_timer := 0.0
var _wet := false
var _rotor_main: Node3D = null
var _rotor_tail: Node3D = null
var _ray := PhysicsRayQueryParameters3D.new()
var _agl_ray := PhysicsRayQueryParameters3D.new()


func _apply_spec() -> void:
	_resolve_spec(SPEC_HELI)
	super._apply_spec()
	mass = _spec_float("mass", 1400.0)
	_size = _spec_vec("size", Vector3(2.6, 1.6, 6.4))
	_gear_height = _spec_float("gear_height", 0.95)
	_max_thrust = _spec_float("max_thrust", mass * GRAVITY * THRUST_WEIGHT)
	_inertia = mass * (_size.x * _size.x + _size.y * _size.y + _size.z * _size.z) / 18.0
	_i_yaw = mass * (_size.x * _size.x + _size.z * _size.z) / 12.0
	if _ready_done:
		_rebuild()


func _after_ready() -> void:
	_rebuild()


func _rebuild() -> void:
	_make_box(_size)
	_make_placeholder(_size, Color(0.36, 0.42, 0.34))
	angular_damp = 0.3
	add_to_group("aircraft")
	_skids = [
		Vector3(-_size.x * 0.38, 0.0, -_size.z * 0.30),
		Vector3(_size.x * 0.38, 0.0, -_size.z * 0.30),
		Vector3(-_size.x * 0.38, 0.0, _size.z * 0.30),
		Vector3(_size.x * 0.38, 0.0, _size.z * 0.30),
	]
	_skid_load.resize(_skids.size())
	_skid_down.resize(_skids.size())
	_ray.collision_mask = collision_mask
	_ray.exclude = [get_rid()]
	_agl_ray.collision_mask = Game.LAYER_WORLD
	_agl_ray.exclude = [get_rid()]
	_rotor_main = _find_part("rotor_main")
	_rotor_tail = _find_part("rotor_tail")


# ---------------------------------------------------------------- input / engine

func _read_input(dt: float) -> void:
	if player_control:
		pitch_in = Input.get_axis(&"move_forward", &"move_back")
		roll_in = Input.get_axis(&"move_left", &"move_right")
		yaw_in = Input.get_axis(&"yaw_left", &"yaw_right")
		var up := Input.get_action_strength(&"throttle_up")
		var down := Input.get_action_strength(&"throttle_down")
		if up > down:
			collective_in = collective_in + COLLECTIVE_RATE * dt * up
		elif down > up:
			collective_in = collective_in - COLLECTIVE_RATE * dt * down
	pitch_in = clampf(pitch_in, -1.0, 1.0)
	roll_in = clampf(roll_in, -1.0, 1.0)
	yaw_in = clampf(yaw_in, -1.0, 1.0)


func _update_engine(dt: float) -> void:
	if engine_on:
		var target := IDLE_RPM + (1.0 - IDLE_RPM) * clampf(collective_in + 0.35, 0.0, 1.0)
		var rate := SPOOL_UP if target > rpm else SPOOL_DOWN
		rpm = move_toward(rpm, target, rate * dt)
	else:
		rpm = move_toward(rpm, 0.0, 1.5 * dt)


func _ground_effect(agl: float) -> float:
	return 1.0 + GROUND_EFFECT_GAIN * (1.0 - clampf(agl / GROUND_EFFECT_HEIGHT, 0.0, 1.0))


func _trans_lift(speed: float) -> float:
	return 1.0 + TRANS_LIFT_GAIN * clampf(speed / TRANS_LIFT_SPEED, 0.0, 1.0)


# ---------------------------------------------------------------- physics

func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _dead:
		return
	var dt := state.step
	_read_input(dt)
	_update_engine(dt)

	var xf := state.transform
	var b := xf.basis
	var up := b.y
	var v := state.linear_velocity
	var speed := v.length()
	airspeed = speed
	altitude = xf.origin.y

	var agl := _ground_height(state, xf.origin, 9.0)
	var ge := _ground_effect(agl)
	var trans := _trans_lift(speed)
	var force := Vector3.ZERO
	var torque := Vector3.ZERO
	var torque_local := Vector3.ZERO

	# ---- collective: altitude hold when nobody is on the lever
	_collective_idle += dt
	if auto_collective and _collective_idle > COLLECTIVE_IDLE and not on_ground:
		var accel := clampf(-v.y * HOLD_GAIN, -HOLD_ACCEL_MAX, HOLD_ACCEL_MAX)
		var eff := _max_thrust * ge * trans
		var need := mass * (GRAVITY + accel)
		var cmd := clampf(need / max(eff, 1.0), 0.0, 1.0)
		_assisting = true
		collective_in = move_toward(collective_in, cmd, COLLECTIVE_ASSIST_RATE * dt)
		_assisting = false

	var thrust := _max_thrust * clampf(collective_in, 0.0, 1.0) * ge * trans
	if not engine_on:
		thrust = 0.0
	force += up * thrust

	# ---- attitude: critically damped PD towards the commanded pitch / roll
	var target := _target_basis(xf, b)
	var err_q := (target * b.transposed()).get_rotation_quaternion()
	if err_q.w < 0.0:
		err_q = Quaternion(-err_q.x, -err_q.y, -err_q.z, -err_q.w)
	var att_err := err_q.get_axis() * err_q.get_angle()
	torque += _inertia * (att_err * ATTITUDE_KP - state.angular_velocity * ATTITUDE_KD)

	# ---- yaw: rate command with heading hold
	var heading := Util.yaw_from_dir(_flat_forward(b))
	var yaw_rate := state.angular_velocity.dot(up)
	var yaw_target := -clampf(yaw_in, -1.0, 1.0) * YAW_RATE_MAX
	if absf(yaw_in) < 0.08:
		_hold_timer += dt
		if _hold_timer > 0.2:
			yaw_target = clampf(wrapf(_hold_yaw - heading, -PI, PI) * YAW_HOLD_GAIN, -0.45, 0.45)
	else:
		_hold_timer = 0.0
		_hold_yaw = heading
	torque_local.y += (yaw_target - yaw_rate) * _i_yaw * YAW_GAIN

	# ---- drag: linear + quadratic (tops out near spec.max_speed)
	if speed > 0.2:
		force += -v * (DRAG_LINEAR + DRAG_QUAD * speed)

	# ---- water
	if xf.origin.y < WATER_LINE:
		if speed < SAFE_AIRSPEED and v.y > -SAFE_SINK:
			if not _wet:
				_wet = true
				_splash_fx(xf.origin)
			var depth := (WATER_LINE - 0.05) - xf.origin.y
			force += Vector3.UP * (mass * GRAVITY * (1.0 + clampf(depth * 2.0, 0.0, 2.5)))
			force -= v * (mass * 2.2)
			torque -= state.angular_velocity * (_inertia * 2.0)
		else:
			_crash_state(state, xf.origin)
			return

	# ---- skids
	on_ground = false
	if not _wet:
		for si in _skids.size():
			var anchor: Vector3 = _skids[si]
			var offset := b * anchor
			var from := xf.origin + offset
			_ray.from = from
			_ray.to = from - up * (_gear_height + SKID_TRAVEL)
			_skid_down[si] = false
			_skid_load[si] = 0.0
			var hit := state.get_space_state().intersect_ray(_ray)
			if hit.is_empty():
				continue
			var point: Vector3 = hit["position"]
			var dist := from.distance_to(point)
			if dist > _gear_height:
				continue
			var n: Vector3 = hit["normal"]
			var comp := _gear_height - dist
			var v_point := v + state.angular_velocity.cross(offset)
			var spring: float = max(SKID_SPRING * comp - SKID_DAMP * v_point.dot(up), 0.0)
			var f := up * spring
			var vt := v_point - n * v_point.dot(n)
			var fwd_t := _flat_forward(b)
			fwd_t = (fwd_t - n * fwd_t.dot(n))
			if fwd_t.length_squared() < 0.01:
				fwd_t = _flat_forward(b)
			fwd_t = fwd_t.normalized()
			var right_t := fwd_t.cross(n).normalized()
			var lat := clampf(-vt.dot(right_t) * SKID_LAT_STIFF, -SKID_LAT_MU, SKID_LAT_MU)
			var along := clampf(-vt.dot(fwd_t) * SKID_ROLL_STIFF, -SKID_ROLL_MU, SKID_ROLL_MU)
			f += (right_t * lat + fwd_t * along) * spring
			force += f
			torque += (point - xf.origin).cross(f)
			on_ground = true
			_skid_down[si] = true
			_skid_load[si] = spring

	state.apply_central_force(force)
	state.apply_torque(b * torque_local + torque)
	_after_step(state, speed, up)


func _after_step(state: PhysicsDirectBodyState3D, speed: float, up: Vector3) -> void:
	if _contact_break(state, speed, CRASH_IMPACT, CRASH_WALL) != "":
		_crash_state(state, state.transform.origin)
		return
	if on_ground and up.dot(Vector3.UP) < -0.35 and speed < 6.0:
		_crash_state(state, state.transform.origin)
		return
	_update_landed(state.step, on_ground or _wet, speed, 1.0)


func _crash_state(state: PhysicsDirectBodyState3D, pos: Vector3) -> void:
	_crash(pos, 12.0, 400.0)
	state.linear_velocity = Vector3.ZERO
	state.angular_velocity = Vector3.ZERO


func _target_basis(xf: Transform3D, b: Basis) -> Basis:
	var pitch := clampf(pitch_in, -1.0, 1.0) * ATTITUDE_MAX
	var roll := -clampf(roll_in, -1.0, 1.0) * ATTITUDE_MAX
	var heading := Util.yaw_from_dir(_flat_forward(b))
	return Basis.from_euler(Vector3(pitch, heading, roll), EULER_ORDER_YXZ)


func _flat_forward(b: Basis) -> Vector3:
	var f := -b.z
	var flat := Vector3(f.x, 0.0, f.z)
	if flat.length_squared() < 0.0001:
		return Vector3.FORWARD
	return flat.normalized()


func _ground_height(state: PhysicsDirectBodyState3D, origin: Vector3, reach: float) -> float:
	_agl_ray.from = origin
	_agl_ray.to = origin - Vector3.UP * (reach + 6.0)
	var hit := state.get_space_state().intersect_ray(_agl_ray)
	if hit.is_empty():
		return reach * 2.0
	var point: Vector3 = hit["position"]
	return origin.y - point.y


# ---------------------------------------------------------------- visuals

func _animate(dt: float) -> void:
	if _rotor_main == null:
		_rotor_main = _find_part("rotor_main")
		_rotor_tail = _find_part("rotor_tail")
		if _rotor_main == null and _rotor_tail == null:
			return
	var spin := dt * (0.25 + rpm) * 42.0
	if _rotor_main != null:
		_rotor_main.rotate_object_local(Vector3(0.0, 1.0, 0.0), spin)
	if _rotor_tail != null:
		_rotor_tail.rotate_object_local(Vector3(1.0, 0.0, 0.0), spin * 1.8)


# ---------------------------------------------------------------- public API

func get_seat_transform(seat: int = 0) -> Transform3D:
	var marker := _find_part("seat_%d" % seat)
	if marker != null:
		return marker.global_transform
	var offset := _seat_offset(seat, _size.x * 0.28, _size.y * 0.15, -_size.z * 0.1)
	return global_transform * Transform3D(Basis(), offset)


func get_exit_position() -> Vector3:
	var marker := _find_part("exit")
	if marker != null:
		return marker.global_position
	return global_transform * Vector3(-_size.x * 0.5 - 1.4, -_gear_height * 0.5, 0.0)


func get_collective() -> float:
	return clampf(collective_in, 0.0, 1.0)


func is_wet() -> bool:
	return _wet


## Skid telemetry: [touching, load (N)] per skid (front left, front right, rear left, rear right).
func get_skid_state() -> Array:
	var out: Array = []
	for i in _skids.size():
		out.append([bool(_skid_down[i]), float(_skid_load[i])])
	return out
