# Make Send Flat reliable for imported plywood parts

Implement and verify the fix in Ply Pilot. Start with `AGENTS.md` in `C:\Users\nsky\projects\ply-pilot`. Use the three visible parts in `D:\[1] Models Conveyor\21 - Atakebune\atakebune.plyp` as real-world acceptance cases. In PowerShell, use `-LiteralPath` for the brackets in that path.

The goal is a stable cut profile when the user flips a part. Accept equivalent geometry even when Fusion represents it differently. When a through-cut would change the fit or discard an intentional feature, show the user what needs attention in CAD. Keep the source project unchanged.

## Expected result

The previous headless review found three visible components in saved version 449, all 3.175 mm thick. All three currently report `Angled_Or_Curved_Faces`. Reproduce this using the saved visibility state. Body and face IDs below refer to that snapshot.

| Component | Body | Expected Send Flat behavior |
|---|---:|---|
| Component254 | 291 | Accept on either side and preserve the outer contour and all 20 holes. |
| Component15 | 259 | Flag the tapered slot for CAD correction. Explain the 0.104 mm difference in opening width. |
| Component82(Mirror)(Mirror) | 153 | Keep rejected. Identify the partial-depth curved cut. |

## What the investigation found

### Component254 — equivalent curved boundaries

On face 19238, a stretched mesh triangle implies about 0.0855 mm of lateral movement. The two cubic NURBS boundaries, edges 55472 and 55494, run in opposite directions and have 22 and 11 control points. Comparing them at shared positions along the panel bounded the actual lateral difference below 0.0035 mm. The existing coplanarity tolerance is 0.02 mm. Both faces projected successfully.

Use the analytic boundaries and connecting edges to recognize an extrusion within tolerance. Compare the geometry independently of curve direction, knot layout and parameterization. Check the wall itself for evidence of a genuine bulge or twist. A single poor triangle shouldn't disqualify a straight extrusion. Keep the comparison bounded and leave global tolerances intact.

### Component15 — bad area data and a real taper

The stored areas for faces 17617 and 17636 are 1,760.72 and 1,668.67 mm². Integrating the connected projected contours gave approximately 5,900.39 and 5,900.76 mm². The apparent 5.23% mismatch drops to roughly 0.006%. Substituting only those areas made the current analyzer accept the part.

There is a separate fit issue. Slot end walls 17622 and 17626 slope by about 0.938° from square. The opening measures 28.9005 mm on one face and 28.7966 mm on the other. Both walls match the mating geometry of Component46, body 239. Send Flat takes the cut from the back face, so flipping changes the opening by 0.104 mm.

Correct the area handling for existing projects and investigate the exporter’s calculation for future imports. Check contour orientation, arcs and holes. Make the local change in slot width the reason for rejection even after the area fix. Leave the choice of clearance to the CAD designer. A square through-slot based on the wider opening is a useful starting point to check against Component46.

### Component82(Mirror)(Mirror) — partial-depth scoop

Cylindrical face 8105 cuts into one side only. The scoop spans about 8.400 mm, reaches 3.820 mm into the outline and penetrates 0.655 mm through the stock. The opposite face is intact. Its boundary matches the reflected clean counterpart, Component82(Mirror), body 143.

Keep this case blocked. The designer can rebuild from the clean counterpart if the scoop is accidental, or specify a through-cut or separate machining operation if intentional.

## Implementation guidance

- Start in `src/projection.odin` with `brep_analyze_component`, `flat_spline_wall` and `project_component_flat`. Follow the area calculation into `fusion_exporter/brp0_format.h` and `PlyPilotExporter.cpp`. The measurements establish the area discrepancy. Trace its cause before changing the exporter.
- Surface actionable reasons in the existing Send Flat and part inspection UI. Highlight the offending faces where practical. Use the same analysis for headless commands and UI. Preserve the existing workflow for proceeding with valid parts in a mixed selection.
- Choose the simplest general solution that preserves legitimate engravings, score geometry, sheet-metal flat patterns and existing joinery. Use the measured cases as tests. Keep analysis local to the component and leave joint detection on demand.

## Verification and handback

Add focused regression tests that run without the external project. Cover equivalent splines with different parameterizations, a genuinely distorted wall, incorrect stored areas on a valid plate, a tapered slot with correct areas, and a partial-depth cut. Verify actual projected geometry on both sides, including holes and fit-critical dimensions. Confirm rejected parts create no flat items and a mixed Send Flat operation undoes cleanly.

Reopen the original project headlessly and confirm the three outcomes above. Run `build.bat` from the repo root and run `build.bat fusion` if you edit the exporter. Report what changed, the before-and-after results for these parts, what you verified and any remaining CAD work.
