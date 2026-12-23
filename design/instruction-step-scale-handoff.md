# Optimize Instructions Studio for 1,000 visible steps

Work in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md`, [the Instructions optimization plan](instruction-step-scale-plan.md) and [the history handoff](delta-undo-and-versioning-handoff.md). Implement and verify the rendering and navigation work end to end. Use your judgment on the design and let measurements guide the tradeoffs.

## What should feel different

On a **2,000–5,000-part assembly**, press Shift+E and see the new step on the next presented frame. Capture should feel equally fast at step 10 and step 1,000. Zoom out until every step is visible, pan across the manual, then zoom back into the step under the pointer. Keep the active Step 3D pane responsive throughout.

The optimized 5,000-linked-plate probe spent 222 ms median on CPU preparation alone with 1,000 visible steps. The default page strip also hit the zoom floor with only 638 steps visible. Address both problems.

## Where to start

1. **Prove the board can draw 1,000 distinct images cheaply.** Exercise the real D3D11 path with prepared images, paper, overlays and selection. Decide whether to reuse an image before calling `instr_tile`. Batch textured rectangles in painter order. Skip hidden Step 3D preparation and reuse a stationary editor pane independently of board movement.
2. **Connect retained images to real edits.** The history work owns committed state, step inheritance, undo and persistence. Build on the current checkout, including changes in progress. Use stable IDs for placement and the actual rendering inputs for image reuse. A shared override owner alone misses differences in camera, ropes and effects. Keep previews and GPU resources outside history.
3. **Refine by screen size.** Generate small images during authoring and sharper ones on demand. Prioritize visible content, bound memory and background work, and keep a valid lower-resolution image visible during refinement. Handle rapid zoom reversal, cancellation, stale results and device recovery. Return to idle when settled.
4. **Make every step reachable.** Fit the actual authored layout. Offer a reversible wrapped overview when the long strip makes steps too small to recognize. Keep drawing, hit testing and pointer anchoring consistent. Preserve saved positions, reading order and print output.

Show edits live. Use full geometry for picking and publication. Pursue mesh instancing or spatial acceleration if individual views remain expensive after removing repeated work.

## Prove it works

Capture A as B, move one part in B, undo twice and redo twice. Matching steps should share pixels. Editing B should refresh only B and its dependents. Repeat across a page boundary, during a save and after version checkout. Check rendered pixels, insets, maps, engraving holes and exports.

Run `build.bat` from the repo root. Separately profile optimized builds at both target sizes with cloned and distinct views. Aim for **under 4 ms of frame work and sustained 144 Hz**. With current images resident, board navigation should visit zero bodies and issue zero board mesh draws. Verify actual presentation intervals with Step 3D hidden and visible.

Report before-and-after results for capture, first feedback, warm navigation, cold preview coverage and memory. Separate command time from first redraw so any remaining bottleneck is clear. Include what you verified and any outstanding limits.
