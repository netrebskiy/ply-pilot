package main

import "core:mem"
import "core:slice"

// Disposable results. Only saved visibility, view order and Arrange placements own facts.
Instr_Usage :: struct {
	allocator: mem.Allocator,
	valid,mapped: bool,
	ranks_dirty: bool,
	ranked_parts: u64,
	first: [dynamic]u32,
	revision: u64,
	pages: [dynamic]Instr_Page_Map,
	head,order: map[u32]int,
	next: [dynamic]int,
	owner: [dynamic]u32, // occurrence index + 1 for each physical Arrange slot
	placement: map[u64]int,
	linked_placement: map[u32]int,
	styles: map[u64]int,
	removed: map[u64]int,
	missing,problem_step,problem_body: int,
}

Instr_Sheet :: struct {
	id: u32,
	rank: u16,
	first: int,
	size,corner,dim,tab: Vec2_f64,
	max_scale: f64,
	key: u64,
	line_start,line_end,fill_start,fill_end: int,
	gpu_epoch: u64,
	spans: [Map_Ink]K3_Range,
	curvature: [Map_Ink]f32,
}
Instr_Page_Map :: struct {
	sheets: [dynamic]Instr_Sheet,
	lines: [dynamic]Instr_Stroke,
	fills: [dynamic]Instr_Map_Fill,
	labels: [dynamic]Instr_Map_Label,
	needed: map[u64]bool,
	first: int,
	ready: bool,
}

instr_usage_init :: proc(u: ^Instr_Usage,a: mem.Allocator) {
	u.allocator = a
	u.first = make([dynamic]u32,a)
	u.pages = make([dynamic]Instr_Page_Map,a)
	u.head = make(map[u32]int,a)
	u.order = make(map[u32]int,a)
	u.next = make([dynamic]int,a)
	u.owner = make([dynamic]u32,a)
	u.placement = make(map[u64]int,a)
	u.linked_placement = make(map[u32]int,a)
	u.styles = make(map[u64]int,a)
	u.removed = make(map[u64]int,a)
}

instr_clear_maps :: proc(u: ^Instr_Usage) {
	for p in u.pages {
		delete(p.sheets)
		delete(p.lines)
		delete(p.fills)
		delete(p.labels)
		delete(p.needed)
	}
	clear(&u.pages)
	clear(&u.head)
	clear(&u.order)
	clear(&u.placement)
	clear(&u.linked_placement)
	clear(&u.styles)
	clear(&u.removed)
	u.missing = 0
}

instr_usage_destroy :: proc(u: ^Instr_Usage) {
	instr_clear_maps(u)
	delete(u.pages)
	delete(u.first)
	delete(u.head)
	delete(u.order)
	delete(u.next)
	delete(u.owner)
	delete(u.placement)
	delete(u.linked_placement)
	delete(u.styles)
	delete(u.removed)
}

instr_shown :: proc(s: ^Instr_State,id: u32,key: u64) -> bool {
	o,_ := instr_override(s,id,key)
	return o.visibility != BODY_FLAG_HIDDEN
}

instr_update_use :: proc(s: ^Instr_State,i: int) {
	u := &s.usage
	u.ranks_dirty = true
	u.first[i] = 0
	for v in s.views {
		if v.unnumbered || !instr_shown(s,v.id,s.keys[i]) { continue }
		u.first[i] = v.id
		break
	}
}

instr_resolve_usage :: proc(app: ^App_State) {
	s := &app.instr
	u := &s.usage
	if u.valid { return }
	snap := app_get_snapshot(app)
	resize(&u.first,len(s.keys))
	for &id,i in u.first {
		id = 0
		if !brep_body_is_flat_only(&snap.model,u32(i)) { instr_update_use(s,i) }
	}
	u.valid = true
}

instr_on_sheet :: proc(vs: ^Vector_Space_State,it: ^Flat_Item) -> bool {
	if it.host_sheet_id == FLAT_ITEM_NONE || it.missing || it.ephemeral || it.overhang_warn { return false }
	host := vector_space_find_by_id(vs,it.host_sheet_id)
	return host >= 0 && vs.items[host].kind == .Sheet && !vs.items[host].ephemeral
}

// Send Flat can give every copy the same source body. Allocate real cutouts
// once, in printed order, independently of page numbers and sheet lettering.
// A negative slot means stock was attempted but no safe match was available.
Instr_Cut :: struct { slot,step: int } // both one-based, zero means absent

instr_assign_cuts :: proc(app: ^App_State,model: ^BRP0_Model,linked: ^map[u32]int = nil) -> []Instr_Cut {
	s,vs := &app.instr,&app.vector_space
	a := context.temp_allocator
	cuts := make([]Instr_Cut,len(s.keys),a)
	order := make(map[u32]int,a)
	for v,i in s.views { if !v.unnumbered { order[v.id] = i+1 } }
	if s.manual_maps {
		for d in s.details {
			if d.kind != .Used { continue }
			step := order[d.view]
			if i,ok := s.body_index[d.key]; ok && step != 0 && (cuts[i].step == 0 || step < cuts[i].step) {
				cuts[i].step = step
			}
		}
	} else {
		instr_resolve_usage(app)
		for id,i in s.usage.first { cuts[i].step = order[id] }
	}

	Stock :: struct { family: int, id: u32, slot: int }
	stock := make([dynamic]Stock,0,len(vs.items),a)
	for &it,i in vs.items {
		if it.kind != .Part || it.ephemeral { continue }
		b := it.source_body_id
		if int(b) >= len(cuts) || brep_body_is_flat_only(model,b) { continue }
		if it.source_comp_idx != model.bodies[b].component_idx { cuts[b].slot = -1; continue }
		// An unplaced representative is a shortage for every shown copy.
		// Components never sent to Arrange have no sheet-map obligation.
		for member := b; cuts[member].slot == 0; member = s.next_instance[member] {
			cuts[member].slot = -1
		}
		if !instr_on_sheet(vs,&it) { continue }
		family := s.next_instance[b] == b ? -1-int(b) : int(it.source_comp_idx)
		append(&stock,Stock{family,it.id,i})
	}
	slice.sort_by(stock[:],proc(x,y: Stock) -> bool {
		return x.family == y.family ? x.id < y.id : x.family < y.family
	})
	Request :: struct { step: int, body: u32 }
	requests := make([dynamic]Request,a)
	Pose :: struct { family: int, sheet: u32, pos: Vec2_f64, angle: f64 }
	seen := make(map[Pose]bool,a)
	for start := 0; start < len(stock); {
		end := start+1
		for end < len(stock) && stock[end].family == stock[start].family { end += 1 }
		group := stock[start:end]
		start = end
		first := &vs.items[group[0].slot]
		b := first.source_body_id
		clear(&requests)
		for {
			cuts[b].slot = -1
			step := cuts[b].step
			append(&requests,Request{step == 0 ? max(int) : step,b})
			b = s.next_instance[b]
			if b == first.source_body_id { break }
		}
		// Coincident duplicates are not two usable cutouts. Distinct
		// source links take precedence over interchangeable copies.
		ambiguous,direct,mixed := false,false,false
		if len(group) > 1 {
			for part in group {
				it := &vs.items[part.slot]
				pos,angle := flat_item_world_pose(vs,it)
				pose := Pose{part.family,it.host_sheet_id,pos,angle}
				if seen[pose] { ambiguous = true; break }
				seen[pose] = true
				if it.source_body_id != b { direct = true }
				if it.part_group_id != first.part_group_id { mixed = true }
			}
		}
		if ambiguous { continue }
		// A callout needs an ID, while a sheet mark consumes a physical cut.
		// Interchangeable cuts in one Arrange group share the same live ID.
		if linked != nil && !mixed && s.next_instance[b] != b {
			linked^[first.source_comp_idx] = group[0].slot
		}
		if direct || mixed {
			// Preserve unambiguous body links. Only spare copies from
			// the same Arrange part group can supply other occurrences.
			n := 0
			for part in group {
				c := &cuts[vs.items[part.slot].source_body_id]
				if c.slot == -1 { c.slot = part.slot+1 }
				else if mixed { c.slot = -2 }
				else { group[n] = part; n += 1 }
			}
			if n == 0 { continue }
			group = group[:n]
		}
		slice.sort_by(requests[:],proc(x,y: Request) -> bool {
			return x.step == y.step ? x.body < y.body : x.step < y.step
		})
		for request in requests {
			if len(group) == 0 { break }
			if cuts[request.body].slot > 0 { continue }
			cuts[request.body].slot = group[0].slot+1
			group = group[1:]
		}
	}
	return cuts
}

// Rank by first printed use. Stable item IDs break ties independently of
// previous numbering, so moving a step back also restores the original IDs.
instr_rank_sheets :: proc(app: ^App_State) -> bool {
	s,vs := &app.instr,&app.vector_space
	u := &s.usage
	if len(s.views) == 0 || len(vs.sheet_slots) == 0 { return false }
	if len(vs.sheet_slots) == 1 && vs.items[vs.sheet_slots[0]].sheet_rank == 0 { return false }
	snap := app_get_snapshot(app)
	if snap == nil { return false }
	if !u.ranks_dirty && u.valid && u.ranked_parts == vs.parts_revision && s.generation == snap.generation { return false }
	instr_prepare(app,snap)
	instr_resolve_usage(app)
	u.ranks_dirty = false
	u.ranked_parts = vs.parts_revision
	a := context.temp_allocator
	earliest := make(map[u32]int,a)
	for cut in instr_assign_cuts(app,&snap.model) {
		if cut.slot <= 0 || cut.step == 0 { continue }
		id := vs.items[cut.slot-1].host_sheet_id
		if prev := earliest[id]; prev == 0 || cut.step < prev { earliest[id] = cut.step }
	}
	Sheet :: struct { slot,step: int, id: u32 }
	sheets := make([]Sheet,len(vs.sheet_slots),a)
	for slot,i in vs.sheet_slots {
		id := vs.items[slot].id
		step := earliest[id]
		sheets[i] = {slot,step == 0 ? max(int) : step,id}
	}
	slice.sort_by(sheets,proc(x,y: Sheet) -> bool {
		return x.step == y.step ? x.id < y.id : x.step < y.step
	})
	changed := false
	for sh,i in sheets {
		if vs.items[sh.slot].sheet_rank == u16(i) { continue }
		vs.items[sh.slot].sheet_rank = u16(i)
		changed = true
	}
	if changed {
		// Overhanging parts persist their host rank plus one.
		for &it in vs.items {
			if it.kind == .Part && it.overhang_warn {
				if k := vector_space_find_by_id(vs,it.host_sheet_id); k >= 0 { it.sheet_rank = vs.items[k].sheet_rank+1 }
			}
		}
		vs.revision += 1
		vector_update_part_ids(vs)
		u.ranked_parts = vs.parts_revision
		app.selection.valid,app.renderer.vectors_valid,app.vector_cache.links_valid = false,false,false
	}
	return changed
}

// One join for the complete manual, including when only one page is exported.
// Sheet members are linked by flat item index, in Arrange order.
instr_resolve_maps :: proc(app: ^App_State) {
	s,vs := &app.instr,&app.vector_space
	u := &s.usage
	snap := app_get_snapshot(app)
	instr_prepare(app,snap)
	if u.mapped && u.revision == vs.revision { return }
	instr_clear_maps(u)
	if app.k3.instructions_mode { instr_reset_map_refs(&app.k3) }
	u.revision,u.mapped = vs.revision,true
	for style,i in s.map_styles { u.styles[style.key] = i }
	resize(&u.pages,int(s.pages)+1)
	for &p in u.pages {
		p = {first=len(s.views),sheets=make([dynamic]Instr_Sheet,u.allocator),
		     fills=make([dynamic]Instr_Map_Fill,u.allocator),
		     lines=make([dynamic]Instr_Stroke,u.allocator),labels=make([dynamic]Instr_Map_Label,u.allocator),
		     needed=make(map[u64]bool,u.allocator)}
	}
	if len(s.views) == 0 || snap == nil { return }
	for v,i in s.views {
		u.order[v.id] = i
		if v.unnumbered { continue }
		p := &u.pages[v.page]
		p.first = min(p.first,i)
	}
	resize(&u.next,len(vs.items))
	resize(&u.owner,len(vs.items))
	for i := len(vs.items)-1; i >= 0; i -= 1 {
		u.owner[i] = 0
		it := &vs.items[i]
		if it.kind != .Part || !instr_on_sheet(vs,it) { continue }
		h := it.host_sheet_id
		if !s.maps_disabled {
			u.next[i] = u.head[h]
			u.head[h] = i+1
		}
	}
	cuts := instr_assign_cuts(app,&snap.model,&u.linked_placement)
	for cut,i in cuts {
		if cut.slot == 0 { continue }
		u.placement[s.keys[i]] = max(-1,cut.slot-1)
		if cut.slot > 0 { u.owner[cut.slot-1] = u32(i+1) }
	}
	// Part ID callouts still need the step order and Arrange placement lookup.
	if s.maps_disabled { return }
	seen := make(map[[2]u32]int,context.temp_allocator)
	add :: proc(app: ^App_State,seen: ^map[[2]u32]int,key: u64,index: int) {
		s,vs := &app.instr,&app.vector_space
		u := &s.usage
		page := s.views[index].page
		p := &u.pages[page]
		if p.needed[key] { return }
		item,ok := u.placement[key]
		if !ok || item < 0 {
			u.missing += 1
			u.problem_step,u.problem_body = instr_number(s,index).step,s.body_index[key]
			return
		}
		p.needed[key] = true
		u.removed[key] = index
		id := vs.items[item].host_sheet_id
		if at,exists := seen^[{page,id}]; exists {
			p.sheets[at].first = min(p.sheets[at].first,index)
			return
		}
		sheet := &vs.items[vector_space_find_by_id(vs,id)]
		size := flat_item_local_size_mm(vs,sheet)
		if min(size.x,size.y) <= 0 { return }
		seen^[{page,id}] = len(p.sheets)
		append(&p.sheets,Instr_Sheet{id=id,rank=sheet.sheet_rank,first=index,size=size})
	}
	if s.manual_maps {
		for d in s.details { if d.kind == .Used && !s.views[u.order[d.view]].unnumbered { add(app,&seen,d.key,u.order[d.view]) } }
	} else {
		for cut,i in cuts {
			if cut.step != 0 && cut.slot != 0 { add(app,&seen,s.keys[i],cut.step-1) }
		}
	}
	for &p in u.pages {
		if s.manual_maps {
			for &sh in p.sheets { sh.first = u.head[sh.id] }
		}
		slice.sort_by(p.sheets[:],proc(a,b: Instr_Sheet) -> bool {
			if a.first != b.first { return a.first < b.first }
			if a.rank != b.rank { return a.rank < b.rank }
			return a.id < b.id
		})
	}
	// A narrow sheet should keep its scale even on pages where it appears alone.
	scales: [Instr_Format]f64
	for &scale in scales { scale = max(f64) }
	for o in s.objects {
		if o.kind != .Page { continue }
		scale := instr_measure_maps(instr_paper(o.format),u.pages[o.page].sheets[:])
		scales[o.format] = min(scales[o.format],scale)
	}
	// A visibility or sheet edit can remove a selected map. Retain its
	// saved properties for when that sheet is needed on this page again.
	stale := make(map[u64]bool,context.temp_allocator)
	for key in s.selected { if instr_is_map(key) { stale[key] = true } }
	for o in s.objects {
		if o.kind != .Page { continue }
		p := &u.pages[o.page]
		paper := instr_paper(o.format)
		extent := instr_map_cells(paper,p.sheets[:],scales[o.format])
		for &sh in p.sheets {
			sh.max_scale = (paper.y-8)/(extent.y-4)
			sh.key = instr_map_id(o.id,sh.id)
			if stale[sh.key] && !instr_map_style(s,sh.key).hidden { delete_key(&stale,sh.key) }
			at := sh.corner+Vec2_f64{sh.dim.x,max(0,sh.dim.y-sh.tab.y)}
			append(&p.labels,Instr_Map_Label{at=at,size=sh.tab,rank=sh.rank})
		}
	}
	for key in stale { delete_key(&s.selected,key) }
}

instr_strip :: proc(size: Vec2_f64,percent: f32 = 100) -> f64 { return 8+size.x*0.115*(f64(percent)/100) }

instr_preview_maps :: proc(app: ^App_State) {
	s := &app.instr
	instr_resolve_maps(app)
	changes := len(s.usage.removed)
	for d in s.details {
		if d.kind != .Used { continue }
		i,found := s.usage.removed[d.key]
		if found && s.views[i].id == d.view { changes -= 1 } else { changes += 1 }
	}
	app_set_status(app,"%d map mark changes · %d unresolved · first conflicting page %d (0 = none) · labels preserved",changes,s.usage.missing,instr_map_conflict(app))
}
