shader_type spatial;
render_mode cull_disabled;

// Gulls. UV.x picks the colour (0 white, 1 grey, 2 dark, 3 yellow); UV2.x is the wing weight
// (0 at the body, 1 at the tip). With a MultiMesh that has custom data:
//   INSTANCE_CUSTOM.x = phase (0..1), INSTANCE_CUSTOM.y = flap amount (1 flapping, 0 gliding).
// Without custom data the wings rest in a slight dihedral, which is what the perched model wants.

uniform vec3 col_white : source_color = vec3(0.93, 0.93, 0.91);
uniform vec3 col_grey : source_color = vec3(0.42, 0.45, 0.50);
uniform vec3 col_dark : source_color = vec3(0.05, 0.05, 0.06);
uniform vec3 col_yellow : source_color = vec3(0.95, 0.72, 0.10);
uniform float flap_speed = 11.0;
uniform float flap_amp = 0.85;

void vertex() {
	float w = UV2.x;
	float t = TIME * flap_speed + INSTANCE_CUSTOM.x * 6.2831853;
	float flap = INSTANCE_CUSTOM.y;
	// the inner wing leads, the tip lags and travels further
	float a = flap_amp * (0.22 + 0.78 * w) * sin(t - w * 1.25) * flap + 0.16 * w * (1.0 - flap);
	float ax = abs(VERTEX.x);
	float c = cos(a);
	float s = sin(a);
	VERTEX = vec3(sign(VERTEX.x) * (ax * c - VERTEX.y * s), ax * s + VERTEX.y * c, VERTEX.z);
}

void fragment() {
	float k = UV.x;
	vec3 c = col_white;
	c = mix(c, col_grey, step(0.5, k));
	c = mix(c, col_dark, step(1.5, k));
	c = mix(c, col_yellow, step(2.5, k));
	ALBEDO = c;
	ROUGHNESS = 0.75;
	SPECULAR = 0.3;
}
