class_name Minimap
extends Control
## Heading-up radar for the bottom left corner, plus the full city map screen.
## The map base is baked once per CityLayout from `land_sdf` (512 x 512) and the
## roads are drawn as vectors on top, so both views stay crisp at any zoom.

const Kit := preload("res://scripts/ui/ui_kit.gd")

const RADIUS := 115.0
const HOUSING := 8.0
const FOOT_RANGE := 260.0
const FAST_RANGE := 420.0
const MAP_RES := 512

var radius := RADIUS
var layout: RefCounted = null
var blips: Array = []
var player_pos := Vector2.ZERO
var yaw := 0.0
var range_m := FOOT_RANGE
var speed_kmh := 0.0
var in_vehicle := false

var _assets := {}
var _last_pos := Vector2.ZERO
var _last_yaw := 0.0
var _has_state := false
var _acc := 0.0


# ---------------------------------------------------------------- map assets

class MapData:
	## Baked map data for a layout: base texture, district label anchors, map rect.
	## Kept in its own scope so both the radar and the full map can use it without
	## touching the global class cache.

	static var _cache := {}

	static func assets(layout_node: Variant) -> Dictionary:
		if layout_node == null or not (layout_node is Object):
			return {}
		if not (layout_node as Object).has_method("land_sdf"):
			return {}
		var key: int = layout_node.get_instance_id()
		if _cache.has(key):
			return _cache[key]
		var baked := _bake(layout_node)
		_cache[key] = baked
		return baked

	static func _bake(layout_node: Variant) -> Dictionary:
		var mr: Vector4 = layout_node.map_rect
		var n := MAP_RES
		var inv_w: float = mr.z
		var inv_h: float = mr.w
		var deep := Color(0.024, 0.062, 0.125)
		var shallow := Color(0.055, 0.129, 0.196)
		var land := Color(0.078, 0.145, 0.152)
		var land_hi := Color(0.114, 0.192, 0.188)
		var coast := Color(0.365, 0.663, 0.714)
		var data := PackedByteArray()
		data.resize(n * n * 4)
		var i := 0
		for iz in n:
			var z: float = mr.y + (float(iz) + 0.5) / float(n) / inv_h
			for ix in n:
				var x: float = mr.x + (float(ix) + 0.5) / float(n) / inv_w
				var s: float = layout_node.land_sdf(x, z)
				var c: Color
				if s >= 0.0:
					if s < 5.0:
						c = land.lerp(coast, 0.62)
					elif s < 34.0:
						c = land.lerp(land_hi, (34.0 - s) / 34.0 * 0.75)
					else:
						c = land_hi
				else:
					var t: float = clampf(1.0 + s / 70.0, 0.0, 1.0)
					c = deep.lerp(shallow, t)
					if s > -6.0:
						c = c.lerp(coast, 0.30)
				data[i] = int(clampf(c.r, 0.0, 1.0) * 255.0)
				data[i + 1] = int(clampf(c.g, 0.0, 1.0) * 255.0)
				data[i + 2] = int(clampf(c.b, 0.0, 1.0) * 255.0)
				data[i + 3] = 255
				i += 4
		var img := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, data)
		var tex := ImageTexture.create_from_image(img)
		# district label anchors: centroid of the coarse cells that belong to each one
		var cells := {}
		var g := 56
		for j in g:
			for k in g:
				var x: float = mr.x + (float(k) + 0.5) / float(g) / inv_w
				var z: float = mr.y + (float(j) + 0.5) / float(g) / inv_h
				if layout_node.land_sdf(x, z) < 6.0:
					continue
				var d: String = layout_node.district_at(x, z)
				var rec: Dictionary = cells.get(d, {})
				if rec.is_empty():
					rec = {"sum": Vector2.ZERO, "n": 0}
				rec["sum"] = rec["sum"] + Vector2(x, z)
				rec["n"] = int(rec["n"]) + 1
				cells[d] = rec
		var districts := []
		for d: String in cells:
			var rec: Dictionary = cells[d]
			var count: int = rec["n"]
			if count < 8:
				continue
			districts.append({"name": d, "pos": rec["sum"] / float(count), "n": count})
		districts.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["n"] > b["n"])
		return {"tex": tex, "districts": districts, "rect": mr}


# ---------------------------------------------------------------- public feed

func set_layout(l: Variant) -> void:
	if l == layout:
		return
	layout = l
	_assets = MapData.assets(l)
	queue_redraw()


func set_blips(arr: Array) -> void:
	blips = arr
	queue_redraw()


func has_layout() -> bool:
	return layout != null and not _assets.is_empty()


## Called by the HUD each frame. Redraws only when something moved enough.
func update_state(pos: Vector2, yaw_rad: float, speed: float, veh: bool, delta: float) -> void:
	player_pos = pos
	yaw = yaw_rad
	speed_kmh = speed
	in_vehicle = veh
	var want := FOOT_RANGE
	if veh:
		want = FOOT_RANGE + (FAST_RANGE - FOOT_RANGE) * clampf(speed / 95.0, 0.0, 1.0)
	var prev := range_m
	range_m = Util.damp(range_m, want, 3.0, delta)
	_acc += delta
	var moved := 0.0
	var turned := 0.0
	if _has_state:
		moved = player_pos.distance_to(_last_pos)
		turned = absf(wrapf(yaw - _last_yaw, -PI, PI))
	var zoomed := absf(range_m - prev) > 0.5
	if _acc >= 0.1 or not _has_state or moved > 1.0 or turned > deg_to_rad(1.0) or zoomed:
		_acc = 0.0
		_has_state = true
		_last_pos = player_pos
		_last_yaw = yaw
		queue_redraw()


func blip_world(b: Dictionary) -> Vector2:
	var node: Variant = b.get("node")
	if node == null or not is_instance_valid(node):
		return Vector2(INF, INF)
	if node is Node3D:
		var p: Vector3 = (node as Node3D).global_position
		return Vector2(p.x, p.z)
	return Vector2(INF, INF)


# ---------------------------------------------------------------- drawing

func _draw() -> void:
	if size.x < 8.0 or size.y < 8.0:
		return
	var c := size * 0.5
	var r: float = min(radius, min(size.x, size.y) * 0.5 - HOUSING)
	if r < 8.0:
		return
	draw_style_box(Kit.panel_box(0.66, 18, true), Rect2(Vector2.ZERO, size))
	if has_layout():
		_draw_disc(c, r)
	else:
		draw_circle(c, r, Kit.C_WATER)
		Kit.draw_caps(self, c + Vector2(0.0, 4.0), "no map", 12, Kit.C_FAINT, 1)
	_draw_roads(c, r)
	# depth: darken the rim of the glass
	draw_texture_rect(Kit.vignette_tex(), Rect2(c - Vector2(r, r), Vector2(r, r) * 2.0), false,
			Color(0.0, 0.0, 0.0, 0.62))
	# bezel
	draw_circle(c, r + 3.0, Color(0.208, 0.878, 1.0, 0.10), false, 6.0)
	draw_circle(c, r, Kit.C_CYAN, false, 1.6, true)
	_draw_bezel(c, r)
	_draw_blips(c, r)
	_draw_player(c)


func _draw_disc(c: Vector2, r: float) -> void:
	var mr: Vector4 = _assets["rect"]
	var origin := Vector2(mr.x, mr.y)
	var uv_scale := Vector2(mr.z, mr.w)
	var cs := cos(yaw)
	var sn := sin(yaw)
	var segs := 72
	var pts := PackedVector2Array()
	var uvs := PackedVector2Array()
	pts.resize(segs)
	uvs.resize(segs)
	for i in segs:
		var a := TAU * float(i) / float(segs)
		var d := Vector2(cos(a), sin(a))
		pts[i] = c + d * r
		var wx: float = player_pos.x + (d.x * cs + d.y * sn) * range_m
		var wz: float = player_pos.y + (-d.x * sn + d.y * cs) * range_m
		uvs[i] = (Vector2(wx, wz) - origin) * uv_scale
	draw_colored_polygon(pts, Color(1.0, 1.0, 1.0, 1.0), uvs, _assets["tex"])


func _draw_bezel(c: Vector2, r: float) -> void:
	# fixed minor ticks
	for i in 4:
		var a := PI * 0.5 * float(i) + PI * 0.25
		var d := Vector2(cos(a), sin(a))
		draw_line(c + d * (r - 4.0), c + d * (r - 1.0), Color(1.0, 1.0, 1.0, 0.16), 1.0, true)
	# north marker orbiting the ring
	var nd := Vector2(sin(yaw), -cos(yaw))
	draw_line(c + nd * (r - 9.0), c + nd * (r - 1.0), Kit.C_CYAN, 2.0, true)
	var np := c + nd * (r - 19.0)
	Kit.draw_caps(self, np + Vector2(0.0, 4.0), "N", 11, Kit.C_CYAN, 1)


func _draw_roads(c: Vector2, r: float) -> void:
	if layout == null:
		return
	var g: Variant = layout.get("graph")
	if g == null:
		return
	var ppm: float = r / max(range_m, 1.0)
	var cs := cos(yaw)
	var sn := sin(yaw)
	var reach: float = range_m + 40.0
	var clip_r: float = r - 1.0
	var edges: Array = g.get("edges")
	for e: Variant in edges:
		var pts2: PackedVector2Array = e.pts
		if pts2.size() < 2:
			continue
		var bmin := pts2[0]
		var bmax := pts2[0]
		for p: Vector2 in pts2:
			bmin = Vector2(min(bmin.x, p.x), min(bmin.y, p.y))
			bmax = Vector2(max(bmax.x, p.x), max(bmax.y, p.y))
		var grow: float = reach + float(e.half)
		if player_pos.x < bmin.x - grow or player_pos.x > bmax.x + grow:
			continue
		if player_pos.y < bmin.y - grow or player_pos.y > bmax.y + grow:
			continue
		var scr := PackedVector2Array()
		scr.resize(pts2.size())
		for i in pts2.size():
			var d: Vector2 = pts2[i] - player_pos
			scr[i] = c + Vector2(d.x * cs - d.y * sn, d.x * sn + d.y * cs) * ppm
		var runs := _clip_polyline(scr, c, clip_r)
		if runs.is_empty():
			continue
		var st := _road_style(int(e.kind), float(e.half), ppm)
		var w: float = st["w"]
		var col: Color = st["col"]
		var casing: Color = st["casing"]
		for run: PackedVector2Array in runs:
			if run.size() < 2:
				continue
			draw_polyline(run, casing, w + 1.8, true)
			draw_polyline(run, col, w, true)
			if int(e.kind) == RoadGraph.Kind.BRIDGE:
				draw_polyline(run, Color(1.0, 0.239, 0.545, 0.85), max(w * 0.22, 1.0), true)


func _road_style(kind: int, half: float, ppm: float) -> Dictionary:
	var w: float = clampf(half * 2.0 * ppm * 0.85, 1.3, 16.0)
	var col := Color(0.62, 0.73, 0.86, 0.55)
	var casing := Color(0.02, 0.04, 0.06, 0.35)
	match kind:
		RoadGraph.Kind.AVENUE:
			col = Color(0.72, 0.85, 1.0, 0.80)
			casing = Color(0.02, 0.04, 0.06, 0.45)
			w = max(w, 2.0)
		RoadGraph.Kind.BOULEVARD:
			col = Color(0.86, 0.95, 1.0, 0.95)
			casing = Color(0.02, 0.04, 0.06, 0.55)
			w = max(w, 2.6)
		RoadGraph.Kind.BRIDGE:
			col = Color(0.208, 0.878, 1.0, 0.95)
			casing = Color(0.01, 0.06, 0.09, 0.6)
			w = max(w, 2.6)
		RoadGraph.Kind.RUNWAY, RoadGraph.Kind.TAXIWAY:
			col = Color(0.70, 0.72, 0.78, 0.55)
			casing = Color(0.05, 0.05, 0.06, 0.35)
			w = max(w, 3.0)
		RoadGraph.Kind.ALLEY:
			col = Color(0.55, 0.62, 0.70, 0.35)
	return {"w": w, "col": col, "casing": casing}


## Clip a polyline to a circle, returning the inside runs.
func _clip_polyline(points: PackedVector2Array, center: Vector2, radius: float) -> Array:
	var out := []
	var run := PackedVector2Array()
	var r2 := radius * radius
	for i in range(points.size() - 1):
		var p0 := points[i]
		var p1 := points[i + 1]
		var d := p1 - p0
		var f := p0 - center
		var a := d.dot(d)
		var b := 2.0 * f.dot(d)
		var cc := f.dot(f) - r2
		var t0 := 0.0
		var t1 := 1.0
		var inside := false
		if a < 1e-9:
			inside = cc <= 0.0
		else:
			var disc := b * b - 4.0 * a * cc
			if disc > 0.0:
				var sq := sqrt(disc)
				t0 = (-b - sq) / (2.0 * a)
				t1 = (-b + sq) / (2.0 * a)
				if t0 < 0.0:
					t0 = 0.0
				if t1 > 1.0:
					t1 = 1.0
				inside = t0 <= t1
		if not inside:
			if run.size() >= 2:
				out.append(run)
			run = PackedVector2Array()
			continue
		var q0 := p0 + d * t0
		var q1 := p0 + d * t1
		if run.is_empty():
			run.append(q0)
		elif run[run.size() - 1].distance_to(q0) > 0.05:
			if run.size() >= 2:
				out.append(run)
			run = PackedVector2Array([q0])
		run.append(q1)
		if t1 < 1.0:
			if run.size() >= 2:
				out.append(run)
			run = PackedVector2Array()
	if run.size() >= 2:
		out.append(run)
	return out


func _draw_blips(c: Vector2, r: float) -> void:
	if blips.is_empty():
		return
	var ppm: float = r / max(range_m, 1.0)
	var cs := cos(yaw)
	var sn := sin(yaw)
	var limit := r - 9.0
	for b: Variant in blips:
		if not b is Dictionary:
			continue
		var rec: Dictionary = b
		var wp := blip_world(rec)
		if wp.x == INF:
			continue
		var d := wp - player_pos
		var sp := Vector2(d.x * cs - d.y * sn, d.x * sn + d.y * cs) * ppm
		var out := false
		var dist_len := sp.length()
		if dist_len > limit:
			sp = sp / max(dist_len, 0.001) * limit
			out = true
		var col: Color = Kit.blip_color(String(rec.get("kind", "info")))
		var s: float = 4.6 if out else 5.6
		var shape: PackedVector2Array = Kit.blip_shape(String(rec.get("kind", "info")), s)
		var moved := PackedVector2Array()
		moved.resize(shape.size())
		for i in shape.size():
			moved[i] = c + sp + shape[i]
		draw_colored_polygon(moved, Color(0.0, 0.0, 0.0, 0.45))
		var inner := PackedVector2Array()
		inner.resize(shape.size())
		for i in shape.size():
			inner[i] = c + sp + shape[i] * 0.72
		draw_colored_polygon(inner, Color(col.r, col.g, col.b, 0.85 if out else 1.0))


func _draw_player(c: Vector2) -> void:
	draw_circle(c, 9.0, Color(0.0, 0.0, 0.0, 0.30))
	var outer: PackedVector2Array = Kit.arrow_up(23.0)
	var o := PackedVector2Array()
	o.resize(outer.size())
	for i in outer.size():
		o[i] = c + outer[i]
	draw_colored_polygon(o, Color(0.0, 0.0, 0.0, 0.65))
	var inner: PackedVector2Array = Kit.arrow_up(18.0)
	var p := PackedVector2Array()
	p.resize(inner.size())
	for i in inner.size():
		p[i] = c + inner[i]
	draw_colored_polygon(p, Kit.C_CYAN)
	draw_circle(c, 2.0, Color(1.0, 1.0, 1.0, 0.9))


# ---------------------------------------------------------------- full map

class MapScreen extends Control:
	## Centred full city map: raster land base, vector roads, district labels.

	const PAD := 30.0
	const HEAD := 86.0
	const FOOT := 46.0

	var layout: RefCounted = null
	var blips: Array = []
	var player_pos := Vector2.ZERO
	var yaw := 0.0
	var clock_text := ""
	var money_text := ""
	var _assets := {}
	var _time := 0.0

	func set_layout(l: Variant) -> void:
		if l == layout:
			return
		layout = l
		_assets = MapData.assets(l)
		queue_redraw()

	func set_blips(arr: Array) -> void:
		blips = arr

	func set_player(pos: Vector2, yaw_rad: float) -> void:
		player_pos = pos
		yaw = yaw_rad

	func tick(delta: float) -> void:
		_time += delta
		queue_redraw()

	func _draw() -> void:
		if size.x < 64.0 or size.y < 64.0:
			return
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.008, 0.012, 0.020, 0.68))
		var pw: float = min(size.x - 140.0, 1240.0)
		var ph: float = min(size.y - 120.0, 880.0)
		var panel := Rect2((size - Vector2(pw, ph)) * 0.5, Vector2(pw, ph))
		draw_style_box(Kit.panel_box(0.92, 16, true), panel)
		var x0 := panel.position.x
		var y0 := panel.position.y
		# header
		Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 8), Vector2(x0 + PAD, y0 + 52.0), "SAN VERANO", 30, Kit.C_TEXT)
		Kit.accent_rule(self, x0 + PAD, y0 + 62.0, 260.0, Kit.C_CYAN, 2.0)
		Kit.draw_caps(self, Vector2(x0 + PAD, y0 + 80.0), "city map / district overview", 12, Kit.C_FAINT)
		Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 2), Vector2(x0 + pw - PAD, y0 + 50.0), clock_text, 26,
				Kit.C_TEXT, 2)
		Kit.draw_caps(self, Vector2(x0 + pw - PAD, y0 + 76.0), "m  close map", 12, Kit.C_CYAN, 2)
		# map square
		var side: float = min(ph - HEAD - FOOT - PAD, pw - 3.0 * PAD - 300.0)
		side = max(side, 80.0)
		var map_rect := Rect2(Vector2(x0 + PAD, y0 + HEAD), Vector2(side, side))
		draw_rect(map_rect.grow(1.0), Color(1.0, 1.0, 1.0, 0.14), false, 1.0)
		draw_rect(map_rect, Kit.C_WATER)
		if not _assets.is_empty():
			draw_texture_rect(_assets["tex"], map_rect, false, Color(1.0, 1.0, 1.0, 1.0))
			_draw_roads(map_rect)
			_draw_districts(map_rect)
			_draw_blips(map_rect)
			_draw_player_marker(map_rect)
		else:
			Kit.draw_caps(self, map_rect.get_center() + Vector2(0.0, 4.0), "no map data", 16, Kit.C_FAINT, 1)
		# legend
		_draw_legend(Vector2(map_rect.position.x + side + PAD, y0 + HEAD), pw - side - 3.0 * PAD)
		# footer
		Kit.hline(self, x0 + PAD, x0 + pw - PAD, y0 + ph - 34.0, Color(1.0, 1.0, 1.0, 0.08), 1.0)
		Kit.draw_caps(self, Vector2(x0 + PAD, y0 + ph - 16.0), "neon tide  ·  san verano municipal survey", 11,
				Kit.C_FAINT)
		if not money_text.is_empty():
			Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 1), Vector2(x0 + pw - PAD, y0 + ph - 14.0), money_text, 15,
					Kit.C_MONEY, 2)

	func _w2m(p: Vector2, map_rect: Rect2) -> Vector2:
		var mr: Vector4 = _assets["rect"]
		return map_rect.position + Vector2((p.x - mr.x) * mr.z, (p.y - mr.y) * mr.w) * map_rect.size

	func _draw_roads(map_rect: Rect2) -> void:
		var g: Variant = layout.get("graph")
		if g == null:
			return
		var mr: Vector4 = _assets["rect"]
		var sx: float = map_rect.size.x * mr.z
		var edges: Array = g.get("edges")
		for e: Variant in edges:
			var pts2: PackedVector2Array = e.pts
			if pts2.size() < 2:
				continue
			var scr := PackedVector2Array()
			scr.resize(pts2.size())
			for i in pts2.size():
				scr[i] = _w2m(pts2[i], map_rect)
			var kind := int(e.kind)
			var w: float = clampf(float(e.half) * 2.0 * sx * 0.9, 1.1, 9.0)
			var col := Color(0.55, 0.66, 0.79, 0.55)
			match kind:
				RoadGraph.Kind.AVENUE:
					col = Color(0.70, 0.83, 0.98, 0.78)
					w = max(w, 1.6)
				RoadGraph.Kind.BOULEVARD:
					col = Color(0.86, 0.95, 1.0, 0.92)
					w = max(w, 2.1)
				RoadGraph.Kind.BRIDGE:
					col = Color(0.208, 0.878, 1.0, 0.95)
					w = max(w, 2.1)
				RoadGraph.Kind.RUNWAY, RoadGraph.Kind.TAXIWAY:
					col = Color(0.72, 0.74, 0.80, 0.60)
					w = max(w, 2.4)
				RoadGraph.Kind.ALLEY:
					col = Color(0.48, 0.55, 0.63, 0.30)
			draw_polyline(scr, col, w, true)

	func _draw_districts(map_rect: Rect2) -> void:
		var f := Kit.spaced(Kit.F_SEMI, 2)
		for d: Dictionary in _assets["districts"]:
			var p := _w2m(d["pos"], map_rect)
			var name: String = String(d["name"]).to_upper()
			Kit.draw_text(self, f, p + Vector2(0.0, 4.0), name, 12, Color(0.949, 0.961, 0.980, 0.62), 1)

	func _draw_blips(map_rect: Rect2) -> void:
		for b: Variant in blips:
			if not b is Dictionary:
				continue
			var rec: Dictionary = b
			var node: Variant = rec.get("node")
			if node == null or not is_instance_valid(node) or not node is Node3D:
				continue
			var p3: Vector3 = (node as Node3D).global_position
			var p := _w2m(Vector2(p3.x, p3.z), map_rect)
			p = Vector2(clampf(p.x, map_rect.position.x + 6.0, map_rect.end.x - 6.0),
					clampf(p.y, map_rect.position.y + 6.0, map_rect.end.y - 6.0))
			var kind := String(rec.get("kind", "info"))
			var col: Color = Kit.blip_color(kind)
			var shape: PackedVector2Array = Kit.blip_shape(kind, 6.0)
			var moved := PackedVector2Array()
			moved.resize(shape.size())
			for i in shape.size():
				moved[i] = p + shape[i]
			draw_colored_polygon(moved, col)

	func _draw_player_marker(map_rect: Rect2) -> void:
		var p := _w2m(_clamp_world(player_pos), map_rect)
		p = Vector2(clampf(p.x, map_rect.position.x + 8.0, map_rect.end.x - 8.0),
				clampf(p.y, map_rect.position.y + 8.0, map_rect.end.y - 8.0))
		var dir := Vector2(-sin(yaw), -cos(yaw))
		var ang := atan2(dir.y, dir.x) + PI * 0.5
		draw_circle(p, 11.0 + sin(_time * 2.4) * 1.6, Color(0.208, 0.878, 1.0, 0.18))
		var shape: PackedVector2Array = Kit.arrow_up(22.0)
		var moved := PackedVector2Array()
		moved.resize(shape.size())
		for i in shape.size():
			moved[i] = p + shape[i].rotated(ang)
		draw_colored_polygon(moved, Color(0.0, 0.0, 0.0, 0.6))
		var inner: PackedVector2Array = Kit.arrow_up(16.0)
		var p2 := PackedVector2Array()
		p2.resize(inner.size())
		for i in inner.size():
			p2[i] = p + inner[i].rotated(ang)
		draw_colored_polygon(p2, Kit.C_CYAN)

	func _clamp_world(p: Vector2) -> Vector2:
		if _assets.is_empty():
			return p
		var mr: Vector4 = _assets["rect"]
		var x: float = clampf(p.x, mr.x, mr.x + 1.0 / mr.z)
		var y: float = clampf(p.y, mr.y, mr.y + 1.0 / mr.w)
		return Vector2(x, y)

	func _draw_legend(origin: Vector2, width: float) -> void:
		var f := Kit.spaced(Kit.F_MED, 1)
		var y := origin.y + 6.0
		Kit.draw_caps(self, Vector2(origin.x, y), "roads", 12, Kit.C_FAINT)
		y += 18.0
		var roads := [
			["Boulevard", Color(0.86, 0.95, 1.0, 0.95), 5.0],
			["Avenue", Color(0.70, 0.83, 0.98, 0.80), 4.0],
			["Street", Color(0.55, 0.66, 0.79, 0.55), 2.6],
			["Bridge", Kit.C_CYAN, 3.6],
		]
		for r: Array in roads:
			var cy := y + 7.0
			draw_line(Vector2(origin.x, cy), Vector2(origin.x + 40.0, cy), r[1], r[2], true)
			Kit.draw_text(self, f, Vector2(origin.x + 56.0, cy + 5.0), r[0], 15, Kit.C_DIM)
			y += 26.0
		y += 12.0
		Kit.draw_caps(self, Vector2(origin.x, y), "markers", 12, Kit.C_FAINT)
		y += 18.0
		var marks := [
			["You", Kit.C_CYAN, "info"],
			["Police / hostile", Kit.C_MAGENTA, "police"],
			["Objective / pickup", Kit.C_AMBER, "mission"],
			["Property", Kit.C_MONEY, "info"],
		]
		for m: Array in marks:
			var cy2 := y + 7.0
			var shape: PackedVector2Array = Kit.blip_shape(String(m[2]), 5.0)
			var moved := PackedVector2Array()
			moved.resize(shape.size())
			for i in shape.size():
				moved[i] = Vector2(origin.x + 8.0, cy2) + shape[i]
			draw_colored_polygon(moved, m[1])
			Kit.draw_text(self, f, Vector2(origin.x + 56.0, cy2 + 5.0), m[0], 15, Kit.C_DIM)
			y += 26.0
		y += 12.0
		Kit.draw_caps(self, Vector2(origin.x, y), "districts", 12, Kit.C_FAINT)
		y += 20.0
		if _assets.is_empty():
			return
		var col_x := [origin.x, origin.x + width * 0.52]
		var idx := 0
		for d: Dictionary in _assets["districts"]:
			var cx: float = col_x[idx % 2]
			var cy3 := y + float(idx / 2) * 22.0
			draw_circle(Vector2(cx + 3.0, cy3 - 4.0), 2.0, Color(0.208, 0.878, 1.0, 0.5))
			Kit.draw_text(self, f, Vector2(cx + 12.0, cy3), String(d["name"]).to_upper(), 13, Kit.C_DIM, 0, false)
			idx += 1
