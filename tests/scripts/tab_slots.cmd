load_brp0 tests/golden/layflat_valid.brp0
detect_tab_slots
expect_tab_slots 103
select_all_parts
send_flat
clear_selection
detect_tab_slots
render_png slot_all.png 1440 820
slot_mode on
expect_slot_count 113
slot_mode off
select_flat 3
resize_slot_list 7
render_png slot_inspector.png 1440 820
slot_mode on
expect_slot_count 7
render_png slot_active.png 1440 820
slot_box remove -10000 -10000 10000 10000
expect_slot_count 0
render_png slot_empty.png 1440 820
undo
expect_slot_count 7
redo
expect_slot_count 0
slot_mode off
save_project slot_overrides.plyp
load_project slot_overrides.plyp
select_flat 3
slot_mode on
expect_slot_count 0
slot_mode off
detect_tab_slots
slot_mode on
expect_slot_count 7
slot_box remove -10000 -10000 10000 10000
reset_slots
expect_slot_count 7
slot_mode off
select_flat all
add_effect slot_rounding
add_effect tab_bumps
expect_effect_total 492 slot_rounding
expect_effect_total 118 tab_bumps
render_png fx_bulk.png 1440 900
clear_selection
detect_tab_slots
expect_effect_total 118 tab_bumps
select_flat 3
effect_remove_selected 1
expect_effect_total 464 slot_rounding
effect_add_selected 1
expect_effect_total 492 slot_rounding
clear_selection
load_sample tab_slots
detect_tab_slots 0
expect_tab_slots 0
detect_tab_slots 0.25
expect_tab_slots 1
select_part 0
detect_tab_slots
expect_tab_slots 0
select_part 1
detect_tab_slots
expect_tab_slots 1
clear_selection
load_sample fusion_v1
expect_tab_slots invalidated
detect_tab_slots
expect_tab_slots 0
load_sample tab_slots
detect_tab_slots
expect_tab_slots 1
select_all_parts
send_flat
select_flat 4
add_effect slot_rounding
expect_effect_targets 1 4
effect_radius 1 0.6
effect_exclude 1 1
expect_effect_targets 1 3
resize_effect_list 1 3
render_png effect_expanded.png 1440 900
select_flat 3
tab_mode on
expect_tab_count 1
tab_box remove -10000 -10000 10000 10000
expect_tab_count 0
undo
expect_tab_count 1
redo
expect_tab_count 0
reset_tabs
expect_tab_count 1
render_png tab_active.png 1440 900
tab_mode off
add_effect tab_bumps
effect_name 2 "Press Fit"
tab_mode on
tab_box remove -10000 -10000 10000 10000
expect_tab_count 0
tab_mode off
expect_effect_targets 2 0
save_project tab_override.plyp
load_project tab_override.plyp
select_flat 3
tab_mode on
expect_tab_count 0
tab_mode off
detect_tab_slots
tab_mode on
expect_tab_count 1
tab_mode off
expect_effect_targets 2 2
effect_bump_params 2 0.15 1.2 0
expect_effect_targets 2 2
effect_bump_params 2 0.15 1.2 0.1
expect_effect_targets 2 2
add_effect tab_bumps
effect_include 3 1
expect_effect_targets 2 1
expect_effect_targets 3 1
undo
expect_effect_targets 2 2
redo
expect_effect_targets 3 1
effect_delete 3
expect_effect_targets 2 2
save_project effects.plyp
load_project effects.plyp
expect_effect_targets 1 3
expect_effect_targets 2 2
select_flat 4
effect_toggle 1
effect_toggle 1
effect_reset 1
expect_effect_targets 1 4
undo
expect_effect_targets 1 3
select_flat 4
duplicate_flats
expect_effect_targets 1 3
expect_effect_total 3 slot_rounding
delete_flats
expect_effect_targets 1 3
select_flat 3
select_flat 4 add
export_sheet_svg effects.svg
export_sheet_dxf effects.dxf
render_png effects.png 1440 900
select_flat 4
duplicate_flats
expect_effect_count 2
effect_radius 1 0.8
effect_name 1 "Shared"
select_flat 4 add
effect_radius 1 0.7
expect_effect_total 3 slot_rounding
slot_mode on
expect_slot_count 1
slot_mode off
undo
redo
save_project component_effects.plyp
load_project component_effects.plyp
expect_effect_count 2
expect_effect_targets 1 3
select_flat 4
slot_mode on
slot_box remove -10000 -10000 10000 10000
slot_mode off
select_flat 6
slot_mode on
expect_slot_count 0
reset_slots
slot_mode off
select_flat 4
slot_mode on
expect_slot_count 1
slot_mode off
select_flat 3
duplicate_flats
tab_mode on
tab_box remove -10000 -10000 10000 10000
tab_mode off
select_flat 3
tab_mode on
expect_tab_count 0
tab_mode off
detect_tab_slots
select_flat 7
select_flat 3 add
tab_mode on
expect_tab_count 1
tab_mode off
expect_effect_targets 2 2
