class_name Boat
extends Node3D
## Fishing boat that rides the animated surface (PROJECT_DESIGN.md 19).
##
## Hierarchy (all ocean-local, so the boat rotates with the diorama and nothing here ever
## touches world gravity or the world transform):
##   Boat   : position (x, SURFACE_HEIGHT, z) and yaw only - the "heading frame", on the resting waterline
##   |- Hull : smoothed height, pitch, roll
##   |- Wake : flat strip behind the stern, shader-lifted onto the surface
##
## The boat never leaves the middle of the cube: its journey (TravelSystem) only gives the heading and the
## speed; the seabed scrolls past it. Simulation (BuoyancySolver) is separate from the visuals (BoatModel + shader).
## It reads waves from the shared WaveController: the same packed arrays and the same phases
## the GPU surface uses this frame, so it cannot drift from the visible water.

const WAKE_SHADER := preload("res://shaders/effects/boat_wake.gdshader")
## How far below the hull center fish being caught are pulled (ocean units).
const CATCH_DEPTH := 0.12

@export var settings: BoatSettings

var _ocean: OceanRoot
var _lamp: OmniLight3D
var _glass: StandardMaterial3D
var _waves: WaveController
var _travel: TravelSystem
var _wake_material: ShaderMaterial
var _wake_strength: float = -1.0
var _hull: Node3D
var _wake: MeshInstance3D
var _height: float = 0.0
var _orientation := Quaternion.IDENTITY
var _target := Vector3.ZERO
var _initialized: bool = false


func _ready() -> void:
	if settings == null:
		settings = load("res://resources/boat/default_boat.tres") as BoatSettings


## [param travel] gives the heading and the speed; without it the boat rides at anchor, bow to the north.
func setup(ocean: OceanRoot, travel: TravelSystem = null) -> void:
	_travel = travel
	_waves = ocean.get_wave_controller()

	_hull = BoatModel.create_hull()
	add_child(_hull)
	_ocean = ocean
	_lamp = OmniLight3D.new()
	_lamp.name = "Light"
	_lamp.light_color = settings.lantern_color
	_lamp.omni_range = settings.lantern_range
	_lamp.shadow_enabled = false
	_lamp.visible = false
	_hull.get_node("Lantern").add_child(_lamp)
	_glass = (_hull.get_node("Lantern/Glass") as MeshInstance3D).material_override as StandardMaterial3D
	_glass.emission = settings.lantern_color
	_ocean.set_surface_parameter("lamp_range", settings.lantern_range)

	_wake = MeshInstance3D.new()
	_wake.name = "Wake"
	_wake.mesh = BoatModel.create_wake_mesh()
	# The shader displaces vertices; keep the wake from being culled by its flat bounds.
	_wake.extra_cull_margin = 0.5
	var wake_material := ShaderMaterial.new()
	wake_material.shader = WAKE_SHADER
	wake_material.set_shader_parameter("strength", 0.0)
	_wake_material = wake_material
	_wake_strength = -1.0
	# Draw after the water surface, which is also transparent.
	wake_material.render_priority = 2
	_wake.material_override = wake_material
	_wake.visible = false
	add_child(_wake)
	ocean.register_ocean_material(wake_material, true)

	_initialized = false
	advance(0.0)


func _process(delta: float) -> void:
	advance(delta)


## Speed of the journey in ocean units per second (0 at anchor or without a TravelSystem).
func get_speed() -> float:
	return 0.0 if _travel == null else _travel.travel.speed


func get_hull() -> Node3D:
	return _hull


func get_wake() -> MeshInstance3D:
	return _wake


## Ocean-local position of the rod tip: follows the route, the heading and the hull's pitch and roll.
func get_rod_tip() -> Vector3:
	return transform * (_hull.transform * BoatModel.ROD_TIP)


## Ocean-local rest position of the hook: under the rod tip, [param depth] below the water surface there.
func get_hook_rest_position(depth: float) -> Vector3:
	var tip := get_rod_tip()
	var surface := OceanBounds.SURFACE_HEIGHT + _waves.sample_height(Vector2(tip.x, tip.z))
	return Vector3(tip.x, surface - depth, tip.z)


## Ocean-local point just under the hull where hooked fish are pulled to. Follows the route and the waves.
func get_catch_point() -> Vector3:
	return Vector3(position.x, position.y + _height - CATCH_DEPTH, position.z)


## Raw buoyancy result of the last update: Vector3(height, pitch, roll).
func get_target() -> Vector3:
	return _target


## Smoothed hull height relative to the resting water level (OceanBounds.SURFACE_HEIGHT),
## i.e. in the same units as the wave displacement.
func get_hull_height() -> float:
	return _height


## Hull height minus the MEAN water height over the hull footprint (7 x 3 samples).
## Near zero when the boat rides the visible surface. Debug/test use only: it is not called per frame.
func get_surface_error() -> float:
	var forward := BuoyancySolver.forward_vector(rotation.y)
	var right := Vector2(cos(rotation.y), -sin(rotation.y))
	var center := Vector2(position.x, position.z)
	var sum := 0.0
	var count := 0
	for along: int in range(-3, 4):
		for across: int in range(-1, 2):
			var point := center + forward * (float(along) / 3.0 * settings.sample_length * 0.5) + right * (float(across) * settings.sample_width * 0.5)
			sum += _waves.sample_height(point)
			count += 1
	return _height - sum / float(count) - settings.height_offset


## Turns to the heading of the journey, rides the waves and draws the wake for the current speed.
## Public so tests can step it.
func advance(delta: float) -> void:
	if _waves == null:
		return
	var yaw := 0.0
	var speed_fraction := 0.0
	if _travel != null:
		yaw = _travel.travel.heading
		speed_fraction = _travel.travel.get_speed_fraction()
	position = Vector3(0.0, OceanBounds.SURFACE_HEIGHT, 0.0)
	if not _initialized or not is_equal_approx(rotation.y, yaw):
		_ocean.set_surface_parameter("hull_forward", BuoyancySolver.forward_vector(yaw))
	rotation = Vector3(0.0, yaw, 0.0)
	_update_wake(speed_fraction)

	_target = BuoyancySolver.solve(
		_waves.sample_height, Vector2.ZERO, yaw,
		settings.sample_length, settings.sample_width,
	)
	var target_height := _target.x + settings.height_offset
	# Yaw is already applied by this node, so the hull only carries pitch and roll.
	var target_orientation := BuoyancySolver.orientation(0.0, _target.y, _target.z)

	if not _initialized:
		_height = target_height
		_orientation = target_orientation
		_initialized = true
	else:
		# Frame-rate independent exponential smoothing (design doc 19.5).
		var weight := 1.0 - exp(-settings.response_speed * delta)
		_height = lerpf(_height, target_height, weight)
		_orientation = _orientation.slerp(target_orientation, weight)

	_hull.position = Vector3(0.0, _height, 0.0)
	_hull.quaternion = _orientation
	if _lamp.visible:
		_ocean.set_lantern_position(transform * (_hull.transform * BoatModel.LANTERN))


func update_lantern(state: DaylightModel.State) -> void:
	var energy := settings.lantern_energy * (1.0 - state.daylight)
	_lamp.light_energy = energy
	_lamp.visible = energy > 0.0
	_glass.emission_enabled = _lamp.visible
	_glass.emission_energy_multiplier = energy * 5.0
	_ocean.set_lantern_light(settings.lantern_color, energy)
	_ocean.set_lantern_position(transform * (_hull.transform * BoatModel.LANTERN))


## The wake grows with the speed and is gone when the boat is at anchor.
func _update_wake(speed_fraction: float) -> void:
	var strength := settings.wake_strength * speed_fraction if settings.wake_enabled else 0.0
	if is_equal_approx(strength, _wake_strength):
		return
	_wake_strength = strength
	_wake_material.set_shader_parameter("strength", strength)
	_wake.visible = strength > 0.01
