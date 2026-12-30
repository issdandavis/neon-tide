extends RefCounted
## Material, mesh and particle-material factories shared by the FX pools.
## Everything is unshaded and vertex coloured so a pooled quad can be tinted per burst.

static var _quad: QuadMesh
static var _box: BoxMesh
static var _ring: TorusMesh


static func quad_mesh() -> QuadMesh:
	if _quad == null:
		var q := QuadMesh.new()
		q.size = Vector2(1.0, 1.0)
		_quad = q
	return _quad


static func box_mesh() -> BoxMesh:
	if _box == null:
		var b := BoxMesh.new()
		b.size = Vector3(1.0, 1.0, 1.0)
		_box = b
	return _box


## Thin flat ring (shock wave) lying in the XZ plane.
static func ring_mesh() -> TorusMesh:
	if _ring == null:
		var t := TorusMesh.new()
		t.inner_radius = 0.86
		t.outer_radius = 1.0
		t.rings = 32
		t.ring_segments = 6
		_ring = t
	return _ring


## Unshaded quad material for pooled sprites and particles.
static func quad_material(tex_name: String, additive: bool, billboard: bool = true) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	m.vertex_color_use_as_albedo = true
	if tex_name != "":
		m.albedo_texture = Tex.get_tex(tex_name)
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES if billboard else BaseMaterial3D.BILLBOARD_DISABLED
	m.billboard_keep_scale = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_receive_shadows = true
	m.disable_ambient_light = true
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	return m


## Lit material for solid props (rocket body, debris chunks).
static func solid(color: Color, roughness: float = 0.65, metallic: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = roughness
	m.metallic = metallic
	return m


static func gradient_tex(colors: Array, offsets: Array = []) -> GradientTexture1D:
	var g := Gradient.new()
	var cols := PackedColorArray()
	for c: Color in colors:
		cols.append(c)
	g.colors = cols
	if not offsets.is_empty():
		var offs := PackedFloat32Array()
		for o: float in offsets:
			offs.append(o)
		g.offsets = offs
	var t := GradientTexture1D.new()
	t.gradient = g
	t.use_hdr = true
	return t


## Build the process material described by a spec dictionary (see Fx.SPECS).
static func particle_material(spec: Dictionary) -> ParticleProcessMaterial:
	var m := ParticleProcessMaterial.new()
	m.direction = Vector3(0.0, 1.0, 0.0)
	m.spread = float(spec.get("spread", 45.0))
	m.initial_velocity_min = float(spec.get("vel_min", 1.0))
	m.initial_velocity_max = float(spec.get("vel_max", 3.0))
	m.gravity = spec.get("gravity", Vector3(0.0, -9.0, 0.0))
	m.scale_min = float(spec.get("scale_min", 0.1))
	m.scale_max = float(spec.get("scale_max", 0.2))
	m.damping_min = float(spec.get("damping", 0.0))
	m.damping_max = m.damping_min + float(spec.get("damping_jitter", 0.0))
	m.angular_velocity_min = float(spec.get("spin", 0.0))
	m.angular_velocity_max = float(spec.get("spin", 0.0))
	m.lifetime_randomness = float(spec.get("life_jitter", 0.2))
	m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	m.emission_sphere_radius = float(spec.get("emit_radius", 0.05))
	m.color_ramp = gradient_tex(spec.get("colors", []), spec.get("offsets", []))
	m.particle_flag_inherit_emitter_scale = true
	return m
