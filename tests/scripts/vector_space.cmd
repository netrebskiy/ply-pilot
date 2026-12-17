# Ply-Pilot Arrange v2 Headless Verification Script
# Exercises: Default 4-pane layout (Outliner | 3D | Arrange | Inspector),
# initial 12x12" Sheet A + Label A, Send Flat, Sheet duplication (B), Part duplication (AB1/AB2),
# single-line stroke Part Label, Inspector selection, multi-color SVG/DXF export, and 4-pane PNG render.

# 1. Load 3-part cabinet assembly and Send Flat parts 0 and 2 onto Sheet A
load_sample cabinet_v1
select_part 0
select_part 2 add
send_flat
# New parts arrive outside sheets. Move them onto A explicitly.
select_flat 3
export_sheet_svg slot.svg
export_sheet_dxf slot.dxf
select_flat 3
snap_move 0 0 10 20
snap_rotate 0 0 0 1 1 0
undo
undo
select_flat 3
translate_flats -310.8 12
select_flat 4
translate_flats -320.8 12

# Outside left edge and inside material.
clear_selection
draw auto components
draw expect_selected 2
draw auto sheets
draw expect_selected 0
draw auto everything
draw expect_selected 4
draw auto text
draw expect_selected 1
clear_selection
select_flat 3
draw auto everything
draw auto components
draw expect_selected 1
clear_selection
draw auto sheets
draw expect_selected 1
clear_selection
expect_pick_mm 11 40 3
expect_pick_mm 40 40 3

# Crossing inside hole, inside material, over hole edge, and over rounded corner.
box_select_mm 84 59 80 55 0
box_select_mm 44 44 40 40 0
box_select_mm 98 59 94 55 1
box_select_mm 152 102 150 100 0
# Window must contain the entire profile. Crossing also includes enclosed profiles.
box_select_mm 10 10 151 104 0
box_select_mm 10 10 154 104 1
box_select_mm 154 104 10 10 1

# Three copies at offsets 0, 148, 598. Equal gaps move the middle
# copy to 299. Grouping the close pair restores its original offset.
select_flat 3
duplicate_flats
translate_flats 148 0
duplicate_flats
translate_flats 450 0
select_flat 3
select_flat 5 add
select_flat 6 add
preview_spacing 1 x
spacing_equal
expect_pick_mm 339 40 5
spacing_group
expect_pick_mm 188 40 5
spacing_group
expect_pick_mm 339 40 5
cancel_spacing
expect_pick_mm 188 40 5
undo
undo
undo
undo

# Duplicate A with both parts and label. Verify history before export.
select_flat 1
duplicate_flats
undo
redo

# Inspect collapsed and expanded sheets, then preview X spacing and cancel.
select_flat 1
select_flat 5 add
edit_selected width $ + 2
undo
edit_selected width $ + 1"
render_png sheet_inspector.png 1440 820
undo
toggle_vector_branch 1
render_png sheet_collapsed.png 1440 820
toggle_vector_branch 1
select_flat 3
select_flat 4 add
render_png linked_parts.png 1440 820
select_flat 4 add
render_png linked_part.png 1440 820
select_flat 4 add
edit_selected x $ + 1in
edit_selected rotation $ + sqrt(pow(3,2)+16)
render_png bulk_inspector.png 1440 820
undo
undo
select_flat 3
select_flat 4 add
preview_spacing 1.3 x
render_png spacing_preview.png 1440 820
cancel_spacing

# 4. Attach a single-line stroke label to Part 0 ("AB1") and select Part 0 for Inspector preview
add_label 3 10.0
select_flat 3

# 4b. Verify Outliner section collapse toggles (leaves both expanded for PNG render)
toggle_outliner_section 3d
toggle_outliner_section design
toggle_outliner_section arrange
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
vector_view 100 -50 18
eagle arrange
select_flat 3
render_png eagle_arrange.png 1440 820
eagle cancel
eagle arrange
eagle_release 850 320
eagle design
eagle cancel
eagle design
eagle_release 420 340
