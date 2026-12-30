shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Sidewalks, kerbs, lots and concrete structures.
// kind 0: sidewalk slabs and kerbs (UV = metres along / across, COLOR.r = 1 on kerb faces)
// kind 1: grass, 2: dirt, 3: pavers, 4: plain concrete (UV in metres)

uniform int kind = 0;
uniform sampler2D tex_a : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D tex_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;
global uniform float nt_wet;
#include "res://shaders/inc/night_light.gdshaderinc"

varying vec3 wpos;
varying vec3 wnrm;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

float box(float x, float lo, float hi, float aa) {
	return clamp((min(x + aa * 0.5, hi) - max(x - aa * 0.5, lo)) / max(aa, 1e-5), 0.0, 1.0);
}

float hash1(float n) {
	return fract(sin(n * 12.9898) * 43758.5453);
}

void fragment() {
	vec2 wuv = wpos.xz;
	vec4 nz = texture(noise_tex, wuv * 0.017);
	vec3 alb;
	vec3 nt = vec3(0.0, 0.0, 1.0);
	float rough = 0.9;
	float spec = 0.3;
	float wet_k = 1.0;

	if (kind == 0) {
		float aa_u = max(fwidth(UV.x), 1e-4);
		float is_kerb = step(0.5, COLOR.r);
		vec2 tuv = mix(wuv, UV, is_kerb);
		vec3 c1 = texture(tex_a, tuv * 0.41).rgb;
		vec3 c2 = texture(tex_a, tuv * 0.067).rgb;
		alb = mix(c1, c2, 0.4) * (0.62 + 0.24 * nz.r);
		float joint = box(mod(UV.x + 0.75, 1.5), 0.0, 0.03, aa_u);
		float slab = floor((UV.x + 0.75) / 1.5);
		alb *= 0.92 + 0.13 * hash1(slab + floor(wuv.x * 0.05) * 7.0);
		alb *= 1.0 - 0.5 * joint * (1.0 - is_kerb);
		alb = mix(alb, alb * 1.12 + 0.012, is_kerb);
		nt = texture(tex_n, tuv * 0.41).rgb * 2.0 - 1.0;
		rough = 0.86;
	} else if (kind == 1) {
		vec3 g1 = texture(tex_a, wuv * 0.21).rgb;
		vec3 g2 = texture(tex_a, wuv * 0.043).rgb;
		alb = mix(g1, g2, 0.4) * (0.78 + 0.55 * texture(tex_a, wuv * 0.0047).g);
		nt = (texture(tex_n, wuv * 0.21).rgb * 2.0 - 1.0) * 0.7;
		rough = 0.95;
		spec = 0.2;
		wet_k = 0.3;
	} else if (kind == 2) {
		vec3 d1 = texture(tex_a, wuv * 0.19).rgb;
		vec3 d2 = texture(tex_a, wuv * 0.041).rgb;
		alb = mix(d1, d2, 0.45) * vec3(0.50, 0.42, 0.33) * (0.8 + 0.4 * nz.g);
		nt = texture(tex_n, wuv * 0.19).rgb * 2.0 - 1.0;
		rough = 0.95;
		spec = 0.2;
		wet_k = 0.7;
	} else if (kind == 3) {
		vec2 p = wuv / vec2(0.6, 0.3);
		float row = floor(p.y);
		p.x += 0.5 * mod(row, 2.0);
		vec2 f = fract(p);
		vec2 aa = max(fwidth(p), vec2(1e-4));
		float jx = box(f.x, 0.0, 0.035, aa.x) + box(f.x, 0.965, 1.0, aa.x);
		float jy = box(f.y, 0.0, 0.07, aa.y) + box(f.y, 0.93, 1.0, aa.y);
		float joint = clamp(max(jx, jy), 0.0, 1.0);
		float id = hash1(floor(p.x) + floor(p.y) * 57.0);
		alb = texture(tex_a, wuv * 0.33).rgb * (0.44 + 0.16 * id) * (0.85 + 0.3 * nz.r);
		alb *= 1.0 - 0.55 * joint;
		nt = texture(tex_n, wuv * 0.33).rgb * 2.0 - 1.0;
		rough = 0.82;
	} else {
		vec3 c1 = texture(tex_a, UV * 0.37).rgb;
		vec3 c2 = texture(tex_a, UV * 0.061).rgb;
		alb = mix(c1, c2, 0.4) * (0.70 + 0.30 * nz.r);
		// rain streaks on walls
		float streak = texture(noise_tex, vec2(UV.x * 0.9, UV.y * 0.03)).g;
		alb *= mix(1.0, 0.70 + 0.45 * streak, 1.0 - abs(wnrm.y));
		nt = texture(tex_n, UV * 0.37).rgb * 2.0 - 1.0;
		rough = 0.84;
	}

	float wet = nt_wet * wet_k;
	alb *= mix(1.0, 0.60, wet);
	rough = mix(rough, 0.32, wet);
	spec = mix(spec, 0.6, wet);
	vec3 nw = normalize(wnrm + vec3(nt.x, 0.0, nt.y) * 0.5);
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	ALBEDO = alb;
	ROUGHNESS = rough;
	SPECULAR = spec;
	EMISSION = alb * street_light(wpos, wnrm) * (0.9 + 0.8 * wet);
}
