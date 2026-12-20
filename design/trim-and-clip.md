# Trim and clip in Arrange Edit

| Action | Shortcut | Headless commands |
| --- | --- | --- |
| Select a closed artwork boundary and copy its contents | Q D | `draw clip` |
| Click the portion of a closed outline to remove | Q T 4 | `draw heal`, then `draw free x y` |
| Drag through unwanted intervals | Q T | `draw qt`, then `draw lasso x1 y1 x2 y2 …` |

The palette lists all three actions. Press 1 to return from Healing Trim to normal Trim. A red preview marks the portion to remove. Green shows the replacement along the cutter.

## Recommended order

| Rank | Change | Complexity | Risk | Main reason |
| --- | --- | --- | --- | --- |
| 1 | Make Clipped Shape | Low–medium | Low | Existing clipping and insertion can produce an independent copy while preserving every original. |
| 2 | Healing Trim | Medium | Medium | Identify the correct cutter span and join it to the surviving outline without changing the cutter. |
| 3 | Lasso Trim | High | High | One drag can hit many intervals on the same curve. Preview must stay responsive and match the commit. |

These estimates assume editable, unbound 2D artwork. A projected part edge can first be copied to artwork. Leave linked instances, generated warp output and part geometry alone. Use existing palette actions and Trim gestures in Arrange Edit. No new project records or persistent clipping objects are needed.

## 1. Make Clipped Shape

Select a closed boundary and run **Make Clipped Shape**. Keep the boundary and all source artwork intact. Select only the new clipped copy, ready to move. For example, a line through a rectangle stays full length. The command adds a selected segment between the two crossings.

- Validate one closed path or closed compound with holes. Query its bounds with `draw_query_slots`, exclude the boundary itself and expand candidates to whole source paths where needed.
- For strokes, use `path_splits`, `path_interval` and `path_inside` to copy only interior intervals. Merge adjacent interior intervals across tangencies. Skip boundary-only contact. Copy fully enclosed artwork too.
- For closed engravings, intersect each source compound with the boundary using the existing Boolean operation. Put the source first to retain its layer. Preserve holes even when a source surrounds the entire boundary.
- Assign fresh island and compound identities so coincident copies cannot connect to originals. Append all results once with `path_insert(vs, result, false)`, which selects the new geometry. An empty result leaves selection and history unchanged.
- Move the selection and verify the original line, enclosed artwork and boundary stay intact. Undo the move and then the copy. Check a boundary with a hole, a tangent circle, a cubic and a filled engraving.

## 2. Healing Trim

In **Healing Trim**, click the portion of an outline to discard. Close the remaining outline by following the cutter between the two crossings. For example, click the top of a circle crossed by an arc. The lower part of the circle closes along a copy of that arc. The original cutter stays editable and independent.

1. Start with one simple closed target and one unbranched cutter crossing it exactly twice. Reuse Trim picking and query nearby curves. Walk the target in contour order so the removed portion can span several edges.
2. Record both curve IDs and parameters at each crossing. Keep the target portion opposite the click. Use the unique cutter span inside the original target, including any intermediate edges. For a closed cutter this distinguishes its two possible routes.
3. Copy that span with `path_interval`, reversing the traversal when needed. Give it the target layer and join both ends to the retained outline. Preview the removal and replacement together. Validate closure and commit only the target change.
4. Reject tangencies, overlapping runs, branches, multiple possible cutters and extra crossings without changing the drawing. Keep ordinary Trim available for these cases.
5. Verify both sides of a circle cut by a line, a curved cutter, and a rectangle cut across opposite edges. Check the result stays closed after moving the cutter, preserves its fill and exports the exact replacement curve. Undo restores the original outline.

## 3. Lasso Trim

Keep the current Trim click, Keep Segment and Split behavior. In normal Trim, drag a freehand stroke through unwanted spans. The stroke chooses what to remove. Existing artwork intersections determine where each cut ends. Enclosed but untouched spans survive.

1. Share interval lookup in `trim_hit` across click and lasso. Check circles across the parameter seam and curves with no usable cutter.
2. Extend `app_vector_pointer` to retain the stroke in millimeters after the existing three-pixel drag threshold. Track movement from the press so a loop ending near its start still counts as a drag.
3. Query the spatial index for each new stroke segment. Confirm crossings analytically. For each hit curve query its bounds for candidate cutters, including those the pointer never crossed. Resolve all hits against the geometry at press time. Deduplicate by source ID and interval, allowing several intervals per curve.
4. Highlight the pending removals. Release applies the surviving intervals once per curve in one command. Esc, focus loss, a changed document or cancellation discards the preview. A headless command accepts the same stroke points.
5. Verify repeated passes, multiple cuts on one curve, reverse stroke order, a fast sweep between widely spaced samples, cancellation and a closed loop around untouched geometry.

## Delivery checks

- Reuse the command and undo path. Commit once per successful edit, keep preview read-only and skip history for no-ops. Preserve analytic curves in f64 millimeters. Verify selection, undo/redo, saved project reload, SVG/DXF geometry and filled pixels around holes.
- Keep the gesture out of the full `draw_collect` path. Avoid running click Trim per sample. Use the existing worker for expensive geometry on immutable inputs and discard stale results. Bound scratch storage to the gesture and its candidates.
- Run `build.bat` from the repository root after implementation. Verify lasso behavior with correctness tests only.
