shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// LED tubes of the Ferris wheel.  UV.x = angle around the wheel (0..1), UV.y = radius (0 hub ..
// 1 rim).  Four light shows fade into each other.

global uniform float nt_night;

uniform float day_energy = 0.45;
uniform float night_energy = 3.8;
uniform float show_seconds = 14.0;

vec3 hue(float h) {
	return clamp(abs(fract(h + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

vec3 show(float i, float a, float r, float t) {
	if (i < 0.5) {
		// rainbow sweep with rings running outward
		return hue(a * 2.0 - t * 0.12) * (0.45 + 0.55 * pow(0.5 + 0.5 * sin(r * 22.0 - t * 4.0), 2.0));
	}
	if (i < 1.5) {
		// pink and cyan spokes chased around the wheel
		vec3 c = mix(vec3(1.0, 0.16, 0.50), vec3(0.10, 0.85, 1.0), step(0.5, fract(a * 8.0 + 0.25)));
		return c * (0.25 + 0.75 * pow(0.5 + 0.5 * sin(a * 6.2831853 * 15.0 - t * 5.0), 3.0));
	}
	if (i < 2.5) {
		// warm white twinkles
		float cell = hash(vec2(floor(a * 192.0), floor(r * 12.0) + floor(t * 6.0)));
		return vec3(1.0, 0.66, 0.28) * (0.10 + 1.1 * step(0.72, cell));
	}
	// slow colour waves from the hub to the rim
	return hue(t * 0.06 + r * 0.35) * (0.22 + 0.95 * pow(0.5 + 0.5 * sin(r * 10.0 - t * 2.4), 2.0));
}

void fragment() {
	float k = mod(TIME / show_seconds, 4.0);
	float i = floor(k);
	float w = smoothstep(0.86, 1.0, k - i);
	vec3 c = mix(show(i, UV.x, UV.y, TIME), show(mod(i + 1.0, 4.0), UV.x, UV.y, TIME), w);
	ALBEDO = mix(vec3(0.06), c, 0.5);
	ROUGHNESS = 0.4;
	EMISSION = c * mix(day_energy, night_energy, nt_night);
}
