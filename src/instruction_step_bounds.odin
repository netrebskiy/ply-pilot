package main

import "core:math"

when #config(BOUNDS_PROFILE,false) { bounds_rebuilds: int }

// Normalized viewport coordinates stay valid across canvas navigation and placement.
Step_Bounds :: struct {
	model: u64,
	id: u32,
	camera: Orbit_Camera,
	wide: bool,
	rect: Rect,
}

instr_step_guide :: proc(app: ^App_State,area,r: Rect,color: u32) {
	for axis in 0..<2 {
		for p in ([2]Vec2{{r.x0,r.y0},{r.x1,r.y1}}) {
			q := p
			q[axis] = axis == 0 ? r.x0+r.x1-p.x : r.y0+r.y1-p.y
			length := abs(q[axis]-p[axis])
			if length < 1 { continue }
			lo,hi := instr_guide_interval(area,p,q-p,1)
			if lo >= hi { continue }
			d := (q-p)/length
			for at := math.floor(lo*length/9)*9; at < hi*length; at += 9 {
				overlay_line(app,area,p+d*at,p+d*min(at+5,length),color,1)
			}
		}
	}
}

// Clip straddling triangles before taking extrema. Clamping the uncut AABB
// would include space occupied only by geometry beyond the viewport.
step_include_triangle :: proc(b: ^Rect,t: [3]Vec2) {
	lo := Vec2{min(t[0].x,t[1].x,t[2].x),min(t[0].y,t[1].y,t[2].y)}
	hi := Vec2{max(t[0].x,t[1].x,t[2].x),max(t[0].y,t[1].y,t[2].y)}
	if hi.x <= 0 || hi.y <= 0 || lo.x >= 1 || lo.y >= 1 { return }
	if lo.x >= b.x0 && lo.y >= b.y0 && hi.x <= b.x1 && hi.y <= b.y1 { return }
	if lo.x < 0 || lo.y < 0 || hi.x > 1 || hi.y > 1 {
		buf: [2][8]Vec2
		for p,i in t { buf[0][i] = p }
		n := 3
		for edge in 0..<4 {
			k := edge/2
			src,dst := buf[edge%2][:],buf[1-edge%2][:]
			prev := src[n-1]
			side := f32(edge%2)
			count := 0
			for p in src[:n] {
				inside := side == 0 ? p[k]>=0 : p[k]<=1
				if inside != (side == 0 ? prev[k]>=0 : prev[k]<=1) {
					q := prev+(p-prev)*((side-prev[k])/(p[k]-prev[k]))
					q[k] = side
					dst[count] = q
					count += 1
				}
				if inside { dst[count] = p; count += 1 }
				prev = p
			}
			if count < 3 { return }
			n = count
		}
		lo,hi = buf[0][0],buf[0][0]
		for p in buf[0][1:n] { for k in 0..<2 { lo[k],hi[k] = min(lo[k],p[k]),max(hi[k],p[k]) } }
	}
	b.x0,b.y0 = min(b.x0,lo.x),min(b.y0,lo.y)
	b.x1,b.y1 = max(b.x1,hi.x),max(b.y1,hi.y)
}

instr_bounds_changed :: proc(a,b: Instr_Override) -> bool {
	hidden := a.visibility & BODY_FLAG_HIDDEN != 0
	if hidden != (b.visibility & BODY_FLAG_HIDDEN != 0) { return true }
	return !hidden && (a.move != b.move || a.stretch != b.stretch || a.rotation != b.rotation && a.rotation != -b.rotation)
}

instr_invalidate_bounds :: proc(s: ^Instr_State,id: u32) {
	delete_key(&s.part_bounds,id)
	s.changed_bounds[id] = true
}

instr_step_pick_rect :: proc(app: ^App_State,v: Instr_View,r: Rect) -> Rect {
	if step_framed(app,v) { return r }
	s,snap := &app.instr,app_get_snapshot(app)
	if snap == nil || len(s.keys) != len(snap.body_fit) { return r }
	camera := instr_viewport_camera(v,{})
	// A 3D gesture previews only the active view. Preserve the committed
	// rectangle so cancelling needs no projection, even after many frames.
	live := len(s.edit.overrides)>0 && !instr_draft(s) && s.views[s.active].id == v.id
	entry := live ? s.edit.preview_bounds : s.part_bounds[v.id]
	if entry.model != snap.generation || entry.id != v.id || entry.camera != camera || entry.wide != (v.square==0) {
		when #config(BOUNDS_PROFILE,false) { bounds_rebuilds += 1 }
		size := instr_size(v)
		vp,_,_,_ := camera_view_proj(camera,size.x/size.y)
		b := Rect{1,1,0,0}
		for key,i in s.keys {
			if !snap.body_fit[i].valid || brep_body_is_flat_only(&snap.model,u32(i)) { continue }
			o := instr_display_pose(s,v.id,key,live)
			if o.visibility & BODY_FLAG_HIDDEN != 0 { continue }
			pivot,center,xrow,yrow := step_projection(vp,snap.body_fit[i].fit,o,1)
			body := snap.model.bodies[i]
			for face in snap.model.faces[body.face_start:][:body.face_count] {
				indices := snap.model.mesh_indices[face.mesh_index_start:][:face.mesh_index_count]
				for j := 0; j+2 < len(indices); j += 3 {
					points: [3]Vec2
					for &p,k in points {
						d := snap.model.mesh_verts[indices[j+k]].pos-pivot
						p = center+Vec2{dot32(d,xrow),dot32(d,yrow)}
					}
					step_include_triangle(&b,points)
				}
			}
			if b == (Rect{0,0,1,1}) { break }
		}
		// Empty steps still need a target for selecting and editing their camera.
		if b.x0 >= b.x1 || b.y0 >= b.y1 { b = {0,0,1,1} }
		entry = {snap.generation,v.id,camera,v.square==0,b}
		if live { s.edit.preview_bounds = entry }
		else { s.part_bounds[v.id] = entry }
	}
	b := entry.rect
	w,h := rect_width(r),rect_height(r)
	return {r.x0+w*b.x0,r.y0+h*b.y0,r.x0+w*b.x1,r.y0+h*b.y1}
}

step_projection :: proc(vp: Mat4,fit: BBox_f64,o: Instr_Override,res: f32) -> (pivot: Vec3,center: Vec2,xrow,yrow: Vec3) {
	mid := (fit.min+fit.max)*0.5
	pivot = Vec3(mid)
	center = camera_project_point(vp,{0,0,res,res},Vec3(mid+o.move))
	for d in 0..<3 {
		axis: Vec3_f64
		axis[d] = 1
		dir := Vec3(instr_rotate(o,instr_stretch(o,axis)))
		q := vp*Vec4{dir.x,dir.y,dir.z,0}
		xrow[d],yrow[d] = q.x*(res/2),-q.y*(res/2)
	}
	return
}

