class_name Character
extends CharacterBody3D
## A human: the player or an NPC.
##
## The controller is a capsule that floats above the feet and rides on a ground ray, so kerbs,
## steps and slopes are walked over without snagging. Vehicles are not solid for characters;
## stopped ones are treated as obstacles by a motion test, moving ones hit the character instead.
## The body, its look and its animation are described in char_look.gd and char_anim.gd.

const Anim := preload("res://scripts/characters/char_anim.gd")
const Look := preload("res://scripts/characters/char_look.gd")

signal died(character: Node3D)
signal damaged(character: Node3D, amount: float, source: Node, kind: String)

const RADIUS := 0.3
const FLOAT := 0.36
const BODY_TOP := 1.8
const WALK_SPEED := 1.55
const JOG_SPEED := 3.9
const SPRINT_SPEED := 6.9
const JUMP_SPEED := 4.8
const GRAVITY := 14.0
const STEP_DOWN := 0.5
const SWIM_DEPTH := -1.2
const SWIM_Y := -1.36
const MELEE_TIME := 0.45

var look: Look
var anim: Anim
var model: Node3D
var skel: Skeleton3D
var weapon_holder: Node3D
var weapon: Weapon

var health := 100.0
var max_health := 100.0
var armor := 0.0
var alive := true
var is_player := false
var invulnerable := false

var facing := 0.0                   ## yaw of the body, 0 faces -Z
var wish_dir := Vector3.ZERO        ## world-space direction the owner wants to move in
var wish_speed := 0.0               ## m/s
var face_dir := Vector3.ZERO        ## when set, the body turns to this direction instead of the movement
var turn_rate := 10.0
var jump_requested := false
var aiming := false
var aim_dir := Vector3.FORWARD
var grounded := true
var in_water := false
var swimming := false
var seated_in: Node3D
var collide_vehicles := true
var anim_lod := 0                   ## 0 every frame, 1 every second frame, 2 every fourth
var corpse_time := 30.0             ## seconds a body stays before it sinks away; 0 = forever

var _ground_y := 0.0
var _has_ground := true
var _vy := 0.0
var _knock := 0.0
var _melee_t := 0.0
var _melee_hit := true
var _corpse_t := 0.0
var _t := 0.0
var _anim_acc := 0.0
var _anim_frame := 0
var _lod_shift := 0
var _ray := PhysicsRayQueryParameters3D.new()
var _col := KinematicCollision3D.new()


func configure(new_look: Look) -> void:
	look = new_look
	if is_inside_tree():
		_build_model()


func _ready() -> void:
	collision_layer = Game.LAYER_CHARACTER
	collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
	floor_snap_length = 0.0
	set_meta(&"surface", "flesh")
	add_to_group(&"characters")
	_lod_shift = get_instance_id() % 4
	if look == null:
		look = Look.new()
	var cs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = RADIUS
	cap.height = BODY_TOP - FLOAT
	cs.shape = cap
	cs.position.y = FLOAT + (BODY_TOP - FLOAT) * 0.5
	add_child(cs)
	_build_model()


func _build_model() -> void:
	if model != null:
		model.queue_free()
	var scene := look.model(look.kind)
	model = scene.instantiate()
	model.name = "Model"
	add_child(model)
	look.apply(model)
	var found := model.find_children("*", "Skeleton3D", true, false)
	skel = found[0] as Skeleton3D if not found.is_empty() else null
	if skel == null:
		push_error("character model has no skeleton")
		return
	if anim == null:
		anim = Anim.new()
		anim.name = "Anim"
		add_child(anim)
	anim.setup(skel)
	weapon_holder = Node3D.new()
	weapon_holder.name = "WeaponHolder"
	skel.add_child(weapon_holder)
	anim.weapon_node = weapon_holder
	if weapon != null and is_instance_valid(weapon):
		weapon_holder.add_child(weapon)
		weapon.transform = Transform3D.IDENTITY
		anim.weapon_kind = weapon.id


# ------------------------------------------------------------------ movement

func _physics_process(delta: float) -> void:
	_t += delta
	if seated_in != null:
		if is_instance_valid(seated_in):
			global_position = seated_in.global_position
		else:
			stand_up(global_position, facing)
		return
	if not alive:
		_tick_corpse(delta)
		return
	var space := get_world_3d().direct_space_state
	var pos := global_position
	_probe(space, pos)
	in_water = pos.y < -0.3
	if not swimming and _has_ground and _ground_y < SWIM_DEPTH and pos.y <= SWIM_Y + 0.35:
		swimming = true
		grounded = false
		_vy = 0.0
	elif swimming and _has_ground and _ground_y > SWIM_DEPTH + 0.12 and pos.y <= _ground_y + 0.08:
		swimming = false
		grounded = true
	_tick_knock(delta)
	var can_move := _knock <= 0.0
	var hv := Vector3(velocity.x, 0.0, velocity.z)
	var top := wish_speed if can_move else 0.0
	if in_water and not swimming:
		top *= 0.6
	var accel := 7.0 if swimming else (28.0 if grounded else 5.0)
	if _knock > 0.0:
		accel = 3.0
	hv = hv.move_toward(wish_dir * top, accel * delta)
	if grounded and not swimming and can_move and jump_requested:
		_vy = JUMP_SPEED
		grounded = false
	jump_requested = false
	if swimming:
		_vy = clampf((SWIM_Y + 0.04 * sin(_t * 1.7) - pos.y) * 6.0, -3.0, 3.0)
	elif not grounded:
		_vy -= GRAVITY * delta
	else:
		_vy = 0.0
	velocity = Vector3(hv.x, _vy, hv.z)
	if collide_vehicles:
		_slide_on_vehicles(hv, delta)
	move_and_slide()
	if is_on_ceiling() and _vy > 0.0:
		_vy = 0.0
	pos = global_position
	if not swimming:
		if grounded:
			var dy := _ground_y - pos.y
			if not _has_ground or dy < -STEP_DOWN:
				grounded = false
			else:
				pos.y += dy * minf(1.0, delta * 24.0)
				if dy > 0.0:
					pos.y = maxf(pos.y, _ground_y - 0.03)
		elif _has_ground and _vy <= 0.0 and pos.y <= _ground_y + 0.001:
			pos.y = _ground_y
			grounded = true
			if anim != null:
				anim.landed(-_vy)
			_vy = 0.0
	global_position = pos
	var want := facing
	if aiming:
		want = Util.yaw_from_dir(aim_dir)
	elif face_dir.length_squared() > 0.01:
		want = Util.yaw_from_dir(face_dir)
	elif hv.length_squared() > 0.05:
		want = Util.yaw_from_dir(hv)
	facing = Util.damp_angle(facing, want, turn_rate, delta)
	rotation = Vector3(0.0, facing, 0.0)


func _probe(space: PhysicsDirectSpaceState3D, pos: Vector3) -> void:
	_ray.from = pos + Vector3.UP * 1.0
	_ray.to = pos - Vector3.UP * (16.0 if pos.y < -0.2 else STEP_DOWN + 0.25)
	_ray.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | (Game.LAYER_VEHICLE if collide_vehicles else 0)
	var hit := space.intersect_ray(_ray)
	_has_ground = not hit.is_empty()
	if _has_ground:
		_ground_y = (hit["position"] as Vector3).y


## Stopped vehicles block the way like walls; moving ones are left to hit the character.
func _slide_on_vehicles(hv: Vector3, delta: float) -> void:
	if hv.length_squared() < 0.0004:
		return
	var old := collision_mask
	collision_mask = old | Game.LAYER_VEHICLE
	if test_move(global_transform, hv * delta, _col):
		var body := _col.get_collider() as RigidBody3D
		if body != null and body.linear_velocity.length() < 1.5:
			var n := _col.get_normal()
			var into := hv.dot(n)
			if into < 0.0:
				hv -= n * into
				velocity.x = hv.x
				velocity.z = hv.z
	collision_mask = old


func _tick_knock(delta: float) -> void:
	if _knock <= 0.0:
		if anim != null and anim.down > 0.0:
			anim.down = maxf(0.0, anim.down - delta * 3.0)
		return
	_knock -= delta
	var t := 2.4 - _knock
	if t < 0.45:
		anim.down = minf(1.0, t / 0.45)
	elif t < 1.5:
		anim.down = 1.0
	else:
		anim.down = maxf(0.0, 1.0 - (t - 1.5) / 0.9)


func _tick_corpse(delta: float) -> void:
	_corpse_t += delta
	if anim != null:
		anim.down = minf(1.0, _corpse_t / 0.7)
	var space := get_world_3d().direct_space_state
	_probe(space, global_position)
	var vy := velocity.y - GRAVITY * delta
	var pos := global_position + Vector3(velocity.x, vy, velocity.z) * delta
	velocity = Vector3(velocity.x, vy, velocity.z)
	if _has_ground and pos.y <= _ground_y:
		pos.y = _ground_y
		velocity = Vector3(velocity.x, 0.0, velocity.z).move_toward(Vector3.ZERO, 14.0 * delta)
	elif pos.y < -1.3:
		pos.y = -1.3
		velocity = Vector3(velocity.x, 0.0, velocity.z).move_toward(Vector3.ZERO, 4.0 * delta)
	global_position = pos
	if corpse_time > 0.0 and _corpse_t > corpse_time:
		model.position.y -= delta * 0.22
		if _corpse_t > corpse_time + 4.0:
			queue_free()


func _process(delta: float) -> void:
	if anim == null:
		return
	_anim_acc += delta
	_anim_frame += 1
	var step := 1
	if anim_lod == 1:
		step = 2
	elif anim_lod >= 2:
		step = 4
	if step > 1 and (_anim_frame + _lod_shift) % step != 0:
		return
	var d := _anim_acc
	_anim_acc = 0.0
	if _melee_t > 0.0:
		_melee_t = maxf(0.0, _melee_t - d)
		anim.melee = 1.0 - _melee_t / MELEE_TIME
		if not _melee_hit and _melee_t <= MELEE_TIME * 0.7:
			_melee_hit = true
			if weapon != null and is_instance_valid(weapon):
				weapon.try_fire(get_aim_origin(), aim_dir, global_position + Vector3.UP * 1.4 - aim_dir * 0.3)
	else:
		anim.melee = 0.0
	var hv := Vector3(velocity.x, 0.0, velocity.z)
	if seated_in != null:
		anim.speed = 0.0
	else:
		anim.speed = hv.length()
		if hv.length_squared() > 0.01:
			anim.move_local = global_basis.inverse() * hv
	anim.vy = _vy
	anim.on_floor = grounded or swimming
	if swimming:
		anim.stance = Anim.Stance.SWIM
	elif seated_in != null:
		anim.stance = Anim.Stance.SEAT
	else:
		anim.stance = Anim.Stance.STAND
	anim.aiming = aiming
	anim.aim_local = global_basis.inverse() * aim_dir
	anim.update(d)


func get_speed() -> float:
	return Vector2(velocity.x, velocity.z).length()


func teleport(pos: Vector3, yaw: float) -> void:
	global_position = pos
	facing = yaw
	rotation = Vector3(0.0, yaw, 0.0)
	velocity = Vector3.ZERO
	_vy = 0.0
	grounded = false
	swimming = false
	_knock = 0.0


# ------------------------------------------------------------------ weapons

func set_weapon(w: Weapon) -> void:
	if weapon != null and is_instance_valid(weapon) and weapon != w:
		weapon.visible = false
	weapon = w
	if w == null:
		anim.weapon_kind = "none"
		return
	if w.get_parent() != weapon_holder:
		weapon_holder.add_child(w)
	w.set_owner_node(self)
	w.transform = Transform3D.IDENTITY
	w.visible = w.kind != "melee"
	anim.weapon_kind = w.id
	if not w.fired.is_connected(_on_fired):
		w.fired.connect(_on_fired)


## Pull the trigger (or throw a punch). Returns true when the action started.
func fire() -> bool:
	if weapon == null or not alive or seated_in != null:
		return false
	if weapon.kind == "melee":
		if _melee_t > 0.0:
			return false
		_melee_t = MELEE_TIME
		_melee_hit = false
		return true
	if not weapon.can_fire():
		return false
	return weapon.try_fire(get_aim_origin(), aim_dir, weapon.get_muzzle_position())


func _on_fired(_w: Weapon) -> void:
	if anim != null:
		anim.kick()


func get_aim_origin() -> Vector3:
	if anim != null:
		return anim.get_bone_global(Anim.HEAD) + Vector3.UP * 0.10
	return global_position + Vector3.UP * 1.62


func get_aim_direction() -> Vector3:
	return aim_dir


# ------------------------------------------------------------------ seats

## Sit in a vehicle: the model is re-parented to the seat so it rides with it. `hip_point` is the
## world transform of the hip point (same orientation as the craft).
func sit(seat: Node3D, hip_point: Transform3D, fit_scale := 1.0) -> void:
	seated_in = seat
	collision_layer = 0
	collision_mask = 0
	velocity = Vector3.ZERO
	_vy = 0.0
	grounded = true
	swimming = false
	_knock = 0.0
	var hip_y := anim.get_bone_position(Anim.HIPS).y
	if model.get_parent() != seat:
		model.reparent(seat)
	model.global_transform = hip_point * Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * fit_scale), Vector3(0.0, -hip_y * fit_scale, 0.0))
	anim.stance = Anim.Stance.SEAT
	anim.speed = 0.0
	anim.down = 0.0
	if weapon != null and is_instance_valid(weapon):
		weapon.visible = false


func stand_up(world_pos: Vector3, yaw: float) -> void:
	seated_in = null
	if model.get_parent() != self:
		model.reparent(self)
	model.transform = Transform3D(Basis.IDENTITY, Vector3.ZERO)
	model.scale = Vector3(look.build, look.height, look.build)
	global_position = world_pos
	facing = yaw
	rotation = Vector3(0.0, yaw, 0.0)
	collision_layer = Game.LAYER_CHARACTER
	collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
	grounded = false
	_vy = 0.0
	velocity = Vector3.ZERO
	anim.stance = Anim.Stance.STAND
	anim.speed = 0.0
	if weapon != null and is_instance_valid(weapon):
		weapon.visible = weapon.kind != "melee"


# ------------------------------------------------------------------ damage

func is_alive() -> bool:
	return alive


func apply_damage(amount: float, source: Node, hit_pos: Vector3, hit_normal: Vector3, kind: String) -> void:
	if not alive or invulnerable or amount <= 0.0:
		return
	var dmg := amount
	if armor > 0.0:
		var absorbed := minf(armor, dmg * 0.6)
		armor -= absorbed
		dmg -= absorbed
	health -= dmg
	var blow := -hit_normal
	if blow.length_squared() < 0.01:
		blow = global_position - hit_pos
	if blow.length_squared() > 0.0001 and anim != null:
		anim.hit(global_basis.inverse() * blow.normalized(), clampf(amount / 40.0, 0.3, 1.5))
	if kind == "explosion":
		var away := global_position + Vector3.UP * 0.9 - hit_pos
		push(away.normalized() * clampf(amount * 0.12, 3.0, 11.0) + Vector3.UP * 3.0)
	if not is_player and health > 0.0:
		Sfx.play("npc_pain_%d" % (randi() % 3 + 1), global_position + Vector3.UP * 1.5, -5.0, randf_range(0.92, 1.1), 45.0)
	damaged.emit(self, amount, source, kind)
	if health <= 0.0:
		die(blow.normalized() * (3.0 if kind == "bullet" else 6.0) + Vector3.UP * 1.5)


## Knock the character about. A strong shove puts them on the ground for a moment.
func push(impulse: Vector3) -> void:
	if not alive:
		velocity += Vector3(impulse.x, 0.0, impulse.z) * 0.5
		return
	if seated_in != null:
		return
	velocity += Vector3(impulse.x, 0.0, impulse.z)
	if impulse.y > 0.0 and not swimming:
		_vy = maxf(_vy, impulse.y)
		grounded = false
	if impulse.length() > 5.0 and _knock <= 0.0 and anim != null:
		_knock = 2.4
		anim.down_dir = global_basis.inverse() * impulse.normalized()
		anim.down_twist = randf_range(-0.4, 0.4)
		Sfx.play("body_fall", global_position, -8.0)


func die(impulse: Vector3) -> void:
	if not alive:
		return
	alive = false
	health = 0.0
	collision_layer = 0
	_knock = 0.0
	_corpse_t = 0.0
	velocity = Vector3(impulse.x, 0.0, impulse.z) * 0.6
	if anim != null:
		var d := global_basis.inverse() * impulse
		anim.down_dir = Vector3(d.x, 0.0, d.z) if Vector2(d.x, d.z).length() > 0.2 else Vector3.BACK
		anim.down_twist = randf_range(-0.7, 0.7)
	Sfx.play("body_fall", global_position, -6.0)
	died.emit(self)
