# Active Step 3D measurements

The complete frame still misses the 4 ms GPU p95 criterion. This run used the working tree on 19209bfd6f1d976deb04ea0072bd1a3c0c0997a1 including the local UI, board and renderer changes.

## Reproduce

Run these separately from the project root. Leave the hardware window unobstructed.

```powershell
.\build.bat shaders
odin test src -collection:ext=./ext -o:speed -out:.build/activeFinal.exe -define:BOARD_PROFILE=true -define:ORBIT_PROFILE=true -define:ACTIVE_PROFILE=true -define:ACTIVE_FRAMES=1000 -define:ODIN_TEST_NAMES=main.profile_board -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=false
odin test src -collection:ext=./ext -out:.build/editor-gallery.exe -define:ODIN_TEST_NAMES=main.test_editor_identity_motion -define:ACTIVE_GALLERY=true -define:ODIN_TEST_TRACK_MEMORY=false
.\build.bat
```

The [raw log](active-3d-results.txt) gives run order, sample counts, median, p95, p99, maximum, frames over 4 ms, first submission through Present, slowest GPU frame with pass times, missing queries, mesh views, pose upload bytes, working set and process peak. Each case warms up for 20 frames and measures 1,000. Six subsequent submissions allow the delayed queries to return. The probe never waits for timestamps. Percentiles use sorted zero-based index floor(n × p).

The single Windows desktop was 1920 × 1080. Windows reported AMD Radeon Graphics 32.0.21030.2001 and NVIDIA RTX 3050 Ti Laptop 32.0.16.2147. D3D11 used the default hardware device. The probe did not record which adapter or its clocks. The power plan was Balanced. DXGI sync deltas use consecutive Present IDs. Present intervals use consecutive returns. Neither measures input-to-photon delay. No 144 Hz desktop was available to verify.

## Cases

Both sizes use two fixtures. L is the original two-column linked assembly. U is a dense 64-column grid of individual components with a different plate width for each. Both use 642 mesh indices per part. Orbit changes yaw by 0.005 radians, pan moves by (2,1) pixels and zoom uses 0.05 wheel units. Direction reverses every 40 frames.

- GUI 0, 1 and 2 are candidate orbit, pan and zoom through the real docked GUI frame with queued commands. CPU includes the frame except time inside Present. The window uses the probe message pump. Physical input, queue depth and scanout are outside the measurement.
- Trials 0/1, 2/3 and 4/5 measure orbit, pan and zoom with the editor full/split. Full uses 1920 × 1080. Split uses the right 960 × 1080 and two stationary native 620 px close-ups on the left. Trials 6 and 7 repeat split orbit after moving one part and then translating all parts independently. Focused CPU includes commands, Canvas preparation and submission without the surrounding docks.
- Each fixed trial alternates which path goes first. Reference forces the original pose transform and disables progressive preparation with Canvas closed to reproduce its original pose preparation. Both paths share eligibility bookkeeping, shader blobs and one process. The first submission in a case can include resource setup. Working sets include resources from prior trials. The reference and candidate in the pose trials both use regular transforms, providing a check on run-to-run variability.
- The GPU outer interval includes the final output copy. The slowest frame's entries are setup, mesh, AO with effects and edges, then remaining passes including resolve, UI and copy. The per-frame residual after subtracting AO includes state changes and effects. Stage percentiles do not add to frame percentiles.

## Changes and checks

The editor tests the packed pose while writing it and retains eligibility alongside the GPU buffer. Any transformed or styled pose, motion, patch, X-ray or rope falls back to full transforms. A retained live body edit also uses the regular path. The closed editor shares the split editor's pose invalidation keys without allocating the Canvas texture. Picking and publication retain their geometry. No resolution, sample count, shading, line, effect or swapchain settings changed.

The gallery test writes eight reference and candidate PNG pairs under .build. It compares complete RGBA readbacks at 1920 × 1080 with 5,000 linked plates. The orbit, reversal, pan, zoom and stop pairs matched, including their PNG hashes. Several frames at the zoom limit produced the same image. The split test separately checks stationary board pixels, one editor mesh view and zero pose uploads. These tests do not establish parity for all possible assemblies or intermediate depth and ID buffers.

An initial optimized reference build measured 7.238 / 7.347 ms GPU p95 on full / split 5,000-part orbit. Its misplaced intermediate markers invalidated the breakdown. Only the outer timing was used. Separate solid-only vertex and score-free pixel shader experiments gave inconsistent additional savings over the identity shortcut in 120-frame trials and were removed. The retained implementation uses the existing shaders. No instancing or draw-order changes were made.

## Fixed viewport results

Times in ms, reference → candidate. The last column counts complete GPU frames over 4 ms out of 1,000.

| Fixture and trial | CPU p95 | GPU median | GPU p95 | Mesh p95 | Present interval p95 | Over 4 ms |
|---|---|---|---|---|---|---|
| 2000L 0 | 0.215 → 0.034 | 4.628 → 3.177 | 9.408 → 9.072 | 4.698 → 4.365 | 10.152 → 9.702 | 577 → 217 |
| 2000L 1 | 0.067 → 0.071 | 3.535 → 3.258 | 9.035 → 9.016 | 4.570 → 4.411 | 9.769 → 9.726 | 432 → 298 |
| 2000L 2 | 0.249 → 0.037 | 3.565 → 3.216 | 9.197 → 9.111 | 4.692 → 4.467 | 10.075 → 9.760 | 418 → 286 |
| 2000L 3 | 0.056 → 0.053 | 3.292 → 3.241 | 9.001 → 9.000 | 4.526 → 4.387 | 9.692 → 9.642 | 275 → 272 |
| 2000L 4 | 0.196 → 0.032 | 3.352 → 3.112 | 9.317 → 8.740 | 4.718 → 4.368 | 10.042 → 9.549 | 356 → 185 |
| 2000L 5 | 0.057 → 0.056 | 3.587 → 3.328 | 9.094 → 9.032 | 4.606 → 4.407 | 9.849 → 9.752 | 442 → 391 |
| 2000L 6 | 0.080 → 0.061 | 3.962 → 3.540 | 9.138 → 9.113 | 4.587 → 4.584 | 9.876 → 9.898 | 493 → 443 |
| 2000L 7 | 0.048 → 0.056 | 3.247 → 3.289 | 8.997 → 9.026 | 4.405 → 4.547 | 9.648 → 9.729 | 255 → 333 |
| 2000U 0 | 0.192 → 0.035 | 5.802 → 5.841 | 7.763 → 7.546 | 4.580 → 4.252 | 8.995 → 9.049 | 853 → 842 |
| 2000U 1 | 0.092 → 0.066 | 5.599 → 6.081 | 7.510 → 7.571 | 4.659 → 4.430 | 8.938 → 8.871 | 796 → 826 |
| 2000U 2 | 0.213 → 0.045 | 5.885 → 5.544 | 7.618 → 7.484 | 4.614 → 4.237 | 8.956 → 8.780 | 904 → 887 |
| 2000U 3 | 0.051 → 0.051 | 5.814 → 5.845 | 7.565 → 7.532 | 4.716 → 4.445 | 8.994 → 8.946 | 838 → 786 |
| 2000U 4 | 0.202 → 0.034 | 5.880 → 5.834 | 7.040 → 7.085 | 4.274 → 4.185 | 8.903 → 8.971 | 915 → 893 |
| 2000U 5 | 0.054 → 0.100 | 5.822 → 5.296 | 7.391 → 7.221 | 4.472 → 4.263 | 8.945 → 8.841 | 917 → 819 |
| 2000U 6 | 0.058 → 0.050 | 6.077 → 5.675 | 7.783 → 7.359 | 4.695 → 4.520 | 9.035 → 8.945 | 870 → 800 |
| 2000U 7 | 0.053 → 0.050 | 5.849 → 5.876 | 7.544 → 7.323 | 4.678 → 4.261 | 8.965 → 8.892 | 838 → 853 |
| 5000L 0 | 0.406 → 0.033 | 5.955 → 5.919 | 7.202 → 7.126 | 5.027 → 4.214 | 8.896 → 9.109 | 997 → 892 |
| 5000L 1 | 0.054 → 0.050 | 6.221 → 5.152 | 7.328 → 6.944 | 5.040 → 4.106 | 8.919 → 8.961 | 1000 → 892 |
| 5000L 2 | 0.387 → 0.033 | 6.006 → 5.979 | 7.258 → 7.120 | 5.048 → 4.220 | 8.942 → 9.027 | 997 → 907 |
| 5000L 3 | 0.096 → 0.067 | 6.242 → 5.999 | 7.388 → 6.955 | 5.083 → 4.113 | 8.773 → 8.933 | 999 → 933 |
| 5000L 4 | 0.382 → 0.037 | 6.170 → 6.130 | 7.290 → 7.223 | 5.049 → 4.212 | 8.948 → 9.066 | 1000 → 943 |
| 5000L 5 | 0.052 → 0.058 | 6.167 → 5.929 | 7.382 → 7.076 | 5.090 → 4.152 | 8.908 → 9.002 | 999 → 901 |
| 5000L 6 | 0.049 → 0.051 | 6.149 → 6.084 | 7.372 → 7.268 | 5.086 → 5.013 | 8.939 → 8.960 | 1000 → 998 |
| 5000L 7 | 0.091 → 0.103 | 6.125 → 6.117 | 7.358 → 7.304 | 5.062 → 5.026 | 8.908 → 8.903 | 1000 → 1000 |
| 5000U 0 | 0.422 → 0.037 | 6.267 → 6.240 | 7.588 → 7.386 | 5.222 → 4.760 | 8.822 → 8.923 | 1000 → 999 |
| 5000U 1 | 0.090 → 0.068 | 6.431 → 6.265 | 7.624 → 7.341 | 5.164 → 4.616 | 8.865 → 8.916 | 1000 → 1000 |
| 5000U 2 | 0.470 → 0.039 | 6.407 → 6.088 | 7.944 → 7.367 | 5.380 → 4.751 | 8.935 → 8.873 | 1000 → 998 |
| 5000U 3 | 0.056 → 0.054 | 6.281 → 6.032 | 7.455 → 7.280 | 5.117 → 4.548 | 8.875 → 8.880 | 1000 → 1000 |
| 5000U 4 | 0.563 → 0.053 | 6.500 → 6.436 | 8.275 → 7.845 | 5.561 → 5.098 | 9.061 → 8.907 | 1000 → 999 |
| 5000U 5 | 0.121 → 0.057 | 6.297 → 6.404 | 8.089 → 7.629 | 5.433 → 4.898 | 8.988 → 8.869 | 1000 → 1000 |
| 5000U 6 | 0.085 → 0.088 | 6.343 → 6.115 | 7.690 → 7.503 | 5.178 → 5.078 | 8.863 → 8.828 | 1000 → 1000 |
| 5000U 7 | 0.054 → 0.060 | 6.335 → 6.223 | 7.562 → 7.566 | 5.155 → 5.127 | 8.904 → 8.917 | 1000 → 1000 |

## Docked GUI

Candidate p95 in ms for the default 787 × 1,020 editor with Canvas and docks in the 1,920 × 1,080 client.

| Fixture | Interaction | CPU | GPU | Present interval |
|---|---|---|---|---|
| 2000L | Orbit | 0.504 | 9.692 | 10.406 |
| 2000L | Pan | 0.498 | 9.706 | 10.457 |
| 2000L | Zoom | 0.561 | 9.731 | 10.428 |
| 2000U | Orbit | 0.558 | 8.06 | 8.997 |
| 2000U | Pan | 0.493 | 7.665 | 9.02 |
| 2000U | Zoom | 0.438 | 7.639 | 8.986 |
| 5000L | Orbit | 0.6 | 7.079 | 8.944 |
| 5000L | Pan | 0.592 | 7.129 | 8.962 |
| 5000L | Zoom | 0.621 | 7.008 | 8.756 |
| 5000U | Orbit | 0.611 | 7.194 | 8.842 |
| 5000U | Pan | 0.541 | 7.167 | 8.832 |
| 5000U | Zoom | 0.559 | 7.261 | 8.818 |

## Interpretation

All 64 focused cases returned 1,000 valid outer and stage samples apiece. Every warm split case drew 1,000 mesh views in 1,000 frames with two visible close-ups and no pose uploads. The [reference and candidate images](active-3d-images.zip) contain eight matching PNG pairs.

For 5,000 linked parts in split orbit, mesh p95 fell from 5.040 to 4.106 ms. The residual effects and edges interval excluding AO was 2.115 ms p95. With one part moved, mesh p95 was 5.013 ms. With all parts translated it was 5.026 ms. The shortcut therefore loses most of its benefit after a single edit. The worst candidate split orbit frame (5852) took 10.230 ms, including 6.014 ms mesh and 3.466 ms AO, effects and edges. First submission through Present in that trial was 6.439 → 6.289 ms.

Full-width orbit working sets in MiB were 349.0 → 349.2 at 2,000 linked parts and 684.1 → 684.6 at 5,000. Split orbit was 349.2 → 349.2 and 684.6 → 684.6 respectively. Dense 5,000-part split orbit was 733.3 → 733.3. These process readings cannot isolate the cost of the retained buffers. Median DXGI sync remained about 8.35 ms. All six 5,000-linked camera cases saw higher Present interval p95 by 0.042–0.213 ms. Two 2,000-unique cases also had slightly higher GPU p95. These shifts remain unresolved.

This is one long pair per fixed workload plus shorter exploratory runs. The planned five independent pairs, wall-clock input replay, physical input latency, queue depth, intermediate coverage and ID comparisons, and paired timings across the full interaction matrix remain open. The full test suite covers correctness separately. No release or 144 Hz claim follows from this run.
