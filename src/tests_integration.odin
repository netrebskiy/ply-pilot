package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:sys/windows"
import "core:c"
import "core:mem"
import stbi "vendor:stb/image"
import "base:intrinsics"
import "core:time"

// Serial tests only. Lane zero holds the immutable input, the other lanes
// wait at the same barrier. A failed expectation must never strand teardown.
arrange_gate: struct { closed,entered,timeout: bool }

arrange_wait_gate :: proc(_: rawptr) {
	if lane_idx() == 0 && intrinsics.atomic_load(&arrange_gate.closed) {
		start := timer_start()
		intrinsics.atomic_store(&arrange_gate.entered,true)
		for intrinsics.atomic_load(&arrange_gate.closed) {
			if timer_elapsed_ms(start) > 12000 { arrange_gate.timeout = true; break }
			time.sleep(time.Millisecond)
		}
	}
	lane_sync()
}

// Follow the same fixed endpoint through both streams. A stationary
// ghost is intentional. A second full-strength original is a failure.
arrange_check_source :: proc(t: ^testing.T,app: ^App_State,a,b: Vec2) {
	dl := &app.ui.draw_list
	found := 0
	for retained in ([2]bool{false,true}) {
		for q in (retained ? dl.strokes : dl.quads[:dl.count]) {
			if q.flags_border != 16 || q.color == pack_rgba8(142,155,175,100) { continue }
			start,end := q.uv_rect.xy,q.uv_rect.zw
			if retained {
				start = start*dl.stroke_scale+dl.stroke_pan
				end = end*dl.stroke_scale+dl.stroke_pan
			}
			if abs(end.x-b.x) > 0.01 || abs(end.y-b.y) > 0.01 { continue }
			testing.expect(t,abs(start.x-a.x) < 0.01 && abs(start.y-a.y) < 0.01)
			found += 1
		}
	}
	testing.expect_value(t,found,1)
}

@(test)
test_arrange_local_queries :: proc(t: ^testing.T) {
	count :: #config(LOCAL_ITEMS,0)
	when count > 0 {
		for kind in 0 ..< 3 {
			arrange_local_fixture(t,count,kind,true)
			if testing.failed(t) { return }
		}
	} else {
		for count_ in ([?]int{127,128,129,511,512,513,1000,32767,32768,32769}) {
			arrange_local_fixture(t,count_,count_ == 1000 ? 1 : 0,false)
			if testing.failed(t) { return }
		}
		for segments in 4095 ..= 4097 {
			arrange_local_fixture(t,129,2,false,segments)
			if testing.failed(t) { return }
		}
	}
}

@(test)
test_profiler_history :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,4,nil,nil,"build",context.allocator)) { return }
	defer app_destroy(&app)
	p := &app.profiler
	for cmd in ([2]Cmd_Profiler{{action=.Invalidation},{action=.Freshness}}) {
		testing.expect(t,app_execute_command(&app,cmd))
	}
	testing.expect(t,p.invalidation && p.freshness)
	for i in 0 ..< len(p.history)+3 {
		profile_begin(p,timer_start())
		p.sample.patched = i
		profile_record(&app,{},false)
	}
	n := p.count
	testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Inspect,age=2}))
	profile_record(&app,{},false)
	testing.expect(t,p.frozen && p.count == n && p.history[(n-1-p.age)%len(p.history)].patched == n-3)
	testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Freeze}))
	profile_record(&app,{},false)
	testing.expect(t,!p.frozen && p.age == 0 && p.count == n+1)
}

@(test)
test_arrange_first_draw :: proc(t: ^testing.T) {
	for n in 127 ..= 129 {
		for linked in ([2]bool{false,true}) {
			arrange_first_draw_fixture(t,n,linked)
			if testing.failed(t) { return }
		}
	}
}

arrange_first_draw_fixture :: proc(t: ^testing.T,n: int,parts: bool) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,4,nil,nil,"build",context.allocator)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	pos := Vec2_f64{}
	origin,target := -1,-1
	if parts {
		for cmd in ([]Command{Cmd_Load_Sample{name="cabinet_v1"},Cmd_Select_Part{body_id=0},Cmd_Send_Flat{}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
		}
		idx := vector_space_find_by_body(vs,0)
		if !testing.expect(t,idx >= 0) { return }
		pos = vs.items[idx].pos_mm
		origin,target = idx,len(vs.items)
		for cmd in ([]Command{Cmd_Select_Flat{flat_id=vs.items[idx].id},Cmd_Duplicate_Selected_Flats{},
		                     Cmd_Translate_Selected_Flats{delta_mm={0,110}},Cmd_Clear_Selection{}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
		}
	}
	testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Arrange}))
	source := len(vs.items)
	count := n-len(vs.items)
	for i in 0 ..< count {
		p := pos+Vec2_f64{5+f64(i%16)*9,5+f64(i/16)*9}
		vs.next_item_id += 1
		curve := Draw_Curve{a=p,b=p+{3,2},layer=.Score}
		if parts && i == 1 {
			center := pos+Vec2_f64{58,45}
			a := center+Vec2_f64{12,0}
			curve = {kind=.Circle,a=a,b=a,u=center,v={2*math.PI,0},layer=.Engrave}
		}
		if parts && i == 2 { curve = {kind=.Cubic,a=p,b=p+{8,0},u=p+{0,8},v=p+{8,8},layer=.Score} }
		append(&vs.items,draw_item(curve,vs.next_item_id))
	}
	vector_index_items(vs)
	testing.expect_value(t,len(vs.items),n)
	vs.revision += 1
	// Exercise the staged path with a large segment pool and unchanged
	// part geometry. The added capacity is outside all projection ranges.
	if parts && n == 127 { resize(&vs.proj_pool.segs,4096) }
	app_clear_undo_history(&app)
	app_push_undo_snapshot(&app,true)
	vs.zoom,vs.pan_mm = 2,-pos+{45,45}
	if !testing.expect(t,render_init_headless(&app.renderer,1280,720,&app.ui.font)) { return }
	software := app.renderer.software
	app.headless = false
	defer {
		intrinsics.atomic_store(&arrange_gate.closed,false)
		worker_pool_wait_idle(&app.pool)
		testing.expect(t,!arrange_gate.timeout)
		arrange_gate = {}
		app.headless = true
	}
	c,dl := &app.vector_cache.artwork,&app.ui.draw_list
	// A dispatch may precede the worker's first time slice. Only the
	// harness waits for acknowledgement, after checking the submitted draw.
	held :: proc(t: ^testing.T) -> bool {
		start := timer_start()
		for !intrinsics.atomic_load(&arrange_gate.entered) {
			if timer_elapsed_ms(start) > 2000 { return testing.expect(t,false,"worker never entered the gate") }
			time.sleep(time.Millisecond)
		}
		return true
	}
	idle := UI_Input{viewport_w=1280,viewport_h=720,dt=0.016}
	for i in 0 ..< 32 {
		worker_pool_wait_idle(&app.pool)
		app_gui_frame(&app,idle)
		if i >= 2 && !app.rebuild_requested && !c.awaiting_projection && !c.projection_queued { break }
	}
	vr := app.ui.vector_rect
	p := vector_mm_to_screen(vs,vr,pos+{5,5})
	if !testing.expect(t,app.ui.has_vector_rect && rect_contains(vr,p)) { return }
	marks :: proc(dl: ^UI_Draw_List,p: Vec2,selected: bool) -> int {
		n := 0
		for q in dl.quads[:dl.count] {
			if q.uv_rect.x != p.x || q.uv_rect.y != p.y { continue }
			if selected ? q.color == pack_rgba8(255,180,64,255) : q.border_color == pack_rgba8(148,196,244,255) { n += 1 }
		}
		return n
	}
	check_source :: arrange_check_source
	// Include the GUI submission on each actual event. Exclude setup,
	// worker waits, test assertions, deliberate delay and GPU readback.
	trace := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&trace)
	fmt.sbprintf(&trace,"event,vk,ctrl,shift,x,y,down,up,filter,transform,generation,queued,pool_busy,staged,undo,cpu_ms,submit_ms,projection_ms,stroke_bytes,projected_bytes\n")
	defer {
		path := fmt.tprintf("build/arrange-%d-%t",n,parts)
		testing.expect(t,os.write_entire_file(fmt.tprintf("%s.csv",path),transmute([]u8)strings.to_string(trace)) == nil)
		if testing.failed(t) && app.renderer.initialized {
			_ = render_save_png(&app.renderer,fmt.tprintf("%s-failure.png",path),"")
		}
	}
	Times :: struct { count,misses: int, peak: f64, name: string, log: ^strings.Builder }
	frame :: proc(app: ^App_State,input: UI_Input,times: ^Times) {
		app_gui_frame(app,input)
		times.count += 1
		times.peak = max(times.peak,app.last_frame_ms)
		if app.last_frame_ms > 1000.0/144 { times.misses += 1 }
		c,r := &app.vector_cache.artwork,&app.renderer.profile
		fmt.sbprintf(times.log,"%s%d,%d,%t,%t,%.2f,%.2f,%t,%t,%d,%t,%d,%t,%t,%t,%d,%.4f,%.4f,%.4f,%d,%d\n",
		             times.name,times.count,input.key_count > 0 ? input.keys[0].vk : 0,input.ctrl,input.shift,
		             input.mouse_pos.x,input.mouse_pos.y,input.mouse_left_dn,input.mouse_left_up,app.profiler.sample.filter,
		             app.vec_transform_active,app.ui.draw_list.projected_generation,c.projection_queued,
		             worker_pool_active_job(&app.pool) != .None,app.rebuild_requested,app.undo_cursor,
		             app.last_frame_ms,r.submit_ms,app.profiler.sample.projection,r.stroke_bytes,r.projected_bytes)
	}
	modes,moves := Times{name="mode",log=&trace},Times{name="gesture",log=&trace}
	end := vector_mm_to_screen(vs,vr,pos+{8,7})
	intrinsics.atomic_store(&arrange_gate.closed,true)
	if parts && n == 129 {
		testing.expect(t,worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=arrange_wait_gate}))
	}
	gen := c.generation
	key := idle
	// Keep hover highlighting away from the source under test.
	key.mouse_pos = p+{50,30}
	key.key_count = 1
	for vk,i in ([?]u32{VK_TAB,'2','3','4','5','1',VK_TAB,VK_TAB}) {
		key.keys[0].vk = vk
		frame(&app,key,&modes)
		check_source(t,&app,p,end)
		testing.expect_value(t,marks(dl,p,false),i == 0 || i == 1 || i == 5 || i == 7 ? 1 : 0)
		if parts {
			control := vector_mm_to_screen(vs,vr,draw_from_item(&vs.items[source+2]).u)
			testing.expect_value(t,marks(dl,control,false),i == 0 || i == 2 || i == 5 || i == 7 ? 1 : 0)
		}
		testing.expect(t,!app.rebuild_requested && !c.awaiting_projection && !c.projection_queued && c.generation == gen)
		testing.expect(t,app.renderer.profile.projected_bytes == 0 && app.renderer.profile.stroke_bytes == 0)
	}
	if !testing.expect(t,app.draw.tool == .Nodes && app.draw.mode == 1) { return }
	undo := app.undo_cursor
	for finish in ([?]string{"right","escape","focus","commit"}) {
		commit := finish == "commit"
		mouse := idle
		mouse.mouse_pos,mouse.mouse_left,mouse.mouse_left_dn = p,true,true
		frame(&app,mouse,&moves)
		check_source(t,&app,p,end)
		mouse.mouse_left_dn = false
		mouse.mouse_pos += {4,1}
		frame(&app,mouse,&moves)
		check_source(t,&app,p,end)
		testing.expect(t,!app.vec_transform_active)
		path_count := len(vs.pieces)
		for d in ([?]Vec2{{-60,-8},{24,6},{-60,-8},{16,4}}) {
			mouse.ctrl = commit || d.x > 0
			mouse.mouse_pos = p+d
			frame(&app,mouse,&moves)
			check_source(t,&app,p+d,end)
			testing.expect_value(t,len(vs.pieces),path_count)
			testing.expect(t,app.vec_transform_active && app.draw.dragging)
			testing.expect_value(t,marks(dl,p+d,true),1)
			testing.expect_value(t,marks(dl,p,true),0)
		}
		if finish == "escape" {
			// One pixel from a stationary endpoint. Reuse the same mouse
			// position so Ctrl is the only thing that can remove the snap.
			mouse.mouse_pos = p+{55,1}
			for bypass in ([2]bool{false,true}) {
				mouse.ctrl = bypass
				frame(&app,mouse,&moves)
				at := bypass ? mouse.mouse_pos : p+{54,0}
				testing.expect_value(t,app.draw.snapped,!bypass)
				marker := false
				for q in dl.quads[:dl.count] {
					if q.color == pack_rgba8(60,255,186,255) && q.rect.xy == p+{51,-3} { marker = true }
				}
				testing.expect_value(t,marker,!bypass)
				testing.expect_value(t,marks(dl,at,true),1)
				check_source(t,&app,at,end)
				testing.expect_value(t,len(vs.pieces),path_count)
			}
		}
		mouse.mouse_left,mouse.mouse_left_up = false,commit
		mouse.mouse_right_dn,mouse.focus_lost = finish == "right",finish == "focus"
		if finish == "escape" { mouse.keys[0],mouse.key_count = {vk=VK_ESCAPE},1 }
		mouse.mouse_pos = p+{28,8}
		frame(&app,mouse,&moves)
		check_source(t,&app,commit ? mouse.mouse_pos : p,end)
		testing.expect(t,!app.vec_transform_active)
		testing.expect_value(t,marks(dl,commit ? mouse.mouse_pos : p,true),1)
		testing.expect_value(t,app.undo_cursor,undo+int(commit))
		if finish == "right" && parts {
			// The old drag still owns the worker, including during Tab.
			if !held(t) { return }
			for vk,i in ([?]u32{VK_TAB,VK_TAB,'2','3','4','5','1'}) {
				key.keys[0].vk = vk
				frame(&app,key,&modes)
				check_source(t,&app,p,end)
				testing.expect_value(t,marks(dl,p,false)+marks(dl,p,true),i == 1 || i == 2 || i == 6 ? 1 : 0)
				control := vector_mm_to_screen(vs,vr,draw_from_item(&vs.items[source+2]).u)
				testing.expect_value(t,marks(dl,control,false),i == 1 || i == 3 || i == 6 ? 1 : 0)
				testing.expect_value(t,dl.projected_generation,gen)
				testing.expect(t,app.renderer.profile.projected_bytes == 0 && app.renderer.profile.stroke_bytes == 0)
			}
			if n == 128 {
				// Move the whole score and the part in Normal while the old
				// node job is held. Only the selected object should move.
				key.keys[0].vk = VK_TAB
				frame(&app,key,&modes)
				for part in ([2]bool{false,true}) {
					pick := idle
					pick.mouse_pos = part ? p+{240,150} : p
					pick.mouse_left_dn,pick.mouse_left_up = true,true
					frame(&app,pick,&moves)
					if !testing.expect(t,vs.items[part ? origin : source].selected) { return }
					move := key
					move.mouse_pos,move.keys[0].vk,move.g_held = pick.mouse_pos,'G',true
					frame(&app,move,&moves)
					move.key_count,move.mouse_pos = 0,pick.mouse_pos+{30,12}
					frame(&app,move,&moves)
					testing.expect(t,app.vec_transform_active && app.gpu_preview)
					if part {
						testing.expect(t,dl.part_poses > 0)
						check_source(t,&app,p,end)
					} else { check_source(t,&app,p+{30,12},end+{30,12}) }
					move.mouse_right_dn = true
					frame(&app,move,&moves)
					check_source(t,&app,p,end)
					testing.expect(t,!app.vec_transform_active && app.undo_cursor == undo)
				}
				frame(&app,key,&modes)
				// One input batch can contain both edges of a click. Select both
				// endpoints so a rotation has a visible, non-degenerate radius.
				click := idle
				click.mouse_pos,click.mouse_left_dn,click.mouse_left_up = p,true,true
				frame(&app,click,&moves)
				testing.expect(t,!app.vec_lmb_down && marks(dl,p,true) == 1)
				click.mouse_pos,click.shift = end,true
				frame(&app,click,&moves)
				testing.expect(t,marks(dl,p,true) == 1 && marks(dl,end,true) == 1)
				center := (p+end)*0.5
				for vk in ([2]u32{'G','R'}) {
					for hold in ([2]bool{false,true}) {
						start := key
						start.keys[0].vk,start.mouse_pos = vk,center+{40,0}
						start.g_held,start.r_held = vk == 'G',vk == 'R'
						frame(&app,start,&moves)
						if !testing.expect(t,app.vec_transform_active && app.vec_mode_key == vk) { return }
						// Shift only the key's clock. No sleeps in the input replay.
						app.vec_mode_timer.start = time.tick_add(time.tick_now(),-(hold ? 251 : 200)*time.Millisecond)
						move := start
						move.key_count,move.mouse_pos = 0,center+{60,30}
						move.g_held,move.r_held = hold && vk == 'G',hold && vk == 'R'
						if vk == 'G' { move.key_count,move.keys[0].vk = 1,'X' }
						frame(&app,move,&moves)
						testing.expect(t,app.vec_transform_active)
						if vk == 'G' {
							check_source(t,&app,p+{20,0},end+{20,0})
							testing.expect_value(t,marks(dl,p+{20,0},true),1)
						} else {
							testing.expect(t,abs(app.vec_rot_snapped_deg-26.565051) < 0.001)
							move.shift = true
							frame(&app,move,&moves)
							testing.expect_value(t,app.vec_rot_snapped_deg,30.0)
							offset := rotate_vec2_cw_deg({-1.5,-1},30)
							a := vector_mm_to_screen(vs,vr,pos+{6.5,6}+offset)
							b := vector_mm_to_screen(vs,vr,pos+{6.5,6}-offset)
							check_source(t,&app,a,b)
							testing.expect_value(t,marks(dl,a,true),1)
						}
						// A long release at the starting pose is a no-op. A short
						// release leaves the transform active until Escape.
						stop := idle
						stop.mouse_pos = start.mouse_pos
						if !hold { stop.key_count,stop.keys[0].vk = 1,VK_ESCAPE }
						frame(&app,stop,&moves)
						testing.expect(t,!app.vec_transform_active && app.undo_cursor == undo)
						check_source(t,&app,p,end)
					}
				}
				click.mouse_pos,click.shift = p+{0,-26},false
				frame(&app,click,&moves)
			}
		}
	}
	if parts && n == 129 { testing.expect(t,!c.awaiting_projection && (app.rebuild_requested || c.projection_queued)) }
	if parts {
		if n == 128 { time.sleep(5*time.Second) }
		app_gui_frame(&app,idle)
		check_source(t,&app,p+{28,8},end)
		testing.expect_value(t,marks(dl,p+{28,8},true),1)
		if n == 128 {
			pan := idle
			pan.mouse_pos,pan.mouse_middle_dn,pan.mouse_middle,pan.mouse_delta = p,true,true,{12,8}
			frame(&app,pan,&moves)
			check_source(t,&app,p+{40,16},end+{12,8})
			testing.expect_value(t,marks(dl,p+{40,16},true),1)
			pan.mouse_middle_dn,pan.mouse_delta = false,-pan.mouse_delta
			frame(&app,pan,&moves)
			check_source(t,&app,p+{28,8},end)
			eagle := key
			eagle.keys[0].vk,eagle.z_held = 'Z',true
			frame(&app,eagle,&moves)
			testing.expect(t,app.eagle.active)
			at := vector_mm_to_screen(vs,vr,pos+{19,9})
			check_source(t,&app,at,vector_mm_to_screen(vs,vr,pos+{8,7}))
			testing.expect_value(t,marks(dl,at,true),1)
			eagle.key_count,eagle.z_held,eagle.focus_lost = 0,false,true
			frame(&app,eagle,&moves)
			testing.expect(t,!app.eagle.active && marks(dl,p+{28,8},true) == 1)
			check_source(t,&app,p+{28,8},end)
		}
		zoom := idle
		zoom.mouse_pos,zoom.mouse_wheel = p+{100,80},1
		old_zoom := vs.zoom
		frame(&app,zoom,&moves)
		testing.expect(t,vs.zoom != old_zoom)
		at := vector_mm_to_screen(vs,app.ui.vector_rect,pos+{19,9})
		testing.expect_value(t,marks(dl,at,true),1)
		testing.expect(t,len(dl.projected) > 0 && dl.projected_scale == vs.zoom)
	}
	before := vector_mm_to_screen(vs,vr,pos+{5,5})
	after := vector_mm_to_screen(vs,vr,pos+{19,9})
	fixed := vector_mm_to_screen(vs,vr,pos+{8,7})
	// The handle must reach the GPU before the worker can finish. Check
	// again after publication, when it may use the GPU anchor stream.
	check_pixel :: proc(t: ^testing.T,app: ^App_State,point: Vec2) {
		pixels := make([]u8,1280*720*4,context.temp_allocator)
		if !testing.expect(t,render_read_image(&app.renderer,"","",pixels)) { return }
		k := (int(math.round(point.y))*1280+int(math.round(point.x)))*4
		testing.expect_value(t,[3]u8{pixels[k],pixels[k+1],pixels[k+2]},[3]u8{255,180,64})
	}
	settle :: proc(t: ^testing.T,app: ^App_State,idle: UI_Input,after,fixed: Vec2) {
		c := &app.vector_cache.artwork
		intrinsics.atomic_store(&arrange_gate.closed,false)
		for _ in 0 ..< 64 {
			worker_pool_wait_idle(&app.pool)
			app_gui_frame(app,idle)
			check_source(t,app,after,fixed)
			if !app.rebuild_requested && !c.awaiting_projection && !c.projection_queued { return }
		}
		testing.expect(t,false,"projection failed to settle")
	}
	check_pixel(t,&app,after)
	settle(t,&app,idle,after,fixed)
	testing.expect_value(t,draw_from_item(&vs.items[source]).a,pos+{19,9})
	check_pixel(t,&app,after)
	// Compare every projected interval to the full document, including the
	// cubic and the engraving clipped by the hole. Match by identity since
	// compact projection may visit sources in a different order.
	check_copies :: proc(t: ^testing.T,vs: ^Vector_Space_State,c: ^Draw_Retained,source,origin,target: int) {
		want,edited,engraved := 0,0,0
		for piece in path_project(vs) {
			if piece.target < 0 { continue }
			want += 1
			testing.expect(t,piece.origin == origin && piece.target == target)
			if piece.source == source { edited += 1 }
			if piece.source == source+1 { engraved += 1 }
			matches := 0
			for pair,k in c.replica_slots {
				if pair.x != piece.source || pair.y != piece.target { continue }
				curve := c.replicas[k]
				if curve.layer == piece.curve.layer && curve.kind == piece.curve.kind && curve.a == piece.curve.a &&
				   curve.b == piece.curve.b && curve.u == piece.curve.u && curve.v == piece.curve.v { matches += 1 }
			}
			testing.expect_value(t,matches,1)
		}
		testing.expect(t,edited > 0 && engraved > 0)
		testing.expect_value(t,len(c.replica_slots),want)
	}
	if parts { check_copies(t,vs,c,source,origin,target) }
	// The previous drag is committed. Undo and redo must be visible even
	// if the old staged snapshot still owns all worker lanes.
	key.keys[0] = {vk='Z',ctrl=true}
	key.ctrl = true
	intrinsics.atomic_store(&arrange_gate.entered,false)
	intrinsics.atomic_store(&arrange_gate.closed,true)
	frame(&app,key,&moves)
	testing.expect_value(t,app.undo_cursor,undo)
	testing.expect_value(t,draw_from_item(&vs.items[source]).a,pos+{5,5})
	check_source(t,&app,before,fixed)
	if parts && !held(t) { return }
	key.keys[0].shift,key.shift = true,true
	frame(&app,key,&moves)
	testing.expect_value(t,app.undo_cursor,undo+1)
	testing.expect_value(t,draw_from_item(&vs.items[source]).a,pos+{19,9})
	check_source(t,&app,after,fixed)
	final := pos+Vec2_f64{19,9}
	if parts {
		// Replace the redo branch while the old history job is still held.
		key.keys[0].shift,key.shift = false,false
		frame(&app,key,&moves)
		check_source(t,&app,before,fixed)
		press := idle
		press.mouse_pos,press.mouse_left_dn,press.mouse_left = before,true,true
		frame(&app,press,&moves)
		// The first movement beyond threshold can also be the release.
		release := idle
		release.mouse_pos,release.mouse_left_up,release.ctrl = before+{10,16},true,true
		frame(&app,release,&moves)
		final = pos+Vec2_f64{5,5}+Vec2_f64{10,16}/f64(vs.zoom)
		after = release.mouse_pos
		check_source(t,&app,after,fixed)
		testing.expect(t,!app.vec_transform_active && !app.vec_lmb_down && app.undo_cursor == undo+1)
		testing.expect_value(t,len(app.undo_stack),app.undo_cursor+1)
	}
	settle(t,&app,idle,after,fixed)
	testing.expect(t,draw_len(draw_from_item(&vs.items[source]).a-final) < 1e-8)
	if parts { check_copies(t,vs,c,source,origin,target) }
	if parts && n == 128 {
		// New Project refuses an active worker. Replace the document in the
		// window between completion and publication, with no intervening draw.
		intrinsics.atomic_store(&arrange_gate.closed,true)
		press := idle
		press.mouse_pos,press.mouse_left_dn,press.mouse_left = after,true,true
		frame(&app,press,&moves)
		press.mouse_left_dn,press.ctrl,press.mouse_pos = false,true,after+{32,10}
		frame(&app,press,&moves)
		if !testing.expect(t,c.awaiting_projection && app.vec_transform_active) { return }
		app.saved_entry_gen = app.undo_stack[app.undo_cursor].gen
		testing.expect(t,!app_execute_command(&app,Cmd_New_Project{}))
		intrinsics.atomic_store(&arrange_gate.closed,false)
		worker_pool_wait_idle(&app.pool)
		if !testing.expect(t,app_execute_command(&app,Cmd_New_Project{})) { return }
		app_gui_frame(&app,idle)
		testing.expect(t,app_empty_workspace(&app) && !app.vec_transform_active && !app.draw.dragging)
		testing.expect(t,len(dl.projected) == 0 && len(dl.strokes) == 0 && !c.awaiting_projection)
	}
	fmt.printf("Experiment A items=%d linked=%t software=%t modes n=%d max %.3f ms drag n=%d max %.3f ms over budget %d\n",
	           n,parts,software,modes.count,modes.peak,moves.count,moves.peak,modes.misses+moves.misses)
}

@(test)
integration_step_visible_selection :: proc(t: ^testing.T) {
	r: D3D11_Renderer
	if !testing.expect(t,render_init_headless(&r,160,160)) { return }
	defer render_destroy(&r)
	snap := Render_Snapshot{generation=1}
	faces := [2]BRP0_Face{{body_id=0},{body_id=1}}
	verts: [6]BRP0_Mesh_Vertex
	indices := [6]u32{0,1,2,3,4,5}
	for i in 0..<2 {
		for pt,j in ([3]Vec3{{-30,-30,0},{30,-30,0},{-30,30,0}}) {
			verts[3*i+j] = {pos={pt.x,pt.y,-f32(i)},normal={0,0,1},face_id=u32(i),body_id=u32(i)}
		}
	}
	snap.model.faces,snap.model.mesh_verts,snap.model.mesh_indices = faces[:],verts[:],indices[:]
	poses: [2]Instr_Pose_GPU
	for &pose in poses { pose.rotation.w = 1 }
	flags: [2]u32
	p := Render_Scene_Params{curr_snap=&snap,design_rect={16,16,144,144},poses=poses[:],curr_body_flags=flags[:],
		cam={distance=100,has_basis=true,basis_right={1,0,0},basis_up={0,1,0},basis_fwd={0,0,-1}}}
	hits: [2]u8
	testing.expect(t,render_step_box(&r,&p,{16,16,144,144},false,hits[:]) && hits == {1,0})
	for hidden in 0..<2 {
		if hidden == 1 { flags[0] = BODY_FLAG_HIDDEN }
		hits = {}
		testing.expect(t,render_step_box(&r,&p,{48,96,56,104},true,hits[:]) && hits[hidden] == 1 && hits[1-hidden] == 0)
		id,ok := render_pick_face(&r,&snap,p.cam,p.design_rect,50,100,flags[:],false,poses[:])
		testing.expect(t,ok && id == u32(hidden))
		hits = {}
		testing.expect(t,render_step_box(&r,&p,{48,96,56,104},false,hits[:]) && hits[hidden] == 3)
		hits = {}
		testing.expect(t,render_step_box(&r,&p,{104,48,112,56},true,hits[:]) && hits == {})
	}
	// At x=35.5 the inclined surface is just in front of the flat one.
	// A slope bias of 1.5 pixels pushes it behind the rear triangle.
	flags[0] = 0
	verts[1].pos.z = -60
	snap.generation += 1
	id,ok := render_pick_face(&r,&snap,p.cam,p.design_rect,35,100,flags[:],false,poses[:])
	testing.expect(t,ok && id == 0)
	hits = {}
	testing.expect(t,render_step_box(&r,&p,{35,96,36,104},true,hits[:]) && hits == {1,0})
	id,ok = render_pick_face(&r,&snap,p.cam,p.design_rect,40,100,flags[:],false,poses[:])
	testing.expect(t,ok && id == 1)
}

@(test)
integration_mesh_ownership :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	raw := brep_build_sample_plate(allocator=context.temp_allocator)
	m,err := brep_load_from_bytes(raw)
	if !testing.expect(t,err == .None) { return }
	f := m.faces[1]
	start := f.mesh_index_start
	m.mesh_indices[start+1] = 0 // In range, but belongs to face zero.
	m.mesh_verts[m.mesh_indices[start+3]].body_id = 42
	expected := make([dynamic]u32,context.temp_allocator)
	for i := 0; i < len(m.mesh_indices); i += 3 {
		tri := m.mesh_indices[i:][:3]
		valid := true
		for k in tri {
			if m.mesh_verts[k].body_id != 0 || i == int(start) { valid = false }
		}
		if valid { append(&expected,..tri) }
	}
	snap,e := snapshot_create_from_bytes(raw,1,"ownership",borrow=true)
	if !testing.expect(t,e == .None) { return }
	defer snapshot_destroy(snap)
	testing.expect(t,len(expected) < len(m.mesh_indices))
	testing.expect(t,mem.compare(mem.slice_to_bytes(snap.model.mesh_indices),mem.slice_to_bytes(expected[:])) == 0)
	testing.expect(t,m.mesh_indices[start+1] == 0 && m.faces[1] == f)
}

@(test)
integration_instruction_artifact :: proc(t: ^testing.T) {
	when #config(ART_CHECK,false) {
		defer free_all(context.temp_allocator)
		a: App_State
		if !testing.expect(t,app_init(&a,true,1,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		if !testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path="artifact.plyp"})) { return }
		testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
		s := &a.instr
		for v in s.views {
			if s.steps[v.step].order == 9 { testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Select,id=v.id})); break }
		}
		snap := app_get_snapshot(&a)
		m := &snap.model
		testing.expect(t,instr_visible(s,snap,0) && !instr_visible(s,snap,45) && !instr_visible(s,snap,46) && !instr_visible(s,snap,74))
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"artifact.png",1600,900,""}))
		// The stray triangles crossed this empty region below the three rails.
		bytes,err := os.read_entire_file(".build/out/artifact.png",context.temp_allocator)
		if !testing.expect(t,err == nil) { return }
		w,h,channels: c.int
		image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
		if !testing.expect(t,image != nil) { return }
		defer stbi.image_free(image)
		if !testing.expect(t,w == 1600 && h == 900) { return }
		rail,streak := 0,0
		for y in 200..<760 {
			for x in 330..<820 {
				if image[4*(1600*y+x)] < 100 { continue }
				if y < 500 { rail += 1 }
				if y > 620 && x > 680 { streak += 1 }
			}
		}
		testing.expect(t,rail > 500 && streak == 0)
		count := 0
		for f,i in m.faces {
			for k in m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] {
				v := m.mesh_verts[k]
				if !testing.expect(t,v.body_id == f.body_id && int(v.face_id) == i) { return }
				count += 1
			}
		}
		testing.expect(t,count == len(m.mesh_indices) && count > 0)
	}
}

@(test)
integration_instruction_atake :: proc(t: ^testing.T) {
	when #config(ATAKE_CHECK,false) {
		defer free_all(context.temp_allocator)
		a: App_State
		if !testing.expect(t,app_init(&a,true,1,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		if !testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path="atake-check.plyp"})) { return }
		s := &a.instr
		if !testing.expect(t,len(s.views) >= 10) { return }
		for v in s.views {
			if s.steps[v.step].order == 10 { testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Select,id=v.id})); break }
		}
		snap := app_get_snapshot(&a)
		m := &snap.model
		if !testing.expect(t,s.active == 9 && len(snap.material_coords) == len(m.mesh_verts) && len(snap.plate_frames) == len(m.bodies)) { return }
		expected := []int{3,4,102,127,138,213,273,275,281,283,290,305,306,308,314,317}
		visible := 0
		for b,i in m.bodies {
			if !instr_visible(s,snap,i) { continue }
			if !testing.expect(t,visible < len(expected) && expected[visible] == i) { return }
			visible += 1
			plate := snap.plate_frames[i]
			rolled := i == 273 || i == 275 || i == 283 || i == 290
			if !rolled && !testing.expect(t,abs(plate.origin.w-3.175) < 0.001,fmt.tprintf("missing plate %d",i)) { continue }
			missing,wrong,skins,cuts := 0,0,0,0
			for f in m.faces[b.face_start:][:b.face_count] {
				for k in m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] {
					v := m.mesh_verts[k]
					if rolled {
						c := snap.material_coords[k]
						if c.w == 0 { missing += 1; continue }
						// Independently identified veneer faces, including both tangents and mirrored arcs.
						skin := false
						switch v.face_id {
						case 19236,19239,19249,19250,19251,19252,19316,19317,19319,19338,19341,19344,
						     19492,19504,19505,19506,19691,19694,19704,19705,19706,19707: skin = true
						}
						if (c.w < 0) != skin || !(c.z >= 0 && c.z <= 1) || skin && min(c.z,1-c.z) > 0.001 { wrong += 1 }
						if skin { skins += 1 } else { cuts += 1 }
					} else {
						n := Vec3{plate.axis.x,plate.axis.y,plate.axis.z}
						p := v.pos-Vec3{plate.origin.x,plate.origin.y,plate.origin.z}
						depth := p.x*n.x+p.y*n.y+p.z*n.z
						if depth < -0.001 || depth > 3.176 { wrong += 1 }
						if abs(v.normal.x*n.x+v.normal.y*n.y+v.normal.z*n.z) > 0.9999 { skins += 1 } else { cuts += 1 }
					}
				}
			}
			fmt.println("body",i,"missing",missing,"wrong",wrong,"skin",skins,"cut",cuts)
			testing.expect(t,missing == 0 && wrong == 0 && skins > 0 && cuts > 0)
		}
		testing.expect(t,visible == len(expected))

		// Replay the worker math in isolation, comparing each mapped vertex with
		// the published snapshot. Include face discovery on every repetition.
		indices := make([dynamic]u32,context.temp_allocator)
		for v,k in m.mesh_verts {
			switch v.body_id {
			case 273,275,283,290: append(&indices,u32(k))
			}
		}
		skins := make([][]Rolled_Skin,len(m.bodies),context.temp_allocator)
		for reps in ([2]int{1,32}) {
			mismatches := 0
			start := timer_start()
			for _ in 0 ..< reps {
				for i in expected {
					body := m.bodies[i]
					ca := snap.comp_analysis[body.component_idx]
					if instr_plate_frame(m,body,ca) != snap.plate_frames[i] { mismatches += 1 }
					if i == 273 || i == 275 || i == 283 || i == 290 { skins[i] = rolled_skins(m,body,ca.thickness_mm) }
				}
				for k in indices {
					v := m.mesh_verts[k]
					if rolled_material_vertex(v,skins[v.body_id]) != snap.material_coords[k] { mismatches += 1 }
				}
			}
			fmt.printf("Step 10, %d rolled vertices, %d runs, %.3f ms/run\n",len(indices),reps,timer_elapsed_ms(start)/f64(reps))
			testing.expect(t,mismatches == 0)
		}
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"atake-step.png",1600,900,""}))
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Frame}))
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"atake-framed.png",2280,1280,""}))
		testing.expect(t,app_execute_command(&a,Cmd_Toggle_Markings{}))
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"atake-material.png",1600,900,""}))
	}
}

@(test)
test_instruction_stock :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The largest wall is a cut. The second occurrence is rotated.
	faces := [6]BRP0_Face{
		{normal={0,0,1}}, {normal={0,0,-1},origin={0,0,-3}}, {normal={1,0,0},area=99},
		{normal={1,0,0}}, {normal={-1,0,0},origin={-3,0,0}}, {normal={0,0,1},area=99},
	}
	bodies := [2]BRP0_Body{{face_count=3},{face_count=3,face_start=3}}
	m := BRP0_Model{faces=faces[:],bodies=bodies[:]}
	frame := instr_plate_frame(&m,bodies[1],{lay_flattable=true,thickness_mm=3,default_front_face=0,default_back_face=1})
	testing.expect(t,frame.origin.w == 3 && frame.axis.x == -1)

	// A tangent at x=10 followed by a second radius. No flat pattern.
	verts := [6]BRP0_Mesh_Vertex{
		{pos={10,0,0},normal={1,0,0}}, {pos={0,10,0},normal={0,1,0}},
		{pos={8,0,0},normal={-1,0,0}},
		{pos={0,10,0},normal={0,1,0}}, {pos={-20,-10,0},normal={-1,0,0}},
		{pos={0,8,0},normal={0,-1,0}},
	}
	idx := [6]u32{0,1,2,3,4,5}
	m.mesh_verts,m.mesh_indices = verts[:],idx[:]
	for &f,i in faces[:4] {
		f = {surface_type=1,normal={0,0,1},mesh_index_start=u32((3*i+1)/2),mesh_index_count=i%2 == 0 ? 2 : 1}
		if i >= 2 { f.origin = {0,-10,0} }
	}
	testing.expect(t,len(rolled_skins(&m,{face_count=1},0)) == 0)
	skins := rolled_skins(&m,{face_count=4},0)
	if !testing.expect(t,len(skins) == 2) { return }
	for pt in ([]Vec3{{9,-12,0},{9,0,0},{0,9,0},{-19,-10,0}}) {
		c := rolled_material_vertex({pos=pt,normal={0,0,1}},skins)
		testing.expect(t,c.w == 1 && abs(c.z-0.5) < 1e-5)
	}
	testing.expect(t,rolled_material_vertex({pos={10,-12,0},normal={1,0,0}},skins).w == -1)
}

@(test)
test_instruction_alpha :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	r: Instr_Raster
	defer instr_raster_destroy(&r)
	print := Instr_Print{paper=[]Instr_Object{{kind=.Page}},dpi=10}
	if !testing.expect(t,instr_raster_create(&r,&print)) { return }
	// Two covered pixels, then untouched page. Preserve white paint as opaque.
	pixels := [2][4]u8{{255,255,255,255},{128,0,0,128}}
	instr_raster_blit(&r,{},0,-r.height,2,1,2,mem.slice_to_bytes(pixels[:]))
	job := Export_Job{path=".build/instruction-alpha.png"}
	if !testing.expect(t,instr_raster_write(&r,&job)) { return }
	bytes,err := os.read_entire_file(job.path,context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,channels: c.int
	image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
	if !testing.expect(t,image != nil) { return }
	defer stbi.image_free(image)
	testing.expect(t,image[0] == 255 && image[3] == 255 && image[4] == 255 && image[7] == 128 && image[11] == 0)
}

test_instruction_touch_input :: proc(win: ^Win32_Platform) {
	win32_accumulate_touch(win,false,0.75,0)
	win32_accumulate_touch(win,true,0.5,0)
	win32_accumulate_touch(win,false,0.25,windows.MK_SHIFT)
	win32_accumulate_touch(win,false,0.125,windows.MK_CONTROL)
}

@(test)
test_experiment_c :: proc(t: ^testing.T) {
	for scene in 0 ..< 4 {
		experiment_c_scene(t,scene)
		if testing.failed(t) { return }
	}
}

experiment_c_scene :: proc(t: ^testing.T,scene: int) {
	engraving,partial,normal := scene == 1,scene == 2,scene == 3
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,4)) { return }
	defer app_destroy(&app)
	vs,c,dl := &app.vector_space,&app.vector_cache.artwork,&app.ui.draw_list
	origin := -1
	pos := Vec2_f64{}
	if !engraving {
		for cmd in ([]Command{Cmd_Load_Sample{name="cabinet_v1"},Cmd_Select_Part{body_id=0},Cmd_Send_Flat{}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
		}
		origin = vector_space_find_by_body(vs,0)
		if !testing.expect(t,origin >= 0) { return }
		pos = vs.items[origin].pos_mm
		for cmd in ([]Command{Cmd_Select_Flat{flat_id=vs.items[origin].id},Cmd_Duplicate_Selected_Flats{},
		                     Cmd_Translate_Selected_Flats{delta_mm={0,130}},Cmd_Clear_Selection{}}) {
			if !testing.expect(t,app_execute_command(&app,cmd)) { return }
		}
		vs.items[len(vs.items)-1].rot_deg = 90
		if partial {
			testing.expect(t,app_execute_command(&app,Cmd_Flip_Flat_Side{item_id=vs.items[origin].id}))
			for off,k in ([2]Vec2_f64{{20,0},{165,15}}) {
				for cmd in ([]Command{Cmd_Select_Flat{flat_id=vs.items[origin].id},Cmd_Duplicate_Selected_Flats{},Cmd_Clear_Selection{}}) {
					if !testing.expect(t,app_execute_command(&app,cmd)) { return }
				}
				copy := &vs.items[len(vs.items)-1]
				copy.pos_mm,copy.detached = pos+off,k == 1
			}
		}
	}
	add :: proc(vs: ^Vector_Space_State,curve: Draw_Curve) {
		vs.next_item_id += 1
		append(&vs.items,draw_item(curve,vs.next_item_id))
	}
	if engraving {
		for r in ([3]f64{35,19,7}) {
			p := Vec2_f64{65,65}
			a := p+Vec2_f64{r,0}
			add(vs,{kind=.Circle,layer=.Engrave,a=a,b=a,u=p,v={2*math.PI,0},selected=true})
		}
	} else if normal {
		add(vs,{a=pos+{20,15},b=pos+{90,15},selected=true,layer=.Score})
	} else if partial {
		add(vs,{a=pos+{30,15},b=pos+{75,15},nodes=1,targets=1,layer=.Score})
		app.draw.tool,app.draw.mode = .Nodes,1
	} else {
		add(vs,{a=pos+{-25,10},b=pos+{160,10},nodes=3,targets=3,layer=.Score})
		add(vs,{kind=.Arc,a=pos+{45,30},b=pos+{25,30},u=pos+{35,30},v={math.PI,0},nodes=7,targets=7,layer=.Score})
		add(vs,{kind=.Circle,a=pos+{58,30},b=pos+{58,30},u=pos+{50,30},v={2*math.PI,0},nodes=5,targets=5,layer=.Score})
		add(vs,{kind=.Cubic,a=pos+{10,40},b=pos+{95,40},u=pos+{30,65},v=pos+{55,55},nodes=15,targets=15,layer=.Score})
		add(vs,{a=pos+{10,70},b=pos+{90,70},layer=.Score})
		app.draw.tool,app.draw.mode = .Nodes,1
	}
	vs.pan_mm,vs.zoom = -pos+{50,15},2
	vector_index_items(vs)
	vs.revision += 1
	app_clear_undo_history(&app)
	app_push_undo_snapshot(&app,true)
	if !testing.expect(t,render_init_headless(&app.renderer,800,640,&app.ui.font)) { return }
	app.headless = false
	defer { worker_pool_wait_idle(&app.pool); app.headless = true }
	frame :: proc(app: ^App_State,settle := false) {
		c := &app.vector_cache.artwork
		for _ in 0 ..< 8 {
			if settle { worker_pool_wait_idle(&app.pool) }
			ui_begin_frame(&app.ui,{viewport_w=800,viewport_h=640,mouse_pos={-1,-1}})
			profile_begin(&app.profiler,timer_start())
			draw_canvas(app,{0,0,800,640})
			if !settle || !c.awaiting_projection && !c.projection_queued && !app.rebuild_requested { break }
		}
		params := Render_Scene_Params{ui_draw_list=&app.ui.draw_list}
		render_draw_frame(&app.renderer,&params)
	}
	frame(&app,true)
	if !engraving && !testing.expect(t,len(c.replicas) >= (normal ? 1 : 4) && len(c.groups) >= 2) { return }
	poses := [?]Vec2_f64{{6,2},{-200,-120},{12,4}}
	frames := make([]u8,len(poses)*800*640*4,context.temp_allocator)
	sample := make([]u8,800*640*4,context.temp_allocator)
	testing.expect(t,render_read_image(&app.renderer,"","",sample))
	for live in ([2]bool{true,false}) {
		testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Experiment_C}))
		start := timer_start()
		app_begin_vector_transform(&app,{120,100})
		begin_ms := timer_elapsed_ms(start)
		if !testing.expect(t,app.vec_transform_active) { return }
		if live {
			// Collect delayed timestamps in batches. Readback and the drain
			// frames are outside the command and submission measurements.
			first := app.renderer.profile.frame+1
			cold,warm,peak,gpu := f64(0),f64(0),f64(0),f64(0)
			uploads,samples,misses,gpu_misses := 0,0,0,0
			for i in 0 ..< 25+len(app.renderer.timers) {
				tick := timer_start()
				d := Vec2_f64{f64(i%10),2}
				if engraving || normal { app.preview_delta = d }
				else { app.draw.preview = {action=.Transform,drag=d,scale=1} }
				frame(&app)
				elapsed := timer_elapsed_ms(tick)
				if (i+1)%len(app.renderer.timers) == 0 {
					testing.expect(t,render_read_image(&app.renderer,"","",sample))
				}
				r := app.renderer.profile
				if i < 25 {
					if i == 0 { cold = begin_ms+elapsed; elapsed = cold }
					else { warm += elapsed; peak = max(peak,elapsed) }
					if elapsed > 1000.0/144 { misses += 1 }
					uploads = max(uploads,r.ui_bytes+r.projected_bytes+r.stroke_bytes)
				}
				if r.gpu_frame >= first && r.gpu_frame < first+25 {
					samples += 1
					gpu = max(gpu,r.gpu_ms)
					if r.gpu_ms > 1000.0/144 { gpu_misses += 1 }
				}
				testing.expect(t,!c.awaiting_projection && !c.projection_queued && !app.rebuild_requested)
				testing.expect(t,r.projected_bytes == 0 && (engraving ? c.rigid_fill : dl.masked_sources.x > 0))
			}
			fmt.printf("C replay scene=%d software=%t begin=%.3f cold=%.3f warm n=24 mean=%.3f max=%.3f CPU misses=%d upload=%d GPU n=%d max=%.3f misses=%d\n",
			           scene,app.renderer.software,begin_ms,cold,warm/24,peak,misses,uploads,samples,gpu,gpu_misses)
		}
		for d,j in poses {
			if engraving || normal { app.preview_delta = d }
			else { app.draw.preview = {action=.Transform,drag=d,scale=1} }
			frame(&app,!live)
			if live {
				testing.expect(t,!c.awaiting_projection && !c.projection_queued && !app.rebuild_requested)
				testing.expect(t,engraving ? c.rigid_fill && app.profiler.sample.gpu_fill == (j != 1) : dl.masked_sources.x > 0)
			}
			out := frames[j*len(sample):][:len(sample)]
			path := fmt.tprintf(".build/out/c-%d-%t-%d.png",scene,live,j)
			if j == 0 { testing.expect(t,render_save_png(&app.renderer,path,"")) }
			if !testing.expect(t,render_read_image(&app.renderer,"","",live ? out : sample)) { return }
			if live { continue }
			// CPU splitting rounds the cut ends. The mask stops at the boundary.
			different := 0
			for i := 0; i < len(sample); i += 4 {
				for k in 0 ..< 3 {
					// A split cubic receives 24 samples per piece. The live
					// curve has 24 across its entire parameter interval.
					if abs(int(sample[i+k])-int(out[i+k])) > (engraving || !partial && j == 1 ? 2 : 12) {
						pt := Vec2{f32(i/4%800)+0.5,f32(i/4/800)+0.5}
						near_cap := false
						for r in c.replicas {
							for end in ([2]Vec2_f64{r.a,r.b}) {
								d := pt-vector_mm_to_screen(vs,{0,0,800,640},end)
								if d.x*d.x+d.y*d.y <= 4 { near_cap = true }
							}
						}
						if !near_cap { fmt.printf("Outside end %v %d %d\n",pt,sample[i+k],out[i+k]) }
						testing.expect(t,near_cap)
						different += 1
						break
					}
				}
			}
			fmt.printf("Experiment C scene=%d pose=%d different pixels=%d software=%t\n",scene,j,different,app.renderer.software)
			testing.expect(t,different <= (engraving || !partial && j == 1 ? 0 : 16))
		}
		app_cancel_vector_transform(&app)
		frame(&app,true)
		testing.expect(t,dl.masked_sources == {} && !c.rigid_fill)
	}
	if partial {
		testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Experiment_C}))
		testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Freshness}))
		testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Invalidation}))
		app_begin_vector_transform(&app,{120,100})
		app.draw.preview = {action=.Transform,drag=poses[2],scale=1}
		frame(&app)
		testing.expect(t,!app.profiler.sample.stale && dl.masked_sources.x != 0)
		app_confirm_vector_transform(&app)
		frame(&app)
		testing.expect(t,!c.holding_projection || dl.masked_sources.x != 0)
		frame(&app,true)
		testing.expect(t,dl.masked_sources.x == 0)
		for cmd in ([]Command{Cmd_Undo{},Cmd_Redo{}}) {
			testing.expect(t,app_execute_command(&app,cmd))
			frame(&app,true)
			testing.expect(t,dl.masked_sources.x == 0)
		}
	}
}

@(test)
test_part_fill_pose :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	slot := vector_space_find_by_body(vs,0)
	if !testing.expect(t,slot >= 0) { return }
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[slot].id}))
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={0,120}}))
	vs.pan_mm,vs.zoom = -vs.items[slot].pos_mm,2
	group := vs.items[slot].part_group_id
	testing.expect(t,group != 0)
	for i in 0 ..< 128 {
		p := Vec2_f64{f64(i%16)*4-40,f64(i/16)*4-22}
		a := p+Vec2_f64{1.5,0}
		append(&vs.items,draw_item({kind=.Circle,group=group,a=a,b=a,u=p,v={2*math.PI,0},layer=.Engrave},vs.next_item_id+u32(i)))
	}
	// Keep the free-art clipping path active alongside the bound marks.
	append(&vs.items,draw_item({a={-500,-500},b={-495,-492},layer=.Score},vs.next_item_id+128))
	vr := Rect{0,0,800,600}
	ui_begin_frame(&app.ui,{viewport_w=800,viewport_h=600})
	if !testing.expect(t,render_init_headless(&app.renderer,800,600,&app.ui.font)) { return }
	app.headless = false
	defer { worker_pool_wait_idle(&app.pool); app.headless = true }
	dl := &app.ui.draw_list
	c := &app.vector_cache.artwork
	params := Render_Scene_Params{ui_draw_list=dl}
	frame :: proc(app: ^App_State,vr: Rect) {
		d := &app.ui.draw_list
		d.count,d.strokes,d.projected = 0,nil,nil
		draw_retained_canvas(app,vr)
	}
	frame(&app,vr)
	worker_pool_wait_idle(&app.pool)
	frame(&app,vr)
	testing.expect(t,len(c.replicas) > 0 && len(dl.projected) > 0)
	render_draw_frame(&app.renderer,&params)
	initial :: ".build/out/part-initial.png"
	testing.expect(t,render_save_png(&app.renderer,initial,""))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[slot].id}))
	app_begin_vector_transform(&app,{120,100})
	testing.expect(t,app.gpu_preview && vs.items[slot].in_transform)
	app.preview_delta = {175,0}
	frame(&app,vr)
	testing.expect(t,c.holding_projection && dl.part_poses > 0)
	render_draw_frame(&app.renderer,&params)
	moved :: ".build/out/part-live.png"
	testing.expect(t,render_save_png(&app.renderer,moved,""))
	worker_pool_wait_idle(&app.pool)
	frame(&app,vr)
	testing.expect(t,!c.awaiting_projection && dl.part_poses == 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/part-settled.png",moved))
	// Reverse direction before the exact result is available.
	app.preview_delta = {}
	frame(&app,vr)
	testing.expect(t,c.awaiting_projection && dl.part_poses > 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/part-reverse.png",initial))
	app_cancel_vector_transform(&app)
	frame(&app,vr)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/part-cancel.png",initial))
	for _ in 0 ..< 2 {
		worker_pool_wait_idle(&app.pool)
		frame(&app,vr)
		if !c.awaiting_projection { break }
	}
	testing.expect(t,!c.awaiting_projection)
	testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Experiment_C}))
	app_begin_vector_transform(&app,{120,100})
	app.preview_delta = {175,0}
	frame(&app,vr)
	testing.expect(t,!c.awaiting_projection && !c.projection_queued && dl.part_poses > 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/c-part.png",moved))
	app_cancel_vector_transform(&app)
	frame(&app,vr)
	testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Experiment_C}))
	app_begin_vector_transform(&app,{120,100},mode=.Rotate)
	testing.expect(t,app.gpu_preview && vs.items[slot].in_transform)
	app.vec_rot_pivot_mm = flat_item_world_center_mm(vs,&vs.items[slot])+{50,0}
	app.vec_rot_snapped_deg = -90
	frame(&app,vr)
	testing.expect(t,c.holding_projection && dl.part_poses > 0)
	render_draw_frame(&app.renderer,&params)
	turned :: ".build/out/part-turn.png"
	testing.expect(t,render_save_png(&app.renderer,turned,""))
	worker_pool_wait_idle(&app.pool)
	frame(&app,vr)
	testing.expect(t,!c.awaiting_projection && dl.part_poses == 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/part-turn-settled.png",turned))
	app_confirm_vector_transform(&app)
	frame(&app,vr)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/part-release.png",turned))
}

@(test)
test_dense_alignment :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for count in ([]int{127,128}) {
		app: App_State
		if !testing.expect(t,app_init(&app,true,1)) { return }
		defer app_destroy(&app)
		defer { app.renderer.initialized = false }
		vs := &app.vector_space
		clear(&vs.items)
		segs := make([]Packed_Proj_Seg,count)
		defer delete(segs)
		for &seg,i in segs {
			x := f64(i%1000)
			seg.p0,seg.p1 = {x,0},{x,1}
		}
		segs[count-1] = {p0={190,750},p1={210,750}}
		id := proj_pool_intern_packed(&vs.proj_pool,1,{},{max={1000,1000}},{{seg_count=u32(count)}},segs,nil,nil)
		append(&vs.items,Flat_Item{id=1,parent_id=FLAT_ITEM_NONE,kind=.Part,proj_id=id,in_transform=true,rot_deg=37,tx_origin_deg=37,sub_origin_deg=37})
		for i in 1 ..< count {
			append(&vs.items,Flat_Item{id=u32(i+1),parent_id=FLAT_ITEM_NONE,kind=.Sheet,pos_mm={5000,5000}})
		}
		app.gpu_preview = count >= 128
		app.vec_transform_active = true
		mid := flat_map_point_sheet_mm({},37,{max={1000,1000}},{200,750})
		p := vector_mm_to_screen(vs,app_vector_rect_or_default(&app),mid)
		app.vec_snap.stage = .Origin
		app_update_snap(&app,{mouse_pos=p})
		testing.expect(t,app.vec_snap.found && draw_len(app.vec_snap.hit-mid) < 1e-6)
		app.vec_transform_mode = .Rotate
		app.vec_transform_rotating = true
		app.vec_snap = {}
		app_begin_rot_edge_align(&app)
		app_update_rot_edge_align(&app,p)
		testing.expect(t,app.vec_rot_align.has_edge && math.abs(app.vec_rot_align.delta_deg+37) < 1e-6)
		app.renderer.initialized = true
		vr := app_vector_rect_or_default(&app)
		verts := make([]Vector_2D_Vertex,16384,context.temp_allocator)
		dl := Vector_2D_Draw_List{verts=verts}
		app_emit_vector_space_geometry(&app,vr,&dl)
		testing.expect(t,dl.retained && !dl.reuse && dl.instances[len(dl.instances)-1].flags == 3)
		app.renderer.vectors_valid = true
		first := dl.constants.rotation
		app.vec_rot_align.delta_deg = 12
		dl = {verts=verts}
		app_emit_vector_space_geometry(&app,vr,&dl)
		testing.expect(t,dl.reuse && dl.constants.rotation != first && vs.items[0].rot_deg == 37)
		app_update_rot_edge_align(&app,{-5000,-5000})
		dl = {verts=verts}
		app_emit_vector_space_geometry(&app,vr,&dl)
		testing.expect(t,dl.reuse && dl.constants.rotation == {} && dl.constants.pivot == {-1,-1})
		testing.expect(t,len(app.vector_cache.align_items) == 1)
		app_update_rot_edge_align(&app,p)
		app_set_vector_rotation(&app,false,p)
		testing.expect(t,app.gpu_preview == (count >= 128) && math.abs(vs.items[0].rot_deg) < 1e-6)
		app_cancel_vector_transform(&app)
		testing.expect(t,vs.items[0].rot_deg == 37)

		vs.items[0].selected,vs.items[1].selected = true,true
		app_begin_vector_align(&app,p,false)
		app_update_vector_align(&app,p+Vec2{40,0},false)
		testing.expect(t,app.vec_align.moved_any)
		dl = {verts=verts}
		app_emit_vector_space_geometry(&app,vr,&dl)
		testing.expect(t,dl.retained && !dl.reuse)
		app.renderer.vectors_valid = true
		app_update_vector_align(&app,p+Vec2{50,1},false)
		dl = {verts=verts}
		app_emit_vector_space_geometry(&app,vr,&dl)
		testing.expect(t,dl.reuse)
		app_cancel_vector_align(&app,false)
		testing.expect(t,!app.renderer.vectors_valid && vs.items[0].pos_mm == {})
	}
}

@(test)
test_portable_settings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, err := os.make_directory_temp(".build", "portable-*", context.temp_allocator)
	if !testing.expect(t, err == nil) { return }
	defer os.remove(dir)
	normal, ok := last_project_path(dir, "profile")
	testing.expect(t, ok && normal == `profile\PlyPilot\last_project.txt`)
	marker := fmt.tprintf("%s/portable.ini", dir)
	if !testing.expect(t, os.write_entire_file(marker, nil) == nil) { return }
	defer os.remove(marker)
	portable, valid := last_project_path(dir, "")
	expected, join_err := filepath.join({dir, "settings", "last_project.txt"}, context.temp_allocator)
	testing.expect(t, valid && join_err == nil && portable == expected)
}

expect_property_inspector :: proc(s: ^Scenario) {
	pid,_,ok := panel_find_view(s.app.panels,.Inspector)
	if !testing.expect(s.t,ok) { return }
	root := ui_box_lookup_or_create(&s.app.ui,fnv64a_str(fmt.tprintf("insp_sc_%d",pid)))
	if !testing.expect(s.t,root.first != nil,"Inspector must show properties") { return }
	check :: proc(t: ^testing.T,b: ^UI_Box) {
		for child := b.first; child != nil; child = child.next {
			switch child.label {
			case "ALIGN","COMBINE PATHS","Send Flat","Detect Tabs, Slots and Notches","Hide","Isolate",
			     "Add Effect","Clear exclusions","Warp Group","Remove artwork","Select Flat Side",
			     "Bind to component","Unbind","Select all","Delete":
				testing.expect(t,false,child.label)
			}
			check(t,child)
		}
	}
	check(s.t,root)
}

Scenario :: struct {
	t:   ^testing.T,
	app: App_State,
}

scenario_begin :: proc(s: ^Scenario, t: ^testing.T, dir: string, http := false) -> bool {
	s.t = t
	if !testing.expect(t, os.make_directory_all(dir) == nil, dir) { return false }
	// Port zero requests a real listener. Other scenarios need no networking.
	return testing.expect(t, app_init(&s.app, true, http ? 0 : 1, out_dir = dir))
}

scenario_end :: proc(s: ^Scenario, path: string, items, bodies, faces: int, diff: bool) {
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	if testing.failed(s.t) { return }
	testing.expect(s.t, dump_state_json(&s.app, path))
	testing.expect_value(s.t, len(s.app.vector_space.items), items)
	testing.expect_value(s.t, s.app.diff.active, diff)
	snap := app_get_snapshot(&s.app)
	testing.expect_value(s.t, snap == nil ? 0 : len(snap.model.bodies), bodies)
	testing.expect_value(s.t, snap == nil ? 0 : len(snap.model.faces), faces)
}

step :: proc(s: ^Scenario, cmd: Command, loc := #caller_location) {
	if testing.failed(s.t) { return }
	defer free_all(context.temp_allocator)
	if testing.expect(s.t, app_execute_command(&s.app, cmd), "Command failed", loc = loc) {
		testing.expect(s.t, verify_invariants(&s.app), "Invariant failed", loc = loc)
	}
}

// Exercise the public CLI for compound gestures, HTTP ingest and its built-in checks.
cli :: proc(s: ^Scenario, line: string, loc := #caller_location) {
	if testing.failed(s.t) { return }
	defer free_all(context.temp_allocator)
	if testing.expect(s.t, headless_exec_line(&s.app, int(loc.line), line), line, loc = loc) {
		testing.expect(s.t, verify_invariants(&s.app), "Invariant failed", loc = loc)
	}
}

@(test)
integration_context_controls :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/context") { return }
	defer scenario_end(&s,".build/context.json",2,0,0,false)
	app := &s.app
	app.ui.has_vector_rect,app.ui.vector_rect = true,{0,0,500,500}
	key :: proc(app: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(app,{mouse_pos={50,50},key_count=1,keys={0=ev}})
		_ = app_drain_commands(app)
	}
	key(app,{vk='2',shift=true})
	testing.expect_value(t,app.draw.tool,Draw_Tool.Nodes)
	key(app,{vk='3'})
	testing.expect_value(t,app.draw.mode,3)
	key(app,{vk='3',shift=true})
	testing.expect(t,app.draw.parts_only && app.draw.tool == .Off)
	key(app,{vk='1',shift=true})
	testing.expect(t,!app.draw.parts_only && app.draw.tool == .Off)
	key(app,{vk='Q'})
	key(app,{vk=VK_ESCAPE})
	testing.expect(t,!app.draw_pending && app.draw.tool == .Off)
	key(app,{vk=VK_TAB})
	key(app,{vk='Q'})
	key(app,{vk=VK_ESCAPE})
	testing.expect(t,!app.draw_pending && app.draw.tool == .Nodes)
	key(app,{vk=VK_TAB})
	key(app,{vk='Q'})
	key(app,{vk='F'})
	testing.expect_value(t,app.draw.tool,Draw_Tool.Profile)
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	app.offset_edit.active = true
	ui_text_input_set(&app.offset_edit.input,"1in/2")
	key(app,{vk=VK_RETURN})
	testing.expect(t,math.abs(app.draw.distance_mm-12.7) < 1e-8)
	app.offset_edit.active,app.offset_edit.original = true,app.draw.distance_mm
	ui_text_input_set(&app.offset_edit.input,"-1")
	key(app,{vk=VK_RETURN})
	testing.expect(t,app.offset_edit.active && math.abs(app.draw.distance_mm-12.7) < 1e-8)
	key(app,{vk=VK_ESCAPE})
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	step(&s,Cmd_Open_Palette{kind=.Command})
	for item in app_build_palette_items(app) {
		testing.expect(t,!strings.contains(item.title,"Combine Paths") && !strings.contains(item.title,"Diff Mode"))
		if item.title == "New Tab" { palette_choose(app,item.cmd) }
	}
	_ = app_drain_commands(app)
	testing.expect_value(t,app.palette.kind,Palette_Kind.Add_Tab)
	key(app,{vk=VK_SPACE,ctrl=true,shift=true})
	testing.expect(t,app.kb_insert.active)
	key(app,{vk='D'})
	testing.expect(t,!app.kb_insert.active && verify_invariants(app))
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Open_Palette{kind=.Command})
	key(app,{char_rune='a',scan=30})
	testing.expect_value(t,ui_text_input_str(&app.palette.input),"a")
	key(app,{vk=VK_BACK,scan=14})
	key(app,{vk=VK_DOWN,scan=80})
	testing.expect(t,app.palette.input.len == 0 && app.palette.sel_idx == 1)
	key(app,{vk=VK_ESCAPE,scan=1})
	testing.expect(t,app.palette.kind == .None)
	step(&s,Cmd_Toggle_Pane_Search{panel_id=app.panels.focused})
	pane := &app.panels.nodes[app.panels.focused]
	key(app,{char_rune='b',scan=48})
	testing.expect_value(t,ui_text_input_str(&pane.search_input),"b")
	key(app,{vk=VK_BACK,scan=14})
	testing.expect_value(t,pane.search_input.len,0)
	key(app,{vk=VK_ESCAPE,scan=1})
	testing.expect(t,!pane.search_open)
	d := Effects{sets=make([dynamic]Effect,context.temp_allocator)}
	append(&d.sets,Effect{radius=1},Effect{radius=2})
	g := Effect_Group{members=make([dynamic]int,context.temp_allocator)}
	append(&g.members,0,1)
	testing.expect(t,effect_apply_edit(&d,g,{field=2,expressions={"$*2+1cm","",""}}))
	testing.expect(t,d.sets[0].radius == 12 && d.sets[1].radius == 14)
	testing.expect(t,!effect_apply_edit(&d,g,{field=2,expressions={"$/0","",""}}))
}

expect_curve :: proc(s: ^Scenario, index: int, a, b: Vec2_f64, loc := #caller_location) {
	if testing.failed(s.t) { return }
	defer free_all(context.temp_allocator)
	curves := draw_collect(&s.app.vector_space)
	if !testing.expect(s.t, index < len(curves), "Missing curve", loc = loc) { return }
	c := curves[index]
	testing.expect(s.t, math.abs(c.a.x-a.x) <= 1e-6 && math.abs(c.a.y-a.y) <= 1e-6 &&
	                   math.abs(c.b.x-b.x) <= 1e-6 && math.abs(c.b.y-b.y) <= 1e-6, "Curve endpoints", loc = loc)
}

expect_plate_export :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	svg, svg_err := os.read_entire_file(".build/out/smoke/face_0.svg", context.temp_allocator)
	testing.expect(t, svg_err == nil && strings.contains(string(svg), `viewBox="0 0 120.000000 80.000000"`) &&
	                  strings.contains(string(svg), "A 15.000000 15.000000 0 0 0 120.000000 65.000000"))
	dxf, dxf_err := os.read_entire_file(".build/out/smoke/face_0.dxf", context.temp_allocator)
	data, _ := strings.replace_all(string(dxf), "\r\n", "\n", context.temp_allocator)
	testing.expect(t, dxf_err == nil && strings.contains(data, "40\n15.000000\n50\n270.000000\n51\n0.000000\n") &&
	                  strings.contains(data, "CIRCLE\n8\nINNER\n10\n60.000000\n20\n40.000000\n30\n0.0\n40\n14.000000\n"))
}

// Only the full build driver guarantees a freshly linked executable.
when #config(TEST_EXECUTABLE, false) {
	@(test)
	integration_portable_cli :: proc(t: ^testing.T) {
		defer free_all(context.temp_allocator)
		dir, err := os.make_directory_temp(".build", "cli-*", context.temp_allocator)
		if !testing.expect(t, err == nil) { return }
		defer os.remove_all(dir)
		exe := fmt.tprintf("%s\\PlyPilot.exe", dir)
		input := fmt.tprintf("%s/input.txt", dir)
		state := fmt.tprintf("%s/state.json", dir)
		if !testing.expect(t, os.copy_file(exe, "build/PlyPilot.exe") == nil) { return }
		if !testing.expect(t, os.write_entire_file(fmt.tprintf("%s/portable.ini", dir), nil) == nil) { return }
		replay := "load_sample plate_with_hole\nselect_face 0\noffset_face 0 4\n"
		if !testing.expect(t, os.write_entire_file(input, transmute([]u8)replay) == nil) { return }
		result, _, errors, run_err := os.process_exec({
			command = {exe, "--headless", input, "--dump-state", state, "--out-dir", dir},
		}, context.temp_allocator)
		if !testing.expect(t, run_err == nil && result.exit_code == 0, string(errors)) { return }
		data, read_err := os.read_entire_file(state, context.temp_allocator)
		testing.expect(t, read_err == nil && strings.contains(string(data), `"bbox_max_mm": [120.000000, 80.000000, 22.000000]`))
		testing.expect(t, os.is_dir(fmt.tprintf("%s/diagnostics/crashes", dir)))
	}
}

when #config(INTEGRATION, true) {
@(test)
integration_smoke :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/smoke", true) { return }
	defer scenario_end(&s, ".build/state.json", 2, 1, 8, true)

	// Exercises: HTTP POST ingestion, BRP0 serialization, 2.5D thickness offset,
	// exact 2D SVG/DXF export, and offscreen D3D11 PNG rendering.

	// 1. Send serialized BRP0 design over HTTP POST to local ingest server
	cli(&s, "post_sample plate_with_hole")

	// 2. Save received BRP0 and verify zero-copy reload roundtrip
	step(&s, Cmd_Save_BRP0{"plate.brp0"})
	step(&s, Cmd_Load_File{".build/out/smoke/plate.brp0"})

	// 3. Select top planar face (Face #0), apply +4.0mm 2.5D thickness offset (18mm -> 22mm)
	step(&s, Cmd_Select_Face{0})
	step(&s, Cmd_Offset_Thickness{face_id = 0, delta_mm = 4.0})

	// 4. Export exact 2D SVG (Y-down sweep-flag inversion + cardinal viewBox) and DXF R12 (CCW arcs)
	step(&s, Cmd_Export_SVG{face_id = 0, out_path = "face_0.svg"})
	step(&s, Cmd_Export_DXF{face_id = 0, out_path = "face_0.dxf"})

	// 5. Position camera and render offscreen D3D11 PNG
	step(&s, Cmd_Set_Camera{40, 32, 400})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {0, 0}, wheel_delta = -5})
	step(&s, Cmd_Render_PNG{"preview.png", 800, 600, "tests/golden/preview.png"})
	step(&s, Cmd_Set_Font_Size{delta_px = 3})
	step(&s, Cmd_Render_PNG{"preview_large.png", 1920, 1080, "tests/golden/preview_large.png"})
	step(&s, Cmd_Set_Font_Size{delta_px = -3})

	// Check profiler command dispatch, partial batch flush and docked view rendering.
	step(&s, Cmd_Profiler{action=.Start})
	step(&s, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Profiler})
	step(&s, Cmd_Render_PNG{"profiler.png", 1400, 900, ""})
	step(&s, Cmd_Profiler{action=.Stop})

	expect_plate_export(t)
}

@(test)
integration_workflow_diff :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/workflow_diff") { return }
	defer scenario_end(&s, ".build/state_diff.json", 3, 3, 24, false)

	// Exercises: Default 2-pane split (Design Space | Vector Space), multi-part selection,
	// Send Flat -> Vector Space, Panel Tree split/zoom/close invariants,
	// Git-diff update (cabinet_v1 -> cabinet_v2: +1 ~1 -1), 2-pane visual diff PNG,
	// arranged Vector Space SVG/DXF export, and diff sync/accept.

	// 1. Load unarranged 3-part cabinet assembly (v1)
	step(&s, Cmd_Load_Sample{"cabinet_v1"})

	// 2. Multi-select parts #0 (SidePanel_L) and #2 (BackBrace) and Send Flat -> Vector Space
	// (Arranged parts are hidden in Design Space; TopShelf remains visible in Design Space)
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 3. Verify Panel Tree split, zoom, unzoom, and collapse invariants
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .Diff_Inspector})
	step(&s, Cmd_Toggle_Zoom_Panel{panel_id = PANEL_NULL})
	step(&s, Cmd_Toggle_Zoom_Panel{panel_id = PANEL_NULL})
	step(&s, Cmd_Close_Panel{panel_id = PANEL_NULL})

	// 4. Reload updated revision (cabinet_v2: SidePanel_L modified, TopShelf unchanged, BackBrace removed, MiddleDivider added)
	step(&s, Cmd_Load_Sample{"cabinet_v2"})
	step(&s, Cmd_Set_Diff_Mode{mode = .Overlay})
	step(&s, Cmd_Next_Diff_Change{})

	// 5. Render full 2-pane UI + 3D/2D git-diff overlay offscreen PNG for visual inspection
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"diff_two_pane.png", 1280, 720, ""})

	// 6. Sync updated flats to Vector Space and export arranged 2D SVG + DXF sheet
	step(&s, Cmd_Sync_Updated_Flats{})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "vector_sheet.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "vector_sheet.dxf"})

	// 7. Accept diff baseline
	step(&s, Cmd_Accept_Diff{})
}

@(test)
integration_vector_space :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/vector_space") { return }
	defer scenario_end(&s, ".build/state_vector.json", 9, 3, 23, false)

	// Exercises: Default 4-pane layout (Outliner | 3D | Arrange | Inspector),
	// initial 12x12" Sheet A + Label A, Send Flat, Sheet duplication (B), Part duplication (AB1/AB2),
	// single-line stroke Part Label, Inspector selection, multi-color SVG/DXF export, and 4-pane PNG render.

	// 1. Load 3-part cabinet assembly and Send Flat parts 0 and 2 onto Sheet A
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	// New parts arrive outside sheets. Move them onto A explicitly.
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "slot.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "slot.dxf"})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Snap_Transform{origin = {0, 0}, target = {10, 20}})
	step(&s, Cmd_Snap_Transform{origin = {0, 0}, target = {0, 1}, reference = {1, 0}, rotate = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-310.8, 12}})
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-320.8, 12}})

	// Outside left edge and inside material.
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Components})
	cli(&s, "draw expect_selected 2")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Sheets})
	cli(&s, "draw expect_selected 0")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Everything})
	cli(&s, "draw expect_selected 4")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Text})
	cli(&s, "draw expect_selected 1")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Everything})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Components})
	cli(&s, "draw expect_selected 1")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Sheets})
	cli(&s, "draw expect_selected 1")
	step(&s, Cmd_Clear_Selection{})
	cli(&s, "expect_pick_mm 11 40 3")
	cli(&s, "expect_pick_mm 40 40 3")

	// Crossing inside hole, inside material, over hole edge, and over rounded corner.
	cli(&s, "box_select_mm 84 59 80 55 0")
	cli(&s, "box_select_mm 44 44 40 40 0")
	cli(&s, "box_select_mm 98 59 94 55 1")
	cli(&s, "box_select_mm 152 102 150 100 0")
	// Window must contain the entire profile. Crossing also includes enclosed profiles.
	cli(&s, "box_select_mm 10 10 151 104 0")
	cli(&s, "box_select_mm 10 10 154 104 1")
	cli(&s, "box_select_mm 154 104 10 10 1")

	// Three copies at offsets 0, 148, 598. Equal gaps move the middle
	// copy to 299. Grouping the close pair restores its original offset.
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {148, 0}})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {450, 0}})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{5, true})
	step(&s, Cmd_Select_Flat{6, true})
	cli(&s, "preview_spacing 1 x")
	step(&s, Cmd_Toggle_Spacing{})
	cli(&s, "expect_pick_mm 339 40 5")
	step(&s, Cmd_Toggle_Spacing{group = true})
	cli(&s, "expect_pick_mm 188 40 5")
	step(&s, Cmd_Toggle_Spacing{group = true})
	cli(&s, "expect_pick_mm 339 40 5")
	step(&s, Cmd_Cancel_Spacing{})
	cli(&s, "expect_pick_mm 188 40 5")
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})

	// Duplicate A with both parts and label. Verify history before export.
	step(&s, Cmd_Select_Flat{1, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})

	// Inspect collapsed and expanded sheets, then preview X spacing and cancel.
	step(&s, Cmd_Select_Flat{1, false})
	step(&s, Cmd_Select_Flat{5, true})
	step(&s, Cmd_Edit_Selected{.Sheet_W, "$ + 2"})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Edit_Selected{.Sheet_W, "$ + 1\""})
	step(&s, Cmd_Render_PNG{"sheet_inspector.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Toggle_Vector_Branch{item_id = 1})
	step(&s, Cmd_Render_PNG{"sheet_collapsed.png", 1440, 820, ""})
	step(&s, Cmd_Toggle_Vector_Branch{item_id = 1})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Render_PNG{"linked_parts.png", 1440, 820, ""})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Render_PNG{"linked_part.png", 1440, 820, ""})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Edit_Selected{.Pos_X, "$ + 1in"})
	step(&s, Cmd_Edit_Selected{.Rot_Deg, "$ + sqrt(pow(3,2)+16)"})
	step(&s, Cmd_Render_PNG{"bulk_inspector.png", 1440, 820, ""})
	expect_property_inspector(&s)
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	cli(&s, "preview_spacing 1.3 x")
	step(&s, Cmd_Render_PNG{"spacing_preview.png", 1440, 820, ""})
	step(&s, Cmd_Cancel_Spacing{})

	// 4. Attach a single-line stroke label to Part 0 ("AB1") and select Part 0 for Inspector preview
	step(&s, Cmd_Add_Label{parent_id = 3, text_height_mm = 10.0, anchor = .Free})
	step(&s, Cmd_Select_Flat{3, false})

	// 4b. Verify Outliner section collapse toggles (leaves both expanded for PNG render)
	step(&s, Cmd_Toggle_Outliner_Section{section = .Design_Space})
	step(&s, Cmd_Toggle_Outliner_Section{section = .Design_Space})
	step(&s, Cmd_Toggle_Outliner_Section{section = .Vector_Space})
	step(&s, Cmd_Toggle_Outliner_Section{section = .Vector_Space})

	// 5. Export single-file multi-color SVG + DXF and render 4-pane workspace PNG
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "vector_space_v2.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "vector_space_v2.dxf"})
	cli(&s, "copy_sheet_svg vector_space_v2.svg")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "vector_selection.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "vector_selection.dxf", selection_only = true})
	cli(&s, "copy_selection_svg vector_selection.svg")
	step(&s, Cmd_Set_Camera{38, 30, 540})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {0, 0}, wheel_delta = -5})
	step(&s, Cmd_Render_PNG{"vector_space_4pane.png", 1440, 820, ""})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {100, -50}, wheel_delta = 18})
	cli(&s, "eagle arrange")
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Render_PNG{"eagle_arrange.png", 1440, 820, ""})
	cli(&s, "eagle cancel")
	cli(&s, "eagle arrange")
	cli(&s, "eagle_release 850 320")
	cli(&s, "eagle design")
	cli(&s, "eagle cancel")
	cli(&s, "eagle design")
	cli(&s, "eagle_release 420 340")
}

@(test)
integration_vector_align_pattern :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/vector_align_pattern") { return }
	defer scenario_end(&s, ".build/state_align_pattern.json", 14, 3, 23, false)

	// Exercises: pattern_flats (1D linear & 2D rectangular), align_flats (left/right/top/bottom/center_h/center_v),
	// Undo/Redo, SVG/DXF export, and 4-pane PNG render.

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 1. Select Part 0 (id=3) and create a 2x2 rectangular pattern (2 new rows x 2 cols)
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Pattern_Selected_Flats{count_1 = 2, step_1_mm = {140, 0}, count_2 = 2, step_2_mm = {0, 110}, alternate_flip = false})

	// 2. Select Part 2 (id=4) and place it offset, then align with one patterned part using center_v and top
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {60, 35}})
	step(&s, Cmd_Select_Flat{5, true})
	step(&s, Cmd_Align_Selected_Flats{mode = .Center_V})
	step(&s, Cmd_Align_Selected_Flats{mode = .Top})

	// 3. Verify Undo/Redo on align
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})

	// 4. Export SVG, DXF, and render 4-pane PNG
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "align_pattern.svg"})
	// The golden includes the export path in the status bar.
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = `.build\out\align_pattern.dxf`})
	step(&s, Cmd_Reset_Camera{})
	step(&s, Cmd_Set_Camera{38, 30, 540})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {-320, 40}, wheel_delta = -1})
	step(&s, Cmd_Render_PNG{"align_pattern.png", 1440, 820, "tests/golden/align_pattern.png"})

	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 180})
	step(&s, Cmd_Pattern_Selected_Flats{count_1 = 3, step_1_mm = {140, 0}, count_2 = 2, step_2_mm = {0, 110}, alternate_flip = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
}

@(test)
integration_fusion_import :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/fusion_import") { return }
	defer scenario_end(&s, ".build/state_fusion.json", 5, 8, 44, true)

	// Exercises: Component tree recursive selection (select_node), qty deduplication,
	// sheet-metal dual body, non-lay-flattable prompt & skip_non_flat proceed,
	// CUT + ENGRAVE (compound evenodd) + SCORE (deduplicated) export, Flip Side,
	// and persistent Component.entityToken diff across rename + reparent (Moved).

	// 1. Load Fusion assembly v1 (SubAsm:1 -> Panel_Engraved:1, Rib:1, Rib:2; BentBracket:1; BevelBlock:1)
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	step(&s, Cmd_Render_PNG{"fusion_initial.png", 1440, 820, ""})
	step(&s, Cmd_Frame_Selection{all_geometry = true})
	step(&s, Cmd_Frame_Selection{})
	step(&s, Cmd_Render_PNG{"fusion_fit.png", 1440, 820, ""})
	step(&s, Cmd_Reset_Camera{})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"fusion_scores.png", 1440, 820, ""})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Render_PNG{"fusion_selection.png", 1440, 820, ""})
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Frame_Selection{arrange = true})

	// 2. Select SubAsm:1 (node 0) and Send Flat -> lays flat Panel_Engraved (qty=1) & Rib (qty=2), hides all 3 in 3D
	step(&s, Cmd_Select_Node{node_idx = 0})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 3. Select BentBracket (body 3) + BevelBlock (body 4) -> triggers non-flat prompt, then proceed with valid
	step(&s, Cmd_Select_Part{3, false})
	step(&s, Cmd_Select_Part{4, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Send_Flat{skip_non_flat = true})

	// 4. Flip Front/Back on Panel_Engraved (item 3) and flip back, then export multi-layer SVG + DXF
	step(&s, Cmd_Flip_Flat_Side{item_id = 3})
	step(&s, Cmd_Flip_Flat_Side{item_id = 3})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "fusion_v1.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "fusion_v1.dxf"})
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .BOM})
	step(&s, Cmd_Select_Component{2})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"parts_list_off_sheet.png", 1440, 820, ""})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-450, 30}})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 60}})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"parts_list.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Clear_Selection{})

	// 5. Reload Fusion assembly v2 (Panel_Engraved renamed + moved out of SubAsm -> Moved; Rib wider + Rib:2 hidden -> Modified)
	step(&s, Cmd_Load_Sample{"fusion_v2"})
	step(&s, Cmd_Set_Diff_Mode{mode = .Changes_Only})
	step(&s, Cmd_Render_PNG{"review_tree.png", 1440, 820, ""})
	step(&s, Cmd_Reject_Changes{node = 1, change = 1})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Review_Branch{node = 1})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Set_Diff_Mode{mode = .Overlay})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"fusion_diff.png", 1440, 820, ""})
}

@(test)
integration_marking_occurrences :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	b: BRP0_Builder
	brep_builder_init(&b)
	brep_append_plate_body(&b,"Copy",{},100,60,3,10,{},4)
	second := b.nodes[0]
	second.display_body_id = brep_append_plate_geom_only(&b,"Copy:2",{0,80,0},100,60,3,10,{},4,0,1,BRP0_BODY_FLAG_SOLID)
	append(&b.nodes,second)
	b.components[0].visible_qty = 2
	b.components[0].score_body_start = brep_append_score_ribbon_body(&b,"Score",{-10,30,3},{110,30,3},-0.1,0)
	b.components[0].score_body_count = 1
	snap, err := snapshot_create_from_bytes(brep_builder_serialize(&b,context.temp_allocator),1,"copies")
	if !testing.expect(t,err == .None && snap != nil) { return }
	defer snapshot_destroy(snap,context.allocator)
	// One score per occurrence, split around the through-hole and clipped at both ends.
	if !testing.expect_value(t,snap.marking_count,u32(8)) { return }
	x := [4]f32{0,40,60,100}
	for v,i in snap.edge_verts[len(snap.edge_verts)-8:] {
		testing.expect(t,v.flags == 0x80000000 | u32(i/4))
		testing.expect(t,math.abs(v.pos.x-x[i%4]) < 0.01)
		testing.expect(t,v.pos.y == 30+80*f32(i/4))
	}
}

@(test)
integration_engraving_fill :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rect :: proc(edges: ^[dynamic]Stroke_Edge, x0,y0,x1,y1: f64) {
		append(edges,Stroke_Edge{{x0,y0},{x1,y0}},Stroke_Edge{{x1,y0},{x1,y1}},
		       Stroke_Edge{{x1,y1},{x0,y1}},Stroke_Edge{{x0,y1},{x0,y0}})
	}
	area :: proc(verts: []Marking_Vertex) -> f64 {
		sum: f64
		for i := 0; i < len(verts); i += 3 {
			a,b,c := verts[i].p,verts[i+1].p,verts[i+2].p
			sum += length64(cross64(b-a,c-a))/2
		}
		return sum
	}
	patch := Fold_Patch{basis={u={1,0,0},v={0,1,0},n={0,0,1}}}
	cuts := make([dynamic]Stroke_Edge,context.temp_allocator)
	art := make([dynamic]Stroke_Edge,context.temp_allocator)
	fill := make([dynamic]Marking_Vertex,context.temp_allocator)
	rect(&cuts,0,0,20,20)
	rect(&cuts,2,2,4,4)
	rect(&art,-1,-1,21,21)
	rect(&art,5,5,15,15)
	rect(&art,8,8,12,12)
	marking_fill(&fill,patch,cuts[:],art[:])
	testing.expect(t,abs(area(fill[:])-(400-4-100+16)) < 1e-8)
	// A diagonal exits the outside edge between vertex rows.
	clear(&fill)
	clear(&art)
	resize(&cuts,4)
	append(&art,Stroke_Edge{{-5,0},{25,20}},Stroke_Edge{{25,20},{-5,20}},Stroke_Edge{{-5,20},{-5,0}})
	marking_fill(&fill,patch,cuts[:],art[:])
	testing.expectf(t,abs(area(fill[:])-200) < 1e-8,"clipped triangle area %v",area(fill[:]))
}

@(test)
integration_flat_artwork :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/flat_artwork") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	step(&s,Cmd_Load_Sample{"fusion_v1"})
	snap := app_get_snapshot(&s.app)
	vs := &s.app.vector_space
	// Pick a face on the second occurrence before the component has a placement.
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	testing.expect(t,s.app.flat_face_select_active && s.app.flat_face_from_design)
	body := snap.model.bodies[2]
	owner := snap.model.bodies[1]
	ca := snap.comp_analysis[body.component_idx]
	front := body.face_start+(ca.default_front_face-owner.face_start)
	back := body.face_start+(ca.default_back_face-owner.face_start)
	before := len(vs.items)
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,front})
	testing.expect_value(t,len(vs.items),before+1)
	testing.expect(t,vs.items[before].flipped_side && vs.items[before].source_face_id == ca.default_front_face)
	step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
	testing.expect_value(t,len(vs.items),before)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,back})
	step(&s,Cmd_Stop_Flat_Face_Select{})
	step(&s,Cmd_Clear_Selection{})
	part := vs.items[before]
	testing.expect(t,!part.flipped_side && part.source_face_id == ca.default_back_face)
	step(&s,Cmd_Set_Flat_Transform{part.id,{30,30},0})
	step(&s,Cmd_Draw{action=.Tool,tool=.Line})
	step(&s,Cmd_Draw{action=.Mode,mode=3})
	step(&s,Cmd_Draw{action=.Point,p={20,45},free=true})
	step(&s,Cmd_Draw{action=.Point,p={155,45},free=true})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Draw{action=.Layer,layer=.Engrave})
	step(&s,Cmd_Draw{action=.Tool,tool=.Circle})
	step(&s,Cmd_Draw{action=.Point,p={90,55},free=true})
	step(&s,Cmd_Draw{action=.Point,p={97,55},free=true})
	rp := Render_Scene_Params{has_design_rect=true}
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,rp.score_fill_count > 0 && rp.score_fill_count%3 == 0)
	scores,engraves: [3]int
	for v in rp.score_vertices {
		bid := v.flags & 0x7fffffff
		if !testing.expect(t,bid == 1 || bid == 2) { return }
		if v.edge_id == SCORE_3D { scores[bid] += 1 }
		if v.edge_id == ENGRAVE_3D { engraves[bid] += 1 }
		testing.expect(t,v.pos.x >= -0.001 && v.pos.x <= 110.001)
		testing.expect(t,abs(v.pos.z-12) < 0.001)
	}
	testing.expect(t,scores[1] == 2 && scores[2] == 2 && engraves[1] > 6 && engraves[1] == engraves[2])
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Select_Part{2,true})
	step(&s,Cmd_Isolate_Selection{})
	step(&s,Cmd_Set_Camera{-90,72,400})
	step(&s,Cmd_Frame_Selection{})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Set_Camera{-90,72,420})
	step(&s,Cmd_Render_PNG{"flat.png",1440,860,""})
	step(&s,Cmd_Select_Flat{part.id,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,front})
	step(&s,Cmd_Stop_Flat_Face_Select{})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Send_Flat{})
	testing.expect(t,vs.items[before].flipped_side)
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) > 0)
	for v in rp.score_vertices { testing.expect(t,abs(v.pos.z) < 0.001) }
}

@(test)
integration_arrange_score_surface :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Two sloping front triangles share a diagonal. A separate back skin
	// must not receive a second copy of the same line.
	mesh: [9]BRP0_Mesh_Vertex
	for p,i in ([9]Vec3{{0,0,0},{10,0,2},{0,10,0},{0,10,0},{10,0,2},{10,10,2},
	                   {0,0,-3},{10,0,-1},{0,10,-3}}) {
		mesh[i] = {pos=p,normal={0,0,i < 6 ? 1 : -1}}
	}
	j: Score_Job
	j.vertices = make([dynamic]Edge_Vertex,context.allocator)
	defer delete(j.vertices)
	j.parts = make([dynamic]Score_Part,context.temp_allocator)
	j.curves = make([dynamic]Draw_Curve,context.temp_allocator)
	append(&j.parts,Score_Part{body=3,group=7,box={{0,0},{10,10}},
	        basis={u={1,0,0},v={0,1,0},n={0,0,1}},surface={mesh=mesh[:]}})
	append(&j.curves,Draw_Curve{kind=.Line,layer=.Score,a={-2,5},b={12,5}})
	lane_run_inline(score_worker,&j)
	if !testing.expect_value(t,len(j.vertices),4) { return }
	expected := [4]f32{0,5,5,10}
	for v,i in j.vertices {
		testing.expect(t,v.edge_id == SCORE_3D && v.flags == 0x80000003)
		testing.expect(t,abs(v.pos.x-expected[i]) < 1e-5 && abs(v.pos.z-v.pos.x/5) < 1e-5)
	}
	j.curves[0] = {kind=.Line,layer=.Score,group=7,a={-3,0},b={3,0}}
	j.parts[0].pos = {150,200}
	lane_run_inline(score_worker,&j)
	testing.expect_value(t,len(j.vertices),4)
	j.curves[0].group = 8
	lane_run_inline(score_worker,&j)
	testing.expect_value(t,len(j.vertices),0)
	j.curves[0].group = 7
	j.parts[0].surface.reverse_normal = true
	lane_run_inline(score_worker,&j)
	testing.expect_value(t,len(j.vertices),2)
	for v in j.vertices { testing.expect(t,abs(v.pos.z-v.pos.x/5+3) < 1e-5) }
}

@(test)
integration_meshless_flat_wall :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Oppositely parameterized spline edges on the two skins of a Fusion flat.
	components := [?]BRP0_Component{{flags = BRP0_COMP_FLAG_SHEET_METAL}}
	bodies := [?]BRP0_Body{{flags = BRP0_BODY_FLAG_SOLID | BRP0_BODY_FLAG_FLAT_ONLY, face_count = 3}}
	faces := [?]BRP0_Face{
		{normal = {0,0,-1}, area = 100, loop_count = 1},
		{normal = {0,0,1}, origin = {0,0,3}, area = 100, loop_count = 1},
		{surface_type = u32(Surface_Type.Nurbs), area = 31, loop_count = 1},
	}
	loops := [?]BRP0_Loop{{is_outer = 1, coedge_count = 4}}
	coedges := [?]BRP0_CoEdge{{edge_id = 0},{edge_id = 1},{edge_id = 2},{edge_id = 3}}
	edges := [?]BRP0_Edge{
		{p0 = {0,0,3}, p1 = {0,0,0}},
		{curve_type = u32(Curve_Type.Nurbs), nurbs_degree = 2, nurbs_ctrl_count = 3, nurbs_knot_count = 6},
		{p0 = {10,0,0}, p1 = {10,0,3}},
		{curve_type = u32(Curve_Type.Nurbs), nurbs_degree = 2, nurbs_ctrl_start = 3, nurbs_ctrl_count = 3, nurbs_knot_count = 6},
	}
	ctrls := [?]BRP0_Nurbs_Ctrl{
		{{0,0,0},1}, {{5,2,0},1}, {{10,0,0},1},
		{{10,0,3},1}, {{5,2,3},1}, {{0,0,3},1},
	}
	knots := [?]f64{0,0,0,1,1,1}
	m := BRP0_Model{components = components[:], bodies = bodies[:], faces = faces[:], loops = loops[:],
	                coedges = coedges[:], edges = edges[:], nurbs_ctrls = ctrls[:], nurbs_knots = knots[:]}
	testing.expect(t,brep_analyze_component(&m,0).lay_flattable)
	faces[2].surface_type = u32(Surface_Type.Other)
	testing.expect(t,brep_analyze_component(&m,0).lay_flattable)
	ctrls[4].pos.y += 1
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
	ctrls[4].pos.y -= 1
	edges[2].p1.x += 1
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
	edges[2].p1.x -= 1
	bodies[0].flags = BRP0_BODY_FLAG_SOLID
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
}

@(test)
integration_multiple_bends :: proc(t: ^testing.T) {
	// A 60 mm strip turns down, then either reverses or turns around
	// the perpendicular edge of the middle panel. All seams share edge IDs.
	panel :: proc(b: ^BRP0_Builder, p,w,l,n: Vec3_f64) {
		id := u32(len(b.faces))
		joint_sample_loop(b,[]Vec3_f64{p,p+w,p+w+l,p+l},n)
		b.faces[id].mesh_index_start = u32(len(b.mesh_indices))
		brep_add_quad_mesh(b,p,p+w,p+w+l,p+l,n,id,0)
		b.faces[id].mesh_index_count = 6
	}
	bend :: proc(b: ^BRP0_Builder, center,w,u,v,flat,width,travel: Vec3_f64, radius: f64) {
		id := u32(len(b.faces))
		p,q := center+u*radius,center+v*radius
		n := cross64(u,v)
		joint_sample_loop(b,[]Vec3_f64{p,p+w,q+w,q},n)
		f := &b.faces[id]
		f.surface_type = u32(Surface_Type.Cylinder)
		f.origin = center
		f.mesh_index_start = u32(len(b.mesh_indices))
		first := b.loops[f.loop_start].coedge_start
		for j in ([2]u32{1,3}) {
			co := &b.coedges[first+j]
			co.is_opposed_to_edge = j == 3 ? 1 : 0
			b.edges[co.edge_id] = {curve_type=u32(Curve_Type.Arc),p0=j == 1 ? center+w : center,
			                       p1=n,p2=u,radius=radius,end_angle=math.PI/2}
		}
		prev := p
		for i in 1 ..= 64 {
			a := math.PI*f64(i)/128
			radial := u*math.cos(a)+v*math.sin(a)
			next := center+radial*radius
			brep_add_quad_mesh(b,prev,prev+w,next+w,next,radius == 12 ? radial : -radial,id,0)
			prev = next
		}
		f.mesh_index_count = 64*6
		append(&b.bends,Bend_Record{kind=.Cylinder,a=center,b=n,value=12},
		       Bend_Record{kind=.Cylinder,a=center,b=n,value=10},
		       Bend_Record{kind=.Extent,a=flat,b=flat+width},
		       Bend_Record{kind=.Extent,a=flat+travel+width,b=flat+travel},
		       Bend_Record{kind=radius == 12 ? .Bend_Down : .Bend_Up,
		                   a=flat+travel/2,b=flat+width+travel/2,value=math.PI/2})
	}
	for turn in ([2]bool{false,true}) {
		defer free_all(context.temp_allocator)
		b: BRP0_Builder
		brep_builder_init(&b)
		name,n := brep_builder_add_string(&b,"Double bend")
		append(&b.components,BRP0_Component{name_offset=name,name_len=n,token_offset=name,token_len=n,
		       flags=BRP0_COMP_FLAG_LEAF|BRP0_COMP_FLAG_SHEET_METAL,flat_body_id=1,visible_qty=1,score_body_start=2,score_body_count=1})
		append(&b.nodes,BRP0_Node{name_offset=name,name_len=n,parent_node=max(u32),flags=BRP0_NODE_FLAG_LEAF})
		append(&b.bodies,BRP0_Body{flags=BRP0_BODY_FLAG_SOLID|BRP0_BODY_FLAG_SHEET_METAL,
		       bbox_min={0,0,-52},bbox_max={72,62,0}})
		x,y,z := Vec3_f64{1,0,0},Vec3_f64{0,1,0},Vec3_f64{0,0,1}
		a := 11*math.PI/2
		append(&b.bends,Bend_Record{kind=.Top_Frame,b=z,u=x})
		panel(&b,{},60*x,20*y,z)
		bend(&b,{0,20,-12},60*x,z,y,20*y,60*x,a*y,12)
		panel(&b,{0,32,-12},60*x,-30*z,y)
		length := 70+2*a
		outer := []Vec3_f64{{0,0,0},{60,0,0},{60,length,0},{0,length,0}}
		end := Vec3_f64{15,length-3,0}
		expected := Vec3_f64{15,59,-52}
		if turn {
			bend(&b,{60,20,-12},-30*z,y,x,{60,20+a,0},30*y,a*x,12)
			panel(&b,{72,20,-12},-30*z,-20*y,x)
			outer = []Vec3_f64{{0,0,0},{60,0,0},{60,20+a,0},{80+a,20+a,0},{80+a,50+a,0},{0,50+a,0}}
			end,expected = {77+a,35+a,0},{72,3,-27}
		} else {
			bend(&b,{0,42,-42},60*x,-y,-z,{0,50+a,0},60*x,a*y,10)
			panel(&b,{0,42,-52},60*x,20*y,z)
		}
		b.bodies[0].face_count = 5
		append(&b.bodies,BRP0_Body{body_id=1,face_start=5,flags=BRP0_BODY_FLAG_FLAT_ONLY|BRP0_BODY_FLAG_SOLID,
		       node_idx=max(u32),bbox_min={0,0,-2},bbox_max={100,length,0}})
		joint_sample_loop(&b,outer,z)
		joint_sample_cap(&b,outer,-2*z,-z,true,false)
		joint_sample_sides(&b,outer,-2*z)
		h := -ENGRAVE_DEPTH_MM
		right := turn ? f64(90) : 52
		joint_sample_loop(&b,[]Vec3_f64{{24,6,h},{right,6,h},{right,length-6,h},{24,length-6,h}},z)
		joint_sample_loop(&b,[]Vec3_f64{{31,12,h},{31,46,h},{45,46,h},{45,12,h}},z,true)
		b.bodies[1].face_count = u32(len(b.faces))-5
		_ = brep_append_score_ribbon_body(&b,"Score",turn ? Vec3_f64{2,15,0} : Vec3_f64{8,3,0},end,-0.1,0)
		raw := brep_builder_serialize(&b,context.temp_allocator)
		snap,err := snapshot_create_from_bytes(raw,1,"double")
		if !testing.expect(t,err == .None && snap != nil) { return }
		defer snapshot_destroy(snap,context.allocator)
		if !testing.expectf(t,snap.comp_analysis[0].bend_registered && snap.fill_count > 30,
		                   "perpendicular=%v analysis=%v fill=%d",turn,snap.comp_analysis[0],snap.fill_count) { return }
		found := false
		for v in snap.edge_verts[len(snap.edge_verts)-int(snap.marking_count):] {
			pos := Vec3_f64{f64(v.pos.x),f64(v.pos.y),f64(v.pos.z)}
			if v.edge_id == SCORE_3D && length64(pos-expected) < 1e-4 { found = true }
		}
		testing.expect(t,found,"score reaches the final panel")
		// Reflect the occurrence across X. The front side and all asymmetric
		// stroke and fill locations must travel with the reflected component.
		mirror := snap.model
		mirror.bodies = make([]BRP0_Body,2,context.temp_allocator)
		mirror.faces = make([]BRP0_Face,10,context.temp_allocator)
		mirror.bodies[0],mirror.bodies[1] = snap.model.bodies[0],snap.model.bodies[0]
		mirror.bodies[1].face_start = 5
		for face,i in snap.model.faces[:5] {
			mirror.faces[i] = face
			copy_face := face
			copy_face.origin.x = 120-face.origin.x
			copy_face.normal.x *= -1
			copy_face.u_axis.x *= -1
			mirror.faces[5+i] = copy_face
		}
		frame, valid := marking_frame(&mirror,0,1)
		testing.expect(t,valid && length64(marking_transform(frame,expected)-Vec3_f64{120-expected.x,expected.y,expected.z}) < 1e-8)
		// A shifted centerline must not produce a partial map.
		b.bends[5].a.y += 1
		b.bends[5].b.y += 1
		mismatch := snap.model
		mismatch.bends = b.bends[:]
		testing.expect(t,len(fold_bands(&mismatch,0)) == 0)
		if !turn {
			s: Scenario
			if !scenario_begin(&s,t,".build/out/double_bend") { return }
			defer scenario_end(&s,".build/state_double_bend.json",2,3,len(b.faces),false)
			step(&s,Cmd_Ingest_Buffer{raw,"Double bend"})
			step(&s,Cmd_Set_Camera{58,34,230})
			step(&s,Cmd_Render_PNG{"double.png",1400,800,""})
		}
	}
}

@(test)
integration_bend_flange :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The native pattern lies in YZ, while the companion starts in XY.
	angle := f64(math.PI/2)
	allowance := 11*angle
	total := 5+allowance+7
	o := Vec3_f64{42,23,17}
	w := Vec3_f64{0,30,0}
	l := Vec3_f64{0,0,total}
	s := o+Vec3_f64{0,0,5}
	e := o+Vec3_f64{0,0,5+allowance}
	mid := (s+e)/2
	records := []Bend_Record{
		{kind=.Top_Frame,a=o,b={1,0,0},u={0,1,0}},
		{kind=.Outline,a=o,b=o+w},{kind=.Outline,a=o+w,b=o+w+l},
		{kind=.Outline,a=o+l,b=o+w+l},{kind=.Outline,a=o,b=o+l},
		{kind=.Bend_Up,a=mid+w,b=mid,value=angle},
		{kind=.Extent,a=s,b=s+w},{kind=.Extent,a=e+w,b=e},
		{kind=.Cylinder,a={0,5,0},b={1,0,0},value=12},
		{kind=.Cylinder,a={0,5,0},b={-1,0,0},value=10},
	}
	builder: BRP0_Builder
	brep_builder_init(&builder)
	append(&builder.bodies,BRP0_Body{})
	skins: [2]Single_Bend
	for &b,i in skins {
		r := 12-2*f64(i)
		b = {start={0,0,r},along={0,1,0},across={1,0,0},radial={0,0,r},
		     width=30,straight=5,developed=total-5,angle=angle}
		y := 5+r
		joint_sample_loop(&builder,[]Vec3_f64{{0,y,0},{30,y,0},{30,y,-7},{0,y,-7}},{0,1,0})
	}
	m := BRP0_Model{bends=records,faces=builder.faces[:],loops=builder.loops[:],
	                edges=builder.edges[:],coedges=builder.coedges[:]}
	missing := skins
	testing.expect(t,!fold_register(&m,0,&missing,m.faces[:1]))
	if !testing.expect(t,fold_register(&m,0,&skins,m.faces)) { return }
	for b,i in skins {
		basis := Planar_Basis{origin=b.start,u=b.across,v=b.along,n={0,0,1}}
		end, ok := fold_point(b,basis,{13,total})
		testing.expect(t,ok && length64(end-Vec3_f64{13,17-2*f64(i),-7}) < 1e-8)
		verts := make([dynamic]Marking_Vertex,context.temp_allocator)
		marking_span(&verts,basis,b,{13,total},{13,1},0)
		testing.expect(t,len(verts) > 6 && length64(verts[0].p-end) < 1e-8 && abs(verts[1].p.z) < 1e-8)
	}
}

@(test)
integration_3d_markings :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/markings") { return }
	defer scenario_end(&s,".build/state_markings.json",2,3,18,false)
	defer free_all(context.temp_allocator)
	raw, err := os.read_entire_file("tests/golden/layflat_valid.brp0",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	m, load_err := brep_load_from_bytes(raw)
	if !testing.expect(t,load_err == .None) { return }
	b: BRP0_Builder
	brep_builder_init(&b)
	name, n := brep_builder_add_string(&b,"Component124")
	append(&b.components,BRP0_Component{name_offset=name,name_len=n,token_offset=name,token_len=n,
		flags=BRP0_COMP_FLAG_LEAF|BRP0_COMP_FLAG_SHEET_METAL,flat_body_id=1,visible_qty=1,score_body_start=2,score_body_count=1})
	append(&b.nodes,BRP0_Node{name_offset=name,name_len=n,parent_node=max(u32),flags=BRP0_NODE_FLAG_LEAF})
	edges := make([]u32,len(m.edges),context.temp_allocator)
	verts := make([]u32,len(m.mesh_verts),context.temp_allocator)
	_ = brep_copy_branch_body(&b,&m,140,0,0,edges,verts)
	_ = brep_copy_branch_body(&b,&m,585,0,max(u32),edges,verts)
	// A recessed rectangle and diagonal score cross the tangent on the outer skin.
	start := Vec3_f64{0,-83.12816,121.56153}
	along, _ := normalize64(Vec3_f64{0,-112.58222,103.65965}-start)
	axis := Vec3_f64{1,0,0}
	normal := cross64(along,axis)
	p := start + along*12 - normal*ENGRAVE_DEPTH_MM
	joint_sample_loop(&b,[]Vec3_f64{p,p+along*70,p+along*70+axis*40,p+axis*40},normal)
	b.bodies[1].face_count += 1
	_ = brep_append_score_ribbon_body(&b,"Score",start-axis*60+along*5,start-axis*10+along*100,-0.001,0)
	// Mirror the Fusion trailer on this real folded body. Wire order is arbitrary.
	lo,hi := 34.46764,104.05025
	first := start-axis*70
	width := axis*140
	last := first+along*hi
	append(&b.bends,Bend_Record{kind=.Top_Frame,a=start,b=normal,u=axis},
	       Bend_Record{kind=.Outline,a=first,b=first+width},
	       Bend_Record{kind=.Outline,a=first+width,b=last+width},
	       Bend_Record{kind=.Outline,a=last,b=last+width},
	       Bend_Record{kind=.Outline,a=first,b=last},
	       Bend_Record{kind=.Extent,a=last+width,b=last},
	       Bend_Record{kind=.Extent,a=first+along*lo,b=first+along*lo+width},
	       Bend_Record{kind=.Bend_Down,a=first+along*((lo+hi)/2),b=first+along*((lo+hi)/2)+width,value=2.17395621631557})
	for f in b.faces[:10] {
		if Surface_Type(f.surface_type) != .Cylinder { continue }
		radius := len(b.bends) == 8 ? 33.68736504554 : 30.68736504554
		append(&b.bends,Bend_Record{kind=.Cylinder,a=f.origin,b=f.normal,value=radius})
	}
	payload := brep_builder_serialize(&b,context.temp_allocator)
	model, decoded := brep_load_from_bytes(payload)
	if !testing.expect(t,decoded == .None && len(model.bends) == 10) { return }
	analysis := brep_analyze_component(&model,0)
	for flip in ([2]bool{false,true}) {
		fold, valid := fold_single_bend(&model,0,analysis,flip)
		testing.expect(t,valid && fold.registered && abs(fold.developed-(hi-lo)) < 1e-6)
	}
	model.bends[7].value += 0.1
	fallback, usable := fold_single_bend(&model,0,analysis,false)
	testing.expect(t,usable && !fallback.registered)
	model.bends[7].value = b.bends[7].value
	model.bends[0].component_idx = 1
	_, bad_index := brep_load_from_bytes(payload)
	testing.expect(t,bad_index == .Invalid_Topology_Index)
	model.bends[0].component_idx = 0
	stored := cast(^[2]u32)&payload[len(payload)-10*size_of(Bend_Record)-8]
	stored[1] += 1
	_, bad_count := brep_load_from_bytes(payload)
	testing.expect(t,bad_count == .Invalid_Section_Bounds)
	stored[1] -= 1
	stored[0] += 1
	_, bad_tag := brep_load_from_bytes(payload)
	testing.expect(t,bad_tag == .Unsupported_Version)
	stored[0] = BND1_MAGIC
	_, truncated := brep_load_from_bytes(payload[:len(payload)-1])
	testing.expect(t,truncated == .Invalid_Section_Bounds)
	step(&s,Cmd_Ingest_Buffer{payload,"marked bend"})
	snap := app_get_snapshot(&s.app)
	if !testing.expect(t,snap != nil && snap.marking_count > 40) { return }
	testing.expect(t,snap.comp_analysis[0].bend_registered)
	scores, engravings := 0,0
	for v in snap.edge_verts[len(snap.edge_verts)-int(snap.marking_count):] {
		testing.expect(t,v.flags == 0x80000000)
		if v.edge_id == pack_rgba8(0,0,0,255) { scores += 1 }
		if v.edge_id == pack_rgba8(80,43,22,255) { engravings += 1 }
	}
	testing.expect(t,scores > 20 && engravings > 40)
	step(&s,Cmd_Set_Camera{-56,18,320})
	step(&s,Cmd_Render_PNG{"bend.png",1280,800,""})
	for key in "VS" {
		app_process_keyboard(&s.app,{key_count=1,keys={0={vk=u32(key)}}})
		_ = app_drain_commands(&s.app)
	}
	testing.expect(t,s.app.hide_markings && !s.app.visual_mode)
	step(&s,Cmd_Render_PNG{"hidden.png",1280,800,""})
	cli(&s,"toggle_markings")
	testing.expect(t,!s.app.hide_markings && app_get_snapshot(&s.app) == snap)
	step(&s,Cmd_Set_Camera{90,-10,320})
	step(&s,Cmd_Render_PNG{"inside.png",1280,800,""})
	// Inspect the design viewport only. The opposite skin must occlude both strokes.
	for file,i in ([3]string{"bend.png","hidden.png","inside.png"}) {
		data, read_err := os.read_entire_file(fmt.tprintf(".build/out/markings/%s",file),context.temp_allocator)
		if !testing.expect(t,read_err == nil) { return }
		w,h,channels: c.int
		image := stbi.load_from_memory(raw_data(data),c.int(len(data)),&w,&h,&channels,4)
		if !testing.expect(t,image != nil) { return }
		defer stbi.image_free(image)
		black, brown := 0,0
		for y in int(h)/4 ..< 3*int(h)/4 {
			for x in int(w)/6 ..< int(w)/2 {
				k := (y*int(w)+x)*4
				r,g,b := int(image[k]),int(image[k+1]),int(image[k+2])
				if r == 0 && g == 0 && b == 0 { black += 1 }
				if r == 80 && g == 43 && b == 22 { brown += 1 }
			}
		}
		testing.expectf(t,i == 0 ? black > 0 && brown > 30 : black+brown == 0,
		                "%s has %d black score pixels and %d dark brown engraving pixels",file,black,brown)
	}
	// A free Arrange line crosses the developed bend in a rotated placement.
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	skins := [2]u32{max(u32),max(u32)}
	for fid in u32(0)..<snap.model.bodies[0].face_count {
		if Surface_Type(snap.model.faces[fid].surface_type) != .Cylinder { continue }
		if back,ok := flat_pick_side(snap,fid); ok { skins[int(back)] = fid }
	}
	if !testing.expect(t,skins[0] != max(u32) && skins[1] != max(u32)) { return }
	for i in 0..<2 {
		step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,skins[i]})
		current := s.app.vector_space.items[len(s.app.vector_space.items)-1]
		testing.expect(t,current.flipped_side == (i == 0))
		ca := snap.comp_analysis[0]
		testing.expect_value(t,current.source_face_id,i == 0 ? ca.default_front_face : ca.default_back_face)
		testing.expect(t,snap.model.faces[current.source_face_id].body_id == 1)
		size := flat_item_local_size_mm(&s.app.vector_space,&current)
		testing.expect(t,abs(max(size.x,size.y)-140) < 0.001 && abs(min(size.x,size.y)-hi) < 0.001)
	}
	step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Send_Flat{})
	vs := &s.app.vector_space
	part := vs.items[len(vs.items)-1]
	step(&s,Cmd_Set_Flat_Transform{part.id,{20,30},37})
	pos,rot := flat_item_world_pose(vs,&vs.items[len(vs.items)-1])
	slot := proj_pool_slot(&vs.proj_pool,part.proj_id)
	if !testing.expect(t,slot >= 0) { return }
	basis := vs.proj_pool.bases[slot]
	step(&s,Cmd_Draw{action=.Tool,tool=.Line})
	step(&s,Cmd_Draw{action=.Mode,mode=3})
	for dist in ([2]f64{5,100}) {
		pt := planar_project_point_ortho(basis,start+axis*22+along*dist)
		step(&s,Cmd_Draw{action=.Point,p=flat_map_point_sheet_mm(pos,rot,vs.proj_pool.bboxes[slot],pt),free=true})
	}
	rp := Render_Scene_Params{has_design_rect=true}
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) > 20)
	for v in rp.score_vertices { testing.expect(t,abs(v.pos.x-22) < 0.001) }
	// Picking the outer cylinder as the support must move the existing score
	// onto the inner radius, including the curved portion beyond the tangent.
	step(&s,Cmd_Set_Flat_Face{part.id,skins[0]})
	score_refresh(&s.app,snap,&rp)
	center := Vec3_f64{0,-112.58222,103.65965}+cross64(axis,along)*33.68736504554
	inner := 0
	for v in rp.score_vertices {
		d := Vec3_f64{0,f64(v.pos.y)-center.y,f64(v.pos.z)-center.z}
		if dot64(d,along) <= 0.01 { continue }
		testing.expect(t,abs(length64(d)-30.68736504554) < 0.001)
		inner += 1
	}
	testing.expect(t,inner > 20)
	step(&s,Cmd_Undo{})
	id := vs.items[len(vs.items)-1].id
	step(&s,Cmd_Set_Flat_Transform{id,{1000,1000},0})
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) == 0)
	step(&s,Cmd_Undo{})
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) > 20)
	step(&s,Cmd_Undo{})
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) == 0)
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Undo{})
}

@(test)
integration_single_bend :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	raw, err := os.read_entire_file("tests/golden/layflat_valid.brp0", context.temp_allocator)
	if !testing.expect(t, err == nil) { return }
	m, load_err := brep_load_from_bytes(raw)
	if !testing.expect(t, load_err == .None && len(m.bodies) > 585) { return }
	ci := int(m.bodies[140].component_idx)
	testing.expect(t, brep_component_name(&m, ci) == "Component124")
	ca := brep_analyze_component(&m, ci)
	_, flat_ok := fold_single_bend(&m, 585, ca, false)
	testing.expect(t, !flat_ok)
	bad := ca
	bad.default_back_face = ca.default_front_face
	_, same_side := fold_single_bend(&m, 140, bad, false)
	testing.expect(t, !same_side)

	for flip in ([2]bool{false, true}) {
		proj, perr := project_component_flat(&m, ci, ca, flip, context.temp_allocator)
		if !testing.expect(t, perr == .None) { return }
		b, ok := fold_single_bend(&m, 140, ca, flip)
		if !testing.expect(t, ok, "register folded and flat skins") { return }
		testing.expect(t, math.abs(b.width-140) < 1e-4 && math.abs(b.straight-34.46764) < 1e-4)
		testing.expect(t, math.abs(b.developed-69.58261) < 1e-4 && math.abs(b.angle-2.1739562163) < 1e-8)

		// Independent landmarks from the flat and folded end edges, in assembly mm.
		outer := proj.basis.n.z > 0
		start := Vec3_f64{0,-81.57002,118.99790}
		seam := Vec3_f64{0,-111.02407,101.09603}
		end := Vec3_f64{0,-107.64096,46.87100}
		radius := 30.68736504554
		if outer {
			start = {0,-83.12816,121.56153}
			seam = {0,-112.58222,103.65965}
			end = {0,-108.86837,44.13358}
			radius += 3
		}
		along, _ := normalize64(seam-start)
		axis := Vec3_f64{1,0,0}
		center := seam + cross64(axis, along)*radius
		sample := proc(t: ^testing.T, b: Single_Bend, basis: Planar_Basis, seam, along, center: Vec3_f64, radius, x, y: f64) -> Vec3_f64 {
			flat := seam + along*y + Vec3_f64{x,0,0}
			p, valid := fold_point(b, basis, planar_project_point_ortho(basis, flat))
			testing.expect(t, valid && math.abs(p.x-x) < 1e-4)
			if y <= 0 {
				testing.expect(t, length64(p-flat) < 1e-4)
			} else {
				d := p-center
				d.x = 0
				testing.expect(t, math.abs(length64(d)-radius) < 1e-4)
				testing.expect(t, math.abs(dot64(d,along)-radius*math.sin(y*b.angle/b.developed)) < 1e-4)
			}
			return p
		}
		// Longitudinal score, including both free ends and the tangent transition.
		for i in 0 ..= 64 {
			y := (b.straight+b.developed)*f64(i)/64-b.straight
			p := sample(t,b,proj.basis,seam,along,center,radius,17,y)
			if i == 64 { testing.expect(t, length64(p-end-axis*17) < 1e-4) }
		}
		left := sample(t,b,proj.basis,seam,along,center,radius,0,-0.0001)
		right := sample(t,b,proj.basis,seam,along,center,radius,0,0.0001)
		testing.expect(t, length64(left-right) < 0.001)
		// Circular score and the four sides of a rectangular engraving.
		corners := [4]Vec2_f64{{-20,-5},{20,-5},{20,5},{-20,5}}
		for i in 0 ..< 64 {
			a := 2*math.PI*f64(i)/64
			sample(t,b,proj.basis,seam,along,center,radius,10*math.cos(a),10*math.sin(a))
			j := i/16
			q := corners[j] + (corners[(j+1)%4]-corners[j])*(f64(i%16)/16)
			sample(t,b,proj.basis,seam,along,center,radius,q.x,q.y)
		}
		_, outside := fold_point(b, proj.basis, planar_project_point_ortho(proj.basis, seam+axis*71))
		testing.expect(t, !outside)
		_, beyond := fold_point(b, proj.basis, planar_project_point_ortho(proj.basis, seam+along*70))
		testing.expect(t, !beyond)
		wrong_side := proj.basis
		wrong_side.origin += proj.basis.n*ca.thickness_mm
		_, wrong := fold_point(b, wrong_side, planar_project_point_ortho(proj.basis, seam))
		testing.expect(t, !wrong)
	}
}

@(test)
integration_layflat_valid :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/layflat_valid") { return }
	defer scenario_end(&s, ".build/state_layflat_valid.json", 81, 586, 6330, false)

	// Exercises: loading real Fusion 360 v2 assembly (92 components, 79 unique leaf parts,
	// 154 nodes, 586 bodies including sheet-metal flat-only companion & 444 score surfaces),
	// selecting all parts, sending all 79 unique parts flat without warnings, and exporting
	// PNG, SVG, and DXF.

	step(&s, Cmd_Load_File{"tests/golden/layflat_valid.brp0"})
	step(&s, Cmd_Select_All_Parts{})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Render_PNG{"layflat_valid.png", 1600, 900, ""})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "layflat_valid.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "layflat_valid.dxf"})
}

@(test)
integration_save_undo :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/save_undo") { return }
	defer scenario_end(&s, ".build/state_save_undo.json", 2, 0, 0, false)

	// Headless Undo/Redo & .plyp Project Persistence Verification
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	step(&s, Cmd_Select_Node{node_idx = 0})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Add_Sheet{size_mm = {304.8, 304.8}})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {35, 20}})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 90})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .Profiler})
	step(&s, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Versions})
	step(&s, Cmd_Save_Project{path = "save_undo.plyp"})
	step(&s, Cmd_Reset_Layout{})
	step(&s, Cmd_Load_Sample{"fusion_v2"})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Load_Project{path = "save_undo.plyp"})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "save_undo.svg"})
	step(&s, Cmd_Render_PNG{"save_undo.png", 1280, 720, ""})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Add_Sheet{size_mm = {100, 200}})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_New_Project{})
}

@(test)
integration_diff_resolve_views :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/diff_resolve_views") { return }
	defer scenario_end(&s, ".build/state_diff_resolve.json", 4, 3, 24, false)

	// Exercises: Unlaid / Hybrid / All view modes, simultaneous 3D + 2D conflict review,
	// Inline conflict resolution (re-link, accept), and SVG/DXF export.

	// 1. Load cabinet_v1 and lay SidePanel_L (0) and BackBrace (2) flat -> TopShelf (1) stays unlaid
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 2. Verify visibility commands (show_all -> isolate_laid -> render PNG -> isolate_unlaid)
	step(&s, Cmd_Show_All{})
	step(&s, Cmd_Isolate_Laid{})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"view_hybrid.png", 1280, 720, ""})
	step(&s, Cmd_Isolate_Unlaid{})
	step(&s, Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)})

	// 3. Reload cabinet_v2 -> triggers Missing_Part (0: BackBrace), Geometry_Changed (1: SidePanel_L), Added_Part (2: MiddleDivider)
	step(&s, Cmd_Load_Sample{"cabinet_v2"})
	step(&s, Cmd_Select_Diff_Change{index = 1})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"diff_conflict_review.png", 1280, 720, ""})

	// The default side pane fits the comparison modes and hides destructive
	// choices until requested. A missing flat must not be bulk-accepted.
	pid, _, found := panel_find_view(s.app.panels, .Diff_Inspector)
	if !testing.expect(t, found) { return }
	ui := &s.app.ui
	box :: proc(ui: ^UI_State, key: string) -> ^UI_Box {
		return ui_box_lookup_or_create(ui, fnv64a_str(key))
	}
	click :: proc(s: ^Scenario, b: ^UI_Box) {
		if !testing.expect(s.t, b.last_frame_index == s.app.ui.frame_index && rect_width(b.rect) > 0) { return }
		p := rect_center(b.rect)
		app_build_ui(&s.app, {viewport_w = 1280, viewport_h = 720, mouse_pos = p, mouse_left = true, mouse_left_dn = true}, nil)
		app_build_ui(&s.app, {viewport_w = 1280, viewport_h = 720, mouse_pos = p, mouse_left_up = true}, nil)
		_ = app_drain_commands(&s.app)
		testing.expect(s.t, verify_invariants(&s.app))
	}
	overlay := box(ui, fmt.tprintf("ds_dm_%d_0", pid))
	changes := box(ui, fmt.tprintf("ds_dm_%d_3", pid))
	testing.expect(t, overlay.rect.y0 == changes.rect.y0 && rect_width(changes.rect) > 0)
	click(&s, changes)
	testing.expect_value(t, s.app.diff.mode, Diff_Mode.Changes_Only)
	click(&s, overlay)
	testing.expect_value(t, s.app.diff.mode, Diff_Mode.Overlay)
	testing.expect(t, box(ui, fmt.tprintf("ds_done_%d", pid)).last_frame_index != ui.frame_index)
	testing.expect(t, box(ui, fmt.tprintf("d_del_%d_1", pid)).last_frame_index != ui.frame_index)
	click(&s, box(ui, fmt.tprintf("d_more_%d_1", pid)))
	testing.expect(t, box(ui, fmt.tprintf("d_del_%d_1", pid)).last_frame_index == ui.frame_index)
	click(&s, box(ui, fmt.tprintf("df_ch_%d_0", pid)))
	testing.expect_value(t, s.app.diff.active_change, 0)
	step(&s, Cmd_Render_PNG{"diff_missing.png", 1280, 720, ""})
	testing.expect(t, box(ui, fmt.tprintf("d_lnk_%d_0", pid)).last_frame_index == ui.frame_index)

	// 4. Guided resolution:
	//    - Re-link Missing_Part #0 (BackBrace) -> body #2 (MiddleDivider), which auto-resolves Added_Part #2 and stages shape diff on #0
	step(&s, Cmd_Resolve_Diff_Relink{change_idx = 0, target_comp_idx = 2, target_body_id = max(u32)})
	step(&s, Cmd_Resolve_Diff_Accept{change_idx = 0})
	//    - Accept Geometry_Changed #1 (SidePanel_L) from its newly focused row.
	step(&s, Cmd_Render_PNG{"diff_remaining.png", 1280, 720, ""})
	testing.expect(t, box(ui, fmt.tprintf("d_del_%d_1", pid)).last_frame_index != ui.frame_index)
	click(&s, box(ui, fmt.tprintf("d_acc_%d_1", pid)))
	testing.expect_value(t, s.app.diff.unresolved_count, 0)
	step(&s, Cmd_Render_PNG{"diff_done.png", 1280, 720, ""})
	testing.expect_value(t, box(ui, fmt.tprintf("ds_done_%d", pid)).label, "Done")
	testing.expect(t, box(ui, fmt.tprintf("df_ch_%d_1", pid)).last_frame_index != ui.frame_index)
	click(&s, box(ui, fmt.tprintf("df_reviewed_%d", pid)))
	testing.expect(t, box(ui, fmt.tprintf("df_ch_%d_1", pid)).last_frame_index == ui.frame_index)
	testing.expect(t, box(ui, fmt.tprintf("d_acc_%d_1", pid)).last_frame_index != ui.frame_index)

	// 5. Export resolved Vector Space and accept clean diff baseline
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "diff_resolved.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "diff_resolved.dxf"})
	step(&s, Cmd_Accept_Diff{})
}

@(test)
integration_mapped_resave :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/resave") { return }
	defer scenario_end(&s,".build/resave.json",2,9,51,false)
	step(&s,Cmd_Load_Sample{"fusion_v1"})
	step(&s,Cmd_Save_Project{path="original.plyp"})
	step(&s,Cmd_Load_Project{path="original.plyp"})
	app := &s.app
	if !testing.expect(t,app.project_view.mapping != nil) { return }
	before := len(app.versions.ids)
	app.headless = false
	for path in ([3]string{"original.plyp","original.plyp","copy.plyp"}) {
		// Losing the ability to create another view must not lose Save As.
		// Windows keeps the original view alive until UnmapViewOfFile.
		if path == "copy.plyp" {
			windows.CloseHandle(app.project_view.mapping)
			app.project_view.mapping = nil
		}
		if !testing.expect(t,app_execute_command(app,Cmd_Save_Project{path=path})) { break }
		worker_pool_wait_idle(&app.pool)
		testing.expect(t,app.async_save.result_ok)
		app_consume_async_save(app)
		testing.expect(t,verify_invariants(app))
	}
	app.headless = true
	step(&s,Cmd_Load_Project{path="copy.plyp"})
	testing.expect_value(t,len(app.versions.ids),before+3)
}

@(test)
integration_compact_drag_projection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for i in 0 ..< 149 {
		p := Vec2_f64{f64(i),0}
		it := draw_item({a=p,b=p+{1,1},layer=.Score},u32(i+1))
		it.in_transform = true
		append(&vs.items,it)
	}
	app.headless,app.gpu_preview,app.vec_transform_active = false,true,true
	app.profiler.recording = true
	ui_begin_frame(&app.ui,{viewport_w=800,viewport_h=600})
	draw_retained_canvas(&app,{0,0,800,600})
	testing.expect_value(t,len(app.vector_cache.artwork.dynamic_slots),149)
	testing.expect_value(t,app.profiler.sample.projection,f64(0))
	testing.expect(t,app.ui.draw_list.count >= 149)
	// A component-local stroke has no free-art hits. The stationary
	// partition must still dispatch instead of clipping on the UI thread.
	app.gpu_preview,app.vec_transform_active = false,false
	for &it in vs.items { it.in_transform = false }
	vs.items[len(vs.items)-1].curve.group = 1
	vs.revision += 1
	app.ui.draw_list.count = 0
	draw_retained_canvas(&app,{0,0,800,600})
	testing.expect(t,app.vector_cache.artwork.awaiting_projection)
	worker_pool_wait_idle(&app.pool)
	app.ui.draw_list.count = 0
	draw_retained_canvas(&app,{0,0,800,600})
	testing.expect(t,!app.vector_cache.artwork.awaiting_projection)
	testing.expect_value(t,app.profiler.sample.projection,f64(0))
	app.profiler.recording,app.headless = false,true
}

@(test)
integration_versioning :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/versioning") { return }
	defer scenario_end(&s, ".build/state_versioning.json", 5, 9, 51, false)

	// Headless Versioning, Pre-Update Checkpoint & Proj_Pool Verification
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	step(&s, Cmd_Select_Node{node_idx = 0})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Create_Version{label = "Initial", trigger = .Manual_Checkpoint})
	step(&s, Cmd_Save_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Load_Sample{"fusion_v2"})
	step(&s, Cmd_Save_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Reject_Update{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Restore_Version{version_id = 3})
	step(&s, Cmd_Load_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Restore_Version{version_id = 3})
	step(&s, Cmd_Save_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Load_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Restore_Version{version_id = 3})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "versioning_test.svg"})
}

@(test)
integration_shift_drawing :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/shift") { return }
	defer scenario_end(&s,".build/shift.json",7,0,0,false)
	app := &s.app
	vs := &app.vector_space
	for d in ([8]Vec2_f64{{10,0},{10,10},{0,10},{-10,10},{-10,0},{-10,-10},{0,-10},{10,-10}}) {
		testing.expect_value(t,draw_lock_delta(d+draw_perp(d)*0.1),d)
	}
	testing.expect_value(t,draw_lock_delta({}),Vec2_f64{})
	cli(&s,"draw qw")
	cli(&s,"draw free 50 50")
	cli(&s,"draw free 90 54 shift")
	expect_curve(&s,0,{50,50},{90,50})
	cli(&s,"draw free 81 61 shift")
	expect_curve(&s,1,{90,50},{80,60})
	cli(&s,"draw qc")
	cli(&s,"draw free 100 100")
	cli(&s,"draw free 102 120 shift")
	testing.expect_value(t,draw_collect(vs)[2].a,Vec2_f64{100,120})
	cli(&s,"draw qa")
	cli(&s,"draw 2")
	cli(&s,"draw free 200 200")
	cli(&s,"draw free 220 201 shift")
	cli(&s,"draw free 203 250 shift")
	expect_curve(&s,3,{220,200},{200,220})
	for tool in ([2]Draw_Tool{.Arc,.Circle}) {
		state := Draw_State{tool=tool,mode=tool == .Arc ? 1 : 3,count=2,p={0,0},q={20,0}}
		p,_,origin,show := draw_placement(vs,&state,{21,12},{},true,true)
		testing.expect(t,show && origin == state.q && p == Vec2_f64{20,12})
		_,n := draw_construct(state,p,{})
		testing.expect_value(t,n,1)
	}
	state := Draw_State{tool=.Line,count=1,p={20,50}}
	snapped,_,_,_ := draw_placement(vs,&state,{49.9,50.1},{},true,false)
	testing.expect_value(t,snapped,Vec2_f64{50,50})
	state.p.y = 51
	locked,_,_,_ := draw_placement(vs,&state,{49.9,50.1},{},true,false)
	testing.expect_value(t,locked,Vec2_f64{49.9,51})
	state.tool = .Rectangle
	square,_,_,_ := draw_placement(vs,&state,{32,48},{},true,true)
	testing.expect_value(t,square,Vec2_f64{32,39})

	cli(&s,"draw qe")
	if !testing.expect(t,render_init_headless(&app.renderer,1280,720,&app.ui.font)) { return }
	input := UI_Input{viewport_w=1280,viewport_h=720,dt=0.016,ctrl=true}
	app_gui_frame(app,input)
	app_gui_frame(app,input)
	vr := app.ui.vector_rect
	a := rect_center(vr)
	input.mouse_pos = a
	input.mouse_left_dn,input.mouse_left = true,true
	app_gui_frame(app,input)
	input.mouse_left_dn,input.shift = false,true
	input.mouse_pos += {28,4}
	app_gui_frame(app,input)
	input.mouse_left_dn,input.mouse_left,input.mouse_left_up = false,false,true
	app_gui_frame(app,input)
	input.mouse_left_up,input.shift = false,true
	input.mouse_pos = a+{100,18}
	undo := app.undo_cursor
	app_gui_frame(app,input)
	testing.expect(t,render_save_png(&app.renderer,".build/out/shift/guides.png",""))
	testing.expect_value(t,app.undo_cursor,undo)
	input.mouse_left_dn,input.mouse_left = true,true
	app_gui_frame(app,input)
	input.mouse_left_dn,input.shift = false,false
	input.mouse_pos += {4,30}
	app_gui_frame(app,input)
	input.mouse_left,input.mouse_left_up = false,true
	app_gui_frame(app,input)
	curves := draw_collect(vs)
	if !testing.expect_value(t,len(curves),5) { return }
	pen := curves[4]
	testing.expect(t,draw_len(pen.u-pen.a-Vec2_f64{28,0}/f64(vs.zoom))<1e-6)
	testing.expect(t,math.abs(pen.b.y-pen.a.y)<1e-8 && math.abs(pen.b.x-pen.a.x-100/f64(vs.zoom))<1e-6)
	testing.expect(t,draw_len(pen.b-pen.v-Vec2_f64{4,30}/f64(vs.zoom))<1e-6)
	input.mouse_left_up,input.shift = false,true
	input.mouse_pos = a+{60,-40}
	for tool in ([2]Draw_Tool{.Off,.Nodes}) {
		testing.expect(t,app_execute_command(app,Cmd_Draw{action=.Tool,tool=tool}))
		testing.expect(t,app_execute_command(app,Cmd_Draw{action=.Select,index=4}))
		app_begin_vector_transform(app,a)
		app_gui_frame(app,input)
		testing.expect(t,app.vec_transform_active)
		path := tool == .Off ? ".build/out/shift/normal.png" : ".build/out/shift/edit.png"
		testing.expect(t,render_save_png(&app.renderer,path,""))
		app_cancel_vector_transform(app)
		testing.expect_value(t,draw_collect(vs)[4].a,pen.a)
	}
	testing.expect(t,verify_invariants(app))
}

@(test)
integration_offset_join_default :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/offset-default") { return }
	app := &s.app
	vs := &app.vector_space
	count := len(vs.items)
	defer scenario_end(&s,".build/state_offset_default.json",count,0,0,false)
	step(&s,Cmd_Draw{action=.Tool,tool=.Rectangle})
	step(&s,Cmd_Draw{action=.Point,p={10,10},free=true})
	step(&s,Cmd_Draw{action=.Point,p={30,20},free=true})
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	testing.expect_value(t,app.draw.join,Draw_Join.Round)

	// The first pass uses the untouched default. Keep the public command
	// numbers independent from the order in which tools are initialized.
	for style,pass in ([4]Draw_Join{.Round,.Corner,.Round,.Bevel}) {
		if pass>0 {
			step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
			step(&s,Cmd_Draw{action=.Select,index=0})
			step(&s,Cmd_Draw{action=.Join_Style,mode=pass-1})
			step(&s,Cmd_Draw{action=.Tool,tool=.Off})
			step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
		}
		testing.expect_value(t,app.draw.join,style)
		testing.expect_value(t,len(draw_selected_source(vs)),4)
		step(&s,Cmd_Draw{action=.Offset_Distance,p={2,0}})
		step(&s,Cmd_Draw{action=.Point,p={20,5},free=true})
		out := draw_selected_source(vs)
		edges := style==.Corner ? 4 : 8
		testing.expect_value(t,len(out),edges)
		testing.expect_value(t,len(vs.items),count+4+edges)
		arcs := 0
		for c in out { if c.kind==.Arc { arcs+=1 } }
		testing.expect_value(t,arcs,style==.Round ? 4 : 0)
		want := f64(24*14)
		if style==.Round { want-=4*(4-math.PI) }
		if style==.Bevel { want-=8 }
		testing.expect(t,math.abs(draw_area2(out)*0.5-want)<1e-6)
		step(&s,Cmd_Undo{})
		testing.expect_value(t,len(vs.items),count+4)
		testing.expect_value(t,app.draw.join,style)
		step(&s,Cmd_Redo{})
		testing.expect_value(t,len(vs.items),count+4+edges)
		testing.expect_value(t,app.draw.join,style)
		step(&s,Cmd_Undo{})
	}
	testing.expect_value(t,len(vs.items),count+4)
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	testing.expect_value(t,app.draw.join,Draw_Join.Round)
}

@(test)
integration_wide_offset :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/wide-offset",true) { return }
	step(&s,Cmd_Draw{action=.Import,file=offset_files[1]})
	app := &s.app
	count := len(app.vector_space.items)
	defer scenario_end(&s,".build/state_wide_offset.json",count,0,0,false)
	app.headless=false
	defer app.headless=true
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	// A canceled pending click must not publish a partial Bevel or
	// insert a history entry before the subsequent Round operation.
	undo := app.undo_cursor
	step(&s,Cmd_Draw{action=.Join_Style,mode=2})
	step(&s,Cmd_Draw{action=.Offset_Distance,p={25,0}})
	step(&s,Cmd_Draw{action=.Point,p={-1,-1},free=true})
	testing.expect(t,app.draw.pending)
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	draw_finish_solve(app)
	worker_pool_wait_idle(&app.pool)
	draw_finish_solve(app)
	_ = app_drain_commands(app)
	testing.expect(t,!app.draw.pending && app.draw.tool==.Off)
	testing.expect_value(t,app.undo_cursor,undo)
	testing.expect_value(t,len(app.vector_space.items),count)
	testing.expect_value(t,len(draw_selected_source(&app.vector_space)),1198)
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	step(&s,Cmd_Draw{action=.Join_Style,mode=1})
	step(&s,Cmd_Draw{action=.Offset_Distance,p={5,0}})
	_,_,_ = draw_solve(app,{-1,-1},draw_selected_source(&app.vector_space))
	step(&s,Cmd_Draw{action=.Offset_Distance,p={110,0}})
	step(&s,Cmd_Draw{action=.Point,p={-1,-1},free=true})
	for _ in 0 ..< 3 {
		worker_pool_wait_idle(&app.pool)
		if !app.draw.pending { break }
		draw_finish_solve(app)
		_ = app_drain_commands(app)
	}
	testing.expect(t,!app.draw.pending && app.draw.changed)
	result := draw_selected_source(&app.vector_space)
	verify_offset_invariants(t,result)
	testing.expect(t,math.abs(draw_area2(result)*0.5-124916.98)<5)
	after := len(app.vector_space.items)
	testing.expect(t,after>count)
	app.headless=true
	step(&s,Cmd_Export_SVG{face_id=max(u32),out_path="wide.svg",selection_only=true})
	step(&s,Cmd_Export_DXF{face_id=max(u32),out_path="wide.dxf",selection_only=true})
	step(&s,Cmd_Undo{})
	testing.expect_value(t,len(app.vector_space.items),count)
	step(&s,Cmd_Redo{})
	testing.expect_value(t,len(app.vector_space.items),after)
	step(&s,Cmd_Undo{})
}

@(test)
integration_svg_offset :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/offset") { return }
	defer scenario_end(&s,".build/state_offset.json",209,0,0,false)
	step(&s,Cmd_Draw{action=.Import,file=offset_files[0]})
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	step(&s,Cmd_Draw{action=.Join_Style,mode=1})
	step(&s,Cmd_Draw{action=.Offset_Distance,p={0.2,0}})
	step(&s,Cmd_Draw{action=.Point,p={-1,-1},free=true})
	original := len(s.app.vector_space.items)
	testing.expect(t,original>209)
	step(&s,Cmd_Export_SVG{face_id=max(u32),out_path="round.svg",selection_only=true})
	step(&s,Cmd_Export_DXF{face_id=max(u32),out_path="round.dxf",selection_only=true})
	step(&s,Cmd_Undo{})
	testing.expect_value(t,len(s.app.vector_space.items),209)
	step(&s,Cmd_Redo{})
	testing.expect_value(t,len(s.app.vector_space.items),original)
	step(&s,Cmd_Undo{})
}

@(test)
integration_drawing :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/drawing") { return }
	defer scenario_end(&s, ".build/state_drawing.json", 3206, 0, 0, false)

	// Arrange tools. Geometry stays free until bound.
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {40, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {40, 80}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {75, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {75, 80}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3)
	free_all(context.temp_allocator)
	cli(&s,"draw part")
	cli(&s,"draw expect_selected 0")
	idx,_ := arrange_pick_artwork(&s.app,{40,40})
	testing.expect(t,idx < 0)
	cli(&s,"draw auto Everything")
	for &it in s.app.vector_space.items {
		if it.kind == .Artwork { testing.expect(t,!it.selected) }
	}
	cli(&s,"draw hybrid")
	idx,_ = arrange_pick_artwork(&s.app,{40,40})
	testing.expect(t,idx >= 0)
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Nodes})
	testing.expect(t, s.app.draw.tool != .Off)
	cli(&s, "draw expect_selected 3")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Everything})
	cli(&s, "draw expect_selected 3")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Tool, tool = .Trim})
	step(&s, Cmd_Draw{action = .Point, p = {60, 40}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 4)
	free_all(context.temp_allocator)
	expect_curve(&s, 0, {10, 40}, {40, 40})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3)
	free_all(context.temp_allocator)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 4)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Extend})
	step(&s, Cmd_Draw{action = .Point, p = {39, 40}, free = true})
	expect_curve(&s, 0, {10, 40}, {75, 40})
	// Extension connects the right span. Undo to test offset on the original isolated span.
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {20, 46}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 8)
	free_all(context.temp_allocator)
	expect_curve(&s, 4, {10, 46}, {40, 46})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "open_outline.svg", selection_only = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Mirror})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {95, 40}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 12)
	free_all(context.temp_allocator)
	expect_curve(&s, 8, {180, 46}, {150, 46})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 8)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {25, 110}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {80, 120}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {60, 155}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 12)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Circle})
	step(&s, Cmd_Draw{action = .Point, p = {155, 65}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {180, 65}, free = true})
	step(&s, Cmd_Draw{action = .Layer, layer = .Cut})
	step(&s, Cmd_Draw{action = .Tool, tool = .Arc})
	step(&s, Cmd_Draw{action = .Point, p = {110, 140}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {170, 140}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {140, 110}, free = true})
	expect_curve(&s, 13, {110, 140}, {170, 140})
	step(&s, Cmd_Draw{action = .Tool, tool = .Pen})
	step(&s, Cmd_Draw{action = .Point, p = {15, 200}, drag = {20, -30}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {85, 200}, drag = {20, 30}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {155, 200}, free = true})
	step(&s, Cmd_Draw{action = .Layer, layer = .Engrave})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 16)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Nodes})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {35, 170}, drag = {0, -15}, free = true})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {85, 200}, drag = {5, -10}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {11, 40}})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40.5}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 17)
	free_all(context.temp_allocator)
	expect_curve(&s, 16, {10, 40}, {10, 40.5})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 16)
	free_all(context.temp_allocator)
	step(&s, Cmd_Save_Project{path = "drawing.plyp"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Draw{action = .Delete})
	step(&s, Cmd_Load_Project{path = "drawing.plyp"})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 16)
	free_all(context.temp_allocator)
	expect_curve(&s, 14, {15, 200}, {90, 190})
	step(&s, Cmd_Render_PNG{"drawing.png", 1440, 820, ""})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "drawing.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "drawing.dxf"})

	// Keep the source whole. Clip only the copy and the part-only export.
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Select_Flat{19, false})
	step(&s, Cmd_Draw{action = .Tool, tool = .Contours})
	step(&s, Cmd_Draw{action = .Point, p = {350, 30}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Delete})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 16)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {310, 45}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {475, 45}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Layer, layer = .Score})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 17)
	free_all(context.temp_allocator)
	cli(&s, "draw expect_projection 16 0")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "free.svg"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Select_Flat{19, false})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "source_part_only.svg", selection_only = true})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 110}})
	cli(&s, "draw expect_projection 16 2")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "bound.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "bound.dxf"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 16, additive = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "bound_only.svg", selection_only = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 17)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Select_Flat{27, false})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 90})
	cli(&s, "draw expect_projection 16 2")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "projected_rotated.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Render_PNG{"drawing_parts.png", 1440, 820, ""})

	// Retained preview with distant artwork. Both copies must keep the live projection.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Pattern_Selected_Flats{count_1 = 16, step_1_mm = {500, 0}, count_2 = 16, step_2_mm = {0, 500}, alternate_flip = false})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Select_Flat{19, false})
	step(&s, Cmd_Select_Flat{27, true})
	cli(&s, "preview_spacing 1.3 y")
	step(&s, Cmd_Render_PNG{"drawing_retained.png", 1440, 820, ""})
	step(&s, Cmd_Cancel_Spacing{})
	step(&s, Cmd_Render_PNG{"artwork_camera_start.png", 1440, 820, ""})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {140, 80}, wheel_delta = 2})
	step(&s, Cmd_Render_PNG{"artwork_camera_zoom.png", 1440, 820, ""})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {-140, -80}, wheel_delta = 0})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {0, 0}, wheel_delta = -2})
	step(&s, Cmd_Render_PNG{"artwork_camera_return.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 17)
	free_all(context.temp_allocator)
	cli(&s, "draw expect_projection 16 2")

	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {10, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {50, 50}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 0})
	step(&s, Cmd_Draw{action = .Point, p = {25, 5}, free = true})
	expect_curve(&s, 21, {5, 5}, {55, 5})
	expect_curve(&s, 24, {5, 55}, {5, 5})

	// Midpoint, edge and intentional coincident strokes outside the sheet.
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {-200, -100}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-100, -100}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-149, -99}})
	step(&s, Cmd_Draw{action = .Point, p = {-125, -99}})
	expect_curve(&s, 26, {-150, -100}, {-125, -100})
	step(&s, Cmd_Draw{action = .Point, p = {-200, -100}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-100, -100}, free = true})
	expect_curve(&s, 27, {-200, -100}, {-100, -100})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 25, additive = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "coincident.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "coincident.dxf", selection_only = true})

	// Chained lines are ordinary Arrange objects with shared edit points.
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {-300, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-260, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-260, 60}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 30)
	free_all(context.temp_allocator)
	cli(&s, "box_select_mm -310 10 -250 70 2")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {10, 10}})
	expect_curve(&s, 28, {-290, 30}, {-250, 30})
	step(&s, Cmd_Draw{action = .Connected, index = 29})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {10, 0}})
	expect_curve(&s, 28, {-280, 30}, {-240, 30})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Point, p = {-240, 30}, drag = {5, 5}, free = true})
	expect_curve(&s, 28, {-280, 30}, {-235, 35})
	expect_curve(&s, 29, {-235, 35}, {-240, 70})
	cli(&s, "box_select_mm -300 15 -220 80 2")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {5, 5}})
	expect_curve(&s, 29, {-230, 40}, {-235, 75})
	cli(&s, "draw scale 2")
	expect_curve(&s, 28, {-297.5, 15}, {-207.5, 25})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"editing.png", 1440, 820, ""})

	// A single selection transforms the entire path. Axis locks leave the other coordinate alone.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 29, additive = true})
	cli(&s, "draw scale 2 x")
	expect_curve(&s, 28, {-342.5, 15}, {-162.5, 25})
	step(&s, Cmd_Undo{})
	expect_curve(&s, 28, {-297.5, 15}, {-207.5, 25})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	cli(&s, "box_select_mm -310 0 -190 120 2")
	cli(&s, "draw scale 2 y")
	expect_curve(&s, 28, {-297.5, -25}, {-207.5, -5})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Import, file = "tests/golden/artwork.svg"})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 38)
	free_all(context.temp_allocator)
	expect_curve(&s, 30, {10, 5}, {30, 5})
	expect_curve(&s, 37, {60, 30}, {70, 30})
	step(&s, Cmd_Draw{action = .Import, file = "tests/golden/artwork.dxf"})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 43)
	free_all(context.temp_allocator)
	expect_curve(&s, 38, {120, 0}, {150, 0})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 38)
	free_all(context.temp_allocator)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 43)
	free_all(context.temp_allocator)
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"imported.png", 1440, 820, ""})

	// Two intersecting closed paths, operand order follows the Outliner.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {500, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {550, 50}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {525, 30}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {575, 70}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = 43, additive = true})
	step(&s, Cmd_Draw{action = .Combine, operation = .Intersect})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 47)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "intersection.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 51)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 43, additive = true})
	testing.expect(t,!selection_has_multiple_paths(&s.app.vector_space))
	step(&s, Cmd_Draw{action = .Select, index = 47, additive = true})
	testing.expect(t,selection_has_multiple_paths(&s.app.vector_space))
	step(&s,Cmd_Render_PNG{"combine_paths.png",1440,820,""})
	expect_property_inspector(&s)
	step(&s, Cmd_Draw{action = .Combine, operation = .Union})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 51)
	free_all(context.temp_allocator)
	step(&s, Cmd_Save_Project{path = "combined.plyp"})
	step(&s, Cmd_Load_Project{path = "combined.plyp"})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 51)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "union.svg", selection_only = true})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {125, 0}})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 43, additive = true})
	step(&s, Cmd_Edit_Selected{.Pos_X, "600"})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "moved_union.svg", selection_only = true})
	expect_curve(&s, 43, {600, 10}, {650, 10})
	expect_curve(&s, 51, {625, 10}, {675, 10})
	// Re-read the files produced by this run. Coincident strokes must remain separate.
	step(&s, Cmd_Draw{action = .Import, file = ".build/out/drawing/union.svg"})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 67)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Import, file = ".build/out/drawing/coincident.dxf"})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 69)
	free_all(context.temp_allocator)
	expect_curve(&s, 68, {0, 0}, {100, 0})

	// A derived copy is read-only. Frame its source and snap to the copy after reload.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	cli(&s, "box_select_mm 320 150 380 160 0")
	step(&s, Cmd_Draw{action = .Frame_Source, index = 16})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {350.9, 155.1}})
	step(&s, Cmd_Draw{action = .Point, p = {350.8, 170}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	expect_curve(&s, 69, {350.8, 155}, {350.8, 170})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 69)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {310, 34}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {420, 56}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Layer, layer = .Engrave})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Frame_Source, index = 16})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Render_PNG{"clipped_engrave.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"edit_nodes.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})

	// Separate Engrave paths alternate filled, clear, filled without a compound operation.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Circle})
	step(&s, Cmd_Draw{action = .Point, p = {-500, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-420, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-500, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-455, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-500, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-485, -500}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 76)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Frame_Source, index = 73})
	step(&s, Cmd_Render_PNG{"engrave_parity.png", 1440, 820, ""})

	// Q enters Edit. Esc ends construction but only Tab leaves Edit.
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	testing.expect(t, s.app.draw.tool != .Off)
	step(&s, Cmd_Draw{action = .Point, p = {-800, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-760, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-720, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-680, 0}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	testing.expect(t, s.app.draw.tool != .Off)
	step(&s, Cmd_Draw{action = .Point, p = {-760, 20}, free = true})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 78)
	free_all(context.temp_allocator)
	expect_curve(&s, 76, {-800, 0}, {-720, 20})
	step(&s, Cmd_Undo{})
	testing.expect(t, s.app.draw.tool != .Off)
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 79)
	free_all(context.temp_allocator)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 78)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 76, additive = true})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 76)
	free_all(context.temp_allocator)
	// Clicking a hole boundary copies only the circle.
	step(&s, Cmd_Draw{action = .Tool, tool = .Contours})
	step(&s, Cmd_Draw{action = .Point, p = {378.8, 45}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 77)
	free_all(context.temp_allocator)
	testing.expect(t, s.app.draw.tool != .Off)
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 76)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {-900, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-850, 50}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	step(&s, Cmd_Draw{action = .Point, p = {-850, 0}, free = true})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 79)
	free_all(context.temp_allocator)
	expect_curve(&s, 76, {-900, 0}, {-850, 50})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Draw{action = .Frame_Source, index = 76})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"repaired_nodes.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = .Text})
	step(&s, Cmd_Draw{action = .Point, p = {35, 45}, free = true})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Format_Text{content = "Pilot"})
	step(&s, Cmd_Edit_Selected{.Label_Height, "14"})
	step(&s, Cmd_Format_Text{mask = 15, value = 13})
	cli(&s, "draw expect_style 13")
	step(&s, Cmd_Undo{})
	cli(&s, "draw expect_style 0")
	step(&s, Cmd_Redo{})
	cli(&s, "draw expect_style 13")
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "styled_text.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "styled_text.dxf", selection_only = true})
	step(&s, Cmd_Render_PNG{"styled_text.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{content = "日本語テスト"})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"japanese_fallback.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{family = "Yu Gothic"})
	step(&s, Cmd_Format_Text{mask = 15, value = 0})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "japanese.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "japanese.dxf", selection_only = true})
	step(&s, Cmd_Render_PNG{"japanese.png", 1440, 820, ""})
	step(&s, Cmd_Save_Project{path = "japanese.plyp"})
	step(&s, Cmd_Load_Project{path = "japanese.plyp"})
	cli(&s, "copy_selection_svg japanese.svg")
	step(&s, Cmd_Open_Font_Menu{query = "Yu"})
	step(&s, Cmd_Render_PNG{"font_picker.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{family = "Yu Gothic"})
	step(&s, Cmd_Format_Text{content = "Pilot\n日本語テスト"})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"multiline.png", 1440, 820, ""})
	cli(&s, "preview_spacing 1.5")
	step(&s, Cmd_Render_PNG{"multiline_scale.png", 1440, 820, ""})
	step(&s, Cmd_Cancel_Spacing{})
	cli(&s, "draw expect_height 14")
	cli(&s, "draw scale 2")
	cli(&s, "draw expect_height 28")
	step(&s, Cmd_Undo{})
	cli(&s, "draw expect_height 14")
	step(&s, Cmd_Redo{})
	cli(&s, "draw expect_height 28")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "multiline.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "multiline.dxf", selection_only = true})
	step(&s, Cmd_Save_Project{path = "multiline.plyp"})
	step(&s, Cmd_Load_Project{path = "multiline.plyp"})
	cli(&s, "copy_selection_svg multiline.svg")
	step(&s, Cmd_Format_Text{mask = TEXT_ALIGN_MASK, value = TEXT_CENTER})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "center_text.svg", selection_only = true})
	step(&s, Cmd_Render_PNG{"center_text.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{mask = TEXT_ALIGN_MASK, value = TEXT_RIGHT})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "right_text.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	cli(&s, "copy_selection_svg center_text.svg")
	step(&s, Cmd_Redo{})
	cli(&s, "copy_selection_svg right_text.svg")
	step(&s, Cmd_Save_Project{path = "aligned_text.plyp"})
	step(&s, Cmd_Load_Project{path = "aligned_text.plyp"})
	cli(&s, "copy_selection_svg right_text.svg")
	step(&s, Cmd_Open_Font_Menu{query = ""})
	step(&s, Cmd_Render_PNG{"stroke_fonts.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{family = "Stroke Mono"})
	step(&s, Cmd_Format_Text{content = "Test\nWide text"})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "stroke_right.svg", selection_only = true})
	step(&s, Cmd_Render_PNG{"stroke_right.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{mask = TEXT_ALIGN_MASK, value = 0})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "stroke_left.svg", selection_only = true})
	step(&s, Cmd_Format_Text{family = "Stroke"})
	cli(&s, "draw expect_style 0")
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Frame_Source, index = 73})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 75, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	cli(&s, "draw pattern_preview")
	step(&s, Cmd_Render_PNG{"artwork_pattern.png", 1440, 820, ""})
	cli(&s, "draw pattern_cancel")
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 79)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {-1500, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-1450, 40}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Point, p = {-1480, -5}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 91)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "round_offset.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 79, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {-1480, -5}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 91)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "bevel_offset.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {-1475, -10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-1475, 50}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {-1490, 10}})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 88)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "profile.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 84)
	free_all(context.temp_allocator)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 88)
	free_all(context.temp_allocator)
	// The original imported cubic, SVG arc and DXF bulge remain editable.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 34, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Point, p = {50, 3}, free = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "offset_cubic.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 88)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 37, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {65, 23}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 92)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "offset_arc.dxf", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 37, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Point, p = {65, 32}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 91)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "offset_collapsed_arc.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 40, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Point, p = {170, 18}, free = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "offset_bulge.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 88)
	free_all(context.temp_allocator)
	// Reusing the same edges must not confuse the profile walk.
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {-1490, 10}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 92)
	free_all(context.temp_allocator)
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {-440, -500}, free = true})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 90)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "annular_profile.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 88)
	free_all(context.temp_allocator)

	// Auto window and connected selection act on the same path. Segment
	// dragging carries both shared anchors. Deleting it opens the outline.
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {10, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 80}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	step(&s, Cmd_Draw{action = .Frame_Source, index = 0})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	cli(&s, "box_select_mm 0 0 120 90 4")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {10, 0}})
	expect_curve(&s, 0, {20, 10}, {120, 10})
	step(&s, Cmd_Draw{action = .Connected, index = 0})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 180})
	expect_curve(&s, 0, {120, 80}, {20, 80})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 180})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-10, 0}})
	expect_curve(&s, 0, {10, 10}, {110, 10})
	step(&s, Cmd_Draw{action = .Mode, mode = 4})
	step(&s, Cmd_Draw{action = .Point, p = {60, 10}, drag = {0, 5}, free = true})
	expect_curve(&s, 0, {10, 15}, {110, 15})
	expect_curve(&s, 1, {110, 15}, {110, 80})
	expect_curve(&s, 3, {10, 80}, {10, 15})
	step(&s, Cmd_Render_PNG{"edit_segment.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3)
	free_all(context.temp_allocator)
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 4)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Mode, mode = 5})
	step(&s, Cmd_Draw{action = .All})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 0)
	free_all(context.temp_allocator)

	// Outline the entire branched drawing on A. B holds the LightBurn reference.
	step(&s, Cmd_Load_Project{path = "tests/golden/offset-objects.plyp"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3202)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {174.37, 15}})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3208)
	free_all(context.temp_allocator)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "sample_profile.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3202)
	free_all(context.temp_allocator)
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	cli(&s, "box_select_mm 137 9 196 77 538")
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Offset_Distance, p = {0.2, 0}})
	step(&s,Cmd_Render_PNG{"offset_field.png",1440,820,""})
	step(&s, Cmd_Draw{action = .Point, p = {135, 30}})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "sample_offset.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 3202)
	free_all(context.temp_allocator)
}

@(test)
integration_notch_sizes :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"notches"}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&a,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Flat{4,false}))
	testing.expect(t,app_execute_command(&a,Cmd_Detect_Tab_Slots{0.25}))
	testing.expect(t,effect_script(&a,{"add_effect","notch_bumps"}))
	vs := &a.vector_space
	prototype := vs.items[3]
	for n,k in ([]int{127,129,10000,200000}) {
		resize(&vs.items,n)
		for &it,i in vs.items[4:] { it = prototype; it.id = u32(i+5) }
		free_all(context.temp_allocator)
		start := timer_start()
		testing.expect(t,effect_script(&a,{"effect_rib_params","1","0.15",k%2==0 ? "1.4" : "1.5"}))
		fmt.printf("Notch edit %d items %.3f ms\n",n,timer_elapsed_ms(start))
		testing.expect(t,vs.items[n-1].proj_id==vs.items[3].proj_id)
	}
}

@(test)
integration_notch_contacts :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The back cut projects into the front basis. An unrelated sheet of
	// exactly the opening width must never confer a joint on this contour.
	for gap,i in ([]f64{0.2,0.2,0.26,-0.05}) {
		m,err := brep_load_from_bytes(joint_sample(context.temp_allocator,gap,open=true))
		if !testing.expect(t,err==.None) { return }
		r := Joint_Results{clearance=0.25}
		job := Joint_Job{model=&m,result=&r}
		joint_prepare(&job)
		if i==1 { clear(&job.pairs) }
		fid := u32(len(m.faces)-2)
		lp := m.loops[m.faces[fid].loop_start]
		m.notch_edges = make([]bool,len(m.edges),context.temp_allocator)
		joint_check_notches(&job,lp,14)
		basis := Planar_Basis{origin={0,0,14},u={1,0,0},v={0,1,0},n={0,0,1}}
		segs := make([]Packed_Proj_Seg,lp.coedge_count,context.temp_allocator)
		for ce,j in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			e := m.edges[ce.edge_id]
			a,b := planar_project_point_ortho(basis,e.p0),planar_project_point_ortho(basis,e.p1)
			if ce.is_opposed_to_edge!=0 { a,b = b,a }
			segs[j] = {p0=a,p1=b}
		}
		snap := Render_Snapshot{model=m,comp_analysis=[]Component_Analysis{{lay_flattable=true,thickness_mm=40+2*gap}}}
		count := 0
		for ref,mark in tab_classify(&snap,fid,basis,segs) {
			if ref & NOTCH_REF!=0 && mark==1 { count += 1 }
		}
		testing.expect_value(t,count,i==0 ? 1 : 0)
	}
}

@(test)
integration_notches :: proc(t: ^testing.T) {
	e := Effect{bump=true,notch=true,crush=true,rib_radius=0.15,distance=1.5}
	rib := effect_span({3,0},{0,0},{0,5},2,&e)
	arc := rib.segs[1]
	testing.expect(t,rib.n==2 && arc.kind!=0 && arc.is_ccw==1 && arc.center==Vec2_f64{0,1.5} && abs(arc.radius-0.15)<1e-9)
	back := effect_span({0,5},{0,0},{3,0},-2,&e)
	testing.expect(t,back.segs[0].is_ccw==0 && back.segs[0].p0==arc.p1 && back.segs[0].p1==arc.p0)
	testing.expect(t,effect_span({3,0},{0,0},{0,1},2,&e).n==0)
	// Stepped entrance, unequal arms and a sloping edge at the mouth.
	for points in ([][]Vec2_f64{
		{{0,0},{20,0},{20,24},{12,24},{12,22},{14,22},{14,19},{11,19},{11,5},{8,5},{8,19},{6,19},{6,22},{8,22},{8,24},{0,24}},
		{{0,0},{20,0},{20,16},{11,16},{11,5},{8,5},{8,20},{0,20}},
		{{0,0},{20,0},{20,23},{11,18},{11,5},{8,5},{8,12},{0,12}},
	}) {
		segs := make([]Packed_Proj_Seg,len(points),context.temp_allocator)
		for &g,i in segs { g.p0,g.p1 = points[i],points[(i+1)%len(points)] }
		for i in 0..<len(segs) {
			p,ok := notch_profile(segs,i,tab_winding(segs))
			testing.expect(t,ok==(segs[i].p0==Vec2_f64{11,5}))
			if ok { testing.expect(t,draw_len(p[1]-p[2])==3) }
		}
	}
	free_all(context.temp_allocator)
	s: Scenario
	if !scenario_begin(&s,t,".build/out/notches") { return }
	defer scenario_end(&s,".build/state_notches.json",4,2,22,false)
	step(&s,Cmd_Load_Sample{"notches"})
	step(&s,Cmd_Select_All_Parts{})
	step(&s,Cmd_Send_Flat{})
	step(&s,Cmd_Select_Flat{4,false})
	// Same cut outline, different acceptance of the 0.2 mm wall gaps.
	// A scoped scan must use its own contacts, even with the mate unselected.
	step(&s,Cmd_Detect_Tab_Slots{0.19})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 0")
	cli(&s,"notch_box add -10000 -10000 10000 10000")
	cli(&s,"expect_notch_count 1")
	cli(&s,"reset_notches")
	cli(&s,"expect_notch_count 0")
	cli(&s,"notch_mode off")
	step(&s,Cmd_Detect_Tab_Slots{0.20})
	cli(&s,"notch_mode on")
	cli(&s,"expect_notch_count 1")
	step(&s,Cmd_Render_PNG{"notches.png",1440,900,""})
	cli(&s,"notch_box remove -10000 -10000 10000 10000")
	cli(&s,"expect_notch_count 0")
	cli(&s,"reset_notches")
	cli(&s,"expect_notch_count 1")
	cli(&s,"notch_mode off")
	cli(&s,"add_effect slot_rounding")
	cli(&s,"expect_effect_targets 1 0")
	cli(&s,"add_effect notch_bumps")
	cli(&s,"expect_effect_targets 2 2")
	step(&s,Cmd_Render_PNG{"ribs.png",1440,1100,""})
	cli(&s,"effect_exclude 2 1")
	cli(&s,"expect_effect_targets 2 1")
	cli(&s,"effect_include 2 1")
	cli(&s,"expect_effect_targets 2 2")
	cli(&s,"effect_sides 2 left")
	cli(&s,"expect_effect_targets 2 1")
	cli(&s,"effect_sides 2 both")
	cli(&s,"effect_style 2 outside")
	cli(&s,"effect_style 2 crush")
	cli(&s,"effect_rib_params 2 0.15 1.5")
	cli(&s,"export_sheet_svg ribs.svg")
	cli(&s,"export_sheet_dxf ribs.dxf")
	cli(&s,"save_project ribs.plyp")
	cli(&s,"load_project ribs.plyp")
	cli(&s,"expect_effect_targets 2 2")
	step(&s,Cmd_Select_Flat{3,false})
	cli(&s,"add_effect tab_bumps")
	cli(&s,"effect_style 3 crush")
	cli(&s,"expect_effect_total 2 tab_bumps")
	cli(&s,"expect_effect_total 2 notch_bumps")
}

@(test)
integration_tab_slots :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/tab_slots") { return }
	defer scenario_end(&s, ".build/state_tab_slots.json", 6, 2, 20, false)

	step(&s, Cmd_Load_File{"tests/golden/layflat_valid.brp0"})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 103)
	step(&s, Cmd_Select_All_Parts{})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	step(&s, Cmd_Render_PNG{"slot_all.png", 1440, 820, ""})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 113")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Resize_Part_List{height_em = 7})
	step(&s, Cmd_Render_PNG{"slot_inspector.png", 1440, 820, ""})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 7")
	step(&s, Cmd_Render_PNG{"slot_active.png", 1440, 820, ""})
	cli(&s, "slot_box remove -10000 -10000 10000 10000")
	cli(&s, "expect_slot_count 0")
	step(&s, Cmd_Render_PNG{"slot_empty.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	cli(&s, "expect_slot_count 7")
	step(&s, Cmd_Redo{})
	cli(&s, "expect_slot_count 0")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Save_Project{path = "slot_overrides.plyp"})
	step(&s, Cmd_Load_Project{path = "slot_overrides.plyp"})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 0")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 7")
	cli(&s, "slot_box remove -10000 -10000 10000 10000")
	app_process_keyboard(&s.app,{key_count=1,keys={0={vk='R'}}})
	_ = app_drain_commands(&s.app)
	testing.expect(t,verify_invariants(&s.app))
	cli(&s, "expect_slot_count 7")
	step(&s, Cmd_Slot_Mode{false, false, false})
	cli(&s, "select_flat all")
	step(&s, Cmd_Effect{action = .Round})
	step(&s, Cmd_Effect{action = .Bumps})
	cli(&s, "expect_effect_total 492 slot_rounding")
	cli(&s, "expect_effect_total 118 tab_bumps")
	step(&s, Cmd_Render_PNG{"fx_bulk.png", 1440, 900, ""})
	expect_property_inspector(&s)
	add,remove := false,false
	for item in app_build_palette_items(&s.app) {
		if cmd,ok := item.cmd.(Cmd_Effect); ok {
			add = add || cmd.action == .Round
			remove = remove || cmd.action == .Delete
		}
	}
	testing.expect(t,add && remove,"Manage effects through the palette")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	cli(&s, "expect_effect_total 118 tab_bumps")
	step(&s, Cmd_Select_Flat{3, false})
	cli(&s, "effect_remove_selected 1")
	cli(&s, "expect_effect_total 464 slot_rounding")
	cli(&s, "effect_add_selected 1")
	cli(&s, "expect_effect_total 492 slot_rounding")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Load_Sample{"tab_slots"})
	step(&s, Cmd_Detect_Tab_Slots{0})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 0)
	step(&s, Cmd_Detect_Tab_Slots{0.25})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 1)
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 0)
	step(&s, Cmd_Select_Part{1, false})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 1)
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	testing.expect(t, !s.app.tab_slots.valid)
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 0)
	step(&s, Cmd_Load_Sample{"tab_slots"})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	testing.expect(t, s.app.tab_slots.valid && len(s.app.tab_slots.items) == 1)
	step(&s, Cmd_Select_All_Parts{})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Effect{action = .Round})
	cli(&s, "expect_effect_targets 1 4")
	cli(&s, "effect_radius 1 0.6")
	cli(&s, "effect_exclude 1 1")
	cli(&s, "expect_effect_targets 1 3")
	step(&s, Cmd_Resize_Part_List{height_em = 3, field_id = 1})
	step(&s, Cmd_Render_PNG{"effect_expanded.png", 1440, 900, ""})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "expect_tab_count 1")
	cli(&s, "tab_box remove -10000 -10000 10000 10000")
	cli(&s, "expect_tab_count 0")
	step(&s, Cmd_Undo{})
	cli(&s, "expect_tab_count 1")
	step(&s, Cmd_Redo{})
	cli(&s, "expect_tab_count 0")
	cli(&s, "reset_tabs")
	cli(&s, "expect_tab_count 1")
	step(&s, Cmd_Render_PNG{"tab_active.png", 1440, 900, ""})
	step(&s, Cmd_Slot_Mode{false, true, false})
	step(&s, Cmd_Effect{action = .Bumps})
	cli(&s, "effect_name 2 \"Press Fit\"")
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "tab_box remove -10000 -10000 10000 10000")
	cli(&s, "expect_tab_count 0")
	step(&s, Cmd_Slot_Mode{false, true, false})
	cli(&s, "expect_effect_targets 2 0")
	step(&s, Cmd_Save_Project{path = "tab_override.plyp"})
	step(&s, Cmd_Load_Project{path = "tab_override.plyp"})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "expect_tab_count 0")
	step(&s, Cmd_Slot_Mode{false, true, false})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "expect_tab_count 1")
	step(&s, Cmd_Slot_Mode{false, true, false})
	cli(&s, "expect_effect_targets 2 2")
	cli(&s, "effect_bump_params 2 0.15 1.2 0")
	cli(&s, "expect_effect_targets 2 2")
	cli(&s, "effect_bump_params 2 0.15 1.2 0.1")
	cli(&s, "expect_effect_targets 2 2")
	step(&s, Cmd_Effect{action = .Bumps})
	cli(&s, "effect_include 3 1")
	cli(&s, "expect_effect_targets 2 1")
	cli(&s, "expect_effect_targets 3 1")
	step(&s, Cmd_Undo{})
	cli(&s, "expect_effect_targets 2 2")
	step(&s, Cmd_Redo{})
	cli(&s, "expect_effect_targets 3 1")
	cli(&s, "effect_delete 3")
	cli(&s, "expect_effect_targets 2 2")
	step(&s, Cmd_Save_Project{path = "effects.plyp"})
	step(&s, Cmd_Load_Project{path = "effects.plyp"})
	cli(&s, "expect_effect_targets 1 3")
	cli(&s, "expect_effect_targets 2 2")
	step(&s, Cmd_Select_Flat{4, false})
	cli(&s, "effect_toggle 1")
	cli(&s, "effect_toggle 1")
	cli(&s, "effect_reset 1")
	cli(&s, "expect_effect_targets 1 4")
	step(&s, Cmd_Undo{})
	cli(&s, "expect_effect_targets 1 3")
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	cli(&s, "expect_effect_targets 1 3")
	cli(&s, "expect_effect_total 3 slot_rounding")
	step(&s, Cmd_Delete_Selected_Flats{})
	cli(&s, "expect_effect_targets 1 3")
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "effects.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "effects.dxf"})
	step(&s, Cmd_Render_PNG{"effects.png", 1440, 900, ""})
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	cli(&s, "expect_effect_count 2")
	cli(&s, "effect_radius 1 0.8")
	cli(&s, "effect_name 1 \"Shared\"")
	step(&s, Cmd_Select_Flat{4, true})
	cli(&s, "effect_radius 1 0.7")
	cli(&s, "expect_effect_total 3 slot_rounding")
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 1")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Save_Project{path = "component_effects.plyp"})
	step(&s, Cmd_Load_Project{path = "component_effects.plyp"})
	cli(&s, "expect_effect_count 2")
	cli(&s, "expect_effect_targets 1 3")
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "slot_box remove -10000 -10000 10000 10000")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Select_Flat{6, false})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 0")
	cli(&s, "reset_slots")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Slot_Mode{true, false, false})
	cli(&s, "expect_slot_count 1")
	step(&s, Cmd_Slot_Mode{false, false, false})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "tab_box remove -10000 -10000 10000 10000")
	step(&s, Cmd_Slot_Mode{false, true, false})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "expect_tab_count 0")
	step(&s, Cmd_Slot_Mode{false, true, false})
	step(&s, Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	step(&s, Cmd_Select_Flat{7, false})
	step(&s, Cmd_Select_Flat{3, true})
	step(&s, Cmd_Slot_Mode{true, true, false})
	cli(&s, "expect_tab_count 1")
	step(&s, Cmd_Slot_Mode{false, true, false})
	cli(&s, "expect_effect_targets 2 2")
}

@(test)
integration_warp :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/warp") { return }
	defer scenario_end(&s, ".build/state_warp.json", 6, 3, 23, false)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 40}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Warp{action = .Create})
	cli(&s, "warp expect 4 60 40")
	cli(&s, "box_select_mm 5 25 115 35 3")
	cli(&s, "draw scale 0.8 x")
	cli(&s, "warp expect 0 20 30")
	step(&s, Cmd_Warp{action = .Reset})
	step(&s, Cmd_Draw{action = .Point, p = {60, 40}, free = true})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 5}})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"warp_reenter.png", 1540, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {20, 10}})
	step(&s, Cmd_Warp{action = .Enter})
	cli(&s, "warp expect 4 80 55")
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-20, -10}})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Warp{action = .Enter})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Warp{action = .Enter})
	step(&s, Cmd_Warp{action = .Resize, cols = 5, rows = 5})
	cli(&s, "warp expect 12 60 45")
	step(&s, Cmd_Warp{action = .Reset})
	cli(&s, "warp expect 12 60 40")
	testing.expect_value(t, len(draw_collect(&s.app.vector_space)), 1)
	free_all(context.temp_allocator)
	step(&s, Cmd_Warp{action = .Remove})
	expect_curve(&s, 0, {10, 40}, {110, 40})
	testing.expect(t, s.app.draw.tool == .Off)

	// Ordinary nodes remain editable alongside the lattice. Select All and
	// point transforms must never acquire a generated segment or its handles.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Warp{action = .Create})
	cli(&s, "warp select 4")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 5}})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {10, 70}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 70}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"warp_mixed.png", 1540, 820, ""})
	step(&s, Cmd_Draw{action = .All})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 2}})
	expect_curve(&s, 0, {10, 40}, {60, 45})
	expect_curve(&s, 1, {60, 45}, {110, 40})
	expect_curve(&s, 2, {10, 72}, {110, 72})
	step(&s, Cmd_Draw{action = .Point, p = {60, 45}, free = true})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, -2}})
	cli(&s, "warp expect 4 60 43")
	expect_curve(&s, 2, {10, 72}, {110, 72})
}

@(test)
integration_warp_persistence :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/warp_persistence") { return }
	defer scenario_end(&s, ".build/state_warp_persistence.json", 4, 3, 23, false)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 40}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Warp{action = .Create})
	cli(&s, "warp expect 4 60 40")
	step(&s, Cmd_Draw{action = .Point, p = {60, 40}, free = true})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 5}})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Undo{})
	cli(&s, "warp expect 4 60 40")
	step(&s, Cmd_Redo{})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Save_Project{path = "warped.plyp"})
	step(&s, Cmd_Load_Project{path = "warped.plyp"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Warp{action = .Enter})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Warp{action = .Remove})
	expect_curve(&s, 0, {10, 40}, {110, 40})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Text})
	step(&s, Cmd_Draw{action = .Point, p = {35, 45}, free = true})
	step(&s, Cmd_Format_Text{content = "Pilot"})
	step(&s, Cmd_Format_Text{mask = 15, value = 13})
	step(&s, Cmd_Warp{action = .Create})
	cli(&s, "warp select 1")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, -3}})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"warp_text.png", 1540, 820, ""})
	step(&s, Cmd_Warp{action = .Source})
	cli(&s, "draw expect_style 13")
	step(&s, Cmd_Format_Text{content = "Pilot\n日本語"})
	step(&s, Cmd_Warp{action = .Resume})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Save_Project{path = "warp_text.plyp"})
	step(&s, Cmd_Load_Project{path = "warp_text.plyp"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 1, additive = true})
	step(&s, Cmd_Warp{action = .Enter})
	step(&s, Cmd_Warp{action = .Remove})
	cli(&s, "draw expect_style 13")
}

@(test)
integration_warp_export :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/warp_export") { return }
	defer scenario_end(&s, ".build/state_warp_export.json", 5, 3, 23, false)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 40}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Warp{action = .Create})
	cli(&s, "warp expect 4 60 40")
	step(&s, Cmd_Draw{action = .Point, p = {60, 40}, free = true})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 5}})
	cli(&s, "warp expect 4 60 45")
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"warp.png", 1540, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "warp.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "warp.dxf", selection_only = true})
	step(&s, Cmd_Warp{action = .Enter})
	step(&s, Cmd_Warp{action = .Apply})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Warp{action = .Enter})
	cli(&s, "warp expect 4 60 45")
}

@(test)
integration_instructions_controls :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/instructions_controls") { return }
	defer scenario_end(&s, ".build/state_instructions_controls.json", 2, 9, 51, false)

	step(&s, Cmd_Load_Sample{"fusion_v1"})
	testing.expect(t, s.app.studio == .Arrange)
	step(&s, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Profiler})
	step(&s, Cmd_Switch_Studio{.Instructions})
	cli(&s, "expect_view step_3d")
	cli(&s, "expect_view canvas")
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .BOM})
	step(&s, Cmd_Switch_Studio{.Arrange})
	cli(&s, "expect_view profiler")
	step(&s, Cmd_Switch_Studio{.Instructions})
	cli(&s, "expect_view bom")
	step(&s, Cmd_Save_Project{path = "studios.plyp"})
	step(&s, Cmd_Reset_Layout{})
	step(&s, Cmd_Switch_Studio{.Arrange})
	step(&s, Cmd_Reset_Layout{})
	step(&s, Cmd_Load_Project{path = "studios.plyp"})
	testing.expect(t, s.app.studio == .Instructions)
	cli(&s, "expect_view bom")
	cli(&s, "expect_view canvas")
	step(&s, Cmd_Render_PNG{"studios.png", 1280, 720, ""})
	step(&s, Cmd_Switch_Studio{.Arrange})
	cli(&s, "expect_view profiler")
	cli(&s, "expect_view design")
	step(&s, Cmd_Switch_Studio{.Instructions})
	step(&s, Cmd_Reset_Layout{})
	cli(&s, "expect_view step_3d")
}

@(test)
integration_instruction_move_sizes :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,1) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	doc := &a.instr
	for n in ([]int{127,129,10000,200000}) {
		resize(&doc.views,n)
		resize(&doc.selected,n)
		for &v,i in doc.views {
			v = {camera=a.camera,id=u32(i+1),step=1,pos={f64(i),0}}
			doc.selected[i] = true
		}
		doc.next_id = u32(n)
		instr_index_steps(doc)
		doc.board.zoom = 1
		testing.expect(t,instr_edit_begin(&a,Cmd_Instr{canvas=true,mode=.Move}))
		instr_edit_input(&a,{mouse_pos={1,1}})
		start := timer_start()
		for j in 0 ..< 8 { instr_edit_input(&a,{mouse_pos={f32(j),3}}) }
		fmt.printf("Instructions %d selected views, move preview %.3f ms\n",n,timer_elapsed_ms(start)/8)
		testing.expect(t,doc.views[n-1].pos == Vec2_f64{f64(n+6),3})
		instr_edit_end(doc,false)
		testing.expect(t,doc.views[n-1].pos == Vec2_f64{f64(n-1),0})
	}
}

@(test)
integration_instruction_axes :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/instr_axes") { return }
	defer scenario_end(&s,".build/state_instr_axes.json",2,3,23,false)
	a := &s.app
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Select_Part{0,false})
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	key :: proc(a: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(a,{mouse_pos={100,100},key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	e := &a.instr.edit
	key(a,{vk='S',scan=31})
	testing.expect(t,e.mode == .Scale)
	for ev,i in ([]UI_Key_Event{{vk='X',scan=45},{vk='V',scan=47},{vk='Z',scan=44}}) {
		key(a,ev)
		testing.expect(t,e.axis == u32(i+1) && !e.local)
		key(a,ev)
		testing.expect(t,e.local)
		key(a,ev)
		testing.expect(t,e.axis == 0 && !e.local)
	}
	key(a,{vk='X',scan=45,shift=true})
	testing.expect(t,e.plane)
	key(a,{char_rune='2'})
	instr_edit_input(a,{mouse_pos={100,100},mouse_left_dn=true})
	pose := instr_tile(a,0,{}).poses[0]
	testing.expect(t,pose.sx.x == 0 && pose.sy.y == 1 && pose.sz.z == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,instr_tile(a,0,{}).poses[0].sy.y == 0)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Transform 3d Move 1 12")
	cli(&s,"instr Transform 3d Rotate 3 90")
	key(a,{vk='G',scan=34,alt=true})
	pose = instr_tile(a,0,{}).poses[0]
	testing.expect(t,pose.offset.x == 0 && pose.rotation.z > 0.7 && pose.sy.y == 1)
	key(a,{vk='R',scan=19,alt=true})
	testing.expect(t,instr_tile(a,0,{}).poses[0].rotation.w == 1)
	key(a,{vk='G',scan=34})
	key(a,{vk='N',scan=49})
	testing.expect(t,e.picking_normal)
	key(a,{vk=VK_ESCAPE})
	key(a,{vk='S',scan=31,alt=true})
	testing.expect(t,instr_tile(a,0,{}).poses[0].sy.y == 0)
	step(&s,Cmd_Render_PNG{"before_pick.png",1280,720,""})
	dr := a.ui.design_rect
	p := Vec2{dr.x0+20,dr.y0+20}
	key(a,{vk='G',scan=34})
	key(a,{vk='N',scan=49})
	for p.y < dr.y1 && e.picking_normal {
		for p.x = dr.x0+20; p.x < dr.x1 && e.picking_normal; p.x += 24 {
			instr_edit_input(a,{mouse_pos=p,mouse_left_dn=true})
		}
		p.y += 24
	}
	testing.expect(t,e.face_lock && e.axis == 6 && abs(length64(e.direction)-1) < 1e-6)
	dir := e.direction
	key(a,{char_rune='7'})
	instr_edit_input(a,{mouse_pos=p})
	testing.expect(t,e.guide == dir)
	step(&s,Cmd_Render_PNG{"locked.png",1280,720,""})
	instr_edit_input(a,{mouse_pos=p,mouse_left_dn=true})
	pose = instr_tile(a,0,{}).poses[0]
	for x,i in dir { testing.expect(t,abs(f64(pose.offset[i])-7*x) < 1e-5) }
	step(&s,Cmd_Undo{})
	testing.expect(t,instr_tile(a,0,{}).poses[0].offset.x == 0)
}

@(test)
integration_instruction_layers :: proc(t: ^testing.T) {
	patch := Fold_Patch{basis={u={1,0,0},v={0,1,0},n={0,0,1}},
	                    bend={across={1,0,0},along={0,1,0},radial={0,0,10},width=20,angle=math.PI/2,developed=15}}
	for i in 0 ..< 16 {
		a := f64(i)*math.PI/32
		n := Vec3_f64{0,math.sin(a),math.cos(a)}
		for j in 0 ..< 3 {
			v := BRP0_Mesh_Vertex{pos=Vec3(Vec3_f64{5,0,-10}+n*f64(10-j)),normal={1,0,0}}
			uv := fold_material_vertex(v,{},([]Fold_Patch{patch}),2)
			testing.expect(t,uv.w == 1 && abs(uv.z-0.5*f32(j)) < 0.0001 && abs(uv.y-15*f32(i)/16) < 0.0001)
			v.normal = Vec3(n)
			testing.expect(t,fold_material_vertex(v,{},([]Fold_Patch{patch}),2).w == -1)
			rolled := rolled_material_vertex(v,([]Rolled_Skin{{origin={0,0,-10},axis={1,0,0},radial={0,0,1},inner=8,thickness=2,lo=-math.PI/2}}))
			testing.expect(t,rolled.w == -1 && abs(rolled.z+uv.z-1) < 0.0001)
		}
	}
}

@(test)
integration_instruction_snapshots :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/snapshots") { return }
	defer scenario_end(&s,".build/state_snapshots.json",2,3,23,false)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"expect_view outliner")
	cli(&s,"instr Visible")
	cli(&s,"instr Hide")
	cli(&s,"instr Deselect")
	cli(&s,"instr Duplicate")
	if !testing.expect(t,len(doc.views) == 1 && app_selected_part_count(a) == 0) { return }
	for flags in instr_tile(a,0,{}).flags { testing.expect(t,flags & BODY_FLAG_HIDDEN != 0) }
	cli(&s,"instr New_Step")
	cli(&s,"instr Tree_Toggle 0")
	testing.expect(t,app_selected_part_count(a) == 0 && doc.active == 1)
	testing.expect(t,instr_tile(a,0,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,instr_tile(a,1,{}).flags[0] & BODY_FLAG_HIDDEN == 0)
	cli(&s,"instr Tree_Select 0")
	testing.expect(t,a.selected_parts[0])
	step(&s,Cmd_Switch_Studio{.Arrange})
	testing.expect(t,!a.selected_parts[0])
	step(&s,Cmd_Switch_Studio{.Instructions})
	testing.expect(t,a.selected_parts[0] && doc.active == 1)
	cli(&s,"instr Assembly")
	for flags in instr_tile(a,-1,{}).flags { testing.expect(t,flags & BODY_FLAG_HIDDEN == 0) }
	cli(&s,"instr Isolate")
	cli(&s,"instr New_Step")
	testing.expect(t,instr_tile(a,2,{}).flags[1] & BODY_FLAG_HIDDEN != 0)
	for area in ([]Rect{{0,0,800,400},{0,0,400,800}}) {
		frame := instr_frame_rect(doc.views[2],area)
		testing.expect(t,rect_width(frame) == rect_height(frame) && rect_height(frame) == 368)
	}

	// INS5 stored a step assignment and offset separately from view overrides.
	meta := app_capture_version_meta(a)
	record: Instr_Record
	mem.copy(&record,&meta.selected_bits[8],size_of(record))
	record.magic,record.overrides = 0x35534e49,0
	views := make([]Instr_View_V5,len(doc.views),context.temp_allocator)
	for v,i in doc.views {
		views[i] = {camera=v.camera,id=v.id,step=v.step,pos=v.pos,scale=v.scale,roll=v.roll}
	}
	record.views = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(views)))
	old := []Instr_Part{{key=doc.keys[0],step=doc.views[1].step,offset={2,3,4}}}
	record.parts = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(old)))
	mem.copy(&meta.selected_bits[8],&record,size_of(record))
	instr_restore(a,&meta)
	testing.expect(t,instr_size(doc.views[0]) == Vec2{180,84})
	testing.expect(t,instr_tile(a,0,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,instr_tile(a,1,{}).poses[0].offset.z == 4)
	testing.expect(t,instr_tile(a,2,{}).poses[0].offset.z == 0)
}

@(test)
integration_instructions_steps :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/steps") { return }
	defer scenario_end(&s,".build/state_steps.json",2,3,23,false)
	a := &s.app
	doc := &a.instr
	key :: proc(a: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(a,{mouse_pos={120,120},key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	step(&s,Cmd_Load_Sample{"tab_slots"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Detect_Joints})
	if !testing.expect(t,len(doc.joints.items) == 1 && !a.tab_slots.valid) { return }
	j := doc.joints.items[0]
	step(&s,Cmd_Select_Part{j.tab,false})
	axes,d,conflict := instr_directions(a,app_get_snapshot(a))
	if !testing.expect(t,!conflict && len(axes)==1 && axes[0] == -j.axis && d >= 25) { return }
	step(&s,Cmd_Select_Part{j.slot,false})
	axes,_,_ = instr_directions(a,app_get_snapshot(a))
	testing.expect(t,len(axes)==1 && axes[0] == j.axis)
	step(&s,Cmd_Select_Part{j.tab,true})
	axes,_,_ = instr_directions(a,app_get_snapshot(a))
	testing.expect(t,len(axes)==0)
	step(&s,Cmd_Select_Part{j.tab,false})
	key(a,{vk='F',scan=33})
	testing.expect(t,doc.edit.mode == .None && len(doc.views) == 0)
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	doc.board.rect,doc.board.zoom = {500,0,1000,500},1
	step(&s,Cmd_Select_Part{0,false})
	key(a,{vk='V',scan=47})
	key(a,{vk='E',scan=18})
	testing.expect(t,instr_tile(a,-1,{}).flags[1] & BODY_FLAG_HIDDEN != 0)
	key(a,{vk='A',scan=30,ctrl=true})
	testing.expect_value(t,app_selected_part_count(a),1)
	key(a,{vk='V',scan=47})
	key(a,{vk='A',scan=30})
	key(a,{vk='A',scan=30,ctrl=true,shift=true})
	testing.expect(t,!a.selected_parts[0] && app_selected_part_count(a)==2)
	key(a,{vk='A',scan=30,alt=true})
	testing.expect_value(t,app_selected_part_count(a),0)
	step(&s,Cmd_Select_Part{0,false})
	key(a,{vk='G',scan=34,shift=true})
	key(a,{vk='T',scan=20})
	testing.expect(t,app_selected_part_count(a)>=1 && doc.edit.mode == .None)
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Transform 3d Rotate 1 90")
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Normal 10 individual")
	o0,_ := instr_override(doc,0,doc.keys[0])
	o1,_ := instr_override(doc,0,doc.keys[1])
	testing.expect(t,math.abs(dot64(o0.move,o1.move))<0.001)
	cli(&s,"instr Reset_Pose")
	cli(&s,"instr Normal 10")
	o0,_ = instr_override(doc,0,doc.keys[0])
	o1,_ = instr_override(doc,0,doc.keys[1])
	testing.expect(t,o0.move == o1.move && math.abs(length64(o0.move)-10)<0.001)
	cli(&s,"instr Reset_Pose")
	step(&s,Cmd_Select_Part{0,false})
	app_process_keyboard(a,{mouse_pos={120,120},key_count=4,keys={0={vk='G',scan=34},1={char_rune='g'},2={vk='F',scan=33},3={char_rune='f'}}})
	_ = app_drain_commands(a)
	testing.expect(t,doc.edit.axis == 4)
	key(a,{char_rune='3'})
	key(a,{char_rune='0'})
	instr_edit_input(a,{mouse_pos={120,120}})
	if !testing.expect(t,len(doc.overrides)==1 && math.abs(length64(doc.overrides[0].move)-30)<0.001) { return }
	key(a,{vk=VK_SPACE})
	instr_edit_input(a,{mouse_pos={120,120}})
	key(a,{vk='E',scan=18,shift=true})
	if !testing.expect(t,len(doc.views)==1 && !doc.assembly && doc.edit.mode == .None) { return }
	testing.expect(t,math.abs(length64(doc.overrides[len(doc.overrides)-1].move)-30)<0.001)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.views)==0 && len(doc.overrides)==1)
	step(&s,Cmd_Redo{})
	step(&s,Cmd_Select_Part{1,false})
	key(a,{vk='T',scan=20})
	testing.expect(t,len(doc.views)==2 && len(doc.steps)==1)
	step(&s,Cmd_Select_Part{2,false})
	pid,_,_ := panel_find_view(a.panels,.Instructions_Canvas)
	step(&s,Cmd_Focus_Panel{panel_id=pid})
	key(a,{vk='U',scan=18,shift=true})
	testing.expect(t,len(doc.views)==3)
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Isolate")
	testing.expect(t,instr_tile(a,doc.active,{}).flags[1] & BODY_FLAG_HIDDEN != 0)
	step(&s,Cmd_Render_PNG{"inspection.png",1280,720,""})
	cli(&s,"instr Show_All")
	cli(&s,"instr Reverse_Normal 8 individual")
	testing.expect(t,!win32_touch_scroll(.Auto,2) && !win32_touch_scroll(.Auto,0))
	testing.expect(t,win32_touch_scroll(.Auto,0x10))
	cli(&s,"scroll_mode Touchpad")
	testing.expect(t,win32_touch_scroll(a.scroll_mode,2))
	cli(&s,"scroll_mode Mouse")
	testing.expect(t,!win32_touch_scroll(a.scroll_mode,0x10))
	win: Win32_Platform
	test_instruction_touch_input(&win)
	testing.expect(t,win.touch_scroll == Vec2{8,-12} && win.touch_pan.y == -8 && win.touch_zoom == 0.125)
	cam := doc.views[doc.active].camera
	instr_touch_camera(a,{touch_scroll=win.touch_scroll,touch_routed=true,ctrl=true},a.ui.design_rect)
	new_cam := doc.views[doc.active].camera
	testing.expect(t,new_cam.distance == cam.distance && new_cam.target == cam.target && new_cam != cam)
	instr_touch_camera(a,{touch_pan=win.touch_pan,touch_routed=true},a.ui.design_rect)
	testing.expect(t,doc.views[doc.active].camera.target != cam.target)
	instr_touch_camera(a,{touch_zoom=win.touch_zoom,touch_routed=true},a.ui.design_rect)
	testing.expect(t,doc.views[doc.active].camera.distance < cam.distance)
	step(&s,Cmd_Instr{action=.Finish})
	cli(&s,"scroll_mode Auto")
	win.app,win.mouse_pos = a,{100,100}
	a.ui.has_design_rect,a.ui.design_rect = true,{0,0,500,500}
	testing.expect(t,trackpad_over_view(&win))
	win.mouse_pos = {600,100}
	testing.expect(t,!trackpad_over_view(&win))
	win.touch_pan,win.raw_pad.pixels = {},{1,1}
	raw_pad_frame(&win,{down=3,ids=7,sum={300,600}})
	raw_pad_frame(&win,{down=3,ids=7,sum={330,585}})
	before_pan := doc.views[doc.active].camera
	instr_touch_camera(a,{touch_pan=win.touch_pan,touch_routed=true},a.ui.design_rect)
	after_pan := doc.views[doc.active].camera
	testing.expect(t,after_pan.target != before_pan.target && after_pan.distance == before_pan.distance &&
	                 after_pan.basis_fwd == before_pan.basis_fwd)
	raw_pad_end(&win)
	step(&s,Cmd_Instr{action=.Finish})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[doc.active].camera == before_pan)
}

@(test)
integration_three_finger_pan :: proc(t: ^testing.T) {
	when #config(TEST_SYNAPTICS_PAD,false) {
		// Decode synthetic parallel frames using the attached SYNA0001 descriptor.
		devices: [128]windows.RAWINPUTDEVICELIST
		n := u32(len(devices))
		n = windows.GetRawInputDeviceList(&devices[0],&n,size_of(devices[0]))
		if !testing.expect(t,n <= len(devices)) { return }
		host: Win32_Platform
		for d in devices[:n] {
			if d.dwType != windows.RIM_TYPEHID || !raw_pad_open(&host.raw_pad,d.hDevice,96) { continue }
			if host.raw_pad.report_size != 30 || host.raw_pad.report_id != 3 { continue }
			report: [30]u8
			report[0],report[28] = 3,3
			for i in 0..<3 {
				report[1+i*5],report[2+i*5],report[4+i*5] = u8(3+4*i),u8(50+i*60),120
			}
			raw_pad_report(&host,report[:])
			for i in 0..<3 { report[2+i*5] += 12 }
			raw_pad_report(&host,report[:])
			break
		}
		testing.expect(t,host.raw_pad.claimed && math.abs(host.touch_pan.x-7.55) < 0.1 && host.touch_pan.y == 0)
	}
	win: Win32_Platform
	p := &win.raw_pad
	p.pixels,p.count_index,p.slot_count = {2,3},5,1
	p.slots[0] = {tip=0,confidence=1,id=2,x=3,y=4,has_confidence=true}
	// Hybrid reports with reassigned slots and a moving centroid.
	packet :: proc(win: ^Win32_Platform,count,id,x,y: u32,confidence: u32 = 1) {
		values := [128]u32{0=1,1=confidence,2=id,3=x,4=y,5=count}
		raw_pad_values(win,&values)
	}
	win.touch_scroll,win.touch_zoom = {1,2},1
	packet(&win,3,1,100,100)
	packet(&win,0,2,200,100)
	testing.expect(t,!p.claimed)
	packet(&win,0,3,300,100)
	testing.expect(t,p.claimed && win.touch_pan == {} && win.touch_scroll == {} && win.touch_zoom == 0)
	packet(&win,3,3,310,97)
	packet(&win,0,1,110,97)
	packet(&win,0,2,210,97)
	testing.expect(t,win.touch_pan == Vec2{20,-9})
	packet(&win,3,1,20,30)
	packet(&win,0,2,30,40)
	packet(&win,0,4,40,50)
	testing.expect(t,win.touch_pan == Vec2{20,-9})
	packet(&win,2,1,110,97)
	packet(&win,0,2,210,97)
	testing.expect(t,p.claimed && p.ids == 0)
	packet(&win,1,1,110,97)
	testing.expect(t,!p.claimed && win.touch_end)
	packet(&win,3,1,20,30)
	packet(&win,0,2,30,40)
	packet(&win,0,4,40,50,0)
	testing.expect(t,!p.claimed)
}

@(test)
integration_trackpad :: proc(t: ^testing.T) {
	if #config(TEST_TRACKPAD_WINDOW,false) {
		defer free_all(context.temp_allocator)
		if !testing.expect(t,windows.CoInitializeEx() >= 0) { return }
		defer windows.CoUninitialize()
		class := windows.utf8_to_wstring("STATIC",context.temp_allocator)
		host: Win32_Platform
		host.hwnd = windows.CreateWindowExW(0,class,nil,0,0,0,320,200,nil,nil,nil,nil)
		if !testing.expect(t,host.hwnd != nil) { return }
		defer windows.DestroyWindow(host.hwnd)
		testing.expect(t,raw_pad_register(host.hwnd))
		defer {
			device := windows.RAWINPUTDEVICE{usUsagePage=13,usUsage=5,dwFlags=windows.RIDEV_REMOVE}
			_ = windows.RegisterRawInputDevices(&device,1,size_of(device))
		}
		if !testing.expect(t,trackpad_init(&host)) { return }
		defer trackpad_destroy(&host)
		status: u32
		m: [6]f32
		testing.expect(t,host.pad.updates->update(nil) >= 0)
		testing.expect(t,host.pad.view->status(&status) >= 0)
		testing.expect(t,host.pad.content->transform(&m,6) >= 0 && m[0] == 1)
	}
	win: Win32_Platform
	win.pad.scale,win.pad.dpi_factor = 1,0.5
	trackpad_sample(&win,{1,0,0,1,6,-4})
	trackpad_sample(&win,{1,0,0,1,7,-5})
	testing.expect(t,win.touch_scroll == Vec2{3.5,-2.5} && win.touch_zoom == 0)
	win.pad.shift = true
	trackpad_sample(&win,{1,0,0,1,10,2})
	testing.expect(t,win.touch_pan == Vec2{3,7})
	win.pad.ctrl = true
	trackpad_sample(&win,{1,0,0,1,10,-30})
	testing.expect(t,win.touch_zoom == 0.5)
	win.pad.ctrl,win.pad.shift = false,false
	trackpad_sample(&win,{1.2,0,0,1.2,-900,300})
	testing.expect(t,win.touch_zoom > 0.5)
	trackpad_sample(&win,{1,0,0,1,0,0})
	testing.expect(t,math.abs(win.touch_zoom-0.5) < 1e-5 && win.touch_scroll == Vec2{3.5,-2.5})
	cam := Orbit_Camera{pitch=0.8}
	_,_,before := camera_basis(cam)
	camera_turntable(&cam,0.9,0)
	_,_,after := camera_basis(cam)
	testing.expect(t,math.abs(before.z-after.z) < 1e-5 && before != after)
}

@(test)
integration_remaining_camera :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/remaining") { return }
	defer scenario_end(&s,".build/state_remaining.json",2,3,23,false)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	arrange := a.camera
	step(&s,Cmd_Orbit_Camera{dyaw=0.4,dpitch=0.2})
	first := instr_tile(a,-1,{}).cam
	testing.expect(t,first != arrange && a.camera == arrange)
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Duplicate})
	saved := instr_tile(a,0,{})
	testing.expect(t,saved.cam == first && !doc.assembly && instr_size(doc.views[0]) == Vec2{180,180})
	step(&s,Cmd_Instr{action=.Assembly})
	step(&s,Cmd_Instr{action=.Orbit,delta={0.4,0.2,0}})
	step(&s,Cmd_Instr{action=.Begin})
	step(&s,Cmd_Orbit_Camera{dyaw=0.8})
	step(&s,Cmd_Instr{action=.Cancel})
	testing.expect(t,instr_tile(a,-1,{}).cam == first)
	step(&s,Cmd_Instr{action=.Begin})
	step(&s,Cmd_Orbit_Camera{dyaw=0.1,turntable=true})
	step(&s,Cmd_Pan_Camera{dx_px=40,dy_px=7,vp_h=300})
	step(&s,Cmd_Zoom_Camera{wheel_delta=1})
	step(&s,Cmd_Instr{action=.Finish})
	second := instr_tile(a,-1,{}).cam
	testing.expect(t,second != first && instr_tile(a,0,{}).cam == first)
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Instr{action=.Color,text="33AACC"})
	testing.expect(t,instr_tile(a,0,{}).poses[1].offset.w == 0)
	step(&s,Cmd_Render_PNG{"draft.png",1280,720,""})
	step(&s,Cmd_Save_Project{path="draft.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="draft.plyp"})
	testing.expect(t,doc.assembly && instr_tile(a,-1,{}).cam == second && doc.views[0].camera == first)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Instr{action=.Hide})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Instr{action=.New_Step})
	testing.expect(t,doc.views[1].camera == second && doc.views[0].camera == first)
	testing.expect(t,instr_tile(a,1,{}).flags[2] & BODY_FLAG_HIDDEN != 0 && instr_tile(a,0,{}).flags[2] & BODY_FLAG_HIDDEN == 0)
	testing.expect(t,instr_tile(a,1,{}).poses[1].offset.w == 0x33AACC)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Instr{action=.Show})
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Save_Project{path="review.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="review.plyp"})
	testing.expect(t,doc.active == 0 && !doc.assembly && instr_tile(a,-1,{}).cam == first)
	step(&s,Cmd_Render_PNG{"review.png",1280,720,""})
	active := doc.views[doc.active]
	testing.expect(t,rect_contains(doc.board.rect,rect_center(instr_position(&doc.board,active.pos,instr_size(active)))))
	testing.expect(t,instr_tile(a,-1,{}).cam == first)
	step(&s,Cmd_Instr{action=.All})
	step(&s,Cmd_Instr{action=.Begin})
	step(&s,Cmd_Orbit_Camera{dyaw=0.2})
	step(&s,Cmd_Instr{action=.Finish})
	testing.expect(t,doc.views[1].camera != second && doc.views[0].camera != first)
	step(&s,Cmd_Undo{})
	testing.expect(t,!doc.assembly && doc.views[1].camera == second && doc.views[0].camera == first)
	step(&s,Cmd_Instr{action=.Assembly})
	testing.expect(t,instr_tile(a,-1,{}).cam == a.camera)
	step(&s,Cmd_Instr{action=.Top})
	base := instr_tile(a,-1,{}).cam
	step(&s,Cmd_Instr{action=.New_Step})
	testing.expect(t,doc.views[2].camera == base && doc.views[1].camera == second && doc.views[0].camera == first)
}

@(test)
integration_instruction_transforms :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/transform") { return }
	defer scenario_end(&s,".build/state_transform.json",2,3,23,false)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	start := a.camera
	dr := Rect{0,0,500,500}
	instr_touch_camera(a,{touch_scroll={1,1}},dr)
	testing.expect(t,a.camera.target == start.target && a.camera.has_basis && a.camera.distance == start.distance)
	instr_touch_camera(a,{touch_scroll={1,1},shift=true},dr)
	testing.expect(t,a.camera.target != start.target)
	instr_touch_camera(a,{touch_scroll={0,1},ctrl=true},dr)
	testing.expect(t,a.camera.distance < start.distance)
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Transform 3d Move 1 12")
	step(&s,Cmd_Instr{action=.New_Step})
	testing.expect(t,instr_tile(a,0,{}).poses[0].offset.x == 12)
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.All})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Transform 3d Rotate 3 90")
	cli(&s,"instr Transform 3d Align 2 0")
	cli(&s,"instr Transform 3d Spacing 1 1.5")
	tile := instr_tile(a,0,{})
	testing.expect(t,math.abs(tile.poses[0].rotation.z-0.707107)<0.001 && tile.poses[2].rotation.w == 1)
	testing.expect(t,tile.poses[0].offset == instr_tile(a,1,{}).poses[0].offset)
	step(&s,Cmd_Instr{action=.Select,id=1})
	doc.board.rect,doc.board.zoom = {500,0,1000,500},2
	a.ui.design_rect,a.ui.has_design_rect = dr,true
	key :: proc(a: ^App_State,pos: Vec2,ev: UI_Key_Event) {
		app_process_keyboard(a,{mouse_pos=pos,key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	p := Vec2{650,200}
	old := doc.views[0]
	key(a,p,{vk='G',scan=34})
	instr_edit_input(a,{mouse_pos=p+Vec2{40,10}})
	testing.expect(t,doc.views[0].pos == old.pos+Vec2_f64{20,5})
	key(a,p,{vk=VK_ESCAPE})
	testing.expect(t,doc.views[0] == old)
	key(a,p,{vk='S',scan=31})
	key(a,p,{char_rune='2'})
	key(a,p,{vk=VK_SPACE,ctrl=true})
	instr_edit_input(a,{mouse_pos=p})
	testing.expect(t,doc.views[0].scale == 2)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[0] == old)
	key(a,p,{vk='R',scan=19})
	instr_edit_input(a,{mouse_pos=p+Vec2{34,0},shift=true,mouse_left_dn=true})
	testing.expect(t,math.abs(doc.views[0].roll-math.PI/12)<1e-6)
	step(&s,Cmd_Instr{action=.All})
	key(a,p,{vk='A',scan=30})
	instr_edit_input(a,{mouse_pos=p+Vec2{0,30},mouse_left_dn=true})
	testing.expect(t,doc.views[0].pos.y == doc.views[1].pos.y)
	key(a,{100,100},{vk='G',scan=34})
	instr_edit_input(a,{mouse_pos={130,120},g_held=true})
	testing.expect(t,doc.edit.mode == .Move && !doc.edit.canvas)
	instr_edit_input(a,{focus_lost=true})
	testing.expect(t,doc.edit.mode == .None)
	key(a,{100,100},{vk='R',scan=19})
	instr_edit_input(a,{mouse_pos={130,100},r_held=true})
	instr_edit_input(a,{mouse_right_dn=true})
	testing.expect(t,doc.edit.mode == .None)
	key(a,{100,100},{vk='S',scan=31})
	instr_edit_input(a,{mouse_pos={120,100},s_held=true})
	key(a,{100,100},{vk=VK_ESCAPE})
	key(a,{100,100},{vk='A',scan=30})
	instr_edit_input(a,{mouse_pos={110,100},a_held=true})
	key(a,{100,100},{vk=VK_ESCAPE})
	before := doc.views[0].camera
	instr_touch_camera(a,{touch_scroll={2,-1}},dr)
	instr_touch_camera(a,{touch_scroll={0,1},ctrl=true},dr)
	testing.expect(t,doc.touching && doc.views[0].camera != before)
	step(&s,Cmd_Instr{action=.Finish})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[0].camera == before)
	step(&s,Cmd_Instr{action=.Paginate})
	step(&s,Cmd_Instr{action=.Frame})
	cli(&s,"instr Material Plywood")
	cli(&s,"instr Color 2873BD")
	step(&s,Cmd_Instr{action=.Arrow,delta={40,125,0}})
	step(&s,Cmd_Instr{action=.Note,text="Part",delta={225,120,0}})
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Transform canvas Rotate 0 15")
	cli(&s,"instr Transform canvas Spacing 0 1.25")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,"instr Transform canvas Align 2 0")
	testing.expect(t,doc.objects[1].pos.y+15 == doc.objects[2].pos.y+12)
	step(&s,Cmd_Save_Project{path="transform.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="transform.plyp"})
	testing.expect(t,math.abs(doc.views[0].roll-math.PI/12)<1e-6 && instr_tile(a,0,{}).poses[0].rotation.z > 0.7)
	testing.expect(t,doc.objects[1].scale == 1.25 && doc.objects[1].angle > 0)
	step(&s,Cmd_Render_PNG{"transform.png",1280,720,""})
	step(&s,Cmd_Instr_PDF{path="transform.pdf",dpi=150})
}

@(test)
integration_instructions_sequence :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/sequence") { return }
	defer scenario_end(&s,".build/state_sequence.json",2,3,23,false)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Color,text="C23A42"})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Instr{action=.Hide})
	step(&s,Cmd_Instr{action=.Select,id=2})
	testing.expect(t,len(doc.steps) == 2 && len(doc.keys) == 3)
	testing.expect(t,instr_tile(a,0,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,instr_tile(a,1,{}).poses[0].offset.w == 0xc23a42)
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.Paginate})
	original := doc.views[2]
	step(&s,Cmd_Instr{action=.Earlier})
	testing.expect(t,instr_tile(a,0,{}).flags[1] & BODY_FLAG_HIDDEN == 0)
	testing.expect(t,doc.views[1] == original && instr_number_text(instr_number(doc,1)) == "1b")
	step(&s,Cmd_Instr{action=.Later})
	testing.expect(t,doc.views[2] == original)
	step(&s,Cmd_Instr{action=.Select_Siblings})
	testing.expect(t,!doc.selected[0] && doc.selected[1] && doc.selected[2])
	step(&s,Cmd_Instr{action=.Remove_View})
	testing.expect(t,len(doc.views) == 2 && len(doc.overrides) == 2)
	testing.expect(t,!instr_apply(a,Cmd_Instr{action=.Remove_View}))
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Instr{action=.Merge_Next})
	testing.expect(t,len(doc.steps) == 1 && len(doc.views) == 3 && len(doc.keys) == 3)
	step(&s,Cmd_Save_Project{path="sequence.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="sequence.plyp"})
	testing.expect(t,instr_number_text(instr_number(doc,2)) == "1c")
	step(&s,Cmd_Render_PNG{"sequence.png",1280,720,""})
	step(&s,Cmd_Instr_PDF{path="sequence.pdf",dpi=150})
}

@(test)
integration_instructions_appearance :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/appearance") { return }
	defer scenario_end(&s,".build/state_appearance.json",2,3,23,false)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.Select,id=1,add=true})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Color D24D32")
	cli(&s,"instr Material Metal")
	testing.expect_value(t,len(doc.overrides),4)
	testing.expect(t,!instr_apply(a,Cmd_Instr{action=.Color,text="bad hex"}))
	step(&s,Cmd_Instr{action=.Ghost})
	step(&s,Cmd_Instr{action=.Reset})
	for o in doc.overrides {
		testing.expect(t,o.view != 2 && o.color == 0x1d24d32 && o.material == .Metal && o.visibility == 0)
	}
	step(&s,Cmd_Instr{action=.Reset_Appearance})
	testing.expect_value(t,len(doc.overrides),0)
	step(&s,Cmd_Undo{})
	testing.expect_value(t,len(doc.overrides),4)
	key :: proc(a: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(a,{key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	old := doc.views[1].camera
	key(a,{vk='C',scan=46})
	key(a,{vk='3',scan=4})
	_,_,fwd := camera_basis(doc.views[0].camera)
	testing.expect(t,fwd.z < -0.999 && doc.views[1].camera == old && doc.views[0].camera == doc.views[2].camera)
	step(&s,Cmd_Instr{action=.Frame})
	step(&s,Cmd_Instr{action=.Paginate})
	step(&s,Cmd_Save_Project{path="appearance.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="appearance.plyp"})
	testing.expect_value(t,len(doc.overrides),4)
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Begin_Color,text="Auto"})
	for ch in "#000000" { key(a,{char_rune=ch}) }
	testing.expect(t,instr_tile(a,0,{},true).poses[0].offset.w == 0)
	testing.expect(t,instr_tile(a,0,{}).poses[0].offset.w == 0xd24d32)
	key(a,{vk=VK_ESCAPE})
	testing.expect(t,!doc.editing_color && len(doc.overrides) == 4)
	step(&s,Cmd_Instr{action=.Begin_Color,text="Auto"})
	for ch in "#3085B2" { key(a,{char_rune=ch}) }
	key(a,{vk=VK_SPACE,ctrl=true})
	tile := instr_tile(a,0,{})
	testing.expect(t,tile.poses[0].offset.w == 0x3085b2 && tile.poses[0].pivot.w == 11)
	testing.expect(t,instr_tile(a,1,{}).poses[0].pivot.w == 0)
	step(&s,Cmd_Render_PNG{"appearance.png",1600,900,""})
	testing.expect(t,rect_height(a.ui.design_rect) > 0 && rect_width(a.ui.design_rect) > 0)
	step(&s,Cmd_Instr{action=.Begin_Color,text="#3085B2"})
	step(&s,Cmd_Render_PNG{"picker.png",1280,720,""})
	key(a,{vk=VK_ESCAPE})
	step(&s,Cmd_Instr_PDF{path="appearance.pdf",dpi=150})
}

@(test)
integration_instructions_pages :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/pages") { return }
	defer scenario_end(&s,".build/state_pages.json",2,3,23,false)
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	doc := &s.app.instr
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Instr{action=.Paginate})
	step(&s,Cmd_Instr{action=.Duplicate})
	cli(&s,"instr Place 1")
	testing.expect(t,doc.views[0].pos.x == 58 && doc.views[1].pos.x == 258)
	cli(&s,"instr Page_Format 1 A4_Portrait")
	cli(&s,"instr Reflow 1 Pair")
	testing.expect(t,doc.views[1].pos.y > doc.views[0].pos.y && instr_host(doc,{209,296}) == 1 && instr_host(doc,{211,1}) == 0)
	before := doc.views[0]
	testing.expect(t,!instr_apply(&s.app,{action=.Reflow,id=1,grid=.Hero}) && doc.views[0] == before)
	cli(&s,"instr Layout_Lock 1 on")
	testing.expect(t,!instr_apply(&s.app,{action=.Reflow,id=1,grid=.Four}))
	step(&s,Cmd_Undo{})
	testing.expect(t,!doc.objects[0].layout_locked)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Add_Page 300 0")
	cli(&s,"instr Add_Page 760 0")
	cli(&s,"instr Page_Format 3 Letter_Landscape")
	cli(&s,"instr Note Tip 780 20")
	cli(&s,"instr Edit_Note 3 Revised")
	step(&s,Cmd_Save_Project{path="pages.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="pages.plyp"})
	testing.expect(t,doc.objects[0].layout_locked && doc.objects[0].grid == .Pair && doc.objects[0].format == .A4_Portrait)
	cli(&s,"instr Select_Object 2")
	cli(&s,"instr Select_Object 0 add")
	mask,n := instr_print_selection(doc,{selected=true})
	testing.expect(t,n == 2 && mask[1] && mask[3] && !mask[2])
	for invalid in ([]string{"0","4","2-1","2-","1,4","1-2-3"}) {
		_,count := instr_print_selection(doc,{pages=invalid})
		testing.expect(t,count == 0,invalid)
	}
	cli(&s,"instr Preflight")
	cli(&s,"instr_pdf subset.pdf 150 3,1-1,3 strict")
	data,err := os.read_entire_file(".build/out/pages/subset.pdf",context.temp_allocator)
	testing.expect(t,err == nil && strings.contains(string(data),"/Count 2") && strings.contains(string(data),"/MediaBox [0 0 595.275") && strings.contains(string(data),"/MediaBox [0 0 792.000") && strings.contains(string(data),"f*\n"))
	testing.expect(t,string(doc.objects[3].text[:7]) == "Revised")
	step(&s,Cmd_Instr{action=.Fit})
	step(&s,Cmd_Render_PNG{"pages.png",1440,800,""})
	cli(&s,"instr Layout_Lock 1 off")
	cli(&s,"instr Page_Format 1 Booklet")
	cli(&s,"instr Select 2")
	cli(&s,"instr Place 2")
	cli(&s,"instr Reflow 1 Hero")
	cli(&s,"instr Note Assemble 16 165")
	cli(&s,"instr Arrow 133 160")
	cli(&s,"instr_pdf hero.pdf 150 1 strict")
	cli(&s,"instr_png page.png 150 1 strict")
	png,read_err := os.read_entire_file(".build/out/pages/page.png",context.temp_allocator)
	testing.expect(t,read_err == nil && len(png) > 24 && string(png[16:24]) == "\x00\x00\x09\x3a\x00\x00\x04\x9d")
	// Keep a pending publication at the commit boundary while the live page changes.
	job := &s.app.export_job
	job^ = {in_flight=true,path=".build/out/pages/page.png",print={page_count=1}}
	defer job^ = {}
	previous := doc.views[0].pos
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Instr{action=.Move,delta={5,0,0}})
	testing.expect(t,doc.views[0].pos.x == previous.x+5)
	step(&s,Cmd_Instr{action=.Cancel_Print})
	testing.expect(t,!instr_print_commit(job,nil))
	after,after_err := os.read_entire_file(job.path,context.temp_allocator)
	testing.expect(t,after_err == nil && string(after) == string(png))
}

@(test)
integration_instructions_bulk :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/instructions_bulk") { return }
	defer scenario_end(&s, ".build/state_instructions_bulk.json", 2, 3, 23, false)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Switch_Studio{.Instructions})
	step(&s, Cmd_Instr{action = .Note, text = "Loose", delta = {-10, -15, 0}})
	step(&s, Cmd_Save_Project{path = "objects.plyp"})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Project{path = "objects.plyp"})
	step(&s, Cmd_Instr{action = .Move_Object, id = 0, delta = {25, 30, 0}})
	step(&s, Cmd_Instr{action = .Add_Page, delta = {0, 0, 0}})
	step(&s, Cmd_Instr{action = .Move_Object, id = 0, delta = {5, 5, 0}})
	step(&s, Cmd_Instr_PDF{path="notes.pdf",dpi=150})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Switch_Studio{.Instructions})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Instr{action = .New_Step})
	step(&s, Cmd_Instr{action = .New_Step})
	step(&s, Cmd_Instr{action = .New_Step})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{3, 3, 0, 0})
	step(&s, Cmd_Instr{action = .Select, id = 1, add = false})
	step(&s, Cmd_Instr{action = .Duplicate})
	step(&s, Cmd_Instr{action = .Select, id = 2, add = true})
	step(&s, Cmd_Instr{action = .Cycle, delta = {1, 0, 0}})
	step(&s, Cmd_Instr{action = .Cycle, delta = {-1, 0, 0}})
	step(&s, Cmd_Instr{action = .Begin})
	step(&s, Cmd_Instr{action = .Orbit, delta = {0.1, 0.2, 0.3}})
	step(&s, Cmd_Instr{action = .Pan, delta = {0.04, -0.05, 0}})
	step(&s, Cmd_Instr{action = .Finish})
	step(&s, Cmd_Instr{action = .Begin})
	step(&s, Cmd_Instr{action = .Orbit, delta = {-1, 0, 0}})
	step(&s, Cmd_Instr{action = .Cancel})
	step(&s, Cmd_Select_Part{2, false})
	step(&s, Cmd_Instr{action = .Hide})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 2, 0})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 0, 0})
	step(&s, Cmd_Redo{})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 2, 0})
	step(&s, Cmd_Instr{action = .Paginate})
	step(&s, Cmd_Save_Project{path = "instructions.plyp"})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Project{path = "instructions.plyp"})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 2, 1})
	step(&s, Cmd_Instr{action = .Select, id = 1, add = false})
	step(&s, Cmd_Render_PNG{"steps.png", 1280, 720, ""})
	step(&s, Cmd_Instr{action = .All})
	step(&s, Cmd_Select_Part{2, false})
	step(&s, Cmd_Instr{action = .Show})
	step(&s, Cmd_Render_PNG{"views.png", 1280, 720, ""})
	step(&s, Cmd_Instr_PDF{path="assembly.pdf",dpi=150})
	step(&s, Cmd_Instr{action = .Select, id = 4, add = false})
	step(&s, Cmd_Instr{action = .Move, delta = {207, -5, 0}})
	cli(&s, "expect_position 4 465 3")
	step(&s, Cmd_Undo{})
	cli(&s, "expect_position 4 258 8")
	step(&s, Cmd_Redo{})
	cli(&s, "expect_position 4 465 3")
	step(&s, Cmd_Instr{action = .Move_Object, id = 0, delta = {-80, -40, 0}})
	cli(&s, "expect_position 4 465 3")
	cli(&s, "expect_position 3 178 68")
	step(&s, Cmd_Instr{action = .Note, text = "Check", delta = {345, -71, 0}})
	step(&s, Cmd_Instr{action = .Arrow, delta = {321, 88, 0}})
	step(&s, Cmd_Instr{action = .Move_Object, id = 2, delta = {35, 10, 0}})
	step(&s, Cmd_Save_Project{path = "freeform.plyp"})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Project{path = "freeform.plyp"})
	cli(&s, "expect_position 4 465 3")
	cli(&s, "expect_position 3 178 68")
	step(&s, Cmd_Instr{action = .Fit})
	step(&s, Cmd_Render_PNG{"freeform.png", 1600, 900, ""})
	step(&s, Cmd_Instr{action = .Add_Page, delta = {-100, -350, 0}})
	step(&s, Cmd_Instr{action = .Note, text = "Title", delta = {-80, -300, 0}})
	step(&s, Cmd_Instr_PDF{path="freeform.pdf",dpi=150})
	step(&s, Cmd_Instr{action = .Paginate})
	cli(&s, "expect_position 3 178 68")
	cli(&s, "expect_position 4 430 8")
}

@(test)
integration_diagnostics :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/diagnostics") { return }
	defer scenario_end(&s, ".build/state_diagnostics.json", 3, 3, 23, false)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	cli(&s, "diag_dump .build/out/diagnostics/headless_diag minidump")

	rep, rep_err := os.read_entire_file(".build/out/diagnostics/headless_diag.txt", context.temp_allocator)
	testing.expect(t, rep_err == nil && strings.contains(string(rep), "Ply-Pilot Diagnostic / Crash Report") &&
	                  strings.contains(string(rep), "--- Stack Trace") &&
	                  strings.contains(string(rep), "Last Command:"))
	dmp, dmp_err := os.read_entire_file(".build/out/diagnostics/headless_diag.dmp", context.temp_allocator)
	testing.expect(t, dmp_err == nil && len(dmp) >= 32 && string(dmp[:4]) == "MDMP")
}

@(test)
integration_gpu_3d_scores :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/gpu_scores") { return }
	defer scenario_end(&s, ".build/state_gpu_scores.json", 5, 3, 23, false)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	part_pos: Vec2_f64
	for &it in s.app.vector_space.items {
		if it.kind == .Part {
			part_pos = it.pos_mm + it.size_mm * 0.5
			break
		}
	}
	// Add a Score line and a closed Engrave circle directly over the flat part
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Layer, layer = .Score})
	step(&s, Cmd_Draw{action = .Point, p = part_pos - {10, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = part_pos + {10, 0}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Circle})
	step(&s, Cmd_Draw{action = .Layer, layer = .Engrave})
	step(&s, Cmd_Draw{action = .Point, p = part_pos, free = true})
	step(&s, Cmd_Draw{action = .Point, p = part_pos + {5, 0}, free = true})

	snap := app_get_snapshot(&s.app)
	testing.expect(t, snap != nil)
	// Force GPU mode on the score job and run inline to verify GPU buffers + D3D11 rendering
	rp := app_build_render_params(&s.app, nil, nil)
	rp.has_design_rect = true
	rp.design_rect = {0, 0, 800, 600}
	s.app.scores.key = {}
	score_refresh(&s.app, snap, &rp)
	testing.expect(t, len(s.app.scores.parts) > 0 && len(s.app.scores.curves) >= 2)
	s.app.scores.gpu_mode = true
	s.app.scores.body_count = len(snap.model.bodies)
	lane_run_inline(score_worker, &s.app.scores)
	testing.expect(t, len(s.app.scores.vertices) == 0)
	testing.expect(t, len(s.app.scores.gpu_parts) >= 1)
	testing.expect(t, len(s.app.scores.gpu_links) >= len(snap.model.bodies))
	testing.expect(t, len(s.app.scores.gpu_curves) >= 3)
	testing.expect(t, len(s.app.scores.gpu_cells) > 0 && len(s.app.scores.gpu_ids) > 0)
	testing.expect(t, s.app.scores.gpu_parts[0].fill_count >= 1)

	// Render a frame with GPU 3D scores bound to verify D3D11 shader execution
	if s.app.renderer.initialized {
		score_commit_live(&s.app.scores, snap.generation)
		score_publish_live(&s.app.scores, snap, &rp)
		render_draw_frame(&s.app.renderer, &rp)
		testing.expect(t, s.app.renderer.score_link_count == u32(len(rp.score_gpu.links)))

		// Verify zero 3D flicker: while an edit invalidates scores or a drag is active,
		// score_refresh must keep publishing the previous valid live GPU markings.
		s.app.vector_space.revision += 1
		s.app.vec_transform_active = true
		s.app.headless = false
		rp2 := app_build_render_params(&s.app, nil, nil)
		rp2.has_design_rect = true
		rp2.design_rect = {0, 0, 800, 600}
		score_refresh(&s.app, snap, &rp2)
		s.app.headless = true
		s.app.vec_transform_active = false
		testing.expect(t, len(rp2.score_gpu.links) == len(rp.score_gpu.links) && len(rp2.score_gpu.parts) >= 1)
	}
}

}
