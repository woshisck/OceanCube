extends "res://tests/isolated_scene.gd"
## Headless tests for the day/night cycle: the pure model, clock/time-zone conversion, and the wiring
## into OceanRoot and the main scene. Shader output is NOT covered (headless draws nothing); check
## it in a real window with the DaylightSystem hour override.
##
##   godot --headless --path . res://tests/ocean/test_daylight.tscn

var _checks: int = 0
var _failures: int = 0


func _ready() -> void:
	_run.call_deferred()


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("  PASS  ", label)
	else:
		_failures += 1
		printerr("  FAIL  ", label)


func _run() -> void:
	_test_time_conversion()
	_test_model()
	await _test_scene()
	print("\nRESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _test_time_conversion() -> void:
	print("\n[time zones]")
	_check(is_equal_approx(DaylightModel.hour_from_datetime({"hour": 13, "minute": 30, "second": 0}), 13.5), "13:30 -> 13.5")
	_check(is_equal_approx(DaylightModel.hour_from_datetime({"hour": 0, "minute": 0, "second": 36}), 0.01), "36 s past midnight -> 0.01")
	# 2026-01-01 12:00:00 UTC
	var noon_utc := 1767268800.0
	_check(is_equal_approx(DaylightModel.hour_from_unix(noon_utc, 0.0), 12.0), "UTC offset 0 -> 12:00")
	_check(is_equal_approx(DaylightModel.hour_from_unix(noon_utc, 8.0), 20.0), "UTC+8 -> 20:00")
	_check(is_equal_approx(DaylightModel.hour_from_unix(noon_utc, 5.5), 17.5), "UTC+5:30 -> 17:30")
	_check(is_equal_approx(DaylightModel.hour_from_unix(noon_utc, -13.0), 23.0), "UTC-13 wraps to the previous day -> 23:00")
	_check(is_equal_approx(DaylightModel.wrap_hour(-1.0), 23.0) and is_equal_approx(DaylightModel.wrap_hour(25.0), 1.0), "hours wrap into [0, 24)")
	var settings := DaylightSettings.new()
	settings.use_system_time_zone = true
	var local_hour := DaylightSystem.read_clock_hour(settings)
	_check(local_hour >= 0.0 and local_hour < 24.0, "system clock hour is valid (%.2f)" % local_hour)
	var local := Time.get_datetime_dict_from_system(false)
	var utc := Time.get_datetime_dict_from_system(true)
	var bias_hours: float = float(Time.get_time_zone_from_system().get("bias", 0)) / 60.0
	var delta := fposmod(DaylightModel.hour_from_datetime(local) - DaylightModel.hour_from_datetime(utc) - bias_hours + 12.0, 24.0) - 12.0
	_check(absf(delta) < 0.05, "local = UTC + OS bias (%.2f h)" % bias_hours)


func _test_model() -> void:
	print("\n[model]")
	var s := load("res://resources/ocean/default_daylight.tres") as DaylightSettings
	_check(s != null, "default daylight settings load")
	var noon := DaylightModel.evaluate(12.5, s, 0.45)
	var midnight := DaylightModel.evaluate(0.0, s, 0.45)
	_check(is_equal_approx(noon.daylight, 1.0) and is_equal_approx(midnight.daylight, 0.0), "full day at noon, full night at midnight")
	_check(noon.tint.is_equal_approx(Color.WHITE), "midday tint is unchanged (1, 1, 1)")
	_check(is_equal_approx(noon.ambient, 0.45) and is_equal_approx(noon.sun_energy, 1.0) and is_equal_approx(noon.caustic_scale, 1.0), "midday ambient / sun / caustics are the configured ones")
	_check(midnight.tint.get_luminance() < noon.tint.get_luminance() * 0.5, "night is clearly darker")
	_check(midnight.tint.b > midnight.tint.r, "night is bluish")
	_check(midnight.ambient < noon.ambient and midnight.sun_energy < noon.sun_energy and midnight.caustic_scale < noon.caustic_scale, "night lowers ambient, sun and caustics")

	var sunrise := DaylightModel.evaluate(s.sunrise_hour, s, 0.45)
	var sunset := DaylightModel.evaluate(s.sunset_hour, s, 0.45)
	_check(absf(sunrise.daylight - 0.5) < 0.01 and absf(sunset.daylight - 0.5) < 0.01, "half light at sunrise and sunset")
	_check(sunrise.tint.r > sunrise.tint.b, "twilight is warm")

	var all_down := true
	var all_unit := true
	var max_step := 0.0
	var previous := DaylightModel.evaluate(0.0, s, 0.45)
	for i in range(1, 24 * 60 + 1):
		var state := DaylightModel.evaluate(i / 60.0, s, 0.45)
		all_down = all_down and state.light_direction.y < 0.0
		all_unit = all_unit and absf(state.light_direction.length() - 1.0) < 0.001
		max_step = maxf(max_step, state.light_direction.distance_to(previous.light_direction))
		max_step = maxf(max_step, absf(state.daylight - previous.daylight) * 2.0)
		previous = state
	_check(all_down, "the light always travels downward (24 h, per minute)")
	_check(all_unit, "the light direction is normalized")
	_check(max_step < 0.05, "no jumps over the whole day, incl. midnight wrap and sunrise / sunset (max step %.4f)" % max_step)

	var morning := DaylightModel.evaluate(8.0, s, 0.45)
	var afternoon := DaylightModel.evaluate(17.0, s, 0.45)
	_check(morning.light_direction.x < 0.0 and afternoon.light_direction.x > 0.0, "sun travels east -> west (light heads -X in the morning, +X in the evening)")
	var wrapped := DaylightModel.evaluate(36.5, s, 0.45)
	_check(is_equal_approx(wrapped.hour, 12.5) and wrapped.light_direction.is_equal_approx(noon.light_direction), "evaluate() wraps hours past 24")


func _test_scene() -> void:
	print("\n[scene wiring]")
	var main := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	add_child(main)
	await get_tree().process_frame
	var ocean := main.get_node("World/DioramaPivot/OceanRoot") as OceanRoot
	var daylight := main.get_node("DaylightSystem") as DaylightSystem
	_check(daylight != null and daylight.settings != null, "DaylightSystem exists with settings")
	_check(ocean.get_daylight() != null, "OceanRoot received a daylight state at startup")

	daylight.set_hour_override(0.0)
	var night_state := ocean.get_daylight()
	_check(is_equal_approx(night_state.hour, 0.0), "override pins the hour")
	var surface := (ocean.get_node("WaterSurface") as MeshInstance3D).material_override as ShaderMaterial
	var tint: Vector3 = surface.get_shader_parameter("ocean_daylight_tint")
	_check(tint.is_equal_approx(Vector3(night_state.tint.r, night_state.tint.g, night_state.tint.b)), "water surface material got the night tint")
	_check((surface.get_shader_parameter("ocean_light_direction") as Vector3).is_equal_approx(night_state.light_direction), "water surface material got the light direction")
	var props_material := ocean.make_underwater_material(Color.WHITE)
	_check(is_equal_approx(props_material.get_shader_parameter("ocean_ambient"), night_state.ambient), "a material registered later gets the current state")

	_check(is_equal_approx(surface.get_shader_parameter("night_mix"), ocean.configuration.night_mix), "midnight activates the night palette")
	_check(is_equal_approx(props_material.get_shader_parameter("night_mix"), ocean.configuration.night_mix), "late underwater materials share the night lighting")
	var key_light := main.get_node("World/ExternalLighting/KeyLight") as DirectionalLight3D
	var night_energy := key_light.light_energy
	var boat := ocean.get_node("Boat") as Boat
	var lamp := boat.get_hull().get_node("Lantern/Light") as OmniLight3D
	_check(lamp.visible and lamp.light_energy > 0.0 and is_zero_approx(night_energy), "only the lantern supplies direct light at midnight")
	_check((surface.get_shader_parameter("lamp_position") as Vector3).is_equal_approx(ocean.to_local(lamp.global_position)), "water reflection follows the lantern in ocean space")
	var shell := ocean.get_node("ShellWalls").material_override as ShaderMaterial
	for material: ShaderMaterial in [shell, props_material]:
		_check(is_equal_approx(material.get_shader_parameter("lamp_energy"), lamp.light_energy), "lantern shaft reaches underwater materials")
		_check((material.get_shader_parameter("lamp_position") as Vector3).is_equal_approx(ocean.to_local(lamp.global_position)), "shaft starts under the moving lamp")
	_check(is_equal_approx(surface.get_shader_parameter("night_opacity"), ocean.configuration.night_opacity), "surface receives night opacity")
	daylight.set_hour_override(12.5)
	_check(is_zero_approx(surface.get_shader_parameter("night_mix")) and is_zero_approx(props_material.get_shader_parameter("night_mix")), "noon clears the night palette")
	_check(is_zero_approx(shell.get_shader_parameter("lamp_energy")), "noon extinguishes the underwater beam")
	_check(not lamp.visible and is_zero_approx(surface.get_shader_parameter("lamp_energy")), "noon extinguishes the lantern and reflection")
	_check(key_light.light_energy > night_energy, "the external key light is brighter at noon than at night")
	daylight.set_hour_override(-1.0)
	_check(is_equal_approx(daylight.get_current_hour(), DaylightSystem.read_clock_hour(daylight.settings)), "clearing the override returns to the system clock")

	print("\n[menu and preview controls]")
	daylight.set_hour_override(0.5)
	daylight.step_hour(-1.0)
	_check(is_equal_approx(daylight.get_hour_override(), 23.5), "stepping back from 00:30 wraps to 23:30 (stays a preview)")
	daylight.step_hour(1.0)
	_check(is_equal_approx(daylight.get_hour_override(), 0.5), "stepping forward again returns to 00:30")
	daylight.set_hour_override(-1.0)
	daylight.step_hour(1.0)
	_check(daylight.get_hour_override() >= 0.0, "stepping from the clock pins a preview hour")
	daylight.set_hour_override(-1.0)

	var menu := main.get_node("Interface/ContextMenu") as ContextMenu
	var time_menu := menu.get_node("TimeOfDayMenu") as PopupMenu
	_check(time_menu.item_count == ContextMenu.TIME_PRESETS.size(), "Time of Day submenu has every preset")
	menu.set_daylight_states(true, ContextMenu.CLOCK_HOUR)
	_check(time_menu.is_item_checked(0) and not time_menu.is_item_checked(2), "following the clock checks 'PC Clock'")
	menu.set_daylight_states(true, 12.0)
	_check(time_menu.is_item_checked(2) and not time_menu.is_item_checked(0), "a pinned 12:00 checks 'Noon'")
	menu.set_daylight_states(true, 9.0)
	var any_checked := false
	for index: int in time_menu.item_count:
		any_checked = any_checked or time_menu.is_item_checked(index)
	_check(not any_checked, "a stepped hour that matches no preset checks nothing")
	menu.set_daylight_states(false, ContextMenu.CLOCK_HOUR)
	_check(menu.is_item_disabled(menu.get_item_index(ContextMenu.ItemId.TIME_OF_DAY)), "the submenu is disabled while the cycle is off")
	var requested: Array[float] = []
	menu.daylight_hour_requested.connect(func(h: float) -> void: requested.append(h))
	menu.get_node("TimeOfDayMenu").id_pressed.emit(3)
	_check(requested == [18.5], "choosing 'Dusk' requests 18:30")

	var interaction := main.get_node("InteractionSystem/InteractionController") as InteractionController
	var steps: Array[float] = []
	interaction.time_step_requested.connect(func(h: float) -> void: steps.append(h))
	var f5 := InputEventKey.new()
	f5.keycode = KEY_F5
	f5.pressed = true
	interaction._unhandled_input(f5)
	f5.shift_pressed = true
	interaction._unhandled_input(f5)
	_check(steps == [1.0, -1.0], "F5 steps +1 h, Shift+F5 steps -1 h")

	daylight.set_enabled(false)
	_check(ocean.get_daylight().tint.is_equal_approx(Color.WHITE) and is_equal_approx(ocean.get_daylight().ambient, ocean.configuration.ambient), "disabled = static midday look")
	main.queue_free()
	await get_tree().process_frame
