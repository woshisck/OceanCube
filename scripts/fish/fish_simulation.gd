class_name FishSimulation
extends RefCounted
## Lightweight steering simulation for all fish (PROJECT_DESIGN.md 20.2-20.5, 20.8).
## Pure logic: no nodes, no rendering, no engine time. FishManager drives it and draws it.
##
## Space: OCEAN-LOCAL, units and seconds. Gravity does not exist here.
##
## Rates (20.8): every fish re-decides (steering, state, target) TICK_RATE times per second, but the
## decisions are spread round-robin over the frames so the CPU cost is flat instead of spiking on
## "tick" frames. Every call to step() integrates velocity and orientation, so motion is smooth
## at any render rate.
##
## Priorities (20.4), as steering weights: boundary and terrain > obstacles > separation >
## target > alignment > cohesion > wander. The weighted sum gives only a direction; the
## species decides the speed. Boundary steering is soft; a hard clamp is the last resort and
## counts as a correction (tests expect none in normal operation).

enum State { ROAM, SCHOOL, INVESTIGATE, REST, BITING }

## Emitted when a fish that was being pulled in reaches the boat. It is already gone from the water.
signal catch_completed(index: int)

## Values of [member alive].
const GONE := 0
const SWIMMING := 1
const BEING_CAUGHT := 2
const DEFAULT_CATCH_DURATION := 1.3
## Sideways wobble of a fish on its way to the boat (ocean units).
const CATCH_WOBBLE := 0.05
## A respawned fish enters at the edge of the ocean and grows from nothing over this long.
const SWIM_IN_SECONDS := 2.0
const EDGE_INSET := 0.1
## While the boat sails the water stands still and the cube slides through it: all fish are carried by the
## scenery. A wall the water flows toward opens up: fish that reach it shrink over this distance, leave, and
## come back through the opposite wall (a fish enters at the upstream edge like a respawn).
const LEAVE_DISTANCE := 0.3
## Flow speed (units/s) at which a wall counts as fully open.
const FLOW_FULL := 0.06
## How fast walls open and close (1/s).
const FLOW_RESPONSE := 3.0
## How much of an open wall's push is switched off (the rest keeps most fish from swimming out on purpose).
const OPEN_PUSH_REDUCTION := 0.75

const BOUNDS_MIN := Vector3(-1.80, -1.60, -1.80)
const BOUNDS_MAX := Vector3(1.80, 1.65, 1.80)
## Fish stay this far below the animated water top (plus half their body height).
const SURFACE_CLEARANCE := 0.22
const HARD_SURFACE_CLEARANCE := 0.1
const HARD_FLOOR_CLEARANCE := 0.04
const WALL_MARGIN := 0.5
const VERTICAL_MARGIN := 0.35
const TICK_RATE := 15.0
const OBSTACLE_PADDING := 0.12
const OBSTACLE_FALLOFF := 0.4
const MAX_STEP := 0.1
## No fish turns its body faster than this (rad/s), however sharply its velocity changes.
const MAX_TURN_RATE := 4.5

const WEIGHT_BOUNDARY := 3.0
const WEIGHT_OBSTACLE := 3.0
const WEIGHT_SEPARATION := 1.6
const WEIGHT_TARGET := 1.5
const WEIGHT_ALIGNMENT := 0.8
const WEIGHT_COHESION := 0.7
const WEIGHT_DEPTH := 1.0
const WEIGHT_WANDER := 0.8
## Pull of the hook on a fish swimming to it: a little above wall and rock avoidance, so it still goes around rocks.
const WEIGHT_BITE := 4.0

var count: int = 0
var species: Array[FishSpecies] = []
var species_of := PackedInt32Array()
var positions := PackedVector3Array()
var velocities := PackedVector3Array()
var orientations: Array[Quaternion] = []
var phases := PackedFloat32Array()
var states := PackedInt32Array()
var variation := PackedFloat32Array()
var targets := PackedVector3Array()
## SWIMMING (1) in the water, BEING_CAUGHT (2) while pulled toward the boat, GONE (0) once caught
## (waiting to respawn). Only SWIMMING fish steer, flock, get picked or get selected.
var alive := PackedByteArray()
## Visual size factor per fish: 1 normally, shrinking to 0 as a fish reaches the boat.
var scales := PackedFloat32Array()
## Ocean-local point that fish being caught are pulled to (the boat sets it every frame).
var catch_target := Vector3.ZERO
## Ocean-local position of the hook; fish in the BITING state swim to it (the fishing sets it every frame).
var hook_position := Vector3.ZERO
## Fish that were placed by the hard limits instead of by steering.
var hard_corrections: int = 0
## Fish that left through the downstream wall and came back at the upstream one (the water flowing past the cube).
var recycled_count: int = 0

var _desired := PackedVector3Array()
var _respawn_timers := PackedFloat32Array()
var _catch_from := PackedVector3Array()
var _catch_time := PackedFloat32Array()
var _catch_duration := PackedFloat32Array()
var _spawn_age := PackedFloat32Array()
var _timers := PackedFloat32Array()
var _wander_yaw := PackedFloat32Array()
var _wander_pitch := PackedFloat32Array()
var _last_interest := PackedInt32Array()
var _school_centers: Array[Vector3] = []
## How fast the scenery moves through the cube (ocean-local XZ, units per second).
var _flow := Vector2.ZERO
## How open each wall is, 0..1: -X, +X, -Z, +Z.
var _open := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
var _rng := RandomNumberGenerator.new()
var _decision_credit: float = 0.0
var _decision_cursor: int = 0
## Callable(Vector2) -> float : seabed height at an ocean XZ point.
var _terrain_height: Callable
## Callable(Vector2) -> float : ABSOLUTE ocean-local Y of the animated water top.
var _surface_height: Callable
var _habitat: FishHabitat
var _minimum_surface_y := -INF
var _last_center: Vector2
var _obstacle_centers := PackedVector3Array()
var _obstacle_radii := PackedFloat32Array()
var _interest: Array[Vector4] = []


# Wildlife crosses the cube in ocean-local space and never enters the catch pool.
var visitors: Array[FishSpecies] = []
var visitor_index: int = -1
var visitor_position := Vector3.ZERO
var visitor_direction := Vector3.RIGHT
var visitor_scale: float = 0.0
var visitor_phase: float = 0.0
var _visit_rng := RandomNumberGenerator.new()
var _visit_wait: float
var _visit_interval: Vector2
var _last_visit: int = -1


func setup_visitors(kinds: Array[FishSpecies], delay: float, interval: Vector2, seed_value: int) -> void:
	visitors = kinds
	_visit_wait = delay
	_visit_interval = interval
	_visit_rng.seed = seed_value
	visitor_index = -1
	_last_visit = -1


func _step_visitor(delta: float) -> void:
	if visitors.is_empty():
		return
	var edge := OceanBounds.SIZE.x * 0.5
	if visitor_index < 0:
		_visit_wait -= delta
		if _visit_wait > 0.0:
			return
		visitor_index = _visit_rng.randi_range(0, visitors.size() - 1)
		if visitor_index == _last_visit:
			visitor_index = (visitor_index + 1) % visitors.size()
		_last_visit = visitor_index
		var kind := visitors[visitor_index]
		visitor_direction = Vector3.RIGHT.rotated(Vector3.UP, _visit_rng.randi_range(0, 3) * PI * 0.5)
		visitor_position = -visitor_direction * edge + visitor_direction.cross(Vector3.UP) * _visit_rng.randf_range(-1.0, 1.0)
		visitor_position.y = _visit_rng.randf_range(kind.depth_min, kind.depth_max)
		visitor_phase = 0.0
	var sp := visitors[visitor_index]
	visitor_position += visitor_direction * sp.cruise_speed * delta
	visitor_phase += sp.tail_frequency * delta
	var clearance := edge - maxf(absf(visitor_position.x), absf(visitor_position.z))
	if _terrain_height.is_valid():
		# Large visitors leave at the reef edge just as they do at the cube walls.
		var probe := visitor_position
		for sample: int in 5:
			if _terrain_height.call(Vector2(probe.x, probe.z)) > probe.y - sp.get_half_height():
				clearance = minf(clearance, sample * sp.body_length * 0.16)
				break
			probe += visitor_direction * sp.body_length * 0.16
	visitor_scale = clampf(clearance / (sp.body_length * 0.55), 0.0, 1.0)
	if clearance <= 0.0 and delta > 0.0:
		visitor_index = -1
		_visit_wait = _visit_rng.randf_range(_visit_interval.x, _visit_interval.y)


func setup(
	species_list: Array[FishSpecies],
	habitat: FishHabitat,
	surface_height: Callable,
	random_seed: int,
) -> void:
	species = species_list
	_habitat = habitat
	_last_center = habitat.center
	_terrain_height = habitat.terrain_height
	_surface_height = surface_height
	_obstacle_centers = habitat.obstacle_centers
	_obstacle_radii = habitat.obstacle_radii
	_interest = habitat.points_of_interest
	_rng.seed = random_seed
	_spawn()


## Each school tracks its own previous center. A restored position is the spawn origin.
func _follow_scenery(delta: float) -> void:
	var shift := _last_center - _habitat.center
	_last_center = _habitat.center
	_flow = shift / delta if delta > 0.0 else Vector2.ZERO
	if shift == Vector2.ZERO:
		return
	var carry := Vector3(shift.x, 0.0, shift.y)
	if visitor_index >= 0:
		visitor_position += carry
	for i: int in count:
		if states[i] == State.INVESTIGATE:
			targets[i] += carry
		if alive[i] == SWIMMING and states[i] != State.BITING:
			positions[i] += carry


## Total number of fish of species [param species_index] and the index of its first fish.
func get_species_range(species_index: int) -> Vector2i:
	var first := 0
	for i: int in species_index:
		first += species[i].count
	return Vector2i(first, species[species_index].count)


## A guaranteed surface bound applies only to this step. Unknown surfaces always sample.
func step(delta: float, minimum_surface_y: float = -INF) -> void:
	_minimum_surface_y = minimum_surface_y
	var dt := minf(delta, MAX_STEP)
	_follow_scenery(delta)
	_step_visitor(delta)
	_update_walls(dt)
	_decision_credit += float(count) * TICK_RATE * dt
	while _decision_credit >= 1.0:
		_decision_credit -= 1.0
		if _decision_cursor == 0:
			_update_school_centers()
		_decide_fish(_decision_cursor, 1.0 / TICK_RATE)
		_decision_cursor = (_decision_cursor + 1) % count
	_integrate(dt)
	_update_catches(dt)
	_update_respawns(dt)


## Lowest and highest allowed Y for fish [param index] at its current XZ.
func get_vertical_limits(index: int, xz: Vector2) -> Vector2:
	return _vertical_limits(index, xz, INF)


## Steering only needs the exact ceiling when it can exert a force.
func _vertical_limits(index: int, xz: Vector2, steering_y: float) -> Vector2:
	var half_height := species[species_of[index]].get_half_height()
	var clearance := species[species_of[index]].terrain_clearance
	var floor_y := maxf(BOUNDS_MIN.y, _terrain_height.call(xz) + clearance + half_height)
	var lowest := Vector2(floor_y, minf(BOUNDS_MAX.y, _minimum_surface_y - SURFACE_CLEARANCE - half_height))
	if lowest.y - steering_y >= VERTICAL_MARGIN:
		return lowest
	var ceiling_y := minf(BOUNDS_MAX.y, _surface_height.call(xz) - SURFACE_CLEARANCE - half_height)
	return Vector2(floor_y, ceiling_y)


# ---------------------------------------------------------------- spawning

func _spawn() -> void:
	count = 0
	for s: FishSpecies in species:
		count += s.count
	positions.resize(count)
	velocities.resize(count)
	_desired.resize(count)
	phases.resize(count)
	states.resize(count)
	variation.resize(count)
	targets.resize(count)
	alive.resize(count)
	scales.resize(count)
	_catch_from.resize(count)
	_catch_time.resize(count)
	_catch_duration.resize(count)
	_spawn_age.resize(count)
	_respawn_timers.resize(count)
	species_of.resize(count)
	_timers.resize(count)
	_wander_yaw.resize(count)
	_wander_pitch.resize(count)
	_last_interest.resize(count)
	orientations.resize(count)
	_school_centers.resize(species.size())

	var index := 0
	for species_index: int in species.size():
		var sp := species[species_index]
		var school_center := _random_point_in_band(sp, 0.45)
		_school_centers[species_index] = school_center
		for _k: int in sp.count:
			var point := school_center + _random_unit() * 0.28 if sp.behavior == FishSpecies.Behavior.SCHOOL else _random_point_in_band(sp, 0.2)
			for _attempt: int in 20:
				if _is_free(point, sp):
					break
				point = _random_point_in_band(sp, 0.2)
			_init_fish(index, species_index, point)
			index += 1


## Gives fish [param index] a fresh body and behavior state at [param point] and marks it alive.
## The order of the random draws is part of the seeded spawn, so do not reorder them.
func _init_fish(index: int, species_index: int, point: Vector3) -> void:
	var sp := species[species_index]
	positions[index] = _clamp_to_bounds(point, index, species_index)
	var yaw := _rng.randf() * TAU
	var heading := Vector3(-sin(yaw), 0.0, -cos(yaw))
	velocities[index] = heading * sp.cruise_speed * 0.8
	_desired[index] = velocities[index]
	orientations[index] = Quaternion(Basis.looking_at(heading, Vector3.UP))
	phases[index] = _rng.randf() * TAU
	variation[index] = _rng.randf()
	species_of[index] = species_index
	_wander_yaw[index] = yaw
	_wander_pitch[index] = 0.0
	_last_interest[index] = -1
	_timers[index] = _rng.randf_range(2.0, 8.0)
	alive[index] = SWIMMING
	scales[index] = 1.0
	_spawn_age[index] = SWIM_IN_SECONDS
	_respawn_timers[index] = 0.0
	_reset_behavior_state(index, sp)


## Sets the behavior state a fish of this species starts with (also used when it lets go of the hook).
func _reset_behavior_state(index: int, sp: FishSpecies) -> void:
	match sp.behavior:
		FishSpecies.Behavior.SCHOOL:
			states[index] = State.SCHOOL
		FishSpecies.Behavior.ROAM:
			states[index] = State.ROAM
		FishSpecies.Behavior.EXPLORE:
			states[index] = State.INVESTIGATE
			_pick_target(index, sp)


# ---------------------------------------------------------------- hook

## Makes swimming fish [param index] leave its school and swim to [member hook_position] at top
## speed. Returns false if it is not free to do so.
func begin_approach(index: int) -> bool:
	if index < 0 or index >= count or alive[index] != SWIMMING or states[index] == State.BITING:
		return false
	states[index] = State.BITING
	return true


## Sends a fish that was swimming to the hook back to its normal behavior.
func end_approach(index: int) -> void:
	if index >= 0 and index < count and alive[index] == SWIMMING and states[index] == State.BITING:
		_reset_behavior_state(index, species[species_of[index]])


## Index of the swimming fish closest to [param point] within [param max_distance], or -1.
## Fish already swimming to the hook are not considered.
func nearest_free_fish(point: Vector3, max_distance: float) -> int:
	var best := -1
	var best_distance := max_distance
	for i: int in count:
		if alive[i] != SWIMMING or states[i] == State.BITING:
			continue
		var distance := positions[i].distance_to(point)
		if distance <= best_distance:
			best_distance = distance
			best = i
	return best


# ---------------------------------------------------------------- catching

## Number of fish swimming freely (not caught and not being pulled toward the boat).
func get_alive_count() -> int:
	var total := 0
	for i: int in count:
		if alive[i] == SWIMMING:
			total += 1
	return total


## Number of fish currently being pulled toward the boat.
func get_catching_count() -> int:
	var total := 0
	for i: int in count:
		if alive[i] == BEING_CAUGHT:
			total += 1
	return total


## Index of a uniformly random swimming fish drawn with [param rng], or -1 when none is free.
func random_alive_index(rng: RandomNumberGenerator) -> int:
	var alive_count := get_alive_count()
	if alive_count == 0:
		return -1
	var skip := rng.randi() % alive_count
	for i: int in count:
		if alive[i] == SWIMMING:
			if skip == 0:
				return i
			skip -= 1
	return -1


## Hooks swimming fish [param index]: for [param duration] seconds it is pulled toward
## [member catch_target] (thrashing, shrinking), then [signal catch_completed] fires and the fish
## stays gone for [param respawn_delay] more seconds before it comes back at a random free spot.
## Returns false if the fish was not swimming. The arrays keep their size, so the renderer's
## instance count never changes.
func begin_catch(index: int, respawn_delay: float, duration: float = DEFAULT_CATCH_DURATION) -> bool:
	if index < 0 or index >= count or alive[index] != SWIMMING:
		return false
	alive[index] = BEING_CAUGHT
	velocities[index] = Vector3.ZERO
	_catch_from[index] = positions[index]
	_catch_time[index] = 0.0
	_catch_duration[index] = maxf(duration, 0.05)
	_respawn_timers[index] = maxf(respawn_delay, 0.0)
	return true


## Instant version of [method begin_catch]: the fish is gone at once, with no animation and no
## [signal catch_completed]. Returns false if it was already gone.
func catch_fish(index: int, respawn_delay: float) -> bool:
	if index < 0 or index >= count or alive[index] == GONE:
		return false
	alive[index] = GONE
	velocities[index] = Vector3.ZERO
	_respawn_timers[index] = maxf(respawn_delay, 0.0)
	return true


## Moves every fish that is being caught along its path to the boat. The animation drives the
## position directly, so these fish never go through steering or the hard limits.
func _update_catches(dt: float) -> void:
	for i: int in count:
		if alive[i] != BEING_CAUGHT:
			continue
		_catch_time[i] += dt
		var t := clampf(_catch_time[i] / _catch_duration[i], 0.0, 1.0)
		var eased := t * t * (3.0 - 2.0 * t)

		var to_target := catch_target - positions[i]
		var direction := to_target.normalized() if to_target.length_squared() > 0.0001 else orientations[i] * Vector3.FORWARD
		var side := direction.cross(Vector3.UP)
		side = side.normalized() if side.length_squared() > 0.0001 else Vector3.RIGHT
		positions[i] = _catch_from[i].lerp(catch_target, eased) + side * sin(t * TAU * 2.5) * CATCH_WOBBLE * (1.0 - eased)

		# Face the boat and thrash around the swimming axis; the body turns over a few frames, not instantly.
		var up := Vector3.UP if absf(direction.y) < 0.95 else Vector3.RIGHT
		var roll := Quaternion(Vector3(0.0, 0.0, 1.0), sin(t * 22.0) * 0.7 * (1.0 - t))
		var weight := 1.0 - exp(-10.0 * dt)
		orientations[i] = orientations[i].slerp(Quaternion(Basis.looking_at(direction, up)) * roll, weight)
		phases[i] = fposmod(phases[i] + dt * species[species_of[i]].tail_frequency * 2.5, TAU)
		scales[i] = 1.0 - smoothstep(0.7, 1.0, t)

		if t >= 1.0:
			alive[i] = GONE
			scales[i] = 0.0
			catch_completed.emit(i)


func _update_respawns(dt: float) -> void:
	for i: int in count:
		if alive[i] != GONE:
			continue
		_respawn_timers[i] -= dt
		if _respawn_timers[i] <= 0.0:
			_respawn_fish(i)


## Brings a caught fish back at the edge of the ocean, heading inward, so it swims into view
## (growing from nothing over SWIM_IN_SECONDS) instead of popping up in the middle of the water.
func _respawn_fish(i: int, forced_edge: int = -1) -> void:
	var species_index := species_of[i]
	var sp := species[species_index]
	var point := Vector3.ZERO
	var inward := Vector3.RIGHT
	for _attempt: int in 20:
		var band := _random_point_in_band(sp, 0.2)
		var drawn := _rng.randi() % 4
		# If an entire incoming edge is rock, search the other edges too.
		match drawn if forced_edge < 0 or _attempt >= 10 else forced_edge:
			0:
				point = Vector3(BOUNDS_MIN.x + EDGE_INSET, band.y, band.z)
				inward = Vector3.RIGHT
			1:
				point = Vector3(BOUNDS_MAX.x - EDGE_INSET, band.y, band.z)
				inward = Vector3.LEFT
			2:
				point = Vector3(band.x, band.y, BOUNDS_MIN.z + EDGE_INSET)
				inward = Vector3.BACK
			_:
				point = Vector3(band.x, band.y, BOUNDS_MAX.z - EDGE_INSET)
				inward = Vector3.FORWARD
		if _is_free(point, sp):
			break
	_init_fish(i, species_index, point)
	velocities[i] = inward * sp.cruise_speed
	_desired[i] = velocities[i]
	orientations[i] = Quaternion(Basis.looking_at(inward, Vector3.UP))
	_wander_yaw[i] = atan2(-inward.x, -inward.z)
	scales[i] = 0.0
	_spawn_age[i] = 0.0


func _random_unit() -> Vector3:
	var v := Vector3(_rng.randfn(), _rng.randfn(), _rng.randfn())
	return v.normalized() if v.length_squared() > 0.0001 else Vector3.RIGHT


func _random_point_in_band(sp: FishSpecies, inset: float) -> Vector3:
	var y_low := maxf(sp.depth_min, BOUNDS_MIN.y)
	var y_high := minf(sp.depth_max, BOUNDS_MAX.y - 0.3)
	return Vector3(
		_rng.randf_range(BOUNDS_MIN.x + inset, BOUNDS_MAX.x - inset),
		_rng.randf_range(y_low, y_high),
		_rng.randf_range(BOUNDS_MIN.z + inset, BOUNDS_MAX.z - inset),
	)


func _is_free(point: Vector3, sp: FishSpecies) -> bool:
	var margin := sp.body_length * 0.5 + OBSTACLE_PADDING
	if _terrain_height.call(Vector2(point.x, point.z)) + margin > point.y:
		return false
	for k: int in _obstacle_radii.size():
		if point.distance_to(_obstacle_centers[k]) < _obstacle_radii[k] + margin:
			return false
	return true


# ---------------------------------------------------------------- decisions

func _update_school_centers() -> void:
	for species_index: int in species.size():
		if species[species_index].behavior != FishSpecies.Behavior.SCHOOL:
			continue
		var range_info := get_species_range(species_index)
		var sum := Vector3.ZERO
		var living := 0
		for i: int in range(range_info.x, range_info.x + range_info.y):
			if alive[i] == SWIMMING:
				sum += positions[i]
				living += 1
		if living > 0:
			_school_centers[species_index] = sum / float(living)


func _decide_fish(i: int, dt: float) -> void:
	if alive[i] != SWIMMING:
		return
	var sp := species[species_of[i]]
	var position := positions[i]
	var velocity := velocities[i]
	var heading := velocity.normalized() if velocity.length_squared() > 0.0001 else orientations[i] * Vector3.FORWARD

	var biting := states[i] == State.BITING
	if not biting:
		_update_state(i, sp, dt)

	var steer := Vector3.ZERO
	steer += _boundary_force(i, position, heading, sp) * WEIGHT_BOUNDARY
	steer += _obstacle_force(position, sp) * WEIGHT_OBSTACLE
	steer += _separation_force(i, position, sp) * WEIGHT_SEPARATION
	if not biting:
		steer += _depth_force(position, sp) * WEIGHT_DEPTH

	var speed_scale := 1.0
	var wander_weight := WEIGHT_WANDER
	if states[i] == State.SCHOOL:
		steer += _school_force(i, position, sp)
	elif states[i] == State.INVESTIGATE:
		var to_target := targets[i] - position
		var distance := to_target.length()
		if distance > 0.001:
			steer += to_target / distance * WEIGHT_TARGET
		if distance < 0.45:
			speed_scale = clampf(distance / 0.45, 0.25, 1.0)
		wander_weight = 0.3
	elif states[i] == State.REST:
		speed_scale = 0.2
		wander_weight = 0.5
	elif biting:
		var to_hook := hook_position - position
		var hook_distance := to_hook.length()
		if hook_distance > 0.001:
			steer += to_hook / hook_distance * WEIGHT_BITE
		speed_scale = sp.max_speed / sp.cruise_speed * 0.95
		wander_weight = 0.05
	steer += _wander_force(i, heading, sp, dt) * wander_weight

	var direction := heading
	if steer.length_squared() > 0.0001:
		direction = steer.normalized()
	# Keep fish mostly level: limit the climb/dive angle.
	direction.y = clampf(direction.y, -0.6, 0.6)
	direction = direction.normalized()
	_desired[i] = direction * sp.cruise_speed * speed_scale * (0.9 + 0.2 * variation[i])


func _update_state(i: int, sp: FishSpecies, dt: float) -> void:
	_timers[i] -= dt
	match sp.behavior:
		FishSpecies.Behavior.ROAM:
			if _timers[i] <= 0.0:
				if states[i] == State.ROAM and _rng.randf() < 0.25:
					states[i] = State.REST
					_timers[i] = _rng.randf_range(2.0, 4.0)
				else:
					states[i] = State.ROAM
					_timers[i] = _rng.randf_range(6.0, 12.0)
		FishSpecies.Behavior.EXPLORE:
			if states[i] == State.INVESTIGATE:
				var arrived := positions[i].distance_to(targets[i]) < 0.2
				if arrived:
					states[i] = State.REST
					_timers[i] = _rng.randf_range(2.5, 5.0)
				elif _timers[i] <= 0.0:
					_pick_target(i, sp)
			elif _timers[i] <= 0.0:
				states[i] = State.INVESTIGATE
				_pick_target(i, sp)


## Chooses a spot near a rock or coral (not the same one twice in a row).
func _pick_target(i: int, sp: FishSpecies) -> void:
	_timers[i] = _rng.randf_range(10.0, 14.0)
	if _interest.is_empty():
		targets[i] = _random_point_in_band(sp, 0.4)
		return
	var choice := _rng.randi() % _interest.size()
	if choice == _last_interest[i] and _interest.size() > 1:
		choice = (choice + 1) % _interest.size()
	var angle := _rng.randf() * TAU
	var rise := _rng.randf_range(-0.15, 0.35)
	# On a cliff the far side of a colony can be inside solid rock. Search
	# around its perimeter for open water within the species' swimming band.
	for attempt: int in mini(4, _interest.size()):
		var index := (choice + attempt) % _interest.size()
		var spot := _interest[index]
		for side: int in 8:
			var direction := Vector2.from_angle(angle + side * TAU / 8.0)
			var xz := Vector2(spot.x, spot.z) + direction * (spot.w + 0.32)
			if absf(xz.x) > BOUNDS_MAX.x - WALL_MARGIN or absf(xz.y) > BOUNDS_MAX.z - WALL_MARGIN:
				continue
			var limits := get_vertical_limits(i, xz)
			var low := maxf(limits.x + VERTICAL_MARGIN, sp.depth_min)
			var high := minf(limits.y - VERTICAL_MARGIN, sp.depth_max)
			if low > high:
				continue
			var target := Vector3(xz.x, clampf(spot.y + rise, low, high), xz.y)
			if _is_free(target, sp):
				_last_interest[i] = index
				targets[i] = target
				return
	# Retry while roaming instead of counting an inaccessible reef as a visit.
	states[i] = State.ROAM
	_timers[i] = 1.0


# ---------------------------------------------------------------- steering terms

func _boundary_force(i: int, position: Vector3, heading: Vector3, sp: FishSpecies) -> Vector3:
	var force := Vector3.ZERO
	var half_length := sp.body_length * 0.5
	var low_x := BOUNDS_MIN.x + half_length * 0.5
	var high_x := BOUNDS_MAX.x - half_length * 0.5
	var low_z := BOUNDS_MIN.z + half_length * 0.5
	var high_z := BOUNDS_MAX.z - half_length * 0.5
	force.x = _wall_push(position.x - low_x, high_x - position.x, WALL_MARGIN, _open[0], _open[1])
	force.z = _wall_push(position.z - low_z, high_z - position.z, WALL_MARGIN, _open[2], _open[3])

	# Seabed and water top, with a lookahead so fish turn before a rising bottom reaches them.
	var here := Vector2(position.x, position.z)
	var ahead := here + Vector2(heading.x, heading.z) * 0.4
	var limits_here := _vertical_limits(i, here, position.y)
	var limits_ahead := _vertical_limits(i, ahead, position.y)
	# Turn across steep contours before a rising reef closes the water column.
	if maxf(limits_here.x, limits_ahead.x) > position.y - 0.55:
		var probe := here.lerp(ahead, 0.5)
		var dx := Vector2(0.24, 0.0)
		var dz := Vector2(0.0, 0.24)
		var downhill := Vector3(
			_terrain_height.call(probe - dx) - _terrain_height.call(probe + dx), 0.0,
			_terrain_height.call(probe - dz) - _terrain_height.call(probe + dz))
		# Do not let a diagonal slope steer a school into a closed side wall.
		if downhill.x * force.x < 0.0:
			downhill.x *= 1.0 - minf(absf(force.x), 1.0)
		if downhill.z * force.z < 0.0:
			downhill.z *= 1.0 - minf(absf(force.z), 1.0)
		force += downhill.limit_length(1.0) * 2.0
	var floor_y := maxf(limits_here.x, limits_ahead.x)
	var ceiling_y := minf(limits_here.y, limits_ahead.y)
	force.y = _wall_push(position.y - floor_y, ceiling_y - position.y, VERTICAL_MARGIN)
	return force


## Inward push that grows as a wall gets closer than [param margin]; zero beyond it.
## A wall that is open (the water flows through it) pushes less.
func _wall_push(distance_to_low: float, distance_to_high: float, margin: float, open_low: float = 0.0, open_high: float = 0.0) -> float:
	var push := 0.0
	if distance_to_low < margin:
		push += pow(clampf(1.0 - distance_to_low / margin, 0.0, 2.0), 2.0) * (1.0 - OPEN_PUSH_REDUCTION * open_low)
	if distance_to_high < margin:
		push -= pow(clampf(1.0 - distance_to_high / margin, 0.0, 2.0), 2.0) * (1.0 - OPEN_PUSH_REDUCTION * open_high)
	return push


func _obstacle_force(position: Vector3, sp: FishSpecies) -> Vector3:
	var force := Vector3.ZERO
	var reach := sp.body_length * 0.4 + OBSTACLE_PADDING
	for k: int in _obstacle_radii.size():
		var away := position - _obstacle_centers[k]
		var distance := away.length()
		var surface_gap := distance - _obstacle_radii[k] - reach
		if surface_gap < OBSTACLE_FALLOFF and distance > 0.0001:
			var strength := clampf(1.0 - surface_gap / OBSTACLE_FALLOFF, 0.0, 2.0)
			force += away / distance * strength * strength
	return force


func _separation_force(i: int, position: Vector3, sp: FishSpecies) -> Vector3:
	var force := Vector3.ZERO
	for j: int in count:
		if j == i or alive[j] != SWIMMING:
			continue
		var away := position - positions[j]
		var distance := away.length()
		var radius := maxf(sp.separation_radius, species[species_of[j]].separation_radius)
		if distance < radius and distance > 0.0001:
			force += away / distance * (1.0 - distance / radius)
	return force


func _school_force(i: int, position: Vector3, sp: FishSpecies) -> Vector3:
	var alignment := Vector3.ZERO
	var centroid := Vector3.ZERO
	var neighbors := 0
	for j: int in count:
		if j == i or species_of[j] != species_of[i] or alive[j] != SWIMMING:
			continue
		if position.distance_to(positions[j]) < sp.neighbor_radius:
			if velocities[j].length_squared() > 0.0001:
				alignment += velocities[j].normalized()
			centroid += positions[j]
			neighbors += 1
	var force := Vector3.ZERO
	if neighbors > 0:
		if alignment.length_squared() > 0.0001:
			force += alignment.normalized() * WEIGHT_ALIGNMENT
		var to_centroid := centroid / float(neighbors) - position
		force += to_centroid.limit_length(sp.neighbor_radius) / sp.neighbor_radius * WEIGHT_COHESION
	else:
		# Lost the school: head back to it.
		var to_center := _school_centers[species_of[i]] - position
		if to_center.length_squared() > 0.0001:
			force += to_center.normalized() * WEIGHT_COHESION * 1.5
	return force


func _depth_force(position: Vector3, sp: FishSpecies) -> Vector3:
	var force := Vector3.ZERO
	if position.y < sp.depth_min:
		force.y = clampf((sp.depth_min - position.y) / 0.5, 0.0, 1.0)
	elif position.y > sp.depth_max:
		force.y = -clampf((position.y - sp.depth_max) / 0.5, 0.0, 1.0)
	return force


## Smooth random walk of a preferred direction; pulled toward the real heading so it never runs away.
func _wander_force(i: int, heading: Vector3, sp: FishSpecies, dt: float) -> Vector3:
	var heading_yaw := atan2(-heading.x, -heading.z)
	var yaw := lerp_angle(_wander_yaw[i], heading_yaw, 0.15)
	yaw += _rng.randf_range(-1.0, 1.0) * sp.wander_rate * dt * 2.0
	_wander_yaw[i] = yaw
	var pitch := clampf(_wander_pitch[i] * 0.9 + _rng.randf_range(-1.0, 1.0) * 0.1, -0.3, 0.3)
	_wander_pitch[i] = pitch
	return Vector3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))


# ---------------------------------------------------------------- integration

func _integrate(dt: float) -> void:
	for i: int in count:
		if alive[i] != SWIMMING:
			continue
		var grow := 1.0
		if _spawn_age[i] < SWIM_IN_SECONDS:
			_spawn_age[i] += dt
			grow = smoothstep(0.0, 1.0, minf(_spawn_age[i] / SWIM_IN_SECONDS, 1.0))
		scales[i] = grow * _leave_factor(positions[i])
		var sp := species[species_of[i]]
		var velocity := velocities[i]
		var change := _desired[i] - velocity
		var limit := sp.max_acceleration * dt
		if change.length() > limit:
			change = change.normalized() * limit
		velocity += change
		var speed := velocity.length()
		if speed > sp.max_speed:
			velocity *= sp.max_speed / speed
			speed = sp.max_speed
		velocities[i] = velocity

		var moved := positions[i] + velocity * dt
		if states[i] != State.BITING:
			var edge := _left_through_wall(moved)
			if edge >= 0:
				# Out through the downstream wall: back in through the opposite one, tiny, growing as it swims in.
				recycled_count += 1
				_respawn_fish(i, edge ^ 1)
				continue
		positions[i] = _enforce_hard_limits(i, moved)

		if speed > 0.02:
			var target := Quaternion(Basis.looking_at(velocity / speed, Vector3.UP))
			var weight := 1.0 - exp(-sp.turn_response * dt)
			var angle := orientations[i].angle_to(target)
			if angle > 0.0001:
				weight = minf(weight, MAX_TURN_RATE * dt / angle)
			orientations[i] = orientations[i].slerp(target, weight)
		phases[i] = fposmod(phases[i] + dt * sp.tail_frequency * (0.4 + 0.8 * speed / sp.cruise_speed), TAU)


## Opens the walls the scenery flows toward and closes the others (smoothly, so a stopping boat does not
## make fish pop).
func _update_walls(dt: float) -> void:
	var targets_open := [
		clampf(-_flow.x / FLOW_FULL, 0.0, 1.0), clampf(_flow.x / FLOW_FULL, 0.0, 1.0),
		clampf(-_flow.y / FLOW_FULL, 0.0, 1.0), clampf(_flow.y / FLOW_FULL, 0.0, 1.0),
	]
	var weight := 1.0 - exp(-FLOW_RESPONSE * dt)
	for k: int in 4:
		_open[k] = lerpf(_open[k], targets_open[k], weight)


## 1 in the middle of the water, falling to 0 at an open wall: fish shrink as they leave through it.
func _leave_factor(point: Vector3) -> float:
	var factor := 1.0
	factor = minf(factor, lerpf(1.0, clampf((point.x - BOUNDS_MIN.x) / LEAVE_DISTANCE, 0.0, 1.0), _open[0]))
	factor = minf(factor, lerpf(1.0, clampf((BOUNDS_MAX.x - point.x) / LEAVE_DISTANCE, 0.0, 1.0), _open[1]))
	factor = minf(factor, lerpf(1.0, clampf((point.z - BOUNDS_MIN.z) / LEAVE_DISTANCE, 0.0, 1.0), _open[2]))
	factor = minf(factor, lerpf(1.0, clampf((BOUNDS_MAX.z - point.z) / LEAVE_DISTANCE, 0.0, 1.0), _open[3]))
	return smoothstep(0.0, 1.0, factor)


## The index (0 = -X, 1 = +X, 2 = -Z, 3 = +Z) of an open wall that [param point] has reached, or -1.
func _left_through_wall(point: Vector3) -> int:
	if _open[0] > 0.5 and point.x <= BOUNDS_MIN.x + 0.02:
		return 0
	if _open[1] > 0.5 and point.x >= BOUNDS_MAX.x - 0.02:
		return 1
	if _open[2] > 0.5 and point.z <= BOUNDS_MIN.z + 0.02:
		return 2
	if _open[3] > 0.5 and point.z >= BOUNDS_MAX.z - 0.02:
		return 3
	return -1


## Last resort after steering: clamp into the bounds, above the seabed, below the water top,
## and out of obstacles. Each use is counted in [member hard_corrections].
func _enforce_hard_limits(i: int, point: Vector3) -> Vector3:
	var sp := species[species_of[i]]
	var corrected := _clamp_to_bounds(point, i, species_of[i])
	var half_height := sp.get_half_height()
	var xz := Vector2(corrected.x, corrected.z)
	var floor_y: float = _terrain_height.call(xz) + HARD_FLOOR_CLEARANCE + half_height
	var ceiling_y := _minimum_surface_y - HARD_SURFACE_CLEARANCE - half_height
	# A rising floor can push even a deep fish up to the surface.
	if maxf(corrected.y, floor_y) > ceiling_y:
		ceiling_y = _surface_height.call(xz) - HARD_SURFACE_CLEARANCE - half_height
	# A sliding cliff can close the water column at a wall. Re-enter from open water.
	if floor_y > minf(BOUNDS_MAX.y, ceiling_y):
		_respawn_fish(i)
		return positions[i]
	corrected.y = clampf(corrected.y, floor_y, ceiling_y)
	for k: int in _obstacle_radii.size():
		var center := _obstacle_centers[k]
		var away := corrected - center
		var minimum := _obstacle_radii[k] + half_height
		if away.length_squared() < minimum * minimum:
			var direction := away.normalized() if away.length_squared() > 0.000001 else Vector3.UP
			corrected = center + direction * minimum
	if not corrected.is_equal_approx(point):
		hard_corrections += 1
	return corrected


func _clamp_to_bounds(point: Vector3, _index: int, _species_index: int) -> Vector3:
	return Vector3(
		clampf(point.x, BOUNDS_MIN.x, BOUNDS_MAX.x),
		clampf(point.y, BOUNDS_MIN.y, BOUNDS_MAX.y),
		clampf(point.z, BOUNDS_MIN.z, BOUNDS_MAX.z),
	)
