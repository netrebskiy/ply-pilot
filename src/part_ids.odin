package main

import "base:intrinsics"
import "core:math"
import "core:slice"

ID_HEIGHT :: 2.5
ID_CLEARANCE :: 0.2

ID_Placement :: struct {
	active,cancel: bool,
	labels: [dynamic]Flat_Item,
	existing,centered,unassigned,duplicates: int,
}

cancel_part_ids :: proc(job: ^Export_Job) {
	intrinsics.atomic_store(&job.placement.cancel,true)
}

ID_Search :: struct {
	vs: ^Vector_Space_State,
	sources: map[u32]u32,
	index: [dynamic]Draw_Extent,
	slots: []int,
	near: [dynamic]int,
	reserved: map[int]BBox2_f64,
	art: [dynamic]Draw_Curve,
	fills: [dynamic][]Draw_Curve,
	engraved: []bool,
}

id_keep_fill :: proc(s: ^ID_Search,start: int) {
	if len(s.art)==start || s.art[start].layer!=.Engrave { return }
	// Keep this ring stable as more projected edges are appended.
	edges := make([]Draw_Curve,len(s.art)-start,context.temp_allocator)
	copy(edges,s.art[start:])
	append(&s.fills,edges)
}

id_index :: proc(s: ^ID_Search) {
	vs := s.vs
	a := context.temp_allocator
	s.sources = effect_sources(vs)
	s.index = make([dynamic]Draw_Extent,0,len(vs.items)+len(vs.curves),a)
	s.slots = make([]int,len(vs.items),a)
	s.engraved = make([]bool,len(vs.items),a)
	s.near = make([dynamic]int,a)
	s.reserved = make(map[int]BBox2_f64,a)
	s.art = make([dynamic]Draw_Curve,a)
	s.fills = make([dynamic][]Draw_Curve,a)
	for &it,i in vs.items {
		if it.kind != .Part && it.kind != .Label || it.missing { continue }
		if b,ok := flat_item_world_bbox_mm(vs,&it); ok { append(&s.index,Draw_Extent{box=b,slot=i}) }
		if it.kind == .Label { continue }
		pp := &vs.proj_pool
		if slot := proj_pool_slot(pp,it.proj_id); slot>=0 {
			for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
				if Proj_Layer(lp.layer)==.Engrave && lp.seg_count>0 { s.engraved[i] = true; break }
			}
		}
	}
	contour_table_sync(vs)
	for path in vs.contours.paths {
		start := len(s.art)
		for end in vs.contours.order[path.first:][:path.count] {
			e := &vs.curves[end/2]
			if e.group == 0 { append(&s.art,art_to_draw(vs,e)) }
		}
		if path.closed { id_keep_fill(s,start) }
	}
	for piece in path_project(vs,include_originals=false,clip_fills=true) {
		append(&s.art,piece.curve)
		if piece.target>=0 && piece.curve.layer==.Engrave { s.engraved[piece.target] = true }
	}
	for c,i in s.art { append(&s.index,Draw_Extent{box=draw_bounds(c),slot=len(vs.items)+i}) }
	for edges,i in s.fills {
		b,init := draw_bounds(edges[0]),true
		for c in edges[1:] {
			cb := draw_bounds(c)
			bbox2_expand_point(&b,cb.min,&init)
			bbox2_expand_point(&b,cb.max,&init)
		}
		append(&s.index,Draw_Extent{box=b,slot= -1-i})
	}
	if len(s.index)>0 {
		draw_extent_order(s.index[:])
		draw_extent_build(s.index[:])
		for e,k in s.index { if e.slot>=0 && e.slot<len(vs.items) { s.slots[e.slot] = k } }
	}
}

// Rotate the part into the label frame. Checking both the material parity
// and all crossings also rejects a hole entirely enclosed by the text box.
id_part_hit :: proc(vs: ^Vector_Space_State,it: ^Flat_Item,p,h: Vec2_f64,angle: f64,inside: bool) -> bool {
	pos,rot := flat_item_world_pose(vs,it)
	half := flat_item_local_size_mm(vs,it)*0.5
	local := it^
	local.parent_id = FLAT_ITEM_NONE
	local.pos_mm = rotate_vec2_cw_deg(pos+half-p,-angle)-half
	local.rot_deg = rot-angle
	if part_contour_hit(vs,&local,{},true) != inside { return true }
	return part_contour_hit(vs,&local,{-h,h},false) || inside && part_contour_hit(vs,&local,{},true,point_layer=.Engrave)
}

id_rect :: proc(p,h: Vec2_f64,angle: f64) -> BBox2_f64 {
	u := rotate_vec2_cw_deg({1,0},angle)
	d := Vec2_f64{abs(u.x)*h.x+abs(u.y)*h.y,abs(u.y)*h.x+abs(u.x)*h.y}
	return {p-d,p+d}
}

id_fits :: proc(s: ^ID_Search,i: int,p,h: Vec2_f64,angle: f64,inside: bool) -> bool {
	vs := s.vs
	it := &vs.items[i]
	if k := vector_space_find_by_id(vs,it.host_sheet_id); k>=0 {
		ok,_ := sheet_contains_rect(vs,&vs.items[k],p,h,angle)
		if !ok { return false }
	}
	if id_part_hit(vs,it,p,h,angle,inside) { return false }
	b := id_rect(p,h,angle)
	clear(&s.near)
	draw_extent_query(s.index[:],b,&s.near)
	for k in s.near {
		if k == i { continue }
		if k < 0 {
			if path_inside(s.fills[-1-k],p) { return false }
		} else if k>=len(vs.items) {
			if draw_box_hit(s.art[k-len(vs.items)],b,true) { return false }
		} else {
			if r,ok := s.reserved[k]; ok && draw_overlaps(r,b) { return false }
			other := &vs.items[k]
			if other.kind==.Label || id_part_hit(vs,other,p,h,angle,false) { return false }
		}
	}
	return true
}

id_has_engraving :: proc(s: ^ID_Search,i: int) -> bool {
	if s.engraved[i] { return true }
	vs,it := s.vs,&s.vs.items[i]
	b := s.index[s.slots[i]].box
	clear(&s.near)
	draw_extent_query(s.index[:],b,&s.near)
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	for k in s.near {
		if k<0 {
			if path_inside(s.fills[-1-k],flat_item_world_center_mm(vs,it)) { return true }
			continue
		}
		if k<len(vs.items) { continue }
		c := s.art[k-len(vs.items)]
		if c.layer!=.Engrave { continue }
		if len(edges)==0 { draw_contours(vs,it,&edges,true) }
		ts := path_splits(c,edges[:])
		for j in 1..<len(ts) {
			p := draw_eval(c,(ts[j-1]+ts[j])*0.5)
			if part_contour_hit(vs,it,{p,p},true) { return true }
		}
	}
	return false
}

ID_Candidate :: struct {
	i: int,
	p: Vec2_f64,
	angle: f64,
	number: int,
}

id_tab :: proc(s: ^ID_Search,i: int,h: Vec2_f64,best: ^ID_Candidate) {
	vs,it := s.vs,&s.vs.items[i]
	pp := &vs.proj_pool
	source := s.sources[it.proj_id]
	slot := proj_pool_slot(pp,source!=0 ? source : it.proj_id)
	if slot<0 { return }
	pos,rot := flat_item_world_pose(vs,it)
	b := pp.bboxes[slot]
	pos += (flat_item_local_size_mm(vs,it)-(b.max-b.min))*0.5
	number := 0
	for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
		if !tab_outer(lp) { continue }
		segs := pp.segs[lp.seg_start:][:lp.seg_count]
		n := len(segs)
		for seg,j in segs {
			if seg.is_tab & 1 == 0 { continue }
			number += 1
			if number >= best.number { return }
			a := flat_map_point_sheet_mm(pos,rot,b,seg.p0)
			z := flat_map_point_sheet_mm(pos,rot,b,seg.p1)
			width := draw_len(z-a)
			if width<2*h.x { continue }
			left,right := (j+n-1)%n,(j+1)%n
			if segs[left].kind == u8(Proj_Seg_Kind.Arc) { left = (left+n-1)%n }
			if segs[right].kind == u8(Proj_Seg_Kind.Arc) { right = (right+1)%n }
			l := flat_map_point_sheet_mm(pos,rot,b,segs[left].p0)
			r := flat_map_point_sheet_mm(pos,rot,b,segs[right].p1)
			down := Vec2_f64{a.y-z.y,z.x-a.x}/width
			if draw_dot(down,a-l)<0 { down = -down }
			depth := min(draw_dot(down,a-l),draw_dot(down,z-r))
			if depth<2*h.y { continue }
			p := (a+z-down*depth)*0.5
			angle := math.atan2(-down.x,down.y)*180/math.PI
			if id_fits(s,i,p,h,angle,true) {
				best^ = {i,p,angle,number}
				return
			}
		}
	}
}

id_fallback :: proc(s: ^ID_Search,i: int,h: Vec2_f64,inside: bool) -> (ID_Candidate,bool) {
	vs,it := s.vs,&s.vs.items[i]
	if inside && id_has_engraving(s,i) { return {},false }
	angle := f64(0)
	if k := vector_space_find_by_id(vs,it.host_sheet_id); k>=0 { angle = vs.items[k].rot_deg }
	center := flat_item_world_center_mm(vs,it)
	part := it^
	_,world_angle := flat_item_world_pose(vs,it)
	part.parent_id,part.pos_mm,part.rot_deg = FLAT_ITEM_NONE,-flat_item_local_size_mm(vs,it)*0.5,world_angle-angle
	b,ok := flat_item_world_bbox_mm(vs,&part)
	if !ok { return {},false }
	if inside {
		// Expand from the center in sheet axes. Include the extremes of the
		// usable region to find narrow strips alongside a central cutout.
		span := (b.max-b.min)*0.5-h
		if span.x<0 || span.y<0 {
			// A narrow or diagonal strip can still fit its ID along the long axis.
			size := flat_item_local_size_mm(vs,it)
			turn := world_angle
			if size.y>size.x { turn += 90 }
			if id_fits(s,i,center,h,turn,true) { return {i,center,turn,0},true }
			return {},false
		}
		for ring in 0..=4 {
			for y in -ring..=ring { for x in -ring..=ring {
				if max(abs(x),abs(y))!=ring { continue }
				q := (b.max+b.min)*0.5+span*Vec2_f64{f64(x),f64(y)}*0.249
				p := center+rotate_vec2_cw_deg(q,angle)
				if id_fits(s,i,p,h,angle,true) { return {i,p,angle,0},true }
			} }
		}
	} else {
		for step in 0..<9 {
			d := f64(step)*max(h.y,1)
			for q in ([2]Vec2_f64{{b.min.x+h.x+d,b.max.y+h.y+0.3},{b.min.x-h.x-0.3,b.max.y-h.y-d}}) {
				p := center+rotate_vec2_cw_deg(q,angle)
				if id_fits(s,i,p,h,angle,false) { return {i,p,angle,0},true }
			}
		}
	}
	return {},false
}

// A live ID label on any linked copy covers the entire part group.
part_id_coverage :: proc(vs: ^Vector_Space_State) -> (covered: map[u32]bool,duplicates: int) {
	covered = make(map[u32]bool,context.temp_allocator)
	for &it in vs.items {
		if it.kind != .Label || it.name_str_id != 0 || it.ephemeral || it.missing { continue }
		k := vector_space_find_by_id(vs,it.parent_id)
		if k<0 || vs.items[k].kind != .Part || vs.items[k].missing { continue }
		key := component_key(&vs.items[k])
		if covered[key] { duplicates += 1 }
		covered[key] = true
	}
	return
}

place_part_ids :: proc(job: ^Export_Job) {
	vs,result := &job.vs,&job.placement
	a := context.temp_allocator
	Copy :: struct { group,rank,id: u32, i: int }
	copies := make([dynamic]Copy,a)
	covered,duplicates := part_id_coverage(vs)
	result.duplicates = duplicates
	for &it,i in vs.items {
		if it.kind != .Part || it.ephemeral || it.missing { continue }
		rank := max(u32)
		if k := vector_space_find_by_id(vs,it.host_sheet_id); k>=0 && !it.overhang_warn { rank = u32(vs.items[k].sheet_rank) }
		append(&copies,Copy{component_key(&it),rank,it.id,i})
	}
	slice.sort_by(copies[:],proc(a,b: Copy) -> bool {
		if a.group != b.group { return a.group < b.group }
		if a.rank != b.rank { return a.rank < b.rank }
		return a.id < b.id
	})
	search := ID_Search{vs=vs}
	result.labels = make([dynamic]Flat_Item,vs.allocator)
	for lo := 0; lo<len(copies); {
		if intrinsics.atomic_load(&result.cancel) { return }
		hi := lo+1
		for hi<len(copies) && copies[hi].group==copies[lo].group { hi += 1 }
		group := copies[lo:hi]
		lo = hi
		if covered[group[0].group] { result.existing += 1; continue }
		if search.slots == nil { id_index(&search) }
		if group[0].rank == max(u32) { result.unassigned += 1 }
		else { for len(group)>1 && group[len(group)-1].rank==max(u32) { group = group[:len(group)-1] } }
		text := vs.items[group[0].i].computed_id
		vs.label_count += 1
		glyph := vector_space_ensure_label_proj(vs,text,ID_HEIGHT)
		h := (glyph.bbox.max-glyph.bbox.min)*0.5+Vec2_f64{ID_CLEARANCE,ID_CLEARANCE}
		best := ID_Candidate{i= -1,number=max(int)}
		for x in group {
			id_tab(&search,x.i,h,&best)
			if best.number == 1 { break }
		}
		for inside in ([2]bool{true,false}) {
			if best.i>=0 { break }
			for x in group {
				if candidate,ok := id_fallback(&search,x.i,h,inside); ok { best = candidate; break }
			}
		}
		if best.i<0 {
			// A crowded sheet or a very small part still needs its ID.
			best.i = group[0].i
			part := &vs.items[best.i]
			best.p = flat_item_world_center_mm(vs,part)
			if k := vector_space_find_by_id(vs,part.host_sheet_id); k>=0 { best.angle = vs.items[k].rot_deg }
			result.centered += 1
		}
		parent := &vs.items[best.i]
		center := flat_item_world_center_mm(vs,parent)
		_,rot := flat_item_world_pose(vs,parent)
		append(&result.labels,Flat_Item{kind=.Label,parent_id=parent.id,pos_mm=rotate_vec2_cw_deg(best.p-center,-rot),
		       rot_deg=normalize_deg_180(best.angle-rot),label_operation=u8(Proj_Layer.Score)+1,
		       text_height_mm=ID_HEIGHT,geom_height_mm=ID_HEIGHT,host_sheet_id=FLAT_ITEM_NONE,arrival_t=1})
		box := id_rect(best.p,h,best.angle)
		search.reserved[best.i] = box
		slot := search.slots[best.i]
		e := &search.index[slot]
		init := true
		bbox2_expand_point(&e.box,box.min,&init)
		bbox2_expand_point(&e.box,box.max,&init)
		draw_extent_refit(search.index[:],slot)
	}
	job.ok = true
}

finish_part_ids :: proc(app: ^App_State) -> bool {
	job,vs := &app.export_job,&app.vector_space
	p := &job.placement
	defer delete(p.labels)
	if !job.ok || intrinsics.atomic_load(&p.cancel) || job.vs.revision != vs.revision {
		app_set_status(app,"Part ID placement canceled")
		return false
	}
	if len(p.labels)>0 {
		for &label in p.labels {
			vs.next_item_id += 1
			label.id = vs.next_item_id
			label.computed_id = vs.items[vector_space_find_by_id(vs,label.parent_id)].computed_id
		}
		append(&vs.items,..p.labels[:])
		// Labels do not change part numbering or geometry. Reuse the measured glyphs.
		vs.label_cache,job.vs.label_cache = job.vs.label_cache,vs.label_cache
		vs.label_heads,job.vs.label_heads = job.vs.label_heads,vs.label_heads
		vector_index_items(vs)
		vs.revision += 1
		app.selection.valid,app.renderer.vectors_valid,app.vector_cache.links_valid = false,false,false
		app.undo_synced = false
		app_push_undo_snapshot(app)
	}
	app_set_status(app,"Placed %d IDs · %d centered without clearance · %d existing · %d duplicates · %d unassigned",
	               len(p.labels),p.centered,p.existing,p.duplicates,p.unassigned)
	return true
}
