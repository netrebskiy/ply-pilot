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

instr_detail_command :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if instr_draft(s) { return false }
	v := s.views[s.active]
	snap := app_get_snapshot(app)
	if c.action == .Rope {
		cam := instr_work_view(app).camera
		if v.roll != 0 { camera_free_orbit(&cam,0,0,f32(v.roll)) }
		r,u,f := camera_basis(cam)
		size := f64(camera_ortho_half_height(cam))
		x,y := Vec3_f64(r)*size,Vec3_f64(u)*size
		// Start in front of the target so the new curve is easy to find.
		center := Vec3_f64(cam.target)-Vec3_f64(f)*size*0.65+y*0.15
		append(&s.details,Instr_Detail{view=v.id,kind=.Rope,radius=size*0.018,
			p={center-x*0.6,center-x*0.25-y*0.4,center+x*0.25-y*0.4,center+x*0.6}})
		app_clear_part_selection(app)
		rope_import(s,&s.details[len(s.details)-1])
		rope_only(s,-1)
		s.rope_edit,s.rope_nodes = len(s.details),true
		app.draw.mode = 1
		s.changed = true
		return true
	}
	if (c.action == .Fade || c.action == .Xray) && instr_has_rope(s) {
		d := &s.details[s.rope_edit-1]
		flag := c.action == .Fade ? ROPE_FADE : ROPE_XRAY
		s.changed = !c.keep || (d.face & flag != 0) != c.add
		if s.changed { d.face ~= flag }
		return true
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
				app_clear_part_selection(app)
				rope_only(s,-1)
				s.rope_edit,s.rope_nodes = i+1,false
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
				rope_only(s,-1)
				s.rope_edit,s.rope_nodes = i+1,true
				app.draw.mode = 1
				return true
			}
			if c.action == .Remove_Rope { rope_store(s,i,nil); ordered_remove(&s.details,i); s.rope_edit = 0 }
			else {
				if c.id > 4 { return false }
				for x in c.delta { if !(math.abs(x) < 1e7) { return false } }
				if c.id == 4 {
					if c.delta.x <= 0 { return false }
					d.radius = f64(c.delta.x)
				} else {
					path := rope_path(s,d^)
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
	s.rope_edit = 0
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
	r := &s.joints
	if app.tab_slots.valid && app.tab_slots.generation == snap.generation { r = &app.tab_slots }
	if c.action != .Clear_Contacts && (!r.valid || r.generation != snap.generation || app.joint_job.model != nil) {
		app_set_status(app,"Run Detect assembly joints first")
		return false
	}
	start := len(s.details)
	if c.action != .Clear_Contacts {
		for &j in r.items {
			if j.status != .confirmed || !(app.selected_parts[j.tab] || app.selected_parts[j.slot]) { continue }
			for ct in j.contacts[:j.count] {
				for side in 0 ..< 2 {
					body := side == 0 ? j.tab : j.slot
					face := side == 0 ? ct.tab : ct.slot
					d := Instr_Detail{view=v.id,key=s.keys[body],kind=.Patch,face=face-snap.model.bodies[body].face_start}
					if c.action == .Contacts {
						if ct.width <= 0 || ct.depth <= 0 { continue }
						d.p[0],d.p[1],d.p[2] = ct.origin,ct.across*ct.width,j.axis*ct.depth
					}
					append(&s.details,d)
				}
			}
		}
		if start == len(s.details) { app_set_status(app,"Select a part with a confirmed joint"); return false }
	}
	for i := start-1; i >= 0; i -= 1 {
		if s.details[i].view == v.id && s.details[i].kind == .Patch { ordered_remove(&s.details,i) }
	}
	s.changed = true
	return true
}

instr_rope_line :: proc(path: []Rope_Knot,i: int,d: Instr_Detail) -> (line: [4]Vec4) {
	for q,j in rope_cubic(path,i) { line[j] = {f32(q.x),f32(q.y),f32(q.z),f32(d.radius)} }
	// Adjacent spans share the same ring even at a sharp bend.
	line[1].w = f32(i)
	if rope_closed(d) && i == 0 { line[1].w = -f32(len(path)-1) }
	line[2].w = transmute(f32)d.color
	// Same shader flags as part Fade and X-ray.
	line[3].w = f32((d.face & (ROPE_FADE | ROPE_XRAY)) >> 16)
	return
}

instr_effects :: proc(app: ^App_State,p: ^Render_Scene_Params,view: u32,preview,editor: bool) {
	s := &app.instr
	patches := make([dynamic][3]Vec4,context.temp_allocator)
	ropes := make([dynamic][4]Vec4,context.temp_allocator)
	for saved,k in s.details {
		d := saved
		if d.view != view || d.kind == .Used || d.kind == .Engraving { continue }
		if d.kind == .Rope {
			if rope_hidden(d) { continue }
			path := rope_preview(s,d,k,preview)
			if preview && k+1 == s.rope_edit {
				ed := &app.inspector_edit
				if ed.scrub_field == .Rope_Diameter && d.radius+ed.scrub_delta/2 > 0 { d.radius += ed.scrub_delta/2 }
				if ed.field == .Rope_Diameter {
					if c,ok := app_inspector_command(app).(Cmd_Instr); ok { d.radius = f64(c.delta.x) }
				}
				if s.editing_color && s.color_action == .Rope_Color && s.color_id == u32(k+1) {
					if color,valid := instr_color(ui_text_input_str(&s.note)); valid { d.color = color }
				}
			}
			if preview && s.edit.rope && s.rope_edit == k+1 { p.effects.editing_rope = len(ropes)+1 }
			if d.face & ROPE_XRAY != 0 { p.effects.rope_xray = true }
			if editor && k+1 == s.rope_edit && !s.rope_nodes {
				p.effects.selected_rope = {u32(len(ropes)),u32(rope_spans(path,rope_closed(d)))}
			}
			for i in 0 ..< rope_spans(path,rope_closed(d)) {
				append(&ropes,instr_rope_line(path,i,d))
			}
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
			p.curr_body_flags[i] |= 4096
			p.effects.xray = true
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
		append(&patches,patch)
		p.poses[i].sx.w = f32(len(patches))
	}
	if editor && s.edit.drawing && s.edit.phase == 2 && len(s.edit.path) == 2 {
		append(&ropes,instr_rope_line(s.edit.path[:],0,{kind=.Rope,radius=1,color=0xff9930}))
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
	snap.found,e.rim,e.confirm = false,{},false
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
	}
	if !snap.found || !input.mouse_left_dn { return false }
	if origin { e.snap_origin = e.snap_target }
	e.confirm = canvas_snap_pick(snap,&app.gesture,e.mode == .Rotate)
	return e.confirm
}

rope_drag :: proc(app: ^App_State,input: UI_Input) {
	s := &app.instr
	press := s.rope_press
	if !press.active { return }
	if !rope_editing(app) || input.mouse_right_dn || input.focus_lost || app_is_overlay_modal(app) ||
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
	if len(s.details) == 0 || app.draw.parts_only { return false }
	m := input.mouse_pos
	mouse := Vec2_f64(m)
	if rope_editing(app) {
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
	view := instr_work_view(app)
	cam := instr_viewport_camera(view,area)
	vp,_,_,_ := camera_view_proj(cam,rect_width(area)/max(1,rect_height(area)))
	ordinal,hit := u32(0),u32(0)
	best := f64(1e30)
	for d in s.details {
		if d.view != view.id || d.kind != .Rope { continue }
		ordinal += 1
		if rope_hidden(d) { continue }
		path := rope_path(s,d)
		for j in 0 ..< rope_spans(path,rope_closed(d)) {
			p := instr_rope_project(rope_cubic(path,j),vp,area)
			curve := Draw_Curve{kind=.Cubic,a=Vec2_f64(p[0]),u=Vec2_f64(p[1]),v=Vec2_f64(p[2]),b=Vec2_f64(p[3])}
			dist := draw_len(draw_eval(curve,draw_near(curve,mouse))-mouse)
			r := d.radius*f64(rect_height(area)/(2*camera_ortho_half_height(cam)))
			if dist <= r+5 && dist <= best { best,hit = dist,ordinal }
		}
	}
	if hit != 0 { return app_execute_command(app,Cmd_Instr{action=.Select_Rope,id=hit}) }
	s.rope_edit = 0
	rope_only(s,-1)
	return false
}
