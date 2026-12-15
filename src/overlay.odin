package main

import "core:math"
import "core:fmt"
import "core:slice"

// The snapshot stream ends with Overlay records. Keep them separate at runtime
// so sheet selection, nesting, diff resolution and export never see them.
PACKED_OVERLAY :: u8(4)
PACKED_ART :: u8(5)

Overlay_Line :: struct {
	a, b: Vec2_f64,
	layer: Proj_Layer,
	id: u32,
	selected: bool,
}

Overlay_Mode :: enum { Off, Prefix, Line, End }
Overlay_View :: struct {
	rect: Rect,
	pan, start: Vec2_f64,
	zoom: f32,
	layer: Proj_Layer,
	mode: Overlay_Mode,
	panning, inspect: bool,
}

pack_workspace_item :: proc(vs: ^Vector_Space_State, i: int) -> Packed_Flat_Item {
	if i < len(vs.items) { return pack_flat_item(vs.items[i]) }
	j := i-len(vs.items)
	if j >= len(vs.overlays) {
		l := vs.art[j-len(vs.overlays)]
		return {kind = PACKED_ART, pos_mm = l.a, size_mm = l.b, id = l.id, flags = u8(l.selected), sheet_rank = u16(l.layer)}
	}
	p := pack_flat_item(vs.overlays[j])
	p.kind = PACKED_OVERLAY
	return p
}

restore_workspace_item :: proc(vs: ^Vector_Space_State, p: Packed_Flat_Item) {
	if p.kind == PACKED_ART {
		append(&vs.art, Overlay_Line{p.pos_mm,p.size_mm,Proj_Layer(p.sheet_rank),p.id,p.flags != 0})
	} else if p.kind == PACKED_OVERLAY {
		for it in vs.overlays {
			if it.source_comp_idx == p.source_comp_idx && it.token_str_id == p.token_str_id && (it.source_comp_idx != max(u32) || it.source_body_id == p.source_body_id) { return }
		}
		part := p
		part.kind = u8(Flat_Item_Kind.Part)
		append(&vs.overlays, unpack_flat_item(part))
	} else {
		append(&vs.items, unpack_flat_item(p))
	}
}

Overlay_Pick :: struct {
	tasks: []Send_Flat_Task,
	index: int,
	relink: u32,
}

overlay_cancel_pick :: proc(app: ^App_State) {
	if app.overlay_pick.tasks != nil {
		delete(app.overlay_pick.tasks, app.allocator)
		app.overlay_pick = {}
		app.hovered_face = max(u32)
	}
}

overlay_focus :: proc(app: ^App_State, kind: View_Kind) -> bool {
	pid, _, found := panel_find_view(&app.panels, kind)
	if !found && kind == .Overlay { pid, _, _ = panel_find_view(&app.panels, .Vector_Space) }
	if !app_execute_command_inner(app, Cmd_Open_View{panel_id = pid, view_kind = kind}) { return false }
	if app.panels.zoom_root != PANEL_NULL && app.panels.zoom_root != app.panels.focused {
		app.panels.zoom_root = PANEL_NULL
	}
	return true
}

overlay_select :: proc(vs: ^Vector_Space_State, id: u32, line := false, additive := false) -> bool {
	found := id == 0
	for &l in vs.art {
		if line && l.id == id { l.selected = !additive || !l.selected; found = true } else if !additive { l.selected = false }
	}
	for &it in vs.overlays {
		if !line && it.id == id { it.selected = !additive || !it.selected; found = true } else if !additive { it.selected = false }
	}
	return found
}

// A component's projected cut contour can come from the opposite face.
// Use the side the user sees as the identity, including after Flip Side.
overlay_flat_face :: proc(snap: ^Render_Snapshot, it: ^Flat_Item) -> u32 {
	if int(it.source_comp_idx) < len(snap.comp_analysis) {
		ca := snap.comp_analysis[it.source_comp_idx]
		if ca.lay_flattable && (it.source_face_id == ca.default_front_face || it.source_face_id == ca.default_back_face) {
			return it.flipped_side ? ca.default_back_face : ca.default_front_face
		}
	}
	return it.source_face_id
}

overlay_send :: proc(app: ^App_State, c: Cmd_Send_Overlay) -> bool {
	app.overlay_changed = false
	snap := app_get_snapshot(app)
	if snap == nil || app_is_loading(app) { return false }
	overlay_cancel_pick(app)
	m := &snap.model
	vs := &app.vector_space
	tasks := make([dynamic]Send_Flat_Task, 0, 8, context.temp_allocator)
	if c.relink != 0 {
		valid := false
		for it in vs.overlays { if it.id == c.relink && it.stale { valid = true } }
		if !valid { return false }
	}
	if c.arrange {
		for &it in vs.items {
			if !it.selected || it.kind != .Part || it.detached || it.stale { continue }
			fid := overlay_flat_face(snap, &it)
			if int(fid) >= len(m.faces) { continue }
			append(&tasks, Send_Flat_Task{body_id = m.faces[fid].body_id, face_id = fid, comp_idx = it.source_comp_idx, reuse_proj = it.proj_id})
		}
	} else if c.explicit || c.pick || c.relink != 0 {
		bid, fid, ci := max(u32), max(u32), max(u32)
		if c.explicit {
			if int(c.face) >= len(m.faces) || Surface_Type(m.faces[c.face].surface_type) != .Plane { return false }
			fid = c.face
			bid = m.faces[fid].body_id
			ci = m.bodies[bid].component_idx
		}
		append(&tasks, Send_Flat_Task{body_id = bid, face_id = fid, comp_idx = ci})
	} else {
		seen := make(map[u32]bool, context.temp_allocator)
		for sel, bi in app.selected_parts {
			if !sel { continue }
			body := m.bodies[bi]
			ci := body.component_idx
			if ci != max(u32) {
				if seen[ci] { continue }
				seen[ci] = true
				if flat := m.components[ci].flat_body_id; int(flat) < len(m.bodies) { body = m.bodies[flat] }
			}
			fid := max(u32)
			for &it in vs.items {
				if it.kind != .Part || it.stale || it.detached { continue }
				if (ci != max(u32) && it.source_comp_idx == ci) || it.source_body_id == u32(bi) {
					fid = overlay_flat_face(snap, &it)
					break
				}
			}
			if fid == max(u32) && int(ci) < len(snap.comp_analysis) && snap.comp_analysis[ci].lay_flattable {
				fid = snap.comp_analysis[ci].default_front_face
			}
			if int(fid) < len(m.faces) {
				src := m.faces[fid].body_id
				if src != body.body_id && !brep_body_is_flat_only(m, src) {
					local := fid - m.bodies[src].face_start
					fid = local < body.face_count ? body.face_start + local : max(u32)
				}
			} else {
				planes := 0
				for fi in body.face_start ..< body.face_start + body.face_count {
					if Surface_Type(m.faces[fi].surface_type) == .Plane { fid = fi; planes += 1 }
				}
				if planes == 0 { app_set_status(app, "Part has no planar face"); return false }
				if planes > 1 { fid = max(u32) }
			}
			append(&tasks, Send_Flat_Task{body_id = body.body_id, comp_idx = ci, face_id = fid})
		}
	}
	if len(tasks) == 0 { app_set_status(app, "Select a linked part first"); return false }
	for t, i in tasks {
		if t.face_id != max(u32) { continue }
		if !overlay_focus(app, .Design_Space) { return false }
		app.overlay_pick = {make([]Send_Flat_Task, len(tasks), app.allocator), i, c.relink}
		copy(app.overlay_pick.tasks, tasks[:])
		overlay_prompt(app)
		return true
	}
	return overlay_dispatch(app, tasks[:], c.relink)
}

overlay_prompt :: proc(app: ^App_State) {
	p := &app.overlay_pick
	t := p.tasks[p.index]
	if p.relink == 0 && t.body_id == max(u32) {
		app_set_status(app, "Overlay: pick a planar face in 3D (Esc cancels)")
	} else if p.relink != 0 {
		app_set_status(app, "Relink Overlay #%d: pick a planar face in 3D (Esc cancels)", p.relink)
	} else {
		app_set_status(app, "Overlay: pick a planar face on %s (Esc cancels)", brep_body_name(&app_get_snapshot(app).model, int(t.body_id)))
	}
}

overlay_choose_face :: proc(app: ^App_State, fid: u32) -> bool {
	snap := app_get_snapshot(app)
	p := &app.overlay_pick
	if snap == nil || p.tasks == nil || int(fid) >= len(snap.model.faces) { return false }
	f := snap.model.faces[fid]
	t := &p.tasks[p.index]
	if Surface_Type(f.surface_type) != .Plane || (t.body_id != max(u32) && f.body_id != t.body_id) {
		overlay_prompt(app)
		return false
	}
	t.body_id, t.face_id, t.comp_idx = f.body_id, fid, snap.model.bodies[f.body_id].component_idx
	for i in p.index+1 ..< len(p.tasks) {
		if p.tasks[i].face_id == max(u32) { p.index = i; overlay_prompt(app); return true }
	}
	defer overlay_cancel_pick(app)
	return overlay_dispatch(app, p.tasks, p.relink)
}

overlay_dispatch :: proc(app: ^App_State, tasks: []Send_Flat_Task, relink: u32) -> bool {
	snap := app_get_snapshot(app)
	m := &snap.model
	vs := &app.vector_space
	seen := make(map[[2]u32]bool, context.temp_allocator)
	count := 0
	existing := u32(0)
	for &t in tasks {
		for &part in vs.items {
			if !overlay_matches(&part,t.comp_idx,t.body_id) { continue }
			t.face_id = overlay_flat_face(snap,&part)
			t.reuse_proj = part.proj_id
			break
		}
		if int(t.face_id) >= len(m.faces) { return false }
		bid := m.faces[t.face_id].body_id
		key := [2]u32{t.comp_idx, t.comp_idx == max(u32) ? bid : 0}
		if seen[key] { continue }
		seen[key] = true
		match := false
		for &it in vs.overlays {
			if it.id == relink { continue }
			if it.stale {
				token := brep_component_token(m, int(t.comp_idx))
				if relink != 0 || token == "" || token != flat_item_token(vs, &it) { continue }
			} else if it.source_comp_idx != t.comp_idx { continue }
			if t.comp_idx == max(u32) && it.source_body_id != bid { continue }
			if relink != 0 { app_set_status(app, "Face already in Overlay"); return false }
			existing, match = it.id, true
			break
		}
		if match { continue }
		tasks[count] = t
		count += 1
	}
	if count == 0 {
		if !overlay_focus(app, .Overlay) { return false }
		app_set_status(app, "Already in Overlay")
		return overlay_select(vs, existing)
	}
	needs_work := false
	for t in tasks[:count] { if t.reuse_proj == 0 { needs_work = true } }
	if !needs_work {
		jd := Send_Flat_Job_Data{snap = snap, tasks = tasks[:count], overlay = true}
		return overlay_commit(app, &jd)
	}
	return app_dispatch_projection(app, snap, tasks[:count], true, relink)
}

// Locations are unrotated upper-left corners, as in Arrange.
overlay_extent :: proc(it: Flat_Item) -> Vec2_f64 {
	x := rotate_vec2_cw_deg({it.size_mm.x, 0}, it.rot_deg)
	y := rotate_vec2_cw_deg({0, it.size_mm.y}, it.rot_deg)
	return {math.abs(x.x)+math.abs(y.x), math.abs(x.y)+math.abs(y.y)}
}

overlay_bounds :: proc(it: Flat_Item) -> BBox2_f64 {
	c := it.pos_mm + it.size_mm*0.5
	h := overlay_extent(it)*0.5
	return {min = c-h, max = c+h}
}

// Test the first available gap in each row. Coplanar groups move as one box.
overlay_free_spot :: proc(items: []Flat_Item, size: Vec2_f64, skip: u32) -> Vec2_f64 {
	p := Vec2_f64{}
	for {
		next_y := f64(1e30)
		first := p.x
		for it in items {
			if it.id == skip { continue }
			b := overlay_bounds(it)
			if p.y >= b.max.y+18 || p.y+size.y+18 <= b.min.y { continue }
			next_y = min(next_y,b.max.y+18)
			if p.x < b.max.x+18 && p.x+size.x+18 > b.min.x { p.x = b.max.x+18 }
		}
		if first == p.x { return p }
		if p.x+size.x > 1000 { p = {0,next_y} }
	}
}

overlay_commit :: proc(app: ^App_State, jd: ^Send_Flat_Job_Data) -> bool {
	vs := &app.vector_space
	m := &jd.snap.model
	for t in jd.tasks {
		if t.err != .None || (t.reuse_proj != 0 && proj_pool_slot(&vs.proj_pool, t.reuse_proj) < 0) { return false }
	}
	if !overlay_focus(app, .Overlay) { return false }
	next := u32(1)
	_ = overlay_select(vs,0)
	for &it in vs.overlays { next = max(next, it.id+1) }
	placed := make([]bool, len(jd.tasks), context.temp_allocator)
	group := make([dynamic]Flat_Item, 0, len(jd.tasks), context.temp_allocator)
	for first, i in jd.tasks {
		if placed[i] { continue }
		clear(&group)
		ref := first.proj.basis
		lo, hi := Vec2_f64{}, Vec2_f64{}
		for j in i ..< len(jd.tasks) {
			if placed[j] { continue }
			t := &jd.tasks[j]
			basis := t.proj.basis
			if i != j && (first.reuse_proj != 0 || t.reuse_proj != 0 || math.abs(dot64(basis.n,ref.n)) < 1-1e-9 ||
			   math.abs(dot64(basis.origin-ref.origin,ref.n)) > COPLANAR_TOL_MM) { continue }
			placed[j] = true
			pid := t.reuse_proj
			if pid == 0 { pid = proj_pool_intern(&vs.proj_pool, t.proj) }
			b := vs.proj_pool.bboxes[proj_pool_slot(&vs.proj_pool, pid)]
			bid := m.faces[t.face_id].body_id
			name := brep_body_name(m, int(bid))
			token := ""
			qty := u32(1)
			if int(t.comp_idx) < len(m.components) {
				name = brep_component_name(m, int(t.comp_idx))
				token = brep_component_token(m, int(t.comp_idx))
				qty = max(qty, m.components[t.comp_idx].visible_qty)
			}
			it := Flat_Item{
				id = jd.relink != 0 ? jd.relink : next, kind = .Part, parent_id = FLAT_ITEM_NONE,
				source_comp_idx = t.comp_idx, source_body_id = bid, source_face_id = t.face_id,
				part_group_id = t.face_id-m.bodies[bid].face_start, qty = qty, proj_id = pid,
				token_str_id = str_pool_intern(&vs.str_pool, token), name_str_id = str_pool_intern(&vs.str_pool, name),
				size_mm = b.max-b.min, selected = jd.relink != 0 || j == 0,
			}
			next += 1
			if t.reuse_proj == 0 {
				mid := (b.min+b.max)*0.5
				world := basis.origin + basis.u*mid.x + basis.v*mid.y
				pt := planar_project_point_ortho(ref, world)
				it.pos_mm = Vec2_f64{pt.x,-pt.y} - it.size_mm*0.5
				it.rot_deg = math.atan2(-dot64(basis.u,ref.v), dot64(basis.u,ref.u))*180/math.PI
				it.flipped_side = dot64(basis.n,ref.n) < 0
			}
			bounds := overlay_bounds(it)
			if len(group) == 0 { lo, hi = bounds.min, bounds.max }
			for k in 0 ..< 2 { lo[k] = min(lo[k],bounds.min[k]); hi[k] = max(hi[k],bounds.max[k]) }
			append(&group, it)
		}
		offset := overlay_free_spot(vs.overlays[:], hi-lo, jd.relink) - lo
		for &it in group {
			it.pos_mm += offset
			if jd.relink == 0 {
				append(&vs.overlays, it)
			} else {
				for &old in vs.overlays { if old.id == jd.relink { it.pos_mm = old.pos_mm; old = it; break } }
			}
		}
	}
	app.overlay_view.inspect = true
	vs.art_dirty = true
	app.overlay_changed = true
	app_set_status(app, "Overlay: %d unique faces", len(vs.overlays))
	return true
}

// BRP0 has no persistent face token. Only carry a link through an unchanged
// component and matching face frame. An uncertain match keeps its old pool ID.
overlay_reconcile :: proc(app: ^App_State, old, snap: ^Render_Snapshot) {
	vs := &app.vector_space
	m := &snap.model
	for &it in vs.overlays {
		if it.stale { continue }
		it.stale = true
		ci := brep_find_component_by_token(m, flat_item_token(vs, &it))
		if ci < 0 || old == nil || int(it.source_face_id) >= len(old.model.faces) { continue }
		bid := m.components[ci].flat_body_id
		if int(bid) >= len(m.bodies) { continue }
		display := bid
		if brep_body_is_flat_only(m, bid) {
			for node in m.nodes {
				if node.component_idx == u32(ci) && node.display_body_id != max(u32) { display = node.display_body_id; break }
			}
		}
		if int(display) >= len(app.diff.curr_body_diff) || app.diff.curr_body_diff[display] != .Unchanged { continue }
		body := m.bodies[bid]
		if it.part_group_id >= body.face_count { continue }
		fid := body.face_start+it.part_group_id
		a, b := old.model.faces[it.source_face_id], m.faces[fid]
		if a.origin != b.origin || a.normal != b.normal || a.u_axis != b.u_axis || a.area != b.area || a.loop_count != b.loop_count { continue }
		it.source_comp_idx, it.source_body_id, it.source_face_id = u32(ci), bid, fid
		it.qty = max(u32(1), m.components[ci].visible_qty)
		it.name_str_id = str_pool_intern(&vs.str_pool, brep_component_name(m, ci))
		it.stale = false
	}
}

// The palette can be docked alongside Arrange. Emit into the clipped UI batch
// so it never borrows Arrange's retained vertex buffer or camera.
overlay_outline :: proc(ui: ^UI_State, vs: ^Vector_Space_State, it: Flat_Item, origin: Vec2, zoom: f64, clip: Rect, color: u32) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, it.proj_id)
	if slot < 0 { return }
	b := pp.bboxes[slot]
	center := (b.min+b.max)*0.5
	dst := it.pos_mm+it.size_mm*0.5
	x := rotate_vec2_cw_deg({zoom,0}, it.rot_deg)
	y := Vec2_f64{x.y,-x.x}
	if it.flipped_side { y = -y }
	point :: proc(p, center, x, y: Vec2_f64, base: Vec2) -> Vec2 {
		v := x*(p.x-center.x)+y*(p.y-center.y)
		return base + Vec2{f32(v.x), f32(v.y)}
	}
	base := origin + Vec2{f32(dst.x*zoom), f32(dst.y*zoom)}
	q := UI_Quad{clip_rect = {clip.x0,clip.y0,clip.x1,clip.y1}, color = color}
	line :: proc(ui: ^UI_State, q: UI_Quad, a, b: Vec2) {
		v := q
		v.flags_border = 16
		v.rect = {min(a.x,b.x)-2,min(a.y,b.y)-2,max(a.x,b.x)+2,max(a.y,b.y)+2}
		v.uv_rect = {a.x,a.y,b.x,b.y}
		ui_push_quad(&ui.draw_list,v)
	}
	start := pp.loop_start[slot]
	for lp in pp.loops[start:start+pp.loop_count[slot]] {
		if Proj_Layer(lp.layer) != .Cut { continue }
		for seg in pp.segs[lp.seg_start:lp.seg_start+lp.seg_count] {
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				line(ui,q,point(seg.p0,center,x,y,base),point(seg.p1,center,x,y,base))
			case .Polyline:
				for k in 1 ..< int(seg.pt_count) {
					i := int(seg.pt_start)+k
					a := point({pp.pts_x[i-1],pp.pts_y[i-1]},center,x,y,base)
					b := point({pp.pts_x[i],pp.pts_y[i]},center,x,y,base)
					line(ui,q,a,b)
				}
			case .Arc, .Circle:
				c := point(seg.center,center,x,y,base)
				r := f32(seg.radius*zoom)
				a, span := f64(0), 2.0*math.PI
				if Proj_Seg_Kind(seg.kind) == .Arc {
					ccw := seg.is_ccw != 0
					span = normalize_angle_2pi(ccw ? seg.end_angle-seg.start_angle : seg.start_angle-seg.end_angle)
					if span < 1e-9 { span = 2*math.PI }
					a = ccw == it.flipped_side ? seg.start_angle : seg.end_angle
					a = it.rot_deg*math.PI/180 + (it.flipped_side ? a : -a)
				}
				q.flags_border = 32
				q.corner_radius = r
				q.rect = {c.x-r-2,c.y-r-2,c.x+r+2,c.y+r+2}
				q.uv_rect = {c.x,c.y,f32(a),f32(span)}
				ui_push_quad(&ui.draw_list,q)
			case .Cubic_Bezier:
				a, b := point(seg.p0,center,x,y,base), point(seg.p1,center,x,y,base)
				u, v := point(seg.c1,center,x,y,base), point(seg.c2,center,x,y,base)
				q.flags_border = 64
				q.rect = {a.x,a.y,b.x,b.y}
				q.uv_rect = {u.x,u.y,v.x,v.y}
				ui_push_quad(&ui.draw_list,q)
			}
		}
	}
}

overlay_matches :: proc(it: ^Flat_Item, ci, bid: u32) -> bool {
	if it.kind != .Part || it.detached || it.stale || it.diff_kind == .Removed { return false }
	return ci == max(u32) ? it.source_body_id == bid : it.source_comp_idx == ci
}

overlay_valid_line :: proc(a,b: Vec2_f64) -> bool {
	d := math.hypot(a.x-b.x,a.y-b.y)
	return d > 1e-9 && !math.is_inf(d)
}

overlay_local :: proc(it: ^Flat_Item, b: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
	q := rotate_vec2_cw_deg(p-it.pos_mm-it.size_mm*0.5,-it.rot_deg)
	if !it.flipped_side { q.y = -q.y }
	return q+(b.min+b.max)*0.5
}

overlay_cross :: proc(a,b: Vec2_f64) -> f64 { return a.x*b.y-a.y*b.x }

overlay_cut_edge :: proc(ts: ^[dynamic]f64, a,d,p,q: Vec2_f64) {
	e := q-p
	k := overlay_cross(d,e)
	if math.abs(k) < 1e-14 {
		if math.abs(overlay_cross(p-a,d)) < 1e-9 {
			i := math.abs(d.x) > math.abs(d.y) ? 0 : 1
			append(ts,(p[i]-a[i])/d[i],(q[i]-a[i])/d[i])
		}
		return
	}
	u := overlay_cross(p-a,d)/k
	if u >= -1e-10 && u <= 1+1e-10 { append(ts,overlay_cross(p-a,e)/k) }
}

// Isolate line/cubic intersections by the signed control hull, without tessellating.
overlay_cut_cubic :: proc(ts: ^[dynamic]f64, a,d,p,u,v,q: Vec2_f64, depth := 0) {
	h0,h1 := overlay_cross(p-a,d),overlay_cross(u-a,d)
	h2,h3 := overlay_cross(v-a,d),overlay_cross(q-a,d)
	lo,hi := min(h0,h1,h2,h3),max(h0,h1,h2,h3)
	if lo > 0 || hi < 0 { return }
	if depth >= 42 || hi-lo < 1e-12 {
		i := math.abs(d.x) > math.abs(d.y) ? 0 : 1
		append(ts,(p[i]-a[i])/d[i],(q[i]-a[i])/d[i])
		return
	}
	pu,uv,vq := (p+u)*0.5,(u+v)*0.5,(v+q)*0.5
	l,r := (pu+uv)*0.5,(uv+vq)*0.5
	m := (l+r)*0.5
	overlay_cut_cubic(ts,a,d,p,pu,l,m,depth+1)
	overlay_cut_cubic(ts,a,d,m,r,vq,q,depth+1)
}

overlay_cut_round :: proc(ts: ^[dynamic]f64, a,d: Vec2_f64, seg: Packed_Proj_Seg) {
	p,v := a-seg.center,d
	r := seg.radius
	if Proj_Seg_Kind(seg.kind) == .Polyline {
		det := overlay_cross(seg.c1,seg.c2)
		if math.abs(det) < 1e-14 { return }
		p = Vec2_f64{overlay_cross(p,seg.c2),overlay_cross(seg.c1,p)}/det
		v = Vec2_f64{overlay_cross(v,seg.c2),overlay_cross(seg.c1,v)}/det
		r = 1
	}
	ll := v.x*v.x+v.y*v.y
	cross := overlay_cross(p,v)
	disc := r*r*ll-cross*cross
	if disc < 0 || ll == 0 { return }
	t := -(p.x*v.x+p.y*v.y)/ll
	h := math.sqrt(disc)/ll
	for f in ([2]f64{t-h,t+h}) {
		q := p+v*f
		if Proj_Seg_Kind(seg.kind) != .Arc || angle_in_arc_sweep(seg.start_angle,seg.end_angle,math.atan2(q.y,q.x),seg.is_ccw != 0) { append(ts,f) }
	}
}

// Work in the unrotated projection frame. Classify intervals against closed
// cut loops only. A point on either boundary belongs to the material.
overlay_clip :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, line: Overlay_Line, ts: ^[dynamic]f64) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp,it.proj_id)
	if slot < 0 || it.stale { return }
	b := pp.bboxes[slot]
	a := overlay_local(it,b,line.a)
	z := overlay_local(it,b,line.b)
	if !segment_intersects_rect(a,z,b) { return }
	d := z-a
	clear(ts)
	append(ts,0.0,1.0)
	ls := pp.loop_start[slot]
	for lp in pp.loops[ls:ls+pp.loop_count[slot]] {
		if lp.is_open != 0 || Proj_Layer(lp.layer) != .Cut { continue }
		for seg in pp.segs[lp.seg_start:lp.seg_start+lp.seg_count] {
			switch Proj_Seg_Kind(seg.kind) {
			case .Line: overlay_cut_edge(ts,a,d,seg.p0,seg.p1)
			case .Arc,.Circle: overlay_cut_round(ts,a,d,seg)
			case .Cubic_Bezier: overlay_cut_cubic(ts,a,d,seg.p0,seg.c1,seg.c2,seg.p1)
			case .Polyline:
				if seg.c1 != {} && seg.c2 != {} { overlay_cut_round(ts,a,d,seg); continue }
				for k in 1 ..< int(seg.pt_count) {
					j := int(seg.pt_start)+k
					overlay_cut_edge(ts,a,d,{pp.pts_x[j-1],pp.pts_y[j-1]},{pp.pts_x[j],pp.pts_y[j]})
				}
			}
		}
	}
	slice.sort(ts^[:])
	local := Flat_Item{kind = .Part, parent_id = FLAT_ITEM_NONE, proj_id = it.proj_id, pos_mm = {b.min.x,-b.max.y}}
	prev := f64(0)
	merge := false
	for t in ts^ {
		if t <= prev+1e-12 || t > 1 { continue }
		p := a+d*((prev+t)*0.5)
		p.y = -p.y
		eps := Vec2_f64{1e-8,1e-8}
		inside := part_contour_hit(vs,&local,{p,p},true) || part_contour_hit(vs,&local,{p-eps,p+eps},false,true)
		if inside {
			if merge { vs.fragments[len(vs.fragments)-1].b = a+d*t }
			else { append(&vs.fragments,Overlay_Line{a+d*prev,a+d*t,line.layer,line.id,false}) }
		}
		merge,prev = inside,t
	}
}

// Derived ranges are shared by all copies. Only source lines enter snapshots.
overlay_refresh :: proc(app: ^App_State, restore: bool) {
	vs := &app.vector_space
	if restore {
		vs.art_dirty = true
		app.overlay_view.mode = .Off
		if len(vs.art) > 0 { app.overlay_view.layer = vs.art[len(vs.art)-1].layer }
	}
	if len(vs.overlays) == 0 && len(vs.fragments) == 0 && !vs.art_dirty { return }
	snap := app_get_snapshot(app)
	index := make(map[[2]u32]int,context.temp_allocator)
	for &it,i in vs.overlays {
		if it.stale { continue }
		key := [2]u32{it.source_comp_idx,it.source_comp_idx == max(u32) ? it.source_body_id : 0}
		index[key] = i
	}
	for &part in vs.items {
		if part.kind != .Part || part.detached || part.stale || snap == nil { continue }
		key := [2]u32{part.source_comp_idx,part.source_comp_idx == max(u32) ? part.source_body_id : 0}
		i,ok := index[key]
		if !ok { continue }
		it := &vs.overlays[i]
		if it.proj_id == part.proj_id { continue }
		fid := overlay_flat_face(snap,&part)
		slot := proj_pool_slot(&vs.proj_pool,part.proj_id)
		if slot < 0 || int(fid) >= len(snap.model.faces) { continue }
		b := vs.proj_pool.bboxes[slot]
		it.source_face_id, it.source_body_id = fid,snap.model.faces[fid].body_id
		it.part_group_id = fid-snap.model.bodies[it.source_body_id].face_start
		it.size_mm, it.proj_id = b.max-b.min,part.proj_id
		vs.art_dirty = true
	}
	if vs.art_dirty {
		clear(&vs.fragments)
		ts := make([dynamic]f64,0,32,context.temp_allocator)
		for &it in vs.overlays {
			it.art_first = len(vs.fragments)
			for line in vs.art { overlay_clip(vs,&it,line,&ts) }
			it.art_count = len(vs.fragments)-it.art_first
		}
		vs.art_dirty = false
		vs.revision += 1
		app.renderer.vectors_valid = false
	}
	for &part in vs.items {
		if part.kind != .Part { continue }
		part.art_count = 0
		if part.detached || part.stale { continue }
		key := [2]u32{part.source_comp_idx,part.source_comp_idx == max(u32) ? part.source_body_id : 0}
		if i,ok := index[key]; ok {
			it := &vs.overlays[i]
			part.art_first,part.art_count = it.art_first,it.art_count
		}
	}
}
