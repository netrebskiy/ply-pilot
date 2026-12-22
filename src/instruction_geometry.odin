package main

Instr_Feature :: struct {
	found,curve: bool,
	point,dir: Vec3_f64,
	edge: u32,
	reach: f64,
	visited: int,
}

// Require the candidate's supporting face in the raster neighborhood at
// the feature itself. The pointer can be on an exposed part of a covered face.
instr_exposed :: proc(r: ^D3D11_Renderer,fid: u32,p,mouse: Vec2) -> bool {
	x,y := int(p.x)-int(mouse.x)+PICK_RADIUS,int(p.y)-int(mouse.y)+PICK_RADIUS
	for j in max(0,y-2)..<min(PICK_SIZE,y+3) {
		for i in max(0,x-2)..<min(PICK_SIZE,x+3) {
			if r.pick_faces[j][i] == fid+1 { return true }
		}
	}
	return false
}

instr_reference_point :: proc(o: Instr_Override,center,p: Vec3_f64) -> Vec3_f64 {
	return center+o.move+instr_rotate(o,instr_stretch(o,p-center))
}

// Only the rasterized face supplies candidates. Cylindrical display walls
// can lack coedges, so consult their occurrence's cap loops as well.
instr_features :: proc(app: ^App_State,snap: ^Render_Snapshot,fid: u32,vp: Mat4,area: Rect,mouse: Vec2) -> (best: Instr_Feature) {
	s,r := &app.instr,&app.renderer
	e := &s.edit
	m := &snap.model
	if int(fid) >= len(m.faces) { return }
	f := m.faces[fid]
	id := f.body_id
	if !instr_visible(s,snap,int(id)) || e.pick == .Origin && !app.selected_parts[id] { return }
	o,_ := instr_override(s,instr_work_view(app).id,s.keys[id])
	box := snap.body_fit[id].fit
	center := (box.min+box.max)*0.5
	body := m.bodies[id]
	faces := m.faces[fid:][:1]
	if Surface_Type(f.surface_type) == .Cylinder && f.loop_count == 0 { faces = m.faces[body.face_start:][:body.face_count] }
	limit := f64(10)
	for face in faces {
		for loop in m.loops[face.loop_start:][:face.loop_count] {
			for co in m.coedges[loop.coedge_start:][:loop.coedge_count] {
				best.visited += 1
				edge := m.edges[co.edge_id]
				kind := Curve_Type(edge.curve_type)
				axis := e.pick == .Axis
				if axis && kind != .Line && kind != .Arc && kind != .Circle { continue }
				if !axis && (kind == .Circle || kind == .Ellipse) { continue }
				a := instr_reference_point(o,center,brep_eval_edge(m,edge,0))
				b := instr_reference_point(o,center,brep_eval_edge(m,edge,1))
				dir,open := normalize64(b-a)
				if kind != .Circle && !open { continue }
				if !axis {
					for p in ([2]Vec3_f64{a,b}) {
						pt := camera_project_point(vp,area,Vec3(p))
						dist := draw_len(Vec2_f64(pt-mouse))
						if dist <= 10 && !instr_exposed(r,fid,pt,mouse) { continue }
						if dist < 90 && e.marker_count < len(e.markers) {
							seen := false
							for q in e.markers[:e.marker_count] { if pt == q { seen = true; break } }
							if !seen { e.markers[e.marker_count] = pt; e.marker_count += 1 }
						}
						if dist < limit {
							limit = dist
							best.point,best.found = p,true
						}
					}
					continue
				}
				candidate := Instr_Feature{found=true,point=a,dir=dir,edge=co.edge_id,curve=kind != .Line}
				segments := 1
				if candidate.curve {
					candidate.point = instr_reference_point(o,center,edge.p0)
					candidate.dir = instr_normal(o,edge.p1)
					if candidate.dir == {} || edge.radius <= 0 { continue }
					segments = 64
				}
				prev := camera_project_point(vp,area,Vec3(a))
				nearest := prev
				distance := f64(1e30)
				for j in 1..=segments {
					p := b
					if j != segments { p = instr_reference_point(o,center,brep_eval_edge(m,edge,f64(j)/f64(segments))) }
					pt := camera_project_point(vp,area,Vec3(p))
					u,v := Vec2_f64(mouse-prev),Vec2_f64(pt-prev)
					along := v*clamp(draw_dot(u,v)/max(1e-12,draw_dot(v,v)),0,1)
					if d := draw_len(u-along); d < distance { distance,nearest = d,prev+Vec2(along) }
					prev = pt
				}
				if distance < limit && instr_exposed(r,fid,nearest,mouse) {
					candidate.visited = best.visited
					best,limit = candidate,distance
				}
			}
		}
	}
	return
}

// During a modal edit the committed poses and visibility stay fixed. Read
// the outstanding hover before submitting a different pixel, so a moving
// pointer keeps receiving results. Clicks always resolve the current pixel.
instr_pick_surface :: proc(app: ^App_State,mouse: Vec2,kind: enum { Normal, Feature, Rim },hover: bool) -> (fid: u32,sample: Vec2,waiting: bool) {
	e,r := &app.instr.edit,&app.renderer
	area,snap := app.ui.design_rect,app_get_snapshot(app)
	if !r.initialized || snap == nil || !rect_contains(area,mouse) || app.ui.mouse_over_ui {
		e.pick_requested = false
		return max(u32),mouse,false
	}
	cam := instr_viewport_camera(instr_work_view(app),area)
	nearby,features := kind != .Normal,kind == .Feature
	k := r.pick_key
	px,py := i32(mouse.x),i32(mouse.y)
	same := e.pick_requested && k.x == i32(e.request_mouse.x) && k.y == i32(e.request_mouse.y) &&
	        k.generation == snap.generation && k.camera == cam &&
	        k.rect == area && k.nearby == nearby && k.features == features
	current := k.x == px && k.y == py
	completed := false
	if same && r.pick_pending && (hover || current) {
		fid,_ = render_read_pick(r,hover)
		if r.pick_pending {
			if hover { app.needs_redraw = true }
			return max(u32),mouse,hover
		}
		sample,completed = e.request_mouse,true
	}
	if same && current && r.pick_valid { return r.pick_id,mouse,false }

	// Pick against the original assembly even while showing a snapped move.
	rp := Render_Scene_Params{curr_snap=snap,design_rect=area}
	view_prepare(app,&rp,preview=false)
	id,_ := render_pick_face(r,snap,cam,area,px,py,rp.curr_body_flags,hover,rp.poses,nearby,features)
	e.pick_requested,e.request_mouse = true,mouse
	if !r.pick_pending || !hover { return id,mouse,false }
	app.needs_redraw = true
	// The CPU face neighborhood still belongs to the completed sample.
	if completed { return fid,sample,false }
	return max(u32),mouse,same
}

instr_pick_input :: proc(app: ^App_State,input: UI_Input) {
	s := &app.instr
	e := &s.edit
	e.pick_mouse = input.mouse_pos
	fid,mouse,waiting := instr_pick_surface(app,input.mouse_pos,.Feature,!input.mouse_left_dn)
	if waiting { return }
	instr_edit_restore(s)
	old := e.feature
	e.modified,e.marker_count,e.feature = false,0,{}
	if !e.pick_requested { return }
	area,snap := app.ui.design_rect,app_get_snapshot(app)
	cam := instr_viewport_camera(instr_work_view(app),area)
	vp,_,_,_ := camera_view_proj(cam,rect_width(area)/rect_height(area))
	if fid != max(u32) { e.feature = instr_features(app,snap,fid,vp,area,mouse) }
	if e.pick == .Axis {
		// Keep the marker reachable across a bore, including intermediate
		// asynchronous misses. Only its central disk accepts a click.
		if old.curve {
			dist := draw_len(Vec2_f64(camera_project_point(vp,area,Vec3(old.point))-mouse))
			if dist <= 9 || !e.feature.found && dist <= old.reach {
				e.feature = old
				e.feature.found = dist <= 9
			}
		}
		if e.feature.curve && e.feature.found {
			e.feature.reach = draw_len(Vec2_f64(camera_project_point(vp,area,Vec3(e.feature.point))-mouse))+10
		}
		if !e.feature.found || !input.mouse_left_dn { return }
		e.pick,e.start,e.pivot,e.guide = .Locked,mouse,e.feature.point,e.feature.dir
		e.preview_mm = 0
		return
	}
	if !e.feature.found { return }
	if e.pick == .Origin {
		if input.mouse_left_dn {
			e.snap_origin,e.pick = e.feature.point,.Destination
			e.reference = snap.model.faces[fid].body_id+1
		}
		return
	}
	e.valid = instr_transform(app,{action=.Transform,mode=.Move,world=true,relative=e.instances != nil,reference=e.reference,displacement=e.feature.point-e.snap_origin})
	e.modified,s.changed = s.changed,false
	if input.mouse_left_dn && e.valid { _ = app_execute_command(app,Cmd_Instr{action=.Accept_Edit}) }
}
