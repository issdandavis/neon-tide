class_name UiKit
extends RefCounted
## Shared visual language of the NEON TIDE interface: palette, type, styleboxes,
## baked textures and vector icon builders. Everything is drawn, nothing relies
## on symbol glyphs or the default Godot theme.

# ---------------------------------------------------------------- palette

const C_TEXT := Color(0.949, 0.961, 0.980, 1.0)
const C_DIM := Color(0.949, 0.961, 0.980, 0.70)
const C_FAINT := Color(0.949, 0.961, 0.980, 0.40)
const C_CYAN := Color(0.208, 0.878, 1.0)
const C_MAGENTA := Color(1.0, 0.239, 0.545)
const C_AMBER := Color(1.0, 0.702, 0.278)
const C_MONEY := Color(0.420, 0.890, 0.420)
const C_HEALTH := Color(0.357, 0.890, 0.490)
const C_HEALTH_LOW := Color(1.0, 0.298, 0.322)
const C_ARMOR := Color(0.302, 0.639, 1.0)
const C_PANEL := Color(0.031, 0.039, 0.063, 0.72)
const C_PANEL_SOLID := Color(0.031, 0.039, 0.063, 0.93)
const C_PANEL_HI := Color(0.075, 0.098, 0.145, 0.88)
const C_PANEL_LO := Color(0.016, 0.020, 0.031, 0.80)
const C_SHADOW := Color(0.0, 0.0, 0.0, 0.55)
const C_HAIR := Color(1.0, 1.0, 1.0, 0.10)
const C_HAIR_HI := Color(1.0, 1.0, 1.0, 0.20)
const C_WATER := Color(0.031, 0.078, 0.145, 1.0)
const C_LAND := Color(0.086, 0.149, 0.157, 1.0)

# ---------------------------------------------------------------- type

const F_HEAVY := "heavy"
const F_SEMI := "semibold"
const F_MED := "medium"
const F_REG := "regular"

const FONT_PATHS := {
	"heavy": "res://assets/fonts/FiraSans-Heavy.ttf",
	"semibold": "res://assets/fonts/FiraSans-SemiBold.ttf",
	"medium": "res://assets/fonts/FiraSans-Medium.ttf",
	"regular": "res://assets/fonts/FiraSans-Regular.ttf",
}

static var _fonts := {}
static var _spaced := {}
static var _tex_cache := {}
static var _box_cache := {}


## Base font by role, cached. Falls back to the engine font when an asset is missing.
static func font(kind := F_REG) -> Font:
	if _fonts.has(kind):
		return _fonts[kind]
	var f: Font = null
	var path: String = FONT_PATHS.get(kind, FONT_PATHS["regular"])
	if ResourceLoader.exists(path):
		f = load(path) as Font
	if f == null:
		f = ThemeDB.fallback_font
	_fonts[kind] = f
	return f


## Font with tracking (letter spacing) baked in, the signature look of the game.
static func spaced(kind: String, px: int) -> Font:
	var key := "%s:%d" % [kind, px]
	if _spaced.has(key):
		return _spaced[key]
	var fv := FontVariation.new()
	fv.base_font = font(kind)
	fv.spacing_glyph = px
	_spaced[key] = fv
	return fv


static func text_width(f: Font, text: String, px: int) -> float:
	if f == null or text.is_empty():
		return 0.0
	return f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x


## Draw a single line. `pos` is the anchor baseline: align 0 = left edge,
## 1 = centre, 2 = right edge. A soft black drop shadow keeps text legible
## over the bright 3D world.
static func draw_text(ci: CanvasItem, f: Font, pos: Vector2, text: String, px: int, col: Color,
		align := 0, shadow := true) -> void:
	if f == null or text.is_empty() or col.a <= 0.003:
		return
	var x := pos.x
	if align != 0:
		var w := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
		if align == 1:
			x -= w * 0.5
		else:
			x -= w
	if shadow:
		var sh := Color(0.0, 0.0, 0.0, 0.55 * col.a)
		ci.draw_string(f, Vector2(x + 1.0, pos.y + 2.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, px, sh)
	ci.draw_string(f, Vector2(x, pos.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, px, col)


## Small caps label: tracked, dim, used above numbers and in legends.
static func draw_caps(ci: CanvasItem, pos: Vector2, text: String, px: int, col: Color, align := 0) -> void:
	draw_text(ci, spaced(F_MED, max(1, int(px * 0.16))), pos, text.to_upper(), px, col, align)


# ---------------------------------------------------------------- styleboxes

static func box(bg: Color, radius := 10, border_col := Color(0, 0, 0, 0), border_w := 1) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(radius)
	sb.corner_detail = 8
	sb.anti_aliasing = true
	sb.border_color = border_col
	sb.set_border_width_all(border_w)
	return sb


## The standard glass panel: near black, 1 px hairline, soft drop shadow.
static func panel_box(alpha := 0.72, radius := 12, shadow := true, border_col := C_HAIR) -> StyleBoxFlat:
	var key := "panel:%.2f:%d:%s:%s" % [alpha, radius, shadow, border_col.to_html()]
	if _box_cache.has(key):
		return _box_cache[key]
	var c := Color(0.031, 0.039, 0.063, alpha)
	var sb := box(c, radius, border_col, 1)
	if shadow:
		sb.shadow_color = Color(0.0, 0.0, 0.0, 0.38)
		sb.shadow_size = 16
		sb.shadow_offset = Vector2(0.0, 6.0)
	_box_cache[key] = sb
	return sb


## Cyan accented frame, used for the focused/pressed states of menu buttons.
static func button_styles(accent := C_CYAN, radius := 10) -> Dictionary:
	var normal := panel_box(0.72, radius, false)
	normal.content_margin_left = 20.0
	normal.content_margin_right = 20.0
	normal.content_margin_top = 12.0
	normal.content_margin_bottom = 12.0
	var hover := box(C_PANEL_HI, radius, Color(accent.r, accent.g, accent.b, 0.55), 1)
	hover.border_width_left = 3
	hover.content_margin_left = 18.0
	hover.content_margin_right = 20.0
	hover.content_margin_top = 12.0
	hover.content_margin_bottom = 12.0
	hover.shadow_color = Color(accent.r, accent.g, accent.b, 0.16)
	hover.shadow_size = 10
	var pressed := box(Color(0.05, 0.12, 0.16, 0.94), radius, Color(accent.r, accent.g, accent.b, 0.85), 2)
	pressed.content_margin_left = 21.0
	pressed.content_margin_right = 20.0
	pressed.content_margin_top = 13.0
	pressed.content_margin_bottom = 12.0
	var focus := box(Color(0.0, 0.0, 0.0, 0.0), radius, Color(accent.r, accent.g, accent.b, 0.90), 1)
	focus.draw_center = false
	focus.expand_margin_left = 3.0
	focus.expand_margin_right = 3.0
	focus.expand_margin_top = 3.0
	focus.expand_margin_bottom = 3.0
	return {"normal": normal, "hover": hover, "pressed": pressed, "focus": focus}


## A fully dressed menu button: Fira Medium with tracking, custom styleboxes,
## hover/click sound.
static func make_button(text: String, accent := C_CYAN, px := 20) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_override("font", spaced(F_MED, 1))
	b.add_theme_font_size_override("font_size", px)
	b.add_theme_constant_override("outline_size", 0)
	b.add_theme_color_override("font_color", C_TEXT)
	b.add_theme_color_override("font_hover_color", Color(1.0, 1.0, 1.0, 1.0))
	b.add_theme_color_override("font_pressed_color", accent)
	b.add_theme_color_override("font_focus_color", Color(1.0, 1.0, 1.0, 1.0))
	var st := button_styles(accent)
	for key: String in st:
		b.add_theme_stylebox_override(key, st[key])
	b.mouse_entered.connect(func() -> void: play_hover())
	b.pressed.connect(func() -> void: play_click())
	return b


static func play_hover() -> void:
	Sfx.play_ui("ui_hover", -9.0, 1.02)


static func play_click() -> void:
	Sfx.play_ui("ui_click", -4.0, 1.0)


# ---------------------------------------------------------------- baked textures

## Radial vignette: transparent centre, opaque corners. Tinted at draw time.
static func vignette_tex() -> Texture2D:
	if _tex_cache.has("vignette"):
		return _tex_cache["vignette"]
	var n := 192
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var u := (float(x) + 0.5) / float(n) * 2.0 - 1.0
			var v := (float(y) + 0.5) / float(n) * 2.0 - 1.0
			var d := sqrt(u * u + v * v)
			var a := clampf((d - 0.42) / 0.62, 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a))
	var t := ImageTexture.create_from_image(img)
	_tex_cache["vignette"] = t
	return t


## Vertical gradient strip (top colour -> bottom colour), stretch it anywhere.
static func vgrad_tex(top: Color, bottom: Color) -> Texture2D:
	var key := "vgrad:%s:%s" % [top.to_html(true), bottom.to_html(true)]
	if _tex_cache.has(key):
		return _tex_cache[key]
	var steps := 96
	var img := Image.create(4, steps, false, Image.FORMAT_RGBA8)
	for y in steps:
		var t := float(y) / float(steps - 1)
		var c := top.lerp(bottom, t)
		for x in 4:
			img.set_pixel(x, y, c)
	var tex := ImageTexture.create_from_image(img)
	_tex_cache[key] = tex
	return tex


## Soft round dot, used for glows and bullet dots.
static func dot_tex() -> Texture2D:
	if _tex_cache.has("dot"):
		return _tex_cache["dot"]
	var n := 64
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var u := (float(x) + 0.5) / float(n) * 2.0 - 1.0
			var v := (float(y) + 0.5) / float(n) * 2.0 - 1.0
			var d := clampf(1.0 - sqrt(u * u + v * v), 0.0, 1.0)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, d * d))
	var t := ImageTexture.create_from_image(img)
	_tex_cache["dot"] = t
	return t


# ---------------------------------------------------------------- shapes / icons

static func star(center: Vector2, r_out: float, r_in: float, points := 5, phase := -PI * 0.5) -> PackedVector2Array:
	var out := PackedVector2Array()
	var n: int = max(3, points)
	for i in n * 2:
		var a := phase + float(i) * PI / float(n)
		var r := r_out if i % 2 == 0 else r_in
		out.append(center + Vector2(cos(a), sin(a)) * r)
	return out


static func ring(center: Vector2, radius: float, segs := 40, phase := 0.0) -> PackedVector2Array:
	var out := PackedVector2Array()
	var n: int = max(3, segs)
	for i in n:
		var a := phase + TAU * float(i) / float(n)
		out.append(center + Vector2(cos(a), sin(a)) * radius)
	return out


static func rect_poly(c: Vector2, hx: float, hy: float) -> PackedVector2Array:
	return PackedVector2Array([
		c + Vector2(-hx, -hy), c + Vector2(hx, -hy), c + Vector2(hx, hy), c + Vector2(-hx, hy)
	])


## Upward pointing player arrow of the given height.
static func arrow_up(h: float) -> PackedVector2Array:
	var w := h * 0.62
	return PackedVector2Array([
		Vector2(0.0, -h * 0.55), Vector2(w * 0.5, h * 0.42), Vector2(0.0, h * 0.18), Vector2(-w * 0.5, h * 0.42)
	])


static func blip_shape(kind: String, s: float) -> PackedVector2Array:
	match kind:
		"police", "enemy", "hostile":
			return PackedVector2Array([
				Vector2(0.0, -s), Vector2(s, 0.0), Vector2(0.0, s), Vector2(-s, 0.0)
			])
		"mission", "objective":
			return star(Vector2.ZERO, s, s * 0.45, 4)
		_:
			return ring(Vector2.ZERO, s * 0.85, 8)


static func blip_color(kind: String) -> Color:
	match kind:
		"police", "enemy", "hostile":
			return C_MAGENTA
		"mission", "objective", "pickup":
			return C_AMBER
		"vehicle", "car", "boat", "aircraft":
			return C_CYAN
		"shop", "property", "safehouse":
			return C_MONEY
		"ped", "npc":
			return Color(0.85, 0.90, 1.0, 0.9)
		_:
			return C_TEXT


## Weapon silhouettes as a set of filled rectangles, unit box is +-1.
## icon 0 fists, 1 pistol, 2 smg, 3 rifle, 4 shotgun, 5 launcher.
static func weapon_icon(icon: int, s: float) -> Array:
	var parts := []
	match icon:
		0:
			parts.append(ring(Vector2(0.0, 0.05), 0.55 * s, 10))
			parts.append(rect_poly(Vector2(0.0, 0.55) * s, 0.42 * s, 0.22 * s))
		1:
			parts.append(rect_poly(Vector2(-0.12, -0.30) * s, 0.62 * s, 0.13 * s))
			parts.append(rect_poly(Vector2(0.34, -0.02) * s, 0.15 * s, 0.30 * s))
			parts.append(rect_poly(Vector2(0.02, 0.04) * s, 0.12 * s, 0.20 * s))
		2:
			parts.append(rect_poly(Vector2(-0.05, -0.25) * s, 0.52 * s, 0.16 * s))
			parts.append(rect_poly(Vector2(0.42, -0.20) * s, 0.22 * s, 0.06 * s))
			parts.append(rect_poly(Vector2(0.02, 0.12) * s, 0.13 * s, 0.30 * s))
			parts.append(rect_poly(Vector2(-0.62, -0.18) * s, 0.20 * s, 0.08 * s))
		3:
			parts.append(rect_poly(Vector2(0.16, -0.16) * s, 0.78 * s, 0.08 * s))
			parts.append(rect_poly(Vector2(-0.10, -0.02) * s, 0.40 * s, 0.16 * s))
			parts.append(rect_poly(Vector2(-0.62, 0.02) * s, 0.24 * s, 0.14 * s))
			parts.append(rect_poly(Vector2(0.06, -0.36) * s, 0.22 * s, 0.07 * s))
			parts.append(rect_poly(Vector2(0.06, 0.20) * s, 0.10 * s, 0.22 * s))
		4:
			parts.append(rect_poly(Vector2(0.10, -0.20) * s, 0.80 * s, 0.07 * s))
			parts.append(rect_poly(Vector2(0.10, -0.05) * s, 0.80 * s, 0.07 * s))
			parts.append(rect_poly(Vector2(-0.12, 0.04) * s, 0.34 * s, 0.16 * s))
			parts.append(rect_poly(Vector2(-0.62, 0.06) * s, 0.24 * s, 0.17 * s))
			parts.append(rect_poly(Vector2(0.22, 0.12) * s, 0.22 * s, 0.08 * s))
		5:
			parts.append(rect_poly(Vector2(0.0, -0.16) * s, 0.72 * s, 0.20 * s))
			parts.append(rect_poly(Vector2(-0.74, -0.16) * s, 0.16 * s, 0.26 * s))
			parts.append(rect_poly(Vector2(-0.02, 0.16) * s, 0.12 * s, 0.26 * s))
			parts.append(rect_poly(Vector2(0.36, -0.42) * s, 0.12 * s, 0.10 * s))
		_:
			parts.append(rect_poly(Vector2.ZERO, 0.5 * s, 0.5 * s))
	return parts


static func draw_parts(ci: CanvasItem, parts: Array, center: Vector2, col: Color) -> void:
	for p: Variant in parts:
		var poly: PackedVector2Array = p
		var moved := PackedVector2Array()
		moved.resize(poly.size())
		for i in poly.size():
			moved[i] = center + poly[i]
		ci.draw_colored_polygon(moved, col)


static func draw_weapon_icon(ci: CanvasItem, icon: int, center: Vector2, size_px: float, col: Color) -> void:
	var s := size_px * 0.5
	var parts := weapon_icon(icon, s)
	draw_parts(ci, parts, center + Vector2(2.0, 2.0), Color(0.0, 0.0, 0.0, 0.35 * col.a))
	draw_parts(ci, parts, center, col)


## Rounded keyboard cap with a letter inside.
static func draw_key_cap(ci: CanvasItem, rect: Rect2, label: String, accent := C_CYAN) -> void:
	var sb := box(Color(0.0, 0.0, 0.0, 0.55), 6, Color(accent.r, accent.g, accent.b, 0.55), 1)
	ci.draw_style_box(sb, rect)
	var px: int = int(clamp(rect.size.y * 0.52, 10.0, 22.0))
	var f := spaced(F_HEAVY, 1)
	draw_text(ci, f, Vector2(rect.get_center().x, rect.get_center().y + float(px) * 0.36), label, px, accent, 1, false)


static func hline(ci: CanvasItem, x0: float, x1: float, y: float, col: Color, w := 1.0) -> void:
	ci.draw_line(Vector2(x0, y), Vector2(x1, y), col, w, true)


## Thin accent rule that fades out to the right, used under titles.
static func accent_rule(ci: CanvasItem, x0: float, y: float, w: float, col: Color, h := 2.0) -> void:
	var segs := 24
	for i in segs:
		var t0 := float(i) / float(segs)
		var t1 := float(i + 1) / float(segs)
		var c := Color(col.r, col.g, col.b, col.a * (1.0 - t0) * 0.9)
		ci.draw_rect(Rect2(x0 + w * t0, y, w * (t1 - t0) + 0.6, h), c)


# ---------------------------------------------------------------- input names

static func key_name_of(event: InputEvent) -> String:
	if event is InputEventKey:
		var k := event as InputEventKey
		var code := k.physical_keycode if k.physical_keycode != 0 else k.keycode
		return OS.get_keycode_string(code)
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_LEFT:
				return "LMB"
			MOUSE_BUTTON_RIGHT:
				return "RMB"
			MOUSE_BUTTON_MIDDLE:
				return "MMB"
			MOUSE_BUTTON_WHEEL_UP:
				return "WHL UP"
			MOUSE_BUTTON_WHEEL_DOWN:
				return "WHL DN"
			_:
				return "MOUSE"
	if event is InputEventJoypadButton:
		return "PAD"
	return ""


## Human readable binding for an action, e.g. "move_forward" -> "W / Up".
static func action_key_text(action: String) -> String:
	if not InputMap.has_action(action):
		return "-"
	var names := []
	for ev: InputEvent in InputMap.action_get_events(action):
		var n := key_name_of(ev)
		if not n.is_empty() and not names.has(n):
			names.append(n)
	if names.is_empty():
		return "-"
	return " / ".join(names)


static func action_label(action: String) -> String:
	var parts := action.split("_")
	var out := []
	for p: String in parts:
		if p.is_empty():
			continue
		out.append(p.substr(0, 1).to_upper() + p.substr(1))
	return " ".join(out)


## Split a hint such as "F   Enter vehicle" into its key and its label.
static func split_hint(text: String) -> Array:
	var t := text.strip_edges()
	var idx := t.find(" ")
	if idx <= 0:
		return ["", t]
	var head := t.substr(0, idx)
	var tail := t.substr(idx).strip_edges()
	if head.length() > 4 or tail.is_empty():
		return ["", t]
	return [head.to_upper(), tail]


# ---------------------------------------------------------------- misc

static func fmt_money(v: int) -> String:
	var s := str(absi(v))
	var out := ""
	var count := 0
	for i in range(s.length() - 1, -1, -1):
		out = s[i] + out
		count += 1
		if count % 3 == 0 and i > 0:
			out = "," + out
	return ("-" if v < 0 else "") + out


static func fade(col: Color, a: float) -> Color:
	return Color(col.r, col.g, col.b, col.a * a)


static func health_color(frac: float) -> Color:
	if frac < 0.3:
		return C_HEALTH_LOW
	return C_HEALTH.lerp(C_HEALTH_LOW, clampf((0.3 - frac) / 0.3, 0.0, 1.0) * 0.25)


## Rounded rectangle outline as a polygon (used for the dynamic bars and pills).
static func round_rect(rect: Rect2, radius: float, segs := 4) -> PackedVector2Array:
	var r: float = clampf(radius, 0.0, min(rect.size.x, rect.size.y) * 0.5)
	if r < 0.6:
		return PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end,
				Vector2(rect.position.x, rect.end.y)])
	var pts := PackedVector2Array()
	var corners := [
		[Vector2(rect.end.x - r, rect.position.y + r), -PI * 0.5],
		[Vector2(rect.end.x - r, rect.end.y - r), 0.0],
		[Vector2(rect.position.x + r, rect.end.y - r), PI * 0.5],
		[Vector2(rect.position.x + r, rect.position.y + r), PI],
	]
	for corner: Array in corners:
		var c: Vector2 = corner[0]
		var a0: float = corner[1]
		for i in segs + 1:
			var a := a0 + PI * 0.5 * float(i) / float(segs)
			var p: Vector2 = c + Vector2(cos(a), sin(a)) * r
			if pts.is_empty() or pts[pts.size() - 1].distance_to(p) > 0.02:
				pts.append(p)
	if pts.size() >= 3 and pts[0].distance_to(pts[pts.size() - 1]) < 0.02:
		pts.remove_at(pts.size() - 1)
	return pts


static func draw_round(ci: CanvasItem, rect: Rect2, radius: float, col: Color, segs := 4) -> void:
	if rect.size.x <= 0.01 or rect.size.y <= 0.01 or col.a <= 0.003:
		return
	ci.draw_colored_polygon(round_rect(rect, radius, segs), col)
