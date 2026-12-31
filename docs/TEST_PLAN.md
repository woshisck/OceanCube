# Test Plan — Phase 0 / 1 / 2 / 3 / 4 / 5

Engine: Godot 4.8-dev custom build (see `ENGINE_VERSION.md`), Windows 11, single
3840x2160 monitor, NVIDIA RTX 3080, D3D12 + Mobile renderer.

Legend: **PASS** = executed and verified. **PARTIAL** = part verified, part needs a human.
**TODO** = not verified, needs manual testing. **N/A** = not implemented in this phase.

## 1. Automated tests

### 1.1 Headless logic suite

    godot --headless --path . res://tests/desktop/test_phase1.tscn

Exit code 0 means all checks passed. Phase 1 scans production scripts for misplaced frame ordering,
global render settings, desktop dependencies on game types and scene or clock access in simulation code.
It also checks that test roots extend `res://tests/isolated_scene.gd` so each process gets temporary
settings. Only the explicit `--persist=write` and `--persist=read` window checks share `user://inspect_window_layout.cfg`.
Failures identify the file and a fix. Native window behavior is covered by 1.2.

Covers: scene wiring, cube mesh (24 vertices, 12 triangles, six colors, clockwise
winding), rotation direction, 360 degree and past-90 degree rotation (no clamp, no
gimbal lock), quaternion normalization, inertia and settling, pause-before-release
cancels the fling, animated reset, passthrough polygon (contains all projected
corners, excludes window corners, margin, follows rotation and zoom, 144-orientation
sweep, full-window override, extra regions), input state machine (click vs drag
threshold, double click, middle drag, menu, wheel zoom and clamps, F3, focus loss),
performance mode transitions and FPS caps, settings round trip.

This suite found and fixed three real bugs during development: reversed cube face
winding (faces would have been culled), a stale rotation value saved at the end of
inertia, and `ConfigFile` error spam on missing keys.

### 1.2 Real-window inspection (not headless; opens a window for ~25 s)

    godot --path . res://tests/desktop/inspect_real_window.tscn -- --out=C:/path/frame.png

Last run results, all executed in a genuine native window:

| Check | Result |
|---|---|
| Native `borderless`, `transparent`, `always_on_top` flags (queried from the OS window) | PASS — all true |
| Default placement | PASS — bottom-right, 32 px from the usable-area edges |
| Rendered frame alpha: corner pixel / center pixel | PASS — 0.00 / 1.00 (41% transparent, 47.5% opaque, 11.6% partial) |
| Rendered frame looks correct (coloured faces, margin polygon, overlay) | PASS — viewed |
| Adaptive FPS measured: ambient / interactive / after idle / low power | PASS — 30.0 / 60.3 / back to AMBIENT / 15.0 |
| Synthetic left drag through the real viewport (overlay must not eat input) | PASS — PENDING -> ROTATING -> IDLE, orientation and polygon change |
| Inertia settles on its own | PASS — velocity 0 after ~1.5 s, repeatable |
| Double click resets rotation | PASS |
| Right click opens menu, polygon becomes full window, restored on close | PASS |
| Settings survive a real process restart (size, position, topmost, zoom, rotation) | PASS |

### 1.3 Phase 2 suites

    godot --headless --path . res://tests/ocean/test_phase2.tscn         (or: Run_OceanCube.bat test)
    godot --path . res://tests/ocean/inspect_ocean_gpu.tscn -- --out=C:/some/dir   (real window, ~20 s)

Headless suite, last run **46 checks, 0 failures**: resources load; default waves match the spec;
max displacement 0.130 fits the 0.15 culling/passthrough margin; `MAX_WAVES` in the shader include equals
`WaveSettings.MAX_LAYERS`; CPU sampler matches the design-doc formula (including after 30 simulated days;
phases stay wrapped after a year); analytic gradient matches finite differences; surface mesh counts
(96 cells = 9,409 vertices / 18,432 triangles as in the spec); every triangle is front-facing (clockwise);
walls + floor + surface form a **closed watertight shape** (every edge shared by exactly two triangles,
so no cracks and no T-junctions); displaced wall tops meet the displaced surface edge exactly; clock,
pause, time scale; surface and wall materials always receive identical phases that equal the CPU
sampler's; rotating the diorama does not change wave heights.

Real-window run, all executed on the RTX 3080 (D3D12, Mobile):

| Check | Result |
|---|---|
| Both water shaders compile and render | PASS |
| **GPU vs CPU parity** through the shared include (64x64 probe): height / d/dx / d/dz | PASS, worst difference 8.6e-6 / 8.7e-6 / 8.5e-6 (the 16-bit encoding floor; tolerance 5e-5) |
| Transparent outside, opaque inside at 8 orientations (default, top-down, side-on, from below, upside down, +2.5 s, zoomed side-on, normals debug) | PASS |
| Visual review of the contact sheet: wavy surface, walls stay connected to it (no cracks in the zoomed side view), waterline highlight, closed shape from below | PASS (viewed) |
| Cost: 2 draw calls, 8,960 primitives, 1.33 ms process time, 30 FPS ambient | measured |

Not verified for Phase 2: GPU frame time (only CPU process time was read), visual quality at other
window sizes, long-run behavior beyond the simulated-time maths.

### 1.4 Phase 3 suites (underwater rendering)

    godot --headless --path . res://tests/ocean/test_phase3.tscn         (or: Run_OceanCube.bat test)
    godot --path . res://tests/ocean/inspect_water_optics.tscn -- --out=C:/some/dir   (real window, ~1 min)

Headless suite, last run **45 checks, 0 failures**: configuration (absorption red > green > blue, colors
darken with depth, sun points down, caustic texture assigned); every shader include has an include guard
and `water_optics` stays pure; the surface mesh carries the displacement mask; scene wiring (near layers and
opaque shell exist, shell reuses the same meshes, props inside the volume and below the wave troughs, every
material gets bounds / absorption / caustic map); `world_to_ocean` maps points and directions back to
ocean-local under an arbitrary diorama rotation + translation and is identical on all materials; the caustic
clock wraps at 1000 s and every scroll rate is an integer offset at the wrap; debug-view cycling; a CPU
reference of the ray-box distance.

Real-window run on the RTX 3080 (D3D12, Mobile), last run **0 failures**:

| Check | Result |
|---|---|
| All new shaders compile and render (surface, walls, shell, underwater objects) | PASS |
| **GPU vs CPU ray-box distance** through the production include (16 directions incl. axis-aligned x 8 positions) | PASS, worst diff 6.2e-5 (16-bit encoding floor; tolerance 1e-3) |
| **GPU vs CPU absorption blend** | PASS, worst diff 7.9e-6 |
| Transparent outside / opaque inside at 12 views (default, top-down, side-on, from below, upside down, roll 90, bottom-up, +3 s, 4 debug views, floor close-up) | PASS |
| **No interior holes**: 63 frames (12 random + 90/180/270 about each axis, each at 3 fixed animation times so failures reproduce); no pixel with alpha < 0.99 away from the silhouette edge. The boat is hidden for this sweep: its mast and sail stick out of the water and their anti-aliased edges over the desktop are legitimately partial alpha | PASS (0 pixels) |
| Visual review of the contact sheet and full-size frames: colored objects visible through the walls, depth gradient (cyan to blue to deep blue), reds fade first, sand tinted by depth, caustics on the seabed, thin waterline/edge highlights, not a solid plastic cube | PASS (viewed by me; subjective) |
| Cost: 19 draw calls, 30,368 primitives | measured |

Not verified for Phase 3: **frame time** (the inspect run does heavy CPU work between frames, so its FPS reading is
meaningless; re-measure with the real app and F3), GPU time, appearance on other GPUs / the Forward+ renderer,
a reviewer's opinion of the art direction, behavior with the window at other sizes.

### 1.5 Phase 4 suites (boat)

    godot --headless --path . res://tests/ocean/test_phase4.tscn         (or: Run_OceanCube.bat test)
    godot --path . res://tests/ocean/inspect_boat.tscn -- --out=C:/some/dir   (real window, ~1 min)

Headless suite, last run **29 checks, 0 failures**: the solver gives flat water -> no tilt, correct signs of pitch and
roll for four headings, and hull axes that follow a tilted plane at 12 headings (slope error < 0.004); wake mesh is
front-facing and trails from the stern; the boat sits on the resting water level inside the ocean; the whole route keeps
the hull inside the walls and the boat faces its direction of travel; the mast tip at the highest wave fits the
passthrough headroom; over **120 s at 60 FPS** the hull stays within 0.0146 of the mean surface under it
(limit 0.02), the largest single-frame height step is 0.0022 (limit 0.004), tilt stays under 17 degrees, no NaN;
the result is the same at 60 / 15 / 5 FPS (errors 0.010 / 0.009 / 0.005) and a 30 s frame does not overshoot;
rotating the diorama leaves the boat's ocean-local pose unchanged and attached.

Real-window run (RTX 3080, D3D12, Mobile), last run **0 failures**:

| Check | Result |
|---|---|
| Boat, wake and the changed water shaders render | PASS |
| Visual review of the contact sheet and top-down frame: boat sits on the surface, tilts with the waves, wake trails behind it, visible from every orientation tested (default, top-down, side-on over 3 s, from below, upside down, roll 90) | PASS (viewed by me; subjective) |
| Every visible pixel is inside the mouse-passthrough polygon, 33 orientations (24 random + 90/180/270 about each axis) | PASS (0 pixels outside) |

A real-window run found a bug the headless suite could not: the boat's `_process` was missing, so it stood still in
the real app although all headless checks (which call `advance()` by hand) passed.

Wake containment: the wake is 2.3 units long, so at the route extremes it would poke through a wall; the shader
now fades it out near the walls, and `inspect_boat` checks the four extremes top-down (0 pixels outside the footprint).
While adding the hole sweep for fish I also found the first version of that sweep failed intermittently because of the
boat's anti-aliased mast edges (not a water leak); it now hides the boat and freezes the animation.

Not verified for Phase 4: how the motion *feels* (smoothness by eye at 30 / 60 FPS); GPU frame time; the wake
at tight turns (it is a straight strip behind the boat).

### 1.7 Camera change: orthographic to perspective

The camera is now perspective (see `CameraZoom`). Re-run after the change: all five headless suites (72 / 46 / 46 / 29 / 50
checks, 0 failures; the polygon-corner check in `test_phase1` now covers the cube plus wave margin, because the boat
headroom box legitimately projects past the window edge), and the real-window scenes `inspect_water_optics` (GPU/CPU
parity, 63-frame hole sweep, 0 failures), `inspect_boat` (33-orientation polygon coverage and wake containment, 0 failures)
and `inspect_fish` (0 failures), plus `inspect_ocean_gpu`. I viewed the contact sheets: a real 3D cube, per-pixel
optical distance looks right in the debug view. Not verified: motion feel at the zoom extremes (4 and 9), where the
perspective is strongest / weakest.

### 1.6 Phase 5 suites (marine life)

    godot --headless --path . res://tests/fish/test_phase5.tscn          (or: Run_OceanCube.bat test)
    godot --path . res://tests/fish/inspect_fish.tscn -- --out=C:/some/dir    (real window, ~1 min)

Headless suite, last run **50 checks, 0 failures**. It runs the real scene for **120 s of simulated time at 30 FPS**
with 23 fish (16 schooling, 4 roaming, 3 exploring) and checks every frame: no NaN; every fish stays inside the bounds,
below the *animated* water surface, above the seabed and outside every rock/coral/ball; no fish exceeds its maximum
speed; **zero hard-limit corrections** (steering alone kept them in); the fastest body turn is 4.5 rad/s (cap 4.5);
the laziest fish travelled 20 units; the school stayed together (mean distance from its center 0.19) without
overlapping (closest pair 0.063); each striped fish rested next to a rock or coral at least once. Also: same seed gives
identical results, a different seed does not; 15, 60 and 5 FPS runs stay contained; the species resources, the
procedural fish mesh (length, orientation, tail-wag mask 0 at the head and 1 at the tail, unit normals), click selection
(hit, miss, signal) and ocean-local placement.

Cost (measured in the headless debug run on this PC): the simulation plus upload averages **1.6 ms per frame**, 99th
percentile 2.6 ms; single frames occasionally take 10-20 ms (OS noise, not repeatable between runs).

Real-window run (RTX 3080, D3D12, Mobile), last run **0 failures**:

| Check | Result |
|---|---|
| Fish shader compiles and renders | PASS |
| Every MultiMesh instance transform equals the simulated position; phase, variation and selection flag are uploaded | PASS |
| Clicking the centered fish selects it; the highlight brightens the fish by 29% around it | PASS |
| Every visible pixel inside the passthrough polygon, 20 random orientations | PASS (0 pixels outside) |
| Visual review of contact sheet and close-ups: school, roaming and striped fish are readable against the water, tails bend, stripes and eye spot show | PASS (viewed by me; subjective) |
| Cost: 26 draw calls, 34,672 primitives | measured |

Not verified for Phase 5: how the motion *feels* ("organic" is subjective; I only measured smoothness limits), the tail
wag in motion (only still frames viewed), GPU frame time, power use, behavior with other species counts.

### 1.8 Fishing suite (hook, bite, reel; boat panel; deck)

    godot --headless --path . res://tests/game/test_fishing.tscn          (or: Run_OceanCube.bat test)
    godot --path . res://tests/game/inspect_catch.tscn -- --out=C:/some/dir      (real window, ~40 s)
    godot --path . res://tests/game/inspect_boat_panel.tscn -- --out=C:/some/dir (real window)

Headless suite, last run **98 checks, 0 failures**. The fishing loop: a hook hangs under the water; after the bite delay the
**nearest swimming fish** is called; it swims to the hook at top speed, attaches, and is reeled to the boat while the hook rides
on its mouth; the catch counts (hold, deck, save) only when it arrives; the hook glides back and the loop repeats with a different
fish each time, with zero hard corrections. A fish that does not reach the hook in time is released and swims on; with nobody in
range nothing is hooked; a huge time step only calls one fish; same seed gives the same bites, another seed does not.
Fish: a caught fish stops and others ignore it; a **respawned fish enters at the edge of the ocean**, tiny, heading inward, and
reaches full size while swimming in. The pull-in path (follows a moving boat, faces it, shrinks at the end, `catch_completed` once).
The per-species hold (counts, weight, round trip, bad data). In the real scene: the hook is under the water below the rod tip, the
rig draws line and hook, the rod is part of the hull and lower than the mast, double click opens the panel without touching the
rotation, the panel (layout of `FishingBoatUI/FishingBoat.html`) shows name / type / level / speed in knots / capacity / gear / location / hold weight / count / rarest catch / fishing status in its own native window (the cube's passthrough
polygon is untouched), a real catch updates it, the menu entry works, a hooked fish cannot stay selected, the deck shows at most 8 fish (new
ones replace the oldest, children of the hull), and hold and deck survive a restart. Changed behaviour: **double click no longer
resets the rotation** (use the right-click menu).

Boat panel window (`inspect_boat_panel.tscn`, RTX 3080), last run **0 failures**: the panel is a native window next to the cube
silhouette (gap 12 px, no overlap), exactly as big as its content, transparent in the rounded corners; it follows when the cube
window moves and when it is resized; at the left screen edge it flips to the right; it stays inside the usable screen area; it
is hidden while the cube window is minimized and returns on restore; the window style read through Win32 is NOACTIVATE +
TOPMOST (like the cube), no APPWINDOW, so no taskbar button. Window bar and grip: dragging moves the widget by the same amount and
the offset survives the cube moving, dragging far off-screen keeps it on the monitor, reset (double click on the bar) puts it back, the
grip scales it between 0.5 and 1.5 keeping the top and cube-side edges, and position and scale are saved; **the widget no longer follows the cube** (moving or resizing the cube leaves it where it is; reset puts it beside the cube again) (driven by calling the drag
methods with screen coordinates, not with a real mouse). `test_phase1` covers the placement maths (left, flip, taskbar,
top edge, second monitor, oversized popup). **Not verified:** clicking the X button of the unfocusable window with a real mouse
(the engine returns MA_NOACTIVATE, "process mouse messages"), mixed-DPI monitors, Escape (an unfocusable window gets no keys;
double click or X closes it). Regression found by the user: after closing, the panel never reappeared (the reopened native
window's viewport was not attached: its texture was null); fixed and covered by the reopen check in `inspect_boat_panel`.

Real-window run (`inspect_catch.tscn`, RTX 3080), last run **0 failures**: the hook hangs under the water; the nearest fish was
called (1.3 units away), reached the hook and was reeled in; the uploaded MultiMesh transform of the hooked fish follows the
simulation; the fish that was swimming in the scene is gone afterwards (not a copy); 8 deck instances read back above the
waterline and below the mast top; no visible pixel outside the passthrough polygon during the fishing and with a full deck, rod
and line over 24 orientations. Viewed frames (5-moment strip): rod and line, the called fish swimming to the hook, the fish
hanging on the line, reeled in, landed; the deck pile reads clearly. Everything is small at the default window size (the hook is
only a few pixels), so look at it with Ctrl+wheel zoom.

Not verified: the tail thrash and roll at real size, caught fish at zero scale in the MultiMesh, the respawned fish growing at the
edge in a real frame, and whether the pace feels right (6-20 s bite delay, up to 8 s to swim to the hook, 1.3 s reel, 10-25 s
respawn are first guesses). `inspect_boat.tscn` was not re-run after the rod was added; `inspect_catch.tscn` covers the polygon
for the rod and line over 24 orientations.

### 1.9 Procedural seabed, boat travel and sea chart

    godot --headless --path . res://tests/world/test_seabed.tscn
    godot --path . res://tests/world/inspect_seabed.tscn -- --out=C:/some/dir   (real window, ~40 s)
    godot --path . res://tests/world/inspect_chart.tscn -- --out=C:/some/dir    (real window, ~25 s)

The headless suite checks that the map is deterministic per seed, stays in its height band, has relief, repeats every
period and has no seam; CPU sampling matches the GPU texel; props never overlap, stand on the ground and inside their band; the
visibility query is the same one period further. Boat travel: no destination = no movement; one arrival; anchors within the arrival
radius; top speed never exceeded; the scenery slides south when sailing north; the bow never turns faster than the turn rate and the
boat hardly moves while pointing away; 15 / 30 / 60 / 144 FPS end within 0.003 units of each other; cancelling brakes to a stop. In the
scene: the seabed is a child of the ocean, the old props are hidden, no obstacle sphere pokes out of a wall at 200 random places, the
world a whole number of periods away looks identical, and fish stay above the seabed on a 120 s journey. Two schools
advance at different times and follow the same movement exactly once. Restoring a saved location must leave new fish
near their spawn points, and the reef must follow the boat within the same frame when travel resumes.

Real window (RTX 3080): at anchor two frames a second apart are identical (mean difference 0.0000, waves/fish/boat frozen), while sailing
they differ (0.002), they are identical again after anchoring; 12 views (3 orientations x 4 places) show **no visible pixel outside the
passthrough polygon**; the chart widget opens from a double click on the small chart as its own native window, does not overlap the boat
panel or the cube, is inside the usable area, a left click sets the destination (north-east click = north-east destination), the boat
sails, a right click drops it and the boat stops, the wheel zooms, closing the boat panel closes the chart, the chart draws after being
reopened. Viewed frames: reef with rocks, coral and kelp from default, top-down and side views; chart with route, flag, distance and
time tag. **Not verified:** a real mouse on the chart (clicks were delivered by calling the input handler), how the speed (0.15 units/s =
about 40 s to cross the cube) feels, startup cost in an exported build (the map takes about 0.9 s in this debug build), the fish drift with the
scenery (checked by population / recycling counts, not by eye over a long journey).

## 2. Manual acceptance checklist (DESK-001 … DESK-012)

Phase 1 is **not complete** until these are checked by a person, ideally on an
**exported** build (see section 3). Status reflects what has actually been verified so far.

| ID | Test | Status | Notes |
|---|---|---|---|
| DESK-001 | Launch: no rectangular background | PARTIAL | OS transparency flag and alpha 0 in the rendered frame are verified. A screenshot of the real desktop could not be taken (blocked by antivirus), so confirm by eye. |
| DESK-002 | Click a transparent corner: app below receives it | **TODO** | Needs a real mouse. Native passthrough polygon is applied, but delivery to other apps has not been observed. |
| DESK-003 | Rotate 360 degrees: input region follows silhouette | PARTIAL | Polygon math verified at 144 orientations; enable the overlay (F3) to see the magenta outline, and click just outside the cube while rotated. |
| DESK-004 | Drag window with middle mouse: smooth movement | **TODO** | Drag logic is unit tested; real middle-button drag not exercised. |
| DESK-005 | Wheel resize: ocean stays centered | PARTIAL | Resize+recenter logic and clamping tested; test on the real desktop. |
| DESK-006 | Context menu fully visible | PARTIAL | Menu opens, polygon switches to full window. Confirm visually near all four window edges. |
| DESK-007 | Disable always-on-top: normal window ordering | **TODO** | Flag toggles; behaviour against other windows not observed. |
| DESK-008 | Restart restores settings | PASS | Verified across a real restart. |
| DESK-009 | Disconnect monitor: window recovers on-screen | **TODO** | `validate_position()` handles missing screens, only one monitor available here. |
| DESK-010 | Mixed-DPI monitor movement | **TODO** | Not handled; polygon assumes 1:1 viewport/window pixels. |
| DESK-011 | Full click-through | **N/A** | Deliberately not implemented: it needs a recovery mechanism (system tray or global hotkey) first. |
| DESK-012 | Extended idle: no resource growth | **TODO** | Run for hours with the overlay on and watch Mem / VRAM. |

### Quick manual smoke test (5 minutes)

1. Launch. Expect a coloured cube bottom-right and nothing else; no window frame.
2. Click empty space beside the cube (but inside the old window square): the desktop or
   the app underneath must react, not Ocean Cube.
3. Left-drag the cube, flick it, let it spin down; right-click > Reset Rotation. Double-click opens the boat panel.
4. Middle-drag to move the window to another corner and (if available) another monitor.
5. Mouse wheel over the cube: window grows/shrinks around its center. Ctrl+wheel zooms.
6. Right click: menu; toggle Always on Top and Low Power Mode; Debug Overlay (or F3).
7. Quit from the menu, relaunch: position, size, rotation, zoom restored.

## 3. Not done yet

- **Exported Windows build**: no export preset exists, export templates were not checked.
  Roadmap Phase 0 "Configure export presets" and Phase 1 "Test exported application"
  are open items.
- Multi-monitor testing.
- Phase 2 acceptance (design doc 29): "no missing geometry from normal viewing angles" and "animation
  remains smooth" are verified from still renders only; watch it animate while rotating and tell me
  if anything flickers or pops.
- Performance targets (CPU < 2 %, RAM < 300 MB, idle power) were not measured; only the
  frame caps were. The debug overlay showed about 100 MB RAM / 56 MB VRAM at startup on
  the placeholder scene, which says little about later phases.

## 4. Known limitations

1. **No automatic battery saver.** Godot 4 has no power-state API; it needs the optional
   GDExtension (Win32 `GetSystemPowerStatus`). Low Power is manual (context menu).
2. **No Locked / full click-through modes, no system tray, no global hotkey.** Click-through
   needs a recovery path first (design doc 10.5).
3. **Window size presets** (Tiny … Showcase) are not in the menu; the wheel is the only resize.
4. **Mixed-DPI** is unhandled (1:1 mapping assumed, content scaling is off on purpose).
5. **Windows draws only inside the passthrough region**, so the polygon is a conservative
   convex hull plus a 14 px margin. Silhouette edges outside the cube's own anti-aliasing
   are not smoothed by the OS region, and while the context menu is open the whole window
   (including transparent corners) is clickable.
6. **Debug overlay widens the polygon** to include its text box (otherwise Windows would clip it).
7. **Middle-button drag is manual** (global cursor delta), not `Window.start_drag()`.
8. `InteractionController.clicked` (object selection) has no consumer yet.
9. **Engine is a custom dev build**, not a pinned stable release.
10. **Phase 3 underwater look is a prototype**: absorption is physically motivated but artistic (an in-scattering
    term is faked by blending toward the water color); no refraction, no real reflections, no foam,
    no light shafts, no shadows. Ocean dimensions are fixed by `OceanBounds` (the passthrough polygon
    depends on them); only grid density, colours, absorption, light, caustics and waves are configurable.
11. Ocean-space shader state (bounds, colors, `world_to_ocean`) and wave data are **per-material uniforms** pushed
    by `OceanRoot` / `WaveController`, not global shader parameters (avoids editing project settings). New
    underwater materials must be created through `OceanRoot.make_underwater_material()` or registered with
    `register_ocean_material()`, otherwise they will not receive updates. `OceanRoot` must keep scale 1.
12a. Optical distance uses the **flat** top of the water volume (y = +2); the wave displacement (+-0.13) is ignored
    for absorption, which is invisible but not exact. Props must stay below y = 1.87.
12b. The caustic noise texture is generated asynchronously at startup (first frame or two show no caustics).
12d. **Boat**: a placeholder built from primitives (no GLB imported). It stays in the middle of the cube and the seabed
    scrolls past it (see 1.9; the player picks destinations on the sea chart), the wake is a straight strip behind the stern with a fixed V pattern (no
    interaction with the surface), and the hull is not affected by absorption (it is a normal lit material).
    The passthrough polygon now reaches 1.0 unit above the water to fit the mast, so the clickable area above
    the cube is slightly larger.
12e. **Fish**: procedural low-poly placeholders (no GLB). Only three behaviors exist (school, roam, explore); there is no
    FLEE / FEED state, no reaction to the boat, no interaction with selection beyond the highlight, and fish
    steer around bounding *spheres* (the tall coral reserves a larger area than it occupies). The simulation costs
    about 1.6 ms per frame in a debug build; not yet profiled in an exported build or on battery.
12c. The sand slab seen from below (through the transparent floor) looks like a flat tan plate.
12. Wireframe view is for debug builds only (needs `set_debug_generate_wireframes`).
13. Folders for later phases (`assets/`, `shaders/`, `resources/`, …) are intentionally not
    created yet; the git repository is not initialised.

## Fish CPU comparison and hidden-window GPU work

Run in a separate window with the GPU ocean active. Set `SKILL` to the absolute
path of a game-performance-optimization checkout containing `godot_probe.gd`.
Use a fresh output filename and keep the window focused for the capture.

```sh
godot --headless --path . --import
godot --path . --script "$SKILL/scripts/godot_probe.gd" -- \
  --probe-scene=res://tests/performance/profile_fish.tscn --probe-focus \
  --probe-frames=120 --probe-out="$PWD/fish-profile.json"
python3 "$SKILL/scripts/summarize_frame_probe.py" fish-profile.json --warmup 20 --require-keep
godot --path . res://tests/ocean/inspect_ocean_gpu.tscn
```

The optional scene runs two independent simulations alongside the normal game.
Both receive the same seed, live waves and fixed 1/60 s step. The control always
queries the surface. The candidate skips queries only where the lowest possible
trough cannot affect steering or clamping. Each FFT phase alternates which copy
runs first. A mismatch in positions, velocities, orientations, states or hard
corrections invalidates the rest of the capture. Only the simulation step is timed.

On an M5 Pro with Godot 4.7.1, Mobile and Metal, 100 focused pairs gave medians
of 326 and 199 microseconds, with a paired median saving of 127 microseconds.
The candidate was faster in 100 pairs. The scene adds both copies to each frame,
so measure overall frame pacing separately in the normal game.

With drawing disabled the clock still advances and the CPU uses the last FFT
height field. The GPU check verifies that FFT submissions pause and resume.
A local hidden-mode run observed zero dispatch batches over 12 ticks, down
from 12, and normal updates after restoration. Windows D3D12, exported builds
and battery life require separate measurements.

## FFT sea (ported from GodotOceanWaves)

Supersedes the "no foam" limitation above. Run `tests/ocean/inspect_ocean_gpu.tscn` in a real window: it compares the CPU
height copy with the shader and renders the views. By eye: crests move without popping at the walls, the boat sits on the
water, foam appears and fades. Set `fft.enabled = false` in `resources/waves/default_waves.tres` to compare with Gerstner.

Limitations: the boat's heights trail the picture by a few frames; the whole spectrum simulation runs even while the
diorama is idle; sea spray, sky reflection map and fog from the reference are not ported; GPU cost is not profiled.

### Fish model checks

[Model lineup](fish_models.png) shows tropical, reef and striped fish at equal display lengths.
Each species resource in `resources/fish` assigns a GLB to `model`. Clear that field to
use the procedural body and palette. For replacements use a single identity mesh,
nose toward -Z, Y up, centered on Z and sized to body_length. Keep one surface,
vertex colors, normals and UVs (Godot U is wag weight and V is fractional length).
The school and deck share this mesh. No runtime texture or skeleton is required.

Run `godot --headless --path . --import` and then
`godot --headless --path . res://tests/fish/test_phase5.tscn` to check mesh data.
Run `godot --path . res://tests/fish/inspect_fish.tscn -- --out=C:/Temp` with an
existing output directory to inspect underwater colors, selection and clipping.
Catch a fish in the main scene to check its matching deck model.

### Surface reflection trial

[Before and after at noon](water_comparison.png) shows 32 and 65 degree tilt with
the wave clock set to 15 seconds. Boat and fish movement can vary between runs.
In `resources/ocean/default_ocean.tres`, under Surface, adjust Reflection Detail
to soften the normals used by the sky and sun. Slope Opacity controls how much
the steep faces obscure the seabed. Sun Roughness and Scatter Strength apply to
FFT waves. Ripple Strength and Glint Strength apply to the Gerstner fallback.
Restart the scene after editing the resource to rebuild the material.

Run `godot --path . res://tests/ocean/inspect_ocean_gpu.tscn` and
`godot --path . res://tests/ocean/inspect_water_optics.tscn` in a real window.
Check that steep waves retain detail, fish remain visible from above and the
desktop only shows outside the cube.

### Wooden fishing cutter

[Model preview](wooden_cutter.png). The ocean and boat panel use
`assets/models/boats/wooden_cutter.glb` through `BoatModel.create_hull()`.
The model uses one vertex-colored surface. The rod is separate so the line
shares its endpoints. No boat settings changes are required.

Run `godot --headless --path . res://tests/ocean/test_phase4.tscn` to verify
the imported dimensions and buoyancy. Check clipping and the panel with
`godot --path . res://tests/ocean/inspect_boat.tscn` and
`godot --path . res://tests/game/inspect_boat_panel.tscn`.

### Night and boat lantern

Enable Day/Night Cycle and choose Time of Day > Midnight. Compare the
[tilted and side views](lantern_shaft.png). Rotate the cube while sailing.
The short amber shaft should stay below the cabin lamp in either water style.
At Noon the lantern, reflection and shaft should disappear. Return to PC Clock.

OceanConfiguration > Night controls Night Mix, Night Opacity, Lantern Shaft
Length (ocean units) and Lantern Shaft Strength. Zero strength hides the beam.
BoatSettings > Lantern controls color, range and energy. One shadowless
OmniLight3D lights the hull. The surface reflection and underwater scattering
share its position and energy. The beam uses the visible water segment and
a soft cone approximation without ray marching or an extra render pass.
It does not simulate refractive bending or cast underwater shadows.
The panel retains its own studio lighting. Run the daylight, boat and optics
checks above after changes.

### Painted Sea comparison

[Original and Painted Sea](painted_sea.png) shows noon from two angles.
Use F6 > Water style > Painted Sea to switch live. Pause waves in the tuning
panel for a direct comparison. Whitecaps varies crest coverage, keeping
contact foam when calm. Painted color strength adjusts surface opacity and
color. Higher settings hide more of the seabed. F6 saves overrides under
`water_tuning`. Default colors live in OceanConfiguration > Painted Sea.

The reference is Ang et al., [The Technical Art of Sea of Thieves,
section 1.1](https://doi.org/10.1145/3214745.3214820). This adaptation uses
existing displacement, FFT foam history and procedural noise. An ellipse
follows the centered boat. There is no depth buffer intersection pass,
additional foam feedback buffer or Snell window. Check the F6 toggle at Noon, Dusk and Midnight, then return to
PC Clock. Run the GPU and optical tests listed above.

### Painted Sea underwater palette

[Before and after](painted_underwater.png) shows the surface style enabled on
both sides. At Noon, use F6 to toggle Painted Sea and vary Painted color
strength. Check the walls, shell, fish haze and seabed together. The shallow
turquoise should transition to blue at depth. The shell and walls
draw no caustics. Sail over a basin: the pattern must end with the seabed. At Midnight the toggle must still change the crest color, foam and underwater
gradient while the lantern stays lit. No new settings are required. Run the Phase 3 and water optics checks
above for material synchronization and transparency.
