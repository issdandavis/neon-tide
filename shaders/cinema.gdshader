shader_type spatial;
render_mode unshaded, cull_back;
// The screen of the Marina Azul drive-in: a looping trailer in five scenes (title, sunset drive,
// city night, two adverts), cross-faded like film. p is the place on the screen, y up.

global uniform float nt_night;

uniform sampler2D title_tex : source_color, filter_linear, repeat_disable;
uniform sampler2D slide_a : source_color, filter_linear, repeat_disable;
uniform sampler2D slide_b : source_color, filter_linear, repeat_disable;
uniform float scene_time = 8.0;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

vec3 scene_title(vec2 p, float t) {
	vec3 col = mix(vec3(0.03, 0.01, 0.08), vec3(0.12, 0.02, 0.20), p.y);
	float hz = 0.36;
	col += vec3(1.0, 0.22, 0.55) * 0.35 * exp(-abs(p.y - hz) * 9.0);
	if (p.y < hz) {
		// a road running to the horizon
		float z = 1.0 / (hz - p.y + 0.012);
		float x = (p.x - 0.5) * z;
		float w = 0.004 * z;
		float edge = 1.0 - smoothstep(0.0, w, abs(abs(x) - 0.62));
		float dash = step(0.5, fract(z * 0.45 - t * 1.4));
		float mid = (1.0 - smoothstep(0.0, w, abs(x))) * dash;
		col = vec3(0.025, 0.01, 0.06) + vec3(1.0, 0.30, 0.62) * (edge * 0.9 + mid);
	}
	// the lettering: NEON TIDE, four to one, across the middle
	vec2 q = vec2((p.x - 0.10) / 0.80, (p.y - 0.42) / 0.356);
	if (q.x > 0.0 && q.x < 1.0 && q.y > 0.0 && q.y < 1.0) {
		float a = texture(title_tex, vec2(q.x, 1.0 - q.y)).a;
		vec3 ink = mix(vec3(0.25, 0.95, 1.0), vec3(1.0, 0.30, 0.62), q.x);
		ink *= 1.25 + 0.25 * sin(t * 5.0 + q.x * 9.0);
		col = mix(col, ink, a);
	}
	return col;
}

vec3 scene_sunset(vec2 p, float t) {
	float hz = 0.40;
	vec3 sky = mix(vec3(1.0, 0.50, 0.42), vec3(0.10, 0.03, 0.26), smoothstep(hz, 1.0, p.y));
	vec2 g = floor(p * vec2(72.0, 40.0));
	float star = step(0.988, hash(g)) * smoothstep(0.55, 0.9, p.y);
	sky += vec3(star) * (0.5 + 0.5 * sin(t * 3.0 + hash(g + 3.0) * 6.283));
	// the striped sun
	vec2 c = vec2(0.5, hz + 0.13);
	float d = length((p - c) * vec2(1.778, 1.0));
	float sun = 1.0 - smoothstep(0.245, 0.255, d);
	float band = step(0.45, fract((p.y - hz) * 26.0 - t * 0.35));
	float cut = p.y < c.y ? mix(band, 1.0, smoothstep(hz, c.y, p.y)) : 1.0;
	vec3 suncol = mix(vec3(1.0, 0.22, 0.55), vec3(1.0, 0.86, 0.32), smoothstep(hz, c.y + 0.25, p.y));
	sky = mix(sky, suncol, sun * cut);
	// hills
	float hill = hz + 0.05 * (0.5 + 0.5 * sin(p.x * 7.0 + 1.3)) * (0.55 + 0.45 * sin(p.x * 19.0 + 0.4));
	vec3 col = p.y > hill ? sky : vec3(0.05, 0.01, 0.11);
	if (p.y < hz) {
		// the grid floor
		float z = 1.0 / (hz - p.y + 0.004);
		float x = (p.x - 0.5) * z;
		float lx = abs(fract(x * 0.9) - 0.5);
		float lz = abs(fract(z * 0.55 - t * 1.6) - 0.5);
		float fade = smoothstep(0.0, 0.10, hz - p.y);
		float line = max(1.0 - smoothstep(0.0, 0.005, lx / (0.9 * z)), 1.0 - smoothstep(0.0, 0.07, lz));
		col = vec3(0.04, 0.01, 0.10) + vec3(1.0, 0.25, 0.75) * line * fade;
	}
	return col;
}

vec3 scene_city(vec2 p, float t) {
	vec3 col = mix(vec3(0.10, 0.05, 0.22), vec3(0.01, 0.01, 0.06), smoothstep(0.2, 1.0, p.y));
	float m = 1.0 - smoothstep(0.07, 0.075, length((p - vec2(0.78, 0.80)) * vec2(1.778, 1.0)));
	col = mix(col, vec3(0.98, 0.95, 0.82), m);
	// the blimp
	vec2 bc = vec2(fract(t * 0.03 + 0.3) * 1.4 - 0.2, 0.72);
	float bl = 1.0 - smoothstep(0.85, 1.0, length((p - bc) * vec2(1.778 / 0.075, 1.0 / 0.028)));
	col = mix(col, mix(vec3(0.75, 0.78, 0.85), vec3(1.0, 0.30, 0.60), step(abs(p.y - bc.y), 0.006)), bl);
	// two rows of towers, the far one first
	for (int layer = 0; layer < 2; layer++) {
		float fl = float(layer);
		float n = 26.0 - fl * 12.0;
		float x = p.x * n + t * (0.10 + fl * 0.16) + fl * 7.3;
		float id = floor(x);
		float fx = fract(x);
		float h = (0.20 + 0.34 * hash(vec2(id, fl + 1.0))) * (0.8 + 0.4 * fl);
		if (p.y < h) {
			vec3 wall = mix(vec3(0.035, 0.035, 0.09), vec3(0.012, 0.012, 0.04), fl);
			vec2 w = vec2(fx * 5.0, p.y * 46.0);
			vec2 wid = floor(w);
			float lit = step(0.55, hash(wid + vec2(id * 3.1, fl * 17.0)));
			float wx = step(0.25, fract(w.x)) * step(fract(w.x), 0.75);
			float wy = step(0.3, fract(w.y)) * step(fract(w.y), 0.8);
			vec3 wcol = mix(vec3(1.0, 0.82, 0.45), vec3(0.45, 0.9, 1.0), step(0.8, hash(wid + 5.0 + id)));
			col = wall + wcol * lit * wx * wy * 0.9 * step(fx, 0.86);
		}
	}
	return col;
}

vec3 slide(sampler2D tex, vec2 p, float t) {
	float z = 1.05 + 0.06 * t / scene_time;
	vec2 uv = (vec2(p.x, 1.0 - p.y) - 0.5) / z + 0.5;
	return texture(tex, clamp(uv, 0.0, 1.0)).rgb;
}

void fragment() {
	vec2 p = vec2(UV.x, 1.0 - UV.y);
	float tt = mod(TIME, scene_time * 5.0);
	float idx = floor(tt / scene_time);
	float local = tt - idx * scene_time;
	float f = smoothstep(scene_time - 0.7, scene_time, local);
	vec3 a;
	vec3 b;
	if (idx < 0.5) {
		a = scene_title(p, local);
		b = scene_sunset(p, 0.0);
	} else if (idx < 1.5) {
		a = scene_sunset(p, local);
		b = scene_city(p, 0.0);
	} else if (idx < 2.5) {
		a = scene_city(p, local);
		b = slide(slide_a, p, local);
	} else if (idx < 3.5) {
		a = slide(slide_a, p, local);
		b = slide(slide_b, p, 0.0);
	} else {
		a = slide(slide_b, p, local);
		b = scene_title(p, 0.0);
	}
	vec3 col = mix(a, b, f);
	// film: scan lines, flicker, vignette
	col *= 0.93 + 0.07 * sin(UV.y * 420.0);
	col *= 0.96 + 0.04 * sin(TIME * 41.0);
	vec2 v = UV - 0.5;
	col *= 1.0 - 0.9 * dot(v, v);
	ALBEDO = col * mix(0.85, 2.3, nt_night);
}
