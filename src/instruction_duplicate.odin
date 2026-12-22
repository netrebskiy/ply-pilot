package main

import "core:slice"

instr_can_copy_art :: proc(s: ^Instr_State,marks: []int) -> bool {
	if len(marks) == 0 || len(marks) != len(s.selected) { return false }
	for i in marks { if s.objects[i].kind == .Page { return false } }
	return true
}

// Store source indices until placement. A cancelled gesture allocates no
// permanent IDs and never appends anything to the document.
instr_duplicate_begin :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if c.canvas {
		marks := instr_marks(s)
		if app.draw.tool == .Nodes || !instr_can_copy_art(s,marks) { return false }
		if !instr_edit_begin(app,{mode=.Move,canvas=true,delta=c.delta}) { return false }
		s.edit.copies = slice.clone(marks,app.allocator)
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
		for i in s.edit.copies {
			o := s.objects[i]
			active := instr_object_id(o) == s.active_inset
			s.next_object += 1
			o.id = s.next_object
			append(&s.objects,o)
			s.selected[instr_object_id(o)] = true
			if active { s.active_inset = instr_object_id(o) }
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
