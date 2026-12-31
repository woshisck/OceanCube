class_name SeaEnvironment
extends Node3D
## Both the moving seabed and the static test props publish the same ocean-local habitat.

var habitat := FishHabitat.new(get_terrain_height)


func get_terrain_height(_point: Vector2) -> float:
	return -2.0


## Snapshot for inspection. The simulation reads the packed data directly.
func get_obstacles() -> Array[Vector4]:
	var spheres: Array[Vector4] = []
	for i: int in habitat.obstacle_radii.size():
		var p := habitat.obstacle_centers[i]
		spheres.append(Vector4(p.x, p.y, p.z, habitat.obstacle_radii[i]))
	return spheres


func get_points_of_interest() -> Array[Vector4]:
	return habitat.points_of_interest
