# Editing and rendering at 144 Hz

Run from the repository root on the same laptop, power mode, display refresh rate and window size. Preserve the original project. Use a disposable copy for interactive runs.

1. Run `.\build.bat` for memory tracking, geometry, undo, export and image regression tests.
2. Run `.\tests\performance.ps1` for the Arrange motion & input suite, or `.\tests\performance.ps1 -CheckRecovery` to verify D3D11 device-loss recovery.
3. Record continuous interactions in the app using the Profiler pane (`Start profiling` / `Stop profiling`). Run `.\tests\performance.ps1 -Profile .build/logs/<capture>.csv -Enforce144` to check frame intervals against the 6.9444 ms (144 Hz) budget.

## Engraved node drag baseline

At `71c08f7`, moving one shared node changed two edges. These are comparison measurements, not test thresholds. The optimized Odin probe drove the GUI on a Ryzen 7 6800H with hardware D3D11 at 1800 × 800, excluding presentation.

| Source curves | Extra artwork offscreen | Grid on part | Single long outline with hole |
| ---: | ---: | ---: | ---: |
| 10,000 | 5.6 ms | 25.4 ms | 19.5 ms |
| 200,000 | 127.7 ms | 473.7 ms | 464.8 ms |

Use the first panel of `cabinet_v1` with linked copies offset by 160 and 320 mm along X. At 2.5 px/mm, drag the node at (10, 10) mm to (28, 20) mm. Compare median CPU frame time over 20 moving frames after four warmups. Check the hole and both copies during preview, cancel, commit, undo and redo.

For the 200k grid, each frame copied 400,000 curve records, processed 600,000 edges for closure and uploaded 28.8 MB of fills and 25.6 MB of UI data. Track these costs alongside elapsed time.

### Phase 1

The same optimized drag probe recorded these median CPU frame times after sharing the projected source geometry with the fill pass.

| Source curves | Extra artwork offscreen | Grid on part | Single long outline with hole |
| ---: | ---: | ---: | ---: |
| 10,000 | 4.0 ms | 27.7 ms | 14.3 ms |
| 200,000 | 96.4 ms | 505.2 ms | 479.4 ms |

Across seven cases including the 12-curve control, the 140 measured drag frames built no contour tables. Each release changed two curves in one undo step. A snap that changes connectivity can still require a temporary table.

On the 200k grid, each frame collected 200,000 source curves once. Projection still checked 600,000 curve and part pairs. Filling still encoded 600,000 edges and uploaded 28.8 MB, plus 25.6 MB of UI data. The dense cases showed no consistent frame-time improvement.

### Phase 2

The same optimized drag probe recorded these median CPU times with shared GPU curve records and linked placement transforms. Each row uses 20 moving frames per layout and excludes presentation.

| Source curves | Extra artwork offscreen | Grid on part | Single long outline with hole |
| ---: | ---: | ---: | ---: |
| 10,000 | 0.11 ms | 0.23 ms | 0.21 ms |
| 200,000 | 1.84 ms | 1.68 ms | 2.29 ms |

All 140 moving frames across the seven cases updated two 48-byte curve records. None collected the full artwork, built a contour table or requested exact projection. Each release changed two curves in one undo step and uploaded no further artwork. The probe checked the hole and both linked copies through preview, cancellation, release, undo and redo.

For the 200k grid, each frame checked 1,173 block and placement pairs. Median UI uploads were 6,208 bytes. Snapping still visited 200,000 curves per frame and median input time was 1.45 ms. Starting the drag took 25.44 ms including a full artwork collection. Undo and redo each uploaded 9,600,288 bytes.

GPU timestamps arrive asynchronously. Of 20 moving frames on the 200k grid, nine returned timings during the probe. Median GPU time was 4.94 ms with 1.02 ms for fills and 3.69 ms for strokes. Only two samples arrived for the 200k long outline. These averaged 27.95 ms on the GPU, including 23.87 ms for fills. Use a longer windowed recording to assess sustained frame rates.

## Explicit node connectivity and zoom

Use an optimized build with a local project. The probe reads the project, exercises two zoom cycles in Edit mode and runs a separate shared-node gesture on 200,000 segments. It writes a profiler CSV under `.build/logs` and two overview images under `.build/out`.

```powershell
odin test src -out:.build/atakebune_zoom.exe -collection:ext=./ext -vet -strict-style -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=main.test_arrange_project_zoom,main.test_art_node_profile -define:ARRANGE_PROFILE_PROJECT=tests/golden/atakebune-battletest.plyp -o:speed
```

On Atakebune at 1800 × 1000, all 72 wheel frames had zero `stroke_bytes` and `reference_bytes`. The overview submitted 377,027 linked stroke instances across 644 linked draws including fills. CPU p95 was 1.44 ms. The 30 available hardware GPU samples had a p95 of 4.15 ms. The probe excludes presentation. Use a windowed capture to evaluate sustained frame rate and focus changes.

With the spatial index warm, the 200,000-segment probe picked a shared node in 0.018 ms. Each preview changed two records. Commit, undo and redo took 0.026, 0.018 and 0.007 ms respectively, with no topology rebuilds. These are single-run timings for commands and record preparation. They exclude GPU execution and initial indexing.

### Checking topology changes

Headless commands use stable segment IDs. Side 0 denotes the start and side 1 the end. Split takes a parameter strictly between 0 and 1. Join moves the first endpoint onto the second. Break detaches one incident end. Open breaks a closed path at the given end. Close connects the loose ends.

```text
draw split <segment> <parameter>
draw break <segment> <side>
draw join <segment> <side> <destination-segment> <destination-side>
draw open <segment> <side>
draw close <segment>
draw reverse <segment>
```

New saves use the v3 scene layout. Verify that a pair of independent coincident endpoints stays independent after a save, reload and version restore. Use a disposable copy when opening older projects with a newer build.

## Profiler panel

Open the Profiler view or search the command palette for **Profiler**:

* Select a graph column to freeze the last 120 samples, then drag along a graph to inspect adjacent frames. Resume to collect new history. CSV recording continues during inspection.
* All timing graphs share a 12 ms vertical scale with 4 ms and 6.94 ms reference lines. GPU queries are matched to their original frame when available.
* The GPU row and CSV split artwork time into fills and strokes, including their material masks. Match `gpu_fill_ms` and `gpu_stroke_ms` to `gpu_frame`. A value of -1 indicates an unavailable measurement. The existing `stroke_bytes` column includes shared artwork uploads.

## Windowed startup

Run `.\build.bat release` from the repository root. It compiles the HLSL in `src/shaders.odin` into `.build/shaders` before Odin embeds the bytecode. Repeat the build after shader changes.

Run `.\tests\startup.ps1` for 50 launches with no project, or `.\tests\startup.ps1 -Project .build\out\drawing.plyp` to include restoration. Each run opens a real window and exits automatically. The script records cumulative milliseconds in `.build/startup-runs.csv`.

Run `.\tests\startup.ps1 -Runs 20 -CheckEmptyMemory` to check private commit and working set at the empty window's ready marker against 10 MiB.
