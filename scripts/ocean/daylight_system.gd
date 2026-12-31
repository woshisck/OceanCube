class_name DaylightSystem
extends Node
## Drives the day/night cycle from the computer's clock.
##
## Reads the LOCAL time (the operating system's time zone, daylight saving included) a few times
## per second at most, turns it into a DaylightModel.State and hands it to OceanRoot (water, props,
## fish, seabed all share its materials) and to the external key light used above the water.
## Wired by main.gd through setup().

signal state_changed(state: DaylightModel.State)

const DEFAULT_SETTINGS := "res://resources/ocean/default_daylight.tres"

@export var settings: DaylightSettings

var _ocean: OceanRoot
var _key_light: DirectionalLight3D
var _environment: Environment
var _key_energy: float = 1.0
var _ambient_energy: float = 1.0
var _hour_override: float = -1.0
var _time_to_refresh: float = 0.0
var _state: DaylightModel.State


## [param key_light] and [param environment] (both optional) are the lights above the water; they
## are dimmed with the cycle, using their current values as the daytime values.
func setup(ocean: OceanRoot, key_light: DirectionalLight3D = null, environment: Environment = null) -> void:
	_ocean = ocean
	_key_light = key_light
	_environment = environment
	if settings == null:
		settings = load(DEFAULT_SETTINGS) as DaylightSettings
	if _key_light != null:
		_key_energy = _key_light.light_energy
	if _environment != null:
		_ambient_energy = _environment.ambient_light_energy
	refresh()


func _process(delta: float) -> void:
	if _ocean == null or not settings.enabled:
		return
	_time_to_refresh -= delta
	if _time_to_refresh <= 0.0:
		refresh()


func get_state() -> DaylightModel.State:
	return _state


## The hour the cycle is currently showing (0..24), whether it comes from the clock or an override.
func get_current_hour() -> float:
	if _hour_override >= 0.0:
		return _hour_override
	return read_clock_hour(settings)


## Pins the cycle to [param hour] (0..24) for debugging / previews. A negative value goes back to the clock.
func set_hour_override(hour: float) -> void:
	_hour_override = -1.0 if hour < 0.0 else DaylightModel.wrap_hour(hour)
	refresh()


## The pinned preview hour, or -1 while following the clock.
func get_hour_override() -> float:
	return _hour_override


## Moves the preview by [param hours] (negative = back), starting from the hour currently shown.
func step_hour(hours: float) -> void:
	# Wrap first: a negative hour would mean "back to the clock".
	set_hour_override(DaylightModel.wrap_hour(get_current_hour() + hours))


func is_enabled() -> bool:
	return settings.enabled


func set_enabled(value: bool) -> void:
	settings.enabled = value
	refresh()


## Recomputes the lighting now and pushes it to everything that uses it.
func refresh() -> void:
	if _ocean == null:
		return
	_time_to_refresh = settings.update_interval
	var ambient := _ocean.configuration.ambient
	if settings.enabled:
		_state = DaylightModel.evaluate(get_current_hour(), settings, ambient)
	else:
		_state = DaylightModel.State.new() # midday look, the sun direction from the configuration
		_state.light_direction = _ocean.configuration.sun_direction.normalized()
		_state.ambient = ambient
	# The lantern takes over direct lighting at dusk.
	_state.sun_energy *= _state.daylight
	_state.caustic_scale *= _state.daylight
	_ocean.set_daylight(_state)
	_apply_external_light(_state)
	state_changed.emit(_state)


## Local clock hour as a fraction. Uses the OS time zone, or UTC + offset from [param settings].
static func read_clock_hour(settings: DaylightSettings) -> float:
	if settings.use_system_time_zone:
		# get_datetime_dict_from_system(false) is LOCAL time as the OS reports it (time zone and DST).
		return DaylightModel.hour_from_datetime(Time.get_datetime_dict_from_system(false))
	return DaylightModel.hour_from_unix(Time.get_unix_time_from_system(), settings.utc_offset_hours)


func _apply_external_light(state: DaylightModel.State) -> void:
	var peak := maxf(state.tint.r, maxf(state.tint.g, state.tint.b))
	var color := Color.WHITE if peak <= 0.0 else Color(state.tint.r / peak, state.tint.g / peak, state.tint.b / peak)
	if _key_light != null:
		_key_light.light_color = color
		_key_light.light_energy = _key_energy * state.sun_energy
	if _environment != null:
		_environment.ambient_light_energy = _ambient_energy * peak
