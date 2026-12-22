# Geometry picks for Step 3D

Extend the existing part move and rotate tools in Instructions. Keep the part selection fixed while picking references. Apply one rigid transform to all selected parts in the active step, preserving their relative positions and orientations.

## Interaction

| Keys | Pick | Result |
| --- | --- | --- |
| **R → C** | Click a visible straight edge on any part. | Rotate around the infinite line through its endpoints. |
| **R → C** | Hover an arc or circle to reveal its center. Click the curve or its center marker. | Rotate around the line through the center perpendicular to the curve's plane. |
| **G → C** | Click a vertex on a selected part, then a destination vertex. | Translate the selection by the full 3D difference between the two picks. The second click confirms. |

For rotation, highlight the candidate axis before the click. Start at zero degrees when the axis is picked. Use the existing mouse motion, **Shift** for 15° increments and signed numeric entry. Click again or press **Enter** to confirm.

For movement, show nearby vertex markers and **Select first point**. Pin the origin, draw a thin guide to the highlighted destination and show **Select second point**. Preview the move only over a valid destination. On a miss, keep the origin and clear any stale preview. The proposed default allows a destination on any visible part, using its position before the move. Only vertices snap in this version. The reference image also shows midpoints and centers, which are outside the requested move controls.

## Implementation

- [ ] **Route C inside the active edit.** In [instructions.odin](../src/instructions.odin), add transient stages for picking an axis, rotating around it, picking an origin and picking a destination. Handle C only for Step 3D part moves and rotations before numeric entry. Clear prior preview overrides, conflicting constraints and hold-to-confirm state. Keep standalone camera chords, canvas and rope controls unchanged.
- [ ] **Resolve nearby geometry.** Follow [rope_pick and rope_rim](../src/rope.odin) for asynchronous hover and definitive click picking. Use the visible face and its B-rep loops, with an occurrence-local fallback for cylindrical walls. Rank eligible features by screen distance with a stable tie-break. Reject hidden, occluded or degenerate references. Keep the revealed center available when the pointer crosses empty space inside a hole.
- [ ] **Compute exact references.** In [brep.odin](../src/brep.odin), use the existing edge definitions and evaluator to obtain true endpoints of open edges. Exclude closed-curve seams and tessellation samples. Apply the occurrence's saved stretch, rotation and translation in `f64`. For lines, normalize the difference of posed endpoints. For arcs and circles, transform the center and use `instr_normal` on the plane normal.
- [ ] **Extend the transform command.** Give `Cmd_Instr` explicit support for a world-space displacement or an axis point, unit direction and angle. Carry picked coordinates in `f64` without converting through the screen-space delta. Expose both forms in [headless.odin](../src/headless.odin) and use the same `instr_transform` path for preview and replay. Preserve existing command syntax and saved pose format.
- [ ] **Apply both operations from the original poses.** For rotation, use the picked point in place of the selection center and rotate each part's position and orientation together. For movement, apply `destination - origin` once to each part. Pick against pre-edit poses so the moving preview cannot capture the next hit or cause drift. Consume intermediate clicks and ignore premature confirmation. Use the existing accept and cancel paths for one undo step per change and none on cancel or zero motion.
- [ ] **Add viewport feedback.** Extend [panels.odin](../src/panels.odin) and [shortcuts.odin](../src/shortcuts.odin) with the prompts, highlighted edge, center or vertex markers, guide line and locked axis. Reuse the axis guide's end-on indicator. Keep guides out of exports. Document both sequences in [instruction-controls.md](instruction-controls.md).
- [ ] **Verify behavior.** Extend [tests_integration.odin](../src/tests_integration.odin) with an off-center hinge, an arc and a through-hole, a tilted and scaled reference, and vertices at different depths. Verify points on the axis stay fixed, the origin lands on the destination, and group spacing and untouched occurrences survive undo and redo. Check fast key sequences, invalid picks, Esc, right-click, focus loss, camera chords, rope and canvas regressions, and headless parity.
- [ ] **Inspect and measure.** Run `build.bat` from the repo root. Inspect Step 3D captures for marker placement, axis visibility and the two-point guide. Separately measure hover and preview in an optimized build on small and large assemblies. Track frame time and unrelated geometry visited, copied, rebuilt or uploaded, including the existing pose preparation and pick pass.
