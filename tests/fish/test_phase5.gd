extends "res://tests/isolated_scene.gd"
## Headless logic tests for Phase 5 (marine life).
##
##   godot --headless --path . res://tests/fish/test_phase5.tscn
##
## The fish shader (tail wag, colors, selection glow) is NOT covered here: headless draws
## nothing. tests/fish/inspect_fish.tscn covers it in a real window.

const SPECIES_PATHS := [
	"res://resources/fish/tropical.tres",
	"res://resources/fish/reef.tres",
	"res://resources/fish/striped.tres",
	"res://resources/fish/blue_tang.tres",
	"res://resources/fish/moorish_idol.tres",
	"res://resources/fish/fire_goby.tres",
	"res://resources/fish/royal_gramma.tres",
	"res://resources/fish/spotted_puffer.tres",
	"res://resources/fish/silver_needlefish.tres",
]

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
	_test_species()
	_test_mesh()
	await _test_scene()

	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _load_species() -> Array[FishSpecies]:
	var list: Array[FishSpecies] = []
	for path: String in SPECIES_PATHS:
		list.append(load(path) as FishSpecies)
	return list


func _test_species() -> void:
	print("\n[species resources]")
	var list := _load_species()
	var behaviors := {}
	var distinct_colors := {}
	var total := 0
	for sp: FishSpecies in list:
		_check(sp != null, "species resource loads")
		behaviors[sp.behavior] = true
		distinct_colors[sp.primary_color] = true
		total += sp.count
		_check(sp.max_speed > sp.cruise_speed and sp.depth_max > sp.depth_min, "%s: sane speeds and depth band" % sp.display_name)
		_check(sp.depth_max <= FishSimulation.BOUNDS_MAX.y and sp.depth_min >= FishSimulation.BOUNDS_MIN.y, "%s: depth band inside the fish bounds" % sp.display_name)
	_check(behaviors.size() == 3, "nine species use three different behaviors (school, roam, explore)")
	_check(distinct_colors.size() == list.size(), "all species have different colors")
	_check(total >= 20 and total <= 40, "a lively but cheap population (%d fish)" % total)


func _test_mesh() -> void:
	print("\n[fish mesh]")
	for path: String in SPECIES_PATHS:
		var sp := load(path) as FishSpecies
		var model := FishMeshBuilder.for_species(sp)
		_check(sp.model != null and model.get_surface_count() == 1, sp.display_name + " single model surface")
		var data := model.surface_get_arrays(0)
		var points: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
		var colors: PackedColorArray = data[Mesh.ARRAY_COLOR]
		var mask: PackedVector2Array = data[Mesh.ARRAY_TEX_UV]
		var valid := colors.size() == points.size() and mask.size() == points.size()
		for i: int in points.size():
			var along := points[i].z / sp.body_length + 0.5
			valid = valid and absf(mask[i].y - along) < 0.002 and absf(mask[i].x - pow(clampf((along - 0.15) / 0.85, 0.0, 1.0), 1.5)) < 0.002
		_check(valid and absf(model.get_aabb().size.z - sp.body_length) < 0.001, sp.display_name + " length, colors and wag UVs")

	var mesh := FishMeshBuilder.create(0.2, 0.34, 0.16)
	var arrays := mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var bounds := mesh.get_aabb()
	_check(is_equal_approx(bounds.size.z, 0.2), "fish is as long as requested (%.3f)" % bounds.size.z)
	_check(bounds.size.y > bounds.size.x, "fish is taller than wide")
	_check(is_equal_approx(bounds.get_center().z, 0.0), "fish is centered on its length")
	var head_mask := 1.0
	var tail_mask := 0.0
	var nose_z := INF
	var tail_z := -INF
	var normals_ok := true
	var mask_ok := true
	for i: int in vertices.size():
		if vertices[i].z < nose_z:
			nose_z = vertices[i].z
			head_mask = uvs[i].x
		if vertices[i].z > tail_z:
			tail_z = vertices[i].z
			tail_mask = uvs[i].x
		normals_ok = normals_ok and is_equal_approx(normals[i].length(), 1.0)
		mask_ok = mask_ok and uvs[i].x >= 0.0 and uvs[i].x <= 1.0 and uvs[i].y >= 0.0 and uvs[i].y <= 1.0
	_check(nose_z < 0.0 and tail_z > 0.0, "nose is at -Z, tail at +Z")
	_check(is_zero_approx(head_mask), "the head does not wag (mask 0)")
	_check(is_equal_approx(tail_mask, 1.0), "the tail tip wags fully (mask 1)")
	_check(mask_ok and normals_ok, "all masks are in 0..1 and all normals are unit length")


func _test_scene() -> void:
	print("\n[scene integration and simulation]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var pivot: Node3D = main.get_node("World/DioramaPivot")
	var props: UnderwaterTestProps = ocean.get_node("UnderwaterRoot")
	var seabed: Seabed = ocean.get_node("Seabed")
	var fish: FishManager = ocean.get_node("FishManager")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var waves := ocean.get_wave_controller()
	# Freeze before the first frame so startup time cannot change the 120 s replay.
	waves.set_process(false)
	fish.set_process(false)
	(ocean.get_node("Boat") as Boat).set_process(false)
	await get_tree().process_frame
	await get_tree().process_frame

	_check(fish.get_fish_count() == 34, "the scene spawns 34 fish (%d)" % fish.get_fish_count())
	_check(fish.get_child_count() == fish.species.size() + fish.visitors.size(), "one MultiMesh per school and visitor species")
	var multimesh := (fish.get_child(0) as MultiMeshInstance3D).multimesh
	_check(multimesh.instance_count == 16 and multimesh.use_custom_data, "the school's MultiMesh holds 16 instances with custom data")
	_check(props.get_node_or_null("FishShallow") == null, "the static placeholder fish are gone")
	_check(seabed.get_obstacles().size() >= 3 and seabed.get_points_of_interest().size() >= 1, "the reef exposes obstacles and points of interest (%d / %d)" % [seabed.get_obstacles().size(), seabed.get_points_of_interest().size()])
	_check(is_equal_approx(seabed.get_terrain_height(Vector2(0.3, 0.4)), seabed.map.height_at(Vector2(0.3, 0.4))), "terrain height query reads the seabed map")

	# --- long run at 30 FPS -----------------------------------------------------------
	var passes := FishSimulation.new()
	var habitat := FishHabitat.new(props.get_terrain_height)
	passes.setup([], habitat, Callable(), 42)
	passes.setup_visitors(fish.visitors, 1.0, Vector2(2, 2), 42)
	passes.step(0.5)
	_check(passes.visitor_index == -1, "wildlife waits before entering")
	passes.step(0.5)
	var first := passes.visitor_index
	_check(first >= 0 and passes.visitor_scale > 0.0, "one visitor arrives")
	var start := passes.visitor_position
	habitat.reset(Vector2(-0.1, 0.0))
	passes.step(0.0)
	_check(passes.visitor_position.is_equal_approx(start + Vector3(0.1, 0, 0)), "visitors move with the scenery")
	for tick: int in 160:
		passes.step(0.1)
		if passes.visitor_index < 0:
			break
	_check(passes.visitor_index == -1, "the visitor leaves the cube")
	passes.step(1.0)
	_check(passes.visitor_index == -1, "no visitor during cooldown")
	passes.step(1.0)
	_check(passes.visitor_index >= 0 and passes.visitor_index != first, "a different visitor arrives next")
	var simulation := fish.get_simulation()
	var step_time := 1.0 / 30.0
	var steps := 3600 # 120 s
	var obstacles := seabed.get_obstacles()
	var interest := seabed.get_points_of_interest()

	var inside_bounds := true
	var below_surface := true
	var above_seabed := true
	var clear_of_obstacles := true
	var speed_ok := true
	var finite := true
	var worst_turn := 0.0
	var min_pair_distance := INF
	var school_spread_sum := 0.0
	var school_samples := 0
	var travelled := PackedFloat32Array()
	travelled.resize(simulation.count)
	var previous_positions := simulation.positions.duplicate()
	var previous_orientations: Array[Quaternion] = simulation.orientations.duplicate()
	var previous_states := simulation.states.duplicate()
	var rests_started := PackedInt32Array()
	rests_started.resize(simulation.count)
	var rest_near_interest := true
	var worst_step_usec := 0
	var total_usec := 0
	var frame_times: Array[int] = []

	for step: int in steps:
		waves.advance(step_time)
		var started := Time.get_ticks_usec()
		fish.advance(step_time)
		var elapsed := Time.get_ticks_usec() - started
		total_usec += elapsed
		if step >= 5: # the first frames pay one-time costs (allocations, script warm-up)
			worst_step_usec = maxi(worst_step_usec, elapsed)
			frame_times.append(elapsed)

		for i: int in simulation.count:
			var sp := simulation.species[simulation.species_of[i]]
			var position := simulation.positions[i]
			var xz := Vector2(position.x, position.z)
			finite = finite and is_finite(position.x) and is_finite(position.y) and is_finite(position.z)
			inside_bounds = inside_bounds and position.x >= FishSimulation.BOUNDS_MIN.x and position.x <= FishSimulation.BOUNDS_MAX.x \
				and position.z >= FishSimulation.BOUNDS_MIN.z and position.z <= FishSimulation.BOUNDS_MAX.z \
				and position.y >= FishSimulation.BOUNDS_MIN.y and position.y <= FishSimulation.BOUNDS_MAX.y
			var surface := OceanBounds.SURFACE_HEIGHT + waves.sample_height(xz)
			below_surface = below_surface and position.y + sp.get_half_height() < surface
			above_seabed = above_seabed and position.y - sp.get_half_height() > seabed.get_terrain_height(xz)
			for obstacle: Vector4 in obstacles:
				clear_of_obstacles = clear_of_obstacles and position.distance_to(Vector3(obstacle.x, obstacle.y, obstacle.z)) >= obstacle.w
			speed_ok = speed_ok and simulation.velocities[i].length() <= sp.max_speed * 1.001
			travelled[i] += position.distance_to(previous_positions[i])
			var angle: float = previous_orientations[i].angle_to(simulation.orientations[i])
			worst_turn = maxf(worst_turn, angle / step_time)
			previous_positions[i] = position
			previous_orientations[i] = simulation.orientations[i]
			if simulation.states[i] == FishSimulation.State.REST and previous_states[i] != FishSimulation.State.REST \
					and sp.behavior == FishSpecies.Behavior.EXPLORE:
				rests_started[i] += 1
				var nearest := INF
				for spot: Vector4 in interest:
					nearest = minf(nearest, position.distance_to(Vector3(spot.x, spot.y, spot.z)) - spot.w)
				rest_near_interest = rest_near_interest and nearest < 0.7
			previous_states[i] = simulation.states[i]

		if step % 15 == 0:
			var school := simulation.get_species_range(0)
			var centroid := Vector3.ZERO
			for i: int in range(school.x, school.x + school.y):
				centroid += simulation.positions[i]
			centroid /= float(school.y)
			var spread := 0.0
			for i: int in range(school.x, school.x + school.y):
				spread += simulation.positions[i].distance_to(centroid)
				for j: int in range(i + 1, school.x + school.y):
					min_pair_distance = minf(min_pair_distance, simulation.positions[i].distance_to(simulation.positions[j]))
			if step > 300:
				school_spread_sum += spread / float(school.y)
				school_samples += 1

	var average_usec := float(total_usec) / float(steps)
	var school_spread := school_spread_sum / float(maxi(school_samples, 1))
	var slowest_traveller := INF
	for i: int in simulation.count:
		slowest_traveller = minf(slowest_traveller, travelled[i])
	var explorers_rested := true
	var explore_range := simulation.get_species_range(2)
	for i: int in range(explore_range.x, explore_range.x + explore_range.y):
		explorers_rested = explorers_rested and rests_started[i] >= 1
	frame_times.sort()
	var p99_usec := frame_times[int(frame_times.size() * 0.99)]
	print("  info  120 s, 34 fish: %.0f us per frame on average, 99th percentile %d us, worst %d us (OS noise included), %d hard corrections" % [average_usec, p99_usec, worst_step_usec, simulation.hard_corrections])
	print("  info  school spread %.2f, closest pair %.3f, fastest turn %.1f rad/s, slowest fish travelled %.1f units" % [school_spread, min_pair_distance, worst_turn, slowest_traveller])

	_check(finite, "no NaN or infinity in any fish position")
	_check(inside_bounds, "fish never leave the simulation bounds")
	_check(below_surface, "fish never break the animated water surface")
	_check(above_seabed, "fish never go below the seabed")
	_check(clear_of_obstacles, "fish never enter a rock, coral or ball")
	_check(simulation.hard_corrections == 0, "steering alone kept them in: zero hard-limit corrections (%d)" % simulation.hard_corrections)
	_check(speed_ok, "no fish exceeds its maximum speed")
	_check(worst_turn < FishSimulation.MAX_TURN_RATE * 1.05, "turning is smooth: the fastest turn rate is %.1f rad/s" % worst_turn)
	_check(slowest_traveller > 3.0, "every fish keeps swimming (the laziest travelled %.1f units in 120 s)" % slowest_traveller)
	_check(school_spread < 0.9, "the school stays together (mean distance from its center %.2f)" % school_spread)
	_check(min_pair_distance > 0.03, "school mates never overlap (closest %.3f)" % min_pair_distance)
	_check(explorers_rested, "every striped fish visited a spot and rested at least once")
	_check(rest_near_interest, "explorers rest next to rocks or coral")
	_check(average_usec < 3000.0, "simulation + upload cost is small: %.0f us per frame (budget 3000)" % average_usec)
	_check(p99_usec < 8000, "no regular CPU spikes: the 99th percentile frame costs %d us (budget 8000, a quarter of a 30 FPS frame)" % p99_usec)

	# --- determinism and frame-rate behavior ------------------------------------------
	var species_list := _load_species()
	var surface_flat := func(_p: Vector2) -> float: return OceanBounds.SURFACE_HEIGHT
	var run := func(seed_value: int, fps: int, lower_bound: float = -INF) -> FishSimulation:
		var sim := FishSimulation.new()
		sim.setup(species_list, seabed.habitat, surface_flat, seed_value)
		for _i: int in int(10.0 * fps):
			sim.step(1.0 / float(fps), lower_bound)
		return sim
	var a: FishSimulation = run.call(1, 60)
	var b: FishSimulation = run.call(1, 60, OceanBounds.SURFACE_HEIGHT)
	var c: FishSimulation = run.call(2, 60)
	_check(a.positions == b.positions and a.velocities == b.velocities, "same seed, same motion with or without the surface bound")
	_check(a.positions != c.positions, "different seed, different result")
	var contained := true
	for fps: int in [15, 60]:
		var sim: FishSimulation = run.call(3, fps)
		for i: int in sim.count:
			var p := sim.positions[i]
			contained = contained and p.y < OceanBounds.SURFACE_HEIGHT and p.y > seabed.get_terrain_height(Vector2(p.x, p.z)) and absf(p.x) <= 1.8 and absf(p.z) <= 1.8
		contained = contained and sim.hard_corrections == 0
	_check(contained, "15 and 60 FPS both stay contained with no hard corrections")
	var hidden: FishSimulation = run.call(4, 5)
	_check(hidden.hard_corrections == 0 and is_finite(hidden.positions[0].x), "even at 5 FPS (hidden mode) steering holds")

	# --- rendering state lives in ocean-local space -----------------------------------
	# (MultiMesh contents cannot be read back from the headless renderer; the real-window
	# scene tests/fish/inspect_fish.tscn checks the uploaded transforms and custom data.)
	pivot.basis = Basis(Quaternion.from_euler(Vector3(1.9, -0.6, 2.4)))
	fish.advance(step_time)
	var local_ok := fish.transform.is_equal_approx(Transform3D.IDENTITY)
	for child: Node in fish.get_children():
		local_ok = local_ok and (child as Node3D).transform.is_equal_approx(Transform3D.IDENTITY)
	_check(local_ok, "fish nodes sit at the ocean origin, so instance transforms are ocean-local and rotate with the diorama")

	# --- selection ------------------------------------------------------------------
	var seen: Array[String] = []
	fish.selection_changed.connect(func(text: String) -> void: seen.append(text))
	var world_position := ocean.global_transform * simulation.positions[5]
	var screen_position := camera.unproject_position(world_position)
	var hit := fish.select_at(screen_position, camera)
	_check(hit and fish.get_selected_index() >= 0, "clicking on a fish selects a fish")
	if fish.get_selected_index() >= 0:
		var chosen_screen := camera.unproject_position(ocean.global_transform * simulation.positions[fish.get_selected_index()])
		_check(chosen_screen.distance_to(screen_position) < 60.0, "the selected fish is the one under the cursor (or right in front of it)")
	_check(not fish.get_selection_text().is_empty() and seen.size() == 1, "selection reports a description and emits one signal")
	_check(not fish.select_at(Vector2(2.0, 2.0), camera) and fish.get_selected_index() == -1, "clicking empty space clears the selection")
	_check(seen.size() == 2, "clearing emits a signal too")
	pivot.basis = Basis.IDENTITY

	main.queue_free()
	await get_tree().process_frame
