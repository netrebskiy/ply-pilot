# Number pages by step order

## Command

Run **Number pages by step order** from the Instructions palette or use `instr Number_Pages`. Assign page numbers once from the first numbered step on each page, using the saved reading order. Opening, editing and exporting a document never run this command implicitly. Keep the physical layout, page identities, sheet letters and step captions intact.

## Atakebune acceptance case

Atakebune version 541 has 159 steps on 31 pages. All steps are on paper and each page contains one continuous run. The current page sequence creates backward jumps even though the steps are grouped correctly.

| Steps | Current page | Proposed page |
| --- | ---: | ---: |
| 1–3 | 4 | 1 |
| 4–8 | 5 | 2 |
| 9–12 | 3 | 3 |
| 69–73 | 2 | 14 |
| 96–100 | 1 | 20 |
| 158–159 | 31 | 31 |

## Behavior

- Apply the new order to the canvas titles, Inspector, commands, publication checks and PDF/PNG output. Keep each page at its existing canvas position.
- Keep covers, blank pages and artwork-only pages in their numbered slots. Ignore loose steps until they land on paper. Insets and annotations do not determine order.
- When steps interleave, order by first appearance. For steps 1 and 4 on one page and 2 and 3 on another, report the return from step 3 to step 4 with both page numbers. Keep the author's placements. Report the conflict and allow export.
- Record one undo step for a changed order. Running the command again on an ordered manual leaves history untouched.

## Implementation

1. Collect occupied page numbers in order of first appearance. Assign them to occupied slots in ascending order, preserving zero for loose items. Exit early if every number already matches.
2. Update the stored page references on steps and objects. Swap page records among the existing page slots to keep the file and PDF in number order. This preserves object IDs, annotation indices, coordinates and legacy captions such as 2a and 2b.
3. Carry the existing sheet map data with each page. Assign its current number when copying the artwork to the print snapshot. No need to rebuild contours or change sheet rankings.
4. Use the saved page numbers throughout the UI, commands and publication. Exporting only page 14 must still show 14. Report the first backward jump with both step captions and page numbers.

## Verification

- Cover reversed and interleaved pages, empty and illustrated covers, loose steps, locked layouts, legacy captions, overlapping pages and a document with no numbered steps. Check whole-page moves and step transfers separately.
- Exercise headless and interactive edits, canceled drags, undo/redo and save/reopen. Check object identity, coordinates, selections and map settings. Confirm a background export stays consistent while the manual changes.
- Run `build.bat`. On a copy of Atakebune, verify all 31 page assignments and inspect the start of the PDF, a page range and a standalone PNG. Compare page content by stable page ID. Confirm the backward-order warning clears while unrelated publication warnings remain visible.
- Measure the command in an optimized build. Check that it reuses map geometry and adds no per-frame scans.
