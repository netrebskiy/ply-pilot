# Send an arranged layout to LightBurn

Research only. On Windows, the running LightBurn Pro 2.0.05 instance replied
`OK` to a loopback `PING`. Its current project had unsaved changes. No file
was loaded, no settings were changed and no job was run.

## Recommendation

Add **Export LightBurn Project…** and **Send to LightBurn** as two ways to
use the same headless-capable export command. Write one editable `.lbrn2`
containing the complete Arrange layout, matching **Export All Sheets**.
Sending adds a local open request after a successful atomic write. Keep
the file accessible for manual opening or saving edits. A multi-sheet
layout may extend beyond the bed. Treat this as an editing handoff.

For a quick experiment, send the existing mapped SVG. This can demonstrate
the handoff immediately, but the resulting settings depend on LightBurn's
[layer defaults and import preferences](https://docs.lightburnsoftware.com/2.0/Reference/SettingsPreferences/),
including whether graphics can import onto Tool layers. Use a native
project when layer names, modes, order and material settings must travel
with the drawing.

## What the preset means

[Ply Pilot's preset](../src/export_panel.odin) already stores layer numbers.
Use those directly as shape indices. The following modes and list order
are proposed for the built-in mapping. Custom mappings are still honored.

| Role | Default index | Proposed LightBurn mode |
| --- | --- | --- |
| Closed engraving | 02 | Fill |
| Scores and stroke labels | 01 | Line |
| Artwork cuts | 03 | Line |
| Slots | 04 | Line |
| Decorative holes | 05 | Line |
| Part outlines | 00 | Line |
| Sheet frames | T1 (30) | Tool |

Use one setting per distinct layer. Labels already share 01 with scores.
Keep explicitly engraved and cut labels on their operation layers. A
mixed engraving needs a separate Line destination for open strokes.
Require an explicit compatible mapping if the preset cannot represent
the two modes. Never silently close open paths or drop them. Warn when
a custom mapping sends sheet frames to an output layer.

For custom machine settings, start with a small reference project saved
by the target LightBurn version. Put a placeholder on each desired layer
so it gets saved. Keep the ordered vector layer definitions, including
names, modes, output flags and material parameters. Exclude placeholder
geometry, thumbnails and device selection. Validate the indices against
the preset. A versioned set of approved layer definitions is sufficient
for one setup. A general template importer or settings editor can wait.
For a geometry-only prototype, explicitly disable output and verify that
state on reopen. Avoid guessing machine parameters.

[T1 and T2 are non-output guides](https://docs.lightburnsoftware.com/2.0/Collections/DesignTools/).
The layer list influences execution when the planner uses
[Order by Layer](https://docs.lightburnsoftware.com/2.0/Reference/OptimizationSettings/).
Check the order in Preview before relying on it.

## Native writer

1. Extend [Cmd_Export_Sheets](../src/commands.odin) with a format and
   explicit send option. Keep SVG as the default. Expose both options in
   the [headless command](../src/headless.odin). Replace the SVG/DXF
   boolean in [the export job](../src/project.odin) with a format enum.
2. Reuse the existing snapshot, ID and text outlines, world poses,
   [sheet checks](../src/sheet_export.odin), clipping and linked copies.
   In [path_project_curves](../src/paths.odin), the flag called `svg`
   enables filled-region clipping. Name it for that behavior and enable
   it for both SVG and LightBurn. Share role and contour traversal from
   [part loops](../src/vector.odin) and [artwork](../src/drawing.odin)
   before serialization. Avoid parsing SVG or inferring roles from RGB.
3. Write UTF-8 XML with a `LightBurnProject` root, format version 1,
   ordered `CutSetting` records and `Shape` elements linked by `CutIndex`.
   Use `XForm`, `VertList` and `PrimList` for paths. Start with explicit
   geometry per placement. Omit previews and geometry deduplication.
   Keep coordinates in f64 mm. Test the initial mapping
   `(x - bounds.min.x, bounds.max.y - y)` with an asymmetric drawing
   and verify mirror flags against the target device origin.
4. Preserve lines, cubics and native ellipses. For partial circular arcs,
   use cubic segments with a measured error bound if required by the
   native path representation. Keep SVG/DXF precision unchanged. Preserve
   inner rings with their engraving and test LightBurn's fill grouping.
   Emit on the export worker, with temporary path storage bounded by the
   current contour.

The XML details come from [LightBurn's explanation of path primitives](https://forum.lightburnsoftware.com/t/lbrn-or-lbrn2-xml-file-docuumentation/42317/7),
[Boxes.py's working writer](https://github.com/florianfesti/boxes/blob/master/boxes/drawing.py)
and [KerfView's format notes](https://kerfview.com/lbrn2-file-format/).
I found no published compatibility guarantee for this schema. Validate
against files saved by the installed version before committing to it.

## Handoff

LightBurn's [documented UDP interface](https://docs.lightburnsoftware.com/2.0/Guides/AutomationWithUDP/)
accepts a file path. For a running instance, bind the reply socket to
`127.0.0.1:19841`, send `PING` to `127.0.0.1:19840`, then on `OK` send
`LOADFILE:<absolute path>` without angle brackets. Use Odin's bundled
`core:net` on the worker. Serialize requests because replies have no
request ID. Handle `!` (failed), `?` (invalid), busy reply port and timeout.
After a load timeout report delivery as unconfirmed and show the saved
path. A save dialog may still be open. Avoid automatic retries.

Use normal load to preserve the unsaved-work prompt. Import instead
merges and centers artwork. Avoid forced load, device selection and job
start. No documented window selector exists. When several instances
are open, offer manual opening to avoid choosing the wrong one.
For optional launch-if-closed behavior, the installed Windows helper
`"C:\Program Files\LightBurn\SendUDP.exe" "<absolute path>"` supports
both launch and reuse.

## First verification

- Save a reference with an off-center slot, a circle, an arc, an outlined
  label, an open score and a filled ring. Recreate it with minimal XML,
  open in a clean LightBurn session, inspect dimensions, orientation,
  modes, output flags and order, then save again and compare geometry.
- Extend the [existing two-sheet export test](../src/tests_part_ids.odin)
  with a rotated linked copy, remapped layers, clipped fill and a hole.
  Check that a crossing item preserves the previous file and sends nothing.
- Test the sender against a local stub, including rejection and lost
  replies. Then check the actual instance with a disposable project,
  a path containing spaces and Unicode, and cancellation at the save prompt.
  No connection to a laser is required for these checks.
