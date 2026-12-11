# Design View Modes + Guided Diff Conflict Resolution Verification Script
# Exercises: Unlaid / Hybrid / All view modes, simultaneous 3D + 2D conflict review,
# Diff Review Strip UI, guided conflict resolution (re-link, accept), and SVG/DXF export.

# 1. Load cabinet_v1 and lay SidePanel_L (0) and BackBrace (2) flat -> TopShelf (1) stays unlaid
load_sample cabinet_v1
select_part 0
select_part 2 add
send_flat

# 2. Verify visibility commands (show_all -> isolate_laid -> render PNG -> isolate_unlaid)
show_all
isolate_laid
camera 38 30 340
render_png view_hybrid.png 1280 720
isolate_unlaid
collapse_all_nodes

# 3. Reload cabinet_v2 -> triggers Missing_Part (0: BackBrace), Geometry_Changed (1: SidePanel_L), Added_Part (2: MiddleDivider)
load_sample cabinet_v2
select_diff 1
camera 38 30 340
render_png diff_conflict_review.png 1280 720

# 4. Guided resolution:
#    - Re-link Missing_Part #0 (BackBrace) -> body #2 (MiddleDivider), which auto-resolves Added_Part #2 and stages shape diff on #0
resolve_relink 0 2
resolve_accept 0
#    - Accept Geometry_Changed #1 (SidePanel_L)
resolve_accept 1

# 5. Export resolved Vector Space and accept clean diff baseline
export_sheet_svg diff_resolved.svg
export_sheet_dxf diff_resolved.dxf
accept_diff
