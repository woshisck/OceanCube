extends "res://tests/isolated_scene.gd"
## Real-window checks for the seabed (NOT headless; opens a window ~30 s).
##
##   godot --path . res://tests/world/inspect_seabed.tscn -- --out=C:/some/dir
##
## Renders the reef from several views (anchored, sailing, other places in the world) and checks that
## the picture changes while the boat sails and stands still while it is anchored.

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

	SettingsManager.set_value("game", "travel", {})
	SettingsManager.set_value("debug", "overlay_visible", false)

	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	# The pixel difference threshold assumes daylight, independent of the local clock.
	(main.get_node("DaylightSystem") as DaylightSystem).set_hour_override(12.0)
	for _i: int in 20:
		await get_tree().process_frame

	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var seabed: Seabed = ocean.get_node("Seabed")
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	var window := get_tree().root as Window
	print("--- renderer: %s / %s ---" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name()])

	var views: Array[Dictionary] = [
		{"name": "default", "q": Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0))},
		{"name": "top", "q": Quaternion.from_euler(Vector3(deg_to_rad(90.0), 0.0, 0.0))},
		{"name": "side", "q": Quaternion.from_euler(Vector3(deg_to_rad(5.0), deg_to_rad(-20.0), 0.0))},
	]

	# Waves, caustics, fish and boat are frozen/hidden for the comparisons so only the sea floor can change.
	var frozen: Array[Node] = [ocean.get_wave_controller(), ocean.get_node("FishManager"), ocean.get_node("Boat")]
	for node: Node in frozen:
		node.set_process(false)
	(ocean.get_node("FishManager") as Node3D).visible = false
	(ocean.get_node("Boat") as Node3D).visible = false

	# Anchored: two frames a second apart must be identical (the sea floor stands still).
	rotation.set_orientation(views[1]["q"] as Quaternion)
	await _settle()
	var anchored_a := await _frame(window)
	anchored_a.save_png(output_dir + "seabed_top_a.png")
	await get_tree().create_timer(1.0).timeout
	var anchored_b := await _frame(window)
	_check(_difference(anchored_a, anchored_b) < 0.002, "at anchor the picture is steady (mean difference %.4f)" % _difference(anchored_a, anchored_b))

	# Sailing north-east: the floor must slide.
	travel.go_to(Vector2(40.0, -40.0))
	await get_tree().create_timer(6.0).timeout
	var sailing_a := await _frame(window)
	var position_a := travel.get_position()
	await get_tree().create_timer(2.0).timeout
	var sailing_b := await _frame(window)
	var position_b := travel.get_position()
	print("  info  boat speed %.3f units/s, moved %.2f in 2 s, seabed center (%.2f, %.2f)" % [travel.travel.speed, position_a.distance_to(position_b), seabed.get_center().x, seabed.get_center().y])
	_check(position_a.distance_to(position_b) > 0.1, "the boat moves through the world")
	_check(_difference(sailing_a, sailing_b) > 0.0005, "while sailing the picture changes (mean difference %.4f)" % _difference(sailing_a, sailing_b))
	sailing_b.save_png(output_dir + "seabed_top_sailing.png")

	# Anchor again.
	travel.stop()
	await get_tree().create_timer(5.0).timeout
	var stopped_a := await _frame(window)
	await get_tree().create_timer(1.0).timeout
	var stopped_b := await _frame(window)
	_check(not travel.travel.is_moving(), "the boat has stopped after the journey was cancelled")
	_check(_difference(stopped_a, stopped_b) < 0.002, "and the picture is steady again (%.4f)" % _difference(stopped_a, stopped_b))

	# Contact views of different places (fish and boat back for the pictures).
	(ocean.get_node("FishManager") as Node3D).visible = true
	(ocean.get_node("Boat") as Node3D).visible = true
	ocean.get_wave_controller().set_process(true)
	var places: Array[Vector2] = [Vector2.ZERO, Vector2(5.0, 3.0), Vector2(-7.0, 9.0), Vector2(11.0, -6.0), Vector2(8.0, 8.0)]
	var shots: Array[Image] = []
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var worst_outside := 0
	for view: Dictionary in views:
		rotation.set_orientation(view["q"] as Quaternion)
		for place: Vector2 in places:
			travel.travel.position = place
			await _settle()
			mouse_region.rebuild_polygon()
			await _settle()
			var shot := await _frame(window)
			var outside := _count_pixels_outside(shot, mouse_region.get_polygon())
			if outside > 0:
				print("  info  %d pixels outside the polygon: view %s at (%.0f, %.0f)" % [outside, view["name"], place.x, place.y])
				shot.save_png(output_dir + "seabed_outside_%s_%d_%d.png" % [view["name"], place.x, place.y])
			worst_outside = maxi(worst_outside, outside)
			shot.save_png(output_dir + "seabed_%s_%d.png" % [view["name"], shots.size()])
			shots.append(shot)
	_check(worst_outside == 0, "no visible pixel is outside the passthrough polygon in %d views (worst %d)" % [shots.size(), worst_outside])
	var tile_size := Vector2i(400, 400)
	var sheet := Image.create(tile_size.x * places.size(), tile_size.y * views.size(), false, Image.FORMAT_RGBA8)
	for i: int in shots.size():
		var tile := shots[i]
		tile.resize(tile_size.x, tile_size.y, Image.INTERPOLATE_BILINEAR)
		sheet.blit_rect(tile, Rect2i(Vector2i.ZERO, tile_size), Vector2i((i % places.size()) * tile_size.x, (i / places.size()) * tile_size.y))
	print("  saved contact sheet: %s (error %d)" % [output_dir + "seabed_views.png", sheet.save_png(output_dir + "seabed_views.png")])

	main.queue_free()
	await get_tree().process_frame
	print("\nRESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


func _settle() -> void:
	for _i: int in 6:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw


func _frame(window: Window) -> Image:
	await RenderingServer.frame_post_draw
	var image := window.get_texture().get_image()
	image.convert(Image.FORMAT_RGBA8)
	return image


## Mean absolute difference of the color channels of two same-size frames, 0..1 (sampled).
func _difference(a: Image, b: Image) -> float:
	var total := 0.0
	var count := 0
	for y: int in range(0, a.get_height(), 4):
		for x: int in range(0, a.get_width(), 4):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			if ca.a < 0.5 and cb.a < 0.5:
				continue
			total += (absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b)) / 3.0
			count += 1
	return total / maxf(float(count), 1.0)


## Visible pixels (alpha > 12) farther than [param tolerance] from the polygon. Windows clips them.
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
