# Editing and rendering at 144 Hz

Run from the repository root on the same laptop, power mode, display refresh rate and window size. Preserve the original project. Use a disposable copy for interactive runs.

1. Run `.\build.bat` for memory tracking, geometry, undo, export and image regression tests. The engraving preview test covers linked parts and free circles in normal and node mode. Compare cold entry and 20 subsequent moves separately.
2. Run `.\tests\performance.ps1 -Enforce144` and repeat with `-Items 1000000`. This isolates 1200 × 1100 offscreen rendering with all score lines visible. Check 18 delayed GPU timestamps per mode, selection, snap and three pixels on a control above the canvas. PNG readbacks drain the queue between batches. These samples exclude presentation and cannot certify interactive FPS.
3. Record separate continuous interactions in the app. Run `.\tests\performance.ps1 -Profile .build/logs/<capture>.csv -Enforce144` for each. Keep cold transitions, commit and undo in the recording. Record idle gaps separately. Fail any measured interval above 6.9444 ms. Match GPU work by gpu_frame. Inspect post_ui_ms and late_commands_ms for stalls after UI construction.

The runner checks overlapping engraving rings and compares explicit and GPU-generated handles with the ordinary UI shader. The dense test enters Edit through the command dispatcher and checks that zoom and tool changes preserve the stroke generation. A tool or filter change can reuse projections for linked and mixed artwork. Dense lines bind anchors through the shader. Mixed curves draw controls from visible source candidates.

Use `.\tests\performance.ps1 -EngraveProject .build/dragon.plyp` when that local fixture is available. The preview test loads the file into memory, adds generated engraving circles and moves up to 93 at once. It checks worker output against full projection in both modes. It never saves the project. The preview timings measure CPU preparation only. Review recorded presentation intervals separately.

## Zoom and thread ownership

| Owner | Work |
| --- | --- |
| UI thread | Win32 messages, focus, pointer capture, immediate selection feedback, camera and tool state, commands and undo ordering, layout and clipping. Publish a completed generation only if the input still matches. Own the D3D11 immediate context, resource binding, submission and Present. |
| Worker lane 0 | Combine lane counts and assign output offsets. Prepare material masks, closed fills and copy bounds. Allocate stable output arrays before the encoding barrier. |
| All worker lanes | Project disjoint ranges of parts, copy results to assigned ranges, then encode independent fill groups, projected strokes and dense originals in camera-independent coordinates. Workers use a private snapshot and never access mutable UI items. |
| GPU | Apply pan and zoom, expand line anchors, rasterize strokes and evaluate even-odd coverage and material masks. Keep CPU geometry in f64 for snapping, editing and export. |

For asynchronous project opens with at least 128 items and no active diff, the loader owns the new scene until publication. Worker lanes build the spatial index, picks, outliner, engraving contours, stroke and projection buffers and initial undo data. The UI keeps the current scene during loading, then swaps in the completed scene. Workers release the detached project. Input, camera state, layout, D3D11 immediate-context uploads and presentation stay on the UI thread.

The initial scene test saves a generated project under `.build/out`, opens it twice through the async command and compares the prepared image with the synchronous reference. Dispatch, publication (commit), first canvas construction and first D3D submission are separate UI timings. Worker time includes file loading and parsing. Submission measures CPU time including uploads, excluding PNG readback. The 144 Hz gate checks sampled dense GPU times or recorded intervals. It does not measure end-to-end latency on project open.

For streams over 2 MiB, workers allocate D3D11 buffers and populate staging resources. The UI queues at most 2 MiB of copies per preparation step and binds both complete streams together. The original buffers remain visible until publication. This increases transient memory use. Device changes discard partial uploads. On allocation failure the renderer can fall back to immediate uploads.

For a synchronized node edit, undo history records the exact edited slots and any pending selection changes. General pose changes retain the range representation. The renderer refits ancestor bounds and affected pick blocks, then updates individual 64-byte GPU records when available. Stroke draw order follows the document so spatial bucket changes cannot reorder overlapping artwork. Selection changes keep projected copies and masks resident. The zoom replay changes selection during projection and checks the retained generation again after publication.

For a staged rebuild, the UI copies up to 4 MiB of flat items and pools per step, checking a 1 ms target between 256 KiB chunks. Workers prepare pick blocks, spatial bounds, contours, projections and reusable strokes. The last complete material masks, fills and projected strokes stay together. The current camera, edit tint, source strokes, controls and snap marker are composed independently. A stale source index can require a live scan during replacement. A superseding edit invalidates the old result.

The first edit test moves a visible engraving ring, requires a one-item history patch and 192 bytes of uploads, and compares its image with a fresh synchronous build. The second edit exercises fallback after undo and interrupts a worker with another undo. The test also checks preview cancellation, commit and a two-ring translation. Record command time, worker time, steps and the slowest UI step separately. Worker waits in the harness exclude intervening frames. These timings exclude interactive presentation.

The UI uses four-vertex triangle strips. The line shader skips short strokes entirely inside the opaque interiors of their two edit handles. The image test compares short and long lines with the ordinary handle renderer. Dense samples include snapping, selected endpoint flags and retained-buffer reuse after an edit.

Ordinary interactive node edits and rigid moves use retained projection on both sides of 128 items. Active diffs, construction tools, inspector previews and synchronous headless rendering still have separate paths. The synthetic zoom test changes the scene without a command, so its setup time includes invalidation. Extremely large pan offsets use camera-local conversion to limit precision loss.

### Inspect an interaction

Open the Profiler view. Use the command palette to toggle **Profiler / Toggle Arrange Invalidation** or **Profiler / Toggle Arrange Freshness**. Both are off at startup. The Profiler panel also has controls for both overlays below the graphs.

* Invalidation outlines patches in blue and spatial refits in yellow. The canvas border marks control changes in green, publication in amber and reindexing or staged rebuilds in red. Published group bounds appear in amber. Unmarked geometry keeps its normal appearance. The overlay samples up to 128 marks and 128 published groups per frame.
* Freshness compares the requested node points in green with submitted control coordinates in blue. Amber marks the previous projected pose during worker previews. A red line indicates a discrepancy over half a pixel. A red frame indicates an Edit filter mismatch. Sampling covers up to 128 source slots and 512 emitted controls. The comparison ends at draw submission. GPU execution and display latency require separate measurements.
* Select a graph column to freeze the last 120 samples, then drag along a graph to inspect adjacent frames. Resume to collect new history. CSV recording continues during inspection. All timing graphs share a 12 ms vertical scale with 4 ms and 6.94 ms reference lines. The labels report unclamped values. GPU queries are matched to their original frame when available. A gap means the query was unavailable. The worker result track assigns asynchronous elapsed time to the publication frame.
* Spatial timing and candidate counts cover retained source and control queries and local snapping. The first participating source ID, patch and refit counts, generation, worker flags and upload bytes help identify a broad invalidation. These counts can include the same item in several queries. A frame has one event label. The CSV also includes the active preview path and submission mismatch flag.

### Experiment C

Use **Experiment C / Toggle GPU Previews** in the palette or the Experiment C button in the Profiler between gestures. The session starts with C disabled. Headless scripts accept `experiment_c`, `profile_invalidation`, `profile_freshness`, `profile_freeze` and `profile_frame <age>` (zero selects the latest sample). C requires a live renderer. Tests disable headless shortcuts for interactive drawing.

| Profiler label | Eligible work during motion | Fallback |
| --- | --- | --- |
| C1 Rigid parts | Move existing material, attached fills and copies with their placements. | Use regular projection when free artwork overlaps the original or proposed part bounds, or a participant lacks a matching material record. |
| C2 Masked scores | Replace the moving scores' old copies with instances clipped to each originating material mask. The original remains editable. | Require current masks, one Normal score or contiguous free score slots in Edit, at most 128 placements, 512 source and placement combinations and 128 emitted copies. Otherwise use the worker for the whole edit. |
| C3 Rigid engraving | Reuse closed moving outlines for independent Move and Rotate in scenes without placements. Apply inverse pose and combine with stationary coverage by parity. | Partial outlines, deformation and placement intersections keep the regular path. |

Run `test_experiment_c` and `test_part_fill_pose` through `.\build.bat`. Compare the live and reference images in `.build/out/c-*.png`. Fixtures include a hole, lines, arcs, circles, a cubic, overlapping placements, a flipped component, a rotated target, a detached placement, a partial node, attached artwork and three nested rings. GPU readback happens only in tests. The score test permits small antialiasing differences from cubic subdivision. Differences above 12 channel levels must fall within two pixels of exact piece ends and affect at most 16 pixels per fixture frame. The off-material and engraving checks allow two levels per channel. SVG and DXF continue to use exact CPU geometry. Synthetic performance scripts use the default path unless a test explicitly enables C.

### Experiment B replay

Run `.\tests\performance.ps1 -Items 10000 -Enforce144`, then repeat with 200000 and 1000000. Both enforced budgets include the interaction, resident preview, motion history, first-draw and local query tests. The independent Experiment A command remains available.

`test_arrange_local_queries` places three edited strokes at the start, middle and end of the artwork array. The first and last share an endpoint. Only offscreen filler grows. The mixed case adds an off-curve handle, and the linked case also includes two placements and a separate engraving. The edit stays clear of material. Use the first-draw and engraving tests for moves across material and delayed projection.

Read each `Local` row independently. Cold means the first gesture on a prepared document. Median, p95, maximum and 144 Hz misses cover 30 subsequent gestures. Command, canvas and CPU submission peaks include cold use. Tree visits and candidate hits are per-phase maxima across all queries, including repeat hits. The replay checks the submitted line outside the timer. It rejects full collection, selection rebuild, full history reconstruction and synchronous UI projection on this path. The runner rejects missing measurements and checks cold and warm peaks against the selected budget. These measurements exclude application startup, OS events, presentation and readback.

The default suite checks 127–129 items, 511–513 slots, a 1,000-stroke history branch through eviction, 32,767–32,769 strokes and 4,095–4,097 projection segment records. Extra segment records exercise the dispatch threshold. They do not change the part's actual contours.

### Experiment A replay

Run `.\tests\performance.ps1 -ExperimentA` during implementation. This runs eight focused tests without the dense GPU sweep. The fast run fails on incorrect draws, geometry, memory errors or missing measurements. Its debug timings are diagnostic. Use `.\tests\performance.ps1 -ExperimentA -Enforce144` for the optimized version. That run also fails on software rendering or any measured replay event above 6.94 ms. The two commands leave the existing stress and recording checks independent.

Read the six `Experiment A` rows separately. Each measures the offscreen GUI call through CPU submission. The modes series covers Tab and filters, including changes during a blocked projection in linked scenes. The drag series includes pointer and keyboard gestures, navigation, Undo and Redo. The timer excludes fixture setup, the deliberate delay, worker drains, assertions, trace formatting and image readback. GPU timestamps and physical presentation are outside this timing series.

`test_arrange_first_draw` runs in `.\build.bat`. It drives `app_gui_frame` at 1280 × 720 with interactive input and offscreen D3D11. Standalone scores and linked placements run at 127, 128 and 129 items. The linked fixtures respectively exercise a staged rebuild, a five-second projection hold and a pool occupied by unrelated work. Inspect `build/arrange-128-true.csv` for the full linked sequence. Each fixture writes its own CSV and saves a diagnostic PNG on failure when the renderer is available.

The replay checks the source and handles before waiting, verifies the snap marker with and without Ctrl at the same cursor position, then checks the selected pixel before and after publication. The 128-item linked case also covers Normal artwork and part movement, Move and Rotate on both sides of the 250 ms hold threshold, Shift rotation, axis locking, pan, Eagle Eye and project replacement before publication. All linked cases compare every projected interval to a full-document reference after release and after a new edit replaces the redo branch. The separate engraving preview test compares pending and settled images in the same mode.

The profiler CSV records `edit_filter` when binding Edit tint, the first participating `source_id`, `displayed_generation`, queue and dispatch flags, and whether a rebuild is staged. The desired and displayed deltas are in millimeters. They describe translation only. A worker completion can update the displayed projection while the source already follows a newer sample. Use the replay for actual handle positions and a new interactive recording for presentation intervals.

The project benchmark adds score lines to reach 79,642 items and replays six zoom values from 3.485938 to 0.053737. It compares the retained stream against CPU camera conversion at two zoom levels and checks that later frames reuse uploaded data. This is a synthetic workload on the fixture, not a reconstruction of the recording. Compare setup, worker duration, publication, first submission, subsequent submissions and GPU samples separately. A PNG readback drains the queue outside the timed sections. The runner rebuilds embedded shaders via `build.bat shaders` before testing.

For interactive recordings, filter negative wheel deltas and correlate GPU results using gpu_frame. projected_bytes and stroke_bytes count new retained data uploaded per frame. projected_instances counts visible-stream records submitted for rasterization before hardware clipping. ui_bytes measures the ordinary UI stream including transient canvas geometry. upload_bytes only counts the separate vector renderer.

## Windowed startup

Run `.\build.bat release` from the repository root. It compiles the HLSL in `src/shaders.odin` into `.build/shaders` before Odin embeds the bytecode. Repeat the build after shader changes.

Run `.\tests\startup.ps1` for 50 launches with no project, or `.\tests\startup.ps1 -Project .build\out\drawing.plyp` to include restoration. Each run opens a real window and exits automatically. The script records cumulative milliseconds in `.build/startup-runs.csv`. Run one benchmark at a time. Keep the display, power mode and background load consistent. Measure the first launch after a reboot separately with `-Runs 1`.

For interactive measurements, launch `.\build\PlyPilot.exe --startup-profile` and close normally to write `.build/startup.csv`. Timing starts at Odin main. The empty workspace presents the initial sheet and UI through Win32. A project launch initializes D3D11, and the first face pick creates the one-pixel pick targets. The input_frame marker includes the wait for a key or mouse press. Use a Windows Performance Recorder trace for process creation, loader activity and actual display timing.

Run `.\tests\startup.ps1 -Runs 20 -CheckEmptyMemory` to check both private commit and total working set at the empty window's ready marker against 10 MiB. The CSV also records process peaks, including temporary startup work. Total working set includes shared DLL pages and can vary by machine. For a large project run `.\tests\startup.ps1 -Runs 5 -Project .build\dragon.plyp` and compare load_finished, peak commit and peak working set. The final row includes mapped file lengths, owned geometry, snapshot arena usage, undo item bytes, UI storage, estimated render target sizes and worker arena reservation and commit. These are overlapping diagnostic counters. Mapped file length and virtual reservations do not measure resident memory.

For save testing, use a disposable copy. Save over it, reopen it, restore an older geometry version, save and reopen again, then restore the newest geometry. Compare all blob IDs, sizes and SHA-256 hashes. The open document keeps the original read-only mapping alive across atomic replacement until the document closes.

## Interactive coverage still required

| Fixture | Operations to record |
| --- | --- |
| Parts and linked copies | Click, window and crossing select, translate, rotate, duplicate, mirror, align, pattern, detach, delete, undo and redo |
| Free and linked score and engraving artwork | Repeat supported normal operations, scale, change layer, enter and leave edit mode |
| Lines, arcs, circles, cubics and closed rings | Select anchors, handles, segments and paths, snap, move, rotate, scale, split, trim, extend, offset, join, delete, cancel and commit |

Repeat at close zoom, whole drawing and across the cache boundary. Compare hit identity, selection flags, geometry, fill holes, copy placement, toolbar visibility and exported geometry with a fresh reload. Test while projection is pending and immediately after publication.

## Next optimization experiments

1. Measure undo restoration, first selection, and edits that cross linked part boundaries. Track peak memory and time from input to the first visible updated frame.
2. Benchmark tiled GPU handle rendering against the existing shader. Preserve draw order, selected colors, six-pixel marks and exact CPU hit testing. Reject any shortcut that hides selectable detail or changes overlap pixels.
3. Use the copy bounds index to update only affected families on commit. Compare indexed picks and snap ties against full projection. Time selection through presentation, including the first drag frame.
4. Automate the interactive matrix with recorded input and per-frame state and image assertions. Keep exact geometry on the CPU and avoid synchronous GPU readback in the application.
