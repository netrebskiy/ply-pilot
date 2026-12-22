package main

import "core:fmt"
import "core:testing"

@(test)
test_arrangement_interference :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	plate := test_id_projection(vs,true,true)
	disk :: proc(vs: ^Vector_Space_State,r: f64) -> u32 {
		loops := [?]Packed_Proj_Loop{{is_outer=1,seg_count=1}}
		segs := [?]Packed_Proj_Seg{{kind=u8(Proj_Seg_Kind.Circle),center={r,r},radius=r}}
		return proj_pool_intern_packed(&vs.proj_pool,1,{},{max={2*r,2*r}},loops[:],segs[:],nil,nil)
	}
	small,plug := disk(vs,1),disk(vs,2)
	vs.items[0].pos_mm = {-10,-10} // Leave room for the rotated plate.
	test_id_copy(vs,plate,1,{0,0})
	test_id_copy(vs,small,2,{4,11}) // Inside a slot.
	test_id_copy(vs,plug,3,{13,10}) // Exact fit in the other hole.
	test_id_copy(vs,plate,1,{30,0}) // Shared edge.
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	check :: proc(t: ^testing.T,app: ^App_State,expected: ..u32) {
		testing.expect(t,app_execute_command(app,Cmd_Check_Interference{}))
		if !testing.expect_value(t,len(app.analysis.hits),len(expected)) { return }
		for id,i in expected { testing.expect_value(t,app.analysis.hits[i].id,id) }
	}
	check(t,&app)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=4}))
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={1.1,0}}))
	testing.expect_value(t,len(app.analysis.hits),0)
	check(t,&app,3,4)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,len(app.analysis.hits),2)
	check(t,&app)
	vs.items[3].pos_mm = {24,11} // Engraving is solid material.
	check(t,&app,3,4)
	vs.items[3].pos_mm = {30,11} // External tangent.
	vs.items[5].pos_mm = {100,0}
	check(t,&app)
	vs.items[5].pos_mm = {0,0}
	check(t,&app,3,6) // Coincident linked copies.
	vs.items[5].rot_deg = 90
	vs.items[5].pos_mm = {1,0}
	vector_space_recompute_ids(vs)
	check(t,&app,3,5,6)
	// The stack of three only counts once a second sheet covers it.
	for i in 0..<300 { test_id_copy(vs,small,2,{500+f64(i)*3,10}) }
	test_id_copy(vs,small,2,{500,10})
	test_id_copy(vs,small,2,{500,10})
	vector_space_recompute_ids(vs)
	check(t,&app,3,5,6)
	testing.expect(t,app_execute_command(&app,Cmd_Add_Sheet{size_mm={950,100},pos_mm={490,0},has_pos=true}))
	check(t,&app,3,5,6,7,307,308)
	testing.expect(t,app_execute_command(&app,Cmd_New_Project{}))
	testing.expect(t,!app.analysis.checked && len(app.analysis.hits)==0)
}

@(test)
test_interference_sheet_boundaries :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	proj := test_id_projection(vs,false,false)
	test_id_copy(vs,proj,1,{0,20})
	test_id_copy(vs,proj,1,{10,20})
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Check_Interference{}))
	testing.expect_value(t,len(app.analysis.hits),2)

	// An overhanging part can retain its sheet ID.
	testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{item_id=3,pos_mm={-5,20}}))
	testing.expect(t,vs.items[2].overhang_warn && vs.items[2].host_sheet_id == vs.items[3].host_sheet_id)
	testing.expect(t,app_execute_command(&app,Cmd_Check_Interference{}))
	testing.expect_value(t,len(app.analysis.hits),0)

	// Even where sheets overlap in Arrange, different sheets cut separately.
	testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{item_id=3,pos_mm={0,20}}))
	testing.expect(t,app_execute_command(&app,Cmd_Add_Sheet{size_mm={100,100},pos_mm={10,0},has_pos=true}))
	testing.expect(t,vs.items[2].host_sheet_id == 1 && vs.items[3].host_sheet_id == 5)
	testing.expect(t,app_execute_command(&app,Cmd_Check_Interference{}))
	testing.expect_value(t,len(app.analysis.hits),0)
}

@(test)
test_analysis_controls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	proj := test_id_projection(vs,false,false)
	for group in 1..=2 { test_id_copy(vs,proj,u32(group),{30,30}) }
	vector_space_recompute_ids(vs)
	pid,_,ok := panel_find_view(app.panels,.BOM)
	if !testing.expect(t,ok) { return }
	input := UI_Input{viewport_w=1440,viewport_h=820,dt=0.016}
	app_build_ui(&app,input,nil)
	test_click_box(&app,input,fmt.tprintf("analysis_missing_%d",pid))
	testing.expect(t,app.analysis.missing_collapsed && !app.analysis.interference_collapsed)
	test_click_box(&app,input,fmt.tprintf("labels_row_%d_3",pid))
	testing.expect(t,vs.items[2].selected)
	test_click_box(&app,input,fmt.tprintf("analysis_labels_%d",pid))
	testing.expect(t,app.analysis.labels_collapsed && !app.analysis.interference_collapsed)
	test_click_box(&app,input,fmt.tprintf("analysis_interference_%d",pid))
	testing.expect(t,app.analysis.interference_collapsed && !app.analysis.checked)
	app.headless = false
	test_click_box(&app,input,fmt.tprintf("analysis_check_%d",pid))
	testing.expect(t,app.analysis.pending && !app.analysis.checked)
	app_wait_idle(&app)
	interference_consume(&app)
	app.headless = true
	app_build_ui(&app,input,nil)
	testing.expect(t,!app.analysis.interference_collapsed && app.analysis.missing_collapsed && len(app.analysis.hits)==2)
	test_click_box(&app,input,fmt.tprintf("interference_row_%d_4",pid))
	testing.expect(t,vs.items[3].selected && !vs.items[2].selected)
}
