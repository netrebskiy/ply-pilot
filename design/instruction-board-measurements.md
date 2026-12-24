# Instructions board measurements

Use **Frame canvas** (Shift+F) for the authored layout and **Toggle wrapped overview** in the palette for a temporary page grid. Toggle back to restore the previous framing. Zooming into a step at 0.9 px/mm returns to authored coordinates with the pointer anchored on that step.

## Orbit with a stationary canvas

The renderer keys the published canvas separately from the Step 3D camera, hover and selection. When only the editor changes it clears the editor viewport and reuses canvas color, including native close-ups and vector artwork. A board that previously used the single-sample navigation surface is drawn once into the retained multisampled target on the first editor change. Tool overlays and UI still composite each frame. Moving the board, changing its content or editing a visible part can require new rendering.

The [orbit probe](../src/tests_board_profile.odin) uses a fixed 960 × 1080 editor in a 1920 × 1080 hardware window, six captured steps and the same camera orbit in each condition. Each row measures 120 frames after 20 warmup frames. The closed condition leaves the canvas area empty. The probe includes canvas UI, excludes surrounding dock panels and measures consecutive Present returns. Other builds were active. Times are medians in milliseconds.

| Linked parts | Visible steps | GPU before | GPU after | CPU after | Present interval after |
|---|---|---|---|---|---|
| 2,000 | Closed | 4.904 | 6.225 | 0.215 | 8.375 |
| 2,000 | 6 at 192 px | 3.589 | 5.936 | 0.055 | 8.349 |
| 2,000 | 2 at 620 px | 8.178 | 5.162 | 0.049 | 8.361 |
| 2,000 | 1 at 960 px | 4.816 | 5.491 | 0.046 | 8.366 |
| 5,000 | Closed | 6.156 | 6.043 | 0.399 | 8.350 |
| 5,000 | 6 at 192 px | 6.090 | 5.914 | 0.067 | 8.341 |
| 5,000 | 2 at 620 px | 9.127 | 6.075 | 0.056 | 8.344 |
| 5,000 | 1 at 960 px | 6.742 | 6.314 | 0.055 | 8.343 |

For both sizes, the two-close-up case fell from 360 mesh views to 120. The one-close-up case fell from 240 to 120. Each configuration drew only the editor mesh during the measured orbit and uploaded zero pose bytes. GPU time varies across runs even with the canvas closed. The test does not establish a 4 ms orbit budget or measure live model edits. Run after compiling shaders.

```powershell
odin test src -collection:ext=./ext -o:speed -out:.build/orbit-profile.exe -define:BOARD_PROFILE=true -define:ORBIT_PROFILE=true -define:ODIN_TEST_NAMES=main.profile_board -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=false
```

## Resolution and close-ups

The board now uses 64 and 128 px cells for overviews. At 129–512 px it caches the exact rounded width and height. Larger steps and insets render directly from geometry into the retained multisampled scene. A stationary scene reuses those pixels before preparing poses. Changing the crop, camera or drawing inputs requires a fresh render. When a close-up cannot get an atlas slot it draws directly. A crowded overview can still show a 64 px preview while waiting for 128 px coverage. The 256 additional 128 px slots increase atlas storage from 32 to 48 MiB.

The [zoom regression](../src/tests_instruction_board.odin) checks the first frame against a direct geometry render above 512 px, checks unchanged redraws and returns to the 512 px image. The 45,000 px case exercises clipping beyond D3D11 viewport limits. To write PNG comparisons to the build directory, run

```powershell
odin test src -collection:ext=./ext -out:.build/zoom-tests.exe -define:ODIN_TEST_NAMES=main.test_instruction_zoom -define:BOARD_GALLERY=true
```

After the resolution change the optimized 1,000-step probe recorded 1.680–2.242 ms median GPU time across eight warm configurations, with 3.623 ms worst p95 and 3.648 ms maximum. Complete cold coverage took 2.14 and 2.79 seconds. These numbers measure the overview. They do not measure continuous zoom into native geometry.

## Method

The profile below predates the change to native close-ups and the extra 128 px slots.

The [opt-in windowed probe](../src/tests_board_profile.odin) creates a hardware D3D11 window at 1920 × 1080. It runs the command, canvas, render preparation, draw and synchronized Present paths. It excludes the surrounding dock UI, OS input delivery and display scanout. The editor occupies 480 px when visible. Each navigation run includes 180 warm samples. The distinct fixture varies both yaw and one hidden occurrence per step. Other development builds were active during parts of the run.

After building shaders, run this from the repository root.

```powershell
odin test src -collection:ext=./ext -o:speed -out:.build/board-profile.exe -define:BOARD_PROFILE=true -define:ODIN_TEST_NAMES=main.profile_board -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=false
```

## Capture

Median / p95 in milliseconds. Redraw excludes the command and Present wait. Through Present includes both. The [original baseline](instruction-step-scale-plan.md) predates the concurrent history changes. All 2,000 new steps had an image assigned in the first submission. This does not measure time to scanout.

| Parts | Steps | Baseline command | Command | Redraw | Through Present |
|---|---|---|---|---|---|
| 2000 | 1–100 | 0.031 / 0.117 | 0.018 / 0.041 | 0.066 / 0.273 | 8.345 / 8.747 |
| 2000 | 901–1,000 | 14.18 / 29.24 | 0.063 / 0.195 | 0.169 / 0.235 | 8.339 / 8.796 |
| 5000 | 1–100 | 0.065 / 0.079 | 0.034 / 0.091 | 0.123 / 0.431 | 8.319 / 9.195 |
| 5000 | 901–1,000 | 14.34 / 30.89 | 0.072 / 0.182 | 0.198 / 0.277 | 8.331 / 8.678 |

Initial mesh upload and atlas setup are included. Worst redraw in the first band was 42.700 ms at 2,000 parts and 83.490 ms at 5,000. The last band peaked at 0.274 and 0.320 ms respectively.

## Warm navigation

Every run showed 1,000 steps and recorded zero prepared body poses, mesh views and pose upload bytes. The original loose grid took 87.58 and 222.18 ms median for preparation alone. These runs use wrapped default pages. The prior GPU column gives medians for the previous retained board with a full multisample resolve. Other values are median / p95 / p99 / max milliseconds. CPU combines preparation and submission. GPU uses delayed D3D timestamps including the final copy. Present intervals measure consecutive returns. DXGI sync uses consecutive Present IDs and SyncQPCTime.

| Parts | Content | Step 3D | Prior GPU | CPU | GPU | Present interval | DXGI sync |
|---|---|---|---|---|---|---|---|
| 2000 | Shared | Hidden | 5.140 | 0.443 / 0.483 / 0.506 / 0.511 | 3.304 / 3.373 / 3.381 / 3.633 | 8.344 / 8.551 / 8.612 / 8.613 | 8.345 / 8.414 / 8.419 / 8.426 |
| 2000 | Shared | Visible | 4.363 | 0.439 / 0.482 / 0.509 / 0.509 | 3.156 / 3.247 / 3.272 / 3.275 | 8.348 / 8.479 / 8.618 / 8.660 | 8.346 / 8.413 / 8.422 / 8.452 |
| 2000 | Distinct | Hidden | 5.626 | 0.504 / 0.625 / 0.662 / 0.706 | 3.563 / 3.615 / 3.629 / 3.639 | 8.347 / 8.512 / 8.654 / 8.656 | 8.346 / 8.414 / 8.422 / 8.443 |
| 2000 | Distinct | Visible | 4.710 | 0.522 / 0.818 / 0.899 / 0.997 | 3.486 / 3.550 / 3.583 / 3.596 | 8.346 / 8.540 / 8.675 / 8.765 | 8.345 / 8.409 / 8.454 / 8.498 |
| 5000 | Shared | Hidden | 5.261 | 0.444 / 0.518 / 0.674 / 0.786 | 3.329 / 3.381 / 3.393 / 3.410 | 8.349 / 8.478 / 8.654 / 8.701 | 8.345 / 8.414 / 8.444 / 8.447 |
| 5000 | Shared | Visible | 4.392 | 0.448 / 0.554 / 0.628 / 0.686 | 3.197 / 3.257 / 3.283 / 3.292 | 8.346 / 8.545 / 8.733 / 8.828 | 8.345 / 8.389 / 8.458 / 8.677 |
| 5000 | Distinct | Hidden | 5.417 | 0.477 / 0.603 / 0.654 / 0.664 | 3.549 / 3.618 / 3.631 / 3.637 | 8.348 / 8.485 / 8.637 / 8.656 | 8.345 / 8.414 / 8.427 / 8.427 |
| 5000 | Distinct | Visible | 4.640 | 0.485 / 0.620 / 0.922 / 1.517 | 3.484 / 3.558 / 3.593 / 3.611 | 8.345 / 8.516 / 8.654 / 9.017 | 8.346 / 8.414 / 8.443 / 8.444 |

The highest warm GPU sample in this run was 3.639 ms. An earlier run recorded a 7.776 ms outlier during UI and back-buffer transfer. The display synchronized at about 120 Hz. All 1,440 warm Present intervals exceeded 6.944 ms. This setup cannot establish 144 Hz.

The renderer composites resolved images, paper, overlays and UI onto a single-sample target before copying to the back buffer. The stationary editor keeps its multisampled image. Live tiles, inset masks and stencil or vector layers retain the multisample path. Hollow rectangular borders only shade their edge strips. The probe's UI stage includes the final copy.

## Cold coverage and memory

Elapsed seconds to Present with Step 3D hidden. Each distinct view changes camera and hides a different part. Cold GPU times include board composition and new image renders. The delayed samples exclude the last few submissions. The visible-editor pass reuses the completed images.

| Parts | Prior 50 / 95 / 100% | Current 50 / 95 / 100% | Cold CPU ms, median / p95 | Cold GPU ms, median / p95 |
|---|---|---|---|---|
| 2000 | 4.20 / 8.18 / 8.60 | 1.18 / 2.12 / 2.22 | 1.088 / 1.289 | 6.035 / 8.201 |
| 5000 | 4.26 / 8.04 / 8.45 | 1.52 / 2.77 / 2.91 | 3.128 / 3.584 | 7.682 / 10.594 |

The scheduler fills missing images before sharpening, starting with the active step within each priority. It prepares up to four distinct images per submission and checks a 1.6 ms CPU allowance after each job. A single job can exceed that allowance. The limit does not cap GPU time. Work borrows only current-frame inputs, with no persistent queue or disk cache.

Camera and visibility changes with identity poses use the original model vertices and skip uploading the pose buffer. The renderer checks the prepared poses, including style and patch data. Transformed parts and complex effects retain the full path. Before this change the same batch scheduler took 2.22 and 5.23 seconds for complete coverage. A pixel test compares six camera views against individual full-pose renders.

The atlas takes 32 MiB with 1,024 slots at 64 px, 32 at 256 px and eight at 512 px. The single-sample surface adds 7.91 MiB at 1080p. Process working sets for shared / distinct content with the editor hidden were 406.2 / 407.5 MiB and 664.8 / 666.2 MiB. Process peaks were 408.3 and 991.2 MiB including model creation. Earlier retained-board peaks were 389.5 and 980.6 MiB.

Visible hits are pinned. Full tiers can stall refinement and more than 1,024 distinct simultaneous coverage requests can leave empty frames. Sparse inputs are rehashed after non-navigation commands. This test excludes 4K, dense artwork and a continuously moving editor.
