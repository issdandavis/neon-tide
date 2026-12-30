class_name Hud
extends CanvasLayer
## NEON TIDE interface: radar, status, money, wanted stars, clock, weapon,
## vehicle readout, notifications, hints, crosshair, damage vignette and the
## title / pause / map screens. Polls Game.player each frame and stays silent
## when the player or the world is missing.

signal start_requested
signal resume_requested

const Kit := preload("res://scripts/ui/ui_kit.gd")
const Mini := preload("res://scripts/ui/minimap.gd")
const Screens := preload("res://scripts/ui/menus.gd")

const MARGIN := 28.0
const MAP_SIZE := 246.0
const BARS_H := 52.0

var _widgets: Control
var _minimap: Mini
var _bars: StatusBars
var _top_right: TopRight
var _vehicle: VehiclePanel
var _district: DistrictTitle
var _notifications: NotificationStack
var _hint_pill: HintPill
var _crosshair: Crosshair
var _overlay: Overlay
var _map_screen: Mini.MapScreen
var _pause: Screens.PauseScreen
var _title: Screens.TitleScreen

var _blips: Array = []
var _state: Dictionary = {}
var _player_pos := Vector2.ZERO
var _yaw := 0.0
var _district_name := ""

var _hud_on := true
var _photo := false
var _title_open := false
var _pause_open := false
var _map_open := false


func _ready() -> void:
	layer = 10
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()
	_connect_signals()
	_refresh()


func _exit_tree() -> void:
	if Game.notify.is_connected(_on_notify):
		Game.notify.disconnect(_on_notify)
	if _pause_open and get_tree() != null and get_tree().paused:
		get_tree().paused = false


# ---------------------------------------------------------------- construction

func _build() -> void:
	_widgets = Control.new()
	_widgets.name = "Widgets"
	_widgets.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_widgets.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_widgets)

	_minimap = Mini.new()
	_minimap.name = "Minimap"
	_place(_minimap, 0.0, 1.0, 0.0, 1.0, MARGIN, -(BARS_H + 8.0 + MARGIN + MAP_SIZE), MARGIN + MAP_SIZE,
			-(BARS_H + 8.0 + MARGIN))
	_widgets.add_child(_minimap)
	_minimap.set_blips(_blips)

	_bars = StatusBars.new()
	_bars.name = "StatusBars"
	_place(_bars, 0.0, 1.0, 0.0, 1.0, 36.0, -(MARGIN + BARS_H), 36.0 + 230.0, -MARGIN)
	_widgets.add_child(_bars)

	_top_right = TopRight.new()
	_top_right.name = "TopRight"
	_place(_top_right, 1.0, 0.0, 1.0, 0.0, -MARGIN - 430.0, 26.0, -MARGIN, 26.0 + 220.0)
	_widgets.add_child(_top_right)

	_notifications = NotificationStack.new()
	_notifications.name = "Notifications"
	_place(_notifications, 0.0, 0.0, 0.0, 0.0, MARGIN, 26.0, MARGIN + 470.0, 26.0 + 320.0)
	_widgets.add_child(_notifications)

	_district = DistrictTitle.new()
	_district.name = "DistrictTitle"
	_place(_district, 0.5, 0.0, 0.5, 0.0, -460.0, 176.0, 460.0, 292.0)
	_widgets.add_child(_district)

	_crosshair = Crosshair.new()
	_crosshair.name = "Crosshair"
	_place(_crosshair, 0.5, 0.5, 0.5, 0.5, -90.0, -90.0, 90.0, 90.0)
	_widgets.add_child(_crosshair)

	_vehicle = VehiclePanel.new()
	_vehicle.name = "VehiclePanel"
	_place(_vehicle, 1.0, 1.0, 1.0, 1.0, -MARGIN - 470.0, -MARGIN - 248.0, -MARGIN, -MARGIN)
	_widgets.add_child(_vehicle)

	_hint_pill = HintPill.new()
	_hint_pill.name = "HintPill"
	_place(_hint_pill, 0.5, 1.0, 0.5, 1.0, -300.0, -118.0, 300.0, -54.0)
	_widgets.add_child(_hint_pill)

	_overlay = Overlay.new()
	_overlay.name = "Overlay"
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_widgets.add_child(_overlay)

	_map_screen = Mini.MapScreen.new()
	_map_screen.name = "MapScreen"
	_map_screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_map_screen.visible = false
	_map_screen.set_blips(_blips)
	add_child(_map_screen)

	_pause = Screens.PauseScreen.new()
	_pause.name = "PauseScreen"
	_pause.visible = false
	_pause.resume_requested.connect(_on_pause_resume)
	add_child(_pause)

	_title = Screens.TitleScreen.new()
	_title.name = "TitleScreen"
	_title.visible = false
	_title.start_requested.connect(_on_title_start)
	add_child(_title)


## Anchor + offset helper: anchors as (left, top, right, bottom) fractions of the
## parent, offsets in design pixels.
func _place(c: Control, al: float, at: float, ar: float, ab: float, ol: float, ot: float, orr: float,
		ob: float) -> void:
	c.anchor_left = al
	c.anchor_top = at
	c.anchor_right = ar
	c.anchor_bottom = ab
	c.offset_left = ol
	c.offset_top = ot
	c.offset_right = orr
	c.offset_bottom = ob
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE


func _connect_signals() -> void:
	if not Game.notify.is_connected(_on_notify):
		Game.notify.connect(_on_notify)


func _on_notify(text: String, kind: String = "info") -> void:
	notify(text, kind)


# ---------------------------------------------------------------- public API

func add_blip(node: Node3D, kind: String) -> void:
	if node == null:
		return
	for b: Dictionary in _blips:
		if b.get("node") == node:
			b["kind"] = kind
			return
	_blips.append({"node": node, "kind": kind})


func remove_blip(node: Node3D) -> void:
	if node == null:
		return
	for i in range(_blips.size() - 1, -1, -1):
		var b: Dictionary = _blips[i]
		var n: Variant = b.get("node")
		if n == node or n == null or not is_instance_valid(n):
			_blips.remove_at(i)


func hint(text: String, duration := 2.5) -> void:
	if _hint_pill != null:
		_hint_pill.show_hint(text, duration)


func notify(text: String, kind := "info") -> void:
	if _notifications != null:
		_notifications.push(text, kind)


func hit_marker(kill := false) -> void:
	if _crosshair != null:
		_crosshair.show_hit(kill)


func damage_flash(amount: float) -> void:
	if _overlay != null:
		_overlay.flash(amount)


func set_hud_visible(v: bool) -> void:
	_hud_on = v
	_refresh()


func set_photo_mode(v: bool) -> void:
	_photo = v
	_refresh()


func is_photo_mode() -> bool:
	return _photo


func show_map(v: bool) -> void:
	if v == _map_open:
		_refresh()
		return
	_map_open = v
	if v:
		_pause_open = false
		_set_tree_paused(false)
		if _map_screen != null:
			_map_screen.set_player(_player_pos, _yaw)
	_refresh()


func show_pause(v: bool) -> void:
	var was := _pause_open
	_pause_open = v
	if v and _pause != null:
		_map_open = false
		_pause.set_session(_state)
		_pause.open()
	_set_tree_paused(v)
	_refresh()
	if was and not v:
		resume_requested.emit()


func show_title(v: bool) -> void:
	_title_open = v
	if v:
		_pause_open = false
		_map_open = false
		_set_tree_paused(false)
		if _title != null:
			_title.prepare()
	_refresh()


func is_menu_open() -> bool:
	return _title_open or _pause_open or _map_open


# ---------------------------------------------------------------- screens glue

func _refresh() -> void:
	if _widgets == null:
		return
	var menu := is_menu_open()
	_widgets.visible = _hud_on and not _photo and not menu
	_map_screen.visible = _map_open and not _photo
	_pause.visible = _pause_open and not _photo
	_title.visible = _title_open and not _photo
	_refresh_mouse()


func _refresh_mouse() -> void:
	var want := Input.MOUSE_MODE_VISIBLE if is_menu_open() else Input.MOUSE_MODE_CAPTURED
	if Game.args.has("autotest"):
		want = Input.MOUSE_MODE_VISIBLE
	if Input.get_mouse_mode() != want:
		Input.set_mouse_mode(want)


func _set_tree_paused(on: bool) -> void:
	var tree := get_tree()
	if tree == null:
		return
	tree.paused = on


func _on_pause_resume() -> void:
	show_pause(false)


func _on_title_start() -> void:
	show_title(false)
	start_requested.emit()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		if _title_open:
			return
		if _photo:
			set_photo_mode(false)
			_consume()
			return
		if _map_open:
			show_map(false)
		else:
			show_pause(not _pause_open)
		_consume()
		return
	if event.is_action_pressed("map"):
		if _title_open or _photo or _pause_open:
			return
		show_map(not _map_open)
		_consume()
		return
	if event.is_action_pressed("photo"):
		if _title_open or _pause_open:
			return
		if _map_open:
			show_map(false)
		set_photo_mode(not _photo)
		_consume()
		return
	if _title_open and (event.is_action_pressed("ui_accept") or event.is_action_pressed("jump")):
		_title.dismiss()
		_consume()


func _consume() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()


# ---------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	var p: Variant = Game.player
	if p != null and p is Node3D:
		var n3: Node3D = p
		_player_pos = Vector2(n3.global_position.x, n3.global_position.z)
	var st := _poll(p)
	if not st.is_empty():
		_state = st
		_apply_state(st, delta)
	if _top_right != null:
		_top_right.set_clock(Game.clock_text())
	if _minimap != null:
		var speed: float = _state.get("speed_kmh", 0.0)
		var driving: bool = _state.get("in_vehicle", false)
		_minimap.set_layout(_layout())
		_minimap.update_state(_player_pos, _yaw, speed, driving, delta)
	if _map_screen != null:
		_map_screen.set_layout(_layout())
	if _map_open and _map_screen != null:
		_map_screen.clock_text = Game.clock_text()
		var money: int = _state.get("money", Game.money)
		_map_screen.money_text = "$ " + Kit.fmt_money(money)
		_map_screen.set_player(_player_pos, _yaw)
		_map_screen.tick(delta)


func _poll(p: Variant) -> Dictionary:
	if p == null:
		return {}
	var s: Variant = p.get_hud_state()
	if s is Dictionary:
		return s
	return {}


func _layout() -> Variant:
	if Game.main == null:
		return null
	var m: Variant = Game.main
	return m.get("layout")


func _apply_state(st: Dictionary, delta: float) -> void:
	var yaw: float = _yaw
	var p: Variant = Game.player
	if p != null:
		var y: Variant = p.get_view_yaw()
		if y is float or y is int:
			yaw = y
	_yaw = yaw
	var max_health: float = st.get("max_health", 100.0)
	var health: float = st.get("health", max_health)
	var armor: float = st.get("armor", 0.0)
	var dead: bool = st.get("dead", false)
	var aiming: bool = st.get("aiming", false)
	var driving: bool = st.get("in_vehicle", false)
	_bars.set_data(health, max_health, armor, dead, delta)
	_top_right.set_state(st)
	_vehicle.set_state(st, delta)
	_crosshair.set_data(aiming, driving, dead)
	_crosshair.queue_redraw()
	_overlay.set_dead(dead, delta)
	var district_v: Variant = st.get("district", "")
	var d: String = district_v
	if not d.is_empty() and d != _district_name:
		if not _district_name.is_empty():
			_district.play(d)
		_district_name = d


# ---------------------------------------------------------------- widgets

class StatusBars extends Control:
	## Thin rounded health and armor bars with micro labels.

	var health := 100.0
	var max_health := 100.0
	var armor := 0.0
	var dead := false
	var _shown_health := 100.0
	var _shown_armor := 0.0
	var _t := 0.0
	var _primed := false

	func set_data(h: float, mh: float, ar: float, is_dead: bool, delta: float) -> void:
		if not _primed:
			_shown_health = h
			_shown_armor = ar
			_primed = true
		max_health = max(mh, 1.0)
		health = clampf(h, 0.0, max_health)
		armor = max(ar, 0.0)
		dead = is_dead
		_t += delta
		_shown_health = Util.damp(_shown_health, health, 9.0, delta)
		_shown_armor = Util.damp(_shown_armor, armor, 9.0, delta)
		queue_redraw()

	func _draw() -> void:
		var frac: float = clampf(_shown_health / max_health, 0.0, 1.0)
		var low := frac < 0.3
		var pulse := 1.0
		if low and not dead:
			pulse = 0.72 + 0.28 * (0.5 + 0.5 * sin(_t * 7.0))
		var hc: Color = Kit.health_color(frac)
		_draw_row(0.0, "HEALTH", int(round(health)), frac, Color(hc.r, hc.g, hc.b, pulse))
		var af: float = clampf(_shown_armor / 100.0, 0.0, 1.0)
		_draw_row(28.0, "ARMOR", int(round(armor)), af, Kit.C_ARMOR)

	func _draw_row(y: float, label: String, value: int, frac: float, col: Color) -> void:
		Kit.draw_caps(self, Vector2(0.0, y + 10.0), label, 9, Kit.C_FAINT)
		Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 1), Vector2(size.x, y + 11.0), str(value), 12,
				Kit.fade(col, 0.9), 2, false)
		var track := Rect2(0.0, y + 15.0, size.x, 8.0)
		Kit.draw_round(self, track, 4.0, Color(0.0, 0.0, 0.0, 0.52))
		if frac > 0.001:
			Kit.draw_round(self, Rect2(0.0, y + 15.0, max(size.x * frac, 8.0), 8.0), 4.0, col)
			Kit.draw_round(self, Rect2(1.0, y + 16.0, max(size.x * frac - 2.0, 4.0), 2.5), 1.5,
					Color(1.0, 1.0, 1.0, 0.22))
		for i in range(1, 4):
			var x: float = size.x * float(i) / 4.0
			draw_line(Vector2(x, y + 15.0), Vector2(x, y + 23.0), Color(0.0, 0.0, 0.0, 0.35), 1.0)
		draw_rect(track, Color(1.0, 1.0, 1.0, 0.08), false, 1.0)


class TopRight extends Control:
	## Cash, wanted stars, clock and weapon readout, right aligned.

	var money := 0
	var wanted := 0
	var clock := "--:--"
	var weapon_name := ""
	var ammo_mag := 0
	var ammo_reserve := 0
	var weapon_icon := 0
	var _money_shown := 0.0
	var _delta_amt := 0
	var _delta_t := 0.0
	var _t := 0.0
	var _primed := false

	func set_state(st: Dictionary) -> void:
		var m: int = st.get("money", money)
		if not _primed:
			_money_shown = m
			_primed = true
		elif m != money:
			_delta_amt = m - money
			_delta_t = 1.5
		money = m
		var w: int = st.get("wanted", wanted)
		wanted = clampi(w, 0, 5)
		var wname: String = st.get("weapon_name", weapon_name)
		weapon_name = wname
		var mag: int = st.get("ammo_mag", ammo_mag)
		ammo_mag = mag
		var res: int = st.get("ammo_reserve", ammo_reserve)
		ammo_reserve = res
		var icon: int = st.get("weapon_icon", weapon_icon)
		weapon_icon = clampi(icon, 0, 5)

	func set_clock(text: String) -> void:
		if text == clock:
			return
		clock = text
		queue_redraw()

	func _process(delta: float) -> void:
		_t += delta
		var prev := _money_shown
		var target := float(money)
		_money_shown = Util.damp(_money_shown, target, 8.0, delta)
		if absf(_money_shown - target) < 0.7:
			_money_shown = target
		if _delta_t > 0.0:
			_delta_t = max(_delta_t - delta, 0.0)
		if not is_equal_approx(prev, _money_shown) or _delta_t > 0.0 or wanted > 0:
			queue_redraw()

	func _draw() -> void:
		var right := size.x
		var fm := Kit.spaced(Kit.F_HEAVY, 1)
		var fc := Kit.spaced(Kit.F_MED, 2)
		var m_txt := Kit.fmt_money(int(round(_money_shown)))
		Kit.draw_text(self, fm, Vector2(right, 46.0), m_txt, 42, Kit.C_MONEY, 2)
		var mw := Kit.text_width(fm, m_txt, 42)
		Kit.draw_text(self, fc, Vector2(right - mw - 12.0, 44.0), "$", 22, Kit.fade(Kit.C_MONEY, 0.72), 2)
		if _delta_t > 0.0 and _delta_amt != 0:
			var a: float = clampf(_delta_t / 1.5, 0.0, 1.0)
			var dy: float = (1.0 - a) * -14.0
			var sign_txt := "+" if _delta_amt > 0 else "-"
			var dtxt := sign_txt + "$" + Kit.fmt_money(absi(_delta_amt))
			Kit.draw_text(self, fc, Vector2(right - mw - 30.0, 42.0 + dy), dtxt, 15, Color(1.0, 1.0, 1.0, 0.8 * a), 2)
		# wanted stars
		var star_r := 13.0
		var gap := 7.0
		var total: float = 5.0 * star_r * 2.0 + 4.0 * gap
		var x0 := right - total + star_r
		for i in 5:
			var c := Vector2(x0 + float(i) * (star_r * 2.0 + gap), 74.0)
			var poly := Kit.star(c, star_r, star_r * 0.44, 5)
			if i < wanted:
				var a := 0.78 + 0.22 * sin(_t * 3.2 + float(i) * 0.7)
				if wanted >= 3:
					a *= 0.55 + 0.45 * (0.5 + 0.5 * sin(_t * 7.0))
				a = clampf(a, 0.12, 1.0)
				draw_colored_polygon(poly, Color(Kit.C_AMBER.r, Kit.C_AMBER.g, Kit.C_AMBER.b, a))
				draw_colored_polygon(Kit.star(c, star_r * 0.58, star_r * 0.24, 5), Color(1.0, 1.0, 1.0, 0.20 * a))
			else:
				draw_colored_polygon(poly, Color(1.0, 1.0, 1.0, 0.14))
		# clock
		var fclk := Kit.spaced(Kit.F_HEAVY, 3)
		Kit.draw_text(self, fclk, Vector2(right, 122.0), clock, 25, Kit.C_TEXT, 2)
		var cw := Kit.text_width(fclk, clock, 25)
		var mx := right - cw - 20.0
		var night: bool = Game.time_of_day < 6.4 or Game.time_of_day > 19.6
		if night:
			draw_circle(Vector2(mx, 114.0), 6.0, Color(0.85, 0.90, 1.0, 0.75), false, 1.6, true)
		else:
			draw_circle(Vector2(mx, 114.0), 4.6, Color(Kit.C_AMBER.r, Kit.C_AMBER.g, Kit.C_AMBER.b, 0.85))
		# weapon
		Kit.draw_text(self, Kit.spaced(Kit.F_MED, 4), Vector2(right, 158.0), weapon_name.to_upper(), 14,
				Kit.C_DIM, 2)
		if weapon_icon == 0:
			Kit.draw_weapon_icon(self, 0, Vector2(right - 18.0, 190.0), 30.0, Kit.C_DIM)
			return
		var fa := Kit.spaced(Kit.F_HEAVY, 0)
		var fr := Kit.spaced(Kit.F_MED, 1)
		var mag_txt := str(ammo_mag)
		var res_txt := "/ " + str(ammo_reserve)
		var mag_w := Kit.text_width(fa, mag_txt, 32)
		var res_w := Kit.text_width(fr, res_txt, 15)
		var icon_w := 46.0
		var total_w := icon_w + 8.0 + mag_w + 8.0 + res_w
		var x := right - total_w
		Kit.draw_weapon_icon(self, weapon_icon, Vector2(x + icon_w * 0.5, 190.0), 32.0, Kit.C_TEXT)
		Kit.draw_text(self, fa, Vector2(x + icon_w + 8.0, 200.0), mag_txt, 32, Kit.C_TEXT, 0)
		Kit.draw_text(self, fr, Vector2(x + icon_w + 8.0 + mag_w + 8.0, 198.0), res_txt, 15, Kit.C_DIM, 0)


class VehiclePanel extends Control:
	## Big speed readout, vehicle name, radio station and damage bar.

	var speed := 0.0
	var vehicle_name := ""
	var radio := ""
	var health := 1.0
	var active := false
	var _shown_speed := 0.0
	var _show := 0.0

	func set_state(st: Dictionary, delta: float) -> void:
		var sp: float = st.get("speed_kmh", 0.0)
		speed = sp
		var vn: String = st.get("vehicle_name", "")
		vehicle_name = vn
		var rd: String = st.get("radio", "")
		radio = rd
		var vh: float = st.get("vehicle_health", 1.0)
		health = clampf(vh, 0.0, 1.0)
		var drv: bool = st.get("in_vehicle", false)
		active = drv
		_shown_speed = Util.damp(_shown_speed, speed, 7.0, delta)
		_show = Util.damp(_show, 1.0 if active else 0.0, 9.0, delta)
		if not active and _show < 0.02:
			_show = 0.0
		queue_redraw()

	func _draw() -> void:
		if _show <= 0.02:
			return
		var a := _show
		var right := size.x
		var dy: float = (1.0 - a) * 18.0
		var text_col := Kit.fade(Kit.C_TEXT, a)
		var fs := Kit.spaced(Kit.F_HEAVY, -2)
		var s_txt := str(int(round(_shown_speed)))
		Kit.draw_text(self, fs, Vector2(right, 92.0 + dy), s_txt, 92, text_col, 2)
		var sw := Kit.text_width(fs, s_txt, 92)
		Kit.draw_caps(self, Vector2(right - sw - 18.0, 88.0 + dy), "km/h", 13, Kit.fade(Kit.C_CYAN, a), 2)
		Kit.draw_text(self, Kit.spaced(Kit.F_MED, 5), Vector2(right, 126.0 + dy), vehicle_name.to_upper(), 17,
				Kit.fade(Kit.C_DIM, a), 2)
		if not radio.is_empty():
			var rt := "RADIO  " + radio.replace("_", " ").to_upper()
			Kit.draw_text(self, Kit.spaced(Kit.F_MED, 2), Vector2(right, 152.0 + dy), rt, 13,
					Kit.fade(Kit.C_CYAN, 0.75 * a), 2)
		var bar := Rect2(right - 300.0, 176.0 + dy, 300.0, 8.0)
		Kit.draw_caps(self, Vector2(right - 300.0, 170.0 + dy), "condition", 9, Kit.fade(Kit.C_FAINT, a))
		Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 1), Vector2(right, 170.0 + dy), "%d%%" % int(round(health * 100.0)),
				12, Kit.fade(_health_color(), a), 2, false)
		Kit.draw_round(self, bar, 4.0, Color(0.0, 0.0, 0.0, 0.5 * a))
		if health > 0.002:
			Kit.draw_round(self, Rect2(bar.position.x, bar.position.y, max(bar.size.x * health, 8.0), 8.0), 4.0,
					Kit.fade(_health_color(), a))
		draw_rect(Rect2(right - 2.0, 0.0, 2.0, 190.0), Kit.fade(Kit.C_CYAN, 0.22 * a))

	func _health_color() -> Color:
		if health < 0.3:
			return Kit.C_HEALTH_LOW
		if health < 0.65:
			return Kit.C_AMBER
		return Kit.C_HEALTH


class DistrictTitle extends Control:
	## Letter spaced district name that slides in and fades out.

	var _name := ""
	var _t := 0.0
	var _dur := 4.6
	var _active := false

	func _ready() -> void:
		visible = false

	func play(n: String) -> void:
		_name = n.to_upper()
		_t = 0.0
		_active = true
		visible = true
		queue_redraw()

	func _process(delta: float) -> void:
		if not _active:
			return
		_t += delta
		if _t >= _dur:
			_active = false
			visible = false
			return
		queue_redraw()

	func _draw() -> void:
		if _name.is_empty():
			return
		var a := 1.0
		if _t < 0.38:
			a = _t / 0.38
		elif _t > _dur - 0.9:
			a = clampf((_dur - _t) / 0.9, 0.0, 1.0)
		var slide: float = 1.0 - clampf(_t / 0.5, 0.0, 1.0)
		slide = slide * slide * -52.0
		var cx := size.x * 0.5 + slide
		var fl := Kit.spaced(Kit.F_HEAVY, 14)
		Kit.draw_caps(self, Vector2(cx, 16.0), "now entering", 11, Kit.fade(Kit.C_FAINT, a), 1)
		Kit.draw_text(self, fl, Vector2(cx, 66.0), _name, 46, Kit.fade(Kit.C_TEXT, a), 1)
		var tw := Kit.text_width(fl, _name, 46)
		Kit.hline(self, cx - tw * 0.5 - 30.0, cx + tw * 0.5 + 30.0, 82.0, Kit.fade(Color(1.0, 1.0, 1.0, 0.18), a), 1.0)
		Kit.accent_rule(self, cx - 44.0, 84.0, 88.0, Kit.fade(Kit.C_CYAN, a), 2.0)


class NotificationStack extends Control:
	## Top left stack: slides in from the left, fades out after four seconds.

	const LIFE := 4.0
	const ROW := 50.0

	var _items: Array = []

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func push(text: String, kind := "info") -> void:
		if text.strip_edges().is_empty():
			return
		_items.push_front({"text": text, "kind": kind, "t": 0.0})
		while _items.size() > 5:
			_items.pop_back()
		queue_redraw()

	func clear() -> void:
		_items.clear()
		queue_redraw()

	func _process(delta: float) -> void:
		if _items.is_empty():
			return
		var dirty := false
		for i in range(_items.size() - 1, -1, -1):
			var it: Dictionary = _items[i]
			it["t"] = float(it["t"]) + delta
			if float(it["t"]) > LIFE:
				_items.remove_at(i)
				dirty = true
		if dirty or not _items.is_empty():
			queue_redraw()

	func _kind_color(kind: String) -> Color:
		match kind:
			"money":
				return Kit.C_MONEY
			"wanted", "warn":
				return Kit.C_AMBER
			"bad", "fail":
				return Kit.C_MAGENTA
			_:
				return Kit.C_TEXT

	func _draw() -> void:
		var f := Kit.spaced(Kit.F_MED, 1)
		for i in _items.size():
			var it: Dictionary = _items[i]
			var t: float = it["t"]
			var alpha := 1.0
			if t < 0.26:
				alpha = t / 0.26
			elif t > LIFE - 0.7:
				alpha = clampf((LIFE - t) / 0.7, 0.0, 1.0)
			var slide: float = (1.0 - clampf(t / 0.26, 0.0, 1.0)) * -46.0
			var text := String(it["text"])
			if text.length() > 54:
				text = text.substr(0, 51) + "..."
			var col := _kind_color(String(it["kind"]))
			var tw := Kit.text_width(f, text, 16)
			var w: float = clampf(tw + 54.0, 220.0, size.x)
			var y: float = float(i) * ROW
			var pill := Rect2(slide, y, w, 42.0)
			Kit.draw_round(self, pill, 10.0, Color(0.031, 0.039, 0.063, 0.80 * alpha))
			draw_polyline(Kit.round_rect(pill, 10.0), Color(1.0, 1.0, 1.0, 0.09 * alpha), 1.0)
			Kit.draw_round(self, Rect2(pill.position.x + 6.0, pill.position.y + 8.0, 3.0, 26.0), 1.5,
					Kit.fade(col, 0.9 * alpha))
			var tinted: Color = Kit.C_TEXT.lerp(col, 0.55)
			Kit.draw_text(self, f, Vector2(pill.position.x + 20.0, pill.position.y + 27.0), text, 16,
					Kit.fade(tinted, alpha))
			draw_rect(Rect2(pill.position.x + 10.0, pill.position.y + 0.5, pill.size.x - 10.0, 1.0),
					Kit.fade(Color(1.0, 1.0, 1.0, 0.10), alpha))


class HintPill extends Control:
	## Bottom centre context prompt, e.g. "F   Enter vehicle".

	var _key := ""
	var _text := ""
	var _t := 0.0
	var _life := 0.0
	var _on := false

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func show_hint(text: String, duration := 2.5) -> void:
		var parts := Kit.split_hint(text)
		_key = String(parts[0])
		_text = String(parts[1])
		if _text.is_empty():
			_on = false
			queue_redraw()
			return
		_t = 0.0
		_life = max(duration, 0.3)
		_on = true
		queue_redraw()

	func _process(delta: float) -> void:
		if not _on:
			return
		_t += delta
		if _t > _life + 0.4:
			_on = false
		queue_redraw()

	func _draw() -> void:
		if not _on or _text.is_empty():
			return
		var a := 1.0
		if _t < 0.18:
			a = _t / 0.18
		elif _t > _life:
			a = clampf(1.0 - (_t - _life) / 0.4, 0.0, 1.0)
		var slide: float = (1.0 - clampf(_t / 0.22, 0.0, 1.0)) * 12.0
		if _t > _life:
			slide = (1.0 - a) * 8.0
		var f := Kit.spaced(Kit.F_MED, 1)
		var tw := Kit.text_width(f, _text, 18)
		var cap_w := 0.0
		if not _key.is_empty():
			cap_w = max(30.0, Kit.text_width(Kit.spaced(Kit.F_HEAVY, 1), _key, 15) + 18.0)
		var content_w: float = cap_w + (14.0 if cap_w > 0.0 else 0.0) + tw
		var pill_w: float = content_w + 44.0
		var pill_h := 48.0
		var x: float = (size.x - pill_w) * 0.5
		var y: float = 8.0 + slide
		var pill := Rect2(x, y, pill_w, pill_h)
		Kit.draw_round(self, Rect2(pill.position + Vector2(0.0, 3.0), pill.size), 24.0,
				Color(0.0, 0.0, 0.0, 0.32 * a))
		Kit.draw_round(self, pill, 24.0, Color(0.031, 0.039, 0.063, 0.80 * a))
		draw_polyline(Kit.round_rect(pill, 24.0), Color(1.0, 1.0, 1.0, 0.10 * a), 1.0)
		var cx: float = pill.position.x + 22.0
		if cap_w > 0.0:
			Kit.draw_key_cap(self, Rect2(cx, y + 10.0, cap_w, 28.0), _key, Color(0.208, 0.878, 1.0, a))
			cx += cap_w + 14.0
		Kit.draw_text(self, f, Vector2(cx, y + 31.0), _text, 18, Kit.fade(Kit.C_TEXT, a), 0, true)


class Crosshair extends Control:
	## Centre dot; a ring while aiming; a flash on hit.

	var aiming := false
	var in_vehicle := false
	var dead := false
	var _hit_t := 0.0
	var _hit_kill := false

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_data(aim: bool, veh: bool, is_dead: bool) -> void:
		if aiming == aim and in_vehicle == veh and dead == is_dead:
			return
		aiming = aim
		in_vehicle = veh
		dead = is_dead
		queue_redraw()

	func show_hit(kill := false) -> void:
		_hit_t = 0.26
		_hit_kill = kill
		queue_redraw()

	func _process(delta: float) -> void:
		if _hit_t > 0.0:
			_hit_t = max(_hit_t - delta, 0.0)
			queue_redraw()
		elif aiming:
			queue_redraw()

	func _draw() -> void:
		if in_vehicle or dead:
			return
		var c := size * 0.5
		var cyan := Kit.C_CYAN
		draw_circle(c, 5.0, Color(0.0, 0.0, 0.0, 0.35))
		draw_circle(c, 1.9, Color(1.0, 1.0, 1.0, 0.92))
		if aiming:
			draw_circle(c, 15.0, Color(cyan.r, cyan.g, cyan.b, 0.85), false, 1.6, true)
			for i in 4:
				var d := Vector2(cos(PI * 0.5 * float(i)), sin(PI * 0.5 * float(i)))
				draw_line(c + d * 20.0, c + d * 26.0, Color(cyan.r, cyan.g, cyan.b, 0.75), 1.6, true)
		if _hit_t > 0.0:
			var a: float = clampf(_hit_t / 0.26, 0.0, 1.0)
			var col: Color = Kit.C_MAGENTA if _hit_kill else Color(1.0, 1.0, 1.0, 1.0)
			for i in 4:
				var ang := PI * 0.25 + PI * 0.5 * float(i)
				var d := Vector2(cos(ang), sin(ang))
				draw_line(c + d * (8.0 + (1.0 - a) * 5.0), c + d * (16.0 + (1.0 - a) * 7.0),
						Color(col.r, col.g, col.b, a), 2.2, true)


class Overlay extends Control:
	## Damage vignette, death vignette and the knocked out title.

	var _damage := 0.0
	var _dead := false
	var _dead_t := 0.0

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func flash(amount: float) -> void:
		_damage = clampf(_damage + absf(amount) * 0.012, 0.18, 1.0)
		queue_redraw()

	func set_dead(v: bool, delta: float) -> void:
		if v != _dead:
			_dead = v
			_dead_t = 0.0
			queue_redraw()
		_damage = max(_damage - delta * 1.7, 0.0)
		if _dead:
			_dead_t = min(_dead_t + delta, 3600.0)
			queue_redraw()
		elif _damage > 0.001:
			queue_redraw()

	func _draw() -> void:
		var rect := Rect2(Vector2.ZERO, size)
		if _damage > 0.01:
			draw_texture_rect(Kit.vignette_tex(), rect, false, Color(1.0, 0.13, 0.20, 0.52 * _damage))
		if not _dead:
			return
		var pulse := 0.5 + 0.5 * sin(_dead_t * 1.6)
		draw_rect(rect, Color(0.03, 0.0, 0.01, 0.32))
		draw_texture_rect(Kit.vignette_tex(), rect, false, Color(0.55, 0.02, 0.07, 0.42 + 0.14 * pulse))
		var a: float = clampf(_dead_t / 0.9, 0.0, 1.0)
		var fl := Kit.spaced(Kit.F_HEAVY, 20)
		var cx := size.x * 0.5
		var cy := size.y * 0.46
		Kit.draw_text(self, fl, Vector2(cx, cy), "KNOCKED OUT", 84, Color(1.0, 1.0, 1.0, a), 1)
		var tw := Kit.text_width(fl, "KNOCKED OUT", 84)
		Kit.hline(self, cx - tw * 0.5 - 24.0, cx + tw * 0.5 + 24.0, cy + 18.0,
				Color(1.0, 1.0, 1.0, 0.22 * a), 1.0)
		Kit.accent_rule(self, cx - 130.0, cy + 20.0, 260.0, Color(Kit.C_MAGENTA.r, Kit.C_MAGENTA.g,
				Kit.C_MAGENTA.b, a), 2.0)
		var pa: float = a * (0.55 + 0.45 * pulse)
		Kit.draw_text(self, Kit.spaced(Kit.F_MED, 6), Vector2(cx, cy + 76.0), "PRESS ENTER TO RESPAWN", 20,
				Color(0.949, 0.961, 0.980, pa), 1)
