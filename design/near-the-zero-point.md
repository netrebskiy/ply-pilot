# Near the zero point in a professional editor

Research for Ply Pilot · 22 December 2026

**A strong interaction foundation lets several useful actions fall out of one decision.** Consider snapping a panel to a hole. Once the editor has the source point and target point, it already knows how far to move, what to draw, what to print beside the cursor and what to commit. Asking the operator to type that distance again wastes their work. Calculating it independently in each of four places creates opportunities for disagreement.

That is my application of Ryan Fleury's idea. [Try the small rail experiment](zero-point.html), or jump to the [Ply Pilot changes](#what-to-change-in-ply-pilot).

## What Fleury actually says

Fleury published [Near The Zero Point](https://www.dgtlgrove.com/p/near-the-zero-point) on 5 August 2026. In the accompanying note he points to retro development and the demoscene as evidence that powerful, resilient results can lie surprisingly close to the starting point. Adding code indefinitely is a poor strategy for finding them. He presents this as an idea he still intends to develop more rigorously.

The public page exposed his written introduction. I could not verify the full spoken transcript. The interpretation below draws on his published writing and the public RAD Debugger implementation. The interaction recommendations are mine.

I read the zero point as the starting position before we have committed to a particular solution. Hold the required result fixed. Look at how much machinery we actually need to deliver it. A shorter implementation that loses precision, legibility, keyboard access or recovery has changed the problem. A slightly longer one that removes the need to synchronize three independent states may bring the design closer to that starting point.

This is distinct from zero latency, zero clicks and a visually empty workspace. Those are different design questions. A tiny toolbar can hide a huge amount of duplicated behavior. A dense debugger can expose many views of one value economically.

### Four ideas that make that interpretation useful

| Evidence from Fleury | Question for a design review |
| --- | --- |
| [The Interaction Medium](https://www.dgtlgrove.com/p/ui-part-1-the-interaction-medium) frames UI as communication. He considers how much of the user's input conveys useful information, the user's time and the program's time. A pointer over a checkbox already communicates the target. | Which part of the request did the pointer, selection or current view already supply? |
| [Emergence and Composition](https://www.dgtlgrove.com/p/emergence-and-composition) shows how an arena and a free list can produce the behavior of a pool allocator. The effect users perceive can arise from smaller operations. | Which apparently different tools produce the same kind of result? |
| [Upstream & Downstream](https://www.dgtlgrove.com/p/upstream-and-downstream) distinguishes state that causes a change from state that merely repeats its consequences. He also explains when retained state is necessary. | If the source changes, how many copies of the answer do we have to repair? |
| [The Codepath Combinatoric Explosion](https://www.dgtlgrove.com/p/the-codepath-combinatoric-explosion) examines the possibilities a maintainer must account for, including combinations hidden behind simple-looking calls. | Can the program represent an impossible state, such as one visible match with a zero count? |

**A useful deletion test.** Remove one piece of state on paper. If every visible outcome can still be derived cheaply and unambiguously, it was probably redundant. If cancel now cannot restore the camera, the original camera was essential. If recomputation now traverses 200,000 unrelated curves per keystroke, the proposal needs another pass.

## Concrete foundations in RAD Debugger

**Press, release and click mean different things.** In the [signal definitions](https://github.com/EpicGames/raddebugger/blob/master/src/ui/ui_core.h#L455-L501) and [event handling](https://github.com/EpicGames/raddebugger/blob/master/src/ui/ui_core.c#L2820-L2898), a press establishes ownership. Releasing inside that same control emits release and click. Releasing outside emits release alone. The keyboard can activate the focused control without pretending the mouse moved. A button can use click. A drag needs ownership and release. Neither needs its own window-message loop. Ply Pilot already has [much of this distinction](../src/ui.odin#L1021).

**A text field has one underlying edit.** In [RAD's line editor](https://github.com/EpicGames/raddebugger/blob/master/src/ui/ui_basic_widgets.c#L230-L326), a range and replacement text describe the content change. Insertion replaces an empty range. Deletion replaces a range with empty text. Typing over selection replaces a nonempty range. Cursor and selection endpoints remain explicit. Double-click or keyboard activation can begin editing with the existing content selected. This is a practical companion to [Fleury's text-input article](https://www.dgtlgrove.com/p/ui-bonus-1-simple-single-line-text).

**A value can answer several questions.** Fleury describes [visualization as a central debugger concern](https://www.dgtlgrove.com/p/cracking-the-code-realtime-debugger). RAD's [release history](https://github.com/EpicGames/raddebugger/blob/master/CHANGELOG.md) documents inline automatic expressions, jumping from a watch to memory and a distinct display for unmapped bytes. The last detail matters. An unavailable value displayed as zero makes a plausible false claim. In Ply Pilot, a missing projection should never look like a valid empty cut.

## How other professional tools make small operations powerful

These are documented interactions. I found no evidence that the developers below were following Fleury's terminology. Their behavior is useful for comparison.

| Application | Specific interaction | What can be reused in Ply Pilot |
| --- | --- | --- |
| [Blender](https://docs.blender.org/manual/en/5.2/modeling/transform/modal_map.html) | During a transform, B changes the snap base. With snapping active, A marks highlighted targets and multiple marks contribute their average. | A midpoint can supply a target to the existing move. There is no need for a separate “move to midpoint” workflow. Preserve Ply Pilot's C and Q bindings. |
| [Blender numeric input](https://docs.blender.org/manual/en/5.2/scene_layout/object/editing/transform/control/numeric_input.html) | The user can move from pointer to numbers and work back through deletion to pointer control. Tab steps through components. | Keep the in-progress move alive while the user changes how its distance is specified. |
| [Blick](https://blickeditor.com/documentation) | Drag a clip edge to trim. Hold R to stretch time or A to ripple. A visible indicator and mouse hints change while the key is down. [Range selection](https://blickeditor.com/changelog) shows linked tracks before dragging. | The edge already identifies the object and side. A held key supplies the operation. Show the affected set before the press. |
| [File Pilot](https://filepilot.tech/starlog) | Version 0.8.1 added dragging across checkboxes and deliberate empty space to start a selection rectangle. [0.8.3](https://filepilot.tech/starlog/2026-08-14-v0.8.3) fixed refresh and deletion moving focus away. | Empty space is a usable target. A row's identity should survive background updates. For a checkbox sweep, set every crossed row to the first row's new value so reversing the drag is harmless. |
| [Onshape](https://cad.onshape.com/help/Content/Home/select_other.htm?Highlight=select+other) | Hover a stack of obscured geometry, cycle candidates forward or backward, press Enter. | Retain the viewing angle and the original pick location while resolving ambiguity. Reuse the candidate highlight. |
| [Fusion](https://help.autodesk.com/cloudhelp/ENU/Fusion-Model/files/SLD-SELECT-OBJECTS.htm) | Press and hold to see overlapping objects ordered by depth or by parent hierarchy. | “Behind this face” and “the component containing this face” answer different questions. Keep the order explicit. |
| [Rhino](https://docs.mcneel.com/rhino/8/help/en-us/commands/gumball.htm) | Tap Alt during a drag to make a copy. Tap it again to resume moving the original. | A change of intent can preserve the displacement. A latched modifier needs a persistent cue. A held modifier ends on release. |
| [Figma](https://help.figma.com/hc/en-us/articles/360040449873-Select-layers-and-objects) | Hovering a layer in the list locates it on the canvas. | Let a list entry point at geometry without changing selection or camera. Use the same behavior for a failed cut or misplaced callout. |

## What to change in Ply Pilot

The [previous audit](ux-audit.md) contains the cabinet replay and captures. These proposals narrow the implementation work by identifying what can be shared or removed. They are recommendations, not changes to the native app.

### 1. One displacement through the whole edit

Ply Pilot already [reduces a snap to a translation](../src/commands.odin#L1198). The [canvas](../src/canvas.odin#L376) can resolve a typed distance. In the audit, keyboard characters were [discarded](../src/interaction.odin#L2571) before [Arrange's transform handler](../src/interaction.odin#L2677). Start there. Keep the existing parser and command.

| Moment | What the user should see | State that matters |
| --- | --- | --- |
| Press G over a selected rail | Rail highlighted, zero displacement, scope “this copy” | Moving placements, starting pose, grabbed point |
| Move 30 px at 2 px/mm | A 15 mm preview, including the axis when constrained | Current pointer in document coordinates |
| Press X and type 12.5 | The number being edited and exactly 12.5 mm along X | Text plus axis takes precedence over pointer movement |
| Type an incomplete minus sign | Visible incomplete entry. Acceptance blocked. | Invalid input is distinct from zero and from no input |
| Erase the entry | Pointer control resumes without restarting G | Original grab survives the change of input |
| Pick a base and destination with C | Both locations and the resulting displacement | Target minus base, in document millimeters |
| Accept or cancel | The displayed edit commits once, or the starting pose returns | One command or no command. One undo restores one edit |

In the [interactive experiment](zero-point.html), start at X 0, preview the 12.5 stop and cancel. Type 12.5 and accept. Now pick the 30 stop. The required move is **17.5 mm**. The distinction between an absolute target and a relative distance is visible. Dragging uses the same preview. The experiment isolates one axis and uses four decimal places for demonstration. Keep the native editor's full precision.

### 2. Let the actual command describe its reach

For the same two linked placements, rotation affects one pose and [flipping affects the group](../src/commands.odin#L675). Put the resulting scope in the palette row and preview. Derive that information from the target used by execution. A generic selection count cannot answer both questions.

Expose G, R and T through the same start behavior used by the keyboard. Prefer exact verbs and known synonyms over scattered letters. A weak match to a different edit should never silently become the default for Enter. Preserve fuzzy search for deliberate abbreviations. Test the [rotate result](ux-audit/rotate.png) with one placement selected and its sibling offscreen.

### 3. Remove contradictory answers in Find

The [Parts List](../src/panels.odin#L411) already knows which rows survive filtering. Let those rows supply the count, navigation order and accepted item. Remove the separate [zero answer](../src/main.odin#L2044). Preserve the highlighted object's identity across sorting. If the pane only filters, show a filter and omit navigation actions it cannot perform.

In 3D, save the starting view once before the first preview. Arrow keys inspect candidates. Escape restores that view. Enter selects. In Versions, selecting a result must stay separate from restoring the document. Avoid an extra confirmation dialog by giving Restore its own explicit action.

### 4. Make diagnostics point to their cause

Start with one [publication check](../src/instructions_pdf.odin#L89), such as a clipped step. Retain the failing step's stable identity and why it failed. Use those facts for the existing Export pane, a canvas outline and a headless message. On hover, identify the step. On explicit navigation, frame it. After correction, recheck it. Never use a screen rectangle saved before the user panned or reordered steps.

Apply the same reasoning to [step copying](../src/instruction_propagation.odin#L70). With step 4 open and steps 1, 2, 4 and 6 selected, the useful answer is “from 4 to 1, 2, 6”. The source is excluded. The same rule should drive the command hint, destination outlines and eventual edit. Avoid a second persistent destination selection.

### 5. Test the boundary between tapping and holding

[Ply Pilot's canvas release rule](../src/canvas.odin#L382) checks 250 ms for certain transform keys. This boundary deserves a replay. It is a source observation, not a reproduced bug. Compare otherwise identical G gestures released either side of the boundary, with and without movement, numeric input, a snap pick, key repeat and focus loss. The operator should know before release whether it will commit. Protect the existing fast hold workflow.

For temporary actions such as overview and edge alignment, show what holding the key changes. A release should end only the temporary behavior it owns. A [controlled mode-error study](https://www.billbuxton.com/ModeErrors.html) supports investigating user-maintained modes, although the experiments used text editing and pedals. It does not establish a timing threshold for CAD.

## How to test whether the design got simpler

1. **Same result through different inputs.** Compare a dragged, typed and snapped 12.5 mm translation at identical starting poses. Verify geometry, exported coordinates, unaffected siblings, cancel and one-step undo. Drive full key and text sequences through the GUI as well as headless commands.
2. **Less knowledge duplicated.** When adding a target such as the midpoint of two holes, identify which code changes. Ideally only target acquisition changes. A second move path, new export branch or separate undo behavior needs justification.
3. **Less user effort.** Observe whether users can predict affected objects before acceptance. Record wrong commits, restarts, unwanted camera moves and time to a correct result. Separate first attempts from repeat use. [Marking-menu research](https://www.research.autodesk.com/publications/user-learning-and-performance-with-marking-menus/) found experts still returned to visible guidance.
4. **Bounded machine work.** Measure local edits at 1 and 200,000 items. Count unrelated visits, copies, rebuilds and uploaded bytes alongside CPU, GPU and presentation. Keep idle sleep. The [latency study by Friston and colleagues](https://pubmed.ncbi.nlm.nih.gov/27045915/) found performance effects around 16 ms in its tasks. That value is no universal threshold. [End-to-end measurement](https://direction.bordeaux.inria.fr/~roussel/publications/2015-UIST-mouse-based-lagmeter.pdf) includes the physical input and visible result. A 4 ms work budget or a 144 Hz display alone establishes neither.

**First implementation slice.** Fix the input route, expose the effective distance and add the three-way replay. Then fix command scope and Find. Leave the panel layout and renderer alone until a specific interaction demonstrates a need to change them.
