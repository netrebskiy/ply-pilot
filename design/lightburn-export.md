# LightBurn export

In Arrange, open Export, choose a configuration and assign colors. Each numbered layer has one expandable settings row shared by all its roles. Click a value and press Enter to commit or Escape to cancel. Editing the built-in configuration creates a copy. T1 and T2 are non-output guides.

Set speed and power for your machine and material. Speed 0 leaves speed unspecified in the project. Both powers start at 0. Open contours require Line mode or a guide. Move open artwork to a separate role if it shares a Fill layer.

**Export LightBurn…** writes the complete layout in millimeters. **Send to LightBurn** saves a new file under `%LOCALAPPDATA%\PlyPilot\LightBurn` and requests a normal open in the running instance. Resolve any unsaved-work prompt in LightBurn. If delivery is unconfirmed, check that window before opening the saved file manually. Review layers, sheet placement and Preview before using the project. **Export All Sheets…** still writes SVG.

## Headless scripts

```text
export_config new Workshop
export_config map labels 01
export_config layer 02 fill 1
export_config layer 02 LPI 254
export_config layer 00 tabsEnabled 1
export_config layer 00 tabsUseSpacing 0
export_config layer 00 tabCount 3
export_lightburn layout.lbrn2
export_all_sheets layout.svg
```

Use `export_config load` before selecting a saved preset. Script edits stay local to that run. Use `send_to_lightburn` for a separate saved copy and open request.

`export_config layer NN field value` accepts layers 00 through 29. Flags take 0 or 1. Lengths are millimeters, speed is mm/s, angle is degrees and powers are percentages.

| Applies to | Fields |
| --- | --- |
| All | `fill` (0 Line, 1 Fill), `speed`, `minPower`, `maxPower`, `numPasses` |
| Line | `kerf`, `tabsEnabled` |
| Automatic tabs | `tabSize`, `tabsUseSpacing`, `tabCutPower`, `skipInnerTabs` |
| Even spacing (1) | `tabSpacing`, `limitMaxTabs`, `tabCountMax` |
| Tabs per shape (0) | `tabCount` |
| Fill | `bidir`, `crossHatch`, `interval` or `LPI`, `angle` |
