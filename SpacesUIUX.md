# Ply Pilot workspace plan

## Implemented · workspace names and Overlay palette

Design Space is now **3D** and Vector Space is **Arrange**. The four-pane default layout and existing shortcuts remain available. Scripts accept `3d` and `arrange` alongside legacy names. Drawing and manufacturing operations begin in stage 3.

## Workspace responsibilities

| Pane | User goal | What changes here |
| --- | --- | --- |
| 3D | Understand the source assembly, inspect orientation and choose a planar face | Select parts and send them flat or directly to Overlay |
| Arrange | Prepare sheets for production | Move, rotate, space and pattern instances, create sheets, assign layers and configure tabs |
| Overlay | Draw once on a part and see the result on every copy | Edit cut, score and engraving vectors on a shared face, including living hinge patterns |

Overlay is a dockable view. Its first tab shares a panel with Arrange. Use **Revision overlay** for the existing comparison mode wherever the two actions could be confused.

## Using the stage 2 palette

- Select parts, press Space and choose **Send to Overlay from 3D** or **Send to Overlay from Arrange**. The first send opens an Overlay tab beside Arrange in the same panel. Drag its tab to dock it separately.
- Use **Send to Overlay: Pick 3D Face** to choose another side explicitly. Otherwise reuse the lay-flat face. If the face is ambiguous, pick it in 3D or press Esc to cancel the whole send.
- Coplanar 3D faces sent together retain their relative placement. Other groups and Arrange parts use the first free horizontal gap with 18 mm clearance. Duplicate copies share one entry. Sending it again selects it without moving it.
- Select an outline to see its source and copy count. **Remove** affects only that entry. Undo, redo, project saves and versions include the palette.
- Amber outlines need review. Select one, choose **Relink**, then pick a planar face in 3D. The old outline stays available until the pick succeeds.

## Target workflow including later stages

1. Select parts in 3D or Arrange and choose **Send to Overlay**. Resolve the chosen planar face for each part. Prompt for a face when ambiguous. Leave sheet placement and 3D visibility unchanged.
2. Show one editable entry per **component definition and chosen face**. Re-sending a copy focuses the existing entry. Different faces remain separate. Display the number of affected copies before edits.
3. For coplanar faces sent together from 3D, preserve assembly positions and rotations in a common plane. A line drawn across a seam should meet at the seam when assembled. Parallel faces at different depths are spaced separately.
4. Draw a path and assign **Cut**, **Score** or **Engrave** in the Inspector. Preview the portions inside each part. Keep the original path editable, including spans across gaps and holes.
5. In Arrange, apply each instance transform to the clipped result. Moving or rotating one copy must leave the shared artwork and other copies unchanged. Use the same clipped geometry for preview and SVG/DXF export.

## Delivery and acceptance

| Stage | Scope | Evidence required |
| --- | --- | --- |
| 1 · Names | 3D and Arrange throughout the workspace | Replay old and new names, inspect the four-pane render and verify exports |
| 2 · Palette | Dockable Overlay, send from both panes, face identity and placement | Send two copies twice, confirm one entry, then send another face and confirm two. Undo, redo and reopen the project |
| 3 · First usable drawing | Two-point line, operation assignment, clipping, linked preview and export | Cross two adjacent parts and a hole. Verify seam endpoints, empty hole, rotated copies and matching SVG/DXF coordinates and layers |
| 4 · Editing | Move, rotate, pattern and align artwork. Add midpoint lines, circles, center and three-point arcs, two-point, three-point and center rectangles | Verify snapping, cancel, undo and exact curve export for each tool |
| 5 · Advanced paths | Pen, B-spline, offsets, shape combinations and living hinge patterns | Test open and closed paths, tangencies, small features and unsupported export cases |

For each stage implement commands and deterministic headless coverage before widgets. Check invariants after each command and run the full build. Include save/load, undo and revision changes in every stage that adds persistent data.

## Design feedback

- **Prove the seam case first.** A single line across two parts tests placement, sharing, clipping and export before committing to the full drawing toolset.
- **Separate the source path from its output.** Store artwork in f64 millimeters with a right-handed plane frame. Derive face-local fragments against the outer boundary and holes. Reuse them across copies. Never bake sheet coordinates into artwork.
- **Protect shared edits.** A repeated component can occupy multiple assembly positions but has only one editable entry per face. An arbitrary occurrence can misalign a seam. Repeated selections use one entry in the next available space.
- **Keep the UI responsive.** Reuse flat arrays, projection helpers and worker lanes. Recompute affected geometry off the UI thread and publish immutable results. Moving a sheet instance should only change its transform.
- **Handle revisions explicitly.** BRP0 supplies component tokens but lacks persistent face IDs. A face ordinal identifies a side within a definition. Revisions also require matching geometry and face frames. Flag unresolved faces for relinking and prevent silent export of stale artwork.

## Follow-up questions before drawing and export

1. Should a stroke exactly on an outer edge or hole boundary be suppressed to avoid a duplicate cut, or retained for score and engraving?
2. Should new paths default to Score, or require an explicit operation before export? Which layer names and colors should downstream tools receive?
3. When a face changes after reimport, should artwork stay fixed in face coordinates or follow a user-selected datum?
