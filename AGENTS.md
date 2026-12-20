This repository is a native, handmade Windows CAD B-rep topology viewer, 2D Arrange & Instructions studio, and exact 2D vector exporter written in **Odin** (with a companion native **C++17 Fusion 360 add-in exporter**).

You are operating as a systems programmer. Complexity is a bug. Every abstraction must pay rent in measurable simplicity, performance, or reliability.

## 1. Non-Negotiable Engineering Principles

* **UI/UX Bar (File Pilot / RAD Debugger / Blick):**
  * Instant cold boot, 144 Hz / sub-4 ms frame times, 0.0% idle CPU usage, zero UI freezes, pixel-snapped crisp layouts, at most 10 MB RAM for an empty app.
  * Never block the main UI thread on disk I/O, parsing, curve tessellation, or batch export.
  * Preserve first paint before D3D initialization, immutable save snapshots, and backward compatibility with saved `.plyp` projects.

* **One Clean Mechanism Over Dual Paths:**
  * Build one unified, hardware-native path that scales from 1 item to 200k items. Do NOT introduce size-threshold forks (e.g. separate CPU vs GPU codepaths) or preserve dead legacy fallbacks to satisfy implementation-coupled tests.
  * When replacing a subsystem, delete the obsolete codepath and update or delete tests that assert old internals.

* **Handmade First, Zero Package Managers:**
  * Never suggest or introduce package managers, build generators (CMake/Ninja/Meson), or remote dependency fetching.
  * Use Odin's `core:` and `vendor:` collections first (`vendor:directx/*`, `vendor:stb/*`).
  * Only vendor external libraries under `ext/` (`-collection:ext=./ext`) when rewriting makes no engineering sense. Never add a dependency for anything cleanly writable in under 300 lines of Odin.

* **No External B-Rep Kernel in the App:**
  * Never link OpenCascade, CGAL, or any external 3D solid modeling kernel into the executable.
  * Upstream CAD geometry arrives from Fusion 360 as flat `.brp0` binary dumps (`fusion_exporter/`).
  * In-app geometry edits are strictly **2.5D prismatic/planar** (thickness offsets, parallel face translation, 2D profile extrusions, 2D loop Booleans/offsets). Do NOT attempt 3D surface-surface intersections or 3D Booleans.

## 2. Repository & Package Structure

* **One flat application package (`package main`)** inside `src/`. Never split application code into sub-packages (`src/models/`, `src/views/`, `src/utils/`).
* **Domain-owned files**. Only split a file when a domain is genuinely distinct or requires an OS build tag (`*_windows.odin`).
* **Never use `@(private)` directives.**

```
repo/
├── AGENTS.md
├── UI_GUIDELINES.md               # Studios, keyboard contract, Inspector/palette rules
├── build.bat                      # Single build + shaders + vet + test entry point
├── tools/
│   ├── build.odin                 # Build and test driver
│   └── compile_shaders.odin       # Offline D3D11 SM5 shader compiler (.build/shaders/*.cso)
├── ext/                           # Vendored third-party libs ONLY (-collection:ext=./ext)
├── assets/                        # PlyPilot.rc, icon resources
├── fusion_exporter/               # Companion C++17 Fusion 360 add-in (.brp0) + C++ tests
├── tests/golden/                  # Tracked golden .brp0/.svg/.dxf/PNG reference inputs
└── src/                           # Single flat package: `package main`
    ├── main.odin                  # Entry point, App_State, Command tagged union, frame driver
    ├── base.odin                  # Arenas, math helpers, SIMD hashing, timers, logging
    ├── lanes.odin                 # T2: 16-slot SPMD Worker_Pool, lazy IO_Worker, Artifact_Cache
    ├── platform_windows.odin      # Win32 loop (WaitMessage 0% idle), WM_APP_WAKE, resize timer
    ├── trackpad_windows.odin      # Windows Precision Touchpad / Direct Manipulation
    ├── fonts_windows.odin         # System font discovery and glyph rasterization
    ├── ingest.odin                # Local HTTP server for Fusion 360 live push
    ├── brep.odin                  # BRP0 zero-copy loader, component analysis, tessellation
    ├── projection.odin            # Exact f64 planar projection, SVG/DXF export
    ├── diff.odin                  # Rigid-invariant B-rep diff & conflict solver
    ├── vector.odin                # M1: Vector_Space_State, Art_Curve, String_Pool, Contour_Table
    ├── vector_import.odin         # SVG/DXF artwork importer
    ├── vector_draw.odin           # Pass 1B 2D vector vertex batching & retention cache
    ├── drawing.odin               # 2D drawing tools, K3 fill/stroke encoding, Edit mode
    ├── paths.odin                 # 2D path Booleans, splitting, projection onto copies
    ├── clipper.odin               # 2D offset / profile solver
    ├── joints.odin                # On-demand 3D B-rep tab/slot/notch detection & 2D flags
    ├── effects.odin               # Component-owned slot rounding & tab/notch rib effects
    ├── fold.odin                  # 3D fold/bend score projection & GPU marking buffers
    ├── warp.odin                  # 2D lattice warp tool
    ├── interaction.odin           # I1/C3: Input_Queue, app_active_modal, Preview_Delta, transforms
    ├── commands.odin              # Command execution dispatch & invariant checks
    ├── project.odin               # C3: O(K) Undo_Delta_Slot history, project save/load wiring
    ├── versioning.odin            # PLYP2 bulk SoA serialization & Version_Store
    ├── ui.odin                    # RAD-style UI_Box hash tree, 5-pass layout, UI_Quad emitter
    ├── panels.odin                # Tiled split tree, Outliner, Inspector, Palette, studio panes
    ├── instructions.odin          # Instructions studio, step views, camera & page layout
    ├── instructions_pdf.odin      # Vector PDF export for Instructions studio
    ├── instructions_png_windows.odin # PNG export for Instructions studio
    ├── shaders.odin               # Embedded HLSL SM5 sources (23 shaders incl. K3)
    ├── render_d3d11.odin          # 4-pass D3D11 backend (1A 3D, 1B Vec2D, 1C K3, 2 UI)
    ├── diagnostics.odin           # Crash dumps, ring logs, portable settings
    ├── profiler.odin              # Frame/pass profiler & trace writer
    ├── headless.odin              # Headless CLI runner + invariant/leak verifier
    └── tests*.odin                # Unit, offset, motion, and headless integration tests
```

## 3. Data Model (`M1`) & Memory Discipline

* **Fat Structs & Flat Contiguous Arrays:**
  * Favor flat structs and contiguous arrays / SoA indexed by `u32` (never raw heap pointers inside serialized data).
  * `BRP0` binary structs group `f64` fields first, pad explicitly to 8-byte boundaries, and load zero-copy from a single buffer.
  * `Vector_Space_State` stores placed items in `vs.items` (`Flat_Item`) and artwork curves contiguously in `vs.curves` (`Art_Curve`, 104 B) with `curves_sorted_by_id` (`O(log N)` ID lookup), `String_Pool` (`O(1)` open-addressed hash table), and revision-cached `Contour_Table`.
  * Operate directly on `vs.curves` (`[]Art_Curve`) in hot paths; avoid unnecessary full-array copies.
* **Explicit Arena Lifetimes & Zero Leaks:**
  * Never silently heap-allocate on the default allocator inside per-frame UI loops, render passes, or worker inner loops.
  * Use `context.temp_allocator` (or `ui.frame_arena`) for per-frame / per-command / per-lane scratch and `free_all` at the boundary.
  * Use dedicated `virtual.Arena` instances (`ui.persist_arena`, `snap.arena`, `r.arena`) for persistent state.
  * Every test runs with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (`mem.Tracking_Allocator`). Any leak or bad free is a hard failure.

## 4. Concurrency (`T2`): Non-Blocking UI + SPMD Pool + Lazy IO

* **Main Thread Never Blocks:**
  * Runs immediate-mode UI and D3D11 presentation.
  * Reads immutable `Render_Snapshot` pointers via atomic Acquire loads and progress counters via Relaxed loads.
  * Sleeps at 0% CPU via `WaitMessage()` when `!ui.animating && !app_is_loading(app)`.
  * Worker Lane 0 wakes the main thread via `PostMessageW(hwnd, WM_APP_WAKE, 0, 0)`.
  * Handles Win32 modal resize/move loops via `WM_ENTERSIZEMOVE` / `WM_TIMER` / `WM_EXITSIZEMOVE`.
* **SPMD Compute Pool (`Worker_Pool` in `src/lanes.odin`):**
  * Persistent `N`-lane pool backed by a 16-slot ring queue, `Lane_Ctx` in `context.user_ptr`, lazy secondary scratch arena, and `waiters`-gated completion semaphore.
  * Use `lane_idx()`, `lane_count()`, `lane_range(total)`, `lane_sync()`, and `lane_sync_u64(&val, src_lane)`.
  * **BANNED in worker compute loops:** Mutexes, work-stealing queues, per-element atomics (batch progress updates every 64+ items), or shared mutable heap allocations. Use prefix sums on Lane 0 + disjoint output slices.
* **Lazy `IO_Worker` & `Artifact_Cache` (`src/lanes.odin`):**
  * Route async disk/OS work (`.brp0`/`.plyp` loading, immutable save snapshots, font/trace I/O) through `IO_Worker` rather than spawning ad-hoc `thread.create` threads.

## 5. Input (`I1`), Commands & Undo (`C3`)

* **4-Stage Keyboard Routing (`src/interaction.odin`):**
  * All keyboard input drains through `Input_Queue` and dispatches by `app_active_modal()` priority: native text editing first -> overlays/palettes -> active transform/chord modals -> studio hotkeys.
  * Every new modal state MUST register in `app_active_modal()`.
* **Single-Source-of-Truth Previews & `O(K)` Undo:**
  * Live interactive transforms store state in `app.preview: Preview_Delta`—never mirror preview scalars onto separate `App_State` fields.
  * Interactive commits route through `Cmd_Commit_Transform` and record bounded `O(K)` bidirectional `Undo_Delta_Slot` entries (`src/project.odin`) instead of cloning the full document.
  * Cancel restores committed state cleanly; every committed document change produces exactly one undo entry.
* **Everything-Is-a-Command & Headless Execution:**
  * Every user-facing mutation or export action MUST exist as a variant in `Command` (`src/main.odin`) and execute cleanly without a Win32 window (`PlyPilot.exe --headless <script.cmd>`).
  * Rule for new features: implement the `Command` + core logic first, add a behavior-focused `@(test)`, then wire UI widgets to emit the `Command` (UI never mutates document state directly).

## 6. UI & 4-Pass D3D11 Rendering (`K3`)

* **Product Rules for Both Studios** (see [UI_GUIDELINES.md](UI_GUIDELINES.md) for bindings and UX details):
  * Keep the right hand on the mouse with left-hand primary shortcuts/chords.
  * One Arrange Edit mode (`Tab`) for artwork, nodes, and warp sources; reuse Move, Rotate, Spacing, and Align with the 250 ms tap/hold threshold; preserve navigation/selection during Eagle Eye.
  * Free spatial canvases in both studios; component-owned effects, holes, tabs, and slots; independent copy poses.
  * Property-only Inspector (paired X/Y & W/H, horizontal scrubbing, live preview, `$` multi-edit, `parse_length_mm`). Commands live in the filtered palette or shortcuts; pending chord choices show only in the status bar.
  * Use shared `UI_Box` primitives, theme roles, and real icons (no hardcoded widget colors, ASCII icons, or boxed idle inputs).
* **Immediate-Mode `UI_Box` (`src/ui.odin`):**
  * Fixed-size persistent hash table (`fnv64a` of `###` ID), 5-pass layout (`standalone` -> `upwards` -> `downwards` -> `violations` -> `positions`) per axis (`.X` then `.Y`), `math.round()` pixel snapping, exponential `hot_t`/`active_t` (`ui.animating = true` only while deltas exceed `0.005`).
* **4-Pass D3D11 Pipeline (`src/render_d3d11.odin`, `src/shaders.odin`):**
  * Keep all HLSL shaders embedded in `src/shaders.odin` and compiled via `tools/compile_shaders.odin`.
  * **Pass 1A (3D B-Rep, 4x MSAA):** Pre-tessellated `f32` display meshes tagged with `face_id`/`body_id`, `D32_FLOAT` depth, GPU SSAO, depth-biased analytic edges, lazy offscreen face-ID picking.
  * **Pass 1B (2D Vector Batches, 4x MSAA):** Instanced/batched part outlines & guides into `msaa_rtv`, skipped when `keep_vectors` hash matches.
  * **Pass 1C (`K3` Flavor 2, 4x MSAA):** Dedicated lazy `D24_UNORM_S8_UINT` stencil target -> VS-Fan + hardware `STENCIL_OP_INVERT` fills (bit 0 = even-odd parity, bit 1 = part silhouette mask) -> optional Edit-mode dim tint -> retained GPU analytic curve strokes (`K3_Curve_GPU` 48 B, `K3_Globals_CB` 128 B; zero re-upload on pan/zoom/GPU preview). **Never add pixel-shader raycasters, CPU triangulation, or Bezier loops to `UI_SHADER_HLSL`.**
  * **Resolve -> Pass 2 (Single-Draw UI):** Resolve 4x MSAA -> 1x target, then draw all 64-byte `UI_Quad` elements in one instanced call with shader-evaluated `clip_rect`.

## 7. CAD Precision, Joints & Fusion 360 Exporter

* **Precision Split:** Analytic B-rep curves (`Line`, `Arc`, `Circle`, `Ellipse`, `Nurbs`) and planar face frames stay in `f64` millimeters (scale Fusion `cm` by `10.0`); GPU display meshes are `f32` mm.
* **Exact 2D Vector Export (SVG & DXF):**
  * Always construct a strict right-handed planar basis (`v = cross(n, u)`).
  * Assert coplanarity (`abs(dot(pt - origin, n)) <= tol`) on every projected point; fail loudly instead of silently projecting skewed geometry.
  * Respect both `dot(arc_normal, face_normal)` and `CoEdge.is_opposed_to_edge`.
  * Verify SVG Y-down arc `sweep-flag` inversion (`is_ccw` -> `sweep_flag = 0`), DXF R12 CCW-only `ARC` angle ordering (`50`/`51`), and exact arc cardinal extrema for SVG `viewBox`.
* **On-Demand Joint Detection (`src/joints.odin`):**
  * Tab/slot/notch detection runs ONLY when explicitly requested (`Cmd_Detect_Tab_Slots` or Instructions `.Detect_Joints`)—never automatically during model load.
* **Fusion 360 C++ Add-In (`fusion_exporter/`):**
  * Use only verified definitions from the official Autodesk Fusion C++ API reference (`adsk::core`, `adsk::fusion`). Never invent or guess command IDs, properties, or signatures.

## 8. Build, Testing & Agent Workflow

### Build & Verification Commands (Windows)

Run `build.bat` from the repository root (`tools/build.odin` stops on first failure). Run `build.bat fusion` only for exporter changes or explicit requests.

| Command | Work |
| --- | --- |
| `build.bat` or `build.bat verify` | Compile shaders and resources, strict debug build, unit and integration tests |
| `build.bat test` | Compile shaders and run unit tests only |
| `build.bat debug` | Strict debug application build only |
| `build.bat shaders` | Generate embedded shader bytecode (`.build/shaders/*.cso`) only |
| `build.bat release` | Optimized application build and full suite |
| `build.bat fusion` | Full verification, C++17 BRP0 tests, and Fusion add-in build/install |

Run a single test after generating shaders:
`odin test src -out:.build/unit_tests.exe -collection:ext=./ext -vet -strict-style -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=main.integration_smoke`

* **Output locations:** Application binary goes to `build/PlyPilot.exe`; shader bytecode, test runners, JSON dumps, and test artifacts go to `.build/` and `.build/out/` (both git-ignored). Only `tests/golden/` inputs are tracked.
* **Serial tests:** Keep `-define:ODIN_TEST_THREADS=1` because diagnostics state is process-wide.
* **Portable mode:** Placing an empty `portable.ini` beside `PlyPilot.exe` directs settings and diagnostics to adjacent `settings/` and `diagnostics/` folders.

### Testing Standards (Avoid Hack-Biasing Tests)

* Test **observable contracts**: exact `f64` geometry/export output, resolved GPU pixel readbacks, command/undo roundtrips, invariant verification, and `O(1)`/`O(K)` structural counters (e.g. `k3.stroke_gen` unchanged across pan/preview, `len(undo_entry.deltas) == K`).
* **Do NOT** assert private cache flags, legacy UI-quad encodings, or arbitrary wall-clock debug timings that bias toward micro-hacks over clean architecture.
* **Never** guard assertions behind unchecked `if renderer.initialized` blocks that silently skip in headless tests—initialize the headless renderer explicitly when testing GPU execution.

### Agent Execution Rules

* Use `rg` and targeted line-range reads to inspect existing domain code before editing; do not duplicate helpers already in `base.odin`, `brep.odin`, `vector.odin`, or `render_d3d11.odin`.
* State architectural trade-offs or suspected invariant conflicts upfront.
* Edit project files with structured file-editing tools; never use Python scripts, `sed`, `cat <<EOF`, or shell redirection to modify code.
* Before declaring a task complete:
  1. Run `build.bat` — zero warnings under `-vet -strict-style`, zero leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
  2. Inspect relevant generated artifacts (`.build/out/*.png`, `.svg`, `.dxf`, or state JSON) for visual and numeric correctness.
  3. Keep diffs minimal, flat, and human-auditable; report exact commands run and exact verification results.
