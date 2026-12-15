# Ply-Pilot Vector Space v2 Headless Verification Script
# Exercises: Default 4-pane layout (Outliner | Design Space | Vector Space | Inspector),
# initial 12x12" Sheet A + Label A, Send Flat, Sheet duplication (B), Part duplication (AB1/AB2),
# single-line stroke Part Label, Inspector selection, multi-color SVG/DXF export, and 4-pane PNG render.

# 1. Load 3-part cabinet assembly and Send Flat parts 0 and 2 onto Sheet A
load_sample cabinet_v1
select_part 0
select_part 2 add
send_flat
# New parts arrive outside sheets. Move them onto A explicitly.
select_flat 3
translate_flats -310.8 12
select_flat 4
translate_flats -320.8 12

# Duplicate A with both parts and label. Verify history before export.
select_flat 1
duplicate_flats
undo
redo

# 4. Attach a single-line stroke label to Part 0 ("AB1") and select Part 0 for Inspector preview
add_label 3 10.0
select_flat 3

# 4b. Verify Outliner section collapse toggles (leaves both expanded for PNG render)
toggle_outliner_section design
toggle_outliner_section design
toggle_outliner_section vector
toggle_outliner_section vector

# 5. Export single-file multi-color SVG + DXF and render 4-pane workspace PNG
export_sheet_svg vector_space_v2.svg
export_sheet_dxf vector_space_v2.dxf
copy_sheet_svg vector_space_v2.svg
export_selection_svg vector_selection.svg
export_selection_dxf vector_selection.dxf
copy_selection_svg vector_selection.svg
camera 38 30 540
vector_view 0 0 -5
render_png vector_space_4pane.png 1440 820
