extends "res://tests/isolated_scene.gd"
## Headless logic tests for Phase 2 (ocean geometry and waves).
##
## Run from the project root:
##   godot --headless --path . res://tests/ocean/test_phase2.tscn
##
## Shader compilation and GPU output are NOT covered here (the headless renderer
## draws nothing); tests/ocean/inspect_ocean_gpu.tscn covers them in a real window.

const CELLS := 16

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
	_test_resources()
	_test_wave_math()
	_test_surface_mesh()
	_test_wall_mesh()
	_test_watertight_and_seams()
	await _test_scene_integration()

	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


# --- helpers -----------------------------------------------------------------

func _load_waves() -> WaveSettings:
	return load("res://resources/waves/default_waves.tres") as WaveSettings


## Reference implementation straight from PROJECT_DESIGN.md 14.2, using
## the unwrapped time and no packed arrays: H = sum A sin(k (D . P) + w t + phi).
func _reference_height(settings: WaveSettings, point: Vector2, simulation_time: float) -> float:
	var total := 0.0
	for layer: WaveLayer in settings.get_active_layers():
		var k := TAU / layer.wavelength
		total += layer.amplitude * sin(k * layer.direction.normalized().dot(point) + layer.angular_speed * simulation_time + layer.phase_offset)
	return total


func _positions(mesh: ArrayMesh) -> PackedVector3Array:
	return mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]


func _indices(mesh: ArrayMesh) -> PackedInt32Array:
	return mesh.surface_get_arrays(0)[Mesh.ARRAY_INDEX]


func _quantize(point: Vector3) -> Vector3i:
	return Vector3i(roundi(point.x * 10000.0), roundi(point.y * 10000.0), roundi(point.z * 10000.0))


## True when every triangle is clockwise seen from outside, i.e. its geometric
## (right-hand) normal points opposite to the stored vertex normal.
func _winding_ok(mesh: ArrayMesh) -> bool:
	var arrays := mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for i: int in range(0, indices.size(), 3):
		var a := vertices[indices[i]]
		var cross := (vertices[indices[i + 1]] - a).cross(vertices[indices[i + 2]] - a)
		if cross.length_squared() < 0.0000000001:
			return false # degenerate triangle
		if cross.dot(normals[indices[i]]) >= 0.0:
			return false
	return true


# --- tests -------------------------------------------------------------------

func _test_resources() -> void:
	print("\n[resources]")
	var configuration := load("res://resources/ocean/default_ocean.tres") as OceanConfiguration
	_check(configuration != null, "default_ocean.tres loads as OceanConfiguration")
	_check(configuration.wave_settings != null, "configuration references wave settings")
	var settings := _load_waves()
	_check(settings != null and settings.get_layer_count() == 3, "default waves have the 3 documented layers")
	var primary := settings.layers[0]
	_check(
		is_equal_approx(primary.amplitude, 0.07) and is_equal_approx(primary.wavelength, 2.8) and primary.direction.is_equal_approx(Vector2(1.0, 0.3)),
		"primary swell matches the spec (0.070, 2.8, (1, 0.3))",
	)
	_check(
		settings.get_max_displacement() <= OceanBounds.WAVE_MARGIN,
		"max displacement %.3f fits inside the %.2f wave margin used for culling and passthrough" % [settings.get_max_displacement(), OceanBounds.WAVE_MARGIN],
	)

	var include_text := FileAccess.get_file_as_string("res://shaders/includes/waves.gdshaderinc")
	var matcher := RegEx.create_from_string("const int MAX_WAVES = (\\d+);")
	var found := matcher.search(include_text)
	_check(found != null and found.get_string(1).to_int() == WaveSettings.MAX_LAYERS, "MAX_WAVES in waves.gdshaderinc equals WaveSettings.MAX_LAYERS")
	_check(include_text.contains("uniform vec4 wave_shape[MAX_WAVES]") and include_text.contains("uniform float wave_phase[MAX_WAVES]"), "shader include declares the uniforms the controller sets")

	var packed := settings.pack_shape()
	_check(packed.size() == WaveSettings.MAX_LAYERS and packed[3] == Vector4.ZERO, "packed shape is padded to MAX_LAYERS with zeros")
	_check(is_equal_approx(Vector2(packed[0].x, packed[0].y).length(), 1.0), "packed directions are normalized")
	_check(is_equal_approx(packed[0].w, TAU / 2.8), "packed wave number is 2*PI / wavelength")

	var too_many := WaveSettings.new()
	for i: int in WaveSettings.MAX_LAYERS + 3:
		too_many.layers.append(WaveLayer.new())
	too_many.layers.append(null)
	_check(too_many.get_layer_count() == WaveSettings.MAX_LAYERS, "excess and null layers are ignored safely")
	var zero_direction := WaveLayer.new()
	zero_direction.direction = Vector2.ZERO
	_check(zero_direction.get_direction().is_equal_approx(Vector2.RIGHT), "zero direction falls back to +X instead of NaN")


func _test_wave_math() -> void:
	print("\n[wave math (CPU sampler vs reference)]")
	var settings := _load_waves()
	var shape := settings.pack_shape()
	var count := settings.get_layer_count()
	var worst_error := 0.0
	var worst_gradient_error := 0.0
	var step := 0.001

	for simulation_time: float in [0.0, 1.37, 55.5, 3600.0, 86400.0 * 30.0]:
		var phases := settings.compute_phases(simulation_time)
		for ix: int in 9:
			for iz: int in 9:
				var point := Vector2(-2.0 + ix * 0.5, -2.0 + iz * 0.5)
				var sample := WaveSampler.evaluate(shape, phases, count, point)
				worst_error = maxf(worst_error, absf(sample.x - _reference_height(settings, point, simulation_time)))
				# Analytic gradient against a central finite difference of the sampler itself.
				var dx := (WaveSampler.height(shape, phases, count, point + Vector2(step, 0.0)) - WaveSampler.height(shape, phases, count, point - Vector2(step, 0.0))) / (2.0 * step)
				var dz := (WaveSampler.height(shape, phases, count, point + Vector2(0.0, step)) - WaveSampler.height(shape, phases, count, point - Vector2(0.0, step))) / (2.0 * step)
				worst_gradient_error = maxf(worst_gradient_error, maxf(absf(sample.y - dx), absf(sample.z - dz)))
	print("  info  worst height error %s, worst gradient error %s" % [String.num(worst_error, 9), String.num(worst_gradient_error, 9)])
	_check(worst_error < 0.00002, "sampler matches the design-doc formula, including after 30 days of simulated time")
	_check(worst_gradient_error < 0.0001, "analytic gradient matches the finite difference")

	var phases_late := settings.compute_phases(86400.0 * 365.0)
	var in_range := true
	for i: int in count:
		if phases_late[i] < 0.0 or phases_late[i] >= TAU:
			in_range = false
	_check(in_range, "phases stay wrapped to [0, 2*PI) after a simulated year")

	var normal := WaveSampler.normal(shape, settings.compute_phases(2.0), count, Vector2(0.3, -0.7))
	_check(is_equal_approx(normal.length(), 1.0) and normal.y > 0.9, "surface normal is unit length and mostly up")
	_check(WaveSampler.evaluate(PackedVector4Array(), PackedFloat32Array(), 0, Vector2.ONE) == Vector3.ZERO, "no waves means a flat sea")

	# Gerstner: the CPU height above a displaced vertex must be that vertex's height.
	var chop := settings.pack_chop()
	var chop_phases := settings.compute_phases(2.0)
	var worst_height := 0.0
	var worst_edge := 0.0
	for x: int in 41:
		for z: int in 41:
			var rest := Vector2(x - 20, z - 20) * 0.1
			var offset := WaveSampler.displacement(shape, chop_phases, count, rest, chop)
			var moved := rest + Vector2(offset.x, offset.z)
			worst_height = maxf(worst_height, absf(WaveSampler.height(shape, chop_phases, count, moved, chop) - offset.y))
			worst_edge = maxf(worst_edge, maxf(absf(moved.x), absf(moved.y)) - 2.0)
	_check(chop.x > 0.0, "the default sea is Gerstner")
	_check(worst_height < 0.002, "Gerstner: CPU height matches the displaced surface (worst %f)" % worst_height)
	_check(worst_edge < 0.000001, "Gerstner: no vertex leaves the cube footprint")


func _test_surface_mesh() -> void:
	print("\n[surface mesh]")
	var mesh := OceanMeshBuilder.create_surface(4.0, 4.0, 2.0, CELLS)
	var positions := _positions(mesh)
	_check(positions.size() == (CELLS + 1) * (CELLS + 1), "(cells+1)^2 vertices")
	_check(_indices(mesh).size() == CELLS * CELLS * 6, "2 * cells^2 triangles")
	_check(mesh.get_aabb().position.is_equal_approx(Vector3(-2.0, 2.0, -2.0)) and is_equal_approx(mesh.get_aabb().size.x, 4.0), "grid spans -2..2 at the reference height")
	_check(_winding_ok(mesh), "all triangles are front-facing from above (clockwise)")

	var big := OceanMeshBuilder.create_surface(4.0, 4.0, 2.0, 96)
	_check(_positions(big).size() == 9409 and _indices(big).size() / 3 == 18432, "96 cells = 9,409 vertices, 18,432 triangles (matches the spec table)")


func _test_wall_mesh() -> void:
	print("\n[wall + floor mesh]")
	var mesh := OceanMeshBuilder.create_walls(4.0, 4.0, 2.0, -2.0, CELLS)
	var arrays := mesh.surface_get_arrays(0)
	var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	_check(positions.size() == 4 * (CELLS + 1) * 2 + 1 + 4 * CELLS, "vertex count: 4 walls x (cells+1) x 2, plus floor center and perimeter")
	_check(_indices(mesh).size() / 3 == 4 * CELLS * 2 + 4 * CELLS, "triangle count: 2 per wall cell plus 1 per floor perimeter segment")
	_check(_winding_ok(mesh), "all walls and the floor are front-facing from outside (clockwise)")

	var top_masked := true
	var bottom_unmasked := true
	var inside_bounds := true
	for i: int in positions.size():
		var point := positions[i]
		if is_equal_approx(point.y, 2.0) and not is_equal_approx(colors[i].r, 1.0):
			top_masked = false
		if is_equal_approx(point.y, -2.0) and not is_equal_approx(colors[i].r, 0.0):
			bottom_unmasked = false
		if absf(point.x) > 2.0001 or absf(point.z) > 2.0001 or point.y > 2.0001 or point.y < -2.0001:
			inside_bounds = false
	_check(top_masked, "every vertex on the top row has displacement mask 1")
	_check(bottom_unmasked, "every bottom/floor vertex has displacement mask 0")
	_check(inside_bounds, "walls lie exactly on the ocean bounds")


func _test_watertight_and_seams() -> void:
	print("\n[watertight / seams]")
	var surface := OceanMeshBuilder.create_surface(4.0, 4.0, 2.0, CELLS)
	var walls := OceanMeshBuilder.create_walls(4.0, 4.0, 2.0, -2.0, CELLS)

	# Weld by position; a closed manifold uses every undirected edge exactly twice.
	var edge_counts := {}
	for mesh: ArrayMesh in [surface, walls]:
		var positions := _positions(mesh)
		var indices := _indices(mesh)
		for i: int in range(0, indices.size(), 3):
			for corner: int in 3:
				var a := _quantize(positions[indices[i + corner]])
				var b := _quantize(positions[indices[i + (corner + 1) % 3]])
				var key := [a, b] if (a.x < b.x or (a.x == b.x and (a.y < b.y or (a.y == b.y and a.z < b.z)))) else [b, a]
				edge_counts[key] = int(edge_counts.get(key, 0)) + 1
	var bad_edges := 0
	for key: Array in edge_counts:
		if edge_counts[key] != 2:
			bad_edges += 1
	print("  info  %d unique edges, %d not shared by exactly two triangles" % [edge_counts.size(), bad_edges])
	_check(bad_edges == 0, "surface + walls + floor form a closed watertight shape (no cracks, no T-junctions)")

	# Seam under displacement: surface edge vertices and wall top vertices use the
	# same XZ, so the shared wave function lifts them identically.
	var settings := _load_waves()
	var shape := settings.pack_shape()
	var count := settings.get_layer_count()
	var phases := settings.compute_phases(7.3)
	var surface_edge := {}
	for point: Vector3 in _positions(surface):
		if absf(absf(point.x) - 2.0) < 0.0001 or absf(absf(point.z) - 2.0) < 0.0001:
			surface_edge[Vector2i(roundi(point.x * 10000.0), roundi(point.z * 10000.0))] = point.y + WaveSampler.height(shape, phases, count, Vector2(point.x, point.z))
	var wall_positions := _positions(walls)
	var wall_colors: PackedColorArray = walls.surface_get_arrays(0)[Mesh.ARRAY_COLOR]
	var matched := 0
	var worst_gap := 0.0
	for i: int in wall_positions.size():
		if wall_colors[i].r > 0.5:
			var point := wall_positions[i]
			var displaced_y := point.y + WaveSampler.height(shape, phases, count, Vector2(point.x, point.z)) * wall_colors[i].r
			var key := Vector2i(roundi(point.x * 10000.0), roundi(point.z * 10000.0))
			if surface_edge.has(key):
				matched += 1
				worst_gap = maxf(worst_gap, absf(displaced_y - surface_edge[key]))
	_check(matched >= 4 * CELLS, "every wall top vertex has a matching surface boundary vertex (%d matched)" % matched)
	_check(worst_gap < 0.000001, "displaced wall top meets displaced surface edge (worst gap %s)" % String.num(worst_gap, 9))


func _test_scene_integration() -> void:
	print("\n[scene integration]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var surface: MeshInstance3D = ocean.get_node("WaterSurface")
	var walls: MeshInstance3D = ocean.get_node("WaterWalls")
	var waves := ocean.get_wave_controller()
	_check(surface.mesh != null and walls.mesh != null, "ocean builds surface and wall meshes at startup")
	_check(_positions(surface.mesh as ArrayMesh).size() == 65 * 65, "default configuration uses 64 cells")
	_check(surface.extra_cull_margin > OceanBounds.WAVE_MARGIN, "extra cull margin exceeds the maximum wave displacement")

	var surface_material := surface.material_override as ShaderMaterial
	var wall_material := walls.material_override as ShaderMaterial
	_check(surface_material != null and surface_material.shader != null, "surface has a shader material")
	_check(wall_material != null and wall_material.shader != null, "walls have a shader material")
	_check(surface_material.get_shader_parameter("wave_count") == 3 and wall_material.get_shader_parameter("wave_count") == 3, "both materials receive the wave count")
	_check(surface_material.get_shader_parameter("wave_shape") == waves.get_settings().pack_shape(), "surface shader gets the packed wave shape")

	waves.set_process(false)
	var before_time := waves.simulation_time
	var before_phases := waves.get_phases().duplicate()
	waves.advance(0.5)
	_check(is_equal_approx(waves.simulation_time - before_time, 0.5), "clock advances by delta")
	_check(waves.get_phases() != before_phases, "phases change when the clock advances")
	_check(surface_material.get_shader_parameter("wave_phase") == wall_material.get_shader_parameter("wave_phase"), "surface and walls always receive identical phases")
	_check(surface_material.get_shader_parameter("wave_phase") == waves.get_phases(), "shader phases equal the phases the CPU sampler uses")

	waves.paused = true
	var paused_time := waves.simulation_time
	waves.advance(1.0)
	_check(waves.simulation_time == paused_time, "pausing freezes the clock")
	waves.paused = false
	waves.time_scale = 2.0
	waves.advance(1.0)
	_check(is_equal_approx(waves.simulation_time - paused_time, 2.0), "time_scale scales the clock")
	waves.time_scale = 1.0

	# Rotation independence: the sampler works in ocean-local space, so spinning
	# the whole diorama must not change any sampled height.
	var point := Vector2(0.6, -1.1)
	var height_before := waves.sample_height(point)
	var pivot: Node3D = main.get_node("World/DioramaPivot")
	pivot.quaternion = Quaternion(Vector3(0.3, 0.8, 0.5).normalized(), 2.2)
	_check(is_equal_approx(waves.sample_height(point), height_before), "rotating the diorama does not change wave heights (ocean-local space)")

	# The Phase 1 passthrough polygon must still follow the new geometry.
	var region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	region.rebuild_polygon()
	_check(region.get_polygon().size() >= 3, "passthrough polygon still builds around the ocean")
	main.queue_free()
	await get_tree().process_frame
