shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// A printed face (billboard) that is lit by its own lamps at night.

global uniform float nt_night;

uniform sampler2D tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;

void fragment() {
	vec3 c = texture(tex, UV).rgb;
	ALBEDO = c;
	ROUGHNESS = 0.6;
	EMISSION = c * mix(0.0, 0.85, nt_night);
}
