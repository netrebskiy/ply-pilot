# Implement step activation, mixed 3D selection and property propagation in Ply Pilot

Implement and verify this feature in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md` and `design/instruction-controls.md` first. Work with the current checkout, which already contains changes in several relevant files. Use your judgment on the implementation.

## The authoring workflow

In an eight-step manual, double-click step 4 to open it in Step 3D. Select two parts and a rope, then adjust their appearance. Select steps 1, 2 and 6 on the canvas. Step 4 stays open with the same camera preview and 3D selection. Press **D → S** to copy the selected objects' state from step 4 to just those three steps, preserving each destination's visibility. Undo once to reverse the entire copy. Press **D → V**, then **D → F** to copy the same objects, including visibility, to steps 5–8.

## Separate activation from selection

Keep the active Step 3D view, canvas selection and 3D object selection independent. Give the active step a distinct indicator even when it isn't selected.

- Add an **Activate Step** command. Double-clicking a step on the canvas invokes it for that view. Make it available in the palette and headlessly by stable view ID.
- Single-click, Ctrl-toggle, Shift-range, box selection, select all and clearing the canvas affect only canvas selection. Selecting an inset should also leave Step 3D alone. Preserve access to inset camera editing through explicit activation.
- Route previous/next navigation (`1` and `2`) and the existing new-step and duplicate workflows through the same activation logic. Preserve the active view by ID across reordering. Handle deletion of the active step and return to the assembly draft cleanly.
- Ordinary 3D object edits affect only the active view. Selecting destinations must never cause edits to reach them before propagation. Preserve explicitly multi-step camera and layout commands.

## Support mixed object selection

Allow multiple parts and ropes to be selected together in Step 3D and the Outliner. Keep picking, additive selection, deselection and highlighting consistent across both. Shared properties such as visibility, Fade and X-ray should work across a mixed selection. Keep spline node editing focused on one rope.

A lightweight typed reference such as `{kind, id}` should be enough to unify selection and property operations. Keep the existing specialized geometry storage. Parts already have stable occurrence keys. Give ropes a persistent logical ID shared by copies of the same rope across steps. Each step owns its own editable path and properties. A knot offset, detail index or Outliner row can change during editing.

Carry identity through creation, step copies, propagation, undo/redo and save/reopen. Load older `.plyp` projects compatibly. Assign IDs on migration and avoid inferring uncertain correspondence from rope order alone.

## Propagation commands

Use one command implementation with three destination modes. Expose the actions through the palette, headless commands and sequential shortcuts in both Step 3D and the canvas.

| Shortcut | Action |
| --- | --- |
| **D → S** | Copy to explicitly selected canvas steps. Ignore other canvas items. |
| **D → B** | Copy to every step before the active step in reading order. |
| **D → F** | Copy to every step after the active step in reading order. |
| **D → V** | Toggle visibility propagation, off by default. Show its state in the palette and shortcut feedback. |

Always exclude the source. Backward and forward ignore canvas selection, page placement and printed labels. Retain the active view and both selections after propagation. Preserve the existing uses of **D** during moves, including canvas insertion and 3D face-normal picking.

Copy complete per-step object state, including defaults. For example, a source with inherited color clears a destination color override. A source without a contact mark clears the corresponding destination mark.

- **Parts** carry translation, rotation, stretch, color, material, Fade, X-ray, motion ghosts and contact marks. Identify each occurrence independently.
- **Ropes** carry the full spline, knots, handles and handle modes, closure, diameter, end trims, color, Fade and X-ray. Update a matching rope in place. Create an independent copy if missing.
- **Visibility off** preserves each destination's visibility, including ghost visibility. Create a missing rope hidden.
- **Visibility on** copies the source visibility exactly, including inherited, shown, hidden and ghosted states where supported.

Leave cameras, page layout, annotations, callouts, manual map settings and project-wide engraving alone. Refresh derived first-use information and cutting maps when part visibility changes. Each propagation is a single undoable edit. Empty destinations, empty object selection and identical state should create no history.

## Code landmarks

- `src/instructions.odin` contains `instr_select`, `instr_apply`, `instr_work_view`, `instr_key`, step copying, transforms and snapshot capture/restore. Check the selection fast path and box selection as well as the main selection helper.
- `src/instruction_canvas.odin` contains `instr_pick_canvas` and `instr_target`, which currently includes both active and selected views. Audit its callers by intent. Check double-click routing in `src/canvas.odin` and inset focus in `src/instruction_art.odin`.
- `src/instruction_details.odin` and `src/rope.odin` hold step-local effects and flat knot storage. Separate rope edit focus from selection. For bulk copies, collect the source once and avoid repeatedly shifting the knot array for each destination.
- Follow selection and command routing through `src/commands.odin`, `src/interaction.odin`, `src/panels.odin`, `src/inspector.odin` and `src/headless.odin`. Check `src/instruction_usage.odin` for first-use updates.

## Verification and delivery

Add behavioral tests for the eight-step workflow, all three directions, mixed selections, both visibility modes, missing ropes, clearing defaults and repeated propagation. Cover source-in-selection, reordered steps, unrelated objects staying untouched, independent rope edits, undo/redo, legacy loading and save/reopen. Check the actual double-click and shortcut paths, rendered highlights and exported illustrations.

Update `design/instruction-controls.md` with the new workflow. Run `build.bat` from the repository root and inspect the relevant outputs. Measure a small selection in a large assembly and propagation across many steps in an optimized build. Report what changed, what you verified, how much unrelated work the operation performed and any remaining limitations.
