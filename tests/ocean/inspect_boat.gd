extends "res://tests/isolated_scene.gd"
## Real-window checks for Phase 4 (NOT headless; opens a window ~30 s).
##
##   godot --path . res://tests/ocean/inspect_boat.tscn -- --out=C:/some/dir
##
## 1. Renders the boat and wake from several orientations into a contact sheet.
## 2. For 33 orientations asserts that every visible pixel lies inside the mouse-passthrough
##    polygon. The Windows window region clips anything outside it, so a mast poking out of
##    the polygon would be cut off.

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
	for _i: int in 20:
		await get_tree().process_frame

	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var mouse_region: MouseRegionController = main.get_node("DesktopSystem/MouseRegionController")
	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var boat: Boat = ocean.get_node("Boat")
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	var window := get_tree().root as Window

	print("--- renderer: %s / %s ---" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name()])
	var default_q := Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0))
	var side_q := Quaternion.from_euler(Vector3(0.0, deg_to_rad(-30.0), 0.0))
	var views: Array[Dictionary] = [
		{"name": "default", "q": default_q, "full": "boat_default.png"},
		{"name": "top-down", "q": Quaternion.from_euler(Vector3(deg_to_rad(90.0), 0.0, 0.0)), "full": "boat_topdown.png"},
		{"name": "side-on", "q": side_q, "zoom": 4.6},
		{"name": "side-on +1.5 s", "q": side_q, "zoom": 4.6, "wait": 1.5},
		{"name": "side-on +3 s", "q": side_q, "zoom": 4.6, "wait": 1.5},
		{"name": "from below", "q": Quaternion.from_euler(Vector3(deg_to_rad(-60.0), deg_to_rad(20.0), 0.0))},
		{"name": "upside down", "q": Quaternion.from_euler(Vector3(deg_to_rad(180.0), deg_to_rad(40.0), 0.0))},
		{"name": "roll 90", "q": Quaternion.from_euler(Vector3(deg_to_rad(20.0), deg_to_rad(-35.0), deg_to_rad(90.0)))},
	]
	var sheet_rows := ceili(float(views.size()) / COLUMNS)
	var sheet := Image.create_empty(TILE * COLUMNS, TILE * sheet_rows, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.45, 0.45, 0.5, 1.0))
	var index := 0
	for view: Dictionary in views:
		rotation.set_orientation(view["q"])
		CameraZoom.set_size(camera, view.get("zoom", 7.5))
		await get_tree().create_timer(view.get("wait", 0.3)).timeout
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		print("  info  %-16s boat at (%.2f, %.2f) hull y %.3f pitch %.1f roll %.1f deg, surface error %.4f" % [
			view["name"], boat.position.x, boat.position.z, boat.get_hull_height(),
			rad_to_deg(boat.get_hull().rotation.x), rad_to_deg(boat.get_hull().rotation.z), boat.get_surface_error(),
		])
		if view.has("full"):
			frame.save_png(output_dir + str(view["full"]))
		frame.resize(TILE, TILE, Image.INTERPOLATE_LANCZOS)
		sheet.blend_rect(frame, Rect2i(0, 0, TILE, TILE), Vector2i((index % COLUMNS) * TILE, (index / COLUMNS) * TILE))
		index += 1
	CameraZoom.set_size(camera, 7.5)
	print("  saved contact sheet: %s (error %d)" % [output_dir + "boat_views.png", sheet.save_png(output_dir + "boat_views.png")])

	print("--- every visible pixel inside the passthrough polygon ---")
	var generator := RandomNumberGenerator.new()
	generator.seed = 777
	var orientations: Array[Quaternion] = []
	for _i: int in 24:
		orientations.append(Quaternion.from_euler(Vector3(
			generator.randf_range(-PI, PI), generator.randf_range(-PI, PI), generator.randf_range(-PI, PI))))
	for angle: float in [90.0, 180.0, 270.0]:
		orientations.append(Quaternion.from_euler(Vector3(deg_to_rad(angle), 0.0, 0.0)))
		orientations.append(Quaternion.from_euler(Vector3(0.0, deg_to_rad(angle), 0.0)))
		orientations.append(Quaternion.from_euler(Vector3(0.0, 0.0, deg_to_rad(angle))))
	var worst_outside := 0
	for orientation: Quaternion in orientations:
		rotation.set_orientation(orientation)
		await get_tree().process_frame
		mouse_region.rebuild_polygon()
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		worst_outside = maxi(worst_outside, _count_pixels_outside(frame, mouse_region.get_polygon()))
	print("  info  worst count of visible pixels outside the polygon: %d" % worst_outside)
	_check(worst_outside == 0, "no visible pixel (alpha > 0.05) is outside the passthrough polygon in %d orientations" % orientations.size())

	# The wake trails 2.3 units behind the boat. At the ends of the route it points out of the
	# ocean: nothing may be drawn outside the cube's own footprint (top-down, exact square).
	print("--- wake never leaves the cube (boat at full speed on the 4 compass headings) ---")
	var waves := ocean.get_wave_controller()
	rotation.set_orientation(Quaternion.from_euler(Vector3(deg_to_rad(90.0), 0.0, 0.0)))
	var footprint := PackedVector2Array()
	for corner: int in 8:
		footprint.append(camera.unproject_position(ocean.global_transform * OceanBounds.get_aabb(OceanBounds.WAVE_MARGIN).get_endpoint(corner)))
	footprint = Geometry2D.convex_hull(footprint)
	# With a perspective camera the mast and sail rise toward the camera and legitimately project beyond
	# the top face, so only the wake is checked here.
	boat.get_hull().visible = false
	var worst_leak := 0
	for quarter: int in 4:
		travel.travel.clear_destination()
		travel.travel.heading = float(quarter) * PI * 0.5
		travel.travel.speed = boat.settings.max_speed
		travel.set_process(false)
		await get_tree().create_timer(0.3).timeout
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		var leak := _count_pixels_outside(frame, footprint, 3.0)
		print("  info  heading %d deg: %d visible pixels outside the cube footprint" % [quarter * 90, leak])
		worst_leak = maxi(worst_leak, leak)
	boat.get_hull().visible = true
	_check(worst_leak == 0, "nothing (wake included) is drawn outside the cube when the boat sails full speed on any compass heading (worst %d px)" % worst_leak)

	main.queue_free()
	print("RESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


## Counts visible pixels that are outside the polygon by more than [param tolerance] pixels.
## The tolerance also absorbs the odd ray-casting miss when a scanline passes exactly through a vertex.
func _count_pixels_outside(image: Image, polygon: PackedVector2Array, tolerance: float = 1.5) -> int:
	var width := image.get_width()
	var data := image.get_data()
	var count := 0
	for y: int in image.get_height():
		for x: int in width:
			if data[(y * width + x) * 4 + 3] <= 12:
				continue
			var point := Vector2(x + 0.5, y + 0.5)
			# Jittered probes: a scanline through an exact polygon vertex can fool one ray cast.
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
