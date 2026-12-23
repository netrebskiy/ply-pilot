# Delta undo and shared project versions

## Decision

Use **one command transaction and two retention policies**. A completed edit describes exactly what changed. Undo keeps recent edits in both directions. A saved version keeps a small, immutable directory of references to all the data needed to restore that version. Unchanged blocks are shared across edits and versions.

This gives each version the storage benefit of deltas and direct access to its state. Deleting an ancestor, expiring undo entries or opening an old branch never requires executing past commands. A new project or imported model still needs a baseline. Saving a self-contained file still writes its reachable data. Making every save append only the bytes changed on disk would be a separate persistence project.

Start with the [Instructions Studio workload](instruction-step-scale-plan.md) of 1,000 steps on 2,000–5,000 parts. Keep the existing commands, one undo per edit, 128-entry session limit, headless operation, named versions, versions created on save and pre-Fusion checkpoints. Preserve existing project files. No new undo UI or persistent Ctrl+Z stack is needed.

## What already exists

- [Undo entries](../src/main.odin#L579) already support before/after Arrange slots, sparse patches and [artwork edits](../src/art_history.odin#L5). [Restoring an adjacent edit](../src/project.odin#L630) can apply a delta directly. Other restores use a base plus patches.
- [Every recorded edit](../src/project.odin#L400) captures metadata before choosing the Arrange fast path. This packs masks and calls [instruction capture](../src/instructions.odin#L1908). Even an Arrange delta can call [full instruction restore](../src/project.odin#L260). Both directions need to skip unchanged domains.
- [Version creation](../src/versioning.odin#L177) already interns identical packed workspace rows. Every version still packs and hashes all rows and appends a full ordered list of row references. Instruction data lives in pooled arrays referenced by metadata. Unchanged override blocks are reused, but capture still visits them all. [Model blobs](../src/project.odin#L118) already share identical content.
- [Save](../src/project.odin#L1891) creates a version, captures live metadata again and prepares worker inputs. [The first mutation during save](../src/commands.odin#L63) can clone the version and projection stores. [Deleting a version](../src/versioning.odin#L277) rewrites row indices and reparents children. Runtime history must never borrow a row index that can be remapped under it.

## Record only committed changes

Keep the existing undo cursor and generation. Extend it with an instruction state handle and a compact list of touched IDs or ranges for applying and invalidating a change. A handle identifies a small immutable directory, called a root below. The previous and next roots supply the before and after values. Avoid storing another copy of each changed payload in the delta.

| Edit | Address | Retain on change |
| --- | --- | --- |
| New, duplicate, delete, reorder | Stable view ID, stable neighbor or end marker | View data, insertion position, affected page membership and owned child references |
| Part pose, visibility, color, material | View ID and occurrence key | Changed override blocks, including presence or absence of a record |
| Camera, step placement, page format | View or page object ID | Changed fields, including authored camera and layout state |
| Rope or effect | View ID and logical rope ID, or stable detail identity | Changed knot blocks or path reference, properties and ordered effect membership |
| Callout, inset, arrow, SVG, map style | Object ID or page-object and sheet IDs | Changed record, parent, order and referenced payloads |
| Sheet assignment and rank | Stable Arrange item or sheet ID | Any persisted rank, host or other item changes in the same transaction |
| Model replacement or version checkout | Old and new document handles | Model blob IDs and complete state references for both endpoints |

Use IDs for identity and separate sequences for order. Flat array indices, page numbers, knot offsets and renderer slots move. When multiple details have the same kind and owner, preserve multiplicity and order in the owner’s detail block. Reuse existing logical rope IDs across steps. Bind occurrence keys to the applicable model. Track allocator counters needed for deterministic restoration and use a separate generation for cache and worker validity.

1. **Begin at the command boundary.** Join nested edits to the outer transaction. Route ordinary commands, [gesture acceptance](../src/instructions.odin#L1400), camera finish, artwork edits and headless calls through the same commit logic. Preview data stays outside committed storage.
2. **Record on first write.** Capture the old handle before mutation. Edit a private copy of each touched block once. Repeated changes to a field keep its initial and final value. Treat insertion, removal and return to inherited defaults explicitly. Keep references owned by the history allocator, never temporary slices or pointers into resizable arrays.
3. **Finish all consequences.** Include placement, following callouts, [sheet ranking](../src/instruction_usage.odin#L238) and any persisted Arrange changes before sealing. Track previous selection or mask changes that existing undo semantics would include. Omit unchanged blocks. A failed command, cancellation or net no-op leaves the cursor, redo tail, dirty state and committed data intact.
4. **Publish once.** Validate references and reserve required storage before publishing. Install the new state, discard a branched redo tail, advance the undo generation once and invalidate affected views, maps and indexes. Coalesce propagation to many targets into one entry. Keep thumbnails, GPU data, derived maps, hover and drag state out of history.

## First implementation slice — Shift+E

Use [New Step](../src/instructions.odin#L1452) as the first end-to-end case. The new view owns its captured camera, stable ID and placement. It shares the source occurrence overrides and applicable rope data. Keep the different inheritance rules for Insert After and Duplicate. An edit to either step detaches only the relevant block.

For example, capturing A as B puts B first and keeps A’s state intact. Moving one part in B changes one override block. Undo the move to share A’s original block again. Undo creation to remove B and restore the previous page layout. Redo restores the same B and then its edited block, even if the user has since navigated to another view. Never rerun New Step or infer placement from current selection.

- Store view order in blocks with front space, keep the first occupied page accessible and derive display ranks independently. Use the existing page object ID for membership. Handle the seventh capture creating a page, locked pages, custom art, imported suffixes and empty covers. Avoid [shifting and renumbering unrelated records](../src/instruction_canvas.odin#L132).
- For overrides, try 64-occurrence blocks indexed by model-local occurrence ordinal with stable keys for persistence. At 5,000 parts this is at most 79 block references per view. Share the directory on capture. A sparse default block needs no payload. Separate the owner ID from shared values because current overrides embed the view ID. Store rope paths independently of the global knot offsets.
- Skip metadata serialization, Arrange comparisons and resource sweeps when those domains are unchanged. An instruction-only edit can inherit the previous Arrange state. A rank change must carry its actual Arrange patch. Avoid constructing page maps to record undo. Measure placement, first-use assignment and the first redraw separately. Delta undo alone does not remove the scans in the New Step command.

## Undo, redo and mixed edits

For adjacent undo, use the current entry’s change list and the preceding entry’s state. Redo uses the next entry’s change list and state. Check the expected generation, model, IDs, ownership and order anchors before changing anything. Restore parent records before children and remove them in reverse order. Apply all domains atomically. If validation fails, reconstruct the target from retained state in isolation or leave the current document and cursor unchanged.

Separate instruction restoration from [general metadata application](../src/project.odin#L260). An unchanged instruction handle requires no geometry reload. Preserve [current navigation and selection behavior](../src/instructions.odin#L1939), including surviving active views, insets and rope focus, fallback when the active view disappears, and saved camera edits. Keep pan, zoom and transient selection out of the edit stream. Restore persisted selection masks according to existing undo and version policies.

Preserve [non-adjacent restore](../src/commands.odin#L789) and mixed Arrange/Instructions history. During migration every entry must have a valid instruction root, including a shared empty state. Existing full captures can be imported as immutable roots at explicit boundaries until all writers are converted. Unconverted commands must take the complete capture path before publication. Keep one authoritative committed state per domain. A legacy encoding is a serialization boundary, never a second independently editable document.

On [eviction](../src/project.odin#L520), retain the new oldest entry’s state while folding any Arrange patch into its base. Split disposal of transition data from disposal of state handles. Branching releases only the discarded redo references. Keep the saved generation for [dirty tracking](../src/project.odin#L107), even when state blocks compare equal. Retain references for live state, undo/redo, named versions and in-flight workers. Release unreferenced blocks in bounded batches. Never use an undo index as a saved version ID.

## Reuse the same changes for versioning

**Yes, version creation can be incremental across the document.** A version stores its own ID, parent, time, trigger, label and document root. The root names the model, stable ordered workspace blocks, instruction blocks, masks and persisted properties. A change writes only different blocks and the directory entries that lead to them. Shared upper-level directories avoid copying a full list of steps or rows for each small edit. Keep current UI layout and session-only edit targets separate from versioned content.

- Feed existing Arrange slot and artwork changes into immutable ordered workspace blocks. Keep row deduplication where useful. Structural insertions and deletions update local order blocks. Model imports can introduce an entire new immutable blob. Avoid byte-level differences between unrelated imports.
- Make a checkpoint pin the current committed root, including persisted fields changed since the last undoable command. Never depend on collecting undo entries since the last save. More than 128 edits, a restored branch, an undo followed by a save and a checkpoint with no edits must all work. Preserve distinct named checkpoints even when their content is identical.
- For a branch A → B → C, restore A and create D. B, C and D remain independently restorable. Deleting B reparents C to A while C retains the blocks it needs. Preserve active-version behavior and fix up undo references to deleted IDs. [Restoring a version](../src/project.odin#L2130) creates one undoable transition. Creating a checkpoint or saving leaves the undo cursor alone.
- Freeze one root and generation for save. The worker owns references until completion. Mutating a pinned block detaches just that block. Replace whole-store cloning as each store becomes immutable. The worker writes only live and saved-version data, validated with [pool tracing](../src/project_pool.odin#L109), including indirect SVG, callout, effect, warp, projection and model references. Keep undo-only data alive in memory. Preserve staged validation, atomic replacement, backups and [failure rollback](../src/project.odin#L1413). A successful save marks only the captured generation clean.
- **File migration comes last.** First keep the [v4 writer](../src/versioning.odin#L343) and materialize compatible snapshots from pinned state. This phase still pays full encoding costs. For incremental version storage on disk, add a versioned directory of shared blocks with explicit counts, types, references and ordered roots. Keep readers for v1–v4, explicitly retaining the v4 branch when the current format number changes. Validate bounds, reference types, cycles, missing blocks, model ownership and parent order before publication. Compare bytes on deduplication hits. Update [headless invariants](../src/headless.odin#L114) and staged verification together.

A pure chain of parent-relative edits would make checkout depend on chain length and deletion require rebasing children. Shared blocks keep parentage separate from storage dependencies. Restoring a different model or writing a complete replacement file can still require work proportional to the data involved.

## Delivery and verification

1. **Characterize behavior.** Instrument the current command, history capture, restore and first redraw separately. Build a test-only comparison against existing full-state serialization. Compare resolved values and rendered output independent of pool IDs.
2. **Ship local capture.** Introduce the instruction handle, transaction lifetime and unchanged-domain handling. Cover Shift+E, undo, redo, the transition from six steps to a new page, branching, the 128-entry rollover and save/reopen. Keep the existing file format.
3. **Finish Instructions.** Convert pose, appearance, visibility, camera, ropes, effects, artwork, [propagation](../src/instruction_propagation.odin#L70), layout, deletion and reflow. Test mixed-domain rank changes and adjacent and non-adjacent restore. Remove superseded capture paths once equivalent.
4. **Share version state.** Convert workspace order, masks and other persisted fields. Route manual checkpoints, pre-update snapshots, saves and checkouts through pinned roots. Test deletion of a parent, undo after checkout, editing during save, stale worker results and failure recovery.
5. **Change storage with evidence.** Compare serialized bytes, save time, open time and random checkout for repeated checkpoints, one-part edits and large changes. Introduce the shared-block file format after the in-memory path is stable. Reopen every retained version and verify old projects, corrupted inputs and backups.

**Correctness checks.** Extend [long-session persistence and locked-file tests](../src/tests_persistence.odin#L39), [artwork eviction](../src/tests_topology.odin#L124), [versioning](../src/tests_integration.odin#L2053), [reverse capture](../src/tests_integration.odin#L4885) and [save during drag](../src/tests_integration.odin#L5838). Exercise a mixed sequence longer than the undo limit, undo and redo through every reachable state, branch, save, reopen and restore each version. Check exact geometry, exported artwork, rendered pixels, IDs, masks and dirty state. Run `build.bat` from the repository root.

**Performance checks.** Use optimized builds and the existing 2,000- and 5,000-part probes. Compare the first and last 100 captures of 1,000, plus separate undo and redo runs. Repeat with placed sheets, dense overrides, ropes and an active save. Report median, p95 and worst latency, blocks touched, unrelated records visited, bytes allocated, copied and uploaded, retained memory and file growth. Aim for p95 below 1 ms per ordinary command including history, with no step-count trend or periodic full-copy spikes. A one-part edit should change only its owning blocks. A checkpoint with no changes should add only metadata. Keep timing out of correctness assertions.
