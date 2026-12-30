shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;
// One shared material for every human surface. Colour, pattern and finish are per instance, so a
// crowd of characters costs a handful of materials instead of one set per person.

global uniform float nt_wet;

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;

instance uniform vec4 tint : source_color = vec4(1.0);
instance uniform vec4 tint2 : source_color = vec4(1.0);
instance uniform float pattern = 0.0;        // 0 plain, 1 stripes, 2 colour block, 3 check, 4 hair, 5 skin, 6 weave
instance uniform float pattern_scale = 1.0;
instance uniform float rough = 0.8;
instance uniform float gloss = 0.0;
instance uniform float rim = 0.3;
instance uniform float metallic = 0.0;

varying vec3 v_rest;

void vertex() {
	v_rest = VERTEX;
}

void fragment() {
	vec3 col = tint.rgb;
	float r = rough;
	if (pattern > 0.5 && pattern < 1.5) {
		float s = smoothstep(0.40, 0.46, abs(fract(v_rest.y * pattern_scale * 15.0) - 0.5));
		col = mix(col, tint2.rgb, s);
	} else if (pattern > 1.5 && pattern < 2.5) {
		float s = smoothstep(-0.004, 0.004, v_rest.y - pattern_scale);
		col = mix(col, tint2.rgb, s);
	} else if (pattern > 2.5 && pattern < 3.5) {
		vec2 g = floor(vec2((v_rest.x + v_rest.z) * pattern_scale * 24.0, v_rest.y * pattern_scale * 24.0));
		col = mix(col, tint2.rgb, mod(g.x + g.y, 2.0) * 0.55);
	} else if (pattern > 3.5 && pattern < 4.5) {
		float n = texture(noise_tex, vec2(v_rest.x * 6.0 + v_rest.z * 4.0, v_rest.y * 0.8)).r;
		col *= 0.70 + 0.62 * n;
		r = mix(0.30, 0.62, n);
	} else if (pattern > 4.5 && pattern < 5.5) {
		float n = texture(noise_tex, v_rest.xy * 2.5 + v_rest.z * 1.7).r;
		col *= 0.95 + 0.10 * n;
	} else if (pattern > 5.5) {
		float n = texture(noise_tex, vec2(v_rest.x * 26.0 + v_rest.y * 11.0, v_rest.y * 26.0 - v_rest.x * 8.0)).r;
		col *= 0.86 + 0.28 * n;
	}
	float wet = nt_wet * 0.7;
	col *= 1.0 - 0.28 * wet;
	r = mix(r, r * 0.5, wet);
	ALBEDO = col;
	ROUGHNESS = r;
	SPECULAR = 0.5;
	METALLIC = metallic;
	RIM = rim;
	RIM_TINT = 0.5;
}
