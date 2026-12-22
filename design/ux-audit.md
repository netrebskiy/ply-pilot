# Ply Pilot UX audit and improvement plan

22 December 2026 · Windows working tree based on `367c085`, including local changes

**Start with two ways to commit the wrong edit.** A typed move can follow the mouse instead of the number. A command search for rotation can flip every linked copy. Both occurred in the same two-copy example. Fix these before adding controls or changing the workspace layout.

## What to preserve

| Reference | Where Ply Pilot already works well | Next improvement |
| --- | --- | --- |
| Blender and Shapr3D | Move, constrain, pick a pivot, snap and temporarily rotate during one gesture. The bottom bar follows the active tool. | Let the operator verify the exact value and target before confirming. |
| RAD Debugger and Superluminal | 3D and Arrange show related geometry together. The flat rejection dialog can highlight the offending faces for two specific problems. | Let users follow every reported issue to the evidence and return to their work. |
| Blick and Resolve | Step 3D sits beside the manual. The open step and the selected destinations can differ, which is useful for copying. | Make the source and recipients obvious at the moment of copying. |
| File Pilot, Sublime Text and Linear | Space searches commands, Ctrl+F searches panes, and holding Z gives a temporary overview. | Make the first result trustworthy, and let people explore without losing their place. |
| Figma | Linked copies have separate positions and share component edits. The Inspector already shows the number of copies. | Distinguish what is selected from what an action will affect. |

The [reference research](professional-ux-research.md) explains the comparison. Priorities below reflect the consequences of an error and the strength of the evidence. Frequency in production is unknown.

## Reproduced findings

I drove the app's GUI frame and input paths at 1280 × 720 using the built-in cabinet sample. I sent the first side panel to Arrange, duplicated it, offset the second copy by 110 mm, and selected one. The images are unmodified captures. The keyboard events were injected at the application's input boundary.

### 1. A distance can be silently ignored

At 2 px/mm, start **G**, move 30 px horizontally, lock **X**, type **12.5**, then press **Enter**. The [move preview](ux-audit/move.png) still read 15.00 mm, the numeric buffer remained empty and the committed displacement was 15 mm. Undo restored the starting position. A separate move canceled correctly with Esc.

[Windows text events](../src/platform_windows.odin#L574) carry a character with a zero virtual key. The [modal router](../src/interaction.odin#L2571) consumes these before the [Arrange transform branch](../src/interaction.odin#L2677). The [canvas input code](../src/canvas.odin#L303) already supports numeric entry. [Existing direct tests](../src/tests_integration.odin#L5600) can bypass the failing route. Instructions has a different input path.

### 2. Asking for rotation can change the cutting side of two parts

Press **Space**, type **rotate** and inspect the [only result](ux-audit/rotate.png). Enter executed **Flip Front/Back Side (Selected Flat)**. [Both outlines changed](ux-audit/flipped.png). Both parts switched from source face 1 to 0 and retained their individual positions. Undo restored both. The group edit is intentional. The search hit and singular label make its impact surprising.

| Query with one flat selected | Observed result | Intended result |
| --- | --- | --- |
| `rotate` | Only Flip Front/Back Side | Rotate · R · this placement |
| `move`, `pattern` | No results | Move · G and Pattern · T respectively |
| `flip flat side` | No results | Flip flat side · 2 linked copies |
| `find` | Only Flip Front/Back Side | Search active pane · Ctrl+F |
| `duplicate` | Duplicate Selected Items | Preserve this match and shortcut |

The [matcher](../src/interaction.odin#L212) accepts scattered letters in a title. The [action list](../src/interaction.odin#L566) omits common transform starts. [Enter](../src/interaction.odin#L2325) runs the highlighted match. The [flip implementation](../src/commands.odin#L675) targets the part group.

### 3. Find makes three different promises

* **3D.** Open Find, search for `a` and press Down on the cabinet sample. The camera fits a match. Esc closed Find and left the camera changed. [Preview moves the camera](../src/main.odin#L2097) and [close clears the input](../src/commands.odin#L1290).
* **Parts List.** Searching for `Top` showed [one TopShelf row and a 0/0 counter](ux-audit/parts-search.png). Enter did nothing. [Filtering](../src/panels.odin#L411) and [counting](../src/main.odin#L2044) use different rules.
* **Versions.** I created a checkpoint, moved a part 10 mm and searched for the checkpoint. The [footer advertised Enter to select](ux-audit/version-search.png). Enter restored the checkpoint, moving the part from X 332.8 to 322.8 mm. [Search dispatches Restore Version](../src/main.odin#L2140). This changes the working document. I observed no permanent data loss.

## Implementation order

Each numbered change can ship independently. The first two are the release priority. Keep the existing commands, one Arrange Edit mode, left-hand shortcuts and property-only Inspector. Preserve saved project behavior. No additional confirmation on routine edits.

### 1. Make numeric transforms reliable

* Route character input to the active Arrange transform before the generic discard. Handle the Windows keydown and text pair once. Keep the initiating shortcut, axis letters and held modifiers out of the number. Reuse the canvas parser and preserve text fields, Pattern and Instructions input.
* In the [existing transform hints](../src/shortcuts.odin#L54), show the entered expression, axis and evaluated value with units. For example, **Move X · 12.5 mm · this copy**. Keep the axis visible even when typed input defaults to X. Distinguish an incomplete value from a valid zero. While invalid, block acceptance and explain how to correct it. Backspacing to empty returns to the mouse.
* **Pass when** the full event sequence above previews and commits exactly 12.5 mm. Test negatives, decimals, axis changes, rotation, invalid input, Backspace, batched events and focus loss. Verify committed geometry before acceptance, one-step undo, redo and exported coordinates. Check the other copy stays put.

### 2. Make Space a dependable way to learn and invoke actions

* Expose Move, Rotate and Pattern through the same start paths and capability checks as G, [R](../src/interaction.odin#L2967) and T. Preserve the originating canvas and pointer position when opening the palette. Keep shortcut labels in sync. Add a small set of tested synonyms such as “find” and “flip flat side”.
* Rank exact commands and aliases before word prefixes and weaker matches. Keep useful abbreviations. If the only match is a weak scattered-letter match to an unrelated edit, require deliberate selection before execution. For a known but unavailable action, show the missing prerequisite on a specific search. Keep the empty list compact.
* Show **Flip flat side · 2 linked copies** before execution. Derive scope from the actual command target, including offscreen copies. Show **Rotate · this copy** for local pose edits. Reuse the selection summary where it describes the same group. Avoid counting every part each frame.
* **Pass when** the query table above works with one, two and many copies. Verify keyboard and pointer entry, no-selection cases, and cancel. Rotation keeps the receiving face and sibling poses. Intentional flip updates the correct group with one undo. Verify the resulting outlines in SVG and DXF.

### 3. Make Find reversible and separate it from Restore

* Capture the original view once when previewing the first result. Arrow keys preview, Enter accepts, Esc restores camera or pan and zoom, prior selection and focus. Clear stale preview highlights on no matches, tab changes and project replacement. Reuse the existing [temporary overview behavior](../src/commands.odin#L1352) as a reference.
* Drive Parts List count, current row and navigation from the filtered rows in their displayed order. For panes that only filter, advertise filtering and omit unsupported hints. On Versions, Enter should focus the matching row. Keep restoration an explicit, named action through the existing restore control and palette.
* **Pass when** searching Top shows 1/1, three successive previews cancel back to the exact starting view without adding history, and Versions search never changes the model. Explicit restore must still work. Check repeated names, hidden objects and a sorted list.

### 4. Put warnings next to the problem

This stage follows source inspection. I did not reproduce every rejection or publication error.

* [Send Flat](../src/panels.odin#L2017) lists the first [three rejected components](../src/main.odin#L617). The renderer already [highlights faces](../src/main.odin#L2252) for tapered slots and partial curved cuts. Let users move through all rejected components using the same view. Highlight a face only when the analysis identifies it. Otherwise frame the component and explain the failed check.
* [Check publication](../src/instructions_pdf.odin#L89) combines multiple problems in a [256-byte status field](../src/main.odin#L770). The [footer clips the message](../src/panels.odin#L2440) and [Windows dismisses it after three seconds](../src/platform_windows.odin#L750). Keep the summary and affected items in the existing Export pane until corrected or rechecked. Selecting a problem should reveal the page, step or callout. Reuse the same checks for headless export and preserve draft output.
* **Pass when** a fourth rejected part and a clipped step are reachable without rerunning the operation. Fixing one issue leaves the other visible. Reordering or deleting a step must never navigate to a stale target. Verify actual exported holes and open strokes separately from screen appearance.

### 5. Clarify multi-step edits and reduce visual competition

* The [copy prefix](../src/shortcuts.odin#L250) shows directions and the visibility setting. [Propagation](../src/instruction_propagation.odin#L70) excludes the source and skips empty targets. During the prefix, label the source and show destination counts beside S, B and F. For a known target set, outline the corresponding frames. Example — **From step 4 · 2 parts · 3 selected steps · visibility off**. Keep the second key immediate.
* The [blank workspace](ux-audit/blank.png) is immediately usable. Keep it that way. Offer a quiet hint in the empty 3D pane for opening a project or receiving a Fusion assembly. In empty Instructions, put Shift+E beside the existing first-step prompt.
* In the [status bar](../src/panels.odin#L2360), prioritize the active operation, scope, warnings and relevant keys ahead of CPU/GPU/Present counters. Keep the Profiler accessible. Test at 1280 × 720 and increased UI font size before adding more permanent chrome.
* **Pass when** users can identify the source and target steps before copying, predict visibility changes, and undo once. Test with step 4 open and steps 1, 2, 4 and 6 selected. Only 1, 2 and 6 should receive changes.

## Verification and performance

The release build and all 245 existing tests passed in an isolated copy. The additional GUI replays were diagnostic probes. Their findings above need permanent regression tests. This was an engineering audit, with no participant study or direct speed comparison against other products.

| Local measurement | Result | Interpretation |
| --- | --- | --- |
| 30 empty benchmark launches | Ready median 7.66 ms, p95 8.64 ms. Maximum private 4.30 MiB and resident 9.64 MiB at ready. | Preserve early paint. An earlier 10-run batch reached 10.07 MiB resident once. Recheck the memory target across cold launches. |
| 5 launches of the offset-objects test project | Median shown 5.85 ms, first present 66.43 ms, load finished 101.92 ms | Separate seeing the window from having usable geometry. These are internal timestamps for one small fixture. |
| Optimized shared-node probe, 200,000 segments | Two participants and two changed records. No topology rebuilds. Average preview synchronization 0.0014 ms across 24 updates. | This covers record preparation only. It excludes full rendering and display latency. |

For each change, repeat the cabinet tasks and measure a sustained interaction in an optimized windowed build using the [performance procedure](../tests/performance.md). Track input to visible response, CPU and GPU frame times, presentation, idle CPU, and unrelated geometry visited, copied, rebuilt and uploaded. Keep the under-4 ms work target separate from the 6.94 ms display interval at 144 Hz. Avoid full-scene work on a local edit.

Then observe occasional and daily users doing four tasks unaided — move precisely, rotate one copy, inspect and return, and resolve a publication warning. Alternate current and revised builds. Record wrong commits, restarts, time to the first correct result and repeated-task time separately. Ask which copies or steps will change before they confirm. Use those observations to reorder the later work.
