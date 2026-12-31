class_name UnderwaterTestProps
extends SeaEnvironment
## Colored placeholder objects for validating underwater rendering (Phase 3; replaced by
## real fish, plants and rocks in M11/M12). Everything is a child of the ocean, so it is
## positioned in OCEAN-LOCAL space and rotates with the diorama.
##
## Props stay below y = 1.7 so they never poke through the animated surface (top at +-0.13).

const SAND_COLOR := Color("e8d49a")
## Ocean-local Y of the top of the sand slab (the seabed fish must stay above).
const TERRAIN_HEIGHT := -1.68


## Build once the ocean materials exist.
func build(ocean: OceanRoot) -> void:
	habitat.reset(Vector2.ZERO)
	for child: Node in get_children():
		child.queue_free()

	# Seabed slab resting on the floor.
	_add(ocean, _box(Vector3(3.98, 0.3, 3.98)), Vector3(0.0, -1.83, 0.0), SAND_COLOR, "Sand")

	# "Rock" and "coral" on the seabed.
	_add(ocean, _box(Vector3(0.7, 0.55, 0.6)), Vector3(-1.0, -1.45, 0.9), Color("7c7f8c"), "Rock", Vector3(0.0, 0.5, 0.0))
	_add(ocean, _cylinder(0.12, 0.9), Vector3(0.9, -1.2, -0.8), Color("ff6b6b"), "CoralA")
	_add(ocean, _cylinder(0.09, 0.6), Vector3(1.2, -1.35, -0.45), Color("ff9ecb"), "CoralB")

	# Large saturated spheres: the clearest read on absorption and depth.
	_add(ocean, _sphere(0.3), Vector3(1.2, 1.0, 0.9), Color("ff3030"), "RedBall")
	_add(ocean, _sphere(0.3), Vector3(-1.2, 0.2, -1.0), Color("35d46a"), "GreenBall")
	_add(ocean, _sphere(0.3), Vector3(-1.3, -0.9, 0.3), Color("ffffff"), "WhiteBall")

	# Depth ladder: identical white spheres at increasing depth along one wall.
	var ladder_depths: Array[float] = [1.4, 0.7, 0.0, -0.7, -1.4]
	for i: int in ladder_depths.size():
		_add(ocean, _sphere(0.16), Vector3(1.6, ladder_depths[i], 1.6), Color.WHITE, "Ladder%d" % i)


## Seabed height at an ocean-local XZ point. The placeholder seabed is flat; Phase 6 replaces it
## with real terrain behind the same function.
func get_terrain_height(_point: Vector2) -> float:
	return TERRAIN_HEIGHT


func _add(
	ocean: OceanRoot,
	mesh: Mesh,
	position_in_ocean: Vector3,
	color: Color,
	node_name: String,
	euler: Vector3 = Vector3.ZERO,
) -> void:
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.position = position_in_ocean
	instance.rotation = euler
	instance.material_override = ocean.make_underwater_material(color)
	add_child(instance)
	if node_name != "Sand":
		var bounds := instance.get_aabb()
		habitat.add_obstacle(instance.transform * bounds.get_center(), bounds.size.length() * 0.5,
			node_name.begins_with("Coral") or node_name == "Rock")


func _sphere(radius: float) -> SphereMesh:
	var mesh := SphereMesh.new()
	mesh.radius = radius
	mesh.height = radius * 2.0
	mesh.radial_segments = 32
	mesh.rings = 16
	return mesh


func _box(size: Vector3) -> BoxMesh:
	var mesh := BoxMesh.new()
	mesh.size = size
	return mesh


func _cylinder(radius: float, height: float) -> CylinderMesh:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius * 0.7
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 20
	return mesh


func _capsule(radius: float, height: float) -> CapsuleMesh:
	var mesh := CapsuleMesh.new()
	mesh.radius = radius
	mesh.height = height
	mesh.radial_segments = 20
	return mesh
