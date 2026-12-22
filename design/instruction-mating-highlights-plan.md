# Automatic mating highlights for assembly instructions

## What the author should see

Choose **Highlight mating areas** in a saved step. With nothing selected, Ply Pilot highlights the connections being made in that step, on both parts. Selecting a panel narrows the result to its new connections. Selecting a tab and its receiver limits the result to that pair. The author can inspect the result in Step 3D and undo once.

Start with step matching. The current detector already finds the four intended openings in the real example below. Tightening the global clearance would still leave unrelated, correctly fitted joints highlighted.

## Reproduced in Atakebune

I ran the current Instructions detector and highlight commands against a local copy of `D:\[1] Models Conveyor\21 - Atakebune\atakebune.plyp`, version 532. It contains 1,185 bodies, 159 views and 31 pages. At 0.25 mm clearance, detection reported 391 confirmed joints, 10 ambiguous candidates and one interference. These counts describe the baseline, not a correctness target.

**Step 101, view ID 92, page 21** is the first acceptance case. Receiver 290 first appears at step 96. Tabs 84, 85, 87 and 92 are hidden at step 100. At step 101 they appear about 86.23 mm above the receiver. At step 102 they share its translation. Each engages 3.175 mm of material in the installed model.

| Selection in the current app | Marked openings on receiver 290 | Surface patches on 290 | Surface patches across all bodies |
| --- | ---: | ---: | ---: |
| Receiver 290 | 52 | 208 | 416 |
| Four incoming tabs | 4 | 16 | 120 |
| Clear highlights | 0 | 0 | 0 |

I rendered the receiver alone after each command, with identical framing. The three renders contain 52, 4 and 0 distinct orange regions. Selecting the four tabs still writes patches to hidden partners elsewhere. The middle image is a visual reference for this receiver only. It does not establish that the entire step is correct.

Local evidence includes the [receiver selection](../.build/out/mating-baseline/receiver.png), [incoming selection](../.build/out/mating-baseline/incoming.png), [clear control](../.build/out/mating-baseline/clear.png), [joint records](../.build/out/mating-baseline/joints.json), [Instructions trace](../.build/out/mating-baseline/trace.log) and [temporary diagnostic test](../.build/out/mating-baseline/mating_plan_probe.odin). Keep the source project and generated evidence local. The snapshot SHA-256 is `56AC63AB5B7A0256B9C4D81C0C8329988E609535F5F759DD54278911F1767CEB`. Reidentify occurrences if the project has changed.

## 1. Separate physical fit from the assembly step

In `src/instruction_details.odin` the current selection test accepts a confirmed joint when **either** endpoint is selected. It also prefers Arrange results of the same generation, even if they cover only a subset. Fix both issues before expanding geometric detection.

1. Use the existing on-demand Instructions job in `src/joints.odin`. Run it when the author requests highlights and no complete, current result exists. Reuse a complete result only for the same model generation and clearance. Keep scoped Arrange results and cut-layer classification separate. Opening, orbiting and exporting a project must not trigger detection.
2. Resolve first appearance once using `instr_resolve_usage` in `src/instruction_usage.odin`. Compare **positions in saved step order**, since view IDs can run backwards. Work by occurrence, including linked copies. Ignore flat-only bodies, never-shown bodies and contacts with a hidden endpoint in the target view. Follow the existing ghost visibility rule.
3. For each confirmed joint, the first automatic candidate is the later of its two endpoints' first appearances. Require both to be shown there. Do not mark it again merely because both remain visible, or because one reappears. Honor multiple distinct tabs joining the same pair.
4. For an exploded step, compare the two parts' **relative** poses. A shared translation or rotation moves the whole subassembly. A separated tab aligned with its slot that seats in the next view is strong evidence for the current step. Use this check to resolve competing candidates and flag contradictory poses. A missing follow-up view alone should not reject a unique fit. Leave uncertain cases unmarked and explain why.

Start with a single pass over confirmed joints and a lookup of each endpoint's first view. For the whole manual, assign each pair once. Avoid a full model scan for each view.

## 2. Keep physical matches local and explainable

Use the installed model in millimeters. Keep the existing body bounds, tip recognition, mouth loops, wall tracing and clipped area calculations in `joint_prepare`, `joint_tip`, `joint_match` and `joint_patch_area`. Audit false positives against specific failing pairs.

- Require a real tab cross-section entering one opening with compatible opposed walls, positive engagement and finite overlap. Check clearance over the engaged depth. Similar dimensions, nearby hole centers or an Arrange slot flag alone cannot establish a joint.
- Match connected wall spans belonging to the same opening. Keep separate contacts for split faces. The current matcher can sum several areas while retaining only the first span's rectangle. Verify each rendered patch against the actual finite overlap on both surfaces, including cutouts. Keep unsupported geometry ambiguous.
- Collapse duplicate evidence for the same contact. A shared mouth can accept two separate tabs in different regions. Reject competing claims to the same material when geometry cannot distinguish them. Receiver 291, loops 23910 and 23899, provides real examples to inspect before deciding.
- Keep ambiguous and interfering fits out of automatic results. Start with planar through, blind and open slots. Add other joint types only with a real failing example and a geometric test. Leave manufacturing tolerances and Arrange behavior unchanged.

## 3. Make the normal operation one command

Expose the same behavior through the Instructions palette and headless commands. Keep **Highlight whole mating faces** on the same matched pairs. Only the painted extent changes.

- **No selection** applies the active step's automatic matches. **One selected part** filters those matches to that occurrence. **Two selected parts** explicitly request just their confirmed mutual joints, including on a later explanatory step. For a larger selection, limit automatic matches to those touching the selection.
- Add **Highlight mating areas across all steps** once active-step results pass review. Preview counts by step and flag existing authored marks. Preserve authored highlights by default. Keep automatically generated pairs identifiable so a rerun can replace stale automatic marks after reordering without erasing manual work. Treat legacy marks as authored.
- Store installed contact patches on both occurrences. Apply each occurrence's step transform when drawing. Never measure contact from the gap in an exploded illustration. Report matched, ambiguous, interfering and skipped pairs, with a way to inspect the two parts and reason for a skip.
- Build the replacement before committing. Cancel or discard stale background results safely. Apply all changes as one undoable command. A repeat with unchanged results creates no history. Preserve selection, camera, layout, other annotations and the original project format's readability.

## 4. Prove the result visibly on the real project

Use a working copy of Atakebune. Turn the diagnostic test into a repeatable opt-in integration test taking a local project path. Save the view order, occurrence keys, chosen faces, opening IDs, engagement and rejection reasons with each run. Keep fixture IDs in the test only.

1. **Check step 101 without selection and with receiver 290 selected.** On that receiver require exactly the four openings below. Inspect both tab and slot walls. Check the other 48 openings individually for stray color. Explicitly exclude the already seated body 94 and future body 79. Verify that contacts with hidden partners are absent from the saved data.

   | Tab body | Receiver mouth loop | Engagement |
   | ---: | ---: | ---: |
   | 84 | 23474 | 3.175 mm |
   | 85 | 23491 | 3.175 mm |
   | 87 | 23460 | 3.175 mm |
   | 92 | 23477 | 3.175 mm |

2. **Check the sequence.** Render steps 100, 101 and 102. The four connections should appear only in 101. Verify a second sequence on a different receiver, including at least one shared opening and a repeated component. Establish expected pairs by inspecting the model and adjacent steps before comparing detector output.
3. **Check pixels and links together.** Save fixed-camera renders with highlights cleared, current behavior and proposed behavior. Include the full assembly, an isolated receiver, the mating tabs from the reverse angle and a close-up. Compare changed pixels within projected wall masks against the cleared image. Allow a narrow antialiasing boundary. Reject color on unrelated walls, broad panel faces and empty space. Inspect Step 3D, canvas thumbnails, exported PNG and a rendered PDF page at readable scale.
4. **Exercise edits.** Move and rotate an exploded pair, reorder steps, hide an endpoint, undo, redo, save and reopen. Repeat after a scoped Arrange detection. Verify that the same intended surfaces follow each part, stale automatic marks disappear on rerun, and manual marks survive.
5. **Keep small regression cases.** Extend `integration_contact_illustration` in `src/tests_integration.odin`. Retain the 10 mm tab through 3 mm stock test. Add identical neighboring empty slots, a hidden future mate, split walls, a clearance fit, an interference and an ambiguous overlap.

Run `build.bat` from the repository root. Separately measure first detection, warm rerun and one visibility edit in an optimized build. Report elapsed time, candidate pairs, faces visited, patches rebuilt and upload work. Deliver the real-project images with the expected and actual pairs, any missed connections and any unrelated highlights. Require a clean result on the reviewed cases before enabling whole-manual application.
