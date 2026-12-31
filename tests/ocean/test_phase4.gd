extends "res://tests/isolated_scene.gd"
## Headless logic tests for Phase 4 (boat and buoyancy).
##
##   godot --headless --path . res://tests/ocean/test_phase4.tscn
##
## The wake shader and the boat's appearance are NOT covered here (headless draws nothing);
## tests/ocean/inspect_boat.tscn covers them in a real window.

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
	_test_solver()
	_test_wake_mesh()
	await _test_scene()

	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _test_solver() -> void:
	print("\n[buoyancy solver]")
	var flat := func(_p: Vector2) -> float: return 0.25
	var result := BuoyancySolver.solve(flat, Vector2(0.3, -0.2), 1.1, 0.7, 0.36)
	_check(is_equal_approx(result.x, 0.25) and is_equal_approx(result.y, 0.0) and is_equal_approx(result.z, 0.0), "flat water: height = water height, no pitch, no roll")

	var slope_x := func(p: Vector2) -> float: return 0.1 * p.x
	result = BuoyancySolver.solve(slope_x, Vector2.ZERO, 0.0, 0.7, 0.36)
	_check(is_zero_approx(result.y) and is_equal_approx(result.z, atan(0.1)), "heading -Z on a slope rising toward +X: roll right side up, no pitch")
	result = BuoyancySolver.solve(slope_x, Vector2.ZERO, PI * 0.5, 0.7, 0.36)
	_check(is_equal_approx(result.y, -atan(0.1)) and is_zero_approx(result.z), "heading -X on the same slope: the bow points downhill, so pitch is negative")
	result = BuoyancySolver.solve(slope_x, Vector2.ZERO, PI, 0.7, 0.36)
	_check(is_equal_approx(result.z, -atan(0.1)), "heading +Z: the right side is now the low side, roll negative")

	# The built orientation must align the hull with the plane for any heading.
	var plane := func(p: Vector2) -> float: return 0.08 * p.x + 0.05 * p.y
	var worst := 0.0
	for step: int in 12:
		var yaw := TAU * float(step) / 12.0
		var solved := BuoyancySolver.solve(plane, Vector2.ZERO, yaw, 0.7, 0.36)
		var basis := Basis(BuoyancySolver.orientation(yaw, solved.y, solved.z))
		var forward := basis * Vector3.FORWARD
		var right := basis * Vector3.RIGHT
		# Rise along each hull axis must equal the plane's slope along the same axis.
		var forward_slope := forward.y / Vector2(forward.x, forward.z).length()
		var right_slope := right.y / Vector2(right.x, right.z).length()
		var expected_forward := Vector2(forward.x, forward.z).normalized().dot(Vector2(0.08, 0.05))
		var expected_right := Vector2(right.x, right.z).normalized().dot(Vector2(0.08, 0.05))
		worst = maxf(worst, maxf(absf(forward_slope - expected_forward), absf(right_slope - expected_right)))
	_check(worst < 0.004, "hull axes follow a tilted plane at 12 headings (worst slope error %.5f)" % worst)

	var forward_vector := BuoyancySolver.forward_vector(0.0)
	_check(forward_vector.is_equal_approx(Vector2(0.0, -1.0)), "yaw 0 faces -Z")
	var basis_forward := Basis(BuoyancySolver.orientation(0.8, 0.0, 0.0)) * Vector3.FORWARD
	_check(Vector2(basis_forward.x, basis_forward.z).is_equal_approx(BuoyancySolver.forward_vector(0.8)), "forward_vector matches the orientation's forward axis")


func _test_wake_mesh() -> void:
	print("\n[wake mesh]")
	var mesh := BoatModel.create_wake_mesh()
	var arrays := mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	_check(vertices.size() == (BoatModel.WAKE_ROWS + 1) * (BoatModel.WAKE_COLUMNS + 1), "wake grid vertex count")
	var front_facing := true
	for i: int in range(0, indices.size(), 3):
		var a := vertices[indices[i]]
		var b := vertices[indices[i + 1]]
		var c := vertices[indices[i + 2]]
		# Clockwise seen from +Y means the geometric normal (b-a)x(c-a) points down.
		front_facing = front_facing and (b - a).cross(c - a).y < 0.0
	_check(front_facing, "every wake triangle faces up (clockwise from above)")
	_check(absf(vertices[0].z - BoatModel.STERN_Z) < 0.1 and vertices[vertices.size() - 1].z > BoatModel.STERN_Z + 1.0, "wake starts at the stern and trails away from it")


func _test_scene() -> void:
	print("\n[scene integration]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var pivot: Node3D = main.get_node("World/DioramaPivot")
	var boat: Boat = ocean.get_node("Boat")
	var waves := ocean.get_wave_controller()
	waves.set_process(false)
	boat.set_process(false)

	_check(boat.get_hull() != null and boat.get_wake() != null, "boat has a hull and a wake")
	var cutter := boat.get_hull().get_node_or_null("Cutter")
	var meshes := cutter.find_children("*", "MeshInstance3D", true, false) if cutter != null else []
	_check(meshes.size() == 1, "wooden cutter imported as one mesh")
	if meshes.size() == 1:
		var model := meshes[0] as MeshInstance3D
		var bounds := model.get_aabb()
		_check(model.mesh.get_surface_count() == 1, "cutter uses one material surface")
		_check(absf(bounds.size.z - BoatModel.HULL_LENGTH) < 0.001 and absf(bounds.end.z - BoatModel.STERN_Z) < 0.001, "bow and stern match the wake and buoyancy footprint")
		_check(bounds.position.y < 0.0 and absf(bounds.end.y - BoatModel.MAST_TOP) < 0.001, "keel and mast straddle the waterline within the headroom budget")
	_check(is_equal_approx(boat.position.y, OceanBounds.SURFACE_HEIGHT), "the boat's heading frame sits on the resting water level (y = %.1f)" % OceanBounds.SURFACE_HEIGHT)
	_check(boat.get_parent() == ocean, "the boat lives inside the ocean (ocean-local, rotates with the diorama)")
	var wake_material := boat.get_wake().material_override as ShaderMaterial
	_check(wake_material != null and wake_material.get_shader_parameter("wave_count") == 3, "wake material receives the wave data")
	_check(wake_material.get_shader_parameter("ocean_bounds_max") == OceanBounds.get_aabb().end, "wake material receives the ocean-space uniforms")

	# The boat sits in the middle of the cube and turns to the heading of its journey.
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	travel.set_process(false)
	var inside := true
	var farthest := 0.0
	var faces_heading := true
	for step: int in 72:
		var yaw := float(step) * TAU / 72.0
		travel.travel.heading = yaw
		boat.advance(0.0)
		faces_heading = faces_heading and BuoyancySolver.forward_vector(boat.rotation.y).dot(BoatTravel.forward_of(yaw)) > 0.999
		var forward := BuoyancySolver.forward_vector(boat.rotation.y)
		for end: float in [-0.5, 0.5]:
			var point := Vector2(boat.position.x, boat.position.z) + forward * end * BoatModel.HULL_LENGTH + Vector2(-forward.y, forward.x) * 0.2
			farthest = maxf(farthest, maxf(absf(point.x), absf(point.y)))
			inside = inside and absf(point.x) < 2.0 and absf(point.y) < 2.0
	print("  info  hull corner reaches %.2f of 2.00" % farthest)
	_check(inside and is_zero_approx(boat.position.x) and is_zero_approx(boat.position.z), "the boat stays at the center of the cube at every heading")
	_check(faces_heading, "the boat's bow points along the heading of the journey")
	travel.travel.heading = 0.0
	travel.travel.speed = 0.0
	boat.advance(0.0)
	_check(not boat.get_wake().visible, "no wake while the boat is at anchor")
	travel.travel.speed = boat.settings.max_speed
	boat.advance(0.0)
	_check(boat.get_wake().visible, "the wake shows while the boat sails")
	travel.travel.speed = 0.0
	boat.advance(0.0)

	var mast_top := BoatModel.MAST_TOP + waves.get_settings().get_max_displacement()
	var polygon_headroom := (main.get_node("DesktopSystem/MouseRegionController") as MouseRegionController).top_margin
	_check(mast_top <= polygon_headroom, "mast tip at the highest wave (%.2f) fits the passthrough headroom (%.2f)" % [mast_top, polygon_headroom])

	# Ride quality over two simulated minutes at 60 FPS.
	var step_time := 1.0 / 60.0
	waves.simulation_time = 0.0
	waves.advance(0.0)
	boat.advance(0.0)
	var worst_error := 0.0
	var worst_jump := 0.0
	var worst_tilt := 0.0
	var previous_height := boat.get_hull_height()
	var finite := true
	for _i: int in 7200:
		waves.advance(step_time)
		boat.advance(step_time)
		worst_error = maxf(worst_error, absf(boat.get_surface_error()))
		worst_jump = maxf(worst_jump, absf(boat.get_hull_height() - previous_height))
		previous_height = boat.get_hull_height()
		var euler := boat.get_hull().rotation
		worst_tilt = maxf(worst_tilt, maxf(absf(euler.x), absf(euler.z)))
		finite = finite and is_finite(boat.get_hull_height()) and is_finite(euler.x)
	print("  info  120 s at 60 FPS: worst surface error %.4f, worst height step %.5f, worst tilt %.3f rad" % [worst_error, worst_jump, worst_tilt])
	_check(finite, "no NaN or infinity in the hull transform")
	_check(worst_error < 0.02, "boat stays within 0.02 of the mean surface height under the hull (%.4f)" % worst_error)
	_check(worst_jump < 0.004, "height changes smoothly frame to frame (largest step %.5f)" % worst_jump)
	_check(worst_tilt < 0.35, "pitch and roll stay gentle (< 20 degrees, got %.1f)" % rad_to_deg(worst_tilt))

	# Frame-rate independence: 15 FPS (low power) versus 60 FPS reach the same state.
	var heights: Array[float] = []
	for fps: int in [60, 15, 5]:
		waves.simulation_time = 0.0
		waves.advance(0.0)
		boat.advance(0.0)
		var delta := 1.0 / float(fps)
		for _i: int in int(30.0 * fps):
			waves.advance(delta)
			boat.advance(delta)
		heights.append(boat.get_surface_error())
	print("  info  surface error after 30 s at 60 / 15 / 5 FPS: %.4f / %.4f / %.4f" % [heights[0], heights[1], heights[2]])
	_check(absf(heights[0]) < 0.02 and absf(heights[1]) < 0.02, "60 and 15 FPS both ride the surface")
	_check(absf(heights[2]) < 0.05, "even 5 FPS never overshoots badly (%.4f)" % heights[2])

	# Rotation: the boat's ocean-local pose must not depend on the diorama orientation.
	waves.simulation_time = 12.0
	waves.advance(0.0)
	boat.advance(1.0)
	var local_height := boat.get_hull().position.y
	var local_basis := boat.get_hull().basis
	pivot.basis = Basis(Quaternion.from_euler(Vector3(2.1, -0.8, 1.4)))
	boat.advance(0.0)
	_check(is_equal_approx(boat.get_hull().position.y, local_height) and boat.get_hull().basis.is_equal_approx(local_basis), "rotating the diorama does not change the boat's ocean-local pose")
	var expected_world := ocean.global_transform * boat.position
	_check(boat.global_position.is_equal_approx(expected_world), "the boat stays attached to the diorama under rotation")
	var hull_in_ocean := ocean.global_transform.affine_inverse() * boat.get_hull().global_position
	_check(absf(hull_in_ocean.y - OceanBounds.SURFACE_HEIGHT - boat.get_hull_height()) < 0.001, "hull height measured back in ocean space is unchanged by the rotation")
	pivot.basis = Basis.IDENTITY

	# A very long frame (window hidden, debugger pause) must not explode.
	boat.advance(30.0)
	_check(is_finite(boat.get_hull_height()) and absf(boat.get_surface_error()) < 0.05, "a 30 s frame lands on the surface instead of overshooting")

	main.queue_free()
	await get_tree().process_frame
