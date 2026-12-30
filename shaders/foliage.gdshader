shader_type spatial;
render_mode cull_disabled, depth_prepass_alpha, diffuse_burley, specular_schlick_ggx, world_vertex_coords;
// Alpha-cut foliage (palm fronds, tree crowns, hedges) with wind sway.
// UV2 = (sway weight 0..1, random phase 0..1). COLOR = per-instance tint (MultiMesh).

#include "res://shaders/inc/night_light.gdshaderinc"
global uniform float nt_wind;     // 0 calm .. 1 storm

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float sway = 0.30;        // metres of travel at weight 1 in a strong wind
uniform float alpha_cut = 0.42;
uniform float use_instance_color = 1.0;
uniform float backlight = 0.55;

varying vec3 wpos;

void vertex() {
	wpos = VERTEX;
	float w = UV2.x;
	float ph = UV2.y * 6.2831;
	// slow gusts travel across the city, each leaf flutters around its own phase
	float gust = 0.55 + 0.45 * sin(TIME * 0.7 + VERTEX.x * 0.021 + VERTEX.z * 0.017);
	float t = TIME * (1.5 + 1.6 * nt_wind);
	float a = sin(t + ph) * 0.55 + sin(t * 2.37 + ph * 1.7 + VERTEX.x * 0.7) * 0.22 + sin(t * 0.31 + ph) * 0.4;
	float amp = sway * w * (0.30 + 1.1 * nt_wind) * gust;
	VERTEX.xz += vec2(0.86, 0.50) * (a * amp);
	VERTEX.y += sin(t * 3.1 + ph * 2.3) * amp * 0.10 - abs(a) * amp * 0.18;
}

void fragment() {
	vec4 c = texture(albedo_tex, UV);
	vec3 n = normalize(NORMAL);
	ALBEDO = c.rgb * mix(vec3(1.0), COLOR.rgb, use_instance_color);
	ALPHA = c.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	ALPHA_ANTIALIASING_EDGE = 0.3;
	ROUGHNESS = 0.72;
	SPECULAR = 0.25;
	// the street lamps are below the leaves: light them from underneath
	EMISSION = ALBEDO * street_light(wpos, vec3(0.0, -1.0, 0.0)) * 1.0;
}

void light() {
	float ndl = dot(NORMAL, LIGHT);
	float wrap = clamp((ndl + 0.45) / 1.45, 0.0, 1.0);
	float through = clamp(-ndl, 0.0, 1.0) * backlight;
	DIFFUSE_LIGHT += (wrap * wrap + through) * ATTENUATION * LIGHT_COLOR / PI * 3.0;
}
