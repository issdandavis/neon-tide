shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Asphalt with analytic, anti-aliased lane markings.
// Strips: UV = (u across from the centre line, v along from the strip start) in metres,
// UV2 = (strip length, crosswalk flags: 1 = at the start, 2 = at the end),
// COLOR = (lanes / 3, median / 3, parking / 3, kind / 8).
// kind: 0 street, 1 bridge, 2 runway, 3 taxiway, 4 junction, 6 apron.

uniform sampler2D asphalt_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D asphalt_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;
global uniform float nt_wet;
#include "res://shaders/inc/night_light.gdshaderinc"
uniform vec3 flood_pos[8];   // apron floodlights: xy = world xz, z = strength

varying vec3 wpos;
varying vec3 wnrm;

const float LANE_W = 3.2;
const float MEDIAN_NOSE = 9.0;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

// coverage of the interval [c - w/2, c + w/2] by a pixel footprint of width aa
float cov(float x, float c, float w, float aa) {
	return clamp((min(x + aa * 0.5, c + w * 0.5) - max(x - aa * 0.5, c - w * 0.5)) / max(aa, 1e-5), 0.0, 1.0);
}

float box(float x, float lo, float hi, float aa) {
	return clamp((min(x + aa * 0.5, hi) - max(x - aa * 0.5, lo)) / max(aa, 1e-5), 0.0, 1.0);
}

float dash(float v, float on, float period, float aa) {
	float l = mod(v, period);
	float c = max(box(l, 0.0, on, aa), box(l - period, 0.0, on, aa));
	return mix(c, on / period, smoothstep(period * 0.3, period * 0.8, aa));
}

float seg_box(vec2 p, vec2 lo, vec2 hi, vec2 aa) {
	return box(p.x, lo.x, hi.x, aa.x) * box(p.y, lo.y, hi.y, aa.y);
}

// Seven-segment block digit, 9 x 18 m, p = (x from the pilot's left, y from the bottom).
float digit(vec2 p, int d, vec2 aa) {
	int mask = 63;
	if (d == 1) { mask = 6; } else if (d == 2) { mask = 91; } else if (d == 3) { mask = 79; }
	else if (d == 4) { mask = 102; } else if (d == 5) { mask = 109; } else if (d == 6) { mask = 125; }
	else if (d == 7) { mask = 7; } else if (d == 8) { mask = 127; } else if (d == 9) { mask = 111; }
	float c = 0.0;
	if ((mask & 1) != 0) { c = max(c, seg_box(p, vec2(0.0, 16.2), vec2(9.0, 18.0), aa)); }
	if ((mask & 2) != 0) { c = max(c, seg_box(p, vec2(7.2, 9.0), vec2(9.0, 18.0), aa)); }
	if ((mask & 4) != 0) { c = max(c, seg_box(p, vec2(7.2, 0.0), vec2(9.0, 9.0), aa)); }
	if ((mask & 8) != 0) { c = max(c, seg_box(p, vec2(0.0, 0.0), vec2(9.0, 1.8), aa)); }
	if ((mask & 16) != 0) { c = max(c, seg_box(p, vec2(0.0, 0.0), vec2(1.8, 9.0), aa)); }
	if ((mask & 32) != 0) { c = max(c, seg_box(p, vec2(0.0, 9.0), vec2(1.8, 18.0), aa)); }
	if ((mask & 64) != 0) { c = max(c, seg_box(p, vec2(0.0, 8.1), vec2(9.0, 9.9), aa)); }
	return c;
}

// Two digits side by side, centred on x = 0.
float digits(vec2 p, int n, vec2 aa) {
	vec2 q = vec2(p.x + 10.5, p.y);
	float c = digit(q, n / 10, aa);
	return max(c, digit(q - vec2(12.0, 0.0), n - (n / 10) * 10, aa));
}

void fragment() {
	float kind = floor(COLOR.a * 8.0 + 0.5);
	float lanes = floor(COLOR.r * 3.0 + 0.5);
	float med = COLOR.g * 3.0;
	float park = COLOR.b * 3.0;
	float len = UV2.x;
	float flags = floor(UV2.y + 0.5);
	float u = UV.x;
	float v = UV.y;
	float au = abs(u);
	float aa_u = max(fwidth(u), 1e-4);
	float aa_v = max(fwidth(v), 1e-4);
	float white = 0.0;
	float yellow = 0.0;
	float gutter = 0.0;
	float rut = 0.0;
	float joint = 0.0;
	float flood = 0.0;

	vec2 wuv = wpos.xz;
	vec3 a1 = texture(asphalt_tex, wuv * 0.33).rgb;
	vec3 a2 = texture(asphalt_tex, wuv * 0.051).rgb;
	vec4 nz = texture(noise_tex, wuv * 0.011);
	vec4 nz2 = texture(noise_tex, wuv * 0.083 + 0.37);

	if (kind < 1.5) {
		float inner = med + lanes * LANE_W;
		float half_w = inner + park;
		float cw_a = mod(flags, 2.0);
		float cw_b = step(1.5, flags);
		float v0 = 5.8 * cw_a;
		float v1 = len - 5.8 * cw_b;
		float in_long = box(v, v0, v1, aa_v);
		if (med < 0.05) {
			yellow += (cov(u, 0.15, 0.12, aa_u) + cov(u, -0.15, 0.12, aa_u)) * in_long;
		} else {
			yellow += cov(au, med + 0.25, 0.12, aa_u) * in_long;
			// hatched nose in front of the raised median
			float nose = box(v, 5.8, MEDIAN_NOSE, aa_v) * cw_a + box(v, len - MEDIAN_NOSE, len - 5.8, aa_v) * cw_b;
			yellow += dash(u + v, 0.55, 1.5, max(aa_u, aa_v)) * box(au, 0.0, med + 0.2, aa_u) * nose * 0.9;
			yellow += (box(v, MEDIAN_NOSE - 0.12, MEDIAN_NOSE, aa_v) * cw_a + box(v, len - MEDIAN_NOSE, len - MEDIAN_NOSE + 0.12, aa_v) * cw_b) * box(au, 0.0, med + 0.2, aa_u);
		}
		// dashed lane dividers
		float n_div = max(lanes - 1.0, 0.0);
		float d = step(0.5, n_div) * cov(au, med + LANE_W, 0.12, aa_u) + step(1.5, n_div) * cov(au, med + 2.0 * LANE_W, 0.12, aa_u);
		white += d * dash(v, 3.0, 9.0, aa_v) * in_long;
		if (park > 0.1) {
			white += cov(au, inner, 0.1, aa_u) * in_long;
			float tick = box(mod(v, 6.0), 2.95, 3.05, aa_v);
			white += tick * box(au, inner, half_w, aa_u) * in_long;
		}
		// zebra crossings and stop lines
		float zebra = dash(u + 0.3, 0.6, 1.2, aa_u) * box(au, 0.35, half_w - 0.25, aa_u);
		white += zebra * (box(v, 1.5, 4.5, aa_v) * cw_a + box(v, len - 4.5, len - 1.5, aa_v) * cw_b);
		white += box(v, 5.2, 5.7, aa_v) * box(u, -inner, -med, aa_u) * cw_a;
		white += box(v, len - 5.7, len - 5.2, aa_v) * box(u, med, inner, aa_u) * cw_b;
		gutter = box(au, half_w - 0.42, half_w + 0.2, aa_u);
		// wheel tracks
		float lc = mod(au - med, LANE_W) - LANE_W * 0.5;
		float rq = (abs(lc) - 0.85) / 0.34;
		rut = exp(-rq * rq) * step(med, au) * step(au, inner);
	} else if (kind < 2.5) {
		// runway: u across from the centre line, v along from the western threshold;
		// UV2.y = designator at the start + designator at the end / 100 (9.27 = 09 / 27)
		float half_w = COLOR.r * 30.0;
		float num_a = floor(UV2.y + 0.001);
		float num_b = floor(fract(UV2.y + 0.001) * 100.0 + 0.5);
		white += cov(au, half_w - 1.4, 0.9, aa_u);
		white += cov(u, 0.0, 0.9, aa_u) * box(v, 90.0, len - 90.0, aa_v) * dash(v - 90.0, 30.0, 50.0, aa_v);
		float bars = dash(au - 2.2, 1.8, 3.4, aa_u) * box(au, 1.3, half_w - 2.0, aa_u);
		white += bars * (box(v, 6.0, 36.0, aa_v) + box(v, len - 36.0, len - 6.0, aa_v));
		white += digits(vec2(u, v - 48.0), int(num_a), vec2(aa_u, aa_v));
		white += digits(vec2(-u, len - v - 48.0), int(num_b), vec2(aa_u, aa_v));
		float pair = box(au, 5.0, 11.0, aa_u);
		white += pair * (box(v, 300.0, 345.0, aa_v) + box(v, len - 345.0, len - 300.0, aa_v));
		float tdz = box(au, 6.0, 9.0, aa_u);
		white += tdz * (box(v, 150.0, 172.5, aa_v) + box(v, 450.0, 472.5, aa_v)
			+ box(v, len - 172.5, len - 150.0, aa_v) + box(v, len - 472.5, len - 450.0, aa_v));
		// rubber laid down in the touchdown zones
		float rq = u / 7.5;
		rut = exp(-rq * rq) * (box(v, 70.0, 520.0, 60.0) + box(v, len - 520.0, len - 70.0, 60.0)) * (0.6 + 0.8 * nz2.r);
	} else if (kind < 3.5) {
		// taxiway: yellow centre line and double edge lines
		float half_w = COLOR.r * 30.0;
		yellow += cov(u, 0.0, 0.3, aa_u);
		yellow += cov(au, half_w - 0.9, 0.3, aa_u);
	} else if (kind > 5.5) {
		// apron: 7.5 m concrete slabs
		joint = max(box(mod(u, 7.5), 0.0, 0.1, aa_u), box(mod(v, 7.5), 0.0, 0.1, aa_v));
	}

	vec3 alb = mix(a1, a2, 0.5) * 1.55;
	alb *= 0.80 + 0.40 * nz.r;
	alb *= 1.0 - 0.18 * rut;
	if (kind > 1.5) {
		for (int i = 0; i < 8; i++) {
			vec2 fd = wpos.xz - flood_pos[i].xy;
			flood += flood_pos[i].z * exp(-dot(fd, fd) / (85.0 * 85.0));
		}
		flood = min(flood, 0.9) * (kind > 5.5 ? 1.0 : 0.3) + 0.012;
	}
	if (kind > 5.5) {
		vec3 conc = vec3(0.50, 0.49, 0.47) * (0.93 + 0.14 * nz2.r) * (0.94 + 0.12 * nz.g);
		alb = mix(conc, alb, 0.10);
		alb *= 1.0 - 0.5 * joint;
		alb *= 1.0 - 0.18 * smoothstep(0.66, 0.86, nz.b) * nz2.g;
	}

	float wear = 0.5 + 0.5 * smoothstep(0.28, 0.72, nz2.a);
	float paint = clamp(white + yellow, 0.0, 1.0) * wear;
	vec3 paint_c = mix(vec3(0.80, 0.80, 0.78), vec3(0.86, 0.60, 0.07), clamp(yellow, 0.0, 1.0));
	alb = mix(alb, paint_c * (0.82 + 0.3 * nz2.r), paint);
	alb = mix(alb, vec3(0.40, 0.39, 0.37) * (0.8 + 0.4 * nz2.r), gutter * (1.0 - paint));

	// rain: darker, glossier, with standing water in the low spots
	float wet = nt_wet;
	float puddle = smoothstep(0.50, 0.62, nz.g * 0.75 + nz2.b * 0.25 + 0.10 * rut) * wet;
	alb *= mix(1.0, 0.50, wet * (1.0 - 0.45 * paint));
	float rough = mix(0.90, 0.38, wet);
	rough = mix(rough, 0.30, paint * 0.6);
	rough = mix(rough, 0.03, puddle);

	vec3 nt = texture(asphalt_n, wuv * 0.33).rgb * 2.0 - 1.0;
	vec3 nw = normalize(wnrm + vec3(nt.x, 0.0, nt.y) * 0.55 * (1.0 - puddle));
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	ALBEDO = alb;
	vec3 lamps = street_light(wpos, wnrm);
	EMISSION = alb * (flood * nt_night * vec3(1.0, 0.92, 0.78) + lamps * (1.0 + 1.2 * puddle));
	ROUGHNESS = rough;
	SPECULAR = mix(0.45, 0.7, wet);
}
