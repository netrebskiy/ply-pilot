# Arrange interaction and rendering plan

## Goal and evidence

At 240 Hz the frame interval is 4.167 ms. Measure every interval during active input, including the first press, mode changes, release and the first frame after publication. Report the median, maximum, missed intervals and missing samples. A GPU timestamp excludes command processing, worker waits, queuing and display. A fast command can still produce a late or stale frame. Keep idle sleep, Present(1), the native refresh rate and the user's settings intact. A display running below 240 Hz cannot demonstrate 240 distinct synchronized presentations per second.

The pre-change baseline is feb5168. A separate debug build passed 171 tests. Earlier million-line GPU peaks near 5 ms already exceed this budget. Existing checks emphasize steady zoom, a first click and offscreen rendering. A scripted pass cannot certify interactive presentation. Record exact fixture sizes and avoid drawing conclusions from concurrent builds or a single best run.

## Why features make previously fast interactions slow

| Decision | Cost or correctness risk | Simpler boundary |
| --- | --- | --- |
| Flatten every artwork item into Draw_Curve and commit the entire array for most commands | A mode flag, a click or a single endpoint edit touches the whole document. A first-click shortcut hides later costs. | Query spatial candidates, include the previous selection and all linked endpoints, apply the same selection rules, then commit only proven changes. Use the full operation for unbounded topology edits. |
| Infer invalidation from tool and item count | A switch can invalidate geometry, stroke buffers and fills together. A single placement can have thousands of edges. | Separate presentation-only changes from topology and pose changes. Use the existing revision, item pointer, mode, selection and generation checks. Test both sides of each cutoff. |
| Re-scan all items for node bounds, transform flags and hover | Mouse motion pays repeatedly for unrelated parts and art. | Use a validated list of edited slots for bounds and preview. Keep document order for tie breaks. Never use partial membership for a connected path. |
| Generate both normal and edit views as separate complete scenes | Repartitioning can invoke projection, contour reconstruction and upload even when only handles change. | Reuse compatible geometry with an overlay or a constant for handle presentation. Curves with controls need real control bounds. Protect grouping, warp, holes and clipping. |
| Treat projection requests, published CPU data and GPU buffers as interchangeable | A stale camera origin or a new generation on old data shifts fills. Suppressing fills while work runs creates flicker. | Keep the last complete generation with its origin and all spans. Publish masks, replicas and contours atomically. Retain the existing dispatch and generation guards. |
| Reclip during rigid part motion | Exact work can block input and duplicate linked placements. | Use the current placement transform for immediate feedback. Coalesce exact background work and settle the final pose. Verify release, cancel, undo and redo with two placements. |
| Copy a whole snapshot for a local edit | Memory traffic, allocation and publication spikes scale with document size. | Keep sparse pose and undo paths when the old and new ranges are known. Otherwise retain an immutable snapshot and stage uploads. Measure allocation, copy, worker, upload and commit separately. |
| Assume more GPU work always helps | Redrawing tiny handles and evaluating every edge per pixel can saturate the device. Readback blocks the UI. | Keep exact f64 editing and topology on CPU. Keep transforms, fill coverage, clipping and handle compositing on GPU. Cull only provably invisible work. Read back only in tests. |

## Execution and gates

1. Freeze reference outputs and hash tracked source. Restrict production changes to node command handling, node selection and node-specific preview bookkeeping. Keep the shared normal viewport, shader, renderer, part motion, fill encoder, file formats and 3D paths unchanged. A broader change requires a separate measured case and baseline. Use isolated output directories for open sessions.
2. Run independent test work for repeated node operations, the artwork and part/fill lifecycle, and timing analysis. Use 127, 128, 129, 10k, 200k and 1M items where appropriate. Cover lines, mixed curves, engraving, shared endpoints, hidden or grouped sources, coincident points and selected geometry. Include actual command dispatch and canvas work. Disable headless shortcuts for interactive phases. Reproduce costs before altering the hot path.
3. Start with operations that have no geometry effect. Remove redundant collection and conversion when entering or leaving nodes. For repeated edits track only a complete known selection. Validate it against document identity, revision and pending work. Fall back on ambiguity. Test replacement, additive, subtract, clear, reselection, transform, commit and cancellation. Preserve undo boundaries and avoid a second editing implementation.
4. Exercise line and curve creation, movement, rotation, spacing, alignment, node modification and deletion. Exercise part movement with fixed and projected art, direction reversal, off-part travel, return, release, cancel, Undo and Redo. Compare specific source and target geometry with exact projection. Compare intermediate and settled pixels, including masks and holes. Check the first visible frame while a worker is busy.
5. Run strict builds, tracked-memory tests and the serial performance suite, including hardware recovery and an augmented scratch Dragon replay. Compare pre-change images of 3D, viewport, fills, parts and edit handles by hash. Reject unrelated source changes from this work. Report timings for CPU and GPU separately and check the latest recorded capture independently.
6. Re-run failures with the same fixture. Distinguish slow computation from a display limit, scheduler stall or missing sample. Keep failing cases visible. A 240 Hz claim requires a fresh input-to-presentation trace, compatible hardware, no over-budget active frames and matching geometry. Do not relax tolerances or hide work to pass.

## Follow-up decisions

If mixed scenes still require full regeneration, measure independent handle storage against the current interleaved stream before changing the renderer. If projection dominates, compare immutable component-local contour reuse against current per-placement preparation, including mirrored and detached copies. If initial copies dominate, measure sharing immutable blocks against staging amortized over frames. Prefer one representation and remove the previous path only once semantic and pixel parity are established.

## Implementation boundaries and remaining experiments

The first executable experiment uses the existing spatial tree and history stack. No new scene representation, graphics API, thread pool or persisted cache is needed. A CPU query returns the same document-ordered candidates as the ordinary hit test. Sending this query to the GPU would require a readback before the command could determine its undo range. The existing GPU stroke buffer already supports subrange writes, so the CPU updates individual records and the GPU still renders the handles. Selection and pointer feedback stay synchronous.

| Operation | What to reuse | When to take the full path | Evidence required before widening the fast path |
| --- | --- | --- | --- |
| Enter or leave Nodes | Valid retained stroke geometry, current selection span and control reach | Unknown selection, warp, placed or grouped artwork, engraving, or path expansion on exit | Selected and unselected entry, shared endpoints, overlapping copies and a delayed paint after multiple commands |
| Click, replace and modify selection | Ordered spatial hits plus prior targets and any newly coincident neighbours | Whole paths, stroke hits, large candidate sets or stale cache | Compare explicit targets, implicit endpoints, selected item and undo contents after each click |
| Move or cancel nodes | Existing edit math and resident line records. Re-encode a partial camera window when records have variable length | Unbounded selection, changing topology or projection dependencies | Compare live record coordinates after direction reversals, cancel and release. Check the GPU generation stays fixed on a complete line stream |
| Undo or redo the last node edit after leaving Nodes | Adjacent bounded patch in the existing stack, with the previous values read from older patches | Different IDs, item count, layers, grouping, active model blobs, unsynchronized state, or an untracked selection | Verify the previous selection as well as geometry, branch after Undo and check packed records. Continue to use the full restore for unrelated history |
| Create artwork | Reuse placement snapping and exact curve constructors. Separate the first control click from the append that changes geometry | A new curve may close an existing contour, cross a material boundary or join several islands | Profile creation on a loaded project, measuring append, ID indexing, undo packing, contour closure and first presentation independently |
| Move a part carrying artwork | Reuse source-local contours and placement matrices only while attachment and intersections remain invariant | A free curve entering or leaving material, holes, mirrored placement and detached copies need exact reclassification | Record source and target IDs at each intermediate pose, compare against exact projection at release, verify mask parity and measure worker backlog |

### Highest-risk cases

1. The latest historical capture has 12,634 items. Frame 153 reports 149 moving items, 41 affected parts and 2,400.2966 ms of UI projection time. The tool is Off throughout the capture. Reproduce that specific normal-mode multi-part move before attributing its stall to node editing. Check the active renderer, cache validity, worker availability and whether the camera changed while a complete generation was pending. Time the fallback into synchronous projection separately from fill encoding.
2. A million-item document with a small camera window and a million visible handles exercise different limits. Track bytes touched, visible stroke count, submitted primitives, active pointer samples and delayed GPU timestamps. Keep both scenes. A larger GPU batch is justified only when measured submission savings exceed the extra raster work.
3. A mixed curve can have a control point outside its exact geometry bounds. The current conservative search includes control reach, so one unusually long control can increase the number of candidates. Measure that adversarial case before adding a separate control index. A second index would need its own update and invalidation rules.
4. Cold start, switching with an entire connected drawing selected, appending to a large project and restoring non-adjacent history can still require work proportional to the document. Record these separately from repeated local gestures. Do not accept a shortcut that silently drops selection, holes, projected duplicates or edit handles.

### Repeatable checks

Run the standard build first. Use `tests/performance.ps1 -Items 200000 -Enforce240` for the combined gesture and renderer gate. Repeat at 10,000 and 1,000,000. The node test takes five samples for each action on both line and mixed-curve fixtures. Its timer includes command dispatch and canvas generation. It excludes worker draining, driver submission and scanout. The small part and creation test measures different actions in a single sequence. Its peak is more informative than its median. The resident-line test renders multiple pointer positions and asserts the buffer generation and coordinates through cancel and commit.

For presentation, use `tests/performance.ps1 -Profile <capture.csv> -Enforce240`. Missing hardware identification, frame gaps and missing delayed GPU samples prevent certification. Keep the original unfiltered capture and record the monitor refresh rate. Do not equate the offscreen gate with presented FPS.

## Results on 18 December 2026

The initial implementation covers bounded edits of standalone, ungrouped strokes. It preserves the normal renderer, 3D pipeline, part placement and fill algorithms. The new tests include the 127–129 boundary, live direction changes with a complete GPU buffer, a partial window followed by zooming out, and a new branch after Undo. The part replay checks the exact clipped endpoints across a hole and the specific target of a projected circle.

In the same debug fixture at 200,000 items, 129 of 140 node actions exceeded 4.167 ms before the change. All 140 finished within budget afterward. Mixed-curve median entry fell from 38.056 to 0.059 ms, pick from 57.911 to 0.058 ms, commit from 70.882 to 0.066 ms and exit from 101.233 to 0.030 ms. Each action includes a canvas update. Undo and Redo in this sequence occur after leaving Nodes.

| Final optimized run | Maximum node action, 140 samples | Normal GPU peak, 18 samples | Node GPU peak, 18 samples | 240 Hz offscreen gate |
| --- | ---: | ---: | ---: | --- |
| 10,000 | 0.029 ms | 0.125 ms | 0.365 ms | Passed |
| 200,000 | 0.043 ms | 1.026 ms | 0.850 ms | Passed |
| 1,000,000 | 0.067 ms | 4.979 ms | 3.803 ms | Failed |

The largest normal-mode GPU median was 4.940 ms. The separate synchronous dense fixture took 153.051 ms on its first construction. The staged initial path took 768.967 ms on workers and 31 upload steps peaking at 0.275 ms. A later rebuild took 139.251 ms on workers and peaked at 3.865 ms of UI work. An earlier first zoom submission hit 9.303 ms. The final 144 and 240 Hz million-item runs measured 2.592 and 2.812 ms respectively. The cause of that spike remains unresolved.

All final 144 Hz synthetic checks and the augmented project replay passed. The replay loaded 559 original items and used a separate augmented zoom scene. Cold engraving took 5.374 ms in normal mode and 5.338 ms in Nodes. The small motion and creation test does not establish creation performance on a million-item project. Neither the historical profile nor the offscreen tests demonstrate sustained 240 Hz presentation. The two displays reported 143 and 120 Hz.

The next work should isolate the normal-mode line shader and first-upload cost in a separate renderer change with the same reference checks. Preserve the current draw order and clipping. Separately reproduce the historical multi-part projection stall on hardware and measure selected connected paths, mixed engraving, large appends and history while still in Nodes. Those use conservative fallbacks and remain outside the measured local speedup.
