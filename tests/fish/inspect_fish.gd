extends "res://tests/isolated_scene.gd"
## Real-window checks for Phase 5 (NOT headless; opens a window ~40 s).
##
##   godot --path . res://tests/fish/inspect_fish.tscn -- --out=C:/some/dir
##
## 1. The MultiMesh really receives the simulation's transforms and custom data.
## 2. Contact sheet: whole-scene views plus close-ups of one fish per species (and a selected one).
## 3. The selection highlight changes the pixels of the selected fish.
## 4. Every visible pixel is inside the mouse-passthrough polygon (fish must not break it).

const TILE := 400
const COLUMNS := 4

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

	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	(main.get_node("DaylightSystem") as DaylightSystem).set_hour_override(12.0)
	for _i: int in 20:
		await get_tree().process_frame

	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var pivot: Node3D = main.get_node("World/DioramaPivot")
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var fish: FishManager = ocean.get_node("FishManager")
	var window := get_tree().root as Window
	var simulation := fish.get_simulation()

	print("--- renderer: %s / %s ---" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name()])

	# 1. Upload check (one frame after a manual step so nothing moves in between).
	fish.set_process(false)
	fish.advance(0.016)
	var upload_ok := true
	var data_ok := true
	for species_index: int in fish.species.size():
		var multimesh := (fish.get_child(species_index) as MultiMeshInstance3D).multimesh
		var range_info := simulation.get_species_range(species_index)
		for k: int in range_info.y:
			var i := range_info.x + k
			upload_ok = upload_ok and multimesh.get_instance_transform(k).origin.is_equal_approx(simulation.positions[i])
			var data := multimesh.get_instance_custom_data(k)
			data_ok = data_ok and is_equal_approx(data.r, simulation.phases[i]) and is_equal_approx(data.g, simulation.variation[i]) and data.a == 0.0
	_check(upload_ok, "every instance transform equals the simulated ocean-local position")
	_check(data_ok, "swim phase, variation and the selection flag are uploaded per instance")
	fish.set_process(true)

	var default_q := Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0))
	var side_q := Quaternion.from_euler(Vector3(0.0, deg_to_rad(-30.0), 0.0))
	var sheet := Image.create_empty(TILE * COLUMNS, TILE * 2, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.45, 0.45, 0.5, 1.0))
	var index := 0

	# 2a. Whole-scene views.
	var views: Array[Dictionary] = [
		{"name": "default", "q": default_q, "full": "fish_default.png"},
		{"name": "top-down", "q": Quaternion.from_euler(Vector3(deg_to_rad(90.0), 0.0, 0.0))},
		{"name": "side-on", "q": side_q, "zoom": 4.6, "full": "fish_side.png"},
		{"name": "side-on +2 s", "q": side_q, "zoom": 4.6, "wait": 2.0},
	]
	for view: Dictionary in views:
		rotation.set_orientation(view["q"])
		CameraZoom.set_size(camera, view.get("zoom", 7.5))
		await get_tree().create_timer(view.get("wait", 0.4)).timeout
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		if view.has("full"):
			frame.save_png(output_dir + str(view["full"]))
		frame.resize(TILE, TILE, Image.INTERPOLATE_LANCZOS)
		sheet.blend_rect(frame, Rect2i(0, 0, TILE, TILE), Vector2i((index % COLUMNS) * TILE, (index / COLUMNS) * TILE))
		index += 1

	# 2b. Close-ups: freeze the world, put one fish at the screen center.
	fish.set_process(false)
	ocean.get_wave_controller().set_process(false)
	rotation.set_orientation(side_q)
	var close_ups: Array[Dictionary] = [
		{"species": 0, "size": 0.5, "label": "tropical"},
		{"species": 1, "size": 0.9, "label": "reef"},
		{"species": 2, "size": 0.6, "label": "striped"},
		{"species": 1, "size": 0.9, "label": "reef selected", "select": true},
	]
	var plain_center_sum := 0.0
	for close_up: Dictionary in close_ups:
		var species_index: int = close_up["species"]
		var fish_index := simulation.get_species_range(species_index).x
		pivot.position = -(pivot.basis * simulation.positions[fish_index])
		CameraZoom.set_size(camera, close_up["size"])
		if close_up.get("select", false):
			var screen := camera.unproject_position(ocean.global_transform * simulation.positions[fish_index])
			_check(fish.select_at(screen, camera) and fish.get_selected_index() == fish_index, "clicking the centered fish selects it")
		fish.advance(0.0)
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		var center_sum := _region_brightness(frame, Rect2i(240, 240, 120, 120))
		if close_up["label"] == "reef":
			plain_center_sum = center_sum
		elif close_up.get("select", false):
			print("  info  reef fish brightness around the center: %.1f plain, %.1f selected" % [plain_center_sum, center_sum])
			_check(center_sum > plain_center_sum * 1.03, "the selection highlight visibly brightens the fish")
		frame.save_png(output_dir + "fish_closeup_%s.png" % str(close_up["label"]).replace(" ", "_"))
		frame.resize(TILE, TILE, Image.INTERPOLATE_LANCZOS)
		sheet.blend_rect(frame, Rect2i(0, 0, TILE, TILE), Vector2i((index % COLUMNS) * TILE, (index / COLUMNS) * TILE))
		index += 1
	fish.clear_selection()
	# Capture the new catchable species in profile for inspection.
	for k: int in range(3, fish.species.size()):
		var kind := fish.species[k]
		var first := simulation.get_species_range(k).x
		var old_position := simulation.positions[first]
		var old_orientation := simulation.orientations[first]
		simulation.positions[first] = Vector3(0, 0.6, 0)
		simulation.orientations[first] = Quaternion(Basis.looking_at(Vector3.RIGHT, Vector3.UP))
		pivot.position = -(pivot.basis * simulation.positions[first])
		CameraZoom.set_size(camera, kind.body_length * 1.65)
		fish.advance(0.0)
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		window.get_texture().get_image().save_png(output_dir + "species_" + kind.display_name + ".png")
		simulation.positions[first] = old_position
		simulation.orientations[first] = old_orientation
	# Isolate each visitor at full scale to check geometry, colors and pose.
	for k: int in fish.visitors.size():
		var kind := fish.visitors[k]
		simulation.visitor_index = k
		simulation.visitor_position = Vector3(0, 0.6, 0)
		simulation.visitor_direction = Vector3.RIGHT
		pivot.position = -(pivot.basis * simulation.visitor_position)
		CameraZoom.set_size(camera, kind.body_length * 1.65)
		fish.advance(0.0)
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var batch := (fish.get_child(fish.species.size() + k) as MultiMeshInstance3D).multimesh
		_check(batch.visible_instance_count == 1 and batch.get_instance_transform(0).origin.is_equal_approx(simulation.visitor_position), kind.display_name + " uploaded at its chart position")
		window.get_texture().get_image().save_png(output_dir + "visitor_" + kind.display_name + ".png")
	simulation.visitor_index = -1
	pivot.position = Vector3.ZERO
	CameraZoom.set_size(camera, 7.5)
	fish.set_process(true)
	ocean.get_wave_controller().set_process(true)
	print("  saved contact sheet: %s (error %d)" % [output_dir + "fish_views.png", sheet.save_png(output_dir + "fish_views.png")])

	# 4. Polygon coverage.
	print("--- every visible pixel inside the passthrough polygon ---")
	var generator := RandomNumberGenerator.new()
	generator.seed = 4242
	var worst_outside := 0
	for _i: int in 20:
		rotation.set_orientation(Quaternion.from_euler(Vector3(
			generator.randf_range(-PI, PI), generator.randf_range(-PI, PI), generator.randf_range(-PI, PI))))
		await get_tree().process_frame
		mouse_region.rebuild_polygon()
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		worst_outside = maxi(worst_outside, _count_pixels_outside(frame, mouse_region.get_polygon()))
	_check(worst_outside == 0, "no visible pixel is outside the passthrough polygon in 20 random orientations (worst %d)" % worst_outside)

	print("  info  steady state: %d draw calls, %d primitives" % [
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
	])
	main.queue_free()
	print("RESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


func _region_brightness(image: Image, region: Rect2i) -> float:
	var total := 0.0
	for y: int in range(region.position.y, region.end.y):
		for x: int in range(region.position.x, region.end.x):
			var pixel := image.get_pixel(x, y)
			total += pixel.r + pixel.g + pixel.b
	return total


func _count_pixels_outside(image: Image, polygon: PackedVector2Array, tolerance: float = 1.5) -> int:
	var width := image.get_width()
	var data := image.get_data()
	var count := 0
	for y: int in image.get_height():
		for x: int in width:
			if data[(y * width + x) * 4 + 3] <= 12:
				continue
			var point := Vector2(x + 0.5, y + 0.5)
			if Geometry2D.is_point_in_polygon(point, polygon) \
					or Geometry2D.is_point_in_polygon(point + Vector2(0.13, 0.29), polygon) \
					or Geometry2D.is_point_in_polygon(point + Vector2(-0.21, -0.17), polygon):
				continue
			var nearest := 1.0e9
			for i: int in polygon.size():
				var closest := Geometry2D.get_closest_point_to_segment(point, polygon[i], polygon[(i + 1) % polygon.size()])
				nearest = minf(nearest, closest.distance_to(point))
			if nearest > tolerance:
				count += 1
	return count
