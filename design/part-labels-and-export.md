# Part IDs and LightBurn export

**Place Part ID Labels** adds one editable source per unique part ID across the project. **Export All Sheets** writes one combined file with the sheets in their Arrange positions. If an `AB1` label sits on one of three linked parts across sheets A and B, the file contains all three outlines and the projected `AB1` strokes on each part.

## Using the commands

In Arrange, open the command palette with Space. Run **Place Part ID Labels**. Select a label to edit its operation or height. To use a different location, move the label directly. To calculate a fresh position, remove that ID label and run the command again.

Open **Export Panel** from the palette or add the **Export** tab. Choose **+ New configuration**, enter a name and press Enter. Click a mapping to choose a numbered swatch. Editing LightBurn directly creates a custom copy. Open the configuration dropdown to switch, rename or delete saved presets. **Export All Sheets…** prompts for one SVG destination. Items crossing sheet boundaries stop the export before the file is replaced.

The same operations work in a headless script. This example assumes a project with arranged parts.

```text
place_part_ids
export_config new Workshop
export_config map sheets T1
export_config map scores 09
export_config map engrave 02
export_all_sheets workshop.svg
```

Use `draw score`, `draw engrave` or `draw cut` on selected labels or artwork. The seven mapping keys are `sheets`, `outlines`, `slots`, `holes`, `scores`, `engrave` and `artwork_cut`. Scripts can read saved presets with `export_config load` followed by `export_config select Workshop`. Script edits are local to that run. The desktop app saves named configurations in its user or portable settings directory.

## 1. Place Part ID Labels

Run the palette command in Arrange with no selection required. Start with **2.5 mm**, the existing single-line font and **Score**. Keep the current manual label command and its defaults. The new labels are ordinary editable children of their parts. Their text follows the parent's computed ID, so moving a part between sheets updates its label.

### Choose the placement

Group live copies by the same part group used for numbering. Use `component_key` to distinguish legacy parts with group zero and flag any ambiguous displayed IDs. Never merge parts by shape or by placeholder text. Prefer copies fully on a sheet. Within that set, evaluate the following rows in order across copies, breaking ties by tab number, sheet rank and stable item ID.

| Priority | Condition | Placement |
| --- | --- | --- |
| 1 | A marked tab fits the ID, even on an engraved part | Center it inside the first usable tab in Inspector order. Keep the baseline parallel to the highlighted edge. In the reference, the tab projects down and `A1` reads upright with its bottom toward the yellow edge. Rotate that relationship with the tab, without mirroring text. |
| 2 | No usable tab and no engraving on the receiving face | Try the center, then nearby clear interior regions. Use the actual material boundary so a center hole, slot or concavity cannot receive a label. |
| 3 | No usable tab and the face has engraving, or no interior position fits | Place just below the lower-left corner, aligned to the left edge in sheet coordinates. If blocked, try just left of the corner, then nearby clear positions along those two edges. Keep text upright relative to the sheet at placement time. |
| 4 | No clear position fits | Place the full-size ID at the part center, even if it overlaps artwork or a cutout. Count it as centered without clearance for review. |

- Read committed tab flags and manual overrides in the order used by `inspector_slot_list`. Use the original tab and flanks for orientation and the final outline after effects for fit. Never trigger joint detection.
- Measure the current ID's vector bounds at its requested height. Start with **0.2 mm clearance** as a proposed default. Check the full rotated footprint against boundaries, holes, artwork, other parts and existing or newly proposed labels. Count both projected engraving loops and artwork that actually engraves the receiving face. A score only blocks its own occupied space.
- Keep outside labels in the same sheet's waste area. For groups entirely off-sheet, use Arrange coordinates and flag their provisional IDs. Never shrink text silently or move parts to make space.

### Repeated runs and editing

Treat an existing part-parented label that displays the live ID as coverage for the entire group. Leave its position, height and operation intact. Ignore custom notes and sheet names. Report duplicate or obstructed IDs for review without deleting user edits. A second run on an unchanged project adds nothing. Removing an ID label and rerunning places it again.

Store the result as a free parent-relative pose. The label follows later moves and rotations. Placement runs only on command. Show counts for placed, centered without clearance, existing, duplicate and unassigned IDs. Commit all additions in one undo step, with no undo entry for a no-op. Cancellation or a stale input snapshot discards the pending batch.

### Label layer

Reuse the artwork **Cut / Score / Engrave** buttons in the Label Inspector. A mixed selection of labels and artwork exposes one button row and changes together in one undo step. Keep text, font, height, parent and pose editable. Use the same operation colors as artwork in Arrange.

Open strokes stay strokes for every operation. Closed engraved glyphs preserve counters such as the centers of `A` and `8`. Changing a label to Cut uses **Artwork cut**, leaving the part outline untouched.

Labels use the same paths as drawn artwork for snapping, picking, clipping and projection. Double-click a projected copy to frame its editable source. Text is edited as a whole and has no node handles. Score and Engrave appear on the receiving 3D surfaces. SVG and DXF include linked projections. A label entirely in waste stays at its source position and leaves no mark on the model. Automatic sheet names remain guides.

## 2. Export panel

Open **Export** from the palette. Use a compact panel with a configuration dropdown, **New**, the seven rows below and **Export All Sheets…**. New copies the current mapping into a named configuration. Use the existing text field for naming and a small menu for rename and delete. Save changes to user settings, including portable mode, so configurations can be reused across projects. Keep the built-in LightBurn preset available.

| Mapping row | Proposed default | Applies to |
| --- | --- | --- |
| Sheets | T1 | Sheet boundaries |
| Part outlines | 00 | Outer part cuts, including tabs and notches |
| Slots | 04 | Inner cuts marked as slots |
| Decorative holes | 05 | Remaining inner part cuts |
| Scores | 01 | Part scores, scored artwork and scored labels |
| Engrave | 02 | Part engravings, engraved artwork and engraved labels |
| Artwork cut | 03 | Cut artwork and cut labels |

For configured export, map untouched sheet names to **Sheets** and other legacy labels to **Scores**. An explicit label operation always wins. Thus changing an ID from Score to Engrave moves it from 01 to 02 in the proposed preset without changing its position or adding another mapping row.

Use `insp_value` with a swatch, code and chevron. Open one dropdown with a compact grid of numbered chips in reference order, followed by T1 and T2. Reuse existing popup, focus, button and list behavior. Give black 00 a visible bordered swatch even though its RGB value is zero. Allow multiple rows to share a color. Keep machine settings and canvas colors independent of the mapping.

### Reference palette

RGB samples from the supplied image, in order. Store the code in each configuration and resolve RGB from one table. Confirm the import result in LightBurn, especially 08, T1 and T2, before treating the screenshot as a canonical palette.

| Code | RGB | Code | RGB | Code | RGB | Code | RGB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 00 | `#000000` | 08 | `#B4B4B4` | 16 | `#808080` | 24 | `#FA9ED4` |
| 01 | `#0000FF` | 09 | `#0000A0` | 17 | `#7D87B9` | 25 | `#500A78` |
| 02 | `#FF0000` | 10 | `#A00000` | 18 | `#BB7784` | 26 | `#B45A00` |
| 03 | `#00E000` | 11 | `#00A000` | 19 | `#4A6FE3` | 27 | `#004754` |
| 04 | `#D0D000` | 12 | `#A0A000` | 20 | `#D33F6A` | 28 | `#86FA88` |
| 05 | `#FF8000` | 13 | `#C08000` | 21 | `#8CD78C` | 29 | `#FFDB66` |
| 06 | `#00E0E0` | 14 | `#00A0FF` | 22 | `#F0B98D` | T1 | `#F36926` |
| 07 | `#FF00FF` | 15 | `#A000A0` | 23 | `#F6C4E1` | T2 | `#0C96D9` |

### Combined output

Use **SVG** for the first LightBurn preset so each selected RGB value can be written exactly. Pick one output path. Preserve all sheet positions, rotations and gaps, translating the complete layout once to the file origin. Use millimeters and a single view box around the sheets. Keep existing Arrange, selection, face and clipboard exports available. Preserve DXF R12's indexed color handling and route explicitly layered labels to their operation layers.

Include every sheet, even empty ones, hosted parts, attached labels, projected artwork and free vectors fully on a sheet. Resolve parentage before flattening poses. Emit each intended vector once, including on touching sheets. Exclude loose off-sheet content and removed parts. Report excluded items. Flag overhangs and boundary-crossing vectors before writing so users can correct them without losing part of a cut. Never generate or reposition labels during export.

## 3. Implementation order and checks

1. **Label operations.** Extend `Flat_Item`, packing and validation in `vector.odin` and `versioning.odin`. Use spare bits in the persisted label anchor byte with explicit masks, preserving anchor and alignment. Reserve zero for legacy behavior so an old label cannot silently become Cut. Share the layer controls and `Cmd_Draw.Layer` path in `drawing.odin` and `panels.odin`. Verify mixed selection, undo, save, reopen and version restore.
2. **Batch placement.** Add one command in `main.odin`, `commands.odin`, `interaction.odin` and `headless.odin`. Group once, reuse tab, contour and spatial queries, and evaluate candidates off the UI thread. Append the batch and refresh IDs once. The existing single-label helper recomputes IDs per call. Test all four tab directions, flipped and rounded tabs, a narrow first tab, engraving with and without tabs, concave parts, crowded sheets and one ID across two sheets. Check actual pixels and exported strokes.
3. **Configured export.** Pass the selected mapping by value into the immutable export job in `project.odin`. Classify source vectors before writing in `vector.odin` and `drawing.odin`. Share classification between UI and headless export. Test all seven roles, a shared color, black, compound holes, open paths, empty sheets and one outside label. Compare geometry and scale with the existing output.
4. **Panel and verification.** Wire the panel to the same commands. Test configuration persistence, cancellation and a failed write. Run `build.bat` from the repository root and inspect the combined SVG and rendered fixtures. Separately measure optimized placement and export up to 200,000 items, and measure unrelated geometry visited, copied, rebuilt or uploaded when changing one label.
