package main

// Each position appears once in a node gesture, regardless of valence.
// Slot patches also allow the ordinary checkpoint/eviction code to replay it.
Art_Move :: struct {
	id: u32,
	position: [2]Vec2_f64,
}

Art_Control_Edit :: struct {
	u,v: [2]Vec2_f64,
}

Art_Edge_Edit :: struct {
	move: [2]u32, // one-based indices into moves, zero means unchanged
	control: u32,
	flags: [2]u8,
}

Art_History :: struct {
	edges: []Art_Edge_Edit,
	moves: [dynamic]Art_Move,
	controls: [dynamic]Art_Control_Edit,
}

art_patch_item :: proc(p: ^Packed_Flat_Item,h: ^Art_History,i: int) {
	d := h.edges[i]
	p.flags = d.flags[1]
	if d.move.x != 0 { p.pos_mm = h.moves[d.move.x-1].position[1] }
	if d.move.y != 0 { p.size_mm = h.moves[d.move.y-1].position[1] }
	if d.control != 0 {
		c := h.controls[d.control-1]
		p.rot_deg,p.delta_w_mm = c.u[1].x,c.u[1].y
		p.delta_h_mm,p.text_height_mm = c.v[1].x,c.v[1].y
	}
}

// Read a single record without materializing an entire history checkpoint.
art_history_item :: proc(app: ^App_State,index,slot: int) -> Packed_Flat_Item {
	e := &app.undo_stack[index]
	if !e.patch { return e.items[slot] }
	if len(e.slots) != 0 {
		lo,hi := 0,len(e.slots)
		for lo < hi {
			mid := (lo+hi)/2
			if e.slots[mid] < slot { lo = mid+1 } else { hi = mid }
		}
		if lo < len(e.slots) && e.slots[lo] == slot {
			if len(e.art.edges) == 0 { return e.items[lo] }
			p := art_history_item(app,index-1,slot)
			art_patch_item(&p,&e.art,lo)
			return p
		}
	} else if len(e.deltas) != 0 {
		for d in e.deltas { if d.slot == slot { return d.after } }
	} else {
		i := slot-e.first
		if i >= e.split+e.gap { i -= e.gap }
		else if i >= e.split { i = -1 }
		if i >= 0 && i < len(e.items) { return e.items[i] }
	}
	return art_history_item(app,index-1,slot)
}

art_history_capture :: proc(app: ^App_State,slots: []int) -> (h: Art_History) {
	vs := &app.vector_space
	if len(slots) == 0 || slots[0] < len(vs.items) { return }
	h.edges = make([]Art_Edge_Edit,len(slots),app.allocator)
	h.moves = make([dynamic]Art_Move,app.allocator)
	h.controls = make([dynamic]Art_Control_Edit,app.allocator)
	moved := make(map[u32]u32,context.temp_allocator)
	for slot,i in slots {
		p := art_history_item(app,app.undo_cursor,slot)
		e := &vs.curves[slot-len(vs.items)]
		d := &h.edges[i]
		d.flags = {p.flags,u8(art_selected(e)) | e.targets<<1}
		for ref,j in e.ends {
			node := vs.art_nodes[ref]
			prev := j == 0 ? p.pos_mm : p.size_mm
			if prev == node.position { continue }
			if node.id not_in moved {
				append(&h.moves,Art_Move{node.id,{prev,node.position}})
				moved[node.id] = u32(len(h.moves))
			}
			d.move[j] = moved[node.id]
		}
		u,v := Vec2_f64{p.rot_deg,p.delta_w_mm},Vec2_f64{p.delta_h_mm,p.text_height_mm}
		if u != e.u || v != e.v {
			append(&h.controls,Art_Control_Edit{{u,e.u},{v,e.v}})
			d.control = u32(len(h.controls))
		}
	}
	return
}

art_history_restore :: proc(app: ^App_State,change: ^Undo_Entry,redo: bool) -> bool {
	vs := &app.vector_space
	ct,h := &vs.contours,&change.art
	if len(h.edges) == 0 || !ct.valid { return false }
	base := len(vs.items)
	for slot,i in change.slots {
		if slot < base || slot-base >= len(vs.curves) { return false }
		e := &vs.curves[slot-base]
		for m,j in h.edges[i].move {
			if m != 0 && h.moves[m-1].id != vs.art_nodes[e.ends[j]].id { return false }
		}
	}
	side := int(redo)
	for slot,i in change.slots {
		e,d := &vs.curves[slot-base],h.edges[i]
		for m,j in d.move {
			if m != 0 { vs.art_nodes[e.ends[j]].position = h.moves[m-1].position[side] }
		}
		if d.control != 0 {
			c := h.controls[d.control-1]
			e.u,e.v = c.u[side],c.v[side]
		}
		flags := d.flags[side]
		art_set_selected(e,flags&1 != 0)
		e.targets,e.nodes = flags>>1,(flags>>1)&15
		if art_selected(e) { e.targets |= EDIT_STROKE; e.nodes |= e.kind == .Circle ? 5 : 3 }
	}
	for slot in change.slots {
		i := slot-base
		e := &vs.curves[i]
		if e.kind != .Circle {
			for ref,j in e.ends {
				if e.nodes & (u8(1)<<uint(j)) == 0 { continue }
				for k in art_incident(ct,ref) { vs.curves[k/2].nodes |= u8(1)<<uint(k%2) }
			}
		}
		if len(ct.spatial) != 0 {
			j := ct.spatial_slot[i]
			ct.spatial[j].box = draw_edit_bounds(art_to_draw(vs,e))
			draw_extent_refit(ct.spatial[:],j)
		}
	}
	// Retain untouched selections across successive moves.
	for slot in change.slots { append(&ct.selected,slot-base) }
	n := 0
	for i in draw_unique_slots(ct.selected[:]) {
		if vs.curves[i].nodes != 0 { ct.selected[n] = i; n += 1 }
	}
	resize(&ct.selected,n)
	if k := &app.k3; k.allocator.procedure != nil {
		for slot in change.slots { append(&k.preview_slots,slot-base) }
	}
	vs.revision += 1
	return true
}
