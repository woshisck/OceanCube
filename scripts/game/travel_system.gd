class_name TravelSystem
extends Node
## Runs the boat's journey (BoatTravel) every frame, remembers where the boat is between sessions
## and tells the rest of the game when it sails and when it anchors.

signal departed(destination: Vector2)
signal arrived
signal stopped

const SAVE_SECTION := "game"
const SAVE_KEY := "travel"
## Save the position at most this often while sailing (seconds); the file is only written on flush.
const SAVE_INTERVAL := 2.0

var travel := BoatTravel.new()

var _map: SeabedMap
var _navigator := ReefNavigator.new()
var _save_timer: float = 0.0
var _retry_from_rest: bool = false


func setup(settings: BoatSettings, map: SeabedMap = null) -> void:
	_map = map
	travel.configure(settings)
	if map != null:
		_navigator.setup(map, settings.arrival_radius * 2.0)
	_restore()
	# A save from an earlier world may now lie on land.
	if _map != null and not _map.is_navigable(travel.position):
		for ring: int in range(1, 33):
			for i: int in 16:
				var candidate := travel.position + Vector2.from_angle(TAU * i / 16.0) * ring * 0.25
				if _map.is_navigable(candidate):
					travel.position = candidate
					travel.clear_destination()
					_save()
					return


func _process(delta: float) -> void:
	advance(delta)


## Steps the journey. Public so tests can drive it.
func advance(delta: float) -> void:
	var was_moving := travel.is_moving()
	var previous := travel.position
	var reached := travel.step(delta)
	if previous != travel.position and _map != null and not _map.is_navigable(travel.position):
		travel.position = previous
		travel.speed = 0.0
		# A new order can arrive inside the braking distance of the previous course.
		# Retry once from rest instead of losing the player's destination.
		if travel.has_destination and not _retry_from_rest:
			_retry_from_rest = true
			_plan(travel.destination)
			if travel.has_destination:
				return
		travel.clear_destination()
		stopped.emit()
		_save()
		return
	if reached:
		arrived.emit()
		_save()
	elif was_moving and not travel.is_moving() and not travel.has_destination:
		stopped.emit()
		_save()
	if travel.is_moving():
		_save_timer += delta
		if _save_timer >= SAVE_INTERVAL:
			_save_timer = 0.0
			_save()


## Sails to [param world_point] (world XZ, ocean units). Fishing carries on while sailing.
func go_to(world_point: Vector2) -> void:
	_retry_from_rest = false
	_plan(world_point)
	if travel.has_destination:
		departed.emit(travel.destination)
	else:
		stopped.emit()
	_save()


## Anchors: the boat brakes and stays where it ends up.
func stop() -> void:
	if travel.has_destination:
		travel.clear_destination()
		_save()


func is_sailing() -> bool:
	return travel.is_moving() or travel.has_destination


func get_position() -> Vector2:
	return travel.position


func _plan(goal: Vector2) -> void:
	if _map == null:
		travel.set_destination(goal)
	else:
		travel.set_route(_navigator.plan(travel.position, goal))
		if travel.speed > 0.0:
			# Reject momentum along the old heading only when there is no room to brake.
			var stopping_distance := travel.speed * travel.speed / (2.0 * travel.brake_deceleration)
			var ahead := travel.position + travel.get_forward() * stopping_distance
			if not _navigator.clear_course(travel.position, ahead):
				travel.speed = 0.0


func _save() -> void:
	SettingsManager.set_value(SAVE_SECTION, SAVE_KEY, {
		"position": travel.position,
		"heading": travel.heading,
		"destination": travel.destination if travel.has_destination else null,
	})


func _restore() -> void:
	var saved: Variant = SettingsManager.get_value(SAVE_SECTION, SAVE_KEY, null)
	if not saved is Dictionary:
		return
	var data: Dictionary = saved
	if data.get("position") is Vector2:
		travel.position = data["position"]
	travel.heading = float(data.get("heading", 0.0))
	# A journey that was under way resumes.
	if data.get("destination") is Vector2:
		_plan(data["destination"])
