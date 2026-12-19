# godot-bsp-importer

Command-line importer that turns **Quake 3 / Quake Live** maps (IBSP v46/47) into Godot 4 scenes.
Written for Godot 4.8 (GDScript, no native code).

It reads a `.bsp` straight out of a `.pk3`, parses the Quake 3 shader scripts, extracts only the
textures the map uses, and writes a ready-to-open `.tscn`.

## What you get

For each map `<out>/<map>.tscn` plus `<out>/<map>/` (meshes, collision) and the extracted textures:

- **World mesh** - one surface per (shader, lightmap), split into `World`, `World1`... because Godot caps a
  mesh at 256 surfaces. Bezier patches are tessellated; the lightmap atlas is applied.
- **Collision** - `WorldCollision/Shape` (`ConcavePolygonShape3D` from solid surfaces and clip brushes).
- **Quake shader scripts -> Godot shaders** (`ql_*.gdshader`): scrolling / rotating / stretched / turbulent
  texcoords (`tcMod`), `tcGen environment`, `animMap`, `rgbGen wave`/`vertex`, `deformVertexes`,
  `alphaFunc`, `cull none`, `polygonOffset`, `sort`, and up to 6 extra stages per shader (all common
  `blendfunc`s). Surfaces also react to Godot omni/spot lights.
- **Sky** - `skyparms` skybox and cloud layers, plus `q3map_sun` as a `DirectionalLight3D`.
- **Fog** - `fogparms` fog brushes as `FogVolume`s.
- **Entities** (nothing game-specific is instanced - you attach the behaviour):
  - `Entities/` - one `Marker3D` per point entity. Its `classname` is a node **group**, the full key/value
    dictionary is in meta `"entity"`, and -Z faces the entity's `angle`.
  - `Triggers/` - `Area3D` per `trigger_push` (meta `launch_velocity`) and `trigger_teleport`
    (meta `destination`, `destination_yaw`).
  - `BrushEntities/` - `func_static`/`func_button`/... as `StaticBody3D`; `func_door`, `func_bobbing`,
    `func_rotating`, `func_train` as `AnimatableBody3D` with `brush_mover.gd` (simple door / bob / spin / path).

Not supported: BSPs other than IBSP 46/47 (no Q1/Q2/Q3-engine variants), vertex lighting beyond baked
vertex colours, `q3map_` surface lights, `tcGen vector`, `alphaGen`.

## Requirements

- Godot 4.8
- A copy of the game data you own: a `.pk3` containing `maps/*.bsp`, `scripts/*.shader`, `textures/`
  (e.g. Quake Live `baseq3/pak00.pk3`, Quake 3 `baseq3/pak0.pk3`).
- Python 3 only if you edit the shader generator (`gen_ql_common.py`).

**No game assets are included in this repo, and generated output is derived from copyrighted data -
don't commit or redistribute it.** (`maps*/` is gitignored.)

## Install

Either use this repo directly as a Godot project, or copy `addons/bsp_importer/` into your own project
(keep the folder name: the scripts refer to `res://addons/bsp_importer/`).

## Run

```sh
godot --headless --path . --script res://addons/bsp_importer/import_bsp.gd -- \
    --pak "/path/to/baseq3/pak00.pk3" aerowalk campgrounds
```

Options (after `--`):

| option | default | |
|---|---|---|
| `--pak FILE` | required | the `.pk3` to read |
| `--out DIR` | `res://maps` | output folder |
| `--scale S` | `0.04` | metres per Quake unit (0.04 = player is about 1.8 m tall) |
| `--gravity G` | `800 * scale` | m/s^2 used to solve `trigger_push` launch velocities |
| `--textures-only` | off | extract textures and exit |
| `mapname ...` | | map names without `maps/` or `.bsp` |

The first run extracts textures and then re-launches Godot once with `--import` so the materials can
reference them. Open `res://maps/<map>.tscn` in the editor, or instance it from code:

```gdscript
var level := load("res://maps/aerowalk.tscn").instantiate()
add_child(level)
var spawns := get_tree().get_nodes_in_group("info_player_deathmatch")
```

Run under a virtual display if you render in a test script: `xvfb-run -a godot --path . -s script.gd`.

## Using the entities

```gdscript
for area in $Triggers.get_children():
    if area.is_in_group("trigger_push"):
        area.body_entered.connect(func(b): b.velocity = area.get_meta("launch_velocity"))
```

Original key/values (`target`, `targetname`, `spawnflags`, `wait`, ...) are in `get_meta("entity")`.

## Layout

```
addons/bsp_importer/
  import_bsp.gd         CLI entry point
  bsp_importer.gd       BspImporter: BSP + shader parsing, mesh / collision / entity builders
  brush_mover.gd        tiny mover for func_door / bobbing / rotating / train
  ql_*.gdshader(inc)    generated-from-script materials; gen_ql_common.py regenerates ql_common.gdshaderinc
```

## License

MIT for the code (see `LICENSE`). Quake is a trademark of id Software / ZeniMax; this project is not
affiliated with them.
