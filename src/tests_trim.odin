package main

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_clipped_copy :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	box,_ := draw_construct({count=1,tool=.Rectangle,mode=1,p={-10,-10}}, {10,10},{})
	hole,_ := draw_construct({count=1,tool=.Circle,mode=1}, {3,0},{})
	for &c in box { c.compound = 1 }
	hole[0].compound = 1
	outer,_ := draw_construct({count=1,tool=.Rectangle,mode=1,layer=.Engrave,p={-20,-20}},{20,20},{})
	path_insert(vs,outer[:],false)
	path_insert(vs,[]Draw_Curve{
		{a={-14,0},b={14,0},layer=.Score},
		{kind=.Cubic,a={1,5},u={2,6},v={4,6},b={5,5}},
		{a={-10,-10},b={10,-10},island=7},
	},false)
	path_insert(vs,box[:],false)
	path_insert(vs,hole[:1],false)
	art_select_path(vs,7,true)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	before := draw_collect(vs)
	for pass in 0 ..< 2 {
		app.headless = pass == 0
		ok := draw_script(&app,[]string{"clip"})
		app.headless = true
		if !testing.expect(t,ok) { return }
		if pass == 1 {
			worker_pool_wait_idle(&app.pool)
			app_consume_async_load(&app)
		}
		if !testing.expect_value(t,len(vs.curves),len(before)+8) { return }
		filled := make([dynamic]Draw_Curve,context.temp_allocator)
		for &e,i in vs.curves {
			testing.expect_value(t,art_selected(&e),i>=len(before))
			if i<len(before) { continue }
			c := art_to_draw(vs,&e)
			if c.layer == .Engrave { append(&filled,c) }
			else if c.layer == .Score {
				testing.expect(t,c.a == {-10,0} && c.b == {-3,0} || c.a == {3,0} && c.b == {10,0})
			} else { testing.expect_value(t,c.kind,Draw_Kind.Cubic) }
		}
		testing.expect(t,clip_closed(filled[:]) && !path_inside(filled[:],{}) && path_inside(filled[:],{6,0}))
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,whole=true,scale=1,drag={40,0}}))
		for c,i in before {
			original := art_to_draw(vs,&vs.curves[i])
			original.selected = c.selected
			testing.expect_value(t,original,c)
		}
		for &e in vs.curves[len(before):] { testing.expect(t,art_to_draw(vs,&e).a.x >= 30) }
		if pass == 1 {
			// Sample the moved copy clear of the score line and cubic.
			vs.zoom,vs.pan_mm = 6,{21,22}
			vr := Rect{0,0,512,320}
			ui_begin_frame(&app.ui,UI_Input{viewport_w=512,viewport_h=320})
			if !testing.expect(t,render_init_headless(&app.renderer,512,320,&app.ui.font)) { return }
			draw_canvas(&app,vr)
			rp := Render_Scene_Params{vector_rect=vr,has_vector_rect=true,k3=&app.k3,ui_draw_list=&app.ui.draw_list}
			render_draw_frame(&app.renderer,&rp)
			pixels := make([]u32,512*320,context.temp_allocator)
			if !testing.expect(t,render_read_image(&app.renderer,"","",mem.slice_to_bytes(pixels))) { return }
			center := vector_mm_to_screen(vs,vr,{40,-1.5})
			index := int(center.y)*512+int(center.x)
			testing.expect_value(t,pixels[index],pixels[index+80])
			testing.expect(t,pixels[index+36] != pixels[index])
		}
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		testing.expect_value(t,len(vs.curves),len(before))
	}
}

@(test)
test_heal_trim :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	circle,_ := draw_construct({count=1,tool=.Circle,mode=1,layer=.Engrave},{10,0},{})
	path_insert(vs,circle[:1],false)
	path_insert(vs,[]Draw_Curve{{a={-15,0},b={15,0},layer=.Score}},false)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	for side in ([2]f64{-1,1}) {
		testing.expect(t,draw_script(&app,[]string{"heal"}))
		if !testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={0,side*10}})) { return }
		if !testing.expect_value(t,len(vs.curves),3) { return }
		testing.expect(t,test_engraving_closed(&vs.contours,1))
		arc := art_to_draw(vs,&vs.curves[1])
		testing.expect(t,math.abs(arc.v.x-math.PI)<1e-8 && draw_eval(arc,0.5).y*side < 0)
		testing.expect(t,vs.curves[2].layer == .Engrave && vs.curves[0].layer == .Score)
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		testing.expect_value(t,len(vs.curves),2)
	}
	rect,_ := draw_construct({count=1,tool=.Rectangle,mode=1,layer=.Engrave,p={-5,-5}},{5,5},{})
	path_insert(vs,rect[:],false)
	testing.expect(t,draw_script(&app,[]string{"heal"}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={0,-5}}))
	testing.expect_value(t,len(vs.curves),6)
	testing.expect(t,test_engraving_closed(&vs.contours,2))
}

@(test)
test_heal_curved_cutter :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	for x in ([2]f64{0,10}) {
		circle,_ := draw_construct({count=1,tool=.Circle,mode=1,p={x,0}},{x+10,0},{})
		path_insert(vs,circle[:1],false)
	}
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	testing.expect(t,draw_script(&app,[]string{"heal"}))
	if !testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,0}})) { return }
	if !testing.expect_value(t,len(vs.curves),3) { return }
	bridge := art_to_draw(vs,&vs.curves[2])
	testing.expect(t,bridge.kind == .Arc && draw_len(draw_eval(bridge,0.5)) < 1e-7)
	svg,ok := export_vector_space_svg(vs)
	testing.expect(t,ok && strings.contains(svg,"A 10.000000 10.000000"))
	dxf,valid := export_vector_space_dxf(vs)
	testing.expect(t,valid && strings.count(dxf,"\nARC\n") == 2)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Select,index=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,whole=true,scale=1,drag={50,0}}))
	testing.expect(t,test_engraving_closed(&vs.contours,1))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[2]).u,bridge.u)
	path :: ".build/out/healed-curve.plyp"
	if !testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path})) { return }
	if !testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=path})) { return }
	contour_table_sync(vs)
	testing.expect(t,test_engraving_closed(&vs.contours,1))
	testing.expect_value(t,art_to_draw(vs,&vs.curves[2]).u,bridge.u)
}

@(test)
test_trim_no_op :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	path_insert(vs,[]Draw_Curve{{a={-12,-10},b={12,-10}}},false)
	testing.expect(t,!draw_script(&app,[]string{"clip"}))
	circle,_ := draw_construct({count=1,tool=.Circle,mode=1},{10,0},{})
	path_insert(vs,circle[:1],false)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	cursor := app.undo_cursor
	testing.expect(t,!draw_script(&app,[]string{"clip"}))
	testing.expect(t,art_selected(&vs.curves[1]))
	testing.expect(t,draw_script(&app,[]string{"heal"}))
	testing.expect(t,!app_execute_command(&app,Cmd_Draw{action=.Point,p={0,10}}))
	testing.expect_value(t,app.undo_cursor,cursor)
	testing.expect_value(t,len(vs.curves),2)
}

@(test)
test_trim_lasso :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	edges := [?]Draw_Curve{
		{a={0,0},b={40,0}},{a={10,-4},b={10,4}},{a={20,-4},b={20,4}},{a={30,-4},b={30,4}},
	}
	path_insert(vs,edges[:],false)
	vector_space_clear_selection(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	testing.expect(t,draw_script(&app,[]string{"qt"}))
	cursor := app.undo_cursor
	testing.expect(t,draw_script(&app,[]string{"lasso","5","-6","5","6","25","6","25","-6","25","6"}))
	testing.expect_value(t,app.undo_cursor,cursor+1)
	if !testing.expect_value(t,len(vs.curves),5) { return }
	c,d := art_to_draw(vs,&vs.curves[0]),art_to_draw(vs,&vs.curves[4])
	testing.expect(t,c.a == {10,0} && c.b == {20,0} && d.a == {30,0} && d.b == {40,0})
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,len(vs.curves),4)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t,len(vs.curves),5)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,draw_script(&app,[]string{"qt"}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Begin,p={15,-5}}))
	trim_sample(&app,{15,-5},{15,5})
	testing.expect_value(t,len(app.trim.cuts),1)
	testing.expect_value(t,len(vs.curves),4)
	testing.expect(t,draw_script(&app,[]string{"esc"}))
	testing.expect_value(t,len(app.trim.cuts),0)
	testing.expect_value(t,app.undo_cursor,cursor)
}

@(test)
test_trim_pointer :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	frame :: proc(a: ^App_State,pos: Vec2,input := UI_Input{},key := u32(0)) {
		ev := input
		ev.mouse_pos,ev.viewport_w,ev.viewport_h,ev.dt = pos,1400,800,0.016
		if key != 0 { ev.key_count = 1; ev.keys[0].vk = key }
		app_gui_frame(a,ev)
	}
	frame(&app,{})
	frame(&app,{})
	vs,vr := &app.vector_space,app.ui.vector_rect
	vs.zoom = 4
	p := rect_center(vr)
	o := vector_screen_to_mm(vs,vr,p)
	path_insert(vs,[]Draw_Curve{
		{a=o+{-20,0},b=o+{20,0}},{a=o+{-10,-10},b=o+{-10,10}},{a=o+{10,-10},b=o+{10,10}},
	},false)
	vector_space_clear_selection(vs)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	cursor := app.undo_cursor
	for pass in 0 ..< 3 {
		frame(&app,p,{},'Q')
		frame(&app,p,{},'T')
		frame(&app,p,{},'4')
		testing.expect_value(t,app.draw.mode,4)
		frame(&app,p,{},'1')
		frame(&app,p+{0,-20},{mouse_left_dn=true,mouse_left=true})
		frame(&app,p+{0,20},{mouse_left=true})
		testing.expect_value(t,len(app.trim.cuts),1)
		testing.expect_value(t,len(vs.curves),3)
		if pass == 0 { frame(&app,p,{mouse_left=true},VK_ESCAPE) }
		if pass == 1 { frame(&app,p,{focus_lost=true}) }
		// Release back at the start. A click there would miss the line.
		frame(&app,p+{0,-20},{mouse_left_up=true})
		testing.expect_value(t,len(vs.curves),pass == 2 ? 4 : 3)
		testing.expect_value(t,len(app.trim.points),0)
	}
	testing.expect_value(t,app.undo_cursor,cursor+1)
}

@(test)
test_trim_circle :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 10
	circle,_ := draw_construct({count=1,tool=.Circle,mode=1},{10,0},{})
	path_insert(vs,circle[:1],false)
	testing.expect(t,draw_script(&app,[]string{"qt"}))
	testing.expect(t,!draw_script(&app,[]string{"lasso","8","0","12","0"}))
	path_insert(vs,[]Draw_Curve{{a={0,-20},b={0,20}}},false)
	app_push_undo_snapshot(&app,set_as_clean_baseline=true)
	for mode in 1 ..= 3 {
		testing.expect(t,draw_script(&app,[]string{"qt"}))
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Mode,mode=mode}))
		if mode == 1 {
			testing.expect(t,draw_script(&app,[]string{"lasso","12","0","8","0","12","0"}))
		} else {
			testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p=mode == 2 ? Vec2_f64{10,0} : {-10,0}}))
		}
		arc := art_to_draw(vs,&vs.curves[0])
		testing.expect(t,arc.kind == .Arc && math.abs(arc.v.x-math.PI) < 1e-7)
		if mode != 3 { testing.expect_value(t,draw_eval(arc,0.5).x > 0,mode == 2) }
		else { testing.expect_value(t,len(vs.curves),3) }
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	}
}
