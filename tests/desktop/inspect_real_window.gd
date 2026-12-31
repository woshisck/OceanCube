extends "res://tests/isolated_scene.gd"
## Real-window inspection (NOT headless). Boots the main scene in a genuine
## native window, reports the flags the OS window actually has, and saves the
## rendered viewport (with alpha) to a PNG.
##
## Run from the project root:
##   godot --path . res://tests/desktop/inspect_real_window.tscn -- --out=C:/some/dir/frame.png
##
## It cannot see the desktop compositor, so it does not prove click-through on
## other applications; that remains a manual check (docs/TEST_PLAN.md).

const SETTLE_FRAMES := 20


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var output_path := "user://inspect_frame.png"
	var persist_mode := ""
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--out="):
			output_path = argument.trim_prefix("--out=")
		elif argument.begins_with("--persist="):
			persist_mode = argument.trim_prefix("--persist=")

	# Only the explicit two-process layout check needs a shared file.
	if persist_mode in ["write", "read"]:
		SettingsManager.settings_path = "user://inspect_window_layout.cfg"
		SettingsManager.reload()

	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	for _i: int in SETTLE_FRAMES:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw

	if persist_mode != "":
		await _check_persistence(main, persist_mode)
		get_tree().quit()
		return

	var window := get_tree().root as Window
	var id := window.get_window_id()
	var region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var performance: PerformanceController = main.get_node("PerformanceController")
	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")

	print("--- native window ---")
	print("display server    : %s" % DisplayServer.get_name())
	print("renderer          : %s / %s" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name()])
	print("size / position   : %s at %s" % [window.size, window.position])
	print("mode / visible    : %d / %s" % [window.mode, window.visible])
	print("borderless        : prop=%s native=%s" % [window.borderless, DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, id)])
	print("transparent       : prop=%s native=%s" % [window.transparent, DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_TRANSPARENT, id)])
	print("always on top     : prop=%s native=%s" % [window.always_on_top, DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP, id)])
	print("viewport bg alpha : %s" % window.transparent_bg)
	print("screen usable     : %s" % DisplayServer.screen_get_usable_rect(DisplayServer.window_get_current_screen(id)))
	print("passthrough poly  : %d points, %.0f px^2 (window %d px^2)" % [region.get_polygon().size(), region.get_polygon_area(), window.size.x * window.size.y])
	print("performance mode  : %s (max_fps %d, measured %d)" % [performance.get_mode_name(), Engine.max_fps, Engine.get_frames_per_second()])
	print("rotation          : %s" % rotation.get_orientation())

	var image := window.get_texture().get_image()
	var center := image.get_pixel(image.get_width() / 2, image.get_height() / 2)
	var corner := image.get_pixel(2, 2)
	print("--- rendered frame (%dx%d, format %d) ---" % [image.get_width(), image.get_height(), image.get_format()])
	print("corner pixel (2,2): %s  -> alpha %.2f (expect 0.00)" % [corner, corner.a])
	print("center pixel      : %s  -> alpha %.2f (expect 1.00)" % [center, center.a])
	var transparent_pixels := 0
	var opaque_pixels := 0
	for y: int in image.get_height():
		for x: int in image.get_width():
			var alpha := image.get_pixel(x, y).a
			if alpha < 0.01:
				transparent_pixels += 1
			elif alpha > 0.99:
				opaque_pixels += 1
	var total := image.get_width() * image.get_height()
	print("alpha coverage    : %.1f%% transparent, %.1f%% opaque, %.1f%% partial" % [
		100.0 * transparent_pixels / total,
		100.0 * opaque_pixels / total,
		100.0 * (total - transparent_pixels - opaque_pixels) / total,
	])
	var error := image.save_png(output_path)
	print("saved frame to %s (error %d)" % [output_path, error])

	await _check_adaptive_fps(performance)
	await _check_synthetic_input(main, rotation, region)

	get_tree().quit()


## Frames per second actually achieved over [param seconds].
func _measure_fps(seconds: float, report_activity: bool) -> float:
	var frames := 0
	var start := Time.get_ticks_msec()
	while float(Time.get_ticks_msec() - start) < seconds * 1000.0:
		if report_activity:
			EventBus.activity_reported.emit()
		await get_tree().process_frame
		frames += 1
	return float(frames) / (float(Time.get_ticks_msec() - start) / 1000.0)


func _check_adaptive_fps(performance: PerformanceController) -> void:
	print("--- adaptive frame rate (measured in the real window) ---")
	performance.interactive_timeout_sec = 0.2
	await get_tree().create_timer(0.5).timeout
	print("ambient     : mode %s, %.1f fps (cap %d)" % [performance.get_mode_name(), await _measure_fps(3.0, false), Engine.max_fps])
	var interactive_fps := await _measure_fps(3.0, true)
	print("interactive : mode %s, %.1f fps (cap %d)" % [performance.get_mode_name(), interactive_fps, Engine.max_fps])
	await get_tree().create_timer(0.5).timeout
	print("after idle  : mode %s (cap %d)" % [performance.get_mode_name(), Engine.max_fps])
	performance.set_low_power(true)
	await get_tree().create_timer(0.5).timeout
	print("low power   : mode %s, %.1f fps (cap %d)" % [performance.get_mode_name(), await _measure_fps(3.0, false), Engine.max_fps])
	performance.set_low_power(false)
	performance.interactive_timeout_sec = 5.0


func _mouse_button(index: MouseButton, pressed: bool, position: Vector2) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = index
	event.pressed = pressed
	event.position = position
	event.global_position = position
	return event


func _mouse_motion(position: Vector2, relative: Vector2, buttons: int) -> InputEventMouseMotion:
	var event := InputEventMouseMotion.new()
	event.position = position
	event.global_position = position
	event.relative = relative
	event.button_mask = buttons
	return event


## Pushes events through the real viewport input path (GUI first, then
## _unhandled_input), so a Control swallowing clicks would show up here.
func _check_synthetic_input(main: Node, rotation: RotationController, region: MouseRegionController) -> void:
	print("--- synthetic input through the real viewport ---")
	var interaction: InteractionController = main.get_node("InteractionSystem/InteractionController")
	var menu: ContextMenu = main.get_node("Interface/ContextMenu")
	var overlay: DebugOverlay = main.get_node("Interface/DebugOverlay")
	print("debug overlay visible while testing: %s (it must not eat input)" % overlay.is_overlay_visible())
	rotation.reset_rotation(false)
	await get_tree().process_frame

	var start_orientation := rotation.get_orientation()
	var start_polygon := region.get_polygon()
	Input.parse_input_event(_mouse_button(MOUSE_BUTTON_LEFT, true, Vector2(300, 300)))
	await get_tree().process_frame
	print("left press        : state %s" % interaction.get_state_name())
	for step: int in 12:
		var position := Vector2(300 + step * 10, 300)
		Input.parse_input_event(_mouse_motion(position, Vector2(10, 0), MOUSE_BUTTON_MASK_LEFT))
		await get_tree().process_frame
	print("dragging          : state %s" % interaction.get_state_name())
	Input.parse_input_event(_mouse_button(MOUSE_BUTTON_LEFT, false, Vector2(410, 300)))
	await get_tree().process_frame
	print("released          : state %s, inertia active %s" % [interaction.get_state_name(), rotation.is_active()])
	print("orientation moved : %s" % (not rotation.get_orientation().is_equal_approx(start_orientation)))
	print("polygon changed   : %s" % (region.get_polygon() != start_polygon))

	for sample: int in 8:
		await get_tree().create_timer(0.5).timeout
		print("  t+%.1fs velocity %s dragging=%s resetting=%s state=%s mode=%s" % [
			(sample + 1) * 0.5, rotation._angular_velocity, rotation._dragging, rotation._resetting,
			interaction.get_state_name(), (main.get_node("PerformanceController") as PerformanceController).get_mode_name(),
		])
	print("after 4 s         : inertia active %s" % rotation.is_active())

	var double_press := _mouse_button(MOUSE_BUTTON_LEFT, true, Vector2(300, 300))
	double_press.double_click = true
	Input.parse_input_event(double_press)
	Input.parse_input_event(_mouse_button(MOUSE_BUTTON_LEFT, false, Vector2(300, 300)))
	await get_tree().create_timer(0.8).timeout
	var boat_panel: BoatPanel = main.get_node("Interface/BoatPopup/BoatPanel")
	print("double click      : boat panel open %s (expect true; rotation is no longer reset)" % boat_panel.is_open())
	boat_panel.close_panel()

	var area_before := region.get_polygon_area()
	Input.parse_input_event(_mouse_button(MOUSE_BUTTON_RIGHT, true, Vector2(300, 300)))
	Input.parse_input_event(_mouse_button(MOUSE_BUTTON_RIGHT, false, Vector2(300, 300)))
	await get_tree().process_frame
	await get_tree().process_frame
	var window_area := float((get_tree().root as Window).size.x * (get_tree().root as Window).size.y)
	print("right click       : state %s, menu visible %s, menu rect %s" % [interaction.get_state_name(), menu.visible, Rect2i(menu.position, menu.size)])
	print("menu polygon      : %d pts, covers %.0f%% of the window (expect 4 pts, 100%%)" % [region.get_polygon().size(), 100.0 * region.get_polygon_area() / window_area])
	menu.hide()
	await get_tree().process_frame
	await get_tree().process_frame
	print("menu closed       : state %s, polygon restored %s" % [interaction.get_state_name(), is_equal_approx(region.get_polygon_area(), area_before)])


## --persist=write changes layout/view state and quits; --persist=read (a fresh
## process) prints what was restored. Compare the two outputs by eye or script.
func _check_persistence(main: Node, mode: String) -> void:
	var window_controller: DesktopWindowController = main.get_node("DesktopSystem/DesktopWindowController")
	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var window := get_tree().root as Window
	if mode == "write":
		window_controller.set_window_size(420)
		window_controller.set_window_position(Vector2i(500, 300))
		window_controller.validate_position()
		window_controller.commit_state()
		window_controller.set_always_on_top(false)
		rotation.set_orientation(Quaternion(Vector3(0.3, 0.8, 0.5).normalized(), 1.1))
		rotation._commit()
		CameraZoom.set_size(camera, 6.0)
		SettingsManager.set_value("view", "zoom", CameraZoom.get_size(camera))
		for _i: int in 5:
			await get_tree().process_frame
	print("persist[%s] size=%s position=%s topmost=%s zoom=%.2f rotation=%s" % [
		mode, window.size, window.position, window.always_on_top, CameraZoom.get_size(camera), rotation.get_orientation(),
	])
