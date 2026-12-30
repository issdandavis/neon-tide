shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
// Opaque PBR water: depth-tinted colour, shoreline foam, caustics, SSR + sky reflections.
// shore_map: R = signed distance to the coast (m, + on land), G = beach factor, A = water depth (m).

uniform sampler2D normal_a : repeat_enable, filter_linear_mipmap;
uniform sampler2D normal_b : repeat_enable, filter_linear_mipmap;
uniform sampler2D foam_tex : repeat_enable, filter_linear_mipmap;
uniform sampler2D caustics_tex : repeat_enable, filter_linear_mipmap;
uniform sampler2D shore_map : filter_linear, repeat_disable;
uniform vec4 map_rect = vec4(-1750.0, -1450.0, 0.0003448276, 0.0003571429);
uniform vec3 shallow_color : source_color = vec3(0.08, 0.62, 0.60);
uniform vec3 deep_color : source_color = vec3(0.012, 0.085, 0.19);
uniform vec3 sand_color : source_color = vec3(0.62, 0.56, 0.40);
uniform float normal_strength = 1.0;
uniform float wave_speed = 1.0;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world_pos.xz;
	float t = TIME * wave_speed;
	// rotated layers hide the tiling
	vec2 pr = vec2(p.x * 0.8192 - p.y * 0.5736, p.x * 0.5736 + p.y * 0.8192);
	vec2 pr2 = vec2(p.x * 0.3420 - p.y * 0.9397, p.x * 0.9397 + p.y * 0.3420);
	vec3 n1 = texture(normal_a, pr * 0.027 + vec2(0.011, 0.007) * t).rgb * 2.0 - 1.0;
	vec3 n2 = texture(normal_b, pr2 * 0.071 + vec2(-0.017, 0.013) * t).rgb * 2.0 - 1.0;
	vec3 n3 = texture(normal_a, p * 0.0061 + vec2(0.004, -0.003) * t).rgb * 2.0 - 1.0;
	vec3 n4 = texture(normal_b, pr * 0.19 + vec2(0.03, 0.02) * t).rgb * 2.0 - 1.0;
	float far = smoothstep(120.0, 1500.0, length(VERTEX));
	vec2 slope = n1.xy * 0.85 + n3.xy * 0.6 + (n2.xy * 0.65 + n4.xy * 0.35) * (1.0 - far);
	slope *= normal_strength * mix(1.0, 0.3, far);

	vec4 sm = texture(shore_map, (p - map_rect.xy) * map_rect.zw);
	float shore = -sm.r;            // metres from the waterline, sea side positive
	float beach = sm.g;
	float depth = sm.a;

	// calmer water in the shallows
	slope *= mix(0.35, 1.0, smoothstep(0.0, 4.0, depth));
	vec3 n_world = normalize(vec3(slope.x, 1.0, slope.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);

	// water body colour
	float absorb = 1.0 - exp(-depth * 0.32);
	vec3 body = mix(shallow_color, deep_color, absorb);
	float floor_vis = exp(-depth * 1.9);
	float ca = texture(caustics_tex, p * 0.11 + slope * 0.15 + vec2(t * 0.01, t * 0.013)).r;
	vec3 floor_col = sand_color * (0.75 + ca * 0.9);
	body = mix(body, floor_col, floor_vis * 0.85);

	// foam: lacy caustic-like streaks plus fine bubbles
	float lace = texture(caustics_tex, p * 0.055 + vec2(t * 0.006, t * 0.004)).r;
	float bub = texture(foam_tex, p * 0.31 + vec2(t * 0.01, -t * 0.008)).r;
	float swash = sin(t * 0.55 + p.x * 0.021 + p.y * 0.017);
	float band = mix(1.3, 13.0, beach);
	float edge = 1.0 - smoothstep(0.0, band, shore + swash * band * 0.35);
	float foam = smoothstep(0.95 - edge * 0.9, 1.25 - edge * 0.9, lace * 0.8 + bub * 0.35 + edge * 0.45) * mix(0.4, 1.0, beach);
	float lines = sin(shore * 0.42 + t * 1.1 + lace * 3.0) * 0.5 + 0.5;
	float line_foam = pow(lines, 6.0) * (1.0 - smoothstep(0.0, 55.0, shore)) * beach * smoothstep(0.3, 0.7, bub + lace * 0.5);
	foam = clamp(foam + line_foam * 0.7, 0.0, 1.0);

	ALBEDO = mix(body, vec3(0.9), foam);
	ROUGHNESS = mix(0.035, 0.6, foam);
	METALLIC = 0.0;
	SPECULAR = 0.7;
}
