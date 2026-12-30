class_name PropMats
extends RefCounted
## Shared material swaps for the lead agent's Blender models (assets/models/**).
## The models use material names as a contract: "glow" (interior lights, lamp lenses), "neon",
## "light_red", "light_yellow", "light_green", "light_white" (always-on lamps), "glass" (clear,
## double-sided), "ad" (a billboard face that is lit at night), "tint" (per-instance colour from a
## MultiMesh), "signal" (traffic lamps, see shaders/signal.gdshader), "water", and the vegetation
## names "bark_palm", "bark_tree", "shrub", "frond", "leaves" (wind sway). Every other named
## material becomes a generic lit prop material that receives the baked street lighting.

const NIGHT_SHADER := preload("res://shaders/emissive_night.gdshader")
const AD_SHADER := preload("res://shaders/ad_night.gdshader")
const PROP_SHADER := preload("res://shaders/prop.gdshader")
const FOLIAGE_SHADER := preload("res://shaders/foliage.gdshader")
const SIGNAL_SHADER := preload("res://shaders/signal.gdshader")
const WATER_SHADER := preload("res://shaders/prop_water.gdshader")
const TEXT_SHADER := preload("res://shaders/neon_text.gdshader")
const WHEEL_SHADER := preload("res://shaders/wheel_lights.gdshader")
const CINEMA_SHADER := preload("res://shaders/cinema.gdshader")
const CAR_WINDOW_SHADER := preload("res://shaders/car_window.gdshader")

const PLAIN: Array[String] = ["pole", "steel", "dark", "concrete", "wood", "white", "yellow", "red",
		"blue", "green", "orange", "accent", "accent2", "rubber", "wall", "wood_dark", "sail", "hull_navy",
		"hull_red"]
const TEXTURED: Array[String] = ["stop", "bark_palm", "bark_tree"]
const FOLIAGE: Array[String] = ["shrub", "frond", "leaves"]

static var _cache := {}
static var _meshes := {}


## A flat material whose emission follows the day / night cycle.
static func glow(tint: Color, day: float, night: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = NIGHT_SHADER
	m.set_shader_parameter("tint", tint)
	m.set_shader_parameter("day_energy", day)
	m.set_shader_parameter("night_energy", night)
	return m


## A generic lit prop material (street lighting at night).
static func prop(color: Color, rough: float, metal: float, tex: Texture2D = null, instance_color := false) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = PROP_SHADER
	m.set_shader_parameter("albedo_color", color)
	m.set_shader_parameter("roughness", rough)
	m.set_shader_parameter("metallic", metal)
	if tex != null:
		m.set_shader_parameter("albedo_tex", tex)
		m.set_shader_parameter("use_tex", 1.0)
	if instance_color:
		m.set_shader_parameter("use_instance_color", 1.0)
	return m


## A wind-swayed, alpha-cut foliage material.
static func foliage(tex: Texture2D, sway: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = FOLIAGE_SHADER
	m.set_shader_parameter("albedo_tex", tex)
	m.set_shader_parameter("sway", sway)
	return m


## The replacement for a model material, or null when it stays as imported.
static func swap(src: BaseMaterial3D) -> Material:
	if src == null:
		return null
	var nm := src.resource_name
	if nm == "ad":
		var key := "ad:" + str(src.albedo_texture.get_instance_id() if src.albedo_texture != null else 0)
		if not _cache.has(key):
			var a := ShaderMaterial.new()
			a.shader = AD_SHADER
			a.set_shader_parameter("tex", src.albedo_texture)
			_cache[key] = a
		return _cache[key]
	if _cache.has(nm):
		return _cache[nm]
	var out: Material = null
	if nm.begins_with("text"):
		# cut-out lettering (assets/textures/text): glows in its own colour at night
		var tm := ShaderMaterial.new()
		tm.shader = TEXT_SHADER
		tm.set_shader_parameter("tex", src.albedo_texture)
		var tint := Color(1.0, 0.30, 0.55)
		if nm.contains("diner"):
			tint = Color(1.0, 0.24, 0.16)
		elif nm.contains("gasolina") or nm.contains("marina") or nm.contains("metro"):
			tint = Color(0.25, 0.90, 1.0)
		tm.set_shader_parameter("tint", tint)
		return tm
	if PLAIN.has(nm):
		out = prop(src.albedo_color, src.roughness, src.metallic)
	elif TEXTURED.has(nm):
		out = prop(Color(1.0, 1.0, 1.0), src.roughness, 0.0, src.albedo_texture)
	elif FOLIAGE.has(nm):
		out = foliage(src.albedo_texture, 0.30 if nm == "frond" else 0.16)
	else:
		match nm:
			"glow":
				out = glow(Color(1.0, 0.86, 0.62), 0.7, 3.4)
			"neon":
				out = glow(Color(1.0, 0.22, 0.50), 0.5, 4.2)
			"light_red":
				out = glow(Color(1.0, 0.06, 0.05), 1.5, 6.0)
			"light_yellow":
				out = glow(Color(1.0, 0.72, 0.05), 1.5, 6.0)
			"light_green":
				out = glow(Color(0.06, 1.0, 0.25), 1.5, 6.0)
			"light_white":
				out = glow(Color(1.0, 0.95, 0.85), 1.5, 6.0)
			"glass":
				var g := StandardMaterial3D.new()
				g.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				g.albedo_color = Color(0.04, 0.09, 0.13, 0.42)
				g.roughness = 0.05
				g.metallic = 0.0
				g.metallic_specular = 0.8
				g.cull_mode = BaseMaterial3D.CULL_DISABLED
				out = g
			"car_window":
				var cw := ShaderMaterial.new()
				cw.shader = CAR_WINDOW_SHADER
				out = cw
			"window_lit":
				out = glow(Color(1.0, 0.80, 0.56), 0.30, 1.15)
			"sign_white":
				out = glow(Color(0.93, 0.93, 0.90), 0.0, 0.5)
			"wheel_neon":
				var wl := ShaderMaterial.new()
				wl.shader = WHEEL_SHADER
				out = wl
			"screen":
				# the drive-in screen: a looping trailer, see shaders/cinema.gdshader
				var cm := ShaderMaterial.new()
				cm.shader = CINEMA_SHADER
				cm.set_shader_parameter("title_tex", load("res://assets/textures/text/neon_tide.png"))
				cm.set_shader_parameter("slide_a", load("res://assets/textures/ads/verano_nights.png"))
				cm.set_shader_parameter("slide_b", load("res://assets/textures/ads/neon_tide.png"))
				out = cm
			"tint":
				out = prop(Color(1.0, 1.0, 1.0), src.roughness, 0.0, null, true)
			"signal":
				var s := ShaderMaterial.new()
				s.shader = SIGNAL_SHADER
				out = s
			"water":
				var wm := ShaderMaterial.new()
				wm.shader = WATER_SHADER
				wm.set_shader_parameter("noise_tex", Tex.get_tex("noise_rgba", Color(0.5, 0.5, 0.5, 0.5)))
				out = wm
	if out != null:
		_cache[nm] = out
	return out


## Swaps the named materials of every mesh under root (per-instance overrides).
static func fix(root: Node) -> void:
	var list: Array[Node] = root.find_children("*", "MeshInstance3D", true, false)
	if root is MeshInstance3D:
		list.append(root)
	for n: Node in list:
		var mi := n as MeshInstance3D
		var mesh := mi.mesh
		if mesh == null:
			continue
		for i in mesh.get_surface_count():
			var m := swap(mesh.surface_get_material(i) as BaseMaterial3D)
			if m != null:
				mi.set_surface_override_material(i, m)


## A copy of mesh with the named materials swapped (cached per mesh), for use in a MultiMesh.
static func fixed_mesh(mesh: Mesh) -> Mesh:
	if mesh == null:
		return null
	var key := mesh.get_instance_id()
	if _meshes.has(key):
		return _meshes[key]
	var out := mesh.duplicate() as Mesh
	for i in out.get_surface_count():
		var m := swap(out.surface_get_material(i) as BaseMaterial3D)
		if m != null:
			out.surface_set_material(i, m)
	_meshes[key] = out
	return out
