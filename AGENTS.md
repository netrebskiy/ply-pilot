# Ply Pilot

## Engineering priorities

- Choose the simplest design that preserves correctness. Remove unnecessary work before adding caches, threads or abstractions.
- Keep one path from 1 to 200,000 items. Delete superseded code when its replacement works. Avoid size-based forks and test-specific workarounds.
- Measure real interactions in optimized builds. For a local edit, track how much unrelated geometry gets visited, copied, rebuilt and uploaded.
- Target 144 Hz, under 4 ms per frame, zero idle CPU and at most 10 MB for an empty app. Paint before D3D startup. Keep I/O and heavy computation off the UI thread.

## Product contracts

- Keep one authoritative model. Route edits and exports through commands that also work headlessly. Preview without changing committed geometry. Cancel cleanly and record one undo step per edit.
- Keep 3D, vector artwork and UI rendering separate. Use GPU stencil parity for closed engravings, preserve holes and clip to receiving parts. Open paths contribute strokes only.
- Linked copies share component geometry and effects while retaining independent poses. Run joint detection only on request.
- Preserve one Arrange Edit mode, left-hand shortcuts and a property-only Inspector. Put actions in the palette and shortcuts.
- Keep analytic geometry and exact SVG/DXF export in `f64` millimeters. Limit in-app edits to planar and prismatic geometry. No external solid kernel.
- Preserve existing `.plyp` projects and save from immutable snapshots.

## Studio isolation and regression testing

- When a change is scoped to Arrange or Instructions, preserve the other studio’s behavior unless the user explicitly requests a change there.
- When changing shared shaders, buffers or rendering infrastructure, verify both studios. Check that CPU and shader buffer layouts agree on field offsets and sizes.
- Test pan, zoom, selection and transforms across consecutive frames. For cached rendering, compare the result with a fresh draw of the same view.

## Working in this repo

- Native Windows app in Odin, one flat `package main` under `src/`. The Fusion 360 exporter is C++17. Use Odin’s bundled libraries or vendor necessary dependencies in `ext/`. No package managers, build generators or network fetches.
- Prefer flat data with explicit ownership and lifetimes. Keep temporary allocations bounded.
- Test observable behavior such as rendered pixels, exported geometry and undo round trips. Keep performance measurements separate from correctness assertions.
- Do not open a separate copy of Ply Pilot unless the user explicitly asks. Use `build.bat dev-build` to compile a development build without launching it.
- Run `build.bat` from the repo root for full verification. Inspect relevant outputs and report what you verified. Run `build.bat fusion` only for exporter changes or an explicit request.
