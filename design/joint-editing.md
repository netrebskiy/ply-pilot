# Editing joints in Arrange

**Recommendation** — Show detected features directly on the sheet. Click a feature to edit just that feature. Choose Slots, Tabs or Notches to change the default for that family. Add painting as a temporary gesture for repeated exceptions.

The [interactive study](joint-editing.html) shares one example across three proposals. It exaggerates the profiles for visibility. Its controls stand in for native commands and properties. The sample uses one project-wide default per family and treats an inner bump and a crush rib as alternatives on the same notch wall.

## Compare the three interactions

| Approach | First gesture | Best use | Cost |
| --- | --- | --- | --- |
| A · Feature map | Click a feature anywhere in Arrange | Finding one specific cut, changing a default and checking exceptions in context | At sheet scale, small targets can overlap |
| B · Paint exceptions | Choose Off, Use default or Crush rib and sweep across a family | Repeating one change across nearby features | A persistent brush makes it easy to edit when you meant to inspect |
| C · Profile gallery | Pick a magnified profile and select matching results | Comparing nearly identical treatments on distant parts | Loses spatial context and adds a second place to look |

Start with A. Borrow the stroke from B and Select matching from C. Defer a full gallery until users need to compare profiles side by side.

## One workflow

1. Offer **Import and detect** and **Update and detect changes** as explicit choices. Ordinary open restores saved results. Showing or hiding the overlay never starts detection.
2. In Arrange Edit, toggle **Show joint features** from the palette or a left-hand shortcut. Show every visible eligible feature, including ones with no effect. No part selection is required. Show the counts of unique features in the current scope and distinguish them from linked copies.
3. Choose **Slots** and set rounding once. Choose **Tabs** and set the bump once. Choose **Notches** and set independent inner bump values. Show how many inherit each default and how many have exceptions. New confirmed features inherit their family default.
4. Click a slot anywhere inside its opening to target all corners. Click a tab or notch to target both walls. Shift-click or box-select more of that kind. With a selection, show the target, linked copy count and current value beside the selection. Show “Mixed” where values differ. Edit only the field the user touches. Double-click to expose individual corners or walls. Highlight the actual wall so flipped copies are unambiguous.
5. Use **Off** to keep a slot square or a tab plain. It remains a detected feature. Choose **Crush rib** on the few selected notches. **Use default** clears the override. Separately expose **Correct detection** for a misclassified feature.
6. For repeated edits, hold a temporary brush shortcut. Show the effect name and target family at the cursor. Sample each feature once per stroke, ignore other families, preview while dragging, commit once on release and cancel with Esc. Releasing the shortcut returns to selection. Keep actions in the palette and shortcuts, and keep the Inspector for properties.
7. **Exceptions** dims inherited features without moving the camera. Show a dashed outline and slash for Off, a diamond for custom values and a warning symbol for unresolved or invalid edits. At low zoom, collapse overlapping marks into a count. Zoom or cycle candidates before editing. Never choose an ambiguous target silently.

**Occasional free edge** — Invoke **Place bump or rib on edge** from the palette. Highlight valid spans, preview side and anchor under the cursor and explain rejected fits. Store the placement against the source edge and its oriented reference end. Keep it independent of detection and family defaults.

## What survives an update

| Event | Proposed behavior |
| --- | --- |
| Reopen, move a part on the sheet, or change copy count | Reuse saved detections and overrides. Linked instances show the same treatment in their own poses. |
| Source component added or edited | On request, run detection only for the new or changed components. Read nearby mates as context. Preserve unchanged components’ local feature records. |
| Assembly mate moves or disappears | Recheck affected relationships separately. Flag a lost or changed mate without deleting an unchanged part’s local edits. |
| Feature survives with a unique match | Carry its identity, exclusions, corner or wall choices and parameters forward. Revalidate fit on the updated source. |
| Split, merge, disappearance or invalid fit | Retain the saved edit in review. Show the previous detail and candidate locations. Allow reattachment or explicit discard. Leave unrelated valid effects intact and make unresolved output visible before export. |

Save confirmed detections, manual corrections, defaults, explicit Off states, parameter overrides and unresolved edits in the project. Keep stable IDs on the source component and feature. Prefer persistent source entity IDs when available. Otherwise compare the original local geometry, neighboring edges, wall roles and mate identity. Require an unambiguous one-to-one match. A loop index, exact point or nearest neighbor alone cannot establish continuity. Derive wall identity in component coordinates, before display transforms or generated arcs.

The current app already has component-scoped detection in `src/joints.odin`, effect ownership and exclusions in `src/effects.odin`, and transfer of unambiguous detection overrides in `src/vector.odin`. The current effect key includes a local point and loop number. Importing older projects should preserve their visible treatments and avoid inventing a global default from differently configured components.

## Checks for a native implementation

- Round all slots, exclude two, change the radius and reopen. Both exceptions remain square. Restore one and verify it immediately follows the latest radius.
- Change tab width and verify all notch dimensions stay unchanged. Edit one wall on a flipped linked copy and verify the corresponding source wall and exported profile.
- Reorder source loops, move a feature with stable source identity and split another. Verify the first two keep their edits and only the split requests review. Undo the accepted update and compare the original geometry.
- Verify one stroke creates one undo step and cancel leaves committed and exported geometry untouched. Check that an invalid fit on one edge leaves valid neighbors intact.
- Measure detection targets, geometry visited, bytes copied and GPU uploads for a local edit separately from correctness. At rest, drawing the overlay should require no continuous work.
