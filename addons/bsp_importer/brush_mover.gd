class_name BrushMover
extends AnimatableBody3D
## Moving BSP brush entity (func_bobbing / rotating / door / train). Configured by the BSP importer.

@export_enum("none", "bobbing", "rotating", "door", "train") var kind := "none"
@export var axis := Vector3.UP
@export var amount := 1.0       ## bobbing height / door travel (m)
@export var period := 4.0       ## bobbing seconds per cycle
@export var phase := 0.0
@export var speed := 1.0        ## rotating deg/s, door/train m/s
@export var wait := 2.0         ## door stay-open seconds
@export var points := PackedVector3Array()
@export var trigger_box := AABB()

var _home := Vector3.ZERO
var _t := 0.0
var _open := 0.0       # door: 0..amount
var _hold := 0.0
var _seg := 0


func _ready() -> void:
	_home = position
	if kind == "door":
		var area := Area3D.new()
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = trigger_box.size + Vector3.ONE * 2.0
		cs.shape = box
		area.add_child(cs)
		area.collision_layer = 0
		area.collision_mask = 1
		area.position = trigger_box.get_center() - position
		add_child(area)
		area.body_entered.connect(func(b: Node3D) -> void:
			if b is CharacterBody3D: _hold = wait)
		area.body_exited.connect(func(_b: Node3D) -> void: _hold = minf(_hold, 0.5))
		set_physics_process(true)
	elif kind == "none":
		set_physics_process(false)


func _physics_process(dt: float) -> void:
	_t += dt
	match kind:
		"bobbing":
			position = _home + axis * amount * sin((_t / period + phase) * TAU)
		"rotating":
			rotate(axis, deg_to_rad(speed) * dt)
		"door":
			_hold = maxf(_hold - dt, 0.0)
			_open = move_toward(_open, amount if _hold > 0.0 else 0.0, speed * dt)
			position = _home + axis * _open
		"train":
			if points.size() < 2:
				return
			var nxt := points[(_seg + 1) % points.size()]
			position = position.move_toward(nxt, speed * dt)
			if position.is_equal_approx(nxt):
				_seg = (_seg + 1) % points.size()
