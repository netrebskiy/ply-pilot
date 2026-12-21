package main

import "core:math"
import "core:slice"

// A path is the unit of fill visibility. Its edges stay contiguous for
// direct drawing. Linked placements use an independent stream of indices.
k3_build_art :: proc(k: ^K3_Frame_List,sources: [2]^Art_Geometry,ct: ^Contour_Table) {
	vs := sources[0]
	n := len(vs.curves)
	if sources[1]!=nil { n += len(sources[1].curves) }
	k.instructions_mode = false
	k.svg_pool_len = 0
	clear(&k.svg_shapes)
	clear(&k.svg_entries)
	clear(&k.records)
	clear(&k.lettering)
	clear(&k.paths)
	clear(&k.bound_paths)
	clear(&k.handles)
	clear(&k.tree)
	clear(&k.moving)
	k.reindex = true
	resize(&k.edges,n)
	clear(&k.parts)
	clear(&k.dirty)
	clear(&k.preview_slots)
	k.generation += 1
	k.full_upload = true
	k.source_ptr = raw_data(vs.curves)
	k.source_count = len(vs.curves)
	k.topology = ct.generation
	resize(&k.slots,n)
	resize(&k.records,n)
	k.base = {}
	offset := 0
	for src in sources {
		if src==nil || len(src.curves)==0 { continue }
		table := src==vs ? ct : &src.contours
		if offset==0 { k.base = src.art_nodes[src.curves[0].ends[0]].position }
		for path in table.paths {
			order := table.order[path.first:][:path.count]
			start := &src.curves[order[0]/2]
			b := K3_Path{group=path.group,filled=path.closed && start.layer==.Engrave}
			b.span.first = u32(offset+path.first)
			for end in order {
				if src.curves[end/2].kind==.Line { b.span.lines+=1 } else { b.span.curves+=1 }
			}
			first := int(b.span.first)
			cursor := [2]int{first,first+int(b.span.lines)}
			p := src.art_nodes[start.ends[order[0]%2]].position
			if path.group==0 { p-=k.base }
			for end in order {
				i := end/2
				lane := int(src.curves[i].kind!=.Line)
				idx := cursor[lane]
				cursor[lane]+=1
				k.slots[offset+i] = {path=len(k.paths),record=idx}
				k.records[idx] = {anchor_pad={f32(p.x),f32(p.y)},kind_flags=u32(table.markers[i])<<6}
			}
			append(&k.paths,b)
			if b.group!=0 { append(&k.bound_paths,len(k.paths)-1) }
			else if src==vs {
				if len(k.handles)>0 && k3_extend(&k.handles[len(k.handles)-1],b.span) { continue }
				append(&k.handles,b.span)
			}
		}
		offset += len(src.curves)
	}
}

k3_path_edges :: proc(k: ^K3_Frame_List,p: K3_Path) -> []Draw_Extent {
	s := p.span
	return k.edges[s.first:s.first+s.lines+s.curves]
}

// A node drag usually leaves every source membership unchanged. In that
// case keep both the GPU index stream and the component transforms.
k3_set_box :: proc(k: ^K3_Frame_List,i: int,box: BBox2_f64,building: bool) {
	slot := k.slots[i]
	if !building && k.edges[slot.record].box == box { return }
	k.edges[slot.record].box = box
	if building { return }
	p := k.paths[slot.path]
	b := draw_extent_refit(k3_path_edges(k,p),slot.record-int(p.span.first))
	e := &k.tree[p.tree_slot]
	if b == e.box { return }
	if p.group == 0 && !k.reindex {
		for idx in k.linked {
			origin := &k.origins[idx]
			if draw_overlaps(origin.box,b) != draw_overlaps(origin.box,e.box) {
				k.reindex = true
				break
			}
		}
	}
	e.box = b
	draw_extent_refit(k.tree[:],p.tree_slot)
}

k3_update_record :: proc(k: ^K3_Frame_List,vs: ^Vector_Space_State,i: int,c: Draw_Curve,rigid: bool,building := false) {
	slot := k.slots[i]
	g := &k.records[slot.record]
	flags := g.kind_flags & 192 | u32(k.paths[slot.path].filled)<<4
	if c.selected { flags |= 8 }
	if c.warp_output { flags |= 32 }
	flags |= u32(c.nodes)<<8
	if rigid && art_in_transform(&vs.curves[i]) { flags |= 4 }
	base := c.group == 0 ? k.base : Vec2_f64{}
	next := k3_pack_curve_gpu(c,base,g.anchor_pad,arrange_layer_color(c.layer),flags)
	if next != g^ {
		g^ = next
		if !k.full_upload { append(&k.dirty,slot.record) }
		k.generation += 1
	}
	k3_set_box(k,i,draw_bounds(c),building)
}

k3_select :: proc(k: ^K3_Frame_List,i: int,selected: bool,nodes: u8) -> bool {
	idx := k.slots[i].record
	g := &k.records[idx]
	flags := g.kind_flags &~ u32(8|3840) | u32(selected)<<3 | u32(nodes)<<8
	if flags == g.kind_flags { return false }
	g.kind_flags = flags
	if !k.full_upload { append(&k.dirty,idx) }
	k.generation += 1
	return true
}

k3_sync_art :: proc(app: ^App_State) {
	k,vs := &app.k3,&app.vector_space
	sources := artwork_sources(vs,app)
	ct := &vs.contours
	cmd := app.draw.preview
	slots := app.vec_edit_slots[:]
	if app.vec_edit_revision != vs.revision || cmd.action != .Transform || cmd.whole { slots = nil }
	if cmd.action == .Transform && cmd.whole { slots = app_selection(app).curve_slots[:] }
	edited := make([]Draw_Curve,len(slots),context.temp_allocator)
	if len(slots) > 0 {
		for idx,i in slots { edited[i] = path_preview(art_to_draw(vs,&vs.curves[idx]),cmd) }
		if !cmd.whole { ct = path_preview_contours(app,slots,edited) }
	}
	if len(vs.preview_curves) > 0 {
		slots = vs.preview_slots[:]
		edited = vs.preview_curves
	}
	temporary := ct != &vs.contours
	rebuild := k.instructions_mode || temporary || k.temporary || k.source_ptr != raw_data(vs.curves) ||
	           k.source_count != len(vs.curves) || k.topology != ct.generation
	g := sources[1]
	gen := g==nil ? u64(0) : g.contours.generation
	rebuild = rebuild || gen!=k.generated_generation
	if rebuild { k3_build_art(k,sources,ct) }
	k.generated_generation = gen
	k.temporary = temporary

	// Rigid moves keep the records fixed, including linked placements.
	rigid := len(vs.curve_tx) > 0 && app.preview.gpu_active && !app.inspector_edit.previewing && (app.preview.kind == .Move || app.preview.kind == .Rotate)
	if rigid {
		p := app.preview.pivot_mm-k.base
		cs := rotate_vec2_cw_deg({1,0},app.preview.angle_deg)
		k.cb.preview_mode = app.preview.kind == .Move ? 1 : 2
		k.cb.preview_pivot = {f32(p.x),f32(p.y)}
		k.cb.preview_rot_cs = {f32(cs.x),f32(cs.y)}
		k.cb.preview_delta = {f32(app.preview.delta_mm.x),f32(app.preview.delta_mm.y)}
	}
	if !rebuild && !slice.equal(k.preview_slots[:],slots) {
		for i in k.preview_slots { art_note_change(vs,i) }
	}
	offset := 0
	for src in sources {
		if src==nil { continue }
		table := src==&vs.art ? ct : &src.contours
		if rebuild {
			for &ac,i in src.curves { k3_update_record(k,vs,offset+i,art_to_draw(src,&ac),false,true) }
		} else {
			for i in table.changed { k3_update_record(k,vs,offset+i,art_to_draw(src,&src.curves[i]),rigid && src==&vs.art) }
		}
		for i in table.changed { table.queued[i] = false }
		clear(&table.changed)
		offset += len(src.curves)
	}
	if rebuild {
		resize(&k.tree,len(k.paths))
		for path,i in k.paths {
			k.tree[i] = {slot=i,box=draw_extent_build(k3_path_edges(k,path))}
		}
		draw_extent_order(k.tree[:])
		if len(k.tree) != 0 { draw_extent_build(k.tree[:]) }
		for e,i in k.tree { k.paths[e.slot].tree_slot = i }
		k.reindex = true
	}

	// Only entering or leaving a gesture changes which records use the
	// shader delta. Motion itself refits the affected bounds.
	same := rigid && len(k.moving) == len(vs.curve_tx)
	if same {
		for i,j in k.moving { if i != vs.curve_tx[j].curve_idx { same = false; break } }
	}
	if !same {
		for i in k.moving { k3_update_record(k,vs,i,art_to_draw(vs,&vs.curves[i]),false) }
		clear(&k.moving)
		if rigid {
			for tx in vs.curve_tx {
				i := tx.curve_idx
				append(&k.moving,i)
				k3_update_record(k,vs,i,art_to_draw(vs,&vs.curves[i]),true)
			}
		}
	}
	for i in k.moving {
		k3_set_box(k,i,draw_bounds(draw_view_curve(&vs.curves[i],app)),false)
	}
	clear(&k.preview_slots)
	for idx,i in slots { k3_update_record(k,vs,idx,edited[i],false) }
	append(&k.preview_slots,..slots)
}

k3_pack_edges :: proc(k: ^K3_Frame_List,edges: []Draw_Curve,styles: []u32 = nil) -> K3_Range {
	span := K3_Range{first=u32(len(k.records))}
	for lines in ([2]bool{true,false}) {
		for c,i in edges {
			if (c.kind == .Line) != lines { continue }
			append(&k.records,k3_pack_curve_gpu(c,{}, {},styles == nil ? 0 : styles[i],16))
			if lines { span.lines += 1 } else { span.curves += 1 }
		}
	}
	if len(edges) != 0 {
		k.full_upload = true
		k.generation += 1
	}
	return span
}

// Projection IDs are immutable within a document. Keep each silhouette and
// its native engraving once, in component coordinates about the part center.
k3_part_geometry :: proc(k: ^K3_Frame_List,vs: ^Vector_Space_State,it: Flat_Item) -> K3_Part {
	if part,ok := k.parts[it.proj_id]; ok { return part }
	view := it
	view.parent_id,view.rot_deg = FLAT_ITEM_NONE,0
	view.pos_mm = -flat_item_local_size_mm(vs,&view)*0.5
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	styles := make([dynamic]u32,context.temp_allocator)
	part: K3_Part
	for span,i in ([3]^K3_Range{&part.material,&part.engraving,&part.open}) {
		if i != 0 && k.instructions_mode { break } // Sheet maps only use the cut silhouette.
		clear(&edges)
		clear(&styles)
		draw_contours(vs,&view,&edges,i != 2,Proj_Layer(i),styles=&styles)
		span^ = k3_pack_edges(k,edges[:],styles[:])
	}
	k.parts[it.proj_id] = part
	return part
}

K3_Receiver :: struct {
	using origin: K3_Origin,
	pose: K3_Placement,
	geometry: K3_Part,
	cover: Rect,
	visible: bool,
	next: int,
	style: [4]u32,
}

k3_placement :: proc(vs: ^Vector_Space_State,vr: Rect,center: Vec2_f64,angle: f64) -> K3_Placement {
	cs := rotate_vec2_cw_deg({1,0},angle)
	return {vector_mm_to_screen(vs,vr,center),{f32(cs.x),f32(cs.y)}}
}

k3_extend :: proc(prev: ^K3_Range,span: K3_Range) -> bool {
	if prev.first+prev.lines+prev.curves != span.first || prev.curves != 0 && span.lines != 0 { return false }
	prev.lines += span.lines
	prev.curves += span.curves
	return true
}

k3_emit :: proc(k: ^K3_Frame_List,op: K3_Op,span: K3_Range,pose: K3_Placement,indexed := false,style := [4]u32{}) {
	if span.lines+span.curves == 0 { return }
	if len(k.draws) > 0 {
		prev := &k.draws[len(k.draws)-1]
		if prev.op == op && prev.pose == pose && prev.indexed == indexed && prev.palette == style && prev.cover == {} &&
		   k3_extend(&prev.span,span) { return }
	}
	append(&k.draws,K3_Draw{op=op,span=span,pose=pose,indexed=indexed,palette=style})
}

k3_cover :: proc(k: ^K3_Frame_List,vr: Rect,color: u32) {
	append(&k.draws,K3_Draw{op=.Cover,cover=vr,color=color})
}

// Keep one source-to-component transform per placement. References for
// one projection are contiguous, with one interval per contributing owner.
k3_inverse_pose :: proc(base: Vec2_f64,origin: K3_Origin) -> K3_Placement {
	cs := rotate_vec2_cw_deg({1,0},-origin.angle)
	t := rotate_vec2_cw_deg(base-origin.center,-origin.angle)
	return {{f32(t.x),f32(t.y)},{f32(cs.x),f32(cs.y)}}
}

// Bound paths are already in part coordinates and never enter the replica stream.
k3_free_paths :: proc(k: ^K3_Frame_List,box: BBox2_f64,hits: ^[dynamic]int) {
	clear(hits)
	draw_extent_query(k.tree[:],box,hits)
	n := 0
	for id in hits^ {
		if k.paths[id].group != 0 { continue }
		hits^[n] = id
		n += 1
	}
	resize(hits,n)
}

// References depend on the set of overlapping paths. Moving a source
// within the same set changes its inverse pose only.
k3_associate :: proc(k: ^K3_Frame_List,parts: []K3_Receiver,first: map[u32]int) {
	if !k.reindex && len(k.origins) == len(parts) {
		before := make([dynamic]int,context.temp_allocator)
		after := make([dynamic]int,context.temp_allocator)
		for &p,i in parts {
			old := k.origins[i]
			if p.origin == old { continue }
			if p.group != old.group || p.proj != old.proj || p.face != old.face { k.reindex = true; break }
			if p.group != 0 && len(k.paths) != 0 && parts[first[p.group]-1].next != 0 {
				k3_free_paths(k,old.box,&before)
				k3_free_paths(k,p.box,&after)
				if !slice.equal(before[:],after[:]) { k.reindex = true; break }
				k.inverse[i] = k3_inverse_pose(k.base,p.origin)
				k.pose_generation += 1
			}
			k.origins[i] = p.origin
		}
		if !k.reindex { return }
	}
	k.reindex = false
	k.ref_generation += 1
	k.pose_generation += 1
	clear(&k.refs)
	clear(&k.linked)
	resize(&k.origins,len(parts))
	resize(&k.inverse,len(parts))
	resize(&k.ranges,len(parts))
	groups := make(map[[2]u32][dynamic]int,context.temp_allocator)
	hits := make([][dynamic]int,len(parts),context.temp_allocator)
	for &p,i in parts {
		k.origins[i], k.ranges[i] = p.origin, {}
		if p.group == 0 || len(k.paths) == 0 || parts[first[p.group]-1].next == 0 { continue }
		append(&k.linked,i)
		key := [2]u32{p.group,p.proj}
		if key not_in groups { groups[key] = make([dynamic]int,context.temp_allocator) }
		append(&groups[key],i)
		k.inverse[i] = k3_inverse_pose(k.base,p.origin)
		hits[i] = make([dynamic]int,context.temp_allocator)
		k3_free_paths(k,p.box,&hits[i])
		slice.sort(hits[i][:])
	}
	for _,members in groups {
		for lane in 0 ..< 2 {
			all := K3_Range{first=u32(len(k.refs))}
			for src in members {
				own := K3_Range{first=u32(len(k.refs))}
				for id in hits[src] {
					path := &k.paths[id]
					s := path.span
					start := s.first + (lane == 0 ? u32(0) : s.lines)
					n := lane == 0 ? s.lines : s.curves
					for j in 0 ..< n { append(&k.refs,K3_Ref{start+j,u32(src)}) }
				}
				n := u32(len(k.refs))-own.first
				if lane == 0 { own.lines,all.lines = n,all.lines+n }
				else { own.curves,all.curves = n,all.curves+n }
				k.ranges[src].own[lane] = own
			}
			for src in members { k.ranges[src].all[lane] = all }
		}
	}
}

k3_replicas :: proc(k: ^K3_Frame_List,index: int,op: K3_Op,pose: K3_Placement) {
	// Skip the original's own interval. It is already drawn in world space.
	for span,lane in k.ranges[index].all {
		own := k.ranges[index].own[lane]
		end := own.first+own.lines+own.curves
		before,after := own.first-span.first,span.first+span.lines+span.curves-end
		left,right := K3_Range{first=span.first},K3_Range{first=end}
		if lane == 0 { left.lines,right.lines = before,after }
		else { left.curves,right.curves = before,after }
		k3_emit(k,op,left,pose,true)
		k3_emit(k,op,right,pose,true)
	}
}

// Source and destination masks are toggled in pairs. Accumulate all
// contributors to a receiver before resolving parity and blending once.
k3_receiver_draw :: proc(k: ^K3_Frame_List,parts: []K3_Receiver,
                        index,first: int,bound: []int,stroke: bool) {
	dst := &parts[index]
	mat := dst.geometry.material
	start := len(k.draws)
	k3_emit(k,.Material,mat,dst.pose)
	op := stroke ? K3_Op.Stroke_Material : K3_Op.Fill_Material
	if !stroke { k3_emit(k,op,dst.geometry.engraving,dst.pose) }
	for id in bound {
		b := &k.paths[id]
		if stroke || b.filled { k3_emit(k,op,b.span,dst.pose) }
	}
	k3_replicas(k,index,op,dst.pose)
	// Only different silhouettes on the same face require a second mask.
	for link := first; link != 0; link = parts[link-1].next {
		src := &parts[link-1]
		if src.proj == dst.proj || src.face != dst.face { continue }
		own := k.ranges[link-1].own
		if own[0].lines+own[1].curves == 0 { continue }
		k3_emit(k,.Source,src.geometry.material,dst.pose)
		for span in own { k3_emit(k,stroke ? .Stroke_Both : .Fill_Both,span,dst.pose,true) }
		k3_emit(k,.Source,src.geometry.material,dst.pose)
	}
	if len(k.draws) == start+1 {
		resize(&k.draws,start)
		return
	}
	k3_emit(k,.Material,mat,dst.pose)
	for &d in k.draws[start:] { d.cover = dst.cover }
	if !stroke { k3_cover(k,dst.cover,pack_rgba8(176,101,246,98)) }
}

k3_prepare :: proc(app: ^App_State,vr: Rect,parts_only := false) {
	k,vs := &app.k3,&app.vector_space
	begin := timer_start()
	defer { app.profiler.sample.fill += timer_elapsed_ms(begin) }
	k.cb.zoom = vs.zoom
	k.cb.copy_alpha = app.draw.tool != .Off ? CANVAS_EDIT_ALPHA : 1
	k.cb.selected_color = ui_theme_color(&app.ui,.Selection_Outline)
	k3_sync_art(app)

	// Offscreen sources can still contribute to a visible linked placement.
	parts := make([dynamic]K3_Receiver,0,len(vs.items),context.temp_allocator)
	first := make(map[u32]int,context.temp_allocator)
	mixed := make(map[u32]bool,context.temp_allocator)
	bound := make(map[u32][dynamic]int,context.temp_allocator)
	free := make([dynamic]int,context.temp_allocator)
	for i in k.bound_paths {
		b := &k.paths[i]
		if b.group not_in bound { bound[b.group] = make([dynamic]int,context.temp_allocator) }
		append(&bound[b.group],i)
	}
	camera := BBox2_f64{vector_screen_to_mm(vs,vr,{vr.x0-3,vr.y0-3}),vector_screen_to_mm(vs,vr,{vr.x1+3,vr.y1+3})}
	draw_extent_query(k.tree[:],camera,&free)
	slice.sort(free[:])
	for &it,slot in vs.items {
		if it.kind != .Part || it.missing { continue }
		proj := it.proj_id
		if proj == PROJ_ID_NONE { continue }
		view := vector_view_item(vs,slot)^
		view.proj_id = proj
		draw_preview_pose(app,&view)
		pos,angle := flat_item_world_pose(vs,&view)
		half := flat_item_local_size_mm(vs,&view)*0.5
		cs := rotate_vec2_cw_deg({1,0},angle)
		radius := Vec2_f64{abs(cs.x)*half.x+abs(cs.y)*half.y,abs(cs.y)*half.x+abs(cs.x)*half.y}
		center := pos+half
		box := BBox2_f64{center-radius,center+radius}
		p := K3_Receiver{origin={center=center,angle=angle,proj=proj,face=it.source_face_id,box=box},
		                 visible=draw_overlaps(camera,box),pose=k3_placement(vs,vr,center,angle)}
		if it.part_group_id != 0 && draw_match(&it,it.part_group_id) { p.group = it.part_group_id }
		p.geometry = k3_part_geometry(k,vs,view)
		if slot < len(k.styles) { p.style = k.styles[slot] }
		if app.draw.tool == .Off && vs.hovered_item == it.id && !it.selected && p.style != {} {
			p.style[0],p.style[1] = pack_rgba8(248,248,252,255),pack_rgba8(248,248,252,255)
		}
		if p.group != 0 && p.geometry.material.lines+p.geometry.material.curves > 0 {
			p.next = first[p.group]
			if p.next != 0 && parts[p.next-1].proj != p.proj { mixed[p.group] = true }
			first[p.group] = len(parts)+1
		} else { p.group = 0 }
		if p.visible && p.geometry.material.lines+p.geometry.material.curves > 0 {
			lo,hi := vector_mm_to_screen(vs,vr,box.min),vector_mm_to_screen(vs,vr,box.max)
			p.cover = {lo.x-2,lo.y-2,hi.x+2,hi.y+2}
			k3_emit(k,.Fill,p.geometry.material,p.pose)
			k3_cover(k,p.cover,pack_rgba8(132,153,183,54))
		}
		append(&parts,p)
	}
	k3_associate(k,parts[:],first)
	world := k3_placement(vs,vr,k.base,0)
	start := len(k.draws)
	for id in free {
		b := &k.paths[id]
		if !parts_only && b.group == 0 && b.filled { k3_emit(k,.Fill,b.span,world) }
	}
	if len(k.draws) != start { k3_cover(k,vr,pack_rgba8(176,101,246,98)) }
	for stroke in ([2]bool{false,true}) {
		if stroke && !parts_only && app.draw.tool != .Off {
			append(&k.draws,K3_Draw{op=.Tint,cover=vr,color=pack_rgba8(9,9,11,152)})
		}
		if stroke { k.stroke_first = len(k.draws) }
		if parts_only { continue }
		for &p,i in parts {
			if !p.visible || p.geometry.material.lines+p.geometry.material.curves == 0 { continue }
			k3_receiver_draw(k,parts[:],i,mixed[p.group] ? first[p.group] : 0,bound[p.group][:],stroke)
		}
	}
	for &p in parts {
		if !p.visible || p.style == {} { continue }
		for span in ([3]K3_Range{p.geometry.material,p.geometry.engraving,p.geometry.open}) {
			k3_emit(k,.Outline,span,p.pose,false,p.style)
		}
	}
	if parts_only { return }
	for id in free {
		b := &k.paths[id]
		if b.group == 0 { k3_emit(k,.Stroke,b.span,world) }
	}
	tool := app.draw.tool
	if tool != .Off && tool != .Contours && tool != .Profile {
		k.cb.filter = tool == .Nodes ? u32(app.draw.mode) : 1
		if k.cb.filter < 4 {
			for span in k.handles { k3_emit(k,.Handles,span,world) }
		}
	}
}


sheet_guide :: proc(vs: ^Vector_Space_State,it: ^Flat_Item) -> bool {
	if it.kind!=.Label || it.name_str_id!=0 || it.label_operation!=0 { return false }
	// Flattened guides retain their sheet when their pose becomes absolute.
	if it.parent_id==FLAT_ITEM_NONE { return it.host_sheet_id!=FLAT_ITEM_NONE }
	i := vector_space_find_by_id(vs,it.parent_id)
	return i>=0 && vs.items[i].kind==.Sheet
}

// Mapping from glyph coordinates to the sheet reverses the sweep.
label_sheet_curve :: proc(seg: Proj_Segment,pos: Vec2_f64,angle: f64,box: BBox2_f64) -> Draw_Curve {
	c := Draw_Curve{a=flat_map_point_sheet_mm(pos,angle,box,seg.p0),b=flat_map_point_sheet_mm(pos,angle,box,seg.p1)}
	switch seg.kind {
	case .Line:
	case .Cubic_Bezier:
		c.kind = .Cubic
		c.u = flat_map_point_sheet_mm(pos,angle,box,seg.c1)
		c.v = flat_map_point_sheet_mm(pos,angle,box,seg.c2)
	case .Arc,.Circle:
		c.u = flat_map_point_sheet_mm(pos,angle,box,seg.center)
		if seg.kind == .Circle {
			c.kind = .Circle
			c.v.x = seg.is_ccw ? -2*math.PI : 2*math.PI
		} else {
			c.kind = .Arc
			d := seg.end_angle-seg.start_angle
			c.v.x = seg.is_ccw ? -normalize_angle_2pi(d) : normalize_angle_2pi(-d)
		}
	case .Polyline: unreachable()
	}
	return c
}

// Use explicit endpoint identities so a stroke that returns to its starting
// coordinate stays open. Each closed glyph contour shares its first node.
text_curves :: proc(dst: ^Art_Geometry,vs: ^Vector_Space_State,it: ^Flat_Item,preview: ^App_State=nil) {
	pos,angle := flat_item_world_pose(vs,it,preview=preview)
	proj := vector_space_get_label_proj(vs,it)
	box,layer := proj.bbox,label_layer(it)
	for loop in proj.loops {
		first := u32(len(dst.art_nodes))
		for seg,i in loop.segments {
			curve := label_sheet_curve(seg,pos,angle,box)
			a,b := first+u32(i),first+u32(i)+1
			if i==0 {
				dst.next_node_id+=1
				append(&dst.art_nodes,Art_Node{curve.a,dst.next_node_id})
			}
			if !loop.is_open && i+1==len(loop.segments) { b=first }
			else {
				dst.next_node_id+=1
				append(&dst.art_nodes,Art_Node{curve.b,dst.next_node_id})
			}
			c := Art_Curve{ends={a,b},kind=curve.kind,u=curve.u,v=curve.v,layer=layer,compound=it.id,island=it.id,id=it.id,parent_id=it.id}
			art_set_selected(&c,it.selected)
			append(&dst.curves,c)
		}
	}
}

sheet_guide_art :: proc(vs: ^Vector_Space_State) -> Art_Geometry {
	g := art_geometry(context.temp_allocator)
	append_text_art(&g,vs,guides=true)
	return g
}

append_text_art :: proc(dst: ^Art_Geometry,vs: ^Vector_Space_State,preview: ^App_State=nil,guides:=false) {
	for &item,i in vs.items {
		if item.kind!=.Label || label_on_missing_part(vs,&item) { continue }
		if sheet_guide(vs,&item)!=guides { continue }
		if preview==nil ? item.ephemeral : arrange_hidden(vs,&item) { continue }
		text_curves(dst,vs,vector_view_item(vs,i),preview)
	}
}

// Keep generated contours separate from the editable node graph. Both
// batches use the same curve indices, topology and projection routines.
artwork_sources :: proc(vs: ^Vector_Space_State,app: ^App_State=nil) -> [2]^Art_Geometry {
	contour_table_sync(vs)
	if vs.label_count==0 { return {vs,nil} }
	if vs.generated==nil {
		vs.generated = new(Art_Geometry,vs.allocator)
		vs.generated^ = art_geometry(vs.allocator)
	}
	g := vs.generated
	live := app!=nil && (app.vec_transform_active || app.preview.gpu_active || vs.preview_items!=nil || vs.preview_label!=nil || len(vs.hidden)>0)
	if live || !g.contours.valid || g.revision!=vs.revision {
		next := art_geometry(context.temp_allocator,len(g.curves),len(g.art_nodes))
		append_text_art(&next,vs,app)
		art_sync_geometry(g,&next)
		g.revision = live ? max(u64) : vs.revision
	}
	return {vs,g}
}
