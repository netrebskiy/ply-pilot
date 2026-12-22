package main

import "core:fmt"
import "core:os"
import "core:testing"

// Two perpendicular sheets. One opens upwards and the other downwards.
// The top of the second sheet limits contact in the first sheet's notch.
mating_lap_sample :: proc(gap: f64,duplicate := false) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b)
	for i in 0..<(duplicate ? 3 : 2) {
		s := i==0 ? f64(1) : f64(2)
		h := 3-s+gap
		points := []Vec3_f64{{-12,s,-4},{12,s,-4},{12,s,7},{h,s,7},{h,s,0},{-h,s,0},{-h,s,7},{-12,s,7}}
		d := Vec3_f64{0,-2*s,0}
		n := Vec3_f64{0,1,0}
		if i>0 {
			for &p in points { p = {p.y,p.x,-p.z} }
			d,n = {-2*s,0,0},{1,0,0}
		}
		append(&b.bodies,BRP0_Body{body_id=u32(i),face_start=u32(len(b.faces)),flags=BRP0_BODY_FLAG_SOLID,
		       bbox_min={-12,-12,-7},bbox_max={12,12,7},component_idx=max(u32),node_idx=max(u32)})
		joint_sample_sides(&b,points,d)
		joint_sample_cap(&b,points,{},n,true,false)
		joint_sample_cap(&b,points,d,-n,false,false)
		b.bodies[i].face_count = u32(len(b.faces))-b.bodies[i].face_start
	}
	return brep_builder_serialize(&b,context.temp_allocator)
}

@(test)
mating_selected_steps :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating-selected") { return }
	a,s := &sc.app,&sc.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	for gap,i in ([]f64{0.1,0.4,-0.1,0.1}) {
		step(&sc,Cmd_New_Project{})
		file := ".build/out/mating-selected/lap.brp0"
		if !testing.expect(t,os.write_entire_file(file,mating_lap_sample(gap,i==3))==nil) { return }
		step(&sc,Cmd_Load_File{file})
		step(&sc,Cmd_Switch_Studio{.Instructions})
		cli(&sc,"instr New_Step")
		cli(&sc,"instr Clear_Selection")
		generation := s.joints.generation
		testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Selected_Contacts}) && s.joints.generation==generation)
		cli(&sc,"instr Select 1")
		cli(&sc,"instr Selected_Contacts")
		if i!=0 {
			testing.expect(t,len(s.details)==0,fmt.tprintf("unexpected marks on case %d",i))
			continue
		}
		if !testing.expect(t,len(s.details)==10 && joint_verify(&s.joints,app_get_snapshot(a))) { return }
		for d in s.details {
			testing.expect(t,d.view==1 && d.radius==AUTO_MATING)
			testing.expect(t,abs(length64(d.p[2])-4)<JOINT_EPS)
		}
		for id in 2..=3 {
			cli(&sc,"instr New_Step")
			step(&sc,Cmd_Select_Part{0,false})
			step(&sc,Cmd_Select_Part{1,true})
			cli(&sc,"instr Features")
			testing.expect(t,len(s.details)==id*10)
		}
		// Leave both parts selected in 3D. Only canvas selection applies.
		cli(&sc,"instr Select 1")
		cli(&sc,"instr Select 3 add")
		cli(&sc,"instr Selected_Contacts")
		if !testing.expect(t,len(s.details)==20) { return }
		for d in s.details {
			testing.expect(t,d.view==s.views[0].id && d.radius==AUTO_MATING || d.view==2 && d.radius==0)
		}
		testing.expect(t,s.selected[1] && s.selected[3] && !s.selected[2] && app_selected_part_count(a)==2)
		cli(&sc,"instr Selected_Contacts")
		testing.expect(t,!s.changed)
		step(&sc,Cmd_Undo{})
		testing.expect(t,len(s.details)==30)
		step(&sc,Cmd_Redo{})
		testing.expect(t,len(s.details)==20)
		cli(&sc,"instr Activate_Step 3")
		cli(&sc,"instr Insert_After")
		testing.expect(t,len(s.details)==20)
	}
}

@(test)
mating_atakebune_laps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_PROJECT",context.temp_allocator)
	if path=="" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating-laps") { return }
	a,s := &sc.app,&sc.app.instr
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	if !testing.expect(t,len(s.views)==159 && s.views[1].id==194 && s.views[6].id==189 && len(s.keys)==1185) { return }
	if !testing.expect(t,render_init_headless(&a.renderer,1100,780)) { return }
	draw :: proc(t: ^testing.T,a: ^App_State,name: string) {
		for index in ([2]int{1,6}) {
			p := Render_Scene_Params{curr_snap=app_get_snapshot(a),design_rect={0,0,1100,780},has_design_rect=true,draw_curr_3d=true,print_background=.Transparent}
			view_prepare(a,&p,index,false)
			render_draw_frame(&a.renderer,&p)
			testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/mating-laps/step-%d-%s.png",index+1,name),"",nil))
		}
	}
	draw(t,a,"before")
	cli(&sc,"instr Select 194")
	cli(&sc,"instr Select 189 add")
	start := timer_start()
	cli(&sc,"instr Selected_Contacts")
	fmt.println("Selected steps cold",timer_elapsed_ms(start),s.joints.counts)
	start = timer_start()
	cli(&sc,"instr Selected_Contacts")
	fmt.println("Selected steps warm",timer_elapsed_ms(start))
	testing.expect(t,!s.changed)
	// Local faces on opposing parts, including each notch floor and both
	// clipped strips on the broad faces. No tabs on the tops of the beams.
	Pair :: struct { view,left,right: u32, l,r: [5]u32 }
	want := []Pair{
		{194,254,288,{95,55,1,6,94},{5,2,42,110,103}},
		{194,256,288,{23,7,15,12,13},{5,2,45,44,43}},
		{194,260,287,{24,15,3,6,28},{3,10,37,39,38}},
		{189,263,265,{20,19,2,3,21},{2,6,4,1,5}},
		{189,274,281,{20,19,3,2,21},{6,2,4,1,5}},
	}
	seen: [5][5]bool
	n := 0
	for d,i in s.details {
		if d.kind!=.Patch || d.view!=189 && d.view!=194 { continue }
		n += 1
		testing.expect(t,d.radius==AUTO_MATING && abs(length64(d.p[1])-3.175)<JOINT_EPS)
		if d.view==189 { testing.expect(t,length64(d.p[2])<5.21) }
		for pair,k in want {
			if pair.view!=d.view || d.key!=s.keys[pair.left] { continue }
			if !testing.expect(t,i+1<len(s.details)) { return }
			other := s.details[i+1]
			testing.expect(t,other.key==s.keys[pair.right] && d.view==other.view && d.p==other.p)
			for face,j in pair.l {
				if face==d.face && pair.r[j]==other.face { seen[k][j] = true }
			}
		}
	}
	testing.expect(t,n==50)
	for hits in seen { for hit in hits { testing.expect(t,hit) } }
	draw(t,a,"after")
}


@(test)
mating_atakebune_locks :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_PROJECT",context.temp_allocator)
	if path=="" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mate56") { return }
	a,s := &sc.app,&sc.app.instr
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	if !testing.expect(t,len(s.views)==159 && s.views[4].id==191 && s.views[5].id==190 && len(s.keys)==1185) { return }
	if !testing.expect(t,render_init_headless(&a.renderer,1200,900)) { return }
	draw :: proc(t: ^testing.T,a: ^App_State,tag: string) {
		s := &a.instr
		for index in ([2]int{4,5}) {
			p := Render_Scene_Params{curr_snap=app_get_snapshot(a),design_rect={0,0,1200,900},has_design_rect=true,draw_curr_3d=true,print_background=.Transparent}
			view_prepare(a,&p,index,false)
			render_draw_frame(&a.renderer,&p)
			testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/mate56/step-%d-%s.png",index+1,tag),"",nil))
			// Zoom into the same exploded pose, midway between the two parts.
			ids := index==4 ? [2]int{214,255} : [2]int{269,255}
			point := index==4 ? Vec3_f64{52,-54,28} : Vec3_f64{61.562,-75.95,31.4125}
			for id in ids {
				o,_ := instr_override(s,s.views[index].id,s.keys[id])
				point += o.move*0.5
			}
			p.cam.target,p.cam.distance = Vec3(point),index==4 ? 155 : 25
			render_draw_frame(&a.renderer,&p)
			testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/mate56/detail-%d-%s.png",index+1,tag),"",nil))
		}
	}
	draw(t,a,"saved")
	cli(&sc,"instr Select 191")
	cli(&sc,"instr Select 190 add")
	cli(&sc,"instr Selected_Contacts")
	cli(&sc,"instr Selected_Contacts")
	testing.expect(t,!s.changed)
	testing.expect(t,joint_verify(&s.joints,app_get_snapshot(a)))
	// Count paired contact rectangles, including both distinct joints of
	// each rib. Locking keys may only bear inside the square upright holes.
	Rib :: struct { deck,rib,seat,lock: int }
	ribs := []Rib{
		{214,255,66,269},{214,264,70,268},{214,278,34,277},{214,279,30,280},
		{215,259,111,266},{215,263,110,267},{215,273,54,272},{215,274,53,275},
		{0,254,0,270},{0,254,0,276},
	}
	counts: [10][3]int
	seats: [8]bool
	locks: [10]u32
	snap := app_get_snapshot(a)
	n := 0
	for d,i in s.details {
		if d.kind!=.Patch || d.view!=191 && d.view!=190 { continue }
		n += 1
		if n%2==0 { continue }
		if !testing.expect(t,i+1<len(s.details)) { return }
		other := s.details[i+1]
		testing.expect(t,other.view==d.view && other.kind==.Patch && d.p==other.p && d.radius==AUTO_MATING)
		for r,k in ribs {
			if d.view==190 {
				if d.key!=s.keys[r.lock] || other.key!=s.keys[r.rib] { continue }
				counts[k][2] += 1
				testing.expect(t,abs(length64(d.p[1])-3.175)<JOINT_EPS && abs(length64(d.p[2])-3.175)<JOINT_EPS)
				// All ten upright sheets are normal to Y. No paint can
				// extend beyond the thickness of the installed upright.
				body := snap.model.bodies[r.rib]
				for u in 0..=1 {
					for v in 0..=1 {
						y := d.p[0].y+f64(u)*d.p[1].y+f64(v)*d.p[2].y
						testing.expect(t,y>=body.bbox_min.y-JOINT_EPS && y<=body.bbox_max.y+JOINT_EPS)
					}
				}
				locks[k] |= 1<<d.face
			} else if r.deck!=0 {
				if d.key==s.keys[r.deck] && other.key==s.keys[r.rib] {
					counts[k][0] += 1
					if int(d.face)==r.seat { seats[k] = true }
				}
				if d.key==s.keys[r.rib] && other.key==s.keys[r.deck] { counts[k][1] += 1 }
			}
		}
	}
	testing.expect(t,n==208)
	for r,k in ribs {
		if r.deck!=0 { testing.expect(t,seats[k] && counts[k][0]==4 && counts[k][1]==4) }
		testing.expect(t,counts[k][2]==4 && locks[k]==(1<<2|1<<6|1<<10|1<<11))
	}
	draw(t,a,"after")
}
