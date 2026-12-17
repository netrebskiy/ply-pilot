# Instructions Studio

Product specification for Ply Pilot · [Phased implementation plan](InstructionsStudioPlan.md)

## 1. Design goals

Optimize the time to create **and revise** a readable assembly booklet. Keep the right hand on the mouse if desired. The left hand can run every shortcut. Give immediate visual feedback, expose the affected scope before editing and automate routine work with reversible local overrides. An author should be able to correct a single exception without rebuilding a sequence.

The main workflow is to import and nest parts in Arrange, disassemble the finished model in Step 3D, review the forward sequence on Canvas, paginate it, refine exceptions and export a PDF. Nesting can finish later. Missing sheet information never prevents authoring.

**Reference case.** The 23-page Sears Tower booklet motivates shared sheet strips, reverse assembly, repeated roofs, close-ups, color-coded mating zones, directional arrows, visible engravings and editorial pages. Keep these editable after CAD and nesting changes. The print palette belongs to the artwork. Surrounding controls follow Ply Pilot's compact monochrome UI.

### Studios and panes

- One project, shared immutable model snapshots, Arrange sheets, detected joints, differences, versions and undo history. Switch in the top bar or by shortcut. Preserve each studio's layout, selection and viewport session. Switching does not reload geometry.
- Keep the existing Arrange workspace. Instructions opens with **Step 3D** (48%), **Canvas** (37%) and **Inspector** (15%). Outliner, Parts List, Versions, Diff Inspector and Export Log are dockable. Reset Layout affects the current studio only.
- Step 3D shows one active illustration at its publication aspect. Canvas shows all illustrations, including those without a page. Inspector keeps the scope visible while switching between part, camera, overlay, page and theme controls. Support mixed values and precise entry for all editable properties.
- Keep the Instructions Inspector property-only. Put commands such as Peel, Add Page, Frame and Export in the filtered command palette. Show the number of selected parts and views and how many pairs can be edited.
- Appearance applies to eligible selected parts in selected views. Color accepts a publication swatch, a six-digit RGB hex value or Auto. Preview valid input in Step 3D and Canvas. Escape discards the preview. Enter or Ctrl+Space commits one undoable edit. Export uses committed values. Material offers Auto, Plywood, Matte and Metal. Each property can show Mixed independently. Reset Appearance leaves visibility intact and never changes Arrange.
- With no model, offer import and project open. With a model and no instructions, show the complete assembly and an empty infinite Canvas. Start with zero pages. Preserve work on studio changes, save, reload and version restore.

## 2. What the author edits

| Entity | Owns | Rule |
| --- | --- | --- |
| Occurrence | One physical instance, its CAD binding and display bodies | Copies of the same definition remain independently selectable. |
| Assembly step | An operation in the canonical forward sequence, its participants and default motion paths | Each physical part is introduced once within its construction sequence. |
| Illustration | One view of one operation, camera, pose choice, visibility, overlays and optional pose overrides | A new operation gets a primary illustration. Extra views never consume another part. |
| Canvas object | An illustration, page, note, arrow or other artwork at an independent position in millimeters | Every object can sit anywhere, including outside pages. A printable object can belong to at most one page. |
| Sub-assembly | A local construction sequence and explicit mappings to its finished instances | Installing a completed unit in the parent does not consume its children again. |

IDs survive reordering. Numbers, captions, sheet badges and array indices are derived. The word **step** on Canvas normally refers to a primary illustration. Each additional view is a separate selectable tile under the same step number, such as 7a and 7b. Selecting a tile edits that view only. Select All Views of Step explicitly includes its siblings. Structural commands deduplicate parent step IDs and display the affected view count.

### Reverse creation and forward evaluation

1. Begin with eligible physical occurrences in **Remaining**. Exclude flat-only geometry, score helpers and duplicate render representations. A draft shows the remaining assembly. Assign selected parts in place or accept a move, rotation or Quick Peel to stage them at an exploded pose. A canceled operation makes no assignment.
2. Commit a nonempty peel to prepend a forward operation and start a fresh draft with those parts removed. Copy the working camera into the new view and the next draft. Navigation never commits or creates a step. Save an unfinished draft. Returning to it restores its selection context and pose.
3. **Finalize Base** previews the remaining list and explicitly creates a first, installed foundation step from it. If empty, just finish peeling. Later imports and deleted assignments go to **Unassigned**, never silently into the base. Warn on unresolved drafts and unassigned parts before publishing.
4. In a finished sequence, earlier installations appear at home, current participants at the chosen pose and later parts are absent. While peeling, Remaining supplies provisional foundation context to committed steps. Unassigned additions stay out of published views. A view may show the exploded pose, a waypoint or the installed result. A detail view may focus on only part of that scene.
5. Store physical transforms relative to the home pose, with a local pivot, translation in millimeters, normalized rotation and an ordered list of optional intermediate rigid poses. Insertion runs from exploded through the waypoints to home. Never change the source B-rep.

### Editing the sequence

| Action | Result |
| --- | --- |
| Insert or reassign | Choose a destination in the same sequence. Move membership and default path once. Preview affected later views. Reject duplicate ownership. |
| Split | Put the chosen subset in a new adjacent step, copying the source camera and pose settings. Keep the original cell, stage new views and transfer unambiguous part-bound overrides. |
| Merge | Merge adjacent steps in the same sequence, preserving paths. Keep the first primary and retain other illustrations as extra views. Preserve their pose and camera choices where applicable. |
| Reorder | Move whole steps in forward order. Recompute later eligibility, joints, numbering, sheet allocations and transitions. Preserve authored cameras and overrides by ID. Preview layout conflicts before commit. |
| Delete step | Preview affected views and cells. Move participants to Unassigned or an explicitly chosen step. Preserve unaffected page artwork and flag orphaned anchors. |
| Add view | Copy the active illustration as an independently editable view. Choose Exploded, Installed, Waypoint or Detail. Stage it beside its siblings. |
| Remove view or placement | Removing a placement returns the view to staging. Removing a view keeps the step, promoting a sibling if needed. Protect the last view until the step is explicitly deleted. |
| Reset | Offer separate resets for camera, pose, visibility and overlays. Reset Pose restores the authored default path. Reset Step Motion returns it to home. Unassign is a separate command. |

Structural edits preview affected dependents and commit atomically. Unresolved anchors remain visible in review. Never silently discard manual artwork. In a single selected view, dragging an installed context part does not reassign it. Use Move to Step explicitly.

### Sub-assemblies and repeated builds

Group a hierarchy node or selected occurrences into a rigid unit. Enter its isolated sequence to author the build, then return to the parent to position the completed unit. Show a breadcrumb and preserve the parent selection. Reject cycles and overlapping ownership.

Compare definition multisets and relative rigid poses in a common local frame to suggest repeats. Require a one-to-one correspondence and show matched instances before linking. Ambiguous, mirrored or materially different assemblies require review. Store explicit instance-to-member maps. A green frame and ×N badge present the shared build once. The parent can move each finished instance independently. Editing a shared recipe previews all affected instances. Make Unique detaches one before a local change. Support the separate shell on reference pages 13–19 and the four roof caps on page 18.

## 3. Selection and direct bulk editing

**Select where, then what.** No bulk mode or copy/paste step is required. Selecting views 5–12, orbiting, panning, picking a front wall and hiding it must work without losing the eight-view selection. Each gesture is separately undoable.

- Keep selected illustration IDs, active illustration, range anchor and selected occurrence IDs independent. The active view belongs to the selection. An empty view selection disables document camera edits. Page and annotation selections have their own explicit scope.
- Plain click selects a single tile. Clicking an already-selected tile activates it while preserving its group. Provide Select Only for collapsing the group. Shift-click selects a range in forward reading order, Ctrl-click toggles, and box selection crosses pages. Removing the active tile activates the nearest remaining one. Include staged views in sequence navigation.
- Previous and Next cycle inside a multi-selection. With one selected, follow the full sequence. Page, sub-assembly and booklet selection commands show their count. Canvas navigation never edits a publication camera.
- Step 3D and Outliner picks change the occurrence set only. Shift-click adds and Ctrl-click toggles occurrences. Drag left to right for containment or right to left for crossing. Use hierarchy, radius, identical definition, assembly descendants, matching repeat members, sheet, current participants, or joint neighbors. Hidden occurrences remain available in the Outliner. Selecting a copy never implies all copies.
- Keep active and selected borders distinct. Show, for example, **Step 7 of 42 · 6 views · 2 parts · 10 of 12 applicable** in the header. Expose skipped targets and reasons. Empty applicability is a no-op with feedback. Mixed values remain mixed until explicitly set.
- Freeze the target IDs and original values at gesture start. Preview from those originals on every update. Commit once on release or confirmation, cancel completely on escape, capture loss or invalidation. Coalesce wheel bursts on the same targets into one undo entry. Undo restores the full selection's changes. No-op edits create no history.
- Only selected views receive local edits. Derived transition symbols or sheet counts outside that set may refresh. Changes to an assembly operation, linked repeat, component tag or document theme are separate, explicitly labeled scopes with impact counts.

### Camera behavior

Each illustration owns an independent orthographic camera with full orientation including roll, target and scale. Creation copies values once. There is no automatic propagation through later steps. Persistent camera links are deferred. Use one camera for framing. A page cell controls aspect and clipping, with no second pan/zoom transform.

Step 3D uses the illustration aspect from the first draft. Shift+E keeps Remaining active and freezes the new tile. No saved tile is highlighted while the draft is active. Clicking a tile switches to direct editing of that view or its selected group. One camera gesture creates one undo entry. Returning to Remaining restores its framing. Finalize Base uses the draft camera. Temporary isolation and selection outlines stay out of saved illustrations.

| Gesture or command | Applied independently to each selected illustration |
| --- | --- |
| Right drag or Shift + middle drag | Apply the active gesture's local rotation to each starting basis about its own target. Inner disk orbits, outer ring rolls. Preserve scale. |
| Middle drag | Apply equal fractions of frame width and height in each target's own right/up basis at its own scale. |
| Wheel | Multiply each scale by the same factor about its frame center. Preserve target and orientation. |
| Two-finger touchpad scroll | Turntable orbit in either 3D viewport. Hold Shift to pan or Ctrl to zoom. Precision Touchpad pinch zooms independently. Group motion through release and inertia into one edit, including modifier changes. |
| Three-finger touchpad drag | Pan in either 3D viewport when the driver exposes raw contacts. Preserve orientation and zoom. Keep Shift + two fingers available. Windows may also handle assigned three-finger swipes. |
| View gizmo or view preset | Set the same orientation, preserving each target and scale. |
| Match Orientation | Copy active orientation including roll. Preserve each target and scale. |
| Match Framing | Copy active target and vertical span in the common assembly frame. Preserve orientation. |
| Match Camera | Copy orientation, target and vertical span. |
| Frame Each | Fit selected visible parts in each view, otherwise its current participants, then eligible context. Preserve orientation and use each cell's aspect and margins. Skip empty scenes. |

Measure drag fractions against the active **image**, excluding letterboxing. A 10% upward drag moves each image upward by 10% of its own height. Keep the vertical span on template changes and warn about clipping. Use the document's default cell aspect for staging. For absolute target copies across unrelated assembly frames, require a known transform or skip with a reason. Relative local camera gestures work across frames.

Hold Overview for temporary inspection and release to restore framing. It never records a camera change. Provide roll reset, precise angles, scale and pan in Inspector. Settled Canvas, Step 3D publication preview, PNG and PDF must agree.

### Visibility and motion

Resolve in this order.

1. **Assembly eligibility** determines which occurrences exist at this point.
2. **Saved presentation** uses sparse overrides per illustration and occurrence. Automatic follows the scene default. Visible, Hidden and Ghosted are explicit. Show restores eligible geometry, including hidden context, without introducing future parts. Ghosted retains outlines. Reset removes the override. Preserve temporarily inapplicable stored overrides for review after a reorder.
3. **Temporary inspection** isolates geometry, exposes hidden candidates or previews joints in Step 3D only. Leaving inspection restores the authored view. Never export it.

Hide, Show, Ghost and Reset are idempotent across mixed selections. Apply to every eligible selected view/occurrence pair. Hiding a wall installed in step 2 in views 6–10 changes neither its step nor sheet usage. Suppress automatic labels, arrows and joint highlights whose anchors disappear. Flag manual anchors for review. Hidden geometry cannot be picked in the normal viewport.

Bulk pose edits target selected moving participants in each view, using local overrides. Offer translation, rotation, explosion multiplier, uniform clearance, align direction and reset. Skip installed context and report it. Editing the shared step path is explicit. Motion in the draft defines the default operation. Preserve relative positions inside a rigid group.

### Motion constraints

Translate in the view plane by default. Axis locks cycle world then local, using a verified occurrence or plate frame. Plane locks exclude the named axis. Rotate about the selection centroid or a snapped pivot in each view, with 15° snapping and a free option. Numeric distances support millimeters and inches, angles use degrees.

For joint withdrawal, inspect current confirmed contacts crossing the moving boundary. Ignore internal joints. Reverse the insertion axis when moving the tab and use the opposite sign when moving the receiver. Combine compatible directions and preview a separate axis per independent part or one common direction per rigid group. Never deform a group to satisfy conflicting constraints.

Quick Peel previews clearance of at least the greater of 25 mm and 1.5 times engagement. Show ambiguity, interference, missing or stale detection and incompatible axes. Let the author choose a candidate, clicked face normal, plate normal or manual direction. No silent choice or claim of collision-free assembly. A scoped result must cover the requested boundary.

## 4. Left-hand shortcut map

This is the authoritative binding table for Instructions, including shared commands while this studio is active. Every shortcut uses the physical US-QWERTY positions **1–5, Q W E R T, A S D F G, Z X C V, Esc, Tab, Space, left Ctrl and left Shift**. Use the left end of the space bar. Keep positions stable across keyboard languages. Display the physical reference labels and a small key layout hint in the active mode. The right hand may stay on the mouse. No shortcut requires a mouse button, right-side key, keypad, function row or simultaneous stretch between distant letters. Conventional mouse gestures remain available.

In the tables, `+` means hold the modifier, a space means press and release in sequence, and each row has one binding. A prefix shows a small labeled choice strip immediately. It waits for a choice without a timing requirement. Escape cancels. An unknown second key cancels and is consumed. Command names in the palette, menus and tooltips must use this same map. Every command without a dedicated binding is reachable by browsing the palette without typing.

### Studio and shared controls

| Keys | Action |
| --- | --- |
| `Ctrl+1` | Switch to Arrange |
| `Ctrl+2` | Switch to Instructions, also available from Arrange |
| `Ctrl+Z` | Undo |
| `Ctrl+Shift+Z` | Redo |
| `Ctrl+S` | Save project |
| `Ctrl+Shift+S` | Save As |
| `Ctrl+T` | Add tab |
| `Ctrl+W` | Close active tab |
| `Ctrl+Tab` | Next tab |
| `Ctrl+Shift+Tab` | Previous tab |
| `Ctrl+F` | Search focused pane |
| `Ctrl+Shift+F` | Maximize or restore pane |
| `Tab` | Focus next pane when idle |
| `Shift+Tab` | Focus previous pane when idle |
| `Space` | Browse commands, including New/Open Project, font size, differences and export |
| `Esc` | Cancel the innermost pending action, then exit temporary inspection, then clear focused selection on a separate press |

### Canvas and Step 3D

| Keys | Action |
| --- | --- |
| `1` / `2` | Previous / next view |
| `Shift+1` / `Shift+2` | Extend the selection backward / forward |
| `G` / `R` | Move / rotate the selection in the viewport under the pointer |
| `A` | Align to the indicated side or hold Shift for centers |
| `S` | Adjust spacing about the selection center. Scale a single Canvas illustration, note or arrow. Preserve physical component dimensions. |
| `Ctrl+A` | Select all views on Canvas or all visible parts in Step 3D |
| `Ctrl+Shift+A` | Invert the visible part selection |
| `Alt+A` | Clear part selection |
| `Shift+E` | Commit the current peel from either pane, including an active draft transform |
| `Shift+F` | Frame Each in Step 3D or fit selected tiles on Canvas |
| `Z` | Hold Overview, release to restore |
| `C A` | Match Orientation |
| `C S` | Match Framing |
| `C D` | Match Camera |
| `C F` | Frame Each publication camera |
| `C R` | Reset roll |
| `C Q` | Enter keyboard camera adjustment |
| `C 1` | Front |
| `C 2` | Right |
| `C 3` | Top |
| `C 4` | Isometric |
| `C 5` | Reverse the current viewing direction, keeping up |
| `Shift+G V` | Invert visible occurrence selection |
| `Shift+G S` | Expand selection to visible parts with unambiguous bindings on the same Arrange sheets |
| `Shift+G C` | Expand selection to visible occurrences of the same components |
| `Shift+G A` | Select all visible parts |
| `Shift+G T` | Expand selection to visible plates of the same thickness |
| `V D` | Hide selected occurrences in selected views |
| `V S` | Show selected occurrences in selected views |
| `V G` | Ghost selected occurrences in selected views |
| `V R` | Reset selected visibility overrides |
| `V A` | Exit isolation and restore authored visibility |
| `V E` | Temporarily isolate selection |
| `V F` | Temporarily focus current participants |
| `V T` | Toggle between Remaining and the active saved view before finalization. Each retains its own camera. |
| `V C` | Toggle temporary joint preview |

Camera and visibility sequences also work from the Instructions Outliner while preserving selected views. In the Outliner, use the list controls below to select hidden occurrences. In a draft, saved visibility targets the draft illustration. Temporary inspection never replaces a saved override.

### Step 3D only

| Keys | Action |
| --- | --- |
| `W` | Hold for hierarchy selection with the wheel, or tap to open the hierarchy picker on release if no wheel or radius input occurred |
| `E` | Assign selection to the current peel draft in place |
| `F` | Preview Quick Peel for selected remaining parts. Use a confirmed extraction direction or a common plate normal when no joint is found. |
| `G F` | Move along the first selected plate's normal. Repeat F for reverse, available joint directions and free movement. |
| `Shift+F` during Move | Toggle rigid and individual plate normals |
| `G` / `R` | Translate in the view plane or rotate around the viewing direction. Pose edits are local to selected illustrations. |
| `Shift+R` | Reset selected pose overrides |
| `Shift+S` | Group as sub-assembly |
| `T` | Enter selected sub-assembly |
| `Shift+T` | Return to parent sequence |
| `Q` | Open step actions including Finalize Base, Insert, Split, Merge, Reassign, Reset Step Motion and Delete |

### Canvas only

| Keys | Action |
| --- | --- |
| `E` | Place selected views on the last page. Use Detach selected views from pages in the palette to return them to staging. |
| `Q` | Add page |
| `Shift+Q` | Preview automatic pagination |
| `R` | Rotate selected illustrations or artwork about their shared center. Illustration frames remain rectangular and upright. |
| `G` | Move selected placements or artwork. Moving a page carries its contents. |
| `T` | Add an illustration of the active step |
| `3` | Select only the active tile |
| `Shift+3` | Select all illustrations of the active step on Canvas |
| `X` | Open the view list at the active tile to toggle noncontiguous views with list controls |
| `F` | Focus the active illustration in Step 3D without changing selection |

### Captured controls

These bindings take precedence only in the named mode. The hierarchy picker opens on unused release, so radius selection works during a hold or from the open picker without a timing threshold. A focused list, picker or palette consumes its own navigation. Tab and reverse Tab move between controls inside a captured picker. The Add Tab picker includes placement choices for the current group and each split direction. Provide the same focus traversal and activation for Inspector property fields and page template pickers. Commands that affect document content still dispatch through the normal command system.

| Mode | Keys | Action |
| --- | --- | --- |
| Hierarchy picker or held hierarchy key | `R` | Enter radius selection and consume the pending hierarchy release |
| Lists and pickers | `W` | Previous item |
| Lists and pickers | `S` | Next item |
| Lists and pickers | `A` | Collapse or go back |
| Lists and pickers | `D` | Expand or drill in |
| Lists and pickers | `X` | Toggle a row in a multi-select list |
| Lists and pickers | `Space` | Activate focused item or confirm selection |
| Lists and pickers | `Ctrl+F` | Focus optional text filter |
| Text field | `Tab` | Finish entry and return to controls or filtered results |
| Camera adjustment | `A` | Orbit left |
| Camera adjustment | `D` | Orbit right |
| Camera adjustment | `W` | Orbit up |
| Camera adjustment | `S` | Orbit down |
| Camera adjustment | `Shift+A` | Pan left |
| Camera adjustment | `Shift+D` | Pan right |
| Camera adjustment | `Shift+W` | Pan up |
| Camera adjustment | `Shift+S` | Pan down |
| Camera adjustment | `Q` | Roll left |
| Camera adjustment | `E` | Roll right |
| Camera adjustment | `R` | Zoom in |
| Camera adjustment | `F` | Zoom out |
| Step transform | `X` | Lock X axis |
| Step transform | `V` | Lock Y axis |
| Step transform | `Z` | Lock Z axis |
| Step transform | `Shift+X` | Move in YZ plane |
| Step transform | `Shift+V` | Move in XZ plane |
| Step transform | `Shift+Z` | Move in XY plane |
| Step Move | `F` | Cycle plate normal, reverse normal, confirmed extraction directions, then free |
| Step transform | `T` | Toggle rotation snapping |
| Step transform | `Tab` | Open exact numeric input for the current constraint |
| Step transform | `A` | Decrease constrained distance or angle |
| Step transform | `D` | Increase constrained distance or angle |
| Placement move | `A` / `D` | Nudge left / right |
| Placement move | `W` / `S` | Nudge up / down |
| Radius picker | `A` | Decrease radius |
| Radius picker | `D` | Increase radius |
| Preview | `Space` | Commit camera, transform, radius, placement, pagination or peel preview |
| Preview | `Esc` | Restore the complete pre-gesture state |

Press the same axis again for the local frame. Always label the physical key and actual axis together in the transform strip. The normal cycle also offers a candidate picker when several joints qualify. A primary click confirms a pointer transform and a secondary click cancels. During pointer transforms, navigation is temporary and restored when the transform ends. A camera drag commits on button release.

**Exact entry.** The numeric editor opens a labeled two-row keypad. It is active only in this editor. Use the same editor for numeric Inspector fields, with a value preview before applying. This keeps long distances, negative values and fractional angles available to the left hand.

| Keys | Value or action |
| --- | --- |
| `1` | 1 |
| `2` | 2 |
| `3` | 3 |
| `4` | 4 |
| `5` | 5 |
| `Q` | 6 |
| `W` | 7 |
| `E` | 8 |
| `R` | 9 |
| `T` | 0 |
| `A` | Toggle sign |
| `S` | Decimal point |
| `D` | Erase last character |
| `F` | Toggle millimeters and inches for lengths |
| `Space` | Validate and apply the value to the preview |
| `Esc` | Discard entry and return to the unchanged preview |

A second confirmation commits the preview. Free-form text, such as a caption, uses the active language layout. While typing, printable keys enter text. No text entry is required to find a command. List browsing opens first. In a captured picker, finish or cancel the picker before opening another command. Native operating-system dialogs keep their system controls.

**Routing.** Focus controls keyboard commands. Pointer gestures belong to the pane under the pointer at press time. Capture a gesture until completion. Resolve the deepest active editor or modal first, then a pending sequence, focused controls, studio commands and finally allowed shared actions. Never fall through to Arrange handlers in Instructions. Suppress repeated activation, clear pending input on focus loss and swallow the triggering character when entering a field. Only deliberate navigation or continuous adjustment repeats. Keys held on switching studios must be released before reuse.

## 5. Illustration style and overlays

Default to a white publication background and a shadowless technical look. A dark inspection background is temporary. Provide document styles, per-view overrides and per-element overrides in that order of increasing priority. Bulk changes operate at the displayed scope. Reset removes only the specified override.

- **Plywood.** Warm birch faces (#EADBC8), subtle deterministic local grain, soft shading and charcoal ink (#1E1712). Evaluate thickness before explosion in a verified plate frame. For side faces with absolute normal alignment below 0.85, use the normalized distance from the lower skin. Draw light veneers over 0–28% and 72–100%, a darker core, fine seams and subtle cut-edge char. Carry the pattern around slots, joints and curved cutouts. Skip invalid thickness. Preserve score lines, engraving pockets, text and orientation marks.
- **Hardware.** Default non-plate bodies to neutral matte. Offer birch, walnut, matte white, charcoal, acrylic and metal overrides. Allow hardware to be marked as supplied separately. A missing sheet alone never classifies hardware.
- **Joints.** Derive visible mating pairs between incoming and installed parts, plus intra-step pairs. Use sky-blue fill (#2AA8E0) with a red outline (#E53935) on receiving openings and mating walls. Offer blue, yellow, green and orange groups with matching arrows. Paint or mute a face, loop or pair manually. Preserve feature anchors through reconciliation or request review.
- **Arrows.** Cluster nearby compatible insertions with direction dot product above 0.95, matching group and compatible paths. Use a translucent wide gradient from the exploded tail toward the receiving joint. Support double-headed, curved and dashed guides, waypoint paths, splitting, merging, endpoint dragging and hiding. Suppress zero-length arrows. Avoid covering essential geometry.
- **Part IDs.** Resolve live Arrange IDs from allocated copies. Deduplicate identical labels within a view, with optional individual labels or quantity suffix. Prefer short leaders to clear silhouettes. Place around the frame avoiding text, arrows and cell edges. Preserve manual offsets in normalized frame space. Flag unresolved collisions or clipping instead of hiding labels.
- **Symbols.** Compare consecutive published views in the same assembly frame, including the next neighbor after an edit. Above 35° horizontal or vertical change, suggest a red rotation symbol on the incoming view. Use the shortest relative orientation, ignore pure roll and resolve near-pole ambiguity manually. Allow suppression, manual insertion, first-use captions and component-level Fragile or Bend Carefully tags. Include Attention with pointers and a green completion checkmark.
- **Batch controls.** Apply material, explode distance, joint group, arrow style, callout placement policy, visibility and automatic overlay settings across selected targets. Make shared definition and theme edits explicitly global. A per-view override survives a theme update.

## 6. Canvas, pages and sheet allocation

Canvas is a continuous, unbounded workspace. Pan with the middle mouse button and zoom about the pointer with the wheel. Drag any object freely in either axis, including through negative coordinates. Box-select views and drag the selection as a group. Cancel a drag with Escape. Each completed drag is one undo operation. Navigation leaves publication cameras untouched.

### Layout

- Pages are optional movable print regions. Default to white 400 × 200 mm landscape with a dark page number. Page numbering and step order are independent of physical placement. Moving a page carries its attached objects with it.
- Drop an illustration or artwork with its center inside a page to attach it. The most recently added matching page wins. Drop outside to detach in place. Keep free objects visible and saved. Export only the objects assigned to the requested pages and clip at the paper edge.
- Overlap and arbitrary placement are allowed. Never shift neighboring objects, reorder steps or reflow on drag, save, open or export. Staging means all unattached objects wherever the author left them.
- Pagination and templates are explicit layout tools. Auto-paginate places free views in forward order on new pages. Keep existing placements and artwork intact. The initial 2×2 layout reads across then down. Every resulting object remains freely draggable.
- Editorial templates include a legend based on used symbols, paint or inventory sheet overviews and a completed assembly hero with green frame and checkmark. Support blue tip boxes, pointer arrows, numbered wire-routing splines with hidden segments, dimensions and linked circular magnified insets. Anchor page artwork in physical page units and view details to stable illustration IDs.

### Shared sheet strip

Build **one upper-left strip per page**. Fill down the first column, then down the next column to its right. This is independent of the reading order of step cells.

1. Count each physical part on its first introduction in the full sequence. Expand repeat member mappings once. Charge the primary illustration's page. Installed/detail views, ghosting, visibility edits and parent installation of completed units add no copies. A staged primary retains its reservation and shows a placement warning.
2. Bind occurrences to physical Arrange flat items, retaining compatible explicit choices first. Within a compatible part group, allocate unused eligible copies in stable sheet rank and flat-item ID order, breaking demand ties by forward order and occurrence ID. A component token alone cannot choose a sheet. Exclude detached or invalid items. Flag ambiguous groups, off-sheet parts and shortages with a jump to Arrange. Never substitute silently.
3. Union allocated copies by actual host sheet. Resolve current sheet badge and computed part ID from Arrange. Highlight exactly those copies in sky blue with unused outlines in light gray (#D0D4D8). Keep the charcoal letter badge at lower right. Recompute affected strips and labels after moves, repacking, reordering, repeats and CAD updates.
4. Crop to the highlighted band with padding, retaining border cues and badge. Allow full-sheet and per-sheet or page crop overrides. Reserve another column when necessary. If the strip cannot fit at the minimum readable size, propose reflow or page split. Block clipping and overlap.
5. Resolve the whole booklet before exporting a subset. Page 14 using three pins must show the same three when exported alone. Page 18 using four of eight identical pieces must leave the other four available.

## 7. CAD updates and project recovery

Reconcile against the published model and version history without altering Arrange selections or bindings. Bind occurrences to their actual display bodies including bodies on non-leaf nodes. Use verified durable identity when available. Otherwise compare full scoped paths, definition identity and compatible pose/shape evidence. Never accept hash equality as proof.

Use one-to-one geometric matching only for unambiguous candidates with sufficient confidence. Expose ambiguous ties, moved copies, missing parts and modified anchors in the review panel. Offer preview, relink, prune, accept and undo. Added parts enter Unassigned. Keep missing placeholders and all authored overrides until explicitly resolved. Invalidate stale detection, caches and downstream allocations. Branch replace, reject, undo, redo and version restore must all follow these rules.

Save layout, draft, IDs, sequence, bindings, illustration cameras including roll, paths, overrides, repeat maps, pages, artwork, styles and review state in the project. Exclude GPU caches, temporary isolation, in-progress gestures and transient selection. Legacy projects open with default Instructions layout and no invented steps. A corrupt or unsupported section must never silently erase authored content.

## 8. Export and responsiveness

- Export all pages, an inclusive range or arbitrary selected pages in document order. Preserve original numbering, allocations, legend decisions and transitions. Generate headless page PNGs through the same composition logic.
- Preflight lists affected pages and jump targets. Block unresolved required bindings, double consumption, missing allocations for required cut parts, invalid order, overflow and missing render inputs. Warn on unfinished drafts, unassigned parts, unplaced illustrations, manual anchor issues and potentially obscured joints. Allow explicitly acknowledged warnings in headless replay.
- Generate a hybrid PDF 1.4 with 300 DPI default and 150/600 options. Use 4× MSAA step rasters plus vector sheet contours, highlights, arrows, text outlines, symbols, dividers and annotations. Document curve approximation tolerance. Use physical page dimensions. Do not route manufacturing SVG/DXF through illustration geometry.
- Export a frozen revision asynchronously. Show progress and cancellation. Never leave a partially replaced file. Changes during export affect the next export. Maintain an idle sleeping UI whenever work is complete.
- Target sub-4 ms active UI frames and zero idle CPU. Prioritize direct manipulation, then visible selected views, then other thumbnails. Show freshness while work is pending. Measure cold start, interaction latency, memory, cache pressure and export responsiveness on recorded hardware. Record measured results separately from targets.

The [implementation plan](InstructionsStudioPlan.md) defines delivery order, verification scripts and regression cases.
