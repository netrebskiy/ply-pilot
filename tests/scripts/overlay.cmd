# Overlay shares a component face across occurrences and across workspaces.
# Pick bevel top in the same plane as the panel. Cancel must add nothing.
load_sample fusion_v1
select_part 0
select_part 4 add
send_overlay 3d
cancel_overlay_pick
expect_overlays 0
send_overlay 3d
pick_overlay_face 35
expect_overlays 2
expect_overlay_pos 1 0 31
expect_overlay_pos 2 209 0
render_png overlay_group.png 1280 720
undo
expect_overlays 0

select_part 1
select_part 2 add
send_overlay 3d
send_overlay 3d
expect_overlays 1
send_flat
select_flat 3
send_overlay arrange
expect_overlays 1
flip_flat 3
export_sheet_svg overlay_before.svg
send_overlay arrange
expect_overlays 2
expect_overlay_pos 1 0 0
expect_overlay_pos 2 128 0
remove_overlay 1
expect_overlays 1
undo
expect_overlays 2
redo
expect_overlays 1
undo
# A fresh send fills the gap left by the removed face.
remove_overlay 1
begin_overlay_pick
pick_overlay_face 9
expect_overlays 2
expect_overlay_pos 3 0 0
undo
undo
expect_overlays 2
export_sheet_svg overlay_after.svg
save_project overlay.plyp
remove_overlay 2
load_project overlay.plyp
expect_overlays 2
expect_stale_overlays 0
remove_overlay 2
restore_version 1
expect_overlays 2
render_png overlay.png 1280 720
load_sample fusion_v2
expect_stale_overlays 2
render_png overlay_stale.png 1280 720
relink_overlay 1
pick_overlay_face 0
expect_stale_overlays 1
undo
expect_stale_overlays 2

# An unrelated document must not invalidate the palettes held by undo.
load_sample cabinet_v1
expect_overlays 0
undo
expect_overlays 2
