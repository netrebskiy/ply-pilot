# Implement delta undo and incremental versioning in Ply Pilot

Work in `C:\Users\nsky\projects\ply-pilot`. Read `AGENTS.md`, [the agreed history plan](delta-undo-and-versioning.md) and [the Instructions performance study](instruction-step-scale-plan.md). Implement and verify the history work end to end. Use your judgment on data structures, migration order and file encoding. The design notes explain the reasoning and tradeoffs.

## What should feel different

In Instructions Studio, pressing **Shift+E** to capture step 1,000 should feel as immediate as capturing step 10 on a 2,000–5,000-part assembly. Moving one part, editing a rope or undoing that edit should touch only the affected data. Creating a version after a small edit should reuse everything unchanged.

In the optimized 5,000-linked-plate probe, New Step grew from 0.065 ms median for the first 100 captures to 14.34 ms for the last 100. Undo capture accounted for 14.21 ms. Reserving pool capacity in the probe reduced the last median to 0.123 ms, but the pool still grew to 62 MB. Use that result to guide the investigation. The goal is to remove the growing work.

## Implementation direction

Use one mechanism to track committed changes. Keep recent undo and redo bidirectional. Let saved versions retain immutable references to shared data so each version can be restored independently of the undo stack and its parent.

1. **Start with Shift+E.** Follow the command through placement, inheritance, sheet ranking, history and first redraw. Share unchanged overrides and rope paths. Preserve independent edits, reverse page placement and the distinct behaviors of New Step, Insert After and Duplicate. Address both capture and restore costs, including full Instructions work triggered by unrelated Arrange edits.
2. **Extend coverage across studios.** Reuse the existing Arrange and artwork deltas. Cover all Instructions edits, including propagation, layout and changes affecting sheet IDs. A gesture commits once. Cancellation and no-ops preserve redo. Keep the same behavior in the UI and headless commands.
3. **Make versions incremental.** Reuse the same changed blocks for checkpoints, saves and pre-Fusion versions. Preserve IDs, branching, parent deletion, checkout, dirty tracking and the 128-entry undo limit. Keep older `.plyp` projects readable. Carry sharing through to serialized history while preserving immutable background saves, staged validation, atomic replacement and recovery.

The relevant paths are in `src/commands.odin`, `src/project.odin`, `src/instructions.odin`, `src/art_history.odin`, `src/versioning.odin` and `src/project_pool.odin`. Retained canvas thumbnails and append-only file writes are separate projects.

## Prove it works

Exercise mixed edits beyond undo eviction, branch after undo, delete a parent version, save during an edit, reopen and restore every surviving version. Check actual geometry, rendered output and exported artwork. Include a failed save and recovery from backup.

Run `build.bat` from the repository root. Separately measure optimized builds at 2,000 and 5,000 parts across 1,000 captures. Compare the first and last 100 commands, undo, redo and first redraw. Aim for **under 1 ms p95 for ordinary commands including history**, with flat cost as step count grows. Include placed sheets, dense overrides and ropes. Track unrelated records visited, bytes copied, memory use and file growth for unchanged checkpoints and one-part edits.

Report what changed, what you verified, before-and-after measurements and any remaining costs or compatibility limits.
