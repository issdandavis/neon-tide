extends RefCounted
## Visible drivers for the traffic cars.
##
## Traffic asks for a driver with driver_factory(car); this file builds one Character, seats it in
## the car and keeps a pool of bodies so that the traffic system recycling a car every few seconds
## does not rebuild a 20k triangle human every time. A driver that leaves its car (the player took
## it, or the car was bailed out of) steps out through car.get_exit_position() and is handed to the
## pedestrian manager as an ordinary pedestrian.

const SEAT_WHEEL := Vector3(0.0, 0.30, -0.44)   ## same wheel centre the player uses
const SEAT_LEGS := Vector2(0.32, 0.62)
const SEAT_RECLINE := 0.22
const HIDE_DIST := 70.0                          ## the body is hidden beyond this from the camera
const POOL_MAX := 64


## A Character that can be carjacked: Player.enter_vehicle calls this on the previous driver.
class Driver extends Character:
	var car: Vehicle
	var peds_mgr: Node
	var aggressive := false

	func on_carjack(car_node: Vehicle, player: Node) -> void:
		if peds_mgr == null or not is_instance_valid(peds_mgr):
			return
		peds_mgr.call("bail_driver", self, car_node, player)


var peds: Node
var rng := RandomNumberGenerator.new()

var _by_car := {}          ## car instance id -> Driver
var _active: Array = []    ## Driver, seated or stepping out
var _pool: Array = []      ## Driver, unseated and waiting for a car
var _made := 0


func setup(peds_node: Node) -> void:
	peds = peds_node
	rng.randomize()


func active_count() -> int:
	return _active.size()


func pool_count() -> int:
	return _pool.size()


## True when this body belongs to the pool of drivers.
func owns(d: Node) -> bool:
	if d == null:
		return false
	return _active.has(d) or _pool.has(d)


func made_count() -> int:
	return _made


# ------------------------------------------------------------------ seating

## The driver of a car, seated in seat 0. The same car always gets the same body back.
func make(car: Vehicle) -> Node:
	if car == null or not is_instance_valid(car) or peds == null:
		return null
	var key := car.get_instance_id()
	var had: Variant = _by_car.get(key)
	if had != null and is_instance_valid(had):
		return had
	var d: Driver = _take()
	if d == null:
		return null
	if not _has_model(d):
		_build(d)
	d.peds_mgr = peds
	d.car = car
	d.aggressive = rng.randf() < 0.08
	d.process_mode = Node.PROCESS_MODE_INHERIT
	d.visible = true
	d.collision_layer = 0
	d.collision_mask = 0
	d.wish_dir = Vector3.ZERO
	d.wish_speed = 0.0
	d.aiming = false
	d.corpse_time = 25.0
	d.sit(car, car.get_seat_transform(0), float(Player.SEAT_SCALE.get(car.vehicle_id, 0.9)))
	d.anim.wheel = SEAT_WHEEL
	d.anim.seat_legs = SEAT_LEGS
	d.anim.seat_recline = SEAT_RECLINE
	d.anim_lod = 2
	if d.model != null and is_instance_valid(d.model):
		d.model.visible = in_view(car)
	_by_car[key] = d
	_active.append(d)
	if not car.tree_exiting.is_connected(_on_car_exiting):
		car.tree_exiting.connect(_on_car_exiting.bind(car))
	return d


func _take() -> Driver:
	while not _pool.is_empty():
		var pooled: Variant = _pool.pop_back()
		if is_instance_valid(pooled):
			return pooled as Driver
	var d := Driver.new()
	d.name = "Driver"
	d.configure(CharLook.random(rng))
	if peds == null:
		d.queue_free()
		return null
	peds.add_child(d)
	_made += 1
	return d


## The driver steps out into the street and stops being a driver.
func eject(d: Driver, car: Vehicle) -> bool:
	if d == null or not is_instance_valid(d):
		return false
	var key := -1
	if car != null and is_instance_valid(car):
		key = car.get_instance_id()
	if key >= 0 and _by_car.get(key) == d:
		_by_car.erase(key)
	_active.erase(d)
	var pos := d.global_position
	var yaw := d.facing
	if car != null and is_instance_valid(car):
		pos = car.get_exit_position()
		yaw = Util.yaw_from_dir(-car.global_basis.z)
	if not _has_model(d):
		_build(d)
	d.process_mode = Node.PROCESS_MODE_INHERIT
	d.visible = true
	d.stand_up(pos, yaw)
	d.anim_lod = 2
	if d.model != null and is_instance_valid(d.model):
		d.model.visible = true
	if d.weapon != null and is_instance_valid(d.weapon):
		d.weapon.visible = false
	d.car = null
	return true


## The car is gone (freed, or recycled by traffic): take the body out and park it in the pool.
func release(car: Vehicle) -> void:
	if car == null:
		return
	var key := car.get_instance_id()
	var d: Driver = _by_car.get(key)
	if d == null:
		return
	_by_car.erase(key)
	_active.erase(d)
	if not is_instance_valid(d):
		return
	_unseat(d)


## True when the body is a real model we can move around: it exists, is inside the tree and its
## parent is still alive. A model whose car was freed left the tree with the car and can no longer
## be re-parented (`reparent` refuses a node that is not inside the tree).
func _has_model(d: Driver) -> bool:
	if d.model == null or not is_instance_valid(d.model):
		return false
	if not d.model.is_inside_tree():
		return false
	var parent := d.model.get_parent()
	return parent != null and is_instance_valid(parent)


## Rebuild the body of a driver from its look (only the missing model is replaced: the character
## itself, its animation player and its weapon stay).
func _build(d: Driver) -> void:
	d.model = null
	var keep := d.look
	if keep == null:
		keep = CharLook.random(rng)
	d.configure(keep)


func _unseat(d: Driver) -> void:
	d.seated_in = null
	d.car = null
	if _has_model(d):
		if d.model.get_parent() != d:
			d.model.reparent(d)
		d.model.transform = Transform3D(Basis.IDENTITY, Vector3.ZERO)
		if d.look != null:
			d.model.scale = Vector3(d.look.build, d.look.height, d.look.build)
		d.model.visible = false
	else:
		# The car went away and took the body with it: drop the stale reference and let make()
		# build a fresh model when this driver is put behind a wheel again.
		d.model = null
	d.visible = false
	d.wish_dir = Vector3.ZERO
	d.wish_speed = 0.0
	d.aiming = false
	d.velocity = Vector3.ZERO
	d.collision_layer = 0
	d.collision_mask = 0
	d.process_mode = Node.PROCESS_MODE_DISABLED
	_pool.append(d)


func _on_car_exiting(car: Vehicle) -> void:
	if peds == null or not is_instance_valid(peds) or not peds.is_inside_tree():
		return
	release(car)


# ------------------------------------------------------------------ per frame

## Drops the bodies of cars that vanished and keeps the pool from growing without bound.
func tick() -> void:
	for i in range(_active.size() - 1, -1, -1):
		var d: Driver = _active[i]
		if not is_instance_valid(d):
			_active.remove_at(i)
			continue
		if d.car == null or not is_instance_valid(d.car):
			_active.remove_at(i)
			_unseat(d)
			continue
		if d.seated_in != null and not is_instance_valid(d.seated_in):
			_active.remove_at(i)
			_unseat(d)
	if not _by_car.is_empty():
		for key: int in _by_car.keys():
			var d2: Driver = _by_car[key]
			if not is_instance_valid(d2):
				_by_car.erase(key)
	while _pool.size() > POOL_MAX:
		var extra: Variant = _pool.pop_front()
		# a body that stepped out and was adopted is a pedestrian now: Peds frees it, not us
		if is_instance_valid(extra) and not (extra as Node).is_in_group("peds"):
			(extra as Node).queue_free()


## Hide the body of a driver whose car is far from the camera, show it again when it comes closer.
func update_view() -> void:
	var cam: Camera3D = Game.camera
	for d in _active:
		if not is_instance_valid(d):
			continue
		var drv: Driver = d
		var car := drv.car
		if car == null or not is_instance_valid(car):
			continue
		if drv.model == null or not is_instance_valid(drv.model):
			continue
		drv.model.visible = in_view(car)


func in_view(car: Vehicle) -> bool:
	var cam: Camera3D = Game.camera
	if cam == null or car == null or not is_instance_valid(car):
		return true
	return cam.global_position.distance_squared_to(car.global_position) < HIDE_DIST * HIDE_DIST
