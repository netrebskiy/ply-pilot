package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"

@(test)
test_arrange_motion_history :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track,context.allocator)
	defer {
		testing.expect_value(t,len(track.allocation_map),0)
		testing.expect_value(t,len(track.bad_free_array),0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,4,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for cmd in ([]Command{Cmd_Load_Sample{name="cabinet_v1"},Cmd_Select_Part{body_id=0},Cmd_Send_Flat{}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	idx := vector_space_find_by_body(vs,0)
	if !testing.expect(t,idx >= 0) { return }
	id,pos := vs.items[idx].id,vs.items[idx].pos_mm
	target := len(vs.items)
	app.studio,app.headless = .Arrange,false
	vr := Rect{0,0,1100,750}
	vs.pan_mm,vs.zoom = -pos,2
	ui_begin_frame(&app.ui,UI_Input{viewport_w=vr.x1,viewport_h=vr.y1})
	creation := [?]Command{
		Cmd_Select_Flat{flat_id=id},Cmd_Duplicate_Selected_Flats{},
		Cmd_Translate_Selected_Flats{delta_mm={0,110}},Cmd_Clear_Selection{},
		Cmd_Draw{action=.Tool,tool=.Line},Cmd_Draw{action=.Mode,mode=3},
		Cmd_Draw{action=.Point,p=pos+{290,45},free=true},
		Cmd_Draw{action=.Point,p=pos+{450,45},free=true},
		Cmd_Clear_Selection{},Cmd_Draw{action=.Layer,layer=.Engrave},
		Cmd_Draw{action=.Tool,tool=.Circle},
		Cmd_Draw{action=.Point,p=pos+{320,20},free=true},
		Cmd_Draw{action=.Point,p=pos+{323,20},free=true},
		Cmd_Draw{action=.Tool,tool=.Nodes},Cmd_Clear_Selection{},
	}
	times: [len(creation)-4]f64
	for cmd,i in creation {
		start := timer_start()
		ok := app_execute_command(&app,cmd)
		app.ui.draw_list.count = 0
		draw_canvas(&app,vr)
		if i >= 4 { times[i-4] = timer_elapsed_ms(start) }
		if !testing.expect(t,ok) { return }
		free_all(context.temp_allocator)
	}
	slice.sort(times[:])
	fmt.printf("Interaction motion creation n=%d median %.3f max %.3f ms\n",len(times),times[len(times)/2],times[len(times)-1])
	if !testing.expect_value(t,len(vs.items),target+1) { return }
	if !testing.expect_value(t,len(vs.curves),2) { return }
	line,ring := art_to_draw(&vs.curves[0]),art_to_draw(&vs.curves[1])
	testing.expect_value(t,line.layer,.Score)
	testing.expect_value(t,ring.layer,.Engrave)
	commands := [?]Command{
		Cmd_Set_Flat_Transform{id,pos+{300,0},0},
		Cmd_Set_Flat_Transform{id,pos-{80,0},0},
		Cmd_Set_Flat_Transform{id,pos+{300,0},0},
		Cmd_Undo{},Cmd_Redo{},
	}
	samples: [len(commands)]f64
	for cmd,i in commands {
		start := timer_start()
		ok := app_execute_command(&app,cmd)
		app.ui.draw_list.count = 0
		draw_canvas(&app,vr)
		samples[i] = timer_elapsed_ms(start)
		testing.expect(t,ok)
		on := i%2 == 0
		delta := Vec2_f64{on ? 300 : -80,0}
		testing.expect_value(t,vs.items[idx].pos_mm,pos+delta)
		testing.expect_value(t,vs.items[target].pos_mm,pos+{0,110})
		// History restores selection independently of the fixed geometry.
		c0, c1 := art_to_draw(&vs.curves[0]), art_to_draw(&vs.curves[1])
		line.selected, ring.selected = c0.selected, c1.selected
		testing.expect_value(t, c0, line)
		testing.expect_value(t, c1, ring)
		score,engraving := 0,0
		for piece in path_project(vs) {
			if piece.target != target { continue }
			testing.expect_value(t,piece.origin,idx)
			if piece.source == 0 {
				score += 1
				// The 140 mm panel has a centred 28 mm hole at y=45.
				x := f64(score-1)*84
				testing.expect(t,draw_len(piece.curve.a-(pos+{x,155})) < 1e-9)
				testing.expect(t,draw_len(piece.curve.b-(pos+{x+56,155})) < 1e-9)
			} else if piece.source == 1 {
				engraving += 1
				testing.expect(t,draw_len(piece.curve.a-(ring.a-delta+{0,110})) < 1e-9)
				testing.expect(t,draw_len(piece.curve.u-(ring.u-delta+{0,110})) < 1e-9)
			}
		}
		testing.expect_value(t,score,on ? 2 : 0)
		testing.expect_value(t,engraving,on ? 1 : 0)
		free_all(context.temp_allocator)
	}
	slice.sort(samples[:])
	fmt.printf("Interaction motion part n=%d median %.3f max %.3f ms\n",len(samples),samples[2],samples[4])
}
