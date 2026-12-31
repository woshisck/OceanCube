class_name FishingRig
extends Node
## Draws the fishing line and hook (visuals only). The rod itself is part of the hull model.
##
## Everything here is ocean-local: the line runs from the rod tip to the hook, in two pieces split
## where it crosses the animated water surface. The part above the water is a plain material;
## the part below and the hook use the shared underwater material, like every object in the water.
## While a fish is reeled in the hook rides on its mouth, so the line shortens by itself.

const LINE_RADIUS := 0.005
const HOOK_RADIUS := 0.035
const LINE_COLOR := Color(0.93, 0.93, 0.85)
const HOOK_COLOR := Color(0.95, 0.35, 0.2)

var _boat: Boat
var _fishing: FishingSystem
var _waves: WaveController
var _line_above: MeshInstance3D
var _line_below: MeshInstance3D
var _hook: MeshInstance3D


func setup(ocean: OceanRoot, boat: Boat, fishing: FishingSystem) -> void:
	_boat = boat
	_fishing = fishing
	_waves = ocean.get_wave_controller()

	var line_mesh := CylinderMesh.new()
	line_mesh.top_radius = LINE_RADIUS
	line_mesh.bottom_radius = LINE_RADIUS
	line_mesh.height = 1.0
	line_mesh.radial_segments = 4
	line_mesh.rings = 1

	var above_material := StandardMaterial3D.new()
	above_material.albedo_color = LINE_COLOR
	above_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_line_above = _make_piece("LineAbove", line_mesh, above_material, ocean)
	_line_below = _make_piece("LineBelow", line_mesh, ocean.make_underwater_material(LINE_COLOR), ocean)

	var hook_mesh := SphereMesh.new()
	hook_mesh.radius = HOOK_RADIUS
	hook_mesh.height = HOOK_RADIUS * 2.0
	hook_mesh.radial_segments = 10
	hook_mesh.rings = 5
	_hook = _make_piece("Hook", hook_mesh, ocean.make_underwater_material(HOOK_COLOR), ocean)
	advance()


func get_hook() -> MeshInstance3D:
	return _hook


func get_line_above() -> MeshInstance3D:
	return _line_above


func get_line_below() -> MeshInstance3D:
	return _line_below


func _process(_delta: float) -> void:
	advance()


## Moves the line and hook to match the fishing state. Public so tests can drive it.
func advance() -> void:
	if _boat == null:
		return
	var tip := _boat.get_rod_tip()
	var hook := _fishing.get_hook_position()
	var surface_y := OceanBounds.SURFACE_HEIGHT + _waves.sample_height(Vector2(tip.x, tip.z))
	if hook.y < surface_y and tip.y > surface_y:
		var crossing := tip.lerp(hook, (tip.y - surface_y) / (tip.y - hook.y))
		_place_segment(_line_above, tip, crossing)
		_place_segment(_line_below, crossing, hook)
	else:
		_place_segment(_line_above, tip, hook)
		_line_below.visible = false
	_hook.position = hook


func _make_piece(piece_name: String, mesh: Mesh, material: Material, parent: Node3D) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = piece_name
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)
	return instance


## Stretches the unit-height cylinder along Y so it spans from [param a] to [param b].
func _place_segment(instance: MeshInstance3D, a: Vector3, b: Vector3) -> void:
	var direction := b - a
	var length := direction.length()
	if length < 0.0005:
		instance.visible = false
		return
	instance.visible = true
	var axis := direction / length
	var turn := Quaternion(Vector3.UP, axis) if axis.dot(Vector3.UP) > -0.9999 else Quaternion(Vector3.RIGHT, PI)
	instance.transform = Transform3D(Basis(turn) * Basis.from_scale(Vector3(1.0, length, 1.0)), (a + b) * 0.5)
