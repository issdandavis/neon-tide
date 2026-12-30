shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Still water for fountains and pools: a clear turquoise with drifting ripples.

#include "res://shaders/inc/night_light.gdshaderinc"
global uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;

uniform vec3 deep_color : source_color = vec3(0.05, 0.36, 0.46);
uniform vec3 light_color : source_color = vec3(0.30, 0.78, 0.84);

varying vec3 wpos;
varying vec3 wnrm;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec2 uv = wpos.xz * 0.9;
	float n1 = texture(noise_tex, uv * 0.35 + vec2(TIME * 0.045, TIME * 0.03)).r;
	float n2 = texture(noise_tex, uv * 0.9 - vec2(TIME * 0.06, -TIME * 0.04)).g;
	float n = n1 * 0.6 + n2 * 0.4;
	vec3 alb = mix(deep_color, light_color, smoothstep(0.35, 0.75, n));
	ALBEDO = alb;
	ALPHA = 0.86;
	ROUGHNESS = 0.06;
	SPECULAR = 0.7;
	vec3 nw = normalize(wnrm + vec3(n1 - 0.5, 0.0, n2 - 0.5) * 0.5);
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	EMISSION = alb * street_light(wpos, wnrm) * 1.2 + alb * vec3(0.10, 0.42, 0.50) * nt_night * 0.8;
}
