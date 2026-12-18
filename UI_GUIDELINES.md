# PlyPilot UI guidelines

Keep the right hand on the mouse and the model visible. A user should be able to select a part in 3D, send it to Arrange, position it on a sheet and export it without arranging tool windows first.

## Workspace

- **Arrange Studio** starts with Outliner, 3D, Arrange and Inspector. Use those names in UI text. The internal view kinds remain `Design_Space` and `Vector_Space`. The Outliner describes hierarchy and placement. The Inspector shows and edits properties of the selection.
- **Instructions Studio** has its own pane layout. Keep steps, annotations and views on a continuous canvas. Pages and sheets are spatial hosts. Moving outside a page must preserve the object.
- **3D** shows source geometry and visibility. **Arrange** contains placed parts, sheets, labels and free artwork. Component effects, holes, tabs and slots follow the definition across copies. Placement and rotation belong to each copy.
- **Diff Solver** owns conflict resolution. The Outliner shows a pending removal once, under its surviving parent or at the root. Keep the previous geometry available during review. Avoid blanket synchronization that discards unresolved placements.
- Use tiled panes with borderless tabs and pixel-snapped gutters. Preserve the alternating-axis split tree, minimum sizes and focused leaf. Dragging a tab and keyboard insertion use the same dock targets. Keep the title area available for dragging the window. Put actions in context instead of expanding the title bar.

## Keyboard contract

Use physical left-hand keys for new primary shortcuts. Keep compatibility aliases out of hints. A space between keys means a sequence. A plus sign means a simultaneous combination.

| Task | Primary input |
| --- | --- |
| Switch to Arrange or Instructions | Ctrl+1 or Ctrl+2 |
| New, open, save, save as | Ctrl+G, Ctrl+R, Ctrl+S, Ctrl+Shift+S |
| Undo, redo | Ctrl+Z, Ctrl+Shift+Z |
| Commands, add tab, close tab | Space, Ctrl+T, Ctrl+W |
| Choose a result, insert a split | Ctrl+Space, Ctrl+Shift+Space in Add Tab |
| Move through search results | Alt+W or Alt+S |
| Place a split | W up, A left, S down, D right. Space adds a tab. Esc cancels. |
| Cycle tabs | Ctrl+Tab, with Shift for reverse |
| Cycle panes | Ctrl+E in Arrange or Tab in Instructions, with Shift for reverse |
| Focus a neighboring pane in Arrange | Ctrl+Alt with W, A, S or D |
| Search or maximize the focused pane | Ctrl+F or Ctrl+Shift+F |
| Reduce or increase UI font size | Ctrl+Shift+1 or Ctrl+Shift+2 |
| Previous or next conflict | Alt+A or Alt+D during a diff |
| Frame selection, Eagle Eye | Shift+F, hold Z |
| Send selected 3D parts to Arrange, toggle visibility | F, Shift+E |
| Choose the face that lies down in 3D or Arrange. Scores appear on the opposite side. | Space → Select Flat Face, click the face, Enter to finish or Esc to cancel |
| Edit or return to Normal | Tab over Arrange |
| Move, rotate, space or scale, align | G, R, S, A |
| Duplicate, add attached label, delete | Shift+D, Shift+B, X |
| Pattern, increase or decrease count | T, G or V while patterning |

Route native text editing, search, palette and pane placement before studio hotkeys. Preserve typed characters, Backspace, arrows, Enter and Esc across keyboard layouts. Enter commits single-line text. Ctrl+Enter commits a multiline label. Ctrl+Space provides a left-hand commit. Keep ordinary spaces available inside text.

## Prefixes and tools

Show choices in the existing status bar for the duration of the prefix. Clear them on selection, invalid input, Esc, pointer cancellation or focus loss. A pending Q must preserve the previous tool, selection and edit targets. Do not add floating shortcut guides or repeat the same value on the canvas and status bar.

| Context | Prefix | Choices |
| --- | --- | --- |
| Arrange | Q | W line, G rectangle, E pen, C circle, A arc, T trim, X extend, S offset, R mirror, F profile, B text, V nodes, Shift+C contours |
| Arrange | Shift+G | C components, S sheets, T text, V nodes, A everything |
| Normal visibility | V | E isolate selection, A show all, F unlaid, D laid, S toggle 3D scores and filled engravings |
| Instructions visibility | V | E isolate, A show all, D hide, S show, G ghost, R reset, T show assembly |
| Instructions selection | Shift+G | C same component, T same plate thickness, S same sheet, V invert, A select visible |
| Instructions camera | C | A orientation, S framing, D full camera, F frame, R reset roll, 1–5 presets |

In Arrange, Shift+1 selects Hybrid (Normal), Shift+2 selects Artwork (Edit), and Shift+3 selects Part. Part mode dims artwork and excludes it from selection. Tab still toggles Edit.

Use one Edit mode for paths, nodes and warp sources. Filter keys follow command order from 1 through 5 — Auto, Anchors, Handles, Segments, Paths. V returns to automatic picking in Edit.

Tap G, R, S or A to stay in the operation. Hold for at least 250 ms to confirm on release. LMB confirms and RMB or Esc cancels. X and V constrain horizontal and vertical movement. In Normal, rotation steps by 15° and Shift frees it. In Edit, rotation is free and Shift steps by 15°. Preserve pan, zoom and Eagle Eye during operations. Navigation must never commit geometry.

In Instructions, G moves, R rotates, A aligns and S scales the illustration or selected parts. Shift+S adjusts spacing. Step transforms leave the source model unchanged. Repeat X, V or Z for local axes and press again to release. Shift with an axis excludes it during move or scale. Alt+G, Alt+R and Alt+S reset position, rotation and scale independently. Use X and V for horizontal and vertical constraints, plus Z in Step 3D. Shift snaps rotation to 15° and translation to millimeters. Type an expression for exact values. Space confirms. Use 1 and 2 for previous and next, Shift to extend, 3 for the active view only and Shift+3 for its siblings.

In either 3D viewport, two fingers orbit around world Z and the view’s horizontal axis. Shift pans and Ctrl zooms. Three fingers pan when the touchpad reports individual contacts. Leave Windows gesture assignments unchanged. Windows Precision Touchpads use Direct Manipulation for two-finger motion and separate pinch zoom. Check that lifting fingers after a pan does not rotate the view and a diagonal swipe preserves distance. In Auto mode, vertical wheel messages zoom unless Windows identifies a touchpad. Untagged horizontal wheel messages do not orbit. For wheel-only drivers, the palette offers Touchpad and Mouse overrides. Mouse mode disables native gestures. Canvas navigation stays independent.

Plywood color applies only to the veneers. Keep layered edges natural in Step 3D, Canvas and PDF.

In Instructions, Shift+E captures a new numbered step. T adds an independent sibling view or starts a step from Assembly. V T returns to the full assembly. Neither creation command requires a selection or visible parts. The dedicated Instructions Outliner controls occurrence visibility independently of Arrange. Step 3D shows the whole viewport with a subtle square composition guide for new views. Canvas illustrations have transparent backgrounds.

G then F constrains movement to a plate normal. F cycles directions and Shift+F toggles individual normals. Ctrl+A selects visible parts over Step 3D, Ctrl+Shift+A inverts that selection and Alt+A clears it. V E hides unselected parts. V A shows all. G then N (or D) picks a face and locks motion to its normal.

While drawing or moving any Arrange selection in Normal or Edit, hold Shift to project the pointer onto the nearest 45° direction. Recompute the direction as the pointer moves. Move uses the grab point and applies one delta to the whole selection, including duplicate placement, nodes and warp controls. Explicit X or V locks take priority. Show four faint lines through the anchor inside the canvas only while constrained. Geometry snaps must stay on the chosen ray. Ctrl bypasses geometry snapping independently.

Line and Pen use the last node. Press to fix a Pen node, then hold or release Shift independently during the handle drag. Circle and Arc use the center for radius and sweep, the first endpoint for a diameter, or the last placed point for three-point construction. Mirror locks its axis from the first point. Shift makes rectangles square. For a three-point rectangle it locks the first edge direction, then matches the height to the edge length.

## Inspector and palette

- Keep the Inspector property-only in both studios. A field belongs here when it displays or edits a value such as position, size, layer, material, effect radius or offset distance. Keep operation buttons, tool selectors, selection filters and shortcut guides out of this pane.
- Put commands in the Space palette and on shortcuts. Filter by studio, selection and tool. Align, Combine Paths, Warp, Send Flat, detection, visibility and effect management belong here. Show body name and plate analysis in the Inspector. Leave it empty when there are no properties to show.
- Count connected paths only when needed by the palette. A rectangle has four segments and one path. Preserve single-path Close and Break Apart. Keep bound artwork and live warp output out of destructive combinations.
- Keep Add Tab as the view catalog. Mouse and keyboard activation must produce the same command and leave a newly opened palette active. Keep the selected result visible beyond the first page.
- Edit slot and tab membership by clicking the property, then picking geometry in Arrange. Press R in that mode to restore automatic assignments or Esc to leave.
- Pair X/Y and width/height. Numeric fields are transparent at rest, scrub horizontally and select the value on click. Seed multi-target edits with `$`. Evaluate `$*2+1cm` separately for every original. Use the shared expression parser for arithmetic, functions and mm, cm, in or inch quotes. Reject invalid, nonfinite and out-of-range results before committing any target.
- Preview against committed values. Cancel restores the original and commit creates one document undo entry. Offset distance is tool state. Zero means automatic distance from the cursor. Preserve the last canvas point while editing the distance in the Inspector.

## Rendering and verification

Use the shared UI theme for dark surfaces, white text, muted secondary labels and semantic state colors. Avoid local RGBA literals for widgets, permanent input fills, decorative borders and ASCII substitutes for icons. Use readable action names where no icon exists. Keep corner rounding at most 2 px. Convey errors and changes through text or symbols as well as color.

Build each widget with a stable `###` key and the existing UI box, signal and layout helpers. Measure interaction against the previous frame, solve X then Y, and round final coordinates. Keep per-quad clipping and one UI draw. Use frame scratch and cache expensive selection summaries by revision. Keep disk access, parsing, tessellation and export off the UI thread.

Every document change goes through a headless command. Test both studios, text focus, cancelled prefixes, mixed selection, undo and invalid expressions. Exercise small and retained scenes and check narrow panes. Run `build.bat` and inspect current scenario files under `build/out/`. Preserve the alignment golden export path. See [AGENTS.md](AGENTS.md) for the build and memory requirements.
