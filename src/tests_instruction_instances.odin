package main

import "core:fmt"
import "core:testing"

instance_move_sample :: proc(copies,extra: int,scatter := false) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b,context.temp_allocator)
	brep_append_plate_body(&b,"Leaf",{},36,42,6,6,{},4)
	other := 0
	for i in 1..<copies {
		if scatter {
			for other < i*extra/copies {
				brep_append_plate_body(&b,"Other",{120+60*f64(other%100),60*f64(other/100),0},36,42,6,6,{},4)
				other += 1
			}
		}
		node := b.nodes[0]
		start := len(b.edges)
		origin := Vec3_f64{60*f64(i%2),60*f64(i/2),0}
		node.display_body_id = brep_append_plate_geom_only(&b,"Leaf",origin,36,42,6,6,{},4,0,u32(len(b.nodes)),BRP0_BODY_FLAG_SOLID)
		append(&b.nodes,node)
		if i != 3 { continue }
		// A baked quarter turn about Z, before any saved step rotations.
		turn :: proc(p: Vec3_f64) -> Vec3_f64 { return {-p.y,p.x,p.z} }
		offset := origin+Vec3_f64{42,0,0}-turn(origin)
		for &f in b.faces[b.bodies[node.display_body_id].face_start:] {
			f.origin,f.normal = turn(f.origin)+offset,turn(f.normal)
			f.u_axis,f.v_axis = turn(f.u_axis),turn(f.v_axis)
		}
		for &edge in b.edges[start:] {
			edge.p0,edge.p1,edge.p2 = turn(edge.p0)+offset,turn(edge.p1),turn(edge.p2)
			if Curve_Type(edge.curve_type) == .Line { edge.p1 += offset }
		}
		for &v in b.mesh_verts {
			if v.body_id == node.display_body_id {
				v.pos,v.normal = Vec3(turn(Vec3_f64(v.pos))+offset),Vec3(turn(Vec3_f64(v.normal)))
			}
		}
		b.bodies[node.display_body_id].bbox_max = origin+Vec3_f64{42,36,6}
	}
	b.components[0].visible_qty = u32(copies)
	for i in other..<extra {
		brep_append_plate_body(&b,"Other",{120+60*f64(i%100),60*f64(i/100),0},36,42,6,6,{},4)
	}
	return brep_builder_serialize(&b,context.temp_allocator)
}

@(test)
integration_instance_move :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	run :: proc(a: ^App_State,t: ^testing.T,c: Command) { testing.expect(t,app_execute_command(a,c)) }
	run(&a,t,Cmd_Ingest_Buffer{instance_move_sample(4,1),"instances"})
	run(&a,t,Cmd_Switch_Studio{.Instructions})
	run(&a,t,Cmd_Instr{action=.New_Step})
	run(&a,t,Cmd_Instr{action=.Duplicate})
	run(&a,t,Cmd_Instr{action=.Top})
	s,e := &a.instr,&a.instr.edit
	for i in 1..=3 {
		run(&a,t,Cmd_Select_Part{u32(i),false})
		run(&a,t,Cmd_Instr{action=.Transform,mode=.Rotate,axis=i==2 ? 2 : 1,delta={i==3 ? 180 : 90,0,0}})
	}
	run(&a,t,Cmd_Select_Part{1,false})
	run(&a,t,Cmd_Render_PNG{"instances-start.png",1440,960,""})
	view,area := instr_work_view(&a),a.ui.design_rect
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(view,area),rect_width(area)/rect_height(area))
	p := camera_project_point(vp,area,{8,8,6})
	gg :: proc(a: ^App_State,p: Vec2) {
		app_process_keyboard(a,{mouse_pos=p,key_count=4,keys={0={vk='G',scan=34},1={char_rune='g'},2={vk='G',scan=34},3={char_rune='g'}}})
	}
	cursor := a.undo_cursor
	// A held/repeating G stays an ordinary selected-only move.
	app_process_keyboard(&a,{mouse_pos=p,key_count=2,keys={0={vk='G',scan=34},1={vk='G',scan=34,repeated=true}}})
	instr_edit_input(&a,{mouse_pos=p+{10,20},g_held=true})
	testing.expect(t,e.instances==nil && len(e.overrides)==1)
	instr_edit_key(&a,{vk=VK_ESCAPE})
	gg(&a,p)
	if !testing.expect(t,len(e.instances)==4 && !e.hold && app_selected_part_count(&a)==1) { return }
	instr_edit_input(&a,{mouse_pos=p+{45,27}})
	testing.expect(t,len(e.overrides)==4)
	preview := app_build_render_params(&a,nil,nil)
	for i in 0..<4 { testing.expect(t,preview.curr_body_flags[i] & 2048 != 0) }
	testing.expect(t,preview.curr_body_flags[4] & 2048 == 0 && app_selected_part_count(&a)==1)
	instr_edit_key(&a,{vk='D',scan=32})
	testing.expect(t,e.picking_normal && len(e.overrides)==0)
	a.ui.mouse_over_ui = false
	instr_edit_input(&a,{mouse_pos=p,mouse_left_dn=true})
	if !testing.expect(t,e.face_lock && e.reference==1 && e.direction.z>0.99,fmt.tprintf("pick %v %v",p,e.direction)) { return }
	for ch in "20" { instr_edit_key(&a,{char_rune=ch}) }
	instr_edit_input(&a,{mouse_pos=p})
	expected := [4]Vec3_f64{{0,0,20},{0,-20,0},{20,0,0},{0,0,-20}}
	for v,i in expected {
		o,_ := instr_override(s,view.id,s.keys[i])
		testing.expect(t,o.move=={} && length64(e.overrides[{s.keys[i],u64(view.id)}].move-v)<1e-9)
	}
	run(&a,t,Cmd_Render_PNG{"instances-normal.png",1440,960,""})
	instr_edit_key(&a,{vk=VK_RETURN})
	instr_edit_input(&a,{mouse_pos=p})
	testing.expect(t,a.undo_cursor==cursor+1 && e.mode == .None)
	check_moves :: proc(t: ^testing.T,s: ^Instr_State,view: u32,expected: [4]Vec3_f64) {
		for v,i in expected {
			o,_ := instr_override(s,view,s.keys[i])
			testing.expect(t,length64(o.move-v)<1e-9)
		}
	}
	check_moves(t,s,view.id,expected)
	for o in s.overrides { testing.expect(t,o.view==view.id && o.key!=s.keys[4]) }
	run(&a,t,Cmd_Undo{})
	testing.expect(t,a.undo_cursor==cursor)
	for o in s.overrides { testing.expect(t,o.move=={}) }
	run(&a,t,Cmd_Redo{})
	check_moves(t,s,view.id,expected)
	run(&a,t,Cmd_Undo{})
	run(&a,t,Cmd_Select_Part{0,false})
	run(&a,t,Cmd_Select_Part{1,true})
	gg(&a,p)
	instr_edit_key(&a,{vk='C'})
	a.ui.mouse_over_ui = false
	from := camera_project_point(vp,area,{0,0,6})
	to := camera_project_point(vp,area,{36,42,6})
	instr_edit_input(&a,{mouse_pos=from,mouse_left_dn=true})
	instr_edit_input(&a,{mouse_pos=to,mouse_left_dn=true})
	testing.expect(t,a.undo_cursor==cursor+1 && e.mode==.None)
	snapped,_ := instr_override(s,view.id,s.keys[3])
	testing.expect(t,length64(snapped.move-Vec3_f64{-42,-36,0})<1e-9)
	run(&a,t,Cmd_Undo{})
	run(&a,t,Cmd_Select_Part{0,false})
	run(&a,t,Cmd_Select_Part{1,true})
	for mode in ([]string{"free","axis","plane","local","normal"}) {
		gg(&a,p)
		testing.expect(t,len(e.instances)==4)
		if mode=="axis" || mode=="local" { instr_edit_key(&a,{vk='X'}) }
		if mode=="local" { instr_edit_key(&a,{vk='X'}) }
		if mode=="plane" { instr_edit_key(&a,{vk='X',shift=true}) }
		if mode=="normal" { instr_edit_key(&a,{vk='F'}) }
		instr_edit_input(&a,{mouse_pos=p+{40,27}})
		if !testing.expect(t,len(e.overrides)==4,mode) { return }
		d := e.overrides[{s.keys[0],u64(view.id)}].move
		if mode=="plane" { testing.expect(t,abs(d.x)<1e-9 && abs(d.y)>0) }
		if mode=="axis" { testing.expect(t,abs(d.x)>0 && d.y==0 && d.z==0) }
		if mode=="free" { testing.expect(t,abs(d.x)>0 && abs(d.y)>0) }
		for v,i in ([4]Vec3_f64{d,{d.x,-d.z,d.y},{d.z,d.y,-d.x},{-d.y,-d.x,-d.z}}) {
			testing.expect(t,length64(e.overrides[{s.keys[i],u64(view.id)}].move-v)<1e-9,mode)
		}
		instr_edit_key(&a,{vk=VK_ESCAPE})
		testing.expect(t,e.mode==.None && a.undo_cursor==cursor)
	}
	testing.expect(t,headless_exec_line(&a,1,"instr Transform 3d Move instances face 0 20"))
	check_moves(t,s,view.id,expected)
	run(&a,t,Cmd_Undo{})
	run(&a,t,Cmd_Select_Part{0,false})
	testing.expect(t,headless_exec_line(&a,1,"instr Transform 3d Move instances world 1 2 3"))
	o,_ := instr_override(s,view.id,s.keys[3])
	testing.expect(t,length64(o.move-Vec3_f64{-2,-1,-3})<1e-9)
	run(&a,t,Cmd_Select_Part{2,false})
	run(&a,t,Cmd_Instr{action=.Hide})
	run(&a,t,Cmd_Select_Part{0,false})
	gg(&a,p)
	instr_edit_key(&a,{vk='Z'})
	for ch in "-5" { instr_edit_key(&a,{char_rune=ch}) }
	instr_edit_input(&a,{mouse_pos=p,mouse_left_dn=true})
	hidden,_ := instr_override(s,view.id,s.keys[2])
	testing.expect(t,hidden.visibility==BODY_FLAG_HIDDEN && length64(hidden.move-Vec3_f64{-2,2,-1})<1e-9)
	for v in s.views {
		if v.id == view.id { continue }
		for key in s.keys {
			_,slot := instr_override(s,v.id,key)
			testing.expect(t,slot < 0)
		}
	}
	testing.expect(t,app_get_snapshot(&a).model.bodies[0].bbox_min=={})
}

@(test)
integration_sparse_poses :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	r,s := &a.renderer,&a.instr
	if !testing.expect(t,render_init_headless(r,640,320)) { return }
	testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{instance_move_sample(4,4,true),"scattered"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Duplicate}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{2,false}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Transform,mode=.Rotate,axis=1,delta={35,0,0}}))
	a.ui.design_rect,a.ui.has_design_rect = {0,0,320,320},true
	rects := [2]Rect{{330,32,460,162},{472,32,602,162}}
	b := &s.board
	b.rect,b.bounds,b.zoom,b.visible = {320,0,640,320},rects[:],1,[]int{0,1}
	testing.expect(t,instr_edit_begin(&a,{mode=.Move}))
	pixels := make([]u8,640*320*3,context.temp_allocator)
	ui: UI_Draw_List
	initial,previous: u64
	for x,i in ([]f32{5,0,29,51,0}) {
		if i == 1 { instr_edit_key(&a,{vk='G'}) }
		instr_edit_input(&a,{mouse_pos={x,0}})
		p := app_build_render_params(&a,nil,&ui)
		if !testing.expect(t,p.content != nil && len(p.tiles)==2) { return }
		if i > 1 {
			testing.expect(t,len(p.poses)==0 && len(p.curr_body_flags)==0 && len(p.content.updates)==4)
			for tile,j in p.tiles {
				testing.expect(t,len(tile.poses)==0 && len(tile.content.updates)==(j==s.active ? 4 : 0))
			}
		}
		render_draw_frame(r,&p)
		testing.expect(t,render_read_image(r,"","",pixels))
		actual := hash_bytes_simd(pixels)
		// Independent transient scene, including the active and untouched steps.
		full := app_build_render_params(&a,nil,nil)
		instr_tiles(&a,&full)
		r.design_valid = false
		render_draw_frame(r,&full)
		testing.expect(t,render_read_image(r,"","",pixels))
		testing.expect(t,actual==hash_bytes_simd(pixels),fmt.tprintf("frame %d",i))
		if i == 1 { initial = actual }
		if i > 1 { testing.expect(t,actual!=previous) }
		if i == 4 { testing.expect(t,actual==initial) }
		previous = actual
	}
	instr_edit_key(&a,{vk=VK_ESCAPE})
	_ = app_build_render_params(&a,nil,&ui)
	testing.expect(t,len(r.layout_views)==0 && s.edit.mode==.None)
}
