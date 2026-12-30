class_name Menus
extends RefCounted
## Title screen and pause menu (settings + controls) for NEON TIDE.
## Everything is drawn with the shared palette or built from custom styleboxes;
## no default Godot control look survives.

const Kit := preload("res://scripts/ui/ui_kit.gd")

const CONTROLS_LEFT := [
	"move_forward", "move_back", "move_left", "move_right", "sprint", "jump", "interact", "use",
	"reload", "fire", "aim", "weapon_next", "weapon_prev", "weapon_1", "weapon_2", "weapon_3",
]
const CONTROLS_RIGHT := [
	"weapon_4", "weapon_5", "throttle_up", "throttle_down", "handbrake", "horn", "lights", "radio_next",
	"look_back", "camera_mode", "time_skip", "pause", "map", "photo", "fullscreen", "quality_cycle",
	"cheat_weapons",
]


# ---------------------------------------------------------------- title screen

class TitleScreen extends Control:
	## Full screen title card over the live 3D world. A click or Enter starts.

	signal start_requested

	var _pulse := 0.0
	var _fired := false
	var _hover := false

	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		set_process(true)

	func _process(delta: float) -> void:
		_pulse += delta
		queue_redraw()

	func prepare() -> void:
		_fired = false
		_pulse = 0.0
		queue_redraw()

	func dismiss() -> void:
		if _fired:
			return
		_fired = true

		Kit.play_click()
		start_requested.emit()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				accept_event()
				dismiss()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_ENTER:
			_hover = true
		elif what == NOTIFICATION_MOUSE_EXIT:
			_hover = false

	func _draw() -> void:
		if size.x < 320.0 or size.y < 200.0:
			return
		var s := size
		# scrims: keep the type legible over the brightest sky
		draw_rect(Rect2(Vector2.ZERO, s), Color(0.004, 0.008, 0.016, 0.30))
		draw_texture_rect(Kit.vgrad_tex(Color(0.004, 0.010, 0.020, 0.94), Color(0.004, 0.010, 0.020, 0.0)),
				Rect2(0.0, 0.0, s.x * 0.66, s.y), false, Color.WHITE, true)
		draw_texture_rect(Kit.vgrad_tex(Color(0.0, 0.0, 0.0, 0.0), Color(0.003, 0.006, 0.012, 0.88)),
				Rect2(0.0, s.y * 0.52, s.x, s.y * 0.48), false)
		draw_texture_rect(Kit.vignette_tex(), Rect2(Vector2.ZERO, s), false, Color(0.0, 0.0, 0.0, 0.55))
		# title block
		var heavy := Kit.spaced(Kit.F_HEAVY, 16)
		var x := s.x * 0.078
		var base := s.y * 0.44
		var px: int = clampi(int(s.y * 0.122), 64, 150)
		var w_neon := Kit.text_width(heavy, "NEON", px)
		Kit.draw_text(self, heavy, Vector2(x, base), "NEON", px, Kit.C_CYAN)
		Kit.draw_text(self, heavy, Vector2(x + w_neon + px * 0.26, base), "TIDE", px, Kit.C_MAGENTA)
		var rule_y := base + 30.0
		Kit.hline(self, x, x + px * 4.4, rule_y, Color(1.0, 1.0, 1.0, 0.22), 1.0)
		Kit.accent_rule(self, x, rule_y, px * 2.4, Kit.C_CYAN, 2.0)
		Kit.draw_text(self, Kit.spaced(Kit.F_MED, 14), Vector2(x + 3.0, rule_y + 46.0), "SAN VERANO", 26,
				Kit.C_DIM)
		# call to action
		var a := 0.55 + 0.45 * (0.5 + 0.5 * sin(_pulse * 3.2)) + (0.12 if _hover else 0.0)
		var cta := Kit.spaced(Kit.F_HEAVY, 9)
		var cta_y := rule_y + 178.0
		var label := "CLICK TO PLAY"
		Kit.draw_text(self, cta, Vector2(x, cta_y), label, 22, Color(Kit.C_CYAN.r, Kit.C_CYAN.g, Kit.C_CYAN.b, a))
		var cw := Kit.text_width(cta, label, 22)
		var pulse_x := x + cw + 26.0 + sin(_pulse * 3.2) * 5.0
		draw_colored_polygon(PackedVector2Array([
			Vector2(pulse_x, cta_y - 14.0), Vector2(pulse_x + 11.0, cta_y - 7.0), Vector2(pulse_x, cta_y)
		]), Color(Kit.C_CYAN.r, Kit.C_CYAN.g, Kit.C_CYAN.b, a))
		Kit.draw_text(self, Kit.spaced(Kit.F_MED, 3), Vector2(x, cta_y + 36.0),
				"or press enter  ·  esc pauses  ·  m opens the map", 14, Kit.C_FAINT)
		# controls block, bottom right
		var rows := [
			["Move", "WASD"], ["Sprint", "Shift"], ["Jump", "Space"], ["Interact", "F"],
			["Use", "E"], ["Reload", "R"], ["Fire", "LMB"], ["Aim", "RMB"],
			["Enter vehicle", "F"], ["Radio", "G"], ["Map", "M"], ["Photo", "P"],
		]
		var col_w := 236.0
		var row_h := 30.0
		var block_x := s.x - col_w * 2.0 - 150.0
		var block_y := s.y - row_h * 6.0 - 116.0
		Kit.draw_caps(self, Vector2(block_x, block_y - 34.0), "controls", 12, Kit.C_FAINT)
		Kit.hline(self, block_x, s.x - 150.0, block_y - 22.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		var f_name := Kit.spaced(Kit.F_REG, 1)
		var f_key := Kit.spaced(Kit.F_SEMI, 1)
		for i in rows.size():
			var col: int = int(float(i) / 6.0)
			var row: int = i % 6
			var rx: float = block_x + float(col) * col_w
			var ry: float = block_y + float(row) * row_h
			Kit.draw_text(self, f_name, Vector2(rx, ry), rows[i][0], 14, Kit.C_DIM, 0, false)
			Kit.draw_text(self, f_key, Vector2(rx + col_w - 30.0, ry), rows[i][1], 14, Kit.C_CYAN, 2, false)
		Kit.draw_caps(self, Vector2(x, s.y - 44.0), "neon tide  ·  open world coastal sandbox", 11, Kit.C_FAINT)


# ---------------------------------------------------------------- settings widgets

class SliderRow extends Control:
	signal changed(value: float)
	signal committed(value: float)

	var label_text := ""
	var value := 0.5
	var min_value := 0.0
	var max_value := 1.0
	var step := 0.01
	var display_scale := 100.0
	var decimals := 0
	var suffix := "%"
	var accent := Kit.C_CYAN
	var _hover := false
	var _drag := false
	var _anim := 0.5

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		custom_minimum_size = Vector2(0.0, 62.0)
		_anim = _t_of(value)
		mouse_entered.connect(_on_hover.bind(true))
		mouse_exited.connect(_on_hover.bind(false))

	func _on_hover(on: bool) -> void:
		_hover = on
		queue_redraw()

	func setup(p_label: String, p_value: float, p_min: float, p_max: float, p_step: float) -> void:
		label_text = p_label
		value = p_value
		min_value = p_min
		max_value = p_max
		step = p_step
		_anim = _t_of(value)

	func set_value(v: float) -> void:
		value = clampf(v, min_value, max_value)
		_anim = _t_of(value)
		queue_redraw()

	func _t_of(v: float) -> float:
		if max_value <= min_value:
			return 0.0
		return clampf((v - min_value) / (max_value - min_value), 0.0, 1.0)

	func _value_text() -> String:
		var v: float = value * display_scale
		if decimals <= 0:
			return "%d%s" % [int(round(v)), suffix]
		return String.num(v, decimals) + suffix

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT:
				if mb.pressed:
					_drag = true
					_apply_x(mb.position.x)
					accept_event()
				elif _drag:
					_drag = false
					accept_event()
					committed.emit(value)
		elif event is InputEventMouseMotion and _drag:
			_apply_x((event as InputEventMouseMotion).position.x)
			accept_event()

	func _apply_x(px: float) -> void:
		var pad := 2.0
		var w: float = max(size.x - pad * 2.0, 1.0)
		var t := clampf((px - pad) / w, 0.0, 1.0)
		var v: float = min_value + t * (max_value - min_value)
		if step > 0.0:
			v = snappedf(v, step)
		v = clampf(v, min_value, max_value)
		if is_equal_approx(v, value):
			return
		value = v
		_anim = _t_of(value)
		queue_redraw()
		changed.emit(value)

	func _draw() -> void:
		var f := Kit.spaced(Kit.F_MED, 1)
		Kit.draw_text(self, f, Vector2(0.0, 20.0), label_text, 17, Kit.C_DIM if not _hover else Kit.C_TEXT)
		var fv := Kit.spaced(Kit.F_HEAVY, 1)
		Kit.draw_text(self, fv, Vector2(size.x, 20.0), _value_text(), 17, accent, 2)
		var ty := 42.0
		var track := Rect2(0.0, ty, size.x, 6.0)
		draw_rect(track, Color(1.0, 1.0, 1.0, 0.08 if not _hover else 0.14))
		var fill_w: float = max(size.x * _anim, 6.0)
		draw_rect(Rect2(0.0, ty, fill_w, 6.0), Color(accent.r, accent.g, accent.b, 0.85))
		draw_circle(Vector2(fill_w, ty + 3.0), 7.5 if _hover else 6.5, Color(0.02, 0.03, 0.05, 0.9))
		draw_circle(Vector2(fill_w, ty + 3.0), 5.0 if _hover else 4.2, accent)
		# tick marks
		for i in 5:
			var tx: float = size.x * float(i) / 4.0
			draw_line(Vector2(tx, ty + 12.0), Vector2(tx, ty + 16.0), Color(1.0, 1.0, 1.0, 0.12), 1.0)


class ToggleRow extends Control:
	signal changed(on: bool)

	var label_text := ""
	var is_on := false
	var accent := Kit.C_CYAN
	var _hover := false
	var _anim := 0.0

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		custom_minimum_size = Vector2(0.0, 54.0)
		mouse_entered.connect(_on_hover.bind(true))
		mouse_exited.connect(_on_hover.bind(false))

	func _on_hover(on: bool) -> void:
		_hover = on
		queue_redraw()

	func setup(p_label: String, p_on: bool) -> void:
		label_text = p_label
		is_on = p_on
		_anim = 1.0 if is_on else 0.0

	func set_on(v: bool) -> void:
		is_on = v
		_anim = 1.0 if v else 0.0
		queue_redraw()

	func _process(delta: float) -> void:
		var target := 1.0 if is_on else 0.0
		if absf(_anim - target) > 0.002:
			_anim = Util.damp(_anim, target, 18.0, delta)
			queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				is_on = not is_on
				Kit.play_click()
				queue_redraw()
				changed.emit(is_on)
				accept_event()

	func _draw() -> void:
		var f := Kit.spaced(Kit.F_MED, 1)
		Kit.draw_text(self, f, Vector2(0.0, 26.0), label_text, 17, Kit.C_TEXT if _hover else Kit.C_DIM)
		var w := 54.0
		var h := 28.0
		var x: float = size.x - w
		var y := 10.0
		var bg := Color(1.0, 1.0, 1.0, 0.10) if not _hover else Color(1.0, 1.0, 1.0, 0.16)
		draw_rect(Rect2(x, y, w, h), bg)
		var on_col := Color(accent.r, accent.g, accent.b, 0.22 + 0.55 * _anim)
		draw_rect(Rect2(x, y, w, h), on_col)
		var knob_x: float = x + h * 0.5 + _anim * (w - h)
		draw_circle(Vector2(knob_x, y + h * 0.5), h * 0.5 - 3.0,
				accent.lerp(Kit.C_TEXT, 0.25) if _anim > 0.5 else Color(0.75, 0.80, 0.88, 0.9))
		draw_rect(Rect2(x, y, w, h), Color(1.0, 1.0, 1.0, 0.14 if _hover else 0.07), false, 1.0)


class SegmentedRow extends Control:
	signal changed(index: int)

	var label_text := ""
	var options: Array = []
	var index := 0
	var accent := Kit.C_CYAN
	var _hover := -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		custom_minimum_size = Vector2(0.0, 82.0)
		mouse_exited.connect(func() -> void:
			_hover = -1
			queue_redraw())

	func setup(p_label: String, p_options: Array, p_index: int) -> void:
		label_text = p_label
		options = p_options
		index = p_index

	func set_index(i: int) -> void:
		index = i
		queue_redraw()

	func _seg_rect(i: int) -> Rect2:
		var n: int = max(options.size(), 1)
		var gap := 8.0
		var w: float = (size.x - gap * float(n - 1)) / float(n)
		return Rect2(float(i) * (w + gap), 30.0, w, 44.0)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var m := event as InputEventMouseMotion
			var h := -1
			for i in options.size():
				if _seg_rect(i).has_point(m.position):
					h = i
			if h != _hover:
				_hover = h
				queue_redraw()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				for i in options.size():
					if _seg_rect(i).has_point(mb.position):
						if i != index:
							index = i
							Kit.play_click()
							changed.emit(i)
						accept_event()
						queue_redraw()
						return

	func _draw() -> void:
		var f := Kit.spaced(Kit.F_MED, 1)
		Kit.draw_text(self, f, Vector2(0.0, 18.0), label_text, 17, Kit.C_DIM)
		var fl := Kit.spaced(Kit.F_MED, 2)
		for i in options.size():
			var r := _seg_rect(i)
			var active := i == index
			var bg := Color(1.0, 1.0, 1.0, 0.06)
			var border := Color(1.0, 1.0, 1.0, 0.10)
			if active:
				bg = Color(accent.r, accent.g, accent.b, 0.16)
				border = Color(accent.r, accent.g, accent.b, 0.75)
			elif i == _hover:
				bg = Color(1.0, 1.0, 1.0, 0.11)
				border = Color(1.0, 1.0, 1.0, 0.22)
			draw_rect(r, bg)
			draw_rect(r, border, false, 1.0)
			var col := accent if active else Kit.C_DIM
			Kit.draw_text(self, fl, Vector2(r.get_center().x, r.get_center().y + 6.0),
					String(options[i]).to_upper(), 14, col, 1, not active)
			if active:
				draw_rect(Rect2(r.position.x + 8.0, r.end.y - 3.0, r.size.x - 16.0, 2.0), accent)


# ---------------------------------------------------------------- settings page

class SettingsPage extends Control:
	## Display / audio / input settings, applied live and persisted on commit.

	var quality_row: SegmentedRow
	var scale_row: SliderRow
	var fullscreen_row: ToggleRow
	var master_row: SliderRow
	var music_row: SliderRow
	var effects_row: SliderRow
	var sens_row: SliderRow
	var invert_row: ToggleRow
	var radio_row: ToggleRow

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_PASS
		_build()

	func _build() -> void:
		quality_row = SegmentedRow.new()
		quality_row.setup("Quality preset", Game.QUALITY_NAMES, int(Game.settings["quality"]))
		_place(quality_row, Vector2(0.0, 34.0), Vector2(540.0, 82.0))
		quality_row.changed.connect(_on_quality)

		scale_row = SliderRow.new()
		scale_row.setup("Render scale", float(Game.settings["render_scale"]), 0.5, 1.0, 0.05)
		scale_row.suffix = "%"
		_place(scale_row, Vector2(0.0, 128.0), Vector2(540.0, 62.0))
		scale_row.changed.connect(_on_scale)
		scale_row.committed.connect(func(_v: float) -> void: _commit())

		fullscreen_row = ToggleRow.new()
		fullscreen_row.setup("Fullscreen", bool(Game.settings["fullscreen"]))
		_place(fullscreen_row, Vector2(0.0, 200.0), Vector2(540.0, 54.0))
		fullscreen_row.changed.connect(_on_fullscreen)

		master_row = SliderRow.new()
		master_row.setup("Master volume", float(Game.settings["vol_master"]), 0.0, 1.0, 0.02)
		_place(master_row, Vector2(0.0, 316.0), Vector2(540.0, 62.0))
		master_row.changed.connect(_on_volume.bind("vol_master"))
		master_row.committed.connect(func(_v: float) -> void: _commit())

		music_row = SliderRow.new()
		music_row.setup("Music volume", float(Game.settings["vol_music"]), 0.0, 1.0, 0.02)
		music_row.accent = Kit.C_MAGENTA
		_place(music_row, Vector2(0.0, 388.0), Vector2(540.0, 62.0))
		music_row.changed.connect(_on_volume.bind("vol_music"))
		music_row.committed.connect(func(_v: float) -> void: _commit())

		effects_row = SliderRow.new()
		effects_row.setup("Effects volume", float(Game.settings["vol_sfx"]), 0.0, 1.0, 0.02)
		effects_row.accent = Kit.C_AMBER
		_place(effects_row, Vector2(0.0, 460.0), Vector2(540.0, 62.0))
		effects_row.changed.connect(_on_volume.bind("vol_sfx"))
		effects_row.committed.connect(func(_v: float) -> void: _commit())

		sens_row = SliderRow.new()
		sens_row.setup("Mouse sensitivity", float(Game.settings["mouse_sens"]), 0.2, 2.5, 0.05)
		sens_row.display_scale = 100.0
		sens_row.decimals = 0
		_place(sens_row, Vector2(620.0, 34.0), Vector2(540.0, 62.0))
		sens_row.changed.connect(_on_sens)
		sens_row.committed.connect(func(_v: float) -> void: _commit())

		invert_row = ToggleRow.new()
		invert_row.setup("Invert vertical look", bool(Game.settings["invert_y"]))
		_place(invert_row, Vector2(620.0, 118.0), Vector2(540.0, 54.0))
		invert_row.changed.connect(_on_invert)

		radio_row = ToggleRow.new()
		radio_row.setup("Radio playback", bool(Game.settings["radio"]))
		_place(radio_row, Vector2(620.0, 226.0), Vector2(540.0, 54.0))
		radio_row.changed.connect(_on_radio)

	func _place(c: Control, pos: Vector2, s: Vector2) -> void:
		c.position = pos
		c.size = s
		add_child(c)

	## Pull the current values back from Game.settings (they can change at runtime).
	func refresh() -> void:
		if quality_row == null:
			return
		quality_row.set_index(int(Game.settings["quality"]))
		scale_row.set_value(float(Game.settings["render_scale"]))
		fullscreen_row.set_on(bool(Game.settings["fullscreen"]))
		master_row.set_value(float(Game.settings["vol_master"]))
		music_row.set_value(float(Game.settings["vol_music"]))
		effects_row.set_value(float(Game.settings["vol_sfx"]))
		sens_row.set_value(float(Game.settings["mouse_sens"]))
		invert_row.set_on(bool(Game.settings["invert_y"]))
		radio_row.set_on(bool(Game.settings["radio"]))

	func _apply() -> void:
		Game.apply_settings()

	func _commit() -> void:
		Game.apply_settings()
		Game.save_settings()

	func _on_quality(i: int) -> void:
		Game.settings["quality"] = i
		_commit()

	func _on_scale(v: float) -> void:
		Game.settings["render_scale"] = v
		_apply()

	func _on_fullscreen(on: bool) -> void:
		Game.settings["fullscreen"] = on
		var w := get_window()
		if w != null and not Game.args.has("autotest"):
			w.mode = Window.MODE_FULLSCREEN if on else Window.MODE_WINDOWED
		_commit()

	func _on_volume(v: float, key: String) -> void:
		Game.settings[key] = v
		_apply()

	func _on_sens(v: float) -> void:
		Game.settings["mouse_sens"] = v
		_apply()

	func _on_invert(on: bool) -> void:
		Game.settings["invert_y"] = on
		_commit()

	func _on_radio(on: bool) -> void:
		Game.settings["radio"] = on
		Sfx.radio_set_enabled(on)
		_commit()

	func _draw() -> void:
		Kit.draw_caps(self, Vector2(0.0, 18.0), "display", 12, Kit.C_CYAN)
		Kit.hline(self, 0.0, 540.0, 26.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		Kit.draw_caps(self, Vector2(0.0, 300.0), "audio", 12, Kit.C_CYAN)
		Kit.hline(self, 0.0, 540.0, 308.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		Kit.draw_caps(self, Vector2(620.0, 18.0), "input", 12, Kit.C_CYAN)
		Kit.hline(self, 620.0, 1160.0, 26.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		Kit.draw_caps(self, Vector2(620.0, 210.0), "radio", 12, Kit.C_CYAN)
		Kit.hline(self, 620.0, 1160.0, 218.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		# note card
		var note := Rect2(620.0, 300.0, 540.0, 222.0)
		draw_style_box(Kit.panel_box(0.45, 12, false), note)
		var f := Kit.spaced(Kit.F_REG, 0)
		Kit.draw_caps(self, note.position + Vector2(20.0, 30.0), "notes", 11, Kit.C_FAINT)
		var lines := [
			"Settings apply instantly and are saved to",
			"user://settings.cfg when you let go of a slider.",
			"",
			"Quality drives shadows, TAA and reflections.",
			"Render scale below 100% enables FSR upscaling.",
		]
		for i in lines.size():
			Kit.draw_text(self, f, note.position + Vector2(20.0, 58.0 + float(i) * 24.0), lines[i], 13,
					Kit.C_DIM, 0, false)


# ---------------------------------------------------------------- controls page

class ControlsPage extends Control:
	## Two column reference of every gameplay binding.

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_PASS

	func _draw() -> void:
		Kit.draw_caps(self, Vector2(0.0, 18.0), "movement / on foot / combat", 12, Kit.C_CYAN)
		Kit.hline(self, 0.0, 560.0, 26.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		Kit.draw_caps(self, Vector2(640.0, 18.0), "weapons / vehicles / system", 12, Kit.C_CYAN)
		Kit.hline(self, 640.0, 1200.0, 26.0, Color(1.0, 1.0, 1.0, 0.10), 1.0)
		_draw_column(CONTROLS_LEFT, 0.0, 560.0)
		_draw_column(CONTROLS_RIGHT, 640.0, 560.0)

	func _draw_column(actions: Array, x: float, w: float) -> void:
		var f_name := Kit.spaced(Kit.F_REG, 1)
		var f_key := Kit.spaced(Kit.F_SEMI, 1)
		for i in actions.size():
			var y: float = 54.0 + float(i) * 31.0
			var action: String = actions[i]
			if i % 2 == 0:
				draw_rect(Rect2(x, y - 21.0, w, 30.0), Color(1.0, 1.0, 1.0, 0.025))
			Kit.draw_text(self, f_name, Vector2(x + 4.0, y), Kit.action_label(action), 15, Kit.C_DIM, 0, false)
			var key := Kit.action_key_text(action)
			Kit.draw_text(self, f_key, Vector2(x + w - 4.0, y), key, 14, Kit.C_CYAN, 2, false)


# ---------------------------------------------------------------- pause screen

class PauseScreen extends Control:
	## Left rail of actions plus a content pane (session / settings / controls).

	signal resume_requested

	var session := {}
	var _page := 0
	var _buttons: Array = []
	var _rail: Control
	var _content: Control
	var settings_page: SettingsPage
	var controls_page: ControlsPage

	const RAIL_W := 420.0
	const PAD := 96.0

	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		mouse_filter = Control.MOUSE_FILTER_STOP
		_build()
		_set_page(0)

	func _build() -> void:
		_rail = Control.new()
		_rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_rail.anchor_left = 0.0
		_rail.anchor_right = 0.0
		_rail.anchor_top = 0.5
		_rail.anchor_bottom = 0.5
		_rail.offset_left = PAD
		_rail.offset_right = PAD + RAIL_W
		_rail.offset_top = -330.0
		_rail.offset_bottom = 330.0
		add_child(_rail)

		var box := VBoxContainer.new()
		box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		box.offset_left = 28.0
		box.offset_right = -28.0
		box.offset_top = 150.0
		box.offset_bottom = -28.0
		box.add_theme_constant_override("separation", 10)
		_rail.add_child(box)

		var names := ["Resume", "Settings", "Controls", "Quit to desktop"]
		for i in names.size():
			var b := Kit.make_button(names[i], Kit.C_CYAN if i < 3 else Kit.C_MAGENTA, 20)
			b.custom_minimum_size = Vector2(0.0, 60.0)
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.pressed.connect(_on_button.bind(i))
			box.add_child(b)
			_buttons.append(b)

		_content = Control.new()
		_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_content.anchor_left = 0.0
		_content.anchor_right = 1.0
		_content.anchor_top = 0.5
		_content.anchor_bottom = 0.5
		_content.offset_left = PAD + RAIL_W + 80.0
		_content.offset_right = -PAD
		_content.offset_top = -330.0
		_content.offset_bottom = 330.0
		add_child(_content)

		settings_page = SettingsPage.new()
		settings_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		settings_page.offset_top = 116.0
		_content.add_child(settings_page)

		controls_page = ControlsPage.new()
		controls_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		controls_page.offset_top = 116.0
		_content.add_child(controls_page)

	func set_session(state: Dictionary) -> void:
		session = state
		queue_redraw()

	func select_page(p: int) -> void:
		_set_page(clampi(p, 0, 2))

	func open() -> void:
		_page = -1
		_set_page(0)
		settings_page.refresh()
		if not _buttons.is_empty():
			var first: Button = _buttons[0]
			first.grab_focus()

	func _on_button(i: int) -> void:
		match i:
			0:
				resume_requested.emit()
			1:
				_set_page(1)
			2:
				_set_page(2)
			3:
				get_tree().quit()

	func _set_page(p: int) -> void:
		if _page == p:
			return
		_page = p
		settings_page.visible = p == 1
		controls_page.visible = p == 2
		var st := Kit.button_styles(Kit.C_CYAN)
		var normal: StyleBoxFlat = Kit.button_styles(Kit.C_CYAN)["normal"]
		normal.bg_color = Color(0.075, 0.098, 0.145, 0.90)
		normal.border_width_left = 3
		normal.content_margin_left = 18.0
		var i := 0
		for b: Button in _buttons:
			if i < 3:
				if i == p:
					b.add_theme_stylebox_override("normal", normal)
					b.add_theme_color_override("font_color", Kit.C_TEXT)
				else:
					b.add_theme_stylebox_override("normal", st["normal"])
			i += 1
		queue_redraw()

	func _draw() -> void:
		var s := size
		draw_rect(Rect2(Vector2.ZERO, s), Color(0.004, 0.008, 0.014, 0.72))
		draw_texture_rect(Kit.vgrad_tex(Color(0.004, 0.010, 0.020, 0.75), Color(0.004, 0.010, 0.020, 0.0)),
				Rect2(0.0, 0.0, s.x * 0.55, s.y), false, Color.WHITE, true)
		if _rail == null:
			return
		var rr := Rect2(_rail.position, _rail.size)
		draw_style_box(Kit.panel_box(0.80, 16, true), rr)
		Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 8), rr.position + Vector2(28.0, 74.0), "PAUSED", 40,
				Kit.C_TEXT)
		Kit.accent_rule(self, rr.position.x + 28.0, rr.position.y + 92.0, 240.0, Kit.C_CYAN, 2.0)
		Kit.draw_caps(self, rr.position + Vector2(28.0, 118.0), "san verano", 11, Kit.C_FAINT)
		# shortcuts + footer of the rail
		var hints := [["ESC", "resume the game"], ["M", "city map"], ["P", "photo mode"]]
		Kit.draw_caps(self, Vector2(rr.position.x + 28.0, rr.end.y - 186.0), "shortcuts", 10, Kit.C_FAINT)
		for i in hints.size():
			var ky: float = rr.end.y - 166.0 + float(i) * 30.0
			Kit.draw_key_cap(self, Rect2(rr.position.x + 28.0, ky, 42.0, 24.0), hints[i][0], Kit.C_CYAN)
			Kit.draw_text(self, Kit.spaced(Kit.F_MED, 1), Vector2(rr.position.x + 84.0, ky + 17.0), hints[i][1],
					14, Kit.C_DIM, 0, false)
		Kit.draw_caps(self, Vector2(rr.position.x + 28.0, rr.end.y - 24.0), "neon tide  ·  san verano", 10, Kit.C_FAINT)
		if _content == null:
			return
		if _page == 0:
			_draw_session()
		else:
			var head := "Settings" if _page == 1 else "Controls"
			var sub := "applies live · saved automatically" if _page == 1 else "all actions can be rebound in project settings"
			Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 6), _content.position + Vector2(0.0, 74.0), head.to_upper(),
					30, Kit.C_TEXT)
			Kit.accent_rule(self, _content.position.x, _content.position.y + 88.0, 220.0, Kit.C_CYAN, 2.0)
			Kit.draw_caps(self, _content.position + Vector2(2.0, 106.0), sub, 11, Kit.C_FAINT)

	func _draw_session() -> void:
		var o := _content.position
		var w := _content.size.x
		Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 6), o + Vector2(0.0, 74.0), "SESSION", 30, Kit.C_TEXT)
		Kit.accent_rule(self, o.x, o.y + 88.0, 220.0, Kit.C_CYAN, 2.0)
		Kit.draw_caps(self, o + Vector2(2.0, 106.0), "the city keeps running while you are away", 11, Kit.C_FAINT)
		var cards := [
			["CASH", "$ " + Kit.fmt_money(int(session.get("money", Game.money))), Kit.C_MONEY],
			["WANTED", _wanted_text(), Kit.C_AMBER],
			["DISTRICT", String(session.get("district", "SAN VERANO")).to_upper(), Kit.C_TEXT],
			["TIME", Game.clock_text(), Kit.C_TEXT],
			["QUALITY", String(Game.QUALITY_NAMES[int(Game.settings["quality"])]), Kit.C_CYAN],
			["VEHICLE", String(session.get("vehicle_name", "ON FOOT")).to_upper(), Kit.C_TEXT],
		]
		var cw: float = (w - 2.0 * 18.0) / 3.0
		for i in cards.size():
			var col: int = i % 3
			var row: int = int(float(i) / 3.0)
			var r := Rect2(o + Vector2(float(col) * (cw + 18.0), 132.0 + float(row) * 128.0),
					Vector2(cw, 110.0))
			draw_style_box(Kit.panel_box(0.50, 12, false), r)
			Kit.draw_round(self, Rect2(r.position.x + 1.0, r.position.y + 14.0, 2.5, r.size.y - 28.0), 1.2,
					cards[i][2])
			Kit.draw_caps(self, r.position + Vector2(20.0, 30.0), cards[i][0], 11, Kit.C_FAINT)
			Kit.draw_text(self, Kit.spaced(Kit.F_HEAVY, 1), r.position + Vector2(20.0, 74.0), cards[i][1], 26,
					cards[i][2], 0, false)
		var tip_y: float = o.y + 396.0
		Kit.draw_caps(self, Vector2(o.x, tip_y), "quick reference", 11, Kit.C_FAINT)
		var tips := [
			"F  enter or leave the nearest vehicle",
			"M  full city map     P  photo mode     G  radio station",
			"Hold Shift to sprint, Space to jump, mouse wheel to swap weapons",
		]
		for i in tips.size():
			Kit.draw_text(self, Kit.spaced(Kit.F_REG, 0), Vector2(o.x + 2.0, tip_y + 26.0 + float(i) * 24.0),
					tips[i], 14, Kit.C_DIM, 0, false)

	func _wanted_text() -> String:
		var level: int = int(session.get("wanted", Game.wanted))
		if level <= 0:
			return "CLEAN"
		return "LEVEL %d" % level
