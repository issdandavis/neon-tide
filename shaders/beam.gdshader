shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;
// Soft light shaft: brightest where the cone surface faces the viewer, nothing at the silhouette
// and along its length (COLOR.a = 1 at the lamp, 0 at the far end).

uniform vec3 tint : source_color = vec3(1.0, 0.95, 0.8);
uniform float strength = 0.0;

void fragment() {
	float facing = abs(dot(normalize(NORMAL), normalize(VIEW)));
	ALBEDO = tint * strength * facing * facing * facing * COLOR.a;
	ALPHA = 1.0;
}
