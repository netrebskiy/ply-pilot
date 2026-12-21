# Instructions Studio implementation and verification

The [controls guide](instruction-controls.md) describes the current workflow. The [repair plan](instructions-fix-plan.md) includes the original findings and acceptance criteria. This report covers the working tree based on `369ded8`, including the Instructions changes already present when the repair began.

## Reproduce

Run from the repository root on Windows. The build creates the editable fixtures, native captures and exports. The second command uses the Windows PDF engine to render the finished files and runs the [camera script](../tests/scripts/instruction-camera.cmd). Generated links below refer to this checkout.

```powershell
.\build.bat
powershell.exe -NoProfile -File tests/instruction-proof.ps1 -All
```

**179 tests passed** with memory tracking. [Build log](../.build/stepfix/final.log) · [Independent render log](../.build/stepfix/final-proof.log). The intentional missing-directory save test logs a file creation error. The restored [offset fixture](../tests/golden/offset-objects.plyp) matches the parent of `369ded8` byte for byte. Its Git blob is `5a47172843501fcdb506e316002a74413949ddf1`. No private copy is required. The run used the working tree. A separate clean checkout was not exercised.

The final build, optimized interaction timings and PDF proofs include the corrected depth sampling. The startup and idle results were taken before that shader change. The empty window does not initialize the scene renderer.

The saved baseline includes the [original working diff](../.build/repair/before/working.patch), [source snapshot](../.build/repair/before/src), [manual](../.build/repair/before/reverse/manual.pdf), [arrow sample](../.build/repair/before/instruction_art/art.pdf) and [build log](../.build/repair/before/build.log). Baseline files and timing logs are local to this run. A normal build recreates the current fixtures. The sample commands and pointer traces live in [the integration tests](../src/tests_integration.odin). The saved projects retain camera, roll, visibility, poses, page layout and spline geometry.

## What changed

| Area | Ownership and removed work |
| --- | --- |
| Both canvases | [Canvas gestures](../src/canvas.odin) own snap stage, pivot, axis, typed input, hold timing, release, cancellation and confirmation. The separate Instructions snap field and 2D transform key and motion branches are gone. Arrange alignment shares the finish path and dropped its unused starting position in millimeters. Arrange still computes manufacturing constraints, edge references and alignment offsets. Instructions still applies page membership, spacing, scale and D insertion. |
| Step 3D | A drag stages selected view and part overrides by key. The committed array stays intact. Save no longer substitutes an old array during a drag. Normal and trackball picking stay in 3D. The same prepared appearance feeds rendering and picking. The redraw key includes poses in viewport order so a step shown in both panes cannot cancel its own motion. |
| Curves | [One knot array](../src/rope.odin) holds all ropes. Each detail owns a range and a closed flag. The old four-point selection survives as a script adapter. INS8 and INS9 cubics become two Free knots. INSA and INSB store ranges for manual and automatic maps. INSC and INSD keep the same record size and add color, visibility and fade settings. Editing uses a transient copy of the active route at gesture start. Subsequent motion updates the affected knots and spans. A retained viewport uploads the contiguous changed span range. Widely separated edits can include unchanged spans between them. |
| Publication | Arrow and inset payloads have typed helpers. The shaft and head share cross-sections and distance-based opacity. PNG and PDF use one opacity mask per arrow. Sheet maps fill closed cut contours using the same parity sweep as engraving. The PDF writer fills each page’s map triangles together to keep their shared edges invisible. Sheet letters identify the stock. |
| Rendering | Both views still use the base plywood shader. Depth-writing parts and ropes precede AO. Ghosts, X-ray and guides follow. The previous 14 px radius and fixed 16 px export guard are gone. The shared 12-tap pass uses 4 mm, capped at 128 px. PNG and PDF reserve up to 130 px per side around 1,536 px interiors. Sampling uses full-image coordinates. Shading is screen-space and can weaken near a viewport edge. |
| Large layouts | Each group of 64 consecutive frames has one bounding box including its outgoing link. The same query drives drawing, links, selection and insertion for every document size. It preserves links crossing the viewport and moving frames. The groups are internal bounds only. Selection remains flat. |

The document, command routing, and render inputs are shared. Arrange, instruction arrows and 3D ropes share curve picking, selection filters, gestures and overlays. Step 3D projects the active route into temporary screen coordinates with knot identities intact. The rope command applies the result to the 3D knots. Orbiting leaves the saved geometry untouched.

## Measured performance

The [optimized probe](../src/tests_instruction_profile.odin) uses a 960 × 540 hardware D3D11 render target, warm-up frames and 32 measured samples per interaction. The machine lists an NVIDIA GeForce RTX 3050 Ti Laptop GPU and AMD Radeon Graphics. The probe reports hardware rendering but does not identify the selected adapter. Run after the normal build has compiled the shaders.

```powershell
odin test src -out:.build/instruction-profile.exe -collection:ext=./ext -o:speed -vet -strict-style -define:INSTRUCTION_PROFILE=true -define:TEST_EXECUTABLE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_NAMES=main.profile_instruction_frame,main.profile_instruction_scene,main.integration_instruction_move_sizes,main.integration_instruction_usage_sizes
```

[Original timings](../.build/repair/baseline.log) · [Current timings at 1, 10,000 and 200,000](../.build/repair/verified-performance.log). Values below are milliseconds at 200,000 canvas **frames** showing the three-body cabinet. The dense pan displays 32 frames, the other cases six. The box test covers the selection query. Move and insertion sample motion during the gesture. The timings exclude initial indexing and the final undo snapshot.

| Interaction | Original CPU median / p95 | Current CPU median / p95 / worst | GPU median / p95 | Readback median |
| --- | --- | --- | --- | --- |
| Pan | 5.828 / 6.223 | 0.122 / 0.194 / 0.245 | 2.092 / 3.756 | 4.499 |
| Dense pan | 6.346 / 7.103 | 0.158 / 0.268 / 0.273 | 1.339 / 3.406 | 2.863 |
| Box | 7.264 / 8.678 | 0.093 / 0.145 / 0.155 | 0.148 / 0.165 | 1.131 |
| Move | 5.679 / 6.084 | 0.085 / 0.113 / 0.133 | 0.415 / 0.609 | 1.230 |
| Hold D | 7.963 / 9.159 | 0.098 / 0.123 / 0.133 | 0.310 / 0.393 | 1.089 |

- The separate first-use probe counts **occurrences**. Resolving 200,000 took 13.125 ms. A single update averaged 35.4 ns. The full pass exceeds the 4 ms frame-work budget.
- The pulley probe recorded 0.038 ms CPU median for moving one part and 0.027 ms for hide/show. On the last sample it uploaded 288 bytes for the three poses and 12 bytes for visibility respectively. Moving an end tangent touched one knot and uploaded one 64-byte span on both 2-knot and 32-knot routes. CPU median was 0.023 and 0.025 ms. The [earlier full-buffer trace](../.build/repair/profile-final.log) uploaded 1,984 bytes for 32 knots.
- Orbit with AO recorded 0.326 ms median and 0.626 ms p95 for the pass, with a full-frame GPU median of 0.928 ms. GPU timestamps are delayed. Power state and scheduling affect these short runs. The separate synthetic route exported at 150, 300 and 600 DPI in 83.28, 95.17 and 172.55 ms.
- **Failed memory target.** Three optimized empty launches reached ready in 8.02 ms median. Peak values across the ready samples were 4.45 MiB private and 11.03 MiB resident. A separate isolated empty launch used 0 ms measured CPU over four seconds and 12.09 MiB resident after settling. [Startup](../.build/repair/startup.csv) · [Idle](../.build/repair/idle.log).
- **Untested.** Presentation cadence at 144 Hz, 200,000 visible 3D bodies, peak per-edit temporary memory, total rim candidates and per-chunk GPU memory were not measured. CPU stops after draw submission. Readback includes staging and waiting. These numbers cannot establish presentation latency.

## Visual verification guide

Open the editable [two-page manual](../.build/out/reverse/manual.plyp), [pulley](../.build/out/pulley.plyp), [contact fixture](../.build/out/contact.plyp) and [arrow example](../.build/out/instruction_art/art.plyp). Use the saved framing for print comparisons. Review at reading size and then inspect crops at 100%. The manual uses a cabinet with two holes. The tab and slot close-up is a separate project because the cabinet has no matching joint.

| Check | Result and evidence |
| --- | --- |
| Reverse order, sheets and first use | **Passed.** Compare the [canvas](../.build/out/reverse/canvas.png), [150 DPI manual](../.build/out/reverse/manual.pdf), [300 DPI manual](../.build/out/reverse/manual-300.pdf), [sheet A](../.build/out/sheet-a.png) and [sheets B and A](../.build/out/sheet-b-a.png). Tests cover hide, restore, first appearance, migration undo and fill area with cutouts. Only sheet letters remain. |
| Move and reorder | **Passed.** Follow [move](../.build/out/reverse/order-move.png), [hold D](../.build/out/reverse/order-insert.png), [release](../.build/out/reverse/order-release.png), [confirm](../.build/out/reverse/order-confirm.png) and [undo](../.build/out/reverse/order-undo.png). Links are clipped across sheet strips. The editor allows overlapping manual placements. A held-D insertion changes order without repacking authored frames. |
| Manual camera | **Passed.** [Orbit preview](../.build/out/camera-proof/pending.png). Before, preview and undo PDFs were byte-identical. [Committed PDF](../.build/out/camera-proof/committed.pdf) differed. A separate test saves and reloads during a part drag and a tangent drag. |
| Both mating faces | **Passed.** Inspect the [exploded pair](../.build/out/joint-exploded.png), [3 mm contact](../.build/out/joint-Contacts.png), [whole feature](../.build/out/joint-Features.png) and [cleared](../.build/out/joint-Clear_Contacts.png). The native test samples each millimeter of the 10 mm tab after motion and rotation. |
| Threading and sag | **Passed for the scripted route.** [Rim snap](../.build/out/route-snap.png) → [tangents](../.build/out/route-handles.png) → [sag](../.build/out/route-sag.png) → [reopened](../.build/out/route-finished.png) → [second angle](../.build/out/route-side.png). The test snaps a rotated, translated guide via GPU picking and sets remaining centers by command. It checks both straight bores and the unchanged wrap. [Print PNG](../.build/out/pulley.png) · [PDF](../.build/out/pulley.pdf). A pointer-only replay of every rim is untested. |
| Arrow, inset and standalone page | **Passed.** Compare [arrow PNG](../.build/out/instruction_art/art.png) and [independent PDF render](../.build/out/instruction_art/proof-1-150.png). Shaft samples cover forward, reversed and short fades at both DPIs. The [manual detail](../.build/out/route-page.png) shows the parent pose and effects in both details. Check the [detail Inspector](../.build/out/detail/editor.png) and [printed details](../.build/out/detail/detail.pdf) for the absence of automatic checkmarks. [Page 2](../.build/out/reverse/proof-2-150.png) and [standalone page](../.build/out/reverse/subset-1-150.png) produced identical lossless images. |
| AO on the joint | **Passed for static views and alpha.** Inspect [off](../.build/out/joint-off.png), [previous shader](../.build/out/joint-baseline.png), [current shader](../.build/out/joint-on.png), [absolute red-channel difference ×8](../.build/out/joint-delta.png), [1 mm lift](../.build/out/joint-lift-1.png), [6 mm lift](../.build/out/joint-lift-6.png), [half zoom](../.build/out/joint-half.png) and [double zoom](../.build/out/joint-double.png). The baseline uses the saved shader binaries and old strength on the newly added test fixture. The test checks every pixel’s alpha with AO on and off. The first implementation mixed subpixel depth samples, darkening all 640 pixels in a tilted flat reference strip by more than one red level. The corrected pass uses one consistent subpixel index and the same check now finds zero. [Earlier difference](../.build/repair/ao-before-sample-fix.png). A calibrated shadow profile and continuous orbit flicker remain untested. |
| AO export seams | **Passed for the shifted viewport test and inspected crops.** Compare [600 DPI PNG crop](../.build/out/contact-png-detail.png), [independent PDF crop](../.build/out/contact-detail.png) and [full PDF](../.build/out/contact-600.pdf). The negative-origin test checks a 690 × 390 interior against an unshifted render, allowing fewer than 150 red-channel differences larger than one level. An exhaustive comparison of every printed chunk edge remains untested. |

## Step editing checks

The [optimized pulley run](../.build/stepfix/perf.log) measured a median 0.028 ms CPU submission and 0.233 ms GPU time for a part move at 960 × 540. That small scene uploaded 288 bytes of poses on its last move. A knot edit on the 32-knot rope uploaded 64 bytes. These timings exclude display latency.

Run `build.bat` and then `powershell.exe -NoProfile -File tests/instruction-proof.ps1 -All` from the repository root.

- Open the [part Inspector](../.build/out/camera-proof/selected.png). Verify that Fade and X-ray can be toggled separately. Select a different step and check that its settings are unchanged.
- Compare [spline controls](../.build/out/camera-proof/rope.png) with the [hidden rope](../.build/out/camera-proof/hidden.png). Pick a tangent line and use G, R or S. Undo and redo while staying in Edit mode. Scrub Diameter and enter a color.
- Compare the [default engraving](../.build/out/markings/bend.png) with the [purple engraving](../.build/out/markings/custom.png). The scores should stay black. The [linked parts](../.build/out/flat_artwork/step.png) show the same projected artwork in two different inks.
- Keep the active step visible on the canvas. Move two selected parts together with G. Both views should move on every pointer update. Esc should restore the initial pose. Confirming should keep the last preview. The test `integration_step_live_move` checks these frames and compares the original model between studios with a matching camera.
- Check [the sheet maps](../.build/out/sheet-b-a.png) at 150 DPI. Verify continuous blue fills, empty holes, faint removed parts and sheet letters only.

## Shared spline Edit checks

Run `build.bat` to regenerate these captures from `integration_spline_edit`.

1. Compare [Edit](../.build/out/spline_edit/edit.png) with [Layout](../.build/out/spline_edit/layout.png). Check that the rope lies beneath the controls in Edit. Layout should dim the rope in Step 3D and leave the printable step unchanged.
2. In Edit, cycle **1–5** and use **Ctrl+A** in each mode. The step and selected parts should stay unchanged. Check [path selection](../.build/out/spline_edit/path.png) and try adding and subtracting anchors with Shift and Ctrl.
3. Compare the [rotate](../.build/out/spline_edit/rotate.png), [scale](../.build/out/spline_edit/scale.png) and [alignment](../.build/out/spline_edit/align.png) guides. Cancel rotation and scaling. Confirm center alignment with Enter, orbit to check depth, then undo once.
4. Check the [snap marker](../.build/out/spline_edit/snap.png) with **G → C**. Snap a tangent to another knot and orbit to confirm they meet. Undo should restore the tangent and Handles mode.
5. Edit an arrow on the canvas. Click the rope in Step 3D and press **G**. Only the [rope](../.build/out/spline_edit/focus.png) should move. Cancel and press **Tab** to edit its knots.

## Canvas item controls

Run `build.bat` to regenerate the captures from `integration_canvas_item_guides`.

1. Compare the empty background of [Arrange](../.build/out/canvas_items/arrange.png) and [Canvas](../.build/out/canvas_items/selected.png) at matching zoom. Each grid tracks its document origin. The paper stays white.
2. Compare the [selected curve](../.build/out/canvas_items/selected.png) with its [quarter turn](../.build/out/canvas_items/rotate.png). Its local frame is deliberately offset. The test checks all four transformed points, undo and a [custom tail pivot](../.build/out/canvas_items/pivot.png).
3. Check [Shift-move](../.build/out/canvas_items/move.png), [edge alignment](../.build/out/canvas_items/edge.png) and [center alignment](../.build/out/canvas_items/align.png). Release R during a move and check that the item stays in place. One undo should restore the entire gesture.
