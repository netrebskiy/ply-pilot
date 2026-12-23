package main

import "core:slice"

instr_activate :: proc(s: ^Instr_State,index: int,inset := u64(0)) {
	if s.active != index || s.assembly || s.active_inset != inset {
		s.preview_view,s.rope_nodes = 0,false
		s.highlight_mode,s.highlight_hover = .Off,0
		rope_only(s,-1)
	}
	focus := rope_focus_id(s)
	s.active,s.assembly,s.active_inset = index,false,inset
	rope_rebind(s,focus)
}

// Knot-based ropes no longer use the second legacy cubic point. An integer
// here is exact within the project's coordinate limits and keeps the wire ABI.
rope_id :: proc(d: Instr_Detail) -> u64 { return u64(d.p[1].x) }

rope_assign_id :: proc(s: ^Instr_State,d: ^Instr_Detail) {
	s.next_rope += 1
	d.p[1].x = f64(s.next_rope)
}

rope_migrate_ids :: proc(s: ^Instr_State) -> bool {
	seen := make(map[[2]u64]bool,context.temp_allocator)
	for d in s.details {
		if d.kind != .Rope || d.p[1].x == 0 { continue }
		if !(d.p[1].x > 0 && d.p[1].x < 1e12) || f64(rope_id(d)) != d.p[1].x { return false }
		key := [2]u64{u64(d.view),rope_id(d)}
		if seen[key] { return false }
		seen[key] = true
		s.next_rope = max(s.next_rope,rope_id(d))
	}
	for &d in s.details {
		if d.kind == .Rope && rope_id(d) == 0 { rope_assign_id(s,&d) }
	}
	return true
}

rope_selected :: proc(s: ^Instr_State,d: Instr_Detail) -> bool {
	return d.kind == .Rope && !instr_draft(s) && d.view == s.views[s.active].id && s.rope_ids[rope_id(d)]
}

rope_clear_selection :: proc(s: ^Instr_State) {
	clear(&s.rope_ids)
	s.rope_edit,s.rope_nodes = 0,false
	rope_only(s,-1)
}

rope_focus_id :: proc(s: ^Instr_State) -> u64 {
	if instr_has_rope(s) { return rope_id(s.details[s.rope_edit-1]) }
	return 0
}

rope_rebind :: proc(s: ^Instr_State,focus: u64) {
	s.rope_edit = 0
	if len(s.rope_ids) == 0 { rope_clear_selection(s); return }
	found := make([dynamic]u64,context.temp_allocator)
	for d,i in s.details {
		if !rope_selected(s,d) { continue }
		append(&found,rope_id(d))
		if s.rope_edit == 0 || rope_id(d) == focus { s.rope_edit = i+1 }
	}
	clear(&s.rope_ids)
	for id in found { s.rope_ids[id] = true }
	if focus == 0 || rope_focus_id(s) != focus { s.rope_nodes = false; rope_only(s,-1) }
}

instr_propagate :: proc(app: ^App_State,action: Instr_Action) -> bool {
	s := &app.instr
	if instr_draft(s) { return true }
	src := s.views[s.active].id
	targets := make(map[u32]bool,context.temp_allocator)
	for v,i in s.views {
		if i == s.active { continue }
		if action == .Copy_Selected && s.selected[u64(v.id)] ||
		   action == .Copy_Backward && i < s.active || action == .Copy_Forward && i > s.active {
			targets[v.id] = true
		}
	}
	if len(targets) == 0 { return true }

	parts := make([dynamic]Instr_Override,context.temp_allocator)
	for key,i in s.keys {
		if !app.selected_parts[i] { continue }
		o,_ := instr_override(s,src,key)
		append(&parts,o)
	}
	if len(parts) == 0 && len(s.rope_ids) == 0 { return true }
	for source in parts {
		visibility_changed := false
		for view in targets {
			old,_ := instr_override(s,view,source.key)
			o := source
			o.view = view
			if !s.copy_visibility { o.visibility = old.visibility }
			if o == old { continue }
			if (o.visibility == BODY_FLAG_HIDDEN) != (old.visibility == BODY_FLAG_HIDDEN) { visibility_changed = true }
			instr_write_override(s,o)
			s.changed = true
		}
		if visibility_changed {
			s.usage.mapped = false
			if s.usage.valid { instr_update_use(s,s.body_index[source.key]) }
		}
	}

	// Compare the ordered effect lists per occurrence, including empty lists.
	effects := make(map[[2]u64][dynamic]Instr_Detail,context.temp_allocator)
	ropes := make([dynamic]Instr_Detail,context.temp_allocator)
	matches := make(map[[2]u64]int,context.temp_allocator)
	for d,i in s.details {
		if d.view != src && !targets[d.view] { continue }
		if d.kind == .Rope {
			if !s.rope_ids[rope_id(d)] { continue }
			if d.view == src { append(&ropes,d) }
			else { matches[{u64(d.view),rope_id(d)}] = i }
			continue
		}
		if d.kind == .Used || d.kind == .Engraving { continue }
		j,ok := s.body_index[d.key]
		if !ok || !app.selected_parts[j] { continue }
		key := [2]u64{u64(d.view),d.key}
		list,exists := effects[key]
		if !exists { list = make([dynamic]Instr_Detail,0,1,context.temp_allocator) }
		x := d
		x.view = 0
		append(&list,x)
		effects[key] = list
	}
	replace := make(map[[2]u64]bool,context.temp_allocator)
	if len(effects) > 0 {
		for view in targets {
			for o in parts {
				key := [2]u64{u64(view),o.key}
				a,b := effects[{u64(src),o.key}],effects[key]
				if !slice.equal(a[:],b[:]) { replace[key] = true }
			}
		}
	}
	if len(replace) > 0 {
		n := 0
		for d in s.details {
			if d.kind != .Rope && d.kind != .Used && d.kind != .Engraving && replace[{u64(d.view),d.key}] { continue }
			s.details[n] = d
			n += 1
		}
		resize(&s.details,n)
		for key in replace {
			for effect in effects[{u64(src),key[1]}] {
				d := effect
				d.view = u32(key[0])
				append(&s.details,d)
			}
		}
		// Detail compaction may have moved rope records.
		if len(matches) > 0 {
			for d,i in s.details { if d.kind == .Rope && targets[d.view] && s.rope_ids[rope_id(d)] { matches[{u64(d.view),rope_id(d)}] = i } }
		}
		s.changed = true
	}

	// Changed lengths borrow the source range until a single ordered repack.
	repack := false
	for view in targets {
		for source in ropes {
			d := source
			d.view = view
			i,found := matches[{u64(view),rope_id(d)}]
			if !found {
				if !s.copy_visibility { d.face |= ROPE_HIDDEN }
				first,n := int(d.key),len(rope_path(s,d))
				d.key = u64(len(s.knots))
				resize(&s.knots,len(s.knots)+n)
				copy(s.knots[int(d.key):],s.knots[first:first+n])
				append(&s.details,d)
			} else {
				old := s.details[i]
				if !s.copy_visibility { d.face = (d.face & ~ROPE_HIDDEN) | (old.face & ROPE_HIDDEN) }
				a,b := rope_path(s,source),rope_path(s,old)
				if len(a) == len(b) {
					d.key = old.key
					if old == d && slice.equal(a,b) { continue }
					if !slice.equal(a,b) {
						b = rope_private(s,i)
						d.key = s.details[i].key
						copy(b,rope_path(s,source))
					}
				} else { repack = true }
				s.details[i] = d
			}
			s.changed = true
		}
	}
	if repack {
		knots := make([dynamic]Rope_Knot,0,len(s.knots),s.knots.allocator)
		for &d in s.details {
			if d.kind != .Rope { continue }
			path := rope_path(s,d)
			d.key = u64(len(knots))
			append(&knots,..path)
		}
		delete(s.knots)
		s.knots = knots
	}
	return true
}
