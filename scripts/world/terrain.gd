class_name Terrain
extends MeshInstance3D
## Height-field terrain mesh + collision for the whole map.

const CELL := 8.0
const DEEP_Y := -7.0            ## cells this deep at all four corners are left out of the mesh
const FLOOR_Y := -7.5           ## the flat sea floor that takes their place
const BLOCK := 8                ## cells per sea-floor block
const BORDER_BLOCKS := 32      ## blocks of sea floor beyond the map edge (32 x 64 m)

var layout: CityLayout


func build(city_layout: CityLayout) -> void:
	layout = city_layout
	var nx := int((CityLayout.X1 - CityLayout.X0) / CELL)
	var nz := int((CityLayout.Z1 - CityLayout.Z0) / CELL)
	var w := nx + 1
	var heights := PackedFloat32Array()
	heights.resize(w * (nz + 1))
	var sand := PackedFloat32Array()
	sand.resize(w * (nz + 1))
	for iz in nz + 1:
		var z := CityLayout.Z0 + iz * CELL
		for ix in w:
			var x := CityLayout.X0 + ix * CELL
			heights[iz * w + ix] = layout.height_at(x, z)
			var s := layout.land_sdf(x, z)
			sand[iz * w + ix] = maxf(Util.sstep(26.0, 10.0, s), layout.beach_factor(x, z) * Util.sstep(110.0, 80.0, s))
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var cols := PackedColorArray()
	var indices := PackedInt32Array()
	var bw := int(ceil(nx / float(BLOCK)))
	var bh := int(ceil(nz / float(BLOCK)))
	var floor_blocks := PackedByteArray()
	floor_blocks.resize(bw * bh)
	verts.resize(w * (nz + 1))
	normals.resize(w * (nz + 1))
	cols.resize(w * (nz + 1))
	for iz in nz + 1:
		for ix in w:
			var k := iz * w + ix
			var hl := heights[iz * w + maxi(ix - 1, 0)]
			var hr := heights[iz * w + mini(ix + 1, nx)]
			var hu := heights[maxi(iz - 1, 0) * w + ix]
			var hd := heights[mini(iz + 1, nz) * w + ix]
			verts[k] = Vector3(CityLayout.X0 + ix * CELL, heights[k], CityLayout.Z0 + iz * CELL)
			normals[k] = Vector3(hl - hr, 2.0 * CELL, hu - hd).normalized()
			cols[k] = Color(sand[k], 0.0, 0.0, 1.0)
	for iz in nz:
		for ix in nx:
			var a := iz * w + ix
			var b := a + 1
			var c := a + w
			var d := c + 1
			if heights[a] < DEEP_Y and heights[b] < DEEP_Y and heights[c] < DEEP_Y and heights[d] < DEEP_Y:
				# deep sea: no terrain in this cell, but its 64 m block gets a flat sea floor
				floor_blocks[int(iz / float(BLOCK)) * bw + int(ix / float(BLOCK))] = 1
				continue
			indices.append_array(PackedInt32Array([a, b, c, b, d, c]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = indices
	var arr_mesh := ArrayMesh.new()
	arr_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh = arr_mesh
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/terrain.gdshader")
	mat.set_shader_parameter("sand_tex", Tex.get_tex("sand", Color(0.67, 0.51, 0.30)))
	mat.set_shader_parameter("sand_n", Tex.get_tex("sand_n", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("grass_tex", Tex.get_tex("grass", Color(0.07, 0.16, 0.03)))
	mat.set_shader_parameter("grass_n", Tex.get_tex("grass_n", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("rock_tex", Tex.get_tex("rock", Color(0.3, 0.27, 0.24)))
	mat.set_shader_parameter("rock_n", Tex.get_tex("rock_n", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("shore_map", layout.shore_map)
	mat.set_shader_parameter("map_rect", layout.map_rect)
	material_override = mat
	# collision
	var body := StaticBody3D.new()
	body.name = "TerrainBody"
	body.collision_layer = Game.LAYER_WORLD
	body.collision_mask = 0
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(_triangle_faces(verts, indices))
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	add_child(body)
	# the sea floor under the open sea, where the terrain has no triangles: a flat quad for every
	# block with such a cell, and for every block beyond the map edge. It lies at the depth the
	# terrain ends at, so it never rises above it, and nothing that sinks into the open sea (a car,
	# the player) can fall out of the world.
	var floor_faces := PackedVector3Array()
	var fs := BLOCK * CELL
	for bz in range(-BORDER_BLOCKS, bh + BORDER_BLOCKS):
		for bx in range(-BORDER_BLOCKS, bw + BORDER_BLOCKS):
			# a block outside the map is open sea; inside, only the blocks with a missing cell get one
			if bx >= 0 and bx < bw and bz >= 0 and bz < bh and floor_blocks[bz * bw + bx] == 0:
				continue
			var fx := CityLayout.X0 + bx * fs
			var fz := CityLayout.Z0 + bz * fs
			floor_faces.append_array(PackedVector3Array([
				Vector3(fx, FLOOR_Y, fz), Vector3(fx + fs, FLOOR_Y, fz), Vector3(fx, FLOOR_Y, fz + fs),
				Vector3(fx + fs, FLOOR_Y, fz), Vector3(fx + fs, FLOOR_Y, fz + fs), Vector3(fx, FLOOR_Y, fz + fs)]))
	if not floor_faces.is_empty():
		var floor_body := StaticBody3D.new()
		floor_body.name = "SeaFloor"
		floor_body.collision_layer = Game.LAYER_WORLD
		floor_body.collision_mask = 0
		var floor_shape := ConcavePolygonShape3D.new()
		floor_shape.set_faces(floor_faces)
		var floor_cs := CollisionShape3D.new()
		floor_cs.shape = floor_shape
		floor_body.add_child(floor_cs)
		add_child(floor_body)


func _triangle_faces(verts: PackedVector3Array, indices: PackedInt32Array) -> PackedVector3Array:
	var faces := PackedVector3Array()
	faces.resize(indices.size())
	for i in indices.size():
		faces[i] = verts[indices[i]]
	return faces
