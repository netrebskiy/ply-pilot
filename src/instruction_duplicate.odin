package main

import "core:slice"
import "core:mem"

instr_copying :: proc(e: ^Instr_Edit) -> bool {
	return len(e.copies)>0 || len(e.step_copies)>0
}

instr_can_copy_canvas :: proc(s: ^Instr_State,marks: []int) -> bool {
	if len(s.selected)==0 { return false }
	for id in s.selected { if instr_is_map(id) { return false } }
	for i in marks { if s.objects[i].kind == .Page { return false } }
	return true
}

// Open one gap after the last source. All source indices remain valid because
// the gap is after them, regardless of the order in which they were selected.
instr_duplicate_steps :: proc(s: ^Instr_State) -> map[u32]u32 {
	indices := s.edit.step_copies
	if len(indices)==0 { return nil }
	at := indices[len(indices)-1]+1
	n := len(s.views)
	resize(&s.views,n+len(indices))
	copy(s.views[at+len(indices):],s.views[at:n])
	remap := make(map[u32]u32,len(indices),context.temp_allocator)
	deltas := make(map[u32]u32,context.temp_allocator)
	for i,j in indices {
		v := s.views[i]
		source := v.id
		s.next_id += 1
		v.id,v.step = s.next_id,s.next_id
		instr_invalidate_bounds(s,v.id)
		if instr_inherit_base(s,v.id,source) { deltas[source] = v.id }
		remap[source] = v.id
		s.views[at+j] = v
		s.selected[u64(v.id)] = true
	}
	// Copy only local pose changes. The shared base stays independently editable.
	if len(deltas)>0 {
		for i in 0..<len(s.overrides) {
			o := s.overrides[i]
			if id,ok := deltas[o.view]; ok { o.view = id; instr_append_override(s,o) }
		}
	}
	for i in 0..<len(s.details) {
		d := s.details[i]
		if id,ok := remap[d.view]; ok { d.view = id; append(&s.details,d) }
	}
	if len(s.labels)!=0 { _ = instr_import_labels(s) }
	s.anchor = at+len(indices)-1
	instr_activate(s,s.anchor)
	s.usage.valid,s.usage.mapped = false,false
	return remap
}

// Store source indices until placement. A cancelled gesture allocates no
// permanent IDs and never appends anything to the document.
instr_duplicate_begin :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if c.canvas {
		marks := instr_marks(s)
		if app.draw.tool == .Nodes || !instr_can_copy_canvas(s,marks) { return false }
		steps := make([dynamic]int,context.temp_allocator)
		if len(marks)<len(s.selected) {
			for v,i in s.views { if s.selected[u64(v.id)] { append(&steps,i) } }
			if len(steps)+len(marks)!=len(s.selected) || len(steps)>int(max(u32)-s.next_id) { return false }
		}
		if !instr_edit_begin(app,{mode=.Move,canvas=true,delta=c.delta}) { return false }
		copies := make([dynamic]int,0,len(marks),context.temp_allocator)
		for i in marks {
			append(&copies,i)
			o := s.objects[i]
			if symbol_has_pointer(o) && !s.selected[1<<32|u64(o.pointer_id)] {
				if slot := symbol_pointer_slot(s,o); slot>=0 { append(&copies,slot) }
			}
		}
		if len(steps)>0 {
			s.edit.step_copies = slice.clone(steps[:],app.allocator)
			for o,i in s.objects {
				if o.kind==.Callout && s.selected[u64(instr_callout(o).parent)] && !s.selected[instr_object_id(o)] {
					append(&copies,i)
				}
			}
		}
		if len(copies)>0 { s.edit.copies = slice.clone(copies[:],app.allocator) }
		s.leader = 0
		return true
	}
	if !instr_has_rope(s) || app.draw.parts_only { return false }
	sources := make([dynamic]int,context.temp_allocator)
	n := 0
	for d,i in s.details {
		if !rope_selected(s,d) || rope_hidden(d) { continue }
		append(&sources,i)
		n += len(rope_path(s,d))
	}
	if n == 0 { return false }
	s.highlight_mode = .Off
	s.edit = {mode=.Move,rope=true,valid=true,start=c.delta.xy,timer=timer_start(),
	          was_editing_rope=s.rope_nodes,allocator=app.allocator,path=make([dynamic]Rope_Knot,n,app.allocator),
	          copies=slice.clone(sources[:],app.allocator)}
	s.rope_nodes = false
	rope_copy_move(s,{})
	return true
}

instr_duplicate_commit :: proc(app: ^App_State) {
	s := &app.instr
	if s.edit.canvas {
		clear(&s.selected)
		steps := instr_duplicate_steps(s)
		remap := make(map[u32]u32,context.temp_allocator)
		for i,j in s.edit.copies {
			if s.objects[i].kind==.Arrow { remap[s.objects[i].id] = s.next_object+u32(j)+1 }
		}
		for i in s.edit.copies {
			o := s.objects[i]
			if symbol_has_pointer(o) { o.pointer_id = remap[o.pointer_id] }
			s.next_object += 1
			o.id = s.next_object
			if o.kind==.Callout {
				x := instr_callout(o)
				if parent,ok := steps[x.parent]; ok {
					x.parent = parent
					mem.copy(&o.text[0],&x,size_of(x))
					// The parent moves the label once through instr_follow_callouts.
					append(&s.objects,o)
					continue
				}
			}
			append(&s.objects,o)
			s.selected[instr_object_id(o)] = true
		}
		return
	}
	focus := s.rope_edit
	app_clear_part_selection(app)
	rope_clear_selection(s)
	start := len(s.knots)
	append(&s.knots,..s.edit.path[:])
	for i in s.edit.copies {
		d := s.details[i]
		d.key = u64(start)
		start += len(rope_path(s,d))
		rope_assign_id(s,&d)
		append(&s.details,d)
		s.rope_ids[rope_id(d)] = true
		if i+1 == focus || s.rope_edit == 0 { s.rope_edit = len(s.details) }
	}
}

// The board and its 3D tiles share the same draw order. Extra bounds slots
// preview the moving copies while the original steps retain their own slots.
instr_canvas_view :: proc(s: ^Instr_State,slot: int) -> (v: Instr_View,index,bounds: int,moving: bool) {
	j := slot-len(s.board.visible)
	if j>=0 {
		index,bounds,moving = s.edit.step_copies[j],len(s.views)+j,true
	} else {
		index = s.board.visible[slot]
		bounds = index
		moving = len(s.edit.step_copies)==0 && s.selected[u64(s.views[index].id)]
	}
	v = property_step(s,s.views[index])
	if moving && instr_preview_placement(&s.edit) { instr_place_view(s.edit.placement,&v) }
	return
}

// The normal canvas transform previews the moving selection. Draw a second,
// unselected instance at each source position for the duration of Shift+D.
instr_stationary_count :: proc(s: ^Instr_State) -> int {
	return s.edit.canvas ? len(s.edit.copies) : 0
}

instr_preview_object :: proc(s: ^Instr_State,i: int) -> (Instr_Object,int) {
	n := instr_stationary_count(s)
	if i >= n { return s.objects[i-n],i-n }
	index := s.edit.copies[i]
	o := s.objects[index]
	o.id = s.next_object+1+u32(i)
	return o,index
}

rope_copy_move :: proc(s: ^Instr_State,shift: Vec3_f64) {
	at := 0
	for index in s.edit.copies {
		for knot in rope_path(s,s.details[index]) {
			k := knot
			for &p in k.p { p += shift }
			s.edit.path[at] = k
			at += 1
		}
	}
}

// The moving spans occupy one contiguous range in each retained viewport.
rope_copy_lines :: proc(s: ^Instr_State,out: [][4]Vec4) {
	at,j := 0,0
	for index in s.edit.copies {
		d := s.details[index]
		n := len(rope_path(s,d))
		path := s.edit.path[at:][:n]
		at += n
		first,limit := rope_range(path,d)
		for i in first..<limit {
			out[j] = instr_rope_line(path,i,d)
			j += 1
		}
	}
}
