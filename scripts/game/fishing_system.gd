class_name FishingSystem
extends Node
## Connects the fishing logic to the ocean: runs FishingSimulation on the fish, tells it where the
## boat's hook hangs, tells the fish where the boat is, keeps the boat's hold and saves it. It draws
## nothing; FishManager shows the fish, FishingRig the rod line and hook, BoatCargoDisplay the deck,
## BoatPanel the numbers.
##
## Ocean-local and time based (delta), so it behaves the same at 15, 30 and 60 FPS.

## A fish reached the boat and is now in the hold (not when it was hooked).
signal fish_caught(species_index: int)

const DEFAULT_SETTINGS_PATH := "res://resources/game/default_fishing.tres"
const SAVE_SECTION := "game"
const SAVE_KEY := "hold"

@export var settings: FishingSettings
## 0 = a different sequence every run; any other value makes the catches repeatable.
@export var random_seed: int = 0

var _fish: FishManager
var _boat: Boat
var _simulation := FishingSimulation.new()
var _hold := BoatHold.new()


func setup(fish: FishManager, boat: Boat) -> void:
	_fish = fish
	_boat = boat
	if settings == null:
		settings = load(DEFAULT_SETTINGS_PATH) as FishingSettings

	var fish_simulation := fish.get_simulation()
	fish_simulation.catch_completed.connect(_on_catch_completed)
	_hold.setup(fish_simulation.species)
	var saved: Variant = SettingsManager.get_value(SAVE_SECTION, SAVE_KEY, {})
	if saved is Dictionary:
		_hold.load_dictionary(saved as Dictionary)
	_simulation.setup(settings, random_seed if random_seed != 0 else randi(), _rest_hook())


func get_hold() -> BoatHold:
	return _hold


func get_simulation() -> FishingSimulation:
	return _simulation


## Ocean-local position of the hook right now (for drawing the line).
func get_hook_position() -> Vector3:
	return _simulation.hook_position


func _rest_hook() -> Vector3:
	return _boat.get_hook_rest_position(settings.hook_depth)


func _process(delta: float) -> void:
	advance(delta)


## Steps the fishing. Public so tests can drive it.
func advance(delta: float) -> void:
	if _fish == null:
		return
	var fish_simulation := _fish.get_simulation()
	# Hooked fish are pulled to the boat's current position, so refresh it every step.
	fish_simulation.catch_target = _boat.get_catch_point()
	_simulation.step(delta, fish_simulation, _rest_hook())


func _on_catch_completed(index: int) -> void:
	var species_index := _fish.get_simulation().species_of[index]
	_hold.add(species_index)
	SettingsManager.set_value(SAVE_SECTION, SAVE_KEY, _hold.to_dictionary())
	fish_caught.emit(species_index)
