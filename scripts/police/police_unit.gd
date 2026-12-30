extends RefCounted
## One police unit: a car and the cops that ride in it.
##
## Everything the pursuit needs to remember between two decisions lives here, so the Police node
## stays a pure decision engine and the unit can be dropped in one call.


## One cop of a unit: the Character, the seat it rides in and its shooting state.
class Cop:
	var node: Character
	var seat := 0
	var gone := false
	var on_foot := false
	var shoot_t := 0.0          ## seconds until the next shot
	var aim_t := 0.0            ## seconds on target (first shot gate)
	var aim_err := 0.0698       ## aim cone half angle in radians, 4 degrees
	var bias_x := 0.0           ## fixed offset inside the cone, refreshed now and then
	var bias_y := 0.0
	var bias_t := 0.0
	var arrest_t := 0.0         ## seconds spent within ARREST_RANGE of the player

	func alive() -> bool:
		return node != null and is_instance_valid(node) and node.is_alive()


var car: Vehicle = null
var cops: Array = []            ## Array[Cop]
var spawned_at := 0.0

# --- driving
var decide_t := 0.0             ## accumulator, staggered per unit
var plan_t := 0.0
var path := PackedVector2Array()
var seg := 0
var throttle := 0.0
var steer := 0.0
var brake := 0.0
var stuck_t := 0.0
var reverse_t := 0.0
var recovery_steer := 0.0       ## wheel direction held during the reverse out of a corner
var no_prog := 0.0
var best_d := 1.0e9
var on_foot := false            ## the cops left the car, it is parked now
var abandoned := false          ## both cops are dead
var dead_t := 0.0
var pcar_stop_t := 0.0          ## how long the player's car has been slower than 3 m/s
var passenger_shoot_t := 0.0
var last_attacker: Node = null
var target := Vector2.ZERO     ## last point the car steered at, for the probe traces

# --- road keeping
var near_edges: Array = []      ## drivable edges around the car, rebuilt every NEAR_DT seconds
var near_t := 0.0               ## seconds until the near list is rebuilt
var near_at := Vector2.ZERO     ## where the near list was built
var runways := false            ## the goal is in the Aeropuerto: runway and taxiway count as road
var reach_t := 0.0              ## seconds without closing in on the end of the route
var reach_d := 1.0e9            ## closest approach to the end of the route so far
var turn_cap := 24.0            ## speed the next bend of the route allows, m/s
var rev_esc := 0                ## how often the reverse out of a corner had to be repeated
var rev_from := Vector2.ZERO    ## where the current reverse started
var rec_n := 0                  ## recoveries started since the car last drove away, counts the loop
var rec_t := 0.0                ## seconds since the current recovery loop began
var rec_from := Vector2.ZERO    ## where the current recovery loop began
var prog_t := 0.0               ## seconds the car has been nearer than PROGRESS_MOVE to prog_from
var prog_from := Vector2.ZERO   ## last spot the car had really moved away from, xz
var off_t := 0.0                ## seconds the car has been off the asphalt
var redispatch := false         ## the recovery looped: Police has to swap this unit out

# --- overtaking
var slow_t := 0.0               ## seconds held below 2 m/s by a vehicle that is not the target
var ov_check_t := 0.0           ## seconds until the opposite lane is checked again
var overtake := 0.0             ## metres to the left of the lane while passing, 0 = in lane
var pass_pos := Vector2.ZERO    ## where the passed vehicle stood when the car moved out
var pass_t := 0.0               ## how long the car has been in the opposite lane


func driver_cop() -> Character:
	for c: Cop in cops:
		if c.seat == 0 and c.alive():
			return c.node
	return null


func passenger_cop() -> Character:
	for c: Cop in cops:
		if c.seat == 1 and c.alive():
			return c.node
	return null


func cop_for(n: Character) -> Cop:
	for c: Cop in cops:
		if c.node == n:
			return c
	return null


## Any living cop, seated or on foot.
func living_count() -> int:
	var n := 0
	for c: Cop in cops:
		if c.alive():
			n += 1
	return n


func on_foot_count() -> int:
	var n := 0
	for c: Cop in cops:
		if c.alive() and c.on_foot:
			n += 1
	return n
