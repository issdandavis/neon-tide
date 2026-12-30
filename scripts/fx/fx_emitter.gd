extends Node3D
## Persistent fire / smoke emitter (burning wreck, smoke column). Emits for
## `duration` seconds, then stops, lets the last particles die and frees itself.

const FxMat := preload("res://scripts/fx/fx_mat.gd")

var _emit: GPUParticles3D
var _light: OmniLight3D
var _duration := 6.0
var _life := 1.0
var _elapsed := 0.0
var _energy := 0.0
var _phase := 0.0


## Build the particle system from a spec dictionary (see Fx.SPECS).
func build(spec: Dictionary, size: float, seconds: float, light_color: Color, energy: float) -> void:
	name = "FxEmitter"
	_duration = maxf(seconds, 0.05)
	_life = float(spec.get("life", 1.0))
	_energy = energy
	_emit = GPUParticles3D.new()
	_emit.amount = int(spec.get("amount", 16))
	_emit.lifetime = _life
	_emit.one_shot = false
	_emit.emitting = true
	_emit.local_coords = false
	_emit.explosiveness = 0.0
	_emit.fixed_fps = 0
	_emit.visibility_aabb = AABB(Vector3(-10.0, -6.0, -10.0), Vector3(20.0, 20.0, 20.0))
	_emit.process_material = FxMat.particle_material(spec)
	_emit.draw_pass_1 = FxMat.quad_mesh()
	_emit.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_emit)
	if energy > 0.0:
		_light = OmniLight3D.new()
		_light.shadow_enabled = false
		_light.light_color = light_color
		_light.light_energy = energy
		_light.omni_range = 9.0 * maxf(size, 0.4)
		_light.position = Vector3(0.0, 0.6, 0.0)
		add_child(_light)
	scale = Vector3.ONE * maxf(size, 0.05)
	set_process(true)


func _process(delta: float) -> void:
	_elapsed += delta
	var fade := 1.0
	if _elapsed > _duration:
		fade = clampf(1.0 - (_elapsed - _duration) / 0.6, 0.0, 1.0)
		if _emit != null and _emit.emitting:
			_emit.emitting = false
	if _light != null:
		_phase += delta * 13.0
		var flick := 0.78 + 0.22 * sin(_phase) * sin(_phase * 0.61)
		_light.light_energy = _energy * fade * flick
	if _elapsed >= _duration + _life + 0.75:
		queue_free()
