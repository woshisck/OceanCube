class_name FishManager
extends Node3D
## Draws and drives the fish (PROJECT_DESIGN.md 20.6): one MultiMeshInstance3D per species,
## a FishSimulation for the behavior, and click selection.
##
## Child of OceanRoot, so every position is OCEAN-LOCAL and the fish rotate with the diorama.
## Rendering reads the simulation; the simulation never reads rendering.

signal selection_changed(description: String)

const FISH_SHADER := preload("res://shaders/fish/fish.gdshader")
const DEFAULT_SEED := 20260101

@export var species: Array[FishSpecies] = []
## Occasional wildlife passes, separate from the catchable schools.
@export var visitors: Array[FishSpecies] = []
@export var first_visit_seconds: float = 12.0
@export var visit_interval_seconds := Vector2(35.0, 85.0)
@export var random_seed: int = DEFAULT_SEED

var _simulation: FishSimulation
var _ocean: OceanRoot
var _waves: WaveController
var _habitat: FishHabitat
var _multimeshes: Array[MultiMesh] = []
var _selected: int = -1


func setup(ocean: OceanRoot, habitat: FishHabitat) -> void:
	_ocean = ocean
	_waves = ocean.get_wave_controller()
	_habitat = habitat
	_simulation = create_simulation()
	for child: Node in get_children():
		child.queue_free()
	_multimeshes.clear()
	for species_index: int in species.size():
		_build_species_instance(species[species_index])
	for visitor: FishSpecies in visitors:
		_build_species_instance(visitor, true)
	_upload()


## Independent school with the same seed, habitat and waves as the live one.
func create_simulation() -> FishSimulation:
	var simulation := FishSimulation.new()
	simulation.setup(species, _habitat, _surface_height, random_seed)
	simulation.setup_visitors(visitors, first_visit_seconds, visit_interval_seconds, random_seed)
	return simulation


func _surface_height(point: Vector2) -> float:
	return OceanBounds.SURFACE_HEIGHT + _waves.sample_height_approximate(point)


## The fish material of [param sp], registered with [param ocean] so it gets the water uniforms.
## Shared with the boat's deck display, which sets `above_water` on its own copy.
static func create_material(sp: FishSpecies, ocean: OceanRoot) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = FISH_SHADER
	material.set_shader_parameter("use_model_colors", sp.model != null)
	material.set_shader_parameter("primary_color", sp.primary_color)
	material.set_shader_parameter("secondary_color", sp.secondary_color)
	material.set_shader_parameter("stripe_count", sp.stripe_count)
	material.set_shader_parameter("color_variation", sp.color_variation)
	material.set_shader_parameter("vertical_tail", sp.vertical_tail)
	material.set_shader_parameter("tail_amplitude", sp.tail_amplitude * sp.body_length)
	ocean.register_ocean_material(material)
	return material


func get_simulation() -> FishSimulation:
	return _simulation


func get_fish_count() -> int:
	return 0 if _simulation == null else _simulation.count


## Fish currently in the water (the total minus the caught ones waiting to respawn).
func get_alive_count() -> int:
	return 0 if _simulation == null else _simulation.get_alive_count()


func get_selected_index() -> int:
	return _selected


## Steps the simulation and refreshes the instances. Public so tests can drive it.
func advance(delta: float) -> void:
	if _simulation == null:
		return
	_simulation.step(delta, _waves.minimum_surface_y())
	# A fish that is caught or being pulled in cannot stay selected.
	if _selected >= 0 and _simulation.alive[_selected] != FishSimulation.SWIMMING:
		_set_selected(-1)
	_upload()


func _process(delta: float) -> void:
	advance(delta)


## Selects the fish under [param screen_position] (viewport pixels) or clears the selection.
## Returns true when a fish was hit.
func select_at(screen_position: Vector2, camera: Camera3D) -> bool:
	if _simulation == null:
		return false
	var to_local := _ocean.global_transform.affine_inverse()
	var origin := to_local * camera.project_ray_origin(screen_position)
	var direction := (to_local.basis * camera.project_ray_normal(screen_position)).normalized()
	var best := -1
	var best_distance := INF
	for i: int in _simulation.count:
		if _simulation.alive[i] != FishSimulation.SWIMMING:
			continue
		var radius := _simulation.species[_simulation.species_of[i]].body_length * 0.6
		var to_fish := _simulation.positions[i] - origin
		var along := to_fish.dot(direction)
		if along < 0.0 or along >= best_distance:
			continue
		if (to_fish - direction * along).length() <= radius:
			best = i
			best_distance = along
	_set_selected(best)
	return best >= 0


func clear_selection() -> void:
	_set_selected(-1)


## Short text about the selected fish for the debug overlay; empty when nothing is selected.
func get_selection_text() -> String:
	if _selected < 0:
		return ""
	var sp := _simulation.species[_simulation.species_of[_selected]]
	var range_info := _simulation.get_species_range(_simulation.species_of[_selected])
	return "%s #%d  %s  depth %.2f  speed %.2f" % [
		sp.display_name, _selected - range_info.x + 1,
		FishSimulation.State.keys()[_simulation.states[_selected]],
		OceanBounds.SURFACE_HEIGHT - _simulation.positions[_selected].y,
		_simulation.velocities[_selected].length(),
	]


func _set_selected(index: int) -> void:
	if index == _selected:
		return
	_selected = index
	selection_changed.emit(get_selection_text())
	_upload()


func _build_species_instance(sp: FishSpecies, visitor: bool = false) -> void:
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = false
	multimesh.use_custom_data = true
	multimesh.mesh = FishMeshBuilder.for_species(sp)
	multimesh.instance_count = 1 if visitor else sp.count
	multimesh.custom_aabb = OceanBounds.get_aabb(0.5)

	var material := create_material(sp, _ocean)

	var instance := MultiMeshInstance3D.new()
	instance.name = "Fish_%s" % sp.display_name.replace(" ", "")
	instance.multimesh = multimesh
	instance.material_override = material
	add_child(instance)
	_multimeshes.append(multimesh)


func _upload() -> void:
	for index: int in visitors.size():
		var batch := _multimeshes[species.size() + index]
		var active := index == _simulation.visitor_index
		batch.visible_instance_count = 1 if active else 0
		if active:
			var pose := Basis.looking_at(_simulation.visitor_direction).scaled(Vector3.ONE * _simulation.visitor_scale)
			batch.set_instance_transform(0, Transform3D(pose, _simulation.visitor_position))
			batch.set_instance_custom_data(0, Color(_simulation.visitor_phase, 0.5, 1.0, 0.0))
	for species_index: int in species.size():
		var sp := _simulation.species[species_index]
		var multimesh := _multimeshes[species_index]
		var range_info := _simulation.get_species_range(species_index)
		for k: int in range_info.y:
			var i := range_info.x + k
			var state := _simulation.alive[i]
			if state == FishSimulation.GONE:
				# Caught: collapse the instance instead of resizing the MultiMesh.
				multimesh.set_instance_transform(k, Transform3D(Basis.from_scale(Vector3.ZERO), _simulation.positions[i]))
				continue
			var basis := Basis(_simulation.orientations[i])
			if _simulation.scales[i] != 1.0:
				basis = basis.scaled(Vector3.ONE * _simulation.scales[i])
			multimesh.set_instance_transform(k, Transform3D(basis, _simulation.positions[i]))
			var speed_ratio := _simulation.velocities[i].length() / sp.cruise_speed
			# A hooked fish thrashes at full tail speed.
			var swim_intensity := 1.0 if state == FishSimulation.BEING_CAUGHT else clampf(0.4 + 0.6 * speed_ratio, 0.3, 1.0)
			multimesh.set_instance_custom_data(k, Color(
				_simulation.phases[i],
				_simulation.variation[i],
				swim_intensity,
				1.0 if i == _selected else 0.0,
			))
