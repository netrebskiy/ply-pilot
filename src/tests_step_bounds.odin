package main

import "core:testing"
import "core:fmt"

@(test)
test_step_bounds_locality :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	for cmd in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions},
		Cmd_Instr{action=.New_Step},Cmd_Select_Part{body_id=0},Cmd_Instr{action=.Color,text="FF0000"},
		Cmd_Instr{action=.Duplicate},Cmd_Instr{action=.Duplicate},Cmd_Instr{action=.Activate_Step,id=1},
		Cmd_Select_Part{body_id=0}}) {
		if !testing.expect(t,app_execute_command(&a,cmd),fmt.tprintf("Setup command %v",cmd)) { return }
	}
	a.ui.design_rect,a.ui.has_design_rect = {0,0,320,320},true
	r := Rect{0,0,320,320}
	v := s.views[0]
	if !testing.expect(t,v.id==1 && instr_owner(s,2)==1 && instr_owner(s,3)==1) { return }
	for view in s.views { _ = instr_step_pick_rect(&a,view,r) }
	before := instr_step_pick_rect(&a,v,r)
	for cmd in ([]Command{Cmd_Instr{action=.Note,text="Note",delta={10,10,0}},
		Cmd_Instr{action=.Insert_Page,id=1},Cmd_Instr{action=.Color,text="00FF00"},Cmd_Instr{action=.Ghost}}) {
		testing.expect(t,app_execute_command(&a,cmd))
		testing.expect(t,len(s.part_bounds)==3)
	}
	for area in ([3]Rect{{20,20,340,340},{-20,80,620,720},{0,0,320,320}}) {
		cached := instr_step_pick_rect(&a,v,area)
		delete_key(&s.part_bounds,v.id)
		testing.expect(t,cached==instr_step_pick_rect(&a,v,area))
	}
	for accept in ([2]bool{false,true}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Start_Edit,mode=.Move}))
		preview := before
		for dx in ([2]f32{18,44}) {
			instr_edit_input(&a,{mouse_pos={dx,0}})
			preview = instr_step_pick_rect(&a,v,r)
			testing.expect(t,s.edit.preview_bounds.id==v.id && len(s.part_bounds)==3)
			testing.expect(t,instr_step_pick_rect(&a,s.views[1],r)==before && s.edit.preview_bounds.id==v.id)
			s.edit.preview_bounds = {}
			testing.expect(t,instr_step_pick_rect(&a,v,r)==preview)
		}
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=accept ? .Accept_Edit : .Cancel_Edit}))
		testing.expect(t,len(s.part_bounds)==3)
		testing.expect(t,instr_step_pick_rect(&a,v,r)==(accept ? preview : before))
	}
	for cmd in ([]Command{Cmd_Undo{},Cmd_Redo{},Cmd_Instr{action=.Hide}}) {
		testing.expect(t,app_execute_command(&a,cmd))
		testing.expect(t,len(s.part_bounds)==2 && 2 in s.part_bounds && 3 in s.part_bounds)
		for view in s.views {
			cached := instr_step_pick_rect(&a,view,r)
			delete_key(&s.part_bounds,view.id)
			testing.expect(t,cached==instr_step_pick_rect(&a,view,r))
		}
	}
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,len(s.part_bounds)==3 && s.views[0].id==4)
	for view in s.views[1:] { _ = instr_step_pick_rect(&a,view,r) }
	testing.expect(t,len(s.part_bounds)==3)
}

when #config(BOUNDS_PROFILE,false) {
	@(test)
	profile_step_bounds :: proc(t: ^testing.T) {
		a: App_State
		if !testing.expect(t,app_init(&a,true,1)) { return }
		defer app_destroy(&a)
		defer free_all(context.temp_allocator)
		_ = app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})
		_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
		s := &a.instr
		for _ in 0..<100 { _ = instr_apply(&a,{action=.New_Step}) }
		_ = app_execute_command(&a,Cmd_Select_Part{body_id=0})
		for label,i in ([5]string{"cold","pan","note","part move","frame style"}) {
			if i==2 { _ = app_execute_command(&a,Cmd_Instr{action=.Note,text="A",delta={10,10,0}}) }
			if i==3 { _ = app_execute_command(&a,Cmd_Instr{action=.Transform,mode=.Move,axis=1,delta={20,0,0}}) }
			if i==4 {
				req := Property_Request{key=.Border_Width,text="0.8",targets=[]u64{u64(s.views[s.active].id)}}
				start := timer_start()
				testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Property,property=&req}))
				fmt.printf("single step border commit %.4f ms\n",timer_elapsed_ms(start))
			}
			start := timer_start()
			bounds_rebuilds = 0
			for view in s.views { _ = instr_step_pick_rect(&a,view,{f32(i),0,320+f32(i),320}) }
			fmt.printf("%s: %d steps, %d projections, %.4f ms\n",label,len(s.views),bounds_rebuilds,timer_elapsed_ms(start))
		}
	}
}
