extends "res://tests/isolated_scene.gd"
## Real-window check of the sea chart widget (NOT headless; opens windows for a few seconds).
##
##   godot --path . res://tests/world/inspect_chart.tscn -- --out=C:/some/dir
##
## The boat panel's small chart opens the big chart (a second native window) on a double click. The big chart
## sits beside the boat panel and the cube without overlapping either, a left click sends the boat to that
## point, a right click anchors it, closing the boat panel closes the chart, and the chart draws again after
## it was closed. Saves chart_*.png frames from the popups' own viewports (no screen capture).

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
	SettingsManager.set_value("game", "hold", {})

	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	for _i: int in 20:
		await get_tree().process_frame

	var boat_popup: AnchoredPopupWindow = main.get_node("Interface/BoatPopup")
	var boat_panel: BoatPanel = boat_popup.get_node("BoatPanel")
	var chart_popup: AnchoredPopupWindow = main.get_node("Interface/ChartPopup")
	var chart_panel: SeaChartPanel = chart_popup.get_node("SeaChartPanel")
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var window := get_tree().root
	var usable := DisplayServer.screen_get_usable_rect(DisplayServer.window_get_current_screen())
	var cube_top_left := window.position + Vector2i(mouse_region.get_silhouette_bounds().position)
	var cube := Rect2i(cube_top_left, Vector2i(mouse_region.get_silhouette_bounds().size))

	_check(not chart_popup.visible, "the chart starts closed")
	boat_panel.open_panel()
	for _i: int in 10:
		await get_tree().process_frame
	_check(not chart_popup.visible, "opening the boat panel does not open the chart")

	# The small chart: a double click on it asks for the big chart.
	var minimap := _find_chart(boat_panel)
	_check(minimap != null and not minimap.interactive, "the boat panel holds a small, non-interactive chart")
	var double_click := InputEventMouseButton.new()
	double_click.button_index = MOUSE_BUTTON_LEFT
	double_click.pressed = true
	double_click.double_click = true
	double_click.position = minimap.size * 0.5
	minimap._gui_input(double_click)
	for _i: int in 10:
		await get_tree().process_frame
	_check(chart_popup.visible and not chart_popup.is_embedded(), "a double click on the small chart opens the big chart as its own native window")

	var chart_rect := Rect2i(chart_popup.position, chart_popup.size)
	var boat_rect := Rect2i(boat_popup.position, boat_popup.size)
	print("  info  cube %s, boat panel %s, chart %s, usable %s" % [cube, boat_rect, chart_rect, usable])
	_check(not chart_rect.intersects(boat_rect), "the chart does not overlap the boat panel")
	_check(not chart_rect.intersects(cube), "the chart does not overlap the cube")
	_check(usable.encloses(chart_rect), "the chart is inside the usable screen area")
	_check(Vector2(chart_popup.size) == (chart_panel.get_combined_minimum_size() * chart_popup.content_scale_factor).ceil(), "the chart window is exactly as big as the panel needs (%s)" % chart_popup.size)
	for _i: int in 5:
		await get_tree().process_frame
	var fish: FishManager = main.get_node("World/DioramaPivot/OceanRoot/FishManager")
	var wildlife := fish.get_simulation()
	wildlife.visitor_index = 0
	wildlife.visitor_position = Vector3(0.5, 0.4, -0.8)
	wildlife.visitor_direction = Vector3.RIGHT
	for _frame: int in 3:
		await get_tree().process_frame
	_save(boat_popup, output_dir + "chart_visitor.png")
	_save(chart_popup, output_dir + "chart_default.png")
	var frame := chart_popup.get_texture().get_image()
	_check(frame.get_pixel(0, 0).a < 0.05 and frame.get_pixel(frame.get_width() / 2, frame.get_height() / 2).a > 0.9, "the chart window is transparent at the corner and opaque in the middle")

	# Choose a destination with a left click; the boat sails there.
	var chart := chart_panel.get_chart()
	var floor_depth := OceanBounds.SURFACE_HEIGHT - OceanBounds.FLOOR_HEIGHT
	_check(minimap.depth_at(Vector2.ZERO) < floor_depth, "the starting reef is within the cube")
	var rock := Vector2(-1.53, -1.06)
	_check(chart.depth_at(rock) == 0.0 and minimap.depth_at(rock) == 0.0, "exposed peaks have zero water depth on both charts")
	var basin := Vector2(8, 8)
	_check(chart.depth_at(basin) > floor_depth, "the chart measures depths below the cube")
	_check(is_equal_approx(chart.depth_at(basin), minimap.depth_at(basin)), "both charts agree on depth")
	_check(chart.interactive, "the big chart is interactive")
	var click_at := chart.size * 0.5 + Vector2(120.0, -90.0)
	var expected := chart.to_world(click_at)
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = click_at
	chart._gui_input(click)
	_check(travel.travel.has_destination and travel.travel.destination.is_equal_approx(expected), "a left click on the chart sends the boat there (%s)" % travel.travel.destination)
	_check(expected.x > travel.get_position().x and expected.y < travel.get_position().y, "...a click up and to the right is north-east of the boat")
	await get_tree().create_timer(4.0).timeout
	_check(travel.travel.is_moving(), "the boat is sailing after a few seconds (speed %.3f)" % travel.travel.speed)
	_save(chart_popup, output_dir + "chart_sailing.png")
	_save(boat_popup, output_dir + "chart_boat_panel_sailing.png")

	# Replace a moving boat's order with a click on the far side of the starting reef.
	var beyond := Vector2(-4.5, -3.1)
	click.position = chart.to_screen(beyond)
	chart._gui_input(click)
	_check(travel.travel.route.size() > 1 and travel.travel.destination.is_equal_approx(beyond), "chart click routes around the reef and keeps the far flag")
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	_save(chart_popup, output_dir + "chart_detour.png")
	_save(boat_popup, output_dir + "minimap_detour.png")

	# A right click anchors it.
	var right_click := InputEventMouseButton.new()
	right_click.button_index = MOUSE_BUTTON_RIGHT
	right_click.pressed = true
	right_click.position = click_at
	chart._gui_input(right_click)
	_check(not travel.travel.has_destination, "a right click on the chart drops the destination")
	await get_tree().create_timer(4.0).timeout
	_check(not travel.travel.is_moving(), "...and the boat comes to a stop")

	# Wheel zoom.
	var range_before := chart.view_range
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	chart._gui_input(wheel)
	_check(chart.view_range < range_before, "the mouse wheel zooms the chart in (%.1f -> %.1f)" % [range_before, chart.view_range])

	# Closing the boat panel closes the chart; both can be opened again and draw.
	boat_panel.close_panel()
	for _i: int in 3:
		await get_tree().process_frame
	_check(not chart_popup.visible and not boat_popup.visible, "closing the boat panel closes the chart too")
	boat_panel.open_panel()
	for _i: int in 5:
		await get_tree().process_frame
	chart_panel.open_panel()
	for _i: int in 8:
		await get_tree().process_frame
	_check(chart_popup.visible, "the chart opens again")
	var again := chart_popup.get_texture()
	_check(again != null and again.get_image() != null and again.get_image().get_pixel(again.get_width() / 2, again.get_height() / 2).a > 0.9, "...and it draws (the viewport is attached again)")
	_save(chart_popup, output_dir + "chart_reopened.png")

	# The chart follows its anchor: closing the chart alone leaves the boat panel open.
	chart_panel.close_panel()
	await get_tree().process_frame
	_check(boat_popup.visible and not chart_popup.visible, "closing the chart leaves the boat panel open")

	main.queue_free()
	await get_tree().process_frame
	print("\nRESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


func _find_chart(root: Node) -> SeaChart:
	if root is SeaChart:
		return root as SeaChart
	for child: Node in root.get_children():
		var found := _find_chart(child)
		if found != null:
			return found
	return null


func _save(popup: Window, path: String) -> void:
	var image := popup.get_texture().get_image()
	print("  saved %s (error %d), %s" % [path, image.save_png(path), image.get_size()])
