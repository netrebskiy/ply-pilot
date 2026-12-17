# Editing and rendering at 144 Hz

Run from the repository root on the same laptop, power mode, display refresh rate and window size. Preserve the original project. Use a disposable copy for interactive runs.

1. Run `.\build.bat` for memory tracking, geometry, undo, export and image regression tests. The engraving preview test covers linked parts and free circles in normal and node mode. Compare cold entry and 20 subsequent moves separately.
2. Run `.\tests\performance.ps1 -Enforce144` and repeat with `-Items 1000000`. This isolates 1200 × 1100 offscreen rendering with all score lines visible. Check 18 delayed GPU timestamps per mode, selection, snap and three pixels on a control above the canvas. PNG readbacks drain the queue between batches. These samples exclude presentation and cannot certify interactive FPS.
3. Record separate continuous interactions in the app. Run `.\tests\performance.ps1 -Profile build/logs/<capture>.csv -Enforce144` for each. Keep cold transitions, commit and undo in the recording. Record idle gaps separately. Fail any measured interval above 6.9444 ms. Match GPU work by gpu_frame. Inspect post_ui_ms and late_commands_ms for stalls after UI construction.

## Interactive coverage still required

| Fixture | Operations to record |
| --- | --- |
| Parts and linked copies | Click, window and crossing select, translate, rotate, duplicate, mirror, align, pattern, detach, delete, undo and redo |
| Free and linked score and engraving artwork | Repeat supported normal operations, scale, change layer, enter and leave edit mode |
| Lines, arcs, circles, cubics and closed rings | Select anchors, handles, segments and paths, snap, move, rotate, scale, split, trim, extend, offset, join, delete, cancel and commit |

Repeat at close zoom, whole drawing and across the cache boundary. Compare hit identity, selection flags, geometry, fill holes, copy placement, toolbar visibility and exported geometry with a fresh reload. Test while projection is pending and immediately after publication.

## Next optimization experiments

1. Move cold index and stroke generation to worker lanes. Publish immutable generations and retain the last valid display during rebuild. Reject stale results after undo. Measure first interaction and peak memory.
2. Benchmark tiled GPU handle rendering against the existing shader. Preserve draw order, selected colors, six-pixel marks and exact CPU hit testing. Reject any shortcut that hides selectable detail or changes overlap pixels.
3. Index copy bounds and update only affected families on commit. Compare indexed picks and snap ties against full projection. Time selection through presentation, including the first drag frame.
4. Automate the interactive matrix with recorded input and per-frame state and image assertions. Keep exact geometry on the CPU and avoid synchronous GPU readback in the application.
