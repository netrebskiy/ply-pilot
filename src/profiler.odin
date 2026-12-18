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
	background_projection, post_ui, commands: f64,
	gpu_fill, projection_pending, software_renderer: bool,
	moving_items, affected_parts: int,
	filter, source: int,
	displayed_generation: u64,
	queued, dispatched, staged: bool,
	desired, displayed: Vec2_f64,
	gpu_preview, retained_canvas: bool,
	cache_miss: string,
	tool: Draw_Tool,
	items, bytes, draws, mode: int,
	projected_bytes, stroke_bytes, ui_bytes, projected_instances: int,
	pan: Vec2_f64,
	width, height, zoom, dx, dy, wheel: f32,
	reuse, design, transforming: bool,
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
	header := "frame,interval_ms,cpu_ms,gpu_frame,gpu_ms,present_ms,input_ms,ui_ms,vector_ms,outliner_ms,inspector_ms,submit_ms,other_ms,items,upload_bytes,draws,vector_reuse,design_reuse,transform,width,height,zoom,mouse_dx,mouse_dy,wheel,pan_x,pan_y,mode,params_ms,design_submit_ms,vector_submit_ms,projection_ms,fill_ms,contour_ms,replication_ms,vector_geometry_ms,gpu_preview,cache_miss_reason,moving_items,affected_parts,tool,retained_canvas,background_projection_ms,gpu_fill,projection_pending,post_ui_ms,late_commands_ms,projected_bytes,stroke_bytes,ui_bytes,projected_instances,software_renderer,edit_filter,source_id,displayed_generation,projection_queued,projection_dispatched,staged,desired_dx,desired_dy,displayed_dx,displayed_dy\n"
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
				line := fmt.bprintf(buffer[used:], "%d,%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%d,%d,%t,%t,%t,%.0f,%.0f,%.6f,%.2f,%.2f,%.2f,%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%t,%s,%d,%d,%v,%t,%.4f,%t,%t,%.4f,%.4f,%d,%d,%d,%d,%t,%d,%d,%d,%t,%t,%t,%.6f,%.6f,%.6f,%.6f\n",
					s.frame,s.interval,s.cpu,s.gpu_frame,s.gpu,s.present,s.input,s.ui,s.vector,s.tree,s.inspector,s.submit,s.other,
					s.items,s.bytes,s.draws,s.reuse,s.design,s.transforming,s.width,s.height,s.zoom,s.dx,s.dy,s.wheel,s.pan.x,s.pan.y,s.mode,s.params,s.design_submit,s.vector_submit,
					s.projection,s.fill,s.contour,s.replication,s.geometry,s.gpu_preview,s.cache_miss,s.moving_items,s.affected_parts,s.tool,s.retained_canvas,s.background_projection,s.gpu_fill,s.projection_pending,s.post_ui,s.commands,
					s.projected_bytes,s.stroke_bytes,s.ui_bytes,s.projected_instances,s.software_renderer,
					s.filter,s.source,s.displayed_generation,s.queued,s.dispatched,s.staged,s.desired.x,s.desired.y,s.displayed.x,s.displayed.y)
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
	s.software_renderer = app.renderer.software
	s.cpu, s.gpu, s.present = app.last_frame_ms-r.present_ms, r.gpu_frame == 0 ? -1 : r.gpu_ms, r.present_ms
	s.ui, s.submit = r.ui_ms, r.submit_ms
	s.design_submit, s.vector_submit = r.design_submit_ms, r.vector_submit_ms
	s.other = s.cpu-s.input-s.ui-s.submit-s.params-s.post_ui-s.commands
	s.items, s.bytes, s.draws = len(app.vector_space.items), r.vector_bytes, r.vector_draws
	s.projected_bytes,s.stroke_bytes,s.ui_bytes,s.projected_instances = r.projected_bytes,r.stroke_bytes,r.ui_bytes,r.projected_instances
	s.pan = app.vector_space.pan_mm
	s.mode = int(app.vec_transform_mode)
	s.gpu_preview,s.tool = app.gpu_preview,app.draw.tool
	if p.recording {
		c := &app.vector_cache.artwork
		s.staged = app.rebuild_requested
		s.dispatched = s.staged ? app.rebuild != nil && app.rebuild.dispatched : c.awaiting_projection
		s.queued = s.staged ? !s.dispatched : c.projection_queued
		s.displayed_generation = app.ui.draw_list.projected_generation
		s.displayed = c.visible_pose.drag
		if app.vec_transform_active {
			s.moving_items,s.source = p.gesture.x,p.gesture.y
			s.desired = draw_projection_pose(app).drag
		}
	}
	s.width, s.height, s.zoom = input.viewport_w, input.viewport_h, app.vector_space.zoom
	s.dx, s.dy, s.wheel = input.mouse_delta.x, input.mouse_delta.y, input.mouse_wheel
	s.reuse, s.design, s.transforming = reuse, r.design_reused, app.vec_transform_active
	p.history[p.count%len(p.history)] = s
	p.count += 1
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
	last: Profile_Sample
	if p.count > 0 { last = p.history[(p.count-1)%len(p.history)] }
	fps := last.interval > 0 ? 1000/last.interval : 0
	ui_label(ui, fmt.tprintf("UI thread   %.1f FPS###debug_title_%d", fps, panel_id))
	names := [3]string{"CPU", "GPU", "Present"}
	colors := [3]u32{pack_rgba8(87,185,255,255), pack_rgba8(109,218,168,255), pack_rgba8(250,184,88,255)}
	for name, k in names {
		values := make([]f32, len(p.history), context.temp_allocator)
		peak := f32(0)
		for i in 0 ..< min(p.count,len(values)) {
			s := p.history[(p.count-1-i)%len(p.history)]
			v := f32(k == 0 ? s.cpu : k == 1 ? s.gpu : s.present)
			// GPU timestamps arrive later. Plot them against the originating frame.
			index := i
			if k == 1 {
				if s.gpu_frame == 0 || s.gpu_frame > last.frame { continue }
				index = int(last.frame-s.gpu_frame)
				if index >= len(values) { continue }
			}
			values[index] = v
			peak = max(peak,v)
		}
		latest := values[0]
		if k == 1 { latest = f32(app.renderer.profile.gpu_ms) }
		label := ui_label(ui,fmt.tprintf("%s   %.2f ms      Peak %.2f ms###prof_label_%d_%d",name,latest,peak,panel_id,k))
		label.text_color = colors[k]
		graph := ui_make_box(ui,fmt.tprintf("###prof_graph_%d_%d",panel_id,k),{.Draw_Background})
		graph.pref_size = {ui_pct(1,1),ui_px(44,1)}
		graph.bg_color = pack_rgba8(12,14,18,255)
		graph.histogram = values
		scale := max(peak, k == 0 ? f32(8) : f32(1))
		for &v in values { v = max(v,0)/scale }
		graph.text_color = colors[k]
	}
	state := p.failed ? "Write failed" : p.recording ? "Recording" : p.writer != nil ? "Saving" : "Ready"
	ui_label(ui, fmt.tprintf("%s   %d dropped###profile_state_%d", state, p.dropped, panel_id), true)
	action := p.recording ? "Stop profiling" : "Start profiling"
	if (p.recording || p.writer == nil) && ui_button(ui, fmt.tprintf("%s###prof_control_%d", action, panel_id), 0, true).clicked {
		app_push_command(app, Cmd_Profiler{p.recording ? .Stop : .Start})
	}
	ui_label(ui, fmt.tprintf(".build/logs###prof_path_%d", panel_id), true)
}
