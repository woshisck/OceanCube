extends Node
## A scene owns its settings directory. Godot removes it when the last reference is released.
var _settings_dir: DirAccess


func _enter_tree() -> void:
	_settings_dir = DirAccess.create_temp("ocean-cube-test")
	SettingsManager.settings_path = _settings_dir.get_current_dir().path_join("settings.cfg")
	SettingsManager.reload()


func _exit_tree() -> void:
	# Flush before the temporary directory disappears and the autoload shuts down.
	SettingsManager.flush()
