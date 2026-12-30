extends Node3D
## Headless inspection of the imported character model and a first run of the animator.
##   timeout 120 godot --headless --path . res://tests/char_inspect.tscn --quit-after 3000

const CharacterScript := preload("res://scripts/characters/character.gd")
const Look := preload("res://scripts/characters/char_look.gd")
const WeaponScript := preload("res://scripts/weapons/weapon.gd")


func _ready() -> void:
	var scene: PackedScene = load("res://assets/models/characters/human_m.glb")
	var root := scene.instantiate()
	add_child(root)
	_dump(root, 0)
	var skels := root.find_children("*", "Skeleton3D", true, false)
	print("INSPECT skeletons=", skels.size())
	if not skels.is_empty():
		var sk: Skeleton3D = skels[0]
		print("INSPECT skel path=", root.get_path_to(sk), " bones=", sk.get_bone_count())
		for i in sk.get_bone_count():
			var g := sk.get_bone_global_rest(i)
			print("BONE %2d %-12s parent=%2d pos=%s x=%s y=%s z=%s" % [i, sk.get_bone_name(i), sk.get_bone_parent(i),
				_v(g.origin), _v(g.basis.x.normalized()), _v(g.basis.y.normalized()), _v(g.basis.z.normalized())])

	var floor_body := StaticBody3D.new()
	floor_body.collision_layer = Game.LAYER_WORLD
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = Vector3(400.0, 1.0, 400.0)
	cs.shape = sh
	cs.position = Vector3(0.0, -0.5, 0.0)
	floor_body.add_child(cs)
	add_child(floor_body)

	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var c: CharacterScript = CharacterScript.new()
	c.configure(Look.random(rng))
	add_child(c)
	c.teleport(Vector3(0.0, 0.3, 0.0), 0.0)
	for i in 40:
		await get_tree().physics_frame
	print("INSPECT char pos=", c.global_position, " grounded=", c.grounded, " skel=", c.skel)
	await get_tree().create_timer(0.6).timeout
	var a := c.anim
	print("INSPECT idle head=", a.get_bone_global(4), " hand_r=", a.get_bone_global(8), " foot_l=", a.get_bone_global(18))
	print("INSPECT bases char=", c.global_transform.basis, " model=", c.model.global_transform.basis, " skel=", c.skel.global_transform.basis)
	var bad := 0
	for i in 19:
		var gp := c.skel.get_bone_global_pose(c.skel.find_bone(a.NAMES[i])).origin
		var ap := a.get_bone_position(i)
		if gp.distance_to(ap) > 0.01:
			bad += 1
			print("MISMATCH ", a.NAMES[i], " skel=", gp, " anim=", ap)
	print("INSPECT pose mismatches=", bad)
	for i in 19:
		var b := c.skel.find_bone(a.NAMES[i])
		var gq := c.skel.get_bone_global_pose(b).basis.orthonormalized().get_rotation_quaternion()
		var eq: Quaternion = a._d[i] * a._mq[i]
		var diff := rad_to_deg(gq.angle_to(eq))
		var lq := c.skel.get_bone_pose_rotation(b)
		var want: Quaternion = a._mqi[a.PARENT[i]] * a._q[i] * a._mq[i] if a.PARENT[i] >= 0 else a._mqi[i] * a._q[i] * a._mq[i]
		print("POSE %-11s err=%6.1f deg  q=%s  local=%s  want=%s" % [a.NAMES[i], diff, str(a._q[i].get_euler()), str(lq.get_euler()), str(want.get_euler())])

	var w := WeaponScript.create("rifle")
	var wm: Node3D = load("res://assets/models/weapons/rifle.glb").instantiate()
	w.set_model(wm)
	c.set_weapon(w)
	c.aiming = true
	c.aim_dir = Vector3(0.0, 0.0, -1.0)
	await get_tree().create_timer(0.8).timeout
	print("INSPECT aim hand_r=", a.get_bone_global(8), " hand_l=", a.get_bone_global(12), " muzzle=", w.get_muzzle_position())
	print("INSPECT done")
	get_tree().quit()


func _dump(node: Node, depth: int) -> void:
	var line := "NODE %s%s [%s]" % ["  ".repeat(depth), node.name, node.get_class()]
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		var mats: Array[String] = []
		for s in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(s)
			mats.append(String(m.resource_name) if m != null else "<null>")
		line += " surf=%s skin=%s aabb=%s" % [str(mats), str(mi.skin), str(mi.get_aabb())]
	if node is Node3D:
		line += " pos=%s" % _v((node as Node3D).position)
	print(line)
	for ch in node.get_children():
		_dump(ch, depth + 1)


func _v(v: Vector3) -> String:
	return "(%.3f, %.3f, %.3f)" % [v.x, v.y, v.z]
