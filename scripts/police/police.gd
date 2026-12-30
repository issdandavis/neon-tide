class_name Police
extends Node3D
## The police force and the wanted level of NEON TIDE.
##
## Heat points accumulate from crimes the player commits (report_crime); the wanted level is the
## bracket the heat falls in and never drops on its own except through the evasion rule. Every
## level allows a number of units, a unit is one police car (Vehicle "police", siren on, group
## "police") with two pistol-armed cops in it. The units spawn out of sight, drive to the player
## over the road graph (A* + pure pursuit, or straight at the player once the line is clear), get
## out when they arrive and then either arrest the player or shoot, depending on the wanted level
## and whether the player is armed. Losing the cops for 25 s drops a level, every 20 s after that
## another one.
##
## Usage: add the node under the world root, then call setup(main) once the city is built.
## Other modules report crimes with report_crime(kind, pos, source); only crimes whose source is
## Game.player count.
##
## Knobs: enabled (stops everything, units stay put), max_units (5 by default, the level caps it).

signal busted
signal unit_spawned(vehicle: Vehicle)

const UnitScript := preload("res://scripts/police/police_unit.gd")
const RouteScript := preload("res://scripts/police/police_route.gd")

# --- heat and levels
const HEAT := {
	"assault": 1.0, "gunfire": 1.5, "carjack": 1.5, "homicide": 3.0, "explosion": 3.0,
	"cop_car": 4.0, "cop_assault": 4.0, "cop_kill": 8.0,
}
## Heat at which each level starts; index 0 is "no heat".
const LEVEL_MIN: Array[float] = [0.0, 1.0, 3.0, 6.0, 10.0, 15.0]
const UNITS_PER_LEVEL: Array[int] = [0, 1, 2, 3, 4, 5]

# --- spawning and removal
const SPAWN_MIN := 130.0        ## metres from the player
const SPAWN_MAX := 220.0
const SPAWN_GAP := 4.0          ## seconds between two new units
const SPAWN_TRIES := 64
const SPAWN_CLEAR := 12.0       ## metres of free road a spawn spot needs in front of the car
const SPAWN_BODY := Vector3(2.0, 1.5, 4.9)  ## room the car itself needs on the spawn spot
const SPAWN_MIN_HALF := 5.0     ## a spawn spot is on a carriageway at least this wide, metres
const DROP_DIST := 380.0        ## a unit this far behind is recycled
const LOST_DIST := 120.0        ## at level 0 a unit this far away is gone
const NO_PROGRESS_TIME := 25.0  ## give up when a far unit has not closed the gap for this long
const NO_PROGRESS_DIST := 60.0
const ABANDON_TIME := 25.0      ## a unit whose cops are all dead is cleaned up after this

# --- recovery and re-dispatch
const RECOVERY_FAILS := 1       ## a reverse that has to be repeated this soon swaps the unit out
const RECOVERY_WINDOW := 10.0   ## ... within this many seconds of the previous one
const RECOVERY_ESCAPE := 14.0   ## driving this far from the failure ends the recovery loop, metres
const PROGRESS_MOVE := 6.0      ## getting this far from where it was last moving counts as driving, metres
const PROGRESS_TIME := 5.5      ## ... and a unit that needs longer than this to do it is swapped out, seconds
const RECOVERY_LOOP := 6.0      ## a reverse loop this long is not a recovery any more, seconds
const OFFROAD_MAX := 12.0       ## a unit off the asphalt this long cannot drive out, seconds
const REDISPATCH_MIN := 120.0   ## a substitute unit never appears closer to the player than this
const REDISPATCH_TRIES := 3     ## spawn searches before the unit is simply dropped

# --- perception and evasion
const SEEN_INTERVAL := 0.25     ## 4 Hz
const SEE_RADIUS := 120.0
const EVADE_GRACE := 6.0        ## a unit that closed in this recently keeps the wanted level up
const SEARCH_AFTER := 10.0
const EVADE_AFTER := 25.0
const EVADE_STEP := 20.0

# --- driving
const DECIDE_DT := 0.05         ## 20 Hz decisions, staggered between units
const PLAN_INTERVAL := 1.5
const DIRECT_RANGE := 55.0
const TOP_SPEED := 30.0
const ROUTE_TOP := 24.0
const ARREST_STOP_MAX := 14.0   ## stop this close to a player on foot and get out
const BOARD_SPEED := 3.0        ## a player in a car slower than this can be arrested
const CAR_STOP_WAIT := 1.5
const CAR_STOP_RANGE := 12.0
const HARD_BRAKE_ACC := 7.0
const PROBE_GAP := 2.5          ## following gap kept between the bonnet and the car in front
const PROBE_AHEAD := 2.3        ## the clearance box starts level with the front bumper
const PROBE_RISE := 1.0         ## box centre above the car origin: its underside stays 0.66 m over the road
const PROBE_SIZE := Vector3(1.9, 1.4, 0.6)
const FOLLOW_TIME := 1.1
const STUCK_TIME := 1.6
const REVERSE_TIME := 1.4
const REVERSE_THROTTLE := -0.8
const U_TURN_ANGLE := 1.9       ## above this the target is behind the car: full lock, no pure pursuit

# --- keeping the car on the asphalt
const KERB_MARGIN := 1.0        ## a point this far inside e.half from a centre line is on the road
const ROAD_CELL := 40.0         ## spatial hash cell of the drivable edges, metres
const NEAR_RADIUS := 70.0       ## drivable edges this close to the car go into its near list
const NEAR_DT := 0.5            ## the near list is rebuilt this often, seconds
const LINE_STEP := 2.0          ## sampling step of the on-asphalt line test, metres
const LOOK_MIN := 2.0           ## shortest pure-pursuit lookahead, metres
const LOOK_TRIES := 5           ## how often the lookahead may be halved before giving up
const ARRIVE_END := 8.0         ## this close to the last path point: stop and get out
const ARRIVE_NEAR := 30.0       ## the no-progress rule only counts this close to the route end
const ARRIVE_STALL := 3.0       ## seconds without closing in on the route end before getting out

# --- braking for the next bend
const TURN_SCAN := 45.0         ## only a bend this far along the route is braked for, metres
const TURN_MIN_LEN := 6.0       ## shorter path segments are junction stitches, not stretches of road
const TURN_ANGLE_MIN := 0.30    ## a smaller direction change is not a corner, radians
const TURN_SLOW := 20.0         ## m/s taken off for a right-angle bend
const TURN_MIN_SPEED := 7.0     ## slowest speed through a junction, m/s
const TURN_ACC := 4.5           ## braking used to work out how late the corner speed may be left, m/s2
const TURN_RELEASE := 2.0       ## the corner speed is held until this close to the bend, metres
const OFF_ROAD_SPEED := 8.0     ## creeping speed while getting back on the asphalt
const LANE_BACK := 2.0          ## the route starts this far behind the car, metres

# --- overtaking
const OVERTAKE_GAP := 8.0       ## a vehicle this close in front can be overtaken
const OVERTAKE_SLOW := 2.0      ## the unit has to be slower than this behind it, m/s
const OVERTAKE_HOLD := 1.2      ## ... for this long before the opposite lane is checked
const OVERTAKE_OFFSET := 3.2    ## lateral offset of the passing line, metres left of the lane
const OVERTAKE_AHEAD := 25.0    ## the opposite lane has to be free this far ahead
const OVERTAKE_END := 8.0       ## the passed car is behind once it is this far back along the heading
const OVERTAKE_MAX := 6.0       ## a pass is abandoned after this long, seconds
const OVERTAKE_RETRY := 0.5     ## how often a blocked opposite lane is checked again

# --- cops on foot
const SHOOT_RANGE := 60.0
const SHOOT_FAR := 14.0         ## run to this distance, then open fire
const FIRST_SHOT := 0.8
const SHOT_MIN := 0.35
const SHOT_MAX := 0.6
const CAR_SHOT_MIN := 0.5
const CAR_SHOT_MAX := 0.9
const CAR_SHOT_RANGE := 30.0
const ARREST_RANGE := 2.4
const ARREST_TIME := 1.6
const ARMED_TIME := 8.0
const AIM_ERR_START := 0.0698   ## 4 degrees
const AIM_ERR_END := 0.0262     ## 1.5 degrees

var enabled := true
var max_units := 5
## Accumulated heat; the wanted level is derived from it.
var heat := 0.0
var main: Node
var layout: CityLayout
var graph: RoadGraph

var _units: Array = []
var _level := 0
var _player: Node3D
var _player_pl: Player
var _fired_t := 1000.0
var _seen_acc := 0.0
var _unseen := 0.0
var _next_evade := EVADE_AFTER
var _search := false
var _last_known := Vector3.ZERO
var _spawn_t := 0.0
var _bust_pending := false
var _clear_requested := false
var _ticking := false
var _rng := RandomNumberGenerator.new()
var _attempts := 0
var _cand := 0
var _blocked := 0
var _inview := 0

var _ray := PhysicsRayQueryParameters3D.new()
var _shape_q := PhysicsShapeQueryParameters3D.new()
var _probe_box := BoxShape3D.new()
var _body_box := BoxShape3D.new()
var _cop_cap := CapsuleShape3D.new()
var _spot_xf := Transform3D()
var _road_grid := {}            ## Vector2i cell -> PackedInt32Array of drivable edge ids


# ------------------------------------------------------------------ public API

func setup(main_node: Node) -> void:
	main = main_node
	_rng.randomize()
	if main != null:
		layout = main.get("layout") as CityLayout
	if layout != null:
		graph = layout.graph
	if graph == null:
		push_warning("Police.setup: no road graph")
	_ray.collision_mask = Game.LAYER_WORLD
	_ray.collide_with_areas = false
	_ray.collide_with_bodies = true
	_shape_q.collide_with_areas = false
	_shape_q.collide_with_bodies = true
	_shape_q.collision_mask = Game.LAYER_WORLD | Game.LAYER_PROP | Game.LAYER_VEHICLE
	_cop_cap.radius = 0.34
	_cop_cap.height = 1.7
	_probe_box.size = PROBE_SIZE
	_body_box.size = SPAWN_BODY
	_build_road_grid()
	_level = Game.wanted
	heat = LEVEL_MIN[clampi(_level, 0, 5)]
	_sync_player()


## A crime was committed; only the player's own crimes heat the wanted level up.
func report_crime(kind: String, pos: Vector3, source: Node) -> void:
	if not enabled or source == null or not is_instance_valid(source):
		return
	if Game.player == null or source != Game.player:
		return
	if not HEAT.has(kind):
		return
	heat += float(HEAT[kind])
	_last_known = pos
	_raise_to_level()
	# a fresh crime re-opens the hunt
	if _unseen > 0.0 and _units.is_empty():
		_unseen = 0.0
		_next_evade = EVADE_AFTER


## Drops every unit and forgets the pursuit. The wanted level is left alone.
## A clear() that arrives while the unit loop is running (a cop's shot kills the player inside
## _decide_cop, a spent unit drops, a listener of unit_spawned reacts) only raises a flag: the units
## are emptied at the top of the next physics tick, so the loop never walks a list that vanished
## under it. Callers outside the tick get the old, immediate behaviour.
func clear() -> void:
	if _ticking:
		_clear_requested = true
		return
	_apply_clear()


func _apply_clear() -> void:
	_clear_requested = false
	_bust_pending = false
	while not _units.is_empty():
		_drop_unit(_units.size() - 1, false)
	_unseen = 0.0
	_next_evade = EVADE_AFTER
	_search = false
	_spawn_t = 0.0


func unit_count() -> int:
	return _units.size()


func cop_count() -> int:
	var n := 0
	for u in _units:
		n += u.living_count()
	return n


func is_searching() -> bool:
	return _search


# ------------------------------------------------------------------ tick

func _physics_process(delta: float) -> void:
	_fired_t += delta
	if not enabled:
		return
	if _clear_requested:
		_apply_clear()
	_sync_player()
	if _player != null:
		_sync_wanted()
	_seen_acc += delta
	if _seen_acc >= SEEN_INTERVAL:
		_seen_acc = 0.0
		_tick_seen()
	var space := get_world_3d().direct_space_state
	_ticking = true
	for i in range(_units.size() - 1, -1, -1):
		if _clear_requested:
			break
		var u = _units[i]
		# a wreck frees itself on its own timer (Vehicle._process) while the record still holds it,
		# and a freed instance assigned to the typed variable below is the error itself: the check
		# after the assignment never runs. The node is tested first.
		if not is_instance_valid(u.car):
			_drop_unit(i, true)
			continue
		var car: Vehicle = u.car
		if not car.is_alive():
			_drop_unit(i, true)
			continue
		u.decide_t += delta
		if u.decide_t >= DECIDE_DT:
			var dt: float = u.decide_t
			u.decide_t = 0.0
			_purge_cops(u)
			if is_instance_valid(u.car):
				_decide_unit(u, dt, space)
				for c in u.cops:
					_decide_cop(u, c, dt)
		if is_instance_valid(u.car) and u.redispatch:
			_redispatch(i, u)
			continue
		if is_instance_valid(u.car) and _should_drop(u, delta):
			_drop_unit(i, false)
	if not _clear_requested:
		_tick_spawn(delta)
	_ticking = false
	if _clear_requested:
		_apply_clear()
		return
	if _bust_pending:
		_bust_pending = false
		_do_bust()


func _sync_player() -> void:
	var p := Game.player
	if p == _player:
		return
	_player = p
	_player_pl = p as Player
	if _player == null:
		return
	_last_known = _player.global_position
	if _player_pl != null:
		for w: Weapon in _player_pl.weapons:
			if w != null and not w.fired.is_connected(_on_player_fired):
				w.fired.connect(_on_player_fired)
		if not _player_pl.died.is_connected(_on_player_died):
			_player_pl.died.connect(_on_player_died)


func _on_player_fired(_w: Weapon) -> void:
	_fired_t = 0.0


func _on_player_died(_who: Node3D) -> void:
	clear()


# ------------------------------------------------------------------ wanted level

func _level_for_heat() -> int:
	var lvl := 0
	for i in range(1, LEVEL_MIN.size()):
		if heat >= LEVEL_MIN[i]:
			lvl = i
	return lvl


## Brings Game.wanted and the heat back in sync after an outside change (main.on_busted() sets
## the level to 0, other modules may raise it).
func _sync_wanted() -> void:
	var gw := Game.wanted
	if gw != _level:
		if gw > _level:
			heat = maxf(heat, LEVEL_MIN[gw])
		else:
			heat = minf(heat, LEVEL_MIN[gw])
		_level = gw
		if gw > 0:
			_unseen = 0.0
			_next_evade = EVADE_AFTER
	_raise_to_level()


func _raise_to_level() -> void:
	var lvl := _level_for_heat()
	if lvl <= _level:
		return
	_level = lvl
	Game.set_wanted(lvl)
	Game.notify_ui("Wanted level %d" % lvl, "wanted")


func _tick_seen() -> void:
	if _player == null:
		return
	var chest := _player.global_position + Vector3.UP * 1.2
	var seen := false
	for u in _units:
		for c in u.cops:
			if not c.alive():
				continue
			var cop: Character = c.node
			if cop.global_position.distance_squared_to(_player.global_position) > SEE_RADIUS * SEE_RADIUS:
				continue
			if _clear_line(cop.get_aim_origin(), chest):
				seen = true
				break
		if seen:
			break
	if seen:
		_unseen = 0.0
		_next_evade = EVADE_AFTER
		_search = false
		_last_known = _player.global_position
		return
	_unseen += SEEN_INTERVAL
	if _unseen >= SEARCH_AFTER and not _search:
		_search = true
		_last_known = _player.global_position
	if _unseen < _next_evade:
		return
	# a unit that is closing in has not lost the player: a car charging down a street with no line of
	# sight to him this instant used to hand the level back while it was still 100 m out and 10 s
	# from arriving, and the pursuit restarted from scratch every time
	if _closing_in():
		_next_evade = _unseen + EVADE_STEP
		return
	var lvl := Game.wanted - 1
	if lvl <= 0:
		heat = 0.0
		_level = 0
		if Game.wanted != 0:
			Game.set_wanted(0)
		Game.notify_ui("You lost them", "info")
		clear()
		return
	_level = lvl
	heat = LEVEL_MIN[lvl]
	Game.set_wanted(lvl)
	_next_evade = _unseen + EVADE_STEP
	Game.notify_ui("Wanted level %d" % lvl, "wanted")


## True when a unit is still on its way: inside 1.6x the sight radius and either closing in on the
## player (no_prog counts the seconds without getting a metre nearer) or driving at speed. Only a
## unit that is on foot is ignored, because a cop on foot near enough to matter already shows up in
## the line of sight test. Nothing here counts a unit that has stopped: a chase that really has been
## shaken off ends the way the evasion rule wants.
func _closing_in() -> bool:
	if _player == null:
		return false
	for u in _units:
		if not is_instance_valid(u.car):
			continue
		var car: Vehicle = u.car
		if u.on_foot or u.abandoned:
			continue
		if car.global_position.distance_to(_player.global_position) > SEE_RADIUS * 1.6:
			continue
		if u.no_prog < EVADE_GRACE or car.get_speed() > 2.0:
			return true
	return false


# ------------------------------------------------------------------ spawning

func _max_units_now() -> int:
	var lvl := clampi(Game.wanted, 0, 5)
	return mini(max_units, UNITS_PER_LEVEL[lvl])


func _tick_spawn(delta: float) -> void:
	if _player == null or graph == null:
		return
	if _units.size() >= _max_units_now():
		_spawn_t = 0.0
		return
	_spawn_t += delta
	if _spawn_t < SPAWN_GAP:
		return
	_spawn_t = 0.0
	_try_spawn()


## Picks a spawn spot for one unit on a proper carriageway — a street or wider, never an alley and
## never a carriageway too narrow to turn round in — in the lane and the direction the route to the
## player takes. `min_d` / `max_d` bound the distance to the player. With `nearest` the spot closest
## to the player wins instead of the first free one, which is what a re-dispatched unit gets. The
## spot is out of the player's sight when one is free; the in-view fallback is only used when the
## caller allows it, and every spot is at least `min_d` from the player.
func _try_spawn(min_d := SPAWN_MIN, max_d := SPAWN_MAX, nearest := false) -> bool:
	if graph == null or _player == null:
		return false
	var edges := graph.edges
	if edges.is_empty():
		return false
	var p := _player.global_position
	var fallback := Vector3.INF
	var fb_yaw := 0.0
	var fallback_ok := false
	var best := Vector3.INF
	var best_yaw := 0.0
	var best_d := 1.0e18
	for attempt in SPAWN_TRIES:
		var e: RoadGraph.Edge = edges[_rng.randi() % edges.size()]
		if not _spawn_edge_ok(e):
			continue
		var s := _rng.randf_range(12.0, e.length - 12.0)
		var base: Vector2 = graph.edge_point(e, s)
		# the unit has to leave in the lane and the direction the route actually takes, not along
		# the edge's own a -> b direction: a car facing the other way can only leave by U-turning
		var travel := _route_dir_at(Vector3(base.x, 0.0, base.y), p, e, base)
		var pt: Vector2 = base + RoadGraph.perp(travel) * (float(e.median) + RoadGraph.LANE_W * 0.5)
		var dx := pt.x - p.x
		var dz := pt.y - p.z
		var dist := sqrt(dx * dx + dz * dz)
		if dist < min_d or dist > max_d:
			continue
		_cand += 1
		var pos := Vector3(pt.x, graph.edge_y(e, s) + 0.7, pt.y)
		if _spawn_blocked(pos):
			_blocked += 1
			continue
		var yaw := Util.yaw_from_dir(Vector3(travel.x, 0.0, travel.y))
		if not _spawn_clear(pos, yaw):
			_blocked += 1
			continue
		if not _in_view(pos):
			if not nearest:
				_spawn_unit(pos, yaw)
				return true
			if dist < best_d:
				best_d = dist
				best = pos
				best_yaw = yaw
			continue
		_inview += 1
		if not fallback_ok:
			fallback = pos
			fb_yaw = yaw
			fallback_ok = true
	if nearest and best.is_finite():
		_spawn_unit(best, best_yaw)
		return true
	if fallback_ok:
		_spawn_unit(fallback, fb_yaw)
		return true
	return false


## May a unit be spawned on this edge at all? A police car needs a carriageway wide enough to drive
## and turn round on: alleys are refused, and so is anything with no lanes or under SPAWN_MIN_HALF.
func _spawn_edge_ok(e: RoadGraph.Edge) -> bool:
	if e.kind == RoadGraph.Kind.ALLEY:
		return false
	if e.lanes <= 0 or e.length < 40.0:
		return false
	return e.half >= SPAWN_MIN_HALF


## Direction of travel the planned route takes at `base` on edge `e`. The lane of a street depends
## on the way the car is going to drive it, so the spawn is oriented by the route, not by the edge's
## own a -> b direction.
func _route_dir_at(from_pos: Vector3, goal: Vector3, e: RoadGraph.Edge, base: Vector2) -> Vector2:
	var along := (Vector2(goal.x, goal.z) - base).dot(e.dir)
	var fallback: Vector2 = e.dir if along >= 0.0 else -e.dir
	if graph == null:
		return fallback
	var runways := false
	if layout != null:
		runways = layout.district_at(goal.x, goal.z) == "Aeropuerto"
	var to := RouteScript.nearest_node(graph, goal)
	var from := _route_start_node(e, base, to, runways)
	if from < 0:
		from = RouteScript.nearest_node(graph, from_pos)
	if from < 0 or to < 0 or from == to:
		return fallback
	var path := RouteScript.lane_path(graph, RouteScript.find_path(graph, from, to, runways))
	if path.size() < 2:
		return fallback
	# a stretch of the route that runs along this road, nearest to the spawn spot
	var normal := RoadGraph.perp(e.dir)
	var best_on := 1.0e18
	var dir := Vector2.ZERO
	for i in range(path.size() - 1):
		var a: Vector2 = path[i]
		var ab: Vector2 = path[i + 1] - a
		var l2 := ab.length_squared()
		if l2 < 0.0001:
			continue
		var u := ab / sqrt(l2)
		if absf(u.dot(e.dir)) < 0.7:
			continue
		var t := clampf((base - a).dot(ab) / l2, 0.0, 1.0)
		var q := a + ab * t
		if absf((q - base).dot(normal)) > e.half + 1.0:
			continue
		var d := base.distance_squared_to(q)
		if d < best_on:
			best_on = d
			dir = u
	if dir != Vector2.ZERO and best_on < 900.0:
		return dir
	# the route leaves over another street from a junction: drive along this road to that junction.
	# Heading for the goal instead would leave the junction behind the car and force a U-turn.
	var jp: Vector2 = path[0]
	var jd := 1.0e18
	for p: Vector2 in path:
		var dd := base.distance_squared_to(p)
		if dd < jd:
			jd = dd
			jp = p
	var s := (jp - base).dot(e.dir)
	if absf(s) < 1.0:
		return fallback
	return e.dir if s > 0.0 else -e.dir


## A spawn spot needs its own footprint free and a clear run of road ahead: a unit that starts
## nose to a wall never gets going.
func _spawn_clear(pos: Vector3, yaw: float) -> bool:
	var space := get_world_3d().direct_space_state
	if space == null:
		return true
	var b := Util.yaw_basis(yaw).orthonormalized()
	var fwd := -b.z
	_shape_q.shape = _body_box
	_shape_q.transform = Transform3D(b, pos + Vector3.UP * 0.9)
	_shape_q.exclude = []
	if not space.intersect_shape(_shape_q, 1).is_empty():
		return false
	_shape_q.shape = _probe_box
	_shape_q.transform = Transform3D(b, pos + Vector3.UP * PROBE_RISE + fwd * PROBE_AHEAD)
	_shape_q.motion = fwd * SPAWN_CLEAR
	var frac := space.cast_motion(_shape_q)
	if frac.is_empty() or frac[0] >= 1.0:
		return true
	return frac[0] * SPAWN_CLEAR >= 8.0


func _spawn_blocked(pos: Vector3) -> bool:
	for u in _units:
		if not is_instance_valid(u.car):
			continue
		var car: Vehicle = u.car
		if car.global_position.distance_squared_to(pos) < 144.0:
			return true
	return false


func _spawn_unit(pos: Vector3, yaw: float) -> void:
	var car := Vehicle.create("police")
	car.name = "PoliceCar"
	add_child(car)
	car.global_transform = Transform3D(Util.yaw_basis(yaw), pos)
	car.siren_on = true
	car.ai_controlled = true
	car.add_to_group("police")
	var u = UnitScript.new()
	u.car = car
	u.decide_t = _rng.randf() * DECIDE_DT
	u.best_d = pos.distance_to(_player.global_position)
	u.prog_from = Vector2(pos.x, pos.z)
	u.rec_from = u.prog_from
	u.last_attacker = null
	car.damaged.connect(_on_car_damaged.bind(u))
	car.destroyed.connect(_on_car_destroyed.bind(u))
	var scale := float(Player.SEAT_SCALE.get("police", 0.88))
	var driver: Character = null
	for seat in 2:
		var cop: Character = _make_cop()
		cop.sit(car, car.get_seat_transform(seat), scale)
		cop.anim.wheel = Vector3(0.0, 0.30, -0.44)
		cop.anim.seat_legs = Vector2(0.32, 0.62)
		cop.anim.seat_recline = 0.22
		cop.anim_lod = 2
		var c = UnitScript.Cop.new()
		c.node = cop
		c.seat = seat
		c.aim_err = AIM_ERR_START
		c.shoot_t = FIRST_SHOT
		u.cops.append(c)
		cop.damaged.connect(_on_cop_damaged.bind(u, c))
		if seat == 0:
			driver = cop
	if driver != null:
		car.set_driver(driver)
	_units.append(u)
	if Game.hud != null and Game.hud.has_method("add_blip"):
		Game.hud.add_blip(car, "police")
	unit_spawned.emit(car)


func _make_cop() -> Character:
	var cop := Character.new()
	cop.configure(CharLook.role(_rng, "police"))
	add_child(cop)
	cop.anim_lod = 2
	cop.corpse_time = 30.0
	var w := Weapon.create("pistol")
	if main != null and main.has_method("make_weapon_model"):
		var m: Node3D = main.call("make_weapon_model", "pistol")
		if m != null:
			w.set_model(m)
	cop.set_weapon(w)
	return cop


func _drop_unit(i: int, crashed: bool) -> void:
	if i < 0 or i >= _units.size():
		return
	var u = _units[i]
	_units.remove_at(i)
	# The car and the cops may already have freed themselves (a wreck's own timer, a corpse's
	# corpse_time timer) while the record still holds them. Every node is tested before it goes into
	# a typed variable, and a cop that is already gone never keeps the unit — or its car — alive.
	var car: Vehicle = null
	if is_instance_valid(u.car):
		car = u.car
	if car != null:
		if Game.hud != null and Game.hud.has_method("remove_blip"):
			Game.hud.remove_blip(car)
		if not crashed:
			car.siren_on = false
		car.set_driver(null)
	for c in u.cops:
		if not is_instance_valid(c.node):
			continue
		var n: Character = c.node
		n.queue_free()
	if car != null:
		car.queue_free()


## Swaps a unit that cannot drive out of where it is — off the asphalt, wedged against a building
## or looping through the reverse — for a fresh one. The old car and its cops are dropped and the
## substitute is spawned out of the player's sight on a proper street as near the goal as the
## rules allow, with a route of its own; nothing is teleported in front of the player, and the
## substitute is never closer than REDISPATCH_MIN.
func _redispatch(i: int, u) -> void:
	_drop_unit(i, false)
	if _player == null:
		return
	for attempt in REDISPATCH_TRIES:
		if _try_spawn(REDISPATCH_MIN, SPAWN_MAX, true):
			return
	# no free street within reach: the spawn clock brings the next unit in on its own
	_spawn_t = SPAWN_GAP


func _should_drop(u, delta: float) -> bool:
	if _player == null:
		return true
	if not is_instance_valid(u.car):
		return true
	var car: Vehicle = u.car
	var d := car.global_position.distance_to(_player.global_position)
	if d > DROP_DIST:
		return true
	if Game.wanted == 0 and (d > LOST_DIST or not _in_view(car.global_position)):
		return true
	if u.abandoned:
		u.dead_t += delta
		if u.dead_t > ABANDON_TIME:
			return true
	if d > NO_PROGRESS_DIST:
		if d < u.best_d - 1.0:
			u.best_d = d
			u.no_prog = 0.0
		else:
			u.no_prog += delta
			if u.no_prog > NO_PROGRESS_TIME:
				return true
	else:
		u.no_prog = 0.0
		u.best_d = minf(u.best_d, d)
	return false


# ------------------------------------------------------------------ cops

func _purge_cops(u) -> void:
	for c in u.cops:
		if c.gone:
			continue
		if not is_instance_valid(c.node):
			c.gone = true
			continue
		var cop: Character = c.node
		if cop.is_alive():
			continue
		c.gone = true
		c.on_foot = true
		if cop.seated_in != null:
			# fall out of the car into the street and lie there
			var spot := cop.global_position
			var yaw := cop.facing
			if is_instance_valid(u.car):
				var car: Vehicle = u.car
				spot = _cop_spot(car, 1.0 if c.seat == 0 else -1.0)
				yaw = Util.yaw_from_dir(-car.global_basis.z)
			cop.stand_up(spot, yaw)
			cop.collision_layer = 0
			cop.collision_mask = 0
			cop.corpse_time = 30.0
	if u.on_foot:
		return
	var drv: Character = u.driver_cop()
	if drv == null:
		var pass_cop: Character = u.passenger_cop()
		if pass_cop != null and u.car != null and is_instance_valid(u.car):
			var car2: Vehicle = u.car
			for c in u.cops:
				if c.node == pass_cop:
					c.seat = 0
			pass_cop.sit(car2, car2.get_seat_transform(0), float(Player.SEAT_SCALE.get("police", 0.88)))
			pass_cop.anim.wheel = Vector3(0.0, 0.30, -0.44)
			pass_cop.anim.seat_legs = Vector2(0.32, 0.62)
			pass_cop.anim.seat_recline = 0.22
			car2.set_driver(pass_cop)
		else:
			u.abandoned = true
			if u.car != null and is_instance_valid(u.car):
				(u.car as Vehicle).set_driver(null)


func _decide_cop(u, c, dt: float) -> void:
	# a dead cop's record is marked gone at once, but the Character itself lives on until its corpse
	# timer frees it: c.node is then a freed instance, and assigning that to the typed variable below
	# is the error itself — the check after the assignment never runs, so this aborted on every tick
	if not is_instance_valid(c.node):
		return
	var cop: Character = c.node
	if not cop.is_alive():
		return
	if _player == null:
		cop.wish_speed = 0.0
		return
	var pl := _player_pl
	if pl == null:
		cop.wish_speed = 0.0
		return
	if cop.seated_in != null:
		cop.wish_speed = 0.0
		cop.wish_dir = Vector3.ZERO
		_drive_by_shooting(u, c, cop, dt)
		return
	var ppos := pl.global_position
	var chest := ppos + Vector3.UP * 1.2
	var d := cop.global_position.distance_to(ppos)
	var armed := _player_armed()
	var hostile := (Game.wanted >= 3 or armed) and not _search
	var los := d < SHOOT_RANGE and _clear_line(cop.get_aim_origin(), chest)
	if hostile:
		c.arrest_t = 0.0
		var w := cop.weapon
		if d > SHOOT_FAR:
			cop.aiming = false
			if w != null:
				w.aiming = false
			c.aim_t = 0.0
			c.aim_err = AIM_ERR_START
			_walk_to(cop, ppos, Character.SPRINT_SPEED)
			return
		cop.wish_dir = Vector3.ZERO
		cop.wish_speed = 0.0
		_aim_at(cop, c, chest, dt, los)
		if w != null:
			w.aiming = true
		if los:
			c.aim_t += dt
			c.shoot_t -= dt
			if c.aim_t >= FIRST_SHOT and c.shoot_t <= 0.0:
				c.shoot_t = _rng.randf_range(SHOT_MIN, SHOT_MAX)
				cop.fire()
		else:
			c.aim_t = 0.0
		return
	# unarmed player: close in and arrest
	cop.aiming = false
	c.aim_t = 0.0
	c.aim_err = AIM_ERR_START
	if cop.weapon != null:
		cop.weapon.aiming = false
	if d > 1.5:
		_walk_to(cop, ppos, Character.SPRINT_SPEED if d > 6.0 else Character.JOG_SPEED)
	else:
		cop.wish_dir = Vector3.ZERO
		cop.wish_speed = 0.0
		cop.face_dir = Vector3(ppos.x - cop.global_position.x, 0.0, ppos.z - cop.global_position.z)
	if Game.wanted < 1 or Game.wanted > 2 or not pl.is_alive():
		c.arrest_t = 0.0
		return
	var pav: Vehicle = null
	if pl.current_vehicle is Vehicle:
		pav = pl.current_vehicle as Vehicle
	if pav != null and pav.get_speed() >= 2.0:
		c.arrest_t = 0.0
		return
	if d <= ARREST_RANGE:
		c.arrest_t += dt
		if c.arrest_t >= ARREST_TIME:
			_bust_pending = true
	else:
		c.arrest_t = 0.0


func _drive_by_shooting(u, c, cop: Character, dt: float) -> void:
	if Game.wanted < 3 or _search or c.seat != 1:
		return
	var pl := _player_pl
	if pl == null or not pl.is_alive():
		return
	var ppos := pl.global_position
	if not is_instance_valid(u.car):
		return
	var car: Vehicle = u.car
	if car.global_position.distance_to(ppos) > CAR_SHOT_RANGE:
		return
	var chest := ppos + Vector3.UP * 1.2
	if not _clear_line(cop.get_aim_origin(), chest):
		return
	_aim_at(cop, c, chest, dt, true)
	cop.wish_speed = 0.0
	u.passenger_shoot_t -= dt
	if u.passenger_shoot_t > 0.0:
		return
	u.passenger_shoot_t = _rng.randf_range(CAR_SHOT_MIN, CAR_SHOT_MAX)
	var w := cop.weapon
	if w != null:
		w.aiming = true
		w.try_fire(cop.get_aim_origin(), cop.aim_dir, w.get_muzzle_position())


func _aim_at(cop: Character, c, chest: Vector3, dt: float, los: bool) -> void:
	if los:
		c.aim_err = lerpf(c.aim_err, AIM_ERR_END, minf(dt * 0.7, 1.0))
	else:
		c.aim_err = AIM_ERR_START
	c.bias_t -= dt
	if c.bias_t <= 0.0:
		c.bias_t = _rng.randf_range(0.35, 0.6)
		var a := _rng.randf() * TAU
		var r := sqrt(_rng.randf())
		c.bias_x = cos(a) * r
		c.bias_y = sin(a) * r
	var origin := cop.get_aim_origin()
	var dir := chest - origin
	if dir.length_squared() < 0.04:
		cop.aim_dir = Util.forward_from_yaw(cop.facing)
		cop.aiming = true
		return
	dir = dir.normalized()
	var up := Vector3.UP if abs(dir.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var right := dir.cross(up).normalized()
	var up2 := right.cross(dir).normalized()
	var spread := tan(c.aim_err)
	var aim: Vector3 = (dir + right * (c.bias_x * spread) + up2 * (c.bias_y * spread)).normalized()
	cop.aim_dir = aim
	cop.aiming = true


func _walk_to(cop: Character, target: Vector3, speed: float) -> void:
	var d := target - cop.global_position
	d.y = 0.0
	if d.length_squared() < 0.01:
		cop.wish_speed = 0.0
		return
	d = d.normalized()
	cop.wish_dir = d
	cop.wish_speed = speed
	cop.face_dir = Vector3.ZERO


func _player_armed() -> bool:
	var pl := _player_pl
	if pl == null:
		return false
	var w := pl.weapon
	if w == null or w.kind == "melee":
		return false
	return pl.aiming or _fired_t < ARMED_TIME


# ------------------------------------------------------------------ damage wiring

func _on_cop_damaged(ch: Node3D, amount: float, source: Node, kind: String, u, c) -> void:
	if source == null or not is_instance_valid(source):
		return
	if Game.player == null or source != Game.player:
		return
	var cop := ch as Character
	if cop == null:
		return
	if cop.is_alive() and cop.health > 0.0:
		report_crime("cop_assault", cop.global_position, source)
	else:
		report_crime("cop_kill", cop.global_position, source)


func _on_car_damaged(_v: Node, _amount: float, source: Node, hit_pos: Vector3, kind: String, u) -> void:
	if source != null and is_instance_valid(source):
		u.last_attacker = source
	if kind != "bullet" or source == null or Game.player == null or source != Game.player:
		return
	if u.on_foot:
		return
	# a bullet through the bodywork can catch one of the two men inside
	if _rng.randf() > 0.35:
		return
	var pick := 0 if _rng.randf() < 0.5 else 1
	for c in u.cops:
		if c.seat != pick:
			continue
		if not c.alive():
			continue
		var cop: Character = c.node
		cop.apply_damage(35.0, source, hit_pos, Vector3.UP, "bullet")
		return


func _on_car_destroyed(_v: Node, u) -> void:
	var pos := _last_known
	if is_instance_valid(u.car):
		var car: Vehicle = u.car
		pos = car.global_position
	report_crime("cop_car", pos, u.last_attacker)


# ------------------------------------------------------------------ unit driving

func _decide_unit(u, dt: float, space: PhysicsDirectSpaceState3D) -> void:
	if not is_instance_valid(u.car):
		return
	var car: Vehicle = u.car
	if u.on_foot:
		_park(car)
		return
	var driver: Character = u.driver_cop()
	if driver == null:
		u.throttle = 0.0
		car.throttle_in = 0.0
		car.brake_in = 0.7
		car.steer_in = 0.0
		return
	if _player == null:
		_park(car)
		return
	var ppos := _player.global_position
	var cpos := car.global_position
	var dist := cpos.distance_to(ppos)
	var speed := car.get_speed()
	var pl := _player_pl
	var pav: Vehicle = null
	if pl != null and pl.current_vehicle is Vehicle:
		pav = pl.current_vehicle as Vehicle
	var pav_speed := 0.0 if pav == null else pav.get_speed()
	if pav != null and pav_speed < BOARD_SPEED:
		u.pcar_stop_t += dt
	else:
		u.pcar_stop_t = 0.0
	var goal := ppos
	if _search:
		goal = _last_known
	var c2 := Vector2(cpos.x, cpos.z)
	var goal2 := Vector2(goal.x, goal.z)
	_refresh_near(u, car, dt)
	var steer_to := c2
	var limit := ROUTE_TOP
	var full_throttle := false
	var stop := false
	var exit_after_stop := false
	# ---- how close may we get before getting out? A searching unit still has a destination: the
	# last known position, where it stops and the cops get out to look around.
	if pav == null:
		if c2.distance_to(goal2) <= ARREST_STOP_MAX:
			stop = true
			exit_after_stop = true
		elif u.path.size() >= 2:
			# the end of the route is where this unit is meant to stop. A player on foot farther
			# than the arrest distance from there is out of the car's reach: the cops walk.
			var end_p: Vector2 = u.path[u.path.size() - 1]
			var d_end := c2.distance_to(end_p)
			if d_end < u.reach_d - 1.0:
				u.reach_d = d_end
				u.reach_t = 0.0
			else:
				u.reach_t += dt
			var stalled: bool = u.reach_t >= ARRIVE_STALL and d_end <= ARRIVE_NEAR and speed < 1.5
			if dist > ARREST_STOP_MAX and (d_end <= ARRIVE_END or stalled):
				stop = true
				exit_after_stop = true
	elif u.pcar_stop_t >= CAR_STOP_WAIT:
		if dist <= CAR_STOP_RANGE:
			stop = true
			exit_after_stop = true
	if pav != null and pav_speed >= BOARD_SPEED and not _search and not stop:
		# ram the player's car
		full_throttle = true
		limit = TOP_SPEED
		var tp := pav.global_position + pav.linear_velocity * 0.35
		var tp2 := Vector2(tp.x, tp.z)
		var clear := dist < DIRECT_RANGE or _clear_line(cpos + Vector3.UP * 0.8, tp + Vector3.UP * 0.9)
		if clear and _line_on_road(u, c2, tp2):
			steer_to = tp2
		else:
			steer_to = _route_point(u, car, goal, dt, speed)
	elif stop:
		steer_to = c2
		limit = 0.0
		if speed < 1.2 and exit_after_stop:
			_exit_cops(u)
			return
	else:
		# straight at the player only while the whole line to him is asphalt. A player on a
		# sidewalk used to pull the unit over the kerb, where props and the building line trap it.
		var direct := dist < DIRECT_RANGE and _clear_line(cpos + Vector3.UP * 0.8, goal + Vector3.UP * 1.0)
		var tgt := goal2
		if direct:
			var pred := _player_velocity() * 0.6 if not _search else Vector3.ZERO
			tgt = Vector2(goal.x + pred.x, goal.z + pred.z)
			direct = _line_on_road(u, c2, tgt)
		if direct:
			steer_to = tgt
			var err := absf(_angle_to(car, steer_to))
			limit = clampf(4.0 + 14.0 * (1.0 - err / 1.2), 4.0, TOP_SPEED)
			if pav == null:
				# roll up to the arrest distance and stop there instead of running the player over
				limit = minf(limit, sqrt(2.0 * 6.0 * maxf(dist - ARREST_STOP_MAX + 3.0, 0.0)))
		else:
			steer_to = _route_point(u, car, goal, dt, speed)
			var err2 := absf(_angle_to(car, steer_to))
			limit = clampf(6.0 + 18.0 * (1.0 - err2 / 1.3), 6.0, ROUTE_TOP)
			limit = minf(limit, u.turn_cap)
	# ---- obstacles: walls and cars that are not the target
	var free := _free_ahead(car, space, speed, pav)
	free = _manage_overtake(u, car, space, free, speed, pav, c2, dt)
	if free < 1.0e8 and u.reverse_t <= 0.0:
		var allowed: float = (free - PROBE_GAP) / FOLLOW_TIME
		if allowed < limit:
			limit = maxf(allowed, 0.0)
		var stop_d := speed * speed / (2.0 * HARD_BRAKE_ACC) + 1.5
		if free < stop_d:
			limit = 0.0
	# ---- pedals
	var err_s := limit - speed
	var thr := 0.0
	var brk := 0.0
	if limit < 0.4 and speed < 0.6:
		brk = 1.0
	elif err_s > 0.0:
		thr = clampf(0.25 + err_s * 0.5, 0.0, 1.0)
	else:
		brk = clampf(-err_s * 0.35, 0.0, 1.0)
	if full_throttle and free > 4.0:
		thr = 1.0
		brk = 0.0
	# ---- steering
	var steer := 0.0
	if not stop:
		if u.overtake > 0.0:
			# out in the opposite lane: aim that far to the left of the lane the route wants
			var hf := -car.global_basis.z
			var hl := Vector2(hf.z, -hf.x)
			if hl.length_squared() > 0.0001:
				steer_to += hl.normalized() * u.overtake
		steer = _steer_for(car, steer_to)
	# ---- stuck: back out of it. A car held at a standstill by the clearance probe (limit 0, so no
	# throttle) never built up stuck time before, which is how a unit could sit nose to a wall for
	# the rest of the run: any standing car that is supposed to be driving counts.
	var want_move := not stop and dist > ARREST_STOP_MAX
	var off_road := not _on_road(u, c2)
	if off_road and want_move:
		u.off_t += dt
	else:
		u.off_t = 0.0
	if want_move and speed < 0.5 and u.reverse_t <= 0.0:
		u.stuck_t += dt
	else:
		u.stuck_t = 0.0
	# a recovery that is followed by another one without the car getting anywhere is a loop: count
	# it, and forget it as soon as the car really drives away from where it failed
	if u.rec_n > 0:
		u.rec_t += dt
		if c2.distance_to(u.rec_from) > RECOVERY_ESCAPE:
			u.rec_n = 0
			u.rec_t = 0.0
	# Wheels turning is not driving. A car rocking on full lock between the kerb and the building
	# line, or reversing into the same parking meter, repeats one manoeuvre: it creeps, so the stuck
	# timer never fills, the reverse it triggers never gets it anywhere and the fresh route sends it
	# back into the same corner. What counts here is ground covered, not speed: a unit that has not
	# got PROGRESS_MOVE metres away from where it was last doing so in PROGRESS_TIME seconds cannot
	# drive out of there, and the next reverse will not change that. Standing off the asphalt for
	# OFFROAD_MAX seconds and a reverse loop that has been running for RECOVERY_LOOP seconds are the
	# same verdict. A car held up by another vehicle is not wedged — that queue clears through the
	# overtake rule — so the verdict is only acted on when the clearance box holds no vehicle.
	if want_move and dist > ARRIVE_NEAR:
		if c2.distance_to(u.prog_from) > PROGRESS_MOVE:
			u.prog_from = c2
			u.prog_t = 0.0
		else:
			u.prog_t += dt
		var looping: bool = u.rec_n > 0 and u.rec_t > RECOVERY_LOOP
		if u.prog_t > PROGRESS_TIME or u.off_t > OFFROAD_MAX or looping:
			if _probe_blocker(car, space, free) == null:
				u.redispatch = true
	else:
		u.prog_from = c2
		u.prog_t = 0.0
	if u.reverse_t > 0.0:
		u.reverse_t -= dt
		thr = REVERSE_THROTTLE
		brk = 0.0
		steer = u.recovery_steer
		if u.reverse_t <= 0.0:
			# fresh route once the car is out of the corner, so it does not drive back into it
			u.plan_t = PLAN_INTERVAL
			u.stuck_t = 0.0
			# a car that did not move at all is wedged on something: back out for longer next time
			if c2.distance_to(u.rev_from) < 0.8:
				u.rev_esc = mini(u.rev_esc + 1, 2)
			else:
				u.rev_esc = 0
	elif u.stuck_t > STUCK_TIME:
		u.stuck_t = 0.0
		# the reverse that was meant to get the car out did not work and it is stuck again inside
		# RECOVERY_WINDOW: repeating the same reverse only feeds the loop, so the unit is swapped
		# out for a fresh one instead (Police._redispatch)
		if u.rec_n >= RECOVERY_FAILS and u.rec_t <= RECOVERY_WINDOW and dist > ARRIVE_NEAR \
				and _probe_blocker(car, space, free) == null:
			u.redispatch = true
		else:
			if u.rec_n == 0 or u.rec_t > RECOVERY_WINDOW:
				u.rec_n = 0
				u.rec_t = 0.0
				u.rec_from = c2
				u.rev_esc = 0
			u.rec_n += 1
			u.reverse_t = REVERSE_TIME * (1.0 + 0.6 * float(u.rev_esc))
			u.rev_from = c2
			u.recovery_steer = _recovery_steer(steer)
	car.throttle_in = thr
	car.brake_in = brk
	car.steer_in = steer
	u.throttle = thr
	u.brake = brk
	u.steer = steer
	u.target = steer_to


## Wheel direction for backing out of a corner: reversing with the opposite lock swings the nose
## the way the route wants it, reversing straight with no lock at all when there is no preference.
func _recovery_steer(steer: float) -> float:
	if absf(steer) > 0.15:
		return -signf(steer)
	return -1.0


func _park(car: Vehicle) -> void:
	car.throttle_in = 0.0
	car.steer_in = 0.0
	car.brake_in = 1.0


func _exit_cops(u) -> void:
	if u.on_foot:
		return
	u.on_foot = true
	if not is_instance_valid(u.car):
		return
	var car: Vehicle = u.car
	var yaw := Util.yaw_from_dir(-car.global_basis.z)
	for c in u.cops:
		if not c.alive():
			continue
		var cop: Character = c.node
		if cop.seated_in == null:
			c.on_foot = true
			continue
		var side := 1.0 if c.seat == 0 else -1.0
		var spot := _cop_spot(car, side)
		cop.stand_up(spot, yaw)
		cop.anim_lod = 2
		c.on_foot = true
		c.aim_t = 0.0
		c.arrest_t = 0.0
		c.shoot_t = FIRST_SHOT
	car.steer_in = 0.0
	car.throttle_in = 0.0
	car.brake_in = 1.0
	car.set_driver(null)


func _player_velocity() -> Vector3:
	if _player == null:
		return Vector3.ZERO
	var pl := _player_pl
	if pl != null and pl.current_vehicle is Vehicle:
		return (pl.current_vehicle as Vehicle).linear_velocity
	return pl.velocity if pl != null else Vector3.ZERO


# ------------------------------------------------------------------ staying on the asphalt

## Spatial hash of the drivable edges, so an on-road question costs a handful of edges instead of
## the whole graph. Each centre line is sampled at half a cell, far finer than the radius a query
## looks at, so no drivable edge near a query point can be missed.
func _build_road_grid() -> void:
	_road_grid.clear()
	if graph == null:
		return
	for e: RoadGraph.Edge in graph.edges:
		if not RouteScript.usable(e, true):
			continue
		var pts := e.pts
		if pts.is_empty():
			continue
		if pts.size() == 1:
			_road_cell_add(pts[0], e.id)
			continue
		var step := ROAD_CELL * 0.5
		for i in range(1, pts.size()):
			var a: Vector2 = pts[i - 1]
			var b: Vector2 = pts[i]
			var n := maxi(1, int(ceil(a.distance_to(b) / step)))
			for k in range(n + 1):
				_road_cell_add(a.lerp(b, float(k) / float(n)), e.id)


func _road_cell_add(p: Vector2, id: int) -> void:
	var key := Vector2i(int(floor(p.x / ROAD_CELL)), int(floor(p.y / ROAD_CELL)))
	var list: PackedInt32Array = _road_grid.get(key, PackedInt32Array())
	if list.has(id):
		return
	list.append(id)
	_road_grid[key] = list


## Rebuilds the drivable edges around a unit every NEAR_DT seconds (or at once when it never had a
## list). The on-road test then walks this short list instead of the whole graph.
func _refresh_near(u, car: Vehicle, dt: float) -> void:
	u.near_t -= dt
	if u.near_t > 0.0 and not u.near_edges.is_empty():
		return
	u.near_t = NEAR_DT
	var c := Vector2(car.global_position.x, car.global_position.z)
	u.near_at = c
	if graph == null:
		u.near_edges = []
		return
	var r := int(ceil(NEAR_RADIUS / ROAD_CELL))
	var cx := int(floor(c.x / ROAD_CELL))
	var cz := int(floor(c.y / ROAD_CELL))
	var seen := {}
	var out: Array = []
	for ix in range(cx - r, cx + r + 1):
		for iz in range(cz - r, cz + r + 1):
			var ids: PackedInt32Array = _road_grid.get(Vector2i(ix, iz), PackedInt32Array())
			for id: int in ids:
				if seen.has(id):
					continue
				seen[id] = true
				var e: RoadGraph.Edge = graph.edges[id]
				if RouteScript.dist_to_edge(e, c) <= NEAR_RADIUS + e.half:
					out.append(e)
	u.near_edges = out


## True when p is on the asphalt: no farther than a metre inside the kerb from the centre line of
## some drivable edge. Edge ends sit on their junction node, so junction interiors count as road.
func _on_road(u, p: Vector2) -> bool:
	for e: RoadGraph.Edge in u.near_edges:
		if not RouteScript.usable(e, u.runways):
			continue
		if RouteScript.dist_to_edge(e, p) <= e.half - KERB_MARGIN:
			return true
	return false


## True when the straight line from a to b stays on the asphalt for its whole length.
func _line_on_road(u, a: Vector2, b: Vector2) -> bool:
	var n := maxi(1, int(ceil(a.distance_to(b) / LINE_STEP)))
	for i in range(n + 1):
		if not _on_road(u, a.lerp(b, float(i) / float(n))):
			return false
	return true


## Nearest point of the planned route that is on the asphalt: where a car heads after a collision
## pushed it onto the kerb or a reverse-out left it pointing at a wall.
func _nearest_road_point(u, p: Vector2) -> Vector2:
	var path: PackedVector2Array = u.path
	if path.is_empty():
		return p
	var from := maxi(0, u.seg - 2)
	var last := mini(path.size() - 2, u.seg + 6)
	var best: Vector2 = path[clampi(u.seg, 0, path.size() - 1)]
	var bd := 1.0e18
	for i in range(from, last + 1):
		var a: Vector2 = path[i]
		var b: Vector2 = path[i + 1]
		var ab := b - a
		var l2 := ab.length_squared()
		var t := 0.0 if l2 < 1.0e-6 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var q := a + ab * t
		if p.distance_squared_to(q) > NEAR_RADIUS * NEAR_RADIUS:
			continue
		if not _on_road(u, q):
			continue
		var d := p.distance_squared_to(q)
		if d < bd:
			bd = d
			best = q
	return best


func _route_point(u, car: Vehicle, goal: Vector3, dt: float, speed: float) -> Vector2:
	u.plan_t += dt
	if u.plan_t >= PLAN_INTERVAL or u.path.size() < 2:
		u.plan_t = 0.0
		_plan_route(u, car, goal)
	var p := Vector2(car.global_position.x, car.global_position.z)
	u.turn_cap = ROUTE_TOP
	if u.path.size() < 2:
		return Vector2(goal.x, goal.z)
	# the car itself is on the kerb (a collision shoved it there, or it is still backing out of a
	# corner): head for the nearest point of the route that is on the road again, slowly
	if not _on_road(u, p):
		u.turn_cap = OFF_ROAD_SPEED
		return _nearest_road_point(u, p)
	# pure pursuit: the furthest point of the route that the car can still see over asphalt. A long
	# lookahead reaches across the inside corner of a junction and pulls the car over the kerb, so
	# it is halved until the line from the car to the target is on the road.
	var target := p
	var look := clampf(10.0 + 0.35 * speed, 10.0, 16.0)
	for i in LOOK_TRIES:
		target = _lookahead(u, p, look)
		if _line_on_road(u, p, target):
			break
		look = maxf(look * 0.5, LOOK_MIN)
	u.turn_cap = _turn_speed(u, p)
	return target


## The drivable edge the unit is standing on, or null when it is not on the asphalt.
func _unit_edge(u, car: Vehicle) -> RoadGraph.Edge:
	if graph == null:
		return null
	var p := Vector2(car.global_position.x, car.global_position.z)
	var best: RoadGraph.Edge = null
	var bd := 1.0e18
	for e: RoadGraph.Edge in u.near_edges:
		if not RouteScript.usable(e, u.runways):
			continue
		var d := RouteScript.dist_to_edge(e, p)
		if d < bd:
			bd = d
			best = e
	if best == null or bd > best.half - KERB_MARGIN:
		return null
	return best


## Which end of edge `e` a route to `to` should start from: the one whose drive is the shorter of the
## two. Starting at the nearest junction sent a unit the wrong way up its own street whenever the
## junction behind it happened to be the closer one, and that leg is pure loss: fifty metres of
## driving away from the player before the route may turn towards him, long enough for the pursuit
## to look abandoned.
func _route_start_node(e: RoadGraph.Edge, p: Vector2, to: int, runways: bool) -> int:
	if graph == null or e == null or to < 0 or to >= graph.nodes.size():
		return -1
	var pick := -1
	var pick_len := 1.0e18
	for nid: int in [e.a, e.b]:
		var nodes := RouteScript.find_path(graph, nid, to, runways)
		if nodes.is_empty():
			continue
		var total: float = p.distance_to(graph.nodes[nid].pos)
		for i in range(nodes.size() - 1):
			var seg := RouteScript.edge_between(graph, nodes[i], nodes[i + 1])
			if seg != null:
				total += seg.length
		if total < pick_len:
			pick_len = total
			pick = nid
	return pick


## The end of the unit's own street the route should start from. The car drives forward, so the end
## ahead of it wins whenever a route runs from there; driving back past the spot it just came from
## costs the pursuit that leg twice. Only a dead end sends the unit the other way.
func _route_start_ahead(u, car: Vehicle, ce: RoadGraph.Edge, to: int) -> int:
	if graph == null or ce == null or to < 0:
		return -1
	var p := Vector2(car.global_position.x, car.global_position.z)
	var fwd := -car.global_basis.z
	var h := Vector2(fwd.x, fwd.z)
	var ahead := -1
	var behind := -1
	for nid: int in [ce.a, ce.b]:
		var s := 0.0
		if h.length_squared() > 0.0001:
			s = (graph.nodes[nid].pos - p).dot(h.normalized())
		if s >= -0.5:
			ahead = nid
		else:
			behind = nid
	if ahead >= 0 and not RouteScript.find_path(graph, ahead, to, u.runways).is_empty():
		return ahead
	if behind >= 0 and not RouteScript.find_path(graph, behind, to, u.runways).is_empty():
		return behind
	return -1


func _plan_route(u, car: Vehicle, goal: Vector3) -> void:
	if graph == null:
		u.path = PackedVector2Array()
		return
	var runways := false
	if layout != null:
		runways = layout.district_at(goal.x, goal.z) == "Aeropuerto"
	u.runways = runways
	var to := RouteScript.nearest_node(graph, goal)
	var from := RouteScript.nearest_node(graph, car.global_position)
	var ce := _unit_edge(u, car)
	if to >= 0:
		var here := _route_start_ahead(u, car, ce, to)
		if here >= 0:
			from = here
	if from < 0 or to < 0:
		u.path = PackedVector2Array()
		return
	if from == to and ce != null:
		# the street the unit is on ends at the goal junction: the route is the rest of this edge,
		# which a one-node path cannot describe
		from = ce.b if ce.a == to else ce.a
	var nodes := RouteScript.find_path(graph, from, to, runways)
	var path := RouteScript.lane_path(graph, nodes)
	# a route that begins at the junction ahead hides the turn the car has to make to get onto it
	# (and the lane it is already in), so start the polyline where the car is
	if not path.is_empty():
		var head := _lane_start(u, car, path)
		if head.is_finite() and head.distance_to(path[0]) > 3.0:
			path.insert(0, head)
	# the lane polyline ends at the junction closest to the goal. Carry it on to the projection of
	# the goal on the last edge, so a unit drives into the block the player is in and stops beside
	# him instead of halting at the junction node.
	if nodes.size() >= 2 and path.size() >= 2:
		var last_node: int = nodes[nodes.size() - 1]
		var fe: RoadGraph.Edge = RouteScript.edge_between(graph, nodes[nodes.size() - 2], last_node)
		if fe != null:
			var g2 := Vector2(goal.x, goal.z)
			var s := RouteScript.project_s(fe, g2)
			var lp := RouteScript.lane_point(graph, fe, nodes[nodes.size() - 2], s)
			if RouteScript.along_from(fe, nodes[nodes.size() - 2], g2) <= fe.length - 0.5:
				path[path.size() - 1] = lp
			else:
				path.append(lp)
	# The last junction of a route is not always on the street the player is standing in: a route
	# that came in over the crossing street ends its polyline forty metres from him, so the unit
	# stops in the junction and the cops have to walk. When that happens, carry the route on along
	# the street nearest the goal that touches the last junction.
	if path.size() >= 2 and not nodes.is_empty():
		var g3 := Vector2(goal.x, goal.z)
		if path[path.size() - 1].distance_to(g3) > ARRIVE_END:
			var ln: int = nodes[nodes.size() - 1]
			var ge: RoadGraph.Edge = null
			var gd := 1.0e18
			for eid: int in graph.nodes[ln].edges:
				var e: RoadGraph.Edge = graph.edges[eid]
				if not RouteScript.usable(e, runways):
					continue
				var dd := RouteScript.dist_to_edge(e, g3)
				if dd < gd:
					gd = dd
					ge = e
			if ge != null:
				path.append(RouteScript.lane_point(graph, ge, ln, RouteScript.project_s(ge, g3)))
	u.path = path
	u.seg = 0



## Lane point a couple of metres behind the car on the road it is driving along, or Vector2.INF
## when the polyline should start at the route's own first point. Pure pursuit and the turn braking
## both work from the lane polyline, so a car that is still before the start of its route needs its
## own lane stitched in front of it; a car that already sits beside the route must not get one.
## A head point stuck 2 m behind such a car lands in the *opposite* lane (the lane point of a road
## depends on the way it is driven) and asks for the U-turn a patrol car cannot make in a street,
## which is how a unit used to turn round and round at a kerb until the run was over: so the head
## is only added when the car really is behind the route start and pointing the way it leaves.
func _lane_start(u, car: Vehicle, path: PackedVector2Array) -> Vector2:
	if graph == null or path.size() < 2:
		return Vector2.INF
	var p := Vector2(car.global_position.x, car.global_position.z)
	var best := _unit_edge(u, car)
	if best == null:
		return Vector2.INF
	# the direction the route leaves in: the first real stretch of road, not the metre-long stitch
	# a lane polyline puts across the junction between two edges
	var rd := Vector2.ZERO
	for i in range(1, mini(path.size(), 5)):
		var seg := path[i] - path[i - 1]
		if seg.length() > TURN_MIN_LEN:
			rd = seg.normalized()
			break
	if rd == Vector2.ZERO:
		return Vector2.INF
	# the route already passes the car: a head point behind it would only fold the polyline back
	if (p - path[0]).dot(rd) >= -LANE_BACK:
		return Vector2.INF
	# and the car has to point the way the route leaves, or the head is a U-turn demand
	var fwd := -car.global_basis.z
	var f := Vector2(fwd.x, fwd.z)
	if f.length_squared() < 0.0001:
		return Vector2.INF
	f = f.normalized()
	if f.dot(rd) < 0.4:
		return Vector2.INF
	# the lane a head point sits in is the lane of the route, not of the car's heading snapped onto
	# the road: a car crossing a junction at a shallow angle used to get a head point in the
	# opposite lane, which asks for a lane change over the kerb right at the corner
	if absf(rd.dot(best.dir)) < 0.5:
		return Vector2.INF
	var rev: bool = rd.dot(best.dir) < 0.0
	var travel: Vector2 = -best.dir if rev else best.dir
	var s := RouteScript.project_s(best, p)
	s = s + LANE_BACK if rev else s - LANE_BACK
	var off: float = float(best.median) + RouteScript.LANE_W * 0.5
	return graph.edge_point(best, clampf(s, 0.0, best.length)) + RoadGraph.perp(travel) * off


func _lookahead(u, p: Vector2, look: float) -> Vector2:
	var path: PackedVector2Array = u.path
	if path.size() < 2:
		return path[0] if path.size() == 1 else p
	var best_d := 1.0e18
	var best_i: int = clampi(u.seg, 0, path.size() - 2)
	var best_t := 0.0
	# only the next few segments are searched: on a route that comes back along the same street the
	# nearest point of the whole polyline can lie on the return leg, and the car would then steer
	# at a target on the far side of a block
	var from := maxi(0, best_i - 1)
	var last := mini(path.size() - 2, best_i + 8)
	for i in range(from, last + 1):
		var a: Vector2 = path[i]
		var ab: Vector2 = path[i + 1] - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 0.000001:
			t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * t)
		if d < best_d:
			best_d = d
			best_i = i
			best_t = t
	if best_i >= path.size() - 1:
		best_i = path.size() - 2
		best_t = 0.0
	u.seg = best_i
	var remain := look
	var i2 := best_i
	var t2 := best_t
	while i2 < path.size() - 1:
		var a2: Vector2 = path[i2]
		var b2: Vector2 = path[i2 + 1]
		var seglen := a2.distance_to(b2)
		var left := seglen * (1.0 - t2)
		if remain <= left:
			return a2.lerp(b2, t2 + remain / maxf(seglen, 0.001))
		remain -= left
		i2 += 1
		t2 = 0.0
	return path[path.size() - 1]


## Speed the next bend of the route allows. A unit that carries full speed into a junction cannot
## follow its lane around the corner and ends up on the pavement at the far side, where props and
## the building line hold it forever, so the corner speed is worked out ahead of time and taken in
## over the braking distance.
func _turn_speed(u, p: Vector2) -> float:
	var path: PackedVector2Array = u.path
	if path.size() < 3:
		return ROUTE_TOP
	var i := clampi(u.seg, 0, path.size() - 2)
	var a: Vector2 = path[i]
	var b: Vector2 = path[i + 1]
	var ab := b - a
	var l2 := ab.length_squared()
	var t := 0.0 if l2 < 0.0001 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
	# the lane polyline stitches one edge to the next with a short hop inside the junction, so the
	# direction of the road is the direction of the last real stretch driven
	var j := i
	var guard := 0
	while j > 0 and guard < 4 and path[j].distance_to(path[j + 1]) <= TURN_MIN_LEN:
		j -= 1
		guard += 1
	var last_dir := Vector2.ZERO
	if path[j].distance_to(path[j + 1]) > TURN_MIN_LEN:
		last_dir = (path[j + 1] - path[j]).normalized()
	var along := a.distance_to(b) * (1.0 - t)
	var bend := -1.0
	var angle := 0.0
	while i + 1 < path.size() - 1 and along <= TURN_SCAN:
		var c: Vector2 = path[i + 1]
		var d: Vector2 = path[i + 2]
		var seg := c.distance_to(d)
		if seg > TURN_MIN_LEN:
			var dir := (d - c) / seg
			if last_dir != Vector2.ZERO and bend < 0.0:
				var turn := absf(last_dir.angle_to(dir))
				if turn >= TURN_ANGLE_MIN:
					bend = along
					angle = turn
			last_dir = dir
		along += seg
		i += 1
	if bend < 0.0:
		return ROUTE_TOP
	var vc := clampf(ROUTE_TOP - angle * TURN_SLOW, TURN_MIN_SPEED, ROUTE_TOP)
	var room := maxf(bend - TURN_RELEASE, 0.0)
	return clampf(sqrt(vc * vc + 2.0 * TURN_ACC * room), TURN_MIN_SPEED, ROUTE_TOP)


func _steer_for(car: Vehicle, target: Vector2) -> float:
	var p := Vector2(car.global_position.x, car.global_position.z)
	var dx := target.x - p.x
	var dz := target.y - p.y
	var far := sqrt(dx * dx + dz * dz)
	if far < 1.0:
		far = 1.0
	var f := -car.global_basis.z
	var yaw := atan2(-f.x, -f.z)
	var want := atan2(-dx, -dz)
	var err := wrapf(want - yaw, -PI, PI)
	# pure pursuit gives a *zero* wheel angle for a target straight behind the car (sin(pi) = 0),
	# which left a unit that spawned facing the wrong way driving away until it hit a wall
	if absf(err) > U_TURN_ANGLE:
		return 1.0 if err > 0.0 else -1.0
	var curv := 2.0 * sin(err) / far
	var ang := atan(2.6 * curv)
	return clampf(ang / 0.55, -1.0, 1.0)


func _angle_to(car: Vehicle, target: Vector2) -> float:
	var p := Vector2(car.global_position.x, car.global_position.z)
	var dx := target.x - p.x
	var dz := target.y - p.y
	if abs(dx) < 0.001 and abs(dz) < 0.001:
		return 0.0
	var f := -car.global_basis.z
	var yaw := atan2(-f.x, -f.z)
	var want := atan2(-dx, -dz)
	return wrapf(want - yaw, -PI, PI)


## Forward clearance in metres from the front bumper, ignoring characters and the car we are chasing.
## The probe is a thin box level with the bonnet, swept along the travel direction with cast_motion,
## so the gap comes from the shape that is really in the way. Measuring node positions instead is
## useless here: the road and the terrain are single static bodies whose origin is nowhere near the
## car, which used to report a "distance" of zero and brake the unit to a standstill.
func _free_ahead(car: Vehicle, space: PhysicsDirectSpaceState3D, speed: float, target: Vehicle) -> float:
	if space == null or _probe_box == null:
		return 1.0e9
	var length := speed * speed / (2.0 * HARD_BRAKE_ACC) + 6.0
	var b := car.global_basis.orthonormalized()
	var fwd := -b.z
	_shape_q.shape = _probe_box
	# the box underside rides PROBE_RISE - PROBE_SIZE.y * 0.5 = 0.66 m above the car origin and the
	# origin is about 0.36 m over the road, so the road surface is never inside the shape
	_shape_q.transform = Transform3D(b, car.global_position + Vector3.UP * PROBE_RISE + fwd * PROBE_AHEAD)
	_shape_q.motion = fwd * length
	var skip: Array[RID] = [car.get_rid()]
	if target != null and is_instance_valid(target):
		skip.append(target.get_rid())
	_shape_q.exclude = skip
	var frac := space.cast_motion(_shape_q)
	if frac.is_empty() or frac[0] >= 1.0:
		return 1.0e9
	# a car that stands beside us is not in the way: the box reaches into the parking lane on one
	# side and over the median on the other, and stopping for a parked car held a unit up forever.
	# Only a hit pays for the second query.
	var side := _side_vehicles(car, space, b.x.normalized(), skip)
	if not side.is_empty():
		skip.append_array(side)
		_shape_q.exclude = skip
		frac = space.cast_motion(_shape_q)
		if frac.is_empty() or frac[0] >= 1.0:
			return 1.0e9
	return maxf(frac[0] * length, 0.0)


## RIDs of vehicles the clearance box touches that lie beside the car rather than in its path.
func _side_vehicles(car: Vehicle, space: PhysicsDirectSpaceState3D, right: Vector3,
		skip: Array[RID]) -> Array[RID]:
	var out: Array[RID] = []
	var hits := space.intersect_shape(_shape_q, 8)
	if hits.is_empty():
		return out
	var cpos := car.global_position
	for h in hits:
		var other := h.get("collider") as CollisionObject3D
		if other == null or other.get_rid() in skip:
			continue
		if not other.is_in_group("vehicles"):
			continue
		var off: float = ((other as Node3D).global_position - cpos).dot(right)
		if absf(off) > PROBE_SIZE.x * 0.5 + 0.55:
			out.append(other.get_rid())
	return out


## Overtaking a vehicle that stands in the lane. The car only ever moves into the opposite lane, and
## only when that lane is asphalt and empty for OVERTAKE_AHEAD metres; otherwise it keeps waiting
## behind the obstacle. Returns the clearance the speed limit should use: the opposite lane's while
## the car is out there, our own lane's otherwise. The player's car is rammed, never overtaken.
func _manage_overtake(u, car: Vehicle, space: PhysicsDirectSpaceState3D, free: float,
		speed: float, target: Vehicle, c2: Vector2, dt: float) -> float:
	if target != null:
		return free
	var fwd := -car.global_basis.z
	var hd := Vector2(fwd.x, fwd.z)
	if hd.length_squared() < 0.0001:
		return free
	hd = hd.normalized()
	if u.overtake > 0.0:
		u.pass_t += dt
		var past: float = (c2 - u.pass_pos).dot(hd)
		var out_free := _offset_free(car, space, -u.overtake, OVERTAKE_AHEAD)
		if past > OVERTAKE_END or u.pass_t > OVERTAKE_MAX or out_free < OVERTAKE_GAP:
			# the obstacle is behind, the pass took too long or the opposite lane filled up
			u.overtake = 0.0
			u.pass_t = 0.0
			u.slow_t = 0.0
			return free
		return out_free
	if free >= OVERTAKE_GAP or speed >= OVERTAKE_SLOW:
		u.slow_t = 0.0
		return free
	u.slow_t += dt
	u.ov_check_t -= dt
	if u.slow_t < OVERTAKE_HOLD or u.ov_check_t > 0.0:
		return free
	u.ov_check_t = OVERTAKE_RETRY
	var blk := _probe_blocker(car, space, free)
	if blk == null:
		u.slow_t = 0.0
		return free
	# the passing line has to be asphalt all the way, and the lane itself has to be clear
	if not _line_on_road(u, c2, c2 + hd * OVERTAKE_AHEAD - RoadGraph.perp(hd) * OVERTAKE_OFFSET):
		return free
	if _offset_free(car, space, -OVERTAKE_OFFSET, OVERTAKE_AHEAD) < OVERTAKE_AHEAD - 0.5:
		return free
	u.overtake = OVERTAKE_OFFSET
	u.pass_pos = Vector2(blk.global_position.x, blk.global_position.z)
	u.pass_t = 0.0
	return _offset_free(car, space, -OVERTAKE_OFFSET, OVERTAKE_AHEAD)


## The vehicle sitting in the clearance probe, or null when the box holds a wall, a prop or nothing
## drivable at all. Only called when a unit has been held up long enough to look for a way past.
func _probe_blocker(car: Vehicle, space: PhysicsDirectSpaceState3D, free: float) -> Node3D:
	if space == null:
		return null
	var b := car.global_basis.orthonormalized()
	var fwd := -b.z
	var d := clampf(free, 0.0, 30.0)
	_shape_q.shape = _probe_box
	_shape_q.transform = Transform3D(b, car.global_position + Vector3.UP * PROBE_RISE +
		fwd * (PROBE_AHEAD + d + 0.4))
	_shape_q.motion = Vector3.ZERO
	_shape_q.exclude = [car.get_rid()]
	var hits := space.intersect_shape(_shape_q, 6)
	for h in hits:
		var o := h.get("collider") as Node3D
		if o == null or o == car:
			continue
		if o.is_in_group("vehicles"):
			return o
	return null


## Forward clearance of the probe box moved `right_off` metres along the car's right vector; a
## negative value moves the box into the opposite lane.
func _offset_free(car: Vehicle, space: PhysicsDirectSpaceState3D, right_off: float,
		length: float) -> float:
	if space == null:
		return 1.0e9
	var b := car.global_basis.orthonormalized()
	var fwd := -b.z
	var right := b.x.normalized()
	_shape_q.shape = _probe_box
	_shape_q.transform = Transform3D(b, car.global_position + Vector3.UP * PROBE_RISE +
		fwd * PROBE_AHEAD + right * right_off)
	_shape_q.motion = fwd * length
	_shape_q.exclude = [car.get_rid()]
	var frac := space.cast_motion(_shape_q)
	if frac.is_empty() or frac[0] >= 1.0:
		return 1.0e9
	return maxf(frac[0] * length, 0.0)


# ------------------------------------------------------------------ helpers

func _clear_line(from: Vector3, to: Vector3) -> bool:
	var space := get_world_3d().direct_space_state
	if space == null:
		return false
	_ray.from = from
	_ray.to = to
	return space.intersect_ray(_ray).is_empty()


func _in_view(pos: Vector3) -> bool:
	var cam := Game.camera
	if cam == null or not is_instance_valid(cam):
		return false
	return cam.is_position_in_frustum(pos)


func _cop_spot(car: Vehicle, side: float) -> Vector3:
	var b := car.global_basis
	var right := b.x.normalized()
	var cands: Array[Vector3] = [
		car.global_position + right * (1.95 * side),
		car.global_position - right * (1.95 * side),
		car.global_position - (-b.z).normalized() * 2.8,
	]
	for p in cands:
		var y := _ground_at(p)
		if y > -100.0:
			p.y = y + 0.06
		if _spot_free(car, p):
			return p
	return car.get_exit_position()


func _ground_at(pos: Vector3) -> float:
	var space := get_world_3d().direct_space_state
	if space == null:
		return -1000.0
	_ray.from = pos + Vector3.UP * 2.5
	_ray.to = pos - Vector3.UP * 6.0
	var hit := space.intersect_ray(_ray)
	if hit.is_empty():
		return -1000.0
	return (hit["position"] as Vector3).y


func _spot_free(car: Vehicle, pos: Vector3) -> bool:
	var space := get_world_3d().direct_space_state
	if space == null:
		return false
	_shape_q.shape = _cop_cap
	_shape_q.transform = Transform3D(Basis(), pos + Vector3.UP * 0.95)
	_shape_q.exclude = [car.get_rid()]
	return space.intersect_shape(_shape_q, 1).is_empty()


# ------------------------------------------------------------------ arrest

func _do_bust() -> void:
	busted.emit()
	heat = 0.0
	_level = 0
	Game.set_wanted(0)
	# main respawns the player and resets the level; in a scene where main is not the running game
	# (tests instance main.tscn as a child) its player reference is empty and there is nothing to do
	if main != null and main.has_method("on_busted"):
		var who: Variant = main.get("player")
		if who != null:
			main.call("on_busted")
	clear()
