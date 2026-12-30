extends RefCounted
## One pedestrian's mind: a route along the sidewalk band plus a small stack of everyday
## behaviour (strolling, idling, talking) and reactions (panic, hands up, fighting, fleeing).
##
## The body is a Character and is only ever driven through its public API: wish_dir, wish_speed,
## face_dir, aiming, aim_dir, anim.gesture, jump_requested, set_weapon, fire, apply_damage.
## The manager owns the nodes, the timers of the crowd and the ray queries; this object decides
## what one person does next. It is a plain RefCounted so a pedestrian costs no scene tree node.
##
## Street furniture: the band of ped_routes.gd starts behind everything that stands along the kerb,
## but a bus stop reaches into it. A walker therefore probes the sidewalk ahead at knee height a
## few times a second and steps around what it finds, and it never stays stuck: the other side
## after 1.5 s, thin props for 2 s after 4 s, and back where it came from after 4.6 s.
##
## However it walks, a pedestrian on an edge keeps the kerb between itself and the road: its wish
## direction never aims at the roadway within KERB_FADE of the kerb line, a sidestep prefers the
## building side, and the body is never steered closer than KERB_GAP behind the kerb. Only the
## crosswalk between two edges spends time on the roadway on purpose. Anything else that leaves a
## walker short of the kerb - a cancelled crossing, a shove, a crash - makes it return: it hurries
## straight across to the band of its own edge, unclamped, and carries on the route from there.

const Routes := preload("res://scripts/peds/ped_routes.gd")

enum State { STROLL, IDLE, TALK, FLEE, COWER, GUN, FIGHT, DOWN }

const IDLE_GESTURES: Array[String] = ["phone", "crossed", "wave", "point", "talk"]
const REACH := 0.9                  ## how close counts as standing on a route waypoint
const GUN_MAX := 6.0                ## seconds a pedestrian keeps its hands up under a gun
const FIGHT_RANGE := 60.0           ## gives up when the player is further away than this
const PISTOL_RANGE := 14.0
const MELEE_RANGE := 1.5
const TALK_RANGE := 4.5

# --- walking around street furniture
const PROBE_RATE := 0.2             ## seconds between two obstacle probes (~5 a second)
const PROBE_LEN := 1.4              ## metres of sidewalk looked ahead
const PROBE_RADIUS := 0.25          ## sphere swept along the probe (a ray is too thin)
const PROBE_HEIGHT := 0.45          ## knee height above the feet
const STEP_TIME := 0.8              ## seconds a sidestep is held
const STEP_BLEND := 1.0             ## weight of the sidestep against the waypoint direction
const STEP_REACH := 0.75            ## metres probed to each side before a sidestep
const STEP_MAX := 0.9               ## metres a sidestep may leave the band
const KERB_GAP := 0.35              ## the body never comes closer to the kerb than this
const KERB_FADE := 0.6              ## the wish direction loses its inward part over this distance
const KERB_RETURN := 0.4            ## outward part forced back onto the sidewalk at the clamp line
const KERB_HURRY := 0.3             ## a returning walker jogs while this close to the kerb or past it
const EDGE_GAP := 0.35              ## nor closer to the building line than this
const BAND_PULL := 1.2              ## strength of the ease back onto the band
const BAND_DEAD := 0.12             ## closer than this to the line needs no correction

# --- never stay stuck (see tick_move)
const STUCK_MOVE := 0.3             ## metres of headway that reset the stuck timer
const SLOW_MOVE := 0.6              ## the same for the coarser timer of the last resorts
const STUCK_SIDE := 1.5             ## seconds before the other side of the band is tried
const STUCK_GHOST := 4.0            ## seconds before thin props stop being solid
const GHOST_TIME := 2.0             ## seconds thin props are walked through
const STUCK_TURN := 4.2             ## seconds before the walker turns back
const TURN_REPEAT := 1.8            ## and again this often while it stays stuck

var body: Character
var manager: Node
var rng: RandomNumberGenerator
var graph: RoadGraph
var district := ""
var aggressive := false
var pistol: Weapon
var speed := Character.WALK_SPEED

var state := State.STROLL
var alive := true
var dead_t := 0.0
var last_source: Node
var gesture := ""

# --- avoiding furniture
var probe_t := 0.0
var step_t := 0.0
var step_dir := Vector3.ZERO
var step_away := 1.0
var stuck_anchor := Vector3.ZERO
var slow_anchor := Vector3.ZERO
var stuck_t := 0.0
var slow_t := 0.0
var ghost_t := 0.0
var turn_t := 0.0
var side_tried := false
var ghost_done := false

var _probe := PhysicsShapeQueryParameters3D.new()
var _probe_shape := SphereShape3D.new()

# --- route
var edge: RoadGraph.Edge
var next_edge: RoadGraph.Edge
var node := -1
var side := 1
var fwd := true
var lat := 0.0
var crossing := false
var returning := false
var _detour := 0
var waypoint := Vector3.ZERO
var route_ok := false

# --- timers and mood
var think_t := 0.0
var think_dt := 0.25
var timer := 0.0
var idle_in := 14.0
var pair_in := 30.0
var flee_t := 0.0
var gun_t := 0.0
var threat := false
var danger := Vector3.ZERO

# --- fighting
var strafe := 1.0
var fire_t := 0.6
var aim_err := 0.05
var bias_x := 0.0
var bias_y := 0.0
var bias_t := 0.3
var partner: Character

var los_mask := Game.LAYER_WORLD | Game.LAYER_VEHICLE
var _ray := PhysicsRayQueryParameters3D.new()


# ------------------------------------------------------------------ setup

func setup(mgr: Node, ch: Character, r: RandomNumberGenerator, district_name: String) -> void:
	manager = mgr
	body = ch
	rng = r
	graph = mgr.get("graph") as RoadGraph
	district = district_name
	think_dt = rng.randf_range(0.15, 0.4)
	idle_in = rng.randf_range(8.0, 26.0)
	pair_in = rng.randf_range(18.0, 50.0)
	speed = Character.WALK_SPEED
	var roll := rng.randf()
	if roll < 0.12:
		speed = Character.JOG_SPEED
	elif roll < 0.3:
		speed = Character.WALK_SPEED * 1.15
	strafe = 1.0 if rng.randf() < 0.5 else -1.0
	_probe_shape.radius = PROBE_RADIUS
	_probe.shape = _probe_shape
	_probe.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
	_probe.collide_with_areas = false
	_probe.collide_with_bodies = true
	var self_rid: Array[RID] = [ch.get_rid()]
	_probe.exclude = self_rid
	probe_t = rng.randf() * PROBE_RATE
	stuck_anchor = ch.global_position
	slow_anchor = ch.global_position
	step_away = 1.0 if rng.randf() < 0.75 else -1.0


## Put the route on the sidewalk nearest to a world position, walking whichever way the body
## already faces.
func route_from(pos: Vector3, yaw: float) -> bool:
	route_ok = false
	if graph == null:
		return false
	edge = Routes.nearest_edge(graph, pos)
	if edge == null:
		return false
	side = Routes.side_of(graph, edge, pos)
	lat = rng.randf_range(-Routes.LAT_MAX, Routes.LAT_MAX)
	var d := Util.forward_from_yaw(yaw)
	var along := Vector3(edge.dir.x, 0.0, edge.dir.y)
	fwd = d.dot(along) >= 0.0
	crossing = false
	next_edge = edge
	waypoint = _far_end_point()
	route_ok = true
	return true


# ------------------------------------------------------------------ per-decision work

func think(delta: float, space: PhysicsDirectSpaceState3D) -> void:
	think_t = 0.0
	think_dt = rng.randf_range(0.15, 0.4)
	_update_lod()
	if not alive:
		return
	timer -= delta
	match state:
		State.STROLL:
			_think_stroll(delta)
		State.IDLE:
			_think_idle(delta)
		State.TALK:
			_think_talk(delta)
		State.FLEE:
			_think_flee(delta)
		State.COWER:
			_think_cower(delta)
		State.GUN:
			_think_gun(delta)
		State.FIGHT:
			_think_fight(delta, space)
		State.DOWN:
			_think_down(delta)


func _update_lod() -> void:
	if body == null:
		return
	var cam: Camera3D = Game.camera
	if cam == null:
		body.anim_lod = 2
		return
	var d2 := cam.global_position.distance_squared_to(body.global_position)
	if d2 < 225.0:
		body.anim_lod = 0
	elif d2 < 1600.0:
		body.anim_lod = 1
	else:
		body.anim_lod = 2


# ------------------------------------------------------------------ furniture and stuck walkers

## Once per physics frame, and cheap: a distance check, a few timers, and about five times a second
## the one probe ahead. Idle, talking, cowering, kneeling and fleeing pedestrians are left alone
## (a fleeing one keeps the behaviour it had before the furniture arrived); only a walker probes.
func tick_move(delta: float, space: PhysicsDirectSpaceState3D) -> void:
	if not alive or body == null or not is_instance_valid(body):
		return
	if ghost_t > 0.0:
		ghost_t -= delta
		if ghost_t <= 0.0:
			body.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP
	if step_t > 0.0:
		step_t = maxf(step_t - delta, 0.0)
	if turn_t > 0.0:
		turn_t = maxf(turn_t - delta, 0.0)
	if body.wish_speed <= 0.2:
		_forget_stuck()
		return
	var p := body.global_position
	if stuck_anchor.distance_squared_to(p) > STUCK_MOVE * STUCK_MOVE:
		stuck_anchor = p
		stuck_t = 0.0
		side_tried = false
	else:
		stuck_t += delta
	if slow_anchor.distance_squared_to(p) > SLOW_MOVE * SLOW_MOVE:
		slow_anchor = p
		slow_t = 0.0
		ghost_done = false
	else:
		slow_t += delta
	_recover(space)
	probe_t -= delta
	if probe_t > 0.0:
		return
	probe_t = PROBE_RATE * rng.randf_range(0.85, 1.15)
	_probe_ahead(space)





## Standing still resets the whole recovery ladder.
func _forget_stuck() -> void:
	stuck_anchor = body.global_position
	slow_anchor = body.global_position
	stuck_t = 0.0
	slow_t = 0.0
	side_tried = false
	ghost_done = false
	turn_t = 0.0


## The ladder of a walker that makes no headway: the other side, thin props, then turn back.
func _recover(space: PhysicsDirectSpaceState3D) -> void:
	if stuck_t >= STUCK_SIDE and not side_tried:
		side_tried = true
		if state != State.STROLL:
			_dodge(space)
		else:
			_sidestep(null, Vector3.ZERO, -step_away)
	if slow_t >= STUCK_GHOST and not ghost_done:
		ghost_done = true
		ghost_t = GHOST_TIME
		body.collision_mask = Game.LAYER_WORLD
	if slow_t >= STUCK_TURN and turn_t <= 0.0:
		turn_t = TURN_REPEAT
		_turn_back()


## A runner (fleeing, fighting) pressed against something solid: a step ninety degrees to the side
## that is open. _sidestep cannot do it, because a runner off its band is flagged crossing or
## returning and the band geometry it steers by does not apply to a body that is running anywhere.
func _dodge(space: PhysicsDirectSpaceState3D) -> void:
	# ninety degrees to the side that is open, for STEP_TIME; _walk_toward already blends step_dir
	var dir := body.wish_dir
	dir.y = 0.0
	if dir.length_squared() < 0.04:
		return
	dir = dir.normalized()
	var side := Vector3(-dir.z, 0.0, dir.x)
	var from := body.global_position + Vector3.UP * PROBE_HEIGHT
	var left := space != null and not _blocked_at(space, from + side * 1.0)
	var right := space != null and not _blocked_at(space, from - side * 1.0)
	if left == right:
		left = step_away <= 0.0      # both open or both shut: take the side opposite to the last one
		right = not left
	step_away = 1.0 if left else -1.0
	step_dir = side * step_away
	step_t = STEP_TIME


## One swept sphere along the walk direction at knee height.
func _probe_ahead(space: PhysicsDirectSpaceState3D) -> void:
	if space == null or crossing or returning or state != State.STROLL or ghost_t > 0.0 or edge == null:
		return
	var dir := body.wish_dir
	dir.y = 0.0
	if dir.length_squared() < 0.04:
		return
	dir = dir.normalized()
	var from: Vector3 = body.global_position + Vector3.UP * PROBE_HEIGHT
	_probe.transform = Transform3D(Basis(), from)
	_probe.motion = dir * PROBE_LEN
	var hit: PackedFloat32Array = space.cast_motion(_probe)
	if hit.size() < 2 or hit[1] >= 0.999:
		return
	_sidestep(space, from, 0.0)


## Hold a sideways step for STEP_TIME. The side with more free width wins: outward toward the
## building line is measured to the far end of the band plus STEP_MAX, inward toward the kerb only
## down to the clamp line, and the road side carries a KERB_GAP handicap, so a walker with room to
## spare always leaves the band on the building side. `forced` skips the search (the stuck ladder).
## A walker on its way back to the band is never steered sideways: the step would fight the return.
func _sidestep(space: PhysicsDirectSpaceState3D, from: Vector3, forced: float) -> void:
	if edge == null or graph == null or crossing or returning:
		return
	var outward := Vector3(edge.right.x, 0.0, edge.right.y) * float(side)
	var room := _side_room()
	var width_out: float = minf(room.y, STEP_MAX)
	var width_in: float = minf(maxf(room.x - KERB_GAP, 0.0), STEP_MAX)
	var away := 0.0
	if forced != 0.0:
		away = -1.0 if forced < 0.0 else 1.0
	else:
		var open_out := width_out >= STEP_REACH * 0.5
		var open_in := width_in >= STEP_REACH * 0.5
		if space != null:
			if open_out and _blocked_at(space, from + outward * width_out):
				open_out = false
			if open_in and _blocked_at(space, from - outward * width_in):
				open_in = false
		if open_out != open_in:
			away = 1.0 if open_out else -1.0
		elif width_out + KERB_GAP >= width_in:
			away = 1.0
		elif open_in:
			away = -1.0
		else:
			return   # nowhere to go sideways: the walker waits or the stuck ladder turns it back
	step_away = away
	step_dir = outward * away
	step_t = STEP_TIME


## Room left to each side of the walker inside the sidewalk: x toward the kerb (down to the clamp
## line KERB_GAP behind it), y toward the building line, in metres from the body.
func _side_room() -> Vector2:
	var off: float = Routes.lateral_of(graph, edge, side, body.global_position)
	var b := Routes.band(edge)
	var inner: float = maxf(KERB_GAP, b.x - STEP_MAX)
	var outer: float = minf(edge.sidewalk - EDGE_GAP, b.y + STEP_MAX)
	return Vector2(maxf(off - inner, 0.0), maxf(outer - off, 0.0))


func _blocked_at(space: PhysicsDirectSpaceState3D, at: Vector3) -> bool:
	_probe.transform = Transform3D(Basis(), at)
	_probe.motion = Vector3.ZERO
	return not space.intersect_shape(_probe, 1).is_empty()


## Last resort: walk back the way we came, which is known to be open. A walker that is short of the
## kerb is still returning, not strolling: it keeps that flag instead of standing in the junction for
## a think interval, and a returning walker that is still stuck moves its return point along the edge
## instead of turning round again.
func _turn_back() -> void:
	if not route_ok or edge == null:
		return
	crossing = false
	returning = edge != null and graph != null and _band_offset_now() < KERB_GAP
	if returning:
		_detour = _next_detour(_detour)
		return
	fwd = not fwd
	waypoint = _far_end_point()
	step_t = 0.0
	step_dir = Vector3.ZERO
	stuck_anchor = body.global_position


## Next offset of the detour cycle: 0, 1, -1, 2, -2, then back to 0. Each step is 5 m along the edge,
## so five blocked turns sweep the whole walkable length of a block.
func _next_detour(v: int) -> int:
	if v == 0:
		return 1
	if v > 0:
		return -v
	var nxt := -v + 1
	return 0 if nxt > 2 else nxt


# ------------------------------------------------------------------ everyday life

func _think_stroll(delta: float) -> void:
	# Whatever left the body short of the kerb gap - a cancelled crossing, a shove, a crash - it
	# walks back onto the band of its own edge first, and stays returning until it is there.
	if edge != null and graph != null and not crossing and not returning \
			and _band_offset_now() < KERB_GAP:
		returning = true
		_detour = 0
	if returning:
		_return_to_band()
	elif _reached(waypoint):
		_advance_route()
	var spd := speed
	if returning and _band_offset_now() < KERB_HURRY:
		spd = Character.JOG_SPEED      # hurry out of the carriageway, however slowly it strolls
	_walk_toward(waypoint, spd)
	idle_in -= delta
	pair_in -= delta
	if idle_in <= 0.0 and not crossing and not returning and body.grounded:
		_begin_idle()
	elif pair_in <= 0.0:
		pair_in = rng.randf_range(20.0, 60.0)
		if manager != null:
			manager.call("try_pair", self)


## Walk straight back onto the band of the edge the pedestrian stands on, then resume the route.
## Something solid and thick between the body and its band point (a parked car in the parking lane,
## a bus stop on LAYER_WORLD) would hold it there for good, so the return point sits _detour * 5 m
## along the edge from the body: every blocked turn of _turn_back() slides it further.
func _return_to_band() -> void:
	if edge == null or graph == null or crossing:
		returning = false
		_detour = 0
		return
	if _band_offset_now() >= KERB_GAP:
		returning = false
		_detour = 0
		waypoint = _far_end_point()
		return
	var p := body.global_position
	var q := Vector2(p.x, p.z)
	var trim := Routes.trim_of(edge)
	var s: float = clampf(Routes.project_s(edge, q) + _detour * 5.0, trim, edge.length - trim)
	waypoint = Routes.sidewalk_point(graph, edge, s, side, lat)


## Distance of the body from the kerb of its edge (negative on the roadway).
func _band_offset_now() -> float:
	if edge == null or graph == null or body == null or not is_instance_valid(body):
		return 0.0
	return Routes.lateral_of(graph, edge, side, body.global_position)


func _begin_idle() -> void:
	state = State.IDLE
	timer = rng.randf_range(4.0, 12.0)
	idle_in = rng.randf_range(10.0, 30.0)
	gesture = _pick_gesture()
	_set_gesture(gesture)
	_stand()
	var yaw: float = rng.randf() * TAU
	body.face_dir = Util.forward_from_yaw(yaw)


func _pick_gesture() -> String:
	var beach := district == "Playa Coral" or district == "South Point"
	var weights: Array[float] = [26.0, 18.0, 14.0, 10.0, 20.0]
	if beach:
		weights = [18.0, 12.0, 14.0, 10.0, 18.0]
	var total := 0.0
	for w in weights:
		total += w
	total += 14.0 if beach else 3.0
	var roll := rng.randf() * total
	for i in IDLE_GESTURES.size():
		roll -= weights[i]
		if roll <= 0.0:
			return IDLE_GESTURES[i]
	return "dance"


func _think_idle(delta: float) -> void:
	_stand()
	if gesture != "":
		_set_gesture(gesture)
	if timer <= 0.0:
		_set_gesture("")
		gesture = ""
		body.face_dir = Vector3.ZERO
		state = State.STROLL


func begin_talk(partner_body: Character, dur: float) -> void:
	if not alive:
		return
	partner = partner_body
	state = State.TALK
	timer = dur
	gesture = "talk"
	_set_gesture(gesture)
	_stand()


func _think_talk(delta: float) -> void:
	if partner == null or not is_instance_valid(partner) or not bool(partner.call("is_alive")):
		_end_talk()
		return
	var d := body.global_position.distance_to(partner.global_position)
	if d > TALK_RANGE * 1.6:
		_end_talk()
		return
	_stand()
	_set_gesture("talk")
	var to := partner.global_position - body.global_position
	to.y = 0.0
	if to.length_squared() > 0.01:
		body.face_dir = to.normalized()
	if timer <= 0.0:
		_end_talk()


func _end_talk() -> void:
	partner = null
	_set_gesture("")
	gesture = ""
	body.face_dir = Vector3.ZERO
	state = State.STROLL
	pair_in = rng.randf_range(20.0, 60.0)


# ------------------------------------------------------------------ panic

## Something loud and violent happened at `source_pos`: run, cower or freeze, then run.
func panic(source_pos: Vector3, flee_min: float, flee_max: float) -> void:
	if not alive:
		return
	if state == State.FIGHT:
		return
	danger = source_pos
	flee_t = rng.randf_range(flee_min, flee_max)
	partner = null
	var roll := rng.randf()
	if roll < 0.7:
		_start_flee()
	elif roll < 0.9:
		state = State.COWER
		timer = rng.randf_range(3.0, 6.0)
		gesture = "cower"
		_set_gesture("cower")
		_stand()
	else:
		state = State.GUN
		threat = false
		timer = rng.randf_range(0.7, 1.4)
		gun_t = 0.0
		gesture = "hands_up"
		_set_gesture("hands_up")
		_stand()


func _start_flee() -> void:
	state = State.FLEE
	gesture = ""
	_set_gesture("")
	partner = null
	timer = flee_t
	if danger == Vector3.ZERO:
		danger = body.global_position + body.global_basis.z * 10.0
	_flee_turn()


## Run away from a danger without the panic roll (a driver who just lost his car always runs).
func flee(source_pos: Vector3, flee_min: float, flee_max: float) -> void:
	if not alive or state == State.FIGHT:
		return
	danger = source_pos
	flee_t = rng.randf_range(flee_min, flee_max)
	_start_flee()


func _think_flee(delta: float) -> void:
	_flee_turn()
	if _reached(waypoint):
		_advance_route()
	_walk_toward(waypoint, Character.SPRINT_SPEED)
	if timer <= 0.0:
		_calm()


func _calm() -> void:
	state = State.STROLL
	gesture = ""
	_set_gesture("")
	threat = false
	danger = Vector3.ZERO
	body.face_dir = Vector3.ZERO
	idle_in = rng.randf_range(8.0, 20.0)
	# a flight or a knock-down may have left it on the roadway: walk back onto the band first
	returning = edge != null and not crossing and _band_offset_now() < KERB_GAP
	_detour = 0


func _think_cower(delta: float) -> void:
	_stand()
	_set_gesture("cower")
	if timer <= 0.0:
		_start_flee()


func _think_down(delta: float) -> void:
	_stand()
	if timer <= 0.0 and (body.anim == null or body.anim.down < 0.2):
		_start_flee()


# ------------------------------------------------------------------ guns

## A gun is (or is no longer) pointed at this pedestrian.
func set_threat(on: bool, from: Vector3) -> void:
	if not alive:
		return
	if on:
		danger = from
		if state == State.FIGHT:
			return
		if state != State.GUN:
			state = State.GUN
			gun_t = 0.0
			gesture = "hands_up"
			_set_gesture("hands_up")
		threat = true
		_stand()
	elif threat:
		threat = false
		flee_t = rng.randf_range(8.0, 14.0)
		if state == State.GUN:
			timer = 0.0


func _think_gun(delta: float) -> void:
	_stand()
	_set_gesture("hands_up")
	if threat:
		gun_t += delta
		var pl: Node3D = Game.player
		if pl != null:
			var to := pl.global_position - body.global_position
			to.y = 0.0
			if to.length_squared() > 0.01:
				body.face_dir = to.normalized()
		if gun_t >= GUN_MAX:
			threat = false
			_start_flee()
	elif timer <= 0.0:
		_start_flee()


# ------------------------------------------------------------------ fighting

## The player hurt this pedestrian or pointed a gun at it: hit back.
func provoke(who: Node) -> void:
	if not alive or not aggressive:
		return
	if body.weapon == null:
		_give_weapon("fists")
	state = State.FIGHT
	gesture = ""
	_set_gesture("")
	partner = null
	threat = false
	fire_t = rng.randf_range(0.4, 0.9)
	if who is Node3D:
		danger = (who as Node3D).global_position


func _think_fight(delta: float, space: PhysicsDirectSpaceState3D) -> void:
	var pl: Node3D = Game.player
	if pl == null or not bool(pl.call("is_alive")):
		_calm()
		return
	var ppos: Vector3 = pl.global_position
	var d := body.global_position.distance_to(ppos)
	if d > FIGHT_RANGE:
		_calm()
		return
	var orig := body.get_aim_origin()
	var chest: Vector3 = pl.call("get_aim_origin")
	var los := _clear_line(space, orig, chest)
	if pistol != null:
		var to := ppos - body.global_position
		to.y = 0.0
		to = to.normalized()
		var sidestep := Vector3(-to.z, 0.0, to.x) * strafe
		if d > PISTOL_RANGE:
			body.wish_dir = to
			body.wish_speed = Character.JOG_SPEED
			body.face_dir = Vector3.ZERO
		else:
			body.wish_dir = sidestep if d > 7.0 else (sidestep - to).normalized()
			body.wish_speed = Character.WALK_SPEED * 1.2
			body.face_dir = Vector3.ZERO
		_aim_at(chest, los, delta)
		fire_t -= delta
		if fire_t <= 0.0 and los and d <= PISTOL_RANGE:
			fire_t = rng.randf_range(0.5, 1.1)
			_pull_trigger()
	else:
		body.aiming = false
		if d > MELEE_RANGE:
			var run := ppos - body.global_position
			run.y = 0.0
			body.wish_dir = run.normalized()
			body.wish_speed = Character.SPRINT_SPEED if d > 8.0 else Character.JOG_SPEED
			body.face_dir = Vector3.ZERO
		else:
			_stand()
			var face := ppos - body.global_position
			face.y = 0.0
			if face.length_squared() > 0.01:
				body.face_dir = face.normalized()
				body.aim_dir = face.normalized()
			fire_t -= delta
			if fire_t <= 0.0:
				fire_t = 0.55
				body.fire()
	if rng.randf() < 0.03:
		strafe = -strafe


func _aim_at(chest: Vector3, los: bool, delta: float) -> void:
	var orig := body.get_aim_origin()
	var dir := chest - orig
	if dir.length_squared() < 0.04:
		body.aiming = true
		body.aim_dir = Util.forward_from_yaw(body.facing)
		return
	dir = dir.normalized()
	aim_err = Util.damp(aim_err, 0.04 if los else 0.14, 1.4, delta)
	bias_t -= delta
	if bias_t <= 0.0:
		bias_t = rng.randf_range(0.3, 0.7)
		var a := rng.randf() * TAU
		var r := sqrt(rng.randf())
		bias_x = cos(a) * r
		bias_y = sin(a) * r
	var up := Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var right := dir.cross(up).normalized()
	var up2 := right.cross(dir).normalized()
	var spread := tan(aim_err)
	body.aiming = true
	body.aim_dir = (dir + right * (bias_x * spread) + up2 * (bias_y * spread)).normalized()


func _pull_trigger() -> void:
	if body.weapon == null:
		return
	if body.weapon.mag_size > 0 and body.weapon.mag_ammo <= 0:
		body.weapon.start_reload()
		return
	body.fire()


## Put a weapon in this pedestrian's hands ("fists", "pistol").
func arm(kind: String) -> void:
	_give_weapon(kind)


func _give_weapon(kind: String) -> void:
	var main: Node = Game.main
	var w := Weapon.create(kind)
	if main != null and main.has_method("make_weapon_model"):
		var m: Node3D = main.call("make_weapon_model", kind)
		if m != null:
			w.set_model(m)
	if kind != "fists":
		pistol = w
	body.set_weapon(w)


# ------------------------------------------------------------------ reactions

## Handed down from the manager when the Character's damaged signal fires.
func hurt(source: Node, kind: String) -> void:
	if not alive:
		return
	if source != null and is_instance_valid(source):
		last_source = source
	var from := body.global_position
	var src3 := source as Node3D
	if src3 != null:
		from = src3.global_position
	if source == Game.player:
		if aggressive:
			provoke(source)
		elif state != State.FLEE and state != State.FIGHT:
			panic(from, 8.0, 14.0)
	if kind == "crash" and state != State.FIGHT:
		danger = from
		state = State.DOWN
		timer = 2.6
		flee_t = rng.randf_range(8.0, 13.0)
		_set_gesture("")
		_stand()
	elif kind == "explosion" and state != State.FIGHT and aggressive:
		provoke(Game.player)


## A car is about to hit this pedestrian: jump aside.
func dodge(dir_side: Vector3) -> void:
	if not alive or state == State.DOWN or state == State.FIGHT:
		return
	if state == State.COWER or state == State.GUN:
		return
	body.jump_requested = true
	body.wish_dir = dir_side
	body.wish_speed = Character.JOG_SPEED
	body.face_dir = Vector3.ZERO


# ------------------------------------------------------------------ route

func _reached(p: Vector3) -> bool:
	var dx := p.x - body.global_position.x
	var dz := p.z - body.global_position.z
	return dx * dx + dz * dz < REACH * REACH


func _far_end_point() -> Vector3:
	var at := edge.b if fwd else edge.a
	return Routes.far_point(graph, edge, at, side, lat)


func _back_end_point() -> Vector3:
	var at := edge.a if fwd else edge.b
	return Routes.far_point(graph, edge, at, side, lat)


func _advance_route() -> void:
	if not route_ok or edge == null:
		return
	if crossing:
		edge = next_edge
		fwd = edge.a == node
		crossing = false
		lat = rng.randf_range(-Routes.LAT_MAX, Routes.LAT_MAX)
		waypoint = _far_end_point()
		return
	node = edge.b if fwd else edge.a
	var near := Vector2(body.global_position.x, body.global_position.z)
	var fleeing := state == State.FLEE
	var e := Routes.pick_next(graph, node, edge, rng, danger, fleeing)
	if e == edge:
		fwd = not fwd
		waypoint = _far_end_point()
		return
	next_edge = e
	side = Routes.nearer_side(graph, e, node, near)
	lat = rng.randf_range(-Routes.LAT_MAX, Routes.LAT_MAX)
	crossing = true
	waypoint = Routes.entry_point(graph, e, node, side, lat)


## While fleeing, always take the end of the current edge that is further from the danger.
func _flee_turn() -> void:
	if not route_ok or edge == null or crossing:
		return
	var other := _back_end_point()
	if other.distance_squared_to(danger) > waypoint.distance_squared_to(danger) + 4.0:
		fwd = not fwd
		waypoint = other


# ------------------------------------------------------------------ movement helpers

func _walk_toward(target: Vector3, spd: float) -> void:
	var d := target - body.global_position
	d.y = 0.0
	var l := d.length()
	if l < 0.06:
		body.wish_speed = 0.0
		return
	var dir := d / l
	# A returning walker goes straight to its band point, across the road if it has to: on the far
	# side of its edge every direction toward the kerb has a negative room to spare, so the clamp
	# below would steer it back out and pin it to the building line for good.
	var on_edge: bool = edge != null and graph != null and not crossing and not returning
	if step_t > 0.0 and not returning:
		dir = (dir + step_dir * STEP_BLEND).normalized()
	elif state == State.STROLL and on_edge:
		var pull := _band_pull()
		if pull != Vector3.ZERO:
			dir = (dir + pull).normalized()
	if state == State.STROLL and on_edge:
		dir = _keep_behind_kerb(dir)
	body.wish_dir = dir
	body.wish_speed = spd
	body.face_dir = Vector3.ZERO


## A walker never aims at the roadway: the part of its wish direction that points at the kerb fades
## out as the body comes within KERB_FADE of it, and at the clamp line KERB_GAP behind the kerb the
## walker is steered back out. Crossing a junction is not clamped: the crosswalk runs over the
## roadway on purpose.
func _keep_behind_kerb(dir: Vector3) -> Vector3:
	var off: float = Routes.lateral_of(graph, edge, side, body.global_position)
	var outward := Vector3(edge.right.x, 0.0, edge.right.y) * float(side)
	var along := Vector3(edge.dir.x, 0.0, edge.dir.y)
	var room: float = off - KERB_GAP
	var lat: float = dir.dot(outward)
	if lat < 0.0 and room <= 0.0:
		lat = KERB_RETURN
	elif lat < 0.0:
		lat *= clampf(room / KERB_FADE, 0.0, 1.0)
	var out := along * dir.dot(along) + outward * lat
	if out.length_squared() < 0.0004:
		return outward
	return out.normalized()


## Small lateral correction back onto the assigned line of the band, after a sidestep.
func _band_pull() -> Vector3:
	if edge == null or graph == null:
		return Vector3.ZERO
	var off: float = Routes.lateral_of(graph, edge, side, body.global_position)
	var err: float = Routes.band_offset(edge, lat) - off
	if absf(err) < BAND_DEAD:
		return Vector3.ZERO
	var outward := Vector3(edge.right.x, 0.0, edge.right.y) * float(side)
	return outward * clampf(err * BAND_PULL, -1.0, 1.0)


func _stand() -> void:
	body.wish_dir = Vector3.ZERO
	body.wish_speed = 0.0


func _set_gesture(g: String) -> void:
	if body.anim != null and body.anim.gesture != g:
		body.anim.gesture = g


func _clear_line(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> bool:
	if space == null:
		return false
	_ray.from = from
	_ray.to = to
	_ray.collision_mask = los_mask
	_ray.collide_with_areas = false
	_ray.collide_with_bodies = true
	return space.intersect_ray(_ray).is_empty()


## Where this pedestrian walks: its state, whether it is on the straight line across a junction,
## and its lateral offset from the kerb of its edge (and that edge's kerb distance). Read by the
## manager's diagnostics and by check 11 of the test, which watch where the crowd actually walks.
func route_info() -> Dictionary:
	var d := {"state": state_name(), "crossing": crossing, "returning": returning, "edge": -1,
		"side": side, "off": 0.0, "half": 0.0, "sidewalk": 0.0, "lat": lat}
	if edge != null and graph != null and body != null and is_instance_valid(body):
		d["edge"] = edge.id
		d["off"] = Routes.lateral_of(graph, edge, side, body.global_position)
		d["half"] = edge.half
		d["sidewalk"] = edge.sidewalk
	return d


func state_name() -> String:
	match state:
		State.STROLL:
			return "stroll"
		State.IDLE:
			return "idle"
		State.TALK:
			return "talk"
		State.FLEE:
			return "flee"
		State.COWER:
			return "cower"
		State.GUN:
			return "gun"
		State.FIGHT:
			return "fight"
		State.DOWN:
			return "down"
	return "?"
