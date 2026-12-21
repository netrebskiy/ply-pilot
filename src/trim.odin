package main

import "core:slice"

// Slot numbers stay valid for the revision captured on press. Each hit
// curve contributes its ordered breakpoints only once during the stroke.
Trim_Cut :: struct { slot: int, lo,hi: f64 }
Trim_Stroke :: struct {
	points: [dynamic]Vec2_f64,
	breaks: [dynamic]f64,
	ranges: map[int][2]int,
	cuts: map[Trim_Cut]bool,
	near: [dynamic]int,
	roots: [dynamic]f64,
}

trim_reset :: proc(s: ^Trim_Stroke) {
	delete(s.points)
	delete(s.breaks)
	delete(s.ranges)
	delete(s.cuts)
	delete(s.near)
	delete(s.roots)
	s^ = {}
}

trim_source :: proc(e: ^Art_Curve) -> bool {
	return e.group == 0 && !art_warp_output(e) && e.parent_id == FLAT_ITEM_NONE
}

trim_hit :: proc(app: ^App_State,i: int,t: f64) {
	vs,s := &app.vector_space,&app.trim
	if s.breaks.allocator.procedure == nil {
		s.ranges = make(map[int][2]int,app.allocator)
		s.cuts = make(map[Trim_Cut]bool,app.allocator)
		s.breaks = make([dynamic]f64,app.allocator)
		s.near = make([dynamic]int,app.allocator)
		s.roots = make([dynamic]f64,app.allocator)
	}
	c := art_to_draw(vs,&vs.curves[i])
	if app.draw.mode == 3 {
		if t > 1e-8 && t < 1-1e-8 { s.cuts[Trim_Cut{i,t,t}] = true }
		return
	}
	r,known := s.ranges[i]
	if !known {
		clear(&s.near)
		draw_query_slots(vs,draw_bounds(c),&s.near)
		r.x = len(s.breaks)
		for j in s.near {
			if j == i || !trim_source(&vs.curves[j]) { continue }
			clear(&s.roots)
			draw_roots(c,art_to_draw(vs,&vs.curves[j]),0,1,&s.roots)
			for k in s.roots {
				if c.kind == .Circle && k >= 1-1e-8 { append(&s.breaks,0) }
				else if c.kind == .Circle || k > 1e-8 && k < 1-1e-8 { append(&s.breaks,k) }
			}
		}
		slice.sort(s.breaks[r.x:])
		r.y = r.x
		for k in s.breaks[r.x:] {
			if r.y == r.x || k-s.breaks[r.y-1] > 1e-8 {
				s.breaks[r.y] = k
				r.y += 1
			}
		}
		resize(&s.breaks,r.y)
		s.ranges[i] = r
	}
	ts := s.breaks[r.x:r.y]
	if len(ts) == 0 || c.kind == .Circle && len(ts)<2 { return }
	lo,hi := 0,len(ts)
	for lo < hi {
		m := (lo+hi)/2
		if ts[m] < t { lo = m+1 } else { hi = m }
	}
	cut := Trim_Cut{i,0,1}
	if lo > 0 { cut.lo = ts[lo-1] }
	if lo < len(ts) { cut.hi = ts[lo] }
	if c.kind == .Circle && (lo == 0 || lo == len(ts)) {
		cut.lo,cut.hi = ts[len(ts)-1],1+ts[0]
	}
	s.cuts[cut] = true
}

trim_sample :: proc(app: ^App_State,start,p: Vec2_f64) {
	vs,s := &app.vector_space,&app.trim
	if len(s.points) == 0 {
		s.points = make([dynamic]Vec2_f64,app.allocator)
		append(&s.points,start)
	}
	a := s.points[len(s.points)-1]
	if a == p { return }
	append(&s.points,p)
	line := Draw_Curve{a=a,b=p}
	near := make([dynamic]int,context.temp_allocator)
	draw_query_slots(vs,draw_bounds(line),&near)
	roots := make([dynamic]f64,context.temp_allocator)
	for i in near {
		e := &vs.curves[i]
		if !trim_source(e) { continue }
		c := art_to_draw(vs,e)
		clear(&roots)
		draw_roots(c,line,0,1,&roots)
		for t in roots { trim_hit(app,i,t) }
	}
}

// Subtract all intervals from the original in one pass. For a circle the
// first removed interval also defines the seam, leaving one continuous arc
// across the old seam when appropriate.
trim_keep :: proc(c: Draw_Curve,cuts: []Trim_Cut,mode: int,out: ^[dynamic]Draw_Curve) {
	clear(out)
	if mode == 2 {
		append(out,draw_sub(c,cuts[0].lo,cuts[0].hi))
		return
	}
	last,end := f64(0),f64(1)
	for cut,j in cuts {
		if c.kind == .Circle && mode != 3 && j == 0 { end = cut.lo+1 }
		else if cut.lo-last > 1e-8 { append(out,draw_sub(c,last,cut.lo)) }
		last = cut.hi
	}
	if end-last > 1e-8 { append(out,draw_sub(c,last,end)) }
}

trim_commit :: proc(app: ^App_State) -> bool {
	vs := &app.vector_space
	cuts := make([dynamic]Trim_Cut,0,len(app.trim.cuts),context.temp_allocator)
	for cut in app.trim.cuts { append(&cuts,cut) }
	if len(cuts) == 0 { return false }
	slice.sort_by(cuts[:],proc(a,b: Trim_Cut) -> bool {
		return a.slot < b.slot || a.slot == b.slot && a.lo < b.lo
	})
	pieces := make([dynamic]Draw_Curve,context.temp_allocator)
	before := len(vs.curves)
	deleted := make([dynamic]int,context.temp_allocator)
	for k := 0; k < len(cuts); {
		i := cuts[k].slot
		first := k
		for k < len(cuts) && cuts[k].slot == i { k += 1 }
		old := vs.curves[i]
		c := art_to_draw(vs,&old)
		trim_keep(c,cuts[first:k],app.draw.mode,&pieces)
		a,b := art_ids(vs,&old)
		count := 0
		for &piece in pieces {
			if !draw_valid(piece) { continue }
			ids: [2]u32
			if draw_len(piece.a-c.a) < 1e-9 { piece.a,ids.x = c.a,a }
			if draw_len(piece.b-c.b) < 1e-9 { piece.b,ids.y = c.b,b }
			piece.nodes,piece.targets = 0,0
			id := old.id
			if count > 0 {
				vs.next_item_id += 1
				id = vs.next_item_id
			}
			edge := art_from_draw(vs,piece,id,old.parent_id,ids)
			edge.rot_deg = old.rot_deg
			if count == 0 {
				vs.curves[i] = edge
			} else {
				append(&vs.curves,edge)
			}
			count += 1
		}
		if count == 0 {
			if old.id == vs.selected_item { vs.selected_item = FLAT_ITEM_NONE }
			append(&deleted,i)
		}
	}
	if len(deleted)>0 {
		n,j := deleted[0],0
		for i in n ..< len(vs.curves) {
			if j<len(deleted) && i == deleted[j] { j += 1; continue }
			vs.curves[n] = vs.curves[i]
			n += 1
		}
		resize(&vs.curves,n)
		vs.contours.valid = false
	}
	vs.revision += 1
	if len(deleted)>0 || len(vs.curves) != before { vector_index_items(vs) }
	return true
}

trim_execute :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	vs,s := &app.vector_space,&app.draw
	if cmd.stroke != nil {
		if s.mode != 1 || len(cmd.stroke)<2 { return false }
		for p in cmd.stroke[1:] { trim_sample(app,cmd.stroke[0],p) }
	} else if s.mode == 1 && cmd.drag != {} && len(app.trim.points) == 0 {
		trim_sample(app,cmd.p,cmd.p+cmd.drag)
	}
	if len(app.trim.points) == 0 {
		i,part := draw_pick(vs,cmd.p)
		if i < 0 || part >= 0 || !trim_source(&vs.curves[i]) {
			app_set_status(app,"Pick a free artwork path")
			return false
		}
		if s.mode == 4 { return heal_trim(app,i,cmd.p) }
		trim_hit(app,i,draw_near(art_to_draw(vs,&vs.curves[i]),cmd.p))
	}
	if !trim_commit(app) { app_set_status(app,"No trimmable intersection"); return false }
	return true
}

trim_preview :: proc(app: ^App_State,vr: Rect,mouse: Vec2_f64) {
	vs,s := &app.vector_space,&app.trim
	red := pack_rgba8(255,91,75,255)
	if app.draw.mode == 4 {
		p := app.draw.pressed ? app.draw.down : mouse
		i,part := draw_pick(vs,p)
		if i < 0 || part >= 0 { return }
		h,ok := heal_plan(vs,i,p)
		if ok {
			for c in h.removed { draw_preview_curve(app,vr,c,true,{},red) }
			for c in h.bridge { draw_preview_curve(app,vr,c,true,{},pack_rgba8(60,255,186,255)) }
		}
		return
	}
	if !app.draw.pressed || app.draw.pending_revision != vs.revision { return }
	for p,k in s.points {
		if k>0 { overlay_line(app,vr,vector_mm_to_screen(vs,vr,s.points[k-1]),vector_mm_to_screen(vs,vr,p),ui_theme_color(&app.ui,.Selection_Outline)) }
	}
	for cut in s.cuts {
		c := art_to_draw(vs,&vs.curves[cut.slot])
		draw_preview_curve(app,vr,draw_sub(c,cut.lo,cut.hi),true,{},red)
	}
}
