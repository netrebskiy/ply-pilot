package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"

// The versioned byte pool owns the committed snapshot. Commands work on a
// scratch copy, so the undo stack needs just one pool index per revision.
Bump_Side :: enum u8 { Both, Left, Right }

Effect :: struct {
	radius, width, length: f64,
	id, count: u32,
	name: [48]u8,
	n: u8,
	bump, enabled, automatic: bool,
	group: u32, // Persistent component key, independent of the arranged copies.
	rib_radius,distance: f64,
	notch,crush: bool,
	side: Bump_Side,
	_pad: [5]u8,
}
#assert(size_of(Effect) == 112)

effect_kind :: proc(e: Effect) -> u32 { return e.notch ? 2 : u32(e.bump) }
effect_default_name :: proc(e: Effect) -> string { return e.notch ? "Notch bumps" : e.bump ? "Tab bumps" : "Slot rounding" }
effect_values :: proc(e: Effect) -> [3]f64 {
	if e.crush { return {e.rib_radius,e.distance,0} }
	return {e.radius,e.width,e.length}
}

Effect_Key :: struct {
	point: Vec2_f64,
	group, loop: u32,
}

Effect_Corner :: struct {
	key: Effect_Key,
	segment, owner: u32,
	flank: i32, // -1 incoming, +1 outgoing, 0 slot, +/-2 notch
	excluded: bool,
	side: Bump_Side,
	_pad: [2]u8,
}

Effect_Link :: struct { result, source: u32 }
Effects :: struct {
	sets: [dynamic]Effect,
	corners: [dynamic]Effect_Corner,
	links: [dynamic]Effect_Link,
	skipped: int,
}

Cmd_Effect :: struct {
	action: enum {Round, Bumps, Notch_Bumps, Style, Sides, Edit, Toggle, Delete, All, Clear, Add_Selected, Remove_Selected, Pick, Box, Reset},
	id: u32,
	value: Effect,
	key: Effect_Key,
	box: BBox2_f64,
	remove: bool,
	field: int, // 1 name, 2 radius, 3 width, 4 length. Zero edits all parameters.
	delta: f64,
	expressions: [3]string, // Radius, width and length, relative to each component.
}

Effect_Editor :: struct {
	id: u32,
	picking, remove: bool,
	hover: Effect_Key,
	field: int,
	scrub: int,
	delta: f64,
	input: UI_Text_Input,
	rect: Rect,
}

effect_meta_id :: proc(meta: Version_Meta) -> (id: u32) {
	bits := meta.selected_bits
	if meta.external_masks == 2 { mem.copy(&id,&bits[4],4) }
	return
}

effect_read :: proc(vs: ^Vector_Space_State, id: u32,links_only := false) -> (d: Effects) {
	d.sets = make([dynamic]Effect,context.temp_allocator)
	d.corners = make([dynamic]Effect_Corner,context.temp_allocator)
	d.links = make([dynamic]Effect_Link,context.temp_allocator)
	if id == 0 { return }
	data := transmute([]u8)str_pool_get(&vs.str_pool,id)
	header: [4]u32
	if len(data) < size_of(header) { return }
	mem.copy(&header,raw_data(data),size_of(header))
	stride := header[0]==0x33584650 ? size_of(Effect) : 88
	if (header[0] != 0x31584650 && header[0] != 0x32584650 && header[0]!=0x33584650) || len(data) != 16+int(header[1])*stride+int(header[2])*size_of(Effect_Corner)+int(header[3])*size_of(Effect_Link) { return }
	offset := 16
	read :: proc(dst: ^[dynamic]$T, n: u32, data: []u8, offset: ^int) {
		if n == 0 { return }
		resize(dst,int(n))
		mem.copy(raw_data(dst^),&data[offset^],int(n)*size_of(T))
		offset^ += int(n)*size_of(T)
	}
	if links_only { offset = len(data)-int(header[3])*size_of(Effect_Link) }
	else {
		if stride==size_of(Effect) {
			read(&d.sets,header[1],data,&offset)
		} else {
			resize(&d.sets,int(header[1]))
			for &item in d.sets {
				mem.copy(&item,&data[offset],stride)
				item.rib_radius,item.distance = 0.15,1.5
				offset += stride
			}
		}
		read(&d.corners,header[2],data,&offset)
	}
	read(&d.links,header[3],data,&offset)
	for &e in d.sets { e.n = min(e.n,len(e.name)) }
	if links_only || len(d.sets)==0 || header[0]!=0x31584650 { return }
	if d.sets[0].group == 0 {
		// Materialize legacy definitions per existing part without changing
		// the saved snapshot or assigning effects to future imports.
		legacy := d.sets
		d.sets = make([dynamic]Effect,context.temp_allocator)
		ids := make(map[[2]u32]int,context.temp_allocator)
		for it in vs.items {
			if it.kind != .Part { continue }
			for e in legacy {
				item := e
				item.group,item.id,item.count = it.id,u32(len(d.sets)+1),0
				ids[{it.id,e.id}] = len(d.sets)
				append(&d.sets,item)
			}
		}
		for &c in d.corners {
			if i,ok := ids[{c.key.group,c.owner}]; ok {
				c.owner = d.sets[i].id
				if !c.excluded { d.sets[i].count += 1 }
			}
		}
	}
	// PFX1 stored flat item IDs. Prefer the oldest instance with a stack.
	// Keep one local corner table per group, even for parts without effects.
	by_item := make(map[u32]u32,context.temp_allocator)
	first := make(map[u32]u32,context.temp_allocator)
	chosen := make(map[u32]u32,context.temp_allocator)
	for &it in vs.items {
		if it.kind!=.Part { continue }
		key := component_key(&it)
		by_item[it.id] = key
		if first[key]==0 || it.id<first[key] { first[key] = it.id }
	}
	for item in d.sets {
		key := by_item[item.group]
		if chosen[key]==0 || item.group<chosen[key] { chosen[key] = item.group }
	}
	n := 0
	for item in d.sets {
		key := by_item[item.group]
		if key==0 || chosen[key]!=item.group { continue }
		d.sets[n] = item
		d.sets[n].group = key
		n += 1
	}
	resize(&d.sets,n)
	n = 0
	for c in d.corners {
		key := by_item[c.key.group]
		if key==0 || c.key.group!=(chosen[key]!=0 ? chosen[key] : first[key]) { continue }
		d.corners[n] = c
		d.corners[n].key.group = key
		n += 1
	}
	resize(&d.corners,n)
	return
}

effect_save :: proc(vs: ^Vector_Space_State,d: ^Effects) {
	if len(d.sets) == 0 { vs.effect_id = 0; return }
	header := [4]u32{0x33584650,u32(len(d.sets)),u32(len(d.corners)),u32(len(d.links))}
	buf := make([dynamic]u8,context.temp_allocator)
	append(&buf,..mem.slice_to_bytes(header[:]))
	append(&buf,..mem.slice_to_bytes(d.sets[:]))
	append(&buf,..mem.slice_to_bytes(d.corners[:]))
	append(&buf,..mem.slice_to_bytes(d.links[:]))
	vs.effect_id = str_pool_intern(&vs.str_pool,string(buf[:]))
}

effect_mark_sources :: proc(app: ^App_State,marks: []u8) {
	vs := &app.vector_space
	if vs.effect_id == 0 && len(app.undo_stack) == 0 && len(app.versions.metas) == 0 { return }
	seen := make(map[u32]bool,context.temp_allocator)
	seen[vs.effect_id] = true
	for u in app.undo_stack { seen[effect_meta_id(u.meta)] = true }
	for m in app.versions.metas { seen[effect_meta_id(m)] = true }
	for id in seen {
		if id == 0 { continue }
		d := effect_read(vs,id,true)
		for l in d.links {
			if i := proj_pool_slot(&vs.proj_pool,l.source); i >= 0 { marks[i] = 1 }
		}
	}
}

effect_source :: proc(vs: ^Vector_Space_State,id: u32) -> u32 {
	if vs.effect_id != 0 {
		d := effect_read(vs,vs.effect_id,true)
		for l in d.links { if l.result == id { return l.source } }
	}
	return id
}

effect_sources :: proc(vs: ^Vector_Space_State) -> map[u32]u32 {
	if vs.effect_id == 0 { return nil }
	d := effect_read(vs,vs.effect_id,true)
	sources := make(map[u32]u32,context.temp_allocator)
	for l in d.links { sources[l.result] = l.source }
	return sources
}

effect_restore_sources :: proc(vs: ^Vector_Space_State) {
	if vs.effect_id == 0 { return }
	sources := effect_sources(vs)
	for &it in vs.items {
		if it.kind == .Part && sources[it.proj_id] != 0 { it.proj_id = sources[it.proj_id] }
	}
}

effect_find :: proc(d: ^Effects,id: u32) -> ^Effect {
	// IDs are appended in order and deletions retain that order.
	lo,hi := 0,len(d.sets)
	for lo < hi {
		mid := (lo+hi)/2
		if d.sets[mid].id < id { lo = mid+1 } else { hi = mid }
	}
	if lo < len(d.sets) && d.sets[lo].id == id { return &d.sets[lo] }
	return nil
}

Effect_Group :: struct {
	first: int,
	members: [dynamic]int,
	count: u32,
	mixed: [8]bool,
}

// Only spatial operations need the transforms of every selected instance.
effect_instances :: proc(app: ^App_State) -> (items: map[u32][dynamic]int) {
	items = make(map[u32][dynamic]int,context.temp_allocator)
	scope := slot_scope(app)
	for &it,i in app.vector_space.items {
		if !slot_receiver(app,&it,scope) { continue }
		key := component_key(&it)
		if key not_in items { items[key] = make([dynamic]int,context.temp_allocator) }
		append(&items[key],i)
	}
	return
}

// Match the nth effect of each type across selected components. Names and
// property values are editable so neither participates in matching.
effect_groups :: proc(app: ^App_State,d: ^Effects) -> (groups: [dynamic]Effect_Group, parts: [dynamic]u32) {
	groups = make([dynamic]Effect_Group,context.temp_allocator)
	parts = make([dynamic]u32,context.temp_allocator)
	ordinals := make(map[u32][3]int,context.temp_allocator)
	flat := app_has_selected_flat_part(app)
	for &it in app.vector_space.items {
		if it.kind != .Part || it.diff_kind == .Removed || it.stale || flat_item_has_pending_proj(&it) { continue }
		if flat ? !it.selected : !slot_design_selected(app,&it) { continue }
		key := component_key(&it)
		if key in ordinals { continue }
		append(&parts,key)
		ordinals[key] = {}
	}
	index := make(map[[2]int]int,context.temp_allocator)
	for &e,i in d.sets {
		n,ok := ordinals[e.group]
		if !ok { continue }
		kind := int(effect_kind(e))
		key := [2]int{kind,n[kind]}
		n[kind] += 1
		ordinals[e.group] = n
		j,found := index[key]
		if !found {
			j = len(groups)
			index[key] = j
			append(&groups,Effect_Group{first=i,members=make([dynamic]int,context.temp_allocator)})
		}
		g := &groups[j]
		a := &d.sets[g.first]
		append(&g.members,i)
		g.count += e.count
		x,y := effect_values(a^),effect_values(e)
		diff := [8]bool{a.enabled!=e.enabled,effect_name(a)!=effect_name(&e),x[0]!=y[0],x[1]!=y[1],x[2]!=y[2],a.automatic!=e.automatic,a.crush!=e.crush,a.side!=e.side}
		for different,k in diff { g.mixed[k] = g.mixed[k] || different }
	}
	return
}

effect_group :: proc(app: ^App_State,d: ^Effects,id: u32) -> Effect_Group {
	groups,_ := effect_groups(app,d)
	for g in groups {
		for i in g.members { if d.sets[i].id == id { return g } }
	}
	return {}
}

effect_name :: proc(e: ^Effect) -> string { return string(e.name[:e.n]) }

effect_set_name :: proc(e: ^Effect,s: string) {
	e.name = {}
	e.n = u8(copy(e.name[:],transmute([]u8)s))
}

// Match a confirmed cap edge on the actual cut plane. Never infer tabs from
// arbitrary rectangular protrusions, or match a folded body's remote pattern.

effect_collect :: proc(vs: ^Vector_Space_State,d: ^Effects) {
	pp := &vs.proj_pool
	old := make(map[Effect_Key]Effect_Corner,context.temp_allocator)
	for c in d.corners { old[c.key] = c }
	clear(&d.corners)
	seen := make(map[u32]bool,context.temp_allocator)
	for &it in vs.items {
		if it.kind != .Part { continue }
		key := component_key(&it)
		if seen[key] { continue }
		seen[key] = true
		slot := proj_pool_slot(pp,it.proj_id)
		if slot < 0 { continue }
		for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
			if lp.is_open != 0 || Proj_Layer(lp.layer) != .Cut || lp.seg_count < 3 { continue }
			if lp.is_outer == 0 && lp.is_slot & 1 == 0 { continue }
			segs := pp.segs[lp.seg_start:][:lp.seg_count]
			area := tab_winding(segs)
			for b,i in segs {
				a := segs[(i+len(segs)-1)%len(segs)]
				if draw_len(a.p1-b.p0) > 1e-6 { continue }
				// On a rounded tab the two usable walls start at the arc
				// tangencies. Keep the selected crown as the single tab flag.
				rounded: i32
				if a.kind!=0 || b.kind!=0 {
					if lp.is_outer==0 { continue }
					n := len(segs)
					crown := (i+n-2)%n
					if b.kind==1 && a.kind==0 {
						crown = (i+1)%n
						rounded = -1
					} else if a.kind==1 && b.kind==0 {
						rounded = 1
					} else { continue }
					if segs[crown].is_tab & 1==0 || !tab_rounded(segs,crown,area) { continue }
				}
				u,v := a.p0-b.p0,b.p1-b.p0
				if min(draw_len(u),draw_len(v)) < 1e-6 || abs(draw_cross(u,v)) < 1e-7*draw_len(u)*draw_len(v) { continue }
				c := Effect_Corner{key={b.p0,key,u32(k)},segment=u32(i)}
				if lp.is_outer != 0 {
					if rounded==0 && abs(draw_dot(u,v)) > 0.001746*draw_len(u)*draw_len(v) { continue }
					if a.is_tab & 1 != 0 { c.flank = 1 }
					if b.is_tab & 1 != 0 { c.flank = -1 }
					if (it.detached || it.stale) && a.is_tab==0 && b.is_tab==0 { c.flank = old[c.key].flank }
					if a.is_notch & 1 != 0 { c.flank = 2 }
					if b.is_notch & 1 != 0 { c.flank = -2 }
					if rounded!=0 { c.flank = rounded }
					if c.flank == 0 { continue }
					c.side = (c.flank<0)==(area>0) ? .Left : .Right
				}
				if prev,ok := old[c.key]; ok && prev.flank == c.flank { c.owner,c.excluded = prev.owner,prev.excluded }
				append(&d.corners,c)
			}
		}
	}
}

effect_arc :: proc(a,b,center: Vec2_f64) -> Packed_Proj_Seg {
	return {kind=u8(Proj_Seg_Kind.Arc),p0=a,p1=b,center=center,radius=draw_len(a-center),
	        start_angle=draw_angle(a-center),end_angle=draw_angle(b-center),is_ccw=u8(draw_cross(a-center,b-center)>0)}
}

// Replacement spans run in contour order. The surviving line between adjacent
// spans must still point in its original direction.
Effect_Span :: struct {
	segs: [4]Packed_Proj_Seg,
	n: int,
	wall: bool,
}

effect_span :: proc(prev,p,next: Vec2_f64, flank: i32,e: ^Effect) -> (s: Effect_Span) {
	a,b := prev,next
	u,v := (a-p)/draw_len(a-p),(b-p)/draw_len(b-p)
	r := e.radius
	// Extend the tip edge by width, then ramp back to the flank at length.
	// Only the apex gets a fillet. The ramp meets the flank at a sharp join.
	if flank < 0 { u,v = v,u; a,b = b,a }
	if e.bump && (e.crush || e.notch) {
		wall := draw_len(b-p)
		normal := Vec2_f64{-v.y,v.x}
		if (draw_dot(normal,u)>0)!=e.notch { normal = -normal }
		size := e.crush ? e.rib_radius : e.width
		if e.notch && size*2>=draw_len(a-p)-JOINT_EPS { return }
		if e.crush {
			r = e.rib_radius
			if e.distance<=r || e.distance+r>=wall { return }
			center := p+v*e.distance
			start,end := center-v*r,center+v*r
			s.segs[0] = {p0=p,p1=start}
			s.n = 1
			arc := effect_arc(start,end,center)
			// Diametrically opposite endpoints need an explicit sweep.
			arc.is_ccw = u8(draw_cross(-v,normal)>0)
			s.segs[s.n] = arc
			s.n += 1
		} else {
			// The outside wedge is anchored at the mouth, tapering inward.
			if wall<=e.length { return }
			tip := b+normal*e.width
			foot := b-v*e.length
			d := (foot-tip)/draw_len(foot-tip)
			t := r*(1+draw_dot(-normal,d))/abs(draw_cross(-normal,d))
			if t>=e.width { return }
			s.segs[0] = {p0=p,p1=foot}
			s.n = 1
			s.segs[s.n] = {p0=foot,p1=tip+d*t}
			s.n += 1
			if r>0 {
				s.segs[s.n] = effect_arc(tip+d*t,tip-normal*t,tip-normal*t-v*r)
				s.n += 1
			}
			s.segs[s.n] = {p0=tip-normal*t,p1=b}
			s.n += 1
		}
		s.wall = true
		if flank<0 { effect_reverse_span(&s) }
		return
	}
	apex,foot := p,p
	if flank != 0 {
		apex = p-u*e.width
		foot = p+v*e.length
		v = (foot-apex)/draw_len(foot-apex)
	}
	start := apex
	if r > 0 {
		t := r*(1+draw_dot(u,v))/abs(draw_cross(u,v))
		center := apex+(u+v)*(r/abs(draw_cross(u,v)))
		start = apex+v*t
		s.segs[0] = effect_arc(apex+u*t,start,center)
		s.n = 1
	}
	if flank != 0 {
		s.segs[s.n] = {p0=start,p1=foot}
		s.n += 1
	}
	if flank<0 { effect_reverse_span(&s) }
	return
}

effect_reverse_span :: proc(s: ^Effect_Span) {
	for i in 0..<s.n/2 { s.segs[i],s.segs[s.n-1-i] = s.segs[s.n-1-i],s.segs[i] }
	for &g in s.segs[:s.n] {
		g.p0,g.p1 = g.p1,g.p0
		if g.kind != 0 { g.start_angle,g.end_angle = g.end_angle,g.start_angle; g.is_ccw = 1-g.is_ccw }
	}
}

effect_project :: proc(pp: ^Proj_Pool,slot: int,corners: []Effect_Corner,d: ^Effects) -> (u32,bool) {
	loops := make([dynamic]Packed_Proj_Loop,context.temp_allocator)
	out := make([dynamic]Packed_Proj_Seg,context.temp_allocator)
	x,y := make([dynamic]f64,context.temp_allocator),make([dynamic]f64,context.temp_allocator)
	bounds := pp.bboxes[slot]
	init := true
	changed := false
	first := 0
	for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
		segs := pp.segs[lp.seg_start:][:lp.seg_count]
		spans: []Effect_Span
		consumed: []bool
		for first < len(corners) && int(corners[first].key.loop) == k {
			c := corners[first]
			first += 1
			if c.excluded { continue }
			e := effect_find(d,c.owner)
			if e == nil || !e.enabled || (e.side!=.Both && e.side!=c.side) || effect_kind(e^) != u32(abs(c.flank)) { continue }
			i := int(c.segment)
			if i >= len(segs) || segs[i].p0 != c.key.point { return 0,false }
			// Outside bumps need a sharp apex. A crush rib only changes
			// the straight flank and leaves the adjoining arc untouched.
			if !e.crush && (segs[i].kind!=0 || segs[(i+len(segs)-1)%len(segs)].kind!=0) { continue }
			if spans == nil { spans = make([]Effect_Span,len(segs),context.temp_allocator) }
			n := len(segs)
			a,b := segs[(i+n-1)%n].p0,segs[i].p1
			// Follow consecutive straight pieces as one usable wall, without
			// changing indices in the source or the saved corner assignments.
			if e.crush || e.notch {
				step := c.flank>0 ? 1 : -1
				j := step>0 ? i : (i+n-1)%n
				w := segs[j].p1-segs[j].p0
				run := 1
				for run<n {
					next := segs[(j+n+run*step)%n]
					v := next.p1-next.p0
					if next.kind!=0 || draw_dot(w,v)<=0 || abs(draw_cross(w,v))>1e-7*draw_len(w)*draw_len(v) { break }
					if step>0 { b = next.p1 } else { a = next.p0 }
					run += 1
				}
				spans[i] = effect_span(a,segs[i].p0,b,c.flank,e)
				if spans[i].n==0 { d.skipped += 1; continue }
				if run>1 {
					if consumed==nil { consumed = make([]bool,n,context.temp_allocator) }
					// Only interior seams disappear. Both ends still participate in fitting.
					for h in 1..<run { consumed[(i+n+h*step)%n] = true }
				}
			} else { spans[i] = effect_span(a,segs[i].p0,b,c.flank,e) }
			changed = changed || spans[i].n > 0
		}
		// A tab and a notch may share the same short wall. Keep the original
		// tip treatment and omit only the overlapping wall feature.
		if spans!=nil && lp.is_outer!=0 {
			for g,i in segs {
				if consumed!=nil && consumed[i] { continue }
				j := (i+1)%len(segs)
				for consumed!=nil && consumed[j] && j!=i { j = (j+1)%len(segs) }
				cur,next := &spans[i],&spans[j]
				if cur.n==0 || next.n==0 || (!cur.wall && !next.wall) { continue }
				if draw_dot(next.segs[0].p0-cur.segs[cur.n-1].p1,g.p1-g.p0)>1e-10 { continue }
				if cur.wall { cur^ = {} } else { next^ = {} }
				d.skipped += 1
			}
		}
		l := lp
		l.seg_start = u32(len(out))
		for seg,i in segs {
			g := seg
			if spans != nil {
				if consumed!=nil && consumed[i] { continue }
				j := (i+1)%len(segs)
				for consumed!=nil && consumed[j] && j!=i {
					g.p1 = segs[j].p1
					j = (j+1)%len(segs)
				}
				cur,next := &spans[i],&spans[j]
				for part in cur.segs[:cur.n] {
					h := part
					h.pt_start = u32(len(x))
					append(&out,h)
					if lp.is_outer != 0 {
						bbox2_expand_point(&bounds,h.p0,&init)
						bbox2_expand_point(&bounds,h.p1,&init)
						if h.kind != 0 { bbox2_expand_arc(&bounds,h.center,h.radius,h.start_angle,h.end_angle,h.is_ccw!=0,&init) }
					}
				}
				if cur.n > 0 { g.p0 = cur.segs[cur.n-1].p1 }
				if next.n > 0 { g.p1 = next.segs[0].p0 }
				if cur.n+next.n > 0 {
					if draw_dot(g.p1-g.p0,seg.p1-seg.p0) < -1e-10 { return 0,false }
					if draw_len(g.p1-g.p0) < 1e-9 { continue }
				}
			}
			g.pt_start = u32(len(x))
			if seg.pt_count != 0 {
				append(&x,..pp.pts_x[seg.pt_start:][:seg.pt_count])
				append(&y,..pp.pts_y[seg.pt_start:][:seg.pt_count])
			}
			append(&out,g)
		}
		l.seg_count = u32(len(out))-l.seg_start
		append(&loops,l)
	}
	if !changed { return pp.ids[slot],true }
	return proj_pool_intern_packed(pp,pp.face_ids[slot],pp.bases[slot],bounds,loops[:],out[:],x[:],y[:]),true
}

effect_evaluate :: proc(vs: ^Vector_Space_State,d: ^Effects,preview := false,edits: []int = nil, recover_fit := false,app: ^App_State = nil) -> bool {
	pp := &vs.proj_pool
	sources := make(map[u32]u32,context.temp_allocator)
	for l in d.links { sources[l.result] = l.source }
	links := make([dynamic]Effect_Link,0,len(d.links),context.temp_allocator)
	auto := make(map[[2]u32]int,context.temp_allocator)
	for &e,i in d.sets {
		e.count = 0
		if e.automatic { auto[{e.group,effect_kind(e)}] = i }
	}
	for &c in d.corners {
		e := effect_find(d,c.owner)
		if e == nil || e.group != c.key.group || effect_kind(e^) != u32(abs(c.flank)) {
			c.owner,c.excluded = 0,false
			e = nil
			if i,ok := auto[{c.key.group,u32(abs(c.flank))}]; ok {
				e = &d.sets[i]
				c.owner = e.id
			}
		}
		if e != nil && !c.excluded && (e.side==.Both || e.side==c.side) { e.count += 1 }
	}
	ranges := make(map[u32][2]int,context.temp_allocator)
	dirty := make(map[u32]bool,context.temp_allocator)
	for i in edits { dirty[d.sets[i].group] = true }
	for c,i in d.corners {
		r := ranges[c.key.group]
		if r.y == 0 { r.x = i }
		r.y = i+1
		ranges[c.key.group] = r
	}
	ids := make([]u32,len(vs.items),context.temp_allocator)
	first := make(map[u32]int,context.temp_allocator)
	for &it,i in vs.items {
		if it.kind != .Part { continue }
		key := component_key(&it)
		if j,ok := first[key]; ok { ids[i] = ids[j]; continue }
		first[key] = i
		base := sources[it.proj_id]
		if base == 0 { base = it.proj_id }
		if len(edits) > 0 && !dirty[key] {
			ids[i] = it.proj_id
			if it.proj_id != base { append(&links,Effect_Link{it.proj_id,base}) }
			continue
		}
		ids[i] = base
		r := ranges[key]
		if r.y == 0 || len(d.sets) == 0 { continue }
		slot := proj_pool_slot(pp,base)
		if slot < 0 { return false }
		id,ok := effect_project(pp,slot,d.corners[r.x:r.y],d)
		if !ok && recover_fit {
			if len(edits) > 0 {
				// A new effect must never disable an existing one.
				for j in edits { if d.sets[j].group == key { d.sets[j].enabled = false } }
				id,ok = effect_project(pp,slot,d.corners[r.x:r.y],d)
			} else {
				for &e in d.sets { if e.group == key { e.enabled = false } }
				id,ok = base,true
			}
			if app!=nil { app_set_status(app,"Effects disabled on part %d: dimensions no longer fit",it.id) }
		}
		if !ok { return false }
		ids[i] = id
		if id != base { append(&links,Effect_Link{id,base}) }
	}
	d.links = links
	for &it,i in vs.items { if it.kind == .Part { it.proj_id = ids[i] } }
	vs.revision += 1
	if !preview { effect_save(vs,d) }
	return true
}

effect_dump :: proc(sb: ^strings.Builder,vs: ^Vector_Space_State) {
	if vs.effect_id == 0 { return }
	d := effect_read(vs,vs.effect_id)
	strings.write_string(sb,"  \"effects\": [")
	for &e,i in d.sets {
		if i != 0 { strings.write_string(sb,",") }
		fmt.sbprintf(sb,`{{"id":%d,"part_group_id":%d,"name":%q,"bumps":%t,"enabled":%t,"all":%t,"count":%d,"radius":%.9f,"width":%.9f,"length":%.9f,"notch":%t,"crush":%t,"rib_radius":%.9f,"distance":%.9f,"side":"%v"}}`,e.id,e.group,effect_name(&e),e.bump,e.enabled,e.automatic,e.count,e.radius,e.width,e.length,e.notch,e.crush,e.rib_radius,e.distance,e.side)
	}
	strings.write_string(sb,"],\n")
}

effect_script :: proc(app: ^App_State,t: []string) -> bool {
	if len(t) < 2 { return false }
	if t[0] == "add_effect" {
		if t[1] != "slot_rounding" && t[1] != "tab_bumps" && t[1]!="notch_bumps" { return false }
		return app_execute_command(app,Cmd_Effect{action=t[1]=="notch_bumps" ? .Notch_Bumps : t[1]=="tab_bumps" ? .Bumps : .Round})
	}
	id,ok := strconv.parse_int(t[1])
	if !ok || id < 0 || id > int(max(u32)) { return false }
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	if t[0] == "expect_effect_count" { return len(d.sets) == id }
	if t[0] == "expect_effect_total" {
		if len(t) != 3 { return false }
		total := 0
		for item in d.sets { if effect_kind(item)==(t[2]=="notch_bumps" ? 2 : t[2]=="tab_bumps" ? 1 : 0) { total += int(item.count) } }
		if total != id { log_msg(.Error,"Expected %d targets, got %d",id,total) }
		return total == id
	}
	e := effect_find(&d,u32(id))
	if e == nil { return false }
	c := Cmd_Effect{id=e.id,value=e^,action=.Edit}
	switch t[0] {
	case "expect_effect_targets":
		if len(t) != 3 { return false }
		n,valid := strconv.parse_int(t[2])
		if n != int(e.count) { log_msg(.Error,"Effect %d: expected %d targets, got %d",id,n,e.count) }
		return valid && n == int(e.count)
	case "effect_style":
		if len(t)!=3 || (t[2]!="crush" && t[2]!="outside") { return false }
		c.action,c.value.crush = .Style,t[2]=="crush"
	case "effect_sides":
		if len(t)!=3 { return false }
		c.action = .Sides
		switch t[2] {
		case "both": c.value.side = .Both
		case "left": c.value.side = .Left
		case "right": c.value.side = .Right
		case: return false
		}
	case "effect_rib_params":
		if !e.crush || len(t)!=4 { return false }
		c.expressions = {t[2],t[3],""}
	case "effect_radius","effect_bump_params":
		if e.crush { return false }
		if e.bump != (t[0]=="effect_bump_params") || len(t) != (e.bump ? 5 : 3) { return false }
		if e.bump {
			c.expressions = {t[4],t[2],t[3]}
		} else {
			c.field,c.expressions[0] = 2,t[2]
		}
		for expr in c.expressions[:e.bump ? 3 : 1] { if expr == "" { return false } }
	case "effect_name":
		c.field = 1
		if len(t) < 3 { return false }
		name := strings.trim(strings.join(t[2:]," ",context.temp_allocator),"\"")
		if len(name)==0 || len(name)>len(e.name) { return false }
		effect_set_name(&c.value,name)
	case "effect_toggle": c.action = .Toggle
	case "effect_delete": c.action = .Delete
	case "effect_clear": c.action = .Clear
	case "effect_all": c.action = .All
	case "effect_reset": c.action = .Reset
	case "effect_add_selected": c.action = .Add_Selected
	case "effect_remove_selected": c.action = .Remove_Selected
	case "effect_exclude","effect_include":
		if len(t) != 3 { return false }
		n,valid := strconv.parse_int(t[2])
		if !valid || n < 1 { return false }
		for corner in d.corners {
			if corner.key.group != e.group || u32(abs(corner.flank)) != effect_kind(e^) { continue }
			n -= 1
			if n == 0 {
				return app_execute_command(app,Cmd_Effect{id=e.id,action=.Pick,key=corner.key,remove=t[0]=="effect_exclude"})
			}
		}
		return false
	}
	return app_execute_command(app,c)
}

@(test)
rounded_tab_ribs_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)
	pp := &vs.proj_pool
	points := [?]Vec2_f64{{0,0},{10,0},{10,2},{7,2},{7,6},{6,7},{4,7},{3,6},{3,2},{0,2}}
	segs: [len(points)]Packed_Proj_Seg
	for &g,i in segs { g.p0,g.p1 = points[i],points[(i+1)%len(points)] }
	segs[4] = effect_arc(points[4],points[5],{6,6})
	segs[6] = effect_arc(points[6],points[7],{4,6})
	segs[5].is_tab = 3
	id := proj_pool_intern_packed(pp,1,{},{max={10,7}},{{is_outer=1,seg_count=len(points)}},segs[:],nil,nil)
	append(&vs.items,Flat_Item{id=1,kind=.Part,proj_id=id})
	d := effect_read(&vs,0)
	effect_collect(&vs,&d)
	if !testing.expect(t,len(d.corners)==2) { return }
	for &c in d.corners { c.owner = 1 }
	append(&d.sets,Effect{id=1,bump=true,enabled=true,crush=true,rib_radius=0.15,distance=1.5})
	for side in ([3]Bump_Side{.Both,.Left,.Right}) {
		d.sets[0].side = side
		result,ok := effect_project(pp,proj_pool_slot(pp,id),d.corners[:],&d)
		if !testing.expect(t,ok && result!=id) { return }
		lp := pp.loops[pp.loop_start[proj_pool_slot(pp,result)]]
		out := pp.segs[lp.seg_start:][:lp.seg_count]
		ribs,tips := 0,0
		for g,i in out {
			testing.expect(t,g.p1==out[(i+1)%len(out)].p0)
			if g.kind!=1 { continue }
			if g.radius==1 { tips += 1; continue }
			testing.expect(t,abs(g.radius-0.15)<1e-8 && g.is_ccw==1)
			testing.expect(t,g.center.y==4.5 && (g.center.x==3 || g.center.x==7))
			ribs += 1
		}
		testing.expect(t,tips==2 && ribs==(side==.Both ? 2 : 1))
	}
}

@(test)
effect_geometry_test :: proc(t: ^testing.T) {
	e := Effect{radius=0.5}
	s := effect_span({0,3},{0,0},{5,0},0,&e)
	testing.expect(t,s.n == 1 && s.segs[0].center == Vec2_f64{0.5,0.5})
	e = {bump=true,width=0.15,length=1.2,radius=0.1}
	for dir in ([2]i32{1,-1}) {
		sharp := e
		sharp.radius = 0
		raw := effect_span({0,3},{0,0},{5,0},dir,&sharp)
		b := effect_span({0,3},{0,0},{5,0},dir,&e)
		testing.expect(t,raw.n==1 && b.n==2)
		apex,foot := Vec2_f64{0,-e.width},Vec2_f64{e.length,0}
		arc,line := b.segs[0],b.segs[1]
		if dir < 0 {
			apex,foot = Vec2_f64{0,e.length},Vec2_f64{-e.width,0}
			arc,line = line,arc
		}
		testing.expect(t,raw.segs[0].p0==apex && raw.segs[0].p1==foot)
		testing.expect(t,arc.kind!=0 && line.kind==0 && b.segs[0].p1==b.segs[1].p0)
		testing.expect(t,abs(arc.radius-e.radius)<1e-10)
		testing.expect(t,abs(draw_dot(arc.center-b.segs[0].p1,line.p1-line.p0))<1e-10)
		testing.expect(t,abs(draw_cross(foot-apex,line.p1-line.p0))<1e-10)
	}
}

effect_refresh :: proc(app: ^App_State) -> bool {
	vs := &app.vector_space
	if vs.effect_id == 0 { return false }
	before := vs.effect_id
	d := effect_read(vs,before)
	live := make(map[u32]bool,context.temp_allocator)
	for &it in vs.items { if it.kind == .Part { live[component_key(&it)] = true } }
	n := 0
	for e in d.sets {
		if live[e.group] { d.sets[n] = e; n += 1 }
	}
	resize(&d.sets,n)
	effect_restore_sources(vs)
	effect_collect(vs,&d)
	_ = effect_evaluate(vs,&d,recover_fit=true,app=app)
	return before != vs.effect_id
}

effect_valid :: proc(e: ^Effect) -> bool {
	if !(e.radius >= 0 && e.radius < 1e6) { return false }
	if !e.bump { return !e.notch && !e.crush }
	if e.crush { return e.rib_radius>0 && e.rib_radius<1e6 && e.distance>e.rib_radius && e.distance<1e6 }
	if !(e.width > 0 && e.width < 1e6 && e.length > 0 && e.length < 1e6) { return false }
	diagonal := math.sqrt(e.width*e.width+e.length*e.length)
	return e.radius*(diagonal+e.width) < e.length*diagonal
}

effect_world :: proc(vs: ^Vector_Space_State,c: Effect_Corner,i: int) -> Vec2_f64 {
	it := &vs.items[i]
	pos,rot := flat_item_world_pose(vs,it)
	b,_ := proj_pool_bbox(&vs.proj_pool,it.proj_id)
	return flat_map_point_sheet_mm(pos,rot,b,c.key.point)
}

effect_apply_edit :: proc(d: ^Effects,g: Effect_Group,cmd: Cmd_Effect) -> bool {
	for i in g.members {
		e := &d.sets[i]
		v := cmd.value
		if effect_kind(e^) != effect_kind(v) { return false }
		if cmd.field == 0 || cmd.field == 1 {
			if v.n > 0 { effect_set_name(e,effect_name(&v)) }
		}
		params := [3]^f64{&e.radius,&e.width,&e.length}
		if e.crush { params = {&e.rib_radius,&e.distance,nil} }
		for dst,k in params {
			if dst==nil { continue }
			if cmd.field != 0 && cmd.field != k+2 { continue }
			if expr := cmd.expressions[k]; expr != "" {
				n,ok := parse_length_mm(expr,dst^)
				if !ok || math.is_nan(n) || math.is_inf(n) { return false }
				dst^ = n
			} else if cmd.delta != 0 {
				dst^ += cmd.delta
			} else {
				dst^ = effect_values(v)[k]
			}
		}
		if !effect_valid(e) { return false }
	}
	return true
}

effect_execute :: proc(app: ^App_State,cmd: Cmd_Effect) -> bool {
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	adding := cmd.action == .Round || cmd.action == .Bumps || cmd.action==.Notch_Bumps
	if adding {
		_,parts := effect_groups(app,&d)
		if len(parts) == 0 { app_set_status(app,"Select arranged parts to add an effect"); return false }
		if vs.effect_id == 0 { effect_collect(vs,&d) }
		bump := cmd.action != .Round
		notch := cmd.action == .Notch_Bumps
		auto := make(map[u32]bool,context.temp_allocator)
		next := u32(1)
		for e in d.sets {
			next = max(next,e.id+1)
			if e.bump == bump && e.notch==notch && e.automatic { auto[e.group] = true }
		}
		first := next
		added := make([]int,len(parts),context.temp_allocator)
		for key,i in parts {
			added[i] = len(d.sets)
			e := Effect{id=next,group=key,enabled=true,automatic=!auto[key],bump=bump,notch=notch,crush=notch,rib_radius=0.15,distance=1.5,radius=0.5}
			if bump {
				e.width,e.length,e.radius = 0.15,1.2,0.1
				effect_set_name(&e,effect_default_name(e))
			} else { effect_set_name(&e,"Slot rounding") }
			v := cmd.value
			if v.n > 0 { effect_set_name(&e,effect_name(&v)) }
			append(&d.sets,e)
			next += 1
		}
		if !effect_evaluate(vs,&d,edits=added,recover_fit=true,app=app) { return false }
		app.fx = {id=first}
		if d.skipped>0 { app_set_status(app,"Skipped %d bumps that do not fit",d.skipped) }
		return true
	}
	g := effect_group(app,&d,cmd.id)
	if len(g.members) == 0 { app_set_status(app,"Select the part that owns this effect"); return false }
	e := d.sets[g.first]
	owners := make(map[u32]u32,context.temp_allocator)
	for i in g.members { owners[d.sets[i].group] = d.sets[i].id }
	switch cmd.action {
	case .Round,.Bumps,.Notch_Bumps: unreachable()
	case .Style,.Sides:
		if !e.bump { return false }
		for i in g.members {
			if cmd.action==.Style { d.sets[i].crush = cmd.value.crush } else { d.sets[i].side = cmd.value.side }
		}
	case .Edit:
		if !effect_apply_edit(&d,g,cmd) {
			app_set_status(app,"Check width, length and rounding radius")
			return false
		}
	case .Toggle:
		for i in g.members { d.sets[i].enabled = g.mixed[0] || !e.enabled }
	case .Delete:
		n := 0
		for item in d.sets {
			if owners[item.group] == item.id { continue }
			d.sets[n] = item
			n += 1
		}
		resize(&d.sets,n)
	case .All,.Clear,.Add_Selected,.Remove_Selected,.Pick,.Box,.Reset:
		instances: map[u32][dynamic]int
		if cmd.action==.Box { instances = effect_instances(app) }
		if cmd.action == .All {
			for &item in d.sets {
				if id := owners[item.group]; id != 0 && effect_kind(item) == effect_kind(e) { item.automatic = item.id == id }
			}
		}
		if cmd.action == .Clear { for i in g.members { d.sets[i].automatic = false } }
		for &c in d.corners {
			id := owners[c.key.group]
			if id == 0 || effect_kind(e) != u32(abs(c.flank)) { continue }
			remove := cmd.remove
			#partial switch cmd.action {
			case .Clear:
				if c.owner == id { c.owner,c.excluded = 0,false }
				continue
			case .Reset:
				if c.owner == id { c.excluded = false }
				continue
			case .Add_Selected,.Remove_Selected: remove = cmd.action == .Remove_Selected
			case .Pick:
				if cmd.key != c.key { continue }
			case .Box:
				hit := false
				for idx in instances[c.key.group] {
					p := effect_world(vs,c,idx)
					if p.x>=cmd.box.min.x && p.y>=cmd.box.min.y && p.x<=cmd.box.max.x && p.y<=cmd.box.max.y { hit = true; break }
				}
				if !hit { continue }
			}
			if remove {
				if c.owner == id {
					c.excluded = effect_find(&d,id).automatic
					if !c.excluded { c.owner = 0 }
				}
			} else { c.owner,c.excluded = id,false }
		}
	}
	edits := g.members[:]
	if cmd.action == .Delete { edits = nil }
	if !effect_evaluate(vs,&d,edits=edits) {
		app_set_status(app,"Effect does not fit the source edges")
		return false
	}
	if cmd.action == .Delete { app.fx = {} }
	if app.fx.id == cmd.id && (cmd.action == .All || cmd.action == .Clear) { app.fx.remove = cmd.action == .All }
	if d.skipped>0 { app_set_status(app,"Skipped %d bumps that do not fit",d.skipped) }
	else { app_set_status(app,"Effect updated on %d component(s)",len(g.members)) }
	return true
}

effect_input_command :: proc(app: ^App_State,e: ^Effect) -> (Cmd_Effect,bool) {
	fx := &app.fx
	cmd := Cmd_Effect{action=.Edit,id=e.id,value=e^,field=max(fx.field,fx.scrub)}
	if fx.scrub != 0 {
		cmd.delta = fx.delta
		return cmd,fx.delta != 0
	}
	s := ui_text_input_str(&fx.input)
	if len(s) == 0 || fx.field == 0 { return {},false }
	if fx.field == 1 {
		if len(s) > len(e.name) { return {},false }
		effect_set_name(&cmd.value,s)
	} else {
		cmd.expressions[fx.field-2] = s
	}
	return cmd,true
}

effect_commit_input :: proc(app: ^App_State) {
	d := effect_read(&app.vector_space,app.vector_space.effect_id)
	if e := effect_find(&d,app.fx.id); e != nil {
		if cmd,ok := effect_input_command(app,e); ok {
			app_push_command(app,cmd)
		} else { app_set_status(app,"Invalid effect value") }
	}
	app.fx.field,app.fx.scrub = 0,0
}

// The preview borrows immutable source arrays and appends a temporary suffix.
// No preview IDs escape the draw, enter history, or get exported.
effect_preview :: proc(app: ^App_State,vr: Rect,dl: ^Vector_2D_Draw_List) -> bool {
	if app.async_save.in_flight || app.export_job.in_flight || app.async_load.in_flight { return false }
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	e := effect_find(&d,app.fx.id)
	if e == nil { return false }
	g := effect_group(app,&d,e.id)
	cmd,valid := effect_input_command(app,e)
	if !valid || len(g.members) == 0 || !effect_apply_edit(&d,g,cmd) { return false }
	items,rev := vs.items,vs.revision
	vs.items = make([dynamic]Flat_Item,len(items),context.temp_allocator)
	copy(vs.items[:],items[:])
	pp := &vs.proj_pool
	n,l,s,p,m,next := len(pp.ids),len(pp.loops),len(pp.segs),len(pp.pts_x),len(pp.id_to_slot),pp.next_id
	defer {
		vs.items,vs.revision = items,rev
		resize(&pp.ids,n)
		resize(&pp.hashes,n)
		resize(&pp.face_ids,n)
		resize(&pp.bases,n)
		resize(&pp.bboxes,n)
		resize(&pp.loop_start,n)
		resize(&pp.loop_count,n)
		resize(&pp.loops,l)
		resize(&pp.segs,s)
		resize(&pp.pts_x,p)
		resize(&pp.pts_y,p)
		resize(&pp.id_to_slot,m)
		pp.next_id = next
		app.vector_cache.key = {}
		app.vector_cache.pick_items = nil
	}
	if !effect_evaluate(vs,&d,true,g.members[:]) { return false }
	app.vector_cache.key = {}
	app.vector_cache.pick_items = nil
	app_emit_vector_space_geometry(app,vr,dl)
	draw_canvas(app,vr)
	return true
}

effect_pick :: proc(app: ^App_State,vr: Rect,a,b: Vec2,box,ctrl: bool) {
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	e := effect_find(&d,app.fx.id)
	if e == nil { return }
	group := effect_group(app,&d,e.id)
	owners := make(map[u32]u32,context.temp_allocator)
	for i in group.members { owners[d.sets[i].group] = d.sets[i].id }
	cmd := Cmd_Effect{id=e.id,remove=ctrl || app.fx.remove}
	if box {
		p,q := vector_screen_to_mm(vs,vr,a),vector_screen_to_mm(vs,vr,b)
		cmd.action = .Box
		cmd.box = {min={min(p.x,q.x),min(p.y,q.y)},max={max(p.x,q.x),max(p.y,q.y)}}
	} else {
		cmd.action = .Pick
		best := f32(10)
		instances := effect_instances(app)
		for c in d.corners {
			if owners[c.key.group] == 0 || u32(abs(c.flank)) != effect_kind(e^) { continue }
			for idx in instances[c.key.group] {
				delta := vector_mm_to_screen(vs,vr,effect_world(vs,c,idx))-b
				dist := math.sqrt(delta.x*delta.x+delta.y*delta.y)
				if dist >= best { continue }
				best,cmd.key = dist,c.key
				cmd.remove = ctrl || (c.owner == owners[c.key.group] && !c.excluded)
			}
		}
		if best == 10 { return }
	}
	app_push_command(app,cmd)
}

effect_markers :: proc(app: ^App_State,vr: Rect,dl: ^Vector_2D_Draw_List) {
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	e := effect_find(&d,app.fx.id)
	if e == nil { return }
	group := effect_group(app,&d,e.id)
	owners := make(map[u32]u32,context.temp_allocator)
	for i in group.members { owners[d.sets[i].group] = d.sets[i].id }
	instances := effect_instances(app)
	for c in d.corners {
		if owners[c.key.group] == 0 { continue }
		if u32(abs(c.flank)) != effect_kind(e^) || (!app.fx.picking && app.fx.hover != c.key) { continue }
		for idx in instances[c.key.group] {
			p := vector_mm_to_screen(vs,vr,effect_world(vs,c,idx))
			if !rect_contains(vr,p) { continue }
			col := pack_rgba8(80,216,238,255)
			if c.excluded || c.owner != owners[c.key.group] { col = pack_rgba8(255,166,61,255) }
			r := f32(4)
			mouse := app.ui.input.mouse_pos-p
			if app.fx.hover == c.key || mouse.x*mouse.x+mouse.y*mouse.y < 100 {
				col,r = pack_rgba8(255,255,255,255),7
			}
			v := [4]Vec2{{-r,0},{0,-r},{r,0},{0,r}}
			for a,i in v { _ = vec2d_push_line(dl,p+a,p+v[(i+1)%4],col,0,0) }
		}
	}
}

effect_inspector :: proc(app: ^App_State,panel: u32,sc: ^UI_Box) -> bool {
	ui,fx,vs := &app.ui,&app.fx,&app.vector_space
	if !app_has_selected_flat_part(app) && app_selected_part_count(app)==0 { fx^ = {}; return false }
	d := effect_read(vs,vs.effect_id)
	groups,parts := effect_groups(app,&d)
	if len(groups)==0 { fx^ = {}; return false }
	inside := rect_contains(sc.rect,ui.input.mouse_pos)
	muted,fg := ui_theme_color(ui,.Text_Muted),ui_theme_color(ui,.Text)
	row :: proc(ui: ^UI_State,panel,id: u32,tag: string) -> ^UI_Box {
		b := ui_make_box(ui,fmt.tprintf("###fx_row_%d_%d_%s",panel,id,tag),{.Clip})
		b.pref_size = {ui_pct(1,0),ui_em(ui,1.8,1)}
		b.child_layout_axis = .X
		b.gap = 4
		ui_push_parent(ui,b)
		return b
	}
	ui_divider(ui,fmt.tprintf("###insp_fx_div_%d",panel))
	ui_section_header(ui,fmt.tprintf("insp_fx_hdr_%d",panel),"EFFECTS",fmt.tprintf("%d",len(groups)))
	// Resolve the previous selection before processing this frame's clicks.
	if fx.id != 0 {
		active: u32
		for g in groups {
			for i in g.members {
				if fx.id == d.sets[i].id { active = d.sets[g.first].id; break }
			}
			if active != 0 { break }
		}
		if active == 0 { fx^ = {} } else { fx.id = active }
	}
	scroll := false
	for g in groups {
		e := &d.sets[g.first]
		id := e.id
		open := fx.id == id
		header := row(ui,panel,id,"set")
		header.flags += {.Draw_Background}
		header.bg_color = ui_theme_color(ui,.Toolbar)
		header.pref_size[1] = ui_em(ui,1.6,1)
		header.gap = 2
		header.padding = {3,math.round(ui.font_size*0.2)}
		arrow := ui_mini_icon_button(ui,fmt.tprintf("###fx_fold_%d_%d",panel,id),open ? .Chevron_Down : .Chevron_Right,fg)
		check := ui_make_box(ui,fmt.tprintf("###fx_enable_%d_%d",panel,id),{.Clickable,.Draw_Icon,.Draw_Background,.Draw_Border,.Draw_Hot_Effects})
		check.pref_size = {ui_em(ui,1.2,1),ui_pct(1,1)}
		check.icon = g.mixed[0] ? .Minus : e.enabled ? .Check : .None
		check.icon_size = math.round(ui.font_size*0.87)
		check.bg_color = e.enabled || g.mixed[0] ? ui_theme_color(ui,.Selected) : ui_theme_color(ui,.Button)
		check.border_color,check.border_px = ui_theme_color(ui,.Border),1
		check.hover_cursor = .Hand
		if ui_signal_from_box(ui,check).clicked && inside { app_push_command(app,Cmd_Effect{action=.Toggle,id=id}) }
		name := g.mixed[1] ? effect_default_name(e^) : effect_name(e)
		title := ui_make_box(ui,fmt.tprintf("%s###fx_title_%d_%d",name,panel,id),{.Clickable,.Draw_Text,.Clip,.Draw_Hot_Effects})
		title.pref_size = {ui_fill(),ui_pct(1,1)}
		title.padding.x = 4
		title.text_color = e.enabled || g.mixed[0] ? fg : muted
		title.hover_cursor = .Hand
		if (ui_signal_from_box(ui,title).clicked || arrow.clicked) && inside { fx^ = {id=open ? 0 : id} }
		count := len(parts)>1 ? fmt.tprintf("%d/%d",len(g.members),len(parts)) : fmt.tprintf("%d",g.count)
		badge := ui_make_box(ui,fmt.tprintf("%s###fx_count_%d_%d",count,panel,id),{.Draw_Text})
		badge.pref_size = {ui_text_dim(0,1),ui_pct(1,1)}
		badge.text_color = len(g.members)<len(parts) ? ui_theme_color(ui,.Diff_Modified) : muted
		ui_pop_parent(ui)
		if !open { continue }
		body := ui_make_box(ui,fmt.tprintf("###fx_body_%d_%d",panel,id),{})
		body.pref_size = {ui_pct(1,0),ui_children_sum(1)}
		body.child_layout_axis = .Y
		body.padding,body.gap = {7,6},4
		ui_push_parent(ui,body)
		if len(parts)>1 {
			_ = ui_label(ui,fmt.tprintf("%d/%d components  /  %d corners###fx_info_%d_%d",len(g.members),len(parts),g.count,panel,id),true,1.4)
		}
		labels := [4]string{"Name","Radius","Width","Length"}
		values := effect_values(e^)
		if e.bump {
			_ = row(ui,panel,id,"type")
			for label,k in ([2]string{"Outside","Crush rib"}) {
				sig := ui_button(ui,fmt.tprintf("%s###fx_type_%d_%d_%d",label,panel,id,k),0,!g.mixed[6] && e.crush==(k==1))
				sig.box.pref_size[0] = ui_pct(0.5,0)
				if sig.clicked && inside && (g.mixed[6] || e.crush!=(k==1)) {
					app_push_command(app,Cmd_Effect{action=.Style,id=id,value={crush=k==1}})
				}
			}
			ui_pop_parent(ui)
			_ = row(ui,panel,id,"sides")
			for label,k in ([3]string{"Both","Left","Right"}) {
				sig := ui_button(ui,fmt.tprintf("%s###fx_sides_%d_%d_%d",label,panel,id,k),0,!g.mixed[7] && e.side==Bump_Side(k))
				sig.box.pref_size[0] = ui_pct(1.0/3,0)
				if sig.clicked && inside && (g.mixed[7] || e.side!=Bump_Side(k)) {
					app_push_command(app,Cmd_Effect{action=.Sides,id=id,value={side=Bump_Side(k)}})
				}
			}
			ui_pop_parent(ui)
			if e.crush { labels[2] = "Distance" }
		}
		for field in 1..=4 {
			if (field>2 && !e.bump) || (field>3 && e.crush) || (field>1 && g.mixed[6]) { break }
			label := labels[field-1]
			if field == 2 && e.bump && !e.crush { label = "Rounding" }
			_ = row(ui,panel,id,label)
			key := ui_make_box(ui,fmt.tprintf("%s###fx_label_%d_%d_%d",label,panel,id,field),{.Draw_Text,.Clickable,.Clip})
			key.pref_size = {ui_pct(0.36,1),ui_pct(1,1)}
			key.text_color = muted
			key.hover_cursor = field==1 ? .IBeam : .Size_WE
			if fx.field == field {
				box := ui_text_input_box(ui,fmt.tprintf("fx_edit_%d_%d_%d",panel,id,field),&fx.input,"","","",true,ui_em(ui,1.8,1))
				box.pref_size[0] = ui_fill()
				fx.rect = box.rect
				ui_pop_parent(ui)
				continue
			}
			value := effect_name(e)
			if field != 1 { value = fmt.tprintf("%g",values[field-2]) }
			display := g.mixed[field] ? "Mixed" : value
			box := ui_make_box(ui,fmt.tprintf("%s###fx_prop_%d_%d_%d",display,panel,id,field),{.Clickable,.Draw_Text,.Draw_Background,.Draw_Hot_Effects,.Clip})
			box.pref_size = {ui_fill(),ui_pct(1,1)}
			box.padding.x = 5
			box.bg_color,box.hot_bg_color = 0,ui_theme_color(ui,.Button_Hot)
			box.text_color = g.mixed[field] ? ui_theme_color(ui,.Diff_Modified) : fg
			box.hover_cursor = key.hover_cursor
			if field != 1 {
				unit := ui_make_box(ui,fmt.tprintf("mm###fx_unit_%d_%d_%d",panel,id,field),{.Draw_Text})
				unit.pref_size = {ui_text_dim(0,1),ui_pct(1,1)}
				unit.text_color = muted
			}
			sig := ui_signal_from_box(ui,box)
			k := ui_signal_from_box(ui,key)
			if k.dragging || k.released || k.pressed { sig = k }
			dx := ui.input.mouse_pos.x-ui.drag_start_pos.x
			if field > 1 && (sig.dragging || sig.released) && math.abs(dx) >= 3 {
				fx.scrub,fx.delta = field,f64(math.round(dx))*0.01
				box.label = g.mixed[field] ? fmt.tprintf("%+.2f",fx.delta) : fmt.tprintf("%.3f",values[field-2]+fx.delta)
				if sig.released { effect_commit_input(app) }
			} else if sig.clicked && inside {
				app.inspector_edit.field = .None
				fx.field,fx.rect,fx.picking = field,box.rect,false
					seed := g.mixed[field] ? "" : value
					if field > 1 && len(g.members) > 1 { seed = "$" }
					ui_text_input_set(&fx.input,seed)
				fx.input.mark,fx.input.cursor = 0,fx.input.len
			}
			ui_pop_parent(ui)
		}
		if g.mixed[5] {
			_ = ui_label(ui,fmt.tprintf("Mixed assignments###fx_mixed_%d",panel),true,1.4)
		} else {
			owned := make(map[u32]bool,context.temp_allocator)
			for i in g.members { owned[d.sets[i].id] = true }
			corners := make([dynamic]Effect_Corner,context.temp_allocator)
			for item in d.corners {
				if !owned[item.owner] || item.excluded != e.automatic { continue }
				c := item
				c.owner = id
				append(&corners,c)
			}
			scroll = inspector_slot_list(app,panel,sc,e,corners[:])
		}
		ui_pop_parent(ui)
	}
	return scroll
}

@(test)
effect_legacy_ownership_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="tab_slots"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=4}))
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Round}))
	testing.expect(t,effect_script(&app,{"effect_exclude","1","1"}))
	d := effect_read(vs,vs.effect_id)
	// Reproduce the zero-filled reserved field in a shared effect snapshot.
	d.sets[0].group = 0
	for &c in d.corners {
		for &it in vs.items {
			if it.kind==.Part && component_key(&it)==c.key.group { c.key.group = it.id; break }
		}
	}
	effect_save(vs,&d)
	blob := str_pool_get(&vs.str_pool,vs.effect_id)
	legacy := str_pool_intern(&vs.str_pool,fmt.tprintf("PFX1%s%s",blob[4:104],blob[16+size_of(Effect):]))
	vs.effect_id = legacy
	d = effect_read(vs,legacy)
	testing.expect(t,len(d.sets)==2 && effect_verify(vs))
	for e in d.sets {
		if e.group == component_key(&vs.items[3]) {
			testing.expect(t,e.count==3)
			testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Toggle,id=e.id}))
		}
	}
	d = effect_read(vs,vs.effect_id)
	for e in d.sets { testing.expect(t,e.enabled == (e.group!=component_key(&vs.items[3]))) }
	testing.expect(t,vs.effect_id != legacy && effect_verify(vs))
}

@(test)
effect_component_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="tab_slots"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=4}))
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Round}))
	testing.expect(t,effect_script(&app,{"effect_exclude","1","1"}))
	original := vs.items[3].proj_id
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	d := effect_read(vs,vs.effect_id)
	if len(d.sets)!=1 { testing.expect(t,false); return }
	testing.expect(t,d.sets[0].group==component_key(&vs.items[3]) && d.sets[0].count==3)
	clone := vs.items[len(vs.items)-1].id
	testing.expect(t,effect_script(&app,{"effect_radius","1","0.6"}))
	testing.expect(t,vs.items[3].proj_id!=original && vs.items[3].proj_id==vs.items[len(vs.items)-1].proj_id)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=4,additive=true}))
	d = effect_read(vs,vs.effect_id)
	groups,parts := effect_groups(&app,&d)
	testing.expect(t,len(parts)==1 && len(groups)==1 && groups[0].count==3)
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Edit,id=1,value=d.sets[0],field=2,delta=0.1}))
	d = effect_read(vs,vs.effect_id)
	testing.expect(t,abs(d.sets[0].radius-0.7)<1e-8)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=4}))
	testing.expect(t,app_execute_command(&app,Cmd_Delete_Selected_Flats{}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=clone}))
	testing.expect(t,effect_script(&app,{"effect_radius","1","0.5"}))
	testing.expect(t,vs.items[len(vs.items)-1].proj_id==original && effect_verify(vs))
	// A different component still supports mixed properties and batch edits.
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=3}))
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Round}))
	d = effect_read(vs,vs.effect_id)
	v := d.sets[1]
	effect_set_name(&v,"Copy")
	v.radius = 0.7
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Edit,id=2,value=v}))
	testing.expect(t,vs.items[len(vs.items)-1].proj_id == original)
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Toggle,id=2}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=clone,additive=true}))
	d = effect_read(vs,vs.effect_id)
	g := effect_group(&app,&d,1)
	testing.expect(t,len(g.members)==2 && g.mixed[0] && g.mixed[1] && g.mixed[2])
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Toggle,id=1}))
	before := vs.effect_id
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Edit,id=1,value=v,field=2,delta=0.1}))
	d = effect_read(vs,vs.effect_id)
	testing.expect(t,d.sets[0].enabled && d.sets[1].enabled)
	testing.expect(t,math.abs(d.sets[0].radius-0.6)<1e-8 && math.abs(d.sets[1].radius-0.8)<1e-8)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,vs.effect_id==before)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=clone}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=3,additive=true}))
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Edit,id=1,value=v,field=2}))
	d = effect_read(vs,vs.effect_id)
	testing.expect(t,d.sets[0].radius==0.7 && d.sets[1].radius==0.7)
	testing.expect(t,effect_name(&d.sets[0])=="Slot rounding" && effect_name(&d.sets[1])=="Copy")
	before = vs.effect_id
	testing.expect(t,!app_execute_command(&app,Cmd_Effect{action=.Edit,id=1,value=v,field=2,delta= -1}))
	testing.expect(t,vs.effect_id==before && effect_verify(vs))
}

@(test)
effect_inspector_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="tab_slots"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[3].id}))
	source := vs.items[3].proj_id
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Round}))
	input := UI_Input{viewport_w=1440,viewport_h=900,dt=0.016}
	app_gui_frame(&app,input)
	find :: proc(b: ^UI_Box,label: string) -> ^UI_Box {
		if strings.has_prefix(b.label,label) { return b }
		for child := b.first; child != nil; child = child.next {
			if hit := find(child,label); hit != nil { return hit }
		}
		return nil
	}
	click :: proc(app: ^App_State,at: Vec2) {
		ev := UI_Input{viewport_w=1440,viewport_h=900,dt=0.016,mouse_pos=at,mouse_left=true,mouse_left_dn=true}
		app_gui_frame(app,ev)
		ev.mouse_left,ev.mouse_left_dn,ev.mouse_left_up = false,false,true
		app_gui_frame(app,ev)
	}
	title := find(app.ui.root,"Slot rounding")
	if title == nil { testing.expect(t,false,"Missing effect title"); return }
	at := Vec2{title.rect.x0+8,title.rect.y0+6}
	click(&app,at)
	app_gui_frame(&app,input)
	testing.expect(t,app.fx.id == 0 && find(app.ui.root,"Radius") == nil)
	click(&app,at)
	app_gui_frame(&app,input)
	testing.expect(t,app.fx.id == 1)
	radius := find(app.ui.root,"Radius")
	if radius == nil { testing.expect(t,false,"Missing effect radius"); return }
	click(&app,{radius.rect.x0+8,radius.rect.y0+6})
	testing.expect_value(t,app.fx.field,2)
	undo,proj,pool := app.undo_cursor,vs.items[3].proj_id,len(vs.proj_pool.ids)
	ui_text_input_set(&app.fx.input,"0.75")
	app_gui_frame(&app,input)
	testing.expect(t,app.undo_cursor == undo && vs.items[3].proj_id == proj && len(vs.proj_pool.ids) == pool)
	effect_commit_input(&app)
	_ = app_drain_commands(&app)
	testing.expect(t,app.undo_cursor == undo+1 && vs.items[3].proj_id != proj)
	app_gui_frame(&app,input)
	field := find(app.ui.root,"Excluded corners")
	if field == nil { testing.expect(t,false,"Missing exclusion field"); return }
	slots := find(app.ui.root,"Slots (")
	if slots == nil { testing.expect(t,false,"Missing slots field"); return }
	initial := rect_height(slots.parent.rect)
	testing.expect(t,app_execute_command(&app,Cmd_Resize_Part_List{height_em=5,field_id=1}))
	app_gui_frame(&app,input)
	testing.expect(t,rect_height(slots.parent.rect)==initial && rect_height(field.parent.rect)>initial)
	testing.expect(t,app_execute_command(&app,Cmd_Resize_Part_List{height_em=2,field_id=1}))
	app_gui_frame(&app,input)
	click(&app,{field.rect.x0+8,field.rect.y0+6})
	testing.expect(t,app.fx.picking)
	d := effect_read(vs,vs.effect_id)
	if len(d.corners) != 6 { testing.expect(t,false,"Expected four slot and two tab corners"); return }
	for c in d.corners {
		if c.flank != 0 { continue }
		p := effect_world(vs,c,3)
		vs.pan_mm = Vec2_f64{120,120}-p
		click(&app,vector_mm_to_screen(vs,app.ui.vector_rect,p))
		break
	}
	d = effect_read(vs,vs.effect_id)
	testing.expect_value(t,d.sets[0].count,u32(3))
	before := app.undo_cursor
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Box,id=1,remove=true,box={min={-1000,-1000},max={1000,1000}}}))
	testing.expect(t,app.undo_cursor == before+1 && vs.items[3].proj_id == source)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	d = effect_read(vs,vs.effect_id)
	testing.expect_value(t,d.sets[0].count,u32(3))
	bad := d.sets[0]
	bad.radius = 100
	testing.expect(t,!app_execute_command(&app,Cmd_Effect{action=.Edit,id=1,value=bad}))
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Delete,id=1}))
	testing.expect(t,vs.items[3].proj_id == source && vs.effect_id == 0)
}

effect_verify :: proc(vs: ^Vector_Space_State) -> bool {
	if vs.effect_id == 0 { return true }
	pp := &vs.proj_pool
	d := effect_read(vs,vs.effect_id)
	if len(d.sets) == 0 { return false }
	counts := make(map[u32]u32,context.temp_allocator)
	sources := make(map[u32]u32,context.temp_allocator)
	for link in d.links {
		if proj_pool_slot(pp,link.source) < 0 || proj_pool_slot(pp,link.result) < 0 { return false }
		sources[link.result] = link.source
	}
	items := make(map[u32]int,context.temp_allocator)
	for &it,i in vs.items {
		if it.kind==.Part { items[component_key(&it)] = i }
	}
	for c in d.corners {
		idx,found := items[c.key.group]
		if !found { return false }
		pid := vs.items[idx].proj_id
		if sources[pid] != 0 { pid = sources[pid] }
		slot := proj_pool_slot(pp,pid)
		if slot < 0 || c.key.loop >= pp.loop_count[slot] { return false }
		lp := pp.loops[pp.loop_start[slot]+c.key.loop]
		if c.segment >= lp.seg_count || pp.segs[lp.seg_start+c.segment].p0 != c.key.point { return false }
		if c.owner == 0 { continue }
		e := effect_find(&d,c.owner)
		if e == nil || e.group != c.key.group || effect_kind(e^) != u32(abs(c.flank)) { return false }
		if !c.excluded && (e.side==.Both || e.side==c.side) { counts[e.id] += 1 }
	}
	last := u32(0)
	for &e in d.sets {
		if e.group not_in items || e.id <= last || !effect_valid(&e) || e.count != counts[e.id] { return false }
		last = e.id
	}
	return true
}
