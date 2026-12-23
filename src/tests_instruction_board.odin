package main

import "core:testing"
import "core:os"
import "core:fmt"

@(test)
test_instruction_board :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	run :: proc(a: ^App_State,t: ^testing.T,c: Command) { testing.expect(t,app_execute_command(a,c)) }
	run(&a,t,Cmd_Load_Sample{"cabinet_v1"})
	run(&a,t,Cmd_Switch_Studio{.Instructions})
	if !testing.expect(t,render_init_headless(&a.renderer,640,320)) { return }
	s := &a.instr
	for _ in 0 ..< 6 { run(&a,t,Cmd_Instr{action=.New_Step}) }
	original := s.views[0].id
	pixels := make([]u8,640*320*3,context.temp_allocator)
	frame :: proc(a: ^App_State,t: ^testing.T,pixels: []u8) -> (int,int,u64) {
		s := &a.instr
		rects := [2]Rect{{40,40,104,104},{120,40,184,104}}
		s.board.rect,s.board.bounds,s.board.visible,s.board.zoom = {0,0,640,320},make([]Rect,len(s.views),context.temp_allocator),[]int{0,1},1
		s.board.pan = {10000,10000}
		defer s.board.visible = nil
		copy(s.board.bounds,rects[:])
		ui: UI_Draw_List
		p := app_build_render_params(a,nil,&ui,true)
		if !testing.expect(t,len(p.tiles)==2) { return 0,0,0 }
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,"","",pixels))
		h: u64
		for y in 40 ..< 104 { h = hash_bytes_simd(pixels[(640*y+40)*3:(640*y+104)*3],h) }
		return p.tiles[0].image,p.tiles[1].image,h
	}
	x,_,h := frame(&a,t,pixels)
	path := ".build/board-snapshot.plyp"
	defer _ = os.remove(path)
	defer _ = os.remove(".build/board-snapshot.plyp.bak")
	a.headless = false
	run(&a,t,Cmd_Save_Project{path=path})
	testing.expect(t,a.async_save.in_flight)
	saved := a.versions.active_id
	run(&a,t,Cmd_Instr{action=.New_Step})
	testing.expect(t,s.views[1].id == original && s.views[0].page != s.views[1].page)
	b,c,h2 := frame(&a,t,pixels)
	testing.expect(t,x > 0 && b == x && c == x && h == h2)
	run(&a,t,Cmd_Select_Part{body_id=0})
	run(&a,t,Cmd_Instr{action=.Transform,mode=.Move,delta={0,75,0}})
	y,z,moved := frame(&a,t,pixels)
	testing.expect(t,y > 0 && y != x && z == x && moved != h)
	for i in 0 ..< 4 {
		if i < 2 { run(&a,t,Cmd_Undo{}) } else { run(&a,t,Cmd_Redo{}) }
		before,after,hash := frame(&a,t,pixels)
		testing.expect(t,before == (i==3 ? y : x) && after == x && hash == (i==3 ? moved : h))
	}
	app_wait_idle(&a)
	testing.expect(t,a.async_save.result_ok)
	app_consume_async_save(&a)
	a.headless = true
	edited := app_create_version_entry(&a,.Manual_Checkpoint,"moved")
	for id in ([2]u32{saved,edited}) {
		run(&a,t,Cmd_Restore_Version{id})
		_,_,hash := frame(&a,t,pixels)
		testing.expect(t,hash == (id == saved ? h : moved))
	}
	run(&a,t,Cmd_Load_Project{path=path})
	testing.expect(t,len(s.views)==6)
	_,_,reopened := frame(&a,t,pixels)
	testing.expect(t,reopened == h)
}

@(test)
test_instruction_overview :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	s := &a.instr
	s.board.rect = {0,0,1920,1080}
	for _ in 0 ..< 1000 {
		free_all(context.temp_allocator)
		if !testing.expect(t,instr_apply(&a,{action=.New_Step})) { return }
	}
	first,last := s.views[0],s.views[999]
	instr_canvas_fit(s)
	zoom,pan := s.board.zoom,s.board.pan
	for _ in 0 ..< 2 {
		ui_begin_frame(&a.ui,{viewport_w=1920,viewport_h=1080})
		instr_canvas(&a,0,s.board.rect)
		for r in s.board.bounds {
			testing.expect(t,r.x0 >= 0 && r.y0 >= 0 && r.x1 <= 1920 && r.y1 <= 1080 && rect_width(r) >= 1)
		}
		testing.expect(t,instr_apply(&a,{action=.Overview}))
	}
	testing.expect(t,s.board.pan == pan && s.board.zoom == zoom && s.views[0] == first && s.views[999] == last)
	testing.expect(t,instr_apply(&a,{action=.Overview}))
	m := rect_center(s.board.bounds[999])
	testing.expect(t,instr_pick_canvas(&a,{mouse_pos=m}))
	_ = app_drain_commands(&a)
	testing.expect(t,s.selected[u64(last.id)])
	testing.expect(t,app_execute_command(&a,Cmd_Pan_Zoom_Vector{zoom_pos=m,wheel_delta=20}))
	testing.expect(t,rect_contains(instr_position(&s.board,last.pos,instr_size(last)),m))
}

@(test)
test_instruction_refinement :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	for c in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions},
	                     Cmd_Instr{action=.New_Step},Cmd_Instr{action=.Inset,delta={30,160,0}}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	r,s := &a.renderer,&a.instr
	if !testing.expect(t,render_init_headless(r,640,320)) { return }
	b := &s.board
	b.rect,b.zoom,b.pan = {256,0,640,320},1,{}
	b.bounds,b.visible = []Rect{{280,20,344,84}},[]int{0}
	defer { b.bounds,b.visible = nil,nil }
	a.ui.has_design_rect,a.ui.design_rect = true,{0,0,256,320}
	pixels := make([]u8,640*320*3,context.temp_allocator)
	ui: UI_Draw_List
	variant: [6]u64
	for i in 0..<len(variant) {
		if i == 1 { b.bounds[0] = {280,20,480,220} }
		if i == 2 { b.bounds[0] = {280,20,344,84} }
		if i == 4 {
			render_destroy(r)
			if !testing.expect(t,render_init_headless(r,640,320)) { return }
		}
		a.needs_redraw = false
		p := app_build_render_params(&a,nil,&ui,true)
		if !testing.expect(t,len(p.tiles)==2) { return }
		testing.expect(t,p.tiles[1].frame.size > 0 && p.tiles[1].image > 0)
		if i == 1 { testing.expect(t,len(p.board.jobs)==1 && p.board.jobs[0].key.tier==256 && p.tiles[0].image != p.tiles[1].image) }
		else { testing.expect(t,p.tiles[0].image == p.tiles[1].image) }
		render_draw_frame(r,&p)
		if i==2 || i==3 || i==5 { testing.expect(t,!a.needs_redraw && r.profile.mesh_views == 0) }
		if i==1 { testing.expect(t,r.profile.mesh_views == 1) }
		testing.expect(t,render_read_image(r,"","",pixels))
		variant[i] = hash_bytes_simd(pixels)
	}
	testing.expect(t,variant[0] != variant[1])
	for h in variant[2:] { testing.expect(t,h == variant[0]) }
}

@(test)
test_instruction_batch :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	for c in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	r,s := &a.renderer,&a.instr
	if !testing.expect(t,render_init_headless(r,640,320)) { return }
	for _ in 0..<6 { if !testing.expect(t,instr_apply(&a,{action=.New_Step})) { return } }
	b := &s.board
	b.rect,b.zoom,b.pan = {0,0,640,320},1,{10000,10000}
	b.bounds,b.visible = make([]Rect,6,context.temp_allocator),[]int{0,1,2,3,4,5}
	defer { b.bounds,b.visible = nil,nil }
	for &v,i in s.views {
		v.camera.yaw += f32(i)*0.5
		x := f32(i*80+40)
		b.bounds[i] = {x,40,x+64,104}
	}
	ui := UI_Draw_List{count=2,quads=[]UI_Quad{
		{rect={30,30,530,117},clip_rect={0,0,640,320},border_color=0xff00ffff,flags_border=2<<20},
		{rect={20,140,120,190},clip_rect={0,0,640,320},color=0xffff00ff},
	}}
	// Discard an unsubmitted batch, then compare the complete board to
	// separate renders of each camera. No provisional slot may count as a hit.
	_ = app_build_render_params(&a,nil,&ui,true)
	all := make([]u8,640*320*3,context.temp_allocator)
	one := make([]u8,len(all),context.temp_allocator)
	for i in 0..=6 {
		p := app_build_render_params(&a,nil,&ui,true)
		render_draw_frame(r,&p)
		if len(p.board.jobs)==0 {
			testing.expect(t,r.profile.mesh_views==0 && len(p.tiles)==6)
			for tile in p.tiles { testing.expect(t,tile.image>0) }
			break
		}
		testing.expect(t,i<6 && len(p.board.jobs)<=4)
	}
	testing.expect(t,render_read_image(r,"","",all))
	ui.hollow_frames = true
	ui.quads[0].flags_border |= 16384
	p := app_build_render_params(&a,nil,&ui,true)
	render_draw_frame(r,&p)
	testing.expect(t,render_read_image(r,"","",one))
	testing.expect(t,hash_bytes_simd(all)==hash_bytes_simd(one))
	for i in 0..<6 {
		b.visible = []int{i}
		clear(&r.atlas.index)
		q := app_build_render_params(&a,nil,&ui,true)
		if !testing.expect(t,len(q.board.jobs)==1) { return }
		// The opposite quaternion represents the same rotation and forces
		// the full per-vertex pose path for this reference image.
		for &pose in q.board.jobs[0].tile.poses { pose.rotation.w = -pose.rotation.w }
		render_draw_frame(r,&q)
		testing.expect(t,render_read_image(r,"","",one))
		for y in 40..<104 {
			x := (640*y+i*80+40)*3
			testing.expect(t,hash_bytes_simd(all[x:x+192])==hash_bytes_simd(one[x:x+192]))
		}
	}
}

@(test)
test_instruction_zoom :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	for c in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions},Cmd_Instr{action=.New_Step}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	r,b := &a.renderer,&a.instr.board
	if !testing.expect(t,render_init_headless(r,640,640)) { return }
	b.rect,b.zoom,b.pan = {0,0,640,640},1,{10000,10000}
	b.bounds,b.visible = []Rect{{}},[]int{0}
	defer { b.bounds,b.visible = nil,nil }
	ui: UI_Draw_List
	first := make([]u8,640*640*3,context.temp_allocator)
	next := make([]u8,len(first),context.temp_allocator)
	for w,i in ([9]int{64,128,200,512,514,960,1920,45000,512}) {
		x := f32(320-w/2)
		b.bounds[0] = {x,x,640-x,640-x}
		p := app_build_render_params(&a,nil,&ui,true)
		p.paper = []Rect{b.rect}
		if !testing.expect(t,len(p.tiles)==1) { return }
		render_draw_frame(r,&p)
		testing.expect(t,render_read_image(r,"","",first))
		if #config(BOARD_GALLERY,false) {
			names := [9]string{"64","128","200","512","514","960","1920","45000","return"}
			testing.expect(t,render_read_image(r,fmt.tprintf(".build/zoom-%s.png",names[i]),"",nil))
			if w>512 {
				b.bounds[0] = {64,64,576,576}
				old := app_build_render_params(&a,nil,&ui,true)
				old.paper = p.paper
				old.tiles[0].rect = p.tiles[0].rect
				render_draw_frame(r,&old)
				testing.expect(t,render_read_image(r,fmt.tprintf(".build/zoom-old-%s.png",names[i]),"",nil))
				b.bounds[0] = p.tiles[0].rect
				render_draw_frame(r,&p)
			}
		}
		q := app_build_render_params(&a,nil,&ui,true)
		q.paper = p.paper
		render_draw_frame(r,&q)
		testing.expect(t,r.profile.mesh_views==0 && len(q.tiles[0].poses)==0)
		testing.expect(t,render_read_image(r,"","",next) && hash_bytes_simd(next)==hash_bytes_simd(first))
		if w == 45000 { testing.expect(t,first[3*(320*640+320)+2]<245) }
		if w>512 {
			q.board = {}
			q.tiles[0] = instr_tile(&a,0,b.bounds[0])
			r.design_valid = false
			render_draw_frame(r,&q)
			testing.expect(t,render_read_image(r,"","",next) && hash_bytes_simd(next)==hash_bytes_simd(first))
		}
	}
}
