extends "res://tests/isolated_scene.gd"
## Real-window checks for Phase 3 underwater rendering (NOT headless; opens a window ~30 s).
##
##   godot --path . res://tests/ocean/inspect_water_optics.tscn -- --out=C:/some/dir
##
## 1. GPU/CPU parity of water_optics.gdshaderinc (ray-box distance, absorption blend)
##    against a CPU reference written independently here.
## 2. Renders the real scene from many orientations: asserts transparent outside / opaque
##    inside, and that no pixel inside the silhouette is partially transparent (the desktop
##    must never show through the water).
## 3. Saves contact sheets (normal views and shader debug views) for visual inspection.

const TILE := 400
const COLUMNS := 4
const BOX_MIN := Vector3(-2.0, -2.0, -2.0)
const BOX_MAX := Vector3(2.0, 2.0, 2.0)
const ABSORPTION := Vector3(0.75, 0.28, 0.16)
const OBJECT_COLOR := Vector3(0.9, 0.6, 0.3)
const WATER_COLOR := Vector3(0.1, 0.4, 0.6)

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

	print("--- renderer: %s / %s ---" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name()])
	await _check_optics_parity()
	await _render_scene(output_dir)

	print("RESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


# ---------------------------------------------------------------- parity

## Independent CPU reference: slab method, written differently from the shader.
func _cpu_distance(position: Vector3, direction: Vector3) -> float:
	var best := INF
	for axis: int in 3:
		var d := direction[axis]
		if absf(d) <= 0.00001:
			continue
		var boundary := BOX_MAX[axis] if d > 0.0 else BOX_MIN[axis]
		best = minf(best, (boundary - position[axis]) / d)
	return maxf(best, 0.0)


func _check_optics_parity() -> void:
	print("--- GPU vs CPU optics parity ---")
	var directions := PackedVector3Array([
		Vector3.UP, Vector3.DOWN, Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD,
		Vector3(1, 1, 0), Vector3(-1, 1, 0), Vector3(0, 1, 1), Vector3(0, 1, -1),
		Vector3(1, 1, 1), Vector3(-1, 1, 1), Vector3(1, 2, -3), Vector3(-0.3, 0.2, 1.0),
		Vector3(0.05, 1.0, 0.02), Vector3(-1, -0.2, -0.4),
	])
	for i: int in directions.size():
		directions[i] = directions[i].normalized()
	var positions := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(0.3, -1.5, 0.7), Vector3(-1.2, 1.9, 0.4), Vector3(1.9, 0.0, -1.9),
		Vector3(-1.99, -1.99, 1.99), Vector3(0.0, -2.0, 0.0), Vector3(1.0, 1.0, 1.0), Vector3(-0.7, -0.3, -1.1),
	])

	var viewport := SubViewport.new()
	viewport.size = Vector2i(16, 8)
	viewport.transparent_bg = false
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(viewport)
	var material := ShaderMaterial.new()
	material.shader = load("res://tests/ocean/optics_probe.gdshader") as Shader
	material.set_shader_parameter("probe_directions", directions)
	material.set_shader_parameter("probe_positions", positions)
	var rect := ColorRect.new()
	rect.size = Vector2(16, 8)
	rect.material = material
	viewport.add_child(rect)

	var worst_distance := 0.0
	var largest := 0.0
	var worst_blend := 0.0
	for mode: int in 4:
		material.set_shader_parameter("mode", mode)
		viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var image := viewport.get_texture().get_image()
		for row: int in 8:
			for column: int in 16:
				var pixel := image.get_pixel(column, row)
				var scale := 8.0 if mode == 0 else 1.0
				var gpu_value := (pixel.r * 255.0 + pixel.g) / 255.0 * scale
				var cpu_distance := _cpu_distance(positions[row], directions[column])
				if mode == 0:
					worst_distance = maxf(worst_distance, absf(gpu_value - cpu_distance))
					largest = maxf(largest, cpu_distance)
				else:
					var channel := mode - 1
					var transmission := exp(-ABSORPTION[channel] * cpu_distance)
					var cpu_blend := OBJECT_COLOR[channel] * transmission + WATER_COLOR[channel] * (1.0 - transmission)
					worst_blend = maxf(worst_blend, absf(gpu_value - cpu_blend))
	viewport.queue_free()
	print("  info  ray-box distance: worst |GPU - CPU| = %s (largest distance %s)" % [String.num(worst_distance, 7), String.num(largest, 4)])
	print("  info  absorption blend: worst |GPU - CPU| = %s" % String.num(worst_blend, 7))
	_check(largest > 5.0, "optics probe produced real distances (including long diagonals)")
	_check(worst_distance < 0.001, "ray-box distance: GPU matches the CPU reference (incl. axis-aligned rays)")
	_check(worst_blend < 0.001, "absorption blend: GPU matches the CPU reference")


# ---------------------------------------------------------------- real scene

func _render_scene(output_dir: String) -> void:
	print("--- rendering the real scene ---")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	# NoiseTexture2D builds asynchronously; give it frames before the first capture.
	for _i: int in 20:
		await get_tree().process_frame

	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var window := get_tree().root as Window

	var default_q := Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0))
	var views: Array[Dictionary] = [
		{"name": "default", "q": default_q, "full": "underwater_default.png"},
		{"name": "top-down", "q": Quaternion.from_euler(Vector3(deg_to_rad(90.0), 0.0, 0.0))},
		{"name": "side-on level", "q": Quaternion.from_euler(Vector3(0.0, deg_to_rad(-30.0), 0.0))},
		{"name": "from below", "q": Quaternion.from_euler(Vector3(deg_to_rad(-60.0), deg_to_rad(20.0), 0.0))},
		{"name": "upside down", "q": Quaternion.from_euler(Vector3(deg_to_rad(180.0), deg_to_rad(40.0), 0.0))},
		{"name": "roll 90", "q": Quaternion.from_euler(Vector3(deg_to_rad(20.0), deg_to_rad(-35.0), deg_to_rad(90.0)))},
		{"name": "Snell oblique", "q": Quaternion.from_euler(Vector3(deg_to_rad(-64.0), deg_to_rad(15.0), 0.0)), "full": "snell_oblique.png"},
		{"name": "bottom-up", "q": Quaternion.from_euler(Vector3(deg_to_rad(-90.0), 0.0, 0.0))},
		{"name": "default +3 s", "q": default_q, "wait": 3.0},
		{"name": "floor close-up", "q": Quaternion.from_euler(Vector3(deg_to_rad(55.0), deg_to_rad(-20.0), 0.0)), "zoom": 4.2, "full": "underwater_floor_closeup.png"},
		{"name": "dbg vertical depth", "q": default_q, "debug": 3},
		{"name": "dbg optical dist", "q": default_q, "debug": 4},
		{"name": "dbg caustics", "q": default_q, "debug": 6},
		{"name": "dbg boundary mask", "q": default_q, "debug": 10},
	]

	# Check the underside in open water so the seabed does not block the sky.
	var travel: TravelSystem = main.get_node("GameSystem/TravelSystem")
	var original_position := travel.travel.position
	var seabed: Seabed = ocean.get_node("Seabed")
	var fish: FishManager = ocean.get_node("FishManager")
	var daylight: DaylightSystem = main.get_node("DaylightSystem")
	var sheet_rows := ceili(float(views.size()) / COLUMNS)
	var sheet := Image.create_empty(TILE * COLUMNS, TILE * sheet_rows, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.45, 0.45, 0.5, 1.0))
	var index := 0
	for view: Dictionary in views:
		if view["name"] == "Snell oblique":
			# A temporary camera inspection, not a journey through the reef.
			fish.set_process(false)
			travel.travel.position = Vector2(8, 8)
			seabed.set_center(travel.travel.position)
			daylight.set_hour_override(12.0)
		rotation.set_orientation(view["q"])
		ocean.set_debug_mode(view.get("debug", 0))
		CameraZoom.set_size(camera, view.get("zoom", 7.5))
		await get_tree().create_timer(view.get("wait", 0.25)).timeout
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)
		var center := frame.get_pixel(frame.get_width() / 2, frame.get_height() / 2)
		# A zoomed-in view has no outside left in the frame, so only the center is checked.
		var outside_ok := view.has("zoom") or frame.get_pixel(2, 2).a < 0.01
		_check(outside_ok and center.a > 0.99, "%s: transparent outside, opaque inside" % view["name"])
		if view["name"] == "bottom-up":
			frame.save_png(output_dir + "snell_window.png")
			# Compare two rings on the far cap, avoiding the boat in the center.
			var inner := 0.0
			var outer := 0.0
			var radius := frame.get_width() * 0.22
			for sample: int in 96:
				var direction := Vector2.from_angle(TAU * sample / 96.0)
				var origin := Vector2(frame.get_size()) * 0.5
				inner += frame.get_pixelv(Vector2i(origin + direction * radius * 0.34)).get_luminance()
				outer += frame.get_pixelv(Vector2i(origin + direction * radius * 0.88)).get_luminance()
			_check(inner > outer * 1.15, "Snell window transmits more sky near its axis than beyond the critical angle")
			travel.travel.position = original_position
			seabed.set_center(original_position)
			fish.set_process(true)
			daylight.set_hour_override(-1.0)
		if view.has("full"):
			frame.save_png(output_dir + str(view["full"]))
		frame.resize(TILE, TILE, Image.INTERPOLATE_LANCZOS)
		sheet.blend_rect(frame, Rect2i(0, 0, TILE, TILE), Vector2i((index % COLUMNS) * TILE, (index / COLUMNS) * TILE))
		index += 1
	ocean.set_debug_mode(0)
	CameraZoom.set_size(camera, 7.5)
	var path := output_dir + "underwater_views.png"
	print("  saved contact sheet: %s (error %d)" % [path, sheet.save_png(path)])

	print("--- interior holes across many orientations (world frozen at 3 fixed times) ---")
	var generator := RandomNumberGenerator.new()
	generator.seed = 20260101
	var orientations: Array[Quaternion] = []
	for _i: int in 12:
		orientations.append(Quaternion.from_euler(Vector3(
			generator.randf_range(-PI, PI), generator.randf_range(-PI, PI), generator.randf_range(-PI, PI))))
	for axis_angle: float in [90.0, 180.0, 270.0]:
		orientations.append(Quaternion.from_euler(Vector3(deg_to_rad(axis_angle), 0.0, 0.0)))
		orientations.append(Quaternion.from_euler(Vector3(0.0, deg_to_rad(axis_angle), 0.0)))
		orientations.append(Quaternion.from_euler(Vector3(0.0, 0.0, deg_to_rad(axis_angle))))
	# Freeze the animation so any failure reproduces exactly.
	var waves := ocean.get_wave_controller()
	var boat: Boat = ocean.get_node("Boat")
	waves.set_process(false)
	boat.set_process(false)
	fish.set_process(false)
	# The boat's mast and sail stick out of the water, so their anti-aliased edges over the desktop are
	# legitimately partial alpha. This sweep is about the WATER, so the boat is hidden (inspect_boat covers it).
	boat.visible = false
	var worst_hole_pixels := 0
	var frames_checked := 0
	for time_value: float in [0.0, 17.0, 41.0]:
		waves.simulation_time = time_value
		waves.advance(0.0)
		boat.advance(1.0)
		for i: int in orientations.size():
			rotation.set_orientation(orientations[i])
			await get_tree().process_frame
			await get_tree().process_frame
			await RenderingServer.frame_post_draw
			var frame := window.get_texture().get_image()
			frame.convert(Image.FORMAT_RGBA8)
			var holes := _count_interior_holes(frame)
			frames_checked += 1
			if holes > 0:
				frame.save_png(output_dir + "hole_t%d_o%d.png" % [int(time_value), i])
				print("  info  t=%.0f orientation %d: %d hole pixels (frame saved)" % [time_value, i, holes])
			worst_hole_pixels = maxi(worst_hole_pixels, holes)
	_check(worst_hole_pixels == 0, "no interior pixel is partially transparent in %d frames (desktop never shows through; worst %d)" % [frames_checked, worst_hole_pixels])
	print("  info  draw calls %d, primitives %d" % [
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
	])
	main.queue_free()


## Counts pixels with alpha < 0.99 that are NOT on the silhouette edge, i.e. that have no
## fully transparent pixel within 2 px. Those are holes through which the desktop would show.
func _count_interior_holes(image: Image) -> int:
	var width := image.get_width()
	var height := image.get_height()
	var data := image.get_data()
	var holes := 0
	var reported := false
	for y: int in height:
		for x: int in width:
			if data[(y * width + x) * 4 + 3] >= 252:
				continue
			var near_edge := false
			for dy: int in range(-2, 3):
				for dx: int in range(-2, 3):
					var nx := x + dx
					var ny := y + dy
					if nx < 0 or ny < 0 or nx >= width or ny >= height:
						near_edge = true
					elif data[(ny * width + nx) * 4 + 3] < 4:
						near_edge = true
			if not near_edge:
				holes += 1
				if not reported:
					reported = true
					print("  info  first hole pixel at (%d, %d), rgba %s" % [x, y, image.get_pixel(x, y)])
	return holes
