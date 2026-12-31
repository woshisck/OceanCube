extends "res://tests/isolated_scene.gd"
## Real-window check of the fishing: rod, line, hook, a fish swimming to the hook and being reeled in,
## and the fish on the boat's deck (NOT headless; ~40 s).
##
##   godot --path . res://tests/game/inspect_catch.tscn -- --out=C:/some/dir
##
## Saves catch_sequence.png (5 moments: hook waiting, fish swimming to it, attached, reeling, landed),
## deck_closeup.png (a full pile of fish on the deck, seen from above) and checks:
##  - the fishing really goes through its phases with a fish that was swimming in the scene,
##  - the instance transform uploaded for the hooked fish follows the simulation,
##  - deck fish are above the waterline and on the deck, in ocean-local space,
##  - every visible pixel stays inside the mouse passthrough polygon (rod and line included).

const CROP := 170
const ZOOM := 3

var _failures: int = 0


func _ready() -> void:
	_run.call_deferred()


func _check(condition: bool, label: String) -> void:
	if condition:
		print("  PASS  ", label)
	else:
		_failures += 1
		printerr("  FAIL  ", label)


func _run() -> void:
	var output_dir := "user://"
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--out="):
			output_dir = argument.trim_prefix("--out=")
	if not output_dir.ends_with("/"):
		output_dir += "/"

	SettingsManager.set_value("debug", "overlay_visible", false)
	SettingsManager.set_value("game", "hold", {})

	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	for _i: int in 30:
		await get_tree().process_frame

	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var boat: Boat = ocean.get_node("Boat")
	var fish: FishManager = ocean.get_node("FishManager")
	var fishing: FishingSystem = main.get_node("GameSystem/FishingSystem")
	var cargo: BoatCargoDisplay = main.get_node("GameSystem/BoatCargoDisplay")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var window := get_tree().root
	var simulation := fish.get_simulation()
	var loop := fishing.get_simulation()
	# The placeholder balls and rocks would hide the fish in some frames; the fish still steer around them.
	(ocean.get_node("UnderwaterRoot") as Node3D).visible = false
	fishing.settings.bite_range = 4.0

	var crops: Array[Image] = []
	var outside_total := 0

	# 1. The hook waits under the water, the line runs from the rod tip.
	await get_tree().create_timer(0.5).timeout
	crops.append(_crop(window, camera, ocean, (boat.get_rod_tip() + fishing.get_hook_position()) * 0.5))
	outside_total += _pixels_outside(window.get_texture().get_image(), mouse_region.get_polygon())
	var hook_now := fishing.get_hook_position()
	_check(hook_now.y < OceanBounds.SURFACE_HEIGHT - 0.5, "the hook hangs under the water (y %.2f, surface %.2f)" % [hook_now.y, OceanBounds.SURFACE_HEIGHT])
	_check(loop.phase == FishingSimulation.Phase.WAITING, "the fishing is waiting for a bite")

	# 2. A bite: the nearest swimming fish is called and swims to the hook.
	loop.bite_now()
	var waited := 0.0
	while loop.phase != FishingSimulation.Phase.APPROACHING and waited < 8.0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	var target := loop.get_target_index()
	_check(target >= 0, "a fish was called to the hook (#%d, %s)" % [target, simulation.species[simulation.species_of[target]].display_name if target >= 0 else "-"])
	var start_distance := simulation.positions[target].distance_to(fishing.get_hook_position())
	await get_tree().create_timer(0.8).timeout
	crops.append(_crop(window, camera, ocean, (simulation.positions[target] + fishing.get_hook_position()) * 0.5))
	outside_total += _pixels_outside(window.get_texture().get_image(), mouse_region.get_polygon())
	print("  fish %d was %.2f units from the hook, now %.2f (phase %s)" % [target, start_distance, simulation.positions[target].distance_to(fishing.get_hook_position()), loop.get_phase_name()])

	# 3. It attaches and is reeled in.
	waited = 0.0
	while loop.phase != FishingSimulation.Phase.REELING and waited < 12.0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	_check(loop.phase == FishingSimulation.Phase.REELING and loop.get_target_index() == target, "the called fish reached the hook and is being reeled in (after %.1f s)" % waited)
	var multimesh := (fish.get_child(simulation.species_of[target]) as MultiMeshInstance3D).multimesh
	var range_info := simulation.get_species_range(simulation.species_of[target])
	crops.append(_crop(window, camera, ocean, fishing.get_hook_position()))
	await get_tree().create_timer(0.5).timeout
	var uploaded := multimesh.get_instance_transform(target - range_info.x)
	_check(uploaded.origin.distance_to(simulation.positions[target]) < 0.05, "the MultiMesh transform of the hooked fish follows the simulation")
	crops.append(_crop(window, camera, ocean, (boat.get_rod_tip() + fishing.get_hook_position()) * 0.5))
	outside_total += _pixels_outside(window.get_texture().get_image(), mouse_region.get_polygon())

	# 4. It lands.
	waited = 0.0
	while fishing.get_hold().get_total_count() == 0 and waited < 6.0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	await get_tree().create_timer(0.4).timeout
	crops.append(_crop(window, camera, ocean, boat.get_rod_tip() + Vector3(-0.2, -0.1, 0.0)))
	_check(fishing.get_hold().get_total_count() == 1 and cargo.get_visible_count() == 1, "it landed: in the hold and on the deck")
	_check(simulation.alive[target] == FishSimulation.GONE, "the fish that was swimming in the scene is gone from the water (it was not a copy)")
	_check(outside_total == 0, "during the fishing no visible pixel is outside the passthrough polygon (%d found)" % outside_total)

	var sheet := Image.create_empty(crops.size() * CROP * ZOOM, CROP * ZOOM, false, Image.FORMAT_RGBA8)
	for i: int in crops.size():
		sheet.blit_rect(crops[i], Rect2i(Vector2i.ZERO, crops[i].get_size()), Vector2i(i * CROP * ZOOM, 0))
	print("  saved ", output_dir + "catch_sequence.png", " error ", sheet.save_png(output_dir + "catch_sequence.png"))

	# --- the deck: a full pile, seen from above -------------------------------------------------
	for i: int in 9:
		fishing.fish_caught.emit(i % 3)
	await get_tree().create_timer(1.2).timeout # let the pop-in animation end
	_check(cargo.get_visible_count() == BoatModel.CARGO_SLOT_COUNT, "a full pile of %d fish on the deck" % cargo.get_visible_count())

	var hull := boat.get_hull()
	var to_ocean := ocean.global_transform.affine_inverse()
	var above_water := true
	var below_mast := true
	var checked := 0
	for species: int in simulation.species.size():
		var deck_multimesh := cargo.get_multimesh(species)
		for k: int in deck_multimesh.visible_instance_count:
			var local := deck_multimesh.get_instance_transform(k).origin
			var ocean_point := to_ocean * (hull.global_transform * local)
			above_water = above_water and ocean_point.y > OceanBounds.SURFACE_HEIGHT + boat.get_hull_height() + BoatModel.DECK_TOP - 0.05
			below_mast = below_mast and ocean_point.y < OceanBounds.SURFACE_HEIGHT + boat.get_hull_height() + BoatModel.MAST_TOP
			checked += 1
	_check(checked == BoatModel.CARGO_SLOT_COUNT, "read back %d deck instances from the MultiMeshes" % checked)
	_check(above_water, "deck fish are above the waterline, on the deck (ocean-local)")
	_check(below_mast, "deck fish stay below the mast top")

	rotation.set_orientation(Quaternion.from_euler(Vector3(deg_to_rad(60.0), deg_to_rad(-25.0), 0.0)))
	for _i: int in 12:
		await get_tree().process_frame
	var frame := window.get_texture().get_image()
	var center := camera.unproject_position(ocean.global_transform * (boat.get_catch_point() + Vector3(0.0, 0.2, 0.0)))
	var origin := Vector2i(clampi(int(center.x) - 90, 0, frame.get_width() - 180), clampi(int(center.y) - 90, 0, frame.get_height() - 180))
	var closeup := frame.get_region(Rect2i(origin, Vector2i(180, 180)))
	closeup.resize(180 * 4, 180 * 4, Image.INTERPOLATE_BILINEAR)
	print("  saved ", output_dir + "deck_closeup.png", " error ", closeup.save_png(output_dir + "deck_closeup.png"))

	var outside_deck := 0
	for yaw: int in 6:
		for pitch: int in 4:
			rotation.set_orientation(Quaternion.from_euler(Vector3(deg_to_rad(15.0 + 30.0 * pitch), deg_to_rad(60.0 * yaw), 0.0)))
			for _i: int in 4:
				await get_tree().process_frame
			outside_deck += _pixels_outside(window.get_texture().get_image(), mouse_region.get_polygon())
	_check(outside_deck == 0, "rod, line and full deck, 24 orientations: no visible pixel outside the passthrough polygon (%d found)" % outside_deck)

	main.queue_free()
	await get_tree().process_frame
	print("\nRESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


## Crops the window around an ocean-local point and magnifies it.
func _crop(window: Window, camera: Camera3D, ocean: OceanRoot, ocean_point: Vector3) -> Image:
	var frame := window.get_texture().get_image()
	var center := camera.unproject_position(ocean.global_transform * ocean_point)
	var origin := Vector2i(clampi(int(center.x) - CROP / 2, 0, frame.get_width() - CROP), clampi(int(center.y) - CROP / 2, 0, frame.get_height() - CROP))
	var crop := frame.get_region(Rect2i(origin, Vector2i(CROP, CROP)))
	crop.resize(CROP * ZOOM, CROP * ZOOM, Image.INTERPOLATE_BILINEAR)
	return crop


func _pixels_outside(frame: Image, polygon: PackedVector2Array) -> int:
	var outside := 0
	for y: int in range(0, frame.get_height(), 3):
		for x: int in range(0, frame.get_width(), 3):
			if frame.get_pixel(x, y).a > 0.05 and not Geometry2D.is_point_in_polygon(Vector2(x, y), polygon):
				outside += 1
	return outside
