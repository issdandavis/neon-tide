shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Traffic signal lamps. UV2.x = lamp id (0 red, 1 yellow, 2 green, 3 pedestrian),
// INSTANCE_CUSTOM.x = the signal state of this approach (0 green, 1 yellow, 2 red).

#ifndef NT_NIGHT_DECLARED
#define NT_NIGHT_DECLARED
global uniform float nt_night;
#endif

varying vec4 ic;

void vertex() {
	ic = INSTANCE_CUSTOM;
}

void fragment() {
	float id = floor(UV2.x + 0.5);
	float st = floor(ic.x + 0.5);
	float on = 0.0;
	vec3 col = vec3(1.0, 0.05, 0.03);
	if (id < 0.5) {
		on = st > 1.5 ? 1.0 : 0.0;
	} else if (id < 1.5) {
		on = st > 0.5 && st < 1.5 ? 1.0 : 0.0;
		col = vec3(1.0, 0.60, 0.03);
	} else if (id < 2.5) {
		on = st < 0.5 ? 1.0 : 0.0;
		col = vec3(0.04, 1.0, 0.32);
	} else {
		// pedestrian head: walk when the road beside it has the green
		on = 1.0;
		col = st > 1.5 ? vec3(0.75, 1.0, 0.85) : vec3(1.0, 0.22, 0.04);
	}
	ALBEDO = mix(vec3(0.035), col * 0.35, on);
	ROUGHNESS = 0.35;
	EMISSION = col * on * (2.2 + 3.6 * nt_night);
}
