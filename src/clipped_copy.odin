package main

// The worker gets the selected boundary first, then one contiguous run per
// source object. Its temporary island identifies the run, even for open paths.
make_clipped_shape :: proc(app: ^App_State) -> bool {
	vs,sel := &app.vector_space,app_selection(app)
	if len(sel.curve_slots) == 0 || len(sel.item_slots) != 0 || sel.bound_art != 0 || vs.warp.owner != 0 {
		app_set_status(app,"Select one closed artwork boundary")
		return false
	}
	ids := art_membership(vs)
	root := ids[sel.curve_slots[0]]
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	box: BBox2_f64
	valid := false
	for i in sel.curve_slots {
		c := art_to_draw(vs,&vs.curves[i])
		if ids[i] != root || !trim_source(&vs.curves[i]) {
			app_set_status(app,"Select one closed path or compound")
			return false
		}
		append(&src,c)
		b := draw_bounds(c)
		bbox2_expand_point(&box,b.min,&valid)
		bbox2_expand_point(&box,b.max,&valid)
	}
	for i := root; i >= 0; i = vs.contours.next_member[i]-1 {
		if !art_selected(&vs.curves[i]) { app_set_status(app,"Select the entire boundary"); return false }
	}
	if !clip_closed(src[:]) { app_set_status(app,"The clipping boundary must be closed"); return false }

	near := make([dynamic]int,context.temp_allocator)
	draw_query_slots(vs,box,&near)
	// An enclosing fill may have no edges inside the box. Any such loop
	// crosses the ray from the box center to the right.
	n := len(near)
	y := (box.min.y+box.max.y)*0.5
	draw_query_slots(vs,{{box.max.x,y},{max(f64),y}},&near)
	seen := make(map[int]bool,context.temp_allocator)
	for i,k in near {
		r := ids[i]
		if r == root || seen[r] || k >= n && vs.curves[i].layer != .Engrave { continue }
		seen[r] = true
		if k >= n {
			b,_ := path_frame(vs,r)
			if !draw_overlaps(b.box,box) { continue }
		}
		first := len(src)
		for j := r; j >= 0; j = vs.contours.next_member[j]-1 {
			e := &vs.curves[j]
			if !trim_source(e) {
				resize(&src,first)
				break
			}
			c := art_to_draw(vs,e)
			c.island = u32(r+1)
			append(&src,c)
		}
	}
	if !app.headless { return app_dispatch_async_load(app,.Artwork,"Make Clipped Shape",nil,src[:],.Clip) }
	out,ok := clipped_copy(src[:],vs.next_item_id+1)
	if !ok { app_set_status(app,"No artwork inside the boundary"); return false }
	path_insert(vs,out,false)
	app.draw.changed = true
	return true
}

clip_closed :: proc(src: []Draw_Curve) -> bool {
	links,ok := draw_links(src)
	if !ok { return false }
	for c,i in src {
		if c.kind != .Circle && (links[2*i] < 0 || links[2*i+1] < 0) { return false }
	}
	return len(src) != 0
}

clipped_copy :: proc(src: []Draw_Curve,tag: u32) -> ([]Draw_Curve,bool) {
	start := 0
	for start < len(src) && src[start].selected { start += 1 }
	mask := src[:start]
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	for start < len(src) {
		end := start+1
		for end < len(src) && src[end].island == src[start].island { end += 1 }
		path := src[start:end]
		start = end
		id := tag+u32(len(out))
		if path[0].layer == .Engrave && clip_closed(path) {
			// Two operands, even when either contains several rings. Keep
			// duplicate suppression local to this source, including its holes.
			both := make([]Draw_Curve,len(path)+len(mask),context.temp_allocator)
			copy(both,path)
			copy(both[len(path):],mask)
			ids := make([]int,len(both),context.temp_allocator)
			for &i in ids[len(path):] { i = len(path) }
			pieces := make([dynamic]Draw_Curve,context.temp_allocator)
			path_boolean(both,ids,.Intersect,&pieces,id)
			if len(pieces)>0 && !clip_closed(pieces[:]) { return nil,false }
			append(&out,..pieces[:])
			continue
		}
		for c in path {
			ts := path_splits(c,mask)
			first := -1
			for j in 1 ..< len(ts) {
				p := draw_eval(c,(ts[j-1]+ts[j])*0.5)
				inside := path_inside(mask,p)
				if inside {
					for f in mask {
						b := draw_bounds(f)
						if !snap_line_outside(p,b.min,b.max,1e-7) && draw_len(draw_eval(f,draw_near(f,p))-p) < 1e-7 {
							inside = false
							break
						}
					}
				}
				if inside && first < 0 { first = j-1 }
				if first >= 0 && (!inside || j == len(ts)-1) {
					r := path_interval(c,ts[first],ts[inside ? j : j-1])
					r.island,r.compound = id,c.compound != 0 ? id : 0
					if draw_valid(r) { append(&out,r) }
					first = -1
				}
			}
		}
	}
	return out[:],len(out)>0
}
