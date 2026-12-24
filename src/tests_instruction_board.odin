package main

import "core:testing"
import "core:os"
import "core:fmt"

@(test)
test_instruction_canvas_helpers :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	for c in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions},
	                     Cmd_Instr{action=.New_Step},Cmd_Instr{action=.New_Step}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	s := &a.instr
	for &v,i in s.views { v.pos,v.scale = {20+140*f64(i),20},0.5 }
	s.indexed = -1
	s.board.rect,s.board.zoom = {0,0,640,320},2
	frame :: proc(a: ^App_State) -> []K3_Curve_GPU {
		a.k3.overlays = {}
		ui_begin_frame(&a.ui,{viewport_w=640,viewport_h=320})
		instr_canvas(a,0,a.instr.board.rect)
		return a.k3.overlays[0].lines[:]
	}
	press :: proc(a: ^App_State,repeated := false) {
		app_process_keyboard(a,{mouse_pos={320,160},key_count=1,keys={0={vk=VK_OEM_3,scan=41,repeated=repeated}}})
		_ = app_drain_commands(a)
	}
	testing.expect(t,len(frame(&a))==0)
	press(&a)
	lines := frame(&a)
	if !testing.expect(t,len(lines)>3) { return }
	testing.expect(t,lines[0].ab.z < lines[1].ab.x && lines[0].ab.y == s.board.bounds[0].y0)
	link := false
	for l,i in lines[:len(lines)-1] {
		if l.anchor_pad.x < 0.5 && l.color>>24 < 128 && l.ab.z < lines[i+1].ab.x { link = true }
	}
	testing.expect(t,link)
	cursor,active := a.undo_cursor,s.active
	press(&a)
	press(&a,true)
	testing.expect(t,len(frame(&a))==0)
	v := s.views[0]
	r := s.board.bounds[0]
	b := instr_step_pick_rect(&a,v,r)
	testing.expect(t,b.x0 > r.x0 && b.x1 < r.x1)
	outlined := false
	for q in a.ui.draw_list.quads[:a.ui.draw_list.count] {
		if q.border_color == ui_theme_color(&a.ui,.Selection_Outline) && q.rect == (Vec4{b.x0,b.y0,b.x1,b.y1}) { outlined = true }
	}
	testing.expect(t,outlined)
	testing.expect(t,instr_apply(&a,{action=.Box,area=b}))
	testing.expect(t,s.selected[u64(v.id)])
	testing.expect(t,instr_apply(&a,{action=.Box,area={r.x0,r.y0,b.x0-1,r.y1},span=true}))
	testing.expect(t,!s.selected[u64(v.id)])
	testing.expect(t,instr_apply(&a,{action=.Select,id=v.id}))
	press(&a)
	testing.expect(t,len(frame(&a))==len(lines) && a.undo_cursor==cursor && s.active==active)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Select_Object,id=0,add=true}))
	testing.expect(t,len(s.selected)==2)
	app_process_keyboard(&a,{mouse_pos={320,160},key_count=1,keys={0={vk=VK_ESCAPE,scan=1}}})
	_ = app_drain_commands(&a)
	testing.expect(t,len(s.selected)==0 && s.active==active && a.undo_cursor==cursor)
	_ = frame(&a)
	for q in a.ui.draw_list.quads[:a.ui.draw_list.count] { testing.expect(t,q.border_color != 0xff289cef) }
}

@(test)
test_step_triangle_clip :: proc(t: ^testing.T) {
	b := Rect{1,1,0,0}
	step_include_triangle(&b,{{-1,0},{1,0.5},{1,1}})
	testing.expect(t,b == (Rect{0,0.25,1,1}))
	step_include_triangle(&b,{{2,0},{3,0},{2,1}})
	testing.expect(t,b == (Rect{0,0.25,1,1}))
}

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
	                     Cmd_Instr{action=.New_Step},Cmd_Instr{action=.Insert_After}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	r,s := &a.renderer,&a.instr
	s.views[1].shape = .Circle
	if !testing.expect(t,render_init_headless(r,640,320)) { return }
	b := &s.board
	b.rect,b.zoom,b.pan = {256,0,640,320},1,{}
	b.bounds,b.visible = []Rect{{280,20,344,84},{286,160,346,220}},[]int{0,1}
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

@(test)
test_instruction_split_redraw :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	for c in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions},Cmd_Instr{action=.New_Step}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	r,b := &a.renderer,&a.instr.board
	if !testing.expect(t,render_init_headless(r,800,400)) { return }
	b.rect,b.zoom,b.pan = {0,0,400,400},1,{10000,10000}
	b.bounds,b.visible = []Rect{{}},[]int{0}
	defer { b.bounds,b.visible = nil,nil }
	a.ui.has_design_rect,a.ui.design_rect = true,{400,0,800,400}
	ui: UI_Draw_List
	pixels := make([]u8,800*400*3,context.temp_allocator)
	draw :: proc(a: ^App_State,t: ^testing.T,ui: ^UI_Draw_List,pixels: []u8) -> (board,editor: u64) {
		p := app_build_render_params(a,nil,ui,true)
		p.paper = []Rect{p.canvas}
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,"","",pixels))
		for y in 0..<400 {
			row := y*800*3
			board = hash_bytes_simd(pixels[row:row+1200],board)
			editor = hash_bytes_simd(pixels[row+1200:row+2400],editor)
		}
		return
	}
	for size in ([3]f32{640,224,660}) {
		x := 200-size/2
		b.bounds[0] = {x,x,400-x,400-x}
		saved,last := draw(&a,t,&ui,pixels)
		for _ in 0..<3 {
			testing.expect(t,app_execute_command(&a,Cmd_Orbit_Camera{dyaw=0.2,dpitch=0.1}))
			fixed,changed := draw(&a,t,&ui,pixels)
			testing.expect(t,fixed==saved && changed!=last)
			testing.expect(t,r.profile.mesh_views==1 && r.profile.pose_bytes==0)
			last = changed
		}
		old := make([]u8,len(pixels),context.temp_allocator)
		copy(old,pixels)
		r.design_valid = false
		board,editor := draw(&a,t,&ui,pixels)
		// Hardware MSAA resolve and the atlas resolve shader may round
		// half-way samples to adjacent RGBA8 values.
		delta := 0
		for val,i in old { delta=max(delta,abs(int(val)-int(pixels[i]))) }
		testing.expect(t,board==saved && delta<=1)
		b.bounds[0].x0 += 10
		b.bounds[0].x1 += 10
		moved,fixed := draw(&a,t,&ui,pixels)
		testing.expect(t,moved!=saved && fixed==editor)
	}
}

@(test)
test_editor_identity_motion :: proc(t: ^testing.T) {
	gallery :: #config(ACTIVE_GALLERY,false)
	width :: 1920 when gallery else 800
	height :: 1080 when gallery else 400
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	for c in ([]Command{Cmd_Ingest_Buffer{instance_move_sample(gallery ? 5000 : 8,0),"plates"},Cmd_Switch_Studio{.Instructions},Cmd_Instr{action=.New_Step}}) {
		if !testing.expect(t,app_execute_command(&a,c)) { return }
	}
	r,s := &a.renderer,&a.instr
	if !testing.expect(t,render_init_headless(r,width,height)) { return }
	a.ui.has_design_rect,a.ui.design_rect = true,{0,0,width,height}
	ui: UI_Draw_List
	actual := make([]u8,width*height*4,context.temp_allocator)
	expected := make([]u8,len(actual),context.temp_allocator)
	for command,i in ([]Command{
		Cmd_Orbit_Camera{dyaw=0.005},Cmd_Orbit_Camera{dyaw=0.002},Cmd_Orbit_Camera{dyaw=-0.002},
		Cmd_Pan_Camera{2,1,height},Cmd_Pan_Camera{-2,-1,height},
		Cmd_Zoom_Camera{0.05},Cmd_Zoom_Camera{-0.05},Cmd_Orbit_Camera{},
	}) {
		if i<7 { testing.expect(t,app_execute_command(&a,command)) }
		p := app_build_render_params(&a,nil,&ui,true)
		testing.expect(t,p.identity_poses)
		if i>0 { testing.expect(t,len(p.poses)==0 && r.atlas.srv==nil) }
		render_draw_frame(r,&p)
		testing.expect(t,render_read_image(r,"","",actual))
		when gallery { testing.expect(t,render_read_image(r,fmt.tprintf(".build/active-%d.png",i),"",nil)) }
		// Force the same camera through the original pose transform.
		p.identity_poses = false
		r.design_valid = false
		render_draw_frame(r,&p)
		testing.expect(t,render_read_image(r,"","",expected))
		when gallery { testing.expect(t,render_read_image(r,fmt.tprintf(".build/reference-%d.png",i),"",nil)) }
		testing.expect(t,hash_bytes_simd(actual)==hash_bytes_simd(expected))
	}
	v := instr_work_view(&a)
	for o in ([]Instr_Override{{move={1,0,0}},{color=0xff123456},{}}) {
		change := o
		change.view,change.key = v.id,s.keys[0]
		instr_write_override(s,change)
		r.atlas.inputs_valid = false
		p := app_build_render_params(&a,nil,&ui,true)
		testing.expect(t,p.identity_poses == (o=={}))
	}
}
