# Implement native LightBurn export and Send to LightBurn in Ply Pilot

Work in `C:\Users\nsky\projects\ply-pilot`. The design is approved. Implement it end to end, exercise the workflow, and report what you verified. Read `AGENTS.md` and use your judgment on implementation details. Keep the design small and consistent with the native Odin app.

The goal is to choose a reusable export configuration, then save or open one editable `.lbrn2` containing all arranged sheets, geometry and layer settings. Keep the existing SVG export available.

## Export panel

Keep the configuration picker and role-to-color mapping. Below them, add **Layer Settings** with one expandable row per distinct mapped production layer. Show the swatch, layer number, roles and current mode, for example **01 · Scores, Labels · Line**. Expand one row at a time using existing property controls. T1 and T2 remain non-output guides.

| Applies to | Controls |
| --- | --- |
| Both modes | Line / Fill, speed (mm/s), min and max power (%), number of passes |
| Line | Signed kerf offset (mm), auto-generate tabs |
| Automatic tabs | Tab size (mm), Even Spacing or Tabs Per Shape, tab cut power (%), Skip Inner Shapes |
| Even Spacing | Spacing (mm), optional maximum tabs per path |
| Tabs Per Shape | Tab count |
| Fill | Bi-directional fill, cross-hatch, line interval (mm), lines per inch, scan angle (degrees) |

Show only applicable controls. Make interval and LPI editable views of one value, with `LPI = 25.4 / interval_mm`. The reference screenshot shows bi-directional on, cross-hatch off, 0.1000 mm / 254.00 LPI, 0° and one pass. Default engraving to Fill and other production roles to Line. Leave machine-specific speed and power to the user.

Store settings by numbered layer within each preset. A fixed array of 30 records is enough. Preserve inactive values across mode changes, remapping, copying and reloading. Keep existing presets readable and retain the built-in preset's copy-on-edit behavior. Support the same edits and exports headlessly.

## Native project

Start by checking a small reference project saved from LightBurn Pro 2.0.05, especially how it serializes automatic tab modes, kerf and fill fields. Use it to verify the writer. The user should be able to export without supplying a template.

- Start in `src/export_panel.odin`, `Cmd_Export_Sheets` in `src/main.odin` and `src/commands.odin`, and `export_all_sheets` in `src/headless.odin`.
- Extend the existing snapshot and worker path in `src/project.odin`. Share sheet validation, role assignment and geometry traversal with `src/sheet_export.odin`, `src/vector.odin` and `src/drawing.odin`. The `svg` flag in `src/paths.odin` also enables filled-region clipping. Preserve that behavior for LightBurn.
- Write native XML directly from the geometry, with one layer definition per used index and shapes referencing it by `CutIndex`. Preserve millimeter scale, relative sheet positions, rotations, linked copies, outlined labels, slots, holes and clipped engraving islands. Keep open paths as strokes. Surface incompatible Fill mappings clearly.
- Let LightBurn apply kerf, tabs and fill from editable layer settings. Keep the original contours intact. Verify orientation and curve fidelity with an asymmetric example.

## Save and send

Add **Export LightBurn…** and **Send to LightBurn** to the Export panel and command palette. Both use the same writer. Send saves to a unique local path, then asks the running instance to open it after the atomic write succeeds.

Use the [LightBurn UDP interface](https://docs.lightburnsoftware.com/2.0/Guides/AutomationWithUDP/) on the worker. Listen on loopback port 19841, send `PING` then `LOADFILE:<absolute path>` to port 19840, and handle replies and timeouts. Keep the saved file available and show its path if delivery fails. Preserve LightBurn's unsaved-work prompt. The action ends when the project opens for review.

## Verify

Extend `src/tests_part_ids.odin` or add focused tests for preset compatibility, shared layers, both tab modes, fill settings, geometry and failed exports. A sheet-boundary error must preserve the previous file and send nothing. Test UDP replies with a local stub. Check the exported file in a clean LightBurn session when available, including the layer editor and Preview. The previous session had unsaved work.

Run `build.bat` from the repo root, inspect the outputs, and report the results. Distinguish automated checks from what you confirmed in LightBurn.

See `design/lightburn-project-handoff.md` for earlier research, plus LightBurn's [automatic tabs](https://docs.lightburnsoftware.com/2.0/Reference/AddTabs/) and [Fill Mode](https://docs.lightburnsoftware.com/2.0/Reference/CutSettingsEditor/FillMode/) references. This brief supersedes the earlier suggestion to defer the layer editor.
