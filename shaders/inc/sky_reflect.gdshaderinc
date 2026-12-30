// Shared analytic sky reflection for glass, water and other shiny surfaces.
// The engine's reflection probe only contains the sky, so near the horizon we blend in
// a procedural skyline (sunlit facades by day, scattered lit windows by night) and below
// the horizon a street colour.
// Requires a cloud noise texture (assets/textures/cloud_noise.png) passed in.

global uniform vec3 nt_sky_zen;
global uniform vec3 nt_sky_hor;
global uniform vec3 nt_sun_dir;
global uniform vec3 nt_sun_col;
global uniform vec3 nt_cloud_lit;
#ifndef NT_NIGHT_DECLARED
#define NT_NIGHT_DECLARED
global uniform float nt_night;
#endif

float sr_hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Colour seen along the world-space direction r (need not be normalised).
vec3 sky_reflect(vec3 r, sampler2D cloud_tex) {
	r = normalize(r);
	float h = max(r.y, 0.0);
	vec3 col = mix(nt_sky_hor, nt_sky_zen, pow(1.0 - h, 4.0));
	vec2 cuv = r.xz / (h + 0.10) * 0.085 + vec2(TIME * 0.0016, TIME * 0.0006);
	float n = texture(cloud_tex, cuv).r * 0.66 + texture(cloud_tex, cuv * 3.1 + vec2(0.37, 0.11)).r * 0.24;
	float dens = smoothstep(0.52, 0.75, n) * smoothstep(0.0, 0.16, r.y);
	col = mix(col, nt_cloud_lit * 0.9, dens * 0.9);
	float sd = max(dot(r, nt_sun_dir), 0.0);
	col += nt_sun_col * (pow(sd, 24.0) * 0.25 + pow(sd, 900.0) * 12.0);
	// skyline
	float az = atan(r.z, r.x);
	float ca = floor(az * 28.0);
	float cb = floor(az * 90.0 + 13.0);
	float bh = max(0.04 + 0.26 * sr_hash21(vec2(ca, 3.0)) * step(0.3, sr_hash21(vec2(ca, 9.0))), 0.02 + 0.10 * sr_hash21(vec2(cb, 7.0)));
	float city = 1.0 - smoothstep(bh - 0.012, bh + 0.012, r.y);
	vec2 sh = normalize(nt_sun_dir.xz + vec2(0.0001));
	float sunlit = max(dot(-normalize(r.xz + vec2(0.0001)), sh), 0.0);
	vec3 bcol = mix(vec3(0.20, 0.21, 0.24), vec3(0.42, 0.40, 0.36), sr_hash21(vec2(ca, 5.0)));
	vec3 day_c = bcol * (0.25 * (0.6 + 0.8 * nt_sky_hor) + 0.55 * sunlit * nt_sun_col);
	vec2 wi = floor(vec2(az * 420.0, r.y * 300.0));
	float wl = step(0.86, sr_hash21(wi)) * step(0.0, r.y);
	vec3 night_c = vec3(0.010, 0.012, 0.018) + wl * mix(vec3(1.0, 0.75, 0.45), vec3(0.7, 0.85, 1.0), sr_hash21(wi + 3.0)) * 0.35;
	vec3 ccol = mix(day_c, night_c, nt_night);
	// below the horizon: streets and pavements
	vec3 street = vec3(0.20, 0.20, 0.21) * (0.10 + 0.35 * nt_sky_hor + 0.25 * nt_sun_col) + nt_night * vec3(0.05, 0.03, 0.012);
	ccol = mix(street, ccol, smoothstep(-0.30, -0.02, r.y));
	return mix(col, ccol, city);
}
