# Ocean Cube

[Development steps for terrain, reef growth, fish and underwater rendering](docs/DEV_STEPS.md)

An interactive 3D ocean diorama that lives on the Windows desktop: a transparent,
borderless window containing a freely rotatable cube. Built with Godot 4 and typed GDScript.

> **Current state: Phase 0 - 5.** The desktop shell (transparent window, click-through,
> rotation, persistence), the animated ocean geometry, and the **underwater rendering
> prototype**: you look *into* the water and see colored placeholder objects tinted by depth and
> optical absorption, projected caustics, and an opaque far boundary, at any rotation.
> The window outside the cube stays fully transparent; the water inside never lets the desktop
> through. The boat stays centered while the world scrolls. **34 fish of nine catchable species**
> swim among the coral, grass and rock formations. Click a fish to select it.
> `PROJECT_DESIGN.md` is the master specification.

## Looking up through the waves

Sail to open water near (8, 8), select noon from the time-of-day menu, and drag the cube until its bottom faces you. The boat and fish silhouette against a rippling disk of sky. Solid reef can block this view.

Press F6 to tune **Snell window depth** (1.32 ocean units by default) and **Water refractive index** (1.333, critical angle about 48.6 degrees). Greater virtual depth widens the disk. For persistent defaults edit `snell_eye_depth` and `water_ior` in the ocean configuration resource.

The shader widens the desktop camera's rays to approximate a submerged viewpoint. Sky, clouds and reflected underwater colors are procedural. The shader uses the existing opaque shell with no extra camera, screen capture or render pass. The FFT and Gerstner paths both follow the waves.

Run `godot --path . res://tests/ocean/inspect_water_optics.tscn` to check the window contrast and desktop transparency. The scene saves `user://snell_window.png` and `user://snell_oblique.png`.

## Reef heights and navigation

The default world has 14 reef summits. Four rise above mean sea level. Look northwest of the starting boat for the nearest outcrop. Brown areas on both charts mark exposed rock. The boat plots a detour around exposed rock and unsafe shallows. Clicking rock places the flag in nearby safe water. Both charts show the remaining route. Right-click the large chart to cancel it. A saved boat position covered by new terrain moves to nearby water.

Edit **Pinnacles** in `resources/world/default_seabed.tres`. Each Vector4 stores world X, world Z, footprint radius and summit height in ocean units. Mean sea level is 2.0. The renderer limits summits to 2.85 for desktop clearance. Remove the entries to restore the low reef. The original deep basins remain.

Blue tang, Moorish idol, fire goby, royal gramma, spotted puffer and silver needlefish join the original three fish species. Their GLBs are under `assets/models/fish/` and each has a matching resource in `resources/fish/`. The six new species add six instanced batches and eleven fish. Run `res://tests/fish/inspect_fish.tscn` for daylight portraits.

## Reef scenery

For a daylight preview, select **Time of Day / Noon** and rotate the cube to a side view. Striped fish visit the coral and rock formations. Fish can swim through swaying eelgrass. The normal game follows local time.

The four centered, vertex-colored GLBs in `assets/models/reef/` are ready to use. To regenerate them from the project root with Blender 3.3, run `blender -b --factory-startup --python-exit-code 1 -P art/reef/build_reef.py`, then `godot --headless --path . --import`. The generator overwrites those four GLBs.

Coral and grass also grow on the submerged flanks of the pinnacles. Each kind has a **Reef growth** group. Patches Per Peak limits extra growth per pinnacle, Reef Band controls root height, and Reef Spacing controls the distance between roots in 3D. Slope Alignment ranges from upright (0) to perpendicular to the rock (1). Follow Contour turns the broad face of fans outward. Setting Patches Per Peak to zero keeps only the original floor distribution. The map stores the orientations once and the renderer reuses the existing four batches.

The **Relief** group in the same resource shapes the sea floor between the summits: `ridge_height`, `ridge_size` (spacing), `gully_depth` and `dune_height`, all in ocean units. Set the three heights to 0 for the plain hills. Basins stay open water.

Tune placement, scale, sway and absorption per kind in `resources/world/default_seabed.tres`. Mesh dimensions are measured at setup. Each kind uses one shared MultiMesh. Replacements should have one mesh surface, baked transforms and a vertically centered pivot. Keep vertex alpha at 1 for the instance sway phase.

Run `godot --headless --path . res://tests/world/test_seabed.tscn` to check placement and swimming. Run `godot --path . res://tests/world/inspect_seabed.tscn` for 15 daylight views, including open water at (8, 8). The inspection scene pins noon so its sailing comparison works at night.

## Wildlife sightings

Sharks, whales and tuna swim through the cube one at a time. Look for an orange dot and species name on the boat map or double-click the map to follow the animal on the large chart. Visitors are for observation and cannot be caught. They cross the upper water column and shrink at the walls.

In the main scene, select FishManager to change First Visit Seconds (12) or Visit Interval Seconds (35 to 85 seconds after departure). The Visitors list uses species resources in `resources/fish/` and original meshes in `assets/models/fish/`. The three batches are built once. Only the active visitor draws.

Run `godot --headless --path . res://tests/fish/test_phase5.tscn` for timing and movement checks. Run `res://tests/fish/inspect_fish.tscn` and `res://tests/world/inspect_chart.tscn` with graphics enabled for model close-ups and map screenshots.

## Setup

1. Godot 4.8 (the project was built and verified with the local custom build, see `docs/ENGINE_VERSION.md`).
2. Open the folder once in the editor **or** run `godot --headless --path . --import`
   so the global `class_name` cache is generated (required before the first run).
3. Run the project (F5) or `godot --path .`. The default main scene is `scenes/main/main.tscn`.

The window starts at 600x600 in the bottom-right corner of the primary monitor.
Always test as a separate game window, not inside the editor's embedded viewport.

## Controls

| Action | Input |
|---|---|
| Rotate | Left drag (flick for inertia) |
| Boat panel (speed, hold, rarest catch, sea chart); double click again or the X closes it | Double click |
| Reset rotation | Right click menu |
| Move window | Middle drag |
| Resize window | Mouse wheel (250-1024 px, clamped to the monitor) |
| Zoom (the perspective camera dollies closer / farther) | Ctrl + wheel |
| Menu (reset, always on top, low power, debug overlay, wireframe, quit) | Right click |
| Select a fish (shown in the F3 overlay, highlighted in the water); click empty space to deselect | Left click |
| Debug overlay + passthrough polygon | F3 |
| Water tuning panel: FFT, foam, surface light, debug views (also in the right-click menu) | F6 |
| Cycle shader debug view (position, normal, depth, optical distance, transmission, caustics, wave height, boundary mask) | F4 |

Settings persist in `user://settings.cfg` (`%APPDATA%\Godot\app_userdata\Ocean Cube\`).
To start fresh, delete that file.

## Adaptive frame rate

| Mode | FPS cap | Trigger |
|---|---|---|
| Interactive | 60 | any drag, wheel or inertia, for 5 s after the last activity |
| Ambient | 30 | default idle |
| Low power | 15 | context menu |
| Hidden | 5, render loop off | window minimized |

## Architecture

    Main (composition root: wires systems explicitly, owns no behaviour)
    ├── DesktopSystem        window flags/size/position, passthrough polygon, window drag
    ├── InteractionSystem    input state machine, quaternion rotation + inertia
    ├── PerformanceController
    ├── World                DioramaPivot > OceanRoot (surface, walls, WaveController), camera, light, environment
    ├── GameSystem           FishingSystem (random catches, the boat's hold, saved in settings), BoatCargoDisplay (caught fish on the deck)
    └── Interface            ContextMenu, DebugOverlay, BoatPopup (own desktop window) > BoatPanel

Autoloads: `SettingsManager` (ConfigFile persistence), `EventBus` (two signals only).
Desktop code never touches ocean code; the whole diorama rotates through `DioramaPivot`.
Waves: one `WaveSettings` resource is packed into the arrays the shader reads
(`shaders/includes/waves.gdshaderinc`); the CPU `WaveSampler` evaluates those same arrays, so the
future boat cannot drift from the visible water (verified: GPU vs CPU within 9e-6). Phases are
wrapped per wave on the CPU each frame, which keeps float32 precision over multi-day sessions.
The passthrough polygon is the convex hull of the projected ocean AABB (plus wave headroom
and a margin), rebuilt only when rotation, zoom, window size or registered regions change.

## File manifest

| Path | Purpose |
|---|---|
| `project.godot` | Transparent borderless 600x600 window, per-pixel transparency, 30 FPS cap, clear colour alpha 0, MSAA 2x, autoloads, untyped-declaration warnings |
| `scenes/main/main.tscn` | Main scene (hierarchy follows design doc 7.2 / 01 doc 1.5) |
| `scenes/ui/context_menu.tscn`, `debug_overlay.tscn` | Interface scenes |
| `scripts/core/main.gd` | Composition root |
| `scripts/core/event_bus.gd` | Cross-system signals |
| `scripts/core/camera_zoom.gd` | Perspective camera zoom: "view size" = visible height at the cube center; zooming dollies the camera (fixed 42 degree FOV) |
| `scripts/core/ocean_bounds.gd` | Ocean-local dimensions and AABB (single source of truth) |
| `scripts/save/settings_manager.gd` | Debounced ConfigFile persistence |
| `scripts/desktop/desktop_window_controller.gd` | Flags, size, topmost, monitor-aware clamping, restore |
| `scripts/desktop/mouse_region_controller.gd` | Dynamic mouse-passthrough polygon |
| `scripts/desktop/window_drag_controller.gd` | Middle-button window movement |
| `scripts/interaction/interaction_controller.gd` | Input state machine |
| `scripts/interaction/rotation_controller.gd` | Quaternion rotation, inertia, animated reset |
| `scripts/interaction/context_menu.gd` | Right-click menu |
| `scripts/performance/performance_controller.gd` | Adaptive frame rate / hidden state |
| `scripts/performance/debug_overlay.gd` | FPS, mode, renderer, window, polygon, memory |
| `scripts/ocean/ocean_root.gd` | Builds meshes + materials from an `OceanConfiguration` |
| `scripts/ocean/ocean_mesh_builder.gd` | Surface grid; four walls + fan-triangulated floor (watertight, no T-junctions) |
| `scripts/ocean/wave_controller.gd` | Shared simulation clock; pushes phases to shaders; CPU `sample()` |
| `scripts/ocean/wave_sampler.gd` | CPU evaluation of the packed shader arrays (height, gradient, normal) |
| `scripts/ocean/wave_settings.gd`, `wave_layer.gd`, `ocean_configuration.gd` | Resources (artist-editable) |
| `resources/waves/default_waves.tres`, `resources/ocean/default_ocean.tres` | The documented 3-layer swell, 64-cell grid, colours |
| `shaders/includes/waves.gdshaderinc` | Shared wave function (surface, walls, shell, probe) |
| `shaders/includes/ocean_globals.gdshaderinc` | Uniforms every in-ocean material shares (bounds, colours, absorption, light, caustics, `world_to_ocean`, `debug_mode`) |
| `shaders/includes/ocean_space.gdshaderinc` | World to ocean-local conversion, ocean-space view direction, vertical depth |
| `shaders/includes/water_optics.gdshaderinc` | **Pure** optics: ray-box distance, Beer-Lambert transmission, absorption blend, depth gradient |
| `shaders/includes/caustics.gdshaderinc`, `underwater.gdshaderinc` | Projected caustics; the underwater shading pipeline + debug views |
| `shaders/water/water_shell.gdshader` | Opaque far boundary (back faces of the closed ocean mesh), absorbed backdrop |
| `shaders/water/water_surface.gdshader`, `water_wall.gdshader` | Near boundary: nearly transparent, Fresnel/glint/rim; wall edge lines; top locked to the surface |
| `shaders/underwater/underwater_object.gdshader` | Opaque prop shading (ocean-space light, caustics, depth, absorption) |
| `scripts/ocean/boat.gd`, `boat_settings.gd`, `buoyancy_solver.gd`, `boat_model.gd` | Boat node (heading from the journey, smoothing, speed-driven wake), its resource, the pure four-point solver, procedural hull + wake mesh |
| `shaders/effects/boat_wake.gdshader` | Wake strip lifted onto the animated surface, V-shaped foam |
| `resources/boat/default_boat.tres` | Sample spacing, response speed, travel speed / turn rate, wake |
| `scripts/fish/fish_species.gd` | Species resource: behavior, size, colors, speeds, depth band, tail animation |
| `scripts/fish/fish_simulation.gd` | Pure steering simulation (boundary, seabed, obstacles, separation, alignment, cohesion, wander, targets) |
| `scripts/fish/fish_manager.gd`, `fish_mesh_builder.gd` | One MultiMesh per species, click selection; procedural low-poly fish |
| `shaders/fish/fish.gdshader` | Tail-wag vertex animation, stripes, individual variation, selection glow, underwater shading |
| `resources/fish/*.tres` | Nine catchable species and three occasional visitors |
| `scripts/ocean/underwater_test_props.gd` | Placeholder spheres / fish / coral / rock / sand + a depth ladder |
| `resources/ocean/caustics_noise.tres` | Seamless cellular noise used as the caustic pattern |
| `tests/desktop/test_phase1.gd/.tscn` | Headless Phase 1 logic suite (83 checks) |
| `tests/ocean/test_phase2.gd/.tscn` | Headless Phase 2 suite (46 checks: waves, meshes, watertightness, wiring) |
| `tests/ocean/test_phase3.gd/.tscn` | Headless Phase 3 suite (45 checks: config, includes, material wiring, `world_to_ocean`, caustic clock, props, debug cycle) |
| `tests/ocean/test_phase4.gd/.tscn` | Headless Phase 4 suite (31 checks: solver, boat at the center at every heading, wake, ride quality, frame-rate independence, rotation) |
| `scripts/game/fishing_simulation.gd`, `boat_hold.gd`, `fishing_settings.gd`, `fishing_system.gd` | Fishing: the hook/bite/reel loop (pure), per-species hold (pure), tuning resource, the node that connects them to `FishManager` and the boat and saves the hold |
| `scripts/game/fishing_rig.gd` | Draws the fishing line (above and below the water) and the hook; the rod is part of the hull model (`BoatModel.ROD_TIP`) |
| `scripts/game/boat_cargo_display.gd` | The last 8 catches lying on the deck (one MultiMesh per species, children of the hull so they tilt with it); slots come from `BoatModel.get_cargo_slots()` |
| `scripts/ui/boat_panel.gd`, `scenes/ui/boat_panel.tscn` | Boat status screen opened by double click, laid out like `FishingBoatUI/FishingBoat.html`: properties, interactive 3D boat, live fishing status, location, catch information. Content of the popup window |
| `scripts/ui/boat_ui_style.gd`, `boat_ui_icons.gd`, `stat_bar.gd`, `boat_preview.gd`, `fish_icon.gd` | Panel building blocks: colors/fonts/icons, progress bars, 3D boat picture, fish picture |
| `assets/ui/boat/` | Barlow Condensed and Roboto Condensed fonts (OFL), credits in its README |
| `scripts/desktop/anchored_popup_window.gd`, `popup_placement.gd` | A separate native transparent desktop window, placed beside the cube the first time and then an independent widget that keeps the position the user dragged it to (left, flips right, above the taskbar, follows the cube); pure placement maths |
| `scripts/world/seabed_map.gd`, `seabed.gd`, `seabed_mesh_builder.gd`, `seabed_settings.gd`, `seabed_prop_kind.gd`, `sea_environment.gd` | Procedural reef: tileable height map + props (pure data), the node that scrolls it past the boat, the fish's view of it |
| `shaders/world/seabed.gdshader`, `seabed_prop.gdshader` | The floor lifted from the height map, rocks / coral / kelp (MultiMesh) |
| `scripts/game/boat_travel.gd`, `travel_system.gd` | The boat's journey: slow turns, speed, destination, arrival (pure) and the node that runs and saves it |
| `scripts/ui/sea_chart.gd`, `sea_chart_panel.gd`, `scenes/ui/sea_chart_panel.tscn` | Live seabed chart with depth below mean sea level in ocean units (u). Dark blue marks deep water. Hover on the large chart to check a destination. Sizes: small in the boat panel, big in its own popup (click = destination, right click = anchor) |
| `resources/world/default_seabed.tres` | Seed, period, relief and the four reef prop kinds. Basin Depth lowers terrain in deep water (default 1.25 ocean units, 0 for continuous reef). Sail to (8, 8) on the default map to see open water. |
| `tests/world/test_seabed.gd/.tscn`, `inspect_seabed`, `inspect_chart` | Headless seabed + travel suite (68 checks); real-window reef views and chart widget checks |
| `resources/game/default_fishing.tres` | Catch interval and respawn delay |
| `tests/game/test_fishing.gd/.tscn` | Headless fishing suite (98 checks: hook, bite, reel, respawn from the edge, hold, deck slots, panel, saving) |
| `tests/fish/test_phase5.gd/.tscn` | Headless Phase 5 suite (92 checks covering species, mesh, 120 s simulation invariants, determinism, selection) |
| `tests/fish/inspect_fish.gd/.tscn` | Real-window fish views, upload read-back, selection highlight, polygon coverage |
| `tests/ocean/inspect_boat.gd/.tscn` | Real-window boat views + "every visible pixel is inside the passthrough polygon" over 33 orientations |
| `tests/ocean/inspect_water_optics.gd/.tscn`, `optics_probe.gdshader` | Real-window optics GPU/CPU parity, 33-orientation hole check, contact sheet |
| `tests/ocean/inspect_ocean_gpu.gd/.tscn`, `wave_probe.gdshader` | Real-window GPU/CPU parity + rendered contact sheet |
| `tests/desktop/inspect_real_window.gd/.tscn` | Real-window inspection, FPS, synthetic input, persistence |
| `docs/ENGINE_VERSION.md`, `docs/TEST_PLAN.md` | Engine record; test results, manual checklist, limitations |
| `docs/USER_MANUAL.md` | Player manual: controls, boat panel, fishing, sailing and the sea chart, saves, troubleshooting |
| `AGENTS.md` | Rules for AI-assisted development |

## Testing

    Run_OceanCube.bat test                                  (all six headless suites)
    godot --headless --path . res://tests/ocean/test_phase2.tscn
    godot --headless --path . res://tests/ocean/test_phase3.tscn
    godot --headless --path . res://tests/ocean/test_phase4.tscn
    godot --headless --path . res://tests/fish/test_phase5.tscn
    godot --headless --path . res://tests/game/test_fishing.tscn
    godot --path . res://tests/game/inspect_catch.tscn -- --out=C:/tmp          (real window: rod, line, hook, a fish swimming to it and reeled in, full deck, polygon coverage)
    godot --path . res://tests/game/inspect_boat_panel.tscn -- --out=C:/tmp     (real window: the panel window beside the cube, follows it, flips at the screen edge)
    godot --path . res://tests/fish/inspect_fish.tscn -- --out=C:/tmp            (real window: fish views, selection)
    godot --path . res://tests/ocean/inspect_boat.tscn -- --out=C:/tmp           (real window: boat views, polygon coverage)
    godot --path . res://tests/ocean/inspect_water_optics.tscn -- --out=C:/tmp   (real window: optics parity, holes, sheet)
    godot --path . res://tests/ocean/inspect_ocean_gpu.tscn -- --out=C:/tmp      (real window: GPU parity + views)
    godot --path . res://tests/desktop/inspect_real_window.tscn -- --out=C:/tmp/frame.png

See `docs/TEST_PLAN.md` for results, the manual DESK-001..012 checklist and known limitations.
**Exported-build verification has not been done.**

## Next

Phase 6 (environment art: real terrain, rocks, coral, seaweed, geological underside, better caustics), then
effects and desktop product features. Phase 3 visuals are a tuned prototype, not final art:
see the limitations in `docs/TEST_PLAN.md`.
