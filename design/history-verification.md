# History verification

## Reproducing the measurements

Run `build.bat` for correctness. From the repository root, run the optimized probe separately.

```powershell
odin test src -out:.build/history-profile.exe -keep-executable -o:speed -define:HISTORY_PROFILE=true -define:ODIN_TEST_NAMES=main.history_scale -define:ODIN_TEST_TRACK_MEMORY=false -define:ODIN_TEST_THREADS=1
```

The probe builds linked plate occurrences with one representative placed on a sheet. The workspace contains three rows. The draft has one pose override for every occurrence. The first captured view gets a two-knot rope. Every capture runs the New Step command, prepares a 960 × 540 canvas and render parameters, then undoes and redoes the capture. Redo preserves a surviving active view, exercising capture from an older step. The redraw measurement ends before GPU submission. The file measurements use synchronous headless saves and include staged verification. The final reopen checks that the newest step changed color independently of its neighbor.

## Results

Times are median / p95 / maximum in milliseconds. Each band has 100 samples.

| Parts | Operation | First 100 | Last 100 |
| ---: | --- | ---: | ---: |
| 2,000 | capture | 0.0086 / 0.0162 / 0.1222 | 0.0581 / 0.0681 / 0.1352 |
| 2,000 | scene | 0.8291 / 0.9076 / 1.1289 | 0.9128 / 0.9936 / 1.2917 |
| 2,000 | undo | 0.0096 / 0.0135 / 0.0373 | 0.0349 / 0.0428 / 0.0628 |
| 2,000 | redo | 0.0082 / 0.0107 / 0.0194 | 0.0310 / 0.0359 / 0.1961 |
| 5,000 | capture | 0.0128 / 0.0218 / 0.0544 | 0.0600 / 0.0726 / 0.6685 |
| 5,000 | scene | 2.1725 / 2.3296 / 3.2185 | 2.2810 / 2.4101 / 2.4742 |
| 5,000 | undo | 0.0163 / 0.0241 / 0.0428 | 0.0403 / 0.0580 / 0.0685 |
| 5,000 | redo | 0.0151 / 0.0171 / 0.0201 | 0.0360 / 0.0442 / 0.0573 |

The supplied 5,000-part baseline grew from 0.065 to 14.34 ms median for capture. Its reserved-pool experiment reached 0.123 ms late median and 62 MB of pool growth. The new fixture includes dense overrides, a rope and interleaved undo and redo, so the baselines are directional comparisons.

All 1,000 captures in each fixture reused the workspace. Each retained one physical override per body and two knots in total. The pool grew by 2,037,168 bytes in each run, excluding the starting draft. Pool capacity reached 3,011,072 and 5,120,000 bytes respectively. Live view and page-object capacity accounted for another 161,792 bytes. The figures exclude process working set and GPU uploads.

The single color edits took 0.4351 and 0.6227 ms respectively. Synchronous save times ranged from 66.8 to 99.8 ms and 138.7 to 157.4 ms respectively. The unchanged save added 344 bytes in both fixtures. A color change added a single override and grew the file by 3,816 bytes at 2,000 parts and 3,728 bytes at 5,000. Block boundaries affect these increments. The complete 5,000-part file occupied 102,956,408 bytes after the edit.

## Correctness

The root build passed 265 tests. The added tests exercise undo eviction and branching, deletion of an intermediate checkpoint, restoration of every surviving version, a shared reset during a background save, and a change within one of three workspace blocks. Existing coverage includes locked-destination failure, backup reopen, rendered pixels, artwork exports and live gesture cancellation. Three archived v4 files covering a rope route, explicit artwork topology and a pulley assembly also passed headless load, restore, v5 save, reopen and restore.

## Representation and remaining costs

- Undo records refer to immutable pool directories. The workspace keeps its existing bidirectional deltas, artwork changes and fallback patches. When Instructions alone changed, adjacent restore can leave the workspace in place. A changed sheet rank uses the ordinary workspace comparison.
- Capture shares an override owner directly. A child keeps sparse differences, including explicit resets. Editing the owner preserves old values for children still inheriting that key. A copied rope refers to the same knot range until a write detaches it. Propagation and removal can still repack paths.
- The v5 writer stores workspace directories of 64-row blocks. Checkpoints reuse unchanged blocks when the workspace is synchronized. Undo, structural edits and unknown changes can force a full workspace pass at the next checkpoint. Older v1–v4 readers remain. Older applications need a v5 reader to open new saves.
- Capture still shifts the live view array, scans details and packs directories. Step 1,000 shifts 119,880 bytes and visits 999 existing rope details. Sources with sparse edits can require an override scan. Multi-sheet ranking and first-use resolution can visit the assembly. General restore still reads view and detail blocks, rebuilds derived state and repacks masks. Timings grow with step count.
- Interned undo payloads can remain allocated after eviction. Saving traces reachable data and rewrites the complete file. Background saves copy the string pool and live items. Step creation can proceed without cloning the version and projection stores. Other concurrent mutations may still clone those stores.
