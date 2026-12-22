# Part ID callouts on first appearance

## Command

In Instructions, offer **Add part ID callouts on first appearance** whenever the document has saved steps. Expose the same action as `instr Auto_Callouts`. It runs once for the whole document, requires no selection and leaves the active view and selection alone. Keep **Add part ID callouts** for selected parts in a single step.

## Implementation

1. Resolve Arrange placements and the existing first-use table once. Use saved step order and occurrence keys, including linked copies. Hidden parts wait until shown. Ghosted parts count as shown. Ignore flat-only and never-shown bodies. Manual sheet-map marks and disabled maps do not change first appearance.
2. Index existing callouts by step and occurrence. Keep all existing labels and their positions. Fill missing pairs only. After reordering, running the command again can add a label in a new first step while preserving annotations in later steps.
3. Share the current surface anchor and placement search with the selected-parts command. Scope occupied positions to their step. Skip and count missing or ambiguous sheet IDs, off-frame anchors and crowded views. Never move a skipped label to a later step.
4. Append ordinary linked callouts with the first step's ID and page. Resolve the displayed ID at draw and export time. Use the existing command history to make one undo entry if anything was added. Report added, existing and skipped counts.

## Verification

- Use a multi-step assembly with different first appearances and a manually positioned label. Check step links, sheet IDs, page ownership and preserved selection.
- Run twice, undo and redo. Verify no duplicates or extra undo entries. Change step order and rerun.
- Exercise disabled maps and missing placements. Save, reopen and export the result. Run the full build and inspect the generated output.
