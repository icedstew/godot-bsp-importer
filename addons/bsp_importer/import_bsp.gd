## Quake 3 / Quake Live map importer CLI. See README.md.
##   godot --headless --path . --script res://addons/bsp_importer/import_bsp.gd -- \
##       --pak <pak0.pk3> [--out res://maps] [--scale 0.04] [--gravity 32] [--textures-only] mapname [mapname ...]
## Output is generated from the game's copyrighted data: keep it out of version control.
extends SceneTree

func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var pak := ""
	var out := "res://maps"
	var scale := 0.04
	var gravity := 0.0   # 0 = 800 units/s^2 at the chosen scale
	var maps: Array[String] = []
	var textures_only := false
	var i := 0
	while i < args.size():
		match args[i]:
			"--pak": pak = args[i + 1]; i += 1
			"--out": out = args[i + 1]; i += 1
			"--scale": scale = args[i + 1].to_float(); i += 1
			"--gravity": gravity = args[i + 1].to_float(); i += 1
			"--textures-only": textures_only = true
			_: maps.append(args[i])
		i += 1
	if maps.is_empty() or pak == "":
		printerr("usage: import_bsp.gd -- --pak P [--out DIR] [--scale S] [--gravity G] [--textures-only] map...")
		quit(2)
		return

	var zip := ZIPReader.new()
	if zip.open(pak) != OK:
		printerr("cannot open pak: ", pak)
		quit(1)
		return
	var lookup := {}
	var script_texts: Array = []
	for f in zip.get_files():
		lookup[f.to_lower()] = f
		if f.begins_with("scripts/") and f.ends_with(".shader"):
			script_texts.append(zip.read_file(f).get_string_from_ascii())

	# Phase 1: parse + extract textures.
	var imps: Array[BspImporter] = []
	var extracted := 0
	for m in maps:
		var bytes := zip.read_file("maps/%s.bsp" % m)
		if bytes.is_empty():
			printerr("not in pak: maps/%s.bsp" % m)
			continue
		var imp := BspImporter.new()
		imp.scale = scale
		imp.gravity = gravity if gravity > 0.0 else 800.0 * scale
		if not imp.load_bsp(bytes, m):
			continue
		imp.parse_shader_scripts(script_texts)
		extracted += imp.extract_textures(zip, lookup, out)
		imp.extract_sky(zip, lookup, out)
		imps.append(imp)
	zip.close()

	# Let Godot import the freshly written textures so materials can reference them.
	if extracted > 0:
		print("[bsp] extracted %d textures — importing..." % extracted)
		OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--import"])

	if textures_only:   # lets several --build processes run in parallel afterwards
		quit(0)
		return

	# Phase 2: build scenes.
	var failed := 0
	for imp in imps:
		if not _build(imp, out):
			failed += 1
	quit(1 if failed > 0 else 0)


func _build(imp: BspImporter, out: String) -> bool:
	var t0 := Time.get_ticks_msec()
	var name := imp.map_name
	DirAccess.make_dir_recursive_absolute("%s/%s" % [out, name])
	var geo := imp.build_geometry()

	var mesh_path := "%s/%s/mesh.res" % [out, name]
	var col_path := "%s/%s/collision.res" % [out, name]
	if ResourceSaver.save(geo.mesh, mesh_path) != OK or ResourceSaver.save(geo.collision, col_path) != OK:
		printerr("[bsp] %s: save failed" % name)
		return false

	var root := Node3D.new()
	root.name = name

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	var sky_mat: Material = imp.build_sky_material(out)
	env.sky.sky_material = sky_mat if sky_mat != null else ProceduralSkyMaterial.new()
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.8
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	root.add_child(we)
	we.owner = root
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.light_energy = 0.4
	var sp := imp.sun_params()   # q3map_sun of the sky shader
	if not sp.is_empty():
		sun.rotation_degrees = sp.rot
		sun.light_color = sp.color
		sun.light_energy = sp.energy
	we.add_child(sun)
	sun.owner = root

	var meshes: Array = [load(mesh_path)]
	for k in (geo.extra as Array).size():
		var p := "%s/%s/mesh%d.res" % [out, name, k + 1]
		ResourceSaver.save(geo.extra[k], p)
		meshes.append(load(p))
	for k in meshes.size():
		var mi := MeshInstance3D.new()
		mi.name = "World" if k == 0 else "World%d" % k
		mi.mesh = meshes[k]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mi)
		mi.owner = root

	var body := StaticBody3D.new()
	body.name = "WorldCollision"
	root.add_child(body)
	body.owner = root
	var cs := CollisionShape3D.new()
	cs.name = "Shape"
	cs.shape = load(col_path)
	body.add_child(cs)
	cs.owner = root

	imp.ent_dir = "%s/%s" % [out, name]
	var counts := imp.populate_entities(root)

	var packed := PackedScene.new()
	packed.pack(root)
	var scene_path := "%s/%s.tscn" % [out, name]
	var err := ResourceSaver.save(packed, scene_path)
	root.free()
	print("[bsp] %s → %s  surfaces=%d points=%d triggers=%d brushes=%d fogs=%d  size=%s  %d ms" % [
		name, scene_path, (geo.mesh as ArrayMesh).get_surface_count() + (geo.extra as Array).size() * 200, counts.points,
		counts.triggers, counts.brushes, counts.fogs, (geo.aabb as AABB).size, Time.get_ticks_msec() - t0])
	return err == OK
