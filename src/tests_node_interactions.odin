package main

import "core:fmt"
import "core:slice"
import "core:testing"

@(test)
test_node_interactions :: proc(t: ^testing.T) {
	count :: #config(NODE_ITEMS,0)
	when count > 0 {
		node_interaction_scene(t,count,false,true)
		node_interaction_scene(t,count,true,true)
	} else {
		for n in 127 ..= 129 { node_interaction_scene(t,n,n != 128,false) }
	}
}

node_interaction_scene :: proc(t: ^testing.T,count: int,mixed,timed: bool) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	reserve(&vs.items,count)
	base := len(vs.items)
	for i in 0 ..< count-base {
		p := Vec2_f64{20+f64(i%1000)*20,20+f64(i/1000)*20}
		c := Draw_Curve{a=p,b=p+{20,0},layer=.Score}
		if mixed && i%4 == 1 { c.kind,c.u,c.v = .Cubic,p+{5,8},p+{15,8} }
		vs.next_item_id += 1
		append(&vs.items,draw_item(c,vs.next_item_id))
	}
	vs.zoom,vs.pan_mm = 4,{}
	app_clear_undo_history(&app)
	app_push_undo_snapshot(&app,true)
	vr := Rect{0,0,800,600}
	ui_begin_frame(&app.ui,{viewport_w=800,viewport_h=600})
	app.ui.vector_rect = vr
	if !testing.expect(t,render_init_headless(&app.renderer,800,600,&app.ui.font)) { return }
	app.headless = false
	defer { worker_pool_wait_idle(&app.pool); app.headless = true }
	draw_canvas(&app,vr)
	worker_pool_wait_idle(&app.pool)
	labels :: [?]string{"enter","pick","add","subtract","replace","clear","reselect","begin","preview","cancel","commit","exit","undo","redo"}
	samples: [len(labels)][5]f64
	for round in 0 ..< (timed ? 5 : 1) {
		joint := draw_from_item(&vs.items[base]).b
		delta := Vec2_f64{0,round%2 == 0 ? 2 : -2}
		for label,k in labels {
			d := &app.ui.draw_list
			d.count,d.strokes,d.projected = 0,nil,nil
			start := timer_start()
			cmd: Command
			switch label {
			case "enter": cmd = Cmd_Draw{action=.Tool,tool=.Nodes}
			case "pick","reselect": cmd = Cmd_Draw{action=.Point,p=joint}
			case "add": cmd = Cmd_Draw{action=.Point,p={20,20},additive=true}
			case "subtract": cmd = Cmd_Draw{action=.Point,p={20,20},subtract=true}
			case "replace": cmd = Cmd_Draw{action=.Point,p={20,20}}
			case "clear": cmd = Cmd_Draw{action=.Point,p={10,60}}
			case "begin": app_begin_vector_transform(&app,{200,200})
			case "preview": app_update_vector_transform(&app,{216,216},false,false,free=true)
			case "cancel": app_cancel_vector_transform(&app)
			case "commit": cmd = Cmd_Draw{action=.Transform,scale=1,drag=delta}
			case "undo": cmd = Cmd_Undo{}
			case "redo": cmd = Cmd_Redo{}
			case "exit": cmd = Cmd_Draw{action=.Tool,tool=.Off}
			}
			if cmd != nil && !testing.expect(t,app_execute_command(&app,cmd),label) { return }
			draw_canvas(&app,vr)
			samples[k][round] = timer_elapsed_ms(start)
			worker_pool_wait_idle(&app.pool)
			a,b := draw_from_item(&vs.items[base]),draw_from_item(&vs.items[base+1])
			want := joint
			if label == "commit" || label == "redo" || label == "exit" { want += delta }
			testing.expect_value(t,a.b,want)
			testing.expect_value(t,b.a,want)
			testing.expect_value(t,a.a,Vec2_f64{20,20})
			testing.expect_value(t,b.b,Vec2_f64{60,20})
			switch label {
			case "pick","subtract","reselect","cancel": testing.expect(t,a.nodes == 2 && b.nodes == 1,label)
			case "add": testing.expect(t,a.nodes == 3 && b.nodes == 1)
			case "replace": testing.expect(t,a.nodes == 1 && b.nodes == 0)
			case "clear": testing.expect(t,a.nodes == 0 && b.nodes == 0)
			case "preview": testing.expect(t,app.vec_transform_active && app.draw.preview.drag != {})
			case "exit": testing.expect(t,app.draw.tool == .Off)
			}
			free_all(context.temp_allocator)
		}
	}
	// The headless duplicate-ID check compares all pairs. Keep it in the boundary tests.
	if !timed {
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Select,index=0}))
		testing.expect(t,vs.items[base].selected)
		draw_canvas(&app,vr)
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
		testing.expect(t,vs.items[base].curve.targets == EDIT_STROKE)
		draw_canvas(&app,vr)
		testing.expect(t,vs.items[base+1].curve.nodes & 1 != 0)
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Off}))
		testing.expect(t,vs.items[base].selected && vs.items[base].curve.targets == 0)
		testing.expect(t,verify_invariants(&app))
	}
	if timed {
		for label,i in labels {
			times := samples[i]
			slice.sort(times[:])
			misses := 0
			for ms in times { if ms > 1000.0/240 { misses += 1 } }
			fmt.printf("Interaction nodes %s_%s n=%d median %.3f max %.3f ms misses %d\n",
			           mixed ? "mixed" : "line",label,len(times),times[2],times[4],misses)
		}
	}
}

@(test)
test_node_resident_preview :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	base := len(vs.items)
	for i in 0 ..< UI_INITIAL_QUADS {
		p := Vec2_f64{10+f64(i%256)*3,10+f64(i/256)*4}
		vs.next_item_id += 1
		append(&vs.items,draw_item({a=p,b=p+{2,0},layer=.Score},vs.next_item_id))
	}
	vector_index_items(vs)
	vs.zoom,vs.pan_mm = 1,{}
	app_clear_undo_history(&app)
	app_push_undo_snapshot(&app,true)
	vr := Rect{0,0,840,600}
	ui_begin_frame(&app.ui,{viewport_w=840,viewport_h=600})
	app.ui.vector_rect = vr
	if !testing.expect(t,render_init_headless(&app.renderer,840,600,&app.ui.font)) { return }
	app.headless = false
	defer { worker_pool_wait_idle(&app.pool); app.headless = true }
	cache,dl := &app.vector_cache.artwork,&app.ui.draw_list
	draw_canvas(&app,vr)
	if !testing.expect(t,cache.all_strokes && len(cache.strokes) == UI_INITIAL_QUADS) { return }
	generation := cache.stroke_generation
	original := cache.strokes[0]
	for commit in ([2]bool{false,true}) {
		if !commit {
			testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
			draw_canvas(&app,vr)
			testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,10},mode=1}))
			draw_canvas(&app,vr)
		}
		app_begin_vector_transform(&app,{100,100})
		for x in ([3]f32{108,94,104}) {
			app_update_vector_transform(&app,{x,103},false,false,free=true)
			dl.count = 0
			draw_canvas(&app,vr)
			testing.expect(t,cache.node_resident == [2]int{base,base+1})
			expected := path_preview(draw_from_item(&vs.items[base]),app.draw.preview)
			p := vector_mm_to_screen(vs,vr,expected.a)
			testing.expect(t,cache.strokes[0].uv_rect.xy == p && cache.strokes[0].border_color == 1)
			testing.expect_value(t,cache.stroke_generation,generation)
			render_draw_frame(&app.renderer,&Render_Scene_Params{ui_draw_list=dl})
		}
		moved := cache.strokes[0]
		if commit { app_confirm_vector_transform(&app) } else { app_cancel_vector_transform(&app) }
		dl.count = 0
		draw_canvas(&app,vr)
		testing.expect_value(t,cache.strokes[0].uv_rect,commit ? moved.uv_rect : original.uv_rect)
		testing.expect_value(t,cache.stroke_generation,generation)
	}
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Off}))
	draw_canvas(&app,vr)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	draw_canvas(&app,vr)
	testing.expect_value(t,cache.strokes[0],original)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	draw_canvas(&app,vr)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={13,10}}))
	draw_canvas(&app,vr)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={0,1}}))
	testing.expect(t,!app_execute_command(&app,Cmd_Redo{}))
	restored := app_undo_items(&app,app.undo_cursor)
	for i in base ..< base+2 { testing.expect_value(t,restored[i],pack_undo_item(vs,i)) }
	// A zoomed-in edit can move a stroke outside its original GPU block.
	// The next complete stream must still include it when trimming a pan.
	vs.zoom = 20
	draw_canvas(&app,vr)
	if !testing.expect(t,!cache.all_strokes && len(cache.stroke_blocks) > 0) { return }
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,10}}))
	draw_canvas(&app,vr)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={-10,-10}}))
	draw_canvas(&app,vr)
	testing.expect_value(t,draw_from_item(&vs.items[base]).a,Vec2_f64{})
	vs.zoom = 1
	draw_canvas(&app,vr)
	testing.expect(t,cache.all_strokes && cache.stroke_blocks[0].min.x <= 0 && cache.stroke_blocks[0].min.y <= 0)
}
