# Finish and verify first-appearance part ID callouts in Ply Pilot

Work in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md` and `design/instruction-auto-callouts-plan.md`. The current checkout already has a working implementation and integration tests. Review it against the workflow below, fix gaps you find, and verify the result. Use your judgment on the design and keep the existing single-step command useful.

## Authoring workflow

An author has a three-step manual. A side panel is visible from step 1. Two linked copies of a bracket first appear separately in steps 2 and 3. The author has already moved the step 2 bracket label by hand.

With no parts selected, the author opens **Instructions → Space → Add part ID callouts on first appearance**. The panel gets a label in step 1 and the second bracket gets one in step 3, even if both brackets display the same ID. The hand-positioned label stays put. The active view, camera, canvas selection and 3D selection stay as they were.

Running the command again adds nothing. One undo removes both new labels and leaves the manual label intact. If the author later changes step order or visibility, rerunning fills any newly missing first appearances and preserves earlier annotations wherever the author left them.

## Behavior to preserve

- Expose the same document-wide action headlessly as `instr Auto_Callouts`. Keep `instr Callout` for selected parts in the active step.
- Use saved step order and each occurrence's first shown step. Ghosted counts as shown. Ignore flat-only and never-shown bodies. Camera framing, page layout and manual or disabled sheet maps do not determine first appearance.
- Reuse ordinary linked callouts so dots follow their parts and displayed IDs follow Arrange numbering on the canvas and in exports. Check existing labels by occurrence and step. Account for occupied positions within each step.
- Skip parts without an unambiguous sheet ID, an in-frame anchor or enough label space. Leave the first appearance unchanged and report added, existing and skipped counts. A run that adds nothing creates no undo entry.

## Where to start

Follow `Auto_Callouts` from `src/interaction.odin` through `instr_apply` in `src/instructions.odin`. The shared placement code is in `src/instruction_callouts.odin`. First-use data and Arrange placements are in `src/instruction_usage.odin`. Start with `integration_auto_callouts` and `integration_sheet_map_callouts` in `src/tests_instruction_maps.odin`.

## Verification and delivery

The previous run passed 225 tests using a separate executable because the running app locked the standard build. It also confirmed identical PNGs on repeat and a return to the original PNG after undo.

Focus new coverage on linked copies, ghosted and hidden occurrences, manual maps, ambiguous placements and crowded or cropped views. Check undo/redo, save/reopen and a real exported page. Measure the initial command and an unchanged rerun on a large assembly in an optimized build, especially how much geometry each visits.

Run `build.bat` from the repository root. Keep `design/instruction-controls.md` aligned with the final behavior. Report what you changed, what you verified and any remaining limitations.
