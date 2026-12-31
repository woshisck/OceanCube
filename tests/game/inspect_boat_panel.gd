extends "res://tests/isolated_scene.gd"
## Real-window check of the boat panel (NOT headless; opens a window for a few seconds).
##
##   godot --path . res://tests/game/inspect_boat_panel.tscn -- --out=C:/some/dir
##
## The boat panel is its own native desktop window beside the cube window. Checks that it opens to
## the left of the cube silhouette without overlapping it, follows the cube when the cube window is
## moved or resized, flips to the right at the left screen edge, stays inside the usable screen area,
## is transparent outside its rounded corners and closes again. Saves boat_panel_<case>.png frames
## from the popup's own viewport (no screen capture).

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
	for _i: int in 20:
		await get_tree().process_frame

	var popup: AnchoredPopupWindow = main.get_node("Interface/BoatPopup")
	var panel: BoatPanel = popup.get_node("BoatPanel")
	var fishing: FishingSystem = main.get_node("GameSystem/FishingSystem")
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var window := get_tree().root
	var hold := fishing.get_hold()
	for i: int in 94: # a well filled hold so the bars, the weight and the rarest catch show something
		hold.add(i % 3 if i < 80 else 0)
	fishing.fish_caught.emit(1)

	_check(not popup.visible, "the popup starts hidden")
	panel.open_panel()
	for _i: int in 10:
		await get_tree().process_frame
	_check(popup.visible, "the popup window is open")
	print("  info  cube window %s at %s, popup %s at %s, native %s" % [window.size, window.position, popup.size, popup.position, not popup.is_embedded()])
	_check(not popup.is_embedded(), "the popup is a native window, not embedded in the cube window")

	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--hold="): # keep the windows open, e.g. to inspect them with Win32 tools
			await get_tree().create_timer(float(argument.trim_prefix("--hold="))).timeout
	_check(Vector2(popup.size) == (panel.get_combined_minimum_size() * popup.content_scale_factor).ceil(), "the popup window is exactly as big as the panel needs (%s)" % popup.size)
	var usable := DisplayServer.screen_get_usable_rect(DisplayServer.window_get_current_screen())
	_check_beside_cube(popup, window, mouse_region, usable, "default placement")
	_save(popup, output_dir + "boat_panel_default.png")

	# Transparent outside the rounded panel, opaque inside.
	var frame := popup.get_texture().get_image()
	_check(frame.get_pixel(0, 0).a < 0.05, "the popup's corner pixel is transparent (alpha %.2f)" % frame.get_pixel(0, 0).a)
	_check(frame.get_pixel(frame.get_width() / 2, frame.get_height() / 2).a > 0.9, "...and its center is opaque")

	# The window bar moves the widget; it keeps following the cube with the dragged offset.
	var auto_position := popup.position
	var start_pointer := Vector2i(2000, 1000)
	popup.begin_drag(start_pointer)
	popup.update_drag(start_pointer + Vector2i(-60, 40))
	popup.end_drag()
	_check(popup.position == auto_position + Vector2i(-60, 40), "dragging the bar by (-60, 40) moves the widget by the same amount (%s -> %s)" % [auto_position, popup.position])
	var saved_position: Variant = SettingsManager.get_value("boat_panel", "position", null)
	_check(saved_position is Vector2i and (saved_position as Vector2i) == popup.position, "...and the screen position is saved in the settings")
	var dragged_position := popup.position
	window.position += Vector2i(25, 0)
	for _i: int in 3:
		await get_tree().process_frame
	_check(popup.position == dragged_position, "after the cube moved 25 px the widget stayed where it was (independent of the cube)")
	window.position -= Vector2i(25, 0)
	for _i: int in 3:
		await get_tree().process_frame
	popup.begin_drag(start_pointer)
	popup.update_drag(start_pointer + Vector2i(-100000, -100000))
	popup.end_drag()
	_check(usable.encloses(Rect2i(popup.position, popup.size)), "dragging far past the screen edge keeps the widget on the screen (%s)" % popup.position)
	popup.reset_layout()
	_check(popup.position == auto_position and not popup.has_user_position, "double click on the bar (reset) puts the widget back beside the cube")
	_check(not SettingsManager.has_value("boat_panel", "position"), "...and forgets the saved position")

	# The corner grip resizes (scale only): dragging away from the cube grows it, the top edge stays.
	var scale_before := popup.ui_scale
	var top_before := popup.position.y
	var right_before := popup.position.x + popup.size.x
	popup.begin_resize(start_pointer)
	popup.update_drag(start_pointer + Vector2i(-120, 0))
	_check(popup.ui_scale > scale_before and popup.size.x > 833, "dragging the grip away from the cube makes the widget bigger (scale %.2f -> %.2f, %s)" % [scale_before, popup.ui_scale, popup.size])
	_check(popup.position.y == mini(top_before, usable.end.y - popup.size.y) and popup.position.x + popup.size.x == right_before, "...the top edge (unless the screen bottom pushes it up) and the edge next to the cube stay put (top %d -> %d, right %d -> %d)" % [top_before, popup.position.y, right_before, popup.position.x + popup.size.x])
	_check(Vector2(popup.size) == (panel.get_combined_minimum_size() * popup.content_scale_factor).ceil(), "...and the window is exactly the scaled layout")
	popup.update_drag(start_pointer + Vector2i(-100000, 0))
	_check(popup.ui_scale <= popup.max_scale and usable.encloses(Rect2i(popup.position, popup.size)), "the scale never passes its maximum or the monitor (%.2f)" % popup.ui_scale)
	popup.update_drag(start_pointer + Vector2i(100000, 0))
	_check(is_equal_approx(popup.ui_scale, popup.min_scale), "and never goes below the minimum (%.2f)" % popup.ui_scale)
	popup.update_drag(start_pointer + Vector2i(-60, 0))
	popup.end_drag()
	_check(is_equal_approx(float(SettingsManager.get_value("boat_panel", "scale", 0.0)), popup.ui_scale), "the scale is saved in the settings")
	await get_tree().process_frame
	_save(popup, output_dir + "boat_panel_resized.png")
	popup.reset_layout()
	await get_tree().process_frame
	_check(is_equal_approx(popup.ui_scale, scale_before), "reset also restores the default scale")

	# The cube window moves (middle-drag) and resizes (wheel): the widget is independent and stays put.
	var start := window.position
	var placed_at := popup.position
	window.position = start + Vector2i(-40, -30)
	for _i: int in 4:
		await get_tree().process_frame
	_check(popup.position == placed_at, "after moving the cube window the widget stays where it is")
	window.size = Vector2i(400, 400)
	for _i: int in 6:
		await get_tree().process_frame
	_check(popup.position == placed_at, "after resizing the cube window the widget still stays where it is")
	popup.reset_layout()
	_check_beside_cube(popup, window, mouse_region, usable, "after a reset with the moved and resized cube")

	# At the left edge of the screen there is no room on the left: the reset placement flips to the right.
	window.position = Vector2i(usable.position.x, usable.position.y + 100)
	for _i: int in 4:
		await get_tree().process_frame
	popup.reset_layout()
	var cube := _screen_bounds(window, mouse_region)
	_check_beside_cube(popup, window, mouse_region, usable, "at the left screen edge")
	_check(popup.position.x >= cube.end.x, "...the popup flipped to the right of the cube (%d >= %d)" % [popup.position.x, cube.end.x])
	_save(popup, output_dir + "boat_panel_flipped.png")

	# Minimizing the cube window hides the popup (it is not an OS-owned window); restoring shows it again.
	window.mode = Window.MODE_MINIMIZED
	for _i: int in 6:
		await get_tree().process_frame
	_check(panel.is_open() and not popup.visible, "while the cube window is minimized the popup is hidden but still 'open'")
	window.mode = Window.MODE_WINDOWED
	for _i: int in 10:
		await get_tree().process_frame
	_check(popup.visible, "restoring the cube window shows the popup again")

	popup.begin_drag(Vector2i(2000, 1000))
	popup.update_drag(Vector2i(1970, 1020))
	popup.end_drag()
	var left_here := popup.position
	panel.close_panel()
	for _i: int in 3:
		await get_tree().process_frame
	_check(not popup.visible and not panel.is_open(), "closing hides the popup window")
	panel.toggle()
	for _i: int in 6:
		await get_tree().process_frame
	_check(popup.position == left_here, "reopening puts the widget back where the user left it (%s)" % popup.position)
	_check(popup.visible and panel.is_open(), "toggle opens it again")
	var again := popup.get_texture().get_image() # was null after a second open: nothing was drawn
	_check(again != null and again.get_pixel(again.get_width() / 2, again.get_height() / 2).a > 0.9, "...and it is drawn again (regression: the reopened window used to stay empty)")
	_save(popup, output_dir + "boat_panel_reopened.png")
	panel.toggle()
	_check(not popup.visible, "...and closes it")

	main.queue_free()
	await get_tree().process_frame
	print("\nRESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


func _screen_bounds(window: Window, mouse_region: MouseRegionController) -> Rect2i:
	var bounds := mouse_region.get_silhouette_bounds()
	return Rect2i(window.position + Vector2i(bounds.position.floor()), Vector2i(bounds.size.ceil()))


func _check_beside_cube(popup: Window, window: Window, mouse_region: MouseRegionController, usable: Rect2i, label: String) -> void:
	var cube := _screen_bounds(window, mouse_region)
	var rect := Rect2i(popup.position, popup.size)
	_check(not rect.intersects(cube), "%s: the popup does not overlap the cube (popup %s, cube %s)" % [label, rect, cube])
	_check(usable.encloses(rect), "%s: the popup is inside the usable screen area (%s in %s)" % [label, rect, usable])
	var gap := cube.position.x - rect.end.x if rect.end.x <= cube.position.x else rect.position.x - cube.end.x
	_check(gap >= 0 and gap <= 40, "%s: the popup is next to the cube, gap %d px" % [label, gap])


func _save(popup: Window, path: String) -> void:
	var image := popup.get_texture().get_image()
	print("  saved %s (error %d), %s" % [path, image.save_png(path), image.get_size()])
