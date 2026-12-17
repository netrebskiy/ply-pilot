# Ply Pilot · 3D and Arrange

**3D** owns assembly inspection, planar face choice and Send Flat. **Arrange** owns sheets, placement and drawing. Drawing uses the same view, selection, wheel zoom, middle-button pan and Inspector as Arrange. Revision comparison still has an Overlay display mode. Old palette entries are skipped and old Overlay tabs fall back to Arrange.

## Drawing contract

Press **Q** to enter Edit mode, then a tool letter. Choose a construction with 1, 2 or 3. Changing mode clears unfinished points. Esc cancels the pending gesture and returns to node editing. Hold Ctrl while placing a point to bypass snapping. Otherwise prefer endpoints and midpoints within screen tolerance, then the nearest edge. Imported geometry supplies snap references.

Press **Q**, then **Shift+C** to copy geometry into editable artwork. Hover to preview the target in white. Click an edge to copy its continuous contour, including an individual hole, or click inside the filled area to copy all contours of the part. For multiple preselected parts, use **Copy Contours to Artwork** in the command palette. **Q C** draws a circle.

| Keys | 1 | 2 | 3 |
| --- | --- | --- | --- |
| Q W · Line | Continuous endpoints | Center and endpoint | Single segment |
| Q G · Rectangle | Opposite corners | Center and corner | Baseline then signed height |
| Q E · Pen | Drag smooth handles, click for corners | Corner only | Independent outgoing handle |
| Q C · Circle | Center and radius | Diameter | Three rim points |
| Q A · Arc | Start, end, through | Center, start, end | Center, start, reverse sweep |
| Tab or Q V · Nodes | Anchors and handles | Anchors | Handles |
| Q T · Trim | Remove picked interval | Keep picked interval | Split at pick |
| Q X · Extend | Nearest end | Start | End |
| Q S · Offset | Pick signed distance | Both sides | Replace source |
| Q R · Mirror | Two-point axis | Vertical through pick | Horizontal through pick |

New artwork starts on **Score**. The Inspector assigns Cut, Score or Engrave and remembers the last choice.

## Paths and editing

- **Normal** treats segments with shared endpoints as one path. A crossing alone does not join paths. Click a segment in the canvas or Outliner to select the path. Shift-click toggles it. A selection box can pick a path through a single source segment. Projected copies are read-only. Dragging a line does not move it.
- Use **G** to move and **R** to rotate the selection around a shared pivot. **S** scales geometry when the selection contains only free artwork. Mixed Arrange selections retain the spacing tool. The Inspector uses the path bounds for X and Y.
- **Tab** toggles Edit mode. The amber **EDIT / NODES** label appears and the viewport dims parts and projected copies. Components ignore hover. The nearest editable anchor or handle lights up under the pointer. Click or Shift-click anchors and handles. Drag a selected control to move the selection. Drag and G snap the moving control to stationary features and edges. A green marker indicates the snap. Hold Ctrl for free movement. Start a drag on the background for box selection. Shift adds and Ctrl subtracts. Double-click a curve to select its connected anchors.
- **G**, **R**, **S** and **A** act on the selected points in Edit mode. Rotation is continuous by default. Hold Shift for 15° steps. During scaling, X or Y restricts the change to that coordinate. Esc cancels a preview. Esc in idle node editing clears the point selection. Only **Tab** leaves Edit mode.
- **X**, **Delete** or **Backspace** deletes selected points in Edit mode and selected items in Normal mode. Removing interior anchors reconnects their surviving neighbors and keeps the outer Bézier handles. Removing an endpoint shortens the path. Deleting a handle retracts it. Ambiguous branch junctions are left unchanged. **Q X** still activates Extend and **X** during a move or scale locks the axis.
- **Q W** chains endpoints until Esc. **Q A** takes the start and end first. Place the third point on the arc to control its bulge.
- Select a part and run **Copy Contours to Artwork** to work on editable copies of its edges. Trim and Extend use intersections with free artwork. Trim needs two distinct intersections on a circle.
- **Q S** uses the signed distance to the nearest selected segment. Reversed segments follow the chain direction. Lines use limited miters and arcs stay concentric. Cubics subdivide until sampled normal errors fit within 0.01 mm. A sweep over curve bounds finds crossings. When an inside corner consumes a short edge or fillet, the solver trims the surviving spans, welds their endpoints within 0.00001 mm and drops collapsed joins. Closed inputs must stay closed. The preview cache reuses each side until the pointer or selected geometry changes. Branches and fully collapsed paths may have no valid result. Check very tight bends before exporting.

## Warp Group

Select free artwork or standalone text with a common parent and choose **Warp Group** in the Inspector or command palette. The initial 3 × 3 lattice encloses the selection in Arrange coordinates. To warp CAD contours, use **Copy Contours to Artwork** first.

- Drag a control, Shift-click to extend the selection, box-select, or double-click an edge to select a row or column. Use **G**, **R**, **S**, **A**, axis locks and Ctrl to bypass snapping. Click X or Y in the Inspector to position the selection center in millimeters. Expressions such as `$+5` use its current coordinate.
- **Esc** cancels a gesture. **Tab** returns to Arrange. Select a warped curve and press **Tab** to reopen the lattice. Rows and columns range from 2 to 16. Resampling can change the deformation.
- **Edit Source** restores the original items for editing. Select a source item and choose **Resume Warp** to rebuild the result. The original frame stays fixed. Artwork outside it inherits displacement from the nearest boundary. While editing sources, exports use the visible originals.
- **Reset Warp** clears offsets. **Remove Warp** restores source curves and editable text. **Apply Warp** keeps the displayed curves and discards the modifier. Undo restores it.
- During movement the preview shows strokes. Fills and projected copies refresh after the edit. Red lattice lines indicate a sampled fold. The commit check uses a finer grid and can reject a move. Small folds and global overlaps can escape sampling.
- Nonlinear warps produce fitted cubics, including glyph outlines on the Score layer. The fitter checks sample deviations against 0.005 mm. DXF further approximates cubics with lines. Inspect tight bends and closed contours before cutting.

## Component projection

Draw across a part to project the path onto its matching instances. The original artwork remains visible, selectable and editable in full, including overhangs and spans through holes. Sheet exports include the complete original once. Exporting just a selected part clips artwork to its material, even at the original placement.

Arrange clips each projected copy at outer edges and holes, preserving boundary strokes and coincident strokes. Copies follow the orientation of each matching face. Detached copies do not inherit artwork. Double-click a projected stroke to frame and select its source. Only the source has editable handles.

Translucent slate fills identify part material. Closed paths on the Engrave layer share an even-odd fill. With three nested outlines, the outer ring is violet, the middle ring is clear and the center is violet. Paths stay independently editable. Open strokes do not affect the fill. Each component applies its own material mask, including holes. The viewport updates projections during node edits and part moves or rotations, including Inspector previews.

Moving a part changes which free paths it covers. Moving the artwork changes all its projections. For artwork that should travel with a component, select the artwork and one reference part and choose **Bind to component**. Unbind before editing the source. Undo and project files store the source geometry. Display and export derive the copies from the current placements.

## Combine Paths

Open the command palette with **Space** and search for **Combine Paths**. Select free artwork first. The first operand follows Arrange item order, regardless of click order.

| Command | Result |
| --- | --- |
| Union | Area covered by any selected path |
| Intersect | Area common to all selected paths |
| Subtract Front | First path minus the remaining paths |
| Subtract Back | Remaining paths minus the first |
| Exclude (XOR) | Area covered by an odd number of paths |
| Divide | Separate regions for each combination of overlapping paths |
| Cut Path | Split the first path at intersections and remove the cutters |
| Make Compound Path | Select and transform separate subpaths as one |
| Break Apart | Release individual segments for independent editing |
| Join Nearest Ends | Connect the nearest open ends of two paths |
| Close Path | Bridge the nearest pair of open ends on the same path |

The first six commands require closed outlines. Region tests use even-odd containment. Splits preserve curve types. An empty Boolean result removes the operands and can be undone. UI combine operations run on a worker and apply only if the selected input geometry still matches.

## Import and export

Use **Import SVG Artwork…** or **Import DXF Artwork…** from the command palette. The worker reads and parses the file, then inserts the selected curves as one undoable edit. Recognized layer names or stroke colors set the operation. Other curves use the current operation.

- SVG supports paths with absolute and relative commands, lines, polylines, polygons, rectangles with optional rounded corners, circles, ellipses, group transforms and viewBox scaling. Quadratic curves become cubics. Noncircular ellipses use cubic approximations.
- ASCII DXF supports LINE, ARC, CIRCLE, ELLIPSE, LWPOLYLINE, POLYLINE with VERTEX records, bulges and four-control-point cubic SPLINE data. Common drawing units convert to millimeters. The top of the drawing maps to Arrange Y = 0.
- Convert text to curves and expand symbols and blocks before importing. Images, external stylesheets, block inserts and general rational splines are outside the supported subset. Unsupported elements may be skipped.
- SVG output preserves cubic controls. DXF R12 uses the application's 0.02 mm chord tolerance for cubics. Both formats keep separate coincident entities.

## Implementation map

| File | Responsibility |
| --- | --- |
| `src/paths.odin` | Build connected components from endpoint keys in millimeters, compute shared transform frames, split curves for Booleans and cache clipped placements by Arrange revision |
| `src/vector_import.odin` | Convert SVG and ASCII DXF into the same directed line, arc, circle and cubic primitives as the drawing tools |
| `src/shaders.odin`, `src/render_d3d11.odin` | Use the existing UI quad buffer to test even-odd fill coverage against the component mask in the pixel shader |
| `src/drawing.odin` | Shared curve math, tool state, command execution, Inspector, preview and artwork export |
| `src/main.odin`, `src/interaction.odin`, `src/commands.odin` | Route keyboard, pointer and palette input through `Cmd_Draw`. Record edits in Arrange history |
| `src/vector.odin`, `src/project.odin`, `src/versioning.odin` | Store paths, resolve placement transforms before selection export and restore packed snapshots. Skip legacy record 4 and read artwork record 5 |
| `src/tests_integration.odin` | Exercise snapped and free points in `integration_drawing`. Check endpoints, projection counts and exported geometry by reimporting it. |
