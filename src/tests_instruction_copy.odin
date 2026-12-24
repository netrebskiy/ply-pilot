package main

import "core:testing"
import "core:fmt"

@(test)
instruction_ghost_unchanged :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/ghost_unchanged") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	cli(&s,"instr Ghost_Unchanged")
	testing.expect(t,!a.instr.changed)
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Hide")
	cli(&s,"instr Insert_After")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Show")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Hide")
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Transform 3d Move world 10 0 0")
	cli(&s,"instr Deselect")
	cli(&s,"instr Ghost_Unchanged")
	flags := instr_tile(a,1,{}).flags
	testing.expect(t,flags[0] & (BODY_FLAG_HIDDEN | 1024) == 0 && flags[1] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,flags[2] & 1024 == 0)
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Show")
	cli(&s,"instr Insert_After")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Color 123456")
	cli(&s,"instr Deselect")
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	app_process_keyboard(a,{mouse_pos={250,250},key_count=2,keys={0={vk='V',scan=47},1={vk='F',scan=33}}})
	_ = app_drain_commands(a)
	ghosted := instr_tile(a,2,{}).flags
	testing.expect(t,ghosted[0] & 1024 != 0 && ghosted[1] & 1024 == 0 && ghosted[2] & 1024 != 0)
	testing.expect(t,instr_tile(a,1,{}).flags[2] & 1024 == 0)
	cli(&s,"instr Ghost_Unchanged")
	testing.expect(t,!a.instr.changed)
	step(&s,Cmd_Undo{})
	restored := instr_tile(a,2,{}).flags
	testing.expect(t,restored[0] & 1024 == 0 && restored[2] & 1024 == 0)
	step(&s,Cmd_Redo{})
	testing.expect(t,instr_tile(a,2,{}).flags[2] & 1024 != 0)
}

@(test)
instruction_copy_workflow :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/propagation") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	for _ in 1 ..< 8 { cli(&s,"instr Insert_After") }
	if !testing.expect(t,len(doc.views) == 8) { return }
	cli(&s,"instr Activate_Step 1")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Ghost")
	cli(&s,"instr Color 123456")
	append(&doc.details,Instr_Detail{kind=.Patch,view=1,key=doc.keys[0]})
	cli(&s,"instr Activate_Step 2")
	cli(&s,"instr Hide")
	instr_resolve_usage(a)
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Color 654321")
	cli(&s,"instr Activate_Step 4")
	cli(&s,"instr Rope")
	cli(&s,"instr Toggle_Rope_Edit")
	cli(&s,"instr Rope_Color 118833")
	id := rope_focus_id(doc)
	step(&s,Cmd_Select_Part{0,true})
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Fade")
	cli(&s,"instr Xray")
	cli(&s,"instr Zoom 2")
	camera := instr_work_view(a).camera
	for n,i in ([]int{1,2,6}) { cli(&s,fmt.tprintf("instr Select %d%s",n,i == 0 ? "" : " add")) }
	cli(&s,"instr Material Metal")
	if !testing.expect(t,doc.active == 3 && instr_work_view(a).camera == camera && len(doc.selected) == 3 && rope_focus_id(doc) == id && id != 0) { return }
	chord :: proc(a: ^App_State,scan: u32) {
		mouse := scan == 31 ? rect_center(a.instr.board.rect) : rect_center(a.ui.design_rect)
		app_process_keyboard(a,{mouse_pos=mouse,key_count=2,keys={0={vk='D',scan=32},1={vk=studio_key(scan),scan=scan}}})
		_ = app_drain_commands(a)
	}
	doc.board.rect = {500,0,1000,500}
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	chord(a,31)
	for d in doc.details { testing.expect(t,d.kind != .Patch) }
	for v,i in doc.views {
		copied := i == 0 || i == 1 || i == 3 || i == 5
		o,_ := instr_override(doc,v.id,doc.keys[0])
		testing.expect(t,(o.material == .Metal) == copied && o.color == 0 && o.visibility == (i == 0 ? 1024 : i == 1 ? BODY_FLAG_HIDDEN : 0))
		tile := instr_tile(a,i,{})
		testing.expect(t,(tile.flags[1] & 8192 != 0) == copied && tile.effects.xray == copied)
		testing.expect(t,len(tile.effects.ropes) == (i == 3 ? 1 : 0))
	}
	if !testing.expect(t,len(doc.knots) == 8 && rope_verify(doc)) { return }
	cli(&s,"instr Copy_Selected")
	testing.expect(t,!doc.changed)
	step(&s,Cmd_Undo{})
	old,_ := instr_override(doc,1,doc.keys[0])
	testing.expect(t,len(doc.knots) == 2 && old.color == 0x1123456 && rope_focus_id(doc) == id)
	step(&s,Cmd_Redo{})
	testing.expect(t,len(doc.knots) == 8)
	step(&s,Cmd_Undo{})
	chord(a,47)
	chord(a,33)
	testing.expect(t,doc.copy_visibility && len(doc.knots) == 10 && len(doc.selected) == 3 && instr_work_view(a).camera == camera)
	instr_resolve_maps(a)
	cli(&s,"instr Select 4 add")
	chord(a,48)
	testing.expect(t,!doc.usage.mapped && doc.usage.first[0] == 1)
	if !testing.expect(t,len(doc.knots) == 16 && rope_verify(doc)) { return }
	for v in doc.views {
		o,_ := instr_override(doc,v.id,doc.keys[0])
		testing.expect(t,o.visibility == 0 && o.material == .Metal)
	}
	other,_ := instr_override(doc,2,doc.keys[2])
	testing.expect(t,other.color == 0x1654321)
	cli(&s,"instr Select 4 add")
	testing.expect(t,!doc.selected[4] && doc.active == 3)
	step(&s,Cmd_Render_PNG{"mixed.png",1280,800,""})
	cli(&s,"instr_png copy.png 150 1")
	cli(&s,"instr Activate_Step 5")
	cli(&s,"instr Select_Rope 1")
	cli(&s,"instr Rope_Point 4 7 0 0")
	cli(&s,"instr Activate_Step 4")
	testing.expect(t,rope_focus_id(doc) == id && doc.details[doc.rope_edit-1].radius != 7)
	cli(&s,"instr Select 5")
	cli(&s,"instr Insert 1")
	testing.expect(t,doc.views[doc.active].id == 4 && doc.views[0].id == 5)
	cli(&s,"instr Copy_Forward")
	testing.expect(t,!doc.changed)
	cli(&s,"instr Copy_Backward")
	testing.expect(t,doc.changed)
	step(&s,Cmd_Save_Project{path="copy.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="copy.plyp"})
	testing.expect(t,len(doc.knots) == 16 && rope_verify(doc))
	for d in doc.details { if d.kind == .Rope { testing.expect(t,rope_id(d) == id && d.radius != 7) } }
	// A knot-based file from before IDs used a zero-filled legacy point.
	for &d in doc.details { if d.kind == .Rope { d.p[1] = {} } }
	step(&s,Cmd_Save_Project{path="legacy.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="legacy.plyp"})
	seen := make(map[u64]bool,context.temp_allocator)
	for d in doc.details {
		if d.kind != .Rope { continue }
		testing.expect(t,rope_id(d) != 0 && !seen[rope_id(d)])
		seen[rope_id(d)] = true
	}
	testing.expect(t,len(seen) == 8)
}

when #config(PROFILE_STEP_COPY,false) {
	@(test)
	instruction_copy_profile :: proc(t: ^testing.T) {
		a: App_State
		if !app_init(&a,true,1) { return }
		defer app_destroy(&a)
		defer free_all(context.temp_allocator)
		s := &a.instr
		_ = app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})
		_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
		_ = app_execute_command(&a,Cmd_Instr{action=.New_Step})
		for _ in 0 ..< 1000 { _ = instr_apply(&a,{action=.Insert_After}) }
		_ = app_execute_command(&a,Cmd_Instr{action=.Activate_Step,id=1})
		_ = app_execute_command(&a,Cmd_Instr{action=.Rope})
		_ = app_execute_command(&a,Cmd_Instr{action=.Toggle_Rope_Edit})
		_ = app_execute_command(&a,Cmd_Select_Part{0,true})
		_ = app_execute_command(&a,Cmd_Select_Part{1,true})
		_ = app_execute_command(&a,Cmd_Instr{action=.Fade})
		_ = app_execute_command(&a,Cmd_Instr{action=.Material,id=u32(Instr_Material.Metal)})
		start := timer_start()
		_ = app_execute_command(&a,Cmd_Instr{action=.Copy_Forward})
		elapsed := timer_elapsed_ms(start)
		fmt.printf("Mixed copy with history, %d views, %d overrides, %d details, %d knots, %.3f ms\n",len(s.views),len(s.overrides),len(s.details),len(s.knots),elapsed)
		instr_clear(s)
		n := 200000
		resize(&s.keys,n)
		for &key,i in s.keys { key = u64(i+1) }
		a.selected_parts = make([]bool,n,context.temp_allocator)
		a.selected_parts[0],a.selected_parts[n-1] = true,true
		for i in 1 ..= 1001 { append(&s.views,Instr_View{id=u32(i)}) }
		instr_append_override(s,{view=1,key=1,material=.Metal})
		instr_append_override(s,{view=1,key=u64(n),material=.Metal})
		s.selected[2] = true
		for mode in ([]Instr_Action{.Copy_Selected,.Copy_Forward}) {
			start = timer_start()
			_ = instr_propagate(&a,mode)
			fmt.printf("%v 200000 parts, 2 selected, 1001 views, %d total overrides, %.3f ms\n",mode,len(s.overrides),timer_elapsed_ms(start))
		}
	}
}

@(test)
instruction_copy_splines :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/spline-copy") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	for i in 0 ..< 3 {
		cli(&s,"instr Rope")
		cli(&s,fmt.tprintf("instr Rope_Point 4 %d 0 0",i+1))
		cli(&s,"instr Toggle_Rope_Edit")
	}
	cli(&s,"instr Duplicate")
	cli(&s,"instr Activate_Step 1")
	cli(&s,"instr Select_Rope 1")
	cli(&s,"instr Toggle_Rope_Edit")
	cli(&s,"instr Insert_Knot 0 0.5")
	cli(&s,"instr Toggle_Closed")
	cli(&s,"instr Toggle_Rope_Edit")
	cli(&s,"instr Select_Rope 3 add")
	cli(&s,"instr Tree_Select 0 add")
	cli(&s,"instr Fade")
	cli(&s,"instr Xray")
	cli(&s,"instr Hide")
	testing.expect(t,len(doc.rope_ids) == 2 && len(instr_tile(a,0,{}).effects.ropes) == 1)
	cli(&s,"instr Show")
	cli(&s,"instr Select_Rope 3 add")
	testing.expect(t,len(doc.rope_ids) == 1 && app_selected_part_count(a) > 0)
	cli(&s,"instr Select_Rope 3 add")
	preview := instr_tile(a,-1,{},true)
	testing.expect(t,preview.effects.selected_rope == {1,4})
	testing.expect(t,instr_tile(a,0,{}).effects.selected_rope == {})
	cli(&s,"instr Toggle_Rope 1")
	cli(&s,"instr Copy_Forward")
	if !testing.expect(t,rope_verify(doc) && len(doc.knots) == 14) { return }
	testing.expect(t,rope_closed(doc.details[3]) && !rope_hidden(doc.details[3]) && doc.details[3].face & ROPE_XRAY != 0)
	testing.expect(t,doc.details[4].radius == 2 && doc.details[4].face & ROPE_FLAGS == 0)
	testing.expect(t,doc.details[5].face & ROPE_FADE != 0)
	cli(&s,"instr Toggle_Copy_Visibility")
	cli(&s,"instr Copy_Forward")
	testing.expect(t,rope_hidden(doc.details[3]))
	cli(&s,"instr Copy_Forward")
	testing.expect(t,!doc.changed)
	step(&s,Cmd_Undo{})
	testing.expect(t,!rope_hidden(doc.details[3]) && len(doc.rope_ids) == 2)
	cli(&s,"instr Clear_Selection")
	cursor := a.undo_cursor
	cli(&s,"instr Copy_Selected")
	cli(&s,"instr Deselect")
	cli(&s,"instr Copy_Forward")
	testing.expect(t,a.undo_cursor == cursor)
	cli(&s,"instr Select 1")
	cli(&s,"instr Delete")
	testing.expect(t,len(doc.views) == 1 && doc.views[doc.active].id == 2 && !instr_draft(doc))
	cli(&s,"instr All")
	cli(&s,"instr Delete")
	testing.expect(t,instr_draft(doc) && len(doc.knots) == 0)
}

@(test)
instruction_duplicate_steps :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/duplicate-steps") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	place_callout_parts(&s,2)
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr Duplicate")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Color 115599")
	for _ in 0..<4 { cli(&s,"instr Duplicate") }
	if !testing.expect(t,len(d.views)==5 && d.pages==2) { return }
	cli(&s,"instr Activate_Step 3")
	cli(&s,"instr Color 229955")
	cli(&s,"instr Rope")
	cli(&s,"instr Activate_Step 1")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Callout")
	cli(&s,"instr Activate_Step 5")
	cli(&s,"instr Select 3")
	cli(&s,"instr Select 1 add")
	d.board.rect,d.board.zoom = {500,0,1000,500},1
	duplicate :: proc(a: ^App_State) {
		app_process_keyboard(a,{mouse_pos={550,40},key_count=2,keys={
			0={vk='D',scan=32,shift=true},1={vk='D',scan=32,shift=true,repeated=true},
		}})
		_ = app_drain_commands(a)
	}
	check :: proc(t: ^testing.T,d: ^Instr_State) {
		if !testing.expect(t,len(d.views)==7 && d.pages==2) { return }
		for id,i in ([7]u32{1,2,3,6,7,4,5}) { testing.expect(t,d.views[i].id==id) }
		testing.expect(t,d.views[3].page==1 && d.views[4].page==1 && d.views[6].page==2)
		for source,i in ([2]int{0,2}) {
			v,clone := d.views[source],d.views[i+3]
			testing.expect(t,clone.pos==v.pos+Vec2_f64{30,10} && clone.camera==v.camera && clone.scale==v.scale)
		}
		for color,i in ([2]u32{0x1115599,0x1229955}) {
			o,_ := instr_override(d,u32(i)+6,d.keys[0])
			testing.expect(t,o.color==color)
		}
		callouts,ropes := 0,0
		for o in d.objects {
			if o.kind==.Callout && instr_callout(o).parent==6 {
				testing.expect(t,o.page==1 && instr_callout(o).parent_center==d.views[3].pos+instr_half(d.views[3]))
				callouts += 1
			}
		}
		for item in d.details { if item.kind==.Rope && item.view==7 { ropes += 1 } }
		testing.expect(t,callouts==1 && ropes==1 && rope_verify(d))
	}
	before := a.undo_cursor
	original := d.views[0]
	duplicate(a)
	instr_edit_input(a,{mouse_pos={580,50},d_held=true})
	if !testing.expect(t,len(d.edit.step_copies)==2 && d.edit.offset=={30,10} && !d.edit.insert) { return }
	testing.expect(t,d.views[0]==original && len(d.views)==5 && d.next_id==5 && a.undo_cursor==before)
	d.board.pan = {20,20}
	step(&s,Cmd_Render_PNG{"preview.png",1600,960,""})
	if !testing.expect(t,len(d.board.bounds)==7) { return }
	testing.expect(t,rect_center(d.board.bounds[5])-rect_center(d.board.bounds[0])==Vec2{30,10})
	instr_edit_key(a,{vk=VK_ESCAPE})
	testing.expect(t,d.edit.mode==.None && len(d.views)==5 && d.next_id==5 && d.pages==2 && a.undo_cursor==before)
	d.board.rect,d.board.zoom = {500,0,1000,500},1
	duplicate(a)
	instr_edit_input(a,{mouse_pos={580,50},mouse_left_dn=true})
	testing.expect(t,d.views[0]==original)
	check(t,d)
	testing.expect(t,a.undo_cursor==before+1 && d.active==4 && len(d.selected)==2 && d.selected[6] && d.selected[7])
	step(&s,Cmd_Undo{})
	testing.expect(t,len(d.views)==5 && d.pages==2 && d.views[3].id==4 && 6 not_in d.owners && 7 not_in d.owners)
	step(&s,Cmd_Redo{})
	check(t,d)
	step(&s,Cmd_Save_Project{path="steps.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="steps.plyp"})
	check(t,d)
	d.board.rect,d.board.zoom = {500,0,1000,500},1
	cli(&s,"instr Clear_Selection")
	duplicate(a)
	testing.expect(t,len(d.views)==7)
	cli(&s,"instr Select 2")
	duplicate(a)
	instr_edit_input(a,{mouse_pos={570,80}})
	instr_edit_key(a,{vk=VK_RETURN})
	instr_edit_input(a,{mouse_pos={570,80}})
	testing.expect(t,len(d.views)==8 && d.views[2].id==8 && d.views[3].id==3 && d.selected[8])
	cli(&s,"instr Note Tip 100 90")
	n := len(d.objects)
	cli(&s,"instr All")
	cli(&s,fmt.tprintf("instr Select_Object %d add",n-1))
	cli(&s,"instr Duplicate_Objects canvas 20 15")
	testing.expect(t,len(d.objects)==n+3 && d.objects[n].kind==.Note && d.objects[n].pos==d.objects[n-1].pos+Vec2_f64{20,15})
	testing.expect(t,len(d.views)==16 && len(d.selected)==9 && d.views[8].id==9 && d.views[15].id==16)
}

@(test)
instruction_duplicate_objects :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/duplicate-objects") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,doc := &s.app,&s.app.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	cli(&s,"instr Rope")
	cli(&s,"instr Insert_Knot 0 0.5")
	cli(&s,"instr Toggle_Closed")
	cli(&s,"instr Rope_Point 5 10 0 0")
	cli(&s,"instr Rope_Color 118833")
	doc.board.rect,doc.board.zoom = {500,0,1000,500},1
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	duplicate :: proc(a: ^App_State,m: Vec2) {
		app_process_keyboard(a,{mouse_pos=m,key_count=1,keys={0={vk='D',scan=32,shift=true}}})
		_ = app_drain_commands(a)
	}
	original := doc.details[0]
	id := rope_focus_id(doc)
	duplicate(a,{40,40})
	instr_edit_input(a,{mouse_pos={70,70}})
	if !testing.expect(t,doc.edit.rope && len(doc.details) == 1 && len(doc.knots) == 3) { return }
	preview := instr_tile(a,-1,{},true).effects
	testing.expect(t,preview.selected_rope == {3,3} && len(preview.ropes) == 6 && preview.ropes[0] != preview.ropes[3])
	testing.expect(t,len(instr_tile(a,0,{}).effects.ropes) == 3)
	instr_edit_key(a,{vk=VK_ESCAPE})
	testing.expect(t,doc.edit.mode == .None && doc.rope_nodes && doc.details[0] == original && doc.next_rope == id)

	cli(&s,"instr Rope")
	cli(&s,"instr Select_Rope 1")
	cli(&s,"instr Select_Rope 2 add")
	duplicate(a,{40,40})
	instr_edit_input(a,{mouse_pos={60,70},mouse_left_dn=true})
	if !testing.expect(t,len(doc.details) == 4 && len(doc.knots) == 10 && rope_verify(doc)) { return }
	testing.expect(t,len(doc.rope_ids) == 2 && rope_focus_id(doc) == rope_id(doc.details[3]))
	for i in 0..<2 {
		base,clone := doc.details[i],doc.details[i+2]
		testing.expect(t,!rope_selected(doc,base) && rope_selected(doc,clone))
		clone.key,clone.p[1].x = base.key,base.p[1].x
		testing.expect(t,clone == base)
	}
	shift := doc.knots[5].p[0]-doc.knots[0].p[0]
	testing.expect(t,length64(shift) > 0)
	for k,i in doc.knots[:5] {
		for p,j in k.p { testing.expect(t,length64(doc.knots[i+5].p[j]-p-shift) < 1e-9) }
	}
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.details) == 2 && len(doc.knots) == 5 && doc.details[0] == original)
	step(&s,Cmd_Redo{})
	testing.expect(t,len(doc.details) == 4 && rope_verify(doc))
	cli(&s,"instr Select_Rope 1")
	cli(&s,"instr Duplicate_Objects 3d 25 0")
	cli(&s,"instr Rope_Point 4 7 0 0")
	testing.expect(t,len(doc.details) == 5 && doc.details[4].radius == 7 && doc.details[0] == original)

	cli(&s,"instr Note Tip 100 90")
	cli(&s,"instr Arrow 150 28")
	n := len(doc.objects)
	cli(&s,fmt.tprintf("instr Select_Object %d",n-2))
	cli(&s,fmt.tprintf("instr Select_Object %d add",n-1))
	doc.board.rect,doc.board.zoom = {500,0,1000,500},1
	duplicate(a,{550,40})
	if !testing.expect(t,doc.edit.canvas && instr_stationary_count(doc) == 2) { return }
	instr_edit_input(a,{mouse_pos={580,60}})
	testing.expect(t,len(doc.objects) == n && doc.edit.offset == {30,20})
	instr_edit_key(a,{vk=VK_ESCAPE})
	testing.expect(t,doc.edit.mode == .None && len(doc.objects) == n)
	cli(&s,"instr Duplicate_Objects canvas 30 20")
	if !testing.expect(t,len(doc.objects) == n+2 && len(doc.selected) == 2) { return }
	for i in n..<n+2 {
		o,copy := doc.objects[i-2],doc.objects[i]
		testing.expect(t,copy.pos == o.pos+Vec2_f64{30,20} && copy.text == o.text && copy.id != o.id && doc.selected[instr_object_id(copy)])
	}
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects) == n)
}
