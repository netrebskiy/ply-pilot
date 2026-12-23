package main

import "core:math"

// Preserve view IDs used by the pose records. Paper and artwork have their own namespace.
instr_object_id :: proc(o: Instr_Object) -> u64 { return (1<<32) | u64(o.id) }

instr_marks :: proc(s: ^Instr_State) -> []int {
	out := make([dynamic]int,context.temp_allocator)
	for o,i in s.objects { if s.selected[instr_object_id(o)] { append(&out,i) } }
	return out[:]
}

// Canvas deselection does not disable editing in the active 3D viewport.
instr_target :: proc(s: ^Instr_State,i: int) -> bool {
	return i == s.active || s.selected[u64(s.views[i].id)]
}

instr_box_hit :: proc(area,r: Rect) -> bool {
	return r.x1 > area.x0 && r.x0 < area.x1 && r.y1 > area.y0 && r.y0 < area.y1
}

// Old files used the step field both for numbering and for construction history.
// Resolve that history once at load. Only retain captions for manuals with suffixes.
instr_import_labels :: proc(s: ^Instr_State) -> map[u32]int {
	order := make(map[u32]int,context.temp_allocator)
	count := make(map[u32]int,context.temp_allocator)
	for v in s.views {
		if !(v.step in order) { order[v.step] = len(order)+1 }
		count[v.step] += 1
	}
	if len(order) != len(s.views) {
		start := 0
		for v,i in s.views {
			if i == 0 || v.step != s.views[i-1].step { start = i }
			s.labels[v.id] = {order[v.step],count[v.step] > 1 ? i-start+1 : 0}
		}
	}
	return order
}

instr_renumber :: proc(s: ^Instr_State) {
	if len(s.labels) == 0 { return }
	for &v in s.views { v.step = v.id }
	clear(&s.labels)
	s.changed = true
}

// Visit each occupied page once in reading order. Only occupied numbers
// participate, so a cover or a diagram keeps its slot. Zero stays loose.
instr_number_pages :: proc(s: ^Instr_State) -> int {
	if s.pages < 2 || len(s.views) < 2 { return 0 }
	n := int(s.pages)+1
	number := make([]u32,n,context.temp_allocator)
	order := make([dynamic]u32,0,min(len(s.views),n),context.temp_allocator)
	for v in s.views {
		if v.page == 0 || number[v.page] != 0 { continue }
		number[v.page] = v.page
		append(&order,v.page)
	}
	next,changed := 0,0
	for slot in 1 ..= s.pages {
		if number[slot] == 0 { number[slot] = slot; continue }
		old := order[next]
		next += 1
		number[old] = slot
		if old != slot { changed += 1 }
	}
	if changed == 0 { return 0 }

	// The file and print snapshot store page records in number order. Swap
	// only those records, preserving artwork indices, stable IDs and poses.
	slots := make([]int,n,context.temp_allocator)
	for &o,i in s.objects {
		if o.kind == .Page { slots[o.page] = i }
		o.page = number[o.page]
	}
	for &v in s.views { v.page = number[v.page] }
	for slot in 1 ..= s.pages {
		i := slots[slot]
		for s.objects[i].page != slot {
			dest := s.objects[i].page
			j := slots[dest]
			s.objects[i],s.objects[j] = s.objects[j],s.objects[i]
			if s.usage.mapped {
				p := s.usage.pages[:]
				p[slot],p[dest] = p[dest],p[slot]
			}
		}
	}
	return changed
}

instr_place_new :: proc(s: ^Instr_State,v: ^Instr_View) {
	host := v.page
	for o in s.objects {
		if o.kind == .Page && s.selected[instr_object_id(o)] { host = o.page; break }
	}
	if host == 0 { host = s.pages }
	page := instr_page(s,host)
	format,grid := Instr_Format.Booklet,Instr_Grid.Four
	if page != nil {
		format,grid = page.format,page.grid
		if !page.layout_locked {
			cols,rows := instr_grid(grid,instr_paper(format))
			for slot in 0 ..< cols*rows {
				instr_cell(s,page^,grid,slot,v)
				h := instr_half(v^)
				center := v.pos+h
				busy := false
				for other in s.views {
					if other.page != host { continue }
					k := instr_half(other)
					d := other.pos+k-center
					if math.abs(d.x) < h.x+k.x && math.abs(d.y) < h.y+k.y { busy = true; break }
				}
				if busy { continue }
				for o in s.objects {
					if o.page != host || o.kind == .Page { continue }
					k := instr_object_half(o)
					d := o.pos+k-center
					cs,sn := math.abs(math.cos(o.angle)),math.abs(math.sin(o.angle))
					if math.abs(d.x) < h.x+k.x*cs+k.y*sn && math.abs(d.y) < h.y+k.y*cs+k.x*sn { busy = true; break }
				}
				if !busy { return }
			}
		}
	}
	instr_insert_page(s,host+1,format,grid,false,v)
}

instr_insert_page :: proc(s: ^Instr_State,number: u32,format: Instr_Format,grid: Instr_Grid,front: bool,v: ^Instr_View) {
	at := len(s.objects)
	pos := Vec2_f64{}
	for &o,i in s.objects {
		if o.kind == .Page {
			if front { pos.x = min(pos.x,o.pos.x-instr_paper(format).x-52) }
			else { pos.x = max(pos.x,o.pos.x+instr_paper(o.format).x+52) }
			if o.page == number { at = i }
		}
		if o.page >= number { o.page += 1 }
	}
	for &other in s.views { if other.page >= number { other.page += 1 } }
	instr_add_page(s,pos)
	last := len(s.objects)-1
	p := s.objects[last]
	p.page,p.format,p.grid = number,format,grid
	copy(s.objects[at+1:],s.objects[at:last])
	s.objects[at] = p
	instr_cell(s,p,grid,front && grid == .Six ? 5 : 0,v)
}

// Only compact an untouched prefix grid. A custom layout may accept an empty
// leading cell, but its existing frames and artwork must stay where they are.
instr_prepend_page :: proc(app: ^App_State,v: ^Instr_View,source: u32) {
	s := &app.instr
	first := u32(1)
	for other in s.views { if other.page != 0 { first = other.page; break } }
	page := instr_page(s,first)
	if page == nil { instr_insert_page(s,1,.Booklet,.Six,true,v); return }
	format,grid := page.format,page.grid
	size := instr_paper(format)
	cols,rows := instr_grid(grid,size)
	frames: [6]^Instr_View
	count := 0
	for &other in s.views {
		if other.page != first { continue }
		frames[count] = &other
		count += 1
		if count == cols*rows { break }
	}
	if page.layout_locked || count >= cols*rows {
		instr_insert_page(s,first,format,grid,true,v)
		return
	}
	// Reverse capture fills the six-cell page from the end, leaving saved frames fixed.
	auto,free := grid != .Six,true
	instr_cell(s,page^,grid,grid == .Six ? cols*rows-1-count : 0,v)
	h := instr_half(v^)
	end := v.pos+2*h
	for other,index in frames[:count] {
		if auto {
			test := other^
			instr_cell(s,page^,grid,index,&test)
			if test.pos != other.pos || test.scale != other.scale { auto = false }
		}
		far := other.pos+2*instr_half(other^)
		if other.pos.y < end.y && other.pos.x < end.x && far.x > v.pos.x && far.y > v.pos.y { free = false }
	}
	for o in s.objects {
		if o.kind == .Page || o.page != first { continue }
		auto = false
		b := instr_object_bounds(o)
		if b.min.x < end.x && b.min.y < end.y && b.max.x > v.pos.x && b.max.y > v.pos.y { free = false }
	}
	if auto || free {
		fits := true
		if !s.manual_maps && !s.maps_disabled && count > 0 && f64(len(app.vector_space.sheet_slots))*26 > size.y-12 {
			instr_resolve_maps(app)
			sheets := make(map[u32]bool,context.temp_allocator)
			for sh in s.usage.pages[first].sheets { sheets[sh.id] = true }
			for key,i in s.usage.placement {
				if i >= 0 && instr_shown(s,source,key) { sheets[app.vector_space.items[i].host_sheet_id] = true }
			}
			fits = f64(len(sheets))*26 <= size.y-12 || count == 0
		}
		if fits {
			if auto {
				for other,i in frames[:count] { instr_cell(s,page^,grid,i+1,other) }
			}
			return
		}
	}
	instr_insert_page(s,first,format,grid,true,v)
}

instr_delete_selection :: proc(s: ^Instr_State) -> bool {
	if len(s.selected) == 0 { return false }
	active: u32
	if len(s.views) != 0 { active = s.views[s.active].id }
	pages := make([]u32,int(s.pages)+1,context.temp_allocator)
	s.pages = 0
	for o in s.objects {
		if o.kind == .Page && !s.selected[instr_object_id(o)] {
			s.pages += 1
			pages[o.page] = s.pages
		}
	}
	n := 0
	for o in s.objects {
		if s.selected[instr_object_id(o)] || o.kind == .Inset && s.selected[u64(instr_inset(o).parent)] ||
		   o.kind == .Callout && s.selected[u64(instr_callout(o).parent)] { continue }
		s.objects[n] = o
		s.objects[n].page = pages[o.page]
		n += 1
	}
	resize(&s.objects,n)
	if s.selected[u64(active)] || s.active_inset != 0 && instr_selected_detail(s) == nil {
		s.active_inset,s.preview_view = 0,0
		rope_clear_selection(s)
	}
	for i := len(s.details)-1; i >= 0; i -= 1 {
		if s.selected[u64(s.details[i].view)] {
			if s.details[i].kind == .Rope { rope_store(s,i,nil) }
			ordered_remove(&s.details,i)
		}
	}
	for v in s.views {
		if s.selected[u64(v.id)] { instr_unshare(s,v.id) }
	}
	for i := len(s.overrides)-1; i >= 0; i -= 1 {
		if s.selected[u64(s.overrides[i].view)] { instr_drop_override(s,i) }
	}
	n = 0
	for v in s.views {
		if s.selected[u64(v.id)] { continue }
		s.views[n] = v
		s.views[n].page = pages[v.page]
		if v.id == active { s.active = n }
		n += 1
	}
	if n != len(s.views) { instr_renumber(s) }
	resize(&s.views,n)
	clear(&s.selected)
	s.active = clamp(s.active,0,max(n-1,0))
	s.anchor = s.active
	if n == 0 { s.assembly = true }
	else if !s.assembly && s.views[s.active].id != active { instr_select(s,s.active,false,false) }
	s.changed = true
	return true
}

instr_selected_pages :: proc(s: ^Instr_State) -> []bool {
	if len(s.selected) == 0 { return nil }
	mask: []bool
	for o in s.objects {
		if o.kind == .Page && s.selected[instr_object_id(o)] {
			if mask == nil { mask = make([]bool,int(s.pages)+1,context.temp_allocator) }
			mask[o.page] = true
		}
	}
	return mask
}

instr_carried :: proc(mask: []bool,page: u32) -> bool { return int(page) < len(mask) && mask[page] }

instr_move_selection :: proc(s: ^Instr_State,d: Vec2_f64,insert: bool,before: u32) -> bool {
	if len(s.selected) == 0 || !(math.abs(d.x) <= 1e7 && math.abs(d.y) <= 1e7) { return false }
	if insert {
		at,n := -1,0
		for v in s.views {
			if s.selected[u64(v.id)] { continue }
			if v.id == before { at = n }
			n += 1
		}
		if before == 0 { at = n }
		if at < 0 || n == len(s.views) { return false }
		active := s.views[s.active].id
		anchor := s.views[s.anchor].id
		out := make([]Instr_View,len(s.views),context.temp_allocator)
		left,mid,right := 0,at,at+len(out)-n
		for v in s.views {
			if s.selected[u64(v.id)] { out[mid] = v; mid += 1 }
			else if left < at { out[left] = v; left += 1 }
			else { out[right] = v; right += 1 }
		}
		for v,i in out {
			if s.views[i].id != v.id { s.changed = true }
			if v.id == active { s.active = i }
			if v.id == anchor { s.anchor = i }
		}
		if s.changed { copy(s.views[:],out); instr_renumber(s) }
	}
	if d == {} { return true }
	mask := instr_selected_pages(s)
	for key in s.selected {
		if !instr_is_map(key) || s.selected[instr_map_parent(key)] { continue }
		x := instr_map_style(s,key)
		x.offset += d
		instr_set_map(s,x)
	}
	for &o in s.objects { if o.kind == .Page && instr_carried(mask,o.page) { o.pos += d } }
	for &o in s.objects {
		if o.kind == .Page { continue }
		if instr_carried(mask,o.page) { if o.kind != .Callout || s.selected[instr_object_id(o)] { o.pos += d } }
		else if s.selected[instr_object_id(o)] { o.pos += d; o.page = instr_host(s,instr_object_center(o)) }
	}
	for &v in s.views {
		if instr_carried(mask,v.page) { v.pos += d }
		else if s.selected[u64(v.id)] {
			v.pos += d
			old := v.page
			v.page = instr_host(s,v.pos+instr_half(v))
			if old != v.page { s.usage.mapped = false }
		}
	}
	s.changed = true
	return true
}

// The target is always a surviving ID. Zero denotes the end of the sequence.
instr_gap :: proc(s: ^Instr_State,p: Vec2) -> (bool,u32) {
	has_step := false
	at := -1
	best := f32(25)
	for i in instr_candidates(s,{p.x-26,p.y-13,p.x+26,p.y+13}) {
		v := s.views[i]
		if s.selected[u64(v.id)] { has_step = true; continue }
		r := instr_position(&s.board,v.pos,instr_size(v))
		if p.y < r.y0-12 || p.y > r.y1+12 { continue }
		d := min(math.abs(p.x-r.x0),math.abs(p.x-r.x1))
		if d < best || rect_contains(r,p) && at < 0 {
			best,at = d,i
			if p.x > rect_center(r).x { at += 1 }
		}
	}
	if at < 0 || !has_step { return false,0 }
	for v in s.views[at:] { if !s.selected[u64(v.id)] { return true,v.id } }
	return true,0
}

// Submit the same guide vertices as Arrange, including the original dash phase.
instr_edit_guides :: proc(app: ^App_State,area: Rect,projection: ^Vector_Space_State = nil) {
	if projection == nil {
		draw_canvas_markers(app,area)
		e := &app.instr.edit
		if !e.canvas && !app.vec_transform_active && !app.vec_align.active { return }
		if e.canvas && e.mode == .Move && !e.turning && app.vec_snap.stage == .Off { return }
	} else if app.instr.edit.mode == .Move && app.vec_snap.stage == .Off {
		if app.ui.input.shift && app.instr.edit.axis == 0 {
			draw_direction_guides(app,area,app.vec_transform_start_mm,projection)
		}
		return
	}
	storage := make([dynamic]Vector_2D_Vertex,48,context.temp_allocator)
	dl := Vector_2D_Draw_List{storage=&storage,verts=storage[:]}
	canvas_guides(app,area,&dl,projection)
	vector_overlay(app,area).guides = dl.verts[:dl.count]
}

instr_link :: proc(app: ^App_State,strips: []Rect,i,j: int,highlight: bool) {
	s,ui := &app.instr,&app.ui
	if i < 0 || j < 0 { return }
	c := &s.board
	if c.wrapped && s.views[i].page != s.views[j].page { return }
	a,b := c.bounds[i],c.bounds[j]
	// Always connect the same two frame edges, even when both are offscreen.
	if max(a.x1,b.x1) < c.rect.x0 || min(a.x0,b.x0) > c.rect.x1 ||
	   max(a.y1,b.y1) < c.rect.y0 || min(a.y0,b.y0) > c.rect.y1 { return }
	p,q := rect_center(a),rect_center(b)
	d := q-p
	len_px := math.sqrt(d.x*d.x+d.y*d.y)
	if len_px < 1 { return }
	d /= len_px
	edge :: proc(r: Rect,d: Vec2) -> f32 {
		return 0.5*min(rect_width(r)/max(math.abs(d.x),0.0001),rect_height(r)/max(math.abs(d.y),0.0001))
	}
	x,y := edge(a,d),edge(b,d)
	unit := c.zoom
	if len_px-x-y <= 2*unit { return }
	p += d*(x+unit)
	q -= d*(y+unit)
	color := highlight ? ui_theme_color(ui,.Selection_Outline) : pack_rgba8(73,139,168,170)
	if 4*unit < 1 { instr_guide(app,c.rect,p,q,unit,color,strips); return }
	h := Vec2{-d.y,d.x}*(2.5*unit)
	for segment in ([][2]Vec2{{p,q},{q-d*(4*unit)+h,q},{q-d*(4*unit)-h,q}}) {
		instr_guide(app,c.rect,segment[0],segment[1],unit,color,strips)
	}
}

// Remove only the intervals occupied by sheet strips. Work in frame coordinates
// so panning cannot move the anchors or change the arrowhead.
instr_guide :: proc(app: ^App_State,area: Rect,p,q: Vec2,w: f32,color: u32,strips: []Rect) {
	d := q-p
	for r,i in strips {
		lo,hi := f32(0),f32(1)
		for k in 0 ..< 2 {
			a,b := (k == 0 ? r.x0 : r.y0)-w,(k == 0 ? r.x1 : r.y1)+w
			if d[k] == 0 {
				if p[k] < a || p[k] > b { hi = -1 }
				continue
			}
			x,y := (a-p[k])/d[k],(b-p[k])/d[k]
			lo,hi = max(lo,min(x,y)),min(hi,max(x,y))
		}
		if lo >= hi { continue }
		if lo > 0 { instr_guide(app,area,p,p+d*lo,w,color,strips[i+1:]) }
		if hi < 1 { instr_guide(app,area,p+d*hi,q,w,color,strips[i+1:]) }
		return
	}
	overlay_line(app,area,p,q,color,w)
}

instr_links :: proc(app: ^App_State,strips: []Rect) {
	s,ui := &app.instr,&app.ui
	e := &s.edit
	prev,first,last,left,right := -1,-1,-1,-1,-1
	visited := -1
	for i in s.board.visible {
		v := s.views[i]
		if i != visited+1 { prev = -1 }
		visited = i
		if e.pop && s.selected[u64(v.id)] {
			if first < 0 { first = i }
			instr_link(app,strips,last,i,true)
			last = i
			continue
		}
		if e.insert && v.id == e.before { left,right = prev,i }
		else { instr_link(app,strips,prev,i,false) }
		prev = i
	}
	if !e.insert { return }
	if right < 0 { left = prev }
	instr_link(app,strips,left,first,true)
	instr_link(app,strips,last,right,true)
	if right < 0 && left < 0 { return }
	r := s.board.bounds[right >= 0 ? right : left]
	x := right >= 0 ? r.x0-3 : r.x1+3
	overlay_line(app,s.board.rect,{x,r.y0},{x,r.y1},ui_theme_color(ui,.Selection_Outline),3)
}

// A preview is a transform and one reference box. No view, page or assembly
// records are copied by a canvas gesture.
Instr_Placement :: struct {
	ref: BBox2_f64,
	delta: Preview_Delta,
	align: Align_Mode,
	resize: bool,
}

instr_preview_placement :: proc(e: ^Instr_Edit) -> bool {
	return e.canvas && e.valid && e.modified && (e.mode != .Move || e.placement.delta.angle_deg != 0)
}

instr_object_bounds :: proc(o: Instr_Object) -> BBox2_f64 {
	if o.kind == .Arrow {
		a := instr_arrow(o)
		for &p in a.points { p = instr_arrow_world(o,p) }
		b := draw_bounds(instr_arrow_curve(a))
		// Include the widest part of the head without tessellating every arrow.
		pad := a.width*1.5*(o.scale == 0 ? 1 : o.scale)
		b.min -= Vec2_f64{pad,pad}
		b.max += Vec2_f64{pad,pad}
		return b
	}
	h := instr_object_half(o)
	// Rotation rolls the camera inside a stationary frame.
	if o.kind == .Inset { return {o.pos,o.pos+2*h} }
	c := o.pos+h
	cs,sn := math.abs(math.cos(o.angle)),math.abs(math.sin(o.angle))
	r := Vec2_f64{h.x*cs+h.y*sn,h.x*sn+h.y*cs}
	return {c-r,c+r}
}

instr_canvas_pose :: proc(c: ^Instr_Canvas,pos: Vec2_f64,angle,scale: f64) -> K3_Placement {
	k := scale == 0 ? f64(1) : scale
	return {canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,pos),{f32(k*math.cos(angle)),f32(k*math.sin(angle))}}
}

instr_object_visible :: proc(c: ^Instr_Canvas,o: Instr_Object,pad: f32 = 4) -> bool {
	b := instr_object_bounds(o)
	r := instr_position(c,b.min,Vec2(b.max-b.min))
	return instr_box_hit(c.rect,{r.x0-pad,r.y0-pad,r.x1+pad,r.y1+pad})
}

instr_object_center :: proc(o: Instr_Object) -> Vec2_f64 {
	if o.kind != .Arrow { return o.pos+instr_object_half(o) }
	b := instr_object_bounds(o)
	return (b.min+b.max)*0.5
}

instr_reference :: proc(s: ^Instr_State) -> (b: BBox2_f64) {
	init := false
	for v in s.views {
		if !s.selected[u64(v.id)] { continue }
		bbox2_expand_point(&b,v.pos,&init)
		bbox2_expand_point(&b,v.pos+2*instr_half(v),&init)
	}
	for o in s.objects {
		if o.kind == .Page && s.usage.mapped {
			for sh in s.usage.pages[o.page].sheets {
				if !s.selected[sh.key] { continue }
				f := instr_map_frame(s,sh)
				bbox2_expand_point(&b,o.pos+f.pos,&init)
				bbox2_expand_point(&b,o.pos+f.pos+f.size,&init)
			}
		}
		if !s.selected[instr_object_id(o)] { continue }
		box := instr_object_bounds(o)
		bbox2_expand_point(&b,box.min,&init)
		bbox2_expand_point(&b,box.max,&init)
	}
	return
}

instr_place :: proc(p: Instr_Placement,box: BBox2_f64,angle,scale: ^f64) -> Vec2_f64 {
	d := p.delta
	c := (box.min+box.max)*0.5
	if d.kind == .Rotate {
		angle^ += d.angle_deg*math.PI/180
		return canvas_rotate(c,d.pivot_mm,d.angle_deg)
	}
	if d.kind == .Spacing {
		if p.resize { scale^ = clamp((scale^ == 0 ? 1 : scale^)*d.scale,0.05,10) }
		return c+spacing_delta(d,c)
	}
	return c+align_delta(p.align,p.ref,box)
}

instr_place_view :: proc(p: Instr_Placement,v: ^Instr_View) {
	c := instr_place(p,{v.pos,v.pos+2*instr_half(v^)},&v.roll,&v.scale)
	v.pos = c-instr_half(v^)
}

instr_place_object :: proc(p: Instr_Placement,o: ^Instr_Object) {
	box := instr_object_bounds(o^)
	// An edited arrow can lie anywhere in its original local frame. Carry
	// the frame with the curve so every control gets the same rigid motion.
	offset := Vec2_f64{}
	if o.kind == .Arrow { offset = o.pos+instr_object_half(o^)-(box.min+box.max)*0.5 }
	old_scale := o.scale == 0 ? 1 : o.scale
	c := instr_place(p,box,&o.angle,&o.scale)
	if o.kind == .Arrow {
		if p.delta.kind == .Rotate { offset = rotate_vec2_cw_deg(offset,p.delta.angle_deg) }
		if p.resize { offset *= o.scale/old_scale }
	}
	o.pos = c+offset-instr_object_half(o^)
}

instr_place_commit :: proc(s: ^Instr_State,p: Instr_Placement) {
	for &v in s.views {
		if !s.selected[u64(v.id)] { continue }
		old := v
		instr_place_view(p,&v)
		if v != old {
			v.page = instr_host(s,v.pos+instr_half(v))
			if old.page != v.page { s.usage.mapped = false }
			s.changed = true
		}
	}
	for &o in s.objects {
		if o.kind == .Page || !s.selected[instr_object_id(o)] { continue }
		old := o
		instr_place_object(p,&o)
		if o != old { o.page = instr_host(s,instr_object_center(o)); s.changed = true }
	}
}

instr_canvas_transform :: proc(s: ^Instr_State,c: Cmd_Instr,snap: Vector_Snap) -> bool {
	e := &s.edit
	d := f64(c.delta.x)
	axis := Vec_Axis_Lock(c.axis)
	if c.mode == .Move {
		delta := canvas_move({d,axis == .Y ? d : f64(c.delta.y)},axis,false)
		if e.mode == .None { return instr_move_selection(s,delta,false,0) }
		e.offset,s.changed = delta,delta != {}
		return true
	}
	for key in s.selected { if instr_is_map(key) { return false } }
	p: Instr_Placement
	p.ref = e.canvas ? e.placement.ref : instr_reference(s)
	p.delta.pivot_mm = e.canvas && snap.stage == .Pivot ? snap.origin : (p.ref.min+p.ref.max)*0.5
	#partial switch c.mode {
	case .Rotate: p.delta.kind,p.delta.angle_deg = .Rotate,d
	case .Scale,.Spacing:
		p.resize = c.mode == .Scale || len(s.selected) == 1
		p.delta.kind,p.delta.axis,p.delta.scale = .Spacing,axis,d
	case .Align:
		if axis == .Y { p.align = d < 0 ? .Top : d > 0 ? .Bottom : .Center_H }
		else { p.align = d < 0 ? .Left : d > 0 ? .Right : .Center_V }
	case: return false
	}
	if !e.canvas { instr_place_commit(s,p); return true }
	e.placement = p
	s.changed = p.align != .None || p.delta.angle_deg != 0 || p.delta.kind == .Spacing && d != 1
	return true
}

// Picking is document-specific. Capture, navigation and box selection are
// owned by app_canvas_pointer for both studios.
instr_pick_canvas :: proc(app: ^App_State,inp: UI_Input) -> bool {
	s,m := &app.instr,inp.mouse_pos
	c := &s.board
	proj := instr_projection(s)
	if !c.wrapped && instr_pick_leader(app,inp) { return true }
	for layer in 0 ..< 3 {
		if layer == 1 {
			for i := len(s.views)-1; i >= 0; i -= 1 {
				v := s.views[i]
				if !rect_contains(instr_position(c,v.pos+instr_shift(proj.views,i),instr_size(v)),m) { continue }
				app_push_command(app,Cmd_Instr{action=inp.mouse_left_dbl ? .Activate_Step : .Select,id=v.id,add=inp.ctrl,span=inp.shift,keep=true})
				return true
			}
		} else {
			for i := len(s.objects)-1; i >= 0; i -= 1 {
				o := s.objects[i]
				o.pos += instr_shift(proj.objects,i)
				if (o.kind == .Page) != (layer == 2) || app.draw.parts_only && instr_annotation(o.kind) { continue }
				if o.kind == .Arrow {
					world := canvas_world({c.rect.x0,c.rect.y0},c.pan,c.zoom,m)
					mouse := instr_arrow_local(o,world)
					a := instr_arrow(o)
					units := f64(c.zoom)*(o.scale == 0 ? 1 : o.scale)
					curve := instr_arrow_curve(a)
					dist := draw_len(draw_eval(curve,draw_near(curve,mouse))-mouse)*units
					if dist > 6+a.width*units*0.5 {
						if dist > 6+a.width*units*1.5 { continue }
						sections := instr_arrow_sections(o,a)
						if len(sections) < 3 { continue }
						base,tip := sections[len(sections)-2],sections[len(sections)-1].a
						x := draw_cross(base.b-base.a,world-base.a)
						y := draw_cross(tip-base.b,world-base.b)
						z := draw_cross(base.a-tip,world-tip)
						if min(x,y,z) < 0 && max(x,y,z) > 0 { continue }
					}
					app_push_command(app,Cmd_Instr{action=.Select_Object,id=u32(i),add=inp.ctrl,keep=true})
					return true
				}
				h := instr_object_half(o)
				r := instr_position(c,o.pos,{2*f32(h.x),2*f32(h.y)})
				center := rect_center(r)
				d := m-center
				cs,sn := f32(math.cos(o.angle)),f32(math.sin(o.angle))
				if o.kind == .Page {
					if !s.maps_disabled && !app.draw.parts_only && app_get_snapshot(app) != nil {
						instr_resolve_maps(app)
						stack := instr_map_stack(s,&s.usage.pages[o.page],zoom=c.zoom)
						for j := len(stack)-1; j >= 0; j -= 1 {
							l := stack[j]
							if !rect_contains(instr_map_box(c,l.face,o.pos),m) &&
							   (l.frame.no_tab || !rect_contains(instr_map_box(c,l.tab,o.pos),m)) { continue }
							app_push_command(app,Cmd_Instr{action=.Select_Map,id=o.page,axis=u32(l.index+1),add=inp.ctrl,keep=true})
							return true
						}
					}
					if rect_contains({r.x0+4,r.y0+4,r.x1-4,r.y1-4},m) { continue }
					r.y0 -= 21
				}
				if o.kind == .Inset {
					radius := instr_detail_frame(o).radius*c.zoom
					dx := max(0,abs(d.x)-rect_width(r)*0.5+radius)
					dy := max(0,abs(d.y)-rect_height(r)*0.5+radius)
					if dx*dx+dy*dy > radius*radius { continue }
					app_push_command(app,Cmd_Instr{action=inp.mouse_left_dbl ? .Activate_Inset : .Select_Object,id=u32(i),add=inp.ctrl,keep=true})
					return true
				}
				if rect_contains(r,center+Vec2{cs*d.x+sn*d.y,cs*d.y-sn*d.x}) {
					app_push_command(app,Cmd_Instr{action=.Select_Object,id=u32(i),add=inp.ctrl,keep=true})
					return true
				}
			}
		}
	}
	if !inp.ctrl && !inp.shift { app_push_command(app,Cmd_Instr{action=.Clear_Selection}) }
	return false
}

instr_snap :: proc(s: ^Instr_State,mouse: Vec2_f64,snap: ^Vector_Snap) {
	snap.found = false
	best := 12.0/f64(max(s.board.zoom,1e-12))
	instr_snap_layout(s,mouse,snap,&best,false)
}

instr_snap_layout :: proc(s: ^Instr_State,mouse: Vec2_f64,snap: ^Vector_Snap,best: ^f64,editing: bool) {
	rect :: proc(snap: ^Vector_Snap,mouse,a,b: Vec2_f64,best: ^f64) {
		if snap_line_outside(mouse,a,b,best^) { return }
		snap_candidate(snap,mouse,(a+b)*0.5,best)
		c,d := Vec2_f64{a.x,b.y},Vec2_f64{b.x,a.y}
		snap_line(snap,mouse,a,c,best,true)
		snap_line(snap,mouse,c,b,best,true)
		snap_line(snap,mouse,b,d,best,true)
		snap_line(snap,mouse,d,a,best,true)
	}
	from := snap.stage == .Origin
	board := &s.board
	p := canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,mouse)
	r := f32(best^)*board.zoom
	for i in instr_candidates(s,{p.x-r,p.y-r,p.x+r,p.y+r}) {
		v := s.views[i]
		if s.selected[u64(v.id)] == from { rect(snap,mouse,v.pos,v.pos+2*instr_half(v),best) }
	}
	for o in s.objects {
		if editing && o.kind == .Arrow { continue } // Already tested by the curve editor.
		if s.selected[instr_object_id(o)] != from { continue }
		if o.kind == .Arrow {
			c := instr_arrow_curve(instr_arrow(o))
			for t in ([]f64{0,0.5,1}) { snap_candidate(snap,mouse,instr_arrow_world(o,draw_eval(c,t)),best) }
		} else {
			b := instr_object_bounds(o)
			rect(snap,mouse,b.min,b.max,best)
		}
	}
}

// During G, rotate the original selection about its own center, then apply
// the live translation. Both operations stay in the same undo transaction.
instr_move_pivot :: proc(s: ^Instr_State) {
	p := &s.edit.placement
	if p.delta.kind == .Rotate { return }
	p.ref = instr_reference(s)
	p.delta.kind,p.delta.pivot_mm = .Rotate,(p.ref.min+p.ref.max)*0.5
}

instr_rotation_edge :: proc(app: ^App_State,mouse: Vec2_f64,base: f64) {
	s := &app.instr
	best := 14/f64(max(s.board.zoom,1e-12))
	a,b: Vec2_f64
	for o in s.objects {
		if !s.selected[instr_object_id(o)] || o.kind == .Page || o.kind == .Inset { continue }
		h := instr_object_half(o)
		points := [4]Vec2_f64{-h,{h.x,-h.y},h,{-h.x,h.y}}
		count := 4
		if o.kind == .Arrow {
			// The tail-to-tip direction remains well-defined for a bent arrow.
			shape := instr_arrow(o)
			points[0],points[1] = instr_arrow_world(o,shape.points[0]),instr_arrow_world(o,shape.points[3])
			count = 1
		} else {
			for &p in points { p = o.pos+h+rotate_vec2_cw_deg(p,o.angle*180/math.PI) }
		}
		for &p in points { p = canvas_rotate(p+s.edit.offset,app.vec_rot_pivot_mm,base) }
		for j in 0 ..< count {
			p,q := points[j],points[(j+1)%4]
			if draw_len(p-q) < 1e-3 { continue }
			if d := point_to_segment_dist2d(mouse,p,q); d < best { a,b,best = p,q,d }
		}
	}
	canvas_align_edge(app,a,b,a != b)
}

instr_rotation_angle :: proc(app: ^App_State,mouse: Vec2_f64,input: UI_Input,edge: bool) -> f64 {
	g,r,e := &app.gesture,&app.vec_rot_align,&app.instr.edit
	if edge {
		if !r.active {
			r.active = true
			e.turn_base = e.placement.delta.angle_deg
		}
		instr_rotation_edge(app,mouse,e.turn_base)
		return e.turn_base+r.delta_deg
	}
	if r.active {
		// Keep the exact aligned angle. Subsequent 15 degree ticks are relative to it.
		e.turn_base += r.delta_deg
		r^ = {}
		g.vec_rot_angle_init,g.vec_rot_accum_rad = false,0
	}
	navigating := app.vec_panning || input.mouse_wheel != 0 || input.touch_pan != {}
	return canvas_value(g,e.turn_base+canvas_angle(g,mouse,navigating,g.vec_snap.stage != .Pivot && !input.shift))
}

instr_canvas_preview :: proc(app: ^App_State,input: UI_Input) {
	s,g := &app.instr,&app.gesture
	e := &s.edit
	mouse := canvas_world({s.board.rect.x0,s.board.rect.y0},s.board.pan,s.board.zoom,input.mouse_pos)
	if g.vec_snap.stage == .Target { mouse = g.vec_snap.hit }
	cmd := Cmd_Instr{action=.Transform,canvas=true,mode=e.mode,axis=u32(g.vec_axis_lock)}
	edge := input.a_held && !input.ctrl && !input.alt && g.vec_snap.stage == .Off && g.entry.len == 0
	if e.mode == .Move && !e.page_selected {
		turn := (input.r_held || edge) && g.vec_snap.stage == .Off && g.entry.len == 0
		if turn != e.turning {
			e.turning = turn
			g.vec_axis_lock,cmd.axis = .None,0
			if turn {
				instr_move_pivot(s)
				g.vec_rot_pivot_mm = e.placement.delta.pivot_mm+e.offset
				g.vec_rot_accum_rad,e.turn_base = 0,e.placement.delta.angle_deg
				g.vec_rot_angle_init = false
				e.pop,e.insert = false,false
			} else {
				app.vec_rot_align = {}
				g.vec_transform_start_mm = mouse-e.offset
			}
		}
		if turn {
			e.placement.delta.angle_deg = instr_rotation_angle(app,mouse,input,edge)
			e.modified = e.offset != {} || e.placement.delta.angle_deg != 0
			return
		}
	}
	e.valid,e.modified = true,false
	if e.mode != .Move && e.mode != .Rotate { instr_edit_restore(s) }
	#partial switch e.mode {
	case .Rotate:
		cmd.delta.x = f32(instr_rotation_angle(app,mouse,input,edge))
	case .Spacing,.Scale:
		cmd.delta.x = f32(canvas_value(g,clamp(canvas_ratio(g,mouse),0.01,100),true))
	case .Move:
		move := canvas_translation(g,mouse,input.shift)
		cmd.delta = {f32(cmd.axis == 2 ? move.y : move.x),f32(move.y),0}
		e.insert,e.before,e.pop = false,0,input.d_held && len(e.copies) == 0
		if e.pop { e.insert,e.before = instr_gap(s,input.mouse_pos) }
	case .Align:
		delta := input.mouse_pos-e.start
		if cmd.axis != 0 {
			dir := cmd.axis == 1 ? delta.x : delta.y
			cmd.delta.x = input.shift || input.e_held || math.abs(dir) < 3 ? 0 : dir > 0 ? 1 : -1
		} else {
			switch canvas_align_mode(delta,input.e_held || input.shift) {
			case .None: return
			case .Center_H: cmd.axis,cmd.delta.x = 2,0
			case .Center_V: cmd.axis,cmd.delta.x = 1,0
			case .Left: cmd.axis,cmd.delta.x = 1,-1
			case .Right: cmd.axis,cmd.delta.x = 1,1
			case .Top: cmd.axis,cmd.delta.x = 2,-1
			case .Bottom: cmd.axis,cmd.delta.x = 2,1
			}
		}
	}
	e.valid = !g.invalid && instr_transform(app,cmd)
	e.modified = e.valid && (s.changed || e.insert || e.placement.delta.angle_deg != 0)
	s.changed = false
	if !e.valid { instr_edit_restore(s) }
}

// Each block includes its outgoing link. A segment crossing the viewport must
// survive culling even when both frames lie outside it.
INSTR_BLOCK :: 64
Instr_Block :: struct { lo,hi: Vec2_f64, moving: bool }

instr_blocks :: proc(s: ^Instr_State) {
	if s.indexed == len(s.views) && (s.indexed != 0 || len(s.blocks) == 0) { return }
	s.indexed = len(s.views)
	resize(&s.blocks,(s.indexed+INSTR_BLOCK-1)/INSTR_BLOCK)
	for &b,j in s.blocks {
		start := j*INSTR_BLOCK
		b = {lo=s.views[start].pos,hi=s.views[start].pos}
		for v in s.views[start:min(start+INSTR_BLOCK+1,s.indexed)] {
			q := v.pos+Vec2_f64(instr_size(v))
			for k in 0 ..< 2 { b.lo[k],b.hi[k] = min(b.lo[k],v.pos[k]),max(b.hi[k],q[k]) }
		}
	}
}

instr_candidates :: proc(s: ^Instr_State,area: Rect,links := false) -> []int {
	instr_blocks(s)
	out := make([dynamic]int,context.temp_allocator)
	for b,j in s.blocks {
		if !s.board.wrapped && (!s.edit.canvas || !b.moving) {
			r := instr_position(&s.board,b.lo,Vec2(b.hi-b.lo))
			if r.x0 > area.x1+2 || r.x1 < area.x0-2 || r.y0 > area.y1+2 || r.y1 < area.y0-2 { continue }
		}
		first := j*INSTR_BLOCK
		if len(out) != 0 && out[len(out)-1] == first { first += 1 }
		for i in first ..< min(len(s.views),(j+1)*INSTR_BLOCK+(links ? 1 : 0)) { append(&out,i) }
	}
	return out[:]
}

instr_mark_moving :: proc(s: ^Instr_State,pages: []bool) {
	instr_blocks(s)
	for &b in s.blocks { b.moving = false }
	if len(s.selected) == 1 && s.active >= 0 && s.active < len(s.views) && s.selected[u64(s.views[s.active].id)] {
		s.blocks[s.active/INSTR_BLOCK].moving = true
		if s.active > 0 { s.blocks[(s.active-1)/INSTR_BLOCK].moving = true }
		return
	}
	for v,i in s.views {
		if !s.selected[u64(v.id)] && !instr_carried(pages,v.page) { continue }
		s.blocks[i/INSTR_BLOCK].moving = true
		if i > 0 { s.blocks[(i-1)/INSTR_BLOCK].moving = true }
	}
}

// The overview is a projection only. Place pages in reading order, then
// loose steps and loose artwork. Keep each page's local coordinates intact.
Instr_Projection :: struct {
	pages,views,objects: []Vec2_f64,
}

instr_projection :: proc(s: ^Instr_State) -> Instr_Projection {
	if !s.board.wrapped { return {} }
	count := int(s.pages)
	size := Vec2_f64{180,180}
	for v in s.views {
		if v.page == 0 {
			count += 1
			extent := instr_size(v)
			for i in 0 ..< 2 { size[i] = max(size[i],f64(extent[i])) }
		}
	}
	for o in s.objects {
		if o.page == 0 {
			count += 1
			box := instr_object_bounds(o)
			for i in 0 ..< 2 { size[i] = max(size[i],box.max[i]-box.min[i]) }
		}
		if o.kind == .Page {
			p := instr_paper(o.format)
			for i in 0 ..< 2 { size[i] = max(size[i],p[i]) }
		}
	}
	size += {32,42}
	aspect := f64(rect_width(s.board.rect))/max(1,f64(rect_height(s.board.rect)))
	cols := max(1,int(math.ceil(math.sqrt(f64(count)*aspect*size.y/size.x))))
	at :: proc(i,n: int,cell: Vec2_f64) -> Vec2_f64 { return Vec2_f64{f64(i%n),f64(i/n)}*cell }
	p := Instr_Projection{make([]Vec2_f64,int(s.pages)+1,context.temp_allocator),
	                     make([]Vec2_f64,len(s.views),context.temp_allocator),make([]Vec2_f64,len(s.objects),context.temp_allocator)}
	for o in s.objects {
		if o.kind == .Page { p.pages[o.page] = at(int(o.page)-1,cols,size)-o.pos }
	}
	next := int(s.pages)
	for v,i in s.views {
		p.views[i] = p.pages[v.page]
		if v.page == 0 { p.views[i] = at(next,cols,size)-v.pos; next += 1 }
	}
	for o,i in s.objects {
		p.objects[i] = p.pages[o.page]
		if o.page == 0 { p.objects[i] = at(next,cols,size)-instr_object_bounds(o).min; next += 1 }
	}
	return p
}

instr_shift :: proc(offsets: []Vec2_f64,i: int) -> Vec2_f64 {
	if i < 0 || i >= len(offsets) { return {} }
	return offsets[i]
}

instr_unwrap :: proc(s: ^Instr_State,anchor: Vec2) {
	c := &s.board
	p := instr_projection(s)
	c.wrapped = false
	for v,i in s.views {
		if rect_contains(instr_position(c,v.pos+p.views[i],instr_size(v)),anchor) {
			c.pan += p.views[i]
			return
		}
	}
	for o,i in s.objects {
		if rect_contains(instr_position(c,o.pos+p.objects[i],Vec2(2*instr_object_half(o))),anchor) {
			c.pan += p.objects[i]
			return
		}
	}
	c.zoom,c.pan = c.saved_zoom,c.saved_pan
}
