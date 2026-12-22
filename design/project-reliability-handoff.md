# Make Ply Pilot projects reliable across long editing sessions

Implement and verify the persistence fixes in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md` first and work with the current checkout. Use your judgment on the design and file format.

**A successful save must produce a project that the same build can reopen with the saved scene and history intact.** Make the existing Atakebune project open directly, preserve its history, and address the growth that caused this failure to recur.

## Start with the real failure

Use a working copy of `D:\[1] Models Conveyor\21 - Atakebune\atakebune.plyp`. Use `-LiteralPath` in PowerShell because of the brackets. Leave the original untouched.

On December 21, Ply Pilot reported a successful save of v478 at 21:40:08, closed, then failed to reopen it at 21:40:42 with `Invalid_Project_Data`. The file inspected at the time had 125 saved versions, 2,413,757 historical item records, 700 live items, 11,789 artwork curves and four embedded models.

The shared string pool contained **70,118,613 bytes**. The reader rejects anything over 67,108,864 bytes (64 MiB). The writer serializes the entire pool and the staged verification misses that limit. This is a confirmed blocker. Verify the rest of the file once it loads.

An earlier Atakebune file hit the same limit at about 88 MiB. Removing history got it open temporarily. Separate past failures involved tiny valid Bézier curves, damaged embedded models and duplicate artwork endpoints after restoring a version. Preserve the fixes and regression coverage for those cases.

## Make save and open agree

Share the rules for reading a project and verifying a staged save. Cover every section that can prevent reopening, including pools, scene records, artwork, history, embedded models and studio data. Keep validation efficient for large projects. Check counts and ranges against the actual data and representable sizes before allocating. Address the four-million historical item ceiling as well as the 64 MiB pool limit.

Keep atomic replacement and retain the previous known-good project as a recoverable backup. A failed save must leave the prior file usable and unsaved edits dirty. Apply the same guarantees to Save, Save As, save on close and headless saves. Check that edits made during background saving cannot change the snapshot being written or get marked saved prematurely.

Make failures actionable. Identify the failing section and reason in the UI and logs. Include the relevant count, offset, limit or record ID where useful.

## Stop temporary edits from inflating the file

The string pool also holds binary data for instruction steps, effects, masks, warps and SVGs. Undo capture interns whole arrays. A one-part edit can add another full array, and the writer carries intermediate states into the file.

In v478, eleven instruction override arrays each held 3,826 records and occupied 581,552 bytes. The first and last differed in only 14 records. Only one of the eleven was referenced as an override array by the current scene or any saved version. The other ten account for 5.55 MiB, more than the amount over the limit.

Save only data reachable from the current document and retained versions, including indirect references inside binary records. Keep live undo and redo valid. Reduce the cost of capturing small instruction edits and storing nearly identical versions. Today each save appends the entire workspace to the history columns. Preserve version IDs, parent links, branching and exact restoration while making storage growth reflect what changed. Keep existing `.plyp` projects readable.

## Code landmarks

- `src/project.odin` contains `app_push_undo_snapshot`, `app_capture_version_meta`, `app_save_project`, `project_verify_staged`, `project_write_atomic` and `project_read`.
- `src/versioning.odin` contains `version_store_append`, `plyp2_build_copy_plan`, `plyp_parse_and_unpack` and `art_read_snapshot`.
- Follow `str_pool_intern` in `src/vector.odin` and `instr_capture` and `instr_restore` in `src/instructions.odin`. Inspect other pool users when tracing references.
- Existing save, undo, model integrity and shared artwork tests are in `src/tests.odin` and `src/tests_integration.odin`.

## Verify and deliver

1. Open the real project, save a separate copy and reopen it in a fresh process. Compare scene content, artwork connectivity, model data, instruction state and version history. Restore older versions, branch, save and reopen again.
2. Add regression coverage for both former size limits, malformed sections and failed replacement. Demonstrate that the previous good project survives a failed save and that the backup is usable.
3. Exercise a long session with hundreds of small instruction edits, undo/redo, repeated saves, restores, model updates and reopenings. Include editing during a background save and closing with unsaved changes.
4. Run `build.bat` from the repo root and inspect the outputs. Separately measure an optimized build on the real workload. Compare file and pool growth, history size, save/open time, peak memory and UI-thread work before and after.

Report what changed, whether the original project now opens with all versions intact, where to find the verified copy and backup, the measurements, and any remaining limitations.
