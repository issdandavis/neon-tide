shader_type spatial;
render_mode cull_disabled, unshaded, shadows_disabled;
// Cut-out lettering that glows at night. The texture holds white glyphs with alpha.

global uniform float nt_night;

uniform sampler2D tex : source_color, filter_linear, repeat_disable;
uniform vec3 tint : source_color = vec3(1.0, 0.3, 0.55);
uniform float night_energy = 3.2;

void fragment() {
	vec4 t = texture(tex, UV);
	ALBEDO = mix(vec3(0.90, 0.90, 0.87), tint * night_energy, nt_night);
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = 0.4;
}
