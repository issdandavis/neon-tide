class_name Tex
## Texture loader with flat-colour fallbacks so the game runs even if an asset is missing.

const DIR := "res://assets/textures/"

static var _cache := {}


static func get_tex(tex_name: String, fallback: Color = Color(0.5, 0.5, 0.5, 1.0)) -> Texture2D:
	if _cache.has(tex_name):
		return _cache[tex_name]
	var path := DIR + tex_name + ".png"
	var t: Texture2D
	if ResourceLoader.exists(path):
		t = load(path)
	else:
		var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
		img.fill(fallback)
		t = ImageTexture.create_from_image(img)
	_cache[tex_name] = t
	return t


static func has_tex(tex_name: String) -> bool:
	return ResourceLoader.exists(DIR + tex_name + ".png")
