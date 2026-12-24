package main

import "core:math"

// Preserve view IDs used by the pose records. Paper and artwork have their own namespace.
instr_object_id :: proc(o: Instr_Object) -> u64 { return (1<<32) | u64(o.id) }

instr_select_same_type :: proc(app: ^App_State) {
	s := &app.instr
	if len(s.selected) == 0 { return }
	views,maps := false,false
	for id in s.selected {
		if id>>32 == 0 { views = true }
		if instr_is_map(id) { maps = true }
	}
	kinds: bit_set[Instr_Kind]
	boxes: bit_set[Box_Type]
	for o in s.objects {
		if !s.selected[instr_object_id(o)] { continue }
		if o.kind == .Frame { boxes += {art_payload(o).box} }
		else { kinds += {o.kind} }
	}
	if views {
		for v in s.views { s.selected[u64(v.id)] = true }
	}
	for o in s.objects {
		if o.kind==.Arrow && o.arrow_hidden || app.draw.parts_only && instr_annotation(o.kind) { continue }
		if o.kind in kinds || o.kind == .Frame && art_payload(o).box in boxes {
			s.selected[instr_object_id(o)] = true
		}
	}
	if maps && !app.draw.parts_only {
		instr_resolve_maps(app)
		for page in s.usage.pages {
			for sheet in page.sheets {
				if sheet.key != 0 && !instr_map_style(s,sheet.key).hidden { s.selected[sheet.key] = true }
			}
		}
	}
	app_set_status(app,"Selected %d canvas objects",len(s.selected))
}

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
// Resolve that history once at load. Retain captions only for suffixes or skipped steps.
instr_import_labels :: proc(s: ^Instr_State) -> map[u32]int {
	clear(&s.labels)
	order := make(map[u32]int,context.temp_allocator)
	count := make(map[u32]int,context.temp_allocator)
	for v in s.views {
		if v.unnumbered { continue }
		if !(v.step in order) { order[v.step] = len(order)+1 }
		count[v.step] += 1
	}
	if len(order) != len(s.views) {
		ordinal := make(map[u32]int,context.temp_allocator)
		for v in s.views {
			if v.unnumbered { s.labels[v.id] = {}; continue }
			ordinal[v.step] += 1
			s.labels[v.id] = {order[v.step],count[v.step] > 1 ? ordinal[v.step] : 0}
		}
	}
	return order
}

instr_renumber :: proc(s: ^Instr_State) {
	if len(s.labels) == 0 { return }
	for &v in s.views { v.step = v.id }
	_ = instr_import_labels(s)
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
		if v.unnumbered || v.page == 0 || number[v.page] != 0 { continue }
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

instr_place_new :: proc(app: ^App_State,v: ^Instr_View,stay_on_page: bool) {
	s := &app.instr
	host := v.page
	if !stay_on_page || instr_draft(s) {
		for o in s.objects {
			if o.kind == .Page && s.selected[instr_object_id(o)] { host = o.page; break }
		}
		if host == 0 { host = s.pages }
	}
	page := instr_page(s,host)
	format,grid := Instr_Format.Booklet,Instr_Grid.Four
	if page != nil {
		format,grid = page.format,page.grid
		if stay_on_page || !page.layout_locked {
			cols,rows := instr_grid(grid,instr_paper(format))
			for slot in 0 ..< cols*rows {
				candidate := v^
				instr_cell(s,page^,grid,slot,&candidate)
				h := instr_half(candidate)
				center := candidate.pos+h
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
					if ink_intersection(&app.vector_space,o,{candidate.pos,candidate.pos+2*h}) { busy = true; break }
				}
				if !busy { v^ = candidate; return }
			}
		}
	}
	if stay_on_page && (page != nil || !instr_draft(s)) {
		// A full grid must never push the following pages down. Keep the
		// new view selected and slightly offset so it can be moved directly.
		if page != nil && instr_draft(s) { instr_cell(s,page^,grid,0,v) }
		v.pos += {5,5}
		if page != nil {
			size := instr_paper(page.format)
			h := instr_half(v^)
			for axis in 0..<2 {
				room := size[axis]-2*h[axis]
				origin := page.pos[axis]
				if room <= 0 { v.pos[axis] = origin+room/2; continue }
				if v.pos[axis] > origin+room { v.pos[axis] -= 10 }
				v.pos[axis] = clamp(v.pos[axis],origin,origin+room)
			}
			app_set_status(app,"Page %d is full · G moves the new step",host)
		}
		return
	}
	instr_insert_page(s,host+1,format,grid,false,v)
}

instr_insert_page :: proc(s: ^Instr_State,number: u32,format: Instr_Format,grid: Instr_Grid,front: bool,v: ^Instr_View) {
	at := len(s.objects)
	instr_add_page(s,format,grid)
	if number < s.pages {
		for &o,i in s.objects[:at] {
			if o.kind == .Page && o.page == number { at = i }
			if o.page >= number { o.page += 1 }
		}
		for &other in s.views { if other.page >= number { other.page += 1 } }
		last := len(s.objects)-1
		p := s.objects[last]
		p.page = number
		copy(s.objects[at+1:],s.objects[at:last])
		s.objects[at] = p
		instr_flow_pages(s)
	}
	if v != nil { instr_cell(s,s.objects[at],grid,front && grid == .Six ? 5 : 0,v) }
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
		if ink_intersection(&app.vector_space,o,{v.pos,end}) { free = false }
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
	// A symbol owns the pointer, but removing only the pointer keeps the symbol.
	for &o in s.objects {
		if !symbol_has_pointer(o) { continue }
		key := 1<<32|u64(o.pointer_id)
		if s.selected[instr_object_id(o)] && symbol_pointer_slot(s,o)>=0 { s.selected[key] = true }
		else if s.selected[key] { o.pointer_id = 0 }
	}
	n := 0
	for o in s.objects {
		if s.selected[instr_object_id(o)] ||
		   o.kind == .Callout && s.selected[u64(instr_callout(o).parent)] { continue }
		s.objects[n] = o
		s.objects[n].page = pages[o.page]
		n += 1
	}
	resize(&s.objects,n)
	if s.selected[u64(active)] {
		s.preview_view = 0
		rope_clear_selection(s)
	}
	for i := len(s.details)-1; i >= 0; i -= 1 {
		if s.selected[u64(s.details[i].view)] {
			if s.details[i].kind == .Rope { rope_store(s,i,nil) }
			ordered_remove(&s.details,i)
		}
	}
	for v in s.views {
		if s.selected[u64(v.id)] { instr_invalidate_bounds(s,v.id); instr_unshare(s,v.id) }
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
	if n != len(s.views) { resize(&s.views,n); instr_renumber(s) }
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
	for id in s.selected {
		if id>>32!=1 { continue }
		idx := property_slot(s,id)
		if idx<0 { continue }
		o := s.objects[idx]
		if o.kind == .Page {
			if mask == nil { mask = make([]bool,int(s.pages)+1,context.temp_allocator) }
			mask[o.page] = true
		}
	}
	return mask
}


instr_move_selection :: proc(s: ^Instr_State,d: Vec2_f64,insert: bool,before: u32) -> bool {
	if instr_selected_pages(s) != nil { return false }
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
	for key in s.selected {
		if !instr_is_map(key) || s.selected[instr_map_parent(key)] { continue }
		x := instr_map_style(s,key)
		x.offset += d
		instr_set_map(s,x)
	}
	for &o in s.objects {
		if o.kind == .Page { continue }
		if s.selected[instr_object_id(o)] { o.pos += d; o.page = instr_host(s,instr_object_center(o)) }
	}
	for &v in s.views {
		if s.selected[u64(v.id)] {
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
	color := highlight ? ui_theme_color(ui,.Selection_Outline) : pack_rgba8(73,139,168,85)
	width := highlight ? f32(1.25) : f32(0.85)
	// Keep the dash phase anchored to the source frame. Only emit visible
	// dashes, even if the two steps are several screens apart.
	lo,hi := instr_guide_interval(c.rect,p,q-p,width)
	if lo < hi {
		length := len_px-x-y-2*unit
		start := math.floor(lo*length/9)*9
		for dash in 0 ..< int(math.ceil((hi*length-start)/9)) {
			at := start+f32(dash)*9
			instr_guide(app,c.rect,p+d*at,p+d*min(at+5,length),width,color,strips)
		}
	}
	head := min(f32(6),4*unit,(len_px-x-y-2*unit)*0.6)
	if head < 1 { return }
	h := Vec2{-d.y,d.x}*(0.55*head)
	instr_guide(app,c.rect,q-d*head+h,q,width,color,strips)
	instr_guide(app,c.rect,q-d*head-h,q,width,color,strips)
}

instr_guide_interval :: proc(r: Rect,p,d: Vec2,w: f32) -> (f32,f32) {
	lo,hi := f32(0),f32(1)
	for k in 0 ..< 2 {
		a,b := (k == 0 ? r.x0 : r.y0)-w,(k == 0 ? r.x1 : r.y1)+w
		if d[k] == 0 {
			if p[k] < a || p[k] > b { return 0,0 }
			continue
		}
		x,y := (a-p[k])/d[k],(b-p[k])/d[k]
		lo,hi = max(lo,min(x,y)),min(hi,max(x,y))
	}
	return lo,hi
}

// Remove only the intervals occupied by sheet strips.
instr_guide :: proc(app: ^App_State,area: Rect,p,q: Vec2,w: f32,color: u32,strips: []Rect) {
	d := q-p
	for r,i in strips {
		lo,hi := instr_guide_interval(r,p,d,w)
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
		if len(e.step_copies)>0 && i==e.step_copies[len(e.step_copies)-1] {
			if !v.unnumbered { instr_link(app,strips,prev,i,false); prev = i }
			for source,j in e.step_copies {
				if s.views[source].unnumbered { continue }
				slot := len(s.views)+j
				instr_link(app,strips,prev,slot,false)
				prev = slot
			}
			continue
		}
		if v.unnumbered { continue }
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

instr_place :: proc(p: Instr_Placement,box: BBox2_f64,scale: ^f64) -> Vec2_f64 {
	d := p.delta
	c := (box.min+box.max)*0.5
	if d.kind == .Rotate {
		return canvas_rotate(c,d.pivot_mm,d.angle_deg)
	}
	if d.kind == .Spacing {
		if p.resize { scale^ = clamp((scale^ == 0 ? 1 : scale^)*d.scale,0.05,10) }
		return c+spacing_delta(d,c)
	}
	return c+align_delta(p.align,p.ref,box)
}

// A clockwise turn of the illustration requires the opposite camera roll.
instr_canvas_rotate_camera :: proc(cam: ^Orbit_Camera,p: Instr_Placement) {
	if p.delta.kind == .Rotate && p.delta.angle_deg != 0 {
		camera_free_orbit(cam,0,0,f32(-p.delta.angle_deg*math.PI/180))
	}
}

instr_place_view :: proc(p: Instr_Placement,v: ^Instr_View) {
	c := instr_place(p,{v.pos,v.pos+2*instr_half(v^)},&v.scale)
	instr_canvas_rotate_camera(&v.camera,p)
	v.pos = c-instr_half(v^)
}

// A canvas resize changes the box dimensions. Its border, mark and fade
// keep their print sizes, including any existing Inspector scale.
instr_box_scaled :: proc(o: Instr_Object,d: Preview_Delta) -> Art_Style {
	a := art_payload(o)
	if d.axis!=.Y { a.size.x *= d.scale }
	if d.axis!=.X { a.size.y *= d.scale }
	return a
}

instr_place_object :: proc(p: Instr_Placement,o: ^Instr_Object) {
	box := instr_object_bounds(o^)
	if o.kind==.Frame && p.resize && p.delta.kind==.Spacing {
		center := instr_object_center(o^)
		art_pack(nil,o,instr_box_scaled(o^,p.delta))
		o.pos = center+spacing_delta(p.delta,center)-instr_object_half(o^)
		return
	}
	// An edited arrow can lie anywhere in its original local frame. Carry
	// the frame with the curve so every control gets the same rigid motion.
	offset := Vec2_f64{}
	if o.kind == .Arrow { offset = o.pos+instr_object_half(o^)-(box.min+box.max)*0.5 }
	old_scale := o.scale == 0 ? 1 : o.scale
	c := instr_place(p,box,&o.scale)
	if p.delta.kind == .Rotate { o.angle += p.delta.angle_deg*math.PI/180 }
	if o.kind == .Arrow {
		if p.delta.kind == .Rotate { offset = rotate_vec2_cw_deg(offset,p.delta.angle_deg) }
		if p.resize { offset *= o.scale/old_scale }
	}
	o.pos = c+offset-instr_object_half(o^)
}

instr_scale_with_parent :: proc(s: ^Instr_State,o: Instr_Object) -> bool {
	return instr_preview_placement(&s.edit) && s.edit.placement.resize && o.kind == .Callout && s.selected[u64(instr_callout(o).parent)]
}

instr_place_commit :: proc(s: ^Instr_State,p: Instr_Placement) {
	Scaled_Step :: struct { ratio: f64, center: Vec2_f64 }
	steps: map[u32]Scaled_Step
	if p.resize { steps = make(map[u32]Scaled_Step,context.temp_allocator) }
	for &v in s.views {
		if !s.selected[u64(v.id)] { continue }
		old := v
		instr_place_view(p,&v)
		if p.resize { steps[v.id] = {instr_half(v).x/instr_half(old).x,v.pos+instr_half(v)} }
		if s.preview_view == u64(v.id) && v.camera != old.camera {
			instr_canvas_rotate_camera(&s.preview_camera,p)
		}
		if v != old {
			v.page = instr_host(s,v.pos+instr_half(v))
			if old.page != v.page { s.usage.mapped = false }
			s.changed = true
		}
	}
	for &o in s.objects {
		if p.resize && o.kind == .Callout {
			x := instr_callout(o)
			if step,ok := steps[x.parent]; ok {
				instr_scale_callout(&o,x,step.ratio)
				// Unselected labels receive the translation in instr_follow_callouts.
				if s.selected[instr_object_id(o)] { o.pos += step.center-x.parent_center }
				continue
			}
		}
		if o.kind == .Page || !s.selected[instr_object_id(o)] { continue }
		old := o
		instr_place_object(p,&o)
		if o != old { o.page = instr_host(s,instr_object_center(o)); s.changed = true }
	}
}

instr_canvas_transform :: proc(app: ^App_State,c: Cmd_Instr,snap: Vector_Snap) -> bool {
	s := &app.instr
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
		if p.resize {
			for id in s.selected {
				if id>>32!=1 { continue }
				i := property_slot(s,id)
				if i<0 || s.objects[i].kind!=.Frame { continue }
				o := s.objects[i]
				a := instr_box_scaled(o,p.delta)
				if min(a.size.x,a.size.y)<0.01 || max(a.size.x,a.size.y)>1e6 || !art_fits(&app.vector_space,o,a) { return false }
			}
		}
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
				r := instr_position(c,v.pos+instr_shift(proj.views,i),instr_size(v))
				v.pos += instr_shift(proj.views,i)
				if !step_hit(app,v,r,m) { continue }
				app_push_command(app,Cmd_Instr{action=inp.mouse_left_dbl ? .Activate_Step : .Select,id=v.id,add=inp.ctrl,span=inp.shift,keep=true})
				return true
			}
		} else {
			for i := len(s.objects)-1; i >= 0; i -= 1 {
				o := s.objects[i]
				o.pos += instr_shift(proj.objects,i)
				if (o.kind == .Page) != (layer == 2) || app.draw.parts_only && instr_annotation(o.kind) { continue }
				if o.kind >= .Frame {
					world := canvas_world({c.rect.x0,c.rect.y0},c.pan,c.zoom,m)
					if art_hit(&app.vector_space,o,world,5/f64(c.zoom)) {
						app_push_command(app,Cmd_Instr{action=.Select_Object,id=u32(i),add=inp.ctrl,keep=true})
						return true
					}
					if o.kind >= .Frame { continue }
				}
				if o.kind == .Arrow {
					world := canvas_world({c.rect.x0,c.rect.y0},c.pan,c.zoom,m)
					mouse := instr_arrow_local(o,world)
					a := instr_arrow(o)
					if o.arrow_hidden || a.covered { continue }
					units := f64(c.zoom)*(o.scale == 0 ? 1 : o.scale)
					curve := instr_arrow_curve(a)
					dist := draw_len(draw_eval(curve,draw_near(curve,mouse))-mouse)*units
					if dist > 6+a.width*units*0.5 {
						if dist > 6+a.width*units*1.5 { continue }
						sections := instr_arrow_sections(o,a)
						if len(sections) < 3 { continue }
						if !instr_arrow_contains(sections,world) { continue }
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
					if !app.hide_canvas_helpers && rect_width(r) >= 90 {
						_,heading := instr_page_heading(app,o,r)
						if rect_contains(heading,m) {
							app_push_command(app,Cmd_Instr{action=.Select_Object,id=u32(i),add=inp.ctrl,keep=true})
							return true
						}
					}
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
		if o.kind == .Arrow && (editing || o.arrow_hidden) { continue }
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
		if !s.selected[instr_object_id(o)] || o.kind == .Page { continue }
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
	if e.mode == .Move && !e.map_selected {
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
		e.insert,e.before,e.pop = false,0,input.d_held && !instr_copying(e)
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

instr_mark_moving :: proc(s: ^Instr_State) {
	instr_blocks(s)
	for &b in s.blocks { b.moving = false }
	if len(s.selected) == 1 && s.active >= 0 && s.active < len(s.views) && s.selected[u64(s.views[s.active].id)] {
		s.blocks[s.active/INSTR_BLOCK].moving = true
		if s.active > 0 { s.blocks[(s.active-1)/INSTR_BLOCK].moving = true }
		return
	}
	for v,i in s.views {
		if !s.selected[u64(v.id)] { continue }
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

// Keep document order (including duplicate previews). The broad phase uses
// the same 64-record blocks as the frame index. Geometry is read on rebuild,
// then only for blocks that intersect the canvas or participate in an edit.
Art_Block :: struct {
	bounds: BBox2_f64,
	always,dirty: bool,
}
Art_Index :: struct {
	blocks: [dynamic]Art_Block,
	pages: [dynamic]int,
	count: int,
}

art_index :: proc(app: ^App_State) -> ^Art_Index {
	s := &app.instr
	index := &s.art_index
	if index.count == len(s.objects) { return index }
	if index.blocks.allocator.procedure == nil {
		index.blocks = make([dynamic]Art_Block,app.allocator)
		index.pages = make([dynamic]int,app.allocator)
	}
	index.count = len(s.objects)
	clear(&index.pages)
	resize(&index.blocks,(index.count+INSTR_BLOCK-1)/INSTR_BLOCK)
	for &block in index.blocks { block = {dirty=true} }
	for &o,i in s.objects {
		if o.kind == .Page { append(&index.pages,i) }
		if o.kind == .Callout { index.blocks[i/INSTR_BLOCK].always = true }
	}
	return index
}

art_candidates :: proc(app: ^App_State,anchors: ^map[u32]Instr_Object = nil) -> []int {
	s,c := &app.instr,&app.instr.board
	index := art_index(app)
	moving := make(map[int]bool,context.temp_allocator)
	if s.edit.canvas || s.proposal.valid {
		for id in s.selected {
			if id>>32!=1 { continue }
			i := property_slot(s,id)
			if i<0 { continue }
			moving[i/INSTR_BLOCK] = true
			o := s.objects[i]
			if slot := symbol_pointer_slot(s,o); slot>=0 {
				moving[slot/INSTR_BLOCK] = true
				if s.edit.canvas && anchors!=nil {
					if instr_preview_placement(&s.edit) { instr_place_object(s.edit.placement,&o) }
					o.pos += s.edit.offset
					if anchors^==nil { anchors^ = make(map[u32]Instr_Object,context.temp_allocator) }
					anchors^[o.pointer_id] = o
				}
			}
		}
	}
	n := instr_stationary_count(s)
	out := make([dynamic]int,context.temp_allocator)
	for i in 0..<n { append(&out,i) }
	all := c.wrapped || app.draw.tool == .Nodes
	for &block,j in index.blocks {
		start := j*INSTR_BLOCK
		stop := min(start+INSTR_BLOCK,len(s.objects))
		if !all && !block.always && !moving[j] {
			if block.dirty {
				init := false
				for &o in s.objects[start:stop] {
					b := ink_bounds(&app.vector_space,o)
					bbox2_expand_point(&block.bounds,b.min,&init)
					bbox2_expand_point(&block.bounds,b.max,&init)
				}
				block.dirty = false
			}
			r := instr_position(c,block.bounds.min,Vec2(block.bounds.max-block.bounds.min))
			if !instr_box_hit(c.rect,{r.x0-16,r.y0-16,r.x1+16,r.y1+16}) { continue }
		}
		for i in start..<stop { append(&out,i+n) }
	}
	return out[:]
}
