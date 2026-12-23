package main

import "core:fmt"
import "core:slice"
import "core:testing"

when #config(HISTORY_PROFILE,false) {
	@(test)
	history_scale :: proc(t: ^testing.T) { measure_history_scale(t) }
}

measure_history_scale :: proc(t: ^testing.T) {
	for n in ([2]int{2000,5000}) {
		a: App_State
		if !app_init(&a,true,1) { return }
		defer app_destroy(&a)
		defer free_all(context.temp_allocator)
		run :: proc(a: ^App_State,c: Command) { assert(app_execute_command(a,c)) }
		run(&a,Cmd_Ingest_Buffer{instance_move_sample(n,0),"linked"})
		run(&a,Cmd_Select_Part{0,false})
		run(&a,Cmd_Send_Flat{})
		run(&a,Cmd_Select_Flat{3,false})
		at := a.vector_space.items[vector_space_find_by_id(&a.vector_space,3)].pos_mm
		run(&a,Cmd_Translate_Selected_Flats{delta_mm=Vec2_f64{12,12}-at})
		assert(instr_on_sheet(&a.vector_space,&a.vector_space.items[vector_space_find_by_id(&a.vector_space,3)]))
		run(&a,Cmd_Switch_Studio{.Instructions})
		s := &a.instr
		instr_prepare(&a,app_get_snapshot(&a))
		for key in s.keys { instr_append_override(s,{key=key,move={1,0,0}}) }
		app_push_undo_snapshot(&a)
		start := len(a.vector_space.str_pool.bytes)
		s.board.zoom = 5
		s.board.rect = {0,0,960,540}
		times: [4][1000]f64
		fast := 0
		for i in 0..<1000 {
			free_all(context.temp_allocator)
			k3_frame_begin(&a.k3,a.allocator)
			ui_begin_frame(&a.ui,{viewport_w=960,viewport_h=540})
			t0 := timer_start()
			run(&a,Cmd_Instr{action=.New_Step})
			times[0][i] = timer_elapsed_ms(t0)
			if a.undo_stack[a.undo_cursor].workspace_unchanged { fast += 1 }
			t0 = timer_start()
			instr_canvas(&a,0,s.board.rect)
			_ = app_build_render_params(&a,nil,&a.ui.draw_list)
			times[1][i] = timer_elapsed_ms(t0)
			t0 = timer_start()
			run(&a,Cmd_Undo{})
			times[2][i] = timer_elapsed_ms(t0)
			t0 = timer_start()
			run(&a,Cmd_Redo{})
			times[3][i] = timer_elapsed_ms(t0)
			if i == 0 { run(&a,Cmd_Instr{action=.Rope}) }
		}
		fmt.printf("%d bodies, %d sheets, %d rows, %d shared workspace, %d overrides, %d knots, pool +%d bytes, capacity %d\n",n,len(a.vector_space.sheet_slots),len(a.vector_space.items),fast,len(s.overrides),len(s.knots),len(a.vector_space.str_pool.bytes)-start,cap(a.vector_space.str_pool.bytes))
		fmt.printf("last capture shifts %d view bytes, scans %d details and %d source overrides, %d view + object bytes retained live\n",
			(len(s.views)-1)*size_of(Instr_View),len(s.details)-1,s.override_counts[s.views[1].id],cap(s.views)*size_of(Instr_View)+cap(s.objects)*size_of(Instr_Object))
		for i in 0..<3 {
			if i == 2 {
				run(&a,Cmd_Instr{action=.Activate_Step,id=s.views[0].id})
				run(&a,Cmd_Select_Part{0,false})
				t0 := timer_start()
				run(&a,Cmd_Instr{action=.Color,text="112233"})
				fmt.printf("one edit %.4f ms, %d physical overrides\n",timer_elapsed_ms(t0),len(s.overrides))
			}
			before := len(a.vector_space.str_pool.bytes)
			t0 := timer_start()
			run(&a,Cmd_Save_Project{path=".build/history-scale.plyp"})
			ms := timer_elapsed_ms(t0)
			file := project_map(".build/history-scale.plyp")
			fmt.printf("save %d bytes %d pool +%d blocks %d rows %d elapsed %.3f ms\n",i,len(file.data),len(a.vector_space.str_pool.bytes)-before,len(a.versions.blocks),len(a.versions.rows),ms)
			project_unmap(file)
		}
		run(&a,Cmd_Load_Project{path=".build/history-scale.plyp"})
		instr_prepare(&a,app_get_snapshot(&a))
		edited,_ := instr_override(s,s.views[0].id,s.keys[0])
		older,_ := instr_override(s,s.views[1].id,s.keys[0])
		assert(edited.color == 0x1112233 && older.color == 0)
		labels := [4]string{"capture","scene","undo","redo"}
		for &row,j in times {
			for band in ([2]int{0,900}) {
				x := row[band:band+100]
				slice.sort(x)
				fmt.printf("%s %d median %.4f p95 %.4f max %.4f ms\n",labels[j],band,x[49],x[94],x[99])
			}
		}
	}
}
