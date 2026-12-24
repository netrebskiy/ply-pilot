package main

import "core:testing"

@(test)
test_insert_after_stays_on_page :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/insert_after") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	cli(&s,"instr Reflow 1 Hero")
	cli(&s,"instr Duplicate")
	cli(&s,"instr Activate_Step 1")
	if !testing.expect(t,d.pages==2 && len(d.views)==2) { return }
	for locked in ([2]bool{false,true}) {
		if locked { cli(&s,"instr Layout_Lock 1 on") }
		// Canvas selection must not redirect capture away from the active step.
		cli(&s,"instr Select_Object 1")
		first,last := d.views[0],d.views[1]
		top,bottom := d.objects[0],d.objects[1]
		app_process_keyboard(a,{key_count=1,keys={0={vk='E',scan=18,alt=true,shift=true}}})
		_ = app_drain_commands(a)
		if !testing.expect(t,d.pages==2 && len(d.views)==3 && d.active==1) { return }
		v := d.views[1]
		testing.expect(t,v.page==1 && v.pos!=first.pos && d.selected[u64(v.id)])
		testing.expect(t,d.views[0]==first && d.views[2]==last && d.objects[0]==top && d.objects[1]==bottom)
		step(&s,Cmd_Undo{})
		testing.expect(t,len(d.views)==2 && d.views[0]==first && d.views[1]==last)
		cli(&s,"instr Activate_Step 1")
	}
}

@(test)
integration_page_flow :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/page_flow") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	cli(&s,"instr Layout_Lock 1 on")
	cli(&s,"instr Add_Page")
	cli(&s,"instr Page_Format 2 A4_Portrait")
	cli(&s,"instr Note Inside 140 225")
	cli(&s,"instr Note Loose -200 90")
	if !testing.expect(t,d.pages==2 && len(d.objects)==4 && d.objects[2].page==2 && d.objects[3].page==0) { return }
	a.ui.input = {}
	b := &d.board
	b.rect,b.pan,b.zoom = {0,0,800,800},{100,40},1
	first,last,note,loose := d.objects[0],d.objects[1],d.objects[2],d.objects[3]
	testing.expect(t,last.pos=={95,205})
	cursor := a.undo_cursor
	for escape in ([2]bool{true,false}) {
		step(&s,Cmd_Instr{action=.Begin_Insert_Page})
		if escape { app_process_keyboard(a,{key_count=1,keys={0={vk=VK_ESCAPE}}}) }
		else { app_canvas_pointer(a,{mouse_pos={300,230},mouse_right_dn=true}) }
		testing.expect(t,!d.inserting_page && d.pages==2 && a.undo_cursor==cursor)
	}
	step(&s,Cmd_Instr{action=.Begin_Insert_Page})
	for m,i in ([3]Vec2{{300,32},{300,230},{300,570}}) {
		n,_ := instr_page_gap(a,m)
		testing.expect(t,n==u32(i+1))
	}
	app_canvas_pointer(a,{mouse_pos={300,230},mouse_left_dn=true})
	if !testing.expect(t,d.pages==3 && !d.inserting_page && a.undo_cursor==cursor+1) { return }
	p := instr_page(d,2)^
	testing.expect(t,p.pos=={0,205} && p.format==first.format && !p.layout_locked && d.selected[instr_object_id(p)])
	testing.expect(t,d.objects[0]==first && d.objects[2].id==last.id && d.objects[2].pos=={95,410})
	testing.expect(t,d.objects[3].page==3 && d.objects[3].pos==note.pos+{0,205} && d.objects[4]==loose)
	step(&s,Cmd_Undo{})
	testing.expect(t,d.pages==2 && d.objects[1]==last && d.objects[2]==note)
	step(&s,Cmd_Redo{})
	if !testing.expect(t,d.pages==3 && d.objects[1]==p) { return }
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Property Format 2")
	testing.expect(t,d.objects[1].pos=={95,205} && d.objects[2].pos=={95,507} && d.objects[3].pos==note.pos+{0,302})
	step(&s,Cmd_Undo{})
	testing.expect(t,d.objects[1]==p && d.objects[3].pos==note.pos+{0,205})
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Delete")
	testing.expect(t,d.pages==2 && d.objects[1]==last && d.objects[2]==note)
	before := d.views[0]
	cli(&s,"instr Insert_Page 1")
	testing.expect(t,d.views[0].id==before.id && d.views[0].pos==before.pos+{0,205} && d.views[0].page==2)
	cli(&s,"instr Insert_Page 4")
	testing.expect(t,instr_page(d,4).format==.A4_Portrait && instr_page(d,4).pos=={95,712})
	step(&s,Cmd_Save_Project{path="flow.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="flow.plyp"})
	testing.expect(t,d.pages==4 && instr_page(d,4).pos=={95,712} && d.views[0].pos==before.pos+{0,205})
}
