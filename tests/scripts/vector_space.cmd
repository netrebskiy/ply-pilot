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

# 2. Duplicate Sheet A (id=1) -> creates blank Sheet B (id=5) + Label B (id=6) cleanly beside Sheet A at x=328.8
select_flat 1
duplicate_flats

# 3. Duplicate Part 0 (id=3) and Part 2 (id=4) onto Sheet B -> both groups become AB1 and AB2
select_flat 3
duplicate_flats
translate_flats 328.8 0

select_flat 4
duplicate_flats
translate_flats 328.8 0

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
camera 38 30 540
vector_view 0 0 -5
render_png vector_space_4pane.png 1440 820
