class_name CameraRig
extends Node3D
## Third-person camera: mouse orbit on foot with an over-the-shoulder aim view, a chase camera for
## cars, boats and aircraft that widens its lens with speed, a slow orbit for the title screen and
## a free camera for photo mode. The camera never clips through buildings.

enum Mode { FOOT, VEHICLE, CRAFT, RIDE, ORBIT, FREE }

const HEAD := 1.55

var cam: Camera3D
var mode := Mode.FOOT
var target: Node3D
var yaw := 0.0                     ## heading of the view, 0 looks along -Z, positive turns left
var pitch := -0.12                 ## positive looks up
var dist := 3.6
var fov := 68.0
var shoulder := 0.55
var aim_point := Vector3.ZERO      ## world point under the crosshair
var aim_point_valid := false
var orbit_center := Vector3.ZERO
var orbit_radius := 9.0
var orbit_height := 2.4
var orbit_speed := 0.12
var ride_dist := 5.2                ## RIDE: camera distance behind the seat
var ride_first_person := false     ## RIDE: camera inside the cabin, at the head
var orbit_angle := 0.0
var trauma := 0.0
var aiming := false
var look_back := false

var _pivot := Vector3.ZERO
var _pivot_ready := false
var _idle := 9.0
var _dist_now := 3.6
var _fov_now := 68.0
var _t := 0.0
var _free_pos := Vector3.ZERO
var _ray := PhysicsRayQueryParameters3D.new()
var _aim_ray := PhysicsRayQueryParameters3D.new()


func _ready() -> void:
	top_level = true
	cam = Camera3D.new()
	cam.near = 0.12
	cam.far = 7000.0
	cam.fov = fov
	cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	add_child(cam)
	cam.make_current()
	Game.camera = cam
	Game.camera_shake.connect(_on_shake)


func _on_shake(strength: float, pos: Vector3) -> void:
	var d := cam.global_position.distance_to(pos) if cam != null else 0.0
	trauma = minf(1.0, maxf(trauma, strength * clampf(1.0 - d / 70.0, 0.0, 1.0)))


## Follow another node (the vehicle the player is in); the pivot snaps to the new target.
func set_target(node: Node3D) -> void:
	if node != target:
		target = node
		_pivot_ready = false


func set_mode(m: Mode) -> void:
	if m == mode:
		return
	if m == Mode.FREE and cam != null:
		_free_pos = cam.global_position
	mode = m
	_idle = 9.0


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventMouseMotion) or Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		return
	if Game.hud != null and Game.hud.is_menu_open():
		return
	var mm := event as InputEventMouseMotion
	var s := 0.0024 * float(Game.settings["mouse_sens"]) * (0.62 if aiming else 1.0)
	yaw = wrapf(yaw - mm.relative.x * s, -PI, PI)
	var dy := mm.relative.y * s * (-1.0 if Game.settings["invert_y"] else 1.0)
	pitch = clampf(pitch - dy, -1.25, 1.2)
	_idle = 0.0


func _process(delta: float) -> void:
	_t += delta
	_idle += delta
	trauma = maxf(0.0, trauma - delta * 1.7)
	if cam == null:
		return
	if mode == Mode.ORBIT:
		orbit_angle += orbit_speed * delta
		cam.global_position = orbit_center + Vector3(cos(orbit_angle) * orbit_radius, orbit_height, sin(orbit_angle) * orbit_radius)
		cam.look_at(orbit_center + Vector3.UP * 1.0, Vector3.UP)
		cam.fov = 52.0
		return
	if mode == Mode.FREE:
		_free_fly(delta)
		return
	if target == null or not is_instance_valid(target):
		return
	var xf := target.get_global_transform_interpolated()
	var speed := 0.0
	var want_fov := fov
	var want_dist := dist
	var head := HEAD
	var follow := 30.0
	var side := shoulder
	match mode:
		Mode.FOOT:
			if aiming:
				want_dist = 1.75
				want_fov = 48.0
				side = 0.62
		Mode.VEHICLE:
			var rb := target as RigidBody3D
			speed = rb.linear_velocity.length() if rb != null else 0.0
			var heading := Util.yaw_from_dir(-xf.basis.z)
			if look_back:
				heading += PI
			if _idle > 1.5 or look_back:
				yaw = Util.damp_angle(yaw, heading, 4.2, delta)
				pitch = Util.damp(pitch, -0.17, 2.5, delta)
			want_dist = 6.3 + clampf(speed * 0.04, 0.0, 2.8)
			want_fov = 62.0 + 17.0 * Util.sstep(12.0, 62.0, speed)
			head = 0.85
			follow = 13.0
			side = 0.0
		Mode.CRAFT:
			var rb := target as RigidBody3D
			speed = rb.linear_velocity.length() if rb != null else 0.0
			var nose := -xf.basis.z
			var flat := Vector3(nose.x, 0.0, nose.z)
			if flat.length() < 0.35 and rb != null:
				flat = Vector3(rb.linear_velocity.x, 0.0, rb.linear_velocity.z)
			if flat.length() < 0.35:
				flat = Vector3.FORWARD
			var heading := Util.yaw_from_dir(flat.normalized())
			if look_back:
				heading += PI
			if _idle > 2.0 or look_back:
				yaw = Util.damp_angle(yaw, heading, 2.6, delta)
				pitch = Util.damp(pitch, -0.20, 2.0, delta)
			want_dist = 10.0 + clampf(speed * 0.09, 0.0, 9.0) + _craft_extra()
			want_fov = 64.0 + 12.0 * Util.sstep(20.0, 90.0, speed)
			head = 1.3 + _craft_extra() * 0.12
			follow = 7.0
			side = 0.0
		Mode.RIDE:
			# a sightseeing ride: free look around the cabin, a slow drift when the mouse rests
			if _idle > 5.0:
				yaw = wrapf(yaw + 0.03 * delta, -PI, PI)
			want_dist = -0.45 if ride_first_person else ride_dist
			want_fov = 75.0 if ride_first_person else 60.0
			head = 0.62
			follow = 60.0
			side = 0.0
	var want_pivot := xf.origin + Vector3.UP * head
	if not _pivot_ready:
		_pivot = want_pivot
		_pivot_ready = true
	_pivot = Util.damp_v3(_pivot, want_pivot, follow, delta)
	var cp := cos(pitch)
	var fwd := Vector3(-sin(yaw) * cp, sin(pitch), -cos(yaw) * cp)
	var right := Vector3(cos(yaw), 0.0, -sin(yaw))
	var from := _pivot + right * side
	var to := from - fwd * want_dist
	# keep the camera out of walls: pull in at once, ease back out (a ride is in the open air)
	var free_d := want_dist
	var space := get_world_3d().direct_space_state
	if mode != Mode.RIDE:
		_ray.from = from
		_ray.to = to + (to - from).normalized() * 0.3
		_ray.collision_mask = Game.LAYER_WORLD
		var hit := space.intersect_ray(_ray)
		if not hit.is_empty():
			free_d = clampf(from.distance_to(hit["position"] as Vector3) - 0.3, 0.45, want_dist)
	if free_d < _dist_now:
		_dist_now = free_d
	else:
		_dist_now = lerpf(_dist_now, free_d, 1.0 - exp(-delta * 6.0))
	_fov_now = lerpf(_fov_now, want_fov, 1.0 - exp(-delta * 7.0))
	cam.fov = _fov_now
	cam.global_position = from - fwd * _dist_now
	cam.look_at(cam.global_position + fwd, Vector3.UP)
	if trauma > 0.0:
		var a := trauma * trauma
		cam.rotate_object_local(Vector3.FORWARD, (sin(_t * 37.0) + sin(_t * 23.0 + 1.7)) * 0.02 * a)
		cam.global_position += cam.global_basis * Vector3(sin(_t * 47.0) + sin(_t * 31.0 + 1.3), sin(_t * 41.0 + 2.1) + sin(_t * 29.0), 0.0) * 0.05 * a
	# what the crosshair is on
	var cf := -cam.global_basis.z
	_aim_ray.from = cam.global_position + cf * maxf(_dist_now, 1.0)
	_aim_ray.to = cam.global_position + cf * 500.0
	_aim_ray.collision_mask = Game.LAYER_WORLD | Game.LAYER_VEHICLE | Game.LAYER_CHARACTER
	if target is CollisionObject3D:
		_aim_ray.exclude = [(target as CollisionObject3D).get_rid()]
	var ah := space.intersect_ray(_aim_ray)
	aim_point_valid = not ah.is_empty()
	aim_point = (ah["position"] as Vector3) if aim_point_valid else _aim_ray.to


func _craft_extra() -> float:
	if target != null and target.get("spec") is Dictionary:
		var k := String((target.get("spec") as Dictionary).get("kind", ""))
		if k == "jet" or k == "prop":
			return 6.0
		if k == "heli":
			return 3.5
	return 0.0


func _free_fly(delta: float) -> void:
	if Game.hud != null and Game.hud.is_menu_open():
		return
	var iv := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var up := Input.get_action_strength("jump") - Input.get_action_strength("throttle_down")
	var sp := 6.0 if not Input.is_action_pressed("sprint") else 24.0
	var cp := cos(pitch)
	var fwd := Vector3(-sin(yaw) * cp, sin(pitch), -cos(yaw) * cp)
	var right := Vector3(cos(yaw), 0.0, -sin(yaw))
	_free_pos += (fwd * -iv.y + right * iv.x + Vector3.UP * up) * sp * delta
	cam.global_position = _free_pos
	cam.look_at(_free_pos + fwd, Vector3.UP)
	cam.fov = lerpf(cam.fov, fov, 1.0 - exp(-delta * 8.0))
