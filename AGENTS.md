# Ocean Cube — AI Development Instructions

## Project Identity

Ocean Cube is a lightweight interactive 3D desktop ocean diorama built with Godot 4.
It is not a conventional fullscreen game and must coexist with the user's normal desktop.

## Required Reading

1. `PROJECT_DESIGN.md` — master specification.
2. `INITIAL_PROMPT.md` — scope of the first implementation pass.
3. `01_PROJECT_IMPLEMENT.md` — desktop integration (window, passthrough, input).
4. `02_WATER_RENDERING.md` — water rendering (Phase 2+).
5. `03_FURTHER_WORKmd.md` — performance targets and milestones M01-M16
   (the file name is missing a dot; kept as delivered).
6. `README.md`, `docs/TEST_PLAN.md` — current state and known limitations.

If a specification is missing, identify the gap instead of inventing conflicting requirements.

## Technology

Godot 4.x (see `docs/ENGINE_VERSION.md`), typed GDScript, Godot shading language, GLB
assets, custom Resources for configuration, C++ GDExtension only when a Windows feature
cannot be done otherwise (battery status, tray, global hotkey). Windows 10/11 first.

## Architecture Rules

1. All ocean simulation operates in ocean-local space.
2. The whole ocean rotates through `DioramaPivot`; never rotate fish/props individually.
3. Never use global world gravity for ocean-local bubbles, vegetation or buoyancy.
4. Desktop window logic stays independent from ocean logic (`scripts/desktop/` knows nothing about `scripts/ocean/`).
5. Keep rendering separate from simulation.
6. One shared simulation clock and one shared wave configuration for the GPU surface, side walls and CPU boat buoyancy.
7. Generate water topology once; animate in shaders.
8. Prefer Resource-based configuration over hard-coded production parameters.
9. `main.gd` is the only composition root; systems receive dependencies through `setup()`.

## Water Rendering Rules

- Exterior desktop alpha stays 0; the ocean interior stays opaque.
- Simulate underwater transparency with absorption; use an opaque far-boundary shell.
- Prefer ray-box intersection over ray marching; compute optical distance in ocean-local space.
- Keep vertical depth separate from optical distance; use shared shader includes.
- Prefer opaque materials underwater; no screen-space refraction until underwater rendering works.
- Animated water boundaries must stay connected.

## Camera Rules

- The camera is **perspective** (42 degree FOV, dollies along Z; default distance ~9.8 keeps the cube's
  bounding sphere inside the window at any rotation). Never read or write `camera.size`: use
  `CameraZoom.get_size()` / `set_size()`.
- Shaders must derive the view direction per pixel (`ocean_view_direction(INV_VIEW_MATRIX, VIEW)`),
  never assume it is constant.
- Things above the water (mast, wake) project OUTWARD past the top face; budget headroom for them
  in the passthrough polygon (`OceanBounds.PROP_HEADROOM`).
- Water mesh nodes must sit at the ocean origin; `OceanRoot.rebuild()` enforces it (a stray editor drag
  once produced a visibly second, offset water surface).

## Underwater Rules (learned in Phase 3)

- Layers: opaque far shell (`water_shell.gdshader`, back faces of the closed ocean mesh) +
  opaque props (`underwater_object.gdshader`) + nearly transparent near boundary (surface/walls).
- Anything inside the water is created with `OceanRoot.make_underwater_material()` (or registered via
  `register_ocean_material()`); it then gets bounds, colors, absorption, light, caustics, `world_to_ocean`.
- Compute lighting inside the shader (`underwater.gdshaderinc`) and render `unshaded`, so absorption
  acts on the final lit color. Directions use w = 0, positions w = 1; keep `OceanRoot` at scale 1.
- `water_optics.gdshaderinc` stays pure (no uniforms/built-ins) so the GPU can be tested against a CPU reference.
- Every shader include has an include guard. Caustic scroll offsets must be integers at the 1000 s clock wrap.
- Caustics only land on real geometry (seabed, props, fish). The water shell never draws them: where the bed drops below the cube
  there is only open water.
- Verify with `tests/ocean/inspect_water_optics.tscn`: it fails if any interior pixel is partially transparent.

## Boat Rules (learned in Phase 4)

- The boat is a child of `OceanRoot` and works only in ocean-local space; its heading frame sits at
  `OceanBounds.SURFACE_HEIGHT`, the hull's height/pitch/roll are wave displacement relative to that.
  `WaveSampler`/`WaveController.sample_height()` return displacement, NOT an absolute Y.
- Buoyancy math lives in the pure `BuoyancySolver`; smoothing uses `1 - exp(-k * delta)` (never a fixed lerp weight).
- Anything that sticks out of the water must fit `OceanBounds.WAVE_MARGIN + PROP_HEADROOM` (the passthrough
  polygon headroom), or Windows clips it. `inspect_boat.tscn` checks this over 33 orientations.
- Headless tests step nodes by hand (`advance()`); a missing `_process` is only caught in the real window.

## Fish Rules (learned in Phase 5)

- Behavior lives in the pure `FishSimulation` (ocean-local, no nodes); `FishManager` only draws it.
  New species are `FishSpecies` resources; nothing species-specific is hard-coded in code or shader.
- Fish are drawn with one `MultiMeshInstance3D` per species and the shared underwater pipeline
  (`shade_underwater_object_scaled`, absorption reduced so small fish stay readable).
- Seabed and obstacles come from a `SeaEnvironment` (`get_terrain_height`, `get_obstacles`, `get_points_of_interest`;
  in the game it is `Seabed`, the old `UnderwaterTestProps` is hidden); when the scenery scrolls (`is_scrolling()`) `FishManager`
  re-reads the packed obstacles every frame. `FishSimulation.shift_scenery(shift, delta)` (call it EVERY frame, zero shift at anchor)
  carries all swimming fish with the scenery (the water stands still, the boat moves); the walls the scenery flows toward open, fish
  shrink and leave there and re-enter through the opposite wall (`recycled_count`). The BITING fish are not carried.
- Steering first, hard clamp last: tests require zero `hard_corrections`.
- MultiMesh contents cannot be read back headless; check uploads in `inspect_fish.tscn`.

## World and Travel Rules (procedural seabed)

- The boat NEVER leaves the middle of the cube. Travel is a pure `BoatTravel` (world position, heading, speed, destination;
  slow turns, brakes to stop at `arrival_radius`) run by `TravelSystem` (priority 5, before Boat 10, Seabed 12, fish 20); the
  `Seabed` slides the world past it. Forward = (-sin yaw, -cos yaw), north = -Z, world axes = ocean axes.
- The world is a tileable height map (`SeabedMap`, period 32 units, 256 x 256) read by BOTH the terrain shader and
  `height_at()` on the CPU; keep them on the same texels. Ridges, gullies and dunes are baked into it by `SeabedMap._add_relief()`
  (`SeabedSettings` "Relief"; periodic noise, on worker threads because it is slow in GDScript). Prop placement is deterministic from `SeabedSettings.world_seed`.
- The floor is one static grid lifted in the vertex shader (`world_offset` uniform wrapped to the period). Props are one MultiMesh
  per `SeabedPropKind`, rewritten each frame while the boat moves; they grow from nothing near the walls (`FADE_RADII`) so nothing
  pokes out of the cube (the passthrough polygon would clip it). `tests/world/test_seabed` checks that.
- Travel position and heading are saved (`game/travel`). Fishing works sailing or anchored.
- Chart: `SeaChart` (small in the boat panel, big in `Interface/ChartPopup`) reads `SeabedMap`; double click on the small one opens
  the big one (anchored beside the cube AND the boat panel: `main.gd._get_chart_anchor`), left click = destination, right click = anchor.
  Check with `tests/world/inspect_seabed.tscn` and `inspect_chart.tscn`.

## Fishing Game Rules (first gameplay pass)

- Game logic lives in `scripts/game/`: pure `RefCounted` classes (`FishingSimulation`, `BoatHold`), the Nodes `FishingSystem`
  (logic wiring), `FishingRig` (line + hook) and `BoatCargoDisplay` (deck), all wired by `main.gd`. Tuning is a `FishingSettings`
  resource, never constants in code.
- The loop is WAITING -> APPROACHING -> REELING -> RECASTING. The caught fish is a fish that was really swimming in the scene:
  the nearest one is put in `FishSimulation.State.BITING` and steers to `hook_position`; on arrival `begin_catch()` reels it to
  `catch_target` (the boat sets both every frame). Never spawn a stand-in fish.
- `FishSimulation.alive[i]` is SWIMMING (1), BEING_CAUGHT (2) or GONE (0); only SWIMMING fish steer, flock, get picked or
  selected. The hold counts a fish on `catch_completed` (when it arrives). Array sizes and MultiMesh instance counts never change;
  loops over fish must skip `alive != SWIMMING`. A caught fish respawns at the EDGE of the ocean and swims in (grows over 2 s).
- The rod is part of the hull model (`BoatModel.ROD_BASE/ROD_TIP`; a replacement model must provide its own tip); the line is
  ocean-local, split at the water surface: plain material above, `make_underwater_material()` below and for the hook.
- Fish on the deck: slots from `BoatModel.get_cargo_slots()`, fish shader `above_water = 1` (sun + ambient only).
- The boat panel layout follows `FishingBoatUI/FishingBoat.html` and is built in code in design pixels (980 x 636); the popup
  scales it with `ui_scale` (0.85). Style helpers: `BoatUIStyle` (colors, fonts, Lucide icons rasterized from `boat_ui_icons.gd`),
  `StatBar`, `BoatPreview` (3D boat in its own World3D), `SeaChart`, `FishIcon`. Display-only data (level, durability, fuel,
  gear, location) is in `BoatSettings` "Boat panel"; real data: speed, hold weight/counts, rarest catch (`FishSpecies.rarity`),
  fishing status. `Gradient.set_color(i)` after `add_point` edits the wrong point: set `offsets`/`colors` together.
- The panel has a window bar (drag = `AnchoredPopupWindow.begin_drag/update_drag`, double click = `reset_layout`) and a corner grip on
  the side away from the cube (resize = change `ui_scale` between `min_scale` and `max_scale`, proportions fixed, top edge fixed).
  The user's screen position (not an offset: the widget does not follow the cube) and scale are saved
  under the `settings_section` (`boat_panel`). Drag maths take screen pixels as arguments so tests can drive them.
- The boat panel (`BoatPanel`) is the content of `Interface/BoatPopup`, an `AnchoredPopupWindow`: its OWN native desktop window
  beside the cube the FIRST time it opens (left, flips right, inside `screen_get_usable_rect`); after that it is an independent desktop widget: it stays where the user put it (screen position saved under `settings_section`, `follow_anchor` = false), the cube moving does not move it, double click on the bar resets it beside the cube. It is
  not drawn inside the cube window, so it needs no passthrough region and has no size limit. Window flags that matter on
  Windows: `unfocusable` (no taskbar button, never steals focus, still gets clicks), `transient` (inherits the cube's
  always-on-top; never set `always_on_top` on it, the engine refuses transient + on top), and the class hides it while the cube
  window is minimized (it is not OS-owned). A native window that is hidden and shown again keeps a viewport
  that is not attached to the new OS window (empty, invisible) until its size changes, so `_reattach_viewport()` bumps the size
  by one pixel and back after every show; do not remove it. Placement maths is the pure `PopupPlacement`; the anchor is
  `MouseRegionController.get_silhouette_bounds()`, passed in by `main.gd`. Check it with `tests/game/inspect_boat_panel.tscn`.
- Double click opens the boat panel; rotation reset is only in the right-click menu.
- The hold is saved through `SettingsManager` (section `game`, key `hold`, species display name -> count).

## Day/Night Rules (time of day from the PC clock)

- The pure `DaylightModel.evaluate(hour, DaylightSettings, day_ambient)` maps a LOCAL clock hour to a `DaylightModel.State`
  (ocean-local light direction, sun energy, ambient, caustic scale, brightness x color tint). Tuning is `DaylightSettings`
  (`resources/ocean/default_daylight.tres`), never constants in code.
- `DaylightSystem` (wired by `main.gd`) reads `Time.get_datetime_dict_from_system(false)`, i.e. the OS time zone incl. DST, or
  UTC + `utc_offset_hours` when `use_system_time_zone` is off, at most every `update_interval` s, and calls `OceanRoot.set_daylight()`.
  It also dims `KeyLight` and the environment ambient above the water. `set_hour_override(h)` pins the hour for previews.
- `OceanRoot` stores the state and re-applies it to every material, including ones registered later; only uniforms change.
  Shaders use `ocean_daylight_tint` (multiplies water colour, backdrop, surface, edges) and `ocean_sun_energy`; their defaults are the
  midday look, so a material nobody updated looks as before. New water-coloured shaders must multiply by `ocean_daylight_tint`.
- Controls: right-click menu "Day/Night Cycle" (check, saved as `daylight/enabled`) and the "Time of Day" submenu (PC clock, dawn,
  noon, dusk, midnight presets); F5 / Shift+F5 step the preview hour by +-1 (`DaylightSystem.step_hour`, wraps 0..24; a negative
  override means "follow the clock", so always wrap first). The preview is not saved: a restart follows the clock. F3 shows the time.
- Sunrise/sunset are fixed hours in the settings; they are not computed from latitude (no location data).

## Wave Rules (learned in Phase 2)

- Wave data lives only in `WaveSettings`. Never hard-code wave numbers in a shader or script;
  shaders include `waves.gdshaderinc`, the CPU uses `WaveSampler` on the same packed arrays.
- Keep `MAX_WAVES` (shader) equal to `WaveSettings.MAX_LAYERS` (a test enforces it).
- Anything that follows the water must use ocean-local XZ and the phases from `WaveController`.
- Total wave amplitude must stay below `OceanBounds.WAVE_MARGIN` (culling + passthrough headroom).
- Waves are Gerstner (`WaveSettings.choppiness`); `evaluate_ocean_surface()` and `WaveSampler` mirror each other. Sideways motion
  fades to zero at the walls. `evaluate_ocean()` is the plain heightfield; use `ocean_wave_height_at()` / `sample_height()` for the
  height above a point, and `sample_height_approximate()` for cheap many-per-frame queries (fish).
- Foam (Jacobian + wall lapping) and ripple normals are surface-fragment only (`surface_detail.gdshaderinc`); ripples are not
  seen by the CPU. Noise scroll speeds must be multiples of 0.256 cells/s (seamless clock wrap).
- Headless Godot draws nothing: shader compile/GPU output must be checked in a real window.

## FFT Sea Rules (ported from GodotOceanWaves, MIT)

- With `WaveSettings.fft` set and a GPU device present, `OceanFft` (scripts/ocean/fft/, shaders/compute/ocean_fft/) replaces the
  Gerstner sum inside `evaluate_ocean_surface()`. Headless or `fft.enabled = false` uses the Gerstner layers, so headless tests
  do NOT exercise the FFT: run `tests/ocean/inspect_ocean_gpu.tscn`.
- The CPU (`FftHeightField`) samples an asynchronous readback of the displacement maps (a few frames old, never a blocking
  readback). It mirrors the shader's FFT branch; change both together.
- Heights are soft-limited to `OceanBounds.WAVE_MARGIN`; sideways motion fades to zero at the walls.
- `OceanFft.MAP_SIZE` must equal `MAX_MAP_SIZE` in fft_compute.glsl. D3D12 needs exact push constant sizes.
- Wave frequencies are snapped so the sea loops at the 1000 s clock wrap. Tune in `default_waves.tres`, never in shaders.
- The simulation runs at `updates_per_second`, or `low_power_updates_per_second` in LOW_POWER (wired in `main.gd`).
- Keep `shaders/compute/ocean_fft/LICENSE` with the ported code.

## Desktop Rules (learned in Phase 1)

- The mouse-passthrough polygon is also the visible region on Windows. Anything drawn
  outside it is clipped: register menus, tooltips, overlays and effects with
  `MouseRegionController` (`set_extra_region` / `request_full_window`).
- Keep content scaling off so viewport pixels equal window pixels.
- Never set `Engine.max_fps = 0` to pause (that means unlimited).
- Add a recovery path (tray or global hotkey) before any full click-through mode.
- Godot 4 has no battery API (`OS.get_power_state` does not exist).

## Performance Rules

Ambient 30 FPS, interactive 60 FPS, low power 15 FPS. Avoid GPU readbacks, per-frame mesh
rebuilds, per-frame allocations and fullscreen transparent windows. Profile before adding render passes.

## Code Style

PascalCase classes and node names; snake_case files, functions, variables; UPPER_SNAKE_CASE
constants; explicit return types; typed exports; document coordinate spaces and units; one
responsibility per script. `debug/gdscript/warnings/untyped_declaration` is on: keep the
project warning-free.

## Workflow

Before changing code: inspect existing files, read the relevant docs, identify conflicts and
describe the change. After: list new/modified files, explain setting changes, give test
instructions, report **actual** test results separately from unverified behaviour, and
document limitations. Do not implement unrelated milestones in one change.

Run before finishing:

    godot --headless --path . --import
    godot --headless --path . res://tests/desktop/test_phase1.tscn
    godot --headless --path . res://tests/ocean/test_phase2.tscn   (shader/GPU checks need the real-window inspect scene)

## Milestones

M01 transparent app, M02 interactive cube, M03 dynamic passthrough (**done, Phase 1**),
M04 ocean geometry, M07 animated waves, M08 synchronized boundaries (**done, Phase 2**),
M05 opaque shell, M06 underwater shading, M09 caustics (basic) (**done, Phase 3**),
M10 boat, M11 fish (**done, Phases 4 and 5**) ->
M09 remaining lighting, M12 environment art,
M13 effects, M14 desktop product features, M15 optimization, M16 release.

## Definition of Done

Meets the requested behaviour; follows the architecture; no compile errors or warnings;
setup and test procedure documented; performance implications noted; preserves desktop
transparency and ocean-local simulation; works under arbitrary rotation. Execution and
exported-build verification are reported separately.
