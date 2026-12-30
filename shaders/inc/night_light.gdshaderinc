// Baked street lighting: a top-down map of lamp pools that the static world samples at night.
// The map is baked at start-up from the placed lamps (scripts/world/night_lights.gd).

#ifndef NT_NIGHT_DECLARED
#define NT_NIGHT_DECLARED
global uniform float nt_night;
#endif
global uniform sampler2D nt_lightmap : filter_linear, repeat_disable;
global uniform vec4 nt_light_rect;   // xy = world xz of the map's top-left corner, zw = 1 / size in metres

// Light reaching a surface point from the street lamps (already multiplied by nt_night).
vec3 street_light(vec3 wpos, vec3 wnrm) {
	vec2 uv = (wpos.xz - nt_light_rect.xy) * nt_light_rect.zw;
	vec3 l = texture(nt_lightmap, uv).rgb;
	float h = max(wpos.y - 2.0, 0.0);
	float fall = exp(-h * 0.10);                          // lamps hang 9 m up: the pool fades with height
	float facing = 0.40 + 0.60 * clamp(wnrm.y * 0.6 + 0.5, 0.0, 1.0);
	return l * (fall * facing * nt_night);
}
