# Headless Undo/Redo & .plyp Project Persistence Verification
load_sample fusion_v1
select_node 0
send_flat
add_sheet 304.8 304.8
select_flat 3
translate_flats 35 20
rotate_flats 90
undo
redo
split_panel down profiler
open_view versions
save_project save_undo.plyp
reset_layout
load_sample fusion_v2
undo
load_project save_undo.plyp
export_sheet_svg save_undo.svg
render_png save_undo.png 1280 720
new_project
add_sheet 100 200
undo
new_project
