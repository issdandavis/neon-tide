class_name Balloons
extends Node3D
## Hot-air balloons drifting over San Verano.
##
## Each balloon follows a slow loop around a home point and fires its burner for a few seconds at
## random intervals; at night the burner lights the envelope from inside. The model is one mesh;
## shaders/balloon.gdshader reads the colours from UV.x and takes the three gore colours, the
## burner level and the night factor as uniforms.

const MODEL := preload("res://assets/models/props/balloon.glb")
const SHADER := preload("res://shaders/balloon.gdshader")

## home point (x, altitude, z), loop radius, loop time in seconds, palette, band height (0 = none)
const SPOTS := [
	[Vector3(-1050.0, 140.0, -900.0), 110.0, 420.0, 0, 0.0],   # Colinas del Sol
	[Vector3(-20.0, 110.0, -520.0), 90.0, 380.0, 1, 0.52],    # the bay
	[Vector3(-1100.0, 100.0, 260.0), 90.0, 460.0, 2, 0.0],    # Puerto Viejo
	[Vector3(520.0, 120.0, -700.0), 100.0, 400.0, 3, 0.44],   # Isla Norte
	[Vector3(780.0, 90.0, 480.0), 80.0, 360.0, 4, 0.0],       # the lighthouse
	[Vector3(-300.0, 130.0, 760.0), 90.0, 440.0, 5, 0.58],    # the airport
	[Vector3(-900.0, 115.0, 100.0), 100.0, 410.0, 6, 0.0],    # Barrio Coral
	[Vector3(-560.0, 190.0, -560.0), 70.0, 500.0, 7, 0.48],   # above the towers
]
const PALETTES := [
	[Color(0.86, 0.13, 0.10), Color(0.97, 0.82, 0.20), Color(0.95, 0.95, 0.92)],
	[Color(0.08, 0.36, 0.74), Color(0.96, 0.96, 0.94), Color(0.98, 0.55, 0.10)],
	[Color(0.10, 0.55, 0.36), Color(0.98, 0.86, 0.25), Color(0.92, 0.30, 0.55)],
	[Color(0.55, 0.16, 0.62), Color(0.98, 0.78, 0.18), Color(0.10, 0.62, 0.70)],
	[Color(0.96, 0.45, 0.08), Color(0.12, 0.12, 0.14), Color(0.98, 0.90, 0.30)],
	[Color(0.10, 0.50, 0.80), Color(0.98, 0.98, 0.98), Color(0.90, 0.12, 0.20)],
	[Color(0.92, 0.20, 0.45), Color(0.98, 0.98, 0.96), Color(0.20, 0.30, 0.70)],
	[Color(0.95, 0.75, 0.12), Color(0.75, 0.10, 0.12), Color(0.96, 0.96, 0.92)],
]

var _items: Array = []
var _rng := RandomNumberGenerator.new()


func build() -> void:
	var src := MODEL.instantiate()
	var mesh: Mesh = null
	for n: Node in src.find_children("*", "MeshInstance3D", true, false):
		mesh = (n as MeshInstance3D).mesh
		break
	src.free()
	if mesh == null:
		push_warning("Balloons: no mesh in " + MODEL.resource_path)
		return
	_rng.seed = 20261214
	for i in SPOTS.size():
		var spot: Array = SPOTS[i]
		var pal: Array = PALETTES[int(spot[3])]
		var mat := ShaderMaterial.new()
		mat.shader = SHADER
		mat.set_shader_parameter("col_a", pal[0])
		mat.set_shader_parameter("col_b", pal[1])
		mat.set_shader_parameter("col_c", pal[2])
		mat.set_shader_parameter("band", float(spot[4]))
		var inst := MeshInstance3D.new()
		inst.name = "Balloon%d" % i
		inst.mesh = mesh
		inst.material_override = mat
		inst.extra_cull_margin = 30.0
		add_child(inst)
		_items.append({
			"node": inst, "mat": mat, "home": spot[0], "radius": float(spot[1]), "period": float(spot[2]),
			"phase": _rng.randf() * TAU, "bob": _rng.randf() * TAU, "yaw": _rng.randf() * TAU,
			"spin": _rng.randf_range(-0.06, 0.06), "t": _rng.randf() * 100.0,
			"burn": 0.0, "burning": false, "burn_t": _rng.randf_range(1.0, 12.0),
		})
	_update(0.0)


func count() -> int:
	return _items.size()


func _process(delta: float) -> void:
	_update(delta)


func _update(delta: float) -> void:
	var night: float = Game.night_factor
	for it: Dictionary in _items:
		var t: float = float(it["t"]) + delta
		it["t"] = t
		var home: Vector3 = it["home"]
		var r: float = it["radius"]
		var w: float = TAU / float(it["period"])
		var a: float = float(it["phase"]) + w * t
		var p := home + Vector3(cos(a) * r, sin(t * 0.16 + float(it["bob"])) * 3.0 + sin(a * 2.0) * 4.0,
				sin(a) * r * 0.7)
		var vel := Vector3(-sin(a) * r * w, 0.0, cos(a) * r * 0.7 * w)
		var basis := Basis(Vector3.UP, float(it["yaw"]) + t * float(it["spin"]))
		# lean a little with the direction of travel
		var lean := vel.normalized().cross(Vector3.UP)
		if lean.length_squared() > 0.0001:
			basis = Basis(lean.normalized(), 0.035) * basis
		(it["node"] as Node3D).global_transform = Transform3D(basis, p)
		it["burn_t"] = float(it["burn_t"]) - delta
		if float(it["burn_t"]) <= 0.0:
			it["burning"] = not bool(it["burning"])
			it["burn_t"] = _rng.randf_range(2.5, 5.0) if bool(it["burning"]) else _rng.randf_range(7.0, 22.0)
		var target := 1.0 if bool(it["burning"]) else 0.0
		var b: float = move_toward(float(it["burn"]), target, delta * 2.5)
		it["burn"] = b
		var flick := 0.85 + 0.15 * sin(t * 31.0) * sin(t * 17.3)
		(it["mat"] as ShaderMaterial).set_shader_parameter("burn", b * flick)
		(it["mat"] as ShaderMaterial).set_shader_parameter("night", night)
