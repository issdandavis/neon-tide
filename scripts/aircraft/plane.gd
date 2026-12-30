class_name PlaneCraft
extends "res://scripts/aircraft/craft_base.gd"
## Fixed-wing aircraft, propeller or jet, chosen through `spec`.
##
## Body frame: nose -Z, up +Y, right +X. The spec's `Plane` class name is taken by the built-in
## Plane math type, so this script registers as PlaneCraft (path and API unchanged).
##
## Aerodynamics run in the body frame: lift follows an angle-of-attack curve with a soft stall past
## ~16 deg, drag is parasitic + induced, a tail side force damps sideslip and weathervanes the nose
## into the airflow, and the control torques scale with dynamic pressure so the aircraft is mushy
## near the stall and crisp at speed. Three ray-cast wheels carry a spring-damper suspension.

const SPEC_PROP := {
	"id": "plane_prop",
	"name": "Duster 250",
	"kind": "prop",
	"mass": 1300.0,
	"max_thrust": 9500.0,
	"stall_speed": 26.0,
	"max_speed": 95.0,
	"seats": 2,
	"engine_sound": "engine_plane_loop",
	"gear_height": 1.55,
	"size": Vector3(11.0, 2.6, 8.6),
}
const SPEC_JET := {
	"id": "plane_jet",
	"name": "Vector X",
	"kind": "jet",
	"mass": 5200.0,
	"max_thrust": 42000.0,
	"stall_speed": 34.0,
	"max_speed": 210.0,
	"seats": 2,
	"engine_sound": "engine_jet_loop",
	"gear_height": 2.05,
	"size": Vector3(13.0, 3.6, 17.0),
}

# --- aerodynamics
const CL_MAX := 1.35            ## lift coefficient at the stall
const CL_ZERO := 0.25           ## cambered wing: level flight at ~60 m/s
const AOA_STALL := 0.2793       ## 16 deg
const AOA_POST := 0.2445        ## 14 deg of soft drop past the stall
const INDUCED_K := 0.075        ## 1 / (pi * AR * e)
const THRUST_AT_VMAX := 0.42    ## thrust left at max_speed (prop efficiency falloff)
const Q_REF_SPEED := 45.0       ## dynamic pressure reference for the control authority
const SIDE_AREA_RATIO := 0.22

# --- control response
const PITCH_TAU := 0.30
const ROLL_TAU := 0.22
const YAW_TAU := 0.35
const PITCH_RATE := 0.95
const ROLL_RATE := 3.0
const YAW_RATE := 0.7
const WEATHER_VANE := 1.8
const AUTO_RUDDER := 0.35
const BANK_LIMIT := 1.31        ## 75 deg
const BANK_HELP := 1.6

# --- landing gear
const GEAR_SPRING := 55000.0
const GEAR_DAMP := 7000.0
const GEAR_BUMP := 260000.0
const GEAR_TRAVEL := 0.42
const LAT_STIFF := 0.55
const LAT_MU := 1.25
const ROLL_STIFF := 0.6
const ROLL_MU := 0.06
const BRAKE_MU := 0.9
const STEER_GAIN := 0.55
const TAXI_YAW := 2200.0
const GROUND_EXTRA_DRAG := 1.6

# --- engine
const IDLE_RPM := 0.12
const SPOOL_UP := 0.9
const SPOOL_DOWN := 1.3
const THROTTLE_RAMP := 0.5

const GRAVITY := 9.81
const RHO_AIR := 1.225

const CRASH_IMPACT := 14.0
const CRASH_WALL := 25.0
const WATER_LINE := 0.6
const SAFE_SINK := 4.0
const SAFE_AIRSPEED := 40.0

var throttle := 0.0
var pitch_in := 0.0
var roll_in := 0.0
var yaw_in := 0.0
var brake_in := 0.0
var on_ground := false
var airspeed := 0.0
var altitude := 0.0

var _throttle_cmd := 0.0
var _max_thrust := 9500.0
var _vmax := 95.0
var _stall_speed := 26.0
var _lift_area := 22.0
var _drag_area := 0.75
var _side_area := 5.0
var _size := Vector3(11.0, 2.6, 8.6)
var _gear_height := 1.55
var _i_roll := 1.0
var _i_pitch := 1.0
var _i_yaw := 1.0
var _wheels: Array[Vector3] = []
var _wheel_comp: Array[float] = []
var _wheel_load: Array[float] = []
var _wheel_down: Array[bool] = []
var _wet := false
var _prop: Node3D = null
var _ray := PhysicsRayQueryParameters3D.new()


func _apply_spec() -> void:
	var kind := _spec_string("kind", "prop")
	var defaults: Dictionary = SPEC_JET if kind == "jet" else SPEC_PROP
	_resolve_spec(defaults)
	super._apply_spec()
	mass = _spec_float("mass", 1300.0)
	_max_thrust = _spec_float("max_thrust", 9500.0)
	_stall_speed = max(_spec_float("stall_speed", 26.0), 1.0)
	_vmax = max(_spec_float("max_speed", 95.0), 10.0)
	_size = _spec_vec("size", Vector3(11.0, 2.6, 8.6))
	_gear_height = _spec_float("gear_height", 1.55)
	_lift_area = (2.0 * mass * GRAVITY) / (RHO_AIR * _stall_speed * _stall_speed * CL_MAX)
	_drag_area = (_max_thrust * THRUST_AT_VMAX) / (0.5 * RHO_AIR * _vmax * _vmax)
	_side_area = _lift_area * SIDE_AREA_RATIO
	_i_roll = mass * (_size.y * _size.y + _size.z * _size.z) / 12.0
	_i_pitch = mass * (_size.x * _size.x + _size.y * _size.y) / 12.0
	_i_yaw = mass * (_size.x * _size.x + _size.z * _size.z) / 12.0
	if _ready_done:
		_rebuild()


func _after_ready() -> void:
	_rebuild()


func _rebuild() -> void:
	_make_box(_size)
	_make_placeholder(_size, Color(0.62, 0.66, 0.72))
	angular_damp = 0.4
	add_to_group("aircraft")
	_wheels = [
		Vector3(0.0, 0.0, -_size.z * 0.36),
		Vector3(-_size.x * 0.22, 0.0, _size.z * 0.14),
		Vector3(_size.x * 0.22, 0.0, _size.z * 0.14),
	]
	_wheel_comp.resize(_wheels.size())
	_wheel_load.resize(_wheels.size())
	_wheel_down.resize(_wheels.size())
	_ray.collision_mask = collision_mask
	_ray.exclude = [get_rid()]
	_prop = _find_part("propeller")


# ---------------------------------------------------------------- input / engine

func _read_input(dt: float) -> void:
	if player_control:
		pitch_in = Input.get_axis(&"move_forward", &"move_back")
		roll_in = Input.get_axis(&"move_left", &"move_right")
		yaw_in = Input.get_axis(&"yaw_left", &"yaw_right")
		brake_in = Input.get_action_strength(&"handbrake")
		var up := Input.get_action_strength(&"throttle_up")
		var down := Input.get_action_strength(&"throttle_down")
		_throttle_cmd = clampf(_throttle_cmd + (up - down) * 0.8 * dt, 0.0, 1.0)
		throttle = move_toward(throttle, _throttle_cmd, THROTTLE_RAMP * dt)
	pitch_in = clampf(pitch_in, -1.0, 1.0)
	roll_in = clampf(roll_in, -1.0, 1.0)
	yaw_in = clampf(yaw_in, -1.0, 1.0)
	brake_in = clampf(brake_in, 0.0, 1.0)
	throttle = clampf(throttle, 0.0, 1.0)


func _update_engine(dt: float) -> void:
	if engine_on:
		var target := IDLE_RPM + (1.0 - IDLE_RPM) * throttle
		var rate := SPOOL_UP if target > rpm else SPOOL_DOWN
		rpm = move_toward(rpm, target, rate * dt)
	else:
		rpm = move_toward(rpm, 0.0, 1.5 * dt)


func _power() -> float:
	if not engine_on:
		return 0.0
	return clampf((rpm - IDLE_RPM) / (1.0 - IDLE_RPM), 0.0, 1.0)


func _thrust_curve(speed: float) -> float:
	var t := clampf(speed / _vmax, 0.0, 1.0)
	return lerpf(1.0, THRUST_AT_VMAX, t * t)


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
	var fwd := -b.z
	var right := b.x
	var v := state.linear_velocity
	var speed := v.length()
	var v_loc := b.transposed() * v
	airspeed = speed
	altitude = xf.origin.y

	var force := Vector3.ZERO
	var torque := Vector3.ZERO
	var torque_local := Vector3.ZERO
	var q := 0.5 * RHO_AIR * speed * speed
	var q_ref := 0.5 * RHO_AIR * Q_REF_SPEED * Q_REF_SPEED
	var qp := clampf(q / q_ref, 0.02, 6.0)
	var vd := up
	if speed > 0.5:
		vd = v / speed

	# ---- lift
	var alpha := 0.0
	var lift_dir := up
	var cl := 0.0
	if speed > 1.0:
		alpha = atan2(-v_loc.y, -v_loc.z)
		var perp := up - vd * up.dot(vd)
		if perp.length_squared() > 1e-4:
			lift_dir = perp.normalized()
		else:
			lift_dir = Vector3.ZERO
		cl = _lift_coef(alpha)
	force += lift_dir * (q * _lift_area * cl)

	# ---- drag
	var cd := _drag_area + _lift_area * INDUCED_K * cl * cl
	if on_ground:
		cd += GROUND_EXTRA_DRAG
	if speed > 0.5:
		force += -vd * (q * cd)

	# ---- sideslip: tail force + weathervane
	if speed > 2.0:
		var beta := v_loc.x / speed
		var side := -right * (q * _side_area * clampf(beta * 3.0, -1.2, 1.2))
		force += side
		torque += (b * Vector3(0.0, _size.y * 0.3, _size.z * 0.45)).cross(side)
		torque_local.y -= beta * _i_yaw * WEATHER_VANE * qp

	# ---- thrust
	if _power() > 0.0:
		force += fwd * (_max_thrust * _power() * _thrust_curve(speed))

	# ---- controls
	var pitch_cmd := clampf(pitch_in, -1.0, 1.0)
	var roll_cmd := clampf(roll_in, -1.0, 1.0)
	var yaw_cmd := clampf(yaw_in, -1.0, 1.0)
	if player_control:
		yaw_cmd = clampf(yaw_cmd + roll_cmd * AUTO_RUDDER, -1.0, 1.0)
		var bank := -atan2(right.dot(Vector3.UP), up.dot(Vector3.UP))
		var upright := up.dot(Vector3.UP) > -0.05
		if absf(roll_cmd) < 0.08 and upright:
			roll_cmd = clampf(-bank * BANK_HELP, -0.35, 0.35)
		elif upright:
			var over := absf(bank) - BANK_LIMIT
			if over > 0.0:
				roll_cmd = clampf(roll_cmd - signf(bank) * min(over * 3.0, 0.6), -1.0, 1.0)
	var ang_loc := b.transposed() * state.angular_velocity
	torque_local.x += (pitch_cmd * PITCH_RATE - ang_loc.x) * (_i_pitch / PITCH_TAU) * qp
	torque_local.y += (-yaw_cmd * YAW_RATE - ang_loc.y) * (_i_yaw / YAW_TAU) * qp
	torque_local.z += (-roll_cmd * ROLL_RATE - ang_loc.z) * (_i_roll / ROLL_TAU) * qp

	# ---- landing gear
	on_ground = false
	var steer := clampf(yaw_in, -1.0, 1.0)
	if not _wet:
		for wi in _wheels.size():
			var anchor: Vector3 = _wheels[wi]
			var offset := b * anchor
			var from := xf.origin + offset
			_ray.from = from
			_ray.to = from - up * (_gear_height + GEAR_TRAVEL)
			_wheel_down[wi] = false
			_wheel_comp[wi] = 0.0
			_wheel_load[wi] = 0.0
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
			var spring := GEAR_SPRING * comp - GEAR_DAMP * v_point.dot(up)
			if comp > GEAR_TRAVEL:
				spring += (comp - GEAR_TRAVEL) * GEAR_BUMP
			spring = max(spring, 0.0)
			var load := spring
			var f := up * spring
			var vt := v_point - n * v_point.dot(n)
			var fwd_t := fwd - n * fwd.dot(n)
			if fwd_t.length_squared() < 0.01:
				fwd_t = fwd
			fwd_t = fwd_t.normalized()
			var right_t := fwd_t.cross(n).normalized()
			var v_f := vt.dot(fwd_t)
			var v_l := vt.dot(right_t)
			var lat := clampf(-v_l * LAT_STIFF, -LAT_MU, LAT_MU)
			if wi == 0 and absf(steer) > 0.01:
				lat += clampf(-steer * v_f * STEER_GAIN, -LAT_MU, LAT_MU)
			var along := clampf(-v_f * ROLL_STIFF, -ROLL_MU, ROLL_MU)
			if brake_in > 0.0:
				along += -signf(v_f) * min(absf(v_f) * 2.0, 1.0) * BRAKE_MU * brake_in
			f += right_t * (lat * load) + fwd_t * (along * load)
			force += f
			torque += (point - xf.origin).cross(f)
			on_ground = true
			_wheel_down[wi] = true
			_wheel_comp[wi] = comp
			_wheel_load[wi] = load
		if on_ground and absf(steer) > 0.01:
			# nose-wheel steering also nudges the nose directly at taxi speed
			torque_local.y -= steer * TAXI_YAW * (1.0 - Util.sstep(3.0, 26.0, speed))

	# ---- water: ditching at low sink, crash otherwise
	if xf.origin.y < WATER_LINE:
		if speed < SAFE_AIRSPEED and state.linear_velocity.y > -SAFE_SINK:
			if not _wet:
				_wet = true
				on_ground = false
				_splash_fx(xf.origin)
			var depth := (WATER_LINE - 0.05) - xf.origin.y
			force += Vector3.UP * (mass * GRAVITY * (1.0 + clampf(depth * 2.0, 0.0, 2.5)))
			force -= state.linear_velocity * (mass * 2.2)
			torque -= state.angular_velocity * (_i_pitch * 2.0)
		else:
			_crash_state(state, xf.origin)
			return

	state.apply_central_force(force)
	state.apply_torque(b * torque_local + torque)
	_after_step(state, speed, up)


func _after_step(state: PhysicsDirectBodyState3D, speed: float, up: Vector3) -> void:
	var break_reason := _contact_break(state, speed, CRASH_IMPACT, CRASH_WALL)
	if break_reason != "":
		_crash_state(state, state.transform.origin)
		return
	if on_ground and up.dot(Vector3.UP) < -0.35 and speed < 8.0:
		_crash_state(state, state.transform.origin)
		return
	_update_landed(state.step, on_ground or _wet, speed, 2.0)


func _crash_state(state: PhysicsDirectBodyState3D, pos: Vector3) -> void:
	_crash(pos, 10.0, 400.0)
	state.linear_velocity = Vector3.ZERO
	state.angular_velocity = Vector3.ZERO


func _lift_coef(alpha: float) -> float:
	var a := absf(alpha)
	var s := signf(alpha)
	if a <= AOA_STALL:
		return s * (CL_ZERO + (CL_MAX - CL_ZERO) * (a / AOA_STALL))
	var over := a - AOA_STALL
	var t := clampf(over / AOA_POST, 0.0, 1.0)
	var soft := CL_MAX * lerpf(1.0, 0.5, t * (2.0 - t))
	if over > AOA_POST:
		soft *= clampf(1.0 - (over - AOA_POST) / (PI * 0.5), 0.0, 1.0)
	return s * soft


# ---------------------------------------------------------------- visuals

func _animate(dt: float) -> void:
	if _prop == null:
		_prop = _find_part("propeller")
		if _prop == null:
			return
	_prop.rotate_object_local(Vector3(0.0, 0.0, 1.0), dt * rpm * 55.0)


# ---------------------------------------------------------------- public API

func get_seat_transform(seat: int = 0) -> Transform3D:
	var marker := _find_part("seat_%d" % seat)
	if marker != null:
		return marker.global_transform
	var offset := _seat_offset(seat, _size.x * 0.09, _size.y * 0.1, -_size.z * 0.04)
	return global_transform * Transform3D(Basis(), offset)


func get_exit_position() -> Vector3:
	var marker := _find_part("exit")
	if marker != null:
		return marker.global_position
	return global_transform * Vector3(-_size.x * 0.5 - 1.6, -_gear_height * 0.9, 0.0)


func get_speed() -> float:
	return linear_velocity.length()


func is_wet() -> bool:
	return _wet


## Landing gear telemetry: [touching, compression (m), load (N)] per wheel (nose, left, right).
func get_wheel_state() -> Array:
	var out: Array = []
	for i in _wheels.size():
		out.append([bool(_wheel_down[i]), float(_wheel_comp[i]), float(_wheel_load[i])])
	return out
