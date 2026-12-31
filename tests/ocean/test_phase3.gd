extends "res://tests/isolated_scene.gd"
## Headless logic tests for Phase 3 (underwater rendering): configuration, material wiring,
## ocean-space transform updates, caustic clock, debug modes, props placement, and a CPU
## model of the optics math. Shader compilation and GPU output are NOT covered here; the
## real-window scene tests/ocean/inspect_water_optics.tscn covers them.
##
##   godot --headless --path . res://tests/ocean/test_phase3.tscn

var _checks: int = 0
var _failures: int = 0


func _ready() -> void:
	_run.call_deferred()


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("  PASS  ", label)
	else:
		_failures += 1
		printerr("  FAIL  ", label)


func _run() -> void:
	_test_configuration()
	_test_includes()
	_test_surface_mask()
	await _test_scene()

	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _test_configuration() -> void:
	print("\n[configuration]")
	var config := load("res://resources/ocean/default_ocean.tres") as OceanConfiguration
	_check(config != null, "default ocean configuration loads")
	_check(config.caustic_texture != null, "configuration references a caustic texture")
	_check(config.absorption.x > config.absorption.y and config.absorption.y > config.absorption.z, "red is absorbed fastest, then green, then blue")
	_check(minf(config.absorption.x, minf(config.absorption.y, config.absorption.z)) > 0.0, "absorption is positive on every channel")
	_check(config.sun_direction.y < 0.0, "sunlight travels downward")
	var brightness := func(c: Color) -> float: return c.get_luminance()
	_check(brightness.call(config.shallow_color) > brightness.call(config.mid_color) and brightness.call(config.mid_color) > brightness.call(config.deep_color), "water gets darker with depth: shallow > mid > deep")


func _test_includes() -> void:
	print("\n[shader includes]")
	var names := ["ocean_globals", "ocean_space", "water_optics", "caustics", "underwater", "waves"]
	for include_name: String in names:
		var path := "res://shaders/includes/%s.gdshaderinc" % include_name
		var text := FileAccess.get_file_as_string(path)
		var guard := "%s_INCLUDED" % include_name.to_upper()
		_check(text.contains("#ifndef " + guard) and text.contains("#define " + guard), "%s has an include guard" % include_name)
	var shell := FileAccess.get_file_as_string("res://shaders/water/water_shell.gdshader")
	_check(not shell.contains("caustic_lighting(") and not shell.contains("caustic_pattern("), "the water shell draws no caustics (open water where the bed leaves the cube)")
	var optics := FileAccess.get_file_as_string("res://shaders/includes/water_optics.gdshaderinc")
	_check(not optics.contains("uniform ") and not optics.contains("#include"), "water_optics stays pure (no uniforms or includes) so it can be tested on the GPU")


func _test_surface_mask() -> void:
	print("\n[surface mesh]")
	var mesh := OceanMeshBuilder.create_surface(4.0, 4.0, 2.0, 8)
	var colors: PackedColorArray = mesh.surface_get_arrays(0)[Mesh.ARRAY_COLOR]
	var all_one := colors.size() == 81
	for color: Color in colors:
		all_one = all_one and is_equal_approx(color.r, 1.0)
	_check(all_one, "surface vertices carry displacement mask R = 1")


func _test_scene() -> void:
	print("\n[scene integration]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var pivot: Node3D = main.get_node("World/DioramaPivot")
	var waves := ocean.get_wave_controller()
	waves.set_process(false)

	for node_name: String in ["WaterSurface", "WaterWalls", "ShellSurface", "ShellWalls"]:
		var instance := ocean.get_node_or_null(node_name) as MeshInstance3D
		_check(instance != null and instance.mesh != null and instance.material_override is ShaderMaterial, "%s exists with a mesh and shader material" % node_name)
	var all_at_origin := true
	for node_name: String in ["WaterSurface", "WaterWalls", "ShellSurface", "ShellWalls"]:
		all_at_origin = all_at_origin and (ocean.get_node(node_name) as Node3D).transform.is_equal_approx(Transform3D.IDENTITY)
	_check(all_at_origin, "all four water mesh nodes sit exactly at the ocean origin (no stray offset)")
	var shell := ocean.get_node("ShellSurface").material_override as ShaderMaterial
	_check(is_equal_approx(shell.get_shader_parameter("water_ior"), ocean.configuration.water_ior), "Snell window receives the configured index")
	ocean.set_surface_parameter("snell_eye_depth", 1.5)
	_check(is_equal_approx(ocean.get_surface_parameter("snell_eye_depth"), 1.5), "the tuning panel can adjust the virtual eye depth")
	ocean.set_surface_parameter("snell_eye_depth", ocean.configuration.snell_eye_depth)
	ocean.set_surface_parameter("reflection_detail", 0.55)
	_check(is_equal_approx(shell.get_shader_parameter("reflection_detail"), 0.55), "the underside follows live wave detail changes")
	ocean.set_surface_parameter("reflection_detail", ocean.configuration.reflection_detail)
	var shell_walls := ocean.get_node("ShellWalls").material_override as ShaderMaterial
	_check(shell.get_shader_parameter("is_surface") == true and shell_walls.get_shader_parameter("is_surface") == false, "shell materials know which mesh they draw")
	_check(ocean.get_node("ShellSurface").mesh == ocean.get_node("WaterSurface").mesh, "shell reuses the near-boundary mesh (topology generated once)")

	var props := ocean.get_node("UnderwaterRoot")
	_check(props.get_child_count() >= 12, "underwater test props were built (%d)" % props.get_child_count())
	var all_inside := true
	var highest := -INF
	for prop: Node in props.get_children():
		var instance := prop as MeshInstance3D
		var bounds := instance.get_aabb()
		var world_box := instance.transform * bounds
		highest = maxf(highest, world_box.end.y)
		all_inside = all_inside and OceanBounds.get_aabb().grow(0.001).encloses(world_box)
		var material := instance.material_override as ShaderMaterial
		all_inside = all_inside and material != null and material.shader == OceanRoot.UNDERWATER_SHADER
	_check(all_inside, "every prop is inside the ocean volume and uses the underwater shader")
	_check(highest < OceanBounds.SURFACE_HEIGHT - OceanBounds.WAVE_MARGIN, "props stay below the lowest wave trough (top at %.2f)" % highest)

	# Shared uniforms reach every material.
	var sphere := props.get_node("RedBall") as MeshInstance3D
	var prop_material := sphere.material_override as ShaderMaterial
	_check(prop_material.get_shader_parameter("ocean_bounds_max") == OceanBounds.get_aabb().end, "props receive the ocean bounds")
	_check(prop_material.get_shader_parameter("ocean_absorption") == ocean.configuration.absorption, "props receive the configured absorption")
	_check(prop_material.get_shader_parameter("ocean_caustic_map") == ocean.configuration.caustic_texture, "props receive the caustic texture")
	_check(prop_material.get_shader_parameter("albedo") == Color("ff3030"), "props keep their own albedo")
	_check(ocean.get_registered_material_count() >= 4 + props.get_child_count(), "all ocean materials are registered (%d)" % ocean.get_registered_material_count())

	var walls := (ocean.get_node("WaterWalls") as MeshInstance3D).material_override as ShaderMaterial
	ocean.set_surface_parameter("painted_sea", false)
	ocean.set_surface_parameter("painted_density", 0.42)
	var late := ocean.make_underwater_material(Color.WHITE)
	for material: ShaderMaterial in [shell, shell_walls, walls, prop_material, late]:
		_check(material.get_shader_parameter("painted_sea") == false and is_equal_approx(material.get_shader_parameter("painted_density"), 0.42), "shared live palette reaches " + material.shader.resource_path)
	ocean.set_surface_parameter("painted_sea", ocean.configuration.painted_sea)
	ocean.set_surface_parameter("painted_density", ocean.configuration.painted_density)
	_check(shell.get_shader_parameter("painted_crest") == ocean.configuration.painted_crest and late.get_shader_parameter("painted_deep") == ocean.configuration.painted_deep, "shell and props use surface palette colors")

	# world_to_ocean follows the diorama rotation and inverts the ocean's world transform.
	pivot.basis = Basis(Quaternion.from_euler(Vector3(0.7, -1.1, 0.4)))
	pivot.position = Vector3(0.5, -0.2, 0.0)
	ocean._push_world_to_ocean()
	var matrix: Projection = prop_material.get_shader_parameter("world_to_ocean")
	var world_point := ocean.global_transform * Vector3(0.3, -1.2, 0.8)
	var back := matrix * Vector4(world_point.x, world_point.y, world_point.z, 1.0)
	_check(Vector3(back.x, back.y, back.z).is_equal_approx(Vector3(0.3, -1.2, 0.8)), "world_to_ocean maps a world point back to its ocean-local position")
	var world_direction := ocean.global_transform.basis * Vector3.UP
	var direction_back := matrix * Vector4(world_direction.x, world_direction.y, world_direction.z, 0.0)
	_check(Vector3(direction_back.x, direction_back.y, direction_back.z).is_equal_approx(Vector3.UP), "world_to_ocean maps a rotated direction back to ocean-local (w = 0, no translation)")
	var surface_matrix: Projection = (ocean.get_node("WaterSurface").material_override as ShaderMaterial).get_shader_parameter("world_to_ocean")
	_check(surface_matrix == matrix, "all materials share the same world_to_ocean")
	pivot.basis = Basis.IDENTITY
	pivot.position = Vector3.ZERO

	# Caustic clock: wraps, stays continuous, reaches props and ocean materials.
	waves.simulation_time = 999.5
	waves.advance(1.0)
	var wrapped: float = prop_material.get_shader_parameter("ocean_caustic_time")
	_check(absf(wrapped - 0.5) < 0.001, "caustic time wraps at %.0f s (got %.3f)" % [WaveController.CAUSTIC_TIME_PERIOD, wrapped])
	_check(is_equal_approx(wrapped, (ocean.get_node("WaterSurface").material_override as ShaderMaterial).get_shader_parameter("ocean_caustic_time")), "props and water share one caustic clock")
	for rate: float in [0.012, 0.006, 0.008, 0.010]:
		var at_wrap := rate * WaveController.CAUSTIC_TIME_PERIOD
		_check(is_equal_approx(at_wrap, roundf(at_wrap)), "caustic scroll rate %.3f is an integer offset at the wrap (seamless)" % rate)

	# Debug views.
	_check(ocean.get_debug_mode() == 0, "debug view starts off")
	ocean.cycle_debug_mode()
	_check(ocean.get_debug_mode() == 1 and prop_material.get_shader_parameter("debug_mode") == 1, "cycling the debug view reaches every material")
	for _i: int in OceanRoot.DEBUG_MODES.size() - 1:
		ocean.cycle_debug_mode()
	_check(ocean.get_debug_mode() == 0, "debug view cycles back to normal rendering")
	_check(not ocean.get_debug_mode_name().is_empty(), "debug view has a readable name")

	# Optics reference model (same formulas the shader uses).
	var box := OceanBounds.get_aabb()
	var inside := Vector3(0.0, 0.0, 0.0)
	_check(is_equal_approx(_exit_distance(inside, Vector3.UP, box), 2.0), "ray straight up from the center crosses 2 units of water")
	_check(is_equal_approx(_exit_distance(inside, Vector3(1, 1, 1).normalized(), box), 2.0 * sqrt(3.0)), "ray along the cube diagonal crosses 2*sqrt(3) units")
	_check(is_equal_approx(_exit_distance(Vector3(1.9, 1.9, 1.9), Vector3.UP, box), 0.1), "a point near the top has almost no water above it")
	var transmission := Vector3(exp(-ocean.configuration.absorption.x * 3.0), exp(-ocean.configuration.absorption.y * 3.0), exp(-ocean.configuration.absorption.z * 3.0))
	_check(transmission.x < transmission.y and transmission.y < transmission.z, "after 3 units red is attenuated most (T = %s)" % transmission)

	main.queue_free()
	await get_tree().process_frame


## Slab-method reference for the exit distance of a ray that starts inside [param box].
func _exit_distance(origin: Vector3, direction: Vector3, box: AABB) -> float:
	var best := INF
	for axis: int in 3:
		if absf(direction[axis]) < 0.00001:
			continue
		var boundary := box.end[axis] if direction[axis] > 0.0 else box.position[axis]
		best = minf(best, (boundary - origin[axis]) / direction[axis])
	return best
