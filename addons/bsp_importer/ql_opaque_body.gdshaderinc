// Fragment body shared by ql_opaque / ql_opaque2s (one- vs two-sided).
#include "res://addons/bsp_importer/ql_common.gdshaderinc"
#include "res://addons/bsp_importer/ql_dynlight.gdshaderinc"

void fragment() {
	vec2 uv = ql_uv(UV);
	vec4 t = ql_base(uv);
	EMISSION = ql_light(t.rgb, UV, UV2, COLOR.rgb);
	ALBEDO = t.rgb;   // only tints dynamic lights (see light())
}
