shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;
// Procedural facades for the whole city (mesh layout: scripts/world/buildings.gd).
// COLOR.rgb = wall colour (sRGB), COLOR.a * 16 = style,
// UV = (bay, floor) in cells on walls, metres elsewhere; UV2 = (bay width, floor height) in metres,
// CUSTOM0 = (seed, flags, bays * 64 + door bay, floor count).
// flags: 1 storefront, 2 door in the door bay, 4 blank wall,
//        8 style specific (house: garage door in the next bay, metal: louvres, roof: helipad).
// styles: 0 glass, 1 office, 2 deco, 3 condo, 4 brick, 5 house, 6 warehouse, 7 roof, 8 concrete,
//         9 metal, 10 awning, 11 neon, 12 garage, 13 tile, 14 railing.
//
// Glass does not use the engine's sky-only specular. Its reflection comes from the analytic sky
// and skyline in inc/sky_reflect.gdshaderinc and is written to EMISSION together with the
// interior (interior mapping), so windows mirror a plausible city at grazing angles.

#include "res://shaders/inc/sky_reflect.gdshaderinc"
#include "res://shaders/inc/night_light.gdshaderinc"

uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;
uniform sampler2D plaster_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D plaster_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D concrete_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D concrete_n : repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D cloud_tex : repeat_enable, filter_linear_mipmap;
global uniform float nt_time;
global uniform float nt_wet;

varying vec3 wpos;
varying vec3 wnrm;
varying vec3 wt;
varying vec4 cust;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
	cust = CUSTOM0;
	vec3 t = cross(vec3(0.0, 1.0, 0.0), wnrm);
	wt = length(t) > 0.001 ? normalize(t) : vec3(1.0, 0.0, 0.0);
}

float hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

vec3 hash32(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yxz + 33.33);
	return fract((p3.xxy + p3.yzz) * p3.zyx);
}

vec3 hue_col(float h) {
	vec3 c = abs(fract(h + vec3(0.0, 0.6667, 0.3333)) * 6.0 - 3.0) - 1.0;
	return clamp(c, 0.0, 1.0);
}

// coverage of [lo, hi] by a pixel of width aa centred on x
float cov1(float x, float lo, float hi, float aa) {
	return clamp((min(x + aa * 0.5, hi) - max(x - aa * 0.5, lo)) / aa, 0.0, 1.0);
}

float sd_rbox(vec2 p, vec2 c, vec2 h, float r) {
	vec2 q = abs(p - c) - h + r;
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Interior mapping: p = position in the room (metres), v = view direction in wall space
// (x right, y up, z into the building). kind: 0 home, 1 office, 2 shop, 3 parking deck.
vec3 room_shade(vec2 p, vec3 v, vec2 size, float kind, vec2 id, float aa) {
	float depth = kind > 2.5 ? 9.0 : (kind > 0.5 ? 7.0 : 4.5);
	float vx = abs(v.x) < 0.001 ? 0.001 : v.x;
	float vy = abs(v.y) < 0.001 ? 0.001 : v.y;
	float vz = max(v.z, 0.001);
	float tx = ((vx > 0.0 ? size.x : 0.0) - p.x) / vx;
	float ty = ((vy > 0.0 ? size.y : 0.0) - p.y) / vy;
	float tz = depth / vz;
	float t = min(tx, min(ty, tz));
	vec3 h = vec3(p, 0.0) + v * t;
	float dz = clamp(h.z / depth, 0.0, 1.0);
	float r1 = hash21(id + 3.7);
	float r2 = hash21(id + 9.1);
	bool office = kind > 0.5 && kind < 1.5;
	bool shop = kind > 1.5 && kind < 2.5;
	vec3 wall_c = office ? vec3(0.62, 0.64, 0.66) : mix(vec3(0.82, 0.74, 0.62), vec3(0.62, 0.70, 0.80), r1);
	vec3 c;
	if (t == tz) {
		c = wall_c;
		if (kind < 0.5) {
			float fy = 0.7 + 0.9 * r2;
			float fx = 0.3 + 1.2 * hash21(id + 5.3);
			float furn = step(h.y, fy) * step(fx, h.x) * step(h.x, fx + size.x * 0.55);
			c = mix(c, vec3(0.20, 0.15, 0.12), furn);
			float pic = step(abs(h.x - size.x * 0.5), 0.45) * step(abs(h.y - size.y * 0.66), 0.3);
			c = mix(c, vec3(0.45, 0.30, 0.22), pic);
		} else if (office) {
			c = mix(c, vec3(0.30, 0.32, 0.36), step(h.y, 1.15));
			float board = step(abs(h.x - size.x * (0.3 + 0.4 * r1)), 0.7) * step(abs(h.y - 1.9), 0.45);
			c = mix(c, vec3(0.80, 0.82, 0.84), board * step(0.5, r2));
		} else if (shop) {
			// a counter across the back of the shop, shelves of goods above it in the shop's own
			// palette; the detail melts into its average colour with distance
			float det = clamp(1.6 - aa * 8.0, 0.0, 1.0);
			float sy = h.y / 0.62;
			float row = floor(sy);
			float sf = fract(sy);
			float cx = h.x / 0.36 + row * 0.37;
			float cf = fract(cx);
			vec3 pr = hash32(id + vec2(floor(cx) * 1.7, row * 5.3));
			vec3 pal = mix(hue_col(fract(r1 * 5.0 + row * 0.045)), vec3(0.92), 0.52);
			vec3 prod = mix(pal, hue_col(pr.x), step(0.86, pr.z) * 0.7) * (0.34 + 0.26 * pr.y);
			float box = step(0.08, cf) * step(cf, 0.94) * step(sf, 0.52 + 0.30 * pr.z);
			vec3 shelf = mix(vec3(0.40, 0.37, 0.33), prod, box);
			shelf = mix(shelf, vec3(0.17, 0.15, 0.13), 1.0 - smoothstep(0.0, 0.09, sf));
			shelf = mix(shelf, vec3(0.66, 0.62, 0.55), smoothstep(0.84, 0.88, sf));
			shelf = mix(mix(vec3(0.40, 0.37, 0.33), pal * 0.47, 0.55) * 0.92, shelf, det);
			vec3 counter = mix(vec3(0.22, 0.15, 0.10), vec3(0.74, 0.72, 0.68), step(0.5, r2));
			counter *= 0.82 + 0.18 * mix(1.0, step(0.5, fract(h.x / 0.9)), det);
			counter = mix(counter, vec3(0.86, 0.84, 0.80), smoothstep(1.02, 1.05, h.y) * (1.0 - smoothstep(1.10, 1.13, h.y)));
			c = h.y < 1.12 ? counter : mix(vec3(0.72, 0.68, 0.60), shelf, step(h.y, size.y - 0.9));
		} else {
			c = vec3(0.10, 0.10, 0.11);
		}
		c *= mix(1.0, 0.62, dz);
	} else if (t == ty) {
		if (vy > 0.0) {
			c = vec3(0.82, 0.80, 0.76);
			if (office) {
				vec2 g = fract(h.xz / vec2(1.2, 1.8));
				c += step(0.35, g.x) * step(g.x, 0.65) * step(0.2, g.y) * step(g.y, 0.8) * 0.9;
			} else if (shop) {
				// strips of light across the ceiling
				float sx = abs(fract(h.x / 2.4 + 0.5) - 0.5) * 2.4;
				c += (1.0 - smoothstep(0.10, 0.17, sx)) * step(0.16, fract(h.z / 1.7)) * 1.1;
			} else if (kind > 2.5) {
				vec2 g = fract(h.xz / vec2(3.0, 6.0));
				c = vec3(0.16) + step(0.4, g.x) * step(g.x, 0.6) * step(0.1, g.y) * step(g.y, 0.9) * step(0.5, r1);
			}
		} else {
			if (shop) {
				vec2 g = fract(h.xz / 0.8);
				c = mix(vec3(0.30, 0.29, 0.28), vec3(0.44, 0.43, 0.40), abs(step(0.5, g.x) - step(0.5, g.y)));
			} else {
				c = kind < 0.5 ? vec3(0.24, 0.17, 0.12) : (kind < 2.5 ? vec3(0.30, 0.30, 0.31) : vec3(0.20));
			}
		}
		c *= mix(1.0, 0.5, dz);
	} else {
		c = wall_c * 0.8 * mix(1.0, 0.55, dz);
	}
	return c;
}

// Light colour * level inside a window, driven by the time of day.
// By day the interior is far darker than the sunlit street; at night only a share of the
// rooms is lit (homes in the evening, offices in the evening and at work, shops while open).
vec3 window_light(float kind, vec2 id, float seed) {
	float hour = nt_time;
	float eve = smoothstep(16.5, 19.0, hour) * (1.0 - smoothstep(22.0, 24.0, hour));
	float morn = smoothstep(5.5, 7.0, hour) * (1.0 - smoothstep(9.0, 11.0, hour));
	float work = smoothstep(7.5, 9.0, hour) * (1.0 - smoothstep(17.0, 18.5, hour));
	float open = smoothstep(6.5, 8.0, hour) * (1.0 - smoothstep(22.0, 23.5, hour));
	float p;
	vec3 lc;
	float inten;
	float day;
	float r = hash21(id + seed * 311.0);
	if (kind < 0.5) {
		p = 0.04 + 0.30 * eve + 0.20 * morn;
		lc = mix(vec3(1.0, 0.55, 0.25), vec3(1.0, 0.78, 0.50), r);
		inten = 1.0;
		day = 0.10;
		if (hash21(id + 17.0) < 0.07) {
			lc = vec3(0.45, 0.60, 1.0);
			inten = 0.7 * (0.7 + 0.3 * sin(TIME * 9.0 + r * 40.0) * sin(TIME * 2.3 + r * 17.0));
		}
	} else if (kind < 1.5) {
		p = 0.06 + 0.26 * eve + 0.20 * morn + 0.12 * work;
		lc = mix(vec3(0.70, 0.84, 1.0), vec3(1.0, 0.90, 0.72), r);
		inten = 0.72;
		day = 0.10;
	} else if (kind < 2.5) {
		p = 0.04 + 0.92 * open;
		lc = mix(vec3(1.0, 0.82, 0.60), vec3(0.92, 0.96, 1.0), r);
		inten = 0.66;
		day = 0.22;
	} else {
		p = 0.75;
		lc = vec3(0.85, 1.0, 0.88);
		inten = 0.5;
		day = 0.08;
	}
	float h = hash21(id + seed * 173.0 + 41.0);
	float lit = smoothstep(h - 0.02, h + 0.02, p);
	float level = lit * mix(day, inten, nt_night) + (1.0 - lit) * mix(0.06, 0.006, nt_night);
	return lc * level;
}

void fragment() {
	float style = floor(COLOR.a * 16.0 + 0.5);
	bool wall_style = style < 6.5 || (style > 11.5 && style < 12.5);
	vec2 wm = wall_style ? UV * UV2 : UV;
	vec2 aa = wall_style ? max(fwidth(UV) * UV2, vec2(0.0001)) : max(fwidth(UV), vec2(0.0001));
	float aaw = max(aa.x, aa.y);
	vec3 wtex = texture(plaster_tex, wm * 0.37).rgb;
	vec3 wtex_n = texture(plaster_n, wm * 0.37).rgb * 2.0 - 1.0;
	vec3 ctex = texture(concrete_tex, wm * 0.31).rgb;
	vec3 ctex_n = texture(concrete_n, wm * 0.31).rgb * 2.0 - 1.0;
	float seed = cust.x;
	vec4 nz = texture(noise_tex, wm * 0.019 + seed * 7.0);
	vec4 nzs = texture(noise_tex, vec2(wm.x * 0.33, wm.y * 0.021) + seed * 3.0);
	vec3 wv = normalize(wpos - CAMERA_POSITION_WORLD);
	vec3 wb = cross(wnrm, wt);

	vec3 wall = pow(COLOR.rgb, vec3(2.2));
	float flags = floor(cust.y + 0.5);
	bool storefront = mod(flags, 2.0) > 0.5;
	bool has_door = mod(floor(flags * 0.5), 2.0) > 0.5;
	bool blank = mod(floor(flags * 0.25), 2.0) > 0.5;
	bool extra = mod(floor(flags * 0.125), 2.0) > 0.5;
	float door_bay = mod(cust.z, 64.0);
	float n_bays = floor(cust.z / 64.0 + 0.001);
	float n_floors = cust.w;

	vec3 alb = wall;
	vec3 emit = vec3(0.0);
	float rough = 0.86;
	float metal = 0.0;
	float spec = 0.5;
	vec3 nts = vec3(0.0, 0.0, 1.0);

	if (wall_style) {
		vec2 cid = floor(UV + 0.0005);
		vec2 m = (UV - cid) * UV2;
		float W = UV2.x;
		float H = UV2.y;
		bool ground = UV.y < 1.5;
		bool parapet = UV.y > n_floors + 0.5;
		bool is_door = has_door && ground && abs(cid.x - door_bay) < 0.5;
		float hy = UV.y < 0.5 ? UV.y * H : (UV.y - 1.0) * H;
		float h0 = hash21(vec2(seed * 311.0, style + 1.0));
		float h1 = hash21(vec2(seed * 127.0, style + 7.0));
		float det = clamp(1.7 - aaw * 3.5, 0.0, 1.0);

		// every pane is tilted a hair differently, so reflections break up pane by pane
		vec2 wid = cid + vec2(seed * 517.0, style * 13.0 + 1.0);
		vec2 jit = (hash32(wid + 5.0).xy - 0.5) * 0.03;
		vec3 gn = normalize(wnrm + wt * jit.x + wb * jit.y);
		vec3 refl = sky_reflect(reflect(wv, gn), cloud_tex);
		float cosv = clamp(dot(-wv, gn), 0.0, 1.0);
		float fres5 = pow(1.0 - cosv, 5.0);
		float f0 = style < 0.5 ? 0.26 : 0.085;

		// ---------- doors ----------
		// dh = (half width, height): the door spans x in [W/2 - dh.x, W/2 + dh.x], y in [0, dh.y]
		vec2 dh = vec2(0.0);
		float dtype = 0.0;
		bool lobby = style < 0.5 || (style > 0.5 && style < 1.5) || (style > 2.5 && style < 3.5);
		if (is_door && !blank) {
			if (storefront) {
				dh = vec2(min(0.6, W * 0.5 - 0.25), 2.35);
				dtype = 1.0;
			} else if (lobby) {
				dh = vec2(min(0.9, W * 0.5 - 0.25), 2.5);
				dtype = 1.0;
			} else if (style > 5.5 && style < 6.5) {
				dh = vec2(min(1.6, W * 0.5 - 0.2), min(3.8, H - 0.4));
				dtype = 3.0;
			} else if (style < 11.5) {
				dh = vec2(0.55, 2.15);
				dtype = 2.0;
			}
		} else if (extra && ground && style > 4.5 && style < 5.5 && abs(cid.x - door_bay - 1.0) < 0.5) {
			dh = vec2(min(1.3, W * 0.5 - 0.15), 2.25);
			dtype = 4.0;
		}
		float dd = 1.0;
		float door_in = 0.0;
		if (dtype > 0.5) {
			dd = sd_rbox(m, vec2(W * 0.5, dh.y * 0.5), vec2(dh.x, dh.y * 0.5), 0.0);
			door_in = clamp(0.5 - dd / aaw, 0.0, 1.0);
		}

		// ---------- wall material ----------
		if (style < 0.5) {
			alb = wall * 0.5;
			metal = 0.8;
			rough = 0.1;
			spec = 0.6;
		} else if (style < 1.5) {
			alb = wall * (0.80 + 0.36 * ctex.g) * (0.90 + 0.22 * nz.r);
			float joint = max(cov1(m.x, -0.015, 0.015, aa.x), cov1(m.y, -0.015, 0.015, aa.y));
			alb *= 1.0 - 0.45 * joint;
			nts.xy += ctex_n.xy * 0.3;
			rough = 0.8;
		} else if (style < 3.5) {
			alb = wall * (0.82 + 0.30 * wtex.g) * (0.90 + 0.20 * nz.r);
			nts.xy += wtex_n.xy * 0.28;
			rough = 0.9;
			if (style < 2.5) {
				float s1 = cov1(m.y, H - 0.50, H - 0.42, aa.y) + cov1(m.y, H - 0.34, H - 0.26, aa.y) + cov1(m.y, H - 0.18, H - 0.10, aa.y);
				vec3 sc = h0 < 0.5 ? vec3(0.90, 0.90, 0.88) : wall * 0.42;
				alb = mix(alb, sc, clamp(s1, 0.0, 1.0));
			}
		} else if (style < 4.5) {
			vec2 b = wm / vec2(0.225, 0.075);
			float row = floor(b.y);
			b.x += 0.5 * mod(row, 2.0);
			vec2 bid = floor(b);
			vec2 bf = fract(b);
			float bdet = clamp(1.6 - aaw * 6.0, 0.0, 1.0);
			float mortar = max(cov1(bf.x, 0.0, 0.05, aa.x / 0.225), cov1(bf.y, 0.0, 0.14, aa.y / 0.075)) * bdet;
			float bh = hash21(bid + seed * 13.0);
			alb = wall * (0.70 + 0.55 * mix(0.5, bh, bdet)) * (0.85 + 0.3 * wtex.g);
			alb = mix(alb, vec3(0.56, 0.53, 0.49), mortar);
			vec2 bev = (1.0 - smoothstep(vec2(0.0), vec2(0.10, 0.26), bf) * smoothstep(vec2(0.90, 0.74), vec2(1.0), bf)) * sign(bf - 0.5);
			nts.xy += bev * 0.45 * bdet + wtex_n.xy * 0.2;
			rough = 0.92;
		} else if (style < 5.5) {
			alb = wall * (0.82 + 0.30 * wtex.g) * (0.92 + 0.16 * nz.r);
			nts.xy += wtex_n.xy * 0.28;
			rough = 0.9;
			if (h0 < 0.45) {
				float lap = fract(hy / 0.18);
				float d2 = clamp(1.5 - aa.y * 8.0, 0.0, 1.0);
				alb *= 1.0 - 0.22 * (1.0 - smoothstep(0.0, 0.12, lap)) * d2;
				nts.y += 0.35 * (1.0 - lap) * d2;
			}
		} else if (style < 6.5) {
			float ph = wm.x / 0.24 * 6.2831853;
			float d2 = clamp(1.5 - aa.x * 7.0, 0.0, 1.0);
			alb = wall * (0.84 + 0.28 * ctex.g) * (0.92 + 0.16 * nz.r);
			nts.x += 0.5 * cos(ph) * d2;
			alb *= 1.0 - 0.10 * (0.5 + 0.5 * sin(ph)) * d2;
			float plinth = 1.0 - smoothstep(1.1, 1.15, hy);
			alb = mix(alb, vec3(0.42, 0.42, 0.41) * (0.8 + 0.4 * ctex.g), plinth);
			nts.x *= 1.0 - plinth;
			float rust = smoothstep(0.66, 0.90, nzs.r) * smoothstep(0.40, 0.85, nz.g);
			alb = mix(alb, vec3(0.30, 0.16, 0.09), rust * 0.30);
			metal = 0.55 * (1.0 - plinth) * (1.0 - rust);
			rough = 0.5 + 0.3 * rust + 0.3 * plinth;
		} else {
			alb = wall * (0.78 + 0.40 * ctex.g) * (0.88 + 0.24 * nz.r);
			nts.xy += ctex_n.xy * 0.4;
			rough = 0.88;
		}

		// ---------- window layout ----------
		float glass = 0.0;
		float frame = 0.0;
		vec3 g_alb = vec3(0.0);
		vec3 g_emit = vec3(0.0);
		vec2 wlo = vec2(0.0);
		vec2 whi = vec2(0.0);
		vec2 wsz = vec2(0.0);
		float wrad = 0.0;
		float fw = 0.06;
		vec3 fcol = vec3(0.85);
		float fmetal = 0.0;
		vec2 panes = vec2(0.0);
		float room_kind = 0.0;
		float porthole = 0.0;
		float open_k = 0.0;
		if (!blank && !parapet) {
			if (style < 0.5) {
				wlo = vec2(0.04, ground ? 0.25 : 0.78);
				whi = vec2(W - 0.04, H - 0.07);
				fw = 0.0;
				panes = vec2(W > 2.9 ? 1.0 : 0.0, 0.0);
				fcol = h0 < 0.5 ? vec3(0.08, 0.09, 0.10) : vec3(0.55, 0.57, 0.60);
				fmetal = 0.85;
				room_kind = 1.0;
			} else if (style < 1.5) {
				float mx = h1 < 0.4 ? 0.14 : 0.48;
				wlo = vec2(mx, 0.85);
				whi = vec2(W - mx, H - 0.55);
				panes = vec2(1.0, 0.0);
				fcol = vec3(0.09, 0.10, 0.11);
				fmetal = 0.5;
				room_kind = 1.0;
			} else if (style < 2.5) {
				porthole = (!ground && h1 < 0.13) ? 1.0 : 0.0;
				float mx = 0.55 + 0.3 * h0;
				wlo = vec2(mx, 0.95);
				whi = vec2(W - mx, H - 0.68);
				wrad = 0.2;
				fcol = vec3(0.93, 0.93, 0.90);
				panes = vec2(0.0, 1.0);
			} else if (style < 3.5) {
				wlo = vec2(0.3, ground ? 0.55 : 0.12);
				whi = vec2(W - 0.3, H - (ground ? 0.7 : 0.5));
				panes = vec2(W > 3.4 ? 2.0 : 1.0, 0.0);
				fcol = h0 < 0.5 ? vec3(0.90) : vec3(0.10, 0.11, 0.12);
				room_kind = 0.0;
			} else if (style < 4.5) {
				float mx = 0.5 + 0.2 * h0;
				wlo = vec2(mx, 0.9);
				whi = vec2(W - mx, H - 0.55);
				panes = vec2(0.0, 1.0);
				fcol = vec3(0.88, 0.87, 0.84);
				float lintel = cov1(m.x, mx - 0.12, W - mx + 0.12, aa.x) * cov1(m.y, H - 0.55, H - 0.33, aa.y);
				float sill = cov1(m.x, mx - 0.10, W - mx + 0.10, aa.x) * cov1(m.y, 0.80, 0.9, aa.y);
				alb = mix(alb, vec3(0.74, 0.71, 0.66) * (0.85 + 0.3 * ctex.g), max(lintel, sill));
			} else if (style < 5.5) {
				float mx = min(0.75, W * 0.3);
				wlo = vec2(mx, 1.0);
				whi = vec2(W - mx, H - 0.65);
				panes = vec2(1.0, 0.0);
				fcol = vec3(0.92);
				if (h1 < 0.6) {
					float shut = max(cov1(m.x, mx - 0.44, mx, aa.x), cov1(m.x, W - mx, W - mx + 0.44, aa.x))
						* cov1(m.y, 1.0, H - 0.65, aa.y);
					vec3 shc = h0 < 0.5 ? vec3(0.08, 0.16, 0.22) : mix(hue_col(h1 * 3.0), vec3(0.5, 0.48, 0.44), 0.3) * 0.24;
					float lv = step(0.35, fract(m.y / 0.09));
					shc *= 0.75 + 0.25 * mix(0.5, lv, det);
					alb = mix(alb, shc, shut);
				}
			} else if (style < 6.5) {
				wlo = vec2(0.3, H - 1.7);
				whi = vec2(W - 0.3, H - 0.7);
				panes = vec2(max(floor(W / 0.9) - 1.0, 0.0), 1.0);
				fcol = vec3(0.12);
				room_kind = 1.0;
			} else {
				wlo = vec2(0.25, 1.1);
				whi = vec2(W - 0.25, H - 0.35);
				room_kind = 3.0;
				open_k = 1.0;
				fcol = vec3(0.20, 0.21, 0.22);
			}
			if (ground && storefront && !blank && style > 0.5) {
				float fy = H - 0.95;
				wlo = vec2(0.22, 0.5);
				whi = vec2(W - 0.22, fy - 0.07);
				wrad = 0.0;
				fw = 0.07;
				fcol = vec3(0.06, 0.065, 0.07);
				fmetal = 0.6;
				panes = vec2(0.0);
				porthole = 0.0;
				room_kind = 2.0;
				float fas = cov1(m.y, fy, H + 1.0, aa.y);
				alb = mix(alb, hue_col(h1) * 0.42 + 0.03, fas);
				metal *= 1.0 - fas;
				rough = mix(rough, 0.6, fas);
				nts = mix(nts, vec3(0.0, 0.0, 1.0), fas);
				float bulk = 1.0 - cov1(m.y, 0.5, H + 1.0, aa.y);
				alb = mix(alb, vec3(0.10, 0.10, 0.11) * (0.8 + 0.4 * ctex.g), bulk);
			}
			if (dtype > 1.5) {
				// a transom window above a solid door (none over a garage door)
				wlo = vec2(W * 0.5 - dh.x - 0.05, dh.y + 0.25);
				whi = vec2(W * 0.5 + dh.x + 0.05, max(whi.y, wlo.y + 0.4));
				porthole = 0.0;
				if (dtype > 3.5) {
					wlo = vec2(0.0);
					whi = vec2(0.0);
				}
			}
			wsz = whi - wlo;
			if (wsz.x > 0.25 && wsz.y > 0.25) {
				float d = sd_rbox(m, (wlo + whi) * 0.5, wsz * 0.5, wrad);
				if (porthole > 0.5) {
					d = length(m - vec2(W * 0.5, H * 0.55)) - 0.5;
				}
				float g = clamp(0.5 - (d + fw) / aaw, 0.0, 1.0);
				float fr = clamp(0.5 - d / aaw, 0.0, 1.0) - g;
				float mull = 0.0;
				if (porthole < 0.5) {
					if (panes.x > 0.5) {
						float px = (m.x - wlo.x) / wsz.x * (panes.x + 1.0);
						float dv = abs(fract(px + 0.5) - 0.5) * wsz.x / (panes.x + 1.0);
						mull = max(mull, clamp(0.5 - (dv - 0.028) / aaw, 0.0, 1.0));
					}
					if (panes.y > 0.5) {
						float py = (m.y - wlo.y) / wsz.y * (panes.y + 1.0);
						float dv2 = abs(fract(py + 0.5) - 0.5) * wsz.y / (panes.y + 1.0);
						mull = max(mull, clamp(0.5 - (dv2 - 0.028) / aaw, 0.0, 1.0));
					}
				}
				if (open_k > 0.5) {
					float cab = cov1(m.y, 1.16, 1.20, aa.y) + cov1(m.y, 1.40, 1.44, aa.y) + cov1(m.y, 1.64, 1.68, aa.y);
					mull = max(mull, cab);
				}
				fr += g * mull;
				g *= 1.0 - mull;
				glass = g;
				frame = fr;
			}
		}

		// ---------- glazing: door glass joins the window mask so it is shaded as one pane ----------
		if (dtype > 0.5 && dtype < 1.5) {
			glass = max(glass, door_in);
		} else if (dtype > 1.5 && dtype < 2.5) {
			glass = max(glass, clamp(0.5 - sd_rbox(m, vec2(W * 0.5, 1.72), vec2(0.24, 0.24), 0.0) / aaw, 0.0, 1.0));
		}
		if (glass > 0.002) {
			vec3 lc = window_light(room_kind, wid, seed);
			vec3 v = vec3(dot(wv, wt), dot(wv, wb), -dot(wv, wnrm));
			vec2 rp = m;
			vec2 rs = UV2;
			if (room_kind > 1.5 && room_kind < 2.5) {
				// shops are open-plan: one room runs the whole length of the frontage, so a view
				// along the street looks past the shelves instead of into a bay's side wall
				rp.x = UV.x * UV2.x + 50000.0;
				rs.x = 100000.0;
			}
			vec3 ge = room_shade(rp, v, rs, room_kind, wid, aaw) * lc;
			ge *= 1.0 - 0.5 * smoothstep(whi.y - 0.28, whi.y, m.y) * (1.0 - open_k);
			float cover = 0.0;
			vec3 cc = vec3(0.6);
			if (room_kind < 0.5 && open_k < 0.5 && dtype < 0.5) {
				float ch = hash21(wid + 11.0);
				if (ch < 0.52) {
					float cw = (0.14 + 0.30 * hash21(wid + 12.0)) * wsz.x;
					float c0 = cov1(m.x, wlo.x, wlo.x + cw, aa.x);
					float c1 = cov1(m.x, whi.x - cw, whi.x, aa.x);
					float pick = hash21(wid + 13.0);
					cover = pick < 0.55 ? max(c0, c1) : (pick < 0.78 ? c0 : c1);
					vec3 r = hash32(wid + 16.0);
					cc = mix(vec3(0.66, 0.62, 0.54), vec3(0.22 + 0.32 * r.x, 0.16 + 0.26 * r.y, 0.14 + 0.26 * r.z), step(0.62, r.x));
					cc *= 0.74 + 0.26 * mix(1.0, sin((m.x - wlo.x) * 52.0), det);
				} else if (ch < 0.74) {
					float bf = 0.2 + 0.8 * hash21(wid + 14.0);
					cover = cov1(m.y, whi.y - bf * wsz.y, whi.y, aa.y);
					cc = vec3(0.60, 0.58, 0.53) * (0.82 + 0.18 * mix(1.0, step(0.5, fract(m.y * 13.0)), det));
				}
			}
			// bare pane: interior seen through the glass + the mirrored city; covered: a lit fabric
			float fr_ = open_k > 0.5 ? 0.0 : f0 + (1.0 - f0) * fres5;
			vec3 tint = style < 0.5 ? mix(vec3(1.0), wall * 1.6 + 0.1, 0.55) : vec3(1.0);
			vec3 bare = ge * (1.0 - fr_) + refl * tint * fr_;
			vec3 cov_e = lc * cc * 0.40 + refl * tint * fr_ * 0.4;
			g_alb = cc * 0.70 * cover;
			g_emit = mix(bare, cov_e, cover);
		}
		if (style < 0.5) {
			// spandrel: opaque tinted glass, cleared where a door reaches the floor
			float spn = (1.0 - cov1(m.y, wlo.y, whi.y, aa.y)) * (1.0 - door_in);
			vec3 tint = wall * 0.55 + 0.02;
			alb = mix(wall * 0.45, tint * 0.10, spn);
			metal = mix(metal, 0.0, spn);
			rough = mix(rough, 1.0, spn);
			spec = mix(spec, 0.0, spn);
			emit = spn * refl * (0.34 + 0.66 * fres5) * mix(vec3(1.0), tint * 2.0, 0.6);
		}

		// ---------- doors ----------
		if (dtype > 0.5) {
			float dfr = clamp(0.5 - (abs(dd) - 0.04) / aaw, 0.0, 1.0);
			if (dtype < 1.5) {
				frame = max(frame * (1.0 - door_in), dfr);
				float leaf = cov1(m.x, W * 0.5 - 0.012, W * 0.5 + 0.012, aa.x) * door_in * step(m.y, dh.y - 0.05);
				frame = max(frame, leaf);
				float hdl = clamp(0.5 - sd_rbox(m, vec2(W * 0.5 + 0.10, 1.05), vec2(0.016, 0.15), 0.0) / aaw, 0.0, 1.0) * door_in;
				frame = max(frame, hdl);
			} else {
				glass *= 1.0 - door_in;
				frame = max(frame * (1.0 - door_in), dfr);
				vec3 dc;
				float dr = 0.55;
				if (dtype < 2.5) {
					dc = h0 < 0.5 ? vec3(0.16, 0.09, 0.05) : hue_col(h1 + 0.5) * 0.24 + 0.02;
					float pn = sd_rbox(m, vec2(W * 0.5, 0.55), vec2(0.36, 0.42), 0.0);
					dc *= 1.0 - 0.3 * (1.0 - smoothstep(0.0, 0.03, abs(pn)));
					dr = 0.4;
				} else if (dtype < 3.5) {
					dc = h1 < 0.5 ? vec3(0.62, 0.64, 0.66) : vec3(0.20, 0.34, 0.50);
					float sl = fract(m.y / 0.28);
					float d2 = clamp(1.5 - aa.y * 5.0, 0.0, 1.0);
					dc *= 1.0 - 0.25 * (1.0 - smoothstep(0.0, 0.14, sl)) * d2;
					nts.y += 0.4 * cos(sl * 6.2831853) * d2 * door_in;
					dr = 0.45;
				} else {
					dc = vec3(0.86, 0.86, 0.84);
					float gr = 1.0 - cov1(fract(m.y / 0.45), 0.0, 0.05, aa.y / 0.45);
					dc *= 1.0 - 0.4 * gr;
					dr = 0.5;
				}
				alb = mix(alb, dc, door_in);
				rough = mix(rough, dr, door_in);
				metal *= 1.0 - door_in;
				if (style > 4.5 && style < 5.5 && dtype < 2.5) {
					float stp = cov1(m.x, W * 0.5 - 0.8, W * 0.5 + 0.8, aa.x) * cov1(m.y, 0.0, 0.16, aa.y);
					alb = mix(alb, vec3(0.60, 0.59, 0.57), stp);
				}
			}
		}

		// ---------- weathering ----------
		alb *= mix(1.0, 0.70 + 0.5 * nzs.g, 0.55 * (1.0 - glass) * (1.0 - frame));
		float edge = min(UV.x, max(n_bays - UV.x, 0.0)) * W;
		float ao = mix(0.70, 1.0, smoothstep(0.0, 0.55, edge));
		if (ground) {
			ao *= mix(0.78, 1.0, smoothstep(0.0, 0.9, m.y));
		}
		alb *= ao;

		// ---------- compose ----------
		alb = mix(alb, fcol, frame);
		rough = mix(rough, 0.45, frame);
		metal = mix(metal, fmetal, frame);
		spec = mix(spec, 0.5, frame);
		alb = mix(alb, g_alb, glass);
		emit = mix(emit, g_emit, glass);
		rough = mix(rough, 1.0, glass);
		metal = mix(metal, 0.0, glass);
		spec = mix(spec, 0.0, glass);
		nts.xy += jit * glass;
		float wet = nt_wet * (1.0 - glass) * (1.0 - frame);
		alb *= mix(1.0, 0.80, wet);
		rough = mix(rough, rough * 0.55, wet);
	} else if (style < 7.5) {
		// ---------- flat roof (UV = metres) ----------
		float rs = hash21(vec2(seed * 19.0, 7.0));
		vec3 base = rs < 0.4 ? vec3(0.30, 0.30, 0.31) : (rs < 0.75 ? vec3(0.60, 0.59, 0.56) : vec3(0.13, 0.13, 0.14));
		alb = base * (0.72 + 0.56 * ctex.g) * (0.80 + 0.40 * nz.r);
		nts.xy += ctex_n.xy * 0.5;
		float seam = cov1(fract(UV.x / 2.4), 0.0, 0.02, aa.x / 2.4) * step(0.4, rs);
		alb *= 1.0 - 0.3 * seam;
		rough = 0.92;
		spec = 0.3;
		if (extra) {
			float rr = length(UV);
			float rad = min(UV2.x, UV2.y) * 0.40;
			float pad = 1.0 - smoothstep(rad - 0.45, rad - 0.35, rr);
			float ring = cov1(rr, rad - 0.35, rad, aaw);
			float hh = cov1(abs(UV.x), 0.55, 0.85, aa.x) * cov1(abs(UV.y), 0.0, 1.1, aa.y)
				+ cov1(abs(UV.x), 0.0, 0.85, aa.x) * cov1(abs(UV.y), 0.12, 0.42, aa.y);
			alb = mix(alb, vec3(0.20, 0.21, 0.23), pad);
			alb = mix(alb, vec3(0.90, 0.70, 0.08), ring);
			alb = mix(alb, vec3(0.92), clamp(hh, 0.0, 1.0));
		}
		float puddle = smoothstep(0.52, 0.68, nz.g * 0.7 + nzs.b * 0.3) * nt_wet;
		alb *= mix(1.0, 0.6, nt_wet);
		rough = mix(rough, 0.04, puddle);
	} else if (style < 8.5) {
		// ---------- plain concrete ----------
		alb = wall * (0.78 + 0.40 * ctex.g) * (0.88 + 0.24 * nz.r);
		nts.xy += ctex_n.xy * 0.4;
		float jx = cov1(fract(UV.x / 3.0 + 0.5), 0.0, 0.012, aa.x / 3.0);
		float jy = cov1(fract(UV.y / 3.0 + 0.5), 0.0, 0.012, aa.y / 3.0);
		alb *= 1.0 - 0.4 * max(jx, jy);
		alb *= mix(1.0, 0.72 + 0.5 * nzs.g, 0.5 * (1.0 - abs(wnrm.y)));
		rough = 0.86;
		alb *= mix(1.0, 0.75, nt_wet);
		rough = mix(rough, 0.4, nt_wet);
	} else if (style < 9.5) {
		// ---------- painted metal, optional louvres ----------
		alb = wall * (0.85 + 0.30 * ctex.g);
		metal = 0.75;
		rough = 0.42;
		if (extra) {
			float sl = fract(UV.y / 0.14);
			float d2 = clamp(1.4 - aa.y * 9.0, 0.0, 1.0);
			alb *= mix(1.0, mix(0.30, 1.0, step(0.4, sl)), d2);
			nts.y += 0.5 * cos(sl * 6.2831853) * d2;
			rough = 0.55;
		}
	} else if (style < 10.5) {
		// ---------- awning ----------
		float st = step(0.5, fract(UV.x / 0.55));
		alb = mix(wall, vec3(0.90, 0.89, 0.86), st * step(0.25, hash21(vec2(seed * 31.0, 2.0))));
		alb *= 0.85 + 0.25 * wtex.g;
		rough = 0.95;
		spec = 0.2;
	} else if (style < 11.5) {
		// ---------- neon tube (UV2 = seed, mode: 0 steady, 1 flicker, 2 beacon) ----------
		float mode = UV2.y;
		float on = 1.0;
		if (mode > 0.5 && mode < 1.5) {
			float fl = hash21(vec2(floor(TIME * 13.0), UV2.x * 91.0));
			on = fl < 0.10 ? 0.12 : 1.0;
			on *= 0.93 + 0.07 * sin(TIME * 55.0 + UV2.x * 40.0);
		} else if (mode > 1.5 && mode < 2.5) {
			on = smoothstep(0.2, 0.5, sin(TIME * 2.4 + UV2.x * 6.2831853));
		}
		alb = mix(vec3(0.80), wall, 0.55) * mix(1.0, 0.25, nt_night);
		emit = wall * mix(0.30, 4.5, nt_night) * on;
		rough = 0.3;
	} else if (style < 13.5) {
		// ---------- roof tiles ----------
		vec2 t = UV / vec2(0.24, 0.36);
		float row = floor(t.y);
		t.x += 0.5 * mod(row, 2.0);
		vec2 tf = fract(t);
		float d2 = clamp(1.5 - aaw * 5.0, 0.0, 1.0);
		float th = hash21(floor(t) + seed * 17.0);
		alb = wall * (0.72 + 0.5 * mix(0.5, th, d2)) * (0.85 + 0.3 * wtex.g);
		alb *= mix(1.0, mix(0.55, 1.0, smoothstep(0.0, 0.2, tf.y)), d2);
		nts.x += 0.75 * cos(tf.x * 3.14159265) * d2;
		nts.y += 0.25 * (1.0 - smoothstep(0.0, 0.2, tf.y)) * d2;
		alb *= mix(1.0, 0.78 + 0.4 * nzs.g, 0.5);
		rough = 0.85;
		alb *= mix(1.0, 0.7, nt_wet);
		rough = mix(rough, 0.35, nt_wet);
	} else {
		// ---------- balcony railing (UV in metres, UV2.y = height) ----------
		float top = cov1(UV.y, UV2.y - 0.07, UV2.y + 1.0, aa.y);
		float post = cov1(fract(UV.x / 1.5 + 0.5), 0.0, 0.03, aa.x / 1.5);
		float fr = max(top, post);
		alb = mix(vec3(0.05, 0.09, 0.10), vec3(0.60, 0.62, 0.64), fr);
		metal = mix(0.25, 0.9, fr);
		rough = mix(0.07, 0.35, fr);
		spec = mix(0.9, 0.5, fr);
	}

	vec3 nw = normalize(wt * nts.x + wb * nts.y + wnrm * nts.z);
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	ALBEDO = alb;
	ROUGHNESS = clamp(rough, 0.03, 1.0);
	METALLIC = clamp(metal, 0.0, 1.0);
	SPECULAR = clamp(spec, 0.0, 1.0);
	EMISSION = emit + alb * street_light(wpos, wnrm) * 1.0;
}
