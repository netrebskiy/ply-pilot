# Project I/O measurements

Each pair is warm p50 / p95 in milliseconds. Ten timed trials follow one discarded trial per fixture. The median averages the middle two samples. Nearest-rank p95 is the slowest of ten. These samples describe this Windows machine, with no timing assertions in the correctness tests.

## Windowed open

Times run from the open request to return from swap-chain Present. Orbit is the first changed camera after a simulated right drag. Arrange is the first presented vector panel with navigation available. The benchmark preserves the saved studio for the initial frame and switches Instructions projects to Arrange after publication. Editable is the first completed frame with the validated document installed. It can precede the automated studio switch. Present return does not measure monitor scanout or the time to finish every thumbnail.

| Fixture | Build | Model | Orbit | Arrange | Editable | Peak resident MiB |
|---|---|---:|---:|---:|---:|---:|
| Vector | Before | — | — | 18.71 / 21.80 | 18.72 / 21.82 | 72.8 / 72.9 |
| Vector | After | — | — | 26.29 / 31.92 | 26.30 / 31.93 | 78.3 / 79.6 |
| 5,000 parts | Before | 255.03 / 264.64 | 295.85 / 336.51 | 305.59 / 345.93 | 255.37 / 265.02 | 505.5 / 508.1 |
| 5,000 parts | After | 124.23 / 135.87 | 153.22 / 171.71 | 215.54 / 255.85 | 168.67 / 175.97 | 479.9 / 481.8 |
| Guided | Before | 2082.74 / 2302.82 | 2126.58 / 2369.11 | 2140.27 / 2393.55 | 2083.58 / 2303.54 | 762.5 / 762.7 |
| Guided | After | 57.95 / 66.78 | 87.50 / 95.32 | 433.12 / 470.95 | 389.69 / 422.94 | 748.8 / 749.7 |
| Complex Arrange | Before | 193.00 / 205.31 | 219.81 / 239.97 | 193.01 / 205.31 | 193.73 / 206.08 | 228.2 / 234.4 |
| Complex Arrange | After | 48.74 / 65.92 | 62.91 / 79.76 | 204.02 / 233.06 | 211.51 / 240.81 | 245.8 / 273.9 |

The linked fixture still exceeds 100 ms. Creating immutable mesh buffers alone takes 53.73 / 58.34 ms there, overlapping body fitting. The old combined mesh and edge upload took 66.03 / 73.61 ms on the frame thread. The new UI installation takes at most 0.02 ms in these runs. After fitting, component analysis takes 0.24 / 0.34 ms and edge tessellation takes 11.03 / 15.07 ms. Guided mesh creation takes 6.36 / 8.25 ms, component analysis 0.59 / 0.65 ms and deferred tessellation 82.16 / 101.84 ms. The latter runs before vector preparation. Complex Arrange tessellation takes 87.45 / 118.00 ms. Vector-only presentation and complex Arrange readiness regressed in this run. The early model is the main gain for that workspace.

## Save and publication

Publication measures the UI load completion call separately, without drawing. Save dispatch includes manual version capture. Edit is an immediate manual checkpoint while the writer owns the captured generation. Completion measures consuming the finished save. Durable runs from dispatch through worker idle including the checkpoint, staged verification, last-good backup and replacement on local storage. It excludes UI completion. This is a software completion boundary, without a physical power-loss test.

| Fixture | Build | Publication | Dispatch | First edit | Completion | Durable |
|---|---|---:|---:|---:|---:|---:|
| Vector | Before | 0.10 / 0.13 | 0.89 / 1.30 | 0.96 / 1.34 | 0.17 / 0.21 | 10.02 / 10.72 |
| Vector | After | 0.12 / 0.15 | 0.82 / 0.85 | <0.01 / 0.01 | 0.01 / 0.02 | 10.01 / 10.48 |
| 5,000 parts | Before | 2.25 / 3.11 | 0.69 / 0.77 | 0.75 / 11.69 | 0.20 / 0.27 | 167.74 / 175.49 |
| 5,000 parts | After | 0.16 / 0.18 | 0.40 / 0.47 | 0.35 / 0.40 | 0.01 / 0.01 | 156.07 / 161.94 |
| Guided | Before | 1902.39 / 2143.34 | 20.13 / 27.97 | 16.32 / 19.09 | 9.90 / 15.00 | 861.05 / 951.23 |
| Guided | After | 0.17 / 0.20 | 2.05 / 2.30 | 1.40 / 2.04 | 0.02 / 0.02 | 831.75 / 926.55 |
| Complex Arrange | Before | 4.71 / 5.58 | 2.81 / 3.47 | 3.61 / 4.09 | 1.34 / 1.65 | 112.90 / 120.91 |
| Complex Arrange | After | 0.18 / 0.22 | 2.66 / 3.04 | 0.09 / 0.11 | 0.01 / 0.02 | 126.87 / 137.96 |

Rewriting and validating the entire file remains the largest elapsed cost. The format and backup contract are unchanged. An append-only format would need separate recovery and backup design. The measured calls fit the 4 ms budget individually. This does not establish a 4 ms bound on whole frames, artwork-heavy edits, or a save that also has deferred resource pruning.

## Coverage and limits

The baseline used an isolated reconstruction of the pre-change I/O path from the earlier latency experiment with the experimental reserve removed, current board and shader support, and matching instrumentation. Both optimized CPU probes used the heap allocator. Window samples used a fresh process per open. The window run preceded final preview selection isolation and save queue cleanup. The CPU run preceded coalescing successive pending writes, which the single-write benchmark does not exercise.

On the first process invocation, the 5,000-part, guided and complex model presentations were respectively 247 / 2207 / 186 ms before and 137 / 56 / 51 ms after. The corresponding first vector-only presentation was 18 ms before and 31 ms after. File pages may already have been cached. No cold-cache percentiles were obtained. Opening over a populated document was checked for correctness only. Idle CPU, memory copy volume, exact bytes rewritten, worst input latency and power interruption during a live write were not instrumented.

The root build passed 271 tests. The optimized probe reopened disposable saves, compared SVG output, visibility and override bytes, added and undid a sheet, restored the saved version and compared exports again. Three fixtures also matched 640 × 400 rendered RGB hashes after reopen and restore. The vector golden file has no model. Its SVG was 156,090 bytes. Guided v640 produced 2,938,182 SVG bytes and pixel hash `bac2db61de5d070d`. Tests also cover invalid staged data, a locked replacement, truncated destination recovery, late model corruption, cancellation, rapid switches and save ordering with later dirty edits. Close coverage checks readiness while writes drain.

Live pool columns reserve 64 GiB of virtual address space each, committing on growth. Mapped models retain their backing file while referenced. Manual version deletion waits for the writer. Consecutive requests to the same pending destination share the latest write, preserving the manual history entries. Save As destinations remain ordered. Preview navigation is available before validation finishes. Editing, board work and the authoritative document switch wait for validation. Saved Instructions projects keep that studio throughout startup.

## Reproduction

From the repository root, run `build.bat` first. Generate the linked fixture as described in [history verification](history-verification.md). Use disposable copies of the private v4 guided project (286 versions, 154 views and 56,874 overrides) and the complex Arrange project (514 items, 21,039 curves and 12 views) at the locations listed in [the profile script](../tools/project-io-profile.ps1). Missing fixtures are skipped. Run the following separately from other builds.

```powershell
odin build src -out:.build/io-window.exe -collection:ext=./ext -subsystem:windows -o:speed -vet -strict-style -define:DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE=65536 -define:IO_PROFILE=true
.\tools\project-io-profile.ps1
odin test src -out:.build/io-profile.exe -keep-executable -o:speed -define:IO_PROFILE=true -define:ODIN_TEST_NAMES=main.project_io_profile -define:ODIN_TEST_TRACK_MEMORY=false -define:ODIN_TEST_THREADS=1 *> .build/io-profile.log
```

Read `.build/io-window.csv` by fixture, dropping trial zero. The CPU log lines beginning with `IO` give path, trial, CPU open, publication, dispatch, checkpoint, completion, durable, analysis and tessellation in that order. Drop trial zero, which creates the destination. The other ten replace it. The probe uses `.build/project-io-probe.plyp` and its backup as scratch files. Do not run simultaneous probes.
