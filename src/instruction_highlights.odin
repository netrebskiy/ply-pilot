package main

// The brush is a tool preference. Each applied mark owns its color, including
// on linked occurrences. Zero retains the original orange in older projects.
Highlight_Mode :: enum { Off, Faces, Paint }

instr_highlight_command :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if c.action == .End_Highlights {
		s.highlight_mode,s.highlight_hover = .Off,0
		return true
	}
	if c.action == .Highlight_Color {
		color,valid := instr_color(c.text)
		if !valid { return false }
		s.highlight_color = color
		return true
	}
	if instr_draft(s) || app.studio != .Instructions { return false }
	if c.action == .Highlight_Faces || c.action == .Paint_Highlights {
		// A saved layout may have the canvas maximized. Reveal the existing
		// Step 3D and Inspector tabs without resetting the user's layout.
		if pid,tab,ok := panel_find_view(app.panels,.Step_3D); ok {
			app.panels.zoom_root = PANEL_NULL
			if props,idx,found := panel_find_view(app.panels,.Inspector); found && props!=pid {
				app.panels.nodes[props].selected_tab = idx
			}
			_ = app_execute_command_inner(app,Cmd_Select_Tab{panel_id=pid,tab_idx=tab})
		}
		s.highlight_mode = c.action == .Highlight_Faces ? .Faces : .Paint
		s.highlight_hover,s.edit.pick_requested = 0,false
		app.design_lmb_down = false
		app_set_status(app,"Click in Step 3D · Ctrl+click to remove · Change highlight color in Inspector · Esc to finish")
		return true
	}
	id := s.views[s.active].id
	if c.action == .Recolor_Highlights {
		for &d in s.details {
			if d.kind!=.Patch || d.view!=id || d.color==s.highlight_color { continue }
			d.color,d.radius,s.changed = s.highlight_color,0,true
		}
		return true
	}
	snap := app_get_snapshot(app)
	m := &snap.model
	if int(c.id)>=len(m.faces) { return false }
	body := m.faces[c.id].body_id
	if int(body)>=len(s.keys) || brep_body_is_flat_only(m,body) { return false }
	key := s.keys[body]
	if !instr_shown(s,id,key) { return false }
	face := c.id-m.bodies[body].face_start
	// A face may carry several independent clipped contact bands. Number
	// them front to back, in the same order as the shader's linked list.
	at,first := -1,len(s.details)
	ordinal := u32(0)
	for i:=len(s.details)-1; i>=0; i-=1 {
		d := s.details[i]
		if d.view!=id || d.kind!=.Patch || d.key!=key || d.face!=face { continue }
		first = i
		ordinal += 1
		if c.add && d.p[1]!={} { continue }
		if c.reference==0 || c.reference==ordinal { at = i; break }
	}
	if at<0 {
		if c.reference!=0 { return false }
		if c.action==.Remove_Highlight { return true }
		// Keep existing contact bands above the new whole-face background.
		d := Instr_Detail{view=id,key=key,face=face,kind=.Patch,color=s.highlight_color}
		append(&s.details,d)
		if first<len(s.details)-1 {
			copy(s.details[first+1:],s.details[first:len(s.details)-1])
			s.details[first] = d
		}
	} else if c.action==.Paint_Highlight {
		d := &s.details[at]
		if d.color==s.highlight_color { return true }
		d.color,d.radius = s.highlight_color,0
	} else {
		ordered_remove(&s.details,at)
		// A manual removal is an authored step too. Protect the remaining
		// illustration from automatic regeneration across the manual.
		for &d in s.details {
			if d.view==id && d.kind==.Patch { d.radius = 0 }
		}
	}
	s.changed = true
	return true
}

// Picking already established the visible face. Test each finite patch in
// screen space after applying the same occurrence transform as Step 3D.
instr_highlight_hit :: proc(app: ^App_State,fid: u32,mouse: Vec2) -> u32 {
	s,snap := &app.instr,app_get_snapshot(app)
	f := snap.model.faces[fid]
	b := snap.model.bodies[f.body_id]
	key := s.keys[f.body_id]
	view := instr_work_view(app)
	o,_ := instr_override(s,view.id,key)
	box := snap.body_fit[f.body_id].fit
	center := (box.min+box.max)*0.5
	area := app.ui.design_rect
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(view,area),rect_width(area)/rect_height(area))
	n := u32(0)
	for i:=len(s.details)-1; i>=0; i-=1 {
		d := s.details[i]
		if d.view!=view.id || d.kind!=.Patch || d.key!=key || d.face!=fid-b.face_start { continue }
		n += 1
		if d.p[1]=={} { return n }
		// The GPU clips a cylindrical band only along its axis. Recover the
		// same local coordinate on the picked triangle, including in an
		// exploded or stretched view. There is no planar second axis.
		if d.p[2]=={} && f.surface_type==u32(Surface_Type.Cylinder) {
			m := &snap.model
			indices := m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count]
			for k:=0; k+2<len(indices); k+=3 {
				xy: [3]Vec2
				h: [3]f64
				for index,j in indices[k:][:3] {
					pos := m.mesh_verts[index].pos
					local := Vec3_f64{f64(pos.x),f64(pos.y),f64(pos.z)}
					xy[j] = camera_project_point(vp,area,Vec3(instr_reference_point(o,center,local)))
					h[j] = dot64(local-d.p[0],d.p[1])/dot64(d.p[1],d.p[1])
				}
				u,v,q := xy[1]-xy[0],xy[2]-xy[0],mouse-xy[0]
				det := u.x*v.y-u.y*v.x
				if abs(det)<1e-8 { continue }
				x,y := (q.x*v.y-q.y*v.x)/det,(q.y*u.x-q.x*u.y)/det
				if min(x,y,1-x-y)< -0.00001 { continue }
				z := h[0]+f64(x)*(h[1]-h[0])+f64(y)*(h[2]-h[0])
				if z>= -0.00001 && z<=1.00001 { return n }
			}
			continue
		}
		origin := d.p[0]+f.normal*dot64(f.origin-d.p[0],f.normal)
		a := camera_project_point(vp,area,Vec3(instr_reference_point(o,center,origin)))
		u := camera_project_point(vp,area,Vec3(instr_reference_point(o,center,origin+d.p[1])))-a
		v := camera_project_point(vp,area,Vec3(instr_reference_point(o,center,origin+d.p[2])))-a
		q := mouse-a
		det := u.x*v.y-u.y*v.x
		if abs(det)<1e-8 { continue }
		x,y := (q.x*v.y-q.y*v.x)/det,(q.y*u.x-q.x*u.y)/det
		if x< -0.00001 || x>1.00001 || y< -0.00001 || y>1.00001 { continue }
		if d.p[3].x!=0 && d.p[3].y>0 {
			r := d.p[3]
			dx := max(0,1-f64(r.x<0 ? x : 1-x)/abs(r.x))
			dy := max(0,1-f64(1-y)/r.y)
			if dx*dx+dy*dy>1 { continue }
		}
		return n
	}
	return 0
}

instr_highlight_input :: proc(app: ^App_State,input: UI_Input) {
	s := &app.instr
	if app.design_orbiting || app.design_panning || s.dragging {
		s.highlight_hover = 0
		return
	}
	fid,_,waiting := instr_pick_surface(app,input.mouse_pos,.Normal,!input.mouse_left_dn)
	if waiting { return }
	s.highlight_hover = 0
	if int(fid)>=len(app_get_snapshot(app).model.faces) { return }
	s.highlight_hover = fid+1
	if !input.mouse_left_dn { return }
	mouse := Vec2{f32(i32(input.mouse_pos.x))+0.5,f32(i32(input.mouse_pos.y))+0.5}
	hit := instr_highlight_hit(app,fid,mouse)
	action := input.ctrl ? Instr_Action.Remove_Highlight : s.highlight_mode==.Paint ? .Paint_Highlight : .Toggle_Highlight
	app_push_command(app,Cmd_Instr{action=action,id=fid,reference=hit,add=hit==0})
}
