class_name CharAnim
extends Node
## Procedural animation for the 19-bone human rig (assets/models/characters/human_*.glb).
##
## Nothing is keyframed. Every frame a pose is computed from the state the owner writes (speed,
## stance, aim, weapon, gesture ...), blended, solved (two-bone IK for legs and arms) and written
## to the Skeleton3D. A pose stores, per bone, a "relative delta": a rotation in model axes
## (X right, Y up, -Z forward) applied on top of the T-pose, relative to the parent's posed frame.
##   Qx(+a) swings a hanging limb forward and leans the spine back; Qy(+a) turns left;
##   Qz(+a) lifts the right arm and lowers the left one.

enum Stance { STAND, SEAT, SWIM }

const N := 19
const HIPS := 0
const SPINE := 1
const CHEST := 2
const NECK := 3
const HEAD := 4
const SH_R := 5
const UA_R := 6
const FA_R := 7
const HA_R := 8
const SH_L := 9
const UA_L := 10
const FA_L := 11
const HA_L := 12
const TH_R := 13
const SN_R := 14
const FT_R := 15
const TH_L := 16
const SN_L := 17
const FT_L := 18

const NAMES: Array[String] = [
	"hips", "spine", "chest", "neck", "head",
	"shoulder_r", "upper_arm_r", "forearm_r", "hand_r",
	"shoulder_l", "upper_arm_l", "forearm_l", "hand_l",
	"thigh_r", "shin_r", "foot_r", "thigh_l", "shin_l", "foot_l",
]
const PARENT: Array[int] = [-1, 0, 1, 2, 3, 2, 5, 6, 7, 2, 9, 10, 11, 0, 13, 14, 0, 16, 17]

## Hand bone axes: local +Y runs along the hand (wrist to knuckles), local +Z is the back of the
## hand (the palm faces -Z) and local X is the width of the hand. `hand_basis` builds the bone
## orientation of a hand whose fingers point along `f` and whose palm faces `palm`.
## Where the middle of the curled fingers (the middle of a gripped handle) sits, in hand axes.
const HOOK := Vector3(0.0, 0.092, -0.038)
## Right hand on a pistol grip, in the axes of the weapon (-Z muzzle, +Y up, +X right).
const F_GRIP := Vector3(0.0, -0.18, -0.98)
const P_GRIP := Vector3(-1.0, 0.0, 0.0)
## Weapon axes when it is simply carried in the hanging right hand (grip in the curled fingers).
const CARRY := Basis(Vector3(0, 0, 1), Vector3(-1, 0, 0), Vector3(0, -1, 0))

## Weapon sockets relative to the point between the shoulders, in the aim frame (aim) and in the
## body frame (ready). `left` is the support hand's handle centre relative to the grip, `lf` the
## direction its fingers point and `lp` the way its palm faces (weapon axes).
const GRIPS := {
	"pistol": {"grip": Vector3(0.03, -0.07, -0.50), "ready": Vector3(0.10, -0.30, -0.30), "left": Vector3(-0.012, -0.012, 0.012), "lf": Vector3(0.2, 0.15, -0.97), "lp": Vector3(1.0, 0.0, 0.0), "two": true},
	"smg": {"grip": Vector3(0.10, -0.11, -0.36), "ready": Vector3(0.10, -0.28, -0.26), "left": Vector3(0.0, -0.02, -0.205), "lf": Vector3(0.15, 0.2, -0.97), "lp": Vector3(1.0, 0.0, 0.0), "two": true},
	"rifle": {"grip": Vector3(0.13, -0.10, -0.30), "ready": Vector3(0.10, -0.28, -0.24), "left": Vector3(0.0, 0.072, -0.33), "lf": Vector3(0.8, 0.1, -0.6), "lp": Vector3(-0.2, 1.0, 0.0), "two": true},
	"shotgun": {"grip": Vector3(0.13, -0.13, -0.28), "ready": Vector3(0.10, -0.30, -0.24), "left": Vector3(0.0, 0.035, -0.35), "lf": Vector3(0.8, 0.1, -0.6), "lp": Vector3(-0.2, 1.0, 0.0), "two": true},
	"rpg": {"grip": Vector3(0.17, 0.02, -0.20), "ready": Vector3(0.17, -0.12, -0.16), "left": Vector3(0.0, -0.01, -0.28), "lf": Vector3(0.15, 0.2, -0.97), "lp": Vector3(1.0, 0.0, 0.0), "two": true},
}


class Pose:
	var r: Array[Quaternion] = []
	var hip := Vector3.ZERO
	var foot: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]            # ankle targets (right, left), skeleton space
	var foot_d: Array[Quaternion] = [Quaternion.IDENTITY, Quaternion.IDENTITY]   # foot rotation, model space
	var knee: Array[Vector3] = [Vector3.FORWARD, Vector3.FORWARD]

	func _init() -> void:
		for i in 19:
			r.append(Quaternion.IDENTITY)

	func clear() -> void:
		for i in 19:
			r[i] = Quaternion.IDENTITY
		hip = Vector3.ZERO
		for s in 2:
			foot[s] = Vector3.ZERO
			foot_d[s] = Quaternion.IDENTITY
			knee[s] = Vector3.FORWARD

	func blend(b: Pose, w: float) -> void:
		if w <= 0.0:
			return
		if w >= 1.0:
			for i in 19:
				r[i] = b.r[i]
			hip = b.hip
			for s in 2:
				foot[s] = b.foot[s]
				foot_d[s] = b.foot_d[s]
				knee[s] = b.knee[s]
			return
		for i in 19:
			if r[i] != b.r[i]:
				r[i] = r[i].slerp(b.r[i], w)
		hip = hip.lerp(b.hip, w)
		for s in 2:
			foot[s] = foot[s].lerp(b.foot[s], w)
			foot_d[s] = foot_d[s].slerp(b.foot_d[s], w)
			knee[s] = knee[s].lerp(b.knee[s], w)


# ------------------------------------------------------------------ state written by the owner
var speed := 0.0                      ## horizontal speed in m/s
var move_local := Vector3.FORWARD     ## unit movement direction in skeleton space
var vy := 0.0
var on_floor := true
var stance := Stance.STAND
var aiming := false
var aim_local := Vector3.FORWARD      ## unit aim direction in skeleton space
var weapon_kind := "none"             ## none, fists, pistol, smg, rifle, shotgun, rpg
var weapon_node: Node3D               ## positioned by the animator (child of the skeleton)
var prop_node: Node3D                 ## a held prop posed by the "music" and "fish" gestures (child of the skeleton)
var recoil := 0.0
var reload := 0.0                     ## 0 = not reloading, else progress 0..1
var melee := 0.0                      ## 0 = idle, else punch progress 0..1
var steer := 0.0                      ## -1..1, turns the hands on the wheel
var wheel := Vector3(0.0, 0.30, -0.44)   ## wheel centre relative to the hips joint (skeleton axes)
var seat_legs := Vector2(0.32, 0.62)  ## ankle drop and reach for the seated pose
var seat_recline := 0.22
var seat_hands := true
var flinch := 0.0
var flinch_dir := Vector3.FORWARD     ## direction the blow travels, skeleton space
var look_yaw := 0.0
var look_pitch := 0.0
var gesture := ""
var down := 0.0                       ## 0 standing .. 1 lying on the ground
var down_dir := Vector3.BACK          ## direction the body falls towards, skeleton space
var down_twist := 0.0
var land := 0.0
var variation := 0.0

# ------------------------------------------------------------------ internals
var _skel: Skeleton3D
var _idx := PackedInt32Array()
var _rest: Array[Transform3D] = []
var _mq: Array[Quaternion] = []
var _mqi: Array[Quaternion] = []
var _rest_dir: Array[Vector3] = []
var _q: Array[Quaternion] = []
var _d: Array[Quaternion] = []
var _pos: Array[Vector3] = []
var _pa := Pose.new()
var _pb := Pose.new()
var _hip_off := Vector3.ZERO
var _leg_pos: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var _leg_foot: Array[Quaternion] = [Quaternion.IDENTITY, Quaternion.IDENTITY]
var _leg_pole: Array[Vector3] = [Vector3.FORWARD, Vector3.FORWARD]
var _arm_tgt: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var _arm_hand: Array[Quaternion] = [Quaternion.IDENTITY, Quaternion.IDENTITY]
var _arm_pole: Array[Vector3] = [Vector3.DOWN, Vector3.DOWN]
var _arm_w: Array[float] = [0.0, 0.0]
var _socket := Transform3D.IDENTITY
var _len_ua := 0.28
var _len_fa := 0.25
var _leg_ua := 0.43
var _leg_fa := 0.415
var _hip_y := 0.95
var _hip_x := 0.09
var _ankle_y := 0.085
var _foot_fwd := 0.12
var _foot_drop := 0.065
var _k := 1.0
var _move := Vector3.FORWARD
var _t := 0.0
var _phase := 0.0
var _swim_phase := 0.0
var _w_air := 0.0
var _w_seat := 0.0
var _w_swim := 0.0
var _w_aim := 0.0
var _w_armed := 0.0
var _w_melee := 0.0
var _w_gesture := 0.0
var _gesture := ""


static func _qx(a: float) -> Quaternion:
	return Quaternion(Vector3.RIGHT, a)


static func _qy(a: float) -> Quaternion:
	return Quaternion(Vector3.UP, a)


static func _qz(a: float) -> Quaternion:
	return Quaternion(Vector3.BACK, a)


func setup(skeleton: Skeleton3D) -> void:
	_skel = skeleton
	for i in N:
		var b := _skel.find_bone(NAMES[i])
		assert(b >= 0, "character rig is missing bone " + NAMES[i])
		_idx.append(b)
		var rest := _skel.get_bone_global_rest(b)
		_rest.append(rest)
		var q := rest.basis.orthonormalized().get_rotation_quaternion()
		_mq.append(q)
		_mqi.append(q.inverse())
		_rest_dir.append(Vector3.ZERO)
		_q.append(Quaternion.IDENTITY)
		_d.append(Quaternion.IDENTITY)
		_pos.append(rest.origin)
	for first: int in [UA_R, UA_L, TH_R, TH_L]:
		_rest_dir[first] = (_rest[first + 1].origin - _rest[first].origin).normalized()
		_rest_dir[first + 1] = (_rest[first + 2].origin - _rest[first + 1].origin).normalized()
	_len_ua = (_rest[FA_R].origin - _rest[UA_R].origin).length()
	_len_fa = (_rest[HA_R].origin - _rest[FA_R].origin).length()
	_leg_ua = (_rest[SN_R].origin - _rest[TH_R].origin).length()
	_leg_fa = (_rest[FT_R].origin - _rest[SN_R].origin).length()
	_hip_y = _rest[HIPS].origin.y
	_hip_x = absf(_rest[TH_R].origin.x)
	_ankle_y = _rest[FT_R].origin.y
	_k = _hip_y / 0.95
	_foot_fwd = 0.12 * _k
	_foot_drop = 0.065 * _k
	variation = fposmod(float(_skel.get_instance_id()) * 0.6180339, 1.0)


func get_bone_position(i: int) -> Vector3:
	return _pos[i]


func get_bone_global(i: int) -> Vector3:
	return _skel.global_transform * _pos[i]


func kick() -> void:
	recoil = 1.0


func hit(dir_local: Vector3, strength := 1.0) -> void:
	flinch = clampf(strength, 0.0, 1.5)
	if dir_local.length_squared() > 0.0001:
		flinch_dir = dir_local.normalized()


func landed(impact: float) -> void:
	land = clampf(impact / 9.0, 0.15, 1.0)


# ------------------------------------------------------------------ frame

func update(delta: float) -> void:
	if _skel == null:
		return
	_t += delta
	recoil = maxf(0.0, recoil - delta * 9.0)
	land = maxf(0.0, land - delta * 4.5)
	flinch = maxf(0.0, flinch - delta * 5.0)
	_move = move_local.normalized() if move_local.length_squared() > 0.0001 else Vector3.FORWARD
	_advance(delta)

	_pa.clear()
	_pose_stand(_pa)
	if _w_air > 0.001:
		_pb.clear()
		_pose_air(_pb)
		_pa.blend(_pb, _w_air)
	if _w_swim > 0.001:
		_pb.clear()
		_pose_swim(_pb)
		_pa.blend(_pb, _w_swim)
	if _w_seat > 0.001:
		_pb.clear()
		_pose_seat(_pb)
		_pa.blend(_pb, _w_seat)
	if down > 0.001:
		_pb.clear()
		_pose_down(_pb)
		_pa.blend(_pb, down)
	_apply_gesture(_pa, _w_gesture)
	_apply_look(_pa)

	for i in N:
		_q[i] = _pa.r[i]
	_hip_off = _pa.hip
	for s in 2:
		_leg_pos[s] = _pa.foot[s]
		_leg_foot[s] = _pa.foot_d[s]
		_leg_pole[s] = _pa.knee[s]

	# torso first: the weapon and gesture targets hang off the posed shoulders and head
	for i in 13:
		_fk(i)
	_arm_w[0] = 0.0
	_arm_w[1] = 0.0
	_weapon_targets()
	if _arm_w[0] <= 0.0 and _arm_w[1] <= 0.0 and _w_gesture > 0.01:
		_gesture_hands(_w_gesture)

	for i in N:
		if i < 13 or i == SH_R or i == SH_L or i == UA_R or i == UA_L:
			_fk(i)
		if i == UA_R:
			_solve_arm(UA_R, 0)
		elif i == UA_L:
			_solve_arm(UA_L, 1)
		elif i == TH_R:
			_solve_leg(TH_R, 0)
		elif i == TH_L:
			_solve_leg(TH_L, 1)
	_write()
	_place_weapon()
	_place_prop()


func _advance(delta: float) -> void:
	_phase = fposmod(_phase + delta * speed / _stride(speed), 1.0)
	_swim_phase = fposmod(_swim_phase + delta * (0.45 + speed * 0.42), 1.0)
	_w_air = lerpf(_w_air, 0.0 if (on_floor or stance != Stance.STAND) else 1.0, 1.0 - exp(-delta * 12.0))
	_w_seat = lerpf(_w_seat, 1.0 if stance == Stance.SEAT else 0.0, 1.0 - exp(-delta * 9.0))
	_w_swim = lerpf(_w_swim, 1.0 if stance == Stance.SWIM else 0.0, 1.0 - exp(-delta * 7.0))
	_w_aim = lerpf(_w_aim, 1.0 if aiming else 0.0, 1.0 - exp(-delta * 14.0))
	_w_armed = lerpf(_w_armed, 1.0 if _is_gun() else 0.0, 1.0 - exp(-delta * 9.0))
	_w_melee = lerpf(_w_melee, 1.0 if melee > 0.0 else 0.0, 1.0 - exp(-delta * 16.0))
	if gesture != _gesture:
		_w_gesture = lerpf(_w_gesture, 0.0, 1.0 - exp(-delta * 9.0))
		if _w_gesture < 0.04:
			_gesture = gesture
	else:
		_w_gesture = lerpf(_w_gesture, 1.0 if gesture != "" else 0.0, 1.0 - exp(-delta * 7.0))


func _is_gun() -> bool:
	return weapon_kind != "none" and weapon_kind != "fists"


func _stride(sp: float) -> float:
	var s: float
	if sp < 1.5:
		s = lerpf(0.7, 1.5, sp / 1.5)
	elif sp < 4.5:
		s = lerpf(1.5, 2.9, (sp - 1.5) / 3.0)
	else:
		s = lerpf(2.9, 3.7, clampf((sp - 4.5) / 3.0, 0.0, 1.0))
	return s * _k


# ------------------------------------------------------------------ pose layers

## Standing, walking, running and sprinting as one continuous gait.
func _pose_stand(p: Pose) -> void:
	var sp := speed
	var mv := clampf(sp / 1.2, 0.0, 1.0)
	var run := Util.sstep(2.2, 4.4, sp)
	var spr := Util.sstep(5.4, 7.2, sp)
	var ph := _phase
	var t := _t
	var br := sin(t * 1.6 + variation * 50.0)
	var idle := 1.0 - mv
	var stride := _stride(sp)
	var duty := clampf(lerpf(0.76, 0.94, run) * _k / stride, 0.26, 0.64)
	var x_front := lerpf(0.30, 0.25, run) * _k
	var x_back := x_front - duty * stride
	var toe_off := lerpf(0.5, 0.85, run)
	var lift := lerpf(0.05, 0.22, run) + 0.05 * spr
	var fwd := -_move.z
	var c1 := cos(TAU * ph)
	var c2 := cos(TAU * 2.0 * ph)
	var cm := cos(TAU * (ph - 0.5 * duty))
	var cr := cos(TAU * 2.0 * (ph - 0.5 * duty * run))

	var drop := (lerpf(0.045, 0.085, run) * mv + 0.17 * land + 0.006 * idle * (1.0 + br)) * _k
	var bob := -(0.018 * (1.0 - run) * c2 + 0.034 * run * cr) * mv * _k
	var sway := -0.018 * (1.0 - 0.5 * run) * cm * mv * _k + 0.006 * idle * sin(t * 0.43 + variation * 30.0) * _k
	var lean := (0.03 + 0.13 * run + 0.12 * spr) * mv + 0.2 * land
	var pyaw := -(0.06 + 0.08 * run) * c1 * mv
	var proll := -(0.03 + 0.025 * run) * cm * mv
	var cyaw := (0.08 + 0.11 * run) * c1 * mv
	p.hip = Vector3(sway, -drop + bob, 0.02 * run * mv)
	p.r[HIPS] = _qy(pyaw) * _qx(-lean * 0.3) * _qz(proll)
	p.r[SPINE] = _qy(-pyaw * 0.5 + cyaw * 0.45) * _qx(-lean * 0.35 - 0.01 * br) * _qz(-proll * 0.6)
	p.r[CHEST] = _qy(-pyaw * 0.4 + cyaw * 0.55) * _qx(-lean * 0.35 + 0.012 * br) * _qz(-proll * 0.5)
	p.r[NECK] = _qx(lean * 0.3)
	p.r[HEAD] = _qy(-cyaw * 0.6) * _qx(lean * 0.45 - 0.01 * br)

	var swing := (0.36 + 0.52 * run + 0.2 * spr) * mv
	var down := lerpf(1.40, 1.26, run) - 0.05 * spr + 0.012 * br * idle
	var elb := lerpf(0.20, 1.45, run) + 0.1 * spr
	var elb_sw := lerpf(0.28, 0.30, run)
	var bias := 0.05 + 0.14 * run + 0.02 * idle * sin(t * 0.7 + variation * 17.0)
	var sw_r := swing * c1
	var sw_l := -swing * c1
	_arm(p, UA_R, 1.0, down, bias + sw_r, 0.0, elb + elb_sw * maxf(0.0, sw_r))
	_arm(p, UA_L, -1.0, down, bias + sw_l, 0.0, elb + elb_sw * maxf(0.0, sw_l))

	var width := lerpf(_hip_x * 1.22, _hip_x * 0.8, mv)
	for s in 2:
		var side := 1.0 if s == 0 else -1.0
		var lp := fposmod(ph + (0.0 if s == 0 else 0.5), 1.0)
		var a := 0.0
		var h := _ankle_y
		var pitch := 0.0
		if lp < duty:
			var u := lp / duty
			a = lerpf(x_front, x_back, u)
			var td := toe_off * smoothstep(0.6, 1.0, u)
			var tu := 0.28 * (1.0 - smoothstep(0.0, 0.16, u))
			pitch = tu - td
			h += maxf(0.0, _foot_fwd * sin(td) + _foot_drop * cos(td) - _foot_drop) + 0.05 * _k * sin(tu)
		else:
			var u := (lp - duty) / (1.0 - duty)
			a = lerpf(x_back, x_front, u * u * (3.0 - 2.0 * u))
			var h0 := maxf(0.0, _foot_fwd * sin(toe_off) + _foot_drop * cos(toe_off) - _foot_drop)
			h += lerpf(h0, 0.0, smoothstep(0.0, 0.55, u)) + lift * _k * sin(PI * pow(u, 0.8))
			pitch = lerpf(-toe_off, 0.28, smoothstep(0.1, 0.95, u)) - 0.3 * run * sin(PI * u)
		pitch *= fwd * mv
		p.foot[s] = Vector3(side * width, h, 0.03 * run * mv) + _move * (a * mv)
		p.foot_d[s] = _qy(-side * 0.12 * (1.0 - 0.6 * mv)) * _qx(pitch)
		p.knee[s] = Vector3(side * 0.12, 0.0, -1.0)


func _pose_air(p: Pose) -> void:
	var rise := clampf(vy / 4.0, -1.0, 1.0)
	var up := maxf(0.0, rise)
	var fall := maxf(0.0, -rise)
	p.hip = Vector3(0.0, -0.04 * _k, 0.0)
	p.r[HIPS] = _qx(-0.10 - 0.10 * fall)
	p.r[SPINE] = _qx(-0.10 + 0.10 * rise)
	p.r[CHEST] = _qx(-0.06)
	p.r[NECK] = _qx(0.10)
	p.r[HEAD] = _qx(0.14)
	_arm(p, UA_R, 1.0, 0.80 - 0.25 * up + 0.25 * fall, 0.20 - 0.35 * rise, 0.0, 0.75)
	_arm(p, UA_L, -1.0, 0.85 - 0.25 * up + 0.25 * fall, 0.15 - 0.35 * rise, 0.0, 0.70)
	var hip := Vector3(0.0, _hip_y - 0.04 * _k, 0.0)
	p.foot[0] = hip + Vector3(_hip_x * 1.5, -lerpf(0.74, 0.50, up) * _k, (0.10 + 0.20 * up) * _k)
	p.foot[1] = hip + Vector3(-_hip_x * 1.5, -lerpf(0.70, 0.56, up) * _k, (-0.06 - 0.10 * up + 0.16 * fall) * _k)
	for s in 2:
		p.foot_d[s] = _qx(-0.38 + 0.15 * fall)
		p.knee[s] = Vector3(0.0, 0.0, -1.0)


func _pose_seat(p: Pose) -> void:
	var s := seat_recline
	p.hip = Vector3.ZERO
	p.r[HIPS] = _qx(0.06)
	p.r[SPINE] = _qx(s * 0.6) * _qz(-steer * 0.04)
	p.r[CHEST] = _qx(s * 0.4) * _qz(-steer * 0.05)
	p.r[NECK] = _qx(-s * 0.4)
	p.r[HEAD] = _qx(-s * 0.5) * _qy(-steer * 0.15)
	for i in 2:
		var side := 1.0 if i == 0 else -1.0
		p.foot[i] = Vector3(side * 0.13 * _k, _hip_y - seat_legs.x * _k, -seat_legs.y * _k)
		p.foot_d[i] = _qy(-side * 0.15) * _qx(0.25)
		p.knee[i] = Vector3(side * 0.25, 1.0, -0.2)
	_arm(p, UA_R, 1.0, 1.15, 0.75, 0.0, 0.9)
	_arm(p, UA_L, -1.0, 1.15, 0.75, 0.0, 0.9)


func _pose_swim(p: Pose) -> void:
	var a := TAU * _swim_phase
	var moving := clampf(speed / 1.2, 0.0, 1.0)
	var pitch := lerpf(0.15, 1.25, moving)
	p.hip = Vector3(0.0, (lerpf(0.0, 0.10, moving) + 0.03 * sin(a)) * _k, 0.0)
	p.r[HIPS] = _qx(-pitch) * _qy(0.12 * moving * sin(a))
	p.r[SPINE] = _qx(-0.05) * _qy(-0.10 * moving * sin(a))
	p.r[CHEST] = _qx(0.05) * _qy(-0.12 * moving * sin(a))
	p.r[NECK] = _qx(pitch * 0.35)
	p.r[HEAD] = _qx(pitch * 0.45)
	if moving > 0.5:
		var f_r := -a
		var f_l := -a - PI
		_arm(p, UA_R, 1.0, -1.35, f_r, 0.0, 0.35 + 0.45 * maxf(0.0, sin(f_r + 1.0)))
		_arm(p, UA_L, -1.0, -1.35, f_l, 0.0, 0.35 + 0.45 * maxf(0.0, sin(f_l + 1.0)))
	else:
		_arm(p, UA_R, 1.0, 0.95 + 0.12 * sin(a), 0.35 + 0.25 * cos(a), 0.0, 0.8)
		_arm(p, UA_L, -1.0, 0.95 + 0.12 * sin(a + 1.3), 0.35 + 0.25 * cos(a + 1.3), 0.0, 0.8)
	var body_b := Basis(_qx(-pitch))
	var hip := Vector3(0.0, _hip_y, 0.0) + p.hip
	var leg_axis := body_b * Vector3.DOWN
	var front := body_b * Vector3.FORWARD
	var kick := 0.13 * moving + 0.06
	for i in 2:
		var side := 1.0 if i == 0 else -1.0
		var k := sin(a * 2.0 + (0.0 if i == 0 else PI))
		var leg_len := lerpf(0.66, 0.78, moving) * _k
		p.foot[i] = hip + leg_axis * leg_len + Vector3.RIGHT * (side * 0.11 * _k) + front * (kick * k + (1.0 - moving) * 0.10)
		p.foot_d[i] = _qx(-0.9)
		p.knee[i] = front + Vector3.RIGHT * (side * 0.2)


## Knocked down or dead: the knees give way and the body topples along `down_dir`.
func _pose_down(p: Pose) -> void:
	var e := down * down * (3.0 - 2.0 * down)
	var dir := Vector3(down_dir.x, 0.0, down_dir.z)
	if dir.length_squared() < 0.01:
		dir = Vector3.BACK
	dir = dir.normalized()
	var face_up := dir.dot(Vector3.BACK) >= 0.0
	var fall := Quaternion(Vector3.UP.cross(dir).normalized(), e * (PI * 0.5 - 0.05)) * _qy(down_twist * e)
	var buckle := sin(clampf(down / 0.65, 0.0, 1.0) * PI)
	var low := (0.13 if face_up else 0.11) * _k
	p.hip = dir * (0.30 * e * _k) + Vector3(0.0, -(_hip_y - low) * pow(e, 0.75) - 0.16 * _k * buckle * (1.0 - e), 0.0)
	p.r[HIPS] = fall
	var tw := 1.0 if down_twist >= 0.0 else -1.0
	p.r[SPINE] = _qy(0.12 * down_twist) * _qx(0.10 if face_up else -0.06)
	p.r[CHEST] = _qx(0.08 if face_up else -0.05)
	p.r[NECK] = _qy(0.25 * tw)
	p.r[HEAD] = _qy(0.45 * tw) * _qx(0.1 if face_up else -0.2)
	var arm_lift := 0.5 * buckle
	if face_up:
		_arm(p, UA_R, 1.0, 0.55 - arm_lift, -0.10, 0.0, 0.55)
		_arm(p, UA_L, -1.0, 0.95 - arm_lift, 0.15, 0.0, 1.15)
	else:
		_arm(p, UA_R, 1.0, -0.30 - arm_lift, 0.25, 0.0, 0.95)
		_arm(p, UA_L, -1.0, 0.15 - arm_lift, 0.10, 0.0, 0.70)
	var hip := Vector3(0.0, _hip_y, 0.0) + p.hip
	var fb := Basis(fall)
	var leg_axis := fb * Vector3.DOWN
	var side_axis := fb * Vector3.RIGHT
	var lie := smoothstep(0.25, 1.0, down)
	for i in 2:
		var side := 1.0 if i == 0 else -1.0
		var stand := Vector3(side * _hip_x * 1.3, _ankle_y, 0.0)
		var leg_len := (0.60 if (i == 0 and face_up) else 0.80) * _k
		var lying := hip + leg_axis * leg_len + side_axis * (side * 0.13 * _k)
		p.foot[i] = stand.lerp(lying, lie)
		p.foot_d[i] = Quaternion.IDENTITY.slerp(fall * _qy(-side * 0.45), lie)
		if face_up:
			p.knee[i] = Vector3.UP + side_axis * (side * 0.3)
		else:
			p.knee[i] = side_axis * side + Vector3.DOWN * 0.3


## FK arm: `down` is the angle below the T-pose (PI/2 = hanging), `fwd` the swing towards the
## front, `twist` about the arm and `elbow` the forearm bend.
func _arm(p: Pose, first: int, side: float, down: float, fwd: float, twist: float, elbow: float) -> void:
	p.r[first] = _qx(fwd) * _qz(-side * down) * _qx(twist)
	p.r[first + 1] = _qy(side * elbow) * _qx(twist)


func _arm_to(p: Pose, first: int, side: float, down: float, fwd: float, twist: float, elbow: float, w: float) -> void:
	p.r[first] = p.r[first].slerp(_qx(fwd) * _qz(-side * down) * _qx(twist), w)
	p.r[first + 1] = p.r[first + 1].slerp(_qy(side * elbow) * _qx(twist), w)


func _bone(p: Pose, i: int, q: Quaternion, w: float) -> void:
	p.r[i] = p.r[i].slerp(q, w)


# ------------------------------------------------------------------ gestures (upper body)

func _apply_gesture(p: Pose, w: float) -> void:
	if w <= 0.001 or _gesture == "":
		return
	var t := _t + variation * 40.0
	match _gesture:
		"talk":
			var g := sin(t * 2.3)
			var g2 := sin(t * 3.7)
			_arm_to(p, UA_R, 1.0, 1.22, 0.30 + 0.10 * g, 0.0, 1.55 + 0.25 * g2, w)
			_arm_to(p, UA_L, -1.0, 1.32, 0.12 - 0.06 * g, 0.0, 0.55 + 0.2 * g, w)
			_bone(p, CHEST, _qy(0.05 * g2) * _qx(-0.03), w)
			_bone(p, HEAD, _qy(0.08 * g) * _qx(0.04 * g2), w)
		"phone", "smoke", "drink":
			_bone(p, HEAD, _qz(-0.12) * _qx(0.05), w)
			_arm_to(p, UA_L, -1.0, 1.40, 0.05, 0.0, 0.25, w)
		"walk_phone":
			_bone(p, NECK, _qx(-0.18), w)
			_bone(p, HEAD, _qx(-0.28), w)
			_arm_to(p, UA_L, -1.0, 1.40, 0.05, 0.0, 0.25, w)
		"hands_up":
			var tr := 0.03 * sin(t * 17.0)
			_arm_to(p, UA_R, 1.0, -0.95 + tr, 0.15, 0.0, 1.0, w)
			_arm_to(p, UA_L, -1.0, -0.95 - tr, 0.15, 0.0, 1.0, w)
			_bone(p, CHEST, _qx(0.04), w)
		"wave":
			_arm_to(p, UA_R, 1.0, -0.95 + 0.12 * sin(t * 8.0), 0.10, 0.0, 0.75 + 0.35 * sin(t * 8.0), w)
			_bone(p, HEAD, _qy(-0.1), w)
		"cheer":
			var c := sin(t * 9.0)
			_arm_to(p, UA_R, 1.0, -1.05 + 0.2 * c, 0.10, 0.0, 0.4, w)
			_arm_to(p, UA_L, -1.0, -1.05 + 0.2 * c, 0.10, 0.0, 0.4, w)
			p.hip.y -= 0.03 * _k * maxf(0.0, c) * w
		"dance":
			var d := sin(t * 5.2)
			var d2 := absf(cos(t * 5.2))
			p.hip += Vector3(0.05 * d, -0.06 * (1.0 - d2), 0.0) * _k * w
			_bone(p, HIPS, _qz(0.12 * d), w)
			_bone(p, CHEST, _qy(0.18 * d) * _qx(-0.06), w)
			_bone(p, HEAD, _qy(-0.12 * d) * _qx(0.08 * d2), w)
			_arm_to(p, UA_R, 1.0, 0.75, 0.50 + 0.30 * d, 0.0, 1.5, w)
			_arm_to(p, UA_L, -1.0, 0.75, 0.50 - 0.30 * d, 0.0, 1.5, w)
		"crossed":
			_arm_to(p, UA_R, 1.0, 1.25, 0.55, 0.0, 2.1, w)
			_arm_to(p, UA_L, -1.0, 1.25, 0.55, 0.0, 2.1, w)
		"lean":
			_bone(p, SPINE, _qx(0.10), w)
			_bone(p, HEAD, _qx(-0.08), w)
			_arm_to(p, UA_R, 1.0, 1.25, 0.55, 0.0, 2.1, w)
			_arm_to(p, UA_L, -1.0, 1.25, 0.55, 0.0, 2.1, w)
			p.foot[1] = p.foot[1].lerp(Vector3(-_hip_x * 1.2, _ankle_y + 0.10 * _k, 0.24 * _k), w)
			p.foot_d[1] = p.foot_d[1].slerp(_qx(0.5), w)
		"sunbathe":
			_arm_to(p, UA_R, 1.0, -0.55, 0.20, 0.0, 2.2, w)
			_arm_to(p, UA_L, -1.0, -0.55, 0.20, 0.0, 2.2, w)
		"point":
			_arm_to(p, UA_R, 1.0, 1.2, 1.45, 0.0, 0.05, w)
			_bone(p, CHEST, _qy(-0.2), w)
		"cower":
			p.hip.y -= 0.42 * _k * w
			_bone(p, SPINE, _qx(-0.45), w)
			_bone(p, CHEST, _qx(-0.30), w)
			_bone(p, HEAD, _qx(-0.25), w)
		"photo":
			_bone(p, HEAD, _qx(0.05), w)
		"music":
			_bone(p, CHEST, _qx(-0.04) * _qy(0.06 * sin(t * 3.1)), w)
			_bone(p, HEAD, _qx(-0.06 + 0.04 * sin(t * 6.2)), w)
		"fish":
			var tug := pow(maxf(0.0, sin(t * 0.7)), 8.0)      # a sharp pull on the line now and then
			_bone(p, SPINE, _qx(0.05 + 0.10 * tug), w)
			_bone(p, CHEST, _qx(0.03 + 0.08 * tug), w)
			_bone(p, HEAD, _qx(-0.20), w)


## IK gestures: the hands go to a point relative to the posed head or chest.
func _gesture_hands(w: float) -> void:
	var head := _pos[HEAD]
	var chest := _pos[CHEST]
	var t := _t + variation * 40.0
	match _gesture:
		"phone":
			_hand_frame(0, head + Vector3(0.10, 0.06, -0.02) * _k, Vector3(0.0, 0.97, -0.25), Vector3(-1.0, 0.0, 0.0), w)
		"walk_phone":
			_hand_frame(0, chest + Vector3(0.07, 0.20, -0.25) * _k, Vector3(-0.35, 0.80, -0.45), Vector3(0.0, 0.5, 0.87), w)
		"smoke", "drink":
			var k := smoothstep(0.55, 0.8, sin(t * 0.9) * 0.5 + 0.5)
			var rest := chest + Vector3(0.12, 0.10, -0.20) * _k
			var mouth := head + Vector3(0.03, 0.03, -0.13) * _k
			_hand_frame(0, rest.lerp(mouth, k), Vector3(-0.5, 0.15, -0.85), Vector3(-0.85, 0.0, 0.5), w)
		"photo":
			_hand_frame(0, head + Vector3(0.075, 0.07, -0.20) * _k, Vector3(0.0, 0.3, -0.95), Vector3(-1.0, 0.0, 0.0), w)
			_hand_frame(1, head + Vector3(-0.075, 0.07, -0.20) * _k, Vector3(0.0, 0.3, -0.95), Vector3(1.0, 0.0, 0.0), w)
		"cower":
			_hand_frame(0, head + Vector3(0.10, 0.13, -0.03) * _k, Vector3(-0.5, 0.75, -0.4), Vector3(0.3, -0.5, 0.8), w)
			_hand_frame(1, head + Vector3(-0.10, 0.13, -0.03) * _k, Vector3(0.5, 0.75, -0.4), Vector3(-0.3, -0.5, 0.8), w)
		"music":
			_hand_frame(0, chest + Vector3(0.10, -0.08 + 0.03 * sin(t * 9.0), -0.20) * _k, Vector3(-0.4, 0.5, -0.77), Vector3(0.0, 0.6, 0.8), w)
			_hand_frame(1, chest + Vector3(-0.20, 0.02, -0.33) * _k, Vector3(0.4, 0.5, -0.77), Vector3(0.0, 0.6, 0.8), w)
		"fish":
			var tug2 := pow(maxf(0.0, sin(t * 0.7)), 8.0)
			var butt := chest + Vector3(0.10, -0.20 + 0.05 * tug2, -0.20 - 0.04 * tug2) * _k
			var fore := butt + Vector3(-0.04, 0.14, -0.20).normalized() * 0.27 * _k
			_hand_frame(0, butt, Vector3(0.0, 0.5, -0.87), Vector3(-1.0, 0.0, 0.0), w)
			_hand_frame(1, fore, Vector3(0.0, 0.5, -0.87), Vector3(1.0, 0.0, 0.0), w)


func _apply_look(p: Pose) -> void:
	var ly := clampf(look_yaw, -1.2, 1.2)
	var lp := clampf(look_pitch, -0.7, 0.7)
	if absf(ly) > 0.001 or absf(lp) > 0.001:
		p.r[NECK] = p.r[NECK] * _qy(ly * 0.4) * _qx(lp * 0.4)
		p.r[HEAD] = p.r[HEAD] * _qy(ly * 0.6) * _qx(lp * 0.6)
	if flinch > 0.001:
		var f := flinch * 0.3
		var fx := flinch_dir.z
		var fz := -flinch_dir.x
		p.r[SPINE] = p.r[SPINE] * _qx(fx * f) * _qz(fz * f)
		p.r[CHEST] = p.r[CHEST] * _qx(fx * f * 0.8) * _qz(fz * f * 0.8)
		p.r[HEAD] = p.r[HEAD] * _qx(fx * f * 0.6)


# ------------------------------------------------------------------ weapon and hands

func _weapon_targets() -> void:
	if _w_seat > 0.5 and seat_hands:
		_seat_hands()
		return
	if not _is_gun() or _w_armed <= 0.001:
		if _w_melee > 0.001:
			_melee_hands()
		return
	var g: Dictionary = GRIPS.get(weapon_kind, GRIPS["rifle"])
	var mid := (_pos[SH_R] + _pos[SH_L]) * 0.5
	var aim_b := Basis.looking_at(aim_local, Vector3.UP)
	var ready_b := _qy(0.32) * _qx(-0.60)
	var wb := ready_b.slerp(aim_b, _w_aim)
	var wp := (mid + ready_b * (g["ready"] as Vector3) * _k).lerp(mid + aim_b * (g["grip"] as Vector3) * _k, _w_aim)
	var tilt := sin(clampf(reload, 0.0, 1.0) * PI)
	wb = wb * _qx(recoil * 0.10 + tilt * 0.25) * _qz(tilt * 0.45)
	wp += wb * Vector3(0.0, 0.0, recoil * 0.045)
	_socket = Transform3D(wb, wp)
	_hand_frame(0, wp, wb * F_GRIP, wb * P_GRIP, _w_armed)
	if bool(g["two"]):
		var lp := wp + wb * (g["left"] as Vector3)
		if reload > 0.0:
			lp = wp + wb * Vector3(0.0, -0.17 + 0.05 * sin(reload * TAU * 2.0), 0.03)
		_hand_frame(1, lp, wb * (g["lf"] as Vector3), wb * (g["lp"] as Vector3), _w_armed)


func _melee_hands() -> void:
	var m := clampf(melee, 0.0, 1.0)
	var ext := 0.0
	if m < 0.2:
		ext = -0.3 * sin(m / 0.2 * PI * 0.5)
	elif m < 0.4:
		ext = lerpf(-0.3, 1.0, smoothstep(0.2, 0.4, m))
	else:
		ext = 1.0 - smoothstep(0.4, 1.0, m)
	var mid := (_pos[SH_R] + _pos[SH_L]) * 0.5
	var w := _w_melee
	_hand_frame(0, mid + Vector3(0.10 - 0.06 * maxf(0.0, ext), -0.05, -0.30 - 0.42 * ext) * _k, Vector3(0.0, 0.0, -1.0), Vector3(0.0, -1.0, 0.0), w)
	_hand_frame(1, mid + Vector3(-0.11, -0.06, -0.27) * _k, Vector3(0.0, 0.0, -1.0), Vector3(0.0, -1.0, 0.0), w)


func _seat_hands() -> void:
	var c := _pos[HIPS] + _d[HIPS] * wheel
	var wb := Basis.looking_at(Vector3(0.0, 0.38, -0.92).normalized(), Vector3.UP)
	var up_w := wb * Vector3.UP
	var right := wb * Vector3.RIGHT
	var ang := steer * 1.1
	var r := 0.165 * _k
	var w := _w_seat
	for i in 2:
		var side := 1.0 if i == 0 else -1.0
		var radial := right * (side * cos(ang)) + up_w * sin(ang)
		var tangent := up_w * cos(ang) - right * (side * sin(ang))
		_hand_frame(i, c + radial * r, (-radial).cross(tangent) * side, -radial, w)


## Orientation of a hand bone whose fingers point along `f` and whose palm faces `palm`.
static func hand_basis(f: Vector3, palm: Vector3) -> Basis:
	var y := f.normalized()
	var z := (-palm + y * palm.dot(y)).normalized()
	return Basis(y.cross(z), y, z)


## Put hand `i` (0 right, 1 left) around a handle whose centre is `centre`.
func _hand_frame(i: int, centre: Vector3, f: Vector3, palm: Vector3, w: float) -> void:
	_set_hand_raw(i, centre, hand_basis(f, palm), w)


func _set_hand_raw(i: int, grip: Vector3, hand_b: Basis, w: float) -> void:
	var side := 1.0 if i == 0 else -1.0
	var d := hand_b.orthonormalized() * _rest[HA_R if i == 0 else HA_L].basis.orthonormalized().inverse()
	_arm_hand[i] = d.get_rotation_quaternion()
	_arm_tgt[i] = grip - d * HOOK * _k
	_arm_pole[i] = Vector3(side * 0.55, -1.0, 0.25)
	_arm_w[i] = w


func _place_weapon() -> void:
	if weapon_node == null or not _is_gun() or _w_armed <= 0.001:
		return
	if _w_armed >= 0.999:
		weapon_node.transform = _socket
		return
	var carry := Transform3D(Basis(_d[HA_R]) * CARRY, _pos[HA_R] + _d[HA_R] * HOOK * _k)
	weapon_node.transform = carry.interpolate_with(_socket, _w_armed)


## A held prop (a guitar, a fishing rod): posed in front of the chest by the "music" and "fish" gestures.
func _place_prop() -> void:
	if prop_node == null:
		return
	var chest := _pos[CHEST]
	var t := _t + variation * 40.0
	match _gesture:
		"music":
			# the model: +X along the neck, +Z the soundboard, the origin in the sound hole
			var x := Vector3(-0.30, 0.10, -0.13).normalized()
			var z := Vector3(0.10, 0.22, -1.0)
			z = (z - x * z.dot(x)).normalized()
			prop_node.transform = Transform3D(Basis(x, z.cross(x), z), chest + Vector3(0.09, -0.10, -0.21) * _k)
		"fish":
			# the model: +X from the butt of the handle to the tip
			var tug := pow(maxf(0.0, sin(t * 0.7)), 8.0)
			var x2 := Vector3(-0.04, 0.14, -0.20).normalized()
			var y2 := (Vector3.UP - x2 * x2.dot(Vector3.UP)).normalized()
			prop_node.transform = Transform3D(Basis(x2, y2, x2.cross(y2)),
					chest + Vector3(0.10, -0.20 + 0.05 * tug, -0.20 - 0.04 * tug) * _k)


# ------------------------------------------------------------------ solver

func _fk(i: int) -> void:
	var p: int = PARENT[i]
	if p < 0:
		_d[i] = _q[i]
		_pos[i] = _rest[i].origin + _hip_off
	else:
		_d[i] = _d[p] * _q[i]
		_pos[i] = _pos[p] + _d[p] * (_rest[i].origin - _rest[p].origin)


func _solve_arm(first: int, slot: int) -> void:
	var p: int = PARENT[first]
	var w: float = _arm_w[slot]
	if w <= 0.001:
		_fk(first)
		return
	var s := _pos[p] + _d[p] * (_rest[first].origin - _rest[p].origin)
	var l1 := _len_ua
	var l2 := _len_fa
	var to := _arm_tgt[slot] - s
	var dist := clampf(to.length(), 0.08, l1 + l2 - 0.004)
	var dir := to.normalized()
	var ca := clampf((l1 * l1 + dist * dist - l2 * l2) / (2.0 * l1 * dist), -1.0, 1.0)
	var sa := sqrt(maxf(0.0, 1.0 - ca * ca))
	var pole := _arm_pole[slot]
	var pp := pole - dir * pole.dot(dir)
	if pp.length_squared() < 0.0001:
		pp = Vector3.DOWN - dir * Vector3.DOWN.dot(dir)
	pp = pp.normalized()
	var elbow := s + dir * (l1 * ca) + pp * (l1 * sa)
	var wrist := s + dir * dist
	var d_ua := Quaternion(_rest_dir[first], (elbow - s).normalized())
	var d_fa := Quaternion(_rest_dir[first + 1], (wrist - elbow).normalized())
	var r_ua := _d[p].inverse() * d_ua
	var r_fa := d_ua.inverse() * d_fa
	var r_ha := d_fa.inverse() * _arm_hand[slot]
	if w >= 0.999:
		_q[first] = r_ua
		_q[first + 1] = r_fa
		_q[first + 2] = r_ha
	else:
		_q[first] = _q[first].slerp(r_ua, w)
		_q[first + 1] = _q[first + 1].slerp(r_fa, w)
		_q[first + 2] = _q[first + 2].slerp(r_ha, w)
	_fk(first)


func _solve_leg(first: int, slot: int) -> void:
	var p: int = PARENT[first]
	_fk(first)
	var h := _pos[first]
	var l1 := _leg_ua
	var l2 := _leg_fa
	var to := _leg_pos[slot] - h
	var dist := clampf(to.length(), 0.12, l1 + l2 - 0.001)
	var dir := to.normalized()
	var ca := clampf((l1 * l1 + dist * dist - l2 * l2) / (2.0 * l1 * dist), -1.0, 1.0)
	var sa := sqrt(maxf(0.0, 1.0 - ca * ca))
	var pole := _leg_pole[slot]
	var pp := pole - dir * pole.dot(dir)
	if pp.length_squared() < 0.0001:
		pp = Vector3.FORWARD - dir * Vector3.FORWARD.dot(dir)
	pp = pp.normalized()
	var knee := h + dir * (l1 * ca) + pp * (l1 * sa)
	var ankle := h + dir * dist
	var d_th := Quaternion(_rest_dir[first], (knee - h).normalized())
	var d_sn := Quaternion(_rest_dir[first + 1], (ankle - knee).normalized())
	_q[first] = _d[p].inverse() * d_th
	_q[first + 1] = d_th.inverse() * d_sn
	_q[first + 2] = d_sn.inverse() * _leg_foot[slot]
	_fk(first)
	_fk(first + 1)
	_fk(first + 2)


func _write() -> void:
	for i in N:
		# local pose = (parent rest, model space)^-1 * model-space delta * (own rest, model space)
		var p: int = PARENT[i]
		var base: Quaternion = _mqi[p] if p >= 0 else _mqi[i]
		_skel.set_bone_pose_rotation(_idx[i], base * _q[i] * _mq[i])
	_skel.set_bone_pose_position(_idx[HIPS], _rest[HIPS].origin + _mqi[HIPS] * _hip_off)
