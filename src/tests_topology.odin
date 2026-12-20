package main

import "core:mem"
import "core:testing"

@(test)
test_art_explicit_topology :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 20
	edges := [?]Draw_Curve{
		{a={0,0},b={10,0},layer=.Engrave},
		{a={10,0},b={20,0},layer=.Engrave},
		{a={10,0},b={10,10},layer=.Engrave},
		{a={11,2},b={16,4},layer=.Engrave},
	}
	path_insert(vs,edges[:],false)
	vector_space_clear_selection(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,0}}))
	testing.expect_value(t,len(vs.contours.selected),3)
	gen := vs.contours.generation
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={1,2}}))
	testing.expect_value(t,vs.contours.generation,gen)
	testing.expect_value(t,len(app.undo_stack[app.undo_cursor].art.moves),1)
	testing.expect_value(t,art_to_draw(vs,&vs.curves[2]).a,Vec2_f64{11,2})
	testing.expect(t,vs.curves[2].ends.x != vs.curves[3].ends.x,"crossing did not weld")
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[1]).a,Vec2_f64{10,0})
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[1]).a,Vec2_f64{11,2})
	testing.expect_value(t,vs.contours.generation,gen)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={2,0}}))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[3]).a,Vec2_f64{11,2})
	hit,_ := draw_edit_hit(vs,{13,2},2)
	testing.expect(t,hit >= 0 && hit < 3)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	id := vs.art_nodes[vs.curves[0].ends.y].id
	path :: ".build/out/explicit-topology.plyp"
	if !testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path})) { return }
	if !testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=path})) { return }
	contour_table_sync(vs)
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends.y].id,id)
	testing.expect_value(t,len(art_incident(&vs.contours,vs.curves[0].ends.y)),3)
	testing.expect(t,vs.curves[0].ends.y != vs.curves[3].ends.x)
	version := app.versions.active_id
	a,b := vs.curves[0].id,vs.curves[1].id
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Topology,topology={op=.Break,edge=a,side=1}}))
	testing.expect(t,vs.curves[0].ends.y != vs.curves[1].ends.x)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Topology,topology={op=.Join,edge=a,side=1,other=b}}))
	testing.expect_value(t,vs.curves[0].ends.y,vs.curves[1].ends.x)
	testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path}))
	testing.expect(t,app_execute_command(&app,Cmd_Restore_Version{version_id=version}))
	testing.expect(t,vs.curves[0].ends.y != vs.curves[3].ends.x)
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends.y].id,id)
}

@(test)
test_art_ordered_curves :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)
	src := Draw_Curve{kind=.Cubic,a={0,0},u={4,5},v={6,5},b={10,0},layer=.Engrave}
	path_insert(&vs,[]Draw_Curve{src},false)
	id := vs.curves[0].id
	testing.expect(t,art_execute(&vs,{op=.Split,edge=id,t=0.25}))
	testing.expect_value(t,len(vs.curves),2)
	testing.expect_value(t,vs.curves[0].ends.y,vs.curves[1].ends.x)
	testing.expect(t,draw_len(draw_eval(art_to_draw(&vs,&vs.curves[1]),0.5)-draw_eval(src,0.625)) < 1e-9)
	testing.expect(t,art_execute(&vs,{op=.Reverse,edge=id}))
	testing.expect_value(t,art_to_draw(&vs,&vs.curves[0]).a,src.b)
	testing.expect(t,art_execute(&vs,{op=.Close,edge=id}))
	testing.expect(t,test_engraving_closed(&vs.contours,0))
	testing.expect(t,art_execute(&vs,{op=.Open,edge=id}))
	testing.expect(t,!test_engraving_closed(&vs.contours,0))
}

@(test)
test_art_visible_endpoints :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom,vs.pan_mm = 1,{-28,-28}
	vr := Rect{0,0,512,360}
	ui_begin_frame(&app.ui,UI_Input{viewport_w=512,viewport_h=360})
	if !testing.expect(t,render_init_headless(&app.renderer,512,360,&app.ui.font)) { return }
	edges := make([]Draw_Curve,600,context.temp_allocator)
	for &e,i in edges {
		e.a = {10+f64(i%30)*16,10+f64(i/30)*16}
		e.b = e.a+{8,0}
	}
	path_insert(vs,edges,false)
	vector_space_clear_selection(vs)
	app.draw.tool,app.draw.mode = .Nodes,2
	pixels := make([]u32,512*360,context.temp_allocator)
	for pass in 0 ..< 3 {
		if pass == 1 {
			testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p=edges[599].a}))
			app_begin_vector_transform(&app,{474,314})
			app.draw.preview = {action=.Transform,scale=1,drag={0,20}}
		}
		if pass == 2 { app_cancel_vector_transform(&app) }
		draw_canvas(&app,vr)
		params := Render_Scene_Params{has_vector_rect=true,vector_rect=vr,k3=&app.k3}
		render_draw_frame(&app.renderer,&params)
		if !testing.expect(t,render_read_image(&app.renderer,"","",mem.slice_to_bytes(pixels))) { return }
		for i in ([3]int{0,513,599}) {
			p := edges[i].a
			if i == 599 && pass == 1 { p.y += 20 }
			px := pixels[(int(p.y)-3)*512+int(p.x)]
			testing.expect(t,(px&255) > 100 && ((px>>8)&255) > 100,"visible anchor border")
		}
	}
}

@(test)
test_art_history_eviction :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	path_insert(vs,[]Draw_Curve{{a={0,0},b={10,0}},{kind=.Cubic,a={10,0},u={11,1},v={19,1},b={20,0}}},false)
	vector_space_clear_selection(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,0}}))
	for _ in 0 ..< MAX_UNDO_ENTRIES+3 {
		if !testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={0,1}})) { return }
	}
	testing.expect(t,app_restore_undo_entry(&app,0))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[0]).b,Vec2_f64{10,4})
	testing.expect_value(t,art_to_draw(vs,&vs.curves[1]).u,Vec2_f64{11,5})
	testing.expect(t,app_restore_undo_entry(&app,MAX_UNDO_ENTRIES-1))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[1]).a,Vec2_f64{10,MAX_UNDO_ENTRIES+3})
	testing.expect_value(t,art_to_draw(vs,&vs.curves[1]).u,Vec2_f64{11,MAX_UNDO_ENTRIES+4})
}

@(test)
test_numeric_path_preview_commit_and_snap :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	edges := [?]Draw_Curve{
		{a={10,20},b={20,20},layer=.Engrave},
		{a={20,20},b={20,30},layer=.Engrave},
	}
	path_insert(vs,edges[:],false)
	draw_prepare_spatial(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	gen,shared := vs.contours.generation,vs.curves[0].ends.y
	cmd := Cmd_Edit_Selected{.Pos_X,"$+40"}
	edit,ok := evaluate_numeric_edit(&app,cmd)
	if !testing.expect(t,ok) { return }
	testing.expect_value(t,edit.curves[0].b,Vec2_f64{60,20})
	testing.expect_value(t,edit.curves[1].a,edit.curves[0].b)
	testing.expect_value(t,vs.art_nodes[shared].position,Vec2_f64{20,20})
	testing.expect(t,app_execute_command(&app,cmd))
	testing.expect_value(t,vs.contours.generation,gen)
	testing.expect_value(t,vs.curves[1].ends.x,shared)
	testing.expect_value(t,vs.art_nodes[shared].position,Vec2_f64{60,20})
	vs.zoom = 10
	app.vec_snap.stage = .Target
	app_update_snap(&app,{mouse_pos=vector_mm_to_screen(vs,app_vector_rect_or_default(&app),{60.2,20})})
	testing.expect(t,app.vec_snap.found)
	testing.expect_value(t,app.vec_snap.hit,Vec2_f64{60,20})
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[1]).a,Vec2_f64{20,20})
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[0]).b,Vec2_f64{60,20})
	testing.expect_value(t,vs.curves[1].ends.x,vs.curves[0].ends.y)
}
