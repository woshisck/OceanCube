extends "res://tests/isolated_scene.gd"
## Real-window GPU checks for Phase 2 (NOT headless; opens a window for ~20 s).
##
##   godot --path . res://tests/ocean/inspect_ocean_gpu.tscn -- --out=C:/some/dir
##
## 1. GPU/CPU parity: renders the shared wave include through a canvas shader and
##    compares every pixel with WaveSampler (height and both gradient components).
## 2. Renders the real scene from several orientations into a contact sheet.

const PROBE_SIZE := 64
const PROBE_TIME := 12.34
const TILE := 400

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
	await _check_gpu_cpu_parity()
	await _render_views(output_dir)

	print("RESULT: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)


func _check_gpu_cpu_parity() -> void:
	print("--- GPU vs CPU wave parity (%dx%d probe, t=%.2f s) ---" % [PROBE_SIZE, PROBE_SIZE, PROBE_TIME])
	var settings := load("res://resources/waves/default_waves.tres") as WaveSettings
	var shape := settings.pack_shape()
	var phases := settings.compute_phases(PROBE_TIME)
	var count := settings.get_layer_count()

	var chop := settings.pack_chop()

	var viewport := SubViewport.new()
	viewport.size = Vector2i(PROBE_SIZE, PROBE_SIZE)
	viewport.transparent_bg = false
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(viewport)

	var material := ShaderMaterial.new()
	material.shader = load("res://tests/ocean/wave_probe.gdshader") as Shader
	material.set_shader_parameter("wave_count", count)
	material.set_shader_parameter("wave_shape", shape)
	material.set_shader_parameter("wave_phase", phases)
	material.set_shader_parameter("wave_chop", chop)
	var rect := ColorRect.new()
	rect.size = Vector2(PROBE_SIZE, PROBE_SIZE)
	rect.material = material
	viewport.add_child(rect)

	var names := ["height", "d/dx", "d/dz", "offset x", "offset z", "height at"]
	for mode: int in 6:
		material.set_shader_parameter("mode", mode)
		viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var image := viewport.get_texture().get_image()
		var worst := 0.0
		var largest := 0.0
		for y: int in PROBE_SIZE:
			for x: int in PROBE_SIZE:
				var pixel := image.get_pixel(x, y)
				var gpu_value := (pixel.r * 255.0 + pixel.g) / 255.0 - 0.5
				var point := Vector2(-2.0 + (float(x) + 0.5) / PROBE_SIZE * 4.0, -2.0 + (float(y) + 0.5) / PROBE_SIZE * 4.0)
				var cpu_sample := WaveSampler.evaluate(shape, phases, count, point)
				var offset := WaveSampler.displacement(shape, phases, count, point, chop)
				var cpu_value: float
				if mode < 3:
					cpu_value = cpu_sample[mode]
				elif mode < 5:
					cpu_value = offset.x if mode == 3 else offset.z
				else:
					cpu_value = WaveSampler.height(shape, phases, count, point, chop)
				worst = maxf(worst, absf(gpu_value - cpu_value))
				largest = maxf(largest, absf(cpu_value))
		print("  info  %-6s worst |GPU - CPU| = %s (largest value %s)" % [names[mode], String.num(worst, 7), String.num(largest, 4)])
		_check(largest > 0.05, "%s probe produced a real signal" % names[mode])
		_check(worst < 0.00005, "%s: GPU matches the CPU sampler (tolerance 5e-5, 16-bit encoding)" % names[mode])
	await _check_fft_parity(settings, viewport, material)
	viewport.queue_free()


## The boat floats on a CPU copy of the FFT maps: it must match what the shader draws.
func _check_fft_parity(settings: WaveSettings, viewport: SubViewport, material: ShaderMaterial) -> void:
	print("--- GPU vs CPU FFT parity ---")
	var waves := WaveController.new()
	add_child(waves)
	waves.set_process(false)
	waves.set_wave_settings(settings)
	_check(waves.is_fft_active(), "the FFT sea runs on this renderer")
	if not waves.is_fft_active():
		waves.queue_free()
		return
	waves.register_material(material)
	for _i: int in 10: # Let the asynchronous readback arrive; the clock is stopped.
		await get_tree().process_frame

	var field := waves.get_fft().height_field
	var names := {3: "offset x", 4: "offset z", 5: "height at"}
	for mode: int in names:
		material.set_shader_parameter("mode", mode)
		viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var image := viewport.get_texture().get_image()
		var worst := 0.0
		var largest := 0.0
		var total := 0.0
		for y: int in PROBE_SIZE:
			for x: int in PROBE_SIZE:
				var pixel := image.get_pixel(x, y)
				var gpu_value := (pixel.r * 255.0 + pixel.g) / 255.0 - 0.5
				var point := Vector2(-2.0 + (float(x) + 0.5) / PROBE_SIZE * 4.0, -2.0 + (float(y) + 0.5) / PROBE_SIZE * 4.0)
				var offset := field.displacement(point)
				var cpu_value := offset.x if mode == 3 else offset.z
				if mode == 5:
					cpu_value = field.height_at(point)
				var error := absf(gpu_value - cpu_value)
				worst = maxf(worst, error)
				total += error
				largest = maxf(largest, absf(cpu_value))
		var mean := total / float(PROBE_SIZE * PROBE_SIZE)
		print("  info  %-9s |GPU - CPU| worst %s mean %s (largest value %s)" % [names[mode], String.num(worst, 6), String.num(mean, 6), String.num(largest, 4)])
		_check(largest > 0.02, "FFT %s probe produced a real signal" % names[mode])
		_check(mean < 0.002, "FFT %s: CPU copy follows the GPU (mean error below 0.002 units)" % names[mode])
	var updates := waves.get_fft().update_count
	RenderingServer.render_loop_enabled = false
	waves.advance(0.2)
	RenderingServer.render_loop_enabled = true
	_check(waves.get_fft().update_count == updates and waves.simulation_time > 0.0, "hidden clock advances without an FFT dispatch")
	waves.advance(0.2)
	_check(waves.get_fft().update_count == updates + 1, "FFT resumes without replaying hidden updates")
	waves.queue_free()


func _render_views(output_dir: String) -> void:
	print("--- rendering the real scene ---")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(main)
	for _i: int in 10:
		await get_tree().process_frame

	var rotation: RotationController = main.get_node("InteractionSystem/RotationController")
	var camera: Camera3D = main.get_node("World/Camera3D")
	var ocean: OceanRoot = main.get_node("World/DioramaPivot/OceanRoot")
	var surface_material := ocean.get_node("WaterSurface").material_override as ShaderMaterial
	var window := get_tree().root as Window

	var views := [
		{"name": "default 25/-35", "q": Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0))},
		{"name": "top-down", "q": Quaternion.from_euler(Vector3(deg_to_rad(90.0), 0.0, 0.0))},
		{"name": "side-on level", "q": Quaternion.from_euler(Vector3(0.0, deg_to_rad(-30.0), 0.0))},
		{"name": "from below", "q": Quaternion.from_euler(Vector3(deg_to_rad(-60.0), deg_to_rad(20.0), 0.0))},
		{"name": "upside down", "q": Quaternion.from_euler(Vector3(deg_to_rad(180.0), deg_to_rad(40.0), 0.0))},
		{"name": "wireframe", "q": Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0)), "wireframe": true},
		{"name": "default +2.5 s", "q": Quaternion.from_euler(Vector3(deg_to_rad(25.0), deg_to_rad(-35.0), 0.0)), "wait": 2.5},
		{"name": "side zoom (seams)", "q": Quaternion.from_euler(Vector3(0.0, deg_to_rad(-30.0), 0.0)), "zoom": 4.6},
		{"name": "normals debug", "q": Quaternion.from_euler(Vector3(deg_to_rad(60.0), deg_to_rad(-35.0), 0.0)), "debug": 2},
	]

	var sheet := Image.create_empty(TILE * 3, TILE * 3, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.45, 0.45, 0.5, 1.0))
	var index := 0
	for view: Dictionary in views:
		rotation.set_orientation(view["q"])
		CameraZoom.set_size(camera, view.get("zoom", 7.5))
		window.debug_draw = Viewport.DEBUG_DRAW_WIREFRAME if view.get("wireframe", false) else Viewport.DEBUG_DRAW_DISABLED
		surface_material.set_shader_parameter("debug_mode", view.get("debug", 0))
		await get_tree().create_timer(view.get("wait", 0.25)).timeout
		await RenderingServer.frame_post_draw
		var frame := window.get_texture().get_image()
		frame.convert(Image.FORMAT_RGBA8)

		# A zoomed-in view has no outside left in the frame (more so with the perspective camera).
		var alpha_ok := (view.has("zoom") or frame.get_pixel(2, 2).a < 0.01) and frame.get_pixel(frame.get_width() / 2, frame.get_height() / 2).a > 0.99
		var info := "%-18s corner alpha %.2f, center alpha %.2f | draw calls %d, primitives %d" % [
			view["name"], frame.get_pixel(2, 2).a, frame.get_pixel(frame.get_width() / 2, frame.get_height() / 2).a,
			int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
			int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
		]
		print("  info  ", info)
		if view.get("wireframe", false):
			_check(frame.get_pixel(2, 2).a < 0.01, "%s: transparent outside (inside is lines only)" % view["name"])
		else:
			_check(alpha_ok, "%s: transparent outside, opaque inside" % view["name"])

		frame.resize(TILE, TILE, Image.INTERPOLATE_LANCZOS)
		sheet.blend_rect(frame, Rect2i(0, 0, TILE, TILE), Vector2i((index % 3) * TILE, (index / 3) * TILE))
		index += 1

	window.debug_draw = Viewport.DEBUG_DRAW_DISABLED
	var path := output_dir + "ocean_views.png"
	print("  saved contact sheet: %s (error %d)" % [path, sheet.save_png(path)])
	print("  info  steady state: %d FPS, process %.2f ms" % [Engine.get_frames_per_second(), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0])
	# Compare the same frozen night scene. Checking only uniforms misses a shader
	# that accepts the toggle but discards the painted colors at full night.
	surface_material.set_shader_parameter("debug_mode", 0)
	var daylight := main.get_node("DaylightSystem") as DaylightSystem
	daylight.set_enabled(true)
	daylight.set_hour_override(0.0)
	main.process_mode = Node.PROCESS_MODE_DISABLED
	ocean.get_wave_controller().paused = true
	ocean.set_surface_parameter("painted_density", 0.86)
	var frames: Array[Image] = []
	for enabled: bool in [false, true]:
		ocean.set_surface_parameter("painted_sea", enabled)
		for i: int in 5:
			await RenderingServer.frame_post_draw
		var capture := window.get_texture().get_image()
		capture.resize(96, 96, Image.INTERPOLATE_BILINEAR)
		frames.append(capture)
	var changed := 0
	for y: int in 96:
		for x: int in 96:
			var delta := frames[0].get_pixel(x, y) - frames[1].get_pixel(x, y)
			if absf(delta.r) + absf(delta.g) + absf(delta.b) > 0.04:
				changed += 1
	_check(changed > 100, "Painted Sea changes the midnight render (%d samples)" % changed)
	main.queue_free()
