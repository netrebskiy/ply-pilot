# Ply-Pilot UI Guidelines Compliance Verification Script
# Exercises: Default 2-pane split (Design Space | Vector Space), multi-part selection,
# Send Flat -> Vector Space, Panel Tree split/zoom/close invariants,
# Git-diff update (cabinet_v1 -> cabinet_v2: +1 ~1 -1), 2-pane visual diff PNG,
# arranged Vector Space SVG/DXF export, and diff sync/accept.

# 1. Load unarranged 3-part cabinet assembly (v1)
load_sample cabinet_v1

# 2. Multi-select parts #0 (SidePanel_L) and #2 (BackBrace) and Send Flat -> Vector Space
# (Arranged parts are hidden in Design Space; TopShelf remains visible in Design Space)
select_part 0
select_part 2 add
send_flat

# 3. Verify Panel Tree split, zoom, unzoom, and collapse invariants
split_panel down diff_inspector
toggle_zoom
toggle_zoom
close_panel

# 4. Reload updated revision (cabinet_v2: SidePanel_L modified, TopShelf unchanged, BackBrace removed, MiddleDivider added)
load_sample cabinet_v2
set_diff_mode overlay
next_diff

# 5. Render full 2-pane UI + 3D/2D git-diff overlay offscreen PNG for visual inspection
camera 38 30 340
render_png diff_two_pane.png 1280 720

# 6. Sync updated flats to Vector Space and export arranged 2D SVG + DXF sheet
sync_flats
export_sheet_svg vector_sheet.svg
export_sheet_dxf vector_sheet.dxf

# 7. Accept diff baseline
accept_diff
