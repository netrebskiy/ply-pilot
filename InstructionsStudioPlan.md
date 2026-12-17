# Instructions Studio implementation plan

[Product specification](InstructionsStudioSpec.md) · [Authoritative shortcut table](InstructionsStudioSpec.md#4-left-hand-shortcut-map)

Nine phases, numbered 0–8. Build a usable editing loop by phase 3. The first milestone is selecting noncontiguous views, adjusting their cameras directly and hiding an installed component in those views, then undoing, saving and reopening the result. The remaining features reuse those commands and their targeting rules.

## Step creation and review

1. Use one publication frame from the first draft onward. Give Remaining its own camera, pose and appearance overrides. Capture the camera once per peel and keep the next draft at the same framing.
2. Identify the target in the Step 3D tab and Inspector. Highlight saved tiles only while editing them. Use V T to move between the draft and the active saved view. Keep navigation undoable as one gesture for the selected group.
3. Verify with `integration_remaining_camera`. Compare draft and review renders, test two successive peels with different framing, restore an unfinished project, undo a group gesture and check all three cameras after finalization. Run `integration_instructions_peel` for physical Shift+E input.

## Current implementation

- Run `integration_three_finger_pan` for contact tracking, hybrid packets, palm rejection and lift transitions. On the SYNA0001 test machine add `-define:TEST_SYNAPTICS_PAD=true` to decode synthetic reports against its descriptor. Check physical three-finger motion and lift in each viewport with the Windows swipe assignment disabled.
- Run `integration_trackpad` for DPI, diagonal motion, modifier routing, pinch isolation and world-Z orbit. Add `-define:TEST_TRACKPAD_WINDOW=true` to exercise Direct Manipulation initialization in a hidden Windows test window. On hardware, check both 3D viewports, pinch, inertia, modifier changes, one-step undo in Step 3D, mouse wheel zoom and unchanged Canvas scrolling.
- Run `integration_instructions_peel` for physical Shift+E events, typed normal offsets, rigid and individual movement, opposing joint directions, internal contact exclusion, Quick Peel cancellation, isolation, inversion, undo and touchpad routing. Step 3D can preview extraction using F or cycle directions using G then F. Shift+E commits the draft and advances Remaining. Inspect candidate directions manually when joints disagree. Quick Peel estimates clearance without collision testing.
- The headless commands include `instr Visible`, `instr Invert`, `instr Deselect`, `instr Isolate`, `instr Restore_Inspection`, `instr Same_Component`, `instr Same_Thickness`, `instr Same_Sheet`, `instr Detect_Joints`, `instr Joint_Offset 25 0`, `instr Normal 30 individual`, `instr Reverse_Normal 30`, `instr Quick_Peel` and `instr Peel`. The joint index starts at zero. Sheet selection uses unambiguous source body bindings and skips detached, overhanging or conflicting copies. Full physical allocation remains open.

- The Instructions Inspector shows selection scope and editable appearance properties. The filtered command palette owns actions. Run `integration_instructions_appearance` for material, color, reset, undo, preview isolation, keyboard input and publication checks.
- The camera supports orientation, framing and full-camera matching, five view presets, roll reset and per-view fitting. Step 3D uses the illustration aspect for rendering and picking.
- Run `integration_instructions_sequence` for splitting, merging, moving a step, removing a sibling and shared numbering. Sequence order follows groups of illustrations. Stable IDs carry appearance and placement through reordering. The current commands act on the active step immediately and support undo. Dependency previews and multi-step structural operations remain open.

- The two workspaces, reverse peel, additional views, multi-view camera and visibility commands, free placement, notes, arrows, optional pages, 2×2 pagination and PDF export are wired into the native app. Run `integration_instructions_controls` and `integration_instructions_bulk` for the current replay coverage.
- Canvas supports independent object positions, pan, pointer-centered zoom, group view dragging, page movement with attached content, undo and project reload. Pages are print regions. Off-page content remains in the project and stays out of PDF output.
- Phase 6 supports booklet, A4 and Letter pages, independent paper changes and page-specific 1, 2, 4 or 6 view reflow. A layout lock protects the template and paper settings. Free manipulation stays available. Automatic placement skips occupied cells and rejects overflow before moving anything. Select a note and use Edit note to correct it in place.
- Phase 8 supports all, selected and ranged PDF pages and single-page PNG output at 150, 300 or 600 DPI. Both writers use the same page coordinates, cubic glyph outlines, artwork and 4× MSAA illustration tiles. The maximum render tile is 1536 × 1536. PNG also needs a full-page CPU bitmap. The worker checks for cancellation between tiles and before atomic replacement. The UI accepts instruction edits during publication while model replacement stays blocked.
- Run `integration_instructions_pages` for page formats, reflow, undo, layout locks, occupied cells, mixed paper sizes, selection, ordering, duplicate IDs, PNG dimensions and cancellation at the write boundary. The V4 object records retain page settings and migrate V1–V3 documents.
- Remaining work includes robust model reconciliation, subassemblies and repeat groups, multi-stage motion, precise camera fields, budgeted thumbnail caching, physical sheet allocation and strips, automatic overlays, linked artwork, detailed preflight navigation, live worker stress tests and release performance measurements. The phases below describe the target scope.

### Page and publication replay

Use `instr Page_Format 1 A4_Portrait`, `instr Reflow 1 Pair`, `instr Layout_Lock 1 on` and `instr Edit_Note 3 Revised`. Pages are numbered from one. Note indices refer to the zero-based Canvas object array. Grid names are `Hero`, `Pair`, `Four` and `Six`. Paper names are `Booklet`, `A4_Landscape`, `A4_Portrait`, `Letter_Landscape` and `Letter_Portrait`.

Use `instr Preflight`, `instr_pdf booklet.pdf 300 1,3-5 strict` or `instr_png cover.png 150 1`. Omit the PDF selector or use `all` to publish the full document. Missing and duplicate model bindings block publishing. The optional `strict` flag also rejects unfinished drafts, unassigned parts, loose illustrations and clipped views anywhere in the document. Supply and topology checks depend on phases 5–7.

## Delivery rules

- Keep one flat Odin application package. Add `src/instructions.odin` for this domain and `src/instructions_pdf.odin` when export begins. Modify existing command, panel, input, renderer, worker, project and versioning files in their own domains. Keep embedded HLSL in `src/shaders.odin`. No new dependencies, external modeling kernel or new Fusion API assumptions.
- In every phase, read the target files, define the command and deterministic evaluation first, add unit tests and headless parsing, assertions and replay, then wire UI and shortcuts. Every edit and export runs without a window. Inspect state and output artifacts, including negative cases. Keep each phase buildable.
- Use durable document-local u32 IDs, contiguous records and first/count spans in a dedicated arena. Store strings through the project's string storage. Scratch comes from frame, command or per-lane allocators. Never retain queued slices into frame scratch. Keep serialized formats pointer-free, explicitly padded, versioned and bounds checked.
- Use the existing worker pool and immutable snapshots. Compute expensive matching, projection, layout, compression and disk work off the UI thread. Partition lane output, prefix-sum allocation sizes, batch progress and publish only results for the requested generation. Retire jobs and buffers safely across undo, project close and model replacement.
- For each named replay below add an Odin `@(test)` in `src/tests_integration.odin`. Run `.\build.bat` from the root after each phase and `.\build.bat fusion` for add-in changes. Never update a golden solely to hide a mismatch.

## Phase 0 — Studio boundary and input routing

**Deliverable.** Switch studios, restore separate layouts and navigate a placeholder Instructions workspace using the left hand.

1. In `src/ui.odin` append Step 3D and Instructions Canvas as view kinds 10 and 11. Preserve BOM at 9 and the old overlay migration at 8. Create the 48/37/15 layout. In `src/main.odin` and `src/panels.odin` give each studio its own panel tree and focus. Route existing panel operations, reset, docking and palette targets through the active tree. Avoid copying panel trees per frame. Keep the shared snapshot, Arrange and version state intact.
2. Add `Cmd_Switch_Studio`, palette actions and the compact top-bar switcher. On switch cancel uncommitted previews, clear capture and pending chords, preserve committed edits and restore each selection. Persist the active studio and both layouts using the extension envelope described in phase 2. Initialize defaults when absent.
3. Implement the specification's physical keyboard table in `src/platform_windows.odin` and `src/interaction.odin`. Carry scan position, extended bit, modifiers and repeat state alongside existing virtual keys. Derive held keys from the same physical state as presses and releases. Keep character input on the normal text path. Clear state on focus loss. Keep operating-system handling intact.
4. Route the active field or preview first, then pending prefixes, focused pane commands, studio commands and an allowlist of shared actions. Consume handled events once. Prevent fallthrough to Arrange's existing send-flat, vector transform, spacing, pattern, visibility, duplicate and file shortcuts. Keep Arrange behavior outside Instructions, adding studio switching there. Shared palette entries and tooltips in Instructions must not display legacy right-hand bindings.
5. Use the same compact binding records for routing and hints. Identify context, optional prefix, physical position, modifiers and action. Reserve later bindings as inactive until their commands ship. A pending prefix provides choices, has no deadline and consumes invalid completions. The hierarchy key enters its picker on unused release. Suppress release after wheel or radius use. Confirm numeric entry into its parent preview without also committing the preview.
6. Provide list-first command browsing, focus traversal, split placement choices, mixed-state controls and keyboard confirmation. Reach project open/new, differences, font sizing, publishing and every unbound command by list navigation. Test the most deeply nested case, numeric entry inside a transform, including cancellation at both levels.

**Gate — `instructions_controls`.** Switch, dock, reset and reload both layouts. Exercise the input router with synthetic physical events for every available binding. Reject every off-map position, duplicate in an overlapping context, ambiguous prefix and hidden legacy fallback. Check a second language layout, edited text, repeat suppression, incomplete chords, key release after studio switch and focus loss. Verify tab and pane navigation, search and palette activation without the right hand. Maintain the same gate as later phases add actions.

## Phase 1 — Rendering, transforms and picking

**Deliverable.** Render a supplied test pose with a plywood plate, hardware, hidden and ghosted geometry, and consistent picks. Leave ordinary Arrange rendering unchanged.

- Extend `src/render_d3d11.odin` and the embedded mesh, edge and pick shaders. Use one GPU transform layout of **48 bytes per body** consisting of a rotation quaternion, translation plus packed flags and pivot plus reserved word. Assert stride and field offsets on the CPU and in shader tests. Use a 32-byte plate frame and a u32 highlight index per face. Check stage-specific bindings. The scene's body flags already occupy t3. Reserve available scene slots t4–t6 after checking compiled shaders.
- Resolve a body for every edge, face and pick primitive. Existing edge vertices carry face and edge IDs. Supply a validated face-to-body lookup or explicit display body ID for geometry lacking a usable face. Transform positions about the pivot and rotate normals consistently. Apply identical eligibility and visibility masks to mesh, line, highlight and pick passes. Test box selection against exploded bounds.
- Upload geometry and verified plate frames once per snapshot generation. Derive the skin origin and orientation in the correct body frame from the front/back faces and occurrence transform. Check thickness and normal validity. Evaluate grain and the 28/44/28 ply bands in undeformed space. Add hardware fallback, engraving and score ink, and a white illustration style. Include depth bias for legible analytic edges.
- Upload dynamic transforms and masks when their contents change. Bind the correct per-view resources for every viewport, thumbnail and offscreen pass. Separate active and cached view state. Regenerate offline shaders through the existing build step.

**Gate — `instructions_render`.** Compare near and far picks after translation and pivot rotation. Check hidden bodies, ghost outlines, edge registration, two repeated copies, plate sides, slot walls, hardware and a rolled view. Inspect PNGs and baseline Arrange regressions. No geometry rebuild on motion.

## Phase 2 — Durable document, editing transactions and recovery

**Deliverable.** Headless creation, targeted edits, undo, save, version restore and reload before authoring UI depends on them.

### Records and ownership

| Record | Required contents |
| --- | --- |
| Occurrence | Stable ID, definition, scoped path evidence, body bindings, home frame/bounds, resolution and supply status |
| Sequence and step | Ordered step IDs, explicit foundation, parent sequence, participant span, default path spans, draft and unassigned state |
| Motion | Occurrence or rigid unit ID, f64 local pivot, translation in mm, normalized rotation and ordered rigid waypoints |
| Illustration | Stable ID, step ID, pose choice, complete independent camera, overlay policy and override spans |
| Override | Sparse key of illustration ID and occurrence ID, presence bits and visibility, pose or local style payload |
| Repeat | Recipe sequence ID, explicit instance IDs and one-to-one member maps |
| Page | ID, order, physical dimensions, template, locks, cell placement IDs, strip settings and annotation spans |
| Session | Active illustration, range anchor, selected view/occurrence/page sets, temporary isolation, focus and gesture state |

Separate session-only values from authored state. Resolve transient snapshot indices after loading. No array index, display number, hash alone or computed sheet label is durable identity. Use body bindings from actual node relationships. Never count score helpers as extra parts. Reserve extension records for later phases without inventing unused runtime hierarchies.

### Commands and history

- Add tagged `Cmd_Instr_*` cases for document initialization, view/part selection, step operations, camera, pose, visibility and view creation. Use the same command for one or many targets. Headless commands accept explicit stable IDs and numeric values, independent of focus or viewport size. Dump resolved ID sets, cameras, poses, overrides, counts and warnings.
- At begin, freeze the document revision, active view, sorted unique targets and baseline values. Separate transient previews from persistent edits. At commit validate targets, apply one change and create one undo entry with before/after data. Retain command payloads until consumed. Roll back on cancellation, stale revision or failure. An empty delta is a no-op. Wheel bursts close on idle, target change, save or a new command.
- Reuse the project's undo and checkpoint machinery in `src/commands.odin` and `src/project.odin`. Include instruction changes in dirty state, undo truncation, redo and version restoration without copying CAD meshes per gesture. Existing Arrange navigation commands mutate the shared camera and bypass edit handling. Use separate document camera commands. Never mutate Arrange visibility or selection when editing a view.
- Evaluate earlier/current/later participants and provisional Remaining first, then saved overrides, then viewport-only inspection. Expose a pure publication evaluation shared by Canvas, PNG and PDF. Validate ownership, eligibility, finite camera values, unique keys, references, ordered spans, repeat acyclicity and placement uniqueness after each command.

### Binary format

- Preserve the existing 112-byte PLYP v2 header, legacy Arrange layout location and existing version records. Reserve flag bit 3 for Instructions after checking it remains free. Append the extension at the first 8-byte boundary after the blobs and optional legacy layout. Include magic, section version, byte size and validated offset/count spans. Store the second layout, current document and instruction checkpoint references keyed by project version ID. Share immutable unchanged records across checkpoints.
- Serialize a normalized orientation quaternion, target and orthographic scale. Reconstruct and validate the basis on load. The existing 28-byte `Packed_Orbit_Camera` loses free-orbit roll and must remain unchanged for legacy data. Avoid a second independent crop camera.
- Read legacy v1/v2 files with no extension. Retain existing header offsets and blob boundaries. Reject invalid sizes, overflow, duplicate keys, invalid references, nonfinite poses and unsupported required section versions before replacing live state. Document that older applications can drop unknown content when resaving. Do not promise round-trip compatibility through legacy writers.
- Preserve the document during model changes even before automatic reconciliation ships. If a binding cannot be verified, retain the authored data as unresolved and disable unsafe mutations.

**Gate — `instructions_document`.** Round-trip a rolled camera, a saved draft, two illustrations of one step, a hidden earlier occurrence and a version checkpoint. Restore undo/redo across save and branching. Reject malformed fixtures without altering the open project. Load legacy projects and verify unchanged Arrange behavior.

## Phase 3 — Direct multi-view editing

**Deliverable.** The author can select tiles, orbit, pan, zoom and hide or show components across the selection without entering a bulk mode. Use headless or sample steps until the complete peeling workflow is available.

1. Build a continuous Canvas with independent world positions for all objects. Support cursor-centered zoom, pan, box selection, group dragging and cancellation. Keep occurrence picking independent of view selection. Capture drags across pane boundaries.
2. Use the existing orthographic math in `src/base.odin`. Compute one local relative rotation from the active gesture and compose it with each starting orientation. Preserve rolled bases. Apply presets and Match Orientation absolutely. For normalized drag `u = dx / active_image_width` and `v = dy / active_image_height` with positive screen Y downward, update each target as `target0 - right * (u * width_mm) + up * (v * height_mm)`. Obtain each height from its starting orthographic span and width from its own aspect. Clamp zoom independently. Match Framing and Match Camera require compatible target frames.
3. Resolve selected views crossed with selected occurrences into eligible pairs once per gesture. Store explicit Show, Hide, Ghost or Reset overrides independently of participant records. Keep inspection masks separate. Restrict pose deltas to eligible moving participants and deduplicate shared operations. Include keyboard camera adjustment and exact numeric entry. Direct manipulation, Inspector and replay use identical semantics.
4. Add the budgeted Canvas tile cache. Start with 64 RGBA8 slices at 512² (64 MiB before render targets). Key by snapshot, resolved pose and masks, camera, aspect, style, relevant overlay revision and output resolution. Share unchanged entries. The UI shader already binds quads, font, strokes and projected data at t0–t3. Use a verified free UI slot such as t4 for tiles. Preserve the 64-byte quad and one UI pass.
5. Render the active preview first. Prioritize visible selected tiles, then other visible tiles. Limit background refresh to the remaining frame budget and at most four full tiles per frame. Pin displayed entries during submission. If demand exceeds capacity, use lower-resolution packed previews or stable placeholders with freshness markers. Never evict and redraw the same visible set forever. Suppress stale worker completions and sleep when settled.

**Gate — `instructions_bulk`.** Complete tests B1–B12 below. Run an interactive 100-view pass including more than 64 visible tiles, a 200-event drag, mixed scales, differing aspects, noncontiguous targets and lost capture. Record latency, cache misses, peak memory and time to settle. Later phases extend this gate to page and export behavior.

## Phase 4 — Reverse peeling, extra views and sub-assemblies

**Deliverable.** Construct the forward sequence from a complete assembly, edit it and create repeated sub-builds without duplicating physical demand.

- Implement draft assignment, confirmed motion, commit, navigation, Finalize Base and Unassigned handling. Keep provisional foundation context until finalization. Support inserting, splitting, merging, moving, deleting, resetting, duplicating a view and changing the pose shown. Follow the spec's outcome table. Preview dependent views and preserve attachments by stable IDs.
- Add axis, plane and verified local locks, pivot selection, numeric entry, snapping, full rigid waypoints and group operations. Resolve the normal cycle and Quick Peel using valid, sufficiently scoped `Joint_Results` for the active snapshot. Distinguish a moving tab from a moving receiver, exclude internal contacts and reject incompatible rigid-group axes. Show choices and allow manual fallback.
- Group into child sequences with breadcrumbs, parent installs and explicit member maps. Match candidate repeats in local space with tolerance-checked poses. Preview linking, Make Unique and shared edits. Count leaf introduction once and keep installation of a completed group separate. Support a repeated group inside a parent with independent additional views.

**Gate — `instructions_sequence`.** Test reversed peel order, canceled assignment, finalization with and without a base, deletion, reorder, split/merge, orphan handling, pivot rotation, slide-then-drop and installed detail shots. Test opposite moving sides of one joint, disagreement, stale or missing joints and a rigid group. Verify four repeated builds with four independent parent placements and no duplicate demand.

## Phase 5 — Publication overlays

**Deliverable.** A new illustration receives editable joint highlights, arrows, labels and symbols automatically.

- Introduce a stable per-occurrence allocation interface backed by the actual Arrange flat item, part group, sheet host and computed ID. Reserve physical copies in forward order now, before page placement. Record unknown, unavailable and supplied hardware cases explicitly. Never reduce a component token to a single label.
- Build mating highlights from eligible pairs and topology references. Map slot loops and contact patches to renderable areas without painting the whole host plate. Support manual add, mute and color groups. Cluster compatible insertions, project arrows in the insertion direction and place deduplicated labels. Use deterministic ordering, stable tie breaks, normalized overrides and a warning on unresolved collisions.
- Determine horizontal and vertical transitions from resolved bases in a common sequence frame. Handle wraparound, poles, roll and sequence boundaries. Update both neighbors, visible symbol inventory and first-use captions after edits. Keep document, view and element precedence explicit.
- Compute expensive placement off-thread. Cache view-local output against the actual frame, style, poses and visibility. Prepare a common page-space list of strokes, fills, text outlines and image rectangles for the screen and publication backends. Exclude selection and temporary inspection from publication.

**Gate — `instructions_overlays`.** Inspect paired color groups, hidden anchors, a rotated plate, clustered and opposing arrows, repeated IDs, manually moved labels, a near-vertical camera, pure roll, wraparound and the exact 35° boundary. Move a flat item between sheets and verify label updates without resetting overrides.

## Phase 6 — Pages and sheet strips

**Deliverable.** Compose a booklet, including automatic pagination, manual correction and selected-page reflow.

- Store movable page regions and independent object coordinates in millimeters. Attach or detach on center-point drop. Move attached content with a page. Test negative coordinates, overlap, group movement, undo, reload and publication clipping. Keep templates opt-in and preserve manually positioned objects during pagination.
- Resolve the full-document allocation from phase 5 before page filtering. Retain compatible manual copy bindings, sort remaining supply deterministically and reserve staged primary demand. Derive per-page sets by physical item ID. Track invalidation from the first changed demand or supply and include affected later pages. Check consumption against valid physical supply.
- Lay out each shared strip from the upper left, down columns. Reserve room before fitting cells. Support per-sheet crop, full-sheet restore, badges and overflow review. Reuse projected contours including holes. Use the same page geometry for Canvas and export.
- Reuse suitable geometry routines in `src/drawing.odin` for page-local tips, routing curves, dimensions and insets. Store annotations in the Instructions document. Keep Arrange artwork untouched. Revalidate linked crops and anchors after template edits.

**Gate — `instructions_pages`.** Exercise every template, insertion into occupied cells, locked pages, split repeats, reservations, overflow, unplaced demand and page-only reflow. Include three pins, four of eight identical copies, multi-sheet supply, off-sheet items, hardware, duplicate views and a parent assembly drop. Check badge, crop, count and row/column order against the reference booklet.

## Phase 7 — Re-import and version reconciliation

**Deliverable.** Preserve instruction intent through model refresh, replacements and version restore.

- Integrate with the actual load, publish, diff and rejection paths in `src/main.odin`, `src/project.odin`, `src/diff.odin` and `src/versioning.odin`. Capture old and new generations, compute expensive matches on workers, then publish only a complete result for the current pair. Validate a restored checkpoint against its own snapshot before applying any newer reconciliation.
- Build scoped candidates using persistent evidence where verified, full paths, definition, body membership, home centroids, axes and bounds. Partition by compatible definitions. Require one-to-one mappings, a maximum accepted cost and separation from the next candidate. Calibrate tolerances with fixtures and record the reason for each match. Allow unmatched rows. Treat path collisions, reused names and symmetric ties as review cases.
- Remap overrides, repeat members, placements and feature anchors by stable occurrence identity. Recheck topology and supply separately. Keep uncertain references unresolved. Implement relink, prune and accept commands, each with previews and undo. Invalidate affected joints, copies, views, captions and tiles. New occurrences always enter Unassigned.
- Keep BRP0 v2 as the baseline. Any optional durable-token extension requires verified Autodesk C++ definitions, a separately versioned reader and writer, compatible old fixtures, native tests and the full Fusion build. Do not rely on a new exporter to ship this phase.

**Gate — `instructions_reconcile`.** Test renaming, reordered nodes, identical copies exchanging positions, coincident candidates, component edits, missing bodies, additions, partial branch replacement, reject, manual relink, undo, redo and reopening old versions. Ensure no identity transfer from a hash collision or ambiguous geometry.

## Phase 8 — PDF, PNG and release verification

**Deliverable.** Export print-quality pages from an immutable publication revision while editing remains responsive.

- Add `Cmd_Instr_Export_PDF` with output path, DPI, all/range/explicit-page-ID selection and warning policy. Add `Cmd_Instr_Render_Page_PNG` and preflight. Deduplicate IDs, validate page membership and preserve document order. Compute full-document allocations, numbering, first-use symbols and transitions before filtering. Report blocking issues and actionable warnings.
- Implement the native PDF 1.4 writer using Odin core compression after verifying available APIs. Emit catalog, pages, media boxes in points at 72/25.4 per mm, resources, image objects, content streams, cross references and trailer. Keep sheet paths, artwork, arrow gradients, glyph outlines and symbols vector-based. Use shared font outlines and fill rules. Convert arcs to cubic segments with a documented and tested maximum page-space deviation of 0.01 mm. Do not change analytic manufacturing exports.
- Render 4× MSAA step cells at 150/300/600 DPI with publication clipping. Use a dedicated worker-owned offscreen D3D11 device and context or budgeted UI submission with asynchronous readback. Never concurrently use the UI immediate context from a worker. Bound staging memory, tile oversized cells and use the SPMD pool for encoding and writing. Do not wait for GPU readback on the UI thread.
- Pin the input revision through job completion. Report progress through existing wakeups, cancel cleanly and atomically replace the destination only after success. Headless mode waits for deterministic completion without a Win32 window. Reject stale cached content. Use the same composition for PNG and PDF.

**Gate — `instructions_publish`.** Validate page counts, sizes, offsets, streams, glyphs, image dimensions and vector paths. Compare rasterized PDF pages through Windows.Data.Pdf with page PNGs at matched dimensions and documented tolerances. Test all pages, a range and a noncontiguous selection, cancellation, write failure, edits during export, memory pressure and a 600 DPI hero. Inspect reference-style pages with tiny text, ply edges, sheet contours, repeated caps, wire routing and a final hero.

## Acceptance matrix

Run B1–B12 from phase 3 using available fixtures. Extend checks as dependent features arrive. All document mutations must pass the invariant verifier after every command. Compare authored records before and after, separately from derived caches and transitions.

| ID | Scenario | Required result |
| --- | --- | --- |
| B1 | Orbit views 3, 5 and 9 | Only those three orientations change. No cascade into gaps or subsequent steps. |
| B2 | Pan differently rotated, zoomed and shaped views by 10% | Equal normalized displacement in each view's own image frame. |
| B3 | Match Orientation, then Match Camera | The former preserves targets and scale. The latter copies the full camera. |
| B4 | Hide a wall installed in step 2 in views 6–10 | Five sparse overrides. Other views and every assembly assignment are unchanged. |
| B5 | Pick the hidden wall in Outliner and show it | Original view selection persists. Applying Show twice is a no-op. |
| B6 | Mix eligible, future, missing and ghosted copies | Correct applicable counts, no premature introduction and unchanged physical consumption. |
| B7 | Cancel a drag or lose capture | All provisional changes disappear and history is unchanged. |
| B8 | Commit a 200-event gesture | One undo and one redo restore exact before and after values across all targets. |
| B9 | Save, reopen and restore a version with roll | Equivalent normalized orientation, target, scale, masks and placements. |
| B10 | Edit 100 visible views | Active manipulation stays responsive. Dirty work converges without endless eviction. |
| B11 | Reorder and duplicate a view | IDs and local settings survive. A second view consumes zero additional copies. |
| B12 | Compare publication preview and outputs | Temporary isolation is absent. Camera, clipping, hidden parts, colors and labels agree across settled Canvas, PNG and PDF. |

**Release measurements.** Record build configuration, GPU, CPU, display scale, model size and view count. Report cold start, median and p95 active frame time, worst UI stall, peak CPU/VRAM, time to settle and idle CPU. Target under 4 ms per active frame, under 2 ms for steady Canvas navigation and sleeping idle behavior. Record any misses. Test resizing, startup without a model, model replacement during preview and project close with a job in flight. Require strict vet and style checks, tracking allocator cleanliness, deterministic state dumps and inspected publication artifacts.
