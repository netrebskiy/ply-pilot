# Make Ply Pilot projects feel instant to open and save

Implement and verify the [project save and load plan](project-save-load-plan.md) in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md` and work from the current checkout, including the ongoing delta history and Instructions changes. Own the work through implementation, profiling and verification. Use your judgment to simplify the design as the measurements come in.

## The experience

Press Ctrl+S and keep editing immediately. The next edit should feel the same whether a save is running or idle. Acknowledge the request on the next frame and show Saving until the captured generation is safely on disk. Later edits stay dirty.

Open a project and start orbiting the model as soon as possible. Bring up **the model first, Arrange vectors second, then the remaining Instructions content**. Preserve the saved studio and layout. Reuse the existing loading indicator only in panels still waiting for data. Skip straight to Arrange for vector-only projects.

Aim for under 4 ms of UI work per frame, including completion and the first edit during save, and a useful model frame within 100 ms on a warm local open. Measure when the user can actually interact.

## Where to start

1. **Remove the measured allocation stall.** In an isolated optimized experiment, reserving capacity once in `instr_override_blocks` cut restoration of 56,874 overrides from 1,254 ms to 3.1 ms. Full open fell from 1,611 ms to 395 ms. Validate the decoded size and references, handle partial blocks and preserve validation-only reads. Check similar readers and version restore. Prepare expensive indexes and the undo baseline off the UI thread so publication stays cheap.
2. **Make the save snapshot cheap to acquire and release.** Trace `app_save_project`, the store clones in `src/commands.odin` and the completion handler. Reuse immutable history blocks and stable pool storage so the worker sees the exact requested generation while edits touch only changed data. The guided project took 21 ms to dispatch and one checkpoint during save took 44 ms. Address both. Move expensive packing and cleanup to the worker. Handle repeated Ctrl+S, Save As, close and failure without losing requested changes or later edits.
3. **Shorten the path to the first useful frame.** The guided project has 237 MB of model data and only 26 MB in the active model. Use the current blob directory to prioritize that geometry. Reuse validated data through publication. On the 5,000-part fixture most of the cost was preparing one model, so profile analysis, tessellation and GPU upload separately. Try existing display meshes and deferred edges where useful.
4. **Let ready panels draw independently.** Remeasure after removing unnecessary work. Add only as much staging as the remaining delays warrant. Wake the UI when each usable result arrives. Preserve camera, visibility and active-step overrides, and prioritize visible Instructions content. Keep previews navigable and the previous document recoverable until validation succeeds. Publish one authoritative editable document. Handle cancellation, rapid switches and stale results cleanly.

Keep the current `.plyp` format, legacy readers, headless commands, verified atomic replacement and last-good backup. Measure time to durable save separately. Leave an append-only file format for a follow-up if rewriting the file remains a meaningful bottleneck.

## Prove the result

Run `build.bat` from the repository root. Exercise open, version restore, undo and export with real saved projects. Check restored geometry and pixels, including masks, artwork and step overrides. Save, edit again before completion, reopen a copy and verify the exact captured state and the live dirty state. Cover interrupted writes, corrupt late sections, backup recovery, rapid opens and close during save.

Profile optimized builds separately using the vector-only golden file, the [5,000-part, 1,000-view fixture](history-verification.md) and a disposable copy of the guided project with substantial history. Include a complex Arrange workspace if available. The earlier CPU probes excluded GPU upload and presentation.

Report before-and-after p50 and p95 for first model presentation, usable Arrange, full editability, save dispatch, first edit during save, completion and durable save. Distinguish warm and cold runs, document any measurement gaps and identify the largest remaining cost. Include a reproducible way to rerun the measurements.
