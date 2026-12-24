package main

import "core:math"
import "core:mem"
import "core:slice"

// A viewport, a canvas frame and a print tile all draw the same assembly.
// Missing poses mean the original positions, without an identity array.
View_3D :: struct {
	rect: Rect,
	cam: Orbit_Camera,
	poses: []Instr_Pose_GPU,
	flags: []u32,
	effects: Instr_Effects,
	content: ^Layout_View,
	frame: Step_Frame,
	image: int, // zero is live, negative awaits coverage, positive indexes the board atlas
}

// Retain visible GPU buffers for one edit. Picking and print use independent
// scene data. Only active-step slots need a packed set of moving poses.
Layout_View :: struct {
	identity_poses: bool,
	id: u64,
	flags,poses,rope_buffer: Scene_Buffer,
	rope_changes: [2]int,
	flag_key,pose_key,pose_base: u64,
	moving: []int,
	updates: []Instr_Pose_GPU,
	effects: Instr_Effects,
}

layout_views_trim :: proc(r: ^D3D11_Renderer,keep: int) {
	for len(r.layout_views) > keep {
		slot := pop(&r.layout_views)
		for gpu in ([]^Scene_Buffer{&slot.flags,&slot.poses,&slot.rope_buffer}) {
			safe_release(&gpu.srv)
			safe_release(&gpu.buf)
		}
		delete(slot.moving,r.layout_views.allocator)
		delete(slot.updates,r.layout_views.allocator)
		delete(slot.effects.ropes,r.layout_views.allocator)
		delete(slot.effects.patches,r.layout_views.allocator)
		free(slot,r.layout_views.allocator)
	}
}

layout_view :: proc(app: ^App_State,id: u64) -> ^Layout_View {
	r := &app.renderer
	i := r.layout_count
	if i < len(r.layout_views) && r.layout_views[i].id != id { layout_views_trim(r,i) }
	if i == len(r.layout_views) {
		if r.layout_views.allocator.procedure == nil { r.layout_views = make([dynamic]^Layout_View,app.allocator) }
		slot := new(Layout_View,app.allocator)
		slot.id = id
		append(&r.layout_views,slot)
	}
	r.layout_count += 1
	return r.layout_views[i]
}

layout_pose_begin :: proc(app: ^App_State,slot: ^Layout_View,p: ^Render_Scene_Params) {
	e := &app.instr.edit
	delete(slot.moving,app.allocator)
	delete(slot.updates,app.allocator)
	n := e.instances != nil ? len(e.instances) : len(e.bodies)
	slot.moving = make([]int,n,app.allocator)
	if e.instances != nil {
		for member,i in e.instances { slot.moving[i] = member.body }
		slice.sort(slot.moving)
	} else { copy(slot.moving,e.bodies[:]) }
	slot.updates = make([]Instr_Pose_GPU,n,app.allocator)
	for body,i in slot.moving { slot.updates[i] = p.poses[body] }
	slot.pose_base = hash_bytes_simd(mem.slice_to_bytes(slot.moving),slot.pose_key)
	slot.pose_key = hash_bytes_simd(mem.slice_to_bytes(slot.updates),slot.pose_base)
}

layout_pose_preview :: proc(s: ^Instr_State,slot: ^Layout_View,snap: ^Render_Snapshot,view: u32) {
	for body,i in slot.moving {
		o := instr_display_pose(s,view,s.keys[body],true)
		pose := instr_gpu_pose(o,snap.body_fit[body].fit)
		// Patch links and motion flags were filled by instr_effects at setup.
		pose.sx.w,pose.sy.w = slot.updates[i].sx.w,slot.updates[i].sy.w
		slot.updates[i] = pose
	}
	slot.pose_key = hash_bytes_simd(mem.slice_to_bytes(slot.updates),slot.pose_base)
}

view_prepare :: proc(app: ^App_State,p: ^Render_Scene_Params,index := -1,preview := true,layout := false) {
	snap := p.curr_snap
	if snap == nil { return }
	steps := app.studio == .Instructions || index >= 0
	p.plates,p.plate_key = snap.plate_frames,snap.generation
	if steps || len(app.instr.details) > 0 || len(app.vector_space.items) > 0 {
		instr_prepare(app,snap)
		p.plates,p.plate_key = app.instr.plates[:],app.instr.plate_key
		p.score_swaps = app.instr.score_swaps[:]
	}
	if steps {
		if e := &app.instr.edit; index < 0 && preview && e.pick == .Axis && e.feature.found { p.highlight_edge = e.feature.edge+1 }
		if rim := app.instr.edit.rim; index < 0 && preview && rim.found { p.highlight_edge = rim.edge_id+1 }
		view := index < 0 ? instr_work_view(app) : app.instr.views[index]
		if layout {
			slot := layout_view(app,u64(view.id))
			p.content = slot
			if slot.poses.srv != nil && slot.flags.srv != nil {
				p.effects = slot.effects
				p.identity_poses = slot.identity_poses
				if len(slot.moving) > 0 { layout_pose_preview(&app.instr,slot,snap,view.id) }
				if k := p.effects.editing_rope; k != 0 && len(app.instr.edit.copies) > 0 && app.instr.edit.rope {
					rope_copy_lines(&app.instr,p.effects.ropes[k-1:])
					slot.rope_changes = {k-1,len(p.effects.ropes)}
				} else if k != 0 && app.instr.edit.rope {
					s := &app.instr
					d := s.details[s.rope_edit-1]
					path := s.edit.path[:]
					n := rope_spans(path,rope_closed(d))
					first,limit := rope_range(path,d)
					touched := s.edit.touched[:]
					// Each knot contributes to its incoming and outgoing spans.
					prev := -1
					for i in 0 ..< (len(touched) == 0 ? n : 2*len(touched)) {
						j := i
						if len(touched) > 0 {
							j = touched[i/2]-1+i%2
							if j < 0 && rope_closed(d) { j = n-1 }
							if j < 0 || j >= n || j == prev { continue }
							prev = j
						}
						if j < first || j >= limit { continue }
						line := instr_rope_line(path,j,d)
						span_index := k-1+j-first
						if p.effects.ropes[span_index] == line { continue }
						p.effects.ropes[span_index] = line
						if slot.rope_changes[1] == 0 { slot.rope_changes[0] = span_index }
						slot.rope_changes[0] = min(slot.rope_changes[0],span_index)
						slot.rope_changes[1] = max(slot.rope_changes[1],span_index+1)
					}
				}
				instr_view_camera(app,p,index,preview,view)
				return
			}
		}
		p.curr_body_flags = make([]u32,len(snap.model.bodies),context.temp_allocator)
		instr_view_camera(app,p,index,preview,view)
		instr_appearance(app,p,index,preview,view)
		if index < 0 && preview && app.draw.parts_only {
			// Layout mode affects the editor only, including X-rayed ropes.
			p.effects.rope_xray = false
			for &line in p.effects.ropes { line[3].w = 16384 }
		}
		if slot := p.content; slot != nil {
			slot.identity_poses = p.identity_poses && app.instr.edit.bodies == nil
			p.identity_poses = slot.identity_poses
			slot.flag_key = hash_bytes_simd(mem.slice_to_bytes(p.curr_body_flags))
			slot.pose_key = hash_bytes_simd(mem.slice_to_bytes(p.poses))
			if app.instr.edit.bodies != nil && view.id == instr_work_view(app).id {
				layout_pose_begin(app,slot,p)
			}
			delete(slot.effects.ropes,app.allocator)
			delete(slot.effects.patches,app.allocator)
			slot.effects = {selected_rope=p.effects.selected_rope,editing_rope=p.effects.editing_rope,xray=p.effects.xray,rope_xray=p.effects.rope_xray,motion=p.effects.motion,
				ropes=make([][4]Vec4,len(p.effects.ropes),app.allocator),
				patches=make([][3]Vec4,len(p.effects.patches),app.allocator)}
			slot.rope_changes[0],slot.rope_changes[1] = 0,len(p.effects.ropes)
			copy(slot.effects.ropes,p.effects.ropes)
			copy(slot.effects.patches,p.effects.patches)
		}
	} else {
		p.disable_stock = !app.preview_plywood
		p.curr_body_flags = make([]u32,len(snap.model.bodies),context.temp_allocator)
		arrange_appearance(app,p)
	}
	s := &app.instr
	if preview && index < 0 && s.editing_color && s.color_action == .Engraving {
		if ink,ok := instr_color(ui_text_input_str(&s.note)); ok {
			// Only the live scene borrows the preview. Tiles use its plate buffer.
			plates := make([]Instr_Plate_GPU,len(p.plates),context.temp_allocator)
			copy(plates,p.plates)
			for &plate,i in plates {
				if app.selected_parts[i] { plate.axis.w = transmute(f32)ink }
			}
			p.plates,p.plate_key = plates,hash_bytes_simd(mem.slice_to_bytes(plates))
		}
	}
}

// Direct camera commands and viewport navigation have the same destination.
// Never return a pointer to a published camera.
view_camera :: proc(app: ^App_State) -> ^Orbit_Camera {
	if app.studio != .Instructions { return &app.camera }
	return instr_camera(&app.instr,instr_work_view(app))
}

instr_camera :: proc(s: ^Instr_State,v: Instr_View) -> ^Orbit_Camera {
	if v.id == 0 { s.draft_camera = v.camera; return &s.draft_camera }
	s.preview_view,s.preview_camera = u64(v.id),v.camera
	return &s.preview_camera
}

// Pan input is measured in viewport heights. A framed view has a larger
// display extent than its saved crop, but uses the same camera controls.
view_navigate :: proc(app: ^App_State,action: Instr_Action,d: Vec3,instructions: bool) -> bool {
	cam,display := &app.camera,app.camera
	if instructions {
		if app_get_snapshot(app) == nil || app.instr.edit.mode != .None && action != .Orbit { return false }
		view := instr_work_view(app)
		cam = instr_camera(&app.instr,view)
		display = instr_viewport_camera(view,app.ui.design_rect)
	}
	#partial switch action {
	case .Orbit: camera_free_orbit(cam,d.x,d.y,d.z)
	case .Turntable: camera_turntable(cam,d.x,d.y)
	case .Pan:
		right,up,_ := camera_basis(display)
		cam.target += (up*d.y-right*d.x)*(2*camera_ortho_half_height(display))
	case .Zoom: cam.distance = clamp_f32(cam.distance*math.pow(f32(0.88),d.x),1,50000)
	}
	if instructions { app.instr.changed = false }
	return true
}

view_mouse_orbit :: proc(app: ^App_State,input: UI_Input,dr: Rect) {
	if input.mouse_delta == {} { return }
	c := rect_center(dr)
	r_lim := f32(0.42) * min(rect_width(dr), rect_height(dr))
	prev := input.mouse_pos - input.mouse_delta
	if math.hypot(prev.x - c.x, prev.y - c.y) > r_lim {
		a_prev := math.atan2(prev.y - c.y, prev.x - c.x)
		a_cur := math.atan2(input.mouse_pos.y - c.y, input.mouse_pos.x - c.x)
		droll := a_cur - a_prev
		if droll > math.PI  { droll -= 2.0 * math.PI }
		if droll < -math.PI { droll += 2.0 * math.PI }
		app_push_command(app, Cmd_Orbit_Camera{droll = droll})
	} else {
		app_push_command(app, Cmd_Orbit_Camera{dyaw = -input.mouse_delta.x * 0.008, dpitch = input.mouse_delta.y * 0.008})
	}
}

view_touch_camera :: proc(app: ^App_State,input: UI_Input,dr: Rect) {
	d,pan,zoom := input.touch_scroll,input.touch_pan,input.touch_zoom
	if !input.touch_routed {
		if input.ctrl { zoom,d = d.y,{} }
		else if input.shift { pan,d = d,{} }
	}
	if d == {} && pan == {} && zoom == 0 { return }
	if app.studio == .Instructions && !app.instr.dragging {
		app.instr.touching = app_execute_command(app,Cmd_Instr{action=.Begin})
		if !app.instr.touching { return }
	}
	if d != {} {
		radians_per_pixel :: 0.4*math.PI/180
		_ = app_execute_command(app,Cmd_Orbit_Camera{dyaw=-d.x*radians_per_pixel,dpitch=d.y*radians_per_pixel,turntable=true})
	}
	if pan != {} { _ = app_execute_command(app,Cmd_Pan_Camera{dx_px=pan.x,dy_px=pan.y,vp_h=rect_height(dr)}) }
	if zoom != 0 { _ = app_execute_command(app,Cmd_Zoom_Camera{wheel_delta=zoom}) }
}

view_camera_key :: proc(key: u32) -> (Instr_Action,bool) {
	switch key {
	case 'A': return .Align_Face,true
	case 'R': return .Restore_Camera,true
	case '1': return .Front,true
	case '2': return .Right,true
	case '3': return .Top,true
	case '4': return .Isometric,true
	case '5': return .Reverse,true
	case 'F': return .Frame,true
	}
	return {},false
}

view_camera_preset :: proc(app: ^App_State,snap: ^Render_Snapshot,cam: ^Orbit_Camera,action: Instr_Action) -> bool {
	#partial switch action {
	case .Align_Face:
		id := app.selected_face
		n: Vec3_f64
		ok := false
		if int(id) < len(snap.model.faces) && Surface_Type(snap.model.faces[id].surface_type) == .Plane {
			if app.studio == .Instructions {
				n,ok = instr_face_direction(snap,&app.instr,instr_work_view(app),id,{})
			} else {
				n,ok = normalize64(snap.model.faces[id].normal)
			}
		}
		if !ok { app_set_status(app,"Select a visible planar face first"); return false }
		fwd := -Vec3{f32(n.x),f32(n.y),f32(n.z)}
		right,up,_ := camera_basis(cam^)
		if math.abs(dot32(fwd,up)) > 0.999 { up = cross32(right,fwd) }
		right = normalize32(cross32(fwd,up))
		cam.basis_fwd,cam.basis_right,cam.basis_up,cam.has_basis = fwd,right,cross32(right,fwd),true
	case .Reverse: camera_free_orbit(cam,math.PI,0)
	case .Reset_Roll, .Front, .Right, .Top, .Isometric:
		_,_,fwd := camera_basis(cam^)
		cam.has_basis = false
		#partial switch action {
		case .Front: cam.yaw,cam.pitch = -math.PI/2,0
		case .Right: cam.yaw,cam.pitch = 0,0
		case .Top: cam.yaw,cam.pitch = -math.PI/2,math.PI/2
		case .Isometric: cam.yaw,cam.pitch = -math.PI/4,math.asin(f32(1/math.sqrt(f64(3))))
		case .Reset_Roll:
			cam.yaw = math.atan2(-fwd.y,-fwd.x)
			cam.pitch = math.asin(clamp_f32(-fwd.z,-1,1))
		}
	case: return false
	}
	return true
}
