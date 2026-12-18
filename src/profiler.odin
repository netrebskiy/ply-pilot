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
	event: string,
	patched,refit: int,
	spatial: f64,
	candidates: int,
	presentation,reindexed,published,stale: bool,
	preview_path: string,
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
	frozen,invalidation,freshness,experiment_c: bool,
	age,mark_count: int,
	submitted: [512]Vec2,
	submitted_count: int,
	marks: [128]struct { bounds: BBox2_f64, color: UI_Theme_Tag },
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
	header := "frame,interval_ms,cpu_ms,gpu_frame,gpu_ms,present_ms,input_ms,ui_ms,vector_ms,outliner_ms,inspector_ms,submit_ms,other_ms,items,upload_bytes,draws,vector_reuse,design_reuse,transform,width,height,zoom,mouse_dx,mouse_dy,wheel,pan_x,pan_y,mode,params_ms,design_submit_ms,vector_submit_ms,projection_ms,fill_ms,contour_ms,replication_ms,vector_geometry_ms,gpu_preview,cache_miss_reason,moving_items,affected_parts,tool,retained_canvas,background_projection_ms,gpu_fill,projection_pending,post_ui_ms,late_commands_ms,projected_bytes,stroke_bytes,ui_bytes,projected_instances,software_renderer,edit_filter,source_id,displayed_generation,projection_queued,projection_dispatched,staged,desired_dx,desired_dy,displayed_dx,displayed_dy,event,patched,refit,controls_changed,reindexed,published,submission_mismatch,preview_path,spatial_ms,candidates\n"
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
				line := fmt.bprintf(buffer[used:], "%d,%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%d,%d,%t,%t,%t,%.0f,%.0f,%.6f,%.2f,%.2f,%.2f,%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%t,%s,%d,%d,%v,%t,%.4f,%t,%t,%.4f,%.4f,%d,%d,%d,%d,%t,%d,%d,%d,%t,%t,%t,%.6f,%.6f,%.6f,%.6f",
					s.frame,s.interval,s.cpu,s.gpu_frame,s.gpu,s.present,s.input,s.ui,s.vector,s.tree,s.inspector,s.submit,s.other,
					s.items,s.bytes,s.draws,s.reuse,s.design,s.transforming,s.width,s.height,s.zoom,s.dx,s.dy,s.wheel,s.pan.x,s.pan.y,s.mode,s.params,s.design_submit,s.vector_submit,
					s.projection,s.fill,s.contour,s.replication,s.geometry,s.gpu_preview,s.cache_miss,s.moving_items,s.affected_parts,s.tool,s.retained_canvas,s.background_projection,s.gpu_fill,s.projection_pending,s.post_ui,s.commands,
					s.projected_bytes,s.stroke_bytes,s.ui_bytes,s.projected_instances,s.software_renderer,
					s.filter,s.source,s.displayed_generation,s.queued,s.dispatched,s.staged,s.desired.x,s.desired.y,s.displayed.x,s.displayed.y)
				used += len(line)
				extra := fmt.bprintf(buffer[used:],",%s,%d,%d,%t,%t,%t,%t,%s,%.4f,%d\n",
					s.event,s.patched,s.refit,s.presentation,s.reindexed,s.published,s.stale,s.preview_path,s.spatial,s.candidates)
				used += len(extra)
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
	case .Experiment_C:
		if app.vec_transform_active { return false }
		p.experiment_c = !p.experiment_c
		app_set_status(app,p.experiment_c ? "Experiment C enabled" : "Experiment C disabled")
	case .Invalidation: p.invalidation = !p.invalidation
	case .Freshness: p.freshness = !p.freshness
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
	p.mark_count = 0
	p.submitted_count = 0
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
	if input.key_count > 0 && input.keys[0].vk == VK_TAB && s.event == "Tool" { s.event = "Tab" }
	if input.mouse_left_up && s.event == "Commit" { s.event = "Release / Commit" }
	if s.event == "" {
		if input.mouse_left_up { s.event = "Release" }
		else if input.mouse_left_dn { s.event = "Press" }
		else if input.mouse_right_dn || input.focus_lost { s.event = "Cancel" }
		else if input.key_count > 0 && input.keys[0].vk == VK_ESCAPE { s.event = "Escape" }
		else if app.vec_transform_active { s.event = "Drag" }
	}
	c := &app.vector_cache.artwork
	s.staged = app.rebuild_requested
	s.dispatched = s.staged ? app.rebuild != nil && app.rebuild.dispatched : c.awaiting_projection
	s.queued = s.staged ? !s.dispatched : c.projection_queued
	s.displayed_generation = app.ui.draw_list.projected_generation
	s.displayed = c.visible_pose.drag
	if app.vec_transform_active || s.event == "Commit" || s.event == "Release / Commit" {
		s.moving_items,s.source = p.gesture.x,p.gesture.y
		s.desired = draw_projection_pose(app).drag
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

// Capture bounded world-space evidence at the operation, before the
// transient pose or spatial record is overwritten.
profile_mark :: proc(p: ^Session_Profiler,b: BBox2_f64,tag: UI_Theme_Tag) {
	if p.mark_count >= len(p.marks) { return }
	p.marks[p.mark_count] = {b,tag}
	p.mark_count += 1
}

profile_outline :: proc(ui: ^UI_State,vr: Rect,a,b: Vec2,color: UI_Theme_Tag) {
	ui_push_quad(&ui.draw_list,{rect={a.x,a.y,b.x,b.y},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},
	                           border_color=ui_theme_color(ui,color),flags_border=16<<16})
}

profile_overlay :: proc(app: ^App_State,vr: Rect) {
	p,ui,vs,c := &app.profiler,&app.ui,&app.vector_space,&app.vector_cache.artwork
	s := &p.sample
	if p.invalidation {
		for m in p.marks[:p.mark_count] {
			d := m.color == .Diff_Modified ? Vec2{6,6} : Vec2{3,3}
			profile_outline(ui,vr,vector_mm_to_screen(vs,vr,m.bounds.min)-d,vector_mm_to_screen(vs,vr,m.bounds.max)+d,m.color)
		if s.published {
			for &g in c.groups[:min(len(c.groups),128)] {
				profile_outline(ui,vr,vector_mm_to_screen(vs,vr,g.box.min),vector_mm_to_screen(vs,vr,g.box.max),.Diff_Modified)
			}
		}
		}
		if s.reindexed || s.presentation || s.published || app.rebuild_requested {
			tag := s.reindexed || app.rebuild_requested ? UI_Theme_Tag.Diff_Removed : s.published ? UI_Theme_Tag.Diff_Modified : UI_Theme_Tag.Diff_Added
			profile_outline(ui,vr,{vr.x0+2,vr.y0+2},{vr.x1-2,vr.y1-2},tag)
		}
	}
	if !p.freshness || app.draw.tool != .Nodes { return }
	if s.filter != app.draw.mode {
		s.stale = true
		profile_outline(ui,vr,{vr.x0+5,vr.y0+5},{vr.x1-5,vr.y1-5},.Diff_Removed)
	}
	if !app.vec_transform_active || !draw_retained_valid(c,vs) { return }
	dl := &ui.draw_list
	cursor := 0
	for slot in c.node_slots[:min(len(c.node_slots),128)] {
		curve := draw_from_item(&vs.items[slot])
		desired := path_preview(curve,app.draw.preview)
		prior := path_preview(curve,c.visible_pose)
		for point,k in draw_points(desired) {
			if curve.nodes & (u8(1)<<uint(k)) == 0 || !draw_node_allowed(desired,k,app.draw.mode) { continue }
			a := vector_mm_to_screen(vs,vr,point)
			b := vector_mm_to_screen(vs,vr,draw_points(prior)[k])
			if c.node_project || c.dragging && c.projection.active_count > 0 {
				profile_outline(ui,vr,b-{10,10},b+{10,10},.Diff_Modified)
			}
			profile_outline(ui,vr,a-{8,8},a+{8,8},.Diff_Added)
			if c.node_resident.y == 0 || !c.lines_only {
				if cursor < p.submitted_count { profile_submitted(app,vr,a,p.submitted[cursor]) }
				else { s.stale = true; profile_outline(ui,vr,a-{6,6},a+{6,6},.Diff_Removed) }
				cursor += 1
				continue
			}
			index := draw_stroke_index(c,slot)
			if index >= len(dl.strokes) || !dl.stroke_anchors { s.stale = true; continue }
			q := dl.strokes[index]
			pos := (k == 0 ? q.uv_rect.xy : q.uv_rect.zw)*dl.stroke_scale+dl.stroke_pan
			profile_submitted(app,vr,a,pos)
		}
	}
}

profile_submitted :: proc(app: ^App_State,vr: Rect,want,actual: Vec2) {
	mismatch := abs(want.x-actual.x) > 0.5 || abs(want.y-actual.y) > 0.5
	if mismatch {
		app.profiler.sample.stale = true
		draw_segment_quad(&app.ui,vr,want,actual,ui_theme_color(&app.ui,.Diff_Removed))
	}
	profile_outline(&app.ui,vr,actual-{5,5},actual+{5,5},mismatch ? .Diff_Removed : .Selection_Outline)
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
	for &v in gpu { v = -1 }
	for s in rows {
		if s.gpu_frame == 0 || s.gpu_frame > rows[0].frame { continue }
		i := int(rows[0].frame-s.gpu_frame)
		if i < n && rows[i].frame == s.gpu_frame { gpu[i] = s.gpu }
	}
	last: Profile_Sample
	if n > 0 { last = rows[at] }
	fps := last.interval > 0 ? 1000/last.interval : 0
	ui_label(ui,fmt.tprintf("Frame %d    %.1f FPS    %s###prof_title_%d",last.frame,fps,last.event,panel_id))
	if ui_button(ui,fmt.tprintf("%s###prof_hold_%d",p.frozen ? "Resume timeline" : "Freeze timeline",panel_id)).clicked {
		app_push_command(app,Cmd_Profiler{action=.Freeze})
	}
	if ui_button(ui,fmt.tprintf("Experiment C   %s###prof_c_%d",p.experiment_c ? "on" : "off",panel_id),0,p.experiment_c).clicked {
		app_push_command(app,Cmd_Profiler{action=.Experiment_C})
	}
	ui_label(ui,fmt.tprintf("%s###prof_path_c_%d",last.preview_path != "" ? last.preview_path : "Standard preview",panel_id),true)
	ui_label(ui,fmt.tprintf("Select a column   /   4 and 6.94 ms###budgets_%d",panel_id),true)
	names := [?]string{"Frame interval","CPU","Input","UI","Canvas","Commands","Submit","GPU","Present","Worker result","Spatial queries","Projection CPU","Fill","Upload KiB","Events","Projection"}
	tags := [?]UI_Theme_Tag{.Text,.Selection_Outline,.Axis_Y,.Axis_Z,.Text_Accent,.Diff_Modified,.Axis_X,.Diff_Added,.Diff_Modified,.Text_Accent,.Axis_Z,.Text_Accent,.Diff_Added,.Axis_Z,.Text,.Diff_Modified}
	for name,k in names {
		values := make([]f32,len(p.history),context.temp_allocator)
		peak := f32(0)
		for s,i in rows {
			v := [13]f64{s.interval,s.cpu,s.input,s.ui,s.vector,s.commands,s.submit,gpu[i],s.present,s.background_projection,s.spatial,s.projection,s.fill}
			if k < len(v) { values[i] = max(0,f32(v[k])) }
			else if k == 13 { values[i] = f32(s.bytes+s.projected_bytes+s.stroke_bytes+s.ui_bytes)/1024 }
			else if k == 14 { values[i] = s.event != "" ? 1 : 0 }
			else { values[i] = s.published ? 1 : s.dispatched ? 0.75 : s.queued ? 0.4 : 0 }
			peak = max(peak,values[i])
		}
		value := fmt.tprintf("%.2f    peak %.2f",values[at],peak)
		if k == 7 && (n == 0 || gpu[at] < 0) { value = "awaiting sample" }
		if k == 14 { value = last.event }
		if k == 15 { value = last.published ? "published" : last.dispatched ? "in flight" : last.queued ? "queued" : "idle" }
		label := ui_label(ui,fmt.tprintf("%s   %s###metric_%d_%d",name,value,panel_id,k),false,1.1)
		label.text_color = ui_theme_color(ui,tags[k])
		graph := ui_make_box(ui,fmt.tprintf("###prof_graph_%d_%d",panel_id,k),{.Draw_Background,.Clickable})
		graph.pref_size = {ui_pct(1,1),ui_px(k < 13 ? 21 : 14,1)}
		graph.bg_color,graph.text_color = ui_theme_color(ui,.Root),label.text_color
		graph.histogram,graph.histogram_cursor = values,at+1
		scale := max(f32(1),peak)
		if k < 13 { scale = 12; graph.histogram_ms = scale }
		for &v in values { v = min(v/scale,1) }
		sig := ui_signal_from_box(ui,graph)
		if n > 0 && (sig.pressed || sig.dragging) && rect_contains(panel.rect,ui.input.mouse_pos) {
			age := int((graph.rect.x1-ui.input.mouse_pos.x)*f32(len(values))/max(1,rect_width(graph.rect)))
			app_push_command(app,Cmd_Profiler{action=.Inspect,age=clamp(age,0,n-1)})
		}
	}
	ui_label(ui,fmt.tprintf("%v %s    source %d    moving %d###prof_tool_%d",last.tool,EDIT_NAMES[clamp(last.filter,0,5)],last.source,last.moving_items,panel_id))
	ui_label(ui,fmt.tprintf("Generation %d    %s###prof_gen_%d",last.displayed_generation,last.staged ? "staged" : last.cache_miss,panel_id))
	ui_label(ui,fmt.tprintf("Patch %d    refit %d    %s###prof_patch_%d",last.patched,last.refit,last.reindexed ? "reindex" : last.presentation ? "controls" : "",panel_id))
	ui_label(ui,fmt.tprintf("Stroke %d B    copies %d B###prof_upload_%d",last.stroke_bytes,last.projected_bytes,panel_id))
	ui_label(ui,fmt.tprintf("Query candidates %d###prof_query_%d",last.candidates,panel_id))
	ui_label(ui,fmt.tprintf("Outliner %.2f    inspector %.2f ms###prof_panes_%d",last.tree,last.inspector,panel_id))
	if ui_button(ui,fmt.tprintf("Invalidation   %s###prof_inval_%d",p.invalidation ? "on" : "off",panel_id),0,p.invalidation).clicked {
		app_push_command(app,Cmd_Profiler{action=.Invalidation})
	}
	if p.invalidation {
		ui_label(ui,fmt.tprintf("Blue patch   /   yellow refit###patch_key_%d",panel_id),true)
		ui_label(ui,fmt.tprintf("Green mode   /   red rebuild###rebuild_key_%d",panel_id),true)
	}
	if ui_button(ui,fmt.tprintf("Freshness   %s###prof_fresh_%d",p.freshness ? "on" : "off",panel_id),0,p.freshness).clicked {
		app_push_command(app,Cmd_Profiler{action=.Freshness})
	}
	if p.freshness {
		ui_label(ui,fmt.tprintf("Green request   /   blue draw###fresh_key_%d",panel_id),true)
		if last.stale { ui_label(ui,fmt.tprintf("Submission mismatch###prof_stale_%d",panel_id)) }
		ui_label(ui,fmt.tprintf("Amber projection   /   red mismatch###pose_key_%d",panel_id),true)
	}
	state := p.failed ? "Write failed" : p.recording ? "Recording" : p.writer != nil ? "Saving" : "Ready"
	ui_label(ui, fmt.tprintf("%s   %d dropped###profile_state_%d", state, p.dropped, panel_id), true)
	action := p.recording ? "Stop profiling" : "Start profiling"
	if (p.recording || p.writer == nil) && ui_button(ui, fmt.tprintf("%s###prof_control_%d", action, panel_id), 0, true).clicked {
		app_push_command(app, Cmd_Profiler{action=p.recording ? .Stop : .Start})
	}
	ui_label(ui, fmt.tprintf(".build/logs###prof_path_%d", panel_id), true)
}
