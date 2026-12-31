class_name OceanRoot
extends Node3D
## Builds the ocean from an OceanConfiguration (PROJECT_DESIGN.md 7.2) and owns the
## ocean-space shader state shared by everything underwater.
##
## Layers (02_WATER_RENDERING.md 2.21):
##   - ShellSurface / ShellWalls : OPAQUE far boundary (back faces of the closed ocean mesh).
##   - UnderwaterRoot props      : opaque objects shaded by underwater_object.gdshader.
##   - WaterSurface / WaterWalls : near boundary, nearly transparent highlight layers.
##
## Topology is generated once here; waves are animated entirely in shaders.
## Space: this node is the ocean-local origin. Everything below is ocean-local.
## Scale of this node must stay 1 so optical distances survive the world->ocean conversion.

const SURFACE_SHADER := preload("res://shaders/water/water_surface.gdshader")
const WALL_SHADER := preload("res://shaders/water/water_wall.gdshader")
const SHELL_SHADER := preload("res://shaders/water/water_shell.gdshader")
const UNDERWATER_SHADER := preload("res://shaders/underwater/underwater_object.gdshader")
const SKY_PARAMETERS := ["sky_color", "sky_zenith_color", "reflection_detail", "ripple_strength"]
const SNELL_PARAMETERS := ["water_ior", "snell_eye_depth"]
const DEFAULT_CONFIGURATION := "res://resources/ocean/default_ocean.tres"

## Shader debug views cycled with F4 (see ocean_globals.gdshaderinc for meanings).
const DEBUG_MODES: Array[int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10]
const DEBUG_NAMES: Dictionary = {
	0: "final", 1: "ocean position", 2: "normal", 3: "vertical depth", 4: "optical distance",
	5: "transmission", 6: "caustics", 7: "wave height", 8: "foam", 10: "boundary mask",
}

@export var configuration: OceanConfiguration

const PALETTE_PARAMETERS := ["painted_sea", "painted_density", "painted_deep", "painted_crest", "depth_murk", "depth_murk_start"]

@onready var _surface: MeshInstance3D = $WaterSurface
@onready var _walls: MeshInstance3D = $WaterWalls
@onready var _waves: WaveController = $WaveController

var _shell_surface: MeshInstance3D
var _shell_walls: MeshInstance3D
## Live F6 overrides also apply to materials registered after the change.
var _palette: Dictionary = {}
var _lamp_position := Vector3.ZERO
var _lamp_energy := 0.0
var _lamp_color := Color.WHITE
## Every material that reads ocean_globals.gdshaderinc uniforms.
var _ocean_materials: Array[ShaderMaterial] = []
var _last_world_to_ocean := Transform3D()
var _has_pushed_transform: bool = false
var _debug_mode: int = 0
## Current time-of-day lighting (DaylightSystem). Null = the configuration's static midday look.
var _daylight: DaylightModel.State


func _ready() -> void:
	if configuration == null:
		configuration = load(DEFAULT_CONFIGURATION) as OceanConfiguration
	_shell_surface = _get_or_create_instance("ShellSurface")
	_shell_walls = _get_or_create_instance("ShellWalls")
	rebuild()


func _process(_delta: float) -> void:
	_push_world_to_ocean()


func get_wave_controller() -> WaveController:
	return _waves


func get_debug_mode() -> int:
	return _debug_mode


func get_debug_mode_name() -> String:
	return str(DEBUG_NAMES.get(_debug_mode, "unknown"))


## Applies time-of-day lighting to every ocean material, including ones registered later.
## Only uniforms change: no shader recompiles, no mesh work.
func set_daylight(state: DaylightModel.State) -> void:
	_daylight = state
	for material: ShaderMaterial in _ocean_materials:
		_apply_daylight(material)


func get_daylight() -> DaylightModel.State:
	return _daylight


## A uniform of the near water surface (tuning panel); falls back to the shader's default.
func get_surface_parameter(parameter: String) -> Variant:
	var material := _surface.material_override as ShaderMaterial
	if parameter in SNELL_PARAMETERS:
		material = _shell_surface.material_override as ShaderMaterial
	var value: Variant = material.get_shader_parameter(parameter)
	if value == null:
		value = RenderingServer.shader_get_parameter_default(material.shader.get_rid(), parameter)
	return value


## The unshaded surface, shell and submerged objects share one ocean-local lamp.
func set_lantern_position(point: Vector3) -> void:
	_lamp_position = point
	for material: ShaderMaterial in _ocean_materials:
		material.set_shader_parameter("lamp_position", point)


func set_lantern_light(color: Color, energy: float) -> void:
	_lamp_color = color
	_lamp_energy = energy
	for material: ShaderMaterial in _ocean_materials:
		material.set_shader_parameter("lamp_color", color)
		material.set_shader_parameter("lamp_energy", energy)


func set_surface_parameter(parameter: String, value: Variant) -> void:
	if parameter in PALETTE_PARAMETERS:
		_palette[parameter] = value
		for material: ShaderMaterial in _ocean_materials:
			material.set_shader_parameter(parameter, value)
		return
	if parameter in SKY_PARAMETERS or parameter in SNELL_PARAMETERS:
		(_shell_surface.material_override as ShaderMaterial).set_shader_parameter(parameter, value)
	if parameter not in SNELL_PARAMETERS:
		(_surface.material_override as ShaderMaterial).set_shader_parameter(parameter, value)


## Shader debug view (02_WATER_RENDERING.md 2.24). 0 = normal rendering.
func set_debug_mode(mode: int) -> void:
	_debug_mode = mode
	for material: ShaderMaterial in _ocean_materials:
		material.set_shader_parameter("debug_mode", _debug_mode)


func cycle_debug_mode() -> void:
	var index := DEBUG_MODES.find(_debug_mode)
	set_debug_mode(DEBUG_MODES[(index + 1) % DEBUG_MODES.size()])


## Gives [param material] the shared ocean uniforms (bounds, colors, light, caustics,
## world->ocean transform). It keeps receiving updates while the diorama rotates.
## With [param follow_waves] it also receives the wave arrays and clock.
func register_ocean_material(material: ShaderMaterial, follow_waves: bool = false) -> void:
	if not _ocean_materials.has(material):
		_ocean_materials.append(material)
	_apply_style(material)
	material.set_shader_parameter("world_to_ocean", Projection(global_transform.affine_inverse()))
	if follow_waves:
		_waves.register_material(material)
	else:
		_waves.register_time_material(material)


## Creates an opaque underwater material for a prop; props call this instead of building
## their own ShaderMaterial so every prop gets the same optics.
func make_underwater_material(albedo: Color) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = UNDERWATER_SHADER
	material.set_shader_parameter("albedo", albedo)
	register_ocean_material(material)
	return material


func get_registered_material_count() -> int:
	return _ocean_materials.size()


## Regenerates meshes and materials from [member configuration].
func rebuild() -> void:
	_ocean_materials.clear()
	for parameter: String in PALETTE_PARAMETERS:
		_palette[parameter] = configuration.get(parameter)
	_has_pushed_transform = false

	var cells := configuration.surface_cells
	var size := OceanBounds.SIZE

	var surface_mesh := OceanMeshBuilder.create_surface(size.x, size.z, OceanBounds.SURFACE_HEIGHT, cells)
	var wall_mesh := OceanMeshBuilder.create_walls(
		size.x, size.z, OceanBounds.SURFACE_HEIGHT, OceanBounds.FLOOR_HEIGHT, cells,
	)
	# The shell reuses the near-boundary meshes: same vertices, only the culling differs.
	for instance: MeshInstance3D in [_surface, _shell_surface]:
		instance.mesh = surface_mesh
	for instance: MeshInstance3D in [_walls, _shell_walls]:
		instance.mesh = wall_mesh
	# The meshes are built in ocean space, so their nodes must sit exactly at the ocean origin. A stray
	# editor drag once left WaterSurface offset and drew a second, shifted water surface.
	for instance: MeshInstance3D in [_surface, _walls, _shell_surface, _shell_walls]:
		instance.transform = Transform3D.IDENTITY
	# Shader-displaced vertices leave the static mesh bounds; keep them from being culled.
	for instance: MeshInstance3D in [_surface, _walls, _shell_surface, _shell_walls]:
		instance.extra_cull_margin = configuration.extra_cull_margin

	_surface.material_override = _make_material(SURFACE_SHADER)
	_walls.material_override = _make_material(WALL_SHADER)
	_shell_surface.material_override = _make_material(SHELL_SHADER)
	_shell_surface.material_override.set_shader_parameter("is_surface", true)
	_shell_walls.material_override = _make_material(SHELL_SHADER)
	_shell_walls.material_override.set_shader_parameter("is_surface", false)

	var surface_material: ShaderMaterial = _surface.material_override
	for parameter: String in SKY_PARAMETERS + SNELL_PARAMETERS:
		set_surface_parameter(parameter, configuration.get(parameter))
	surface_material.set_shader_parameter("rim_color", configuration.waterline_color)
	for parameter: String in [
		"foam_color", "foam_amount",
		"painted_churn", "painted_fft_foam", "night_opacity", "sea_color", "sea_opacity",
		"foam_detail_map", "foam_detail", "foam_detail_scale",
		"base_reflection", "minimum_opacity", "maximum_opacity",
		"slope_opacity", "sun_roughness", "scatter_strength", "glint_strength",
	]:
		surface_material.set_shader_parameter(parameter, configuration.get(parameter))
	var wall_material: ShaderMaterial = _walls.material_override
	wall_material.set_shader_parameter("edge_color", configuration.waterline_color)

	_waves.set_wave_settings(configuration.wave_settings)
	for material: ShaderMaterial in _ocean_materials:
		_waves.register_material(material)
	set_debug_mode(_debug_mode)


func _get_or_create_instance(instance_name: String) -> MeshInstance3D:
	var instance := get_node_or_null(instance_name) as MeshInstance3D
	if instance == null:
		instance = MeshInstance3D.new()
		instance.name = instance_name
		add_child(instance)
	return instance


func _make_material(shader: Shader) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = shader
	_ocean_materials.append(material)
	_apply_style(material)
	material.set_shader_parameter("world_to_ocean", Projection(global_transform.affine_inverse()))
	return material


func _apply_style(material: ShaderMaterial) -> void:
	for parameter: String in PALETTE_PARAMETERS:
		material.set_shader_parameter(parameter, _palette[parameter])
	material.set_shader_parameter("lamp_position", _lamp_position)
	material.set_shader_parameter("lamp_color", _lamp_color)
	material.set_shader_parameter("lamp_energy", _lamp_energy)
	material.set_shader_parameter("lantern_shaft_length", configuration.lantern_shaft_length)
	material.set_shader_parameter("lantern_shaft_strength", configuration.lantern_shaft_strength)
	var bounds := OceanBounds.get_aabb()
	material.set_shader_parameter("ocean_bounds_min", bounds.position)
	material.set_shader_parameter("ocean_bounds_max", bounds.end)
	material.set_shader_parameter("ocean_shallow_color", configuration.shallow_color)
	material.set_shader_parameter("ocean_mid_color", configuration.mid_color)
	material.set_shader_parameter("ocean_deep_color", configuration.deep_color)
	material.set_shader_parameter("ocean_absorption", configuration.absorption)
	material.set_shader_parameter("ocean_backdrop_color", configuration.backdrop_color)
	material.set_shader_parameter("ocean_light_direction", configuration.sun_direction.normalized())
	material.set_shader_parameter("ocean_ambient", configuration.ambient)
	material.set_shader_parameter("ocean_caustic_color", configuration.caustic_color)
	material.set_shader_parameter("ocean_caustic_intensity", configuration.caustic_intensity)
	material.set_shader_parameter("ocean_caustic_scale", configuration.caustic_scale)
	material.set_shader_parameter("ocean_caustic_slowdown", configuration.caustic_slowdown)
	material.set_shader_parameter("ocean_caustic_breathing", configuration.caustic_breathing)
	if configuration.caustic_texture != null:
		material.set_shader_parameter("ocean_caustic_map", configuration.caustic_texture)
	material.set_shader_parameter("debug_mode", _debug_mode)
	_apply_daylight(material)


## Overrides the static lighting uniforms with the time-of-day state. No-op until a state is set.
func _apply_daylight(material: ShaderMaterial) -> void:
	if _daylight == null:
		return
	material.set_shader_parameter("ocean_light_direction", _daylight.light_direction)
	material.set_shader_parameter("ocean_ambient", _daylight.ambient)
	material.set_shader_parameter("night_mix", configuration.night_mix * (1.0 - _daylight.daylight))
	material.set_shader_parameter("ocean_sun_energy", _daylight.sun_energy)
	material.set_shader_parameter("ocean_daylight_tint", Vector3(_daylight.tint.r, _daylight.tint.g, _daylight.tint.b))
	material.set_shader_parameter("ocean_caustic_intensity", configuration.caustic_intensity * _daylight.caustic_scale)


## Keeps world_to_ocean current. Only touches the materials when the transform changed.
func _push_world_to_ocean() -> void:
	var current := global_transform
	if _has_pushed_transform and current.is_equal_approx(_last_world_to_ocean):
		return
	_last_world_to_ocean = current
	_has_pushed_transform = true
	var matrix := Projection(current.affine_inverse())
	for material: ShaderMaterial in _ocean_materials:
		material.set_shader_parameter("world_to_ocean", matrix)
