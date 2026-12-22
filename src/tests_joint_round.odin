package main

import "core:math"
import "core:os"
import "core:testing"

@(test)
mating_fillet_through_slot :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for thin in ([2]bool{true,false}) {
		// Replace the sample's two chamfers with tangent R1 corners.
		// The straight walls end at 9 mm. Only the 3 mm plate fits.
		raw := joint_sample(context.temp_allocator,bevel=true,illustrated=thin)
		m,err := brep_load_from_bytes(raw)
		if !testing.expect(t,err==.None) { return }
		for id in ([2]int{4,6}) {
			f := &m.faces[id]
			f.surface_type = u32(Surface_Type.Cylinder)
			lp := m.loops[f.loop_start]
			for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
				e := &m.edges[ce.edge_id]
				if e.p0.y!=e.p1.y { continue }
				c := Vec3_f64{id==4 ? 19 : -19,e.p0.y,9}
				u,v := e.p0-c,e.p1-c
				e^ = {curve_type=u32(Curve_Type.Arc),p0=c,p1=cross64(u,v),p2=u,radius=1,end_angle=math.PI/2}
			}
		}
		r := Joint_Results{clearance=JOINT_DEFAULT_CLEARANCE}
		job := Joint_Job{result=&r,model=&m}
		joint_prepare(&job)
		tips := make([dynamic]Joint_Tip,context.temp_allocator)
		for id in 0..<m.bodies[0].face_count { joint_round_tips(&job,id,&tips) }
		if !testing.expect(t,len(tips)==1) { return }
		tip := tips[0]
		testing.expect(t,tip.length==9 && tip.half=={20,20,9,9})
		f := m.faces[m.bodies[1].face_start+8]
		j,ok := joint_match(&job,{0,1},tip,f.loop_start+1)
		testing.expect(t,ok==thin)
		if thin {
			testing.expect(t,j.status==.confirmed && j.count==4 && j.engagement==3)
			for ct in j.contacts[:j.count] { testing.expect(t,ct.origin.z==0 && ct.depth==3) }
			check_rounded_tab_fill(t,raw)
		}
	}
}

check_rounded_tab_fill :: proc(t: ^testing.T,raw: []u8) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/round-fill") { return }
	a := &sc.app
	defer app_destroy(a)
	step(&sc,Cmd_Ingest_Buffer{raw,"rounded tab"})
	step(&sc,Cmd_Select_All_Parts{})
	step(&sc,Cmd_Send_Flat{})
	step(&sc,Cmd_Clear_Selection{})
	cli(&sc,"add_joint_set")
	cli(&sc,"joint_filter 1 tabs")
	cli(&sc,"joint_type 1 crush_rib")
	vs := &a.vector_space
	before := vs.effect_id
	cli(&sc,"fill_joints 1")
	d := effect_read(vs,vs.effect_id)
	if !testing.expect(t,len(d.sets)==1 && d.sets[0].count==1) { return }
	pp := &vs.proj_pool
	ribs,tips := 0,0
	for it in vs.items {
		if it.kind!=.Part || it.source_body_id!=0 { continue }
		slot := proj_pool_slot(pp,it.proj_id)
		lp := pp.loops[pp.loop_start[slot]]
		for g in pp.segs[lp.seg_start:][:lp.seg_count] {
			if g.kind!=1 { continue }
			if abs(g.radius-1)<1e-8 { tips+=1 }
			if abs(g.radius-RIB_RADIUS)<1e-8 { ribs+=1 }
		}
	}
	testing.expect(t,ribs==2 && tips==2)
	step(&sc,Cmd_Undo{})
	testing.expect(t,vs.effect_id==before)
	step(&sc,Cmd_Redo{})
	step(&sc,Cmd_Save_Project{path=".build/out/round-fill/test.plyp"})
	step(&sc,Cmd_Load_Project{path=".build/out/round-fill/test.plyp"})
	d = effect_read(vs,vs.effect_id)
	testing.expect(t,len(d.sets)==1 && d.sets[0].count==1 && effect_verify(vs))

	// Reproduce clicking halfway along the 9 mm walls with Notches active.
	// Stay well outside the 10 px hit radius of either endpoint.
	cli(&sc,"joint_filter 1 notches")
	vr := Rect{0,0,900,700}
	vs.zoom = 12
	initial := vs.effect_id
	mids: [2]Vec2_f64
	index := -1
	walls := 0
	for &it,i in vs.items {
		if it.kind!=.Part || it.source_body_id!=0 { continue }
		index = i
		pos,rot := flat_item_world_pose(vs,&it)
		slot := proj_pool_slot(pp,it.proj_id)
		lp := pp.loops[pp.loop_start[slot]]
		for g in pp.segs[lp.seg_start:][:lp.seg_count] {
			if g.kind!=0 || abs(draw_len(g.p1-g.p0)-9)>1e-8 { continue }
			if !testing.expect(t,walls<len(mids)) { return }
			mids[walls] = flat_map_point_sheet_mm(pos,rot,pp.bboxes[slot],(g.p0+g.p1)*0.5)
			walls+=1
		}
	}
	if !testing.expect(t,walls==2) { return }
	source := vs.items[index].proj_id
	for mid in mids {
		a.fx = {id=1,picking=true}
		vs.pan_mm = Vec2_f64{30,25}-mid
		at := vector_mm_to_screen(vs,vr,mid)
		cursor := a.undo_cursor
		effect_pick(a,vr,at,at,false,false)
		_ = app_drain_commands(a)
		d = effect_read(vs,vs.effect_id)
		testing.expect(t,a.undo_cursor==cursor+1 && d.sets[0].filter==.All && d.sets[0].count==1)
		testing.expect(t,vs.items[index].proj_id!=source && effect_verify(vs))
		// A small crossing box can remove the rib pair from the
		// modified projection without enclosing either corner.
		effect_pick(a,vr,at-{3,3},at+{3,3},true,true)
		_ = app_drain_commands(a)
		testing.expect(t,vs.items[index].proj_id==source)
		step(&sc,Cmd_Undo{})
		step(&sc,Cmd_Undo{})
		testing.expect(t,vs.effect_id==initial)
	}
}

// KP2 has a 2 mm flat between two R1.5 corners and extends 3 mm beyond D9.
@(test)
mating_atakebune_kp2 :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_MATING_PROJECT",context.temp_allocator)
	if path=="" { return }
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/kp2") { return }
	a,s := &sc.app,&sc.app.instr
	defer app_destroy(a)
	step(&sc,Cmd_Load_Project{path=path})
	step(&sc,Cmd_Switch_Studio{.Instructions})
	if !testing.expect(t,len(s.keys)==1185) { return }
	cli(&sc,"instr Select 106")
	cli(&sc,"instr Select 105 add")
	cli(&sc,"instr Select 104 add")
	cli(&sc,"instr Selected_Contacts")
	cli(&sc,"instr Selected_Contacts")
	testing.expect(t,!s.changed)
	walls: [2][4]bool
	faces := [4]u32{48,78,49,77}
	count := 0
	for d,i in s.details {
		if d.kind!=.Patch || d.view<104 || d.view>106 { continue }
		if d.key!=s.keys[212] && d.key!=s.keys[213] && d.key!=s.keys[232] { continue }
		count += 1
		testing.expect(t,d.view==105 && d.radius==AUTO_MATING)
		if d.key==s.keys[232] { continue }
		if !testing.expect(t,i+1<len(s.details)) { return }
		slot := s.details[i+1]
		tab := d.key==s.keys[212] ? 0 : 1
		if !testing.expect(t,slot.key==s.keys[232] && slot.p==d.p && int(slot.face)/4==tab) { return }
		side := slot.face%4
		walls[tab][side] = true
		testing.expect(t,d.face==faces[side])
		testing.expect(t,abs(d.p[0].z-106)<JOINT_EPS && abs(d.p[1].z)<JOINT_EPS && abs(d.p[2].z+3.175)<JOINT_EPS)
	}
	testing.expect(t,count==16)
	for tab in walls { for marked in tab { testing.expect(t,marked) } }
}
