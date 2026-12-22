# Authoring assembly instructions in Ply Pilot

22 December 2026 · Interaction research and proposed behavior · Working tree based on `5c09ef4`

**Make the next action easy to show, and keep it intact when the author revises the manual.** A technically correct picture can be a bad instruction. A reader looking at a cord already threaded through a panel may have no idea which hole it entered or how far to pull it. A bulk edit that makes every picture identical can erase the entire explanation.

[Try the rope experiment](instruction-rope-study.html) · [Author a sequence](#author-a-sequence) · [Bulk editing](#bulk-editing) · [Draw in depth](#draw-in-depth) · [What to build first](#what-to-build-first) · [Test protocol](#test-protocol)

## Three observations from the native app

- **An edit can change the illustration even when the curve stays identical.** Inserting a knot moved the visible end 6 mm back inside an 18 mm bore. [The exact correction](#a-reproducible-defect-in-the-current-interaction) needs only the split parameter and existing trim fields.
- **Copying a diameter can erase the illustrated procedure.** In the test, copying the whole rope into an earlier frame moved the tip 60 mm. A diameter-only write should touch no knots and preserve both trim boundaries.
- **The active frame has two different roles.** With frame 3 active and only frame 1 selected, saving the camera changed both frames. Copying object properties to selected steps excludes 3. Show the actual destination set before either operation.

## Decisions in brief

| Author's intent | Smallest useful interaction | What must survive |
|---|---|---|
| Explain this installation | Show the previous state through the current camera. Pick the changed part to stage it. | Current selection, framing, order and page layout |
| Move one operation earlier | Preview the exact visibility cells that must change to introduce it there. | Later reappearances, independent poses and manual labels |
| Fix every copy of a value | Choose the field once, see affected steps and exceptions, apply once. | Different staging, rope progress, hidden objects and deliberate omissions |
| Feed cord through a panel | Pick entry and exit together when unambiguous, then pull the visible tip along the route. | Exact centers, straight bore, editable exterior slack and fixed printed tip on subdivision |

### What counts as evidence

The strongest evidence for **readability** comes from experiments with people assembling an object. The strongest evidence for **tool behavior** comes from published interaction manuals and source. The recommendations below are hypotheses about Ply Pilot authors. They need a separate authoring test. This is a task-specific comparison, without an award ranking or a claim that any application is fastest.

[Ryan Fleury's public introduction](https://www.dgtlgrove.com/p/near-the-zero-point) asks how close a powerful design can be to a simple starting point. My application here is to reuse three things Ply Pilot already knows — what a step contains, which property changed, and where a point lies on a curve. The [prior memo](near-the-zero-point.md) covers the attribution and limits. No performance threshold or UX rule here is attributed to Fleury.

## Author a sequence

### What the reader needs

[Agrawala et al., SIGGRAPH 2003](https://graphics.stanford.edu/papers/assembly_instructions/assembly.pdf#page=3) distinguished a picture of the assembled state from a diagram showing the attachment operation. They describe grouping repeated operations, pairing a significant component with smaller fasteners and choosing an orientation that makes the work legible. For a shelf with four pegs, one picture can show the shelf and the pegs. A cord that changes direction behind a panel might need two pictures even though it is one object.

[Heiser et al., AVI 2004, Table 2 and Experiment 4](https://www.tc.columbia.edu/faculty/bt2158/faculty-profile/files/esforautomatedgenerationofassemblyinstructions.pdf#page=8) tested a TV stand. In the last comparison, ten people per condition used generated, factory or highly rated hand-drawn instructions. Mean assembly errors were 0.5, 0.6 and 1.6 respectively. The generated group finished faster. The small difference between the first two error means matters when interpreting the headline average. The study compared complete sets of instructions. It cannot isolate the effect of a single arrow or estimate editing speed. Earlier participants consulted the finished product image to get oriented, and some struggled to extract order and attachment locations from a single exploded picture.

**Implication for the editor.** Offer two different comparisons. The author needs the same camera to inspect a change. The reader needs to see the actual two published frames side by side to understand a change in viewpoint. During either comparison, leave a way to glance at the finished assembly. Name that reference explicitly, since the final numbered step could be a maintenance note.

### How other authors do the work

| System and actual interaction | Useful transfer to Ply Pilot | Boundary to respect |
|---|---|---|
| [BrickLink Studio](https://studiohelp.bricklink.com/hc/en-us/articles/7123810151063-Moving-parts-between-steps-in-Step-Editor) moves selected parts to adjacent steps with Ctrl+A / Ctrl+D. Step Before and Step After each create a new step and transfer the selection. | Make the operation being taught movable independently of a frame. Put the insertion target next to the part. | Ply Pilot allows hide, show and reappearance. A single step membership cannot represent all three. Its Ctrl+A already means select all. |
| [Studio buffer exchange](https://studiohelp.bricklink.com/hc/en-us/articles/5680148881175-Offsetting-parts-Buffer-exchange) lets the author click direction arrows or type an offset. An insertion arrow follows that offset, then its endpoints can be adjusted. | A staging move already establishes the direction of installation. Use that fact while it is available. | Projecting a move along the sight line can produce a dot. Never create an arbitrary sideways arrow. |
| [Studio camera changes](https://studiohelp.bricklink.com/hc/en-us/articles/5628009780119-Model-Orientation-Camera-Setup) can carry forward. Its help describes setting a view at the following step just to stop propagation. [Submodel callouts](https://studiohelp.bricklink.com/hc/en-us/articles/5679958311191-Callout-vs-Step-View) let a short sequence live within the parent diagram. | Preview exactly where a change ends. Keep a detail spatially close to its parent. | Ply Pilot details share one step's pose. They cannot explain a sequence of different poses. Use a numbered step for a new action. |
| [Cadasio Steps Manager](https://www.cadasio.com/post/steps-manager) opens from the active step name. Tick several thumbnails and update the camera or selected objects separately. Drag to reorder or reverse a disassembly. | Expose the destination set without losing the active source. Ply Pilot already prepends steps, avoiding a final reversal. | Selecting destinations should never implicitly save an orbit. |
| [Creo Illustrate](https://support.ptc.com/help/creo/illustrate/r12.0/en/creo_illustrate/visualization/creo_illustrate/gxy1390.html) uses a step's end as the next start, and can reverse a duplicate sequence. [Capture Camera](https://support.ptc.com/help/creo/illustrate/r12.0/en/creo_illustrate/visualization/creo_illustrate/gxy1430.html) replaces a camera key across selected steps. [Inventor](https://help.autodesk.com/cloudhelp/2026/ENU/Inventor-Help/files/GUID-0B351263-C5D7-476C-AB4D-83E81A5B0FA3.htm) distinguishes independent and storyboard-linked snapshots and marks stale linked views. | Show which frames would change or need review. | Keep saved steps independent. A live dependency chain adds consequences to every revision. |
| [Inventor trails](https://help.autodesk.com/cloudhelp/2025/ENU/Inventor-Help/files/GUID-022B5647-33E3-45AA-8DB1-00410C2EDF19.htm) can be added during a move and used to edit that move. [Tweak groups](https://help.autodesk.com/cloudhelp/2026/ENU/Inventor-Help/files/GUID-469ECC75-A3F8-466B-A758-464D44D802BD.htm) share a distance. [Cadasio linear explode](https://www.cadasio.com/post/explode-tools) anchors the far component and distributes the others. | For four repeated fasteners, use one signed distance with four individual directions. | Equal spacing is the wrong rule when all four parts should travel the same distance. [Automatic exploded views](https://grail.cs.washington.edu/projects/exview3D/) require much more structural inference. Keep detection on request. |

### What is already unusually strong

Read [the controls](instruction-controls.md) alongside [step creation](../src/instructions.odin#L1452). With a saved source open, these operations have different meanings even when their thumbnails look identical.

| Operation | Insertion and camera | What follows it |
|---|---|---|
| Shift+E | Prepend at the start using the working view | Part overrides and copies of rope records. Other step detail records are filtered out. |
| T | Immediately after the active step using the saved view | Overrides and step details, plus parented callouts and insets. Loose page artwork is separate. |
| Headless `instr Insert_After` | Immediately after using the working view | Overrides and most details, excluding used marks and automatic mating patches. |

Make this discoverable in the existing shortcut hint. When the author has orbited step 7, show **Prepend before 1 · live camera** beside **Duplicate after 7 · saved camera**. If they simply want a closer view of the same state, point to the existing detail command. A new timeline would still leave these choices ambiguous.

### A concrete authoring pass

**1. Construct backwards, judge forwards.** Frame the finished panel, press Shift+E, then Shift+E again. In the earlier step select the shelf and its four pegs and press V → D. Use 1 / 2 to review. Today's sequence works. The proposed refinement is a palette action **Prepend without selection** for a selection already made on the later frame. Preview the new first frame with those occurrences hidden, show the new page if required, and identify what becomes newly visible on the old first frame. Confirm once. Restrict the first version to a saved first step, with an explicit explanation elsewhere. Keep ordinary Shift+E available from any step. This macro is worthwhile only if users repeatedly make the same hide immediately after capture.

**2. Inspect what changed.** From the ordinary Step 3D view, invoke **Compare previous**. With the pointer on a step boundary, pressing and holding a bound key shows the previous state through the current working camera. Release restores the exact view. A palette invocation latches the same preview until Esc. Do not activate the previous step. Preserve a dirty camera, selected targets, rope focus and canvas scroll. Disable the comparison while typing or dragging. At the first step report that there is no predecessor.

Show a short summary such as **Shelf + 4 pegs introduced · 1 panel moved · camera changed**. Prefer a solid outline for new material, a dashed outline for departures, and a short line from old to new for a pure translation. Separate first use, return, hide, pose, appearance, rope shape, visible interval and camera. One object may have several tags. Picking a tag selects matching objects in the active frame. A departed item can be inspected in the previous frame without silently changing the editing target. Omit overlays from output. Existing V → F [writes ghosting into the step](../src/instructions.odin#L1729). It remains a publication choice.

**3. Stage the installation.** In the new shelf frame, use G → G → D, pick the outward face and type 20. The current tool moves corresponding copies along their own normals, including hidden siblings. Show **4 visible · 2 hidden · 20 mm outward** if six occurrences will move. Use plain G for an explicitly selected subset. For a proposed **Illustrate insertion** operation, preview lines from staged positions back to installed positions. The arrow goes opposite the outward staging move. Use the projected displacement of the same picked point in the saved camera. If the projected line is too short for an arrowhead at print scale, suggest the existing detail view or another camera. A rotation needs its axis and angle, so omit the straight arrow.

Start by generating ordinary editable canvas arrows on request. Make their one-time nature clear. A camera change can leave a paper arrow stale. During review show the proposed projection again beside the existing artwork. Do not infer which loose arrow belongs to which part or silently move one. A persistent association merits a separate decision if camera corrections dominate the trial.

**4. Correct the sequence without moving the page.** Suppose the shelf is first visible in 5 and should be introduced in 3. Select the shelf and choose **Introduce in step**, then point at 3. Preview show in 3 and 4, retain 5 onward. Moving first use from 5 to 7 hides 5 and 6 and ensures 7 is shown. Never change later gaps. If an intervening frame has a deliberately staged hidden pose, show its revealed preview before accepting. Show whether each revealed part will be normal or ghosted. Default new appearances to normal. Keep existing visible states as authored. Steps where the shelf has never appeared use an explicit range or the ordinary Show operation.

Compute first use by physical occurrence in reading order using [the existing usage rule](../src/instruction_usage.odin#L93). Ghost counts, camera crop and occlusion do not. Identify the resulting sheet letter, cutout assignment and first page, including other linked copies whose cutouts exchange places. A rope is outside that accounting. Offer **Review affected labels** after the edit. A part label still on 5 can be intentional. Keep it. [Automatic callouts](../src/instruction_callouts.odin#L227) place on the first eligible occurrence, so list missing IDs, out-of-frame anchors and lack of space separately. Let selecting a reason frame the offender temporarily. Preserve all manual placement on retry.

**5. Review as printed.** Use the two saved cameras, paper bounds, arrowheads, detail borders and labels at the final scale. Flag a newly introduced item falling entirely outside the crop separately from an item already accounted for on a sheet. Treat occlusion as unknown until a visibility check is available. A visible sliver can still be unreadable. Let the author pick a warning to compare the views, then return. Keep warnings nonblocking. G with D held over the canvas changes order and position together. Reordering can reset custom step labels. Number pages by step order remains an explicit operation and cannot fix a sequence split across two pages.

## Bulk editing

### The most consequential difference is what counts as a target

**Native replay.** I used a new manual based on the cabinet sample and a three-span test cord. The selected source showed the entire cord, with an end at x = 78 mm. The earlier frame stopped at the far face at x = 18 mm. After changing the source radius and running `instr Copy_Backward`, the earlier frame also ended at 78 mm. One undo restored 18 mm. The command fulfilled its current contract. It is too broad for the task “make this cord thicker everywhere.” The [interactive example](instruction-rope-study.html) expands this into three destination frames.

**Camera scope.** With step 3 active and only step 1 selected, I orbited and committed the camera in the native test. Steps 1 and 3 changed. Step 2 stayed untouched. The [controls guide](instruction-controls.md#frame-a-step) implies selected steps with an active fallback. [The actual predicate](../src/instruction_canvas.odin#L15) combines the active step with selected steps for [ordinary camera commits](../src/instructions.odin#L1764). An active detail has its own commit path. [Object propagation](../src/instruction_propagation.odin#L76) explicitly excludes the active source. Fix the wording and preview first. Preserve existing shortcuts and scripts until operators have compared alternatives.

| Current action | Source and destinations | Concrete hint to show before execution |
|---|---|---|
| C → C | Working camera, active plus selected ordinary steps, deduplicated | “Save camera to 1 and 3 · 3 active” |
| D → S | Saved properties of selected parts and ropes in the active frame, other selected steps only | “Copy from 3 to 1 · whole objects · visibility off” |
| D → B / F | Earlier or later steps in reading order, independent of page location | “From 3 to steps 4–21 · 18 destinations” |
| G → G | Linked component occurrences in this step, even if hidden | “6 copies in 3 · 2 hidden · local directions” |
| Select multiple objects in Step 3D | Common appearance controls. Even an all-rope selection takes the [multiple-object branch](../src/instructions.odin#L2188) in Object mode. | “3 ropes · mixed diameter” should allow a shared diameter edit. |

### What other applications get right

- [SOLIDWORKS Composer custom views](https://help.solidworks.com/2025/English/DSSWXComposerDoc/Cps1UserMap/cps-c-Views.htm) isolate actors and properties. [Lightroom Classic](https://helpx.adobe.com/lightroom-classic/desktop/process-and-develop-photos/develop-module-options.html) distinguishes the active photo and selected recipients. Sync asks which settings to copy, while Auto Sync applies further changes to all selected photos. Adopt the explicit one-off transfer. A persistent multi-step write mode is easy to leave on while inspecting a different pose.
- [Final Cut Pro](https://support.apple.com/en-ke/guide/final-cut-pro/ver3029fc422/mac) distinguishes Paste Effects from Shift+Command+V for selected attributes. Retain the current fast full-copy path and give narrow changes an equally direct entry. [Blender](https://docs.blender.org/manual/en/4.2/interface/keymap/introduction.html) supports Alt while editing a value to reach selected objects. In Ply Pilot show that common field directly when eligible, so a held modifier is optional.
- [Miller and Myers, LAPIS](https://www.cs.cmu.edu/~rcm/papers/iui02/iui02.html) highlighted unusual members of inferred selections and marked distant results on a scrollbar. Apply this to deterministic exceptions. Jump directly to the two missing ropes in fifty steps. No inference engine is required.
- [Blick's timeline](https://blickeditor.com/documentation) indicates a held mode and describes what the pointer now does. Alt temporarily bypasses clip links. [File Pilot](https://filepilot.tech/) combines interactive batch rename, action search and peeking into folders. Offer a temporary look at one destination while the source stays pinned. [RAD Debugger's bitmap hover fix](https://github.com/EpicGames/raddebugger/pull/396) illustrates a precision requirement. The sample under the pointer must agree with the representation shown, even at odd dimensions. A preview row should inspect exactly the target the command will write.

### Proposed field-level editing

Start with **Diameter**, **Color**, **Fade** and **X-ray**. These answer ordinary revision requests with little ambiguity. Use the existing Inspector for values and the palette for actions. Avoid remembered property masks across unrelated operations.

1. **Edit in this step.** Select three ropes with Ø 4, 5 and 5 mm. Diameter reads **Mixed**. Click and type 6 to set all three to 6. Scrub +1 mm to preview 5, 6 and 6. Show **Add 1 mm · result 5–6 mm**. Recompute from the original values on each move, avoiding drift. Reject an invalid diameter for the batch and identify the offender. Mixed Fade starts indeterminate. A click enables all, a second clears all. Never invert a mixture one by one in a checkbox.
2. **Copy one property across steps.** Activate step 6. Select the cord. Choose **Copy rope diameter** in Space. The same destination choices as D appear in the existing shortcut bar. Choose earlier, later or selected. Show the exact source value, the number of eligible matches, exceptions and which steps will really change. Confirm with Enter or a click. Esc drops the preview. A direct field shortcut can come later. Do not silently change D → F to mean “last thing I happened to edit.”
3. **Handle exceptions locally.** In preview, hover a destination or focus it with arrows to show its current and proposed image through its own published camera. Toggle a row to exclude it for this transaction, without changing global selection. Offer **Next exception**. The count and image update together. Preserve the active frame and its orbit. On confirmation, return to the original working context.
4. **Make narrow changes unambiguously narrow.** Visibility is separate. A field-only action ignores the full-copy D → V switch and states **Keep visibility**. A hidden matching rope gets the value and remains hidden. A missing rope is skipped, since creating one would require inventing its path and stage. A part in a mixed selection is ineligible for diameter. Preview these separately. An empty target set explains why nothing happened and adds no history.

For a concrete run, the source is Ø 6 and completely threaded. Three earlier steps have the same rope identity.

| Destination | Before | Whole-object copy today | Diameter only, proposed |
|---|---|---|---|
| 3 · insert | Ø 4, tip at entry | Ø 6, full route | Ø 6, tip at entry |
| 4 · emerge | Ø 4, tip at exit | Ø 6, full route | Ø 6, tip at exit |
| 5 · pull | Ø 6, partly drawn through | Ø 6, full route | Unchanged |

The useful confirmation is **2 diameters will change · 1 already matches · 0 tips will move**. Three destinations and two writes are different facts. The counts describe this fixture only.

### Separate these operations in the command semantics

| User request | Decision |
|---|---|
| Set, offset or clear a scalar | A literal replaces every eligible value. An offset uses each original. Clear removes the override to restore the applicable default. Display a reset explicitly. |
| Keep different appearances | Copy only the requested field. Whole-copy replacement currently includes default values and empty effect lists. Clearing one target's deliberate contact bands should be visible before a broad copy. |
| Match positions vs move by a distance | Copying a saved pose overwrites staging. A relative move needs a named basis, such as world or occurrence-local. Retain the existing G → G reference rules. Do not derive a relative rotation from two arbitrary poses. |
| Share a rope path | Full copy may create a hidden target when visibility copy is off. A “path only” change can move the revealed endpoint even with the percentage preserved. Show the old and new tip. Defer automatic correspondence between unrelated paths. |
| Share rope identity | Across saved steps use rope ID. A duplicate of the entire step carries this identity. Shift+D creates another rope. [Migrated IDs](../src/instruction_propagation.odin#L24) may have no match across steps. Never match on color, order or proximity. |
| Stop before exceptions | Offer explicit selected steps first. Later, “until next different value” can compare the requested field to the **destination run's initial value**, stopping at a missing identity or differing value. Show the stopping step. Equal values cannot prove shared author intent. |
| Repaint assembly-wide effects | Keep project engraving, step-local part color, visibility, motion ghosts, contact marks, rope style, path, revealed range, callouts and cameras distinct. Never run joint detection as a side effect of transfer. |

A small implementation can use the existing source ID, destination IDs, selected occurrence keys or rope IDs, and a single field with a typed operation. Resolve the value and eligibility once per pair through the same function for preview and execution. A model revision during preview invalidates the proposal. Keep only the required differences or compute them lazily. A diameter edit can write radius without visiting knot data. Do not construct a dense steps × objects × fields table. Keep D's existing full-copy behavior available for authors and headless replay.

## Draw in depth

For Instructions, a 3D curve is a routed cord, hose or similar illustration. The output is a legible sequence of poses. This scope does not require a cable simulator, manufacturing bend analysis, a new surface modeler or a geometry kernel.

### Reference interactions worth learning

| Reference | Specific interaction | Decision for Ply Pilot |
|---|---|---|
| [Blender Curve Pen](https://docs.blender.org/manual/en/4.5/modeling/curves/tools/pen.html) | Drag a span to reshape it while its anchors stay put. Ctrl-click inserts. Dragging from a new point can also set a tangent. | Keep the existing span gesture. Add a visible preview of which handles will change. Offer click-drag for a directed end only if an ordinary click remains easy. |
| [Blick clip envelopes](https://blickeditor.com/documentation) | Hover lights one interval. Dragging it moves the adjacent keyframes. | Light the rope segment and the two controlling handles together. Use the same hit result for the ensuing press. |
| [Rhino Elevator](https://docs.mcneel.com/rhino/8/help/en-us/user_interface/accurate_modeling.htm) | Ctrl-pick establishes a base point. A tracking line shows motion normal to the construction plane. Other views reveal the result. | Show the base, signed distance and a side projection during depth edits. Keep Ply Pilot's existing Ctrl timing. |
| [Houdini Curve](https://www.sidefx.com/docs/houdini/nodes/sop/curve-.html) and [Draw Curve](https://www.sidefx.com/docs/houdini/nodes/sop/drawcurve.html) | Curve places points on a construction plane and allows temporary detachment. Draw Curve distinguishes drawing-time projection, ray recasting and following initial surface coordinates. | Name the space a free point is in. Keep today’s positional snaps. Following a moving panel would be a separate data contract. |
| [Onshape Select Other](https://cad.onshape.com/help/Content/Home/select_other.htm) | Hover, press grave accent, cycle forward or backward with Shift, Enter to accept the highlighted entity. | Offer a bound **Next target** for overlapping rims and handles. Only cycle real candidates. Avoid a global X-ray change. |
| [SOLIDWORKS Routing](https://help.solidworks.com/2023/english/SolidWorks/sldpiping/t_routing_through_clips.htm) and [Inventor harness points](https://help.autodesk.com/cloudhelp/2026/ENU/Inventor-Help/files/GUID-85AF4B2D-CE53-4D17-B462-C41715E064FA.htm) | A segment can be routed through selected clips. Inventor lets the author add a grounded point to reshape a wire and redefine its location. | Allow a guide to be added while extending or deliberately revising a span. Make replacement of existing slack explicit. |
| [ILoveSketch](https://www.dgp.toronto.edu/~shbae/pdfs/Bae_Bala_Sing_2008_ILoveSketch.pdf#page=1), [JustDrawIt](https://web.engr.oregonstate.edu/~grimmc/content/papers/sbim2012jdi/sbim2012jdi.pdf#page=4) and [Cohen et al.](https://jcohen.name/papers/Cohen_Interface_1999.pdf#page=1) | Sketch planes or another view supply missing depth. JustDrawIt uses view-direction dragging and projected shadows. Cohen's system uses a second drawn projection to determine shape. | A small side view can reveal hidden depth before the user orbits. First test it as feedback only. ILoveSketch's professional evaluation involved one designer. These are technique precedents. |

### Four separate decisions inside a “draw rope” gesture

**Where is the point?** [Current placement](../src/rope.odin#L338) looks for a projected circular edge on a picked face, with a same-occurrence fallback on cylindrical faces. It samples 32 intervals with an initial screen-distance bound of 10. The winning center comes from model geometry in the step pose. Free initial placement uses the camera target plane. A cursor moving a few pixels off a rim can therefore move substantially in depth. Display **Rim · panel B7 · fixed point** or **Free · view plane** at the cursor. Show a short perpendicular witness from the proposed point to its base. Use a hollow marker and no acceptance on an unresolved pick. One consistent candidate must drive highlight, label, preview and click.

**Which side?** Start with the current command, Space → Add 3D rope. Today the operator clicks the entrance, presses E, orbits to expose the exit, clicks the other rim, then sets the two inward handles to V → V separately. Right-drag can orbit mid-edit. The proposed **Through hole** option, available in Add or E, previews two center markers, a connecting segment, a direction and the distance. Flip swaps entry and exit. Confirm creates both points with just the two handles inside the bore set to Vector. Preserve the exterior handle types. If the current endpoint is already the entry, reuse it. Leave the exit selected so E continues naturally. Esc restores the exact pre-operation curve, selection and history.

A paired pick is allowed only for a uniquely established through opening on the same occurrence. Prefer shared cylindrical wall topology and two corresponding inner boundary rims. Compare axis, centerline, radius and nonzero separation in the displayed pose with model tolerances. Two coaxial circles alone could be stacked panels or a boss. Reject a blind hole, counterbore, ambiguous split wall, nonuniform distortion or uncertain interior. Fall back to **Pick exit** and let the user choose the second rim. Call that a straight segment between picks. Avoid a claim of physical clearance. A cheaper first trial is two explicit rim picks plus automatic inward Vector handles, with no pairing search at all.

**How does it bend?** Keep a distinction between laying out the route and refining it. In Auto, hover the middle to highlight the span. Drag to introduce slack while endpoints remain fixed. Keep bore handles collinear. If a proposed edit would break the straight section, show the affected section explicitly. A shape-preserving split is Ctrl at click. Depth change is Ctrl after movement begins. The [press and drag code](../src/instruction_details.odin#L487) already waits for drag intent. Echo **Insert point** before a chorded click and **Depth +12 mm** while constrained. Freeze the depth direction at engagement and rebase at each modifier transition to prevent a jump. A tiny side projection aligned to the bore or a reference face can reveal a hidden kink. Disappear on release. A temporary dashed overlay is editor feedback. Published X-ray stays an explicit property.

A second common task is running a cord over a pulley. Pick guide points on the approach, crown and departure. Preview a tangent as the user drags a new point. When a circular feature defines the pulley, the center is a poor waypoint for the wrap. Distinguish **Center** from **Point on rim**. Let the author choose the near or far arc and see the approximation. Defer automatic wraps. A cubic through three points cannot guarantee contact or clearance, and a display Bézier should never be presented as an exact manufacturing arc.

**How much should print?** The [Inspector already exposes Geometry Start and End](../src/instructions.odin#L2195). Use them directly. In Object mode, select one rope and choose **Set visible end**. Show the full route as a faint construction line and a solid published segment. Drag a cap along the projected path. Snap to knots and entry or exit points. At crossings follow the current span and its neighbors until the author explicitly chooses another branch. Show the candidate in a side projection. Keep numeric input. Enter confirms, Esc drops the preview. No invisible span should become selectable outside this explicit edit or spline Edit.

Create the route once in the finished frame. Duplicate or prepend as appropriate. Set the earlier frame's tip to entry, the next to exit, then pull farther along the exterior span. The same data can express both reverse authoring and forward instruction reading. Offer a later **Stage at selected knots** action only if repeated cap editing is measured as a bottleneck. Preserve deliberately different slack by keeping each step independent. A changing path is a different task from revealing a fixed path.

### A reproducible defect in the current interaction

A Ctrl-click split in [the spline editor](../src/instruction_details.odin#L525) uses [exact cubic subdivision](../src/rope.odin#L187). [The trim range](../src/rope.odin#L46) divides the percentage equally among spans, regardless of length. [Inserting a knot](../src/rope.odin#L280) changes the span count while keeping the old percentage. Consequently the full shape can be identical and the illustrated tip can move.

I reproduced this in an optimized native test. The synthetic cord runs along x, with knots at −60, 0, 18 and 78 mm. Its middle span is straight and linearly parameterized. The two faces stand for an 18 mm panel. The test reads the final cubic's endpoint from [the saved render payload](../src/instruction_details.odin#L211). The interactive illustration bends the exterior spans for clarity and keeps the bore identical.

| Operation | Spans | Geometry End | Native endpoint x |
|---|---:|---:|---:|
| Show up to exit | 3 | 66.6666667% | 17.999998 mm |
| Split first span at 0.5 | 4 | unchanged | 11.999998 mm |
| Manually correct the end | 4 | 75% | 18.000000 mm |

**Why six millimeters?** Two thirds of three spans ends exactly after span two. Two thirds of four spans ends two thirds of the way along the third span, now the bore. Twelve of eighteen millimeters are shown. The 6 mm discrepancy is independent of drawing scale.

**Small fix to test.** Map both trim boundaries through the known subdivision. Let `n` be the old span count, `i` the zero-based split span, `s` its local split parameter strictly between 0 and 1, and `p` the original visible boundary in percent. Convert stored end removal to the visible end before mapping it.

```text
u = n * p / 100
if u <= i          v = u
else if u >= i+1   v = u+1
else if u <= i+s   v = i + (u-i)/s
else               v = i + 1 + (u-i-s)/(1-s)
new_percent = 100 * v / (n+1)
```

Use the actual split parameter accepted by the command. Map the interval in the same command that writes the knots, keep an empty interval empty and preserve exact ends. Verify both sides of the seam on a closed curve. A stored 0–100% range stays full. The mapping requires no arc-length table, new identifiers, additional history entry or file conversion. Only use it for exact splits. A fitted dissolve, deletion, closing a path or a new path copied from another step may change the actual geometry and needs a different decision.

For comparison, [Blender Trim Curve](https://docs.blender.org/manual/en/5.1/modeling/geometry_nodes/curve/operations/trim_curve.html) supports factor and length inputs. Physical length is useful if someone asks to pull out 50 mm. That would need length evaluation and inversion. Relabel today's control **Visible end · % of spans** and use spatial snapping first. Avoid silently reinterpreting percentages in existing projects.

## What to build first

Order reflects the risk of changing published content and the effort to learn whether an interaction helps. These are recommendations. Application behavior is unchanged.

| Order | Deliverable | Gate before expanding |
|---|---|---|
| 1 | Preserve both trim boundaries on exact insertion. Show camera and copy destinations and correct the camera help. | The 18 mm witness stays at the exit after a split. The displayed destination IDs agree with writes, including an unselected active step. |
| 2 | Add mixed diameter editing and **Copy rope diameter** as one complete field operation. Preview exceptions and changed counts. | The example's three stages survive. No knots copied for diameter. Repeat is a no-op. Then extend to common appearance fields. |
| 3 | Compare adjacent steps through a fixed camera and offer a separate printed comparison. Use the same difference information for bulk preview. | Authors can find an omitted peg despite a camera change and return to their exact previous editing context. |
| 4 | Add **Set visible end** and **Through hole** with two explicit picks and Vector handles. | Authors produce entry, exit and final frames, review the far side and correct a pick without redrawing. Try automatic pairing only after measuring missed picks. |
| 5 | Trial **Introduce in step**, **Prepend without selection** and one-time insertion arrows. | Keep only operations that reduce repairs across a whole manual. Track stale arrows, displaced callouts and wrong cutouts. |

### Keep the implementation small

Reuse [saved overrides and effects](../src/instruction_propagation.odin#L76) for both “what changed since the previous step?” and “what would this copy change?” The former compares two saved values. The latter compares a saved value with a proposed one. Use the same field comparisons where they mean the same thing, including orientation equivalence, absent/default effects and actual identity. Keep sheet accounting in its existing first-use logic. Keep rope picking and cubic evaluation in the existing 3D path. One comparison helper and a few typed commands are enough to test the idea.

Do not make inspection a saved edit. A comparison reads existing frames. A proposed edit holds only transient inputs and affected results. Confirm through one headless-capable command, cancel on Esc or focus loss, and create one undo entry only on a change. A preview must never leak into export or a save snapshot. Keep the Inspector property-only. Preserve 1 / 2 for step review outside spline Edit and for selection filters inside it. Leave right-drag orbit available during placement. Use palette actions before allocating more single-letter bindings.

## Test protocol

### What I checked

A temporary copy of the working tree's Odin sources was compiled with `-o:speed`, single-threaded tests and memory tracking. Five tests passed, including [copy workflow and splines](../src/tests_instruction_copy.odin), [rope controls](../src/tests_integration.odin#L4488), [camera group](../src/tests.odin#L4919) and the added observation below. The probe deliberately asserts today's behavior, including the unwanted shift. Turn that assertion around when implementing the correction. No production source or existing test was edited.

To reproduce the native observation with the [scenario harness](../src/tests_instruction_copy.odin#L207), load sample `cabinet_v1`, switch to Instructions, and issue these commands. Read the last `[3].x` in `instr_tile(a,0,{}).effects.ropes` at each checkpoint. The radius command takes half the displayed diameter.

```text
instr New_Step
instr Rope
instr Rope_Point 0 -60 0 0
instr Rope_Point 1 -40 0 0
instr Rope_Point 2 -20 0 0
instr Rope_Point 3 0 0 0
instr Knot 3
instr Extrude 18 0 0
instr Extrude 78 0 0
instr Rope_Point 6 66.6666667 0 0
```

Read the tip, run `instr Insert_Knot 0 0.5`, read it again, then run `instr Rope_Point 6 75 0 0`. After checking the corrected tip, run the following commands.

```text
instr Toggle_Rope_Edit
instr Duplicate
instr Select_Rope 1
instr Rope_Point 6 100 0 0
instr Rope_Point 4 3 0 0
instr Copy_Backward
```

Check the first frame again, then undo once. Duplicate the active frame, clear the canvas selection, select only step 1 with `instr Select 1`, verify step 3 is active, orbit the working camera and commit it. Only frames 1 and 3 changed camera. The illustration's midpoint remapping was also checked at all 301 slider positions. This is geometry and command evidence. The new scenario was not assessed with printed output, timed author sessions or a reader study. No full build or whole-suite claim is made.

### Next correctness checks

- **Shape and published range.** Test non-midpoint splits before, inside and after the revealed region, a split exactly at a cut, reversed editing direction, zero and full ranges, a closing span and both boundaries inside one span. Compare sampled geometry, object picking, rendered pixels, PDF and PNG output before and after, undo and reopen. The editor can show handles where the reader should see nothing.
- **Scope.** Try disjoint recipients, source selected twice through different gestures, active outside selection, active detail, no recipients, missing and hidden ropes, different knot counts, a moved panel, cleared color, intentional highlights, an already matching value and a legacy manual. Compare untouched fields, including roles of ghost visibility versus motion ghosts. Undo once, redo, save and reload.
- **Story.** Reorder across a locked page with tied linked IDs. Include a ghost, an occluded piece, a detail and a first use outside the camera. Verify reading order, first-use sheet assignments, custom numbers, warning jumps, labels and exported pages separately.
- **Geometry.** Try stacked panels, a split cylinder, a blind recess, an off-axis approach, overlapping projected spans, a pulley and a heavily foreshortened hole. Orbit mid-pick, let go of Ctrl halfway through a depth drag and cancel on focus loss. The hovered identity and confirmed point must agree.

### Test the author and the reader separately

Give experienced instruction authors two matched assemblies and counterbalance current versus proposed interactions. Start with a short uncoached attempt, then repeat after teaching the shortcuts. Record the first wrong action, eventual result, repair time and how often people leave their working view. Count an operation as successful only if the entire manual still satisfies the intended constraints.

| Task | What to observe |
|---|---|
| Split a shelf installation into two stages and move one peg earlier | Order errors, unnecessary camera resets, incorrect cutout or stale callout |
| Correct the thickness of one cord across a long manual | Wrong recipients, altered tips or slack, skipped matches, time spent verifying |
| Route through a panel, over a pulley and back through another panel | Wrong-depth picks, extra orbits, handle repairs, unintended movement inside a bore |
| Find a missing fastener after a camera change | Whether the author can distinguish a hidden part from a cropped one without overwriting a camera |

Then give fresh readers the exported pages without editor overlays. Ask them to point to the entrance, exit, pull direction and stopping point, identify the next part and orient it. Record first-attempt correctness, requests for help and backtracking. Compare with the baseline manual at the same physical scale. A faster authoring interaction that increases reader errors needs revision.

For performance, extend [the existing optimized instruction profiles](../src/tests_instruction_profile.odin#L245). Replay the same local tasks on small and large assemblies up to 200,000 items. Separate the first pick, continuous hover, preview, commit, undo and redraw. Count unrelated occurrences visited, knots copied, tiles rebuilt, upload bytes and idle work. Report median and tail frame time against the project's 144 Hz and under-4-ms frame targets. Keep those measurements separate from correctness. In particular, [rope storage](../src/rope.odin#L96) can shift following knot ranges after insertion, and [full propagation](../src/instruction_propagation.odin#L160) can repack knots after a length change. A scalar edit has no geometric reason to pay either cost. Measure before introducing another index, cache, thread or data representation.
