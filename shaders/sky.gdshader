shader_type sky;
// Procedural sky: gradient atmosphere, sun, moon, stars and lit clouds.
// All colour uniforms are linear.

uniform vec3 zenith_color = vec3(0.10, 0.30, 0.78);
uniform vec3 horizon_color = vec3(0.56, 0.76, 0.96);
uniform vec3 ground_color = vec3(0.05, 0.06, 0.08);
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 sun_color = vec3(1.0);
uniform float sun_disk = 1.0;
uniform vec3 glow_color = vec3(1.0, 0.8, 0.6);
uniform float glow_strength = 1.0;
uniform vec3 moon_dir = vec3(0.0, -1.0, 0.0);
uniform vec3 moon_color = vec3(0.75, 0.82, 1.0);
uniform float night = 0.0;
uniform float star_rotate = 0.0;
uniform float cloud_cover = 0.42;
uniform float cloud_opacity = 0.95;
uniform vec3 cloud_lit = vec3(1.0);
uniform vec3 cloud_dark = vec3(0.6, 0.66, 0.76);
uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;

float hash31(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

float cloud_noise(vec2 uv) {
	float n = texture(noise_tex, uv).r * 0.66;
	n += texture(noise_tex, uv * 3.1 + vec2(0.37, 0.11)).r * 0.24;
	n += texture(noise_tex, uv * 7.3 + vec2(0.71, 0.53)).b * 0.10;
	return n;
}

void sky() {
	vec3 d = normalize(EYEDIR);
	float h = max(d.y, 0.0);
	vec3 sdir = normalize(sun_dir);
	float sd = max(dot(d, sdir), 0.0);
	vec3 col = mix(zenith_color, horizon_color, pow(1.0 - h, 4.0));

	// warm scattering around the sun, strongest near the horizon
	float low = exp(-h * 5.0);
	col += glow_color * glow_strength * (pow(sd, 3.0) * 0.12 * (0.35 + low) + pow(sd, 24.0) * 0.25 + pow(sd, 220.0) * 0.6);

	// sun disc (background only; the cubemap gets the glow above)
	if (!AT_CUBEMAP_PASS) {
		float disc = smoothstep(0.99985, 0.99990, dot(d, sdir));
		col += sun_color * sun_disk * disc * 25.0;
	}

	// stars
	if (night > 0.01 && d.y > -0.05) {
		float ca = cos(star_rotate);
		float sa = sin(star_rotate);
		vec3 s3 = vec3(d.x * ca - d.z * sa, d.y, d.x * sa + d.z * ca);
		vec3 p = s3 * 260.0;
		vec3 ip = floor(p);
		vec3 fp = fract(p) - 0.5;
		float rnd = hash31(ip);
		float star = step(0.9945, rnd) * (1.0 - smoothstep(0.05, 0.42, length(fp)));
		float tw = 0.65 + 0.35 * sin(TIME * (1.5 + rnd * 40.0) + rnd * 300.0);
		vec3 scol = mix(vec3(0.75, 0.85, 1.0), vec3(1.0, 0.9, 0.75), fract(rnd * 91.7));
		col += scol * star * tw * night * 1.8 * smoothstep(-0.02, 0.25, d.y);
	}

	// moon
	vec3 mdir = normalize(moon_dir);
	float md = dot(d, mdir);
	if (night > 0.01 && md > 0.995) {
		vec3 mx = normalize(cross(vec3(0.0, 1.0, 0.0), mdir));
		vec3 my = cross(mdir, mx);
		vec2 mp = vec2(dot(d, mx), dot(d, my)) / 0.035;
		float r = length(mp);
		float disc = 1.0 - smoothstep(0.94, 1.0, r);
		float crat = texture(noise_tex, mp * 0.23 + 0.5).r * 0.6 + texture(noise_tex, mp * 0.71 + 0.2).g * 0.4;
		float shade = 0.7 + 0.3 * crat;
		float phase = 1.0 - smoothstep(0.75, 1.05, length(mp - vec2(0.55, 0.25)));
		col = mix(col, moon_color * shade * (0.12 + 1.7 * phase), disc * night);
	}
	col += moon_color * pow(max(md, 0.0), 900.0) * 0.2 * night;

	// clouds
	if (d.y > 0.0) {
		vec2 uv = d.xz / (d.y + 0.10) * 0.085 + vec2(TIME * 0.0016, TIME * 0.0006);
		float n = cloud_noise(uv);
		float edge0 = 1.0 - cloud_cover;
		float dens = smoothstep(edge0 - 0.06, edge0 + 0.17, n);
		vec2 to_sun = normalize(sdir.xz + vec2(0.0001)) * 0.018;
		float n2 = cloud_noise(uv + to_sun);
		float lit = clamp(0.5 + (n - n2) * 7.0, 0.0, 1.0);
		vec3 cc = mix(cloud_dark, cloud_lit, lit);
		cc *= mix(1.0, 0.8, smoothstep(edge0 + 0.08, edge0 + 0.3, n));
		cc += glow_color * glow_strength * pow(sd, 10.0) * (1.0 - dens) * 0.5;
		float ci = smoothstep(0.55, 0.9, texture(noise_tex, uv * 0.45 + vec2(TIME * 0.001, 0.0)).g);
		float fade = smoothstep(0.0, 0.16, d.y);
		col = mix(col, cloud_lit * 0.85 + glow_color * glow_strength * 0.12 * pow(sd, 3.0), ci * 0.3 * fade);
		col = mix(col, cc, dens * fade * cloud_opacity);
	}

	if (d.y < 0.0) {
		col = mix(col, ground_color, 1.0 - smoothstep(-0.3, 0.0, d.y));
	}
	COLOR = col;
}
