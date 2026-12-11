# UI Guidelines

This document defines the user interface architecture, layout conventions, interaction model, and visual standards for this application. It adapts **Ryan Fleury’s immediate-mode UI architecture** (`rfleury.com` UI series) and the **RAD Debugger (`raddbg`)** tiled-panel/tab model to our native Windows Odin CAD B-rep viewer and exact 2D vector exporter (see [AGENTS.md](AGENTS.md)).

---

## 1. Design Philosophy & Performance Bar

- **Latency & Responsiveness:** Instant cold boot, sub-4 ms frame times, `0.0%` idle CPU usage (`WaitMessage()` when `!ui.animating && active_job == .None`), zero UI freezes on file I/O, `.brp0` parsing, curve projection, or SVG/DXF export.
- **Windowing & Instant Launch:** Native Win32 GUI subsystem (`-subsystem:windows`, zero terminal window on launch) using `WS_OVERLAPPEDWINDOW | WS_EX_APPWINDOW` + `WM_NCCALCSIZE` so tiling window managers (**komorebi**) manage it cleanly while rendering our **custom borderless top bar** (no native title bar, no top action buttons). UI presents Frame 1 immediately; uninitialized or loading panes stay empty with a minimal cycling loading bar while model I/O and tessellation run asynchronously on the SPMD worker pool.
- **Color Scheme, Typography & Rounding:** Pure **dark black** surfaces with **crisp white** highlights, **Segoe UI** (`segoeui.ttf`) font, and **2px maximum corner rounding** across all UI elements.
- **Typed Views, Not Universal Watchers:** Unlike `raddbg` (where nearly every pane evaluates watch expressions), tabs host **typed domain views** (`Design_Space`, `Vector_Space`, `Outliner`, `Inspector`, `Diff_Inspector`, `Export_Log`). The panel/tab system is strictly view-agnostic.
- **Everything Is a Command:** UI widgets never mutate core application, model, or panel-tree state directly. Every user action emits a `Command` variant (`src/main.odin`) so all workflows are deterministic, undoable, serializable, and testable in `--headless` mode.

---

## 2. Core Immediate-Mode `UI_Box` Engine

1. **Single Fat Node (`UI_Box`):**
   - Every UI element (container, button, tab, splitter, drop site, viewport host, diff badge) is a `UI_Box` configured by a `UI_BoxFlags` bitmask and per-frame properties. No OOP widget hierarchy or vtables.
2. **Persistent Hash Cache + Per-Frame Intrusive Tree:**
   - Boxes are cached in a fixed-size hash table keyed by `fnv64a` (`UI_Key`), supporting `"Display###StableID"` so visible labels decouple from identity.
   - Tree links (`first`, `last`, `next`, `prev`, `parent`) rebuild every frame on `ui.frame_arena`; persistent interaction/animation fields (`hot_t`, `active_t`, `focus_hot_t`, `focus_active_t`, `view_off`, `view_off_target`, `last_touched_build_index`) live in `ui.persist_arena`. Unreferenced boxes prune when `last_touched_build_index < build_index`.
3. **Scoped Context Stacks:**
   - Avoid wide widget constructors. Push/pop layout and styling state on context stacks (`Parent`, `ChildLayoutAxis`, `PrefWidth`, `PrefHeight`, `MinWidth`, `MinHeight`, `Flags`, `OmitFlags`, `FocusHot`, `FocusActive`, `BackgroundColor`, `TextColor`, `BorderColor`, `CornerRadius`, `Font`, `FontSize`, `Transparency`, `Squish`, `HoverCursor`, `Tag`) using Odin `defer` scopes and single-box `set_next_*` auto-pop setters.
4. **5-Pass Constraint Layout Solver (`X` then `Y`):**
   - **Size kinds:** `Pixels` (and `Em = font_size * value`), `TextContent`, `PercentOfParent`, `ChildrenSum`, each with `strictness` in `[0.0, 1.0]` (`1.0` = rigid, `0.0` = elastic).
   - **Passes:**
     1. *Standalone* (`Pixels`, `TextContent`)
     2. *Upwards-dependent* pre-order (`PercentOfParent`)
     3. *Downwards-dependent* post-order (`ChildrenSum`)
     4. *Violation / constraint enforcement* (clamp `min_size`; distribute overflow shrink proportional to `1 - strictness`, skipping `AllowOverflow`)
     5. *Final positions & pixel snapping* (accumulate offsets minus `view_off` unless `SkipViewOff`; snap screen rects with `math.round()`).
5. **1-Frame-Delayed Signals & Idle-Safe Smoothing:**
   - `ui_signal_from_box` tests current input against the *previous frame’s* solved `rect`.
   - Exponential smoothing updates `hot_t`, `active_t`, `focus_t`, scroll offsets, and panel transitions. Set `ui.animating = true` only while any delta exceeds `0.005`.
6. **Single-Draw-Call SDF Rendering:**
   - Emit flat 64-byte `UI_Quad` records into `Draw_List` with per-quad `clip_rect` evaluated in the pixel shader so scissor changes never split draw calls.
   - 3D/2D viewports embed cleanly by reserving a `UI_Box` viewport rect and rendering the D3D11 scene/vector pass into its pixel-snapped bounds.

---

## 3. Tiled Panel Tree, Splitters & Tabs

### 3.1 N-ary Alternating-Axis Panel Tree
- The main window `content_rect` (between top bar and bottom status bar) is partitioned by a flat-array `Panel_Tree` of `Panel_Node`s indexed by `u32`.
- **Alternating Split Axes:** The root splits along `.X` (columns); each child level flips the axis (`.X -> .Y -> .X -> ...`). Splitting along a parent’s axis inserts a sibling directly; splitting perpendicular wraps the target node in a new internal parent.
- **Normalized Percentages:** Each child stores `pct_of_parent: f32`; siblings always sum to `1.0`. Target pixel rects are computed top-down from `content_rect` and pixel-snapped.
- **Internal vs. Leaf Nodes:**
  - *Internal nodes* own child panels and build **splitter drag handles** between adjacent siblings.
  - *Leaf nodes* own a list of **tabs** (`tabs`, `selected_tab`) and render the active view.
- **No Degenerate Wrappers:** Closing the last tab in a leaf closes that leaf; if its parent has only 1 remaining child, collapse/promote that child (merging into grandparent if axes match).
- **Panel Zoom (`zoom_root`):** Any leaf or subtree can temporarily zoom to 100% of `content_rect` (`Toggle_Zoom_Panel`) without mutating the underlying tree; non-zoomed panels fade out while the zoomed panel animates to fill.

### 3.2 Gutters, Animation & Splitters
- **Animated Panel Rects:** Leaf panels animate normalized `[x0, y0, x1, y1]` percentages toward their target rect, convert to pixels, inset uniformly by a gutter (`floor(font_size * 0.25)`), and snap to integer pixels.
- **Splitter Handles:** Placed between every adjacent sibling pair with an invisible hit strip (`± font_size / 3`) and directional resize cursor (`LeftRight` / `UpDown`).
  - *Drag:* Captures initial `(min_pct, max_pct)` on press, converts pixel delta to percentage delta, and enforces a minimum panel dimension (`>= 50px` per side).
  - *Double-Click:* Resets the two adjacent siblings to an equal `50/50` split of their combined `pct_of_parent`.

### 3.3 Borderless Tab Bars, Zoom Icon & RAD-Style Docking
- **Borderless Tabs:** Tabs have **no visual containers** (no background boxes or borders); the close cross (`x`) is combined inline with the tab name, and the active tab uses bright white text + a thin 1px underline.
- **Add Tab (`+` / `Ctrl+T`) & Zoom Icons:** The borderless `+` button sits directly after the last tab (and `Ctrl+T` opens it on the focused pane), launching the **reusable Palette widget** in Add-Tab mode (pure view list: `Enter` inserts into the current tab group; `Ctrl+Enter` enters keyboard pane insertion mode using `h`/`j`/`k`/`l` or arrow keys). The borderless **Zoom** button on the right renders as a small single rectangle (and switches to a **double overlapping rectangle** when zoomed in).
- **Per-Pane Search (`Ctrl+F`):** Every pane supports `Ctrl+F` to insert an inline search box at the top of that pane, filtering/highlighting its contents live.
- **Drag-and-Drop Docking:** Dragging a tab shows a **floating preview card**, subtle **between-pane boundary drop icons**, and an **in-pane center docking cluster** (top/bottom/left/right split-insert + center tab-group merge) that **only appears while the cursor is inside that pane's bounds**.

---

## 4. Default Workspace: 4-Pane Split & `Send Flat` Workflow

On startup (and on `Reset_Layout`), the workspace opens with a **4-pane horizontal split (`15% / 35% / 35% / 15%`)**:

```text
+---------------------------------------------------------------------------------------------------+
| PLY-PILOT                                                                               [-] [] [x]|
+--------------+-------------------------------+-------------------------------+--------------------+
| Outliner     | Design Space                  | Vector Space                  | Inspector          |
| (15%)        | (35%)                         | (35%)                         | (15%)              |
|              |                               |                               |                    |
| - 3D Bodies  |   Unarranged 3D Design Space  |   2D Exact Vector Space       | - Selected Item ID |
| - Sheets     |   - Imported .brp0 parts      |   - Unified Flat_Item model   | - X/Y/Rot (mm/deg) |
| - Parts      |   - Shaded B-rep + edges      |   - Sheet A (12x12") + Label  | - Sheet W/H & ID   |
| - Labels     |   - Multi-part picking        |   - Analytic Part & Label     | - Label Parent/H   |
|              |                               |   - Git-diff overlay          | - Effects (future) |
+--------------+-------------------------------+-------------------------------+--------------------+
| Status Bar: Ready                                                                       0.85 ms   |
+---------------------------------------------------------------------------------------------------+
```

### 4.1 Unarranged Design Space (`View_Kind.Design_Space`)
- **Pure 3D Canvas (Zero Text):** Renders in **orthographic mode** with **4x MSAA GPU anti-aliasing** and **GPU screen-space ambient occlusion (SSAO)**.
- **Arranged Parts Hidden:** Any 3D body with at least one active `.Part` in Vector Space is automatically hidden in Design Space (and excluded from picking/box-select) so only unarranged parts remain.
- **Controls:**
  - *Right-mouse drag:* Free orbit.
  - *Middle-mouse drag:* Pan (1:1 orthographic tracking).
  - *Left-mouse click:* Single selection by default; hold `Ctrl` for persistent toggle selection (`Space` / `Esc` deselects).
  - *Left-mouse drag:* Fusion-style box select (Left→Right = window/covered; Right→Left = crossing/intersecting).

### 4.2 Vector Space (`View_Kind.Vector_Space`)
- **Single Primitive (`Flat_Item`):** Every object in Vector Space—`Sheet`, `Part`, and `Label`—is stored in one contiguous array of `Flat_Item` fat structs (`items: [dynamic]Flat_Item`). All selection, transform, duplication, deletion, Inspector editing, rendering, and export operate uniformly on `Flat_Item`.
- **Explicit Parenting (`parent_id`):** Parent-child links (e.g. `Label → Sheet` or `Label → Part`) are assigned explicitly at creation or interactively in the Inspector—never inferred from spatial distance. Moving/rotating a parent transforms its `parent_id` children; deleting a parent cascades to its children.
- **Initial State:** Opens immediately (even before a 3D model is loaded) with a single `12" × 12"` (`304.8 × 304.8 mm`) **Sheet `A`** and an attached single-line stroke **Label `A`** pinned to its lower-right corner.
- **Automatic Unique Sheet & Part IDs (Zero-Alloc Live Recomputation):**
  - **Sheet IDs (`0..701`):** `A..Z`, then `Aa..Za`, `Ab..Zb`, …, `Az..Zz` (uppercase increments first, lowercase is the wrap count, capped after `Zz`). New or duplicated sheets always claim the lowest unused rank.
  - **Part IDs (`<sheet_group_id><unique_id_in_sheet_group>`):** Each `.Part` resolves its spatial `host_sheet_id` from its bbox center; instances sharing a `part_group_id` (created via `Ctrl+D`) collect their sorted unique host Sheet IDs (e.g. `A` + `B` → `AB`, `Z` + `Aa` → `ZAa`, off-sheet → `?`), numbered stably by creation order within each `sheet_group_id` (`AB1`, `AB2`).
  - **Static Single-Line Vector Labels:** `.Label` items display their `parent_id`'s `computed_id` using static single-line stroke vector geometry (`Proj_Face_2D` open polylines in `f64` mm), rebuilt only when the text or height changes.
- **Zero-Friction Controls:**
  - *`G` key:* Blender-style transform mode on selected `Flat_Item`s (`MMB` pan and `Wheel` zoom remain active; hold `Alt` for midpoint-origin rotation in 15° increments, release `Alt` to resume moving; `LMB`/`Enter` confirms; `RMB`/`Space`/`Esc` restores). Moving/rotating a `Sheet` carries its attached Label and spatially contained Parts (without double-transforming if both are selected).
  - *`Ctrl+D`:* Duplicates selected items (+ their attached `parent_id` children; selecting a `Sheet` alone duplicates only the blank `Sheet + Label`, while box-selecting a `Sheet` and `Part`s duplicates both) and immediately enters transform mode (`Esc`/`RMB`/`Space` cancels and deletes the ephemeral duplicates).
  - *`L` key (`Add Label`):* Attaches a new `.Label` to the selected `Sheet` or `Part` and immediately enters transform mode to place it.
  - *`Delete` / `Backspace`:* Deletes selected items (cascading to attached labels; removing the last instance of a `Part` restores its 3D body in Design Space).
  - *Left-mouse click / drag:* Priority hit-testing (`Label` → `Part` → `Sheet`) and Fusion-style box select (`Sheet` crossing `R→L` box-select tests perimeter edges only so crossing inside a sheet selects only the parts inside); hold `Ctrl` for persistent additive/toggle selection.
- **Single-File Multi-Color Export (SVG & DXF):** Exports all Vector Space items into one `.svg` / `.dxf` file with distinct colors and layers per item type (`Sheet`, `Part`, `Label`).

### 4.3 `Send Flat` Workflow
1. User selects one or more parts (or planar faces) in the **Design Space** pane.
2. User invokes **`Send Flat`** (via keyboard shortcut, Command Palette `F1`, context menu, or top-bar button), emitting `Command.Send_Flat{ part_ids }`.
3. Background SPMD worker lanes project the selected parts’ planar faces into 2D (`f64` mm, verifying coplanarity and arc/co-edge orientation) without blocking the UI thread.
4. On completion, the resulting flat profiles are **automatically placed into the Vector Space pane** (avoiding overlap with existing flats), smoothly animating into view and flashing a brief arrival highlight.
5. If a part was already in Vector Space and its upstream geometry changed, `Send Flat` updates the corresponding flat in-place and updates its diff state.

---

## 5. Visual Git-Diff Style Update Differences

Whenever an upstream `.brp0` file is reloaded or updated (e.g., after a Fusion 360 re-export), the application computes a structural & geometric diff against the previous snapshot and renders differences visually in **git-diff style** across both panes.

### 5.1 Semantic Diff Palette & Visual Grammar
All diff colors are defined as semantic theme tags (never hardcoded RGBs in widgets):

| Diff State | Badge / Prefix | 3D Design Space (Left) | 2D Vector Space (Right) |
| :--- | :--- | :--- | :--- |
| **Added** | `+` (Green) | Solid green-tinted shading + bright green analytic edges | Solid bright green vector contour (`+` tag) |
| **Removed** | `-` (Red) | Translucent red ghost mesh + dashed/muted red edges | Dashed red ghost contour where geometry previously existed |
| **Modified** | `~` (Amber) | **Paired overlay:** translucent red ghost of *old* geometry + solid green/amber highlight of *new* geometry (unchanged faces muted) | **Paired overlay:** dashed red *old* profile underneath solid green *new* profile, with delta callouts (e.g., `ΔW +4.0 mm`, hole shift vector) |
| **Unchanged** | *(none)* | Neutral desaturated/dimmed baseline so changes pop immediately | Muted neutral stroke so diffed contours dominate visual hierarchy |

### 5.2 Diff Display Modes & Controls
- **Diff Mode Selector** (in top bar / pane header when a diff is active):
  - `Overlay` *(default)*: Old (red ghost/dashed) and New (green solid) superimposed in the same coordinate frame for exact geometric comparison.
  - `New Only` / `Old Only`: Quick toggle (hold or press key) to blink-compare before vs. after.
  - `Changes Only`: Hides unchanged parts/profiles to isolate modified geometry in dense assemblies.
- **Diff Summary Pill & Hunk Navigation:**
  - Compact git-style summary pill in the top bar / status bar: `+N  ~M  -K` (clickable to open/focus a `Diff_Inspector` tab or filter).
  - Step through changed parts/flats via `F7` (Next Change) / `Shift+F7` (Previous Change), framing the active change simultaneously in both Design Space and Vector Space.
- **Sync / Resolution Actions (Command-Driven):**
  - Stale flats in Vector Space (whose source part changed in Design Space) display a `~ Stale` indicator until synced.
  - `Command.Sync_Updated_Flats` (or re-running `Send_Flat` on modified parts) updates Vector Space flats to the new geometry; `Command.Accept_Diff` clears the diff baseline once reviewed.

---

## 6. Typed Domain Views & Command Contract

Every tab hosts one of the following typed views (`View_Kind`), each owning isolated persistent UI state (camera, scroll, filter) and emitting only `Command` values:

- `Design_Space`: 3D unarranged B-rep viewport, part/face picking, 3D git-diff overlay.
- `Vector_Space`: 2D flat layout viewport (`Flat_Item`: Sheets, Parts, Labels), exact analytic curve & single-line stroke preview, 2D git-diff overlay, export bounds.
- `Outliner`: Flat/tree list of 3D bodies (with git-diff `+ / ~ / -` gutter badges and sent indicators) plus Vector Space items (`Sheet`, `Part`, `Label`).
- `Inspector`: Live editable properties (`X`, `Y`, `Rotation`, Sheet `W`/`H`/ID, Part group/host/overhang, Label parent/height/anchor) and future `Effects` stack for selected `Flat_Item`s.
- `Export_Log` *(optional tab)*: Headless/export diagnostics, coplanarity/tolerance checks, SVG/DXF output paths.

### Required Panel & Workflow Commands
- **Layout:** `Split_Panel`, `Close_Panel`, `Resize_Split`, `Select_Tab`, `Move_Tab`, `Close_Tab`, `Focus_Panel`, `Toggle_Zoom_Panel`, `Open_View`, `Reset_Layout`.
- **Design → Vector:** `Select_Parts`, `Clear_Selection`, `Send_Flat`, `Add_Sheet`, `Resize_Sheet`, `Add_Label`, `Duplicate_Selected_Flats`, `Delete_Selected_Flats`, `Remove_Flat`, `Export_SVG`, `Export_DXF`.
- **Diff:** `Reload_Model`, `Set_Diff_Mode`, `Next_Diff_Change`, `Prev_Diff_Change`, `Sync_Updated_Flats`, `Accept_Diff`.

---

## 7. Window Chrome, Focus, Keyboard & Theming

1. **Layering Order (per frame):**
   1. Top bar (menus, primary workflow actions: `Send Flat`, `Export`, Diff pill/mode toggle).
   2. Non-leaf panel splitter handles & boundary drop sites.
   3. Leaf panels (tab bar, zoom/menu controls, active view content).
   4. Bottom status bar (selection count, contextual shortcuts, units `mm`, background job progress).
   5. Floating overlays (tooltips, context menus, command palette, drag ghosts) with `DrawBackgroundBlur`, `DrawDropShadow`, and `SquishAnchored` transitions.
2. **Hierarchical Focus (`UI_FocusKind`):**
   - Only one leaf panel holds `FocusActive` at a time; suppressed automatically whenever a popup, context menu, or command palette is open.
   - Unfocused panels slightly dim borders and tab chrome so active focus is unmistakable. Clicking inside an unfocused pane emits `Focus_Panel`.
3. **Keyboard-First Shortcuts & Reusable Palette:**
   - `S` — Unified reusable Palette (Command Palette; the exact same widget is reused for `+` / `Ctrl+T` Add Tab and other pickers).
   - `Ctrl+T` — Open New Tab selector on the focused pane.
   - Inside any view selector palette: `Enter` inserts the view into the current pane's tab group; `Ctrl+Enter` enters **keyboard pane insertion mode** (`h`/`Left` = insert left, `j`/`Down` = insert down, `k`/`Up` = insert up, `l`/`Right` = insert right, `Enter` = tab group, `Esc`/`Space` = cancel).
   - `A` — `Send Flat` (send selected Design Space parts to Vector Space).
   - `Space` — Deselect parts (clears selection; also cancels active transform).
   - `Ctrl+F` — Toggle inline per-pane search box at the top of the active pane (`Up` / `Down` arrows step through matching results, `Enter` selects/focuses match, `Esc` closes).
   - `Esc` — Close palette / search, cancel active transform, or clear selection.
   - `Ctrl+,` / `Ctrl+Shift+,` — Focus next / previous panel (`Ctrl+Alt+Arrows` for directional focus).
   - `Ctrl+Tab` / `Ctrl+Shift+Tab` — Next / previous tab in active panel; `Ctrl+W` — Close tab.
   - `G` (Vector Space) — Blender-style move/rotate transform; `Ctrl+D` — Duplicate selected items into transform mode; `L` — Add Label to selected item into transform mode; `Delete`/`Backspace` — Delete selected Vector Space items; `F7` / `Shift+F7` — Next / previous git-diff change; `Ctrl+Shift+F` — Toggle Maximize Pane.
4. **Tag-Based Semantic Theming:**
   - Resolve fills, borders, and text via `UI_ThemePattern` tag stacks (`surface`, `floating`, `tab`, `focused`, `weak`, `accent`, `diff_added`, `diff_removed`, `diff_modified`).
   - Support global font-size zoom (`Ctrl+=` / `Ctrl+-`) with all margins, radii, and tab bars automatically rescaling in `em`.

---

## 8. Headless & Invariant Verification

Per [AGENTS.md](AGENTS.md), UI layout and workflow state must remain verifiable without a Win32 window:
- Panel tree invariants (`sum(pct_of_parent) ≈ 1.0`, no 1-child internal wrappers, valid `focused` / `zoom_root` / `selected_tab` indices) are checked in `verify_invariants(&state)`.
- The core `Design Space -> Select Parts -> Send Flat -> Vector Space` and `Reload -> Visual Diff -> Sync_Updated_Flats` flows must have deterministic `.cmd` replay scripts under `tests/scripts/` verifying zero memory leaks under `mem.Tracking_Allocator`.
