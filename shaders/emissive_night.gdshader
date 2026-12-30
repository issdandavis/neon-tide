shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Flat material whose glow follows the day / night cycle: interior lights, neon trims, lamps.

global uniform float nt_night;

uniform vec3 tint : source_color = vec3(1.0);
uniform float day_energy = 0.25;
uniform float night_energy = 3.0;
uniform float roughness = 0.4;
uniform float metallic = 0.0;

void fragment() {
	ALBEDO = tint;
	ROUGHNESS = roughness;
	METALLIC = metallic;
	EMISSION = tint * mix(day_energy, night_energy, nt_night);
}
