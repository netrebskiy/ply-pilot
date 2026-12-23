# Instructions Studio optimization for 1,000 steps and 2,000–5,000 parts

**Goal.** Press Shift+E and see the new step on the next presented frame, with no increase in ordinary capture time as the manual grows. Zoom from one step to all 1,000 and back at 144 Hz. Keep the active step editable while the board moves.

**Recommended design.** Use the history system’s shared, immutable step content to reuse rendered illustrations. During navigation, draw a textured rectangle for each visible illustration. Generate images when content changes or a sharper image is needed. Keep the existing 3D renderer for active editing, picking and generating images. Use one path at every document size.

## How this fits the history work

The [delta undo and versioning plan](delta-undo-and-versioning.md) and its [implementation handoff](delta-undo-and-versioning-handoff.md) cover a separate workstream. The measurements below describe the code before either plan is implemented.

| Owner | Responsibility | Evidence of completion |
| --- | --- | --- |
| History and commands | Own the committed model, Shift+E inheritance, efficient order and page insertion, exact stock assignment and rank changes, undo/redo, checkpoints and persistence. | Capture cost stays flat, edits restore exactly and old projects reopen. |
| Instructions optimization | Own the path from committed changes to visible pixels, including board indexes, preview images, Step 3D reuse, overlays, zoom and hit testing. | A matching capture reuses pixels. A local edit leaves unrelated views alone. Moving a warm board visits no bodies. |
| Integration | Agree on stable IDs, render dependencies, immutable read access and change reporting. Measure input through the first presented frame. | The same redraw rules work after edits, cancellation, undo, redo, branch changes and version checkout. |

A warm board has current images at the requested resolution already in GPU memory. A cold board still needs to generate them.

**Start now** with a real D3D11 board drawing 1,000 distinct prepared images, the navigation tests and true fit. Integrate live preview generation once commands expose stable content and change information. The renderer can ship independently of a new `.plyp` encoding. Keep GPU resources, pending work and thumbnail bytes out of undo and saved versions.

## Where the baseline spent time

The links below refer to the profiled checkout. As history changes land, follow the named procedures and repeat the measurements. A shared override owner or rope offset alone cannot identify an illustration. It may be reassigned, and two views that share overrides can have different effects and cameras.

- **Capture.** [Shift+E](../src/instructions.odin#L2397) captured the current camera and prepended step 1. [New Step](../src/instructions.odin#L1452) scanned all details and overrides, copied source overrides and ropes with knots, shifted the view array and, when usage was valid, visited every body. [Placement](../src/instruction_canvas.odin#L132) can scan pages, rewrite existing page numbers and ask for full sheet maps. [Post-edit work](../src/instructions.odin#L1233) follows callouts and invalidates the block and map indexes. The first redraw can pay for those rebuilds.
- **History.** [Command execution](../src/commands.odin#L262) pushes an undo snapshot. [History capture](../src/project.odin#L400) can rank sheets and repack unrelated Arrange state. [Metadata](../src/project.odin#L220) walks the selection and hidden masks. [Instruction capture](../src/instructions.odin#L1908) interns whole arrays. [Blocked overrides](../src/instructions.odin#L3346) reuse identical blocks but still visit them all. [String interning](../src/vector.odin#L116) resizes a contiguous byte array to the exact new length. Unique snapshots of growing arrays lead to quadratic accumulated payload, even with [128 undo entries](../src/main.odin#L579).
- **Zoom.** [64-view blocks](../src/instruction_canvas.odin#L851) help when most steps are offscreen. For each visible tile [view preparation](../src/view_3d.odin#L87) builds [all body poses](../src/instructions.odin#L1076), flags and [effects](../src/instruction_details.odin#L229). [GPU buffers are retained during some edits](../src/main.odin#L2214), with slots tied to visible order. Ordinary navigation also prepares the main view even with its panel hidden. [The frame reuse key](../src/render_d3d11.odin#L1702) includes tile rectangles. Pan or zoom changes it. Each [live tile](../src/render_d3d11.odin#L1910) then runs its own depth reset, mesh, optional ambient occlusion, overlays and edges. Scissoring saves pixels but [still submits the mesh](../src/render_d3d11.odin#L2854).
- **Scale limit.** A [96-byte pose](../src/instructions.odin#L90) plus a 4-byte flag costs 0.2–0.5 MB for one 2,000–5,000-part view. Across 1,000 visible tiles that becomes **200–500 MB** per frame for CPU arrays alone, before the main view and other allocations. At 144 Hz this would require writing 28.8–72 GB/s just to fill these arrays. This is a size calculation, independent of measured GPU traffic. Keeping every full scene resident would preserve the same multiplication. A thousand 64 × 64 RGBA8 images need **15.6 MiB** without mips or padding, even with 1,000 distinct views.

## Measured baseline

Optimized Odin probe on a Ryzen 7 6800H, working tree at `7100359` including local rendering edits. The timed run used `-o:speed`, one test thread and memory tracking off. It measured 1,000 consecutive headless `Cmd_Instr{action=.New_Step}` commands with undo and a canvas build after each, automatic maps enabled, no placed flats or custom details. Canvas build, scene preparation, GPU work and presentation are excluded from command time. Values below are medians and p95 in milliseconds for each 100-command band.

| Fixture | Steps 1–100 | Steps 901–1,000 | Inside `instr_capture`, last 100 |
| --- | ---: | ---: | ---: |
| 2,000 linked plates | 0.031 / 0.117 | 14.18 / 29.24 | 14.10 / 29.15 |
| 2,000 with reserved capacity | 0.028 / 0.034 | 0.084 / 0.103 | 0.019 / 0.024 |
| 5,000 linked plates | 0.065 / 0.079 | 14.34 / 30.89 | 14.21 / 30.76 |
| 5,000 with reserved capacity | 0.062 / 0.078 | 0.123 / 0.180 | 0.019 / 0.026 |

At 5,000 parts, the string pool grew from 630,506 bytes at step 100 to 62,193,506 at step 1,000. Reserving 96 MiB once in the probe isolated repeated allocation costs. **Do not ship that reservation.** The residual median still doubled and the payload was unchanged. The same slowdown appeared with only three bodies, where steps 901–1,000 took 14.45 ms median.

For navigation, a test-only 40 × 25 grid of loose steps with 35 px images ensured all 1,000 tiles fit. The probe panned at 1920 × 1080 for five warmups and 20 measured frames. The table shows median CPU milliseconds for canvas and scene preparation before submission.

| Linked plates | 1 visible | 32 visible | 256 visible | 1,000 visible | p95 at 1,000 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 2,000 | 0.176 | 2.36 | 21.68 | 87.58 | 92.22 |
| 5,000 | 0.475 | 5.78 | 53.70 | 222.18 | 236.51 |

The 5,000-part case already exceeds the 4 ms work target at 32 visible steps. The 1,000-step case visits five million body slots for the tiles alone. These are real command and scene-preparation paths with synthetic linked plates and identical step content. The target-size probe submitted only the one-tile case to D3D11. Its 19 GPU samples per fixture were inconsistent across sizes. Use a longer windowed run on representative models before deciding on mesh optimization.

- **GPU cross-check.** A separate hardware D3D11 run with a three-body cabinet in all 1,000 tiles took 10.74 ms median GPU time. Skipping 3D submission took 0.69 ms. That control establishes the cost of live tiles. It cannot predict thumbnail performance.
- **Fit fails independently.** With real default placement, 1,000 steps made 167 pages. Fit produced 638 drawable tiles. [Fit](../src/instructions.odin#L392) bottoms out at 0.04 px/mm and [wheel zoom](../src/vector_draw.odin#L23) at 0.035. The booklet strip spans about 75,432 mm. Fitting it at 1920 px gives roughly 2 px per square step. Lowering the clamp alone makes the steps hard to distinguish.
- [Earlier profiling](instructions-verification.md#L41) covered 200,000 stored frames with up to 32 visible and three bodies. Keep that test for culling. It answers a different question.

## Implementation sequence

### 1. Prove the warm board first

Measure the cost of displaying images before investing in how to generate them. Add an optimized, opt-in scenario beside [the current profiles](../src/tests_instruction_profile.odin). Use the production board path with 1,000 distinct prepared images, actual paper, clips, links, selection and overlays. Record a continuous wheel zoom and pan with Step 3D hidden, then visible and stationary. Repeat with 1,000 placements of one shared image to catch accidental per-view work.

- Decide whether an image is available **before** [building tiles](../src/instructions.odin#L955) or [preparing an inset](../src/instruction_art.odin#L500). Build a lightweight list of visible placements containing stable IDs, rectangles, clipping, order and image references. Resolve inset parents by ID. Retain [block culling](../src/instruction_canvas.odin#L851) for sparse views.
- Batch compatible rectangles in painter order with [D3D11 instancing](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/nf-d3d11-id3d11devicecontext-drawindexedinstanced). Use texture arrays grouped by resolution and allocate slices in small pages. [Feature level 11 allows 2,048 slices per array](https://learn.microsoft.com/en-us/windows/win32/direct3d11/overviews-direct3d-11-resources-limits). Keep overlapping steps, live views and inset frames in the correct order. At 48 bytes per placement a complete 1,000-item list is about 47 KiB. Reuse placement data when only the board transform changes.
- Split board movement from [whole-frame reuse](../src/render_d3d11.odin#L1752). Preserve [paper and grid](../src/render_d3d11.odin#L1894) when the live tile list is empty. Keep vector artwork and UI separate. Ensure newly published images change the composition even at a stationary zoom. Avoid binding a texture for reading while writing it.
- In [render preparation](../src/main.odin#L2191), skip hidden Step 3D work on board-only frames. Reuse the unchanged output of a visible Step 3D pane independently of board movement. Keep explicit [picking requests](../src/main.odin#L2541) and [publication](../src/instructions_pdf.odin#L270) on the full scene path.

**Exit test.** All 1,000 images appear correctly. A warm pan or zoom within a resident resolution tier triggers zero body visits, pose uploads, new image renders or mesh draws for the board. A stationary Step 3D pane adds no repeated mesh draw. Replace one image and verify only its pixels and bindings change. If frame time is still high, isolate paper draws, links, maps, text, clipping and the editor pane before optimizing meshes.

### 2. Connect edits and history to retained images

The renderer needs three things from the committed model. Use the history work’s existing representations where possible.

1. **Identity and placement.** Stable IDs locate views, page objects and insets. Their current order and screen positions can change independently of image content.
2. **Render inputs.** Read immutable handles for the model, occurrence state, relevant effects, ropes, materials and markings. Combine them with the effective camera, roll, aspect, crop, render settings and resolution tier. Use dependencies that affect the pixels. A global undo generation, a new version ID or a shifted array index would invalidate too much. Avoid hashing all poses to recognize a match.
3. **Changed records.** Use the same touched IDs and ranges on commit, undo and redo. Handle a checkout without an adjacent delta by resolving the visible IDs against the new root. Bind asynchronous results to the document, device and requested content. Reject a late result if its destination changed or its slot was recycled. Release any borrowed state when a job completes or is canceled.

| Interaction | Reuse | Work to schedule |
| --- | --- | --- |
| Shift+E with identical rendered content | Source image, even with a new view ID | Place the frame, update affected page, adjacent links, numbering and active outline. |
| Shift+E with a different camera or omitted effects | Any exact match for the new inputs | Present the frame immediately and prioritize its image. Never label an incorrect source image as current. |
| Pan, selection, reorder, page move or resize | Existing image when camera and aspect still match | Update placement, clipping, overlays and requested resolution. |
| Edit a part or rope in one step | Unaffected steps and shared copies | Refresh that step and dependent insets. Update affected maps and callouts for visibility changes. |
| Propagate, change shared artwork or replace a model | Images whose dependencies still match | Coalesce by distinct image key. Refresh all genuine dependents, visible first. |
| Undo, redo, restore or branch | Earlier matching images still resident | Refresh missing content and discard obsolete requests. A checkpoint alone creates no render work. |

**Capture test.** Start with A, prepend B, move a part in B, undo twice and redo twice. A remains unchanged. When A and B match they share an image. When they diverge B gets its own image. Exercise the same sequence at a page boundary and while saving. Measure the command, board update, first feedback and time to a correct illustration separately.

### 3. Generate and refine images under a frame budget

- Start with 32 and 64 px overview tiers, then 128, 256 and larger as needed. Choose by projected physical pixels. Use different upgrade and downgrade thresholds to avoid oscillation. Keep a current lower-resolution image visible until its sharper replacement is ready. [Chromium’s scale selection](https://chromium.googlesource.com/chromium/src/%2B/refs/heads/main/docs/how_cc_works.md) and [Cesium’s refinement fallback](https://cesium.com/learn/cesium-native/ref-doc/selection-algorithm-details.html) are useful references.
- Populate a small image as each step is authored. Prefer reusing a clean compatible render of the active step. Exclude editor highlights, selection and guides. For misses render offscreen with reusable targets and resolve directly into GPU storage. Keep transparent edges, holes, inset masks, stock and engraving parity correct. [Markings can finish asynchronously](../src/fold.odin#L712). Include their published revision and ensure a board-only request can prepare them even with no live tiles.
- Maintain one pending request per distinct image and tier. Prioritize the new or active view, then visible missing images, visible refinements and nearby views. On rapid zoom reversal, drop unnecessary refinements. Finish broad coverage before polishing a few tiles. On cold open use stable frames with step numbers while images arrive. At one unique image per frame, 1,000 misses would take nearly seven seconds at 144 Hz. Measure coverage at 50%, 95% and 100% and use that evidence to decide whether disposable previews on disk are worthwhile.
- Bound CPU preparation and GPU submission separately. Use immutable inputs for heavy preparation off the UI thread. Keep [D3D11 immediate-context ownership](https://learn.microsoft.com/en-us/windows/win32/direct3d11/overviews-direct3d-11-render-multi-thread-intro) with the renderer. Use delayed GPU timings and measured spare time to admit work. A single expensive miss may need cheaper passes or subdivision. Avoid readback waits. Request another frame only for useful work, pause hidden or occluded work and return to [idle sleep](../src/platform_windows.odin#L1150) when settled.
- Try a lazily allocated 64 MiB image budget. Retain a small tier for all 1,000 distinct images at the target size, then evict unused larger tiers first. Count actual array capacity, padding, scratch targets and the independent editor surface. Cap pending allocations and release worker references promptly so the cache cannot retain old history indefinitely. On [device recovery](../src/platform_windows.odin#L688), discard GPU handles and progressively refill visible images.

**Exit test.** A rapid zoom across tiers stays responsive. A canceled edit restores the committed pixels. A stale completion never replaces a newer image. After refinement, images match downsampled reference renders at the chosen quality and CPU activity returns to idle.

### 4. Make all steps visible and useful

**True fit comes first.** Calculate fit from the authored extents and available pane size. Use consistent Instructions limits for fit, wheel, [inverse mapping](../src/vector_draw.odin#L19), drag, snapping, artwork and picking. Keep millimeter transforms in f64 until rasterization. Preserve Arrange navigation. Verify that all 1,000 default steps fit, including the first and last, and wheel zoom stays anchored under the pointer.

**Proposed optional overview.** A 2 px step on the long strip is hard to recognize. Offer a reversible wrapped overview in reading order, keeping page contents together and loose frames accessible. A 40 × 25 contact sheet at 1080p allows about 43 px per step before gutters. Choose the grid from the actual pane and aspect ratios. Use one projected layout for drawing and hit testing. Zoom back to the same stable view ID and local pointer position before authoring. Preserve selection and keep activation separate. No saved page moves, print changes or undo entries result from navigation.

**Keep the first redraw local.** Use the affected IDs from step creation to update bounds, neighboring links, attached callouts and the few moved frames. Avoid rebuilding all [page maps](../src/instruction_usage.odin#L289) on the first paint. Use the command’s exact placement and stock results. Preserve [existing map geometry](../src/instruction_maps.odin#L375) and invalidate only changed sheets, taking shared scale and rank changes into account. At small projected sizes skip unreadable text and expensive [link clipping](../src/instruction_canvas.odin#L408) when the links themselves are omitted. Keep exact content for close-up editing and export.

### 5. Optimize individual 3D views only where measurements justify it

Keep active interaction live, including the corresponding board image during a drag. Keep preview pixels separate from committed images. Use the existing edit buffers for moving poses and rope updates. On commit, reuse a compatible clean result. On cancel, drop preview work. The full editor, picking and PDF/PNG outputs always use authoritative geometry.

Profile a single 5,000-part active viewport and one cold preview independently. If repeated geometry dominates, test shared component meshes with independent occurrence transforms, materials, visibility and picking IDs. If unique geometry dominates, test bounds culling and projected-error simplification. Add a spatial hierarchy only if the simpler changes miss the target. Check thin parts and small additions before reducing edges or ambient occlusion. Retain whole page layers only if profiling shows static overlays dominate.

## Verification and decisions

| Scenario | What to measure or verify |
| --- | --- |
| 1,000 consecutive Shift+E captures | Compare first and last 100, page boundaries, undo rollover and worst spikes. Target ordinary command p95 below 1 ms including history, flat with step count, and first feedback on the next presented frame. Record command and first redraw separately. |
| Pan and wheel zoom | Test 1, 32, 256 and 1,000 visible steps at 1080p and 4K, with Step 3D hidden and visible. Target under 4 ms of frame work. Verify actual 144 Hz cadence using [windowed profiling](../tests/performance.md), including missed 6.94 ms intervals. |
| Edit, cancel, propagate and restore | Track distinct images requested, reused, refreshed and dropped, unrelated body visits, allocations, mesh draws and bytes uploaded. Check unaffected pixels, shared copies, old versions, insets and correct active selection. |
| Cold open, cache pressure and device loss | Measure coverage, worst frame, peak CPU and GPU memory, recovery and settled idle CPU. Test rapid direction changes and recycling a slot with a pending result. |
| Correctness | Check reverse placement, zoom anchors, all 1,000 IDs, overlapping layers, map ranks, engraving holes, ropes, callouts, exact picking and unchanged exports before and after undo and save/reopen. |

Use a small control and 2,000- and 5,000-part fixtures with both repeated and distinct geometry. Include 1,000 different cameras and visibility sets as well as clones. Repeat with placed sheets, dense overrides, ropes and an in-flight save. Report median, p95, p99 and worst CPU, GPU and presented intervals in optimized builds. Separate warm navigation, ongoing refinement and cold open. Keep timing out of correctness assertions. Extend [reverse capture](../src/tests_integration.odin#L4885), [layout reuse](../src/tests_integration.odin#L4606) and map tests, then run `build.bat` from the repository root.

**First decision point.** Prove the warm board with distinct images and demonstrate that a single edit changes one illustration plus genuine dependents. That establishes the cost of navigation and the integration contract with history. Use the remaining frame budget to choose preview throughput and quality.
