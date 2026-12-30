class_name Pickups
extends Node3D
## Pickups for NEON TIDE: fixed spots that respawn and temporary drops that hop out of
## a body. Every pickup is one plain Node3D built from primitives (no script per pickup,
## no lights); this manager runs a single loop for the spin/bob visuals, the distance
## culling, the lifetimes and the collection.
##
## Call setup(main) once, then add_spot() for the places in the city and drop() for what
## NPCs let go of. Collection is a plain distance test: no physics bodies are involved.

signal collected(kind: String, id: String, amount: int)

## Item states.
const ST_ACTIVE := 0        # collectable
const ST_GONE := 1          # spot waiting for its respawn timer (or gone for good)
const ST_VANISH := 2        # collected, playing the scale-up-and-vanish animation

const TAKE_RADIUS := 1.2    ## horizontal distance at which the player picks up
const TAKE_HEIGHT := 2.0    ## vertical tolerance
const VISIBLE_RANGE := 150.0    ## farther than this the pickup node is hidden
const SIM_RANGE := 250.0        ## farther than this spots are not spun or bobbed

const HOP_TIME := 0.5       ## seconds the drop spends in the air
const HOP_REACH := 1.5      ## metres the drop hops away from where it came from
const HOP_ARC := 0.55       ## extra height at the top of the hop
const VANISH_TIME := 0.3    ## scale-up-and-vanish animation
const BLINK_TIME := 5.0     ## a drop blinks for its last seconds

const HEAL_AMOUNT := 50.0
const ARMOR_AMOUNT := 100.0
const ARMOR_MAX := 100.0
const CASH_AMOUNT := 50     ## a cash spot without an explicit amount
const GLOW_SIZE := 1.4
const GLOW_ALPHA := 0.5
const WEAPON_MODEL_SIZE := 0.85  ## a weapon model is scaled to this longest side

## What each kind looks like: height above the node origin, bob amplitude, spin rate (rad/s)
## and glow colour.
const LOOK := {
	"cash": {"float": 0.55, "bob": 0.06, "spin": 1.0, "glow": Color(0.22, 1.0, 0.36)},
	"health": {"float": 0.55, "bob": 0.05, "spin": 1.0, "glow": Color(1.0, 0.18, 0.16)},
	"armor": {"float": 0.60, "bob": 0.05, "spin": 1.0, "glow": Color(0.24, 0.52, 1.0)},
	"ammo": {"float": 0.50, "bob": 0.05, "spin": 1.0, "glow": Color(1.0, 0.70, 0.18)},
	"weapon": {"float": 0.90, "bob": 0.08, "spin": 1.2, "glow": Color(0.26, 0.96, 1.0)},
}
const WEAPON_IDS: Array[String] = ["pistol", "smg", "rifle", "shotgun", "rpg"]

var _items: Array[Dictionary] = []
var _mats := {}
var _glow_mats := {}
var _main: Node
var _time := 0.0
var _blip_t := 0.0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.seed = 0x4E454F4E     # "NEON": drops always hop the same way


func _exit_tree() -> void:
	for it: Dictionary in _items:
		_remove_blip(it)


# ------------------------------------------------------------------------ public API

## Hand the manager the scene root (it only asks it for weapon models).
func setup(main: Node) -> void:
	_main = main
	for i in _items.size():
		var it: Dictionary = _items[i]
		if bool(it.get("placeholder", false)):
			_rebuild_visual(it)


## A fixed pickup that comes back `respawn` seconds after being taken (0 = never).
## Returns the pickup node, to be passed back to remove_spot().
func add_spot(kind: String, id: String, pos: Vector3, respawn := 90.0) -> Node3D:
	var it := _make_item(kind, id, pos, 0, false)
	it["respawn"] = maxf(respawn, 0.0)
	_add_blip(it)
	var node: Node3D = it["node"]
	return node


func remove_spot(node: Node3D) -> void:
	if node == null:
		return
	for i in range(_items.size() - 1, -1, -1):
		var it: Dictionary = _items[i]
		var n: Variant = it["node"]
		if n != node:
			continue
		_remove_blip(it)
		if is_instance_valid(node):
			node.queue_free()
		_items.remove_at(i)
		return


## A temporary pickup: it hops out of `pos`, settles on the ground and disappears after
## `lifetime` seconds. `amount` is the money or the ammo it carries (0 = the default).
func drop(kind: String, id: String, pos: Vector3, amount := 0, lifetime := 45.0) -> void:
	var it := _make_item(kind, id, pos, amount, true)
	it["life"] = maxf(lifetime, 0.0)
	it["from"] = pos
	it["to"] = _landing(pos)
	it["hop"] = 0.0


func clear_drops() -> void:
	for i in range(_items.size() - 1, -1, -1):
		var it: Dictionary = _items[i]
		if not bool(it["drop"]):
			continue
		var node: Node3D = it["node"]
		if is_instance_valid(node):
			node.queue_free()
		_items.remove_at(i)


## How many pickups are collectable right now (spots waiting for a respawn do not count).
func active_count() -> int:
	var n := 0
	for it: Dictionary in _items:
		if int(it["state"]) == ST_ACTIVE:
			n += 1
	return n


# ---------------------------------------------------------------------------- update

func _process(delta: float) -> void:
	update(delta)


## One manager tick. Public so a test can time a frame of manager work on its own.
func update(delta: float) -> void:
	if delta <= 0.0:
		return
	_time += delta
	var p: Node3D = Game.player
	if p != null and not is_instance_valid(p):
		p = null
	var ppos := Vector3.ZERO
	var on_foot := false
	if p != null:
		ppos = p.global_position
		on_foot = _is_on_foot(p)
	# a HUD created after the spots still gets its blips
	_blip_t -= delta
	var refresh_blips := _blip_t <= 0.0
	if refresh_blips:
		_blip_t = 1.5
	for i in range(_items.size() - 1, -1, -1):
		var it: Dictionary = _items[i]
		var node: Node3D = it["node"]
		if node == null or not is_instance_valid(node):
			_items.remove_at(i)
			continue
		var state := int(it["state"])
		if state == ST_VANISH:
			_tick_vanish(it, delta)
			if int(it["state"]) != ST_VANISH and bool(it["drop"]):
				_free_at(i)
			continue
		if state == ST_GONE:
			_tick_gone(it, delta)
			continue
		# --- active
		if bool(it["drop"]):
			if float(it["hop"]) < HOP_TIME:
				_tick_hop(it, delta)
			it["life"] = float(it["life"]) - delta
			if float(it["life"]) <= 0.0:
				_start_vanish(it)
				continue
		elif refresh_blips and String(it["blip"]) == "":
			_add_blip(it)
		var dist := 0.0
		if p != null:
			dist = ppos.distance_to(node.global_position)
		var shown := p == null or dist <= VISIBLE_RANGE
		if shown and bool(it["drop"]) and float(it["life"]) <= BLINK_TIME:
			var phase := fmod(_time * 4.0 + float(it["phase"]), 1.0)
			shown = phase < 0.62
		node.visible = shown
		if not shown:
			continue
		if p == null or dist <= SIM_RANGE:
			_animate(it)
		# --- collection
		if not on_foot:
			continue
		var dx := ppos.x - node.global_position.x
		var dz := ppos.z - node.global_position.z
		if dx * dx + dz * dz > TAKE_RADIUS * TAKE_RADIUS:
			continue
		if absf(ppos.y - node.global_position.y) > TAKE_HEIGHT:
			continue
		if not _take(it, p):
			continue
		Sfx.play("pickup", node.global_position, -3.0)
		collected.emit(String(it["kind"]), String(it["id"]), int(it["amount"]))
		_start_vanish(it)


## The player may only pick things up standing on their own feet.
func _is_on_foot(p: Node3D) -> bool:
	if p.has_method("is_alive") and not bool(p.call("is_alive")):
		return false
	if p.get("alive") != null and not bool(p.get("alive")):
		return false
	if p.get("current_vehicle") != null:
		return false
	if p.get("seated_in") != null:
		return false
	return true


## Spin and bob one pickup plus its slow glow pulse.
func _animate(it: Dictionary) -> void:
	var look: Dictionary = LOOK.get(String(it["kind"]), LOOK["cash"])
	var phase := float(it["phase"])
	var spin: Node3D = it["spin"]
	if spin != null and is_instance_valid(spin):
		spin.rotation.y = _time * float(look["spin"]) + phase
		spin.position.y = float(look["float"]) + sin(_time * 1.7 + phase) * float(look["bob"])
	var glow: Node3D = it["glow"]
	if glow != null and is_instance_valid(glow):
		var g := 1.0 + 0.10 * sin(_time * 1.1 + phase)
		glow.scale = Vector3(g, g, g)


# ------------------------------------------------------------------------- collection

## Apply one pickup. Returns false when it does not apply (full health, full armour).
func _take(it: Dictionary, p: Node3D) -> bool:
	var kind := String(it["kind"])
	match kind:
		"cash":
			var amount := int(it["amount"])
			if amount <= 0:
				amount = CASH_AMOUNT
				it["amount"] = amount
			Game.add_money(amount)
			if Game.hud != null:
				Game.hud.call("notify", "+$%d" % amount, "money")
			return true
		"health":
			var hp := float(p.get("health"))
			var hp_max := float(p.get("max_health"))
			if hp >= hp_max:
				return false
			it["amount"] = int(minf(HEAL_AMOUNT, hp_max - hp))
			p.set("health", minf(hp_max, hp + HEAL_AMOUNT))
			return true
		"armor":
			var armor := float(p.get("armor"))
			if armor >= ARMOR_MAX:
				return false
			it["amount"] = int(minf(ARMOR_AMOUNT, ARMOR_MAX - armor))
			p.set("armor", minf(ARMOR_MAX, armor + ARMOR_AMOUNT))
			return true
		"weapon", "ammo":
			var id := String(it["id"])
			if not WEAPON_IDS.has(id) or not p.has_method("give_weapon"):
				return false
			var ammo := 0
			if kind == "ammo":
				ammo = int(it["amount"])
			var is_new := bool(p.call("give_weapon", id, ammo))
			if not (Game.hud != null):
				return true
			if kind == "weapon" and is_new:
				Game.hud.call("notify", "Picked up the %s" % _weapon_name(id))
			else:
				Game.hud.call("notify", "+ ammo")
			return true
	return false


func _weapon_name(id: String) -> String:
	if Weapon.DEFS.has(id):
		var def: Dictionary = Weapon.DEFS[id]
		return String(def.get("display_name", id.capitalize()))
	return id.capitalize()


# ---------------------------------------------------------------------- lifetimes

func _tick_hop(it: Dictionary, delta: float) -> void:
	var t := float(it["hop"]) + delta
	it["hop"] = t
	var node: Node3D = it["node"]
	var a: Vector3 = it["from"]
	var b: Vector3 = it["to"]
	if t >= HOP_TIME:
		it["hop"] = HOP_TIME
		node.global_position = b
		return
	var k := t / HOP_TIME
	var pos := a.lerp(b, k)
	pos.y += HOP_ARC * sin(PI * k)
	node.global_position = pos


func _start_vanish(it: Dictionary) -> void:
	it["state"] = ST_VANISH
	it["vanish"] = 0.0
	var node: Node3D = it["node"]
	if is_instance_valid(node):
		node.visible = true
	if not bool(it["drop"]):
		_remove_blip(it)


func _tick_vanish(it: Dictionary, delta: float) -> void:
	var t := float(it["vanish"]) + delta
	it["vanish"] = t
	var k := clampf(t / VANISH_TIME, 0.0, 1.0)
	var s := 1.0
	if k < 0.4:
		s = lerpf(1.0, 1.75, k / 0.4)
	else:
		s = lerpf(1.75, 0.0, (k - 0.4) / 0.6)
	var node: Node3D = it["node"]
	if is_instance_valid(node):
		node.visible = true
		node.scale = Vector3.ONE * maxf(s, 0.001)
	if k < 1.0:
		return
	it["vanish"] = 0.0
	it["state"] = ST_GONE
	it["timer"] = float(it["respawn"])
	if is_instance_valid(node):
		node.scale = Vector3.ONE
		node.visible = false


func _tick_gone(it: Dictionary, delta: float) -> void:
	var respawn := float(it["respawn"])
	if respawn <= 0.0:
		return
	var t := float(it["timer"]) - delta
	it["timer"] = t
	if t > 0.0:
		return
	var node: Node3D = it["node"]
	it["state"] = ST_ACTIVE
	node.scale = Vector3.ONE
	node.visible = true
	_add_blip(it)


func _free_at(i: int) -> void:
	var it: Dictionary = _items[i]
	var node: Node3D = it["node"]
	if is_instance_valid(node):
		node.queue_free()
	_remove_blip(it)
	_items.remove_at(i)


# ------------------------------------------------------------------------ building

func _make_item(kind: String, id: String, pos: Vector3, amount: int, is_drop: bool) -> Dictionary:
	var k := kind
	if not LOOK.has(k):
		k = "cash"
	var node := Node3D.new()
	var prefix := "Drop"
	if not is_drop:
		prefix = "Spot"
	node.name = prefix + k.capitalize()
	add_child(node)
	node.global_position = pos
	var it := {
		"kind": k, "id": id, "amount": amount, "drop": is_drop, "node": node,
		"spin": null, "glow": null, "placeholder": false, "blip": "",
		"state": ST_ACTIVE, "timer": 0.0, "respawn": 0.0, "life": 0.0, "vanish": 0.0,
		"hop": HOP_TIME, "from": pos, "to": pos,
		"phase": _rng.randf() * TAU,
	}
	_build_visual(it)
	_items.append(it)
	return it


func _rebuild_visual(it: Dictionary) -> void:
	var spin: Node3D = it["spin"]
	if spin != null and is_instance_valid(spin):
		spin.queue_free()
	_build_visual(it)


func _build_visual(it: Dictionary) -> void:
	var root: Node3D = it["node"]
	var kind := String(it["kind"])
	var look: Dictionary = LOOK.get(kind, LOOK["cash"])
	var spin := Node3D.new()
	spin.name = "Spin"
	spin.position = Vector3(0.0, float(look["float"]), 0.0)
	root.add_child(spin)
	it["spin"] = spin
	it["placeholder"] = false
	var glow_mat: Color = look["glow"]
	var glow := MeshInstance3D.new()
	glow.name = "Glow"
	var quad := QuadMesh.new()
	quad.size = Vector2(GLOW_SIZE, GLOW_SIZE)
	glow.mesh = quad
	glow.material_override = _glow_mat(glow_mat)
	glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	spin.add_child(glow)
	it["glow"] = glow
	match kind:
		"weapon":
			_build_weapon(it, spin, String(it["id"]))
		"health":
			_build_health(spin)
		"armor":
			_build_armor(spin)
		"ammo":
			_build_ammo(spin)
		_:
			_build_cash(spin)


func _build_weapon(it: Dictionary, spin: Node3D, id: String) -> void:
	var model: Node3D = null
	var provider: Node = _main
	if provider == null or not is_instance_valid(provider):
		provider = Game.main
	if provider != null and is_instance_valid(provider) and provider.has_method("make_weapon_model"):
		var res: Variant = provider.call("make_weapon_model", id)
		if res is Node3D:
			model = res as Node3D
	if model != null:
		var parent := model.get_parent()
		if parent != null:
			parent.remove_child(model)
		_attach_model(spin, model)
		return
	it["placeholder"] = true
	_box(spin, Vector3(0.6, 0.12, 0.08), Vector3.ZERO, _mat(Color(0.14, 0.14, 0.18)))


func _build_health(spin: Node3D) -> void:
	var white := _mat(Color(0.95, 0.96, 0.97))
	var red := _mat(Color(0.90, 0.12, 0.12))
	_box(spin, Vector3(0.42, 0.28, 0.16), Vector3.ZERO, white)
	for side in [1.0, -1.0]:
		var z: float = 0.084 * side
		_box(spin, Vector3(0.26, 0.08, 0.012), Vector3(0.0, 0.0, z), red)
		_box(spin, Vector3(0.08, 0.26, 0.012), Vector3(0.0, 0.0, z), red)


func _build_armor(spin: Node3D) -> void:
	var blue := _mat(Color(0.16, 0.30, 0.72))
	var dark := _mat(Color(0.08, 0.15, 0.42))
	var light := _mat(Color(0.38, 0.58, 0.98))
	_box(spin, Vector3(0.34, 0.42, 0.20), Vector3.ZERO, blue)
	_box(spin, Vector3(0.09, 0.12, 0.21), Vector3(-0.11, 0.24, 0.0), dark)
	_box(spin, Vector3(0.09, 0.12, 0.21), Vector3(0.11, 0.24, 0.0), dark)
	_box(spin, Vector3(0.36, 0.09, 0.22), Vector3(0.0, -0.21, 0.0), dark)
	_box(spin, Vector3(0.16, 0.11, 0.21), Vector3(0.0, 0.07, 0.0), light)


func _build_cash(spin: Node3D) -> void:
	var green := _mat(Color(0.10, 0.52, 0.20))
	var band := _mat(Color(0.48, 0.94, 0.52))
	_box(spin, Vector3(0.32, 0.08, 0.16), Vector3.ZERO, green)
	_box(spin, Vector3(0.05, 0.10, 0.17), Vector3(0.03, 0.0, 0.0), band)


func _build_ammo(spin: Node3D) -> void:
	var olive := _mat(Color(0.28, 0.31, 0.13))
	var yellow := _mat(Color(0.95, 0.80, 0.15))
	_box(spin, Vector3(0.26, 0.14, 0.16), Vector3.ZERO, olive)
	_box(spin, Vector3(0.27, 0.03, 0.165), Vector3(0.0, 0.035, 0.0), yellow)


func _box(parent: Node3D, size: Vector3, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


## Put a lead-agent model on the spin node, centred and scaled to read from the street.
func _attach_model(spin: Node3D, model: Node3D) -> void:
	var holder := Node3D.new()
	holder.name = "Model"
	spin.add_child(holder)
	holder.add_child(model)
	model.transform = Transform3D.IDENTITY
	var box := _model_bounds(model)
	var longest := maxf(box.size.x, maxf(box.size.y, box.size.z))
	if longest <= 0.001:
		return
	holder.scale = Vector3.ONE * (WEAPON_MODEL_SIZE / longest)
	model.position = -box.get_center()


## Bounds of every mesh under `root`, in the space of `root` itself.
func _model_bounds(root: Node3D) -> AABB:
	var out := AABB()
	var first := true
	var stack: Array = [[root, Transform3D.IDENTITY]]
	while not stack.is_empty():
		var pair: Array = stack.pop_back()
		var n := pair[0] as Node
		var xf: Transform3D = pair[1]
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			if mi.mesh != null:
				var b: AABB = xf * mi.get_aabb()
				if first:
					out = b
					first = false
				else:
					out = out.merge(b)
		for c in n.get_children():
			var c3 := c as Node3D
			var child_xf := xf
			if c3 != null:
				child_xf = xf * c3.transform
			stack.append([c, child_xf])
	return out


# -------------------------------------------------------------------------- ground

## Where a drop lands: a free spot within HOP_REACH of `from`, on the world collider.
func _landing(from: Vector3) -> Vector3:
	if not is_inside_tree():
		return from
	var space := get_world_3d().direct_space_state
	if space == null:
		return from
	for attempt in 6:
		var a := _rng.randf() * TAU
		var r := 0.55 + _rng.randf() * (HOP_REACH - 0.55)
		var x := from.x + cos(a) * r
		var z := from.z + sin(a) * r
		var y := _ground_y(space, Vector3(x, from.y + 1.2, z))
		if is_nan(y) or absf(y - from.y) > 2.5:
			continue
		return Vector3(x, y, z)
	var direct := _ground_y(space, from + Vector3(0.0, 1.2, 0.0))
	if not is_nan(direct):
		return Vector3(from.x, direct, from.z)
	return from


func _ground_y(space: PhysicsDirectSpaceState3D, p: Vector3) -> float:
	var q := PhysicsRayQueryParameters3D.create(Vector3(p.x, p.y, p.z), Vector3(p.x, p.y - 8.0, p.z),
			Game.LAYER_WORLD)
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return NAN
	var pos: Vector3 = hit["position"]
	return pos.y


# ---------------------------------------------------------------------------- look

func _mat(c: Color) -> StandardMaterial3D:
	var key := "%.3f_%.3f_%.3f" % [c.r, c.g, c.b]
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.metallic = 0.0
	m.roughness = 0.55
	m.emission_enabled = true
	m.emission = c * 0.45
	m.emission_energy_multiplier = 1.0
	_mats[key] = m
	return m


func _glow_mat(c: Color) -> StandardMaterial3D:
	var key := "g%.3f_%.3f_%.3f" % [c.r, c.g, c.b]
	if _glow_mats.has(key):
		return _glow_mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_texture = Tex.get_tex("glow")
	m.albedo_color = Color(c.r, c.g, c.b, GLOW_ALPHA)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.billboard_keep_scale = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_receive_shadows = true
	_glow_mats[key] = m
	return m


# ---------------------------------------------------------------------------- blips

func _add_blip(it: Dictionary) -> void:
	if not is_instance_valid(Game.hud) or Game.hud == null:
		return
	var kind := String(it["kind"])
	var blip_kind := "pickup"
	if kind == "health" or kind == "armor":
		blip_kind = "shop"
	var node: Node3D = it["node"]
	Game.hud.call("add_blip", node, blip_kind)
	it["blip"] = blip_kind


func _remove_blip(it: Dictionary) -> void:
	if String(it["blip"]) == "":
		return
	it["blip"] = ""
	if Game.hud == null or not is_instance_valid(Game.hud):
		return
	var node: Node3D = it["node"]
	if node != null and is_instance_valid(node):
		Game.hud.call("remove_blip", node)
