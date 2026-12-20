package main

import "core:math"
import "core:slice"

Heal_Path :: struct {
	edges: []Draw_Curve,
	index: map[int]int,
	closed: bool,
}

Heal_Plan :: struct {
	removed,bridge,result: []Draw_Curve,
}

// Walk the actual node links. A loose end starts an open cutter, while
// the picked edge starts a cycle. Reject branches and compound siblings.
heal_path :: proc(vs: ^Vector_Space_State,slot: int) -> (path: Heal_Path,ok: bool) {
	ct := &vs.contours
	count := 0
	first := slot*2
	for i := ct.path_ids[slot]; i >= 0; i = ct.next_member[i]-1 {
		e := &vs.curves[i]
		if !trim_source(e) || e.layer != vs.curves[slot].layer { return }
		count += 1
		for node,j in e.ends {
			switch len(art_incident(ct,node)) {
			case 1: first = 2*i+j
			case 2:
			case: return
			}
		}
	}
	path.edges = make([]Draw_Curve,count,context.temp_allocator)
	path.index = make(map[int]int,count,context.temp_allocator)
	k := first
	for &c,i in path.edges {
		if k < 0 || k/2 in path.index { return }
		e := &vs.curves[k/2]
		c = art_to_draw(vs,e)
		if k%2 != 0 { c = draw_reverse(c) }
		path.index[k/2] = i
		ends := art_incident(ct,e.ends[1-k%2])
		k = len(ends) == 2 ? ends[0]+ends[1]-(k~1) : -1
	}
	path.closed = k == first
	return path,path.closed || k < 0
}

// Integer parts of the path parameters index edges. A wrapped interval
// may cross the first vertex or the parameter seam of a circle.
heal_span :: proc(edges: []Draw_Curve,a,end: f64) -> []Draw_Curve {
	b := end < a ? end+f64(len(edges)) : end
	if len(edges) == 1 && edges[0].kind == .Circle {
		arc := make([]Draw_Curve,1,context.temp_allocator)
		arc[0] = draw_sub(edges[0],a,b)
		return arc
	}
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	for i := int(a); f64(i)<b; i += 1 {
		lo,hi := max(0.0,a-f64(i)),min(1.0,b-f64(i))
		if hi-lo > 1e-8 { append(&out,path_interval(edges[i%len(edges)],lo,hi)) }
	}
	return out[:]
}

heal_plan :: proc(vs: ^Vector_Space_State,i: int,p: Vec2_f64) -> (h: Heal_Plan,ok: bool) {
	ids := art_membership(vs)
	target,valid := heal_path(vs,i)
	if !valid || !target.closed { return }
	cutter: Heal_Path
	near := make([dynamic]int,context.temp_allocator)
	roots := make([dynamic]f64,context.temp_allocator)
	a,b: [2]f64
	n := 0
	for c,k in target.edges {
		clear(&near)
		draw_query_slots(vs,draw_bounds(c),&near)
		for j in near {
			if ids[j] == ids[i] || !trim_source(&vs.curves[j]) { continue }
			other := art_to_draw(vs,&vs.curves[j])
			clear(&roots)
			draw_roots(c,other,0,1,&roots)
			if len(roots) == 0 { continue }
			if n == 0 {
				cutter,valid = heal_path(vs,j)
				if !valid { return }
			}
			m,found := cutter.index[j]
			if !found { return }
			d := cutter.edges[m]
			for t in roots {
				u := draw_near(d,draw_eval(c,t))
				if draw_len(draw_eval(d,u)-draw_eval(c,t)) > 1e-6 { return }
				if math.abs(draw_cross(draw_normal(c,t),draw_normal(d,u))) < 1e-7 { return }
				x,y := f64(k)+t,f64(m)+u
				if x >= f64(len(target.edges))-1e-8 { x = 0 }
				if cutter.closed && y >= f64(len(cutter.edges))-1e-8 { y = 0 }
				if !cutter.closed && (y < 1e-8 || y >= f64(len(cutter.edges))-1e-8) { return }
				repeat := false
				for q in 0 ..< n {
					if math.abs(a[q]-x)<1e-8 && math.abs(b[q]-y)<1e-8 { repeat = true }
				}
				if repeat { continue }
				if n == 2 { return }
				a[n],b[n] = x,y
				n += 1
			}
		}
	}
	if n != 2 { return }
	if !cutter.closed && (path_inside(target.edges,cutter.edges[0].a) ||
	   path_inside(target.edges,cutter.edges[len(cutter.edges)-1].b)) { return }
	if a[0]>a[1] { a[0],a[1] = a[1],a[0] }
	if b[0]>b[1] { b[0],b[1] = b[1],b[0] }
	pick := draw_near(target.edges[0],p)
	if pick < a[0] || pick > a[1] { a[0],a[1] = a[1],a[0] }
	h.removed = heal_span(target.edges,a[0],a[1])
	keep := heal_span(target.edges,a[1],a[0])
	if len(keep)==0 || len(h.removed)==0 { return }
	inside :: proc(boundary,span: []Draw_Curve) -> bool {
		return len(span)>0 && path_inside(boundary,draw_eval(span[0],0.5))
	}
	h.bridge = heal_span(cutter.edges,b[0],b[1])
	if !inside(target.edges,h.bridge) {
		if !cutter.closed { return }
		h.bridge = heal_span(cutter.edges,b[1],b[0])
		if !inside(target.edges,h.bridge) { return }
	} else if cutter.closed && inside(target.edges,heal_span(cutter.edges,b[1],b[0])) { return }
	from,to := keep[len(keep)-1].b,keep[0].a
	if draw_len(from-h.bridge[0].a)>1e-6 {
		slice.reverse(h.bridge)
		for &c in h.bridge { c = draw_reverse(c) }
	}
	if draw_len(from-h.bridge[0].a)>1e-6 || draw_len(to-h.bridge[len(h.bridge)-1].b)>1e-6 { return }
	h.bridge[0].a,h.bridge[len(h.bridge)-1].b = from,to
	h.result = make([]Draw_Curve,len(keep)+len(h.bridge),context.temp_allocator)
	copy(h.result,keep)
	copy(h.result[len(keep):],h.bridge)
	for &c in h.result {
		if !draw_valid(c) { return }
		c.layer,c.island,c.compound,c.targets = target.edges[0].layer,vs.next_item_id+1,0,0
	}
	return h,clip_closed(h.result)
}

heal_trim :: proc(app: ^App_State,i: int,p: Vec2_f64) -> bool {
	vs := &app.vector_space
	h,ok := heal_plan(vs,i,p)
	if !ok {
		app_set_status(app,"Pick a closed outline crossed twice by one cutter")
		return false
	}
	vector_space_clear_selection(vs)
	art_select_path(vs,i,true)
	path_insert(vs,h.result,true)
	return true
}
