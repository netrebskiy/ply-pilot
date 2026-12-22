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
Joint_Filter :: enum u8 { All, Tabs, Slots, Notches }

BUMP_WIDTH :: 0.7
BUMP_LENGTH :: 1.5
BUMP_RADIUS :: 1.0
RIB_RADIUS :: 0.2

Effect :: struct {
	radius, width, length: f64,
	id, count: u32,
	name: [48]u8,
	n: u8,
	bump, enabled, automatic: bool,
	group: u32, // Legacy component key. Global sets have no owning component.
	rib_radius,distance: f64,
	notch,crush: bool,
	side: Bump_Side,
	filter: Joint_Filter,
	set_id: u32, // Zero keeps legacy effects and their target rules.
}
#assert(size_of(Effect) == 112)

effect_kind :: proc(e: Effect) -> u32 { return e.notch ? 2 : u32(e.bump) }
effect_default_name :: proc(e: Effect) -> string {
	if e.set_id!=0 { return fmt.tprintf("Joint feature set %d",e.set_id) }
	return e.notch ? "Notch bumps" : e.bump ? "Tab bumps" : "Slot rounding"
}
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
	segment, owner: u32, // Rounded flanks store TAB_REF | crown index.
	flank: i32, // -1 incoming, +1 outgoing, 0 slot, +/-2 notch
	excluded: bool,
	side: Bump_Side,
	manual, wrap: bool, // Pick-only candidate, last edge of the contour.
}

// A rounded crown owns both tangencies, one vertex before and two after it.
// Keep the same packed corner size for saved projects.
effect_vertex :: proc(c: Effect_Corner,n: int) -> int {
	if c.segment & TAB_REF==0 { return int(c.segment) }
	crown := int(c.segment & ~TAB_REF)
	if crown>=n { return n }
	return (crown+n+(c.flank<0 ? -1 : 2))%n
}

// Both ends of a sharp tip share its outgoing vertex index, including the seam.
// A slot is one target regardless of the number of corners in its loop.
Joint_Target :: struct { group, loop, edge: u32 }

effect_target :: proc(c: Effect_Corner) -> Joint_Target {
	edge := u32(0)
	if c.flank != 0 {
		edge = c.segment
		if c.flank < 0 && edge & TAB_REF==0 { edge = c.wrap ? 0 : edge+1 }
		edge |= abs(c.flank)==2 ? NOTCH_REF : TAB_REF
	}
	return {c.key.group,c.key.loop,edge}
}

effect_accepts :: proc(e: Effect,c: Effect_Corner) -> bool {
	if c.segment & TAB_REF!=0 && !e.crush { return false }
	if e.set_id!=0 {
		switch e.filter {
		case .All: return !e.bump || c.flank!=0
		case .Tabs: return abs(c.flank)==1
		case .Slots: return !e.bump && c.flank==0
		case .Notches: return abs(c.flank)==2
		}
	}
	return !c.manual && effect_kind(e)==u32(abs(c.flank))
}

// An explicit rib pick can add the other wall type to a global set.
// Bulk operations still obey the current filter.
effect_can_pick :: proc(e: Effect,c: Effect_Corner) -> bool {
	return effect_accepts(e,c) || e.set_id!=0 && e.crush && c.flank!=0
}

Effect_Link :: struct { result, source: u32 }
Effects :: struct {
	sets: [dynamic]Effect,
	corners: [dynamic]Effect_Corner,
	links: [dynamic]Effect_Link,
	skipped: int,
	skipped_slots: int,
	fit_issue: string,
}

Cmd_Effect :: struct {
	action: enum {New_Set, Filter, Type, Fill, Round, Bumps, Notch_Bumps, Style, Sides, Edit, Toggle, Delete, All, Clear, Add_Selected, Remove_Selected, Pick, Box, Reset},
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
	picking, visible: bool,
	pick_snapshot: u32,
	hover: Joint_Target,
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
	current := header[0]==0x33584650 || header[0]==0x34584650
	stride := current ? size_of(Effect) : 88
	if (!current && header[0] != 0x31584650 && header[0] != 0x32584650) || len(data) != 16+int(header[1])*stride+int(header[2])*size_of(Effect_Corner)+int(header[3])*size_of(Effect_Link) { return }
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
	if links_only || len(d.sets)==0 { return }
	// Early joint sets stored a member per component. Merge identical members
	// on read, keeping separate definitions where properties had diverged.
	for e in d.sets {
		if e.set_id!=0 && e.group!=0 {
			effect_upgrade_sets(&d)
			break
		}
	}
	if header[0]!=0x31584650 { return }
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

effect_upgrade_sets :: proc(d: ^Effects) {
	members := make(map[Effect]int,context.temp_allocator)
	redirect := make(map[u32]u32,context.temp_allocator)
	n := 0
	for item in d.sets {
		e := item
		if e.set_id!=0 && e.group!=0 {
			e.group = 0
			if e.bump { e.filter = .Notches }
			key := e
			key.id,key.count = 0,0
			if i,ok := members[key]; ok {
				d.sets[i].count += e.count
				redirect[e.id] = d.sets[i].id
				continue
			}
			members[key] = n
			e.set_id = e.id
		}
		d.sets[n] = e
		n += 1
	}
	resize(&d.sets,n)
	for &c in d.corners { if id := redirect[c.owner]; id!=0 { c.owner = id } }
}

effect_save :: proc(vs: ^Vector_Space_State,d: ^Effects) {
	if len(d.sets) == 0 { vs.effect_id = 0; return }
	// PFX4 keeps the PFX3 layout and measures tab ribs from the shoulder.
	header := [4]u32{0x34584650,u32(len(d.sets)),u32(len(d.corners)),u32(len(d.links))}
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
	return effect_link_sources(&d)
}

effect_link_sources :: proc(d: ^Effects) -> map[u32]u32 {
	if len(d.links)==0 { return nil }
	sources := make(map[u32]u32,len(d.links),context.temp_allocator)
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

// Manual picks are available on any arranged instance of a global set.
effect_instances :: proc(app: ^App_State,global_set: bool) -> (items: map[u32][dynamic]int) {
	items = make(map[u32][dynamic]int,context.temp_allocator)
	scope := global_set ? Slot_Scope.All : slot_scope(app)
	for &it,i in app.vector_space.items {
		if !slot_receiver(app,&it,scope) { continue }
		key := component_key(&it)
		if key not_in items { items[key] = make([dynamic]int,context.temp_allocator) }
		append(&items[key],i)
	}
	return
}

// Members of a joint feature set share one stable ID across components.
// Older projects match the nth effect of each type across the selection.
effect_groups :: proc(app: ^App_State,d: ^Effects,selection: ^Arrange_Selection = nil) -> (groups: [dynamic]Effect_Group, parts: [dynamic]u32) {
	groups = make([dynamic]Effect_Group,context.temp_allocator)
	parts = make([dynamic]u32,context.temp_allocator)
	ordinals := make(map[u32][3]int,context.temp_allocator)
	legacy := selection==nil
	for e in d.sets { if e.set_id==0 { legacy = true; break } }
	flat := selection != nil ? selection.parts > 0 : app_selection(app).parts > 0
	count := len(app.vector_space.items)
	if flat && selection != nil { count = len(selection.item_slots) }
	if !legacy { count = 0 }
	for k in 0 ..< count {
		i := flat && selection != nil ? selection.item_slots[k] : k
		it := &app.vector_space.items[i]
		if it.kind != .Part || it.missing || it.stale { continue }
		if flat ? !it.selected : !slot_design_selected(app,it) { continue }
		key := component_key(it)
		if key in ordinals { continue }
		append(&parts,key)
		ordinals[key] = {}
	}
	index := make(map[[2]int]int,context.temp_allocator)
	for &e,i in d.sets {
		if e.set_id!=0 {
			members := make([dynamic]int,1,context.temp_allocator)
			members[0] = i
			append(&groups,Effect_Group{first=i,members=members,count=e.count})
			continue
		}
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
		diff := [8]bool{a.enabled!=e.enabled,effect_name(a)!=effect_name(&e),x[0]!=y[0],x[1]!=y[1],x[2]!=y[2],a.automatic!=e.automatic,a.crush!=e.crush || a.bump!=e.bump,a.side!=e.side}
		for different,k in diff { g.mixed[k] = g.mixed[k] || different }
	}
	return
}

effect_group :: proc(app: ^App_State,d: ^Effects,id: u32) -> Effect_Group {
	groups,_ := effect_groups(app,d,app_selection(app))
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

// CAD may split a straight slot wall close to a corner. Bound both the
// change of direction and the seam's distance from the joined line (mm).
effect_slot_seam :: proc(a,b: Packed_Proj_Seg) -> bool {
	if a.kind!=0 || b.kind!=0 || draw_len(a.p1-b.p0)>1e-6 { return false }
	u,v := a.p1-a.p0,b.p1-b.p0
	return draw_dot(u,v)>0 && abs(draw_cross(u,v))<=min(1e-5*draw_len(u)*draw_len(v),1e-6*draw_len(u+v))
}

effect_slot_curve :: proc(g: Packed_Proj_Seg) -> Draw_Curve {
	if g.kind==0 { return {kind=.Line,a=g.p0,b=g.p1} }
	d := g.end_angle-g.start_angle
	sweep := g.is_ccw!=0 ? normalize_angle_2pi(d) : -normalize_angle_2pi(-d)
	return {kind=.Arc,a=g.p0,b=g.p1,u=g.center,v={sweep,0}}
}

// Intersect the two offset walls and transfer the nearest intersection's
// parameters back to the original curves. Both contacts must lie on the walls.
effect_curved_fillet :: proc(a,b: Packed_Proj_Seg,r: f64) -> (s: Effect_Span) {
	left,right := effect_slot_curve(a),effect_slot_curve(b)
	d := draw_cross(draw_normal(left,1),draw_normal(right,0))>0 ? r : -r
	u,v := draw_offset(left,d),draw_offset(right,d)
	if !draw_valid(u) || !draw_valid(v) { return }
	roots := make([dynamic]f64,0,2,context.temp_allocator)
	draw_round_roots(u,v,0,1,&roots)
	best := max(f64)
	for t in roots {
		center := draw_eval(u,t)
		dist := draw_len(center-b.p0)
		if dist>=best { continue }
		start,end := draw_eval(left,t),draw_eval(right,draw_near(v,center))
		arc := effect_arc(start,end,center)
		if (arc.is_ccw!=0)!=(d>0) || draw_len(start-end)<1e-9 { continue }
		s.segs[0],s.n,best = arc,1,dist
	}
	return
}

effect_slot_fillet :: proc(segs: []Packed_Proj_Seg,i: int,e: ^Effect,consumed: ^[]bool) -> Effect_Span {
	n := len(segs)
	left,right := segs[(i+n-1)%n],segs[i]
	// Fit to both full walls, including a seam at the loop wrap.
	for step in ([2]int{-1,1}) {
		for run in 1..<n {
			j := (i+n+step*run)%n
			prev,next := segs[(j+n-1)%n],segs[j]
			if !effect_slot_seam(prev,next) { break }
			if consumed^==nil { consumed^ = make([]bool,n,context.temp_allocator) }
			consumed^[j] = true
			if step<0 { left.p0 = prev.p0 } else { right.p1 = next.p1 }
		}
	}
	if left.kind!=0 || right.kind!=0 { return effect_curved_fillet(left,right,e.radius) }
	return effect_span(left.p0,right.p0,right.p1,0,e)
}

effect_trim_valid :: proc(wall: Packed_Proj_Seg,a,b: Vec2_f64) -> bool {
	if wall.kind==1 {
		curve := effect_slot_curve(wall)
		return draw_near(curve,a)<=draw_near(curve,b)+1e-10
	}
	return draw_dot(b-a,wall.p1-wall.p0)>=-1e-10
}

// Fill assigns whole slots. Check the cuts at both ends of each wall before
// replacing any previous assignment, so a tight slot cannot veto its neighbors.
effect_slot_fits :: proc(segs: []Packed_Proj_Seg,corners: []Effect_Corner,e: ^Effect) -> bool {
	if e.radius==0 { return true }
	trims := make([][2]Vec2_f64,len(segs),context.temp_allocator)
	for g,i in segs { trims[i] = {g.p0,g.p0} }
	consumed: []bool
	for c in corners {
		i := int(c.segment)
		span := effect_slot_fillet(segs,i,e,&consumed)
		if span.n==0 { return false }
		trims[i] = {span.segs[0].p0,span.segs[0].p1}
	}
	for g,i in segs {
		if consumed!=nil && consumed[i] { continue }
		j := (i+1)%len(segs)
		for consumed!=nil && consumed[j] && j!=i { j = (j+1)%len(segs) }
		if !effect_trim_valid(g,trims[i][1],trims[j][0]) { return false }
	}
	return true
}

effect_collect :: proc(vs: ^Vector_Space_State,d: ^Effects,sources: map[u32]u32 = nil,picking := false,fill: ^Effect = nil) {
	pp := &vs.proj_pool
	// Passive refresh only needs components with assignments or legacy rules.
	active := make(map[u32]bool,context.temp_allocator)
	for e in d.sets { if e.set_id==0 { active[e.group] = true } }
	old := make(map[Effect_Key]Effect_Corner,context.temp_allocator)
	for c in d.corners {
		if c.owner!=0 { active[c.key.group] = true }
		old[c.key] = c
	}
	clear(&d.corners)
	seen := make(map[u32]bool,context.temp_allocator)
	for &it in vs.items {
		if it.kind != .Part { continue }
		key := component_key(&it)
		if seen[key] || !picking && fill==nil && len(d.sets)>0 && !active[key] { continue }
		if (fill!=nil || picking) && !active[key] && (it.detached || it.stale || it.missing) { continue }
		seen[key] = true
		base := sources[it.proj_id]
		slot := proj_pool_slot(pp,base!=0 ? base : it.proj_id)
		if slot < 0 { continue }
		for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
			if lp.is_open != 0 || Proj_Layer(lp.layer) != .Cut || lp.seg_count < 3 { continue }
			if lp.is_outer == 0 && lp.is_slot & 1 == 0 && !picking && !active[key] { continue }
			segs := pp.segs[lp.seg_start:][:lp.seg_count]
			area := tab_winding(segs)
			// Keep manual picks independent of the detected flags. Only Fill
			// consults the assembly, and never includes these extra candidates.
			candidates: []i32
			if picking && tab_outer(lp) {
				candidates = make([]i32,len(segs),context.temp_allocator)
				for t,j in segs {
					if t.is_tab & 1 != 0 || t.is_notch & 1 != 0 || t.kind!=0 { continue }
					if _,ok := notch_profile(segs,j,area); ok { candidates[j] = 2 }
					else if eligible,_ := tab_candidate(segs,j,area,0); eligible { candidates[j] = 1 }
				}
			}
			first := len(d.corners)
			for b,i in segs {
				a := segs[(i+len(segs)-1)%len(segs)]
				if draw_len(a.p1-b.p0) > 1e-6 { continue }
				if lp.is_outer==0 && effect_slot_seam(a,b) { continue }
				// On a rounded tab the two usable walls start at the arc
				// tangencies. Keep the selected crown as the single tab flag.
				rounded: i32
				crown := 0
				manual := lp.is_outer==0 && lp.is_slot & 1==0
				u,v := a.p0-b.p0,b.p1-b.p0
				if lp.is_outer==0 && (a.kind!=0 || b.kind!=0) {
					if a.kind>1 || b.kind>1 { continue }
					// Test wall tangents, so an existing blend isn't a corner.
					u,v = draw_normal(effect_slot_curve(a),1),draw_normal(effect_slot_curve(b),0)
				} else if a.kind!=0 || b.kind!=0 {
					n := len(segs)
					crown = (i+n-2)%n
					if b.kind==1 && a.kind==0 {
						crown = (i+1)%n
						rounded = -1
					} else if a.kind==1 && b.kind==0 {
						rounded = 1
					} else { continue }
					manual = segs[crown].is_tab & 1==0
					if manual && !picking {
						prev := old[Effect_Key{b.p0,key,u32(k)}]
						if !prev.manual || prev.owner==0 { continue }
					}
					if !tab_rounded(segs,crown,area) { continue }
				}
				if min(draw_len(u),draw_len(v)) < 1e-6 || abs(draw_cross(u,v)) < 1e-7*draw_len(u)*draw_len(v) { continue }
				c := Effect_Corner{key={b.p0,key,u32(k)},segment=u32(i),wrap=i==len(segs)-1,manual=manual}
				if lp.is_outer != 0 {
					if rounded==0 && abs(draw_dot(u,v)) > 0.001746*draw_len(u)*draw_len(v) { continue }
					if a.is_tab & 1 != 0 { c.flank = 1 }
					if b.is_tab & 1 != 0 { c.flank = -1 }
					if (it.detached || it.stale) && a.is_tab==0 && b.is_tab==0 {
						c.flank,c.manual = old[c.key].flank,old[c.key].manual
					}
					if a.is_notch & 1 != 0 { c.flank = 2 }
					if b.is_notch & 1 != 0 { c.flank = -2 }
					if rounded!=0 { c.flank,c.segment = rounded,TAB_REF | u32(crown) }
					if c.flank==0 && !picking && old[c.key].manual && old[c.key].owner!=0 {
						c.flank,c.manual = old[c.key].flank,true
					}
					if c.flank == 0 && candidates!=nil {
						c.flank = -candidates[i]
						if c.flank==0 { c.flank = candidates[(i+len(segs)-1)%len(segs)] }
						c.manual = true
					}
					if c.flank == 0 { continue }
					c.side = (c.flank<0)==(area>0) ? .Left : .Right
				}
				if prev,ok := old[c.key]; ok && prev.flank == c.flank { c.owner,c.excluded = prev.owner,prev.excluded }
				if !c.manual || picking || c.owner!=0 { append(&d.corners,c) }
			}
			if fill==nil || first==len(d.corners) { continue }
			corners := d.corners[first:]
			if lp.is_outer==0 && !corners[0].manual && effect_accepts(fill^,corners[0]) && !effect_slot_fits(segs,corners,fill) {
				d.skipped_slots += 1
				continue
			}
			for &c in corners {
				if !c.manual && effect_accepts(fill^,c) { c.owner,c.excluded = fill.id,false }
				else if c.owner==fill.id { c.owner,c.excluded = 0,false }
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

// The tangent can use the full ramp, including the limiting case where
// the arc ends exactly at the foot and no straight ramp remains.
bump_radius :: proc(e: ^Effect) -> f64 {
	diagonal := math.hypot(e.width,e.length)
	return min(e.radius,e.length*diagonal/(diagonal+e.width))
}

effect_span :: proc(prev,p,next: Vec2_f64, flank: i32,e: ^Effect) -> (s: Effect_Span) {
	a,b := prev,next
	u,v := (a-p)/draw_len(a-p),(b-p)/draw_len(b-p)
	r := e.radius
	// Extend the tip edge by width, then ramp back to the flank at length.
	// Only the apex gets a fillet. The ramp meets the flank at a sharp join.
	if flank < 0 { u,v = v,u; a,b = b,a }
	notch := abs(flank)==2
	if e.bump && (e.crush || notch) {
		wall := draw_len(b-p)
		normal := Vec2_f64{-v.y,v.x}
		if (draw_dot(normal,u)>0)!=notch { normal = -normal }
		size := e.crush ? e.rib_radius : e.width
		if notch && size*2>=draw_len(a-p)-JOINT_EPS { return }
		if e.crush {
			r = e.rib_radius
			if e.distance<=r || e.distance+r>=wall { return }
			// The straight run ends at the tab shoulder. A notch starts
			// at its closed end. Keep the contour direction for the arc.
			center := notch ? p+v*e.distance : b-v*e.distance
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
			if wall<e.length { return }
			tip := b+normal*e.width
			foot := b-v*e.length
			d := (foot-tip)/draw_len(foot-tip)
			r = bump_radius(e)
			t := r*(1+draw_dot(-normal,d))/abs(draw_cross(-normal,d))
			if t>=e.width { return }
			if wall-e.length>1e-9 {
				s.segs[0] = {p0=p,p1=foot}
				s.n = 1
			}
			if draw_len(foot-tip-d*t)>1e-9 {
				s.segs[s.n] = {p0=foot,p1=tip+d*t}
				s.n += 1
			}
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
		r = bump_radius(e)
		apex = p-u*e.width
		foot = p+v*e.length
		v = (foot-apex)/draw_len(foot-apex)
	}
	start := apex
	if r > 0 {
		t := r*(1+draw_dot(u,v))/abs(draw_cross(u,v))
		if flank!=0 && t>draw_len(foot-apex) {
			r *= draw_len(foot-apex)/t
			t = draw_len(foot-apex)
		}
		center := apex+(u+v)*(r/abs(draw_cross(u,v)))
		start = apex+v*t
		s.segs[0] = effect_arc(apex+u*t,start,center)
		s.n = 1
	}
	if flank != 0 && draw_len(start-foot)>1e-9 {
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

// The selectable wall and the rib must stop at the same bend, even when
// the source outline splits a straight run across several edges.
effect_wall_run :: proc(segs: []Packed_Proj_Seg,i,step: int) -> (wall: Vec2_f64,run: int) {
	n := len(segs)
	j := step>0 ? i : (i+n-1)%n
	w := segs[j].p1-segs[j].p0
	wall = step>0 ? segs[j].p1 : segs[j].p0
	for run=1; run<n; run+=1 {
		next := segs[(j+n+run*step)%n]
		v := next.p1-next.p0
		if next.kind!=0 || draw_dot(w,v)<=0 || abs(draw_cross(w,v))>1e-7*draw_len(w)*draw_len(v) { break }
		wall = step>0 ? next.p1 : next.p0
	}
	return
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
			if e == nil || !e.enabled || (e.side!=.Both && e.side!=c.side) || !effect_accepts(e^,c) { continue }
			i := effect_vertex(c,len(segs))
			if i >= len(segs) || segs[i].p0 != c.key.point { return 0,false }
			// Outside bumps need a sharp apex. A crush rib only changes
			// the straight flank and leaves the adjoining arc untouched.
			if lp.is_outer!=0 && !e.crush && (segs[i].kind!=0 || segs[(i+len(segs)-1)%len(segs)].kind!=0) {
				d.skipped += 1
				d.fit_issue = "This feature requires a sharp corner"
				continue
			}
			if spans == nil { spans = make([]Effect_Span,len(segs),context.temp_allocator) }
			n := len(segs)
			a,b := segs[(i+n-1)%n].p0,segs[i].p1
			if e.bump {
				step := c.flank>0 ? 1 : -1
				wall,run := effect_wall_run(segs,i,step)
				if step>0 { b = wall } else { a = wall }
				at := i
				if !e.crush {
					tip := segs[i].p0
					if e.length>draw_len(wall-tip)+1e-9 {
						d.skipped += 1
						d.fit_issue = "Bump length exceeds the wall"
						continue
					}
					// Preserve a wall-only wedge when the tangent ends inside
					// the added width. It also works at a stepped entrance.
					if abs(c.flank)==2 && e.radius>=e.width*e.length/(math.hypot(e.width,e.length)+e.width) {
						// At a notch the apex is at the mouth. Trim the shoulder
						// there, so the tangent may extend past the added width.
						at = (i+n+step*run)%n
						shoulder := segs[step>0 ? at : (at+n-1)%n]
						along := step>0 ? shoulder.p1 : shoulder.p0
						base := step>0 ? a : b
						if shoulder.kind!=0 || draw_len(along-wall)<1e-9 ||
						   draw_dot(along-wall,base-tip)>=0 ||
						   abs(draw_dot(along-wall,tip-wall))>0.001746*draw_len(along-wall)*draw_len(tip-wall) ||
						   spans[at].n!=0 { d.skipped += 1; continue }
						if e.width*2>=draw_len(base-tip)-JOINT_EPS {
							d.skipped += 1
							d.fit_issue = "Bump width must be less than half the notch width"
							continue
						}
						if step>0 { a,b = tip,along } else { a,b = along,tip }
					}
				}
				flank := at==i ? c.flank : -i32(step)
				if spans[at].n!=0 { d.skipped += 1 }
				spans[at] = effect_span(a,segs[at].p0,b,flank,e)
				if spans[at].n==0 {
					d.skipped += 1
					if e.crush { d.fit_issue = "Rib exceeds the available wall or notch width" }
					continue
				}
				changed = true
				if run>1 {
					if consumed==nil { consumed = make([]bool,n,context.temp_allocator) }
					// Only interior seams disappear. Both ends still participate in fitting.
					for h in 1..<run { consumed[(i+n+h*step)%n] = true }
				}
			} else {
				if lp.is_outer==0 && e.radius>0 {
					spans[i] = effect_slot_fillet(segs,i,e,&consumed)
					if spans[i].n==0 { return 0,false }
				} else {
					spans[i] = effect_span(a,segs[i].p0,b,0,e)
				}
				changed = changed || spans[i].n>0
			}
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
					if !effect_trim_valid(seg,g.p0,g.p1) { return 0,false }
					if g.kind==1 && lp.is_outer==0 {
						g.start_angle,g.end_angle = draw_angle(g.p0-g.center),draw_angle(g.p1-g.center)
					}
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

effect_fit_status :: proc(app: ^App_State,d: ^Effects) {
	reason := d.fit_issue!="" ? d.fit_issue : "Feature does not fit"
	app_set_status(app,"%s. Skipped %d wall(s)",reason,d.skipped)
}

effect_count_target :: proc(e: ^Effect,c: Effect_Corner,counted: ^map[Joint_Target]bool) -> bool {
	if c.excluded { return false }
	if e.set_id==0 { return e.side==.Both || e.side==c.side }
	target := effect_target(c)
	if counted^[target] { return false }
	counted^[target] = true
	return true
}

effect_evaluate :: proc(vs: ^Vector_Space_State,d: ^Effects,preview := false,edits: []int = nil, recover_fit := false,app: ^App_State = nil,affected: map[u32]bool = nil) -> bool {
	pp := &vs.proj_pool
	sources := effect_link_sources(d)
	links := make([dynamic]Effect_Link,0,len(d.links),context.temp_allocator)
	auto := make(map[[2]u32]int,context.temp_allocator)
	for &e,i in d.sets {
		e.count = 0
		if e.automatic { auto[{e.group,effect_kind(e)}] = i }
	}
	// Capture the old targets before a type change drops incompatible joints.
	dirty := affected
	if affected==nil && len(edits)>0 {
		dirty = make(map[u32]bool,context.temp_allocator)
		for i in edits {
			e := &d.sets[i]
			if e.set_id==0 { dirty[e.group] = true; continue }
			for c in d.corners { if c.owner==e.id { dirty[c.key.group] = true } }
		}
	}
	counted := make(map[Joint_Target]bool,context.temp_allocator)
	for &c in d.corners {
		e := effect_find(d,c.owner)
		if e == nil || e.set_id==0 && e.group!=c.key.group || !effect_accepts(e^,c) {
			c.owner,c.excluded = 0,false
			e = nil
			if i,ok := auto[{c.key.group,u32(abs(c.flank))}]; ok && effect_accepts(d.sets[i],c) {
				e = &d.sets[i]
				c.owner = e.id
			}
		}
		if e!=nil && effect_count_target(e,c,&counted) { e.count += 1 }
	}
	ranges := make(map[u32][2]int,context.temp_allocator)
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
		if (len(edits)>0 || affected!=nil) && !dirty[key] {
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
	if !preview {
		// The picker's unassigned candidates are not part of the project.
		n := 0
		for c in d.corners {
			if c.manual && c.owner==0 { continue }
			d.corners[n] = c
			n += 1
		}
		resize(&d.corners,n)
		effect_save(vs,d)
	}
	return true
}

effect_dump :: proc(sb: ^strings.Builder,vs: ^Vector_Space_State) {
	if vs.effect_id == 0 { return }
	d := effect_read(vs,vs.effect_id)
	strings.write_string(sb,"  \"effects\": [")
	for &e,i in d.sets {
		if i != 0 { strings.write_string(sb,",") }
		fmt.sbprintf(sb,`{{"id":%d,"set_id":%d,"joint_filter":"%v","part_group_id":%d,"name":%q,"bumps":%t,"enabled":%t,"all":%t,"count":%d,"radius":%.9f,"width":%.9f,"length":%.9f,"notch":%t,"crush":%t,"rib_radius":%.9f,"distance":%.9f,"side":"%v"}}`,e.id,e.set_id,e.filter,e.group,effect_name(&e),e.bump,e.enabled,e.automatic,e.count,e.radius,e.width,e.length,e.notch,e.crush,e.rib_radius,e.distance,e.side)
	}
	strings.write_string(sb,"],\n")
}

effect_script :: proc(app: ^App_State,t: []string) -> bool {
	if len(t)==0 { return false }
	if t[0]=="add_joint_set" { return app_execute_command(app,Cmd_Effect{action=.New_Set}) }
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
	case "fill_joints": c.action = .Fill
	case "joint_filter":
		if len(t)!=3 { return false }
		c.action = .Filter
		switch t[2] {
		case "all": c.value.filter = .All
		case "tabs": c.value.filter = .Tabs
		case "slots": c.value.filter = .Slots
		case "notches": c.value.filter = .Notches
		case: return false
		}
	case "joint_type":
		if len(t)!=3 { return false }
		c.action = .Type
		switch t[2] {
		case "fillet": c.value.bump,c.value.crush = false,false
		case "bump": c.value.bump,c.value.crush = true,false
		case "crush_rib": c.value.bump,c.value.crush = true,true
		case: return false
		}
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
		if e.set_id!=0 { effect_collect(vs,&d,effect_sources(vs),picking=true) }
		for corner in d.corners {
			if corner.key.group != e.group || !effect_accepts(e^,corner) { continue }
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
			testing.expect(t,g.center.y==3.5 && (g.center.x==3 || g.center.x==7))
			ribs += 1
		}
		testing.expect(t,tips==2 && ribs==(side==.Both ? 2 : 1))
	}
	// A manual pick needs no prior tab flag. Put the crown at the loop
	// seam and check that either tangency addresses the same assignment.
	segs[5].is_tab = 0
	rotated: [len(points)]Packed_Proj_Seg
	for &g,i in rotated { g = segs[(i+5)%len(segs)] }
	it := &vs.items[len(vs.items)-1]
	it.proj_id = proj_pool_intern_packed(pp,1,{},{max={10,7}},{{is_outer=1,seg_count=len(points)}},rotated[:],nil,nil)
	d = effect_read(&vs,0)
	effect_collect(&vs,&d,picking=true)
	picked := 0
	for &c in d.corners {
		if c.key.point!=points[4] && c.key.point!=points[7] { continue }
		testing.expect(t,c.manual && effect_target(c).edge==TAB_REF)
		c.owner = 1
		picked += 1
	}
	testing.expect_value(t,picked,2)
	append(&d.sets,Effect{id=1,set_id=1,filter=.Tabs,bump=true,enabled=true,crush=true,rib_radius=0.15,distance=1.5})
	effect_collect(&vs,&d)
	testing.expect(t,effect_evaluate(&vs,&d) && d.sets[0].count==1 && effect_verify(&vs))
}

@(test)
effect_geometry_test :: proc(t: ^testing.T) {
	rib := Effect{bump=true,crush=true,rib_radius=0.2,distance=1.5}
	for height in ([2]f64{4.675,5.675}) {
		tab := effect_span({-2,height},{0,height},{0,0},1,&rib)
		notch := effect_span({-2,0},{0,0},{0,height},2,&rib)
		testing.expect(t,tab.n==2 && tab.segs[1].center=={0,1.5})
		testing.expect(t,notch.n==2 && notch.segs[1].center=={0,1.5})
	}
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
		if e.set_id!=0 || live[e.group] { d.sets[n] = e; n += 1 }
	}
	resize(&d.sets,n)
	effect_restore_sources(vs)
	effect_collect(vs,&d)
	_ = effect_evaluate(vs,&d,recover_fit=true,app=app)
	return before != vs.effect_id
}

// Fill runs across the project regardless of the current selection.
effect_fill :: proc(app: ^App_State,id: u32) -> bool {
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	e := effect_find(&d,id)
	if e==nil || e.set_id==0 { return false }
	effect_collect(vs,&d,fill=e)
	if !effect_evaluate(vs,&d) {
		app_set_status(app,"Feature does not fit the joint edges. Previous assignments kept.")
		return false
	}
	// Rebuilding the part may also skip unrelated bumps or ribs.
	if d.skipped_slots>0 { app_set_status(app,"Filled %d joints. Fillet radius too large for %d slot(s)",e.count,d.skipped_slots) }
	else if e.count==0 { app_set_status(app,"No matching joints found") }
	else if d.skipped>0 && e.filter!=.Slots { effect_fit_status(app,&d) }
	else { app_set_status(app,"Filled %d joints",e.count) }
	return true
}

effect_valid :: proc(e: ^Effect) -> bool {
	if !(e.radius >= 0 && e.radius < 1e6) { return false }
	if e.set_id!=0 && (e.group!=0 || e.automatic || e.filter>.Notches || e.bump && e.filter==.Slots || !e.bump && e.side!=.Both) { return false }
	if !e.bump { return !e.notch && !e.crush }
	if e.crush { return e.rib_radius>0 && e.rib_radius<1e6 && e.distance>e.rib_radius && e.distance<1e6 }
	if !(e.width > 0 && e.width < 1e6 && e.length > 0 && e.length < 1e6) { return false }
	return true
}

// Use the original straight wall even after a rib splits it. The world
// transform belongs to the displayed instance, including its current bounds.
effect_world_span :: proc(vs: ^Vector_Space_State,c: Effect_Corner,i: int,sources: map[u32]u32,crush: bool) -> (a,b: Vec2_f64) {
	it := &vs.items[i]
	pos,rot := flat_item_world_pose(vs,it)
	pp := &vs.proj_pool
	bounds,_ := proj_pool_bbox(pp,it.proj_id)
	a = flat_map_point_sheet_mm(pos,rot,bounds,c.key.point)
	if !crush || c.flank==0 { return a,a }
	base := sources[it.proj_id]
	slot := proj_pool_slot(pp,base!=0 ? base : it.proj_id)
	if slot<0 || c.key.loop>=pp.loop_count[slot] { return a,a }
	lp := pp.loops[pp.loop_start[slot]+c.key.loop]
	segs := pp.segs[lp.seg_start:][:lp.seg_count]
	vertex := effect_vertex(c,len(segs))
	if vertex>=len(segs) || segs[vertex].p0!=c.key.point { return a,a }
	wall,_ := effect_wall_run(segs,vertex,c.flank>0 ? 1 : -1)
	return a,flat_map_point_sheet_mm(pos,rot,bounds,wall)
}

effect_apply_edit :: proc(d: ^Effects,g: Effect_Group,cmd: Cmd_Effect) -> bool {
	for i in g.members {
		e := &d.sets[i]
		v := cmd.value
		if cmd.field!=1 && effect_kind(e^) != effect_kind(v) { return false }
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
	if cmd.action==.New_Set {
		id := u32(1)
		if len(d.sets)>0 { id = d.sets[len(d.sets)-1].id+1 }
		e := Effect{id=id,set_id=id,enabled=true,radius=0.5,width=BUMP_WIDTH,length=BUMP_LENGTH,rib_radius=RIB_RADIUS,distance=1.5}
		effect_set_name(&e,effect_default_name(e))
		append(&d.sets,e)
		effect_save(vs,&d)
		app.fx = {id=id}
		return true
	}
	adding := cmd.action == .Round || cmd.action == .Bumps || cmd.action==.Notch_Bumps
	if adding {
		_,parts := effect_groups(app,&d)
		if len(parts) == 0 { app_set_status(app,"Select arranged parts to add an effect"); return false }
		bump := cmd.action == .Bumps || cmd.action == .Notch_Bumps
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
			e := Effect{id=next,group=key,enabled=true,automatic=!auto[key],bump=bump,notch=notch,crush=notch,rib_radius=RIB_RADIUS,distance=1.5,radius=0.5}
			if bump {
				e.width,e.length,e.radius = BUMP_WIDTH,BUMP_LENGTH,BUMP_RADIUS
			}
			effect_set_name(&e,effect_default_name(e))
			v := cmd.value
			if v.n > 0 { effect_set_name(&e,effect_name(&v)) }
			append(&d.sets,e)
			next += 1
		}
		effect_collect(vs,&d,effect_sources(vs))
		if !effect_evaluate(vs,&d,edits=added,recover_fit=true,app=app) { return false }
		app.fx = {id=first}
		if d.skipped>0 { app_set_status(app,"Skipped %d bumps that do not fit",d.skipped) }
		return true
	}
	g := effect_group(app,&d,cmd.id)
	if len(g.members) == 0 { app_set_status(app,"No matching joint feature set"); return false }
	affected: map[u32]bool
	e := d.sets[g.first]
	owners := make(map[u32]u32,context.temp_allocator)
	for i in g.members { owners[d.sets[i].group] = d.sets[i].id }
	switch cmd.action {
	case .New_Set,.Round,.Bumps,.Notch_Bumps: unreachable()
	case .Fill:
		if e.set_id==0 || g.mixed[6] { return false }
		app.fx.picking = false
		return joint_detect(app,JOINT_DEFAULT_CLEARANCE,fill=e.id)
	case .Filter,.Type:
		item := &d.sets[g.first]
		if item.set_id==0 { return false }
		bump,crush := cmd.value.bump,cmd.value.crush
		if cmd.action==.Filter {
			item.filter = cmd.value.filter
			bump,crush = item.bump,item.crush
			if item.filter==.Slots { bump,crush = false,false }
		}
		if bump!=item.bump {
			item.radius = bump ? BUMP_RADIUS : 0.5
			if item.width==0 { item.width,item.length = BUMP_WIDTH,BUMP_LENGTH }
		}
		item.bump,item.crush,item.notch,item.side = bump,crush,false,.Both
		if !effect_valid(item) { return false }
		app.fx.picking = false
	case .Style,.Sides:
		if !e.bump || g.mixed[6] || e.set_id!=0 && cmd.action==.Sides { return false }
		for i in g.members {
			if cmd.action==.Style { d.sets[i].crush = cmd.value.crush } else { d.sets[i].side = cmd.value.side }
		}
	case .Edit:
		if g.mixed[6] && cmd.field!=1 || !effect_apply_edit(&d,g,cmd) {
			if e.crush { app_set_status(app,"Use a positive rib radius and a distance greater than the radius") }
			else if e.bump { app_set_status(app,"Width and length must be positive. Rounding can be zero or greater.") }
			else { app_set_status(app,"Use a nonnegative fillet radius") }
			return false
		}
	case .Toggle:
		for i in g.members { d.sets[i].enabled = g.mixed[0] || !e.enabled }
	case .Delete:
		affected = make(map[u32]bool,context.temp_allocator)
		for c in d.corners {
			if c.owner!=0 && c.owner==(e.set_id!=0 ? e.id : owners[c.key.group]) { affected[c.key.group] = true }
		}
		n := 0
		for item in d.sets {
			if owners[item.group] == item.id { continue }
			d.sets[n] = item
			n += 1
		}
		resize(&d.sets,n)
	case .All,.Clear,.Add_Selected,.Remove_Selected,.Pick,.Box,.Reset:
		if e.set_id!=0 && (g.mixed[6] && cmd.action!=.Clear || cmd.action==.All) { return false }
		if e.set_id!=0 { affected = make(map[u32]bool,context.temp_allocator) }
		hits := make(map[Joint_Target]bool,context.temp_allocator)
		if cmd.action==.Pick || cmd.action==.Box {
			sources := effect_link_sources(&d)
			if e.set_id!=0 { effect_collect(vs,&d,sources,picking=true) }
			instances: map[u32][dynamic]int
			if cmd.action==.Box { instances = effect_instances(app,e.set_id!=0) }
			for c in d.corners {
				if e.set_id==0 && owners[c.key.group]==0 { continue }
				if cmd.action==.Pick {
					if cmd.key!=c.key || !effect_can_pick(e,c) { continue }
					if !effect_accepts(e,c) {
						if cmd.remove { return false }
						e.filter = .All
						d.sets[g.first].filter = .All
					}
					hits[effect_target(c)] = true
					break
				}
				if !effect_accepts(e,c) { continue }
				for idx in instances[c.key.group] {
					p,q := effect_world_span(vs,c,idx,sources,e.crush)
					if segment_intersects_rect(p,q,cmd.box) {
						hits[effect_target(c)] = true
						break
					}
				}
			}
			if len(hits)==0 { return false }
		}
		if cmd.action == .All {
			for &item in d.sets {
				if id := owners[item.group]; id != 0 && effect_kind(item) == effect_kind(e) { item.automatic = item.id == id }
			}
		}
		if cmd.action == .Clear { for i in g.members { d.sets[i].automatic = false } }
		for &c in d.corners {
			id := e.set_id!=0 ? e.id : owners[c.key.group]
			if id == 0 || cmd.action!=.Clear && !effect_accepts(e,c) { continue }
			remove := cmd.remove
			#partial switch cmd.action {
			case .Clear:
				if c.owner == id {
					if e.set_id!=0 { affected[c.key.group] = true }
					c.owner,c.excluded = 0,false
				}
				continue
			case .Reset:
				if c.owner == id { c.excluded = false }
				continue
			case .Add_Selected,.Remove_Selected: remove = cmd.action == .Remove_Selected
			case .Pick,.Box:
				if !hits[effect_target(c)] || (e.set_id==0 && cmd.action==.Pick && cmd.key!=c.key) { continue }
			}
			if e.set_id!=0 { affected[c.key.group] = true }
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
	if !effect_evaluate(vs,&d,edits=edits,affected=affected) {
		app_set_status(app,"Effect does not fit the source edges")
		return false
	}
	if cmd.action == .Delete { app.fx = {} }
	if d.skipped>0 { effect_fit_status(app,&d) }
	else if e.set_id!=0 { app_set_status(app,"Updated joint feature set") }
	else { app_set_status(app,"Updated joint features on %d component(s)",len(g.members)) }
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

// Freeze candidate geometry for the duration of a pick. The command
// resolves the key again against the authoritative source before committing.
effect_pick_corners :: proc(app: ^App_State,d: ^Effects,e: ^Effect) -> (corners: []Effect_Corner,sources: map[u32]u32) {
	vs := &app.vector_space
	picking := app.fx.picking && e.set_id!=0
	if e.crush || picking && app.fx.pick_snapshot!=vs.effect_id { sources = effect_link_sources(d) }
	if !picking { return d.corners[:],sources }
	if app.fx.pick_snapshot!=vs.effect_id {
		effect_collect(vs,d,sources,picking=true)
		if app.joint_picks.allocator.procedure==nil { app.joint_picks = make([dynamic]Effect_Corner,app.allocator) }
		clear(&app.joint_picks)
		append(&app.joint_picks,..d.corners[:])
		app.fx.pick_snapshot = vs.effect_id
	}
	return app.joint_picks[:],sources
}

effect_pick :: proc(app: ^App_State,vr: Rect,a,b: Vec2,box,ctrl: bool) {
	vs := &app.vector_space
	d := effect_read(vs,vs.effect_id)
	e := effect_find(&d,app.fx.id)
	if e == nil { return }
	group := effect_group(app,&d,e.id)
	owners := make(map[u32]u32,context.temp_allocator)
	for i in group.members { owners[d.sets[i].group] = d.sets[i].id }
	cmd := Cmd_Effect{id=e.id,remove=ctrl}
	if box {
		p,q := vector_screen_to_mm(vs,vr,a),vector_screen_to_mm(vs,vr,b)
		cmd.action = .Box
		cmd.box = {min={min(p.x,q.x),min(p.y,q.y)},max={max(p.x,q.x),max(p.y,q.y)}}
	} else {
		cmd.action = .Pick
		mouse := vector_screen_to_mm(vs,vr,b)
		limit := 10/f64(vs.zoom)
		best,nearest := limit,max(f64)
		preferred := false
		corners,sources := effect_pick_corners(app,&d,e)
		instances := effect_instances(app,e.set_id!=0)
		for c in corners {
			id := e.set_id!=0 ? e.id : owners[c.key.group]
			if id == 0 || !effect_can_pick(e^,c) { continue }
			if ctrl && (c.owner!=id || c.excluded) { continue }
			matches := effect_accepts(e^,c)
			for idx in instances[c.key.group] {
				p,q := effect_world_span(vs,c,idx,sources,e.crush)
				dist := point_to_segment_dist2d(mouse,p,q)
				if dist>=limit || dist>best+1e-8 { continue }
				// A tab and notch can share a wall. Prefer the active
				// filter, then the nearer end of that wall.
				anchor := draw_len(mouse-p)
				if abs(dist-best)<1e-8 && (preferred && !matches || matches==preferred && anchor>=nearest) { continue }
				best,nearest,preferred,cmd.key = dist,anchor,matches,c.key
				cmd.remove = ctrl || (c.owner == id && !c.excluded)
			}
		}
		if best==limit { return }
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
	instances := effect_instances(app,e.set_id!=0)
	corners,sources := effect_pick_corners(app,&d,e)
	mouse := vector_screen_to_mm(vs,vr,app.ui.input.mouse_pos)
	for c in corners {
		id := e.set_id!=0 ? e.id : owners[c.key.group]
		if id == 0 { continue }
		if !effect_can_pick(e^,c) || (!app.fx.picking && app.fx.hover != effect_target(c)) { continue }
		for idx in instances[c.key.group] {
			a,b := effect_world_span(vs,c,idx,sources,e.crush)
			p := vector_mm_to_screen(vs,vr,(a+b)*0.5)
			hot := app.fx.hover==effect_target(c) || point_to_segment_dist2d(mouse,a,b)*f64(vs.zoom)<10
			if !hot && !rect_contains(vr,p) { continue }
			col := pack_rgba8(80,216,238,255)
			if c.excluded || c.owner != id { col = pack_rgba8(255,166,61,255) }
			if !effect_accepts(e^,c) { col = pack_rgba8(150,158,174,255) }
			r := f32(4)
			if hot {
				col,r = pack_rgba8(255,255,255,255),7
				if a!=b { _ = vec2d_push_line(dl,vector_mm_to_screen(vs,vr,a),vector_mm_to_screen(vs,vr,b),col) }
			}
			if !rect_contains(vr,p) { continue }
			v := [4]Vec2{{-r,0},{0,-r},{r,0},{0,r}}
			for a,i in v { _ = vec2d_push_line(dl,p+a,p+v[(i+1)%4],col,0,0) }
		}
	}
}

joint_features_panel :: proc(app: ^App_State,panel: u32,sc: ^UI_Box) -> bool {
	ui,fx,vs := &app.ui,&app.fx,&app.vector_space
	fx.visible = true
	if app.draw.tool != .Off {
		fx.picking = false
		_ = ui_label(ui,"Finish drawing to edit joints",true)
		return false
	}
	d := effect_read(vs,vs.effect_id)
	groups,_ := effect_groups(app,&d,app_selection(app))
	ui_section_header(ui,fmt.tprintf("joints_hdr_%d",panel),"JOINT FEATURE SETS",fmt.tprintf("%d",len(groups)))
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
	add := ui_button(ui,fmt.tprintf("Add new set###joints_add_%d",panel),0,true)
	add.box.pref_size[0] = ui_pct(1,0)
	if add.clicked && inside { app_push_command(app,Cmd_Effect{action=.New_Set}) }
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
		if insp_checkbox(ui,fmt.tprintf("###fx_enable_%d_%d",panel,id),e.enabled,g.mixed[0]) && inside { app_push_command(app,Cmd_Effect{action=.Toggle,id=id}) }
		name := g.mixed[1] ? effect_default_name(e^) : effect_name(e)
		title := ui_make_box(ui,fmt.tprintf("%s###fx_title_%d_%d",name,panel,id),{.Clickable,.Draw_Text,.Clip,.Draw_Hot_Effects})
		title.pref_size = {ui_fill(),ui_pct(1,1)}
		title.padding.x = 4
		title.text_color = e.enabled || g.mixed[0] ? fg : muted
		title.hover_cursor = .Hand
		if (ui_signal_from_box(ui,title).clicked || arrow.clicked) && inside { fx^ = {id=open ? 0 : id} }
		count := g.mixed[6] ? "Mixed" : e.crush ? "Crush rib" : e.bump ? "Bump" : "Fillet"
		if e.set_id==0 { count = "Legacy" }
		badge := ui_make_box(ui,fmt.tprintf("%s###fx_count_%d_%d",count,panel,id),{.Draw_Text})
		badge.pref_size = {ui_text_dim(0,1),ui_pct(1,1)}
		badge.text_color = muted
		if ui_mini_icon_button(ui,fmt.tprintf("###fx_delete_%d_%d",panel,id),.Trash,muted,true).clicked && inside {
			app_push_command(app,Cmd_Effect{action=.Delete,id=id})
		}
		ui_pop_parent(ui)
		if !open { continue }
		body := ui_make_box(ui,fmt.tprintf("###fx_body_%d_%d",panel,id),{})
		body.pref_size = {ui_pct(1,0),ui_children_sum(1)}
		body.child_layout_axis = .Y
		body.padding,body.gap = {7,6},4
		ui_push_parent(ui,body)
		labels := [4]string{"Name","Radius","Width","Length"}
		values := effect_values(e^)
		if e.set_id!=0 {
			_ = ui_label(ui,"Joint type",true)
			_ = row(ui,panel,id,"filter")
			for label,k in ([4]string{"All","Tabs","Slots","Notches"}) {
				selected := e.filter==Joint_Filter(k)
				sig := ui_button(ui,fmt.tprintf("%s###fx_filter_%d_%d_%d",label,panel,id,k),0,selected)
				sig.box.pref_size[0] = ui_pct(0.25,0)
				sig.box.padding.x = 1
				if sig.clicked && inside && !selected {
					app_push_command(app,Cmd_Effect{action=.Filter,id=id,value={filter=Joint_Filter(k)}})
				}
			}
			ui_pop_parent(ui)
			_ = ui_label(ui,"Joint feature",true)
			_ = row(ui,panel,id,"type")
			for label,k in ([3]string{"Fillet","Bump","Crush rib"}) {
				if e.filter==.Slots && k!=0 { continue }
				selected := e.bump==(k!=0) && e.crush==(k==2)
				sig := ui_button(ui,fmt.tprintf("%s###fx_type_%d_%d_%d",label,panel,id,k),0,selected)
				sig.box.pref_size[0] = ui_pct(e.filter==.Slots ? 1 : 1.0/3,0)
				sig.box.padding.x = 1
				if sig.clicked && inside && !selected {
					app_push_command(app,Cmd_Effect{action=.Type,id=id,value={bump=k!=0,crush=k==2}})
				}
			}
			ui_pop_parent(ui)
		}
		if e.crush { labels[2] = "Distance from base" }
		for field in 1..=4 {
			if (field>2 && !e.bump) || (field>3 && e.crush) || (field>1 && g.mixed[6]) { break }
			label := labels[field-1]
			if field == 2 && e.bump && !e.crush { label = "Rounding" }
			key := fmt.tprintf("###fx_prop_%d_%d_%d",panel,id,field)
			if fx.field == field {
				fx.rect = insp_input(ui,fmt.tprintf("fx_edit_%d_%d_%d",panel,id,field),label,&fx.input,1.8,unit=field > 1 ? "mm" : "")
				continue
			}
			value := effect_name(e)
			if field != 1 { value = fmt.tprintf("%g",values[field-2]) }
			display := g.mixed[field] ? "Mixed" : field > 1 ? fmt.tprintf("%s mm",value) : value
			sig,box := insp_value(ui,key,label,display,1.8,numeric=field > 1,tint=g.mixed[field] ? ui_theme_color(ui,.Warning) : fg)
			delta,scrub := insp_scrub(ui,sig,0.01)
			if field > 1 && scrub {
				fx.scrub,fx.delta = field,delta
				box.label = g.mixed[field] ? fmt.tprintf("%+.2f mm",delta) : fmt.tprintf("%.3f mm",values[field-2]+delta)
				if sig.released { effect_commit_input(app) }
			} else if sig.clicked && inside {
				app.inspector_edit.field = .None
				app.instr.editing_color = false
				fx.field,fx.rect,fx.picking = field,sig.box.rect,false
				seed := g.mixed[field] ? "" : value
				if field > 1 && len(g.members) > 1 { seed = "$" }
				ui_text_input_set(&fx.input,seed)
				fx.input.mark,fx.input.cursor = 0,fx.input.len
			}
		}
		if g.mixed[6] {
			_ = ui_label(ui,"Choose a common type to edit joints",true)
		} else {
			if e.bump && !e.crush && e.radius>bump_radius(e) {
				_ = ui_label(ui,fmt.tprintf("Rounding limited to %.3g mm",bump_radius(e)),true)
			}
			if e.set_id!=0 && e.bump && e.filter==.All { _ = ui_label(ui,"Tabs and notches",true) }
			if e.set_id!=0 && e.crush && fx.picking && e.filter!=.All {
				_ = ui_label(ui,e.filter==.Notches ? "Click a tab to include both types" : "Click a notch to include both types",true)
			}
			scroll = joint_input(app,panel,sc,&d,g)
			_ = row(ui,panel,id,"assign")
			if e.set_id!=0 {
				fill := ui_button(ui,fmt.tprintf("Fill with valid joints###fx_fill_%d_%d",panel,id))
				fill.box.pref_size[0] = ui_fill()
				if fill.clicked && inside { app_push_command(app,Cmd_Effect{action=.Fill,id=id}) }
			}
			if g.count!=0 && ui_button(ui,fmt.tprintf("Clear###fx_clear_%d_%d",panel,id)).clicked && inside {
				app_push_command(app,Cmd_Effect{action=.Clear,id=id})
			}
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)
	}
	return scroll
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
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	testing.expect(t,app_execute_command(&app,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE}))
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
joint_feature_types_test :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0,nil,nil)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="notches"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	testing.expect(t,effect_script(&app,{"add_joint_set"}))
	empty := vs.effect_id
	testing.expect(t,effect_script(&app,{"fill_joints","1"}))
	d := effect_read(vs,vs.effect_id)
	if !testing.expect(t,len(d.sets)==1 && effect_verify(vs)) { return }
	testing.expect_value(t,d.sets[0].count,u32(2))
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}) && vs.effect_id==empty)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	// A selection must not restrict the scan, property edits or assignments.
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=3}))
	radii := [3]f64{0.5,1,0.2}
	for kind,k in ([3]string{"fillet","bump","crush_rib"}) {
		testing.expect(t,effect_script(&app,{"joint_type","1",kind}))
		testing.expect(t,effect_script(&app,{"effect_clear","1"}))
		testing.expect(t,effect_script(&app,{"fill_joints","1"}))
		d = effect_read(vs,vs.effect_id)
		testing.expect(t,effect_verify(vs) && d.sets[0].count==2)
		if k==1 { testing.expect_value(t,effect_values(d.sets[0]),[3]f64{1,0.7,1.5}) }
		for it in vs.items {
			if it.kind!=.Part { continue }
			slot := proj_pool_slot(&vs.proj_pool,it.proj_id)
			arcs := 0
			for lp in vs.proj_pool.loops[vs.proj_pool.loop_start[slot]:][:vs.proj_pool.loop_count[slot]] {
				segs := vs.proj_pool.segs[lp.seg_start:][:lp.seg_count]
				for seg,i in segs {
					testing.expect(t,draw_len(seg.p1-segs[(i+1)%len(segs)].p0)<1e-8 && draw_len(seg.p1-seg.p0)>1e-9)
					if seg.kind!=1 { continue }
					testing.expect(t,abs(seg.radius-radii[k])<1e-9)
					arcs += 1
				}
			}
			testing.expect_value(t,arcs,2)
		}
	}
	testing.expect(t,effect_script(&app,{"joint_filter","1","tabs"}))
	d = effect_read(vs,vs.effect_id)
	testing.expect(t,d.sets[0].count==1 && vs.items[3].proj_id==effect_source(vs,vs.items[3].proj_id))
	testing.expect(t,effect_script(&app,{"add_joint_set"}))
	testing.expect(t,effect_script(&app,{"joint_filter","2","notches"}))
	testing.expect(t,effect_script(&app,{"joint_type","2","bump"}))
	testing.expect(t,effect_script(&app,{"fill_joints","2"}))
	tab := vs.items[2].proj_id
	for values in ([3][3]string{{"0.35","0.8","1"},{"0.9","2","0"},{"0.6","2.5","1.3"}}) {
		testing.expect(t,effect_script(&app,{"effect_bump_params","2",values[0],values[1],values[2]}))
		d = effect_read(vs,vs.effect_id)
		testing.expect(t,effect_verify(vs) && d.sets[0].count==1 && d.sets[1].count==1)
		testing.expect(t,vs.items[2].proj_id==tab && vs.items[3].proj_id!=effect_source(vs,vs.items[3].proj_id))
	}
	before := vs.effect_id
	testing.expect(t,!effect_script(&app,{"effect_bump_params","2","-1","1","1"}) && vs.effect_id==before)
	testing.expect(t,effect_script(&app,{"joint_filter","2","slots"}))
	testing.expect(t,!effect_script(&app,{"joint_type","2","bump"}))
	testing.expect(t,!effect_script(&app,{"joint_type","2","crush_rib"}))
}

@(test)
joint_features_panel_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	vs := &app.vector_space
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="tab_slots"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	pid,ti,found := panel_find_view(app.panels,.Joint_Features)
	if !testing.expect(t,found) { return }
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
	for label in ([4]string{"Slots (","Tabs (","Notches (","EFFECTS"}) {
		testing.expect(t,find(app.ui.root,label)==nil)
	}
	testing.expect(t,app_execute_command(&app,Cmd_Select_Tab{panel_id=pid,tab_idx=ti}))
	app_gui_frame(&app,input)
	add := find(app.ui.root,"Add new set")
	if !testing.expect(t,add!=nil) { return }
	source := vs.items[3].proj_id
	click(&app,rect_center(add.rect))
	app_gui_frame(&app,input)
	if !testing.expect(t,find(app.ui.root,"Joints (0)")!=nil && !app.tab_slots.valid && vs.items[3].proj_id==source) { return }
	filter := find(app.ui.root,"Slots")
	feature := find(app.ui.root,"Bump")
	if !testing.expect(t,filter!=nil && feature!=nil && filter.rect.y0<feature.rect.y0) { return }
	click(&app,rect_center(filter.rect))
	app_gui_frame(&app,input)
	testing.expect(t,find(app.ui.root,"Bump")==nil && find(app.ui.root,"Crush rib")==nil)
	testing.expect(t,len(effect_read(vs,vs.effect_id).corners)==0)
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Box,id=1,box={min={-1000,-1000},max={1000,1000}}}))
	testing.expect(t,!app.tab_slots.valid && vs.items[3].proj_id!=source && effect_verify(vs))
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Clear,id=1}) && vs.items[3].proj_id==source)
	app_gui_frame(&app,input)
	fill := find(app.ui.root,"Fill with valid joints")
	if !testing.expect(t,fill!=nil) { return }
	start := app.undo_cursor
	click(&app,rect_center(fill.rect))
	app_gui_frame(&app,input)
	if !testing.expect(t,find(app.ui.root,"Joints (1)")!=nil && app.undo_cursor==start+1 && vs.items[3].proj_id!=source) { return }
	source = effect_source(vs,vs.items[3].proj_id)
	tabs := find(app.ui.root,"Tabs")
	if !testing.expect(t,tabs!=nil) { return }
	click(&app,rect_center(tabs.rect))
	app_gui_frame(&app,input)
	for label in ([2]string{"Bump","Crush rib"}) {
		button := find(app.ui.root,label)
		if !testing.expect(t,button!=nil) { return }
		click(&app,rect_center(button.rect))
		app_gui_frame(&app,input)
		testing.expect(t,find(app.ui.root,"Joints (0)")!=nil && vs.items[3].proj_id==source)
		testing.expect(t,find(app.ui.root,"Both")==nil && find(app.ui.root,"Left")==nil && find(app.ui.root,"Right")==nil)
		testing.expect(t,(find(app.ui.root,"Distance")!=nil)==(label=="Crush rib"))
		testing.expect(t,(find(app.ui.root,"Width")!=nil)==(label=="Bump"))
	}
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	app.fx.id = 1
	app_gui_frame(&app,input)
	title := find(app.ui.root,"Joint feature set")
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
	field := find(app.ui.root,"Joints (1)")
	if !testing.expect(t,field!=nil) { return }
	initial := rect_height(field.parent.rect)
	testing.expect(t,app_execute_command(&app,Cmd_Resize_Part_List{height_em=5,field_id=1}))
	app_gui_frame(&app,input)
	testing.expect(t,rect_height(field.parent.rect)>initial)
	testing.expect(t,app_execute_command(&app,Cmd_Resize_Part_List{height_em=2,field_id=1}))
	app_gui_frame(&app,input)
	click(&app,{field.rect.x0+8,field.rect.y0+6})
	testing.expect(t,app.fx.picking)
	d := effect_read(vs,vs.effect_id)
	for c in d.corners {
		if c.owner != 1 { continue }
		p,_ := effect_world_span(vs,c,3,nil,false)
		vs.pan_mm = Vec2_f64{120,120}-p
		click(&app,vector_mm_to_screen(vs,app.ui.vector_rect,p))
		break
	}
	d = effect_read(vs,vs.effect_id)
	testing.expect(t,d.sets[0].count==0 && vs.items[3].proj_id==source)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	before := app.undo_cursor
	testing.expect(t,app_execute_command(&app,Cmd_Effect{action=.Box,id=1,remove=true,box={min={-1000,-1000},max={1000,1000}}}))
	testing.expect(t,app.undo_cursor == before+1 && vs.items[3].proj_id == source)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	d = effect_read(vs,vs.effect_id)
	testing.expect_value(t,d.sets[0].count,u32(1))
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
	counted := make(map[Joint_Target]bool,context.temp_allocator)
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
		vertex := effect_vertex(c,int(lp.seg_count))
		if vertex >= int(lp.seg_count) || pp.segs[int(lp.seg_start)+vertex].p0 != c.key.point { return false }
		if c.owner == 0 { continue }
		e := effect_find(&d,c.owner)
		if e == nil || e.set_id==0 && e.group!=c.key.group || !effect_accepts(e^,c) { return false }
		if effect_count_target(e,c,&counted) { counts[e.id] += 1 }
	}
	last := u32(0)
	for &e in d.sets {
		if e.set_id==0 && e.group not_in items || e.id <= last || !effect_valid(&e) || e.count != counts[e.id] { return false }
		last = e.id
	}
	return true
}
