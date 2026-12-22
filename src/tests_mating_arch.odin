package main

import "core:os"
import "core:testing"

@(test)
mating_held_explosion :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/mating-held") { return }
	a,s := &sc.app,&sc.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	step(&sc,Cmd_Load_Sample{"tab_contact"})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	for _ in 0..<5 { cli(&sc,"instr New_Step") }
	// New_Step prepends, so ids decrease in saved order.
	// Step 2 introduces the tab already seated. Steps 3 and 4 show
	// the same insertion, followed by the installed position in 5.
	cli(&sc,"instr Activate_Step 5")
	step(&sc,Cmd_Select_Part{0,false})
	cli(&sc,"instr Hide")
	for cmd in ([]string{"instr Activate_Step 3","instr Activate_Step 2"}) {
		cli(&sc,cmd)
		step(&sc,Cmd_Select_Part{0,false})
		cli(&sc,"instr Transform 3d Move world 0 0 -25")
	}
	cli(&sc,"instr All_Contacts")
	if !testing.expect(t,len(s.details)==8) { return }
	for d in s.details { testing.expect(t,d.view==3) }
	// Shared translation is a subassembly move, not insertion evidence.
	cli(&sc,"instr Activate_Step 3")
	step(&sc,Cmd_Select_Part{1,false})
	cli(&sc,"instr Transform 3d Move world 0 0 -25")
	cli(&sc,"instr All_Contacts")
	testing.expect(t,len(s.details)==8)
	for d in s.details { testing.expect(t,d.view==4) }
}

// Local 156-view Atakebune snapshot with the fan panels, arch and red walls.
@(test)
mating_atakebune_arch :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_ARCH_PROJECT",context.temp_allocator)
	if path=="" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/arches") { return }
	a,s := &sc.app,&sc.app.instr
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	if !testing.expect(t,len(s.keys)==1185 && len(s.views)==156 && s.views[53].id==145 &&
	                  s.views[111].id==81 && s.views[112].id==80) { return }
	cli(&sc,"instr Select 145")
	cli(&sc,"instr Select 81 add")
	cli(&sc,"instr Select 80 add")
	before := len(s.details)
	cli(&sc,"instr Selected_Contacts")
	cli(&sc,"instr Selected_Contacts")
	testing.expect(t,!s.changed && joint_verify(&s.joints,app_get_snapshot(a)))
	step(&sc,Cmd_Undo{})
	testing.expect(t,len(s.details)==before)
	step(&sc,Cmd_Redo{})
	check :: proc(t: ^testing.T,s: ^Instr_State) {
		expected := make(map[[2]int]int,context.temp_allocator)
		for pair in ([][2]int{{219,218},{221,220},{223,222},{225,228},{226,229},{227,230},
		                     {117,290},{121,290},{129,290},{144,290},{148,290}}) {
			expected[pair] = 8
		}
		expected[{150,146}] = 6
		arch := make(map[u32]u32,context.temp_allocator)
		for faces in ([][2]u32{{4,3},{43,3},{44,10},{45,9},{46,8},{47,10}}) { arch[faces[0]] = faces[1] }
		colors := make(map[u32]u32,context.temp_allocator)
		n := 0
		for d,i in s.details {
			if d.kind!=.Patch || d.view!=145 && d.view!=81 && d.view!=80 { continue }
			n+=1
			if n%2==0 { continue }
			if !testing.expect(t,i+1<len(s.details)) { return }
			other := s.details[i+1]
			testing.expect(t,d.color!=0 && d.color==other.color)
			if d.view!=145 {
				if colors[d.view]==0 { colors[d.view] = d.color }
				testing.expect(t,d.color==colors[d.view])
			}
			testing.expect(t,d.view==other.view && other.kind==.Patch && d.p==other.p && d.radius==AUTO_MATING)
			pair := [2]int{s.body_index[d.key],s.body_index[other.key]}
			if !testing.expect(t,expected[pair]>0) { return }
			expected[pair]-=1
			testing.expect(t,d.view==(pair[1]==290 ? 80 : pair[1]==146 ? 81 : 145))
			if d.view==81 {
				testing.expect(t,arch[other.face]==d.face)
				delete_key(&arch,other.face)
				if d.face==8 || d.face==9 {
					testing.expect(t,abs(length64(d.p[2])-1.675)<JOINT_EPS && d.p[3]=={})
					continue
				}
				testing.expect(t,abs(abs(d.p[3].x)*length64(d.p[1])-1.5)<JOINT_EPS &&
				                 abs(d.p[3].y*length64(d.p[2])-1.5)<JOINT_EPS)
			}
			testing.expect(t,abs(length64(d.p[2])-3.175)<JOINT_EPS)
		}
		testing.expect(t,n==188 && len(arch)==0)
		for _,remaining in expected { testing.expect(t,remaining==0) }
	}
	check(t,s)
	step(&sc,Cmd_Save_Project{path="Atakebune-mates.plyp"})
	step(&sc,Cmd_New_Project{})
	step(&sc,Cmd_Load_Project{path="Atakebune-mates.plyp"})
	check(t,s)
}
