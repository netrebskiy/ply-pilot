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
│   ├── headless.odin           # Headless CLI command runner + leak/invariant verifier
│   └── tests_integration.odin  # Headless Odin integration tests
├── tools/build.odin            # Build and test driver
└── tests/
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

* **Product rules for both studios** (see [UI_GUIDELINES.md](UI_GUIDELINES.md) for bindings and review cases)

  * Keep the right hand on the mouse. Provide a left-hand primary shortcut or chord for every keyboard workflow. Check existing bindings, update the palette and test the real event sequence. Text controls get native editing and navigation events before studio shortcut translation.
  * Use one Arrange Edit mode (`Tab`) for artwork, nodes and warp sources. Reuse Move, Rotate, Spacing and Align, including the 250 ms tap/hold threshold. Edit rotation is smooth by default and Shift constrains it to 15 degrees. Preserve navigation and selection during Eagle Eye.
  * Both studios use free spatial canvases. Sheets and pages host objects without constraining where they can be placed. Effects, tab/slot definitions and hole layers belong to the component. Placed copies retain independent poses.
  * Reserve the Inspector for reading and editing properties. Put commands such as Align, Combine Paths, Send Flat and effect creation in the filtered command palette or on shortcuts. Keep tool selection and action buttons out of the Inspector. Show pending chord choices only in the status bar, clearing them on completion or cancellation. Avoid floating guides, duplicate mode badges and permanent shortcut manuals.
  * Use shared UI boxes, theme roles and real icons. No new hardcoded widget colors, ASCII icons or boxed idle inputs. Pair X/Y and width/height. Numeric properties support horizontal scrubbing, live preview, expressions and units through `parse_length_mm`. Select the actual value for one target and `$` for several. Evaluate against each original, cancel cleanly and create one undo entry per committed document change.
  * Check small and retained scenes across the 128-item boundary. Profile edits at 10k and 200k items when changing hot paths. Target 144 Hz, sub-4 ms frames, zero idle CPU and at most 10 MB for an empty app. Preserve the first paint before D3D initialization, immutable save snapshots and compatibility with saved projects.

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

* **Headless Mode (`PlyPilot.exe --headless <script.cmd>`):**

  * Runs under `mem.Tracking_Allocator`.

  * Executes every command sequentially, calling `verify_invariants(&state)` and `free_all(context.temp_allocator)` after each step.

  * Dumps deterministic state JSON, exported SVG/DXF files, and/or offscreen rendered PNGs for regression inspection.

* **Rule for New Features:**

  1. Add/update the `Command` variant and core logic BEFORE writing any UI widget.

  2. Add or update an Odin `@(test)` in `src/tests_integration.odin` covering the feature and edge cases.

  3. Wire the UI widget to emit the `Command` (UI never mutates core state directly).

## 8. Build, Debug & Mandatory Agent Workflow

Use the standard verification target for application work. Run the Fusion build and C++ tests only for exporter changes or an explicit request.

### Build & Verification Commands (Windows)

Run `build.bat` from the repository root. The launcher runs `tools/build.odin`, which stops at the first failure.

| Command | Work |
| --- | --- |
| `build.bat` or `build.bat verify` | Compile shaders and resources, strict debug build, unit and integration tests |
| `build.bat test` | Compile shaders and run unit tests only |
| `build.bat debug` | Strict debug application build only |
| `build.bat shaders` | Generate embedded shader bytecode only |
| `build.bat release` | Optimized application build and full suite |
| `build.bat fusion` | Full verification, native C++17 BRP0 tests, and add-in build and installation when the Fusion SDK is available |

After generating shaders, run a single test with
`odin test src -out:build/unit_tests.exe -collection:ext=./ext -vet -strict-style -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=main.integration_smoke`.

Odin discovers `@(test)` procedures automatically. Keep tests serial because diagnostics state is process-wide. Integration tests create fresh headless app state, verify invariants after commands and write JSON under `build/` and scenario artifacts under `build/out/`. Preserve the alignment DXF path shown in its golden screenshot. Keep the public headless CLI available for automation.

For portable operation, place an empty `portable.ini` beside `PlyPilot.exe`. Settings and default diagnostics then use the adjacent `settings/` and `diagnostics/` directories. The executable directory must be writable.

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

### Rendering and editing regression checks

* Before changing shared rendering, editing, undo or device code, inspect the working diff and active builds. Preserve concurrent changes and open user sessions. Run verification on the source state you deliver. If the source changes during verification, repeat the affected checks. Never install an older executable over a newer build to get a passing result.
* Keep input, camera controls, selection feedback, bounded uploads and presentation on the UI thread. Dispatch clipping, projection, large contour processing and spatial rebuilds using immutable inputs. A single moving object can touch thousands of edges. Selection count alone cannot justify running exact projection on the UI thread.
* Publish masks, fills and projected strokes together. Keep a complete visible generation while the next one runs, coalesce pointer updates and resolve the final pose. Reject results from superseded documents and edits. Preserve grouped artwork, every placement, holes and partial node edits. Check preview helper failures and provide a correct fallback. Never silently drop artwork or handles to meet a timing target.
* Test the interactive path with headless shortcuts disabled. Follow a specific source and its target placements through selection, drag, rapid direction changes, release, cancel, Undo and Redo in normal and node modes. Compare settled geometry with exact projection and intermediate frames with reference images. Include a move off a part and back. A nonzero replica count cannot prove correctness.
* Use sparse undo only when the prior state and the complete changed range are known. Test a new edit after Undo, selection changes, mixed parts and artwork, and history eviction. Preserve project compatibility and never benchmark by saving over a user project.
* After device loss, retry hardware, invalidate device-owned resources and verify cache re-upload. Bound software recovery retries and keep idle sessions asleep. Report software frames separately. A simulated reset verifies recovery only, never the cause of a driver timeout.
* For hot path changes run `.\build.bat`, then `.\tests\performance.ps1 -Items 10000 -CheckRecovery -Enforce144`, `.\tests\performance.ps1 -Items 200000 -Enforce144` and `.\tests\performance.ps1 -Items 1000000 -Enforce144` serially. Exercise small scenes on both sides of 128 items. Use `-EngraveProject` with a scratch copy of a representative project for an additional run. Check the latest interactive capture with `.\tests\performance.ps1 -Profile <csv> -Enforce144`.
* Report cold and warm costs, command and upload peaks, worker latency, GPU sample counts and frames over 6.94 ms. Distinguish synthetic stress, augmented project replay and recorded presentation intervals. Disclose missing samples, unresolved budget misses and untested cases. Never claim sustained 144 Hz from average CPU times, offscreen GPU timings or passing unit tests alone.

## File Editing Rules
- Always use `apply_patch` to create, modify, or delete project files.
- Never use Python scripts, `sed`, `cat <<EOF`, or shell redirection to edit files.
- Use `rg` or `sed -n` to read targeted line ranges instead of Python scripts.
