## Quake 3 / Quake Live (IBSP 46/47) map importer.
##
## Reads a .bsp (and shader scripts + textures) out of a .pk3 and builds:
##   <out>/<map>.tscn            level scene (Node3D root)
##   <out>/<map>/mesh.res        world ArrayMesh, one surface per (shader, lightmap)
##   <out>/<map>/collision.res   ConcavePolygonShape3D (solid surfaces + clip brushes)
##   <out>/textures/...          only the textures the map uses, extracted from the pk3
## Run via import_bsp.gd. Two phases (extract, then build) because Godot
## must import the extracted textures before materials can reference them.
class_name BspImporter
extends RefCounted

const LUMP_ENTITIES := 0
const LUMP_SHADERS := 1
const LUMP_PLANES := 2
const LUMP_MODELS := 7
const LUMP_BRUSHES := 8
const LUMP_BRUSHSIDES := 9
const LUMP_DRAWVERTS := 10
const LUMP_DRAWINDEXES := 11
const LUMP_SURFACES := 13
const LUMP_FOGS := 12
const LUMP_LIGHTMAPS := 14

const SURF_SKY := 0x4
const SURF_NONSOLID := 0x4000
const SURF_NODRAW := 0x80
const SURF_HINT := 0x100
const SURF_SKIP := 0x200
const CONTENTS_SOLID := 0x1
const CONTENTS_PLAYERCLIP := 0x10000

## Tessellation level per 3x3 bezier patch.
const PATCH_LEVEL := 6
## Closed thickness (m) given to solid patches for collision; >= void voxel size so floods can't slip through.
const PATCH_THICKNESS := 0.6
## Floats per vertex: pos3 st2 lm2 normal3 color4.
const VF := 14

## Metres per Quake unit.
var scale: float = 0.04
## Gravity (m/s^2) used to solve trigger_push launch velocities (Q3 default 800 u/s^2).
var gravity: float = 32.0
var map_name: String = ""

var _d: PackedByteArray
var _lumps: Array = []
var _shaders: Array = []      # {name, sflags, cflags}
var sky_faces: Array[String] = []     # skybox face images (+X,-X,+Y,-Y,+Z,-Z) from `skyparms <box>`
var sky_layers: Array = []            # [{path, scale, scroll, add}] cloud layers
const MAX_LAYERS := 6
var _layer_res := {}          # shader name -> [res:// path per extra stage layer ("" if missing)]
var _anim_res := {}           # shader name -> [res:// paths] of animMap frames
var _n_extracted := 0
var ent_dir := ""             # set by the CLI: where per-entity meshes are written
var _fogs: Array = []         # {shader, brush}
var _planes: Array = []       # Vector4(nx, ny, nz, dist)
var _brushes: Array = []      # {first, num, shader}
var _sides: Array = []        # {plane, shader}
var _models: Array = []       # {mins, maxs, first_surf, num_surf, first_brush, num_brush}
var _surfaces: Array = []
var _lightmaps: Array[ImageTexture] = []
var _ents: Array[Dictionary] = []
var _script_shaders: Dictionary = {}   # lowercase name -> {map, mode, cull_off}
var _tex_res: Dictionary = {}          # lowercase shader name -> res:// image path or ""


# ───────────────────────────── parsing ─────────────────────────────

func load_bsp(bytes: PackedByteArray, name: String) -> bool:
	_d = bytes
	map_name = name
	if _d.size() < 8 or _d.slice(0, 4).get_string_from_ascii() != "IBSP":
		push_error("[bsp] %s: not an IBSP file" % name)
		return false
	var ver := _d.decode_s32(4)
	if ver != 46 and ver != 47:
		push_error("[bsp] %s: unsupported IBSP version %d" % [name, ver])
		return false
	_lumps.clear()
	for i in 17:
		_lumps.append(Vector2i(_d.decode_s32(8 + i * 8), _d.decode_s32(12 + i * 8)))
	_parse_shaders()
	_parse_planes()
	_parse_models()
	_parse_brushes()
	_parse_surfaces()
	_parse_lightmaps()
	_parse_entities()
	return true


func _lump(i: int) -> Vector2i:
	return _lumps[i]


func _parse_shaders() -> void:
	var l := _lump(LUMP_SHADERS)
	for i in l.y / 72:
		var o := l.x + i * 72
		_shaders.append({
			name = _d.slice(o, o + 64).get_string_from_ascii(),
			sflags = _d.decode_s32(o + 64),
			cflags = _d.decode_s32(o + 68),
		})


func _parse_planes() -> void:
	var l := _lump(LUMP_PLANES)
	for i in l.y / 16:
		var o := l.x + i * 16
		_planes.append(Vector4(_d.decode_float(o), _d.decode_float(o + 4), _d.decode_float(o + 8), _d.decode_float(o + 12)))


func _parse_models() -> void:
	var l := _lump(LUMP_MODELS)
	for i in l.y / 40:
		var o := l.x + i * 40
		_models.append({
			mins = Vector3(_d.decode_float(o), _d.decode_float(o + 4), _d.decode_float(o + 8)),
			maxs = Vector3(_d.decode_float(o + 12), _d.decode_float(o + 16), _d.decode_float(o + 20)),
			first_surf = _d.decode_s32(o + 24), num_surf = _d.decode_s32(o + 28),
			first_brush = _d.decode_s32(o + 32), num_brush = _d.decode_s32(o + 36),
		})


func _parse_brushes() -> void:
	var l := _lump(LUMP_BRUSHES)
	for i in l.y / 12:
		var o := l.x + i * 12
		_brushes.append({first = _d.decode_s32(o), num = _d.decode_s32(o + 4), shader = _d.decode_s32(o + 8)})
	var s := _lump(LUMP_BRUSHSIDES)
	for i in s.y / 8:
		var o := s.x + i * 8
		_sides.append({plane = _d.decode_s32(o), shader = _d.decode_s32(o + 4)})


func _parse_surfaces() -> void:
	var l := _lump(LUMP_SURFACES)
	for i in l.y / 104:
		var o := l.x + i * 104
		_surfaces.append({
			shader = _d.decode_s32(o), type = _d.decode_s32(o + 8),
			first_vert = _d.decode_s32(o + 12), num_verts = _d.decode_s32(o + 16),
			first_index = _d.decode_s32(o + 20), num_indexes = _d.decode_s32(o + 24),
			lightmap = _d.decode_s32(o + 28),
			pw = _d.decode_s32(o + 96), ph = _d.decode_s32(o + 100),
		})


func _parse_lightmaps() -> void:
	var l := _lump(LUMP_LIGHTMAPS)
	for i in l.y / 49152:
		var img := Image.create_from_data(128, 128, false, Image.FORMAT_RGB8, _d.slice(l.x + i * 49152, l.x + (i + 1) * 49152))
		_lightmaps.append(ImageTexture.create_from_image(img))


func _parse_entities() -> void:
	var l := _lump(LUMP_ENTITIES)
	var text := _d.slice(l.x, l.x + l.y).get_string_from_ascii()
	var cur: Dictionary = {}
	for raw in text.split("\n"):
		var line: String = raw.strip_edges()
		if line == "{":
			cur = {}
		elif line == "}":
			_ents.append(cur)
		elif line.begins_with('"'):
			var p := line.split('"')
			if p.size() >= 4:
				cur[p[1].to_lower()] = p[3]


func _vert(i: int) -> PackedFloat32Array:
	var o := _lump(LUMP_DRAWVERTS).x + i * 44
	var v := PackedFloat32Array()
	v.resize(VF)
	for k in 10:
		v[k] = _d.decode_float(o + k * 4)
	for k in 4:
		v[10 + k] = _d[o + 40 + k] / 255.0
	return v


func _index(i: int) -> int:
	return _d.decode_s32(_lump(LUMP_DRAWINDEXES).x + i * 4)


# ───────────────────────── shader scripts / textures ─────────────────────────

## Parses scripts/*.shader text. Keeps per shader: first real texture map, blend mode, culling,
## tcMod / rgbGen wave animation of the base stage, additive glow stage, translucency, sky + fog.
func parse_shader_scripts(texts: Array) -> void:
	for text: String in texts:
		# Strip comments, then isolate braces: some scripts write `{ animMap ...` on one line.
		var lines := PackedStringArray()
		for raw in text.replace("\r", "").replace("\t", " ").split("\n"):
			lines.append(raw.split("//")[0])
		var clean := "\n".join(lines).replace("{", "\n{\n").replace("}", "\n}\n")
		var depth := 0
		var cur := ""
		var info: Dictionary = {}
		var stage: Dictionary = {}
		for raw in clean.split("\n"):
			var line: String = raw.strip_edges()
			if line == "":
				continue
			if line == "{":
				depth += 1
				if depth == 1:
					info = _new_shader_info()
				elif depth == 2:
					stage = {}
				continue
			if line == "}":
				depth -= 1
				if depth == 1:
					_finish_stage(info, stage)
				elif depth == 0 and cur != "":
					if info.map == "":
						info.map = info.editor
					_script_shaders[cur] = info
				continue
			if depth == 0:
				cur = line.to_lower()
				continue
			var tok := line.split(" ", false)
			var key := tok[0].to_lower()
			if depth == 1:
				match key:
					"cull":
						if tok.size() > 1 and tok[1].to_lower() in ["disable", "none", "twosided"]:
							info.cull_off = true
					"qer_editorimage":
						if tok.size() > 1:
							info.editor = tok[1]
					"qer_trans":
						if tok.size() > 1:
							info.trans = tok[1].to_float()
					"fogparms":
						info.fog = true
						var nums := []
						for t in tok.slice(1):
							var tt := String(t).replace("(", "").replace(")", "")
							if tt != "" and (tt.is_valid_float()):
								nums.append(tt.to_float())
						if nums.size() >= 4:
							info.fog_color = Color(nums[0], nums[1], nums[2])
							info.fog_dist = nums[3]
					"sort":
						if tok.size() > 1:
							var names := {portal = 1.0, sky = 2.0, opaque = 3.0, decal = 4.0, seethrough = 5.0, banner = 6.0,
									additive = 9.0, nearest = 16.0, underwater = 8.0}
							var sv := tok[1].to_lower()
							info.sort = names.get(sv, sv.to_float() if sv.is_valid_float() else 0.0)
					"polygonoffset":
						info.poly_offset = true
					"deformvertexes":
						if tok.size() > 2 and info.deforms.size() < 2:
							match tok[1].to_lower():
								"wave":
									if tok.size() > 7:
										info.deforms.append({kind = 1, div = tok[2].to_float(), fn = _wave_idx(tok[3]),
												base = tok[4].to_float(), amp = tok[5].to_float(), phase = tok[6].to_float(), freq = tok[7].to_float()})
								"bulge":
									if tok.size() > 4:
										info.deforms.append({kind = 2, width = tok[2].to_float(), height = tok[3].to_float(), speed = tok[4].to_float()})
								"move":
									if tok.size() > 9:
										info.deforms.append({kind = 3, vec = Vector3(tok[2].to_float(), tok[3].to_float(), tok[4].to_float()),
												fn = _wave_idx(tok[5]), base = tok[6].to_float(), amp = tok[7].to_float(),
												phase = tok[8].to_float(), freq = tok[9].to_float()})
					"q3map_sun":
						if tok.size() > 6:
							info.sun = [tok[1].to_float(), tok[2].to_float(), tok[3].to_float(), tok[4].to_float(),
									tok[5].to_float(), tok[6].to_float()]   # r g b intensity azimuth elevation
					"skyparms":
						if tok.size() > 1 and tok[1] != "-":
							info.sky_box = tok[1]
					"surfaceparm":
						if tok.size() > 1 and tok[1].to_lower() == "sky":
							info.is_sky = true
			elif depth == 2:
				_parse_stage_line(stage, key, tok)


func _new_shader_info() -> Dictionary:
	return {map = "", mode = "opaque", cull_off = false, editor = "", trans = 0.0, fog = false, fog_color = Color(0.5, 0.5, 0.5),
			fog_dist = 0.0, clamp = false, is_sky = false, sky_box = "", tc = {}, pulse = [], base_env = false, anim = {},
			has_lightmap = false, lm_seen = false, vertex = false, stages = 0, layers = [], sky_layers = [],
			sort = -1.0, poly_offset = false, deforms = [], sun = []}


static func _wave_idx(name: String) -> float:
	return float(maxi(["sin", "triangle", "square", "sawtooth", "inversesawtooth"].find(name.to_lower()), 0))


func _parse_stage_line(stage: Dictionary, key: String, tok: PackedStringArray) -> void:
	if key in ["map", "clampmap"] and tok.size() > 1:
		stage.map = tok[1]
		stage.clamp = key == "clampmap"
	elif key == "animmap" and tok.size() > 3:
		stage.map = tok[3]   # animMap <freq> <frame0> <frame1> ...
		stage.anim = {freq = tok[1].to_float(), frames = Array(tok.slice(2))}
	elif key == "blendfunc":
		stage.blend = " ".join(tok.slice(1)).to_lower()
	elif key == "alphafunc":
		stage.alpha = true
	elif key == "tcgen" and tok.size() > 1:
		stage.uvsel = {environment = 1, lightmap = 2}.get(tok[1].to_lower(), 0)
	elif key == "rgbgen" and tok.size() > 1 and tok[1].to_lower() in ["vertex", "exactvertex"]:
		stage.vertex = true
	elif key == "tcmod" and tok.size() > 2:
		var tc: Dictionary = stage.get("tc", {})
		match tok[1].to_lower():
			"scroll":
				if tok.size() > 3:
					tc.scroll = Vector2(tok[2].to_float(), tok[3].to_float())
			"rotate":
				tc.rotate = tok[2].to_float()
			"scale":
				if tok.size() > 3:
					tc.scale = Vector2(tok[2].to_float(), tok[3].to_float())
			"stretch":
				if tok.size() > 6:
					tc.stretch = [_wave_idx(tok[2]), tok[3].to_float(), tok[4].to_float(), tok[5].to_float(), tok[6].to_float()]
			"turb":
				if tok.size() > 5:
					tc.turb = Vector2(tok[3].to_float(), tok[5].to_float())  # amplitude, frequency
			"transform":
				if tok.size() > 7:
					tc.xf = [tok[2].to_float(), tok[3].to_float(), tok[4].to_float(), tok[5].to_float(), tok[6].to_float(), tok[7].to_float()]
		stage.tc = tc
	elif key == "rgbgen" and tok.size() > 6 and tok[1].to_lower() == "wave":
		stage.pulse = [_wave_idx(tok[2]), tok[3].to_float(), tok[4].to_float(), tok[5].to_float(), tok[6].to_float()]   # func, base, amp, phase, freq


## Blend-function -> ql_common layer mode (see gen_ql_common.py); -1 = unsupported.
static func _layer_mode(b: String, has_alpha_func: bool) -> int:
	match b:
		"": return 0 if has_alpha_func else 7
		"add", "gl_one gl_one": return 1
		"filter", "gl_dst_color gl_zero", "gl_dst_color gl_one_minus_dst_alpha", "gl_zero gl_src_color": return 2
		"blend", "gl_src_alpha gl_one_minus_src_alpha", "gl_one_minus_src_alpha gl_src_alpha", "gl_one gl_one_minus_src_alpha", \
		"gl_src_alpha gl_one_minus_src_color": return 0
		"gl_zero gl_one_minus_src_color": return 3
		"gl_dst_color gl_one": return 4
		"gl_zero gl_src_alpha": return 5
		"gl_src_alpha gl_one", "gl_one gl_src_alpha": return 6
		"gl_one gl_zero": return 0 if has_alpha_func else 7
		"gl_dst_color gl_src_color": return 8
		"gl_dst_color gl_src_alpha": return 9
		"gl_one gl_one_minus_src_color": return 10
	return -1


func _finish_stage(info: Dictionary, stage: Dictionary) -> void:
	if not stage.has("map"):
		return
	var map := str(stage.map)
	var b: String = stage.get("blend", "")
	info.stages += 1
	if map.to_lower() == "$lightmap":
		info.has_lightmap = true
		info.lm_seen = true
		return
	if map.begins_with("$"):
		return
	if info.is_sky or info.sky_box != "":
		# Sky scripts: remember cloud layers (texture, tcMod, additive?).
		info.sky_layers.append({map = map, tc = stage.get("tc", {}), add = b in ["add", "gl_one gl_one"]})
	if info.map != "":
		# Every later stage becomes a layer composited over the base (see ql_common.gdshaderinc).
		var mode := _layer_mode(b, stage.get("alpha", false))
		if mode >= 0 and info.layers.size() < MAX_LAYERS:
			info.layers.append({map = map, tc = stage.get("tc", {}), clamp = stage.get("clamp", false), pulse = stage.get("pulse", []),
					mode = mode, uvsel = stage.get("uvsel", 0), post = 1 if info.lm_seen else 0})
		return
	info.map = map
	info.clamp = stage.get("clamp", false)
	info.tc = stage.get("tc", {})
	info.pulse = stage.get("pulse", [])
	info.base_env = stage.get("uvsel", 0) == 1
	info.vertex = stage.get("vertex", false)
	info.anim = stage.get("anim", {})
	if stage.get("alpha", false):
		info.mode = "cutout"
	elif b in ["blend", "gl_src_alpha gl_one_minus_src_alpha"]:
		info.mode = "blend"
	elif b in ["add", "gl_one gl_one"]:
		info.mode = "add"


func _is_drawn(s: Dictionary) -> bool:
	if s.type == 4 or s.shader < 0 or s.shader >= _shaders.size():
		return false
	if (_shaders[s.shader].sflags & (SURF_NODRAW | SURF_SKIP | SURF_HINT | SURF_SKY)) != 0:
		return false
	return not _script_shaders.get((_shaders[s.shader].name as String).to_lower(), {}).get("fog", false)


func _world_surfaces() -> Array:
	return _model_surfaces(0)


func _model_surfaces(mi: int) -> Array:
	var m: Dictionary = _models[mi]
	return _surfaces.slice(m.first_surf, m.first_surf + m.num_surf)


## Unique shader names used by drawn world surfaces.
func used_shaders() -> Array[String]:
	var seen := {}
	for s: Dictionary in _world_surfaces():
		if _is_drawn(s):
			seen[(_shaders[s.shader].name as String).to_lower()] = true
	var out: Array[String] = []
	out.assign(seen.keys())
	return out


## Copies one pk3 image (found by shader/image name, any extension) to [param out_dir]; returns its res:// path or "".
func _extract_one(zip: ZIPReader, pak_lookup: Dictionary, out_dir: String, name: String) -> String:
	var hit := _find_image(name.to_lower(), pak_lookup)
	if hit == "":
		return ""
	var dst := out_dir.path_join(hit)
	if not FileAccess.file_exists(dst):
		DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
		var f := FileAccess.open(dst, FileAccess.WRITE)
		f.store_buffer(zip.read_file(hit))
		f.close()
		_n_extracted += 1
	return dst


## Copies every texture the map needs out of the pk3 into [param out_dir] and
## records the res:// path per shader. [param pak_lookup]: lowercase -> real zip path.
func extract_textures(zip: ZIPReader, pak_lookup: Dictionary, out_dir: String) -> int:
	_n_extracted = 0
	var shaders: Dictionary = {}
	for sh in used_shaders():
		shaders[sh] = true
	for e: Dictionary in _ents:   # brush entities use their own surfaces
		if str(e.get("model", "")).begins_with("*"):
			var mi := str(e.model).substr(1).to_int()
			if mi > 0 and mi < _models.size():
				for s: Dictionary in _surfaces.slice(_models[mi].first_surf, _models[mi].first_surf + _models[mi].num_surf):
					if _is_drawn(s):
						shaders[(_shaders[s.shader].name as String).to_lower()] = true
	for sh: String in shaders:
		var info: Dictionary = _script_shaders.get(sh, {})
		var base: String = info.get("map", "") if info.get("map", "") != "" else sh
		var path := _extract_one(zip, pak_lookup, out_dir, base)
		if path == "" and base.to_lower() != sh:
			path = _extract_one(zip, pak_lookup, out_dir, sh)
		_tex_res[sh] = path
		if path == "":
			continue
		var anim: Dictionary = info.get("anim", {})
		if not anim.is_empty():
			var frames: Array = []
			for fr in anim.frames:
				var fp := _extract_one(zip, pak_lookup, out_dir, str(fr))
				if fp != "":
					frames.append(fp)
			_anim_res[sh] = frames
		var lp: Array = []
		for L: Dictionary in info.get("layers", []):
			lp.append(_extract_one(zip, pak_lookup, out_dir, str(L.map)))
		if not lp.is_empty():
			_layer_res[sh] = lp
	return _n_extracted


## Extracts the map's sky: cubemap box and/or cloud layer textures. Call after parse_shader_scripts.
func extract_sky(zip: ZIPReader, lookup: Dictionary, out_dir: String) -> void:
	var info: Dictionary = {}
	for sh in _shaders:
		if (sh.sflags & SURF_SKY) != 0:
			info = _script_shaders.get((sh.name as String).to_lower(), {})
			break
	if info.is_empty():
		return
	if info.sky_box != "":
		# Q3 box faces -> Godot cube faces (+X,-X,+Y,-Y,+Z,-Z) = ft,bk,up,dn,rt,lf
		var paths: Array[String] = []
		for face in ["ft", "bk", "up", "dn", "rt", "lf"]:
			var hit := _find_image("%s_%s" % [str(info.sky_box).to_lower(), face], lookup)
			if hit == "":
				paths.clear()
				break
			var dst := out_dir.path_join(hit)
			if not FileAccess.file_exists(dst):
				DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
				var f := FileAccess.open(dst, FileAccess.WRITE)
				f.store_buffer(zip.read_file(hit))
				f.close()
			paths.append(dst)
		sky_faces = paths
	for layer: Dictionary in info.sky_layers:
		var hit := _find_image(str(layer.map).to_lower(), lookup)
		if hit == "":
			continue
		var dst := out_dir.path_join(hit)
		if not FileAccess.file_exists(dst):
			DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
			var f := FileAccess.open(dst, FileAccess.WRITE)
			f.store_buffer(zip.read_file(hit))
			f.close()
		sky_layers.append({path = dst, scale = layer.tc.get("scale", Vector2.ONE),
				scroll = layer.tc.get("scroll", Vector2.ZERO), add = layer.add})


## Sky material for this map, or null when the BSP has no sky surfaces.
func build_sky_material(out_dir: String) -> ShaderMaterial:
	if sky_faces.is_empty() and sky_layers.is_empty():
		return null
	var m := ShaderMaterial.new()
	m.shader = load("res://addons/bsp_importer/ql_sky.gdshader")
	if sky_faces.size() == 6:
		var ok := true
		for path in sky_faces:
			ok = ok and ResourceLoader.exists(path)
		if ok:
			for i in 6:
				m.set_shader_parameter("face%d" % i, load(sky_faces[i]))
			m.set_shader_parameter("use_box", true)
	var n := 0
	for layer: Dictionary in sky_layers:
		if n >= 2 or not ResourceLoader.exists(layer.path):
			continue
		n += 1
		m.set_shader_parameter("cloud%d" % n, load(layer.path))
		m.set_shader_parameter("use_cloud%d" % n, true)
		m.set_shader_parameter("c%d_scale" % n, layer.scale)
		m.set_shader_parameter("c%d_scroll" % n, layer.scroll * Vector2(1, -1))
	return m


func _find_image(name: String, lookup: Dictionary) -> String:
	var stem := name.get_basename() if name.get_extension() in ["tga", "jpg", "jpeg", "png"] else name
	for ext in [name.get_extension(), "tga", "jpg", "png"]:
		if ext == "":
			continue
		var key: String = stem + "." + ext
		if lookup.has(key):
			return lookup[key]
	return ""


# ─────────────────────────────── building ───────────────────────────────

func _to_godot(p: Vector3) -> Vector3:
	return Vector3(p.x, p.z, -p.y)


func _material(shader_idx: int, lm: int, cache: Dictionary) -> ShaderMaterial:
	var key := "%d/%d" % [shader_idx, lm]
	if cache.has(key):
		return cache[key]
	var sh_name: String = (_shaders[shader_idx].name as String).to_lower()
	var info: Dictionary = _script_shaders.get(sh_name, {})
	var mode: String = info.get("mode", "opaque")
	var trans: float = info.get("trans", 0.0)
	if mode == "opaque" and trans > 0.0 and trans < 1.0:
		mode = "blend"   # water, glass, ... (qer_trans)
	if mode == "opaque" and info.get("cull_off", false):
		mode = "opaque2s"
	var m := ShaderMaterial.new()
	m.shader = load("res://addons/bsp_importer/ql_%s.gdshader" % mode)
	var path: String = _tex_res.get(sh_name, "")
	var tex: Texture2D = null
	if path != "" and ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	if tex == null:
		var white := Image.create(2, 2, false, Image.FORMAT_RGB8)
		white.fill(Color(0.55, 0.55, 0.55))
		tex = ImageTexture.create_from_image(white)
	m.set_shader_parameter("albedo_tex", tex)
	# Lighting: an unscripted shader, or one with a $lightmap stage, takes the lightmap (or vertex light
	# on lm -1 surfaces); a scripted shader without one is unlit unless a stage says rgbGen vertex.
	var lit: bool = info.is_empty() or info.get("stages", 0) == 0 or info.get("has_lightmap", false)
	if lm >= 0 and lm < _lightmaps.size() and lit:
		m.set_shader_parameter("use_lightmap", true)
		m.set_shader_parameter("lightmap_tex", _lightmaps[lm])
	m.set_shader_parameter("use_vertex", lit or info.get("vertex", false))
	if trans > 0.0 and trans < 1.0:
		m.set_shader_parameter("alpha_mul", trans)
	m.set_shader_parameter("clamp_tex", info.get("clamp", false))
	m.set_shader_parameter("base_env", info.get("base_env", false))
	_set_base_tc(m, info.get("tc", {}), info.get("pulse", []))
	_set_anim_frames(m, sh_name, info)
	var lpaths: Array = _layer_res.get(sh_name, [])
	var layers: Array = info.get("layers", [])
	for k in mini(lpaths.size(), layers.size()):
		if lpaths[k] == "" or not ResourceLoader.exists(lpaths[k]):
			continue
		var L: Dictionary = layers[k]
		var pre := "L%d_" % (k + 1)
		m.set_shader_parameter(pre + "tex", load(lpaths[k]))
		m.set_shader_parameter(pre + "mode", L.mode)
		m.set_shader_parameter(pre + "post", L.post)
		m.set_shader_parameter(pre + "uvsel", L.uvsel)
		m.set_shader_parameter(pre + "clamp", L.clamp)
		var tc: Dictionary = L.tc
		m.set_shader_parameter(pre + "scale", tc.get("scale", Vector2.ONE))
		m.set_shader_parameter(pre + "scroll", tc.get("scroll", Vector2.ZERO))
		m.set_shader_parameter(pre + "turb", tc.get("turb", Vector2.ZERO))
		m.set_shader_parameter(pre + "rotate", deg_to_rad(tc.get("rotate", 0.0)))
		var st: Array = tc.get("stretch", [])
		if not st.is_empty():
			m.set_shader_parameter(pre + "stretch", Vector4(st[1], st[2], st[3], st[4]))
		var xf: Array = tc.get("xf", [])
		if not xf.is_empty():
			m.set_shader_parameter(pre + "xf", Vector4(xf[0], xf[1], xf[2], xf[3]))
			m.set_shader_parameter(pre + "xo", Vector2(xf[4], xf[5]))
		var pl: Array = L.pulse
		if not pl.is_empty():
			m.set_shader_parameter(pre + "pulse", Vector4(pl[1], pl[2], pl[3], pl[4]))
			m.set_shader_parameter(pre + "pulse_func", int(pl[0]))
	_set_deforms(m, info.get("deforms", []))
	if info.get("poly_offset", false):
		m.set_shader_parameter("polygon_offset", 0.012)
	if info.get("sort", -1.0) >= 0.0:
		m.render_priority = clampi(int(info.sort) - 3, -10, 20)
	m.resource_name = sh_name.get_file()
	cache[key] = m
	return m


## animMap frames -> a Texture2DArray (all frames resized to the first one's size).
func _set_anim_frames(m: ShaderMaterial, sh_name: String, info: Dictionary) -> void:
	var paths: Array = _anim_res.get(sh_name, [])
	if paths.size() < 2:
		return
	var imgs: Array[Image] = []
	for p: String in paths:
		var t := load(p) as Texture2D
		if t == null:
			return
		var img := t.get_image()
		if img.is_compressed():
			img.decompress()
		img.convert(Image.FORMAT_RGBA8)
		if not imgs.is_empty() and img.get_size() != imgs[0].get_size():
			img.resize(imgs[0].get_width(), imgs[0].get_height())
		img.generate_mipmaps()
		imgs.append(img)
	var arr := Texture2DArray.new()
	if arr.create_from_images(imgs) != OK:
		return
	m.set_shader_parameter("anim_tex", arr)
	m.set_shader_parameter("anim_n", imgs.size())
	m.set_shader_parameter("anim_freq", float(info.anim.freq))


func _set_deforms(m: ShaderMaterial, deforms: Array) -> void:
	for k in mini(deforms.size(), 2):
		var d: Dictionary = deforms[k]
		var pre := "dfm%d" % (k + 1)
		m.set_shader_parameter(pre + "_kind", d.kind)
		match int(d.kind):
			1:
				m.set_shader_parameter(pre, Vector4(1.0 / (maxf(absf(d.div), 0.001) * scale), d.base * scale, d.amp * scale, d.phase))
				m.set_shader_parameter(pre + "_wf", Vector2(d.freq, d.fn))
			2:
				m.set_shader_parameter(pre, Vector4(d.width, d.height * scale, d.speed, 0.0))
			3:
				m.set_shader_parameter(pre, Vector4(0.0, d.base, d.amp, d.phase))
				m.set_shader_parameter(pre + "_wf", Vector2(d.freq, d.fn))
				m.set_shader_parameter(pre + "_vec", _to_godot(d.vec) * scale)


## Pushes tcMod / rgbGen wave animation into shader uniforms (prefix "" = base, "glow_" = glow stage).
func _set_base_tc(m: ShaderMaterial, tc: Dictionary, pulse: Array) -> void:
	m.set_shader_parameter("uv_scroll", tc.get("scroll", Vector2.ZERO))
	m.set_shader_parameter("uv_rotate", deg_to_rad(tc.get("rotate", 0.0)))
	m.set_shader_parameter("uv_scale", tc.get("scale", Vector2.ONE))
	m.set_shader_parameter("turb", tc.get("turb", Vector2.ZERO))
	var xf: Array = tc.get("xf", [])
	if not xf.is_empty():
		m.set_shader_parameter("uv_xf", Vector4(xf[0], xf[1], xf[2], xf[3]))
		m.set_shader_parameter("uv_xo", Vector2(xf[4], xf[5]))
	if not pulse.is_empty():
		m.set_shader_parameter("pulse", Vector4(pulse[1], pulse[2], pulse[3], pulse[4]))
		m.set_shader_parameter("pulse_func", int(pulse[0]))


class _Group:
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var col := PackedColorArray()


func _emit_tri(g: _Group, a: PackedFloat32Array, b: PackedFloat32Array, c: PackedFloat32Array) -> void:
	var pa := _to_godot(Vector3(a[0], a[1], a[2])) * scale
	var pb := _to_godot(Vector3(b[0], b[1], b[2])) * scale
	var pc := _to_godot(Vector3(c[0], c[1], c[2])) * scale
	var na := _to_godot(Vector3(a[7], a[8], a[9]))
	var nb := _to_godot(Vector3(b[7], b[8], b[9]))
	var nc := _to_godot(Vector3(c[7], c[8], c[9]))
	var avg := na + nb + nc
	var geo := (pc - pa).cross(pb - pa)  # Godot front face = clockwise
	if avg.length_squared() > 0.01 and geo.dot(avg) < 0.0:
		var tp := pb; pb = pc; pc = tp
		var tn := nb; nb = nc; nc = tn
		var tv := b; b = c; c = tv
	var ps := [pa, pb, pc]
	var ns := [na, nb, nc]
	var vs := [a, b, c]
	for k in 3:
		var v: PackedFloat32Array = vs[k]
		g.pos.append(ps[k])
		g.nrm.append(ns[k])
		g.uv.append(Vector2(v[3], v[4]))
		g.uv2.append(Vector2(v[5], v[6]))
		g.col.append(Color(v[10], v[11], v[12], v[13]))


func _bez(a: PackedFloat32Array, b: PackedFloat32Array, c: PackedFloat32Array, t: float) -> PackedFloat32Array:
	var u := 1.0 - t
	var out := PackedFloat32Array()
	out.resize(VF)
	for k in VF:
		out[k] = a[k] * u * u + b[k] * 2.0 * u * t + c[k] * t * t
	return out


func _emit_patch(g: _Group, s: Dictionary) -> void:
	var w: int = s.pw
	var h: int = s.ph
	var ctrl: Array = []
	for i in w * h:
		ctrl.append(_vert(s.first_vert + i))
	var lv := PATCH_LEVEL
	for py in (h - 1) / 2:
		for px in (w - 1) / 2:
			var grid: Array = []
			for iy in lv + 1:
				var row: Array = []
				var v := float(iy) / lv
				for ix in lv + 1:
					var u := float(ix) / lv
					var rows: Array = []
					for r in 3:
						var x0 := px * 2
						var y0 := py * 2 + r
						rows.append(_bez(ctrl[y0 * w + x0], ctrl[y0 * w + x0 + 1], ctrl[y0 * w + x0 + 2], u))
					row.append(_bez(rows[0], rows[1], rows[2], v))
				grid.append(row)
			for iy in lv:
				for ix in lv:
					var a: PackedFloat32Array = grid[iy][ix]
					var b: PackedFloat32Array = grid[iy][ix + 1]
					var c: PackedFloat32Array = grid[iy + 1][ix]
					var d: PackedFloat32Array = grid[iy + 1][ix + 1]
					_emit_tri(g, a, c, b)
					_emit_tri(g, b, c, d)


func _emit_surface(g: _Group, s: Dictionary) -> void:
	if s.type == 2:
		_emit_patch(g, s)
		return
	var i := 0
	while i + 2 < s.num_indexes:
		var a := _vert(s.first_vert + _index(s.first_index + i))
		var b := _vert(s.first_vert + _index(s.first_index + i + 1))
		var c := _vert(s.first_vert + _index(s.first_index + i + 2))
		_emit_tri(g, a, b, c)
		i += 3


## Returns {mesh: ArrayMesh, extra: [ArrayMesh] (overflow chunks), collision: ConcavePolygonShape3D, aabb: AABB}.
func build_geometry(mi := 0) -> Dictionary:
	var groups: Dictionary = {}    # key -> _Group
	var meta: Dictionary = {}      # key -> [shader, lightmap]
	var solid := PackedVector3Array()
	for s: Dictionary in _model_surfaces(mi):
		if s.shader < 0 or s.shader >= _shaders.size() or s.type == 4:
			continue
		var sh: Dictionary = _shaders[s.shader]
		var drawn := _is_drawn(s)
		var is_solid: bool = (sh.cflags & CONTENTS_SOLID) != 0 and (sh.sflags & SURF_NONSOLID) == 0
		if not drawn and not is_solid:
			continue
		var lm: int = s.lightmap if s.lightmap >= 0 and s.lightmap < _lightmaps.size() else -1
		var key := "%d/%d" % [s.shader, lm]
		var g := _Group.new()
		_emit_surface(g, s)
		if drawn:
			if not groups.has(key):
				groups[key] = _Group.new()
				meta[key] = [s.shader, lm]
			var dst: _Group = groups[key]
			dst.pos.append_array(g.pos)
			dst.nrm.append_array(g.nrm)
			dst.uv.append_array(g.uv)
			dst.uv2.append_array(g.uv2)
			dst.col.append_array(g.col)
		# Planar solids are covered by the brush hulls below. Curved/soup surfaces are
		# open skins, so give them a closed thickness (point queries need closed solids).
		if is_solid and s.type != 1:
			_append_prisms(solid, g)
	solid.append_array(_brush_triangles(mi))

	var mesh := ArrayMesh.new()
	var extra: Array[ArrayMesh] = []   # RenderingServer caps a mesh at 256 surfaces
	var mats: Dictionary = {}
	var aabb := AABB()
	var first := true
	for key: String in groups:
		var g: _Group = groups[key]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = g.pos
		arrays[Mesh.ARRAY_NORMAL] = g.nrm
		arrays[Mesh.ARRAY_COLOR] = g.col
		arrays[Mesh.ARRAY_TEX_UV] = g.uv
		arrays[Mesh.ARRAY_TEX_UV2] = g.uv2
		if mesh.get_surface_count() >= 200:
			extra.append(mesh)
			mesh = ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var idx := mesh.get_surface_count() - 1
		mesh.surface_set_material(idx, _material(meta[key][0], meta[key][1], mats))
		mesh.surface_set_name(idx, (_shaders[meta[key][0]].name as String).get_file())
		for p in g.pos:
			if first:
				aabb = AABB(p, Vector3.ZERO)
				first = false
			else:
				aabb = aabb.expand(p)
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(solid)
	shape.backface_collision = true
	extra.append(mesh)
	return {mesh = extra[0], extra = extra.slice(1), collision = shape, aabb = aabb}


## Extrudes each triangle of [param g] backwards by PATCH_THICKNESS into a closed prism.
func _append_prisms(out: PackedVector3Array, g: _Group) -> void:
	for i in range(0, g.pos.size() - 2, 3):
		var p := [g.pos[i], g.pos[i + 1], g.pos[i + 2]]
		var n: Vector3 = g.nrm[i] + g.nrm[i + 1] + g.nrm[i + 2]
		if n.length_squared() < 0.01:
			n = (p[2] - p[0]).cross(p[1] - p[0])
		var off := -n.normalized() * PATCH_THICKNESS
		var q := [p[0] + off, p[1] + off, p[2] + off]
		out.append_array(PackedVector3Array([
			p[0], p[1], p[2],  q[0], q[2], q[1],
			p[0], p[1], q[1],  p[0], q[1], q[0],
			p[1], p[2], q[2],  p[1], q[2], q[1],
			p[2], p[0], q[0],  p[2], q[0], q[2]]))


## Solid and player-clip brushes are convex: rebuild closed hulls from their planes.
func _brush_triangles(mi := 0) -> PackedVector3Array:
	var out := PackedVector3Array()
	var m: Dictionary = _models[mi]
	for bi in range(m.first_brush, m.first_brush + m.num_brush):
		var b: Dictionary = _brushes[bi]
		if b.shader < 0 or b.shader >= _shaders.size():
			continue
		if (_shaders[b.shader].cflags & (CONTENTS_SOLID | CONTENTS_PLAYERCLIP)) == 0:
			continue
		var planes: Array[Vector4] = []
		for si in range(b.first, b.first + b.num):
			planes.append(_planes[_sides[si].plane])
		var gplanes: Array[Vector4] = []
		var bb := AABB()
		var have := false
		for i in planes.size():
			var pl := planes[i]
			var gn := _to_godot(Vector3(pl.x, pl.y, pl.z))
			gplanes.append(Vector4(gn.x, gn.y, gn.z, pl.w * scale))
			var poly := _plane_quad(pl)
			for j in planes.size():
				if j != i and poly.size() >= 3:
					poly = _clip_poly(poly, planes[j])
			for k in range(1, poly.size() - 1):
				out.append(_to_godot(poly[0]) * scale)
				out.append(_to_godot(poly[k]) * scale)
				out.append(_to_godot(poly[k + 1]) * scale)
			for v in poly:
				var gv := _to_godot(v) * scale
				bb = AABB(gv, Vector3.ZERO) if not have else bb.expand(gv)
				have = true
	return out


func _plane_quad(pl: Vector4) -> PackedVector3Array:
	var n := Vector3(pl.x, pl.y, pl.z)
	var up := Vector3.BACK if absf(n.z) < 0.9 else Vector3.RIGHT  # Q3 is Z-up
	var u := n.cross(up).normalized() * 65536.0
	var v := n.cross(u).normalized() * 65536.0
	var c := n * pl.w
	return PackedVector3Array([c - u - v, c + u - v, c + u + v, c - u + v])


## Keep the part of [param poly] where n.p <= dist (inside the brush half-space).
func _clip_poly(poly: PackedVector3Array, pl: Vector4) -> PackedVector3Array:
	var n := Vector3(pl.x, pl.y, pl.z)
	var out := PackedVector3Array()
	for i in poly.size():
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var da := n.dot(a) - pl.w
		var db := n.dot(b) - pl.w
		if da <= 0.01:
			out.append(a)
		if (da < -0.01 and db > 0.01) or (da > 0.01 and db < -0.01):
			out.append(a + (b - a) * (da / (da - db)))
	return out


# ───────────────────────────── entities ─────────────────────────────

func _origin(e: Dictionary) -> Vector3:
	var p: PackedStringArray = str(e.get("origin", "0 0 0")).split(" ", false)
	if p.size() < 3:
		return Vector3.ZERO
	return Vector3(p[0].to_float(), p[1].to_float(), p[2].to_float())


func _target_pos(targetname: String) -> Variant:
	for e in _ents:
		if e.get("targetname", "") == targetname and e.has("origin"):
			return _origin(e)
	return null


## Adds entity nodes to [param root] (all owned by it):
##  - Entities/: a Marker3D per point entity (classname = node group, full key/value dict = meta "entity",
##    -Z facing the entity's `angle`);
##  - Triggers/: Area3D per trigger_push / trigger_teleport (see _add_trigger);
##  - BrushEntities/ and FogVolumes/ (see below).
func populate_entities(root: Node3D) -> Dictionary:
	var counts := {points = 0, triggers = 0, brushes = 0, fogs = 0}
	var points := Node3D.new()
	points.name = "Entities"
	var triggers := Node3D.new()
	triggers.name = "Triggers"
	for n: Node3D in [points, triggers]:
		root.add_child(n)
		n.owner = root
	for e in _ents:
		var cls: String = e.get("classname", "")
		if str(e.get("model", "")).begins_with("*"):
			if (cls == "trigger_push" or cls == "trigger_teleport") and _add_trigger(root, triggers, e, counts.triggers + 1):
				counts.triggers += 1
		elif e.has("origin") and cls != "path_corner":
			var mk := Marker3D.new()
			counts.points += 1
			mk.name = "%s_%d" % [cls, counts.points]
			mk.add_to_group(cls, true)
			points.add_child(mk)
			mk.owner = root
			mk.position = _to_godot(_origin(e)) * scale
			mk.rotation.y = deg_to_rad(str(e.get("angle", "0")).to_float() - 90.0)
			mk.set_meta("entity", e)
	counts.brushes = _add_brush_entities(root)
	counts.fogs = _add_fog(root)
	return counts


# ───────────────────────── brush entities / fog / sun ─────────────────────────

const _STATIC_BRUSH := ["func_static", "func_button", "func_plat", "func_pendulum", "func_group"]
const _MOVER_BRUSH := ["func_bobbing", "func_rotating", "func_door", "func_train", "func_door_rotating"]


## Visible brush entities (func_static decor, bobbing / rotating / door / train movers). Meshes are written to
## <ent_dir>/ent<N>.res; movers get brush_mover.gd on an AnimatableBody3D.
func _add_brush_entities(root: Node3D) -> int:
	var holder := Node3D.new()
	holder.name = "BrushEntities"
	root.add_child(holder)
	holder.owner = root
	var corners := {}   # targetname -> origin (path_corner)
	for e in _ents:
		if e.get("classname", "") == "path_corner" and e.has("targetname"):
			corners[e.targetname] = _to_godot(_origin(e)) * scale
	var n := 0
	for e in _ents:
		var cls: String = e.get("classname", "")
		if not (cls in _STATIC_BRUSH or cls in _MOVER_BRUSH) or not str(e.get("model", "")).begins_with("*"):
			continue
		var mi := str(e.model).substr(1).to_int()
		if mi <= 0 or mi >= _models.size() or _models[mi].num_surf == 0:
			continue
		var geo := build_geometry(mi)
		if (geo.mesh as ArrayMesh).get_surface_count() == 0:
			continue
		n += 1
		var is_mover: bool = cls in _MOVER_BRUSH
		var body: PhysicsBody3D = AnimatableBody3D.new() if is_mover else StaticBody3D.new()
		body.name = "%s%d" % [cls.trim_prefix("func_").capitalize().replace(" ", ""), n]
		holder.add_child(body)
		body.owner = root
		var org := _to_godot(_origin(e)) * scale
		if cls == "func_train":
			org = (geo.aabb as AABB).get_center()   # a train's bbox centre rides the path_corners
		body.position = org
		var meshes: Array = [geo.mesh] + (geo.extra as Array)
		for k in meshes.size():
			var rp := "%s/ent%d_%d.res" % [ent_dir, mi, k]
			ResourceSaver.save(meshes[k], rp)
			var mnode := MeshInstance3D.new()
			mnode.name = "Mesh%d" % k
			mnode.mesh = load(rp)
			mnode.position = -org
			mnode.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			body.add_child(mnode)
			mnode.owner = root
		var faces: PackedVector3Array = (geo.collision as ConcavePolygonShape3D).get_faces()
		if faces.size() >= 3:
			var cp := "%s/ent%d_col.res" % [ent_dir, mi]
			ResourceSaver.save(geo.collision, cp)
			var cs := CollisionShape3D.new()
			cs.name = "Shape"
			cs.shape = load(cp)
			cs.position = -org
			body.add_child(cs)
			cs.owner = root
		if is_mover:
			_setup_mover(body, e, cls, mi, geo.aabb, corners, root)
	if n == 0:
		holder.queue_free()
	return n


func _setup_mover(body: Node3D, e: Dictionary, cls: String, mi: int, bb: AABB, corners: Dictionary, root: Node3D) -> void:
	body.set_script(load("res://addons/bsp_importer/brush_mover.gd"))
	var flags := int(str(e.get("spawnflags", "0")))
	var speed := str(e.get("speed", "0")).to_float()
	body.set("sync_to_physics", true)
	match cls:
		"func_bobbing":
			body.set("kind", "bobbing")
			body.set("axis", Vector3.RIGHT if flags & 1 else (Vector3.BACK if flags & 2 else Vector3.UP))
			body.set("amount", str(e.get("height", "32")).to_float() * scale)
			body.set("period", speed if speed > 0.0 else 4.0)
			body.set("phase", str(e.get("phase", "0")).to_float())
		"func_rotating":
			body.set("kind", "rotating")
			body.set("axis", Vector3.RIGHT if flags & 4 else (Vector3.BACK if flags & 8 else Vector3.UP))
			body.set("speed", speed if speed != 0.0 else 100.0)
		"func_door", "func_door_rotating":
			var ang := str(e.get("angle", "0")).to_float()
			var dir_q3 := Vector3(0, 0, 1) if ang == -1.0 else (Vector3(0, 0, -1) if ang == -2.0 else Vector3(cos(deg_to_rad(ang)), sin(deg_to_rad(ang)), 0))
			var dir := _to_godot(dir_q3)
			var lip := str(e.get("lip", "8")).to_float() * scale
			body.set("kind", "door")
			body.set("axis", dir)
			body.set("amount", maxf(absf(bb.size.dot(dir.abs())) - lip, 0.5))
			body.set("speed", (speed if speed > 0.0 else 200.0) * scale)
			body.set("wait", str(e.get("wait", "2")).to_float())
			body.set("trigger_box", bb.grow(1.5))
		"func_train":
			var pts := PackedVector3Array()
			var seen := {}
			var t: String = e.get("target", "")
			while t != "" and corners.has(t) and not seen.has(t):
				seen[t] = true
				pts.append(corners[t])
				var nxt := ""
				for c in _ents:
					if c.get("classname", "") == "path_corner" and c.get("targetname", "") == t:
						nxt = c.get("target", "")
						break
				t = nxt
			if pts.size() < 2:
				body.set("kind", "none")
				return
			body.set("kind", "train")
			body.set("points", pts)
			body.set("speed", (speed if speed > 0.0 else 100.0) * scale)
			body.position = pts[0]


## Fog volumes (BSP fog brushes with a fogparms shader) as Godot FogVolumes.
func _add_fog(root: Node3D) -> int:
	var l := _lump(LUMP_FOGS)
	var count := 0
	var holder: Node3D = null
	for i in l.y / 72:
		var o := l.x + i * 72
		var nm := _d.slice(o, o + 64).get_string_from_ascii().to_lower()
		var info: Dictionary = _script_shaders.get(nm, {})
		var bi := _d.decode_s32(o + 64)
		if not info.get("fog", false) or info.get("fog_dist", 0.0) <= 0.0 or bi < 0 or bi >= _brushes.size():
			continue
		var bb := _brush_aabb(bi)
		if bb.size == Vector3.ZERO:
			continue
		if holder == null:
			holder = Node3D.new()
			holder.name = "FogVolumes"
			root.add_child(holder)
			holder.owner = root
		var fv := FogVolume.new()
		fv.name = "Fog%d" % count
		fv.shape = RenderingServer.FOG_VOLUME_SHAPE_BOX
		fv.size = bb.size
		var mat := FogMaterial.new()
		var col: Color = info.fog_color
		mat.albedo = col
		mat.emission = col * 0.35   # unlit maps: make the medium visible without any light
		mat.density = clampf(3.0 / (info.fog_dist * scale), 0.02, 2.0)
		fv.material = mat
		holder.add_child(fv)
		fv.owner = root
		fv.position = bb.get_center()
		count += 1
	if count > 0:
		var we := root.get_node_or_null("WorldEnvironment") as WorldEnvironment
		if we:
			we.environment.volumetric_fog_enabled = true
			we.environment.volumetric_fog_density = 0.0
	return count


func _brush_aabb(bi: int) -> AABB:
	var b: Dictionary = _brushes[bi]
	var planes: Array[Vector4] = []
	for si in range(b.first, b.first + b.num):
		planes.append(_planes[_sides[si].plane])
	var bb := AABB()
	var have := false
	for i in planes.size():
		var poly := _plane_quad(planes[i])
		for j in planes.size():
			if j != i and poly.size() >= 3:
				poly = _clip_poly(poly, planes[j])
		for v in poly:
			var gv := _to_godot(v) * scale
			bb = AABB(gv, Vector3.ZERO) if not have else bb.expand(gv)
			have = true
	return bb


## q3map_sun of the sky shader: {color, energy, rot (degrees, Godot DirectionalLight3D)} or {}.
func sun_params() -> Dictionary:
	for sh in _shaders:
		if (sh.sflags & SURF_SKY) != 0:
			var info: Dictionary = _script_shaders.get((sh.name as String).to_lower(), {})
			var sun: Array = info.get("sun", [])
			if sun.size() < 6:
				return {}
			var az := deg_to_rad(sun[4])
			var el := deg_to_rad(sun[5])
			var to_sun := _to_godot(Vector3(cos(az) * cos(el), sin(az) * cos(el), sin(el)))
			var xf := Transform3D(Basis.looking_at(-to_sun, Vector3.UP), Vector3.ZERO)
			return {color = Color(sun[0], sun[1], sun[2]), energy = clampf(sun[3] / 300.0, 0.2, 1.2),
					rot = xf.basis.get_euler() * (180.0 / PI)}
	return {}


## trigger_push / trigger_teleport brush volumes as Area3D nodes (no behaviour attached).
## trigger_push: meta "launch_velocity" (Vector3, m/s; Q3 AimAtTarget solved against [member gravity]).
## trigger_teleport: meta "destination" (Vector3) and "destination_yaw" (radians, node -Z convention).
func _add_trigger(root: Node3D, parent: Node3D, e: Dictionary, n: int) -> bool:
	var mi := str(e.model).substr(1).to_int()
	if mi <= 0 or mi >= _models.size() or not e.has("target"):
		return false
	var tp: Variant = _target_pos(e.target)
	if tp == null:
		return false
	var m: Dictionary = _models[mi]
	var from := _to_godot((m.mins + m.maxs) * 0.5) * scale
	var area := Area3D.new()
	area.name = "%s%d" % [str(e.classname).trim_prefix("trigger_").capitalize(), n]
	area.add_to_group(e.classname, true)
	parent.add_child(area)
	area.owner = root
	area.position = from
	area.set_meta("entity", e)
	if e.classname == "trigger_push":
		var to := _to_godot(tp as Vector3) * scale
		var height := maxf(to.y - from.y, 0.5)
		var t := sqrt(height / (0.5 * gravity))
		var vel := Vector3(to.x - from.x, 0.0, to.z - from.z) / t
		vel.y = t * gravity
		area.set_meta("launch_velocity", vel)
	else:
		var dest: Dictionary = {}
		for d in _ents:
			if d.get("targetname", "") == e.target and d.has("origin"):
				dest = d
		area.set_meta("destination", _to_godot(_origin(dest)) * scale)
		area.set_meta("destination_yaw", deg_to_rad(str(dest.get("angle", "0")).to_float() - 90.0))
	var box := BoxShape3D.new()
	box.size = _to_godot(m.maxs - m.mins).abs() * scale
	var cs := CollisionShape3D.new()
	cs.name = "Shape"
	cs.shape = box
	area.add_child(cs)
	cs.owner = root
	return true
