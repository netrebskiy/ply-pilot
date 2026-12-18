package main

import "core:fmt"
import "core:slice"
import "core:testing"

// Only the calling UI thread contributes. Worker projections are expected.
@(thread_local)
local_work: struct { visited,candidates,scans,copies,projections: int }

// Keep the same three source IDs, geometry and camera. Only the gaps
// between them grow. Linked material and an engraving stay off the edit.
arrange_local_fixture :: proc(t: ^testing.T,count,kind: int,timed: bool,segments := 0) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,4,nil,nil,"build",context.allocator)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	pos := Vec2_f64{}
	if kind == 2 {
		for cmd in ([]Command{Cmd_Load_Sample{name="cabinet_v1"},Cmd_Select_Part{body_id=0},Cmd_Send_Flat{}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
		}
		part := &vs.items[vector_space_find_by_body(vs,0)]
		pos = part.pos_mm
		for cmd in ([]Command{Cmd_Select_Flat{flat_id=part.id},Cmd_Duplicate_Selected_Flats{},
		                     Cmd_Translate_Selected_Flats{delta_mm={0,110}},Cmd_Clear_Selection{}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
		}
	}
	if segments > 0 { resize(&vs.proj_pool.segs,segments) }
	total_items := !timed && count >= 511 ? count+len(vs.items) : count
	reserve(&vs.items,total_items)
	first,middle,last := len(vs.items),total_items/2,total_items-1
	base := vs.next_item_id
	vs.next_item_id += 3
	joint := pos+Vec2_f64{-80,20}
	isolated := joint+Vec2_f64{0,40}
	for i in first ..= last {
		p := pos+Vec2_f64{1000+f64(i%1000)*20,1000+f64(i/1000)*20}
		curve := Draw_Curve{a=p,b=p+{10,0},layer=.Score}
		id := base
		switch i {
		case first: curve.a,curve.b,id = joint-{20,0},joint,base+1
		case middle: curve.a,curve.b,id = isolated,isolated+{20,0},base+2
		case last: curve.a,curve.b,id = joint,joint+{20,0},base+3
		case:
			vs.next_item_id += 1
			id = vs.next_item_id
			if kind != 0 && i == first+1 {
				curve.kind,curve.u,curve.v = .Cubic,joint+{15,65},p+{10,20}
			}
			if kind == 2 && i == first+2 {
				center := pos+Vec2_f64{58,45}
				a := center+Vec2_f64{12,0}
				curve = {kind=.Circle,a=a,b=a,u=center,v={6.283185307179586,0},layer=.Engrave}
			}
		}
		append(&vs.items,draw_item(curve,id))
	}
	vector_index_items(vs)
	vs.zoom,vs.pan_mm = 4,-pos+{120,0}
	vs.revision += 1
	app_clear_undo_history(&app)
	app_push_undo_snapshot(&app,true)
	vr := Rect{0,0,800,600}
	ui_begin_frame(&app.ui,{viewport_w=800,viewport_h=600})
	app.ui.vector_rect = vr
	if !testing.expect(t,render_init_headless(&app.renderer,800,600,&app.ui.font)) { return }
	app.headless = false
	defer { worker_pool_wait_idle(&app.pool); app.headless = true }
	c,dl := &app.vector_cache.artwork,&app.ui.draw_list
	for _ in 0 ..< 3 {
		dl.count,dl.strokes,dl.projected = 0,nil,nil
		draw_canvas(&app,vr)
		worker_pool_wait_idle(&app.pool)
	}
	if !testing.expect(t,draw_local_nodes(&app) && !c.awaiting_projection && len(vs.items) == total_items) { return }
	// The document is already on screen before the first Tab. Account for
	// its initial upload separately from updates to the existing buffers.
	initial := timer_start()
	render_draw_frame(&app.renderer,&Render_Scene_Params{ui_draw_list=dl})
	initial_ms := timer_elapsed_ms(initial)
	initial_bytes := app.renderer.profile.stroke_bytes+app.renderer.profile.projected_bytes
	window := BBox2_f64{vector_screen_to_mm(vs,vr,{}),vector_screen_to_mm(vs,vr,{800,600})}
	visible := make([dynamic]int,context.temp_allocator)
	draw_extent_query(c.extents[:],window,nil,&visible)
	testing.expect_value(t,len(visible),kind == 2 ? 4 : 3)
	labels :: [?]string{"enter","pick","add","begin","snap","move","reverse","cancel","restart","pose","release","undo","redo","exit"}
	N :: 30
	samples: [len(labels)][N+1]f64
	peak: [len(labels)][3]f64
	queries: [len(labels)][2]int
	upload,over_four := 0,0
	for round in 0 ..< (timed ? N+1 : 2) {
		at := draw_from_item(&vs.items[first]).b
		start := vector_mm_to_screen(vs,vr,at)
		dy := round%2 == 0 ? f32(12) : f32(-12)
		want := at+Vec2_f64{0,f64(dy)/4}
		for label,k in labels {
			dl.count,dl.strokes,dl.projected = 0,nil,nil
			local_work = {}
			begin := timer_start()
			ok := true
			switch label {
			case "enter": ok = app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes})
			case "pick": ok = app_execute_command(&app,Cmd_Draw{action=.Point,p=at,mode=1})
			case "add": ok = app_execute_command(&app,Cmd_Draw{action=.Point,p=draw_from_item(&vs.items[middle]).a,additive=true})
			case "begin","restart": app_begin_vector_transform(&app,start); app.draw.dragging = true
			case "snap","pose": app_update_vector_transform(&app,start+{0,dy},false,false)
			case "move": app_update_vector_transform(&app,start+{0,dy*2},false,false)
			case "reverse": app_update_vector_transform(&app,start-{0,dy},false,false)
			case "cancel": app_cancel_vector_transform(&app)
			case "release": app_confirm_vector_transform(&app); app.draw.dragging = false
			case "undo": ok = app_execute_command(&app,Cmd_Undo{})
			case "redo": ok = app_execute_command(&app,Cmd_Redo{})
			case "exit": ok = app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Off})
			}
			command := timer_elapsed_ms(begin)
			draw_canvas(&app,vr)
			canvas := timer_elapsed_ms(begin)
			render_draw_frame(&app.renderer,&Render_Scene_Params{ui_draw_list=dl})
			total := timer_elapsed_ms(begin)
			samples[k][round] = total
			if total > 4 { over_four += 1 }
			r := &app.renderer.profile
			upload = max(upload,int(r.stroke_bytes+r.projected_bytes))
			for ms,j in ([3]f64{command,canvas-command,total-canvas}) { peak[k][j] = max(peak[k][j],ms) }
			queries[k] = {max(queries[k].x,local_work.visited),max(queries[k].y,local_work.candidates)}
			if !testing.expect(t,ok && local_work.scans+local_work.copies+local_work.projections == 0 &&
			                   !app.rebuild_requested && draw_retained_valid(c,vs),fmt.tprintf("%s %v",label,local_work)) { return }
			if label == "begin" || label == "restart" {
				testing.expect(t,app.vec_transform_active && app.profiler.gesture.x == 3 && len(c.node_slots) == 3)
			}
			if label == "pose" || label == "reverse" {
				testing.expect(t,c.node_preview && app.draw.preview.drag.y == (label == "pose" ? 1 : -1)*f64(dy)/4)
			}
			if label == "release" { testing.expect_value(t,len(app.undo_stack[app.undo_cursor].items),3) }
			end := label == "release" || label == "redo" || label == "exit" ? want : at
			testing.expect_value(t,draw_from_item(&vs.items[first]).b,end)
			testing.expect_value(t,draw_from_item(&vs.items[last]).a,end)
			testing.expect_value(t,draw_from_item(&vs.items[middle]).a,end+{0,40})
			// Inspect the submitted line after timing, including the first
			// frame after release, cancellation and each history change.
			display := app.vec_transform_active ? at+app.draw.preview.drag : end
			arrange_check_source(t,&app,vector_mm_to_screen(vs,vr,display),vector_mm_to_screen(vs,vr,joint+{20,0}))
			if testing.failed(t) { return }
			free_all(context.temp_allocator)
		}
	}
	if timed {
		fmt.printf("Local work scene=%d software=%v initial_ms=%.3f initial_bytes=%d upload=%d over4=%d\n",
		           kind,app.renderer.software,initial_ms,initial_bytes,upload,over_four)
		testing.expect(t,upload < count*size_of(UI_Quad))
		for label,k in labels {
			warm := samples[k][1:]
			slice.sort(warm)
			misses := 0
			for ms in warm { if ms > 1000.0/144 { misses += 1 } }
			names := [3]string{"line","mixed","linked"}
			fmt.printf("Local %s %s items=%d visible=%d n=%d cold %.3f median %.3f p95 %.3f max %.3f misses %d command %.3f canvas %.3f submit %.3f visited %d candidates %d\n",
			           names[kind],label,count,len(visible),len(warm),samples[k][0],warm[N/2],warm[N-2],warm[N-1],misses,
			           peak[k][0],peak[k][1],peak[k][2],queries[k].x,queries[k].y)
		}
	}
	if count == 1000 {
		// Branch with a different selection, evict the starting checkpoint
		// and compare each remaining sparse record with a full restore.
		for cmd in ([]Command{Cmd_Undo{},Cmd_Draw{action=.Tool,tool=.Nodes},Cmd_Draw{action=.Mode,mode=5},
		                     Cmd_Draw{action=.Point,p=joint-{20,0}},Cmd_Draw{action=.Tool,tool=.Off},
		                     Cmd_Draw{action=.Tool,tool=.Nodes}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
			draw_canvas(&app,vr)
		}
		if !testing.expect(t,len(c.node_slots) == 2 && c.node_slots[0] == first && c.node_slots[1] == last) { return }
		for _ in 0 ..< MAX_UNDO_ENTRIES+2 {
			if !testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={0,0.125}})) { return }
			if !testing.expect(t,len(app.undo_stack) == app.undo_cursor+1) { return }
			draw_canvas(&app,vr)
			free_all(context.temp_allocator)
		}
		testing.expect_value(t,len(app.undo_stack),MAX_UNDO_ENTRIES)
		for index in 0 ..< len(app.undo_stack) {
			full := app_undo_items(&app,index)
			for slot in ([3]int{first,middle,last}) {
				record,ok := app_undo_item(&app,index,slot)
				testing.expect(t,ok && record == full[slot])
			}
			testing.expect_value(t,full[first].size_mm.y,joint.y+3+f64(index+3)*0.125)
			free_all(context.temp_allocator)
		}
	}
	if !timed && kind != 0 {
		// Compare the hit order with exhaustive queries. The first cubic
		// control is far outside the curve bounds.
		all := draw_collect(vs)
		for point in ([2]Vec2_f64{draw_from_item(&vs.items[first]).b,draw_from_item(&vs.items[first+1]).u}) {
			for zoom in ([2]f32{1,4}) {
				r := 8.0/f64(zoom)
				near := draw_query_sources(c,{point-{r,r},point+{r,r}})
				curves := make([]Draw_Curve,len(near),context.temp_allocator)
				for slot,k in near { curves[k] = draw_from_item(&vs.items[slot]) }
				for filter in 1 ..= 5 {
					i,j := draw_edit_hit(curves,point,zoom,filter)
					a,b := draw_edit_hit(all[:],point,zoom,filter)
					testing.expect(t,j == b && (i < 0 ? a < 0 : near[i] == first+a))
				}
			}
		}
		handle := draw_from_item(&vs.items[first+1]).u
		for cmd in ([]Command{Cmd_Draw{action=.Tool,tool=.Nodes},Cmd_Draw{action=.Mode,mode=3},Cmd_Draw{action=.Point,p=handle}}) {
			testing.expect(t,app_execute_command(&app,cmd))
			draw_canvas(&app,vr)
		}
		testing.expect(t,len(c.node_slots) == 1 && c.node_slots[0] == first+1 && vs.items[first+1].curve.nodes == 4)
	}
}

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
