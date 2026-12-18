package main

import "core:testing"

@(test)
integration_notch_editing :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/notch_editing") { return }
	defer scenario_end(&s,".build/state_notch_editing.json",6,3,26,false)

	// Two identical openings, only the first occupied. Matching cut geometry
	// must not cause unrelated parts to share detections or manual edits.
	b: BRP0_Builder
	brep_builder_init(&b)
	for i in 0..<3 {
		x := f64(i)*50
		points := []Vec3_f64{{x,0,0},{x+20,0,0},{x+20,20,0},{x+12,20,0},
		                     {x+12,10,0},{x+8,10,0},{x+8,20,0},{x,20,0}}
		lo,hi := Vec3_f64{x,0,0},Vec3_f64{x+20,20,3}
		if i==2 {
			points = []Vec3_f64{{8.2,10,-3},{11.8,10,-3},{11.8,20,-3},{8.2,20,-3}}
			lo,hi = {8.2,10,-3},{11.8,20,6}
		}
		dz := Vec3_f64{0,0,hi.z-lo.z}
		append(&b.bodies,BRP0_Body{body_id=u32(i),face_start=u32(len(b.faces)),flags=BRP0_BODY_FLAG_SOLID,
		                           bbox_min=lo,bbox_max=hi,component_idx=max(u32),node_idx=max(u32)})
		joint_sample_sides(&b,points,dz)
		joint_sample_cap(&b,points,{}, {0,0,-1},true,false)
		joint_sample_cap(&b,points,dz,{0,0,1},false,false)
		b.bodies[i].face_count = u32(len(b.faces))-b.bodies[i].face_start
	}
	step(&s,Cmd_Ingest_Buffer{brep_builder_serialize(&b,context.temp_allocator),"Notch editing"})
	step(&s,Cmd_Select_All_Parts{})
	step(&s,Cmd_Send_Flat{})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Duplicate_Selected_Flats{})
	step(&s,Cmd_Select_Flat{3,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 1")
	cli(&s,"notch_box remove -10000 -10000 10000 10000")
	cli(&s,"expect_notch_count 0")
	step(&s,Cmd_Undo{})
	cli(&s,"expect_notch_count 1")
	step(&s,Cmd_Redo{})
	cli(&s,"expect_notch_count 0")
	cli(&s,"notch_mode off")
	step(&s,Cmd_Select_Flat{4,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 0")
	cli(&s,"notch_box add -10000 -10000 10000 10000")
	cli(&s,"expect_notch_count 1")
	cli(&s,"notch_mode off")

	// Passive refresh must preserve both manual decisions. The duplicate
	// receives the same exclusion as the original before any new scan.
	step(&s,Cmd_Save_Project{path="manual.plyp"})
	step(&s,Cmd_Load_Project{path="manual.plyp"})
	step(&s,Cmd_Select_Flat{6,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 0")
	cli(&s,"notch_mode off")
	step(&s,Cmd_Select_Flat{4,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 1")
	cli(&s,"notch_mode off")

	// An explicit scan refills only confirmed notches in its own scope.
	step(&s,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 1")
	cli(&s,"notch_mode off")
	step(&s,Cmd_Select_Flat{3,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 0")
	cli(&s,"notch_mode off")
	step(&s,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	step(&s,Cmd_Select_Flat{6,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 1")
	cli(&s,"notch_mode off")
	step(&s,Cmd_Select_Flat{4,false})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 1")
	cli(&s,"reset_notches")
	cli(&s,"expect_notch_count 0")
}
