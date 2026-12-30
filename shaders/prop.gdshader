shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Generic prop material: a flat colour or a texture, an optional per-instance tint (COLOR,
// from a MultiMesh), and the baked street lighting at night.

#include "res://shaders/inc/night_light.gdshaderinc"

uniform vec3 albedo_color : source_color = vec3(1.0);
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float use_tex = 0.0;
uniform float roughness = 0.6;
uniform float metallic = 0.0;
uniform float use_instance_color = 0.0;
uniform vec3 emission_color : source_color = vec3(0.0);
uniform float emission_night = 0.0;

varying vec3 wpos;
varying vec3 wnrm;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec3 alb = albedo_color;
	if (use_tex > 0.5) {
		alb *= texture(albedo_tex, UV).rgb;
	}
	alb *= mix(vec3(1.0), COLOR.rgb, use_instance_color);
	ALBEDO = alb;
	ROUGHNESS = roughness;
	METALLIC = metallic;
	EMISSION = alb * street_light(wpos, wnrm) * 1.0 + emission_color * (emission_night * nt_night);
}
