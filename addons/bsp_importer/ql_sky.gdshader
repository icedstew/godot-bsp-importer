shader_type sky;
// Quake 3 sky: optional skybox cubemap (skyparms <box>) and up to two scrolling cloud layers.

uniform sampler2D face0 : source_color, filter_linear, repeat_disable;   // +X  (Q3 ft)
uniform sampler2D face1 : source_color, filter_linear, repeat_disable;   // -X  (bk)
uniform sampler2D face2 : source_color, filter_linear, repeat_disable;   // +Y  (up)
uniform sampler2D face3 : source_color, filter_linear, repeat_disable;   // -Y  (dn)
uniform sampler2D face4 : source_color, filter_linear, repeat_disable;   // +Z  (rt)
uniform sampler2D face5 : source_color, filter_linear, repeat_disable;   // -Z  (lf)
uniform bool use_box = false;
uniform sampler2D cloud1 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D cloud2 : source_color, filter_linear_mipmap, repeat_enable;
uniform bool use_cloud1 = false;
uniform bool use_cloud2 = false;
uniform vec2 c1_scale = vec2(1.0);
uniform vec2 c1_scroll = vec2(0.0);
uniform vec2 c2_scale = vec2(1.0);
uniform vec2 c2_scroll = vec2(0.0);
uniform vec3 horizon_color : source_color = vec3(0.12, 0.13, 0.18);

// Standard cube-map face selection; the per-face flips below match Q3's image orientation.
vec3 box_color(vec3 d) {
	vec3 a = abs(d);
	vec2 uv;
	if (a.x >= a.y && a.x >= a.z) {
		if (d.x > 0.0) { uv = vec2(-d.z, -d.y) / a.x; return texture(face0, uv * 0.5 + 0.5).rgb; }
		uv = vec2(d.z, -d.y) / a.x; return texture(face1, uv * 0.5 + 0.5).rgb;
	} else if (a.y >= a.z) {
		if (d.y > 0.0) { uv = vec2(d.z, d.x) / a.y; return texture(face2, uv * 0.5 + 0.5).rgb; }
		uv = vec2(d.z, -d.x) / a.y; return texture(face3, uv * 0.5 + 0.5).rgb;
	}
	if (d.z > 0.0) { uv = vec2(d.x, -d.y) / a.z; return texture(face4, uv * 0.5 + 0.5).rgb; }
	uv = vec2(-d.x, -d.y) / a.z; return texture(face5, uv * 0.5 + 0.5).rgb;
}

void sky() {
	vec3 d = EYEDIR;
	vec3 col = horizon_color;
	if (use_box) {
		col = box_color(d);
	}
	if (use_cloud1) {
		// Cloud dome: project onto a plane above the viewer, flattening toward the horizon.
		vec2 p = d.xz / (max(d.y, 0.0) + 0.3) * 0.5;
		vec3 c = texture(cloud1, p * c1_scale + c1_scroll * TIME).rgb;
		if (use_cloud2) {
			c += texture(cloud2, p * c2_scale + c2_scroll * TIME).rgb;
		}
		col = mix(horizon_color, c, smoothstep(-0.02, 0.2, d.y));
	}
	COLOR = col;
}
