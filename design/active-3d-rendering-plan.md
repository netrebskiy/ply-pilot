# Active 3D rendering under 4 ms

## What counts as success

Keep the image and interaction contracts fixed. Optimize the active 3D view while it is moving. An idle view or a cached frame is a separate workload.

- Target **under 4.00 ms p95 for the complete GPU frame** on the reference hardware at 1920 × 1080, for both 2,000 and 5,000 parts. Measure orbit, pan and zoom separately with the editor full size and split with Canvas. Report median, p95, p99, worst frame and count above 4 ms for each workload. Treat this percentile as a proposed release criterion. Report hard deadline misses separately.
- Include clears, geometry, shading, edges, selection, canvas, overlays, UI and final output transfer. Keep CPU work, time waiting for Present and actual display cadence separate. A shorter GPU interval achieved by moving a wait outside the timers fails the test.
- Keep CPU preparation and submission under 4 ms p95 and at least as fast as their paired baseline. Check input to first changed frame and queue depth. Verify sustained 144 Hz on a capable display using consecutive DXGI presentation statistics and missed refreshes. The current 120 Hz display can establish GPU cost and 120 Hz pacing only.
- **Reject any visible regression or repeatable slowdown elsewhere**, even if active orbit meets the target. If the hardware cannot reach 4 ms with these constraints, report the measured floor and limiting pass. Do not introduce a lower-quality motion mode.

## Starting evidence

The [split-pane profile](instruction-board-measurements.md) holds the editor at 960 × 1080 in a 1920 × 1080 window. At 5,000 linked plates, GPU medians were 6.043 ms closed and 6.075 ms with two 620 px steps. The latter p95 was 6.979 ms, leaving about 3 ms to remove at p95. Each warm frame drew one editor mesh view and uploaded no poses. Retain the independent canvas and editor invalidation. The active view still needs a fresh projection on every camera change.

The [linked fixture](../src/tests_instruction_instances.odin) places plates in two long columns. Its screen coverage and overdraw differ from a compact cabinet. The [orbit probe](../src/tests_board_profile.odin) excludes surrounding dock panels. Neither result establishes the full application budget.

### Diagnostic run on this checkout

Two isolated optimized builds used the existing hardware orbit trace and delayed queries. The first reported existing stage markers. The second placed three markers immediately before and after [render_view_mesh](../src/render_d3d11.odin#L1934) and after the editor edge pass. No rendering behavior changed. Each condition used 20 warmup and 120 measured frames. Values below are milliseconds from the second run, with two stationary 620 px steps.

| Parts | GPU median / p95 | Setup median | Mesh median / p95 | AO, effects and edges median | Final passes median |
|---|---|---|---|---|---|
| 2,000 | 4.094 / 8.747 | 0.261 | 2.610 / 5.607 | 1.060 | 0.324 |
| 5,000 | 5.843 / 7.238 | 0.195 | 4.025 / 5.005 | 1.340 | 0.249 |

**Start with the mesh pass.** It exceeds the entire target on its own at 5,000 parts. The first run measured 0.171 ms median for AO and 0.257 ms for resolve in that case. Neither can close the gap. In the second run the 2,000-part p95 exceeded the 5,000-part p95. Repeat in reverse order, capture GPU clock and contention if available, and inspect individual slow frames before treating the tail as a model-size effect.

**First implementation experiment.** In [view_prepare](../src/view_3d.odin#L103), record whether the prepared pose buffer is entirely identity when it is already being populated. Invalidate eligibility on any pose edit, material override, patch, ghost, X-ray or rope change. Reuse the board’s identity shader behavior in the editor only where outputs are equivalent. Keep the CPU pose data available for picking and editing. Compare the same view with all identity poses, one moved part and many independent poses. If a single edit erases a material win, test partitioning stable and changed occurrences while preserving draw order. If the mesh cost follows pixel coverage instead, investigate fragment shading before investing in instancing.

**Next experiment.** Split the remaining edge cost from AO and effects. Test compact indexed geometry for shared mesh and edge inputs only if vertex work or memory traffic dominates. Preserve distinct hard normals, UVs, line attributes and occurrence IDs. Reassess the complete GPU frame after each change. The current 5,000-part p95 needs roughly 3.24 ms of improvement. The available savings still need measurement.

## Measurement and decision order

1. **Establish paired baselines.** Keep a reference executable with its original shaders. Record revision and local changes, GPU, driver, power state, DPI, resolution, pane rectangles, swapchain settings, model and exact input trace. Include cold startup and first interaction separately. Replay fixed frame-by-frame camera transforms and a wall-clock input trace. Alternate reference and candidate runs on the same machine, with no concurrent builds. Start with five pairs and 1,000 measured frames per case after warmup. Repeat noisy results. Use the existing [windowed probe](../src/tests_board_profile.odin) for diagnosis and the complete app for acceptance.
2. **Attribute the cost.** Extend the [delayed D3D11 queries](../src/render_d3d11.odin#L442) in profiling builds only. Split clear and upload, opaque mesh and materials, ambient occlusion, effects and ropes, analytic edges and markings, selection, retained panes, resolve, overlays, UI and final copy. Match results to submitted frame IDs. Reject disjoint samples, report missing samples and never flush or wait in the frame loop. Compare against a run with only the outer timer to quantify instrumentation cost. Record drawn indices, shaded coverage, mesh views, CPU body visits, bytes copied and uploaded, allocations and working set.
3. **Separate pixel cost from geometry cost.** Hold the window fixed and vary the editor rectangle, then hold the editor fixed and vary the window. Vary visible triangle count at matched coverage and coverage at matched triangle count. Include empty background, sparse assemblies, a dense full-screen view, highly occluded solids, unique geometry, linked parts, heavy engraving and selection. Inspect the slowest frames individually. Stage medians and percentiles cannot be added to predict frame percentiles.
4. **Change one measured cost at a time.** Rank candidates by measured recoverable milliseconds, including their setup, bandwidth and invalidation costs. Test a small reversible prototype, compare against the reference and rerun the complete frame. Keep only proven wins. Stop adding complexity when the acceptance checks pass.

## Candidate changes and stop conditions

**Shared data contract.** Keep CPU model geometry, analytic curves, stable body and face IDs and command ownership unchanged. Derive render buffers from immutable snapshots. Separate component-local geometry from occurrence pose, visibility, material coordinates, effects and picking identity. Cache only derived data with an explicit owner, revision, byte budget and resize/device-loss path. A camera move changes view constants. A one-part edit updates the affected occurrence and its actual dependents. Avoid rebuilding geometry, sorting all bodies on the UI thread or adding synchronous GPU readbacks.

| Measured cost | First experiment | Conditions for keeping it |
|---|---|---|
| Opaque geometry | Reuse the [existing identity-pose shortcut](../src/instruction_board.odin) for eligible editor buffers. Establish eligibility when poses or effects change. Skip redundant pose fetches and transforms, preserving per-body flags and style. | No per-frame scan. Verify material overrides, selected bodies, mirrored poses, ghost passes and editing transitions. |
| Repeated vertex or edge data | For proven identical components, use indexed shared geometry and independent occurrence records. Validate world coordinates and remap all per-face and per-edge data. Preserve original ordering where depth ties, blending or stencils depend on it. | The [mesh path](../src/render_d3d11.odin#L1608) already submits a single indexed draw. Instancing must measurably reduce bandwidth or transformation cost without multiplying submission work for unique parts. |
| Analytic edges and markings | Measure plain lines, engraved fills, score replacements and swapped back lines separately. Skip provably hidden spans before rasterization and reuse identical edge endpoints only when all shader attributes agree. | Preserve exact endpoints, line rasterization, depth bias, hidden-line behavior, engraving holes and stroke order. No line thinning or subpixel feature removal. |
| Offscreen geometry | Start with conservative bounds for immutable draw ranges. Include transformed extents, stroke footprint, motion, ropes and other effects. Reject only fully outside ranges. | Include culling and command costs in the result. Keep partially visible and uncertain ranges. Avoid per-body draws, stale visibility and CPU traversal of the entire scene during local edits. Add a hierarchy only if measured necessary. |
| Fragment shading or overdraw | Isolate material evaluation and score lookups. Hoist invariant work, share exact calculations and test depth rejection where visibility is already known. | Preserve derivatives, color, normals, cut faces and both sides of open geometry. A discarded fragment must never write depth. Do not globally enable backface culling or forced early depth. |
| AO or selection in dense close-ups | Restrict work to conservative affected regions with all sampling margins. Preserve the [depth sample selection and 12 taps](../src/shaders.odin#L1161), absolute sample origin and outline footprint. | No reduced-resolution buffers, fewer samples or temporal interpolation. Reject seams, halo changes or missing newly exposed pixels. |
| Clear, resolve or transfer | Measure bandwidth and waits separately. Reuse unchanged pane pixels only when every input matches. Compare a bounded region resolve with the existing full resolve, including the final copy and UI. | Never assume a newly acquired back buffer contains last frame’s image. Include resize, occlusion, recovery and fast alternating pane movement. |

## Quality and interaction checks for every candidate

Compare the same frame IDs from the reference and candidate on the same adapter. Use a separate correctness run for readback. Keep full-resolution rendering, 4× MSAA and its coverage, the existing depth precision, AO taps and falloff, material response, line widths, sample positions and painter order throughout motion. No dynamic resolution, simplified geometry, skipped effects, stale frames or extra presentation buffering.

- Require exact output for unchanged paths. For changed arithmetic, investigate every pixel difference. A one-code-value rounding difference is eligible for review only when explained by the same sample values and coverage. Reject changed silhouettes, missing thin features, flicker, unstable shading, altered holes, color shifts or selection changes. Compare intermediate coverage, depth, IDs and final color. Examine frame sequences at subpixel motion, reversals and the first frame after stopping.
- Include thin parts, near-coplanar surfaces, grazing angles, mirrored and stretched instances, wood grain, contact shadows, front and back engraving, nested holes, open paths, receiving-part clipping, fade, X-ray, motion, ropes, highlights, translucent guides and overlapping insets. Preserve full geometry for picking and publication. Compare pixel picks, box selections, exported raster pages and exact SVG/DXF geometry.
- Extend the [split redraw, zoom, batch and history tests](../src/tests_instruction_board.odin). Exercise camera changes during live edits, cancellation, undo/redo, save, version checkout, resize, pane switching, minimize/restore and device recreation. A stationary canvas must retain identical pixels, with zero board mesh draws and pose uploads during editor movement. Moving Canvas must preserve an unchanged Step 3D pane.

| Interaction | Measure against the paired baseline |
|---|---|
| Step 3D and Arrange | Orbit, zoom, pan, hover, picking, selection, drag, one-part and linked edits, rope edits, cancel and commit. Track input delay, frame tails and unrelated geometry touched. |
| Instructions | Shift+E early and late, first correct image, 1,000 shared and distinct steps, cold 50/95/100% coverage, warm navigation, crossing 64/128/512 px boundaries, maps and live previews. |
| Vector, UI and other studios | Drawing, engraving, moving and snapping artwork, scrolling, typing, color picker, docking, panel resize and studio changes. Check frame times, command latency and invalidation. |
| Project lifecycle | First paint before D3D, startup, load, save while editing, undo/redo, version checkout and export. Check elapsed time, memory peaks and work on the UI thread. |
| Resource lifetime | Empty app at most 10 MB, no idle redraws or CPU work, no growth across repeated opens, resizes or device recovery. Account for every new CPU and GPU allocation. |

Keep timing outside correctness assertions. For each interaction report paired differences in median, p95, p99 and missed refreshes alongside baseline-to-baseline variation. Investigate any adverse shift. If noise hides a potential regression, repeat with longer runs and treat it as unresolved. Do not trade a slower interaction for an aggregate win.

## Delivery

Keep experiments isolated from the production path. Use one rendering path across model sizes, renderer-owned derived data and explicit lifetimes. Keep history, persistence and export inputs authoritative. Remove losing experiments and superseded paths. Run `build.bat` from the repository root for each candidate selected for integration. Archive optimized traces, reference and candidate images, diff results, interaction measurements and remaining limits. Ship only after both correctness and performance checks pass.
