# Implement the Connections graph in Ply Pilot

Build the native **Connections graph** panel in Arrange and the reusable structural data behind it. The goal is to let someone look at the flat parts, see which ones fit together, then select a part and trace each fit to its exact opening.

Read `AGENTS.md` and `design/connections-graph-plan.md`. The plan sketches the data model and integration points. Use your judgment on the implementation. The existing `design/connections-graph.html` is an early interaction study. Leave it unchanged. The visual direction below supersedes its styling.

## What the user should see

- **No visible text anywhere in the graph canvas or its UI.** Use an icon-only tab. Omit captions, part IDs, counts, legends, tooltips and status text. Keep the panel discoverable through the application palette.
- **The flat parts are the nodes.** Draw the actual projected silhouettes with their holes, slots and open notches. Space them so the connections are easy to follow. Keep positions stable when selection changes.
- **Color follows the inserting part.** If an amber rib and a green brace fit into one deck, the rib's tab and its opening on the deck are amber. The brace's tab and its opening are green. This holds for slots and notches, with either end selected or neither. Keep unrelated cuts neutral and preserve these colors under the selection outline.
- **Keep lines and arrows subtle.** Show one fine, subdued line per connected pair by default. Selecting either end replaces that line with one small arrow per joint, from tab to opening in the inserter's color. Keep the silhouettes and mating features visually stronger than the connectors. Give thin paths a generous hover area.
- Multi-selection expands each affected pair once. Hover emphasizes an individual fit. Clearing selection restores the overview. Support pan, zoom and dragging parts within the graph. Escape cancels a drag. Graph positions are local to the panel and independent of Arrange poses.

## Build the foundation

Start with a headless structural index. A structural part references its flat part, its own joint features and the connections incident to it. Store each physical connection once, with references to both endpoints, so other features can traverse from either side. Keep direction independent of selection and pair sorting. Derive the overview by grouping connections by unordered part pair.

Use the existing detector in `src/joints.odin` and the assembly matching logic in `src/instruction_mating.odin`. Reuse completed, current, full assembly results. Keep detection explicit. Opening or navigating the graph should leave slot layers, geometry and undo history untouched. Keep distinct assembly occurrences separate even when they share flat geometry. Duplicating a cutting layout creates no new physical connections.

Resolve tab tips and receiving edges in the correct projection frame, including flipped faces and repeated occurrences. Preserve separate fits when tabs share an opening, and color their respective spans. Treat symmetric joints as undirected. Keep ambiguous matches out of the confirmed graph.

Integrate the panel through the existing Arrange view, command and selection paths. Keep the structural index independent of drawing and UI state so future features can use it directly. Reuse projected geometry and update incident links locally on selection and drag.

## Verify and hand back

Exercise a real assembly. Check a receiver with multiple inserters, an open notch, a part that both inserts and receives, and selection from both ends. Verify rendered colors, direction, legibility at normal zoom and the absence of visible text. Check headless traversal, linked copies and undo round trips.

Run `build.bat` from the repository root. Measure selection and dragging in an optimized build, including unrelated geometry visited, rebuilt or uploaded. Report what shipped, what you verified and any remaining limitations. Include overview and selected-state captures for visual review.
