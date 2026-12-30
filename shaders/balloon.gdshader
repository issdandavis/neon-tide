shader_type spatial;
render_mode cull_disabled;

// Hot-air balloon. UV.x: 0/1/2 envelope gores (col_a, col_b, col_c), 3 flame, 4 wicker, 5 dark,
// 6 steel. UV.y on the envelope is the height (0 mouth .. 1 crown).

uniform vec3 col_a : source_color = vec3(0.86, 0.13, 0.10);
uniform vec3 col_b : source_color = vec3(0.97, 0.82, 0.20);
uniform vec3 col_c : source_color = vec3(0.95, 0.95, 0.92);
uniform vec3 col_flame : source_color = vec3(1.0, 0.62, 0.22);
uniform float burn = 0.0;    // burner, 0 off .. 1 firing
uniform float night = 0.0;   // 0 day .. 1 night
uniform float band = 0.0;    // height of a contrasting band around the envelope (0 = none)

void fragment() {
	float k = UV.x;
	float h = UV.y;
	vec3 c = col_a;
	c = mix(c, col_b, step(0.5, k));
	c = mix(c, col_c, step(1.5, k));
	float env = 1.0 - step(2.5, k);
	c = mix(c, col_c, env * step(band, h) * step(h, band + 0.07) * step(0.001, band));
	c = mix(c, vec3(0.42, 0.28, 0.14), step(3.5, k));
	c = mix(c, vec3(0.05, 0.05, 0.06), step(4.5, k));
	c = mix(c, vec3(0.60, 0.62, 0.65), step(5.5, k));
	float flame = step(2.5, k) * (1.0 - step(3.5, k));
	// the envelope is matte cloth: little highlight, and colours pushed away from grey so they
	// stay vivid under the tonemapper and the haze
	vec3 cloth = mix(vec3(dot(c, vec3(0.299, 0.587, 0.114))), c, 1.35);
	c = clamp(cloth * 0.82, 0.0, 1.0);
	ALBEDO = mix(c, col_flame, flame);
	ROUGHNESS = mix(0.85, 0.9, step(3.5, k));
	SPECULAR = 0.15;
	METALLIC = step(5.5, k) * 0.8;
	// at night the burner lights the envelope from inside, brightest near the mouth
	vec3 em = c * env * night * (0.04 + burn * (1.25 - 0.85 * h));
	em += col_flame * flame * (0.25 + 4.0 * burn) * mix(1.0, 2.5, night);
	EMISSION = em;
}
