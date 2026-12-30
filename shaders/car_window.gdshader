shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Train windows: dark tinted glass that mirrors the sky by day, a warm lit saloon by night.
// Each window bay gets its own brightness so the car does not look like one flat strip.

global uniform float nt_night;

uniform vec3 glass_color : source_color = vec3(0.02, 0.035, 0.05);
uniform vec3 lit_color : source_color = vec3(1.0, 0.80, 0.55);
uniform float night_energy = 1.7;
uniform float bay = 1.7;

varying vec3 lpos;

void vertex() {
	lpos = VERTEX;
}

void fragment() {
	float cell = floor(lpos.x / bay + 0.5);
	float h = fract(sin(cell * 12.9898 + 4.1) * 43758.5453);
	float lit = smoothstep(0.30, 0.75, nt_night) * mix(0.45, 1.0, h);
	ALBEDO = mix(glass_color, lit_color * 0.25, lit);
	ROUGHNESS = 0.06;
	METALLIC = 0.0;
	SPECULAR = 0.7;
	EMISSION = lit_color * night_energy * lit;
}
