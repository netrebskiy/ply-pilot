This repository is a native, handmade Windows CAD B-rep topology viewer and exact 2D vector exporter written in **Odin** (with a companion native **C++17 Fusion 360 add-in exporter**).

You are operating as a systems programmer. Complexity is a bug. Every abstraction must pay rent in measurable simplicity, performance, or reliability.

## 1. Non-Negotiable Engineering Principles

* **UI/UX Bar (File Pilot / RAD Debugger / Blick):**

  * Instant cold boot, sub-4 ms frame times, 0.0% idle CPU usage, zero UI freezes, pixel-snapped crisp layouts.

  * Never block the main UI thread on disk I/O, parsing, curve tessellation, or batch export.

* **Handmade First, Zero Package Managers:**

  * Never suggest or introduce package managers, build generators (CMake/Ninja/Meson), or remote dependency fetching.

  * Use Odin's `core:` and `vendor:` collections first (including `vendor:directx/*` and `vendor:stb/*`).

  * Only depend on external C/Odin libraries when rewriting them makes no engineering sense (battle-tested, high-complexity domains). Vendor them verbatim under `ext/` and import via `-collection:ext=./ext`.

  * Never add a third-party library for anything that can be written cleanly in under 300 lines of Odin.

* **No External B-Rep Kernel in the App:**

  * Never link OpenCascade, CGAL, or any external 3D solid modeling kernel into the main executable.

  * Upstream CAD geometry comes from Fusion 360 as flat `.brp0` binary dumps.

  * Allowed in-app geometry edits are strictly **2.5D prismatic/planar** (thickness offsets, parallel face translation, 2D profile extrusions, 2D loop Booleans). Do NOT attempt 3D surface-surface intersections or 3D Booleans.

## 2. Repository & Package Structure

* **One flat application package (`package main`)** inside `src/`. Do NOT split application code into sub-packages (`src/models/`, `src/views/`, `src/utils/`). Odin packages are compilation units/libraries, not namespaces; splitting tightly coupled app code creates cyclic-dependency friction for zero gain.

* **Few large, domain-owned files**. Only split a file when a domain is genuinely distinct or requires an OS build tag (`*_windows.odin`).

* Never Use `@(private)` directives

```
repo/
├── AGENTS.md
├── build.bat                   # Single build + vet + test + headless verify entry point
├── ext/                        # Vendored third-party libs ONLY (-collection:ext=./ext)
├── assets/                     # app.rc, icon resources
├── fusion_exporter/            # Companion native C++17 Fusion 360 add-in (.brp0 exporter) + C++ unit tests
├── src/                        # Single package: `package main`
│   ├── main.odin               # Entry point, CLI vs GUI dispatch, App_State, commands
│   ├── base.odin               # Arenas, math helpers, hashing, profiling, logging
│   ├── lanes.odin              # Multi-Core By Default SPMD primitives + worker pool
│   ├── brep.odin               # BRP0 zero-copy loader, 2D projection, SVG/DXF export
│   ├── ui.odin                 # RAD-style UI_Box tree, 5-pass layout, Draw_List emitter
│   ├── shaders.odin            # Embedded HLSL string literals (UI + B-rep mesh + edges)
│   ├── render_d3d11.odin       # Win32 D3D11 backend, face-ID picking, GPU uploads
│   ├── platform_windows.odin   # Idle-friendly Win32 loop, modal resize timer, input
│   └── headless.odin           # Headless CLI command runner + leak/invariant verifier
└── tests/
    ├── scripts/                # .cmd deterministic replay scripts
    └── golden/                 # Reference .brp0 inputs, JSON dumps, SVG/DXF, PNGs

```

## 3. Data Structures & Memory Discipline

* **Prefer Fat Structs and Flat Arrays:**

  * Favor fat structs over deep struct decomposition, inheritance hierarchies, or interface/vtable indirection.

  * Store entities in contiguous flat arrays or Struct-of-Arrays (SoA) indexed by `u32` (never raw heap pointers inside serialized data).

  * Binary structs (`BRP0`) must group `f64` fields first, pad explicitly to 8-byte boundaries, and load zero-copy directly from a single file buffer.

* **Explicit Arena Lifetime Management:**

  * Never perform silent heap allocations (`make`, `new`, `append` on default allocator) inside per-frame UI loops, rendering passes, or worker inner loops.

  * **Per-frame / per-command scratch:** Use `context.temp_allocator` (or `ui.frame_arena`) and call `free_all` at the end of every frame, command, or worker face iteration.

  * **Persistent UI/Model state:** Use dedicated `virtual.Arena` instances (`ui.persist_arena`, `model_arena`) with intrusive free lists where churn occurs.

* **Zero Memory Leaks:**

  * Every test and headless verification run wraps `context.allocator` in `mem.Tracking_Allocator`. Any leaked allocation or bad free is a hard build failure.

## 4. Concurrency: Non-Blocking UI + Multi-Core By Default (SPMD)

* **Main Thread (UI) Never Blocks:**

  * Runs the immediate-mode UI and D3D11 presentation.

  * Reads immutable `Render_Snapshot` pointers via atomic Acquire loads and progress counters via atomic Relaxed loads.

  * Dispatches background work by writing a flat `Job_Request` and signaling a semaphore.

  * Sleeps at 0% CPU via `WaitMessage()` when `!ui.animating && active_job == .None`.

  * Worker Lane 0 wakes the main thread via `PostMessageW(hwnd, WM_APP_WAKE, 0, 0)` on job completion or progress ticks.

  * Handles Win32 modal resize/move loops via `WM_ENTERSIZEMOVE` / `WM_TIMER` / `WM_EXITSIZEMOVE` so resizing never freezes rendering.

* **Worker Pool (Ryan Fleury Multi-Core By Default):**

  * Persistent pool of `N` worker threads executing SPMD pipelines via `Lane_Ctx` stored in `context.user_ptr`.

  * Use `lane_idx()`, `lane_count()`, `lane_range(total)`, `lane_sync()`, and `lane_sync_u64(&val, src_lane)`.

  * Each lane owns an independent scratch arena bound to its `context.temp_allocator`.

  * **BANNED in worker compute loops:** Mutexes, dynamic work-stealing queues, per-element atomics (batch progress updates every 64+ items), or shared mutable heap allocations. Use prefix sums on Lane 0 + disjoint output slices.

## 5. UI & D3D11 Rendering Standards

* **Immediate-Mode `UI_Box` Architecture (RAD Debugger style):**

  * Every widget is a `UI_Box` cached in a fixed-size persistent hash table keyed by `fnv64a` of its string ID, re-linked into an intrusive tree every frame.

  * Layout runs the 5-pass solver (`standalone` -> `upwards` -> `downwards` -> `violations` -> `positions`) per axis (`.X` then `.Y`), snapping final screen coordinates with `math.round()`.

  * Interaction tests previous-frame rects and updates `hot_t` / `active_t` exponentially; set `ui.animating = true` only while deltas exceed `0.005`.

* **Single-Draw-Call UI & Embedded Shaders:**

  * Emit flat 64-byte `UI_Quad` structs into `Draw_List` with per-quad `clip_rect` evaluated in the pixel shader so scissor changes never split draw calls.

  * Keep all HLSL shaders as embedded raw string literals in `src/shaders.odin`.

* **B-Rep 3D Rendering:**

  * Shaded faces render pre-tessellated `f32` display meshes tagged with `face_id` and `body_id`, using rasterizer `DepthBias` + `SlopeScaledDepthBias` so analytic B-rep edges render cleanly without Z-fighting.

  * GPU uploads happen once per `snap.generation` change on the UI thread; never stall the pipeline mid-frame.

## 6. CAD, Precision & Fusion 360 Exporter Rules

* **Precision Split:**

  * All analytic B-rep curves (`Line`, `Arc`, `Circle`, `Ellipse`, `Nurbs`) and planar face frames stay in `f64` **millimeters** (scale Fusion's internal `cm` by `10.0`).

  * Pre-tessellated GPU display meshes are `f32` millimeters.

* **Exact 2D Vector Export (SVG & DXF):**

  * Always construct a strict right-handed planar basis (`v = cross(n, u)`). Never trust upstream face `v_axis` handedness blindly.

  * Assert coplanarity (`abs(dot(pt - origin, n)) <= tol`) on every projected point; fail loudly instead of silently projecting skewed geometry.

  * Respect both `dot(arc_normal, face_normal)` and `CoEdge.is_opposed_to_edge`.

  * Verify SVG Y-down arc `sweep-flag` inversion (`is_ccw` -> `sweep_flag = 0`) and DXF R12 CCW-only `ARC` angle ordering (`50`/`51`).

  * Compute exact arc cardinal extrema for SVG `viewBox` bounding boxes.

* **Fusion 360 C++ Add-In (`fusion_exporter/`):**

  * Strictly use verified definitions from the official Autodesk Fusion C++ API reference manual (`adsk::core`, `adsk::fusion`). Never invent or guess command IDs, class properties, or method signatures.

## 7. Everything-Is-a-Command & Headless Verification Harness

Every user-facing mutation or export action MUST exist as a variant in the `Command` tagged union (`src/main.odin`) and be executable without creating a Win32 window.

* **Headless Mode (`app.exe --headless <script.cmd>`):**

  * Runs under `mem.Tracking_Allocator`.

  * Executes every command sequentially, calling `verify_invariants(&state)` and `free_all(context.temp_allocator)` after each step.

  * Dumps deterministic state JSON, exported SVG/DXF files, and/or offscreen rendered PNGs for regression inspection.

* **Rule for New Features:**

  1. Add/update the `Command` variant and core logic BEFORE writing any UI widget.

  2. Add or update a `.cmd` script in `tests/scripts/` covering the feature and edge cases.

  3. Wire the UI widget to emit the `Command` (UI never mutates core state directly).

## 8. Build, Debug & Mandatory Agent Workflow

### Build & Verification Commands (Windows)

Run `build.bat` from the repository root. It stops at the first failing step:

0. **Resource Compile** (`rc.exe` from PATH or the Windows 10 SDK):
   `rc /nologo /fo build\app.res assets\app.rc`

1. **Strict Debug Build** (GUI subsystem, preserves PDBs for RAD Debugger `raddbg`):
   `odin build src -out:build\app.exe -resource:build\app.res -collection:ext=./ext -subsystem:windows -debug -vet -strict-style`

2. **Unit Tests** (with leak detection):
   `odin test src -collection:ext=./ext -vet`

3–13. **Headless Command & Visual Verification**, one run per script:
   `build\app.exe --headless tests\scripts\<script>.cmd --dump-state build\<state>.json --out-dir build\out`

   | Step | Script | State dump |
   | --- | --- | --- |
   | 3 | `smoke.cmd` | `build\state.json` |
   | 4 | `workflow_diff.cmd` | `build\state_diff.json` |
   | 5 | `vector_space.cmd` | `build\state_vector.json` |
   | 6 | `vector_align_pattern.cmd` | `build\state_align_pattern.json` |
   | 7 | `fusion_import.cmd` | `build\state_fusion.json` |
   | 8 | `layflat_valid.cmd` | `build\state_layflat_valid.json` |
   | 9 | `save_undo.cmd` | `build\state_save_undo.json` |
   | 10 | `diff_resolve_views.cmd` | `build\state_diff_resolve.json` |
   | 11 | `versioning.cmd` | `build\state_versioning.json` |
   | 12 | `drawing.cmd` | `build\state_drawing.json` |
   | 13 | `tab_slots.cmd` | `build\state_tab_slots.json` |

14. **Native C++ Fusion 360 Add-In** (`build.bat fusion` runs `fusion_exporter\build_addin.bat`, MSVC via `vswhere`/`vcvars64`):
    * Builds and runs the BRP0 C++17 unit tests: `cl /std:c++17 /W3 /WX ... test_brp0.cpp` -> `build\test_brp0.exe`.
    * Builds `fusion_exporter\PlyPilotExporter.dll` against the Fusion C++ SDK in `%APPDATA%\Autodesk\Autodesk Fusion 360\API\CPP`. Skipped with a warning when the SDK is not installed.

When adding a new `tests/scripts/*.cmd` script, add a matching step to `build.bat` and to the table above.

All output goes to `build/`, which is git-ignored. Never commit build artifacts. Golden inputs in `tests/golden/` are tracked.

### Agent Execution Checklist (Do Not Skip)

Before editing code:

1. Read the target domain file completely before proposing changes. Do NOT duplicate math, arena, or serialization helpers that already exist in `base.odin` or `brep.odin`.

2. State any architectural trade-offs or suspected invariant conflicts upfront.

Before declaring a task complete:

1. Run `build.bat` (strict build + unit tests + headless verification). Zero warnings under `-vet -strict-style`, zero leaks under `mem.Tracking_Allocator`.

2. Inspect generated artifacts (`build\state.json`, exported `.svg`/`.dxf`, or offscreen `.png`) to confirm exact numeric and visual correctness.

3. Keep diffs minimal, flat, and human-auditable. Never refactor unrelated code in the same change.

4. Report exact commands run and exact verification results—never claim a build or test passed without running it.

## File Editing Rules
- Always use `apply_patch` to create, modify, or delete project files.
- Never use Python scripts, `sed`, `cat <<EOF`, or shell redirection to edit files.
- Use `rg` or `sed -n` to read targeted line ranges instead of Python scripts.
