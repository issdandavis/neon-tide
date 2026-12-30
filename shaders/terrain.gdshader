shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Terrain: sand / grass / rock splat with wet sand near the waterline.

uniform sampler2D sand_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D sand_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D grass_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D grass_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D rock_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D rock_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D shore_map : filter_linear, repeat_disable;
uniform vec4 map_rect = vec4(-1750.0, -1450.0, 0.0003448276, 0.0003571429);

#include "res://shaders/inc/night_light.gdshaderinc"

varying vec3 wpos;
varying vec3 wnrm;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	float sand_w = COLOR.r;
	float slope = 1.0 - wnrm.y;
	float rock_w = smoothstep(0.08, 0.24, slope);
	float grass_w = (1.0 - sand_w) * (1.0 - rock_w);
	sand_w *= (1.0 - rock_w);
	vec2 uv = wpos.xz;
	vec3 sand = mix(texture(sand_tex, uv * 0.23).rgb, texture(sand_tex, uv * 0.051).rgb, 0.4);
	vec3 grass = mix(texture(grass_tex, uv * 0.21).rgb, texture(grass_tex, uv * 0.043).rgb, 0.4);
	vec3 rock = mix(texture(rock_tex, uv * 0.13).rgb, texture(rock_tex, uv * 0.027).rgb, 0.4);
	float macro = texture(grass_tex, uv * 0.0047).g;
	grass *= 0.78 + 0.55 * macro;
	sand *= (0.92 + 0.2 * macro) * 0.72;
	ALBEDO = sand * sand_w + grass * grass_w + rock * rock_w;
	vec3 ns = (texture(sand_n, uv * 0.23).rgb * 2.0 - 1.0) * 0.55 + (texture(sand_n, uv * 0.057).rgb * 2.0 - 1.0) * 0.6;
	vec3 ng = (texture(grass_n, uv * 0.21).rgb * 2.0 - 1.0) * 0.6 + (texture(grass_n, uv * 0.047).rgb * 2.0 - 1.0) * 0.6;
	vec3 nr = texture(rock_n, uv * 0.13).rgb * 2.0 - 1.0;
	vec2 tilt = ns.xy * sand_w * 0.3 + ng.xy * grass_w * 0.7 + nr.xy * rock_w * 1.2;
	vec3 nw = normalize(wnrm + vec3(tilt.x, 0.0, tilt.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	ROUGHNESS = 0.93;
	SPECULAR = 0.25;
	// wet sand near the waterline (shore map B = terrain height)
	vec4 sm = texture(shore_map, (wpos.xz - map_rect.xy) * map_rect.zw);
	float swash = 1.5 * sin(TIME * 0.55 + wpos.x * 0.021 + wpos.z * 0.017);
	float band = mix(2.5, 11.0, sm.g);
	float wet = (1.0 - smoothstep(band * 0.2 + swash, band + swash, sm.r)) * clamp(sand_w + 0.4, 0.0, 1.0);
	ALBEDO *= mix(1.0, 0.58, wet);
	ROUGHNESS = mix(ROUGHNESS, 0.2, wet);
	SPECULAR = mix(SPECULAR, 0.6, wet);
	EMISSION = ALBEDO * street_light(wpos, wnrm) * 0.9;
}
