extends RigidBody3D
## Shared plumbing for the aircraft module: plane, helicopter and boat.
##
## Owns the rigid body setup (mass, physics layers, groups), the placeholder visuals, the engine
## audio loop and the damage -> crash -> freeze bookkeeping every craft in this module needs.
## Subclasses override the virtual hooks; nothing here references the subclasses.

signal crashed(craft, pos)
signal landed(craft)
signal destroyed(craft)

const SEA_LEVEL := 0.0
const DEFAULT_HEALTH := 1000.0

var spec: Dictionary = {}:
	set(value):
		spec = value
		if _ready_done and not _applying:
			_apply_spec()

var pilot: Node = null
var player_control := false
var engine_on := false
var health := DEFAULT_HEALTH
var max_health := DEFAULT_HEALTH
var rpm := 0.0

var _model: Node3D = null
var _placeholder: MeshInstance3D = null
var _shape: CollisionShape3D = null
var _engine_audio: Node = null
var _dead := false
var _time := 0.0
var _land_timer := 0.0
var _land_reported := false
var _ready_done := false
var _applying := false


func _ready() -> void:
	_setup_body()
	_apply_spec()
	_ready_done = true
	_after_ready()


func _setup_body() -> void:
	collision_layer = Game.LAYER_VEHICLE
	collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE | Game.LAYER_CHARACTER | Game.LAYER_DEBRIS
	max_contacts_reported = 8
	can_sleep = false
	custom_integrator = false
	gravity_scale = 1.0
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = 0.0


## Merge `spec` over `defaults` without bouncing back through the property setter.
func _resolve_spec(defaults: Dictionary) -> void:
	var merged: Dictionary = defaults.duplicate(true)
	for k: Variant in spec.keys():
		merged[k] = spec[k]
	_applying = true
	spec = merged
	_applying = false


## Resolve the spec defaults. Subclasses extend this with their own constants.
func _apply_spec() -> void:
	max_health = _spec_float("health", DEFAULT_HEALTH)
	health = max_health


func _spec_float(key: String, fallback: float) -> float:
	var v: float = spec.get(key, fallback)
	return v


func _spec_string(key: String, fallback: String) -> String:
	var v: String = spec.get(key, fallback)
	return v


func _spec_vec(key: String, fallback: Vector3) -> Vector3:
	var v: Vector3 = spec.get(key, fallback)
	return v


## Hook: called once at the end of _ready(), after the body and spec exist.
func _after_ready() -> void:
	pass


## Hook: per physics frame for non force work (audio). Subclasses override.
func _physics_tick(_dt: float) -> void:
	pass


## Hook: per rendered frame for visuals. Subclasses override.
func _animate(_dt: float) -> void:
	pass


func _physics_process(delta: float) -> void:
	if _dead:
		return
	_time += delta
	_physics_tick(delta)
	_update_engine_audio()


func _process(delta: float) -> void:
	if _dead:
		return
	_animate(delta)


# ---------------------------------------------------------------- visuals

func _make_box(size: Vector3) -> void:
	if _shape == null:
		_shape = CollisionShape3D.new()
		_shape.name = "BodyShape"
		add_child(_shape)
	var box := BoxShape3D.new()
	box.size = size
	_shape.shape = box


func _make_placeholder(size: Vector3, colour: Color) -> void:
	if _placeholder == null:
		_placeholder = MeshInstance3D.new()
		_placeholder.name = "PlaceholderMesh"
		add_child(_placeholder)
	var mesh := BoxMesh.new()
	mesh.size = size
	_placeholder.mesh = mesh
	var mat := StandardMaterial3D.new()
	mat.albedo_color = colour
	mat.metallic = 0.35
	mat.roughness = 0.5
	_placeholder.material_override = mat


## Attach the lead agent's model. The placeholder box is removed.
func set_model(node: Node3D) -> void:
	if node == null:
		return
	if _placeholder != null:
		remove_child(_placeholder)
		_placeholder.queue_free()
		_placeholder = null
	if _model != null and is_instance_valid(_model):
		remove_child(_model)
		_model.queue_free()
	_model = node
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	add_child(node)
	_animate(0.0)


func _find_part(part_name: String) -> Node3D:
	if _model == null:
		return null
	return _model.find_child(part_name, true, false) as Node3D


# ---------------------------------------------------------------- engine audio

func _update_engine_audio() -> void:
	if not engine_on:
		if _engine_audio != null:
			_engine_audio.queue_free()
			_engine_audio = null
		return
	if _engine_audio == null:
		_engine_audio = _start_engine_audio()
	var ap := _engine_audio as AudioStreamPlayer3D
	if ap == null:
		return
	ap.pitch_scale = 0.6 + rpm
	ap.volume_db = linear_to_db(0.10 + 0.90 * rpm) - 7.0
	if not ap.playing and ap.stream != null:
		ap.play()


func _start_engine_audio() -> Node:
	var sound := _spec_string("engine_sound", "")
	if sound == "":
		return null
	var loop := Sfx.make_loop(sound, self)
	var ap := loop as AudioStreamPlayer3D
	if ap != null:
		ap.unit_size = 14.0
		ap.max_distance = 260.0
		if ap.stream != null:
			ap.play()
	return loop


func _stop_engine_audio() -> void:
	if _engine_audio != null:
		_engine_audio.queue_free()
		_engine_audio = null


# ---------------------------------------------------------------- damage

func apply_damage(amount: float, _source: Node, _hit_pos: Vector3, _hit_normal: Vector3, kind: String) -> void:
	if _dead or amount <= 0.0:
		return
	var mult := 1.0
	match kind:
		"bullet", "explosion", "drown":
			mult = 1.0
		"melee":
			mult = 0.15
		"crash":
			mult = 0.8
		"fire":
			mult = 0.5
	health = max(0.0, health - amount * mult)
	if health <= 0.0:
		_destroy()


func is_alive() -> bool:
	return not _dead and health > 0.0


## Hook: health reached zero without an impact.
func _destroy() -> void:
	_crash(global_position)


## Hook: the craft broke apart at `pos`.
func _crash(pos: Vector3, radius := 10.0, damage := 400.0) -> void:
	if _dead:
		return
	_dead = true
	health = 0.0
	crashed.emit(self, pos)
	_explosion_fx(pos, radius, damage)
	_shutdown()
	_freeze_body()


## Used by boats: the same bookkeeping, but the `destroyed` signal instead of `crashed`.
func _break_up(pos: Vector3, radius := 10.0, damage := 400.0) -> void:
	if _dead:
		return
	_dead = true
	health = 0.0
	_destroyed_hook()
	destroyed.emit(self)
	_explosion_fx(pos, radius, damage)
	_shutdown()


## Hook: last chance for a craft to react before its processing stops.
func _destroyed_hook() -> void:
	pass


func _shutdown() -> void:
	engine_on = false
	_stop_engine_audio()
	set_process(false)
	set_physics_process(false)


## Deferred freeze; safe to call from inside _integrate_forces.
func _freeze_body() -> void:
	call_deferred(&"_apply_freeze")


func _apply_freeze() -> void:
	freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	freeze = true


# ---------------------------------------------------------------- helpers

func _splash_fx(pos: Vector3) -> void:
	var fx := get_node_or_null(^"/root/Fx")
	if fx != null and fx.has_method(&"water_splash"):
		fx.call(&"water_splash", pos, 1.6)


func _explosion_fx(pos: Vector3, radius: float, damage: float) -> void:
	var fx := get_node_or_null(^"/root/Fx")
	if fx != null and fx.has_method(&"explosion"):
		fx.call(&"explosion", pos, radius, damage, pilot)


## Sea level plus the swell the boat rides on.
static func water_height(x: float, z: float, t: float) -> float:
	return SEA_LEVEL + 0.12 * sin(0.35 * x + 1.1 * t) + 0.08 * sin(0.27 * z + 0.8 * t)


func _is_world(collider: Object) -> bool:
	var co := collider as CollisionObject3D
	if co == null:
		return false
	return (co.collision_layer & (Game.LAYER_WORLD | Game.LAYER_PROP)) != 0


## Scan this step's contacts. Returns "" when every contact is survivable.
func _contact_break(state: PhysicsDirectBodyState3D, speed: float, hard_impact: float, wall_speed: float) -> String:
	for i in state.get_contact_count():
		var n := state.get_contact_local_normal(i)
		var rel := state.get_contact_local_velocity_at_position(i) - state.get_contact_collider_velocity_at_position(i)
		if absf(rel.dot(n)) > hard_impact:
			return "impact"
		if not _is_world(state.get_contact_collider_object(i)) and speed > wall_speed:
			return "collision"
		if n.dot(Vector3.UP) < 0.55 and speed > wall_speed:
			return "wall"
	return ""


## Track the "wheels down and stopped for a second" landing event.
func _update_landed(dt: float, grounded: bool, speed: float, still_speed: float) -> void:
	if grounded and speed < still_speed:
		_land_timer += dt
		if _land_timer >= 1.0 and not _land_reported:
			_land_reported = true
			landed.emit(self)
	else:
		_land_timer = 0.0
		if _land_reported and not grounded and speed > 6.0:
			_land_reported = false


func _seat_offset(index: int, lateral: float, height: float, forward: float) -> Vector3:
	var x := 0.0
	if index == 1:
		x = lateral
	elif index >= 2:
		x = -lateral * float(index - 1)
	return Vector3(x, height, forward)
