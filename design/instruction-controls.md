# Instructions Studio

## Bringing in a Fusion assembly

**Send to Ply-Pilot** and **Export BRP0 File** share **Validate flat parts**. It starts checked and remembers your choice for the Fusion session. With validation enabled, a warning lists possible issues before export. Choose **Yes** to continue or **No** to return to Fusion. Turning validation off skips the warning and sends the same geometry.

A component with one folded sheet-metal solid and one regular solid exports as a single part. The regular solid supplies its flat pattern even when hidden. A folded part without a flat companion can still appear in 3D. Visible solids at the root, in mixed assemblies or in components with multiple solids of the same type export individually.

## Duplicate steps, ropes and canvas artwork

Select one or more ropes in Step 3D or the Outliner. With the pointer over Step 3D, press **Shift+D**, move the copies and click or press **Enter** to place them. **Esc** cancels. The copies stay selected and have independent spline controls. One **Ctrl+Z** removes the entire group. In spline Edit, **Shift+D** copies the whole rope.

On the canvas, select steps and press **Shift+D**. Move the copies together and click or press **Enter** to place them. **Esc** cancels. The copies retain their sizes and spacing, including attached callouts. They enter the sequence in reading order immediately after the last selected step. The gesture leaves the page layout unchanged. One **Ctrl+Z** removes the group.

You can include notes, arrows, marks, SVG artwork and callouts in the same selection. **Space → Duplicate step** still copies the active step using the page grid. Headless commands take horizontal and vertical offsets in millimeters, for example `instr Duplicate_Objects 3d 25 0` or `instr Duplicate_Objects canvas 10 5`.

## Rope appearance

In Object mode, clicking selects the nearest surface under the pointer. If a part covers a rope, click the rope’s row in the Outliner to select it.

Select a rope in Step 3D or the Outliner. **Fade** lightens the rope and **X-ray highlight** reveals hidden segments through the foreground. Both apply to that rope in the current step and can be combined. The same controls work while editing spline points.

Open Instructions with **Ctrl+2**. Press **Space** to search for the commands below.

## Capture the assembly in reverse

1. Arrange the cut parts on their source sheets. Open Instructions and frame the finished assembly. Press **Shift+E** to save it as the base view. It remains a normal step as earlier steps are inserted.
2. Press **Shift+E** again to create an earlier step. It becomes step 1. In this new step, select parts to remove and press **V → D**. Their first appearance moves to the later step. To capture a step immediately after the active step, press **Alt+Shift+E** or choose **Space → New step next to current**. The new step uses a free cell on the active page. If the page is full, the new step overlaps the active step with a small offset. Press **G** to move it. Existing steps and pages stay in place.
3. Repeat until you reach the starting assembly. Use **1 / 2** to review the sequence. Choose **Space → Duplicate step** to insert a copy after the active step.

Each physical part leaves its cutting sheet the first time it is visible in reading order. Explicitly ghosted parts still count. A hidden part, an unnumbered step or an unpublished assembly draft cannot introduce a part. The camera crop and occlusion have no effect. Parts keep their full color by default. In the Inspector, check **Fade** for the selected parts in the active step to make them paler.

## Open a step and copy object properties

Double-click a step to open it in Step 3D. While the canvas has a selection and helpers are visible, an outer frame marks the active step. **1 / 2** follow reading order. **Space → Activate Step** opens the first selected step in reading order.

Click to select on the canvas, Ctrl-click to toggle and Shift-click to select a range. Box selection, **Ctrl+A** and clicking blank paper also leave the active step, its camera preview and the Step 3D selection alone. Select parts and ropes together by Ctrl-clicking in Step 3D or the Outliner. Use **V → D** to hide and **V → S** to show them. Fade and X-ray apply to the whole selection. **Tab** edits the focused rope’s spline.

Ordinary object edits change only the open step. To copy their saved properties, press **D**, release it and press a second key over Step 3D or the canvas.

| Keys | Destination |
| --- | --- |
| **D → S** | Selected canvas steps only |
| **D → B** | All earlier steps in reading order |
| **D → F** | All later steps in reading order |
| **D → V** | Toggle copying visibility. The palette and shortcut hint show the current setting. |

The source is always excluded. Copying replaces poses, appearance, motion ghosts, contact marks and rope paths, including properties reset to defaults. Each destination owns its copy. Visibility stays as it was by default, and a missing rope starts hidden. Turn visibility copying on to match the source, including ghosting. Cameras, annotations and layout stay put. **Ctrl+Z** reverses one copy across all its destinations.

For example, open step 4 of eight and select two parts and a rope. Adjust Fade, then select steps 1, 2 and 6 on the canvas. Press **D → S** to update those three. Undo once, then press **D → V** and **D → F** to update steps 5–8 with visibility included.

In Arrange and Step 3D, drag right to left to select through the model. The box selects every part it intersects, including parts behind others. Explicitly hidden parts stay excluded. Drag left to right to enclose visible geometry.

## Lay out the manual

- Pages flow from top to bottom in print order with a 5 mm gap. Different paper sizes share a centerline. When you open an older manual, each page keeps its local layout. Loose items stay at their canvas coordinates.
- **Space → Add page** appends a blank page. **Space → Insert page** highlights the nearest gap, including above the first page and below the last. Click to insert and select a blank page. **Esc** or right-click cancels. **Ctrl+Z** undoes the insertion. The new page takes its paper and grid from the previous page, or the first page when inserting at the top. Page styling applies throughout the manual.
- For headless replay, use `instr Add_Page` to append or `instr Insert_Page 3` to make the new page number 3. Existing pages from 3 onward move down.
- Reverse capture starts with three columns and two rows. It fills the bottom row from right to left, then the top row from right to left. A full or locked page gets a new page before it. Custom layouts keep their placements. **Shift+F** over the canvas fits the layout.
- Click an item to select it, Ctrl-click to toggle, or drag a box. Drag right to enclose items and left to include intersecting items. Shift adds and Ctrl subtracts during a box selection. Click a page header or edge to select the page. In Object mode, press **Esc** over the canvas or click blank paper to deselect everything, including steps. The current step stays open in 3D. During a gesture, **Esc** cancels the gesture first.
- Dragging a selected item leaves it in place. Press **G** to move the selection. While moving, hold **D** near the left or right edge of a step to preview insertion before or after it. Click to confirm while holding **D**. Release **D** first to move without reordering. **Esc** cancels. **Ctrl+Z** restores placement and sequence together.
- During **G**, hold **Shift** for direction guides. Press **X** or **V** to constrain the axis, **Q** to move from the selection midpoint or **C** to snap a selected point to a destination. Hold **R** to rotate at the current position and release it to resume moving. Confirm once to keep both changes. **F** turns the selection 180°. Page positions are automatic.
- **R** rotates a single arrow around the center of its current curve bounds. Multiple items share a pivot at the center of the selection bounds. Use **R → C** for a custom pivot. Rotation snaps to 15° increments by default. Hold **Shift** for free rotation. Hold **A** near an artwork edge to straighten it. For arrows, aim near the line from tail to tip.
- **A** aligns two or more items. Move toward an edge, or hold **E** or **Shift** for center alignment. Check the dashed reference box and highlighted line before confirming. **S** scales and **Shift+S** changes spacing.
- For plain, repeat and completed boxes, **S** resizes the frame while preserving the printed border, fade and corner mark. Use **X** for width or **V** for height. The Inspector’s **Scale (%)** also scales the artwork on the frame.
- Select a box and press **Tab** or **Shift+2** to edit it. Drag a square corner to resize both dimensions or a round midpoint to move one edge. The opposite side stays fixed even on rotated boxes. **Esc** cancels a drag. Each release inside the canvas records one change and keeps the handles available. **Tab** exits Edit with the box selected.
- Canvas helpers start hidden. Press **Backtick** (`` ` ``) over the Instructions canvas or choose **Space → Toggle canvas helpers** to show or hide page headings, page and step outlines, and dashed reading-order arrows. Selection outlines and editing handles remain available. Printed borders, page numbers and artwork are unaffected.
- The thin dashed arrows show reading order only in the editor. They stay attached to the same frame edges as you pan and zoom. **1** and **2** follow this order. The Step 3D tab identifies the open step. Step numbers stay off the artwork in both the canvas and exports.
- Choose **Space → Number pages by step order** to set page numbers and PDF order from the first step on each page. The command runs once for the whole manual. It keeps pages without numbered steps in their slots and ignores loose steps. Pages move into their new order with their contents. Layout locks, step captions and sheet letters stay intact. **Ctrl+Z** undoes the command. Run it again after changing the sequence if needed.
- **Check publication** reports the first pair of steps that goes back to an earlier page. For example, if one page holds steps 1 and 4 and another holds 2 and 3, numbering leaves the steps in place and the check flags the split between 3 and 4. You can export PDF and PNG files while resolving it.
- **X** or **Delete** removes selected canvas items. Removing a page leaves its contents on the canvas. The remaining pages close the gap. **Shift+Q** paginates loose steps.

## Frame a step

Right-drag to orbit in either 3D view, even during an edit. Right-click leaves the current operation active in both viewers and on both canvases. Press **Esc** to cancel. Losing window focus still discards an unfinished transform.

In either 3D view, click a planar face and press **C → A** to look straight at it. **C → 1 / 2 / 3 / 4 / 5** selects front, right, top, isometric or reverse. **C → F** frames the selection. **C → R** restores the last committed camera in Step 3D and resets the base 3D camera in Arrange. Match orientation and Reset roll remain in the command palette.

Orbit, pan, zoom and camera presets change the view in Step 3D. The canvas and exports keep their saved framing. Press **C → C** to commit the current camera to the selected steps together. With no steps selected, this applies to the active step. Undo once to restore their previous cameras.

Switching steps loads the next saved camera. **Esc** leaves the current camera preview in place. Use **C → R** to restore the saved camera. **Shift+E** captures the current view in a new step. **Space** opens the command palette. Choose **Add page** from the palette. **Shift+Q** paginates. Plain **Q** is reserved for artwork.

## Move linked instances in Step 3D

**G** moves only the selection. In a saved step, press **G → G** to move every linked copy of each selected component. The shortcut bar shows **Instance-relative** and the number of affected parts. Blue outlines show the moving copies. The selection stays unchanged. Hidden copies receive the same edit and stay hidden.

Move freely, constrain with **X / V / Z**, repeat an axis for its local direction, or use **Shift + axis** for a plane. **F** cycles plate normals and joint directions. **G → G → C** uses the vertex-to-vertex move. Each component uses its first selected copy in assembly order as the reference. The other copies follow the same displacement in their own orientations. Selecting several copies of one component moves each just once.

For an outward move, press **G → G → D**, click an outward face, type **20** and press **Enter**. Picking a linked copy makes it the reference for its component, even if it was unselected. Each copy moves 20 mm along its corresponding normal. A vertex picked as the origin also sets the reference. Click or press **Enter** to confirm a free or constrained move. Press **Esc** to cancel. One undo restores the entire move in the current step.

For headless replay insert `instances` after `instr Transform 3d Move`. Examples include `instr Transform 3d Move instances world 20 0 0`, `instr Transform 3d Move instances plane-3 10 5` and `instr Transform 3d Move instances face 0 20` (planar face ID and signed millimeters).

## Transform parts using Step 3D geometry

Select the parts that should move together. Pressing **C** during a free move or rotation clears the preview and keeps the selection. You can release **G** or **R** while you pick.

- **R → C** highlights a rotation axis on any visible part. Click a straight edge to use its line. For an arc or circle, click the curve or move to the cross at its center, even across a hole. The axis runs perpendicular to the curve's plane. Rotation starts at zero. Move horizontally, hold **Shift** for 15° increments, or type signed degrees. Click or press **Enter** to apply.
- **G → C** shows **Select first point**. Click a vertex on a selected part. At **Select second point**, hover a vertex to preview the full 3D move. The blue line connects the pinned origin to the target. Selected parts remain pickable at their original positions. Moving away clears the preview and keeps the first point. Click a destination vertex to apply. Midpoints and circle centers do not snap.

Press **Esc** to cancel the edit. A changed pose takes one undo step. For headless replay, use `instr Transform 3d Move world dx dy dz` in millimeters or `instr Transform 3d Rotate axis px py pz nx ny nz degrees` with a point on the axis and a nonzero direction.

## Illustrate a step

Select a note, repeat box or step with a **Text** badge to format its text in the Inspector. Click the font name to search the same font list used by Arrange labels. Use the bold, italic and alignment buttons below it, then set **Height (mm)**. Select several items to change their formatting together. The text itself stays separate for notes, repeat labels and badges.

Select parts in Step 3D. **V G** makes them pale, **V E** isolates them and **V A** shows all parts. **G** then **D** still picks a face normal in this viewport. The dimmed area beyond the frame is outside the published crop.

- Each page automatically shows the cutting sheets needed there, in order of first use. Solid blue fills identify new parts and leave cutouts open. Faint outlines show previously removed pieces. Only the sheet letter appears on each map. New layouts reserve space at the left. **Check publication** reports placement problems, map conflicts and jumps back to earlier pages. All PDF and PNG exports proceed with publication warnings at any supported resolution. Run **Check publication** to review the details.
- Each linked copy uses one cutout on the page where it first appears. When copies share an Arrange source, the first copy shown takes the earliest created cutout on a sheet, and later copies take the next available cutouts. A part shown again keeps its original cutout. **Check publication** reports a shortage if there are too few cutouts. Parts never sent to Arrange have no map entry.
- Existing manuals keep their saved marks. **Preview automatic sheet maps** reports the change count and conflicts. **Convert to automatic sheet maps** applies the change in one undo step. Reflow a page explicitly to make room if needed.
- Select a page or sheet map and edit **All maps (%)** in the Inspector. Type or drag to preview a size from 10% to 500%. Each group grows from the top left until it reaches the bottom margin. Local scale adjustments multiply that size and offsets stay in millimeters. Existing steps stay put. New layouts and explicit reflows reserve the adjusted width.
- Parts needed later have thin gray outlines. Previously used parts have lighter outlines. PNG keeps strokes at least one pixel wide. If a reimport leaves missing parts or highlight targets, exports show the current assembly and report a warning.
- **Create or update automatic sheet maps** refreshes the manual from Arrange and the saved steps. Later visibility and sheet changes update the maps automatically. In Hybrid mode, click an individual sheet or its letter. Use **G** to move it on its page. The Inspector controls scale, the letter tab and other part outlines. **Reset selected sheet maps** restores the automatic layout. **X** hides the selection and **Restore hidden sheet maps** brings it back.
- Choose **Space → Add part ID callouts on first appearance** to label each part in the first saved step where it is shown. New targets with the same Arrange ID in the same step share one label, with a leader and dot for each occurrence. Copies first shown in different steps get separate labels. The command preserves the active view, camera and selections. No selection is needed.
- Saved step order and visibility determine first appearance. Ghosted parts count as shown. Hidden parts wait until shown. Sheet map settings, page layout and framing do not change that step. Flat-only parts and parts hidden throughout are ignored.
- The command counts added and existing labels and skipped parts. If a part lacks an unambiguous Arrange ID, an in-frame anchor or room for a label, it skips that part without trying a later step. Fix the issue and run again to fill gaps. Existing labels stay where you put them, even after reordering. One undo removes the additions from one run. A run with no additions leaves undo history unchanged.
- Placement favors nearby white space and avoids other labels and their leaders. Automatic labels have a small white backing to keep the text legible over artwork. Existing labels keep their positions and targets when you run the command again.
- To create individual labels, select parts in a saved step in Step 3D, then choose **Space → Add part ID callouts**. Each part needs an ID from a sheet in Arrange. Click the ID on Canvas and use **G** to move the text, **S** to resize it or **X** to remove it. The dot follows the part and the ID follows sheet numbering. A **?** means a target is missing, hidden, out of frame or lacks a common ID.
- To group labels yourself, select two or more matching ID labels in one step on Canvas and choose **Space → Combine matching part ID callouts**. The first label in document order keeps its position and style. Move the combined label as one object. Each dot stays attached to its own part. Undo restores the separate labels.
- To separate a group, select its label and choose **Space → Ungroup part ID callouts**. The first label stays in place. The others keep their own dots and offsets. Check the status message for any that need manual placement.
- Select a part ID label and clear **Show arrow** in the Inspector to hide all its lines and dots. Turn it back on to restore the same targets and offsets. This also works on grouped labels.
- Each dot follows the part edge closest to the label center and sits 1 mm inside the part on paper. On narrower features the dot moves halfway across the available material. A thin white outline keeps the dark line and dot visible against the part on the canvas and in PNG and PDF exports.
- Select one or more labels to edit **Pointer offset X** and **Pointer offset Y** in the Inspector. Each selected label includes all its visible pointers. Click an individual line or dot to edit just that pointer. Positive values move right and down. Offsets stay fixed in page millimeters as the nearest edge changes.
- **Mixed** means the selected offsets differ. Drag a field to shift each value by the same amount, or type a number to give them all the same value. Right-click either field to reset both axes across the selection in one undo step. You can also drag a dot directly, cancel with **Esc**, or choose **Space → Reset leader endpoint** for a single pointer.
- Click a dot or leader line, then press **X** or choose **Space → Remove selected leader**. The remaining leaders keep their label. Use **Space → Select next callout leader** to reach overlapping or hidden targets. Click the label or press **Esc** to return to whole-label selection. Removing the last leader requires deleting the label. Running first-appearance placement again can restore a removed target as a new label.
- **Ghost unchanged parts** (**V → F**, headless `instr Ghost_Unchanged`) ghosts parts visible in both the active and preceding steps with the same position, rotation, scale, color and material. It ignores selection and leaves other parts alone. Available from the second step onward. **Ctrl+Z** undoes the whole command.
- **Ghost installed position** shows the assembled location of a moved part in translucent blue. **Ghost moved position** reverses the two poses. Use **Clear ghost positions** on selected parts to remove the effect.
- To make a close-up, open the source step and press **Alt+Shift+E**. Reframe the new step in Step 3D and press **C → C** to commit the camera. **C → R** restores its saved framing. On Canvas use **G** to move, **S** to scale and **R** to rotate the camera inside the frame. Old detail views open as independently editable, unnumbered steps on their existing pages.
- Select any step on Canvas. Set **Frame shape** to **Rectangle**, **Rounded** or **Circle**. Rounded frames have a **Corner radius** in millimeters. Set **Border width** to zero to remove the line. **Border color** also colors the attached badge. **Shadow** is independent of the border.
- Choose a **Badge** of **None**, **Bang**, **Cross**, **Checkmark** or **Text**. Set its corner and size. A text badge uses the usual font controls and keeps exactly the text you enter when steps are reordered. Use **Add checkmark** and **Add incorrect mark** for standalone marks.
- Clear **Numbered** to leave a step out of numbering, sequence arrows and cutting-sheet first use. It still prints and can be opened, selected and edited like any other step. **Shift+G → E** includes numbered and unnumbered steps together.
- In a saved step, choose **Space → Edit highlighted faces** and click a face in Step 3D to highlight it. Click a highlight again to remove it. A click on a narrow contact band affects just that band. Clicking bare material adds a whole-face highlight underneath any existing bands.
- Choose **Space → Paint highlight color** to recolor a mark or add one on a bare face. Choose **Highlight color** in the Inspector for swatches, a six-digit hex color or **Auto**. Auto uses orange for hand-painted faces. For generated mating highlights, Auto chooses a contrasting color for each connected group of parts in the step. All tabs and their matching slots in that group share the color. Choosing a specific brush color overrides Auto for new highlights. To apply it to every mark in the active step, choose **Space → Recolor all highlights in step** while either mode is active.
- In either mode, **Ctrl+click** removes a mark, **Ctrl+Z** undoes one edit and **Esc** finishes. Each mark belongs to one occurrence in one saved step. Whole-manual regeneration preserves authored steps. Applying mating highlights directly to the active or selected steps replaces their marks.
- Headless commands accept a global face ID with `instr Toggle_Highlight 42`, `instr Paint_Highlight 42` and `instr Remove_Highlight 42`. Add a one-based position to address a specific mark on the face, counting from the topmost mark. Use `instr Highlight_Color 13BA75` to set the brush, `instr Highlight_Color Auto` to reset it and `instr Recolor_Highlights` to repaint the active step.
- In a saved step, choose **Space → Highlight mating areas**. Detection runs on demand. Press **Esc** during detection to cancel the pending highlight. With no selection, the command marks joints when the later of the two parts first appears. If a part appears seated in an overview, then moves out along the insertion axis and seats again, the first exploded step gets the highlights. Both parts must be shown. Ghosted parts count as shown. The installed contact bands follow both parts in an exploded illustration.
- Select one part to narrow the step's matches. Select exactly two parts to show only their mutual joints, including in a later explanatory step. A larger selection includes this step's matches touching any selected part. **Highlight whole mating faces** uses the same connections. Applying a set replaces the step's previous marks. **Clear connection highlights** removes them.
- Select saved steps on Canvas and choose **Space → Highlight mating areas on selected steps**. This replaces all connection highlights on the selected steps, including authored and legacy marks, and clears stale marks on steps with no new connections. It ignores the Step 3D part selection. Undo once to restore the previous marks. Headless commands use `instr Select 194`, `instr Select 189 add`, then `instr Selected_Contacts` with the saved view IDs.
- **Preview mating areas across all steps** shows joint counts on Canvas. Steps with existing authored marks are labeled **Authored**. **Highlight mating areas across all steps** refreshes the automatic marks in one undoable edit. It leaves authored steps alone. Selected-part commands, whole-face highlights and legacy highlights count as authored. Clear a step's highlights to return it to automatic placement. Rerun after editing visibility or step order.
- Headless commands are `instr Contacts`, `instr Features`, `instr Clear_Contacts`, `instr Preview_Contacts` and `instr All_Contacts`. The preview log lists step numbers, body pairs, opening IDs and reasons for skips. Repeat preview to close it. **Detect assembly joints** remains available separately.
- Check **X-ray highlight** in the Inspector to show obscured portions of a selected part through the foreground using hatching.
- Sheet maps use the dimensions from Arrange and share a scale across pages of the same paper format. Narrow sheets can share a row. If the group reaches the bottom margin, all maps on that page shrink together. Use **G** to overlap maps. The sheet with the higher top edge sits in front. When top edges line up, the left sheet sits in front. Leave the lower-right letter tabs visible so you can select each sheet.
- Each map has opaque white paper and a drop shadow. Overlapping shadows keep the same intensity. PDF export flattens the maps on each page into a single image at the chosen DPI. The sheet contours cannot be selected as vector paths in the PDF. PNG keeps the page transparent outside the artwork and shadows.
- **Add arrow** creates a printable arrow on the canvas. Click the shaft or head to select it. A blue outline follows the arrow in the editor only. Set width, color and fade in the Inspector. **Tab** toggles curve editing over the canvas. The finished arrow stays visible under the control curve.
- **Import SVG artwork...** places a selected graphic in Hybrid mode. The longer side starts at 26 mm. Use **G**, **R** and **S** to move, rotate and scale it as a unit. The project embeds the graphic so you can reopen it and publish without the original file. Fills and strokes can use solid colors or linear and radial gradients. Gradients support multiple stops, stop opacity, transforms, focal points and the default `pad` spread. Convert lettering to paths and expand repeating or reflected gradients, masks, dashes and other effects before import.
- **Shift+1** combines steps and artwork. **Shift+2** edits arrow curves. **Shift+3** dims arrows, notes, checks and crosses and excludes them from layout picking. Steps and pages remain available. The palette lists Hybrid, Artwork and Layout modes.
- In Edit mode, press **1** for Auto, **2** for anchors, **3** for handles, **4** for segments or **5** for paths. Click or box-select across arrows. Shift adds and Ctrl subtracts. **Ctrl+A** selects all eligible controls. Drag or use **G**, **R**, **S** and **A** to move, rotate, scale and align. **Esc** cancels a gesture or clears idle control selection. **Tab** exits Edit. The keyboard stays with Edit when the cursor leaves Canvas. **Shift+F** fits the canvas. Each confirmed gesture is one undo step.
- **Shift+G** then **V** selects nodes and **A** selects everything in scope. **Esc** cancels the chord. During **G** or **R**, press **C** to pick a snap origin. Targets include page and step boundaries, centers, other annotations and arrow curves. Snapping two arrows together keeps them individually editable.

## Thread a rope in Step 3D

1. Capture a step. Press **Space** and choose **Add 3D rope**. Hover a circular rim until its outline and center light up. Click to set the first anchor. Press **E**, then click or press Enter to place the next one. **Esc** before the first span discards the draft.
2. Press **E** again to extend the selected end. Right-drag to orbit while placing a knot to see the far rim. The orange target uses the hole’s actual center in the current step pose. Move off the rim for free placement. A snap records a position in millimeters. Moving the board later leaves the knot in place.
3. For a straight bore, select the outgoing handle at the entry and the incoming handle at the exit in turn. Set each with **V → V**. Place more anchors around the pulley with **E**. Select the opposite endpoint to extend backwards.
4. In Auto, drag the middle of a span to add slack while keeping its anchors fixed. **Ctrl-click** the span to insert a knot without changing its shape. To move a control in depth, start dragging it and then hold **Ctrl**.
5. Press **Tab** to return to Object mode. Drag **Diameter** in the Inspector to scrub it, or click to type a measurement or expression. Set **Color** with a hex value. Use the Outliner eye to show or hide the rope in this step. **G / R / S** affect the whole route and preserve its thickness. **X** or **Delete** removes the rope. Select it again in the viewport or Outliner and press **Tab** to edit.

### Edit controls

- With the rope selected in Step 3D, **Shift+1** returns to Hybrid, **Shift+2** enters Artwork Edit and **Shift+3** switches to Layout. Layout dims ropes and excludes them from picking. Return to Hybrid to select one again. **Tab** toggles Edit for the selected rope.
- Use **1** Auto, **2** Anchors, **3** Handles, **4** Segments or **5** Paths. Square points are anchors. Round points are tangent handles. In Handles mode you can also click the tangent line. Click or drag a box to select, hold **Shift** to add or **Ctrl** to subtract. **Ctrl+A** selects all under the current filter. **Shift+G → V** selects anchors.
- **G / R / S** move, rotate or scale the selection. An anchor carries its tangents. A single selected point uses its knot as the pivot. Hold **Shift** for a direction lock during a free move or 15° increments during rotation. Use **G → C** to pick a selected control and snap it to a knot or rim center. **R → C** picks a pivot.
- **A** aligns two or more selected controls. Move toward an edge or hold **E** or **Shift** for the center. Screen alignment preserves camera depth. Press Enter to accept. **Ctrl+Z** and **Ctrl+Y** undo and redo while staying in Edit mode.
- Use **X / V / Z** during a transform for an axis, Shift plus the axis for a plane or **G → D** for a picked face normal. Enter a distance and press Enter to confirm. Press **Esc** to cancel a live edit.
- **V → A** sets Auto, **V → L** Aligned, **V → F** Free and **V → V** Vector. Auto follows neighbors. Aligned keeps opposite directions with independent lengths. Free moves one handle. Vector follows the chord. Pulling an Auto handle changes it to Aligned and pulling a Vector handle makes it Free.
- **X** or **Delete** removes selected anchors. **Ctrl+X** previews a fitted replacement for an interior knot. Click or press Enter to accept. Use **F** with both ends selected to close, or **Alt+C** to toggle closure. Keep at least two anchors open or three closed.
- Orbit to inspect the result. Only **C → C** updates the published camera. Ropes are step illustrations and stay out of the cutting sheets and first-use counts.

Arrange opens with the same plywood material as Step 3D. If the plywood layers run across a broad face, use **Select Flat Face** to pick the correct face. Linked copies use that orientation in both studios.

The Instructions Outliner shows the 3D hierarchy and the active step’s ropes. Use the column headings to sort, the fields below them to filter and the eye icons to change visibility in the current step.

**Toggle plywood preview** switches the Arrange display. Select a part in either 3D view and open **Engraving** in the Inspector to change its ink across the project. In Step 3D, **Part color** changes the active step. Parts, engraving, arrows and ropes share the same color picker. Click a swatch to apply it, or type a hex color to preview it. Enter or Tab confirms and Esc cancels. Reset restores the material color for parts, #865431 for engraving, #269FD6 for arrows or #CE8A42 for ropes. Imported and projected scores use black strokes.

## Headless editing

Use `instr Activate_Step 4` with a stable view ID. `instr Select 1` and `instr Select 6 add` set canvas destinations independently. Use `instr Select_Rope 1 add` to toggle the first rope in the active step alongside selected parts. Run `instr Copy_Selected`, `instr Copy_Backward` or `instr Copy_Forward`. `instr Toggle_Copy_Visibility` changes the session setting without recording an edit. Older projects receive distinct rope IDs on load. Duplicating a step or copying a rope establishes shared identity for subsequent edits.

Use `instr Import_SVG file.svg` for automatic placement or `instr Import_SVG file.svg x y` for the top-left corner in canvas millimeters.

Use `instr New_Step` for reverse capture, `instr Insert_After` for forward insertion and `instr Duplicate` for a local saved copy. Use `instr Preview_Maps` and `instr Automatic_Maps` to migrate a manual. The legacy `instr Used` command switches to manual marks. For a selected rope, `instr Toggle_Rope_Edit` switches modes and `instr Rope_Controls 3` selects the first endpoint and tangent. The four bits in the mask follow the first cubic's point order. Use `instr Checkmark x y` and `instr Cross x y` with canvas coordinates in millimeters.

To create a close-up after the active step and style it on the current page, run these commands.

```text
instr Insert_After
instr Property Numbered off
instr Zoom 3
instr Commit_Camera
instr Property Frame_Shape Circle
instr Property Border_Width 0.8
instr Property Border_Color E52525
instr Property Shadow on
instr Property Badge Text
instr Property Badge_Text 2
```

Use `instr Property Frame_Shape Rounded` followed by `instr Property Corner_Radius 6` for a rounded rectangle. Property commands accept explicit targets such as `instr Property Border_Width 0.8 step-2 step-4`.


Use `instr Number_Pages` to number pages by step order. Subsequent page commands and export ranges use the new numbers. For example, `instr_pdf excerpt.pdf 150 3,1` exports pages 1 and 3 in that order and keeps their numbers. Older scripts can still pass the trailing `strict` argument to `instr_pdf` and `instr_png`. Publication warnings allow export with or without that argument.

Use `instr Map_Size 125` to resize sheet maps throughout the manual. Use `instr Select_Map 1 2` for the second map on page 1. `instr Map_Scale 75` sets its size to 75% of the group size. `instr Map_Tab` and `instr Map_Outlines` toggle the two visibility properties. `instr Reset_Map` clears the selected overrides. `instr Callout` labels selected parts in the active step. `instr Auto_Callouts` adds missing first-appearance labels across all steps, grouping matching IDs within each step. `instr Combine_Callouts` combines selected matching labels in one step.

With one callout selected, use `instr Select_Leader 2` for its second leader. Leader numbers start at 1, and 0 returns to the label. `instr Offset_Leader 3 -2` moves the dot 3 mm right and 2 mm up. `instr Property Pointer_X 3` and `instr Property Pointer_Y -2` set the two offsets directly. `instr Reset_Leader` clears the offset. `instr Remove_Leader` removes the selected leader from a group. `instr Ungroup_Callouts` separates the selected group into individual labels.

### Spline commands

Use `instr Fade` and `instr Xray` on selected parts. `instr Engraving 865431` sets their engraving color. `instr Toggle_Rope 1` toggles the first rope in the current step and `instr Rope_Color C84224` colors the selected rope.

Use `instr Rope` for the scriptable initial cubic. `instr Draw_Rope` starts interactive placement. `instr Rope_Point 0 x y z` through index 3 set the first cubic’s controls. Index 4 takes the stored **radius** as its first value for compatibility. For example, `instr Rope_Point 4 1 0 0` displays a 2 mm diameter.

Use `instr Knot id [add]` to select anchor `3*i`, outgoing handle `3*i+1` or incoming handle `3*i+2` at zero-based knot i. Use `instr Handle_Type 0` through 3 for Free, Auto, Aligned and Vector respectively. With one open endpoint selected, `instr Extrude x y z` extends it to an absolute position. `instr Insert_Knot span t` splits a zero-based span. `instr Delete_Knots`, `instr Dissolve` and `instr Toggle_Closed` act on the selected rope. A scripted dissolve commits immediately.

See [verification and replay](instructions-verification.md) for editable examples.
