# Arrange experiments A and B

**Goal.** On the first draw after an input, the user can see and control the current edit. Moving one endpoint costs work proportional to the affected geometry, nearby candidates and visible output. A busy projection worker or a distant unrelated part cannot change either rule.

**Status, 18 December 2026.** Experiment A passed its independent-interaction replay. Experiment B now has a local node-edit path and a [fixed-work replay](tests/performance.md#experiment-b-replay). See [B implementation and limits](#b-implementation-and-limits) for the supported cases and the remaining fallbacks.

**Decision for A.** Keep live input and drawing independent of projection. The [first-draw replay](src/tests_integration.odin#L33) covers six fixtures and 306 timed input submissions. While projection is held, the source and controls follow input, and the last complete derived result stays visible. Both the committed edit and the edit after Undo converge to full-document projection. New Project rejects an active job, so the replacement case exercises the window after worker completion and before the result can be drawn.

**Timing remains open.** The optimized run exceeded 6.94 ms on four of 306 inputs. Three were the Anchors filter after switching out of Edit and back while projection was pending. The slowest took 11.733 ms, including 11.670 ms in renderer submission. No mode input uploaded retained strokes or projections. These offscreen checks cannot establish physical display latency or sustained frame rate.

**Boundary with B.** A verifies that feedback stays current when the worker is busy. B measures how that feedback, release and history scale with unrelated artwork.

| Experiment | Question | Decisive test |
|---|---|---|
| A. Independent interaction | Can the UI show the current tool, source, selection and pose without a new exact result? | Hold projection for five seconds. Verify every input draw, then release the worker and verify exact convergence. |
| B. Local editing | With the same visible and affected geometry, does adding unrelated artwork increase editing work? | Replay the same gesture up to one million total items. Count inspected items, queried candidates, copies and uploads as well as time. |

**Order.** Establish a failing replay. Fix first-draw feedback in A. Use the same replay to remove document-wide work in B. A supplies a correct visual reference for B. Give each step a separate reviewable diff. Run focused checks after each step and the full verification sequence before accepting either experiment.

## Design decisions and limits

- Borrow Blick's distinction between the live playhead and an available decoded frame. In Arrange the editable source, its controls and hit policy must reflect current input. Exact derived copies may lag during expensive work. Keep masks, dependent fills, projected strokes, origins and replica identities together in the last complete result. Independent publication of pieces participating in one parity calculation can create false holes.
- Borrow Blick's compact query data and reuse it across gestures. Preserve the flat document, existing IDs, command union, SPMD pool, D3D11 and file formats. Index ownership must survive changes to what the renderer considers stationary. An additional index costs memory and needs maintenance. Extend existing arrays first.
- Keep analytic editing, snap and export coordinates in f64 millimeters. Snap display glyphs to pixels. Use existing command and geometry routines for calculations. No second editor, generalized dependency engine, new package, saved topology format, GPU score masking or renderer replacement.
- UI work includes interaction, bounded lookups and patches, composition, bounded uploads and presentation. Workers own exact clipping, large contours, projection and spatial rebuilds using immutable inputs. Never use a low selection count to justify exact work on the UI thread. Keep tests and offline exact export independent of the interactive fallback.
- Hot paths must reuse allocated storage. Keep gesture data in app-owned storage across frames, use frame scratch only within a frame, and give jobs their own immutable lifetimes. Do not retain pointers into temporary arrays or mutable document items. Preserve idle sleep, first paint and device recovery.

## Baseline to reproduce

The prior offscreen probe used the keyboard handler and transform procedures with interactive rendering enabled. It did not measure actual presentation or exercise the whole GUI event order. Reproduce these findings on the implementation checkout before changing behavior.

| Existing behavior | Where to inspect | Risk |
|---|---|---|
| With two linked placements at 128 and 129 items, Tab in, Tab out, Segments and first drag matched the previous image. Cancel briefly lost the selected handle. At 127 and on standalone scores the first draws were current. | [Held canvas](src/drawing.odin#L5072) and [return before live drawing](src/drawing.odin#L6585) | A quick replay can show stale controls. Removing only the return can produce duplicates. |
| The first free drag requested +12, +3 mm at 2 px/mm. The marker remained at (38,38) instead of (62,44) until publication. | [GUI frame](src/main.odin#L2681) and [late drag initiation](src/main.odin#L3094) | A new gesture can miss the current draw even without a worker delay. |
| In a separate snapping-enabled update the 128-item linked fixture populated 237 display pieces synchronously. | [Transform begin](src/interaction.odin#L757), [snap](src/drawing.odin#L396) and [display cache miss](src/paths.odin#L501) | Clearing the render partition also disables indexed snapping. |
| The pending Nodes image is compared to Normal and release to Edit. | [Engraving preview test](src/drawing.odin#L6372) | A test protects the stale controls as well as the desired mask continuity. |

## 0. Shared test and measurement setup

### 0.1 Build a deterministic interaction replay

- [ ] Inspect working changes and active builds. Record commit, source hashes, compiler flags, renderer, driver, viewport, scale, refresh rate and fixture details. Run the existing suite first. Preserve any pre-existing failures and reference images separately. Read each domain file fully before editing it.
- [x] Add an Odin integration test in [tests_integration.odin](src/tests_integration.odin#L1943) following the existing `UI_Input` and `app_gui_frame` example. Reuse the node and motion fixtures where applicable. Use a fresh app, tracked allocator, offscreen D3D11, real viewport layout and `app.headless = false` for the interactive phase. Settle initial resources once. Derive screen points from the actual vector rect and camera.
- [ ] Construct a standalone score fixture and a linked fixture from `cabinet_v1`, Send Flat and a duplicate displaced by 110 mm. Add free scores and a closed engraving crossing material near a hole. Reserve one isolated endpoint for the pixel check. Compute the number of filler items once before appending. Assert total item counts, including initial workspace items, of 127, 128 and 129. Record source, origin and target IDs.
- [x] Drive Tab, keys 1–5, pointer down, movement within the 4 px threshold, first movement beyond it, multiple reversals, release at a new coordinate, Escape, right-click, focus loss, Undo and Redo. Use separate commit and cancellation gestures. Exercise Move and Rotate with tap and hold around 250 ms, Shift constraints, Ctrl snap bypass, axis locks, pan, zoom and Eagle Eye. Check normal artwork and part movement as well as node movement.
- [x] Replay the drag both with and without snapping. Move the source off the part and back. Include a new edit immediately after Undo. Assert state and displayed positions **before any worker wait**. Never call a transform helper directly in the test intended to catch GUI ordering failures. Keep lower-level math tests separate.

### 0.2 Make slow work reproducible

- [x] Add a test-only gate after immutable capture and before projection computation or publication. Hold all lanes at a safe common boundary with a bounded timeout and guaranteed release before teardown. Exercise both the compact projection and staged rebuild paths. Separately occupy the pool with unrelated work to test requests that have yet to dispatch. Never suspend OS threads or wait inside the UI frame.
- [x] Seed a valid visible generation before holding. During the hold, drive events without draining workers. Advance the automated test by input steps, not arbitrary sleeps. Run one wall-clock five-second hold for acceptance. A timeout fails the test. Release, pump frames with a deadline, then verify the final result. Also release an obsolete job after Cancel, Undo, a replacement gesture and document replacement.
- [ ] Split the existing pending PNG assertion. Compare unchanged material, hole and projected regions against the previous complete result with expected tint and pose applied. Independently check positive and negative handle regions, current source endpoints and absence of an obsolete active stroke. Keep existing intentional ghosts distinguishable. A blank frame, an extra copy and a stationary control must each fail.
- [x] Compare settled source, origin, target, layer, interval endpoints and loop coverage against a fresh exact projection of the **full committed fixture**. Use the existing hole interval checks in [motion history](src/tests_arrange_motion.odin#L85). A reference generated from the same compact candidate list can miss the same objects. Keep GPU readback outside timing runs.

### 0.3 Observe the submitted frame

- [ ] Extend [the profiler](src/profiler.odin#L135) and the test harness with a bounded trace. Stamp input when consumed, then record the actual handle mode, source ID and pose at draw binding. Include exact generation, displayed pose sequence, worker state, invalidation reason and requested final pose. Do not infer displayed mode from `app.draw.tool`.
- [ ] Count full artwork collections, items examined by phase, candidate and participant counts, synchronous projection calls, contour and index builds, geometry dispatches, copied bytes, upload bytes and undo records. Distinguish UI from worker calls. Avoid new document scans for diagnostics, including the existing recording-time moving-item scan. Keep production overhead off by default.
- [ ] Save per-event results, failed-frame PNGs and a small state dump under ignored build outputs. Prove that the replay catches the original defects. A test that never observes the intended worker state is inconclusive.

## A. Independent interaction

### A1. Resolve the input before drawing the canvas

**Files.** [main.odin](src/main.odin#L2865), [panels.odin](src/panels.odin#L2861), [interaction.odin](src/interaction.odin#L713), [commands.odin](src/commands.odin#L60).

- [x] Trace keyboard translation, early command drain, camera handling, established transforms, viewport hit testing, geometry emission and the late command drain. Mark the single owner of each press, move and release.
- [x] Resolve Arrange pointer actions once after UI capture and viewport ownership are known, before both `app_emit_vector_space_geometry` and `draw_canvas`. If current capture depends on layout, separate viewport input resolution from canvas emission at the panel boundary. Do not run the entire UI twice. Keep unrelated widget commands in their existing phase.
- [x] Preserve native text editing, palette and modal priority, pane resizing, double-clicks, box selection, focus loss and existing keyboard bindings. Consume the threshold-crossing sample immediately, including press and release in one input batch. Prevent the previous late branch from processing it again.
- [x] Reuse the existing command variants. Route any new document mutation through `Command` and the headless runner before UI wiring. A mode or filter switch can resolve selection without changing geometric intersections.

**Pass when** the first eligible draw shows the picked control and the latest delta with an idle pool. No extra click, duplicate commit, camera jump or click through another panel.

### A2. Separate live controls from retained geometry

**Files.** [drawing.odin](src/drawing.odin#L3891), [vector_draw.odin](src/vector_draw.odin#L396), [render_d3d11.odin](src/render_d3d11.odin#L1429), [shaders.odin](src/shaders.odin#L113) only if needed.

- [x] Inventory what `last_quads`, `last_anchors`, retained stroke records and projected records contain. Mark material, fill, replicas, source, tint, controls and transient guides. Identify mixed curves whose records currently interleave strokes and handles. Preserve existing absolute mask offsets and origins during the transition.
- [x] Make `draw_retained_canvas` supply the reusable geometry portion even on a hold. Always reach a common live composition step. Bind line anchors from the **current** filter and selection. For mixed curves use reusable control coordinates or visible candidates and the existing `draw_node_allowed` rules. Preserve anchors outside curve bounds. Keep controls separate from the held data without introducing per-widget draw calls.
- [x] Draw the current editable source exactly once. For one-record lines reuse validated subrange patches. For variable-length or clipped records exclude the old active records by identity and substitute the current ones in painter order. Ensure data for parked and moving sources remains available on both transition frames. Use a bounded visible source fallback when patching fails. Never silently omit the selected curve.
- [x] Apply current tint, selection, warp controls, hover and snap marker at composition. Preserve projected artwork below originals and correct clipping. Reproject from current camera coordinates when the view changes. Never replay stale screen-space quads after camera or viewport changes.
- [x] Audit both `Vector_Cache_Key.nodes` and the artwork `ready/partitioned` checks. Remove a presentation field from a geometry key only after its visual effects have moved to live binding. Avoid dispatching a full rebuild on pure filter changes, including the ≥4,096-segment path. Keep special handling for real warp source changes.

**Pass when** Tab in and out and all five filters draw correctly with the pool blocked. No projection, contour reconstruction, spatial rebuild or unchanged base geometry upload is caused by the switch. Small control updates are allowed.

### A3. Keep previews current through commit and cancellation

- [x] Give the active gesture ownership of the current transform. Reuse `path_preview`, `draw_edit_curve` and existing transform commands. Begin with the currently resolved participants. B replaces how these are found. Keep committed source coordinates available for Cancel.
- [x] For rigid motion bind the current transform to compatible attached content. For partial node edits recompute the active curve and affected neighbors. If a rigid fill preview is invalid, retain the coherent exact coverage and show the live boundary. Move large closure and clipping fallbacks off the UI thread, including the [direct canvas path](src/drawing.odin#L6588) below 128 items.
- [x] On release apply the final pointer sample, validate once and commit one document change with one undo entry. Keep the final source visible until its replacement is ready. Invalid or zero-motion edits leave no undo entry. Cancel restores original source and handles in that draw. Clear transient state on exit, focus loss and teardown.
- [x] Keep the [existing pool](src/lanes.odin#L272). Distinguish desired, dispatched and visible poses. Allow one running projection and one replaceable latest request. Capture document identity, geometry revision, gesture and sample sequence. While busy update the desired pose and wake on completion. Never tag an undispatched request as running.
- [x] Publish only compatible complete results in increasing pose order. Preserve progress during continuous movement. On reversal invalidate incompatible pending movement, on release require the final pose, and on Cancel, history changes or document replacement reject obsolete results. Revalidate after staged uploads. No publication may set the current tool, camera, selection or source pose.

**A exit test.** Repeat the full sequence under the five-second hold. Require zero stale first draws, zero missing controls, no blocked UI waits and exact convergence after release. Verify the last submitted pose remains stable through late completions. Record remaining scans and first-snap projection for B. If snapping blocks input, A stays open until B fixes it.

## B. Local editing

### B implementation and limits

**Result, 18 December 2026.** Keep the independent score edit path. All 176 tests passed. Across 10,000, 200,000 and 1,000,000 items, none of 3,906 timed local steps exceeded 6.94 ms. Two exceeded 4 ms. The three edited records stayed separate through release and history. The linked release median increased from 0.008 to 0.038 to 0.068 ms. From 200k to 1M, its tree visits grew from 32 to 36, candidate hits stayed at six, and the largest retained edit upload stayed at 384 bytes. The linked fixture's initial submission was much more expensive at 1M, taking 35.645 ms to submit 64,001,024 bytes.

**Timing remains open.** The 10k performance command passed with hardware recovery. The 200k, 1M and augmented 200k project runs passed all ten tests each but exceeded the dense GPU budget on 29, 31 and 31 of 36 samples respectively. The full GUI replay from A still showed occasional misses. The available interactive recording covers only Normal mode and predates B. These results establish bounded work for the tested edits. End-to-end 144 Hz and the cost of dependent edits remain unverified.

| Event | Data used and invalidated |
| --- | --- |
| Open or rebuild | `draw_retain_sources` builds source and placement bounds. Controls have separate point bounds so a long tangent cannot expand a clipping query. The item array, length and revision identify the committed geometry. |
| Pick or change filter | `draw_local_selection` resolves ordered candidates, previous targets and endpoint neighbours. `draw_query_path` follows endpoint keys. A compound can join disjoint contours, so it falls back to the complete path resolver. |
| Press and move | The ordered slots and node masks refer to committed geometry until confirm. `app_begin_vector_transform` captures the pivot and grab point. A changed command epoch cancels the local gesture. Automatic snap excludes moving points. Explicit reference picks can intentionally use original geometry. |
| Draw | A free score keeps its committed spatial entry. Patch the resident stroke or draw the current curve over the stationary window. Check old and preview bounds against material on each sample. If either intersects, submit a consistent placement set to the projection worker. Suppress obsolete replica snap targets while results are pending. |
| Confirm or cancel | Confirm validates the transform and refits the changed leaves and pick blocks. Cancel discards the pose and restores the original strokes. Independent edits reuse the base sheet and part geometry. |
| History | Three separated participants cannot fit two runs without packing a gap. Synchronized node edits record ordered slots and packed records, including pending selection changes. `app_restore_node_pose` follows those records back to the checkpoint. Eviction folds the patch into the next checkpoint. Project files retain their original format. |

The scaling test covers independent score edits in a valid scene. It does not bound a full connected selection, stale document replacement, active warp or diff, or dependent engraving contours. Affected projection jobs still capture the complete placement set. Explicit snapping checks non-artwork corners, and nearby material can still require walking its segments. Missing projected snap points wait for the existing worker result. There is no separate per-replica request queue. The checklist below records the original design goals.

### B1. Give queries a lifetime independent of rendering

**Files.** [drawing.odin](src/drawing.odin#L4162), [main.odin](src/main.odin#L1911), [vector.odin](src/vector.odin#L1384), [vector_draw.odin](src/vector_draw.odin#L329), [paths.odin](src/paths.odin#L82).

- [ ] Inventory existing source extents, replica bounds, pick blocks, selection spans, slot maps, endpoint keys and path IDs. Document which exclude moving artwork. Reuse the existing bounds representation and generation checks. Separate query validity from `nodes`, `dragging`, `partitioned`, camera and stroke residency. A source temporarily excluded from a draw stream must stay queryable.
- [ ] Maintain a committed source index keyed by document identity and geometry changes. Keep geometric bounds tight for projection. Make controls queryable even when a cubic handle lies far outside its curve. Compare conservative bounds against a compact index of outlying controls before paying for another tree. Test a single extremely long control.
- [ ] Preserve pick blocks for label, part and sheet priority. Check both normal and node snapping, including [explicit snap stages](src/interaction.odin#L536). Replace unconditional scans of all parts or placement lists with spatial candidate queries where measured. Reuse immutable segment bounds for nearby complex material. Do not reconstruct all part contours to find one anchor.
- [ ] Derive endpoint adjacency with the existing `draw_end_key` precision, group and island rules. Keep explicit targets separate from implicit neighbors. Reuse `path_ids` for path operations, including compounds. Preserve intentionally independent duplicates, circles, retraced paths and warp exclusions. Connectivity for selection, closed fill parity and stroke rendering have different semantics.
- [ ] Build large replacements using existing lane scratch, barriers and disjoint outputs. Publish after identity validation and retain storage until all readers finish. For small edits, refit affected leaves, ancestors and pick blocks. During a rebuild, query the previous compatible index minus old changed IDs plus current changed records. Never mix documents or accept an obsolete slot after deletion. If a large change invalidates the whole index, stage the matching query data with the new document before switching.

**Pass when** the same cursor location yields identical ordered hits, including off-curve controls and coincident endpoints, before and after mode, camera and render partition changes. Compare against exhaustive queries in tests only.

### B2. Capture the active gesture once

**Files.** [interaction.odin](src/interaction.odin#L713), [drawing.odin](src/drawing.odin#L2392), [paths.odin](src/paths.odin#L126).

| Lifetime | Required state | Update rule |
|---|---|---|
| Selection | Ordered source IDs, explicit targets, resolved node masks | Reconcile previous and new targets, including touched endpoint neighbors. Rebuild on topology or selection meaning changes. |
| Press to end | Source IDs, validated slots, original coordinates, selected node masks, grab offset and pivot | Capture once. Rebase deliberately when changing transform mode or pivot. Never accumulate rounded screen deltas. |
| Pointer sample | Current camera, exact delta or angle, constraints, snap result and affected bounds | Evaluate against captured originals. Refresh nearby candidates as the pose moves. |
| Background request | Immutable affected inputs and identity tokens | Capture only when dispatched. A newer requested pose must not mutate running inputs. |

- [ ] Extend the existing transform state with reusable ordered participant storage. Replace `draw_node_range` as the source of membership. Keep contiguous spans as a storage optimization only where complete. Two selected items far apart must not pull all intervening items into capture, preview or commit.
- [ ] Resolve selection through the existing hit and edit rules. Include old selection for replacement, additive and subtractive operations. Maintain deterministic document order for overlapping hits. Preserve Auto, Anchors, Handles, Segments and Paths semantics. Test entering with a selected connected path and exiting with partial targets.
- [ ] Capture the actual grabbed control and pointer offset once. On motion reuse current constraint and transform logic. Query only stationary candidates plus valid changed records. Exclude stale positions of moving nodes while retaining eligible fixed endpoints of partly edited curves. Freeze participants for the gesture, not the set of newly intersected parts.
- [ ] Eliminate the interactive `draw_snap → path_display → path_project` fallback. Use valid committed snap data and current preview geometry. Reuse projected points only when source, origin, target and pose match. If exact geometry for a projected snap is missing, request it asynchronously and keep other valid snap targets responsive. Expose unresolved snap cases in the trace and test them explicitly. Never commit a snap to a stale replica.
- [ ] On finish verify IDs and document ownership, run existing validation and update exactly the touched curves. On Cancel discard preview state without reconstructing unrelated items. Reset on document replacement, undo and failed commands. Check repeated gestures for retained scratch pointers and allocation growth.

**Pass when** first and subsequent pointer updates run zero synchronous exact projections and zero whole-document participant searches. Nearby candidate counts may vary with real overlap. A path selection touching all curves is a separate stress case.

### B3. Invalidate by actual effects and preserve history

**Files.** [commands.odin](src/commands.odin#L210), [drawing.odin](src/drawing.odin#L217), [project.odin](src/project.odin#L367), [vector_draw.odin](src/vector_draw.odin#L413).

- [ ] Have successful commands report actual affected IDs or verified ranges alongside existing change flags. Use a small bit set only if it replaces repeated inference. Keep document replacement and unknown topology changes conservative. Ensure the command wrapper, history creation and canvas do not independently schedule the same work. Preserve revision guards even when a selection-only edit creates no undo entry.
- [ ] Remove global eligibility checks such as `local_art` from local editing decisions only after a dependency query proves independence. A distant engraving disables no unrelated edit. A single score touching thousands of edges still schedules worker processing. Use the union of the old and new candidate families, including prior hits when moving off material. Preserve linked copies and distinct origins.
- [ ] Track old and new adjacency around affected endpoints. A merge or split may change the entire connected path. Rebuild only the proven affected component when feasible. Escalate uncertain or large changes to a worker using the existing complete reference implementation.
- [ ] Audit undo capture and restoration separately from rendering. Use sparse history only with a synchronized predecessor and a complete write set, including previous selection. Measure the cost of disjoint slots and checkpoint eviction. If the existing two-range representation cannot cover the edit efficiently, demonstrate that cost before extending in-memory patches. Keep full restoration for unknown baselines. Never truncate a change to fit a range.
- [ ] Verify commit, Cancel, Undo, Redo, edit after Undo, history eviction, save while a job is active, reopen and export. Check grouped parts, artwork and partial node selection together. Preserve saved-project compatibility and immutable save snapshots. Inspect packed records and the resulting SVG/DXF coordinates.

| Change | Update immediately | Reuse or schedule |
|---|---|---|
| Tool, filter, hover, selection | Presentation and resolved targets | Reuse geometry, masks, spatial bounds and intersections |
| Pan or zoom | Camera and visible records | Reuse world data, refill or rebase a visible window as necessary |
| Free score movement | Active stroke and touched bounds | Update affected linked spans, reuse unrelated fill topology |
| Partial engraving edit | Current controls and outline | Recompute dependent closed loops and parity together |
| Rigid placement movement | Pose and compatible attached geometry | Recheck changed relationships with free artwork |
| Undo, Redo, load | Invalidate obsolete work, restore matching source and selection | Reuse validated state or stage a replacement from immutable input |

### B4. Prove scaling with controlled fixtures

- [ ] Hold viewport, camera, selected IDs, local geometry, visible count and pointer path fixed. Add unrelated offscreen items to reach 10,000, 200,000 and 1,000,000 total items. Include a small 1,000-item reference in the Odin fixture. Verify the actual visible and participant counts before comparing timings.
- [ ] At each size run standalone lines, mixed curves, linked placements with holes, and a distant engraving or warp group. Interleave distant fillers between two selected slots. Exercise spans 511, 512 and 513 and much larger gaps. Separately vary 127/128/129 items, 4,095/4,096/4,097 projection segments and 32,767/32,768/32,769 stroke records. Change one threshold at a time.
- [ ] Include controls for genuinely increasing work. Show all handles, select an entire connected drawing, move one source across a high-edge part, then move many linked placements. Report these separately from the fixed-local-work case. Do not hide a slow full-selection path in a local-edit average.
- [ ] Measure first use separately from warm repetitions. Replay at least 30 warm gestures per large fixture in optimized builds. Report median, p95, maximum, missed intervals and candidate counts for entry, pick, begin, first snap, steady move, reversal, release, Cancel, Undo and Redo. Time command handling, canvas construction and GPU submission separately. Keep test readbacks and reference recomputation outside timed windows.
- [ ] Extend [performance.ps1](tests/performance.ps1#L147) to include the node interaction, resident preview, motion history and new replay checks at 144 Hz. Currently the extra names and `NODE_ITEMS` are enabled only under `-Enforce240`. Reject absent samples and stale draws independently of timing. Preserve existing thresholds. Keep expensive size sweeps outside the normal debug suite.

**B exit test.** For fixed local edits, no growing scan, full document copy, full unchanged GPU upload or exact UI projection as distant items are added. Tree traversal may grow with depth. Report inspected nodes separately from candidates. Investigate any timing growth against the counters. If release or sparse history still scales with unrelated items, record B as incomplete even if pointer motion passes.

## Verification and decision record

### Fast feedback during implementation

Use the proposed test names `test_arrange_first_draw` and `test_arrange_local_queries` for the new integration cases. Once both exist, run the focused checks below after shader generation. Keep the small boundary fixtures in the default tests. Run the large optimized fixtures separately.

```powershell
.\build.bat shaders
odin test src -out:build/arrange_ab_tests.exe -collection:ext=./ext -vet -strict-style -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 "-define:ODIN_TEST_NAMES=main.test_arrange_first_draw,main.test_arrange_local_queries,main.test_node_interactions,main.test_node_resident_preview,main.test_arrange_motion_history,main.test_engraving_preview"
```

### Required run order for implementation

Run serially from the repo root on the delivered source. Use the local driver's actual output locations. This checkout puts many test PNGs and logs in `.build/`. Keep any new experiment artifacts under ignored `build/`. Preserve concurrent sessions and use a disposable project copy. Replace the final two example paths with real local inputs.

```powershell
.\build.bat
.\tests\performance.ps1 -Items 10000 -CheckRecovery -Enforce144
.\tests\performance.ps1 -Items 200000 -Enforce144
.\tests\performance.ps1 -Items 1000000 -Enforce144
.\tests\performance.ps1 -Items 200000 -EngraveProject .\build\out\representative-copy.plyp -Enforce144
.\tests\performance.ps1 -Profile .\.build\logs\profile-REPLACE.csv -Enforce144
```

- [ ] Recheck source hashes. Rerun affected checks after concurrent edits. Require strict build, tracked-memory and invariant checks. Inspect state JSON, exported vectors, normal and edit PNGs, representative project replay and first-frame failures. Check that cache contents re-upload after recovery and that idle returns to sleep.
- [ ] Record hardware and software results separately. Capture cold and warm CPU cost, command and upload peaks, worker latency, counts of matched and missing GPU samples, stale draws, frames above 4 ms and intervals over 6.94 ms. Match delayed timestamps by frame ID. A simulated reset checks recovery only.
- [ ] Record actual interactive sessions with first press, mode switches, final release and publication. Separate synthetic stress, augmented project replay and observed frame intervals. The engineering targets are sub-4 ms frames, 144 Hz where supported, zero idle CPU and at most 10 MB for an empty app. Offscreen timing cannot establish sustained presentation or physical input-to-display latency.
- [x] Recheck the existing fill comparison separately before interpreting visual differences. On 18 December 2026, `.\build.bat` compiled the debug app and passed 173 of 174 tests. [test_projected_fill_generation_sync](src/drawing.odin#L6497) reported 617 differing pixels after a camera change. Preserve its reference and tolerance. The updated GPU pixel-center calculation now matches the reference.

| Decision | Keep the change if | Reconsider if |
|---|---|---|
| A | The blocked-worker replay shows current controls and exactly one active source, with coherent derived results and correct eventual geometry. | Feedback needs worker progress, camera motion loses coverage, or old results overwrite a newer edit. |
| B | Independent of distant content, local gestures inspect only relevant candidates, preserve hit order and undo, and meet measured budgets. | The new structures duplicate information without reducing scans, grow without bound, or silently alter snapping or connectivity. |
| Follow-up | Remove superseded branches after parity and timing are established. Identify remaining cost from release traces. | Keep the prior correct path for unsupported cases. Report gaps explicitly. Consider GPU masking only if exact projection still dominates. |

For each implementation diff record the changed procedures, behavior removed, exact test commands, fixture sizes, artifact paths, measurements, unresolved failures and any rollback. Keep A independently reviewable if B needs further work. Neither experiment requires changing the Fusion exporter.
