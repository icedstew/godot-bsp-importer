shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;
#include "res://addons/bsp_importer/ql_common.gdshaderinc"

void fragment() {
	vec2 uv = ql_uv(UV);
	vec4 t = ql_base(uv);
	ALBEDO = ql_light(t.rgb, UV, UV2, COLOR.rgb);
	ALPHA = t.a * alpha_mul;
}
