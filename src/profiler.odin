package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:thread"

Profile_Sample :: struct {
	frame, gpu_frame: u64,
	interval, cpu, gpu, present, input, ui, vector, tree, inspector, submit, other: f64,
	params, design_submit, vector_submit: f64,
	projection, fill, contour, replication, geometry: f64,
	post_ui, commands: f64,
	software_renderer: bool,
	moving_items, affected_parts: int,
	filter, source: int,
	desired: Vec2_f64,
	gpu_preview: bool,
	cache_miss: string,
	tool: Draw_Tool,
	items, bytes, draws, mode: int,
	stroke_bytes, ui_bytes: int,
	stroke_records, stroke_instances: int,
	gpu_fill, gpu_stroke: f64,
	linked_strokes, linked_fills, linked_draws, ref_bytes: int,
	pan: Vec2_f64,
	width, height, zoom, dx, dy, wheel: f32,
	reuse, design, transforming: bool,
	event: string,
	spatial: f64,
	candidates: int,
}

Profile_Writer :: struct {
	rows: [4096]Profile_Sample,
	produced, consumed: int,
	stop, done, failed, headless: bool,
	wake: sync.Sema,
}

Session_Profiler :: struct {
	recording, failed: bool,
	previous: Timer,
	gesture: [2]int, // Participant count and first source ID, captured at begin.
	sample: Profile_Sample,
	history: [120]Profile_Sample,
	count, dropped: int,
	frozen: bool,
	age: int,
	writer: ^Profile_Writer,
	worker: ^thread.Thread,
}

// Only the writer touches the filesystem or formats CSV. A slow disk may drop
// samples but cannot stall a frame. Publish complete rows with release/acquire.
profile_write :: proc(t: ^thread.Thread) {
	w := cast(^Profile_Writer)t.data
	defer intrinsics.atomic_store_explicit(&w.done, true, .Seq_Cst)
	w.failed = true
	root, err := os.get_executable_directory(context.temp_allocator)
	if err != nil { return }
	dir := fmt.tprintf("%s/logs", root)
	if filepath.base(root) == "build" { dir = fmt.tprintf("%s/../.build/logs", root) }
	_ = os.make_directory_all(dir)
	f, ferr := os.create_temp_file(dir, w.headless ? "headless-*.csv" : "profile-*.csv")
	if ferr != nil { return }
	defer os.close(f)
	header := "frame,interval_ms,cpu_ms,gpu_frame,gpu_ms,present_ms,input_ms,ui_ms,vector_ms,outliner_ms,inspector_ms,submit_ms,other_ms,items,upload_bytes,draws,vector_reuse,design_reuse,transform,width,height,zoom,mouse_dx,mouse_dy,wheel,pan_x,pan_y,mode,params_ms,design_submit_ms,vector_submit_ms,projection_ms,fill_ms,contour_ms,replication_ms,vector_geometry_ms,gpu_preview,cache_miss_reason,moving_items,affected_parts,tool,post_ui_ms,late_commands_ms,stroke_bytes,ui_bytes,software_renderer,edit_filter,source_id,desired_dx,desired_dy,event,spatial_ms,candidates,stroke_records,stroke_instances,gpu_fill_ms,gpu_stroke_ms,linked_strokes,linked_fills,linked_draws,reference_bytes\n"
	n, e := os.write(f, transmute([]u8)header)
	if e != nil || n != len(header) { return }
	buffer: [65536]u8
	read := 0
	for {
		sync.sema_wait(&w.wake)
		stop := intrinsics.atomic_load_explicit(&w.stop, .Seq_Cst)
		end := intrinsics.atomic_load_explicit(&w.produced, .Acquire)
		for read < end {
			used := 0
			for read < end && used < len(buffer)-1024 {
				s := w.rows[read%len(w.rows)]
				line := fmt.bprintf(buffer[used:], "%d,%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%d,%d,%t,%t,%t,%.0f,%.0f,%.6f,%.2f,%.2f,%.2f,%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%t,%s,%d,%d,%v,%.4f,%.4f,%d,%d,%t,%d,%d,%.6f,%.6f,%s,%.4f,%d,%d,%d,%.4f,%.4f,%d,%d,%d,%d\n",
					s.frame,s.interval,s.cpu,s.gpu_frame,s.gpu,s.present,s.input,s.ui,s.vector,s.tree,s.inspector,s.submit,s.other,
					s.items,s.bytes,s.draws,s.reuse,s.design,s.transforming,s.width,s.height,s.zoom,s.dx,s.dy,s.wheel,s.pan.x,s.pan.y,s.mode,s.params,s.design_submit,s.vector_submit,
					s.projection,s.fill,s.contour,s.replication,s.geometry,s.gpu_preview,s.cache_miss,s.moving_items,s.affected_parts,s.tool,s.post_ui,s.commands,
					s.stroke_bytes,s.ui_bytes,s.software_renderer,s.filter,s.source,s.desired.x,s.desired.y,
					s.event,s.spatial,s.candidates,s.stroke_records,s.stroke_instances,s.gpu_fill,s.gpu_stroke,s.linked_strokes,s.linked_fills,s.linked_draws,s.ref_bytes)
				used += len(line)
				read += 1
			}
			intrinsics.atomic_store_explicit(&w.consumed, read, .Release)
			size, write_err := os.write(f, buffer[:used])
			if write_err != nil || size != used { return }
		}
		if stop { break }
	}
	w.failed = os.flush(f) != nil
}

profile_finish :: proc(p: ^Session_Profiler, shutdown: bool) {
	w := p.writer
	if w == nil { return }
	if shutdown && p.recording {
		intrinsics.atomic_store_explicit(&w.stop, true, .Seq_Cst)
		sync.sema_post(&w.wake, 1)
	}
	if !shutdown && !intrinsics.atomic_load_explicit(&w.done, .Seq_Cst) { return }
	thread.join(p.worker)
	thread.destroy(p.worker)
	p.failed = w.failed
	p.recording = false
	free(w)
	p.worker, p.writer = nil, nil
}

profile_control :: proc(app: ^App_State, cmd: Cmd_Profiler) -> bool {
	p := &app.profiler
	profile_finish(p, false)
	switch cmd.action {
	case .Freeze: p.frozen,p.age = !p.frozen && p.count > 0,0
	case .Inspect:
		if cmd.age < 0 || cmd.age >= min(p.count,len(p.history)) { return false }
		p.frozen,p.age = true,cmd.age
	case .Start:
		if p.writer != nil { return p.recording }
		p.worker = thread.create(profile_write)
		if p.worker == nil { p.failed = true; return false }
		p.writer = new(Profile_Writer)
		p.writer.headless = app.headless
		p.worker.data = p.writer
		p.recording, p.failed, p.dropped = true, false, 0
		thread.start(p.worker)
	case .Stop:
		if p.recording {
			p.recording = false
			intrinsics.atomic_store_explicit(&p.writer.stop, true, .Seq_Cst)
			sync.sema_post(&p.writer.wake, 1)
		}
	}
	return true
}

profile_begin :: proc(p: ^Session_Profiler, now: Timer) {
	profile_finish(p, false)
	p.sample = {}
	if p.count > 0 { p.sample.interval = timer_elapsed_ms(p.previous) }
	p.previous = now
}

profile_record :: proc(app: ^App_State, input: UI_Input, reuse: bool) {
	p := &app.profiler
	r := app.renderer.profile
	s := p.sample
	s.frame, s.gpu_frame = r.frame, r.gpu_frame
	s.gpu_fill, s.gpu_stroke = r.gpu_fill_ms, r.gpu_stroke_ms
	s.linked_strokes,s.linked_fills,s.linked_draws,s.ref_bytes = r.linked_strokes,r.linked_fills,r.linked_draws,r.ref_bytes
	s.software_renderer = app.renderer.software
	s.cpu, s.gpu, s.present = app.last_frame_ms-r.present_ms, r.gpu_frame == 0 ? -1 : r.gpu_ms, r.present_ms
	s.ui, s.submit = r.ui_ms, r.submit_ms
	s.design_submit, s.vector_submit = r.design_submit_ms, r.vector_submit_ms
	s.other = s.cpu-s.input-s.ui-s.submit-s.params-s.post_ui-s.commands
	s.items, s.bytes, s.draws = vector_space_total_count(&app.vector_space), r.vector_bytes, r.vector_draws
	s.stroke_bytes, s.ui_bytes = r.stroke_bytes, r.ui_bytes
	s.stroke_records, s.stroke_instances = len(app.k3.overlays[0].samples)+len(app.k3.slots), r.stroke_instances
	s.pan = app.vector_space.pan_mm
	s.mode = int(app.vec_transform_mode)
	s.gpu_preview,s.tool = app.preview.gpu_active,app.draw.tool
	if input.key_count > 0 && input.keys[0].vk == VK_TAB && s.event == "Tool" { s.event = "Tab" }
	if input.mouse_left_up && s.event == "Commit" { s.event = "Release / Commit" }
	if s.event == "" {
		if input.mouse_left_up { s.event = "Release" }
		else if input.mouse_left_dn { s.event = "Press" }
		else if input.focus_lost { s.event = "Cancel" }
		else if app.design_orbiting { s.event = "Orbit" }
		else if input.key_count > 0 && input.keys[0].vk == VK_ESCAPE { s.event = "Escape" }
		else if app.vec_transform_active { s.event = "Drag" }
	}
	if app.vec_transform_active || s.event == "Commit" || s.event == "Release / Commit" {
		s.moving_items,s.source = p.gesture.x,p.gesture.y
		s.desired = app.draw.tool == .Nodes ? app.draw.preview.drag : app.preview.delta_mm
	}
	s.width, s.height, s.zoom = input.viewport_w, input.viewport_h, app.vector_space.zoom
	s.dx, s.dy, s.wheel = input.mouse_delta.x, input.mouse_delta.y, input.mouse_wheel
	s.reuse, s.design, s.transforming = reuse, r.design_reused, app.vec_transform_active
	if !p.frozen {
		p.history[p.count%len(p.history)] = s
		p.count += 1
	}
	if !p.recording { return }
	w := p.writer
	i := intrinsics.atomic_load_explicit(&w.produced, .Relaxed)
	if i-intrinsics.atomic_load_explicit(&w.consumed, .Acquire) >= len(w.rows) {
		p.dropped += 1
		return
	}
	w.rows[i%len(w.rows)] = s
	intrinsics.atomic_store_explicit(&w.produced, i+1, .Release)
	if (i+1)%32 == 0 { sync.sema_post(&w.wake, 1) }
}

profile_panel :: proc(app: ^App_State, panel_id: u32) {
	p, ui := &app.profiler, &app.ui
	panel := ui_make_box(ui, fmt.tprintf("###profiler_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
	panel.pref_size = {ui_pct(1, 0), ui_pct(1, 0)}
	panel.child_layout_axis = .Y
	panel.padding, panel.gap = {10, 10}, 6
	_ = ui_signal_from_box(ui, panel)
	ui_push_parent(ui, panel)
	defer ui_pop_parent(ui)
	n := min(p.count,len(p.history))
	at := p.age
	rows := make([]Profile_Sample,n,context.temp_allocator)
	for &s,i in rows { s = p.history[(p.count-1-i)%len(p.history)] }
	// GPU queries complete asynchronously. Missing samples remain gaps.
	gpu := make([]f64,n,context.temp_allocator)
	fill,stroke := f64(-1),f64(-1)
	for &v in gpu { v = -1 }
	for s in rows {
		if s.gpu_frame == 0 || s.gpu_frame > rows[0].frame { continue }
		i := int(rows[0].frame-s.gpu_frame)
		if i < n && rows[i].frame == s.gpu_frame {
			gpu[i] = s.gpu
			if i == at { fill,stroke = s.gpu_fill,s.gpu_stroke }
		}
	}
	last: Profile_Sample
	if n > 0 { last = rows[at] }
	fps := last.interval > 0 ? 1000/last.interval : 0
	ui_label(ui,fmt.tprintf("Frame %d    %.1f FPS    %s###prof_title_%d",last.frame,fps,last.event,panel_id))
	if ui_button(ui,fmt.tprintf("%s###prof_hold_%d",p.frozen ? "Resume timeline" : "Freeze timeline",panel_id)).clicked {
		app_push_command(app,Cmd_Profiler{action=.Freeze})
	}
	ui_label(ui,fmt.tprintf("Strokes %d    instances %d###prof_strokes_%d",last.stroke_records,last.stroke_instances,panel_id))
	ui_label(ui,fmt.tprintf("Linked %d strokes    %d fills    %d draws###prof_linked_%d",last.linked_strokes,last.linked_fills,last.linked_draws,panel_id))
	ui_label(ui,fmt.tprintf("Select a column   /   4 and 6.94 ms###budgets_%d",panel_id),true)
	names := [?]string{"Frame interval","CPU","Input","UI","Canvas","Commands","Submit","GPU","Present","Spatial queries","Projection CPU","Fill","Upload KiB","Events"}
	tags := [?]UI_Theme_Tag{.Text,.Selection_Outline,.Axis_Y,.Axis_Z,.Text_Accent,.Warning,.Axis_X,.Success,.Warning,.Axis_Z,.Text_Accent,.Success,.Axis_Z,.Text}
	for name,k in names {
		values := make([]f32,len(p.history),context.temp_allocator)
		peak := f32(0)
		for s,i in rows {
			v := [12]f64{s.interval,s.cpu,s.input,s.ui,s.vector,s.commands,s.submit,gpu[i],s.present,s.spatial,s.projection,s.fill}
			if k < len(v) { values[i] = max(0,f32(v[k])) }
			else if k == 12 { values[i] = f32(s.bytes+s.stroke_bytes+s.ui_bytes)/1024 }
			else { values[i] = s.event != "" ? 1 : 0 }
			peak = max(peak,values[i])
		}
		value := fmt.tprintf("%.2f    peak %.2f",values[at],peak)
		if k == 7 && (n == 0 || gpu[at] < 0) { value = "awaiting sample" }
		if k == 7 && fill >= 0 { value = fmt.tprintf("%.2f    fills %.2f    strokes %.2f",gpu[at],fill,stroke) }
		if k == 13 { value = last.event }
		label := ui_label(ui,fmt.tprintf("%s   %s###metric_%d_%d",name,value,panel_id,k),false,1.1)
		label.text_color = ui_theme_color(ui,tags[k])
		graph := ui_make_box(ui,fmt.tprintf("###prof_graph_%d_%d",panel_id,k),{.Draw_Background,.Clickable})
		graph.pref_size = {ui_pct(1,1),ui_px(k < 12 ? 21 : 14,1)}
		graph.bg_color,graph.text_color = ui_theme_color(ui,.Root),label.text_color
		graph.histogram,graph.histogram_cursor = values,at+1
		scale := max(f32(1),peak)
		if k < 12 { scale = 12; graph.histogram_ms = scale }
		for &v in values { v = min(v/scale,1) }
		sig := ui_signal_from_box(ui,graph)
		if n > 0 && (sig.pressed || sig.dragging) && rect_contains(panel.rect,ui.input.mouse_pos) {
			age := int((graph.rect.x1-ui.input.mouse_pos.x)*f32(len(values))/max(1,rect_width(graph.rect)))
			app_push_command(app,Cmd_Profiler{action=.Inspect,age=clamp(age,0,n-1)})
		}
	}
	ui_label(ui,fmt.tprintf("%v %s    source %d    moving %d###prof_tool_%d",last.tool,EDIT_NAMES[clamp(last.filter,0,5)],last.source,last.moving_items,panel_id))
	ui_label(ui,fmt.tprintf("Artwork + strokes %d B    UI %d B###prof_upload_%d",last.stroke_bytes,last.ui_bytes,panel_id))
	ui_label(ui,fmt.tprintf("Query candidates %d###prof_query_%d",last.candidates,panel_id))
	ui_label(ui,fmt.tprintf("Outliner %.2f    inspector %.2f ms###prof_panes_%d",last.tree,last.inspector,panel_id))
	state := p.failed ? "Write failed" : p.recording ? "Recording" : p.writer != nil ? "Saving" : "Ready"
	ui_label(ui, fmt.tprintf("%s   %d dropped###profile_state_%d", state, p.dropped, panel_id), true)
	action := p.recording ? "Stop profiling" : "Start profiling"
	if (p.recording || p.writer == nil) && ui_button(ui, fmt.tprintf("%s###prof_control_%d", action, panel_id), 0, true).clicked {
		app_push_command(app, Cmd_Profiler{action=p.recording ? .Stop : .Start})
	}
	ui_label(ui, fmt.tprintf(".build/logs###prof_path_%d", panel_id), true)
}
