class_name SeabedSettings
extends Resource
## The procedural reef world: one seed, one tileable height map, the props that stand on it.
## The world repeats every [member period] ocean units in X and Z, so it is endless.

@export var world_seed: int = 20260707
## Edge length of one repeat of the world in ocean units (the cube is 4 units wide).
@export_range(8.0, 64.0, 1.0) var period: float = 32.0
## Texels per side of the height map (the same image is used by the GPU and the CPU).
@export_range(64, 512, 64) var texture_size: int = 256
## Seabed height range in ocean-local Y. The floor of the cube is at -2.0 and fish live above about -1.7.
@export var height_low: float = -1.95
@export var height_high: float = -1.2
## Maximum drop below the reef in ocean units. Zero restores continuous shallow terrain.
@export_range(0.0, 3.0, 0.05) var basin_depth: float = 1.25
## Reef summits in world XZ, footprint radius and summit Y (ocean units).
## Heights above the reference water level emerge as small islands.
@export var pinnacles: Array[Vector4] = []
## Terrain feature size in ocean units (the wavelength of the biggest hills).
@export_range(1.0, 16.0, 0.5) var feature_size: float = 5.0
@export_range(1, 5, 1) var octaves: int = 3
@export_group("Relief")
## Rocky ridges: how far a crest can rise above the sand (ocean units). Zero restores the plain hills.
@export_range(0.0, 1.5, 0.05) var ridge_height: float = 0.85
## Distance between neighbouring ridges (ocean units); below the cube width so every view has some.
@export_range(1.5, 8.0, 0.1) var ridge_size: float = 3.2
## Gullies: how far the ground sinks between the ridges (ocean units). Stays above [member height_low].
@export_range(0.0, 1.0, 0.05) var gully_depth: float = 0.4
## Small sand dunes on open ground (ocean units).
@export_range(0.0, 0.2, 0.01) var dune_height: float = 0.06
@export_group("")
@export var props: Array[SeabedPropKind] = []
