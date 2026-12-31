extends Node
## Composition root: creates no behavior itself, it only wires the independent
## systems together (desktop, interaction, performance, world, interface).
##
## Systems never find each other through the scene tree; every dependency is
## passed explicitly in _ready() so each one stays replaceable.

@onready var _window_controller: DesktopWindowController = $DesktopSystem/DesktopWindowController
@onready var _mouse_region: MouseRegionController = $DesktopSystem/MouseRegionController
@onready var _window_drag: WindowDragController = $DesktopSystem/WindowDragController
@onready var _interaction: InteractionController = $InteractionSystem/InteractionController
@onready var _rotation: RotationController = $InteractionSystem/RotationController
@onready var _performance: PerformanceController = $PerformanceController
@onready var _pivot: Node3D = $World/DioramaPivot
@onready var _ocean_root: OceanRoot = $World/DioramaPivot/OceanRoot
@onready var _fish: FishManager = $World/DioramaPivot/OceanRoot/FishManager
@onready var _props: UnderwaterTestProps = $World/DioramaPivot/OceanRoot/UnderwaterRoot
@onready var _seabed: Seabed = $World/DioramaPivot/OceanRoot/Seabed
@onready var _travel: TravelSystem = $GameSystem/TravelSystem
@onready var _boat: Boat = $World/DioramaPivot/OceanRoot/Boat
@onready var _fishing: FishingSystem = $GameSystem/FishingSystem
@onready var _cargo: BoatCargoDisplay = $GameSystem/BoatCargoDisplay
@onready var _rig: FishingRig = $GameSystem/FishingRig
@onready var _camera: Camera3D = $World/Camera3D
@onready var _daylight: DaylightSystem = $DaylightSystem
@onready var _key_light: DirectionalLight3D = $World/ExternalLighting/KeyLight
@onready var _world_environment: WorldEnvironment = $World/WorldEnvironment
@onready var _context_menu: ContextMenu = $Interface/ContextMenu
@onready var _boat_popup: AnchoredPopupWindow = $Interface/BoatPopup
@onready var _boat_panel: BoatPanel = $Interface/BoatPopup/BoatPanel
@onready var _chart_popup: AnchoredPopupWindow = $Interface/ChartPopup
@onready var _chart_panel: SeaChartPanel = $Interface/ChartPopup/SeaChartPanel
@onready var _tuning_popup: AnchoredPopupWindow = $Interface/TuningPopup
@onready var _tuning_panel: WaterTuningPanel = $Interface/TuningPopup/WaterTuningPanel
@onready var _debug_overlay: DebugOverlay = $Interface/DebugOverlay


func _enter_tree() -> void:
	# Must be enabled before meshes are created, or wireframe view has no data. Debug builds only.
	if OS.is_debug_build():
		RenderingServer.set_debug_generate_wireframes(true)


func _ready() -> void:
	_window_controller.initialize_window()
	_restore_view()

	_rotation.setup(_pivot, _camera)
	_restore_rotation()
	_window_drag.setup(_window_controller)
	_setup_world()
	_setup_interface()
	_configure_process_order()


func _setup_world() -> void:
	# Build both environments explicitly. Only the reef drives the live fish.
	_props.build(_ocean_root)
	_props.visible = false
	_seabed.build(_ocean_root)
	_travel.setup(_boat.settings, _seabed.map)
	_daylight.setup(_ocean_root, _key_light, _world_environment.environment)
	_daylight.set_enabled(SettingsManager.get_value("daylight", "enabled", _daylight.is_enabled()))
	_seabed.setup(_travel)
	_boat.setup(_ocean_root, _travel)
	_daylight.state_changed.connect(_boat.update_lantern)
	_boat.update_lantern(_daylight.get_state())
	_fish.setup(_ocean_root, _seabed.habitat)
	_fishing.setup(_fish, _boat)
	_cargo.setup(_ocean_root, _boat, _fishing)
	_rig.setup(_ocean_root, _boat, _fishing)


func _setup_interface() -> void:
	_mouse_region.setup(_camera, _ocean_root)
	_boat_popup.setup(get_window(), _mouse_region.get_silhouette_bounds)
	_boat_panel.setup(_boat, _fishing, _boat_popup, _seabed, _travel, _fish.get_simulation())
	_chart_popup.setup(get_window(), _get_chart_anchor)
	_chart_panel.setup(_seabed, _travel, _boat.settings, _chart_popup, _fish.get_simulation())
	_boat_panel.chart_requested.connect(_chart_panel.open_panel)
	_boat_popup.closed.connect(_chart_panel.close_panel)
	_tuning_popup.setup(get_window(), _mouse_region.get_silhouette_bounds)
	_tuning_panel.setup(_ocean_root, _tuning_popup)
	_interaction.setup(_rotation, _window_controller, _window_drag, _camera)
	_performance.mode_changed.connect(_on_performance_mode_changed)
	_performance.setup(get_window())
	_debug_overlay.setup(_performance, _mouse_region, _interaction, _rotation, _window_controller, _camera, _ocean_root, _fish, _daylight)

	_interaction.context_menu_requested.connect(_on_context_menu_requested)
	_interaction.debug_toggle_requested.connect(_on_debug_toggle_requested)
	_interaction.clicked.connect(_on_clicked)
	_interaction.double_clicked.connect(_on_double_clicked)
	_interaction.shader_debug_cycle_requested.connect(_ocean_root.cycle_debug_mode)
	_interaction.time_step_requested.connect(_on_time_step_requested)
	_interaction.water_tuning_requested.connect(_tuning_panel.toggle)
	_context_menu.water_tuning_requested.connect(_tuning_panel.toggle)
	_context_menu.popup_hide.connect(_on_context_menu_hidden)
	_context_menu.reset_rotation_requested.connect(_rotation.reset_rotation)
	_context_menu.boat_panel_requested.connect(_boat_panel.open_panel)
	_context_menu.always_on_top_toggled.connect(_window_controller.set_always_on_top)
	_context_menu.low_power_toggled.connect(_performance.set_low_power)
	_context_menu.debug_overlay_toggled.connect(_debug_overlay.set_overlay_visible)
	_context_menu.wireframe_toggled.connect(_set_wireframe)
	_context_menu.daylight_toggled.connect(_on_daylight_toggled)
	_context_menu.daylight_hour_requested.connect(_daylight.set_hour_override)
	_context_menu.quit_requested.connect(_quit)

	_debug_overlay.set_overlay_visible(SettingsManager.get_value("debug", "overlay_visible", false))
	_mouse_region.rebuild_polygon()


## Default-priority input and waves run first. Godot still owns pausing and frame delivery.
func _configure_process_order() -> void:
	var order: Array[Node] = [
		_travel, _boat, _seabed, _fish, _fishing, _daylight, _rig,
		_ocean_root, _mouse_region, _boat_popup, _chart_popup, _tuning_popup,
	]
	for i: int in order.size():
		order[i].process_priority = i + 1


func _on_performance_mode_changed(mode: PerformanceController.PerformanceMode) -> void:
	_ocean_root.get_wave_controller().set_low_power(mode == PerformanceController.PerformanceMode.LOW_POWER)


## The chart widget stays beside the cube AND the boat panel: it is anchored to both together.
func _get_chart_anchor() -> Rect2:
	var anchor := _mouse_region.get_silhouette_bounds()
	if _boat_popup.visible:
		var boat_rect := Rect2(Vector2(_boat_popup.position - get_window().position), Vector2(_boat_popup.size))
		anchor = anchor.merge(boat_rect)
	return anchor


func _restore_view() -> void:
	var zoom: float = SettingsManager.get_value("view", "zoom", CameraZoom.get_size(_camera))
	CameraZoom.set_size(_camera, clampf(zoom, _interaction.zoom_min, _interaction.zoom_max))


func _restore_rotation() -> void:
	var saved: Variant = SettingsManager.get_value("view", "rotation", null)
	if saved is Quaternion:
		_rotation.set_orientation(saved as Quaternion)


func _on_context_menu_requested(position: Vector2) -> void:
	_mouse_region.request_full_window(&"context_menu", true)
	_context_menu.set_states(
		_window_controller.is_always_on_top(),
		_performance.is_low_power(),
		_debug_overlay.is_overlay_visible(),
		get_viewport().debug_draw == Viewport.DEBUG_DRAW_WIREFRAME,
	)
	_context_menu.set_daylight_states(_daylight.is_enabled(), _daylight.get_hour_override())
	_context_menu.open_at(Vector2i(position), get_window().size)


func _on_context_menu_hidden() -> void:
	_mouse_region.request_full_window(&"context_menu", false)
	_interaction.notify_menu_closed()


func _on_clicked(screen_position: Vector2) -> void:
	_fish.select_at(screen_position, _camera)


func _on_double_clicked(_screen_position: Vector2) -> void:
	_boat_panel.toggle()


func _on_debug_toggle_requested() -> void:
	_debug_overlay.set_overlay_visible(not _debug_overlay.is_overlay_visible())


func _set_wireframe(enabled: bool) -> void:
	get_viewport().debug_draw = Viewport.DEBUG_DRAW_WIREFRAME if enabled else Viewport.DEBUG_DRAW_DISABLED


func _on_daylight_toggled(enabled: bool) -> void:
	_daylight.set_enabled(enabled)
	SettingsManager.set_value("daylight", "enabled", enabled)


## F5 / Shift+F5: preview the time of day one hour at a time (only while the cycle is on).
func _on_time_step_requested(hours: float) -> void:
	if _daylight.is_enabled():
		_daylight.step_hour(hours)


func _quit() -> void:
	SettingsManager.flush()
	get_tree().quit()
