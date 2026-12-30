shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Neon signs cut from the sign atlas. COLOR = tint (sRGB), UV2 = (seed, mode).
// mode 0: lit at night, 1: flickering.

uniform sampler2D atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
global uniform float nt_night;

void fragment() {
	float a = texture(atlas, UV).a;
	vec3 tint = pow(COLOR.rgb, vec3(2.2));
	float seed = UV2.x;
	float on = 1.0;
	if (UV2.y > 0.5) {
		float r = fract(sin(floor(TIME * 11.0) * 12.9898 + seed * 78.233) * 43758.5453);
		on = r < 0.10 ? 0.15 : 1.0;
		on *= 0.92 + 0.08 * sin(TIME * 60.0 + seed * 30.0);
	}
	vec3 body = mix(vec3(0.95), tint, 0.85) * 0.8;
	ALBEDO = body * mix(1.0, 0.10, nt_night);
	EMISSION = tint * mix(0.35, 2.6, nt_night) * on * smoothstep(0.25, 0.75, a);
	ALPHA = smoothstep(0.03, 0.45, a);
	ROUGHNESS = 0.35;
}
