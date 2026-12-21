package main

import "core:mem"

// A zero identity is an unindexed endpoint from imported or constructed
// geometry. Committed endpoints use dense references and stable identities.
Art_Node :: struct {
	position: Vec2_f64,
	id: u32,
}

Art_Path :: struct {
	first, count: int,
	id, group, compound: u32,
	closed: bool,
}

art_ids :: proc(vs: ^Vector_Space_State,e: ^Art_Curve) -> (u32,u32) {
	return vs.art_nodes[e.ends[0]].id,vs.art_nodes[e.ends[1]].id
}

art_add_nodes :: proc(vs: ^Art_Geometry,a,b: Vec2_f64,ids: [2]u32) -> [2]u32 {
	vs.contours.valid = false
	first := u32(len(vs.art_nodes))
	append(&vs.art_nodes,Art_Node{a,ids.x},Art_Node{b,ids.y})
	vs.next_node_id = max(vs.next_node_id,ids.x,ids.y)
	return {first,first+1}
}

// Bulk transforms read all original positions before the command publishes
// its result. Stage each changed segment so a shared point moves only once.
art_set_geometry :: proc(vs: ^Vector_Space_State,e: ^Art_Curve,c: Draw_Curve) {
	a,b := art_ids(vs,e)
	e.ends = art_add_nodes(vs,c.a,c.b,{a,b})
	e.u,e.v = c.u,c.v
}

art_detach_copy :: proc(vs: ^Vector_Space_State,edges: []Art_Curve) {
	vs.contours.valid = false
	remap := make(map[u32]u32,context.temp_allocator)
	for &e in edges {
		for &ref in e.ends {
			n := vs.art_nodes[ref]
			if n.id not_in remap {
				vs.next_node_id += 1
				remap[n.id] = u32(len(vs.art_nodes))
				append(&vs.art_nodes,Art_Node{n.position,vs.next_node_id})
			}
			ref = remap[n.id]
		}
	}
}

// Compact after structural commands. Only unresolved inputs use the legacy
// group/island tolerance. Two existing identities never weld on contact.
art_index_nodes :: proc(vs: ^Art_Geometry) {
	old := vs.art_nodes
	nodes := make([dynamic]Art_Node,0,min(len(old),2*len(vs.curves)),vs.allocator)
	by_id := make(map[[3]u32]u32,len(old),context.temp_allocator)
	owners := make(map[u32]bool,context.temp_allocator)
	by_point := make(map[[4]i64]u32,context.temp_allocator)
	unresolved := false
	for &e in vs.curves {
		for ref in e.ends { if old[ref].id == 0 { unresolved = true; break } }
		if unresolved { break }
	}
	for &e in vs.curves {
		for &ref,j in e.ends {
			node := old[ref]
			// A circular pen stroke can have two explicit ends at the same point.
			if e.kind == .Circle && j == 1 && node.id == 0 { ref = e.ends[0]; continue }
			key := [3]u32{node.id,e.group,e.island}
			if node.id != 0 {
				if k,ok := by_id[key]; ok {
					if nodes[k].position == node.position { ref = k; continue }
				}
				if owners[node.id] {
					// A bulk edit separated a subset of the incident segments.
					vs.next_node_id += 1
					node.id = vs.next_node_id
				}
			} else {
				if e.kind != .Circle {
					if k,ok := by_point[draw_end_key(e,node.position)]; ok { ref = k; continue }
				}
				vs.next_node_id += 1
				node.id = vs.next_node_id
			}
			ref = u32(len(nodes))
			if key.x != 0 { by_id[key] = ref }
			owners[node.id] = true
			if unresolved && e.kind != .Circle { by_point[draw_end_key(e,node.position)] = ref }
			append(&nodes,node)
		}
	}
	vs.art_nodes = nodes
	delete(old)
}

// Half-end indices encode segment*2 + side. The incident range is in
// document order, including at a branch or a retraced engraving.
art_incident :: proc(ct: ^Contour_Table,node: u32) -> []int {
	return ct.incident[ct.offsets[node]:ct.offsets[node+1]]
}

contour_table_build :: proc(ct: ^Contour_Table,art: []Art_Curve,node_count: int,allocator: mem.Allocator) {
	ct.generation += 1
	contour_table_clear(ct)
	n := len(art)
	if ct.path_ids.allocator.procedure == nil {
		ct.path_ids = make(type_of(ct.path_ids),allocator)
		ct.next_member = make(type_of(ct.next_member),allocator)
		ct.queued = make(type_of(ct.queued),allocator)
		ct.changed = make(type_of(ct.changed),allocator)
		ct.offsets = make(type_of(ct.offsets),allocator)
		ct.incident = make(type_of(ct.incident),allocator)
		ct.paths = make(type_of(ct.paths),allocator)
		ct.order = make(type_of(ct.order),allocator)
		ct.selected = make(type_of(ct.selected),allocator)
		ct.markers = make(type_of(ct.markers),allocator)
	}
	resize(&ct.offsets,node_count+1)
	for &x in ct.offsets { x = 0 }
	for &e in art { for node in e.ends { ct.offsets[node+1] += 1 } }
	for i in 0 ..< node_count { ct.offsets[i+1] += ct.offsets[i] }
	cursor := make([]int,node_count,context.temp_allocator)
	copy(cursor,ct.offsets[:node_count])
	resize(&ct.incident,n*2)
	for &e,i in art {
		if e.nodes != 0 { append(&ct.selected,i) }
		for node,j in e.ends {
			ct.incident[cursor[node]] = 2*i+j
			cursor[node] += 1
		}
	}
	// Connectivity for object selection includes compound siblings. Walk
	// each node and each compound once, independently of path orientation.
	resize(&ct.path_ids,n)
	for &id in ct.path_ids { id = -1 }
	resize(&ct.next_member,n)
	resize(&ct.queued,n)
	for &flag in ct.queued { flag = false }
	next := ct.next_member[:]
	heads := make(map[[2]u32]int,context.temp_allocator)
	for &e,i in art {
		if e.compound == 0 { continue }
		key := [2]u32{e.group,e.compound}
		next[i],heads[key] = heads[key],i+1
	}
	seen := make([]bool,node_count,context.temp_allocator)
	queue := make([dynamic]int,context.temp_allocator)
	for root in 0 ..< n {
		if ct.path_ids[root] >= 0 { continue }
		clear(&queue)
		append(&queue,root)
		ct.path_ids[root] = root
		for j := 0; j < len(queue); j += 1 {
			e := &art[queue[j]]
			for node in e.ends {
				if seen[node] { continue }
				seen[node] = true
				for end in art_incident(ct,node) {
					i := end/2
					if ct.path_ids[i] >= 0 { continue }
					ct.path_ids[i] = root
					append(&queue,i)
				}
			}
			if e.compound == 0 { continue }
			key := [2]u32{e.group,e.compound}
			for k := heads[key]; k != 0; k = next[k-1] {
				if ct.path_ids[k-1] >= 0 { continue }
				ct.path_ids[k-1] = root
				append(&queue,k-1)
			}
			heads[key] = 0
		}
	}
	for &v in next { v = 0 }
	// Reuse the compound work list for ordered traversal of a connected object.
	for i := n-1; i >= 0; i -= 1 {
		root := ct.path_ids[i]
		if i == root { continue }
		next[i],next[root] = next[root],i+1
	}
	// Pair within a layer in source order. Walk loose ends first, then
	// cycles. One junction can occur in several distinct ordered trails.
	mate := make([]int,n*2,context.temp_allocator)
	for &m in mate { m = -1 }
	resize(&ct.markers,n)
	for &mask in ct.markers { mask = 0 }
	for i in 0 ..< node_count {
		marked := false
		pending := [3]int{-1,-1,-1}
		for end in art_incident(ct,u32(i)) {
			if !marked && !art_warp_output(&art[end/2]) {
				ct.markers[end/2] |= u8(1)<<uint(end%2)
				marked = true
			}
			layer := art[end/2].layer
			prev := pending[layer]
			if prev < 0 { pending[layer] = end }
			else { mate[end],mate[prev],pending[layer] = prev,end,-1 }
		}
	}
	used := make([]bool,n,context.temp_allocator)
	for cycle in ([2]bool{false,true}) {
		for other,start in mate {
			if used[start/2] || (other >= 0) != cycle { continue }
			e := &art[start/2]
			path := Art_Path{first=len(ct.order),id=e.id,group=e.group,compound=e.compound,closed=cycle}
			for k := start; k >= 0 && !used[k/2]; k = mate[k~1] {
				used[k/2] = true
				append(&ct.order,k)
				path.id = min(path.id,art[k/2].id)
				path.count += 1
			}
			append(&ct.paths,path)
		}
	}
}

// Geometry from a non-node editor can reuse the same dirty slots as a
// direct curve edit. Only a connectivity change needs a new contour table.
art_sync_geometry :: proc(dst,src: ^Art_Geometry) {
	ct := &dst.contours
	rebuild := !ct.valid || len(dst.curves)!=len(src.curves) || len(dst.art_nodes)!=len(src.art_nodes)
	if !rebuild {
		for &e,i in src.curves {
			old := &dst.curves[i]
			if e.ends!=old.ends || e.kind!=old.kind || e.layer!=old.layer || e.id!=old.id {
				rebuild = true
				break
			}
			if art_to_draw(src,&e)!=art_to_draw(dst,old) { art_note_change(dst,i) }
		}
	}
	resize(&dst.curves,len(src.curves))
	resize(&dst.art_nodes,len(src.art_nodes))
	copy(dst.curves[:],src.curves[:])
	copy(dst.art_nodes[:],src.art_nodes[:])
	dst.next_node_id = src.next_node_id
	if rebuild {
		contour_table_build(ct,dst.curves[:],len(dst.art_nodes),dst.allocator)
		ct.valid = true
	} else if len(ct.spatial)>0 {
		for i in ct.changed { art_refit_curve(dst,i) }
	}
}

art_break_end :: proc(vs: ^Vector_Space_State,slot,side: int) {
	vs.contours.valid = false
	e := &vs.curves[slot]
	n := vs.art_nodes[e.ends[side]]
	vs.next_node_id += 1
	e.ends[side] = u32(len(vs.art_nodes))
	append(&vs.art_nodes,Art_Node{n.position,vs.next_node_id})
}

art_membership :: proc(vs: ^Vector_Space_State) -> []int {
	contour_table_sync(vs)
	return vs.contours.path_ids[:]
}

art_selection :: proc(vs: ^Vector_Space_State) {
	ct := &vs.contours
	if ct.selected.allocator.procedure == nil { return }
	clear(&ct.selected)
	for &e,i in vs.curves { if e.nodes != 0 { append(&ct.selected,i) } }
}

// The primary pick selects a node, including its incident segments. Clicking
// an already selected point to start a drag preserves the existing set.
art_pick_node :: proc(vs: ^Vector_Space_State,cmd: Cmd_Draw,i,j: int) -> bool {
	ct := &vs.contours
	if cmd.mode == 1 && vs.curves[i].nodes & (u8(1)<<uint(j)) != 0 { return true }
	for &it,k in vs.items {
		if !it.selected { continue }
		vector_note_selection(vs,k)
		it.selected = false
	}
	vs.selected_item = FLAT_ITEM_NONE
	for k in ct.selected {
		e := &vs.curves[k]
		vector_note_curve_selection(vs,k)
		e.targets,e.nodes = 0,0
		art_set_selected(e,false)
	}
	clear(&ct.selected)
	edge := &vs.curves[i]
	if j >= 2 || edge.kind == .Circle {
		edge.targets = u8(1)<<uint(j)
		edge.nodes = edge.targets
		vector_note_curve_selection(vs,i)
		append(&ct.selected,i)
	} else {
		edge.targets = u8(1)<<uint(j)
		for end in art_incident(ct,edge.ends[j]) {
			e := &vs.curves[end/2]
			if art_warp_output(e) { continue }
			if e.nodes == 0 {
				append(&ct.selected,end/2)
				vector_note_curve_selection(vs,end/2)
			}
			e.nodes |= u8(1)<<uint(end%2)
		}
	}
	return true
}

// Commands identify segments by stable document IDs. Sides 0 and 1 are
// the segment's analytic start and end, independent of path orientation.
Art_Operation :: enum { Split, Break, Join, Open, Close, Reverse }

Art_Command :: struct {
	op: Art_Operation,
	edge,other: u32,
	side,other_side: int,
	t: f64,
}

art_execute :: proc(vs: ^Vector_Space_State,c: Art_Command) -> bool {
	contour_table_sync(vs)
	ct := &vs.contours
	i := vector_space_find_curve_by_id(vs,c.edge)
	if i < 0 || c.side < 0 || c.side > 1 { return false }
	e := &vs.curves[i]
	if art_warp_output(e) || e.group != 0 { return false }
	ref := e.ends[c.side]
	switch c.op {
	case .Split:
		if !(c.t > 0 && c.t < 1) { return false }
		src := art_to_draw(vs,e)
		left,right := draw_sub(src,0,c.t),draw_sub(src,c.t,1)
		if !draw_valid(left) || !draw_valid(right) { return false }
		vs.next_node_id += 1
		node := u32(len(vs.art_nodes))
		append(&vs.art_nodes,Art_Node{left.b,vs.next_node_id})
		other := e^
		e.ends[1],other.ends[0] = node,node
		e.u,e.v,e.kind = left.u,left.v,left.kind
		other.u,other.v,other.kind = right.u,right.v,right.kind
		vs.next_item_id += 1
		other.id = vs.next_item_id
		append(&vs.curves,other)
	case .Break,.Open:
		if e.kind == .Circle || len(art_incident(ct,ref)) < 2 { return false }
		if c.op == .Open {
			closed := false
			for path in ct.paths {
				if !path.closed { continue }
				for end in ct.order[path.first:path.first+path.count] { if end/2 == i { closed = true; break } }
			}
			if !closed { return false }
		}
		art_break_end(vs,i,c.side)
	case .Join:
		j := vector_space_find_curve_by_id(vs,c.other)
		if j < 0 || c.other_side < 0 || c.other_side > 1 { return false }
		dst := &vs.curves[j]
		if e.kind == .Circle || dst.kind == .Circle || art_warp_output(dst) ||
		   dst.group != e.group || dst.island != e.island { return false }
		to := dst.ends[c.other_side]
		if ref == to { return false }
		delta := vs.art_nodes[to].position-vs.art_nodes[ref].position
		changes := make([dynamic]Draw_Curve,context.temp_allocator)
		ends := art_incident(ct,ref)
		for end in ends {
			src := art_to_draw(vs,&vs.curves[end/2])
			src.nodes = u8(1)<<uint(end%2)
			invalid := false
			result := draw_edit_curve(src,{action=.Transform,scale=1,drag=delta},&invalid)
			if invalid { return false }
			append(&changes,result)
		}
		for end,k in ends {
			edge := &vs.curves[end/2]
			edge.ends[end%2],edge.u,edge.v = to,changes[k].u,changes[k].v
		}
	case .Reverse,.Close:
		path: Art_Path
		for p in ct.paths {
			for end in ct.order[p.first:p.first+p.count] {
				if end/2 == i { path = p; break }
			}
			if path.count > 0 { break }
		}
		if path.count == 0 { return false }
		order := ct.order[path.first:path.first+path.count]
		if c.op == .Close {
			if path.closed { return false }
			a,b := order[0],order[len(order)-1]~1
			if !art_bridge(vs,b,a,false) { return false }
		} else {
			reversed := make([]Art_Curve,len(order),context.temp_allocator)
			for end,k in order {
				r := vs.curves[end/2]
				if end%2 == 0 {
					v := draw_reverse(art_to_draw(vs,&r))
					r.ends,r.u,r.v = {r.ends.y,r.ends.x},v.u,v.v
				}
				reversed[len(order)-1-k] = r
			}
			for end,k in order { vs.curves[end/2] = reversed[k] }
		}
	}
	for &edge in vs.curves { edge.nodes,edge.targets = 0,0; art_set_selected(&edge,false) }
	vs.selected_item = FLAT_ITEM_NONE
	vs.contours.valid = false
	vector_space_recompute_ids(vs)
	contour_table_sync(vs)
	return true
}

// The palette bridges the closest compatible loose ends. A directed
// endpoint join can also move the source onto the destination.
art_bridge :: proc(vs: ^Vector_Space_State,a,b: int,selected: bool) -> bool {
	e,f := &vs.curves[a/2],&vs.curves[b/2]
	ends := [2]u32{e.ends[a%2],f.ends[b%2]}
	if ends.x == ends.y || e.group != f.group || e.island != f.island || e.layer != f.layer { return false }
	if vs.art_nodes[ends.x].position == vs.art_nodes[ends.y].position {
		for end in art_incident(&vs.contours,ends.x) { vs.curves[end/2].ends[end%2] = ends.y }
	} else {
		if draw_len(vs.art_nodes[ends.x].position-vs.art_nodes[ends.y].position) <= 1e-8 { return false }
		vs.next_item_id += 1
		append(&vs.curves,Art_Curve{id=vs.next_item_id,ends=ends,kind=.Line,layer=e.layer,flags=u8(selected),
		                          parent_id=e.parent_id,compound=e.compound,island=e.island})
	}
	return true
}

art_bridge_selection :: proc(vs: ^Vector_Space_State,close_path: bool) -> bool {
	contour_table_sync(vs)
	ct := &vs.contours
	End :: struct { path,k: int }
	open := make([dynamic]End,context.temp_allocator)
	best := f64(1e30)
	a,b := -1,-1
	for path,i in ct.paths {
		if path.closed || path.group != 0 { continue }
		order := ct.order[path.first:path.first+path.count]
		for k in ([2]int{order[0],order[len(order)-1]~1}) {
			e := &vs.curves[k/2]
			if !art_selected(e) || art_warp_output(e) { continue }
			pos := vs.art_nodes[e.ends[k%2]].position
			for other in open {
				if (i == other.path) != close_path { continue }
				j := other.k
				f := &vs.curves[j/2]
				if e.island != f.island || e.layer != f.layer { continue }
				d := draw_len(vs.art_nodes[f.ends[j%2]].position-pos)
				if d < best { best,a,b = d,j,k }
			}
			append(&open,End{i,k})
		}
	}
	if a < 0 || !art_bridge(vs,a,b,true) { return false }
	vs.contours.valid = false
	vector_space_recompute_ids(vs)
	contour_table_sync(vs)
	return true
}
