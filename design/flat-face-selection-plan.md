# Choose the sheet faces on narrow tabbed parts

The expected cut is the long rail with both tabs, from either side. The pale strip along the long wall and plywood layers crossing the tabs in the screenshot are consistent with the app treating the rail's width as stock thickness.

## Reproduction

I opened Atakebune version 459 headlessly and inspected the automatic analysis separately from saved Arrange placements. Two components match the pictured shape. The screenshot alone doesn't identify the occurrence. Face IDs below belong to the first occurrence of each component in this version.

| Part | Current automatic cut | Current flipped cut | Verified pair for 3.175 mm stock |
| --- | --- | --- | --- |
| Component222, bodies 242–243 | Face 17028, 32.3198 × 3.175 mm rectangle | Face 17032, 3.175 mm square | 17038 and 17039, both 12 edges, 32.3198 × 5.0875 mm |
| Component223, bodies 244–245 | Face 17056, 29.8198 × 3.175 mm rectangle | Face 17060, 3.175 mm square | 17066 and 17067, both 12 edges, 29.8198 × 5.0875 mm |

I ran `project_component_flat` both ways with the automatic pair and again with the indicated pair in a temporary analysis record. Each intended face of Component222 measures 81.9729 mm². The uninterrupted long wall measures 102.6153 mm². The two opposite tab tips together cover only 20.1613 mm².

## Why the wall wins

In [brep_analyze_component](../src/projection.odin#L380), all three axes pass the square-wall checks. Parallel faces between the two extreme planes are allowed. The area balance check runs only for angled candidates. With no engraving to break the tie, the [ranking](../src/projection.odin#L661) uses the larger of the two outer plane area sums. The long wall wins even with perfectly accurate areas.

The [cut projection](../src/projection.odin#L1478) uses one representative back face. On the tab side that means one square, even though both tips contributed to ranking. The [material frame](../src/instructions.odin#L821) follows the same pair. Fix the automatic choice upstream so both consumers agree.

## Proposed change

1. **Reproduce in a self-contained test.** Build a 3.175 mm extrusion of a 1.9125 mm wide rail with two 3.175 mm square tabs on one edge. Use the measured 32.3198 mm length and tab starts at 10 and 26.1448 mm. Check the failing default and flipped contours before changing the analyzer.
2. **Track whether a candidate explains the sheet.** In the existing parallel-face scan, flag a significant parallel face set back from its corresponding outer plane by more than the existing coplanarity tolerance. Ignore slivers and recognized engraving floors using the existing signed depth and tolerance. Reuse the existing face scan and keep this as a per-axis boolean. No new contour projection, assembly scan or joint search is needed.
3. **Prefer a complete pair.** Within the same engraving priority, prefer an axis with no unexplained setbacks, then use the existing area ranking and front-side convention. Across the width of Component222, three sections of rail sit 3.175 mm behind the tab tips. Along its length, four tab walls lie between the ends. Only the stock axis has all parallel faces on the two outer planes. Keep the current fallback for ambiguous shapes such as a plain rectangular bar. Preserve manual selection, sheet-metal handling, and existing taper and partial-cut rejection checks.
4. **Protect existing layouts.** Version 459 already contains placements using faces 17038 and 17066 with `flipped_side = false`. These become default front faces under the proposed ranking. [Flip Flat Side](../src/commands.odin#L696) currently toggles the stored flag, which could select the same face again. Test this round trip. When a saved cut unambiguously matches a newly inferred side, resolve the opposite cut from the verified source face and projection before flipping. Preserve unrelated manual choices, saved geometry, poses and artwork on open. Check reimport separately. Avoid rewriting projects on load.

## Verification

- Compare the two cut contours in a common plane, allowing reflection and reversed traversal. Check both tab positions, all 12 edges, area and thickness. Repeat after rotating the body, reordering faces and picking the second linked copy. Verify the veneer covers the tabbed faces and the layers appear on cut walls.
- Exercise Send Flat, flip twice, undo, manual override, cancel, save and reopen. Check linked copies keep independent poses. Cover a plain bar, a real 0.1 mm engraving, holes, and existing tapered-slot, partial-cut and folded-sheet tests.
- Recheck the assembly read-only. A diagnostic comparison of 245 candidate axes across 189 components predicted three changed winners, all at 3.175 mm. Verify Component222, Component223 and Component268. For Component268, faces 17111 and 17113 each have a 20-edge outline measuring 182.0339 mm² despite a stored area of 12.3034 mm². Keep Component8 on body 331 at 3.175 mm. Ranking by the smaller stored area would incorrectly switch it to 13.3753 mm.
- Run `build.bat` from the repository root after implementation. Inspect the projected outlines and rendered material on both sides. Compare optimized import time separately from correctness checks.
