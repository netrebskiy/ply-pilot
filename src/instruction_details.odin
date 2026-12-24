package main

import "core:math"

// Authoring data is local to a step. Part keys survive occurrence reordering.
Instr_Detail_Kind :: enum u32 { Used, Xray, Patch, Rope, Motion, Fade, Engraving }
Instr_Detail :: struct {
	key: u64,
	view, face: u32,
	kind: Instr_Detail_Kind,
	color: u32, // Previously padding in the serialized record.
	p: [4]Vec3_f64,
	radius: f64,
}

#assert(size_of(Instr_Detail) == 128)
rope_hidden :: proc(d: Instr_Detail) -> bool { return d.face & ROPE_HIDDEN != 0 }

Instr_Effects :: struct {
	patches: [][3]Vec4,
	ropes: [][4]Vec4,
	xray,rope_xray,motion: bool,
	editing_rope: int,
	selected_rope: [2]u32, // First span and count in the editor view only.
}

instr_has_rope :: proc(s: ^Instr_State) -> bool {
	if s.rope_edit <= 0 || s.rope_edit > len(s.details) || instr_draft(s) { return false }
	d := &s.details[s.rope_edit-1]
	return d.kind == .Rope && d.view == s.views[s.active].id
}

// Store the offset in an unused component of the serialized detail so
// older projects and newly enabled highlights both start at 100%.
xray_intensity :: proc(d: Instr_Detail) -> f64 { return clamp(100+d.p[0].z,0,200) }

xray_target :: proc(app: ^App_State,k: int) -> bool {
	s := &app.instr
	d := &s.details[k]
	if instr_draft(s) || d.view != s.views[s.active].id { return false }
	if d.kind == .Rope { return s.rope_ids[rope_id(d^)] && d.face & ROPE_XRAY != 0 }
	if d.kind != .Xray { return false }
	i,ok := s.body_index[d.key]
	return ok && app.selected_parts[i]
}

// Body and rope flags share the same high word. Zero retains the default.
xray_flags :: proc(d: Instr_Detail) -> u32 {
	level := u32(math.round(xray_intensity(d)*100))
	if level == 0 { return 0 }
	if level == 10000 { return 4096 }
	return 4096 | (level << 16)
}

instr_detail_command :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if instr_draft(s) { return false }
	v := s.views[s.active]
	if c.action == .Rope {
		cam := instr_work_view(app).camera
		r,u,f := camera_basis(cam)
		size := f64(camera_ortho_half_height(cam))
		x,y := Vec3_f64(r)*size,Vec3_f64(u)*size
		// Start in front of the target so the new curve is easy to find.
		center := Vec3_f64(cam.target)-Vec3_f64(f)*size*0.65+y*0.15
		append(&s.details,Instr_Detail{view=v.id,kind=.Rope,radius=size*0.018,
			p={center-x*0.6,center-x*0.25-y*0.4,center+x*0.25-y*0.4,center+x*0.6}})
		app_clear_part_selection(app)
		rope_import(s,&s.details[len(s.details)-1])
		rope_assign_id(s,&s.details[len(s.details)-1])
		s.rope_ids[s.next_rope] = true
		rope_only(s,-1)
		s.rope_edit,s.rope_nodes = len(s.details),true
		app.draw.mode = 1
		s.changed = true
		return true
	}
	if c.action == .Xray_Intensity {
		if !(c.delta.x >= 0 && c.delta.x <= 200) { return false }
		offset := math.round(f64(c.delta.x)*100)/100-100
		for &d,k in s.details {
			if !xray_target(app,k) || d.p[0].z == offset { continue }
			d.p[0].z = offset
			s.changed = true
		}
		return s.changed
	}
	if (c.action == .Fade || c.action == .Xray) && instr_has_rope(s) {
		flag := c.action == .Fade ? ROPE_FADE : ROPE_XRAY
		for &d in s.details {
			if rope_selected(s,d) && (!c.keep || (d.face & flag != 0) != c.add) {
				d.face ~= flag
				s.changed = true
			}
		}
	}
	if c.action == .Rope_Color {
		color,ok := instr_color(c.text)
		if !ok || !instr_has_rope(s) { return false }
		s.details[s.rope_edit-1].color = color
		s.changed = true
		return true
	}
	if c.action == .Select_Rope || c.action == .Toggle_Rope {
		ordinal := u32(0)
		for d,i in s.details {
			if d.view != v.id || d.kind != .Rope { continue }
			ordinal += 1
			if ordinal == c.id {
				if c.action == .Toggle_Rope {
					s.details[i].face ~= ROPE_HIDDEN
					if s.rope_edit == i+1 { s.rope_nodes = false; rope_only(s,-1) }
					s.changed = true
					return true
				}
				if !c.add && !c.span { app_clear_part_selection(app) }
				rope_only(s,-1)
				s.rope_nodes = false
				id := rope_id(d)
				if c.add && s.rope_ids[id] {
					delete_key(&s.rope_ids,id)
					rope_rebind(s,0)
				} else {
					s.rope_ids[id] = true
					s.rope_edit = i+1
				}
				return true
			}
		}
		return false
	}
	if c.action == .Rope_Point || c.action == .Remove_Rope || c.action == .Edit_Rope {
		for i := len(s.details)-1; i >= 0; i -= 1 {
			if c.action != .Edit_Rope && instr_has_rope(s) && i != s.rope_edit-1 { continue }
			d := &s.details[i]
			if d.view != v.id || d.kind != .Rope { continue }
			if c.action == .Edit_Rope {
				if rope_hidden(d^) { continue }
				app_clear_part_selection(app)
				s.rope_ids[rope_id(d^)] = true
				s.rope_edit,s.rope_nodes = i+1,true
				app.draw.mode = 1
				return true
			}
			if c.action == .Remove_Rope { delete_key(&s.rope_ids,rope_id(d^)); rope_store(s,i,nil); ordered_remove(&s.details,i); rope_rebind(s,0) }
			else {
				if c.id > 6 { return false }
				for x in c.delta { if !(math.abs(x) < 1e7) { return false } }
				if c.id >= 5 {
					if !rope_trim(d,c.id == 5,f64(c.delta.x)) { return false }
				} else if c.id == 4 {
					if c.delta.x <= 0 { return false }
					d.radius = f64(c.delta.x)
				} else {
					path := rope_private(s,i)
					id := rope_controls(len(path),0)[c.id]
					path[id/3].p[id%3] = Vec3_f64(c.delta)
					path[id/3].mode = {}
				}
			}
			s.changed = true
			return true
		}
		return false
	}
	if c.action == .Ghost_Installed || c.action == .Ghost_Moved || c.action == .Clear_Ghosts {
		for key,i in s.keys {
			if !app.selected_parts[i] { continue }
			for d,j in s.details {
				if d.kind == .Motion && d.view == v.id && d.key == key {
					ordered_remove(&s.details,j)
					s.changed = true
					break
				}
			}
			if c.action != .Clear_Ghosts {
				append(&s.details,Instr_Detail{kind=.Motion,view=v.id,key=key,face=c.action == .Ghost_Moved ? 1 : 0})
				s.changed = true
			}
		}
		return s.changed
	}
	if c.action == .Used || c.action == .Xray || c.action == .Fade {
		// Explicit legacy scripts may still author manual maps.
		if c.action == .Used && app_selected_part_count(app) > 0 { s.manual_maps = true }
		kind := c.action == .Fade ? Instr_Detail_Kind.Fade : c.action == .Used ? Instr_Detail_Kind.Used : Instr_Detail_Kind.Xray
		// One pass for a multi-selection. Inspector clicks set a common value.
		had := make(map[u64]bool,context.temp_allocator)
		n := 0
		for d in s.details {
			i,ok := s.body_index[d.key]
			if d.view == v.id && d.kind == kind && ok && app.selected_parts[i] {
				had[d.key] = true
				if !c.keep || !c.add { s.changed = true; continue }
			}
			s.details[n] = d
			n += 1
		}
		resize(&s.details,n)
		for key,i in s.keys {
			if !app.selected_parts[i] || had[key] || c.keep && !c.add { continue }
			append(&s.details,Instr_Detail{view=v.id,key=key,kind=kind})
			s.changed = true
		}
		return s.changed
	}
	return false
}

instr_rope_line :: proc(path: []Rope_Knot,i: int,d: Instr_Detail) -> (line: [4]Vec4) {
	for q,j in rope_geometry(path,i,d) { line[j] = {f32(q.x),f32(q.y),f32(q.z),f32(d.radius)} }
	// Adjacent spans share the same ring even at a sharp bend.
	first,limit := rope_range(path,d)
	// Negative links wrap to the closing ring. Otherwise bits mark an
	// incoming join (1) and a rounded end (2).
	line[1].w = f32(int(i > first))
	if rope_closed(d) && d.p[0].xy == {} {
		if i == 0 { line[1].w = -f32(len(path)-1) }
	} else if i == limit-1 { line[1].w += 2 }
	line[2].w = transmute(f32)d.color
	// Same shader flags as part Fade and X-ray.
	flags := (d.face & ROPE_FADE) >> 16
	if d.face & ROPE_XRAY != 0 { flags |= xray_flags(d) }
	line[3].w = f32(flags)
	return
}

instr_effects :: proc(app: ^App_State,p: ^Render_Scene_Params,view: u32,preview,editor: bool) {
	s := &app.instr
	patches := make([dynamic][3]Vec4,context.temp_allocator)
	ropes := make([dynamic][4]Vec4,context.temp_allocator)
	selected := make([dynamic][4]Vec4,context.temp_allocator)
	copying := preview && s.edit.rope && len(s.edit.copies) > 0 && s.views[s.active].id == view
	copy_spans,editing_selected := 0,0
	ed := &app.inspector_edit
	proposal: Property_Preview
	if preview && s.property.key in DETAIL_PROPERTIES { proposal = property_proposal(app) }
	intensity := f64(-1)
	if preview && ed.field == .Xray_Intensity {
		if c,ok := app_inspector_command(app).(Cmd_Instr); ok { intensity = f64(c.delta.x) }
	}
	for saved,k in s.details {
		d := saved
		if proposal.valid { if item,ok := proposal.details[k]; ok { d = item } }
		if d.view != view || d.kind == .Used || d.kind == .Engraving { continue }
		if preview && (intensity >= 0 || ed.scrub_field == .Xray_Intensity) && xray_target(app,k) {
			if intensity < 0 { intensity = clamp(xray_intensity(d)+ed.scrub_delta,0,200) }
			d.p[0].z = intensity-100
		}
		if d.kind == .Rope {
			if rope_hidden(d) { continue }
			path := rope_preview(s,d,k,preview)
			if preview && k+1 == s.rope_edit {
				if ed.scrub_field == .Rope_Diameter && d.radius+ed.scrub_delta/2 > 0 { d.radius += ed.scrub_delta/2 }
				if ed.scrub_field == .Rope_Start || ed.scrub_field == .Rope_End {
					_ = rope_trim(&d,ed.scrub_field == .Rope_Start,rope_property(d,ed.scrub_field)+ed.scrub_delta)
				}
				if ed.field == .Rope_Start || ed.field == .Rope_End {
					if c,ok := app_inspector_command(app).(Cmd_Instr); ok { _ = rope_trim(&d,c.id == 5,f64(c.delta.x)) }
				}
				if ed.field == .Rope_Diameter {
					if c,ok := app_inspector_command(app).(Cmd_Instr); ok { d.radius = f64(c.delta.x) }
				}
				if s.editing_color && s.color_action == .Rope_Color && s.color_id == u32(k+1) {
					if color,valid := instr_color(ui_text_input_str(&s.note)); valid { d.color = color }
				}
			}
			first,limit := rope_range(path,d)
			if limit == first { continue }
			if d.face & ROPE_XRAY != 0 && xray_flags(d) != 0 { p.effects.rope_xray = true }
			out := &ropes
			if copying && rope_selected(s,d) { copy_spans += limit-first }
			else if editor && rope_selected(s,d) && !s.rope_nodes { out = &selected }
			if preview && s.edit.rope && !copying && s.rope_edit == k+1 {
				if out == &selected { editing_selected = len(selected)+1 }
				else { p.effects.editing_rope = len(ropes)+1 }
			}
			for i in first ..< limit { append(out,instr_rope_line(path,i,d)) }
			continue
		}
		i,ok := s.body_index[d.key]
		if !ok { continue }
		if d.kind == .Motion {
			if p.curr_body_flags[i] & BODY_FLAG_HIDDEN != 0 { continue }
			p.poses[i].sy.w = d.face == 1 ? 2 : 1
			p.effects.motion = true
			continue
		}
		if d.kind == .Fade { p.curr_body_flags[i] |= 8192; continue }
		if d.kind == .Xray {
			flags := xray_flags(d)
			p.curr_body_flags[i] |= flags
			if flags != 0 { p.effects.xray = true }
			continue
		}
		b := p.curr_snap.model.bodies[i]
		if d.face >= b.face_count { continue }
		patch: [3]Vec4
		for j in 0 ..< 3 {
			q := d.p[j]
			if j != 0 && q != {} { q /= dot64(q,q) }
			patch[j] = {f32(q.x),f32(q.y),f32(q.z),0}
		}
		patch[0].w = transmute(f32)(b.face_start+d.face)
		patch[1].w = p.poses[i].sx.w
		patch[2].w = transmute(f32)d.color
		// Only rounded patches need extra data. A negative link flags
		// the preceding record with the corner radii in patch coordinates.
		if d.p[3].x!=0 && d.p[3].y>0 {
			trim: [3]Vec4
			trim[0] = {f32(d.p[3].x),f32(d.p[3].y),0,0}
			append(&patches,trim)
			patch[1].w = -1-patch[1].w
		}
		append(&patches,patch)
		p.poses[i].sx.w = f32(len(patches))
	}
	if editor && s.edit.drawing && s.edit.phase == 2 && len(s.edit.path) == 2 {
		append(&ropes,instr_rope_line(s.edit.path[:],0,{kind=.Rope,radius=1,color=0xff9930}))
	}
	if copy_spans > 0 {
		start := len(ropes)
		resize(&ropes,start+copy_spans)
		rope_copy_lines(s,ropes[start:])
		p.effects.editing_rope = start+1
		if editor { p.effects.selected_rope = {u32(start),u32(copy_spans)} }
	}
	if len(selected) > 0 {
		if editing_selected > 0 { p.effects.editing_rope = len(ropes)+editing_selected }
		p.effects.selected_rope = {u32(len(ropes)),u32(len(selected))}
		append(&ropes,..selected[:])
	}
	p.effects.patches,p.effects.ropes = patches[:],ropes[:]
}

// Orthographic projection preserves cubic control points. Use the same spline
// picking and handle geometry as the canvas, including the grab tolerance.
instr_rope_project :: proc(cubic: [4]Vec3_f64,vp: Mat4,area: Rect) -> (points: [4]Vec2) {
	for p,i in cubic { points[i] = camera_project_point(vp,area,Vec3(p)) }
	return
}

rope_editing :: proc(app: ^App_State) -> bool {
	return app.studio == .Instructions && app.instr.rope_nodes && instr_has_rope(&app.instr)
}

Rope_Press :: struct {
	active,sag: bool,
	start: Vec2,
	span: int,
	param: f64,
}

// Draw_Curve orders anchors before tangents. The endpoints reference knot
// indices directly, so coincident projections never weld different depths.
rope_edit_ids :: proc(n,i: int) -> [4]int {
	a := rope_controls(n,i)
	return {a[0],a[3],a[1],a[2]}
}

// Orthographic depth is cubic too. Pack four UNORM16 depths in the
// otherwise unused fan anchor of each editor stroke and its handle record.
rope_overlay_depths :: proc(app: ^App_State,area: Rect) -> [][2]f32 {
	s := &app.instr
	d := s.details[s.rope_edit-1]
	path := rope_preview(s,d,s.rope_edit-1,true)
	cam := instr_viewport_camera(instr_work_view(app),area)
	vp,_,zn,zf := camera_view_proj(cam,max(1,rect_width(area))/max(1,rect_height(area)))
	out := make([][2]f32,rope_spans(path,rope_closed(d)),context.temp_allocator)
	for &pair,i in out {
		z: [4]u32
		for q,j in rope_cubic(path,i) {
			p := vp*Vec4{f32(q.x),f32(q.y),f32(q.z),1}
			// Bias the centerline past the rope's own surface.
			z[j] = u32(clamp(p.z-f32(d.radius)/(zf-zn),0,1)*65535)
		}
		pair = {transmute(f32)(z[0] | z[1]<<16),transmute(f32)(z[2] | z[3]<<16)}
	}
	return out
}

rope_projection :: proc(app: ^App_State,area: Rect,preview: bool) -> ^Vector_Space_State {
	s := &app.instr
	d := s.details[s.rope_edit-1]
	path := rope_preview(s,d,s.rope_edit-1,preview)
	n := len(path)
	cam := instr_viewport_camera(instr_work_view(app),area)
	vp,_,_,_ := camera_view_proj(cam,max(1,rect_width(area))/max(1,rect_height(area)))
	// A transient screen-space view. Only selection masks go back to the model.
	vs := new(Vector_Space_State,context.temp_allocator)
	vs.allocator,vs.zoom,vs.pan_mm = context.temp_allocator,1,{-f64(area.x0)-28,-f64(area.y0)-28}
	vs.curves = make([dynamic]Art_Curve,rope_spans(path,rope_closed(d)),vs.allocator)
	vs.art_nodes = make([dynamic]Art_Node,n,vs.allocator)
	for k,i in path {
		vs.art_nodes[i] = {position=Vec2_f64(camera_project_point(vp,area,Vec3(k.p[0]))),id=u32(i+1)}
	}
	for &c,i in vs.curves {
		j := (i+1)%n
		c = {id=u32(i+1),kind=.Cubic,layer=.Score,ends={u32(i),u32(j)},
		     u=Vec2_f64(camera_project_point(vp,area,Vec3(path[i].p[1]))),
		     v=Vec2_f64(camera_project_point(vp,area,Vec3(path[j].p[2])))}
		for id,k in rope_edit_ids(n,i) {
			if s.controls[id] { c.nodes |= u8(1)<<uint(k) }
		}
		c.targets = c.nodes
		if s.segments[i] {
			c.targets = EDIT_STROKE | (c.nodes & 12)
			art_set_selected(&c,true)
		}
	}
	if !preview || !s.edit.rope {
		contour_table_build(&vs.contours,vs.curves[:],n,vs.allocator)
		vs.contours.valid = true
	}
	return vs
}

rope_select_art :: proc(s: ^Instr_State,vs: ^Vector_Space_State) {
	rope_only(s,-1)
	for &c,i in vs.curves {
		if c.targets & EDIT_STROKE != 0 { s.segments[i] = true }
		for id,k in rope_edit_ids(len(vs.art_nodes),i) {
			if c.nodes & (u8(1)<<uint(k)) != 0 { s.controls[id] = true }
		}
	}
}

instr_rope_handles :: proc(app: ^App_State,area: Rect) {
	s := &app.instr
	e := &s.edit
	if e.drawing || e.rim.found {
		vp,_,_,_ := camera_view_proj(instr_viewport_camera(instr_work_view(app),area),rect_width(area)/max(1,rect_height(area)))
		p := camera_project_point(vp,area,Vec3(e.rim.found ? e.rim.center : e.cursor))
		color := pack_rgba8(255,153,48,255)
		overlay_line(app,area,p-{6,0},p+{6,0},color,2)
		overlay_line(app,area,p-{0,6},p+{0,6},color,2)
		if e.drawing && e.phase > 0 {
			a := camera_project_point(vp,area,Vec3(e.path[0].p[0]))
			overlay_line(app,area,a-{4,0},a+{4,0},color,3)
		}
	}
	if e.drawing || !instr_has_rope(s) || rope_hidden(s.details[s.rope_edit-1]) { return }
	if s.rope_nodes && !e.dissolving {
		vs := rope_projection(app,area,true)
		draw_edit_overlay(app,area,vs)
		if e.rope { instr_edit_guides(app,area,vs) }
	}
}

// The same origin/target and rotation-pivot stages as the 2D editor.
// Keep the full 3D coordinate alongside each winning screen-space candidate.
rope_snap_input :: proc(app: ^App_State,input: UI_Input) -> bool {
	s,snap := &app.instr,&app.vec_snap
	e := &s.edit
	area := app.ui.design_rect
	cam := instr_viewport_camera(instr_work_view(app),area)
	vp,_,_,_ := camera_view_proj(cam,max(1,rect_width(area))/max(1,rect_height(area)))
	snap.found,e.confirm = false,false
	best := f64(12)
	view := s.views[s.active].id
	origin := snap.stage == .Origin
	for d,i in s.details {
		if d.view != view || d.kind != .Rope || rope_hidden(d) || origin && e.mode != .Rotate && i+1 != s.rope_edit { continue }
		path := rope_path(s,d)
		for k,j in path {
			for pt,h in k.p {
				if !rope_closed(d) && (h == 2 && j == 0 || h == 1 && j == len(path)-1) { continue }
				if origin && !(e.mode == .Rotate && h == 0) && (i+1 != s.rope_edit || !s.controls[3*j+h]) { continue }
				if !origin && (h != 0 || i+1 == s.rope_edit && s.controls[3*j]) { continue }
				before := best
				snap_candidate(snap,Vec2_f64(input.mouse_pos),Vec2_f64(camera_project_point(vp,area,Vec3(pt))),&best)
				if best < before { e.snap_target = pt }
			}
		}
	}
	if !snap.found && (!origin || e.mode == .Rotate) {
		e.rim = rope_pick(app,input)
		if e.rim.found {
			snap.found,e.snap_target = true,e.rim.center
			snap.hit = Vec2_f64(camera_project_point(vp,area,Vec3(e.rim.center)))
		}
	} else { e.rim,e.pick_requested = {},false }
	if !snap.found || !input.mouse_left_dn { return false }
	if origin { e.snap_origin = e.snap_target }
	e.confirm = canvas_snap_pick(snap,&app.gesture,e.mode == .Rotate)
	return e.confirm
}

rope_drag :: proc(app: ^App_State,input: UI_Input) {
	s := &app.instr
	press := s.rope_press
	if !press.active { return }
	if right_mouse_gesture(input) { return }
	if !rope_editing(app) || input.focus_lost || app_is_overlay_modal(app) ||
	   s.edit.mode != .None || !input.mouse_left && !input.mouse_left_up {
		s.rope_press = {}
		return
	}
	if !canvas_drag_started(input.mouse_pos-press.start) {
		if input.mouse_left_up { s.rope_press = {} }
		return
	}
	s.rope_press = {}
	if app_execute_command(app,Cmd_Instr{action=.Start_Edit,mode=.Move,delta={press.start.x,press.start.y,0},span=press.sag}) {
		s.edit.dragging_handle = true
		if press.sag {
			s.edit.sag,s.edit.span,s.edit.param = true,press.span,press.param
			rope_touch(&s.edit,s)
		}
	}
}

instr_rope_input :: proc(app: ^App_State,input: UI_Input) -> bool {
	s := &app.instr
	area := app.ui.design_rect
	if instr_draft(s) || s.edit.mode != .None || !(input.mouse_left_dn || input.mouse_left_dbl) || input.focus_lost ||
	   !rect_contains(area,input.mouse_pos) || app.ui.mouse_over_ui { return false }
	// Hover never steals an edit. An explicit click transfers ownership.
	if app.draw.tool == .Nodes { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
	if !rope_editing(app) || app.draw.parts_only { return false }
	m := input.mouse_pos
	mouse := Vec2_f64(m)
	vs := rope_projection(app,area,false)
	i,j := draw_edit_hit(vs,mouse,app.draw.mode)
	if i < 0 { return false }
	if input.mouse_left_dbl {
		return instr_art_command(app,{action=.Connected,index=i,additive=input.shift,subtract=input.ctrl},vs)
	}
	param := f64(0)
	if j < 0 && app.draw.mode == 1 {
		param = draw_near(art_to_draw(vs,&vs.curves[i]),mouse)
		if input.ctrl && !input.shift {
			return app_execute_command(app,Cmd_Instr{action=.Insert_Knot,id=u32(i),delta={f32(param),0,0}})
		}
	}
	// Preserve an existing multi-selection when grabbing one of its controls.
	pick := Cmd_Draw{action=.Point,p=mouse,additive=input.shift,subtract=input.ctrl}
	if j >= 0 && !input.ctrl && !input.shift { pick.mode = 1 }
	if !instr_art_command(app,pick,vs) { return false }
	if !input.ctrl && !input.shift {
		s.rope_press = {active=true,start=m,span=i,param=param,sag=param > 0.05 && param < 0.95}
	}
	return true
}

// Non-preview spans follow document order. Hidden ropes still have Outliner
// rows, while trimmed-away spans never enter the pick buffer.
rope_pick_ordinal :: proc(s: ^Instr_State,index: int) -> u32 {
	span := index
	ordinal := u32(0)
	for d in s.details {
		if d.view != s.views[s.active].id || d.kind != .Rope { continue }
		ordinal += 1
		if rope_hidden(d) { continue }
		first,limit := rope_range(rope_path(s,d),d)
		span -= limit-first
		if span < 0 { return ordinal }
	}
	return 0
}

instr_box_ropes :: proc(app: ^App_State,r: Rect,crossing,subtract: bool) {
	s := &app.instr
	if instr_draft(s) { return }
	area := app.ui.design_rect
	view := instr_work_view(app)
	cam := instr_viewport_camera(view,area)
	vp,_,_,_ := camera_view_proj(cam,rect_width(area)/max(1,rect_height(area)))
	box := BBox2_f64{min={f64(r.x0),f64(r.y0)},max={f64(r.x1),f64(r.y1)}}
	for d in s.details {
		if d.view != view.id || d.kind != .Rope || rope_hidden(d) { continue }
		path := rope_path(s,d)
		first,limit := rope_range(path,d)
		hit := false
		for j in first ..< limit {
			p := instr_rope_project(rope_geometry(path,j,d),vp,area)
			curve := Draw_Curve{kind=.Cubic,a=Vec2_f64(p[0]),u=Vec2_f64(p[1]),v=Vec2_f64(p[2]),b=Vec2_f64(p[3])}
			hit = draw_box_hit(curve,box,crossing)
			if hit == crossing { break }
		}
		if !hit { continue }
		if subtract { delete_key(&s.rope_ids,rope_id(d)) }
		else { s.rope_ids[rope_id(d)] = true }
	}
	rope_rebind(s,rope_focus_id(s))
}
