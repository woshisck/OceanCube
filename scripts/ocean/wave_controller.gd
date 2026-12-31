class_name WaveController
extends Node
## Ocean simulation clock + wave data distribution (02_WATER_RENDERING.md 2.11).
##
## One clock drives every consumer: the surface and wall shaders get the same
## per-wave phases this frame, and the CPU sampler (boat buoyancy later)
## evaluates the same packed arrays with the same phases.
##
## Diorama rotation never touches this: waves live in ocean-local XZ.

@export var time_scale: float = 1.0
@export var paused: bool = false

## Seconds of simulated time (double precision on the CPU).
var simulation_time: float = 0.0

var _settings: WaveSettings
var _shape := PackedVector4Array()
var _max_swell := 0.0
var _phases := PackedFloat32Array()
var _count: int = 0
var _chop := Vector3.ZERO
var _fft: OceanFft
var _low_power: bool = false
var _materials: Array[ShaderMaterial] = []
var _time_materials: Array[ShaderMaterial] = []

## Caustic scroll time wraps here. Every scroll offset in caustics.gdshaderinc is an integer
## multiple of this period's fraction at the wrap, so the pattern does not jump and float
## precision never degrades during a long session.
const CAUSTIC_TIME_PERIOD := 1000.0


func set_wave_settings(settings: WaveSettings) -> void:
	_settings = settings
	_shape = settings.pack_shape()
	_max_swell = 0.0
	for wave: Vector4 in _shape:
		_max_swell += absf(wave.z)
	_count = settings.get_layer_count()
	_chop = settings.pack_chop()
	_phases = settings.compute_phases(simulation_time)
	_release_fft()
	if settings.fft != null and settings.fft.enabled and OceanFft.is_supported():
		_fft = OceanFft.new()
		_fft.low_power = _low_power
		_fft.setup(settings.fft)
		_fft.height_field.edge_fade = settings.edge_fade
		_fft.update(get_caustic_time(), 0.0)
	for material: ShaderMaterial in _materials:
		_push_all(material)


## Pushes live edits of the current WaveSettings (tuning panel). Adding or removing
## cascades, or toggling fft.enabled, needs set_wave_settings() instead.
func apply_tuning() -> void:
	_chop = _settings.pack_chop()
	if _fft != null:
		_fft.height_field.edge_fade = _settings.edge_fade
		_fft.apply_settings()
	for material: ShaderMaterial in _materials:
		_push_all(material)


## Slows the FFT simulation down (the Gerstner sea costs nothing to update).
func set_low_power(enabled: bool) -> void:
	_low_power = enabled
	if _fft != null:
		_fft.low_power = enabled


func is_fft_active() -> bool:
	return _fft != null


func get_fft() -> OceanFft:
	return _fft


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_release_fft()


func _release_fft() -> void:
	if _fft == null:
		return
	for material: ShaderMaterial in _materials:
		material.set_shader_parameter("fft_enabled", false)
		material.set_shader_parameter("fft_displacements", null)
		material.set_shader_parameter("fft_normals", null)
	_fft.free_gpu()
	_fft = null


## Materials receive the wave shape once and the phases every frame.
func register_material(material: ShaderMaterial) -> void:
	if _materials.has(material):
		return
	_materials.append(material)
	material.set_shader_parameter("ocean_caustic_time", get_caustic_time())
	if _settings != null:
		_push_all(material)


## For materials that only need the simulation clock (underwater props: caustics), not the waves.
func register_time_material(material: ShaderMaterial) -> void:
	if _time_materials.has(material):
		return
	_time_materials.append(material)
	material.set_shader_parameter("ocean_caustic_time", get_caustic_time())


## Simulation time wrapped for the caustic shader.
func get_caustic_time() -> float:
	return fposmod(simulation_time, CAUSTIC_TIME_PERIOD)


func get_settings() -> WaveSettings:
	return _settings


func get_phases() -> PackedFloat32Array:
	return _phases


## Vector3(height, dh/dx, dh/dz) at an ocean-local XZ point, at the current time.
func sample(point: Vector2) -> Vector3:
	if _fft != null:
		var field := _fft.height_field
		var step := 0.05
		return Vector3(
			field.height_at(point),
			(field.height_at(point + Vector2(step, 0.0)) - field.height_at(point - Vector2(step, 0.0))) / (2.0 * step),
			(field.height_at(point + Vector2(0.0, step)) - field.height_at(point - Vector2(0.0, step))) / (2.0 * step),
		)
	return WaveSampler.evaluate(_shape, _phases, _count, point, _chop)


func sample_height(point: Vector2) -> float:
	if _fft != null:
		return _fft.height_field.height_at(point)
	return sample(point).x


## Cheap height that ignores the sideways Gerstner motion (off by a few hundredths of a unit).
## For callers that only need a rough ceiling many times per frame, such as fish.
func sample_height_approximate(point: Vector2) -> float:
	if _fft != null:
		return _fft.height_field.displacement(point).y
	return WaveSampler.evaluate(_shape, _phases, _count, point).x


## Conservative trough of the active sampler, including float32 rounding.
func minimum_surface_y() -> float:
	var amplitude := _fft.height_field.height_limit if _fft != null else _max_swell
	return OceanBounds.SURFACE_HEIGHT - amplitude - 0.000001


func sample_normal(point: Vector2) -> Vector3:
	if _fft != null:
		var slope := sample(point)
		return Vector3(-slope.y, 1.0, -slope.z).normalized()
	return WaveSampler.normal(_shape, _phases, _count, point, _chop)


## Advances the clock. Called every frame; public so tests can step it.
func advance(delta: float) -> void:
	if paused or _settings == null:
		return
	simulation_time += delta * time_scale
	_phases = _settings.compute_phases(simulation_time)
	# Hidden windows still tick. Keep the clock running and use the last height
	# field until rendering resumes, without submitting invisible FFT work.
	var caustic_time := get_caustic_time()
	if _fft != null and RenderingServer.render_loop_enabled:
		_fft.update(caustic_time, delta * time_scale)
	for material: ShaderMaterial in _materials:
		material.set_shader_parameter("wave_phase", _phases)
		material.set_shader_parameter("ocean_caustic_time", caustic_time)
	for material: ShaderMaterial in _time_materials:
		material.set_shader_parameter("ocean_caustic_time", caustic_time)


func _process(delta: float) -> void:
	advance(delta)


func _push_all(material: ShaderMaterial) -> void:
	material.set_shader_parameter("wave_count", _count)
	material.set_shader_parameter("wave_chop", _chop)
	material.set_shader_parameter("wave_shape", _shape)
	material.set_shader_parameter("wave_phase", _phases)
	material.set_shader_parameter("fft_enabled", _fft != null)
	if _fft != null:
		material.set_shader_parameter("fft_cascade_count", _fft.get_cascade_count())
		material.set_shader_parameter("fft_cascades", _fft.pack_cascades())
		material.set_shader_parameter("fft_choppiness", _fft.height_field.choppiness)
		material.set_shader_parameter("fft_height_limit", _fft.height_field.height_limit)
		material.set_shader_parameter("fft_displacements", _fft.displacement_maps)
		material.set_shader_parameter("fft_normals", _fft.normal_maps)
