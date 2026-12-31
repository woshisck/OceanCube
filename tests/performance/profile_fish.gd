extends "res://tests/isolated_scene.gd"
## Optional real-window benchmark. The game runs normally, plus two independent
## fish simulations on the same live height field. Only their CPU steps are timed.

var _waves: WaveController
var _reference: FishSimulation
var _candidate: FishSimulation
var _last_update := 0
var _old_first := {}
var _metrics := {}
var _matched := true


func _ready() -> void:
	var game := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	add_child(game)
	(game.get_node("PerformanceController") as PerformanceController).set_showcase(true)
	var ocean: OceanRoot = game.get_node("World/DioramaPivot/OceanRoot")
	_waves = ocean.get_wave_controller()
	if not _waves.is_fft_active():
		printerr("Fish profiling requires the GPU ocean.")
		get_tree().quit(2)
		return
	var fish: FishManager = ocean.get_node("FishManager")
	_reference = fish.create_simulation()
	_candidate = fish.create_simulation()
	process_priority = fish.process_priority + 1


func _step(sim: FishSimulation) -> int:
	var start := Time.get_ticks_usec()
	sim.step(1.0 / 60.0, _waves.minimum_surface_y() if sim == _candidate else -INF)
	return Time.get_ticks_usec() - start


func _process(_delta: float) -> void:
	var updates := _waves.get_fft().update_count
	var phase := "fft" if _last_update != updates else "between"
	_last_update = updates
	var first: bool = _old_first.get(phase, true)
	_old_first[phase] = not first
	var a := _step(_reference if first else _candidate)
	var b := _step(_candidate if first else _reference)
	_matched = _matched and _reference.positions == _candidate.positions and _reference.velocities == _candidate.velocities \
		and _reference.orientations == _candidate.orientations and _reference.states == _candidate.states \
		and _reference.hard_corrections == _candidate.hard_corrections
	_metrics = {
		"phase": phase, "first_variant": "old" if first else "new", "equivalent": _matched,
		"control_sections": {"fish_step": a if first else b},
		"sections": {"fish_step": b if first else a},
	}


func frame_probe_metrics() -> Dictionary:
	return _metrics
