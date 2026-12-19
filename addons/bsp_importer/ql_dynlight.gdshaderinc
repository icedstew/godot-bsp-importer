// Dynamic-light response for the otherwise baked/unlit ql_* surface shaders: omni/spot lights (railgun
// hits, rocket flashes, ...) add on top of the lightmapped EMISSION. Sun and ambient are skipped (already baked).
void light() {
	if (!LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += clamp(dot(NORMAL, LIGHT), 0.0, 1.0) * ATTENUATION * LIGHT_COLOR / PI;
	}
}
