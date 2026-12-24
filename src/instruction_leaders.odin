package main

import "core:math"

// A leader selection is local to a single selected canvas label. Ordinals
// start at one so zero always means the whole label.
instr_selected_callout :: proc(s: ^Instr_State) -> int {
	if len(s.selected) == 1 {
		for id in s.selected {
			if id>>32!=1 { return -1 }
			if i := property_slot(s,id); i>=0 && s.objects[i].kind==.Callout { return i }
		}
	}
	return -1
}

instr_offset_valid :: proc(d: Vec2_f64) -> bool {
	return math.abs(d.x) <= 1e7 && math.abs(d.y) <= 1e7
}

instr_leader_at :: proc(sp: ^String_Pool,link: Instr_Callout,n: int) -> (Instr_Callout,bool) {
	if n < 1 || n > instr_dot_count(sp,link) { return {},false }
	x := link
	if n > 1 {
		it := instr_callout_dots(sp,x)
		it.pos = (n-2)*instr_dot_size(x)
		if !instr_next_dot(&it,&x) { return {},false }
	}
	return x,true
}

instr_select_leader :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	i := instr_selected_callout(s)
	if i < 0 { return false }
	x := instr_callout(s.objects[i])
	if s.objects[i].arrow_hidden && c.id!=0 { return false }
	n := instr_dot_count(&app.vector_space.str_pool,x)
	if int(c.id) > n { return false }
	s.leader = int(c.id)
	if s.leader == 0 { return true }
	if c.keep {
		s.edit = {canvas=true,mode=.Move,leader_drag=true,valid=true,start={c.delta.x,c.delta.y}}
	}
	app_set_status(app,"Leader %d of %d · Drag dot to offset · Esc for label",s.leader,n)
	return true
}

instr_current_leader :: proc(app: ^App_State) -> (slot,at: int,member: Instr_Callout,ok: bool) {
	s,sp := &app.instr,&app.vector_space.str_pool
	slot = instr_selected_callout(s)
	if slot<0 || s.objects[slot].arrow_hidden { return }
	link := instr_callout(s.objects[slot])
	at = s.leader
	if at==0 && link.extra==0 { at = 1 }
	member,ok = instr_leader_at(sp,link,at)
	return
}

instr_leader_fits :: proc(app: ^App_State,o: Instr_Object,member: Instr_Callout) -> bool {
	if member.offset=={} { return true }
	if !instr_offset_valid(member.offset) { return false }
	instr_resolve_maps(app)
	j,found := app.instr.usage.order[member.parent]
	if !found { return false }
	_,visible := instr_callout_anchor(app,app.instr.views[j],member,instr_object_center(o),true)
	return visible
}

property_set_pointer :: proc(app: ^App_State,o: Instr_Object,x: ^Instr_Callout,k: Property_Key,v: Property_Value) -> bool {
	old := x.offset
	if v.text=="reset" { x.offset = {} }
	else { x.offset[k==.Pointer_X ? 0 : 1] = v.n }
	return old==x.offset || instr_leader_fits(app,o,x^)
}

// An object contributes one Inspector row even when its pointers differ.
// Keep secondary dots temporary until the entire selection validates.
property_pointer_plan :: proc(app: ^App_State,o: Instr_Object,req: ^Property_Request,at: int) -> (change: Property_Change,ok: bool) {
	sp := &app.vector_space.str_pool
	x := instr_callout(o)
	count := instr_dot_count(sp,x)
	if at>count { return }
	axis := req.key==.Pointer_X ? 0 : 1
	change.object = o
	it := instr_callout_dots(sp,x)
	extra_changed := false
	if count>1 && at!=1 { change.dots = make([]Instr_Dot,count-1,context.temp_allocator) }
	for n := 1; n<=count; n+=1 {
		if n>1 && !instr_next_dot(&it,&x) { return }
		if at==0 || at==n {
			old := x.offset
			v,valid := property_parse(req.key,req.text,{n=old[axis]})
			if !valid || !property_set_pointer(app,o,&x,req.key,v) { return }
			if x.offset!=old {
				if n==1 { instr_set_callout(&change.object,x) }
				else { extra_changed = true }
			}
		}
		if at==1 { break }
		if n>1 { change.dots[n-2] = {x.key,x.anchor,x.offset} }
	}
	if !extra_changed { change.dots = nil }
	return change,true
}

instr_edit_leader :: proc(app: ^App_State,action: Instr_Action,delta: Vec2_f64) -> bool {
	s,sp := &app.instr,&app.vector_space.str_pool
	i,at,member,ok := instr_current_leader(app)
	if !ok { return false }
	o := &s.objects[i]
	link := instr_callout(o^)
	n := instr_dot_count(sp,link)
	if action == .Remove_Leader {
		if n < 2 { app_set_status(app,"Select the label to delete the last leader"); return false }
	} else {
		offset := action == .Reset_Leader ? Vec2_f64{} : member.offset+delta
		if offset == member.offset { return true }
		member.offset = offset
		if !instr_leader_fits(app,o^,member) {
			app_set_status(app,"Keep the endpoint inside its step")
			return false
		}
	}
	if at == 1 && action != .Remove_Leader {
		// The inline endpoint has no effect on the shared pool record.
		instr_set_callout(o,member)
		s.changed = true
		return true
	}
	// Repack in order, promoting the next member if the inline dot was removed.
	dots := make([dynamic]Instr_Dot,0,n,context.temp_allocator)
	x := link
	it := instr_callout_dots(sp,x)
	for k := 1; ; k += 1 {
		if k != at || action != .Remove_Leader {
			if k == at { x.offset = member.offset }
			append(&dots,Instr_Dot{x.key,x.anchor,x.offset})
		}
		if !instr_next_dot(&it,&x) { break }
	}
	link.key,link.anchor,link.offset = dots[0].key,dots[0].anchor,dots[0].offset
	instr_pack_callout(app,o,link,dots[1:])
	s.changed = true
	if action == .Remove_Leader {
		s.leader = 0
		app_set_status(app,"Removed leader · %d remaining",len(dots))
	}
	return true
}

// Retain the first label exactly. Use the same placement search as creation
// for the others without changing any target, even if it is currently hidden.
instr_ungroup_callouts :: proc(app: ^App_State) -> bool {
	s,sp := &app.instr,&app.vector_space.str_pool
	index := instr_selected_callout(s)
	if index < 0 { return false }
	original := s.objects[index]
	link := instr_callout(original)
	if link.extra == 0 { return false }
	instr_resolve_maps(app)
	j,found := s.usage.order[link.parent]
	if !found { return false }
	v := s.views[j]
	a := context.temp_allocator
	layout := callout_layout(a)
	layout.mask = new(Callout_Mask,a)
	art := 0
	links := make([]int,len(s.objects),a)
	page := instr_page(s,v.page)
	sheet: Instr_Object
	if page != nil { sheet = page^; page = &sheet }
	for o,i in s.objects {
		if o.page != v.page || o.kind == .Page { continue }
		if o.kind != .Callout { links[i],art = art,i+1; continue }
		x := instr_callout(o)
		if x.parent != v.id { continue }
		it := instr_callout_dots(sp,x)
		for {
			dot,visible := instr_callout_anchor(app,v,x,instr_object_center(o),false)
			if !visible { dot = instr_object_center(o) }
			callout_reserve(&layout,o,dot)
			if i == index || !instr_next_dot(&it,&x) { break }
		}
	}
	callout_background(app,j,layout.mask,page,art,links)
	it := instr_callout_dots(sp,link)
	x := link
	for instr_next_dot(&it,&x) {
		dot,visible := instr_callout_anchor(app,v,x,instr_object_center(original),false)
		if visible { callout_block_dot(&layout,dot) }
		append(&layout.targets,Callout_Target{link=x,dot=dot,hidden=!visible})
	}
	instr_pack_callout(app,&s.objects[index],link,nil)
	b := instr_object_bounds(original)
	h := (b.max-b.min)*0.5
	fallback := 0
	for &job,k in layout.targets {
		o := original
		s.next_object += 1
		o.id = s.next_object
		pos: Vec2_f64
		placed := false
		if !job.hidden {
			pos,placed = instr_callout_position(&layout,v,layout.targets[k:k+1],page,h)
		}
		if !placed {
			// Do not discard a target just because the step is crowded.
			fallback += 1
			pos = instr_object_center(original)
			stride := 2*h.y+2
			pos.y += f64(fallback)*stride
			if page != nil {
				size := instr_paper(page.format)
				rows := max(1,int(size.y/stride))
				col := (fallback-1)/rows
				pos.x += f64(col)*(2*h.x+2)
				if pos.y+h.y > page.pos.y+size.y {
					pos.y = page.pos.y+h.y+math.mod(pos.y-page.pos.y-h.y,f64(rows)*stride)
				}
			}
		}
		o.pos = pos-instr_object_half(o)
		o.callout_paper = o.callout_paper || callout_coverage(layout.mask,pos,h) > 0
		instr_pack_callout(app,&o,job.link,nil)
		append(&s.objects,o)
		s.selected[instr_object_id(o)] = true
		dot,visible := instr_callout_anchor(app,v,job.link,pos,false)
		callout_reserve(&layout,o,visible ? dot : pos)
	}
	s.changed,s.leader = true,0
	app_set_status(app,"Ungrouped %d callouts · %d need manual placement",len(layout.targets)+1,fallback)
	return true
}

// Give the nearest dot priority over a line that passes through it. A line
// click selects the same leader without moving the dot to the pointer.
instr_pick_leader :: proc(app: ^App_State,input: UI_Input,handles_only := false) -> bool {
	s,c := &app.instr,&app.instr.board
	if input.ctrl || input.shift || app.draw.parts_only || c.zoom <= 0 { return false }
	i := instr_selected_callout(s)
	if i < 0 { return false }
	o := s.objects[i]
	if o.arrow_hidden { return false }
	x := instr_callout(o)
	instr_resolve_maps(app)
	j,ok := s.usage.order[x.parent]
	if !ok { return false }
	it := instr_callout_dots(&app.vector_space.str_pool,x)
	mouse := canvas_world({c.rect.x0,c.rect.y0},c.pan,c.zoom,input.mouse_pos)
	best_dot,best_line := max(7.0/f64(c.zoom),CALLOUT_RADIUS),4.0/f64(c.zoom)
	dot,line := 0,0
	for n := 1; ; n += 1 {
		if p,visible := instr_callout_anchor(app,s.views[j],x,instr_object_center(o),false); visible {
			if dist := draw_len(mouse-p); dist < best_dot { dot,best_dot = n,dist }
			if dot == 0 {
				d := instr_callout_leader(o,p).b-p
				t := clamp(draw_dot(mouse-p,d)/max(1e-12,draw_dot(d,d)),0,1)
				if dist := draw_len(mouse-p-t*d); dist < best_line { line,best_line = n,dist }
			}
		}
		if !instr_next_dot(&it,&x) { break }
	}
	if dot == 0 && (handles_only || line == 0) { return false }
	app_push_command(app,Cmd_Instr{action=.Select_Leader,id=u32(dot != 0 ? dot : line),
	                             keep=dot != 0 && !input.mouse_left_up,delta={input.mouse_pos.x,input.mouse_pos.y,0}})
	return true
}
