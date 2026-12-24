# Instructions artwork and Inspector verification

## Interactive checks

In Instructions press Space and search for a preset. Choose a box with objects selected to preview a fit. Enter confirms the fit and Ctrl+drag draws a different rectangle. Select a box with its contents and choose **Fit box to selection** to recalculate its margin. Tab exposes handles on a selected box, divider or step arrow. Escape discards a pending gesture.

Choose **Page style · All pages** to inspect the manual without replacing the selection. The Framed and Original choices apply presets. The printable test creates a one-page editable project, then inserts six pages in front of it to exercise numbering and single-page publication.

## Headless examples

These commands assume Instructions is active and an assembly has been loaded. Coordinates and widths use paper millimeters.

```text
instr New_Step
instr Page_Style Framed
instr Artwork Repeat 90 90 180 172 4
instr Property Repeat_Label ×12
instr Property Edge_Fade 19
instr Artwork Completed 198 90 278 170
instr Artwork Divider 75 72 113 78 186 78 254 67 380 67
instr Property Dash 2
instr Artwork Step 189 131
instr Artwork Motion 265 26 279 57
instr Artwork Fragile 305 42
instr Inset 307 83
instr Property Detail_Shape Circle
instr Property Border_Color FF1616
instr Property Detail_Symbol Text
instr Property Badge_Text 2
instr Property Border_Width $+0.1
```

Without target arguments, a property uses the supporting members of the selection. Explicit canvas targets follow the value. Bare numbers are object IDs, `step-1` references view ID 1, and `map-1-3` references page object ID 1 and sheet ID 3. Repeated IDs count once. For example, `instr Property Border_Width 0.5 2 3` requires both objects to offer that property. Page style has no per-page targets.

## Optimized measurement

Run from the repository root after building the shaders.

```powershell
odin test src -out:.build/artwork_profile.exe -collection:ext=./ext -vet -strict-style -o:speed -define:ARTWORK_PROFILE=true -define:ODIN_TEST_NAMES=profile_printable_artwork -define:ODIN_TEST_THREADS=1
```

The profile uses a 1280 × 720 headless D3D11 renderer and a sparse grid of completed boxes. Test allocation tracking was enabled. Each local interaction averages ten frames after three warmups. Submit times include canvas construction and CPU submission. They exclude presentation and waiting for GPU completion. Selection summary, full-selection proposal, single-object commit and undo are individual samples. These timings are observations, with no timing assertions in the test suite.

| Objects | Summary ms | Bulk proposal ms | Proposal payload | Border build / submit ms | Bend build / submit ms | Local commit / undo ms |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.018 | 0.106 | 256 B | 0.003 / 0.009 | 0.003 / 0.145 | 0.046 / 0.041 |
| 10,000 | 1.040 | 3.976 | 2.56 MB | 0.039 / 0.058 | 0.016 / 0.030 | 0.025 / 0.029 |
| 200,000 | 25.066 | 183.872 | 51.2 MB | 0.730 / 0.884 | 0.053 / 0.137 | 0.246 / 0.513 |

The proposal payload excludes map capacity, lookup tables and temporary allocations. Full-selection editing at 200,000 objects exceeds the frame budget. The final border frame uploaded 384 bytes and the final divider frame uploaded 1,344 bytes at all three sizes. The bend returned 1, 192 and 192 candidate objects respectively after block culling. At 200,000 objects the broad phase still checked 3,125 blocks. Nonstructural history changes repack the affected eight-record groups and copy the directory of group IDs. The profile contains no active 3D illustration tiles, so its zero mesh submissions alone cannot establish cache reuse in a populated manual.

An optimized empty startup benchmark reached the first presentation at 13.12 ms and reported 8,429,568 private bytes at ready. A separate empty launch with a fresh application settings directory used 8,724,480 private bytes and 14,876,672 resident bytes after settling. The measured process CPU delta over five seconds was 0 ms. Resident memory exceeds 10 MB.

## Output checks

The native tests in `src/tests_instruction_artwork.odin` generate the editable project, canvas and symbol palette captures, transparent PNGs at 150 and 300 DPI, and single-page and range PDFs under `.build/out/printable`. The PNG test samples both fading edges in physical coordinates. The gesture tests cover canceled placement, constrained bends, handle drag cancellation, undo and redo, locked format, stale selection, preserved label content, detail shapes and symbols, and a multi-block history change. The Arrange test checks independent sheet and label numeric subsets.
