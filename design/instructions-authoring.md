# Instructions Studio · Reverse authoring

Implementation plan. See [current controls](instruction-controls.md) for shipped behavior and [visual direction](assembly-instructions.md) for illustration examples.

**Take the model apart. Read the resulting manual in assembly order.** The author decides which parts are visible and how to show the action. Ply Pilot can then determine the step numbers, the parts to fetch, the cutting sheets to show and the parts to emphasize.

## Before implementing each change

Apply these questions to each increment, including the ones below. This is our application of Ryan Fleury’s [Near The Zero Point](https://www.dgtlgrove.com/p/near-the-zero-point).

1. **Does it integrate?** Name the existing data owner, command, preview, undo and export path. If two paths would answer the same question, consolidate them first.
2. **Do we need it?** Demonstrate a concrete authoring task that fails today. Write the smallest observable example that would prove it works. Defer anything without one.
3. **Is it near zero point?** Try deriving the result from existing data. Identify any new fact only the author can supply. Compare the code, persistent state and work per edit added and removed. Delete the superseded path after proving parity.

Record those answers in the change description. Stop and simplify if an answer is weak. A generic editor framework, a second sequence, a lifetime timeline for each part and independent sheet-map documents all fail this test here.

## 1. Prove the complete workflow first

Use a base and upright cut from sheet A, a pin from B and a cap from A. Set two frames per page. Start in the unpublished assembly view.

1. Frame the finished assembly and press **Shift+E**. This is temporarily step 1.
2. Press **Shift+E** again. The new copy becomes step 1 and is the only selected step. Hide the cap **in that copy** with **V → D**. The finished assembly is now step 2. Its cap becomes the incoming part.
3. Capture again and hide the pin in the new copy. Capture once more and hide the upright. Each time, only the new view changes. An author can also keep editing the unpublished assembly and capture each state from there.
4. Follow **1 / 2** through the manual, adjust the camera with **C → C**, add movement arrows and inspect the printed maps. Export page 2 alone, then the entire manual.

| Capture | Printed step | Visible assembly | First visible here | Printed page |
| --- | --- | --- | --- | --- |
| Fourth | 1 | Base | Base · A | 1 |
| Third | 2 | Base, upright | Upright · A | 1 |
| Second | 3 | Base, upright, pin | Pin · B | 2 |
| First | 4 | Base, upright, pin, cap | Cap · A | 2 |

Page 1 shows A once with base and upright highlighted. Page 2 shows B for the pin and A for the cap, in that order. The base and upright on A read as already removed. Exporting page 2 alone gives the same page, numbers and highlights. The initial capture temporarily highlights everything. Earlier captures progressively distribute those highlights. No cleanup command is needed.

## 2. Keep one reading order

| Question | Authority |
| --- | --- |
| Which step is this? | Stable `Instr_View.id`. Poses, details and selections follow this ID. |
| What comes next? | The next entry of `Instr_State.views`, stored in reading order. |
| What number prints? | One-based array position through `instr_number`, with existing legacy caption handling. |
| Which page holds it? | Existing frame placement and page membership. The page object's ID survives changes to its print ordinal. |
| Which physical part? | Existing occurrence key, even when multiple copies share geometry. |
| Which cutting sheet? | Committed Arrange placement and its existing sheet and part labels. |

Change **New Step** in `src/instructions.odin` to insert at index zero regardless of current selection. The source is the active work view or assembly draft. Capture its current framing, part poses, appearance and visibility. Keep the source's saved camera intact. Leave step-specific callouts, mating marks and X-ray decisions with their source. Carry visible ropes as part of the depicted state using the current copy behavior. Select the new view by ID. Do not reverse again on load, navigation, drawing or export.

Keep **T** as the explicit local copy after the active step for an alternate illustration. It copies the saved framing and details. This is a proposed distinction between capture and duplication. **G** moves paper content. Holding **D** during **G** previews a change to reading order. Commit once, retaining relative order within the selection. A plain move between pages changes where maps appear. A reorder can change which step introduces a part. Neither changes the visibility of any saved view.

Use the same order for frame captions, navigation, subtle unnumbered connectors, preflight and print. Preserve manual reorders across subsequent captures. Keep page numbers, step numbers and Arrange sheet letters independent. Never rename cut parts or manufacturing sheets to match creation timestamps.

## 3. Derive removal and emphasis from one question

For each eligible occurrence, find the **earliest step in reading order where its saved visibility is on**. That is when the builder removes it from the cutting sheet. It stays removed through the rest of the manual, even if it disappears and reappears. Recompute the answer when the author edits earlier steps.

Proposed visibility rules follow the existing `instr_visible` semantics. Extract its view-specific test so any view can be queried without changing the active step.

- Default visible, explicitly shown, pale and ghosted parts count. Hidden parts do not. Occlusion, crop, camera, exploded pose, selection and X-ray have no effect. A future ghost illustration of a second pose cannot introduce a second occurrence.
- Exclude the assembly draft, flat-only artwork, ropes and annotations. A loose numbered step still participates. Flag it before printing so it cannot silently consume a part off the page.
- A never-visible occurrence has no removal step. A non-sheet component can still be emphasized in 3D. Only parts with cutting artwork belong on cutting maps. Distinguish an unplaced cut part from hardware without cutting artwork. Report uncertain bindings.

| In a step | 3D appearance | On a page map |
| --- | --- | --- |
| First visible | Full material contrast, preserving the authored finish | Highlight if the introducing step is on this page |
| First appeared earlier | Slightly pale plywood with grain, edges and depth intact | If used on an earlier page, show the empty cutout with a faint boundary |
| Still to come or never used | Respect saved visibility | Neutral stock outline |

Apply explicit ghosting, colors, mating patches and X-ray on top of the base presentation without writing automatic overrides. Keep the same recognition cues in Step 3D, thumbnails, PNG and PDF. Never pale Arrange or the unpublished assembly. A later verification view with no new parts should show the full assembly clearly. Use normal contrast when nothing is incoming.

### Smallest computation

Use the existing sparse override lookup. Start at the first view for each occurrence and advance only while explicitly hidden. Record the first visible **view ID** or none. With unique keys and indexed overrides, a full pass probes at most one visible entry per occurrence plus the hidden entries traversed. Do not materialize a parts-by-steps matrix. Resolve ordinals from the current order only where needed.

Build the result once for a consistent document revision. Start with a full calculation for publication and verify it against a simple scan in tests. For interactive edits, check only the affected keys on hide/show. A prepend introduces every visible key in the new view and leaves hidden keys with their previous owner. Delete or reorder can use the same calculation over affected keys, starting with a full pass if measurements permit. Page moves only regroup results. Camera, rope, note, appearance and viewport changes require zero first-use searches. Keep intermediate results disposable and never save them.

## 4. Add source sheets automatically

Use a single calculation shared by `instr_map` in `src/instruction_art.odin`, publication checks and the immutable print snapshot in `src/instructions_pdf.odin`.

1. Resolve each introduced key to its unique committed Arrange part and host sheet. Validate source identity, host, overhang and duplicate placements once. Group contours by host in the same pass. Reuse source geometry and labels. Do not infer a match from a component name or silently choose the first linked copy.
2. Join the introducing view to its current page. Group by page and sheet ID. Show one miniature for each needed sheet on that page. Sort by earliest printed use on the page, breaking ties by Arrange sheet rank and stable ID. Use the actual part and sheet identifiers that the builder sees on the wood.
3. Highlight the union of incoming parts on that page. All parts introduced on the page stay highlighted together, even in a later frame on that page. Earlier removals remain faint cutouts. Later parts keep thin neutral outlines. Preserve orientation, holes and contours. Keep highlights readable in grayscale with line weight as well as color.
4. If no part is introduced from a sheet, omit that sheet. If a key is ambiguous or missing, show the affected step and part in preflight, leave it unresolved and never highlight an arbitrary copy. Re-resolve after committed Arrange moves, relinking or import. A preview in Arrange never changes a published map.

Automatic sheet addition means placing representations of existing cutting sheets on instruction pages. Manufacturing stock and nesting stay under Arrange control.

### Paper layout during reverse capture

Use `instr_place_new`, `instr_cell` and `instr_layout` in the existing canvas. Give them the same usable paper rectangle as the map renderer. Reserve a consistent left strip on new automatic pages so that a later visibility change never covers a frame. An unused strip stays blank. Test the strip width and legibility at actual print size before choosing dimensions.

- Begin on the first instruction page. If it is an unlocked, untouched grid with room, repack **only that page** from the top left in reading order. Recognize that case by comparing existing frame positions and sizes with the grid and checking for other artwork. No per-frame tracking flag is needed.
- On a manual page, use a free cell before the first frame only if it fits clear of all artwork and maps. Otherwise insert a matching page immediately before it. Do the same for a full or locked page. Place the new page to its left in free canvas space. Preserve existing canvas positions, page object IDs, locks and contents. Update ordinal references together, including notes and arrows. Preserve loose items and skip unrelated front matter.
- Fit maps in the strip at a tested readable scale. If another capture would overflow it, start a preceding page. If a single step alone needs more space, or a later edit causes overflow, report it visibly and offer an explicit layout change using existing paper formats and reflow. Never silently omit a map or move manual content. Block a clean publication until the conflict is resolved.
- An explicit reflow can use the whole page if there are no maps. Check overlaps again after a manual move, format change or new first use. Report backwards page jumps after manual reordering. Never silently undo an author's placement.

The new frame, any inserted page and the change to reading order form one headless command and one undo record. Derived maps follow automatically. Cancel discards the entire preview.

## 5. Give Step 3D the same object and Edit interaction as Arrange

The table describes the single-cubic baseline. The [multi-span implementation plan](instructions-fix-plan.md#5-route-a-rope-through-the-assembly-in-step-3d) extends it with endpoint extrusion, hole snapping, segment shaping, knot editing and a Diameter field. Keep the interaction in the shared viewport.

| Input | Object mode | Edit mode |
| --- | --- | --- |
| Click rope or Outliner row | Select the whole rope. Show a subtle outline and Radius in the Inspector. | Keep the active curve as the editing target. |
| **Tab** | Enter Edit on the selected spline. Leave other geometry alone. | Return to the selected whole rope. |
| Click, Shift-click, drag box | Existing object picking | Select, toggle or box-select projected endpoints and handles with the canvas selection rules. Blank space clears points. |
| **G / R / S** | Transform the entire spline. Radius stays an explicit property. | Transform selected controls around their shared pivot. Empty selection does nothing. |
| Drag | Use the existing object transform gesture | Drag a control in the view plane. Ctrl changes depth. Keep axis constraints, Shift precision and typed distances. |
| **X / Delete** | Remove the selected rope. | Protect the object. A single cubic cannot lose a required control. Offer a tangent reset only if needed. |
| **Esc** | Cancel the live gesture first | Cancel the gesture, then clear points, then leave Edit. Keep camera preview separate. |

Enter Edit directly on **Add 3D rope** so the author can immediately shape it. Selecting an existing rope starts in Object mode. Keep **Space** for commands, **Q** unbound in Step 3D and **C → C** for explicit camera commits. Show Edit state in the viewport header. The Inspector edits properties only.

Use `Instr_Detail.p[4]` and the four-bit control mask as compatibility cases when migrating to ordered knots. Check the selected rope reference when details move or disappear. Clear stale selection on deletion, undo, step changes and reload. Cancel unfinished gestures on focus loss. No mode state belongs in the project or undo history.

Share point selection, tangent attachment and transform semantics with Arrange Edit where the behavior matches. Keep the native 3D coordinates in millimeters. Project controls for picking and overlay drawing, then use the existing 3D constraint math to turn a gesture into a spatial edit. A moved endpoint carries its tangent once, even when both are selected. Picking a point must never select a part behind it. Keep orbit, pan and zoom available. Use one preview and commit one curve change on confirmation. No selection handles print.

Keep a rope depth-tested against the assembly and out of the BOM, joint detection and cut files. Retain existing headless rope commands. Use the two-hole pulley route to prove that the author can adjust slack in one span without disturbing the wrap or moving either attachment. Extend the same Edit tools throughout.

## 6. Complete the illustration workflow with existing tools

After the capture, layout and spline loop works, make a short manual showing a tab insertion, a partly hidden pin and a routed string. Use it to decide which remaining illustration features earn their cost.

| Author's task | Smallest representation and acceptance check |
| --- | --- |
| Explain motion | Place the part with existing 3D transforms. Shape a procedural arrow with endpoints and tangents. The arrow prints, the editor's reading-order links do not. |
| Show a start or finish pose | Draw a second presentation of the same occurrence using a chosen reference pose and ghost appearance. It must never count as another physical part. |
| Explain a connection | Use on-demand joints and existing surface patches. For a 10 mm tab through 3 mm material, highlight only the touching 3 mm on both parts. Keep the patch attached in the exploded pose. |
| Reveal a hidden pin | Use the existing X-ray treatment. Inspect foreground edges and depth cues with the original camera unchanged. |
| Verify a fit or a milestone | Start with a saved view and a checkmark. A close-up, alternate pose or right/wrong pair belongs to its parent step when it explains the same action. It gets no independent number or removal event. |
| Magnify a joint | Reuse the parent view's poses, a crop, camera and leader. Add circular clipping only when the example needs it. |

Try the existing frame and annotation tools before adding a new record. If a second live illustration is necessary, attach it to the parent by stable view ID, keep only its differing camera or pose and place it like any other annotation. Test deletion, duplication, undo and export with the parent. Keep flat canvas selection. Do not restore sibling groups or introduce general vector path authoring.

## 7. Preserve existing projects and command behavior

- Load existing manuals in their stored order with their current maps, captions, cameras, paper and artwork. There is no reliable way to infer historical capture order. Never reverse an existing file automatically.
- New manuals use automatic maps. Use a versioned document setting to distinguish older manual maps, including deliberately empty ones. Keep legacy `.Used` marks readable through the same map drawing and validation code. In automatic mode retire the manual toggle. Do not serialize calculated first-use records.
- Offer an explicit, undoable conversion for older manuals. Preview changed marks, missing placements, label changes and paper conflicts before applying. Preserve frame positions on conversion. Let the author reorder or reflow separately. Never discard custom captions on load.
- Use the same command dispatcher for interactive and headless capture, reordering, visibility, curve edits, conversion and publication. Keep existing readers and test older command files whose step order relied on insertion after the active step. Provide an explicit insert-after operation for that behavior if required.
- Prepare an immutable print snapshot from the whole committed manual before applying a page or step export filter. Use the same sheet geometry and classifications for canvas, PNG, PDF and preflight. A background export must survive continued editing. Restore document facts on undo and recompute derived presentation.

## 8. Implementation sequence and exit criteria

Keep each increment runnable. Repeat the three design questions above before starting the next one.

1. **Pin down behavior.** Save reference outputs from a legacy manual with manual marks, grouped captions and a custom layout. Add the four-capture example as a headless test. Include a linked copy and a part that disappears and returns. Compare against a simple first-visible scan.
2. **Prove reverse capture on paper.** Change `.New_Step` and page insertion together. Verify all four intermediate orders, IDs, selection, page counts and occupied cells. Test an empty document, a locked first page, a title page, notes, a local duplicate and an active step in the middle. Undo one capture across a new page, redo and reopen.
3. **Prove one source of part usage.** Implement the visibility query and join to Arrange. Feed maps, validation and appearance from it. Test hidden, ghosted, cropped, occluded, repeated and never-visible parts. Hide the first appearance, reorder, delete, move across pages and change the source sheet. The correct occurrence must move its highlight exactly once. Confirm that editing the camera cannot change usage.
4. **Publish and migrate.** Reserve the map strip, handle overflow and compare rendered canvas, PNG and PDF at print size. Verify a single-page export against that page in the full manual. Test ambiguous, missing and overhanging placements. Confirm an old manual opens and exports unchanged, then convert it and undo. Remove duplicate scans and redundant manual paths.
5. **Prove spline Edit.** Exercise real pointer and keyboard events for select, Tab, multi-point box selection, G/R/S, constrained depth, typed input, cancel, undo, radius, deletion and step switching. Inspect a curve passing in front of and behind plywood. Confirm no control points print and manufacturing exports stay unchanged. This slice can be developed independently of pagination.
6. **Finish a real manual.** Build the three illustrations above, add local and full-assembly verification, revise an early step and reprint. Record specific points of confusion. Implement only the missing authoring operations that the example demonstrates.

For each cutover, run focused behavior tests and inspect the relevant output. Run `build.bat` from the repository root for full verification. Separately measure optimized builds with 1 through 200,000 occurrences. Track unrelated visits, override copies, contour rebuilds, uploaded bytes, peak temporary memory and frame time. Measure capture and publication separately from repeated camera motion and a single control drag. No map traversal or full assembly rebuild should be triggered by moving a rope handle. Keep work off the idle path. Measure before adding retained data or background jobs.

**Done** means a builder can follow the printed sequence from the last capture to the finished assembly, find each physical piece on the correct cutting sheet exactly once and verify the result. The author can then change an earlier step, undo it, save, reopen and publish without repairing numbers or maps by hand.
