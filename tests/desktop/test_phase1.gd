extends "res://tests/isolated_scene.gd"
## Headless logic tests for Phase 0/1.
##
## Run from the project root:
##   godot --headless --path . res://tests/desktop/test_phase1.tscn
##
## Exit code 0 = all checks passed. These cover logic only. The headless display
## server has no real window, so transparency, native passthrough, dragging and
## topmost behavior must be verified manually (see docs/TEST_PLAN.md).

var _checks: int = 0
var _failures: int = 0
var _main: Node

var _window_controller: DesktopWindowController
var _mouse_region: MouseRegionController
var _window_drag: WindowDragController
var _interaction: InteractionController
var _rotation: RotationController
var _performance: PerformanceController
var _pivot: Node3D
var _camera: Camera3D


func _ready() -> void:
	# Deferred: the root is still busy setting up its children during _ready().
	_run.call_deferred()


func _run() -> void:
	_check(preload("res://tests/architecture/check_boundaries.gd").new().check(), "production scripts and test scenes respect architecture boundaries")
	_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(_main)
	await get_tree().process_frame
	await get_tree().process_frame

	_collect_nodes()
	# Drive controllers manually with fixed time steps for deterministic results.
	_rotation.set_process(false)
	_mouse_region.set_process(false)
	_performance.set_process(false)

	_test_scene_boot()
	_test_rotation()
	_test_mouse_region()
	_test_interaction_state_machine()
	_test_performance_modes()
	_test_window_controller()
	_test_popup_placement()
	_test_settings_roundtrip()

	RenderingServer.render_loop_enabled = true
	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _collect_nodes() -> void:
	_window_controller = _main.get_node("DesktopSystem/DesktopWindowController")
	_mouse_region = _main.get_node("DesktopSystem/MouseRegionController")
	_window_drag = _main.get_node("DesktopSystem/WindowDragController")
	_interaction = _main.get_node("InteractionSystem/InteractionController")
	_rotation = _main.get_node("InteractionSystem/RotationController")
	_performance = _main.get_node("PerformanceController")
	_pivot = _main.get_node("World/DioramaPivot")
	_camera = _main.get_node("World/Camera3D")


func _is_headless() -> bool:
	return DisplayServer.get_name() == "headless"


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("  PASS  ", label)
	else:
		_failures += 1
		printerr("  FAIL  ", label)


func _front_direction() -> Vector3:
	## Where the cube's +Z (blue) face normal points in world space.
	return _pivot.global_transform.basis * Vector3.BACK


func _drag_angle(yaw: float, pitch: float) -> void:
	## Applies a one-frame drag worth [param yaw]/[param pitch] radians.
	var per_pixel := _rotation._get_angle_per_pixel()
	_rotation.begin_drag()
	_rotation.add_drag_motion(Vector2(yaw, pitch) / per_pixel)
	_rotation._process(1.0 / 60.0)
	_rotation.end_drag()
	_rotation.halt()


func _mouse_button(index: MouseButton, pressed: bool, position: Vector2 = Vector2(300, 300)) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = index
	event.pressed = pressed
	event.position = position
	return event


func _mouse_motion(position: Vector2, relative: Vector2) -> InputEventMouseMotion:
	var event := InputEventMouseMotion.new()
	event.position = position
	event.relative = relative
	return event


func _test_scene_boot() -> void:
	print("\n[scene boot]")
	var window := get_tree().root as Window
	print("  info  display server: %s, window visible=%s mode=%d" % [DisplayServer.get_name(), window.visible, window.mode])
	if _is_headless():
		print("  skip  borderless/transparent window flags are not reported by the headless display server")
	else:
		_check(window.borderless, "window is borderless")
		_check(window.transparent, "window transparency flag set")
	_check(window.transparent_bg, "viewport transparent_bg set")
	_check(_camera.projection == Camera3D.PROJECTION_PERSPECTIVE, "camera is perspective")
	_check(is_equal_approx(CameraZoom.get_size(_camera), 7.5), "camera size is 7.5 (default zoom)")
	_check(_main.get_node_or_null("World/WorldEnvironment") != null, "WorldEnvironment present")
	_check(
		(_main.get_node("World/WorldEnvironment") as WorldEnvironment).environment.background_mode == Environment.BG_CLEAR_COLOR,
		"environment uses clear color background (alpha 0)",
	)
	_check(
		ProjectSettings.get_setting("rendering/environment/defaults/default_clear_color") == Color(0, 0, 0, 0),
		"default clear color is fully transparent",
	)


func _test_rotation() -> void:
	print("\n[rotation]")
	_rotation.halt()
	_rotation.set_orientation(Quaternion.IDENTITY)
	_drag_angle(0.5, 0.0)
	_check(_front_direction().x > 0.3, "drag right turns the front face to the right")

	_rotation.set_orientation(Quaternion.IDENTITY)
	_drag_angle(0.0, 0.5)
	_check(_front_direction().y < -0.3, "drag down turns the front face down")

	_rotation.set_orientation(Quaternion.IDENTITY)
	var start := _rotation.get_orientation()
	for _i: int in 36:
		_drag_angle(TAU / 36.0, 0.0)
	var end := _rotation.get_orientation()
	_check(end.is_equal_approx(start) or end.is_equal_approx(-start), "full 360 degree yaw returns to start")

	_rotation.set_orientation(Quaternion.IDENTITY)
	for _i: int in 30:
		_drag_angle(0.0, (1.5 * PI) / 30.0)
	_check(_front_direction().y > 0.99, "pitch continues past 90 degrees (no clamp, no gimbal lock)")
	_check(is_equal_approx(_rotation.get_orientation().length(), 1.0), "orientation stays normalized")

	# Free rotation about both axes keeps the quaternion unit length.
	_rotation.set_orientation(Quaternion.IDENTITY)
	for i: int in 500:
		_drag_angle(0.03 * sin(i * 0.1), 0.03 * cos(i * 0.07))
	_check(is_equal_approx(_rotation.get_orientation().length(), 1.0), "500 mixed-axis steps stay normalized")

	# Inertia: a fast fling keeps turning, then settles by itself.
	_rotation.set_orientation(Quaternion.IDENTITY)
	var per_pixel := _rotation._get_angle_per_pixel()
	_rotation.begin_drag()
	for _i: int in 10:
		_rotation.add_drag_motion(Vector2(8.0 / per_pixel * 0.01, 0.0) * 10.0)
		_rotation._process(1.0 / 60.0)
	_rotation.end_drag()
	_check(_rotation.is_active(), "fling leaves inertia running after release")
	var before := _rotation.get_orientation()
	_rotation._process(1.0 / 60.0)
	_check(not _rotation.get_orientation().is_equal_approx(before), "orientation keeps changing during inertia")
	var settled := false
	for _i: int in 1200:
		_rotation._process(1.0 / 60.0)
		if not _rotation.is_active():
			settled = true
			break
	_check(settled, "inertia decays to rest")
	var saved: Variant = SettingsManager.get_value("view", "rotation", null)
	_check(saved is Quaternion and (saved as Quaternion).is_equal_approx(_rotation.get_orientation()), "settled rotation is persisted")

	# Holding still before release must not fling.
	_rotation.set_orientation(Quaternion.IDENTITY)
	_rotation.begin_drag()
	_rotation.add_drag_motion(Vector2(200.0, 0.0))
	_rotation._process(1.0 / 60.0)
	for _i: int in 30:
		_rotation._process(1.0 / 60.0)
	_rotation.end_drag()
	_check(not _rotation.is_active(), "pause before release cancels the fling")

	# Reset animates back to the default orientation along the shortest path.
	_rotation.set_orientation(Quaternion(Vector3.UP, 2.5))
	_rotation.reset_rotation(true)
	_check(_rotation.is_active(), "reset animation is active")
	for _i: int in 60:
		_rotation._process(1.0 / 60.0)
	var default_q := Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0))
	_check(_rotation.get_orientation().is_equal_approx(default_q), "reset lands exactly on default orientation")
	_check(not _rotation.is_active(), "reset animation finishes")


func _test_mouse_region() -> void:
	print("\n[mouse passthrough polygon]")
	_rotation.reset_rotation(false)
	_mouse_region.rebuild_polygon()
	var polygon := _mouse_region.get_polygon()
	var window_size := (get_tree().root as Window).get_visible_rect().size
	var window_area := window_size.x * window_size.y
	print("  info  viewport %s, polygon points %d, area %.0f px^2" % [window_size, polygon.size(), _mouse_region.get_polygon_area()])
	_check(polygon.size() >= 3, "polygon has at least 3 vertices")
	_check(_mouse_region.get_polygon_area() < window_area * 0.95, "polygon is smaller than the window (corners stay click-through)")
	_check(_mouse_region.get_polygon_area() > window_area * 0.3, "polygon covers a plausible cube silhouette")

	var all_inside := true
	# The cube plus wave margin must be fully covered. The extra boat headroom above it may legitimately
	# project beyond the window edge (perspective makes the near top corners bigger), where it is clipped anyway.
	var bounds := OceanBounds.get_aabb(OceanBounds.WAVE_MARGIN)
	for i: int in 8:
		var projected := _camera.unproject_position(_pivot.global_transform * bounds.get_endpoint(i))
		if not Geometry2D.is_point_in_polygon(projected, polygon):
			all_inside = false
	_check(all_inside, "all eight projected cube corners (with the wave margin) are inside the polygon")

	var corner_clear := not Geometry2D.is_point_in_polygon(Vector2(4, 4), polygon)
	_check(corner_clear, "window corner (4,4) is outside the polygon")
	_check(Geometry2D.is_point_in_polygon(window_size * 0.5, polygon), "window center is inside the polygon")

	var margin_area := _mouse_region.get_polygon_area()
	_mouse_region.interaction_margin = 0.0
	_mouse_region.rebuild_polygon()
	_check(_mouse_region.get_polygon_area() < margin_area - 100.0, "interaction margin enlarges the polygon")
	_mouse_region.interaction_margin = 14.0
	_mouse_region.rebuild_polygon()

	# Polygon follows rotation.
	var before := _mouse_region.get_polygon()
	_rotation.set_orientation(Quaternion.from_euler(Vector3(0.0, deg_to_rad(45.0), 0.0)))
	_mouse_region._process(0.0)
	_check(_mouse_region.get_polygon() != before, "polygon updates after rotation")
	var face_on_area := _mouse_region.get_polygon_area()
	_rotation.set_orientation(Quaternion.IDENTITY)
	_mouse_region._process(0.0)
	var identity_area := _mouse_region.get_polygon_area()
	_check(face_on_area > identity_area, "diagonal view has a larger silhouette than face-on view")

	# Silhouette stays within the window at every orientation in a sweep (zoom 7.5).
	var always_valid := true
	for yaw_step: int in 12:
		for pitch_step: int in 12:
			_rotation.set_orientation(Quaternion.from_euler(Vector3(pitch_step * 0.55, yaw_step * 0.55, 0.0)))
			_mouse_region.rebuild_polygon()
			if _mouse_region.get_polygon().size() < 3 or _mouse_region.get_polygon_area() <= 0.0:
				always_valid = false
	_check(always_valid, "144 orientations all produce a valid polygon")

	# Full-window override (context menu) and extra regions (debug overlay).
	_rotation.reset_rotation(false)
	_mouse_region.rebuild_polygon()
	var silhouette := _mouse_region.get_polygon()
	_mouse_region.request_full_window(&"test", true)
	_check(_mouse_region.get_polygon().size() == 4, "full-window request switches to the window rectangle")
	_check(is_equal_approx(_mouse_region.get_polygon_area(), window_area), "full-window polygon equals window area")
	_mouse_region.request_full_window(&"test", false)
	_check(_mouse_region.get_polygon() == silhouette, "releasing the request restores the silhouette")

	var overlay_rect := Rect2(Vector2(8, 8), Vector2(200, 160))
	_mouse_region.set_extra_region(&"test_overlay", overlay_rect)
	_mouse_region.rebuild_polygon()
	var covers_overlay := true
	for corner: Vector2 in [overlay_rect.position, overlay_rect.end, Vector2(overlay_rect.end.x, overlay_rect.position.y), Vector2(overlay_rect.position.x, overlay_rect.end.y)]:
		if not Geometry2D.is_point_in_polygon(corner, _mouse_region.get_polygon()) and not _mouse_region.get_polygon().has(corner):
			covers_overlay = false
	_check(covers_overlay, "extra region corners are covered by the polygon")
	_mouse_region.clear_extra_region(&"test_overlay")
	_mouse_region.rebuild_polygon()
	_check(_mouse_region.get_polygon() == silhouette, "removing the extra region restores the silhouette")

	# Zooming in changes the polygon (camera size is part of the change detection).
	CameraZoom.set_size(_camera, 5.0)
	_mouse_region._process(0.0)
	_check(_mouse_region.get_polygon_area() > _polygon_area_of(silhouette), "zooming in grows the polygon")
	CameraZoom.set_size(_camera, 7.5)
	_mouse_region._process(0.0)


func _polygon_area_of(polygon: PackedVector2Array) -> float:
	var area := 0.0
	for i: int in polygon.size():
		var a := polygon[i]
		var b := polygon[(i + 1) % polygon.size()]
		area += a.x * b.y - b.x * a.y
	return absf(area) * 0.5


func _test_interaction_state_machine() -> void:
	print("\n[interaction state machine]")
	_rotation.halt()
	_rotation.reset_rotation(false)
	var click_count := [0]
	_interaction.clicked.connect(func(_p: Vector2) -> void: click_count[0] += 1)

	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, true))
	_check(_interaction.state == InteractionController.State.PENDING_CLICK, "left press -> PENDING_CLICK")
	_interaction._unhandled_input(_mouse_motion(Vector2(302, 301), Vector2(2, 1)))
	_check(_interaction.state == InteractionController.State.PENDING_CLICK, "movement below 5 px stays a click candidate")
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, false, Vector2(302, 301)))
	_check(_interaction.state == InteractionController.State.IDLE and click_count[0] == 1, "small movement then release = click")

	var orientation_before := _rotation.get_orientation()
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, true))
	_interaction._unhandled_input(_mouse_motion(Vector2(330, 300), Vector2(30, 0)))
	_check(_interaction.state == InteractionController.State.ROTATING, "movement past threshold -> ROTATING")
	_interaction._unhandled_input(_mouse_motion(Vector2(350, 300), Vector2(20, 0)))
	_rotation._process(1.0 / 60.0)
	_check(not _rotation.get_orientation().is_equal_approx(orientation_before), "dragging rotates the cube")
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, false, Vector2(350, 300)))
	_check(_interaction.state == InteractionController.State.IDLE and click_count[0] == 1, "release after drag is not a click")
	_rotation.halt()

	# Double click opens the boat panel (signal only here); it no longer resets the rotation.
	var double_click_count := [0]
	_interaction.double_clicked.connect(func(_p: Vector2) -> void: double_click_count[0] += 1)
	var double_press := _mouse_button(MOUSE_BUTTON_LEFT, true)
	double_press.double_click = true
	var tilted := Quaternion(Vector3.UP, 1.0)
	_rotation.set_orientation(tilted)
	_interaction._unhandled_input(double_press)
	for _i: int in 60:
		_rotation._process(1.0 / 60.0)
	_check(double_click_count[0] == 1, "double click emits double_clicked once")
	_check(_rotation.get_orientation().is_equal_approx(tilted), "double click leaves the rotation alone")
	_check(_interaction.state == InteractionController.State.IDLE, "double click does not start a drag")

	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_MIDDLE, true))
	_check(_interaction.state == InteractionController.State.MOVING_WINDOW and _window_drag.is_dragging(), "middle press -> MOVING_WINDOW")
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, true))
	_check(_interaction.state == InteractionController.State.MOVING_WINDOW, "left press ignored while moving the window")
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_MIDDLE, false))
	_check(_interaction.state == InteractionController.State.IDLE and not _window_drag.is_dragging(), "middle release -> IDLE")

	var menu_requests := [0]
	_interaction.context_menu_requested.connect(func(_p: Vector2) -> void: menu_requests[0] += 1)
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_RIGHT, true))
	_check(_interaction.state == InteractionController.State.MENU_OPEN and menu_requests[0] == 1, "right press -> MENU_OPEN + menu request")
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, true))
	_check(_interaction.state == InteractionController.State.MENU_OPEN, "input ignored while the menu is open")
	_main.get_node("Interface/ContextMenu").hide()
	_interaction.notify_menu_closed()
	_check(_interaction.state == InteractionController.State.IDLE, "menu closed -> IDLE")
	_check(_mouse_region.get_polygon().size() >= 3, "polygon restored after menu close")

	var zoom_before := CameraZoom.get_size(_camera)
	var wheel := _mouse_button(MOUSE_BUTTON_WHEEL_UP, true)
	wheel.ctrl_pressed = true
	_interaction._unhandled_input(wheel)
	_check(CameraZoom.get_size(_camera) < zoom_before, "Ctrl+wheel up zooms in")
	for _i: int in 80:
		_interaction._unhandled_input(wheel)
	_check(is_equal_approx(CameraZoom.get_size(_camera), _interaction.zoom_min), "zoom clamps at the minimum")
	var wheel_down := _mouse_button(MOUSE_BUTTON_WHEEL_DOWN, true)
	wheel_down.ctrl_pressed = true
	for _i: int in 200:
		_interaction._unhandled_input(wheel_down)
	_check(is_equal_approx(CameraZoom.get_size(_camera), _interaction.zoom_max), "zoom clamps at the maximum")
	CameraZoom.set_size(_camera, 7.5)

	var f3 := InputEventKey.new()
	f3.keycode = KEY_F3
	f3.pressed = true
	var toggles := [0]
	_interaction.debug_toggle_requested.connect(func() -> void: toggles[0] += 1)
	_interaction._unhandled_input(f3)
	_check(toggles[0] == 1, "F3 requests the debug overlay")

	# Losing focus mid-drag must not leave the machine stuck.
	_interaction._unhandled_input(_mouse_button(MOUSE_BUTTON_LEFT, true))
	_interaction._unhandled_input(_mouse_motion(Vector2(340, 300), Vector2(40, 0)))
	_interaction.cancel_interaction()
	_check(_interaction.state == InteractionController.State.IDLE, "cancel_interaction returns to IDLE")
	_rotation.halt()


func _test_performance_modes() -> void:
	print("\n[adaptive frame rate]")
	# The headless root window reports visible=false, which would force HIDDEN.
	# Detach the window so the activity/idle/low-power logic is tested on its own.
	_performance.setup(null)
	_performance.interactive_timeout_sec = 5.0
	_performance.report_activity()
	_performance._process(0.0)
	_check(_performance.get_mode() == PerformanceController.PerformanceMode.INTERACTIVE and Engine.max_fps == 60, "activity -> INTERACTIVE, 60 FPS cap")

	_performance.interactive_timeout_sec = 0.0
	_performance._process(0.0)
	_check(_performance.get_mode() == PerformanceController.PerformanceMode.AMBIENT and Engine.max_fps == 30, "inactivity -> AMBIENT, 30 FPS cap")

	_performance.set_low_power(true)
	_performance._process(0.0)
	_check(_performance.get_mode() == PerformanceController.PerformanceMode.LOW_POWER and Engine.max_fps == 15, "low power -> LOW_POWER, 15 FPS cap")
	_performance.set_low_power(false)
	_performance._process(0.0)
	_check(_performance.get_mode() == PerformanceController.PerformanceMode.AMBIENT, "low power off -> AMBIENT")

	_performance.apply_mode(PerformanceController.PerformanceMode.HIDDEN)
	_check(Engine.max_fps == 5 and not RenderingServer.render_loop_enabled, "HIDDEN stops the render loop, 5 FPS heartbeat")
	_check(Engine.max_fps != 0, "max_fps is never 0 (which would mean unlimited)")
	_performance.apply_mode(PerformanceController.PerformanceMode.AMBIENT)
	_check(RenderingServer.render_loop_enabled, "leaving HIDDEN re-enables rendering")
	_performance.interactive_timeout_sec = 5.0


func _test_window_controller() -> void:
	print("\n[window controller]")
	var window := get_tree().root as Window
	var area := DisplayServer.screen_get_usable_rect(DisplayServer.get_primary_screen())
	print("  info  primary usable rect %s, window %s at %s" % [area, window.size, window.position])
	_window_controller.set_always_on_top(false)
	_window_controller.set_always_on_top(true)
	if _is_headless():
		print("  skip  Window.always_on_top is not reported by the headless display server")
	else:
		_check(window.always_on_top, "always-on-top can be enabled")
	_check(SettingsManager.get_value("window", "always_on_top", false) == true, "topmost state is persisted")

	_window_controller.request_resize_steps(3.0)
	_window_controller._process(0.0)
	var persisted_size: int = SettingsManager.get_value("window", "size", -1)
	_check(persisted_size == window.size.x and window.size.x == window.size.y, "wheel resize keeps the window square and persists the size")
	print("  info  size after +3 wheel steps: %d" % window.size.x)
	_window_controller.set_window_size(100)
	_check(window.size.x >= _window_controller.minimum_size, "size is clamped to the minimum")
	_window_controller.set_window_size(99999)
	_check(window.size.x <= _window_controller.maximum_size, "size is clamped to the maximum")
	_window_controller.set_window_size(600)

	if area.size.x > 0 and area.size.y > 0:
		window.position = Vector2i(-50000, -50000)
		_window_controller.validate_position()
		_check(area.encloses(Rect2i(window.position, window.size)) or window.size.x > area.size.x, "off-screen window is pulled back into the usable area")
	else:
		print("  skip  headless display reports an empty screen rect")


func _test_popup_placement() -> void:
	print("\n[popup placement beside the cube]")
	var usable := Rect2i(0, 0, 1920, 1040) # a 1080p monitor without the taskbar
	var popup_size := Vector2i(230, 260)
	var cube := Rect2i(800, 300, 400, 400)
	var spot := PopupPlacement.place(cube, popup_size, usable, 12)
	_check(spot == Vector2i(800 - 12 - 230, 300 + 70), "the popup sits left of the cube with the gap, centered vertically: %s" % spot)
	_check(not Rect2i(spot, popup_size).intersects(cube), "...and does not overlap the cube")

	var at_left_edge := Rect2i(100, 300, 400, 400)
	spot = PopupPlacement.place(at_left_edge, popup_size, usable, 12)
	_check(spot.x == at_left_edge.end.x + 12 and PopupPlacement.chosen_side(at_left_edge, popup_size, usable, 12) == PopupPlacement.RIGHT, "no room on the left: it flips to the right side")
	spot = PopupPlacement.place(cube, popup_size, usable, 12, PopupPlacement.RIGHT)
	_check(spot.x == cube.end.x + 12, "a preference for the right side is honored when there is room")

	var at_bottom := Rect2i(800, 700, 400, 340)
	spot = PopupPlacement.place(at_bottom, Vector2i(230, 400), usable, 12)
	_check(spot.y + 400 <= usable.end.y and spot.y >= usable.position.y, "the popup stays above the taskbar (y %d + 400 <= %d)" % [spot.y, usable.end.y])
	var at_top := Rect2i(800, 0, 400, 100)
	spot = PopupPlacement.place(at_top, Vector2i(230, 400), usable, 12)
	_check(spot.y == 0, "the popup is not placed above the top of the screen")

	var wide := Rect2i(100, 100, 1700, 800)
	spot = PopupPlacement.place(wide, popup_size, usable, 12)
	_check(Rect2i(spot, popup_size).intersection(usable) == Rect2i(spot, popup_size), "a cube that leaves no room on either side: the popup still stays on the screen (%s)" % spot)

	var second_monitor := Rect2i(1920, 0, 1920, 1040)
	var on_second := Rect2i(1920 + 50, 300, 400, 400)
	spot = PopupPlacement.place(on_second, popup_size, second_monitor, 12)
	_check(spot.x == on_second.end.x + 12, "on a second monitor the popup does not jump to the first one (it flips right: x %d)" % spot.x)
	_check(PopupPlacement.place(cube, Vector2i(5000, 5000), usable, 12) == usable.position, "a popup bigger than the desktop is pinned to its top-left corner")


func _test_settings_roundtrip() -> void:
	print("\n[settings persistence]")
	SettingsManager.set_value("test", "quaternion", Quaternion(Vector3.UP, 1.25))
	SettingsManager.set_value("test", "position", Vector2i(-1200, 340))
	SettingsManager.set_value("test", "flag", true)
	SettingsManager.set_value("test", "zoom", 6.25)
	SettingsManager.flush()
	SettingsManager.reload()
	_check(SettingsManager.get_value("test", "quaternion", null) == Quaternion(Vector3.UP, 1.25), "Quaternion round-trips through the file")
	_check(SettingsManager.get_value("test", "position", null) == Vector2i(-1200, 340), "Vector2i (negative coordinates) round-trips")
	_check(SettingsManager.get_value("test", "flag", false) == true, "bool round-trips")
	_check(is_equal_approx(SettingsManager.get_value("test", "zoom", 0.0), 6.25), "float round-trips")
	_check(SettingsManager.get_value("test", "missing", 42) == 42, "missing keys fall back to the default")
	_check(FileAccess.file_exists(SettingsManager.settings_path), "settings file exists on disk")
