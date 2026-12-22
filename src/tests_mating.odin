package main
import "core:testing"
import "core:fmt"
import "core:os"

@(test)
mating_atakebune :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_PROJECT",context.temp_allocator)
	if path == "" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating-check") { return }
	a := &sc.app
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	if !testing.expect(t,len(a.instr.views)==159 && a.instr.views[100].id==92 && len(app_get_snapshot(a).model.bodies)==1185) { return }
	step(&sc,Cmd_Switch_Studio{.Instructions})
	cli(&sc,"instr Activate_Step 92")
	cli(&sc,"instr Deselect")
	if !testing.expect(t,render_init_headless(&a.renderer,1200,660)) { return }
	draw_profile :: proc(a: ^App_State) {
		p := Render_Scene_Params{curr_snap=app_get_snapshot(a),design_rect={0,0,1200,660},has_design_rect=true,draw_curr_3d=true}
		view_prepare(a,&p,a.instr.active,false)
		render_draw_frame(&a.renderer,&p)
	}
	start := timer_start()
	testing.expect(t,app_execute_command(a,Cmd_Instr{action=.Contacts}))
	s := &a.instr
	fmt.println("cold",timer_elapsed_ms(start),s.joints.counts)
	draw_profile(a)
	start = timer_start()
	testing.expect(t,app_execute_command(a,Cmd_Instr{action=.Contacts}))
	fmt.println("warm",timer_elapsed_ms(start))
	draw_profile(a)
	step(&sc,Cmd_Select_Part{84,false})
	start = timer_start()
	testing.expect(t,app_execute_command(a,Cmd_Instr{action=.Hide}))
	fmt.println("hide",timer_elapsed_ms(start))
	cli(&sc,"instr Deselect")
	start = timer_start()
	testing.expect(t,app_execute_command(a,Cmd_Instr{action=.Contacts}))
	fmt.println("refresh",timer_elapsed_ms(start))
	draw_profile(a)
	step(&sc,Cmd_Undo{})
	step(&sc,Cmd_Undo{})
	cli(&sc,"instr Deselect")
	instr_resolve_maps(a)
	snap := app_get_snapshot(a)
	b := snap.body_fit[290].fit
	o,_ := instr_override(s,92,s.keys[290])
	if !testing.expect(t,len(s.views)==159 && s.views[100].id==92 && len(s.keys)==1185) { return }
	for v,i in s.views { fmt.println("view",i+1,v.id,v.page) }
	for &j in s.joints.items {
		fmt.println("joint",j.tab,s.keys[j.tab],j.slot,s.keys[j.slot],j.mouth,j.status,j.engagement,j.center)
		for ct in mating_spans(&j) { fmt.println("faces",ct.tab,ct.slot) }
	}
	for body in ([]int{291,190,191,3,4,10}) {
		for i in 82 ..< 86 {
			id := s.views[i].id
			x,_ := instr_override(s,id,s.keys[body])
			fmt.println("pose",i+1,id,body,snap.model.bodies[body].component_idx,instr_shown(s,id,s.keys[body]),x.move,x.rotation)
		}
	}
	pixels := make([]u8,1200*660*4)
	defer delete(pixels)
	for name,k in ([]string{"receiver","incoming","automatic","clear"}) {
		cli(&sc,"instr Deselect")
		if k==0 { step(&sc,Cmd_Select_Part{290,false}) }
		if k==1 { for id in ([]u32{84,85,87,92}) { step(&sc,Cmd_Select_Part{id,true}) } }
		if k<3 { cli(&sc,"instr Contacts") } else { cli(&sc,"instr Clear_Contacts") }
		n,total := 0,0
		for d in s.details { if d.kind == .Patch && d.view == 92 { total += 1; if d.key == s.keys[290] { n += 1 } } }
		fmt.println(name,n,total)
		// The same incoming parts also interlock with two upright walls.
		// Receiver-only selection must still be confined to the four deck slots.
		totals := [4]int{32,72,72,0}
		testing.expect(t,n == (k==3 ? 0 : 16) && total==totals[k])
		if k==1 || k==2 {
			for pair in ([4][2]int{{84,97},{87,97},{85,94},{92,94}}) {
				hits := 0
				for d,i in s.details {
					if d.view!=92 || d.kind!=.Patch || d.key!=s.keys[pair[0]] || i+1>=len(s.details) { continue }
					other := s.details[i+1]
					if other.view==92 && other.kind==.Patch && other.key==s.keys[pair[1]] && d.p==other.p { hits += 1 }
				}
				testing.expect(t,hits==5)
			}
		}
		p := Render_Scene_Params{curr_snap=snap,design_rect={0,0,1200,660},has_design_rect=true,draw_curr_3d=true,print_background=.Transparent}
		view_prepare(a,&p,s.active,false)
		for &flag,i in p.curr_body_flags { if i!=290 { flag |= BODY_FLAG_HIDDEN } }
		p.cam = Orbit_Camera{target=Vec3((b.min+b.max)*0.5+o.move),distance=255,has_basis=true,basis_right={0,1,0},basis_up={-1,0,0},basis_fwd={0,0,-1}}
		camera_free_orbit(&p.cam,0.36,0.58)
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/mating-check/%s.png",name),"",nil))
		if k==2 { testing.expect(t,render_read_image(&a.renderer,"","",pixels)) }
		if k==3 {
			cleared := make([]u8,len(pixels),context.temp_allocator)
			testing.expect(t,render_read_image(&a.renderer,"","",cleared))
			mating_check_pixels(t,s,&p,o.move,pixels,cleared)
		}
	}

	for index in ([]int{83,84,99,100,101}) {
		v := s.views[index]
		step(&sc,Cmd_Instr{action=.Activate_Step,id=v.id})
		cli(&sc,"instr Deselect")
		cli(&sc,"instr Contacts")
		receiver := index < 90 ? 291 : 290
		n := 0
		for d in s.details {
			if d.view!=v.id || d.kind!=.Patch { continue }
			testing.expect(t,instr_shown(s,v.id,d.key))
			if d.key==s.keys[receiver] { n += 1 }
		}
		fmt.println("step",index+1,n)
		if index==101 { testing.expect(t,n==0) }
		if index==83 || index==84 || index==99 || index==100 {
			expected := make(map[[2]u32]bool,context.temp_allocator)
			switch index {
			case 83: expected[{190,23899}],expected[{191,23899}] = true,true
			case 84: expected[{3,23910}],expected[{4,23910}],expected[{10,23921}] = true,true,true
			case 99: expected[{94,23483}],expected[{94,23492}],expected[{97,23459}],expected[{97,23468}] = true,true,true,true
			case 100: expected[{84,23474}],expected[{85,23491}],expected[{87,23460}],expected[{92,23477}] = true,true,true,true
			}
			for &j in s.joints.items {
				if int(j.slot)!=receiver || !expected[{j.tab,j.mouth}] { continue }
				delete_key(&expected,{j.tab,j.mouth})
				for ct in mating_spans(&j) {
					for body,k in ([2]u32{j.tab,j.slot}) {
						face := (k==0 ? ct.tab : ct.slot)-snap.model.bodies[body].face_start
						found := false
						for d in s.details {
							if d.view==v.id && d.kind==.Patch && d.key==s.keys[body] && d.face==face && d.p[0]==ct.origin { found = true; break }
						}
						testing.expect(t,found)
					}
					n -= 1
				}
			}
			testing.expect(t,len(expected)==0 && n==0)
		}
		p := Render_Scene_Params{curr_snap=snap,design_rect={0,0,1200,660},has_design_rect=true,draw_curr_3d=true,print_background=.Transparent}
		view_prepare(a,&p,index,false)
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/mating-check/step-%d.png",index+1),"",nil))
		if index == 100 {
			tabs := p
			view_prepare(a,&tabs,index,false)
			for &flag,i in tabs.curr_body_flags { if i!=84 && i!=85 && i!=87 && i!=92 { flag |= BODY_FLAG_HIDDEN } }
			tabs.cam = Orbit_Camera{target={0,-36,310},distance=135,has_basis=true,basis_right={1,0,0},basis_up={0,0,1},basis_fwd={0,1,0}}
			camera_free_orbit(&tabs.cam,-0.38,-0.55)
			render_draw_frame(&a.renderer,&tabs)
			testing.expect(t,render_read_image(&a.renderer,".build/out/mating-check/tabs.png","",nil))
			tabs.cam.target={31.5,-10.1125,310}
			tabs.cam.distance=24
			render_draw_frame(&a.renderer,&tabs)
			testing.expect(t,render_read_image(&a.renderer,".build/out/mating-check/close.png","",nil))
			view_prepare(a,&p,index,false)
		}
		box := snap.body_fit[receiver].fit
		pose,_ := instr_override(s,v.id,s.keys[receiver])
		for &flag,i in p.curr_body_flags { if i!=receiver { flag |= BODY_FLAG_HIDDEN } }
		p.cam = Orbit_Camera{target=Vec3((box.min+box.max)*0.5+pose.move),distance=255,has_basis=true,basis_right={0,1,0},basis_up={-1,0,0},basis_fwd={0,0,-1}}
		camera_free_orbit(&p.cam,0.36,0.58)
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/mating-check/deck-%d.png",index+1),"",nil))
	}
	cli(&sc,"instr Activate_Step 92")
	step(&sc,Cmd_Render_PNG{"overview.png",1600,900,""})
	c := &s.board
	c.zoom = 3
	c.pan = Vec2_f64{f64(rect_width(c.rect)),f64(rect_height(c.rect))}/(2*f64(c.zoom))-s.views[100].pos-instr_half(s.views[100])
	step(&sc,Cmd_Render_PNG{"canvas.png",1600,900,""})
	cli(&sc,"instr_png page.png 150 21")
	cli(&sc,"instr_pdf page.pdf 150 21")
	cli(&sc,"instr Preview_Contacts")
	if !testing.expect(t,len(s.mating_preview)==159 && s.mating_preview[100]==8) { return }
	cli(&sc,"instr All_Contacts")
	cli(&sc,"instr All_Contacts")
	testing.expect(t,!s.changed)
	step(&sc,Cmd_Save_Project{path="reviewed.plyp"})
	step(&sc,Cmd_New_Project{})
	step(&sc,Cmd_Load_Project{path="reviewed.plyp"})
	cli(&sc,"instr All_Contacts")
	testing.expect(t,!s.changed)
}

// Project every receiver wall from the installed model into the same isolated
// camera as the render. A changed pixel must belong to an expected wall.
mating_check_pixels :: proc(t: ^testing.T,s: ^Instr_State,p: ^Render_Scene_Params,move: Vec3_f64,on,off: []u8) {
	vp,_,_,_ := camera_view_proj(p.cam,1200.0/660)
	count,marked,guides := 0,0,0
	covered := make(map[int]bool,context.temp_allocator)
	changed :: proc(on,off: []u8,k: int) -> bool {
		for c in 0..<3 { if abs(int(on[k+c])-int(off[k+c]))>32 { return true } }
		return false
	}
	for &j in s.joints.items {
		if j.slot!=290 || j.status!=.confirmed { continue }
		count += 1
		if j.kind==.guide || j.kind==.bore { guides += 1 }
		want := j.mouth==23474 || j.mouth==23491 || j.mouth==23460 || j.mouth==23477
		if want { testing.expect(t,abs(j.engagement-3.175)<JOINT_EPS) }
		found := false
		for ct in mating_spans(&j) {
			// The shader stores only the in-plane coordinates. Lift the patch
			// onto its actual slot face before projecting the four edges.
			f := p.curr_snap.model.faces[ct.slot]
			origin := ct.origin+f.normal*dot64(f.origin-ct.origin,f.normal)+move
			a := camera_project_point(vp,p.design_rect,Vec3(origin))
			u := camera_project_point(vp,p.design_rect,Vec3(origin+ct.across*ct.width))-a
			v := camera_project_point(vp,p.design_rect,Vec3(origin+mating_axis(&j,ct)*ct.depth))-a
			pad := want ? f32(0.75) : 0
			det := abs(u.x*v.y-u.y*v.x)*0.5
			mid := a+(u+v)*0.5
			w,h := int(abs(u.x)+abs(v.x))+2,int(abs(u.y)+abs(v.y))+2
			for y in max(0,int(mid.y)-h) ..= min(659,int(mid.y)+h) {
				for x in max(0,int(mid.x)-w) ..= min(1199,int(mid.x)+w) {
					k := (y*1200+x)*4
					if !changed(on,off,k) { continue }
					d := Vec2{f32(x)+0.5,f32(y)+0.5}-mid
					if abs(d.x*v.y-d.y*v.x)>det+pad*(abs(v.x)+abs(v.y)) || abs(d.x*u.y-d.y*u.x)>det+pad*(abs(u.x)+abs(u.y)) { continue }
					covered[k],found = true,true
				}
			}
		}
		if found { marked += 1 }
		testing.expect(t,found==want,fmt.tprintf("Opening %d",j.mouth))
	}
	for k:=0; k<len(on); k+=4 {
		if changed(on,off,k) && !covered[k] {
			testing.expect(t,false,"Highlight outside wall masks")
			break
		}
	}
	fmt.println("openings",count,marked,len(covered))
	// Also check every new guide on this receiver for stray pixels.
	testing.expect(t,count-guides==52 && marked==4)
}

@(test)
mating_commands :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating") { return }
	a := &sc.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	step(&sc,Cmd_Load_Sample{"tab_contact"})
	step(&sc,Cmd_Select_Part{1,false})
	step(&sc,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	testing.expect(t,a.tab_slots.scoped)
	step(&sc,Cmd_Switch_Studio{.Instructions})
	cli(&sc,"instr New_Step")
	cli(&sc,"instr New_Step")
	step(&sc,Cmd_Select_Part{0,false})
	cli(&sc,"instr Hide")
	cli(&sc,"instr Deselect")
	cli(&sc,"instr Contacts")
	s := &a.instr
	testing.expect(t,s.joints.valid && len(s.details)==0)
	cli(&sc,"instr Preview_Contacts")
	if !testing.expect(t,len(s.mating_preview)==2 && !s.changed) { return }
	testing.expect(t,s.mating_preview[0]==0 && s.mating_preview[1]==1)
	cli(&sc,"instr All_Contacts")
	if !testing.expect(t,len(s.details)==8) { return }
	for d in s.details { testing.expect(t,d.view==1 && d.radius==AUTO_MATING) }
	cli(&sc,"instr All_Contacts")
	testing.expect(t,!s.changed)
	step(&sc,Cmd_Undo{})
	testing.expect(t,len(s.details)==0)
	step(&sc,Cmd_Redo{})
	step(&sc,Cmd_Save_Project{path="marks.plyp"})
	step(&sc,Cmd_New_Project{})
	step(&sc,Cmd_Load_Project{path="marks.plyp"})
	cli(&sc,"instr Activate_Step 2")
	step(&sc,Cmd_Select_Part{0,false})
	cli(&sc,"instr Show")
	cli(&sc,"instr All_Contacts")
	if !testing.expect(t,len(s.details)==8 && s.details[0].view==2) { return }
	cli(&sc,"instr Activate_Step 1")
	step(&sc,Cmd_Select_Part{0,false})
	step(&sc,Cmd_Select_Part{1,true})
	cli(&sc,"instr Features")
	testing.expect(t,len(s.details)==16)
	cli(&sc,"instr Select 1")
	cli(&sc,"instr Insert 2")
	cli(&sc,"instr All_Contacts")
	testing.expect(t,len(s.details)==8)
	for d in s.details { testing.expect(t,d.radius==0 && d.view==1 && d.p[1]=={}) }
}

@(test)
mating_split_and_fit :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating-fit") { return }
	a := &sc.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	for gap,i in ([]f64{0.2,-0.1,0.2}) {
		step(&sc,Cmd_New_Project{})
		raw := joint_sample(context.temp_allocator,gap=gap,split=true,neighbor=true,competing=i==2)
		file := ".build/out/mating-fit/split.brp0"
		if !testing.expect(t,os.write_entire_file(file,raw)==nil) { return }
		step(&sc,Cmd_Load_File{file})
		step(&sc,Cmd_Switch_Studio{.Instructions})
		cli(&sc,"instr New_Step")
		cli(&sc,"instr Deselect")
		cli(&sc,"instr Contacts")
		s := &a.instr
		if i==2 {
			testing.expect(t,len(s.joints.items)==2 && len(s.details)==0)
			continue
		}
		if !testing.expect(t,len(s.joints.items)==1) { return }
		j := &s.joints.items[0]
		if gap<0 {
			testing.expect(t,j.status==.interference && len(s.details)==0)
		} else {
			testing.expect(t,len(j.spans)==5 && len(s.details)==10)
			for ct in j.spans { testing.expect(t,ct.origin.y<10) }
		}
	}
}

@(test)
mating_async :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating-async") { return }
	a := &sc.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	step(&sc,Cmd_Load_Sample{"tab_contact"})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	cli(&sc,"instr New_Step")
	a.headless = false
	defer a.headless = true
	cli(&sc,"instr Select 1")
	for action in ([]Instr_Action{.Contacts,.Selected_Contacts}) {
		for cancel in ([]bool{true,false}) {
			joint_clear(&a.instr.joints)
			testing.expect(t,app_execute_command(a,Cmd_Instr{action=action}))
			testing.expect(t,a.joint_job.resume_view!=0 && len(a.instr.details)==0)
			if cancel { _ = app_execute_command(a,Cmd_Instr{action=.Cancel}) }
			worker_pool_wait_idle(&a.pool)
			joint_consume(a)
			testing.expect(t,len(a.instr.details)==(cancel ? 0 : 8))
		}
		testing.expect(t,app_execute_command(a,Cmd_Undo{}) && len(a.instr.details)==0)
	}
}
