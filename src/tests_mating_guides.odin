package main

import "core:fmt"
import "core:os"
import "core:math"
import "core:testing"

@(test)
mating_bore_clearance :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	m := BRP0_Model{faces=[]BRP0_Face{{body_id=0},{body_id=1,normal={0,0,1}}}}
	r := Joint_Results{clearance=0.25}
	job := Joint_Job{model=&m,result=&r,guides=[]Guide_Face{
		{lo={0,0,-1},hi={0,0,5},radius=5},
		{lo={0,0,3},hi={0,0,0},radius=5.2,inner=true},
	}}
	out := make([dynamic]Joint,context.temp_allocator)
	guide_bore(&job,0,1,&out)
	if !testing.expect(t,len(out)==1) { return }
	j := out[0]
	testing.expect(t,j.engagement==3 && j.contacts[0].origin=={} && abs(j.contacts[0].gap-0.2)<JOINT_EPS)
	second := j
	second.contacts[0].origin.z = 3
	testing.expect(t,!mating_overlap(&j,&second))
	second.contacts[0].origin.z = 2
	testing.expect(t,mating_overlap(&j,&second))
	for radius in ([]f64{4.9,5.3}) {
		job.guides[1].radius = radius
		guide_bore(&job,0,1,&out)
	}
	job.guides[1].radius = 5.2
	job.guides[0].hi.x = 0.5
	guide_bore(&job,0,1,&out)
	job.guides[0].hi = {0,0,0}
	guide_bore(&job,0,1,&out)
	testing.expect(t,len(out)==1)
}

@(test)
mating_atakebune_guides :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_GUIDES",context.temp_allocator)
	if path=="" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/guided") { return }
	a,s := &sc.app,&sc.app.instr
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	if !testing.expect(t,len(s.views)==154 && s.views[25].id==166 && s.views[31].id==160 && len(s.keys)==1185) { return }
	if !testing.expect(t,render_init_headless(&a.renderer,1280,960)) { return }
	before := len(s.details)
	cli(&sc,"instr Select 166")
	cli(&sc,"instr Select 160 add")
	start := timer_start()
	cli(&sc,"instr Selected_Contacts")
	fmt.println("cold",timer_elapsed_ms(start),s.joints.counts)
	start = timer_start()
	cli(&sc,"instr Selected_Contacts")
	fmt.println("warm",timer_elapsed_ms(start))
	testing.expect(t,!s.changed && joint_verify(&s.joints,app_get_snapshot(a)))
	step(&sc,Cmd_Undo{})
	testing.expect(t,len(s.details)==before)
	step(&sc,Cmd_Redo{})
	mating_check_guides(t,s)
	for d in s.details {
		if d.kind==.Patch && (d.view==166 || d.view==160) {
			fmt.printf("mark %d %d %d %.3f %.3f %.3f %x\n",d.view,s.body_index[d.key],d.face,d.p[0],d.p[1],d.p[2],d.color)
		}
	}
	snap := app_get_snapshot(a)
	for idx in ([]int{25,31}) {
		p := Render_Scene_Params{curr_snap=snap,design_rect={0,0,1280,960},has_design_rect=true,draw_curr_3d=true,print_background=.Transparent}
		view_prepare(a,&p,idx,false)
		save :: proc(t: ^testing.T,a: ^App_State,p: ^Render_Scene_Params,name: string) {
			render_draw_frame(&a.renderer,p)
			testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/guided/%s-after.png",name),"",nil))
			fmt.println("render",name,"patch bytes",len(p.effects.patches)*size_of([3]Vec4))
			for &pose in p.poses { pose.sx.w = 0 }
			p.effects.patches = nil
			render_draw_frame(&a.renderer,p)
			testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/guided/%s-clear.png",name),"",nil))
		}
		save(t,a,&p,fmt.tprintf("step-%d",idx+1))
		for id in ([]int{239,240,241,339,340,335}) {
			if (id<300)!=(idx==31) { continue }
			view_prepare(a,&p,idx,false)
			for &flag,i in p.curr_body_flags { if i!=id { flag |= BODY_FLAG_HIDDEN } }
			o,_ := instr_override(s,s.views[idx].id,s.keys[id])
			point := Vec3_f64{0,190.875341,50.92}
			dist := f32(21)
			switch id {
			case 239: dist = 29
			case 240: dist = 17
			case 241: dist = 22
			case 339: point,dist = {46.5,-8,-8},219
			case 340: point,dist = {0,-8,-13},228
			case 335: point,dist = {46.5,-105.5,-13},25
			}
			p.cam = Orbit_Camera{target=Vec3(point+o.move),distance=dist,has_basis=true,basis_right={1,0,0},basis_up={0,1,0},basis_fwd={0,0,-1}}
			camera_free_orbit(&p.cam,0.48,0.78,math.PI)
			if id==239 || id==335 {
				p.cam.basis_right,p.cam.basis_up,p.cam.basis_fwd = {1,0,0},{0,0,1},{0,1,0}
				camera_free_orbit(&p.cam,-0.58,-0.46)
			}
			if id==339 {
				p.cam.basis_right,p.cam.basis_up,p.cam.basis_fwd = {0,1,0},{0,0,1},{-1,0,0}
				camera_free_orbit(&p.cam,0.38,0.4)
			}
			save(t,a,&p,fmt.tprintf("body-%d",id))
		}
	}
	for idx in ([]int{25,31}) {
		page := s.views[idx].page
		fmt.println("export",idx+1,page)
		if page==0 { continue }
		cli(&sc,fmt.tprintf("instr_png proof-%d.png 150 %d",idx+1,page))
		cli(&sc,fmt.tprintf("instr_pdf proof-%d.pdf 150 %d",idx+1,page))
	}
	step(&sc,Cmd_Save_Project{path="guided-copy.plyp"})
	step(&sc,Cmd_New_Project{})
	step(&sc,Cmd_Load_Project{path="guided-copy.plyp"})
	mating_check_guides(t,s)
	cli(&sc,"instr Activate_Step 160")
	cli(&sc,"instr Deselect")
	cli(&sc,"instr Contacts")
	mating_check_guides(t,s)
	step(&sc,Cmd_Select_Part{240,false})
	cli(&sc,"instr Hide")
	cli(&sc,"instr Deselect")
	start = timer_start()
	cli(&sc,"instr Contacts")
	fmt.println("visibility refresh",timer_elapsed_ms(start))
	for d in s.details { testing.expect(t,d.kind!=.Patch || d.view!=160) }
}

// Expected contact areas from the installed face outlines, independently
// of the number of strips used to draw a stepped wall.
mating_check_guides :: proc(t: ^testing.T,s: ^Instr_State) {
	expected := make(map[[4]int]f64,context.temp_allocator)
	xs := [2][4]int{{49,51,44,46},{56,47,51,42}}
	ys := [2][4]int{{47,56,42,51},{51,49,46,44}}
	seats := [2][4]int{{48,57,43,52},{57,48,52,43}}
	cheeks := [4]int{49,51,47,45}
	for rail,i in ([2]int{339,341}) {
		for layer,k in ([4]int{335,336,337,338}) {
			// Local faces on the two laminations are mirrored.
			x := xs[i][k]
			y := ys[i][k]
			expected[{rail,layer,8,x}] = 40.2133
			expected[{rail,layer,10,y}] = 40.2133
			expected[{rail,layer,k<2 ? 50 : 46,seats[i][k]}] = 9.7631
			expected[{rail,layer,cheeks[k],k<2 ? 42 : 37}] = k==0 || k==3 ? 40.0383 : 40.6544
		}
		slot := [2][14]int{{13,14,16,17,28,19,20,21,22,24,26,23,15,18},{51,52,53,54,60,45,46,48,49,56,58,55,47,50}}
		for face,k in ([14]int{8,8,8,8,9,10,10,10,10,11,16,19,21,26}) {
			areas := [2][14]f64{
				{88.0333,81.0023,81.0023,88.0333,10.0806,40.3108,88.0333,81.0023,81.0023,10.0806,10.0806,10.0806,3.7306,3.7306},
				{40.3108,88.0333,81.0023,81.0023,10.0806,88.0333,81.0023,81.0023,88.0333,10.0806,10.0806,10.0806,3.7306,3.7306},
			}
			expected[{rail,340,face,slot[i][k]}] = areas[i][k]
		}
	}
	expected[{239,240,2,2}],expected[{239,240,6,0}] = 22.225,22.225
	expected[{239,240,29,3}],expected[{239,240,30,1}] = 10.0806,10.0806
	expected[{240,241,4,38}] = 3.175
	inks: [2]u32
	for i:=0; i<len(s.details); i+=1 {
		d := s.details[i]
		if d.kind!=.Patch || d.view!=166 && d.view!=160 { continue }
		i += 1
		if !testing.expect(t,i<len(s.details)) { return }
		e := s.details[i]
		key := [4]int{s.body_index[d.key],s.body_index[e.key],int(d.face),int(e.face)}
		_,ok := expected[key]
		if !testing.expect(t,ok,fmt.tprintf("Unexpected contact %v",key)) { return }
		group := d.view==160 ? 1 : 0
		if inks[group]==0 { inks[group] = d.color }
		testing.expect(t,e.kind==.Patch && d.view==e.view && d.view==(key[0]<300 ? 160 : 166))
		testing.expect(t,d.p==e.p && d.color!=0 && d.color==inks[group] && e.color==d.color)
		measure := length64(d.p[1])
		if key[0]==240 {
			testing.expect(t,d.p[2]=={} && abs(d.p[0].z-49.333286)<JOINT_EPS && abs(d.p[1].z-3.175)<JOINT_EPS)
		} else {
			r := d.p[3].x*measure
			measure = measure*length64(d.p[2])-r*r*(1-math.PI/4)
		}
		expected[key] -= measure
	}
	for key,delta in expected {
		testing.expect(t,abs(delta)<0.002,fmt.tprintf("Contact %v missing or overpainted by %.6f",key,delta))
	}
}
