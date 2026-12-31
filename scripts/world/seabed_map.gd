class_name SeabedMap
extends RefCounted
## The procedural reef world as DATA: a tileable height map and the props standing on it. Pure
## (no nodes, no rendering): the GPU terrain shader reads [method create_height_image], the CPU
## reads [method height_at] from the same numbers, so the two can never disagree.
##
## World space: ocean-local axes (X east, Z south, "north" is -Z), Y is the seabed height. The
## world repeats every [member SeabedSettings.period] units in X and Z. A boat at world position P
## sees the world point W at ocean-local XZ = W - P (wrapped), so the cube shows [P - 2, P + 2].
## Deterministic: the same [member SeabedSettings.world_seed] always gives the same world.

var settings: SeabedSettings
var size: int = 0
## Height in ocean-local Y, row-major (index = y * size + x); texel (x, y) is at world
## ((x + 0.5) / size * period, (y + 0.5) / size * period).
var heights := PackedFloat32Array()

var prop_kind := PackedInt32Array()
## World XZ inside [0, period).
var prop_position := PackedVector2Array()
## Growth axis and yaw are baked once, including for the repeating map seam.
var prop_basis: Array[Basis] = []
var prop_spacing := PackedFloat32Array()
var floor_prop_count: int = 0
## Scale factor from [member SeabedPropKind.scale_range].
var prop_scale := PackedFloat32Array()
## Terrain height under the prop (it stands on it).
var prop_ground := PackedFloat32Array()
var prop_variation := PackedFloat32Array()

## Edge length of the cells of the prop lookup grid (the exact size is period / cells per side).
const GRID_CELL := 2.0
const NAVIGATION_LIMIT := OceanBounds.SURFACE_HEIGHT - OceanBounds.WAVE_MARGIN - BoatModel.HULL_LENGTH * 0.5

# Prop lookup grid over one period: prop indices per cell, so placement and the per-frame
# visibility query only look at the props that are near.
var _grid_size: int = 1
var _cell: float = 1.0
var _grid: Array[PackedInt32Array] = []
var _max_spacing: float = 0.0


func build(new_settings: SeabedSettings) -> void:
	settings = new_settings
	size = settings.texture_size
	_build_heights()
	_add_relief()
	for peak: Vector4 in settings.pinnacles:
		_raise_reef(peak)
	_place_props()


func get_period() -> float:
	return settings.period


func get_prop_count() -> int:
	return prop_kind.size()


## Seabed height at a world XZ point (bilinear, wraps). Matches the GPU's linear, repeating sample.
func height_at(world: Vector2) -> float:
	var period := settings.period
	var tx := world.x / period * size - 0.5
	var ty := world.y / period * size - 0.5
	var x0 := floori(tx)
	var y0 := floori(ty)
	var fx := tx - x0
	var fy := ty - y0
	var h00 := heights[_index(x0, y0)]
	var h10 := heights[_index(x0 + 1, y0)]
	var h01 := heights[_index(x0, y0 + 1)]
	var h11 := heights[_index(x0 + 1, y0 + 1)]
	return lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fy)


## The height map as a half-float image for the terrain shader (R = height in ocean units).
func create_height_image() -> Image:
	var image := Image.create(size, size, false, Image.FORMAT_RH)
	for y: int in size:
		for x: int in size:
			image.set_pixel(x, y, Color(heights[y * size + x], 0.0, 0.0))
	return image


## World delta [param delta] wrapped into [-period/2, period/2): the shortest way around the repeating world.
func wrap_delta(delta: Vector2) -> Vector2:
	var period := settings.period
	return delta - (delta / period).round() * period


## Props whose center is within [param half_extent] (square) of [param center]. Writes the prop
## index and its OCEAN-LOCAL XZ (the world delta to the center) into the output arrays, which are
## resized as needed, and returns how many there are.
func collect_visible(center: Vector2, half_extent: float, out_index: PackedInt32Array, out_local: PackedVector2Array) -> int:
	var count := 0
	var first_x := floori((center.x - half_extent) / _cell)
	var first_y := floori((center.y - half_extent) / _cell)
	var span_x := mini(floori((center.x + half_extent) / _cell) - first_x + 1, _grid_size)
	var span_y := mini(floori((center.y + half_extent) / _cell) - first_y + 1, _grid_size)
	for cy: int in span_y:
		for cx: int in span_x:
			var bucket := _grid[posmod(first_y + cy, _grid_size) * _grid_size + posmod(first_x + cx, _grid_size)]
			for i: int in bucket:
				var local := wrap_delta(prop_position[i] - center)
				if absf(local.x) > half_extent or absf(local.y) > half_extent:
					continue
				if count >= out_index.size():
					out_index.resize(count + 8)
					out_local.resize(count + 8)
				out_index[count] = i
				out_local[count] = local
				count += 1
	return count


func _index(x: int, y: int) -> int:
	return posmod(y, size) * size + posmod(x, size)


func _build_heights() -> void:
	# Tileable fBm of periodic value noise: every octave has a whole number of lattice cells per
	# period, so the map wraps seamlessly (Godot's FastNoiseLite has no 4D noise for a torus).
	var base_cells: int = maxi(2, roundi(settings.period / settings.feature_size))
	var octave_cells: Array[int] = []
	var tables: Array[PackedFloat32Array] = []
	var cells := base_cells
	for octave: int in settings.octaves:
		octave_cells.append(cells)
		var table := PackedFloat32Array()
		table.resize(cells * cells)
		for y: int in cells:
			for x: int in cells:
				table[y * cells + x] = _lattice(x, y, octave)
		tables.append(table)
		cells *= 2

	heights.resize(size * size)
	var low := INF
	var high := -INF
	var weights := PackedFloat32Array()
	for octave: int in settings.octaves:
		weights.append(pow(0.5, octave))
	for y: int in size:
		var v := float(y) / size
		for x: int in size:
			var u := float(x) / size
			var value := 0.0
			for octave: int in settings.octaves:
				var n: int = octave_cells[octave]
				var table: PackedFloat32Array = tables[octave]
				var px := u * n
				var py := v * n
				var x0 := floori(px)
				var y0 := floori(py)
				var fx := px - x0
				var fy := py - y0
				fx = fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0)
				fy = fy * fy * fy * (fy * (fy * 6.0 - 15.0) + 10.0)
				var x1 := (x0 + 1) % n
				var y1 := (y0 + 1) % n
				x0 = x0 % n
				y0 = y0 % n
				var top := lerpf(table[y0 * n + x0], table[y0 * n + x1], fx)
				var bottom := lerpf(table[y1 * n + x0], table[y1 * n + x1], fx)
				value += weights[octave] * lerpf(top, bottom, fy)
			heights[y * size + x] = value
			low = minf(low, value)
			high = maxf(high, value)

	# Stretch to the allowed band; a power curve makes flat sandy areas with a few real hills.
	var span := maxf(high - low, 0.0001)
	for i: int in heights.size():
		var t := (heights[i] - low) / span
		var reef := lerpf(settings.height_low, settings.height_high, pow(t, 1.35))
		# Two broad, periodic basins. Keep the starting reef at the origin intact.
		var uv := (Vector2(i % size, floori(float(i) / size)) + Vector2.ONE * 0.5) / size
		var basin := sin(TAU * uv.x) * sin(TAU * uv.y)
		heights[i] = reef - settings.basin_depth * smoothstep(0.35, 0.85, basin)


## Ridges, gullies and dunes on top of the broad hills. Everything is periodic, so the map still wraps.
## Rows are independent, so they run on the worker threads; the result does not depend on their order.
func _add_relief() -> void:
	var cells := maxi(2, roundi(settings.period / settings.ridge_size))
	var tables: Array[PackedFloat32Array] = []
	for channel: int in 7:
		tables.append(_noise_table(cells * 4 if channel == 4 else cells, 11 + channel))
	var rows: Array[PackedFloat32Array] = []
	rows.resize(size)
	# Each task replaces only its own element; `heights` is read-only until all have finished.
	var task := WorkerThreadPool.add_group_task(
		func(y: int) -> void: rows[y] = _relief_row(y, cells, tables), size, -1, true, "Seabed relief")
	WorkerThreadPool.wait_for_group_task_completion(task)
	var result := PackedFloat32Array()
	for row: PackedFloat32Array in rows:
		result.append_array(row)
	heights = result


func _relief_row(y: int, cells: int, tables: Array[PackedFloat32Array]) -> PackedFloat32Array:
	var row := heights.slice(y * size, (y + 1) * size)
	var dune_cycles := TAU * roundf(settings.period / 1.1)
	for x: int in size:
		var base := row[x]
		# Fade out over the basins: they stay open water.
		var shelf := smoothstep(settings.height_low - 0.3, settings.height_low, base)
		if shelf <= 0.0:
			continue
		var uv := (Vector2(x, y) + Vector2.ONE * 0.5) / size
		# Bend the lines so that crests wander instead of following the lattice.
		var bend := Vector2(_noise(uv, cells, tables[0]), _noise(uv, cells, tables[1])) * 0.35 / cells
		var line := 1.0 - absf(_noise(uv + bend, cells, tables[2])) * 2.2
		# Ridges come and go along their length: isolated outcrops, saddles and open sand.
		var strength := smoothstep(-0.35, 0.45, _noise(uv, cells, tables[3]))
		var ridge := smoothstep(0.0, 1.0, line) * strength
		ridge *= 1.0 + 0.25 * _noise(uv, cells * 4, tables[4])
		var gully := smoothstep(0.1, 0.7, _noise(uv + bend, cells, tables[5])) * (1.0 - ridge)
		var dune := sin(dune_cycles * (uv.x + uv.y) + 2.5 * _noise(uv, cells, tables[6])) * (1.0 - clampf(ridge * 2.0, 0.0, 1.0))
		var lifted := base + ridge * settings.ridge_height + dune * settings.dune_height - gully * settings.gully_depth
		row[x] = lerpf(base, maxf(lifted, settings.height_low), shelf)
	return row


func _noise_table(cells: int, channel: int) -> PackedFloat32Array:
	var table := PackedFloat32Array()
	table.resize(cells * cells)
	for y: int in cells:
		for x: int in cells:
			table[y * cells + x] = _lattice(x, y, channel)
	return table


## Smooth periodic value noise in [-1, 1] from a table of [param cells] x [param cells] lattice values.
func _noise(uv: Vector2, cells: int, table: PackedFloat32Array) -> float:
	var p := uv * cells
	var x := floori(p.x)
	var y := floori(p.y)
	var fx := smoothstep(0.0, 1.0, p.x - x)
	var fy := smoothstep(0.0, 1.0, p.y - y)
	var x0 := posmod(x, cells)
	var x1 := (x0 + 1) % cells
	var row0 := posmod(y, cells) * cells
	var row1 := posmod(y + 1, cells) * cells
	return lerpf(
		lerpf(table[row0 + x0], table[row0 + x1], fx),
		lerpf(table[row1 + x0], table[row1 + x1], fx), fy)


## Stamp just the texels around each summit. Wrap at both map seams.
func _raise_reef(peak: Vector4) -> void:
	if peak.z <= 0.0:
		return
	var pitch := settings.period / size
	var center := Vector2(peak.x, peak.y) / pitch
	var extent := ceili(peak.z * 1.3 / pitch)
	var summit := minf(peak.w, OceanBounds.SURFACE_HEIGHT + OceanBounds.PROP_HEADROOM)
	for y: int in range(floori(center.y) - extent, ceili(center.y) + extent):
		for x: int in range(floori(center.x) - extent, ceili(center.x) + extent):
			var d := (Vector2(x + 0.5, y + 0.5) - center) * pitch / peak.z
			var angle := d.angle()
			var r := d.length() * (1.0 + 0.11 * sin(3.0 * angle + peak.x) + 0.08 * cos(5.0 * angle + peak.y))
			if r >= 1.0:
				continue
			var index := _index(x, y)
			var rise := 1.0 - smoothstep(0.08, 1.0, r)
			# Alternating ledges break up the silhouette while keeping the slope continuous.
			rise += sin(rise * TAU * 3.0) * 0.042
			heights[index] = maxf(heights[index], lerpf(heights[index], summit, rise))


## Keep the hull and the fishing rod clear of breaking waves and rock.
func is_navigable(world: Vector2) -> bool:
	if height_at(world) >= NAVIGATION_LIMIT:
		return false
	for i: int in 12:
		var offset := Vector2.from_angle(TAU * i / 12.0) * BoatModel.ROD_TIP.x
		if height_at(world + offset) >= NAVIGATION_LIMIT:
			return false
	return true


func _place_props() -> void:
	prop_kind.clear()
	prop_position.clear()
	prop_basis.clear()
	prop_spacing.clear()
	prop_scale.clear()
	prop_ground.clear()
	prop_variation.clear()

	_grid_size = maxi(1, floori(settings.period / GRID_CELL))
	_cell = settings.period / float(_grid_size)
	_grid.clear()
	for _i: int in _grid_size * _grid_size:
		_grid.append(PackedInt32Array())
	_max_spacing = 0.0
	for kind: SeabedPropKind in settings.props:
		_max_spacing = maxf(_max_spacing, maxf(kind.spacing, kind.reef_spacing))

	var rng := RandomNumberGenerator.new()
	rng.seed = settings.world_seed
	for kind_index: int in settings.props.size():
		var kind := settings.props[kind_index]
		var placed := 0
		var attempts := 0
		while placed < kind.count_per_period and attempts < kind.count_per_period * 40:
			attempts += 1
			var candidate := Vector2(rng.randf(), rng.randf()) * settings.period
			var ground := height_at(candidate)
			if ground < kind.height_band.x or ground > kind.height_band.y:
				continue
			if not _has_room(candidate, kind.spacing):
				continue
			_add_prop(kind_index, candidate, ground, growth_axis(candidate, kind.slope_alignment), kind.spacing, kind.scale_range, rng)
			placed += 1

	floor_prop_count = get_prop_count()
	for peak: Vector4 in settings.pinnacles:
		_grow_reef(peak, rng)


func _add_prop(index: int, point: Vector2, ground: float, axis: Vector3, spacing: float, sizes: Vector2, rng: RandomNumberGenerator) -> void:
	_grid[_cell_index(point)].append(prop_kind.size())
	prop_kind.append(index)
	prop_position.append(point)
	var yaw := rng.randf() * TAU
	if settings.props[index].follow_contour and axis.y < 0.98:
		yaw = atan2(axis.x, axis.z) + (yaw - PI) * 0.12
	prop_basis.append(Basis(Quaternion(Vector3.UP, axis)) * Basis(Vector3.UP, yaw))
	prop_spacing.append(spacing)
	prop_scale.append(rng.randf_range(sizes.x, sizes.y))
	prop_ground.append(ground)
	prop_variation.append(rng.randf())


## Sample the same bilinear surface the GPU lifts. A partial tilt lets grasses bend
## toward the light while encrusting colonies follow the rock face.
func growth_axis(point: Vector2, alignment: float) -> Vector3:
	var step := settings.period / size * 0.5
	var dx := Vector2(step, 0)
	var dz := Vector2(0, step)
	var normal := Vector3(height_at(point - dx) - height_at(point + dx), 2.0 * step,
		height_at(point - dz) - height_at(point + dz)).normalized()
	return Vector3.UP.slerp(normal, alignment).normalized()


func _grow_reef(peak: Vector4, rng: RandomNumberGenerator) -> void:
	if peak.z <= 0.0:
		return
	var center := Vector2(peak.x, peak.y)
	var first := get_prop_count()
	for index: int in settings.props.size():
		var kind := settings.props[index]
		var placed := 0
		for attempt: int in kind.patches_per_peak * 24:
			if placed >= kind.patches_per_peak:
				break
			var offset := Vector2.from_angle(rng.randf() * TAU) * peak.z * rng.randf_range(0.12, 1.0)
			var point := (center + offset).posmod(settings.period)
			# Alternate new anchors with neighbors of existing ledges or colonies.
			# Try both sides of a ledge, then let the 3D spacing check reject overlaps.
			if get_prop_count() > first and attempt % 2 == 0:
				var parent := rng.randi_range(first, get_prop_count() - 1)
				var normal := prop_basis[parent].y
				var tangent := Vector2(normal.z, -normal.x).normalized()
				var side := 1.0 if rng.randf() > 0.5 else -1.0
				var distance := maxf(prop_spacing[parent], kind.reef_spacing)
				var step := tangent.rotated(rng.randf_range(-0.55, 0.55)) * side * distance * rng.randf_range(0.65, 1.08)
				point = (prop_position[parent] + step).posmod(settings.period)
			var ground := height_at(point)
			if ground < kind.reef_band.x or ground > kind.reef_band.y:
				continue
			if not _has_room(point, kind.reef_spacing, ground):
				continue
			var axis := growth_axis(point, kind.slope_alignment)
			_add_prop(index, point, ground, axis, kind.reef_spacing, kind.reef_scale, rng)
			placed += 1


func _cell_index(point: Vector2) -> int:
	return posmod(floori(point.y / _cell), _grid_size) * _grid_size + posmod(floori(point.x / _cell), _grid_size)


func _has_room(candidate: Vector2, spacing: float, ground: float = -INF) -> bool:
	var reach := mini(ceili(maxf(spacing, _max_spacing) / _cell), (_grid_size - 1) >> 1)
	var cx := floori(candidate.x / _cell)
	var cy := floori(candidate.y / _cell)
	for dy: int in range(-reach, reach + 1):
		for dx: int in range(-reach, reach + 1):
			for i: int in _grid[posmod(cy + dy, _grid_size) * _grid_size + posmod(cx + dx, _grid_size)]:
				var needed := maxf(spacing, prop_spacing[i])
				var dy_world := ground - prop_ground[i] if is_finite(ground) else 0.0
				if wrap_delta(prop_position[i] - candidate).length_squared() + dy_world * dy_world < needed * needed:
					return false
	return true


## Deterministic pseudo random value in [-1, 1] for a lattice point.
func _lattice(x: int, y: int, octave: int) -> float:
	var h: int = (x * 374761393 + y * 668265263 + octave * 1274126177 + settings.world_seed * 2246822519) & 0xFFFFFFFF
	h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
	h = h ^ (h >> 16)
	return float(h & 0xFFFF) / 32767.5 - 1.0
