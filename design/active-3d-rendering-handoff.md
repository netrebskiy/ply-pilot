# Get Ply Pilot’s active 3D renderer under 4 ms

Work in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md`, the [approved rendering plan](active-3d-rendering-plan.md) and the [Instructions board measurements](instruction-board-measurements.md). Implement and verify the optimization end to end. Build on the current checkout, including work in progress. You own the design. Let the measurements guide which changes you keep.

## What should feel different

Orbit, pan and zoom through a 2,000–5,000-part assembly at full visual quality. Opening Canvas beside Step 3D should feel just as responsive as working with it closed. Moving one part, picking a face or capturing a step should remain immediate.

Target **under 4 ms p95 for the complete GPU frame** at 1920 × 1080 during each camera interaction, with the editor full size and split with Canvas. Include the final output transfer. Keep CPU work under 4 ms p95 and preserve or improve input latency and performance throughout the app.

## Where to start

The previous work separated Canvas and Step 3D invalidation. During a warm orbit, the stationary board now costs zero mesh draws and zero pose uploads. Preserve that behavior and the native-resolution close-ups.

**Start with the mesh pass.** In the optimized 5,000-linked-plate probe with two stationary close-ups, the complete GPU frame took 5.84 ms median and 7.24 ms p95. The mesh pass alone took 4.03 ms median. Ambient occlusion and resolve each took less than 0.3 ms median in a separate run. The diagnostic timestamps were added in an isolated build. The plan describes their placement.

My first experiment would be to reuse the identity-pose shortcut in `src/instruction_board.odin` for eligible editor views. Track eligibility when preparing or editing poses in `src/view_3d.odin` so camera motion needs no body scan. Compare an untouched assembly, one moved part and many independently posed parts.

Then separate vertex work, pixel shading and analytic edge costs. The renderer already submits the solid mesh in one indexed draw. Test shared geometry or instancing if repeated data dominates. If cost follows screen coverage, follow that evidence instead. Include a dense assembly and unique parts alongside the linked-plate fixture.

## Prove the result

- Compare identical camera traces and rendered frames against the starting build, including motion, reversals and the first frame after stopping. Preserve full resolution, 4× MSAA, shading, edges, engraving holes, selection, ropes and live effects. Keep picking and publication exact.
- Run paired optimized benchmarks for both assembly sizes. Check slow frames, first feedback and the interaction matrix in the plan. Keep only changes that preserve image quality and avoid repeatable slowdowns elsewhere.
- Run `build.bat` from the repository root. Verify the full app as well as the focused probe. Measure presentation intervals separately from GPU time. The last display synchronized at 120 Hz, so confirm 144 Hz on capable hardware if available.

Leave the working implementation, regression tests and reproducible measurements in the repo. Report before-and-after CPU, GPU, presentation and memory results, what you verified, and any remaining bottleneck. If the target remains out of reach, quantify the limiting pass and keep full visual quality.
