# Instructions Studio repair plan

Scope covers the working tree based on `369ded8`. The [authoring plan](instructions-authoring.md) defines the workflow. The [controls guide](instruction-controls.md) describes the current interface. This document prioritizes repairs and defines how to verify them.

See [implementation results and verification](instructions-verification.md) for the current status, measurements and visual evidence.

## Review verdict before repair

**The merge is partial.** The best measure of simplification is how many places must change to fix one interaction. Today a fix to rotation math can benefit both canvases. A fix to canceling a snap or confirming a typed move can still require two edits.

| Finding | Evidence and decision |
| --- | --- |
| Shared work worth keeping | Both studios use canvas navigation, pointer dispatch and gesture calculations. Both 3D views use camera navigation, GPU box selection and the base plywood shader. Instructions dropped live sibling groups and previews a frame move with a placement delta. Keep these gains. |
| Remaining duplication | Compare `app_begin_vector_transform` through `app_cancel_vector_transform` in `src/interaction.odin` with the canvas branches of `instr_edit_begin`, `instr_edit_key`, `instr_edit_input` and `instr_apply` in `src/instructions.odin`. They separately own gesture state, modifier handling, snap stages, confirmation and cancellation. `src/canvas.odin` still reaches directly into both editors. |
| Additional problem found during review | A Step 3D part transform copies all overrides at begin, restores them during motion and writes preview values into the live override array. `instr_capture` needs special handling to save the original values. The earlier canvas move improvement does not cover this path. |
| Confirmed output failures | In the saved reverse manual PDF, the glyph outlines of A1 and B1 intersect blue cut strokes. A2 is clear. The first two frame image streams are byte-identical. The canvas link crosses the sheet strip. The faded arrow has visible seams. The extra checkmark comes from an explicit command in the example alongside the verification inset's built-in mark. |
| Incomplete evidence | The contact test measures rendered pixels on a synthetic quad. The other test detects joints and checks patch records separately. Neither proves correct contact rendering from a real pair of meshed parts. The performance probes time input and first-use lookup only. |
| Reproducibility | The previous build log records 171 passing tests with a temporarily restored project. Two tests still need the deleted file. A clean checkout cannot reproduce that result. |

Line counts depend on the counting method. Counting physical lines with blank lines across top-level `src/*.odin`, including new files, gives +2,559 lines relative to HEAD, or +1,990 excluding `tests*.odin`. Feature additions and removed duplication are mixed together. Evaluate each refactor by the paths it retires, the state it removes and the measurable work avoided.

## 0. Make the baseline reproducible

- Inspect the two uses of `tests/golden/offset-objects.plyp` in `src/drawing.odin` and `src/tests_integration.odin`. Preserve their original geometric coverage. Prefer a deterministic fixture made with existing commands if it can reproduce the original failure. Otherwise restore the exact tracked fixture from the parent of `369ded8` as an explicit test change. Keep unrelated deletions untouched.
- Before overwriting outputs, preserve representative old and current projects, script inputs, screenshots, PNGs and PDFs in separate baseline directories. Include a legacy manual with suffix labels and manual marks. Record the source revision, working diff, build mode, viewport, DPI and commands in a small manifest. Keep fixtures and generation commands in the repository. Generated results can stay in the build directory.
- Capture baseline timings for the interactions in section 7 and the reference images in section 8 before changing their implementations. Record the existing failures as regression cases. Run `build.bat` from a checkout with no private fixture cache. No skipped tests or temporary copies.

## 1. Fix the two published artwork defects first

### Sheet labels

In `src/instruction_art.odin`, replace the three-scanline center heuristic with a fit check for **the complete printed label**. Obtain bounds from the same glyph metrics, baseline and size used by `instr_print_art`. Expand them by the stroke half-width and a small documented print clearance. Use the current contour spans to propose candidates. Reject candidates crossing a contour, containing a hole, falling outside the part or overlapping another label. Reuse existing geometry tests and account for rotated parts. Choose the clearest valid position deterministically.

If the ID cannot fit, place it beside the miniature with a short leader in the reserved strip. If the strip is full, report the sheet, step and ID in preflight. Keep identifiers legible and authored frames stationary. Reserve room for the sheet letter too. Share page-space placements across canvas, PNG and PDF and check the canvas text footprint at supported zooms.

**Pass when** A1 and B1 clear the rims while A2 remains legible. Test thin pieces, a central hole, concave boundaries, rotated stock and a long ID. Replace the fixed distance assertion in `integration_reverse_manual` with glyph-to-contour clearance and rendered checks at 150 and 300 DPI. Verify the fallback and failure cases.

### Faded arrows

`instr_arrow_strokes` produces 48 translucent segments. The canvas and print paths each extend them past their ends. Shared pixels receive opacity twice. Give the procedural arrow a single continuous shaft with shared cross-sections and a joined head. Compute fade along traveled distance. Use the existing spine, width and handles. Limit this change to arrows so sheet contours retain their current stroke treatment.

Use one shape calculation for all outputs. Cover each interior pixel once, and test the PDF renderer for stitching between adjacent fills. If necessary, apply a single opacity mask to a continuous silhouette. Avoid introducing general-purpose path editing.

**Pass when** straight, tight, reversed, short and rotated arrows have no periodic dark bands, cracks or detached head at multiple zoom levels and print resolutions. Sample the shaft on a uniform background and check the fade profile. Inspect a rendered PDF as well as PNG and canvas. Keep opaque arrows as a control.

## 2. Prove the assembly actions end to end

1. **Contact band.** Keep the fast quad test. The current `joint_sample` in `src/joints.odin` builds analytic loops for a 10 mm tongue and a 14 mm receiver. It supplies no display triangles directly. Add a separate renderable 10 mm tab and 3 mm through-slot fixture with correct face IDs. Verify mesh coverage and camera framing before diagnosing the shader. Run the real detection and highlight commands. Show both mating faces from suitable angles, then move and rotate the tab. Check that the installed 3 mm band follows the tab, that the remaining 7 mm stays unmarked and that the matching slot walls are highlighted. Compare with whole-feature mode and with highlights cleared. Save the images.
2. **Reading order.** Use the existing frame placements and sheet-strip bounds to route links through free page gutters. Keep anchors and dimensions in document units, independent of pan and zoom. If no clear route exists, clip the obstructed stretch. Preserve unnumbered, editor-only arrows. Capture an ordinary move, held-D removal, insertion preview, release without reorder, confirmation and undo. Verify page maps remain readable and no guide appears in either export.
3. **Demonstration manual.** Keep the repeated-visibility regression case. Give the showcase four distinct physical actions across two pages and two source sheets. Use only the verification inset's own checkmark. Include a routed rope, hidden-part highlight and contact close-up. Verify each physical occurrence is introduced once. Compare standalone page 2 with its full-manual counterpart after normalizing PDF resource identifiers.

## 3. Finish the canvas merge one operation at a time

Start with **G**. Drive both canvases with the same input trace before extracting more code. Prove click-drag and keyboard move, a typed axis constraint, G → C snapping, cancel by Esc, right-click and focus loss, confirm and undo. Include a mixed selection with a page and its child. A carried child must move exactly once.

| Shared responsibility | Retain with the document |
| --- | --- |
| Pointer capture, drag threshold, selection modifiers, box direction and gesture lifetime | Hit geometry, selectable IDs, locked items and selection storage |
| Active 2D operation, initial positions, pivot, modifier interpretation, numeric input, snap stage and proposed delta | Available snap targets, Arrange manufacturing constraints, page ownership and D insertion |
| One confirm/cancel path and one command per accepted gesture | Apply the delta to the correct document through existing headless commands |

Extend the existing `Canvas_Gesture` only as each real pair of operations needs it. Route both callers through the common move lifecycle, then remove their redundant move transitions and fields. Repeat for R and pivot picking, S, spacing and alignment. Keep a narrow studio dispatch at hit testing and commit. Leave 3D face-normal picking, trackball rotation and page reordering local. Do not delete the entire 3D transform implementation.

**Pass when** a snap cancellation fix has one implementation, both studios pass the same gesture tests and the old branches are gone. For each operation, list the state fields and handlers removed. Keep the application buildable after every cutover.

## 4. Remove unnecessary preview copies and share spline behavior

- **Step 3D.** Reuse the existing selection and override index to prepare only affected view/occurrence pairs. Compute preview poses from their starting values and the current delta. Leave committed overrides untouched until accept. Use the same preview for rendering and picking. Remove full-array copy/restore and the save-time workaround once a save during drag, cancellation and a one-step undo are verified. Compare warm and fresh renders before deciding whether any existing GPU buffer reuse can be removed.
- **Spline controls.** Trace a center-point drag and a tangent drag through Arrange Edit, the arrow and the rope. Share control selection, endpoint/tangent attachment, box modifiers and cancel behavior where semantics match. Keep projection, 3D constraints, arrow shape and radius local. Verify G/R/S on the object and controls, empty point selection, depth drag and Tab. Editing a point must never pick a part behind it.
- **Persistence.** Isolate arrow and inset packing behind typed read/write helpers with validation and round-trip tests. Keep old readers. Change the stored format only if a documented need remains. Test old manual labels, conversion preview, conversion undo, camera commit and save/reopen.

Keep the one-cubic tests as the compatibility baseline for section 5. Use a simple rope in the section 2 manual until the full route is ready.

## 5. Route a rope through the assembly in Step 3D

**Target workflow.** The author can thread two holes, wrap a pulley and adjust the slack without leaving the current step. Today a rope is one cubic. The following interaction and shortcuts are planned.

1. Choose **Add 3D rope** from Space. Enter Edit with the first anchor under the pointer. Click to place it. Press **E**, hover the first hole's entry rim and confirm the highlighted center. The first span now exists, with its new endpoint selected. Esc before that first span discards the draft.
2. Press **E** to reach the exit center. Use **V → Vector** on the two handles inside the bore to keep that span straight. Continue with **E** around the pulley and through the second hole. Orbit to inspect depth while placing points. Each extension starts at the last accepted endpoint. Select the other end to extend backwards.
3. Drag the middle of the free span down to add sag. Both attachment points stay put. Pull a tangent to refine the wrap. Insert another anchor only when the existing handles cannot give the desired shape.
4. Press **Tab** to return to Object mode. Set **Diameter** in millimeters in the Inspector. Orbit to inspect the route, then use **C → C** only if the publication camera should change. Revisit the rope from the viewport or Outliner and press **Tab** to refine it.

### Implement in this order

**A. Give one rope any number of spans.** In `src/instruction_details.odin`, keep one step-owned detail per rope. Give it a range in a flat, document-owned knot array, a closed flag and the existing radius. A knot holds an anchor, incoming and outgoing handles in `f64` millimeters and a type per handle. Derive each cubic from the first anchor, its outgoing handle, the next incoming handle and the next anchor. Wrap the final span only when closed. Keep one representation for two knots and two hundred.

- Convert legacy `p[4]` into two knots with Free handles, preserving the exact cubic and radius. Keep unrelated detail records intact. Version and validate the saved ranges. Include knots in capture, restore, undo and immutable saves. Copy the route independently on reverse capture and duplication. Test deletion and compaction with neighboring ropes and patches.
- In `src/instructions.odin` and `src/headless.odin`, replace the four-bit selection limit with transient references to the active rope, knot and control. Remap or clear them on topology changes. Keep old one-span scripts working through the same operations. The Inspector displays twice the stored radius and writes half the entered diameter. Scaling the path leaves thickness alone.
- Prove the old project renders and round-trips before removing the fixed rope path. Feed all spans through `instr_effects`. Share tube rings and consistent orientation at joins, including the closing seam. Check steep bends for gaps, flips and depth errors. Use the same evaluated route for Step 3D, insets, page previews, PNG and PDF.

**B. Extend existing Edit gestures.** Reuse `instr_rope_input`, projected cubic picking, canvas point selection and the Step 3D transform lifecycle. Draw anchors once and expose handles at selected knots. Prioritize handles, anchors and then spans over parts. Retain Shift toggle, box add/subtract, Ctrl-drag depth, Shift increments, axis and plane locks, typed distances and **G → D** face normals.

| Input | Proposed behavior in rope Edit |
| --- | --- |
| **G / R / S** | Transform selected controls. An anchor carries both handles exactly once. With a single anchor, rotate or scale its tangents about that anchor. Multiple anchors use the shared pivot. Empty selection does nothing. |
| **E** | Extend one open endpoint and immediately start the existing move gesture. Default new handles to Auto. Preview the new knot and affected tangents together. Reject zero-length spans and interior or ambiguous selections. |
| **V** | Set handle type. Auto follows neighboring knots, Aligned keeps opposite directions with independent lengths, Free moves independently and Vector points along the adjacent chord. Pulling Auto switches to Aligned and pulling Vector switches to Free. |
| **Ctrl-click span** | Insert and select a knot at the picked parameter. Split the original 3D cubic exactly using the math in `draw_sub`. Preserve both adjacent shapes by freezing affected automatic handles. Keep Ctrl-click on a control for selection. |
| **Drag span** | Move the picked curve point in the view plane or constrained depth by adjusting the two interior handles. Keep both anchors and neighboring spans fixed. Free the affected handles if necessary. Near either end prefer the anchor to avoid unstable handle motion. |
| **X / Delete**, **Ctrl+X** | Delete selected knots and reconnect survivors, or dissolve an interior knot with a best-fit replacement and preview the shape change. Keep at least two open or three closed knots. Delete a whole rope only in Object mode. |
| **F**, **Alt+C** | Connect the two selected ends of the same open rope, or toggle closure. Reopening removes the closing span. Keep one path per rope. |

Dispatch these bindings only in the active Step 3D spline context after pending prefixes and live gestures. Keep **V** visibility commands outside rope Edit, **Shift+E** capture, **Space** actions and **Q** unbound in Step 3D. Update the controls guide when the bindings ship.

**C. Snap to actual geometry.** During placement, **E** or **G**, offer a snap when hovering a visible circular rim. Use the existing face pick to narrow the search, then read the analytic circle and apply the occurrence's current step pose. Highlight the rim and its center together. Distinguish entry and exit by depth, prefer the visible rim and allow orbit to expose the other end. Let the pointer leave the target to resume free placement. Respect active constraints. Confirm a position in millimeters. No persistent link, joint detection or automatic rope simulation is needed. Use ordinary anchors and tangent edits around the pulley.

**D. Commit and prove each edit.** Implement each operation above as a headless command as it lands. Preview only affected knots and spans, including neighbors with automatic tangents. Click or Enter confirms placement, release confirms a direct drag. Each accepted edit creates one undo record, including extrusion and its move together. Esc, right-click or focus loss discards the preview and restores the previous selection. Saving mid-gesture writes the last committed route. A rope never enters manufacturing geometry, sheet maps or first-use calculations.

**Pass when** a repeatable pointer and keyboard trace completes the two-hole route on a rotated, moved part. Check snapped centers in model coordinates. After adding sag, verify both bore spans remain straight, the attachment points stay fixed and the pulley wrap is unchanged. Test shape preservation on insertion, tangent modes, extension from both ends, closure, dissolve, cancel, undo/redo and independent step copies after reload. Compare the headless result to the interactive route. Verify a legacy 1 mm radius displays as 2 mm diameter and survives a round trip.

Capture the snap preview, selected handles, before/after sag and two angles showing correct occlusion. Include the finished route in the section 2 manual and inspect the exported PNG and PDF for visible seams or leaked controls.

## 6. Make ambient occlusion consistent across views and print

**Visual target.** A seated tab reads as seated. A lifted part loses its contact shadow as the gap grows. Keep the shading local and soft enough to see the grain, ply edges, pale assembly and colored contact band. Screen-space ambient occlusion (SSAO) approximates nearby shading from visible depth. It cannot establish physical contact or reveal hidden geometry. Keep mating highlights and X-ray independent.

**Starting point.** Both 3D views and canvas tiles already call `render_ambient` in `src/render_d3d11.odin`. Headless publication reuses the design view. `SSAO_SHADER_HLSL` in `src/shaders.odin` takes 12 samples at a fixed 14 px radius using sample zero of the 4× MSAA depth buffer. The noise pattern is relative to the clipped rectangle. `src/instructions_pdf.odin` renders 1,536 px chunks with 16 px padding. These are reasons to check scale, silhouettes and chunk boundaries. Record the actual baseline before attributing a visible defect to any one of them.

1. **Make the comparison repeatable.** Add a diagnostic strength override to the existing render inputs so headless tests can render the same scene with AO disabled, with current settings and with the proposed settings. Ensure a setting change invalidates reused scene pixels. Keep the current base and illustration strengths as starting points. Use the same illustration settings across Step 3D, canvas, insets, PNG and PDF. Keep tuning out of project files and the Inspector.
2. **Keep the contact width in model units.** Feed one radius in millimeters through `SSAO_Globals_CB` and its matching shader declaration. Start at 4 mm for the 3 mm plywood fixture and tune against section 8. Convert to pixels using the full orthographic view's `mm_per_px`. Use actual rounded sample offsets, a small depth bias and a smooth falloff to zero at the chosen distance. Fade out an unresolved subpixel footprint. Keep the current sample count until measured comparisons justify a change.
3. **Protect edges and transparency.** Derive normals from depth differences on the more continuous side of each axis. Reject background, out-of-view taps and distant surfaces. Use MSAA coverage to keep darkening on covered samples at silhouettes and preserve destination alpha. Check a tilted flat board, through-holes and thin rope against transparent and white backgrounds. Avoid a blur across depth edges. Start with the existing depth buffer and one pass.
4. **Keep illustration marks legible.** In the shared mesh path, draw depth-writing plywood and ropes, apply AO once, then composite motion ghosts and X-ray hatching with their existing depth tests. Keep analytic edges, selection guides, page art and UI above the shading. Contact color is currently applied inside the mesh shader. Test its contrast under the illustration strength cap before adding any mask. Moving a part or rope must update the visible shading immediately. Cancel must restore the original frame.
5. **Preserve one sampling pattern across export chunks.** Separate the full image origin used for sample rotation from the clip used for safe depth reads. Use full-image pixel coordinates even when the viewport origin is negative. Derive the required overlap from the furthest sample and normal lookup. Replace the fixed padding assumption with a shared calculation for PNG and PDF. Keep the render target bounded by budgeting the overlap before choosing the chunk interior. If extreme magnification exceeds that budget, use a documented common radius limit and verify it at the largest supported print scale. Crop the overlap only after shading.

**Pass when** the AO comparisons in section 8 show localized shading that follows the pose across zooms and print resolutions, with intact transparent edges and no visible chunk boundaries. Record any residual screen-edge loss. Retire the fixed pixel radius and duplicate padding assumptions after parity. No geometry baking, extra joint searches or continuously accumulating frames.

## 7. Measure the complete interaction

Measure optimized builds at 1, 10,000 and 200,000 items. State whether each run counts canvas elements, assembly occurrences or visible frames. Include sparse and dense viewports. Exercise pan, box select, one-frame move, held-D reorder, a single part move, one rope handle drag, hide/show and publication. Measure input through presentation, separating CPU work, GPU time and waiting. Report median and p95, worst frame, unrelated items visited, bytes copied, geometry rebuilt, GPU uploads and peak temporary memory. Record idle CPU and empty-app memory separately. Compare against the repository's 4 ms frame-work target and 144 Hz cadence. Keep timing out of correctness assertions.

For the rope trace, vary route length independently of assembly size. Count candidate rims tested, knots copied, spans rebuilt and bytes uploaded per handle drag. Verify editing one span leaves unrelated ropes, assembly meshes and sheet maps untouched.

Time the AO pass and the full frame with identical cameras and AO off and on. Include orbit, a moving part, overlapping canvas views and a 600 DPI export. Report shaded pixels, GPU time, extra overlap pixels, peak target memory and publication time. Check that an idle view schedules no AO work.

Inspect full scans in `instr_canvas`, `instr_links`, `instr_tiles` and map resolution first. Remove redundant work before adding retained state. Reuse visible-item queries if measurements justify them, and preserve links crossing the viewport even when both endpoints are offscreen. Keep one implementation at every size.

## 8. Visual verification guide

### Prepare a reproducible comparison

1. Use the section 2 two-page manual, the section 5 pulley route and one legacy project. Include a tilted flat board, a through-hole, an inside corner and the 10 mm tab in 3 mm stock. Save the exact camera, roll, step poses, visibility, viewport size, zoom and print settings. Use **C → C** before comparing a work view with its published frame.
2. Replay the same commands on the baseline and candidate builds. Keep the GPU, display scale and camera fixed. Capture actual application pixels, including a full window for context and lossless 1:1 crops. Use a short recording or ordered frames for gestures. Label each image with the build and action. For new features, record the old limitation and the complete new interaction.
3. Export PNG and PDF at 150 and 300 DPI. Also use 600 DPI for the AO seam test. Rasterize the finished PDF independently at the matching DPI. Inspect whole pages at reading size and details at 100% pixel scale. Compare matching image regions after aligning their crops and compositing transparent PNGs over white. Inspect alpha separately over a dark background.

### Inspect ambient occlusion

Place **AO off**, **baseline** and **candidate** crops side by side. Keep materials and lighting identical. Use an absolute difference image to locate changes, then judge the original images at reading size.

| Capture | What must be visible |
| --- | --- |
| Seated tab, lifted by 1 mm, then lifted beyond the AO radius | A soft darkening at the inside corner weakens and disappears from the separated receiving face. Sample the same unobstructed strip on that face in each pose. No detached shadow remains after moving or hiding the part. |
| Flat board, hole rim and thin rope at two angles | Flat interiors stay even. No dark fringe on paper, bright outline, filled hole or change in PNG alpha between AO off and on. Grain and ply layers remain distinct. |
| Same joint at ½×, 1× and 2× zoom, plus a slow orbit | Compare the shading profile in model millimeters at resolved scales. Watch for crawling noise, abrupt changes, doubled edges and popping as a frame is panned partly off canvas. |
| Pale assembly with a highlighted tab, motion ghost and obscured part | The 3 mm contact band, foreground edges and X-ray hatch remain distinguishable. The ghost leaves no second contact shadow. Verify the same pose in Step 3D, the page and the inset. |
| Joint across horizontal and vertical chunk boundaries | Place the corner near pixel (1536, 1536) in the exported frame. Render the same crop with a shifted chunk grid or one unchunked reference. Compare the seam strips and neighboring interior strips. No line, change of noise pattern or jump in brightness follows the grid in PNG or the rasterized PDF. |

### Walk through the complete manual

| Action to capture | Acceptance check |
| --- | --- |
| Capture steps in reverse, hide and restore a part, reorder across pages and undo | Newest capture is step 1. Each occurrence first appears on the correct sheet map once. A1, B1 and A2 clear every cut line. Old labels and manual marks survive reopening. |
| Move the same selection in both canvases, hold D during a step move, cancel and confirm | Selection stays flat. Carried items move once. The insertion preview matches the final order. Subtle unnumbered links avoid the map strip and disappear from print. |
| Orbit without committing, switch steps, then repeat with **C → C** | Only the committed framing survives switching and reopening. The dimmed area outside the Step 3D boundary stays out of the published crop. |
| Move and rotate the tab, inspect both mating faces, then switch to whole-feature highlighting | Only the engaged 3 mm is marked in contact mode. The remaining 7 mm is clear. The close-up agrees with the full assembly and the verification pose has one checkmark. |
| Thread both holes, shape the pulley wrap, add sag, cancel a second drag, undo and reopen | Show the snap target and tangents during editing. Confirm the two bore spans stay straight and the rope passes in front of and behind the correct parts. No handles, snap hints or selection marks print. |
| Inspect a faded curved arrow, sheet maps and verification inset on both pages | No dark bands or detached arrowhead. Check the page 2 standalone export against page 2 of the complete manual. Each illustration shows its intended action. |

**Deliver the evidence** with the editable projects, replay commands, build and GPU details, full pages, labeled crops, gesture sequence, PNGs and PDF. Include the clean `build.bat` log, optimized measurements and a list of retired code paths. Mark each row **passed**, **failed** or **untested** and link its captures. Record any remaining discrepancy beside the affected image.
