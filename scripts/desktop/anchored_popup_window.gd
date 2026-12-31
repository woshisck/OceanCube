class_name AnchoredPopupWindow
extends Window
## A small native OS window (own borderless, per-pixel transparent window) that is a free desktop
## widget. It hosts a Control (the first Control child) and is sized to that Control's minimum size,
## so the content never has to fit inside the cube window.
##
## Desktop-only: it knows nothing about the ocean. The caller passes
##   * the cube window (the transient parent: no taskbar button, minimizes and closes with it), and
##   * a Callable returning the rectangle to stay beside, in that window's client pixels
##     (for example MouseRegionController.get_silhouette_bounds).
## The first time it opens it appears beside that rectangle (left side preferred, right when there is
## no room, inside the usable monitor area). After that it is INDEPENDENT of the cube: it stays where the
## user dragged it, the position is saved, and moving the cube does not move it. Double click on the
## bar (reset_layout) puts it back beside the cube. With [member follow_anchor] it follows the cube again.
##
## Windows specifics (verified in this engine build):
##   * [member Window.unfocusable] makes it a WS_EX_NOACTIVATE window: no taskbar button, never takes
##     the keyboard focus from the cube or the app below, but it still receives mouse clicks.
##   * [member Window.transient] makes it inherit the cube window's always-on-top state (a transient
##     window cannot be always-on-top itself, so never set that flag here).
##   * It is not an OS-owned window, so it does NOT minimize with the cube; this class hides it
##     while the cube window is minimized.

## Emitted when the popup closes.
signal closed
## Emitted when the popup switches between the left and the right side of the cube.
signal side_changed(side: int)
## Emitted when the user finished moving or resizing the popup (the layout was saved).
signal layout_changed

## Empty pixels between the cube silhouette and the popup (initial placement only).
@export var gap: int = 12
## Keep the popup attached to the cube (the old behavior). Off: it is a free widget.
@export var follow_anchor: bool = false
@export_enum("Left", "Right") var preferred_side: int = PopupPlacement.LEFT
## Scale of the whole content (Window.content_scale_factor): the window is the content's minimum size
## times this, so a layout drawn at 980 px can be shown smaller or larger on the desktop.
@export_range(0.4, 2.0, 0.05) var ui_scale: float = 1.0:
	set(value):
		ui_scale = clampf(value, min_scale, max_scale)
		content_scale_factor = ui_scale
## The user can resize the popup between these scales (the layout keeps its proportions).
@export_range(0.3, 1.0, 0.05) var min_scale: float = 0.5
@export_range(1.0, 3.0, 0.05) var max_scale: float = 1.5
## ConfigFile section where the user's offset and scale are saved; empty = do not save.
@export var settings_section: String = ""

var _owner_window: Window
var _anchor_provider: Callable
var _content: Control
var _open: bool = false
## Where the user left the popup (screen pixels); only valid when [member has_user_position].
var user_position := Vector2i.ZERO
var has_user_position: bool = false
## Which side of the cube the popup is on now (decides the side of the resize grip).
var current_side: int = PopupPlacement.LEFT
var _default_scale: float = 1.0

enum DragMode { NONE, MOVE, RESIZE }
var _drag_mode: DragMode = DragMode.NONE
var _drag_start_pointer := Vector2i.ZERO
var _drag_start_position := Vector2i.ZERO
var _drag_start_width: int = 0
var _drag_start_top: int = 0
var _drag_start_right: int = 0
var _needs_placement: bool = true
## Where the popup belongs; a window that was hidden and shown again is put back there.
var _wanted_position := Vector2i.ZERO


func _init() -> void:
	# Window flags must be set before the node enters the tree: the native window is created then.
	force_native = true
	borderless = true
	transparent = true
	transparent_bg = true
	unresizable = true
	transient = true
	unfocusable = true
	visible = false


func _ready() -> void:
	content_scale_factor = ui_scale
	_default_scale = ui_scale
	for child: Node in get_children():
		if child is Control:
			_content = child as Control
			_content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			break
	set_process(false)
	close_requested.connect(close_popup)


func setup(owner_window: Window, anchor_provider: Callable) -> void:
	_owner_window = owner_window
	_anchor_provider = anchor_provider
	if not settings_section.is_empty():
		ui_scale = float(SettingsManager.get_value(settings_section, "scale", ui_scale))
		var saved_position: Variant = SettingsManager.get_value(settings_section, "position", null)
		if saved_position is Vector2i:
			user_position = saved_position as Vector2i
			has_user_position = true


## True from open_popup() until close_popup(), also while the window is hidden because the cube
## window is minimized.
func is_open() -> bool:
	return _open


func open_popup() -> void:
	if _owner_window == null or not _anchor_provider.is_valid():
		return
	if _open:
		return
	_open = true
	_needs_placement = true
	set_process(true)
	_update_visibility()


func close_popup() -> void:
	if not _open:
		return
	end_drag()
	_open = false
	set_process(false)
	visible = false
	closed.emit()


func _process(_delta: float) -> void:
	if _drag_mode != DragMode.NONE:
		if Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			update_drag(DisplayServer.mouse_get_position())
		else:
			end_drag() # the release was lost (for example it happened outside every window)
	_update_visibility()


## Starts moving the popup with the mouse. [param pointer] is the mouse in SCREEN pixels.
func begin_drag(pointer: Vector2i = DisplayServer.mouse_get_position()) -> void:
	_drag_mode = DragMode.MOVE
	_drag_start_pointer = pointer
	_drag_start_position = position


## Starts resizing from the bottom corner away from the cube: dragging away from the cube makes the
## popup bigger. The layout keeps its proportions, only its scale changes; the top edge and the edge
## next to the cube stay where they are.
func begin_resize(pointer: Vector2i = DisplayServer.mouse_get_position()) -> void:
	_drag_mode = DragMode.RESIZE
	_drag_start_pointer = pointer
	_drag_start_width = size.x
	_drag_start_top = position.y
	_drag_start_right = position.x + size.x
	_drag_start_position = position


func update_drag(pointer: Vector2i) -> void:
	match _drag_mode:
		DragMode.MOVE:
			_set_position(_clamp_to_screen(_drag_start_position + pointer - _drag_start_pointer, size))
		DragMode.RESIZE:
			var moved := pointer.x - _drag_start_pointer.x
			var grow := -moved if current_side == PopupPlacement.LEFT else moved
			var base := _content.get_combined_minimum_size()
			# Never bigger than the monitor the popup is on.
			var area := DisplayServer.screen_get_usable_rect(DisplayServer.get_screen_from_rect(Rect2i(position, size)))
			var biggest := minf(area.size.x / base.x, area.size.y / base.y)
			ui_scale = minf((_drag_start_width + grow) / base.x, maxf(biggest, min_scale))
			if _open:
				_fit_to_content()
			var left := _drag_start_right - size.x if current_side == PopupPlacement.LEFT else _drag_start_position.x
			_set_position(_clamp_to_screen(Vector2i(left, _drag_start_top), size))
		DragMode.NONE:
			return


func end_drag() -> void:
	if _drag_mode == DragMode.NONE:
		return
	_drag_mode = DragMode.NONE
	user_position = position
	has_user_position = true
	if not settings_section.is_empty():
		SettingsManager.set_value(settings_section, "position", user_position)
		SettingsManager.set_value(settings_section, "scale", ui_scale)
	layout_changed.emit()


## Back to the place beside the cube at the default scale.
func reset_layout() -> void:
	end_drag()
	has_user_position = false
	ui_scale = _default_scale
	if not settings_section.is_empty():
		SettingsManager.set_value(settings_section, "position", null)
		SettingsManager.set_value(settings_section, "scale", ui_scale)
	if _open:
		_fit_to_content()
		_needs_placement = true
		_follow_anchor()
	layout_changed.emit()


func _update_visibility() -> void:
	var show_it := _open and _owner_window.mode != Window.MODE_MINIMIZED and _owner_window.visible
	if show_it:
		_fit_to_content()
		_follow_anchor()
	if show_it != visible:
		visible = show_it
		if show_it:
			position = _wanted_position # the window now exists: put it where it belongs
			_reattach_viewport()


## The window is exactly as big as its content wants to be.
func _fit_to_content() -> void:
	if _content == null:
		return
	var wanted := Vector2i((_content.get_combined_minimum_size() * content_scale_factor).ceil())
	wanted = wanted.max(Vector2i.ONE)
	if wanted != size:
		size = wanted


## Places the popup. The first time (and after a reset) it goes to the saved position or beside the
## anchor; afterwards it stays put unless [member follow_anchor] is on. Always updates the side.
func _follow_anchor() -> void:
	var anchor: Rect2 = _anchor_provider.call()
	var origin := _owner_window.position
	var anchor_on_screen := Rect2i(origin + Vector2i(anchor.position.floor()), Vector2i(anchor.size.ceil()))
	var screen_id := DisplayServer.get_screen_from_rect(anchor_on_screen)
	var usable := DisplayServer.screen_get_usable_rect(screen_id)
	var auto := PopupPlacement.place(anchor_on_screen, size, usable, gap, preferred_side)

	if _needs_placement or follow_anchor:
		var wanted := auto
		if has_user_position and not follow_anchor:
			wanted = user_position
		_needs_placement = false
		var target := _clamp_to_screen(wanted, size)
		if target != position:
			_set_position(target)
	elif _drag_mode == DragMode.NONE:
		# Size changes (a scale change from outside) must not push the popup off the monitor.
		var target := _clamp_to_screen(position, size)
		if target != position:
			_set_position(target)

	var side := PopupPlacement.LEFT if position.x + size.x * 0.5 < anchor_on_screen.get_center().x else PopupPlacement.RIGHT
	if side != current_side and _drag_mode != DragMode.RESIZE:
		current_side = side
		side_changed.emit(side)


## [param point] moved so a window of [param window_size] stays inside the usable area of its monitor.
func _clamp_to_screen(point: Vector2i, window_size: Vector2i) -> Vector2i:
	var area := DisplayServer.screen_get_usable_rect(DisplayServer.get_screen_from_rect(Rect2i(point, window_size)))
	return Vector2i(
		clampi(point.x, area.position.x, maxi(area.position.x, area.end.x - window_size.x)),
		clampi(point.y, area.position.y, maxi(area.position.y, area.end.y - window_size.y)),
	)


func _set_position(point: Vector2i) -> void:
	_wanted_position = point
	position = point


## A native window that is shown again after it was hidden has a viewport that is not attached to
## the new OS window yet (its texture is null and nothing is drawn) until the window size changes.
## Bumping the size by one pixel and back forces the engine to attach it.
func _reattach_viewport() -> void:
	var wanted := size
	size = wanted + Vector2i.ONE
	size = wanted
