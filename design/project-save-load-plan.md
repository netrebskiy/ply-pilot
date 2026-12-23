# Making project open and save feel instant

Start with the measured allocation problem and the work that blocks input. Keep the current project format for this pass. Then use the existing panel loading indicators to show the current model while the rest of a large project finishes opening.

## What to aim for

- Acknowledge Open and Save on the next frame. Budget under 4 ms of UI work per frame, including publication, cleanup and the first edit during a save.
- Aim for a useful model frame within 100 ms on a warm local open. Measure time to first orbit, first usable Arrange view and full editability separately. The current CPU-only model timings already exceed this target.
- Allow editing to continue immediately after Ctrl+S. Show Saving until the captured generation has been flushed, verified and installed. A later edit leaves the project dirty. Measure time to disk separately, including the wait on close.

These are proposed targets. Record p50 and p95 on representative machines before treating them as performance guarantees.

## Evidence from the current working tree

Optimized Odin probes on a Ryzen 7 6800H used the asynchronous GUI commands with a fresh app per trial. Timings end after the completion handler. They exclude the dialog, app startup, GPU uploads and presentation. Files were read repeatedly with no cache eviction. The isolated model experiment ran before full open and could warm file pages.

| Project | Full open | Active model alone | Ctrl+S dispatch | Replacement save through completion |
| --- | ---: | ---: | ---: | ---: |
| Vector only, 1.2 MB | 4.8 ms | — | 1.0 ms | 11 ms |
| 5,000 linked plates, 1,000 views, 3 versions, 103 MB | 171 ms | 138 ms | 1.0 ms | 194 ms |
| 1,185 parts, 154 views, 287 versions, 9 models, 357 MB | 1,716 ms | 110 ms | 20.6 ms | 700 ms |

Open and model timings are medians of five trials. Replacement saves are medians of four, including backup. One trial per file issued two checkpoints during save. The model experiment mapped the file, found and hashed the active blob and built a CPU render snapshot. It omitted the remaining project validation and saved display state. The linked-plate fixture has only three workspace rows. It gives limited coverage of complex arrangements.

The fixtures were `tests/golden/offset-objects.plyp`, the [history scale project](history-verification.md) and a v5 resave of the guided project. The original v4 guided copy took 1,758 ms to open. The pause survived conversion to v5.

## 1. Remove the largest stall first

[`instr_override_blocks`](../src/instructions.odin) grows an array for every block of up to 32 overrides. The guided file has 56,874 overrides across 1,778 blocks. In a separate three-run comparison on that v5 file, reserving capacity once before the loop changed median override restoration from **1,254 ms to 3.1 ms** and full open from **1,611 ms to 395 ms**. This change was tested in an isolated copy only.

For production, check block lengths, references and total decoded size before reserving. Use checked arithmetic and preserve the validation-only path. Fill a single destination and check identical restored values, including a partial last block. Inspect other block readers for the same growth pattern. Cover both open and version restore.

Even after this change, the median completion handler took 21 ms. Prepare the override index, instruction state and initial undo baseline on the worker. Transfer ownership in a small UI commit and retire old allocations off the UI thread. Keep renderer invalidation and navigation on the UI side.

## 2. Make Save cheap to request and cheap to edit through

[`app_save_project`](../src/project.odin) already dispatches disk I/O. It first synchronizes contours, creates a version, clones the string pool, packs items and snapshots artwork. The guided file has a 92 MB in-memory string pool. Collecting blobs, cloning the pool and packing items took 15.5 ms together. Completion took another 7.4 ms. In one trial the first [checkpoint during save](../src/commands.odin) took 44 ms as the projection and version stores detached. The next took 2 ms.

1. Reuse the immutable workspace blocks and instruction records from the manual-save version. Pin the generation, pool ranges, artwork, model references and layout needed to reproduce the exact saved state. Share stable pages, seal the writable tail and copy only changed pages on subsequent edits. Mutable growable arrays need stable backing before the worker can borrow them.
2. Pack, trace reachable data, write and release expensive allocations on the worker. Keep one serialization path for GUI and headless use. Track dirty contours at edit time so Save does bounded work.
3. Keep temporary-file verification, backup protection, atomic replacement and rollback. A repeated save of the same generation can join the current request. Queue the latest requested generation for the same path, preserving manual version semantics. Order Save As and close explicitly. A failed save must retain later edits.
4. Profile durability separately. On the guided file, writing and flushing took about 102 and 105 ms. Verifying the staged file and validating the previous destination for backup took about 205 and 209 ms. Reuse validation only when the exact unchanged bytes can be established. Keep full validation for an unknown or externally changed destination. Never replace a good backup with a corrupt file.

## 3. Publish usable panels in dependency order

[`project_read`](../src/project.odin) currently unpacks the project, copies and checks every model, then prepares the active model. The [v5 header](../src/versioning.odin) already identifies the current blob. In the guided project only 26 MB of 237 MB of model data belongs to the current model. In the 5,000-part file nearly all the data belongs to one model. Prioritizing the active model helps the first case much more.

| Priority | Publish when ready | Defer |
| --- | --- | --- |
| 1. Model | Validate the file directory and active geometry. Restore the correct camera and visibility. Present a complete immutable preview and allow orbit and zoom. | Other model revisions, nonessential analysis and detailed edges where an existing mesh suffices. |
| 2. Arrange | Restore current sheets, placements, projections, vector artwork and view transform. Enable picking once its indexes agree with the displayed geometry. | Unused projections and historical workspace data. |
| 3. Instructions | Restore the active step and visible board first. Step 3D needs its own camera, visibility and overrides. | Offscreen thumbnails and other derived resources. Reuse the retained board scheduler. |

For vector-only projects go straight to Arrange. Keep the saved studio and layout. Use the [existing loading bar](../src/panels.odin) only in dependent panels that are still waiting. Delay the indicator briefly to avoid flashing it on fast opens. Keep one scheduling path for all sizes.

Publish immutable results by load generation and wake the Windows UI at each milestone. The current completion path waits for worker idleness. Separate panel readiness from the command guard. Keep the previous document recoverable until required validation finishes, allow navigation in the preview and commit once before enabling edits, saving or export. Ignore superseded results and roll back on cancellation or a late error.

Use the read-only mapping for validated, aligned model bytes where possible. Pin its lifetime across snapshots, undo and concurrent saves. Release old mappings promptly after replacement and copy when alignment or repair requires it. Preserve legacy readers. Reuse the validated active model for the final snapshot.

## 4. Decide how much more to build

If first paint still misses the target, measure component analysis, edge tessellation and GPU upload independently. On the linked fixture analysis took about 84 ms. On the guided file tessellation took about 78 ms. Try existing display meshes with deferred edges first. Consider a disposable render cache keyed by model content and renderer version only if needed.

For faster **durable** saves, v5 already shares unchanged history blocks, yet a save that added 344 bytes rewrote the 103 MB file. If close latency or frequent saves still matter, design an append-only format with stable block references, checksummed commits, recovery to the last complete generation and occasional atomic compaction. Keep Save As self-contained. Revisit backup semantics before appending, since a hard-linked backup would share in-place changes. Delta undo provides change tracking. Durable storage also needs independent recovery and retention rules.

## Verification

Run `build.bat` for implementation changes. Check restored pixels and geometry, masks, step overrides, history, undo, exports and reopen after editing during save. Exercise corrupt late sections, interrupted writes, existing backups, cancelled opens, rapid project switching, Save As and close during save. Benchmark separately in optimized builds with warm and cold files, both starting from empty and replacing an open project. Record first presented frames, input stalls, bytes copied or rewritten, peak memory and idle CPU after completion.
