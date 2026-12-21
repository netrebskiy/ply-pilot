package main

import "core:mem"
import "core:slice"

// Disposable results. Only saved visibility, view order and Arrange placements own facts.
Instr_Usage :: struct {
	allocator: mem.Allocator,
	valid,mapped: bool,
	first: [dynamic]u32,
	revision: u64,
	pages: [dynamic]Instr_Page_Map,
	head,order: map[u32]int,
	next: [dynamic]int,
	placement: map[u64]int,
	styles: map[u64]int,
	removed: map[u64]int,
	missing,problem_step,problem_body: int,
}

Instr_Sheet :: struct {
	id: u32,
	rank: u16,
	first: int,
	size,corner,dim,tab: Vec2_f64,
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
	u.placement = make(map[u64]int,a)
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
	delete(u.placement)
	delete(u.styles)
	delete(u.removed)
}

instr_shown :: proc(s: ^Instr_State,id: u32,key: u64) -> bool {
	o,_ := instr_override(s,id,key)
	return o.visibility != BODY_FLAG_HIDDEN
}

instr_update_use :: proc(s: ^Instr_State,i: int) {
	u := &s.usage
	u.first[i] = 0
	for v in s.views {
		if !instr_shown(s,v.id,s.keys[i]) { continue }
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
		p := &u.pages[v.page]
		p.first = min(p.first,i)
	}
	resize(&u.next,len(vs.items))
	for i := len(vs.items)-1; i >= 0; i -= 1 {
		it := &vs.items[i]
		if it.kind != .Part { continue }
		h := it.host_sheet_id
		host := h == FLAT_ITEM_NONE ? -1 : vector_space_find_by_id(vs,h)
		ok := h != FLAT_ITEM_NONE && host >= 0 && vs.items[host].kind == .Sheet && !it.overhang_warn
		if ok && !s.maps_disabled {
			u.next[i] = u.head[h]
			u.head[h] = i+1
		}
		if int(it.source_body_id) >= len(s.keys) { continue }
		key := s.keys[it.source_body_id]
		if it.source_comp_idx != snap.model.bodies[it.source_body_id].component_idx { ok = false }
		u.placement[key] = ok && !(key in u.placement) ? i : -1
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
			u.problem_step,u.problem_body = index+1,s.body_index[key]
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
		for d in s.details { if d.kind == .Used { add(app,&seen,d.key,u.order[d.view]) } }
	} else {
		instr_resolve_usage(app)
		for id,i in u.first {
			if id != 0 && s.keys[i] in u.placement { add(app,&seen,s.keys[i],u.order[id]) }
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
	// A visibility or sheet edit can remove a selected map. Retain its
	// saved properties for when that sheet is needed on this page again.
	stale := make(map[u64]bool,context.temp_allocator)
	for key in s.selected { if instr_is_map(key) { stale[key] = true } }
	for o in s.objects {
		if o.kind != .Page { continue }
		p := &u.pages[o.page]
		_ = instr_map_cells(instr_paper(o.format),p.sheets[:])
		for &sh in p.sheets {
			sh.key = instr_map_id(o.id,sh.id)
			if stale[sh.key] && !instr_map_style(s,sh.key).hidden { delete_key(&stale,sh.key) }
			at := sh.corner+Vec2_f64{sh.dim.x,max(0,sh.dim.y-sh.tab.y)}
			append(&p.labels,Instr_Map_Label{page=o.page,at=at,size=sh.tab,rank=sh.rank})
		}
	}
	for key in stale { delete_key(&s.selected,key) }
}

instr_strip :: proc(size: Vec2_f64) -> f64 { return 8+size.x*0.115 }

instr_preview_maps :: proc(app: ^App_State) {
	s := &app.instr
	instr_resolve_maps(app)
	changes := len(s.usage.removed)
	for d in s.details {
		if d.kind != .Used { continue }
		i,found := s.usage.removed[d.key]
		if found && s.views[i].id == d.view { changes -= 1 } else { changes += 1 }
	}
	app_set_status(app,"%d map mark changes · %d unresolved · first conflicting page %d (0 = none) · labels preserved",changes,s.usage.missing,instr_map_conflict(s))
}
