extends RefCounted
## Source and test scene checks run by Phase 1 before starting the game.

const ISOLATED_SCENE := preload("res://tests/isolated_scene.gd")
const MODELS := [
	"boat_hold.gd", "boat_travel.gd", "buoyancy_solver.gd", "daylight_model.gd",
	"fish_habitat.gd", "popup_placement.gd", "reef_navigator.gd", "seabed_map.gd", "wave_sampler.gd",
]
const WORLD_DIRS := ["ocean", "fish", "game", "world"]

var _priority := RegEx.create_from_string(r"\b(process_priority\s*[-+*/]?=(?!=)|set_process_priority\s*\()")
var _rendering := RegEx.create_from_string(r"\b(Engine\.max_fps|RenderingServer\.render_loop_enabled)\s*[-+*/]?=(?!=)")
var _world_import := RegEx.create_from_string(r"""(?:\b(?:pre)?load\s*\(\s*|extends\s+)["'](?:res://scripts/|\.\./)(%s)/""" % "|".join(WORLD_DIRS))
var _literals := RegEx.create_from_string(r"""#.*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'""")
var _desktop_dependencies: RegEx
var _scene_dependencies: RegEx
var _failures := 0


func check() -> bool:
	var world := PackedStringArray()
	var scene := PackedStringArray(["Engine", "Time", "Input", "RenderingServer", "DisplayServer", "SettingsManager", "SceneTree"])
	var bases: Dictionary[StringName, StringName] = {}
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		var path: String = entry.path
		bases[entry.class] = entry.base
		if path.trim_prefix("res://scripts/").get_slice("/", 0) in WORLD_DIRS:
			world.append(entry.class)
	for name: StringName in bases:
		var base := bases[name]
		while bases.has(base):
			base = bases[base]
		if ClassDB.is_parent_class(base, "Node"):
			scene.append(name)
	for type: StringName in ClassDB.get_inheriters_from_class("Node"):
		scene.append(type)
	scene.append("Node")
	_desktop_dependencies = RegEx.create_from_string(r"\b(%s)\b" % "|".join(world))
	_scene_dependencies = RegEx.create_from_string(r"\b(%s)\b" % "|".join(scene))
	_check_directory("res://scripts")
	_check_directory("res://tests")
	return _failures == 0


func _check_directory(directory: String) -> void:
	for name: String in DirAccess.get_directories_at(directory):
		_check_directory(directory.path_join(name))
	for name: String in DirAccess.get_files_at(directory):
		var path := directory.path_join(name)
		if path.begins_with("res://tests/"):
			if name.ends_with(".tscn"):
				_check_test_scene(path)
		elif name.ends_with(".gd"):
			_check_file(path)


func _check_test_scene(path: String) -> void:
	var scene := load(path) as PackedScene
	if scene == null:
		_fail(path, "Fix the test scene so Phase 1 can load it.")
		return
	var root := scene.instantiate()
	if not root is ISOLATED_SCENE:
		_fail(path, 'Extend "res://tests/isolated_scene.gd" on the test root to protect player settings.')
	root.free()


func _check_file(path: String) -> void:
	var desktop := path.begins_with("res://scripts/desktop/")
	var model := path.ends_with("_simulation.gd") or path.get_file() in MODELS
	var lines := FileAccess.get_file_as_string(path).split("\n")
	for i: int in lines.size():
		var code := _literals.sub(lines[i], "", true)
		if code.strip_edges().is_empty():
			continue
		var location := "%s:%d" % [path, i + 1]
		if path != "res://scripts/core/main.gd" and _priority.search(code):
			_fail(location, "Set frame order in main.gd::_configure_process_order().")
		if path != "res://scripts/performance/performance_controller.gd" and _rendering.search(code):
			_fail(location, "Request a mode from PerformanceController instead of changing the global render loop.")
		if desktop and (_desktop_dependencies.search(code) or _world_import.search(lines[i].get_slice("#", 0))):
			_fail(location, "Pass a value or callback from main.gd to the desktop controller's setup().")
		if model and _scene_dependencies.search(code):
			_fail(location, "Pass data, delta or a sampler into the model. Keep scene and clock access in its controller.")


func _fail(location: String, fix: String) -> void:
	_failures += 1
	printerr("%s  %s" % [location, fix])
