# Rebuilding the Instructions editor

Historical design proposal. The [reverse authoring plan](instructions-authoring.md) supersedes its capture order, manual sheet marks, placement rules and spline interaction. The [illustration guidelines](assembly-instructions.md) cover the look of the manual.

**A step is a framed view of the assembly on a page.** Its position tells the reader where to look. Its position in one ordered array tells the editor what comes next. The author can change either independently.

## What stays in Step 3D

The rewrite focuses on the canvas and step ordering. Keep the current Step 3D editor as the reference for appearance and interaction.

- Preserve the plywood face grain, layered cut edges and their orientation as parts move.
- Keep the visible step boundary, its framing and the correspondence between the frame and the published crop.
- Preserve movement controls, including axis and plane constraints, face-normal picking, precise input, confirmation and cancellation.
- Preserve the visibility controls and shortcuts, including hide, show, isolate, show all and ghost. Keep per-step visibility independent of Arrange and of step order.

The candidate for further sharing is base material rendering. Evaluate it independently of the canvas rewrite.

## The first interaction to prove

Make three steps, A, B and C. Place them on a sheet with C physically to the left of A. The canvas still shows A → B → C. Select B and press G. Dragging changes the layout. Hold D and the preview closes the gap to show A → C. Point before A to see B → A → C. Confirm while holding D. Undo once to restore the old layout and order. The cameras and illustrations stay attached to their steps throughout.

This exercise tests the central design before adding more artwork tools. An order arrow, a step number, a proposed insertion and keyboard navigation all need the same answer to “what comes next?”

## What to keep and what to remove

| Current code | Proposed change |
| --- | --- |
| `src/instructions.odin` stores views in order, then builds step ranges for siblings, suffixes, merges and group moves | Keep the ordered views and stable view IDs. One entry is one step. Remove group operations from editing. Compute ordinals directly. |
| View selection uses an indexed mask, objects use marks, and validation requires a selected active view | Use one flat set of selected element IDs. Keep the step displayed in 3D separate. Empty selection is valid. |
| `instr_canvas_input` handles a second pan, zoom, hit test, box and move workflow | Use Arrange's canvas interactions with separate viewport state and instruction content. Retire each duplicate path as its replacement works. |
| `instr_edit_begin` copies every object, view and override, even for a note move | Preview the gesture against the selected elements' initial placements. Leave committed data alone until confirmation. |
| `src/panels.odin` already shares the design viewport. `src/commands.odin` routes camera commands and `instr_render` supplies poses | Retain this split and the existing Step 3D controls. Add dimming around the current boundary. |
| `src/instructions_pdf.odin` and the canvas draw annotation shapes separately | Calculate an authored shape once from its parameters. Use the same shape calculation for display and publication. |

## Minimal document

- **Pages** have a stable identity, bounds, paper format, placement grid and lock. Page number comes from page order. An instruction page is distinct from a cutting sheet in Arrange.
- **Steps** retain the existing view ID, page placement, frame and camera. Array order is reading order. Keep overrides keyed by view ID and part occurrence. Reordering never replays prior steps or changes visibility.
- **Annotations** have an ID, placement and just the parameters their particular drawing needs. A note stores text. An arrow stores its spine and appearance. Keep a 3D rope with its step in model coordinates.
- **Editor state** holds selection, active step, viewport and pending gesture. Sequence links, insertion marks, handles and the outside-frame mask are transient. None belong in the print artwork.

Use flat typed arrays. Share a small element reference across picking, selection and commands. Keep specialized data in its existing owner. No generic scene tree, instruction copies of assembly geometry, separate link records or editable arrow outlines.

## Interaction rules

The following details are proposed defaults.

### Selection and deletion

- Click selects exactly the hit item. Ctrl-click toggles it. A box selects what it encloses using Arrange's existing box rules. Blank space clears selection. Pick pages by their border or header so empty paper works like empty canvas.
- Selecting a step focuses it in 3D. Selecting a note or clearing selection leaves the last step visible. Stepping forward and back follows reading order regardless of the selection. Keep the 3D part selection independent.
- Delete acts on the explicit selection in the focused editor. Deleting a step removes its own overrides and step-local illustrations. Page annotations remain. Deleting the last step returns to the assembly view. Deleting a populated page leaves surviving elements loose at their current canvas positions. A 3D part is never deleted from the assembly by an instruction command.
- Moving a page carries its contents once, even if a child is also selected. That is a placement rule, independent of selection. Undo restores IDs, content, placements and order together.

### Placement and order

- On creation or duplication, insert after the active step. Place immediately in a free cell on the active page, respecting locks and existing manual layout. If necessary create a page directly after it. Reuse the existing cell calculation. Never reflow other work silently. Loose elements remain supported for manual staging and old files.
- Draw thin, muted connectors from frame edge to frame edge in sequence, behind handles. At distant or offscreen transitions use short stubs with the destination number. Draw only visible links. Never export them.
- G moves the selection. While D is held on the canvas, temporarily omit the selected steps from the sequence and offer a gap before or after a remaining step, including the two ends. Show the proposed neighbors and a clear insertion mark. Use the target frame's nearer side so the author can reach a gap even when the connector is tiny.
- Keep selected steps in their original relative order. Notes and arrows move with the selection but never enter the sequence. With no valid gap, preserve the original order. Releasing D before confirmation returns to ordinary movement. Escape, right-click and focus loss discard the whole gesture. Preserve the existing 3D G then D face-normal picker.
- Resolve the gesture to a placement delta and an optional stable ID to insert before, with an explicit end position. Use one headless command and one undo entry. During a drag, only preview changed placements and links. Compact and insert once on commit.
- Page order controls PDF pagination. If step order jumps back to an earlier page, flag it in preflight and let the author decide how to fix it.

## Reuse boundaries

**Arrange.** Start with the existing millimeter-to-screen conversion in `src/vector_draw.odin`, then pan, cursor zoom, box selection, snapping and move preview in `src/interaction.odin` and `src/transforms.odin`. Extract a shared calculation only when the instruction interaction uses it. Have each studio supply its own hit geometry and apply its own command. Keep manufacturing behavior such as cut layers, nesting and material overhang in Arrange. Test the coordinate origin and zoom anchor before removing the old canvas math.

**Step frame.** Draw four translucent strips outside the existing `instr_frame_rect` in the live viewport. Keep the boundary crisp and the context visible and pickable. Leave the camera, hit testing, pixels inside the frame and published crop unchanged. The unpublished assembly view has no mask.

**Shared base materials.** In `src/shaders.odin`, the illustration branch currently reads material coordinates, applies step poses and shades plywood. Separate the material calculation from pose application. Use Step 3D's existing surface and cut-edge rendering as the reference for both views. Arrange should be able to shade the original model directly without allocating instruction poses. Keep step-specific color overrides, ghosting and emphasis local to Instructions. Keep Arrange selection and revision-difference overlays legible. Share the base calculation only if the comparison below passes.

**Curves.** Reuse Arrange Edit's endpoint and tangent controls and curve evaluation. A 2D arrow expands its spine into a shaft, head and optional opacity ramp at draw time. Start with a straight or cubic spine. Test the head direction and fade in the canvas, PNG and PDF. The current print artwork has flat fills, so opacity needs explicit export support. A 3D rope uses spatial control points and radius, depth-tested against the assembly. Start with a picked work plane and axis constraints for depth. Keep the rope illustrative and out of the solid model, BOM and cutting exports.

## What the same data can express

- A close-up is another camera on the same assembly. A circular crop and leader can turn it into a magnifier. For a detail of an existing step, reference that step's pose rather than adding another numbered step.
- A verification image uses an ordinary view and a checkmark. A right/wrong comparison places two views side by side. A second pose with reduced opacity shows motion.
- Mark the part occurrences used in a step explicitly. One page map is the union of those occurrences across its steps, resolved against Arrange's source sheets. Deduplicate repeats, identify missing or ambiguous placements and never infer usage from every visible background part.
- Use the same occurrence references for whole-feature emphasis and hidden-part highlighting. Precise mating highlights additionally need the actual contact region in the installed pose. A 10 mm tab through 3 mm stock highlights only the contacting 3 mm band, even in an exploded view. Keep joint detection on request.

## Delivery order and exit checks

1. **Protect old work.** Capture representative existing projects, including grouped views, loose notes, hidden parts and custom cameras. Save reference PNG/PDF output and measure a single-step move. Resolve legacy step ranges into per-view overrides before flattening. Preserve old printed labels such as 2a and 2b as display metadata on import. Offer explicit renumbering. Version new records and keep the existing readers.
2. **Prove the three-step interaction in small changes.** Keep the editor usable after each change.
   - Flatten selection and implement deletion. Test blank paper, mixed selection, the last step and deletion of a populated page. Remove sibling actions and live group bookkeeping.
   - Put new frames on paper immediately. Test locked and full pages and a manually placed note occupying the next cell.
   - Use Arrange navigation and move preview. Retire duplicate drag handling. Draw links from the same preview rectangles used to draw frames.
   - Add the optional insertion to the move command. Test the example above, noncontiguous selection, end gaps, cancellation, undo, redo and save/reopen.
3. **Preserve Step 3D and add outside-frame dimming.** Before changing the viewport, capture a plywood face, exposed edge and slot at several zooms and aspect ratios. Check the frame against the export. Repeat constrained movement, face-normal picking, cancel, undo, hide, isolate, ghost and restore after the canvas changes. Only the area outside the frame should dim. Editor guides never print.
   - **Independent material experiment.** Compare the same part under matched cameras with overrides off in both modes. Check grain, cut layers and edge orientation against the original Step 3D captures, including a rotated part. Verify unchanged instruction exports, readable Arrange selection and differences, and measure frame time and upload volume. If sharing degrades the reference appearance or interaction performance, keep the current rendering paths and proceed with the rest of the plan.
4. **Deliver the high-priority illustration features.** Verify highlighted sheet maps after a cross-page move. Test full features, partial contact and occluded highlights with foreground edges intact. Check that the installed contact patch follows the exploded part.
5. **Add the two curve uses.** Ship the procedural arrow first, then the 3D rope. Verify a rope passing behind and in front of a part. Add further controls only when a real illustration needs them.

At each cutover, run headless command round trips and inspect rendered output. Run `build.bat` from the repository root for full verification. Keep performance measurements separate from correctness. Measure optimized builds with 1 through 200,000 items, including idle, one selected item and several visible frames. Count unrelated bodies visited, bytes copied, geometry rebuilt and GPU uploads. A page-space drag should change placement without preparing all part poses again. Today `instr_tile` prepares per-body arrays and the renderer hashes them for each visible tile. Measure that draw path as well as input handling before deciding what work to retain between frames.

## Design rationale

Ryan Fleury's [Near The Zero Point](https://www.dgtlgrove.com/p/near-the-zero-point) motivates looking for a small design that carries much of the functionality. [Emergence and Composition](https://www.dgtlgrove.com/p/emergence-and-composition) develops the idea of organizing code around the computations shared by different effects. Here the useful operations are placing a rectangle, looking through a camera, changing sequence order and shaping a curve. Automatic illustration generation and a general-purpose vector editor remain outside scope.
