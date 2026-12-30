class_name CharLook
extends RefCounted
## Appearance of one character: body kind, skin, hair, clothes and accessories.
##
## Applied to a loaded human model through instance shader parameters and layer visibility, so the
## whole city shares a handful of materials. `random()` builds a varied civilian; `role()` builds
## the uniformed or themed looks (police, pilot, beach, crew ...).

const MODEL_DIR := "res://assets/models/characters/"
const SHADER := preload("res://shaders/character.gdshader")

const SKIN: Array[Color] = [
	Color(0.96, 0.80, 0.69), Color(0.91, 0.72, 0.58), Color(0.80, 0.60, 0.45), Color(0.66, 0.46, 0.33),
	Color(0.47, 0.31, 0.22), Color(0.33, 0.21, 0.15), Color(0.22, 0.14, 0.10),
]
const HAIR: Array[Color] = [
	Color(0.05, 0.04, 0.04), Color(0.05, 0.04, 0.04), Color(0.16, 0.10, 0.07), Color(0.30, 0.19, 0.11),
	Color(0.45, 0.31, 0.18), Color(0.78, 0.62, 0.36), Color(0.55, 0.22, 0.10), Color(0.55, 0.55, 0.56),
	Color(0.85, 0.85, 0.83),
]
const HAIR_DYE: Array[Color] = [Color(0.95, 0.35, 0.60), Color(0.15, 0.70, 0.72), Color(0.20, 0.35, 0.90), Color(0.70, 0.25, 0.85)]
const TOPS: Array[Color] = [
	Color(0.93, 0.93, 0.92), Color(0.10, 0.10, 0.11), Color(0.45, 0.46, 0.48), Color(0.12, 0.17, 0.34),
	Color(0.78, 0.12, 0.12), Color(0.95, 0.50, 0.12), Color(0.96, 0.82, 0.22), Color(0.18, 0.55, 0.26),
	Color(0.10, 0.55, 0.58), Color(0.16, 0.36, 0.78), Color(0.48, 0.22, 0.66), Color(0.95, 0.52, 0.68),
	Color(0.84, 0.76, 0.62), Color(0.40, 0.43, 0.24), Color(0.50, 0.10, 0.14), Color(0.55, 0.85, 0.92),
]
const BOTTOMS: Array[Color] = [
	Color(0.16, 0.22, 0.40), Color(0.22, 0.32, 0.52), Color(0.10, 0.11, 0.13), Color(0.62, 0.52, 0.38),
	Color(0.38, 0.39, 0.41), Color(0.28, 0.32, 0.20), Color(0.90, 0.89, 0.86), Color(0.42, 0.26, 0.18),
]
const DRESSES: Array[Color] = [
	Color(0.85, 0.16, 0.22), Color(0.95, 0.75, 0.20), Color(0.20, 0.60, 0.80), Color(0.95, 0.50, 0.70),
	Color(0.15, 0.15, 0.17), Color(0.95, 0.95, 0.92), Color(0.45, 0.20, 0.65), Color(0.10, 0.55, 0.45),
]
const SHOES: Array[Color] = [Color(0.08, 0.08, 0.09), Color(0.92, 0.92, 0.90), Color(0.36, 0.22, 0.13), Color(0.70, 0.12, 0.12), Color(0.40, 0.41, 0.43)]
const HATS: Array[Color] = [Color(0.10, 0.10, 0.12), Color(0.92, 0.92, 0.90), Color(0.78, 0.12, 0.12), Color(0.12, 0.25, 0.55), Color(0.95, 0.75, 0.20)]
const PACKS: Array[Color] = [Color(0.50, 0.10, 0.10), Color(0.10, 0.10, 0.12), Color(0.15, 0.35, 0.60), Color(0.30, 0.42, 0.22), Color(0.85, 0.55, 0.12)]
const HAIR_M: Array[String] = ["hair_short", "hair_short", "hair_short", "hair_short", "hair_afro", "hair_bun", "hair_pony", "hair_long"]
const HAIR_F: Array[String] = ["hair_long", "hair_long", "hair_pony", "hair_pony", "hair_bun", "hair_short", "hair_afro"]

static var _scenes := {}
static var _mats := {}
static var _parts := {}

var kind := "m"
var skin := Color(0.80, 0.60, 0.45)
var hair := Color(0.16, 0.10, 0.07)
var hair_style := "hair_short"
var top := Color(0.93, 0.93, 0.92)
var top2 := Color(0.10, 0.10, 0.11)
var top_pattern := 0.0
var bottom := Color(0.16, 0.22, 0.40)
var bottom_style := "pants_long"
var bottom_pattern := 6.0
var long_sleeves := false
var shirtless := false
var shoes := Color(0.08, 0.08, 0.09)
var hat := ""
var hat_color := Color(0.10, 0.10, 0.12)
var glasses := false
var backpack := false
var pack_color := Color(0.50, 0.10, 0.10)
var height := 1.0
var build := 1.0


static func model(kind_name: String) -> PackedScene:
	if not _scenes.has(kind_name):
		_scenes[kind_name] = load(MODEL_DIR + "human_%s.glb" % kind_name)
	return _scenes[kind_name]


## A varied civilian.
static func random(rng: RandomNumberGenerator) -> CharLook:
	var l := CharLook.new()
	l.kind = "m" if rng.randf() < 0.52 else "f"
	l.skin = SKIN[rng.randi() % SKIN.size()]
	l.hair = HAIR[rng.randi() % HAIR.size()]
	if rng.randf() < 0.05:
		l.hair = HAIR_DYE[rng.randi() % HAIR_DYE.size()]
	var styles: Array[String] = HAIR_M if l.kind == "m" else HAIR_F
	l.hair_style = styles[rng.randi() % styles.size()]
	l.top = TOPS[rng.randi() % TOPS.size()]
	l.top2 = TOPS[rng.randi() % TOPS.size()]
	var pr := rng.randf()
	if pr < 0.22:
		l.top_pattern = 1.0
	elif pr < 0.30:
		l.top_pattern = 2.0
	elif pr < 0.38:
		l.top_pattern = 3.0
	var br := rng.randf()
	if l.kind == "f" and br < 0.38:
		l.bottom_style = "skirt"
		l.bottom = DRESSES[rng.randi() % DRESSES.size()]
		l.top = l.bottom if rng.randf() < 0.6 else TOPS[rng.randi() % TOPS.size()]
		l.top_pattern = 0.0
	elif br < 0.55:
		l.bottom_style = "pants_short"
		l.bottom = BOTTOMS[rng.randi() % BOTTOMS.size()]
	else:
		l.bottom = BOTTOMS[rng.randi() % BOTTOMS.size()]
	l.long_sleeves = rng.randf() < 0.3 and l.bottom_style != "skirt"
	l.shoes = SHOES[rng.randi() % SHOES.size()]
	var hr := rng.randf()
	if hr < 0.14:
		l.hat = "hat_cap"
	elif hr < 0.22:
		l.hat = "hat_beanie"
	if l.hat != "":
		l.hat_color = HATS[rng.randi() % HATS.size()]
	l.glasses = rng.randf() < 0.16
	l.backpack = rng.randf() < 0.14
	l.pack_color = PACKS[rng.randi() % PACKS.size()]
	l.height = rng.randf_range(0.95, 1.05)
	l.build = rng.randf_range(0.94, 1.08)
	return l


## A themed look: "police", "pilot", "beach", "crew", "gang", "tourist", "sport", "rich", "medic".
static func role(rng: RandomNumberGenerator, role_name: String) -> CharLook:
	var l := random(rng)
	l.top_pattern = 0.0
	l.glasses = false
	l.backpack = false
	l.long_sleeves = false
	l.hat = ""
	match role_name:
		"police":
			l.kind = "m" if rng.randf() < 0.7 else "f"
			l.hair_style = "hair_short" if l.kind == "m" else "hair_bun"
			l.top = Color(0.10, 0.14, 0.28)
			l.bottom = Color(0.07, 0.08, 0.13)
			l.bottom_style = "pants_long"
			l.bottom_pattern = 0.0
			l.long_sleeves = true
			l.hat = "hat_police"
			l.hat_color = Color(0.08, 0.10, 0.18)
			l.shoes = Color(0.05, 0.05, 0.06)
			l.build = 1.04
		"pilot":
			l.top = Color(0.94, 0.94, 0.94)
			l.bottom = Color(0.08, 0.10, 0.18)
			l.bottom_style = "pants_long"
			l.bottom_pattern = 0.0
			l.long_sleeves = true
			l.hat = "hat_cap"
			l.hat_color = Color(0.08, 0.10, 0.18)
			l.shoes = Color(0.06, 0.06, 0.07)
			l.glasses = rng.randf() < 0.5
		"beach":
			l.shirtless = l.kind == "m" or rng.randf() < 0.4
			if not l.shirtless:
				l.top = Color(0.95, 0.55, 0.65) if rng.randf() < 0.5 else Color(0.20, 0.75, 0.80)
				l.top_pattern = 1.0
				l.top2 = Color(0.95, 0.95, 0.92)
			l.bottom_style = "pants_short"
			l.bottom = [Color(0.95, 0.45, 0.20), Color(0.15, 0.70, 0.75), Color(0.95, 0.85, 0.25), Color(0.90, 0.90, 0.88), Color(0.85, 0.20, 0.45)][rng.randi() % 5]
			l.bottom_pattern = 0.0
			l.shoes = Color(0.92, 0.92, 0.90)
			l.hair_style = "hair_afro" if l.kind == "m" and rng.randf() < 0.2 else l.hair_style
		"crew":
			l.top = Color(0.96, 0.45, 0.08)
			l.top_pattern = 2.0
			l.top2 = Color(0.82, 0.84, 0.20)
			l.bottom = Color(0.14, 0.16, 0.20)
			l.bottom_style = "pants_long"
			l.long_sleeves = true
			l.hat = "hat_cap"
			l.hat_color = Color(0.96, 0.80, 0.12)
			l.shoes = Color(0.20, 0.15, 0.10)
		"gang":
			var c: Color = [Color(0.45, 0.12, 0.62), Color(0.92, 0.75, 0.10), Color(0.10, 0.50, 0.22)][rng.randi() % 3]
			l.top = c
			l.top_pattern = 0.0
			l.bottom = Color(0.09, 0.09, 0.10)
			l.bottom_style = "pants_long"
			l.long_sleeves = true
			l.hat = "hat_cap" if rng.randf() < 0.6 else "hat_beanie"
			l.hat_color = c
			l.shoes = Color(0.92, 0.92, 0.90)
			l.glasses = rng.randf() < 0.3
		"tourist":
			l.top_pattern = 3.0
			l.top = Color(0.95, 0.90, 0.80)
			l.top2 = Color(0.85, 0.30, 0.25)
			l.bottom_style = "pants_short"
			l.bottom = Color(0.80, 0.72, 0.55)
			l.hat = "hat_cap"
			l.hat_color = Color(0.92, 0.92, 0.90)
			l.backpack = true
			l.shoes = Color(0.92, 0.92, 0.90)
			l.glasses = rng.randf() < 0.6
		"sport":
			l.top = [Color(0.95, 0.25, 0.20), Color(0.15, 0.55, 0.90), Color(0.95, 0.85, 0.20), Color(0.20, 0.75, 0.45)][rng.randi() % 4]
			l.top_pattern = 0.0
			l.bottom_style = "pants_short"
			l.bottom = Color(0.10, 0.10, 0.12)
			l.bottom_pattern = 0.0
			l.shoes = Color(0.95, 0.95, 0.95)
			l.build = 0.96
		"rich":
			l.top = Color(0.95, 0.95, 0.93)
			l.top_pattern = 0.0
			l.bottom = Color(0.86, 0.80, 0.66)
			l.bottom_style = "pants_long"
			l.bottom_pattern = 0.0
			l.long_sleeves = true
			l.shoes = Color(0.45, 0.28, 0.15)
			l.glasses = rng.randf() < 0.7
		"medic":
			l.top = Color(0.95, 0.95, 0.95)
			l.top_pattern = 2.0
			l.top2 = Color(0.85, 0.12, 0.12)
			l.bottom = Color(0.12, 0.22, 0.42)
			l.bottom_style = "pants_long"
			l.long_sleeves = true
	return l


## Show the chosen layers and colour every surface of a freshly loaded model.  Instance shader
## parameters belong to the mesh instance (one value per uniform, whatever the surface), so every
## surface becomes its own MeshInstance3D; that costs the same number of draw calls.
func apply(model_root: Node3D) -> void:
	model_root.scale = Vector3(build, height, build)
	for node in model_root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var layer := String(mi.name)
		var show := _layer_visible(layer)
		mi.visible = false
		if not show or mi.mesh == null:
			continue
		var parent := mi.get_parent()
		for s in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(s)
			var mname := String(src.resource_name) if src != null else ""
			var part := MeshInstance3D.new()
			part.name = "%s_%s" % [layer, mname]
			part.mesh = _part_mesh(kind, layer, s, mi.mesh)
			part.skin = mi.skin
			part.skeleton = mi.skeleton
			parent.add_child(part)
			part.set_surface_override_material(0, _material(mname))
			_paint(part, mname)
		mi.free()


## Single-surface copy of one surface of an imported mesh (built once per model kind).
static func _part_mesh(kind_name: String, layer: String, s: int, mesh: Mesh) -> Mesh:
	var key := "%s/%s/%d" % [kind_name, layer, s]
	if _parts.has(key):
		return _parts[key]
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(mesh.surface_get_primitive_type(s), mesh.surface_get_arrays(s))
	_parts[key] = am
	return am


func _layer_visible(layer: String) -> bool:
	match layer:
		"body":
			return true
		"pants_long", "pants_short", "skirt":
			return layer == bottom_style
		"sleeves":
			return long_sleeves and not shirtless
		"collar":
			return not shirtless
		"glasses":
			return glasses
		"backpack":
			return backpack
		"hat_cap", "hat_beanie", "hat_police":
			return layer == hat
	if layer.begins_with("hair"):
		return layer == hair_style
	return false


static func _material(mname: String) -> ShaderMaterial:
	if _mats.has(mname):
		return _mats[mname]
	var m := ShaderMaterial.new()
	m.shader = SHADER
	var noise := Tex.get_tex("noise_rgba")
	if noise != null:
		m.set_shader_parameter("noise_tex", noise)
	_mats[mname] = m
	return m


func _paint(mi: MeshInstance3D, mname: String) -> void:
	match mname:
		"skin":
			mi.set_instance_shader_parameter(&"tint", skin)
			mi.set_instance_shader_parameter(&"pattern", 5.0)
			mi.set_instance_shader_parameter(&"rough", 0.56)
			mi.set_instance_shader_parameter(&"rim", 0.38)
		"shirt":
			if shirtless:
				mi.set_instance_shader_parameter(&"tint", skin)
				mi.set_instance_shader_parameter(&"pattern", 5.0)
				mi.set_instance_shader_parameter(&"rough", 0.56)
				mi.set_instance_shader_parameter(&"rim", 0.38)
			else:
				mi.set_instance_shader_parameter(&"tint", top)
				mi.set_instance_shader_parameter(&"tint2", top2)
				mi.set_instance_shader_parameter(&"pattern", top_pattern)
				mi.set_instance_shader_parameter(&"pattern_scale", 1.22 if top_pattern == 2.0 else 1.0)
				mi.set_instance_shader_parameter(&"rough", 0.86)
				mi.set_instance_shader_parameter(&"rim", 0.30)
		"under":
			mi.set_instance_shader_parameter(&"tint", Color(0.09, 0.09, 0.11))
			mi.set_instance_shader_parameter(&"rough", 0.8)
		"pants":
			mi.set_instance_shader_parameter(&"tint", bottom)
			mi.set_instance_shader_parameter(&"pattern", bottom_pattern)
			mi.set_instance_shader_parameter(&"rough", 0.82)
			mi.set_instance_shader_parameter(&"rim", 0.28)
		"dress":
			mi.set_instance_shader_parameter(&"tint", bottom)
			mi.set_instance_shader_parameter(&"rough", 0.8)
			mi.set_instance_shader_parameter(&"rim", 0.32)
		"shoes":
			mi.set_instance_shader_parameter(&"tint", shoes)
			mi.set_instance_shader_parameter(&"rough", 0.42)
			mi.set_instance_shader_parameter(&"gloss", 0.5)
		"sole":
			mi.set_instance_shader_parameter(&"tint", shoes.lerp(Color(0.90, 0.90, 0.88), 0.55))
			mi.set_instance_shader_parameter(&"rough", 0.6)
		"hair":
			mi.set_instance_shader_parameter(&"tint", hair)
			mi.set_instance_shader_parameter(&"pattern", 4.0)
			mi.set_instance_shader_parameter(&"rim", 0.45)
		"brow":
			mi.set_instance_shader_parameter(&"tint", hair.darkened(0.25))
			mi.set_instance_shader_parameter(&"rough", 0.7)
		"eye_white":
			mi.set_instance_shader_parameter(&"tint", Color(0.90, 0.90, 0.88))
			mi.set_instance_shader_parameter(&"rough", 0.3)
			mi.set_instance_shader_parameter(&"rim", 0.0)
		"eye":
			mi.set_instance_shader_parameter(&"tint", Color(0.02, 0.02, 0.02))
			mi.set_instance_shader_parameter(&"rough", 0.08)
			mi.set_instance_shader_parameter(&"gloss", 1.0)
			mi.set_instance_shader_parameter(&"rim", 0.0)
		"mouth":
			mi.set_instance_shader_parameter(&"tint", skin.darkened(0.42).lerp(Color(0.55, 0.12, 0.12), 0.45))
			mi.set_instance_shader_parameter(&"rough", 0.45)
			mi.set_instance_shader_parameter(&"rim", 0.0)
		"hat":
			mi.set_instance_shader_parameter(&"tint", hat_color)
			mi.set_instance_shader_parameter(&"pattern", 6.0)
			mi.set_instance_shader_parameter(&"rough", 0.78)
		"accent":
			mi.set_instance_shader_parameter(&"tint", Color(0.92, 0.76, 0.26))
			mi.set_instance_shader_parameter(&"rough", 0.32)
			mi.set_instance_shader_parameter(&"metallic", 0.85)
		"glasses":
			mi.set_instance_shader_parameter(&"tint", Color(0.02, 0.02, 0.03))
			mi.set_instance_shader_parameter(&"rough", 0.06)
			mi.set_instance_shader_parameter(&"gloss", 1.0)
			mi.set_instance_shader_parameter(&"rim", 0.0)
		"pack":
			mi.set_instance_shader_parameter(&"tint", pack_color)
			mi.set_instance_shader_parameter(&"pattern", 6.0)
			mi.set_instance_shader_parameter(&"rough", 0.75)
