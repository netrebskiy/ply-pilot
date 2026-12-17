# Ply-Pilot Fusion Component Tree, Multi-Layer & Token Diff Verification Script
# Exercises: Component tree recursive selection (select_node), qty deduplication,
# sheet-metal dual body, non-lay-flattable prompt & skip_non_flat proceed,
# CUT + ENGRAVE (compound evenodd) + SCORE (deduplicated) export, Flip Side,
# and persistent Component.entityToken diff across rename + reparent (Moved).

# 1. Load Fusion assembly v1 (SubAsm:1 -> Panel_Engraved:1, Rib:1, Rib:2; BentBracket:1; BevelBlock:1)
load_sample fusion_v1
render_png fusion_initial.png 1440 820
fit_all_geometry
frame_3d
render_png fusion_fit.png 1440 820
reset_camera
camera 38 30 340
render_png fusion_scores.png 1440 820
select_part 0
render_png fusion_selection.png 1440 820
clear_selection
frame_arrange

# 2. Select SubAsm:1 (node 0) and Send Flat -> lays flat Panel_Engraved (qty=1) & Rib (qty=2), hides all 3 in 3D
select_node 0
send_flat

# 3. Select BentBracket (body 3) + BevelBlock (body 4) -> triggers non-flat prompt, then proceed with valid
select_part 3
select_part 4 add
send_flat
send_flat skip_non_flat

# 4. Flip Front/Back on Panel_Engraved (item 3) and flip back, then export multi-layer SVG + DXF
flip_flat 3
flip_flat 3
select_flat 3
select_flat 4 add
export_sheet_svg fusion_v1.svg
export_sheet_dxf fusion_v1.dxf
split_panel down parts_list
select_component 2
frame_arrange
render_png parts_list_off_sheet.png 1440 820
translate_flats -450 30
duplicate_flats
translate_flats 0 60
frame_arrange
render_png parts_list.png 1440 820
undo
undo
undo
clear_selection

# 5. Reload Fusion assembly v2 (Panel_Engraved renamed + moved out of SubAsm -> Moved; Rib wider + Rib:2 hidden -> Modified)
load_sample fusion_v2
set_diff_mode changes
render_png review_tree.png 1440 820
reject_branch 1
undo
accept_branch 1
undo
redo
undo
set_diff_mode overlay
camera 38 30 340
render_png fusion_diff.png 1440 820
