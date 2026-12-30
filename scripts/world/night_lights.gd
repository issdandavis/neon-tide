class_name NightLights
extends Node
## Street lighting at night.
##  - bakes a top-down light map from the placed lamps and publishes it as the shader globals
##    nt_lightmap / nt_light_rect, which the static-world shaders sample
##    (see shaders/inc/night_light.gdshaderinc);
##  - keeps a small pool of real omni lights on the lamps nearest the camera; they light only
##    dynamic objects (render layer 2): cars, characters, aircraft, boats.

const TEXEL := 2.0                 # metres per light-map texel
const POOL := 10
const FADE_TIME := 1.2             # seconds a pool of light takes to die with its lamp
const LAYER_DYNAMIC := 2
const DYNAMIC_GROUPS: Array[String] = ["vehicles", "characters", "aircraft", "boats"]

var lamps: Array = []              # [{pos: Vector3 (the lamp head), color: Color, radius: float (m)}]
var light_map: ImageTexture
var _rect := Rect2()
var _level := {}                   # lamp index -> brightness (1 = as baked, 0 = out)
var _fading: Array = []            # [{index, t}] lamps whose pool is dying
var _fade_t := 0.0
var _pool: Array[OmniLight3D] = []
var _t := 0.0
var _scan_t := 0.0


func _ready() -> void:
	for i in POOL:
		var l := OmniLight3D.new()
		l.shadow_enabled = false
		l.light_cull_mask = LAYER_DYNAMIC
		l.omni_attenuation = 1.25
		l.omni_range = 24.0
		l.light_specular = 0.9
		l.visible = false
		add_child(l)
		_pool.append(l)


## Bakes the light map. rect = world-space area (x, z) covered by the map.
func bake(list: Array, rect: Rect2) -> void:
	lamps = list
	_rect = rect
	_level.clear()
	_fading.clear()
	_paint()
	print("NIGHTLIGHTS baked ", int(ceil(rect.size.x / TEXEL)), "x", int(ceil(rect.size.y / TEXEL)),
			" from ", lamps.size(), " lamps")


## Paints every lamp whose pool is still lit into a fresh map.
func _paint() -> void:
	var w := int(ceil(_rect.size.x / TEXEL))
	var h := int(ceil(_rect.size.y / TEXEL))
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.0, 0.0, 0.0, 1.0))
	var blobs := {}
	for i in lamps.size():
		var k := float(_level.get(i, 1.0))
		if k <= 0.0:
			continue
		var l: Dictionary = lamps[i]
		var r: float = l.get("radius", 16.0)
		var c: Color = l.get("color", Color(1.0, 0.78, 0.50))
		if k < 1.0:
			c = Color(c.r * k, c.g * k, c.b * k, 1.0)
		var key := "%d:%s" % [int(r), c.to_html(false)]
		if not blobs.has(key):
			blobs[key] = _blob(r / TEXEL, c)
		var b: Image = blobs[key]
		var p: Vector3 = l["pos"]
		var bx := roundi((p.x - _rect.position.x) / TEXEL - b.get_width() * 0.5)
		var by := roundi((p.z - _rect.position.y) / TEXEL - b.get_height() * 0.5)
		img.blend_rect(b, Rect2i(0, 0, b.get_width(), b.get_height()), Vector2i(bx, by))
	light_map = ImageTexture.create_from_image(img)
	RenderingServer.global_shader_parameter_set(&"nt_lightmap", light_map)
	RenderingServer.global_shader_parameter_set(&"nt_light_rect", Vector4(_rect.position.x, _rect.position.y,
			1.0 / _rect.size.x, 1.0 / _rect.size.y))


## The lamp posts within `radius` metres of `pos` went down: their pools of light die with them.
func dim_lamps_near(pos: Vector3, radius: float) -> void:
	for i in lamps.size():
		var p: Vector3 = lamps[i]["pos"]
		if Vector2(p.x - pos.x, p.z - pos.z).length() <= radius and not _level.has(i):
			_level[i] = 1.0
			_fading.append({"index": i, "t": 0.0})


func _fade(dt: float) -> void:
	var live: Array = []
	for f: Dictionary in _fading:
		var t := float(f["t"]) + dt
		f["t"] = t
		if t >= FADE_TIME:
			_level[int(f["index"])] = 0.0
		else:
			_level[int(f["index"])] = 1.0 - t / FADE_TIME
			live.append(f)
	_fading = live
	_paint()


## A soft round pool of light: colour c with the falloff in the alpha channel.
func _blob(radius_px: float, c: Color) -> Image:
	var n := int(ceil(radius_px)) * 2 + 1
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	var half := n * 0.5
	for y in n:
		for x in n:
			var d := Vector2(x + 0.5 - half, y + 0.5 - half).length() / radius_px
			var a := clampf(1.0 - d * d, 0.0, 1.0)
			img.set_pixel(x, y, Color(c.r, c.g, c.b, a * a))
	return img


func _process(delta: float) -> void:
	if not _fading.is_empty():
		_fade_t += delta
		if _fade_t >= 0.1:
			_fade(_fade_t)
			_fade_t = 0.0
	var night: float = Game.night_factor
	if night < 0.02 or lamps.is_empty():
		for l in _pool:
			l.visible = false
		return
	_scan_t -= delta
	if _scan_t <= 0.0:
		_scan_t = 0.6
		_tag_dynamic()
	_t -= delta
	if _t <= 0.0:
		_t = 0.2
		_assign(night)


## Moves the pooled lights onto the lamps nearest the camera.
func _assign(night: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var c := cam.global_position
	var best: Array = []          # [distance, index], sorted by distance
	var max_d := 75.0
	for i in lamps.size():
		var p: Vector3 = lamps[i]["pos"]
		var d := Vector2(p.x - c.x, p.z - c.z).length()
		if d > max_d or float(_level.get(i, 1.0)) <= 0.0:
			continue
		var k := best.size()
		while k > 0 and best[k - 1][0] > d:
			k -= 1
		if k < POOL:
			best.insert(k, [d, i])
			if best.size() > POOL:
				best.pop_back()
	for k in POOL:
		var l := _pool[k]
		if k >= best.size():
			l.visible = false
			continue
		var lamp: Dictionary = lamps[best[k][1]]
		var p: Vector3 = lamp["pos"]
		var col: Color = lamp.get("color", Color(1.0, 0.78, 0.50))
		l.global_position = p + Vector3(0.0, -0.6, 0.0)
		l.light_color = col
		# fade in with distance so that lights never pop
		var fade := clampf((max_d - float(best[k][0])) / 25.0, 0.0, 1.0)
		l.light_energy = 2.4 * night * fade * float(_level.get(int(best[k][1]), 1.0))
		l.visible = true


## Puts the meshes of dynamic objects on render layer 2 as well, so the pooled lights reach them.
func _tag_dynamic() -> void:
	for g in DYNAMIC_GROUPS:
		for n: Node in get_tree().get_nodes_in_group(g):
			if n.has_meta(&"nt_dyn"):
				continue
			n.set_meta(&"nt_dyn", true)
			for v: Node in n.find_children("*", "VisualInstance3D", true, false):
				(v as VisualInstance3D).layers |= LAYER_DYNAMIC
