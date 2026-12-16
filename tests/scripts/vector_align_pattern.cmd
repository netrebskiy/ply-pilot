# Ply-Pilot Vector Space Align & Pattern Headless Verification Script
# Exercises: pattern_flats (1D linear & 2D rectangular), align_flats (left/right/top/bottom/center_h/center_v),
# Undo/Redo, SVG/DXF export, and 4-pane PNG render.

load_sample cabinet_v1
select_part 0
select_part 2 add
send_flat

# 1. Select Part 0 (id=3) and create a 2x2 rectangular pattern (2 new rows x 2 cols)
select_flat 3
pattern_flats 2 140 0 2 0 110

# 2. Select Part 2 (id=4) and place it offset, then align with one patterned part using center_v and top
select_flat 4
translate_flats 60 35
select_flat 5 add
align_flats center_v
align_flats top

# 3. Verify Undo/Redo on align
undo
redo

# 4. Export SVG, DXF, and render 4-pane PNG
export_sheet_svg align_pattern.svg
export_sheet_dxf align_pattern.dxf
reset_camera
camera 38 30 540
vector_view -320 40 -1
render_png align_pattern.png 1440 820 tests/golden/align_pattern.png

select_flat 4
rotate_flats 180
pattern_flats 3 140 0 2 0 110 flip
undo
redo
