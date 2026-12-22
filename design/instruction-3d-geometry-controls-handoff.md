# Implement geometry-based rotation and movement in Step 3D

Implement and verify **R → C** and **G → C** for selected parts in Ply Pilot’s Instructions 3D view. The repo is at `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md` and the approved plan in `design/instruction-3d-geometry-controls-plan.md`. Use your judgment on the implementation.

## R → C · Pick a rotation axis

Let me swing a group of parts around a hinge on another part. Highlight the candidate axis on hover. A straight edge defines the line through its endpoints. An arc or circle defines an axis through its center, perpendicular to its plane. Let me click the curve or its center marker. Keep the marker selectable as I move from the rim into the empty space of a hole.

Picking the axis starts rotation at zero degrees. Keep the axis visible and use the existing mouse rotation, Shift for 15° increments and signed numeric input. Click or press Enter to confirm.

## G → C · Move vertex to vertex

Show nearby vertex markers and **Select first point**. Pick the origin on a selected part. Pin that point, switch to **Select second point** and draw a thin guide to the highlighted destination. Any visible part can supply the destination, including a selected part at its original pose.

Preview the full 3D translation so the vertices coincide even when they’re at different depths. Moving off a valid target clears the preview and keeps the origin. The second valid click commits the move.

Use the Fusion screenshot for the visual cues. For this shortcut, snap only to actual vertices. The reference is available locally at `C:\Users\nsky\.t3\userdata\attachments\697c13bd-d714-45a4-aede-154b6df5a600-587d3872-d706-4cf3-9d09-2bf7c35fa502.png`.

## Where to start

- `src/instructions.odin` owns the edit lifecycle and `instr_transform`. Keep the selection fixed and apply one rigid transform to the group in the active step. Resolve picks and previews from the original poses so moving geometry never chases the cursor. Entering either picker should clear any free transform preview. Releasing G or R should leave the picker active.
- `rope_pick` and `rope_rim` in `src/rope.odin` show how to find nearby geometry from a visible face. Use the analytic B-rep and posed occurrence geometry in `f64`, including existing stretch. Share the transform command with headless replay in `src/headless.odin`.
- `src/panels.odin` and `src/shortcuts.odin` handle guides and hints. Update `design/instruction-controls.md` with both workflows. Preserve existing camera, canvas and rope shortcuts.

## Verification

Test an off-center hinge, an arc, a through-hole, a tilted and scaled reference, and a move across depths. Check that points on the axis stay fixed, the picked vertices coincide after a move, and group spacing and unselected copies remain unchanged. Exercise rapid key sequences, misses, cancellation, undo/redo and headless replay. Each confirmed change should take one undo step. Cancellation and zero motion should take none.

Run `build.bat` from the repo root and inspect Step 3D captures of both interactions. Measure hover and preview in an optimized build on small and large assemblies, including work done on unrelated geometry. Report what you implemented, what you verified, the measurements and any remaining limitations.
