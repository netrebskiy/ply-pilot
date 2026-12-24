package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"

// The first draw bakes screen coordinates. Navigation must move those same
// sheet strokes on the GPU exactly as a fresh draw would.
@(test)
test_arrange_sheet_navigation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	if !testing.expect(t,render_init_headless(&app.renderer,320,240,&app.ui.font)) { return }
	if !testing.expect(t,app_execute_command(&app,Cmd_Add_Sheet{size_mm={80,40},pos_mm={40,40},has_pos=true})) { return }
	vector_space_clear_selection(&app.vector_space)
	vr := Rect{0,0,320,240}
	vs := &app.vector_space
	vs.zoom,vs.pan_mm = 1,{}
	pixels := make([]u8,320*240*3,context.temp_allocator)
	retained: u64
	for pass in 0..<3 {
		if pass == 1 { vs.pan_mm,vs.zoom = {16,8},1.5 }
		if pass == 2 { app.renderer.vectors_valid = false }
		ui_begin_frame(&app.ui,{viewport_w=320,viewport_h=240})
		dl := Vector_2D_Draw_List{verts=app_vector_vertices(&app)}
		app_emit_vector_space_geometry(&app,vr,&dl)
		testing.expect_value(t,dl.reuse,pass == 1)
		scene := Render_Scene_Params{has_vector_rect=true,vector_rect=vr,vec2d_list=&dl,grid=vector_grid(vs,vr)}
		render_draw_frame(&app.renderer,&scene)
		if !testing.expect(t,render_read_image(&app.renderer,"","",pixels)) { return }
		if pass == 1 { retained = hash_bytes_simd(pixels) }
		if pass == 2 { testing.expect_value(t,hash_bytes_simd(pixels),retained) }
		for point in ([2]Vec2_f64{{80,40},{120,60}}) {
			p := vector_mm_to_screen(vs,vr,point)
			at := (int(p.y)*320+int(p.x))*3
			testing.expectf(t,max(pixels[at],pixels[at-3],pixels[at-320*3]) > 80,"Sheet edge missing at %v on pass %d",p,pass)
		}
	}
}

// Opt in with a local .plyp file. Keep timing observations out of assertions.
when #config(ARRANGE_PROFILE_PROJECT,"") != "" {
	@(test)
	test_arrange_project_zoom :: proc(t: ^testing.T) {
		defer free_all(context.temp_allocator)
		app: App_State
		if !testing.expect(t,app_init(&app,true,0)) { return }
		defer app_destroy(&app)
		if !testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=#config(ARRANGE_PROFILE_PROJECT,"")})) { return }
		if !testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Arrange})) { return }
		app.headless = false
		defer { app.headless = true }
		id,_,ok := panel_find_view(app.panels,.Vector_Space)
		if !testing.expect(t,ok) { return }
		app.panels.focused,app.panels.zoom_root = id,id
		if !testing.expect(t,render_init_headless(&app.renderer,1800,1000,&app.ui.font)) { return }
		if !testing.expect(t,profile_control(&app,{action=.Start})) { return }
		vs := &app.vector_space
		fmt.println("Project",len(vs.items),len(vs.curves),"software",app.renderer.software)
		ev := UI_Input{viewport_w=1800,viewport_h=1000,dt=1.0/144}
		for i in 0 ..< 86 {
			free_all(context.temp_allocator)
			if i == 2 {
				testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
				ev.mouse_pos = {900,500}
				vs.pan_mm,vs.zoom = {3900,2100},0.15
			}
			ev.mouse_wheel = i < 4 || i >= 76 ? 0 : ((i-4)/18%2 == 0 ? 1 : -1)
			app_gui_frame(&app,ev)
			app.renderer.ctx->Flush()
			if i == 2 || i == 75 {
				r := app.renderer.profile
				fmt.println("Overview",vs.zoom,"paths",len(app.k3.paths),"refs",len(app.k3.refs),"linked strokes",r.linked_strokes,"fills",r.linked_fills,"linked draws",r.linked_draws,"total draws",r.vector_draws)
				testing.expect(t,render_save_png(&app.renderer,fmt.tprintf(".build/out/arrange-zoom-%d.png",i),""))
			}
		}
		_ = profile_control(&app,{action=.Stop})
		for &e,i in vs.curves {
			if e.group != 0 || e.kind != .Line || art_warp_output(&e) || len(art_incident(&vs.contours,e.ends.x)) != 2 { continue }
			vs.zoom = 20
			pt := vs.art_nodes[e.ends.x].position
			begin := timer_start()
			testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p=pt}))
			pick := timer_elapsed_ms(begin)
			begin = timer_start()
			app_begin_vector_transform(&app,{})
			start := timer_elapsed_ms(begin)
			app.draw.preview = {action=.Transform,scale=1,drag={0.01,0.01}}
			k3_frame_begin(&app.k3,app.allocator)
			k3_prepare(&app,{0,0,1800,1000})
			begin = timer_start()
			app_cancel_vector_transform(&app)
			cancel := timer_elapsed_ms(begin)
			begin = timer_start()
			testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Connected,index=i}))
			fmt.printf("Project pick %.4f start %.4f cancel %.4f connected %.4f ms\n",pick,start,cancel,timer_elapsed_ms(begin))
			break
		}
	}
}

@(test)
test_arrange_motion_history :: proc(t: ^testing.T) {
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
	if !testing.expect(t,app_init(&app,true,4,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for cmd in ([]Command{Cmd_Load_Sample{name="cabinet_v1"},Cmd_Select_Part{body_id=0},Cmd_Send_Flat{}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	idx := vector_space_find_by_body(vs,0)
	if !testing.expect(t,idx >= 0) { return }
	id,pos := vs.items[idx].id,vs.items[idx].pos_mm
	target := len(vs.items)
	app.studio,app.headless = .Arrange,false
	vr := Rect{0,0,1100,750}
	vs.pan_mm,vs.zoom = -pos,2
	ui_begin_frame(&app.ui,UI_Input{viewport_w=vr.x1,viewport_h=vr.y1})
	creation := [?]Command{
		Cmd_Select_Flat{flat_id=id},Cmd_Duplicate_Selected_Flats{},
		Cmd_Translate_Selected_Flats{delta_mm={0,110}},Cmd_Clear_Selection{},
		Cmd_Draw{action=.Tool,tool=.Line},Cmd_Draw{action=.Mode,mode=3},
		Cmd_Draw{action=.Point,p=pos+{290,45},free=true},
		Cmd_Draw{action=.Point,p=pos+{450,45},free=true},
		Cmd_Clear_Selection{},Cmd_Draw{action=.Layer,layer=.Engrave},
		Cmd_Draw{action=.Tool,tool=.Circle},
		Cmd_Draw{action=.Point,p=pos+{320,20},free=true},
		Cmd_Draw{action=.Point,p=pos+{323,20},free=true},
		Cmd_Draw{action=.Tool,tool=.Nodes},Cmd_Clear_Selection{},
	}
	times: [len(creation)-4]f64
	for cmd,i in creation {
		start := timer_start()
		ok := app_execute_command(&app,cmd)
		app.ui.draw_list.count = 0
		draw_canvas(&app,vr)
		if i >= 4 { times[i-4] = timer_elapsed_ms(start) }
		if !testing.expect(t,ok) { return }
		free_all(context.temp_allocator)
	}
	slice.sort(times[:])
	fmt.printf("Interaction motion creation n=%d median %.3f max %.3f ms\n",len(times),times[len(times)/2],times[len(times)-1])
	if !testing.expect_value(t,len(vs.items),target+1) { return }
	if !testing.expect_value(t,len(vs.curves),2) { return }
	line,ring := art_to_draw(vs,&vs.curves[0]),art_to_draw(vs,&vs.curves[1])
	testing.expect_value(t,line.layer,.Score)
	testing.expect_value(t,ring.layer,.Engrave)
	commands := [?]Command{
		Cmd_Set_Flat_Transform{id,pos+{300,0},0},
		Cmd_Set_Flat_Transform{id,pos-{80,0},0},
		Cmd_Set_Flat_Transform{id,pos+{300,0},0},
		Cmd_Undo{},Cmd_Redo{},
	}
	samples: [len(commands)]f64
	for cmd,i in commands {
		start := timer_start()
		ok := app_execute_command(&app,cmd)
		app.ui.draw_list.count = 0
		draw_canvas(&app,vr)
		samples[i] = timer_elapsed_ms(start)
		testing.expect(t,ok)
		on := i%2 == 0
		delta := Vec2_f64{on ? 300 : -80,0}
		testing.expect_value(t,vs.items[idx].pos_mm,pos+delta)
		testing.expect_value(t,vs.items[target].pos_mm,pos+{0,110})
		// History restores selection independently of the fixed geometry.
		c0, c1 := art_to_draw(vs,&vs.curves[0]), art_to_draw(vs,&vs.curves[1])
		line.selected, ring.selected = c0.selected, c1.selected
		testing.expect_value(t, c0, line)
		testing.expect_value(t, c1, ring)
		score,engraving := 0,0
		for piece in path_project(vs) {
			if piece.target != target { continue }
			testing.expect_value(t,piece.origin,idx)
			if piece.source == 0 {
				score += 1
				// The 140 mm panel has a centred 28 mm hole at y=45.
				x := f64(score-1)*84
				testing.expect(t,draw_len(piece.curve.a-(pos+{x,155})) < 1e-9)
				testing.expect(t,draw_len(piece.curve.b-(pos+{x+56,155})) < 1e-9)
			} else if piece.source == 1 {
				engraving += 1
				testing.expect(t,draw_len(piece.curve.a-(ring.a-delta+{0,110})) < 1e-9)
				testing.expect(t,draw_len(piece.curve.u-(ring.u-delta+{0,110})) < 1e-9)
			}
		}
		testing.expect_value(t,score,on ? 2 : 0)
		testing.expect_value(t,engraving,on ? 1 : 0)
		free_all(context.temp_allocator)
	}
	slice.sort(samples[:])
	fmt.printf("Interaction motion part n=%d median %.3f max %.3f ms\n",len(samples),samples[2],samples[4])
}

when #config(ARRANGE_PROFILE_PROJECT,"") != "" {
	@(test)
	test_art_node_profile :: proc(t: ^testing.T) {
		defer free_all(context.temp_allocator)
		app: App_State
		if !testing.expect(t,app_init(&app,true,0)) { return }
		defer app_destroy(&app)
		vs := &app.vector_space
		vs.zoom = 10
		art := make([]Draw_Curve,200000,context.temp_allocator)
		for &e,i in art {
			e.a = {f64(i%1000)*10,f64(i/1000)*10}
			e.b = e.a+{10,0}
		}
		path_insert(vs,art,false)
		vector_space_clear_selection(vs)
		app_push_undo_snapshot(&app,set_as_clean_baseline=true)
		_ = app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes})
		_,_ = draw_edit_hit(vs,{10,10},1)
		k3_frame_begin(&app.k3,app.allocator)
		k3_sync_art(&app)
		app.k3.full_upload = false
		gen := vs.contours.generation
		begin := timer_start()
		_ = app_execute_command(&app,Cmd_Draw{action=.Point,p={10,10}})
		pick := timer_elapsed_ms(begin)
		begin = timer_start()
		app_begin_vector_transform(&app,{})
		start := timer_elapsed_ms(begin)
		begin = timer_start()
		for i in 0 ..< 24 {
			app.draw.preview = {action=.Transform,scale=1,drag={0,f64(i+1)}}
			clear(&app.k3.dirty)
			k3_sync_art(&app)
		}
		preview := timer_elapsed_ms(begin)/24
		fmt.printf("200k pick %.4f start %.4f preview sync %.4f ms participants %d changed records %d\n",pick,start,preview,len(app.vec_edit_slots),len(app.k3.dirty))
		begin = timer_start()
		app_confirm_vector_transform(&app)
		commit := timer_elapsed_ms(begin)
		begin = timer_start()
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		undo := timer_elapsed_ms(begin)
		begin = timer_start()
		testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
		fmt.printf("200k commit %.4f undo %.4f redo %.4f ms topology rebuilds %d\n",commit,undo,timer_elapsed_ms(begin),vs.contours.generation-gen)
	}
}

@(test)
test_arrange_path_selection_and_move :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs,k := &app.vector_space,&app.k3
	path_insert(vs,[]Draw_Curve{
		{kind=.Line,a={0,0},b={10,0}},
		{kind=.Line,a={10,0},b={10,10}},
		{kind=.Line,a={25,0},b={35,0}},
	},false)
	vector_space_clear_selection(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	k3_frame_begin(k,app.allocator)
	k3_sync_art(&app)
	if !testing.expect(t,len(k.slots) == 3) { return }
	other := k.records[k.slots[2].record]
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.curves[1].id}))
	k3_sync_art(&app)
	for i in 0 ..< 2 { testing.expect(t,k.records[k.slots[i].record].kind_flags & 8 != 0) }
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={3,4}}))
	k3_sync_art(&app)
	for i in 0 ..< 2 {
		c := art_to_draw(vs,&vs.curves[i])
		ab := k.records[k.slots[i].record].ab
		testing.expect_value(t,Vec2_f64{f64(ab.x),f64(ab.y)}+k.base,c.a)
		testing.expect_value(t,Vec2_f64{f64(ab.z),f64(ab.w)}+k.base,c.b)
	}
	testing.expect_value(t,art_to_draw(vs,&vs.curves[0]).a,Vec2_f64{3,4})
	testing.expect_value(t,k.records[k.slots[2].record],other)
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	k3_sync_art(&app)
	for slot in k.slots { testing.expect(t,k.records[slot.record].kind_flags & 8 == 0) }
}
