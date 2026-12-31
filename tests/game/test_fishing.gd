extends "res://tests/isolated_scene.gd"
## Headless logic tests for the fishing game: catching and respawning fish, the boat's hold,
## the automatic fishing timer, the boat panel (double click) and saving.
##
##   godot --headless --path . res://tests/game/test_fishing.tscn
##
## What headless cannot cover: how the panel looks, and the MultiMesh contents (caught fish
## collapse to zero scale). Check both in a real window.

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
	_test_catching()
	_test_catch_animation()
	_test_fishing_simulation()
	_test_hold()
	_test_deck_slots()
	await _test_scene()

	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _load_species() -> Array[FishSpecies]:
	var list: Array[FishSpecies] = []
	for path: String in SPECIES_PATHS:
		list.append(load(path) as FishSpecies)
	return list


## A fish simulation over flat terrain with no rocks, so the tests do not need the scene.
func _make_fish(seed_value: int) -> FishSimulation:
	var terrain := func(_p: Vector2) -> float: return UnderwaterTestProps.TERRAIN_HEIGHT
	var surface := func(_p: Vector2) -> float: return OceanBounds.SURFACE_HEIGHT
	var sim := FishSimulation.new()
	sim.setup(_load_species(), FishHabitat.new(terrain), surface, seed_value)
	return sim


func _test_catching() -> void:
	print("\n[catching and respawning fish]")
	var sim := _make_fish(11)
	var total := sim.count
	_check(total == 34 and sim.get_alive_count() == total, "all %d fish start alive" % total)

	var frozen := sim.positions[0]
	_check(sim.catch_fish(0, 5.0), "catching a living fish succeeds")
	_check(not sim.catch_fish(0, 5.0), "a caught fish cannot be caught again")
	_check(not sim.catch_fish(-1, 1.0) and not sim.catch_fish(total, 1.0), "out-of-range indices are rejected")
	_check(sim.get_alive_count() == total - 1, "one fish fewer in the water")

	for _i: int in 120: # 4 s at 30 FPS, shorter than the 5 s delay
		sim.step(1.0 / 30.0)
	_check(sim.alive[0] == 0 and sim.positions[0] == frozen, "a caught fish stays put while it waits to respawn")
	for _i: int in 60: # 6 s in total
		sim.step(1.0 / 30.0)
	var back := sim.positions[0]
	_check(sim.alive[0] == 1, "it respawns after the delay")
	_check(
		back.x >= FishSimulation.BOUNDS_MIN.x and back.x <= FishSimulation.BOUNDS_MAX.x
		and back.y >= FishSimulation.BOUNDS_MIN.y and back.y <= FishSimulation.BOUNDS_MAX.y
		and back.z >= FishSimulation.BOUNDS_MIN.z and back.z <= FishSimulation.BOUNDS_MAX.z,
		"it comes back inside the ocean",
	)
	_check(sim.hard_corrections == 0 and sim.get_alive_count() == total, "no hard corrections, the population is whole again")

	# Random picks never return a caught fish, and an empty ocean returns -1.
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	for i: int in 10:
		sim.catch_fish(i, 1000.0)
	var only_alive := true
	for _i: int in 300:
		var index := sim.random_alive_index(rng)
		only_alive = only_alive and index >= 10 and sim.alive[index] == 1
	_check(only_alive, "random_alive_index only returns fish that are in the water")
	var emptied := _make_fish(12)
	for i: int in total:
		emptied.catch_fish(i, 1.0)
	_check(emptied.random_alive_index(rng) == -1, "no fish left -> -1")
	for _i: int in 90: # 3 s with nobody alive, then everybody respawns
		emptied.step(1.0 / 30.0)
	_check(emptied.get_alive_count() == total and emptied.hard_corrections == 0, "an emptied ocean refills without errors or corrections")

	# A respawned fish swims in from the edge instead of appearing in the middle of the water.
	var arrivals := _make_fish(13)
	arrivals.catch_fish(1, 0.5)
	arrivals.catch_fish(20, 0.5)
	var entered := {}
	var at_edge := true
	var starts_small := true
	var heads_inward := true
	for _i: int in 60:
		arrivals.step(1.0 / 60.0)
		for index: int in [1, 20]:
			if arrivals.alive[index] == FishSimulation.SWIMMING and not entered.has(index):
				entered[index] = true
				var p := arrivals.positions[index]
				var edge_distance := minf(
					minf(p.x - FishSimulation.BOUNDS_MIN.x, FishSimulation.BOUNDS_MAX.x - p.x),
					minf(p.z - FishSimulation.BOUNDS_MIN.z, FishSimulation.BOUNDS_MAX.z - p.z),
				)
				at_edge = at_edge and edge_distance < 0.2
				starts_small = starts_small and arrivals.scales[index] < 0.1
				heads_inward = heads_inward and arrivals.velocities[index].dot(Vector3(-p.x, 0.0, -p.z)) > 0.0
	_check(entered.size() == 2 and at_edge, "respawned fish appear at the edge of the ocean (not in the middle)")
	_check(starts_small and heads_inward, "they start tiny and head inward")
	for _i: int in 180: # 3 s more: the swim-in is 2 s long
		arrivals.step(1.0 / 60.0)
	_check(is_equal_approx(arrivals.scales[1], 1.0) and is_equal_approx(arrivals.scales[20], 1.0) and arrivals.hard_corrections == 0, "they reach full size while swimming in, with no hard corrections")


func _test_catch_animation() -> void:
	print("\n[catch animation: a hooked fish is pulled to the boat]")
	var sim := _make_fish(21)
	var total := sim.count
	var target := Vector3(0.6, 1.8, 0.4)
	sim.catch_target = target
	var index := 3
	var start := sim.positions[index]
	var completed: Array[int] = []
	sim.catch_completed.connect(func(i: int) -> void: completed.append(i))

	_check(sim.begin_catch(index, 5.0, 1.0), "a swimming fish can be hooked")
	_check(not sim.begin_catch(index, 5.0, 1.0), "a hooked fish cannot be hooked again")
	_check(
		sim.alive[index] == FishSimulation.BEING_CAUGHT and sim.get_catching_count() == 1 and sim.get_alive_count() == total - 1,
		"it counts as being caught, not as swimming",
	)
	var rng := RandomNumberGenerator.new()
	rng.seed = 8
	var never_picked := true
	for _i: int in 300:
		never_picked = never_picked and sim.random_alive_index(rng) != index
	_check(never_picked, "the fishing timer never picks a fish that is already being pulled in")

	var first_distance := start.distance_to(target)
	var distance_at_half := INF
	var facing_at_60 := 0.0
	var scale_before_70 := true
	var scale_never_grows := true
	var previous_scale := 1.0
	var completed_early := false
	var second_target := Vector3(-0.5, 1.8, -0.5)
	for step: int in 62: # 1.03 s at 60 FPS for a 1.0 s catch
		sim.step(1.0 / 60.0)
		if step == 29:
			distance_at_half = sim.positions[index].distance_to(target)
			# The boat keeps sailing: the fish follows the new target from here on.
			sim.catch_target = second_target
		if step == 39:
			var direction := (second_target - sim.positions[index]).normalized()
			facing_at_60 = (sim.orientations[index] * Vector3.FORWARD).dot(direction)
		if step < 40:
			scale_before_70 = scale_before_70 and sim.scales[index] > 0.99
		scale_never_grows = scale_never_grows and sim.scales[index] <= previous_scale + 0.0001
		previous_scale = sim.scales[index]
		if step < 55 and not completed.is_empty():
			completed_early = true
	_check(distance_at_half < first_distance * 0.75, "halfway through it is much closer to the boat (%.2f of %.2f)" % [distance_at_half, first_distance])
	_check(facing_at_60 > 0.5, "it faces the boat while it is pulled in (dot %.2f)" % facing_at_60)
	_check(scale_before_70 and scale_never_grows and is_zero_approx(sim.scales[index]), "it stays full size, then shrinks to nothing and never grows")
	_check(not completed_early and completed == [index], "catch_completed fires once, only at the end (%s)" % str(completed))
	_check(sim.alive[index] == FishSimulation.GONE and sim.positions[index].distance_to(second_target) < 0.001, "it ends exactly at the boat's latest position")
	_check(sim.hard_corrections == 0 and is_finite(sim.positions[index].x), "the animation causes no hard corrections")

	for _i: int in 330: # 5.5 s more: the 5 s respawn delay starts when the fish arrives
		sim.step(1.0 / 60.0)
	_check(sim.alive[index] == FishSimulation.SWIMMING, "it comes back after the delay")
	for _i: int in 150: # the swim-in from the edge takes 2 s
		sim.step(1.0 / 60.0)
	_check(is_equal_approx(sim.scales[index], 1.0), "...and is at full size once it has swum in")
	_check(sim.get_alive_count() == total and sim.hard_corrections == 0, "the whole population is swimming again")


func _test_deck_slots() -> void:
	print("\n[deck slots for the fish on the boat]")
	var slots := BoatModel.get_cargo_slots()
	_check(slots.size() == BoatModel.CARGO_SLOT_COUNT, "%d slots" % slots.size())
	var on_deck := true
	var clear_of_mast := true
	var distinct := {}
	for slot: Transform3D in slots:
		var o := slot.origin
		on_deck = on_deck and absf(o.x) <= 0.14 and o.z >= -0.27 and o.z <= 0.04 and o.y > BoatModel.DECK_TOP and o.y < BoatModel.MAST_TOP
		clear_of_mast = clear_of_mast and Vector2(o.x, o.z).distance_to(Vector2(0.0, -0.1)) > 0.05
		distinct[o] = true
	_check(on_deck, "every slot is on the foredeck, above the deck and below the mast top")
	_check(clear_of_mast, "no slot is inside the mast")
	_check(distinct.size() == slots.size(), "slots are all different")


func _make_settings(bite_min: float, bite_max: float) -> FishingSettings:
	var settings := FishingSettings.new()
	settings.bite_delay_min = bite_min
	settings.bite_delay_max = bite_max
	settings.respawn_delay_min = 1000.0
	settings.respawn_delay_max = 1000.0
	settings.catch_animation_seconds = 1.0
	settings.recast_delay = 0.5
	settings.approach_timeout = 6.0
	settings.bite_range = 3.0
	return settings


func _nearest_swimming(fish: FishSimulation, point: Vector3) -> int:
	var best := -1
	var best_distance := INF
	for i: int in fish.count:
		var distance := fish.positions[i].distance_to(point)
		if fish.alive[i] == FishSimulation.SWIMMING and distance < best_distance:
			best_distance = distance
			best = i
	return best


func _test_fishing_simulation() -> void:
	print("\n[the fishing loop: hook, bite, reel]")
	var dt := 1.0 / 30.0
	var settings := _make_settings(1.0, 1.0)
	var fish := _make_fish(5)
	fish.catch_target = Vector3(0.0, 1.8, 0.0)
	var rest_hook := Vector3(0.4, 1.1, 0.3)
	var fishing := FishingSimulation.new()
	fishing.setup(settings, 99, rest_hook)
	var completed: Array[int] = []
	fish.catch_completed.connect(func(i: int) -> void: completed.append(i))

	_check(fishing.phase == FishingSimulation.Phase.WAITING and is_equal_approx(fishing.get_time_to_next_bite(), 1.0), "the hook starts in the water, one bite delay from the first call")
	for _i: int in 14: # 0.47 s: too early
		fishing.step(dt, fish, rest_hook)
	_check(fishing.phase == FishingSimulation.Phase.WAITING and fishing.hook_position == rest_hook, "nothing happens before the bite delay; the hook hangs at its rest spot")
	var expected := _nearest_swimming(fish, rest_hook)
	for _i: int in 20: # fish are not stepped while waiting, so the nearest fish cannot change
		fishing.step(dt, fish, rest_hook)
		if fishing.phase != FishingSimulation.Phase.WAITING:
			break
	_check(fishing.phase == FishingSimulation.Phase.APPROACHING and fishing.get_target_index() == expected, "after the delay the nearest swimming fish is called (#%d)" % expected)
	_check(fish.states[expected] == FishSimulation.State.BITING and fish.alive[expected] == FishSimulation.SWIMMING, "it is a real swimming fish, now heading for the hook")

	var attached := -1
	var steps_to_attach := 0
	for step: int in 300: # up to 10 s
		attached = fishing.step(dt, fish, rest_hook)
		fish.step(dt)
		if attached >= 0:
			steps_to_attach = step
			break
	_check(attached == expected and fishing.phase == FishingSimulation.Phase.REELING, "it swam to the hook and attached after %.1f s" % (float(steps_to_attach) * dt))
	_check(fish.alive[expected] == FishSimulation.BEING_CAUGHT, "and is now reeled in toward the boat")

	var mouth_ok := true
	var hook_moved := false
	var steps_reeling := 0
	while fishing.phase == FishingSimulation.Phase.REELING and steps_reeling < 200:
		# The hook is placed from the fish's state at the start of the step, so measure the mouth first.
		var half_length := fish.species[fish.species_of[expected]].body_length * 0.5 * fish.scales[expected]
		var mouth := fish.positions[expected] + fish.orientations[expected] * Vector3.FORWARD * half_length
		fishing.step(dt, fish, rest_hook)
		if fishing.phase == FishingSimulation.Phase.REELING:
			mouth_ok = mouth_ok and fishing.hook_position.distance_to(mouth) < 0.01
			hook_moved = hook_moved or fishing.hook_position.distance_to(rest_hook) > 0.3
		fish.step(dt)
		steps_reeling += 1
	_check(mouth_ok and hook_moved, "while reeling, the hook rides on the fish's mouth and leaves its rest spot")
	_check(completed == [expected] and fishing.phase == FishingSimulation.Phase.RECASTING, "the catch completes once, then the hook is recast")
	var recast_start := fishing.hook_position
	for _i: int in 6:
		fishing.step(dt, fish, rest_hook)
		fish.step(dt)
	_check(fishing.hook_position.distance_to(rest_hook) < recast_start.distance_to(rest_hook), "the hook glides back toward its rest spot")
	for _i: int in 30:
		fishing.step(dt, fish, rest_hook)
		fish.step(dt)
	_check(fishing.phase == FishingSimulation.Phase.WAITING and fishing.hook_position.is_equal_approx(rest_hook), "back to waiting with the hook at its rest spot")

	# More cycles: every catch is a different fish and nothing breaks.
	for _i: int in 900: # 30 s
		fishing.step(dt, fish, rest_hook)
		fish.step(dt)
	var unique := {}
	for index: int in completed:
		unique[index] = true
	_check(completed.size() >= 3 and unique.size() == completed.size(), "%d catches in 31 s, all different fish" % completed.size())
	_check(fish.hard_corrections == 0, "no hard corrections while fish swim to the hook (%d)" % fish.hard_corrections)

	# A fish that never reaches the hook loses interest and goes back to normal swimming.
	var slow_settings := _make_settings(0.5, 0.5)
	slow_settings.approach_timeout = 0.3
	slow_settings.bite_range = 5.0
	var far_fish := _make_fish(6)
	var far_hook := Vector3(1.5, 1.0, 1.5)
	var impatient := FishingSimulation.new()
	impatient.setup(slow_settings, 1, far_hook)
	var called := -1
	var gave_up := false
	for _i: int in 240:
		impatient.step(dt, far_fish, far_hook)
		far_fish.step(dt)
		if impatient.phase == FishingSimulation.Phase.APPROACHING:
			called = impatient.get_target_index()
		elif called >= 0 and impatient.phase == FishingSimulation.Phase.WAITING:
			gave_up = true
			break
	_check(gave_up and far_fish.states[called] != FishSimulation.State.BITING and far_fish.alive[called] == FishSimulation.SWIMMING, "a fish that does not make it in time is released and swims on")

	# Nobody close enough: the boat just keeps waiting.
	var strict := _make_settings(0.5, 0.5)
	strict.bite_range = 0.01
	var quiet_fish := _make_fish(7)
	var patient := FishingSimulation.new()
	patient.setup(strict, 1, rest_hook)
	var ever_approached := false
	for _i: int in 450: # 15 s, several retries
		patient.step(dt, quiet_fish, rest_hook)
		quiet_fish.step(dt)
		ever_approached = ever_approached or patient.phase != FishingSimulation.Phase.WAITING
	_check(not ever_approached and quiet_fish.get_alive_count() == quiet_fish.count, "with no fish in range nothing is called and nobody is hooked")

	# A huge time step (PC woke from sleep) calls one fish, it does not hook anything instantly.
	var woke := FishingSimulation.new()
	woke.setup(_make_settings(1.0, 1.0), 4, rest_hook)
	var woke_fish := _make_fish(8)
	var woke_result := woke.step(100.0, woke_fish, rest_hook)
	_check(woke_result == -1 and woke.phase == FishingSimulation.Phase.APPROACHING and woke_fish.get_catching_count() == 0, "a huge time step only calls a fish")

	# Seeds: same seed same bites at the same moments, another seed differs.
	var run := func(seed_value: int) -> Array[int]:
		var sim := _make_fish(9)
		sim.catch_target = Vector3(0.0, 1.8, 0.0)
		var loop := FishingSimulation.new()
		loop.setup(_make_settings(1.0, 4.0), seed_value, rest_hook)
		var log: Array[int] = []
		for step: int in 1800: # 60 s
			var hooked := loop.step(dt, sim, rest_hook)
			sim.step(dt)
			if hooked >= 0:
				log.append(hooked)
				log.append(step)
		return log
	var a: Array[int] = run.call(5)
	var b: Array[int] = run.call(5)
	var c: Array[int] = run.call(6)
	_check(not a.is_empty() and a == b, "same seed, same catches at the same moments")
	_check(a != c, "a different seed gives different catches")


func _test_hold() -> void:
	print("\n[boat hold]")
	var list := _load_species()
	var hold := BoatHold.new()
	hold.setup(list)
	_check(hold.get_total_count() == 0 and is_zero_approx(hold.get_total_weight()), "an empty hold has no fish and no weight")
	hold.add(0)
	hold.add(0)
	hold.add(2)
	hold.add(99)
	hold.add(-1)
	_check(hold.get_total_count() == 3 and hold.get_count(0) == 2 and hold.get_count(2) == 1, "counts per species, bad indices ignored")
	var expected_weight := 2.0 * list[0].weight_kg + list[2].weight_kg
	_check(is_equal_approx(hold.get_total_weight(), expected_weight), "weight adds up (%.2f kg)" % expected_weight)

	_check(hold.get_rarest_species() >= 0 and list[hold.get_rarest_species()].rarity == maxi(list[0].rarity, list[2].rarity), "the rarest species is the caught one with the highest rarity")
	var empty_hold := BoatHold.new()
	empty_hold.setup(list)
	_check(empty_hold.get_rarest_species() == -1, "an empty hold has no rarest species")

	var restored := BoatHold.new()
	restored.setup(list)
	restored.load_dictionary(hold.to_dictionary())
	_check(restored.get_count(0) == 2 and restored.get_count(1) == 0 and restored.get_count(2) == 1, "saving and loading round-trips")

	var damaged := BoatHold.new()
	damaged.setup(list)
	damaged.load_dictionary({list[0].display_name: -4, "Extinct fish": 7, list[1].display_name: "x", list[2].display_name: 5})
	_check(damaged.get_count(0) == 0 and damaged.get_count(1) == 0 and damaged.get_count(2) == 5, "negative, wrong-type and unknown entries are ignored")


func _double_click() -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = true
	event.double_click = true
	event.position = Vector2(300.0, 300.0)
	return event


func _label_texts(node: Node) -> String:
	var text := ""
	if node is Label:
		text += (node as Label).text + "\n"
	for child: Node in node.get_children():
		text += _label_texts(child)
	return text


func _test_scene() -> void:
	print("\n[boat panel and the running game]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var fish: FishManager = ocean.get_node("FishManager")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var interaction: InteractionController = main.get_node("InteractionSystem/InteractionController")
	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var popup: AnchoredPopupWindow = main.get_node("Interface/BoatPopup")
	var panel: BoatPanel = popup.get_node("BoatPanel")
	var fishing: FishingSystem = main.get_node("GameSystem/FishingSystem")
	ocean.get_wave_controller().set_process(false)
	(ocean.get_node("Boat") as Boat).set_process(false)
	fish.set_process(false)
	fishing.set_process(false)

	var silhouette := mouse_region.get_polygon()
	_check(popup.force_native and popup.borderless and popup.transparent and popup.transient and popup.unfocusable and not popup.always_on_top, "the panel lives in its own native, borderless, transparent window owned by the cube window")
	var orientation_before := rotation.get_orientation()
	_check(not panel.is_open(), "the boat panel starts closed")
	_check(fishing.get_hold().get_total_count() == 0, "a fresh save starts with an empty hold")

	interaction._unhandled_input(_double_click())
	_check(panel.is_open(), "double click opens the boat panel")
	_check(rotation.get_orientation().is_equal_approx(orientation_before), "...and does not touch the rotation")
	var texts := _label_texts(panel)
	var boat: Boat = ocean.get_node("Boat")
	_check(texts.contains(boat.settings.display_name), "the panel shows the boat name")
	_check(texts.contains("0 Knots"), "the panel shows the speed of the boat at anchor (0 knots)")
	_check(texts.contains("LVL %d" % boat.settings.level) and texts.contains(boat.settings.boat_type) and texts.contains(boat.settings.gear_name), "the panel shows level, boat type and gear")
	_check(texts.contains("%d kg" % roundi(boat.settings.storage_capacity_kg)) and texts.contains("%d L" % roundi(boat.settings.fuel_capacity_l)), "the panel shows storage and fuel capacity")
	_check(texts.contains(boat.settings.area_name) and texts.contains(boat.settings.region_name), "the panel shows the location")
	_check(texts.contains("0.0") and texts.contains(" / %d kg" % roundi(boat.settings.storage_capacity_kg)), "an empty hold shows 0.0 of the capacity")
	_check(texts.contains("None yet"), "no rarest catch before the first fish")
	var breakdown := panel._count_breakdown()
	for species: FishSpecies in fish.get_simulation().species:
		_check(breakdown.contains(species.display_name), "the fish count tooltip lists %s" % species.display_name)

	_check(texts.contains("Line in the water, waiting") and texts.contains("No catch yet this session"), "the panel shows the fishing status and that nothing was caught yet")
	_check(popup.is_open(), "the popup window is open") # its visibility and size are checked in inspect_boat_panel (the headless window reports itself as minimized)
	mouse_region.rebuild_polygon()
	_check(mouse_region.get_polygon() == silhouette, "the panel does not touch the cube's passthrough polygon (it is a separate window)")
	var bounds := mouse_region.get_silhouette_bounds()
	_check(Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size).encloses(bounds) and bounds.has_area(), "the anchor rectangle is the cube silhouette inside its window (%s)" % bounds)

	# A real catch: the hook hangs, a fish swims to it, is reeled in, and only then is counted.
	var caught_species: Array[int] = []
	fishing.fish_caught.connect(func(species_index: int) -> void: caught_species.append(species_index))
	var alive_before := fish.get_alive_count()
	var cargo: BoatCargoDisplay = main.get_node("GameSystem/BoatCargoDisplay")
	var rig: FishingRig = main.get_node("GameSystem/FishingRig")
	rig.set_process(false)
	var hold := fishing.get_hold()
	var fishing_loop := fishing.get_simulation()
	fishing.settings.bite_range = 4.0 # this shared resource is only used by the tests in this process
	var boat_node: Boat = ocean.get_node("Boat")

	rig.advance()
	var hook := fishing.get_hook_position()
	_check(hook.y < OceanBounds.SURFACE_HEIGHT - 0.5 and hook.distance_to(boat_node.get_hook_rest_position(fishing.settings.hook_depth)) < 0.001, "the hook hangs under the water, below the rod tip (y %.2f)" % hook.y)
	_check(is_equal_approx(hook.x, boat_node.get_rod_tip().x) and is_equal_approx(hook.z, boat_node.get_rod_tip().z), "...straight below the rod tip")
	_check(rig.get_hook().position.distance_to(hook) < 0.001 and rig.get_line_above().visible and rig.get_line_below().visible, "the rig draws the line above and below the water and the hook")
	_check(BoatModel.ROD_TIP.y < BoatModel.MAST_TOP and (boat_node.get_hull().get_node_or_null("Rod") as MeshInstance3D) != null, "the rod is part of the hull and lower than the mast")

	fishing_loop.bite_now()
	var saw_approach := false
	var saw_reeling := false
	var not_counted_early := true
	var hook_followed_fish := true
	for _i: int in 900: # up to 30 s
		fishing.advance(1.0 / 30.0)
		fish.advance(1.0 / 30.0)
		rig.advance()
		if fishing_loop.phase == FishingSimulation.Phase.APPROACHING:
			saw_approach = true
		if fishing_loop.phase == FishingSimulation.Phase.REELING and caught_species.is_empty():
			saw_reeling = true
			not_counted_early = not_counted_early and hold.get_total_count() == 0 and cargo.get_visible_count() == 0
			hook_followed_fish = hook_followed_fish and rig.get_hook().position.distance_to(fishing.get_hook_position()) < 0.001
		if not caught_species.is_empty():
			break
	_check(saw_approach and saw_reeling, "a swimming fish was called to the hook, attached, and reeled in")
	_check(not_counted_early and hook_followed_fish, "...it was not in the hold or on the deck until it arrived, and the hook rode on it")
	_check(caught_species.size() == 1 and hold.get_total_count() == 1, "it arrived: one signal, one fish in the hold")
	_check(fish.get_alive_count() == alive_before - 1 and fish.get_simulation().get_catching_count() == 0, "the fish left the water")
	texts = _label_texts(panel)
	_check(texts.contains("%.1f" % hold.get_total_weight()) and not texts.contains("None yet"), "the open panel shows the new hold weight and the rarest catch")
	_check(texts.contains("Last catch: "), "...and the last catch")
	var saved: Variant = SettingsManager.get_value("game", "hold", {})
	var saved_total := 0
	if saved is Dictionary:
		for amount: Variant in (saved as Dictionary).values():
			saved_total += int(amount)
	_check(saved_total == 1, "the hold is written to the settings (%d fish)" % saved_total)
	_check(cargo.get_visible_count() == 1 and cargo.get_multimesh(caught_species[0]).visible_instance_count == 1, "one fish now lies on the deck")
	_check(cargo.get_cargo_root().get_parent() == (ocean.get_node("Boat") as Boat).get_hull(), "the deck fish are children of the hull, so they tilt with the boat")
	for _i: int in 12:
		fishing.fish_caught.emit(2)
	var shown_total := 0
	for species_index: int in hold.get_species_count():
		shown_total += cargo.get_multimesh(species_index).visible_instance_count
	_check(cargo.get_visible_count() == BoatModel.CARGO_SLOT_COUNT and shown_total == BoatModel.CARGO_SLOT_COUNT, "the deck never shows more than %d fish; new catches replace the oldest" % BoatModel.CARGO_SLOT_COUNT)
	_check(cargo.get_multimesh(2).visible_instance_count == BoatModel.CARGO_SLOT_COUNT, "after 12 more of one species the whole pile is that species")

	# Closing: the double click toggles, Escape and the menu entry also work.
	interaction._unhandled_input(_double_click())
	_check(not panel.is_open(), "a second double click closes it")
	_check(not popup.visible, "...and the popup window is hidden")
	(main.get_node("Interface/ContextMenu") as ContextMenu).boat_panel_requested.emit()
	_check(panel.is_open(), "the context menu entry opens the panel")

	# A caught fish cannot stay selected or be clicked again.
	var simulation := fish.get_simulation()
	var screen_position := camera.unproject_position(ocean.global_transform * simulation.positions[5])
	fish.select_at(screen_position, camera)
	var selected := fish.get_selected_index()
	_check(selected >= 0, "a fish is selected")
	simulation.begin_catch(selected, 50.0)
	fish.advance(1.0 / 30.0)
	_check(fish.get_selected_index() == -1, "hooking the selected fish clears the selection")
	fish.select_at(screen_position, camera)
	_check(fish.get_selected_index() != selected, "a caught fish cannot be selected")

	main.queue_free()
	await get_tree().process_frame

	# The hold survives a restart (a new scene reads the saved settings).
	var again := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(again)
	await get_tree().process_frame
	await get_tree().process_frame
	var restored: FishingSystem = again.get_node("GameSystem/FishingSystem")
	_check(restored.get_hold().get_total_count() == 1, "after a restart the hold still has the fish")
	var restored_cargo: BoatCargoDisplay = again.get_node("GameSystem/BoatCargoDisplay")
	_check(restored_cargo.get_visible_count() == 1, "...and it is lying on the deck again")
	again.queue_free()
	await get_tree().process_frame
