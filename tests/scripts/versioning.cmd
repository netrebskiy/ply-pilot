# Headless Versioning, Pre-Update Checkpoint & Proj_Pool Verification
load_sample fusion_v1
select_node 0
send_flat
select_flat 3
duplicate_flats
create_version Initial
save_project versioning_test.plyp
load_sample fusion_v2
save_project versioning_test.plyp
reject_update
undo
redo
restore_version 3
load_project versioning_test.plyp
restore_version 3
save_project versioning_test.plyp
load_project versioning_test.plyp
restore_version 3
export_sheet_svg versioning_test.svg
