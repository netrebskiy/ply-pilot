# Editing and rendering at 144 Hz

Run from the repository root on the same laptop, power mode, display refresh rate and window size. Preserve the original project. Use a disposable copy for interactive runs.

1. Run `.\build.bat` for memory tracking, geometry, undo, export and image regression tests.
2. Run `.\tests\performance.ps1` for the Arrange motion & input suite, or `.\tests\performance.ps1 -CheckRecovery` to verify D3D11 device-loss recovery.
3. Record continuous interactions in the app using the Profiler pane (`Start profiling` / `Stop profiling`). Run `.\tests\performance.ps1 -Profile .build/logs/<capture>.csv -Enforce144` to check frame intervals against the 6.9444 ms (144 Hz) budget.

## Profiler panel

Open the Profiler view or search the command palette for **Profiler**:

* Select a graph column to freeze the last 120 samples, then drag along a graph to inspect adjacent frames. Resume to collect new history. CSV recording continues during inspection.
* All timing graphs share a 12 ms vertical scale with 4 ms and 6.94 ms reference lines. GPU queries are matched to their original frame when available.

## Windowed startup

Run `.\build.bat release` from the repository root. It compiles the HLSL in `src/shaders.odin` into `.build/shaders` before Odin embeds the bytecode. Repeat the build after shader changes.

Run `.\tests\startup.ps1` for 50 launches with no project, or `.\tests\startup.ps1 -Project .build\out\drawing.plyp` to include restoration. Each run opens a real window and exits automatically. The script records cumulative milliseconds in `.build/startup-runs.csv`.

Run `.\tests\startup.ps1 -Runs 20 -CheckEmptyMemory` to check private commit and working set at the empty window's ready marker against 10 MiB.
