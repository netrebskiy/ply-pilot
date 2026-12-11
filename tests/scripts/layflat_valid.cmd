# Ply-Pilot Golden Lay-Flat Verification Script (layflat_valid.brp0)
# Exercises: loading real Fusion 360 v2 assembly (92 components, 79 unique leaf parts,
# 154 nodes, 586 bodies including sheet-metal flat-only companion & 444 score surfaces),
# selecting all parts, sending all 79 unique parts flat without warnings, and exporting
# PNG, SVG, and DXF.

load_brp0 tests/golden/layflat_valid.brp0
select_all_parts
send_flat
render_png layflat_valid.png 1600 900
export_sheet_svg layflat_valid.svg
export_sheet_dxf layflat_valid.dxf
