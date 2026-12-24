package main

import "core:testing"
import "core:fmt"
import "core:os"

@(test)
development_session :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/dev-session") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	roundtrip :: proc(s: ^Scenario,t: ^testing.T,file: string) {
		a := &s.app
		path := app_resolve_out_path(a,file)
		h := dev_capture_session(a,{})
		cursor := a.undo_cursor
		if !testing.expect(t,dev_write_session(a,h,path),file) { return }
		testing.expect(t,dev_capture_session(a,{})==h && a.undo_cursor==cursor)
		state,ids,ok := dev_read_session(path,context.allocator)
		defer delete(ids)
		if !testing.expect(t,ok && state==h) { return }
		step(s,Cmd_New_Project{})
		step(s,Cmd_Load_Project{path=file})
		testing.expect(t,dev_restore_session(a,state,ids),file)
		testing.expect(t,dev_capture_session(a,{})==h)
	}
	roundtrip(&s,t,"empty.plyp")
	path := app_resolve_out_path(a,"empty.plyp")
	testing.expect(t,os.write_entire_file(fmt.tprintf("%s.session",path),[]u8{1,2})==nil)
	_,_,valid := dev_read_session(path,context.temp_allocator)
	testing.expect(t,!valid)
	test_cabinet_step(&s)
	cli(&s,"instr Artwork Text 60 40 90 60")
	cli(&s,"instr Select 1 add")
	a.instr.board.pan,a.instr.board.zoom = {-13,25},3
	a.hide_canvas_helpers = true
	a.instr.preview_view,a.instr.preview_camera = 1,a.instr.views[0].camera
	a.instr.preview_camera.distance += 17
	camera_free_orbit(&a.camera,0,0,0.35)
	if !testing.expect(t,app_project_is_dirty(a)) { return }
	roundtrip(&s,t,"untitled.plyp")
	testing.expect(t,a.studio==.Instructions && a.instr.selected[1] && a.project_path_len==0)
	step(&s,Cmd_Save_Project{path="original.plyp"})
	roundtrip(&s,t,"clean.plyp")
	cli(&s,"instr Move 10 5")
	v := a.instr.views[0]
	roundtrip(&s,t,"dirty.plyp")
	testing.expect(t,app_project_is_dirty(a) && a.instr.views[0]==v)
	step(&s,Cmd_Load_Project{path="original.plyp"})
	testing.expect(t,a.instr.views[0]!=v && !app_project_is_dirty(a))
}
