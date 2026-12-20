package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/windows"
import "core:testing"

// --- Unit Tests ---

@(test)
test_camera_fit_geometry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	verts: [60]BRP0_Mesh_Vertex
	indices: [60]u32
	for &v, i in verts {
		v.pos = {f32(i%2)*100, f32(i%3)*10, 0}
		indices[i] = u32(i)
	}
	verts[0].pos = {1_000_000, 0, 0}
	verts[1].pos = {transmute(f32)u32(0x7fc00000), -500_000, 0}
	verts[2].pos = {101, 0, 0}
	faces := [1]BRP0_Face{{mesh_index_count = 60}}
	bodies := [2]BRP0_Body{
		{face_count = 1, bbox_min = {-400, 0, 0}, bbox_max = {100, 20, 0}},
		{bbox_min = {9000, 0, 0}, bbox_max = {9010, 20, 0}},
	}
	snap: Render_Snapshot
	testing.expect(t, arena_init(&snap.arena, 1<<20) == .None)
	defer arena_destroy(&snap.arena)
	snap.model = {bodies = bodies[:], faces = faces[:], mesh_verts = verts[:], mesh_indices = indices[:]}
	pd := Snapshot_Prep_Job_Data{snap = &snap}
	lane_run_inline(spmd_prepare_snapshot_job, &pd)
	testing.expect_value(t, snap.fit_bounds.max.x, 9010)
	testing.expect_value(t, snap.full_bounds.max.x, 1_000_000)
	testing.expect_value(t, snap.full_bounds.min.x, -400)
	selected := [2]bool{true, false}
	b, found := snapshot_selected_bounds(&snap, selected[:])
	testing.expect(t, found && b.min.x == 0 && b.max.x == 101 && b.min.y == 0)
	cam := camera_default()
	camera_fit_bbox(&cam, b, {0, 0, 200, 800})
	vp, _, _, _ := camera_view_proj(cam, 0.25)
	for x in ([2]f32{0, 101}) {
		for y in ([2]f32{0, 20}) {
			p := vp * Vec4{x, y, 0, 1}
			testing.expect(t, math.abs(p.x) <= 0.901 && math.abs(p.y) <= 0.901 && p.z >= 0 && p.z <= 1)
		}
	}
}

@(test)
test_sparse_history_and_pick_memory :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app, true, 0, nil, nil) { testing.expect(t, false); return }
	defer app_destroy(&app)
	testing.expect(t, app_empty_workspace(&app))
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name="fusion_v1"}))
	r := &app.renderer
	if !render_init_headless(r, 640, 480, &app.ui.font) { testing.expect(t, false); return }
	testing.expect(t, r.pick_tex == nil && r.msaa_depth_tex == nil && r.vec2d_vb == nil)
	snap := app_get_snapshot(&app)
	app.ui.design_rect, app.ui.has_design_rect = {80,40,560,440}, true
	params := app_build_render_params(&app, nil, nil)
	render_draw_frame(r, &params)
	testing.expect(t, r.msaa_depth_tex != nil && r.pick_tex == nil)
	hits := 0
	for x in 0..<9 {
		id, hit := render_pick_face(r, snap, app.camera, app.ui.design_rect, i32(160+x*40), 240, params.curr_body_flags)
		if hit {
			testing.expect(t, int(id) < len(snap.model.faces))
			hits += 1
		}
	}
	testing.expect(t, hits > 0)
	_, outside := render_pick_face(r, snap, app.camera, app.ui.design_rect, 0, 0, params.curr_body_flags)
	testing.expect(t, !outside)
	testing.expect(t, app_execute_command(&app, Cmd_New_Project{}))
	testing.expect(t, r.device == nil && app.vector_vertices == nil)
	vs := &app.vector_space
	for _ in 0..<80 { _, _ = vector_space_add_label(vs, vs.items[0].id) }
	app_push_undo_snapshot(&app)
	last := len(vs.items)-1
	for i in 1..=MAX_UNDO_ENTRIES+2 {
		vs.items[0].pos_mm.x = f64(i)
		vs.items[last].pos_mm.x = -f64(i)
		app_push_undo_snapshot(&app)
		change := &app.undo_stack[app.undo_cursor]
		if change.patch { testing.expect_value(t, len(change.items), 2) }
	}
	testing.expect(t, app_restore_undo_entry(&app, 0))
	testing.expect_value(t, vs.items[0].pos_mm.x, 3.0)
	testing.expect_value(t, vs.items[last].pos_mm.x, -3.0)
	testing.expect_value(t, vs.items[32].pos_mm.x, 0.0)
}

@(test)
test_spmd_worker_pool_prefix_sum :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)

	pool: Worker_Pool
	testing.expect(t, worker_pool_init(&pool, 4), "init 4-lane pool")
	defer worker_pool_destroy(&pool)

	SPMD_Sum_Data :: struct { values: []u64, out: []u64, total: u64 }
	N :: 256
	vals := make([]u64, N); defer delete(vals)
	out := make([]u64, N); defer delete(out)
	for i in 0 ..< N { vals[i] = u64(i + 1) }

	jd := SPMD_Sum_Data{values = vals, out = out}
	spmd_fn :: proc(ud: rawptr) {
		d := cast(^SPMD_Sum_Data)ud
		s, e := lane_range(len(d.values))
		for i in s ..< e { d.out[i] = d.values[i] * 2 }
		lane_sync()
		sum: u64 = 0
		if lane_idx() == 0 {
			for v in d.out { sum += v }
		}
		lane_sync_u64(&sum, 0)
		if lane_idx() == 1 { d.total = sum }
	}
	testing.expect(t, worker_pool_dispatch_and_wait(&pool, Job_Request{kind = .Custom, proc_fn = spmd_fn, user_data = &jd}), "SPMD dispatch")
	testing.expect_value(t, jd.total, u64(N * (N + 1)))
}

@(test)
test_brp0_zero_copy_projection_and_exports :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	raw := brep_build_sample_plate(120.0, 80.0, 18.0, 14.0, 15.0)
	defer delete(raw)
	model, err := brep_load_from_bytes(raw)
	testing.expect_value(t, err, BRP0_Load_Error.None)

	proj, perr := project_planar_face(&model, 0, context.temp_allocator)
	testing.expect_value(t, perr, Project_Error.None)
	testing.expect(t, math.abs(proj.bbox.max.x - 120.0) < 1e-6 && math.abs(proj.bbox.max.y - 80.0) < 1e-6, "exact bbox")

	svg, serr := export_face_svg(&model, 0, context.temp_allocator)
	testing.expect_value(t, serr, Project_Error.None)
	testing.expect(t, strings.contains(svg, "A 15.000000 15.000000 0 0 0 "), "CCW arc sweep-flag = 0")

	dxf, derr := export_face_dxf(&model, 0, context.temp_allocator)
	testing.expect_value(t, derr, Project_Error.None)
	testing.expect(t, strings.contains(dxf, "50\n270.000000\n51\n0.000000\n"), "DXF ARC CCW 270->0")
	for &edge in model.edges {
		if Curve_Type(edge.curve_type) == .Circle {
			edge.curve_type = u32(Curve_Type.Ellipse)
			edge.p2 = {1, 0, 0}
			edge.minor_radius = 7
		}
	}
	ellipse, eerr := export_face_svg(&model, 0, context.temp_allocator)
	testing.expect(t, eerr == .None && strings.contains(ellipse, "A 14.000000 7.000000 "), "analytic SVG ellipse")
	q := Contour_Query{box = {{-1, 7}, {1, 8}}}
	testing.expect(t, contour_ellipse(&q, {}, {14, 0}, {0, 7}), "ellipse tangent")
	q.box = {{-1, -1}, {1, 1}}
	testing.expect(t, !contour_ellipse(&q, {}, {14, 0}, {0, 7}), "inside ellipse without touching")
	q.box = {{4, 7}, {6, 8}}
	testing.expect(t, contour_cubic(&q, {}, {0, 10}, {10, 10}, {10, 0}), "cubic crest")
	q.box = {{4, 8}, {6, 9}}
	testing.expect(t, !contour_cubic(&q, {}, {0, 10}, {10, 10}, {10, 0}), "empty control hull")
}
@(test)
test_arc_cardinal_extrema_bbox :: proc(t: ^testing.T) {
	b: BBox2_f64
	init := false
	bbox2_expand_arc(&b, {10, 10}, 5.0, 0.25 * math.PI, 1.25 * math.PI, true, &init)
	testing.expect(t, init && math.abs(b.min.x - 5.0) < 1e-9 && math.abs(b.max.y - 15.0) < 1e-9, "cardinal extrema")
}

@(test)
test_ui_layout_and_2px_max_rounding :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	ui: UI_State
	testing.expect(t, ui_init(&ui), "ui_init")
	defer ui_destroy(&ui)

	ui_begin_frame(&ui, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016})
	b := ui_button(&ui, "Test###t1", 8.0).box
	b.corner_radius = 12.0 // Must be clamped to <= 2.0 on quad emit!
	ui_end_frame(&ui)

	testing.expect_value(t, b.rect.x0, math.round(b.rect.x0))
	for i in 0 ..< ui.draw_list.count {
		q := ui.draw_list.quads[i]
		if (q.flags_border & 3) == 0 {
			testing.expect(t, q.corner_radius <= 2.0, "max 2px corner rounding enforced")
		}
	}
}

@(test)
test_arrange_workspace :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t, app_init(&app, true, 0)) { return }
	defer app_destroy(&app)
	pt := app.panels
	testing.expect_value(t, panel_leaf_count(pt), 5)
	input := UI_Input{viewport_w=1350, viewport_h=790, dt=0.016}
	app.ui.ui_anim_snap = true
	app_build_ui(&app, input, nil)
	testing.expect_value(t, app.ui.vector_rect, Rect{378,40,1053,770})
	testing.expect_value(t, app.ui.content_rect, Rect{0,20,1350,770})
	for kind,i in ([5]View_Kind{.Design_Space,.Outliner,.Vector_Space,.Inspector,.BOM}) {
		rects := [5]Rect{{0,20,378,320},{0,320,378,770},{378,20,1053,770},{1053,20,1350,575},{1053,575,1350,770}}
		id, _, found := panel_find_view(pt,kind)
		if !testing.expect(t,found) { return }
		testing.expect_value(t,panel_target_rect(pt,app.ui.content_rect,pt.root,id),rects[i])
		if kind == .Vector_Space { testing.expect_value(t,pt.focused,id) }
		if kind == .Inspector {
			testing.expect_value(t,pt.nodes[id].tabs[1].kind,View_Kind.Versions)
			testing.expect_value(t,pt.nodes[id].selected_tab,0)
		}
	}

	click :: proc(a: ^App_State, input: UI_Input, key: string) {
		ev := input
		ev.mouse_pos = rect_center(ui_box_lookup_or_create(&a.ui,fnv64a_str(key)).rect)
		ev.mouse_left,ev.mouse_left_dn = true,true
		app_build_ui(a,ev,nil)
		ev.mouse_left,ev.mouse_left_dn,ev.mouse_left_up = false,false,true
		app_build_ui(a,ev,nil)
		_ = app_drain_commands(a)
		app_build_ui(a,input,nil)
	}
	pid := pt.focused
	plus := fmt.tprintf("tadd_%d",pid)
	open_from_keyboard :: proc(a: ^App_State, input: UI_Input) {
		ev := input
		ev.key_count = 1
		ev.keys[0] = {vk='T', ctrl=true}
		app_process_keyboard(a,ev)
		_ = app_drain_commands(a)
		app_build_ui(a,input,nil)
	}
	open_from_keyboard(&app,input)
	testing.expect_value(t,app.palette.kind,Palette_Kind.Add_Tab)
	testing.expect_value(t,app.palette.target_panel,pid)
	testing.expect_value(t,app.palette.anchor,ui_box_lookup_or_create(&app.ui,fnv64a_str(plus)).rect)
	key_popup := ui_box_lookup_or_create(&app.ui,fnv64a_str("unified_palette")).rect
	testing.expect(t,app_execute_command(&app,Cmd_Open_Palette{kind=.None}))
	app_build_ui(&app,input,nil)
	click(&app,input,plus)
	testing.expect_value(t,app.palette.kind,Palette_Kind.Add_Tab)
	popup := ui_box_lookup_or_create(&app.ui,fnv64a_str("unified_palette"))
	testing.expect_value(t,popup.rect,key_popup)
	testing.expect_value(t,popup.rect.y0,app.palette.anchor.y1)
	testing.expect_value(t,popup.rect.x0,app.palette.anchor.x0)
	click(&app,input,"pal_row_0")
	testing.expect_value(t,app.palette.kind,Palette_Kind.None)
	testing.expect_value(t,pt.nodes[pid].tab_count,2)
	testing.expect_value(t,pt.nodes[pid].tabs[1].kind,View_Kind.Design_Space)
	testing.expect(t,app_execute_command(&app,Cmd_Toggle_Tab_Bar_Side{panel_id=pid}))
	testing.expect(t,app_execute_command(&app,Cmd_Set_Font_Size{delta_px=3}))
	app_build_ui(&app,input,nil)
	open_from_keyboard(&app,input)
	popup = ui_box_lookup_or_create(&app.ui,fnv64a_str("unified_palette"))
	testing.expect_value(t,app.palette.anchor,ui_box_lookup_or_create(&app.ui,fnv64a_str(plus)).rect)
	testing.expect_value(t,popup.rect.y1,app.palette.anchor.y0)
	testing.expect(t,popup.rect.y0 >= 0 && popup.rect.x1 <= input.viewport_w)
	// Dismissing a popup must not close a tab or trigger the underlying button.
	click(&app,input,fmt.tprintf("tzoom_%d",pid))
	testing.expect_value(t,app.palette.kind,Palette_Kind.None)
	testing.expect_value(t,pt.zoom_root,PANEL_NULL)
	custom := plyp_pack_layout(pt)
	click(&app,input,"studio_picker")
	testing.expect_value(t,app.palette.kind,Palette_Kind.Studio)
	click(&app,input,"pal_row_1")
	testing.expect_value(t,app.studio,Studio_Kind.Instructions)
	testing.expect_value(t,panel_leaf_count(app.panels),4)
	testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Arrange}))
	testing.expect(t,plyp_pack_layout(app.panels) == custom)
	testing.expect(t,app_execute_command(&app,Cmd_Reset_Layout{}))
	testing.expect_value(t,pt.nodes[pt.focused].tab_count,1)
	testing.expect_value(t,pt.nodes[pt.focused].tab_side,Panel_Tab_Side.Top)
	app_build_ui(&app,input,nil)
	app.ui.ui_anim_snap = false
	left := pt.nodes[pt.root].first
	center := pt.nodes[left].next
	testing.expect(t,app_execute_command(&app,Cmd_Resize_Split{left,center,0.33,0.45}))
	app_build_ui(&app,input,nil)
	testing.expect(t,app.ui.vector_rect.x0 > 378 && app.ui.vector_rect.x0 < 446)
	zoom := ui_box_lookup_or_create(&app.ui,fnv64a_str(fmt.tprintf("tzoom_%d",center)))
	press := input
	press.mouse_pos = rect_center(zoom.rect)
	press.mouse_left_dn,press.mouse_left = true,true
	before := app.ui.vector_rect
	app_build_ui(&app,press,nil)
	testing.expect_value(t,pt.zoom_root,center)
	testing.expect(t,app.ui.vector_rect.x0 > 0 && app.ui.vector_rect.x0 < before.x0)
	up := input
	up.mouse_left_up,up.mouse_pos = true,press.mouse_pos
	app_build_ui(&app,up,nil)
	_ = app_drain_commands(&app)
	testing.expect_value(t,pt.zoom_root,center)
	// The next press can arrive as WM_LBUTTONDBLCLK during expansion.
	press.mouse_left_dn,press.mouse_left,press.mouse_left_dbl = false,false,true
	press.mouse_pos = rect_center(zoom.rect)
	expanding := app.ui.vector_rect
	app_build_ui(&app,press,nil)
	testing.expect_value(t,pt.zoom_root,PANEL_NULL)
	testing.expect(t,app.ui.vector_rect.x0 > expanding.x0 && app.ui.vector_rect.x0 < 446)
	up.mouse_pos = press.mouse_pos
	app_build_ui(&app,up,nil)
	_ = app_drain_commands(&app)
	testing.expect_value(t,pt.zoom_root,PANEL_NULL)
	// Inspector's expand and restore buttons share the same screen position.
	inspector,_,_ := panel_find_view(pt,.Inspector)
	press = input
	press.mouse_pos = rect_center(ui_box_lookup_or_create(&app.ui,fnv64a_str(fmt.tprintf("tzoom_%d",inspector))).rect)
	press.mouse_left_dn,press.mouse_left_up = true,true
	app_build_ui(&app,press,nil)
	testing.expect_value(t,pt.zoom_root,inspector)
	testing.expect_value(t,pt.focused,inspector)
	panel_focus_cycle(pt,1)
	open_from_keyboard(&app,input)
	testing.expect_value(t,app.palette.target_panel,inspector)
	testing.expect_value(t,app.palette.anchor,ui_box_lookup_or_create(&app.ui,fnv64a_str(fmt.tprintf("tadd_%d",inspector))).rect)
	testing.expect_value(t,ui_box_lookup_or_create(&app.ui,fnv64a_str("unified_palette")).rect.y0,app.palette.anchor.y1)
	testing.expect(t,app_execute_command(&app,Cmd_Open_Palette{kind=.None}))
	press.mouse_left_dn,press.mouse_left_dbl = false,true
	app_build_ui(&app,press,nil)
	testing.expect_value(t,pt.zoom_root,PANEL_NULL)
	input.viewport_w = 640
	app.draw_pending = true
	app_build_ui(&app,input,nil)
	more := ui_box_lookup_or_create(&app.ui,fnv64a_str("st_more"))
	testing.expect(t,rect_width(more.rect) > 0 && more.rect.x1 <= input.viewport_w)
	app.draw_pending = false
	testing.expect(t,plyp_restore_layout(&custom,pt) && plyp_pack_layout(pt) == custom)
}

@(test)
test_panel_tree_and_box_select_and_hide_arranged :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// Box-select window (covered) vs crossing (intersecting)
	outer := Rect{10, 10, 100, 100}
	inside := Rect{20, 20, 80, 80}
	partial := Rect{80, 20, 140, 80}
	testing.expect(t, box_select_matches(outer, inside, false), "window covers inside")
	testing.expect(t, !box_select_matches(outer, partial, false), "window excludes partial")
	testing.expect(t, box_select_matches(outer, partial, true), "crossing includes partial")

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0), "part 0 visible before Send_Flat")

	// Ctrl-additive selection + Send_Flat hides arranged part in Design Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "select 2 persistently")
	testing.expect_value(t, app_selected_part_count(&app), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send_flat")
	testing.expect(t, app_is_body_hidden_in_design(&app, 0), "part 0 hidden in Design Space after Send_Flat")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 1), "unarranged part 1 remains visible in Design Space")

	// Update to cabinet_v2 -> git-diff (+1 ~1 -1)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v2"}), "load cabinet_v2")
	testing.expect(t, app.diff.active && app.diff.added_count == 1 && app.diff.modified_count == 1 && app.diff.removed_count == 1, "git-diff counts")

	// Verify Blender G transform & cancel
	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "part 0 in vector space")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = app.vector_space.items[pidx].id, additive = true}), "select flat")
	orig := app.vector_space.items[pidx].pos_mm
	app_begin_vector_transform(&app, {100, 100})
	app.vector_space.items[pidx].pos_mm += {25, 15}
	app_cancel_vector_transform(&app)
	testing.expect(t, math.abs(app.vector_space.items[pidx].pos_mm.x - orig.x) < 1e-6, "RMB/Esc restores original position")
}

@(test)
test_arrange_offsets :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track,context.allocator)
	defer {
		testing.expect_value(t,len(track.allocation_map),0)
		testing.expect_value(t,len(track.bad_free_array),0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	// Shuffled, reversed square. Both sides must stay closed and preserve direction.
	square := [4]Draw_Curve{
		{a={0,0},b={40,0}}, {a={0,40},b={40,40}},
		{a={0,0},b={0,40}}, {a={40,40},b={40,0}},
	}
	for d in ([2]f64{-5,5}) {
		path := draw_parallel(square[:],0,d)
		testing.expect_value(t,len(path),4)
		if len(path) == 4 {
			testing.expect_value(t,path[0].a,Vec2_f64{d,d})
			testing.expect_value(t,path[1].b,Vec2_f64{40-d,40-d})
			links,ok := draw_links(path)
			testing.expect(t,ok)
			for end in links { testing.expect(t,end >= 0) }
		}
	}
	testing.expect_value(t,len(draw_parallel(square[:],0,21)),0)
	bow := [2]Draw_Curve{{a={0,0},b={10,10}},{a={0,10},b={10,0}}}
	testing.expect(t,draw_offset_crosses(bow[:]))
	branch := [3]Draw_Curve{{a={0,0},b={1,0}},{a={1,0},b={2,0}},{a={1,0},b={1,1}}}
	branch_vs: Vector_Space_State
	vector_space_init(&branch_vs)
	defer vector_space_destroy(&branch_vs)
	path_insert(&branch_vs,branch[:],false)
	path_select(branch[:],0,true,art_membership(&branch_vs))
	for c in branch { testing.expect(t,c.selected) }
	testing.expect_value(t,len(draw_parallel(branch[:],0,1)),0)
	rim := [1]Draw_Curve{{kind=.Circle,a={10,0},b={10,0},v={2*math.PI,0}}}
	testing.expect_value(t,len(draw_parallel(rim[:],0,10)),0)
	cap := [2]Draw_Curve{{kind=.Arc,a={10,0},b={-10,0},v={math.PI,0}},{a={-10,0},b={10,0}}}
	for d in ([2]f64{-2,2}) {
		joined := draw_parallel(cap[:],0,d)
		testing.expect_value(t,len(joined),d > 0 ? 2 : 4)
		links,ok := draw_links(joined)
		testing.expect(t,ok)
		for end in links { testing.expect(t,end >= 0) }
	}
	curve := [1]Draw_Curve{{kind=.Cubic,a={0,0},u={0,60},v={70,60},b={70,0}}}
	for d in ([4]f64{-5,-30,-32,90}) {
		offset := draw_parallel(curve[:],0,d)
		testing.expect(t,len(offset)>0,"Bézier offset survives the curvature threshold")
		for id in path_ids(offset) { testing.expect(t,id == 0,fmt.tprintf("disconnected offset %.1f",d)) }
		for seg in offset {
			testing.expect(t,draw_valid(seg))
			pt := draw_eval(seg,0.5)
			nearest := draw_eval(curve[0],draw_near(curve[0],pt))
			testing.expect(t,math.abs(draw_len(pt-nearest)-math.abs(d)) <= 0.025)
		}
	}
	// Inside joins can consume multiple fitted cubic spans, or an entire short bevel.
	arch := [2]Draw_Curve{curve[0],{a={70,0},b={0,0}}}
	bevel := [5]Draw_Curve{{a={0,0},b={99,0}},{a={99,0},b={100,1}},{a={100,1},b={100,50}},{a={100,50},b={0,50}},{a={0,50},b={0,0}}}
	sharp := [3]Draw_Curve{{a={0,0},b={100,0}},{a={100,0},b={0,20}},{a={0,20},b={0,0}}}
	for shape,i in ([3][]Draw_Curve{arch[:],bevel[:],sharp[:]}) {
		for d in ([4]f64{-7,-2,2,7}) {
			result := draw_parallel(shape,0,d)
			testing.expect(t,len(result)>0,fmt.tprintf("offset shape %d at %.1f",i,d))
			ids := path_ids(result)
			for c,j in result {
				testing.expect(t,ids[j] == 0 && draw_len(c.a-c.b) >= OFFSET_JOIN_TOL)
				if c.kind == .Arc { testing.expect(t,draw_len(draw_eval(c,1)-c.b) < OFFSET_JOIN_TOL) }
			}
		}
	}
	fillet := bevel
	fillet[1] = {kind=.Arc,a={99,0},b={100,1},u={99,1},v={math.PI/2,0}}
	for d in ([3]f64{0.9999999,1,5}) {
		inset := draw_parallel(fillet[:],0,d)
		testing.expect_value(t,len(inset),4)
		for c in inset { testing.expect_value(t,c.kind,Draw_Kind.Line) }
	}
	// Exercise changing distances as well as idle preview frames on the same curve chain.
	vs := Vector_Space_State{allocator=context.allocator,items=make([dynamic]Flat_Item,context.allocator),curves=make([dynamic]Art_Curve,context.allocator)}
	defer vector_space_destroy(&vs)
	for i in 0 ..< 64 {
		x := f64(i)*25
		c := Draw_Curve{kind=.Cubic,a={x,0},b={x+25,0},u={x+8,8},v={x+17,-8},selected=true}
		append(&vs.curves,art_from_draw(&vs,c,u32(i+1)))
	}
	for cached in ([2]bool{false,true}) {
		start := timer_start()
		for i in 0 ..< 12 {
			y := cached ? f64(2.1) : 1+f64(i)*0.1
			result := draw_transform(&vs,{tool=.Offset},{12.5,y},1,true)
			testing.expect(t,len(result) >= 64)
		}
		fmt.printf("64 cubic offset, cached=%v, %.3f ms per preview\n",cached,timer_elapsed_ms(start)/12)
	}
	fit := draw_parallel(curve[:],0,5)
	testing.expect(t,len(fit) > 1)
	for seg,i in fit {
		if i > 0 { testing.expect(t,draw_len(fit[i-1].b-seg.a) < 1e-7) }
		for j in 0 ..= 10 {
			pt := draw_eval(seg,f64(j)/10)
			t0 := draw_near(curve[0],pt)
			testing.expect(t,math.abs(draw_len(pt-draw_eval(curve[0],t0))-5) < NURBS_CHORD_TOL_MM)
		}
	}
}

@(test)
test_path_operations_and_import :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track,context.allocator)
	defer {
		testing.expect_value(t,len(track.allocation_map),0)
		testing.expect_value(t,len(track.bad_free_array),0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	a,_ := draw_construct({count=1,tool=.Rectangle,p={0,0},mode=1},{10,10},{})
	b,_ := draw_construct({count=1,tool=.Rectangle,p={5,5},mode=1},{15,15},{})
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	append(&src,..a[:])
	append(&src,..b[:])
	for op in ([6]Path_Op{.Union,.Intersect,.Subtract,.Reverse_Subtract,.Exclude,.Divide}) {
		result,ok := path_result(src[:],op,100)
		testing.expect(t,ok)
		area := f64(0)
		for c in result { area += draw_cross(c.a,c.b)*0.5 }
		expected := f64(75)
		if op == .Intersect { expected = 25 }
		if op == .Union || op == .Divide { expected = 175 }
		if op == .Exclude { expected = 150 }
		testing.expect_value(t,area,expected)
	}
	third,_ := draw_construct({count=1,tool=.Rectangle,p={7,-2},mode=1},{12,12},{})
	triple := make([dynamic]Draw_Curve,context.temp_allocator)
	append(&triple,..src[:])
	append(&triple,..third[:])
	regions,valid := path_result(triple[:],.Divide,100)
	areas := make(map[u32]f64,context.temp_allocator)
	for c in regions { areas[c.compound] += draw_cross(c.a,c.b)*0.5 }
	total := f64(0)
	for _,area in areas { total += area }
	testing.expect(t,valid && len(areas) == 7)
	testing.expect_value(t,total,195)
	workspace: App_State
	vector_space_init(&workspace.vector_space)
	defer vector_space_destroy(&workspace.vector_space)
	fixture := &workspace.vector_space
	path_insert(fixture,src[:],false)
	testing.expect(t,path_combine(&workspace,.Combine) && art_membership(fixture)[7] == 0)
	testing.expect(t,path_combine(&workspace,.Break_Apart) && art_membership(fixture)[7] == 4)
	open := [2]Draw_Curve{{a={0,0},b={5,0}},{a={8,0},b={8,10}}}
	path_insert(fixture,open[:],true)
	testing.expect(t,path_combine(&workspace,.Join) && len(fixture.curves) == 3)
	bridge := art_to_draw(fixture,&fixture.curves[2])
	testing.expect_value(t,draw_len(bridge.a-bridge.b),f64(3))
	testing.expect(t,path_combine(&workspace,.Close) && len(fixture.curves) == 4 && fixture.contours.paths[0].closed)
	cross := [2]Draw_Curve{{a={0,0},b={10,0}},{a={5,-10},b={5,10}}}
	cut,ok_cut := path_result(cross[:],.Cut,400)
	testing.expect(t,ok_cut && len(cut) == 2 && cut[0].b.x == 5 && path_ids(cut)[1] == 1)
	circles := [2]Draw_Curve{{kind=.Circle,a={10,0},b={10,0},v={2*math.PI,0}},
	                         {kind=.Circle,a={20,0},b={20,0},u={10,0},v={2*math.PI,0}}}
	lens,ok_lens := path_result(circles[:],.Intersect,500)
	testing.expect(t,ok_lens && path_inside(lens,{5,1}) && !path_inside(lens,{-5,1}))
	for c in lens { testing.expect_value(t,c.kind,Draw_Kind.Arc) }
	shapes := make([dynamic]Draw_Curve,context.temp_allocator)
	rounded := `<svg width="50mm" height="20mm" viewBox="0 0 50 20"><rect width="50" height="20" rx="3" style="stroke: #9333ea"/><circle r="2" style="display:none"/></svg>`
	testing.expect(t,svg_read(transmute([]u8)rounded,.Cut,&shapes))
	testing.expect_value(t,len(shapes),8)
	for c,i in shapes {
		testing.expect_value(t,c.layer,Proj_Layer.Engrave)
		testing.expect(t,draw_len(c.b-shapes[(i+1)%len(shapes)].a) < 1e-7)
	}
	clear(&shapes)
	ellipse := "0\nSECTION\n2\nENTITIES\n0\nELLIPSE\n10\n0\n20\n0\n11\n10\n21\n0\n40\n0.5\n41\n0\n42\n6.283185307179586\n0\nENDSEC\n0\nEOF"
	testing.expect(t,dxf_read(ellipse,.Score,&shapes))
	testing.expect_value(t,len(shapes),8)
	if len(shapes) == 8 {
		testing.expect(t,draw_len(shapes[0].a-Vec2_f64{10,5}) < 1e-7)
		testing.expect(t,draw_len(shapes[2].a) < 1e-7)
	}
	// Exercise the UI's nonblocking load and ownership transfer.
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	testing.expect(t,app_dispatch_async_load(&app,.Artwork,"tests/golden/artwork.svg"))
	worker_pool_wait_idle(&app.pool)
	app_consume_async_load(&app)
	testing.expect_value(t,len(app.vector_space.curves),8)
	testing.expect(t,app_dispatch_async_load(&app,.Artwork,"tests/golden/artwork.dxf"))
	worker_pool_wait_idle(&app.pool)
	app_consume_async_load(&app)
	art := draw_collect(&app.vector_space)
	testing.expect_value(t,len(art),13)
	if len(art) == 13 {
		testing.expect_value(t,art[6].layer,Proj_Layer.Engrave)
		testing.expect_value(t,art[10].kind,Draw_Kind.Arc)
		testing.expect_value(t,art[10].v.x,-math.PI)
	}
	path_insert(&app.vector_space,src[:],false)
	operands := draw_collect(&app.vector_space)
	testing.expect(t,app_dispatch_async_load(&app,.Artwork,"Combine paths",nil,operands[13:],.Intersect))
	worker_pool_wait_idle(&app.pool)
	app_consume_async_load(&app)
	testing.expect_value(t,len(app.vector_space.curves),17)
}

@(test)
test_arrange_artwork_input :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track,context.allocator)
	defer {
		testing.expect_value(t,len(track.allocation_map),0)
		testing.expect_value(t,len(track.bad_free_array),0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	frame :: proc(a: ^App_State,pos: Vec2,input := UI_Input{},key := u32(0)) {
		ev := input
		ev.mouse_pos,ev.viewport_w,ev.viewport_h,ev.dt = pos,1400,800,0.016
		if key != 0 { ev.key_count = 1; ev.keys[0].vk,ev.keys[0].shift = key,input.shift }
		app_gui_frame(a,ev)
	}
	frame(&app,{})
	frame(&app,{})
	vs,vr := &app.vector_space,app.ui.vector_rect
	p := Vec2{(vr.x0+vr.x1)*0.5,(vr.y0+vr.y1)*0.5}
	frame(&app,p,{},'Q')
	frame(&app,p,{},'W')
	testing.expect_value(t,app.draw.tool,Draw_Tool.Line)
	for d in ([3]Vec2{{-60,0},{0,0},{0,60}}) {
		frame(&app,p+d,{mouse_left_dn=true,mouse_left=true,ctrl=true})
		frame(&app,p+d,{mouse_left_up=true,ctrl=true})
	}
	frame(&app,p,{},VK_ESCAPE)
	frame(&app,p,{},VK_ESCAPE)
	testing.expect_value(t,app.draw.tool,Draw_Tool.Nodes)
	frame(&app,p,{},'4')
	frame(&app,p-Vec2{30,0},{mouse_left_dn=true})
	frame(&app,p-Vec2{30,0},{mouse_left_up=true})
	testing.expect_value(t,vector_space_selected_count(vs),1)
	frame(&app,p-Vec2{30,0},{mouse_left_dbl=true})
	testing.expect_value(t,vector_space_selected_count(vs),2)
	// A translated L retains its pose across temporary rotation and flip.
	orig := draw_collect(vs)
	frame(&app,p,{},'G')
	frame(&app,p+{20,0})
	moved := app.draw.preview.drag
	testing.expect(t,math.abs(moved.x*f64(vs.zoom)-20)<1e-4)
	frame(&app,p+{20,0},{r_held=true},'R')
	testing.expect(t,app.vec_transform_mode == .Rotate)
	frame(&app,p+{20,60},{r_held=true})
	testing.expect(t,math.abs(app.draw.preview.angle-90)<1e-4)
	rotated := path_preview(orig[0],app.draw.preview)
	frame(&app,p+{20,60})
	testing.expect_value(t,app.vec_transform_mode,Vec_Transform_Mode.Move)
	testing.expect_value(t,path_preview(orig[0],app.draw.preview),rotated)
	frame(&app,p+{20,60},{},'F')
	testing.expect(t,math.abs(app.draw.preview.angle-270)<1e-4)
	frame(&app,p,{},VK_ESCAPE)
	testing.expect_value(t,art_to_draw(vs,&vs.curves[0]),orig[0])
	frame(&app,p,{},'G')
	frame(&app,p-{30,0},{a_held=true},'A')
	testing.expect(t,app.vec_rot_align.active && app.vec_rot_align.has_edge)
	frame(&app,p)
	testing.expect(t,!app.vec_rot_align.active && app.vec_transform_mode == .Move)
	frame(&app,p,{},'C')
	frame(&app,p-{30,0},{mouse_left_dn=true})
	testing.expect(t,app.vec_snap.stage == .Target)
	frame(&app,p+{0,60},{mouse_left_dn=true})
	testing.expect(t,!app.vec_transform_active && app.vec_snap.stage == .Off)
	translated := art_to_draw(vs,&vs.curves[0])
	testing.expect(t,draw_len((translated.a+translated.b)*0.5-orig[1].b)<1e-6)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	frame(&app,p,{mouse_left_dbl=true})
	frame(&app,p,{},'R')
	frame(&app,p,{},'F')
	testing.expect(t,math.abs(app.draw.preview.angle-180)<1e-5)
	frame(&app,p,{},'C')
	frame(&app,p,{mouse_left_dn=true})
	testing.expect(t,app.vec_snap.stage == .Pivot)
	frame(&app,p,{},'A')
	frame(&app,p-{60,0},{mouse_left_dn=true})
	testing.expect(t,app.vec_snap.stage == .Target)
	frame(&app,p+{0,60})
	testing.expect(t,math.abs(app.draw.preview.angle+90)<1e-5)
	frame(&app,p,{},VK_ESCAPE)
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends[0]].position,orig[0].a)
	frame(&app,p,{},'2')
	testing.expect_value(t,vector_space_selected_count(vs),0)
	frame(&app,p,{},'3')
	for &c in vs.curves { testing.expect_value(t,c.nodes,u8(0)) }
	frame(&app,p,{},'V')
	testing.expect_value(t,app.draw.mode,1)
	frame(&app,p,{},VK_TAB)
	testing.expect_value(t,app.draw.tool,Draw_Tool.Off)
	before := draw_collect(vs)
	testing.expect_value(t,len(before),2)
	if len(before) != 2 { return }
	frame(&app,p-Vec2{30,0},{mouse_left_dn=true})
	frame(&app,p-Vec2{30,0},{mouse_left_up=true})
	testing.expect_value(t,vector_space_selected_count(vs),2)
	drag :: proc(a: ^App_State,start,delta: Vec2) {
		frame(a,start,{mouse_left_dn=true,mouse_left=true})
		frame(a,start+delta,{mouse_left=true})
		frame(a,start+delta,{mouse_left_up=true})
	}
	drag(&app,p-Vec2{30,0},{20,0})
	testing.expect_value(t,vs.art_nodes[vs.curves[1].ends[0]].position,before[1].a)
	frame(&app,p-Vec2{30,0},{mouse_left_dn=true})
	frame(&app,p-Vec2{30,0},{mouse_left_up=true})
	frame(&app,p,{},'G')
	frame(&app,p,{},'X')
	testing.expect_value(t,app.vec_axis_lock,Vec_Axis_Lock.X)
	frame(&app,p+Vec2{20,0},{mouse_left_dn=true})
	after := draw_collect(vs)
	testing.expect(t,math.abs(after[1].a.x-before[1].a.x-20/f64(vs.zoom)) < 1e-4)
	frame(&app,p,{},VK_TAB)
	testing.expect_value(t,app.draw.tool,Draw_Tool.Nodes)
	drag(&app,p+Vec2{20,0},{0,-20})
	edit := draw_collect(vs)
	testing.expect(t,math.abs(edit[0].b.y-after[0].b.y+20/f64(vs.zoom)) < 1e-4)
	testing.expect_value(t,edit[1].a,edit[0].b)
	frame(&app,p,{},'G')
	frame(&app,p+Vec2{30,-20},{shift=true})
	testing.expect(t,draw_len(app.draw.preview.drag-Vec2_f64{25,-25}/f64(vs.zoom)) < 1e-4)
	frame(&app,p+Vec2{30,-20},{})
	testing.expect(t,draw_len(app.draw.preview.drag-Vec2_f64{30,-20}/f64(vs.zoom)) < 1e-4)
	frame(&app,p,{},VK_ESCAPE)
	drag(&app,p-Vec2{70,40},{110,125})
	count,_,_ := draw_node_bounds(vs)
	testing.expect_value(t,count,4)
	for key in ([3]u32{'G','S','R'}) {
		frame(&app,p+Vec2{75,0},{},key)
		testing.expect(t,app.vec_transform_active)
		frame(&app,p+Vec2{0,100})
		testing.expect_value(t,app.draw.preview.action,Draw_Action.Transform)
		frame(&app,p,{},VK_ESCAPE)
		testing.expect_value(t,vs.art_nodes[vs.curves[0].ends[0]].position,edit[0].a)
	}
	// Edit rotates freely. Shift snaps to 15 degrees.
	_,node_box,_ := draw_node_bounds(vs)
	center := (node_box.min+node_box.max)*0.5
	start := vector_mm_to_screen(vs,vr,center+Vec2_f64{60,0})
	app_begin_vector_transform(&app,start,false,.Rotate)
	target := center+rotate_vec2_cw_deg({60,0},23)
	app_update_vector_transform(&app,p,false,false,target,true)
	testing.expect(t,math.abs(app.draw.preview.angle-23)<1e-3)
	app_update_vector_transform(&app,p,true,false,target,true)
	testing.expect_value(t,app.draw.preview.angle,f64(30))
	app_cancel_vector_transform(&app)
	frame(&app,p,{a_held=true},'A')
	frame(&app,p+Vec2{35,0},{a_held=true})
	testing.expect_value(t,app.draw.preview.align,Align_Mode.Right)
	frame(&app,p,{},VK_ESCAPE)
	frame(&app,p,{},VK_TAB)
	testing.expect_value(t,app.draw.tool,Draw_Tool.Off)

	// Move a selected endpoint near an independent snap target. Ctrl bypasses the snap.
	anchor := edit[1].b
	snap := anchor+Vec2_f64{35,12}/f64(vs.zoom)
	other := [1]Draw_Curve{{a=snap,b=snap+{40,0}}}
	path_insert(vs,other[:],false)
	frame(&app,p,{},VK_TAB)
	from,to := vector_mm_to_screen(vs,vr,anchor),vector_mm_to_screen(vs,vr,snap)
	frame(&app,from,{mouse_left_dn=true,mouse_left=true})
	frame(&app,to+{2,1},{mouse_left=true})
	testing.expect(t,app.draw.snapped && draw_len(app.draw.snap_point-snap) < 1e-6)
	frame(&app,to+{2,1},{mouse_left=true,ctrl=true})
	testing.expect(t,!app.draw.snapped)
	frame(&app,to+{2,1},{mouse_left_up=true})
	testing.expect(t,draw_len(vs.art_nodes[vs.curves[1].ends[1]].position-snap) < 1e-6)
	frame(&app,p,{},VK_TAB)

	// Exercise the same prefix and Shift events as the native keyboard.
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	part := -1
	for it,i in vs.items { if it.kind == .Part { part = i; break } }
	testing.expect(t,part >= 0)
	if part < 0 { return }
	id := vs.items[part].id
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=id}))
	n := len(vs.curves)
	frame(&app,p,{},'Q')
	frame(&app,p,{shift=true},0x10)
	frame(&app,p,{shift=true},'C')
	testing.expect_value(t,app.draw.tool,Draw_Tool.Contours)
	pos,_ := flat_item_world_pose(vs,&vs.items[part])
	vs.pan_mm,vs.zoom = -pos,2
	fill := vector_mm_to_screen(vs,vr,pos+{20,20})
	frame(&app,fill,{mouse_left_dn=true,mouse_left=true})
	frame(&app,fill,{mouse_left_up=true})
	testing.expect_value(t,app.draw.tool,Draw_Tool.Nodes)
	testing.expect(t,len(vs.curves)>n && !vs.items[part].selected)
	frame(&app,p,{},VK_TAB)
	frame(&app,p,{},'X')
	testing.expect_value(t,len(vs.curves),n)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=id}))
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={0,110}}))
	line := [1]Draw_Curve{{a=pos+{-10,45},b=pos+{150,45},layer=.Score}}
	path_insert(vs,line[:],false)
	vector_space_clear_selection(vs)
	vs.pan_mm,vs.zoom = -pos,2
	// With nothing selected, both the overhang and the hole still pick the original.
	for x in ([2]f64{-5,70}) {
		idx,target := draw_pick(vs,pos+{x,45})
		testing.expect(t,idx == len(vs.curves)-1 && target == -1)
	}
	originals := 0
	for piece in path_display(vs) {
		if piece.source != len(vs.curves)-1 || piece.target >= 0 { continue }
		testing.expect(t,piece.curve.a == line[0].a && piece.curve.b == line[0].b)
		originals += 1
	}
	testing.expect_value(t,originals,1)
	replica := vector_mm_to_screen(vs,vr,pos+{20,155})
	frame(&app,replica,{mouse_left_dn=true})
	frame(&app,replica,{mouse_left_up=true})
	testing.expect(t,!draw_selected(vs))
	frame(&app,replica,{mouse_left_dbl=true})
	testing.expect(t,draw_selected(vs))
	testing.expect(t,draw_len(vector_screen_to_mm(vs,vr,p)-(pos+{70,45}))<0.01)
	// Live transform must update the clipped geometry before committing it.
	app_begin_vector_transform(&app,p)
	app_update_vector_transform(&app,p,false,false,app.vec_transform_start_mm+{0,5},true)
	pieces := path_project(vs)
	hits := 0
	for piece in pieces {
		if piece.source == len(vs.curves)-1 && piece.target != piece.origin {
			testing.expect(t,math.abs(piece.curve.a.y-pos.y-160)<1e-6)
			hits += 1
		}
	}
	testing.expect_value(t,hits,2)
	app_cancel_vector_transform(&app)
	testing.expect_value(t,art_to_draw(vs,&vs.curves[len(vs.curves)-1]).a,line[0].a)
	for it,i in vs.items {
		if it.kind != .Part || i == part { continue }
		testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=it.id}))
		app_begin_vector_transform(&app,p)
		app_update_vector_transform(&app,p,false,false,app.vec_transform_start_mm+{10,10},true)
		for piece in path_project(vs) {
			if piece.target == i && piece.source == len(vs.curves)-1 {
				testing.expect(t,math.abs(piece.curve.a.y-pos.y-165)<1e-6)
			}
		}
		app_cancel_vector_transform(&app)
		app_begin_vector_transform(&app,p,false,.Rotate)
		app_apply_vector_rotation_delta(&app,90)
		rotated := 0
		for piece in path_project(vs) {
			if piece.target == i && piece.source == len(vs.curves)-1 {
				testing.expect(t,math.abs(piece.curve.a.x-piece.curve.b.x)<1e-6)
				rotated += 1
			}
		}
		testing.expect_value(t,rotated,2)
		app_cancel_vector_transform(&app)
		break
	}
	frame(&app,p,{},VK_TAB)
	frame(&app,p,{})
	testing.expect_value(t,vs.hovered_item,FLAT_ITEM_NONE)

	// Nested engravings alternate between filled and empty on the canvas and both parts.
	vs.pan_mm,vs.zoom = -pos+{50,0},2
	rings := make([dynamic]Draw_Curve,context.temp_allocator)
	for origin in ([2]Vec2_f64{pos+{-25,20},pos+{25,20}}) {
		for radius in ([3]f64{12,7,3}) {
			circle,_ := draw_construct({count=1,tool=.Circle,mode=1,p=origin,layer=.Engrave},origin+{radius,0},{})
			append(&rings,circle[0])
		}
		append(&rings,
			Draw_Curve{a=origin+{15,0},b=origin+{15,12},layer=.Engrave},
			Draw_Curve{a=origin+{15,12},b=origin+{23,12},layer=.Engrave},
		)
	}
	path_insert(vs,rings[:],false)
	vector_space_clear_selection(vs)
	canvas := Rect{0,0,512,512}
	ui_begin_frame(&app.ui,UI_Input{viewport_w=512,viewport_h=512})
	if !testing.expect(t,render_init_headless(&app.renderer,512,512,&app.ui.font)) { return }
	draw_canvas(&app,canvas)
	rp := Render_Scene_Params{vector_rect=canvas,has_vector_rect=true,k3=&app.k3,ui_draw_list=&app.ui.draw_list}
	render_draw_frame(&app.renderer,&rp)
	pixels := make([]u32,512*512,context.temp_allocator)
	if !testing.expect(t,render_read_image(&app.renderer,"","",mem.slice_to_bytes(pixels))) { return }
	_ = render_save_png(&app.renderer,".build/out/linked_engravings.png","")
	for origin in ([3]Vec2_f64{pos+{-25,20},pos+{25,20},pos+{25,130}}) {
		center := vector_mm_to_screen(vs,canvas,origin)
		i := int(center.y)*512+int(center.x)
		// Sample left of the center to avoid the center and endpoint handles.
		inside,outside := pixels[i-4],pixels[i-28]
		testing.expect(t,inside != outside)
		testing.expect_value(t,pixels[i-20],inside)
		testing.expect_value(t,pixels[i-10],outside)
		// The open L has a visible stroke but no triangular fill.
		testing.expect(t,pixels[i+12*512+30] != outside)
		testing.expect_value(t,pixels[i+18*512+36],outside)
	}

	// Every edge of this engraving misses the source material. Coverage
	// still transfers to the linked part, leaving its drilled hole clear.
	material := vector_mm_to_screen(vs,canvas,pos+{110,145})
	hole := vector_mm_to_screen(vs,canvas,pos+{70,151})
	m := int(material.y)*512+int(material.x)
	h := int(hole.y)*512+int(hole.x)
	bare,empty := pixels[m],pixels[h]
	rect := [4]Vec2_f64{{-5,-5},{145,-5},{145,95},{-5,95}}
	outer: [4]Draw_Curve
	for p,i in rect { outer[i] = {a=pos+p,b=pos+rect[(i+1)%4],layer=.Engrave} }
	path_insert(vs,outer[:],false)
	vector_space_clear_selection(vs)
	ui_begin_frame(&app.ui,UI_Input{viewport_w=512,viewport_h=512})
	draw_canvas(&app,canvas)
	render_draw_frame(&app.renderer,&rp)
	if !testing.expect(t,render_read_image(&app.renderer,"","",mem.slice_to_bytes(pixels))) { return }
	testing.expect(t,pixels[m] != bare)
	testing.expect_value(t,pixels[h],empty)

	// A component-local circle toggles the same spot in the receiver,
	// independently of the first world-space curve's origin.
	local := draw_pose(vs,&vs.items[part],{a=pos+{110,35}},true).a
	circle,_ := draw_construct({count=1,tool=.Circle,mode=1,p=local,layer=.Engrave},local+{5,0},{})
	circle[0].group = vs.items[part].part_group_id
	path_insert(vs,circle[:],false)
	vector_space_clear_selection(vs)
	ui_begin_frame(&app.ui,UI_Input{viewport_w=512,viewport_h=512})
	draw_canvas(&app,canvas)
	render_draw_frame(&app.renderer,&rp)
	if !testing.expect(t,render_read_image(&app.renderer,"","",mem.slice_to_bytes(pixels))) { return }
	testing.expect_value(t,pixels[m],bare)
	testing.expect(t,pixels[m+15] != bare)
}

@(test)
test_edit_selection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	art := [4]Draw_Curve{
		{a={0,0},b={100,0}},
		{a={100,0},b={100,100}},
		{a={100,0},b={200,0},island=1},
		{a={0,0},b={100,0},group=1},
	}
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)
	vs.zoom = 1
	path_insert(&vs,art[:],false)
	vector_space_clear_selection(&vs)
	i,j := draw_edit_hit(&vs,{50,0},1)
	testing.expect(t,i == 0 && j == -1)
	draw_edit_select(&vs,art[:],1,{action=.Point},i,j)
	testing.expect(t,art[0].selected && art[1].nodes == 1 && !art[1].selected)
	testing.expect(t,art[2].nodes == 0 && art[3].nodes == 0)
	draw_edit_select(&vs,art[:],1,{action=.Connected},0)
	path := art
	draw_edit_select(&vs,art[:],1,{action=.Box,p={-1,-1},drag={101,101}})
	// The window contains an unrelated island's endpoint at the same pixel.
	testing.expect_value(t,art[2].targets,u8(1))
	draw_edit_select(&vs,art[:],5,{action=.Box,p={-1,-1},drag={101,101}})
	testing.expect_value(t,art,path)
	window := Cmd_Draw{action=.Box,p={40,-5},drag={60,5}}
	draw_edit_select(&vs,art[:],4,window)
	testing.expect(t,!art[0].selected && !art[1].selected)
	window.crossing = true
	draw_edit_select(&vs,art[:],5,window)
	testing.expect_value(t,art,path)
	window.subtract = true
	draw_edit_select(&vs,art[:],4,window)
	testing.expect(t,!art[0].selected && art[1].selected && art[0].nodes == 2)
	window.additive = true
	draw_edit_select(&vs,art[:],4,window)
	testing.expect_value(t,art,path)
	draw_edit_select(&vs,art[:],4,window)
	window.subtract = false
	draw_edit_select(&vs,art[:],4,window)
	testing.expect_value(t,art,path)
	draw_edit_select(&vs,art[:],1,{action=.Point},0,1)
	testing.expect(t,art[0].nodes == 2 && art[1].nodes == 1 && art[2].nodes == 0)
	draw_edit_select(&vs,art[:],1,{action=.Point})
	for c in art { testing.expect(t,c.nodes == 0 && c.targets == 0 && !c.selected) }

	// Exercise a dense grid of separate paths without timing the test runner or disk.
	grid := make([]Draw_Curve,3200,context.temp_allocator)
	for &c,k in grid {
		c.a = {f64(k%80)*20,f64(k/80)*20}
		c.b = c.a+{16,0}
	}
	grid_vs: Vector_Space_State
	vector_space_init(&grid_vs)
	defer vector_space_destroy(&grid_vs)
	grid_vs.zoom = 2
	path_insert(&grid_vs,grid,false)
	vector_space_clear_selection(&grid_vs)
	start := timer_start()
	for k in 0 ..< 20 {
		hit,_ := draw_edit_hit(&grid_vs,grid[k].a+{8,0},1)
		testing.expect_value(t,hit,k)
	}
	hover := timer_elapsed_ms(start)/20
	start = timer_start()
	draw_edit_select(&grid_vs,grid,1,{action=.Box,p={-1,-1},drag={799,399}})
	elapsed := timer_elapsed_ms(start)
	count := 0
	for c in grid { if c.selected { count += 1 } }
	testing.expect_value(t,count,800)
	start = timer_start()
	for k in 0 ..< 10 {
		draw_edit_select(&grid_vs,grid,1,{action=.Box,p={-1,-1},drag={799+f64(k),399}})
	}
	fmt.printf("Edit 3200 strokes, hover %.3f ms, first window %.3f ms, cached %.3f ms\n",hover,elapsed,timer_elapsed_ms(start)/10)
}

@(test)
test_delete_edit_points :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track,context.allocator)
	defer {
		testing.expect_value(t,len(track.allocation_map),0)
		testing.expect_value(t,len(track.bad_free_array),0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	// Two adjacent interior anchors, stored out of order with one reversed edge.
	curves := [3]Draw_Curve{
		{a={20,0},b={10,5}},
		{kind=.Cubic,a={0,0},u={3,4},v={8,4},b={10,5}},
		{kind=.Cubic,a={20,0},u={22,1},v={27,4},b={30,0}},
	}
	path_insert(vs,curves[:],false)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Mode,mode=3}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={3,4}}))
	testing.expect_value(t,vs.curves[1].nodes,u8(4))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Line}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect_value(t,vs.curves[1].nodes,u8(4))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Box,p={9,-1},drag={21,6}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Delete_Nodes}))
	result := draw_collect(vs)
	testing.expect_value(t,len(result),1)
	if len(result) != 1 { return }
	testing.expect_value(t,result[0].kind,Draw_Kind.Cubic)
	testing.expect_value(t,result[0].a,curves[1].a)
	testing.expect_value(t,result[0].b,curves[2].b)
	testing.expect_value(t,result[0].u,curves[1].u)
	testing.expect_value(t,result[0].v,curves[2].v)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Box,p={-1,-1},drag={1,1}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Delete_Nodes}))
	testing.expect_value(t,len(vs.curves),0)
}

@(test)
test_async_load_loading_bar_keybinds_and_find_nav :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// Idle empty state (snap == nil && !app_is_loading) -> stays idle without spinning loading bar
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
	testing.expect(t, !app.ui.animating, "empty idle state does not spin loading bar")
	testing.expect(t, !app.ui.has_design_rect, "design space stays empty until loaded")

	// Async non-blocking load on worker pool -> emits cycling loading bar while loading, then consumes cleanly with 0 leaks
	testing.expect(t, app_dispatch_async_load(&app, .Sample, "cabinet_v1"), "dispatch async load")
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
	testing.expect(t, app.ui.animating, "cycling loading bar animates while loading")
	worker_pool_wait_idle(&app.pool)
	testing.expect(t, app_has_completed_async_load(&app), "async load completed")
	app_consume_async_load(&app)
	testing.expect(t, app_get_snapshot(&app) != nil, "snapshot published from worker pool")

	// Keybind 'Space' -> opens Command Palette (and 'S' does not); Space does not deselect
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)
	in_s := UI_Input{key_count = 1}
	in_s.keys[0] = UI_Key_Event{vk = 'S'}
	app_process_keyboard(&app, in_s)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)

	in_sp := UI_Input{key_count = 1}
	in_sp.keys[0] = UI_Key_Event{vk = VK_SPACE}
	app_process_keyboard(&app, in_sp)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.Command)
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// Close palette with Esc, then Esc deselects
	in_esc := UI_Input{key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_process_keyboard(&app, in_esc)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	app_process_keyboard(&app, in_esc)
	app_drain_commands(&app)
	testing.expect_value(t, app_selected_part_count(&app), 0)

	// Select part 0: pressing 'A' must NOT send flat, pressing 'F' sends flat to Vector Space
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true})
	in_a := UI_Input{key_count = 1}
	in_a.keys[0] = UI_Key_Event{vk = 'A'}
	app_process_keyboard(&app, in_a)
	app_drain_commands(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 0)

	in_f := UI_Input{key_count = 1}
	in_f.keys[0] = UI_Key_Event{vk = 'F'}
	app_process_keyboard(&app, in_f)
	app_drain_commands(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)

	// Shift+F frames selection (changes camera distance/target to frame selected part)
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false})
	_ = app_execute_command(&app, Cmd_Set_Camera{yaw_deg = 40, pitch_deg = 32, distance = 900.0})
	in_sf := UI_Input{key_count = 1}
	in_sf.keys[0] = UI_Key_Event{vk = 'F', shift = true}
	app_process_keyboard(&app, in_sf)
	app_drain_commands(&app)
	testing.expect(t, app.camera.distance < 850.0, "Shift+F fits camera to selection")

	// Ctrl+F find mode: type "e" (matches TopShelf & BackBrace) -> Down/Up navigates search_sel_idx
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
	pn := &app.panels.nodes[app.panels.focused]
	ui_text_input_set(&pn.search_input, "e")
	in_dn := UI_Input{key_count = 1}
	in_dn.keys[0] = UI_Key_Event{vk = VK_DOWN}
	app_process_keyboard(&app, in_dn)
	testing.expect_value(t, pn.search_sel_idx, 1)
	in_up := UI_Input{key_count = 1}
	in_up.keys[0] = UI_Key_Event{vk = VK_UP}
	app_process_keyboard(&app, in_up)
	testing.expect_value(t, pn.search_sel_idx, 0)
	// Close find bar
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})

	// Top bar window control buttons must always have strictly equal width and height
	for max_state in ([2]bool{false, true}) {
		app.ui.window_maximized = max_state
		app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
		b_min := ui_box_lookup_or_create(&app.ui, fnv64a_str("win_min"))
		b_max := ui_box_lookup_or_create(&app.ui, fnv64a_str("win_max"))
		b_cls := ui_box_lookup_or_create(&app.ui, fnv64a_str("win_cls"))
		testing.expect_value(t, rect_width(b_min.rect), rect_width(b_max.rect))
		testing.expect_value(t, rect_width(b_max.rect), rect_width(b_cls.rect))
		testing.expect_value(t, rect_height(b_min.rect), rect_height(b_max.rect))
		testing.expect_value(t, rect_height(b_max.rect), rect_height(b_cls.rect))
		testing.expect_value(t, b_min.rect.x1, b_max.rect.x0)
		testing.expect_value(t, b_max.rect.x1, b_cls.rect.x0)
	}

	// Ctrl+T opens Add_Tab palette with no "Split ..." entries; Enter inserts into tab group
	in_ct := UI_Input{key_count = 1}
	in_ct.keys[0] = UI_Key_Event{vk = 'T', ctrl = true}
	app_process_keyboard(&app, in_ct)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.Add_Tab)
	add_items := app_build_palette_items(&app)
	for it in add_items {
		testing.expect(t, !strings.contains(it.title, "Split"), "Add_Tab palette must not contain Split options")
	}
	// Select Outliner (index 2) and press Enter -> inserts into focused pane's tab group
	app.palette.sel_idx = 2
	in_ret := UI_Input{key_count = 1}
	in_ret.keys[0] = UI_Key_Event{vk = VK_RETURN}
	app_process_keyboard(&app, in_ret)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	testing.expect_value(t, app.panels.nodes[app.panels.focused].tab_count, 2)

	// Ctrl+T -> select Inspector (index 3) -> Ctrl+Enter enters keyboard pane insertion mode -> 'L' splits right
	app_process_keyboard(&app, in_ct)
	app_drain_commands(&app)
	app.palette.sel_idx = 3
	in_cret := UI_Input{key_count = 1}
	in_cret.keys[0] = UI_Key_Event{vk = VK_RETURN, ctrl = true}
	app_process_keyboard(&app, in_cret)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	testing.expect(t, app.kb_insert.active, "Ctrl+Enter enters keyboard pane insertion mode")
	testing.expect_value(t, app.kb_insert.view_kind, View_Kind.Inspector)

	// 'L' inserts right; verify panel tree grows and invariants hold
	in_l := UI_Input{key_count = 1}
	in_l.keys[0] = UI_Key_Event{vk = 'L'}
	app_process_keyboard(&app, in_l)
	app_drain_commands(&app)
	testing.expect(t, !app.kb_insert.active, "kb_insert finishes after directional key")
	ok_inv, _ := panel_tree_verify_invariants(app.panels)
	testing.expect(t, ok_inv, "panel tree invariants hold after L split")

	// Arrow Up ('k' / VK_UP) also works in keyboard pane insertion mode
	app_process_keyboard(&app, in_ct)
	app_drain_commands(&app)
	app.palette.sel_idx = 4 // Diff Inspector
	app_process_keyboard(&app, in_cret)
	app_drain_commands(&app)
	testing.expect(t, app.kb_insert.active, "kb_insert active for arrow test")
	app_process_keyboard(&app, in_up)
	app_drain_commands(&app)
	testing.expect(t, !app.kb_insert.active, "kb_insert finishes after VK_UP")
	ok_inv2, _ := panel_tree_verify_invariants(app.panels)
	testing.expect(t, ok_inv2, "panel tree invariants hold after Up split")

	// Ctrl+Shift+F toggles maximize (zoom) on the focused pane
	in_csf := UI_Input{key_count = 1}
	in_csf.keys[0] = UI_Key_Event{vk = 'F', ctrl = true, shift = true}
	app_process_keyboard(&app, in_csf)
	app_drain_commands(&app)
	testing.expect_value(t, app.panels.zoom_root, app.panels.focused)
	app_process_keyboard(&app, in_csf)
	app_drain_commands(&app)
	testing.expect_value(t, app.panels.zoom_root, PANEL_NULL)
}

@(test)
test_vector_transform_pan_zoom_and_alt_rotation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select plate")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)

	// Build UI once so vector_rect is populated
	app_build_ui(&app, UI_Input{viewport_w = 1200, viewport_h = 700, dt = 0.016}, nil)
	testing.expect(t, app.ui.has_vector_rect, "has vector_rect")
	vr := app.ui.vector_rect

	// Select the flat and begin 'G' transform mode
	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "plate in vector space")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = app.vector_space.items[pidx].id, additive = true}), "select flat")
	orig_off := app.vector_space.items[pidx].pos_mm
	orig_zoom := app.vector_space.zoom
	orig_pan := app.vector_space.pan_mm

	piv_mm := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[pidx])
	start_px := vector_mm_to_screen(&app.vector_space, vr, piv_mm + Vec2_f64{80, 0})
	app_begin_vector_transform(&app, start_px)
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode != .Rotate, "G transform starts in move sub-mode")

	// Zoom originates from mouse position: world point under cursor stays pinned to the same screen pixel
	zoom_anchor_px := Vec2{vr.x0 + 320, vr.y0 + 210}
	world_under_cursor := vector_screen_to_mm(&app.vector_space, vr, zoom_anchor_px)
	_ = app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = 3.0, has_zoom_pos = true, zoom_pos = zoom_anchor_px})
	world_after_zoom := vector_screen_to_mm(&app.vector_space, vr, zoom_anchor_px)
	testing.expect(t, math.abs(world_after_zoom.x - world_under_cursor.x) < 1e-4 && math.abs(world_after_zoom.y - world_under_cursor.y) < 1e-4, "zoom anchored at mouse position")

	// Pan & zoom during 'G' transform mode must work normally without cancelling transform
	_ = app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = 1.0, dpan_px = {20, -10}, has_zoom_pos = true, zoom_pos = start_px})
	testing.expect(t, app.vec_transform_active, "transform stays active during pan/zoom")
	testing.expect(t, app.vector_space.zoom > orig_zoom, "zoom works during G transform")
	testing.expect(t, math.abs(app.vector_space.pan_mm.x - orig_pan.x) > 1e-3, "pan works during G transform")

	// Pressing R toggles rotation sub-mode with midpoint origin; pressing R again returns to move mode
	piv_px := vector_mm_to_screen(&app.vector_space, vr, piv_mm)
	right_px := Vec2{piv_px.x + 100, piv_px.y}
	app_set_vector_rotation(&app, true, right_px)
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate, "R enters rotation sub-mode")
	testing.expect(t, math.abs(app.vec_rot_pivot_mm.x - piv_mm.x) < 1e-6 && math.abs(app.vec_rot_pivot_mm.y - piv_mm.y) < 1e-6, "midpoint origin")

	// Rotate cursor by ~32 deg without Shift -> snaps to 30 deg (15 deg increments)
	a32 := 32.0 * math.PI / 180.0
	pos32 := Vec2{piv_px.x + f32(100.0 * math.cos(a32)), piv_px.y + f32(100.0 * math.sin(a32))}
	app_update_vector_transform(&app, pos32, false, false)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 30.0) < 1e-6, "15 deg snap (32 -> 30)")

	// Continue cursor to ~70 deg without Shift -> always 15 deg increments (70 -> 75)
	a70 := 70.0 * math.PI / 180.0
	pos70 := Vec2{piv_px.x + f32(100.0 * math.cos(a70)), piv_px.y + f32(100.0 * math.sin(a70))}
	app_update_vector_transform(&app, pos70, false, false)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 75.0) < 1e-6, "15 deg snap (70 -> 75)")
	// Single-part midpoint rotation preserves pos_mm (center stays fixed)
	testing.expect(t, math.abs(app.vector_space.items[pidx].pos_mm.x - orig_off.x) < 1e-6, "pos_mm stable around own midpoint")

	// Holding Shift disables 15 deg step lock (free rotation)
	app_update_vector_transform(&app, pos70, true, false)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 70.0) < 0.8, "Shift disables 15 deg angle snap")

	// Pressing R again exits rotation sub-mode back to Move while preserving the rotated angle
	app_set_vector_rotation(&app, false, pos70)
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode != .Rotate, "R exits rotation sub-mode")
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 70.0) < 0.8, "rotation preserved on R exit")

	// Cancel restores both pos_mm and rot_deg
	app_cancel_vector_transform(&app)
	testing.expect(t, !app.vec_transform_active && app.vec_transform_mode != .Rotate, "cancel clears transform state")
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "cancel restores rot_deg = 0")

	// Multi-color SVG/DXF export with Sheet A + Part + Label A present
	svg_all, ok_all := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_all && strings.contains(svg_all, "stroke=\"#2563EB\"") && strings.contains(svg_all, "stroke=\"#DC2626\""), "multi-color SVG export")

	// Remove initial Sheet A (cascades Label A) so we can verify exact rotated part bbox (120x80 -> 80x120) & DXF arc
	sheet_id := app.vector_space.items[0].id
	testing.expect(t, app_execute_command(&app, Cmd_Remove_Flat{flat_id = sheet_id}), "remove Sheet A")
	pidx = vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = app.vector_space.items[pidx].id, additive = false}), "reselect plate")
	testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90.0}), "Cmd_Rotate_Selected_Flats")
	rb, has_rb := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[pidx])
	testing.expect(t, has_rb, "rotated bbox")
	testing.expect(t, math.abs((rb.max.x - rb.min.x) - 80.0) < 1e-5, "rotated width = 80")
	testing.expect(t, math.abs((rb.max.y - rb.min.y) - 120.0) < 1e-5, "rotated height = 120")

	svg, ok_s := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_s && strings.contains(svg, "width=\"80.000000mm\" height=\"120.000000mm\""), "rotated SVG viewBox")
	dxf, ok_d := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_d && strings.contains(dxf, "50\n180.000000\n51\n270.000000\n"), "rotated DXF ARC 180->270")
}

@(test)
test_duplicate_body_names_find_textbox_isolation_and_instant_esc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 1. Loaded Fusion-style model where 3 distinct bodies all share the default name "Body1"
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)
	brep_append_plate_body(&b, "Body1", {0, 0, 0}, 100, 60, 18, 0, {0, 0}, 6)
	brep_append_plate_body(&b, "Body1", {130, 0, 0}, 90, 50, 18, 0, {0, 0}, 6)
	brep_append_plate_body(&b, "Body1", {250, 0, 0}, 80, 40, 18, 0, {0, 0}, 6)
	raw := brep_builder_serialize(&b, context.temp_allocator)

	testing.expect(t, app_execute_command(&app, Cmd_Ingest_Buffer{data = raw, source_label = "FusionShelf"}), "ingest FusionShelf")
	testing.expect(t, !app.diff.active, "fresh unrelated model must not trigger bogus diff")

	// Select only body 0 and press 'a' -> body 0 sent, bodies 1 & 2 remain visible in Design Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select body 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send body 0")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app_is_body_hidden_in_design(&app, 0), "body 0 hidden after send")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 1), "body 1 remains visible")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 2), "body 2 remains visible")

	// Move part 0 manually, then send body 1 (also named "Body1") -> MUST NOT overwrite part 0 or reset its position!
	p0_idx := vector_space_find_by_body(&app.vector_space, 0)
	app.vector_space.items[p0_idx].pos_mm = {42.0, 17.0}
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "select body 1")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send body 1")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	p0_idx = vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, math.abs(app.vector_space.items[p0_idx].pos_mm.x - 42.0) < 1e-6, "existing flat position preserved")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 2), "body 2 still visible")

	// 2. Typing 's', 'a', 'g' inside Find textbox must NOT trigger hotkeys (Command Palette, Send Flat, Transform)
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
	in_type := UI_Input{key_count = 4}
	in_type.keys[0] = UI_Key_Event{vk = 'S'}
	in_type.keys[1] = UI_Key_Event{char_rune = 's'}
	in_type.keys[2] = UI_Key_Event{vk = 'A'}
	in_type.keys[3] = UI_Key_Event{char_rune = 'a'}
	app_process_keyboard(&app, in_type)
	_ = app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	pn := &app.panels.nodes[app.panels.focused]
	testing.expect_value(t, ui_text_input_str(&pn.search_input), "sa")

	// 3. Pressing Esc closes find bar immediately when drained before UI build
	in_esc := UI_Input{key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_process_keyboard(&app, in_esc)
	_ = app_drain_commands(&app)
	testing.expect(t, !pn.search_open, "Esc closes find bar immediately")

	// 4. Empty space click in Outliner deselects selected objects
	_ = app_execute_command(&app, Cmd_Open_View{panel_id = app.panels.focused, view_kind = .Outliner})
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)
	// First frame computes Outliner rect inside focused pane (35% column: [150..500]); click empty bottom region
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
	empty_pt := Vec2{300, 520}
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016, mouse_pos = empty_pt, mouse_left = true, mouse_left_dn = true}, nil)
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016, mouse_pos = empty_pt, mouse_left_up = true}, nil)
	_ = app_drain_commands(&app)
	testing.expect_value(t, app_selected_part_count(&app), 0)
}

@(test)
test_multiline_edit_and_text_scale :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil,".build/out",context.allocator) {
		testing.expect(t,false,"app_init")
		return
	}
	defer app_destroy(&app)
	key :: proc(app: ^App_State,ev: UI_Key_Event) {
		input := UI_Input{key_count=1,mouse_pos={900,350}}
		input.keys[0] = ev
		app_process_keyboard(app,input)
	}
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Text}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={25,35},free=true}))
	key(&app,{char_rune='A'})
	key(&app,{vk=VK_RETURN})
	key(&app,{char_rune='日'})
	dl := Vector_2D_Draw_List{verts=app_vector_vertices(&app)}
	app_build_ui(&app,{viewport_w=1440,viewport_h=820,dt=0.016},&dl)
	testing.expect_value(t,app.inspector_edit.field,Inspector_Field.Label_Text)
	testing.expect_value(t,flat_item_name(vs,selected_text(&app)),"Text")
	key(&app,{char_rune='本'})
	key(&app,{vk=VK_UP})
	key(&app,{vk=VK_END})
	key(&app,{char_rune='B'})
	key(&app,{vk=VK_RETURN,ctrl=true})
	testing.expect_value(t,flat_item_name(vs,selected_text(&app)),"AB\n日本")
	center := flat_item_world_center_mm(vs,selected_text(&app))
	key(&app,{vk='S'})
	testing.expect(t,app.scaling_text && app.vec_transform_active)
	key(&app,{vk=VK_ESCAPE})
	testing.expect(t,!app.scaling_text && !app.vec_transform_active)
	vr := app_vector_rect_or_default(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Preview_Spacing{
		start_px=vector_mm_to_screen(vs,vr,center+Vec2_f64{100,0}),
		end_px=vector_mm_to_screen(vs,vr,center+Vec2_f64{200,0}),
	}))
	key(&app,{vk=VK_RETURN})
	testing.expect(t,math.abs(selected_text(&app).text_height_mm-16) < 1e-4)
	testing.expect(t,draw_len(flat_item_world_center_mm(vs,selected_text(&app))-center) < 1e-5)
}

@(test)
test_unified_text_input_navigation_and_editing :: proc(t: ^testing.T) {
	ti: UI_Text_Input
	ui_text_input_set(&ti, "hello world_two three")
	testing.expect_value(t, ti.cursor, 21)
	testing.expect_value(t, ti.mark, 21)

	// Home / End
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_HOME})
	testing.expect_value(t, ti.cursor, 0)
	testing.expect_value(t, ti.mark, 0)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_END})
	testing.expect_value(t, ti.cursor, 21)

	// Ctrl+Left jumps by word ("three" -> "world_two")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, ctrl = true})
	testing.expect_value(t, ti.cursor, 16)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, ctrl = true})
	testing.expect_value(t, ti.cursor, 6)

	// Ctrl+Right jumps forward past word + trailing space -> "three" (16)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_RIGHT, ctrl = true})
	testing.expect_value(t, ti.cursor, 16)

	// Shift+End selects "three" [16..21], typing '4' replaces selection -> "hello world_two 4"
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_END, shift = true})
	testing.expect_value(t, ti.mark, 16)
	testing.expect_value(t, ti.cursor, 21)
	_, ch := ui_text_input_handle_key(&ti, UI_Key_Event{char_rune = '4'})
	testing.expect(t, ch, "replace selection marks changed")
	testing.expect_value(t, ui_text_input_str(&ti), "hello world_two 4")

	// Ctrl+Backspace deletes previous word ("4", then "world_two ")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_BACK, ctrl = true})
	testing.expect_value(t, ui_text_input_str(&ti), "hello world_two ")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_BACK, ctrl = true})
	testing.expect_value(t, ui_text_input_str(&ti), "hello ")

	// Home + Ctrl+Delete deletes forward word ("hello ")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_HOME})
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_DELETE, ctrl = true})
	testing.expect_value(t, ui_text_input_str(&ti), "")

	// Shift+Left selection + Left without Shift collapses to selection start
	ui_text_input_set(&ti, "abcdef")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, shift = true})
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, shift = true})
	testing.expect_value(t, ti.mark, 6)
	testing.expect_value(t, ti.cursor, 4)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT})
	testing.expect_value(t, ti.cursor, 4)
	testing.expect_value(t, ti.mark, 4)

	// Ctrl+A selects all, Backspace clears
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = 'A', ctrl = true})
	testing.expect_value(t, ti.mark, 0)
	testing.expect_value(t, ti.cursor, 6)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_BACK})
	testing.expect_value(t, ui_text_input_str(&ti), "")
}

@(test)
test_bulk_inspector :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	for bad in ([]string{"1/0", "sqrt(-1)", "pow(1)", "2mm extra", "1+", "()", "1..2"}) {
		_, ok := parse_length_mm(bad)
		testing.expect(t, !ok, bad)
	}
	v, ok := parse_length_mm("1\" + 1in + sin(pi/2) + cos(0) + 2*sqrt(pow(3,2))")
	testing.expect(t, ok && math.abs(v-58.8) < 1e-8)
	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator))
	defer app_destroy(&app)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}))
	testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {100, 200}}))
	vs := &app.vector_space
	b := vector_space_find_by_id(vs, vs.selected_item)
	a := vector_space_find_by_id(vs, 1)
	app_inspector_begin_edit(&app, .Sheet_W, vs.selected_item, "100.00")
	testing.expect_value(t, ui_text_input_str(&app.inspector_edit.input), "100.00")
	testing.expect(t, app_inspector_command(&app) == nil)
	app_inspector_commit_edit(&app)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = 1, additive = true}))
	testing.expect(t, !app_execute_command(&app, Cmd_Edit_Selected{.Sheet_W, "$-99"}))
	testing.expect_value(t, vs.items[a].size_mm.x, 304.8)
	pid, _, found := panel_find_view(app.panels, .Inspector)
	testing.expect(t, found)
	input := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}
	app_build_ui(&app, input, nil)
	box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("insp_r_%d_1_%d", pid, int(Inspector_Field.Sheet_W))))
	testing.expect(t, box.last_frame_index == app.ui.frame_index)
	input.mouse_pos = {box.rect.x0+8, box.rect.y0+8}
	input.mouse_left, input.mouse_left_dn = true, true
	app_build_ui(&app, input, nil)
	input.mouse_left_dn = false
	preview_hash :: proc(app: ^App_State, input: UI_Input) -> u64 {
		dl := Vector_2D_Draw_List{verts = make([]Vector_2D_Vertex, 16384, context.temp_allocator)}
		app_build_ui(app, input, &dl)
		return hash_bytes_simd(transmute([]u8)dl.verts[:dl.count])
	}
	base := preview_hash(&app, input)
	input.mouse_pos.x += 20
	drag := preview_hash(&app, input)
	testing.expect(t, drag != base)
	testing.expect_value(t, vs.items[a].size_mm.x, 304.8)
	input.mouse_left, input.mouse_left_up = false, true
	app_build_ui(&app, input, nil)
	_ = app_drain_commands(&app)
	testing.expect_value(t, vs.items[a].size_mm.x, 306.8)
	testing.expect_value(t, vs.items[b].size_mm.x, 102.0)
	testing.expect(t, app.inspector_edit.field == .None)
	input.mouse_left, input.mouse_left_dn, input.mouse_left_up = true, true, false
	app_build_ui(&app, input, nil)
	input.mouse_left, input.mouse_left_dn, input.mouse_left_up = false, false, true
	app_build_ui(&app, input, nil)
	testing.expect_value(t, ui_text_input_str(&app.inspector_edit.input), "$")
	input.mouse_left_up = false
	keys := UI_Input{key_count = 5}
	for r, i in "$+1in" { keys.keys[i] = UI_Key_Event{char_rune = r} }
	app_process_keyboard(&app, keys)
	typed := preview_hash(&app, input)
	testing.expect(t, typed != drag)
	testing.expect_value(t, vs.items[a].size_mm.x, 306.8)
	testing.expect_value(t, preview_hash(&app, input), typed)
	keys = UI_Input{key_count = 1}
	keys.keys[0] = UI_Key_Event{vk = VK_RETURN}
	app_process_keyboard(&app, keys)
	testing.expect(t, math.abs(vs.items[a].size_mm.x-332.2) < 1e-8)
	testing.expect_value(t, vs.items[b].size_mm.x, 127.4)
	testing.expect_value(t, preview_hash(&app, input), typed)
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}))
	testing.expect_value(t, vs.items[a].size_mm.x, 306.8)
	testing.expect_value(t, vs.items[b].size_mm.x, 102.0)
}

@(test)
test_vector_space_sheet_ids_and_part_groups :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// 1. Sheet ID sequence: A..Z, Aa..Za, Ab..Zz (capped at 702)
	b: [2]u8
	testing.expect_value(t, sheet_rank_to_str(0, &b), "A")
	testing.expect_value(t, sheet_rank_to_str(25, &b), "Z")
	testing.expect_value(t, sheet_rank_to_str(26, &b), "Aa")
	testing.expect_value(t, sheet_rank_to_str(27, &b), "Ba")
	testing.expect_value(t, sheet_rank_to_str(51, &b), "Za")
	testing.expect_value(t, sheet_rank_to_str(52, &b), "Ab")
	testing.expect_value(t, sheet_rank_to_str(701, &b), "Zz")
	r_aa, ok_aa := sheet_str_to_rank("Aa")
	testing.expect(t, ok_aa && r_aa == 26, "parse Aa")
	r_zz, ok_zz := sheet_str_to_rank("Zz")
	testing.expect(t, ok_zz && r_zz == 701, "parse Zz")

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 2. Initial state: 12x12" Sheet A + Label A
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 1)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 1)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[0]), "A")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[1]), "A")
	testing.expect(t, math.abs(app.vector_space.items[0].size_mm.x - 304.8) < 1e-6 && math.abs(app.vector_space.items[0].size_mm.y - 304.8) < 1e-6, "12x12 inch default sheet")
	testing.expect_value(t, app.vector_space.items[1].parent_id, app.vector_space.items[0].id)

	// Load cabinet_v1 first (initializes 3D model & resets Vector Space to Sheet A + Label A)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	sh_a_id := app.vector_space.items[0].id

	// 3. Duplicate Sheet A -> Sheet B + Label B; delete B and duplicate A -> reuses B
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select A")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup A -> B")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 2)
	sh_b_id := app.vector_space.selected_item
	b_idx := vector_space_find_by_id(&app.vector_space, sh_b_id)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[b_idx]), "B")
	testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {304.8, 304.8}}), "add C")
	sh_c_id := app.vector_space.selected_item
	c_idx := vector_space_find_by_id(&app.vector_space, sh_c_id)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[c_idx]), "C")
	testing.expect(t, app_execute_command(&app, Cmd_Remove_Flat{flat_id = sh_b_id}), "delete B")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select A")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup A reuses B")
	b2_idx := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[b2_idx]), "B")

	// Move Sheet B to {400, 0} and Sheet C to {800, 0}
	app.vector_space.items[b2_idx].pos_mm = {400, 0}
	c_idx = vector_space_find_by_id(&app.vector_space, sh_c_id)
	app.vector_space.items[c_idx].pos_mm = {800, 0}
	vector_space_recompute_ids(&app.vector_space)

	// 4. Manually place parts 0 and 2 on Sheet A -> A1 and A2
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "select 2")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send 0 & 2")
	p0_idx := vector_space_find_by_body(&app.vector_space, 0)
	p2_idx := vector_space_find_by_body(&app.vector_space, 2)
	p0_id := app.vector_space.items[p0_idx].id
	p2_id := app.vector_space.items[p2_idx].id
	testing.expect_value(t, app.vector_space.items[p0_idx].host_sheet_id, FLAT_ITEM_NONE)
	app.vector_space.items[p0_idx].pos_mm = {12, 12}
	app.vector_space.items[p2_idx].pos_mm = {160, 12}
	vector_space_recompute_ids(&app.vector_space)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[p0_idx]), "A1")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[p2_idx]), "A2")

	// 5. Duplicate part 0 and move clone onto Sheet B -> both instances become AB1; duplicate part 2 onto B -> AB2
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select p0")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup p0")
	p0_clone_id := app.vector_space.selected_item
	{
		vs := &app.vector_space
		rev := vs.revision
		edit,ok := evaluate_numeric_edit(&app,Cmd_Edit_Selected{.Pos_X,"$+400"})
		if !testing.expect(t,ok) { return }
		preview_numeric_items(&app,edit)
		clone := vector_space_find_by_id(vs,p0_clone_id)
		testing.expect_value(t,vector_view_item(vs,clone).host_sheet_id,vs.items[b2_idx].id)
		testing.expect_value(t,flat_item_computed_id(vector_view_item(vs,p0_idx)),"AB1")
		vs.preview_items = nil
		testing.expect_value(t,vs.items[clone].host_sheet_id,sh_a_id)
		testing.expect_value(t,flat_item_computed_id(&vs.items[p0_idx]),"A1")
		testing.expect_value(t,vs.revision,rev)
	}
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {400, 0}}), "move p0 clone to Sheet B")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)]), "AB1")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_clone_id)]), "AB1")

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p2_id, additive = false}), "select p2")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup p2")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {400, 0}}), "move p2 clone to Sheet B")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p2_id)]), "AB2")

	// Add Label to part 0 -> mirrors "AB1" with single-line open stroke paths (SVG has no trailing Z on label path)
	testing.expect(t, app_execute_command(&app, Cmd_Add_Label{parent_id = p0_id, text_height_mm = 8.0, anchor = .Free}), "add label to p0")
	plbl_idx := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[plbl_idx]), "AB1")
	plbl_proj := vector_space_get_label_proj(&app.vector_space, &app.vector_space.items[plbl_idx])
	testing.expect(t, plbl_proj != nil && len(plbl_proj.loops) > 0 && plbl_proj.loops[0].is_open, "label uses open stroke loops")

	// Move p0 off all sheets -> "?1" fallback; move back -> "AB1"
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select p0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_clone_id, additive = true}), "select p0 clone")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {0, 1000}}), "move off sheets")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)]), "?1")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, app.vector_space.items[plbl_idx].id)]), "?1")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {0, -1000}}), "move back")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)]), "AB1")

	svg, ok_svg := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, "id=\"sheets\"") && strings.contains(svg, "id=\"parts\"") && strings.contains(svg, "id=\"labels\""), "single-file multi-group SVG")
	dxf, ok_dxf := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_dxf && strings.contains(dxf, "SHEET\n62\n5\n") && strings.contains(dxf, "LABEL\n62\n1\n"), "single-file multi-color DXF")
}

@(test)
test_vector_space_sheet_move_duplicate_cancel_and_parenting :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send 0")

	sh_a_id := app.vector_space.items[0].id
	lbl_a_id := app.vector_space.items[1].id
	p0_idx := vector_space_find_by_body(&app.vector_space, 0)
	p0_id := app.vector_space.items[p0_idx].id
	app.vector_space.items[p0_idx].pos_mm = {12, 12}
	vector_space_recompute_ids(&app.vector_space)
	p0_orig := app.vector_space.items[p0_idx].pos_mm
	{
		vs := &app.vector_space
		part := &vs.items[p0_idx]
		testing.expect(t, !app_flat_item_point_hit(vs, part, {82, 57}, 4), "hole is empty")
		vr := Rect{0, 0, 800, 600}
		zoom := vs.zoom
		vs.zoom = 2
		pick := proc(vs: ^Vector_Space_State, vr: Rect, x: f64) -> u32 {
			return app_pick_vector_item(vs, vr, vector_mm_to_screen(vs, vr, {x, 40}), false, .Overlay)
		}
		testing.expect_value(t, pick(vs, vr, 10), p0_id)
		testing.expect_value(t, pick(vs, vr, 9.5), FLAT_ITEM_NONE)
		label := vs.items[1]
		vs.items[1] = part^
		vs.items[1].id = lbl_a_id
		vs.items[1].pos_mm.x = 155
		testing.expect_value(t, pick(vs, vr, 153.25), p0_id)
		testing.expect_value(t, pick(vs, vr, 153.75), lbl_a_id)
		testing.expect_value(t, pick(vs, vr, 153.5), p0_id)
		vs.items[1] = label
		vs.zoom = zoom
		testing.expect(t, app_flat_item_point_hit(vs, part, {30, 30}, 4), "solid interior")
		testing.expect(t, !app_flat_item_point_hit(vs, part, {151, 101}, 4), "rounded corner is empty")
		testing.expect(t, app_flat_item_point_hit(vs, part, {147, 97}, 4), "inside rounded corner")
		part.pos_mm.x = -90
		vector_space_recompute_ids(vs)
		testing.expect(t, part.overhang_warn && part.host_sheet_id == sh_a_id, "partial exit retains owner")
		part^ = unpack_flat_item(pack_flat_item(part^))
		vector_space_recompute_ids(vs)
		testing.expect(t, part.overhang_warn && part.host_sheet_id == sh_a_id, "overhang survives history restore")
		part.host_sheet_id = FLAT_ITEM_NONE
		part.sheet_rank = 0
		vector_space_recompute_ids(vs)
		testing.expect(t, part.overhang_warn && part.host_sheet_id == FLAT_ITEM_NONE, "partial entry does not assign")
		// The rounded lower-right corner clears the right edge, its box corner does not.
		part.rot_deg = -45
		part.pos_mm = {157, 100}
		vector_space_recompute_ids(vs)
		testing.expect(t, !part.overhang_warn && part.host_sheet_id == sh_a_id, "arc extrema fit")
		part.pos_mm.x += 4
		vector_space_recompute_ids(vs)
		testing.expect(t, part.overhang_warn, "arc crosses right edge")
		vs.items[0].rot_deg = 45
		part.rot_deg = 0
		part.pos_mm = {82.4, 107.4}
		vector_space_recompute_ids(vs)
		testing.expect(t, !part.overhang_warn && part.host_sheet_id == sh_a_id, "rotated sheet contains part")
		part.pos_mm += Vec2_f64{55, 55}
		vector_space_recompute_ids(vs)
		testing.expect(t, part.overhang_warn && part.host_sheet_id == sh_a_id, "rotated sheet edge clips part")
		vs.items[0].rot_deg = 0
		part.pos_mm = p0_orig
		vector_space_recompute_ids(vs)
	}

	// 1. Selecting Sheet A + Part 0 together and translating must NOT double-move Part 0
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = true}), "also select Part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {100, 50}}), "translate both")
	p0_after := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 0)].pos_mm
	testing.expect(t, math.abs((p0_after.x - p0_orig.x) - 100.0) < 1e-6 && math.abs((p0_after.y - p0_orig.y) - 50.0) < 1e-6, "no double-move when sheet + part both selected")

	// Moving only Sheet A moves Part 0 and Label A along with it
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A only")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {25, -10}}), "translate Sheet A")
	p0_after2 := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 0)].pos_mm
	testing.expect(t, math.abs((p0_after2.x - p0_after.x) - 25.0) < 1e-6, "Sheet A carries contained Part 0")

	// Overlapping Shift+D preview must leave the original part on A.
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = true}))
	app_begin_vector_transform(&app, {200, 200}, true)
	for it in app.vector_space.items {
		if it.kind == .Part { testing.expect_value(t, it.in_transform, it.ephemeral) }
	}
	app_cancel_vector_transform(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup Sheet A alone")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 2)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	for it in app.vector_space.items {
		if it.kind != .Part { continue }
		host := it.id == p0_id ? sh_a_id : app.vector_space.selected_item
		testing.expect_value(t, it.host_sheet_id, host)
		sh := app.vector_space.items[vector_space_find_by_id(&app.vector_space, host)]
		testing.expect(t, math.abs(it.pos_mm.x - sh.pos_mm.x - (p0_after2.x - app.vector_space.items[0].pos_mm.x)) < 1e-6)
	}
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}))
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}))
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}))
	// Restore original selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id}))
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 1)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 1)

	// 3. Box-select crossing inside Sheet A selects ONLY Part 0 (sheet crossing tests perimeter only!)
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	p0_r := app_flat_item_screen_rect(&app.vector_space, vr, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)])
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear")
	center := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[p0_idx])
	for delta in ([3]f64{0, 14, 30}) {
		a := vector_mm_to_screen(&app.vector_space, vr, center + Vec2_f64{delta + 2, 2})
		b := vector_mm_to_screen(&app.vector_space, vr, center + Vec2_f64{delta - 2, -2})
		testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = a, end_pos = b}))
		testing.expect_value(t, app.vector_space.items[p0_idx].selected, delta == 14)
	}
	// Drag Right->Left (crossing) strictly inside Sheet A over Part 0
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {p0_r.x1 + 2, p0_r.y1 + 2}, end_pos = {p0_r.x0 - 2, p0_r.y0 - 2}}), "crossing box inside sheet")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "part 0 selected")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)].selected, "sheet A NOT grabbed by interior crossing box")

	// 4. Ctrl+D ephemeral cancel deletes duplicates and restores previous selection
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = true}), "ephemeral dup")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	app_begin_vector_transform(&app, {200, 200}, true)
	app_cancel_vector_transform(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "prior selection restored")

	// 5. Dragging Label A far outside Sheet A preserves its explicit parent_id = Sheet A
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = lbl_a_id, additive = false}), "select Label A")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {900, 900}}), "drag Label A far away")
	l_idx := vector_space_find_by_id(&app.vector_space, lbl_a_id)
	testing.expect_value(t, app.vector_space.items[l_idx].parent_id, sh_a_id)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[l_idx]), "A")

	// 6. Duplicating Part 0 and reloading cabinet_v2 updates BOTH Part 0 instances in lockstep
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select Part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup Part 0")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v2"}), "reload cabinet_v2")
	for &it in app.vector_space.items {
		if it.kind == .Part {
			testing.expect_value(t, it.diff_kind, Diff_Kind.Modified)
			testing.expect(t, math.abs(it.delta_w_mm - 18.0) < 1e-4, "both instances updated width +18mm")
		}
	}

	// 7. Sheet edge-only hover/pick & transform requires existing selection
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear selection")
	sh_a := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)]
	sh_center_px := vector_mm_to_screen(&app.vector_space, vr, flat_item_world_center_mm(&app.vector_space, sh_a))
	sh_edge_px := vector_mm_to_screen(&app.vector_space, vr, sh_a.pos_mm + Vec2_f64{sh_a.size_mm.x * 0.5, 0})
	testing.expect_value(t, app_pick_vector_item(&app.vector_space, vr, sh_center_px, false, .Overlay), FLAT_ITEM_NONE)
	testing.expect_value(t, app_pick_vector_item(&app.vector_space, vr, sh_edge_px, false, .Overlay), sh_a_id)
	app.vector_space.hovered_item = sh_a_id
	app_begin_vector_transform(&app, sh_edge_px, false)
	testing.expect(t, !app.vec_transform_active, "transform must not start without selection")
}

@(test)
test_fusion_component_tree_layers_sheet_metal_and_token_diff :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 1. Load fusion_v1 and verify component eligibility analysis
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	snap := app_get_snapshot(&app)
	testing.expect(t, snap != nil, "snap loaded")
	testing.expect_value(t, len(snap.model.components), 5)
	testing.expect_value(t, len(snap.model.nodes), 6)

	// Panel_Engraved (1), Rib (2), BentBracket (3) are lay-flattable; BevelBlock (4) is NOT
	testing.expect(t, snap.comp_analysis[1].lay_flattable && snap.comp_analysis[1].has_engrave && snap.comp_analysis[1].has_score, "panel_eng eligible with engrave+score")
	testing.expect(t, snap.comp_analysis[2].lay_flattable, "rib eligible")
	testing.expect(t, snap.comp_analysis[3].lay_flattable && snap.comp_analysis[3].has_score, "bent bracket eligible via flat solid")
	testing.expect(t, !snap.comp_analysis[4].lay_flattable, "bevel block rejected")
	testing.expect_value(t, snap.comp_analysis[4].rejection, Plate_Rejection_Reason.Angled_Or_Curved_Faces)

	// Companion flat solid (body 5) and score surfaces (6,7,8) are FLAT_ONLY and hidden in 3D
	testing.expect(t, brep_body_is_flat_only(&snap.model, 5), "bent flat solid is flat-only")
	testing.expect(t, app_is_body_hidden_in_design(&app, 5), "bent flat solid hidden in 3D")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 3), "bent sheet metal body visible in 3D")

	// 2. Select SubAsm:1 (node 0) -> recursively selects Panel_Engraved:1 (0), Rib:1 (1), Rib:2 (2)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Node{node_idx = 0, additive = true}), "select SubAsm:1")
	testing.expect_value(t, app_selected_part_count(&app), 3)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send SubAsm flat")
	testing.expect(t, !app.flat_prompt.active, "no prompt for valid subtree")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2) // Panel_Engraved (qty=1) + Rib (qty=2)

	// Both Rib:1 (body 1) and Rib:2 (body 2) must now be hidden in 3D Design Space!
	testing.expect(t, app_is_body_hidden_in_design(&app, 1), "Rib:1 hidden in 3D")
	testing.expect(t, app_is_body_hidden_in_design(&app, 2), "Rib:2 hidden in 3D")

	// Verify Panel_Engraved layers: 2 Cut (outer+hole), 2 Engrave (outer+island), 2 Score (1 front + 1 back, deduplicated!)
	p_eng_idx := vector_space_find_by_token(&app.vector_space, "tok:panel_eng")
	p_rib_idx := vector_space_find_by_token(&app.vector_space, "tok:rib")
	testing.expect(t, p_eng_idx >= 0 && p_rib_idx >= 0, "parts keyed by token")
	testing.expect_value(t, app.vector_space.items[p_rib_idx].qty, u32(2))
	cut_cnt, engr_cnt, score_cnt := 0, 0, 0
	p_eng_slot := proj_pool_slot(&app.vector_space.proj_pool, app.vector_space.items[p_eng_idx].proj_id)
	testing.expect(t, p_eng_slot >= 0, "Panel_Engraved in Proj_Pool")
	for li in 0 ..< int(app.vector_space.proj_pool.loop_count[p_eng_slot]) {
		lp := app.vector_space.proj_pool.loops[int(app.vector_space.proj_pool.loop_start[p_eng_slot]) + li]
		switch Proj_Layer(lp.layer) {
		case .Cut:     cut_cnt += 1
		case .Engrave: engr_cnt += 1
		case .Score:   score_cnt += 1
		}
	}
	testing.expect_value(t, cut_cnt, 2)
	testing.expect_value(t, engr_cnt, 2)
	testing.expect_value(t, score_cnt, 2)

	// 3. Select BentBracket (body 3) + BevelBlock (body 4) -> Send_Flat triggers confirmation prompt
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 3, additive = true}), "select BentBracket")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 4, additive = true}), "select BevelBlock")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "trigger prompt")
	testing.expect(t, app.flat_prompt.active && app.flat_prompt.invalid_count == 1 && app.flat_prompt.valid_count == 1, "prompt active with 1 invalid, 1 valid")
	testing.expect(t, app.flat_prompt.marked_bodies[4], "BevelBlock marked")

	// Proceed with valid parts only -> adds BentBracket (100x50 flat solid + 1 bend score line)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{skip_non_flat = true}), "proceed valid only")
	testing.expect(t, !app.flat_prompt.active, "prompt cleared")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 3)
	p_bent_idx := vector_space_find_by_token(&app.vector_space, "tok:bent")
	testing.expect(t, p_bent_idx >= 0, "BentBracket in vector space")
	bent_sz := flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[p_bent_idx])
	testing.expect(t, math.abs(bent_sz.x - 100.0) < 1e-4 && math.abs(bent_sz.y - 50.0) < 1e-4, "BentBracket uses 100x50 companion flat solid")

	// 4. Flip Front/Back on Panel_Engraved -> flips side cleanly
	p_eng_id := app.vector_space.items[p_eng_idx].id
	testing.expect(t, app_execute_command(&app, Cmd_Flip_Flat_Side{item_id = p_eng_id}), "flip side")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p_eng_id)].flipped_side, "flipped_side = true")
	testing.expect(t, app_execute_command(&app, Cmd_Flip_Flat_Side{item_id = p_eng_id}), "flip back")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, p_eng_id)].flipped_side, "flipped_side = false")

	// Move Panel_Engraved manually before diff to verify placement preservation across rename + reparent
	p_eng_idx = vector_space_find_by_id(&app.vector_space, p_eng_id)
	app.vector_space.items[p_eng_idx].pos_mm = {55.0, 66.0}

	// 5. Verify multi-layer SVG & DXF export (even-odd compound engrave + score + cut)
	svg, ok_svg := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, "id=\"score\"") && strings.contains(svg, "id=\"engrave\"") && strings.contains(svg, "fill-rule=\"evenodd\""), "multi-layer SVG")
	dxf, ok_dxf := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_dxf && strings.contains(dxf, "SCORE\n62\n3\n") && strings.contains(dxf, "ENGRAVE\n62\n6\n"), "multi-layer DXF")

	// 6. Load fusion_v2 -> Panel_Engraved renamed + moved out produces ZERO false diff;
	//    Rib wider (+15mm) + qty 2->1 produces 1 Geometry_Changed conflict (with Quantity reason).
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v2"}), "load fusion_v2")
	testing.expect(t, app.diff.active, "diff active")
	testing.expect_value(t, app.diff.moved_count, 0)
	testing.expect_value(t, app.diff.modified_count, 1)
	testing.expect_value(t, app.diff.removed_count, 0)
	testing.expect_value(t, len(app.diff.changes), 1)
	testing.expect_value(t, app.diff.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect_value(t, app.diff.changes[0].old_qty, u32(2))
	testing.expect_value(t, app.diff.changes[0].new_qty, u32(1))
	testing.expect(t, .Quantity in app.diff.changes[0].reasons, "Quantity reason flagged on Rib")

	p_eng_after := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, p_eng_id)]
	testing.expect_value(t, p_eng_after.diff_kind, Diff_Kind.Unchanged)
	testing.expect_value(t, flat_item_name(&app.vector_space, p_eng_after), "Panel_Engraved_Renamed")
	testing.expect(t, math.abs(p_eng_after.pos_mm.x - 55.0) < 1e-6 && math.abs(p_eng_after.pos_mm.y - 66.0) < 1e-6, "placement preserved across rename + reparent")

	p_rib_after := &app.vector_space.items[vector_space_find_by_token(&app.vector_space, "tok:rib")]
	testing.expect_value(t, p_rib_after.diff_kind, Diff_Kind.Modified)
	testing.expect(t, flat_item_has_pending_proj(p_rib_after), "Rib update staged in pending_proj")
	testing.expect_value(t, p_rib_after.qty, u32(2))
	testing.expect(t, math.abs(p_rib_after.delta_w_mm - 15.0) < 1e-4, "Rib width +15mm staged")

	tree := diff_tree(&app)
	testing.expect_value(t, tree.pending[1], 1)
	testing.expect_value(t, tree.pending[0], 0)
	testing.expect(t, app_execute_command(&app, Cmd_Reject_Changes{node = 1}))
	restored := app_get_snapshot(&app)
	testing.expect_value(t, len(restored.model.nodes), 6)
	testing.expect_value(t, brep_node_name(&restored.model,0), "Panel_Engraved_Renamed:1")
	testing.expect_value(t, app.diff.unresolved_count, 0)
	testing.expect(t, app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t, app.diff.unresolved_count, 1)
	testing.expect(t, app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t, len(app_get_snapshot(&app).model.nodes),6)
	testing.expect(t, app_execute_command(&app,Cmd_Undo{}))

	// Resolve Rib update -> swaps pending_proj -> proj and updates qty 2 -> 1
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Accept{change_idx = 0}), "resolve accept Rib update")
	p_rib_resolved := &app.vector_space.items[vector_space_find_by_token(&app.vector_space, "tok:rib")]
	testing.expect_value(t, p_rib_resolved.qty, u32(1))
	testing.expect(t, !flat_item_has_pending_proj(p_rib_resolved), "pending_proj cleared on accept")
	testing.expect_value(t, p_rib_resolved.diff_kind, Diff_Kind.Unchanged)
	testing.expect_value(t, app.diff.unresolved_count, 0)
}

@(test)
test_golden_layflat_valid_brp0 :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// 1. Direct snapshot analysis + per-component 2D projection on real Fusion export
	raw, rerr := os.read_entire_file("tests/golden/layflat_valid.brp0", context.temp_allocator)
	testing.expect(t, rerr == nil && len(raw) > 0, "read tests/golden/layflat_valid.brp0")
	snap, lerr := snapshot_create_from_bytes(raw, 1, "layflat_valid", nil, context.allocator)
	testing.expect(t, lerr == .None && snap != nil, "snapshot_create_from_bytes")
	defer snapshot_destroy(snap, context.allocator)

	testing.expect_value(t, len(snap.model.components), 92)
	testing.expect_value(t, len(snap.model.nodes), 154)
	testing.expect_value(t, len(snap.model.bodies), 586)

	leaf_count := 0
	engrave_comp_count := 0
	slot_counts, hole_counts: [2]int
	found_sm := false
	for ci in 0 ..< len(snap.model.components) {
		comp := snap.model.components[ci]
		if (comp.flags & BRP0_COMP_FLAG_LEAF) == 0 { continue }
		leaf_count += 1
		ca := snap.comp_analysis[ci]
		cname := brep_component_name(&snap.model, ci)
		testing.expectf(t, ca.lay_flattable && ca.rejection == .None, "leaf '%s' (ci=%d) rejected: %v", cname, ci, ca.rejection)
		if ca.has_engrave { engrave_comp_count += 1 }
		if (comp.flags & BRP0_COMP_FLAG_SHEET_METAL) != 0 && cname == "Component124" {
			found_sm = true
			testing.expect_value(t, comp.flat_body_id, u32(585))
			testing.expect(t, brep_body_is_flat_only(&snap.model, 585), "Component124_Flat is flat-only")
		}

		for flip, side in ([2]bool{false, true}) {
			proj, perr := project_component_flat(&snap.model, ci, ca, flip, context.temp_allocator)
			testing.expectf(t, perr == .None, "project_component_flat '%s' flip=%v err=%v", cname, flip, perr)
			testing.expectf(t, proj.bbox.max.x > proj.bbox.min.x && proj.bbox.max.y > proj.bbox.min.y, "valid bbox '%s' flip=%v", cname, flip)
			cut_cnt, engr_cnt, score_cnt := 0, 0, 0
			for lp in proj.loops {
				if lp.is_slot {
					testing.expect(t,lp.layer == .Cut && !lp.is_outer && !lp.is_open)
					slot_counts[side] += 1
				} else if lp.layer == .Cut && !lp.is_outer && !lp.is_open {
					hole_counts[side] += 1
				}
				if !lp.is_open && len(lp.segments) >= 2 {
					for si in 0 ..< len(lp.segments) {
						next_si := (si + 1) % len(lp.segments)
						gap := math.hypot(lp.segments[si].p1.x - lp.segments[next_si].p0.x, lp.segments[si].p1.y - lp.segments[next_si].p0.y)
						testing.expectf(t, gap <= 1e-2, "watertight loop gap %.4f on '%s' flip=%v layer=%v", gap, cname, flip, lp.layer)
					}
				}
				switch lp.layer {
				case .Cut:     cut_cnt += 1
				case .Engrave: engr_cnt += 1
				case .Score:   score_cnt += 1
				}
			}
			testing.expectf(t, cut_cnt >= 1, "Cut loops >= 1 on '%s' flip=%v", cname, flip)
			if !flip {
				if ca.has_engrave { testing.expectf(t, engr_cnt >= 1, "Engrave loops >= 1 on '%s'", cname) }
				if ca.has_score { testing.expectf(t, score_cnt >= 1, "Score loops >= 1 on '%s'", cname) }
			}
		}
	}
	testing.expect_value(t, leaf_count, 79)
	testing.expectf(t,slot_counts == [2]int{0,0},"auto joint detection disabled on load: %v",slot_counts)
	testing.expectf(t,hole_counts == [2]int{195,187},"holes %v",hole_counts)
	testing.expect_value(t, engrave_comp_count, 8)
	testing.expect(t, found_sm, "Component124 sheet metal verified")

	// 2. Synthetic 3 mm plate with a 5-deg drafted NURBS wall (lateral excursion ~0.26 mm > 0.05 mm) must reject
	{
		b: BRP0_Builder
		brep_builder_init(&b, context.temp_allocator)
		brep_append_box_faces(&b, 0, 0, 0, 0, 100.0, 50.0, 3.0)
		draft_fid := u32(len(b.faces))
		draft_idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(&b, {0, 0, 0}, {0, 50, 0}, {0.2625, 50, 3}, {0.2625, 0, 3}, {-0.9962, 0, 0.0872}, draft_fid, 0)
		draft_idx_count := u32(len(b.mesh_indices)) - draft_idx_start
		append(&b.faces, BRP0_Face{
			origin           = {0, 0, 0},
			normal           = {-0.9962, 0, 0.0872},
			u_axis           = {0, 1, 0},
			v_axis           = {0.0872, 0, 0.9962},
			area             = 150.0,
			body_id          = 0,
			surface_type     = u32(Surface_Type.Nurbs),
			mesh_index_start = draft_idx_start,
			mesh_index_count = draft_idx_count,
		})
		draft_y_fid := u32(len(b.faces))
		draft_y_idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(&b, {100, 0, 0}, {0, 0, 0}, {0, 0.2625, 3}, {100, 0.2625, 3}, {0, -0.9962, 0.0872}, draft_y_fid, 0)
		draft_y_idx_count := u32(len(b.mesh_indices)) - draft_y_idx_start
		append(&b.faces, BRP0_Face{
			origin           = {0, 0, 0},
			normal           = {0, -0.9962, 0.0872},
			u_axis           = {-1, 0, 0},
			v_axis           = {0, 0.0872, 0.9962},
			area             = 300.0,
			body_id          = 0,
			surface_type     = u32(Surface_Type.Nurbs),
			mesh_index_start = draft_y_idx_start,
			mesh_index_count = draft_y_idx_count,
		})
		noff, nlen := brep_builder_add_string(&b, "DraftPlate")
		toff, tlen := brep_builder_add_string(&b, "tok:draft_plate")
		append(&b.bodies, BRP0_Body{
			bbox_min = {0, 0, 0}, bbox_max = {100, 50, 3},
			face_start = 0, face_count = u32(len(b.faces)),
			name_offset = noff, name_len = nlen, body_id = 0, component_idx = 0, node_idx = 0,
			flags = BRP0_BODY_FLAG_SOLID,
		})
		append(&b.components, BRP0_Component{
			token_offset = toff, token_len = tlen,
			name_offset = noff, name_len = nlen,
			flat_body_id = 0, visible_qty = 1, flags = BRP0_COMP_FLAG_LEAF,
		})
		append(&b.nodes, BRP0_Node{
			parent_node = max(u32), component_idx = 0, display_body_id = 0,
			name_offset = noff, name_len = nlen, depth = 0, flags = BRP0_NODE_FLAG_LEAF,
		})
		draft_raw := brep_builder_serialize(&b, context.temp_allocator)
		draft_snap, d_err := snapshot_create_from_bytes(draft_raw, 2, "draft_plate", nil, context.allocator)
		testing.expect(t, d_err == .None && draft_snap != nil, "draft snapshot created")
		defer snapshot_destroy(draft_snap, context.allocator)
		testing.expect(t, !draft_snap.comp_analysis[0].lay_flattable, "5-deg NURBS draft rejected")
		testing.expect_value(t, draft_snap.comp_analysis[0].rejection, Plate_Rejection_Reason.Angled_Or_Curved_Faces)
	}

	// 3. Full App_State headless command pipeline: Load -> Select All -> Send Flat -> Export SVG & DXF
	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_File{path = "tests/golden/layflat_valid.brp0"}), "load layflat_valid")
	testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select_all_parts")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{skip_non_flat = false}), "send_flat all")
	testing.expect(t, !app.flat_prompt.active, "no invalid prompt on layflat_valid")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 79)

	app_snap := app_get_snapshot(&app)
	testing.expect(t, app_snap != nil, "app snap non-nil")
	for bi in 0 ..< len(app_snap.model.bodies) {
		testing.expectf(t, app_is_body_hidden_in_design(&app, u32(bi)), "body %d hidden in Design Space after Send Flat", bi)
	}

	svg, ok_svg := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, "id=\"parts\"") && strings.contains(svg, "id=\"score\"") && strings.contains(svg, "id=\"engrave\""), "golden SVG export")
	testing.expect(t, strings.contains(svg, " C "), "golden SVG contains native cubic Bezier C commands")
	dxf, ok_dxf := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_dxf && strings.contains(dxf, "OUTER") && strings.contains(dxf, "SCORE\n62\n3\n") && strings.contains(dxf, "ENGRAVE\n62\n6\n"), "golden DXF export")
	testing.expect(t, strings.contains(dxf, "POLYLINE") && !strings.contains(dxf, "\nSPLINE\n"), "golden DXF remains R12 POLYLINE without SPLINE")
}

@(test)
test_adaptive_nurbs_subdivision :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	// Edge 0: Multi-turn degree-3 B-spline spiral (20 ctrl pts, clamped knots)
	DEG :: 3
	SP_N :: 20
	sp_ctrl_start := u32(len(b.nurbs_ctrls))
	for i in 0 ..< SP_N {
		theta := f64(i) * 0.72
		rad := 4.0 + f64(i) * 1.4
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{
			pos    = {rad * math.cos(theta), rad * math.sin(theta), 0.0},
			weight = 1.0,
		})
	}
	sp_knot_start := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (SP_N - DEG) { append(&b.nurbs_knots, f64(k)) }
	max_u_sp := f64(SP_N - DEG)
	for _ in 0 ..= DEG { append(&b.nurbs_knots, max_u_sp) }
	sp_knot_count := u32(len(b.nurbs_knots)) - sp_knot_start
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG,
		nurbs_ctrl_start = sp_ctrl_start,
		nurbs_ctrl_count = SP_N,
		nurbs_knot_start = sp_knot_start,
		nurbs_knot_count = sp_knot_count,
	})

	// Edge 1: Collinear straight degree-3 B-spline (6 ctrl pts across 3 spans)
	ST_N :: 6
	st_ctrl_start := u32(len(b.nurbs_ctrls))
	for i in 0 ..< ST_N {
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{pos = {f64(i) * 20.0, 0.0, 0.0}, weight = 1.0})
	}
	st_knot_start := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (ST_N - DEG) { append(&b.nurbs_knots, f64(k)) }
	max_u_st := f64(ST_N - DEG)
	for _ in 0 ..= DEG { append(&b.nurbs_knots, max_u_st) }
	st_knot_count := u32(len(b.nurbs_knots)) - st_knot_start
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG,
		nurbs_ctrl_start = st_ctrl_start,
		nurbs_ctrl_count = ST_N,
		nurbs_knot_start = st_knot_start,
		nurbs_knot_count = st_knot_count,
	})

	raw := brep_builder_serialize(&b, context.temp_allocator)
	model, lerr := brep_load_from_bytes(raw)
	testing.expect(t, lerr == .None, "load synthetic nurbs model")

	basis := Planar_Basis{origin = {0, 0, 0}, u = {1, 0, 0}, v = {0, 1, 0}, n = {0, 0, 1}}
	pts_sp, ok_sp := brep_tessellate_curve_2d(&model, model.edges[0], basis, {}, true, false, NURBS_CHORD_TOL_MM, context.temp_allocator)
	testing.expect(t, ok_sp, "spiral tessellated")
	testing.expectf(t, len(pts_sp) > 80, "spiral point count %d > 80", len(pts_sp))

	// Check max deviation of dense reference samples against adaptive polyline <= 0.025 mm
	max_dev: f64 = 0.0
	for s in 0 ..= 600 {
		u := max_u_sp * f64(s) / 600.0
		p3 := brep_eval_nurbs_at_u(&model, model.edges[0], u)
		p2 := Vec2_f64{p3.x, p3.y}
		best_d := f64(1e30)
		for i in 0 ..< len(pts_sp) - 1 {
			d := point_to_segment_dist2d(p2, pts_sp[i], pts_sp[i + 1])
			if d < best_d { best_d = d }
		}
		if best_d > max_dev { max_dev = best_d }
	}
	testing.expectf(t, max_dev <= 0.025, "spiral max deviation %.4f mm <= 0.025 mm", max_dev)

	// Reversed direction must yield exact reverse array
	pts_rev, ok_rev := brep_tessellate_curve_2d(&model, model.edges[0], basis, {}, true, true, NURBS_CHORD_TOL_MM, context.temp_allocator)
	testing.expect(t, ok_rev && len(pts_rev) == len(pts_sp), "reversed spiral same length")
	for i in 0 ..< len(pts_sp) {
		a := pts_sp[i]
		bpt := pts_rev[len(pts_rev) - 1 - i]
		testing.expect(t, math.hypot(a.x - bpt.x, a.y - bpt.y) <= 1e-9, "reversed matches forward")
	}

	// Straight spline stays compact (<= 8 pts across 3 knot spans)
	pts_st, ok_st := brep_tessellate_curve_2d(&model, model.edges[1], basis, {}, true, false, NURBS_CHORD_TOL_MM, context.temp_allocator)
	testing.expect(t, ok_st, "straight spline tessellated")
	testing.expectf(t, len(pts_st) <= 8, "straight spline compact (%d <= 8 pts)", len(pts_st))
}

@(test)
test_nurbs_to_cubic_beziers_svg :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	// Edge 0: Degree-3 clamped spiral (20 ctrl pts -> exact 17 cubic Bezier spans via Boehm)
	SP_N :: 20
	DEG3 :: 3
	c0 := u32(len(b.nurbs_ctrls))
	for i in 0 ..< SP_N {
		theta := f64(i) * 0.72
		rad := 4.0 + f64(i) * 1.4
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{pos = {rad * math.cos(theta), rad * math.sin(theta), 0}, weight = 1.0})
	}
	k0 := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG3 { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (SP_N - DEG3) { append(&b.nurbs_knots, f64(k)) }
	u_max3 := f64(SP_N - DEG3)
	for _ in 0 ..= DEG3 { append(&b.nurbs_knots, u_max3) }
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG3,
		nurbs_ctrl_start = c0, nurbs_ctrl_count = SP_N,
		nurbs_knot_start = k0, nurbs_knot_count = u32(len(b.nurbs_knots)) - k0,
	})

	// Edge 1: Degree-2 clamped spline (5 ctrl pts -> exact 3 degree-elevated cubic Bezier spans)
	Q2_N :: 5
	DEG2 :: 2
	c1 := u32(len(b.nurbs_ctrls))
	q2_pts := [5]Vec3_f64{{0, 0, 0}, {10, 22, 0}, {25, -14, 0}, {40, 18, 0}, {55, 0, 0}}
	for p in q2_pts { append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{pos = p, weight = 1.0}) }
	k1 := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG2 { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (Q2_N - DEG2) { append(&b.nurbs_knots, f64(k)) }
	u_max2 := f64(Q2_N - DEG2)
	for _ in 0 ..= DEG2 { append(&b.nurbs_knots, u_max2) }
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG2,
		nurbs_ctrl_start = c1, nurbs_ctrl_count = Q2_N,
		nurbs_knot_start = k1, nurbs_knot_count = u32(len(b.nurbs_knots)) - k1,
	})

	// Edge 2: Degree-5 clamped spline (8 ctrl pts -> Hermite cubic fit within 0.015 mm)
	D5_N :: 8
	DEG5 :: 5
	c2 := u32(len(b.nurbs_ctrls))
	for i in 0 ..< D5_N {
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{
			pos    = {f64(i) * 8.0, 12.0 * math.sin(f64(i) * 0.8), 0},
			weight = 1.0,
		})
	}
	k2 := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG5 { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (D5_N - DEG5) { append(&b.nurbs_knots, f64(k)) }
	u_max5 := f64(D5_N - DEG5)
	for _ in 0 ..= DEG5 { append(&b.nurbs_knots, u_max5) }
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG5,
		nurbs_ctrl_start = c2, nurbs_ctrl_count = D5_N,
		nurbs_knot_start = k2, nurbs_knot_count = u32(len(b.nurbs_knots)) - k2,
	})

	raw := brep_builder_serialize(&b, context.temp_allocator)
	model, lerr := brep_load_from_bytes(raw)
	testing.expect(t, lerr == .None, "load bezier conversion model")
	basis := Planar_Basis{origin = {0, 0, 0}, u = {1, 0, 0}, v = {0, 1, 0}, n = {0, 0, 1}}

	measure_max_bz_dev :: proc(model: ^BRP0_Model, edge: BRP0_Edge, u_max: f64, bzs: []Cubic_Bezier_2D) -> f64 {
		max_d: f64 = 0.0
		for s in 0 ..= 600 {
			p3 := brep_eval_nurbs_at_u(model, edge, u_max * f64(s) / 600.0)
			ref := Vec2_f64{p3.x, p3.y}
			best_d := f64(1e30)
			for bz in bzs {
				prev := bz.p0
				for ti in 1 ..= 64 {
					cur := cubic_bezier_eval(bz.p0, bz.c1, bz.c2, bz.p1, f64(ti) / 64.0)
					d := point_to_segment_dist2d(ref, prev, cur)
					if d < best_d { best_d = d }
					prev = cur
				}
			}
			if best_d > max_d { max_d = best_d }
		}
		return max_d
	}

	// 1. Degree-3 Boehm: exact 17 spans and <= 1e-6 mm deviation
	bz3, ok3 := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[0], basis, {}, true, false, context.temp_allocator)
	testing.expect(t, ok3, "deg3 beziers ok")
	testing.expect_value(t, len(bz3), SP_N - DEG3)
	dev3 := measure_max_bz_dev(&model, model.edges[0], u_max3, bz3)
	testing.expectf(t, dev3 <= 0.005, "deg3 spiral dense sample distance %.6f mm", dev3)
	// Exact endpoint/span continuity check for Boehm
	for i in 0 ..< len(bz3) {
		p3_end := brep_eval_nurbs_at_u(&model, model.edges[0], f64(i + 1))
		testing.expectf(t, math.hypot(bz3[i].p1.x - p3_end.x, bz3[i].p1.y - p3_end.y) <= 1e-9, "deg3 span %d knot point exact", i)
		bz_mid := cubic_bezier_eval(bz3[i].p0, bz3[i].c1, bz3[i].c2, bz3[i].p1, 0.5)
		n_mid := brep_eval_nurbs_at_u(&model, model.edges[0], f64(i) + 0.5)
		testing.expectf(t, math.hypot(bz_mid.x - n_mid.x, bz_mid.y - n_mid.y) <= 1e-9, "deg3 span %d midpoint exact", i)
	}

	bz3_rev, ok3_rev := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[0], basis, {}, true, true, context.temp_allocator)
	testing.expect(t, ok3_rev && len(bz3_rev) == len(bz3), "deg3 rev length matches")
	for i in 0 ..< len(bz3) {
		fwd := bz3[i]
		rev := bz3_rev[len(bz3) - 1 - i]
		testing.expect(t, math.hypot(fwd.p0.x - rev.p1.x, fwd.p0.y - rev.p1.y) <= 1e-9, "deg3 rev p0/p1")
		testing.expect(t, math.hypot(fwd.c1.x - rev.c2.x, fwd.c1.y - rev.c2.y) <= 1e-9, "deg3 rev c1/c2")
	}

	// 2. Degree-2 Boehm + exact elevation: exact 3 spans and <= 1e-9 midpoint error
	bz2, ok2 := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[1], basis, {}, true, false, context.temp_allocator)
	testing.expect(t, ok2, "deg2 beziers ok")
	testing.expect_value(t, len(bz2), Q2_N - DEG2)
	for i in 0 ..< len(bz2) {
		bz_mid := cubic_bezier_eval(bz2[i].p0, bz2[i].c1, bz2[i].c2, bz2[i].p1, 0.5)
		n_mid := brep_eval_nurbs_at_u(&model, model.edges[1], f64(i) + 0.5)
		testing.expectf(t, math.hypot(bz_mid.x - n_mid.x, bz_mid.y - n_mid.y) <= 1e-9, "deg2 span %d midpoint exact", i)
	}

	// 3. Degree-5 Hermite cubic fit: <= 0.015 mm
	bz5, ok5 := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[2], basis, {}, true, false, context.temp_allocator)
	testing.expect(t, ok5 && len(bz5) >= 3, "deg5 hermite beziers ok")
	dev5 := measure_max_bz_dev(&model, model.edges[2], u_max5, bz5)
	testing.expectf(t, dev5 <= 0.015, "deg5 max dev %.5f mm <= 0.015 mm", dev5)

	// 4. Exact cubic Bezier bbox extrema + SVG 'C' emission
	vs: Vector_Space_State
	vector_space_init(&vs, context.allocator)
	defer vector_space_destroy(&vs)
	proj := Proj_Face_2D{
		basis = basis,
		loops = make([dynamic]Proj_Loop, context.temp_allocator),
	}
	bbox_init := false
	lp := Proj_Loop{is_outer = true, is_open = true, layer = .Cut, segments = make([dynamic]Proj_Segment, context.temp_allocator)}
	for bz in bz3 {
		bbox2_expand_cubic_bezier(&proj.bbox, bz.p0, bz.c1, bz.c2, bz.p1, &bbox_init)
		append(&lp.segments, Proj_Segment{kind = .Cubic_Bezier, p0 = bz.p0, c1 = bz.c1, c2 = bz.c2, p1 = bz.p1})
	}
	append(&proj.loops, lp)
	// Verify bbox covers all sampled points tightly (exact extrema match sampled extrema within tolerance)
	samp_b: BBox2_f64
	samp_init := false
	for bz in bz3 {
		for s in 0 ..= 200 {
			bbox2_expand_point(&samp_b, cubic_bezier_eval(bz.p0, bz.c1, bz.c2, bz.p1, f64(s) / 200.0), &samp_init)
		}
	}
	testing.expect(t, math.abs(proj.bbox.min.x - samp_b.min.x) <= 1e-3 && math.abs(proj.bbox.max.x - samp_b.max.x) <= 1e-3, "bezier bbox exact x extrema")
	testing.expect(t, math.abs(proj.bbox.min.y - samp_b.min.y) <= 1e-3 && math.abs(proj.bbox.max.y - samp_b.max.y) <= 1e-3, "bezier bbox exact y extrema")

	_ = vector_space_upsert_flat(&vs, 0, 0, "SpiralTest", proj)
	svg, ok_svg := export_vector_space_svg(&vs, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, " C "), "svg emits native C cubic bezier commands")
}

@(test)
test_selection_non_persistent_and_ctrl_additive :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 1. Cmd_Select_Part / Cmd_Select_Face replace by default; additive=true persists & toggles
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "select part 1 replaces 0")
	testing.expect(t, !app.selected_parts[0] && app.selected_parts[1], "part 0 replaced by part 1")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "ctrl-add part 2")
	testing.expect(t, app.selected_parts[1] && app.selected_parts[2], "parts 1 and 2 both selected")
	testing.expect_value(t, app_selected_part_count(&app), 2)

	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "ctrl-toggle part 1 off")
	testing.expect(t, !app.selected_parts[1] && app.selected_parts[2], "only part 2 remains")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// Cmd_Select_Face replaces existing part selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Face{face_id = 0}), "select face 0")
	testing.expect(t, app.selected_parts[0] && !app.selected_parts[2], "select_face clears prior part 2")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// 2. Cmd_Select_Flat: replace by default, additive=true toggles & keeps selected_item valid
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "ctrl-add 2")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send 0 & 2")
	sh_a_id := app.vector_space.items[0].id
	p0_id := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 0)].id
	p2_id := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 2)].id

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select flat p0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p2_id, additive = false}), "select flat p2 replaces p0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 1)
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p2_id)].selected, "p2 selected")
	testing.expect_value(t, app.vector_space.selected_item, p2_id)

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = true}), "ctrl-add p0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = true}), "ctrl-deselect p0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 1)
	testing.expect_value(t, app.vector_space.selected_item, p2_id)

	// 3. Cmd_Box_Select: replaces/clears when additive=false, preserves & adds when additive=true
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	p0_r := app_flat_item_screen_rect(&app.vector_space, vr, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)])

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A")
	// Non-additive crossing box over p0 clears Sheet A and selects p0
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {p0_r.x1 + 2, p0_r.y1 + 2}, end_pos = {p0_r.x0 - 2, p0_r.y0 - 2}, additive = false}), "box replace")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)].selected, "Sheet A cleared by non-additive box")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "p0 selected")

	// Empty non-additive box clears selection
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {vr.x0 + 2, vr.y0 + 2}, end_pos = {vr.x0 + 4, vr.y0 + 4}, additive = false}), "empty box clears")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 0)

	// Ctrl-additive box preserves prior selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A")
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {p0_r.x1 + 2, p0_r.y1 + 2}, end_pos = {p0_r.x0 - 2, p0_r.y0 - 2}, additive = true}), "ctrl box add")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)].selected, "Sheet A preserved with additive=true")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "p0 added")

	// Design Space Cmd_Box_Select: additive=false clears prior selection, additive=true preserves it
	dr := app.ui.design_rect
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "select unarranged body 1")
	testing.expect_value(t, app_selected_part_count(&app), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = false, start_pos = {dr.x0 + 2, dr.y0 + 2}, end_pos = {dr.x0 + 4, dr.y0 + 4}, additive = false}), "empty 3D box clears")
	testing.expect_value(t, app_selected_part_count(&app), 0)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "reselect body 1")
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = false, start_pos = {dr.x0 + 2, dr.y0 + 2}, end_pos = {dr.x0 + 4, dr.y0 + 4}, additive = true}), "ctrl empty 3D box keeps selection")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// 4. Outliner UI clicks: plain click replaces, Ctrl+click adds/toggles, Ctrl+click empty space preserves
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "reset design")
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "reload fresh cabinet_v1")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	out_pid, _, found_out := panel_find_view(app.panels, .Outliner)
	testing.expect(t, found_out, "Outliner panel exists")

	click_pt :: proc(app: ^App_State, pt: Vec2, ctrl: bool) {
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, ctrl = ctrl, mouse_left = true, mouse_left_dn = true}, nil)
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, ctrl = ctrl, mouse_left_up = true}, nil)
		_ = app_drain_commands(app)
	}

	b0_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_n_%d_0", out_pid)))
	b1_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_n_%d_1", out_pid)))
	sc_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("outliner_sc_%d", out_pid)))
	b0_pt := rect_center(b0_box.rect)
	b1_pt := rect_center(b1_box.rect)
	empty_pt := Vec2{(sc_box.rect.x0 + sc_box.rect.x1) * 0.5, sc_box.rect.y1 - 20.0}

	click_pt(&app, b0_pt, false)
	testing.expect(t, app.selected_parts[0] && !app.selected_parts[1], "plain Outliner click selects body 0")
	click_pt(&app, b1_pt, false)
	testing.expect(t, !app.selected_parts[0] && app.selected_parts[1], "plain Outliner click replaces body 0 with body 1")
	click_pt(&app, b0_pt, true)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1], "Ctrl+click in Outliner adds body 0")
	click_pt(&app, empty_pt, true)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1], "Ctrl+click empty Outliner space preserves selection")
	click_pt(&app, empty_pt, false)
	testing.expect_value(t, app_selected_part_count(&app), 0)

	// 5. Per-pane Ctrl+F search Enter vs Ctrl+Enter
	_ = app_execute_command(&app, Cmd_Focus_Panel{panel_id = out_pid})
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = out_pid})
	pn := &app.panels.nodes[out_pid]
	ui_text_input_set(&pn.search_input, "SidePanel_L")
	in_ret := UI_Input{key_count = 1}
	in_ret.keys[0] = UI_Key_Event{vk = VK_RETURN, ctrl = false}
	app_process_keyboard(&app, in_ret)
	_ = app_drain_commands(&app)
	testing.expect(t, app.selected_parts[0] && !app.selected_parts[1], "search Enter selects SidePanel_L")

	ui_text_input_set(&pn.search_input, "TopShelf")
	pn.search_sel_idx = 0
	in_cret := UI_Input{key_count = 1}
	in_cret.keys[0] = UI_Key_Event{vk = VK_RETURN, ctrl = true}
	app_process_keyboard(&app, in_cret)
	_ = app_drain_commands(&app)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1], "search Ctrl+Enter adds TopShelf persistently")

	ui_text_input_set(&pn.search_input, "BackBrace")
	pn.search_sel_idx = 0
	app_process_keyboard(&app, in_ret)
	_ = app_drain_commands(&app)
	testing.expect(t, !app.selected_parts[0] && !app.selected_parts[1] && app.selected_parts[2], "search plain Enter replaces with BackBrace")

	// 6. Cmd_Select_Node: replace vs additive
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 3, additive = false}), "select BentBracket")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Node{node_idx = 0, additive = false}), "select SubAsm replaces BentBracket")
	testing.expect(t, !app.selected_parts[3] && app_selected_part_count(&app) == 3, "only SubAsm children selected")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 3, additive = true}), "ctrl-add BentBracket")
	testing.expect_value(t, app_selected_part_count(&app), 4)
}

@(test)
test_undo_redo_and_plyp_project_save_load :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)

	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "init headless app")
		defer app_destroy(&app)

		// 1. Load fusion_v1 -> baseline undo entry (1 B-rep blob, clean state)
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
		testing.expect_value(t, len(app.undo_stack), 1)
		testing.expect_value(t, app.undo_cursor, 0)
		testing.expect_value(t, len(app.brep_blobs), 1)
		testing.expect(t, !app_project_is_dirty(&app), "fresh baseline is clean")
		gen_initial := app_get_snapshot(&app).generation

		// 2. Vector Space edits share the SAME B-rep blob (zero B-rep re-serialization!)
		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0")
		testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {304.8, 304.8}}), "add sheet")
		testing.expect_value(t, len(app.undo_stack), 3)
		testing.expect_value(t, len(app.brep_blobs), 1)
		testing.expect(t, app_project_is_dirty(&app), "project dirty after edits")

		part_id := FLAT_ITEM_NONE
		for it in app.vector_space.items {
			if it.kind == .Part { part_id = it.id; break }
		}
		testing.expect(t, part_id != FLAT_ITEM_NONE, "part item exists")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part_id}), "select flat part")
		testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {42.0, 18.0}}), "translate flat")
		testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90.0}), "rotate flat")
		testing.expect_value(t, len(app.undo_stack), 5)
		testing.expect_value(t, app.undo_cursor, 4)
		testing.expect_value(t, len(app.brep_blobs), 1)

		// Capture SVG right before undo/redo & project save
		pre_svg, ok_svg1 := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg1, "export vector space svg")
		defer delete(pre_svg, alloc)

		// 3. Undo & Redo within same B-rep snapshot keeps snapshot.generation unchanged!
		pidx := vector_space_find_by_id(&app.vector_space, part_id)
		rot_before := app.vector_space.items[pidx].rot_deg
		testing.expect(t, math.abs(rot_before - 90.0) < 1e-6, "part rotated to 90 deg")

		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo rotate")
		testing.expect_value(t, app.undo_cursor, 3)
		testing.expect_value(t, app_get_snapshot(&app).generation, gen_initial)
		pidx = vector_space_find_by_id(&app.vector_space, part_id)
		testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "rotation undone to 0 deg")

		// Branching after Undo truncates Redo tail
		testing.expect(t, app_execute_command(&app, Cmd_Flip_Flat_Side{item_id = part_id}), "flip side branches history")
		testing.expect_value(t, len(app.undo_stack), 5)
		testing.expect(t, !app_execute_command(&app, Cmd_Redo{}), "redo unavailable after branching")

		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo flip")
		testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90.0}), "re-apply 90 deg")

		// 4. Revision update fusion_v1 -> fusion_v2 adds 2nd blob, diff active; Undo restores fusion_v1 + clears diff!
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v2"}), "update to fusion_v2")
		testing.expect_value(t, len(app.brep_blobs), 2)
		testing.expect(t, app.diff.active, "diff active on fusion_v2")

		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo revision update back to fusion_v1")
		testing.expect(t, !app.diff.active, "diff inactive after undoing fusion_v2")
		testing.expect(t, app_get_snapshot(&app).source_label == "fusion_v1", "snapshot restored to fusion_v1")

		testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo revision update to fusion_v2")
		testing.expect(t, app.diff.active, "diff active again after redo fusion_v2")
		testing.expect(t, app_get_snapshot(&app).source_label == "fusion_v2", "snapshot restored to fusion_v2")

		// Undo back to fusion_v1 so pre_svg matches saved state cleanly, then Save + Reload .plyp
		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo back to fusion_v1 state")
		plyp_path := "test_save_undo.plyp"
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_path}), "save .plyp project")
		testing.expect(t, !app_project_is_dirty(&app), "clean immediately after save")

		// Undo makes project dirty; Redo makes it clean again
		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo after save marks dirty")
		testing.expect(t, app_project_is_dirty(&app), "dirty after undo")
		testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo back to saved checkpoint")
		testing.expect(t, !app_project_is_dirty(&app), "clean again at saved checkpoint")

		// 5. Open .plyp into a brand-new App_State and verify exact parity
		app2: App_State
		testing.expect(t, app_init(&app2, true, 0, nil, nil, ".build/out", alloc), "init second app")
		defer app_destroy(&app2)
		testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_path}), "load saved .plyp")
		testing.expect(t, !app_project_is_dirty(&app2), "newly opened project is clean")
		testing.expect_value(t, len(app2.undo_stack), 1)
		testing.expect_value(t, len(app2.brep_blobs), 1)
		testing.expect(t, app_get_snapshot(&app2).source_label == "fusion_v1", "loaded project snapshot label")

		post_svg, ok_svg2 := export_vector_space_svg(&app2.vector_space, alloc)
		testing.expect(t, ok_svg2, "export svg from loaded .plyp")
		defer delete(post_svg, alloc)
		testing.expect(t, post_svg == pre_svg, "loaded .plyp produces byte-identical SVG")

		// 6. Corrupt .plyp bytes rejected cleanly with zero leaks
		bad_buf := [?]u8{'B', 'A', 'D', '!', 0, 0, 0, 0}
		bad_vs: Vector_Space_State
		vector_space_init(&bad_vs, alloc)
		defer vector_space_destroy(&bad_vs)
		bad_ver: Version_Store
		version_store_init(&bad_ver, alloc)
		defer version_store_destroy(&bad_ver)
		_, ok_bad := plyp_parse_and_unpack(bad_buf[:], &bad_vs, &bad_ver, alloc)
		testing.expect(t, !ok_bad, "reject corrupt plyp")
		_ = os.remove(app_resolve_out_path(&app, plyp_path))
	}
	free_all(context.temp_allocator)
}

@(test)
test_golden_lay_flattable_parts_plyp :: proc(t: ^testing.T) {
	plyp_path := "tests/golden/lay-flattable-parts.plyp"
	if !os.exists(plyp_path) {
		return
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)

	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "init headless app")
		defer app_destroy(&app)

		testing.expect(t, app_execute_command(&app, Cmd_Load_Project{path = plyp_path}), "load lay-flattable-parts.plyp")
		testing.expect(t, app_execute_command(&app, Cmd_Isolate_Unlaid{}), "isolate unlaid parts")
		testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select all visible 3D parts")
		if app_selected_part_count(&app) > 0 {
			testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat remaining parts without rejection")
			testing.expect(t, !app.flat_prompt.active, "no non-flat confirmation prompt")
			testing.expect_value(t, app.flat_prompt.invalid_count, 0)
			testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "re-check visible 3D parts")
		}
		testing.expect(t, vector_space_count_kind(&app.vector_space, .Part) >= 164, "at least 164 laid flat parts")
		testing.expect_value(t, app_selected_part_count(&app), 0)

		svg_txt, ok_svg := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg && len(svg_txt) > 0, "export valid SVG after laying flat")
		if ok_svg {
			testing.expect(t, strings.contains(svg_txt, "<svg") && strings.contains(svg_txt, "</svg>"), "valid SVG tags")
			delete(svg_txt, alloc)
		}
	}
	free_all(context.temp_allocator)
}

test_build_single_comp_plate :: proc(
	tok, name: string,
	w, h, t, hole_r: f64,
	hole_off: Vec2_f64,
	qty: u32,
	alloc: mem.Allocator,
	with_assembly := false,
) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)
	to, tl := brep_builder_add_string(&b, tok)
	no, nl := brep_builder_add_string(&b, name)
	append(&b.components, BRP0_Component{
		token_offset = to, token_len = tl,
		name_offset = no, name_len = nl,
		flat_body_id = max(u32),
		visible_qty = qty,
		flags = BRP0_COMP_FLAG_LEAF,
	})
	nno, nnl := brep_builder_add_string(&b, fmt.tprintf("%s:1", name))
	append(&b.nodes, BRP0_Node{
		parent_node = max(u32),
		component_idx = 0,
		display_body_id = 0,
		name_offset = nno,
		name_len = nnl,
		depth = 0,
		flags = BRP0_NODE_FLAG_LEAF,
	})
	bid := brep_append_plate_geom_only(&b, name, {0, 0, 0}, w, h, t, hole_r, hole_off, 10.0, 0, 0, BRP0_BODY_FLAG_SOLID)
	b.components[0].flat_body_id = bid
	if with_assembly {
		at, al := brep_builder_add_string(&b, "tok:subasm")
		an, nl_asm := brep_builder_add_string(&b, "SubAsm")
		append(&b.components, BRP0_Component{token_offset = at, token_len = al, name_offset = an, name_len = nl_asm, visible_qty = 1, flat_body_id = max(u32)})
		child := b.nodes[0]
		child.parent_node = 0
		child.depth = 1
		b.nodes[0] = BRP0_Node{component_idx = 1, parent_node = max(u32), display_body_id = max(u32), name_offset = an, name_len = nl_asm}
		append(&b.nodes, child)
		b.bodies[bid].node_idx = 1
	}
	return brep_builder_serialize(&b, alloc)
}

test_rigid_transform_brp0 :: proc(raw_src: []u8, axis_in: Vec3_f64, angle_rad: f64, translate: Vec3_f64, alloc: mem.Allocator) -> []u8 {
	out := slice.clone(raw_src, alloc)
	m, err := brep_load_from_bytes(out)
	if err != .None { return out }

	ax, ok_ax := normalize64(axis_in)
	if !ok_ax { ax = {0, 0, 1} }
	c := math.cos(angle_rad)
	s := math.sin(angle_rad)
	rot_dir :: proc(v, k: Vec3_f64, c, s: f64) -> Vec3_f64 {
		return v * c + cross64(k, v) * s + k * (dot64(k, v) * (1.0 - c))
	}
	rot_pt :: proc(p, k: Vec3_f64, c, s: f64, tr: Vec3_f64) -> Vec3_f64 {
		return rot_dir(p, k, c, s) + tr
	}

	for &f in m.faces {
		f.origin = rot_pt(f.origin, ax, c, s, translate)
		f.normal = rot_dir(f.normal, ax, c, s)
		f.u_axis = rot_dir(f.u_axis, ax, c, s)
		f.v_axis = rot_dir(f.v_axis, ax, c, s)
	}
	for &e in m.edges {
		switch Curve_Type(e.curve_type) {
		case .Line:
			e.p0 = rot_pt(e.p0, ax, c, s, translate)
			e.p1 = rot_pt(e.p1, ax, c, s, translate)
		case .Circle, .Arc, .Ellipse:
			e.p0 = rot_pt(e.p0, ax, c, s, translate)
			e.p1 = rot_dir(e.p1, ax, c, s)
			e.p2 = rot_dir(e.p2, ax, c, s)
		case .Nurbs:
		}
	}
	for &nc in m.nurbs_ctrls {
		nc.pos = rot_pt(nc.pos, ax, c, s, translate)
	}
	for &v in m.mesh_verts {
		p := rot_pt({f64(v.pos[0]), f64(v.pos[1]), f64(v.pos[2])}, ax, c, s, translate)
		n := rot_dir({f64(v.normal[0]), f64(v.normal[1]), f64(v.normal[2])}, ax, c, s)
		v.pos = {f32(p.x), f32(p.y), f32(p.z)}
		v.normal = {f32(n.x), f32(n.y), f32(n.z)}
	}
	for &b in m.bodies {
		corners := [8]Vec3_f64{
			{b.bbox_min[0], b.bbox_min[1], b.bbox_min[2]},
			{b.bbox_max[0], b.bbox_min[1], b.bbox_min[2]},
			{b.bbox_min[0], b.bbox_max[1], b.bbox_min[2]},
			{b.bbox_max[0], b.bbox_max[1], b.bbox_min[2]},
			{b.bbox_min[0], b.bbox_min[1], b.bbox_max[2]},
			{b.bbox_max[0], b.bbox_min[1], b.bbox_max[2]},
			{b.bbox_min[0], b.bbox_max[1], b.bbox_max[2]},
			{b.bbox_max[0], b.bbox_max[1], b.bbox_max[2]},
		}
		mn := Vec3_f64{1e30, 1e30, 1e30}
		mx := Vec3_f64{-1e30, -1e30, -1e30}
		for pt in corners {
			rp := rot_pt(pt, ax, c, s, translate)
			mn = {min(mn.x, rp.x), min(mn.y, rp.y), min(mn.z, rp.z)}
			mx = {max(mx.x, rp.x), max(mx.y, rp.y), max(mx.z, rp.z)}
		}
		b.bbox_min = mn
		b.bbox_max = mx
	}
	return out
}

@(test)
test_rigid_invariant_diff_move_rotate_vs_geometry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	base_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 140.0, 90.0, 18.0, 14.0, {0, 0}, 1, alloc); defer delete(base_raw, alloc)
	moved_raw := test_rigid_transform_brp0(base_raw, {0, 0, 1}, 0.0, {500.0, -230.0, 85.0}, alloc); defer delete(moved_raw, alloc)
	rot_raw := test_rigid_transform_brp0(base_raw, {1, 2, 3}, 37.0 * math.PI / 180.0, {120.0, 45.0, -60.0}, alloc); defer delete(rot_raw, alloc)
	hole_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 140.0, 90.0, 18.0, 14.0, {20.0, 0.0}, 1, alloc); defer delete(hole_raw, alloc)
	thick_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 155.0, 90.0, 12.0, 14.0, {0, 0}, 1, alloc); defer delete(thick_raw, alloc)

	s_base, e1 := snapshot_create_from_bytes(base_raw, 1, "base", nil, alloc); testing.expect(t, e1 == .None, "base snap"); defer snapshot_destroy(s_base, alloc)
	s_moved, e2 := snapshot_create_from_bytes(moved_raw, 2, "moved", nil, alloc); testing.expect(t, e2 == .None, "moved snap"); defer snapshot_destroy(s_moved, alloc)
	s_rot, e3 := snapshot_create_from_bytes(rot_raw, 3, "rot", nil, alloc); testing.expect(t, e3 == .None, "rot snap"); defer snapshot_destroy(s_rot, alloc)
	s_hole, e4 := snapshot_create_from_bytes(hole_raw, 4, "hole", nil, alloc); testing.expect(t, e4 == .None, "hole snap"); defer snapshot_destroy(s_hole, alloc)
	s_thick, e5 := snapshot_create_from_bytes(thick_raw, 5, "thick", nil, alloc); testing.expect(t, e5 == .None, "thick snap"); defer snapshot_destroy(s_thick, alloc)

	// 1. Pure 3D translation -> ZERO diff
	d_move := diff_compute(s_base, s_moved, nil, alloc); defer diff_destroy(&d_move)
	testing.expect(t, !d_move.active && len(d_move.changes) == 0, "pure 3D translation produces zero diff")

	// 2. Arbitrary 3D rotation + translation -> ZERO diff
	d_rot := diff_compute(s_base, s_rot, nil, alloc); defer diff_destroy(&d_rot)
	testing.expect(t, !d_rot.active && len(d_rot.changes) == 0, "3D rotation + translation produces zero diff")

	// A different planar parameter frame is not a physical dimension change.
	for &face in s_moved.model.faces {
		if Surface_Type(face.surface_type) != .Plane { continue }
		u, v := face.u_axis, face.v_axis
		face.u_axis = (u+v)*math.sqrt(f64(0.5))
		face.v_axis = (v-u)*math.sqrt(f64(0.5))
	}
	d_frame := diff_compute(s_base,s_moved,nil,alloc)
	defer diff_destroy(&d_frame)
	testing.expect(t,!d_frame.active,"rotating only the face basis leaves geometry unchanged")

	// 3. Shifted hole inside identical outer plate -> detected via feature centroid invariant!
	d_hole := diff_compute(s_base, s_hole, nil, alloc); defer diff_destroy(&d_hole)
	testing.expect(t, d_hole.active && len(d_hole.changes) == 1, "shifted hole triggers Geometry_Changed")
	testing.expect_value(t, d_hole.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect(t, .Features in d_hole.changes[0].reasons, "shifted hole flags Features")

	// 4. Thickness & width change -> detected with accurate local deltas
	d_thick := diff_compute(s_base, s_thick, nil, alloc); defer diff_destroy(&d_thick)
	testing.expect(t, d_thick.active && len(d_thick.changes) == 1, "thickness+width triggers Geometry_Changed")
	testing.expect_value(t, d_thick.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect(t, .Dimensions in d_thick.changes[0].reasons, "flags Dimensions")
	testing.expect(t, math.abs(d_thick.changes[0].delta_w_mm - 15.0) < 1e-3, "delta_w_mm == +15")
	testing.expect(t, math.abs(d_thick.changes[0].delta_t_mm + 6.0) < 1e-3, "delta_t_mm == -6")
}

@(test)
test_diff_ignores_curved_face_mesh_area :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	base_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 140.0, 90.0, 18.0, 14.0, {0, 0}, 1, alloc); defer delete(base_raw, alloc)

	// Same B-rep re-sent with a different Fusion display-mesh resolution: curved face areas (summed from
	// the mesh by the exporter) shift by a few percent while every analytic edge and loop is identical.
	remesh_raw := slice.clone(base_raw, alloc); defer delete(remesh_raw, alloc)
	m, lerr := brep_load_from_bytes(remesh_raw)
	testing.expect(t, lerr == .None, "load remeshed copy")
	curved := 0
	for &f in m.faces {
		if Surface_Type(f.surface_type) != .Plane {
			f.area *= 1.03
			curved += 1
		}
	}
	testing.expect(t, curved > 0, "sample plate has curved faces")

	s_base, e1 := snapshot_create_from_bytes(base_raw, 1, "base", nil, alloc); testing.expect(t, e1 == .None, "base snap"); defer snapshot_destroy(s_base, alloc)
	s_remesh, e2 := snapshot_create_from_bytes(remesh_raw, 2, "remesh", nil, alloc); testing.expect(t, e2 == .None, "remesh snap"); defer snapshot_destroy(s_remesh, alloc)

	d := diff_compute(s_base, s_remesh, nil, alloc); defer diff_destroy(&d)
	testing.expect(t, !d.active && len(d.changes) == 0, "re-meshed curved faces on unchanged geometry produce zero diff")
}

@(test)
test_diff_conflict_resolution_relink_qty_and_undo :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	// 1. cabinet_v1 -> lay flat SidePanel_L (0) + BackBrace (2) + label on BackBrace -> reload cabinet_v2
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "select 2")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0 & 2")

	bb_idx := vector_space_find_by_body(&app.vector_space, 2)
	sp_idx := vector_space_find_by_body(&app.vector_space, 0)
	bb_id := app.vector_space.items[bb_idx].id
	sp_id := app.vector_space.items[sp_idx].id
	bb_pos := Vec2_f64{180.0, 210.0}
	app.vector_space.items[bb_idx].pos_mm = bb_pos
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = bb_id}), "select BackBrace flat")
	testing.expect(t, app_execute_command(&app, Cmd_Add_Label{parent_id = bb_id, text_height_mm = 8.0}), "add label to BackBrace")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)

	insp_pid_before, _, has_insp_before := panel_find_view(app.panels, .Inspector)
	testing.expect(t, has_insp_before, "Inspector pane present before diff")

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v2"}), "load cabinet_v2")
	testing.expect(t, app.diff.active, "diff active")

	// Diff Solver auto-opens inside Inspector pane, selects it, and focuses that pane
	ds_pid, ds_ti, has_ds := panel_find_view(app.panels, .Diff_Inspector)
	testing.expect(t, has_ds, "Diff Solver tab auto-opened")
	testing.expect_value(t, ds_pid, insp_pid_before)
	testing.expect_value(t, app.panels.focused, ds_pid)
	testing.expect_value(t, app.panels.nodes[ds_pid].selected_tab, ds_ti)
	testing.expect_value(t, app.diff.missing_count, 1)
	testing.expect_value(t, app.diff.modified_count, 1)
	testing.expect_value(t, app.diff.added_count, 1)
	// Sorted by priority: [0]=Missing_Part(BackBrace), [1]=Geometry_Changed(SidePanel_L), [2]=Added_Part(MiddleDivider)
	testing.expect_value(t, app.diff.changes[0].conflict, Diff_Conflict_Kind.Missing_Part)
	testing.expect_value(t, app.diff.changes[1].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect_value(t, app.diff.changes[2].conflict, Diff_Conflict_Kind.Added_Part)

	// SidePanel_L keeps original geometry until resolved & stages new geometry in pending_proj
	sp_cur := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sp_id)]
	testing.expect(t, flat_item_has_pending_proj(sp_cur), "SidePanel_L has pending_proj")
	sp_old_w := flat_item_local_size_mm(&app.vector_space, sp_cur).x
	testing.expect(t, math.abs(sp_old_w - 140.0) < 1e-3, "old SidePanel_L proj stays 140mm until accepted")

	// The pending panel extends 18 mm beyond the old profile.
	vr_pick := Rect{0, 0, 2048, 1024}
	extension := vector_mm_to_screen(&app.vector_space, vr_pick, sp_cur.pos_mm + Vec2_f64{150, 30})
	testing.expect_value(t, app_pick_vector_item(&app.vector_space, vr_pick, extension, true, .New_Only), sp_id)
	testing.expect_value(t, app_pick_vector_item(&app.vector_space, vr_pick, extension, true, .Old_Only), FLAT_ITEM_NONE)

	// 1a. Delete_Vector on Missing_Part cascades its attached label, Undo restores both
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Delete_Vector{change_idx = 0}), "delete BackBrace vector")
	testing.expect(t, vector_space_find_by_id(&app.vector_space, bb_id) < 0, "BackBrace removed")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo delete vector")
	testing.expect(t, vector_space_find_by_id(&app.vector_space, bb_id) >= 0, "BackBrace restored by undo")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)
	testing.expect_value(t, app.diff.changes[0].resolution, Diff_Resolution.Pending)

	// 1b. Keep_Detached marks item detached, Undo restores Pending
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Keep_Detached{change_idx = 0}), "keep detached")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)].detached, "detached flag set")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo detach")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)].detached, "detached cleared by undo")

	// 1c. Re-link BackBrace -> MiddleDivider (body 2 in v2): preserves placement & labels, auto-resolves Added_Part
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Relink{change_idx = 0, target_comp_idx = max(u32), target_body_id = 2}), "relink BackBrace -> MiddleDivider")
	testing.expect_value(t, app.diff.changes[2].resolution, Diff_Resolution.Relinked)
	testing.expect_value(t, app.diff.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect_value(t, app.diff.changes[0].resolution, Diff_Resolution.Pending)
	relinked_it := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)]
	testing.expect_value(t, flat_item_name(&app.vector_space, relinked_it), "MiddleDivider")
	testing.expect(t, flat_item_has_pending_proj(relinked_it), "relinked item stages MiddleDivider shape")
	testing.expect(t, math.abs(relinked_it.pos_mm.x - bb_pos.x) < 1e-6 && math.abs(relinked_it.pos_mm.y - bb_pos.y) < 1e-6, "placement preserved across relink")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Accept{change_idx = 0}), "accept relinked shape")
	testing.expect(t, !flat_item_has_pending_proj(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)]), "pending swapped on accept")

	// 1d. Keep_Old on SidePanel_L keeps 140mm vector; Undo brings pending back; Accept updates to 158mm
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Keep_Old{change_idx = 1}), "keep old SidePanel_L")
	sp_kept := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sp_id)]
	testing.expect(t, !flat_item_has_pending_proj(sp_kept) && math.abs(flat_item_local_size_mm(&app.vector_space, sp_kept).x - 140.0) < 1e-3, "kept old 140mm")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo keep_old")
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Accept{change_idx = 1}), "accept SidePanel_L")
	sp_acc := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sp_id)]
	testing.expect(t, !flat_item_has_pending_proj(sp_acc) && math.abs(flat_item_local_size_mm(&app.vector_space, sp_acc).x - 158.0) < 1e-3, "accepted new 158mm")
	testing.expect_value(t, app.diff.unresolved_count, 0)

	// Undo & Redo replay cleanly
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo accept SidePanel_L")
	testing.expect_value(t, app.diff.unresolved_count, 1)
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo accept SidePanel_L")
	testing.expect_value(t, app.diff.unresolved_count, 0)

	// Accept Diff closes auto-opened Diff Solver tab and returns pane to Inspector
	testing.expect(t, app_execute_command(&app, Cmd_Accept_Diff{}), "accept diff closes auto Diff Solver")
	_, _, still_ds := panel_find_view(app.panels, .Diff_Inspector)
	testing.expect(t, !still_ds, "auto-opened Diff Solver closed after Accept Diff")
	testing.expect_value(t, app.panels.nodes[insp_pid_before].tabs[app.panels.nodes[insp_pid_before].selected_tab].kind, View_Kind.Inspector)

	// A visible-only Fusion export must replace only the matching occurrence.
	partial: App_State
	testing.expect(t, app_init(&partial, true, 0, nil, nil, ".build/out", alloc))
	defer app_destroy(&partial)
	testing.expect(t, app_execute_command(&partial, Cmd_Load_Sample{name = "fusion_v1"}))
	patch := test_build_single_comp_plate("tok:panel_eng", "Panel_Engraved", 160, 90, 18, 10, {0, 0}, 1, context.temp_allocator)
	testing.expect(t, app_execute_command(&partial, Cmd_Ingest_Buffer{data = patch, source_label = "fusion_v1"}))
	merged := app_get_snapshot(&partial)
	testing.expect_value(t, len(merged.model.nodes), 6)
	testing.expect_value(t, partial.diff.removed_count, 0)
	testing.expect_value(t, partial.diff.modified_count, 1)
	testing.expect_value(t, brep_node_name(&merged.model, 4), "BentBracket:1")
	testing.expect(t, app_execute_command(&partial, Cmd_Reject_Update{}))
	testing.expect_value(t, len(app_get_snapshot(&partial).model.nodes), 6)
	testing.expect(t, !partial.diff.active)

	unknown := test_build_single_comp_plate("tok:new", "New", 120, 90, 18, 0, {0, 0}, 1, context.temp_allocator)
	testing.expect(t, app_execute_command(&partial, Cmd_Ingest_Buffer{data = unknown, source_label = "fusion_v1"}))
	testing.expect(t, partial.pending_update != nil)
	testing.expect(t, app_execute_command(&partial, Cmd_Target_Update{node_idx = -2}))
	testing.expect(t, app_execute_command(&partial, Cmd_Ingest_Buffer{data = unknown, source_label = "fusion_v1"}))
	testing.expect(t, app_execute_command(&partial, Cmd_Target_Update{node_idx = 1}))
	testing.expect_value(t, brep_node_name(&app_get_snapshot(&partial).model, 1), "New:1")
	testing.expect(t, app_execute_command(&partial, Cmd_Reject_Update{}))
	testing.expect_value(t, len(app_get_snapshot(&partial).model.nodes), 6)

	// 2. Quantity changed conflict (identical geometry, qty 2 -> 3) must prompt in conflict queue!
	q1_raw := test_build_single_comp_plate("tok:qtypart", "QtyPlate", 120.0, 80.0, 18.0, 8.0, {0, 0}, 2, context.temp_allocator)
	q2_raw := test_build_single_comp_plate("tok:qtypart", "QtyPlate", 120.0, 80.0, 18.0, 8.0, {0, 0}, 3, context.temp_allocator)

	app_q: App_State
	testing.expect(t, app_init(&app_q, true, 0, nil, nil, ".build/out", alloc), "app_q init")
	defer app_destroy(&app_q)
	testing.expect(t, app_execute_command(&app_q, Cmd_Ingest_Buffer{data = q1_raw, source_label = "design"}), "ingest q1")
	testing.expect(t, app_execute_command(&app_q, Cmd_Select_Part{body_id = 0}), "select q1")
	testing.expect(t, app_execute_command(&app_q, Cmd_Send_Flat{}), "send q1 flat")
	q_item_idx := vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")
	testing.expect_value(t, app_q.vector_space.items[q_item_idx].qty, u32(2))

	rotated_token := test_build_single_comp_plate("tok:replacement", "QtyPlate", 120.0, 80.0, 18.0, 8.0, {0, 0}, 2, context.temp_allocator)
	testing.expect(t, app_execute_command(&app_q, Cmd_Ingest_Buffer{data = rotated_token, source_label = "design"}))
	testing.expect_value(t, len(app_q.diff.changes), 0)
	testing.expect_value(t, vector_space_find_by_token(&app_q.vector_space, "tok:replacement"), q_item_idx)
	testing.expect(t, app_execute_command(&app_q, Cmd_Reject_Update{}))
	testing.expect_value(t, vector_space_find_by_token(&app_q.vector_space, "tok:qtypart"), q_item_idx)

	testing.expect(t, app_execute_command(&app_q, Cmd_Ingest_Buffer{data = q2_raw, source_label = "design"}), "ingest q2")
	testing.expect(t, app_q.diff.active, "qty diff active")
	testing.expect_value(t, app_q.diff.qty_changed_count, 1)
	testing.expect_value(t, len(app_q.diff.changes), 1)
	testing.expect_value(t, app_q.diff.changes[0].conflict, Diff_Conflict_Kind.Qty_Changed)
	testing.expect_value(t, app_q.diff.changes[0].old_qty, u32(2))
	testing.expect_value(t, app_q.diff.changes[0].new_qty, u32(3))
	// Quantity NOT silently overwritten before user resolution
	testing.expect_value(t, app_q.vector_space.items[vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")].qty, u32(2))

	// Keep old qty vs Undo + Accept new qty
	testing.expect(t, app_execute_command(&app_q, Cmd_Resolve_Diff_Keep_Old{change_idx = 0}), "keep qty 2")
	testing.expect_value(t, app_q.vector_space.items[vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")].qty, u32(2))
	testing.expect(t, app_execute_command(&app_q, Cmd_Undo{}), "undo keep qty")
	testing.expect(t, app_execute_command(&app_q, Cmd_Resolve_Diff_Accept{change_idx = 0}), "accept qty 3")
	testing.expect_value(t, app_q.vector_space.items[vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")].qty, u32(3))
	testing.expect_value(t, app_q.diff.unresolved_count, 0)
}

@(test)
test_visibility_hide_show_visual_mode_and_shortcuts :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0}), "select SidePanel_L")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0")

	// 1. Sent flat body 0 is hidden; body 1 & 2 remain visible
	testing.expect(t, app_is_body_hidden_in_design(&app, 0), "laid body 0 hidden after send")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 1), "body 1 visible")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 2), "body 2 visible")

	// 2. Press 'Y' on selected body 1 -> hides body 1; press 'Y' with nothing selected -> shows all
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1}), "select body 1")
	in_y := UI_Input{key_count = 1}
	in_y.keys[0] = UI_Key_Event{vk = 'Y'}
	app_process_keyboard(&app, in_y)
	_ = app_drain_commands(&app)
	testing.expect(t, app_is_body_hidden_in_design(&app, 1), "Y hides selected body 1")
	testing.expect_value(t, app_selected_part_count(&app), 0)

	app_process_keyboard(&app, in_y)
	_ = app_drain_commands(&app)
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0) && !app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "Y with empty selection shows all")

	// 3. Visual mode chords: 've' isolate selection, 'vd' isolate laid, 'vf' isolate unlaid, 'va' show all
	send_key :: proc(app: ^App_State, vk: u32) {
		inp := UI_Input{key_count = 1}
		inp.keys[0] = UI_Key_Event{vk = vk}
		app_process_keyboard(app, inp)
		_ = app_drain_commands(app)
	}

	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 2})
	send_key(&app, 'V')
	testing.expect(t, app.visual_mode, "V enters visual mode")
	send_key(&app, 'E')
	testing.expect(t, !app.visual_mode, "ve exits visual mode")
	testing.expect(t, app_is_body_hidden_in_design(&app, 0) && app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "ve isolates body 2")

	send_key(&app, 'V')
	send_key(&app, 'D')
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0) && app_is_body_hidden_in_design(&app, 1) && app_is_body_hidden_in_design(&app, 2), "vd isolates laid body 0")

	send_key(&app, 'V')
	send_key(&app, 'F')
	testing.expect(t, app_is_body_hidden_in_design(&app, 0) && !app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "vf isolates unlaid bodies")

	send_key(&app, 'V')
	send_key(&app, 'A')
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0) && !app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "va shows all bodies")

	// Already-laid body 0 sent flat again must NOT become hidden
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0}), "select already-laid body 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "re-send flat body 0")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0), "already-laid body 0 stays visible after Send_Flat")

	// 4. PLYS v3 roundtrip preserves hidden_parts
	_ = app_execute_command(&app, Cmd_Isolate_Unlaid{})
	plyp_path := "test_v3_hidden.plyp"
	testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_path}), "save plyp v3")
	app2: App_State
	testing.expect(t, app_init(&app2, true, 0, nil, nil, ".build/out", alloc), "app2 init")
	defer app_destroy(&app2)
	testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_path}), "load plyp v3")
	testing.expect(t, app_is_body_hidden_in_design(&app2, 0) && !app_is_body_hidden_in_design(&app2, 1), "hidden_parts preserved across PLYS v3 save/load")
	_ = os.remove(app_resolve_out_path(&app, plyp_path))
}

@(test)
test_outliner_default_collapsed_and_collapse_all :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	// Node 0 is SubAsm:1 (non-leaf) -> collapsed by default; node 1 is Panel_Engraved:1 (leaf) -> not collapsed
	testing.expect(t, app.outliner_collapsed[0], "non-leaf assembly collapsed by default")
	testing.expect(t, !app.outliner_collapsed[1], "leaf node not collapsed")

	// Expand node 0, then run Cmd_Collapse_All_Child_Nodes -> re-collapses node 0
	app.outliner_collapsed[0] = false
	testing.expect(t, app_execute_command(&app, Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)}), "collapse all child nodes")
	testing.expect(t, app.outliner_collapsed[0], "non-leaf assembly collapsed after Cmd_Collapse_All_Child_Nodes")
}

@(test)
test_hierarchy_and_radius_selection :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, app.ui.has_design_rect, "design rect ready")

	// 1. Select Rib:1 (body 1, inside SubAsm:1) and hold W + scroll in Design Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1}), "select Rib:1")
	dr_center := rect_center(app.ui.design_rect)
	cam_dist_before := app.camera.distance

	// Wheel up inside Design Space with W held -> expands to SubAsm:1 (bodies 0, 1, 2) without zooming camera
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 3)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1] && app.selected_parts[2] && !app.selected_parts[3], "expanded to SubAsm:1")
	testing.expect(t, math.abs(app.camera.distance - cam_dist_before) < 1e-4, "W+wheel did not zoom camera")

	// Wheel up again -> expands to root (all 5 bodies)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 5)

	// Wheel down -> shrinks back to SubAsm:1 (3 bodies), then back to Rib:1 (1 body)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = -1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 3)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = -1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)
	testing.expect(t, app.selected_parts[1], "shrunk back to original Rib:1")

	// 2. Outside Design Space (Vector Space), W + wheel must NOT trigger hierarchy select
	vr_center := rect_center(app.ui.vector_rect)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// Release W -> clears w_select
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, w_held = false})
	testing.expect(t, !app.w_select.active, "releasing W exits w_select")

	// 3. W + R enters radius selection mode around center of original selection; wheel adjusts radius
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0}), "select body 0")
	in_r := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, w_held = true, key_count = 1}
	in_r.keys[0] = UI_Key_Event{vk = 'R'}
	app_gui_frame(&app, in_r)
	testing.expect(t, app.w_select.active && app.w_select.radius_mode, "W+R activates radius mode")
	r_init := app.w_select.radius_mm

	for _ in 0 ..< 8 {
		app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = 1.0, w_held = true})
	}
	testing.expect(t, app.w_select.radius_mm > r_init, "wheel up grows selection radius")
	testing.expect(t, app_selected_part_count(&app) > 1, "large radius selects nearby parts")

	for _ in 0 ..< 16 {
		app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = -1.0, w_held = true})
	}
	testing.expect(t, app.selected_parts[0], "origin body stays inside small radius")
}

@(test)
test_bom_hover_press_and_frame :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}))
	testing.expect(t, app_execute_command(&app, Cmd_Select_Node{node_idx = 0}))
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}))
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}))
	testing.expect(t, app_execute_command(&app, Cmd_Open_View{panel_id = app.panels.focused, view_kind = .BOM}))
	pid, _, found := panel_find_view(app.panels, .BOM)
	testing.expect(t, found)
	input := UI_Input{viewport_w = 1440, viewport_h = 820, dt = 0.016}
	app_build_ui(&app, input, nil)
	row := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("bom_row_%d_3", pid)))
	input.mouse_pos = {row.rect.x0+8, row.rect.y0+8}
	app_build_ui(&app, input, nil)
	testing.expect(t, app.bom_hover == 3 && app_selected_part_count(&app) == 0)
	rp := app_build_render_params(&app, nil, nil)
	for bi in 1 ..= 2 {
		testing.expect(t, rp.curr_body_flags[bi] & BODY_FLAG_HOVERED != 0)
	}
	input.mouse_left, input.mouse_left_dn = true, true
	app_build_ui(&app, input, nil)
	_ = app_drain_commands(&app)
	testing.expect(t, app_selected_part_count(&app) == 2)
	vs := &app.vector_space
	testing.expect(t, vector_space_selected_count(vs) == 1)
	testing.expect(t, app_execute_command(&app, Cmd_Frame_Selection{arrange = true}))
	vr := app_vector_rect_or_default(&app)
	for &it in vs.items {
		if !it.selected { continue }
		b, ok := flat_item_world_bbox_mm(vs, &it)
		testing.expect(t, ok && it.source_comp_idx == 2)
		testing.expect(t, rect_contains(vr, vector_mm_to_screen(vs, vr, b.min)))
		testing.expect(t, rect_contains(vr, vector_mm_to_screen(vs, vr, b.max)))
	}
	model := &app_get_snapshot(&app).model
	rows := parts_list_rows(&app, model)
	testing.expect_value(t, len(rows), 4)
	for row in rows { testing.expect(t, row.component != 0) }
	testing.expect(t, rows[0].component == 2 && rows[0].missing == 2)
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {-450, 30}}))
	rows = parts_list_rows(&app, model)
	testing.expect(t, rows[1].component == 2 && rows[1].id_item > 0 && vs.items[rows[1].id_item-1].computed_id == "A1" && rows[1].missing == 1)
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {-50, 0}}))
	rows = parts_list_rows(&app, model)
	testing.expect(t, rows[0].component == 2 && rows[0].missing == 2, "Overhang does not count")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {50, 0}}))
	for copies in 2 ..= 3 {
		testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{}))
		rows = parts_list_rows(&app, model)
		testing.expect(t, rows[3].component == 2 && rows[3].missing == 2-copies)
	}
}

@(test)
test_outliner_collapsible_sections_and_clean_ui :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0")

	click_pt :: proc(app: ^App_State, pt: Vec2) {
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, mouse_left = true, mouse_left_dn = true}, nil)
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, mouse_left_up = true}, nil)
		_ = app_drain_commands(app)
	}

	has_active_box :: proc(ui: ^UI_State, key_str: string) -> bool {
		key := fnv64a_str(key_str)
		slot := key & (UI_BOX_TABLE_SIZE - 1)
		for cur := ui.box_table[slot]; cur != nil; cur = cur.hash_next {
			if cur.key == key {
				return cur.last_frame_index == ui.frame_index
			}
		}
		return false
	}

	out_pid, _, found_out := panel_find_view(app.panels, .Outliner)
	testing.expect(t, found_out, "Outliner panel exists")

	n0_key := fmt.tprintf("out_n_%d_0", out_pid)
	v1_key := fmt.tprintf("out_v_%d_1", out_pid)

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, has_active_box(&app.ui, n0_key), "Design Space node 0 visible initially")
	testing.expect(t, has_active_box(&app.ui, v1_key), "Vector Space item 1 visible initially")

	// Right-side badge keys must NOT be emitted
	testing.expect(t, !has_active_box(&app.ui, fmt.tprintf("out_fl_%d_0", out_pid)), "out_fl badge removed")
	testing.expect(t, !has_active_box(&app.ui, fmt.tprintf("out_vbg_%d_1", out_pid)), "out_vbg badge removed")

	// Select part 1, click DESIGN SPACE header -> collapses Design Space WITHOUT clearing selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "select part 1")
	testing.expect_value(t, app_selected_part_count(&app), 1)
	ds_hdr := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_3d_hdr_%d", out_pid)))
	click_pt(&app, rect_center(ds_hdr.rect))
	testing.expect(t, app.outliner_design_collapsed, "Design Space collapsed on header click")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, !has_active_box(&app.ui, n0_key), "Design Space nodes hidden when collapsed")
	testing.expect(t, has_active_box(&app.ui, v1_key), "Vector Space items remain visible")

	// Click VECTOR SPACE header -> collapses Vector Space
	vs_hdr := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_vs_hdr_%d", out_pid)))
	click_pt(&app, rect_center(vs_hdr.rect))
	testing.expect(t, app.outliner_vector_collapsed, "Vector Space collapsed on header click")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, !has_active_box(&app.ui, v1_key), "Vector Space items hidden when collapsed")

	// Pane search matches still show even while sections are collapsed
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = out_pid})
	ui_text_input_set(&app.panels.nodes[out_pid].search_input, "SidePanel_L")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, has_active_box(&app.ui, n0_key), "search matches show while Design Space collapsed")
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = out_pid})

	// Click both headers again -> both expand
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	ds_hdr = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_3d_hdr_%d", out_pid)))
	click_pt(&app, rect_center(ds_hdr.rect))
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vs_hdr = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_vs_hdr_%d", out_pid)))
	click_pt(&app, rect_center(vs_hdr.rect))
	testing.expect(t, !app.outliner_design_collapsed && !app.outliner_vector_collapsed, "both sections expanded again")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, has_active_box(&app.ui, n0_key), "Design Space node 0 visible after expand")
	testing.expect(t, has_active_box(&app.ui, v1_key), "Vector Space item 1 visible after expand")
}

@(test)
test_vector_align_mode_and_center_submode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "select part 1")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	p0 := vector_space_find_by_body(&app.vector_space, 0)
	p1 := vector_space_find_by_body(&app.vector_space, 1)
	testing.expect(t, p0 >= 0 && p1 >= 0, "both parts in vector space")
	id0 := app.vector_space.items[p0].id
	id1 := app.vector_space.items[p1].id

	// Position parts distinctly and rotate part 1 by 90 deg to test exact rotated bbox alignment
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {20, 30}, rot_deg = 0}), "set p0")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id1, pos_mm = {150, 90}, rot_deg = 90}), "set p1")

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select flat 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id1, additive = true}), "select flat 1")

	ref_before, ok_ref := alignment_reference(&app)
	testing.expect(t, ok_ref, "has multi-item align target")

	// Verify all 6 Align_Mode variants via Cmd_Align_Selected_Flats
	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Left}), "align left")
	b0, _ := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.min.x - ref_before.min.x) < 1e-5 && math.abs(b1.min.x - ref_before.min.x) < 1e-5, "Left edges match ref min.x")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Right}), "align right")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.max.x - b1.max.x) < 1e-5, "Right edges match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Top}), "align top")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.min.y - b1.min.y) < 1e-5, "Top edges match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Bottom}), "align bottom")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.max.y - b1.max.y) < 1e-5, "Bottom edges match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Center_H}), "align center_h")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs((b0.min.y + b0.max.y) * 0.5 - (b1.min.y + b1.max.y) * 0.5) < 1e-5, "Center_H Y centers match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Center_V}), "align center_v")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs((b0.min.x + b0.max.x) * 0.5 - (b1.min.x + b1.max.x) * 0.5) < 1e-5, "Center_V X centers match")

	// Single-Part alignment against host Sheet A
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select single part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Left}), "align single part left to sheet")
	sb, _ := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[0])
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	testing.expect(t, math.abs(b0.min.x - sb.min.x) < 1e-5, "single part aligned to Sheet A left edge")

	// Interactive Hold-'A' / 'A+E' test via app_gui_frame
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {35, 40}, rot_deg = 0}), "reset p0")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id1, pos_mm = {160, 120}, rot_deg = 0}), "reset p1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "sel p0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id1, additive = true}), "sel p1")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr_center := rect_center(app.ui.vector_rect)

	// Press and hold A at initiation point -> inside deadzone -> Align_Mode.None
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, a_held = true})
	testing.expect(t, app.vec_align.active && app.vec_align.mode == .None, "A enters align inside deadzone")

	// Flick left (-30 px) while holding A -> Left edge align
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x - 30, vr_center.y}, a_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Left)

	// Also hold E while flicked left -> Center Vertically (vertical centerline, X matches)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x - 30, vr_center.y}, a_held = true, e_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Center_V)

	// Flick down (+30 px) with A+E -> Center Horizontally (horizontal centerline, Y matches)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x, vr_center.y + 30}, a_held = true, e_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Center_H)

	// A short tap latches alignment. Simulate a hold without sleeping.
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x, vr_center.y + 30}, e_held = true})
	testing.expect(t, app.vec_align.active)
	app.vec_mode_key = 'A'
	app.vec_mode_timer = {}
	// Release A -> confirms Center_H & pushes undo snapshot
	undo_before := len(app.undo_stack)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x, vr_center.y + 30}, a_held = false, e_held = true})
	testing.expect(t, !app.vec_align.active, "releasing A exits align")
	testing.expect_value(t, len(app.undo_stack), undo_before + 1)
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs((b0.min.y + b0.max.y) * 0.5 - (b1.min.y + b1.max.y) * 0.5) < 1e-5, "Center_H committed")

	// Undo restores pre-align pos_mm
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo align")
	testing.expect(t, math.abs(app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)].pos_mm.y - 40.0) < 1e-5, "undo restored p0.y")
	testing.expect(t, math.abs(app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)].pos_mm.y - 120.0) < 1e-5, "undo restored p1.y")

	// RMB cancel while holding A restores origins and suppresses until A is released
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, a_held = true})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x + 30, vr_center.y}, a_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Right)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x + 30, vr_center.y}, a_held = true, mouse_right_dn = true})
	testing.expect(t, !app.vec_align.active && app.vec_align.suppressed_until_up, "RMB cancels & suppresses while A held")
	testing.expect(t, math.abs(app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)].pos_mm.x - 35.0) < 1e-5, "cancel restored p0.x")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, a_held = false})
	testing.expect(t, !app.vec_align.suppressed_until_up, "releasing A clears suppression")
}

@(test)
test_vector_pattern_linear_and_rectangular_ux :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select plate")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "plate in vector space")
	pid := app.vector_space.items[pidx].id
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = pid, pos_mm = {20, 20}, rot_deg = 0}), "place plate at (20,20)")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = pid, additive = false}), "select plate flat")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr_center := rect_center(app.ui.vector_rect)

	in_flip := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_flip.keys[0] = UI_Key_Event{vk = 'F'}
	modes := [2]Vec_Transform_Mode{.Move, .Rotate}
	for mode in modes {
		app_begin_vector_transform(&app, vr_center, false, mode)
		app_process_keyboard(&app, in_flip)
		app_update_vector_transform(&app, vr_center, false, false)
		testing.expect_value(t, math.abs(app.vector_space.items[pidx].rot_deg), 180.0)
		app_cancel_vector_transform(&app)
		testing.expect_value(t, app.vector_space.items[pidx].rot_deg, 0.0)
	}

	// 1. Press 'T' -> enters 1D Linear Pattern (count_1 = 2, default gap = 5 mm)
	in_t := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_t.keys[0] = UI_Key_Event{vk = 'T'}
	app_gui_frame(&app, in_t)
	testing.expect(t, app.vec_pattern.active && !app.vec_pattern.rectangular, "T enters 1D pattern")
	bar: Shortcut_Bar
	resolve_shortcuts(&app,&bar)
	testing.expect_value(t,bar.items[2].action,"Second axis")
	testing.expect_value(t, app.vec_pattern.count_1, 2)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1) // zero mutation during preview

	// Scroll wheel up twice -> count_1 = 4 without zooming canvas
	z_before := app.vector_space.zoom
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0})
	testing.expect_value(t, app.vec_pattern.count_1, 4)
	testing.expect(t, math.abs(app.vector_space.zoom - z_before) < 1e-6, "wheel adjusts count without zooming")

	// Direct numeric gap typing ('5') + direct count ('*3')
	in_num := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_num.keys[0] = UI_Key_Event{char_rune = '5'}
	app_gui_frame(&app, in_num)
	testing.expect(t, app.vec_pattern.has_typed_1 && math.abs(app.vec_pattern.step_1_mm.x - 125.0) < 1e-6, "typed 5 mm gap -> pitch 125 mm")

	in_cnt := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 2}
	in_cnt.keys[0] = UI_Key_Event{char_rune = '*'}
	in_cnt.keys[1] = UI_Key_Event{char_rune = '3'}
	app_gui_frame(&app, in_cnt)
	testing.expect_value(t, app.vec_pattern.count_1, 3)

	// Toggle D (Distribute) -> typed 5 -> span 250 -> Distribute span 250 / (3-1) = 125 mm
	in_d := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_d.keys[0] = UI_Key_Event{vk = 'D'}
	app_gui_frame(&app, in_d)
	testing.expect(t, app.vec_pattern.distribute_mode && math.abs(app.vec_pattern.step_1_mm.x - 125.0) < 1e-6, "D toggles distribute preserving step")
	app_gui_frame(&app, in_d) // back to Step mode

	// 2. Press Tab -> transitions to 2D Rectangular Pattern (count_2 = 2, active_axis = 1)
	in_tab := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_tab.keys[0] = UI_Key_Event{vk = VK_TAB}
	app_gui_frame(&app, in_tab)
	testing.expect(t, app.vec_pattern.rectangular && app.vec_pattern.active_axis == 1 && app.vec_pattern.count_2 == 2, "Tab enters 2D rect")
	resolve_shortcuts(&app,&bar)
	testing.expect_value(t,bar.items[2].action,"Switch axis")

	// Type '10' for Axis 2 gap -> 80 + 10 = 90 mm step_2.y
	in_10 := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 2}
	in_10.keys[0] = UI_Key_Event{char_rune = '1'}
	in_10.keys[1] = UI_Key_Event{char_rune = '0'}
	app_gui_frame(&app, in_10)
	testing.expect(t, app.vec_pattern.has_typed_2 && math.abs(app.vec_pattern.step_2_mm.y - 90.0) < 1e-6, "typed 10 mm Y gap -> pitch 90 mm")

	app_gui_frame(&app, in_flip)
	testing.expect(t, app.vec_pattern.alternate_flip)
	app_gui_frame(&app, in_flip)
	testing.expect(t, !app.vec_pattern.alternate_flip)
	app_gui_frame(&app, in_flip)

	// 3. LMB confirm -> commits 3x2 = 6 total parts (5 new) in 1 undo step
	undo_before := len(app.undo_stack)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_left_dn = true})
	testing.expect(t, !app.vec_pattern.active, "LMB confirms pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 6)
	testing.expect_value(t, len(app.undo_stack), undo_before + 1)

	cell := 0
	for it in app.vector_space.items {
		if it.kind != .Part { continue }
		testing.expect_value(t, math.abs(it.rot_deg), f64(cell%2)*180)
		cell += 1
	}

	// Verify last cell (i=2, j=1) position = (20 + 250, 20 + 90) = (270, 110)
	last_part := &app.vector_space.items[len(app.vector_space.items) - 1]
	testing.expect(t, math.abs(last_part.pos_mm.x - 270.0) < 1e-5 && math.abs(last_part.pos_mm.y - 110.0) < 1e-5, "3x2 last cell pos")

	// Undo & Redo
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 6)

	// 4. Alt direction persists after Alt release, and T/Tab defaults Axis 2 perpendicular to Axis 1
	app_gui_frame(&app, in_t)
	testing.expect(t, app.vec_pattern.active, "re-enter pattern")
	a30 := 30.0 * math.PI / 180.0
	pos30 := Vec2{vr_center.x + f32(100.0 * math.cos(a30)), vr_center.y + f32(100.0 * math.sin(a30))}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pos30, alt = true})
	testing.expect(t, app.vec_pattern.dir_1_locked, "Alt locks custom direction")
	testing.expect(t, math.abs(app.vec_pattern.dir_1.x - math.cos(a30)) < 1e-5 && math.abs(app.vec_pattern.dir_1.y - math.sin(a30)) < 1e-5, "Alt snapped dir_1 to 30 deg")
	// Release Alt and move mouse -> dir_1 remains at 30 deg
	pos_after := Vec2{vr_center.x + 120, vr_center.y + 10}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pos_after, alt = false})
	testing.expect(t, math.abs(app.vec_pattern.dir_1.x - math.cos(a30)) < 1e-5 && math.abs(app.vec_pattern.dir_1.y - math.sin(a30)) < 1e-5, "dir_1 persists after Alt release")
	// Press Tab -> Axis 2 defaults perpendicular to Axis 1 (dot == 0)
	app_gui_frame(&app, in_tab)
	dot12 := app.vec_pattern.dir_1.x * app.vec_pattern.dir_2.x + app.vec_pattern.dir_1.y * app.vec_pattern.dir_2.y
	testing.expect(t, app.vec_pattern.rectangular && !app.vec_pattern.dir_2_locked && math.abs(dot12) < 1e-5, "Tab defaults Axis 2 perpendicular to Axis 1")

	in_esc := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_gui_frame(&app, in_esc)
	testing.expect(t, !app.vec_pattern.active, "Esc cancels pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 6)

	// 5. Pattern Sheet A + Label A via Cmd_Pattern_Selected_Flats -> unique sheet ranks (A, B, C) & Label IDs
	sheet_id := app.vector_space.items[0].id
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sheet_id, additive = false}), "select Sheet A")
	testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{
		count_1 = 3, step_1_mm = {330, 0}, count_2 = 1, step_2_mm = {0, 0},
	}), "pattern Sheet A x3")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 3)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 3)
	testing.expect(t, verify_invariants(&app), "invariants valid after sheet pattern")
}

@(test)
test_proj_pool_dedup_and_simd_helpers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// 1. SIMD hash & search helpers
	buf: [129]u8
	for i in 0 ..< len(buf) {
		buf[i] = u8((i * 37 + 11) & 0xFF)
	}
	testing.expect_value(t, hash_bytes_simd(nil), FNV64_OFFSET_BASIS)
	h_32 := hash_bytes_simd(buf[:32])
	h_full1 := hash_bytes_simd(buf[:])
	testing.expect(t, h_32 != h_full1, "distinct lengths produce distinct hashes")

	buf[0] ~= 1
	testing.expect(t, hash_bytes_simd(buf[:]) != h_full1, "start byte mutation changes simd hash")
	buf[0] ~= 1
	buf[64] ~= 1
	testing.expect(t, hash_bytes_simd(buf[:]) != h_full1, "middle byte mutation changes simd hash")
	buf[64] ~= 1
	buf[128] ~= 1
	testing.expect(t, hash_bytes_simd(buf[:]) != h_full1, "tail byte mutation changes simd hash")
	buf[128] ~= 1

	u64s := [11]u64{10, 20, 30, 40, 50, 60, 70, 80, 90, 50, 100}
	testing.expect_value(t, simd_find_u64(u64s[:], 999), -1)
	testing.expect_value(t, simd_find_u64(u64s[:], 10), 0)
	testing.expect_value(t, simd_find_u64(u64s[:], 40), 3)
	testing.expect_value(t, simd_find_u64(u64s[:], 50), 4)
	testing.expect_value(t, simd_find_u64(u64s[:], 50, 5), 9)
	testing.expect_value(t, simd_find_u64(u64s[:], 100), 10)

	u32s := [19]u32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 5, 14, 15, 16, 17, 18, 19}
	testing.expect_value(t, simd_find_u32(u32s[:], 42), -1)
	testing.expect_value(t, simd_find_u32(u32s[:], 1), 0)
	testing.expect_value(t, simd_find_u32(u32s[:], 8), 7)
	testing.expect_value(t, simd_find_u32(u32s[:], 9), 8)
	testing.expect_value(t, simd_find_u32(u32s[:], 5, 5), 12)
	testing.expect_value(t, simd_find_u32(u32s[:], 19), 18)

	empty_b, empty_ok := simd_bbox_pts_f64(nil, nil)
	_ = empty_b
	testing.expect(t, !empty_ok, "empty point slice has no bbox")
	xs := [9]f64{5.0, -3.5, 12.25, 0.0, 8.0, 1.5, -3.5, 4.0, 22.5}
	ys := [9]f64{2.0, 14.0, -7.25, 0.0, 3.0, -1.0, 14.0, 5.5, -2.0}
	bb, bb_ok := simd_bbox_pts_f64(xs[:], ys[:])
	testing.expect(t, bb_ok, "simd bbox ok")
	testing.expect(t, math.abs(bb.min.x - (-3.5)) < 1e-12 && math.abs(bb.max.x - 22.5) < 1e-12, "simd bbox X bounds")
	testing.expect(t, math.abs(bb.min.y - (-7.25)) < 1e-12 && math.abs(bb.max.y - 14.0) < 1e-12, "simd bbox Y bounds")

	// 2. Proj_Pool deduplication across 10 patterned part instances
	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
		defer app_destroy(&app)

		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

		pidx := vector_space_find_by_body(&app.vector_space, 0)
		testing.expect(t, pidx >= 0, "part placed")
		pid := app.vector_space.items[pidx].id
		testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = pid, additive = false}), "select flat")
		testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{
			count_1 = 10, step_1_mm = {130, 0}, count_2 = 1, step_2_mm = {0, 0},
		}), "pattern 10 parts")

		testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 10)
		testing.expect_value(t, len(app.vector_space.proj_pool.ids), 1)
		ref_proj_id := app.vector_space.items[vector_space_find_by_id(&app.vector_space, pid)].proj_id
		testing.expect(t, ref_proj_id != PROJ_ID_NONE, "valid proj_id")
		vs := &app.vector_space
		pos,_ := flat_item_world_pose(vs,&vs.items[pidx])
		vs.zoom,vs.pan_mm = 1,-pos
		canvas := Rect{0,0,1500,240}
		ui_begin_frame(&app.ui,UI_Input{viewport_w=1500,viewport_h=240})
		if !testing.expect(t,render_init_headless(&app.renderer,1500,240,&app.ui.font)) { return }
		dl := Vector_2D_Draw_List{verts = make([]Vector_2D_Vertex, 16384, context.temp_allocator)}
		app_emit_vector_space_geometry(&app,canvas,&dl)
		draw_canvas(&app,canvas)
		params := Render_Scene_Params{has_vector_rect=true,vector_rect=canvas,k3=&app.k3}
		render_draw_frame(&app.renderer,&params)
		pixels := make([]u32,1500*240,context.temp_allocator)
		if !testing.expect(t,render_read_image(&app.renderer,"","",mem.slice_to_bytes(pixels))) { return }
		for &part in vs.items {
			if part.kind != .Part { continue }
			edges := make([dynamic]Draw_Curve,context.temp_allocator)
			draw_contours(vs,&part,&edges,true)
			if !testing.expect(t,len(edges) != 0) { return }
			p := vector_mm_to_screen(vs,canvas,draw_eval(edges[0],0.5))
			testing.expect(t,pixels[int(p.y)*1500+int(p.x)] != pixels[0],"visible patterned outline")
		}
		// Simulate a legacy manual tag shared by all ten copies.
		pp := &app.vector_space.proj_pool
		ls := pp.loop_start[proj_pool_slot(pp,ref_proj_id)]
		legacy := make([]Packed_Proj_Loop,2,context.temp_allocator)
		copy(legacy,pp.loops[ls:][:2])
		legacy[1].is_slot = 1
		old_id := proj_pool_relayer(pp,proj_pool_slot(pp,ref_proj_id),ref_proj_id,legacy)
		testing.expect(t,old_id != ref_proj_id)
		for &it in app.vector_space.items {
			if it.kind == .Part { it.proj_id = old_id }
		}
		vector_refresh_holes(&app.vector_space,app_get_snapshot(&app))
		testing.expect(t,pp.loops[pp.loop_start[proj_pool_slot(pp,old_id)]+1].is_slot == 1)
		for it in app.vector_space.items {
			if it.kind == .Part {
				testing.expect_value(t, it.proj_id, ref_proj_id)
			}
		}

		svg, ok_svg := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg, "export svg with pooled proj")
		defer delete(svg, alloc)
		testing.expect(t, strings.contains(svg, "<svg ") && strings.contains(svg, "<path "), "svg has valid header and paths")
		testing.expect(t, verify_invariants(&app), "invariants valid")
	}
}

@(test)
test_versioning_save_fusion_update_and_restore :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	plyp_rel := "test_versioning_sys.plyp"
	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
		defer app_destroy(&app)
		full_plyp := app_resolve_out_path(&app, plyp_rel)
		defer _ = os.remove(full_plyp)

		// 1. Load fusion_v1, place & duplicate a flat part, then Save (.Manual_Save -> v1)
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select body 0")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")
		part_id := FLAT_ITEM_NONE
		for it in app.vector_space.items {
			if it.kind == .Part { part_id = it.id; break }
		}
		testing.expect(t, part_id != FLAT_ITEM_NONE, "part item exists")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part_id, additive = false}), "select flat")
		testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{}), "duplicate flat")
		testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)

		svg_v1, ok_svg1 := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect_value(t, strings.count(svg_v1, "data-layer=\"DECORATIVE\""), 2)
		testing.expect(t, ok_svg1, "export svg_v1")
		defer delete(svg_v1, alloc)

		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_rel}), "save v1 project")
		testing.expect_value(t, len(app.versions.ids), 1)
		testing.expect_value(t, app.versions.triggers[0], Version_Trigger.Manual_Save)
		testing.expect_value(t, app.versions.active_id, app.versions.ids[0])
		v1_id := app.versions.ids[0]

		// 2. Apply Fusion update fusion_v2 -> auto-creates .Pre_Fusion_Update (v2) before updating
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v2"}), "update to fusion_v2")
		testing.expect_value(t, len(app.versions.ids), 2)
		testing.expect_value(t, app.versions.triggers[1], Version_Trigger.Pre_Fusion_Update)
		testing.expect(t, app.diff.active, "diff active after fusion_v2")
		v2_pre_id := app.versions.ids[1]

		// Save again (.Manual_Save -> v3) so v1, v2, v3 are all packed into the .plyp project
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_rel}), "save v3 project")
		testing.expect_value(t, len(app.versions.ids), 3)
		testing.expect_value(t, app.versions.triggers[2], Version_Trigger.Manual_Save)
		testing.expect_value(t, app.versions.active_id, app.versions.ids[2])

		// 3. Re-open .plyp into fresh App_State -> verifies all 3 versions + blobs + deduplicated Proj_Pool
		app2: App_State
		testing.expect(t, app_init(&app2, true, 0, nil, nil, ".build/out", alloc), "init app2")
		defer app_destroy(&app2)
		testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_rel}), "open saved plyp")
		testing.expect_value(t, len(app2.versions.ids), 3)
		testing.expect_value(t, len(app2.brep_blobs), 2)
		testing.expect(t, app2.diff.active, "app2 starts on v3 (fusion_v2 diff)")
		blob := app_find_brep_blob(&app2, app2.curr_blob_id)
		testing.expect(t, blob != nil && blob.mapped && raw_data(blob.bytes) == raw_data(app_get_snapshot(&app2).model.raw))
		testing.expect(t, app_get_snapshot(&app2).source_label == "fusion_v2", "app2 snapshot is fusion_v2")
		testing.expect(t, len(app2.vector_space.proj_pool.ids) <= 2, "Proj_Pool deduplicates shared vectors")

		// 4. Restore v2 (pre-fusion-update) -> reverts to fusion_v1 and matches svg_v1; Cmd_Undo goes back to fusion_v2
		testing.expect(t, app_execute_command(&app2, Cmd_Restore_Version{version_id = v2_pre_id}), "restore pre-update v2")
		testing.expect_value(t, app2.versions.active_id, v2_pre_id)
		testing.expect(t, !app2.diff.active, "diff cleared on restored fusion_v1")
		testing.expect(t, app_get_snapshot(&app2).source_label == "fusion_v1", "restored snapshot is fusion_v1")

		svg_restored, ok_svg_res := export_vector_space_svg(&app2.vector_space, alloc)
		testing.expect(t, ok_svg_res, "export restored svg")
		defer delete(svg_restored, alloc)
		testing.expect(t, svg_restored == svg_v1, "restored v2 matches pre-update SVG byte-for-byte")

		testing.expect(t, app_execute_command(&app2, Cmd_Undo{}), "undo version restore")
		testing.expect(t, app2.diff.active && app_get_snapshot(&app2).source_label == "fusion_v2", "undo brings back fusion_v2")

		// Replaying a different mapped model in the GUI must go to the worker.
		app2.headless = false
		for cmd in ([2]Command{Cmd_Redo{}, Cmd_Undo{}}) {
			testing.expect(t, app_execute_command(&app2, cmd))
			testing.expect(t, app2.async_load.undo_target > 0)
			worker_pool_wait_idle(&app2.pool)
			app_consume_async_load(&app2)
			testing.expect(t, verify_invariants(&app2))
		}
		app2.headless = true
		testing.expect(t, app2.diff.active && app_get_snapshot(&app2).source_label == "fusion_v2")

		// 5. Delete versions and verify pruning/invariants
		v3_id := app2.versions.ids[2]
		testing.expect(t, app_execute_command(&app2, Cmd_Delete_Version{version_id = v1_id}), "delete v1")
		testing.expect(t, app_execute_command(&app2, Cmd_Delete_Version{version_id = v2_pre_id}), "delete v2")
		testing.expect_value(t, len(app2.versions.ids), 1)
		testing.expect_value(t, app2.versions.ids[0], v3_id)
		testing.expect(t, verify_invariants(&app2), "invariants valid after version deletes")
	}
}

@(test)
test_large_body_project_masks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator))
	defer app_destroy(&app)
	// Keep the fixture small while exercising real geometry above the old limit.
	builder: BRP0_Builder
	brep_builder_init(&builder)
	for i in 0 ..< 1517 {
		append(&builder.bodies, BRP0_Body{body_id = u32(i), component_idx = max(u32), node_idx = max(u32)})
	}
	brep_append_plate_body(&builder, "Last", {}, 100, 60, 8, 5, {}, 6)
	raw := brep_builder_serialize(&builder, context.temp_allocator)
	testing.expect(t, app_execute_command(&app, Cmd_Ingest_Buffer{data = raw, source_label = "large"}))
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1024}))
	testing.expect(t, app_execute_command(&app, Cmd_Toggle_Hide_Selected{}))
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1517}))
	path := ".build/out/large_masks.plyp"
	defer _ = os.remove(path)
	testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = path}))
	testing.expect(t, app_execute_command(&app, Cmd_Load_Project{path = path}))
	rp := app_build_render_params(&app, nil, nil)
	testing.expect_value(t, len(rp.curr_body_flags), 1518)
	testing.expect(t, rp.curr_body_flags[1517] & BODY_FLAG_SELECTED != 0)
	testing.expect(t, rp.curr_body_flags[1024] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}))
	testing.expect(t, vector_space_find_by_body(&app.vector_space, 1517) >= 0)
}

@(test)
test_async_save_and_load_plyp_on_worker_pool :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	plyp_rel := "test_async_pool.plyp"
	{
		app: App_State
		testing.expect(t, app_init(&app, false, 0, nil, nil, ".build/out", alloc), "init GUI/async app")
		defer app_destroy(&app)
		full_plyp := app_resolve_out_path(&app, plyp_rel)
		defer _ = os.remove(full_plyp)

		// Replace an assembly in the worker, then reject it through the async restore path.
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}))
		worker_pool_wait_idle(&app.pool)
		app_consume_async_load(&app)
		branch := test_build_single_comp_plate("tok:rib", "Rib", 125, 40, 12, 0, {0, 0}, 1, context.temp_allocator, true)
		testing.expect(t, app_execute_command(&app, Cmd_Ingest_Buffer{data = branch, source_label = "fusion_v1"}))
		worker_pool_wait_idle(&app.pool)
		app_consume_async_load(&app)
		updated := app_get_snapshot(&app)
		testing.expect_value(t, len(updated.model.nodes), 4)
		testing.expect_value(t, brep_node_name(&updated.model, 2), "BentBracket:1")
		testing.expect_value(t, app.diff.removed_count, 1)
		testing.expect_value(t, app.diff.modified_count, 1)
		for ch,i in app.diff.changes {
			if ch.kind != .Removed { continue }
			testing.expect(t,app_execute_command(&app,Cmd_Reject_Changes{node = -1,change = i}))
			worker_pool_wait_idle(&app.pool)
			app_consume_async_load(&app)
			break
		}
		testing.expect_value(t,app.diff.removed_count,0)
		testing.expect_value(t,app.diff.modified_count,1)
		testing.expect(t, app_execute_command(&app, Cmd_Reject_Update{}))
		worker_pool_wait_idle(&app.pool)
		app_consume_async_load(&app)
		testing.expect_value(t, len(app_get_snapshot(&app).model.nodes), 6)

		// Async sample load on Worker_Pool
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "dispatch async sample load")
		worker_pool_wait_idle(&app.pool)
		testing.expect(t, app_has_completed_async_load(&app), "async sample load completed")
		app_consume_async_load(&app)
		testing.expect(t, app_get_snapshot(&app) != nil && app_get_snapshot(&app).source_label == "plate_with_hole", "sample committed")

		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")
		worker_pool_wait_idle(&app.pool)
		app_consume_flat_job(&app)
		svg_orig, ok_svg1 := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg1, "export svg_orig")
		defer delete(svg_orig, alloc)

		testing.expect(t, app_execute_command(&app, Cmd_Split_Panel{panel_id = PANEL_NULL, dir = .Down, view_kind = .Profiler}))
		testing.expect(t, app_execute_command(&app, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Versions}))
		testing.expect(t, app_execute_command(&app, Cmd_Toggle_Tab_Bar_Side{panel_id = PANEL_NULL}))
		testing.expect(t, app_execute_command(&app, Cmd_Toggle_Zoom_Panel{panel_id = PANEL_NULL}))
		layout := plyp_pack_layout(app.panels)
		// Async PLYP2 save on SPMD Worker_Pool
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_rel}), "dispatch async project save")
		testing.expect(t, app_execute_command(&app, Cmd_Reset_Layout{}))
		testing.expect_value(t, len(app.versions.ids), 1)
		testing.expect(t, app_execute_command(&app, Cmd_Create_Version{label = "after dispatch", trigger = .Manual_Checkpoint}))
		testing.expect(t, app.async_save.owns_pools, "concurrent version edit detaches save storage")
		app_wait_idle(&app)
		testing.expect(t, app_has_completed_async_save(&app), "async save completed")
		app_consume_async_save(&app)
		testing.expect(t, !app_project_is_dirty(&app), "clean after async save consume")
		// A regular file as the parent directory forces a failed save.
		bad_path := fmt.tprintf("%s/child.plyp", full_plyp)
		parent := app.versions.active_id
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = bad_path}))
		testing.expect(t, !app.async_save.owns_pools, "save starts without geometry/history copies")
		app_wait_idle(&app)
		app_consume_async_save(&app)
		testing.expect_value(t, app.versions.active_id, parent)
		testing.expect_value(t, len(app.versions.ids), 2)

		svg_path := ".build/out/async_project.svg"
		defer _ = os.remove(svg_path)
		testing.expect(t, app_execute_command(&app, Cmd_Export_SVG{face_id = max(u32), out_path = svg_path}))
		app_wait_idle(&app)
		testing.expect(t, app_finish_export(&app))
		data, read_err := os.read_entire_file(svg_path, context.temp_allocator)
		testing.expect(t, read_err == nil && string(data) == svg_orig, "async matches inline export")

		// Async PLYP2 load into fresh App_State
		app2: App_State
		testing.expect(t, app_init(&app2, false, 0, nil, nil, ".build/out", alloc), "init second async app")
		defer app_destroy(&app2)
		testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_rel}), "dispatch async project load")
		worker_pool_wait_idle(&app2.pool)
		testing.expect(t, app_has_completed_async_load(&app2), "async load completed")
		app_consume_async_load(&app2)
		testing.expect(t, plyp_pack_layout(app2.panels) == layout, "restore the layout captured at save dispatch")

		testing.expect_value(t, len(app2.versions.ids), 1)
		testing.expect_value(t, len(app2.vector_space.proj_pool.ids), len(app.vector_space.proj_pool.ids))
		svg_loaded, ok_svg2 := export_vector_space_svg(&app2.vector_space, alloc)
		testing.expect(t, ok_svg2, "export svg_loaded")
		defer delete(svg_loaded, alloc)
		testing.expect(t, svg_loaded == svg_orig, "async roundtrip preserves SVG byte-for-byte")
		testing.expect(t, verify_invariants(&app2), "app2 invariants valid")
		for i in 0 ..< MAX_UNDO_ENTRIES + 4 {
			app2.vector_space.items[0].pos_mm.x = f64(i)
			app_push_undo_snapshot(&app2)
		}
		testing.expect(t, app_restore_undo_entry(&app2, 0))
		testing.expect_value(t, app2.vector_space.items[0].pos_mm.x, f64(4))
		testing.expect(t, app_restore_undo_entry(&app2, MAX_UNDO_ENTRIES-1))
		testing.expect_value(t, app2.vector_space.items[0].pos_mm.x, f64(MAX_UNDO_ENTRIES+3))
	}
}

@(test)
test_vector_grouping_w_select_and_outliner :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select plate")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "plate in vector space")
	id0 := app.vector_space.items[pidx].id
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {20, 20}, rot_deg = 0}), "place at (20,20)")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select part")

	// 1. Pattern 2x2 -> wraps original + 3 clones under a .Group ("Array 2x2")
	testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{
		count_1 = 2, step_1_mm = {140, 0}, count_2 = 2, step_2_mm = {0, 100},
	}), "pattern 2x2")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Group), 1)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 4)

	grp_id := FLAT_ITEM_NONE
	for &it in app.vector_space.items {
		if it.kind == .Group {
			grp_id = it.id
			testing.expect(t, flat_item_name(&app.vector_space, &it) == "Array 2x2", "group name Array 2x2")
		}
	}
	testing.expect(t, grp_id != FLAT_ITEM_NONE, "group exists")
	for &it in app.vector_space.items {
		if it.kind == .Part {
			testing.expect_value(t, it.parent_id, grp_id)
		}
	}

	// 2. Selecting & moving 1 child Part moves ONLY that Part (grouping does not lock or offset it)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select single child part")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {10, 5}}), "translate child part")
	p0_after := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)]
	testing.expect(t, math.abs(p0_after.pos_mm.x - 30.0) < 1e-5 && math.abs(p0_after.pos_mm.y - 25.0) < 1e-5, "child moved independently")
	// Check another array sibling stayed at (160, 20)
	sibling_untouched := false
	for &it in app.vector_space.items {
		if it.kind == .Part && it.id != id0 && math.abs(it.pos_mm.x - 160.0) < 1e-5 && math.abs(it.pos_mm.y - 20.0) < 1e-5 {
			sibling_untouched = true
		}
	}
	testing.expect(t, sibling_untouched, "array sibling unaffected")

	// 3. Box-select in Vector Space never selects .Group
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	vr_center := rect_center(vr)
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {vr.x0 + 2, vr.y0 + 2}, end_pos = {vr.x1 - 2, vr.y1 - 2}}), "box select all")
	grp_idx := vector_space_find_by_id(&app.vector_space, grp_id)
	testing.expect(t, grp_idx >= 0 && !app.vector_space.items[grp_idx].selected, "box select skips Group")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 6)

	// 4. 'W' hierarchy & 'W+R' radius selection on flat items in Vector Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select id0 for W")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect(t, app.w_select.active && app.w_select.in_vector, "W select active in Vector Space")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 4)

	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = -1.0, w_held = true})
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 1)

	in_wr := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, w_held = true, key_count = 1}
	in_wr.keys[0] = UI_Key_Event{vk = 'R'}
	app_gui_frame(&app, in_wr)
	testing.expect(t, app.w_select.active && app.w_select.in_vector && app.w_select.radius_mode, "W+R radius mode in Vector Space")
	for _ in 0 ..< 8 {
		app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0, w_held = true})
	}
	testing.expect(t, vector_space_selected_count(&app.vector_space) == 4, "W+R radius grows to select nearby array parts")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, w_held = false})
	testing.expect(t, !app.w_select.active, "releasing W ends vector W select")

	// 5. Outliner orders all Sheets first (even newly added Sheet B) & supports collapsing Group nodes
	testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {304.8, 304.8}}), "add Sheet B")
	sheet_b_id := app.vector_space.selected_item
	out_pid, _, found_out := panel_find_view(app.panels, .Outliner)
	testing.expect(t, found_out, "Outliner panel exists")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	sb_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, sheet_b_id)))
	grp_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, grp_id)))
	id0_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, id0)))
	testing.expect(t, grp_box.rect.y0 < sb_box.rect.y0 && grp_box.padding.x > sb_box.padding.x, "part array nests inside Sheet A before Sheet B")
	testing.expect(t, id0_box.last_frame_index == app.ui.frame_index, "Group child visible while expanded")

	// Click Group chevron to collapse -> child hides; click again -> child re-appears
	chv_pt := Vec2{grp_box.rect.x0 + grp_box.padding.x + 4, (grp_box.rect.y0 + grp_box.rect.y1) * 0.5}
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left = true, mouse_left_dn = true}, nil)
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left_up = true}, nil)
	_ = app_drain_commands(&app)
	testing.expect(t, app_vec_outliner_is_collapsed(&app, grp_id), "Group collapsed via chevron click")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	id0_box = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, id0)))
	testing.expect(t, id0_box.last_frame_index < app.ui.frame_index, "Group child hidden when collapsed")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left = true, mouse_left_dn = true}, nil)
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left_up = true}, nil)
	_ = app_drain_commands(&app)
	testing.expect(t, !app_vec_outliner_is_collapsed(&app, grp_id), "Group expanded on second click")

	// Moving one member changes its display parent without detaching it from the array.
	b_idx := vector_space_find_by_id(&app.vector_space, sheet_b_id)
	b_pos := app.vector_space.items[b_idx].pos_mm
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = b_pos + Vec2_f64{12, 12}}))
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	id0_box = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, id0)))
	testing.expect(t, id0_box.rect.y0 > sb_box.rect.y0 && id0_box.padding.x > sb_box.padding.x, "moved member displayed under Sheet B")
	testing.expect_value(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)].parent_id, grp_id)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sheet_b_id}))
	testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{count_1 = 2, step_1_mm = {330, 0}, count_2 = 1}))
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	array_id := app.vector_space.items[b_idx].parent_id
	array_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, array_id)))
	testing.expect(t, array_box.rect.y0 < grp_box.rect.y0 && sb_box.padding.x > array_box.padding.x, "sheet arrays precede ordinary groups")
	filtered := vector_tree_rows(&app.vector_space, &app.vector_cache, "plate")
	testing.expect(t, filtered[b_idx].visible && filtered[vector_space_find_by_id(&app.vector_space, array_id)].visible, "search preserves sheet and array path")
	testing.expect_value(t,app_pane_search_match_count(&app,.Vector_Space,"missingpartxyz"),0)
	filtered = vector_tree_rows(&app.vector_space,&app.vector_cache,"plate")
	testing.expect(t,filtered[b_idx].visible,"returning to the filtered Outliner restores its matching path")
	testing.expect(t, app_execute_command(&app, Cmd_Toggle_Vector_Branch{item_id = array_id}))
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, id0_box.last_frame_index < app.ui.frame_index, "collapsing sheet array hides nested parts")
	testing.expect(t, app_execute_command(&app, Cmd_Toggle_Vector_Branch{item_id = array_id}))
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {-500, -500}}))
	rows := vector_tree_rows(&app.vector_space, &app.vector_cache, "")
	testing.expect_value(t, rows[vector_space_find_by_id(&app.vector_space, id0)].parent, len(app.vector_space.items) + 1)
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_selection_deselect_visibility_undo_and_vector_modes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "init app")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	dr := app.ui.design_rect

	// 1. Visibility changes are undoable
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Toggle_Hide_Selected{}), "hide part 0")
	testing.expect(t, app.hidden_parts[0], "part 0 hidden")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo hide")
	testing.expect(t, !app.hidden_parts[0], "part 0 visible after undo")
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo hide")
	testing.expect(t, app.hidden_parts[0], "part 0 hidden after redo")
	testing.expect(t, app_execute_command(&app, Cmd_Show_All{}), "show all")
	testing.expect(t, !app.hidden_parts[0], "part 0 visible after show all")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo show all")
	testing.expect(t, app.hidden_parts[0], "part 0 hidden again after undo show all")
	testing.expect(t, app_execute_command(&app, Cmd_Show_All{}), "restore all visible")

	// 2. Ctrl+Box Select deselects in 3D Design Space & Vector Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select all 3D parts")
	testing.expect(t, app_selected_part_count(&app) >= 2, "multiple 3D parts selected")
	snap := app_get_snapshot(&app)
	vp, _, _, _ := camera_view_proj(app.camera, max(f32(1), rect_width(dr)) / max(f32(1), rect_height(dr)))
	b0_r := app_body_screen_rect(vp, dr, snap.model.bodies[0])
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{
		in_vector = false,
		start_pos = {b0_r.x0 - 4, b0_r.y0 - 4},
		end_pos   = {b0_r.x1 + 4, b0_r.y1 + 4},
		deselect  = true,
	}), "ctrl box deselect 3D part 0")
	testing.expect(t, !app.selected_parts[0], "part 0 deselected by box")
	testing.expect(t, app_selected_part_count(&app) >= 1, "other 3D parts kept selected")

	// Send a flat and duplicate it into Vector Space for Spacing / Lock / Rotate tests
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send part 0")
	id0 := FLAT_ITEM_NONE
	for it in app.vector_space.items {
		if it.kind == .Part { id0 = it.id; break }
	}
	testing.expect(t, id0 != FLAT_ITEM_NONE, "part 0 in vector space")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select id0")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{}), "duplicate id0")
	id1 := app.vector_space.selected_item
	testing.expect(t, id0 != id1 && id1 != FLAT_ITEM_NONE, "two flat parts created")

	i0 := vector_space_find_by_id(&app.vector_space, id0)
	i1 := vector_space_find_by_id(&app.vector_space, id1)
	app.vector_space.items[i0].pos_mm = {100, 100}
	app.vector_space.items[i1].pos_mm = {300, 200}
	vector_space_recompute_ids(&app.vector_space)

	// Select both flats, then Ctrl+Box Select deselects id0 while keeping id1
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select id0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id1, additive = true}), "add id1")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 2)
	r0 := app_flat_item_screen_rect(&app.vector_space, vr, &app.vector_space.items[i0])
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{
		in_vector = true,
		start_pos = {r0.x0 - 2, r0.y0 - 2},
		end_pos   = {r0.x1 + 2, r0.y1 + 2},
		deselect  = true,
	}), "ctrl box deselect id0")
	testing.expect(t, !app.vector_space.items[i0].selected && app.vector_space.items[i1].selected, "only id1 remains selected")

	// Reselect both for Vector Space G (X/Y lock + R toggle), standalone R (+ Shift free angle), and S (spacing + X/Y lock)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = true}), "reselect id0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 2)
	vr_center := rect_center(vr)

	// 3. 'G' mode + 'X' lock & 'Y' lock
	in_g := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_g.keys[0] = UI_Key_Event{vk = 'G'}
	app_gui_frame(&app, in_g)
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Move, "G starts Move mode")

	in_x := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_x.keys[0] = UI_Key_Event{vk = 'X'}
	app_gui_frame(&app, in_x)
	testing.expect(t, app.vec_axis_lock == .X, "X locks horizontal")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}})
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.x - 100.0) > 1.0, "X moves horizontally")
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.y - 100.0) < 1e-6, "X lock keeps Y fixed")

	in_y := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}, key_count = 1}
	in_y.keys[0] = UI_Key_Event{vk = 'Y'}
	app_gui_frame(&app, in_y)
	testing.expect(t, app.vec_axis_lock == .Y, "Y locks vertical")
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.x - 100.0) < 1e-6, "Y lock restores X")
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.y - 100.0) > 1.0, "Y moves vertically")

	// Hold R inside G mode -> Rotate while held, return to Move on release, then cancel
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}, r_held = true})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate, "Holding R enters rotation inside G mode")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}, r_held = false})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Move, "Releasing R returns to Move inside G mode")
	app_cancel_vector_transform(&app)

	// 4. Standalone 'R' mode + Shift free angle (stays active without holding R)
	mid_r_mm, ok_rmid := app_selection_midpoint(&app)
	testing.expect(t, ok_rmid, "rot midpoint valid")
	piv_px := vector_mm_to_screen(&app.vector_space, vr, mid_r_mm)
	start_r_px := Vec2{piv_px.x + 100, piv_px.y}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = start_r_px, key_count = 1, keys = {0 = UI_Key_Event{vk = 'R'}}})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate, "Standalone R enters Rotate mode")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = start_r_px, r_held = false})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate, "Standalone R stays in Rotate mode when R released")
	a_free := 22.0 * math.PI / 180.0
	pos_free := Vec2{piv_px.x + f32(100.0 * math.cos(a_free)), piv_px.y + f32(100.0 * math.sin(a_free))}
	app_update_vector_transform(&app, pos_free, false, false)
	testing.expect(t, math.abs(app.preview.angle_deg - 15.0) < 1e-6, "Rotate snaps to 15 deg without Shift")
	app_update_vector_transform(&app, pos_free, true, false)
	testing.expect(t, math.abs(app.preview.angle_deg - 22.0) < 0.8, "Shift unlocks free angle in standalone R")
	app_cancel_vector_transform(&app)

	// 5. 'S' Spacing mode in Vector Space + X/Y lock
	app.vector_space.items[i0].pos_mm = {100, 100}
	app.vector_space.items[i1].pos_mm = {300, 200}
	vector_space_recompute_ids(&app.vector_space)
	c0_before := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i0])
	c1_before := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i1])
	mid_mm, ok_mid := app_selection_midpoint(&app)
	testing.expect(t, ok_mid, "midpoint valid")
	start_sp_px := vector_mm_to_screen(&app.vector_space, vr, mid_mm + Vec2_f64{50, 0})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = start_sp_px, key_count = 1, keys = {0 = UI_Key_Event{vk = 'S'}}})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Spacing, "S enters Spacing mode")

	// Move mouse to 2x distance from midpoint -> spacing doubles
	double_sp_px := vector_mm_to_screen(&app.vector_space, vr, mid_mm + Vec2_f64{100, 0})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = double_sp_px})
	c0_2x := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i0])
	c1_2x := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i1])
	testing.expect(t, math.abs((c1_2x.x - c0_2x.x) - 2.0 * (c1_before.x - c0_before.x)) < 1.0, "2x X spacing")
	testing.expect(t, math.abs((c1_2x.y - c0_2x.y) - 2.0 * (c1_before.y - c0_before.y)) < 1.0, "2x Y spacing")

	// Lock X in Spacing mode -> Y spacing stays 1x while X spacing stays 2x
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = double_sp_px, key_count = 1, keys = {0 = UI_Key_Event{vk = 'X'}}})
	c0_xlock := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i0])
	c1_xlock := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i1])
	testing.expect(t, math.abs((c1_xlock.x - c0_xlock.x) - 2.0 * (c1_before.x - c0_before.x)) < 1.0, "X-locked spacing expands X")
	testing.expect(t, math.abs((c1_xlock.y - c0_xlock.y) - (c1_before.y - c0_before.y)) < 1e-5, "X-locked spacing preserves Y")
	app_confirm_vector_transform(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Frame_Selection{arrange = true, eagle = true}) && app.eagle.active)
	overview_zoom, overview_pan := app.vector_space.zoom, app.vector_space.pan_mm
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = rect_center(app.ui.vector_rect), z_held = true, mouse_middle_dn = true, mouse_middle = true, mouse_delta = {8, 4}, mouse_wheel = 1, key_count = 1, keys = {0 = UI_Key_Event{vk = 'V'}}})
	testing.expect(t, app.visual_mode && app.eagle.active, "Eagle Eye allows visual mode")
	testing.expect(t, !app.vec_panning && app.vector_space.zoom == overview_zoom && app.vector_space.pan_mm == overview_pan)
	app.visual_mode = false
	_ = app_execute_command(&app, Cmd_End_Eagle{cancel = true})

	// 6. Undo preserves 3D camera & 2D vector pan/zoom, and 10x zoom limits work
	testing.expect(t, app_execute_command(&app, Cmd_Orbit_Camera{dyaw = 0.45, dpitch = -0.25}), "orbit camera")
	testing.expect(t, app_execute_command(&app, Cmd_Pan_Camera{dx_px = 40, dy_px = -20, vp_h = 600}), "pan camera")
	testing.expect(t, app_execute_command(&app, Cmd_Zoom_Camera{wheel_delta = 60.0}), "zoom in 3D to 10x closer min")
	testing.expect(t, math.abs(app.camera.distance - 1.0) < 1e-4, "3D zoom in reaches 1.0")
	testing.expect(t, app_execute_command(&app, Cmd_Zoom_Camera{wheel_delta = -100.0}), "zoom out 3D to 10x farther max")
	testing.expect(t, math.abs(app.camera.distance - 50000.0) < 1e-2, "3D zoom out reaches 50000.0")
	testing.expect(t, app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = -35.0}), "zoom out 2D to 10x")
	testing.expect(t, math.abs(app.vector_space.zoom - 0.035) < 1e-5, "2D zoom out reaches 0.035")
	testing.expect(t, app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = 100.0}), "zoom in 2D to 10x")
	testing.expect(t, math.abs(app.vector_space.zoom - 250.0) < 1e-3, "2D zoom in reaches 250.0")

	cam_before_undo := app.camera
	vec_pan_before_undo := app.vector_space.pan_mm
	vec_zoom_before_undo := app.vector_space.zoom
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo after camera moves")
	testing.expect(t, math.abs(app.camera.yaw - cam_before_undo.yaw) < 1e-6 && math.abs(app.camera.pitch - cam_before_undo.pitch) < 1e-6, "undo preserves camera angle")
	testing.expect(t, math.abs(app.camera.distance - cam_before_undo.distance) < 1e-4 && math.abs(app.camera.target.x - cam_before_undo.target.x) < 1e-4, "undo preserves camera position")
	testing.expect(t, math.abs(app.vector_space.zoom - vec_zoom_before_undo) < 1e-6 && math.abs(app.vector_space.pan_mm.x - vec_pan_before_undo.x) < 1e-6, "undo preserves 2D vector pan/zoom")
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_flat_face_selection_mode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "init app")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	snap := app_get_snapshot(&app)
	testing.expect(t, snap != nil && len(snap.model.components) >= 2, "multi-component model")

	testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select all")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{skip_non_flat = true}), "send flat")

	// Find two laid-out parts belonging to distinct components
	part0_id := FLAT_ITEM_NONE
	part1_id := FLAT_ITEM_NONE
	comp0 := max(u32)
	comp1 := max(u32)
	for &it in app.vector_space.items {
		if it.kind != .Part { continue }
		if part0_id == FLAT_ITEM_NONE {
			part0_id = it.id
			comp0 = it.source_comp_idx
		} else if it.source_comp_idx != comp0 {
			part1_id = it.id
			comp1 = it.source_comp_idx
			break
		}
	}
	testing.expect(t, part0_id != FLAT_ITEM_NONE && part1_id != FLAT_ITEM_NONE, "two distinct flat parts")

	// Palette contains "Select Flat Face"
	app.palette.kind = .Command
	pal := app_build_palette_items(&app, context.temp_allocator)
	app.palette.kind = .None
	has_pal := false
	has_sample := false
	for pi in pal {
		if pi.title == "Select Flat Face" { has_pal = true }
		if _, is_sample := pi.cmd.(Cmd_Load_Sample); is_sample { has_sample = true }
	}
	testing.expect(t, has_pal, "palette has Select Flat Face")
	testing.expect(t, !has_sample, "palette has no sample commands")

	// Entering with no parts selected fails
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear selection")
	testing.expect(t, !app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "cannot enter flat face select with no parts")

	// Select only first part in Vector Space and enter flat face selection mode
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part0_id, additive = false}), "select part0")
	p0_idx := vector_space_find_by_id(&app.vector_space, part0_id)
	orig_face := app.vector_space.items[p0_idx].source_face_id
	cam_before := app.camera
	app.camera.distance = 9999.0
	testing.expect(t, app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "begin flat face select")
	testing.expect(t, app.flat_face_select_active, "flat_face_select_active true")
	testing.expect_value(t, app.selected_face, orig_face)
	testing.expect(t, math.abs(app.camera.distance - 9999.0) > 1.0, "camera fit on enter")
	_ = cam_before

	rp1 := app_build_render_params(&app, nil, nil)
	vis_c0 := 0
	vis_c1 := 0
	for bi in 0 ..< len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, u32(bi)) { continue }
		hidden := (rp1.curr_body_flags[bi] & BODY_FLAG_HIDDEN) != 0
		if snap.model.bodies[bi].component_idx == comp0 && !hidden { vis_c0 += 1 }
		if snap.model.bodies[bi].component_idx == comp1 && !hidden { vis_c1 += 1 }
	}
	testing.expect(t, vis_c0 == 1, "exactly one instance of selected component visible")
	testing.expect(t, vis_c1 == 0, "unselected component hidden in flat face selection mode")

	// Additively select second part -> both components show 1 instance each
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part1_id, additive = true}), "additive select part1")
	rp2 := app_build_render_params(&app, nil, nil)
	vis_c1_after := 0
	for bi in 0 ..< len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, u32(bi)) { continue }
		if snap.model.bodies[bi].component_idx == comp1 && (rp2.curr_body_flags[bi] & BODY_FLAG_HIDDEN) == 0 {
			vis_c1_after += 1
		}
	}
	testing.expect(t, vis_c1_after == 1, "newly selected component shows single instance")

	// Pick opposite face on part0, then Esc cancels & reverts to orig_face
	ca0 := snap.comp_analysis[comp0]
	target_face := (orig_face == ca0.default_front_face) ? ca0.default_back_face : ca0.default_front_face
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Face{item_id = FLAT_ITEM_NONE, face_id = target_face}), "set flat face")
	p0_idx = vector_space_find_by_id(&app.vector_space, part0_id)
	testing.expect_value(t, app.vector_space.items[p0_idx].source_face_id, target_face)

	in_esc := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_gui_frame(&app, in_esc)
	testing.expect(t, !app.flat_face_select_active, "Escape cancels flat face selection mode")
	p0_idx = vector_space_find_by_id(&app.vector_space, part0_id)
	testing.expect_value(t, app.vector_space.items[p0_idx].source_face_id, orig_face)

	// Re-enter, pick opposite face, Enter completes & keeps target_face
	testing.expect(t, app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "re-enter flat face select")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Face{item_id = FLAT_ITEM_NONE, face_id = target_face}), "set flat face again")
	in_ret := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, key_count = 1}
	in_ret.keys[0] = UI_Key_Event{vk = VK_RETURN}
	app_gui_frame(&app, in_ret)
	testing.expect(t, !app.flat_face_select_active, "Enter completes flat face selection mode")
	p0_idx = vector_space_find_by_id(&app.vector_space, part0_id)
	testing.expect_value(t, app.vector_space.items[p0_idx].source_face_id, target_face)

	// Clearing selection while active auto-cancels
	testing.expect(t, app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "enter before clear")
	testing.expect(t, app.flat_face_select_active, "active before clear")
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear selection")
	testing.expect(t, !app.flat_face_select_active, "auto-cancels when no parts selected")
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_rotate_edge_align_submode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "init app")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	part_id := FLAT_ITEM_NONE
	for &it in app.vector_space.items {
		if it.kind == .Part { part_id = it.id; break }
	}
	testing.expect(t, part_id != FLAT_ITEM_NONE, "part exists")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part_id, additive = false}), "select part")
	pidx := vector_space_find_by_id(&app.vector_space, part_id)
	app.vector_space.items[pidx].pos_mm = {120, 120}
	app.vector_space.items[pidx].rot_deg = 20.0
	vector_space_recompute_ids(&app.vector_space)

	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016})
	vr := app.ui.vector_rect
	vr_center := rect_center(vr)

	// Find a horizontal-at-0-deg edge on the part (currently tilted by 20 deg)
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	it := &app.vector_space.items[pidx]
	pp := &app.vector_space.proj_pool
	slot := proj_pool_slot(pp, it.proj_id)
	testing.expect(t, slot >= 0, "valid proj slot")
	pb := pp.bboxes[slot]
	base_pos, base_rot := flat_item_world_pose(&app.vector_space, it)
	horiz_mid_px, vertex_px := Vec2{}, Vec2{}
	found_h := false
	ls := int(pp.loop_start[slot])
	lp := pp.loops[ls]
	for si in 0 ..< int(lp.seg_count) {
		seg := pp.segs[int(lp.seg_start) + si]
		if Proj_Seg_Kind(seg.kind) != .Line { continue }
		if math.abs(seg.p1.y - seg.p0.y) < 1e-4 && math.abs(seg.p1.x - seg.p0.x) > 5.0 {
			wp0 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p0)
			wp1 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p1)
			vertex_px = vector_mm_to_screen(&app.vector_space,vr,wp0)
			horiz_mid_px = vector_mm_to_screen(&app.vector_space, vr, (wp0 + wp1) * 0.5)
			found_h = true
			break
		}
	}
	testing.expect(t, found_h, "found straight edge")
	app_begin_vector_transform(&app,vr_center)
	app_update_vector_transform(&app,vr_center+Vec2{35,10},true,false)
	testing.expect(t,draw_len(it.pos_mm-base_pos-Vec2_f64{35,0}/f64(app.vector_space.zoom)) < 1e-4)
	app_update_vector_transform(&app,vr_center+Vec2{30,20},true,false)
	testing.expect(t,draw_len(it.pos_mm-base_pos-Vec2_f64{25,25}/f64(app.vector_space.zoom)) < 1e-4)
	app_update_vector_transform(&app,vr_center+Vec2{5,50},true,false)
	testing.expect(t,draw_len(it.pos_mm-base_pos-Vec2_f64{0,50}/f64(app.vector_space.zoom)) < 1e-4)
	app.vec_axis_lock = .X
	app_update_vector_transform(&app,vr_center+Vec2{5,50},true,false)
	testing.expect(t,draw_len(it.pos_mm-base_pos-Vec2_f64{5,0}/f64(app.vector_space.zoom)) < 1e-4)
	app_process_keyboard(&app,UI_Input{mouse_pos = vr_center,key_count = 1,keys = {0 = UI_Key_Event{vk = 'Q'}}})
	mid, ok_mid := app_selection_midpoint(&app)
	testing.expect(t,ok_mid && app.vec_transform_active)
	center_px := vector_mm_to_screen(&app.vector_space,vr,mid)
	testing.expect(t,math.abs(center_px.x-vr_center.x)<0.01 && math.abs(center_px.y-vr_center.y)<0.01)
	app.vec_snap = {stage = .Origin}
	app_update_snap(&app,UI_Input{mouse_pos = horiz_mid_px,mouse_left_dn = true})
	testing.expect(t,app.vec_snap.stage == .Target)
	app_cancel_vector_transform(&app)
	rp_link := app_build_render_params(&app,nil,nil)
	testing.expect(t,rp_link.curr_body_flags[0] & BODY_FLAG_SELECTED != 0 && !app.selected_parts[0])
	app_begin_vector_transform(&app,vr_center,false,.Rotate)
	app_process_keyboard(&app,UI_Input{key_count = 1,keys = {0 = UI_Key_Event{vk = 'C'}}})
	app_update_snap(&app,UI_Input{mouse_pos = vertex_px,mouse_left_dn = true})
	testing.expect(t,app.vec_snap.stage == .Pivot)
	app_process_keyboard(&app,UI_Input{key_count = 1,keys = {0 = UI_Key_Event{vk = 'A'}}})
	app_update_snap(&app,UI_Input{mouse_pos = horiz_mid_px,mouse_left_dn = true})
	testing.expect(t,app.vec_snap.stage == .Target)
	app_update_snap(&app,UI_Input{mouse_pos = vertex_px+Vec2{500,0}})
	testing.expect(t,math.abs(math.sin(it.rot_deg*math.PI/180)) < 1e-5,"reference tracks the cursor")
	app_cancel_vector_transform(&app)
	testing.expect(t,math.abs(it.rot_deg-20) < 1e-6)

	// Enter R mode
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1, keys = {0 = UI_Key_Event{vk = 'R'}}})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate, "entered R mode")

	// Hold A over empty space -> no edge highlighted, rotation unchanged (20 deg)
	far_px := Vec2{vr.x0 + 12, vr.y0 + 12}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = far_px, a_held = true})
	testing.expect(t, app.vec_rot_align.active && !app.vec_rot_align.has_edge, "no edge highlighted in empty space")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 20.0) < 1e-6, "rotation unchanged when nothing highlighted")

	// Hover tilted horizontal edge while holding A -> original stays at 20 deg, ghost preview computes -20 deg alignment
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = horiz_mid_px, a_held = true})
	testing.expect(t, app.vec_rot_align.has_edge && app.vec_rot_align.target_horiz, "edge highlighted and aligned horizontally")
	testing.expect(t, math.abs(app.vec_rot_align.delta_deg - (-20.0)) < 1e-6, "preview delta is -20 deg")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 20.0) < 1e-6, "original remains unrotated during A preview")

	// Release A (at same mouse pos) -> applies alignment and maintains 0 deg
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = horiz_mid_px, a_held = false})
	testing.expect(t, !app.vec_rot_align.active, "exited A sub-mode on release")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "alignment applied and maintained after releasing A")

	// Confirm R mode
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = horiz_mid_px, mouse_left_dn = true})
	testing.expect(t, !app.vec_transform_active, "confirmed R mode")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "confirmed alignment")

	// Test vertical-closest alignment (75 deg -> 90 deg)
	app.vector_space.items[pidx].rot_deg = 75.0
	vector_space_recompute_ids(&app.vector_space)
	base_pos, base_rot = flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
	edge75_px := Vec2{}
	for si in 0 ..< int(lp.seg_count) {
		seg := pp.segs[int(lp.seg_start) + si]
		if Proj_Seg_Kind(seg.kind) != .Line { continue }
		if math.abs(seg.p1.y - seg.p0.y) < 1e-4 && math.abs(seg.p1.x - seg.p0.x) > 5.0 {
			wp0 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p0)
			wp1 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p1)
			edge75_px = vector_mm_to_screen(&app.vector_space, vr, (wp0 + wp1) * 0.5)
			break
		}
	}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1, keys = {0 = UI_Key_Event{vk = 'R'}}})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = edge75_px, a_held = true})
	testing.expect(t, app.vec_rot_align.has_edge && !app.vec_rot_align.target_horiz, "75 deg edge aligns vertically")
	testing.expect(t, math.abs(app.vec_rot_align.delta_deg - 15.0) < 1e-6, "preview delta is +15 deg")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 75.0) < 1e-6, "original stays at 75 deg during preview")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = edge75_px, a_held = false})
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 90.0) < 1e-6, "rot_deg snaps to 90 deg on release A")
	app_cancel_vector_transform(&app)
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_free_orbit_camera :: proc(t: ^testing.T) {
	cam := camera_default()
	// Multi-axis 3-DOF free orbit past +-90 deg pitch + roll
	for _ in 0 ..< 12 {
		camera_free_orbit(&cam, 0.25, 0.35, 0.18)
	}
	testing.expect(t, cam.has_basis, "free orbit uses orthonormal basis")
	r, u, f := camera_basis(cam)
	testing.expect(t, math.abs(length32(r) - 1.0) < 1e-4, "right unit length")
	testing.expect(t, math.abs(length32(u) - 1.0) < 1e-4, "up unit length")
	testing.expect(t, math.abs(length32(f) - 1.0) < 1e-4, "fwd unit length")
	testing.expect(t, math.abs(dot32(r, u)) < 1e-4, "right perp up")
	testing.expect(t, math.abs(dot32(r, f)) < 1e-4, "right perp fwd")
	testing.expect(t, math.abs(dot32(u, f)) < 1e-4, "up perp fwd")

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", context.allocator), "init app")
	defer app_destroy(&app)
	testing.expect(t, app_execute_command(&app, Cmd_Orbit_Camera{dyaw = 0.2, dpitch = 0.4, droll = 0.3}), "orbit with roll")
	testing.expect(t, app.camera.has_basis, "basis enabled after Cmd_Orbit_Camera")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Camera{yaw_deg = 45, pitch_deg = 30, distance = 200}), "set camera")
	testing.expect(t, !app.camera.has_basis, "Cmd_Set_Camera resets has_basis")
	testing.expect(t, app_execute_command(&app, Cmd_Orbit_Camera{droll = 0.5}), "roll only")
	testing.expect(t, app.camera.has_basis, "basis enabled after roll")
	testing.expect(t, app_execute_command(&app, Cmd_Reset_Camera{}), "reset camera")
	testing.expect(t, !app.camera.has_basis, "Cmd_Reset_Camera resets has_basis")
}
@(test)
test_align_large_selection :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, ".build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "select part 1")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	vs := &app.vector_space
	part := vs.items[vector_space_find_by_body(vs, 0)]
	clear(&vs.items)
	for i in 0 ..< 10000 {
		part.id = u32(i+1)
		part.part_group_id = part.id
		part.selected = true
		part.pos_mm = {f64(i), f64(i)}
		part.rot_deg = 37
		part.host_sheet_id = FLAT_ITEM_NONE
		append(&vs.items, part)
	}
	vector_space_recompute_ids(vs)
	start := timer_start()
	moved, ok := align_selected(&app,.Left)
	fmt.printf("10k align %.3f ms\n", timer_elapsed_ms(start))
	testing.expect(t, ok && moved == 9999)
	for &it, i in vs.items {
		if math.abs(it.pos_mm.x) > 1e-8 || it.pos_mm.y != f64(i) {
			testing.expect(t, false, "incorrect aligned position")
			break
		}
	}
	start = timer_start()
	moved, ok = align_selected(&app,.Bottom)
	fmt.printf("10k cached align %.3f ms\n", timer_elapsed_ms(start))
	testing.expect(t, ok && moved == 9999)
	for &it in vs.items {
		if math.abs(it.pos_mm.y - 9999) > 1e-8 || it.bounds_rot_deg != 37 {
			testing.expect(t, false, "incorrect cached alignment")
			break
		}
	}
}

@(test)
test_instructions_canvas_pointer :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&app,Cmd_Instr{action=.New_Step}))
	s := &app.instr
	c := &s.board
	c.rect,c.pan,c.zoom = {100,100,900,700},{20,30},2
	camera := s.views[0].camera
	pump :: proc(a: ^App_State) {
		instr_canvas_input(a,a.panels.focused)
		_ = app_drain_commands(a)
	}
	app.ui.input = {mouse_pos={200,200},mouse_left_dn=true,mouse_left=true}
	pump(&app)
	app.ui.input = {mouse_pos={280,240},mouse_left_up=true}
	pump(&app)
	testing.expect(t,s.views[0].pos == Vec2_f64{40,20})
	app.ui.input = {mouse_pos={280,240},mouse_left_dn=true,mouse_left=true}
	pump(&app)
	app.ui.input = {mouse_pos={340,400},mouse_right_dn=true}
	pump(&app)
	testing.expect(t,c.moving == .None && s.views[0].pos == Vec2_f64{40,20})
	local := Vec2{180,140}
	anchor := (local-c.pan)/c.zoom
	app.ui.input = {mouse_pos={280,240},mouse_wheel=1}
	pump(&app)
	err := (local-c.pan)/c.zoom-anchor
	testing.expect(t,c.zoom > 2 && math.abs(err.x)+math.abs(err.y) < 0.001)
	testing.expect(t,camera == s.views[0].camera)
}

@(test)
test_instructions_camera_group :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Instructions}))
	s := &app.instr
	for action in ([]Instr_Action{.New_Step,.Duplicate,.Duplicate}) {
		testing.expect(t,app_execute_command(&app,Cmd_Instr{action=action}))
	}
	testing.expect(t,app_execute_command(&app,Cmd_Instr{action=.Select,id=1,add=true}))
	old := s.views[1].camera
	for end in ([]Instr_Action{.Cancel,.Finish}) {
		testing.expect(t,app_execute_command(&app,Cmd_Instr{action=.Begin}))
		testing.expect(t,app_execute_command(&app,Cmd_Orbit_Camera{dyaw=0.15,droll=0.1}))
		testing.expect(t,app_execute_command(&app,Cmd_Pan_Camera{dx_px=16,dy_px=20,vp_h=200}))
		testing.expect(t,s.views[0].camera == s.views[2].camera && s.views[0].camera.target != old.target)
		testing.expect(t,s.views[1].camera == old)
		testing.expect(t,app_execute_command(&app,Cmd_Instr{action=end}))
		testing.expect(t,!s.dragging && (s.views[0].camera == old) == (end == .Cancel))
	}
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,s.selected[0] && !s.selected[1] && s.selected[2])
	for v in s.views { testing.expect(t,v.camera == old) }
}

@(test)
test_diagnostics_logging_and_rotation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	test_dir := ".build/out/test_diag_logs"
	_ = os.make_directory_all(test_dir)

	// Seed 5 dummy log files so rotation (max_log_files = 3) prunes older ones.
	for i in 0 ..< 5 {
		p := fmt.tprintf("%s/plypilot_20200101_00000%d_pid1.log", test_dir, i)
		_ = os.write_entire_file(p, transmute([]u8)string("old\n"))
	}

	ok := diag_init(Diag_Config{
		log_dir               = test_dir,
		crash_dir             = test_dir,
		min_level             = .Info,
		file_enabled          = true,
		stderr_enabled        = false,
		install_crash_handler = false,
		max_log_files         = 3,
	})
	testing.expect(t, ok)

	log_path := strings.clone(diag_get_log_path(), context.temp_allocator)
	testing.expect(t, len(log_path) > 0)

	log_debug("filtered_debug_sentinel")
	log_info("hello_info_sentinel %d", 42)
	log_warn("hello_warn_sentinel")
	log_error("hello_error_sentinel")
	diag_record_status("ui_status_sentinel")
	diag_flush()

	// Check in-memory ring buffer snapshot
	ring_buf: [4096]u8
	ring_n := diag_copy_recent_logs(ring_buf[:])
	ring_str := string(ring_buf[:ring_n])
	testing.expect(t, !strings.contains(ring_str, "filtered_debug_sentinel"))
	testing.expect(t, strings.contains(ring_str, "hello_info_sentinel 42"))
	testing.expect(t, strings.contains(ring_str, "hello_warn_sentinel"))
	testing.expect(t, strings.contains(ring_str, "hello_error_sentinel"))
	testing.expect(t, strings.contains(ring_str, "[UI] ui_status_sentinel"))

	diag_shutdown()

	// Verify session log file on disk contains header, messages, and footer
	raw, rerr := os.read_entire_file(log_path, context.temp_allocator)
	testing.expect(t, rerr == nil)
	file_str := string(raw)
	testing.expect(t, strings.contains(file_str, "Ply-Pilot session started"))
	testing.expect(t, strings.contains(file_str, "hello_info_sentinel 42"))
	testing.expect(t, strings.contains(file_str, "hello_error_sentinel"))
	testing.expect(t, strings.contains(file_str, "Ply-Pilot session ended"))

	// Restore default stderr logging for subsequent tests
	g_diag.stderr_enabled = true
}

@(test)
test_diagnostics_crash_report_and_minidump :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	test_dir := ".build/out/test_diag_crash"
	_ = os.make_directory_all(test_dir)

	_ = diag_init(Diag_Config{
		log_dir               = test_dir,
		crash_dir             = test_dir,
		min_level             = .Debug,
		file_enabled          = true,
		stderr_enabled        = false,
		install_crash_handler = false,
	})
	defer {
		diag_shutdown()
		g_diag.stderr_enabled = true
	}

	diag_set_last_command("Cmd_Export_SVG")
	diag_set_active_project("tests/golden/sample.plyp")
	log_info("breadcrumb_before_dump")

	// 1. Test synthetic Windows exception report + real minidump generation
	er := windows.EXCEPTION_RECORD{
		ExceptionCode    = 0xC0000005,
		ExceptionAddress = rawptr(uintptr(0x00007FF712345678)),
		NumberParameters = 2,
	}
	er.ExceptionInformation[0] = rawptr(uintptr(1)) // write violation
	er.ExceptionInformation[1] = rawptr(uintptr(0x0000000000000040))

	ctx := windows.CONTEXT{
		Rip    = 0x00007FF712345678,
		Rsp    = 0x0000001234567890,
		Rax    = 0xDEADBEEFCAFEBABE,
		EFlags = 0x00010246,
	}
	ep := windows.EXCEPTION_POINTERS{
		ExceptionRecord = &er,
		ContextRecord   = &ctx,
	}

	res := diag_write_crash_artifacts("Synthetic Unit Test Crash", &ep, test_dir, "synthetic_crash", true, 1, true)
	testing.expect(t, res.ok)
	testing.expect(t, res.minidump_written)

	report_path := string(res.report_path[:res.report_path_len])
	dmp_path := string(res.minidump_path[:res.minidump_path_len])

	rep_bytes, rep_err := os.read_entire_file(report_path, context.temp_allocator)
	testing.expect(t, rep_err == nil)
	rep := string(rep_bytes)
	testing.expect(t, strings.contains(rep, "EXCEPTION_ACCESS_VIOLATION"))
	testing.expect(t, strings.contains(rep, "write at 0x0000000000000040"))
	testing.expect(t, strings.contains(rep, "RAX=0xDEADBEEFCAFEBABE"))
	testing.expect(t, strings.contains(rep, "Last Command:   Cmd_Export_SVG"))
	testing.expect(t, strings.contains(rep, "Active Project: tests/golden/sample.plyp"))
	testing.expect(t, strings.contains(rep, "--- Stack Trace"))
	testing.expect(t, strings.contains(rep, "breadcrumb_before_dump"))

	// Verify minidump file starts with valid Windows MDMP signature ("MDMP")
	dmp_bytes, dmp_err := os.read_entire_file(dmp_path, context.temp_allocator)
	testing.expect(t, dmp_err == nil && len(dmp_bytes) >= 32)
	testing.expect(t, string(dmp_bytes[:4]) == "MDMP")

	// 2. Test manual diagnostic dump via Cmd_Diag_Dump
	app: App_State
	if !app_init(&app, true, 0, nil, nil) { testing.expect(t, false); return }
	defer app_destroy(&app)
	manual_base := fmt.tprintf("%s/manual_dump", test_dir)
	testing.expect(t, app_execute_command(&app, Cmd_Diag_Dump{out_path = manual_base, include_minidump = false}))
	testing.expect(t, os.is_file(fmt.tprintf("%s.txt", manual_base)))
}

@(test)
test_compute_pool_ring_cancel_and_dual_scratch :: proc(t: ^testing.T) {
	pool: Compute_Pool
	if !testing.expect(t, worker_pool_init(&pool, 4)) { return }
	defer worker_pool_destroy(&pool)

	// 1. Enqueue 8 jobs back-to-back into the 16-slot ring buffer; cancel half via cancel_epoch.
	Ring_Job :: struct {
		slot:  int,
		order: ^[8]i32,
		seq:   ^i32,
		ok:    ^[8]bool,
	}
	order: [8]i32
	ran: [8]bool
	seq: i32 = 0
	epoch: u64 = 1
	jobs: [8]Ring_Job
	for i in 0 ..< 8 {
		jobs[i] = Ring_Job{slot = i, order = &order, seq = &seq, ok = &ran}
	}
	ring_fn :: proc(ud: rawptr) {
		j := cast(^Ring_Job)ud
		// Exercise dual scratch arenas: allocate in scratch[1], reset scratch[0], read scratch[1].
		buf := make([]u32, 64, lane_scratch())
		for &v, k in buf { v = u32(j.slot * 100 + k) }
		free_all(context.temp_allocator)
		valid := buf[0] == u32(j.slot * 100) && buf[63] == u32(j.slot * 100 + 63)
		lane_sync()
		if lane_idx() == 0 {
			j.seq^ += 1
			j.order[j.slot] = j.seq^
			j.ok[j.slot] = valid
		}
	}
	// Dispatch 4 with stale epoch 0 (already cancelled) and 4 with live epoch 1.
	for i in 0 ..< 8 {
		exp := (i % 2 == 0) ? u64(1) : u64(0)
		testing.expect(t, worker_pool_dispatch(&pool, Job_Request{
			kind           = .Custom,
			proc_fn        = ring_fn,
			user_data      = &jobs[i],
			cancel_epoch   = &epoch,
			expected_epoch = exp,
		}))
	}
	worker_pool_wait_idle(&pool)
	testing.expect_value(t, worker_pool_active_job(&pool), Job_Kind.None)
	testing.expect_value(t, seq, i32(4))
	for i in 0 ..< 8 {
		if i % 2 == 0 {
			testing.expect(t, ran[i] && order[i] == i32(i/2 + 1))
		} else {
			testing.expect(t, !ran[i] && order[i] == 0)
		}
	}
}

@(test)
test_io_worker_serial_order_and_overlap :: proc(t: ^testing.T) {
	io: IO_Worker
	if !testing.expect(t, io_worker_init(&io)) { return }
	defer io_worker_destroy(&io)

	IO_Step :: struct {
		val:   i32,
		log:   ^[6]i32,
		count: ^i32,
	}
	log_buf: [6]i32
	count: i32 = 0
	steps: [6]IO_Step
	for i in 0 ..< 6 {
		steps[i] = IO_Step{val = i32(i + 1), log = &log_buf, count = &count}
	}
	io_fn :: proc(ud: rawptr) {
		s := cast(^IO_Step)ud
		lane_progress_set_total(6)
		// Verify temp_allocator and secondary scratch are usable on IO_Worker
		tmp := make([]u8, 256, context.temp_allocator)
		alt := make([]u8, 256, lane_scratch())
		tmp[0] = u8(s.val)
		alt[0] = u8(s.val)
		if tmp[0] == alt[0] {
			idx := s.count^
			s.log[idx] = s.val
			s.count^ = idx + 1
		}
		lane_progress_add(1)
	}
	for i in 0 ..< 6 {
		testing.expect(t, io_worker_dispatch(&io, Job_Request{
			kind      = .Save_Project,
			proc_fn   = io_fn,
			user_data = &steps[i],
		}))
	}
	io_worker_wait_idle(&io)
	testing.expect(t, !io_worker_is_busy(&io))
	testing.expect_value(t, count, i32(6))
	for i in 0 ..< 6 {
		testing.expect_value(t, log_buf[i], i32(i + 1))
	}
}

@(test)
test_artifact_cache_lru_and_budget :: proc(t: ^testing.T) {
	c: Artifact_Cache
	ac_init(&c, max_entries = 8, max_bytes = 4096)
	defer ac_destroy(&c)

	// Insert 4 slices of 1024 bytes each (exact budget = 4096 bytes)
	keys: [5]AC_Key
	payload: [256]u32
	for i in 0 ..< 5 {
		h := ac_hash_begin(.Custom)
		ac_hash_val(&h, i)
		keys[i] = ac_hash_finish(h)
	}
	for i in 0 ..< 4 {
		for &v, k in payload { v = u32(i * 1000 + k) }
		stored := ac_put_slice(&c, keys[i], payload[:])
		testing.expect_value(t, len(stored), 256)
	}
	testing.expect_value(t, c.count, 4)
	testing.expect_value(t, c.used_bytes, 4096)

	// Touch key 0 so key 1 becomes the LRU victim
	hit0, ok0 := ac_get_slice(&c, keys[0], u32)
	testing.expect(t, ok0 && len(hit0) == 256 && hit0[0] == 0 && hit0[255] == 255)

	// Inserting key 4 must evict key 1 (LRU), keeping key 0
	for &v, k in payload { v = u32(4000 + k) }
	_ = ac_put_slice(&c, keys[4], payload[:])
	testing.expect_value(t, c.count, 4)
	testing.expect(t, c.used_bytes <= 4096 && c.evictions >= 1)
	_, ok1 := ac_get_slice(&c, keys[1], u32)
	testing.expect(t, !ok1, "LRU entry should be evicted")
	hit0_again, ok0_again := ac_get_slice(&c, keys[0], u32)
	testing.expect(t, ok0_again && hit0_again[0] == 0, "recently touched entry should remain")
	hit4, ok4 := ac_get_slice(&c, keys[4], u32)
	testing.expect(t, ok4 && hit4[0] == 4000)
}

@(test)
test_string_pool_hash_and_rebuild :: proc(t: ^testing.T) {
	sp: String_Pool
	str_pool_init(&sp)
	defer str_pool_destroy(&sp)

	ids: [300]u32
	for i in 0 ..< 300 {
		s := fmt.tprintf("component_token_%04d_payload", i)
		ids[i] = str_pool_intern(&sp, s)
		testing.expect(t, ids[i] == u32(i + 1))
	}
	// Deduplication via open-addressed hash table
	for i in 0 ..< 300 {
		s := fmt.tprintf("component_token_%04d_payload", i)
		testing.expect_value(t, str_pool_intern(&sp, s), ids[i])
	}
	// Rebuilding the bucket index (as done on .plyp load) preserves exact O(1) lookup & IDs
	clear(&sp.buckets)
	str_pool_rebuild_index(&sp)
	for i in 0 ..< 300 {
		s := fmt.tprintf("component_token_%04d_payload", i)
		testing.expect_value(t, str_pool_get(&sp, ids[i]), s)
		testing.expect_value(t, str_pool_intern(&sp, s), ids[i])
	}
}

test_engraving_closed :: proc(ct: ^Contour_Table,idx: int) -> bool {
	for p in ct.paths {
		if !p.closed { continue }
		for end in ct.order[p.first:p.first+p.count] { if end/2 == idx { return true } }
	}
	return false
}

@(test)
test_contour_closure :: proc(t: ^testing.T) {
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)

	// Add 1 closed rectangle (4 lines) + 1 open line + 1 circle directly into vs.curves
	rect := [4]Draw_Curve{
		{a = {0, 0}, b = {20, 0}, layer = .Engrave},
		{a = {20, 0}, b = {20, 10}, layer = .Engrave},
		{a = {20, 10}, b = {0, 10}, layer = .Engrave},
		{a = {0, 10}, b = {0, 0}, layer = .Engrave},
	}
	for c in rect {
		vs.next_item_id += 1
		append(&vs.curves, art_from_draw(&vs,c, vs.next_item_id))
	}
	vs.next_item_id += 1
	append(&vs.curves, art_from_draw(&vs,Draw_Curve{a = {50, 0}, b = {80, 0}, layer = .Score}, vs.next_item_id))
	vs.next_item_id += 1
	append(&vs.curves, art_from_draw(&vs,Draw_Curve{kind = .Circle, a = {110, 0}, b = {110, 0}, u = {100, 0}, v = {2 * math.PI, 0}, layer = .Engrave}, vs.next_item_id))
	vector_space_recompute_ids(&vs)

	contour_table_sync(&vs)
	ct := &vs.contours
	testing.expect_value(t,test_engraving_closed(ct,0),true)
	testing.expect_value(t,test_engraving_closed(ct,4),false)
	testing.expect_value(t,test_engraving_closed(ct,5),true)
	// Breaking one corner opens the rectangle while the circle stays closed.
	art_break_end(&vs,0,0)
	vs.art_nodes[vs.curves[0].ends[0]].position.x += 1
	vector_space_recompute_ids(&vs)
	contour_table_sync(&vs)
	testing.expect_value(t,test_engraving_closed(ct,0),false)
	testing.expect_value(t,test_engraving_closed(ct,5),true)
}

@(test)
test_engrave_retraced_outline :: proc(t: ^testing.T) {
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)
	edges := [?]Draw_Curve{
		{a={0,0},b={5,0}}, {a={5,0},b={5,5}}, {a={5,5},b={0,0}},
		{a={5,5},b={5,0}}, {a={5,0},b={0,0}},
		{a={1,1},b={2,1}}, {kind=.Circle,a={3,2},u={3,1}},
	}
	for c,i in edges {
		ac := art_from_draw(&vs,c,u32(i+1))
		ac.layer,ac.compound,ac.group = .Engrave,1,2
		append(&vs.curves,ac)
	}
	contour_table_sync(&vs)
	ct := &vs.contours
	for i in 0 ..< len(edges) {
		testing.expect_value(t,test_engraving_closed(ct,i),i < 3 || i == 6)
	}
	// Neither a score nor an edge in another island closes the triangle.
	resize(&vs.curves,3)
	vs.curves[1].layer = .Score
	contour_table_sync(&vs)
	testing.expect_value(t,test_engraving_closed(ct,0),false)
	vs.curves[1].layer,vs.curves[1].island = .Engrave,1
	vs.contours.valid = false
	vector_space_recompute_ids(&vs)
	contour_table_sync(&vs)
	testing.expect_value(t,test_engraving_closed(ct,0),false)
}

@(test)
test_node_edit_engraving :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	edges := [?]Draw_Curve{
		{a={0,0},b={10,0},layer=.Engrave},
		{a={10,0},b={10,10},layer=.Engrave},
		{a={10,10},b={0,3},layer=.Engrave},
		{kind=.Cubic,a={30,0},u={32,2},v={35,2},b={37,0},layer=.Engrave},
	}
	path_insert(vs,edges[:],false)
	vector_space_clear_selection(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	contour_table_sync(vs)
	ct := &vs.contours
	testing.expect_value(t,test_engraving_closed(ct,0),false)
	// Joining two loose ends closes the path, even though the edge count is unchanged.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={0,3}}))
	app_begin_vector_transform(&app,{})
	app.draw.preview = {action=.Transform,scale=1,drag={0,-3},join_endpoint=true,snap_point={0,0}}
	edited := [1]Draw_Curve{path_preview(art_to_draw(vs,&vs.curves[2]),app.draw.preview)}
	snap := path_preview_contours(&app,app.vec_edit_slots[:],edited[:])
	testing.expect_value(t,test_engraving_closed(snap,0),true)
	app_cancel_vector_transform(&app)
	testing.expect_value(t,test_engraving_closed(ct,0),false)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={0,-3},join_endpoint=true,snap_point={0,0}}))
	testing.expect_value(t,test_engraving_closed(ct,0),true)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,test_engraving_closed(ct,0),false)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t,test_engraving_closed(ct,0),true)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={0,0}}))
	before := app.undo_cursor
	app_begin_vector_transform(&app,{})
	app.draw.preview = {action=.Transform,scale=1,drag={1,2}}
	app_cancel_vector_transform(&app)
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends[0]].position,Vec2_f64{})
	testing.expect_value(t,app.undo_cursor,before)
	app_begin_vector_transform(&app,{})
	app.draw.preview = {action=.Transform,scale=1,drag={1,2}}
	app_confirm_vector_transform(&app)
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends[0]].position,Vec2_f64{1,2})
	testing.expect_value(t,vs.art_nodes[vs.curves[2].ends[1]].position,vs.art_nodes[vs.curves[0].ends[0]].position)
	testing.expect_value(t,app.undo_cursor,before+1)
	testing.expect_value(t,test_engraving_closed(ct,0),true)
	// Collapsing the last edge must also reject the valid first edge.
	testing.expect(t,!app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={9,8}}))
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends[0]].position,Vec2_f64{1,2})
	testing.expect_value(t,vs.art_nodes[vs.curves[2].ends[1]].position,vs.art_nodes[vs.curves[0].ends[0]].position)
	testing.expect_value(t,app.undo_cursor,before+1)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={32,2}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={0,5}}))
	testing.expect_value(t,vs.curves[3].u,Vec2_f64{32,7})
	testing.expect_value(t,vs.art_nodes[vs.curves[3].ends[0]].position,edges[3].a)
	testing.expect_value(t,test_engraving_closed(ct,0),true)
	// The headless pick-and-drag command uses the same shared point.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={1,2},drag={1,0},free=true}))
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends[0]].position,Vec2_f64{2,2})
	testing.expect_value(t,vs.art_nodes[vs.curves[2].ends[1]].position,vs.art_nodes[vs.curves[0].ends[0]].position)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Mode,mode=4}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,5}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Layer,layer=.Score}))
	testing.expect_value(t,test_engraving_closed(ct,0),false)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Layer,layer=.Engrave}))
	testing.expect_value(t,test_engraving_closed(ct,0),true)
}

@(test)
test_i1_four_stage_input_routing_and_modals :: proc(t: ^testing.T) {
	app: App_State
	testing.expect(t, app_init(&app, true, 1))
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)

	app.ui.has_vector_rect = true
	app.ui.vector_rect = {0, 0, 800, 600}
	vs := &app.vector_space
	vs.next_item_id += 1
	cid := vs.next_item_id
	c := art_from_draw(vs,Draw_Curve{a = {10, 10}, b = {60, 10}, selected = true, layer = .Engrave}, cid)
	append(&vs.curves, c)
	vs.selected_item = cid
	vector_space_recompute_ids(vs)

	send_key :: proc(app: ^App_State, ke: UI_Key_Event) -> Input_Queue {
		inp := UI_Input{mouse_pos = {200, 200}, key_count = 1, keys = {0 = ke}}
		q := app_process_keyboard_events(app, inp)
		_ = app_drain_commands(app)
		return q
	}

	// Stage 1 (Text): Inspector inline edit consumes typing & editing keys before studio shortcuts
	app_inspector_begin_edit(&app, .Pos_X, cid, "10.00")
	testing.expect_value(t, app_active_modal(&app), Active_Modal.Text_Inspector)
	testing.expect(t, app_is_text_modal(app_active_modal(&app)))
	q0 := send_key(&app, UI_Key_Event{vk = 'G', char_rune = 'g'})
	testing.expect(t, q0.count == 1 && q0.events[0].consumed)
	testing.expect(t, !app.vec_transform_active, "Stage 1 text must block Stage 4 Move ('G')")
	send_key(&app, UI_Key_Event{vk = VK_ESCAPE})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.None)

	// Stage 4 -> Stage 2 (Modal): 'G' enters Move transform, then 'T' is swallowed by modal, 'X' locks axis, Esc exits
	send_key(&app, UI_Key_Event{vk = 'G'})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.Modal_Transform)
	send_key(&app, UI_Key_Event{vk = 'X'})
	testing.expect_value(t, app.vec_axis_lock, Vec_Axis_Lock.X)
	send_key(&app, UI_Key_Event{vk = 'T'})
	testing.expect(t, !app.vec_pattern.active, "Stage 2 Transform modal must block Stage 4 Pattern ('T')")
	send_key(&app, UI_Key_Event{vk = VK_ESCAPE})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.None)

	// Stage 3 (Global): Space opens Command Palette, Stage 1 consumes subsequent typing, Esc closes
	send_key(&app, UI_Key_Event{vk = VK_SPACE})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.Text_Palette)
	send_key(&app, UI_Key_Event{vk = 'V', char_rune = 'v'})
	testing.expect(t, !app.visual_mode, "Palette text input must not leak to Visual chord")
	testing.expect_value(t, ui_text_input_str(&app.palette.input), "v")
	send_key(&app, UI_Key_Event{vk = VK_ESCAPE})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.None)

	// Stage 4 (Studio): 'V' opens Visual chord when no text/modal is active
	send_key(&app, UI_Key_Event{vk = 'V'})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.Modal_Visual_Chord)
	send_key(&app, UI_Key_Event{vk = VK_ESCAPE})
	testing.expect_value(t, app_active_modal(&app), Active_Modal.None)
}

@(test)
test_c3_preview_delta_and_ok_delta_undo :: proc(t: ^testing.T) {
	app: App_State
	testing.expect(t, app_init(&app, true, 1))
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)

	app.ui.has_vector_rect = true
	app.ui.vector_rect = {0, 0, 800, 600}
	vs := &app.vector_space

	// Populate 2,000 curves and select only curve 0
	for i in 0 ..< 2000 {
		vs.next_item_id += 1
		x := f64(i * 10)
		append(&vs.curves, art_from_draw(vs,Draw_Curve{a = {x, 0}, b = {x + 5, 0}, selected = (i == 0), layer = .Engrave}, vs.next_item_id))
	}
	vs.selected_item = vs.curves[0].id
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app, set_as_clean_baseline = true)
	base_cursor := app.undo_cursor
	orig_a := vs.art_nodes[vs.curves[0].ends[0]].position
	orig_b := vs.art_nodes[vs.curves[0].ends[1]].position

	// 1. Preview_Delta + clean cancel leaves committed document and undo stack untouched
	app_begin_vector_transform(&app, {100, 100})
	testing.expect_value(t, app.preview.kind, Preview_Kind.Move)
	app_update_vector_transform(&app, {150, 120}, false, false)
	app_cancel_vector_transform(&app)
	testing.expect_value(t, app.preview.kind, Preview_Kind.None)
	testing.expect_value(t, vs.art_nodes[vs.curves[0].ends[0]].position, orig_a)
	testing.expect_value(t, vs.art_nodes[vs.curves[0].ends[1]].position, orig_b)
	testing.expect_value(t, app.undo_cursor, base_cursor)

	// 2. O(K) Delta Undo for Translate and Rotate on 1 of 2,000 curves
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {25, -10}}))
	e1 := &app.undo_stack[app.undo_cursor]
	testing.expect_value(t, len(e1.deltas), 1)
	testing.expect_value(t, len(e1.items), 0)
	after_move_a := vs.art_nodes[vs.curves[0].ends[0]].position
	testing.expect(t, math.abs(after_move_a.x - (orig_a.x + 25)) < 1e-9 && math.abs(after_move_a.y - (orig_a.y - 10)) < 1e-9)

	testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90}))
	e2 := &app.undo_stack[app.undo_cursor]
	testing.expect_value(t, len(e2.deltas), 1)
	testing.expect_value(t, len(e2.items), 0)
	after_rot_a := vs.art_nodes[vs.curves[0].ends[0]].position
	after_rot_b := vs.art_nodes[vs.curves[0].ends[1]].position

	// 3. O(K) single-step Undo x2 and Redo x2 roundtrip exact coordinates
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}))
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.x - after_move_a.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.y - after_move_a.y) < 1e-9)
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}))
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.x - orig_a.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.y - orig_a.y) < 1e-9)
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[1]].position.x - orig_b.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[1]].position.y - orig_b.y) < 1e-9)

	testing.expect(t, app_execute_command(&app, Cmd_Redo{}))
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.x - after_move_a.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.y - after_move_a.y) < 1e-9)
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}))
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.x - after_rot_a.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.y - after_rot_a.y) < 1e-9)
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[1]].position.x - after_rot_b.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[1]].position.y - after_rot_b.y) < 1e-9)

	// 4. Interactive confirm routes through Cmd_Commit_Transform and produces an O(K) delta entry
	cmd_before := app.command_count
	app_begin_vector_transform(&app, {100, 100})
	app_update_vector_transform(&app, {120, 100}, false, false, app.vec_transform_start_mm + {15, 5}, true)
	app_confirm_vector_transform(&app)
	testing.expect(t, app.command_count == cmd_before + 1)
	e3 := &app.undo_stack[app.undo_cursor]
	testing.expect_value(t, len(e3.deltas), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}))
	testing.expect(t, math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.x - after_rot_a.x) < 1e-9 && math.abs(vs.art_nodes[vs.curves[0].ends[0]].position.y - after_rot_a.y) < 1e-9)

	// 5. Inspector scrub live preview keeps committed artwork curves immutable
	saved_a := vs.art_nodes[vs.curves[0].ends[0]].position
	app.inspector_edit.scrub_field = .Pos_X
	app.inspector_edit.scrub_delta = 33.0
	ui_begin_frame(&app.ui, UI_Input{viewport_w = 800, viewport_h = 600})
	dl := Vector_2D_Draw_List{verts = app_vector_vertices(&app)}
	app_emit_inspector_preview(&app, app.ui.vector_rect, &dl)
	app.inspector_edit.scrub_field = .None
	testing.expect_value(t, vs.art_nodes[vs.curves[0].ends[0]].position, saved_a)
}

@(test)
test_k3_gpu_stencil_even_odd_and_masked_fills :: proc(t: ^testing.T) {
	app: App_State
	testing.expect(t, app_init(&app, true, 1))
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)

	W :: u32(512)
	H :: u32(320)
	vr := Rect{0, 0, f32(W), f32(H)}
	app.ui.has_vector_rect, app.ui.vector_rect = true, vr
	app.ui.has_design_rect = false
	ui_begin_frame(&app.ui, UI_Input{viewport_w = f32(W), viewport_h = f32(H)})
	if !testing.expect(t, render_init_headless(&app.renderer, W, H, &app.ui.font)) { return }

	vs := &app.vector_space
	vs.zoom = 1.0
	vs.pan_mm = {-28.0, -28.0} // vector_mm_to_screen(p) == p exactly!

	rgba := make([]u8, int(W) * int(H) * 4, context.temp_allocator)
	sample_px :: proc(buf: []u8, w: u32, x, y: int) -> [4]u8 {
		i := (y * int(w) + x) * 4
		return {buf[i], buf[i + 1], buf[i + 2], buf[i + 3]}
	}
	px_close :: proc(a, b: [4]u8, tol := 4) -> bool {
		return abs(int(a[0]) - int(b[0])) <= tol &&
			abs(int(a[1]) - int(b[1])) <= tol &&
			abs(int(a[2]) - int(b[2])) <= tol
	}

	// 1. Overlapping rectangles (even-odd stencil-invert parity) + Annulus (Circle inside Circle) + Masked Engrave
	k3_frame_begin(&app.k3, app.allocator)
	app.k3.cb.zoom = vs.zoom
	k3_encode_fill_batch :: proc(k: ^K3_Frame_List,v: ^Vector_Space_State,rect: Rect,edges: []Draw_Curve,color: u32,mask := K3_Range{}) -> K3_Range {
		span := k3_pack_edges(k,edges)
		pose := k3_placement(v,rect,{},0)
		k3_emit(k,.Material,mask,pose)
		k3_emit(k,mask == {} ? .Fill : .Fill_Material,span,pose)
		k3_emit(k,.Material,mask,pose)
		k3_cover(k,rect,color)
		return span
	}
	rect_edges := proc(x0, y0, x1, y1: f64, dst: ^[dynamic]Draw_Curve) {
		append(dst,
			Draw_Curve{kind = .Line, a = {x0, y0}, b = {x1, y0}},
			Draw_Curve{kind = .Line, a = {x1, y0}, b = {x1, y1}},
			Draw_Curve{kind = .Line, a = {x1, y1}, b = {x0, y1}},
			Draw_Curve{kind = .Line, a = {x0, y1}, b = {x0, y0}},
		)
	}

	// Batch 0: Two overlapping rectangles in one compound fill (overlap must punch out!)
	overlap := make([dynamic]Draw_Curve, context.temp_allocator)
	rect_edges(20, 60, 120, 140, &overlap)  // Rect A
	rect_edges(70, 20, 170, 100, &overlap)  // Rect B (overlaps A on [70..120, 60..100])
	col_green := pack_rgba8(40, 220, 90, 255)
	_ = k3_encode_fill_batch(&app.k3, vs, vr, overlap[:], col_green)

	// Batch 1: Concentric circles (annulus: outer R=45, inner R=20 centered at (250, 90))
	annulus := [2]Draw_Curve{
		{kind = .Circle, a = {295, 90}, b = {295, 90}, u = {250, 90}, v = {2 * math.PI, 0}},
		{kind = .Circle, a = {270, 90}, b = {270, 90}, u = {250, 90}, v = {2 * math.PI, 0}},
	}
	col_cyan := pack_rgba8(50, 190, 240, 255)
	_ = k3_encode_fill_batch(&app.k3, vs, vr, annulus[:], col_cyan)

	// Batch 2 (Part silhouette mask) + Batch 3 (Masked Engrave circle half-inside, half-outside Part)
	part_rect := make([dynamic]Draw_Curve, context.temp_allocator)
	rect_edges(330, 30, 430, 150, &part_rect)
	col_part := pack_rgba8(60, 90, 140, 255)
	b_part := k3_encode_fill_batch(&app.k3, vs, vr, part_rect[:], col_part)

	engrave_circ := [1]Draw_Curve{
		{kind = .Circle, a = {470, 90}, b = {470, 90}, u = {430, 90}, v = {2 * math.PI, 0}},
	}
	col_engrave := pack_rgba8(220, 60, 240, 255)
	_ = k3_encode_fill_batch(&app.k3, vs, vr, engrave_circ[:], col_engrave, b_part)

	// Batch 4: Closed Cubic loop at bottom-left (verifies Cubic VS-Fan evaluation)
	cubic_loop := [2]Draw_Curve{
		{kind = .Cubic, a = {30, 230}, u = {30, 180}, v = {130, 180}, b = {130, 230}},
		{kind = .Cubic, a = {130, 230}, u = {130, 280}, v = {30, 280}, b = {30, 230}},
	}
	col_amber := pack_rgba8(240, 170, 40, 255)
	_ = k3_encode_fill_batch(&app.k3, vs, vr, cubic_loop[:], col_amber)

	k3_finalize_frame_hash(&app.k3, vr)
	rp := Render_Scene_Params{
		vector_rect     = vr,
		has_vector_rect = true,
		k3              = &app.k3,
	}
	render_draw_frame(&app.renderer, &rp)
	testing.expect(t, render_read_image(&app.renderer, "", "", rgba))
	_ = os.make_directory_all("build/out")
	_ = render_save_png(&app.renderer, "build/out/k3_stencil_verify.png", "")

	bg := sample_px(rgba, W, 5, 5)
	// Verify overlapping rectangles even-odd parity:
	testing.expect(t, px_close(sample_px(rgba, W, 45, 110), {40, 220, 90, 255}))  // inside A only -> FILLED
	testing.expect(t, px_close(sample_px(rgba, W, 145, 45), {40, 220, 90, 255}))  // inside B only -> FILLED
	testing.expect(t, px_close(sample_px(rgba, W, 95, 80), bg))                   // inside A∩B overlap -> UNFILLED (even-odd!)
	testing.expect(t, px_close(sample_px(rgba, W, 45, 35), bg))                   // outside both -> UNFILLED

	// Verify Circle annulus:
	testing.expect(t, px_close(sample_px(rgba, W, 250, 90), bg))                  // inner hole -> UNFILLED
	testing.expect(t, px_close(sample_px(rgba, W, 282, 90), {50, 190, 240, 255})) // outer ring -> FILLED
	testing.expect(t, px_close(sample_px(rgba, W, 305, 90), bg))                  // outside -> UNFILLED

	// Verify 2-bit stencil-masked Engrave on Part:
	testing.expect(t, px_close(sample_px(rgba, W, 350, 90), {60, 90, 140, 255}))   // Part only -> Part color
	testing.expect(t, px_close(sample_px(rgba, W, 410, 90), {220, 60, 240, 255}))  // Part ∩ Engrave -> Engrave color
	testing.expect(t, px_close(sample_px(rgba, W, 450, 90), bg))                   // Engrave outside Part -> CLIPPED OUT (bg!)

	// Verify Cubic loop:
	testing.expect(t, px_close(sample_px(rgba, W, 80, 230), {240, 170, 40, 255}))  // inside cubic loop -> FILLED
	testing.expect(t, px_close(sample_px(rgba, W, 80, 175), bg))                   // outside cubic loop -> UNFILLED

	// 2. Strokes follow the camera and the selected line follows the move preview.
	vs.next_item_id += 1
	append(&vs.curves, art_from_draw(vs,Draw_Curve{kind = .Line, a = {200, 220}, b = {320, 220}, layer = .Score, selected = true}, vs.next_item_id))
	vs.next_item_id += 1
	append(&vs.curves, art_from_draw(vs,Draw_Curve{kind = .Arc, a = {360, 220}, b = {400, 260}, u = {360, 260}, v = {math.PI * 0.5, 0}, layer = .Cut}, vs.next_item_id))
	vs.next_item_id += 1
	append(&vs.curves, art_from_draw(vs,Draw_Curve{kind = .Circle, a = {470, 250}, b = {470, 250}, u = {450, 250}, v = {2 * math.PI, 0}, layer = .Engrave}, vs.next_item_id))
	vs.next_item_id += 1
	append(&vs.curves, art_from_draw(vs,Draw_Curve{kind = .Cubic, a = {200, 270}, u = {240, 240}, v = {280, 300}, b = {320, 270}, layer = .Score}, vs.next_item_id))
	vector_space_recompute_ids(vs)
	vs.selected_item = vs.curves[0].id

	app.ui.draw_list.count = 0
	draw_canvas(&app, vr)
	render_draw_frame(&app.renderer, &rp)
	testing.expect(t, render_read_image(&app.renderer, "", "", rgba))
	// Line stroke at (260, 220) must be painted, and empty space (260, 200) must stay bg
	testing.expect(t, !px_close(sample_px(rgba, W, 260, 220), bg))
	testing.expect(t, px_close(sample_px(rgba, W, 260, 200), bg))
	// Sample the arc, circle and cubic away from their endpoints.
	testing.expect(t, !px_close(sample_px(rgba, W, 388, 232), bg))
	testing.expect(t, !px_close(sample_px(rgba, W, 450, 230), bg))
	testing.expect(t, !px_close(sample_px(rgba, W, 260, 270), bg))

	vs.pan_mm.x += 10.0
	draw_canvas(&app, vr)
	render_draw_frame(&app.renderer, &rp)
	testing.expect(t, render_read_image(&app.renderer, "", "", rgba))
	// Shifted line covers x = 210..330; x = 205 is now bg, x = 325 is now stroked
	testing.expect(t, px_close(sample_px(rgba, W, 205, 220), bg))
	testing.expect(t, !px_close(sample_px(rgba, W, 325, 220), bg))

	vs.pan_mm.x -= 10.0
	// Drive interactive input against the offscreen renderer.
	app.headless = false
	defer { app.headless = true }
	app_begin_vector_transform(&app, {260, 220})
	previous_y := 220
	for y in ([2]int{195, 190}) {
		app_update_vector_transform(&app, {260, f32(y)}, false, false)
		draw_canvas(&app, vr)
		render_draw_frame(&app.renderer, &rp)
		testing.expect(t, render_read_image(&app.renderer, "", "", rgba))
		testing.expect(t, px_close(sample_px(rgba, W, 260, previous_y), bg))
		testing.expect(t, !px_close(sample_px(rgba, W, 260, y), bg))
		testing.expect_value(t, vs.art_nodes[vs.curves[0].ends[0]].position, Vec2_f64{200, 220})
		previous_y = y
	}
	app_cancel_vector_transform(&app)
}

@(test)
test_sheet_alignment_preview_and_cancel :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	first := vs.items[0].id
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	i := vector_space_find_by_body(vs,0)
	testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{item_id=vs.items[i].id,pos_mm={12,12}}))
	testing.expect(t,app_execute_command(&app,Cmd_Add_Sheet{size_mm={304.8,304.8},pos_mm={400,0},has_pos=true}))
	second := vs.selected_item
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=first}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=second,additive=true}))
	cursor := app.undo_cursor
	app_begin_vector_align(&app,{100,100},false)
	app_update_vector_align(&app,{200,100},false)
	apply_alignment(vs,true)
	testing.expect(t,math.abs(vector_view_item(vs,i).pos_mm.x-412)<1e-6)
	vs.preview_items,vs.preview_slots,vs.preview_curves = nil,nil,nil
	testing.expect_value(t,vs.items[i].pos_mm,Vec2_f64{12,12})
	app_cancel_vector_align(&app,false)
	testing.expect_value(t,vs.items[i].pos_mm,Vec2_f64{12,12})
	testing.expect_value(t,app.undo_cursor,cursor)
	testing.expect(t,app_execute_command(&app,Cmd_Align_Selected_Flats{mode=.Right}))
	testing.expect(t,math.abs(vs.items[i].pos_mm.x-412)<1e-6)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,vs.items[i].pos_mm,Vec2_f64{12,12})
}

@(test)
test_arrange_search :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs,cache := &app.vector_space,&app.vector_cache
	i := len(vs.items)
	vs.next_item_id += 1
	part := Flat_Item{kind=.Part,id=vs.next_item_id,name_str_id=str_pool_intern(&vs.str_pool,"Pl\u00e0te AAAB")}
	part.computed_id = "A1"
	append(&vs.items,part)
	vector_index_items(vs)
	for query in ([]string{"a1 PL\u00c0","aab","TE aa"}) {
		rows := vector_tree_rows(vs,cache,query)
		testing.expect(t,rows[i].visible)
	}
	testing.expect(t,!vector_tree_rows(vs,cache,"a1pl")[i].visible)
	testing.expect(t,vector_tree_rows(vs,cache,"")[i].visible)
}

@(test)
test_svg_projected_engraving :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	vs := &app.vector_space
	i := vector_space_find_by_body(vs,0)
	if !testing.expect(t,i >= 0) { return }
	id := vs.items[i].id
	pos,_ := flat_item_world_pose(vs,&vs.items[i])
	// One closed design crosses the left edge. A circular hole lies inside
	// the overlap, and an independent two-segment engraving stays open.
	ink,_ := draw_construct({count=1,tool=.Rectangle,mode=1,layer=.Engrave,p=pos+{-10,20}},pos+{40,55},{})
	ink[1] = draw_reverse(ink[1])
	ink[2].kind,ink[2].u,ink[2].v = .Cubic,pos+{32,60},pos+{4,54}
	path_insert(vs,ink[:],false)
	ring,_ := draw_construct({count=1,tool=.Circle,mode=1,layer=.Engrave,p=pos+{20,35}},pos+{24,35},{})
	path_insert(vs,ring[:1],false)
	path_insert(vs,[]Draw_Curve{
		{a=pos+{14,30},b=pos+{10,25},layer=.Engrave},
		{a=pos+{14,30},b=pos+{16,29},layer=.Engrave},
	},false)
	app.selection.valid = false
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=id}))
	testing.expect(t,app_execute_command(&app,Cmd_Copy_SVG{selection_only=true}))
	svg := app.headless_clipboard
	closed,open := 0,0
	for line in strings.split_lines(svg,context.temp_allocator) {
		if !strings.contains(line,"data-layer=\"ENGRAVE\"") { continue }
		testing.expect_value(t,strings.count(line,"M "),1)
		if strings.contains(line,"Z\"") { closed += 1 }
		else {
			open += 1
			testing.expect_value(t,strings.count(line,"L "),2)
		}
	}
	testing.expect_value(t,closed,2)
	testing.expect_value(t,open,1)
	testing.expect(t,strings.contains(svg," C ") && strings.contains(svg," A 4.000000 "))
	testing.expect_value(t,len(vs.curves),7)
}
