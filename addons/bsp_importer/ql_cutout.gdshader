shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled;
#include "res://addons/bsp_importer/ql_common.gdshaderinc"
#include "res://addons/bsp_importer/ql_dynlight.gdshaderinc"

void fragment() {
	vec2 uv = ql_uv(UV);
	vec4 t = ql_base(uv);
	EMISSION = ql_light(t.rgb, UV, UV2, COLOR.rgb);
	ALBEDO = t.rgb;
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
}
