# Connections graph

Add an optional **Connections graph** panel to Arrange. The flat silhouette is the node. A line between two parts means they share at least one physical joint. Select either part to replace that line with a separate arrow from each tab to its matching slot. The arrow describes the fit. It implies neither assembly order nor load direction.

The [original interactive study](connections-graph.html) illustrates layout and selection with two decks, three ribs and a cross brace. Its connections are illustrative. It predates the visual requirements below. Leave the HTML unchanged and use this plan for the native panel's appearance.

## Visual contract

The panel is entirely graphical. Keep the canvas and its UI free of visible text, including tab captions, tooltips, IDs, counts, legends, status messages and zoom readouts. Use a graph icon for the tab. Keep the name **Connections graph** available to command lookup and accessibility tools. Use the existing application palette for actions.

**The inserting part supplies the color.** Assign a stable accent to each part, prioritizing contrast among parts feeding the same receiver. A filled tab, its arrow and the outline of the matching slot or open notch all use the tab owner's accent. Keep these endpoint colors in both overview and selection. A deck receiving four differently colored parts shows four colors. Selection changes the deck's outer contour and tint while preserving the colors on its openings. Leave ordinary holes and unmatched cuts neutral.

Draw just the engaged portions of an opening when separate tabs share it. Each portion inherits its own inserter's accent. For symmetric joints, use the two parts' respective marks and a fine undirected link. Where a color repeats, the endpoint shape, path and hover highlight still let the eye trace the fit.

Keep connectors quieter than the parts. Use a fine muted neutral stroke for a part pair, a translucent stroke in the inserter's color for a joint and a small arrowhead just outside the opening. Start near one screen pixel at normal DPI, roughly half opacity for lines and two-thirds for arrows. Keep the hit area wider than the painted path. Adjust by eye at real panel sizes.

## Interaction contract

| Action | Visible result |
| --- | --- |
| Open the panel | Reuse a current completed scan. Otherwise show the available flat parts. Keep scan state accessible through existing commands and headless output. |
| Clear selection | One quiet, unnumbered line per connected pair. Endpoint colors stay visible. |
| Select either part | Replace only incident lines with one arrow per directed fit, always pointing into the receiving feature. Keep all nodes stationary. |
| Shift or Ctrl + click | Toggle membership. Expand the union of incident pairs once, even when both ends are selected. |
| Hover an arrow | Emphasize that path and fade the others. Preserve selection. |
| Drag a node or the background, scroll, reset | Change the panel layout or camera only. Escape during a drag restores its starting position. Otherwise Escape clears selection. |

## Structural data

Build a read-only index in a new `src/structure.odin`, independent of panels, draw calls and selection. The model owns geometry. A completed `Joint_Results` owns the evidence for each fit. The index gives other features direct access to either side of a connection without searching the assembly or copying contact spans.

```odin
// Proposed types. All indices except flat_id belong to one published snapshot.
Structural_Range :: struct { first, count: u32 }

Structural_Part :: struct {
    flat_id: u32,           // Flat_Item.id, resolved through vector_space_find_by_id
    body: u32,              // assembly occurrence in the current Render_Snapshot
    joints: Structural_Range,      // owned endpoints in the endpoint array
    connecting: Structural_Range,  // incident connection IDs in the adjacency array
}

Structural_Endpoint :: struct {
    owner: u32,             // Structural_Part index
    role: enum u8 { Tab, Slot, Notch, Seat, Guide, Bore },
    feature: u32,           // source feature interpreted by role and joint kind
    anchor_mm: Vec2_f64,    // local to the flat projection
    located: bool,
}

Structural_Connection :: struct {
    a, b: u32,              // endpoint indices, tab first for a directed fit
    result: u32,            // index into the corresponding Joint_Results.items
    directed: bool,
}
```

For example, a rib's tab and a deck's slot are two owned endpoints. One connection refers to both. Both parts list the same connection ID. A query from the deck can follow that ID back to the rib. A slot shared by two disjoint tabs has one slot endpoint and two connections. Contact walls and split spans describe a fit and never increase the joint count.

Keep the parts, endpoints, connections and adjacency IDs in flat owned arrays. Count, prefix-sum and fill the two ranges per part. Build a separate list of unordered part pairs with ranges into a connection-ID array for display. Never swap the endpoint order in the underlying connection when sorting by pair. Traverse cycles and opposite-direction fits without assuming a tree. No positions, colors, selection or zoom in these records.

### Resolve the part reference

1. Index committed `.Part` items by ID, linked group and validated source identity. Skip ephemeral previews. Use `component_key` for linked copies, never a display label, position, array slot or projection pool ID. Reject stale, missing or detached bindings for connectivity. Show such flats separately as unresolved.
2. **Proposed identity rule** — represent each real assembly occurrence with its flat silhouette. Several bodies can share one flat definition and have different neighbors. Keep the occurrence identity in the data and give each occurrence its own graph position. An Arrange duplicate is another layout of a part. It creates no assembly edges. Keep linked flat IDs as aliases, with a deterministic representative for selection. Never form all combinations of copies or infer mates from quantity.
3. Match the exact source body first. For repeated occurrences validate the component token and body correspondence. Follow the flat-only companion relationship for sheet metal. If a body has no flat or an ambiguous binding, record the unresolved endpoint and omit its link from the drawing. Preserve the detector record. Sending the missing part to Arrange should resolve it without a new scan.
4. Use the source tip and mouth for ordinary tabs and slots. Resolve the actual projected cut side, including flipped faces. Map occurrence coordinates into the source frame before projecting in `f64` with the saved basis. Reuse the validated frame logic in `fold.odin` and face checks in `vector_refresh_holes`. Validate against the source loop or segment before placing a marker. A projected joint center alone can land inside a wall. If the anchor cannot be located, preserve the connection in the index and use a neutral boundary mark. Keep uncertain geometry free of joint colors.

### Detection and lifetime

- `src/joints.odin` already stores tab and slot body IDs, feature IDs, kind, status and contact geometry. Use the full detection-only path used by Instructions. Factor out the completed assembly result so both consumers can borrow it without depending on which studio is open. Preserve the separate Arrange `Cmd_Detect_Tab_Slots` path, which can scope detection, refresh layers and push undo. Graph inspection must never trigger those effects.
- Request a scan explicitly through the palette or headless command. Do not start one on panel open, selection, movement or project load. A scoped scan cannot establish that the rest of the assembly is disconnected. Check generation, clearance, scope and completion. The current `joint_detect` sets `valid` before dispatch, so publish only after the job finishes and the snapshot still matches.
- Extract the physical duplicate and competing-seat checks from `instruction_mating.odin` without its step visibility rules. Count confirmed fits only. Keep diagnostics for ambiguous matches, interferences, unresolved parts and unpaired features in the headless dump. Manual slot flags alone supply no mate. Preserve symmetric cross-laps as undirected connections with two seat markers. Show guide and bore roles by their actual kind.
- Build from immutable inputs on the existing worker pool. Publish the index with its source result lifetime. Drop dependent references before `joint_clear` destroys the arena. Reject late results after a model or binding change. Model replacement invalidates detection. Changes to flat membership, face or projection invalidate the relevant bindings or anchors. Arrange pose, selection and graph dragging invalidate neither. No structural data or graph layout needs a new project chunk.

## Implementation sequence

1. **Headless data first.** Separate completed assembly results from studio UI state. Add the structural builder, incident-connection and opposite-end queries, and a deterministic headless dump sorted by occurrence and feature IDs. Verify a two-tab fixture, a shared opening, a disconnected part and repeated components before drawing anything.
2. **Open the panel.** Append `.Connections_Graph` to `View_Kind` in `ui.odin` without changing existing numeric values. Register the internal name, parser, icon-only tab, Arrange eligibility, palette entry, panel dispatch and exhaustive switches in `instructions.odin`, `interaction.odin`, `panels.odin` and `main.odin`. Reuse `Cmd_Open_View` and panel splitting. Keep existing workspaces and the property-only Inspector intact.
3. **Draw the overview.** Store camera and positions by panel view ID. Lay out each connected component once using breadth-first layers from a high-degree part, stable ID ordering and measured silhouette bounds. Pack components and isolated parts with gaps. Reuse projected contours and holes through a graph-local transform and clip. Draw neutral links behind silhouettes and detail arrows above them. Resolve each matched feature’s color from the directed connection’s inserting endpoint. Draw colored receiving edges over the selection contour. For shared openings use the individual contact spans to locate each color. Never write into Arrange transforms, artwork or export paths.
4. **Connect selection and detail.** Use `Cmd_Select_Flat` and the existing selection rules for ordinary picks. Resolve aliases in both directions. When one flat represents multiple occurrences, a graph pick focuses the precise occurrence locally and selects the corresponding flat. An Arrange pick highlights its matching occurrences. Implement pan, zoom, drag preview, cancellation and reset as per-view operations. Keep graph layout session-local and out of document undo.
5. **Verify scale and compatibility.** Build adjacency in linear space. Revisit only incident pairs on a selection delta or node drag. Cull by viewport and reuse contour data across occurrences. Keep a single path for 1 through 200,000 items. Allocate nothing for a closed, unused graph. Measure before adding more indexing.

## Acceptance checks

- The study has six nodes, eight unordered pairs and sixteen fits. No selection gives eight lines. Selecting one deck gives eight arrows and four lines. Selecting one rib gives four arrows and six lines. Selecting a deck and one rib gives ten arrows and three lines. Selecting both decks gives sixteen arrows. Every arrow still points to the receiving slot or notch. These counts are test expectations only.
- Headless fixtures cover opposite directions between the same parts, multiple contacts on one tab, ambiguous and interfering matches, a symmetric lap, mirrored occurrences, a flipped receiver, a flat-only companion, linked duplicates, deletion, undo and reload. Confirm that moving a flat leaves the structural dump unchanged.
- Check rendered pixels in the overview, selection and hover states. Verify text-free panel chrome and canvas, subtle lines, small arrowheads, hollow slots, open notches, visible holes, clipping and no line underneath an expanded pair. Sample both sides of each fit. The tab and receiving edge must share the inserting part’s accent through selection changes. Include a shared opening and a part that both inserts and receives. Check that clearing selection restores the overview. Opening, dragging and canceling must preserve model geometry, export output and undo depth. Old `.plyp` files must still open.
- Run `build.bat` from the root. Separately profile optimized builds with real selection, drag, pan and idle interactions. Record frame time, visited pairs, unrelated contour visits, copied and uploaded bytes, initial build time and memory. Check the 4 ms frame budget, 144 Hz, zero idle CPU and the empty-app memory target. Keep timing out of correctness tests.
