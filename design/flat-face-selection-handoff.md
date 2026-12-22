# Fix automatic flat-face selection on narrow tabbed rails

Implement and verify this fix in Ply Pilot at `C:\Users\nsky\projects\ply-pilot`. Start with `AGENTS.md` and `design/flat-face-selection-plan.md`. The plan has the measurements and a proposed approach. Use your judgment on the implementation.

The rail should lay flat on either of its two tabbed faces. Send Flat and Flip Flat Side should both produce the full 12-edge outline with both tabs intact. In 3D, the veneer should cover those faces and the plywood layers should show along the cut walls.

## What we found

In `src/projection.odin`, `brep_analyze_component` ranks otherwise equal candidates by the larger of the two outer plane area sums. On Component222, the long wall measures 102.62 mm² and each tabbed face measures 81.97 mm². The wall wins even with accurate areas. The opposite plane contains two separate tab tips, and projection takes just one of them. This gives a rectangle on one side and a single square on the other.

The promising fix is to use the existing face scan to identify axes with significant parallel faces recessed between the outer planes. Account for slivers and genuine engraving floors. Within the same engraving priority, prefer a pair with no unexplained recesses, then fall back to the existing area and front-side rules. Keep the decision local to the component so projection and rendering share it.

## What to verify

Build a self-contained regression from the rail dimensions in the plan. Check the actual cut contours, tab positions, thickness and rendered material on both sides. Include rotated geometry, reordered faces and linked copies. Keep the existing engraving, sheet-metal and invalid-cut cases passing.

Open `D:\[1] Models Conveyor\21 - Atakebune\atakebune.plyp` headlessly and leave the original unchanged. In version 459, the proposed ranking predicted three changed choices. Verify Component222, Component223 and Component268 all resolve to 3.175 mm. Component8 on body 331 should stay at 3.175 mm despite misleading stored areas. Compare the assembly before and after and investigate any other changes.

Pay particular attention to the first flip of an existing layout. Version 459 already uses faces 17038 and 17066 with `flipped_side = false`. With the corrected defaults, toggling that flag alone could pick the same face again. Verify that the first flip changes sides and the second restores the original. Check manual picks, cancel, undo, save/reopen and reimport while preserving artwork and independent placement poses.

Run `build.bat` from the repo root. Report the observed before-and-after cuts, verification results, any impact on optimized import time and any remaining limitations.
