class_name MouseRegionController
extends Node
## Keeps the window's mouse-passthrough polygon in sync with the projected
## ocean silhouette (PROJECT_DESIGN.md 10.4, 01_PROJECT_IMPLEMENT.md 1.7).
##
## Pipeline: ocean-local AABB corners -> world -> camera projection -> convex
## hull (+ margin) -> clip to window -> DisplayServer.window_set_mouse_passthrough.
##
## Coordinate spaces: input points are ocean-local; output polygon is in window
## client pixels (1:1 with viewport pixels because content scaling is off).
##
## Everything outside the polygon is both click-through AND, on Windows, not
## drawn (the polygon becomes the window region). The polygon must therefore
## always cover every visible pixel: see [member interaction_margin] and
## [method set_extra_region].
##
## Rebuilt only when an input actually changes; never reads back from the GPU.

signal polygon_changed(polygon: PackedVector2Array)

## Pixels added around the projected silhouette (anti-aliasing + easy grabbing).
@export var interaction_margin: float = 14.0
## Extra headroom above the surface in ocean-local units (waves + boat mast).
@export var top_margin: float = OceanBounds.WAVE_MARGIN + OceanBounds.PROP_HEADROOM

const MARGIN_CIRCLE_SAMPLES := 12

var _camera: Camera3D
var _ocean_root: Node3D
var _window: Window

var _polygon := PackedVector2Array()
var _margin_circle := PackedVector2Array()
var _extra_regions: Dictionary = {}
var _full_window_requests: Dictionary = {}

var _force_rebuild: bool = true
var _last_ocean_transform := Transform3D()
var _last_camera_transform := Transform3D()
var _last_camera_size: float = 0.0
var _last_viewport_size := Vector2.ZERO


func _ready() -> void:
	_window = get_window()
	for i: int in MARGIN_CIRCLE_SAMPLES:
		var angle := TAU * float(i) / float(MARGIN_CIRCLE_SAMPLES)
		_margin_circle.append(Vector2(cos(angle), sin(angle)))


func setup(camera: Camera3D, ocean_root: Node3D) -> void:
	_camera = camera
	_ocean_root = ocean_root
	_force_rebuild = true


func get_polygon() -> PackedVector2Array:
	return _polygon


## Polygon area in square pixels (shoelace formula).
func get_polygon_area() -> float:
	var area := 0.0
	var count := _polygon.size()
	for i: int in count:
		var a := _polygon[i]
		var b := _polygon[(i + 1) % count]
		area += a.x * b.y - b.x * a.y
	return absf(area) * 0.5


## Registers a window-space rectangle (menus, tooltips, debug overlay) that must
## stay visible and clickable. The polygon grows to the convex hull of the
## ocean silhouette plus all extra regions.
func set_extra_region(region_id: StringName, rect: Rect2) -> void:
	if _extra_regions.get(region_id) == rect:
		return
	_extra_regions[region_id] = rect
	_force_rebuild = true


func clear_extra_region(region_id: StringName) -> void:
	if _extra_regions.erase(region_id):
		_force_rebuild = true


## While any request is active the whole window accepts mouse input. Used for
## the context menu, whose popup may extend beyond the ocean silhouette.
## Applied immediately so the first frame of the menu is not clipped.
func request_full_window(request_id: StringName, enabled: bool) -> void:
	if enabled:
		_full_window_requests[request_id] = true
	else:
		_full_window_requests.erase(request_id)
	_force_rebuild = true
	rebuild_polygon()


## Bounding rectangle of the projected cube (plus margin) in window pixels, clipped to the window.
## Widgets that live beside the cube (AnchoredPopupWindow) use it as their anchor. It ignores the
## extra regions and the full-window requests, so it always describes the cube itself.
func get_silhouette_bounds() -> Rect2:
	var window_rect := Rect2(Vector2.ZERO, _window.get_visible_rect().size)
	if _camera == null or _ocean_root == null:
		return window_rect
	var bounds := OceanBounds.get_aabb(top_margin)
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for i: int in 8:
		var world_point := _ocean_root.global_transform * bounds.get_endpoint(i)
		if _camera.is_position_behind(world_point):
			continue
		var screen_point := _camera.unproject_position(world_point)
		low = low.min(screen_point)
		high = high.max(screen_point)
	if low.x > high.x:
		return window_rect
	var rect := Rect2(low, high - low).grow(interaction_margin).intersection(window_rect)
	return rect if rect.has_area() else window_rect


func _process(_delta: float) -> void:
	if _camera == null or _ocean_root == null:
		return

	var viewport_size := _window.get_visible_rect().size
	var ocean_transform := _ocean_root.global_transform
	var camera_transform := _camera.global_transform
	if (
		not _force_rebuild
		and viewport_size == _last_viewport_size
		and CameraZoom.get_size(_camera) == _last_camera_size
		and ocean_transform == _last_ocean_transform
		and camera_transform == _last_camera_transform
	):
		return
	rebuild_polygon()


## Recomputes and applies the passthrough polygon.
func rebuild_polygon() -> void:
	if _camera == null or _ocean_root == null:
		return

	_force_rebuild = false
	_last_viewport_size = _window.get_visible_rect().size
	_last_camera_size = CameraZoom.get_size(_camera)
	_last_ocean_transform = _ocean_root.global_transform
	_last_camera_transform = _camera.global_transform

	var window_rect := Rect2(Vector2.ZERO, _last_viewport_size)
	var polygon: PackedVector2Array
	if _full_window_requests.is_empty():
		polygon = _build_silhouette_polygon(window_rect)
	else:
		polygon = _rect_to_polygon(window_rect)
	_apply_polygon(polygon)


func _build_silhouette_polygon(window_rect: Rect2) -> PackedVector2Array:
	var points := PackedVector2Array()
	var bounds := OceanBounds.get_aabb(top_margin)

	for i: int in 8:
		var world_point := _ocean_root.global_transform * bounds.get_endpoint(i)
		if _camera.is_position_behind(world_point):
			continue
		var screen_point := _camera.unproject_position(world_point)
		# Minkowski sum with a circle: robust margin without polygon-orientation concerns.
		for offset: Vector2 in _margin_circle:
			points.append(screen_point + offset * interaction_margin)

	for rect: Rect2 in _extra_regions.values():
		points.append_array(_rect_to_polygon(rect))

	var window_polygon := _rect_to_polygon(window_rect)
	if points.size() < 3:
		return window_polygon

	var hull := Geometry2D.convex_hull(points)
	if hull.size() > 1 and hull[0].is_equal_approx(hull[hull.size() - 1]):
		hull.remove_at(hull.size() - 1)

	var clipped := Geometry2D.intersect_polygons(hull, window_polygon)
	if clipped.is_empty() or clipped[0].size() < 3:
		# Silhouette is entirely off-window: stay interactive instead of
		# producing an empty polygon (which would disable passthrough entirely).
		return window_polygon
	return clipped[0]


func _rect_to_polygon(rect: Rect2) -> PackedVector2Array:
	return PackedVector2Array([
		rect.position,
		Vector2(rect.end.x, rect.position.y),
		rect.end,
		Vector2(rect.position.x, rect.end.y),
	])


func _apply_polygon(polygon: PackedVector2Array) -> void:
	if polygon == _polygon:
		return
	_polygon = polygon
	DisplayServer.window_set_mouse_passthrough(_polygon, _window.get_window_id())
	polygon_changed.emit(_polygon)
