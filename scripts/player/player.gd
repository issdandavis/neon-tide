class_name Player
extends Character
## The player: reads the input, handles weapons, enters and leaves cars, boats and aircraft,
## and reports its state to the HUD.

signal entered_vehicle(vehicle: Node3D)
signal exited_vehicle(vehicle: Node3D)
signal weapon_changed(weapon: Weapon)

const WEAPON_IDS: Array[String] = ["fists", "pistol", "smg", "rifle", "shotgun", "rpg"]
## How much the seated body is shrunk so the head stays under the roof.
const SEAT_SCALE := {"sport": 0.80, "sedan": 0.88, "hatch": 0.88, "suv": 0.94, "pickup": 0.94, "van": 0.96, "taxi": 0.88, "police": 0.88}
const INTERACT_RANGE := 3.4
## Below this the player has left the map (nothing in the world lies under the sea floor) and is
## put back on the last spot where they stood on land.
const FALL_OUT_Y := -30.0
const SAFE_EVERY := 0.25

var current_vehicle: Node3D
var ride: Node = null              ## a non-vehicle thing the player sits in (the Ferris wheel)
var rig: CameraRig
var stamina := 1.0
var weapons: Array[Weapon] = []
## Which of the six weapons the player carries: fists and a pistol from the start.
var owned: Array[bool] = [true, true, false, false, false, false]
var weapon_index := 0
var district := ""
var controls_enabled := true

var _near: Node3D
var _near_use: Node3D
var _near_t := 0.0
var _reload_t := 0.0
var _district_t := 0.0
var _regen_t := 0.0
var _safe_pos := Vector3.ZERO
var _safe_yaw := 0.0
var _safe_t := 0.0
var _has_safe := false


func _ready() -> void:
	super._ready()
	is_player = true
	corpse_time = 0.0
	add_to_group(&"player")
	Game.player = self
	for id: String in WEAPON_IDS:
		weapons.append(Weapon.create(id))
	set_weapon(weapons[0])
	rig = CameraRig.new()
	rig.name = "CameraRig"
	rig.target = self
	add_child(rig)


func _physics_process(delta: float) -> void:
	_watch_fall(delta)
	if alive and controls_enabled and not _menu_open():
		_read_input(delta)
	else:
		wish_speed = 0.0
		if current_vehicle is Vehicle:
			var car := current_vehicle as Vehicle
			car.throttle_in = 0.0
			car.steer_in = 0.0
			car.horn_on = false
	super._physics_process(delta)


func _process(delta: float) -> void:
	super._process(delta)
	if weapon != null:
		if weapon.is_reloading():
			_reload_t += delta
			anim.reload = clampf(_reload_t / maxf(weapon.reload_time, 0.05), 0.0, 1.0)
		else:
			_reload_t = 0.0
			anim.reload = 0.0
	if rig != null:
		rig.aiming = aiming and current_vehicle == null
		rig.look_back = Input.is_action_pressed("look_back") and not _menu_open()
	if alive:
		# stamina and slow regeneration out of trouble
		var sprinting := wish_speed > JOG_SPEED + 0.2 and current_vehicle == null
		stamina = clampf(stamina + delta * (-0.11 if sprinting else 0.16), 0.0, 1.0)
		if health < max_health * 0.5:
			_regen_t += delta
			if _regen_t > 6.0:
				health = minf(max_health * 0.5, health + delta * 3.0)
		else:
			_regen_t = 0.0
		_district_t -= delta
		if _district_t <= 0.0:
			_district_t = 0.5
			_update_district()
			_update_near()


func _menu_open() -> bool:
	return Game.hud != null and Game.hud.is_menu_open()


## Remembers where the player last stood on land and puts them back there if they have fallen out
## of the world. With the sea floor in place this only fires after a glitch, and the log line says
## where it happened.
func _watch_fall(delta: float) -> void:
	var p := global_position
	if p.y < FALL_OUT_Y:
		_recover_from_fall(p)
		return
	if not grounded or swimming or in_water:
		return
	_safe_t -= delta
	if _safe_t > 0.0:
		return
	_safe_t = SAFE_EVERY
	var main: Variant = Game.main
	var lay: Variant = main.get("layout") if main != null else null
	if lay == null or float(lay.height_at(p.x, p.z)) > 0.0:
		_safe_pos = p
		_safe_yaw = facing
		_has_safe = true


func _recover_from_fall(fell_at: Vector3) -> void:
	if not _has_safe:
		return
	if current_vehicle != null:
		exit_vehicle()
	if ride != null:
		end_ride(_safe_pos, _safe_yaw)
	teleport(_safe_pos, _safe_yaw)
	if Game.hud != null:
		Game.hud.hint("Back on solid ground", 2.5)
	print("FALL OUT: the player left the world at ", fell_at, " and was put back at ", _safe_pos)


func _read_input(delta: float) -> void:
	if LearnBridge.active:
		LearnBridge.apply_to_player(self, delta)
		return
	if ride != null:
		# sitting in a ride: nothing to steer, F gets off, C changes the view
		wish_dir = Vector3.ZERO
		wish_speed = 0.0
		aiming = false
		face_dir = Vector3.ZERO
		if Input.is_action_just_pressed("interact") and is_instance_valid(ride) and ride.has_method("interact"):
			ride.call("interact", self)
		if Input.is_action_just_pressed("camera_mode"):
			rig.ride_first_person = not rig.ride_first_person
		return
	if current_vehicle != null:
		_drive(current_vehicle)
		if Input.is_action_just_pressed("interact"):
			exit_vehicle()
		return
	var iv := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var fwd := Util.forward_from_yaw(rig.yaw)
	var right := Vector3(-fwd.z, 0.0, fwd.x)
	wish_dir = right * iv.x - fwd * iv.y
	if wish_dir.length() > 1.0:
		wish_dir = wish_dir.normalized()
	var moving := wish_dir.length() > 0.1
	var want_aim := Input.is_action_pressed("aim")
	var firing := Input.is_action_pressed("fire")
	var sprint := Input.is_action_pressed("sprint") and moving and stamina > 0.03 and not want_aim
	if sprint:
		stamina = maxf(0.0, stamina - delta * 0.11)
		wish_speed = SPRINT_SPEED
	else:
		wish_speed = WALK_SPEED if want_aim else JOG_SPEED * clampf(iv.length(), 0.0, 1.0)
	aiming = want_aim and not swimming
	# aim where the crosshair points
	var origin := get_aim_origin()
	var cam_fwd := -rig.cam.global_basis.z
	var ap := rig.aim_point if rig.aim_point_valid else origin + cam_fwd * 200.0
	var ad := ap - origin
	if ad.length() < 1.5 or ad.normalized().dot(cam_fwd) < 0.3:
		ad = cam_fwd
	if aiming or (firing and weapon != null and weapon.kind != "melee"):
		face_dir = Vector3(cam_fwd.x, 0.0, cam_fwd.z).normalized()
		if aiming:
			aim_dir = ad.normalized()
	else:
		face_dir = Vector3.ZERO
		if weapon != null and weapon.kind != "melee":
			aim_dir = (facing_dir() * 0.8 + cam_fwd * 0.2).normalized()
		else:
			aim_dir = facing_dir()
	if Input.is_action_just_pressed("jump") and grounded and not swimming:
		jump_requested = true
	if firing and weapon != null and (weapon.auto or Input.is_action_just_pressed("fire")):
		fire()
	if Input.is_action_just_pressed("reload") and weapon != null:
		weapon.start_reload()
	_select_weapon()
	if Input.is_action_just_pressed("interact"):
		if _near != null and is_instance_valid(_near):
			enter_vehicle(_near)
		elif not _use_interactable() and Game.hud != null:
			Game.hud.hint("", 0.0)


func facing_dir() -> Vector3:
	return Util.forward_from_yaw(facing)


func _select_weapon() -> void:
	var idx := -1
	for i in WEAPON_IDS.size():
		if Input.is_action_just_pressed("weapon_%d" % (i + 1)) and owned[i]:
			idx = i
	var step := 0
	if Input.is_action_just_pressed("weapon_next"):
		step = 1
	elif Input.is_action_just_pressed("weapon_prev"):
		step = -1
	if step != 0:
		idx = weapon_index
		for k in owned.size():
			idx = (idx + step + owned.size()) % owned.size()
			if owned[idx]:
				break
	if idx >= 0 and idx != weapon_index and owned[idx]:
		weapon_index = idx
		set_weapon(weapons[idx])
		weapon_changed.emit(weapon)


func has_weapon(id: String) -> bool:
	var i := WEAPON_IDS.find(id)
	return i >= 0 and owned[i]


## Hand the player a weapon. Returns true when it was new; one already carried only gets ammo
## (two magazines when no amount is given).
func give_weapon(id: String, ammo := 0) -> bool:
	var i := WEAPON_IDS.find(id)
	if i < 0:
		return false
	var w := weapons[i]
	if owned[i]:
		w.add_ammo(ammo if ammo > 0 else w.mag_size * 2)
		return false
	owned[i] = true
	w.add_ammo(ammo)
	return true


## Back to fists and a pistol (arrested).
func reset_loadout() -> void:
	for i in owned.size():
		owned[i] = i < 2
	weapon_index = 0
	set_weapon(weapons[0])
	weapon_changed.emit(weapon)


func _drive(v: Node3D) -> void:
	if v is Vehicle:
		var car := v as Vehicle
		car.throttle_in = Input.get_action_strength("move_forward") - Input.get_action_strength("move_back")
		car.steer_in = Input.get_action_strength("move_left") - Input.get_action_strength("move_right")
		car.brake_in = 0.0
		car.handbrake_in = Input.is_action_pressed("handbrake")
		car.horn_on = Input.is_action_pressed("horn")
		if Input.is_action_just_pressed("lights"):
			car.toggle_lights()
		if Input.is_action_just_pressed("radio_next"):
			Sfx.radio_next()
		anim.steer = car.steer_in


# ------------------------------------------------------------------ vehicles

func _update_near() -> void:
	_near = null
	_near_use = null
	if current_vehicle != null or ride != null:
		return
	var best := INTERACT_RANGE
	var p := global_position
	for group: String in ["vehicles", "aircraft", "boats"]:
		for n: Node in get_tree().get_nodes_in_group(group):
			var n3 := n as Node3D
			if n3 == null or not n3.has_method("get_exit_position"):
				continue
			if n3.has_method("is_alive") and not bool(n3.call("is_alive")):
				continue
			var d := minf(p.distance_to(n3.global_position), p.distance_to(n3.call("get_exit_position")) + 0.6)
			if d < best:
				best = d
				_near = n3
	# other things that answer to F (the Ferris wheel): the first one that offers itself
	for n: Node in get_tree().get_nodes_in_group("interactables"):
		var n3 := n as Node3D
		if n3 == null or not n3.has_method("interact_prompt"):
			continue
		if String(n3.call("interact_prompt", self)) != "":
			_near_use = n3
			break
	if Game.hud != null and not _menu_open():
		if _near != null:
			var nm := _vehicle_name(_near)
			var occupied := _near.get("driver") != null or _near.get("pilot") != null
			if _near is Vehicle and occupied:
				Game.hud.hint("F  Steal the %s" % nm, 0.6)
			elif _near is Vehicle:
				Game.hud.hint("F  Drive the %s" % nm, 0.6)
			else:
				Game.hud.hint("F  Board the %s" % nm, 0.6)
		elif _near_use != null:
			Game.hud.hint(String(_near_use.call("interact_prompt", self)), 0.6)
		else:
			Game.hud.hint("", 0.0)


## F on something that is not a vehicle: the first interactable that offers itself.
func _use_interactable() -> bool:
	for n: Node in get_tree().get_nodes_in_group("interactables"):
		var n3 := n as Node3D
		if n3 == null or not n3.has_method("interact") or not n3.has_method("interact_prompt"):
			continue
		if String(n3.call("interact_prompt", self)) != "":
			n3.call("interact", self)
			return true
	return false


func _vehicle_name(v: Node3D) -> String:
	var spec: Variant = v.get("spec")
	if spec is Dictionary:
		return String((spec as Dictionary).get("name", "vehicle"))
	return String(v.name)


func enter_vehicle(v: Node3D) -> void:
	if current_vehicle != null or not alive:
		return
	current_vehicle = v
	_near = null
	aiming = false
	wish_speed = 0.0
	wish_dir = Vector3.ZERO
	if v is Vehicle:
		var car := v as Vehicle
		var main: Variant = Game.main
		if main != null and main.get("traffic") != null:
			main.get("traffic").release(car)
		var old: Node = car.driver
		car.ai_controlled = false
		car.set_driver(self)
		if old != null and old != self and old.has_method("on_carjack"):
			old.call("on_carjack", car, self)
		sit(car, car.get_seat_transform(0), float(SEAT_SCALE.get(car.vehicle_id, 0.9)))
		anim.wheel = Vector3(0.0, 0.30, -0.44)
		anim.seat_legs = Vector2(0.32, 0.62)
		anim.seat_recline = 0.22
		if not car.destroyed.is_connected(_on_vehicle_destroyed):
			car.destroyed.connect(_on_vehicle_destroyed)
		rig.set_target(car)
		rig.set_mode(CameraRig.Mode.VEHICLE)
	else:
		v.set("pilot", self)
		v.set("player_control", true)
		v.set("engine_on", true)
		sit(v, v.call("get_seat_transform", 0), 0.9)
		anim.wheel = Vector3(0.0, 0.34, -0.46)
		anim.seat_legs = Vector2(0.30, 0.60)
		anim.seat_recline = 0.12
		rig.set_target(v)
		rig.set_mode(CameraRig.Mode.CRAFT)
	Sfx.play("car_door", v.global_position, -4.0)
	if Game.hud != null:
		Game.hud.hint("", 0.0)
	entered_vehicle.emit(v)


func exit_vehicle() -> void:
	var v := current_vehicle
	if v == null:
		return
	current_vehicle = null
	var pos := global_position
	var yaw := facing
	var speed := 0.0
	var body := v as RigidBody3D
	if body != null:
		speed = body.linear_velocity.length()
	if v is Vehicle:
		var car := v as Vehicle
		pos = car.get_exit_position()
		yaw = Util.yaw_from_dir(-car.global_basis.z)
		car.throttle_in = 0.0
		car.steer_in = 0.0
		car.horn_on = false
		car.set_driver(null)
	else:
		pos = v.call("get_exit_position")
		yaw = Util.yaw_from_dir(-v.global_basis.z)
		v.set("player_control", false)
		v.set("engine_on", false)
		v.set("pilot", null)
	stand_up(pos, yaw)
	rig.set_target(self)
	if speed > 5.0:
		# bailing out of a moving vehicle hurts
		apply_damage(minf((speed - 5.0) * 2.5, 60.0), v, pos, Vector3.UP, "crash")
		push(body.linear_velocity * 0.5 + Vector3.UP * 2.0)
	rig.set_mode(CameraRig.Mode.FOOT)
	Sfx.play("car_door", pos, -4.0)
	exited_vehicle.emit(v)


## Sit in something that is not a vehicle (the Ferris wheel): the camera orbits the seat.
func begin_ride(ride_node: Node, seat: Node3D, fit := 0.9) -> void:
	ride = ride_node
	_near = null
	_near_use = null
	aiming = false
	wish_speed = 0.0
	wish_dir = Vector3.ZERO
	sit(seat, seat.global_transform, fit)
	anim.wheel = Vector3(0.0, 0.02, -0.36)
	anim.seat_legs = Vector2(0.47, 0.50)
	anim.seat_recline = 0.08
	rig.ride_first_person = false
	rig.set_target(seat)
	rig.set_mode(CameraRig.Mode.RIDE)
	rig.yaw = PI * 0.5
	rig.pitch = -0.05
	if Game.hud != null:
		Game.hud.hint("", 0.0)


## Back on their feet after a ride.
func end_ride(world_pos: Vector3, yaw: float) -> void:
	ride = null
	stand_up(world_pos, yaw)
	rig.set_target(self)
	rig.set_mode(CameraRig.Mode.FOOT)
	rig.yaw = yaw
	Sfx.play("car_door", world_pos, -6.0, 1.15)


func _on_vehicle_destroyed(v: Node) -> void:
	if v == current_vehicle:
		exit_vehicle()
		apply_damage(70.0, v, global_position, Vector3.UP, "explosion")


## Back on your feet after dying.
func respawn(pos: Vector3, yaw: float) -> void:
	if seated_in != null:
		stand_up(global_position, facing)
	ride = null
	alive = true
	health = max_health
	armor = 0.0
	collision_layer = Game.LAYER_CHARACTER
	anim.down = 0.0
	anim.land = 0.0
	model.position = Vector3.ZERO
	teleport(pos, yaw)
	stamina = 1.0


func _update_district() -> void:
	var main: Variant = Game.main
	if main == null:
		return
	var layout: Variant = main.get("layout")
	if layout == null:
		return
	var p := global_position
	district = String(layout.district_at(p.x, p.z))
	if district != "" and district != Game.get_meta(&"last_district", ""):
		Game.set_meta(&"last_district", district)
		Game.district_changed.emit(district)


# ------------------------------------------------------------------ HUD

func get_view_yaw() -> float:
	if rig != null:
		return rig.yaw
	return facing


func get_hud_state() -> Dictionary:
	var st := {
		"health": health, "max_health": max_health, "armor": armor, "stamina": stamina, "dead": not alive,
		"in_vehicle": current_vehicle != null, "speed_kmh": 0.0, "vehicle_name": "", "vehicle_health": 1.0,
		"weapon_id": "", "weapon_name": "", "ammo_mag": 0, "ammo_reserve": 0, "weapon_icon": 0,
		"aiming": aiming and current_vehicle == null, "wanted": Game.wanted, "money": Game.money,
		"clock": Game.clock_text(), "district": district, "radio": Sfx.radio_station_name(),
		"fps": int(Engine.get_frames_per_second()),
	}
	if weapon != null:
		st["weapon_id"] = weapon.id
		st["weapon_name"] = weapon.display_name
		st["weapon_icon"] = weapon.icon_id
		st["ammo_mag"] = weapon.mag_ammo
		st["ammo_reserve"] = weapon.reserve_ammo
	var v := current_vehicle
	if v != null and is_instance_valid(v):
		st["vehicle_name"] = _vehicle_name(v)
		var rb := v as RigidBody3D
		if rb != null:
			st["speed_kmh"] = rb.linear_velocity.length() * 3.6
		var h: Variant = v.get("health")
		var mh: Variant = v.get("max_health")
		if h is float and mh is float and float(mh) > 0.0:
			st["vehicle_health"] = clampf(float(h) / float(mh), 0.0, 1.0)
	return st
