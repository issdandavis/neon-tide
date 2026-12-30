class_name Seagulls
extends Node3D
## Coastal gulls of San Verano: flocks wheeling over the water by day and gulls standing on the
## pier railings, the port and marina quays and the beach.  The whole population is two
## MultiMeshInstance3D nodes, one per model, driven by the gull shader in
## res://shaders/seagull.gdshader (INSTANCE_CUSTOM.x = flap phase, .y = flap amount).
##
##   var g := preload("res://scripts/ambient/seagulls.gd").new()
##   add_child(g)
##   g.setup(Game.main)
##   g.build()
##
## _process() runs the module; step(delta) is the same tick and is what the headless test drives.

const FLY_MODEL := "res://assets/models/props/seagull.glb"
const PERCH_MODEL := "res://assets/models/props/seagull_perched.glb"
const GULL_SHADER := preload("res://shaders/seagull.gdshader")
const LandmarksScript := preload("res://scripts/world/landmarks.gd")

const SEED := 20260514

## Flock centre (x, y, z), orbit radius and gulls per flock: 40 birds in six flocks.
const FLOCKS := [
	{"name": "pier", "c": Vector3(960.0, 22.0, -200.0), "r": 45.0, "n": 7},
	{"name": "port", "c": Vector3(-1150.0, 30.0, 300.0), "r": 55.0, "n": 7},
	{"name": "marina", "c": Vector3(-370.0, 20.0, 300.0), "r": 45.0, "n": 7},
	{"name": "ocean_drive", "c": Vector3(-130.0, 18.0, -450.0), "r": 50.0, "n": 6},
	{"name": "lighthouse", "c": Vector3(830.0, 26.0, 650.0), "r": 40.0, "n": 7},
	{"name": "airport", "c": Vector3(-700.0, 35.0, 760.0), "r": 70.0, "n": 6},
]

# ---------------------------------------------------------------- flying gulls
const SPEED_MIN := 8.0            ## m/s along the orbit
const SPEED_MAX := 12.0
const RADIUS_MIN := 0.5           ## orbit radius as a fraction of the flock radius
const RADIUS_MAX := 1.0
const ALT_MIN := 10.0             ## m above the sea
const ALT_MAX := 38.0
const ALT_SPREAD := 7.0           ## altitude is drawn around the flock height, then clamped
const BOB_MIN := 1.2              ## slow vertical bob, amplitude in m
const BOB_MAX := 3.0
const BOB_W := Vector2(0.45, 0.95) ## bob angular speed range (rad/s)
const FLAP_LIFT := 1.4            ## climbs this much while flapping, sinks while gliding
const BANK_MIN := 15.0            ## roll into the turn, degrees
const BANK_MAX := 25.0
const FLAP_HOLD := Vector2(3.0, 6.0)   ## seconds of flapping
const GLIDE_HOLD := Vector2(1.5, 3.5)  ## seconds of gliding
const FLAP_DAMP := 2.6            ## flap amount smoothing (per second)
const DRIFT := 6.0                ## Lissajous drift of a flock centre, m
const VEL_H := 0.05               ## velocity sampling step, s
const UPDATE_RANGE := 350.0       ## flocks farther than this from the camera are frozen
const NIGHT_HIDE := 0.6           ## Game.night_factor above which the flying gulls are hidden
const FLAP_WRITE_EPS := 0.003     ## custom data is only rewritten when the flap amount moves

# ---------------------------------------------------------------- sound
const SOUNDS: Array[String] = ["seagull_1", "seagull_2", "seagull_3"]
const SOUND_MIN := 5.0            ## seconds between calls
const SOUND_MAX := 18.0
const SOUND_RANGE := 220.0        ## only flocks this close to the camera call
const SOUND_MAX_DIST := 160.0
const SOUND_VOL := Vector2(-8.0, 0.0)
const SOUND_PITCH := Vector2(0.9, 1.15)

# ---------------------------------------------------------------- perched gulls
const PERCH_MIN := 30
const PERCH_MAX := 40
const PERCH_TARGET := 36           ## where the coast spots stop being added
const PERCH_SCALE := Vector2(0.9, 1.1)
const RAIL_STEP := Vector2(9.0, 14.0)   ## metres between the gulls on a railing
const RAIL_SKIP := 0.18            ## chance a railing stop is left empty
const RAIL_JITTER := 0.03          ## sideways jitter, m (the railing is 0.12 m thick)
const RAIL_MARGIN := 5.0           ## keep this far from the ends of a railing run
const PROBE_FROM := 6.0            ## ray starts this high above the sea
const PROBE_TO := -6.0             ## ... and reaches this low
const PERCH_Y_MIN := 0.4           ## ignore hits below this (open water, shore slope)
const PERCH_Y_MAX := 4.3           ## ... and above this (a railing is the top case)
const PROBE_FLAT := 0.7            ## minimum hit normal y (no walls, no ramps)
const BODY_RADIUS := 0.18          ## clearance sphere radius for the "not inside a collider" test
const BODY_LIFT := 0.30            ## ... centred this high above the feet
const BEACH_TARGET := 5
const QUAY_TARGET := 3
const BEACH_BOX := Rect2(790.0, -900.0, 60.0, 1200.0)   # x 790..850, z -900..300
const BEACH_KEEP_CLEAR := Rect2(800.0, 30.0, 35.0, 60.0) # a stunt ramp stands here
const QUAY_BOX := Rect2(-1380.0, 0.0, 500.0, 1.0)        # x -1380..-880, z 311.5
const QUAY_Z := 311.4
const DOCK_FINGERS: Array[float] = [-24.0, -16.0, -8.0, 0.0, 8.0, 16.0, 24.0]

## Required API.
var flock_count := 0

## The two batched meshes, public so the lead (and the test) can poke at them.
var fly_mmi: MultiMeshInstance3D
var perch_mmi: MultiMeshInstance3D
var fly_mm: MultiMesh
var perch_mm: MultiMesh

## The transforms last written to the MultiMeshes.  The headless renderer stores no MultiMesh
## instance data (get_instance_transform() only answers identity there), so these mirrors are
## what a test reads back to see what the birds are doing.
var fly_transforms: Array[Transform3D] = []
var perch_transforms: Array[Transform3D] = []
var fly_flap: PackedFloat32Array = []   ## the flap amount written into INSTANCE_CUSTOM.y

var calls := 0                     ## gull calls played since build()

var _main: Node
var _layout: CityLayout
var _mat: ShaderMaterial
var _flocks: Array = []            ## flock records, see _build_flock()
var _perched: Array = []           ## {pos: Vector3, yaw: float, scale: float, kind: String}
var _perch_kinds := {}             ## placement zone -> count (diagnostics)
var _flying := 0
var _time := 0.0
var _sound_t := 4.0
var _built := false
var _rng := Util.make_rng(SEED)
var _rng_rt := Util.make_rng(SEED + 1)


func _ready() -> void:
	set_process(true)


func _process(delta: float) -> void:
	if _built and delta > 0.0:
		step(delta)


## Called once by the lead agent after the world is built; `main` is the scene root.
func setup(main: Node) -> void:
	_main = main
	if main != null:
		_layout = main.get("layout") as CityLayout


## Creates both MultiMeshes, the flying flocks and the perched gulls.
func build() -> void:
	if _built:
		return
	var t0 := Time.get_ticks_msec()
	_rng = Util.make_rng(SEED)
	_rng_rt = Util.make_rng(SEED + 1)
	var fly_mesh := _load_mesh(FLY_MODEL)
	var perch_mesh := _load_mesh(PERCH_MODEL)
	if fly_mesh == null or perch_mesh == null:
		push_warning("Seagulls: the models are missing")
		return
	_mat = ShaderMaterial.new()
	_mat.shader = GULL_SHADER
	_build_flocks()
	_build_flying(fly_mesh)
	_build_perched(perch_mesh)
	_built = true
	apply_visibility()
	print("SEAGULLS built in ", Time.get_ticks_msec() - t0, " ms: ", flying_count(), " flying gulls in ",
			flock_count, " flocks, ", perched_count(), " perched gulls ", _perch_kinds)


func flying_count() -> int:
	return _flying


func perched_count() -> int:
	return _perched.size()


## One tick: visibility, the nearby flocks and the odd call.  _process() calls this.
func step(delta: float) -> void:
	if not _built:
		return
	_time += delta
	apply_visibility()
	var have_cam := false
	var cp := Vector3.ZERO
	var cam := Game.camera
	if cam != null and is_instance_valid(cam):
		have_cam = true
		cp = cam.global_position
	var range2 := UPDATE_RANGE * UPDATE_RANGE
	for f: Dictionary in _flocks:
		var c: Vector3 = f["centre"]
		if have_cam and c.distance_squared_to(cp) > range2:
			continue
		_update_flock(f, delta)
	_step_sound(delta, have_cam, cp)


## Flying gulls are gone after dusk, the perched ones stay.
func apply_visibility() -> void:
	var night := Game.night_factor > NIGHT_HIDE
	if fly_mmi != null and fly_mmi.visible == night:
		fly_mmi.visible = not night
	if perch_mmi != null and not perch_mmi.visible:
		perch_mmi.visible = true


# ------------------------------------------------------------------------------- flying gulls

func _build_flocks() -> void:
	_flying = 0
	_flocks.clear()
	for def: Dictionary in FLOCKS:
		var f := _build_flock(def, _flying)
		_flocks.append(f)
		_flying += (f["gulls"] as Array).size()
	flock_count = _flocks.size()


func _build_flock(def: Dictionary, first_index: int) -> Dictionary:
	var centre: Vector3 = def["c"]
	var radius: float = float(def["r"])
	var f := {
		"centre": centre,
		"radius": radius,
		"gulls": [],
		"d_amp": Vector3(_rng.randf_range(DRIFT * 0.5, DRIFT), _rng.randf_range(1.5, 3.5),
				_rng.randf_range(DRIFT * 0.5, DRIFT)),
		"d_w": Vector3(_rng.randf_range(0.045, 0.085), _rng.randf_range(0.08, 0.14),
				_rng.randf_range(0.040, 0.075)),
		"d_p": Vector3(_rng.randf() * TAU, _rng.randf() * TAU, _rng.randf() * TAU),
	}
	var gulls: Array = f["gulls"]
	for k in int(def["n"]):
		var r := radius * _rng.randf_range(RADIUS_MIN, RADIUS_MAX)
		var speed := _rng.randf_range(SPEED_MIN, SPEED_MAX)
		var alt := clampf(centre.y + _rng.randf_range(-ALT_SPREAD, ALT_SPREAD), ALT_MIN, ALT_MAX)
		var g := {
			"index": first_index + k,
			"radius": r,
			"omega": speed / max(r, 1.0),
			"dir": 1.0 if _rng.randf() < 0.5 else -1.0,
			"angle": _rng.randf() * TAU,
			"base_y": alt,
			"bob": _rng.randf_range(BOB_MIN, BOB_MAX),
			"bob_w": _rng.randf_range(BOB_W.x, BOB_W.y),
			"bob_p": _rng.randf() * TAU,
			"phase": _rng.randf(),
			"bank": deg_to_rad(_rng.randf_range(BANK_MIN, BANK_MAX)),
			"flap": _rng.randf(),
			"flapping": _rng.randf() < 0.5,
			"hold": _rng.randf_range(FLAP_HOLD.x, FLAP_HOLD.y),
			"pos": centre,
			"last_flap": -1.0,
		}
		gulls.append(g)
	return f


func _build_flying(mesh: Mesh) -> void:
	fly_mm = MultiMesh.new()
	fly_mm.transform_format = MultiMesh.TRANSFORM_3D
	fly_mm.use_custom_data = true
	fly_mm.mesh = mesh
	fly_mm.instance_count = _flying
	fly_transforms.resize(_flying)
	fly_transforms.fill(Transform3D.IDENTITY)
	fly_flap.resize(_flying)
	var box := _flying_aabb()
	fly_mm.custom_aabb = box
	fly_mmi = MultiMeshInstance3D.new()
	fly_mmi.name = "FlyingGulls"
	fly_mmi.multimesh = fly_mm
	fly_mmi.material_override = _mat
	fly_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fly_mmi.custom_aabb = box
	add_child(fly_mmi)
	# first pose: every flock, wherever the camera is
	for f: Dictionary in _flocks:
		_update_flock(f, 0.0)


func _flying_aabb() -> AABB:
	var lo := Vector3(1.0e9, 1.0e9, 1.0e9)
	var hi := Vector3(-1.0e9, -1.0e9, -1.0e9)
	for f: Dictionary in _flocks:
		var c: Vector3 = f["centre"]
		var amp: Vector3 = f["d_amp"]
		var r: float = float(f["radius"]) + DRIFT + 3.0
		lo = Vector3(min(lo.x, c.x - r - amp.x), min(lo.y, ALT_MIN - 6.0), min(lo.z, c.z - r - amp.z))
		hi = Vector3(max(hi.x, c.x + r + amp.x), max(hi.y, ALT_MAX + 6.0), max(hi.z, c.z + r + amp.z))
	return AABB(lo, hi - lo)


## Slow Lissajous wander of a flock centre.
func _drift(f: Dictionary, t: float) -> Vector3:
	var a: Vector3 = f["d_amp"]
	var w: Vector3 = f["d_w"]
	var p: Vector3 = f["d_p"]
	return Vector3(a.x * sin(w.x * t + p.x), a.y * sin(w.y * t + p.y), a.z * sin(w.z * t + p.z))


## Where gull g sits when its orbit angle is `ang` and the flock centre is `c`.
func _gull_pos(g: Dictionary, c: Vector3, ang: float, t: float) -> Vector3:
	var r: float = g["radius"]
	var y: float = float(g["base_y"]) + sin(t * float(g["bob_w"]) + float(g["bob_p"])) * float(g["bob"])
	y += float(g["flap"]) * FLAP_LIFT
	return Vector3(c.x + cos(ang) * r, y, c.z + sin(ang) * r)


func _update_flock(f: Dictionary, delta: float) -> void:
	var t := _time
	var c0: Vector3 = (f["centre"] as Vector3) + _drift(f, t)
	var c1: Vector3 = (f["centre"] as Vector3) + _drift(f, t + VEL_H)
	var mm := fly_mm
	if mm == null:
		return
	for g: Dictionary in (f["gulls"] as Array):
		var omega: float = float(g["omega"]) * float(g["dir"])
		var ang: float = float(g["angle"]) + omega * delta
		g["angle"] = ang
		# flapping / gliding, with a smooth blend of the amount
		var hold: float = float(g["hold"]) - delta
		if hold <= 0.0:
			var flapping := not bool(g["flapping"])
			g["flapping"] = flapping
			var band: Vector2 = FLAP_HOLD if flapping else GLIDE_HOLD
			hold = _rng_rt.randf_range(band.x, band.y)
		g["hold"] = hold
		var flap: float = Util.damp(float(g["flap"]), 1.0 if bool(g["flapping"]) else 0.0, FLAP_DAMP, delta)
		g["flap"] = flap
		var p0 := _gull_pos(g, c0, ang, t)
		var p1 := _gull_pos(g, c1, ang + omega * VEL_H, t + VEL_H)
		var vel := (p1 - p0) / VEL_H
		var fwd := vel.normalized()
		if fwd.length_squared() < 0.5:
			fwd = Vector3.FORWARD
		var b := Basis.looking_at(fwd, Vector3.UP)
		# bank into the turn: the centre of the circle sits on one side of the bird
		var lateral := Vector3(c0.x - p0.x, 0.0, c0.z - p0.z).dot(b.x)
		var roll := -float(g["bank"]) if lateral > 0.0 else float(g["bank"])
		b = b * Basis(Vector3(0.0, 0.0, 1.0), roll)
		var i: int = g["index"]
		var xf := Transform3D(b, p0)
		mm.set_instance_transform(i, xf)
		fly_transforms[i] = xf
		fly_flap[i] = flap
		if absf(flap - float(g["last_flap"])) > FLAP_WRITE_EPS:
			g["last_flap"] = flap
			mm.set_instance_custom_data(i, Color(float(g["phase"]), flap, 0.0, 0.0))
		g["pos"] = p0


# ------------------------------------------------------------------------------- sound

func _step_sound(delta: float, have_cam: bool, cp: Vector3) -> void:
	if Game.night_factor > NIGHT_HIDE:
		return
	_sound_t -= delta
	if _sound_t > 0.0:
		return
	_sound_t = _rng_rt.randf_range(SOUND_MIN, SOUND_MAX)
	if not have_cam:
		return
	var near: Array = []
	for f: Dictionary in _flocks:
		if (f["centre"] as Vector3).distance_squared_to(cp) <= SOUND_RANGE * SOUND_RANGE:
			near.append(f)
	if near.is_empty():
		return
	var fl: Dictionary = near[_rng_rt.randi() % near.size()]
	var gulls: Array = fl["gulls"]
	if gulls.is_empty():
		return
	var g: Dictionary = gulls[_rng_rt.randi() % gulls.size()]
	var pos: Vector3 = g["pos"]
	Sfx.play(SOUNDS[_rng_rt.randi() % SOUNDS.size()], pos,
			_rng_rt.randf_range(SOUND_VOL.x, SOUND_VOL.y),
			_rng_rt.randf_range(SOUND_PITCH.x, SOUND_PITCH.y), SOUND_MAX_DIST)
	calls += 1


# ------------------------------------------------------------------------------- perched gulls

func _build_perched(mesh: Mesh) -> void:
	_perched.clear()
	_perch_kinds.clear()
	_pier_spots()
	_coast_spots()
	if _perched.size() < PERCH_MIN:
		_fill_rail_spots()
	if _perched.size() > PERCH_MAX:
		_perched.resize(PERCH_MAX)
	if _perched.is_empty():
		return
	perch_mm = MultiMesh.new()
	perch_mm.transform_format = MultiMesh.TRANSFORM_3D
	perch_mm.use_custom_data = false
	perch_mm.mesh = mesh
	perch_mm.instance_count = _perched.size()
	perch_transforms.resize(_perched.size())
	var lo := Vector3(1.0e9, 1.0e9, 1.0e9)
	var hi := Vector3(-1.0e9, -1.0e9, -1.0e9)
	for i in _perched.size():
		var rec: Dictionary = _perched[i]
		var p: Vector3 = rec["pos"]
		var yaw: float = rec["yaw"]
		var s: float = rec["scale"]
		var b := Basis(Vector3.UP, yaw).scaled(Vector3.ONE * s)
		var xf := Transform3D(b, p)
		perch_mm.set_instance_transform(i, xf)
		perch_transforms[i] = xf
		lo = Vector3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
		hi = Vector3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
	var box := AABB(lo - Vector3.ONE, (hi - lo) + Vector3.ONE * 2.0)
	perch_mm.custom_aabb = box
	perch_mmi = MultiMeshInstance3D.new()
	perch_mmi.name = "PerchedGulls"
	perch_mmi.multimesh = perch_mm
	perch_mmi.material_override = _mat
	perch_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	perch_mmi.custom_aabb = box
	add_child(perch_mmi)


func _add_perch(pos: Vector3, yaw: float, kind: String) -> void:
	_perched.append({"pos": pos, "yaw": yaw, "scale": _rng.randf_range(PERCH_SCALE.x, PERCH_SCALE.y),
			"kind": kind})
	_perch_kinds[kind] = int(_perch_kinds.get(kind, 0)) + 1


## Pier railings: the top of the rail is DECK_Y + 1.1, above the pier and the end platform.
func _pier_spots() -> void:
	var o: Vector3 = LandmarksScript.PIER_ORIGIN
	var y: float = LandmarksScript.DECK_Y + 1.1
	var x1: float = o.x + LandmarksScript.PIER_LEN
	var x2: float = x1 + LandmarksScript.END_LEN
	var hw1: float = LandmarksScript.PIER_W * 0.5
	var hw2: float = LandmarksScript.END_W * 0.5
	_rail_run(Vector2(o.x + RAIL_MARGIN + 3.0, o.z - hw1), Vector2(x1 - RAIL_MARGIN, o.z - hw1), 0.0, y)
	_rail_run(Vector2(o.x + RAIL_MARGIN + 3.0, o.z + hw1), Vector2(x1 - RAIL_MARGIN, o.z + hw1), PI, y)
	_rail_run(Vector2(x1 + RAIL_MARGIN, o.z - hw2), Vector2(x2 - RAIL_MARGIN, o.z - hw2), 0.0, y)
	_rail_run(Vector2(x1 + RAIL_MARGIN, o.z + hw2), Vector2(x2 - RAIL_MARGIN, o.z + hw2), PI, y)
	_rail_run(Vector2(x2, o.z - hw2 + RAIL_MARGIN), Vector2(x2, o.z + hw2 - RAIL_MARGIN), -PI * 0.5, y)


## Gulls every RAIL_STEP metres along a straight railing, with gaps and mixed headings.
## `sea_yaw` is the heading that looks away from the pier deck.
func _rail_run(a: Vector2, b: Vector2, sea_yaw: float, y: float) -> void:
	var d := b - a
	var length := d.length()
	if length < RAIL_STEP.x * 0.5:
		return
	var dir := d / length
	var s := _rng.randf_range(0.0, RAIL_STEP.y * 0.6) + 1.0
	while s <= length - 1.0:
		if _rng.randf() < RAIL_SKIP or _perched.size() >= PERCH_MAX:
			s += _rng.randf_range(RAIL_STEP.x, RAIL_STEP.y)
			continue
		var x := a.x + dir.x * s
		var z := a.y + dir.y * s
		var r := _rng.randf()
		var yaw: float
		if r < 0.2:
			yaw = PI * 0.5 if _rng.randf() < 0.5 else -PI * 0.5      # along the pier
		elif r < 0.35:
			yaw = sea_yaw + PI + _rng.randf_range(-0.6, 0.6)          # facing each other
		else:
			yaw = sea_yaw + _rng.randf_range(-0.5, 0.5)               # out to sea
		var jx := _rng.randf_range(-RAIL_JITTER, RAIL_JITTER)
		var jz := _rng.randf_range(-RAIL_JITTER, RAIL_JITTER)
		_add_perch(Vector3(x + jx, y, z + jz), yaw, "rail")
		s += _rng.randf_range(RAIL_STEP.x, RAIL_STEP.y)


## Top-up pass if the coast spots came up short: fill the pier rails more densely.
func _fill_rail_spots() -> void:
	var o: Vector3 = LandmarksScript.PIER_ORIGIN
	var y: float = LandmarksScript.DECK_Y + 1.1
	var x1: float = o.x + LandmarksScript.PIER_LEN
	for sz: float in [-1.0, 1.0]:
		var rail_z: float = o.z + sz * LandmarksScript.PIER_W * 0.5
		var x: float = o.x + 6.0
		while x < x1 - 4.0 and _perched.size() < PERCH_MIN:
			var p := Vector3(x, y, rail_z)
			if _far_enough(p, 5.0):
				var yaw: float = 0.0 if sz < 0.0 else PI
				_add_perch(p, yaw + _rng.randf_range(-0.5, 0.5), "rail")
			x += 4.0


## Beach, port quay edge and marina docks: every spot is found with a ray on the world.
func _coast_spots() -> void:
	var beach := 0
	var tries := 0
	while beach < BEACH_TARGET and tries < 120 and _perched.size() < PERCH_TARGET:
		tries += 1
		var x := _rng.randf_range(BEACH_BOX.position.x, BEACH_BOX.end.x)
		var z := _rng.randf_range(BEACH_BOX.position.y, BEACH_BOX.end.y)
		if BEACH_KEEP_CLEAR.has_point(Vector2(x, z)):
			continue
		var hit := _probe_ground(x, z)
		if hit.is_empty():
			continue
		var p: Vector3 = hit["pos"]
		if p.y < 0.6 or p.y > 2.4:
			continue
		if _layout != null and absf(p.y - _layout.height_at(x, z)) > 0.9:
			continue                                    # standing on an umbrella, not on the sand
		if not _far_enough(p, 7.0):
			continue
		_add_perch(p, _rng.randf() * TAU, "beach")
		beach += 1
	var quay := 0
	tries = 0
	while quay < QUAY_TARGET and tries < 60 and _perched.size() < PERCH_TARGET:
		tries += 1
		var x2 := _rng.randf_range(QUAY_BOX.position.x + 5.0, QUAY_BOX.position.x + QUAY_BOX.size.x - 5.0)
		var z2 := QUAY_Z + _rng.randf_range(-0.35, 0.35)
		var hit2 := _probe_ground(x2, z2)
		if hit2.is_empty():
			continue
		var p2: Vector3 = hit2["pos"]
		if p2.y < 1.6 or p2.y > 2.4:
			continue
		if not _far_enough(p2, 12.0):
			continue
		_add_perch(p2, PI + _rng.randf_range(-0.5, 0.5), "quay")   # facing the water (+Z)
		quay += 1
	for i in LandmarksScript.DOCK_X.size():
		if _perched.size() >= PERCH_TARGET:
			return
		var fx: float = DOCK_FINGERS[_rng.randi() % DOCK_FINGERS.size()]
		var x3: float = float(LandmarksScript.DOCK_X[i]) + fx + _rng.randf_range(-0.35, 0.35)
		var z3 := _rng.randf_range(312.5, 314.4)
		var hit3 := _probe_ground(x3, z3)
		if hit3.is_empty():
			continue
		var p3: Vector3 = hit3["pos"]
		if p3.y < 0.3 or p3.y > 1.2:
			continue
		if not _far_enough(p3, 5.0):
			continue
		_add_perch(p3, _rng.randf() * TAU, "dock")


## Downward ray on the world layer; returns {"pos", "normal"} or {}.
func _probe_ground(x: float, z: float) -> Dictionary:
	var space := _space()
	if space == null:
		return {}
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, PROBE_FROM, z), Vector3(x, PROBE_TO, z),
			Game.LAYER_WORLD)
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return {}
	var p: Vector3 = hit["position"]
	if p.y < PERCH_Y_MIN or p.y > PERCH_Y_MAX:
		return {}
	var n: Vector3 = hit.get("normal", Vector3.UP)
	if n.y < PROBE_FLAT:
		return {}
	if _blocked(p + Vector3.UP * BODY_LIFT):
		return {}
	return {"pos": p, "normal": n}


## True when a small sphere at `centre` is already inside world geometry.
func _blocked(centre: Vector3) -> bool:
	var space := _space()
	if space == null:
		return true
	var q := PhysicsShapeQueryParameters3D.new()
	var sh := SphereShape3D.new()
	sh.radius = BODY_RADIUS
	q.shape = sh
	q.transform = Transform3D(Basis.IDENTITY, centre)
	q.collision_mask = Game.LAYER_WORLD
	return not space.intersect_shape(q, 1).is_empty()


func _space() -> PhysicsDirectSpaceState3D:
	if not is_inside_tree():
		return null
	var w := get_world_3d()
	if w == null:
		return null
	return w.direct_space_state


func _far_enough(p: Vector3, min_d: float) -> bool:
	var d2 := min_d * min_d
	for rec: Dictionary in _perched:
		if (rec["pos"] as Vector3).distance_squared_to(p) < d2:
			return false
	return true


# ------------------------------------------------------------------------------- helpers

## The first mesh in a GLB scene.  The node is thrown away; the mesh resource stays alive.
func _load_mesh(path: String) -> Mesh:
	if not ResourceLoader.exists(path):
		push_warning("Seagulls: missing model " + path)
		return null
	var ps := load(path) as PackedScene
	if ps == null:
		push_warning("Seagulls: cannot load " + path)
		return null
	var root := ps.instantiate()
	var stack: Array = [root]
	var mesh: Mesh = null
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			mesh = mi.mesh
			break
		for ch in n.get_children():
			stack.append(ch)
	root.free()
	return mesh
