package main

import "core:fmt"
import "core:testing"

// One real component, n independent placements, up to ten members of one
// group on the first sheet. Keep measurements outside the regression suite.
when #config(ITEM_PROFILE,false) {
	@(test)
	test_item_costs :: proc(t: ^testing.T) {
		fmt.println("Item bytes",size_of(Flat_Item),"packed",size_of(Packed_Flat_Item))
		for n in ([?]int{1,1000,10000,200000}) {
			app: App_State
			assert(app_init(&app,true,0))
			defer app_destroy(&app)
			defer free_all(context.temp_allocator)
			assert(app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
			assert(app_execute_command(&app,Cmd_Select_Part{body_id=0}))
			assert(app_execute_command(&app,Cmd_Send_Flat{}))
			vs := &app.vector_space
			base := vs.items[vector_space_find_by_body(vs,0)]
			group := vs.next_item_id+1
			append(&vs.items,Flat_Item{kind=.Group,id=group,parent_id=FLAT_ITEM_NONE})
			reserve(&vs.items,len(vs.items)+n)
			for i in 1..<n {
				it := base
				it.id,it.selected = group+u32(i),false
				it.pos_mm = {500+f64(i%500)*100,500+f64(i/500)*100}
				append(&vs.items,it)
			}
			vs.next_item_id = group+u32(n)+1
			j := 0
			for &it in vs.items {
				if it.kind != .Part { continue }
				if j < 10 { it.parent_id = group }
				j += 1
			}
			vector_space_recompute_ids(vs)
			assert(app_execute_command(&app,Cmd_Clear_Selection{}))
			app_push_undo_snapshot(&app)
			ev := UI_Input{viewport_w=1350,viewport_h=790,dt=1.0/144}
			app_build_ui(&app,ev,nil)
			fmt.println("Placements",n)
			run :: proc(a: ^App_State, name: string,c: Command) {
				free_all(context.temp_allocator)
				start := timer_start()
				ok := app_execute_command(a,c)
				fmt.println(name,ok,timer_elapsed_ms(start),"ms")
			}
			run(&app,"Select",Cmd_Select_Flat{flat_id=base.id})
			run(&app,"Move",Cmd_Translate_Selected_Flats{delta_mm={0.01,0}})
			run(&app,"Rotate",Cmd_Rotate_Selected_Flats{delta_deg=5})
			run(&app,"Inspector",Cmd_Edit_Selected{field=.Pos_X,expression="$+1"})
			run(&app,"Undo",Cmd_Undo{})
			run(&app,"Redo",Cmd_Redo{})
			for id in ([2]u32{group,vs.items[vs.sheet_slots[0]].id}) {
				run(&app,"Select container",Cmd_Select_Flat{flat_id=id})
				run(&app,"Move container",Cmd_Translate_Selected_Flats{delta_mm={0.01,0}})
			}
			run(&app,"Select part",Cmd_Select_Flat{flat_id=base.id})
			run(&app,"Duplicate",Cmd_Duplicate_Selected_Flats{})
			ev.mouse_pos = {120,500}
			ev.mouse_wheel = -1
			app_build_ui(&app,ev,nil)
			start := timer_start()
			for _ in 0..<10 { free_all(context.temp_allocator); app_build_ui(&app,ev,nil) }
			fmt.println("Scroll UI mean",timer_elapsed_ms(start)/10,"ms")
		}
	}
}

@(test)
test_item_capabilities :: proc(t: ^testing.T) {
	for kind in Flat_Item_Kind {
		it := Flat_Item{kind=kind}
		caps := item_capabilities(&it)
		testing.expect(t,.Selectable in caps && .Movable in caps && .Rotatable in caps,fmt.tprintf("%v supports rigid transforms",kind))
		testing.expect(t,(.Flippable in caps) == (kind == .Part))
		testing.expect(t,(.Editable_Text in caps) == (kind == .Label))
	}
}

@(test)
test_unbounded_item_history :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	for i in 0..<391 {
		vs.next_item_id += 1
		append(&vs.items,Flat_Item{kind=.Part,id=vs.next_item_id,parent_id=FLAT_ITEM_NONE,
		                           part_group_id=42,pos_mm={900,900},selected=i<257})
	}
	vector_space_recompute_ids(vs)
	primary := vs.items[100].id
	vs.selected_item = primary
	testing.expect(t,app_execute_command(&app,Cmd_Hierarchy_Select_Step{expand=true,in_vector=true}))
	testing.expect_value(t,vector_space_selected_count(vs),391)
	testing.expect(t,app_execute_command(&app,Cmd_Hierarchy_Select_Step{in_vector=true}))
	testing.expect_value(t,vector_space_selected_count(vs),257)
	testing.expect_value(t,vs.selected_item,primary)
	for i in 1..=1025 { app_vec_outliner_toggle_collapsed(&app,u32(i)) }
	testing.expect(t,app_vec_outliner_is_collapsed(&app,1025))
	app_vec_outliner_toggle_collapsed(&app,1)
	testing.expect(t,!app_vec_outliner_is_collapsed(&app,1) && app_vec_outliner_is_collapsed(&app,1025))
}

@(test)
test_full_group_identifiers :: proc(t: ^testing.T) {
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)
	clear(&vs.items)
	for i in 0..<80 {
		append(&vs.items,Flat_Item{kind=.Sheet,id=u32(i+1),parent_id=FLAT_ITEM_NONE,sheet_rank=u16(i)})
	}
	for i in 0..<160 {
		append(&vs.items,Flat_Item{kind=.Part,id=u32(i+81),parent_id=FLAT_ITEM_NONE,
		                           host_sheet_id=u32(1+i%80),part_group_id=u32(i/80+1)})
	}
	append(&vs.items,Flat_Item{kind=.Label,id=241,parent_id=81,text_height_mm=4})
	vector_index_items(&vs)
	vector_update_part_ids(&vs)
	a,b := vs.items[80].computed_id,vs.items[160].computed_id
	testing.expect(t,len(a) > 128 && len(b) == len(a) && a != b)
	testing.expect(t,raw_data(a) == raw_data(vs.items[159].computed_id))
	testing.expect_value(t,vs.items[240].computed_id,a)
	testing.expect_value(t,vs.label_cache[len(vs.label_cache)-1].text,a)
	_ = vector_space_ensure_label_proj(&vs,b,4)
	testing.expect_value(t,vs.label_cache[len(vs.label_cache)-1].text,b)
	testing.expect_value(t,vs.items[80].instances,80)
}

@(test)
test_label_composition :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	sheet := vs.items[0].id
	testing.expect(t,app_execute_command(&app,Cmd_Add_Label{parent_id=sheet,text_height_mm=6,anchor=.Free}))
	id := vs.selected_item
	i := vector_space_find_by_id(vs,id)
	if !testing.expect(t,i >= 0) { return }
	sel := app_selection(&app)
	testing.expect(t,sel.can_align && .Editable_Text in sel.all_capabilities)
	found := false
	for p in app_build_palette_items(&app) {
		if _,ok := p.cmd.(Cmd_Align_Selected_Flats); ok { found = true }
	}
	testing.expect(t,found)
	testing.expect(t,app_execute_command(&app,Cmd_Align_Selected_Flats{mode=.Left}))
	original := vs.items[i].pos_mm
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={3,2}}))
	moved := vs.items[i].pos_mm
	testing.expect_value(t,moved,original+Vec2_f64{3,2})
	testing.expect(t,app_execute_command(&app,Cmd_Rotate_Selected_Flats{delta_deg=30}))
	testing.expect_value(t,vs.items[i].rot_deg,f64(30))
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,vs.items[i].pos_mm,moved)
	testing.expect_value(t,vs.items[i].rot_deg,f64(0))
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t,vs.items[i].rot_deg,f64(30))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=sheet,additive=true}))
	sel = app_selection(&app)
	testing.expect(t,.Editable_Text in sel.any_capabilities && .Editable_Text not_in sel.all_capabilities)
	testing.expect(t,!sel.can_align)
	local := vs.items[i].pos_mm
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={10,5}}))
	testing.expect_value(t,vs.items[i].pos_mm,local)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=id}))
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	testing.expect(t,vs.selected_item != id && app_selection(&app).can_align)
}

@(test)
test_outliner_projection :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Add_Sheet{size_mm={300,200}}))
	id := vs.selected_item
	o := &app.outliner
	o.sort,o.descending = 3,true
	o = outliner_project(&app,"")
	if !testing.expect(t,len(o.arranged) >= 4) { return }
	testing.expect_value(t,vs.items[o.arranged[0].index].computed_id,"B")
	testing.expect_value(t,o.arranged[1].depth,1)
	o.valid = false
	ui_text_input_set(&o.inputs[1],"label")
	ui_text_input_set(&o.inputs[0],"A")
	o = outliner_project(&app,"")
	testing.expect_value(t,len(o.arranged),2)
	testing.expect_value(t,vs.items[o.arranged[0].index].computed_id,"A")
	testing.expect_value(t,vs.selected_item,id)
	testing.expect(t,app_execute_command(&app,Cmd_Row_Visibility{source=.Item,id=vs.items[0].id}))
	testing.expect(t,arrange_hidden(vs,&vs.items[1]))
	testing.expect(t,app_execute_command(&app,Cmd_Row_Visibility{source=.Item,id=vs.items[0].id}))
	testing.expect(t,!arrange_hidden(vs,&vs.items[1]))
}

@(test)
test_outliner_input_and_pose_history :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	vs := &app.vector_space
	slot := vector_space_find_by_body(vs,0)
	if !testing.expect(t,slot >= 0) { return }
	id := vs.items[slot].id
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=id}))
	panel,_,ok := panel_find_view(app.panels,.Outliner)
	if !testing.expect(t,ok) { return }
	ev := UI_Input{viewport_w=1400,viewport_h=800,dt=0.016}
	app_build_ui(&app,ev,nil)
	app_build_ui(&app,ev,nil)
	key := fnv64a_str(fmt.tprintf("out_search_%d_1",panel))
	box := ui_box_lookup_or_create(&app.ui,key)
	ev.mouse_pos = rect_center(box.rect)
	ev.mouse_left_dn,ev.mouse_left = true,true
	app_build_ui(&app,ev,nil)
	_ = app_drain_commands(&app)
	ev.mouse_left_dn,ev.mouse_left,ev.mouse_left_up = false,false,true
	app_build_ui(&app,ev,nil)
	_ = app_drain_commands(&app)
	testing.expect(t,outliner_editing(&app))
	ev.mouse_left_up,ev.key_count = false,1
	ev.keys[0] = {char_rune='P'}
	app_process_keyboard(&app,ev)
	testing.expect_value(t,ui_text_input_str(&app.outliner.inputs[1]),"P")
	ev.keys[0] = {vk=VK_ESCAPE}
	app_process_keyboard(&app,ev)
	testing.expect(t,!outliner_editing(&app))
	testing.expect_value(t,vs.selected_item,id)
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={1,0}}))
	before := vs.items[slot].pos_mm
	revision := vs.revision
	_ = app_selection(&app)
	app.vector_cache.links_valid = true
	app.vector_cache.links_revision = revision
	app.outliner.selection_valid = true
	testing.expect(t,app_execute_command(&app,Cmd_Toggle_Tab_Bar_Side{panel_id=panel}))
	testing.expect(t,app.undo_synced && selection_current(&app) && app.vector_cache.links_valid && app.outliner.selection_valid)
	testing.expect_value(t,vs.revision,revision)
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={2,0}}))
	testing.expect_value(t,len(app.undo_stack[app.undo_cursor].deltas),1)
	testing.expect(t,app.vector_cache.links_valid)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect_value(t,vs.items[slot].pos_mm,before)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	testing.expect_value(t,vs.items[slot].pos_mm,before+Vec2_f64{2,0})
}
