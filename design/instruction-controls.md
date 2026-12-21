# Instructions Studio

## Bringing in a Fusion assembly

**Send to Ply-Pilot** and **Export BRP0 File** share **Validate flat parts**. It starts checked and remembers your choice for the Fusion session. With validation enabled, a warning lists possible issues before export. Choose **Yes** to continue or **No** to return to Fusion. Turning validation off skips the warning and sends the same geometry.

A component with one folded sheet-metal solid and one regular solid exports as a single part. The regular solid supplies its flat pattern even when hidden. A folded part without a flat companion can still appear in 3D. Visible solids at the root, in mixed assemblies or in components with multiple solids of the same type export individually.

## Rope appearance

Select a rope in Step 3D or the Outliner. **Fade** lightens the rope and **X-ray highlight** reveals hidden segments through the foreground. Both apply to that rope in the current step and can be combined. The same controls work while editing spline points.

Open Instructions with **Ctrl+2**. Press **Space** to search for the commands below.

## Capture the assembly in reverse

1. Arrange the cut parts on their source sheets. Open Instructions and frame the finished assembly. Press **Shift+E** to save it as the base view. It remains a normal step as earlier steps are inserted.
2. Press **Shift+E** again to create an earlier step. It becomes step 1. In this new step, select parts to remove and press **V → D**. Their first appearance moves to the later step.
3. Repeat until you reach the starting assembly. Use **1 / 2** to review the sequence. Use **T** for a local duplicate after the active step.

Each physical part leaves its cutting sheet the first time it is visible in reading order. Explicitly ghosted parts still count. A hidden part, an unnumbered detail view or an unpublished assembly draft cannot introduce a part. The camera crop and occlusion have no effect. Parts keep their full color by default. In the Inspector, check **Fade** for the selected parts in the active step to make them paler.

## Lay out the manual

- Reverse capture repacks the first untouched grid. A full or locked page gets a new page before it. Custom layouts keep their placements. **Shift+F** over the canvas fits the layout.
- Click an item to select it, Ctrl-click to toggle, or drag a box. Drag right to enclose items and left to include intersecting items. Shift adds and Ctrl subtracts during a box selection. Click a page header or edge to select the page. Clicking blank paper clears selection and leaves the current step open in 3D.
- Dragging a selected item leaves it in place. Press **G** to move the selection. While moving, hold **D** near the left or right edge of a step to preview insertion before or after it. Click to confirm while holding **D**. Release **D** first to move without reordering. **Esc** cancels. **Ctrl+Z** restores placement and sequence together.
- During **G**, hold **Shift** for direction guides. Press **X** or **V** to constrain the axis, **Q** to move from the selection midpoint or **C** to snap a selected point to a destination. Hold **R** to rotate at the current position and release it to resume moving. Confirm once to keep both changes. **F** turns the selection 180°. Pages can only move.
- **R** rotates a single arrow around the center of its current curve bounds. Multiple items share a pivot at the center of the selection bounds. Use **R → C** for a custom pivot. Rotation snaps to 15° increments by default. Hold **Shift** for free rotation. Hold **A** near an artwork edge to straighten it. For arrows, aim near the line from tail to tip.
- **A** aligns two or more items. Move toward an edge, or hold **E** or **Shift** for center alignment. Check the dashed reference box and highlighted line before confirming. **S** scales and **Shift+S** changes spacing.
- The faint arrows show reading order only in the editor. They stay attached to the same frame edges as you pan and zoom. **1** and **2** follow this order. Older manuals can retain printed labels such as 2a and 2b. Reordering or deleting steps resets these labels. **Renumber steps** does this explicitly.
- **X** or **Delete** removes selected canvas items. Removing a page leaves its contents on the canvas. Moving a page carries its contents. **Shift+Q** paginates loose steps.

## Frame a step

In either 3D view, click a planar face and press **C → A** to look straight at it. **C → 1 / 2 / 3 / 4 / 5** selects front, right, top, isometric or reverse. **C → F** frames the selection. **C → R** restores the last committed camera in Step 3D and resets the base 3D camera in Arrange. Match orientation and Reset roll remain in the command palette.

Orbit, pan, zoom and camera presets change the view in Step 3D. The canvas and exports keep their saved framing. Press **C → C** to commit the current camera to the selected steps together. With no steps selected, this applies to the active step. Undo once to restore their previous cameras.

Switching steps loads the next saved camera. **Esc** leaves the current camera preview in place. Use **C → R** to restore the saved camera. **Shift+E** captures the current view in a new step. **T** duplicates the saved step. **Space** opens the command palette. Choose **Add page** from the palette. **Shift+Q** paginates. Plain **Q** is reserved for artwork.

## Illustrate a step

Select parts in Step 3D. **V G** makes them pale, **V E** isolates them and **V A** shows all parts. **G** then **D** still picks a face normal in this viewport. The dimmed area beyond the frame is outside the published crop.

- Each page automatically shows the cutting sheets needed there, in order of first use. Solid blue fills identify new parts and leave cutouts open. Faint outlines show previously removed pieces. Only the sheet letter appears on each map. New layouts reserve space at the left. **Check publication** reports placement problems, map conflicts and jumps back to earlier pages. Standard palette exports require a clean check. **Export draft PDF with warnings** allows a review copy while you work.
- Existing manuals keep their saved marks. **Preview automatic sheet maps** reports the change count and conflicts. **Convert to automatic sheet maps** applies the change in one undo step. Reflow a page explicitly to make room if needed.
- **Create or update automatic sheet maps** refreshes the manual from Arrange and the saved steps. Later visibility and sheet changes update the maps automatically. In Hybrid mode, click an individual sheet or its letter. Use **G** to move it on its page. The Inspector controls scale, the letter tab and other part outlines. **Reset selected sheet maps** restores the automatic layout. **X** hides the selection and **Restore hidden sheet maps** brings it back.
- To label parts, select them in a saved step in Step 3D, then choose **Space → Add part ID callouts**. Each part needs an ID from a sheet in Arrange. Click the ID on Canvas and use **G** to move the text, **S** to resize it or **X** to remove it. The dot follows the part and the ID follows sheet numbering. A **?** means the target or its ID needs attention before publication.
- **Ghost installed position** shows the assembled location of a moved part in translucent blue. **Ghost moved position** reverses the two poses. Use **Clear ghost positions** on selected parts to remove the effect.
- Frame a detail in Step 3D and choose **Add detail view from current camera**. Click the detail on the canvas to edit its camera in Step 3D. **C → C** saves just the detail camera and **C → R** restores its saved framing. It shares the parent step's part visibility and poses. On the canvas, use **G** to move the frame, **S** to resize it and **R** to rotate the view inside it.
- In the detail Inspector, set **Border (mm)** to the printed width, or zero to remove the line. Choose **Square**, **Rounded** or **Circle** and toggle **Shadow**. Details always show the parent step’s pose and effects. Use **Add checkmark** and **Add incorrect mark** for standalone comparisons.
- **Detect assembly joints** runs on demand. Select a tab or slot and choose **Highlight mating areas** for the contact band or **Highlight whole mating faces** for the full surfaces. Applying a set replaces the previous connection highlights on that step. The highlights follow the parts when moved.
- Check **X-ray highlight** in the Inspector to show obscured portions of a selected part through the foreground using hatching.
- Sheet maps pack into the upper left. Narrow sheets can share a row. A dark tab at each lower-right corner shows its sheet letter. You can place artwork below the group.
- **Add arrow** creates a printable arrow on the canvas. Click the shaft or head to select it. A blue outline follows the arrow in the editor only. Set width, color and fade in the Inspector. **Tab** toggles curve editing over the canvas. The finished arrow stays visible under the control curve.
- **Import SVG artwork...** places a selected graphic in Hybrid mode. The longer side starts at 26 mm. Use **G**, **R** and **S** to move, rotate and scale it as a unit. The project embeds the graphic so you can reopen it and publish without the original file. Use solid fills and strokes. Convert lettering to paths and expand gradients, masks, dashes and other effects before import.
- **Shift+1** combines steps and artwork. **Shift+2** edits arrow curves. **Shift+3** dims arrows, notes, checks and crosses and excludes them from layout picking. Steps, pages and inset views remain available. The palette lists Hybrid, Artwork and Layout modes.
- In Edit mode, press **1** for Auto, **2** for anchors, **3** for handles, **4** for segments or **5** for paths. Click or box-select across arrows. Shift adds and Ctrl subtracts. **Ctrl+A** selects all eligible controls. Drag or use **G**, **R**, **S** and **A** to move, rotate, scale and align. **Esc** cancels a gesture or clears idle control selection. **Tab** exits Edit. The keyboard stays with Edit when the cursor leaves Canvas. **Shift+F** fits the canvas. Each confirmed gesture is one undo step.
- **Shift+G** then **V** selects nodes and **A** selects everything in scope. **Esc** cancels the chord. During **G** or **R**, press **C** to pick a snap origin. Targets include page and step boundaries, centers, other annotations and arrow curves. Snapping two arrows together keeps them individually editable.

## Thread a rope in Step 3D

1. Capture a step. Press **Space** and choose **Add 3D rope**. Hover a circular rim until its outline and center light up. Click to set the first anchor. Press **E**, then click or press Enter to place the next one. **Esc** before the first span discards the draft.
2. Press **E** again to extend the selected end. Orbit with the middle mouse button while placing a knot to see the far rim. The orange target uses the hole’s actual center in the current step pose. Move off the rim for free placement. A snap records a position in millimeters. Moving the board later leaves the knot in place.
3. For a straight bore, select the outgoing handle at the entry and the incoming handle at the exit in turn. Set each with **V → V**. Place more anchors around the pulley with **E**. Select the opposite endpoint to extend backwards.
4. In Auto, drag the middle of a span to add slack while keeping its anchors fixed. **Ctrl-click** the span to insert a knot without changing its shape. To move a control in depth, start dragging it and then hold **Ctrl**.
5. Press **Tab** to return to Object mode. Drag **Diameter** in the Inspector to scrub it, or click to type a measurement or expression. Set **Color** with a hex value. Use the Outliner eye to show or hide the rope in this step. **G / R / S** affect the whole route and preserve its thickness. **X** or **Delete** removes the rope. Select it again in the viewport or Outliner and press **Tab** to edit.

### Edit controls

- With the rope selected in Step 3D, **Shift+1** returns to Hybrid, **Shift+2** enters Artwork Edit and **Shift+3** switches to Layout. Layout dims ropes and excludes them from picking. Return to Hybrid to select one again. **Tab** toggles Edit for the selected rope.
- Use **1** Auto, **2** Anchors, **3** Handles, **4** Segments or **5** Paths. Square points are anchors. Round points are tangent handles. In Handles mode you can also click the tangent line. Click or drag a box to select, hold **Shift** to add or **Ctrl** to subtract. **Ctrl+A** selects all under the current filter. **Shift+G → V** selects anchors.
- **G / R / S** move, rotate or scale the selection. An anchor carries its tangents. A single selected point uses its knot as the pivot. Hold **Shift** for a direction lock during a free move or 15° increments during rotation. Use **G → C** to pick a selected control and snap it to a knot or rim center. **R → C** picks a pivot.
- **A** aligns two or more selected controls. Move toward an edge or hold **E** or **Shift** for the center. Screen alignment preserves camera depth. Press Enter to accept. **Ctrl+Z** and **Ctrl+Y** undo and redo while staying in Edit mode.
- Use **X / V / Z** during a transform for an axis, Shift plus the axis for a plane or **G → D** for a picked face normal. Enter a distance and press Enter to confirm. Esc, right-click or loss of focus cancels a live edit.
- **V → A** sets Auto, **V → L** Aligned, **V → F** Free and **V → V** Vector. Auto follows neighbors. Aligned keeps opposite directions with independent lengths. Free moves one handle. Vector follows the chord. Pulling an Auto handle changes it to Aligned and pulling a Vector handle makes it Free.
- **X** or **Delete** removes selected anchors. **Ctrl+X** previews a fitted replacement for an interior knot. Click or press Enter to accept. Use **F** with both ends selected to close, or **Alt+C** to toggle closure. Keep at least two anchors open or three closed.
- Orbit to inspect the result. Only **C → C** updates the published camera. Ropes are step illustrations and stay out of the cutting sheets and first-use counts.

Arrange opens with the same plywood material as Step 3D. If the plywood layers run across a broad face, use **Select Flat Face** to pick the correct face. Linked copies use that orientation in both studios.

The Instructions Outliner shows the 3D hierarchy and the active step’s ropes. Use the column headings to sort, the fields below them to filter and the eye icons to change visibility in the current step.

**Toggle plywood preview** switches the Arrange display. Select a part in either 3D view and open **Engraving** in the Inspector to change its ink across the project. In Step 3D, **Part color** changes the selected views. Parts, engraving, arrows and ropes share the same color picker. Click a swatch to apply it, or type a hex color to preview it. Enter or Tab confirms and Esc cancels. Reset restores the material color for parts, #865431 for engraving, #269FD6 for arrows or #CE8A42 for ropes. Imported and projected scores use black strokes.

## Headless editing

Use `instr Import_SVG file.svg` for automatic placement or `instr Import_SVG file.svg x y` for the top-left corner in canvas millimeters.

Use `instr New_Step` for reverse capture, `instr Insert_After` for forward insertion and `instr Duplicate` for a local saved copy. Use `instr Preview_Maps` and `instr Automatic_Maps` to migrate a manual. The legacy `instr Used` command switches to manual marks. For a selected rope, `instr Toggle_Rope_Edit` switches modes and `instr Rope_Controls 3` selects the first endpoint and tangent. The four bits in the mask follow the first cubic's point order. Use `instr Inset x y`, `instr Checkmark x y` and `instr Cross x y` with canvas coordinates in millimeters.

For example, with a detail at object index 1, use `instr Detail_Shape 1 Circle`, `instr Detail_Width 1 0.8` and `instr Detail_Shadow 1`. The shadow command toggles the shadow. Use `instr Select_Object 1` before changing the detail camera and `instr Commit_Camera` to save it.


Use `instr Select_Map 1 2` for the second map on page 1. `instr Map_Scale 75` sets its size to 75%. `instr Map_Tab` and `instr Map_Outlines` toggle the two visibility properties. `instr Reset_Map` clears the selected overrides. `instr Callout` labels selected parts in the active step.

### Spline commands

Use `instr Fade` and `instr Xray` on selected parts. `instr Engraving 865431` sets their engraving color. `instr Toggle_Rope 1` toggles the first rope in the current step and `instr Rope_Color C84224` colors the selected rope.

Use `instr Rope` for the scriptable initial cubic. `instr Draw_Rope` starts interactive placement. `instr Rope_Point 0 x y z` through index 3 set the first cubic’s controls. Index 4 takes the stored **radius** as its first value for compatibility. For example, `instr Rope_Point 4 1 0 0` displays a 2 mm diameter.

Use `instr Knot id [add]` to select anchor `3*i`, outgoing handle `3*i+1` or incoming handle `3*i+2` at zero-based knot i. Use `instr Handle_Type 0` through 3 for Free, Auto, Aligned and Vector respectively. With one open endpoint selected, `instr Extrude x y z` extends it to an absolute position. `instr Insert_Knot span t` splits a zero-based span. `instr Delete_Knots`, `instr Dissolve` and `instr Toggle_Closed` act on the selected rope. A scripted dissolve commits immediately.

See [verification and replay](instructions-verification.md) for editable examples.
