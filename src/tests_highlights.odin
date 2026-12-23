package main

import "core:fmt"
import "core:os"
import "core:testing"

@(test)
mating_group_contrast :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Instr_State
	s.overrides = make([dynamic]Instr_Override,context.temp_allocator)
	s.override_index = make(map[[2]u64]int,context.temp_allocator)
	s.override_counts = make(map[u32]int,context.temp_allocator)
	for key in u64(1)..=6 {
		instr_append_override(&s,{key=key,view=7,material=.Matte,color=key<=4 ? 0x1101010 : 0x1ffffff})
		instr_append_override(&s,{key=key,view=8,material=.Matte,color=0x1ffffff})
	}
	// The last pair on step 7 joins two previously separate groups.
	marks := []Instr_Detail{
		{key=1,view=7},{key=2,view=7},{key=3,view=7},{key=4,view=7},
		{key=5,view=7},{key=6,view=7},{key=2,view=7},{key=3,view=7},
		{key=1,view=8},{key=2,view=8},
	}
	mating_colors(&s,marks)
	bright,dark := marks[0].color,marks[4].color
	testing.expect(t,(bright>>8&255)>200 && (dark>>8&255)<100)
	for d,i in marks {
		testing.expect(t,d.color==(i==4 || i==5 || i>=8 ? dark : bright))
	}
	// One part now matches the previous ink. All six connected patches
	// must switch together, while the unrelated pair stays unchanged.
	s.overrides[s.override_index[{4,7}]].color = bright
	mating_colors(&s,marks)
	testing.expect(t,marks[0].color!=bright && marks[4].color==dark)
	for d in marks { if d.view==7 && d.key<=4 { testing.expect(t,d.color==marks[0].color) } }
}

@(test)
integration_highlight_faces :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/highlights") { return }
	a,s := &sc.app,&sc.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	if !testing.expect(t,render_init_headless(&a.renderer,900,600)) { return }
	step(&sc,Cmd_Load_Sample{"tab_contact"})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Highlight_Faces}))
	cli(&sc,"instr New_Step")
	cli(&sc,"instr Deselect")
	cli(&sc,"instr Contacts")
	step(&sc,Cmd_Select_Part{body_id=0})
	step(&sc,Cmd_Instr{action=.Transform,mode=.Move,axis=3,delta={-18,0,0}})
	cli(&sc,"instr Deselect")
	s.views[0].camera = Orbit_Camera{target={0,0,-15},distance=34/0.42,has_basis=true,basis_right={1,0,0},basis_up={0,0,1},basis_fwd={0,1,0}}
	s.preview_view = 0
	a.ui.design_rect,a.ui.has_design_rect = {0,0,900,600},true
	draw :: proc(a: ^App_State,t: ^testing.T,name: string,active: bool) -> (band,bare: Vec2) {
		p := Render_Scene_Params{curr_snap=app_get_snapshot(a),design_rect=a.ui.design_rect,has_design_rect=true,draw_curr_3d=true,print_background=.Transparent}
		view_prepare(a,&p,active ? -1 : 0,false)
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/highlights/%s.png",name),"",nil))
		vp,_,_,_ := camera_view_proj(p.cam,1.5)
		return camera_project_point(vp,p.design_rect,{0,-9,-16.5}),camera_project_point(vp,p.design_rect,{0,-9,-11})
	}
	click :: proc(a: ^App_State,pos: Vec2,remove := false) {
		instr_highlight_input(a,{mouse_left_dn=true,mouse_pos=pos,ctrl=remove})
		_ = app_drain_commands(a)
	}
	if !testing.expect(t,len(s.details)==8) { return }
	automatic := s.details[0].color
	testing.expect(t,automatic!=0)
	cli(&sc,"instr Paint_Highlights")
	cli(&sc,"instr Highlight_Color 0077FF")
	band,bare := draw(a,t,"automatic",true)
	click(a,band)
	if !testing.expect(t,len(s.details)==8 && s.changed) { return }
	colored := 0
	for d in s.details {
		if d.color==automatic { continue }
		colored += 1
		testing.expect(t,d.color==0x10077ff && d.p[1]!={} && d.radius==0)
	}
	testing.expect(t,colored==1)
	click(a,band)
	testing.expect(t,!s.changed)
	cli(&sc,"instr Highlight_Color 19C94B")
	click(a,bare)
	if !testing.expect(t,len(s.details)==9) { return }
	cli(&sc,"instr All_Contacts")
	testing.expect(t,!s.changed && len(s.details)==9)
	check :: proc(a: ^App_State,t: ^testing.T,band,bare: Vec2) {
		pixels := make([]u8,900*600*4,context.temp_allocator)
		testing.expect(t,render_read_image(&a.renderer,"","",pixels))
		for pos,i in ([2]Vec2{band,bare}) {
			at := (int(pos.y)*900+int(pos.x))*4
			rgb := pixels[at:][:3]
			testing.expect(t,i==0 ? rgb[2]>230 && rgb[0]<16 : rgb[1]>175 && rgb[2]<95,fmt.tprintf("pixel %d %v",i,rgb))
		}
	}
	x,y := draw(a,t,"custom",false)
	check(a,t,x,y)
	cli(&sc,"instr Highlight_Faces")
	click(a,bare)
	testing.expect(t,len(s.details)==8)
	step(&sc,Cmd_Undo{})
	testing.expect(t,len(s.details)==9)
	step(&sc,Cmd_Redo{})
	testing.expect(t,len(s.details)==8)
	step(&sc,Cmd_Undo{})
	cli(&sc,"instr End_Highlights")
	step(&sc,Cmd_Save_Project{path="custom.plyp"})
	step(&sc,Cmd_New_Project{})
	step(&sc,Cmd_Load_Project{path="custom.plyp"})
	if !a.renderer.initialized && !testing.expect(t,render_init_headless(&a.renderer,900,600)) { return }
	a.ui.design_rect,a.ui.has_design_rect = {0,0,900,600},true
	u,v := draw(a,t,"reopened",false)
	check(a,t,u,v)
	cli(&sc,"instr Paint_Highlights")
	cli(&sc,"instr Highlight_Color 000000")
	cli(&sc,"instr Recolor_Highlights")
	for d in s.details { testing.expect(t,d.color==0x1000000 && d.radius==0) }
	cli(&sc,"instr Highlight_Color Auto")
	cli(&sc,"instr Recolor_Highlights")
	for d in s.details { testing.expect(t,d.color==0) }
	cli(&sc,"instr Clear_Contacts")
	cli(&sc,"instr Toggle_Highlight 0")
	testing.expect(t,len(s.details)==1 && s.details[0].face==0)
	cli(&sc,"instr Remove_Highlight 0")
	testing.expect(t,len(s.details)==0)
}


@(test)
highlight_atakebune :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_PROJECT",context.temp_allocator)
	if path=="" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/highlight-lock") { return }
	a,s := &sc.app,&sc.app.instr
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	cli(&sc,"instr Activate_Step 190")
	cli(&sc,"instr Deselect")
	cli(&sc,"instr Contacts")
	if !testing.expect(t,len(s.keys)==1185 && s.active==5) { return }
	o,_ := instr_override(s,190,s.keys[269])
	other,_ := instr_override(s,190,s.keys[255])
	s.preview_view,s.preview_camera = 190,s.views[5].camera
	s.preview_camera.target = Vec3(Vec3_f64{61.562,-75.95,31.4125}+(o.move+other.move)*0.5)
	s.preview_camera.distance = 25
	frame :: proc(a: ^App_State,ev: UI_Input) {
		input := ev
		input.viewport_w,input.viewport_h,input.dt = 1440,860,0.016
		app_gui_frame(a,input)
	}
	click :: proc(a: ^App_State,pos: Vec2,remove := false) {
		frame(a,{mouse_pos=pos,mouse_left=true,mouse_left_dn=true,ctrl=remove})
		frame(a,{mouse_pos=pos,mouse_left_up=true,ctrl=remove})
	}
	prior := make(map[u64]u32)
	defer delete(prior)
	for d in s.details { if d.view==190 && d.kind==.Patch { prior[d.key] = d.color } }
	cli(&sc,"instr Paint_Highlights")
	cli(&sc,"instr Highlight_Color 13BA75")
	step(&sc,Cmd_Render_PNG{"before.png",1440,860,""})
	area := a.ui.design_rect
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(instr_work_view(a),area),rect_width(area)/rect_height(area))
	green := camera_project_point(vp,area,Vec3(Vec3_f64{61.56,-75.95,33}+o.move))
	purple := camera_project_point(vp,area,Vec3(Vec3_f64{59,-81.5375,31.41}+o.move))
	click(a,green)
	cli(&sc,"instr Highlight_Faces")
	cli(&sc,"instr Highlight_Color 934DCF")
	click(a,purple)
	frame(a,{})
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"after.png"),""))
	count := 0
	for d in s.details {
		if d.kind!=.Patch || d.view!=190 || d.color==prior[d.key] { continue }
		count += 1
		testing.expect(t,d.key==s.keys[269])
		testing.expect(t,d.face==2 && d.color==0x113ba75 && d.p[1]!={} || d.face==3 && d.color==0x1934dcf && d.p[1]=={})
	}
	if !testing.expect(t,count==2 && app_selected_part_count(a)==0,fmt.tprintf("marks %d at %v %v",count,green,purple)) { return }
	step(&sc,Cmd_Instr_PNG{path="page.png",page=s.views[5].page,dpi=150})
	click(a,purple,true)
	for d in s.details { if d.view==190 && d.kind==.Patch { testing.expect(t,d.color!=0x1934dcf) } }
	frame(a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,s.highlight_mode==.Off)
}
