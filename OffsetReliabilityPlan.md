# Reliable wide offsets and responsive previews

## Outcome and scope

Keep the existing controls, shortcuts, corner styles, selection, replace mode and undo behavior. Preserve arbitrary open paths, closed profiles, holes, separate placements and the LightBurn reference. Use the existing Odin package, lane pool, headless commands and scratch arenas. This plan covers offset reliability and speed. Recheck profile creation wherever shared geometry changes.

## 1. Capture failures before changing geometry

The current imported SVG tests cover 0.05, 0.2, 1 and 5 mm. Only 0.2 mm Round checks expected area and ring count. The fine sweep exercises an L, and the 5,000-line benchmark uses separate rectangles. None establishes correctness or speed for a large offset of an interconnected drawing. The previous optimized run measured about 62 ms outward on the messy SVG at 0.2 mm.

Start with tests/golden/messy-shape-offset-test2.svg through the real importer. Record the imported geometry before welding, after welding and after classification. Identify the two copies spatially and test each alone, both together, and a selection crossing the gap. Keep the original file unchanged.

1. In src/tests_offset.odin add a fast smoke matrix at 0.2, 0.49, 0.5, 0.51, 5, 10, 25, 50 and 100 mm. Start with Round outward. Include Bevel, Corner, Both and valid insets in the extended suite. Use a cancellable, time-bounded diagnostic runner for extreme cases until their cost is understood. A timeout fails and records the case.
2. Derive additional radii from measured clearances between the two copies, narrow necks, holes and isolated strokes. Sweep just below and above half-gap events, using steps on both sides larger than the geometric tolerance. Extend past the drawing width and through the actual merge. Sweep forward, backward and in a seeded random order. Bisect failures and retain small deterministic regressions in the regular suite.
3. Exercise fixed distances and pointer-derived distances independently. Drive the actual preview, click, release, Escape, Undo and Redo paths in src/tests_integration.odin with headless shortcuts disabled. Compare the settled preview and committed selection to the direct solver at the same resolved radius and side. Test rapid reversal and changes of style, selection, revision and project during work.
4. On failure write the original selection, normalized input, raw joins, split edges, retained rings, fitted curves and exported selection under build/out/offset. Record radius, join, direction, input order, document generation, cancellation, lane count, area, bounds, open vertices, timing and peak scratch bytes. Save the first failing stage and a small SVG overlay with the offending coordinates. Extract a minimal fixture by deleting unrelated paths while preserving the failure.

**Exit** — Reproduce a wrong result or timeout with a repeatable command, and distinguish geometry errors from publication errors. If the sweep does not reproduce the reported case, record its coverage and obtain the missing gesture or radius before claiming a fix.

## 2. Establish independent correctness checks

Build the test oracle from the source curves and a manually reviewed description of intended closed areas and open strokes. Do not derive expected filled regions from the production classifier or use the current output as its own golden.

- For Round outward, evaluate membership as inside the source material or within radius of its boundary or any open stroke. Use analytic line and circle distances, restricted arc sweeps and an independent subdividing cubic distance bound. Sample an adaptive grid, every output primitive, original extrema, narrow gaps and both sides of candidate boundaries. Refine ambiguous samples. A missing region can pass an output-only distance check.
- Check that the outward bounds expand by the radius in each axis, that every source stroke is covered and that larger round offsets contain smaller ones within tolerance. Check the union of separate-copy results against the combined result by independent point membership. Allow real component merges and hole closures. Do not freeze the two-ring count at large radii.
- For Bevel and Corner use explicit wedge, acute angle, miter-limit and cap fixtures. Verify join geometry against the source tangents. Test that open Outward and Both coincide, open Inward contributes nothing, and closed Both keeps the two valid boundaries without duplication.
- Check finite primitives, balanced directed incidence, ring closure, duplicate and reversed spans, self-crossings, winding and hole nesting before and after fitting and after SVG/DXF round trips. Separate export tolerance from the internal tolerance. Test shuffling, reversal, translation, rotation, repeated runs, different lane counts and alternate batch sizes.
- Initial internal target for round boundaries is 0.02 mm absolute error at normal drawing scale, with tighter tolerances for small radii. Track flattening, joins, grid rounding and fitting separately. Test near topology transitions with an explicit uncertainty band. Preserve the separate LightBurn comparison at 0.2 mm with 65 rings, relative area error below 0.2%, bidirectional p99 below 0.016 mm and maximum below 0.1 mm.

**Exit** — Tests detect deliberately removed loops, spurious bridges, wrong-side results and stale generations. Require a failing test for each confirmed defect before applying its fix.

## 3. Fix the first divergent stage

Treat the following as hypotheses. Run one change at a time against the diagnostic cases, then retain only changes supported by tests.

1. **Source topology.** In src/clipper.odin and src/drawing.odin replace the selection-wide bounding-box decision for internal pen loops with source subpath closure, actual connectivity, local containment and intersection evidence. Preserve explicit closed paths through import. For loose linework, split T-junctions and overlaps, weld only unambiguous endpoint pairs and choose branches deterministically. An unrelated open stroke must not reclassify a closed shape. Check saved project compatibility before adding metadata.
2. **Wide joins.** Compare generated ribbons with the oracle before clipping. Handle folded cubics, zero tangents, short edges, near reversals and offsets beyond a local radius of curvature. Preserve analytic circular arcs where safe. Bound round chord error in millimeters as radius increases. Avoid fabricated joins at artificial subdivision or partition seams.
3. **Clipping.** Compare ordinary batching, disabled batching and several batch sizes around the current 0.5 mm and 1,024-edge thresholds. Validate snapped intersection ordering, overlapping collinear spans and vertex balance. Replace the fixed refinement limit with affected-edge processing and a convergence check. Detect cycles and use a deterministic local higher-precision retry within checked integer bounds. An unresolved component must produce a diagnostic and leave the document unchanged.
4. **Ring extraction and fitting.** Carry integer vertex identities through ring assembly. Pair departures by angular order and material side. Validate complete edge consumption. Remove perimeter-only hole suppression where it loses valid features. Keep corners and pinch vertices fixed. If an arc or cubic changes containment, crosses a neighbor or exceeds the error budget, subdivide or keep the verified local polyline. Never discard the whole drawing for one failed fit.
5. **Result contract.** Distinguish success, legitimate empty inset, superseded request and invalid geometry. A failed or canceled solve cannot delete the source in Replace mode or publish a partial selection.

**Exit** — All oracle, golden, stability, profile and command checks pass with optimizations disabled. Save this implementation as the differential reference for faster paths.

## 4. Make dense interconnected work fast

Instrument an optimized build first. Time selection capture, nearest-point lookup, preparation, ribbon generation, candidate pairs, intersections, winding, ring assembly, fitting, publication, upload and commit. Count input, generated, split and surviving edges, active-set peaks, cancellations and allocations. Benchmark the real messy SVG at small, wide and merge radii plus deterministic 5k and 20k connected grids, high-valence junctions, tightly spaced curves and overlapping strokes. Report separated rectangles independently.

1. Cache immutable prepared geometry by document, revision, selected item identities, transforms and tolerance. Reuse exact bounds, spatial index, topology and flattened samples when their error bounds still hold. Compute pointer distance by nearest-first traversal. Cache fixed-radius results by resolved direction instead of raw mouse coordinates. Use explicit invalidation on edit, selection, undo and project changes.
2. For Round, prototype generating only exposed boundaries. Index source segments and curve spans. Reject an entire candidate span only when a conservative bound proves it is covered. Split partially covered spans at verified events. Avoid generating and intersecting buried cap and join edges throughout the drawing. Compare cost and output to the verified union path. Keep that path for ambiguous cases and other joins until equivalence is proven.
3. If winding or intersection work dominates, compare the current band scans with an ordered active-edge sweep using winding transitions and grouped coincident events. Batch by spatial locality and measured overlap. Preserve complete material semantics and one global quantization frame. Avoid unbounded candidate and scratch growth at large radii.
4. Parallelize within one connected component. Use lane ranges for flattening, candidate generation and validated ring fitting. For intersections assign each candidate pair one deterministic owner, prefix-sum disjoint outputs, then resolve topology globally. Balance by estimated work. Maintain identical results with one lane and many. Avoid seams, per-edge atomics and shared heap churn.
5. Keep only optimizations that improve measured end-to-end latency and match the reference across the full corpus. If a fast path falls back, count and time the fallback. Include peak memory and pathological workloads in every comparison.

## 5. Keep interaction current

Use one running request and one replaceable latest request. Version source and parameters separately. Check cancellation inside long candidate, split, winding and fit loops. Coalesce pointer updates without repeatedly starving the first usable preview. Publish a complete immutable result after checking its generation. Retain the last valid preview only for the same source. An old preview never satisfies a click for a newer radius.

Commit an already matching result directly. Otherwise prioritize the final request and apply it once after validation. Escape, project switch and revision change invalidate pending commits. Verify a single Undo restores the exact state, including selection, and Redo reproduces the result. Keep CPU work and uploads bounded on the UI thread and return to idle sleep.

## 6. Acceptance and rollout

Proposed targets on the same Windows machine, optimized build, measured without competing builds. Report cold and warm separately. Use at least 100 changing-radius samples per representative workload after warmup, including reversals and final clicks. Record p50, p95, p99 and worst case. Count dropped, canceled and stale frames separately. Repeated cache hits cannot stand in for changing distances.

| Measurement | Initial acceptance target |
| --- | --- |
| UI work per interactive frame | Below 4 ms, zero geometry waits on the UI thread |
| Pointer input to displayed current preview on messy SVG and 5k connected case | p95 within 16.7 ms, p99 within 33 ms |
| Cold first correct preview on those cases | p95 within 50 ms |
| Click to commit with matching preview | p95 within 4 ms |
| Click to correct commit with work outstanding | p95 within 33 ms |
| Sheet A optimized solver at 0.2 mm | Below 8 ms |
| Incorrect publications, incomplete contours, leaks and undo mismatches | Zero |

Measure 20k connected geometry as a separate scaling test and report the size where targets break. Verify actual presentation intervals separately against 6.94 ms. Do not infer 144 Hz from solver or offscreen GPU times. If targets are missed, report the dominant stage and continue there without loosening geometry tolerance.

Run the strict and release builds, optimized offset tests, 127/128/129-item interaction checks, then the repository performance script serially at 10k with recovery, 200k and 1M with Enforce144. Replay a scratch copy of lay-flattable-parts.plyp for engraving and use offset-objects.plyp for geometry. Capture a fresh offset interaction profile and inspect state, SVG, DXF and failure overlays. Keep all artifacts under build and preserve open user sessions.

Deliver in four reviewable changes covering reproduction and tests, geometry fixes, measured solver acceleration, then interactive scheduling and final verification. Each change carries its own reproducible commands, results and remaining failures.
