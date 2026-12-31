extends "res://tests/isolated_scene.gd"
## Headless logic tests for the procedural seabed and the boat's journey.
##
##   godot --headless --path . res://tests/world/test_seabed.tscn
##
## The terrain shader and the look of the reef are NOT covered here (headless draws nothing);
## tests/world/inspect_seabed.tscn covers them in a real window.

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
	_test_map()
	_test_travel()
	await _test_scene()
	await _test_restored_center()

	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _test_restored_center() -> void:
	# A whole map period has the same reef as the origin, but a large saved offset.
	var saved := Vector2(_load_settings().period, 0.0)
	SettingsManager.set_value("game", "travel", {"position": saved})
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var seabed: Seabed = ocean.get_node("Seabed")
	var fish: FishManager = ocean.get_node("FishManager")
	var simulation := fish.get_simulation()
	var spawned := simulation.positions.duplicate()
	fish.advance(1.0 / 60.0)
	var furthest := 0.0
	for i: int in simulation.count:
		furthest = maxf(furthest, spawned[i].distance_to(simulation.positions[i]))
	_check(seabed.get_center() == saved and furthest < 0.1 and simulation.recycled_count == 0,
		"restoring the boat does not sweep newly spawned fish across the cube (max step %.4f)" % furthest)
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	travel.go_to(saved + Vector2(0.0, -2.0))
	for frame: int in 4:
		await get_tree().process_frame
	_check(travel.get_position() != saved and seabed.get_center() == travel.get_position(),
		"the seabed follows travel in the same live frame after restoring a save")
	main.queue_free()
	await get_tree().process_frame


func _load_settings() -> SeabedSettings:
	return load("res://resources/world/default_seabed.tres") as SeabedSettings


func _test_map() -> void:
	print("\n[seabed map]")
	var settings := _load_settings()
	var map := SeabedMap.new()
	map.build(settings)
	var again := SeabedMap.new()
	again.build(settings)
	_check(map.heights == again.heights and map.prop_position == again.prop_position, "the same seed builds the same world")

	var other_settings := _load_settings().duplicate() as SeabedSettings
	other_settings.world_seed = 12345
	var other := SeabedMap.new()
	other.build(other_settings)
	_check(other.heights != map.heights, "a different seed builds a different world")

	var low := INF
	var high := -INF
	for h: float in map.heights:
		low = minf(low, h)
		high = maxf(high, h)
	_check(low >= settings.height_low - settings.basin_depth - 0.0001 and high <= OceanBounds.SURFACE_HEIGHT + OceanBounds.PROP_HEADROOM, "heights stay in the configured band (%.2f .. %.2f)" % [low, high])
	var peak := settings.pinnacles[0]
	var rock := Vector2(peak.x, peak.y)
	_check(map.height_at(rock) > OceanBounds.SURFACE_HEIGHT + OceanBounds.WAVE_MARGIN, "a reef breaks through the waves")
	_check(not map.is_navigable(rock) and map.is_navigable(Vector2.ZERO), "the hull has clear water at spawn but cannot sail onto the summit")
	var deep := true
	var basin_center := Vector2.ONE * settings.period * 0.25
	for z: int in range(-16, 17):
		for x: int in range(-16, 17):
			deep = deep and map.height_at(basin_center + Vector2(x, z) / 8.0) < OceanBounds.FLOOR_HEIGHT
	_check(deep, "a full cube of open water fits over the basin")
	_check(map.height_at(Vector2.ZERO) > OceanBounds.FLOOR_HEIGHT, "the starting reef remains visible")
	_check(high - low > 0.4, "the seabed has real relief (%.2f units between the lowest and the highest point)" % (high - low))

	var period := settings.period
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var tiles := true
	for _i: int in 50:
		var p := Vector2(rng.randf_range(-40.0, 40.0), rng.randf_range(-40.0, 40.0))
		tiles = tiles and absf(map.height_at(p) - map.height_at(p + Vector2(period * 3.0, -period * 2.0))) < 0.0001
	_check(tiles, "the height map repeats every period in X and Z")
	var seam := 0.0
	for _i: int in 50:
		var y := rng.randf_range(0.0, period)
		seam = maxf(seam, absf(map.height_at(Vector2(period - 0.001, y)) - map.height_at(Vector2(0.001, y))))
		seam = maxf(seam, absf(map.height_at(Vector2(y, period - 0.001)) - map.height_at(Vector2(y, 0.001))))
	_check(seam < 0.005, "no visible seam where the map wraps (largest step %.4f)" % seam)
	var texel_center := Vector2(10.5, 20.5) * period / float(map.size)
	_check(is_equal_approx(map.height_at(texel_center), map.heights[20 * map.size + 10]), "CPU sampling matches the texel the GPU would read")
	var image := map.create_height_image()
	_check(image.get_size() == Vector2i(map.size, map.size) and image.get_format() == Image.FORMAT_RH, "the height image is a half-float map")
	_check(absf(image.get_pixel(10, 20).r - map.heights[20 * map.size + 10]) < 0.002, "the image holds the same heights")

	var expected := 0
	for kind: SeabedPropKind in settings.props:
		expected += kind.count_per_period
	_check(map.floor_prop_count >= int(expected * 0.9), "most floor props found a place (%d of %d)" % [map.floor_prop_count, expected])
	var spaced := true
	var on_ground := true
	var in_band := true
	var aligned := true
	var raised_kinds := {}
	for i: int in map.get_prop_count():
		var kind := settings.props[map.prop_kind[i]]
		var raised := i >= map.floor_prop_count
		var band := kind.reef_band if raised else kind.height_band
		on_ground = on_ground and absf(map.prop_ground[i] - map.height_at(map.prop_position[i])) < 0.0001
		in_band = in_band and map.prop_ground[i] >= band.x - 0.0001 and map.prop_ground[i] <= band.y + 0.0001
		var axis := map.prop_basis[i].y
		if raised and map.prop_ground[i] > 0.0:
			raised_kinds[kind.shape] = true
		var expected_axis := map.growth_axis(map.prop_position[i], kind.slope_alignment) if raised else Vector3.UP
		aligned = aligned and axis.is_equal_approx(expected_axis) and axis.is_equal_approx(again.prop_basis[i].y)
		for j: int in range(i + 1, map.get_prop_count()):
			var delta := map.wrap_delta(map.prop_position[i] - map.prop_position[j])
			var dy := map.prop_ground[i] - map.prop_ground[j] if j >= map.floor_prop_count else 0.0
			var spacing := maxf(map.prop_spacing[i], map.prop_spacing[j])
			spaced = spaced and delta.length_squared() + dy * dy >= spacing * spacing - 0.0001
	_check(spaced, "floor props keep horizontal spacing and reef roots keep 3D spacing")
	_check(on_ground, "every root touches the sampled terrain")
	_check(in_band, "all props respect their floor or reef height bands")
	_check(aligned, "growth follows the slope consistently for the same seed")
	_check(raised_kinds.has(SeabedPropKind.Shape.CORAL) and raised_kinds.has(SeabedPropKind.Shape.KELP), "coral and grass reach the upper half of the cube (%d reef patches)" % (map.get_prop_count() - map.floor_prop_count))

	var out_index := PackedInt32Array()
	var out_local := PackedVector2Array()
	var center := Vector2(3.3, -7.1)
	var n := map.collect_visible(center, 2.6, out_index, out_local)
	var inside := true
	for k: int in n:
		inside = inside and absf(out_local[k].x) <= 2.6 + 0.0001 and absf(out_local[k].y) <= 2.6 + 0.0001
	var shifted_index := PackedInt32Array()
	var shifted_local := PackedVector2Array()
	var n_shifted := map.collect_visible(center + Vector2(period, -period * 2.0), 2.6, shifted_index, shifted_local)
	_check(n > 0 and inside, "a 5.2 unit window sees props, all inside the window (%d)" % n)
	_check(n == n_shifted, "the window sees the same props one period further (the world is endless)")


func _test_travel() -> void:
	print("\n[boat travel]")
	var settings := load("res://resources/boat/default_boat.tres") as BoatSettings

	var anchored := BoatTravel.new()
	anchored.configure(settings)
	for _i: int in 600:
		anchored.step(1.0 / 60.0)
	_check(anchored.position == Vector2.ZERO and anchored.speed == 0.0 and anchored.get_scroll_velocity() == Vector2.ZERO, "a boat without a destination stays put and the scenery stands still")

	# North is -Z: the boat sails straight ahead (heading 0) and the scenery slides toward +Z.
	var ahead := BoatTravel.new()
	ahead.configure(settings)
	ahead.set_destination(Vector2(0.0, -6.0))
	var arrivals := 0
	var peak := 0.0
	var steps := 0
	var sample_velocity := Vector2.ZERO
	while steps < 60 * 400 and (arrivals == 0 or ahead.is_moving()):
		if ahead.step(1.0 / 60.0):
			arrivals += 1
		peak = maxf(peak, ahead.speed)
		steps += 1
		if steps == 60 * 20:
			sample_velocity = ahead.get_scroll_velocity()
	_check(arrivals == 1, "the boat arrives exactly once")
	_check(ahead.position.distance_to(Vector2(0.0, -6.0)) <= settings.arrival_radius + 0.05, "it anchors at the destination (%.3f away)" % ahead.position.distance_to(Vector2(0.0, -6.0)))
	_check(not ahead.is_moving() and not ahead.has_destination, "and then it is stopped (%.1f s of simulated sailing)" % (steps / 60.0))
	_check(peak <= settings.max_speed + 0.0001 and peak > settings.max_speed * 0.9, "it reaches but never exceeds the top speed (%.3f)" % peak)
	_check(sample_velocity.y > 0.05 and absf(sample_velocity.x) < 0.001, "while sailing north the scenery slides south")

	# Slow turns: destination behind the boat.
	var turning := BoatTravel.new()
	turning.configure(settings)
	turning.set_destination(Vector2(0.0, 3.0))
	var dt := 1.0 / 60.0
	var worst_turn := 0.0
	var worst_speed_while_misaligned := 0.0
	var previous := turning.heading
	var time_to_face := -1.0
	for step: int in 60 * 60:
		turning.step(dt)
		worst_turn = maxf(worst_turn, absf(wrapf(turning.heading - previous, -PI, PI)) / dt)
		previous = turning.heading
		var want := BoatTravel.yaw_of(turning.destination - turning.position)
		if absf(wrapf(want - turning.heading, -PI, PI)) > deg_to_rad(60.0):
			worst_speed_while_misaligned = maxf(worst_speed_while_misaligned, turning.speed)
		if time_to_face < 0.0 and absf(wrapf(want - turning.heading, -PI, PI)) < deg_to_rad(5.0):
			time_to_face = step * dt
	_check(worst_turn <= deg_to_rad(settings.turn_rate_degrees) + 0.001, "the bow never swings faster than the turn rate (%.1f deg/s)" % rad_to_deg(worst_turn))
	_check(time_to_face > 180.0 / settings.turn_rate_degrees * 0.8, "turning around takes its time (%.1f s)" % time_to_face)
	_check(worst_speed_while_misaligned < settings.max_speed * 0.3, "the boat hardly moves while the bow points away from the destination")

	# Frame-rate independence.
	var finals: Array[Vector2] = []
	for fps: int in [15, 30, 60, 144]:
		var run := BoatTravel.new()
		run.configure(settings)
		run.set_destination(Vector2(2.0, -3.0))
		for _i: int in fps * 30:
			run.step(1.0 / float(fps))
		finals.append(run.position)
	var spread := 0.0
	for p: Vector2 in finals:
		spread = maxf(spread, p.distance_to(finals[0]))
	_check(spread < 0.05, "the same journey at 15, 30, 60 and 144 FPS ends in the same place (spread %.3f)" % spread)

	# Stop: brake without a destination.
	var braking := BoatTravel.new()
	braking.configure(settings)
	braking.set_destination(Vector2(0.0, -50.0))
	for _i: int in 60 * 40:
		braking.step(1.0 / 60.0)
	var cruising := braking.speed
	braking.clear_destination()
	var stop_time := 0.0
	while braking.is_moving() and stop_time < 60.0:
		braking.step(1.0 / 60.0)
		stop_time += 1.0 / 60.0
	_check(cruising > settings.max_speed * 0.95, "far from the destination the boat cruises at top speed")
	_check(stop_time <= cruising / settings.brake_deceleration + 0.5 and not braking.is_moving(), "cancelling the journey brakes to a stop (%.1f s)" % stop_time)


func _test_scene() -> void:
	print("\n[scene integration]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var seabed: Seabed = ocean.get_node("Seabed")
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	var boat: Boat = ocean.get_node("Boat")
	var fish: FishManager = ocean.get_node("FishManager")
	var waves := ocean.get_wave_controller()
	for node: Node in [seabed, travel, boat, fish, waves]:
		node.set_process(false)

	_check(seabed.get_parent() == ocean, "the seabed lives inside the ocean (ocean-local, rotates with the diorama)")
	_check(seabed.get_visible_prop_count() > 5, "the reef shows props around the boat (%d)" % seabed.get_visible_prop_count())
	_check(seabed.get_terrain_material().get_shader_parameter("height_map") != null, "the terrain material has the height map")
	_check((ocean.get_node("UnderwaterRoot") as Node3D).visible == false, "the old placeholder props are hidden")
	_check(fish.get_simulation() != null and seabed.get_obstacles().size() > 0, "the fish live in the reef")

	for kind: SeabedPropKind in seabed.settings.props:
		var mesh := SeabedMeshBuilder.mesh_for_kind(kind)
		var bounds := mesh.get_aabb()
		_check(kind.model != null and mesh.get_surface_count() == 1 and (mesh.surface_get_format(0) & Mesh.ARRAY_FORMAT_COLOR) != 0, kind.display_name + " has one vertex-colored surface")
		_check(absf(bounds.get_center().y) < 0.001 and bounds.size.y > 0.0, kind.display_name + " is centered on its placement pivot")

	# Props never leave the cube, wherever the boat is.
	var first_obstacles := seabed.get_obstacles()
	var centers := seabed.habitat.obstacle_centers
	var radii := seabed.habitat.obstacle_radii
	var first_height := seabed.get_terrain_height(Vector2(0.4, -0.2))
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var worst_overshoot := -INF
	var strange := false
	var live_obstacles := true
	for _i: int in 200:
		seabed.set_center(Vector2(rng.randf_range(-500.0, 500.0), rng.randf_range(-500.0, 500.0)))
		live_obstacles = live_obstacles and centers == seabed.habitat.obstacle_centers and radii == seabed.habitat.obstacle_radii
		for sphere: Vector4 in seabed.get_obstacles():
			worst_overshoot = maxf(worst_overshoot, maxf(absf(sphere.x), absf(sphere.z)) + sphere.w - 2.0)
			strange = strange or not is_finite(sphere.x + sphere.y + sphere.z + sphere.w) or sphere.y + sphere.w > OceanBounds.SURFACE_HEIGHT - 0.3
	_check(worst_overshoot <= 0.001, "no obstacle sphere pokes out of a wall at 200 random places (worst %.4f)" % worst_overshoot)
	_check(not strange, "obstacles are finite and stay clear of the water surface")
	_check(live_obstacles, "schools retain live obstacle data when the reef moves")
	var period := seabed.settings.period
	seabed.set_center(Vector2(period * 5.0, -period * 3.0))
	var repeated := seabed.get_obstacles()
	var same := repeated.size() == first_obstacles.size() and absf(seabed.get_terrain_height(Vector2(0.4, -0.2)) - first_height) < 0.0001
	for a: Vector4 in first_obstacles:
		var found := false
		for b: Vector4 in repeated:
			if a.distance_to(b) < 0.001:
				found = true
		same = same and found
	_check(same, "a whole number of periods away the scene looks the same (endless world)")

	# Two readers can advance independently without consuming each other's movement.
	seabed.set_center(Vector2.ZERO)
	var readers: Array[FishSimulation] = [FishSimulation.new(), FishSimulation.new()]
	for reader: FishSimulation in readers:
		reader.setup([], seabed.habitat, Callable(), 1)
		reader.setup_visitors(fish.visitors, 0.0, Vector2.ONE, 1)
		reader.step(0.0)
	var start := readers[0].visitor_position
	seabed.set_center(Vector2(0.0, -0.5))
	readers[0].step(0.0)
	seabed.set_center(Vector2(0.3, -0.5))
	for i: int in readers.size():
		var reader := readers[i]
		reader.step(0.0)
		reader.step(0.0)
		_check(reader.visitor_index >= 0 and reader.visitor_position.is_equal_approx(start + Vector3(-0.3, 0.0, 0.5)),
			"school %d follows the same net movement exactly once" % i)

	# A real journey with fish: steering must cope with obstacles sliding by.
	seabed.set_center(Vector2.ZERO)
	var simulation := fish.get_simulation()
	simulation.hard_corrections = 0
	travel.go_to(Vector2(30.0, -20.0))
	var dt := 1.0 / 30.0
	var moved := false
	var finite := true
	for _i: int in 30 * 120:
		travel.advance(dt)
		seabed.set_center(travel.get_position())
		fish.advance(dt)
		moved = moved or travel.travel.is_moving()
		finite = finite and is_finite(simulation.positions[0].x)
	var hard := simulation.hard_corrections
	var recycled := simulation.recycled_count
	_check(moved and travel.get_position().length() > 3.0, "the boat sailed %.1f units in 120 s" % travel.get_position().length())
	_check(recycled > 5, "fish are carried by the water: %d left through the downstream wall and came back upstream in 120 s" % recycled)
	_check(simulation.get_alive_count() == simulation.count, "the number of fish in the water never changes")
	_check(finite and hard <= 5, "fish steer around the sliding reef (%d hard corrections in 120 s)" % hard)
	var contained := true
	for i: int in simulation.count:
		var p := simulation.positions[i]
		contained = contained and absf(p.x) <= 2.0 and absf(p.z) <= 2.0 and p.y < OceanBounds.SURFACE_HEIGHT and p.y > seabed.get_terrain_height(Vector2(p.x, p.z)) - 0.01
	_check(contained, "all fish are still inside the water and above the seabed")

	# Save and restore.
	travel.stop()
	SettingsManager.flush()
	var restored := TravelSystem.new()
	restored.setup(boat.settings)
	_check(restored.get_position().distance_to(travel.get_position()) < 0.001, "the boat's position is saved between sessions")
	restored.free()

	# Drive directly into the nearest summit, including the turn and final stop.
	var summit := seabed.settings.pinnacles[0]
	var destination := Vector2(summit.x, summit.y)
	travel.travel.position = Vector2.ZERO
	travel.travel.heading = BoatTravel.yaw_of(destination.normalized())
	travel.travel.speed = 0.0
	travel.go_to(destination)
	for tick: int in 600:
		travel.advance(dt)
		if not travel.is_sailing():
			break
	_check(not travel.is_sailing() and travel.get_position().length() > 0.1 and seabed.map.is_navigable(travel.get_position()) and travel.get_position().distance_to(destination) > BoatModel.HULL_LENGTH * 0.5, "a route onto dry rock stops offshore")

	# A click beyond the island must finish on the far side, including across tile seams.
	for rate: int in [15, 60, 144]:
		var origin := Vector2(seabed.map.get_period(), 0.0) if rate == 60 else Vector2.ZERO
		travel.travel.position = origin
		travel.travel.heading = BoatTravel.yaw_of(destination.normalized())
		travel.travel.speed = 0.0
		var goal := origin + destination * 2.6
		travel.go_to(goal)
		var journey := travel.travel
		_check(journey.route.size() > 1 and journey.get_distance_to_destination() > origin.distance_to(goal), "the chart route detours around rock at %d FPS" % rate)
		var safe := true
		for tick: int in 120 * rate:
			travel.advance(1.0 / rate)
			safe = safe and seabed.map.is_navigable(journey.position)
			if not travel.is_sailing():
				break
		_check(safe and journey.position.distance_to(goal) <= journey.arrival_radius + 0.01, "boat reaches far side safely at %d FPS (%.3f away)" % [rate, journey.position.distance_to(goal)])
	travel.travel.position = Vector2.ZERO
	travel.go_to(Vector2(0, 5))
	_check(travel.travel.route.size() == 1, "open water stays a direct course")
	travel.go_to(destination * 2.6)
	SettingsManager.flush()
	var resumed := TravelSystem.new()
	resumed.setup(boat.settings, seabed.map)
	_check(resumed.travel.route.size() > 1 and resumed.travel.destination.is_equal_approx(destination * 2.6), "a saved detour resumes with the original flag")
	resumed.free()
	travel.stop()
	_check(travel.travel.route.is_empty() and not travel.travel.has_destination, "anchoring cancels all remaining legs")

	# A new click just before impact must not lose the destination to the old momentum.
	var island := Vector2(-8.15, 8.34)
	var direction := Vector2.from_angle(TAU / 32.0)
	travel.travel.position = island - direction * 1.25
	travel.travel.heading = BoatTravel.yaw_of(direction)
	travel.travel.speed = boat.settings.max_speed
	var far_bank := island + direction * 2.8
	travel.go_to(far_bank)
	for tick: int in 15 * 140:
		travel.advance(1.0 / 15.0)
		if not travel.is_sailing():
			break
	_check(not travel.is_sailing() and travel.get_position().distance_to(far_bank) < 0.14, "a moving boat can change course close to a reef")

	main.queue_free()
	await get_tree().process_frame
