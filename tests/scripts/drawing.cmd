# Arrange tools. Geometry stays free until bound.
load_sample cabinet_v1
draw qw
draw 3
draw free 10 40
draw free 110 40
draw free 40 10
draw free 40 80
draw free 75 10
draw free 75 80
draw expect 3
draw qt
draw free 60 40
draw expect 4
draw expect_curve 0 10 40 40 40
undo
draw expect 3
redo
draw expect 4
draw qx
draw free 39 40
draw expect_curve 0 10 40 75 40
# Extension connects the right span. Undo to test offset on the original isolated span.
undo
draw clear
draw select 0
draw qs
draw 2
draw free 20 46
draw expect 6
draw qr
draw 2
draw free 95 40
draw expect 8
draw expect_curve 6 180 46 150 46
draw qg
draw 3
draw free 25 110
draw free 80 120
draw free 60 155
draw expect 12
draw qc
draw free 155 65
draw free 180 65
draw cut
draw qa
draw free 110 140
draw free 170 140
draw free 140 110
draw expect_curve 13 110 140 170 140
draw qe
draw free 15 200 20 -30
draw free 85 200 20 30
draw free 155 200
draw engrave
draw expect 16
draw qv
draw 3
draw free 35 170 0 -15
draw 2
draw free 85 200 5 -10
draw tab
draw clear
draw qw
draw point 11 40
draw free 10 40.5
draw expect 17
draw expect_curve 16 10 40 10 40.5
draw tab
undo
draw expect 16
save_project drawing.plyp
draw clear
draw select 0
draw delete
load_project drawing.plyp
draw expect 16
draw expect_curve 14 15 200 90 190
render_png drawing.png 1440 820
export_sheet_svg drawing.svg
export_sheet_dxf drawing.dxf

# Keep the source whole. Clip only the copy and the part-only export.
select_part 0
send_flat
select_flat 19
draw qC
draw free 350 30
draw tab
draw delete
draw expect 16
draw qw
draw free 310 45
draw free 475 45
draw tab
draw score
draw expect 17
draw expect_projection 16 0
export_sheet_svg free.svg
draw clear
select_flat 19
export_selection_svg source_part_only.svg
duplicate_flats
translate_flats 0 110
draw expect_projection 16 2
export_sheet_svg bound.svg
export_sheet_dxf bound.dxf
draw clear
draw select 16
export_selection_svg bound_only.svg
draw expect 17
draw clear
select_flat 27
rotate_flats 90
draw expect_projection 16 2
export_selection_svg projected_rotated.svg
undo
render_png drawing_parts.png 1440 820

draw clear
draw qg
draw free 10 10
draw free 50 50
draw qs
draw free 25 5
draw expect_curve 21 5 5 55 5
draw expect_curve 24 5 55 5 5

# Midpoint, edge and intentional coincident strokes outside the sheet.
draw qw
draw 3
draw free -200 -100
draw free -100 -100
draw point -149 -99
draw point -125 -99
draw expect_curve 26 -150 -100 -125 -100
draw free -200 -100
draw free -100 -100
draw expect_curve 27 -200 -100 -100 -100
draw tab
draw clear
draw select 25
export_selection_svg coincident.svg
export_selection_dxf coincident.dxf

# Chained lines are ordinary Arrange objects with shared edit points.
draw qw
draw free -300 20
draw free -260 20
draw free -260 60
draw tab
draw expect 30
box_select_mm -310 10 -250 70 2
translate_flats 10 10
draw expect_curve 28 -290 30 -250 30
draw connected 29
translate_flats 10 0
draw expect_curve 28 -280 30 -240 30
draw tab
draw free -240 30 5 5
draw expect_curve 28 -280 30 -235 35
draw expect_curve 29 -235 35 -240 70
box_select_mm -300 15 -220 80 2
translate_flats 5 5
draw expect_curve 29 -230 40 -235 75
draw scale 2
draw expect_curve 28 -297.5 15 -207.5 25
draw tab
render_png editing.png 1440 820

# A single selection transforms the entire path. Axis locks leave the other coordinate alone.
draw clear
draw select 29
draw scale 2 x
draw expect_curve 28 -342.5 15 -162.5 25
undo
draw expect_curve 28 -297.5 15 -207.5 25
draw tab
box_select_mm -310 0 -190 120 2
draw scale 2 y
draw expect_curve 28 -297.5 -25 -207.5 -5
draw tab
undo
draw clear
draw import tests/golden/artwork.svg
draw expect 38
draw expect_curve 30 10 5 30 5
draw expect_curve 37 60 30 70 30
draw import tests/golden/artwork.dxf
draw expect 43
draw expect_curve 38 120 0 150 0
undo
draw expect 38
redo
draw expect 43
frame_arrange
render_png imported.png 1440 820

# Two intersecting closed paths, operand order follows the Outliner.
draw clear
draw qg
draw free 500 10
draw free 550 50
draw free 525 30
draw free 575 70
draw tab
draw select 43
draw combine intersect
draw expect 47
export_selection_svg intersection.svg
undo
draw expect 51
draw clear
draw select 43
draw select 47
draw combine union
draw expect 51
save_project combined.plyp
load_project combined.plyp
draw expect 51
export_selection_svg union.svg
duplicate_flats
translate_flats 125 0
draw clear
draw select 43
edit_selected x 600
export_selection_svg moved_union.svg
draw expect_curve 43 600 10 650 10
draw expect_curve 51 625 10 675 10
# Re-read the files produced by this run. Coincident strokes must remain separate.
draw import build/out/union.svg
draw expect 67
draw import build/out/coincident.dxf
draw expect 69
draw expect_curve 68 0 0 100 0

# A derived copy is read-only. Frame its source and snap to the copy after reload.
draw clear
box_select_mm 320 150 380 160 0
draw frame_source 16
draw qw
draw point 350.9 155.1
draw free 350.8 170
draw tab
draw expect_curve 69 350.8 155 350.8 170
undo
draw expect 69
draw clear
draw qg
draw free 310 34
draw free 420 56
draw tab
draw engrave
draw clear
draw frame_source 16
draw clear
render_png clipped_engrave.png 1440 820
draw tab
render_png edit_nodes.png 1440 820
draw tab

# Separate Engrave paths alternate filled, clear, filled without a compound operation.
draw clear
draw qc
draw free -500 -500
draw free -420 -500
draw free -500 -500
draw free -455 -500
draw free -500 -500
draw free -485 -500
draw tab
draw expect 76
draw frame_source 73
render_png engrave_parity.png 1440 820

# Q enters Edit. Esc ends construction but only Tab leaves Edit.
draw qw
draw expect_edit
draw free -800 0
draw free -760 20
draw free -720 20
draw free -680 0
draw esc
draw esc
draw expect_edit
draw free -760 20
draw x
draw expect 78
draw expect_curve 76 -800 0 -720 20
undo
draw expect_edit
draw expect 79
redo
draw expect 78
draw tab
draw expect_normal
draw clear
draw select 76
draw x
draw expect 76
# Clicking a hole boundary copies only the circle.
draw qC
draw free 378.8 45
draw expect 77
draw expect_edit
draw tab
draw x
draw expect 76
draw qg
draw free -900 0
draw free -850 50
draw esc
draw free -850 0
draw x
draw expect 79
draw expect_curve 76 -900 0 -850 50
draw tab
draw expect_normal
draw frame_source 76
draw tab
render_png repaired_nodes.png 1440 820
draw qb
draw free 35 45
draw expect_normal
draw text Pilot
edit_selected label_height 14
draw style 13
draw expect_style 13
undo
draw expect_style 0
redo
draw expect_style 13
frame_arrange
export_selection_svg styled_text.svg
export_selection_dxf styled_text.dxf
render_png styled_text.png 1440 820
draw text 日本語テスト
frame_arrange
render_png japanese_fallback.png 1440 820
draw font Yu Gothic
draw style 0
frame_arrange
export_selection_svg japanese.svg
export_selection_dxf japanese.dxf
render_png japanese.png 1440 820
save_project japanese.plyp
load_project japanese.plyp
copy_selection_svg japanese.svg
draw font_menu Yu
render_png font_picker.png 1440 820
draw font Yu Gothic
draw text Pilot\n日本語テスト
frame_arrange
render_png multiline.png 1440 820
preview_spacing 1.5
render_png multiline_scale.png 1440 820
cancel_spacing
draw expect_height 14
draw scale 2
draw expect_height 28
undo
draw expect_height 14
redo
draw expect_height 28
export_selection_svg multiline.svg
export_selection_dxf multiline.dxf
save_project multiline.plyp
load_project multiline.plyp
copy_selection_svg multiline.svg
draw tab
draw clear
draw frame_source 73
draw clear
draw select 75
draw tab
draw pattern_preview
render_png artwork_pattern.png 1440 820
draw pattern_cancel
draw expect 79
