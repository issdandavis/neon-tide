class_name Water
extends MeshInstance3D
## Ocean / bay surface. Opaque PBR water so it receives SSR and sky reflections.

func build(city_layout: CityLayout) -> void:
	var pm := PlaneMesh.new()
	pm.size = Vector2(14000.0, 14000.0)
	mesh = pm
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/water.gdshader")
	mat.set_shader_parameter("normal_a", Tex.get_tex("water_n1", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("normal_b", Tex.get_tex("water_n2", Color(0.5, 0.5, 1.0)))
	mat.set_shader_parameter("foam_tex", Tex.get_tex("foam", Color(0.0, 0.0, 0.0)))
	mat.set_shader_parameter("caustics_tex", Tex.get_tex("caustics", Color(0.25, 0.25, 0.25)))
	mat.set_shader_parameter("shore_map", city_layout.shore_map)
	mat.set_shader_parameter("map_rect", city_layout.map_rect)
	material_override = mat
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	position = Vector3(-300.0, 0.0, -50.0)
