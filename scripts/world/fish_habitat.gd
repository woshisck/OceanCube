class_name FishHabitat
extends RefCounted
## Live reef data shared by independent simulations. Only the environment writes it.
## The center is world XZ. Terrain queries, obstacles and points of interest are ocean-local.

var center := Vector2.ZERO
var terrain_height: Callable
var obstacle_centers := PackedVector3Array()
var obstacle_radii := PackedFloat32Array()
var points_of_interest: Array[Vector4] = []


func _init(height_at: Callable) -> void:
	terrain_height = height_at


## Keep the packed arrays alive so readers can retain them across frames.
func reset(world_center: Vector2) -> void:
	center = world_center
	obstacle_centers.clear()
	obstacle_radii.clear()
	points_of_interest.clear()


func add_obstacle(position: Vector3, radius: float, interesting: bool) -> void:
	obstacle_centers.append(position)
	obstacle_radii.append(radius)
	if interesting:
		points_of_interest.append(Vector4(position.x, position.y, position.z, radius))
