# Mating highlight verification

## Stand rails and pin assembly · 22 December 2026

The [contact plan](instruction-mating-contact-plan.md) specifies the regions. The [local comparison](../.build/out/guided/comparison.html) uses fixed-camera renders from the application. The baseline command produced zero patches on both steps. The comparison control clears the patch list while keeping the camera, part visibility and poses fixed.

| Saved step | Expected and verified | Exclusions |
| --- | --- | --- |
| 26 · view 166 | Each G1 rail has 14 pairs of faces on G2 and four pairs on each of four crosspiece layers. All 60 pairs matched the independently measured areas within 0.002 mm². | All six long support strips and their G2 footprints stayed clear. |
| 32 · view 160 | Four G8 stem faces engage the G9 slot. The G9 outer wall fits the E12 bore with 0.200233 mm radial clearance over 3.175 mm. All five face pairs share one color. | Both sides of C and D stayed clear. No paint bridges the air gap. |

Two working copies contained 1,185 bodies and 154 views. Their SHA-256 hashes were `805A0233257C0F8DC6A438FC8674491962A20352863DC951EB71444CEC11D087` and `A5DD7E001649DA7BEEDDB50EE4D5B581C0AFC9250378F274DBCC61DD2636C136`. All 16 PNG controls and renders, both exported PNG pages and both PDF files matched byte for byte across revisions. Checks included selected steps, unchanged rerun, undo, redo, save and reopen, active-step regeneration and hiding G9. On the second copy a separate probe checked steps 25, 27, 31 and 33. The pin participates in a different joint in step 33.

- [Before 26](../.build/out/guided/step-26-before.png), [after 26](../.build/out/guided/step-26-after.png) and [page 6](../.build/out/guided/proof-26.pdf)
- [Before 32](../.build/out/guided/step-32-before.png), [after 32](../.build/out/guided/step-32-after.png) and [page 7](../.build/out/guided/proof-32.pdf)
- [Optimized trace](../.build/out/guided/perf.log), [second revision](../.build/out/guided/recheck.log) and [pixel differences](../.build/out/guided/pixels.txt)

One optimized headless run took 263 ms cold, 12 ms warm and 33 ms to refresh after hiding G9. The command timings include scenario invariant checks. The broad phase produced 1,946 unordered pairs. The existing tip pass visited 21,650 cap faces and tested 1,474,092 receiver faces. These counters exclude the new strip intersections. The renderer uploaded 8,640 bytes of patches for step 26 and 480 bytes for step 32.

The new path supplements existing detection. It handles finite planar strips, supported quarter-round trims and complete coaxial cylindrical walls. Partial cylinders and arbitrary curved boundaries remain unsupported by this path. The reviewed steps passed. The other 152 steps have not all had individual visual review.

Run the opt-in test on a local copy with the same occurrence and view IDs.

```powershell
$env:PLY_MATING_GUIDES = (Resolve-Path -LiteralPath '.build/out/guided/source.plyp').Path
odin test src -o:speed -collection:ext=./ext -out:.build/test-guides-opt.exe -vet -strict-style -define:TEST_EXECUTABLE=true -define:MATING_PROFILE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=main.mating_atakebune_guides
```

## Earlier fixtures

The local acceptance project is a copy of Atakebune version 532. The [original plan](instruction-mating-highlights-plan.md) records its hash, baseline and camera setup. The rib and lock review uses a newer working copy identified below. Body IDs are occurrence indices. Tests use saved step order independently of view ID.

## Rib and lock review

The local working copy for steps 5 and 6 has SHA-256 `E8DA671CA22D5EC9E8E4385E276E8C4B58611E224E4CCF1068F1722FA4CC726D`. Use `instr Select 191`, `instr Select 190 add` and `instr Selected_Contacts`. The second run leaves history unchanged.

| Step | Expected | Observed |
| --- | --- | --- |
| 5 | Eight ribs, each with one open notch and one small tab | 16 joints and 128 patches across both sides |
| 6 | Ten locks passing through ten upright holes | 10 joints and 80 patches across both sides |

On step 5 the detector follows the two notch walls, the seat and the single shoulder that bears against the deck. On step 6 the straight portion of each locking tongue fits through the upright. The test checks that each of the four patches on each lock stays inside the upright's 3.175 mm thickness. It excludes the deck, the lock head and the rounded end.

- Step 5 [before](../.build/out/mate56/detail-5-saved.png), [after](../.build/out/mate56/detail-5-after.png) and [full assembly](../.build/out/mate56/step-5-after.png)
- Step 6 [before](../.build/out/mate56/detail-6-saved.png), [after](../.build/out/mate56/detail-6-after.png) and [full assembly](../.build/out/mate56/step-6-after.png)

To reproduce these renders using the local copy, run the following from the repository root.

```powershell
$env:PLY_MATING_PROJECT = (Resolve-Path -LiteralPath '.build/out/mate56/source.plyp').Path
odin test src -collection:ext=./ext -out:.build/test56.exe -vet -strict-style -define:TEST_EXECUTABLE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=main.mating_atakebune_locks
```

## Reviewed deck contacts

| Step | Receiver | Expected tab → opening | Observed |
| --- | --- | --- | --- |
| 84 | 291 | 190 and 191 → 23899 | Both halves of the opening, six receiver patches |
| 85 | 291 | 3 and 4 → 23910, 10 → 23921 | All three tabs, ten receiver patches |
| 100 | 290 | 94 → 23483 and 23492, 97 → 23459 and 23468 | Four openings, 16 receiver patches |
| 101 | 290 | 84 → 23474, 85 → 23491, 87 → 23460, 92 → 23477 | Four openings, 16 receiver patches |
| 102 | 290 | None | No receiver patches |

The test checks each endpoint's occurrence key, local face and contact origin. Bodies 190 and 191 are instances of component 129. They move from hidden to 78.70 mm above the receiver in step 84 and seat in step 85. Bodies 3 and 4 are instances of component 6 and appear in step 85. Each pair occupies separate regions of a single opening.

For step 101 the test projects all 52 installed openings onto the isolated receiver. It compares orange pixels with a cleared render, allowing 0.75 pixels per coordinate at expected wall edges. All 108 changed orange pixels fell within the four expected openings. The other 48 stayed clear. The four joints engage 3.175 mm each. Selecting the deck produces 32 patches across both sides. Selecting the incoming group or nothing also includes four interlocking joints with the upright walls, giving 72 patches in total. The old deck selection wrote 416 patches.

## Earlier baseline before notch and rounded lock detection

Preview matched 380 joints across 159 steps. It skipped 10 ambiguous fits, one interference and 11 hidden endpoints. Repeating after application and after reopening the saved copy created no changes. The table above lists the manually reviewed cases. The remaining matches have not been individually reviewed.

In one optimized headless run, the first command checked 3,892 directed candidate pairs, visited 21,650 cap faces and made 1,358,178 receiver face visits across candidate tips. These are visits, including repeats. Later commands reused the detection result. Timings include command processing and history, with rendering measured separately by patch upload size.

| Operation | Time | Patch work | GPU patch upload on next draw |
| --- | ---: | --- | ---: |
| First detection and highlighting | 24.98 ms | 32 installed | 1,536 bytes |
| Unchanged rerun | 0.29 ms | 32 compared, no replacement | 0 bytes |
| Hide body 84 | 15.15 ms | Visibility only | No intermediate draw |
| Refresh after hiding | 6.60 ms | 24 installed | 1,152 bytes |

The first detection runs on the worker pool. The headless command waits for completion. Visibility editing and the changed refresh exceeded the 4 ms interaction target. These single-run timings are observations, not correctness thresholds.

## Local images and records

- [Earlier behavior](../.build/out/mating-baseline/receiver.png), [cleared control](../.build/out/mating-check/clear.png), [automatic result](../.build/out/mating-check/automatic.png) and [receiver selected](../.build/out/mating-check/receiver.png)
- [Step 84](../.build/out/mating-check/step-84.png) and [step 85](../.build/out/mating-check/step-85.png), with [shared opening 23899](../.build/out/mating-check/deck-84.png) and [shared opening 23910](../.build/out/mating-check/deck-85.png)
- [Step 100](../.build/out/mating-check/step-100.png), [step 101](../.build/out/mating-check/step-101.png) and [step 102](../.build/out/mating-check/step-102.png)
- [Reverse view](../.build/out/mating-check/tabs.png), [tab close-up](../.build/out/mating-check/close.png), [Step 3D and Canvas](../.build/out/mating-check/canvas.png), [PNG](../.build/out/mating-check/page.png), [PDF](../.build/out/mating-check/page.pdf) and [rasterized PDF page](../.build/out/mating-check/pdf-render.png)
- [Detection, placement and timing trace](../.build/out/mating-check/trace.log)

## Reproduce

Run `build.bat` for the normal suite. To include the local fixture, set `PLY_MATING_PROJECT` to an absolute path to the working copy. The opt-in test expects the version above and writes to `.build/out/mating-check`. It saves a separate project, reopens it and repeats the whole-manual command. Render the exported PDF separately with a PDF reader.

```powershell
$env:PLY_MATING_PROJECT = (Resolve-Path -LiteralPath '.build/out/mating-baseline/source.plyp').Path
New-Item -ItemType Directory -Force .build/out/mating-check | Out-Null
odin test src -o:speed -collection:ext=./ext -out:.build/mating-profile.exe -vet -strict-style -define:TEST_EXECUTABLE=true -define:MATING_PROFILE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=main.mating_atakebune > .build/out/mating-check/trace.log 2>&1
```
